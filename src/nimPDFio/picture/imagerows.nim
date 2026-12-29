## Paints the cells of an image onto the pixels of a picture. The sides of the image have to
## be upright there: as they are in the file, mirrored, or after quarter turns.
##
## Everything is placed in 1/65536 of a pixel before the whole pixels of a tile's own corner
## are taken off, so that a tile is always equal to its part of the whole picture.
##
## A row of the image is worked out as premultiplied RGBA before it is laid over the picture.
## Where its alpha is 255 all over, the bytes are those of the image without a mask. A
## stencil has only an alpha, and its one colour is that of the painter.
from std/algorithm import fill
import ../geometry, ../paint/planes
import ./[blending, composite, coverage, curves]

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

  Layer = object
    ## The colours of an image, or its alpha, under the pixels of a picture.
    across, down: Spans
    first, stop: int ## The cells that any pixel of a row shows.
    means: seq[uint16] ## Of these cells under a row of pixels, in 1/256 of a byte.

  ImagePainter* = object ## Work space for the images of one picture.
    rgb*: array[3, byte] ## The colour of the next stencil.
    colour, alpha: Layer
    sums: seq[uint32] ## Of the cells under a row of pixels, each times its weight.
    shares: seq[uint16] ## Of a row of cells: the colours times their alpha, in 1/256.
    products: seq[uint64] ## Of these under a row of pixels, each times its weight.
    line: seq[byte] ## A row of the image as premultiplied RGBA pixels.
    levels: seq[uint32] ## Of the pixels of `line`, for the mixer.
    shapes: seq[uint32] ## The same, and empty when it needs none.
    worked*: int ## Rows of pixels worked out since the start, to bound the work.

const
  Speck = nearest(0.001 * Pixel.float64)
    ## A side that reaches less far into a pixel leaves it out, as that of a clip does.
  Tilt = 1e-6 ## The part of its length by which a side may lean and still be upright.
  Half = Pixel div 2
  FullBits = 24 ## A byte times such a weight fills 32 bits.
  Full = 1'i64 shl FullBits
  SumBits = FullBits + 8 ## Of a sum of means, each times its weight, below a whole byte.
  HalfSum = 1'u64 shl (SumBits - 1)

func isStencil(image: ReducedImage): bool {.inline.} =
  image.colour.channels == 0

func mainPlane*(image: ReducedImage): lent Plane {.inline.} =
  ## The plane that has the size of the image and its `rows`: of a stencil that is `alpha`.
  # As one `if` expression this would copy the plane, and lend the copy.
  if image.isStencil:
    result = image.alpha
  else:
    result = image.colour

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

func lay*(
    image: ReducedImage, place, toPixels: Matrix, alpha: float64, softMask = false
): ImageLay =
  ## Finds the pixels of an image. `place` puts the unit square on the page. With a soft mask
  ## or a colour key an image is never opaque, whatever that leaves out, nor is a stencil.
  let
    width = image.mainPlane.fullWidth
    height = image.mainPlane.fullHeight
    corner = toPixels.linear(Vec(x: place[4], y: place[5])) # The lower left one.
    right = toPixels.linear(Vec(x: place[0], y: place[1])) # Along a row of the image.
    up = toPixels.linear(Vec(x: place[2], y: place[3]))
    top = corner + up
    other = corner + right
  result = ImageLay(
    stance: stOther,
    isOpaque: alpha >= 1 and not softMask and image.alpha.bytes.len == 0,
  )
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
        result.across = initSide(top.x, corner.x, toPixels[4], height, image.rows)
        result.down = initSide(corner.y, other.y, toPixels[5], width, width)
      else:
        result.across = initSide(corner.x, other.x, toPixels[4], width, width)
        result.down = initSide(top.y, corner.y, toPixels[5], height, image.rows)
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

func add(spans: var Spans, low, high: float64, halvings, held: int) =
  ## Weighs the cells under one more pixel by how much of it each covers. The weights are the
  ## steps between rounded sums, so that their own rounding never adds up. The cells from
  ## `held` on, which a mask lacks, are all opaque and count as one: there can be as many as
  ## a dictionary claims.
  let
    size = 1 shl halvings
    first = min(int(low) shr halvings, held)
    scale = Full.float64 / (high - low)
  var
    cell = first
    done = 0'i64
  spans.cells.add(first)
  while cell < held and float64((cell + 1) * size) < high:
    let upTo = min(Full, nearest((float64((cell + 1) * size) - low) * scale))
    spans.weights.add(uint32(upTo - done))
    done = upTo
    inc cell
  spans.weights.add(uint32(Full - done))
  spans.starts.add(spans.weights.len)

