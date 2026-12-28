## Reads CFF fonts that the test builds byte by byte.
## Before the module existed, importing it failed. Removing any one check of the module breaks
## a case below: of the version, the lists of byte strings, the numbers, what a damaged entry
## hides, the charset, the encoding, the font dictionaries and the bytes they may take. Only the
## bound on how many font dictionaries are kept saves memory and changes no answer.
## With `parseFloat` in the place of `parseDecimal`, numberForms and damagedNumbers fail.

import std/[assertions, options, random, strutils]
import nimPDFio/[geometry, limits]
import nimPDFio/fonts/[cff, cffdata, encodings, sfnt]
from ./fuzz/ffontsfnt import fontFile, requiredTables
import ./fuzz/ffontcff

const
  NoLimit = 0xFFFF
  Thousandth: Matrix = [0.001, 0, 0, 0.001, 0, 0]

func bytesAt(font: CffFont, bytes: Slice[int]): string =
  font.data[bytes]

func matrixEntry(a, b, c, d, e, f: string): string =
  a & b & c & d & e & f & OpFontMatrix

func scaleEntry(scale: string): string =
  matrixEntry(scale, number(0), number(0), scale, number(0), number(0))

func patched(s: string, pos: int, bytes: string): string =
  s[0 ..< pos] & bytes & s[pos + bytes.len .. ^1]

func widthsAre(font: CffFont, glyph: int, default, nominal: float64): bool =
  font.widths(glyph) == some(CffWidths(default: default, nominal: nominal))

func names(font: CffFont): seq[string] =
  for glyph in 0 ..< font.glyphCount:
    result.add font.glyphName(glyph)

func cids(font: CffFont): seq[int] =
  ## Lists the CIDs, -1 for a glyph without one.
  for glyph in 0 ..< font.glyphCount:
    result.add font.cid(glyph).get(-1)

proc parsed(parts: CffParts, damaged: varargs[string]): CffFont =
  ## Reads a font and checks which of its parts are listed as damaged.
  result = parseCff(cffFont(parts), NoLimit)
  doAssert result.damagedParts == @damaged, $result.damagedParts

template refused(message, file: string) =
  block:
    try:
      discard parseCff(file, NoLimit)
      doAssert false, "expected a syntax error: " & message
    except PdfSyntaxError as error:
      doAssert message in error.msg, error.msg

block fontByName:
  let file = cffFont(namedFont())
  let font = parseCff(file, 5)
  doAssert font.data == file
  doAssert font.damagedParts.len == 0, $font.damagedParts
  doAssert font.fontCount == 1 and font.fontName == "Ann"
  doAssert font.glyphCount == 5 and not font.isCid
  doAssert [font.xMin, font.yMin, font.xMax, font.yMax] == [-50.0, -200, 1000, 900]
  doAssert font.charstringType == 2
  doAssert font.names == @[".notdef", "A", "B", "alpha", "beta"]
  doAssert font.glyphOf("B") == 2 and font.glyphOf("beta") == 4
  doAssert font.glyphOf("bet") == 0 and font.glyphOf("") == 0
  doAssert font.glyphOf(byte('A')) == 1 and font.glyphOf(byte('b')) == 4
  doAssert font.glyphOf(byte('C')) == 0
  doAssert font.cid(1).isNone and font.glyphOfCid(34) == 0
  doAssert font.bytesAt(font.charstring(2)) == "\x8D\x0E"
  doAssert font.globalSubrCount == 2
  doAssert font.bytesAt(font.globalSubr(1)) == "\x8B\x0B"
  doAssert font.localSubrCount(1) == 3
  doAssert font.bytesAt(font.localSubr(1, 2)) == "\x8D\x0B"
  doAssert font.widthsAre(4, 500, 600)
  doAssert font.fontMatrix(4) == Thousandth

block outsideTheFont:
  let font = parsed(namedFont())
  for glyph in [5, high(int)]:
    doAssert font.charstring(glyph).len == 0
    doAssert font.localSubrCount(glyph) == 0 and font.localSubr(glyph, 0).len == 0
    doAssert font.widths(glyph).isNone and font.glyphName(glyph) == ""
    doAssert font.fontMatrix(glyph) == Thousandth
  for index in [-1, 3, high(int), low(int)]:
    doAssert font.localSubr(1, index).len == 0 and font.globalSubr(index).len == 0
  let byCid = parsed(cidFont())
  doAssert byCid.cid(5).isNone and byCid.charstring(5).len == 0
  for cid in [-1, 13, 0x10000 + 10, high(int)]:
    doAssert byCid.glyphOfCid(cid) == 0

