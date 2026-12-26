## Turns the boundaries of paths into pixel coverage.
## Every boundary adds its signed area and height to the pixels it crosses, and a sum
## along each row then gives the winding. The cost grows with the length of the
## boundaries, however often they cross. Coverage is exact to a byte, except inside a
## pixel shared by several boundaries: areas wound in the same direction add up there
## to a full pixel at most, and areas wound in opposite directions cancel.
## Each item is smoothed by itself, so fills sharing an edge can show a seam. Strokes
## that turn tighter than the pen is wide can gain up to a pixel of width. A hairline's
## mitre is drawn as a bevel.
import std/math
import ../[geometry, limits]
import ./[blending, composite, curves, stretches]

export curves except Far, isNear, within, held

type
  Spot = object # A position in 1/65536 pixel from the top left of an item's frame.
    x, y: int64

  PixelBox* = object
    ## Whole pixels of a picture. `right` and `bottom` are the first ones left out.
    left*, top*, right*, bottom*: int

  Target* = object
    ## What `paint` puts items on: the picture, or a layer that is laid over it later.
    area*: PixelBox ## The pixels that it holds.
    cut*: PixelBox ## The part of `area` that takes paint. An item is begun within it.
    touched*: PixelBox ## Around all that was painted on it.

  Coverage* = object
    ## Work space for the items of one picture. Uses about eight bytes for every
    ## pixel of the largest item's or clip's visible box.
    toPixels: Matrix
    turned*: bool ## Whether the transform puts the page's rectangles at an angle.
    pixels*: PixelBox ## The whole picture.
    target*: Target
    page: Spot ## Where the transform puts the page's origin.
    # The rest describes the item's own frame of whole pixels inside the picture.
    frame: PixelBox ## Its place in the picture.
    origin: Spot ## `page` as seen from the frame.
    right, bottom: int64
      ## The far corner, as seen from the frame. Zero under a clip without area.
    sided: bool ## Whether the item is also cut to `sides`.
    sides: array[4, HalfPlane]
    cornered: bool ## Whether `corners` can be worked with.
    corners: array[2, array[2, Vec]] ## Where side 0 or 1 meets side 2 or 3.
    cells: seq[int64]
      ## The change of coverage from the pixel to the left, in 1/Whole. Rows of
      ## `stride`. All zero between items.
    marks: seq[uint64] ## One bit for each group of cells changed. Rows of `markStride`.
    stride, markStride: int
    levels, shapes: seq[uint32] ## Of a row of an item, for the mixer.
    first, last: int ## The rows with changed cells.
    steps*: int ## Rows, pixels and groups visited since the start, to bound the work.
    looks*: int
      ## Points worked out on curves and stretches of curves looked at since the start.
    stop*: PdfStop ## Kept only for the current picture.

  Corner = object # A vertex of a contour.
    p: Vec
    near: bool ## Whether a Spot can hold it.
    at: Spot ## Rounded, when it is near.

const
  Few = 16 ## A stretch of so few steps is laid without a look at where it lies.
  BatchSize = 32 ## Vertices held before laying the edges of lines and short curves.

func width*(b: PixelBox): int {.inline.} =
  ## Count the columns.
  b.right - b.left

func height*(b: PixelBox): int {.inline.} =
  ## Count the rows.
  b.bottom - b.top

func intersection*(a, b: PixelBox): PixelBox {.inline.} =
  ## Return the shared pixels. Without any, all four sides are zero.
  result = PixelBox(
    left: max(a.left, b.left),
    top: max(a.top, b.top),
    right: min(a.right, b.right),
    bottom: min(a.bottom, b.bottom),
  )
  if result.left >= result.right or result.top >= result.bottom:
    result = PixelBox()

proc touch*(target: var Target, part: PixelBox) {.inline.} =
  ## Note that pixels were painted on.
  if part.left < part.right and part.top < part.bottom:
    if target.touched.left < target.touched.right:
      target.touched = PixelBox(
        left: min(target.touched.left, part.left),
        top: min(target.touched.top, part.top),
        right: max(target.touched.right, part.right),
        bottom: max(target.touched.bottom, part.bottom),
      )
    else:
      target.touched = part