func set(spans: var Spans, side: Side, first, stop, halvings, held, own, full: int) =
  ## Finds the cells under the pixels from `first` to before `stop`. The side has `held`
  ## cells. A mask can have another size than its image: `own` pixels lie along the `full`
  ## ones of the image.
  spans.cells.setLen(0)
  spans.starts.setLen(0)
  spans.starts.add(0)
  spans.weights.setLen(0)
  for pixel in first ..< stop:
    var (low, high) = side.under(pixel)
    if own != full:
      # In this order, so that the end of the image is exactly that of its mask.
      low = low / full.float64 * own.float64
      high = high / full.float64 * own.float64
    spans.add(low, high, halvings, held)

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

{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}

template addUnder(sums, means, spans, first, x: untyped, channels: static int) =
  ## Adds to `sums` the cells under pixel `x` of a row, the first of `means` being cell `first`.
  var at = (spans.cells[x] - first) * channels
  for i in spans.starts[x] ..< spans.starts[x + 1]:
    let weight = spans.weights[i].uint64
    for channel in 0 ..< channels:
      sums[channel] += means[at + channel].uint64 * weight
    at += channels

func setLine(
    line: var openArray[byte],
    means: openArray[uint16],
    spans: Spans,
    first: int,
    channels: static int,
) =
  ## Sets a row of pixels to the means of the cells under them.
  doAssert line.len == 4 * spans.cells.len
  for x in 0 ..< spans.cells.len:
    var sums: array[channels, uint64]
    sums.addUnder(means, spans, first, x, channels)
    for channel in 0 .. 2:
      line[4 * x + channel] =
        byte((sums[min(channel, channels - 1)] + HalfSum) shr SumBits)
    line[4 * x + 3] = 255

