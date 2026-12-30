## The fonts and the shown text of a page. Before `font` of the resources existed, this file
## did not compile, and before text was placed, each show was only a note and `twoLetters`
## failed. Each guard was then removed alone, and the block named here failed:
##
## fontsByName: a name looked up once, a font loaded once by its number, a font that is
## refused and a value that is no dictionary
## oneDictionaryOfFonts: a font in place told from its dictionary, and from one of the same
## name in a dictionary without a number
## bytesOfAllFonts: the bytes of all fonts, counted also after an error, and the limit
## that is no refused font
## operators: an operator that shows no code gives no item
## withoutAFont: no font, the name and the number of `Tf`
## oddOperands: each operand of `'` and `"`, read before the line moves, a bad member of `TJ`
## outsideTextObjects: a show outside, `BT` within `BT`, `ET` alone, a missing `ET`
## spaces: a space of one byte, a code that is not whole
## textModes: the range of `Tr`, the empty box of modes 3 and 7, the missing clip and the
## missing shape, each told only where something is painted
## refusedStroke: the stroke left out alone, a box that a wide stroke takes out of reach
## patterns: no paint for a fill with a pattern
## boxes: a blank, which has no box
## vertical: the metrics of a horizontal font left empty
## noShapes: a code asked once, a shape that is missing
## shapesToKnowOf: the two marks of an outline
## outOfReach: the pen, the transform, a width that is no number, a box out of reach
## limits: the letters of one operator, counted as they come
## fontsOnce: a font put into the list once, and the resources shared by page and form
## fontsCountTogether: two fonts share one list (fontparts.nim:19); a font takes 1,024
##   (font.nim:145); what a font does not use is handed back (resources.nim:381); a lone
##   loadFont starts at the whole limit (font.nim:176)
## inheritedFonts: inherited resources are shared (interpret.nim, `pageResources`), under
##   the object that `page` read them from (pages.nim, `readResources`)

import std/[assertions, importutils, options, os, sequtils, strformat, strutils, syncio]
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[interpret, list, resources]
import nimPDFio/text/font
import ./fuzz/[fdocpages, fdrawpage, ffontsfnt]

const
  Plain = "<</Subtype/Type1/BaseFont/Courier/Encoding/WinAnsiEncoding>>"
  Refused =
    "<</Subtype/Type0/BaseFont/Kana/Encoding/90ms-RKSJ-H/DescendantFonts[" &
    "<</Subtype/CIDFontType2>>]>>" ## A font whose encoding is not known here.

func fontNames(entries: string): string =
  "<</Font<<" & entries & ">>>>"

func stream(data: string, entries = ""): string =
  "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

proc open(resources: string, more: openArray[string], limits = PdfLimits()): PdfReader =
  ## A file with one page. The objects of `more` have the numbers from 8 on.
  openPdf(pageFile([""], resources, more), limits)

# Fonts by name

block fontsByName:
  var r = open(
    fontNames("/A 8 0 R/B 8 0 R/C 9 0 R/In" & Plain & "/N 5 0 R/M 7/R 10 0 R/S 10 0 R"),
    [Plain, "8 0 R", Refused],
  )
  var res = initResources(r.page(r.readPages, 0).resources)
  var fonts = initPageFonts(r.limits)
  template font(name: string): int32 =
    res.font(r, fonts, name)

  let a = font("A")
  doAssert fonts[a].name == "Courier"
  doAssert font("A") == a and font("B") == a and font("C") == a, "loaded once"
  let inPlace = font("In")
  doAssert inPlace notin [a, NoFont] and font("In") == inPlace
  for name in ["N", "M", "None", "", "N"]:
    doAssert font(name) == NoFont, name
  let refused = font("R")
  doAssert refused != NoFont and fonts[refused].isNil and font("S") == refused
  doAssert fonts.refusedName(refused) == "Kana" and fonts.refusedName(a) == ""

block oneDictionaryOfFonts:
  # Two resources name one dictionary, in which a font is written in place.
  var r = open(
    "<</Font 8 0 R/Other<</Font<</A" & Plain & ">>>>/Third<</Font<</A" &
      Plain.replace("Courier", "Symbol") & ">>>>>>",
    ["<</Subtype/Type1/BaseFont/Helvetica/A" & Plain & "/B" & Plain & "/ 8 0 R>>"],
  )
  let dict = r.page(r.readPages, 0).resources
  var
    first = initResources(dict)
    second = initResources(dict)
    fonts = initPageFonts(r.limits)
  let a = first.font(r, fonts, "A")
  doAssert second.font(r, fonts, "A") == a and first.font(r, fonts, "B") != a
  # The font without a name is the dictionary itself, not one written in it.
  let itself = first.font(r, fonts, "")
  doAssert fonts[itself].name == "Helvetica"
  # Under the same name, but in dictionaries that no number tells apart.
  var
    other = initResources(dict["Other"].dictVal)
    third = initResources(dict["Third"].dictVal)
  let
    one = other.font(r, fonts, "A")
    two = third.font(r, fonts, "A")
  doAssert fonts[one].name == "Courier" and fonts[two].name == "Symbol"

