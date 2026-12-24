## Checks where glyphs go against places worked out by hand and measured in two viewers.
##
## Guards, each removed alone, and the block that then failed:
## the range of a matrix's origin when it is set: `lostMatrix`; the range after a move, and
## refusing what is lost: `hugeNumbers`; staying lost when a move leads back:
## `lostUntilSetAnew`; the range of the pen before the page's matrix: `lostBeforePage`; after
## it: `lostOnPage`; losing the glyphs after a pen out of range: `lostByRise`; NaN:
## `lostMatrix`; the limit of a float32: `hugeNumbers`; the range of the shape and of its
## direction: `shapeTooLarge`; the condition of the word space: `wordSpacing`; the branch for
## vertical writing, and no scale in it: `verticalWriting`.

import std/[assertions, math, options]
import nimPDFio/geometry
import nimPDFio/draw/textstate

const
  Courier = 0.6 ## The width of every glyph, in em.
  Down = -1.0 ## The usual advance in vertical writing.
  Start: Matrix = [1.0, 0, 0, 1, 80, 100]

func near(a, b: float64): bool =
  abs(a - b) <= 1e-9 * max(1.0, abs(b))

proc check(pen: Option[TextPoint], x, y: float64) =
  doAssert pen.isSome, "no place, expected " & $x & ", " & $y
  doAssert near(pen.get.x, x) and near(pen.get.y, y),
    $pen.get & ", expected " & $x & ", " & $y

proc started(matrix = Start): TextPlace =
  result = TextPlace()
  result.begin()
  result.setMatrix(matrix)

proc pen(t: var TextPlace, params: TextParams): Option[TextPoint] =
  t.place(params, IdentityMatrix)

proc show(
    t: var TextPlace, params: TextParams, width = Courier, space = false
): Option[TextPoint] {.discardable.} =
  ## Shows one glyph in horizontal writing and gives the pen it had.
  result = t.pen(params)
  t.advance(params, width, isWordSpace = space, vertical = false)

block freshState:
  let params = TextParams()
  doAssert params.scale == 1
  doAssert [
    params.charSpacing, params.wordSpacing, params.leading, params.rise, params.size
  ] == [0.0, 0, 0, 0, 0]
  doAssert params.mode == 0
  var t = TextPlace()
  doAssert not t.isOpen and not t.isLost
  check(t.pen(params), 0, 0)

block allParameters:
  let params = TextParams(scale: 0.5, size: 20, charSpacing: 1, rise: 5)
  var t = started()
  check(t.show(params), 80, 105)
  check(t.show(params), 86.5, 105)

block arrayNumbers:
  let params = TextParams(size: 20)
  for number in [0.0, 0.5, -0.5, 100, -500, 1000, -1000, 5000]:
    var t = started()
    check(t.show(params), 80, 100)
    t.adjust(params, number, vertical = false)
    check(t.show(params), 92 - 0.02 * number, 100)

block arrayNumberScaled:
  # The scale squeezes the number as it does the glyphs. The spacing takes no part.
  let params = TextParams(size: 20, scale: 0.5, charSpacing: 3, wordSpacing: 7)
  var t = started()
  t.adjust(params, 100, vertical = false)
  check(t.pen(params), 79, 100)

block wordSpacing:
  let params = TextParams(size: 20, wordSpacing: 10)
  for (oneByte, x) in [(true, 114.0), (false, 104.0)]:
    var t = started()
    t.show(params)
    t.show(params, space = oneByte)
    check(t.show(params), x, 100)

block wordSpacingScaled:
  let params = TextParams(size: 20, scale: 0.5, charSpacing: 2, wordSpacing: 10)
  var t = started()
  t.show(params, space = true)
  check(t.pen(params), 92, 100)

block savedParameters:
  # q and Q save the parameters alone.
  let outside = TextParams(size: 20)
  var inside = outside
  inside.charSpacing = 10
  var t = started()
  check(t.show(inside), 80, 100)
  check(t.show(outside), 102, 100)
  check(t.show(outside), 114, 100)

block oddSizes:
  for (size, scale, x) in [
    (0.0, 1.0, 80.0), (-20.0, 1.0, 68.0), (20.0, 0.0, 80.0), (20.0, -1.0, 68.0)
  ]:
    let params = TextParams(size: size, scale: scale)
    var t = started()
    check(t.show(params), 80, 100)
    check(t.show(params), x, 100)
    doAssert t.shape(params, IdentityMatrix).isSome

block modes:
  for mode in 0 .. 7:
    let params = TextParams(size: 20, mode: mode)
    var t = started()
    t.show(params)
    check(t.pen(params), 92, 100)

block secondBegin:
  let params = TextParams(size: 20)
  var t = started()
  t.show(params)
  t.begin()
  t.moveLine(20, 40)
  check(t.pen(params), 20, 40)

block outsideTextObject:
  let params = TextParams(size: 20)
  var t = TextPlace()
  check(t.show(params), 0, 0)
  check(t.show(params), 12, 0)
  t.begin()
  doAssert t.isOpen
  t.setMatrix(Start)
  t.show(params)
  t.finish()
  doAssert not t.isOpen
  check(t.show(params), 92, 100)
  t.moveLine(1, 2)
  check(t.pen(params), 81, 102)

block lineStarts:
  # Td, TD and T* count from the start of the line, in the units of the line matrix.
  var params = TextParams(size: 20)
  var t = started([2.0, 0, 0, 3, 80, 100])
  t.show(params)
  t.moveLine(5, -10) # Td
  check(t.show(params), 90, 70)
  params.leading = 4 # 1 -4 TD
  t.moveLine(1, -4)
  check(t.show(params), 92, 58)
  t.nextLine(params) # T*
  check(t.show(params), 92, 46)
  t.setMatrix(Start) # Tm forgets the line before it.
  t.nextLine(params)
  check(t.pen(params), 80, 96)

