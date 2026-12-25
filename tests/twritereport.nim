## Without report.nim these checks did not compile. Removing page-fit checks
## changed exactBottom, keepHeading, lastHeading, and longParagraph. Allowing
## one-line fragments broke widowsAndOrphans. Removing the suffix check lost
## lines in longParagraph. Moving an open page broke the scope checks, and
## moving a page before resource lookup lost it in rejectedHandResources.
## Without block context lateWideWord received only the layout error.
##
## Drawing a waiting heading before `need` or `space` starts a page left it alone at the
## foot in needKeepsHeading, needWithThreeHeadings, spaceKeepsHeading and
## spaceBetweenHeadings. Carrying a space over a page break moved the text in spaceInBreak.
## One margin and one gap for all failed marginsOfThePage, lettersInALine,
## marginsOfTheCaller and roomAroundHeadings. Counting the room below a heading that
## nothing follows, or leaving out the room above one, failed roomAboveCounts. Drawing
## before an open scope was refused changed the pages of refusedBehindHeadings, and by
## hand drew a heading into the block in refusedByHandBehindHeadings.
##
## Without the export of `some`, `none` and `Option`, marginsWithTheReportImportsAlone
## did not compile. One message for all margins failed smallPage.

import nimPDFio
static:
  doAssert not declared(initReport)

import nimPDFio/write/report

# Before any other import: these two alone let a caller write a margin.
block marginsWithTheReportImportsAlone:
  let unset: Option[float64] = none(float64)
  let theme = ReportTheme(left: some(36.0), right: unset)
  doAssert initReport(PageA6, theme = theme).left == 36
  static:
    doAssert not declared(isSome)

import std/[assertions, options, sequtils, strutils]
import nimPDFio/draw/scan

type Shown = object
  text, font: string
  x, y, size: float64

proc shown(pdf: string): seq[seq[Shown]] =
  var reader = openPdf(pdf)
  result = @[]
  let pages = reader.readPages()
  for i in 0 ..< pages.pageCount:
    let page = reader.page(pages, i)
    var scan: ContentScanner
    for stream in page.contents:
      scan.addStream(reader.decoded(stream))
    var line: Shown
    var bytes: seq[byte]
    var marks: seq[Shown]
    var oper = scan.nextOperator()
    while oper != NoOperator:
      case oper
      of op"Tf":
        doAssert scan.readName(2, line.font)
        line.size = scan.number(1)
      of op"Td":
        line.x = scan.number(2)
        line.y = scan.number(1)
      of op"Tj":
        doAssert scan.readString(1, bytes)
        line.text = newStringOfCap(bytes.len)
        for b in bytes:
          line.text.add char(b)
        marks.add line
      else:
        discard
      oper = scan.nextOperator()
    result.add marks

proc texts(page: seq[Shown]): seq[string] =
  page.mapIt(it.text)

proc near(a, b: float64): bool =
  abs(a - b) < 0.00001

proc small(height: float64): Report =
  let theme = ReportTheme(
    left: some(10.0),
    right: some(10.0),
    top: some(5.0),
    bottom: some(5.0),
    headingAbove: [0.0, 0, 0],
    headingBelow: [0.0, 0, 0],
    paragraphGap: 0,
  )
  initReport(PageSize(width: 140, height: height + 10), theme = theme, footer = "")

template refused(message: string, body: untyped) =
  var raised = false
  try:
    body
  except PdfValueError as error:
    raised = true
    doAssert message in error.msg, error.msg
  doAssert raised, "expected " & message

block noBlocks:
  var r = initReport(PageA4, footer = "")
  refused("document has no pages"):
    r.finish()
  r.paragraph("After the refusal.")
  r.finish()
  doAssert r.take().shown[0].texts == @["After the refusal."]

block emptyBlocks:
  var r = initReport(PageLetter, footer = "")
  let top = r.y
  r.paragraph()
  r.paragraph("", bold(""), italic(""))
  r.heading("")
  doAssert r.y == top
  refused("document has no pages"):
    r.finish()

