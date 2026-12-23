## Unpacks the data of a file's streams by undoing their filters.

import std/[math, options]
import ./[inflate, limits, objects, reader]
import ./codecs/[ascii, decoded, predictor, runlength]

type
  FilterKind* = enum ## The filters of the PDF standard. `$` gives the full name.
    fkAsciiHex = "ASCIIHexDecode"
    fkAscii85 = "ASCII85Decode"
    fkLzw = "LZWDecode"
    fkFlate = "FlateDecode"
    fkRunLength = "RunLengthDecode"
    fkCrypt = "Crypt"
    fkDct = "DCTDecode"
    fkJpx = "JPXDecode"
    fkCcitt = "CCITTFaxDecode"
    fkJbig2 = "JBIG2Decode"

  StreamData* = object ## A stream after its byte filters.
    data*: seq[byte]
      ## Bytes, not text: inflated data comes in this form and is moved here, never copied.
    imageFilter*: Option[FilterKind]
      ## `fkDct` to `fkJbig2` when `data` is still packed for that image decoder.
    imageParms*: PdfDict
      ## The parameters of `imageFilter`. Values inside can be references.

  FilterStep = object
    kind: FilterKind
    parms: PdfDict

const ImageFilters = {fkDct .. fkJbig2}

proc refuse(feature, reason: string) {.noreturn.} =
  let error = newException(
    PdfUnsupportedError, "unsupported PDF feature: " & feature & " " & reason
  )
  error.feature = feature
  raise error

func filterNamed(name: string): Option[FilterKind] =
  ## Knows the full names and the short ones, which are meant for inline images only but
  ## occur in streams too.
  case name
  of "AHx":
    result = some(fkAsciiHex)
  of "A85":
    result = some(fkAscii85)
  of "LZW":
    result = some(fkLzw)
  of "Fl":
    result = some(fkFlate)
  of "RL":
    result = some(fkRunLength)
  of "DCT":
    result = some(fkDct)
  of "CCF":
    result = some(fkCcitt)
  else:
    result = none(FilterKind)
    for kind in FilterKind:
      if name == $kind:
        result = some(kind)

proc filterOf(r: var PdfReader, value: PdfObject): FilterKind =
  let filter = r.resolve(value)
  if filter.kind != pkName:
    refuse("filter", "that is not a name")
  let name = string(filter.nameVal)
  let known = filterNamed(name)
  if known.isNone:
    refuse(name, "as a filter")
  result = known.get

proc filtersOf(r: var PdfReader, dict: PdfDict): seq[FilterKind] =
  ## Lists the filters in the order they are undone.
  let entry = dict.getOrDefault("Filter")
  let value = r.resolve(entry)
  result = @[]
  if value.kind == pkArray:
    if value.arrayVal.len > r.limits.maxFilters:
      raise limitError("maxFilters")
    for item in value.arrayVal:
      result.add r.filterOf(item)
  elif value.kind != pkNull or entry.kind == pkRef:
    # A reference that leads to nothing is no absent filter: the data would pass for unpacked.
    result.add r.filterOf(value)

proc parmsOf(r: var PdfReader, dict: PdfDict, count: int): seq[PdfDict] =
  ## Returns the parameters of each of `count` filters, empty where the file gives none.
  let key = if "DecodeParms" in dict: "DecodeParms" else: "DP"
  let value = r.resolve(dict.getOrDefault(key))
  result = newSeq[PdfDict](count)
  for i in 0 ..< count:
    let parms =
      if value.kind == pkArray and i < value.arrayVal.len:
        r.resolve(value.arrayVal[i])
      elif value.kind == pkDict and count == 1:
        value
      else:
        toPdf()
    if parms.kind == pkDict:
      result[i] = parms.dictVal

proc chainOf(r: var PdfReader, dict: PdfDict): seq[FilterStep] =
  ## Reads the filters of a stream and refuses, before any is undone, those that cannot be.
  if r.resolve(dict.getOrDefault("F")).kind != pkNull:
    refuse("/F", "for stream data in another file")
  let kinds = r.filtersOf(dict)
  let parms = r.parmsOf(dict, kinds.len)
  result = newSeqOfCap[FilterStep](kinds.len)
  for i, kind in kinds:
    if kind in {fkLzw, fkCrypt}:
      refuse($kind, "as a filter")
    if kind in ImageFilters and i < kinds.high:
      refuse($kind, "before another filter")
    result.add FilterStep(kind: kind, parms: parms[i])

proc number(r: var PdfReader, parms: PdfDict, key: string, default: int): int =
  ## Returns `default` for an absent entry, and -1, which no parameter can be, for one that
  ## is not a whole number. A number too large for an `int32` becomes the largest one.
  let entry = parms.getOrDefault(key)
  let value = r.resolve(entry)
  if value.kind == pkNull and entry.kind != pkRef:
    result = default
  else:
    let written =
      case value.kind
      of pkInt:
        float64(value.intVal)
      of pkReal:
        value.realVal
      else:
        -1.0
    let bounded = clamp(written, float64(low(int32)), float64(high(int32)))
    result =
      if bounded == trunc(bounded):
        int(bounded)
      else:
        -1

