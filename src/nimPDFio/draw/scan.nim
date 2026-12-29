## Cuts the content of a page into operators and their operands. A number becomes a
## float. Of a name, string, array or dictionary only the place is kept, so that one no
## operator looks into costs no memory.
##
## Tokens are those of `nextToken`, with three differences: a number may have any length,
## a letter ends it, so that `0 0m` is a number, a number and an operator, and a hex string
## with something else than a digit in it can be read.

import std/[algorithm, math]
import ../[lexer, limits]

const
  KeptOperands = 64 ## No operator read here takes more. A power of two.
  StringBatch = 65_536 ## The bytes of a string between two questions to `stop`.

type
  OperatorCode* = uint32 ## The bytes of an operator as one number, made by `op`.

  OperandKind = enum
    okNumber
    okName
    okString
    okArray
    okDict
    okOther ## A boolean or null.
    okDamagedArray ## Its end is missing, or something in it cannot be read.
    okDamaged

  Operand = object
    kind: OperandKind
    number: float64
    place: Slice[int]
      ## A name lies here without its slash, a string, an array and a dictionary with their
      ## brackets.

  ContentScanner* = object
    ## Content and a position in it. The default value is empty: add the streams first.
    data: seq[byte]
    ends: seq[int] ## Where each stream of the page stops, ascending.
    pos: int
    operands: array[KeptOperands, Operand] ## A ring that holds the last ones.
    count: int
    unasked: uint8 ## Operands since `stop` was asked for them. Wraps to 0 after 256.
    numbers: int ## How many of the last operands are numbers without a break.
    damaged: bool
    stop*: PdfStop
      ## Asked among many operands, and while a long literal string, dictionary or array
      ## is passed over, or a long array or hex string is read.

  MemberKind* = enum
    ## What `nextMember` found.
    mkEnd ## The array has no further member.
    mkString
    mkNumber
    mkOther ## Anything else, or a string or number that cannot be read.

  ArrayWalk* = object ## A position in an array operand, for `nextMember`.
    pos, stop: int
    number*: float64 ## The value after `mkNumber`.

const
  White = {'\0', '\t', '\n', '\f', '\r', ' '}
  Delimiters = {'(', ')', '<', '>', '[', ']', '{', '}', '/', '%'}
  WordEnds = White + Delimiters
  Digits = {'0' .. '9'}
  HexDigits = Digits + {'a' .. 'f', 'A' .. 'F'}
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
  s.pos = 0

func checkStop(s: ContentScanner, entry: int) {.inline.} =
  ## `checkStop` of `s.stop`, which in a `func` needs the cast: it only reads a flag of
  ## the caller's, and nothing that is scanned depends on it but whether the scan goes on.
  {.cast(noSideEffect).}:
    s.stop.checkStop(entry)

func checkStop(s: ContentScanner) {.inline.} =
  {.cast(noSideEffect).}:
    s.stop.checkStop()

func streamEnd(s: ContentScanner, pos: int): int =
  ## Where the stream that holds `pos` stops.
  s.ends[min(s.ends.upperBound(pos), s.ends.high)]

func scanString(s: ContentScanner, i, depth: var int, stop: int) {.inline.} =
  ## Goes on in a literal string up to its end, or else to `stop`.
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

func scanLongString(s: ContentScanner, i, depth: var int, stop: int) {.noinline.} =
  ## The rest of a long string, in batches with a question before each.
  while i < stop and depth > 0:
    s.checkStop()
    s.scanString(i, depth, min(i + StringBatch, stop))

func skipString(s: ContentScanner, pos: var int): bool =
  ## Passes over a literal string. One without an end stops with its stream and gives false.
  let stop = s.streamEnd(pos)
  var
    i = pos + 1
    depth = 1
  s.scanString(i, depth, min(i + StringBatch, stop))
  if depth > 0 and i < stop:
    s.scanLongString(i, depth, stop)
  pos = min(i, stop)
  result = depth == 0

func skipHexString(s: ContentScanner, pos: var int, sound: var bool): bool =
  ## Passes over a hex string. One without an end stops with its stream and gives false.
  ## Something else than a digit in it makes `sound` false.
  let stop = s.streamEnd(pos)
  var i = pos + 1
  while i < stop and char(s.data[i]) != '>':
    if char(s.data[i]) notin HexDigits + White:
      sound = false
    inc i
  pos = min(i + 1, stop)
  result = i < stop

