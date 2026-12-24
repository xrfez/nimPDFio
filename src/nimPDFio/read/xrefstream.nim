## Reads the rows of a cross-reference table that is stored as a stream.
##
## `filters` cannot be used here, as it needs an open file. The decoders are the same.

import nimDeflate/inflate
import ../[limits, objects]
import ../codecs/[ascii, decoded, predictor, runlength]

type
  RowKind* = enum
    rkFree ## The object is not in use.
    rkPlaced ## `place` is the object's offset and `detail` its generation.
    rkPacked ## `place` is the object stream that holds it, `detail` the index in there.
    rkUnknown ## Of no known kind, or in an object stream whose number cannot exist.

  XrefRow* = object ## What the table says of one object.
    num*: int32
    kind*: RowKind
    place*, detail*: int64 ## As written, but at most `high(int64)`.

  RowFault* = enum ## What was worked around in one table.
    rfHalfPair ## `/Index` ends in half a pair, which is left out.
    rfMoreRows ## There are more rows than `/Index` or `/Size` says.
    rfFlateFrame ## The checksum of the packed data is missing or wrong.

  Subsection = object
    first, count: int64

  RowTable* = object ## The unpacked table of one stream. Every row it claims is there.
    data: seq[byte]
    widths: array[3, int] ## Bytes of the kind, of `place` and of `detail`.
    subsections: seq[Subsection]
    rowCount*: int ## Rows in all subsections: as many as `rows` yields.
    faults*: set[RowFault] ## What was worked around in reading the table.

const MaxWidth = 8 ## Bytes of the widest field that is read.

func isCount(value: PdfObject): bool =
  value.kind == pkInt and value.intVal >= 0

proc readWidths(dict: PdfDict, at: int): array[3, int] =
  result = [0, 0, 0]
  let widths = dict.getOrDefault("W")
  if widths.kind != pkArray or widths.arrayVal.len < result.len:
    raise syntaxError(at, "no /W of three numbers in the cross-reference stream")
  var rowBytes = 0
  for i in 0 .. result.high:
    let width = widths.arrayVal[i]
    if width.kind != pkInt or width.intVal notin 0'i64 .. MaxWidth:
      raise syntaxError(at, "/W of the cross-reference stream gives an unusable width")
    result[i] = int(width.intVal)
    rowBytes += result[i]
  if rowBytes == 0:
    raise syntaxError(at, "/W of the cross-reference stream gives rows of no bytes")

proc readSubsections(
    dict: PdfDict, at: int, faults: var set[RowFault]
): seq[Subsection] =
  let size = dict.getOrDefault("Size")
  if not size.isCount:
    raise syntaxError(at, "no usable /Size in the cross-reference stream")
  let index = dict.getOrDefault("Index")
  result = @[]
  if index.kind == pkNull:
    result.add Subsection(first: 0, count: size.intVal)
  elif index.kind == pkArray and index.arrayVal.len >= 2:
    for i in countup(0, index.arrayVal.len - 2, 2):
      let first = index.arrayVal[i]
      let count = index.arrayVal[i + 1]
      if not (first.isCount and count.isCount):
        raise syntaxError(at, "/Index of the cross-reference stream holds no counts")
      result.add Subsection(first: first.intVal, count: count.intVal)
    if index.arrayVal.len mod 2 > 0:
      faults.incl rfHalfPair
  else:
    raise syntaxError(at, "/Index of the cross-reference stream holds no pair")

proc filterNames(dict: PdfDict, at: int, limits: PdfLimits): seq[string] =
  ## Lists the filters in the order they are undone.
  let filter = dict.getOrDefault("Filter")
  let filters =
    if filter.kind == pkArray:
      filter.arrayVal
    else:
      @[filter]
  result = @[]
  if filter.kind != pkNull:
    if filters.len > limits.maxFilters:
      raise limitError("maxFilters")
    for name in filters:
      # No reference can be followed before the table is read.
      if name.kind != pkName:
        raise syntaxError(at, "a filter of the cross-reference stream is not a name")
      result.add string(name.nameVal)

func parmsOf(dict: PdfDict, i: int): PdfDict =
  ## The parameters of filter `i`, or none. One dictionary goes to every filter.
  let parms = dict.getOrDefault("DecodeParms")
  result = PdfDict()
  if parms.kind == pkDict:
    result = parms.dictVal
  elif parms.kind == pkArray and i < parms.arrayVal.len:
    if parms.arrayVal[i].kind == pkDict:
      result = parms.arrayVal[i].dictVal

proc predictorOf(parms: PdfDict, at: int): Predictor =
  proc number(key: string, default: int): int =
    let value = parms.getOrDefault(key, toPdf(default))
    if not value.isCount or value.intVal > high(int32):
      raise syntaxError(at, "/" & key & " of the cross-reference stream is unusable")
    int(value.intVal)

  let standard = Predictor()
  result = Predictor(
    predictor: number("Predictor", standard.predictor),
    colors: number("Colors", standard.colors),
    bitsPerComponent: number("BitsPerComponent", standard.bitsPerComponent),
    columns: number("Columns", standard.columns),
  )

