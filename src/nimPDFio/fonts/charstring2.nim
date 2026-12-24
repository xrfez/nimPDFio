## Runs the programs of CFF glyphs, which the format calls Type 2 charstrings, to get their
## shapes.
##
## A program puts numbers on a stack, and an operator uses those that stand there. Places
## count from the last point, so nothing after a damaged operator can be placed: a program
## stops there. A reserved operator is marked and skipped. A damaged glyph never raises:
## what was drawn is kept and `GlyphOutline.incomplete` is set. Hints are passed over.

import std/[algorithm, math, options]
import ../[geometry, limits]
import ./[cff, encodings, outline, sfntcmap]

export GlyphOutline

const
  # What one outline may hold. They bound the time and memory that a font can ask for.
  MaxPoints = 65536 ## As many as the outline of a TrueType glyph can have.
  MaxSteps = 1 shl 20 ## Numbers and operators. More than `MaxPoints` points need.
  MaxDepth = 16
    ## Subroutines inside one another. The format allows 10, but fonts with more exist, and
    ## FreeType runs 16.
  MaxNumbers = 48 ## On the stack. The format allows no more.
  MaxStored = 32 ## Numbers that a program can put aside.
  NumberLimit = 32768.0 ## No number is farther from 0. The format has no larger ones.

  # The operators. Those of two bytes start with 12.
  OpHstem = 1
  OpVstem = 3
  OpVmoveto = 4
  OpRlineto = 5
  OpHlineto = 6
  OpVlineto = 7
  OpRrcurveto = 8
  OpCallsubr = 10
  OpReturn = 11
  OpEscape = 12
  OpEndchar = 14
  OpHstemhm = 18
  OpHintmask = 19
  OpCntrmask = 20
  OpRmoveto = 21
  OpHmoveto = 22
  OpVstemhm = 23
  OpRcurveline = 24
  OpRlinecurve = 25
  OpVvcurveto = 26
  OpHhcurveto = 27
  ShortNumber = 28 ## Not an operator: a number of two bytes follows.
  OpCallgsubr = 29
  OpVhcurveto = 30
  OpHvcurveto = 31
  LastOperator = 31 ## The bytes above start a number.
  OpDotsection = OpEscape shl 8 ## An old hint.
  OpAnd = OpEscape shl 8 or 3
  OpOr = OpEscape shl 8 or 4
  OpNot = OpEscape shl 8 or 5
  OpAbs = OpEscape shl 8 or 9
  OpAdd = OpEscape shl 8 or 10
  OpSub = OpEscape shl 8 or 11
  OpDiv = OpEscape shl 8 or 12
  OpNeg = OpEscape shl 8 or 14
  OpEq = OpEscape shl 8 or 15
  OpDrop = OpEscape shl 8 or 18
  OpPut = OpEscape shl 8 or 20
  OpGet = OpEscape shl 8 or 21
  OpIfelse = OpEscape shl 8 or 22
  OpRandom = OpEscape shl 8 or 23
  OpMul = OpEscape shl 8 or 24
  OpSqrt = OpEscape shl 8 or 26
  OpDup = OpEscape shl 8 or 27
  OpExch = OpEscape shl 8 or 28
  OpIndex = OpEscape shl 8 or 29
  OpRoll = OpEscape shl 8 or 30
  OpHflex = OpEscape shl 8 or 34
  OpFlex = OpEscape shl 8 or 35
  OpHflex1 = OpEscape shl 8 or 36
  OpFlex1 = OpEscape shl 8 or 37

type
  Drawing = object ## What the program of a glyph and those of its parts share.
    path: Path
    matrix: Matrix ## From the units of the programs to em units.
    isOpen: bool ## Whether the last contour can go on.
    incomplete: bool
    pointsLeft: int = MaxPoints
    stepsLeft: int = MaxSteps

  Program = object ## The state of one glyph's program.
    glyph: int ## Says which local subroutines the program calls.
    isPart: bool ## Whether another glyph's program asked for this glyph.
    numbers: array[MaxNumbers, float64]
    count: int ## Of the numbers on the stack.
    stored: array[MaxStored, float64]
    x, y: float64 ## The last point.
    stems: int ## Each has a bit in the masks.
    widthPassed: bool ## Whether an operator came that can have the width before it.
    width: Option[float64] ## As the program has it: how far from the nominal width.
    depth: int ## Subroutines that are running.
    ended: bool

