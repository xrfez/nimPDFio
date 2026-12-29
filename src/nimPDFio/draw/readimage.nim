## Reads an image XObject of a file as gray or RGB, halved as often as a view of it needs,
## and with it what of it is seen through: its soft mask, the image of grays that `/SMask`
## names, or the colour key, the range of samples that `/Mask` holds.

import std/[math, options]
import ../[limits, objects, reader]
import ../images/raw
import ../paint/[color, images, planes]
import ./imagesamples
from ./list import DrawImage
from ./resources import
  Resources, ValueBudget, budget, find, follow, initResources, number, whole

export planes
export ImageCount, bytes, dropGlobals, globalsBytes

const BandPixels = 64 * 1024
  ## Pixels converted at a time, so that they stay in the cache.

type Fineness = object ## How small the cells of an image are asked for.
  isCounted: bool
  halvings: int ## Counted for the image itself.
  extra: range[0 .. MaxHalvings]
    ## Beyond the halvings that the picture needs, for each plane.
  sides: PictureSides ## Otherwise: how large a picture shows it.

# From samples to cells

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
        samples.colours.tints,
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
    tints: TintBudget,
): Samples =
  ## Unpacks the soft mask that `/SMask` of an image leads to. Raises a `PdfError` for one that
  ## cannot be used. That never depends on how small its cells are to be: the mask would
  ## else come and go with the view.
  # Resources of its own: the bytes of a colour space add up in them.
  var
    res = initResources(PdfDict(), ValueBudget(tints: tints))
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
    r: var PdfReader,
    image: DrawImage,
    asked: Fineness,
    count: var ImageCount,
    tints: TintBudget,
): ReducedImage =
  let owner: Owner = (image.id, false)
  count.add((owner, ipData), 0, r.limits)
  var res = initResources(PdfDict(), ValueBudget(tints: tints))
  let dict = res.dictionary(r, image.id)
  var
    samples = res.readSamples(r, image, dict, owner, count)
    mask = Samples()
  samples.colours.tints = tints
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
        mask = r.readSoftMask(softMask, image.id, samples, count, tints)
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

proc read(
    r: var PdfReader, image: DrawImage, asked: Fineness, count: var ImageCount
): ReducedImage =
  ## Counts what the functions of the colours took, also when the image is refused.
  count.startFor(r)
  let tints = count.tintBudget(image.id, r.limits)
  var isRead = false
  try:
    result = r.read(image, asked, count, tints)
    isRead = true
  finally:
    count.add(image.id, tints, isRead)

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
  ## before any halving, all 16 bits of them; those of JPEG, fax and JBIG2 data as they are
  ## decoded. Of an Indexed space it is the index. A key that no sample can meet hides
  ## nothing, and the image then has no alpha. One with numbers too many, or with reals, which
  ## are taken as they are, has the fault `ifMaskMended`; one with too few, an odd count, or
  ## anything else in it is not used: `ifMask`. So is a stencil mask, a stream under `/Mask`,
  ## which is not read yet. Beside `/SMask`, used or not, `/Mask` does not count.
  ##
  ## The unpacked image and its unpacked mask are held once during the call, beside the
  ## packed data and the cells; one that a predictor packed is held twice, and a JPEG takes
  ## half as much again. JPEG data has its own size, which counts, and without a fitting
  ## `/ColorSpace` its own colours, too. Fax and JBIG2 data has one bit a pixel, whatever
  ## `/BitsPerComponent` says, `ifBits`, and without a `/ColorSpace` of one component it is
  ## gray. A stencil of it needs neither, and neither is looked at. The data has a width of its own, `/Columns` or that of the JBIG2 page: a wider row is cut
  ## to the image's width, and a narrower one is stretched to it, both `ifSize`. The height is
  ## that of the image; a JBIG2 page of another height has `ifSize` too. An entry of
  ## `/DecodeParms` that is of a wrong kind counts as missing, with the note `nkDecodeParms`.
  ##
  ## JBIG2 data that does not end as it should may be cut or whole, which cannot be told. Its
  ## rows are used, with `ifUncertain`. Of data with more than one page the first counts, with
  ## `ifSamples`. `count` holds the symbol dictionaries under `/JBIG2Globals` that were used
  ## last, for the next image that names them; `globalsBytes` says how much that takes, and
  ## `dropGlobals` lets go of them. What they take counts for the image they were decoded for.
  ##
  ## `count` adds up what the images of one page unpack to: start an `ImageCount` for each
  ## page. Given another reader, `count` starts anew: what it counted and held is let go
  ## of, as the same numbers mean other images there. An image counts the first time that
  ## it is read, so that reading it again, halved otherwise or after it was dropped, takes
  ## nothing of the limit. A soft mask counts for each image that names it, as each of them
  ## unpacks it. What the colour space of either took of `maxColourBytes`, above all the
  ## unpacked table of a palette, counts with it. JBIG2 data counts a byte more for every 8
  ## pixels that its decoder worked through, shown or not, also when the image is then
  ## refused; those of symbol dictionaries count for the image that they were decoded for.
  ## `count` holds the calls of functions for the colours of the images against
  ## `maxTintEvaluations` in the same way: the entries of a palette and the pixels, each
  ## image once, with its mask.
  ## Nothing of an image stays in the reader, which only takes the notes and keeps a colour
  ## space that a reference leads to, as `readSpace` says.
  ##
  ## Raises a `PdfError` for an image that is to be left out; others can still be read. That is
  ## `PdfUnsupportedError` for JPEG 2000 data, whose `feature` is the name of the filter, for
  ## the kinds of JPEG and JBIG2 data that `jpegDecode` and `jbig2Decode` cannot decode, whose
  ## `feature` names the kind, and like `decodedForImage` and `readSpace` for other filters and
  ## colour spaces.
  ## `PdfSyntaxError` when no whole row can be read, and without a size or a colour space.
  ## `PdfLimitError` for the image whose data or colour space takes `count` past
  ## `maxImageBytes`, and from then on for each image not read before, which is then not
  ## unpacked; when a row takes more than `maxPredictorRowBytes` with 8 bits a component;
  ## and when the samples or the cells take more than `maxDecodedStreamBytes`, where each
  ## pixel of JBIG2 data counts as a byte, as it can take long to decode. Samples
  ## refused at that limit count with it, each time that they are asked for, and so does
  ## what a colour space had unpacked when it was refused. An image refused for its data or
  ## its colour space, or one that no longer fits the count, is forgotten whole.
  ## `PdfLimitError` as well for an image whose colours take the page past
  ## `maxTintEvaluations`, or whose function passes a limit of its own.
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
