## The samples of an image as pixels that can be drawn.
##
## The samples are those of a decoded picture (`RawImage`), and the numbers of `/Decode` and
## `/Mask` are plain values: nothing here reads a file. What cannot be used is left out, and
## `DecodedImage.mends` tells what that was. A `PdfError` is raised when no picture can be made.

import std/math
import ../[limits, objects]
import ../images/raw
import ./color

const
  BandBytes = 256 * 1024 # Samples converted at a time, so that they stay in the cache.
  MaxScale = 1e30 # Far beyond any colour, and far from what a float64 cannot hold.
  White = 255'u8
  Opaque = 255'u8

type
  ImageMend* = enum ## What was put right in an image.
    imDecode
      ## `/Decode` was not used: it is too short, or has a number that is not finite.
    imColorKey
      ## The colour key was not used: it is too short, or has a number that is not finite.
    imSamples
      ## The data was cut or damaged. The rows after the last decoded one are white, or not
      ## painted in a stencil.
    imColors
      ## The function of a tint space had no value for some pixels: `toRgb` says what is shown
      ## then.

  DecodedImage* = object ## An image ready to draw, the top row first, no padding.
    width*, height*: int
    channels*: range[0 .. 3] ## 1 gray, 3 red, green and blue, 0 for a stencil.
    pixels*: seq[byte] ## `channels` bytes a pixel.
    alpha*: seq[byte] ## Empty, or one byte a pixel: 0 is not painted.
    mends*: set[ImageMend]

  Scale = object
    ## The way of one component's samples to the bytes that `toRgb8` takes. The samples spread
    ## evenly from `first`, for 0, to `last`, for `highest`.
    first, last: float64 # Shares of the component's range, or indices.
    highest: float64
    isIndex: bool

  ColorKey = seq[Slice[int]]
    ## For each component, the samples that are not painted. Empty when all are.

func imageError(message: string): ref PdfValueError =
  newException(PdfValueError, "PDF image: " & message)

# Checking what came in

func rowBytes(raw: RawImage): int =
  (raw.width * raw.components * raw.bitsPerComponent + 7) div 8

func fillsItsSize(raw: RawImage): bool =
  # Whether there are as many samples as the size asks for. A width whose bits cannot be
  # counted has more than any string holds.
  result = false
  if raw.width <= (high(int) - 7) div (raw.components * raw.bitsPerComponent):
    result =
      raw.samples.len mod raw.height == 0 and
      raw.samples.len div raw.height == raw.rowBytes

proc check(raw: RawImage, components: int, maxPixels: Natural) =
  # Everything after this may multiply the sizes.
  if raw.width < 1 or raw.height < 1:
    raise imageError("size of " & $raw.width & " x " & $raw.height)
  if raw.bitsPerComponent notin 1 .. 16:
    raise imageError($raw.bitsPerComponent & " bits a component")
  if raw.components != components:
    raise imageError($raw.components & " components, not " & $components)
  if raw.width > maxPixels div raw.height:
    raise limitError("maxPixels")
  if not raw.fillsItsSize:
    raise imageError(
      $raw.samples.len & " bytes of samples for " & $raw.width & " x " & $raw.height
    )

func usableRows(raw: RawImage, mends: var set[ImageMend]): int =
  # The rows that hold picture data.
  result = clamp(raw.decodedRows, 0, raw.height)
  if result < raw.height or raw.status != dsWhole:
    mends.incl imSamples

func isUsable(numbers: openArray[float64], needed: int): bool =
  # Numbers after the needed ones never count.
  result = numbers.len >= needed
  if result:
    for number in numbers.toOpenArray(0, needed - 1):
      if number.classify in {fcNan, fcInf, fcNegInf}:
        return false

# From samples to the bytes of a colour space

