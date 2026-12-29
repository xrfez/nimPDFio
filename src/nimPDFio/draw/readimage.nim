## Reads an image XObject of a file as gray or RGB, halved as often as a view of it needs,
## and with it what of it is seen through: its soft mask, the image of grays that `/SMask`
## names, or the colour key, the range of samples that `/Mask` holds.

import std/[math, options, tables]
import ../[filters, limits, objects, reader]
import ../images/[ccitt, dct, raw]
import ../paint/[color, images, planes]
from ../read/unpack import imageFilterOf
from ../xref import refuse
from ./list import DrawImage
from ./resources import
  Resources, budget, colourBytes, find, follow, initResources, number, whole
from ./spaces import paints, readSpace, value

export planes

const BandPixels = 64 * 1024
  ## Pixels converted at a time, so that they stay in the cache.

type
  Colours = object ## How the samples of an image become colours.
    space: ColorSpace
    decode: seq[float64] ## As `decodeImage` and `decodeStencil` take it.
    key: seq[float64]
      ## The samples that are seen through, as `decodeImage` takes them. Empty when it would
      ## leave out none.
    isStencil: bool

  Samples = object ## What a file holds for an image, unpacked but not converted.
    layout: RawImage ## How the samples lie. Those of a JPEG or a fax are in it.
    bytes: seq[byte] ## All others. The layout then holds none.
    colours: Colours
    faults: set[ImageFault] ## What was worked around so far.

  Fineness = object ## How small the cells of an image are asked for.
    isCounted: bool
    halvings: int ## Counted for the image itself.
    extra: range[0 .. MaxHalvings]
      ## Beyond the halvings that the picture needs, for each plane.
    sides: PictureSides ## Otherwise: how large a picture shows it.

  ImagePart = enum ## What is unpacked for an image.
    ipData ## Its own stream.
    ipColours ## What its colour space needs, such as the table of a palette.

  Owner = tuple[image: PdfRef, isMask: bool]
    ## What a stream is unpacked for: an image itself, or its soft mask. A mask counts for
    ## each image that names it, as each of them unpacks it.

  Counted = tuple[owner: Owner, part: ImagePart]
    ## The parts count apart: either can be refused where the other was read, and a JPEG or
    ## a fax is unpacked before its colour space is read, other data after it.

  ImageCount* = object
    ## What the images of one page have unpacked to, held against `maxImageBytes`. Start one
    ## for each page, and hand it to every `readImage` of that page for as long as the page
    ## is shown.
    sizes: Table[Counted, int] ## The unpacked bytes of each part that was read.
    bytes: int64 ## Their sum, and what refused parts had unpacked.

func imageError(message: string): ref PdfSyntaxError =
  result = newException(PdfSyntaxError, "PDF image: " & message)
  result.offset = -1

# What the images of a page unpack to

func bytes*(count: ImageCount): int64 {.inline.} =
  ## The unpacked bytes counted so far, those of refused images included.
  count.bytes

proc forget(count: var ImageCount, owner: Owner) =
  ## Drops both parts of a refused image or mask, which then counts again when it is asked
  ## for. A part left behind would be unpacked again and again and count nothing. What was
  ## counted stays. An image that shows without its mask is still one that was read.
  count.sizes.del((owner, ipData))
  count.sizes.del((owner, ipColours))

proc add(count: var ImageCount, id: Counted, bytes: Natural, limits: PdfLimits) =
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

proc unpacked(
    r: var PdfReader, id: PdfRef, owner: Owner, sizeHint: Natural, count: var ImageCount
): StreamData =
  ## Undoes the byte filters of the data `id` and counts what they give. Data refused at
  ## `maxDecodedStreamBytes` had unpacked to that much, which counts as well: a page of
  ## such images would else never reach `maxImageBytes`.
  try:
    result = r.decodedForImage(id, sizeHint)
  except PdfLimitError as error:
    if error.limit == "maxDecodedStreamBytes":
      count.addRefused((owner, ipData), max(0, r.limits.maxDecodedStreamBytes))
    raise
  count.add((owner, ipData), result.data.len, r.limits)

# What the dictionary says

proc dictionary(res: Resources, r: var PdfReader, id: PdfRef): PdfDict =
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

# From samples to cells

func rowBytes(layout: RawImage): int =
  (layout.width * layout.components * layout.bitsPerComponent + 7) div 8

