## Runs the calculator programs of PDF functions of type 4, a small part of PostScript.
##
## A program is read once into a flat list of steps. Its conditionals become jumps forward,
## so a program always ends.

import std/[algorithm, math]
import ../[lexer, limits, objects]

const
  MaxCalculatorLength* = 32_768
    ## Maximum operators and numbers in the programs of a function.
  MaxCalculatorStack* = 100 ## Maximum values on the stack.
  MaxCalculatorWork* = 100_000
    ## Maximum work in one run: a step counts as one, and `roll` as one more for each value.
  White = {'\0', '\t', '\v', '\n', '\f', '\r', ' '}
  LineEnds = {'\r', '\n'}

type
  Operator = enum
    opPush = "(push)"
    opJump = "(jump)"
    opJumpUnless = "(jump unless)"
    opAbs = "abs"
    opNeg = "neg"
    opCeiling = "ceiling"
    opFloor = "floor"
    opRound = "round"
    opTruncate = "truncate"
    opSqrt = "sqrt"
    opSin = "sin"
    opCos = "cos"
    opLn = "ln"
    opLog = "log"
    opCvr = "cvr"
    opCvi = "cvi"
    opAdd = "add"
    opSub = "sub"
    opMul = "mul"
    opDiv = "div"
    opAtan = "atan"
    opExp = "exp"
    opIdiv = "idiv"
    opMod = "mod"
    opBitshift = "bitshift"
    opAnd = "and"
    opOr = "or"
    opXor = "xor"
    opNot = "not"
    opEq = "eq"
    opNe = "ne"
    opGt = "gt"
    opGe = "ge"
    opLt = "lt"
    opLe = "le"
    opPop = "pop"
    opExch = "exch"
    opDup = "dup"
    opCopy = "copy"
    opIndex = "index"
    opRoll = "roll"

  ValueKind = enum
    vkInt
    vkReal
    vkBool

  Value = object
    kind: ValueKind
    num: float64 # Holds a 32-bit integer exactly; true is 1.

  Step = object
    op: Operator
    value: Value # What opPush pushes.
    target: int # The step a jump leads to.
    offset: int # Where the program says so.

  Calculator* = object ## A program read by `parseCalculator`.
    steps: seq[Step]

  Stack = object
    values: array[MaxCalculatorStack, Value]
    len: int
    offset: int # The place of the running step, for errors.
    work: int

func toValue(x: bool): Value {.inline.} =
  Value(kind: vkBool, num: float64(ord(x)))

func fitsInt(x: float64): bool {.inline.} =
  x >= float64(low(int32)) and x <= float64(high(int32))

func toIntValue(x: float64): Value {.inline.} =
  # PostScript turns an integer past 32 bits into a real.
  Value(kind: if fitsInt(x): vkInt else: vkReal, num: x)

# Reading a program

func skipTrivia(source: openArray[byte], pos: var int) =
  var inComment = false
  while pos < source.len and
      (inComment or char(source[pos]) in White or char(source[pos]) == '%'):
    let c = char(source[pos])
    if c == '%':
      inComment = true
    elif c in LineEnds:
      inComment = false
    inc pos

proc add(c: var Calculator, step: Step, maxLength: int) =
  if c.steps.len >= maxLength:
    raise limitError("maxCalculatorLength")
  c.steps.add step

proc namedStep(word: string, offset: int): Step =
  case word
  of "true":
    result = Step(op: opPush, value: toValue(true), offset: offset)
  of "false":
    result = Step(op: opPush, value: toValue(false), offset: offset)
  else:
    for op in opAbs .. opRoll:
      if $op == word:
        return Step(op: op, offset: offset)
    raise syntaxError(offset, "unknown operator in a PDF calculator function")