func spot(p: Vec, origin: Spot): Spot {.inline.} =
  # Round before adding the origin: tiles whose origins are whole pixels apart
  # then agree on every vertex.
  Spot(
    x: nearest(p.x * Pixel.float64) + origin.x,
    y: nearest(p.y * Pixel.float64) + origin.y,
  )

func initCoverage*(width, height: int, m: Matrix): Coverage =
  ## Prepare for a picture drawn through `m`. Call `begin` before each item.
  let pixels = PixelBox(right: width, bottom: height)
  Coverage(
    toPixels: m,
    turned: not ((m[1] == 0 and m[2] == 0) or (m[0] == 0 and m[3] == 0)),
    pixels: pixels,
    target: Target(area: pixels, cut: pixels),
    page: Vec(x: m[4], y: m[5]).held(Far).spot(Spot()),
    last: -1,
  )

# The routines up to `pop` run without checks. Their rows lie in 0 ..< height, because
# `line` cuts y to 0 .. bottom first. Their columns lie in 0 .. width, because x is cut
# to 0 .. right, and a row of `stride` cells has room for the two after the last pixel.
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
    right, lo, hi, height, sign: int64,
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
  if lo < 0:
    x = 0
    done = reached(x)
    cells.deposit(first, 0, 0, done * sign)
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
    right, top, bottom: int64,
    p, q: Spot,
    sign: int64,
) =
  # Add the rows top ..< bottom of a boundary, p being its upper end. Whatever leaves
  # the frame to the left or right stands on its edge instead, which keeps the winding
  # of every point inside.
  let
    slope = float64(q.x - p.x) / float64(q.y - p.y)
    steepness = abs(1 / slope)
    start = within(min(p.x, q.x), 0, right)
    stop = within(max(p.x, q.x), 0, right)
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
    if hi <= 0 or lo >= right:
      let edge = within(lo, 0, right)
      cells.deposit(row * stride, edge, edge, height * sign)
      if not short:
        marks.mark(row * markStride, edge, edge)
    else:
      if lo shr PixelBits == hi shr PixelBits and lo >= 0 and hi < right:
        cells.deposit(row * stride, x, nextX, height * sign)
      else:
        cells.across(row * stride, right, lo, hi, height, sign, steepness)
      if not short:
        marks.mark(row * markStride, max(lo, 0), min(hi, right))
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
    top = max(p.y, 0)
    bottom = min(q.y, c.bottom)
    lo = min(p.x, q.x)
    hi = max(p.x, q.x)
  # Past the frame's right edge nothing is left to sum.
  if top < bottom and lo < c.right:
    let
      firstRow = int(top shr PixelBits)
      lastRow = int((bottom - 1) shr PixelBits)
    c.first = min(c.first, firstRow)
    c.last = max(c.last, lastRow)
    if firstRow == lastRow and lo shr PixelBits == hi shr PixelBits and lo >= 0 and
        hi < c.right and top == p.y and bottom == q.y:
      inc c.steps
      c.cells.deposit(firstRow * c.stride, a.x, b.x, (bottom - top) * sign)
      c.marks.mark(firstRow * c.markStride, lo, hi)
    else:
      c.steps +=
        lastRow - firstRow + 1 +
        int((within(hi, 0, c.right) - within(lo, 0, c.right)) shr PixelBits)
      trace(c.cells, c.marks, c.stride, c.markStride, c.right, top, bottom, p, q, sign)

{.pop.}

func onto(c: Coverage, p: Vec, side: int, depth: float64): Vec {.noinline.} =
  # A point outside a side of the clip, moved straight onto that side. `depth` is the
  # point's own `depth` there, so it is negative. One that then lies outside a later side
  # as well goes to the corner of the two, which is on its way there: all that lies beyond
  # a corner so becomes one vertex, to the last bit, and the boundaries between such
  # vertices add nothing, however many they are. In sheared views, from 6e7 pixels a
  # point up, going to the corner can change the bytes of a tile.
  # Not inlined as a precaution: a vertex that two boundaries share has to come out the
  # same to the last bit, and copies might be compiled differently. No such difference has
  # been seen.
  result = p - c.sides[side].normal * depth
  if side < 2 and c.cornered:
    for later in 2 .. 3:
      if result.depth(c.sides[later]) < 0:
        return c.corners[side][later - 2]

