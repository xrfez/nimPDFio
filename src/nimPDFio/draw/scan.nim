## Cuts the content of a page into operators and their operands. A number becomes a
## float. Of a name, string, array or dictionary only the place is kept, so that one no
## operator looks into costs no memory.
##
## Tokens are those of `nextToken`, with two differences: a number may have any length,
## and a letter ends it, so that `0 0m` is a number, a number and an operator.

import std/math

const KeptOperands = 64 ## No operator read here takes more. A power of two.

type
  OperatorCode* = uint32 ## The bytes of an operator as one number, made by `op`.

  OperandKind = enum
    okNumber
    okName
    okArray
    okOther ## A string, a dictionary, a boolean or null.
    okDamaged

  Operand = object
    kind: OperandKind
    number: float64
    place: Slice[int] ## A name lies here without its slash, an array with its brackets.

  ContentScanner* = object
    ## Content and a position in it. The default value is empty: add the streams first.
    data: seq[byte]
    ends: seq[int] ## Where each stream of the page stops, ascending.
    stream: int ## Index in `ends` of the stream that is being read.
    pos: int
    operands: array[KeptOperands, Operand] ## A ring that holds the last ones.
    count: int
    numbers: int ## How many of the last operands are numbers without a break.
    damaged: bool

const
  White = {'\0', '\t', '\n', '\f', '\r', ' '}
  Delimiters = {'(', ')', '<', '>', '[', ']', '{', '}', '/', '%'}
  WordEnds = White + Delimiters
  Digits = {'0' .. '9'}
  NumberParts = Digits + {'+', '-', '.'}
  NoOperator* = 0'u32 ## The content has no further operator.

func op*(name: static string): OperatorCode =
  ## The code of an operator of one to three characters, for `case` labels: `of op"re"`.
  static:
    doAssert name.len in 1 .. 3
  result = 0
  for c in name:
    result = result shl 8 or uint32(ord(c))

func at(data: openArray[byte], pos: int): char {.inline.} =
  ## The byte at `pos`, or white space past the end.
  if pos < data.len:
    char(data[pos])
  else:
    '\0'

func skipBlanks(data: openArray[byte], pos: var int) =
  ## Passes over white space and comments.
  var i = pos
  while i < data.len and char(data[i]) in White + {'%'}:
    if char(data[i]) == '%':
      while i < data.len and char(data[i]) notin {'\r', '\n'}:
        inc i
    else:
      inc i
  pos = i

func skipWord(data: openArray[byte], pos: var int) {.inline.} =
  while data.at(pos) notin WordEnds:
    inc pos

func scaled(digits: uint64, exponent: int): float64 =
  ## `digits` times ten to the power of `exponent`.
  const Tens = [
    1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14,
    1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
  ] ## The powers of ten that a float64 holds exactly.
  let power =
    if abs(exponent) < Tens.len:
      Tens[abs(exponent)]
    else:
      pow(10.0, float64(abs(exponent)))
  result =
    if digits == 0:
      0.0 # Also when the power is infinite.
    elif exponent < 0:
      float64(digits) / power
    else:
      float64(digits) * power

func readNumber(data: openArray[byte], pos: var int, value: var float64): bool =
  ## Reads the number at `pos`. When there is none, passes over the word and returns false.
  const Room = (high(uint64) - 9) div 10 ## Up to here one more digit fits.
  var
    i = pos
    digits = 0'u64
    exponent = 0
    anyDigit = false
  let negative = data.at(i) == '-'
  if negative and data.at(i + 1) == '-':
    inc i # A double minus counts as one.
  if data.at(i) in {'+', '-'}:
    inc i
  while data.at(i) in Digits:
    anyDigit = true
    if digits <= Room:
      digits = digits * 10 + uint64(ord(data.at(i)) - ord('0'))
    else:
      inc exponent
    inc i
  if data.at(i) == '.':
    inc i
    while data.at(i) in Digits:
      anyDigit = true
      if digits <= Room:
        digits = digits * 10 + uint64(ord(data.at(i)) - ord('0'))
        dec exponent
      inc i
  value = scaled(digits, exponent)
  if negative:
    value = -value
  result = anyDigit and data.at(i) notin NumberParts and abs(value) < Inf
  if not result:
    data.skipWord(i)
  pos = i

func isWord(data: openArray[byte], first, stop: int, word: string): bool =
  result = stop - first == word.len
  if result:
    for i, c in word:
      if char(data[first + i]) != c:
        return false

