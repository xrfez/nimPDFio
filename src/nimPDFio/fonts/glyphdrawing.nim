## Draws the path of one glyph while its program runs, whichever kind of program that is, and
## bounds what a program can ask for.

import ../[geometry, limits]

const
  # What one glyph may hold. They bound the time and memory that a font can ask for.
  MaxPoints = 65536 ## As many as the outline of a TrueType glyph can have.
  MaxSteps = 1 shl 20 ## Numbers and operators. More than `MaxPoints` points need.
  MaxDepth* = 16
    ## Subroutines inside one another. The format allows 10, but fonts with more exist, and
    ## FreeType runs 16.
  MaxNumbers* = 48 ## On the stack. No program may have more.

type Drawing* = object ## What the program of a glyph and those of its parts share.
  path*: Path
  matrix*: Matrix ## From the units of the programs to em units.
  x*, y*: float64 ## The last point, in the units of the programs.
  startX, startY: float64 ## Where the next contour starts.
  isOpen: bool ## Whether the last contour can go on.
  incomplete*: bool ## Whether something was left out.
  pointsLeft: int = MaxPoints
  stepsLeft: int = MaxSteps

proc fail*(problem: string) {.noinline, noreturn.} =
  ## Stops a program with a `PdfSyntaxError`. Whoever runs the glyph keeps what it drew.
  raise syntaxError(0, "charstring with " & problem)

func countStep*(d: var Drawing) {.inline.} =
  ## Counts a number or operator. Fails when the glyph has had too many.
  if d.stepsLeft == 0:
    fail("too many steps")
  dec d.stepsLeft

func stepsTaken*(d: Drawing): int {.inline.} =
  ## The steps counted so far.
  MaxSteps - d.stepsLeft

func addSegment*(d: var Drawing, verb: PathVerb, points: openArray[Point]) =
  ## Adds a line or curve, given in em units, and opens a contour when none is open. Fails
  ## when the glyph has too many points or one cannot be placed. Leaves the last point alone.
  let needed = points.len + ord(not d.isOpen)
  if needed > d.pointsLeft:
    fail("too many points")
  for point in points:
    if not point.isFinite:
      fail("a point out of range")
  if not d.isOpen:
    let start = d.matrix.apply(d.startX, d.startY)
    if not start.isFinite:
      fail("a start out of range")
    d.path.verbs.add pvMove
    d.path.points.add start
    d.isOpen = true
  d.path.verbs.add verb
  d.path.points.add points
  d.pointsLeft -= needed

func closeContour*(d: var Drawing) =
  ## Ends the contour. Another one starts where this one did, unless `moveTo` comes first.
  if d.isOpen:
    d.path.verbs.add pvClose
    d.isOpen = false

func moveTo*(d: var Drawing, x, y: float64) =
  ## Ends the contour, and says where the next one starts.
  d.closeContour()
  d.x = x
  d.y = y
  d.startX = x
  d.startY = y

func lineBy*(d: var Drawing, dx, dy: float64) =
  ## Draws a line from the last point.
  d.addSegment(pvLine, [d.matrix.apply(d.x + dx, d.y + dy)])
  d.x += dx
  d.y += dy

func curveBy*(d: var Drawing, dx1, dy1, dx2, dy2, dx3, dy3: float64) =
  ## Draws a curve. Each distance is from the point before.
  let
    x1 = d.x + dx1
    y1 = d.y + dy1
    x2 = x1 + dx2
    y2 = y1 + dy2
    x3 = x2 + dx3
    y3 = y2 + dy3
  d.addSegment(
    pvCubic, [d.matrix.apply(x1, y1), d.matrix.apply(x2, y2), d.matrix.apply(x3, y3)]
  )
  d.x = x3
  d.y = y3

# What an operator draws with the numbers on the stack

func lines*(d: var Drawing, numbers: openArray[float64]) =
  ## Draws a line with each two numbers. One that is left over is not used.
  for i in 0 ..< numbers.len div 2:
    d.lineBy(numbers[2 * i], numbers[2 * i + 1])

func curves*(d: var Drawing, numbers: openArray[float64]) =
  ## Draws a curve with each six numbers. Those that are left over are not used.
  for i in 0 ..< numbers.len div 6:
    let at = 6 * i
    d.curveBy(
      numbers[at],
      numbers[at + 1],
      numbers[at + 2],
      numbers[at + 3],
      numbers[at + 4],
      numbers[at + 5],
    )

func alternatingLines*(
    d: var Drawing, numbers: openArray[float64], horizontalFirst: bool
) =
  ## Draws a line with each number, in turn horizontal and vertical.
  var horizontal = horizontalFirst
  for number in numbers:
    if horizontal:
      d.lineBy(number, 0)
    else:
      d.lineBy(0, number)
    horizontal = not horizontal

func turningCurves*(
    d: var Drawing, numbers: openArray[float64], horizontalFirst: bool
) =
  ## Draws a curve with each four numbers. They start horizontal and end vertical, or the
  ## other way round, in turn. One more number after them moves the last handle to the side.
  var at = 0
  var horizontal = horizontalFirst
  while at + 4 <= numbers.len:
    let
      along = numbers[at]
      dx = numbers[at + 1]
      dy = numbers[at + 2]
      last = numbers[at + 3]
      aside =
        if numbers.len - at == 5:
          numbers[at + 4]
        else:
          0.0
    if horizontal:
      d.curveBy(along, 0, dx, dy, aside, last)
    else:
      d.curveBy(0, along, dx, dy, last, aside)
    horizontal = not horizontal
    at += 4
