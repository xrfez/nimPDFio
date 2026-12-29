import std/[algorithm, math, options]
import ../[geometry, limits], ../draw/list
import ./[coverage, stretches]

type
  ThinLines* = enum
    ## How strong a line less than a pixel wide looks. One of width 0 is always painted a
    ## whole pixel wide.
    tlVisible
      ## Fainter the thinner, by the square root of its width: 1/4 of a pixel shows as 1/2.
    tlArea ## As strong as the area it covers, so the thinnest lines vanish.
    tlFull ## In full colour, a pixel wide. Places with many lines become patches.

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

  Stroker* = object
    ## The pen of the last `begin`, and buffers reused across the strokes of one picture.
    pen: Pen
    points, seam: seq[Vec]
    dash: seq[Vec] ## The part laid so far of a dash that is not finished.
    ends: seq[float64]
      ## Where each dash and gap of the pattern ends. Empty for a solid line.
    longest: float64 ## The longest dash of the pattern.
    shift: Shift ## How the clip of the stroke moves its dashes.
    along: Vec ## Direction of a dash without length, in the pen's frame.
    phase: float64 ## Where in the pattern a contour starts, before the pattern's end.
    drawn*: int ## Dashes outlined since `begin`, those out of sight left out.

const
  Edge = float64(1 shl 30)
    ## Cut longer lines here, before rounding swallows the pen's width.
  DashLimit = 1 shl 22 ## Past this many dashes and gaps a stroke is drawn solid.
  Float32Slack = 1.0 / (1 shl 22)
    ## Points and pen are 32-bit floats, right to one part in 2^24. A place along a
    ## contour is known no better than this share of the contour's length plus its
    ## distance from the origin: four such parts, twice the most that was measured.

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
    work = 0
  template step() =
    c.stop.checkStop(work)
    inc work

  while i <= last and p.segment(pts[i] - pts[0]).length == 0:
    step()
    inc i
  if i > last:
    c.dot(p, pts[0], along)
  else:
    while closed and p.segment(pts[0] - pts[last]).length == 0:
      step()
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
      step()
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

func shownWidth(rule: ThinLines, width: float64): float64 =
  ## How many pixels wide to paint a line that is `width` pixels wide.
  if width >= 1:
    width
  else:
    case rule
    of tlVisible:
      sqrt(width)
    of tlArea:
      width
    of tlFull:
      1.0

func widen(p: var Pen, rule: ThinLines) =
  ## Make a pen that is under a pixel wide in some direction as wide as `rule` shows it,
  ## where it is widest and where it is narrowest.
  let
    width = p.style.width.float64
    limit = p.style.miterLimit.float64
    most = rule.shownWidth(p.widest * width)
    least = rule.shownWidth(p.narrowest * width)
    s = p.shape
    # A pen's matrix is the sum of one that turns and one that mirrors. Its widest and its
    # narrowest stretch are the sum and the difference of theirs, so scaling each of the
    # two sets both stretches and keeps their directions.
    larger = (most + least) / ((p.widest + p.narrowest) * width)
    apart = p.widest - p.narrowest
    smaller =
      if apart > 1e-9 * p.widest:
        (most - least) / (apart * width)
      else: # A round pen, where the difference is only rounding.
        0.0
    isMirrored = s[0] * s[3] < s[1] * s[2]
    turning = 0.5 * (if isMirrored: smaller else: larger)
    mirroring = 0.5 * (if isMirrored: larger else: smaller)
    a = turning * (s[0] + s[3])
    b = turning * (s[1] - s[2])
    c = mirroring * (s[0] - s[3])
    d = mirroring * (s[1] + s[2])
  p.shape = [a + c, b + d, d - b, a - c, 0, 0]
  # Rounding can flatten a pen that is some 1e15 times as wide as narrow. Its lines still
  # run in the directions of the old one.
  p.inverseShape = p.shape.inverse().get(p.inverseShape)
  p.reach = 0.5 * most
  # A tile picks an item by its box on the page, which holds the pen before it was widened.
  # So a mitre may reach half a pixel further than before, or a tile would lack its tip.
  for (before, after) in [(p.widest * width, most), (p.narrowest * width, least)]:
    p.style.miterLimit = min(p.style.miterLimit, float32((limit * before + 1) / after))

