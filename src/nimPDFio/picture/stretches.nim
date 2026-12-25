## Whether a stretch of a curve can be left out, taken as one edge, or has to be walked,
## as the frame of an item and a clip at an angle see it. One look at its control points
## answers for all its steps, and the coverage stays that of the curve laid step by step.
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
