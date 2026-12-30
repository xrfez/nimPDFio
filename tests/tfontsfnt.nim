## Reads fonts that the test builds byte by byte.
## Before the module existed, importing it failed. Removing any one of its checks (bytes left
## in a table, table inside the file, required tables, file type, font number, units per em,
## glyph count and limit, width count) breaks a case below. So does removing a bound of a
## character search or a check of what a character table claims.
## While damage in the tables name, post, OS/2 and cmap refused the font, every use of
## `leavesOut` failed. So did the cases of widths missing from hmtx.
## While one bad name record or character table cost the font all of them, the blocks damagedNames
## and damagedCmaps failed. While a table that the end of the file cuts off was not read, the
## blocks cutWidths, cutTables and damagedTables failed. Removing any one check of what is kept of
## a cut table, of a name record or of a character table fails too.
## Removing the check that a character table's glyphs fit the font fails wideSegment first
## (`damagedTables == @["cmap"]` @[]); glyphsPastTheFont is that check for cmap glyph 50.
## While a length field or the next subtable ended a subtable, the blocks countsNotLengths,
## wrappedLength, countsReadOn, entryIntoSubtable and nestedSubtables failed. While the first
## offset ended the list of entries, offsetIntoTheEntries did. Removing the order test of the
## ends fails unsortedEnds, that of the groups unsortedGroups, both because damagedTables stays
## empty. Refusing equal ends fails repeatedEnds. Checking the glyphs of codes that an earlier
## range answers fails answeredCodes, repeatedEnds and sharedGlyphArray. Removing the limit on
## different subtables fails overlappingSegments and manySubtables.
## While there was no walk over the characters, the block characters did not compile. Taking a
## code of two ranges twice, yielding a range whose codes are all behind it, a surrogate, a code
## past U+10FFFF or a character without a glyph fails there, and so do an unread format that
## counts as no characters and codes asked for behind the last glyph.
## While hhea's count of 0 refused the font, noWidthsCounted failed, and without the listing of
## hhea it fails too.
## While `cffTable` did not look for a glyf table, or not at the version, cffTables failed.

import std/[assertions, options, random, strutils]
from std/unicode import Rune
import nimPDFio/limits
import nimPDFio/fonts/[sfnt, sfntcmap]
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

func fontOf47(cmap: string): string =
  ## Builds a font that has the glyphs 4 and 46, so that these are not turned into 0.
  let maxp = bytesOf("maxp").patched(4, be16(47))
  fontFile(requiredTables().with("maxp", maxp).with("cmap", cmap))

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

proc answers(font: SfntFont): string =
  ## Lists what the font says from the tables that a font can lack.
  result =
    $(font.familyName, font.postScriptName, font.os2) &
    $(
      font.italicAngle, font.underlinePosition, font.underlineThickness, font.fixedPitch
    )
  for glyph in 0 .. font.glyphCount:
    result.add ' ' & font.glyphName(glyph)
  for code in [0x20, 0x41, 0x43, 0x61, 0xF041]:
    result.add ' ' & $font.glyphOf(Rune(code))
    for (platform, encoding) in [(1, 0), (3, 0), (3, 1), (3, 10)]:
      result.add ' ' & $font.hasCmap(platform, encoding)
      result.add ' ' & $font.glyphOf(platform, encoding, code)

proc leavesOut(tag, bytes: string) =
  ## Checks that a damaged table is listed, and that the font is else as one without it.
  let font = parseSfnt(fontWith(tag, bytes), NoLimit)
  doAssert font.damagedTables == @[tag], $font.damagedTables
  doAssert answers(font) == answers(parseSfnt(fontFile(requiredTables()), NoLimit))
  doAssert font.glyphCount == 4 and font.advanceWidth(1) == 600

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
  doAssert font.damagedTables.len == 0

block widths:
  let font = parseSfnt(fontFile(requiredTables()), NoLimit)
  doAssert font.advanceWidth(0) == 500
  doAssert font.advanceWidth(1) == 600
  doAssert font.advanceWidth(3) == 600, "the last width repeats"
  doAssert font.advanceWidth(4) == 0
  doAssert font.advanceWidth(high(int)) == 0

block missingWidths:
  proc widths(tables: seq[FontTable]): seq[int] =
    let font = parseSfnt(fontFile(tables), NoLimit)
    doAssert font.damagedTables == @["hmtx"], $font.damagedTables
    for glyph in 0 .. font.glyphCount:
      result.add font.advanceWidth(glyph)

  # hhea claims 2 widths, each followed by 2 bytes that are not read.
  let tables = requiredTables()
  doAssert widths(tables.with("hmtx", be16(500, 10, 600))) == [500, 600, 600, 600, 0]
  doAssert widths(tables.with("hmtx", be16(500, 10) & "\2")) == [500, 500, 500, 500, 0]
  doAssert widths(tables.with("hmtx", be16(500))) == [500, 500, 500, 500, 0]
  doAssert widths(tables.with("hmtx", "\1")) == [0, 0, 0, 0, 0]
  doAssert widths(tables.with("hmtx", "")) == [0, 0, 0, 0, 0]
  # hhea still has the count of the whole font, hmtx was cut to the glyphs that are left.
  let whole = tables.with("hhea", bytesOf("hhea").patched(34, be16(900)))
  doAssert widths(whole.with("hmtx", be16(1, 0, 2, 0, 3, 0, 4, 0))) == [1, 2, 3, 4, 0]
  doAssert widths(whole) == [500, 600, 30, 30, 0]