func initPen(
    style: StrokeStyle, m: Matrix, width, height: int, thinLines: ThinLines
): Pen =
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
    # By `tlArea` the pen stays as it is, to the last bit.
    if thinLines != tlArea and result.narrowest * style.width < 1:
      result.widen(thinLines)
  result.xReach = result.radius * hypot(result.shape[0], result.shape[2])
  result.yReach = result.radius * hypot(result.shape[1], result.shape[3])
  if result.thin:
    result.gentle = 1.5 # Up to 60 degrees a mitre adds under 1/50 pixel of area.
  else:
    let stretch = 1 + 1 / (256 * result.reach)
    result.gentle = 2 / (stretch * stretch)

proc loadPattern(
    s: var Stroker, dashes: openArray[float32], phase: float64, stop: PdfStop
) =
  var
    valid = true
    period = 0.0
  s.ends.setLen(0)
  s.longest = 0
  for repeat in 0 .. dashes.len mod 2:
    for i, d in dashes:
      stop.checkStop(i)
      valid = valid and d >= 0
      if s.ends.len mod 2 == 0:
        s.longest = max(s.longest, d.float64)
      period += d.float64
      s.ends.add(period)
  if not valid or period <= 0:
    raise newException(ValueError, "nonnegative dash lengths and a positive period")
  s.phase = floorMod(phase, period)
  if s.phase >= period:
    s.phase = 0 # A tiny negative phase is rounded up to the whole period.

template elen(s: Stroker, i: int): float64 =
  s.ends[i] - (if i == 0: 0.0 else: s.ends[i - 1])

proc elementAt(s: Stroker, pos: float64): int =
  ## The dash or gap at a place before the pattern's end.
  result = s.ends.lowerBound(pos)
  while s.ends[result] == pos and elen(s, result) > 0:
    inc result

proc penLength(p: Pen, pts: seq[Vec], closed: bool, stop: PdfStop): float64 =
  if pts.len > 1:
    var a = pts[0]
    for i in 1 .. pts.high + ord(closed):
      stop.checkStop(i)
      let b = pts[i mod pts.len]
      result += p.metric.linear(b - a).length
      a = b

proc slack(p: Pen, pts: seq[Vec], length: float64, stop: PdfStop): float64 =
  ## How far a place along a contour of this length can be off by the rounding of its
  ## points and pen, in the pattern's units. A dash or gap that ends this close to the
  ## end of a line ends there. One value for the contour, the same in every tile.
  var far = 0.0 # `pts` leave out the view's shift, so this is measured on the page.
  for i, at in pts:
    stop.checkStop(i)
    far = max(far, p.metric.linear(at).length)
  result = Float32Slack * (far + length)

func visible(p: Pen, a, delta: Vec, moved = Vec()): tuple[first, last: float64] =
  ## The part of a line, from 0 to 1, whose dashes can show when a clip moves their ink by
  ## up to `moved`.
  result = (0.0, 1.0)
  for (start, step, origin, extent, beyond) in [
    (a.x, delta.x, p.origin.x, p.extent.x, 1.5 * p.xReach + moved.x),
    (a.y, delta.y, p.origin.y, p.extent.y, 1.5 * p.yReach + moved.y),
  ]:
    let
      margin = 2 + beyond
      lo = origin - margin - start
      hi = origin + extent + margin - start
    if step != 0:
      result.first = max(result.first, min(lo / step, hi / step))
      result.last = min(result.last, max(lo / step, hi / step))
    elif lo > 0 or hi < 0:
      result.last = -1
  if result.first > result.last:
    result = (1.0, 1.0)

func standOut(p: Pen, dash: openArray[Vec]): float64 {.inline.} =
  ## How far the caps and joins of a dash stand out, in pen radii.
  if dash.len > 2 and p.style.join == 0:
    max(1.5, p.style.miterLimit)
  else:
    1.5

