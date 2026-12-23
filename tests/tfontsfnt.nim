## Reads fonts that the test builds byte by byte.
## Before the module existed, importing it failed. Removing any one of its checks (bytes left
## in a table, table inside the file, required tables, file type, font number, units per em,
## glyph count and limit, width count) breaks a case below. So does removing a bound of a
## character search or a check of what a character table claims.

import std/[assertions, options, random, strutils]
from std/unicode import Rune
import nimPDFio/limits
import nimPDFio/fonts/sfnt
import ./fuzz/ffontsfnt

const NoLimit = 0xFFFF

func with(tables: seq[FontTable], tag, bytes: string): seq[FontTable] =
  ## Replaces a table, or adds it.
  result = @[]
  for table in tables:
    if table.tag != tag:
      result.add table
  result.add (tag, bytes)

func fontWith(tag, bytes: string): string =
  fontFile(requiredTables().with(tag, bytes))

func patched(s: string, pos: int, bytes: string): string =
  s[0 ..< pos] & bytes & s[pos + bytes.len .. ^1]

func bytesOf(tag: string): string =
  for table in requiredTables():
    if table.tag == tag:
      result = table.bytes

template syntaxError(message: string, body: untyped) =
  block:
    try:
      body
      doAssert false, "expected a syntax error: " & message
    except PdfSyntaxError as error:
      doAssert message in error.msg, error.msg

template refused(message, file: string, index = 0) =
  syntaxError(message):
    discard parseSfnt(file, NoLimit, index)

block requiredTablesOnly:
  let file = fontFile(requiredTables())
  let font = parseSfnt(file, 4)
  doAssert font.data == file
  doAssert font.fontCount == 1
  doAssert font.glyphCount == 4
  doAssert font.unitsPerEm == 1000
  doAssert [font.xMin, font.yMin, font.xMax, font.yMax] == [-50, -200, 900, 800]
  doAssert [font.ascent, font.descent, font.lineGap] == [750, -250, 90]
  doAssert font.familyName == "" and font.postScriptName == ""
  doAssert font.os2.isNone
  doAssert font.italicAngle == 0.0 and not font.fixedPitch
  doAssert font.glyphName(1) == ""

block widths:
  let font = parseSfnt(fontFile(requiredTables()), NoLimit)
  doAssert font.advanceWidth(0) == 500
  doAssert font.advanceWidth(1) == 600
  doAssert font.advanceWidth(3) == 600, "the last width repeats"
  doAssert font.advanceWidth(4) == 0
  doAssert font.advanceWidth(high(int)) == 0

block moreWidthsThanGlyphs:
  # hhea still has the count of the whole font, hmtx was cut to the glyphs that are left.
  let hhea = bytesOf("hhea").patched(34, be16(900))
  let tables = requiredTables().with("hhea", hhea)
  let font =
    parseSfnt(fontFile(tables.with("hmtx", be16(1, 0, 2, 0, 3, 0, 4, 0))), NoLimit)
  doAssert font.advanceWidth(3) == 4
  doAssert font.advanceWidth(4) == 0
  refused("ends early", fontFile(tables))

block fileTypes:
  for version in [TrueType, "true", "OTTO"]:
    doAssert parseSfnt(fontFile(requiredTables(), version), NoLimit).glyphCount == 4
  for version in ["wOFF", "wOF2", "typ1"]:
    try:
      discard parseSfnt(fontFile(requiredTables(), version), NoLimit)
      doAssert false, "expected an unsupported file type: " & version
    except PdfUnsupportedError as error:
      doAssert version in error.feature
  refused("not a TrueType", "%PDF-1.7 and so on")
  refused("ends early", "")
  refused("ends early", "OTT")
  refused("ends early", TrueType & be16(65535, 0, 0))

block collections:
  let second = requiredTables().with("maxp", be32(0x10000) & be16(9))
  let file = collection([requiredTables(), second])
  doAssert parseSfnt(file, NoLimit).glyphCount == 4
  let font = parseSfnt(file, NoLimit, 1)
  doAssert font.glyphCount == 9
  doAssert font.fontCount == 2
  doAssert font.advanceWidth(8) == 600
  refused("without a font number 2", file, 2)
  refused("without a font number 1", fontFile(requiredTables()), 1)
  refused("without a font number 0", "ttcf" & be32(0x10000, 0))
  refused("ends early", "ttcf" & be32(0x10000, 0xFFFFFFFF, 0))
  refused("ends early", "ttcf" & be32(0x10000, 1, 0xFFFFFFF0))
  refused("not a TrueType", "ttcf" & be32(0x10000, 1, 0))

