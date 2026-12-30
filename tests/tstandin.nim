## Checks the letters of a font that stands in for a missing one, with fonts built here.
## Before the module existed, this file did not compile.
##
## Guards of standin.nim, each removed alone, under the block that failed first without it.
## In `initStandIn`: refusedPrograms: an empty file, a collection. refusedOutlines: an empty
## glyf, an empty loca. cutPrograms: `tableRange` for a table that is cut off whole, and
## `presentPart` for glyf and for loca, with `tableRange` in its place.
## refusedCharacters: `hasUnicode`, and the question for a character that finds a format not
## read here.
## In `meantCharacter`: noSingleCharacter: the empty text, and the text written out again.
## unknownMeaning: U+FFFD, private use up to U+F8FF, private use from U+F0000 on.
## In `outline`: handedOver: glyph 0. verticalWriting: `vertical`. blank: a width above 0.
## missingArial: a width below the advance.
## In `name`: names: each of the two that take the place of an empty one.
## Shown for another reason: narrowedLetter with y narrowed too, and damagedLetter with a
## narrowed shape that is not marked.
## changedPrograms alone also fails when every letter is brought to the width.

import std/[assertions, options, strutils]
from std/unicode import runeAt
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/fonts/[cmap, glyf, sfnt]
import nimPDFio/text/[font, standin]
from ./fuzz/fdocpages import fileOf
import ./fuzz/ffontsfnt
import ./fuzz/fstandin

const
  Slanted = 5 ## The glyph of "l". It reaches past its advance on both sides.
  Letters = {
    0x20: 2, # a blank
    0x41: 1, # A
    0x42: 3, # B, damaged
    0x43: 4, # C, whose advance is 0
    0x6C: Slanted, # l
    0xE000: 1,
    0xF8FF: 1,
    0xFFFD: 1,
    0x1F600: 1,
    0xF0000: 1,
    0x10FFFD: 1,
  }

let
  box = simpleGlyph(@[(0, 0, true), (400, 0, true), (400, 700, true), (0, 700, true)])
  curve = simpleGlyph(@[(0, 0, true), (300, 600, false), (600, 0, true)])
  # B breaks off after its first contour.
  damaged = simpleGlyph(
    @[(0, 0, true), (90, 0, true), (0, 90, true)],
    @[(100, 100, true), (200, 100, true), (100, 200, true)],
  )[0 ..< 44]
  slanted = simpleGlyph(@[(-200, -100, true), (1200, 0, true), (0, 800, true)])

proc sansTables(): seq[FontTable] =
  ## Glyph n is 500 + 100 n thousandths wide, but C has no width.
  for table in glyphFontTables([box, curve, "", damaged, box, slanted]):
    result.add table
    if table.tag == "hmtx":
      result[^1].bytes[16 .. 17] = be16(0)

func without(tables: seq[FontTable], tags: varargs[string]): seq[FontTable] =
  for table in tables:
    if table.tag notin tags:
      result.add table

let
  chars: FontTable = (tag: "cmap", bytes: charTable(Letters))
  sansFile = fontFile(@[chars] & sansTables()) # glyf is the last table
  sans = initStandIn(sansFile)
  parsedSans = parseSfnt(sansFile, 0xFFFF)

proc own(glyph: int): GlyphOutline =
  parsedSans.outline(glyph)

template refused(error: typedesc, words: string, program: string) =
  try:
    discard initStandIn(program)
    doAssert false, "expected a refusal: " & words
  except error as e:
    doAssert words in e.msg, e.msg

block missingArial:
  # The width of A is 300, that of l is more than the stand-in's.
  var r = openPdf(
    fileOf(
      @[
        "<</Subtype/TrueType/BaseFont/Arial/Encoding/WinAnsiEncoding/FirstChar 65" &
          "/Widths[300]/FontDescriptor<</Flags 32/MissingWidth 1500>>>>"
      ]
    )
  )
  let arial = r.loadFont(toPdf(PdfRef(num: 1)))
  proc shape(letter: char): GlyphOutline =
    let code = CmapCode(value: uint32(letter), size: 1, valid: true)
    doAssert arial.outline(code).isNone
    sans.outline(arial.text(code).text, arial.width(code) * 1000).get

  doAssert shape('A').advance == 0.3'f32
  doAssert shape('l') == own(Slanted)

