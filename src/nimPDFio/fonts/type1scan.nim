## Cuts the text of a Type 1 font, which is a PostScript program, into tokens.
##
## Nothing is run. Comments are passed over, and so is a string or a procedure when the caller
## asks for it. Every byte is looked at a fixed number of times at most, whatever the text.

import std/[math, options, strutils]
import ../decimal

type
  TokenKind* = enum
    ## A name, a word, a mark, or the end of the text.
    tkEnd ## The scanner has reached its end.
    tkName ## `/A`
    tkWord ## `def`, `array`, `12` or `8#101`
    tkMark ## One of `( ) < > [ ] { }`

  Token* = object ## One token and where its characters stand.
    kind*: TokenKind
    start*: int ## Where the token begins. A name begins with its slash.
    bytes*: Slice[int] ## Where its characters stand, those of a name without the slash.

  Scanner* = object ## Reads the text of a Type 1 font one token at a time.
    text*: string
    pos*: int ## Where the next token is looked for.
    stop: int ## The scanner does not look at this byte, nor at any after it.
    unclosed: bool
      ## Whether a string or a procedure was found that does not end. No later one is
      ## searched for its end then: each search could read all of the text.

const
  Blanks* = {'\0', '\t', '\n', '\f', '\r', ' '} ## Characters passed over between tokens.
  BlanksOrComment = Blanks + {'%'}
  LineEnds = {'\n', '\r'}
  Marks = {'(', ')', '<', '>', '[', ']', '{', '}'}
  Regular = AllChars - Blanks - Marks - {'/', '%'}

func stop*(s: Scanner): int {.inline.} =
  ## The first byte the scanner does not read.
  s.stop

proc moveTo*(s: var Scanner, pos, stop: int) =
  ## Goes on with the part of the text from `pos` up to and without `stop`.
  s.pos = pos
  s.stop = stop
  s.unclosed = false

proc skipBlanks(s: var Scanner) =
  ## Moves to the next byte that is neither blank nor in a comment.
  var inComment = false
  while s.pos < s.stop and (inComment or s.text[s.pos] in BlanksOrComment):
    if inComment:
      inComment = s.text[s.pos] notin LineEnds
    else:
      inComment = s.text[s.pos] == '%'
    inc s.pos

proc next*(s: var Scanner): Token =
  ## Reads one token. To read it again, set `pos` back to its `start`.
  s.skipBlanks()
  result = Token(kind: tkEnd, start: s.pos, bytes: s.pos ..< s.pos)
  if s.pos < s.stop:
    if s.text[s.pos] in Marks:
      result.kind = tkMark
      inc s.pos
    else:
      result.kind = tkWord
      if s.text[s.pos] == '/':
        result.kind = tkName
        inc s.pos
        result.bytes.a = s.pos
      while s.pos < s.stop and s.text[s.pos] in Regular:
        inc s.pos
    result.bytes.b = s.pos - 1

func `[]`*(s: Scanner, token: Token): string =
  ## Copies the characters of a token.
  s.text[token.bytes]

func has(s: Scanner, token: Token, text: string): bool =
  s.text.toOpenArray(token.bytes.a, token.bytes.b) == text.toOpenArray(0, text.high)

func isWord*(s: Scanner, token: Token, word: string): bool =
  ## Whether `token` is the word `word`.
  token.kind == tkWord and s.has(token, word)

func isName*(s: Scanner, token: Token, name: string): bool =
  ## Whether `token` is the name `name`, without its slash.
  token.kind == tkName and s.has(token, name)

func isMark*(s: Scanner, token: Token, mark: char): bool =
  ## Whether `token` is the mark `mark`.
  token.kind == tkMark and s.text[token.start] == mark

func integer*(s: Scanner, token: Token): Option[int] =
  ## Reads a whole number such as `65`, `-1` or `8#101`. One beyond 32 bits becomes the
  ## nearest that has them. Returns none for any other token.
  const Digits = {'0' .. '9'}
  if token.kind == tkWord:
    var pos = token.bytes.a
    let negative = s.text[pos] == '-'
    if s.text[pos] in {'+', '-'}:
      inc pos
    var base = 10
    var value = 0
    var digits = 0
    var sound = true
    for i in pos .. token.bytes.b:
      let c = s.text[i]
      if c == '#' and digits > 0 and base == 10 and pos == token.bytes.a:
        sound = sound and value in 2 .. 36
        base = value
        value = 0
        digits = 0
        pos = i # There is no second base.
      else:
        let digit =
          if c in Digits:
            ord(c) - ord('0')
          elif c in Letters:
            ord(c.toLowerAscii) - ord('a') + 10
          else:
            high(int)
        sound = sound and digit < base
        if sound:
          value = min(value * base + digit, high(int32))
          inc digits
    if sound and digits > 0:
      result = some(
        if negative:
          -value
        else:
          value
      )

func number*(s: Scanner, token: Token): Option[float64] =
  ## Reads a whole or a real number. Returns none for any other token, and for one that is
  ## too large.
  let whole = s.integer(token)
  if whole.isSome:
    result = some(float64(whole.get))
  elif token.kind == tkWord:
    var value = 0.0
    let size = parseDecimal(s.text.toOpenArray(token.bytes.a, token.bytes.b), value)
    if size == token.bytes.len and value.classify notin {fcInf, fcNegInf, fcNan}:
      result = some(value)

proc skipString(s: var Scanner): bool =
  ## Moves past the string whose parenthesis was read. Stays when it does not end.
  var depth = 1
  var pos = s.pos
  while depth > 0 and pos < s.stop:
    case s.text[pos]
    of '\\':
      inc pos # The next character does not count.
    of '(':
      inc depth
    of ')':
      dec depth
    else:
      discard
    inc pos
  result = depth == 0
  if result:
    s.pos = pos

proc skipProcedure(s: var Scanner): bool =
  ## Moves past the procedure whose brace was read. Stays when it does not end.
  let start = s.pos
  var depth = 1
  result = true
  while depth > 0 and result:
    let token = s.next
    if token.kind == tkEnd:
      result = false
    elif s.isMark(token, '{'):
      inc depth
    elif s.isMark(token, '}'):
      dec depth
    elif s.isMark(token, '('):
      result = s.skipString
  if not result:
    s.pos = start

proc skipGroup*(s: var Scanner, mark: Token, bound = -1) =
  ## Moves past the string or the procedure that begins with `mark`, the token read last.
  ## Does nothing for other marks, and for a group that does not end. When `bound` is at
  ## least 0, a group that does not end before that byte is left unread.
  if not s.unclosed:
    let stop = s.stop
    if bound in 0 ..< stop:
      s.stop = bound
    if s.isMark(mark, '('):
      s.unclosed = not s.skipString
    elif s.isMark(mark, '{'):
      s.unclosed = not s.skipProcedure
    s.stop = stop
