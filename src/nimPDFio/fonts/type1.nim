## Reads the inside of a Type 1 font: its glyphs' names, its built-in encoding, and the
## programs of its glyphs and subroutines.
##
## The data is a PDF's FontFile, or a .pfa or .pfb file. Of a FontFile, /Length1 to /Length3
## are not needed: the font's own words say where its parts begin and end. Only the programs
## of the glyphs are required. What is damaged or missing beside them is left out or replaced,
## and named in `Type1Font.damagedParts`.
##
## A Type 1 font is a PostScript program. It is not run: the module looks for the words that
## all such fonts use, and takes what stands behind them. So it does not see
## - what the font computes, such as an encoding that is copied from another one and changed;
## - conditions: of the lists of programs that a font has for different devices, the first one
##   counts;
## - the hints and the widths outside of the glyphs' programs, and what a multiple master font
##   says of its designs;
## - words in a string, a procedure or a comment. A string or a procedure that never ends does
##   not hide what follows it.
## The programs themselves are not run or checked either.

import std/[algorithm, options, strutils, tables]
import ../[geometry, limits]
import ./[cffdata, encodings, type1scan]

type
  Type1Font* = object ## One Type 1 font.
    fontName*: string ## The PostScript name, in the font's own bytes.
    glyphCount*: int ## Glyph 0 is always .notdef, also when the font does not have it.
    fontMatrix*: Matrix
      ## From the units of the glyphs' programs to em units, 1.0 being the font size. It
      ## scales by 1/1000 when the font gives none that can be used.
    xMin*, yMin*, xMax*, yMax*: float64
      ## The box around all glyphs in the font's units. All zero when the font has none.
    damagedParts*: seq[string]
      ## The parts that are damaged or missing and yet did not raise, each once: "segments"
      ## (the lengths in a .pfb file), "FontName", "FontMatrix", "FontBBox", "Encoding",
      ## "lenIV", "Subrs" and "CharStrings".
      ##
      ## "FontMatrix" is also listed when the font has two of them, the last of which counts,
      ## "Encoding" when it is none that can be read, and the standard one stands in, "Subrs"
      ## and "CharStrings" when more than one list has programs, and "CharStrings" when a name
      ## stands for two glyphs, there are more glyphs than the font says, or .notdef is not
      ## one of them. A subroutine that the font leaves out is no damage, and neither is a
      ## code whose glyph it does not have.
    text: string ## The whole font. The programs in it are still encrypted.
    names: seq[string] ## Of each glyph.
    programs: seq[Slice[int]] ## Of each glyph. Empty when damage hides it.
    byName: seq[tuple[name: string, glyph: int32]] ## In order, for a quick search.
    subrs: Table[int, Slice[int]]
    codes: array[256, int32] ## The glyph of each code.
    codeNames: seq[string] ## The name at each code, empty for .notdef.
    cut: bool ## Whether the data ends inside the list of the glyphs' programs.
    lenIV: int ## The random bytes before each program, or -1 when none is encrypted.

  CodeNames = array[256, string]
    ## The name of the glyph at each code, empty for .notdef.

  ProgramRead = enum
    prNone ## The tokens do not announce a program.
    prCut ## The font ends inside the program, or its length is none.
    prWhole

  ProgramList = object ## What is known while a list of programs is read.
    closing: string ## The word after the first program. Sound fonts repeat it.
    lost: bool ## Whether the next subroutine has to be found first.
    damaged: bool

const
  Notdef = ".notdef"
  FontKey = 55665'u32 ## Starts the encryption of the font's second part.
  ProgramKey = 4330'u32 ## Starts the encryption of a program.
  HeaderSize = 6 ## Bytes before each segment of a .pfb file.
  LeadBytes = 4 ## Random bytes at the start of the second part.
  DefaultLenIV = 4
  MaxSubrs = 65536 ## A PostScript array holds no more.
  DefaultMatrix: Matrix = [0.001, 0, 0, 0.001, 0, 0]
  NoBytes = 0 .. -1

proc addDamage(f: var Type1Font, part: string) =
  if part notin f.damagedParts:
    f.damagedParts.add part

# From the file to one text