block missingTables:
  for tag in ["head", "hhea", "hmtx", "maxp"]:
    var tables: seq[FontTable] = @[]
    for table in requiredTables():
      if table.tag != tag:
        tables.add table
    refused("without the table \"" & tag & "\"", fontFile(tables))

block damagedRequiredTables:
  refused("zero units", fontWith("head", bytesOf("head").patched(18, be16(0))))
  refused("without glyphs", fontWith("maxp", be32(0x10000) & be16(0)))
  refused(
    "without glyph widths", fontWith("hhea", bytesOf("hhea").patched(34, be16(0)))
  )
  refused("ends early", fontWith("hmtx", be16(500, 10, 600)))
  for tag in ["head", "hhea", "maxp"]:
    refused("ends early", fontWith(tag, ""))

block glyphLimit:
  try:
    discard parseSfnt(fontFile(requiredTables()), 3)
    doAssert false, "expected the glyph limit"
  except PdfLimitError as error:
    doAssert error.limit == "maxGlyphs"

block tablesOutsideTheFile:
  # The first directory entry, at byte 12, is that of head: its offset at 20, its size at 24.
  let file = fontFile(requiredTables())
  refused("runs past", file.patched(20, be32(file.len)))
  refused("runs past", file.patched(20, be32(0xFFFFFFFF)))
  refused("runs past", file.patched(24, be32(0xFFFFFFFF)))
  refused("runs past", file.patched(20, be32(0xFFFFFFFF, 0xFFFFFFFF)))
  # A table that parsing does not read is reported when it is asked for.
  let cut = fontFile(requiredTables() & (tag: "zzzz", bytes: "outlines"))[0 .. ^2]
  let font = parseSfnt(cut, NoLimit)
  syntaxError("\"zzzz\" runs past"):
    discard font.tableRange("zzzz")

block tableBytes:
  let font = parseSfnt(fontWith("glyf", "outlines"), NoLimit)
  doAssert font.data[font.tableRange("glyf")] == "outlines"
  doAssert font.tableRange("loca").len == 0
  let empty = font.tableRange("CFF ")
  doAssert font.data.toOpenArrayByte(empty.a, empty.b).len == 0

block overlappingAndRepeatedTables:
  # A table laid over head reads the same bytes.
  let file = fontFile(requiredTables() & (tag: "glyf", bytes: "12345678"))
  let headStart = 12 + 16 * 5
  let overlaid = parseSfnt(file.patched(12 + 16 * 4 + 8, be32(headStart, 60)), NoLimit)
  doAssert overlaid.tableRange("glyf") == headStart .. headStart + 59
  doAssert overlaid.unitsPerEm == 1000
  # The first of two entries counts.
  let twice = requiredTables() & (tag: "maxp", bytes: be32(0x10000) & be16(9))
  doAssert parseSfnt(fontFile(twice), NoLimit).glyphCount == 4

block names:
  let table = nameTable(
    [
      (1, 0, 0, 1, "Mac"),
      (3, 1, 0x407, 1, "\0D"),
      (3, 1, 0x409, 1, "\0A\0\xE9\xD8\x3D\xDE\x00"),
      (0, 3, 0, 1, "\0U"),
      (3, 1, 0x409, 2, "\0B"),
      (1, 0, 0, 6, "Name-Bold"),
    ]
  )
  let font = parseSfnt(fontWith("name", table), NoLimit)
  doAssert font.familyName == "Aé😀"
  doAssert font.postScriptName == "Name-Bold"

block nameEncodings:
  proc family(platform, encoding, language: int, text: string): string =
    let table = nameTable([(platform, encoding, language, 1, text)])
    parseSfnt(fontWith("name", table), NoLimit).familyName

  doAssert family(1, 0, 0, "Caf\x8E \x80\xFF") == "Café Äˇ"
  doAssert family(3, 0, 0x409, "\0S") == "S"
  doAssert family(3, 1, 0x407, "\0D") == "D"
  doAssert family(1, 1, 0, "\x83\x41") == "", "Shift JIS is not read"
  doAssert family(3, 1, 0x409, "\xD8\x3D") == "\uFFFD"
  doAssert family(3, 1, 0x409, "\xD8\x3D\0A") == "\uFFFDA"
  doAssert family(3, 1, 0x409, "\xDE\x00\0A") == "\uFFFDA"
  doAssert family(3, 1, 0x409, "\xDE\x00\xDE\x00") == "\uFFFD\uFFFD"
  syntaxError("ends early"):
    discard family(3, 1, 0x409, "\0Ab")

