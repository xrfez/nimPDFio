## Paints the cells of an image onto the pixels of a picture. The sides of the image have to
## be upright there: as they are in the file, mirrored, or after quarter turns.
##
## Everything is placed in 1/65536 of a pixel before the whole pixels of a tile's own corner
## are taken off, so that a tile is always equal to its part of the whole picture.
import ../geometry, ../paint/planes
import ./[composite, coverage, curves]

type
  Side = object
    ## One direction of the picture, across or down, and the pixels of the image along it.
    zero, far: int64
      ## Where the image's first pixel begins and its last one ends, in 1/65536 pixel of the
      ## picture. `far` is the smaller one in a mirrored image.
    length: int ## In pixels of the image, those without data left out.
    first, stop: int ## The pixels of the picture that the image takes.
    isThin: bool ## It takes a single pixel, which shows all of its length.

  Stance* = enum ## How an image lies in the picture.
    stUpright ## It can be painted.
    stFlat ## Without any area.
    stOther ## Turned by another angle, skewed, or too far away to place.

  ImageLay* = object ## Where an image lies in the picture.
    stance*: Stance
    isTurned: bool ## By a quarter: a row of the picture shows columns of the image.
    isOpaque: bool
    across, down: Side

  Spans = object
    ## The cells under each pixel along a side. The first cell of pixel `i` is `cells[i]`,
    ## and the weights from `starts[i]` to before `starts[i + 1]` are those of its cells.
    cells, starts: seq[int]
    weights: seq[uint32] ## They add up to `Full` for each pixel.

  ImagePainter* = object ## Work space for the images of one picture.
    across, down: Spans
    sums: seq[uint32] ## Of the cells under a row of pixels, each times its weight.
    means: seq[uint16] ## The same in 1/256 of a byte.
    line: seq[byte] ## A row of the image as RGBA pixels.
    worked*: int ## Rows of pixels worked out since the start, to bound the work.

const
  Speck = nearest(0.001 * Pixel.float64)
    ## A side that reaches less far into a pixel leaves it out, as that of a clip does.
  Tilt = 1e-6 ## The part of its length by which a side may lean and still be upright.
  Half = Pixel div 2
  FullBits = 24 ## A byte times such a weight fills 32 bits.
  Full = 1'i64 shl FullBits

# Where an image lies

func units(v: float64): int64 =
  nearest(v.held(Far) * Pixel.float64)

func initSide(zero, far, origin: float64, length, rows: int): Side =
  ## The first `rows` pixels of an image that is `length` pixels long. `origin` is rounded by
  ## itself: it alone differs between tiles, by whole pixels.
  let stop =
    if rows == length:
      far
    else:
      zero + (far - zero) * (rows / length)
  Side(zero: zero.units + origin.units, far: stop.units + origin.units, length: rows)

func take(side: var Side, isOpaque: bool) =
  ## Chooses the pixels of the picture. An opaque image takes each one that it touches, so
  ## that nothing shows through where two images meet. Any other takes those whose centre it
  ## covers: none twice where two meet.
  let
    low = min(side.zero, side.far)
    high = max(side.zero, side.far)
    touched = int((low + Speck) shr PixelBits)
    beyond = int((high - Speck + Pixel - 1) shr PixelBits)
  side.first = touched
  side.stop = beyond
  if not isOpaque:
    side.first = int((low + Half - 1) shr PixelBits)
    side.stop = int((high + Half - 1) shr PixelBits)
  side.isThin = side.stop <= side.first
  if side.isThin:
    if isOpaque:
      side.first = touched
    else:
      # Among the pixels that a clip of the same size shows.
      let middle = int((low + (high - low) div 2) shr PixelBits)
      side.first = middle.within(touched, max(touched, beyond - 1))
    side.stop = side.first + 1

func lay*(image: ReducedImage, place, toPixels: Matrix, alpha: float64): ImageLay =
  ## Finds the pixels of an image that has colours. `place` puts the unit square on the page.
  let
    plane = image.colour
    corner = toPixels.linear(Vec(x: place[4], y: place[5])) # The lower left one.
    right = toPixels.linear(Vec(x: place[0], y: place[1])) # Along a row of the image.
    up = toPixels.linear(Vec(x: place[2], y: place[3]))
    top = corner + up
    other = corner + right
  result = ImageLay(stance: stOther, isOpaque: alpha >= 1)
  if right.x * up.y - right.y * up.x == 0:
    result.stance = stFlat
  elif corner.isNear and top.isNear and other.isNear:
    let
      straight = [abs(right.x), abs(up.y)]
      crossed = [abs(right.y), abs(up.x)]
    result.isTurned = crossed[0] + crossed[1] > straight[0] + straight[1]
    let (sides, leans) =
      if result.isTurned:
        (crossed, straight)
      else:
        (straight, crossed)
    if max(leans) <= max(Speck / Pixel, Tilt * min(sides)):
      result.stance = stUpright
      if result.isTurned:
        result.across =
          initSide(top.x, corner.x, toPixels[4], plane.fullHeight, image.rows)
        result.down =
          initSide(corner.y, other.y, toPixels[5], plane.fullWidth, plane.fullWidth)
      else:
        result.across =
          initSide(corner.x, other.x, toPixels[4], plane.fullWidth, plane.fullWidth)
        result.down =
          initSide(top.y, corner.y, toPixels[5], plane.fullHeight, image.rows)
      result.across.take(result.isOpaque)
      result.down.take(result.isOpaque)