func decrypted(key: var uint32, cipher: char): char {.inline.} =
  result = char(uint32(cipher) xor (key shr 8))
  key = ((uint32(cipher) + key) * 52845 + 22719) and 0xFFFF

func isSegment(text: string, pos: int, kinds: set[char]): bool =
  ## Whether a segment of a .pfb file, of one of `kinds`, begins at `pos`.
  pos + 1 < text.len and text[pos] == '\x80' and text[pos + 1] in kinds

proc joinSegments(text: var string): bool =
  ## Takes the segments' headers out of a .pfb file. Returns false when the lengths in them
  ## are wrong; from there on the text is left as it is.
  var pos = 0
  var size = 0
  result = true
  while result and pos + HeaderSize <= text.len and text.isSegment(pos, {'\1', '\2'}):
    var length = 0'i64
    for i in countdown(5, 2):
      length = length shl 8 or ord(text[pos + i])
    pos += HeaderSize
    result = length <= text.len - pos
    for _ in 1 .. min(length, text.len - pos):
      text[size] = text[pos]
      inc size
      inc pos
  if pos < text.len and not text.isSegment(pos, {'\3'}):
    result = false
    while pos < text.len:
      text[size] = text[pos]
      inc size
      inc pos
  text.setLen size

func hexValue(c: char): int =
  ## Returns -1 for a character that is no hexadecimal digit.
  case c
  of '0' .. '9':
    ord(c) - ord('0')
  of 'a' .. 'f':
    ord(c) - ord('a') + 10
  of 'A' .. 'F':
    ord(c) - ord('A') + 10
  else:
    -1

func isHex(text: string, start: int): bool =
  ## Whether the encrypted part is written in digits. The format keeps four digits from
  ## standing at the start of a part that is not.
  result = start + LeadBytes <= text.len
  if result:
    for i in start ..< start + LeadBytes:
      result = result and text[i].hexValue >= 0

proc joinDigits(text: var string, start: int) =
  ## Turns the hexadecimal digits from `start` on into bytes, up to what is no digit.
  var size = start
  var high = -1
  var pos = start
  while pos < text.len and (text[pos] in Blanks or text[pos].hexValue >= 0):
    let digit = text[pos].hexValue
    if digit >= 0:
      if high < 0:
        high = digit
      else:
        text[size] = char(high shl 4 or digit)
        inc size
        high = -1
    inc pos
  text.setLen size

proc findEncrypted(s: var Scanner): Slice[int] =
  ## Returns where the words `currentfile eexec` stand, and moves behind them. A pair inside
  ## a string or a procedure is not the font's. A group that does not end before the last
  ## "eexec" does not hide it: cipher text can hold a `)` or `}` that is not the group's end.
  # Looked for in the bytes, not in the tokens: those behind a `%` in a string are no comment.
  let bound = s.text.rfind("eexec")
  result = NoBytes
  var before = s.next
  while before.kind != tkEnd and result.len == 0:
    s.skipGroup(before, bound)
    let token = s.next
    if s.isWord(before, "currentfile") and s.isWord(token, "eexec"):
      result = before.start .. token.bytes.b
    before = token
  if result.len == 0:
    raise syntaxError(s.pos, "Type 1 font without eexec")

proc decryptPart(text: var string, start: int, segmentsDamaged: bool): int =
  ## Decrypts what follows the word eexec at `start`. Returns where the clear text begins,
  ## past the end of `text` when there is none.
  result = start
  while result < text.len and text[result] in {' ', '\t', '\r', '\n'}:
    inc result
  if segmentsDamaged and text.isSegment(result, {'\1', '\2'}):
    result += HeaderSize # A header that a wrong length has left here.
  if text.isHex(result):
    text.joinDigits(result)
  var key = FontKey
  for i in result ..< text.len:
    text[i] = decrypted(key, text[i])
  result += LeadBytes

# The clear part

