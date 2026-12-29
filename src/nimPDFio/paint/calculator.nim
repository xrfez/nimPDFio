## Runs the calculator programs of PDF functions of type 4, a small part of PostScript.
##
## A program is read once into a flat list of steps. Its conditionals become jumps forward,
## so a program always ends.
##
## Integers and reals are not told apart: an operator for integers takes any whole number.
## Numbers may be written as PostScript writes them, `1.5e-2` and `16#1F` included.

import std/[algorithm, fenv, math, options, sequtils, strutils]
import ../[decimal, lexer, limits, objects]

const
  MaxCalculatorLength* = 32_768
    ## Maximum operators and numbers in the programs of a function.
  MaxCalculatorStack* = 100 ## Maximum values on the stack.
  MaxCalculatorWork* = 100_000
    ## Maximum work in one run: a step counts as one, and `roll` as one more for each value.
  White = {'\0', '\t', '\v', '\n', '\f', '\r', ' '}
  Delimiters = {'(', ')', '<', '>', '[', ']', '{', '}', '/', '%'}
  LineEnds = {'\r', '\n'}
  MaxReal = maximumPositiveValue(float64)
  MaxWhole = 9_007_199_254_740_992.0 # Up to 2^53 a float64 holds every integer.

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
    vkNumber
    vkBool

  Value = object
    kind: ValueKind
    num: float64 # True is 1.

  Step = object
    op: Operator
    value: Value # What opPush pushes.
    target: int # The step a jump leads to.
    offset: int # Where the program says so.

  Calculator* = object ## A program read by `parseCalculator`.
    steps: seq[Step]
    work: int # The most that one run can take, counted as for `MaxCalculatorWork`.

  Stack = object
    values: array[MaxCalculatorStack, Value]
    len: int
    offset: int # The place of the running step, for errors.
    work: int

func toValue(x: bool): Value {.inline.} =
  Value(kind: vkBool, num: float64(ord(x)))

func isWhole(value: Value): bool {.inline.} =
  value.kind == vkNumber and value.num == trunc(value.num)

func toInt(value: Value): int64 {.inline.} =
  int64(clamp(value.num, -MaxWhole, MaxWhole))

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

func wordEnd(source: openArray[byte], pos: int): int =
  result = pos
  while result < source.len and char(source[result]) notin White + Delimiters:
    inc result

proc nextWord(source: openArray[byte], pos: var int, limits: PdfLimits): PdfToken =
  # The PDF lexer alone would read on past a vertical tab, white space here but not to it.
  skipTrivia(source, pos)
  let stop = wordEnd(source, pos)
  if stop > pos:
    result = nextToken(source.toOpenArray(0, stop - 1), pos, limits)
  else:
    result = nextToken(source, pos, limits)

func digitValue(c: char): int =
  # 36, which no base reaches, for what is no digit.
  case c
  of '0' .. '9':
    result = ord(c) - ord('0')
  of 'a' .. 'z':
    result = ord(c) - ord('a') + 10
  of 'A' .. 'Z':
    result = ord(c) - ord('A') + 10
  else:
    result = 36

func digitsValue(word: string, first, stop, base: int): int64 =
  # -1 for no digits, a digit outside the base or a value of more than 32 bits.
  result = if first < stop: 0 else: -1
  var i = first
  while i < stop and result >= 0:
    let digit = digitValue(word[i])
    if digit < base and result <= (int64(high(uint32)) - digit) div base:
      result = result * base + digit
    else:
      result = -1
    inc i

func radixNumber(word: string): Option[float64] =
  # `16#1F`. As in PostScript, the 32 bits are those of a signed integer.
  result = none(float64)
  let hash = word.find('#')
  let base = digitsValue(word, 0, hash, 10)
  if base in 2'i64 .. 36'i64:
    let value = digitsValue(word, hash + 1, word.len, int(base))
    if value >= 0:
      result = some(float64(cast[int32](uint32(value))))

func exponentNumber(word: string): Option[float64] =
  # `1.5e-2`. The checks keep out what Nim alone reads: `1_0`, `inf`, `.e1`.
  result = none(float64)
  var value = 0.0
  let mark = word.find({'e', 'E'})
  if mark >= 0 and word.substr(0, mark - 1).find({'0' .. '9'}) >= 0 and
      word.allCharsInSet({'0' .. '9', '+', '-', '.', 'e', 'E'}) and
      parseDecimal(word, value) == word.len and abs(value) <= MaxReal:
    result = some(value)