proc readStep(source: openArray[byte], pos: var int, limits: PdfLimits): Step =
  let token = nextToken(source, pos, limits)
  case token.kind
  of tkInteger:
    result =
      Step(op: opPush, value: toIntValue(float64(token.intVal)), offset: token.offset)
  of tkReal:
    result = Step(
      op: opPush, value: Value(kind: vkReal, num: token.realVal), offset: token.offset
    )
  of tkKeyword:
    result = namedStep(token.text, token.offset)
  else:
    raise syntaxError(token.offset, "unexpected token in a PDF calculator function")

proc expectWord(
    source: openArray[byte], pos: var int, limits: PdfLimits, word: string
) =
  let token = nextToken(source, pos, limits)
  if token.kind != tkKeyword or token.text != word:
    raise
      syntaxError(token.offset, "expected " & word & " in a PDF calculator function")

proc parseProcedure(
  c: var Calculator,
  source: openArray[byte],
  pos: var int,
  limits: PdfLimits,
  maxLength, depth: int,
) {.raises: [PdfError].}

proc parseConditional(
    c: var Calculator,
    source: openArray[byte],
    pos: var int,
    limits: PdfLimits,
    maxLength, depth: int,
) =
  # `{a} if` becomes: unless, jump past a; a.
  # `{a} {b} ifelse` becomes: unless, jump to b; a; jump past b; b.
  let test = c.steps.len
  c.add(Step(op: opJumpUnless, offset: pos), maxLength)
  c.parseProcedure(source, pos, limits, maxLength, depth)
  skipTrivia(source, pos)
  if pos < source.len and char(source[pos]) == '{':
    let skip = c.steps.len
    c.add(Step(op: opJump, offset: pos), maxLength)
    c.steps[test].target = c.steps.len
    c.parseProcedure(source, pos, limits, maxLength, depth)
    expectWord(source, pos, limits, "ifelse")
    c.steps[skip].target = c.steps.len
  else:
    expectWord(source, pos, limits, "if")
    c.steps[test].target = c.steps.len

proc parseProcedure(
    c: var Calculator,
    source: openArray[byte],
    pos: var int,
    limits: PdfLimits,
    maxLength, depth: int,
) =
  # Reads from an opening brace past the closing one.
  if depth > min(limits.maxDepth, MaxPdfDepth):
    raise limitError("maxDepth")
  inc pos
  var closed = false
  while not closed:
    skipTrivia(source, pos)
    if pos == source.len:
      raise syntaxError(pos, "unterminated PDF calculator function")
    case char(source[pos])
    of '}':
      closed = true
      inc pos
    of '{':
      c.parseConditional(source, pos, limits, maxLength, depth + 1)
    else:
      c.add(readStep(source, pos, limits), maxLength)

proc parseCalculator*(
    source: openArray[byte], maxLength: Natural, limits = PdfLimits()
): Calculator =
  ## Reads a program of at most `maxLength` operators and numbers.
  ##
  ## Raises `PdfSyntaxError` for a malformed program, and `PdfLimitError` past `maxLength` or
  ## when braces nest deeper than `limits.maxDepth`.
  result = Calculator()
  var pos = 0
  skipTrivia(source, pos)
  if pos == source.len or char(source[pos]) != '{':
    raise syntaxError(pos, "PDF calculator function lacks its opening brace")
  result.parseProcedure(source, pos, limits, maxLength, 1)
  skipTrivia(source, pos)
  if pos < source.len:
    raise syntaxError(pos, "data after the end of a PDF calculator function")

func len*(c: Calculator): int {.inline.} =
  ## Returns how many of the allowed operators and numbers the program takes up.
  c.steps.len

# The stack

proc fail(s: Stack, message: string) {.noinline, noreturn.} =
  raise syntaxError(s.offset, message & " in a PDF calculator function")

proc push(s: var Stack, value: Value) =
  if s.len == MaxCalculatorStack:
    raise limitError("maxCalculatorStack")
  s.values[s.len] = value
  inc s.len

proc pushReal(s: var Stack, x: float64) =
  # Division by zero, overflow and roots of negative numbers all end here.
  if not (abs(x) < Inf):
    s.fail("result is not a finite number")
  s.push Value(kind: vkReal, num: x)