proc readNumbers(s: var Scanner): Option[seq[float64]] =
  ## Reads `[1 2 3]` or `{1 2 3}`. Returns none when no list of numbers follows, and no numbers
  ## when something else stands in the list.
  let opening = s.next
  if s.isMark(opening, '[') or s.isMark(opening, '{'):
    var numbers: seq[float64] = @[]
    var token = s.next
    # In a multiple master font the lists of all designs stand in one more list.
    if token.kind != tkMark or s.isMark(token, ']') or s.isMark(token, '}'):
      var value = s.number(token)
      while value.isSome:
        numbers.add value.get
        token = s.next
        value = s.number(token)
      if not (s.isMark(token, ']') or s.isMark(token, '}')):
        numbers.setLen 0
        s.pos = token.start
      result = some(numbers)
    else:
      s.pos = token.start
  else:
    s.pos = opening.start

proc readMatrix(f: var Type1Font, s: var Scanner): bool =
  ## Returns whether the font has a matrix that can be used.
  let numbers = s.readNumbers
  if numbers.isSome:
    if numbers.get.len != 6:
      f.addDamage "FontMatrix"
    if numbers.get.len >= 6:
      var matrix = DefaultMatrix
      for i in 0 .. 5:
        matrix[i] = numbers.get[i]
      result = matrix.inverse.isSome
      if result:
        f.fontMatrix = matrix
      else:
        f.addDamage "FontMatrix"

proc readBox(f: var Type1Font, s: var Scanner): bool =
  ## Returns whether the font has a box that can be used.
  let numbers = s.readNumbers
  if numbers.isSome:
    if numbers.get.len != 4:
      f.addDamage "FontBBox"
    result = numbers.get.len >= 4
    if result:
      (f.xMin, f.yMin, f.xMax, f.yMax) =
        (numbers.get[0], numbers.get[1], numbers.get[2], numbers.get[3])

func namesOf(encoding: SimpleEncoding): CodeNames =
  for code, name in result.mpairs:
    name = encoding.glyphName(byte(code)).get("")

func latin1Names(): CodeNames =
  ## PostScript's ISOLatin1Encoding. It differs from Windows' encoding below 0xA0.
  result = namesOf(WinAnsiEncoding)
  for code in 0x7F .. 0x9F:
    result[code] = ""
  for (code, name) in {
    0x27: "quoteright",
    0x2D: "minus",
    0x60: "quoteleft",
    0x90: "dotlessi",
    0x91: "grave",
    0x92: "acute",
    0x93: "circumflex",
    0x94: "tilde",
    0x95: "macron",
    0x96: "breve",
    0x97: "dotaccent",
    0x98: "dieresis",
    0x9A: "ring",
    0x9B: "cedilla",
    0x9D: "hungarumlaut",
    0x9E: "ogonek",
    0x9F: "caron",
  }:
    result[code] = name

func expertNames(): CodeNames =
  for code, sid in PredefinedEncodings[1]:
    if sid > 0:
      result[code] = StandardStrings[sid]

proc setName(names: var CodeNames, code: int, name: string) =
  names[code] = if name == Notdef: "" else: name

proc passGroup(s: var Scanner, token: Token): bool =
  ## Moves past the string or the procedure that begins with `token`. Returns false when it
  ## begins none, or one that does not end.
  let start = s.pos
  s.skipGroup token
  result = s.pos > start

proc readCode(s: var Scanner, names: var CodeNames, count: int): bool =
  ## Reads the rest of `dup 65 /A put`. Returns whether it is sound.
  let codeToken = s.next
  let code = s.integer(codeToken)
  if code.isNone:
    s.pos = codeToken.start
  else:
    let name = s.next
    if name.kind != tkName:
      s.pos = name.start
    else:
      result = code.get in 0 ..< min(count, names.len)
      if result:
        names.setName(code.get, s[name])
      let put = s.next
      if not s.isWord(put, "put"):
        result = false
        s.pos = put.start

proc readCodes(s: var Scanner, names: var CodeNames, count: int): bool =
  ## Reads the codes of an array with `count` places, up to `def`. Returns whether they are
  ## sound. The loop that fills the array with .notdef is passed over.
  result = true
  var ended = false
  while not ended:
    let token = s.next
    case token.kind
    of tkEnd:
      result = false
      ended = true
    of tkWord:
      if s.isWord(token, "dup"):
        if not s.readCode(names, count):
          result = false
      else:
        ended = s.isWord(token, "def")
    of tkName:
      result = false
    of tkMark:
      if not s.passGroup(token) or not s.isMark(token, '{'):
        result = false

