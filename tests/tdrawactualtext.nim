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
## emptyAndBlank: an empty text, and one of blanks
## overNothing: a mark without letters
## severalLines: another line, a gap of an em behind and before the letters
## turnedAndVertical: another angle
## unseenLetters, whatIsNoted: one letter that is seen, or painted, is enough
## looksOnce: a long text that is looked at once

import std/[assertions, os, osproc, sequtils, strutils]
import nimPDFio/[geometry, limits, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[build, find, interpret, list, words]
import nimPDFio/fonts/codes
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

# The words. What pdftotext 22.12.0 gives stands beside each case that it reads otherwise.

proc read(content: string, rules = TextRules(), page = EmptyBox): PageText =
  ## With the layer /On shown and /Off hidden.
  let l = drawnPage(content).list
  l.pageText(l.shown([true, false]), rules, page)

func counted(page: PageText, kind: TextNoteKind): int =
  for note in page.notes:
    if note.kind == kind:
      result += note.count

proc gives(content, expected: string, twice = 0) =
  ## Checks the text and, by position, that it has the same words.
  let page = content.read
  doAssert page.text == expected, escape(page.text) & " from " & content
  doAssert page.counted(tnTwice) == twice, $page.notes & " from " & content
  doAssert content.read(TextRules(order: toPosition)).words.len == page.words.len

func at(x, y: float, shown: string): string =
  "1 0 0 1 " & $x & " " & $y & " Tm " & shown & " Tj "

proc spans(page: PageText, word: int, start, stop: float) =
  ## Checks where a word on an upright line starts and stops.
  let quad = page.words[word].quad
  doAssert abs(quad[0].x - start) < 1e-3 and abs(quad[1].x - stop) < 1e-3, $quad

block inPlaceOfLetters:
  let whole = "/Span<</ActualText(REPLACED)>>BDC (AB CD) Tj EMC".read
  doAssert whole.text == "REPLACED" and whole.words.len == 1
  whole.spans(0, 20, 50)
  let part = ("(AB) Tj " & XY & "(CD) Tj EMC (EF) Tj").read
  doAssert part.text == "ABxyEF" and part.words.len == 1
  part.spans(0, 20, 56)
  gives "(AB ) Tj " & XY & "(CD) Tj EMC ( EF) Tj", "AB xy EF"
  gives "(AB) Tj " & XY & "(C) Tj (D) Tj EMC (EF) Tj", "ABxyEF"
  # Two marks with one text, which is there twice.
  gives XY & "(C) Tj EMC " & XY & "(D) Tj EMC", "xyxy"
  gives "/Span/Ref BDC (C) Tj EMC ".repeat(2), "xyxy" # pdftotext reads no names: CD
  # A blank in the text parts no words, as in the text of a code.
  gives "/Span<</ActualText(x y )>>BDC (C) Tj EMC (EF) Tj", "x y EF"
  # Blanks among the letters belong to them.
  gives "(AB) Tj " & XY & "( C) Tj EMC (EF) Tj", "ABxyEF"
  gives "(AB) Tj " & XY & "( ) Tj EMC (EF) Tj", "ABxyEF"

block emptyAndBlank:
  # The letters go, and the gap that they leave stays.
  gives "(AB) Tj /Span<</ActualText()>>BDC (-) Tj EMC (EF) Tj", "AB EF"
  gives "(AB) Tj /Span<</ActualText()>>BDC (CD) Tj EMC (EF) Tj", "AB\tEF" # AB||EF
  gives "/Span<</ActualText()>>BDC (CD) Tj EMC", ""
  let blank = "(AB) Tj /Span<</ActualText( )>>BDC (-) Tj EMC (EF) Tj".read
  doAssert blank.text == "AB EF" and blank.words.len == 2
  gives "(AB) Tj /Span<</ActualText( )>>BDC (CD) Tj EMC (EF) Tj", "AB EF"

block overNothing:
  gives "(AB) Tj " & XY & "EMC (EF) Tj", "ABEF"
  gives "(AB) Tj " & XY & "12 0 Td EMC (EF) Tj", "ABEF"
  gives "(AB) Tj ET " & XY & "0 0 5 5 re f EMC BT /C 10 Tf 32 50 Td (EF) Tj", "ABEF"

  # A run without glyphs, as only a list that is made by hand can have.
  var b = initDrawBuilder(Box(x1: 100, y1: 100))
  let empty = GlyphRun(font: b.addFont(DrawFont()), actual: b.addActual("xy"))
  b.addItem(DrawItem(kind: dkGlyphs, data: b.addGlyphRun([], empty)))
  doAssert b.finish().pageText([true]).text == ""

block marksInMarks:
  const Outer = "/Span<</ActualText(OUTER)>>BDC "
  gives Outer & XY & "(CD) Tj EMC EMC", "OUTER" # xy
  gives Outer & "(qq) Tj " & XY & "(CD) Tj EMC (rr) Tj EMC", "OUTER" # xyrr
  gives Outer & "/P BMC (CD) Tj EMC (rr) Tj EMC (EF) Tj", "OUTEREF"

block oddEnds:
  gives "(AB) Tj " & XY & "(CD) Tj", "ABxy" # AB
  gives "(AB) Tj EMC " & XY & "(CD) Tj EMC EMC (EF) Tj", "ABxyEF"
  gives "(AB) Tj " & XY & "/Letters Do EMC 24 0 Td (EF) Tj", "ABxyEF"
  gives "(AB) Tj /Mark Do 24 0 Td (EF) Tj", "ABxyEF"

block oddTexts:
  for name in ["Ref", "Direct", "TextRef"]:
    gives "(AB) Tj /Span/" & name & " BDC (CD) Tj EMC (EF) Tj", "ABxyEF" # ABCDEF
  for list in ["/Nope", "/Number", "<</ActualText 5>>"]:
    gives "(AB) Tj /Span" & list & " BDC (CD) Tj EMC (EF) Tj", "ABCDEF"
  gives "(AB) Tj /Span/Broken BDC (CD) Tj EMC (EF) Tj", "ABA\uFFFDEF"
  # A hyphen that is only there because the line ends. The search passes over it.
  let parted =
    ("(exam) Tj /Span<</ActualText<FEFF00AD>>>BDC (-) Tj EMC 0 -12 Td (ple) Tj").read
  doAssert parted.text == "exam\u00AD\nple"
  doAssert parted.findText("example").len == 1

block severalLines:
  # The text stands where the letters of the first line do, and the others go.
  let page = ("(AB) Tj " & XY & "(exam-) Tj 0 -12 Td (ple) Tj EMC (EF) Tj").read
  doAssert page.text == "ABxy\nEF", escape(page.text)
  page.spans(0, 20, 62)
  page.spans(1, 38, 50)
  # Two columns, and the letters of two on one baseline.
  let columns =
    (XY & "(ab) Tj 0 -12 Td (cd) Tj 100 12 Td (ef) Tj 0 -12 Td (gh) Tj EMC").read
  doAssert columns.text == "xy"
  columns.spans(0, 20, 32)
  gives "(L) Tj " & XY & "(ab) Tj 100 0 Td (ef) Tj EMC (R) Tj", "Lxy\tR" # LREPLACED
  let apart = (XY & at(60, 50, "(D)") & at(20, 50, "(C)") & "EMC").read
  doAssert apart.text == "xy"
  apart.spans(0, 60, 66)
  # Letters painted from right to left, and back on the line after a raised one.
  gives at(20, 50, "(B)") & XY & at(32, 50, "(D)") & at(26, 50, "(C)") & "EMC " &
    at(38, 50, "(E)"), "BxyE"
  gives at(20, 50, "(B)") & XY & at(26, 50, "(C)") & at(28, 60, "(2)") &
    at(32, 50, "(D)") & "EMC " & at(38, 50, "(E)"), "BxyE"

block turnedAndVertical:
  let page = ("0 1 -1 0 50 20 Tm (AB) Tj " & XY & "(CD) Tj EMC (EF) Tj").read
  doAssert page.text == "ABxyEF" and page.lines[0].angle == 90
  # A text over two angles stands with its first letters.
  gives "(AB) Tj " & XY & "(C) Tj 0 1 -1 0 90 20 Tm (D) Tj EMC (E) Tj", "ABxy\n\nE"
  # Also when the pen of the other angle is where the line goes on, measured along itself.
  let crossing = (XY & "(C) Tj 0 1 -1 0 -50 26 Tm (D) Tj EMC").read
  doAssert crossing.text == "xy"
  crossing.spans(0, 20, 26)
  # In vertical writing each letter is a line, and so is the text, in the first one's place.
  let down = ("/V 10 Tf " & XY & "<00010001> Tj EMC <0001> Tj").read
  doAssert down.lines.len == 2 and down.text == "xy\n\na", escape(down.text) # xya
  doAssert down.counted(tnVertical) == 2

block hiddenLetters:
  gives "(AB) Tj /OC/Off BDC " & XY & "(CD) Tj EMC EMC (EF) Tj", "AB\tEF" # AB||EF
  # What shows of the mark has the whole text.
  gives "(AB) Tj " & XY & "/OC/Off BDC (C) Tj EMC (D) Tj EMC (EF) Tj", "AB xyEF"
  gives "(AB) Tj " & XY & "/OC/Off BDC (CD) Tj EMC EMC (EF) Tj", "AB\tEF"

block printedTwice:
  const Word = "(AB) Tj " & XY & "(CD) Tj EMC (EF) Tj "
  const Twice = Word & "1 0 0 1 20.3 50 Tm " & Word
  gives Twice, "ABxyEF", twice = 5
  doAssert Twice.read(TextRules(keepTwice: true)).text == "ABxyEF\tABxyEF"
  # Nothing is lost in doubt: other texts over one word, or none over one of them.
  gives Word & at(20.3, 50, "(AB)") & "/Span<</ActualText(xz)>>BDC (CD) Tj EMC (EF) Tj",
    "ABxyEF\tABxzEF"
  gives Word & at(20.3, 50, "(ABCDEF)"), "ABxyEF\tABCDEF"
  # A thin letter over itself, as `isAgain` finds it.
  gives XY & "(C) Tj EMC " & at(20.3, 50, "") & XY & "(C) Tj EMC", "xy", twice = 1

block unseenLetters:
  const Sheet = Box(x1: 100, y1: 100)
  let off = at(120, 50, "(AB)") & XY & "(CD) Tj EMC "
  doAssert off.read(page = Sheet).text == ""
  doAssert off.read(page = Sheet).counted(tnUnseen) == 1
  doAssert off.read(TextRules(keepUnseen: true), Sheet).text == "ABxy"
  # One letter of the mark on the page is enough, whichever, and one on the next line.
  doAssert (at(96, 50, "") & XY & "(CD) Tj EMC").read(page = Sheet).text == "xy"
  doAssert (at(-8, 50, "") & XY & "(CD) Tj EMC").read(page = Sheet).text == "xy"
  doAssert (at(20, 105, "") & XY & "(C) Tj 0 -12 Td (D) Tj EMC").read(page = Sheet).text ==
    "xy"

block whatIsNoted:
  # The letters behind the text are not counted: /V has no text for 2.
  doAssert ("/V 10 Tf " & XY & "<0002> Tj EMC").read.counted(tnNoText) == 0
  let unpainted = XY & "3 Tr (C) Tj 0 Tr (D) Tj EMC"
  doAssert not unpainted.read.words[0].unpainted
  doAssert not (XY & "(C) Tj 3 Tr (D) Tj EMC").read.words[0].unpainted
  doAssert (XY & "3 Tr (CD) Tj EMC").read.words[0].unpainted

# Long texts and many marks

proc named(text: string, uses, runs: int): DrawList =
  ## So many marks that name one text, each over so many letters.
  var b = initDrawBuilder(Box(x1: 100, y1: 100))
  let font = b.addFont(DrawFont())
  discard
    b.addGlyphInfo(GlyphInfo(facts: SimpleCode(text: CodeText(text: "a"), width: 0.5)))
  for use in 0 ..< uses:
    let actual =
      if use == 0:
        b.addActual(text)
      else:
        b.repeatActual(0)
    for i in 0 ..< runs:
      let run = b.addGlyphRun(
        [Glyph(x: 5 * i.float32, y: -20 * use.float32)],
        GlyphRun(font: font, m: [10, 0, 0, 10], actual: actual),
      )
      b.addItem(DrawItem(kind: dkGlyphs, data: run))
  b.finish()

block longText:
  # On many runs it is given once.
  const Mega = 1_000_000
  let l = named("a".repeat(Mega), uses = 1, runs = 100_000)
  doAssert l.pageText([true]).text.len == Mega
  limited "maxTextBytes":
    discard l.pageText([true], limits = PdfLimits(maxTextBytes: Mega - 1))
  # Each use counts.
  let thrice = named("abcd", uses = 3, runs = 2)
  doAssert thrice.pageText([true]).text == "abcd\n\nabcd\n\nabcd"
  limited "maxTextBytes":
    discard thrice.pageText([true], limits = PdfLimits(maxTextBytes: 11))

block looksOnce:
  # A long text is looked at once, however many marks name it. `stop` is asked every 256
  # characters of it, here ten times.
  proc asks(l: DrawList): int =
    var count = 0
    let ask = proc(): bool =
      inc count
    discard l.pageText([true], stop = ask)
    result = count

  let blank = " ".repeat(2560)
  doAssert named(blank, uses = 50, runs = 1).asks ==
    named(blank, uses = 1, runs = 1).asks
  doAssert named(blank, uses = 1, runs = 1).asks ==
    named(" ", uses = 1, runs = 1).asks + 10

block sameAsPdftotext:
  # The rows that both read alike.
  let tool = findExe("pdftotext")
  if tool.len == 0 or "Poppler" notin execCmdEx(quoteShellCommand([tool, "-v"])).output:
    when defined(linux):
      doAssert not existsEnv("CI"), "Poppler's pdftotext is absent on Linux CI"
    echo "Skipping Poppler's pdftotext (absent)"
  else:
    let path = getTempDir() / "tdrawactualtext-" & $getCurrentProcessId() & ".pdf"
    defer:
      removeFile(path)
    for content in [
      "/Span<</ActualText(REPLACED)>>BDC (AB CD) Tj EMC",
      "(AB) Tj " & XY & "(CD) Tj EMC (EF) Tj",
      "(AB ) Tj " & XY & "(CD) Tj EMC ( EF) Tj",
      "(AB) Tj /Span<</ActualText()>>BDC (-) Tj EMC (EF) Tj",
      "(AB) Tj " & XY & "( C) Tj EMC (EF) Tj",
      "(AB) Tj " & XY & "EMC (EF) Tj",
      "(AB) Tj /P<</ActualText(xy)>>BDC (CD) Tj EMC (EF) Tj",
      XY & "(C) Tj EMC " & XY & "(D) Tj EMC",
    ]:
      writeFile(
        path, pageFile(["BT /C 10 Tf 20 50 Td " & content & " ET"], Resources, More)
      )
      let (output, status) =
        execCmdEx(quoteShellCommand([tool, "-q", "-enc", "UTF-8", path, "-"]))
      doAssert status == 0 and output.strip == content.read.text,
        escape(output) & " from " & content
