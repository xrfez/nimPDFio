## Without report.nim these checks did not compile. Removing page-fit checks
## changed exactBottom, keepHeading, lastHeading, and longParagraph. Allowing
## one-line fragments broke widowsAndOrphans. Removing the suffix check lost
## lines in longParagraph. Moving an open page broke the scope checks, and
## moving a page before resource lookup lost it in rejectedHandResources.
## Without block context lateWideWord received only the layout error.

import std/[assertions, sequtils, strutils]
import nimPDFio
import nimPDFio/draw/scan
static:
  doAssert not declared(initReport)

import nimPDFio/write/report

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
  let theme =
    ReportTheme(left: 10, right: 10, top: 5, bottom: 5, paragraphGap: 0, headingGap: 0)
  initReport(PageSize(width: 140, height: height + 10), theme = theme)

template refused(message: string, body: untyped) =
  var raised = false
  try:
    body
  except PdfValueError as error:
    raised = true
    doAssert message in error.msg, error.msg
  doAssert raised, "expected " & message

block noBlocks:
  var r = initReport(PageA4)
  refused("document has no pages"):
    r.finish()
  r.paragraph("After the refusal.")
  r.finish()
  doAssert r.take().shown[0].texts == @["After the refusal."]

block emptyBlocks:
  var r = initReport(PageLetter)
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
    left: 21,
    right: 18,
    top: 24,
    bottom: 30,
    bodySize: 12,
    lineGap: 7,
    headingSizes: [22.0, 15, 13],
    bodyColor: ink,
    headingColor: ink,
    bodyFont: TextFont(fromFile: false, standard: sfTimesRoman),
  )
  var r = initReport(PageLetter, title = "Invoice 417", theme = theme)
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
  refused("margins"):
    discard initReport(PageA6, theme = ReportTheme(left: 300))
  refused("body line"):
    discard small(14)
  refused("margins"):
    discard initReport(PageA6, theme = ReportTheme(bottom: -1))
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
  let theme =
    ReportTheme(left: 10, right: 10, top: 5, bottom: 30, paragraphGap: 0, headingGap: 0)
  var r = initReport(PageSize(width: 140, height: 95), theme = theme)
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
    discard initReport(PageA6, theme = ReportTheme(headingGap: -1))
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
