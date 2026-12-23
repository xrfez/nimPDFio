## Scan conversion for flattened paths. Between consecutive vertices and edge
## crossings the filled intervals are trapezoids, even for self-intersections.
import std/[algorithm, math]
import ../geometry, ../draw/list

type
  Vec* = object ## A position or offset in device pixels.
    x*, y*: float64

  Edge = object
    top, bottom, x, slope: float64
    winding: int16
    clip: bool
    ink: float32

  Crossing = object
    index: int
    x, slope: float64

  Coverage* = object ## Work space shared by successive items in one picture.
    width, height: int
    offset: Vec
    edges: seq[Edge]
    active: seq[Crossing]
    area: seq[float64]
    first, last: int
    clipped, mixed: bool
    ink: float32

func `+`*(a, b: Vec): Vec {.inline.} =
  ## Translate a point by an offset.
  Vec(x: a.x + b.x, y: a.y + b.y)

func `-`*(a, b: Vec): Vec {.inline.} =
  ## Subtract two device coordinates.
  Vec(x: a.x - b.x, y: a.y - b.y)

func `*`*(a: Vec, k: float64): Vec {.inline.} =
  ## Scale a vector.
  Vec(x: a.x * k, y: a.y * k)

func pixel(m: Matrix, p: Point): Vec {.inline.} =
  Vec(x: m[0] * p.x + m[2] * p.y, y: m[1] * p.x + m[3] * p.y)

proc cubic(points: var seq[Vec], a, b, c, d: Vec) =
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

iterator contours*(list: DrawList, id: PathId, m: Matrix, points: var seq[Vec]): bool =
  ## Yield each subpath's closed flag with its device coordinates in `points`.
  ## Reuse the buffer and keep the endpoint even on a very short segment.
  var k = 0
  points.setLen(0)
  template at(i: int): Vec =
    m.pixel(list.points(id)[i])

  for i, verb in list.verbs(id):
    case verb
    of pvMove:
      if points.len > 1:
        yield false
      points.setLen(0)
      points.add(at(k))
      inc k
    of pvLine:
      let p = at(k)
      inc k
      # Leave small polygons intact. In long runs keep at most half a
      # pixel of pending movement, and keep the last point before a turn.
      let nextLine = i < list.verbs(id).high and list.verbs(id)[i + 1] == pvLine
      if points.len == 0 or list.points(id).len <= 8 or not nextLine or
          abs(p.x - points[^1].x) >= 0.5 or abs(p.y - points[^1].y) >= 0.5:
        points.add(p)
    of pvCubic:
      let start =
        if points.len == 0:
          Vec()
        else:
          points[^1]
      points.cubic(start, at(k), at(k + 1), at(k + 2))
      k += 3
    of pvClose:
      if points.len > 1:
        yield true
        points.setLen(1)
  if points.len > 1:
    yield false

proc initCoverage*(width, height: int, m: Matrix): Coverage =
  ## Allocate one row of pixel areas.
  Coverage(
    width: width,
    height: height,
    offset: Vec(x: m[4], y: m[5]),
    ink: 1,
    area: newSeq[float64](width),
    first: width,
    last: -1,
  )

proc density*(c: var Coverage, ink: float64) =
  ## Set the coverage multiplier for subsequent contours of a thin stroke.
  if c.edges.len > 0 and c.ink != ink.float32:
    c.mixed = true
  c.ink = ink.float32

proc edge*(c: var Coverage, a, b: Vec, clip = false) {.inline.} =
  ## Add a directed boundary. Restrict its vertical range before indexing rows.
  let
    down = a.y < b.y
    p = if down: a else: b
    q = if down: b else: a
    top = max(0.0, p.y + c.offset.y)
    bottom = min(c.height.float64, q.y + c.offset.y)
  if top < bottom:
    let slope = (q.x - p.x) / (q.y - p.y)
    # Anchor near the viewport. For a distant edge straddling it, take
    # the intercept first so adding one row still moves the intersection.
    var x = p.x + c.offset.x
    if p.y + c.offset.y < 0:
      let near = if -(p.y + c.offset.y) < q.y + c.offset.y: p else: q
      x = (near.x - near.y * slope) + (c.offset.x - c.offset.y * slope)
    c.edges.add Edge(
      top: top,
      bottom: bottom,
      x: x,
      slope: slope,
      winding: (if down: 1 else: -1),
      clip: clip,
      ink: c.ink,
    )

