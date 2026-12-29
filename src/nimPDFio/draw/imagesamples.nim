## What a file holds for an image: its samples, unpacked from every way in which they can be
## stored, and the colours that its dictionary gives them. They are not converted yet.

import std/[options, tables]
import ../[filters, limits, objects, reader]
import ../images/[ccitt, dct, jbig2, raw]
import ../paint/[color, planes]
from ../read/unpack import FilterKind, imageFilterOf
from ../xref import refuse
from ./list import DrawImage
from ./resources import
  Resources, budget, colourBytes, find, follow, initResources, number, whole
from ./spaces import paints, readSpace, value

type
  Colours* = object ## How the samples of an image become colours.
    space*: ColorSpace
    decode*: seq[float64] ## As `decodeImage` and `decodeStencil` take it.
    key*: seq[float64]
      ## The samples that are seen through, as `decodeImage` takes them. Empty when it would
      ## leave out none.
    tints*: TintBudget ## Counts the calls of the function of `space`.
    isStencil*: bool

  Samples* = object ## What a file holds for an image, unpacked but not converted.
    layout*: RawImage
      ## How the samples lie. Those of JPEG, fax and JBIG2 data are in it.
    bytes*: seq[byte] ## All others. The layout then holds none.
    colours*: Colours
    faults*: set[ImageFault] ## What was worked around so far.

  ImagePart* = enum ## What is unpacked for an image.
    ipData ## Its own stream.
    ipColours ## What its colour space needs, such as the table of a palette.
    ipGlobals
      ## The symbol dictionaries of JBIG2 data, when they were read for this image.

  Owner* = tuple[image: PdfRef, isMask: bool]
    ## What a stream is unpacked for: an image itself, or its soft mask. A mask counts for
    ## each image that names it, as each of them unpacks it.

  Counted* = tuple[owner: Owner, part: ImagePart]
    ## The parts count apart: either can be refused where the other was read, and JPEG,
    ## fax and JBIG2 data is unpacked before its colour space is read, other data after it.

  SharedGlobals = object ## The symbol dictionaries that JBIG2 images name.
    id: PdfRef
      ## The reference under `/JBIG2Globals`. Its number is 0 when none are held.
    value: Jbig2Globals
    bytes: int

  ImageCount* = object
    ## What the images of one page have unpacked to, with the pixels that JBIG2 data kept its
    ## decoder busy for, held against `maxImageBytes`, and what the functions of their colours
    ## took of `maxTintEvaluations`. Start one for each page, and hand it to every `readImage`
    ## of that page for as long as the page is shown.
    ##
    ## The pages of a scanned book share symbol dictionaries, so the last ones that were
    ## decoded are held here for the next image that names them. Given another reader, the
    ## whole count starts anew.
    opening: uint64
      ## The reader that all numbers here are of: another has other objects by them.
    sizes: Table[Counted, int] ## What each part that was read counts.
    bytes: int64 ## Their sum, and what refused parts had cost.
    tints: Table[PdfRef, int]
      ## For each image that was read, what the functions of its colours and those of its
      ## mask took of `maxTintEvaluations`.
    tintsUsed: int ## Their sum, and what refused images took.
    globals: SharedGlobals

func imageError*(message: string): ref PdfSyntaxError =
  result = newException(PdfSyntaxError, "PDF image: " & message)
  result.offset = -1

# What the images of a page unpack to

proc startFor*(count: var ImageCount, r: PdfReader) =
  ## Lets go of all that was counted and held for another reader.
  if count.opening != r.opening:
    count = ImageCount(opening: r.opening)

func bytes*(count: ImageCount): int64 {.inline.} =
  ## What was counted so far, for refused images too.
  count.bytes

func globalsBytes*(count: ImageCount): int {.inline.} =
  ## About the memory of the symbol dictionaries that are held.
  count.globals.bytes

proc dropGlobals*(count: var ImageCount) =
  ## Lets go of the symbol dictionaries. The next image that names them decodes them again.
  count.globals = SharedGlobals()

proc forget(count: var ImageCount, owner: Owner) =
  ## Drops all parts of a refused image or mask, which then counts again when it is asked
  ## for. A part left behind would be unpacked again and again and count nothing. What was
  ## counted stays. An image that shows without its mask is still one that was read.
  for part in ImagePart:
    count.sizes.del((owner, part))

