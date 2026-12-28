## Whether a stretch of a curve can be left out, taken as one edge, or has to be walked,
## as the frame of an item and a clip at an angle see it. One look at its control points
## answers for all its steps, and the coverage stays that of the curve laid step by step.
## Also how far such a clip can move the ink of a dash, for whoever leaves dashes out.
import ../limits
import ./curves

type
  HalfPlane* = object ## Keeps the points whose product with `normal` reaches `least`.
    normal*: Vec
    least*: float64

  Lie* = enum ## Where a stretch of a curve lies, as the item's frame sees it.
    lAcross ## It can cross the frame, so it is halved or walked.
    lUnseen
      ## Above, below or right of the frame, where a boundary adds nothing, or beyond a
      ## corner of a clip at an angle, where all of it becomes one vertex.
    lLeft ## Left of the frame, where boundaries add what one from end to end adds.

  Window* = object ## The item's frame, as the vertices of a path see it.
    place*: Vec ## Added to every vertex.
    low*, high*: Vec ## The corners of the frame.

  Shift* = object
    ## How a clip at an angle moves what lies outside its sides onto them. Boundaries
    ## that run there and back on a side are each rounded by themselves, so what is left of
    ## them can change a byte, also where the ink itself was far from the frame.
    acts*: bool ## Whether a side of the clip passes through the frame.
    sides: array[2, HalfPlane] ## One of each two that lie opposite each other.
    most: array[2, float64] ## The product with `normal` that the other one allows.
    ways: array[2, Vec]
      ## The most that a point goes on each axis for a pixel it lies outside of each.

const
  Slack = 1.0
    ## Pixels by which a stretch has to clear a side of the frame, for the rounding of
    ## its points. `SlackShare` of the largest coordinate comes on top.
  SlackShare = 1e-12
  Huge* = 1e99
    ## Past this `distant` moves a point, and a stretch is laid whole. A clip with a
    ## corner so far out is worked without its corners.

func depth*(p: Vec, side: HalfPlane): float64 {.inline.} =
  ## How far inside a side of the clip a point lies, in pixels. Negative outside.
  p.dot(side.normal) - side.least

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

func lie*(w: Window, q: Curve, sides: array[4, HalfPlane], sided, cornered: bool): Lie =
  ## Tell whether a stretch of a curve, given by its control points without `place`, can
  ## be left out, taken as one edge, or has to be looked at more closely. Under a clip at
  ## an angle, `sided`, `sides` are its sides, opposite ones next to each other, with some
  ## area between them; `cornered` says that their corners can be worked with.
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
    # Whether `edge` is known to treat all steps alike, so that the stretch may be judged
    # as a whole. False for NaN too.
    sound = true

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
  if sided:
    # `cut` moves what lies outside a side of the clip onto it, side after side.
    var settled = -1 # The side opposite the one that the points were moved onto.
    for i, side in sides:
      # Points on a side all lie the clip's width inside the opposite one, however thin
      # the clip is. Where rounding puts one outside, `cut` moves it by no more than
      # that, which `slack` has room for.
      if i != settled:
        let clear = around.clearOf(side, slack)
        sound = sound and clear != 0
        if clear < 0:
          for p in around.mitems:
            p = p - side.normal * p.depth(side)
          measure()
          settled = i xor 1
          if i < 2 and cornered:
            for later in 2 .. 3:
              let beyond = around.clearOf(sides[later], slack)
              if sound and beyond < 0:
                return lUnseen # `onto` makes one vertex of them all.
              sound = sound and beyond > 0
  if sound:
    # `moved` holds what the sides of the clip have moved to the square, wherever the
    # frame lies. The vertex that it adds where a step leaves the square lies in the box
    # too: on the step, to less than a coordinate can tell across it.
    lo = lo.held(Far)
    hi = hi.held(Far)
    if hi.y <= w.low.y or lo.y >= w.high.y or lo.x >= w.high.x:
      result = lUnseen
    elif hi.x <= w.low.x:
      result = lLeft

