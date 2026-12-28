## Positions in device pixels, and the straight steps that stand for a curve.
import std/math
import ../[geometry, limits]

type
  Vec* = object ## A position or offset in device pixels.
    x*, y*: float64

  Curve* = array[4, Vec] ## The control points of a cubic.

const Far* = float64(1'i64 shl 33)
  ## Pixels from the page's origin that a Spot can hold. A boundary is then no longer
  ## than 2^50 units, and a point worked out on it never rounds to beyond its ends.

func isNear*(p: Vec): bool {.inline.} =
  ## Whether a Spot can hold a point.
  # False for NaN too.
  abs(p.x) <= Far and abs(p.y) <= Far

func within*[T](v, least, most: T): T {.inline.} =
  ## Move a value into `least .. most`.
  # `clamp` is a call, which the short boundaries of a page would make by the million.
  max(least, min(v, most))

func held*(v, limit: float64): float64 {.inline.} =
  ## Move a value into `-limit .. limit`. NaN becomes zero.
  if v == v:
    v.within(-limit, limit)
  else:
    0.0

func held*(p: Vec, limit: float64): Vec {.inline.} =
  ## Move both coordinates into `-limit .. limit`.
  # NaN becomes zero, so that both boundaries at a vertex still meet there.
  Vec(x: held(p.x, limit), y: held(p.y, limit))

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

func pixel*(m: Matrix, p: Point): Vec {.inline.} =
  ## Where a transform puts a point of the page, its translation left out.
  m.linear(Vec(x: p.x, y: p.y))

func stepCount*(q: Curve): int {.inline.} =
  ## How many straight steps stand for a curve: an even number, 8,192 at most, or
  ## none for a straight one.
  # Bound chord error by the second differences. Even subdivision also
  # samples the midpoint of a cubic whose endpoints coincide.
  let
    u = q[0] - q[1] * 2 + q[2]
    v = q[1] - q[2] * 2 + q[3]
    curvature = max(max(abs(u.x), abs(u.y)), max(abs(v.x), abs(v.y)))
  min(4096.0, ceil(sqrt(12 * curvature) * 0.5)).int * 2

func point*(q: Curve, i, steps: int): Vec {.noinline.} =
  ## The end of step `i` of a curve of `steps` steps. That of step 0 is its start.
  # Every point of a curve is worked out here and nowhere else, so that it is the same
  # whoever asks, and tiles agree.
  if i >= steps:
    result = q[3]
  elif i <= 0:
    result = q[0]
  else:
    let
      t = i.float64 / steps.float64
      s = 1 - t
    result =
      q[0] * (s * s * s) + q[1] * (3 * s * s * t) + q[2] * (3 * s * t * t) +
      q[3] * (t * t * t)

proc cubic(points: var seq[Vec], q: Curve, stop: PdfStop) {.noinline.} =
  let steps = q.stepCount
  for i in 1 ..< steps:
    stop.checkStop(i)
    points.add(q.point(i, steps))
  points.add(q[3])

iterator contours*(
    verbs: openArray[PathVerb],
    pts: openArray[Point],
    m: Matrix,
    points: var seq[Vec],
    place = Vec(),
    stop: PdfStop = nil,
): bool =
  ## Yield each subpath's closed flag with its device coordinates in `points`: where `m`,
  ## without its translation, and then the offset `place` put it. A subpath of one point
  ## is yielded only when it is closed.
  ## Checks `stop` while tracing the path.
  template pixel(i: int): Vec =
    m.pixel(pts[i]) + place

  var
    k = 0
    begun = false # A second close in a row adds no subpath.
  points.setLen(0)
  for i, verb in verbs:
    stop.checkStop(i)
    case verb
    of pvMove:
      if points.len > 1:
        yield false
      points.setLen(0)
      points.add(pixel(k))
      begun = true
      inc k
    of pvLine:
      points.add(pixel(k))
      inc k
    of pvCubic:
      let start =
        if points.len == 0:
          Vec()
        else:
          points[^1]
      points.cubic([start, pixel(k), pixel(k + 1), pixel(k + 2)], stop)
      k += 3
    of pvClose:
      if points.len > 1 or (begun and points.len == 1):
        yield true
        points.setLen(1)
      begun = false
  if points.len > 1:
    yield false

func transposed*(v: Vec): Vec {.inline.} =
  ## Swap the coordinates.
  Vec(x: v.y, y: v.x)

func part*(q: Curve, t0, t1: float64): Curve =
  ## The control points of the stretch of a curve between two parameters.
  template mix(a, b: Vec, t: float64): Vec =
    a + (b - a) * t

  func blossom(q: Curve, u, v, w: float64): Vec =
    let
      ab = mix(q[0], q[1], u)
      bc = mix(q[1], q[2], u)
      cd = mix(q[2], q[3], u)
    mix(mix(ab, bc, v), mix(bc, cd, v), w)

  [
    q.blossom(t0, t0, t0),
    q.blossom(t0, t0, t1),
    q.blossom(t0, t1, t1),
    q.blossom(t1, t1, t1),
  ]
