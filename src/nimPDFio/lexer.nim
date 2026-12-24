## Reads tokens from PDF bytes, including keywords used in file structure.

import std/strutils
import ./limits

type
  PdfTokenKind* = enum
    ## PDF lexical token kinds.
    tkEof
    tkInteger
    tkReal
    tkKeyword
    tkName
    tkString
    tkArrayStart
    tkArrayEnd
    tkDictStart
    tkDictEnd

  PdfToken* = object ## A token and its starting byte offset.
    kind*: PdfTokenKind
    offset*: int
    text*: string ## Keyword spelling, decoded name, or decoded string bytes.
    intVal*: int64 ## Value of an integer token.
    realVal*: float64 ## Value of a real token.
    beyondInt64*: bool ## True for a real token spelled as an integer outside int64.
    nulInName*: bool
      ## True for a name token spelled with `#00`, which the standard forbids. The zero
      ## byte is in `text`.

const
  # The vertical tab is a regular character (ISO 32000-1, 7.2.2, table 1).
  White = {'\0', '\t', '\n', '\f', '\r', ' '}
  Delimiters = {'(', ')', '<', '>', '[', ']', '{', '}', '/', '%'}
  Digits = {'0' .. '9'}
  NumberStart = Digits + {'+', '-', '.'}
  LineEnds = {'\r', '\n'}

func peek(data: openArray[byte], pos: int): char {.inline.} =
  if pos < data.len:
    char(data[pos])
  else:
    '\0'

proc checkOffset(data: openArray[byte], pos: int) =
  if pos < 0 or pos > data.len:
    raise syntaxError(pos, "invalid PDF input offset")

proc skipTrivia(data: openArray[byte], pos: var int) =
  while pos < data.len:
    case char(data[pos])
    of White:
      inc pos
    of '%':
      inc pos
      while pos < data.len and char(data[pos]) notin LineEnds:
        inc pos
    else:
      break

func wordEnd(data: openArray[byte], start: int): int =
  result = start
  while peek(data, result) notin White + Delimiters:
    inc result

func hexDigit(c: char): int =
  case c
  of '0' .. '9':
    result = ord(c) - ord('0')
  of 'a' .. 'f':
    result = ord(c) - ord('a') + 10
  of 'A' .. 'F':
    result = ord(c) - ord('A') + 10
  else:
    result = -1

proc addByte(text: var string, c: char, maxBytes: int, limit: string) =
  if text.len >= maxBytes:
    raise limitError(limit)
  text.add c

proc readName(
    data: openArray[byte], pos: var int, maxBytes: int, hasNul: var bool
): string =
  result = ""
  while peek(data, pos) notin White + Delimiters:
    var c = char(data[pos])
    inc pos
    if c == '#' and data.len - pos >= 2:
      let hi = hexDigit(char(data[pos]))
      let lo = hexDigit(char(data[pos + 1]))
      if hi >= 0 and lo >= 0:
        c = char(hi * 16 + lo)
        if c == '\0':
          hasNul = true
        pos += 2
    result.addByte(c, maxBytes, "maxNameBytes")

proc readHexString(data: openArray[byte], pos: var int, maxBytes: int): string =
  result = ""
  var highNibble = -1
  while pos < data.len and char(data[pos]) != '>':
    let c = char(data[pos])
    if c notin White:
      let nibble = hexDigit(c)
      if nibble < 0:
        raise syntaxError(pos, "invalid PDF hex digit")
      if highNibble < 0:
        highNibble = nibble
      else:
        result.addByte(char(highNibble * 16 + nibble), maxBytes, "maxStringBytes")
        highNibble = -1
    inc pos
  if pos == data.len:
    raise syntaxError(pos, "unterminated PDF hex string")
  if highNibble >= 0:
    result.addByte(char(highNibble * 16), maxBytes, "maxStringBytes")
  inc pos

proc skipLineEnd(data: openArray[byte], pos: var int, first: char) =
  if first == '\r' and peek(data, pos) == '\n':
    inc pos

proc readEscape(data: openArray[byte], pos: var int, text: var string, maxBytes: int) =
  if pos == data.len:
    raise syntaxError(pos, "unterminated PDF string escape")
  let c = char(data[pos])
  inc pos
  var decoded = c
  case c
  of 'n':
    decoded = '\n'
  of 'r':
    decoded = '\r'
  of 't':
    decoded = '\t'
  of 'b':
    decoded = '\b'
  of 'f':
    decoded = '\f'
  of '0' .. '7':
    var value = ord(c) - ord('0')
    for digit in 1 .. 2:
      let next = peek(data, pos)
      if next notin {'0' .. '7'}:
        break
      value = value * 8 + ord(next) - ord('0')
      inc pos
    decoded = char(value and 0xFF)
  of LineEnds:
    skipLineEnd(data, pos, c)
  else:
    discard
  if c notin LineEnds:
    text.addByte(decoded, maxBytes, "maxStringBytes")