block noWidthsCounted:
  # hmtx then has bearings alone, or nothing, or what a sound font has. None of it is read.
  let tables = requiredTables().with("hhea", bytesOf("hhea").patched(34, be16(0)))
  for hmtx in [be16(10, 20, 30, 40), "", be16(500, 10, 600, 20, 30, 40)]:
    let font = parseSfnt(fontFile(tables.with("hmtx", hmtx)), NoLimit)
    doAssert font.damagedTables == @["hhea"], $font.damagedTables
    for glyph in 0 .. font.glyphCount:
      doAssert font.advanceWidth(glyph) == 0
      doAssert font.leftSideBearing(glyph) == 0
  var without: seq[FontTable] = @[]
  for table in tables:
    if table.tag != "hmtx":
      without.add table
  refused("without the table \"hmtx\"", fontFile(without))

block moreWidthsThanGlyphs:
  let hhea = bytesOf("hhea").patched(34, be16(5))
  let hmtx = be16(1, 0, 2, 0, 3, 0, 4, 0, 5, 0)
  let tables = requiredTables().with("hhea", hhea).with("hmtx", hmtx)
  let font = parseSfnt(fontFile(tables), NoLimit)
  doAssert font.damagedTables.len == 0
  doAssert font.advanceWidth(3) == 4
  doAssert font.advanceWidth(4) == 0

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

func outside(file, tag: string): string =
  ## Makes a table claim more bytes than the file has.
  file.patched(file.rfind(tag) + 12, be32(0xFFFFFFFF))

block damagedTables:
  # Each table that a font can lack runs past the end of the file, alone and with the others.
  # Its size is wrong when another table follows, and nothing else says where it ends.
  let names = nameTable([(3, 1, 0x409, 1, "\0A"), (1, 0, 0, 6, "A-Bold")])
  let lesser = @[
    (tag: "name", bytes: names),
    (tag: "post", bytes: postTable(0x20000, be16(1, 36))),
    (tag: "OS/2", bytes: os2Table(4)),
    (tag: "cmap", bytes: cmapTable([(3, 1, cmapSegments())])),
  ]

  proc without(tag: string): seq[FontTable] =
    result = requiredTables()
    for table in lesser:
      if table.tag != tag:
        result.add table

  let all = without("")
  for (index, file) in {
    0: fontFile(all), 0: fontFile(all, "OTTO"), 1: collection([requiredTables(), all])
  }:
    doAssert parseSfnt(file, NoLimit, index).damagedTables.len == 0
    var allOutside = file
    for table in lesser:
      let font = parseSfnt(file.outside(table.tag), NoLimit, index)
      doAssert font.damagedTables == @[table.tag]
      # The last table ends with the file, so it is all there.
      let kept =
        if table.tag == "cmap":
          all
        else:
          without(table.tag)
      doAssert answers(font) == answers(parseSfnt(fontFile(kept), NoLimit)), table.tag
      allOutside = allOutside.outside(table.tag)
    doAssert parseSfnt(allOutside, NoLimit, index).damagedTables ==
      @["name", "post", "OS/2", "cmap"]
    for tag in ["head", "hhea", "maxp"]:
      refused("runs past", file.outside(tag), index)
    let font = parseSfnt(file.outside("hmtx"), NoLimit, index)
    doAssert font.damagedTables == @["hmtx"]
    doAssert font.advanceWidth(0) == 500 and font.advanceWidth(3) == 600

func cutTo(tables: seq[FontTable], tag, bytes: string, size: int): string =
  ## Builds a font that ends `size` bytes into its last table.
  let whole = fontFile(tables.with(tag, bytes))
  whole[0 ..< whole.rfind(bytes) + size]

block cutWidths:
  proc widths(file: string): seq[int] =
    let font = parseSfnt(file, NoLimit)
    doAssert font.damagedTables == @["hmtx"], $font.damagedTables
    for glyph in 0 .. font.glyphCount:
      result.add font.advanceWidth(glyph)

  let tables = requiredTables()
  let hmtx = be16(500, 10, 600, 20, 30, 40)
  doAssert widths(tables.cutTo("hmtx", hmtx, 11)) == [500, 600, 600, 600, 0]
  doAssert widths(tables.cutTo("hmtx", hmtx, 6)) == [500, 600, 600, 600, 0]
  doAssert widths(tables.cutTo("hmtx", hmtx, 5)) == [500, 500, 500, 500, 0]
  doAssert widths(tables.cutTo("hmtx", hmtx, 0)) == [0, 0, 0, 0, 0]
  # The table starts long after the file has ended.
  let file = fontFile(tables)
  let away = file.patched(file.find("hmtx") + 8, be32(0xFFFFFFF0))
  doAssert widths(away) == [0, 0, 0, 0, 0]
  # hhea claims more widths than there are: those of the next table's bytes are not widths.
  let greedy = tables.with("hhea", bytesOf("hhea").patched(34, be16(900)))
  let followed = fontFile(greedy.with("hmtx", hmtx) & (tag: "zzzz", bytes: be16(7, 7)))
  doAssert widths(followed.outside("hmtx")) == [500, 600, 30, 30, 0]

