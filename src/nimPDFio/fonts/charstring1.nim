## Runs the programs of Type 1 glyphs, which the format calls Type 1 charstrings, to get
## their shapes.
##
## A program puts numbers on a stack, and an operator uses those that stand there. What the
## format does not foresee is taken as FreeType takes it. Where FreeType gives a glyph up,
## what was drawn is kept and `GlyphOutline.incomplete` is set: places count from the last
## point, so nothing after such an operator can be placed. Hints are passed over.
##
## A program can call PostScript procedures of the font. They are not run: the module knows
## what the usual ones do, and any other gives back the numbers it was called with. Those
## that mix the designs of a multiple master font are not known, and end the glyph.

import std/[math, options, tables]
import ../[geometry, limits]
import ./[encodings, glyphdrawing, outline, type1]

export GlyphOutline

const
  # The operators. Those of two bytes start with 12.
  OpHstem = 1
  OpVstem = 3
  OpVmoveto = 4
  OpRlineto = 5
  OpHlineto = 6
  OpVlineto = 7
  OpRrcurveto = 8
  OpClosepath = 9
  OpCallsubr = 10
  OpReturn = 11
  OpEscape = 12
  OpHsbw = 13
  OpEndchar = 14
  OpRmoveto = 21
  OpHmoveto = 22
  OpVhcurveto = 30
  OpHvcurveto = 31
  LastOperator = 31 ## The bytes above start a number.
  OpDotsection = OpEscape shl 8 ## An old hint.
  OpVstem3 = OpEscape shl 8 or 1
  OpHstem3 = OpEscape shl 8 or 2
  OpSeac = OpEscape shl 8 or 6
  OpSbw = OpEscape shl 8 or 7
  OpDiv = OpEscape shl 8 or 12
  OpCallothersubr = OpEscape shl 8 or 16
  OpPop = OpEscape shl 8 or 17
  OpSetcurrentpoint = OpEscape shl 8 or 33

  # The PostScript procedures that fonts have at fixed numbers.
  FlexEnd = 0
  FlexStart = 1
  FlexPoint = 2
  HintReplacement = 3 ## Gives back the number of the subroutine with the new hints.
  FlexPoints = 7 ## In a flex: one to measure from, then those of two curves.

type
  TokenKind = enum
    tkEnd
    tkNumber
    tkOperator

  Token = object
    kind: TokenKind
    number: float64
    operator: int

  Program = object ## The state of one glyph's program.
    isPart: bool ## Whether another glyph's program asked for this glyph.
    numbers: array[MaxNumbers, float64]
    count: int ## Of the numbers on the stack.
    aside: array[MaxNumbers, float64] ## What a PostScript procedure gives back.
    asideCount: int
    bearing: float64 ## Where the glyph's left edge stands.
    width: float64
    isFlex: bool ## Whether moves give the points of a flex.
    flexCount: int ## The points of the flex so far.
    handles: array[2, Point] ## Of the flex's next curve, in em units.
    depth: int ## Subroutines that are running.
    ended: bool

  Glyph = object ## What the program of a glyph and those of its parts share.
    drawing: Drawing
    programs: seq[string]
      ## Decrypted. A subroutine is in here once, however often it is called.
    subrs: Table[int, int] ## Where the subroutines are in `programs`.