func readPostScriptNumber(
    source: openArray[byte], pos: var int, maxBytes: int
): Option[float64] =
  # Reads a number in a form that PDF lacks. Anything else is left to the PDF lexer.
  result = none(float64)
  let stop = wordEnd(source, pos)
  # A longer word is left to the lexer, which raises the limit error for a number.
  if stop - pos <= maxBytes:
    var word = newString(stop - pos)
    for i, c in word.mpairs:
      c = char(source[pos + i])
    result = radixNumber(word)
    if result.isNone:
      result = exponentNumber(word)
    if result.isSome:
      pos = stop

proc readStep(source: openArray[byte], pos: var int, limits: PdfLimits): Step =
  let start = pos
  let number = readPostScriptNumber(source, pos, limits.maxNumberBytes)
  if number.isSome:
    let value = Value(kind: vkNumber, num: number.get)
    result = Step(op: opPush, value: value, offset: start)
  else:
    let token = nextWord(source, pos, limits)
    case token.kind
    of tkInteger:
      result = Step(
        op: opPush,
        value: Value(kind: vkNumber, num: float64(token.intVal)),
        offset: token.offset,
      )
    of tkReal:
      result = Step(
        op: opPush,
        value: Value(kind: vkNumber, num: token.realVal),
        offset: token.offset,
      )
    of tkKeyword:
      result = namedStep(token.text, token.offset)
    else:
      raise syntaxError(token.offset, "unexpected token in a PDF calculator function")

proc expectWord(
    source: openArray[byte], pos: var int, limits: PdfLimits, word: string
) =
  let token = nextWord(source, pos, limits)
  if token.kind != tkKeyword or token.text != word:
    raise
      syntaxError(token.offset, "expected " & word & " in a PDF calculator function")

proc parseProcedure(
  c: var Calculator,
  source: openArray[byte],
  pos: var int,
  limits: PdfLimits,
  maxLength, depth: int,
) {.gcsafe, raises: [PdfError].}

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

# Checking the stack of a program

func stackUse(op: Operator): tuple[takes, leaves: int] =
  # Without the values that `copy`, `index` and `roll` count below their operands.
  case op
  of opJump:
    (0, 0)
  of opPush:
    (0, 1)
  of opJumpUnless, opPop, opCopy:
    (1, 0)
  of opAbs .. opCvi, opNot, opIndex:
    (1, 1)
  of opAdd .. opXor, opEq .. opLe:
    (2, 1)
  of opExch:
    (2, 2)
  of opDup:
    (1, 2)
  of opRoll:
    (2, 0)

func literalCount(c: Calculator, at, straightFrom: int): Option[float64] =
  # The count of the `copy`, `index` or `roll` at a step, unless the program computes it.
  # Steps before `straightFrom` may have been jumped over.
  let first =
    if c.steps[at].op == opRoll:
      at - 2
    else:
      at - 1
  result = none(float64)
  if first >= straightFrom and c.steps[first].op == opPush and
      c.steps[at - 1].op == opPush and c.steps[first].value.kind == vkNumber:
    result = some(c.steps[first].value.num)

proc noteFailure(failure: var ref PdfSyntaxError, step: Step, message: string) =
  if failure == nil:
    failure = syntaxError(step.offset, message & " in a PDF calculator function")

proc mostAfter(
    c: Calculator, at, straightFrom, most: int, failure: var ref PdfSyntaxError
): int =
  # The most values the stack can hold after a step that finds at most `most`, or -1 when the
  # step cannot run: a run that reaches it ends there. `failure` keeps the first such step.
  let step = c.steps[at]
  let (takes, leaves) = stackUse(step.op)
  let below = most - takes
  if below < 0:
    failure.noteFailure(step, "stack is empty")
    return -1
  result = below + leaves
  if step.op in {opCopy, opIndex, opRoll}:
    let count = c.literalCount(at, straightFrom)
    if count.isSome:
      let last =
        if step.op == opIndex:
          below - 1
        else:
          below
      if count.get < 0 or count.get > float64(last):
        failure.noteFailure(step, "count does not fit the stack")
        return -1
      if step.op == opCopy:
        result += int(count.get)
    elif step.op == opCopy:
      result += below
  # A run stops at this many. Without the cap, doubling at every `copy` would overflow.
  result = min(result, MaxCalculatorStack)

