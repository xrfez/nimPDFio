## Reads an image XObject of a file as gray or RGB, halved as often as a view of it needs.

import std/[math, options, tables]
import ../[filters, limits, objects, reader]
import ../images/[dct, raw]
import ../paint/[color, images, planes]
from ../xref import refuse
from ./list import DrawImage
from ./resources import
  Resources, budget, find, follow, initResources, number, takeColour
from ./spaces import paints, readSpace, value

export planes

const BandPixels = 64 * 1024
  ## Pixels converted at a time, so that they stay in the cache.

type
  Colours = object ## How the samples of an image become colours.
    space: ColorSpace
    decode: seq[float64] ## As `decodeImage` and `decodeStencil` take it.
    isStencil: bool

  ImageCount* = object
    ## What the images of one page have unpacked to, held against `maxImageBytes`. Start one
    ## for each page, and hand it to every `readImage` of that page for as long as the page
    ## is shown.
    sizes: Table[PdfRef, int] ## The unpacked bytes of each image that was read.
    bytes: int64 ## Their sum, and what refused images had unpacked.

func imageError(message: string): ref PdfSyntaxError =
  result = newException(PdfSyntaxError, "PDF image: " & message)
  result.offset = -1

func whole(value: PdfObject): Option[int] =
  ## The number, when it is a whole one of 32 bits.
  result = none(int)
  let number = value.number
  if number.isSome:
    let written = number.get
    if written == written.trunc and abs(written) <= float64(high(int32)):
      result = some(int(written))

# What the images of a page unpack to

func bytes*(count: ImageCount): int64 {.inline.} =
  ## The unpacked bytes counted so far, those of refused images included.
  count.bytes

proc add(count: var ImageCount, id: PdfRef, bytes: Natural, limits: PdfLimits) =
  ## Counts what the image `id` unpacks to. Counted again, only what is more than before adds
  ## to it. Raises `PdfLimitError` when that passes `maxImageBytes`, and from then on for
  ## each image that is not counted yet, so that a call with 0 bytes tells before the work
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
      count.sizes.del(id)
  if not fits:
    raise limitError("maxImageBytes")

proc addRefused(count: var ImageCount, id: PdfRef, bytes: Natural) =
  ## Counts what the data of the image `id` had unpacked to when it was refused. The image
  ## is not remembered as read: asked for again, it counts again.
  count.bytes += min(int64(bytes), high(int64) - count.bytes) # No limit can overflow it.
  count.sizes.del(id)

proc unpacked(
    r: var PdfReader, id: PdfRef, sizeHint: Natural, count: var ImageCount
): StreamData =
  ## Undoes the byte filters of the image's data and counts what they give. Data refused at
  ## `maxDecodedStreamBytes` had unpacked to that much, which counts as well: a page of
  ## such images would else never reach `maxImageBytes`.
  try:
    result = r.decodedForImage(id, sizeHint)
  except PdfLimitError as error:
    if error.limit == "maxDecodedStreamBytes":
      count.addRefused(id, max(0, r.limits.maxDecodedStreamBytes))
    raise
  count.add(id, result.data.len, r.limits)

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

proc paletteTable(res: Resources, r: var PdfReader, entry: PdfObject): seq[byte] =
  ## The colours of an Indexed space, which are a string or a stream.
  let found = res.budget.find(r, entry)
  case found.value.kind
  of pkString:
    result = @(found.value.strVal.toOpenArrayByte(0, found.value.strVal.high))
  of pkStream:
    result = r.decoded(found.id)
    res.budget.takeColour(r, result.len)
  else:
    raise imageError("Indexed colour space without a table")

proc readPalette(
    res: var Resources,
    r: var PdfReader,
    parts: openArray[PdfObject],
    faults: var set[ImageFault],
): ColorSpace =
  ## Reads `[/Indexed base highest table]`.
  if parts.len < 4:
    raise imageError("Indexed colour space with fewer than four entries")
  let
    base = res.readSpace(r, parts[1])
    table = res.paletteTable(r, parts[3])
    written = res.follow(r, parts[2]).whole
    # Without the highest index the table says how many colours there are.
    highest = written.get(table.len div base.value.componentCount - 1)
  result = initIndexed(base.value, highest, table)
  if written.isNone or base.adjusted or result.mends != {}:
    faults.incl ifColourSpace

