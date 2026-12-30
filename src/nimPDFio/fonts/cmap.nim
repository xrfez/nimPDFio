## Character maps: how the bytes of a text become character numbers (CIDs) or Unicode.
##
## `parseCmap` reads an Encoding or a ToUnicode CMap. Cut a string into codes with
## `nextCode`, then ask `cid` or `text` about each. A damaged map gives what can still
## be used and sets `repaired`.

import std/[algorithm, heapqueue, options, unicode]
import ../limits

const
  MaxCodeSpaces = 100 # every one is tried for each code of a string
  MaxCid = 0xFFFF

type
  CmapCode* = object ## One code of a string. `<41>` and `<0041>` are different codes.
    value*: uint32 ## The bytes, the first one most significant.
    size*: int ## Number of bytes, 1 to 4; 0 past the end of a string.
    valid*: bool ## The bytes lie in a code space range of the map.

  CodeSpace = object
    size: int
    low, high: array[4, byte]

  Entry[T] = object # keys hold a code's size above its value
    low, high: uint64
    first: uint64 # the key that `value` belongs to
    value: T

  CMap* {.acyclic.} = ref object ## A character map. It does not change once made.
    parent: CMap
    ownSpaces, spaces: seq[CodeSpace] # `spaces`: the ones strings are cut by
    cids: seq[Entry[int]] # sorted, none overlapping
    texts: seq[Entry[Slice[int]]] # the same; the value is a part of `pool`
    pool: string
    useName: string
    mode: int # /WMode, or -1 when the map has none
    damaged, guessed: bool

  TokenKind = enum
    tkEnd
    tkString
    tkName
    tkNumber
    tkWord
    tkOpen
    tkClose
    tkDict # `<<` or `>>`
    tkOther
    tkBad # a string that does not end, or a hex string holding other bytes

  Token = object
    kind: TokenKind
    start, stop: int # the content, without delimiters
    hex: bool

  Block = enum
    CodeSpaceBlock = "codespacerange"
    CidCharBlock = "cidchar"
    CidRangeBlock = "cidrange"
    BfCharBlock = "bfchar"
    BfRangeBlock = "bfrange"

  Reader = object
    pos: int
    maxEntries, maxTextBytes, entries: int
    spaces: seq[CodeSpace]
    cids: seq[Entry[int]]
    texts: seq[Entry[Slice[int]]]
    pool, useName: string
    mode: int
    began, ended: bool
    passed: bool # something of the map was not read as a part of a CMap and used
    mended: bool # a value was read in a way the format does not give

