import std/[algorithm, math, options]
import ../geometry, ../draw/list
import ./coverage

type
  Pen = object
    shape, metric, inverseShape: Matrix
    radius, reach: float64
    widest, narrowest: float64 ## The most and the least it stretches a length.
    xReach, yReach: float64 ## How far its ink can reach on each device axis.
    style: StrokeStyle
    origin, extent: Vec
    thin: bool ## Under a pixel wide in every direction.
    gentle: float64 ## One plus the cosine of the widest mitre-like join.

  Section = object
    plus, minus: Vec

  Segment = object
    dir, normal: Vec
    length: float64

  Stroker* = object ## Buffers reused across the strokes of one picture.
    points, seam: seq[Vec]
    ends: seq[float64] ## Where each dash and gap of the pattern ends.
    along: Vec ## Direction of a dash without length, in the pen's frame.
    phase, travelled, left: float64
    index: int
    steps*: int ## Pattern elements walked by the last stroke, skips excluded.

const
  Edge = float64(1 shl 30)
    ## Cut longer lines here, before rounding swallows the pen's width.
  DashStepLimit = 8_000 ## Past this many dashes the stroke is drawn solid.

func length(a: Vec): float64 {.inline.} =
  sqrt(a.dot(a))

func normal(a: Vec): Vec {.inline.} =
  Vec(x: -a.y, y: a.x)

func offset(p: Pen, v: Vec): Vec {.inline.} =
  p.shape.linear(v * p.radius)

func segment(p: Pen, delta: Vec): Segment {.inline.} =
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
  if p.style.cap == 1 and not p.thin:
    c.arc(p, centre, dir.normal, dir.normal * -1, PI)
    result = section(centre, n)
  else:
    let beyond =
      case p.style.cap
      of 1:
        PI / 4 # As much area as the half disc it stands for.
      of 2:
        1.0
      else:
        0.0
    result = section(centre + p.offset(dir) * beyond, n)
    c.edge(result.plus, result.minus)

proc dot(c: var Coverage, p: Pen, centre, along: Vec) =
  if p.style.cap == 1 and not p.thin:
    c.arc(p, centre, Vec(x: 1), Vec(x: 1), TAU)
  elif p.style.cap != 0:
    let
      dir =
        if p.style.cap == 2:
          along
        else:
          Vec(x: 1)
      start = c.cap(p, centre, dir * -1)
      finish = c.cap(p, centre, dir)
    c.connect(Section(plus: start.minus, minus: start.plus), finish)

proc outside(c: var Coverage, p: Pen, at, u, v: Vec, denom: float64) =
  let
    start = at + p.offset(u)
    finish = at + p.offset(v)
  if p.style.join != 1:
    c.edge(start, finish)
  elif p.thin:
    let
      angle = arccos(denom - 1)
      half = angle * 0.5
      chord = (u + v) * 0.5
      middle =
        if denom > 1e-9:
          chord * (1 / chord.length)
        else:
          u.normal * -1
      height = (angle - sin(angle)) / (2 * sin(half))
      tip = at + p.offset(middle) * (cos(half) + height)
    c.edge(start, tip)
    c.edge(tip, finish)
  else:
    c.arc(p, at, u, v, arccos(denom - 1))

proc corner(
    c: var Coverage, p: Pen, at: Vec, a, b: Segment
): tuple[finish, start: Section] =
  let
    denom = 1 + clamp(a.dir.dot(b.dir), -1.0, 1.0)
    turn = a.dir.normal.dot(b.dir)
    mitre = p.style.join == 0 and denom * p.style.miterLimit * p.style.miterLimit >= 2
    fits = denom > 1e-12 and abs(turn) * p.radius * 2 <= denom * min(a.length, b.length)
  if (denom >= p.gentle and (fits or p.thin)) or (mitre and fits):
    let common = section(at, (a.normal + b.normal) * (1 / denom))
    result = (common, common)
  else:
    var
      prev = section(at, a.normal)
      next = section(at, b.normal)
    let
      left = turn >= 0 # The outer side is then the minus side.
      sign = if left: -1.0 else: 1.0
      tip = at + (a.normal + b.normal) * (sign / denom)
      inner = at - (a.normal + b.normal) * (sign / denom)
    if mitre and denom > 1e-12:
      if left:
        prev.minus = tip
        next.minus = tip
      else:
        prev.plus = tip
        next.plus = tip
    elif left:
      c.outside(p, at, b.dir.normal * -1, a.dir.normal * -1, denom)
    else:
      c.outside(p, at, a.dir.normal, b.dir.normal, denom)
    if fits:
      if left:
        prev.plus = inner
        next.plus = inner
      else:
        prev.minus = inner
        next.minus = inner
    else:
      # Wide sides meet at the centre; winding unions them. A thin line would double-count.
      let (start, finish) =
        if left:
          (prev.plus, next.plus)
        else:
          (next.minus, prev.minus)
      if p.thin:
        c.edge(start, finish)
      else:
        c.edge(start, at)
        c.edge(at, finish)
    result = (prev, next)

