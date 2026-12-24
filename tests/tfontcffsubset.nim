## Cuts CFF fonts, built byte by byte or installed, down to a few glyphs.
## Before the module existed, importing it failed. Removing any one of its checks fails a block
## below: the glyph's number in onlyTheGlyphsNamed; noting a call in subroutines; a private
## dictionary, or a list of subroutines, written once for all in sharedDictionaries; the parts,
## the damage of a part, a part that has parts and one that is being read in accents; the end
## of the program, an empty program and a missing subroutine in damagedGlyphs; the kind of
## programs in type1Programs; the shorter form and the missing names in charsets; the whole
## table in encodings and cutEncoding, the glyph without a name in cutEncoding and the bound on
## codes in cutEncodingOfAllCodes; the other font in severalFonts; damaged entries and numbers
## left over in damagedDictionaries; a lost private dictionary in lostPrivate; a lost font
## dictionary in glyphsWithoutFontDict; the place of an empty one in emptyPrivate; the bytes
## that may be taken, and giving them back, in programsOverOneAnother; the size of the strings
## in stringsOverOneAnother; the steps that programs may take in manySteps. Nothing tests the
## refusal of a font file of 2 GB.

import std/[assertions, options, os, random, sequtils, strutils]
import nimPDFio/[limits, objects]
import nimPDFio/fonts/[cff, cffsubset, charstring2, sfnt]
import ./fuzz/[ffontcff, ffontcffsubset, ffontcharstring]

const
  NoLimit = 0xFFFF
  Letters = "ABCDEFGHIJKLMNOabcdefghijklmno"

func programs(texts: varargs[string]): seq[string] =
  for text in texts:
    result.add charstring(text)

func fontWith(
    glyphs: openArray[string], locals: seq[string] = @[], globals: seq[string] = @[]
): CffParts =
  ## Builds a font by name with these programs. Glyph 1 is A, 2 is B and 3 the grave accent,
  ## and each one after them is named by its number.
  result = namedFont()
  result.charstrings = programs(glyphs)
  result.private.subrs = programs(locals)
  result.globalSubrs = programs(globals)
  result.encoding = ""
  result.charset = "\0"
  result.strings = @[]
  for glyph in 1 ..< glyphs.len:
    if glyph <= 3:
      result.charset.add be16([34, 35, 124][glyph - 1])
    else:
      result.charset.add be16(391 + result.strings.len)
      result.strings.add $glyph

proc parsed(parts: CffParts): CffFont =
  parseCff(cffFont(parts), NoLimit)

func programOf(font: CffFont, glyph: int): string =
  font.data[font.charstring(glyph)]

proc shaped(font: CffFont): seq[int] =
  ## The glyphs whose program does more than end.
  for glyph in 0 ..< font.glyphCount:
    if font.programOf(glyph) != "\x0E":
      result.add glyph

proc reached(font: CffFont, glyph = -1): seq[int] =
  ## The global subroutines that do more than return, or the local ones of a glyph.
  let count =
    if glyph < 0:
      font.globalSubrCount
    else:
      font.localSubrCount(glyph)
  for index in 0 ..< count:
    let bytes =
      if glyph < 0:
        font.globalSubr(index)
      else:
        font.localSubr(glyph, index)
    if font.data[bytes] != "\x0B":
      result.add index

proc cutDown(
    font: CffFont, glyphs: openArray[uint16]
): tuple[font: CffFont, damaged: seq[uint16]] =
  ## Makes a subset, and checks that it is sound and that the whole glyphs look as before.
  let file = font.subset(glyphs, result.damaged)
  doAssert file == font.subset(glyphs)
  result.font = parseCff(file, NoLimit)
  for part in result.font.damagedParts:
    doAssert part in font.damagedParts, part
  for glyph in 0'u16 & @glyphs:
    if glyph in result.damaged:
      doAssert result.font.programOf(int(glyph)) == "\x0E", $glyph
    elif int(glyph) < font.glyphCount:
      doAssert result.font.outline(glyph) == font.outline(glyph), $glyph
  if result.damaged.len == 0:
    doAssert result.font.subset(glyphs) == file, "a second subset differs"

proc damagedOf(parts: CffParts, glyphs: varargs[uint16]): seq[uint16] =
  parts.parsed.cutDown(glyphs).damaged

func replaced(parts: CffParts, old, bytes: string): string =
  ## The file of a font after the bytes of one of its parts were replaced by as many others.
  let file = cffFont(parts)
  doAssert file.count(old) == 1 and old.len == bytes.len
  result = file.replace(old, bytes)

