## Runs the programs of CFF glyphs, which the format calls Type 2 charstrings, to get their
## shapes.
##
## A program puts numbers on a stack, and an operator uses those that stand there. Places
## count from the last point, so nothing after a damaged operator can be placed: a program
## stops there. A reserved operator is marked and skipped. A damaged glyph never raises:
## what was drawn is kept and `GlyphOutline.incomplete` is set. Hints are passed over.

import std/[algorithm, math, options]
import ../[geometry, limits]
import ./[cff, encodings, glyphdrawing, outline, sfntcmap]

export GlyphOutline

const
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
  ProgramCalls* = object ## What the program of a glyph needs beside itself.
    finished*: bool
      ## Whether the program ran to its end. If not, what it needs after that is not known.
    globals*, locals*: seq[int]
      ## The subroutines called, counted from 0 without the bias. One can come up again.
    parts*: seq[int]
      ## For an accent on a letter, the codes of both in the standard encoding, -1 for a
      ## number that is no code.
    steps*: int ## The numbers and operators run, which say how long it took.

  Program = object ## The state of one glyph's program.
    glyph: int ## Says which local subroutines the program calls.
    isPart: bool ## Whether another glyph's program asked for this glyph.
    isTraced: bool ## Whether to note `calls`, and to leave out the parts.
    calls: ProgramCalls
    numbers: array[MaxNumbers, float64]
    count: int ## Of the numbers on the stack.
    stored: array[MaxStored, float64]
    stems: int ## Each has a bit in the masks.
    widthPassed: bool ## Whether an operator came that can have the width before it.
    width: Option[float64] ## As the program has it: how far from the nominal width.
    depth: int ## Subroutines that are running.
    ended: bool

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

# The operators that draw. When there are too many numbers, those are used that FreeType
# uses, and the outline is marked.

func moveBy(d: var Drawing, p: var Program, operator: int) =
  ## Ends the contour, and says where the next one starts.
  let used = if operator == OpRmoveto: 2 else: 1
  if p.count > used + p.takeWidth(p.count > used):
    d.incomplete = true
  let dy = if operator == OpHmoveto: 0.0 else: p.pop
  let dx = if operator == OpVmoveto: 0.0 else: p.pop
  d.moveTo(d.x + dx, d.y + dy)

func linesAndCurves(d: var Drawing, p: var Program, operator: int) =
  ## Runs the operators whose numbers are all pairs of x and y.
  var used = 0
  case operator
  of OpRlineto:
    used = p.count div 2 * 2
    d.lines(p.numbers.toOpenArray(0, used - 1))
  of OpRrcurveto:
    used = p.count div 6 * 6
    d.curves(p.numbers.toOpenArray(0, used - 1))
  of OpRcurveline:
    p.need 2
    let line = (p.count - 2) div 6 * 6
    used = line + 2
    d.curves(p.numbers.toOpenArray(0, line - 1))
    d.lines(p.numbers.toOpenArray(line, used - 1))
  else: # OpRlinecurve
    p.need 6
    let curve = (p.count - 6) div 2 * 2
    used = curve + 6
    d.lines(p.numbers.toOpenArray(0, curve - 1))
    d.curves(p.numbers.toOpenArray(curve, used - 1))
  if used < p.count:
    d.incomplete = true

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
      d.curveBy(along, aside, dx, dy, last, 0)
    else:
      d.curveBy(aside, along, dx, dy, 0, last)
    aside = 0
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
    d.curveBy(n[0], 0, n[1], n[2], n[3], 0)
    d.curveBy(n[4], 0, n[5], -n[2], n[6], 0)
  of OpFlex:
    d.curves(n.toOpenArray(0, 11))
  of OpHflex1:
    d.curveBy(n[0], n[1], n[2], n[3], n[4], 0)
    d.curveBy(n[5], 0, n[6], n[7], n[8], -(n[1] + n[3] + n[7]))
  else:
    let dx = n[0] + n[2] + n[4] + n[6] + n[8]
    let dy = n[1] + n[3] + n[5] + n[7] + n[9]
    d.curves(n.toOpenArray(0, 5))
    # The last number goes along the longer way, and the other one leads back.
    if abs(dx) > abs(dy):
      d.curveBy(n[6], n[7], n[8], n[9], n[10], -dy)
    else:
      d.curveBy(n[6], n[7], n[8], n[9], -dx, n[10])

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

func partCode(value: float64): int =
  ## Returns -1 for a number that is no code.
  if value in 0.0 .. 255.0 and value == trunc(value):
    int(value)
  else:
    -1

func partGlyph*(f: CffFont, code: int): int =
  ## Finds the glyph that has the code in the standard encoding, by its name. Returns 0 when
  ## there is none, as for a code of -1.
  result = 0
  if code >= 0:
    result = f.glyphOf(StandardEncoding.glyphName(byte(code)).get(""))

func addPart(d: var Drawing, f: CffFont, code, x, y: float64) =
  ## Draws the glyph that has the code in the standard encoding, with its origin at (x, y).
  let glyph = f.partGlyph(partCode(code))
  if glyph > 0:
    var part = Program(glyph: glyph, isPart: true)
    d.moveTo(x, y)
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
    if p.isTraced:
      p.calls.parts = @[partCode(p.numbers[first + 2]), partCode(p.numbers[first + 3])]
    else:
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
  if p.isTraced:
    if isGlobal:
      p.calls.globals.add index
    else:
      p.calls.locals.add index
  if bytes.len > 0:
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
    d.alternatingLines(p.numbers.toOpenArray(0, p.count - 1), operator == OpHlineto)
  of OpHhcurveto, OpVvcurveto:
    d.straightCurves(p, operator == OpHhcurveto)
  of OpHvcurveto, OpVhcurveto:
    let first = d.firstOfFours(p)
    d.turningCurves(p.numbers.toOpenArray(first, p.count - 1), operator == OpHvcurveto)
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
    d.countStep()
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

func programCalls*(f: CffFont, glyph: Natural): ProgramCalls {.raises: [].} =
  ## Runs the program of a glyph as `outline` does, to find what it calls. The numbers of
  ## subroutines can be calculated, so that nothing less than running it finds them all.
  ##
  ## The program must be of type 2. What the parts of an accented glyph call is not told.
  var drawing = Drawing(matrix: f.fontMatrix(glyph))
  var program = Program(glyph: glyph, isTraced: true)
  var finished = false
  try:
    drawing.run(f, program, f.charstring(glyph))
    finished = true
  except PdfSyntaxError:
    discard
  result = move(program.calls)
  result.finished = finished
  result.steps = drawing.stepsTaken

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