proc add*(count: var ImageCount, id: Counted, bytes: Natural, limits: PdfLimits) =
  ## Counts what the part `id` unpacks to. Counted again, only what is more than before adds
  ## to it. Raises `PdfLimitError` when that passes `maxImageBytes`, and from then on for
  ## each part that is not counted yet, so that a call with 0 bytes tells before the work
  ## of unpacking.
  let isNew = id notin count.sizes
  var fits = not isNew or count.bytes <= limits.maxImageBytes
  if fits:
    let before = count.sizes.getOrDefault(id)
    count.bytes += max(0, bytes - before)
    fits = bytes <= before or count.bytes <= limits.maxImageBytes
    if fits:
      count.sizes[id] = max(bytes, before)
    else:
      count.forget(id.owner)
  if not fits:
    raise limitError("maxImageBytes")

proc addRefused(count: var ImageCount, id: Counted, bytes: Natural) =
  ## Counts what the part `id` had unpacked to when it was refused. It is not
  ## remembered as read: asked for again, it counts again.
  count.bytes += min(int64(bytes), high(int64) - count.bytes) # No limit can overflow it.
  count.forget(id.owner)

func tintBudget*(count: ImageCount, image: PdfRef, limits: PdfLimits): TintBudget =
  ## What the page has left for the functions of the image's colours. An image that was
  ## read before may take as much again: it counts once, as its bytes do.
  let others = count.tintsUsed - count.tints.getOrDefault(image)
  TintBudget(most: limits.maxTintEvaluations - others)

proc add*(count: var ImageCount, image: PdfRef, tints: TintBudget, isRead: bool) =
  ## Counts what the functions of the image's colours took. A refused image is not
  ## remembered: asked for again, it counts again.
  let before = count.tints.getOrDefault(image)
  count.tintsUsed += max(0, tints.used - before)
  if isRead:
    count.tints[image] = max(tints.used, before)

proc unpacked(
    r: var PdfReader,
    id: PdfRef,
    part: Counted,
    sizeHint: Natural,
    count: var ImageCount,
): StreamData =
  ## Undoes the byte filters of the data `id` and counts what they give for `part`. Data
  ## refused at `maxDecodedStreamBytes` had unpacked to that much, which counts as well: a
  ## page of such images would else never reach `maxImageBytes`.
  try:
    result = r.decodedForImage(id, sizeHint)
  except PdfLimitError as error:
    if error.limit == "maxDecodedStreamBytes":
      count.addRefused(part, max(0, r.limits.maxDecodedStreamBytes))
    raise
  count.add(part, result.data.len, r.limits)

# What the dictionary says

proc dictionary*(res: Resources, r: var PdfReader, id: PdfRef): PdfDict =
  var found = res.budget.find(r, toPdf(id))
  if found.value.kind != pkStream:
    raise imageError("object " & $id.num & " is no stream")
  result = move(found.value.streamDict)

proc bitsOf(
    res: Resources, r: var PdfReader, dict: PdfDict, faults: var set[ImageFault]
): int =
  let bits = res.follow(r, dict.getOrDefault("BitsPerComponent")).whole
  if bits.isNone:
    faults.incl ifBits
  result = bits.get(8)
  if result notin 1 .. 16:
    raise imageError($result & " bits a component")

proc decodeOf(
    res: Resources, r: var PdfReader, dict: PdfDict, components: int
): seq[float64] =
  ## The numbers of `/Decode` that count, empty without one. NaN stands for what is no number,
  ## and for an entry that holds none: the conversion then uses none of them and tells.
  result = @[]
  let entry = res.follow(r, dict.getOrDefault("Decode"))
  if entry.kind == pkArray and entry.arrayVal.len > 0:
    for i in 0 ..< min(entry.arrayVal.len, 2 * components):
      result.add res.follow(r, entry.arrayVal[i]).number.get(NaN)
  elif entry.kind != pkNull:
    result.add NaN

proc readColourSpace(
    res: var Resources,
    r: var PdfReader,
    spec: PdfObject,
    owner: Owner,
    count: var ImageCount,
    faults: var set[ImageFault],
): ColorSpace =
  ## Reads the colour space of the image. What that took of `maxColourBytes`, above all
  ## the unpacked table of a palette, counts for the page like the image's data: once for
  ## a space that was read, and each time for one that was refused. Many small images can
  ## name one large table.
  result = DeviceGray
  try:
    let space = res.readSpace(r, spec)
    if not space.paints:
      raise imageError("the ink None paints nothing")
    if space.adjusted:
      faults.incl ifColourSpace
    result = space.value
  except PdfError:
    count.addRefused((owner, ipColours), res.budget.colourBytes)
    raise
  count.add((owner, ipColours), res.budget.colourBytes, r.limits)

# How the samples lie