proc readLiteralString(data: openArray[byte], pos: var int, maxBytes: int): string =
  result = ""
  var depth = 1
  while pos < data.len:
    let c = char(data[pos])
    inc pos
    case c
    of '\\':
      readEscape(data, pos, result, maxBytes)
    of LineEnds:
      skipLineEnd(data, pos, c)
      result.addByte('\n', maxBytes, "maxStringBytes")
    of ')':
      dec depth
      if depth == 0:
        return result
      result.addByte(c, maxBytes, "maxStringBytes")
    else:
      if c == '(':
        inc depth
      result.addByte(c, maxBytes, "maxStringBytes")
  raise syntaxError(pos, "unterminated PDF literal string")

func numberStart(data: openArray[byte], start, stop: int): int =
  # Treat a double minus as one minus.
  if stop - start >= 2 and char(data[start]) == '-' and char(data[start + 1]) == '-':
    start + 1
  else:
    start

func numberKind(data: openArray[byte], start, stop: int): PdfTokenKind =
  var i = numberStart(data, start, stop)
  if i < stop and char(data[i]) in {'+', '-'}:
    inc i
  let digitsStart = i
  while i < stop and char(data[i]) in Digits:
    inc i
  let hasWhole = i > digitsStart
  if i < stop and char(data[i]) == '.':
    inc i
    let fractionStart = i
    while i < stop and char(data[i]) in Digits:
      inc i
    if i == stop and (hasWhole or i > fractionStart):
      result = tkReal
  elif hasWhole and i == stop:
    result = tkInteger

func copyWord(data: openArray[byte], start, stop: int): string =
  result = newString(stop - start)
  for i in start ..< stop:
    result[i - start] = char(data[i])

proc readNumber(data: openArray[byte], start, stop: int, maxBytes: int): PdfToken =
  if stop - start > maxBytes:
    raise limitError("maxNumberBytes")
  let kind = numberKind(data, start, stop)
  if kind notin {tkInteger, tkReal}:
    raise syntaxError(start, "invalid PDF number")
  let text = copyWord(data, numberStart(data, start, stop), stop)
  result = PdfToken(kind: kind, offset: start)
  if kind == tkInteger:
    try:
      result.intVal = parseBiggestInt(text)
    except ValueError:
      # The spelling is valid, so the value is outside int64. Viewers read a real.
      result = PdfToken(kind: tkReal, offset: start, beyondInt64: true)
  if result.kind == tkReal:
    try:
      result.realVal = parseFloat(text)
    except ValueError:
      raise syntaxError(start, "PDF number out of range")
    if abs(result.realVal) == Inf:
      raise syntaxError(start, "PDF real out of range")

proc nextToken*(data: openArray[byte], pos: var int, limits = PdfLimits()): PdfToken =
  ## Reads a token at or after pos, skipping white space and comments.
  ## Advances pos past the token or to EOF. On syntax or limit errors pos stays unchanged.
  ## An integer outside int64 is returned as tkReal with beyondInt64 set.
  checkOffset(data, pos)
  var cursor = pos
  skipTrivia(data, cursor)
  result = PdfToken(offset: cursor)
  if cursor < data.len:
    let c = char(data[cursor])
    inc cursor
    case c
    of '[':
      result.kind = tkArrayStart
    of ']':
      result.kind = tkArrayEnd
    of '(':
      result.kind = tkString
      result.text = readLiteralString(data, cursor, limits.maxStringBytes)
    of '/':
      result.kind = tkName
      result.text = readName(data, cursor, limits.maxNameBytes, result.nulInName)
    of '<':
      if peek(data, cursor) == '<':
        result.kind = tkDictStart
        inc cursor
      else:
        result.kind = tkString
        result.text = readHexString(data, cursor, limits.maxStringBytes)
    of '>':
      if peek(data, cursor) != '>':
        raise syntaxError(result.offset, "unexpected PDF delimiter")
      result.kind = tkDictEnd
      inc cursor
    of ')', '{', '}':
      raise syntaxError(result.offset, "unexpected PDF delimiter")
    else:
      cursor = wordEnd(data, cursor)
      if c in NumberStart:
        result = readNumber(data, result.offset, cursor, limits.maxNumberBytes)
      else:
        result.kind = tkKeyword
        result.text = copyWord(data, result.offset, cursor)
  pos = cursor

proc referenceTail*(
    data: openArray[byte], pos: var int, limits = PdfLimits()
): PdfToken =
  ## If an integer and the keyword R follow pos, consumes both and returns the integer,
  ## which is tkReal with beyondInt64 set when it is outside int64.
  ## Otherwise returns tkEof and leaves pos unchanged. A recognized integer can raise
  ## a syntax or limit error without advancing pos.
  checkOffset(data, pos)
  var start = pos
  skipTrivia(data, start)
  let stop = wordEnd(data, start)
  if numberKind(data, start, stop) == tkInteger:
    var marker = stop
    skipTrivia(data, marker)
    if peek(data, marker) == 'R' and peek(data, marker + 1) in White + Delimiters:
      result = readNumber(data, start, stop, limits.maxNumberBytes)
      pos = marker + 1