block fontByCid:
  let font = parsed(cidFont())
  doAssert font.isCid and font.fontName == "Bob"
  doAssert (font.registry, font.ordering, font.supplement) == ("Adobe", "Japan1", 7)
  doAssert font.cids == @[0, 10, 11, 12, 500]
  doAssert font.glyphOfCid(12) == 3 and font.glyphOfCid(500) == 4
  doAssert font.glyphName(1) == "" and font.glyphOf("parenright") == 0
  doAssert font.glyphOf(byte('A')) == 0
  # The second dictionary is that of the glyphs 0, 3 and 4.
  for glyph in [0, 3, 4]:
    doAssert font.widthsAre(glyph, 300, 0)
    doAssert font.localSubrCount(glyph) == 2
    doAssert font.fontMatrix(glyph) == [0.002, 0.0, 0.0, 0.002, 0.0, 0.0]
  for glyph in [1, 2]:
    doAssert font.widthsAre(glyph, 1000, 700)
    doAssert font.localSubrCount(glyph) == 1
    doAssert font.fontMatrix(glyph) == Thousandth
  doAssert font.bytesAt(font.localSubr(3, 1)) == "\x8C\x0B"

block tableOfOpenType:
  let bytes = cffFont(namedFont())
  let file = fontFile(requiredTables() & @[(tag: "CFF ", bytes: bytes)], "OTTO")
  let outer = parseSfnt(file, NoLimit)
  let font = parseCff(outer.data[outer.presentPart("CFF ").table], NoLimit)
  doAssert font.data == bytes and font.glyphOf("alpha") == 3

block standardStrings:
  # Ends and joints of the list. FreeType names all 391 the same.
  doAssert StandardStrings.len == 391
  for (sid, name) in [
    (1, "space"),
    (34, "A"),
    (95, "asciitilde"),
    (149, "germandbls"),
    (228, "zcaron"),
    (229, "exclamsmall"),
    (326, "zerosuperior"),
    (378, "Ydieresissmall"),
    (390, "Semibold"),
  ]:
    doAssert StandardStrings[sid] == name

block predefinedCharsets:
  var parts = namedFont()
  parts.charset = ""
  for (number, count, last, name) in [
    (0, 229, "zcaron", "exclam"),
    (1, 166, "Ydieresissmall", "exclamsmall"),
    (2, 87, "commainferior", "dollaroldstyle"),
  ]:
    parts.topEnd = number(number) & OpCharset
    parts.charstrings = newSeq[string](count)
    for program in parts.charstrings.mitems:
      program = "\x0E"
    let font = parsed(parts)
    doAssert font.glyphName(1) == "space" and font.glyphName(2) == name
    doAssert font.glyphName(count - 1) == last
    parts.charstrings.add "\x0E"
    let longer = parsed(parts, "charset")
    doAssert longer.glyphName(count - 1) == last and longer.glyphName(count) == ""

block charsetFormats:
  var parts = namedFont()
  let expected = parsed(parts).names
  for charset in [
    "\1" & be16(34) & "\1" & be16(391) & "\1",
    "\2" & be16(34, 1) & be16(391, 1),
    "\2" & be16(34, 1) & be16(391, 0) & be16(392, 0xFFFF),
  ]:
    parts.charset = charset
    doAssert parsed(parts).names == expected

block predefinedEncodings:
  var parts = namedFont()
  parts.encoding = ""
  parts.charset = "\0" & be16(34, 229, 109, 0)
  let standard = parsed(parts)
  doAssert standard.glyphOf(byte('A')) == 1 and standard.glyphOf(0xAE) == 3
  doAssert standard.glyphOf(33) == 0
  for code, sid in PredefinedEncodings[0]:
    let name = StandardEncoding.glyphName(byte(code)).get(".notdef")
    doAssert StandardStrings[sid] == name
  parts.topEnd = number(1) & OpEncoding
  let expert = parsed(parts)
  doAssert expert.glyphOf(33) == 2 and expert.glyphOf(87) == 3
  doAssert expert.glyphOf(byte('A')) == 0
  doAssert StandardStrings[PredefinedEncodings[1][175]] == "Macronsmall"
  doAssert StandardStrings[PredefinedEncodings[1][255]] == "Ydieresissmall"

block encodingFormats:
  var parts = namedFont()
  parts.encoding = "\1\2A\1a\1"
  let ranges = parsed(parts)
  for code, glyph in {'A': 1, 'B': 2, 'a': 3, 'b': 4, 'C': 0, 'c': 0}.items:
    doAssert ranges.glyphOf(byte(code)) == glyph
  for encoding in ["\x81\1A\3", "\x80\4ABCD"]:
    # Two more codes for glyphs that have one, by the numbers of their names.
    parts.encoding = encoding & "\2" & "z" & be16(35) & "\xFF" & be16(392)
    let supplemented = parsed(parts)
    doAssert supplemented.glyphOf(byte('B')) == 2
    doAssert supplemented.glyphOf(byte('z')) == 2
    doAssert supplemented.glyphOf(0xFF) == 4

