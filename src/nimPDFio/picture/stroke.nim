## Construct a stroke as one nonzero-winding fill. Distances and angles
## belong to the pen's coordinate system, while centre lines are in pixels.
## A pen keeps its true width, however thin, so its coverage fades below a pixel.
import std/[algorithm, math, options, sequtils]
import ../geometry, ../draw/list
import ./coverage

type
  Pen = object
    shape, metric, inverseShape: Matrix
    radius, reach, widest: float64
    style: StrokeStyle
    origin, extent: Vec
    thin: bool ## Under a pixel wide in every direction.
    gentle: float64
      ## One plus the cosine of the widest turn whose join looks like a mitre.

  Section = object
    plus, minus: Vec

  Segment = object
    dir, normal: Vec
    length: float64

  Pattern = object
    # Dash `index` of repetition `cycle` ends at a distance from the segment's start
    # that does not depend on the dashes stepped through before it.
    period, phase, cycle: float64
    index: int

  Stroker* = object
    ## Reusable buffers for the current dash and the dash crossing a closed seam.
    run, first: seq[Vec]
    ends: seq[float64] ## Where each dash and gap of the pattern ends.

const Edge = float64(1 shl 30)
  ## Longer lines are cut this many pixels from the page's origin, before the width
  ## of the pen would vanish in the rounding of their coordinates.

func length(a: Vec): float64 {.inline.} =
  sqrt(a.dot(a))

func normal(a: Vec): Vec {.inline.} =
  Vec(x: -a.y, y: a.x)

func offset(p: Pen, v: Vec): Vec {.inline.} =
  p.shape.linear(v * p.radius)

func segment(p: Pen, delta: Vec): Segment {.inline.} =
  # The length is zero for a repeated point, and the direction is then unusable.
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

proc dot(c: var Coverage, p: Pen, centre: Vec) =
  # A line without length shows only its round caps.
  if p.style.cap == 1:
    if p.thin:
      let
        start = c.cap(p, centre, Vec(x: -1))
        finish = c.cap(p, centre, Vec(x: 1))
      c.connect(Section(plus: start.minus, minus: start.plus), finish)
    else:
      c.arc(p, centre, Vec(x: 1), Vec(x: 1), TAU)

proc outside(c: var Coverage, p: Pen, at, u, v: Vec, denom: float64) =
  # Join the outer sides of a turn from direction `u` to `v`, seen from the corner.
  let
    start = at + p.offset(u)
    finish = at + p.offset(v)
  if p.style.join != 1:
    c.edge(start, finish)
  elif p.thin:
    # A triangle on the bevel holds the area between the arc and its chord.
    let
      angle = arccos(denom - 1)
      half = angle * 0.5
      chord = (u + v) * 0.5
      # In a full turn back the middle of the arc points along the line.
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
    # Two adjacent inner trims must fit on their shared segment.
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
      # Carry a wide pen's sides to the centre and let the winding take their
      # union. Under a pixel that would count the overlap twice, while a direct
      # line cancels it.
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

proc outline(c: var Coverage, p: Pen, pts: openArray[Vec], closed: bool) =
  # Repeated points have no direction, not even across a closed seam.
  var
    i = 1
    last = pts.high
  while i <= last and p.segment(pts[i] - pts[0]).length == 0:
    inc i
  if i > last:
    c.dot(p, pts[0])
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
  # The largest singular value bounds the pen's width in every direction.
  result.widest =
    0.5 * (
      Vec(x: shape[0] + shape[3], y: shape[1] - shape[2]).length +
      Vec(x: shape[0] - shape[3], y: shape[1] + shape[2]).length
    )
  result.thin = result.widest * style.width < 1
  if style.width == 0:
    # A hairline is a device pixel wide, but its dashes still use the page's units.
    result.shape = IdentityMatrix
    result.inverseShape = IdentityMatrix
    result.radius = 0.5
    result.reach = 0.5
    # The item's box leaves no room for a mitre.
    if style.join == 0:
      result.style.join = 2
  else:
    result.reach = result.widest * result.radius
  if result.thin:
    result.gentle = 1.5 # Up to 60 degrees a mitre adds under 1/50 pixel of area.
  else:
    # The tip of the mitre stays within 1/256 pixel of the arc.
    let stretch = 1 + 1 / (256 * result.reach)
    result.gentle = 2 / (stretch * stretch)