func crossing(a, b: Vec, x: float64): Vec {.inline.} =
  # Where the line through two positions of different `x` reaches another `x`.
  # Taking the intercept first keeps its height near the origin even if both ends are
  # 1e30 pixels away.
  let
    slope = (b.y - a.y) / (b.x - a.x)
    close = if abs(a.x) < abs(b.x): a else: b
  Vec(x: x, y: (close.y - close.x * slope) + x * slope)

iterator inSquare(a, b: Vec): Vec =
  # The vertices after the first of a boundary whose outside parts are moved onto the
  # sides of the square a Spot can hold. In between the crossings of the sides the moved
  # line is straight again.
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
  for i in 0 ..< n:
    yield stops[i].at.held(Far)

proc layMoved(c: var Coverage, a, b: Vec) {.inline.} =
  # Lay a boundary that the sides of a clip have moved. A point moved onto a side at an
  # angle can come to lie outside the square. Holding only the ends would turn the boundary
  # off the side it runs along, so it also gets a vertex where it leaves the square.
  if a.isNear and b.isNear:
    c.line(a.spot(c.origin), b.spot(c.origin))
  else:
    var prev = a.held(Far)
    for next in inSquare(a, b):
      c.line(prev.spot(c.origin), next.spot(c.origin))
      prev = next

proc cut(c: var Coverage, a, b: Vec, side: int) =
  # Move what lies outside one side of a clip onto that side. The winding of the
  # points inside stays as it was, and that of the points outside is zero.
  if side == c.sides.len:
    c.layMoved(a, b)
  else:
    let
      da = a.depth(c.sides[side])
      db = b.depth(c.sides[side])
      start =
        if da < 0:
          c.onto(a, side, da)
        else:
          a
      finish =
        if db < 0:
          c.onto(b, side, db)
        else:
          b
    if (da < 0) == (db < 0):
      c.cut(start, finish, side + 1)
    else:
      let middle = a + (b - a) * (da / (da - db))
      c.cut(start, middle, side + 1)
      c.cut(middle, finish, side + 1)

proc near(c: var Coverage, a, b: Vec) {.inline.} =
  if c.sided:
    c.cut(a, b, 0)
  else:
    c.line(a.spot(c.origin), b.spot(c.origin))

proc distant(c: var Coverage, a, b: Vec) =
  # Move what lies outside the square a Spot can hold onto its sides, as `cut` does with
  # a clip's. Past 2^33 pixels, an edge keeps its side of the picture only roughly.
  var prev = a.held(Far)
  for next in inSquare(a, b):
    c.near(prev, next)
    prev = next

proc edge*(c: var Coverage, a, b: Vec) {.inline.} =
  ## Add a directed boundary. The boundaries of an item have to form closed contours.
  if a.isNear and b.isNear:
    c.near(a, b)
  else:
    c.distant(a, b)

func corner(c: Coverage, p: Vec): Corner {.inline.} =
  result.near = p.isNear
  if result.near:
    result.at = p.spot(c.origin)
  result.p = p

proc join(c: var Coverage, a, b: Corner) {.inline.} =
  # Add the boundary between two vertices. Neighbours share one, so each is rounded
  # only once.
  if c.sided:
    c.edge(a.p, b.p)
  elif a.near and b.near:
    c.line(a.at, b.at)
  else:
    c.distant(a.p, b.p)

proc edges(c: var Coverage, start: Vec, points: openArray[Vec]) {.noinline.} =
  # Keep the edge loop separate from the work that produces the vertices.
  if c.sided:
    var prev = start
    for p in points:
      c.edge(prev, p)
      prev = p
  else:
    var prev = c.corner(start)
    for p in points:
      let next = c.corner(p)
      if prev.near and next.near:
        c.line(prev.at, next.at)
      else:
        c.distant(prev.p, next.p)
      prev = next

proc polygon*(c: var Coverage, points: openArray[Vec]) =
  ## Add a contour, including the implicit closing edge of an open fill.
  c.edges(points[^1], points)