proc reaches(p: Pen, dash: openArray[Vec], stop: PdfStop, moved = Vec()): bool =
  ## Whether the ink of a dash can fall inside the picture when it is moved by up to
  ## `moved`.
  var
    least = dash[0]
    most = dash[0]
  for i, at in dash:
    stop.checkStop(i)
    least = Vec(x: min(least.x, at.x), y: min(least.y, at.y))
    most = Vec(x: max(most.x, at.x), y: max(most.y, at.y))
  let
    beyond = p.standOut(dash)
    margin = Vec(x: 2 + beyond * p.xReach + moved.x, y: 2 + beyond * p.yReach + moved.y)
    first = least - margin - p.origin
    last = most - p.origin + margin
  result =
    last.x >= 0 and last.y >= 0 and first.x <= p.extent.x and first.y <= p.extent.y

proc reaches(
    p: Pen, dash: openArray[Vec], shift: Shift, kept: bool, stop: PdfStop
): bool =
  ## Whether the ink of a dash can fall inside the picture, or be moved there by a clip at
  ## an angle, one side of which passes through it. `kept` when it is known not to lie all
  ## beyond a side.
  if not kept and shift.loses(dash, p.standOut(dash) * p.reach, stop):
    result = false
  else:
    result =
      p.reaches(dash, stop) or
      p.reaches(dash, stop, shift.moved(dash, p.standOut(dash) * p.reach, stop))

proc shown(
    p: Pen, a, b: Vec, shift: Shift, most: Vec
): tuple[first, last: float64] {.noinline.} =
  ## As `visible` for the line from `a` to `b` under a clip at an angle, one side of which
  ## passes through the picture. The clip moves the ink of no dash by more than `most`.
  let
    reach = 1.5 * p.reach
    line = shift.moved([a, b], reach)
    seen = p.visible(a, b - a, Vec(x: min(line.x, most.x), y: min(line.y, most.y)))
    kept = shift.kept(a, b, reach)
  # A dash has to be in both parts, also where these do not meet.
  result = (max(seen.first, kept.first), min(seen.last, kept.last))

proc isDistant(pts: openArray[Vec], stop: PdfStop): bool =
  ## Whether a point lies past `Edge`, so that the lines have to be cut there.
  result = false
  for i, at in pts:
    stop.checkStop(i)
    result = result or max(abs(at.x), abs(at.y)) > Edge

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
    c.stop.checkStop(i)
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

proc drawDash(s: var Stroker, c: var Coverage, p: Pen, kept = false) =
  ## Draws the dash in `s.dash` as an open path, if it can be seen, and empties it. `kept`
  ## is for `reaches`.
  if s.dash.len > 0 and (
    if s.shift.acts: p.reaches(s.dash, s.shift, kept, c.stop)
    else: p.reaches(s.dash, c.stop)
  ):
    inc s.drawn
    if s.dash.isDistant(c.stop):
      s.solidPieces(c, p, s.dash, false)
    else:
      c.outline(p, s.dash, false, s.along)
  s.dash.setLen(0)