func premultiplied(sum, opacity: uint64): byte {.inline.} =
  ## A colour times its opacity, rounded once.
  # Both in 1/65536 of a byte, so that the product fits.
  byte(((sum shr 16) * (opacity shr 16) + 255 * HalfSum) div (255'u64 shl SumBits))

func setLineThrough(
    line: var openArray[byte],
    means, alphaMeans: openArray[uint16],
    spans, alphaSpans: Spans,
    first, alphaFirst: int,
    isByAlpha: bool,
    channels: static int,
) =
  ## The same through a soft mask. The means of colours that count by their alpha are
  ## premultiplied, others are here, and rounded once.
  doAssert line.len == 4 * spans.cells.len and alphaSpans.cells.len == spans.cells.len
  for x in 0 ..< spans.cells.len:
    var
      sums: array[channels, uint64]
      opacities: array[1, uint64]
    sums.addUnder(means, spans, first, x, channels)
    opacities.addUnder(alphaMeans, alphaSpans, alphaFirst, x, 1)
    let opacity = opacities[0]
    for channel in 0 .. 2:
      let sum = sums[min(channel, channels - 1)]
      line[4 * x + channel] =
        if isByAlpha:
          byte((sum + HalfSum) shr SumBits)
        else:
          premultiplied(sum, opacity)
    line[4 * x + 3] = byte((opacity + HalfSum) shr SumBits)

func setLine(
    line: var openArray[byte],
    rgb: array[3, byte],
    alphaMeans: openArray[uint16],
    alphaSpans: Spans,
    alphaFirst: int,
) =
  ## The same for a stencil: one colour, as opaque as the means of its alpha.
  doAssert line.len == 4 * alphaSpans.cells.len
  for x in 0 ..< alphaSpans.cells.len:
    var opacities: array[1, uint64]
    opacities.addUnder(alphaMeans, alphaSpans, alphaFirst, x, 1)
    let opacity = opacities[0]
    for channel in 0 .. 2:
      line[4 * x + channel] = premultiplied(rgb[channel].uint64 shl SumBits, opacity)
    line[4 * x + 3] = byte((opacity + HalfSum) shr SumBits)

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

func share(colour, alpha: byte): uint16 {.inline.} =
  ## A colour times its alpha in 1/256 of a byte, rounded: 256 times the colour at 255. No
  ## step passes 16 bits.
  let
    product = colour.uint16 * alpha
    part = product + 127 # A byte times 255 and more, for the quotient by 255.
  product + (part + 1 + (part shr 8)) shr 8

func setShares(
    shares: var openArray[uint16], cells, alpha: openArray[byte], channels: static int
) =
  ## Multiplies the colours of a row of cells by their alpha.
  doAssert shares.len == cells.len and cells.len == alpha.len * channels
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< alpha.len:
    for channel in 0 ..< channels:
      shares[i * channels + channel] = share(cells[i * channels + channel], alpha[i])
  {.pop.}

func addShares(
    products: var openArray[uint64], shares: openArray[uint16], weight: uint32
) =
  doAssert products.len == shares.len
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< products.len:
    products[i] += shares[i].uint64 * weight
  {.pop.}

func addSharesAlong(
    products: var openArray[uint64],
    cells, alpha: openArray[byte],
    width: int,
    weights: openArray[uint32],
    channels: static int,
) =
  ## As `addAlong`, for an image turned by a quarter whose colours count by their alpha. Both
  ## planes have `width` cells in a row.
  let rows = products.len div channels
  doAssert rows == 0 or (rows - 1) * width + weights.len <= alpha.len
  doAssert cells.len == alpha.len * channels
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< rows:
    for k in 0 ..< weights.len:
      let at = i * width + k
      for channel in 0 ..< channels:
        products[i * channels + channel] +=
          share(cells[at * channels + channel], alpha[at]).uint64 * weights[k]
  {.pop.}

func setMeans(means: var openArray[uint16], products: openArray[uint64]) =
  doAssert means.len == products.len
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< means.len:
    means[i] = uint16((products[i] + (1'u64 shl (FullBits - 1))) shr FullBits)
  {.pop.}

template withChannels(plane: Plane, body: untyped) =
  ## Runs `body` with the constant `channels`, the number of a plane.
  if plane.channels == 1:
    const channels {.inject.} = 1
    body
  else:
    const channels {.inject.} = 3
    body

func set(layer: var Layer, plane, image: Plane, lay: ImageLay, part: PixelBox) =
  ## Finds the cells of `plane` under the pixels of `part`. `image` has the size of the image.
  let
    width = (plane.width, plane.fullWidth, image.fullWidth)
    height = (plane.height, plane.fullHeight, image.fullHeight)
    (across, down) =
      if lay.isTurned:
        (height, width)
      else:
        (width, height)
  layer.across.set(
    lay.across, part.left, part.right, plane.halvings, across[0], across[1], across[2]
  )
  layer.down.set(
    lay.down, part.top, part.bottom, plane.halvings, down[0], down[1], down[2]
  )
  if part.width > 0:
    (layer.first, layer.stop) = layer.across.reached

func addRow(
    sums: var openArray[uint32], layer: Layer, plane: Plane, isTurned: bool, row: int
) =
  ## Sums the cells of a plane under a row of the picture, down the picture. Rows of cells
  ## that a mask lacks are opaque.
  let
    start = layer.down.starts[row]
    count = layer.down.count(row)
    stride = plane.width * plane.channels
  if isTurned:
    # Across the picture lie rows of the plane, down it the columns from this one on.
    let
      there = clamp(plane.height - layer.first, 0, layer.stop - layer.first)
      at = layer.first * stride + layer.down.cells[row] * plane.channels
    if there > 0:
      plane.withChannels:
        sums.toOpenArray(0, there * channels - 1).addAlong(
          plane.bytes.toOpenArray(at, plane.bytes.high),
          stride,
          layer.down.weights.toOpenArray(start, start + count - 1),
          channels,
        )
    for i in there * plane.channels ..< sums.len:
      sums[i] = 255 * uint32(Full)
  else:
    for i in 0 ..< count:
      let
        y = layer.down.cells[row] + i
        weight = layer.down.weights[start + i]
      if y < plane.height:
        let at = y * stride + layer.first * plane.channels
        sums.addCells(plane.bytes.toOpenArray(at, at + sums.len - 1), weight)
      else:
        for sum in sums.mitems:
          sum += 255 * weight

proc addProducts(
    painter: var ImagePainter, image: ReducedImage, isTurned: bool, row: int
) =
  ## The same for the colours of an image that count by their alpha.
  let
    start = painter.colour.down.starts[row]
    count = painter.colour.down.count(row)
    cell = painter.colour.down.cells[row]
    width = image.colour.width
    first = painter.colour.first
    size = painter.colour.stop - first
  image.colour.withChannels:
    if isTurned:
      let at = first * width + cell
      painter.products.addSharesAlong(
        image.colour.bytes.toOpenArray(at * channels, image.colour.bytes.high),
        image.alpha.bytes.toOpenArray(at, image.alpha.bytes.high),
        width,
        painter.colour.down.weights.toOpenArray(start, start + count - 1),
        channels,
      )
    else:
      painter.shares.setLen(size * channels)
      for i in 0 ..< count:
        let at = (cell + i) * width + first
        painter.shares.setShares(
          image.colour.bytes.toOpenArray(at * channels, (at + size) * channels - 1),
          image.alpha.bytes.toOpenArray(at, at + size - 1),
          channels,
        )
        painter.products.addShares(
          painter.shares, painter.colour.down.weights[start + i]
        )

proc setMeans(
    painter: var ImagePainter, layer: var Layer, plane: Plane, isTurned: bool, row: int
) =
  ## Works out the means of the cells of a plane under a row of the picture.
  let size = (layer.stop - layer.first) * plane.channels
  painter.sums.setLen(size)
  zeroMem(addr painter.sums[0], size * sizeof(painter.sums[0]))
  painter.sums.addRow(layer, plane, isTurned, row)
  layer.means.setLen(size)
  layer.means.setMeans(painter.sums)

proc setRow(painter: var ImagePainter, image: ReducedImage, isTurned: bool, row: int) =
  ## Works out a row of the picture: the mean of the image under each of its pixels.
  inc painter.worked
  let isByAlpha = image.isByAlpha
  if isByAlpha:
    let size = (painter.colour.stop - painter.colour.first) * image.colour.channels
    painter.products.setLen(size)
    zeroMem(addr painter.products[0], size * sizeof(painter.products[0]))
    painter.addProducts(image, isTurned, row)
    painter.colour.means.setLen(size)
    painter.colour.means.setMeans(painter.products)
  else:
    painter.setMeans(painter.colour, image.colour, isTurned, row)
  if image.alpha.bytes.len > 0:
    painter.setMeans(painter.alpha, image.alpha, isTurned, row)
    image.colour.withChannels:
      painter.line.setLineThrough(
        painter.colour.means, painter.alpha.means, painter.colour.across,
        painter.alpha.across, painter.colour.first, painter.alpha.first, isByAlpha,
        channels,
      )
  else:
    image.colour.withChannels:
      painter.line.setLine(
        painter.colour.means, painter.colour.across, painter.colour.first, channels
      )

proc setStencilRow(
    painter: var ImagePainter, image: ReducedImage, isTurned: bool, row: int
) =
  ## The same for a stencil.
  inc painter.worked
  painter.setMeans(painter.alpha, image.alpha, isTurned, row)
  painter.line.setLine(
    painter.rgb, painter.alpha.means, painter.alpha.across, painter.alpha.first
  )

# Onto the picture

func levels(alpha: float64): array[256, byte] =
  ## The opacity times each byte of a clip's mask, rounded once.
  for mask in 0 .. 255:
    result[mask] = byte(int(alpha.within(0.0, 1.0) * mask.float64 + 0.5))

# These run without checks: the lengths are compared before each loop.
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

func overBy(source, backdrop: byte, level, opacity: uint32): byte {.inline.} =
  ## A premultiplied byte over another one, rounded once. `opacity` is that of its pixel times
  ## `level`. At 255 times `level` it gives what `over` gives. The most is 255 * 65025.
  byte((255 * level * source + (65025 - opacity) * backdrop + 32512) div 65025)

func blendByAlpha(rgba: var openArray[byte], line: openArray[byte], level: byte) =
  ## Lays pixels that have an opacity of their own over those of the picture.
  doAssert rgba.len == line.len and rgba.len mod 4 == 0
  let level = level.uint32
  for x in 0 ..< rgba.len div 4:
    let opacity = line[4 * x + 3] * level
    for i in 4 * x .. 4 * x + 3:
      rgba[i] = line[i].overBy(rgba[i], level, opacity)

func blendByAlpha(
    rgba: var openArray[byte], line, mask: openArray[byte], levels: array[256, byte]
) =
  ## The same through a clip, which has a byte for each pixel.
  doAssert rgba.len == line.len and rgba.len == 4 * mask.len
  for x in 0 ..< mask.len:
    let
      level = levels[mask[x]].uint32
      opacity = line[4 * x + 3] * level
    for i in 4 * x .. 4 * x + 3:
      rgba[i] = line[i].overBy(rgba[i], level, opacity)

{.pop.}

proc setLevels(
    painter: var ImagePainter,
    count: int,
    mask: openArray[byte],
    levels: array[256, byte],
) =
  ## Finds the level that each pixel of a row has for its blend mode, the one that `blend` and
  ## its like work with.
  painter.levels.setLen(count)
  if mask.len > 0:
    for x in 0 ..< count:
      painter.levels[x] = ByteLevel * levels[mask[x]]
  else:
    painter.levels.fill(ByteLevel * levels[255])

proc setShapes(
    painter: var ImagePainter, count: int, alphaIsShape: bool, mask: openArray[byte]
) =
  ## Finds the shape of a row, as far as a clip lets it through: all of it, whatever the
  ## opacity of its pixels is, or with `alphaIsShape` what their own alpha leaves of it.
  painter.shapes.setLen(count)
  if mask.len > 0:
    for x in 0 ..< count:
      painter.shapes[x] = ByteShape * mask[x]
  else:
    painter.shapes.fill(WholeShape)
  if alphaIsShape:
    for x in 0 ..< count:
      # Without a rest: each shape is a multiple of `ByteShape`, and that one of 255.
      painter.shapes[x] = painter.shapes[x] div 255 * painter.line[4 * x + 3]

proc layLine(
    painter: var ImagePainter,
    row: var openArray[byte],
    hasAlpha: bool,
    levels: array[256, byte],
    mask: openArray[byte],
) =
  ## Lays the row worked out last over that of the picture, in the normal mode.
  if mask.len > 0:
    if hasAlpha:
      row.blendByAlpha(painter.line, mask, levels)
    else:
      row.blendThrough(painter.line, mask, levels)
  elif hasAlpha:
    row.blendByAlpha(painter.line, levels[255])
  elif levels[255] == 255:
    copyMem(addr row[0], addr painter.line[0], row.len)
  else:
    row.blend(painter.line, levels[255])

proc paint*(
    painter: var ImagePainter,
    image: ReducedImage,
    lay: ImageLay,
    alpha: float64,
    rgba: var openArray[byte],
    mixer: var Mixer,
    target: PixelBox,
    area: PixelBox,
    mask: openArray[byte] = [],
    masked = PixelBox(),
    shapeMask: openArray[byte] = [],
    softMask = false,
) =
  ## Composites the part of an upright image that lies in `area` onto the premultiplied
  ## pixels of `target`, a part of the picture, as `mixer` says. `area` lies in
  ## `target`, and in `masked` when there is a mask, which has a byte for each pixel of that.
  let
    part = lay.pixels.intersection(area) # Without rows when it is empty.
    levels = alpha.levels
    size = 4 * part.width
    hasAlpha = image.alpha.bytes.len > 0
    isStencil = image.isStencil
    alphaIsShape = image.alphaIsShape or isStencil
  # Of a stencil this is laid as its alpha is, so both tell the same rows alike.
  painter.colour.set(image.mainPlane, image.mainPlane, lay, part)
  if hasAlpha:
    painter.alpha.set(image.alpha, image.mainPlane, lay, part)
  let isPlain = mixer.isPlain(lay.isOpaque)
  painter.line.setLen(size)
  painter.shapes.setLen(0)
  for row in 0 ..< part.height:
    if not (
      painter.colour.down.repeats(row) and
      (not hasAlpha or painter.alpha.down.repeats(row))
    ):
      if isStencil:
        painter.setStencilRow(image, lay.isTurned, row)
      else:
        painter.setRow(image, lay.isTurned, row)
    let
      y = part.top + row
      first = (y - target.top) * target.width + part.left - target.left
      start = (y - masked.top) * masked.width + part.left - masked.left
    template clip(): untyped =
      mask.toOpenArray(start, start + (if mask.len > 0: part.width else: 0) - 1)

    if isPlain:
      painter.layLine(
        rgba.toOpenArray(4 * first, 4 * first + size - 1), hasAlpha, levels, clip
      )
    else:
      if row == 0 or mask.len > 0:
        painter.setLevels(part.width, clip, levels)
      if mixer.needsShapes and (row == 0 or mask.len > 0 or alphaIsShape):
        if softMask:
          let stop = start + (if shapeMask.len > 0: part.width else: 0) - 1
          painter.setShapes(
            part.width, alphaIsShape, shapeMask.toOpenArray(start, stop)
          )
        else:
          painter.setShapes(part.width, alphaIsShape, clip)
      mixer.mix(rgba, first, painter.line, painter.levels, painter.shapes)