const
  Blanks = {0'u8, 9, 10, 12, 13, 32}
  Delimiters = {
    byte('('),
    byte(')'),
    byte('<'),
    byte('>'),
    byte('['),
    byte(']'),
    byte('{'),
    byte('}'),
    byte('/'),
    byte('%'),
  }
  HexDigits = {byte('0') .. byte('9'), byte('A') .. byte('F'), byte('a') .. byte('f')}
  NumberBytes = {byte('0') .. byte('9'), byte('+'), byte('-'), byte('.')}

# Tokens

proc skipBlanks(data: openArray[byte], pos: var int) =
  while pos < data.len and (data[pos] in Blanks or data[pos] == byte('%')):
    if data[pos] == byte('%'):
      while pos < data.len and data[pos] notin {10'u8, 13}:
        inc pos
    else:
      inc pos

proc scanHex(data: openArray[byte], pos: var int): Token =
  inc pos
  result = Token(kind: tkString, start: pos, hex: true)
  while pos < data.len and data[pos] != byte('>'):
    if data[pos] notin HexDigits + Blanks:
      result.kind = tkBad
    inc pos
  result.stop = pos
  if pos < data.len:
    inc pos
  else:
    result.kind = tkBad

proc scanLiteral(data: openArray[byte], pos: var int): Token =
  inc pos
  result = Token(kind: tkString, start: pos)
  var depth = 1
  while pos < data.len and depth > 0:
    if data[pos] == byte('\\'):
      inc pos
    elif data[pos] == byte('('):
      inc depth
    elif data[pos] == byte(')'):
      dec depth
    inc pos
  if depth == 0:
    result.stop = pos - 1
  else:
    result.kind = tkBad
    pos = data.len

proc scanRegular(data: openArray[byte], pos: var int, kind: TokenKind): Token =
  result = Token(kind: kind, start: pos)
  var numeric = true
  while pos < data.len and data[pos] notin Blanks + Delimiters:
    numeric = numeric and data[pos] in NumberBytes
    inc pos
  result.stop = pos
  if kind == tkWord and numeric:
    result.kind = tkNumber

proc nextToken(data: openArray[byte], pos: var int): Token =
  skipBlanks(data, pos)
  if pos >= data.len:
    result = Token(kind: tkEnd, start: pos, stop: pos)
  else:
    let c = char(data[pos])
    let doubled = pos + 1 < data.len and data[pos + 1] == data[pos]
    if c == '<' and not doubled:
      result = scanHex(data, pos)
    elif c == '(':
      result = scanLiteral(data, pos)
    elif c == '/':
      inc pos
      result = scanRegular(data, pos, tkName)
    elif byte(c) notin Delimiters:
      result = scanRegular(data, pos, tkWord)
    else:
      let kind =
        if c == '[':
          tkOpen
        elif c == ']':
          tkClose
        elif c in {'<', '>'} and doubled:
          tkDict
        else:
          tkOther
      pos += (if c in {'<', '>'} and doubled: 2 else: 1)
      result = Token(kind: kind, start: pos, stop: pos)

func chars(data: openArray[byte], t: Token): string =
  result = newString(t.stop - t.start)
  for i in 0 ..< result.len:
    result[i] = char(data[t.start + i])

func hexBytes(data: openArray[byte], t: Token, odd: var bool): string =
  var high = -1
  for i in t.start ..< t.stop:
    if data[i] in HexDigits:
      let c = int(data[i])
      let digit =
        if c <= int('9'):
          c - int('0')
        else:
          (c or 0x20) - int('a') + 10
      if high < 0:
        high = digit
      else:
        result.add char(high * 16 + digit)
        high = -1
  if high >= 0: # PDF reads a missing last digit as zero
    result.add char(high * 16)
    odd = true

proc addEscape(result: var string, data: openArray[byte], i: var int, stop: int) =
  ## Reads what follows a backslash; `i` is left on the last byte used.
  let c = char(data[i])
  case c
  of 'n':
    result.add '\n'
  of 'r':
    result.add '\r'
  of 't':
    result.add '\t'
  of 'b':
    result.add '\b'
  of 'f':
    result.add '\f'
  of '0' .. '7':
    var value = int(c) - int('0')
    var digits = 1
    while digits < 3 and i + 1 < stop and char(data[i + 1]) in {'0' .. '7'}:
      inc i
      inc digits
      value = value * 8 + int(data[i]) - int('0')
    result.add char(value and 0xFF)
  of '\r': # a backslash before a line end joins the lines
    if i + 1 < stop and data[i + 1] == 10:
      inc i
  of '\n':
    discard
  else:
    result.add c

func literalBytes(data: openArray[byte], t: Token): string =
  var i = t.start
  while i < t.stop:
    if data[i] == byte('\\') and i + 1 < t.stop:
      inc i
      result.addEscape(data, i, t.stop)
    else:
      result.add char(data[i])
    inc i

# Entries

func key(size: int, value: uint32): uint64 =
  (uint64(size) shl 32) or uint64(value)

proc bytes(r: var Reader, data: openArray[byte], t: Token): string =
  if t.kind != tkBad: # a bad one keeps its place in an entry but gives nothing
    if t.hex:
      var odd = false
      result = hexBytes(data, t, odd)
      r.mended = r.mended or odd
    else:
      result = literalBytes(data, t)

proc code(r: var Reader, data: openArray[byte], t: Token): Option[CmapCode] =
  let raw = r.bytes(data, t)
  if raw.len in 1 .. 4:
    var code = CmapCode(size: raw.len)
    for c in raw:
      code.value = (code.value shl 8) or uint32(c)
    result = some(code)

proc expect(
    r: var Reader, data: openArray[byte], kinds: set[TokenKind]
): Option[Token] =
  ## Takes the next token if it is of one of `kinds`; else leaves it.
  var pos = r.pos
  let t = nextToken(data, pos)
  if t.kind in kinds:
    r.pos = pos
    result = some(t)

proc count(r: var Reader) =
  if r.entries >= r.maxEntries:
    raise limitError("maxEntries")
  inc r.entries

proc codeRange(
    r: var Reader, data: openArray[byte], first: Token
): Option[(CmapCode, CmapCode)] =
  ## Reads the second code of a range. A range that cannot be used gives none.
  let second = r.expect(data, {tkString, tkBad})
  if second.isSome:
    let low = r.code(data, first)
    let high = r.code(data, second.get)
    if low.isSome and high.isSome and low.get.size == high.get.size and
        low.get.value <= high.get.value:
      result = some((low.get, high.get))

# Each of the following readers of an entry gives true only where it has stored the
# entry: every other way out of it tells that something was passed over.

proc readSpace(r: var Reader, data: openArray[byte], first: Token): bool =
  let second = r.expect(data, {tkString, tkBad})
  if second.isSome:
    let low = r.bytes(data, first)
    let high = r.bytes(data, second.get)
    var space = CodeSpace(size: low.len)
    var usable = low.len in 1 .. 4 and high.len == low.len
    if usable:
      for i in 0 ..< low.len:
        space.low[i] = byte(low[i])
        space.high[i] = byte(high[i])
        usable = usable and low[i] <= high[i]
    if usable and r.spaces.len < MaxCodeSpaces:
      r.count()
      r.spaces.add space
      result = true

proc number(data: openArray[byte], t: Token): int =
  ## A whole number up to `MaxCid`; anything else gives -1.
  result = if t.stop > t.start: 0 else: -1
  for i in t.start ..< t.stop:
    if result >= 0 and char(data[i]) in {'0' .. '9'}:
      result = result * 10 + int(data[i]) - int('0')
      if result > MaxCid:
        result = -1
    else:
      result = -1

proc readCid(r: var Reader, data: openArray[byte], first: Token, isRange: bool): bool =
  var span = none((CmapCode, CmapCode))
  if isRange:
    span = r.codeRange(data, first)
  else:
    let code = r.code(data, first)
    if code.isSome:
      span = some((code.get, code.get))
  let value = r.expect(data, {tkNumber})
  if span.isSome and value.isSome:
    let (low, high) = span.get
    let cid = number(data, value.get)
    # A number that the data ends in may have lost digits.
    if cid >= 0 and value.get.stop < data.len:
      let room = uint32(MaxCid - cid)
      r.mended = r.mended or high.value - low.value > room # the range is clipped
      let last = low.value + min(high.value - low.value, room)
      let start = key(low.size, low.value)
      r.count()
      r.cids.add Entry[int](
        low: start, high: key(low.size, last), first: start, value: cid
      )
      result = true

proc addUtf8(pool: var string, utf16: string): bool =
  ## Appends big-endian UTF-16 as UTF-8. False for a lone surrogate or an odd length.
  func unit(i: int): int =
    (int(utf16[i]) shl 8) or int(utf16[i + 1])

  result = utf16.len mod 2 == 0
  var i = 0
  while result and i < utf16.len:
    var scalar = unit(i)
    i += 2
    if scalar in 0xD800 .. 0xDBFF and i < utf16.len and unit(i) in 0xDC00 .. 0xDFFF:
      scalar = 0x10000 + ((scalar - 0xD800) shl 10) + (unit(i) - 0xDC00)
      i += 2
    if scalar in 0xD800 .. 0xDFFF:
      result = false
    else:
      pool.add $Rune(scalar)

proc addText(r: var Reader, data: openArray[byte], t: Token, low, high: uint64): bool =
  ## Maps the codes `low .. high` to the string `t`, counting up from `low`.
  var utf16 = r.bytes(data, t)
  if utf16.len == 1: # some writers give one byte for a character below U+0100
    utf16 = "\0" & utf16
    r.mended = true
  let start = r.pool.len
  if r.pool.addUtf8(utf16):
    if r.pool.len > r.maxTextBytes:
      raise limitError("maxTextBytes")
    r.count()
    r.texts.add Entry[Slice[int]](
      low: low, high: high, first: low, value: start .. r.pool.high
    )
    result = true
  else:
    r.pool.setLen(start)

proc readBfChar(r: var Reader, data: openArray[byte], first: Token): bool =
  let code = r.code(data, first)
  # A glyph name is allowed here by the format; it is left out.
  let target = r.expect(data, {tkString, tkName, tkBad})
  if code.isSome and target.isSome and target.get.kind == tkString:
    let at = key(code.get.size, code.get.value)
    result = r.addText(data, target.get, at, at)

proc readTextArray(r: var Reader, data: openArray[byte], low, high: uint64): bool =
  ## Reads the strings after `[`, one for each code from `low` on. True when `]`
  ## ends them and every code of the range has got its string.
  var at = low
  var stored = 0'u64
  var open = true
  while open:
    var pos = r.pos
    let t = nextToken(data, pos)
    if t.kind in {tkWord, tkEnd}:
      open = false
    else:
      r.pos = pos
      if t.kind == tkClose:
        open = false
        result = stored == at - low and at == high + 1
      else:
        if t.kind == tkString and at <= high:
          stored += uint64(ord(r.addText(data, t, at, at)))
        inc at

proc readBfRange(r: var Reader, data: openArray[byte], first: Token): bool =
  let span = r.codeRange(data, first)
  let target = r.expect(data, {tkString, tkOpen, tkBad})
  if target.isSome:
    var low = 1'u64
    var high = 0'u64 # an unusable range: its array is read and dropped
    if span.isSome:
      low = key(span.get[0].size, span.get[0].value)
      high = key(span.get[1].size, span.get[1].value)
    if target.get.kind == tkOpen:
      let whole = r.readTextArray(data, low, high)
      result = whole and span.isSome
    elif span.isSome and target.get.kind == tkString:
      result = r.addText(data, target.get, low, high)

proc readEntry(r: var Reader, data: openArray[byte], kind: Block, first: Token): bool =
  if first.kind in {tkString, tkBad}:
    result =
      case kind
      of CodeSpaceBlock:
        r.readSpace(data, first)
      of CidCharBlock:
        r.readCid(data, first, isRange = false)
      of CidRangeBlock:
        r.readCid(data, first, isRange = true)
      of BfCharBlock:
        r.readBfChar(data, first)
      of BfRangeBlock:
        r.readBfRange(data, first)

proc readBlock(r: var Reader, data: openArray[byte], kind: Block): bool =
  ## Reads the entries of a block. True when each was stored and the block's own end
  ## word follows them; another word ends the block too and is left for the caller.
  var entries, stored = 0
  var open = true
  while open:
    var pos = r.pos
    let first = nextToken(data, pos)
    if first.kind in {tkWord, tkEnd}:
      open = false
      if chars(data, first) == "end" & $kind:
        r.pos = pos
        result = stored == entries
    else:
      r.pos = pos
      inc entries
      stored += ord(r.readEntry(data, kind, first))

proc skipBlock(r: var Reader, data: openArray[byte], endWord: string): bool =
  ## Passes over the strings and numbers of a block that is not used. True when its own
  ## end word follows them; any other token is left for the caller.
  var open = true
  while open:
    var pos = r.pos
    let t = nextToken(data, pos)
    open = t.kind in {tkString, tkNumber}
    result = t.kind == tkWord and chars(data, t) == endWord
    if open or result:
      r.pos = pos

func inside(r: Reader): bool =
  ## Between `begincmap` and `endcmap`.
  r.began and not r.ended

proc readWord(r: var Reader, data: openArray[byte], word: string, last: Token): bool =
  ## Reads what the operator `word` stands for. True when it is a part of a CMap and
  ## was used whole.
  case word
  of "begincmap":
    result = not r.began
    r.began = true
  of "endcmap":
    result = r.inside
    r.ended = true
  of "usecmap":
    if last.kind == tkName:
      let name = chars(data, last)
      result = name.len > 0 and r.useName.len == 0 # a map has one parent: the last
      r.useName = name
  of "def", "dict", "dup", "begin", "end":
    result = true # PostScript that fills the map's dictionary
  of "CIDSystemInfo":
    result = true # common writers leave out the slash of this name
  of "beginnotdefchar", "beginnotdefrange": # what to show for a code without a glyph
    result = r.skipBlock(data, "end" & word.substr(5))
  else:
    result = not r.inside # the PostScript around a map is not judged
    for kind in Block:
      if word == "begin" & $kind:
        result = r.readBlock(data, kind)

proc readWMode(r: var Reader, data: openArray[byte], last: var Token): bool =
  let value = r.expect(data, {tkNumber})
  if value.isSome:
    # The number stands last now: the name before it is no parent for `usecmap`.
    last = value.get
    let mode = number(data, value.get)
    if mode in 0 .. 1:
      r.mode = mode
      result = true

proc readAll(r: var Reader, data: openArray[byte]) =
  ## Reads every token. The one place that notes what was passed over: a token is
  ## either read as a part of a CMap, and used, or `passed` is set.
  var last = Token(kind: tkEnd)
  var t = nextToken(data, r.pos)
  while t.kind != tkEnd:
    let used =
      case t.kind
      of tkName:
        chars(data, t) != "WMode" or r.readWMode(data, t)
      of tkWord:
        r.readWord(data, chars(data, t), last)
      of tkNumber, tkOpen, tkClose, tkDict: # the operands of a definition
        true
      of tkString: # a hex string outside a block is an entry that lost its block
        not t.hex
      of tkOther:
        not r.inside
      of tkBad, tkEnd:
        false
    if not used:
      r.passed = true
    last = t
    t = nextToken(data, r.pos)

# Building the map

func flatten[T](entries: seq[Entry[T]]): seq[Entry[T]] =
  ## Sorts the entries and cuts them apart where they overlap; a later one wins.
  var order = newSeq[(uint64, int)](entries.len)
  for i, entry in entries:
    order[i] = (entry.low, i)
  order.sort()
  var active: HeapQueue[int] # negated indices: the latest entry comes first
  var next = 0
  var at = 0'u64
  while next < order.len or active.len > 0:
    if active.len == 0:
      at = max(at, order[next][0])
    while next < order.len and order[next][0] <= at:
      active.push(-order[next][1])
      inc next
    while active.len > 0 and entries[-active[0]].high < at:
      discard active.pop()
    if active.len > 0:
      var piece = entries[-active[0]]
      piece.low = at
      if next < order.len:
        piece.high = min(piece.high, order[next][0] - 1)
      result.add piece
      at = piece.high + 1

func guessSpaces(r: Reader): seq[CodeSpace] =
  ## Code space ranges for a map without them, from the lengths of its entries. With
  ## several lengths, each takes the first bytes that its own entries use.
  var lowest, highest: array[1 .. 4, int]
  for size in 1 .. 4:
    lowest[size] = 256
  template see(entry: untyped) =
    let size = int(entry.low shr 32)
    let shift = 8 * (size - 1)
    lowest[size] = min(lowest[size], int((entry.low and 0xFFFF_FFFF'u64) shr shift))
    highest[size] = max(highest[size], int((entry.high and 0xFFFF_FFFF'u64) shr shift))

  for entry in r.cids:
    see(entry)
  for entry in r.texts:
    see(entry)
  var lengths = 0
  for size in 1 .. 4:
    lengths += ord(lowest[size] < 256)
  for size in 1 .. 4:
    if lowest[size] < 256:
      var space = CodeSpace(size: size, high: [255'u8, 255, 255, 255])
      if lengths > 1:
        space.low[0] = byte(lowest[size])
        space.high[0] = byte(highest[size])
      result.add space

proc parseCmap*(data: openArray[byte], maxEntries, maxTextBytes: int): CMap =
  ## Reads an Encoding or ToUnicode CMap from its decoded bytes.
  ##
  ## `maxEntries` bounds the code space ranges, mappings and array elements taken
  ## together, and `maxTextBytes` the UTF-8 bytes of all Unicode targets; passing
  ## either raises `PdfLimitError`. A range counts as one entry, whatever its width.
  ## Raises `PdfSyntaxError` when the data holds nothing of a CMap.
  ##
  ## What cannot be used is left out and `repaired` is set, also for a glyph name as
  ## Unicode target. Notdef mappings are not read, which does not set it.
  var r = Reader(maxEntries: maxEntries, maxTextBytes: maxTextBytes, mode: -1)
  r.readAll(data)
  if not r.began and r.entries == 0 and r.useName.len == 0:
    raise syntaxError(0, "no character map")
  result = CMap(
    useName: r.useName,
    mode: r.mode,
    damaged: r.passed or r.mended or not r.ended,
    cids: flatten(r.cids),
    texts: flatten(r.texts),
  )
  result.ownSpaces = r.spaces
  result.spaces = r.spaces
  if r.spaces.len == 0:
    result.spaces = guessSpaces(r)
    result.guessed = result.spaces.len > 0 and r.useName.len == 0
  result.pool = move(r.pool)

func predefinedCmap*(name: string): Option[CMap] =
  ## The maps `Identity-H` and `Identity-V`: two-byte codes, each its own CID, with
  ## no Unicode. Other names give none.
  if name in ["Identity-H", "Identity-V"]:
    let space = CodeSpace(size: 2, high: [255'u8, 255, 0, 0])
    let start = key(2, 0)
    result = some(
      CMap(
        ownSpaces: @[space],
        spaces: @[space],
        cids: @[Entry[int](low: start, high: key(2, 0xFFFF), first: start)],
        mode: ord(name == "Identity-V"),
      )
    )

func withParent*(cmap, parent: CMap): CMap =
  ## A copy of `cmap` that uses `parent`, the map that `usecmap` names, for what it
  ## does not say itself. Code space ranges of both apply.
  result = CMap()
  result[] = cmap[]
  result.parent = parent
  var spaces = cmap.ownSpaces
  for space in parent.spaces:
    if spaces.len < MaxCodeSpaces:
      spaces.add space
    else:
      result.damaged = true
  result.guessed = spaces.len == 0 and result.spaces.len > 0
  if spaces.len > 0:
    result.spaces = spaces

# Asking the map

func usecmap*(cmap: CMap): string =
  ## The name of the map this one builds on, or "". Load it and call `withParent`.
  cmap.useName

func wmode*(cmap: CMap): int =
  ## 0 for horizontal writing, 1 for vertical.
  var map = cmap
  while map.mode < 0 and map.parent != nil:
    map = map.parent
  result = max(map.mode, 0)

func repaired*(cmap: CMap): bool =
  ## Something of this map or its parents was left out, mended or guessed. False only
  ## when the data runs from `begincmap` to `endcmap`, everything between them was read
  ## as a part of a CMap and used as written, and no code space range was guessed.
  ## Definitions under names that a CMap does not need, and notdef mappings, are passed
  ## over without setting it.
  result = cmap.damaged or cmap.guessed or (cmap.parent != nil and cmap.parent.repaired)

func matching(space: CodeSpace, text: openArray[byte], pos: int): int =
  ## How many bytes from `pos` on fit the start of the range.
  while result < space.size and pos + result < text.len and
      text[pos + result] >= space.low[result] and
      text[pos + result] <= space.high[result]
  :
    inc result

func nextCode*(cmap: CMap, text: openArray[byte], pos: int): CmapCode =
  ## The code at `pos`; the next one starts at `pos + result.size`. Bytes that fit no
  ## code space range give a code that is not `valid`, of the length of the range they
  ## fit furthest (the shortest of those). Past the end of `text` the size is 0.
  if pos >= 0 and pos < text.len:
    var size, matched = 0
    var found = false
    for space in cmap.spaces:
      let n = space.matching(text, pos)
      let full = n == space.size
      let better =
        if full != found:
          full
        elif full or n == matched:
          size == 0 or space.size < size
        else:
          n > matched
      if better:
        size = space.size
        matched = n
        found = full
    result.valid = found
    result.size = min(max(size, 1), text.len - pos)
    for i in pos ..< pos + result.size:
      result.value = (result.value shl 8) or uint32(text[i])

func find[T](entries: seq[Entry[T]], at: uint64): int =
  ## The index of the entry that holds `at`, or -1.
  func byLow(entry: Entry[T], at: uint64): int =
    cmp(entry.low, at)

  result = entries.upperBound(at, byLow) - 1
  if result >= 0 and entries[result].high < at:
    result = -1

func cid*(cmap: CMap, code: CmapCode): Option[int] =
  ## The CID of a code, or none. CID 0 is an answer like any other.
  let at = key(code.size, code.value)
  var map = cmap
  while map != nil and result.isNone:
    let i = map.cids.find(at)
    if i >= 0:
      result = some(map.cids[i].value + int(at - map.cids[i].first))
    map = map.parent

func counted(target: string, steps: uint64): Option[string] =
  ## `target` with its last character moved `steps` further, or none if that leaves
  ## Unicode's characters.
  if steps == 0:
    result = some(target)
  elif target.len > 0:
    var start = target.high
    while start > 0 and (uint8(target[start]) and 0xC0) == 0x80:
      dec start
    let scalar = uint64(int(target.runeAt(start))) + steps
    if scalar <= 0x10FFFF and scalar notin 0xD800'u64 .. 0xDFFF'u64:
      result = some(target.substr(0, start - 1) & $Rune(int(scalar)))

func text*(cmap: CMap, code: CmapCode): Option[string] =
  ## The Unicode text of a code as UTF-8, or none. It may be several characters. A
  ## range counts its text up from its first code; a code whose counted text is no
  ## Unicode character (a surrogate, or past U+10FFFF) gives none, and that does not
  ## set `repaired`.
  let at = key(code.size, code.value)
  var map = cmap
  while map != nil:
    let i = map.texts.find(at)
    if i >= 0:
      let part = map.texts[i].value
      return counted(map.pool.substr(part.a, part.b), at - map.texts[i].first)
    map = map.parent