func initWindow(c: Coverage, place: Vec): Window =
  # The frame lies at `low` for a vertex that `spot` rounds to zero.
  let
    low = Vec(x: -c.origin.x.float64, y: -c.origin.y.float64) * (1 / Pixel.float64)
    high = low + Vec(x: c.frame.width.float64, y: c.frame.height.float64)
  Window(place: place, low: low, high: high)

func shift*(c: Coverage): Shift =
  ## Tell how the clip at an angle of the item begun last moves what is outside it. It does
  ## not act without such a clip.
  if c.sided:
    result = initShift(c.initWindow(Vec()), c.sides)

proc stretch(c: var Coverage, w: Window, q: Curve, steps, i0, i1: int) =
  # Lay the steps after `i0` up to `i1` of a curve. A stretch that cannot cross the
  # frame costs one look, whatever its steps. Each stretch works out its own first
  # corner again: handing a corner on would keep the corners of `fill` in memory.
  template corner(i: int): Corner =
    c.corner(q.point(i, steps) + w.place)

  let before = c.looks
  let short = i1 - i0 <= Few
  c.looks += 1 + (if short: i1 - i0 else: 0)
  if (before xor c.looks) >= 256:
    c.stop.checkStop()
  if short:
    var at = corner(i0)
    for i in i0 + 1 .. i1:
      let next = corner(i)
      c.join(at, next)
      at = next
  else:
    let part = q.part(i0.float64 / steps.float64, i1.float64 / steps.float64)
    case w.lie(part, c.sides, c.sided, c.cornered)
    of lUnseen:
      discard
    of lLeft:
      c.join(corner(i0), corner(i1))
    of lAcross:
      let middle = (i0 + i1) div 2
      c.stretch(w, q, steps, i0, middle)
      c.stretch(w, q, steps, middle, i1)

proc outline(
    c: var Coverage,
    verbs: openArray[PathVerb],
    pts: openArray[Point],
    m: Matrix,
    place: Vec,
    canStop: static bool,
) =
  # Lay the contours of a path for `fill`.
  var
    vertices {.noinit.}: array[BatchSize, Vec]
    used = 0
    k = 0
    count = 0 # Vertices of the contour so far.
    first, tip: Vec # Its first and its latest vertex, before `place` is added.

  template flush() =
    # The next batch starts at the end of this one.
    c.edges(vertices[0], vertices.toOpenArray(1, used - 1))
    vertices[0] = vertices[used - 1]
    used = 1

  template lay(v: Vec) =
    let vertex = v
    if used == vertices.len:
      flush()
    if count == 0:
      first = vertex
    vertices[used] = vertex + place
    tip = vertex
    inc used
    inc count

  template close() =
    # Keep the first vertex so the path can continue after a close.
    if count > 1:
      lay(first)
      flush()
      count = 1

  template layVerb(verb: PathVerb) =
    case verb
    of pvMove:
      close()
      count = 0
      used = 0
      lay(m.pixel(pts[k]))
      inc k
    of pvLine:
      lay(m.pixel(pts[k]))
      inc k
    of pvCubic:
      let
        q = [
          (if count == 0: Vec() else: tip),
          m.pixel(pts[k]),
          m.pixel(pts[k + 1]),
          m.pixel(pts[k + 2]),
        ]
        steps = q.stepCount
      if steps < 2:
        lay(q[3])
      elif steps <= Few:
        c.looks += steps + int(count > 0)
        for i in 1 ..< steps:
          lay(q.point(i, steps))
        lay(q[3])
      else:
        # A contour that begins with a curve begins at the end of its first step.
        let done = if count == 0: 1 else: 0
        if done == 1:
          lay(q.point(1, steps))
        flush()
        c.stretch(c.initWindow(place), q, steps, done, steps)
        tip = q[3]
        vertices[0] = tip + place
        inc count
      k += 3
    of pvClose:
      close()

  for i, verb in verbs:
    when canStop:
      c.stop.checkStop(i)
    layVerb(verb)
  close()