proc polygon*(c: var Coverage, points: openArray[Vec], clip = false) =
  ## Close a contour, including the implicit closing edge of an open fill.
  var prev = points[^1]
  for p in points:
    c.edge(prev, p, clip)
    prev = p

proc clipTo*(c: var Coverage, m: Matrix, b: Box) =
  ## Intersect the winding spans with the transformed rectangle itself.
  c.clipped = true
  # A page-sized clip need only participate in rows the item reaches.
  let first = c.edges.len
  var top = c.height.float64
  var bottom = 0.0
  for e in c.edges:
    top = min(top, e.top)
    bottom = max(bottom, e.bottom)
  c.polygon(
    [
      m.pixel(Point(x: b.x0, y: b.y0)),
      m.pixel(Point(x: b.x1, y: b.y0)),
      m.pixel(Point(x: b.x1, y: b.y1)),
      m.pixel(Point(x: b.x0, y: b.y1)),
    ],
    true,
  )

  for i in first ..< c.edges.len:
    let y = max(c.edges[i].top, top)
    c.edges[i].x += (y - c.edges[i].top) * c.edges[i].slope
    c.edges[i].top = y
    c.edges[i].bottom = min(bottom, c.edges[i].bottom)

func compareTop(a, b: Edge): int =
  cmp(a.top, b.top)

proc order(edges: var seq[Edge]) =
  # Avoid allocating merge space for the many short paths on a page.
  if edges.len > 48:
    edges.sort(compareTop)
  else:
    for i in 1 ..< edges.len:
      let e = edges[i]
      var j = i
      while j > 0 and edges[j - 1].top > e.top:
        edges[j] = edges[j - 1]
        dec j
      edges[j] = e

func before(a, b: Crossing): bool {.inline.} =
  # At a crossing, the slopes give the order immediately below it.
  if abs(a.x - b.x) < 1e-11:
    a.slope < b.slope
  else:
    a.x < b.x

proc intersections(c: var Coverage, cursor: var int, y, limit: float64): float64 =
  # Insertion order is nearly sorted from the preceding band.
  while cursor < c.edges.len and c.edges[cursor].top <= y:
    c.active.add Crossing(index: cursor)
    inc cursor
  result = limit
  if cursor < c.edges.len:
    result = min(result, c.edges[cursor].top)
  var n = 0
  for i in 0 ..< c.active.len:
    let
      index = c.active[i].index
      e = c.edges[index]
    if y < e.bottom:
      result = min(result, e.bottom)
      let p = Crossing(index: index, x: e.x + (y - e.top) * e.slope, slope: e.slope)
      var j = n
      while j > 0 and p.before(c.active[j - 1]):
        c.active[j] = c.active[j - 1]
        dec j
      c.active[j] = p
      inc n
  c.active.setLen(n)
  # The first pair to exchange places must be neighbours.
  for i in 1 ..< n:
    let
      a = c.active[i - 1]
      b = c.active[i]
      dx = b.x - a.x
      ds = a.slope - b.slope
    if dx > 0 and ds > 0 and dx < (result - y) * ds:
      let cross = y + dx / ds
      if cross > y:
        result = cross

func fraction(lo, hi, col: float64): float64 {.inline.} =
  # Integrate clamp(x-col,0,1) along a slanted side. Only the part
  # crossing the column needs a quadratic term.
  if lo >= col + 1:
    result = 1
  elif hi <= col:
    result = 0
  elif lo >= col and hi <= col + 1:
    result = (lo + hi) * 0.5 - col
  else:
    let l = max(0.0, lo - col)
    let h = min(1.0, hi - col)
    result = ((h - l) * (h + l) * 0.5 + max(0.0, hi - col - 1)) / (hi - lo)