block damagedNames:
  refused("ends early", fontWith("name", be16(0, 65535, 6, 0, 0)))
  let table = nameTable([(3, 1, 0x409, 1, "\0A")])
  refused("ends early", fontWith("name", table.patched(14, be16(4))))
  refused("ends early", fontWith("name", table.patched(16, be16(1))))
  refused("ends early", fontWith("name", table.patched(4, be16(65535))))

block standardGlyphNames:
  let tables = requiredTables().with("maxp", be32(0x10000) & be16(300))
  let file = fontFile(tables.with("post", postTable(0x10000)))
  let font = parseSfnt(file, NoLimit)
  doAssert font.italicAngle == -12.5
  doAssert font.underlinePosition == -100 and font.underlineThickness == 50
  doAssert font.fixedPitch
  doAssert font.glyphName(0) == ".notdef"
  doAssert font.glyphName(3) == "space"
  doAssert font.glyphName(36) == "A"
  doAssert font.glyphName(97) == "asciitilde"
  doAssert font.glyphName(98) == "Adieresis"
  doAssert font.glyphName(257) == "dcroat"
  doAssert font.glyphName(258) == ""
  doAssert font.glyphName(300) == ""

block listedGlyphNames:
  let names = be16(3, 36, 259, 258) & "\x03one\x00"
  let font = parseSfnt(fontWith("post", postTable(0x20000, names)), NoLimit)
  doAssert font.glyphName(0) == "A"
  doAssert font.glyphName(1) == ""
  doAssert font.glyphName(2) == "one"
  doAssert font.glyphName(3) == "", "the post table names 3 of the 4 glyphs"
  doAssert font.glyphName(4) == ""
  # The table may name more glyphs than are left in the font.
  let five = be16(5, 1, 2, 3, 4, 5)
  let stripped = parseSfnt(fontWith("post", postTable(0x20000, five)), NoLimit)
  doAssert stripped.glyphName(3) == "exclam"
  doAssert stripped.glyphName(4) == ""

block damagedGlyphNames:
  proc post(names: string): string =
    fontWith("post", postTable(0x20000, names))

  refused("ends early", post(be16(65535, 0, 0, 0, 0)))
  refused("ends early", post(be16(1, 258)))
  refused("ends early", post(be16(1, 65535) & "\x01a"))
  refused("ends early", post(be16(1, 258) & "\x04abc"))
  refused("ends early", fontWith("post", be32(0x30000)))

block otherGlyphNames:
  let none = parseSfnt(fontWith("post", postTable(0x30000)), NoLimit)
  doAssert none.glyphName(1) == ""
  let old = parseSfnt(fontWith("post", postTable(0x25000)), NoLimit)
  doAssert old.italicAngle == -12.5
  doAssertRaises PdfUnsupportedError:
    discard old.glyphName(1)

block os2:
  let font = parseSfnt(fontWith("OS/2", os2Table(4)), NoLimit)
  doAssert font.os2.get ==
    Os2Metrics(
      weightClass: 700,
      widthClass: 5,
      embedding: 4,
      familyClass: 0x0802,
      selection: 0x21,
      typoAscent: 740,
      typoDescent: -240,
      typoLineGap: 80,
      winAscent: 900,
      winDescent: 210,
      xHeight: 510,
      capHeight: 710,
    )
  # Version 1 ends before the heights, and what follows it is not theirs.
  doAssert parseSfnt(fontWith("OS/2", os2Table(1)), NoLimit).os2.get.xHeight == 0
  let short = parseSfnt(fontWith("OS/2", os2Table(4)[0 ..< 86]), NoLimit).os2.get
  doAssert short.typoAscent == 740 and short.capHeight == 0
  let shortest = parseSfnt(fontWith("OS/2", os2Table(0)[0 ..< 68]), NoLimit).os2.get
  doAssert shortest.weightClass == 700 and shortest.typoAscent == 0
  refused("ends early", fontWith("OS/2", os2Table(4)[0 ..< 60]))