proc fill*(
    c: var Coverage,
    verbs: openArray[PathVerb],
    pts: openArray[Point],
    m: Matrix,
    place = Vec(),
) =
  ## Add every contour of a path that `m`, without its translation, and then the offset
  ## `place` put on the picture's pixels. An open contour is closed. Lines and short
  ## curves are laid in batches of at most 32 vertices. Longer curves are laid directly,
  ## leaving out stretches that come to lie beyond the top, bottom or right of the frame
  ## or in one corner of a clip at an angle, and laying one edge for a stretch left of it.
  ## The path is not looked at when the item has no pixels to show in.
  if c.bottom > 0:
    if verbs.len >= 256 and not c.stop.isNil:
      c.outline(verbs, pts, m, place, true)
    else:
      c.outline(verbs, pts, m, place, false)

proc fill*(c: var Coverage, verbs: openArray[PathVerb], pts: openArray[Point]) =
  ## Add every contour of a path in page coordinates.
  c.fill(verbs, pts, c.toPixels)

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

func meeting(a, b: HalfPlane): Vec =
  # Where the lines of two sides cross. Not finite when they do not.
  let det = a.normal.x * b.normal.y - a.normal.y * b.normal.x
  Vec(
    x: (a.least * b.normal.y - b.least * a.normal.y) / det,
    y: (b.least * a.normal.x - a.least * b.normal.x) / det,
  )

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

func under*(c: Coverage, bounds: Box, margin: float64): PixelBox =
  ## The pixels of the picture under a box in page coordinates, each side of which is
  ## moved outwards by `margin` pixels. A thin box keeps at least one column and row.
  if not bounds.isEmpty:
    let
      (low, high) = c.toPixels.corners(bounds).covered(c.page)
      more = nearest(margin * Pixel.float64)
      left = int((low.x - more) shr PixelBits)
      top = int((low.y - more) shr PixelBits)
    result = PixelBox(
      left: left,
      top: top,
      right: max(left + 1, int((high.x + more + Pixel - 1) shr PixelBits)),
      bottom: max(top + 1, int((high.y + more + Pixel - 1) shr PixelBits)),
    ).intersection(c.pixels)

proc begin*(c: var Coverage, area: PixelBox) =
  ## Start an item that shows only in the pixels of `area`, which lie in the picture.
  ## What it has beside them may be lost.
  c.frame = area
  c.sided = false
  c.origin = Spot(x: c.page.x - area.left * Pixel, y: c.page.y - area.top * Pixel)
  c.right = area.width * Pixel
  c.bottom = area.height * Pixel
  # A boundary standing on the right side changes the two cells after the last pixel.
  c.stride = (area.width + 2 + Group - 1) and not (Group - 1)
  c.markStride = (c.stride shr GroupBits + 63) shr 6
  if c.cells.len < c.stride * area.height:
    c.cells.setLen(c.stride * area.height)
  if c.marks.len < c.markStride * area.height:
    c.marks.setLen(c.markStride * area.height)
  c.first = area.height
  c.last = -1

proc begin*(c: var Coverage, area: PixelBox, clip: Box) =
  ## Start an item that shows only in the pixels of `area` and inside a rectangle in page
  ## coordinates that stands at an angle in the picture. One without area shows nothing.
  c.begin(area)
  if clip.x0 < clip.x1 and clip.y0 < clip.y1:
    c.sided = true
    c.sides = c.toPixels.clipSides(clip)
    c.cornered = true
    for i in 0 .. 1:
      for k in 0 .. 1:
        let corner = meeting(c.sides[i], c.sides[2 + k])
        c.corners[i][k] = corner
        c.cornered = c.cornered and abs(corner.x) <= Huge and abs(corner.y) <= Huge
  else:
    # No boundary finds a pixel. The frame stays, as `lower` counts its mask by it.
    c.right = 0
    c.bottom = 0

proc everywhere*(c: var Coverage) =
  ## Add a square around all that can be drawn, for a clip at an angle to cut.
  # Its place depends on the page alone, so that tiles agree: cut from a square around
  # each tile, the same side would be rounded from other vertices in every one.
  c.polygon(
    [
      Vec(x: -Far, y: -Far),
      Vec(x: Far, y: -Far),
      Vec(x: Far, y: Far),
      Vec(x: -Far, y: Far),
    ]
  )

# These run without checks as well: `paint` and `lower` have found the picture and the
# mask to be complete.
{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}