block styleAndPlace:
  let ink = rgb(0.1, 0.2, 0.3)
  let theme = ReportTheme(
    left: some(21.0),
    right: some(18.0),
    top: some(24.0),
    bottom: some(30.0),
    bodySize: 12,
    lineGap: 7,
    headingSizes: [22.0, 15, 13],
    bodyColor: ink,
    headingColor: ink,
    bodyFont: TextFont(fromFile: false, standard: sfTimesRoman),
  )
  var r = initReport(PageLetter, title = "Invoice 417", theme = theme, footer = "")
  doAssert r.left == 21 and r.right == PageLetter.width - 18 and r.bottom == 30
  r.heading("Invoice 417")
  r.paragraph(
    "Please pay ",
    bold("within "),
    italic("30 days"),
    textRun(".", sfCourier, 10, grey(0.4)),
    "\nNext line.",
  )
  r.heading("Terms", level = 2)
  r.heading("Delivery", level = 3)
  let ops = r.content.bytes
  doAssert "0.1 0.2 0.3 rg" in ops and "0.4 g" in ops
  r.finish()
  let page = r.take().shown[0]
  doAssert page.texts ==
    @[
      "Invoice 417", "Please pay ", "within ", "30 days", ".", "Next line.", "Terms",
      "Delivery",
    ]
  doAssert page.mapIt(it.size) == @[22.0, 12, 12, 12, 10, 12, 15, 13]
  doAssert page[1].font == $sfTimesRoman
  doAssert page[2].font == $sfHelveticaBold
  doAssert page[3].font == $sfHelveticaOblique
  doAssert page[4].font == $sfCourier
  doAssert page[0].x == 21 and page[0].y == PageLetter.height - 24 - 22
  doAssert near(page[1].y - page[5].y, 19)
  doAssert near(page[1].x, 21)
  doAssert near(page[2].x, 21 + sfTimesRoman.textWidth(12, "Please pay "))

block keepHeading:
  var r = small(60)
  r.paragraph("Before")
  r.heading("Heading", level = 3)
  r.space(0)
  r.paragraph("First\nSecond\nThird")
  r.finish()
  let pages = r.take().shown
  doAssert pages.mapIt(it.texts) ==
    @[@["Before"], @["Heading", "First", "Second"], @["Third"]]

block lastHeading:
  var r = small(45)
  r.paragraph("Before\nHere")
  r.heading("Last")
  doAssert near(r.y, 23)
  r.finish()
  doAssert r.take().shown.mapIt(it.texts) == @[@["Before", "Here"], @["Last"]]

block widowsAndOrphans:
  var r = small(45)
  r.paragraph("First\nSecond")
  r.paragraph("A\nB\nC\nD")
  r.finish()
  doAssert r.take().shown.mapIt(it.texts) ==
    @[@["First", "Second"], @["A", "B"], @["C", "D"]]

block exactBottom:
  var r = small(45 - 1e-8)
  r.paragraph("A\nB\nC")
  doAssert near(r.y, r.bottom)
  r.newPage()
  r.finish()
  doAssert r.take().shown.mapIt(it.texts) == @[@["A", "B", "C"]]

block longParagraph:
  var r = small(60)
  var labels: seq[string]
  for i in 1 .. 53:
    labels.add "Line " & $i
  r.paragraph(labels.join("\n"))
  r.finish()
  let pages = r.take().shown
  doAssert pages.len > 3
  var actual: seq[string]
  for page in pages:
    doAssert page.len in 2 .. 4
    actual.add page.texts
  doAssert actual == labels

block lateWideWord:
  var r = small(62)
  r.paragraph("Before")
  r.heading("Pending", level = 3)
  var pdf = r.take()
  let y = r.y
  let input = "A\nB\nC\nD\nE\n" & repeat('W', 100)
  refused("block 3"):
    r.paragraph(input)
  refused("points, the line has 120"):
    r.paragraph(input)
  doAssert r.y == y and r.take() == ""
  r.paragraph("Retry\nWorked")
  r.finish()
  pdf.add r.take()
  doAssert pdf.shown.mapIt(it.texts) == @[@["Before", "Pending", "Retry", "Worked"]]