proc fail(problem: string) {.noinline, noreturn.} =
  ## Stops the program. `runGlyph` keeps what it drew.
  raise syntaxError(0, "charstring with " & problem)

# The stack

func need(p: Program, count: int) {.inline.} =
  if p.count < count:
    fail("too few numbers")

func push(p: var Program, value: float64) {.inline.} =
  if p.count == MaxNumbers:
    fail("too many numbers")
  if not (abs(value) <= NumberLimit):
    fail("a number out of range")
  p.numbers[p.count] = value
  inc p.count

func pop(p: var Program): float64 {.inline.} =
  p.need 1
  dec p.count
  result = p.numbers[p.count]

func popWhole(p: var Program): int =
  let value = p.pop
  if value != trunc(value):
    fail("a fraction for an index")
  result = int(value)

func truth(condition: bool): float64 =
  if condition: 1.0 else: 0.0

func takeWidth(p: var Program, isThere: bool): int =
  ## Reads the width, which is the first number before the first operator that can have it.
  ## Returns how many numbers it takes on the stack.
  result = 0
  if isThere and not p.widthPassed:
    p.width = some(p.numbers[0])
    result = 1
  p.widthPassed = true

# Drawing

func addSegment(d: var Drawing, p: Program, verb: PathVerb, points: openArray[Point]) =
  ## Adds a line or curve. The first one after a move starts a contour at the last point.
  let needed = points.len + ord(not d.isOpen)
  if needed > d.pointsLeft:
    fail("too many points")
  for point in points:
    if not point.isFinite:
      fail("a point out of range")
  if not d.isOpen:
    let start = d.matrix.apply(p.x, p.y)
    if not start.isFinite:
      fail("a start out of range")
    d.path.verbs.add pvMove
    d.path.points.add start
    d.isOpen = true
  d.path.verbs.add verb
  d.path.points.add points
  d.pointsLeft -= needed

func closeContour(d: var Drawing) =
  if d.isOpen:
    d.path.verbs.add pvClose
    d.isOpen = false

func lineBy(d: var Drawing, p: var Program, dx, dy: float64) =
  d.addSegment(p, pvLine, [d.matrix.apply(p.x + dx, p.y + dy)])
  p.x += dx
  p.y += dy

func curveBy(d: var Drawing, p: var Program, dx1, dy1, dx2, dy2, dx3, dy3: float64) =
  ## Draws a curve. Each distance is from the point before.
  let
    x1 = p.x + dx1
    y1 = p.y + dy1
    x2 = x1 + dx2
    y2 = y1 + dy2
    x3 = x2 + dx3
    y3 = y2 + dy3
  d.addSegment(
    p, pvCubic, [d.matrix.apply(x1, y1), d.matrix.apply(x2, y2), d.matrix.apply(x3, y3)]
  )
  p.x = x3
  p.y = y3

# The operators that draw. When there are too many numbers, those are used that FreeType
# uses, and the outline is marked.

func moveBy(d: var Drawing, p: var Program, operator: int) =
  ## Ends the contour, and says where the next one starts.
  let used = if operator == OpRmoveto: 2 else: 1
  if p.count > used + p.takeWidth(p.count > used):
    d.incomplete = true
  d.closeContour()
  if operator != OpHmoveto:
    p.y += p.pop
  if operator != OpVmoveto:
    p.x += p.pop

func lines(d: var Drawing, p: var Program, first, count: int) =
  ## Draws `count` lines with the numbers from `first` on.
  for i in 0 ..< count:
    d.lineBy(p, p.numbers[first + 2 * i], p.numbers[first + 2 * i + 1])