template cellsOf(c: Coverage, row: int): untyped =
  c.cells.toOpenArray(row * c.stride, (row + 1) * c.stride - 1)

template marksOf(c: Coverage, row: int): untyped =
  c.marks.toOpenArray(row * c.markStride, (row + 1) * c.markStride - 1)

proc paint*(
    c: var Coverage,
    evenOdd: bool,
    rgb: array[3, byte],
    alpha: float64,
    rgba: var openArray[byte],
    mixer: var Mixer,
    mask: openArray[byte] = [],
    area = PixelBox(),
    shapeMask: openArray[byte] = [],
    softMask = false,
) =
  ## Composite the area inside the item's boundaries onto the premultiplied pixels of
  ## the target as `mixer` says, and forget the boundaries. `alpha` must not be NaN.
  ## The coverage of each pixel is multiplied by its byte in `mask`, unless that is empty.
  ## It has one for every pixel of `area`, in which the item has to lie.
  let
    target = c.target.area
    width = c.frame.width
    ink = initInk(rgb, alpha)
    maskWidth = if mask.len > 0: width else: 0
    shapeMaskWidth = if shapeMask.len > 0: width else: 0
    isPlain = mixer.isPlain(hidesItsShape = alpha >= 1 and not softMask)
    shapeWidth = if mixer.needsShapes: width else: 0
  doAssert rgba.len == 4 * target.width * target.height and
    c.frame.intersection(target) == c.frame
  doAssert mask.len == 0 or
    (mask.len == area.width * area.height and c.frame.intersection(area) == c.frame)
  if not isPlain and c.levels.len < width:
    c.levels.setLen(width)
    c.shapes.setLen(width)
  # The changed rows belong to the frame, and the frame to the target.
  for row in c.first .. c.last:
    let
      y = c.frame.top + row
      at = (y - target.top) * target.width + c.frame.left - target.left
      maskAt = (y - area.top) * area.width + c.frame.left - area.left
    template clip(): untyped =
      mask.toOpenArray(maskAt, maskAt + maskWidth - 1)

    template pixels(): untyped =
      rgba.toOpenArray(4 * at, 4 * (at + width) - 1)

    c.steps += (
      if isPlain:
        paintRow(c.cellsOf(row), c.marksOf(row), pixels, clip, evenOdd, ink)
      else:
        blendRow(
          c.cellsOf(row),
          c.marksOf(row),
          c.levels.toOpenArray(0, width - 1),
          c.shapes.toOpenArray(0, shapeWidth - 1),
          rgba,
          at,
          clip,
          evenOdd,
          ink,
          mixer,
          shapeMask.toOpenArray(maskAt, maskAt + shapeMaskWidth - 1),
          softMask,
        )
    )
  c.target.touch(
    PixelBox(
      left: c.frame.left,
      top: c.frame.top + c.first,
      right: c.frame.right,
      bottom: c.frame.top + c.last + 1,
    )
  )
  c.first = c.frame.height
  c.last = -1

proc lower*(c: var Coverage, evenOdd: bool, mask: var openArray[byte]) =
  ## Lower each byte of `mask` to the coverage of its pixel by the area inside the item's
  ## boundaries, and forget the boundaries. The mask has one byte for every pixel that
  ## `begin` was given.
  let
    width = c.frame.width
    ink = initInk([0'u8, 0, 0], 1) # The mask is what a fill would paint.
  doAssert mask.len == width * c.frame.height
  for row in 0 ..< c.frame.height:
    let at = row * width
    c.steps +=
      lowerRow(
        c.cellsOf(row),
        c.marksOf(row),
        mask.toOpenArray(at, at + width - 1),
        evenOdd,
        ink,
      )
  c.steps += c.frame.height
  c.first = c.frame.height
  c.last = -1

{.pop.}

proc clear*(c: var Coverage) =
  ## Forget the boundaries added since `begin`.
  for row in c.first .. c.last:
    for i in row * c.stride ..< (row + 1) * c.stride:
      c.cells[i] = 0
    for i in row * c.markStride ..< (row + 1) * c.markStride:
      c.marks[i] = 0
  c.first = c.frame.height
  c.last = -1