proc readNameList(s: var Scanner, names: var CodeNames): bool =
  ## Reads the rest of `[/.notdef /A]`. Returns whether it is sound. A name inside a string
  ## or a procedure is not a code. One that never ends is damage, and hides no name.
  result = true
  var code = 0
  var token = s.next
  while token.kind != tkEnd and not s.isMark(token, ']') and not s.isWord(token, "def"):
    if token.kind == tkName and code < names.len:
      names.setName(code, s[token])
      inc code
    elif not s.passGroup(token):
      result = false
    token = s.next
  result = result and s.isMark(token, ']')

proc readEncoding(f: var Type1Font, s: var Scanner, names: var CodeNames): bool =
  ## Returns whether the font has an encoding of a known form. Then `names` holds it.
  let token = s.next
  let count = s.integer(token)
  result = true
  if s.isWord(token, "StandardEncoding"):
    names = namesOf(StandardEncoding)
  elif s.isWord(token, "ISOLatin1Encoding"):
    names = latin1Names()
  elif s.isWord(token, "ExpertEncoding"):
    names = expertNames()
  elif count.isSome:
    names.reset
    if not s.readCodes(names, count.get):
      f.addDamage "Encoding"
  elif s.isMark(token, '['):
    names.reset
    if not s.readNameList(names):
      f.addDamage "Encoding"
  else:
    s.pos = token.start
    result = false

proc readClearPart(f: var Type1Font, s: var Scanner, names: var CodeNames) =
  ## Reads the font's dictionary. Of a key that comes twice the last one counts.
  var hasMatrix, hasBox, hasEncoding = false
  var token = s.next
  while token.kind != tkEnd:
    s.skipGroup token
    if s.isName(token, "FontName"):
      let name = s.next
      if name.kind == tkName:
        f.fontName = s[name]
      else:
        s.pos = name.start
    elif s.isName(token, "FontMatrix"):
      if f.readMatrix(s):
        if hasMatrix:
          f.addDamage "FontMatrix"
        hasMatrix = true
    elif s.isName(token, "FontBBox"):
      hasBox = f.readBox(s) or hasBox
    elif s.isName(token, "Encoding"):
      hasEncoding = f.readEncoding(s, names) or hasEncoding
    token = s.next
  if f.fontName.len == 0:
    f.addDamage "FontName"
  if not hasMatrix:
    f.addDamage "FontMatrix"
  if not hasBox:
    f.addDamage "FontBBox"
  if not hasEncoding:
    names = namesOf(StandardEncoding)
    f.addDamage "Encoding"

# The encrypted part

proc readProgram(s: var Scanner, bytes: var Slice[int]): ProgramRead =
  ## Reads a length, a word such as RD, one blank, and the bytes of the program. The word has
  ## another name in many fonts.
  bytes = NoBytes
  let lengthToken = s.next
  let length = s.integer(lengthToken)
  if length.isNone:
    s.pos = lengthToken.start
  else:
    let word = s.next
    if word.kind != tkWord or s.isWord(word, "def"):
      s.pos = word.start
    elif length.get notin 0 ..< s.stop - s.pos:
      result = prCut
    else:
      result = prWhole
      bytes = s.pos + 1 .. s.pos + length.get
      s.pos += 1 + length.get

proc readClosing(s: var Scanner, list: var ProgramList) =
  ## Reads the word after a program. When it is not the one after the first program, the
  ## length of the program was wrong.
  let token = s.next
  var sound = false
  if token.kind == tkWord and not s.isWord(token, "dup") and not s.isWord(token, "end"):
    if list.closing.len == 0:
      list.closing = s[token]
    sound = s.isWord(token, list.closing)
  else:
    s.pos = token.start
  list.lost = not sound
  if not sound:
    list.damaged = true

proc readSubr(
    f: var Type1Font, s: var Scanner, list: var ProgramList, count: int, keep: bool
): bool =
  ## Reads the rest of `dup 0 15 RD ... NP`. Returns whether there is a program.
  let indexToken = s.next
  let index = s.integer(indexToken)
  if index.isNone:
    s.pos = indexToken.start
    (list.lost, list.damaged) = (true, true)
  else:
    var bytes = NoBytes
    let read = s.readProgram(bytes)
    if read == prWhole:
      result = true
      s.readClosing(list)
    else:
      (list.lost, list.damaged) = (true, true)
    if index.get notin 0 ..< count:
      list.damaged = true
    if keep and read == prWhole and index.get in 0 ..< MaxSubrs:
      f.subrs[index.get] = bytes