block bytesOfAllFonts:
  # Each font has 100 bytes to unpack, of a program that is damaged.
  const Font = "<</Subtype/TrueType/BaseFont/Bad/FontDescriptor<</FontFile2 10 0 R>>>>"
  proc loadAll(limit: int, names: varargs[string]) =
    var r = open(
      fontNames("/A 8 0 R/B 9 0 R"),
      [Font, Font, stream("x".repeat(100))],
      PdfLimits(maxDecodedStreamBytes: limit),
    )
    var res = initResources(r.page(r.readPages, 0).resources)
    var fonts = initPageFonts(r.limits)
    for name in names:
      doAssert res.font(r, fonts, name) >= 0

  loadAll(200, "A", "B", "A")
  loadAll(199, "A", "A")
  limited("maxDecodedStreamBytes"):
    loadAll(199, "A", "B")

# Shown text

const Far = "1" & '0'.repeat(200) ## Two of them multiplied are infinite.

func triangle(size: int): string =
  simpleGlyph(@[(0, 0, true), (size, 0, true), (0, size, true)])

let Program = fontFile(
  # The sign for a missing letter, A, B, a space, and a C that breaks off.
  @[(tag: "cmap", bytes: charTable({0x20: 3, 0x41: 1, 0x42: 2, 0x43: 4}))] &
    glyphFontTables(
      [
        simpleGlyph(@[(0, 0, true), (400, 0, true), (400, 700, true), (0, 700, true)]),
        triangle(500),
        triangle(250),
        "",
        simpleGlyph(
          @[(0, 0, true), (90, 0, true), (0, 90, true)],
          @[(100, 100, true), (200, 100, true), (100, 200, true)],
        )[0 ..< 44],
      ]
    )
)

let Fonts = [
  stream(Program), # 8
  "<</Subtype/TrueType/BaseFont/ABCDEF+Map/Encoding/WinAnsiEncoding/FirstChar 32" &
    "/Widths[" & "600 ".repeat(96) & "]/FontDescriptor<</Flags 32/FontFile2 8 0 R>>>>",
  "<</Subtype/Type0/BaseFont/Two/Encoding/Identity-H/DescendantFonts[<<" &
    "/Subtype/CIDFontType2/DW 500/FontDescriptor<</Flags 4/FontFile2 8 0 R>>>>]>>",
  "<</Subtype/Type0/BaseFont/Down/Encoding/Identity-V/DescendantFonts[<<" &
    "/Subtype/CIDFontType2/DW 500/FontDescriptor<</Flags 4/FontFile2 8 0 R>>>>]>>",
  Refused, # 12
  "<</Subtype/Type3/FontMatrix[" & Far & " 0 0 1 0 0]/Encoding<</Differences[65/a]>>" &
    "/CharProcs<<>>/FirstChar 65/Widths[" & Far & " 500]>>",
]

const
  # The objects that a test adds start at 14.
  Names =
    "/F 9 0 R/G 9 0 R/W 10 0 R/V 11 0 R/R 12 0 R/Far 13 0 R/P" & Plain &
    "/None 7/T1<</Subtype/Type1/BaseFont/My/FirstChar 65/Widths[600]/FontDescriptor<</FontFile 8 0 R>>>>" &
    "/C1<</Subtype/Type1/BaseFont/My/FirstChar 65/Widths[600]/FontDescriptor<</FontFile3 8 0 R>>>>" &
    "/T3<</Subtype/Type3/FontMatrix[.001 0 0 .001 0 0]/Encoding<</Differences[65/A]>>" &
    "/CharProcs<<>>/FirstChar 65/Widths[600]>>"

proc page(
    streams: openArray[string],
    more: openArray[string] = [],
    limits = PdfLimits(),
    entries = "/XObject<</X 14 0 R/Y 15 0 R>>",
): PageDrawing =
  let resources =
    "<</Font<<" & Names & ">>/ExtGState<</Clear<</ca 0.25/CA 0.5>>>>" & entries & ">>"
  var r = openPdf(pageFile(streams, resources, @Fonts & @more), limits)
  var page = r.page(r.readPages, 0)
  page.cropBox = PdfBox(right: 500, top: 500)
  result = r.drawList(page)

func form(content: string, entries = ""): string =
  stream(content, "/Subtype/Form/BBox[0 0 500 500]" & entries)

func run(list: DrawList, item = 0): GlyphRun =
  list.runs[list.items[item].data]

func shown(d: PageDrawing): seq[string] =
  ## The text of each item with the pens of its codes, as `x` or, not on line 100, `x,y`.
  for item in d.list.items:
    doAssert item.kind == dkGlyphs
    let run = d.list.runs[item.data]
    var text, pens = ""
    for glyph in d.list.glyphs[run.first ..< run.first + run.count]:
      let known = d.list.glyphInfo[glyph.info].facts.text.text
      text.add if known.len > 0: known else: "?"
      pens.add &" {glyph.x:g}"
      if glyph.y != 100:
        pens.add &",{glyph.y:g}"
    result.add text & pens