proc readColourSpace(
    res: var Resources, r: var PdfReader, spec: PdfObject, faults: var set[ImageFault]
): ColorSpace =
  ## Reads the colour space of an image. `readSpace` knows no Indexed one.
  let
    direct = res.follow(r, spec)
    family =
      if direct.kind == pkArray and direct.arrayVal.len > 0:
        res.follow(r, direct.arrayVal[0])
      else:
        toPdf()
  if family.kind == pkName and string(family.nameVal) in ["Indexed", "I"]:
    if string(family.nameVal) == "I": # Meant for inline images.
      faults.incl ifColourSpace
    result = res.readPalette(r, direct.arrayVal, faults)
  else:
    let space = res.readSpace(r, spec)
    if not space.paints:
      raise imageError("the ink None paints nothing")
    if space.adjusted:
      faults.incl ifColourSpace
    result = space.value

# From samples to cells

func rowBytes(layout: RawImage): int =
  (layout.width * layout.components * layout.bitsPerComponent + 7) div 8

func band(layout: RawImage, samples: openArray[byte], top, rows: int): RawImage =
  ## Some rows of the image, as an image of their own.
  let size = layout.rowBytes
  RawImage(
    width: layout.width,
    height: rows,
    components: layout.components,
    bitsPerComponent: layout.bitsPerComponent,
    samples: substr(samples.toOpenArrayChar(top * size, (top + rows) * size - 1)),
    decodedRows: rows,
  )

proc pixels(
    colours: Colours, rows: sink RawImage, faults: var set[ImageFault]
): seq[byte] =
  ## The colours of some rows, or the coverage by a stencil.
  var decoded =
    if colours.isStencil:
      decodeStencil(rows, colours.decode, high(int))
    else:
      decodeImage(rows, colours.space, colours.decode, [], high(int))
  if imDecode in decoded.mends:
    faults.incl ifDecode
  if imColors in decoded.mends:
    faults.incl ifColours
  result =
    if colours.isStencil:
      move(decoded.alpha)
    else:
      move(decoded.pixels)

proc reduce(
    image: var ReducedImage,
    layout: RawImage,
    samples: openArray[byte],
    colours: Colours,
    halvings: Natural,
    limits: PdfLimits,
) =
  ## Converts and halves the first `decodedRows` rows, a band at a time. `layout` says how
  ## `samples` are laid out and holds none itself.
  let
    rows = layout.decodedRows
    channels = if colours.isStencil or colours.space.kind == csGray: 1 else: 3
  if rows < 1:
    raise imageError("no whole row of data")
  if layout.width > limits.maxPredictorRowBytes div max(channels, layout.components):
    raise limitError("maxPredictorRowBytes")
  let
    times = usableHalvings(layout.width, layout.height, halvings)
    cells = cellsOf(layout.width, times) * cellsOf(rows, times)
  # Packed samples can grow: one bit of a palette becomes 3 bytes.
  if cells > limits.maxDecodedStreamBytes div channels:
    raise limitError("maxDecodedStreamBytes")
  if rows < layout.height or layout.status != dsWhole:
    image.faults.incl ifSamples
  image.rows = rows
  var builder = initPlaneBuilder(layout.width, layout.height, rows, channels, times)
  let bandRows = clamp(BandPixels div layout.width, 1, rows)
  for top in countup(0, rows - 1, bandRows):
    let size = min(bandRows, rows - top)
    builder.add colours.pixels(layout.band(samples, top, size), image.faults)
  if colours.isStencil:
    image.alpha = builder.finish()
  else:
    image.colour = builder.finish()

# The two ways that samples are stored

func sampleBytes(layout: RawImage, limit: Natural): int =
  ## The bytes of all rows of the image, or `limit` where they are more.
  # Compared before it is multiplied: the product of a claimed size can overflow.
  if layout.height > limit div layout.rowBytes:
    limit
  else:
    layout.height * layout.rowBytes

proc readPlain(
    res: var Resources,
    r: var PdfReader,
    source: DrawImage,
    dict: PdfDict,
    halvings: Natural,
    count: var ImageCount,
): ReducedImage =
  ## Reads samples whose layout stands in the dictionary. The dictionary is read first: it
  ## says how many bytes to expect, and an image that it rules out is not unpacked.
  result = ReducedImage()
  if source.width < 1 or source.height < 1:
    raise imageError("size of " & $source.width & " x " & $source.height)
  var
    layout = RawImage(
      width: source.width, height: source.height, components: 1, bitsPerComponent: 1
    )
    colours = Colours(isStencil: source.isStencil)
  if not source.isStencil:
    let spec = dict.getOrDefault("ColorSpace")
    if res.follow(r, spec).kind == pkNull:
      raise imageError("no colour space")
    colours.space = res.readColourSpace(r, spec, result.faults)
    layout.components = colours.space.componentCount
    layout.bitsPerComponent = res.bitsOf(r, dict, result.faults)
  colours.decode = res.decodeOf(r, dict, layout.components)
  let
    expected = layout.sampleBytes(max(0, r.limits.maxDecodedStreamBytes))
    stream = r.unpacked(source.id, expected, count)
  layout.decodedRows = min(layout.height, stream.data.len div layout.rowBytes)
  result.reduce(layout, stream.data, colours, halvings, r.limits)