block cutTables:
  proc cut(tag, bytes: string, size: int): SfntFont =
    result = parseSfnt(requiredTables().cutTo(tag, bytes, size), NoLimit)
    doAssert result.damagedTables == @[tag], $result.damagedTables

  let names = nameTable([(1, 0, 0, 6, "A-Bold"), (3, 1, 0x409, 1, "\0A\0b")])
  doAssert cut("name", names, names.len - 1).postScriptName == "A-Bold"
  doAssert cut("name", names, names.len - 1).familyName == ""
  doAssert cut("name", names, names.len - 5).postScriptName == ""
  doAssert cut("name", names, 5).postScriptName == ""

  let post = postTable(0x20000, be16(4, 36, 259, 258, 37) & "\3one\3two")
  proc glyphNames(size: int): seq[string] =
    let font = cut("post", post, size)
    doAssert font.italicAngle == -12.5 and font.fixedPitch
    for glyph in 0 .. 3:
      result.add font.glyphName(glyph)

  doAssert glyphNames(post.len - 1) == ["A", "", "one", "B"]
  doAssert glyphNames(post.len - 4) == ["A", "", "one", "B"]
  doAssert glyphNames(post.len - 5) == ["A", "", "", "B"]
  doAssert glyphNames(41) == ["A", "", "", ""]
  doAssert glyphNames(33) == ["", "", "", ""]
  let header = cut("post", post, 11)
  doAssert header.italicAngle == -12.5 and header.underlinePosition == -100
  doAssert header.underlineThickness == 0 and not header.fixedPitch
  let version = cut("post", postTable(0x10000), 7)
  doAssert version.italicAngle == 0.0 and version.glyphName(3) == "space"
  doAssert cut("post", post, 3).glyphName(0) == ""

  let os2 = cut("OS/2", os2Table(4), 20).os2.get
  doAssert os2 == Os2Metrics(weightClass: 700, widthClass: 5, embedding: 4)
  doAssert cut("OS/2", os2Table(4), 80).os2.get.winDescent == 210
  doAssert cut("OS/2", os2Table(4), 6).os2.get.weightClass == 700
  doAssert cut("OS/2", os2Table(4), 5).os2.isNone

  let cmap = cmapTable([(3, 1, cmapSegments()), (3, 0, cmapRun())])
  let characters = cut("cmap", cmap, cmap.len - 1)
  doAssert characters.glyphOf(Rune(0x20)) == 1 and not characters.hasCmap(3, 0)
  doAssert not cut("cmap", cmap, 60).hasCmap(3, 1)

  # A table that starts after the end is lost, the one before it is the last.
  let tables = requiredTables().with("name", names)
  let two = tables.cutTo("post", post, 0)
  let font = parseSfnt(two[0 .. ^4], NoLimit)
  doAssert font.damagedTables == ["name", "post"]
  doAssert font.postScriptName == "A-Bold" and font.familyName == ""
  # An empty table behind the last one takes nothing away from it.
  let withEmpty = fontFile(tables & (tag: "zzzz", bytes: "")) & "\0\0\0\0"
  doAssert parseSfnt(withEmpty.outside("name"), NoLimit).familyName == "Ab"

block tableBytes:
  let font = parseSfnt(fontWith("glyf", "outlines"), NoLimit)
  doAssert font.data[font.tableRange("glyf")] == "outlines"
  doAssert font.tableRange("loca").len == 0
  let empty = font.tableRange("CFF ")
  doAssert font.data.toOpenArrayByte(empty.a, empty.b).len == 0

block cffTables:
  # No other table is needed. "CFF " comes before "CFF2".
  let both = @[
    (tag: "CFF2", bytes: "newer"),
    (tag: "CFF ", bytes: "plain"),
    (tag: "head", bytes: ""),
  ]
  for (tables, bytes) in {
    both: "plain", both[0 .. 0]: "newer", both[2 .. 2]: "", requiredTables(): ""
  }:
    for file in [fontFile(tables, "OTTO"), collection([tables, requiredTables()])]:
      doAssert file[cffTable(file)] == bytes, bytes
  # Next to TrueType outlines the version tells which ones count, as in Poppler and MuPDF.
  let two = both & (tag: "glyf", bytes: "outlines")
  for (version, bytes) in {"OTTO": "plain", TrueType: "", "true": ""}:
    let file = fontFile(two, version)
    doAssert file[cffTable(file)] == bytes, version
  doAssert cffTable(collection([two, both])).len == 0
  let file = fontFile(both[1 .. 1], "OTTO")
  for damaged in [file[0 ..< file.len - 4], file[0 .. 20], "", "OTTO", "nonsense"]:
    doAssertRaises PdfSyntaxError:
      discard cffTable(damaged)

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
  leavesOut("name", nameTable([(3, 1, 0x409, 1, "\0Ab")]))

block damagedNames:
  leavesOut("name", be16(0, 65535, 6, 0, 0))
  let table = nameTable([(3, 1, 0x409, 1, "\0A")])
  leavesOut("name", table.patched(14, be16(4)))
  leavesOut("name", table.patched(16, be16(1)))
  leavesOut("name", table.patched(4, be16(65535)))
  # Only the damaged record is left out: other names stay, and so do other copies of its own.
  proc damaged(bytes: string): SfntFont =
    result = parseSfnt(fontWith("name", bytes), NoLimit)
    doAssert result.damagedTables == @["name"], $result.damagedTables

  let postScript = damaged(nameTable([(1, 0, 0, 1, "A"), (3, 1, 0x409, 6, "\0Ab")]))
  doAssert postScript.familyName == "A" and postScript.postScriptName == ""
  let copies =
    nameTable([(3, 1, 0x409, 1, "\0E"), (1, 0, 0, 1, "M"), (1, 0, 0, 6, "P")])
  doAssert parseSfnt(fontWith("name", copies), NoLimit).familyName == "E"
  for bytes in [copies.patched(14, be16(3)), copies.patched(16, be16(0xFFFF))]:
    doAssert damaged(bytes).familyName == "M" and damaged(bytes).postScriptName == "P"
  doAssert damaged(copies.patched(28, be16(9))).familyName == "E", "the copy not used"
  let unread = nameTable([(3, 1, 0x409, 1, "\0E"), (1, 1, 0, 1, "\x83\x41")])
  let font = parseSfnt(fontWith("name", unread.patched(26, be16(9))), NoLimit)
  doAssert font.familyName == "E" and font.damagedTables.len == 0,
    "a copy not read here"
  # The records that are there count, however many the table claims.
  let claiming = damaged(copies.patched(2, be16(65535)))
  doAssert claiming.familyName == "E" and claiming.postScriptName == "P"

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
  leavesOut("post", postTable(0x20000, be16(65535, 0, 0, 0, 0)))
  leavesOut("post", postTable(0x20000, be16(1, 258)))
  leavesOut("post", postTable(0x20000, be16(1, 65535) & "\x01a"))
  leavesOut("post", postTable(0x20000, be16(1, 258) & "\x04abc"))
  # Neither the names nor the angle is kept when the header ends early.
  for size in [3, 7, 10, 15]:
    leavesOut("post", postTable(0x10000)[0 ..< size])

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
  leavesOut("OS/2", os2Table(4)[0 ..< 60])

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