func rowBytes*(layout: RawImage): int =
  (layout.width * layout.components * layout.bitsPerComponent + 7) div 8

func channels*(samples: Samples): int =
  if samples.colours.isStencil or samples.colours.space.kind == csGray: 1 else: 3

func check(samples: Samples, limits: PdfLimits) =
  ## Refuses samples without a whole row, or whose rows take too much room to convert.
  if samples.layout.decodedRows < 1:
    raise imageError("no whole row of data")
  if samples.layout.width >
      limits.maxPredictorRowBytes div max(samples.channels, samples.layout.components):
    raise limitError("maxPredictorRowBytes")

# The ways that samples are stored

func sampleBytes(layout: RawImage, limit: Natural): int =
  ## The bytes of all rows of the image, or `limit` where they are more.
  # Compared before it is multiplied: the product of a claimed size can overflow.
  if layout.height > limit div layout.rowBytes:
    limit
  else:
    layout.height * layout.rowBytes

func checkSize(source: DrawImage) =
  if source.width < 1 or source.height < 1:
    raise imageError("size of " & $source.width & " x " & $source.height)

proc readPlain(
    res: var Resources,
    r: var PdfReader,
    source: DrawImage,
    dict: PdfDict,
    owner: Owner,
    count: var ImageCount,
): Samples =
  ## Reads samples whose layout stands in the dictionary. The dictionary is read first: it
  ## says how many bytes to expect, and an image that it rules out is not unpacked.
  source.checkSize()
  result = Samples(
    layout: RawImage(
      width: source.width, height: source.height, components: 1, bitsPerComponent: 1
    ),
    colours: Colours(isStencil: source.isStencil),
  )
  if not source.isStencil:
    let spec = dict.getOrDefault("ColorSpace")
    if res.follow(r, spec).kind == pkNull:
      raise imageError("no colour space")
    result.colours.space = res.readColourSpace(r, spec, owner, count, result.faults)
    result.layout.components = result.colours.space.componentCount
    result.layout.bitsPerComponent = res.bitsOf(r, dict, result.faults)
  result.colours.decode = res.decodeOf(r, dict, result.layout.components)
  let expected = result.layout.sampleBytes(max(0, r.limits.maxDecodedStreamBytes))
  result.bytes = r.unpacked(source.id, (owner, ipData), expected, count).data
  result.layout.decodedRows =
    min(result.layout.height, result.bytes.len div result.layout.rowBytes)

proc decodeJpeg(
    res: Resources, r: var PdfReader, id: PdfRef, owner: Owner, count: var ImageCount
): RawImage =
  ## Unpacks and decodes JPEG data within the limits. The packed data is gone afterwards.
  let
    stream = r.unpacked(id, (owner, ipData), 0, count)
    info = jpegInfo(stream.data)
  if info.width * info.height > r.limits.maxDecodedStreamBytes div info.components:
    raise limitError("maxDecodedStreamBytes")
  let transform = res.follow(r, stream.imageParms.getOrDefault("ColorTransform")).whole
  result = jpegDecode(stream.data, transform, high(int))
  count.add((owner, ipData), result.samples.len, r.limits)

proc spaceFor(
    res: var Resources,
    r: var PdfReader,
    dict: PdfDict,
    components: int,
    owner: Owner,
    count: var ImageCount,
    faults: var set[ImageFault],
): ColorSpace =
  ## The colour space of the dictionary, or that of the packed data itself when there is none
  ## or one of another number of components.
  let
    spec = dict.getOrDefault("ColorSpace")
    isMissing = res.follow(r, spec).kind == pkNull
  result = DeviceGray
  if not isMissing:
    result = res.readColourSpace(r, spec, owner, count, faults)
  if isMissing or result.componentCount != components:
    faults.incl ifOwnColours
    result =
      case components
      of 1: DeviceGray
      of 3: DeviceRgb
      else: DeviceCmyk

proc readJpeg(
    res: var Resources,
    r: var PdfReader,
    source: DrawImage,
    dict: PdfDict,
    owner: Owner,
    count: var ImageCount,
): Samples =
  ## Reads JPEG data, which knows its own size and depth.
  if source.isStencil:
    raise imageError("a stencil of JPEG data")
  result = Samples(layout: res.decodeJpeg(r, source.id, owner, count))
  if result.layout.width != source.width or result.layout.height != source.height:
    result.faults.incl ifSize
  result.colours = Colours(
    space: res.spaceFor(r, dict, result.layout.components, owner, count, result.faults),
    decode: res.decodeOf(r, dict, result.layout.components),
  )