func overlapping(items: openArray[string]): string =
  ## A list of strings of which every other one takes the bytes of them all.
  let size = items.join.len
  doAssert size in 0x100 ..< 0xFFFF
  result = be16(items.len) & "\2"
  for i in 0 .. items.len:
    result.add bigEndian(
      if i mod 2 == 1 or i == items.len:
        1 + size
      else:
        1,
      2,
    )
  result.add items.join

const Line = "5 hmoveto 1 2 rlineto endchar"

block onlyTheGlyphsNamed:
  let font = fontWith([Line, Line, Line, Line, Line]).parsed
  doAssert font.cutDown([4'u16, 2]).font.shaped == @[0, 2, 4]
  doAssert font.cutDown([]).font.shaped == @[0], "glyph 0 is always there"
  let file = font.subset([2'u16, 4])
  doAssert font.subset([4'u16, 2, 2, 0, 4]) == file
  for missing in [5'u16, 0xFFFF]:
    var message = ""
    try:
      discard font.subset([2'u16, missing])
    except PdfValueError as error:
      message = error.msg
    doAssert message == "font subset with glyph " & $missing & " of a font with 5 glyphs"

block subroutines:
  # Two levels down, from local to global. The number of global 2 is a sum.
  let font = fontWith(
    ["endchar", "-106 callsubr endchar", "-60 -45 add callgsubr endchar", Line],
    locals = @["1 hlineto return", "-107 callgsubr return", "return"],
    globals = @["-107 callsubr return", "3 hlineto return", "4 vlineto return"],
  ).parsed
  let one = font.cutDown([1'u16]).font
  doAssert one.reached(1) == @[0, 1] and one.reached == @[0]
  let two = font.cutDown([2'u16]).font
  doAssert two.reached(1).len == 0 and two.reached == @[2]
  doAssert two.globalSubrCount == 3 and two.localSubrCount(1) == 3
  doAssert font.cutDown([3'u16]).font.reached.len == 0

block emptySubroutine:
  # It returns at once, in the subset too.
  let cut = fontWith(["endchar", "-107 callsubr endchar"], locals = @["", "1 return"]).parsed
    .cutDown([1'u16])
  doAssert cut.damaged.len == 0 and cut.font.localSubr(1, 0).len == 0

block fontByCid:
  let font = subsetParts()[1].parsed
  # Glyph 1 has the first dictionary, 3 the second: each calls its own subroutine 1.
  let one = font.cutDown([1'u16]).font
  doAssert one.reached(1) == @[1] and one.reached(3).len == 0 and one.reached.len == 0
  let two = font.cutDown([3'u16]).font
  doAssert two.reached(1).len == 0 and two.reached(3) == @[1] and two.reached == @[2]
  doAssert two.isCid and two.ordering == "Japan1" and two.supplement == 7
  for glyph in 0 .. 4:
    doAssert two.cid(glyph) == font.cid(glyph)
    doAssert two.widths(glyph) == font.widths(glyph)
    doAssert two.fontMatrix(glyph) == font.fontMatrix(glyph)
    doAssert two.groupOf(glyph) == font.groupOf(glyph)

block sharedDictionaries:
  # Both font dictionaries name one private dictionary. It is written once.
  var parts = subsetParts()[1]
  let hint = repeat(number(77) & "\x0C\x0A", 100)
  parts.fontDicts[0].private.dict.add hint
  let apart = cffFont(parts)
  let first = parts.fontDicts[0].private
  let place = apart.find(first.dict)
  let dictSize = first.dict.len + 6 # The entry of the subroutines comes last.
  let entry = parts.fontDicts[1].dict & "\x1D"
  let at = apart.find(entry) + entry.len - 1
  let shared = apart[0 ..< at] & offset(dictSize) & offset(place) & apart[at + 10 .. ^1]
  let font = parseCff(shared, NoLimit)
  doAssert font.damagedParts.len == 0
  let cut = font.cutDown([1'u16, 3]).font
  doAssert cut.data.count(hint) == 1 and cut.localSubr(1, 1) == cut.localSubr(3, 1)
  doAssert cut.reached(3) == @[1]
  # Glyph 3 alone, which has the second font dictionary.
  doAssert font.cutDown([3'u16]).font.reached(3) == @[1]

block accents:
  let
    lines = ["endchar", "-107 callsubr endchar", "-106 callsubr endchar"]
    subrs = @["1 hlineto return", "2 hlineto return", "3 hlineto return"]
  proc font(accent, accented: string): CffParts =
    fontWith(@lines & accent & accented & Line, subrs)

  let cut =
    font("-105 callsubr endchar", "10 20 65 193 endchar").parsed.cutDown([4'u16])
  doAssert cut.font.shaped == @[1, 3, 4] and cut.damaged.len == 0
  doAssert cut.font.reached(1) == @[0, 2]
  # The accent is damaged, or not there, or no code, or is accented itself.
  doAssert font("drop", "10 20 65 193 endchar").damagedOf(4) == @[3'u16, 4]
  for codes in ["65 194", "66 -1", "65.5 193"]:
    doAssert font("endchar", "10 20 " & codes & " endchar").damagedOf(4) == @[4'u16]
  let nested = font("1 1 65 66 endchar", "10 20 65 193 endchar")
  doAssert nested.damagedOf(4) == @[4'u16] and nested.damagedOf(3).len == 0
  # Each is a part of the other, and one of itself.
  doAssert font("1 1 65 193 endchar", "endchar").damagedOf(3) == @[3'u16]
  # What only a damaged glyph calls is not kept.
  let hurt = font("drop", "-105 callsubr 10 20 65 193 endchar").parsed.cutDown([4'u16])
  doAssert hurt.font.reached(1) == @[0]

block damagedGlyphs:
  for program in [
    "", "1 hlineto -100 callsubr endchar", "-100 callgsubr endchar", "1 hlineto x1C",
    "drop endchar", "1 return",
  ]:
    let parts = fontWith(["endchar", program, Line], locals = @["return"])
    doAssert parts.damagedOf(1, 2) == @[1'u16], program
    doAssert parts.damagedOf(2).len == 0, program
  # Subroutines inside one another without an end.
  doAssert fontWith(["endchar", "-107 callsubr"], @["-107 callsubr"]).damagedOf(1) ==
    @[1'u16]
  # Viewers show a program that does not end as it must, or has a number too many.
  let odd = fontWith(["endchar", "1 hlineto", "1 2 3 4 5 rlineto endchar"])
  doAssert odd.damagedOf(1, 2).len == 0

block type1Programs:
  var parts = namedFont()
  for kind in [1, 0]:
    parts.top = number(kind) & OpCharstringType
    var damaged = @[7'u16]
    try:
      discard parts.parsed.subset([1'u16], damaged)
      doAssert false, "expected an error"
    except PdfUnsupportedError as error:
      doAssert "Type 1 programs" in error.feature
    doAssert damaged.len == 0

block namesAndCodes:
  let font = namedFont().parsed
  let cut = font.cutDown([2'u16]).font
  for glyph, name in [".notdef", "A", "B", "alpha", "beta"]:
    doAssert cut.glyphName(glyph) == name
  for code, glyph in {'A': 1, 'B': 2, 'a': 3, 'b': 4, 'c': 0}.items:
    doAssert cut.glyphOf(byte(code)) == glyph
  doAssert cut.fontName == "Ann" and cut.yMax == 900
  doAssert cut.widths(2) == font.widths(2)

block charsets:
  # As ranges when that is shorter, and as a list otherwise.
  for (sids, written) in [
    (@[1, 2, 3, 4], "\2" & be16(1, 3)), (@[9, 1, 5, 6], "\0" & be16(9, 1, 5, 6))
  ]:
    var parts = namedFont()
    parts.charset = "\0" & be16(sids)
    let cut = parts.parsed.cutDown([1'u16]).font
    doAssert cut.data.count(written) == 1 and cut.sids[1 .. ^1].len == 4
    for i, sid in sids:
      doAssert int(cut.sids[i + 1]) == sid
  # Of a charset that is cut off, the names that are there.
  var parts = namedFont()
  parts.charset = "\3"
  let cut = parts.parsed.cutDown([1'u16]).font
  doAssert cut.damagedParts.len == 0 and cut.glyphName(4) == ".notdef"

block encodings:
  var parts = namedFont()
  parts.encoding = ""
  for number in [0, 1]:
    parts.topEnd = number(number) & OpEncoding
    let cut = parts.parsed.cutDown([1'u16]).font
    doAssert cut.encoding == number ..< number
    doAssert cut.glyphOf(byte('A')) == (if number == 0: 1 else: 0)
  # Two glyphs with one name, each with a code: the table is copied, not made from the names.
  parts = namedFont()
  parts.charset = "\0" & be16(34, 34, 391, 392)
  doAssert parts.parsed.cutDown([1'u16]).font.glyphOf(byte('B')) == 2
  # Further codes at the end of the table.
  parts = namedFont()
  parts.encoding.add "\2x" & be16(35) & "y" & be16(392)
  parts.encoding[0] = '\x80'
  let further = parts.parsed.cutDown([1'u16]).font
  doAssert further.glyphOf(byte('x')) == 2 and further.glyphOf(byte('y')) == 4

proc withTableAtEnd(parts: CffParts, operator, table: string): CffFont =
  ## A font with a table at the end of the file.
  var moved = parts
  moved.topEnd = offset(0) & operator
  moved.topEnd = offset(cffFont(moved).len) & operator
  result = parseCff(cffFont(moved) & table, NoLimit)

block cutEncoding:
  var parts = namedFont()
  parts.encoding = ""
  let font = parts.withTableAtEnd(OpEncoding, "\0\4AB")
  doAssert font.damagedParts == @["Encoding"]
  let cut = font.cutDown([1'u16]).font
  doAssert cut.damagedParts.len == 0
  doAssert cut.glyphOf(byte('A')) == 1 and cut.glyphOf(byte('B')) == 2
  # Glyph 4 has a code but no name, as the charset is damaged too.
  parts.charset = "\3"
  let nameless = parts.withTableAtEnd(OpEncoding, "\0\5ABab").cutDown([1'u16]).font
  doAssert nameless.damagedParts.len == 0 and nameless.glyphOf(byte('b')) == 0

block cutEncodingOfAllCodes:
  # A table of this form holds 255 codes at most: the last one is left out.
  var parts = fontWith(newSeqWith(300, "endchar"))
  let font = parts.withTableAtEnd(OpEncoding, "\1\2\0\xFF")
  let cut = font.cutDown([]).font
  doAssert cut.damagedParts.len == 0
  for code in 0 .. 0xFE:
    doAssert cut.glyphOf(byte(code)) == code + 1
  doAssert font.glyphOf(0xFF) == 256 and cut.glyphOf(0xFF) == 0

block severalFonts:
  # The main dictionary names another font of the data, which the file does not have.
  var parts = namedFont()
  parts.topEnd = number(1) & "\x0C\x14"
  doAssert "\x0C\x14" in cffFont(parts)
  doAssert "\x0C\x14" notin parts.parsed.cutDown([1'u16]).font.data

block damagedDictionaries:
  # A default width that is no number, and numbers without an operator at the end, hide the
  # widths. They must not come back as 0.
  for (dict, name) in [
    (real("1d") & OpDefaultWidth, "Private"),
    (number(3) & OpNominalWidth & number(1), ""),
  ]:
    var parts = fontWith(["endchar", "-107 callsubr endchar"], @["5 hlineto return"])
    parts.private.dict = dict
    parts.private.subrs = @[]
    let font = parts.parsed
    doAssert font.damagedParts == @["Private"] and font.widths(1).isNone, name
    doAssert font.cutDown([]).font.widths(1).isNone
  # Numbers without an operator at the end of the main dictionary.
  var parts = fontWith(["endchar", "-107 callsubr endchar"], @["5 hlineto return"])
  parts.topEnd = number(5)
  let cut = parts.parsed.cutDown([1'u16])
  doAssert cut.damaged.len == 0 and cut.font.damagedParts == @["Top DICT"]
  doAssert cut.font.reached(1) == @[0]

block lostPrivate:
  # It lies past the end of the data, so nothing tells the widths of the glyphs.
  let parts = fontWith([Line, Line])
  let old = offset(parts.private.dict.len)
  let file = cffFont(parts)
  doAssert file.count(old) == 1
  let font = parseCff(file.replace(old, offset(high(int32))), NoLimit)
  doAssert font.damagedParts == @["Private"]
  doAssert font.cutDown([1'u16]).damaged == @[0'u16, 1]

block glyphsWithoutFontDict:
  # FDSelect puts glyph 1 in a third dictionary.
  var parts = subsetParts()[1]
  parts.fontDictSelect = "\0\1\2\0\1\1"
  let (cut, damaged) = parts.parsed.cutDown([1'u16, 3])
  doAssert damaged == @[1'u16] and cut.damagedParts.len == 0
  # No font dictionary can be found: none has a place for the glyphs.
  parts.topEnd = number(-1) & OpFontDicts
  let none = parts.parsed
  doAssert none.damagedParts == @["FDArray", "FDSelect", "Top DICT"]
  let empty = none.cutDown([1'u16])
  doAssert empty.damaged == @[0'u16, 1] and empty.font.damagedParts.len == 0

block emptyPrivate:
  # Without its list of subroutines, which is empty, this dictionary has no entry left.
  var parts = fontWith([Line, Line])
  parts.private = PrivateParts(dict: number(6) & OpSubrs)
  doAssert parseCff(cffFont(parts) & "\0\0\0\0\0\0", NoLimit)
    .cutDown([1'u16]).damaged.len == 0

block programsOverOneAnother:
  # Every other glyph has the bytes of all. Only as many are copied as the font has.
  let parts = fontWith(newSeqWith(400, Line))
  let list = cffIndex(parts.charstrings)
  let font = parseCff(parts.replaced(list, overlapping(parts.charstrings)), NoLimit)
  var named: seq[uint16] = @[]
  for glyph in countup(0'u16, 398, 2):
    named.add glyph
  let (cut, damaged) = font.cutDown(named)
  doAssert damaged.len in 190 .. 199 and cut.data.len < 2 * font.data.len, $damaged.len
  # A glyph that is left out for the bytes of its subroutines takes none of them.
  var calls = fontWith(["endchar", "-107 callsubr -105 callsubr endchar", Line])
  calls.private.subrs = @[]
  for _ in 0 ..< 200:
    calls.private.subrs.add "\x0Bfiller"
  let subrs =
    calls.replaced(cffIndex(calls.private.subrs), overlapping(calls.private.subrs))
  let left = parseCff(subrs, NoLimit).cutDown([1'u16, 2])
  doAssert left.damaged == @[1'u16] and left.font.reached(1).len == 0

block stringsOverOneAnother:
  var parts = fontWith([Line, Line])
  for _ in 0 ..< 300:
    parts.strings.add "0123456789"
  let font = parseCff(
    parts.replaced(cffIndex(parts.strings), overlapping(parts.strings)), NoLimit
  )
  doAssertRaises(PdfSyntaxError):
    discard font.subset([1'u16])

block manySteps:
  # Each glyph calls subroutines that call others: 160,000 steps from 4 bytes.
  let hundred = repeat("-105 callsubr ", 100)
  let long = @[
    hundred.replace("-105", "-106") & "return",
    repeat("-105 callsubr ", 40) & "return",
    repeat("1 drop ", 20) & "return",
  ]
  let glyphs = @["endchar"] & newSeqWith(1000, "-107 callsubr endchar")
  let font = fontWith(glyphs, long).parsed
  var all: seq[uint16] = @[]
  for glyph in 1'u16 .. 1000:
    all.add glyph
  let taken = 1000 - font.cutDown(all).damaged.len
  doAssert taken in 5 .. 20, $taken
  # The bound does not touch a font whose glyphs all share one ordinary shape.
  let shape = @[repeat("1 2 3 4 5 6 rrcurveto ", 10) & "return"]
  doAssert fontWith(glyphs, shape).parsed.cutDown(all).damaged.len == 0

block installedFonts:
  var found = 0
  for path in InstalledFonts:
    if fileExists(path):
      inc found
      let outer = parseSfnt(readFile(path), NoLimit)
      let font = parseCff(outer.data[outer.presentPart("CFF ").table], NoLimit)
      doAssert font.damagedParts.len == 0
      var letters, all: seq[uint16] = @[]
      for letter in Letters:
        letters.add uint16(font.glyphOf($letter))
      for glyph in 0 ..< font.glyphCount:
        all.add uint16(glyph)
      let few = font.cutDown(letters)
      doAssert few.damaged.len == 0 and few.font.data.len * 4 < font.data.len,
        path & ": " & $few.font.data.len & " of " & $font.data.len
      let whole = font.cutDown(all)
      doAssert whole.damaged.len == 0 and whole.font.data.len < font.data.len + 100
  if found == 0:
    echo "Skipping the installed fonts (no OpenType font of URW is there)"

block fuzzTwin:
  # The same checks as the fuzz target: every seed whole, cut short and with changed bytes.
  var rng = initRand(9)
  for seed in subsetSeeds():
    doAssert parseCff(seed, NoLimit).cutDown([1'u16, 2, 3, 4]).damaged.len == 0
    for size in 0 .. seed.len:
      checkCffSubset(seed.toOpenArrayByte(0, size - 1))
    for _ in 0 ..< 1500:
      var damaged = seed
      for _ in 0 .. rng.rand(3):
        damaged[rng.rand(damaged.high)] =
          rng.sample(['\0', '\1', '\x7F', '\x80', '\xFF', char(rng.rand(255))])
      checkCffSubset(damaged.toOpenArrayByte(0, damaged.high))
