## Construct a stroke as one nonzero-winding fill. Distances and angles
## belong to the pen's coordinate system, while centre lines are in pixels.
import std/[math, options]
import ../geometry, ../draw/list
import ./coverage

type
  Pen = object
    shape, metric, inverseShape: Matrix
    radius, reach: float64
    style: StrokeStyle
    origin, extent: Vec
    directional: bool

  Section = object
    plus, minus: Vec

  Segment = object
    dir, normal: Vec
    length: float64

  Pattern = object
    period, phase: float64
    index: int
    left: float64

  Stroker* = object
    ## Reusable buffers for the current dash and the dash crossing a closed seam.
    run, first: seq[Vec]

func linear(m: Matrix, v: Vec): Vec {.inline.} =
  Vec(x: m[0] * v.x + m[2] * v.y, y: m[1] * v.x + m[3] * v.y)

func dot(a, b: Vec): float64 {.inline.} =
  a.x * b.x + a.y * b.y

func length(a: Vec): float64 {.inline.} =
  sqrt(a.dot(a))

func normal(a: Vec): Vec {.inline.} =
  Vec(x: -a.y, y: a.x)

func offset(p: Pen, v: Vec): Vec {.inline.} =
  p.shape.linear(v * p.radius)

func segment(p: Pen, delta: Vec): Segment =
  let local = p.inverseShape.linear(delta)
  result.length = local.length
  result.dir = local * (1 / result.length)
  result.normal = p.offset(result.dir.normal)

func section(at, n: Vec): Section {.inline.} =
  Section(plus: at + n, minus: at - n)

proc connect(c: var Coverage, a, b: Section) {.inline.} =
  c.edge(a.plus, b.plus)
  c.edge(b.minus, a.minus)

proc arc(c: var Coverage, p: Pen, centre, a, b: Vec, angle: float64) =
  # Clockwise in the pen's frame. Limit sagitta in device pixels.
  let
    steps = max(1, min(2048.0, ceil(angle * sqrt(p.reach * 32))).int)
    step = angle / steps.float64
    cs = cos(step)
    sn = sin(step)
  var
    dir = a
    prev = centre + p.offset(a)
  for i in 1 ..< steps:
    dir = Vec(x: dir.x * cs + dir.y * sn, y: dir.y * cs - dir.x * sn)
    let next = centre + p.offset(dir)
    c.edge(prev, next)
    prev = next
  c.edge(prev, centre + p.offset(b))

proc cap(c: var Coverage, p: Pen, centre, dir: Vec): Section =
  let n = p.offset(dir.normal)
  case p.style.cap
  of 1:
    c.arc(p, centre, dir.normal, dir.normal * -1, PI)
    result = section(centre, n)
  of 2:
    result = section(centre + p.offset(dir), n)
    c.edge(result.plus, result.minus)
  else:
    result = section(centre, n)
    c.edge(result.plus, result.minus)

func useMitre(p: Pen, denom: float64): bool {.inline.} =
  p.style.join == 0 and denom * p.style.miterLimit * p.style.miterLimit >= 2

proc corner(
    c: var Coverage, p: Pen, at: Vec, a, b: Segment
): tuple[finish, start: Section] =
  let
    cosTurn = clamp(a.dir.dot(b.dir), -1.0, 1.0)
    denom = 1 + cosTurn
    turn = a.dir.normal.dot(b.dir)
    mitre = p.useMitre(denom)
    shortInner = abs(turn) * p.radius * 2 <= denom * min(a.length, b.length)
  # Two adjacent inner trims must fit on their shared segment. Otherwise
  # carry each side to the centre and let winding take their union.
  if denom > 1e-12 and shortInner and mitre:
    let common = section(at, (a.normal + b.normal) * (1 / denom))
    result = (common, common)
  else:
    var
      prev = section(at, a.normal)
      next = section(at, b.normal)
    let
      sign = if turn < 0: 1.0 else: -1.0
      u =
        if turn < 0:
          a.dir.normal
        else:
          b.dir.normal * -1
      v =
        if turn < 0:
          b.dir.normal
        else:
          a.dir.normal * -1
    if denom > 1e-12 and mitre:
      let tip = at + (a.normal + b.normal) * (sign / denom)
      if turn < 0:
        prev.plus = tip
        next.plus = tip
      else:
        prev.minus = tip
        next.minus = tip
    elif p.style.join == 1:
      c.arc(p, at, u, v, arccos(cosTurn))
    else:
      c.edge(at + p.offset(u), at + p.offset(v))
    if turn < 0:
      c.edge(next.minus, at)
      c.edge(at, prev.minus)
    else:
      c.edge(prev.plus, at)
      c.edge(at, next.plus)
    result = (prev, next)