block characters:
  proc walked(
      subtables: varargs[tuple[platform, encoding: int, bytes: string]]
  ): seq[(int, int)] =
    ## The characters and glyphs of a font. Every one that a search finds must be there.
    let font = parseSfnt(cmapFont(subtables), NoLimit)
    for (r, glyph) in font.characters:
      result.add (int(r), glyph)
    if font.damagedTables.len == 0:
      var found: seq[(int, int)] = @[]
      for code in 0 .. 0x1F700:
        let glyph = font.glyphOf(Rune(code))
        if glyph != 0 and code notin 0xD800 .. 0xDFFF:
          found.add (code, glyph)
      doAssert result == found

  func groups(ranges: varargs[(int, int, int)]): string =
    result = be16(12, 0) & be32(16 + 12 * ranges.len, 0, ranges.len)
    for (first, last, glyph) in ranges:
      result.add be32(first, last, glyph)

  doAssert walked((0, 3, cmapBytes())) == [(65, 1), (255, 3)]
  doAssert walked((3, 1, cmapSegments())) ==
    [(0x20, 1), (0x21, 2), (0x22, 3), (0x41, 3), (0x43, 2)]
  doAssert walked((3, 1, cmapRun())) == [(0xF041, 2), (0xF043, 1)]
  doAssert walked((3, 10, cmapGroups())) == [(0x61, 1), (0x62, 2), (0x1F600, 3)]
  # Only the best Unicode table counts, and without one there are no characters.
  doAssert walked((3, 1, cmapSegments()), (3, 10, cmapGroups())).len == 3
  doAssert walked((3, 0, cmapRun()), (1, 0, cmapBytes())).len == 0
  # Where ranges overlap, the first that ends at the code or later answers it.
  doAssert walked((3, 10, groups((1, 3, 1), (2, 4, 0), (4, 4, 2), (3, 6, 0)))) ==
    [(1, 1), (2, 2), (3, 3), (4, 2), (5, 2), (6, 3)]
  # Out of order: a search finds code 40 and misses 100. The walk leaves out both, the one
  # because its range ends below 100, the other because it gives what a search finds.
  let mixed = groups((100, 100, 1), (20, 20, 1), (40, 40, 2), (200, 200, 3))
  doAssert parseSfnt(cmapFont((3, 10, mixed)), NoLimit).glyphOf(Rune(40)) == 2
  doAssert walked((3, 10, mixed)) == [(200, 3)]
  doAssert walked((3, 10, groups((0xD7FE, 0xD800, 1), (0xDFFF, 0xE001, 1)))) ==
    [(0xD7FE, 1), (0xD7FF, 2), (0xE000, 2), (0xE001, 3)]
  doAssert walked((3, 10, groups((0x10FFFE, 0x110001, 1)))) ==
    [(0x10FFFE, 1), (0x10FFFF, 2)]
  # A few bytes can list all codes. Those behind the last glyph are not even asked for.
  let every = cmapTable([(3, 10, groups((0, 0x10FFFF, 2)))])
  var asked = 0'i64
  for codes in parseCmap(every, 0 .. every.high, 4).unicodeRanges(every, 4):
    asked += codes.b - codes.a + 1
  doAssert asked == 2
  try:
    for _ in parseSfnt(cmapFont((3, 10, be16(13))), NoLimit).characters:
      discard
    doAssert false, "expected an unsupported format"
  except PdfUnsupportedError as error:
    doAssert error.feature == "cmap format 13"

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
  leavesOut("cmap", be16(0))
  leavesOut("cmap", be16(0, 65535, 3, 1, 0))
  leavesOut("cmap", be16(0, 1, 3, 1) & be32(12))
  leavesOut("cmap", be16(0, 1, 3, 1) & be32(0xFFFFFFFF))
  for (platform, encoding, bytes) in [
    (1, 0, cmapBytes()[0 .. ^2]),
    (3, 1, be16(4, 10, 0, 65535, 0)),
    (3, 1, be16(4, 10, 0, 0, 0)), # No segments, and the header is cut.
    (3, 1, cmapSegments()[0 ..< 38]),
    (3, 0, be16(6, 10, 0, 0, 65535)),
    (3, 0, cmapRun()[0 .. ^2]),
    (3, 10, be16(12, 0) & be32(16, 0, 65535)),
    (3, 10, be16(12, 0) & be32(16, 0, 0xFFFFFFFF)),
    (3, 10, cmapGroups()[0 .. ^2]),
    # The idRangeOffset of the second segment leads outside for its last character.
    (3, 1, cmapSegments()[0 .. ^2]),
  ]:
    leavesOut("cmap", cmapTable([(platform, encoding, bytes)]))
    # Beside a sound subtable only the damaged one is left out, whichever is listed first.
    let table = cmapTable([(0, 3, cmapSegments()), (platform, encoding, bytes)])
    let swapped = table[0 .. 3] & table[12 .. 19] & table[4 .. 11] & table[20 .. ^1]
    for table in [table, swapped]:
      let font = parseSfnt(fontWith("cmap", table), NoLimit)
      doAssert font.damagedTables == @["cmap"], $font.damagedTables
      doAssert font.glyphOf(Rune(0x20)) == 1 and font.glyphOf(0, 3, 0x43) == 2
      doAssert not font.hasCmap(platform, encoding)
  # The length field says nothing: here it is 0.
  let wrongLength =
    parseSfnt(cmapFont((3, 1, cmapSegments().patched(2, be16(0)))), NoLimit)
  doAssert wrongLength.damagedTables.len == 0
  doAssert wrongLength.glyphOf(Rune(0x20)) == 1