func skipOperand(s: ContentScanner, pos: var int): bool =
  ## Passes over one operand: an array or a dictionary with all it holds. An operator
  ## inside means that its end is missing: `pos` stays at that operator, and the result is
  ## false.
  var
    depth = 0
    sound = true
    ignored: float64
    token = 0
  # An array too: this pass is the only one when the operator does not read it, it
  # runs before a read, and a dictionary inside is not asked on its own. Every 256
  # tokens, as a dictionary is. Without `stop` an array pays one comparison.
  let
    kind = s.data.at(pos)
    asks = kind == '<' or (kind == '[' and not s.stop.isNil)
  while true:
    if asks:
      s.checkStop(token)
      inc token
    s.data.skipBlanks(pos)
    if pos >= s.data.len:
      return false
    let
      c = char(s.data[pos])
      doubled = s.data.at(pos + 1) == c
    case c
    of '[':
      inc depth
      inc pos
    of ']':
      dec depth
      inc pos
    of '<':
      if doubled:
        inc depth
        pos += 2
      else:
        if not s.skipHexString(pos, sound):
          sound = false
    of '>':
      if doubled:
        dec depth
      else:
        sound = false
      pos += 1 + ord(doubled)
    of '(':
      sound = s.skipString(pos) and sound
    of '/':
      inc pos
      s.data.skipWord(pos)
    of ')', '{', '}':
      sound = false
      inc pos
    of NumberParts:
      sound = s.data.readNumber(pos, ignored) and sound
    else:
      var stop = pos
      s.data.skipWord(stop)
      if not s.data.isValue(pos, stop):
        return false
      pos = stop
    if depth == 0:
      return sound

func askForOperands(s: ContentScanner) {.noinline.} =
  ## Out of line, so that reading an operand pays for one count only.
  {.cast(noSideEffect).}:
    s.stop.checkStop()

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
  if kind in {okDamagedArray, okDamaged}:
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
    let whole = s.skipString(s.pos)
    s.put(if whole: okString else: okDamaged, first ..< s.pos)
  of '[':
    let whole = s.skipOperand(s.pos)
    s.put(if whole: okArray else: okDamagedArray, first ..< s.pos)
  of '<':
    if s.data.at(first + 1) == '<':
      let whole = s.skipOperand(s.pos)
      s.put(if whole: okDict else: okDamaged, first ..< s.pos)
    else:
      var sound = true
      let whole = s.skipHexString(s.pos, sound)
      s.put(if whole: okString else: okDamaged, first ..< s.pos)
      if not sound:
        s.damaged = true # The string can be read all the same.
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
    # Only an operand comes here: an operator has returned.
    inc s.unasked
    if s.unasked == 0:
      s.askForOperands()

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

func readName(s: ContentScanner, place: Slice[int], name: var string) =
  ## Replaces `name` by the one at `place`, with its `#` escapes undone.
  name.setLen(0)
  var i = place.a
  while i <= place.b:
    var c = char(s.data[i])
    if c == '#' and i + 2 <= place.b:
      let
        high = hexValue(char(s.data[i + 1]))
        low = hexValue(char(s.data[i + 2]))
      if high >= 0 and low >= 0:
        c = char(high * 16 + low)
        i += 2
    name.add c
    inc i

func readName*(s: ContentScanner, fromEnd: int, name: var string): bool =
  ## Replaces `name` by an operand, counted back from the operator, with its `#` escapes
  ## undone. Returns false when that operand is no name. Reuses the memory of `name`.
  let found = s.operand(fromEnd)
  result = found.kind == okName
  if result:
    s.readName(found.place, name)
  else:
    name.setLen(0)

proc readNumbers*(
    s: ContentScanner, fromEnd: int, numbers: var seq[float32], stop: PdfStop = nil
): bool =
  ## Replaces `numbers` by the elements of an array operand, counted back from the
  ## operator. Returns false when it is no array of numbers. Reuses the memory of `numbers`.
  ## Asks `stop` every 256 numbers.
  let found = s.operand(fromEnd)
  result = found.kind == okArray
  numbers.setLen(0)
  if result:
    var
      i = found.place.a + 1
      n = 0
    s.data.skipBlanks(i)
    while result and i < found.place.b:
      stop.checkStop(n)
      var number = 0.0
      result = s.data.at(i) in NumberParts and s.data.readNumber(i, number)
      numbers.add float32(number)
      inc n
      s.data.skipBlanks(i)

func readNumber*(s: ContentScanner, fromEnd: int, number: var float64): bool =
  ## Replaces `number` by an operand, counted back from the operator, also when it does
  ## not count in `numbers` because another kind follows it. Returns false for any other
  ## kind, and leaves `number` unchanged then.
  let found = s.operand(fromEnd)
  result = found.kind == okNumber
  if result:
    number = found.number

func readHexString(
    s: ContentScanner, place: Slice[int], bytes: var seq[byte], limits: PdfLimits
): bool =
  ## Replaces `bytes` by the hex string at `place`. Anything but a digit counts as the
  ## digit 0, as programs that show PDFs read it. False for a string without its end.
  result = place.a < place.b and char(s.data[place.b]) == '>'
  bytes.setLen(0)
  if result:
    var
      high = -1 ## The first digit of a pair.
      # The limit, or before it the next question: one comparison for both.
      bound = min(StringBatch, limits.maxStringBytes)
    for i in place.a + 1 ..< place.b:
      if char(s.data[i]) notin White:
        let digit = max(0, hexValue(char(s.data[i])))
        if high < 0:
          high = digit
        else:
          if bytes.len >= bound:
            if bytes.len >= limits.maxStringBytes:
              raise limitError("maxStringBytes")
            s.checkStop()
            bound = min(bytes.len + StringBatch, limits.maxStringBytes)
          bytes.add byte(high * 16 + digit)
          high = -1
    if high >= 0:
      if bytes.len >= limits.maxStringBytes:
        raise limitError("maxStringBytes")
      bytes.add byte(high * 16)