proc pop(s: var Stack): Value =
  if s.len == 0:
    s.fail("stack is empty")
  dec s.len
  result = s.values[s.len]

proc popNumber(s: var Stack): Value =
  result = s.pop()
  if result.kind == vkBool:
    s.fail("expected a number")

proc popInt(s: var Stack): int =
  let value = s.pop()
  if value.kind != vkInt:
    s.fail("expected an integer")
  result = int(value.num)

proc popBool(s: var Stack): bool =
  let value = s.pop()
  if value.kind != vkBool:
    s.fail("expected a boolean")
  result = value.num != 0

proc popCount(s: var Stack): int =
  # A number of values that must lie on the stack below it.
  result = s.popInt()
  if result < 0 or result > s.len:
    s.fail("count does not fit the stack")

# Operators

func roundedHalfUp(x: float64): float64 =
  result = floor(x)
  if x - result >= 0.5:
    result += 1

proc applyRounding(s: var Stack, op: Operator) =
  # An integer stays one.
  let a = s.popNumber()
  var x = a.num
  case op
  of opAbs:
    x = abs(x)
  of opNeg:
    x = -x
  of opCeiling:
    x = ceil(x)
  of opFloor:
    x = floor(x)
  of opRound:
    x = roundedHalfUp(x)
  else:
    x = trunc(x)
  s.push(
    if a.kind == vkInt:
      toIntValue(x)
    else:
      Value(kind: vkReal, num: x)
  )

proc applyUnaryReal(s: var Stack, op: Operator) =
  let x = s.popNumber().num
  case op
  of opSqrt:
    s.pushReal sqrt(x)
  of opSin:
    s.pushReal sin(degToRad(x mod 360))
  of opCos:
    s.pushReal cos(degToRad(x mod 360))
  of opLn:
    s.pushReal ln(x)
  of opLog:
    s.pushReal log10(x)
  else:
    s.pushReal x

proc applyCvi(s: var Stack) =
  let x = trunc(s.popNumber().num)
  if not fitsInt(x):
    s.fail("number does not fit an integer")
  s.push toIntValue(x)

proc applyArithmetic(s: var Stack, op: Operator) =
  let b = s.popNumber()
  let a = s.popNumber()
  var x = 0.0
  case op
  of opAdd:
    x = a.num + b.num
  of opSub:
    x = a.num - b.num
  else:
    x = a.num * b.num
  if a.kind == vkInt and b.kind == vkInt:
    s.push toIntValue(x)
  else:
    s.pushReal x

func degrees(num, den: float64): float64 =
  result = radToDeg(arctan2(num, den))
  if result < 0:
    result += 360

proc applyBinaryReal(s: var Stack, op: Operator) =
  let b = s.popNumber().num
  let a = s.popNumber().num
  case op
  of opDiv:
    s.pushReal a / b
  of opAtan:
    if a == 0 and b == 0:
      s.fail("angle of zero by zero")
    s.pushReal degrees(a, b)
  else:
    s.pushReal pow(a, b)

func shifted(x, by: int): int =
  # The bits shifted in are zero in both directions.
  let bits = cast[uint32](int32(x))
  var moved = 0'u32
  if by in 0 .. 31:
    moved = bits shl by
  elif by in -31 .. -1:
    moved = bits shr -by
  result = int(cast[int32](moved))

proc applyInteger(s: var Stack, op: Operator) =
  let b = s.popInt()
  let a = s.popInt()
  if op == opBitshift:
    s.push toIntValue(float64(shifted(a, b)))
  elif b == 0:
    s.fail("division by zero")
  elif op == opIdiv:
    s.push toIntValue(float64(a div b))
  else:
    s.push toIntValue(float64(a mod b))

proc applyNot(s: var Stack) =
  let a = s.pop()
  case a.kind
  of vkBool:
    s.push toValue(a.num == 0)
  of vkInt:
    s.push toIntValue(float64(not int(a.num)))
  of vkReal:
    s.fail("expected an integer or a boolean")