func mostRolled(c: Calculator, at, straightFrom, most: int): int =
  # The most values that the `roll` at a step can turn on a stack of at most `most`.
  let count = c.literalCount(at, straightFrom).get(float64(most))
  result = int(clamp(count, 0.0, float64(most)))

proc checkStack(c: var Calculator, inputCount, outputCount, sourceLen: int) =
  # Refuses a program that no way through can finish with enough values, as far as that shows
  # without running it. A branch with a step that finds too few is left to the run, which may
  # never take it. Adds up the work on the way, both branches of a conditional included.
  var most = inputCount # -1 where no run arrives.
  var straightFrom = 0
  var mostByJump = newSeqWith(c.steps.len + 1, -1)
  var failure: ref PdfSyntaxError = nil
  c.work = 0
  for at in 0 ..< c.steps.len:
    let step = c.steps[at]
    if mostByJump[at] >= 0:
      most = max(most, mostByJump[at])
      straightFrom = at
    inc c.work
    if step.op == opRoll and most > 0:
      c.work += c.mostRolled(at, straightFrom, most)
    most = c.mostAfter(at, straightFrom, most, failure)
    if step.op in {opJump, opJumpUnless}:
      mostByJump[step.target] = max(mostByJump[step.target], most)
    if step.op == opJump:
      most = -1 # The next step is reached by a jump alone.
  c.work = min(c.work, MaxCalculatorWork)
  let atEnd = max(most, mostByJump[^1])
  if atEnd < 0:
    raise failure
  if atEnd < outputCount:
    raise syntaxError(
      sourceLen, "fewer values than outputs at the end of a PDF calculator function"
    )

proc parseCalculator*(
    source: openArray[byte],
    inputCount, outputCount, maxLength: Natural,
    limits = PdfLimits(),
): Calculator =
  ## Reads a program of at most `maxLength` operators and numbers.
  ##
  ## Raises `PdfSyntaxError` for a malformed program and for one that plainly cannot finish with
  ## `outputCount` values on the stack, whichever way it takes. A branch with an operator that
  ## finds too few values is read all the same, and so is a program that computes a count too
  ## large for the stack: `run` raises when it gets there. Raises `PdfLimitError` past
  ## `maxLength`, when braces nest deeper than `limits.maxDepth` or for a number of more than
  ## `limits.maxNumberBytes`.
  result = Calculator()
  var pos = 0
  skipTrivia(source, pos)
  if pos == source.len or char(source[pos]) != '{':
    raise syntaxError(pos, "PDF calculator function lacks its opening brace")
  result.parseProcedure(source, pos, limits, maxLength, 1)
  skipTrivia(source, pos)
  if pos < source.len:
    raise syntaxError(pos, "data after the end of a PDF calculator function")
  result.checkStack(inputCount, outputCount, source.len)

func len*(c: Calculator): int {.inline.} =
  ## Returns how many of the allowed operators and numbers the program takes up.
  c.steps.len

func work*(c: Calculator): int {.inline.} =
  ## Returns the most work that one `run` can take, counted as for `MaxCalculatorWork`.
  c.work

# The stack

proc fail(s: Stack, message: string) {.noinline, noreturn.} =
  raise syntaxError(s.offset, message & " in a PDF calculator function")

proc push(s: var Stack, value: Value) =
  if s.len == MaxCalculatorStack:
    raise limitError("maxCalculatorStack")
  s.values[s.len] = value
  # Adding zero makes a negative zero positive: dividing by it must not change the sign.
  s.values[s.len].num += 0.0
  inc s.len

proc pushNumber(s: var Stack, x: float64) =
  # Division by zero, overflow and roots of negative numbers all end here. They are clipped
  # instead of refused, so that one bad pixel does not end a picture.
  let finite =
    if x.isNaN:
      0.0
    else:
      clamp(x, -MaxReal, MaxReal)
  s.push Value(kind: vkNumber, num: finite)

proc pop(s: var Stack): Value =
  if s.len == 0:
    s.fail("stack is empty")
  dec s.len
  result = s.values[s.len]

proc popNumber(s: var Stack): float64 =
  let value = s.pop()
  if value.kind != vkNumber:
    s.fail("expected a number")
  result = value.num

proc popInt(s: var Stack): int64 =
  let value = s.pop()
  if not value.isWhole:
    s.fail("expected an integer")
  result = value.toInt

proc popBool(s: var Stack): bool =
  let value = s.pop()
  if value.kind != vkBool:
    s.fail("expected a boolean")
  result = value.num != 0