block damagedCmapEntries:
  proc damaged(bytes: string): SfntFont =
    result = parseSfnt(fontWith("cmap", bytes), NoLimit)
    doAssert result.damagedTables == @["cmap"], $result.damagedTables

  let segments = cmapSegments()
  # Of two entries with the same key, a damaged one does not count as the first.
  let second =
    damaged(cmapTable([(3, 1, segments), (3, 1, segments)]).patched(8, be32(-1)))
  doAssert second.glyphOf(Rune(0x20)) == 1
  # Every entry of a damaged subtable is left out.
  let shared = cmapTable([(3, 1, ""), (0, 3, segments[0 .. ^2])])
  doAssert not damaged(shared).hasCmap(3, 1) and not damaged(shared).hasCmap(0, 3)
  # The entries that are there count, however many the table claims.
  doAssert damaged(be16(0, 65535, 3, 1) & be32(12) & segments).glyphOf(Rune(0x20)) == 1
  # A subtable whose damaged count takes in all bytes behind it does not cost the next one.
  let greedy = be16(4, 0, 0, 40, 0, 0, 0) & be16(9, 0xFFFF).repeat(20)
  let table = cmapTable([(1, 0, greedy), (3, 1, segments), (3, 0, cmapBytes())])
  let next = damaged(table)
  doAssert not next.hasCmap(1, 0) and next.glyphOf(Rune(0x20)) == 1

block closingSegment:
  # Fonts exist whose closing segment, 0xFFFF alone, has an offset that leads nowhere.
  let closing =
    be16(4, 32, 0, 4, 0, 0, 0) & be16(0x22, 0xFFFF, 0) & be16(0x20, 0xFFFF) &
    be16(-0x1F, 3) & be16(0, 0xFFFF)
  glyphsAre(3, 1, closing):
    [(0x20, 1), (0x22, 3), (0xFFFE, 0), (0xFFFF, 0)]
  doAssert parseSfnt(cmapFont((3, 1, closing)), NoLimit).damagedTables.len == 0

block wideSegment:
  # A segment without an offset lists no glyph numbers, however many codes it has.
  let wide = be16(4, 24, 0, 2, 0, 0, 0) & be16(0xFFFE, 0, 0x20, -0x1F, 0)
  glyphsAre(3, 1, wide):
    [(0x20, 1), (0x22, 3)]
  let wideFont = parseSfnt(cmapFont((3, 1, wide)), NoLimit)
  doAssert wideFont.damagedTables == @["cmap"], $wideFont.damagedTables
  doAssert wideFont.hasCmap(3, 1)
  doAssert wideFont.glyphOf(Rune(0x20)) == 1 and wideFont.glyphOf(3, 1, 0x22) == 3

block emptySegment:
  # A segment that ends before it starts has no characters whose glyphs could be missing.
  let empty =
    be16(4, 32, 0, 4, 0, 0, 0) & be16(0x22, 0x30, 0) & be16(0x20, 0x31) & be16(-0x1F, 0) &
    be16(0, 0x7000)
  glyphsAre(3, 1, empty):
    [(0x22, 3), (0x30, 0), (0x31, 0)]
  doAssert parseSfnt(cmapFont((3, 1, empty)), NoLimit).damagedTables.len == 0

block overlappingSegments:
  # A subtable at every fourth byte holds what it claims, as each runs to the end of the cmap.
  # The first 64 are read. One offset can serve any number of entries.
  proc cmap(starts: seq[int]): SfntFont =
    var table = be16(0, starts.len)
    for i, start in starts:
      table.add be16(3, i) & be32(4 + 8 * starts.len + start)
    table.add be16(4, 40).repeat(200)
    parseSfnt(fontWith("cmap", table), NoLimit)

  var starts: seq[int] = @[]
  for i in 0 ..< 80:
    starts.add 4 * i
  let font = cmap(starts)
  doAssert font.damagedTables == @["cmap"]
  doAssert font.hasCmap(3, 63) and not font.hasCmap(3, 64)
  let shared = cmap(newSeq[int](100))
  doAssert shared.damagedTables == @["cmap"] and shared.hasCmap(3, 99)

