## A font handed to `drawList` gives the letters of the fonts that a page lacks. Before
## `drawList` took one, this file did not compile.
##
## Each of these was then removed alone, and the block named here failed:
##
## notEmbedded: that a letter of the stand-in is no sign for a missing letter, and that a
##   code with a shape is not counted as one without
## withoutAFace: that a stand-in is asked only when there is one, that its answer counts only
##   when it has the letter, and that the note is for letters it gave
## whichFonts: each status that asks for the stand-in, and that a Type 3 font never does
## noGlyph: that a code without a glyph in a sound program does not ask, also when the sign
##   for a missing letter is damaged
## cutProgram: that a glyph past the end of the file asks, and one with something left not
## withoutAPlace: that only codes in the list are counted
## vertical: that nothing is narrowed in vertical writing
## textModes: the note only where something is painted
## refusedFont: that it is listed only with a stand-in, that it has no codes to ask about,
##   that a name which leads to no dictionary is no font, and fonts that are not in the list
## refusedName: a name that cannot be read
## nothingMissing: that a sound blank does not ask
## askedForItsName: that draw/interpret.nim exports what `StandIns` and `StandIn` are asked
##   with (without it this file did not compile), and nothing about glyph shapes
## asksForTheMissing: that a refused font is listed when there is `ask` alone
## byHand: that `setStandIn` refuses a font that was not added, and a count below 0
## formTwice: that a code of a font has one shape however often a form shows it

import std/[assertions, options, sequtils, strformat, strutils]
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[build, interpret, list]
import nimPDFio/fonts/sfnt
import nimPDFio/picture/picture
import ./fuzz/[fdrawpage, ffontsfnt]

func triangle(size: int): string =
  simpleGlyph(@[(0, 0, true), (size, 0, true), (0, size, true)])

func stream(data: string, entries = ""): string =
  "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

let
  Names: FontTable =
    (tag: "name", bytes: nameTable([(3, 1, 0x409, 6, "\0H\0a\0n\0d\0y")]))
  Handy = initStandIn(
    # A is 600 wide, B 700, the space 800 and C 900.
    fontFile(
      @[Names, (tag: "cmap", bytes: charTable({0x20: 3, 0x41: 1, 0x42: 2, 0x43: 4}))] &
        glyphFontTables(
          [triangle(100), triangle(500), triangle(700), "", triangle(800)]
        )
    )
  )
  Fonts = standIns(Handy)
  LastGlyph = triangle(200)
  Own = fontFile(
    # A, C whose second contour breaks off, B at the end of the file, and a space.
    @[(tag: "cmap", bytes: charTable({0x20: 4, 0x41: 1, 0x42: 3, 0x43: 2}))] &
      glyphFontTables(
        [
          triangle(90),
          triangle(300),
          simpleGlyph(
            @[(0, 0, true), (90, 0, true), (0, 90, true)],
            @[(100, 100, true), (200, 100, true), (100, 200, true)],
          )[0 ..< 44],
          LastGlyph,
          "",
        ]
      )
  )
  CutOwn = Own[0 .. parseSfnt(Own, 9).tableRange("glyf").b - LastGlyph.len]

func simple(descriptor = "", name = "Arial"): string =
  ## A is 600 wide and B 350, half as wide as in the stand-in.
  &"<</Subtype/TrueType/BaseFont/{name}/Encoding/WinAnsiEncoding/FirstChar 65" &
    &"/Widths[600 350 600 600]/FontDescriptor<</Flags 32/MissingWidth 900{descriptor}>>>>"

func composite(encoding, descriptor: string, more = ""): string =
  &"<</Subtype/Type0/BaseFont/Two/Encoding/{encoding}{more}/DescendantFonts[<<" &
    &"/Subtype/CIDFontType2/DW 350/FontDescriptor<</Flags 4{descriptor}>>>>]>>"

const
  ToUnicode =
    "1 begincodespacerange <0000> <FFFF> endcodespacerange\n" &
    "2 beginbfchar <0007> <0041> <0008> <0042> endbfchar"
  Type3 =
    "<</Subtype/Type3/BaseFont/Drawn/FontMatrix[.001 0 0 .001 0 0]/Encoding<<" &
    "/Differences[65/A]>>/CharProcs<<>>/FirstChar 65/Widths[600]>>"
  Refused =
    "<</Subtype/Type0/BaseFont/Kana/Encoding/90ms-RKSJ-H/DescendantFonts[" &
    "<</Subtype/CIDFontType2>>]>>"
  At = "BT /F 20 Tf 8 50 Td "

