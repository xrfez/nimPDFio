## Writes with fonts that the test builds byte by byte.
## Before the module existed, importing it failed.
##
## The hooks: without the count in `=copy` or `=dup`, copies fails, as a freed font answers;
## without `=wasMoved`, moves; without the release in `=destroy`, freedWithTheLastCopy.
## The checks: missing widths in damagedFiles; an hhea that counts none in noWidthsCounted; glyphs over one another in overlaidGlyphs;
## damaged glyphs, controls and each list of scripts in refusedCharacters; a font without a
## character in refusedFiles, and its two errors there and in damagedFiles; the end of loca in
## cutLoca; the default value in
## noFont; the size in sizes; both halves of the UTF-8 check in invalidText; the first of two
## characters with one glyph in sharedGlyphs, and their ranks, which fail there when every
## rank is 0 and when `characterOf` answers with the next glyph's character past the last; a damaged OS/2 table in embeddingRights.
## A font of only U+05D0 was "a font without a Unicode table"; scriptsOnly names the script.
## U+2028 and U+2029 were measured as a blank; refusedCharacters refuses them with the line ends.
## An hmtx one bearing short was "without the widths"; shortBearing keeps the widths.
##
## The threads here show wrong answers, not every race. ThreadSanitizer does:
## nim c -r --cc:clang -d:useMalloc -d:noSignalHandler --threads:on -d:release
## --debugger:native --passC:-fsanitize=thread --passL:-fsanitize=thread tests/tfontface.nim

import std/[assertions, random, strutils, typedthreads, unicode]
import nimPDFio
import nimPDFio/limits
import nimPDFio/fonts/[glyf, sfnt, ttsubset]
from nimPDFio/write/fontface import characterOf, glyphs, parsed, rankedGlyphs
import ./fuzz/ffontsfnt

const Threads = 8

func contour(size: int): seq[GlyphPoint] =
  @[(0, 0, true), (size, 0, true), (0, size, true)]

let letter = simpleGlyph(contour(90))

func with(tables: seq[FontTable], tag, bytes: string): seq[FontTable] =
  ## Replaces a table, or adds it.
  result = @[]
  for table in tables:
    if table.tag != tag:
      result.add table
  result.add (tag, bytes)

proc tablesOf(count: int, pairs: openArray[(int, int)]): seq[FontTable] =
  ## A font whose glyph n is 500 + 100 n thousandths wide.
  var glyphs = newSeq[string](count)
  for glyph in glyphs.mitems:
    glyph = letter
  glyphFontTables(glyphs).with("cmap", charTable(pairs))

proc fontOf(count: int, pairs: openArray[(int, int)]): FontFace =
  newFontFace(fontFile(tablesOf(count, pairs)))

template syntaxError(message: string, body: untyped) =
  try:
    body
    doAssert false, "expected a syntax error: " & message
  except PdfSyntaxError as error:
    doAssert message in error.msg, error.msg

template unsupported(name: string, body: untyped) =
  try:
    body
    doAssert false, "expected an unsupported feature: " & name
  except PdfUnsupportedError as error:
    doAssert name in error.feature and error.feature in error.msg, error.msg

let abc = @[(ord('A'), 1), (ord('B'), 2), (ord('C'), 3)]

block widths:
  # 2048 units to the em, and widths that are no round number of points. Glyph 3 has the
  # width of the last one listed.
  var tables = tablesOf(4, abc & (0x1D5A0, 2))
  for table in tables.mitems:
    case table.tag
    of "head":
      table.bytes[18 .. 19] = be16(2048)
    of "hhea":
      table.bytes[34 .. 35] = be16(3)
    of "hmtx":
      table.bytes = be16(1, 0, 1229, 0, 65535, 0, 7)
    else:
      discard
  let font = newFontFace(fontFile(tables))
  doAssert font.textWidth(2048, "A") == 1229
  doAssert font.textWidth(2048, "B") == 65535
  doAssert font.textWidth(2048, "C") == 65535
  doAssert font.textWidth(2048, "\u{1D5A0}") == 65535
  doAssert font.textWidth(10.5, "ABA") == float64(1229 + 65535 + 1229) * 10.5 / 2048
  doAssert font.textWidth(10.5, "") == 0
  var glyphs: seq[int] = @[]
  for glyph in font.glyphs("CAB\u{1D5A0}"):
    glyphs.add glyph
  doAssert glyphs == [3, 1, 2, 2]