proc dash(s: var Stroker, dashes: openArray[float32], phase: float64): Pattern =
  # Fill in `ends`, twice over for an odd count so that dashes have even indices.
  var valid = true
  s.ends.setLen(0)
  for repeat in 0 .. dashes.len mod 2:
    for d in dashes:
      valid = valid and d >= 0
      result.period += d
      s.ends.add(result.period)
  if not valid or result.period <= 0:
    raise newException(
      ValueError, "dash pattern needs nonnegative lengths and a positive period"
    )
  result.phase = floorMod(phase, result.period)

func dashInk(s: Stroker, p: Pen, period: float64): float64 =
  # Both caps together add the area of a disk or a square for each dash.
  let capWidth =
    case p.style.cap
    of 1:
      PI / 4
    of 2:
      1.0
    else:
      0.0
  var drawn = s.ends[0]
  for i in countup(2, s.ends.high, 2):
    drawn += s.ends[i] - s.ends[i - 1]
  min(1.0, (drawn + (s.ends.len div 2).float64 * p.style.width * capWidth) / period)

func seek(s: Stroker, pattern: var Pattern, distance: float64) =
  # Start the next segment that far into the pattern.
  pattern.phase = floorMod(distance, pattern.period)
  pattern.cycle = 0
  pattern.index =
    if pattern.phase > 0:
      min(s.ends.upperBound(pattern.phase), s.ends.high)
    else:
      0

func startOf(s: Stroker, pattern: Pattern): float64 {.inline.} =
  let before =
    if pattern.index == 0:
      0.0
    else:
      s.ends[pattern.index - 1]
  result = pattern.cycle * pattern.period + before - pattern.phase

func stopOf(s: Stroker, pattern: Pattern): float64 {.inline.} =
  pattern.cycle * pattern.period + s.ends[pattern.index] - pattern.phase

func advance(s: Stroker, pattern: var Pattern) {.inline.} =
  inc pattern.index
  if pattern.index == s.ends.len:
    pattern.index = 0
    pattern.cycle += 1

proc finishRun(s: var Stroker, c: var Coverage, p: Pen, seam: var bool) =
  # The run that starts at a closed seam waits for the one that ends there.
  if s.run.len > 0:
    if seam:
      swap(s.first, s.run)
    else:
      c.outline(p, s.run, false)
    s.run.setLen(0)
  seam = false

func visible(p: Pen, a, delta: Vec): tuple[first, last: float64] =
  # The share of a line that can show in the picture, square caps included.
  let margin = 2 + 1.5 * p.reach
  result = (0.0, 1.0)
  for (start, step, origin, extent) in [
    (a.x, delta.x, p.origin.x, p.extent.x), (a.y, delta.y, p.origin.y, p.extent.y)
  ]:
    let
      lo = origin - margin - start
      hi = origin + extent + margin - start
    if step != 0:
      result.first = max(result.first, min(lo / step, hi / step))
      result.last = min(result.last, max(lo / step, hi / step))
    elif lo > 0 or hi < 0:
      result.last = -1
  if result.first > result.last:
    result = (1.0, 1.0)