block codeNames:
  # Taking the name from the glyph lost those that the font has no glyph for.
  var parts = namedFont()
  parts.encoding = "\0\4ABab\0"
  let own = parsed(parts)
  doAssert own.codeName(byte('B')) == "B" and own.codeName(byte('a')) == "alpha"
  doAssert own.codeName(byte('C')) == ""
  parts.encoding = "\x80\1A\3" & "z" & be16(35) & "A" & be16(392) & "q" & be16(36)
  let supplemented = parsed(parts, "Encoding")
  doAssert supplemented.codeName(byte('z')) == "B"
  doAssert supplemented.codeName(byte('A')) == "beta"
  doAssert supplemented.codeName(byte('q')) == "C" # it has no such glyph
  parts.encoding = ""
  let standard = parsed(parts)
  doAssert standard.codeName(byte('C')) == "C" and standard.codeName(0) == ""
  doAssert parsed(cidFont()).codeName(byte('A')) == ""
  # A charset that ends early names no more glyphs, so that their codes have none.
  parts.charset = "\x09"
  parts.encoding = "\0\1A"
  doAssert parsed(parts, "charset").codeName(byte('A')) == ""
  parts.charset = namedFont().charset
  for (length, told) in {127: true, 128: false}:
    parts.strings[0] = repeat('x', length)
    parts.encoding = "\0\3ABa"
    let font = parsed(parts)
    doAssert (font.codeName(byte('a')).len > 0) == told
    doAssert (font.glyphName(3).len > 0) == told and font.glyphOf(parts.strings[0]) == 3

block cutPrograms:
  let parts = namedFont()
  let file = cffFont(parts)
  let index = cffIndex(parts.charstrings)
  let past = file.find(index) + index.len
  var told = 0
  for length in 0 ..< past:
    try:
      doAssert parseCff(file[0 ..< length], NoLimit).isCut, $length
      inc told
    except PdfSyntaxError:
      discard # nothing is left of the programs
  doAssert told > 0
  for length in past .. file.len:
    doAssert not parseCff(file[0 ..< length], NoLimit).isCut, $length

block numberForms:
  var parts = namedFont()
  proc defaultWidth(bytes: string): float64 =
    parts.private.dict = bytes & OpDefaultWidth
    result = parsed(parts).widths(0).get.default

  for value in [
    0,
    -107,
    107,
    108,
    1131,
    -108,
    -1131,
    1132,
    -1132,
    32767,
    -32768,
    32768,
    -32769,
    high(int32),
    low(int32),
  ]:
    doAssert defaultWidth(number(value)) == float64(value), $value
  doAssert defaultWidth("\x1C\xFF\xFE") == -2
  doAssert defaultWidth(offset(-3)) == -3
  for (text, value) in {
    "0.5": 0.5,
    "-2.25": -2.25,
    ".125": 0.125,
    "12": 12.0,
    "-12": -12.0,
    "1.5E3": 1500.0,
    "25e1": 2.5,
    "0.140541e3": 0.000140541,
    # In 64 bits the first exponent is 1, the others are 2.
    "1e18446744073709551617": 0.0,
    "0E18446744073709551618": 0.0,
    "1E0000000000000000000002": 100.0,
  }.items:
    doAssert defaultWidth(real(text)) == value, text

block damagedNumbers:
  # A number that is none hides its entry, not the others.
  var parts = namedFont()
  let nines = "9".repeat(65)
  for bad in [
    real("1d2"),
    real("1.2.3"),
    real("-"),
    real(""),
    real("1E999"),
    real("1E18446744073709551618"), # In 64 bits this exponent is 2.
    real("1E" & "9".repeat(30)),
    real("1E"),
    real(nines),
    "\x1F",
    "\xFF",
  ]:
    parts.private.dict = bad & OpDefaultWidth & number(600) & OpNominalWidth
    let font = parsed(parts, "Private")
    doAssert font.widths(1).isNone and font.localSubrCount(1) == 3
    parts.private.dict = bad & OpFontBox & number(600) & OpNominalWidth
    doAssert parsed(parts, "Private").widthsAre(1, 0, 600)
  parts.private.dict = real("9".repeat(64)) & OpDefaultWidth
  doAssert parsed(parts).widths(1).get.default == 1e64