block cutFonts:
  # Wherever a file ends, a font that can still be read says nothing that the whole one does
  # not say: an answer is the same or missing.
  for seed in fontSeeds():
    if not seed.startsWith("ttcf"):
      let whole = parseSfnt(seed, NoLimit)
      # The tables of the seeds behind maxp are those that can be cut.
      for size in seed.rfind(bytesOf("maxp")) + 6 ..< seed.len:
        let font = parseSfnt(seed[0 ..< size], NoLimit)
        doAssert font.advanceWidth(0) in [0, 500]
        doAssert font.advanceWidth(1) in [0, 500, 600]
        doAssert font.familyName in ["", "Ann\u00E9", whole.familyName]
        doAssert font.postScriptName in ["", whole.postScriptName]
        doAssert font.italicAngle in [0.0, whole.italicAngle]
        if font.os2.isSome:
          doAssert font.os2.get.weightClass == 700
          doAssert font.os2.get.capHeight in [0, 710]
        for glyph in 0 .. 3:
          if postTable(0x25000)[0 .. 7] notin seed: # Names of a format not read.
            doAssert font.glyphName(glyph) in ["", whole.glyphName(glyph)]
        for (platform, encoding) in [(1, 0), (3, 0), (3, 1), (3, 10)]:
          for code in [0x20, 0x41, 0x43, 0x61, 0xFF, 0xF041, 0x1F600]:
            let glyph = font.glyphOf(platform, encoding, code)
            doAssert glyph in [0, whole.glyphOf(platform, encoding, code)]

block unsortedSegments:
  # Searching must end, and give a glyph of the font.
  let backwards = be16(12, 0) & be32(52, 0, 3) & be32(9, 9, 1, 5, 5, 2, 1, 1, 3)
  let font = parseSfnt(cmapFont((3, 10, backwards)), NoLimit)
  for code in 0 .. 10:
    doAssert font.glyphOf(Rune(code)) in 0 .. 3

func byteGlyph(code, glyph: int): string =
  result = be16(0, 262, 0)
  for i in 0 .. 255:
    result.add(
      if i == code:
        char(glyph)
      else:
        '\0'
    )

func segmentGlyph(code, glyph: int): string =
  be16(4, 24, 0, 2, 2, 0, 0) & be16(code, 0, code, glyph - code, 0)

func runGlyph(code, glyph: int): string =
  be16(6, 12, 0, code, 1, glyph)

func groupGlyph(code, glyph: int): string =
  be16(12, 0) & be32(28, 0, 1) & be32(code, code, glyph)

block glyphsPastTheFont:
  # A cmap glyph of 50 in a font of 4 is no glyph, and the table is listed once.
  proc mapped(platform, encoding, code, glyph: int, bytes: string, listed: bool) =
    let font = parseSfnt(cmapFont((platform, encoding, bytes)), NoLimit)
    let where = "code " & $code & " " & $font.damagedTables
    doAssert font.hasCmap(platform, encoding), where
    doAssert font.glyphOf(platform, encoding, code) == glyph, where
    doAssert font.glyphOf(Rune(code)) == glyph, where
    if listed:
      doAssert font.damagedTables == @["cmap"], where
    else:
      doAssert font.damagedTables.len == 0, where

  mapped(3, 1, 65, 1, byteGlyph(65, 1), false)
  mapped(3, 1, 65, 1, segmentGlyph(65, 1), false)
  mapped(3, 1, 65, 1, runGlyph(65, 1), false)
  mapped(3, 10, 65, 1, groupGlyph(65, 1), false)
  mapped(3, 1, 65, 0, byteGlyph(65, 50), true)
  mapped(3, 1, 65, 0, segmentGlyph(65, 50), true)
  mapped(3, 1, 65, 0, runGlyph(65, 50), true)
  mapped(3, 10, 65, 0, groupGlyph(65, 50), true)
  let both = be16(6, 14, 0, 65, 2, 1, 50)
  let mixed = parseSfnt(cmapFont((3, 1, both)), NoLimit)
  doAssert mixed.glyphOf(Rune(65)) == 1 and mixed.glyphOf(3, 1, 66) == 0
  doAssert mixed.hasCmap(3, 1) and mixed.damagedTables == @["cmap"]
  let two =
    parseSfnt(cmapFont((3, 0, runGlyph(1, 50)), (3, 1, cmapSegments())), NoLimit)
  doAssert two.damagedTables == @["cmap"] and two.hasCmap(3, 0) and two.hasCmap(3, 1)
  doAssert two.glyphOf(3, 0, 1) == 0 and two.glyphOf(Rune(0x20)) == 1
  doAssert two.glyphOf(3, 1, 0x20) == 1
  # A smaller listed id plus the delta can pass the font when the larger one does not.
  let wrapped = be16(4, 24, 0, 2, 2, 0, 0) & be16(66, 0, 65, -2, 2) & be16(1, 2)
  let font = parseSfnt(cmapFont((3, 1, wrapped)), NoLimit)
  doAssert font.hasCmap(3, 1) and font.damagedTables == @["cmap"], $font.damagedTables
  doAssert font.glyphOf(3, 1, 65) == 0 and font.glyphOf(Rune(66)) == 0
  # The glyphs 65535, 0 and 1: the last one is in the font, the first is not.
  let around = be16(4, 24, 0, 2, 2, 0, 0) & be16(67, 0, 65, -66, 0)
  mapped(3, 1, 67, 1, around, true)
  # A stored 0 is no glyph, whatever the delta.
  let gap = be16(4, 24, 0, 2, 2, 0, 0) & be16(66, 0, 65, 49, 2) & be16(-47, 0)
  mapped(3, 1, 65, 2, gap, false)
  mapped(3, 1, 66, 0, gap, false)

block sharedSubtable:
  # Two keys, one offset: the shared table stays whole.
  let shared = parseSfnt(cmapFont((3, 1, ""), (0, 3, cmapSegments())), NoLimit)
  doAssert shared.damagedTables.len == 0, $shared.damagedTables
  doAssert shared.hasCmap(3, 1) and shared.hasCmap(0, 3)
  doAssert shared.glyphOf(Rune(0x20)) == 1 and shared.glyphOf(3, 1, 0x43) == 2
  doAssert shared.glyphOf(0, 3, 0x20) == 1