func channels(samples: Samples): int =
  if samples.colours.isStencil or samples.colours.space.kind == csGray: 1 else: 3

func check(samples: Samples, limits: PdfLimits) =
  ## Refuses samples without a whole row, or whose rows take too much room to convert.
  if samples.layout.decodedRows < 1:
    raise imageError("no whole row of data")
  if samples.layout.width >
      limits.maxPredictorRowBytes div max(samples.channels, samples.layout.components):
    raise limitError("maxPredictorRowBytes")

func band(samples: Samples, top, rows: int): RawImage =
  ## Some rows of the image, as an image of their own.
  let
    size = samples.layout.rowBytes
    first = top * size
    last = first + rows * size - 1
  RawImage(
    width: samples.layout.width,
    height: rows,
    components: samples.layout.components,
    bitsPerComponent: samples.layout.bitsPerComponent,
    samples:
      if samples.bytes.len > 0:
        substr(samples.bytes.toOpenArrayChar(first, last))
      else:
        samples.layout.samples.substr(first, last),
    decodedRows: rows,
  )

iterator bands(samples: Samples): tuple[top, rows: int] =
  ## Cuts the rows that are there into pieces to convert.
  let
    rows = samples.layout.decodedRows
    size = clamp(BandPixels div samples.layout.width, 1, rows)
  for top in countup(0, rows - 1, size):
    yield (top, min(size, rows - top))

proc converted(samples: var Samples, top, rows: int): DecodedImage =
  ## The colours of some rows, and what a colour key leaves of them, or the coverage by a
  ## stencil.
  let band = samples.band(top, rows)
  result =
    if samples.colours.isStencil:
      decodeStencil(band, samples.colours.decode, high(int))
    else:
      decodeImage(
        band,
        samples.colours.space,
        samples.colours.decode,
        samples.colours.key,
        high(int),
      )
  if imDecode in result.mends:
    samples.faults.incl ifDecode
  if imColors in result.mends:
    samples.faults.incl ifColours

proc alphaRows(mask: var Samples, top, rows: int): seq[byte] =
  ## Some rows of a mask that has the size of its image. Where its data ends they are opaque.
  let there = clamp(mask.layout.decodedRows - top, 0, rows)
  result =
    if there > 0:
      mask.converted(top, there).pixels
    else:
      @[]
  let first = result.len
  result.setLen(rows * mask.layout.width)
  for i in first ..< result.len:
    result[i] = 255

func halvingsOf(samples: Samples, sides: PictureSides, extra: Natural): int =
  let (width, height) = (samples.layout.width, samples.layout.height)
  usableHalvings(width, height, sides.halvingsFor(width, height) + extra)

func hasSizeOf(mask, samples: Samples): bool =
  mask.layout.width == samples.layout.width and
    mask.layout.height == samples.layout.height

proc reduce(
    image: var ReducedImage,
    samples, mask: var Samples,
    sides: PictureSides,
    extra: Natural,
    limits: PdfLimits,
) =
  ## Converts and halves the rows that are there, a band at a time. A mask of the same size
  ## goes with them, and so does what a colour key says of each pixel. A mask without rows
  ## is none.
  let
    (width, height) = (samples.layout.width, samples.layout.height)
    rows = samples.layout.decodedRows
    channels = samples.channels
    times = samples.halvingsOf(sides, extra)
    hasKey = samples.colours.key.len > 0
    kind =
      if hasKey or (mask.layout.decodedRows > 0 and mask.hasSizeOf(samples)):
        bkByAlpha
      else:
        bkOpaque
  # Packed samples can grow: one bit of a palette becomes 3 bytes.
  if cellsOf(width, times) * cellsOf(rows, times) >
      limits.maxDecodedStreamBytes div channels:
    raise limitError("maxDecodedStreamBytes")
  image.rows = rows
  image.alphaIsShape = hasKey
  var builder = initPlaneBuilder(width, height, rows, channels, times, kind)
  for top, size in samples.bands:
    let band = samples.converted(top, size)
    if samples.colours.isStencil:
      builder.add band.alpha
    elif hasKey:
      builder.add(band.pixels, band.alpha)
    elif kind == bkByAlpha:
      builder.add(band.pixels, mask.alphaRows(top, size))
    else:
      builder.add band.pixels
  if samples.colours.isStencil:
    image.alpha = builder.finish()
  elif kind == bkByAlpha:
    image.colour = builder.finish(image.alpha)
  else:
    image.colour = builder.finish()

