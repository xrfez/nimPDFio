## Initially failed on the missing geometry module. Mutation checks remove the inverse, bounds
## and input checks or replace outward rounding with nearest rounding.
## The old requireFinite template popped two points when checking points.pop().
import std/[assertions, fenv, math, options, random]
import nimPDFio/geometry
from nimPDFio/objects import PdfValueError

block transforms:
  let scale: Matrix = [2.0, 0, 0, 3, 0, 0]
  let skew: Matrix = [1.0, 2, 4, 1, 10, -20]
  doAssert skew * scale == [2.0, 4, 12, 3, 10, -20], "compose right to left"
  doAssert (scale * skew).apply(1, 2) == Point(x: 38, y: -48)
  doAssert IdentityMatrix * skew == skew
  let undo = skew.inverse.get
  let product = undo * skew
  for i, value in product:
    doAssert abs(value - IdentityMatrix[i]) < 1e-13
  for factor in [1e-200, 1e200]:
    let diagonal: Matrix = [factor, 0, 0, factor, 0, 0]
    doAssert abs(diagonal.inverse.get[0] * factor - 1) < 1e-13
  let local: Matrix = [1.0, 0, 0, 1, -4_000_000, -6_000_000]
  doAssert local.apply(4_000_000.125, 6_000_000.25) == Point(x: 0.125, y: 0.25)

block unusableInverse:
  doAssert Matrix([0.0, 1, 0, 1, 0, 0]).inverse.isNone, "zero row"
  doAssert Matrix([1.0, 2, 2, 4, 0, 0]).inverse.isNone, "dependent rows"
  doAssert Matrix([1.0, 0, 0, 1, Inf, 0]).inverse.isNone, "non-finite inverse"

block bounds:
  let a = box([Point(x: 1, y: 2), Point(x: -2, y: 1), Point(x: 3, y: -1)])
  let b = Box(x0: 3, y0: 1, x1: 4, y1: 3)
  doAssert a == Box(x0: -2, y0: -1, x1: 3, y1: 2)
  doAssert a.intersection(b) == Box(x0: 3, y0: 1, x1: 3, y1: 2)
  doAssert a.union(b) == Box(x0: -2, y0: -1, x1: 4, y1: 3)
  doAssert a.touches(b), "closed boxes meet at an edge"
  doAssert not a.touches(Box(y0: 4, x1: 5, y1: 5)), "separated boxes"
  let emptyY = a.intersection(Box(y0: 3, x1: 4, y1: 4))
  doAssert emptyY.isEmpty and not emptyY.touches(b), "inverted y edges are empty"
  doAssert emptyY.union(b) == b and b.union(emptyY) == b, "empty union identities"
  var extended = emptyY
  extended.extend(Point(x: 10, y: 10))
  doAssert extended == Box(x0: 10, y0: 10, x1: 10, y1: 10), "extend empty intersection"
  doAssert box([]) == EmptyBox and not a.touches(EmptyBox), "empty point input"

block invalidPoints:
  for p in [Point(x: NaN), Point(y: Inf), Point(x: -Inf)]:
    var b = Box(x1: 1, y1: 1)
    doAssertRaises PdfValueError:
      b.extend(p)
    doAssert b == Box(x1: 1, y1: 1), "invalid point leaves box unchanged"
    doAssertRaises PdfValueError:
      discard box([p])

block finiteChecks:
  for bad in [NaN, Inf, -Inf]:
    doAssert not Point(x: bad.float32).isFinite, "non-finite x was accepted"
    doAssert not Point(y: bad.float32).isFinite, "non-finite y was accepted"
  const Most = maximumPositiveValue(float32)
  doAssert Point(x: -Most, y: Most).isFinite, "finite extremes were refused"
  # Finite PDF numbers can overflow when narrowed to page coordinates.
  doAssert not IdentityMatrix.apply(1e39, 0).isFinite, "overflowed point was accepted"

block finitePointEvaluatedOnce:
  var points = @[Point(x: NaN), Point(y: NaN)]
  let finite = isFinite(points.pop())
  doAssert points.len == 1, "checking a point popped twice"
  doAssert not finite, "the popped point was accepted"

block outwardGrowth:
  let unit = Box(x0: 1, y0: -2, x1: 2, y1: -1)
  doAssert unit.grown(0) == unit, "zero growth"
  doAssert EmptyBox.grown(1) == EmptyBox, "empty growth"
  doAssertRaises PdfValueError:
    discard unit.grown(-1)
  doAssertRaises PdfValueError:
    discard unit.grown(NaN)
  doAssertRaises PdfValueError:
    discard unit.grown(Inf)
  let wide = Box(x0: -3e38, y0: -3e38, x1: 3e38, y1: 3e38).grown(3e38)
  doAssert wide.x0 == -Inf and wide.x1 == Inf, "float32 overflow yields unbounded edges"
  let tiny = unit.grown(1e-30)
  doAssert tiny.x0 < unit.x0 and tiny.x1 > unit.x1, "width below a float64 ulp"
  let origin = Box().grown(1e-100)
  doAssert origin.x0 < 0 and origin.y1 > 0, "width below the smallest float32"
  let infinite = Box(x0: Inf.float32, x1: Inf.float32).grown(1)
  doAssert infinite.x0 == Inf, "growth at an infinite edge"
  var rng = initRand(413)
  for i in 0 ..< 1_000_000:
    let b = box(
      [
        Point(x: rng.rand(-1e6 .. 1e6).float32, y: rng.rand(-1e6 .. 1e6).float32),
        Point(x: rng.rand(-1e6 .. 1e6).float32, y: rng.rand(-1e6 .. 1e6).float32),
      ]
    )
    let width = rng.rand(1e-4 .. 2000.0)
    let g = b.grown(width)
    doAssert g.x0.float64 <= b.x0.float64 - width and
      g.y0.float64 <= b.y0.float64 - width and g.x1.float64 >= b.x1.float64 + width and
      g.y1.float64 >= b.y1.float64 + width, "growth rounded inward"
