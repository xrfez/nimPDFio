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
import ../geometry
import ./[composite, curves]

export curves

type
  Spot = object # A position in 1/65536 pixel from the top left of an item's frame.
    x, y: int64

  HalfPlane = object # Keeps the points whose product with `normal` reaches `least`.
    normal: Vec
    least: float64

  PixelBox* = object
    ## Whole pixels of a picture. `right` and `bottom` are the first ones left out.
    left*, top*, right*, bottom*: int

  Coverage* = object
    ## Work space for the items of one picture. Uses about eight bytes for every
    ## pixel of the largest item's or clip's visible box.
    toPixels: Matrix
    turned*: bool ## Whether the transform puts the page's rectangles at an angle.
    pixels*: PixelBox ## The whole picture.
    page: Spot ## Where the transform puts the page's origin.
    # The rest describes the item's own frame of whole pixels inside the picture.
    frame: PixelBox ## Its place in the picture.
    origin: Spot ## `page` as seen from the frame.
    right, bottom: int64 ## The far corner, as seen from the frame.
    sided: bool ## Whether the item is also cut to `sides`.
    sides: array[4, HalfPlane]
    cornered: bool ## Whether `corners` can be worked with.
    corners: array[2, array[2, Vec]] ## Where side 0 or 1 meets side 2 or 3.
    cells: seq[int64]
      ## The change of coverage from the pixel to the left, in 1/Whole. Rows of
      ## `stride`. All zero between items.
    marks: seq[uint64] ## One bit for each group of cells changed. Rows of `markStride`.
    stride, markStride: int
    first, last: int ## The rows with changed cells.
    steps*: int ## Rows, pixels and groups visited since the start, to bound the work.
    looks*: int
      ## Points worked out on curves and stretches of curves looked at since the start.

  Corner = object # A vertex of a contour.
    p: Vec
    near: bool ## Whether a Spot can hold it.
    at: Spot ## Rounded, when it is near.

  Lie = enum # Where a stretch of a curve lies, as the item's frame sees it.
    lAcross ## It can cross the frame.
    lUnseen
      ## Above, below or right of the frame, where a boundary adds nothing, or beyond a
      ## corner of a clip at an angle, where all of it becomes one vertex.
    lLeft ## Left of the frame, where boundaries add what one from end to end adds.

  Window = object # The item's frame, as the vertices of a path see it.
    place: Vec ## Added to every vertex.
    low, high: Vec ## The corners of the frame.

