## Page geometry shared by the reader and writer.

include ./buildmode

import std/[fenv, options]
from ./objects import PdfValueError

type
  PageSize* = object
    ## Page dimensions in points (1/72 inch). A page of any side above 0 is written,
    ## within the 0.000001 to 1e12 points that `addPage` takes. The format's older
    ## rule and Acrobat stop at 200 inches (14,400 points, 5,080 mm) a side; other
    ## viewers show larger pages.
    width*, height*: float64

  Point* = object ## A point in page coordinates.
    x*, y*: float32

  Matrix* = array[6, float64] ## An affine transform in PDF order (a, b, c, d, e, f).

  PathVerb* = enum
    ## A move or line uses one point, a cubic uses three, and a close uses none.
    pvMove
    pvLine
    pvCubic
    pvClose

  Path* = object
    ## A path that owns its segments and points. Quadratic curves use cubic segments.
    verbs*: seq[PathVerb]
    points*: seq[Point]

  Box* = object
    ## Closed bounds in page coordinates. An inverted pair of edges denotes an empty box.
    x0*, y0*, x1*, y1*: float32

  Quad* = array[4, Point]
    ## Four corners in the units of the page, in order around the edge. Around a text they
    ## go by its writing, whatever its angle: where it starts below the letters, where it
    ## ends below, ends above, starts above.

const
  IdentityMatrix*: Matrix = [1.0, 0, 0, 1, 0, 0]
    ## The transform that leaves points unchanged.
  EmptyBox* = Box(x0: Inf.float32, y0: Inf.float32, x1: -Inf.float32, y1: -Inf.float32)
    ## Bounds containing no points.

func `*`*(a, b: Matrix): Matrix =
  ## Compose two transforms, applying `b` first.
  [
    a[0] * b[0] + a[2] * b[1],
    a[1] * b[0] + a[3] * b[1],
    a[0] * b[2] + a[2] * b[3],
    a[1] * b[2] + a[3] * b[3],
    a[0] * b[4] + a[2] * b[5] + a[4],
    a[1] * b[4] + a[3] * b[5] + a[5],
  ]

func inverse*(m: Matrix): Option[Matrix] =
  ## Invert an affine transform. Return none for a singular transform or a non-finite inverse.
  # Normalize the linear rows so two large or two small coefficients can be multiplied.
  let sx = max(abs(m[0]), abs(m[2]))
  let sy = max(abs(m[1]), abs(m[3]))
  if sx > 0 and sy > 0:
    let
      a = m[0] / sx
      b = m[1] / sy
      c = m[2] / sx
      d = m[3] / sy
      det = a * d - b * c
    if det != 0:
      var inv: Matrix =
        [(d / det) / sx, (-b / det) / sx, (-c / det) / sy, (a / det) / sy, 0, 0]
      inv[4] = -(inv[0] * m[4] + inv[2] * m[5])
      inv[5] = -(inv[1] * m[4] + inv[3] * m[5])
      for term in inv:
        if not (abs(term) < Inf):
          return none(Matrix)
      result = some(inv)

func apply*(m: Matrix, x, y: float64): Point {.inline.} =
  ## Transform coordinates in float64 and round the finished page point to float32.
  Point(x: float32(m[0] * x + m[2] * y + m[4]), y: float32(m[1] * x + m[3] * y + m[5]))

func isEmpty*(b: Box): bool {.inline.} =
  ## Check whether either pair of edges is inverted.
  b.x0 > b.x1 or b.y0 > b.y1

func nonFiniteError(what: string): ref PdfValueError {.noinline, raises: [].} =
  newException(PdfValueError, what & " is not finite")

func isFinite[T: SomeFloat](value: T): bool {.inline.} =
  abs(value) <= maximumPositiveValue(T)

func isFinite*(p: Point): bool {.inline.} =
  ## Return whether both page coordinates are finite.
  p.x.isFinite and p.y.isFinite

func extend*(b: var Box, p: Point) {.inline.} =
  ## Include a point, raising PdfValueError for a coordinate that is NaN or infinite.
  if not p.isFinite:
    raise nonFiniteError("a point coordinate")
  if b.isEmpty:
    b = Box(x0: p.x, y0: p.y, x1: p.x, y1: p.y)
  else:
    b = Box(
      x0: min(b.x0, p.x), y0: min(b.y0, p.y), x1: max(b.x1, p.x), y1: max(b.y1, p.y)
    )

func box*(points: openArray[Point]): Box =
  ## Bound the points. No points yield EmptyBox. Non-finite points raise PdfValueError.
  var bounds = EmptyBox
  for p in points:
    if not p.isFinite:
      raise nonFiniteError("a point coordinate")
    # The infinite edges of EmptyBox give way to the first point without a test for it.
    bounds = Box(
      x0: min(bounds.x0, p.x),
      y0: min(bounds.y0, p.y),
      x1: max(bounds.x1, p.x),
      y1: max(bounds.y1, p.y),
    )
  result = bounds

func union*(a, b: Box): Box =
  ## Bound both boxes, ignoring empty ones. An edge that is NaN can be lost.
  if a.isEmpty:
    result = b
  elif b.isEmpty:
    result = a
  else:
    result = Box(
      x0: min(a.x0, b.x0), y0: min(a.y0, b.y0), x1: max(a.x1, b.x1), y1: max(a.y1, b.y1)
    )

func intersection*(a, b: Box): Box {.inline.} =
  ## Return the shared bounds. Disjoint boxes yield an empty box.
  ## An edge that is NaN can be lost. Check external corners with `isFinite` first.
  Box(
    x0: max(a.x0, b.x0), y0: max(a.y0, b.y0), x1: min(a.x1, b.x1), y1: min(a.y1, b.y1)
  )

func touches*(a, b: Box): bool {.inline.} =
  ## Check whether two nonempty boxes overlap, including a shared edge or corner.
  not (a.isEmpty or b.isEmpty) and a.x0 <= b.x1 and b.x0 <= a.x1 and a.y0 <= b.y1 and
    b.y0 <= a.y1

func farther(edge: float32, by: float64): float32 {.inline.} =
  # Allow for rounding even when the requested growth is smaller than an ulp.
  const
    Slack = 1.0 / 4_194_304.0
    MinStep = 1.401298464324817e-45 # The smallest positive float32.
  if edge == -Inf:
    result = edge
  else:
    let margin = max(MinStep, Slack * (abs(edge.float64) + by))
    result = float32(edge.float64 + (by + margin))

func grown*(b: Box, by: float64): Box =
  ## Move each edge at least `by` page points outward. Empty boxes and zero growth keep their edges.
  ## A negative or non-finite distance raises PdfValueError. An edge may overflow to infinity.
  if not (by >= 0 and by.isFinite):
    raise newException(PdfValueError, "box growth needs a finite nonnegative distance")
  if b.isEmpty or by == 0:
    result = b
  else:
    result = Box(
      x0: -farther(-b.x0, by),
      y0: -farther(-b.y0, by),
      x1: farther(b.x1, by),
      y1: farther(b.y1, by),
    )