proc popCount(s: var Stack): int =
  # A number of values that must lie on the stack below it.
  let count = s.popInt()
  if count < 0 or count > s.len:
    s.fail("count does not fit the stack")
  result = int(count)

# Operators

func roundedHalfUp(x: float64): float64 =
  result = floor(x)
  if x - result >= 0.5:
    result += 1

proc applyRounding(s: var Stack, op: Operator) =
  var x = s.popNumber()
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
  s.pushNumber x

proc applyMath(s: var Stack, op: Operator) =
  let x = s.popNumber()
  case op
  of opSqrt:
    s.pushNumber sqrt(x)
  of opSin:
    s.pushNumber sin(degToRad(x mod 360))
  of opCos:
    s.pushNumber cos(degToRad(x mod 360))
  of opLn:
    s.pushNumber ln(x)
  of opLog:
    s.pushNumber log10(x)
  else:
    s.pushNumber x # A number is always a real.

func degrees(num, den: float64): float64 =
  # Zero for zero by zero.
  result = radToDeg(arctan2(num, den))
  if result < 0:
    result += 360

proc applyArithmetic(s: var Stack, op: Operator) =
  let b = s.popNumber()
  let a = s.popNumber()
  case op
  of opAdd:
    s.pushNumber a + b
  of opSub:
    s.pushNumber a - b
  of opMul:
    s.pushNumber a * b
  of opDiv:
    s.pushNumber a / b
  of opAtan:
    s.pushNumber degrees(a, b)
  else:
    s.pushNumber pow(a, b)

func shifted(x, by: int64): int32 =
  # Shifts the low 32 bits. The bits shifted in are zero in both directions.
  let bits = cast[uint32](x)
  var moved = 0'u32
  if by in 0 .. 31:
    moved = bits shl by
  elif by in -31 .. -1:
    moved = bits shr -by
  result = cast[int32](moved)

proc applyInteger(s: var Stack, op: Operator) =
  let b = s.popInt()
  let a = s.popInt()
  case op
  of opBitshift:
    s.pushNumber float64(shifted(a, b))
  of opIdiv:
    if b == 0:
      s.pushNumber float64(a) / 0.0
    else:
      s.pushNumber float64(a div b)
  else:
    # A division by zero has no remainder.
    s.pushNumber(
      if b == 0:
        0.0
      else:
        float64(a mod b)
    )

proc applyNot(s: var Stack) =
  let a = s.pop()
  if a.kind == vkBool:
    s.push toValue(a.num == 0)
  elif a.isWhole:
    s.pushNumber float64(not a.toInt)
  else:
    s.fail("expected an integer or a boolean")

proc applyLogic(s: var Stack, op: Operator) =
  let b = s.pop()
  let a = s.pop()
  if a.kind != b.kind or (a.kind == vkNumber and not (a.isWhole and b.isWhole)):
    s.fail("expected two integers or two booleans")
  var bits = 0'i64
  case op
  of opAnd:
    bits = a.toInt and b.toInt
  of opOr:
    bits = a.toInt or b.toInt
  else:
    bits = a.toInt xor b.toInt
  s.push Value(kind: a.kind, num: float64(bits))

proc applyEquality(s: var Stack, op: Operator) =
  let b = s.pop()
  let a = s.pop()
  let equal = a.kind == b.kind and a.num == b.num
  s.push toValue(equal == (op == opEq))

proc applyOrder(s: var Stack, op: Operator) =
  let b = s.popNumber()
  let a = s.popNumber()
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
    discard s.values.rotateLeft(s.len - count ..< s.len, -int(by mod count))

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
  of opAbs .. opTruncate, opCvi:
    s.applyRounding(op)
  of opSqrt .. opCvr:
    s.applyMath(op)
  of opAdd .. opExp:
    s.applyArithmetic(op)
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
  ## stack, the last one uppermost. The outputs are finite: a result past the largest float64,
  ## as of a division by zero, is clipped to it, and a result that is no number, as of zero
  ## divided by zero or the root of a negative number, is 0. Allocates nothing.
  ##
  ## Raises `PdfSyntaxError` for missing or wrong operands, and `PdfLimitError` past
  ## `MaxCalculatorStack` or `MaxCalculatorWork`.
  var stack = Stack()
  for x in inputs:
    stack.pushNumber x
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
    outputs[i] = stack.popNumber()