proc outline(
    c: var Coverage, p: Pen, pts: openArray[Vec], closed: bool, along = Vec()
) =
  var
    i = 1
    last = pts.high
  while i <= last and p.segment(pts[i] - pts[0]).length == 0:
    inc i
  if i > last:
    c.dot(p, pts[0], along)
  else:
    while closed and p.segment(pts[0] - pts[last]).length == 0:
      dec last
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
      let next = p.segment(pts[j] - prev)
      if next.length > 0:
        let join = c.corner(p, prev, seg, next)
        c.connect(start, join.finish)
        start = join.start
        seg = next
        prev = pts[j]
    if closed:
      let join = c.corner(p, prev, seg, p.segment(pts[0] - prev))
      c.connect(start, join.finish)
      c.connect(join.start, finish)
    else:
      c.connect(start, c.cap(p, prev, seg.dir))

func smallerStretch(shape: Matrix, widest: float64): float64 =
  # |det| / widest, scaled so a huge diagonal does not cancel to zero.
  let scale = max(max(abs(shape[0]), abs(shape[1])), max(abs(shape[2]), abs(shape[3])))
  if widest > 0 and scale > 0:
    let
      a = shape[0] / scale
      b = shape[1] / scale
      c = shape[2] / scale
      d = shape[3] / scale
    result = abs(a * d - b * c) * scale * scale / widest

func initPen(style: StrokeStyle, m: Matrix, width, height: int): Pen =
  let
    a = style.pen
    shape = m * [a[0].float64, a[1], a[2], a[3], 0, 0]
    inv = shape.inverse()
  if inv.isNone:
    raise newException(ValueError, "stroke needs an invertible pen")
  result = Pen(
    shape: shape,
    metric: inv.get,
    inverseShape: inv.get,
    radius: style.width * 0.5,
    style: style,
    origin: Vec(x: -m[4], y: -m[5]),
    extent: Vec(x: width.float64, y: height.float64),
  )
  let
    turning = Vec(x: shape[0] + shape[3], y: shape[1] - shape[2]).length
    mirroring = Vec(x: shape[0] - shape[3], y: shape[1] + shape[2]).length
  result.widest = 0.5 * (turning + mirroring)
  result.narrowest = smallerStretch(shape, result.widest)
  result.thin = result.widest * style.width < 1
  if style.width == 0:
    # A hairline is a device pixel wide, but its dashes still use the page's units.
    result.shape = IdentityMatrix
    result.inverseShape = IdentityMatrix
    result.radius = 0.5
    result.reach = 0.5
    if style.join == 0:
      result.style.join = 2
  else:
    result.reach = result.widest * result.radius
  result.xReach = result.radius * hypot(result.shape[0], result.shape[2])
  result.yReach = result.radius * hypot(result.shape[1], result.shape[3])
  if result.thin:
    result.gentle = 1.5 # Up to 60 degrees a mitre adds under 1/50 pixel of area.
  else:
    let stretch = 1 + 1 / (256 * result.reach)
    result.gentle = 2 / (stretch * stretch)

proc loadPattern(s: var Stroker, dashes: openArray[float32], phase: float64) =
  var
    valid = true
    period = 0.0
  s.ends.setLen(0)
  for repeat in 0 .. dashes.len mod 2:
    for d in dashes:
      valid = valid and d >= 0
      period += d.float64
      s.ends.add(period)
  if not valid or period <= 0:
    raise newException(ValueError, "nonnegative dash lengths and a positive period")
  s.phase = floorMod(phase, period)

template elen(s: Stroker, i: int): float64 =
  s.ends[i] - (if i == 0: 0.0 else: s.ends[i - 1])

proc elementAt(s: Stroker, pos: float64): int =
  var i = s.ends.lowerBound(pos)
  while i < s.ends.len and s.ends[i] == pos and elen(s, i) > 0:
    inc i
  result = if i >= s.ends.len: 0 else: i