func nextToken(program: string, pos: var int): Token =
  ## Reads a number or operator, and moves `pos` past it. A program that is cut inside one
  ## ends before it.
  result = Token(kind: tkEnd)
  if pos < program.len:
    let first = ord(program[pos])
    let size =
      case first
      of OpEscape, 247 .. 254: 2
      of 255: 5
      else: 1
    if pos + size <= program.len:
      let second =
        if size > 1:
          ord(program[pos + 1])
        else:
          0
      case first
      of OpEscape:
        result = Token(kind: tkOperator, operator: OpEscape shl 8 or second)
      of 0 .. OpEscape - 1, OpEscape + 1 .. LastOperator:
        result = Token(kind: tkOperator, operator: first)
      of 32 .. 246:
        result = Token(kind: tkNumber, number: float64(first - 139))
      of 247 .. 250:
        result =
          Token(kind: tkNumber, number: float64((first - 247) * 256 + second + 108))
      of 251 .. 254:
        result =
          Token(kind: tkNumber, number: float64(-(first - 251) * 256 - second - 108))
      else:
        var bits = 0'u32
        for i in 1 .. 4:
          bits = bits shl 8 or uint32(ord(program[pos + i]))
        result = Token(kind: tkNumber, number: float64(cast[int32](bits)))
      pos += size

# The stack

func need(p: Program, count: int) {.inline.} =
  if p.count < count:
    fail("too few numbers")

func push(p: var Program, value: float64) {.inline.} =
  if p.count == MaxNumbers:
    fail("too many numbers")
  p.numbers[p.count] = value
  inc p.count

func pop(p: var Program): float64 {.inline.} =
  p.need 1
  dec p.count
  result = p.numbers[p.count]

func popWhole(p: var Program): int =
  ## Takes a number that counts or chooses something.
  let value = p.pop
  if value != trunc(value) or value notin 0.0 .. float64(high(int32)):
    fail("a wrong count or index")
  result = int(value)

func divide(p: var Program) =
  ## What a division by 0 gives cannot be placed, so the glyph ends where it is drawn with.
  let b = p.pop
  let a = p.pop
  p.push a / b

# The PostScript procedures

func addFlexPoint(d: var Drawing, p: var Program) =
  ## Takes the last point into the flex. Each curve is drawn with its third point.
  if not p.isFlex:
    fail("a flex without a start")
  inc p.flexCount
  case p.flexCount
  of 2, 5:
    p.handles[0] = d.matrix.apply(d.x, d.y)
  of 3, 6:
    p.handles[1] = d.matrix.apply(d.x, d.y)
  of 4, FlexPoints:
    d.addSegment(pvCubic, [p.handles[0], p.handles[1], d.matrix.apply(d.x, d.y)])
  else:
    discard

func putAside(p: var Program, numbers: openArray[float64]) =
  ## Keeps numbers for `pop`, which takes the last one first.
  for i, number in numbers:
    p.aside[i] = number
  p.asideCount = numbers.len

func callProcedure(d: var Drawing, p: var Program) =
  ## Does what a PostScript procedure of the font does with its numbers.
  let procedure = p.popWhole
  let count = p.popWhole
  p.need count
  let expected =
    case procedure
    of FlexEnd: 3
    of FlexStart, FlexPoint: 0
    of HintReplacement: 1
    else: count
  if count != expected:
    fail("a wrong count of numbers for a procedure")
  p.count -= count
  case procedure
  of FlexEnd:
    if not p.isFlex or p.flexCount != FlexPoints:
      fail("a flex of other than 7 points")
    # The font's own numbers say where the last point is, and it is known here.
    p.putAside [d.y, d.x]
  of FlexStart:
    p.isFlex = true
    p.flexCount = 0
  of FlexPoint:
    d.addFlexPoint(p)
  of 12, 13:
    discard # Hints for the space between stems.
  of 14 .. 25, 27, 28:
    fail("a mix of designs")
  else:
    p.putAside p.numbers.toOpenArray(p.count, p.count + count - 1)

func popAside(p: var Program) =
  if p.asideCount == 0:
    fail("more pops than numbers put aside")
  dec p.asideCount
  p.push p.aside[p.asideCount]

# The operators that use up all numbers on the stack

func moveBy(d: var Drawing, dx, dy: float64, isFlex: bool) =
  ## Ends the contour, and says where the next one starts. In a flex it only moves.
  if isFlex:
    d.x += dx
    d.y += dy
  else:
    d.moveTo(d.x + dx, d.y + dy)