block operandCounts:
  var parts = namedFont()
  parts.private.dict = OpDefaultWidth
  doAssert parsed(parts, "Private").widths(1).isNone
  parts.private.dict = number(1) & number(2) & OpDefaultWidth
  doAssert parsed(parts, "Private").widthsAre(1, 1, 0)
  # The format allows 48 numbers before an operator.
  parts.private.dict = number(1).repeat(48) & OpFontBox
  doAssert parsed(parts).widthsAre(1, 0, 0)
  parts.private.dict = number(1).repeat(49) & OpFontBox
  doAssert parsed(parts, "Private").widthsAre(1, 0, 0)
  # Unknown operators mean nothing here.
  parts.private.dict = number(1) & "\x0C\x63" & number(1) & "\x1A"
  doAssert parsed(parts).widthsAre(1, 0, 0)

block endOfDictionary:
  # What is cut off could have been a width.
  var parts = namedFont()
  parts.private.subrs = @[]
  for ending in [
    "\x1C\x01", "\x1D\0\0\0", "\x1E\x12", "\xF7", "\xFB", number(5), "\x0C"
  ]:
    parts.private.dict = number(500) & OpDefaultWidth & ending
    doAssert parsed(parts, "Private").widths(1).isNone
    parts.private.dict =
      number(500) & OpDefaultWidth & number(600) & OpNominalWidth & ending
    doAssert parsed(parts, "Private").widthsAre(1, 500, 600)

block fontMatrices:
  var parts = namedFont()
  parts.top = scaleEntry(real("0.0005"))
  doAssert parsed(parts).fontMatrix(1) == [0.0005, 0.0, 0.0, 0.0005, 0.0, 0.0]
  # No area, and an area that is no number.
  for scale in [number(0), real("1E300")]:
    parts.top = scaleEntry(scale)
    doAssert parsed(parts, "Top DICT").fontMatrix(1) == Thousandth
  parts.top = number(1) & OpFontMatrix
  doAssert parsed(parts, "Top DICT").fontMatrix(1) == Thousandth
  # Both matrices of a font by CID count, the group's own first.
  var byCid = cidFont()
  let top = byCid.top
  byCid.top =
    top &
    matrixEntry(real("0.5"), number(0), number(0), real("0.5"), number(3), number(0))
  byCid.fontDicts[1].dict =
    matrixEntry(number(2), number(0), number(0), number(4), number(10), number(0))
  let both = parsed(byCid)
  doAssert both.fontMatrix(0) == [1.0, 0.0, 0.0, 2.0, 8.0, 0.0]
  doAssert both.fontMatrix(1) == [0.5, 0.0, 0.0, 0.5, 3.0, 0.0]
  byCid.top = top & scaleEntry(real("1E150"))
  byCid.fontDicts[1].dict = scaleEntry(real("1E150"))
  doAssert parsed(byCid, "FDArray").fontMatrix(0) == [1e150, 0.0, 0.0, 1e150, 0.0, 0.0]
  # Only the shift is too large.
  let zero = number(0)
  byCid.top = top & scaleEntry(real("1E10"))
  for (x, y) in [(real("1E300"), zero), (zero, real("1E300"))]:
    byCid.fontDicts[1].dict = matrixEntry(number(1), zero, zero, number(1), x, y)
    doAssert parsed(byCid, "FDArray").fontMatrix(0) == [1e10, 0.0, 0.0, 1e10, 0.0, 0.0]

block fileTypes:
  let file = cffFont(namedFont())
  refused("font table ends early", "")
  refused("not a CFF font", "OTTO")
  refused("not a CFF font", file.patched(0, "\0"))
  doAssertRaises PdfUnsupportedError:
    discard parseCff(file.patched(0, "\2"), NoLimit)
  # The header says how long it is.
  let short = parseCff(file.patched(2, "\0"), NoLimit)
  doAssert short.damagedParts == @["header"] and short.glyphCount == 5

func smallFont(
    header = "\1\0\4\1", names = @["N"], moreTops: seq[string] = @[]
): string =
  ## Builds a font that has nothing but one glyph.
  func head(start: int): string =
    header & cffIndex(names) & cffIndex(@[offset(start) & OpCharstrings] & moreTops) &
      cffIndex([]) & cffIndex([])

  head(head(0).len) & cffIndex(["\x0E"])

block longHeader:
  let font = parseCff(smallFont("\1\0\6\1??"), 1)
  doAssert font.fontName == "N" and font.glyphCount == 1
  doAssert font.damagedParts.len == 0

block nothingButGlyphs:
  let font = parseCff(smallFont(), 1)
  doAssert font.widthsAre(0, 0, 0) and font.fontMatrix(0) == Thousandth
  doAssert font.localSubrCount(0) == 0 and font.globalSubrCount == 0
  doAssert font.names == @[".notdef"]