proc span(s: Stroker, a, b: float64): int =
  let first = s.elementAt(a)
  if b >= s.ends[^1]:
    result = s.ends.len - first
  else:
    var last = s.elementAt(b)
    if s.ends[last] - elen(s, last) == b and elen(s, last) == 0:
      while last < s.ends.len and elen(s, last) == 0 and last - first <= DashStepLimit:
        inc last
      result = last - first
    else:
      result = last - first + ord(s.ends[last] - elen(s, last) != b)
  result = clamp(result, 0, DashStepLimit + 1)

proc dashSteps(s: Stroker, length: float64): int =
  let n = s.ends.len
  if n == 0 or length <= 0:
    result = 0
  else:
    let period = s.ends[^1]
    if length >= period * (DashStepLimit.float64 / n.float64 + 1):
      result = DashStepLimit + 1
    elif length < period - s.phase:
      result = s.span(s.phase, s.phase + length)
    else:
      let
        after = length - (period - s.phase)
        full = int(after / period)
      result = s.span(s.phase, period) + full * n
      result += s.span(0, after - full.float64 * period)
      result = min(result, DashStepLimit + 1)

func penLength(p: Pen, pts: seq[Vec], closed: bool): float64 =
  if pts.len > 1:
    var a = pts[0]
    for i in 1 .. pts.high + ord(closed):
      let b = pts[i mod pts.len]
      result += p.metric.linear(b - a).length
      a = b

func visible(p: Pen, a, delta: Vec): tuple[first, last: float64] =
  result = (0.0, 1.0)
  for (start, step, origin, extent, reach) in [
    (a.x, delta.x, p.origin.x, p.extent.x, p.xReach),
    (a.y, delta.y, p.origin.y, p.extent.y, p.yReach),
  ]:
    let
      margin = 2 + 1.5 * reach
      lo = origin - margin - start
      hi = origin + extent + margin - start
    if step != 0:
      result.first = max(result.first, min(lo / step, hi / step))
      result.last = min(result.last, max(lo / step, hi / step))
    elif lo > 0 or hi < 0:
      result.last = -1
  if result.first > result.last:
    result = (1.0, 1.0)

proc place(s: var Stroker, travelled: float64) =
  let pos = floorMod(s.phase + travelled, s.ends[^1])
  s.travelled = travelled
  s.index = s.elementAt(pos)
  s.left = s.ends[s.index] - pos

proc advance(s: var Stroker) =
  inc s.steps
  inc s.index
  if s.index == s.ends.len:
    s.index = 0
  s.left = elen(s, s.index)

proc lay(s: var Stroker, at: Vec) =
  if s.points.len == 0 or s.points[^1] != at:
    s.points.add(at)

proc closeDash(s: var Stroker, c: var Coverage, p: Pen) =
  if s.points.len > 0:
    c.outline(p, s.points, false, s.along)
    s.points.setLen(0)

proc dashSegment(s: var Stroker, c: var Coverage, p: Pen, a, b: Vec) =
  let
    delta = b - a
    total = p.metric.linear(delta).length
    shown = p.visible(a, delta)
    base = s.travelled
    vis0 = shown.first * total
    vis1 = shown.last * total
  var here = 0.0
  template at(d: float64): Vec =
    a + delta * (if total <= 0: 0.0 else: clamp(d, 0.0, total) / total)

  if total > 0:
    s.along = p.segment(delta).dir
  while here < total or total == 0 and here == 0 and s.left == 0:
    let
      dash = s.index mod 2 == 0
      skip =
        s.points.len == 0 and total > 0 and
        (here < vis0 or here >= vis1 and not (dash and s.left > total - here))
    if skip and here < total:
      let ending = here >= vis1
      var land = if ending: total else: vis0
      s.place(base + land)
      let full = elen(s, s.index)
      if s.index mod 2 == 0 and s.left > 0 and s.left < full and full - s.left <= land:
        land = land - (full - s.left)
        s.place(base + land)
        s.lay(at(land))
      if ending:
        if s.points.len > 0:
          s.lay(b)
        break
      here = land
    elif s.left == 0:
      if dash and here >= vis0 and here <= vis1:
        c.outline(p, [at(here)], false, s.along)
      s.advance()
      if total == 0 and s.left != 0:
        break
    elif here + s.left <= total:
      if dash and (s.points.len > 0 or (here < vis1 and here + s.left > vis0)):
        s.lay(at(here))
        s.lay(at(here + s.left))
        s.closeDash(c, p)
      here += s.left
      s.travelled = base + here
      s.advance()
    else:
      if dash:
        s.lay(at(here))
        s.lay(b)
      s.left -= total - here
      s.travelled = base + total
      break