block turnedText:
  # The text runs up the page, the rise goes to the left, and the page doubles all.
  let
    params = TextParams(size: 20, rise: 5, scale: 0.5)
    page: Matrix = [2.0, 0, 0, 2, 7, 9]
  var t = started([0.0, 1, -1, 0, 80, 100])
  check(t.place(params, page), 157, 209)
  t.advance(params, Courier, isWordSpace = false, vertical = false)
  check(t.place(params, page), 157, 221)
  t.adjust(params, -1000, vertical = false)
  check(t.place(params, page), 157, 241)
  let shape = t.shape(params, page).get
  doAssert shape.linear == [0.0, 20, -40, 0]
  doAssert shape.right == TextPoint(x: 0, y: 40)

block flatText:
  let shape = started().shape(TextParams(size: 20, scale: 0), IdentityMatrix).get
  doAssert shape.linear == [0.0, 0, 0, 20]
  doAssert shape.right == TextPoint(x: 20, y: 0)

block verticalWriting:
  for scale in [1.0, 0.5, 2.0]:
    let params = TextParams(size: 20, scale: scale, rise: 3)
    var t = started()
    check(t.pen(params), 80, 103)
    t.advance(params, Down, isWordSpace = false, vertical = true)
    check(t.pen(params), 80, 83)
    t.adjust(params, 250, vertical = true)
    check(t.pen(params), 80, 78)

block verticalSpacing:
  let params = TextParams(size: 20, scale: 0.5, charSpacing: 2, wordSpacing: 10)
  var t = started()
  t.advance(params, Down, isWordSpace = false, vertical = true)
  check(t.pen(params), 80, 82)
  t.advance(params, Down, isWordSpace = true, vertical = true)
  check(t.pen(params), 80, 74)

block hugeNumbers:
  let params = TextParams(size: 20)
  var t = started()
  t.show(params)
  t.adjust(params, 9_999_999_999.0, vertical = false)
  check(t.pen(params), 92 - 0.02 * 9_999_999_999.0, 100)
  t = started()
  t.show(params)
  t.adjust(params, 1e44, vertical = false)
  doAssert t.isLost
  doAssert t.show(params).isNone
  doAssert t.show(params).isNone

block lostUntilSetAnew:
  # The way back cancels the number but not what it swallowed: the pen would be at 0.
  let params = TextParams(size: 20, leading: 10)
  var lost = started()
  lost.adjust(params, 1e44, vertical = false)
  lost.adjust(params, -1e44, vertical = false)
  doAssert lost.pen(params).isNone
  var t = lost
  t.finish()
  doAssert t.pen(params).isNone
  t = lost
  t.moveLine(1, 2)
  check(t.pen(params), 81, 102)
  t = lost
  t.nextLine(params)
  check(t.pen(params), 80, 90)
  t = lost
  t.setMatrix(Start)
  check(t.pen(params), 80, 100)
  t = lost
  t.begin()
  check(t.pen(params), 0, 0)

block lostLine:
  let params = TextParams(size: 20)
  var t = started()
  t.moveLine(0, 1e44)
  doAssert t.pen(params).isNone
  t.moveLine(0, -1e44)
  doAssert t.pen(params).isNone
  t.setMatrix(Start)
  check(t.pen(params), 80, 100)

block lostByRise:
  # The text matrix is sound, the pen is not. The glyphs after it get no place either.
  var t = started()
  doAssert t.pen(TextParams(size: 20, rise: 1e39)).isNone
  doAssert t.pen(TextParams(size: 20)).isNone
  t.moveLine(0, 0)
  check(t.pen(TextParams(size: 20)), 80, 100)

block lostOnPage:
  let params = TextParams(size: 20)
  for page in [[1e38, 0.0, 0, 1, 0, 0], [1.0, 0, 0, 1e38, 0, 0]]:
    var t = started()
    doAssert t.place(params, page).isNone
    doAssert t.pen(params).isNone

block lostBeforePage:
  # A page matrix that shrinks does not make a pen out of reach good again.
  for matrix in [[1.0, 0, 1, 0, 0, 0], [1.0, 0, 0, 1, 0, 0]]:
    var t = started(matrix)
    let page: Matrix = [1e-30, 0, 0, 1e-30, 0, 0]
    doAssert t.place(TextParams(size: 20, rise: 1e39), page).isNone

block lostMatrix:
  let params = TextParams(size: 20)
  for bad in [NaN, Inf, -Inf, 1e39, -1e39]:
    for part in 4 .. 5:
      var matrix = Start
      matrix[part] = bad
      var t = started(matrix)
      doAssert t.isLost and t.pen(params).isNone
      t.moveLine(-bad, -bad)
      doAssert t.pen(params).isNone

block shapeTooLarge:
  # The first glyph has a place. What does not fit a float32 is no shape.
  let params = TextParams(size: 20)
  for part in 0 .. 3:
    var matrix = Start
    matrix[part] = 1e38
    var t = started(matrix)
    check(t.pen(params), 80, 100)
    doAssert t.shape(params, IdentityMatrix).isNone
  # Without the scale, the direction is the larger of the two.
  let narrow = TextParams(size: 20, scale: 0.01)
  doAssert started([1e38, 0.0, 0, 1, 80, 100]).shape(narrow, IdentityMatrix).isNone