func curves(d: var Drawing, p: var Program, first, count: int) =
  ## Draws `count` curves with the numbers from `first` on.
  for i in 0 ..< count:
    let at = first + 6 * i
    d.curveBy(
      p,
      p.numbers[at],
      p.numbers[at + 1],
      p.numbers[at + 2],
      p.numbers[at + 3],
      p.numbers[at + 4],
      p.numbers[at + 5],
    )

func linesAndCurves(d: var Drawing, p: var Program, operator: int) =
  ## Runs the operators whose numbers are all pairs of x and y.
  var used = 0
  case operator
  of OpRlineto:
    d.lines(p, 0, p.count div 2)
    used = p.count div 2 * 2
  of OpRrcurveto:
    d.curves(p, 0, p.count div 6)
    used = p.count div 6 * 6
  of OpRcurveline:
    p.need 2
    let count = (p.count - 2) div 6
    d.curves(p, 0, count)
    d.lines(p, 6 * count, 1)
    used = 6 * count + 2
  else: # OpRlinecurve
    p.need 6
    let count = (p.count - 6) div 2
    d.lines(p, 0, count)
    d.curves(p, 2 * count, 1)
    used = 2 * count + 6
  if used < p.count:
    d.incomplete = true

func alternatingLines(d: var Drawing, p: var Program, horizontalFirst: bool) =
  var horizontal = horizontalFirst
  for i in 0 ..< p.count:
    if horizontal:
      d.lineBy(p, p.numbers[i], 0)
    else:
      d.lineBy(p, 0, p.numbers[i])
    horizontal = not horizontal

func firstOfFours(d: var Drawing, p: Program): int =
  ## Returns where the numbers of the four operators below start. They come in groups of
  ## four, and one more can stand at one end. Skipping two when the count mod 4 is 2 or 3
  ## keeps the read of the fourth number inside the stack.
  result = if p.count mod 4 >= 2: 2 else: 0
  if result > 0 or p.count < 4:
    d.incomplete = true

func straightCurves(d: var Drawing, p: var Program, horizontal: bool) =
  ## Draws curves that start and end in the same direction, either both horizontal or both
  ## vertical. One more number before them moves the first handle to the side.
  var at = d.firstOfFours(p)
  var aside = 0.0
  if (p.count - at) mod 4 == 1:
    aside = p.numbers[at]
    inc at
  while at < p.count:
    let
      along = p.numbers[at]
      dx = p.numbers[at + 1]
      dy = p.numbers[at + 2]
      last = p.numbers[at + 3]
    if horizontal:
      d.curveBy(p, along, aside, dx, dy, last, 0)
    else:
      d.curveBy(p, aside, along, dx, dy, 0, last)
    aside = 0
    at += 4

func turningCurves(d: var Drawing, p: var Program, horizontalFirst: bool) =
  ## Draws curves that start horizontal and end vertical, or the other way round, in turn.
  ## One more number after them moves the last handle to the side.
  var at = d.firstOfFours(p)
  var horizontal = horizontalFirst
  while at + 4 <= p.count:
    let
      along = p.numbers[at]
      dx = p.numbers[at + 1]
      dy = p.numbers[at + 2]
      last = p.numbers[at + 3]
      aside =
        if p.count - at == 5:
          p.numbers[at + 4]
        else:
          0.0
    if horizontal:
      d.curveBy(p, along, 0, dx, dy, aside, last)
    else:
      d.curveBy(p, 0, along, dx, dy, last, aside)
    horizontal = not horizontal
    at += 4