proc reduceAlone(mask: var Samples, sides: PictureSides, extra: Natural): Plane =
  ## The same for a mask of another size than its image, by its own size.
  var builder = initPlaneBuilder(
    mask.layout.width,
    mask.layout.height,
    mask.layout.decodedRows,
    1,
    mask.halvingsOf(sides, extra),
    bkMask,
  )
  for top, size in mask.bands:
    builder.add mask.converted(top, size).pixels
  result = builder.finish()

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
  result.bytes = r.unpacked(source.id, owner, expected, count).data
  result.layout.decodedRows =
    min(result.layout.height, result.bytes.len div result.layout.rowBytes)

proc decodeJpeg(
    res: Resources, r: var PdfReader, id: PdfRef, owner: Owner, count: var ImageCount
): RawImage =
  ## Unpacks and decodes JPEG data within the limits. The packed data is gone afterwards.
  let
    stream = r.unpacked(id, owner, 0, count)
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
  ## The colour space of the dictionary, or that of the JPEG or fax data itself when there is
  ## none or one of another number of components.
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
  let stream = r.unpacked(source.id, owner, 0, count)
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

func crop(layout: var RawImage, width: int) =
  ## Leaves the first `width` pixels of each row that is there.
  let before = layout.rowBytes
  layout.width = width
  let after = layout.rowBytes
  for row in 1 ..< layout.decodedRows:
    for i in 0 ..< after:
      layout.samples[row * after + i] = layout.samples[row * before + i]
  layout.samples.setLen(layout.decodedRows * after)

proc readFax(
    res: var Resources,
    r: var PdfReader,
    source: DrawImage,
    dict: PdfDict,
    owner: Owner,
    count: var ImageCount,
): Samples =
  ## Reads fax data, which has one bit a pixel and its own width. Rows that are wider than
  ## the image are often only filled up to a whole byte, so what is beyond it is cut off.
  source.checkSize()
  result = Samples(layout: res.decodeFax(r, source, owner, count))
  if result.layout.width != source.width:
    result.faults.incl ifSize
    if result.layout.width > source.width:
      result.layout.crop(source.width)
  if res.follow(r, dict.getOrDefault("BitsPerComponent")).whole != some(1):
    result.faults.incl ifBits
  result.colours = Colours(
    space: res.spaceFor(r, dict, 1, owner, count, result.faults),
    decode: res.decodeOf(r, dict, 1),
  )