func initShift*(w: Window, sides: array[4, HalfPlane]): Shift =
  ## Prepare for a clip given as for `lie`. The frame has `place` left out.
  let
    middle = (w.low + w.high) * 0.5
    half = w.high - middle
    (a, b) = (sides[0].normal, sides[2].normal)
    lean = 1 / abs(a.x * b.y - a.y * b.x) # Over the sine of the angle at the corners.
  result = Shift(
    sides: [sides[0], sides[2]],
    most: [-sides[1].least, -sides[3].least],
    ways: [
      Vec(x: abs(a.x), y: abs(a.y)),
      # Onto the later side, or along the first one to the corner.
      Vec(x: max(abs(b.x), abs(a.y) * lean), y: max(abs(b.y), abs(a.x) * lean)),
    ],
  )
  for i, side in result.sides:
    let
      reach = abs(side.normal.x) * half.x + abs(side.normal.y) * half.y + Slack
      at = middle.dot(side.normal)
    for edge in [side.least, result.most[i]]:
      result.acts = result.acts or abs(at - edge) <= reach

func farthest(s: Shift, first, later: float64): Vec {.inline.} =
  # How far ink goes that lies up to so many pixels outside a side of the first two and of
  # the later two. Less than none is inside. `cut` moves a point straight onto the first
  # side, and then onto the later one or into their corner. Ink that is not all beyond the
  # first side touches it, inside the later one or outside it by `later` at most. So the
  # corner lies no farther along the first side than allowed for here.
  s.ways[0] * max(first, 0.0) + s.ways[1] * max(later, 0.0)

func farthest*(s: Shift, size: float64): Vec =
  ## The most pixels on each axis by which the clip moves ink that is `size` pixels long
  ## and wide and not all beyond one side.
  if s.acts:
    result = s.farthest(size, size)

func kept*(s: Shift, a, b: Vec, reach: float64): tuple[first, last: float64] =
  ## The part of a line, from 0 to 1, where ink within `reach` pixels of it is not all
  ## beyond one side. What is beyond one is outside the clip, in every tile by the same
  ## numbers, and has to be left out of each.
  result = (0.0, 1.0)
  for i, side in s.sides:
    let
      at = a.dot(side.normal)
      step = (b - a).dot(side.normal)
      lo = side.least - reach - at
      hi = s.most[i] + reach - at
    if step != 0:
      result.first = max(result.first, min(lo / step, hi / step))
      result.last = min(result.last, max(lo / step, hi / step))
    elif lo > 0 or hi < 0:
      result.last = -1

proc extent(
    points: openArray[Vec], normal: Vec, stop: PdfStop
): tuple[lo, hi: float64] {.inline.} =
  result.lo = points[0].dot(normal)
  result.hi = result.lo
  for k in 1 ..< points.len:
    stop.checkStop(k)
    let at = points[k].dot(normal)
    if at < result.lo:
      result.lo = at
    elif at > result.hi:
      result.hi = at

proc loses*(
    s: Shift, points: openArray[Vec], reach: float64, stop: PdfStop = nil
): bool =
  ## Whether all ink within `reach` pixels of `points` and the lines between them is
  ## beyond one side, as `kept` has it for one line. Checks `stop` during the scan.
  result = false
  for i, side in s.sides:
    let (lo, hi) = points.extent(side.normal, stop)
    result = result or hi + reach < side.least or lo - reach > s.most[i]

proc moved*(
    s: Shift, points: openArray[Vec], reach: float64, stop: PdfStop = nil
): Vec =
  ## The most pixels on each axis by which the clip moves ink that lies within `reach`
  ## pixels of `points` and the lines between them. Checks `stop` during the scan.
  var outside {.noinit.}: array[2, float64]
  for i, side in s.sides:
    let (lo, hi) = points.extent(side.normal, stop)
    outside[i] = max(side.least - lo, hi - s.most[i]) + reach
  if outside[0] > 0 or outside[1] > 0:
    result = s.farthest(outside[0], outside[1])