func flex(d: var Drawing, p: var Program, operator: int) =
  ## Draws two curves that a small size may show as one line. They are always drawn here.
  let (used, complete) =
    case operator
    of OpHflex:
      (7, 7)
    of OpFlex:
      (12, 13)
    # The last number is the size to draw a line at.
    of OpHflex1:
      (9, 9)
    else:
      (11, 11) # OpFlex1
  p.need used
  if p.count != complete:
    d.incomplete = true
  let n = p.numbers
  case operator
  of OpHflex:
    d.curveBy(p, n[0], 0, n[1], n[2], n[3], 0)
    d.curveBy(p, n[4], 0, n[5], -n[2], n[6], 0)
  of OpFlex:
    d.curves(p, 0, 2)
  of OpHflex1:
    d.curveBy(p, n[0], n[1], n[2], n[3], n[4], 0)
    d.curveBy(p, n[5], 0, n[6], n[7], n[8], -(n[1] + n[3] + n[7]))
  else:
    let dx = n[0] + n[2] + n[4] + n[6] + n[8]
    let dy = n[1] + n[3] + n[5] + n[7] + n[9]
    d.curves(p, 0, 1)
    # The last number goes along the longer way, and the other one leads back.
    if abs(dx) > abs(dy):
      d.curveBy(p, n[6], n[7], n[8], n[9], n[10], -dy)
    else:
      d.curveBy(p, n[6], n[7], n[8], n[9], -dx, n[10])

# The other operators

func countStems(d: var Drawing, p: var Program) =
  ## Passes over stem hints, which have two numbers each. Only their count matters.
  let isOdd = p.count mod 2 == 1
  if isOdd and p.takeWidth(true) == 0:
    d.incomplete = true
  p.widthPassed = true
  p.stems += p.count div 2

func calculate(p: var Program, operator: int) =
  ## Runs an operator that takes one or two numbers and leaves one.
  let b = p.pop
  case operator
  of OpNot:
    p.push truth(b == 0)
  of OpAbs:
    p.push abs(b)
  of OpNeg:
    p.push -b
  of OpSqrt:
    p.push sqrt(b) # That of a negative number is no number, and `push` refuses it.
  else:
    let a = p.pop
    case operator
    of OpAnd:
      p.push truth(a != 0 and b != 0)
    of OpOr:
      p.push truth(a != 0 or b != 0)
    of OpAdd:
      p.push a + b
    of OpSub:
      p.push a - b
    of OpDiv:
      p.push a / b # `push` also refuses what a division by 0 gives.
    of OpMul:
      p.push a * b
    else: # OpEq
      p.push truth(a == b)

func roll(p: var Program) =
  ## Turns the last numbers in a circle, toward the top for a positive distance.
  let distance = p.popWhole
  let count = p.popWhole
  if count < 0:
    fail("a negative count")
  p.need count
  if count > 0:
    p.numbers.rotateLeft(p.count - count ..< p.count, -distance)

func storedIndex(p: var Program): int =
  result = p.popWhole
  if result notin 0 ..< MaxStored:
    fail("a wrong index")

func arrange(p: var Program, operator: int) =
  ## Runs an operator that moves, copies or chooses numbers.
  case operator
  of OpDrop:
    discard p.pop
  of OpPut:
    let index = p.storedIndex
    p.stored[index] = p.pop
  of OpGet:
    p.push p.stored[p.storedIndex]
  of OpIfelse:
    p.need 4
    p.count -= 3
    if p.numbers[p.count + 1] > p.numbers[p.count + 2]:
      p.numbers[p.count - 1] = p.numbers[p.count]
  of OpRandom:
    p.push 0.5 # Any number up to 1 will do, and the same glyph always looks the same.
  of OpDup:
    p.need 1
    p.push p.numbers[p.count - 1]
  of OpExch:
    p.need 2
    swap p.numbers[p.count - 1], p.numbers[p.count - 2]
  of OpIndex:
    let back = max(p.popWhole, 0)
    p.need back + 1
    p.push p.numbers[p.count - 1 - back]
  else: # OpRoll
    p.roll()