proc readSamples(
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
  elif filter.get == fkCcitt and not source.isStencil:
    result = res.readFax(r, source, dict, owner, count)
  else:
    refuse($filter.get)
  result.check(r.limits)
  if result.layout.decodedRows < result.layout.height or result.layout.status != dsWhole:
    result.faults.incl ifSamples

# What is seen through

proc readColourKey(
    res: Resources, r: var PdfReader, entry: PdfObject, samples: var Samples
) =
  ## Takes the colour key from what `/Mask` leads to: the lowest and the highest sample of each
  ## component that is seen through. Raises a `PdfError` for what is no key, such as a
  ## stencil mask. One that no sample can meet hides nothing.
  let
    numbers = res.follow(r, entry)
    needed = 2 * samples.layout.components
    highest = float64((1 shl samples.layout.bitsPerComponent) - 1)
  if numbers.kind != pkArray or numbers.arrayVal.len < needed or
      numbers.arrayVal.len mod 2 == 1:
    raise imageError("no colour key")
  var
    key: seq[float64] = @[]
    isMended = numbers.arrayVal.len > needed
    hidesNothing = false
  for i in countup(0, needed - 1, 2):
    let
      least = res.follow(r, numbers.arrayVal[i])
      greatest = res.follow(r, numbers.arrayVal[i + 1])
    if least.number.isNone or greatest.number.isNone:
      raise imageError("a colour key that is no list of numbers")
    isMended = isMended or pkReal in {least.kind, greatest.kind}
    let
      # The whole numbers from the one to the other: `decodeImage` would cut fractions off.
      low = clamp(least.number.get.ceil, 0.0, highest + 1)
      high = clamp(greatest.number.get.floor, -1.0, highest)
    hidesNothing = hidesNothing or low > high
    key.add [low, high]
  if not hidesNothing:
    samples.colours.key = move(key)
  if isMended:
    samples.faults.incl ifMaskMended

proc readSoftMask(
    r: var PdfReader,
    entry: PdfObject,
    image: PdfRef,
    samples: Samples,
    count: var ImageCount,
): Samples =
  ## Unpacks the soft mask that `/SMask` of an image leads to. Raises a `PdfError` for one that
  ## cannot be used. That never depends on how small its cells are to be: the mask would
  ## else come and go with the view.
  # Resources of its own: the bytes of a colour space add up in them.
  var
    res = initResources(PdfDict())
    found = res.budget.find(r, entry)
  if found.value.kind != pkStream or found.id == image:
    raise imageError("no soft mask")
  let
    dict = move(found.value.streamDict)
    width = res.follow(r, dict.getOrDefault("Width")).whole.get(0)
    height = res.follow(r, dict.getOrDefault("Height")).whole.get(0)
    stencil = res.follow(r, dict.getOrDefault("ImageMask"))
  if stencil.kind == pkBool and stencil.boolVal:
    # Its 0 shows, that of a soft mask hides.
    raise imageError("a stencil for a soft mask")
  let owner: Owner = (image, true)
  count.add((owner, ipData), 0, r.limits)
  result = res.readSamples(
    r,
    DrawImage(id: found.id, width: int32(width), height: int32(height)),
    dict,
    owner,
    count,
  )
  if result.colours.space.kind == csCalGray:
    result.colours.space = DeviceGray # Its numbers are shares, whatever light they mean.
  if result.colours.space.kind != csGray:
    raise imageError("a soft mask that is not gray")
  if not result.hasSizeOf(samples) and
      result.layout.width > r.limits.maxDecodedStreamBytes div result.layout.decodedRows:
    raise limitError("maxDecodedStreamBytes")
  if res.follow(r, dict.getOrDefault("Matte")).kind != pkNull:
    result.faults.incl ifMatte

func addFaults(image: var ReducedImage, samples, mask: Samples) =
  image.faults = image.faults + samples.faults
  if ifMatte in mask.faults:
    image.faults.incl ifMatte
  if mask.faults - {ifMatte} != {}:
    image.faults.incl ifMaskMended

# Whole images

func sidesOf(asked: Fineness, layout: RawImage): PictureSides =
  if asked.isCounted:
    sidesFor(layout.width, layout.height, asked.halvings)
  else:
    asked.sides

proc read(
    r: var PdfReader, image: DrawImage, asked: Fineness, count: var ImageCount
): ReducedImage =
  let owner: Owner = (image.id, false)
  count.add((owner, ipData), 0, r.limits)
  var res = initResources(PdfDict())
  let dict = res.dictionary(r, image.id)
  var
    samples = res.readSamples(r, image, dict, owner, count)
    mask = Samples()
  result = ReducedImage()
  let
    softMask = dict.getOrDefault("SMask")
    other = dict.getOrDefault("Mask")
    isMasked = softMask.kind != pkNull or other.kind != pkNull
  if isMasked and image.isStencil:
    result.faults.incl ifMask
  elif isMasked:
    try:
      if softMask.kind != pkNull:
        mask = r.readSoftMask(softMask, image.id, samples, count)
      else:
        res.readColourKey(r, other, samples)
    except PdfError:
      result.faults.incl ifMask
  let sides = asked.sidesOf(samples.layout)
  result.reduce(samples, mask, sides, asked.extra, r.limits)
  if mask.layout.decodedRows > 0 and not mask.hasSizeOf(samples):
    result.alpha = mask.reduceAlone(sides, asked.extra)
    # Kept with the image, as `rows` is: a later plan must not use `fullHeight`.
    result.maskRows = mask.layout.decodedRows
  result.addFaults(samples, mask)

proc readImage*(
    r: var PdfReader, image: DrawImage, halvings: Natural, count: var ImageCount
): ReducedImage =
  ## Reads an image that a drawing list names as a source, and halves it `halvings` times. It
  ## stops at a single cell and at `MaxHalvings`; `Plane.halvings` says how often it halved.
  ##
  ## DeviceGray stays gray, every other colour space becomes red, green and blue. A stencil
  ## gives its coverage. Colours are converted as `decodeImage` does it, `/Decode` included.
  ## Rows without data are not made up: `ReducedImage.rows` says where the data ends. Other
  ## things that were worked around are in `faults`, and those of the packed data in the
  ## `notes` of the reader.
  ##
  ## The soft mask under `/SMask` comes as `ReducedImage.alpha`. One of another size than the
  ## image is halved as a picture needs it in which the image is halved so. One that cannot be
  ## used, for whatever reason, leaves the image whole, with the fault `ifMask`: a reference to
  ## nothing, the image itself, a mask that is not gray, that cannot be read or that passes a
  ## limit. Rows that a mask has no data for are opaque. One of another size keeps the rows
  ## its stream had in `maskRows`. Its other faults are worked around as those of an image
  ## are: `ifMaskMended` tells of both. A mask's own mask is not looked at. `/Matte` is not
  ## taken out of the colours yet, `ifMatte`.
  ##
  ## A colour key, an array under `/Mask`, gives an alpha as well, of the size of the image: 0
  ## where every sample of a pixel lies in the range of its component, 255 elsewhere, and
  ## sets `ReducedImage.alphaIsShape`. The samples are those of the file, before `/Decode` and
  ## before any halving, all 16 bits of them; those of a JPEG or a fax as they are decoded. Of
  ## an Indexed space it is the index. A key that no sample can meet hides nothing, and the
  ## image then has no alpha. One with numbers too many, or with reals, which are taken as they
  ## are, has the fault `ifMaskMended`; one with too few, an odd count, or anything else in it
  ## is not used: `ifMask`. So is a stencil mask, a stream under `/Mask`, which is not read yet.
  ## Beside `/SMask`, used or not, `/Mask` does not count.
  ##
  ## The unpacked image and its unpacked mask are held once during the call, beside the
  ## packed data and the cells; one that a predictor packed is held twice, and a JPEG takes
  ## half as much again. JPEG data has its own size, which counts, and without a fitting
  ## `/ColorSpace` its own colours, too. So does fax data, which is gray with one bit a pixel,
  ## whatever `/BitsPerComponent` says, `ifBits`. It has a width of its own, `/Columns`: a wider
  ## row is cut to the image's width, and a narrower one is the whole width of the image, both
  ## `ifSize`. The height is that of the image. An entry of its `/DecodeParms` that is of a
  ## wrong kind counts as missing, with the note `nkDecodeParms`.
  ##
  ## `count` adds up what the images of one page unpack to: start an `ImageCount` for each
  ## page. An image counts the first time that it is read, so that reading it again, halved
  ## otherwise or after it was dropped, takes nothing of the limit. A soft mask counts
  ## for each image that names it, as each of them unpacks it. What the colour space of
  ## either took of `maxColourBytes`, above all the unpacked table of a
  ## palette, counts with it.
  ## Nothing of an image stays in the reader, which only takes the notes and keeps a colour
  ## space that a reference leads to, as `readSpace` says.
  ##
  ## Raises a `PdfError` for an image that is to be left out; others can still be read. That is
  ## `PdfUnsupportedError` for JPEG 2000 and JBIG2 data and for a stencil of fax data, whose
  ## `feature` is the name of the filter, and like `decodedForImage` and `readSpace` for other
  ## filters and colour spaces.
  ## `PdfSyntaxError` when no whole row can be read, and without a size or a colour space.
  ## `PdfLimitError` for the image whose data or colour space takes `count` past
  ## `maxImageBytes`, and from then on for each image not read before, which is then not
  ## unpacked; when a row takes more than `maxPredictorRowBytes` with 8 bits a component;
  ## and when the samples or the cells take more than `maxDecodedStreamBytes`. Samples
  ## refused at that limit count with it, each time that they are asked for, and so does
  ## what a colour space had unpacked when it was refused. An image refused for its data or
  ## its colour space, or one that no longer fits the count, is forgotten whole.
  r.read(image, Fineness(isCounted: true, halvings: halvings), count)

proc readImage*(
    r: var PdfReader,
    image: DrawImage,
    sides: PictureSides,
    count: var ImageCount,
    extra: range[0 .. MaxHalvings],
): ReducedImage =
  ## Reads at the fineness of a picture of these sides, with `extra` additional halvings
  ## for each plane, up to the single-cell and `MaxHalvings` limits.
  r.read(image, Fineness(sides: sides, extra: extra), count)

proc readImage*(
    r: var PdfReader, image: DrawImage, sides: PictureSides, count: var ImageCount
): ReducedImage =
  ## The same for a picture that shows the image with these sides: it is halved until 2 to 4
  ## of its cells lie under a pixel, and so is a soft mask of another size, by its own.
  r.readImage(image, sides, count, 0)