block handedOver:
  doAssert sans.styles == {}
  doAssert initStandIn(sansFile, {fsBold, fsFixed}).styles == {fsBold, fsFixed}
  doAssert StandIn().outline("A", 600).isNone

block names:
  proc named(records: varargs[(int, string)]): string =
    var entries: seq[tuple[platform, encoding, language, id: int, text: string]] = @[]
    for (id, text) in records:
      entries.add (1, 0, 0, id, text)
    let table: FontTable = (tag: "name", bytes: nameTable(entries))
    initStandIn(fontFile(@[chars, table] & sansTables())).name

  doAssert named((1, "My Sans"), (6, "MySans")) == "MySans"
  doAssert named((1, "My Sans")) == "My Sans"
  # "" would say that no font stands in.
  doAssert named() == "unnamed font" and StandIn().name == "unnamed font"

block handedOverAsASet:
  doAssert StandIns().len == 0
  let fonts = standIns(initStandIn(sansFile, {fsBold}))
  doAssert fonts.len == 1 and fonts[0].styles == {fsBold}
  doAssert fonts[0].outline("A", 600) == some(own(1))

block narrowedLetter:
  let shape = sans.outline("l", 500).get
  doAssert shape.path.points.box == Box(x0: -0.1, y0: -0.1, x1: 0.6, y1: 0.8),
    $shape.path.points.box
  doAssert shape.advance == 0.5'f32 and not shape.incomplete
  let bent = sans.outline("A", 300).get # half of it, with its curve
  doAssert bent.path.verbs == own(1).path.verbs and pvCubic in bent.path.verbs
  for i, p in own(1).path.points:
    doAssert bent.path.points[i] == Point(x: p.x / 2, y: p.y)

block narrowerLetter:
  for width in [600.0, 601, 1200, 1e300]:
    doAssert sans.outline("A", width) == some(own(1)), $width
  doAssert sans.outline("\u{1F600}", 600) == some(own(1))

block equalWidth:
  # 0.6 and 0.7 are not the same number in 32 and in 64 bits.
  for (text, glyph) in {"A": 1, " ": 2, "B": 3, "l": Slanted}:
    doAssert sans.outline(text, float64(500 + 100 * glyph)) == some(own(glyph)), text

block noSingleCharacter:
  for text in ["", "AA", "A ", "A\u0301", "\xC1\x81", "A\xFF", "\xFF", "\xF0\x9F"]:
    doAssert sans.outline(text, 600).isNone, text.escape

block unknownMeaning:
  for text in ["\uE000", "\uF8FF", "\u{F0000}", "\u{10FFFD}", "\uFFFD"]:
    doAssert parsedSans.glyphOf(text.runeAt(0)) == 1
    doAssert sans.outline(text, 600).isNone, text.escape

block missingLetter:
  for text in ["D", "\u00A0", "\u20AC"]:
    doAssert sans.outline(text, 600).isNone, text.escape

block blank:
  for width in [700.0, 0]:
    doAssert sans.outline(" ", width) == some(GlyphOutline(advance: 0.7))
  doAssert sans.outline(" ", 70) == some(GlyphOutline(advance: 0.07))

block noWidth:
  for width in [0.0, -0.0, -1, -300, NaN, Inf, -Inf]:
    doAssert sans.outline("A", width) == some(own(1)), $width

block tinyWidth:
  # Too small for 32 bits: narrowed to nothing, and still finite.
  let shape = sans.outline("l", 1e-300).get
  doAssert shape.advance == 0
  for p in shape.path.points:
    doAssert p.x == 0

block noAdvance:
  doAssert own(4).advance == 0 and own(4).path.points.len > 0
  for width in [1.0, 1e-300, 500]:
    doAssert sans.outline("C", width) == some(own(4))