func told(d: PageDrawing): string =
  d.notes.mapIt($it.count & " " & $it.feature).join(", ")

proc check(content: string, items: openArray[string], notes = "") =
  let d = page([content])
  doAssert d.shown == @items, content & "\ngave " & $d.shown
  doAssert d.told == notes, content & "\ntold " & d.told

func near(a, b: Box): bool =
  for x, y in fields(a, b):
    if x != y and not (abs(x - y) < 1e-3):
      return false
  result = true

const
  At = "BT /F 20 Tf 80 100 Td " ## Each letter of /F is 12 units wide.
  Lost = "1 text"
  Bad = "1 damaged operators"

block twoLetters:
  let d = page([At & "[(A) 100 (B)] TJ ET"])
  doAssert d.shown == @["AB 80 90"] and d.notes.len == 0, $d.shown & d.told
  let
    run = d.list.run
    a = d.list.glyphInfo[d.list.glyphs[0].info]
    b = d.list.glyphInfo[d.list.glyphs[1].info]
  doAssert d.list.fonts ==
    @[
      DrawFont(
        name: "ABCDEF+Map",
        kind: ftTrueType,
        missing: d.list.fonts[0].missing,
        embedded: true,
      )
    ]
  doAssert run.font == 0 and run.stroke == -1 and run.mode == 0
  doAssert run.m == [20'f32, 0, 0, 20] and run.right == Point(x: 20)
  doAssert d.list.text(PathId(a.outline)) == "0 0 m 0.5 0 l 0 0.5 l h"
  doAssert d.list.text(PathId(b.outline)) == "0 0 m 0.25 0 l 0 0.25 l h"
  doAssert a.code == CmapCode(value: 65, size: 1, valid: true) and a.facts.width == 0.6
  doAssert a.facts.glyph == CodeGlyph(number: 1, status: gsFound)
  doAssert not a.incomplete and not a.substituted

block installedFont:
  const Places = [
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    "/usr/share/fonts/TTF/DejaVuSans.ttf", "/usr/share/fonts/dejavu/DejaVuSans.ttf",
    "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf", "C:/Windows/Fonts/arial.ttf",
  ]
  var file = ""
  for place in Places:
    if file.len == 0 and fileExists(place):
      file = readFile(place)
  if file.len > 0:
    const Font =
      "<</Subtype/TrueType/BaseFont/Sans/Encoding/WinAnsiEncoding" &
      "/FirstChar 65/Widths[684 686]/FontDescriptor<</Flags 32/FontFile2 14 0 R>>>>"
    var r = openPdf(
      pageFile(
        [At & "[(A) 100 (B)] TJ ET"],
        fontNames("/F 15 0 R"),
        @Fonts & @[stream(file), Font],
      )
    )
    let
      font = r.loadFont(toPdf(PdfRef(num: 15)))
      drawing = r.drawList(r.page(r.readPages, 0))
      list = drawing.list
    doAssert drawing.shown == @["AB 80 91.68"] and drawing.notes.len == 0,
      $drawing.shown
    for i, letter in [65'u32, 66]:
      let
        shape = font.outline(CmapCode(value: letter, size: 1, valid: true)).get.path
        id = PathId(list.glyphInfo[list.glyphs[i].info].outline)
      doAssert shape.verbs.len > 3
      doAssert list.points(id).toSeq == shape.points and
        list.verbs(id).toSeq == shape.verbs
  else:
    echo "no known font installed: installedFont not checked"

block operators:
  check(At & "(A) Tj [(A)(B)] TJ ET", ["A 80", "AB 92 104"])
  check(At & "[-1000 (A)] TJ (B) Tj ET", ["A 100", "B 112"])
  check(At & "() Tj [] TJ [100] TJ (A) Tj ET", ["A 78"])
  # `'` goes to the next line, and `"` sets Tw and Tc before.
  check(
    At & "30 TL (A) Tj (B) ' 5 2 (A B) \" (A) Tj ET",
    ["A 80", "B 80,70", "A B 80,40 94,40 113,40", "A 127,40"],
  )
  check(At & "(A) Tj 5 -30 TD (B) Tj T* (A) Tj ET", ["A 80", "B 85,70", "A 85,40"])
  check(
    At & "4 Ts 50 Tz (AB) Tj 1 0 0 1 7 8 Tm (A) Tj ET", ["AB 80,104 86,104", "A 7,12"]
  )
  check("2 0 0 2 0 -100 cm " & At & "(AB) Tj ET", ["AB 160 184"])
  # The parameters hold from one text object to the next, the matrices do not.
  check(At & "3 Tc ET BT (AB) Tj ET", ["AB 0,0 15,0"])
  # Text that the content cuts into several streams.
  doAssert page([At[0 .. 5], At[6 .. ^1] & "[(A)", "(B)] TJ", "ET"]).shown ==
    @["AB 80 92"]

block pageOrder:
  let d = page(["0 0 5 5 re f " & At & "(A) Tj ET 0 0 5 5 re f"])
  doAssert d.list.items.mapIt(it.kind) == @[dkFill, dkGlyphs, dkFill]
  # A path that is open around a show keeps its segments.
  let open = page(["1 2 m 3 4 l " & At & "(A) Tj ET S"])
  doAssert open.list.items.mapIt(it.kind) == @[dkGlyphs, dkStroke]
  doAssert open.list.text(PathId(open.list.items[1].data)) == "1 2 m 3 4 l"

block withoutAFont:
  check("BT 80 100 Td (A) Tj [(A)] TJ ET", [], "2 text")
  for name in ["/Nope", "/None"]:
    check(&"BT {name} 20 Tf (A) Tj (B) Tj ET", [], "2 text")
    # The good font before it is gone.
    check(At & &"(A) Tj {name} 20 Tf (B) Tj ET", ["A 80"], Lost)
  # An operator that is left out changes nothing.
  check(
    At & "(F) 5 Tf (A) Tj /F /G Tf (B) Tj 5 Tf ET",
    ["A 80", "B 92"],
    "3 damaged operators",
  )
  check(At & "/R 20 Tf (A) Tj /R 9 Tf (B) Tj /F 20 Tf (B) Tj ET", ["B 80"], "2 text")
  # `'` goes to the next line all the same.
  check(At & "30 TL /R 20 Tf (A) ' /F 20 Tf (B) Tj ET", ["B 80,70"], Lost)

block sizeAndScale:
  check(At & "/F 0 Tf (AB) Tj ET", ["AB 80 80"])
  check(At & "/F -20 Tf (AB) Tj ET", ["AB 80 68"])
  check(At & "0 Tz (AB) Tj ET", ["AB 80 80"])
  check(At & "-100 Tz (AB) Tj ET", ["AB 80 68"])
  let flat = page([At & "0 Tz (AB) Tj ET"])
  doAssert flat.list.run.m == [0'f32, 0, 0, 20] and flat.list.run.right == Point(x: 20)

block oddOperands:
  for left in [
    "Tj", "5 Tj", "/F Tj", "TJ", "(A) TJ", "[(A)] Tj", "'", "5 '", "(A) \"", "1 (A) \"",
    "1 /N (A) \"", "/N 1 (A) \"",
  ]:
    # What is left out moves nothing and sets nothing.
    check(At & "30 TL " & left & " (AB) Tj ET", ["AB 80 92"], Bad)
  check(At & "(A) (B) Tj ET", ["B 80"], Bad)
  check(At & "[(A) /N (B)] TJ ET", ["AB 80 92"], Bad)
  check(At & "[(A) null (B)] TJ ET", ["AB 80 92"], Bad)
  check(At & "[(A) [(A)] /N (B)] TJ ET", ["AB 80 92"], Bad)
  check(At & "[(A) /N] TJ ET", ["A 80"], Bad)
  check(At & "1 Tc (AB) Tj Tc (AB) Tj ET", ["AB 80 93", "AB 106 119"], Bad)

block outsideTextObjects:
  check(
    "/F 20 Tf (A) Tj " & At[0 .. 2] & "80 100 Td (B) Tj ET (A) Tj",
    ["A 0,0", "B 80", "A 92"],
    "2 damaged operators",
  )
  check(At & "(A) Tj BT (B) Tj ET", ["A 80", "B 0,0"], Bad)
  check(At & "(A) Tj", ["A 80"], Bad)
  check("BT ET ET", [], Bad)

block spaces:
  check(At & "10 Tw (A B) Tj ET", ["A B 80 92 114"])
  # A space of two bytes is not widened.
  check("BT /W 20 Tf 80 100 Td 10 Tw <000100030002> Tj ET", ["A B 80 90 100"])
  check("BT /W 20 Tf 80 100 Td 10 Tw <00200002> Tj ET", ["?B 80 90"], Lost)
  # Half a code at the end is a code.
  check("BT /W 20 Tf 80 100 Td [<000100> <0002>] TJ ET", ["A?B 80 90 100"], Bad)

block textModes:
  let kept = page([At & "1 Tr 8 Tr 9 Tr -1 Tr 1.5 Tr (A) Tj ET"])
  doAssert kept.shown == @["A 80"] and kept.told == "4 damaged operators"
  doAssert kept.list.run.mode == 1
  for mode in 0 .. 7:
    let d = page(
      [
        "1 0 0 rg 0 0 1 RG 2 w 1 j /Clear gs " & At & $mode &
          " Tr (A) Tj ET 0 0 1 1 re f 0 0 1 1 re S"
      ]
    )
    let
      item = d.list.items[0]
      run = d.list.run
      strokes = mode in [1, 2, 5, 6]
    doAssert run.mode.int == mode and item.kind == dkGlyphs
    doAssert item.paint == d.list.items[1].paint and item.alpha == 0.25
    doAssert d.list.paints[item.paint].rgb == [255'u8, 0, 0]
    if strokes:
      doAssert run.stroke == d.list.items[2].paint and
        item.style == d.list.items[2].style
      doAssert run.strokeAlpha == 0.5 and d.list.styles[item.style].width == 2
      doAssert near(item.box, Box(x0: 79, y0: 99, x1: 91, y1: 111)), $item.box
    else:
      doAssert run.stroke == -1
      doAssert item.box ==
        (if mode in [3, 7]: EmptyBox
        else: Box(x0: 80, y0: 100, x1: 90, y1: 110))
    # The clip of the text is missing.
    doAssert d.told == (if mode >= 4: Lost else: ""), $mode & d.told
  # Nothing is painted, so that no shape is missing.
  check(At & "/P 20 Tf 3 Tr (A) Tj ET", ["A 80"])
  check(At & "7 Tr () Tj ET", [])

block refusedStroke:
  # The text stays without it.
  let d = page([At & "2 Tr 1" & '0'.repeat(50) & " w (A) Tj ET"])
  doAssert d.shown == @["A 80"] and d.told == Bad and d.list.run.stroke == -1
  # A stroke that reaches further than a number does.
  let wide = page([At & "1 Tr 3" & '0'.repeat(38) & " w (A) Tj ET"])
  doAssert wide.told == "" and wide.list.items[0].box == Box(x1: 500, y1: 500)

block patterns:
  let filled = page([At & "/Pattern cs /P0 scn 2 Tr (A) Tj 1 Tr (A) Tj ET"])
  doAssert filled.told == "1 patterns" and filled.shown == @["A 80", "A 92"]
  doAssert filled.list.items.allIt(it.paint == -1) and filled.list.run.stroke == 0
  let stroked = page([At & "/Pattern CS /P0 SCN 2 Tr (A) Tj 0 Tr (A) Tj ET"])
  doAssert stroked.told == "1 patterns" and stroked.list.run.stroke == -1
  doAssert stroked.list.items.allIt(it.paint == 0)

block boxes:
  proc box(content: string): Box =
    page([content]).list.items[0].box

  doAssert box(At & "(AB) Tj ET") == Box(x0: 80, y0: 100, x1: 97, y1: 110)
  doAssert box(At & "(BA) Tj ET") == Box(x0: 80, y0: 100, x1: 102, y1: 110)
  doAssert box(At & "( ) Tj ET") == EmptyBox
  doAssert box(At & "(A ) Tj ET") == Box(x0: 80, y0: 100, x1: 90, y1: 110)
  doAssert box("BT /F 20 Tf 0 1 -1 0 80 50 Tm (A) Tj ET") ==
    Box(x0: 70, y0: 50, x1: 80, y1: 60)
  doAssert box("BT /F 20 Tf 1 .5 1 1 40 50 Tm (A) Tj ET") ==
    Box(x0: 40, y0: 50, x1: 60, y1: 65)
  doAssert box("BT /F 20 Tf 1 .5 1 1 40 50 Tm (A ) Tj ET") ==
    Box(x0: 40, y0: 50, x1: 60, y1: 65)
  doAssert box(At & "-100 Tz (A) Tj ET") == Box(x0: 70, y0: 100, x1: 80, y1: 110)
  # A code without an outline has its cell.
  doAssert box(At & "/P 20 Tf (A) Tj ET") == Box(x0: 80, y0: 95, x1: 92, y1: 120)
  # The clip in force cuts it.
  let cut = page(["85 0 50 200 re W n " & At & "(A) Tj ET"]).list.items[0]
  doAssert cut.box == Box(x0: 85, y0: 100, x1: 90, y1: 110) and cut.clip != WholePage

block vertical:
  const Down = "BT /V 20 Tf 80 100 Td "
  check(Down & "<00010002> Tj ET", ["AB 80 80,80"])
  check(Down & "[<0001> 500 <0002>] TJ ET", ["AB 80 80,70"])
  let d = page([Down & "<0001> Tj ET"])
  doAssert d.list.fonts[0].vertical and
    d.list.glyphInfo[0].vertical ==
    VerticalMetrics(advance: -1, originX: 0.25, originY: 0.88)
  doAssert near(d.list.items[0].box, Box(x0: 75, y0: 82.4, x1: 85, y1: 92.4))
  # The horizontal scale narrows the shape, not the way to its origin.
  let narrow = page([Down & "50 Tz <0001> Tj ET"])
  doAssert near(narrow.list.items[0].box, Box(x0: 75, y0: 82.4, x1: 80, y1: 92.4))
  let across = page(["BT /W 20 Tf 80 100 Td <0001> Tj ET"])
  doAssert across.list.glyphInfo[0].vertical == VerticalMetrics()

block wrongDigit:
  for show in ["<4142G43> Tj", "[<4142G43>] TJ"]:
    let d = page([At & show & " ET"])
    doAssert d.told == Bad, show & d.told
    doAssert d.list.glyphInfo.mapIt(it.code.value) == @[0x41'u32, 0x42, 0x04, 0x30]
    doAssert d.list.run.count == 4

block noWidthsCounted:
  # The shapes are the program's, the places those of /Widths and /W.
  var tables =
    @[(tag: "cmap", bytes: charTable({0x41: 1}))] & glyphFontTables(["", triangle(500)])
  for table in tables.mitems:
    if table.tag == "hhea":
      table.bytes[34 .. 35] = be16(0)
  let fonts = [
    "<</Subtype/TrueType/BaseFont/S/Encoding/WinAnsiEncoding/FirstChar 65" &
      "/Widths[700]/FontDescriptor<</Flags 32/FontFile2 10 0 R>>>>",
    "<</Subtype/Type0/BaseFont/C/Encoding/Identity-H/DescendantFonts[<<" &
      "/Subtype/CIDFontType2/W[1[700]]/FontDescriptor<</Flags 4/FontFile2 10 0 R>>>>]>>",
    stream(fontFile(tables)),
  ]
  for (show, font) in [("(AA) Tj", "A"), ("<00010001> Tj", "B")]:
    var r = openPdf(
      pageFile(
        [&"BT /{font} 20 Tf 80 100 Td {show} ET"], fontNames("/A 8 0 R/B 9 0 R"), fonts
      )
    )
    let d = r.drawList(r.page(r.readPages, 0))
    doAssert d.shown.len == 1 and d.shown[0].endsWith(" 80 94"), $d.shown
    let outline = PathId(d.list.glyphInfo[0].outline)
    doAssert d.list.text(outline) == "0 0 m 0.5 0 l 0 0.5 l h"

block noShapes:
  for name in ["P", "T1", "C1", "T3"]:
    let d = page([At & &"/{name} 20 Tf (AA) Tj (A) Tj ET"])
    doAssert d.shown == @["AA 80 92", "A 104"], name & $d.shown
    # T1 and C1 name a TrueType file. It is read by its first bytes, so the shapes are there.
    let missing = name in ["P", "T3"]
    doAssert d.told == (if missing: "2 text" else: ""), name & d.told
    doAssert d.list.glyphInfo.len == 1, name
    doAssert (d.list.glyphInfo[0].outline == -1) == missing, name
  # Only what the font has no shape for is told.
  check("BT /W 20 Tf 80 100 Td <0001> Tj <0009> Tj ET", ["A 80", "? 90"], Lost)

block shapesToKnowOf:
  let d = page([At & "(ACD ) Tj ET"])
  doAssert d.shown == @["ACD  80 92 104 116"] and d.notes.len == 0
  let infos = d.list.glyphInfo
  doAssert infos.mapIt(it.incomplete) == @[false, true, false, false]
  doAssert infos.mapIt(it.substituted) == @[false, false, true, false]
  doAssert d.list.verbs(PathId(infos[3].outline)).len == 0

block outOfReach:
  const Far = "1" & '0'.repeat(42)
  check(&"BT /F 20 Tf {Far} 0 Td (A) Tj ET", [], Lost)
  check(At & &"[(A) -{Far} (B)] TJ (A) Tj ET", ["A 80"], "2 text")
  check(At & &"/F {Far} Tf (A) Tj /F 20 Tf (A) Tj ET", [], "2 text")
  check(At & &"/F {Far} Tf 0 Tz (A) Tj /F 20 Tf (A) Tj ET", ["A 80"], Lost)
  # A width that is no number leaves out its letter, and all after it.
  check(At & "/Far 20 Tf (A) Tj ET", [], Lost)
  check(At & "/Far 20 Tf (BAB) Tj ET", ["? 80"], Lost)
  # Shapes that reach further than a number does.
  const Large = "3" & '0'.repeat(38)
  let large = page([&"BT /F {Large} Tf {Large} 100 Td (A) Tj ET"])
  doAssert large.list.runs.len == 1 and large.notes.len == 0

block savedState:
  check(At & "q 10 Tc (A) Tj Q (BA) Tj ET", ["A 80", "BA 102 114"])
  check(At & "q /R 5 Tf 50 Tz 5 Ts 3 Tr Q (AB) Tj ET", ["AB 80 92"])
  doAssert page([At & "q 3 Tr Q (A) Tj ET"]).list.run.mode == 0

block forms:
  proc check(
      content: string, forms: openArray[string], items: openArray[string], notes = ""
  ) =
    let d = page([content], forms)
    doAssert d.shown == @items, content & "\ngave " & $d.shown
    doAssert d.told == notes, content & "\ntold " & d.told

  # The form has matrices of its own, and takes the font over. The outer ones come back.
  check(At & "/X Do (B) Tj ET", [form("BT 10 100 Td (A) Tj ET")], ["A 10", "B 80"])
  check(At & "/X Do (B) Tj ET", [form("(A) Tj")], ["A 0,0", "B 80"], Bad)
  check(
    At & "/X Do (B) Tj ET",
    [form("BT /P 5 Tf 10 100 Td 3 Tr (A) Tj")],
    ["A 10", "B 80"],
    Bad,
  )
  # A name of the form's own resources, and none of the page's.
  const Own = "/Resources<</Font<</My " & Plain & ">>>>"
  check(
    At & "/X Do (B) Tj ET",
    [form("BT /My 10 Tf 10 100 Td (AA) Tj ET", Own)],
    ["AA 10 16", "B 80"],
    Lost,
  )
  check(At & "/X Do (B) Tj ET", [form("BT /F 10 Tf (A) Tj ET", Own)], ["B 80"], Lost)

block fontsOnce:
  let d = page(
    [At & "(A) Tj /G 10 Tf (AB) Tj /F 9 Tf (B) Tj /P 9 Tf (A) Tj /X Do ET"],
    [form("BT /P 9 Tf (A) Tj /F 3 Tf (A) Tj ET", "/Resources 4 0 R")],
  )
  doAssert d.list.fonts.mapIt(it.name) == @["ABCDEF+Map", "Courier"]
  doAssert d.list.glyphInfo.len == 3 and d.list.pathCount == 2
  doAssert d.list.runs.mapIt(it.font) == @[0'i32, 0, 0, 1, 1, 0]
  # A font that nothing is shown with is not in the list.
  doAssert page([At & "/P 9 Tf ET"]).list.fonts.len == 0

block hiddenLayer:
  let resources = "<</Font<<" & Names & ">>/Properties<</L 14 0 R>>>>"
  var r = openPdf(
    pageFile(
      [At & "/OC /L BDC (A) Tj EMC (B) Tj ET"],
      resources,
      @Fonts & @["<</Type/OCG/Name(a)>>"],
    )
  )
  let
    known = r.layers
    d = r.drawList(r.page(r.readPages, 0), known)
    shows = d.list.shown([false])
  doAssert d.shown == @["A 80", "B 92"] and d.notes.len == 0
  doAssert d.list.items.mapIt(shows[it.vis.int]) == @[false, true]

block limits:
  limited("maxDecodedStreamBytes"):
    # Two fonts share the program, and each has it whole.
    discard page(
      [At & "/W 9 Tf"], limits = PdfLimits(maxDecodedStreamBytes: Program.len * 2 - 1)
    )
  discard page([At], limits = PdfLimits(maxDecodedStreamBytes: Program.len * 2 - 1))
  limited("maxPoolLen"):
    discard page([At & "(AAAAAAAAAAAA) Tj"], limits = PdfLimits(maxPoolLen: 11))
  limited("maxPoolLen"):
    # At the letter that is too many, before the string that is too long.
    discard page(
      [At & "[(AAAAAAAAAAAA) (" & 'A'.repeat(99) & ")] TJ"],
      limits = PdfLimits(maxPoolLen: 11, maxStringBytes: 50),
    )
  limited("maxStringBytes"):
    discard page([At & "(AAAA) Tj"], limits = PdfLimits(maxStringBytes: 3))
  limited("maxStringBytes"):
    discard page([At & "[(AAAA)] TJ"], limits = PdfLimits(maxStringBytes: 3))

block noAllocation:
  privateAccess(AllocStats)
  proc allocations(shows: int): int =
    const Show = "/F 20 Tf (A) Tj [(B) 5 <41>] TJ T* q 3 Tc (AB) ' Q\n"
    var r = openPdf(pageFile([At & Show.repeat(shows) & "ET"], fontNames(Names), Fonts))
    let page = r.page(r.readPages, 0)
    let before = getAllocStats()
    let d = r.drawList(page)
    result = (getAllocStats() - before).allocCount
    doAssert d.list.items.len == 3 * shows and d.notes.len == 0

  let
    few = allocations(1000)
    many = allocations(4000)
  # The pools double their room twice: items, runs, glyphs and what holds the content.
  doAssert many - few < 40, $few & " and " & $many

block fontsCountTogether:
  # Two fonts name one /W of 100 numbers. The limit sits between one reading and two.
  func numbers(): string =
    result = "[1["
    for i in 1 .. 100:
      result.add "1 "
    result.add "]]"

  func type0(widths: string): string =
    "<</Subtype/Type0/BaseFont/F/Encoding/Identity-H/DescendantFonts[" &
      "<</Subtype/CIDFontType2/BaseFont/F/W " & widths & ">>]>>"

  proc draw(shows: string, limit: int, inPlace: bool) =
    let widths =
      if inPlace:
        numbers()
      else:
        "8 0 R"
    let file = fileOf(
      [
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 100 100]>>",
        "<</Type/Page/Parent 2 0 R/Resources 4 0 R/Contents 5 0 R>>",
        "<</Font<</A 6 0 R/B 7 0 R>>>>",
        stream("BT " & shows & " ET", ""),
        type0(widths),
        type0(widths),
        numbers(),
        "<</Subtype/Type1/BaseFont/Courier>>",
      ]
    )
    var r = openPdf(file, PdfLimits(maxResourceValues: limit))
    discard r.drawList(r.page(r.readPages, 0))

  draw("/A 1 Tf", 2_000, false)
  draw("/A 1 Tf", 2_000, true)
  limited("maxResourceValues"):
    draw("/A 1 Tf /B 1 Tf", 2_000, false)
  limited("maxResourceValues"):
    draw("/A 1 Tf /B 1 Tf", 2_000, true)
  var r = openPdf(
    fileOf(
      [
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 100 100]>>",
        "<</Type/Page/Parent 2 0 R/Resources 4 0 R/Contents 5 0 R>>",
        "<</Font<</A 6 0 R/B 7 0 R>>>>",
        stream("BT /A 1 Tf /B 1 Tf ET", ""),
        type0("8 0 R"),
        type0("8 0 R"),
        numbers(),
        "<</Subtype/Type1/BaseFont/Courier>>",
      ]
    ),
    PdfLimits(maxResourceValues: 2_000),
  )
  limited("maxResourceValues"):
    discard r.drawList(r.page(r.readPages, 0))
  doAssert r.loadFont(toPdf(PdfRef(num: 9))).name == "Courier"

block inheritedFonts:
  # The page inherits /Resources 4 0 R. The form names it, and the font is written in place.
  let bytes = "0123456789"
  let font = "<</Subtype/TrueType/BaseFont/F/FontDescriptor<</FontFile2 6 0 R>>>>"
  let objects = @[
    "<</Type/Catalog/Pages 2 0 R>>",
    "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 100 100]/Resources 4 0 R>>",
    "<</Type/Page/Parent 2 0 R/Contents 5 0 R>>",
    "<</Font<</F" & font & ">>/XObject<</X 7 0 R>>>>",
    stream("BT /F 10 Tf (A) Tj /X Do ET", ""),
    stream(bytes, ""),
    stream("BT /F 10 Tf (A) Tj ET", "/Subtype/Form/BBox[0 0 1 1]/Resources 4 0 R"),
  ]

  proc draw(limit: int): PageDrawing =
    var r = openPdf(fileOf(objects), PdfLimits(maxDecodedStreamBytes: limit))
    result = r.drawList(r.page(r.readPages, 0))

  let drawn = draw(bytes.len * 2)
  doAssert drawn.list.fonts.len == 1, $drawn.list.fonts.len
  limited("maxDecodedStreamBytes"):
    discard draw(bytes.len - 1)

  const
    Courier = "<</Font<</F<</Subtype/Type1/BaseFont/Courier>>>>/XObject<</X 7 0 R>>>>"
    Helvetica = "<</Font<</F<</Subtype/Type1/BaseFont/Helvetica>>>>>>"
    Shows = "BT /F 10 Tf (A) Tj ET"

  proc fontsOf(page, formResources: string, notes = 0): seq[string] =
    ## The fonts of the page 3 0 R, which node 2 lists with the resources 4 0 R (Courier)
    ## and which draws a form. Node 9 has the resources 8 0 R (Helvetica) and lists it too.
    var r = openPdf(
      fileOf(
        [
          "<</Type/Catalog/Pages 2 0 R>>",
          "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 100 100]/Resources 4 0 R>>",
          "<</Type/Page/Contents 5 0 R" & page & ">>",
          Courier,
          stream(Shows & " /X Do", ""),
          "null",
          stream(Shows, "/Subtype/Form/BBox[0 0 100 100]/Resources " & formResources),
          Helvetica,
          "<</Type/Pages/Kids[3 0 R]/Count 1/Resources 8 0 R>>",
          "7",
        ]
      )
    )
    let drawn = r.drawList(r.page(r.readPages, 0))
    doAssert r.notes.len == notes, $r.notes
    result = drawn.list.fonts.mapIt(it.name)

  # The node that lists the page gives its resources, whatever /Parent says. A form that
  # names those of the other node has its own font.
  doAssert fontsOf("/Parent 9 0 R", "8 0 R") == @["Courier", "Helvetica"]
  doAssert fontsOf("/Parent 9 0 R", "4 0 R") == @["Courier"]
  # Inherited is whatever `page` took from the node: also past an entry of the page that
  # is null or no dictionary, and without a usable /Parent.
  for (page, notes) in {
    "/Parent 2 0 R": 0,
    "/Parent 2 0 R/Resources 6 0 R": 0,
    "/Parent 2 0 R/Resources 10 0 R": 1,
    "/Parent 2 0 R/Resources 7": 1,
    "": 0,
    "/Parent 99 0 R": 0,
    "/Parent 3 0 R": 0,
  }:
    doAssert fontsOf(page, "4 0 R", notes) == @["Courier"], page
