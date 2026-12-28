## Undoes the filters of a stream that was read from a file.
##
## `reader` needs this to open object streams and so cannot be imported here. The procs
## that look something up in the file are generic for that reason: `R` is `PdfReader`,
## with its `resolve`, `limits` and `isProtected`.

import std/[math, options]
import nimDeflate/inflate
import ../[limits, objects, xref]
import ../codecs/[ascii, decoded, lzw, predictor, runlength]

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

  Faults* = set[PdfNoteKind] ## What was worked around in one stream.

const
  ImageFilters = {fkDct .. fkJbig2}
  HeaderSize = 2 ## Bytes of zlib data before the compressed ones.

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

proc filterOf[R](r: var R, value: PdfObject): FilterKind =
  let filter = r.resolve(value)
  if filter.kind != pkName:
    refuse("filter", "that is not a name")
  let name = string(filter.nameVal)
  let known = filterNamed(name)
  if known.isNone:
    refuse(name, "as a filter")
  result = known.get

proc filtersOf[R](r: var R, dict: PdfDict): seq[FilterKind] =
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

proc parmsIn[R](r: var R, entry: PdfObject, faults: var Faults): PdfDict =
  ## Returns the dictionary that `entry` is or leads to, and an empty one for null.
  let value = r.resolve(entry)
  result = PdfDict()
  if value.kind == pkDict:
    result = value.dictVal
  elif entry.kind != pkNull:
    faults.incl nkDecodeParms

proc parmsOf[R](r: var R, dict: PdfDict, count: int, faults: var Faults): seq[PdfDict] =
  ## Returns the parameters of each of `count` filters, empty where the file gives none.
  ## One dictionary beside several filters goes to each: most filters take no parameters.
  let key = if "DecodeParms" in dict: "DecodeParms" else: "DP"
  let entry = dict.getOrDefault(key)
  let value = r.resolve(entry)
  result = newSeq[PdfDict](count)
  if value.kind == pkArray:
    for i in 0 ..< min(count, value.arrayVal.len):
      result[i] = r.parmsIn(value.arrayVal[i], faults)
  elif count > 0:
    let shared = r.parmsIn(entry, faults)
    for parms in result.mitems:
      parms = shared
    if count > 1 and value.kind == pkDict:
      faults.incl nkDecodeParms

proc refusedCrypt[R](r: var R, parms: PdfDict): string =
  ## "" when a Crypt filter is named Identity, or has no name, and is passed over.
  ## Otherwise the name the refusal carries.
  let entry = parms.getOrDefault("Name")
  if entry.kind == pkNull:
    result = ""
  else:
    let value = r.resolve(entry)
    if value.kind == pkName:
      let name = string(value.nameVal)
      if name == "Identity":
        result = ""
      elif name.len == 0:
        result = "Crypt"
      else:
        result = name
    else:
      result = "Crypt"

proc chainOf[R](r: var R, dict: PdfDict, faults: var Faults): seq[FilterStep] =
  ## Reads the filters of a stream and refuses, before any is undone, those that cannot be.
  ## A Crypt filter named Identity, or with no name, is left out: it changes nothing. In a
  ## protected file each is left out, as the reader has done what it says.
  let kinds = r.filtersOf(dict)
  let parms = r.parmsOf(dict, kinds.len, faults)
  result = newSeqOfCap[FilterStep](kinds.len)
  for i, kind in kinds:
    if kind == fkCrypt:
      if not r.isProtected:
        let name = r.refusedCrypt(parms[i])
        if name.len > 0:
          refuse(name, "as a filter")
    else:
      result.add FilterStep(kind: kind, parms: parms[i])
  for i, step in result:
    if step.kind in ImageFilters and i < result.high:
      refuse($step.kind, "before another filter")

proc number[R](r: var R, parms: PdfDict, key: string, default: int): int =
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

proc predictorOf[R](r: var R, parms: PdfDict): Predictor =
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

proc replaceWith(target: var seq[byte], text: string) =
  ## Copies `text` into the memory `target` has, which only grows when that is too small.
  target.setLenUninit(text.len)
  if text.len > 0:
    copyMem(addr target[0], addr text[0], text.len)

func hasZlibHeader(src: openArray[byte]): bool =
  ## Looks at the compression method alone, as the header's own check can be wrong. No
  ## compressor starts raw deflate data like this: it would be a stored block with bits set
  ## in its padding.
  src.len >= HeaderSize and (src[0] and 0x0f) == 8 and src[0] shr 4 <= 7

proc undoFlate(
    src: openArray[byte], maxOut, sizeHint: int, faults: var Faults
): seq[byte] =
  ## Inflates `src` with or without the zlib header and checksum around it. Bytes that
  ## follow the end are common and of no interest.
  ##
  ## Memory for `sizeHint` bytes is taken at once, where the output else doubles its memory
  ## again and again and leaves nearly three times its size taken. The inflater reserves no
  ## more than `maxOut`, nor more than `src` could unpack to, and gives back what stays
  ## unused past the half: a hint that is wrong changes no byte of the result.
  var inflated = inflate(src, maxOut, sizeHint)
  # A single byte, too short for a header, is read as data: it can be damaged, not only cut.
  let unframed = inflated.status == isBadHeader or src.len < HeaderSize
  if unframed:
    # The compressed data behind a bad header, or without one, is still of use.
    # An empty `src` must not be sliced: that would offset a nil pointer.
    inflated =
      if src.hasZlibHeader:
        inflateRaw(src.toOpenArray(HeaderSize, src.high), maxOut, sizeHint)
      else:
        inflateRaw(src, maxOut, sizeHint)
  case inflated.status
  of isOk, isTrailing:
    if unframed:
      faults.incl nkFlateFrame
  of isNoChecksum, isBadChecksum:
    faults.incl nkFlateFrame
  of isTooLong:
    raise limitError("maxDecodedStreamBytes")
  of isTruncated:
    faults.incl nkDataCut
  else:
    faults.incl nkDataDamaged
  result = move(inflated.data)

