## Sums the cells of a row from the left and lays the coverage that gives onto
## premultiplied pixels or lowers the bytes of a clip's mask to it. A cell holds the change
## of coverage from the pixel to its left, and a mark notes a group of changed cells.
import std/bitops
import ./blending

const
  PixelBits* = 16
  Pixel* = 1'i64 shl PixelBits
  Whole* = 2 * Pixel * Pixel ## Coverage of a full pixel, twice its area.
  GroupBits* = 2
  Group* = 1 shl GroupBits ## Cells sharing a mark.

func nearest*(v: float64): int64 {.inline.} =
  # Adding 1.5 * 2^52 leaves the integer in the low bits, halves going to the even
  # neighbour. A shift by whole pixels never changes the outcome. Holds within 2^51.
  const Shift = 6755399441055744.0
  cast[int64](v + Shift) -% cast[int64](Shift)

type Ink* = object ## A colour and how far it covers.
  colour: uint64 ## Red, green, blue and full alpha in lanes of 16 bits, red lowest.
  opacity: int64 ## Times 255, in 1/2^20.

# These run without checks: a mark stands for a group inside its row of cells,
# `i < width` guards the pixels, and the callers have found the picture and the mask to
# be complete.
{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}

func rgb(ink: Ink): array[3, byte] =
  [
    byte(ink.colour and 255),
    byte((ink.colour shr 16) and 255),
    byte((ink.colour shr 32) and 255),
  ]

func solid(ink: Ink): Ink =
  # The same colour, opaque.
  Ink(colour: ink.colour, opacity: 255 shl 20)

func share(winding: int64, evenOdd: bool): int64 {.inline.} =
  # Fold the summed area by the fill rule, in 1/2^20 of a pixel.
  var area = abs(winding)
  if evenOdd:
    area = area and (2 * Whole - 1)
    if area > Whole:
      area = 2 * Whole - area
  else:
    area = min(area, Whole)
  result = area shr 13