block smallPage:
  # A6 is 297.64 by 419.53 points; the right margin is the default 28.
  refused("leave no room for text on the page: width -30."):
    discard initReport(PageA6, theme = ReportTheme(left: some(300.0)))
  refused("body line"):
    discard small(14)
  refused("width -6.0, height 296.33"):
    discard initReport(PageSize(width: 50, height: 380))
  for (theme, message) in [
    (ReportTheme(left: some(-1.0)), "margin left outside 0..1e12 points: -1.0"),
    (ReportTheme(right: some(NaN)), "margin right outside 0..1e12 points: nan"),
    (ReportTheme(top: some(Inf)), "margin top outside 0..1e12 points: inf"),
    (ReportTheme(bottom: some(2e12)), "margin bottom outside 0..1e12 points: 2"),
  ]:
    refused(message):
      discard initReport(PageA6, theme = theme)
  refused("report page width outside"):
    discard initReport(PageSize(width: 1e13, height: 500))

block unfinishedSaved:
  var r = small(45)
  r.content.saved:
    r.paragraph("Earlier")
    refused("saved block is still open"):
      r.paragraph("A\nB\nC\nD")
    refused("saved block is still open"):
      r.newPage()
    refused("saved block is still open"):
      r.finish()
    doAssert r.y == 35
  r.finish()
  doAssert r.take().shown[0].texts == @["Earlier"]

block unfinishedLayer:
  var r = small(45)
  let group = r.document.addLayer("Notes")
  r.content.layer(group):
    r.paragraph("Inside")
    refused("layer block is still open"):
      r.need(31)
  r.paragraph("Outside")
  r.finish()
  doAssert r.take().shown[0].texts == @["Inside", "Outside"]

block manualDrawing:
  let theme = ReportTheme(
    left: some(10.0),
    right: some(10.0),
    top: some(5.0),
    bottom: some(30.0),
    headingAbove: [0.0, 0, 0],
    headingBelow: [0.0, 0, 0],
    paragraphGap: 0,
  )
  var r = initReport(PageSize(width: 140, height: 95), theme = theme, footer = "")
  r.heading("Heading", level = 3)
  r.content.text(r.left, r.y - 10, sfHelvetica, 10, "By hand")
  r.moveTo(r.y - 10)
  r.space(5)
  r.paragraph("After hand drawing")
  r.moveTo(r.bottom - 1)
  r.content.text(r.left, r.y, sfHelvetica, 8, "Below margin")
  r.paragraph("Next page")
  r.need(46)
  r.paragraph("After need")
  r.finish()
  let pages = r.take().shown
  doAssert pages.mapIt(it.texts) ==
    @[
      @["Heading", "By hand", "After hand drawing", "Below margin"],
      @["Next page"],
      @["After need"],
    ]
  doAssert pages[0][3].y == 29
  doAssert near(pages[0][1].y - pages[0][2].y, 16)

block streaming:
  var r = small(30)
  var pdf = r.take()
  var largest = 0
  for i in 1 .. 1000:
    r.paragraph("Page " & $i & "\nLast line")
    let chunk = r.take()
    doAssert (chunk.len > 0) == (i > 1)
    largest = max(largest, chunk.len)
    pdf.add chunk
    doAssert r.take() == ""
  r.finish()
  pdf.add r.take()
  doAssert largest < 8000
  let pages = pdf.shown
  doAssert pages.len == 1000
  for i, page in pages:
    doAssert page.texts == @["Page " & $(i + 1), "Last line"]

block unevenLines:
  var r = small(50)
  r.paragraph("A\nB\nC\n", textRun("D\nE", sfHelvetica, 26), "\nF")
  r.finish()
  doAssert r.take().shown.mapIt(it.texts) == @[@["A", "B"], @["C", "D"], @["E", "F"]]