func readNumber(data: string, bytes: Slice[int], pos: var int): float64 =
  ## Reads a number, with 16 bits after the point in the longest form, and moves `pos` past
  ## it. Raises `PdfSyntaxError` when the program ends inside it.
  let first = ord(data[pos])
  let inside = pos - bytes.a + 1
  case first
  of ShortNumber:
    result = float64(i16At(data, bytes, inside))
    pos += 3
  of 32 .. 246:
    result = float64(first - 139)
    inc pos
  of 247 .. 254:
    requireBytes(bytes, inside, 1)
    let second = ord(data[pos + 1])
    result =
      if first <= 250:
        float64((first - 247) * 256 + second + 108)
      else:
        float64(-(first - 251) * 256 - second - 108)
    pos += 2
  else: # 255
    result = float64(cast[int32](uint32(u32At(data, bytes, inside)))) / 65536
    pos += 5

func readOperator(data: string, bytes: Slice[int], pos: var int): int =
  result = ord(data[pos])
  inc pos
  if result == OpEscape:
    requireBytes(bytes, pos - bytes.a, 1)
    result = OpEscape shl 8 or ord(data[pos])
    inc pos

# Running a program

func runGlyph(d: var Drawing, f: CffFont, p: var Program) {.raises: [].}
  ## Runs the program of a glyph.

func addPart(d: var Drawing, f: CffFont, code, x, y: float64) =
  ## Draws the glyph that has the code in the standard encoding, with its origin at (x, y).
  var glyph = 0
  if code in 0.0 .. 255.0 and code == trunc(code):
    glyph = f.glyphOf(StandardEncoding.glyphName(byte(code)).get(""))
  if glyph > 0:
    var part = Program(glyph: glyph, isPart: true, x: x, y: y)
    d.runGlyph(f, part)
  else:
    d.incomplete = true

func endGlyph(d: var Drawing, f: CffFont, p: var Program) =
  ## Ends the glyph. Four numbers put an accent on a letter: the place of the accent, then
  ## the codes of the letter and of the accent.
  let count = p.count - p.takeWidth(p.count in [1, 5])
  d.closeContour()
  p.ended = true
  if count >= 4 and not p.isPart:
    let first = p.count - 4
    d.addPart(f, p.numbers[first + 3], p.numbers[first], p.numbers[first + 1])
    d.addPart(f, p.numbers[first + 2], 0, 0)
  if count notin [0, 4] or (count == 4 and p.isPart):
    d.incomplete = true

func run(
  d: var Drawing, f: CffFont, p: var Program, bytes: Slice[int]
) {.raises: [PdfSyntaxError].}

func call(d: var Drawing, f: CffFont, p: var Program, isGlobal: bool) =
  ## Runs a subroutine. Their numbers are shifted, so that the shortest ones are all used.
  ## An empty one returns at once. Running it would mark the outline incomplete.
  let count =
    if isGlobal:
      f.globalSubrCount
    else:
      f.localSubrCount(p.glyph)
  let bias =
    if count < 1240:
      107
    elif count < 33900:
      1131
    else:
      32768
  let index = p.popWhole + bias
  let bytes =
    if isGlobal:
      f.globalSubr(index)
    else:
      f.localSubr(p.glyph, index)
  # A place at 0 is missing or damaged. An empty subroutine is there and has no bytes:
  # do not run it, or the empty range marks the outline incomplete.
  if bytes.a == 0:
    fail("a call of a missing subroutine")
  elif bytes.len > 0:
    if p.depth == MaxDepth:
      fail("too many calls inside one another")
    inc p.depth
    d.run(f, p, bytes)
    dec p.depth