proc uniform(c: var Coverage, p: Pen, pts: openArray[Vec], closed: bool) =
  # Preserve a closed seam even if the last point repeats the first.
  var last = pts.high
  while last > 0 and closed and pts[last] == pts[0]:
    dec last
  var i = 1
  while i <= last and pts[i] == pts[0]:
    inc i
  if i > last:
    if p.style.cap == 1 or (closed and p.style.join == 1):
      c.arc(p, pts[0], Vec(x: 1), Vec(x: 1), TAU)
  else:
    var
      seg = p.segment(pts[i] - pts[0])
      start, finish: Section
    if closed:
      let closing = p.segment(pts[0] - pts[last])
      (finish, start) = c.corner(p, pts[0], closing, seg)
    else:
      let cap = c.cap(p, pts[0], seg.dir * -1)
      start = Section(plus: cap.minus, minus: cap.plus)
    var prev = pts[i]
    for j in i + 1 .. last:
      if pts[j] != prev:
        let
          next = p.segment(pts[j] - prev)
          join = c.corner(p, prev, seg, next)
        c.connect(start, join.finish)
        start = join.start
        seg = next
        prev = pts[j]
    if closed:
      let join = c.corner(p, prev, seg, p.segment(pts[0] - prev))
      c.connect(start, join.finish)
      c.connect(join.start, finish)
    else:
      let endCap = c.cap(p, prev, seg.dir)
      c.connect(start, endCap)

func initPen(style: StrokeStyle, m: Matrix, width, height: int): Pen =
  let
    a = style.pen
    pen: Matrix = [a[0].float64, a[1], a[2], a[3], 0, 0]
    shape = m * pen
    inv = shape.inverse()
    scale = max(abs(shape[0]) + abs(shape[2]), abs(shape[1]) + abs(shape[3]))
  if inv.isNone or not (style.width >= 0 and style.width < Inf):
    raise newException(ValueError, "stroke needs a finite width and invertible pen")
  let
    x = Vec(x: shape[0], y: shape[1])
    y = Vec(x: shape[2], y: shape[3])
    # The smallest singular value bounds all projected widths below.
    minScale =
      0.5 *
      abs(
        Vec(x: x.x + y.y, y: x.y - y.x).length - Vec(x: x.x - y.y, y: x.y + y.x).length
      )
    directional =
      style.width > 0 and minScale * style.width < 1 and
      (x.dot(y) != 0 or x.dot(x) != y.dot(y))
  result = Pen(
    directional: directional,
    shape: shape,
    metric: inv.get,
    inverseShape: inv.get,
    radius: style.width * 0.5,
    reach: scale * style.width * 0.5,
    style: style,
    origin: Vec(x: -m[4], y: -m[5]),
    extent: Vec(x: width.float64, y: height.float64),
  )

func adjust(p: var Pen, points: openArray[Vec]): float64 =
  # Project the pen onto the normal of the centre line. A hairline always
  # has a circular device pen, but its dashes still use the original metric.
  var tangent = Vec(x: 1)
  for i in 1 ..< points.len:
    if points[i] != points[0]:
      let d = points[i] - points[0]
      tangent = d * (1 / d.length)
      break
  let
    n = tangent.normal
    a = p.shape
    width =
      p.style.width * Vec(x: n.x * a[0] + n.y * a[1], y: n.x * a[2] + n.y * a[3]).length
  result = 1
  if width < 1:
    if width > 0:
      result = width
    p.shape = IdentityMatrix
    p.inverseShape = IdentityMatrix
    p.radius = 0.5
    p.reach = 0.5

type Arm = object
  pen: Pen
  seg: Segment
  ink: float64
  tangent, side: Vec

func arm(p: Pen, a, b: Vec): Arm =
  result.pen = p
  result.ink = result.pen.adjust([a, b])
  result.seg = result.pen.segment(b - a)
  result.tangent = (b - a) * (1 / (b - a).length)
  result.side = result.seg.normal
  if result.tangent.normal.dot(result.side) < 0:
    result.side = result.side * -1