block invalidDimensions:
  refused("block spacing"):
    discard initReport(PageA6, theme = ReportTheme(paragraphGap: -1))
  refused("block spacing"):
    discard initReport(PageA6, theme = ReportTheme(headingAbove: [18.0, -1, 8]))
  refused("block spacing"):
    discard initReport(PageA6, theme = ReportTheme(headingBelow: [10.0, 6, -1]))
  refused("line gap"):
    discard initReport(PageA6, theme = ReportTheme(lineGap: -1))
  var r = small(30)
  refused("outside ±1e12"):
    r.moveTo(Inf)
  refused("report needs 31"):
    r.space(31)
  refused("report needs -1"):
    r.need(-1)
  refused("block 1 heading needs"):
    r.heading("A\nB")
  refused("block 1 cannot fit"):
    r.paragraph(textRun("A", sfHelvetica, 31))
  r.paragraph("Good")
  r.finish()
  doAssert r.take().shown[0].texts == @["Good"]

block headingInsideScope:
  var r = small(45)
  r.paragraph("A\nB")
  r.content.saved:
    refused("saved block is still open"):
      r.heading("Heading")
  r.heading("Heading")
  r.finish()
  doAssert r.take().shown.mapIt(it.texts) == @[@["A", "B"], @["Heading"]]

proc attemptBreak(r: var Report, page: var Content, endPage: bool) =
  page.saved:
    r.heading("Heading", level = 3)
    refused("saved block is still open"):
      if endPage:
        r.newPage()
      else:
        r.need(40)

block retryWithPendingHeading:
  for endPage in [false, true]:
    var r = small(60)
    r.paragraph("Before")
    r.attemptBreak(r.content, endPage)
    r.paragraph("First\nSecond\nThird")
    r.finish()
    doAssert r.take().shown.mapIt(it.texts) ==
      @[@["Before"], @["Heading", "First", "Second"], @["Third"]]

when compileOption("assertions"):
  block finished:
    var r = small(30)
    r.paragraph("Good")
    r.finish()
    doAssertRaises AssertionDefect:
      r.paragraph("After finish")

block consecutiveHeadings:
  var r = small(80)
  r.paragraph("Before\nHere")
  r.heading("Major", level = 3)
  r.heading("Minor", level = 3)
  r.paragraph("First\nSecond")
  r.finish()
  doAssert r.take().shown.mapIt(it.texts) ==
    @[@["Before", "Here"], @["Major", "Minor", "First", "Second"]]

block separateHeadings:
  var r = small(50)
  r.heading("Major", level = 3)
  r.heading("Minor", level = 3)
  r.paragraph("First\nSecond")
  r.finish()
  doAssert r.take().shown.mapIt(it.texts) == @[
    @["Major"], @["Minor", "First", "Second"]
  ]

block manyHeadings:
  var r = small(40)
  r.heading("Major", level = 3)
  r.heading("Minor", level = 3)
  r.heading("Last", level = 3)
  r.finish()
  doAssert r.take().shown.mapIt(it.texts) == @[@["Major", "Minor"], @["Last"]]

block scopeBelowMargin:
  var r = small(60)
  r.moveTo(0)
  r.content.saved:
    r.moveTo(45)
    r.paragraph("Back inside")
  r.finish()
  doAssert r.take().shown[0].texts == @["Back inside"]

block rejectedHandResources:
  var other = initPdfDocument()
  let group = other.addLayer("Foreign")
  let pixel = other.addImage(1, 1, 3, "\0\0\0")
  for useImage in [false, true]:
    var r = small(60)
    r.paragraph("Retain this page.")
    if useImage:
      r.content.image(pixel, 10, 10, 1, 1)
    else:
      r.content.layer(group):
        r.content.text(10, 10, sfHelvetica, 8, "In the other document")
    let before = r.content.bytes
    let y = r.y
    discard r.take()
    refused("that is not in this document"):
      r.newPage()
    doAssert r.content.bytes == before and r.y == y and r.take() == ""