block noWidthsCounted:
  # Such a stand-in has no advance to narrow, so the letter keeps its shape.
  var tables = sansTables()
  for table in tables.mitems:
    if table.tag == "hhea":
      table.bytes[34 .. 35] = be16(0)
  let face = initStandIn(fontFile(@[chars] & tables))
  let shown = face.outline("A", 100).get
  doAssert shown.advance == 0 and shown.path.points.len == own(1).path.points.len

block damagedLetter:
  doAssert own(3).incomplete and own(3).path.verbs.len == 4
  doAssert sans.outline("B", 900) == some(own(3))
  let narrowed = sans.outline("B", 400).get
  doAssert narrowed.incomplete and narrowed.advance == 0.4'f32
  doAssert narrowed.path.points.box == Box(x1: 0.045, y1: 0.09)

block verticalWriting:
  doAssert sans.outline("l", 500, vertical = true) == some(own(Slanted))

block askedOften:
  let first = sans.outline("l", 500)
  for _ in 1 .. 1000:
    doAssert sans.outline("l", 500) == first

block refusedPrograms:
  refused(PdfSyntaxError, "an empty font file", "")
  refused(PdfSyntaxError, "font table ends early", "\0")
  refused(PdfSyntaxError, "not a TrueType or OpenType font", "%!PS-AdobeFont-1.0")
  refused(PdfUnsupportedError, "wOF2", "wOF2" & sansFile)
  for fonts in [@[@[chars] & sansTables()], @[@[chars] & sansTables(), sansTables()]]:
    refused(PdfUnsupportedError, "a font collection as a stand-in", collection(fonts))

block refusedOutlines:
  const Words = "a stand-in font without TrueType outlines"
  let bare = @[chars] & sansTables().without("loca", "glyf")
  refused(PdfUnsupportedError, Words, fontFile(bare))
  refused(
    PdfUnsupportedError,
    Words,
    fontFile(bare & (tag: "CFF ", bytes: "\1\0\4\1"), version = "OTTO"),
  )
  for tag in ["loca", "glyf"]:
    refused(
      PdfUnsupportedError, Words, fontFile((@[chars] & sansTables()).without(tag))
    )

block refusedCharacters:
  const Words = "a stand-in font without a readable Unicode table"
  proc withTable(platform, encoding: int, bytes: string): string =
    let table = cmapTable([(platform, encoding, bytes)])
    fontFile(@[(tag: "cmap", bytes: table)] & sansTables())

  refused(PdfUnsupportedError, Words, fontFile(sansTables()))
  refused(PdfUnsupportedError, Words, withTable(3, 0, cmapRun()))
  refused(PdfUnsupportedError, Words, withTable(1, 0, cmapBytes()))
  refused(PdfUnsupportedError, Words, withTable(3, 1, cmapSegments()[0 ..< 20]))
  refused(PdfUnsupportedError, "cmap format 2", withTable(3, 1, be16(2, 6, 0)))
  discard initStandIn(withTable(0, 3, cmapSegments()))

block cutPrograms:
  let rest = @[chars] & sansTables()
  for last in ["glyf", "loca"]:
    var tables = rest.without(last)
    for table in rest:
      if table.tag == last:
        tables.add table
    let
      file = fontFile(tables)
      place = parseSfnt(file, 0xFFFF).tableRange(last)
    # Before the first byte of the outlines nothing useful is left.
    for size in 0 .. place.a:
      refused(PdfSyntaxError, " at byte ", file[0 ..< size])
    for size in place.a + 1 .. place.b:
      # "l" is the last glyph. Of a letter that the cut leaves whole nothing changes.
      let face = initStandIn(file[0 ..< size])
      doAssert face.outline("l", 1000).get.incomplete, last & " " & $size
      let first = face.outline("A", 600).get
      doAssert first.incomplete or first == own(1), last & " " & $size
    let nearlyWhole = initStandIn(file[0 ..< place.b])
    doAssert nearlyWhole.outline("A", 600) == some(own(1)), last
    doAssert initStandIn(file[0 .. place.b]).outline("l", 1000) == some(own(Slanted))

block changedPrograms:
  for seed in standInSeeds():
    checkStandIn(seed)
    for i in countup(0, seed.high, 3):
      var changed = seed
      changed[i] = char(ord(changed[i]) xor 0x81)
      checkStandIn(changed)