proc applyLogic(s: var Stack, op: Operator) =
  let b = s.pop()
  let a = s.pop()
  if a.kind != b.kind or a.kind == vkReal:
    s.fail("expected two integers or two booleans")
  var bits = 0
  case op
  of opAnd:
    bits = int(a.num) and int(b.num)
  of opOr:
    bits = int(a.num) or int(b.num)
  else:
    bits = int(a.num) xor int(b.num)
  s.push Value(kind: a.kind, num: float64(bits))

proc applyEquality(s: var Stack, op: Operator) =
  let b = s.pop()
  let a = s.pop()
  let equal = (a.kind == vkBool) == (b.kind == vkBool) and a.num == b.num
  s.push toValue(equal == (op == opEq))

proc applyOrder(s: var Stack, op: Operator) =
  let b = s.popNumber().num
  let a = s.popNumber().num
  case op
  of opGt:
    s.push toValue(a > b)
  of opGe:
    s.push toValue(a >= b)
  of opLt:
    s.push toValue(a < b)
  else:
    s.push toValue(a <= b)

proc applyCopy(s: var Stack) =
  let count = s.popCount()
  let first = s.len - count
  for i in first ..< first + count:
    s.push s.values[i]

proc applyRoll(s: var Stack) =
  let by = s.popInt()
  let count = s.popCount()
  s.work += count
  if count > 0:
    discard s.values.rotateLeft(s.len - count ..< s.len, -by)

proc applyIndex(s: var Stack) =
  let depth = s.popCount()
  if depth == s.len:
    s.fail("index is past the stack")
  s.push s.values[s.len - 1 - depth]

proc applyExch(s: var Stack) =
  let b = s.pop()
  let a = s.pop()
  s.push b
  s.push a

proc applyDup(s: var Stack) =
  let a = s.pop()
  s.push a
  s.push a

proc apply(s: var Stack, op: Operator) =
  case op
  of opPush, opJump, opJumpUnless:
    discard # Handled by `run`.
  of opAbs .. opTruncate:
    s.applyRounding(op)
  of opSqrt .. opCvr:
    s.applyUnaryReal(op)
  of opCvi:
    s.applyCvi()
  of opAdd .. opMul:
    s.applyArithmetic(op)
  of opDiv .. opExp:
    s.applyBinaryReal(op)
  of opIdiv .. opBitshift:
    s.applyInteger(op)
  of opAnd .. opXor:
    s.applyLogic(op)
  of opNot:
    s.applyNot()
  of opEq, opNe:
    s.applyEquality(op)
  of opGt .. opLe:
    s.applyOrder(op)
  of opPop:
    discard s.pop()
  of opExch:
    s.applyExch()
  of opDup:
    s.applyDup()
  of opCopy:
    s.applyCopy()
  of opIndex:
    s.applyIndex()
  of opRoll:
    s.applyRoll()

proc run*(c: Calculator, inputs: openArray[float64], outputs: var openArray[float64]) =
  ## Runs the program on `inputs`, which must be finite, and takes `outputs` from the top of the
  ## stack, the last one uppermost. The outputs are finite. Allocates nothing.
  ##
  ## Raises `PdfSyntaxError` for an operator without a result, such as a division by zero, and
  ## for missing or wrong operands. Raises `PdfLimitError` past `MaxCalculatorStack` or
  ## `MaxCalculatorWork`.
  var stack = Stack()
  for x in inputs:
    stack.pushReal x
  var at = 0
  while at < c.steps.len:
    let step = c.steps[at]
    stack.offset = step.offset
    inc stack.work
    if stack.work > MaxCalculatorWork:
      raise limitError("maxCalculatorWork")
    inc at
    case step.op
    of opPush:
      stack.push step.value
    of opJump:
      at = step.target
    of opJumpUnless:
      if not stack.popBool():
        at = step.target
    else:
      stack.apply(step.op)
  for i in countdown(outputs.high, 0):
    outputs[i] = stack.popNumber().num