proc entryOf[T: int | bool](
    res: Resources,
    r: var PdfReader,
    parms: PdfDict,
    key: string,
    default: T,
    image: PdfRef,
): T =
  ## An entry of the parameters of an image's filter. `default` stands in for a missing one,
  ## and with a note for one of another kind.
  let
    entry = parms.getOrDefault(key)
    value = res.follow(r, entry)
    read =
      when T is int:
        value.whole
      else:
        if value.kind == pkBool:
          some(value.boolVal)
        else:
          none(bool)
  if read.isNone and entry.kind != pkNull:
    r.addNote(nkDecodeParms, image.num)
  result = read.get(default)

proc faxParams(
    res: Resources, r: var PdfReader, parms: PdfDict, image: PdfRef
): CcittParams =
  template entry(key, default: untyped): untyped =
    res.entryOf(r, parms, key, default, image)

  let standard = CcittParams()
  CcittParams(
    k: entry("K", standard.k),
    endOfLine: entry("EndOfLine", standard.endOfLine),
    encodedByteAlign: entry("EncodedByteAlign", standard.encodedByteAlign),
    columns: entry("Columns", standard.columns),
    rows: entry("Rows", standard.rows),
    endOfBlock: entry("EndOfBlock", standard.endOfBlock),
    blackIs1: entry("BlackIs1", standard.blackIs1),
    damagedRowsBeforeError:
      entry("DamagedRowsBeforeError", standard.damagedRowsBeforeError),
  )

proc decodeFax(
    res: Resources,
    r: var PdfReader,
    source: DrawImage,
    owner: Owner,
    count: var ImageCount,
): RawImage =
  ## Unpacks and decodes the rows of fax data that the image has room for, within the limits.
  ## `samples` ends after them, where `height` says more. The packed data is gone afterwards.
  let stream = r.unpacked(source.id, (owner, ipData), 0, count)
  var params = res.faxParams(r, stream.imageParms, source.id)
  if params.columns < 1:
    raise imageError("fax data with /Columns " & $params.columns)
  # The decoder takes memory for each row it is asked for. No row has less than one bit, so
  # that little data cannot ask for much, whatever size is claimed.
  var rows = min(source.height, 8 * stream.data.len)
  if params.rows > 0 and not params.endOfBlock:
    rows = min(rows, params.rows)
  let rowBytes = (params.columns + 7) div 8
  if rows > r.limits.maxDecodedStreamBytes div rowBytes:
    raise limitError("maxDecodedStreamBytes")
  count.add((owner, ipData), rows * rowBytes, r.limits)
  params.rows = rows
  params.endOfBlock = false # It would read on past `rows`.
  result = ccittDecode(stream.data, params, high(int))
  result.height = source.height

func maxPixels(limits: PdfLimits): int =
  ## The room of the JBIG2 decoder. A pixel counts as a byte, which it becomes as a cell, and
  ## not as a bit: a few bytes of data can keep the decoder busy for each pixel that it may.
  max(0, limits.maxDecodedStreamBytes)

func workBytes(pixels: int64): int =
  ## What pixels that the JBIG2 decoder worked through count as. An image pays for them beside
  ## its rows: few bytes can ask for very many that never show.
  int((pixels + 7) div 8)

template countingRefusal(
    count: var ImageCount,
    part: Counted,
    limits: PdfLimits,
    pixels: int64,
    decoded: untyped,
): untyped =
  ## What the JBIG2 decoder gives. When it raises, the `pixels` that it told count. At its
  ## limit they are only a part of the work, so no less than the limit counts.
  try:
    decoded
  except PdfLimitError:
    count.addRefused(part, max(limits.maxPixels, pixels.workBytes))
    raise limitError("maxDecodedStreamBytes")
  except PdfError:
    # With nothing decoded, it keeps the count of its packed data.
    if pixels > 0:
      count.addRefused(part, pixels.workBytes)
    raise

proc holdGlobals(
    res: Resources,
    r: var PdfReader,
    entry: PdfObject,
    image: PdfRef,
    owner: Owner,
    count: var ImageCount,
): bool =
  ## Whether `count` holds the symbol dictionaries under `/JBIG2Globals` now. They are only
  ## decoded when it held others. What cannot hold any, such as a reference to nothing or to
  ## an image, counts as missing, with a note.
  # The reader gives 0 0 R as null, so no reference is that of an empty `count.globals`.
  result = entry.kind == pkRef and entry.refVal == count.globals.id
  if not result and entry.kind != pkNull:
    let found = res.follow(r, entry)
    if found.kind == pkStream and r.imageFilterOf(found.streamDict).isNone:
      var pixels = 0'i64
      let
        part: Counted = (owner, ipGlobals)
        data = r.unpacked(entry.refVal, part, 0, count).data
        globals = count.countingRefusal(part, r.limits, pixels):
          readGlobals(data, r.limits.maxPixels, pixels)
        bytes = globals.bytes
      count.add(part, bytes + pixels.workBytes, r.limits)
      count.globals = SharedGlobals(id: entry.refVal, value: globals, bytes: bytes)
      result = true
    else:
      r.addNote(nkDecodeParms, image.num)