func setSize(d: var Drawing, p: var Program, bearingX, bearingY, width: float64) =
  ## Sets the width, and moves from the origin to the glyph's left edge. That is no start of
  ## a contour.
  p.width = width
  p.bearing += bearingX
  d.x += bearingX
  d.y += bearingY

func drawLinesAndCurves(d: var Drawing, p: Program, operator: int) =
  ## Draws with all numbers, though the format has only one line or curve for an operator.
  case operator
  of OpRlineto:
    p.need max(2, p.count + p.count mod 2) # An odd count lacks a number.
    d.lines(p.numbers.toOpenArray(0, p.count - 1))
  of OpHlineto, OpVlineto:
    p.need 1
    d.alternatingLines(p.numbers.toOpenArray(0, p.count - 1), operator == OpHlineto)
  of OpRrcurveto:
    p.need 6
    d.curves(p.numbers.toOpenArray(0, p.count - 1))
    if p.count mod 6 != 0:
      d.incomplete = true # The last numbers were not used.
  else: # OpHvcurveto, OpVhcurveto
    p.need 4
    # Groups of four, and one more after them. Of two or three more, two come before them.
    let more = p.count mod 4
    let first = if more >= 2: 2 else: 0
    let unused = ord(more == 3)
    d.turningCurves(
      p.numbers.toOpenArray(first, p.count - 1 - unused), operator == OpHvcurveto
    )
    if unused > 0:
      d.incomplete = true

func draw(d: var Drawing, p: var Program, operator: int) =
  case operator
  of OpRmoveto:
    let dy = p.pop
    let dx = p.pop
    d.moveBy(dx, dy, p.isFlex)
  of OpHmoveto:
    d.moveBy(p.pop, 0, p.isFlex)
  of OpVmoveto:
    d.moveBy(0, p.pop, p.isFlex)
  of OpRlineto, OpHlineto, OpVlineto, OpRrcurveto, OpHvcurveto, OpVhcurveto:
    d.drawLinesAndCurves(p, operator)
  of OpClosepath:
    d.closeContour()
  of OpHsbw:
    let width = p.pop
    let bearing = p.pop
    d.setSize(p, bearing, 0, width)
  of OpSbw:
    discard p.pop # How far the next glyph is up, which only vertical text uses.
    let width = p.pop
    let bearingY = p.pop
    let bearingX = p.pop
    d.setSize(p, bearingX, bearingY, width)
  of OpSetcurrentpoint:
    d.y = p.pop
    d.x = p.pop
    p.isFlex = false
  of OpHstem, OpVstem, OpHstem3, OpVstem3, OpDotsection:
    discard
  else:
    d.incomplete = true # An unknown one.
  p.count = 0

# Running a program

func runGlyph(g: var Glyph, f: Type1Font, p: var Program, glyph: int) {.raises: [].}
  ## Runs the program of a glyph.

func addPart(g: var Glyph, f: Type1Font, code, x, y: float64) =
  ## Draws the glyph that has the code in the standard encoding, with its origin at (x, y).
  ## A code without a name stands for .notdef.
  var glyph = 0
  var isThere = false
  if code in 0.0 .. 255.0 and code == trunc(code):
    let name = StandardEncoding.glyphName(byte(code))
    glyph = f.glyphOf(name.get(""))
    isThere = glyph > 0 or name.isNone
  if isThere:
    var part = Program(isPart: true)
    g.drawing.moveTo(x, y)
    g.runGlyph(f, part, glyph)
  else:
    g.drawing.incomplete = true

func addParts(g: var Glyph, f: Type1Font, p: var Program) =
  ## Ends the glyph with a letter and an accent on it. What was drawn before does not show.
  if p.isPart:
    fail("a part that has parts")
  let accent = p.pop
  let letter = p.pop
  let y = p.pop
  let x = p.pop
  let accentBearing = p.pop
  p.ended = true
  g.drawing.closeContour()
  if g.drawing.path.verbs.len > 0:
    g.drawing.path = Path()
    g.drawing.incomplete = true
  g.addPart(f, letter, 0, 0)
  g.addPart(f, accent, p.bearing + x - accentBearing, y)