func trimmed(a, b: Vec): tuple[start, finish: Vec] =
  let d = b - a
  if abs(d.x) < abs(d.y):
    let cut = trimmed(a.transposed, b.transposed)
    result = (cut.start.transposed, cut.finish.transposed)
  else:
    result = (a, b)
    if d.x != 0:
      let
        slope = d.y / d.x
        near = if abs(a.x) <= abs(b.x): a else: b
        y = near.y - slope * near.x
        first = clamp(a.x, -Edge, Edge)
        last = clamp(b.x, -Edge, Edge)
      if first != a.x:
        result.start = Vec(x: first, y: y + first * slope)
      if last != b.x:
        result.finish = Vec(x: last, y: y + last * slope)

proc finishSolid(s: var Stroker, c: var Coverage, p: Pen, seam: var bool) =
  if s.points.len > 0:
    if seam:
      swap(s.seam, s.points)
    else:
      c.outline(p, s.points, false)
    s.points.setLen(0)
  seam = false

proc solidPieces(s: var Stroker, c: var Coverage, p: Pen, pts: seq[Vec], closed: bool) =
  var
    seam = closed
    a = pts[0]
  s.seam.setLen(0)
  s.points.setLen(0)
  for i in 1 .. pts.high + ord(closed):
    let
      b = pts[i mod pts.len]
      cut = trimmed(a, b)
    if cut.start != a:
      s.finishSolid(c, p, seam)
    if s.points.len == 0:
      s.points.add(cut.start)
    s.points.add(cut.finish)
    if cut.finish != b:
      s.finishSolid(c, p, seam)
    a = b
  if s.points.len == 0:
    swap(s.points, s.seam)
  elif s.seam.len > 0:
    s.points.add(s.seam)
  if s.points.len > 0:
    c.outline(p, s.points, seam)

proc dashContour(s: var Stroker, c: var Coverage, p: Pen, pts: seq[Vec], closed: bool) =
  let
    length = p.penLength(pts, closed)
    index = s.elementAt(s.phase)
  if closed and index mod 2 == 0 and elen(s, index) > 0 and
      s.ends[index] - s.phase >= length:
    s.solidPieces(c, p, pts, closed)
    inc s.steps
  else:
    var a = pts[0]
    s.place(0)
    s.points.setLen(0)
    for i in 1 .. pts.high + ord(closed):
      let
        b = pts[i mod pts.len]
        cut = trimmed(a, b)
      if cut.start != a:
        s.closeDash(c, p)
        s.place(s.travelled + p.metric.linear(cut.start - a).length)
      s.dashSegment(c, p, cut.start, cut.finish)
      if cut.finish != b:
        s.closeDash(c, p)
        s.place(s.travelled + p.metric.linear(b - cut.finish).length)
      a = b
    s.closeDash(c, p)
    while s.left == 0 and s.index mod 2 == 0 and s.steps <= DashStepLimit:
      c.outline(p, [a], false, s.along)
      s.advance()

proc stroke*(
    s: var Stroker,
    c: var Coverage,
    list: DrawList,
    item: DrawItem,
    m: Matrix,
    width, height: int,
    points: var seq[Vec],
) =
  ## Outlines of a stroke. Fine dashes, or a count past the limit, are solid at this scale.
  s.steps = 0
  let
    style = list.styles[item.style]
    p = initPen(style, m, width, height)
    path = PathId(item.data)
  if style.dashCount > 0:
    let first = style.dashFirst.int
    s.loadPattern(
      list.dashes.toOpenArray(first, first + style.dashCount.int - 1), style.dashPhase
    )
    var total = 0
    if p.narrowest * s.ends[^1] / s.ends.len.float64 >= 0.25:
      for closed in contours(list.verbs(path), list.points(path), m, points):
        if total <= DashStepLimit:
          total += s.dashSteps(p.penLength(points, closed))
    if p.narrowest * s.ends[^1] / s.ends.len.float64 < 0.25 or total > DashStepLimit:
      s.ends.setLen(0)
  else:
    s.ends.setLen(0)
  let dashed = s.ends.len > 0
  for closed in contours(list.verbs(path), list.points(path), m, points):
    var distant = false
    for pt in points:
      distant = distant or max(abs(pt.x), abs(pt.y)) > Edge
    if dashed and points.len > 1 and p.penLength(points, closed) > 0:
      s.dashContour(c, p, points, closed)
    elif distant:
      s.solidPieces(c, p, points, closed)
    else:
      c.outline(p, points, closed)