proc decodeJpeg(
    res: Resources, r: var PdfReader, id: PdfRef, count: var ImageCount
): RawImage =
  ## Unpacks and decodes JPEG data within the limits. The packed data is gone afterwards.
  let
    stream = r.unpacked(id, 0, count)
    info = jpegInfo(stream.data)
  if info.width * info.height > r.limits.maxDecodedStreamBytes div info.components:
    raise limitError("maxDecodedStreamBytes")
  let transform = res.follow(r, stream.imageParms.getOrDefault("ColorTransform")).whole
  result = jpegDecode(stream.data, transform, high(int))
  count.add(id, result.samples.len, r.limits)

proc jpegSpace(
    res: var Resources,
    r: var PdfReader,
    dict: PdfDict,
    components: int,
    faults: var set[ImageFault],
): ColorSpace =
  ## The colour space of the dictionary, or that of the JPEG data itself when there is none
  ## or one of another number of components.
  let
    spec = dict.getOrDefault("ColorSpace")
    isMissing = res.follow(r, spec).kind == pkNull
  result = DeviceGray
  if not isMissing:
    result = res.readColourSpace(r, spec, faults)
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
    halvings: Natural,
    count: var ImageCount,
): ReducedImage =
  ## Reads JPEG data, which knows its own size and depth.
  result = ReducedImage()
  if source.isStencil:
    raise imageError("a stencil of JPEG data")
  var layout = res.decodeJpeg(r, source.id, count)
  let samples = move(layout.samples)
  if layout.width != source.width or layout.height != source.height:
    result.faults.incl ifSize
  let colours = Colours(
    space: res.jpegSpace(r, dict, layout.components, result.faults),
    decode: res.decodeOf(r, dict, layout.components),
  )
  result.reduce(
    layout, samples.toOpenArrayByte(0, samples.high), colours, halvings, r.limits
  )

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
  ## `notes` of the reader. Soft masks, stencil masks and colour keys are not read yet: the
  ## image comes without, with the fault `ifMask`.
  ##
  ## The unpacked image is held once during the call, beside its packed data and its cells;
  ## twice where a predictor packed it, and half as much again for a JPEG. JPEG data has its
  ## own size, which counts, and without a fitting `/ColorSpace` its own colours, too.
  ##
  ## `count` adds up what the images of one page unpack to: start an `ImageCount` for each
  ## page. An image counts the first time that it is read, so that reading it again, halved
  ## otherwise or after it was dropped, takes nothing of the limit. Nothing of an image stays
  ## in the reader, which only takes the notes.
  ##
  ## Raises a `PdfError` for an image that is to be left out; others can still be read. That is
  ## `PdfUnsupportedError` for JPEG 2000, CCITT and JBIG2 data, whose `feature` is the name of
  ## the filter, and like `decodedForImage` and `readSpace` for other filters and colour spaces.
  ## `PdfSyntaxError` when no whole row can be read, and without a size or a colour space.
  ## `PdfLimitError` for the image whose data takes `count` past `maxImageBytes`, and from
  ## then on for each image not read before, which is then not unpacked; when a row takes
  ## more than `maxPredictorRowBytes` with 8 bits a component; and when the samples or the
  ## cells take more than `maxDecodedStreamBytes`. Samples refused at that limit count with
  ## it, each time that they are asked for.
  count.add(image.id, 0, r.limits)
  var res = initResources(PdfDict())
  let
    dict = res.dictionary(r, image.id)
    filter = r.imageFilterOf(dict)
  if filter.isNone:
    result = res.readPlain(r, image, dict, halvings, count)
  elif filter.get == fkDct:
    result = res.readJpeg(r, image, dict, halvings, count)
  else:
    refuse($filter.get)
  for key in ["SMask", "Mask"]:
    if dict.getOrDefault(key).kind != pkNull:
      result.faults.incl ifMask