proc joint(c: var Coverage, p: Pen, at: Vec, a, b: Arm) =
  # When a turn changes the minimum-width correction, the two arms have
  # different pens. Connect their exposed sides in device space.
  c.density(max(a.ink, b.ink))
  let
    turn = a.tangent.normal.dot(b.tangent)
    u =
      if turn < 0:
        a.side
      else:
        b.side * -1
    v =
      if turn < 0:
        b.side
      else:
        a.side * -1
    cosine = clamp(a.tangent.dot(b.tangent), -1.0, 1.0)
  c.edge(at, at + u)
  if p.useMitre(1 + cosine) and abs(turn) > 1e-12:
    let
      t = if turn < 0: a.tangent else: b.tangent
      s = if turn < 0: b.tangent else: a.tangent
      tip = at + u + t * ((v - u).dot(s.normal) / t.dot(s.normal))
    c.edge(at + u, tip)
    c.edge(tip, at + v)
  elif p.style.join == 1:
    let
      angle = arccos(cosine)
      count = max(1, min(2048.0, ceil(angle * sqrt(32 * max(u.length, v.length)))).int)
      sweep = arctan2(u.normal.dot(v), u.dot(v))
    var prev = at + u
    for i in 1 ..< count:
      let
        t = i.float64 / count.float64
        theta = (if cosine == -1: -PI else: sweep) * t
        radius = (1 - t) + t * v.length / u.length
        next = at + (u * cos(theta) + u.normal * sin(theta)) * radius
      c.edge(prev, next)
      prev = next
    c.edge(prev, at + v)
  else:
    c.edge(at + u, at + v)
  c.edge(at + v, at)

proc varying(c: var Coverage, p: Pen, points: openArray[Vec], closed: bool) =
  var
    a = points[0]
    first, prev: Arm
    started = false
    endIndex = points.high
  while endIndex > 0 and points[endIndex] == points[endIndex - 1]:
    dec endIndex
  for i in 1 .. endIndex + ord(closed):
    let b =
      if i > endIndex:
        points[0]
      else:
        points[i]
    if a != b:
      let current = p.arm(a, b)
      if started:
        c.joint(p, a, prev, current)
      else:
        first = current
      c.density(current.ink)
      var pen = current.pen
      if started or closed:
        pen.style.cap = 0
      let start = c.cap(pen, a, current.seg.dir * -1)
      pen.style.cap = if not closed and i == endIndex: p.style.cap else: 0
      let finish = c.cap(pen, b, current.seg.dir)
      c.connect(Section(plus: start.minus, minus: start.plus), finish)
      prev = current
      started = true
      a = b
  if started and closed:
    c.joint(p, a, prev, first)

proc outline(c: var Coverage, base: Pen, pts: openArray[Vec], closed: bool) =
  var p = base
  let ink = p.adjust(pts)
  if base.directional and pts.len > 2:
    c.varying(base, pts, closed)
  else:
    c.density(ink)
    c.uniform(p, pts, closed)

func initPattern(dashes: openArray[float32], phase: float64): Pattern =
  var valid = abs(phase) < Inf
  for d in dashes:
    valid = valid and d >= 0 and d < Inf
    result.period += d
  if dashes.len mod 2 == 1:
    result.period *= 2
  if not valid or result.period <= 0:
    raise newException(
      ValueError,
      "dash pattern needs nonnegative lengths, a positive period and finite phase",
    )
  result.phase = floorMod(phase, result.period)

proc advance(pattern: var Pattern, dashes: openArray[float32]) {.inline.} =
  inc pattern.index
  pattern.left = dashes[pattern.index mod dashes.len]

proc seek(pattern: var Pattern, dashes: openArray[float32], distance: float64) =
  var offset = floorMod(distance, pattern.period)
  pattern.index = 0
  pattern.left = dashes[0]
  while offset > 0 and offset >= pattern.left:
    offset -= pattern.left
    pattern.advance(dashes)
  pattern.left -= offset

proc finishRun(s: var Stroker, c: var Coverage, p: Pen, seam: bool) =
  if s.run.len > 0:
    if seam:
      swap(s.first, s.run)
    else:
      c.outline(p, s.run, false)
    s.run.setLen(0)