block severalFonts:
  # The second main dictionary is damaged, and not read.
  let font = parseCff(smallFont(names = @["N", "M"], moreTops = @["\x1F"]), 1)
  doAssert font.fontCount == 2 and font.fontName == "N"
  doAssert font.damagedParts.len == 0
  let lacking = parseCff(smallFont(moreTops = @["\x1F"]), 1)
  doAssert lacking.fontCount == 2 and lacking.damagedParts == @["Name INDEX"]

block glyphLimit:
  try:
    discard parseCff(cffFont(namedFont()), 4)
    doAssert false, "expected a limit error"
  except PdfLimitError as error:
    doAssert error.limit == "maxGlyphs"

let
  small = smallFont()
  smallStart = small[0 ..< small.len - cffIndex(["\x0E"]).len]
    ## A font up to where its CharStrings start.

block offsetSizes:
  for size in 1 .. 4:
    let font = parseCff(smallStart & cffIndex(["\x0E", "\x8B\x0E"], size), NoLimit)
    doAssert font.glyphCount == 2
    doAssert font.bytesAt(font.charstring(1)) == "\x8B\x0E"

block noGlyphs:
  # No list, or one that lacks offsets.
  for charstrings in ["", "\0", "\0\1", "\0\1\1\1", "\0\2\1\1\2"]:
    refused("font table ends early", smallStart & charstrings)
  for size in ["\0", "\5"]:
    refused(
      "offsets of a wrong size", smallStart & "\0\1" & size & "\1\2\0\0\0\0\0\0\x0E"
    )
  # A list without a program: no strings, an empty one, or one with damaged offsets.
  for charstrings in [
    "\0\0", cffIndex([""]), "\0\1\1\1\3\x0E", "\0\1\1\0\2\x0E", "\0\1\1\2\1\x0E"
  ]:
    refused("without CharStrings", smallStart & charstrings)
  var parts = namedFont()
  for ending in [number(0), number(-1), real("1.5"), real("1E300"), "\x1F", ""]:
    parts.topEnd = ending & OpCharstrings
    refused("without CharStrings", cffFont(parts))
  parts.topEnd = offset(high(int32)) & OpCharstrings
  refused("font table ends early", cffFont(parts))

block damagedCharstrings:
  # The second ends before it starts, the fourth after the end of the data.
  let font = parseCff(smallStart & "\0\4\1\1\3\2\4\x09\x8B\x0E\x0E", NoLimit)
  doAssert font.damagedParts == @["CharStrings"]
  doAssert font.bytesAt(font.charstring(0)) == "\x8B\x0E"
  doAssert font.charstring(1).len == 0 and font.charstring(3).len == 0
  doAssert font.bytesAt(font.charstring(2)) == "\x0E\x0E"

proc withList(parts: CffParts, list: seq[string], bytes: string): CffFont =
  ## Reads a font after the bytes of one of its lists were replaced by as many others.
  let old = cffIndex(list)
  let file = cffFont(parts)
  doAssert file.count(old) == 1 and bytes.len == old.len
  result = parseCff(file.replace(old, bytes), NoLimit)

block damagedStrings:
  let parts = namedFont()
  let list = cffIndex(parts.strings)
  # The first string ends after the second.
  let one = parts.withList(parts.strings, list.patched(4, "\xFF"))
  doAssert one.damagedParts == @["String INDEX"]
  doAssert one.names == @[".notdef", "A", "B", "", ""]
  doAssert one.globalSubrCount == 2
  # Nothing says where the strings end, so what follows them is lost too.
  for bytes in [list.patched(5, "\xFF"), list.patched(5, "\0"), list.patched(2, "\5")]:
    let font = parts.withList(parts.strings, bytes)
    doAssert font.damagedParts[0 .. 1] == @["String INDEX", "Global Subr INDEX"]
    doAssert font.globalSubrCount == 0
    doAssert font.glyphOf("B") == 2 and font.localSubrCount(1) == 3
  # From its last offset on, this list looks like another one. An end of 0 must not lead there.
  var nested = parts
  nested.strings = @["\1\1\1\2\x0B"]
  let zero = nested.withList(nested.strings, cffIndex(nested.strings).patched(4, "\0"))
  doAssert "Global Subr INDEX" in zero.damagedParts and zero.globalSubrCount == 0

block damagedGlobalSubrs:
  let parts = namedFont()
  let list = cffIndex(parts.globalSubrs)
  let one = parts.withList(parts.globalSubrs, list.patched(5, "\1"))
  doAssert one.damagedParts == @["Global Subr INDEX"]
  doAssert one.globalSubr(0).len == 1 and one.globalSubr(1).len == 0
  let none = parts.withList(parts.globalSubrs, list.patched(2, "\0"))
  doAssert none.damagedParts == @["Global Subr INDEX"] and none.globalSubrCount == 0