proc draw(
    font, content: string,
    fonts = Fonts,
    program = "",
    more = "/G 9 0 R",
    limits = PdfLimits(),
): PageDrawing =
  ## Draws a page whose font F is `font`. `program` is the data of object 8, and object 9 is
  ## the font once more. Object 10 is a map to Unicode.
  var r = openPdf(
    pageFile(
      [content],
      &"<</Font<</F {font}{more}>>>>",
      [stream(program), font, stream(ToUnicode)],
    ),
    limits,
  )
  result = r.drawList(r.page(r.readPages, 0), fonts = fonts)

func told(d: PageDrawing): string =
  d.notes.mapIt($it.count & " " & $it.feature).join(", ")

func shape(list: DrawList, info: int): string =
  ## The outline of a code, `none` without one.
  let outline = list.glyphInfo[info].outline
  if outline == -1:
    "none"
  else:
    list.text(PathId(outline))

const
  Told = "1 stand-in fonts"
  Lost = "1 text"
  A = "0 0 m 0.5 0 l 0 0.5 l h"
  HalfB = "0 0 m 0.35 0 l 0 0.7 l h"
  OwnA = "0 0 m 0.3 0 l 0 0.3 l h"

block notEmbedded:
  let d = draw(simple(), At & "(AB A) Tj ET")
  doAssert d.told == Told, d.told
  let list = d.list
  doAssert [list.shape(0), list.shape(1), list.shape(2)] == [A, HalfB, ""],
    list.shape(1)
  doAssert list.glyphInfo.allIt(it.standIn and not it.substituted and not it.incomplete)
  doAssert list.glyphInfo.mapIt(it.facts.text.text) == @["A", "B", " "]
  # The pen moves by the widths of the PDF.
  doAssert list.glyphs.mapIt(it.x) == @[8'f32, 20, 27, 45]
  doAssert list.fonts.len == 1 and list.fonts[0].name == "Arial"
  doAssert list.fonts[0].standIn == "Handy" and list.fonts[0].unshaped == 0
  doAssert not list.fonts[0].embedded

block withoutAFace:
  for fonts in [StandIns(), standIns(StandIn())]:
    let d = draw(simple(), At & "(AB A) Tj ET", fonts)
    doAssert d.told == Lost and d.list.pathCount == 0
    doAssert d.list.fonts[0].standIn == "" and d.list.fonts[0].unshaped == 3
    doAssert not d.list.glyphInfo.anyIt(it.standIn)
    doAssert d.list.glyphs.mapIt(it.x) == @[8'f32, 20, 27, 45]

block whichFonts:
  const Program = "/FontFile2 8 0 R"
  for (font, program, status) in [
    (simple(), "", gsNotEmbedded),
    (simple(Program), "not a font", gsDamaged),
    (simple(Program), Own[0 .. 60], gsDamaged),
    (simple(Program), "wOFF" & Own, gsUnsupported),
    (simple("/FontFile2 7"), "", gsDamaged),
  ]:
    let d = draw(font, At & "(A) Tj ET", program = program)
    doAssert d.list.glyphInfo[0].facts.glyph.status == status, $status
    doAssert d.list.shape(0) == A and d.told == Told, $status & d.told
  for (entry, program, status) in [
    ("", "", gsNotEmbedded),
    (Program, "not a font", gsDamaged),
    (Program, "wOFF" & Own, gsUnsupported),
  ]:
    let d = draw(
      composite("Identity-H", entry, "/ToUnicode 10 0 R"),
      At & "<00070008> Tj ET",
      program = program,
    )
    doAssert d.list.glyphInfo[0].facts.glyph.status == status, $status
    # Both codes are 350 wide.
    doAssert d.list.shape(1) == HalfB and d.told == Told, $status & d.told
    doAssert d.list.glyphInfo[0].facts.text.text == "A"
  # The letters of a Type 3 font are drawings, whether they are there or not.
  for font in [Type3, Type3.replace("/CharProcs<<>>")]:
    let d = draw(font, At & "(A) Tj ET")
    doAssert d.list.glyphInfo[0].facts.text.text == "A"
    doAssert d.list.shape(0) == "none" and d.told == Lost, d.told
    doAssert d.list.fonts[0].standIn == "" and d.list.fonts[0].unshaped == 1

block noText:
  # The code is not taken for a character, nor for a glyph of the stand-in.
  let d = draw(composite("Identity-H", ""), At & "<00410001> Tj ET")
  doAssert d.list.shape(0) == "none" and d.list.shape(1) == "none" and d.told == Lost
  doAssert d.list.fonts[0].unshaped == 2

block noGlyph:
  # The program is sound and has no D: it shows its sign for a missing letter.
  let d = draw(simple("/FontFile2 8 0 R"), At & "(AD) Tj ET", program = Own)
  doAssert d.list.shape(0) == OwnA and d.list.shape(1) == "0 0 m 0.09 0 l 0 0.09 l h"
  doAssert d.list.glyphInfo[1].substituted and d.told == "", d.told
  # So it is when that sign is damaged and nothing is left of it.
  let noSign = fontFile(
    @[(tag: "cmap", bytes: charTable({0x41: 1}))] &
      glyphFontTables([be16(1, 0), triangle(300)])
  )
  let blank = draw(simple("/FontFile2 8 0 R"), At & "(B) Tj ET", program = noSign)
  doAssert blank.list.glyphInfo[0].incomplete and blank.list.shape(0) == ""
  doAssert not blank.list.glyphInfo[0].standIn and blank.told == ""
  # A composite font without such a glyph shows nothing.
  let past = draw(
    composite("Identity-H", "/FontFile2 8 0 R", "/ToUnicode 10 0 R"),
    At & "<0007> Tj ET",
    program = Own,
  )
  doAssert past.list.glyphInfo[0].facts.glyph.status == gsNoGlyph
  doAssert past.list.shape(0) == "none" and past.told == Lost

block cutProgram:
  # What the program still gives is kept, and only B, of which nothing is left, is replaced.
  const Font = "/FontFile2 8 0 R"
  let whole = draw(simple(Font), At & "(ABC) Tj ET", program = Own)
  doAssert whole.told == "" and not whole.list.glyphInfo.anyIt(it.standIn)
  let
    d = draw(simple(Font), At & "(ABC) Tj ET", program = CutOwn)
    infos = d.list.glyphInfo
  doAssert infos.allIt(it.facts.glyph.status == gsFound)
  doAssert infos.mapIt(it.standIn) == @[false, true, false], $infos.mapIt(it.standIn)
  doAssert infos.mapIt(it.incomplete) == @[false, false, true]
  doAssert d.list.shape(0) == OwnA and d.list.shape(1) == HalfB
  doAssert d.list.shape(2) == whole.list.shape(2) and d.told == Told, d.told
  # Without that letter in the stand-in, it is as without a stand-in.
  let onlyC = standIns(
    initStandIn(
      fontFile(
        @[(tag: "cmap", bytes: charTable({0x43: 1}))] &
          glyphFontTables(["", triangle(9)])
      )
    )
  )
  for fonts in [StandIns(), onlyC]:
    let bare = draw(simple(Font), At & "(ABC) Tj ET", fonts, CutOwn)
    doAssert bare.list.glyphInfo.mapIt(it.incomplete) == @[false, true, true]
    doAssert bare.list.shape(1) == "" and bare.told == "", bare.told
    doAssert bare.list.fonts[0].standIn == ""

block withoutAPlace:
  # A code whose width is no number is not in the list, so it is not counted there.
  let far = Type3.replace("[.001", "[1" & '0'.repeat(200)).replace(
      "Widths[600]", "Widths[1" & '0'.repeat(200) & " 0]"
    )
  let d = draw(far, At & "(BA) Tj ET")
  doAssert d.list.glyphInfo.len == 1 and d.list.fonts[0].unshaped == 1 and d.told == Lost

block missingLetters:
  # The stand-in has no D. Each operator tells what holds for it, however many letters.
  let d = draw(simple(), At & "(ADDA) Tj (AA) Tj (DD) Tj ET")
  doAssert d.told == "2 text, 2 stand-in fonts", d.told
  doAssert d.list.shape(1) == "none" and not d.list.glyphInfo[1].standIn
  doAssert d.list.glyphInfo[1].facts.text.text == "D"
  doAssert d.list.fonts[0].unshaped == 1 and d.list.fonts[0].standIn == "Handy"
  let painted = d.list.picture(
    d.list.shown([]),
    PictureView(toPixels: [1.0, 0, 0, -1, 0, 100], width: 100, height: 100),
    10_000,
  )
  doAssert painted.skipped[dkGlyphs] == 4
  doAssert painted.rgba[4 * (100 * 48 + 9) + 3] == 255, "the A is painted"

block vertical:
  let d =
    draw(composite("Identity-V", "", "/ToUnicode 10 0 R"), At & "<00080007> Tj ET")
  # B keeps its width, though the PDF says 350. The origin is that of the PDF.
  doAssert d.list.shape(0) == "0 0 m 0.7 0 l 0 0.7 l h", d.list.shape(0)
  doAssert d.list.glyphInfo[0].vertical ==
    VerticalMetrics(advance: -1, originX: 0.175, originY: 0.88)
  doAssert d.list.glyphs.mapIt(it.y) == @[50'f32, 30] and d.told == Told

block textModes:
  for mode in 0 .. 7:
    let d = draw(simple(), At & $mode & " Tr (AB) Tj ET")
    doAssert d.list.shape(1) == HalfB and d.list.glyphInfo[1].standIn, $mode
    doAssert d.list.runs[0].mode.int == mode
    # As with an embedded font, the clip of the text is missing.
    let expected =
      case mode
      of 3:
        ""
      of 7:
        Lost
      of 4 .. 6:
        Lost & ", " & Told
      else:
        Told
    doAssert d.told == expected, $mode & " " & d.told

block refusedFont:
  const Content =
    At & "(A) Tj /G 9 Tf (AA) Tj /N 9 Tf (A) Tj ET 1 1 m 9 9 l S BT /P 9 Tf (A) Tj ET"
  let more = "/G 9 0 R/N 7/P" & simple()
  for (font, name) in {
    Refused: "Kana",
    Refused.replace("/BaseFont/Kana"): "",
    Refused.replace("/Kana", " 7"): "",
    Refused.replace("/Encoding/90ms-RKSJ-H"): "Kana",
  }:
    let
      with = draw(font, Content, more = more)
      without = draw(font, Content, StandIns(), more = more)
      listed = with.list.fonts.mapIt(it.name)
    # F and G are two fonts here: one in place, and object 9.
    doAssert listed == @[name, name, "Arial"], $listed
    doAssert with.list.fonts[0] == DrawFont(name: name, missing: {fpEncoding})
    doAssert with.list.fonts[2].standIn == "Handy"
    doAssert with.list.items.mapIt(it.kind) == @[dkStroke, dkGlyphs]
    doAssert with.told == "3 text, 1 stand-in fonts", with.told
    doAssert without.list.fonts.mapIt(it.name) == @["Arial"] and without.told == "4 text"

block refusedName:
  # Font 6 names itself by object 4, which lies in an object stream that is not unpacked.
  func row(kind, place, detail: int): string =
    char(kind) & be32(place, detail)

  let bodies = [
    "<</Type/Catalog/Pages 2 0 R>>",
    "<</Type/Pages/Kids[5 0 R]/Count 1/MediaBox[0 0 100 100]>>",
    stream("4 0 /Kana", "/Type/ObjStm/Filter/LZWDecode/N 1/First 4"),
    "", # packed
    "<</Type/Page/Parent 2 0 R/Resources<</Font<</F 6 0 R>>>>/Contents 7 0 R>>",
    Refused.replace("/Kana", " 4 0 R"),
    stream(At & "(A) Tj ET"),
  ]
  var
    file = "%PDF-1.5\n"
    rows = row(0, 0, 0)
  for i, body in bodies:
    if body.len > 0:
      rows.add row(1, file.len, 0)
      file.add $(i + 1) & " 0 obj\n" & body & "\nendobj\n"
    else:
      rows.add row(2, 3, 0)
  let start = file.len
  rows.add row(1, start, 0)
  file.add "8 0 obj\n" & stream(rows, "/Type/XRef/W[1 4 4]/Size 9/Root 1 0 R") &
    "\nendobj\nstartxref\n" & $start & "\n%%EOF\n"
  var r = openPdf(file)
  let d = r.drawList(r.page(r.readPages, 0), fonts = Fonts)
  doAssert d.list.fonts == @[DrawFont(missing: {fpEncoding})] and d.told == Lost, d.told

block ownSign:
  # Not embedded, so that the status is not gsFound, and the letter is still a letter.
  let d = draw(simple(), At & "(A) Tj ET")
  doAssert d.list.glyphInfo[0].facts.glyph.status != gsFound
  doAssert not d.list.glyphInfo[0].substituted

block nothingMissing:
  # The blank is as sound as the letters, though its shape is empty.
  const Content = At & "(ABC A) Tj 3 Tr (C) Tj ET 1 1 m 9 9 l S"
  let
    font = simple("/FontFile2 8 0 R")
    with = draw(font, Content, program = Own)
    without = draw(font, Content, StandIns(), Own)
  doAssert with == without and with.list.fonts[0].standIn == ""

block poolLimit:
  # One letter: 3 points and 4 verbs of its shape.
  let one = PdfLimits(maxPoolLen: 4)
  doAssert draw(simple(), At & "(A) Tj ET", limits = one).told == Told
  limited("maxPoolLen"):
    discard draw(simple(), At & "(AB) Tj ET", limits = one)
  doAssert draw(simple(), At & "(AB) Tj ET", StandIns(), limits = one).told == Lost

block manyRuns:
  let d = draw(simple(), At & "(AB) Tj /G 9 Tf (BA) Tj /F 9 Tf ".repeat(500) & "ET")
  # The font in place and object 9 are two fonts, each with its two letters.
  doAssert d.list.runs.len == 1000 and d.told == "1000 stand-in fonts"
  doAssert d.list.pathCount == 4 and d.list.glyphInfo.len == 4
  doAssert d.list.fonts.mapIt(it.standIn) == @["Handy", "Handy"]

block askedForItsName:
  doAssert Fonts.len == 1 and Fonts[0].name == "Handy" and Fonts[0].styles == {}
  # What a drawing program does not need stays with the font modules.
  doAssert not declared(interpret.GlyphOutline) and not declared(interpret.outline)

proc questionsFor(
    font, content: string, program = ""
): tuple[count: int, listed: bool] =
  ## How often a page asks for its font F, and whether the list has a font.
  type Counter = ref object
    count: int

  let counter = Counter()
  var asked = StandIns()
  asked.ask = proc(wish: FontWish): Option[StandIn] =
    inc counter.count
    result = none(StandIn)
  let d = draw(font, At & content & " ET", asked, program)
  result = (counter.count, d.list.fonts.len > 0)

block asksForTheMissing:
  const Font = "/FontFile2 8 0 R"
  doAssert questionsFor(simple(), "(AB) Tj (BA) Tj") == (1, true)
  doAssert questionsFor(simple(), "3 Tr (A) Tj") == (1, true)
  doAssert questionsFor(simple(), "() Tj") == (0, false)
  doAssert questionsFor(simple(Font), "(ABC A) Tj", Own) == (0, true)
  # Of a cut program only B is gone.
  doAssert questionsFor(simple(Font), "(ACA) Tj", CutOwn) == (0, true)
  doAssert questionsFor(simple(Font), "(ABB) Tj", CutOwn) == (1, true)
  doAssert questionsFor(simple(Font), "(AB) Tj", "no font") == (1, true)
  doAssert questionsFor(Type3, "(A) Tj") == (0, true)
  # No font could give letters to one whose encoding is not read.
  doAssert questionsFor(Refused, "(A) Tj") == (0, true)

block byHand:
  var b = initDrawBuilder(Box(x1: 1, y1: 1))
  doAssertRaises PdfValueError:
    b.setStandIn(0, "Handy", 0)
  let font = b.addFont(DrawFont(name: "Arial"))
  for index in [-1'i32, font + 1]:
    doAssertRaises PdfValueError:
      b.setStandIn(index, "Handy", 0)
  doAssertRaises PdfValueError:
    b.setStandIn(font, "Handy", -1)
  doAssert b.finish().fonts == @[DrawFont(name: "Arial")]
  b = initDrawBuilder(Box(x1: 1, y1: 1))
  b.setStandIn(b.addFont(DrawFont(name: "Arial")), "Handy", 2)
  doAssert b.finish().fonts == @[DrawFont(name: "Arial", standIn: "Handy", unshaped: 2)]

block formTwice:
  var r = openPdf(
    pageFile(
      ["/X Do /X Do"],
      &"<</Font<</F {simple()}>>/XObject<</X 8 0 R>>>>",
      [stream(At & "(AB) Tj ET", "/Subtype/Form/BBox[0 0 100 100]")],
    )
  )
  let d = r.drawList(r.page(r.readPages, 0), fonts = Fonts)
  doAssert d.told == "2 stand-in fonts", d.told
  doAssert d.list.runs.len == 2 and d.list.glyphInfo.len == 2 and d.list.pathCount == 2