proc dashLine(
    s: var Stroker,
    c: var Coverage,
    p: Pen,
    a, b: Vec,
    pattern: var Pattern,
    seam: var bool,
) =
  # Step over whole dashes out of sight, never over the first or the last one: their
  # runs may turn a corner. What is drawn is then the same in every picture.
  let
    delta = b - a
    total = p.metric.linear(delta).length
    shown = p.visible(a, delta)
  template at(distance: float64): Vec =
    if distance <= 0:
      a
    elif distance >= total:
      b
    else:
      a + delta * (distance / total)

  var distance = 0.0
  while distance < total:
    let stop = s.stopOf(pattern)
    if pattern.index mod 2 == 0:
      if s.run.len == 0:
        s.run.add(at(distance))
      s.run.add(at(stop))
    else:
      s.finishRun(c, p, seam)
    if stop > total:
      distance = total
    else:
      s.advance(pattern)
      let
        reached = s.startOf(pattern)
        target =
          if reached < shown.first * total:
            shown.first * total
          elif reached > shown.last * total:
            total
          else:
            reached
        cycle = floor((target + pattern.phase) / pattern.period) - 1
      if cycle > pattern.cycle:
        s.finishRun(c, p, seam)
        pattern.cycle = cycle
        pattern.index = 0
      distance = s.startOf(pattern)
  pattern.phase += total - pattern.cycle * pattern.period
  pattern.cycle = 0

func trimmed(a, b: Vec): tuple[start, finish: Vec] =
  # Work on the dominant axis so a line spanning 1e30 pixels retains its slope.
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

proc pieces(
    s: var Stroker,
    c: var Coverage,
    p: Pen,
    pts: openArray[Vec],
    closed: bool,
    pattern: Pattern,
) =
  # Draw a contour that is dashed, or longer than its coordinates can bear.
  let dashed = s.ends.len > 0
  var
    pattern = pattern
    seam = closed
    a = pts[0]
  if dashed:
    s.seek(pattern, pattern.phase)
  s.first.setLen(0)
  s.run.setLen(0)
  for i in 1 .. pts.high + ord(closed):
    let
      b = pts[i mod pts.len]
      (start, finish) = trimmed(a, b)
      before = pattern.phase
    if start != a:
      s.finishRun(c, p, seam)
      if dashed:
        s.seek(pattern, before + p.metric.linear(start - a).length)
    if dashed:
      s.dashLine(c, p, start, finish, pattern, seam)
    else:
      if s.run.len == 0:
        s.run.add(start)
      s.run.add(finish)
    if finish != b:
      s.finishRun(c, p, seam)
      if dashed:
        s.seek(pattern, before + p.metric.linear(b - a).length)
    a = b
  if s.first.len > 0:
    s.run.add(s.first)
  if s.run.len > 0:
    c.outline(p, s.run, seam)
  elif dashed and pts.allIt(it == pts[0]):
    c.outline(p, pts, closed)

proc outlines(
    s: var Stroker,
    c: var Coverage,
    p: Pen,
    verbs: openArray[PathVerb],
    pts: openArray[Point],
    m: Matrix,
    pattern: Pattern,
    points: var seq[Vec],
) =
  let dashed = s.ends.len > 0
  for closed in contours(verbs, pts, m, points):
    var distant = false
    for pt in points:
      distant = distant or max(abs(pt.x), abs(pt.y)) > Edge
    if distant or (dashed and points.len > 1):
      s.pieces(c, p, points, closed, pattern)
    else:
      c.outline(p, points, closed)

proc stroke*(
    s: var Stroker,
    c: var Coverage,
    list: DrawList,
    item: DrawItem,
    m: Matrix,
    width, height: int,
    points: var seq[Vec],
): float64 =
  ## Add the outlines of a stroke in a picture of `width` by `height` pixels.
  ## Multiply the clamped item alpha by the returned fraction before painting.
  ## Raise ValueError for an invalid pen or dash pattern.
  let
    style = list.styles[item.style]
    p = initPen(style, m, width, height)
    first = style.dashFirst.int
    path = PathId(item.data)
  var pattern: Pattern
  result = 1
  if style.dashCount > 0:
    pattern = s.dash(
      list.dashes.toOpenArray(first, first + style.dashCount.int - 1), style.dashPhase
    )
    if p.widest * pattern.period / s.ends.len.float64 < 0.5:
      result = s.dashInk(p, pattern.period)
      s.ends.setLen(0)
  else:
    s.ends.setLen(0)
  s.outlines(c, p, list.verbs(path), list.points(path), m, pattern, points)