func pixels*(lay: ImageLay): PixelBox =
  ## The pixels that an upright image takes, in the picture or beside it.
  PixelBox(
    left: lay.across.first,
    top: lay.down.first,
    right: lay.across.stop,
    bottom: lay.down.stop,
  )

# Which cells lie under a pixel

func under(side: Side, pixel: int): tuple[low, high: float64] =
  ## The stretch of the image under a pixel that it takes, in pixels of the image. It is
  ## never empty: `take` leaves out what reaches less than 1/1000 into a pixel.
  result = (0.0, side.length.float64)
  if not side.isThin:
    let
      # Whole numbers until here, which are the same in every tile.
      scale = side.length.float64 / float64(side.far - side.zero)
      a = float64(pixel * Pixel - side.zero) * scale
      b = float64((pixel + 1) * Pixel - side.zero) * scale
    result = (max(result.low, min(a, b)), min(result.high, max(a, b)))

func add(spans: var Spans, low, high: float64, halvings: int) =
  ## Weighs the cells under one more pixel by how much of it each covers. The weights are the
  ## steps between rounded sums, so that their own rounding never adds up.
  let
    size = 1 shl halvings
    first = int(low) shr halvings
    scale = Full.float64 / (high - low)
  var
    cell = first
    done = 0'i64
  spans.cells.add(first)
  while float64((cell + 1) * size) < high:
    let upTo = min(Full, nearest((float64((cell + 1) * size) - low) * scale))
    spans.weights.add(uint32(upTo - done))
    done = upTo
    inc cell
  spans.weights.add(uint32(Full - done))
  spans.starts.add(spans.weights.len)

func set(spans: var Spans, side: Side, first, stop, halvings: int) =
  ## Finds the cells under the pixels from `first` to before `stop`.
  spans.cells.setLen(0)
  spans.starts.setLen(0)
  spans.starts.add(0)
  spans.weights.setLen(0)
  for pixel in first ..< stop:
    let (low, high) = side.under(pixel)
    spans.add(low, high, halvings)

func count(spans: Spans, i: int): int {.inline.} =
  spans.starts[i + 1] - spans.starts[i]

func repeats(spans: Spans, i: int): bool =
  ## Whether pixel `i` shows the same one cell as the pixel before it.
  i > 0 and spans.cells[i] == spans.cells[i - 1] and spans.count(i) == 1 and
    spans.count(i - 1) == 1

func reached(spans: Spans): tuple[first, stop: int] =
  ## The cells that any of the pixels shows. They follow each other in either direction.
  let last = spans.cells.high
  result = (
    min(spans.cells[0], spans.cells[last]),
    max(spans.cells[0] + spans.count(0), spans.cells[last] + spans.count(last)),
  )

# From cells to pixels. These run without checks, on lengths compared before each loop, and
# on cells that `reached` found to lie in the row.

func addCells(sums: var openArray[uint32], cells: openArray[byte], weight: uint32) =
  doAssert sums.len == cells.len
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< sums.len:
    sums[i] += uint32(cells[i]) * weight
  {.pop.}