block facts:
  let names = nameTable([(3, 1, 0x409, 6, "\0A\0n\0n")])
  let font = newFontFace(fontFile(tablesOf(4, abc).with("name", names)))
  doAssert font.name == "Ann" and fontOf(4, abc).name == ""
  # The tables of the test say 750, -250 and 90 thousandths.
  doAssert font.ascent(12) == 9 and font.descent(12) == -3 and font.lineGap(100) == 9
  doAssert font.parsed.glyphCount == 4 and font.parsed.postScriptName == "Ann"

block embeddingRights:
  proc rights(bits: int): EmbeddingRights =
    var os2 = os2Table(4)
    os2[8 .. 9] = be16(bits)
    newFontFace(fontFile(tablesOf(4, abc).with("OS/2", os2))).embedding

  for (bits, level) in [
    (0, elInstallable),
    (2, elRestricted),
    (4, elPreviewPrint),
    (8, elEditable),
    (2 or 4, elPreviewPrint),
    (2 or 4 or 8, elEditable),
  ]:
    doAssert rights(bits) == EmbeddingRights(level: level)
  doAssert rights(0x102) == EmbeddingRights(level: elRestricted, wholeFontOnly: true)
  doAssert rights(0x208) == EmbeddingRights(level: elEditable, bitmapsOnly: true)
  # A file that does not say is not one that allows everything.
  doAssert fontOf(4, abc).embedding == EmbeddingRights(level: elUnstated)
  let last = fontFile(tablesOf(4, abc).with("OS/2", os2Table(4)))
  doAssert newFontFace(last).embedding.level == elPreviewPrint
  let whole = last.len - os2Table(4).len
  doAssert newFontFace(last[0 ..< whole + 8]).embedding.level == elUnstated
  doAssert newFontFace(last[0 ..< whole + 10]).embedding.level == elPreviewPrint

