## Works out where each glyph of a page's text goes, from the values that the text
## operators set. All numbers are float64 and none is rounded.
##
## `TextParams` belongs to the graphics state, so `q` and `Q` save it and put it back.
## Start it as `TextParams()`: a `var` without a value has the scale 0.
## `TextPlace` does not: keep one for each page and each form, and start it as `TextPlace()`.
## For each code of a string, ask `place` for its pen, then call `advance`.

import std/[fenv, options]
import ../geometry

type
  TextParams* = object ## The text parameters of the graphics state.
    charSpacing*: float64 ## Tc.
    wordSpacing*: float64 ## Tw.
    scale*: float64 = 1 ## Horizontal scale, the operand of Tz divided by 100.
    leading*: float64 ## TL.
    rise*: float64 ## Ts.
    size*: float64 ## The font size of Tf. It may be zero or negative.
    mode*: range[0 .. 7] ## Tr. It changes no place.

  TextPoint* = object ## A point or a direction.
    x*, y*: float64

  Frame = object
    matrix: Matrix = IdentityMatrix
    lost: bool ## The origin went past what can be placed, so digits of it are gone.

  TextPlace* = object
    ## Where a page's text stands. `TextPlace()` has both matrices at the identity.
    text, line: Frame
    open: bool

  TextShape* = object ## What the glyphs of a run share.
    linear*: array[4, float64]
      ## The linear part of the transform from em units to page points, in PDF order.
    right*: TextPoint
      ## One em along the x axis of the text on the page, without the horizontal scale, so
      ## that text squeezed flat still has a direction. Zero when the size is.

func fits(values: varargs[float64]): bool =
  ## Whether each value is a number that the float32 of a drawing list can hold.
  const Largest = float64(maximumPositiveValue(float32))
  result = true
  for value in values:
    # Written so that NaN does not fit.
    if not (abs(value) <= Largest):
      result = false

func applied(m: Matrix, x, y: float64): TextPoint {.inline.} =
  TextPoint(x: m[0] * x + m[2] * y + m[4], y: m[1] * x + m[3] * y + m[5])

func initFrame(matrix: Matrix): Frame =
  Frame(matrix: matrix, lost: not fits(matrix[4], matrix[5]))

proc translate(frame: var Frame, dx, dy: float64) =
  ## Moves the origin by a distance in the frame's own units. A lost frame stays lost:
  ## moving back does not bring back the digits.
  let origin = frame.matrix.applied(dx, dy)
  frame.matrix[4] = origin.x
  frame.matrix[5] = origin.y
  if not fits(origin.x, origin.y):
    frame.lost = true

func isOpen*(t: TextPlace): bool {.inline.} =
  ## Whether a BT waits for its ET. Text shown outside is placed all the same.
  t.open

func isLost*(t: TextPlace): bool {.inline.} =
  ## Whether the text has gone where no glyph can be placed. See `place`.
  t.text.lost

# Where a line starts

proc setMatrix*(t: var TextPlace, matrix: Matrix) =
  ## Sets the text matrix and the line matrix, as Tm does.
  t.line = initFrame(matrix)
  t.text = t.line

proc begin*(t: var TextPlace) =
  ## Opens a text object, as BT does: both matrices become the identity, also when a text
  ## object is open already.
  t.setMatrix(IdentityMatrix)
  t.open = true

proc finish*(t: var TextPlace) =
  ## Closes the text object, as ET does. The matrices stay as they are.
  t.open = false

proc moveLine*(t: var TextPlace, dx, dy: float64) =
  ## Starts a line at a distance from the start of the current one, as Td does. For TD, set
  ## `leading` to `-dy` first.
  t.line.translate(dx, dy)
  t.text = t.line

proc nextLine*(t: var TextPlace, params: TextParams) =
  ## Starts the line below, as T* does.
  t.moveLine(0, -params.leading)

# Along the line

proc place*(t: var TextPlace, params: TextParams, page: Matrix): Option[TextPoint] =
  ## The pen of the next glyph in page points. `page` is the matrix from user space to the
  ## page. In vertical writing the glyph's own origin still has to be taken off.
  ##
  ## None when the pen, before or after `page`, is no finite number or past what a float32
  ## holds. The glyphs after it get none either, until `begin`, `setMatrix`, `moveLine` or
  ## `nextLine` sets the text matrix anew. A line that was itself moved out of reach is
  ## found again only by `begin` or `setMatrix`.
  let
    pen = t.text.matrix.applied(0, params.rise)
    onPage = page.applied(pen.x, pen.y)
  if not fits(pen.x, pen.y, onPage.x, onPage.y):
    t.text.lost = true
  result =
    if t.text.lost:
      none(TextPoint)
    else:
      some(onPage)

proc moveAlong(t: var TextPlace, params: TextParams, by: float64, vertical: bool) =
  if vertical:
    t.text.translate(0, by)
  else:
    t.text.translate(params.scale * by, 0)

proc advance*(
    t: var TextPlace, params: TextParams, width: float64, isWordSpace, vertical: bool
) =
  ## Moves past a glyph. `width` is its advance in em along the line, which is negative for
  ## vertical writing that runs down. `isWordSpace` is true only for the code that is the
  ## single byte 32, never for a longer code of that value.
  var by = params.size * width + params.charSpacing
  if isWordSpace:
    by += params.wordSpacing
  t.moveAlong(params, by, vertical)

proc adjust*(t: var TextPlace, params: TextParams, number: float64, vertical: bool) =
  ## Moves by a number of a TJ array, in thousandths of an em against the line's direction.
  t.moveAlong(params, -params.size * number / 1000, vertical)

func shape*(t: TextPlace, params: TextParams, page: Matrix): Option[TextShape] =
  ## The transform that the glyphs share until a matrix, the size or the scale changes.
  ## None when a part of it is no finite number or past what a float32 holds. The glyphs
  ## can have places all the same.
  let
    size = params.size
    m = page * t.text.matrix
    right = TextPoint(x: m[0] * size, y: m[1] * size)
    linear = [right.x * params.scale, right.y * params.scale, m[2] * size, m[3] * size]
  if fits(linear) and fits(right.x, right.y):
    result = some(TextShape(linear: linear, right: right))