proc readSubrs(f: var Type1Font, s: var Scanner) =
  ## Reads what follows /Subrs. It is no list where the font only asks for one.
  let countToken = s.next
  let count = s.integer(countToken)
  if count.isNone:
    s.pos = countToken.start
  else:
    let keep = f.subrs.len == 0
    var list = ProgramList()
    var hasProgram = false
    var token = s.next
    if s.isWord(token, "array"):
      token = s.next
      var ended = false
      while not ended:
        if token.kind == tkEnd:
          list.damaged = true
          ended = true
        elif s.isWord(token, "dup"):
          if f.readSubr(s, list, count.get, keep):
            hasProgram = true
        elif s.isName(token, "CharStrings"):
          ended = true
        elif s.integer(token).isSome and not list.lost:
          (list.lost, list.damaged) = (true, true)
        elif not list.lost and not s.isWord(token, "put"):
          ended = true
        if not ended:
          token = s.next
    s.pos = token.start
    if list.damaged or (hasProgram and not keep):
      f.addDamage "Subrs"

proc addGlyph(f: var Type1Font, name: string, program: Slice[int], maxGlyphs: int) =
  if name == Notdef and f.programs[0].len == 0:
    f.programs[0] = program
  else:
    f.names.add name
    f.programs.add program
  if f.names.len > maxGlyphs:
    raise limitError("maxGlyphs")

proc readCharstrings(f: var Type1Font, s: var Scanner, maxGlyphs: int) =
  ## Reads what follows /CharStrings, up to `end`. It is no list where the font only asks for
  ## one.
  let countToken = s.next
  let count = s.integer(countToken)
  if count.isNone:
    s.pos = countToken.start
  else:
    let keep = f.names.len == 1 and f.programs[0].len == 0
    var list = ProgramList()
    var found = 0
    var cut = false
    var token = s.next
    if s.isWord(token, "dict"):
      token = s.next
      while token.kind != tkEnd and not s.isWord(token, "end"):
        if token.kind == tkName:
          var bytes = NoBytes
          let read = s.readProgram(bytes)
          if read == prWhole:
            s.readClosing(list)
          else:
            list.damaged = true
          cut = cut or read == prCut
          if read != prNone:
            inc found
            if keep:
              f.addGlyph(s[token], bytes, maxGlyphs)
        token = s.next
      if token.kind == tkEnd or found > count.get:
        list.damaged = true
      # Without a program that is cut, a full list lacks no more than its last word.
      if keep and token.kind == tkEnd and (cut or found < count.get):
        f.cut = true
    else:
      s.pos = token.start
    if list.damaged or (found > 0 and not keep):
      f.addDamage "CharStrings"

proc readLenIV(f: var Type1Font, s: var Scanner) =
  let token = s.next
  let number = s.number(token)
  if number.isSome:
    f.lenIV = int(clamp(number.get, -1, float64(high(int32))))
  else:
    f.addDamage "lenIV"
    s.pos = token.start

proc readPrivatePart(f: var Type1Font, s: var Scanner, maxGlyphs: int) =
  var token = s.next
  while token.kind != tkEnd:
    s.skipGroup token
    if s.isName(token, "lenIV"):
      f.readLenIV(s)
    elif s.isName(token, "Subrs"):
      f.readSubrs(s)
    elif s.isName(token, "CharStrings"):
      f.readCharstrings(s, maxGlyphs)
    token = s.next

proc hideShortPrograms(f: var Type1Font) =
  ## Leaves out the glyphs' programs in which nothing stands after the random bytes, and the
  ## subroutines that are shorter than those.
  for bytes in f.programs.mitems:
    if bytes.len <= max(f.lenIV, 0):
      bytes = NoBytes
      f.addDamage "CharStrings"
  for bytes in f.subrs.mvalues:
    if bytes.len < f.lenIV:
      bytes = NoBytes
      f.addDamage "Subrs"

# What callers ask