proc cmapFont(
    subtables: varargs[tuple[platform, encoding: int, bytes: string]]
): string =
  fontWith("cmap", cmapTable(subtables))

template glyphsAre(platform, encoding: int, bytes: string, expected: untyped) =
  ## Checks (code, glyph) pairs of one subtable.
  block:
    let font = parseSfnt(cmapFont((platform, encoding, bytes)), NoLimit)
    for (code, glyph) in expected:
      let found = font.glyphOf(platform, encoding, code)
      doAssert found == glyph, "code " & $code & " gave glyph " & $found

block byteCodes:
  glyphsAre(1, 0, cmapBytes()):
    [(65, 1), (255, 3), (0, 0), (66, 0), (-1, 0), (256, 0), (65 + 256, 0)]

block segmentCodes:
  glyphsAre(3, 1, cmapSegments()):
    [
      (0x1F, 0),
      (0x20, 1),
      (0x21, 2),
      (0x22, 3), # by delta
      (0x23, 0),
      (0x40, 0), # between the segments
      (0x41, 3),
      (0x42, 0),
      (0x43, 2), # by idRangeOffset, 0x42 without a glyph
      (0x44, 0),
      (0xFFFE, 0),
      (0xFFFF, 0),
      (0x10020, 0),
      (-1, 0),
    ]
  # Without the closing segment, nothing follows the last one.
  let single = be16(4, 24, 0, 2, 2, 0, 0) & be16(0x22, 0, 0x20, -0x1F, 0)
  glyphsAre(3, 1, single):
    [(0x20, 1), (0x22, 3), (0x23, 0), (0xFFFF, 0)]

block runOfCodes:
  glyphsAre(3, 0, cmapRun()):
    [
      (0xF040, 0),
      (0xF041, 2),
      (0xF042, 0),
      (0xF043, 1),
      (0xF044, 0),
      (0x41, 0),
      (-1, 0),
    ]

block groupedCodes:
  glyphsAre(3, 10, cmapGroups()):
    [
      (0x60, 0),
      (0x61, 1),
      (0x62, 2),
      (0x63, 0),
      (0x1F5FF, 0),
      (0x1F600, 3),
      (0x1F601, 0),
      (-1, 0),
    ]
  let many = block:
    var groups = ""
    for i in 0 ..< 1000:
      groups.add be32(10 * i, 10 * i + 4, i mod 3)
    parseSfnt(
      cmapFont((3, 10, be16(12, 0) & be32(16 + groups.len, 0, 1000) & groups)), NoLimit
    )
  for code in 0 .. 10_010:
    let inside = code < 10_000 and code mod 10 <= 4
    let glyph =
      if inside:
        code div 10 mod 3 + code mod 10
      else:
        0
    # The font has 4 glyphs, so a greater number is no glyph.
    doAssert many.glyphOf(Rune(code)) == (if glyph < 4: glyph else: 0)

block missingGlyphs:
  # A glyph number the font does not have, up to one that needs 33 bits.
  let groups =
    be16(12, 0) & be32(40, 0, 2) & be32(1, 1, 4) & be32(2, 0xFFFFFFFF, 0xFFFFFFFF)
  glyphsAre(3, 10, groups):
    [(1, 0), (2, 0), (0x10FFFF, 0)]

block unicodeTables:
  proc glyphs(
      subtables: varargs[tuple[platform, encoding: int, bytes: string]]
  ): seq[int] =
    ## The glyphs of space, "a" and "A": which one is found tells the table that was asked.
    let font = parseSfnt(cmapFont(subtables), NoLimit)
    for c in " aA":
      result.add font.glyphOf(Rune(c))

  let
    segments = cmapSegments()
    groups = cmapGroups()
    variants = be16(14) & be32(10, 0)
  doAssert glyphs((0, 3, segments)) == [1, 0, 3]
  doAssert glyphs((0, 4, groups), (3, 1, segments)) == [0, 1, 0]
  doAssert glyphs((3, 1, segments), (3, 10, groups)) == [0, 1, 0]
  doAssert glyphs((0, 3, cmapBytes()), (3, 1, segments)) == [1, 0, 3]
  doAssert glyphs((0, 4, segments), (3, 10, groups)) == [0, 1, 0]
  doAssert glyphs((3, 1, segments), (3, 1, groups)) == [1, 0, 3], "the first one counts"
  doAssert glyphs((0, 5, variants), (3, 1, segments)) == [1, 0, 3]
  doAssert glyphs((3, 1, segments), (3, 10, be16(13))) == [1, 0, 3],
    "format 13 is not read"
  # None of these is a Unicode table.
  doAssert glyphs((0, 5, variants)) == [0, 0, 0]
  doAssert glyphs((3, 0, segments), (1, 0, cmapBytes())) == [0, 0, 0]
  doAssert parseSfnt(fontFile(requiredTables()), NoLimit).glyphOf(Rune('A')) == 0