proc take(target: var seq[byte], output: Decoded, faults: var Faults) =
  ## Replaces `target` by what a decoder could read.
  target.replaceWith(output.data)
  case output.status
  of dsWhole:
    discard
  of dsCut:
    faults.incl nkDataCut
  of dsDamaged:
    faults.incl nkDataDamaged

proc undoPrediction(
    target: var seq[byte], predictor: Predictor, maxOut: int, faults: var Faults
) =
  ## Replaces the rows in `target` by what they were before `predictor` was applied.
  if predictor.predictor == 0:
    faults.incl nkPredictorZero
  elif predictor.predictor != 1:
    target.take(unpredict(target, predictor, maxOut), faults)

proc undo[R](
    r: var R, src: openArray[byte], step: FilterStep, sizeHint: int, faults: var Faults
): seq[byte] =
  ## Undoes one filter, whose output may take up to `maxDecodedStreamBytes`. Of cut or
  ## damaged data it returns what could be read. `sizeHint` is the number of bytes that the
  ## caller expects of it, or 0.
  result = @[]
  let maxOut = max(0, r.limits.maxDecodedStreamBytes)
  case step.kind
  of fkFlate:
    let predictor = r.predictorOf(step.parms)
    result = undoFlate(src, maxOut, predictor.predictedLen(sizeHint), faults)
    result.undoPrediction(predictor, maxOut, faults)
  of fkLzw:
    let predictor = r.predictorOf(step.parms)
    # Only 0 turns it off: a value that is no number counts as absent.
    let earlyChange = r.number(step.parms, "EarlyChange", 1) != 0
    result.take(lzwDecode(src, earlyChange, maxOut), faults)
    result.undoPrediction(predictor, maxOut, faults)
  of fkAsciiHex:
    result.take(asciiHexDecode(src, maxOut), faults)
  of fkAscii85:
    result.take(ascii85Decode(src, maxOut), faults)
  of fkRunLength:
    result.take(runLengthDecode(src, maxOut), faults)
  else:
    raiseAssert "chainOf lets no " & $step.kind & " through"

proc unpacked[R](
    r: var R,
    stream: PdfObject,
    chain: openArray[FilterStep],
    sizeHint: int,
    faults: var Faults,
): seq[byte] =
  ## Undoes the filters of `chain` in turn. `sizeHint` is for the last one: what the others
  ## give is nowhere stated.
  template stored(): untyped =
    stream.streamData.toOpenArrayByte(0, stream.streamData.high)

  result = @[]
  if chain.len == 0:
    result.replaceWith(stream.streamData)
  for i, step in chain:
    let
      expected = if i == chain.high: sizeHint else: 0
      output =
        if i == 0:
          r.undo(stored, step, expected, faults)
        else:
          r.undo(result, step, expected, faults)
    result = output

proc externalData[R](r: var R, dict: PdfDict) =
  ## Refuses a stream whose bytes live in another file. That file is never opened.
  if r.resolve(dict.getOrDefault("F")).kind != pkNull:
    refuse("/F", "for stream data in another file")

proc imageFilterOf*[R](r: var R, dict: PdfDict): Option[FilterKind] =
  ## The image filter at the end of the filters of a stream with this dictionary, which
  ## `unpackStream` leaves for the caller. None when the filters leave plain bytes. Nothing
  ## is undone; filters that cannot be undone are refused as `unpackStream` refuses them.
  mixin resolve, limits, isProtected
  var faults: Faults = {} # `unpackStream` tells them when the data is read.
  let chain = r.chainOf(dict, faults)
  result =
    if chain.len > 0 and chain[^1].kind in ImageFilters:
      some(chain[^1].kind)
    else:
      none(FilterKind)

proc unpackStream*[R](
    r: var R,
    stream: PdfObject,
    keepImage: bool,
    faults: var Faults,
    sizeHint: Natural = 0,
): StreamData =
  ## Undoes the filters of `stream`. An image filter at the end is left for the caller, or
  ## refused before any work when `keepImage` is false. A stream with no bytes gives no
  ## bytes and no fault, whatever its filters.
  ##
  ## `sizeHint` is the number of bytes that the caller expects of `data`, or 0.
  mixin resolve, limits, isProtected
  result = StreamData()
  r.externalData(stream.streamDict)
  if stream.streamData.len > 0:
    var chain = r.chainOf(stream.streamDict, faults)
    if chain.len > 0 and chain[^1].kind in ImageFilters:
      let last = chain.pop()
      if not keepImage:
        refuse($last.kind, "outside an image")
      result.imageFilter = some(last.kind)
      result.imageParms = last.parms
    result.data = r.unpacked(stream, chain, sizeHint, faults)