block sharedGlyphs:
  # U+0394 and U+2206 are one drawing in many fonts. The Hebrew letter cannot be written, so
  # it is not what glyph 1 copies as.
  let font = fontOf(4, [(0x0394, 2), (0x05D0, 1), (0x2010, 1), (0x2206, 2)])
  doAssert font.characterOf(2) == Rune(0x0394)
  doAssert font.characterOf(1) == Rune(0x2010)
  doAssert font.characterOf(3) == Rune(0)
  # Characters of one glyph are ranked by their numbers. The refused letter has no rank.
  doAssert font.characterOf(2, 1) == Rune(0x2206)
  # What cannot be written is not counted as glyph 0's.
  doAssert font.characterOf(0, 1) == Rune(0)
  doAssert font.characterOf(1, 1) == Rune(0) and font.characterOf(2, 2) == Rune(0)
  var ranked: seq[(int, int32)] = @[]
  for shown in font.rankedGlyphs("\u2206\u2010\u0394"):
    ranked.add shown
  doAssert ranked == @[(2, 1'i32), (1, 0'i32), (2, 0'i32)]
  let five = fontOf(4, [(0x20, 1), (0x21, 1), (0x22, 1), (0x2000, 1), (0x1F600, 1)])
  var ranks: seq[int32] = @[]
  for (glyph, rank) in five.rankedGlyphs("\u{1F600}\u2000\"! "):
    doAssert glyph == 1
    ranks.add rank
  doAssert ranks == @[4'i32, 3, 2, 1, 0]
  doAssert font.textWidth(10, "Δ") == font.textWidth(10, "∆")

block refusedCharacters:
  # Glyph 3 is cut short: its character is one the font lacks.
  var glyphs = @["", letter, letter, letter[0 .. ^4]]
  let codes = [
    0x0A, 0x20, 0x41, 0x7F, 0x85, 0xA0, 0x058F, 0x0590, 0x08FF, 0x0900, 0x0E01, 0x1100,
    0x200E, 0x200F, 0x2028, 0x2029, 0x202E, 0xAC00, 0xFEFE, 0xFEFF, 0x10800, 0x11FFF,
    0x1E900, 0x1F600, 0x10FFFF,
  ]
  var pairs: seq[(int, int)] = @[]
  for code in codes:
    pairs.add (code, 1)
  pairs.insert((0x42, 3), 3)
  let font =
    newFontFace(fontFile(glyphFontTables(glyphs).with("cmap", charTable(pairs))))

  proc answer(code: int): string =
    let text = "A" & Rune(code).toUTF8 & "A"
    let at = font.firstUnencodable(text)
    try:
      doAssert font.textWidth(1000, text) == 1800
      result = "written"
      doAssert at == -1
    except PdfEncodingError as error:
      result = "lacking"
      doAssert at == 1 and error.rune == Rune(code)
      doAssert "U+" & toHex(code, if code > 0xFFFF: 5 else: 4) in error.msg, error.msg
    except PdfUnsupportedError as error:
      result = error.feature
      doAssert at == 1 and "U+" in error.msg

  for code in [
    0x20, 0x41, 0xA0, 0x058F, 0x0E01, 0x200E, 0xAC00, 0xFEFF, 0x11FFF, 0x1F600
  ]:
    doAssert answer(code) == "written", toHex(code)
  # Line ends and other controls, a damaged glyph, and characters the font does not have.
  for code in [0x0A, 0x7F, 0x85, 0x2028, 0x2029, 0x42, 0x43, 0, 0x4E00, 0x1F601]:
    doAssert answer(code) == "lacking", toHex(code)
  # A script is refused by name, whether the font has its letters (the first ones) or not.
  for code in [0x0590, 0x08FF, 0x200F, 0x202E, 0xFEFE, 0x10800, 0x1E900, 0x05D0, 0x0627]:
    doAssert answer(code) == "text from right to left", toHex(code)
  for code in [0x0900, 0x1100, 0x0B95, 0x1000, 0x1780, 0x11005]:
    doAssert answer(code) == "text whose letters join or change places", toHex(code)
  doAssert font.firstUnencodable("") == -1
  doAssert font.firstUnencodable("€A") == 0
  doAssert font.firstUnencodable("AA\u058F€B") == 4, "the first, counted in bytes"

block invalidText:
  let font = fontOf(4, abc)
  for (bad, at) in [
    ("A\xFF", 1),
    ("AB\xE2\x82", 2),
    ("B\xC3A", 1), # A letter where the second byte of a character belongs.
    ("A\xE0\x81\x81", 1), # "A" in three bytes.
    ("A\xED\xA0\x80", 1), # Half of a surrogate pair.
    ("\xF4\x90\x80\x80", 0), # U+110000.
  ]:
    for ask in 0 .. 1:
      try:
        if ask == 0:
          discard font.textWidth(10, bad)
        else:
          discard font.firstUnencodable(bad)
        doAssert false, "expected invalid UTF-8"
      except PdfEncodingError as error:
        doAssert false, error.msg
      except PdfValueError as error:
        doAssert error.msg == "invalid UTF-8 at byte " & $at, error.msg
  # Also behind a character that is refused.
  doAssertRaises PdfValueError:
    discard font.firstUnencodable("€\xFF")

block sizes:
  let font = fontOf(4, abc)
  for size in [0.0, -1.0, 1e-7, 1e13, Inf, NaN]:
    doAssertRaises PdfValueError:
      discard font.textWidth(size, "")
    doAssertRaises PdfValueError:
      discard font.ascent(size)
    doAssertRaises PdfValueError:
      discard font.descent(size)
    doAssertRaises PdfValueError:
      discard font.lineGap(size)

block noFont:
  let font = FontFace()
  doAssertRaises PdfValueError:
    discard font.name
  doAssertRaises PdfValueError:
    discard font.embedding
  doAssertRaises PdfValueError:
    discard font.textWidth(10, "")
  doAssertRaises PdfValueError:
    discard font.firstUnencodable("")
  doAssertRaises PdfValueError:
    discard font.ascent(10)
  let copied = font
  doAssert copied == font

block refusedFiles:
  let tables = tablesOf(4, abc)
  let cff = tables[0 .. 3] & (tag: "CFF ", bytes: "\1\0\4\1") & tables[^1]
  # Seen to fail with the feature "subset of a font with CFF outlines".
  try:
    discard newFontFace(fontFile(cff, version = "OTTO"))
    doAssert false, "took CFF outlines"
  except PdfUnsupportedError as error:
    doAssert error.feature == "an OpenType font with CFF outlines", error.feature
    doAssert error.msg ==
      "unsupported font feature: an OpenType font with CFF " &
      "outlines; embed a TrueType file (.ttf)", error.msg
  unsupported("wOFF"):
    discard newFontFace("wOFF" & fontFile(tables)[4 .. ^1])
  # A symbol font, and one that has no character table at all.
  let symbols = cmapTable([(3, 0, cmapRun()), (1, 0, cmapBytes())])
  for cmap in [symbols, ""]:
    unsupported("without a Unicode table"):
      discard newFontFace(fontFile(tables.with("cmap", cmap)))
  unsupported("cmap format 13"):
    discard newFontFace(fontFile(tables.with("cmap", cmapTable([(3, 10, be16(13))]))))

block scriptsOnly:
  # A Unicode table is enough, whatever it lists. Before, U+05D0 alone was refused as
  # "a font without a Unicode table"; the script is named when the text is measured.
  proc loaded(pairs: openArray[(int, int)]): FontFace =
    newFontFace(fontFile(tablesOf(4, pairs)))

  proc named(font: FontFace, code: int, feature: string) =
    let text = Rune(code).toUTF8
    doAssert font.firstUnencodable(text) == 0, toHex(code)
    unsupported(feature):
      discard font.textWidth(10, text)

  let hebrew = loaded([(0x05D0, 1)])
  named(hebrew, 0x05D0, "text from right to left")
  doAssert hebrew.firstUnencodable("A") == 0
  doAssertRaises PdfEncodingError:
    discard hebrew.textWidth(10, "A")

  let joining = loaded([(0x0915, 1)])
  named(joining, 0x0915, "text whose letters join or change places")
  doAssert joining.firstUnencodable("A") == 0

  let mixed = loaded([(0x05D0, 1), (0x0915, 2)])
  named(mixed, 0x05D0, "text from right to left")
  named(mixed, 0x0915, "text whose letters join or change places")
  doAssert mixed.firstUnencodable("\u05D0\u0915") == 0
  doAssert mixed.firstUnencodable("A") == 0

  let none = loaded([])
  doAssert none.firstUnencodable("") == -1
  doAssert none.textWidth(10, "") == 0
  doAssert none.firstUnencodable("A") == 0
  try:
    discard none.textWidth(10, "A")
    doAssert false, "expected an encoding error"
  except PdfEncodingError as error:
    doAssert "U+0041" in error.msg, error.msg
  named(none, 0x05D0, "text from right to left")
  named(none, 0x0915, "text whose letters join or change places")

  # Line ends alone are a Unicode table too, then refused as the other controls.
  let lineEnds = loaded([(0x000A, 1), (0x2028, 2), (0x2029, 3)])
  for code in [0x000A, 0x2028, 0x2029]:
    let text = Rune(code).toUTF8
    doAssert lineEnds.firstUnencodable(text) == 0, toHex(code)
    doAssertRaises PdfEncodingError:
      discard lineEnds.textWidth(10, text)

block shortBearing:
  # Every width is here (500 600 700 800) and the last bearing is not. Before, that was
  # "without the widths". The outline moves nothing and is incomplete, as a reader does.
  let font = newFontFace(
    fontFile(tablesOf(4, abc).with("hmtx", be16(500, 0, 600, 0, 700, 0, 800)))
  )
  doAssert font.textWidth(1000, "ABC") == 2100
  doAssert font.firstUnencodable("ABC") == -1
  doAssert font.parsed.outline(3).advance == float32(0.8)
  doAssert font.parsed.outline(3).incomplete
  doAssert not font.parsed.outline(2).incomplete

block noWidthsCounted:
  # A sound hmtx, of which hhea counts nothing: every letter written would stand on the last.
  var tables = tablesOf(4, abc)
  for table in tables.mitems:
    if table.tag == "hhea":
      table.bytes[34 .. 35] = be16(0)
  syntaxError("widths of all"):
    discard newFontFace(fontFile(tables))

block collections:
  let file = collection([tablesOf(4, abc), tablesOf(4, [(ord('A'), 3)])])
  doAssert newFontFace(file).textWidth(1000, "A") == 600
  doAssert newFontFace(file, 1).textWidth(1000, "A") == 800
  syntaxError("font number 2"):
    discard newFontFace(file, 2)

block damagedFiles:
  let tables = tablesOf(4, abc)
  syntaxError("ends early"):
    discard newFontFace("")
  syntaxError("not a TrueType"):
    discard newFontFace("%PDF-1.7\n%%EOF\n")
  syntaxError("loca"):
    discard newFontFace(fontFile(tables.with("loca", "")))
  # Letters would be written with the width of another one.
  syntaxError("without the widths"):
    discard newFontFace(fontFile(tables.with("hmtx", be16(500, 0, 600, 0, 700))))
  let wrongGlyph = charTable([(ord('A'), 9)])
  for cmap in [wrongGlyph, charTable(abc)[0 .. ^2]]:
    syntaxError("without a sound character"):
      discard newFontFace(fontFile(tables.with("cmap", cmap)))
  # Every letter is damaged.
  syntaxError("without a sound character"):
    discard newFontFace(fontFile(tables.with("glyf", letter[0 .. ^4])))

block cutLoca:
  # The letters behind the end of loca are missing, the others stay.
  let tables = tablesOf(4, abc)
  for table in tables:
    if table.tag == "loca":
      let font = newFontFace(fontFile(tables.with("loca", table.bytes[0 .. 5])))
      doAssert font.firstUnencodable("ABC") == 1

block cutFiles:
  # Behind the end of the file the letters are missing, one after the other: first the font
  # has all, then fewer, then it is refused. No letter it keeps has another width.
  let tables = tablesOf(4, abc)
  var ordered: seq[FontTable] = @[]
  for table in tables:
    if table.tag != "glyf":
      ordered.add table
  for table in tables:
    if table.tag == "glyf":
      ordered.add table
  let file = fontFile(ordered)
  var kept: set[char] = {'A' .. 'C'}
  var seen: seq[int] = @[]
  for size in countdown(file.len, 0):
    var now: set[char] = {}
    try:
      let font = newFontFace(file[0 ..< size])
      for (c, glyph) in [('A', 1), ('B', 2), ('C', 3)]:
        if font.firstUnencodable($c) == -1:
          now.incl c
          doAssert font.textWidth(1000, $c) == float64(500 + 100 * glyph)
      doAssert now != {}
    except PdfSyntaxError:
      discard
    doAssert now <= kept
    kept = now
    if seen.len == 0 or seen[^1] != kept.card:
      seen.add kept.card
  doAssert seen == [3, 2, 1, 0]

block overlaidGlyphs:
  # Glyphs 3, 5 and 7 have the same bytes, more than the file has all together. A subset of
  # them would leave glyph 9 empty, though the font has it whole when glyph 1 is read first.
  let
    big = be16(1, 0, 0, 0, 0) & be16(0) & be16(1001) & repeat('i', 1001) & "\x31\0"
    composite = compositeGlyph(be16(0x0003, 9, 10, 20))
    small = composite.len
    large = small + letter.len + letter.len mod 2
    glyf = composite & letter & repeat('\0', letter.len mod 2) & big
    stop = glyf.len
  func loca(starts: varargs[int]): string =
    for start in starts:
      result.add be16(start div 2)

  var tables = tablesOf(10, [(0x41, 1), (0x42, 3), (0x43, 5), (0x44, 7), (0x45, 9)])
  tables = tables.with("glyf", glyf).with("prep", repeat('p', 1000)).with(
      "loca", loca(0, 0, small, large, stop, large, stop, large, stop, small, large)
    )
  let file = fontFile(tables)
  var damaged: seq[uint16] = @[]
  discard parseSfnt(file, 0xFFFF).subset([3'u16, 5, 7, 9], damaged)
  doAssert 9'u16 in damaged, "the case is not the one described"
  syntaxError("lie over one another"):
    discard newFontFace(file)

proc measure(font: FontFace): float64 =
  font.textWidth(1000, "ABC")

proc handedOver(font: sink FontFace): FontFace =
  font

proc lendOut(font: FontFace) =
  ## Gives a copy away, which is gone when this returns.
  let back = handedOver(font)
  doAssert back == font

block copies:
  var first = fontOf(4, abc)
  var second = first
  doAssert second == first and first != fontOf(4, abc)
  first = fontOf(4, [(ord('A'), 3)])
  doAssert second.measure == 2100 and first.textWidth(1000, "A") == 800
  # Onto itself, directly and through another name.
  second = second
  let same = addr second
  second = same[]
  doAssert second.measure == 2100
  # A copy in a parameter that takes the font, and copies in a seq that go before the font.
  let occupied = getOccupiedMem()
  second.lendOut()
  doAssert getOccupiedMem() >= occupied, "the parameter took the font with it"
  block:
    var many: seq[FontFace] = @[]
    for _ in 0 ..< 100:
      many.add second
    many.setLen(10)
    for font in many:
      doAssert font.measure == 2100
  first = second
  second = FontFace()
  doAssert first.measure == 2100

block moves:
  var first = fontOf(4, abc)
  block:
    var second = move(first)
    doAssert second.measure == 2100
    doAssert first == FontFace()
    doAssertRaises PdfValueError:
      discard first.measure
    first = move(second)
  doAssert first.measure == 2100
  doAssert handedOver(move(first)).measure == 2100
  first = fontOf(4, abc)
  doAssert first.measure == 2100

block freedWithTheLastCopy:
  # Each file has 200,000 bytes. With `-d:useMalloc` Nim counts none, and this shows nothing.
  let file = fontFile(tablesOf(4, abc).with("prep", repeat('p', 200_000)))
  proc use() =
    let font = newFontFace(file)
    var copies = @[font, font]
    copies.add copies[0]
    doAssert copies[2].measure == 2100

  use()
  let before = getOccupiedMem()
  for _ in 0 ..< 20:
    use()
  doAssert getOccupiedMem() - before < 200_000

proc copyAndMeasure(font: FontFace) {.thread.} =
  for round in 0 ..< 2000:
    let mine = font
    var others = @[mine, font]
    doAssert others[round mod 2].measure == 2100
    doAssert mine.firstUnencodable("ABCD") == 3

block threads:
  var workers: array[Threads, Thread[FontFace]]
  var font = fontOf(4, abc)
  for worker in workers.mitems:
    createThread(worker, copyAndMeasure, font)
  # The threads keep the font when its first owner lets go.
  let kept = font
  font = FontFace()
  joinThreads(workers)
  doAssert kept.measure == 2100

var made: FontFace

proc makeFont() {.thread.} =
  {.cast(gcsafe).}:
    made = fontOf(4, abc)

block madeOnAThreadThatEnded:
  var worker: Thread[void]
  createThread(worker, makeFont)
  joinThread(worker)
  doAssert made.measure == 2100
  made = FontFace()

block fuzzTwin:
  # The same checks as the fuzz target: every seed whole, cut short and with changed bytes.
  var rng = initRand(5)
  for seed in faceSeeds():
    doAssert newFontFace(seed).parsed.glyphCount == 4
    for size in 0 .. seed.len:
      checkFont(seed.toOpenArrayByte(0, size - 1))
    for _ in 0 ..< 2000:
      var damaged = seed
      for _ in 0 .. rng.rand(3):
        damaged[rng.rand(damaged.high)] =
          rng.sample(['\0', '\1', '\x7F', '\x80', '\xFF', char(rng.rand(255))])
      checkFont(damaged.toOpenArrayByte(0, damaged.high))