proc predictorOf(r: var PdfReader, parms: PdfDict): Predictor =
  ## Reads the prediction parameters and checks the size of the row they claim.
  let standard = Predictor()
  result = Predictor(
    predictor: r.number(parms, "Predictor", standard.predictor),
    colors: r.number(parms, "Colors", standard.colors),
    bitsPerComponent: r.number(parms, "BitsPerComponent", standard.bitsPerComponent),
    columns: r.number(parms, "Columns", standard.columns),
  )
  if result.predictor > 1 and min(result.colors, result.columns) > 0:
    # As floating point numbers the product cannot overflow.
    let bits =
      float(result.colors) * float(result.bitsPerComponent) * float(result.columns)
    if bits > 8.0 * float(r.limits.maxPredictorRowBytes):
      raise limitError("maxPredictorRowBytes")

func outputCap(r: PdfReader): int =
  max(0, r.limits.maxDecodedStreamBytes)

proc replaceWith(target: var seq[byte], text: string) =
  ## Copies `text` into the memory `target` has, which only grows when that is too small.
  target.setLenUninit(text.len)
  if text.len > 0:
    copyMem(addr target[0], addr text[0], text.len)

proc checkWhole(output: Decoded, kind: FilterKind) =
  if output.status != dsWhole:
    raise syntaxError(output.offset, "cannot undo " & $kind)

proc undoFlate(r: var PdfReader, src: openArray[byte], parms: PdfDict): seq[byte] =
  let predictor = r.predictorOf(parms)
  var inflated = inflate(src, r.outputCap)
  if inflated.status == isTooLong:
    raise limitError("maxDecodedStreamBytes")
  if inflated.status != isOk:
    raise syntaxError(inflated.used, inflated.status.describe)
  result = move(inflated.data)
  if predictor.predictor notin 0 .. 1:
    let plain = unpredict(result, predictor, r.outputCap)
    plain.checkWhole(fkFlate)
    result.replaceWith(plain.data)

proc undo(r: var PdfReader, src: openArray[byte], step: FilterStep): seq[byte] =
  ## Undoes one filter, whose output may take up to `maxDecodedStreamBytes`.
  result = @[]
  if step.kind == fkFlate:
    result = r.undoFlate(src, step.parms)
  else:
    let plain =
      case step.kind
      of fkAsciiHex:
        asciiHexDecode(src, r.outputCap)
      of fkAscii85:
        ascii85Decode(src, r.outputCap)
      of fkRunLength:
        runLengthDecode(src, r.outputCap)
      else:
        raiseAssert "chainOf lets no " & $step.kind & " through"
    plain.checkWhole(step.kind)
    result.replaceWith(plain.data)

proc unpacked(
    r: var PdfReader, stream: PdfObject, chain: openArray[FilterStep]
): seq[byte] =
  template stored(): untyped =
    stream.streamData.toOpenArrayByte(0, stream.streamData.high)

  result = @[]
  if chain.len == 0:
    result.replaceWith(stream.streamData)
  for i, step in chain:
    let output =
      if i == 0:
        r.undo(stored, step)
      else:
        r.undo(result, step)
    result = output

proc unpack(r: var PdfReader, stream: PdfObject, keepImage: bool): StreamData =
  ## Undoes the filters of a stream or of the one a reference leads to. An image filter at
  ## the end is left for the caller, or refused before any work when `keepImage` is false.
  case stream.kind
  of pkRef:
    result = r.unpack(r.resolve(stream), keepImage)
  of pkStream:
    result = StreamData()
    var chain = r.chainOf(stream.streamDict)
    if chain.len > 0 and chain[^1].kind in ImageFilters:
      let last = chain.pop()
      if not keepImage:
        refuse($last.kind, "outside an image")
      result.imageFilter = some(last.kind)
      result.imageParms = last.parms
    result.data = r.unpacked(stream, chain)
  else:
    raise newException(PdfValueError, "expected a PDF stream, found " & $stream.kind)

proc decodedForImage*(r: var PdfReader, stream: PdfObject): StreamData =
  ## Undoes the filters of `stream`, which is a stream or a reference to one, up to an image
  ## filter at the end of the chain. `imageFilter` names that one, and is none when all
  ## filters are undone. A stream without filters gives a copy of its data.
  ##
  ## Raises `PdfUnsupportedError`, whose `feature` names it, for `LZWDecode`, `Crypt`, an
  ## unknown filter or predictor, an image filter before another filter, and `/F`, data in
  ## another file. Raises `PdfLimitError` when there are more than `maxFilters` filters, when
  ## any one of them gives more than `maxDecodedStreamBytes`, and when a predictor's row
  ## takes more than `maxPredictorRowBytes`. Raises `PdfValueError` when `stream` is no
  ## stream, and like `load` when an object it refers to cannot be read.
  r.unpack(stream, keepImage = true)

proc decoded*(r: var PdfReader, stream: PdfObject): seq[byte] =
  ## Undoes all filters of `stream`, which is a stream or a reference to one, and returns the
  ## bytes of page content, a font file and the like. `nextToken` and `parseObject` take
  ## them as they are.
  ##
  ## Raises like `decodedForImage`, and `PdfUnsupportedError` for a stream whose last filter
  ## is an image filter.
  r.unpack(stream, keepImage = false).data