func isValue(data: openArray[byte], first, stop: int): bool =
  ## Whether a word is an operand and no operator.
  data.isWord(first, stop, "true") or data.isWord(first, stop, "false") or
    data.isWord(first, stop, "null")

func len*(s: ContentScanner): int {.inline.} =
  ## The size of the content in bytes.
  s.data.len

func addStream*(s: var ContentScanner, data: sink seq[byte]) =
  ## Appends a stream. Its start and end also end a token.
  if data.len > 0:
    if s.data.len == 0:
      s.data = data
    else:
      s.data.add byte('\n')
      s.data.add data
    s.ends.add s.data.len

func repeatStream*(s: var ContentScanner, place: Slice[int]) =
  ## Appends the bytes at `place` of the content once more.
  s.addStream(s.data[place])

func rewind*(s: var ContentScanner) =
  ## Goes back to the start of the content, to read it once more.
  s.stream = 0
  s.pos = 0

func streamEnd(s: var ContentScanner): int =
  ## Where the stream that holds the current position stops.
  while s.stream < s.ends.high and s.ends[s.stream] <= s.pos:
    inc s.stream
  result = s.ends[s.stream]

func skipString(s: var ContentScanner): bool =
  ## Passes over a literal string. One without an end stops with its stream and gives false.
  let stop = s.streamEnd
  var
    i = s.pos + 1
    depth = 1
  while i < stop and depth > 0:
    case char(s.data[i])
    of '\\':
      inc i
    of '(':
      inc depth
    of ')':
      dec depth
    else:
      discard
    inc i
  s.pos = min(i, stop)
  result = depth == 0

func skipHexString(s: var ContentScanner): bool =
  let stop = s.streamEnd
  var i = s.pos + 1
  while i < stop and char(s.data[i]) != '>':
    inc i
  s.pos = min(i + 1, stop)
  result = i < stop

func skipNested(s: var ContentScanner): bool =
  ## Passes over an array or a dictionary with all it holds. An operator inside means that
  ## its end is missing: the scan goes on at that operator, and the result is false.
  var
    depth = 0
    sound = true
    ignored: float64
  while true:
    s.data.skipBlanks(s.pos)
    if s.pos >= s.data.len:
      return false
    let
      c = char(s.data[s.pos])
      doubled = s.data.at(s.pos + 1) == c
    case c
    of '[':
      inc depth
      inc s.pos
    of ']':
      dec depth
      inc s.pos
    of '<':
      if doubled:
        inc depth
        s.pos += 2
      else:
        sound = s.skipHexString() and sound
    of '>':
      if doubled:
        dec depth
      else:
        sound = false
      s.pos += 1 + ord(doubled)
    of '(':
      sound = s.skipString() and sound
    of '/':
      inc s.pos
      s.data.skipWord(s.pos)
    of ')', '{', '}':
      sound = false
      inc s.pos
    of NumberParts:
      sound = s.data.readNumber(s.pos, ignored) and sound
    else:
      var stop = s.pos
      s.data.skipWord(stop)
      if not s.data.isValue(s.pos, stop):
        return false
      s.pos = stop
    if depth == 0:
      return sound

func put(
    s: var ContentScanner, kind: OperandKind, place = 0 .. -1, number = 0.0
) {.inline.} =
  s.operands[s.count and (KeptOperands - 1)] =
    Operand(kind: kind, number: number, place: place)
  inc s.count
  if kind == okNumber:
    inc s.numbers
  else:
    s.numbers = 0
  if kind == okDamaged:
    s.damaged = true

func putOperand(s: var ContentScanner, c: char) =
  ## Reads the operand that starts with the delimiter `c`.
  let first = s.pos
  case c
  of '/':
    inc s.pos
    s.data.skipWord(s.pos)
    s.put(okName, first + 1 ..< s.pos)
  of '(':
    s.put(if s.skipString(): okOther else: okDamaged)
  of '[':
    let whole = s.skipNested()
    s.put(if whole: okArray else: okDamaged, first ..< s.pos)
  of '<':
    let whole =
      if s.data.at(first + 1) == '<':
        s.skipNested()
      else:
        s.skipHexString()
    s.put(if whole: okOther else: okDamaged)
  else:
    # A closing delimiter that nothing opened.
    s.damaged = true
    inc s.pos