func bytesOf(output: Decoded): seq[byte] =
  # Whether the data was cut or damaged shows in the number of rows.
  @(output.data.toOpenArrayByte(0, output.data.high))

proc undoFlate(
    packed: seq[byte], parms: PdfDict, at, maxOut: int, faults: var set[RowFault]
): seq[byte] =
  let predictor = predictorOf(parms, at)
  var inflated = inflate(packed, maxOut)
  case inflated.status
  of isOk, isTrailing:
    discard
  of isNoChecksum, isBadChecksum:
    faults.incl rfFlateFrame
  of isTooLong:
    raise limitError("maxDecodedStreamBytes")
  else:
    raise syntaxError(
      at, "the cross-reference stream is damaged: " & inflated.status.describe
    )
  result =
    if predictor.predictor <= 1:
      move(inflated.data)
    else:
      bytesOf(unpredict(inflated.data, predictor, maxOut))

proc unpack(
    dict: PdfDict,
    stored: openArray[byte],
    at, maxOut: int,
    limits: PdfLimits,
    faults: var set[RowFault],
): seq[byte] =
  let names = filterNames(dict, at, limits)
  if names.len == 0 and stored.len > maxOut:
    raise limitError("maxDecodedStreamBytes")
  result = @stored
  for i, name in names:
    case name
    of "FlateDecode", "Fl":
      result = undoFlate(result, dict.parmsOf(i), at, maxOut, faults)
    of "ASCIIHexDecode", "AHx":
      result = bytesOf(asciiHexDecode(result, maxOut))
    of "ASCII85Decode", "A85":
      result = bytesOf(ascii85Decode(result, maxOut))
    of "RunLengthDecode", "RL":
      result = bytesOf(runLengthDecode(result, maxOut))
    else:
      let error = newException(
        PdfUnsupportedError,
        "unsupported PDF feature: " & name & " as a filter of a cross-reference stream",
      )
      error.feature = name
      raise error

func rowBytes(table: RowTable): int =
  table.widths[0] + table.widths[1] + table.widths[2]

proc countRows(table: var RowTable, dict: PdfDict, at: int, limits: PdfLimits) =
  ## Checks that every row the subsections claim is there and has a number that can be.
  let maxNum = min(int64(limits.maxObjects), int64(high(int32)))
  let there = table.data.len div table.rowBytes
  for part in table.subsections:
    if part.count > there - table.rowCount:
      raise syntaxError(at, "the cross-reference stream has fewer rows than it says")
    if part.count > 0 and part.first > maxNum - (part.count - 1):
      raise limitError("maxObjects")
    table.rowCount += int(part.count)
  if table.rowCount < there:
    # A fourth number in /W is passed over, but not a fourth field in the rows.
    if dict.getOrDefault("W").arrayVal.len > table.widths.len:
      raise syntaxError(at, "the rows of the cross-reference stream have more fields")
    table.faults.incl rfMoreRows

proc readRowTable*(
    dict: PdfDict, stored: openArray[byte], at, maxOut: int, limits: PdfLimits
): RowTable =
  ## Unpacks the table that `stored`, the data of a stream with the dictionary `dict`,
  ## holds in at most `maxOut` bytes. `at` is the byte that errors name.
  ##
  ## `/Size` counts the rows only when there is no `/Index`. Raises `PdfSyntaxError` when
  ## the table is not whole, and when an entry it needs is missing or is a reference.
  ## Raises `PdfLimitError` for an object number above `maxObjects`, more than
  ## `maxFilters` filters or more than `maxOut` bytes. Raises `PdfUnsupportedError` for a
  ## filter other than Flate, ASCIIHex, ASCII85 and RunLength.
  result = RowTable(widths: readWidths(dict, at))
  result.subsections = readSubsections(dict, at, result.faults)
  result.data = unpack(dict, stored, at, maxOut, limits, result.faults)
  result.countRows(dict, at, limits)

func unpackedBytes*(table: RowTable): int =
  ## The size of the unpacked table.
  table.data.len

func field(table: RowTable, pos: var int, width: int): uint64 =
  ## Reads a number of `width` bytes, high byte first.
  result = 0
  for i in 0 ..< width:
    result = result shl 8 or table.data[pos + i]
  pos += width

iterator rows*(table: RowTable): XrefRow =
  ## Yields the rows in the order of the table, which can name an object twice.
  func bounded(value: uint64): int64 =
    int64(min(value, uint64(high(int64))))

  var pos = 0
  for part in table.subsections:
    for i in 0'i64 ..< part.count:
      # Without a field for it, the kind is 1. The other two are then 0.
      let kind =
        if table.widths[0] == 0:
          1'u64
        else:
          table.field(pos, table.widths[0])
      var row = XrefRow(num: int32(part.first + i))
      row.place = bounded(table.field(pos, table.widths[1]))
      row.detail = bounded(table.field(pos, table.widths[2]))
      row.kind =
        case kind
        of 0:
          rkFree
        of 1:
          rkPlaced
        of 2:
          if row.place in 1'i64 .. int64(high(int32)): rkPacked else: rkUnknown
        else:
          rkUnknown
      yield row
