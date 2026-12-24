## Cuts fonts that the test builds byte by byte down to a few glyphs.
## Before the module existed, importing it failed. Removing any one of its checks fails a block
## below: the glyph's number, a missing glyf or loca in refusals; loca running backward in
## damagedLoca; the size of the header or the coordinates, the order of the contours and the
## flags past the last point in damagedSimpleGlyphs; the sizes that ends and instructions
## claim in claimsDoNotCount; the number and the damage of a part and the points it is placed
## by in damagedParts; an open part in circles; the limit on points in doubledParts; the bytes
## that may be read in sharedBytes for a glyph and in sharedParts for a part; the flag and the
## two sizes of instructions in instructionsOfComposites; reading a glyph again in readOnce; an
## empty glyf in noShapeAtAll; an empty hinting table in tables, a cut one in cutFiles.
## fuzzTwin found an hmtx past the end of the file ending in a RangeDefect (cutFiles), and
## instructions past a glyph's end that used up the bytes of the others (claimsDoNotCount).
## Every glyph kept its width; without the check for a whole glyph, metrics fails, and with
## the font's own count of widths left in hhea, `cutDown` finds glyphs moved. An hmtx one bearing short was copied
## as it was; missingBearings fails when the bearing is left out.
## fuzzFindings fails when a second subset must be the same file although glyphs are damaged.

import std/[assertions, options, random, strutils]
import nimPDFio/[geometry, limits, objects]
import nimPDFio/fonts/[glyf, sfnt, sfntcmap, ttsubset]
import ./fuzz/[ffontsfnt, ffontsubset]

const NoLimit = 0xFFFF

func contour(size: int): seq[GlyphPoint] =
  @[(0, 0, true), (size, 0, true), (0, size, true)]

let
  triangle = simpleGlyph(contour(90))
  small = simpleGlyph(contour(30))

func part(glyph: int, flags = 0): string =
  ## A part at 10, 20 with another one after it.
  be16(0x0023 or flags, glyph, 10, 20)

func last(glyph: int, flags = 0): string =
  be16(0x0003 or flags, glyph, 10, 20)

func matched(glyph, onto, laid: int): string =
  ## A last part placed by matching points.
  be16(0x0001, glyph, onto, laid)

func with(tables: seq[FontTable], tag, bytes: string): seq[FontTable] =
  ## Replaces a table.
  result = tables
  for table in result.mitems:
    if table.tag == tag:
      table.bytes = bytes

proc fontOf(glyphs: openArray[string], long = false): SfntFont =
  parseSfnt(fontFile(glyphFontTables(glyphs, long)), NoLimit)

proc bytesOf(font: SfntFont, tag: string): string =
  font.data[font.tableRange(tag)]

proc shaped(font: SfntFont): seq[int] =
  ## The glyphs that have bytes of their own.
  let tables = font.glyphTables
  var cut = false
  for glyph in 0 ..< font.glyphCount:
    if glyphBytes(font.data, tables, glyph, cut).len > 0:
      result.add glyph
  doAssert not cut

proc cutDown(
    font: SfntFont, glyphs: openArray[uint16]
): tuple[font: SfntFont, damaged: seq[uint16]] =
  ## Makes a subset, and checks its file and that the whole glyphs look as before.
  let file = font.subset(glyphs, result.damaged)
  checkFile(file)
  doAssert file == font.subset(glyphs)
  result.font = parseSfnt(file, NoLimit)
  for glyph in glyphs:
    let shown = result.font.outline(glyph)
    if glyph in result.damaged:
      doAssert shown.path.verbs.len == 0
    else:
      doAssert shown.path == font.outline(glyph).path, $glyph
      doAssert result.font.advanceWidth(glyph) == font.advanceWidth(glyph)

proc damagedOf(glyphs: openArray[string], named: varargs[uint16]): seq[uint16] =
  fontOf(glyphs).cutDown(named).damaged