func readString(
    s: ContentScanner, place: Slice[int], bytes: var seq[byte], limits: PdfLimits
): bool =
  ## Replaces `bytes` by the string at `place`. False when no string stands there, or one
  ## without its end.
  if s.data.at(place.a) == '<' and s.data.at(place.a + 1) != '<':
    result = s.readHexString(place, bytes, limits)
  else:
    var pos = 0
    try:
      result = s.data.toOpenArray(place.a, place.b).readStringBytes(pos, bytes, limits)
    except PdfSyntaxError:
      bytes.setLen(0)
      result = false

func readString*(
    s: ContentScanner, fromEnd: int, bytes: var seq[byte], limits = PdfLimits()
): bool =
  ## Replaces `bytes` by a string operand, counted back from the operator. Returns false
  ## when that operand is no string or has no end. In a hex string, which `damaged` then
  ## tells, anything but a digit counts as 0. Reuses the memory of `bytes`.
  ## Raises `PdfLimitError` for a string longer than `maxStringBytes`.
  let found = s.operand(fromEnd)
  result = found.kind == okString
  if result:
    result = s.readString(found.place, bytes, limits)
  else:
    bytes.setLen(0)

func readArray*(s: ContentScanner, fromEnd: int, walk: var ArrayWalk): bool =
  ## Starts a walk over the members of an array operand, counted back from the operator.
  ## Returns false for any other kind. Of a damaged array, which `damaged` tells, the walk
  ## gives what can be read.
  let found = s.operand(fromEnd)
  result = found.kind in {okArray, okDamagedArray}
  walk =
    if result:
      ArrayWalk(pos: found.place.a + 1, stop: found.place.b + 1)
    else:
      ArrayWalk()

func nextMember*(
    s: ContentScanner, walk: var ArrayWalk, bytes: var seq[byte], limits = PdfLimits()
): MemberKind =
  ## Goes on to the next member of the array that `readArray` found, before the next call of
  ## `nextOperator`. After `mkString` its bytes are in `bytes`, whose memory is used again,
  ## and after `mkNumber` its value is in `walk.number`. An array or a dictionary in the
  ## array is one `mkOther`, and so is a number longer than `maxNumberBytes`.
  ## Raises `PdfLimitError` for a string longer than `maxStringBytes`.
  s.data.skipBlanks(walk.pos)
  result = mkEnd
  if walk.pos < walk.stop:
    let first = walk.pos
    case char(s.data[first])
    of ']':
      discard # The position stays, so that each further call also gives the end.
    of NumberParts:
      let sound = s.data.readNumber(walk.pos, walk.number)
      result =
        if sound and walk.pos - first <= limits.maxNumberBytes: mkNumber else: mkOther
    of '>':
      # Not by `skipOperand`, which would take two for the end of a dictionary around it.
      inc walk.pos
      result = mkOther
    else:
      discard s.skipOperand(walk.pos)
      let isString = s.readString(first ..< walk.pos, bytes, limits)
      result = if isString: mkString else: mkOther

func readEntry*(
    s: ContentScanner,
    fromEnd: int,
    key: string,
    bytes: var seq[byte],
    limits = PdfLimits(),
): MemberKind =
  ## Looks for the string beside `key` in a dictionary operand, counted back from the
  ## operator. After `mkString` its bytes are in `bytes`. `mkOther` tells that something else
  ## stands there, and `mkEnd` that there is no such key, a null, or no dictionary. Of a
  ## repeated key the last one counts.
  ## Raises `PdfLimitError` for a string longer than `maxStringBytes`.
  let found = s.operand(fromEnd)
  result = mkEnd
  if found.kind == okDict:
    let stop = found.place.b - 1 # Where the closing `>>` starts.
    var
      pos = found.place.a + 2
      name = ""
      entry = 0
    s.data.skipBlanks(pos)
    while pos < stop:
      s.checkStop(entry)
      inc entry
      let first = pos
      discard s.skipOperand(pos)
      let isKey = char(s.data[first]) == '/'
      if isKey:
        s.readName(first + 1 ..< pos, name)
        s.data.skipBlanks(pos)
        let value = pos
        if value < stop:
          discard s.skipOperand(pos)
          if name == key:
            result =
              if s.readString(value ..< pos, bytes, limits):
                mkString
              elif s.data.isWord(value, pos, "null"):
                mkEnd
              else:
                mkOther
      s.data.skipBlanks(pos)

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
  let stop = s.streamEnd(s.pos)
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
