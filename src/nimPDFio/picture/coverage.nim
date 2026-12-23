## Flattens paths and turns their boundaries into pixel coverage.
## Every boundary adds its signed area and height to the pixels it crosses, and a sum
## along each row then gives the winding. The cost grows with the length of the
## boundaries, however often they cross. Coverage is exact to a byte, except inside a
## pixel shared by several boundaries: areas wound in the same direction add up there
## to a full pixel at most, and areas wound in opposite directions cancel.
## Each item is smoothed by itself, so fills sharing an edge can show a seam. Strokes
## that turn tighter than the pen is wide can gain up to a pixel of width. A hairline's
## mitre is drawn as a bevel.
import std/[bitops, math]
import ../geometry, ../draw/list

type
  Vec* = object ## A position or offset in device pixels.
    x*, y*: float64

  Spot = object # A position in 1/65536 pixel from the top left of an item's frame.
    x, y: int64

  HalfPlane = object # Keeps the points whose product with `normal` reaches `least`.
    normal: Vec
    least: float64

  Coverage* = object
    ## Work space for the items of one picture. Uses about eight bytes for every
    ## pixel of the largest item's visible box.
    toPixels: Matrix
    size, page: Spot
      ## The picture's far corner, and where the transform puts the page's origin.
    # The rest describes the item's own frame of whole pixels inside the picture.
    column, row: int ## Its place in the picture.
    width, height: int
    origin: Spot ## `page` as seen from the frame.
    left, top, right, bottom: int64 ## The clip, as seen from the frame.
    turned: bool ## Whether the clip also needs `sides`, being at an angle.
    sides: array[4, HalfPlane]
    cells: seq[int64]
      ## The change of coverage from the pixel to the left, in 1/Whole. Rows of
      ## `stride`. All zero between items.
    marks: seq[uint64] ## One bit for each group of cells changed. Rows of `markStride`.
    stride, markStride: int
    first, last: int ## The rows with changed cells.
    steps*: int ## Rows, pixels and groups visited since the start, to bound the work.