const Far = float64(1'i64 shl 33)
  ## Pixels from the page's origin that a Spot can hold. A boundary is then no longer
  ## than 2^50 units, and a point worked out on it never rounds to beyond its ends.

const
  Few = 16 ## A stretch of so few steps is laid without a look at where it lies.
  BatchSize = 32 ## Vertices held before laying the edges of lines and short curves.
  Slack = 1.0
    ## Pixels by which a stretch has to clear a side of the frame, for the rounding of
    ## its points. `SlackShare` of the largest coordinate comes on top.
  SlackShare = 1e-12
  Huge = 1e99 ## Past this `distant` moves a point, and a stretch is laid whole.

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
    turned: not ((m[1] == 0 and m[2] == 0) or (m[0] == 0 and m[3] == 0)),
    pixels: PixelBox(right: width, bottom: height),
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

func depth(p: Vec, side: HalfPlane): float64 {.inline.} =
  # How far inside a side of the clip a point lies, in pixels.
  p.dot(side.normal) - side.least

func onto(c: Coverage, p: Vec, side: int, depth: float64): Vec {.noinline.} =
  # A point `depth` outside a side of the clip, moved straight onto that side. One that
  # then lies outside a later side as well goes to the corner of the two, which is on
  # its way there: all that lies beyond a corner so becomes one vertex, to the last
  # bit, and the boundaries between such vertices add nothing, however many they are.
  result = p - c.sides[side].normal * depth
  if side < 2 and c.cornered:
    for later in 2 .. 3:
      if result.depth(c.sides[later]) < 0:
        return c.corners[side][later - 2]

proc cut(c: var Coverage, a, b: Vec, side: int) =
  # Move what lies outside one side of a clip onto that side. The winding of the
  # points inside stays as it was, and that of the points outside is zero.
  if side == c.sides.len:
    c.line(a.held(Far).spot(c.origin), b.held(Far).spot(c.origin))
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

func oneBand(lo, hi: float64): bool {.inline.} =
  # Whether no boundary between two values in lo .. hi passes a side of the square a
  # Spot can hold. `distant` works out where one does, which is only roughly right.
  hi < -Far or lo >= Far or (lo >= -Far and hi < Far)

func clearOf(around: Curve, side: HalfPlane, slack: float64): int =
  # 1 where all the points lie inside a side of the clip by `slack`, -1 where all of
  # them lie outside it by as much, else 0.
  var inside, outside = true
  for p in around:
    inside = inside and p.depth(side) >= slack
    outside = outside and p.depth(side) < -slack
  int(inside) - int(outside)

func lie(c: Coverage, w: Window, q: Curve): Lie =
  # Where the steps of a curve lie once they are laid. They stay within its control
  # points, to `slack`, and whatever `edge` does to all of them alike it does to
  # `around`, which so goes on holding them. Where it could treat two of them
  # differently, the stretch counts as one across the frame, and is halved or walked.
  # Byte for byte: `line` drops a boundary whose ends both lie above, below or right of
  # the frame, and one left of the frame adds its height to the first column of each of
  # its rows, where the heights of a chain of boundaries sum to that of one from end to
  # end.
  result = lAcross
  var
    around: Curve
    lo, hi: Vec # The box of `around`, grown by `slack`.
    slack = 0.0
    sound = true # False for NaN too.

  template measure() =
    lo = around[0]
    hi = lo
    for p in around:
      sound = sound and abs(p.x) <= Huge and abs(p.y) <= Huge
      lo = Vec(x: min(lo.x, p.x), y: min(lo.y, p.y))
      hi = Vec(x: max(hi.x, p.x), y: max(hi.y, p.y))
    slack = max(slack, Slack + SlackShare * max(max(-lo.x, hi.x), max(-lo.y, hi.y)))
    lo = lo - Vec(x: slack, y: slack)
    hi = hi + Vec(x: slack, y: slack)

  for i, control in q:
    around[i] = control + w.place
  measure()
  if sound and not (lo.isNear and hi.isNear):
    # `distant` holds each vertex to the square a Spot can hold, which keeps it in
    # the box held likewise, unless a step passes a side of the square: there it adds
    # a vertex, placed only roughly.
    sound = oneBand(lo.x, hi.x) and oneBand(lo.y, hi.y)
    lo = lo.held(Far)
    hi = hi.held(Far)
    around = [lo, Vec(x: hi.x, y: lo.y), hi, Vec(x: lo.x, y: hi.y)]
  if c.sided:
    # `cut` moves what lies outside a side of the clip onto it, side after side.
    for i, side in c.sides:
      let clear = around.clearOf(side, slack)
      sound = sound and clear != 0
      if clear < 0:
        for p in around.mitems:
          p = p - side.normal * p.depth(side)
        measure()
        if i < 2 and c.cornered:
          for later in 2 .. 3:
            let beyond = around.clearOf(c.sides[later], slack)
            if sound and beyond < 0:
              return lUnseen # `onto` makes one vertex of them all.
            sound = sound and beyond > 0
  if sound:
    # `line` holds what it is given to the square, wherever the frame lies.
    lo = lo.held(Far)
    hi = hi.held(Far)
    if hi.y <= w.low.y or lo.y >= w.high.y or lo.x >= w.high.x:
      result = lUnseen
    elif hi.x <= w.low.x:
      result = lLeft

proc stretch(c: var Coverage, w: Window, q: Curve, steps, i0, i1: int) =
  # Lay the steps after `i0` up to `i1` of a curve. A stretch that cannot cross the
  # frame costs one look, whatever its steps. Each stretch works out its own first
  # corner again: handing a corner on would keep the corners of `fill` in memory.
  template corner(i: int): Corner =
    c.corner(q.point(i, steps) + w.place)

  inc c.looks
  if i1 - i0 <= Few:
    c.looks += i1 - i0
    var at = corner(i0)
    for i in i0 + 1 .. i1:
      let next = corner(i)
      c.join(at, next)
      at = next
  else:
    case c.lie(w, q.part(i0.float64 / steps.float64, i1.float64 / steps.float64))
    of lUnseen:
      discard
    of lLeft:
      c.join(corner(i0), corner(i1))
    of lAcross:
      let middle = (i0 + i1) div 2
      c.stretch(w, q, steps, i0, middle)
      c.stretch(w, q, steps, middle, i1)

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

  for verb in verbs:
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
  close()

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
  ## coordinates that stands at an angle in the picture.
  c.begin(area)
  c.sided = true
  c.sides = c.toPixels.clipSides(clip)
  c.cornered = true
  for i in 0 .. 1:
    for k in 0 .. 1:
      let corner = meeting(c.sides[i], c.sides[2 + k])
      c.corners[i][k] = corner
      c.cornered = c.cornered and abs(corner.x) <= Huge and abs(corner.y) <= Huge

proc everywhere*(c: var Coverage) =
  ## Add a square around all that can be drawn, for a clip at an angle to cut.
  # Its place depends on the page alone, so that tiles agree.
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
    mask: openArray[byte] = [],
    area = PixelBox(),
) =
  ## Composite the area inside the item's boundaries onto the premultiplied pixels of
  ## the whole picture, and forget the boundaries. `alpha` must not be NaN.
  ## The coverage of each pixel is multiplied by its byte in `mask`, unless that is empty.
  ## It has one for every pixel of `area`, in which the item has to lie.
  let
    picture = c.pixels
    width = c.frame.width
    ink = initInk(rgb, alpha)
    maskWidth = if mask.len > 0: width else: 0
  doAssert rgba.len == 4 * picture.width * picture.height
  doAssert mask.len == 0 or
    (mask.len == area.width * area.height and c.frame.intersection(area) == c.frame)
  # The changed rows belong to the frame, and the frame to the picture.
  for row in c.first .. c.last:
    let
      y = c.frame.top + row
      at = 4 * (y * picture.width + c.frame.left)
      maskAt = (y - area.top) * area.width + c.frame.left - area.left
    c.steps +=
      paintRow(
        c.cellsOf(row),
        c.marksOf(row),
        rgba.toOpenArray(at, at + 4 * width - 1),
        mask.toOpenArray(maskAt, maskAt + maskWidth - 1),
        evenOdd,
        ink,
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