func initScale(space: ColorSpace, i, highest: int, ends: Slice[float64]): Scale =
  # `ends` are values of the space's component `i`, for the samples 0 and `highest`.
  result = Scale(highest: float64(highest), isIndex: space.kind == csIndexed)
  if result.isIndex:
    result.first = clamp(ends.a, -MaxScale, MaxScale)
    result.last = clamp(ends.b, -MaxScale, MaxScale)
  else:
    let range = space.componentRange(i)
    let width = range.b - range.a
    if width > 0:
      result.first = clamp((ends.a - range.a) / width, -MaxScale, MaxScale)
      result.last = clamp((ends.b - range.a) / width, -MaxScale, MaxScale)

func initScales(
    space: ColorSpace,
    highest: int,
    decode: openArray[float64],
    mends: var set[ImageMend],
): seq[Scale] =
  result = newSeq[Scale](space.componentCount)
  let used = decode.isUsable(result.len * 2)
  if decode.len > 0 and not used:
    mends.incl imDecode
  for i, scale in result.mpairs:
    let ends =
      if used:
        decode[i * 2] .. decode[i * 2 + 1]
      elif space.kind == csIndexed:
        0.0 .. float64(highest)
      else:
        space.componentRange(i)
    scale = space.initScale(i, highest, ends)

func toByte(scale: Scale, sample: SomeUnsignedInt): byte {.inline.} =
  let value =
    scale.first + (scale.last - scale.first) * (float64(sample) / scale.highest)
  if scale.isIndex:
    result = byte(clamp(value, 0.0, 255.0) + 0.5)
  else:
    # Cut to 1/65536 before it is rounded to a byte, as Poppler does: the two differ where a
    # value lies halfway between two bytes.
    let share = int(clamp(value, 0.0, 1.0) * 65536)
    result = byte((share * 255 + 32768) shr 16)

func keepsBytes(scales: openArray[Scale]): bool =
  # Whether samples of 8 bits are the bytes of the colour space as they stand.
  result = true
  for scale in scales:
    let last = if scale.isIndex: 255.0 else: 1.0
    if scale.highest != 255 or scale.first != 0 or scale.last != last:
      return false

# Every index from here to the pop is under a length checked before the loop.
{.push boundChecks: off, overflowChecks: off.}