block chosenTables:
  let font = parseSfnt(
    cmapFont((1, 0, cmapBytes()), (3, 0, cmapRun()), (3, 2, be16(2))), NoLimit
  )
  doAssert font.hasCmap(1, 0) and font.hasCmap(3, 0) and font.hasCmap(3, 2)
  doAssert not font.hasCmap(3, 1)
  doAssert font.glyphOf(1, 0, 65) == 1
  doAssert font.glyphOf(3, 0, 0xF041) == 2
  doAssert font.glyphOf(3, 1, 65) == 0
  try:
    discard font.glyphOf(3, 2, 65)
    doAssert false, "expected an unsupported format"
  except PdfUnsupportedError as error:
    doAssert error.feature == "cmap format 2"
  doAssertRaises PdfUnsupportedError:
    discard parseSfnt(cmapFont((3, 10, be16(13))), NoLimit).glyphOf(Rune('A'))

block damagedCmaps:
  refused("ends early", fontWith("cmap", be16(0)))
  refused("ends early", fontWith("cmap", be16(0, 65535, 3, 1, 0)))
  refused("ends early", fontWith("cmap", be16(0, 1, 3, 1) & be32(12)))
  refused("ends early", fontWith("cmap", be16(0, 1, 3, 1) & be32(0xFFFFFFFF)))
  refused("ends early", cmapFont((1, 0, cmapBytes()[0 .. ^2])))
  refused("ends early", cmapFont((3, 1, be16(4, 10, 0, 65535, 0))))
  refused("ends early", cmapFont((3, 1, cmapSegments()[0 ..< 38])))
  refused("ends early", cmapFont((3, 0, be16(6, 10, 0, 0, 65535))))
  refused("ends early", cmapFont((3, 0, cmapRun()[0 .. ^2])))
  refused("ends early", cmapFont((3, 10, be16(12, 0) & be32(16, 0, 65535))))
  refused("ends early", cmapFont((3, 10, be16(12, 0) & be32(16, 0, 0xFFFFFFFF))))
  refused("ends early", cmapFont((3, 10, cmapGroups()[0 .. ^2])))
  # An idRangeOffset is followed only for a character of its segment.
  let cut = parseSfnt(cmapFont((3, 1, cmapSegments()[0 .. ^3])), NoLimit)
  doAssert cut.glyphOf(Rune(0x41)) == 3
  syntaxError("ends early"):
    discard cut.glyphOf(Rune(0x43))
  # The length field says nothing: here it is 0.
  let wrongLength =
    parseSfnt(cmapFont((3, 1, cmapSegments().patched(2, be16(0)))), NoLimit)
  doAssert wrongLength.glyphOf(Rune(0x20)) == 1

block unsortedSegments:
  # Searching must end, and give a glyph of the font.
  let backwards = be16(12, 0) & be32(52, 0, 3) & be32(9, 9, 1, 5, 5, 2, 1, 1, 3)
  let font = parseSfnt(cmapFont((3, 10, backwards)), NoLimit)
  for code in 0 .. 10:
    doAssert font.glyphOf(Rune(code)) in 0 .. 3

block fuzzTwin:
  # The same checks as the fuzz target: every seed whole, cut short and with changed bytes.
  var rng = initRand(4)
  for seed in fontSeeds():
    doAssert parseSfnt(seed, NoLimit).glyphCount == 4
    checkFont(seed.toOpenArrayByte(0, seed.high))
    for size in 0 ..< seed.len:
      checkFont(seed.toOpenArrayByte(0, size - 1))
    for _ in 0 ..< 2000:
      var damaged = seed
      for _ in 0 .. rng.rand(3):
        damaged[rng.rand(damaged.high)] =
          rng.sample(['\0', '\1', '\x7F', '\x80', '\xFF', char(rng.rand(255))])
      checkFont(damaged.toOpenArrayByte(0, damaged.high))