func draw(d: var Drawing, p: var Program, operator: int) =
  ## Runs an operator that uses up all numbers on the stack.
  case operator
  of OpRmoveto, OpHmoveto, OpVmoveto:
    d.moveBy(p, operator)
  of OpRlineto, OpRrcurveto, OpRcurveline, OpRlinecurve:
    d.linesAndCurves(p, operator)
  of OpHlineto, OpVlineto:
    d.alternatingLines(p, operator == OpHlineto)
  of OpHhcurveto, OpVvcurveto:
    d.straightCurves(p, operator == OpHhcurveto)
  of OpHvcurveto, OpVhcurveto:
    d.turningCurves(p, operator == OpHvcurveto)
  of OpHflex, OpFlex, OpHflex1, OpFlex1:
    d.flex(p, operator)
  of OpHstem, OpVstem, OpHstemhm, OpVstemhm, OpHintmask, OpCntrmask:
    d.countStems(p) # Before a mask, the operator for the last stems can be left out.
  of OpDotsection:
    discard
  else:
    d.incomplete = true # A reserved one.
  p.count = 0

func run(d: var Drawing, f: CffFont, p: var Program, bytes: Slice[int]) =
  ## Runs a program or subroutine up to its end. Raises `PdfSyntaxError` when it cannot go on.
  var pos = bytes.a
  var returned = false
  while not (returned or p.ended):
    if d.stepsLeft == 0:
      fail("too many steps")
    dec d.stepsLeft
    if pos > bytes.b:
      # Other readers let a program end like this, but it can also have been cut off.
      d.incomplete = true
      returned = true
    elif ord(f.data[pos]) > LastOperator or ord(f.data[pos]) == ShortNumber:
      p.push readNumber(f.data, bytes, pos)
    else:
      let operator = readOperator(f.data, bytes, pos)
      case operator
      of OpCallsubr, OpCallgsubr:
        d.call(f, p, operator == OpCallgsubr)
      of OpReturn:
        if p.depth == 0:
          fail("a return outside a subroutine")
        returned = true
      of OpEndchar:
        d.endGlyph(f, p)
      of OpNot, OpAbs, OpNeg, OpSqrt, OpAnd, OpOr, OpAdd, OpSub, OpDiv, OpMul, OpEq:
        p.calculate(operator)
      of OpDrop, OpPut, OpGet, OpIfelse, OpRandom, OpDup, OpExch, OpIndex, OpRoll:
        p.arrange(operator)
      else:
        d.draw(p, operator)
        if operator in [OpHintmask, OpCntrmask]:
          pos += (p.stems + 7) div 8 # The mask.

func runGlyph(d: var Drawing, f: CffFont, p: var Program) =
  try:
    d.run(f, p, f.charstring(p.glyph))
  except PdfSyntaxError:
    d.incomplete = true
  d.closeContour()

func outline*(f: CffFont, glyph: Natural): GlyphOutline {.raises: [].} =
  ## Returns the shape and width of a glyph of a CFF font. A glyph the font does not have
  ## gives an empty path.
  ##
  ## Contours are closed with a straight line, as the format has it. A glyph that is an accent
  ## on a letter is drawn as both. The width is that of the glyph's program, or the default
  ## one of its group when the program has none.
  ##
  ## A damaged program is run up to the damage. The outline is then marked `incomplete`, as it
  ## is when an operator has more numbers than it uses, a program does not end as it must, or
  ## an accent or its letter is missing. So is a glyph that passes a limit: 65536 points,
  ## 1048576 numbers and operators, or subroutines nested 16 deep. An empty subroutine returns
  ## at once and is not marked; a missing one, or one whose place is damaged, stops the
  ## program. The advance is 0 when damage hides what the width is based on. Programs of type
  ## 1, which a few old fonts have, are not read: they give an empty, incomplete outline.
  if glyph < f.glyphCount:
    if f.charstringType == 2:
      var drawing = Drawing(matrix: f.fontMatrix(glyph))
      var program = Program(glyph: glyph)
      drawing.runGlyph(f, program)
      let widths = f.widths(glyph)
      if widths.isSome:
        let width =
          if program.width.isSome:
            widths.get.nominal + program.width.get
          else:
            widths.get.default
        result.advance = float32(width * drawing.matrix[0])
      if widths.isNone or not (abs(result.advance) < Inf):
        result.advance = 0
        drawing.incomplete = true
      result.path = move(drawing.path)
      result.incomplete = drawing.incomplete
    else:
      result.incomplete = true