proc dashLine(
    s: var Stroker,
    c: var Coverage,
    p: Pen,
    a, b: Vec,
    dashes: openArray[float32],
    pattern: var Pattern,
    seam: var bool,
    budget: var int,
) =
  let
    delta = b - a
    total = p.metric.linear(delta).length
  var distance = 0.0
  var prev = a
  while distance < total:
    dec budget
    if budget < 0:
      raise newException(ValueError, "too many dash segments in a stroke")
    let
      take = min(total - distance, pattern.left)
      endAt = distance + take
      next =
        if endAt >= total:
          b
        else:
          a + delta * (endAt / total)
    if pattern.index mod 2 == 0:
      if s.run.len == 0:
        s.run.add(prev)
      s.run.add(next)
    else:
      s.finishRun(c, p, seam)
      seam = false
    distance = endAt
    prev = next
    pattern.left -= take
    if pattern.left == 0:
      pattern.advance(dashes)

func trimmed(p: Pen, a, b: Vec): tuple[start, finish: Vec] =
  # Work on the dominant axis so a line spanning 1e30 pixels retains
  # both its slope and its pen width near the tile.
  let
    margin = 4 + max(0.5, p.reach) * max(2.0, p.style.miterLimit.float64)
    d = b - a
  result = (a, b)
  if abs(d.x) >= abs(d.y) and d.x != 0:
    let
      lo = p.origin.x - margin
      hi = p.origin.x + p.extent.x + margin
      slope = d.y / d.x
      near = if abs(a.x) <= abs(b.x): a else: b
      y = near.y - slope * near.x
    for pt in [a, b]:
      let x = clamp(pt.x, lo, hi)
      if x != pt.x:
        let cut = Vec(x: x, y: y + x * slope)
        if pt == a:
          result.start = cut
        else:
          result.finish = cut
  elif d.y != 0:
    let
      lo = p.origin.y - margin
      hi = p.origin.y + p.extent.y + margin
      slope = d.x / d.y
      near = if abs(a.y) <= abs(b.y): a else: b
      x = near.x - slope * near.y
    for pt in [a, b]:
      let y = clamp(pt.y, lo, hi)
      if y != pt.y:
        let cut = Vec(x: x + y * slope, y: y)
        if pt == a:
          result.start = cut
        else:
          result.finish = cut

proc pieces(
    s: var Stroker,
    c: var Coverage,
    p: Pen,
    pts: openArray[Vec],
    closed: bool,
    dashes: openArray[float32],
    budget: var int,
) =
  var
    pattern: Pattern
    seam = closed
    a = pts[0]
  if dashes.len > 0:
    pattern = initPattern(dashes, p.style.dashPhase)
    pattern.seek(dashes, pattern.phase)
  s.first.setLen(0)
  s.run.setLen(0)
  for i in 1 .. pts.high + ord(closed):
    let b =
      if i == pts.len:
        pts[0]
      else:
        pts[i]
    let (start, finish) = p.trimmed(a, b)
    if start != a:
      s.finishRun(c, p, seam)
      seam = false
      if dashes.len > 0:
        pattern.seek(
          dashes, pattern.phase + p.metric.linear(start - a).length mod pattern.period
        )
    if dashes.len == 0:
      if s.run.len == 0:
        s.run.add(start)
      s.run.add(finish)
    else:
      s.dashLine(c, p, start, finish, dashes, pattern, seam, budget)
      pattern.phase =
        (pattern.phase + p.metric.linear(b - a).length mod pattern.period) mod
        pattern.period
      if finish != b:
        pattern.seek(dashes, pattern.phase)
    if finish != b:
      s.finishRun(c, p, seam)
      seam = false
    a = b
  if s.first.len > 0:
    s.run.add(s.first)
  if s.run.len > 0:
    c.outline(p, s.run, seam)

proc stroke*(
    s: var Stroker,
    c: var Coverage,
    list: DrawList,
    item: DrawItem,
    m: Matrix,
    width, height: int,
    points: var seq[Vec],
) =
  ## Append the stroke's outlines with their device coverage. Invalid
  ## pens and patterns or more than a million dash steps raise ValueError.
  let
    style = list.styles[item.style]
    p = initPen(style, m, width, height)
    first = style.dashFirst.int
  var budget = 1_000_000
  for closed in contours(list, PathId(item.data), m, points):
    var distant = false
    for pt in points:
      if max(abs(pt.x), abs(pt.y)) > 1e10:
        distant = true
        break
    if style.dashCount == 0 and not distant:
      c.outline(p, points, closed)
    else:
      s.pieces(
        c,
        p,
        points,
        closed,
        list.dashes.toOpenArray(first, first + style.dashCount.int - 1),
        budget,
      )