block damagedMainLists:
  let parts = namedFont()
  let file = cffFont(parts)
  let names = cffIndex([parts.name])
  # The end of the names is where the main dictionaries start.
  refused("runs past the end", file.replace(names, names.patched(4, "\xFF")))
  let font = parseCff(file.replace(names, names.patched(3, "\0")), NoLimit)
  doAssert font.damagedParts == @["Name INDEX"] and font.fontName == ""
  # The end of the main dictionaries is where the strings start.
  let two = smallFont(names = @["N", "M"], moreTops = @["?"])
  let lost = parseCff(two.patched(two.find("\1\7\x08") + 2, "\xFF"), NoLimit)
  doAssert lost.damagedParts == @["String INDEX", "Global Subr INDEX"]

block damagedCharsets:
  var parts = namedFont()
  parts.charset = "\3" & be16(34) # An unknown format.
  doAssert parsed(parts, "charset").names == @[".notdef", "", "", "", ""]
  # A string that the font does not have.
  parts.charset = "\0" & be16(34, 35, 391, 393)
  let unnamed = parsed(parts, "charset")
  doAssert unnamed.names == @[".notdef", "A", "B", "alpha", ""]
  doAssert unnamed.glyphOf("") == 0
  # The end of the data cuts the charset. The first names stay.
  parts = namedFont()
  parts.topEnd = offset(0) & OpCharset
  let start = cffFont(parts).len
  parts.topEnd = offset(start) & OpCharset
  for (charset, expected) in {
    "\0" & be16(34) & "\0": @[".notdef", "A", "", "", ""],
    "\1" & be16(34) & "\1\0": @[".notdef", "A", "B", "", ""],
    "": @[".notdef", "", "", "", ""],
  }.items:
    let font = parseCff(cffFont(parts) & charset, NoLimit)
    doAssert font.damagedParts == @["charset"] and font.names == expected
  # Numbers past the last one.
  var byCid = cidFont()
  byCid.charset = "\2" & be16(0xFFFE, 3)
  doAssert parsed(byCid, "charset").cids == @[0, 0xFFFE, 0xFFFF, -1, -1]
  # Two glyphs of one CID: the first counts.
  byCid.charset = "\0" & be16(7, 7, 8, 9)
  doAssert parsed(byCid).glyphOfCid(7) == 1

block hiddenChoices:
  # A damaged entry must not count as the default: standard names and codes.
  for ending in ["\x1F", number(-1), real("0.5"), ""]:
    var parts = namedFont()
    parts.topEnd = ending & OpCharset
    doAssert parsed(parts, "charset", "Top DICT").names == @[".notdef", "", "", "", ""]
    parts.encoding = ""
    parts.topEnd = ending & OpEncoding
    doAssert parsed(parts, "Encoding", "Top DICT").glyphOf(byte('A')) == 0
    parts.topEnd = ending & OpPrivate
    doAssert parsed(parts, "Private", "Top DICT").widths(1).isNone
    parts.topEnd = ending & OpCharstringType
    doAssert parsed(parts, "Top DICT").charstringType == 2
    # A font whose collection cannot be read has CIDs all the same.
    var byCid = cidFont()
    byCid.top = ending & OpRos
    let font = parsed(byCid, "Top DICT")
    doAssert font.isCid and font.cids == @[0, 10, 11, 12, 500] and font.registry == ""
  var parts = cidFont()
  parts.top = number(1) & real("0.5") & number(0) & OpRos
  doAssert parsed(parts, "Top DICT").registry == ""
  parts = namedFont()
  parts.topEnd = number(1) & OpCharstringType
  doAssert parsed(parts).charstringType == 1

block damagedEncodings:
  var parts = namedFont()
  parts.encoding = "\2\1A" # An unknown format.
  doAssert parsed(parts, "Encoding").glyphOf(byte('A')) == 0
  # More codes than glyphs, a code past 255, a name no glyph has.
  for encoding in ["\0\5ABCDE", "\1\1A\4"]:
    parts.encoding = encoding
    let longer = parsed(parts, "Encoding")
    doAssert longer.glyphOf(byte('D')) == 4 and longer.glyphOf(byte('E')) == 0
  parts.encoding = "\1\1\xFE\2"
  let past = parsed(parts, "Encoding")
  doAssert past.glyphOf(0xFF) == 2 and past.glyphOf(0) == 0
  parts.encoding = "\x80\4ABab\1A" & be16(36)
  doAssert parsed(parts, "Encoding").glyphOf(byte('A')) == 0
  # The end of the data cuts it.
  parts.topEnd = offset(0) & OpEncoding
  parts.topEnd = offset(cffFont(parts).len) & OpEncoding
  let cut = parseCff(cffFont(parts) & "\0\4AB", NoLimit)
  doAssert cut.damagedParts == @["Encoding"] and cut.glyphOf(byte('B')) == 2