func subrPlace(g: var Glyph, f: Type1Font, index: int): int =
  ## Returns where the subroutine is in `programs`. Decrypts it at the first call.
  result = g.subrs.getOrDefault(index, -1)
  if result < 0:
    g.programs.add f.subr(index)
    result = g.programs.high
    g.subrs[index] = result

func run(
  g: var Glyph, f: Type1Font, p: var Program, place: int
) {.raises: [PdfSyntaxError].}

func call(g: var Glyph, f: Type1Font, p: var Program) =
  ## Runs a subroutine. One without any bytes counts as missing: the font does not tell
  ## the two apart.
  let place = g.subrPlace(f, p.popWhole)
  if g.programs[place].len == 0:
    fail("a call of a missing subroutine")
  if p.depth == MaxDepth:
    fail("too many calls inside one another")
  inc p.depth
  g.run(f, p, place)
  dec p.depth

func run(g: var Glyph, f: Type1Font, p: var Program, place: int) =
  ## Runs a program or subroutine up to its end. Raises `PdfSyntaxError` when it cannot go on.
  var pos = 0
  var returned = false
  while not (returned or p.ended):
    g.drawing.countStep()
    let token = g.programs[place].nextToken(pos)
    case token.kind
    of tkEnd:
      returned = true
    of tkNumber:
      p.push token.number
    of tkOperator:
      if token.operator notin [OpPop, OpCallsubr, OpReturn]:
        p.asideCount = 0 # They are only there for the pops right after the procedure.
      case token.operator
      of OpCallsubr:
        g.call(f, p)
      of OpReturn:
        if p.depth == 0:
          fail("a return outside a subroutine")
        returned = true
      of OpEndchar:
        p.ended = true
      of OpDiv:
        p.divide()
      of OpCallothersubr:
        g.drawing.callProcedure(p)
      of OpPop:
        p.popAside()
      of OpSeac:
        g.addParts(f, p)
      else:
        g.drawing.draw(p, token.operator)

func runGlyph(g: var Glyph, f: Type1Font, p: var Program, glyph: int) =
  g.programs.add f.charstring(glyph)
  try:
    g.run(f, p, g.programs.high)
  except PdfSyntaxError:
    g.drawing.incomplete = true
  g.drawing.closeContour()

func outline*(f: Type1Font, glyph: Natural): GlyphOutline {.raises: [].} =
  ## Returns the shape and width of a glyph of a Type 1 font. A glyph the font does not have,
  ## or whose program is empty, gives an empty path and no advance.
  ##
  ## Contours are closed with a straight line, whether the program closes them or not. A
  ## glyph that is an accent on a letter is drawn as both. The width is that of the glyph's
  ## own program, through the font's whole matrix, so that a shift in it counts too.
  ##
  ## A damaged program is run up to the damage. The outline is then marked `incomplete`, as it
  ## is when an operator is unknown or leaves out numbers, an accent or its letter is missing,
  ## or something was drawn before them, which does not show. So is a glyph that passes a
  ## limit: 65536 points, 1048576 numbers and operators, 48 numbers on the stack, or
  ## subroutines nested 16 deep. A program that just stops, without the operator for its end,
  ## is not marked.
  var g = Glyph(drawing: Drawing(matrix: f.fontMatrix))
  var program = Program()
  g.runGlyph(f, program, glyph)
  if g.programs[0].len > 0: # Else a shift in the matrix would stand for the width.
    result.advance = f.fontMatrix.apply(program.width, 0).x
  if not (abs(result.advance) < Inf):
    result.advance = 0
    g.drawing.incomplete = true
  result.path = move(g.drawing.path)
  result.incomplete = g.drawing.incomplete