func unpack[T: byte | uint16](
    row: openArray[byte], bits: int, samples: var openArray[T]
) =
  # Takes the samples out of one row, or out of many of 8 bits, which have no padding.
  doAssert bits <= sizeof(T) * 8 and row.len == (samples.len * bits + 7) div 8
  if bits == 8:
    for i in 0 ..< samples.len:
      samples[i] = T(row[i])
  else:
    let mask = (1'u32 shl bits) - 1
    var window = 0'u32 # The bytes read last; its lowest `waiting` bits are not used yet.
    var waiting = 0
    var at = 0
    for sample in samples.mitems:
      while waiting < bits:
        window = window shl 8 or uint32(row[at])
        inc at
        waiting += 8
      waiting -= bits
      sample = T(window shr waiting and mask)

func apply(
    table: array[256, byte],
    first, step: int,
    samples: openArray[byte],
    values: var openArray[byte],
) =
  # Converts every `step`th sample, from `first` on: those of one component.
  doAssert samples.len == values.len
  for i in countup(first, values.high, step):
    values[i] = table[samples[i]]

func apply(
    scale: Scale,
    first, step: int,
    samples: openArray[uint16],
    values: var openArray[byte],
) =
  doAssert samples.len == values.len
  for i in countup(first, values.high, step):
    values[i] = scale.toByte(samples[i])

func mask[T: byte | uint16](
    key: ColorKey, samples: openArray[T], alpha: var openArray[byte]
) =
  # A pixel is left out when each of its samples lies within the slice of its component.
  doAssert samples.len == alpha.len * key.len
  for value in alpha.mitems:
    value = 0
  for first, slice in key:
    let low = T(slice.a)
    let high = T(slice.b)
    for i in 0 ..< alpha.len:
      let sample = samples[i * key.len + first]
      let isOutside = byte(sample < low) or byte(sample > high)
      alpha[i] = alpha[i] or (isOutside * Opaque)

{.pop.}

func initTables(scales: openArray[Scale]): seq[array[256, byte]] =
  result = newSeq[array[256, byte]](scales.len)
  for i, table in result.mpairs:
    for sample, value in table.mpairs:
      value = scales[i].toByte(byte(sample))

# From samples to pixels

func initColorKey(
    numbers: openArray[float64], components, highest: int, mends: var set[ImageMend]
): ColorKey =
  result = @[]
  if numbers.isUsable(components * 2):
    for i in 0 ..< components:
      # Each number is cut to a whole one; what lies outside the samples cannot be met.
      let low = clamp(numbers[i * 2].trunc, 0.0, float64(highest) + 1)
      let high = clamp(numbers[i * 2 + 1].trunc, -1.0, float64(highest))
      if low > high:
        # No sample of this component is left out, so no pixel is. Nim 2.4.2 would never
        # free the ranges so far if `return` gave this value.
        result = @[]
        break
      result.add int(low) .. int(high)
  elif numbers.len > 0:
    mends.incl imColorKey

proc paint(
    image: var DecodedImage,
    first: int,
    space: ColorSpace,
    values: openArray[byte],
    tints: TintBudget,
): int =
  # Sets the pixels from `first` on. Returns how many the space had no colour for.
  let start = first * image.channels
  result = 0
  if image.channels == 1:
    copyMem(addr image.pixels[start], addr values[0], values.len)
  else:
    let size = values.len div space.componentCount * image.channels
    result =
      space.toRgb8(values, image.pixels.toOpenArray(start, start + size - 1), tints)

proc paintBytes(
    image: var DecodedImage,
    space: ColorSpace,
    key: ColorKey,
    samples: openArray[byte],
    tints: TintBudget,
): int =
  # The whole picture at once: `toRgb8` works out the colours of a palette or a tint once a call.
  if key.len > 0:
    key.mask(samples, image.alpha.toOpenArray(0, samples.len div key.len - 1))
  result = image.paint(0, space, samples, tints)

proc paintBands[T: byte | uint16](
    image: var DecodedImage,
    raw: RawImage,
    rows: int,
    space: ColorSpace,
    scales: openArray[Scale],
    key: ColorKey,
    tints: TintBudget,
    sampleType: typedesc[T],
): int =
  # As many rows at a time as fit the cache. `T` holds a sample.
  result = 0
  let ways =
    when T is byte:
      scales.initTables
    else:
      @scales
  let components = scales.len
  let rowLen = raw.width * components
  let bandRows = clamp(BandBytes div rowLen, 1, rows)
  var samples = newSeqUninit[T](bandRows * rowLen)
  var values = newSeqUninit[byte](samples.len)
  for top in countup(0, rows - 1, bandRows):
    let size = min(bandRows, rows - top)
    for i in 0 ..< size:
      let at = (top + i) * raw.rowBytes
      unpack(
        raw.samples.toOpenArrayByte(at, at + raw.rowBytes - 1),
        raw.bitsPerComponent,
        samples.toOpenArray(i * rowLen, (i + 1) * rowLen - 1),
      )
    let last = size * rowLen - 1
    let first = top * raw.width
    if key.len > 0:
      key.mask(
        samples.toOpenArray(0, last),
        image.alpha.toOpenArray(first, first + size * raw.width - 1),
      )
    for i, way in ways:
      way.apply(
        i, components, samples.toOpenArray(0, last), values.toOpenArray(0, last)
      )
    result += image.paint(first, space, values.toOpenArray(0, last), tints)

func fill(bytes: var seq[byte], first: int, value: byte) =
  for i in first ..< bytes.len:
    bytes[i] = value

proc decodeImage*(
    raw: sink RawImage,
    space: ColorSpace,
    decode, colorKey: openArray[float64],
    maxPixels: Natural,
    tints: TintBudget = nil,
): DecodedImage =
  ## Returns the pixels of an image whose samples are colours of `space`. DeviceGray stays gray,
  ## every other space becomes red, green and blue (`toRgb8`).
  ##
  ## `decode` holds the lowest and the highest value of each component, as `/Decode` does.
  ## Empty stands for the usual ones: the `componentRange`, and in an Indexed space the samples
  ## themselves. There a value is rounded to the nearest index.
  ##
  ## `colorKey` holds the lowest and the highest sample of each component that is not painted,
  ## as an array under `/Mask` does. The samples are compared as they are stored, before
  ## `decode`. Empty stands for none, and so does a lowest one above the highest.
  ##
  ## In both, a number too many is ignored. When one is missing or not finite, none is used
  ## and `mends` tells it.
  ##
  ## Raises `PdfValueError` when a side of `raw` is below 1, its samples have less than 1 or
  ## more than 16 bits, its `components` are not those of `space`, or `samples` is not as long
  ## as all that asks for. Raises `PdfLimitError` for more than `maxPixels` pixels. Both come
  ## before memory is taken. Raises like `toRgb`, too, whose calls of
  ## functions count in `tints`.
  raw.check(space.componentCount, maxPixels)
  var mends: set[ImageMend] = {}
  let highest = (1 shl raw.bitsPerComponent) - 1
  let scales = space.initScales(highest, decode, mends)
  let key = colorKey.initColorKey(raw.components, highest, mends)
  let rows = raw.usableRows(mends)
  let channels = if space.kind == csGray: 1 else: 3
  let count = raw.width * raw.height
  result = DecodedImage(
    width: raw.width,
    height: raw.height,
    channels: channels,
    pixels: newSeqUninit[byte](count * channels),
    alpha: newSeqUninit[byte](if key.len > 0: count else: 0),
  )
  if rows > 0:
    let failed =
      if raw.bitsPerComponent > 8:
        result.paintBands(raw, rows, space, scales, key, tints, uint16)
      elif scales.keepsBytes:
        result.paintBytes(
          space, key, raw.samples.toOpenArrayByte(0, rows * raw.rowBytes - 1), tints
        )
      else:
        result.paintBands(raw, rows, space, scales, key, tints, byte)
    if failed > 0:
      mends.incl imColors
  result.pixels.fill(rows * raw.width * channels, White)
  result.alpha.fill(rows * raw.width, Opaque)
  result.mends = mends

proc decodeStencil*(
    raw: sink RawImage, decode: openArray[float64], maxPixels: Natural
): DecodedImage =
  ## Returns an image mask as `alpha` alone: where to paint with the current colour. That is
  ## where the samples are 0, or where they are 1 when `decode` starts with 0.9 or more, as
  ## Poppler has it. The rest of `decode` does not count. When its first number is not finite, it is not
  ## used and `mends` tells it.
  ##
  ## Raises `PdfValueError` when `raw` has more than one component of one bit, a side of it is
  ## below 1, or `samples` is not as long as its size asks for. Raises `PdfLimitError` for more
  ## than `maxPixels` pixels. Both come before memory is taken.
  if raw.bitsPerComponent != 1:
    raise imageError($raw.bitsPerComponent & " bits a pixel in a stencil")
  raw.check(1, maxPixels)
  var mends: set[ImageMend] = {}
  let rows = raw.usableRows(mends)
  let used = decode.isUsable(1)
  if decode.len > 0 and not used:
    mends.incl imDecode
  let painted = byte(used and decode[0] >= 0.9)
  result = DecodedImage(
    width: raw.width,
    height: raw.height,
    alpha: newSeqUninit[byte](raw.width * raw.height),
  )
  for y in 0 ..< rows:
    let at = y * raw.rowBytes
    let first = y * raw.width
    unpack(
      raw.samples.toOpenArrayByte(at, at + raw.rowBytes - 1),
      1,
      result.alpha.toOpenArray(first, first + raw.width - 1),
    )
  for i in 0 ..< rows * raw.width:
    result.alpha[i] = if result.alpha[i] == painted: Opaque else: 0
  result.alpha.fill(rows * raw.width, 0)
  result.mends = mends