proc byHand(r: var Report, text: string) =
  r.content.text(r.left, r.y - 11, sfHelvetica, 11, text)
  r.moveTo(r.y - 15)

proc finished(r: var Report): seq[seq[string]] =
  r.finish()
  result = r.take().shown.mapIt(it.texts)

block needKeepsHeading:
  for (height, pages) in [
    (28.0, @[@["Before", "Heading", "Drawing"]]),
    (29.0, @[@["Before"], @["Heading", "Drawing"]]),
    (43.0, @[@["Before"], @["Heading", "Drawing"]]),
  ]:
    var r = small(60)
    r.paragraph("Before")
    r.heading("Heading", level = 3)
    r.need(height)
    doAssert r.y - r.bottom >= height
    r.byHand("Drawing")
    doAssert r.finished == pages, $height

block needWithThreeHeadings:
  for (pageHeight, pages) in [
    (80.0, @[@["Before"], @["Major", "Minor", "Least", "Drawing"]]),
    (60.0, @[@["Before", "Major"], @["Minor", "Least", "Drawing"]]),
  ]:
    var r = small(pageHeight)
    r.paragraph("Before")
    for text in ["Major", "Minor", "Least"]:
      r.heading(text, level = 3)
    r.need(20)
    r.byHand("Drawing")
    doAssert r.finished == pages, $pageHeight

block tooHighBelowHeading:
  var r = small(60)
  r.paragraph("Before")
  r.heading("Heading", level = 3)
  let y = r.y
  refused("report needs 61.0 points, a page has 60.0"):
    r.need(61)
  refused("report needs 67.0 points for 50.0 and the heading above, a page has 60.0"):
    r.need(50)
  refused("report needs 67.0 points for 50.0 and the heading above, a page has 60.0"):
    r.space(50)
  r.space(20)
  refused("report needs 62.0 points for 25.0 and the heading above, a page has 60.0"):
    r.space(25)
  refused("block 4 cannot fit"):
    r.paragraph("First\nSecond")
  doAssert r.y == y - 20
  r.paragraph("After")
  doAssert r.finished == @[@["Before"], @["Heading", "After"]]

block spaceKeepsHeading:
  var r = small(70)
  r.paragraph("Before")
  r.heading("Heading", level = 3)
  r.space(3)
  r.space(6)
  r.paragraph("First\nSecond") # Only the spaces do not fit on the first page.
  r.finish()
  let pages = r.take().shown
  doAssert pages.mapIt(it.texts) == @[@["Before"], @["Heading", "First", "Second"]]
  doAssert near(pages[1][0].y - pages[1][1].y, 4 + 9 + 11)

block spaceBetweenHeadings:
  var r = small(70)
  r.paragraph("Before\nHere")
  r.heading("Major", level = 3)
  r.space(5)
  r.heading("Minor", level = 3)
  r.paragraph("After")
  doAssert r.finished == @[@["Before", "Here"], @["Major", "Minor", "After"]]

block handBelowHeadingAndSpace:
  for useMove in [false, true]:
    var r = small(60)
    r.paragraph("Before\nHere")
    r.heading("Heading", level = 3)
    r.space(20)
    let y = r.y
    doAssert near(y, r.bottom + 60 - 17 - 20)
    if useMove:
      r.moveTo(y)
    else:
      discard r.content
    doAssert r.y == y
    r.byHand("Drawing")
    doAssert r.finished == @[@["Before", "Here"], @["Heading", "Drawing"]]

block spaceInBreak:
  var r = small(45)
  r.paragraph("A\nB")
  r.space(16)
  doAssert r.y == r.bottom + 45
  r.space(4) # The same break takes this one too.
  doAssert r.y == r.bottom + 45
  r.paragraph("C")
  r.space(4)
  doAssert r.y == r.bottom + 26
  r.finish()
  let pages = r.take().shown
  doAssert pages.mapIt(it.texts) == @[@["A", "B"], @["C"]]
  doAssert pages[0][0].y == pages[1][0].y