proc trapezoid(c: var Coverage, a, b: Crossing, dy: float64, ink = 1.0) {.inline.} =
  let
    x = a.x + a.slope * dy
    z = b.x + b.slope * dy
    left = min(a.x, x)
    right = max(b.x, z)
    lo = clamp(left, 0.0, c.width.float64).int
    hi = ceil(clamp(right, 0.0, c.width.float64)).int
    scale = dy * ink
  c.first = min(c.first, lo)
  c.last = max(c.last, hi - 1)
  if hi == lo + 1 and left >= 0 and right <= c.width.float64:
    c.area[lo] += scale * ((b.x - a.x) + (z - x)) * 0.5
  else:
    let
      leftEnd = max(a.x, x)
      rightStart = min(b.x, z)
    for col in lo ..< hi:
      c.area[col] +=
        scale * (
          fraction(rightStart, right, col.float64) - fraction(
            left, leftEnd, col.float64
          )
        )

proc spans(c: var Coverage, dy: float64, evenOdd: bool) =
  var
    winding, clip: int
    inside = false
    left: Crossing
  for p in c.active:
    let e = c.edges[p.index]
    if e.clip:
      clip += e.winding
    else:
      winding += e.winding
    let fill =
      (not c.clipped or clip != 0) and
      (if evenOdd: (winding and 1) != 0 else: winding != 0)
    if fill != inside:
      if fill:
        left = p
      else:
        c.trapezoid(left, p, dy)
      inside = fill

proc mixedBand(c: var Coverage, dy: float64) =
  # A stretched pen can make contours of different densities. At overlaps
  # keep the densest one, just as overlapping opaque outlines paint once.
  var
    levels: seq[tuple[ink: float32, winding: int]] = @[]
    clip = 0
    left: Crossing
    ink = 0'f32
  for p in c.active:
    if ink > 0 and (not c.clipped or clip != 0):
      c.trapezoid(left, p, dy, ink)
    let e = c.edges[p.index]
    if e.clip:
      clip += e.winding
    else:
      var index = 0
      while index < levels.len and levels[index].ink != e.ink:
        inc index
      if index == levels.len:
        levels.add((e.ink, 0))
      levels[index].winding += e.winding
      ink = 0
      for level in levels:
        if level.winding != 0:
          ink = max(ink, level.ink)
    left = p

proc composite(
    c: var Coverage,
    row: int,
    rgb: array[3, byte],
    alpha: float64,
    rgba: var openArray[byte],
) =
  for col in c.first .. c.last:
    let
      at = (row * c.width + col) * 4
      # Stabilize half-byte ties across integer tile translations.
      a = int(clamp(c.area[col] * alpha, 0.0, 1.0) * 255 + 0.500000001)
      inv = 255 - a
    for k in 0 .. 2:
      rgba[at + k] = byte((rgb[k].int * a + rgba[at + k].int * inv + 127) div 255)
    rgba[at + 3] = byte(a + (rgba[at + 3].int * inv + 127) div 255)
    c.area[col] = 0
  c.first = c.width
  c.last = -1

proc clear*(c: var Coverage) =
  ## Forget pending boundaries, including the clip.
  c.edges.setLen(0)
  c.clipped = false
  c.mixed = false
  c.ink = 1

proc paint*(
    c: var Coverage,
    evenOdd: bool,
    rgb: array[3, byte],
    alpha: float64,
    rgba: var openArray[byte],
) =
  ## Integrate covered areas, composite once per pixel, and forget the path.
  let opacity =
    if c.mixed:
      alpha
    else:
      alpha * c.ink
  c.edges.order()
  var cursor = 0
  var y = 0.0
  while cursor < c.edges.len or c.active.len > 0:
    if c.active.len == 0:
      y = c.edges[cursor].top
    let row = y.int
    let limit = float64(row + 1)
    let bottom = c.intersections(cursor, y, limit)
    if c.mixed:
      c.mixedBand(bottom - y)
    elif c.active.len == 2 and not c.clipped:
      c.trapezoid(c.active[0], c.active[1], bottom - y)
    else:
      c.spans(bottom - y, evenOdd)
    if bottom == limit:
      c.composite(row, rgb, opacity, rgba)
    y = bottom
  c.clear()