block countsNotLengths:
  # Whatever a length field says, a subtable has all its characters, with another one behind
  # it or without.
  for (encoding, bytes, code, glyph) in [
    (0, cmapBytes(), 255, 3),
    (1, cmapSegments(), 0x43, 2),
    (1, cmapRun(), 0xF043, 1),
    (10, cmapGroups(), 0x1F600, 3),
  ]:
    for length in [0, 6, 32, 0xFFFF]:
      let lying =
        if encoding == 10:
          bytes.patched(4, be32(length))
        else:
          bytes.patched(2, be16(length))
      for cmap in [
        cmapTable([(3, encoding, lying)]),
        cmapTable([(3, encoding, lying), (1, 0, cmapBytes())]),
      ]:
        let font = parseSfnt(fontWith("cmap", cmap), NoLimit)
        let where = "code " & $code & " length " & $length & " " & $font.damagedTables
        doAssert font.hasCmap(3, encoding), where
        doAssert font.glyphOf(3, encoding, code) == glyph, where
        doAssert font.damagedTables.len == 0, where
        if encoding != 0:
          doAssert font.glyphOf(Rune(code)) == glyph, where

block wrappedLength:
  # 40,000 stored glyphs need a length of 80,032, which a field of 16 bits cannot hold.
  const Stored = 40_000
  var glyphs = ""
  for i in 0 ..< Stored:
    glyphs.add be16(i mod 47)
  for length in [80_032, 32]:
    let long =
      be16(4, length, 0, 4, 4, 1, 0) & be16(Stored - 1, 0xFFFF, 0) & be16(0, 0xFFFF) &
      be16(0, 1) & be16(4, 0) & glyphs
    let font =
      parseSfnt(fontOf47(cmapTable([(3, 1, long), (1, 0, cmapBytes())])), NoLimit)
    doAssert font.hasCmap(3, 1), "the subtable of length " & $length & " was lost"
    doAssert font.glyphOf(Rune(19)) == 19 and font.glyphOf(1, 0, 65) == 1
    doAssert font.glyphOf(3, 1, Stored - 1) == (Stored - 1) mod 47
    doAssert font.damagedTables.len == 0, $font.damagedTables

block countsReadOn:
  # Three glyphs claimed in a subtable of 10 bytes: the bytes behind it are read, although
  # they belong to the next one. That there is a next one is only another field's claim.
  for length in [10, 100]:
    let run = be16(6, length, 0, 0, 3)
    let font =
      parseSfnt(fontOf47(cmapTable([(3, 0, run), (3, 1, cmapSegments())])), NoLimit)
    doAssert font.hasCmap(3, 0), "the run of length " & $length & " was lost"
    doAssert font.glyphOf(3, 0, 0) == 4 and font.glyphOf(3, 0, 1) == 46
    doAssert font.glyphOf(Rune(0x20)) == 1
    doAssert font.damagedTables.len == 0, $font.damagedTables

block entryIntoSubtable:
  # A damaged entry that leads into a subtable costs that one nothing.
  let segments = cmapSegments()
  let junk = be16(0, 2, 1, 0) & be32(28) & be16(3, 1) & be32(20) & segments
  let font = parseSfnt(fontWith("cmap", junk), NoLimit)
  doAssert font.hasCmap(3, 1), "the sound subtable was lost"
  doAssert font.glyphOf(Rune(0x20)) == 1 and font.glyphOf(3, 1, 0x43) == 2
  doAssert not font.hasCmap(1, 0) and font.damagedTables == @["cmap"]

block nestedSubtables:
  # The glyphs of the outer run are the bytes of the inner one.
  let inner = be16(6, 14, 0, 40, 2, 1, 3)
  let outer = be16(6, 24, 0, 60, 7) & inner
  let nested = be16(0, 2, 3, 0) & be32(20) & be16(3, 1) & be32(30) & outer
  let both = parseSfnt(fontOf47(nested), NoLimit)
  doAssert both.hasCmap(3, 0) and both.hasCmap(3, 1), "the outer subtable was lost"
  doAssert both.glyphOf(3, 0, 61) == 14 and both.glyphOf(3, 0, 66) == 3
  doAssert both.glyphOf(3, 1, 40) == 1 and both.glyphOf(Rune(41)) == 3
  doAssert both.damagedTables.len == 0, $both.damagedTables

block offsetIntoTheEntries:
  # The first entry leads to the second one, which is sound.
  let cmap = be16(0, 2, 1, 0) & be32(12) & be16(3, 1) & be32(20) & cmapSegments()
  let font = parseSfnt(fontWith("cmap", cmap), NoLimit)
  doAssert font.hasCmap(3, 1), "the second entry was lost"
  doAssert font.glyphOf(Rune(0x20)) == 1 and font.glyphOf(3, 1, 0x43) == 2
  doAssert font.damagedTables.len == 0, $font.damagedTables

block unsortedEnds:
  # Ends 100, 30. A search misses codes 20 and 95. The table is listed and kept.
  let backwards =
    be16(4, 32, 0, 4, 4, 1, 0) & be16(100, 30, 0) & be16(96, 10) & be16(-95, -9) &
    be16(0, 0)
  let missed = parseSfnt(cmapFont((3, 1, backwards)), NoLimit)
  doAssert missed.glyphOf(3, 1, 20) == 0 and missed.glyphOf(3, 1, 95) == 0
  doAssert missed.glyphOf(Rune(95)) == 0 and missed.hasCmap(3, 1)
  doAssert missed.damagedTables == @["cmap"], $missed.damagedTables
  # Ends 45, 95, 20. A search finds 45 and 95, and misses 20. Glyphs stay in range.
  let mixed =
    be16(4, 40, 0, 6, 4, 1, 0) & be16(45, 95, 20, 0) & be16(45, 95, 20) &
    be16(1 - 45, 2 - 95, 3 - 20) & be16(0, 0, 0)
  let font = parseSfnt(cmapFont((3, 1, mixed)), NoLimit)
  doAssert font.hasCmap(3, 1) and font.damagedTables == @["cmap"], $font.damagedTables
  doAssert font.glyphOf(3, 1, 45) == 1 and font.glyphOf(Rune(95)) == 2
  doAssert font.glyphOf(3, 1, 20) == 0 and font.glyphOf(Rune(45)) == 1