proc decodeJbig2(
    res: Resources,
    r: var PdfReader,
    source: DrawImage,
    owner: Owner,
    count: var ImageCount,
    faults: var set[ImageFault],
): RawImage =
  ## Unpacks and decodes the page of JBIG2 data within the limits, and leaves out its rows
  ## below the image. The packed data is gone afterwards. In JBIG2 a 1 is black: `jbig2Decode`
  ## has turned the bits, and its 0 is black as in every other image.
  let
    part: Counted = (owner, ipData)
    stream = r.unpacked(source.id, part, 0, count)
    globals = stream.imageParms.getOrDefault("JBIG2Globals")
    isShared = res.holdGlobals(r, globals, source.id, owner, count)
  var pixels = 0'i64
  var picture = count.countingRefusal(part, r.limits, pixels):
    if isShared:
      jbig2Decode(stream.data, r.limits.maxPixels, count.globals.value, pixels)
    else:
      jbig2Decode(stream.data, r.limits.maxPixels, Jbig2Globals(), pixels)
  count.add(part, picture.image.samples.len + pixels.workBytes, r.limits)
  result = move(picture.image)
  if result.height != source.height:
    faults.incl ifSize
    result.height = source.height
    result.decodedRows = min(result.decodedRows, source.height)
  if picture.certainRows < result.decodedRows:
    faults.incl ifUncertain
  if jfRegionCut in picture.faults and result.status == dsCut:
    # Perhaps cut and perhaps whole: of the rows that show, `ifUncertain` tells it.
    result.status = dsWhole
  if jfPageRepeated in picture.faults:
    faults.incl ifSamples # The other pages are not shown.

func crop(layout: var RawImage, width: int) =
  ## Leaves the first `width` pixels of each row that is there.
  let before = layout.rowBytes
  layout.width = width
  let after = layout.rowBytes
  for row in 1 ..< layout.decodedRows:
    for i in 0 ..< after:
      layout.samples[row * after + i] = layout.samples[row * before + i]
  layout.samples.setLen(layout.decodedRows * after)

proc readBits(
    res: var Resources,
    r: var PdfReader,
    source: DrawImage,
    filter: FilterKind,
    dict: PdfDict,
    owner: Owner,
    count: var ImageCount,
): Samples =
  ## Reads fax or JBIG2 data, which has one bit a pixel and its own width. Rows that are wider
  ## than the image are often only filled up to a whole byte, so what is beyond it is cut off.
  ## A stencil has no colours and need not say its bits.
  source.checkSize()
  result = Samples()
  result.layout =
    if filter == fkCcitt:
      res.decodeFax(r, source, owner, count)
    else:
      res.decodeJbig2(r, source, owner, count, result.faults)
  if result.layout.width != source.width:
    result.faults.incl ifSize
    if result.layout.width > source.width:
      result.layout.crop(source.width)
  result.colours =
    Colours(isStencil: source.isStencil, decode: res.decodeOf(r, dict, 1))
  if not source.isStencil:
    if res.follow(r, dict.getOrDefault("BitsPerComponent")).whole != some(1):
      result.faults.incl ifBits
    result.colours.space = res.spaceFor(r, dict, 1, owner, count, result.faults)

proc readSamples*(
    res: var Resources,
    r: var PdfReader,
    source: DrawImage,
    dict: PdfDict,
    owner: Owner,
    count: var ImageCount,
): Samples =
  ## Unpacks what the file holds for an image or a mask.
  let filter = r.imageFilterOf(dict)
  if filter.isNone:
    result = res.readPlain(r, source, dict, owner, count)
  elif filter.get == fkDct:
    result = res.readJpeg(r, source, dict, owner, count)
  elif filter.get in {fkCcitt, fkJbig2}:
    result = res.readBits(r, source, filter.get, dict, owner, count)
  else:
    refuse($filter.get)
  result.check(r.limits)
  if result.layout.decodedRows < result.layout.height or result.layout.status != dsWhole:
    result.faults.incl ifSamples