block damagedPrivates:
  var parts = namedFont()
  for (size, start) in [
    (number(-1), number(4)),
    (number(4), number(-1)),
    (real("1E300"), number(4)),
    (number(4), real("1E300")),
    (number(10), offset(cffFont(parts).len + 6)),
    (offset(high(int32)), offset(high(int32))),
  ]:
    parts.topEnd = size & start & OpPrivate
    let font = parsed(parts, "Private")
    doAssert font.widths(1).isNone and font.localSubrCount(1) == 0
    doAssert font.glyphOf("alpha") == 3 and font.fontMatrix(1) == Thousandth
  parts.topEnd = number(0) & number(0) & OpPrivate
  doAssert parsed(parts).widthsAre(1, 0, 0)

block damagedSubrs:
  var parts = namedFont()
  let list = cffIndex(parts.private.subrs)
  let one = parts.withList(parts.private.subrs, list.patched(5, "\xFF"))
  doAssert one.damagedParts == @["Subrs"]
  doAssert one.localSubr(1, 1).len == 0 and one.localSubr(1, 0).len == 1
  let none = parts.withList(parts.private.subrs, list.patched(2, "\7"))
  doAssert none.damagedParts == @["Subrs"]
  doAssert none.localSubrCount(1) == 0 and none.widthsAre(1, 500, 600)
  parts.private.subrs = @[]
  parts.private.dict = offset(high(int32)) & OpSubrs
  doAssert parsed(parts, "Subrs").widthsAre(1, 0, 0)

block damagedFontDict:
  # One dictionary is damaged. The glyphs of the other keep what is theirs.
  var parts = cidFont()
  parts.fontDicts[1].private.dict = "\x1F" & OpDefaultWidth
  let hidden = parsed(parts, "Private")
  doAssert hidden.widths(0).isNone and hidden.widthsAre(1, 1000, 700)
  parts = cidFont()
  parts.fontDicts[1].dict = "\x1F" & OpFontMatrix
  let lost = parsed(parts, "FDArray")
  doAssert lost.fontMatrix(0) == Thousandth and lost.widthsAre(0, 300, 0)

proc withFontDicts(parts: CffParts, list: string): CffFont =
  ## Reads a font by CID after its FDArray was replaced by `list`.
  var parts = parts
  parts.topEnd = offset(0) & OpFontDicts
  parts.topEnd = offset(cffFont(parts).len) & OpFontDicts
  result = parseCff(cffFont(parts) & list, NoLimit)

block damagedFontDictLists:
  let parts = cidFont()
  # The first dictionary has no bytes that can be found.
  let private = number(0) & number(0) & OpPrivate
  let one = parts.withFontDicts(cffIndex([private, private]).patched(3, "\0"))
  doAssert one.damagedParts == @["FDArray"]
  doAssert one.widths(1).isNone and one.widthsAre(0, 0, 0)
  doAssert one.cids == @[0, 10, 11, 12, 500]
  for ending in [number(0), offset(high(int32)), "\x1F", offset(0)]:
    var broken = parts
    broken.topEnd = ending & OpFontDicts
    let font = parseCff(cffFont(broken), NoLimit)
    doAssert font.damagedParts[0 .. 1] == @["FDArray", "FDSelect"], $font.damagedParts
    doAssert font.widths(1).isNone and font.fontMatrix(1) == Thousandth
    doAssert font.glyphOfCid(500) == 4
  doAssert parts.withFontDicts("\0\0").damagedParts == @["FDArray", "FDSelect"]
  # A glyph cannot name more than 256.
  let many = newSeq[string](256)
  doAssert parts.withFontDicts(cffIndex(many)).damagedParts.len == 0
  doAssert parts.withFontDicts(cffIndex(many & @[""])).damagedParts == @["FDArray"]

block fontDictSelect:
  var parts = cidFont()
  func groups(font: CffFont): seq[int] =
    ## Tells the dictionaries apart by their subroutines, 0 being none.
    for glyph in 0 ..< font.glyphCount:
      result.add font.localSubrCount(glyph)

  parts.fontDictSelect = "\0\0\1\1\0\1"
  doAssert parsed(parts).groups == @[1, 2, 2, 1, 2]
  # A dictionary the font does not have, an unknown format, glyphs left at either end, ranges
  # out of order.
  for (select, expected) in {
    "\0\0\1\2\0\1": @[1, 2, 0, 1, 2],
    "\1\0\0\0\0\0": @[0, 0, 0, 0, 0],
    "\3" & be16(1, 1) & "\0" & be16(5): @[0, 1, 1, 1, 1],
    "\3" & be16(1, 0) & "\1" & be16(4): @[2, 2, 2, 2, 0],
    "\3" & be16(3, 0) & "\0" & be16(2) & "\1" & be16(2) & "\0" & be16(5):
      @[1, 1, 0, 0, 0],
  }.items:
    parts.fontDictSelect = select
    doAssert parsed(parts, "FDSelect").groups == expected
  parts.fontDictSelect = "\3" & be16(1, 0) & "\1" & be16(900)
  doAssert parsed(parts).groups == @[2, 2, 2, 2, 2]
  # With one dictionary there is nothing to select.
  parts.fontDicts.setLen 1
  parts.fontDictSelect = ""
  doAssert parsed(parts, "FDSelect").groups == @[1, 1, 1, 1, 1]