block onlyTheGlyphsNamed:
  let font = fontOf([triangle, small, triangle, "", small])
  let (cut, damaged) = font.cutDown([4'u16])
  doAssert cut.shaped == @[0, 4] and damaged.len == 0
  doAssert font.cutDown([]).font.shaped == @[0], "glyph 0 is always there"
  # A glyph without a shape is not a damaged one.
  let blank = font.cutDown([3'u16])
  doAssert blank.font.shaped == @[0] and blank.damaged.len == 0

block partsOfParts:
  let font = fontOf(
    [
      "",
      small,
      compositeGlyph(part(1), last(1)),
      triangle,
      compositeGlyph(last(2)),
      compositeGlyph(part(3), last(6)),
      triangle,
    ]
  )
  doAssert font.cutDown([4'u16]).font.shaped == @[1, 2, 4]
  doAssert font.cutDown([5'u16]).font.shaped == @[3, 5, 6], "a part after its glyph"
  # The composite glyph itself is copied byte for byte.
  let glyf = font.cutDown([4'u16]).font.bytesOf("glyf")
  doAssert glyf.endsWith(compositeGlyph(last(2)))

block sameBytesInAnyOrder:
  let font = fontOf([triangle, small, compositeGlyph(last(1)), triangle, small])
  let file = font.subset([2'u16, 4])
  doAssert font.subset([4'u16, 2, 2, 4, 1, 0]) == file
  doAssert parseSfnt(file, NoLimit).subset([2'u16, 4]) == file, "a second time"

block tables:
  let hinting = @[
    (tag: "prep", bytes: "\1\2\3"), (tag: "cvt ", bytes: "\4"), (tag: "fpgm", bytes: "")
  ]
  let whole = hinting & glyphFontTables([triangle, small, small])
  let font = parseSfnt(
    fontFile(whole & (tag: "OS/2", bytes: os2Table(4)) & (tag: "post", bytes: "x")),
    NoLimit,
  )
  let (cut, _) = font.cutDown([1'u16])
  for tag in ["cvt ", "prep", "hhea", "maxp"]:
    doAssert cut.bytesOf(tag) == font.bytesOf(tag), tag
  # An empty table is left out, like those a PDF does not need.
  doAssert "fpgm" notin cut.data and "post" notin cut.data and cut.os2.isNone
  doAssert u16At(cut.data, 0 .. cut.data.high, 4) == 8
  # Of head only the adjustment and the form of loca change.
  var (before, after) = (font.bytesOf("head"), cut.bytesOf("head"))
  doAssert before[8 .. 11] != after[8 .. 11]
  before[8 .. 11] = after[8 .. 11]
  doAssert before == after

block formOfLoca:
  func filled(size: int): string =
    ## One point behind so many instructions that the glyph has this size.
    be16(1, 0, 0, 0, 0) & be16(0) & be16(size - 15) & repeat('i', size - 15) & "\x31"

  proc form(last: int): tuple[format, glyf, loca: int] =
    let font = fontOf([filled(60000), filled(60000), filled(last), small], long = true)
    let cut = font.cutDown([1'u16, 2]).font
    result = (
      i16At(cut.data, cut.tableRange("head"), 50),
      cut.bytesOf("glyf").len,
      cut.bytesOf("loca").len,
    )

  # 131,070 is the last offset that a short loca holds.
  doAssert form(11070) == (0, 131070, 10)
  doAssert form(11071) == (1, 131072, 20)

block collections:
  let file = collection(
    [requiredTables(), glyphFontTables([triangle, small, compositeGlyph(last(1))])]
  )
  let (cut, damaged) = parseSfnt(file, NoLimit, 1).cutDown([2'u16])
  doAssert cut.fontCount == 1 and cut.shaped == @[0, 1, 2] and damaged.len == 0

block noShapeAtAll:
  # Some programs refuse an empty glyf table.
  let cut = fontOf(["", triangle]).cutDown([]).font
  doAssert cut.bytesOf("glyf") == "\0" and cut.shaped.len == 0

block refusals:
  let font = fontOf([triangle, small])
  try:
    discard font.subset([1'u16, 2])
    doAssert false, "expected a refusal of glyph 2"
  except PdfValueError as error:
    doAssert "glyph 2 of a font with 2 glyphs" in error.msg, error.msg

  proc refusal(tables: seq[FontTable], version = TrueType): string =
    try:
      discard parseSfnt(fontFile(tables, version), NoLimit).subset([1'u16])
      doAssert false, "expected a refusal"
    except PdfUnsupportedError as error:
      result = error.feature

  for tag in ["CFF ", "CFF2"]:
    doAssert refusal(requiredTables() & (tag: tag, bytes: "\1\0"), "OTTO") ==
      "subset of a font with CFF outlines"
  doAssert refusal(requiredTables()) == "subset of a font without the table glyf"
  let tables = glyphFontTables([triangle, small])
  for (tables, message) in [
    (tables[0 .. 3] & tables[5], "without the table \"loca\""),
    (tables.with("head", tables[0].bytes[0 ..< 50]), "ends early"),
  ]:
    try:
      discard parseSfnt(fontFile(tables), NoLimit).subset([1'u16])
      doAssert false, "expected: " & message
    except PdfSyntaxError as error:
      doAssert message in error.msg, error.msg

block damagedSimpleGlyphs:
  proc isDamaged(glyph: string): bool =
    let damaged = damagedOf([triangle, glyph, small], 1, 2)
    doAssert damaged.len == 0 or damaged == @[1'u16]
    result = damaged.len > 0

  doAssert triangle.len == 29
  doAssert not isDamaged(triangle)
  for size in 1 ..< 28:
    doAssert isDamaged(triangle[0 ..< size]), $size
  # Contours out of order.
  var unordered = simpleGlyph(contour(9), contour(9), contour(9))
  unordered[12 .. 13] = be16(1)
  doAssert isDamaged(unordered)
  # A flag repeated past the last point.
  doAssert isDamaged(be16(1, 0, 0, 0, 0) & be16(2) & be16(0) & "\x39\x09")
  doAssert not isDamaged(be16(1, 0, 0, 0, 0) & be16(2) & be16(0) & "\x39\x02")
  # A header that counts no contours: no shape, unless it is cut off itself.
  doAssert not isDamaged(be16(0, 0, 0, 0, 0))
  doAssert isDamaged(be16(0, 0))

block bytesAfterAGlyph:
  # Only the glyph's own bytes are copied: 15 of 200.
  let point = be16(1, 0, 0, 0, 0) & be16(0) & be16(0) & "\x31"
  let cut = fontOf(["", point & repeat('x', 185)]).cutDown([1'u16]).font
  doAssert cut.bytesOf("glyf") == point & "\0"

block damagedLoca:
  let tables = glyphFontTables([triangle, small, small])
  proc damagedBy(loca: string): seq[uint16] =
    parseSfnt(fontFile(tables.with("loca", loca)), NoLimit).cutDown([1'u16, 2]).damaged

  doAssert damagedBy(be16(0, 15, 30, 45)) == newSeq[uint16]()
  # Glyph 1 reaches over glyph 2, which starts after its own end.
  doAssert damagedBy(be16(0, 15, 45, 30)) == @[2'u16]
  doAssert damagedBy(be16(0, 15, 900, 901)) == @[2'u16], "past glyf"
  doAssert damagedBy(be16(0, 15, 30)) == @[2'u16], "without its last number"
  # A glyph that is whole by its own counts, though loca leads past the end of glyf.
  doAssert damagedBy(be16(0, 15, 30, 900)) == newSeq[uint16]()

block damagedParts:
  let half = triangle[0 ..< 20]
  proc check(glyph: string) =
    doAssert damagedOf([triangle, half, glyph], 2) == @[2'u16]

  check compositeGlyph(last(3)) # A glyph the font does not have.
  check compositeGlyph(part(0)) # Says that more follow.
  check compositeGlyph(part(0), be16(3, 0, 1))
  check compositeGlyph(matched(0, 0, 0)) # Laid on a point that is not there yet.
  check compositeGlyph(part(0), matched(0, 3, 0))
  check compositeGlyph(part(0), matched(0, 0, 3))
  doAssert damagedOf([triangle, compositeGlyph(part(0), matched(0, 2, 2))], 1).len == 0
  # The letter with a damaged accent is not shown without it.
  doAssert damagedOf([triangle, half, compositeGlyph(part(0), last(1))], 2) ==
    @[1'u16, 2]
  # Damage goes up through every glyph that holds it, and to no other.
  let glyphs = [
    triangle,
    compositeGlyph(last(3)),
    compositeGlyph(last(1)),
    half,
    compositeGlyph(last(0)),
  ]
  doAssert damagedOf(glyphs, 2, 4) == @[1'u16, 2, 3]

block circles:
  doAssert damagedOf([triangle, compositeGlyph(part(0), last(1))], 1) == @[1'u16]
  let ring = [
    triangle,
    compositeGlyph(last(2)),
    compositeGlyph(last(3)),
    compositeGlyph(last(1)),
    compositeGlyph(last(3)),
    compositeGlyph(part(0), last(0)),
  ]
  doAssert damagedOf(ring, 2, 5) == @[1'u16, 2, 3]
  doAssert damagedOf(ring, 4) == @[1'u16, 2, 3, 4]

block instructionsOfComposites:
  proc copied(glyph: string): string =
    let cut = fontOf(["", small, glyph], long = true).cutDown([2'u16]).font
    let start = small.len + small.len mod 2
    result = cut.bytesOf("glyf")[start .. ^1]

  let plain = compositeGlyph(last(1))
  doAssert copied(plain & "\0\2ab") == plain, "no flag says that these are instructions"
  let hinted = compositeGlyph(part(1, 0x0100), last(1)) & "\0\2ab"
  doAssert copied(hinted) == hinted, "on any part"
  doAssert copied(hinted & "more") == hinted
  # Cut off, they do not harm the shape.
  doAssert copied(hinted[0 .. ^2]) == hinted[0 .. ^2] & "\0"
  doAssert copied(hinted[0 .. ^3]) == hinted[0 .. ^3]
  doAssert copied(hinted[0 .. ^4]) == hinted[0 .. ^5]
  doAssert copied(hinted[0 .. ^5]) == hinted[0 .. ^5]

block missingBearings:
  # The outlines are marked incomplete for want of a bearing, but the glyphs are sound.
  let tables = glyphFontTables([triangle, small]).with("hmtx", be16(500))
  let font = parseSfnt(fontFile(tables), NoLimit)
  doAssert font.outline(1).incomplete
  let (cut, damaged) = font.cutDown([1'u16])
  doAssert cut.shaped == @[0, 1] and damaged.len == 0
  doAssert cut.bytesOf("hmtx") == be16(500, 0, 500, 0),
    "the width that the font reads as"
  # Only the last bearing is missing. FreeType then finds no width for the glyph either.
  let short = glyphFontTables([triangle, small]).with("hmtx", be16(500, 7, 600))
  let whole = parseSfnt(fontFile(short), NoLimit).cutDown([1'u16]).font
  doAssert whole.bytesOf("hmtx") == be16(500, 7, 600, 0)
  doAssert whole.damagedTables.len == 0

block metrics:
  # Glyph 2 is made of 4 and 5. 3 is not used, 6 is damaged, 7 has no shape, 8 is not used.
  let glyphs = [
    triangle,
    small,
    compositeGlyph(part(4), last(5)),
    small,
    small,
    small,
    triangle[0 ..< 20],
    "",
    small,
  ]
  var widths = ""
  for glyph in 0 .. glyphs.high:
    widths.add be16(500 + glyph, glyph - 5)
  let tables = glyphFontTables(glyphs).with("hmtx", widths)
  let (cut, damaged) = parseSfnt(fontFile(tables), NoLimit).cutDown([2'u16, 7])
  doAssert damaged.len == 0
  doAssert cut.bytesOf("hmtx") ==
    be16(500, -5, 0, 0, 502, -3, 0, 0, 504, -1, 505, 0, 0, 0, 507, 2, 0, 0)
  let other = parseSfnt(fontFile(tables), NoLimit)
  var empty: seq[uint16] = @[]
  let hurt = parseSfnt(other.subset([6'u16], empty), NoLimit)
  doAssert empty == @[6'u16] and
    hurt.bytesOf("hmtx") == be16(500, -5) & be16(0, 0) & repeat('\0', 2 * 7)

block sharedWidth:
  # Glyphs 1 to 4 share the last width. 2 alone is used.
  var tables = glyphFontTables([triangle, small, small, small, small])
  for table in tables.mitems:
    if table.tag == "hhea":
      table.bytes[34 .. 35] = be16(2)
  tables = tables.with("hmtx", be16(500, 1, 600, 2, 3, 4, 5))
  let cut = parseSfnt(fontFile(tables), NoLimit).cutDown([2'u16]).font
  doAssert cut.bytesOf("hmtx") == be16(500, 1, 0, 0, 600, 3, 0, 0, 0)
  for glyph, width in [500, 0, 600, 0, 0]:
    doAssert cut.advanceWidth(glyph) == width, $glyph
  # The last glyph of the font is used: there is none after it to share a width.
  let last = parseSfnt(fontFile(tables), NoLimit).cutDown([4'u16]).font
  doAssert last.bytesOf("hmtx") == be16(500, 1, 0, 0, 0, 0, 0, 0, 600, 5)

block cutFiles:
  # What the file still has of glyf is used.
  let tables = glyphFontTables([triangle, small, small])
  let file = fontFile(tables)
  let (cut, damaged) = parseSfnt(file[0 .. ^8], NoLimit).cutDown([1'u16, 2])
  doAssert damaged == @[2'u16] and cut.shaped == @[0, 1]
  # Half a hinting program is no use, and viewers leave it out as well.
  let hinted = fontFile(tables & (tag: "fpgm", bytes: "program"))
  let unhinted = parseSfnt(hinted[0 .. ^3], NoLimit).cutDown([1'u16]).font
  doAssert "fpgm" notin unhinted.data
  # So is half of hmtx not: it says how wide the first glyphs are.
  let widths = tables[0 .. 1] & tables[3 .. 5] & tables[2]
  let short = parseSfnt(fontFile(widths)[0 .. ^5], NoLimit).cutDown([2'u16]).font
  doAssert short.bytesOf("hmtx") == be16(500, 0, 0, 0, 600, 0)
  # The whole table lies past the end: its offset is in the third entry, at byte 52.
  var gone = file
  gone[52 .. 55] = be32(file.len + 100)
  let widthless = parseSfnt(gone, NoLimit).cutDown([1'u16]).font
  doAssert widthless.bytesOf("hmtx") == repeat('\0', 8) and widthless.shaped == @[0, 1]

block deepChain:
  # Deeper than a call stack goes. `outline` gives nothing for a glyph nested this deep.
  var glyphs = @[triangle]
  for inner in 0 ..< 60000:
    glyphs.add compositeGlyph(last(inner))
  let (cut, damaged) = fontOf(glyphs, long = true).cutDown([60000'u16])
  doAssert damaged.len == 0 and cut.shaped.len == 60001

block manyParts:
  var parts: seq[string] = @[]
  for i in 1 ..< 100_000:
    parts.add part(i mod 2)
  parts.add last(0)
  let glyph = compositeGlyph(parts)
  let (cut, damaged) = fontOf([triangle, small, glyph], long = true).cutDown([2'u16])
  doAssert damaged.len == 0 and cut.bytesOf("glyf").endsWith(glyph)

block doubledParts:
  # Each glyph holds the one before twice: the last has more points than an int can count.
  var glyphs = @[triangle]
  for inner in 0 ..< 70:
    glyphs.add compositeGlyph(part(inner), last(inner))
  # The highest point that can be named is there.
  glyphs.add compositeGlyph(part(70), matched(70, 0xFFFF, 0xFFFF))
  doAssert damagedOf(glyphs, 71).len == 0

block readOnce:
  # Glyphs that are parts and named as well count once for the bytes that may be read.
  let big = be16(1, 0, 0, 0, 0) & be16(0) & be16(5000) & repeat('i', 5000) & "\x31"
  let glyphs = [compositeGlyph(part(1), last(2)), big, big]
  doAssert damagedOf(glyphs, 0, 1, 2).len == 0

block claimsDoNotCount:
  # A cut glyph that claims 32,767 contours, or as many bytes of instructions, takes nothing
  # from what may be read of the others.
  for claim in [be16(32767, 0, 0, 0, 0, 0), be16(1, 0, 0, 0, 0, 0, 32767)]:
    doAssert damagedOf([claim, triangle, small], 1, 2) == @[0'u16]

proc overlapping(starts: openArray[int], glyf: string): SfntFont =
  ## A font whose even glyphs reach from their start to the end of glyf, over one another.
  var loca = ""
  for start in starts:
    loca.add be32(start, glyf.len)
  loca.add be32(glyf.len)
  let tables = glyphFontTables(newSeq[string](2 * starts.len), long = true)
  parseSfnt(fontFile(tables.with("loca", loca).with("glyf", glyf)), NoLimit)

block sharedBytes:
  # 300 glyphs share 10,000 bytes of instructions. Only as many are copied as the file is
  # long, and those of the glyph that passes this.
  let filler = be16(10000) & repeat('i', 10000)
  let simple = be16(1, 0, 0, 0, 0) & be16(0) & filler & "\x31"
  let composite = compositeGlyph(last(600, 0x0100)) & filler
  for glyph in [simple, composite]:
    let bytes = glyph & repeat('\0', glyph.len mod 2)
    let font = overlapping(newSeq[int](300) & bytes.len, bytes & triangle)
    var named: seq[uint16] = @[]
    for glyph in 0 ..< 300:
      named.add uint16(2 * glyph)
    let (cut, damaged) = font.cutDown(named)
    doAssert cut.data.len < 2 * font.data.len and damaged.len in 290 .. 299,
      $damaged.len

block sharedParts:
  # Glyph 2 k holds glyph 2 k + 2 and, behind it, all the parts of that glyph: they share
  # these bytes. All 2000 are open before the second part of any is read.
  const Count = 2000
  var starts: seq[int] = @[]
  var glyf = ""
  for k in 0 ..< Count + 1:
    if k < Count - 1:
      starts.add 8 * k + 6 # The header is the last number of one part and the next part.
    glyf.add be16(if k < Count: 0x0023 else: 0x0003, 2 * max(k - 1, 0), 0, -1)
  # The last glyph of the chain has a shape.
  starts.add glyf.len
  glyf.add triangle
  var font = overlapping(starts, glyf)
  let (cut, damaged) = font.cutDown([0'u16])
  doAssert cut.data.len < 3 * font.data.len and damaged.len > 0, $cut.data.len

block fuzzFindings:
  for input in subsetFindings():
    checkSubset(input.toOpenArrayByte(0, input.high))

block fuzzTwin:
  # The same checks as the fuzz target: every seed whole, cut short and with changed bytes.
  var rng = initRand(6)
  for i, seed in subsetSeeds():
    let font = parseSfnt(seed, NoLimit, if i == 2: 1 else: 0)
    doAssert font.cutDown([3'u16]).font.shaped == @[0, 1, 2, 3]
    doAssert font.cutDown([0'u16, 1, 2, 3, 4, 5]).damaged.len == 0
    for size in 0 .. seed.len:
      checkSubset(seed.toOpenArrayByte(0, size - 1))
    for _ in 0 ..< 1500:
      var damaged = seed
      for _ in 0 .. rng.rand(3):
        damaged[rng.rand(damaged.high)] =
          rng.sample(['\0', '\1', '\x7F', '\x80', '\xFF', char(rng.rand(255))])
      checkSubset(damaged.toOpenArrayByte(0, damaged.high))