func program(f: Type1Font, bytes: Slice[int]): string =
  if f.lenIV < 0:
    result = f.text[bytes]
  else:
    # The bytes of a hidden program are fewer than the random ones.
    result = newString(max(bytes.len - f.lenIV, 0))
    var key = ProgramKey
    for i in 0 ..< bytes.len:
      let clear = decrypted(key, f.text[bytes.a + i])
      if i >= f.lenIV:
        result[i - f.lenIV] = clear

func glyphName*(f: Type1Font, glyph: Natural): string =
  ## The glyph's name, empty when the font has no such glyph.
  if glyph < f.names.len:
    result = f.names[glyph]

func glyphOf*(f: Type1Font, name: string): int =
  ## Finds the first glyph with the name. Returns 0 when there is none.
  let at = f.byName.lowerBound((name, 0'i32))
  if at < f.byName.len:
    if f.byName[at].name == name:
      result = int(f.byName[at].glyph)

func glyphOf*(f: Type1Font, code: byte): int {.inline.} =
  ## Finds the glyph of a code in the font's built-in encoding. Returns 0 when there is none.
  int(f.codes[code])

func codeName*(f: Type1Font, code: byte): string =
  ## The name at a code of the font's built-in encoding, also when the font has no glyph of
  ## that name. Empty when the encoding leaves the code out or gives it .notdef.
  f.codeNames[code]

func isCut*(f: Type1Font): bool {.inline.} =
  ## Whether the data ends before the programs of all glyphs. The last ones are missing then.
  f.cut

func charstring*(f: Type1Font, glyph: Natural): string =
  ## Decrypts the glyph's program. It is empty when the font has no such glyph, or damage
  ## hides its program.
  if glyph < f.programs.len:
    result = f.program(f.programs[glyph])

func subr*(f: Type1Font, index: int): string =
  ## Decrypts a subroutine. A program calls it by this number, without a bias. The result is
  ## empty when the font has none with the number, or damage hides it: see `hasSubr`.
  if index in f.subrs:
    result = f.program(f.subrs.getOrDefault(index))

func hasSubr*(f: Type1Font, index: int): bool =
  ## Whether the font has a subroutine with the number that damage does not hide. It can be
  ## empty.
  if index in f.subrs:
    result = f.subrs.getOrDefault(index).len >= f.lenIV # A hidden one is shorter.

proc sortNames(f: var Type1Font) =
  for glyph, name in f.names:
    f.byName.add (name, int32(glyph))
  f.byName.sort()
  for i in 1 .. f.byName.high:
    if f.byName[i].name == f.byName[i - 1].name:
      f.addDamage "CharStrings"

proc parseType1*(data: sink string, maxGlyphs: Natural): Type1Font =
  ## Reads a font and keeps `data`, in which it decrypts the font's second part.
  ##
  ## Damage that leaves programs of glyphs does not raise: see `Type1Font.damagedParts`.
  ##
  ## Raises `PdfSyntaxError` when the data is no Type 1 font, or no program of a glyph can be
  ## found, and `PdfLimitError` for more than `maxGlyphs` glyphs, .notdef among them.
  result = Type1Font(
    fontMatrix: DefaultMatrix,
    lenIV: DefaultLenIV,
    names: @[Notdef],
    programs: @[NoBytes],
  )
  var s = Scanner(text: ensureMove(data))
  if s.text.isSegment(0, {'\1', '\2'}) and not s.text.joinSegments:
    result.addDamage "segments"
  s.moveTo(0, s.text.len)
  let words = s.findEncrypted
  let start = s.text.decryptPart(words.b + 1, "segments" in result.damagedParts)
  var names: CodeNames
  s.moveTo(0, words.a)
  result.readClearPart(s, names)
  s.moveTo(start, s.text.len)
  result.readPrivatePart(s, maxGlyphs)
  result.hideShortPrograms()
  result.text = move(s.text)
  result.glyphCount = result.names.len
  var hasProgram = false
  for bytes in result.programs:
    hasProgram = hasProgram or bytes.len > 0
  if not hasProgram:
    raise syntaxError(start, "Type 1 font without CharStrings")
  result.sortNames()
  for code, name in names:
    if name.len > 0:
      result.codes[code] = int32(result.glyphOf(name))
  result.codeNames = @names
