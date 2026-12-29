## The text that a file puts behind its letters: `/Span <</ActualText(xy)>> BDC ... EMC`.
##
## Each rule was taken out alone, and the block named here failed:
##
## marks: the text of a run; an entry for each mark, also of one property list
## nested: the outermost mark; an inner one that is not stored
## tags: the tag /Span
## ends: a form that goes on in the mark around it; looks and soft masks that do not
## named: a name that is looked up; one that leads to no dictionary; characters stored once
## faulty: what is told, for a value in place and by a name, and each time that it is used
## limits: `maxStringBytes`, and `maxPoolLen` for the characters

import std/[assertions, sequtils, strutils]
import nimPDFio/[limits, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[interpret, list]
import ./fuzz/fdrawpage

func stream(data: string, entries = ""): string =
  "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

func form(content: string, entries = ""): string =
  stream(content, "/Subtype/Form/BBox[0 0 100 100]" & entries)

const
  XY = "/Span<</ActualText(xy)>>BDC "
  Resources = """<</Font<<
/C<</Subtype/Type1/BaseFont/Courier/Encoding/WinAnsiEncoding>>/V 15 0 R
>>/Properties<<
/Ref 8 0 R/Direct<</ActualText(xy)>>/TextRef<</ActualText 9 0 R>>/Number<</ActualText 5>>
/Broken<</ActualText<FEFF0041D800>>>/None<</MCID 1>>/Null<</ActualText null>>/NoDict 9 0 R
/On 12 0 R/Off 13 0 R
>>/XObject<</Letters 10 0 R/Mark 11 0 R>>/ExtGState<</Soft<</SMask<</S/Alpha/G 14 0 R>>>>>>>>"""
  More = [
    "<</ActualText(xy)>>",
    "(xy)",
    form("BT /C 10 Tf 32 50 Td (CD) Tj ET"),
    form("BT /C 10 Tf 32 50 Td " & XY & "(CD) Tj ET"),
    "<</Type/OCG/Name(On)>>",
    "<</Type/OCG/Name(Off)>>",
    form("BT /C 10 Tf (M) Tj ET", "/Group<</S/Transparency/CS/DeviceGray>>"),
    "<</Subtype/Type0/BaseFont/Down/Encoding/Identity-V/ToUnicode 16 0 R" &
      "/DescendantFonts[<</Subtype/CIDFontType2/DW 500>>]>>",
    stream(
      "1 begincodespacerange <0000> <FFFF> endcodespacerange " &
        "1 beginbfchar <0001> <0061> endbfchar"
    ),
  ]

proc drawnPage(content: string, limits = PdfLimits(), page = ""): PageDrawing =
  ## The page that `content` draws. `/C 10 Tf` is set at its start, and the pen is at
  ## 20, 50. Letters are 6 points wide.
  var r = openPdf(
    pageFile(
      ["BT /C 10 Tf 20 50 Td " & content & " ET"],
      Resources,
      More,
      "/OCProperties<</OCGs[12 0 R 13 0 R]/D<<>>>>",
      page,
    ),
    limits,
  )
  r.drawList(r.page(r.readPages, 0), r.layers)

func runTexts(l: DrawList): string =
  ## The letters of each run, with `=` and the text behind them when there is one.
  var texts: seq[string]
  for run in l.runs:
    var text = ""
    for glyph in l.glyphs[run.first ..< run.first + run.count]:
      text.add l.glyphInfo[glyph.info].facts.text.text
    if run.actual >= 0:
      text.add "=" & substr(l.actualText(run.actual))
    texts.add text
  texts.join(" ")

func told(d: PageDrawing): string =
  ## What is told but for `dfText`: no font of the page has shapes.
  d.notes.filterIt(it.feature != dfText).mapIt($it.count & " " & $it.feature).join(", ")

proc lists(content, expected: string, notes = "", stored = -1) =
  ## Checks the runs, what is told and, unless it is -1, how many texts the list has.
  let d = drawnPage(content)
  doAssert d.list.runTexts == expected, d.list.runTexts & " from " & content
  doAssert d.told == notes, d.told & " from " & content
  if stored >= 0:
    doAssert d.list.actuals.len == stored, $d.list.actuals.len & " from " & content

# The list

block marks:
  lists "(AB) Tj " & XY & "(C) Tj (D) Tj EMC (EF) Tj", "AB C=xy D=xy EF", stored = 1
  lists "/Span<</ActualText()>>BDC (CD) Tj EMC", "CD=", stored = 1
  # Two marks are two texts, also when they read the same.
  for twice in [
    XY & "(C) Tj EMC " & XY & "(D) Tj EMC", "/Span/Ref BDC (C) Tj EMC ".repeat(2)
  ]:
    let l = drawnPage(twice).list
    doAssert l.runs.mapIt(it.actual) == @[0'i32, 1] and l.actuals.len == 2
  # Over a path, over a move and over nothing. No run refers to the text.
  lists XY & "EMC " & XY & "20 0 Td EMC ET " & XY & "0 0 5 5 re f EMC BT",
    "", stored = 3

block nested:
  const Outer = "/Span<</ActualText(OUT)>>BDC "
  lists Outer & XY & "(CD) Tj EMC EMC (EF) Tj", "CD=OUT EF", stored = 1
  lists Outer & "(q) Tj " & XY & "(CD) Tj EMC (r) Tj EMC",
    "q=OUT CD=OUT r=OUT", stored = 1
  lists Outer & "/P BMC (CD) Tj EMC (r) Tj EMC", "CD=OUT r=OUT"
  lists "/P BMC " & XY & "(CD) Tj EMC (r) Tj EMC", "CD=xy r"
  # An empty text is one. A faulty text is none.
  lists "/Span<</ActualText()>>BDC " & XY & "(CD) Tj EMC EMC", "CD="
  lists "/Span<</ActualText 5>>BDC " & XY & "(CD) Tj EMC EMC",
    "CD=xy", "1 damaged operators"

block tags:
  # Only /Span has it, as the standard says.
  lists "/P<</ActualText(xy)>>BDC (CD) Tj EMC", "CD", stored = 0
  lists "/OC/Direct BDC (CD) Tj EMC", "CD", "1 layers", stored = 0
  lists "/Span BMC (CD) Tj EMC", "CD"
  # A layer in the mark, and around it.
  lists XY & "/OC/On BDC (C) Tj EMC (D) Tj EMC", "C=xy D=xy"
  lists "/OC/On BDC " & XY & "(C) Tj EMC (D) Tj EMC", "C=xy D"

block ends:
  lists XY & "(CD) Tj", "CD=xy"
  lists "EMC " & XY & "(CD) Tj EMC EMC (EF) Tj", "CD=xy EF", "2 damaged operators"
  lists XY & "/Letters Do EMC (EF) Tj", "CD=xy EF"
  # A mark that a form leaves open ends with it.
  lists "/Mark Do (EF) Tj", "CD=xy EF"
  # What a mark leaves open does not go on in the looks of annotations or in a mask.
  let looks = drawnPage(
    XY & "(CD) Tj",
    page =
      "/Annots[<</Subtype/Stamp/Rect[0 0 100 100]/AP<</N 10 0 R>>>>" &
      "<</Subtype/Stamp/Rect[0 0 100 100]/AP<</N 11 0 R>>>>]",
  )
  doAssert looks.list.runTexts == "CD=xy CD CD=xy", looks.list.runTexts
  lists XY & "/Soft gs (CD) Tj EMC", "M CD=xy"

block named:
  lists "/Span/Direct BDC (CD) Tj EMC", "CD=xy"
  lists "/Span/TextRef BDC (CD) Tj EMC", "CD=xy"
  for none in ["None", "Null", "NoDict", "Nope"]:
    lists "/Span/" & none & " BDC (CD) Tj EMC", "CD", stored = 0
  # The characters are there once.
  let l = drawnPage("/Span/Ref BDC (C) Tj EMC ".repeat(3)).list
  doAssert l.runTexts == "C=xy C=xy C=xy"
  doAssert l.actuals == newSeqWith(3, ActualText(first: 0, len: 2))

block faulty:
  lists "/Span/Number BDC (CD) Tj EMC ".repeat(2), "CD CD", "2 damaged operators"
  lists "/Span/Broken BDC (CD) Tj EMC ".repeat(2),
    "CD=A\uFFFD CD=A\uFFFD", "2 damaged operators"
  for value in ["5", "/xy", "[(xy)]", "<</A(xy)>>", "true"]:
    lists "/Span<</ActualText " & value & ">>BDC (CD) Tj EMC",
      "CD", "1 damaged operators"
  lists "/Span<</ActualText null>>BDC (CD) Tj EMC", "CD"
  lists "/Span 5 BDC (CD) Tj EMC", "CD"

block textStrings:
  for (text, expected) in {
    "(a\\)\\142)": "a)b",
    "<78 7>": "xp",
    "<FEFF00AD>": "\u00AD",
    "<FEFF05D0D83DDE00>": "\u05D0\u{1F600}",
    "(\xEF\xBB\xBF\xC3\xA9)": "é",
    "(\x93)": "\uFB01",
  }:
    lists "/Span<</ActualText " & text & ">>BDC (CD) Tj EMC", "CD=" & expected
  # A lone half of a pair, and a byte too many.
  for (text, expected) in {"<FEFF0041D800>": "A\uFFFD", "<FEFF004100>": "A\uFFFD"}:
    lists "/Span<</ActualText " & text & ">>BDC (CD) Tj EMC",
      "CD=" & expected, "1 damaged operators"

block limits:
  limited "maxStringBytes":
    # Longer than each string in the objects of the file.
    discard drawnPage(
      "/Span<</ActualText(twenty-one characters)>>BDC EMC",
      PdfLimits(maxStringBytes: 20),
    )
  # The list holds a text once for all marks that name it.
  let
    long = "/Span<</ActualText(" & "a".repeat(600) & ")>>BDC (C) Tj EMC "
    small = PdfLimits(maxPoolLen: 1000)
  doAssert drawnPage(long, small).list.actuals.len == 1
  limited "maxPoolLen":
    discard drawnPage(long & long, small)

block manyMarks:
  let l = drawnPage((XY & "(C) Tj EMC ").repeat(20_000)).list
  doAssert l.actuals.len == 20_000 and l.runs[^1].actual == 19_999