block repeatedEnds:
  # A search takes the first of two equal ends, so the second hides no character.
  let closedTwice =
    be16(4, 40, 0, 6, 4, 1, 0) & be16(0x22, 0xFFFF, 0xFFFF, 0) &
    be16(0x20, 0xFFFF, 0xFFFF) & be16(-0x1F, 1, 1) & be16(0, 0, 0)
  let font = parseSfnt(cmapFont((3, 1, closedTwice)), NoLimit)
  doAssert font.damagedTables.len == 0, $font.damagedTables
  doAssert font.glyphOf(Rune(0x22)) == 3 and font.glyphOf(3, 1, 0xFFFF) == 0
  # The second group would lead to glyph 50, but the first answers its code.
  let groups = be16(12, 0) & be32(40, 0, 2) & be32(65, 66, 1) & be32(66, 66, 50)
  let grouped = parseSfnt(cmapFont((3, 10, groups)), NoLimit)
  doAssert grouped.damagedTables.len == 0, $grouped.damagedTables
  doAssert grouped.glyphOf(Rune(65)) == 1 and grouped.glyphOf(3, 10, 66) == 2

block unsortedGroups:
  # Codes 100 and 20, in that order. A search finds neither.
  let groups = be16(12, 0) & be32(40, 0, 2) & be32(100, 100, 1) & be32(20, 20, 2)
  let font = parseSfnt(cmapFont((3, 10, groups)), NoLimit)
  doAssert font.hasCmap(3, 10)
  doAssert font.glyphOf(3, 10, 100) == 0 and font.glyphOf(Rune(20)) == 0
  doAssert font.damagedTables == @["cmap"], $font.damagedTables

block answeredCodes:
  # The first segment answers 65 and 66, the second only 67.
  func segments(delta, offset: int, glyphs: varargs[int]): string =
    be16(4, 32, 0, 4, 4, 1, 0) & be16(66, 67, 0) & be16(65, 65) & be16(-64, delta) &
      be16(0, offset) & be16(glyphs)

  proc check(subtable: string, glyph: int, listed: seq[string]) =
    let font = parseSfnt(cmapFont((3, 1, subtable)), NoLimit)
    doAssert font.glyphOf(3, 1, 65) == 1 and font.glyphOf(Rune(66)) == 2
    doAssert font.glyphOf(3, 1, 67) == glyph
    doAssert font.damagedTables == listed, $font.damagedTables

  check(segments(0, 2, 50, 50, 3), 3, @[])
  check(segments(0, 2, 1, 2, 50), 0, @["cmap"])
  # By delta, 65 and 66 would be the glyphs 65534 and 65535.
  check(segments(-67, 0), 0, @[])
  check(segments(50 - 67, 0), 0, @["cmap"])

block sharedGlyphArray:
  # Segment i has the codes 0 to 29,999 + i and starts i glyphs into one array. Glyph 50 stands
  # wherever a segment finds the last code of the one before: no code may be looked at twice.
  const Segments = 30_000
  var ends, glyphs = ""
  for i in 0 ..< Segments:
    ends.add be16(Segments - 1 + i)
  for i in 0 ..< 3 * Segments:
    let twice = i >= Segments and (i - Segments) mod 2 == 0
    glyphs.add be16(if twice: 50 else: 1)
  let none = be16(0).repeat(Segments)
  let cmap =
    be16(4, 0, 0, 2 * Segments, 0, 0, 0) & ends & be16(0) & none & none &
    be16(2 * Segments).repeat(Segments) & glyphs
  let font = parseSfnt(cmapFont((3, 1, cmap)), NoLimit)
  doAssert font.hasCmap(3, 1)
  doAssert font.damagedTables.len == 0, "a code was looked at twice"
  doAssert font.glyphOf(Rune(0)) == 1 and font.glyphOf(3, 1, 2 * Segments - 2) == 1

block manySubtables:
  # A sound subtable at every second byte: only the first 64 are read.
  const Subtables = 20_000
  var cmap = be16(0, Subtables)
  for i in 0 ..< Subtables:
    cmap.add be16(3, i) & be32(4 + 8 * Subtables + 2 * i)
  cmap.add be16(6).repeat(Subtables + 10)
  let font = parseSfnt(fontOf47(cmap), NoLimit)
  var kept = 0
  for i in 0 ..< Subtables:
    if font.hasCmap(3, i):
      kept += 1
  doAssert kept == 64, $kept & " subtables were read"
  doAssert font.glyphOf(3, 63, 6) == 6 and font.damagedTables == @["cmap"]
  # A damaged one counts, for finding the damage takes as long.
  for damaged in [63, 64]:
    var subtables: seq[tuple[platform, encoding: int, bytes: string]] = @[]
    for i in 0 ..< damaged:
      subtables.add (1, i, be16(6, 0, 0, 0, 0xFFFF))
    subtables.add (3, 1, cmapSegments())
    let last = parseSfnt(fontWith("cmap", cmapTable(subtables)), NoLimit)
    doAssert last.hasCmap(3, 1) == (damaged < 64)
    doAssert last.damagedTables == @["cmap"]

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