const
  PixelBits = 16
  Pixel = 1'i64 shl PixelBits
  Whole = 2 * Pixel * Pixel ## Coverage of a full pixel, twice its area.
  GroupBits = 2
  Group = 1 shl GroupBits ## Cells sharing a mark.
  Far = float64(1'i64 shl 33)
    ## Pixels from the page's origin that a Spot can hold. A boundary is then no longer
    ## than 2^50 units, and a point worked out on it never rounds to beyond its ends.

func `+`*(a, b: Vec): Vec {.inline.} =
  ## Translate a point by an offset.
  Vec(x: a.x + b.x, y: a.y + b.y)

func `-`*(a, b: Vec): Vec {.inline.} =
  ## Subtract two device coordinates.
  Vec(x: a.x - b.x, y: a.y - b.y)

func `*`*(a: Vec, k: float64): Vec {.inline.} =
  ## Scale a vector.
  Vec(x: a.x * k, y: a.y * k)

func dot*(a, b: Vec): float64 {.inline.} =
  ## Multiply two vectors into a scalar.
  a.x * b.x + a.y * b.y

func linear*(m: Matrix, v: Vec): Vec {.inline.} =
  ## Transform an offset, leaving out the translation.
  Vec(x: m[0] * v.x + m[2] * v.y, y: m[1] * v.x + m[3] * v.y)

func pixel(m: Matrix, p: Point): Vec {.inline.} =
  m.linear(Vec(x: p.x, y: p.y))

proc cubic(points: var seq[Vec], a, b, c, d: Vec) {.noinline.} =
  # Bound chord error by the second differences. Even subdivision also
  # samples the midpoint of a cubic whose endpoints coincide.
  let
    u = a - b * 2 + c
    v = b - c * 2 + d
    curvature = max(max(abs(u.x), abs(u.y)), max(abs(v.x), abs(v.y)))
    steps = min(4096.0, ceil(sqrt(12 * curvature) * 0.5)).int * 2
  for i in 1 ..< steps:
    let
      t = i.float64 / steps.float64
      s = 1 - t
    points.add(
      a * (s * s * s) + b * (3 * s * s * t) + c * (3 * s * t * t) + d * (t * t * t)
    )
  points.add(d)

iterator contours*(
    verbs: openArray[PathVerb], pts: openArray[Point], m: Matrix, points: var seq[Vec]
): bool =
  ## Yield each subpath's closed flag with its device coordinates in `points`,
  ## which leave out the transform's translation. A subpath of one point is yielded
  ## only when it is closed.
  var
    k = 0
    begun = false # A second close in a row adds no subpath.
  points.setLen(0)
  for verb in verbs:
    case verb
    of pvMove:
      if points.len > 1:
        yield false
      points.setLen(0)
      points.add(m.pixel(pts[k]))
      begun = true
      inc k
    of pvLine:
      points.add(m.pixel(pts[k]))
      inc k
    of pvCubic:
      let start =
        if points.len == 0:
          Vec()
        else:
          points[^1]
      points.cubic(start, m.pixel(pts[k]), m.pixel(pts[k + 1]), m.pixel(pts[k + 2]))
      k += 3
    of pvClose:
      if points.len > 1 or (begun and points.len == 1):
        yield true
        points.setLen(1)
      begun = false
  if points.len > 1:
    yield false

func nearest(v: float64): int64 {.inline.} =
  # Adding 1.5 * 2^52 leaves the integer in the low bits, halves going to the even
  # neighbour. A shift by whole pixels never changes the outcome. Holds within 2^51.
  const Shift = 6755399441055744.0
  cast[int64](v + Shift) -% cast[int64](Shift)

func isNear(p: Vec): bool {.inline.} =
  # False for NaN too.
  abs(p.x) <= Far and abs(p.y) <= Far

func spot(p: Vec, origin: Spot): Spot {.inline.} =
  # Round before adding the origin: tiles whose origins are whole pixels apart
  # then agree on every vertex.
  Spot(
    x: nearest(p.x * Pixel.float64) + origin.x,
    y: nearest(p.y * Pixel.float64) + origin.y,
  )

func within[T](v, least, most: T): T {.inline.} =
  # `clamp` is a call, which the short boundaries of a page would make by the million.
  max(least, min(v, most))

func held(v, limit: float64): float64 {.inline.} =
  if v == v:
    v.within(-limit, limit)
  else:
    0.0

func held(p: Vec, limit: float64): Vec {.inline.} =
  # NaN becomes zero, so that both boundaries at a vertex still meet there.
  Vec(x: held(p.x, limit), y: held(p.y, limit))

func initCoverage*(width, height: int, m: Matrix): Coverage =
  ## Prepare for a picture drawn through `m`. Call `begin` before each item.
  Coverage(
    toPixels: m,
    size: Spot(x: width * Pixel, y: height * Pixel),
    page: Vec(x: m[4], y: m[5]).held(Far).spot(Spot()),
    last: -1,
  )

# The routines up to `pop` run without checks. Their rows lie in 0 ..< height, because
# `line` cuts y to top .. bottom first. Their columns lie in 0 .. width, because x is cut
# to left .. right, and a row of `stride` cells has room for the two after the last pixel.
# Coordinates stay below 2^53, and one boundary changes a cell by 2^33 at most. Every
# cell changed gets its mark, or it would still hold its change in the next item.
{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}

proc deposit(cells: var openArray[int64], first: int, a, b, height: int64) {.inline.} =
  # Add a boundary between two x positions in one pixel of the row that begins at
  # `first`. `height` is negative for one that runs upwards.
  let
    col = min(a, b) shr PixelBits
    beyond = (a + b - (col shl (PixelBits + 1))) * height
  cells[first + col.int] += height * (2 * Pixel) - beyond
  cells[first + col.int + 1] += beyond

proc mark(marks: var openArray[uint64], first: int, a, b: int64) {.inline.} =
  # Note the groups from one x position to the pixel after another.
  let
    start = int(a shr (PixelBits + GroupBits))
    stop = int((b + Pixel) shr (PixelBits + GroupBits))
    low = 1'u64 shl (start and 63)
    high = 2'u64 shl (stop and 63)
  if start shr 6 == stop shr 6:
    marks[first + start shr 6] = marks[first + start shr 6] or (high - low)
  else:
    marks[first + start shr 6] = marks[first + start shr 6] or (0'u64 - low)
    for word in start shr 6 + 1 ..< stop shr 6:
      marks[first + word] = high(uint64)
    marks[first + stop shr 6] = marks[first + stop shr 6] or (high - 1)

proc across(
    cells: var openArray[int64],
    first: int,
    left, right, lo, hi, height, sign: int64,
    steepness: float64,
) {.inline.} =
  # Add the part of a boundary within one row that crosses several pixels, from `lo`
  # left of the right side to `hi` right of the left side. All heights are measured
  # from `lo`, wherever the picture begins, so that tiles agree.
  let stop = min(hi, right)
  template reached(column: int64): int64 =
    min(height, nearest(float64(column - lo) * steepness))

  var
    x = lo
    done = 0'i64
  if lo < left:
    x = left
    done = reached(x)
    cells.deposit(first, left, left, done * sign)
  while x < stop:
    let
      next = min(stop, ((x shr PixelBits) + 1) shl PixelBits)
      upTo =
        if next == hi:
          height
        else:
          reached(next)
    cells.deposit(first, x, next, (upTo - done) * sign)
    done = upTo
    x = next
  if done < height:
    cells.deposit(first, right, right, (height - done) * sign)

proc trace(
    cells: var openArray[int64],
    marks: var openArray[uint64],
    stride, markStride: int,
    left, right, top, bottom: int64,
    p, q: Spot,
    sign: int64,
) =
  # Add the rows top ..< bottom of a boundary, p being its upper end. Whatever leaves
  # the clip to the left or right stands on its edge instead, which keeps the winding
  # of every point inside.
  let
    slope = float64(q.x - p.x) / float64(q.y - p.y)
    steepness = abs(1 / slope)
    start = within(min(p.x, q.x), left, right)
    stop = within(max(p.x, q.x), left, right)
    # Most boundaries are too short for each row to need marks of its own.
    short = stop - start < Group * Pixel
  template at(height: int64): int64 =
    p.x + nearest(float64(height - p.y) * slope)

  var
    y = top
    x = at(top)
    row = int(top shr PixelBits)
  while y < bottom:
    let
      nextY = min(bottom, (row.int64 + 1) shl PixelBits)
      nextX = at(nextY)
      lo = min(x, nextX)
      hi = max(x, nextX)
      height = nextY - y
    if hi <= left or lo >= right:
      let edge = within(lo, left, right)
      cells.deposit(row * stride, edge, edge, height * sign)
      if not short:
        marks.mark(row * markStride, edge, edge)
    else:
      if lo shr PixelBits == hi shr PixelBits and lo >= left and hi < right:
        cells.deposit(row * stride, x, nextX, height * sign)
      else:
        cells.across(row * stride, left, right, lo, hi, height, sign, steepness)
      if not short:
        marks.mark(row * markStride, max(lo, left), min(hi, right))
    y = nextY
    x = nextX
    inc row
  if short:
    for row in int(top shr PixelBits) .. int((bottom - 1) shr PixelBits):
      marks.mark(row * markStride, start, stop)

proc line(c: var Coverage, a, b: Spot) {.inline.} =
  # Add one boundary, most often a short one.
  let
    down = a.y < b.y
    p = if down: a else: b
    q = if down: b else: a
    sign = if down: 1'i64 else: -1'i64
    top = max(p.y, c.top)
    bottom = min(q.y, c.bottom)
    lo = min(p.x, q.x)
    hi = max(p.x, q.x)
  # Past the frame's own right edge nothing is left to sum.
  if top < bottom and (lo < c.right or c.right < c.width * Pixel):
    let
      firstRow = int(top shr PixelBits)
      lastRow = int((bottom - 1) shr PixelBits)
    c.first = min(c.first, firstRow)
    c.last = max(c.last, lastRow)
    if firstRow == lastRow and lo shr PixelBits == hi shr PixelBits and lo >= c.left and
        hi < c.right and top == p.y and bottom == q.y:
      inc c.steps
      c.cells.deposit(firstRow * c.stride, a.x, b.x, (bottom - top) * sign)
      c.marks.mark(firstRow * c.markStride, lo, hi)
    else:
      c.steps +=
        lastRow - firstRow + 1 +
        int((within(hi, c.left, c.right) - within(lo, c.left, c.right)) shr PixelBits)
      trace(
        c.cells, c.marks, c.stride, c.markStride, c.left, c.right, top, bottom, p, q,
        sign,
      )

{.pop.}

proc cut(c: var Coverage, a, b: Vec, side: int) =
  # Move what lies outside one side of a clip straight onto that side. The winding
  # of the points inside stays as it was, and that of the points outside is zero.
  if side == c.sides.len:
    c.line(a.held(Far).spot(c.origin), b.held(Far).spot(c.origin))
  else:
    let
      s = c.sides[side]
      da = a.dot(s.normal) - s.least
      db = b.dot(s.normal) - s.least
      start =
        if da < 0:
          a - s.normal * da
        else:
          a
      finish =
        if db < 0:
          b - s.normal * db
        else:
          b
    if (da < 0) == (db < 0):
      c.cut(start, finish, side + 1)
    else:
      let middle = a + (b - a) * (da / (da - db))
      c.cut(start, middle, side + 1)
      c.cut(middle, finish, side + 1)

proc near(c: var Coverage, a, b: Vec) {.inline.} =
  if c.turned:
    c.cut(a, b, 0)
  else:
    c.line(a.spot(c.origin), b.spot(c.origin))

func crossing(a, b: Vec, x: float64): Vec {.inline.} =
  # Where a line reaches `x`. Taking the intercept first keeps its height near the
  # origin even if both ends are 1e30 pixels away.
  let
    slope = (b.y - a.y) / (b.x - a.x)
    close = if abs(a.x) < abs(b.x): a else: b
  Vec(x: x, y: (close.y - close.x * slope) + x * slope)

func transposed*(v: Vec): Vec {.inline.} =
  ## Swap the coordinates.
  Vec(x: v.y, y: v.x)

proc distant(c: var Coverage, a, b: Vec) =
  # Move what lies outside the square a Spot can hold onto its sides, as `cut` does.
  # In between the crossings of the sides the moved line is straight again.
  # Past 2^33 pixels, an edge keeps its side of the picture only roughly.
  let
    a = a.held(1e100)
    b = b.held(1e100)
  var
    stops: array[5, tuple[share: float64, at: Vec]]
    n = 0
  template pass(part: float64, place: Vec) =
    let share = part
    var k = n
    while k > 0 and stops[k - 1].share > share:
      stops[k] = stops[k - 1]
      dec k
    stops[k] = (share, place)
    inc n

  for side in [-Far, Far]:
    if (a.x < side) != (b.x < side):
      pass((side - a.x) / (b.x - a.x), crossing(a, b, side))
    if (a.y < side) != (b.y < side):
      pass(
        (side - a.y) / (b.y - a.y),
        crossing(a.transposed, b.transposed, side).transposed,
      )
  pass(Inf, b)
  var prev = a.held(Far)
  for i in 0 ..< n:
    let next = stops[i].at.held(Far)
    c.near(prev, next)
    prev = next

proc edge*(c: var Coverage, a, b: Vec) {.inline.} =
  ## Add a directed boundary. The boundaries of an item have to form closed contours.
  if a.isNear and b.isNear:
    c.near(a, b)
  else:
    c.distant(a, b)

proc polygon*(c: var Coverage, points: openArray[Vec]) =
  ## Add a contour, including the implicit closing edge of an open fill.
  var prev = points[^1]
  if c.turned:
    for p in points:
      c.edge(prev, p)
      prev = p
  else:
    # Neighbours share a vertex, so round each only once.
    var
      near = prev.isNear
      at =
        if near:
          prev.spot(c.origin)
        else:
          Spot()
    for p in points:
      let
        wasNear = near
        last = at
      near = p.isNear
      if near:
        at = p.spot(c.origin)
      if near and wasNear:
        c.line(last, at)
      else:
        c.distant(prev, p)
      prev = p

func corners(m: Matrix, b: Box): array[4, Vec] {.inline.} =
  # In order around the box. Infinite sides move to where products stay finite.
  let
    p = Vec(x: b.x0, y: b.y0).held(1e39)
    q = Vec(x: b.x1, y: b.y1).held(1e39)
  result = [
    m.linear(p).held(1e100),
    m.linear(Vec(x: q.x, y: p.y)).held(1e100),
    m.linear(q).held(1e100),
    m.linear(Vec(x: p.x, y: q.y)).held(1e100),
  ]

func covered(
    corners: array[4, Vec], origin: Spot
): tuple[first, last: Spot] {.inline.} =
  # The smallest upright rectangle around the corners.
  let
    (a, b, c, d) = (corners[0], corners[1], corners[2], corners[3])
    low =
      Vec(x: min(min(a.x, b.x), min(c.x, d.x)), y: min(min(a.y, b.y), min(c.y, d.y)))
    high =
      Vec(x: max(max(a.x, b.x), max(c.x, d.x)), y: max(max(a.y, b.y), max(c.y, d.y)))
  result = (low.held(Far).spot(origin), high.held(Far).spot(origin))

func clipSides(m: Matrix, b: Box): array[4, HalfPlane] =
  # Place each side by its own page coordinate. The corners of a very long side are
  # too far away to tell where it passes the picture.
  let
    alongX = Vec(x: m[0], y: m[1])
    alongY = Vec(x: m[2], y: m[3])
  for i, (axis, other, low, high) in [
    (alongX, alongY, b.x0, b.x1), (alongY, alongX, b.y0, b.y1)
  ]:
    let
      away = Vec(x: -other.y, y: other.x)
      normal = away * ((if away.dot(axis) < 0: -1.0 else: 1.0) / sqrt(away.dot(away)))
      scale = normal.dot(axis)
    result[2 * i] = HalfPlane(normal: normal, least: held(low, 1e39) * scale)
    result[2 * i + 1] = HalfPlane(normal: normal * -1, least: -held(high, 1e39) * scale)

proc begin*(c: var Coverage, bounds, clip: Box) =
  ## Start an item that is to be cut to the rectangle `clip`. All of it has to lie
  ## within `bounds` and a pixel around; what does not may be lost. Both boxes are in
  ## page coordinates.
  let
    m = c.toPixels
    (first, last) = m.corners(bounds).covered(c.page)
  var
    left = max(0'i64, ((first.x shr PixelBits) - 2) shl PixelBits)
    top = max(0'i64, ((first.y shr PixelBits) - 2) shl PixelBits)
    right = min(c.size.x, ((last.x shr PixelBits) + 3) shl PixelBits)
    bottom = min(c.size.y, ((last.y shr PixelBits) + 3) shl PixelBits)
    shows = not (bounds.isEmpty or clip.isEmpty)
  c.turned = not ((m[1] == 0 and m[2] == 0) or (m[0] == 0 and m[3] == 0))
  if c.turned:
    c.sides = m.clipSides(clip)
  else:
    let (low, high) = m.corners(clip).covered(c.page)
    left = max(left, low.x)
    top = max(top, low.y)
    right = min(right, high.x)
    bottom = min(bottom, high.y)
  if not shows or left >= right or top >= bottom:
    left = 0
    top = 0
    right = 0
    bottom = 0
  c.column = int(left shr PixelBits)
  c.row = int(top shr PixelBits)
  c.width = int((right + Pixel - 1) shr PixelBits) - c.column
  c.height = int((bottom + Pixel - 1) shr PixelBits) - c.row
  let corner = Spot(x: c.column * Pixel, y: c.row * Pixel)
  c.origin = Spot(x: c.page.x - corner.x, y: c.page.y - corner.y)
  c.left = left - corner.x
  c.right = right - corner.x
  c.top = top - corner.y
  c.bottom = bottom - corner.y
  # A boundary standing on the right side changes the two cells after the last pixel.
  c.stride = (c.width + 2 + Group - 1) and not (Group - 1)
  c.markStride = (c.stride shr GroupBits + 63) shr 6
  if c.cells.len < c.stride * c.height:
    c.cells.setLen(c.stride * c.height)
  if c.marks.len < c.markStride * c.height:
    c.marks.setLen(c.markStride * c.height)
  c.first = c.height
  c.last = -1

type Ink = object
  colour: uint64 ## Red, green, blue and full alpha in lanes of 16 bits, red lowest.
  opacity: int64 ## Times 255, in 1/2^20.

# These run without checks as well: a mark stands for a group inside its row of cells,
# `i < width` guards the pixels, and `paint` has found the picture to be complete.
{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}

func alpha(ink: Ink, winding: int64, evenOdd: bool): uint64 {.inline.} =
  # Fold the summed area by the fill rule and round to a byte.
  var area = abs(winding)
  if evenOdd:
    area = area and (2 * Whole - 1)
    if area > Whole:
      area = 2 * Whole - area
  else:
    area = min(area, Whole)
  # 2^33 at most becomes 2^20, and the product stays below 2^48.
  result = uint64((((area shr 13) * ink.opacity) + (1'i64 shl 39)) shr 40)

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

proc paintRow(
    cells: var openArray[int64],
    marks: var openArray[uint64],
    rgba: var openArray[byte],
    evenOdd: bool,
    ink: Ink,
): int =
  # Sum the changes in one row from the left and count the groups read. Between marked
  # groups the coverage is constant. A mark stands for a group inside the row of
  # `cells`, which is longer than that of the pixels.
  let width = rgba.len div 4
  var
    winding = 0'i64
    col = 0
  for word in 0 ..< marks.len:
    var bits = marks[word]
    if bits != 0:
      marks[word] = 0
      while bits != 0:
        let start = (word * 64 + countTrailingZeroBits(bits)) shl GroupBits
        bits = bits and (bits - 1)
        inc result
        if winding != 0 and col < start:
          rgba.blendSpan(col, start, ink, ink.alpha(winding, evenOdd))
        for i in start ..< start + Group:
          winding += cells[i]
          cells[i] = 0
          if winding != 0 and i < width:
            rgba.blend(i, ink, ink.alpha(winding, evenOdd))
        col = start + Group
  if winding != 0:
    rgba.blendSpan(col, width, ink, ink.alpha(winding, evenOdd))

proc paint*(
    c: var Coverage,
    evenOdd: bool,
    rgb: array[3, byte],
    alpha: float64,
    rgba: var openArray[byte],
) =
  ## Composite the area inside the item's boundaries onto the premultiplied pixels of
  ## the whole picture, and forget the boundaries. `alpha` must not be NaN.
  let pictureWidth = int(c.size.x shr PixelBits)
  doAssert rgba.len == 4 * pictureWidth * int(c.size.y shr PixelBits)
  let ink = Ink(
    colour:
      rgb[0].uint64 or (rgb[1].uint64 shl 16) or (rgb[2].uint64 shl 32) or
      (255'u64 shl 48),
    opacity: nearest(clamp(alpha, 0.0, 1.0) * float64(255 shl 20)),
  )
  # The changed rows belong to the frame, and the frame to the picture.
  for row in c.first .. c.last:
    let pixels = 4 * ((c.row + row) * pictureWidth + c.column)
    c.steps +=
      paintRow(
        c.cells.toOpenArray(row * c.stride, (row + 1) * c.stride - 1),
        c.marks.toOpenArray(row * c.markStride, (row + 1) * c.markStride - 1),
        rgba.toOpenArray(pixels, pixels + 4 * c.width - 1),
        evenOdd,
        ink,
      )
  c.first = c.height
  c.last = -1

{.pop.}

proc clear*(c: var Coverage) =
  ## Forget the boundaries added since `begin`.
  for row in c.first .. c.last:
    for i in row * c.stride ..< (row + 1) * c.stride:
      c.cells[i] = 0
    for i in row * c.markStride ..< (row + 1) * c.markStride:
      c.marks[i] = 0
  c.first = c.height
  c.last = -1