block spaceAtTop:
  for start in 0 .. 3:
    var r = small(45)
    r.paragraph("A\nB")
    if start > 0:
      r.space(16)
    case start
    of 0, 1:
      r.newPage()
    of 2:
      r.content.text(r.left, r.y - 11, sfHelvetica, 11, "By hand")
    else:
      r.moveTo(r.y)
    r.space(4)
    doAssert r.y == r.bottom + 41, $start

block marginsOfThePage:
  for (size, left, top, bottom) in [
    (PageA4, 85.0, 842.0 / 12, 842.0 / 12 + 10),
    (PageLetter, 93.5, 66.0, 76.0),
    (PageA6, 28.0, 420.0 / 12, 52.0),
    (PageSize(width: 100, height: 100), 28.0, 28.0, 52.0),
  ]:
    var r = initReport(size, footer = "")
    doAssert abs(r.left - left) < 0.5 and abs(size.width - r.right - left) < 0.5, $size
    doAssert abs(size.height - r.y - top) < 0.5 and abs(r.bottom - bottom) < 0.5, $size
    r.paragraph("Short")
    doAssert r.finished == @[@["Short"]]
  refused("body line needs 15.0 points, the page has 14.0"):
    discard initReport(PageSize(width: 100, height: 94))

block lettersInALine:
  let sentence = "The river rose twice in May and fell again before the summer began. "
  for size in [PageA4, PageLetter]:
    var r = initReport(size, footer = "")
    r.paragraph(sentence.repeat(6))
    let lines = r.finished[0]
    doAssert lines.len > 3
    for line in lines[0 .. ^2]:
      doAssert line.len in 60 .. 90, $line.len

block marginsOfTheCaller:
  let theme = ReportTheme(left: some(20.0), top: some(0.0))
  var r = initReport(PageLetter, theme = theme, footer = "")
  doAssert r.left == 20 and r.right == 518.5 and r.y == 792 and r.bottom == 76
  let other = ReportTheme(right: some(20.0), bottom: some(12.0))
  r = initReport(PageLetter, theme = other, footer = "")
  doAssert r.left == 93.5 and r.right == 592 and r.y == 726 and r.bottom == 12

block roomAroundHeadings:
  for (level, size, above, below) in [
    (1, 23.0, 18.0, 10.0), (2, 17.0, 14.0, 6.0), (3, 13.0, 8.0, 3.0)
  ]:
    var r = initReport(PageLetter, footer = "")
    r.heading("At the top", level)
    r.paragraph("Text")
    r.heading("In the middle", level)
    r.paragraph("Text")
    r.heading("On the next page", level)
    r.need(600)
    r.finish()
    let pages = r.take().shown
    let first = pages[0].mapIt(it.y)
    doAssert near(first[0], 726 - size)
    doAssert near(first[0] - first[1], 4 + below + 11)
    doAssert near(first[1] - first[2], 4 + 8 + above + size)
    doAssert near(first[2] - first[3], 4 + below + 11)
    doAssert pages[1].len == 1 and near(pages[1][0].y, 726 - size)