func alpha(ink: Ink, share: int64): uint64 {.inline.} =
  # Round to a byte. The product stays below 2^48.
  uint64((share * ink.opacity + (1'i64 shl 39)) shr 40)

func alpha(ink: Ink, share: int64, mask: byte): uint64 {.inline.} =
  # Round just once, so that a full pixel shows the mask and a full mask the pixel.
  # The product stays below 2^56.
  (uint64(share * ink.opacity * mask.int64 + (255'i64 shl 39)) shr 40) div 255

const Lanes = 0x00FF_00FF_00FF_00FF'u64

func spread(rgba: openArray[byte], at: int): uint64 {.inline.} =
  # Four bytes into lanes of 16 bits, the first one lowest.
  result =
    rgba[at].uint64 or (rgba[at + 1].uint64 shl 8) or (rgba[at + 2].uint64 shl 16) or
    (rgba[at + 3].uint64 shl 24)
  result = (result or (result shl 16)) and 0x0000_FFFF_0000_FFFF'u64
  result = (result or (result shl 8)) and Lanes

proc gather(rgba: var openArray[byte], at: int, lanes: uint64) {.inline.} =
  # The reverse of `spread`.
  let
    pairs = (lanes or (lanes shr 8)) and 0x0000_FFFF_0000_FFFF'u64
    pixel = uint32((pairs or (pairs shr 16)) and 0xFFFF_FFFF'u64)
  rgba[at] = byte(pixel and 255)
  rgba[at + 1] = byte((pixel shr 8) and 255)
  rgba[at + 2] = byte((pixel shr 16) and 255)
  rgba[at + 3] = byte((pixel shr 24) and 255)

proc blend(rgba: var openArray[byte], pixel: int, ink: Ink, alpha: uint64) {.inline.} =
  # Composite the colour over one pixel.
  const Ones = 0x0001_0001_0001_0001'u64
  # Every lane holds at most 255 * 255 + 127, and none spills into the next.
  let sum = ink.colour * alpha + rgba.spread(4 * pixel) * (255 - alpha) + 127 * Ones
  # The exact quotient by 255 for every sum below 65535.
  rgba.gather(4 * pixel, ((sum + Ones + ((sum shr 8) and Lanes)) shr 8) and Lanes)

proc blendSpan(rgba: var openArray[byte], first, stop: int, ink: Ink, alpha: uint64) =
  if alpha == 255:
    for pixel in first ..< stop:
      rgba.gather(4 * pixel, ink.colour)
  elif alpha > 0:
    for pixel in first ..< stop:
      rgba.blend(pixel, ink, alpha)

proc blendThrough(
    rgba: var openArray[byte],
    mask: openArray[byte],
    first, stop: int,
    ink: Ink,
    share: int64,
) =
  # Neighbours in a mask are mostly alike, so work the alpha out only when it changes.
  var
    last = 0'u8
    alpha = 0'u64
  for pixel in first ..< stop:
    if mask[pixel] != last:
      last = mask[pixel]
      alpha = ink.alpha(share, last)
    if alpha == 255:
      rgba.gather(4 * pixel, ink.colour)
    elif alpha > 0:
      rgba.blend(pixel, ink, alpha)

iterator spans(
    cells: var openArray[int64], marks: var openArray[uint64], width: int, read: var int
): tuple[first, stop: int, winding: int64] {.inline.} =
  # Sum the changes in one row from the left, clear them and add the groups read to
  # `read`. The spans follow each other from the first pixel to the last. Between marked
  # groups the coverage is constant. A mark stands for a group inside the row of
  # `cells`, which is longer than that of the pixels.
  var
    winding = 0'i64
    col = 0
  for word in 0 ..< marks.len:
    var bits = marks[word]
    marks[word] = 0
    while bits != 0:
      let start = (word * 64 + countTrailingZeroBits(bits)) shl GroupBits
      bits = bits and (bits - 1)
      inc read
      if col < start:
        yield (col, min(start, width), winding)
      for i in start ..< start + Group:
        winding += cells[i]
        cells[i] = 0
        if i < width:
          yield (i, i + 1, winding)
      col = start + Group
  if col < width:
    yield (col, width, winding)

proc paintRow*(
    cells: var openArray[int64],
    marks: var openArray[uint64],
    rgba: var openArray[byte],
    mask: openArray[byte],
    evenOdd: bool,
    ink: Ink,
): int =
  # Composite one row, through the mask unless that is empty, and count the groups read.
  let width = rgba.len div 4
  if mask.len > 0:
    for (first, stop, winding) in spans(cells, marks, width, result):
      if winding != 0:
        rgba.blendThrough(mask, first, stop, ink, winding.share(evenOdd))
  else:
    for (first, stop, winding) in spans(cells, marks, width, result):
      if winding != 0:
        let alpha = ink.alpha(winding.share(evenOdd))
        if stop == first + 1: # Most often, and known when this is compiled.
          rgba.blend(first, ink, alpha)
        else:
          rgba.blendSpan(first, stop, ink, alpha)

iterator stretches(
    cells: var openArray[int64],
    marks: var openArray[uint64],
    levels, shapes: var openArray[uint32],
    mask, shapeMask: openArray[byte],
    softMask: bool,
    evenOdd: bool,
    ink: Ink,
    read: var int,
): tuple[first, count: int] {.inline.} =
  # The neighbouring pixels of a row that take paint, for the mixer. `levels` has one for
  # each pixel of the row, and at each step those of the pixels yielded, from its start on.
  # They are the ones that `paintRow` works with. `shapes` has as many, or none when the
  # shape of the item is not asked for. With them, what is covered counts as painted however
  # weak the ink is.
  let
    solid = ink.solid
    isShaped = shapes.len > 0
  var first, count = 0
  for (start, stop, winding) in spans(cells, marks, levels.len, read):
    let
      share = winding.share(evenOdd)
      alpha = uint32(ink.alpha(share))
      cover =
        if isShaped:
          uint32(solid.alpha(share))
        else:
          alpha
    if cover == 0:
      if count > 0:
        yield (first, count)
      first = stop
      count = 0
    elif mask.len > 0:
      for pixel in start ..< stop:
        levels[pixel - first] = ByteLevel * uint32(ink.alpha(share, mask[pixel]))
      if isShaped:
        for pixel in start ..< stop:
          let level =
            if not softMask:
              mask[pixel]
            elif shapeMask.len > 0:
              shapeMask[pixel]
            else:
              255'u8
          shapes[pixel - first] = ByteShape * uint32(solid.alpha(share, level))
      count = stop - first
    else:
      for pixel in start ..< stop:
        levels[pixel - first] = ByteLevel * alpha
      if isShaped:
        for pixel in start ..< stop:
          shapes[pixel - first] = ByteShape * cover
      count = stop - first
  if count > 0:
    yield (first, count)

proc blendRow*(
    cells: var openArray[int64],
    marks: var openArray[uint64],
    levels, shapes: var openArray[uint32],
    rgba: var openArray[byte],
    at: int,
    mask: openArray[byte],
    evenOdd: bool,
    ink: Ink,
    mixer: var Mixer,
    shapeMask: openArray[byte] = [],
    softMask = false,
): int =
  # The same as `paintRow` by the mixer, for the row that begins at the pixel `at` of
  # `rgba`. `levels` is work space with one for each pixel of the row. So is `shapes`, which
  # is empty when the shape of the item is its opacity, or does not count.
  for (first, count) in stretches(
    cells, marks, levels, shapes, mask, shapeMask, softMask, evenOdd, ink, result
  ):
    mixer.mix(
      rgba,
      at + first,
      ink.rgb,
      levels.toOpenArray(0, count - 1),
      shapes.toOpenArray(0, min(shapes.len, count) - 1),
    )

proc lowerRow*(
    cells: var openArray[int64],
    marks: var openArray[uint64],
    mask: var openArray[byte],
    evenOdd: bool,
    ink: Ink,
): int =
  # Lower one row of a mask and count the groups read.
  for (first, stop, winding) in spans(cells, marks, mask.len, result):
    let most = byte(ink.alpha(winding.share(evenOdd)))
    if most < 255:
      for i in first ..< stop:
        mask[i] = min(mask[i], most)

func initInk*(rgb: array[3, byte], alpha: float64): Ink =
  Ink(
    colour:
      rgb[0].uint64 or (rgb[1].uint64 shl 16) or (rgb[2].uint64 shl 32) or
      (255'u64 shl 48),
    opacity: nearest(clamp(alpha, 0.0, 1.0) * float64(255 shl 20)),
  )

{.pop.}