func nextOperator*(s: var ContentScanner): OperatorCode =
  ## Reads operands up to the next operator and returns its code, or `NoOperator` at the
  ## end of the content. The operands can be read until the next call.
  s.count = 0
  s.numbers = 0
  s.damaged = false
  while true:
    s.data.skipBlanks(s.pos)
    if s.pos >= s.data.len:
      return NoOperator
    let c = char(s.data[s.pos])
    case c
    of NumberParts:
      var number = 0.0
      let kind = if s.data.readNumber(s.pos, number): okNumber else: okDamaged
      s.put(kind, number = number)
    of Delimiters:
      s.putOperand(c)
    else:
      let first = s.pos
      s.data.skipWord(s.pos)
      if s.data.isValue(first, s.pos):
        s.put(okOther)
      else:
        # Of a longer word the last four bytes stay, which are no operator's code.
        result = 0
        for i in first ..< s.pos:
          result = result shl 8 or uint32(s.data[i])
        return result

func count*(s: ContentScanner): int {.inline.} =
  ## How many operands stand before the operator.
  s.count

func numbers*(s: ContentScanner): int {.inline.} =
  ## How many numbers stand directly before the operator.
  s.numbers

func damaged*(s: ContentScanner): bool {.inline.} =
  ## Whether something before the operator could not be read.
  s.damaged

func number*(s: ContentScanner, fromEnd: int): float64 {.inline.} =
  ## A number, counted back from the operator: 1 is the last operand. Only for `fromEnd`
  ## up to `numbers`, and at most 64.
  assert fromEnd in 1 .. min(s.numbers, KeptOperands)
  s.operands[(s.count - fromEnd) and (KeptOperands - 1)].number

func operand(s: ContentScanner, fromEnd: int): Operand {.inline.} =
  if fromEnd <= min(s.count, KeptOperands):
    s.operands[(s.count - fromEnd) and (KeptOperands - 1)]
  else:
    Operand(kind: okDamaged)

func hexValue(c: char): int =
  case c
  of '0' .. '9':
    ord(c) - ord('0')
  of 'a' .. 'f':
    ord(c) - ord('a') + 10
  of 'A' .. 'F':
    ord(c) - ord('A') + 10
  else:
    -1

func readName*(s: ContentScanner, fromEnd: int, name: var string): bool =
  ## Replaces `name` by an operand, counted back from the operator, with its `#` escapes
  ## undone. Returns false when that operand is no name. Reuses the memory of `name`.
  let found = s.operand(fromEnd)
  result = found.kind == okName
  name.setLen(0)
  if result:
    var i = found.place.a
    while i <= found.place.b:
      var c = char(s.data[i])
      if c == '#' and i + 2 <= found.place.b:
        let
          high = hexValue(char(s.data[i + 1]))
          low = hexValue(char(s.data[i + 2]))
        if high >= 0 and low >= 0:
          c = char(high * 16 + low)
          i += 2
      name.add c
      inc i

func readNumbers*(s: ContentScanner, fromEnd: int, numbers: var seq[float32]): bool =
  ## Replaces `numbers` by the elements of an array operand, counted back from the
  ## operator. Returns false when it is no array of numbers. Reuses the memory of `numbers`.
  let found = s.operand(fromEnd)
  result = found.kind == okArray
  numbers.setLen(0)
  if result:
    var i = found.place.a + 1
    s.data.skipBlanks(i)
    while result and i < found.place.b:
      var number = 0.0
      result = s.data.at(i) in NumberParts and s.data.readNumber(i, number)
      numbers.add float32(number)
      s.data.skipBlanks(i)

func looksLikeContent(data: openArray[byte], first, stop: int): bool =
  ## Whether the next bytes are text, as operators are, rather than packed data.
  const Sample = 16
  result = true
  for i in first ..< min(first + Sample, stop):
    if char(data[i]) notin White + {' ' .. '~'}:
      return false

func skipImageData*(s: var ContentScanner): bool =
  ## Passes over the data of an inline image that follows `ID`, and over its `EI`.
  ## Takes the first `EI` between white space with text after it, or else the first with
  ## white space and text after it. Without one the stream ends in the image: the scan
  ## goes on in the next stream, and the result is false.
  let stop = s.streamEnd
  var
    i = s.pos
    found = -1 ## After an `EI` that directly follows the data.
    marked = false ## White space or the end mark of ASCII data stands before `EI`.
  while i + 1 < stop and not marked:
    if char(s.data[i]) == 'E' and char(s.data[i + 1]) == 'I':
      let after = i + 2
      if (after == stop or char(s.data[after]) in White) and
          s.data.looksLikeContent(after, stop):
        marked = char(s.data[i - 1]) in White + {'>'}
        if marked or found < 0:
          found = after
    inc i
  result = found >= 0
  s.pos = if result: found else: stop