block roomAboveCounts:
  var theme = ReportTheme(
    top: some(5.0),
    bottom: some(5.0),
    paragraphGap: 0,
    headingAbove: [6.0, 6, 6],
    headingBelow: [2.0, 2, 2],
  )
  proc before(height: float64): Report =
    result =
      initReport(PageSize(width: 200, height: height + 10), theme = theme, footer = "")
    result.paragraph("Before")
    result.heading("Heading", level = 3)

  var r = before(69) # 15 + 6 + 17 + 2 + 30 points are needed.
  r.paragraph("First\nSecond")
  doAssert r.finished == @[@["Before"], @["Heading", "First", "Second"]]
  r = before(70)
  r.paragraph("First\nSecond")
  doAssert r.finished == @[@["Before", "Heading", "First", "Second"]]
  r = before(39)
  doAssert r.y == r.bottom + 39 - 17 - 2 # By hand goes on below it on a fresh page.
  r = before(39)
  doAssert r.finished == @[@["Before", "Heading"]] # Nothing follows: its gap may be cut.
  r = before(60)
  r.heading("Minor", level = 3)
  r.paragraph("After") # 17 + 2 + 6 + 17 + 2 + 15 points on a fresh page.
  doAssert r.finished == @[@["Before"], @["Heading", "Minor", "After"]]
  r = before(58)
  r.heading("Minor", level = 3)
  r.paragraph("After")
  doAssert r.finished == @[@["Before", "Heading"], @["Minor", "After"]]
  r = before(41)
  r.heading("Minor", level = 3) # Both need 17 + 2 + 6 + 17 points, one more than a page.
  doAssert r.finished == @[@["Before", "Heading"], @["Minor"]]

  proc headingInScope(r: var Report, page: var Content) =
    page.saved:
      refused("saved block is still open"):
        r.heading("Heading", level = 3)

  r = initReport(PageSize(width: 200, height: 45), theme = theme, footer = "")
  r.paragraph("Before")
  r.headingInScope(r.content) # 15 + 17 of 35 points would fit, 15 + 6 + 17 do not.
  doAssert r.finished == @[@["Before"]]

block noRoomBelowHeading:
  let theme = ReportTheme(
    top: some(5.0), bottom: some(5.0), paragraphGap: 0, headingBelow: [10.0, 6, 10]
  )
  var r = initReport(PageSize(width: 200, height: 30), theme = theme, footer = "")
  r.paragraph("Before")
  r.heading("Heading", level = 3) # With the room below it 27 points, a page has 20.
  let y = r.y
  doAssert y == r.bottom + 20 - 27
  discard r.content
  doAssert r.y == y
  doAssert r.finished == @[@["Before"], @["Heading"]]

proc refuseNeed(r: var Report, page: var Content) =
  page.saved:
    for text in ["Major", "Minor", "Least"]:
      r.heading(text, level = 3)
    refused("saved block is still open"):
      r.need(25)

proc refuseThirdHeading(r: var Report, page: var Content) =
  page.saved:
    r.heading("Major", level = 3)
    r.heading("Minor", level = 3)
    refused("saved block is still open"):
      r.heading("Least", level = 3)

block refusedBehindHeadings:
  var r = small(70)
  r.paragraph("Before")
  r.refuseNeed(r.content) # The first heading would stay behind, but nothing was drawn.
  r.need(19)
  r.byHand("Drawing")
  doAssert r.finished == @[@["Before"], @["Major", "Minor", "Least", "Drawing"]]
  r = small(50)
  r.refuseThirdHeading(r.content)
  r.paragraph("First\nSecond")
  doAssert r.finished == @[@["Major"], @["Minor", "First", "Second"]]

proc refuseByHand(r: var Report, page: var Content, move: bool) =
  let before = page.bytes
  page.saved:
    r.heading("Major", level = 3)
    r.heading("Minor", level = 3)
    refused("saved block is still open"):
      if move:
        r.moveTo(20)
      else:
        discard r.content
  var empty = Content()
  empty.saved:
    discard
  doAssert page.bytes == before & empty.bytes, "a heading was drawn: " & page.bytes

block refusedByHandBehindHeadings:
  let theme = ReportTheme(
    top: some(5.0), bottom: some(5.0), paragraphGap: 0, headingBelow: [10.0, 6, 30]
  )
  for move in [false, true]:
    var r = initReport(PageSize(width: 200, height: 110), theme = theme, footer = "")
    r.paragraph("Before")
    r.refuseByHand(r.content, move)
    discard r.content
    let pages = r.finished
    doAssert pages == @[@["Before", "Major"], @["Minor"]], $pages