proc dashContour(s: var Stroker, c: var Coverage, p: Pen, pts: seq[Vec], closed: bool) =
  ## Draws the dashes of a contour in one walk from its start, the same walk in every
  ## tile: the picture decides only which dashes are drawn.
  ## - The place on the contour (`index`, `left`, `here`) never depends on the picture
  ##   and only moves forward.
  ## - `s.dash` holds points exactly while a dash that has begun is not finished.
  ## - Every pass of the inner loop enters the next dash or gap, so `DashLimit`, which
  ##   the caller holds the stroke to, also limits the passes.
  ## A dash or gap that ends within the contour's rounding of a line's end ends there,
  ## so a corner is not turned by a hair and a closed contour covered to that tolerance
  ## is joined. No dash begins on the end of an open line.
  var
    index = s.elementAt(s.phase) # The dash (even) or gap (odd) under the walk.
    left = s.ends[index] - s.phase # What remains of it.
    a = pts[0]
    work = 0
  template step() =
    c.stop.checkStop(work)
    inc work

  template enterNext() =
    inc index
    if index == s.ends.len:
      index = 0
    left = elen(s, index)

  let
    length = p.penLength(pts, closed, c.stop)
    close = p.slack(pts, length, c.stop)
    # Of the ink of the longest dash that lies on one line, with its caps.
    moved = s.shift.farthest((s.longest + close) * p.widest + 3 * p.reach)
  if closed and index mod 2 == 0 and left >= length - close:
    s.solidPieces(c, p, pts, closed)
  else:
    for i in 1 .. pts.high + ord(closed):
      step()
      let
        b = pts[i mod pts.len]
        delta = b - a
        total = p.metric.linear(delta).length
      if total > 0:
        let
          shown =
            if s.shift.acts:
              p.shown(a, b, s.shift, moved)
            else:
              p.visible(a, delta)
          first = shown.first * total
          last = shown.last * total
        var here = 0.0 # How far along this line the walk is.
        s.along = p.segment(delta).dir
        while here < total and left <= total - here + close:
          step()
          let stop =
            if left >= total - here - close:
              total
            else:
              here + left
          if index mod 2 == 0 and (s.dash.len > 0 or (stop >= first and here <= last)):
            let within = s.dash.len == 0 # All on this line, so `shown` has judged it.
            if within:
              s.dash.add(a + delta * (here / total))
            s.dash.add(a + delta * (stop / total))
            s.drawDash(c, p, kept = within)
          here = stop
          enterNext()
        if here < total:
          if index mod 2 == 0: # The dash goes on around the corner, or is cut off.
            if s.dash.len == 0:
              s.dash.add(a + delta * (here / total))
            s.dash.add(b)
          left -= total - here
        a = b
    s.drawDash(c, p)

proc begin*(
    s: var Stroker,
    list: DrawList,
    style: StrokeStyle,
    m: Matrix,
    width, height: int,
    stop: PdfStop = nil,
    thinLines = tlArea,
) =
  ## Take up the pen and the dashes of a style for a picture that shows the page through
  ## `m`, with lines under a pixel wide as `thinLines` says. Dashes too fine to see are
  ## drawn solid. Raise ValueError for a pen without an inverse and for an invalid dash
  ## pattern. The outlines of letters keep to the default, as wider ones turn small text
  ## into blots.
  ## Checks `stop` while preparing the dash pattern.
  s.drawn = 0
  s.ends.setLen(0)
  s.pen = initPen(style, m, width, height, thinLines)
  if style.dashCount > 0:
    let first = style.dashFirst.int
    s.loadPattern(
      list.dashes.toOpenArray(first, first + style.dashCount.int - 1),
      style.dashPhase,
      stop,
    )
    if s.pen.narrowest * s.ends[^1] / s.ends.len.float64 < 0.25:
      s.ends.setLen(0)

proc stroke*(
    s: var Stroker,
    c: var Coverage,
    list: DrawList,
    path: PathId,
    m: Matrix,
    place: Vec,
    points: var seq[Vec],
) =
  ## Outlines of a path that `m`, without its translation, and then the offset `place` put
  ## on the picture's pixels, drawn with the pen of the last `begin`. `m` moves the path
  ## and leaves the pen alone. More dashes and gaps than `DashLimit` are drawn solid. A
  ## dash or gap within the contour's rounding of a line's end ends there, and none begins
  ## on the end of an open line. The stroke and the scale decide, never the picture.
  let p = s.pen
  var dashed = s.ends.len > 0
  if dashed:
    s.shift = c.shift
    var count = 0.0 # Dashes and gaps, no fewer than the walk will pass.
    for closed in contours(
      list.verbs(path), list.points(path), m, points, place, c.stop
    ):
      count +=
        (p.penLength(points, closed, c.stop) / s.ends[^1] + 1) * s.ends.len.float64
    dashed = count <= DashLimit # The count of an endless line is no number.
  for closed in contours(list.verbs(path), list.points(path), m, points, place, c.stop):
    if dashed and points.len > 1 and p.penLength(points, closed, c.stop) > 0:
      s.dashContour(c, p, points, closed)
    elif points.isDistant(c.stop):
      s.solidPieces(c, p, points, closed)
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
    thinLines: ThinLines,
) =
  ## Outlines of an item of kind dkStroke in its own style, with lines under a pixel wide as
  ## `thinLines` says. Raises as `begin` does.
  s.begin(list, list.styles[item.style], m, width, height, c.stop, thinLines)
  s.stroke(c, list, PathId(item.data), m, Vec(), points)