func setMeans(means: var openArray[uint16], sums: openArray[uint32]) =
  const Shift = FullBits - 8
  doAssert means.len == sums.len
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< means.len:
    means[i] = uint16((sums[i] + (1'u32 shl (Shift - 1))) shr Shift)
  {.pop.}

func setLine(
    line: var openArray[byte],
    means: openArray[uint16],
    spans: Spans,
    first: int,
    channels: static int,
) =
  ## Sums the cells under each pixel of a row, the first of `means` being cell `first`.
  const Shift = FullBits + 8
  doAssert line.len == 4 * spans.cells.len
  {.push boundChecks: off, overflowChecks: off, rangeChecks: off.}
  for x in 0 ..< spans.cells.len:
    var
      sums: array[channels, uint64]
      at = (spans.cells[x] - first) * channels
    for i in spans.starts[x] ..< spans.starts[x + 1]:
      let weight = spans.weights[i].uint64
      for channel in 0 ..< channels:
        sums[channel] += means[at + channel].uint64 * weight
      at += channels
    for channel in 0 .. 2:
      let sum = sums[min(channel, channels - 1)]
      line[4 * x + channel] = byte((sum + (1'u64 shl (Shift - 1))) shr Shift)
    line[4 * x + 3] = 255
  {.pop.}

func addAlong(
    sums: var openArray[uint32],
    cells: openArray[byte],
    stride: int,
    weights: openArray[uint32],
    channels: static int,
) =
  ## For an image turned by a quarter, where a row of the picture shows columns of the image.
  ## Sum `i` takes the first `weights.len` cells of row `i` of `cells`, each times its weight;
  ## a row begins `stride` bytes after the one before. The cells are walked along their rows,
  ## as memory holds them: taken column by column, each would come from another row.
  let rows = sums.len div channels
  doAssert rows == 0 or (rows - 1) * stride + weights.len * channels <= cells.len
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< rows:
    for k in 0 ..< weights.len:
      for channel in 0 ..< channels:
        sums[i * channels + channel] +=
          uint32(cells[i * stride + k * channels + channel]) * weights[k]
  {.pop.}

proc setRow(painter: var ImagePainter, plane: Plane, isTurned: bool, row: int) =
  ## Works out a row of the picture: the mean of the cells under each of its pixels.
  let
    (first, stop) = painter.across.reached
    size = (stop - first) * plane.channels
    start = painter.down.starts[row]
    count = painter.down.count(row)
  inc painter.worked
  painter.sums.setLen(size)
  painter.means.setLen(size)
  zeroMem(addr painter.sums[0], size * sizeof(painter.sums[0]))
  if isTurned:
    # Across the picture lie rows of the plane, down it the columns from this one on.
    let
      stride = plane.width * plane.channels
      at = first * stride + painter.down.cells[row] * plane.channels
    template along(channels: static int) =
      painter.sums.addAlong(
        plane.bytes.toOpenArray(at, plane.bytes.high),
        stride,
        painter.down.weights.toOpenArray(start, start + count - 1),
        channels,
      )

    if plane.channels == 1:
      along(1)
    else:
      along(3)
  else:
    for i in 0 ..< count:
      let
        at = ((painter.down.cells[row] + i) * plane.width + first) * plane.channels
        weight = painter.down.weights[start + i]
      painter.sums.addCells(plane.bytes.toOpenArray(at, at + size - 1), weight)
  painter.means.setMeans(painter.sums)
  if plane.channels == 1:
    painter.line.setLine(painter.means, painter.across, first, 1)
  else:
    painter.line.setLine(painter.means, painter.across, first, 3)

# Onto the picture

func levels(alpha: float64): array[256, byte] =
  ## The opacity times each byte of a clip's mask, rounded once.
  for mask in 0 .. 255:
    result[mask] = byte(int(alpha.within(0.0, 1.0) * mask.float64 + 0.5))

# These three run without checks: the lengths are compared before each loop.
{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}

func over(source, backdrop: byte, level: uint16): byte {.inline.} =
  ## The exact quotient by 255, as `blend` of composite.nim has it. 16 bits hold every sum.
  let sum = source.uint16 * level + backdrop.uint16 * (255 - level) + 127
  byte((sum + 1 + (sum shr 8)) shr 8)

func blend(rgba: var openArray[byte], line: openArray[byte], level: byte) =
  ## Lays pixels of one opacity over those of the picture.
  doAssert rgba.len == line.len
  let level = level.uint16
  for i in 0 ..< rgba.len:
    rgba[i] = line[i].over(rgba[i], level)

func blendThrough(
    rgba: var openArray[byte], line, mask: openArray[byte], levels: array[256, byte]
) =
  ## The same through a clip, which has a byte for each pixel.
  doAssert rgba.len == line.len and rgba.len == 4 * mask.len
  for x in 0 ..< mask.len:
    let level = levels[mask[x]].uint16
    for i in 4 * x .. 4 * x + 3:
      rgba[i] = line[i].over(rgba[i], level)

{.pop.}

proc paint*(
    painter: var ImagePainter,
    image: ReducedImage,
    lay: ImageLay,
    alpha: float64,
    rgba: var openArray[byte],
    width: int,
    area: PixelBox,
    mask: openArray[byte] = [],
    masked = PixelBox(),
) =
  ## Composites the part of an upright image that lies in `area` onto the premultiplied
  ## pixels of a picture `width` pixels wide. `area` lies in the picture, and in `masked` when
  ## there is a mask, which has a byte for each pixel of that.
  let
    part = lay.pixels.intersection(area) # Without rows when it is empty.
    levels = alpha.levels
    size = 4 * part.width
  painter.across.set(lay.across, part.left, part.right, image.colour.halvings)
  painter.down.set(lay.down, part.top, part.bottom, image.colour.halvings)
  painter.line.setLen(size)
  for row in 0 ..< part.height:
    if not painter.down.repeats(row):
      painter.setRow(image.colour, lay.isTurned, row)
    let
      y = part.top + row
      at = 4 * (y * width + part.left)
    template shown(): untyped =
      rgba.toOpenArray(at, at + size - 1)

    if mask.len > 0:
      let start = (y - masked.top) * masked.width + part.left - masked.left
      shown.blendThrough(
        painter.line, mask.toOpenArray(start, start + part.width - 1), levels
      )
    elif levels[255] == 255:
      copyMem(addr rgba[at], addr painter.line[0], size)
    else:
      shown.blend(painter.line, levels[255])