block sharedBytes:
  # Font dictionaries can lead to the same bytes, which are read once. Read again for each
  # of them, different ranges over one another would cost far more than the data's size.
  const Groups = 200
  var parts = cidFont()
  parts.fontDictSelect = "\0\0\1\1\1" & char(Groups - 1)
  parts.fontDicts[0].private.subrs = @[]
  parts.fontDicts[0].private.dict = (number(1) & OpDefaultWidth).repeat(1000)
  parts.topEnd = offset(0) & OpFontDicts
  let start = cffFont(parts).find(parts.fontDicts[0].private.dict)
  proc fontOf(place: proc(group: int): (int, int)): CffFont =
    var dicts: seq[string] = @[]
    for group in 0 ..< Groups:
      let (size, start) = place(group)
      dicts.add offset(size) & offset(start) & OpPrivate
    result = parts.withFontDicts(cffIndex(dicts))

  let same = fontOf(
    proc(group: int): (int, int) =
      (2000, start)
  )
  doAssert same.damagedParts.len == 0 and same.widthsAre(4, 1, 0)
  let laidOver = fontOf(
    proc(group: int): (int, int) =
      (2000 - 2 * group, start)
  )
  doAssert "Private" in laidOver.damagedParts
  doAssert laidOver.widthsAre(0, 1, 0) and laidOver.widths(4).isNone

block sharedSubrs:
  # As above for the subroutines. In a run of bytes that are 1, a list of 257 empty strings
  # starts anywhere.
  const Groups = 200
  var parts = cidFont()
  parts.fontDictSelect = "\0\0\1\1\1" & char(Groups - 1)
  proc fontOf(step: int): CffFont =
    ## Builds one private dictionary of 6 bytes for each group, then the run.
    proc list(start: int): string =
      var dicts: seq[string] = @[]
      for group in 0 ..< Groups:
        dicts.add number(6) & offset(start + 6 * group) & OpPrivate
      cffIndex(dicts)

    parts.topEnd = offset(0) & OpFontDicts
    let start = cffFont(parts).len + list(0).len
    var privates = ""
    for group in 0 ..< Groups:
      privates.add offset(6 * (Groups - group) + step * group) & OpSubrs
    result = parts.withFontDicts(list(start) & privates & "\1".repeat(700))

  let same = fontOf(0)
  doAssert same.damagedParts.len == 0 and same.localSubrCount(4) == 257
  let laidOver = fontOf(1)
  doAssert "Subrs" in laidOver.damagedParts
  doAssert laidOver.localSubrCount(0) == 257 and laidOver.localSubrCount(4) == 0

block repeatedFontDicts:
  # Every other entry is the same long dictionary, as the offsets go back and forth.
  var parts = cidFont()
  parts.fontDictSelect = "\0\0\0\0\0\xC6"
  let dict = (number(1) & OpFontBox).repeat(500) & number(0) & number(0) & OpPrivate
  var list = be16(200) & "\2"
  for i in 0 .. 200:
    list.add be16(
      if i mod 2 == 0:
        1
      else:
        dict.len + 1
    )
  let font = parts.withFontDicts(list & dict)
  doAssert font.damagedParts == @["FDArray"]
  doAssert font.widthsAre(0, 0, 0) and font.widths(4).isNone

block fuzzFindings:
  for input in cffFindings():
    checkCffFont(input.toOpenArrayByte(0, input.high))

block fuzzTwin:
  # The same checks as the fuzz target: every seed whole, cut short and with changed bytes.
  var rng = initRand(7)
  for seed in cffSeeds():
    discard parseCff(seed, NoLimit)
    for size in 0 .. seed.len:
      checkCffFont(seed.toOpenArrayByte(0, size - 1))
    for _ in 0 ..< 2000:
      var damaged = seed
      for _ in 0 .. rng.rand(3):
        damaged[rng.rand(damaged.high)] =
          rng.sample(['\0', '\1', '\x7F', '\x80', '\xFF', char(rng.rand(255))])
      checkCffFont(damaged.toOpenArrayByte(0, damaged.high))
