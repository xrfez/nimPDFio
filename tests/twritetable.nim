## Tables in a report: places and page breaks by the numbers in the content stream.
## Without reporttable.nim none of this compiled.
##
## Removed one at a time from report.nim: the refusal of other blocks inside a table, and
## of rows outside one, failed openTable. The check of a row's height failed refusedRows,
## the heading in it keptTogether. The check for an open scope failed openScope when a row
## is given (the row before it was drawn), and openScopeBelowHeadings when the held row is
## drawn (a heading was drawn into the scope). A gap without rows failed noRows. `y`
## without the held row, or without the head on a fresh page, failed heldBack. Without the
## row's number in the message of its height refusedRows failed, and so it did when only
## the rows taken were counted. The heading counted for a second row failed keptTogether.
## A row of `varargs[string, `$`]` failed cells; one without the conversion of whole
## numbers, or without the row of an array or seq of strings, did not compile there.
##
## From reporttable.nim: each check of the columns failed refusedColumns, the number of
## cells refusedRows, each check of the style looks. The last cell's height instead of the
## highest failed wrappedCells, and a head on the first page alone refusedRows. A table
## that keeps the rows it has drawn failed memoryOfAPage.
##
## The total, removed one at a time: its check against the page's height, or the message's
## prefix, failed refusedTotals. Its height left out of the placement failed
## totalTakesTheRowAlong and, without the blocks above it, randomTotals. A held row asked
## for before a total is drawn failed totalWithoutRows, drawing an absent one too. Without
## the check for an open scope openScopeBelowHeadings failed. The head's font for plain
## cells failed totalFontAndColour, no cells as no total and the total's name in a message
## failed the tests before totalLook or refusedTotals, the rule above failed totalLook.
## Each check of totalRuleWidth failed totalRuleLooks, and so did a rule of 0 points.

import std/[assertions, options, random, sequtils, sets, strutils]
import nimPDFio
import nimPDFio/draw/scan
import nimPDFio/write/report

type
  Text = object
    text: string
    x, y: float64
    size: float64 # Of the font it is shown in.

  Rule = object
    x0, x1, y, width: float64

  Fill = object
    x, y, w, h: float64

  Page = object
    texts: seq[Text]
    rules: seq[Rule]
    fills: seq[Fill]

proc shown(pdf: string): seq[Page] =
  ## What each page draws, in the order of its content stream.
  var reader = openPdf(pdf)
  result = @[]
  let pages = reader.readPages()
  for i in 0 ..< pages.pageCount:
    var
      scan: ContentScanner
      page = Page()
      at = Text()
      rule = Rule()
      bytes: seq[byte] = @[]
    for stream in reader.page(pages, i).contents:
      scan.addStream(reader.decoded(stream))
    var oper = scan.nextOperator()
    while oper != NoOperator:
      case oper
      of op"Tf":
        at.size = scan.number(1)
      of op"Td":
        at.x = scan.number(2)
        at.y = scan.number(1)
      of op"Tj":
        doAssert scan.readString(1, bytes)
        at.text = bytes.mapIt(char(it)).join
        page.texts.add at
      of op"w":
        rule.width = scan.number(1)
      of op"m":
        rule.x0 = scan.number(2)
        rule.y = scan.number(1)
      of op"l":
        rule.x1 = scan.number(2)
        doAssert scan.number(1) == rule.y, "an upright or slanted line"
        page.rules.add rule
      of op"re":
        page.fills.add Fill(
          x: scan.number(4), y: scan.number(3), w: scan.number(2), h: scan.number(1)
        )
      else:
        discard
      oper = scan.nextOperator()
    result.add page

proc finished(r: var Report): seq[Page] =
  r.finish()
  r.take().shown

proc strings(page: Page): seq[string] =
  page.texts.mapIt(it.text)

proc strings(pages: seq[Page]): seq[seq[string]] =
  pages.mapIt(it.strings)

proc near(a, b: float64): bool =
  abs(a - b) < 0.00001

proc small(height: float64, table = TableStyle()): Report =
  ## A page with 180 by `height` points for the text, from (10, 5) on. A row of one line
  ## and the head take 29 points each.
  let theme = ReportTheme(
    left: some(10.0),
    right: some(10.0),
    top: some(5.0),
    bottom: some(5.0),
    headingAbove: [0.0, 0, 0],
    headingBelow: [0.0, 0, 0],
    paragraphGap: 0,
    table: table,
  )
  initReport(PageSize(width: 200, height: height + 10), theme = theme, footer = "")

template refused(message: string, body: untyped) =
  var raised = false
  try:
    body
  except PdfValueError as error:
    raised = true
    doAssert message in error.msg, error.msg
  doAssert raised, "expected " & message

block placesOfATable:
  var r = small(200)
  r.paragraph("Before")
  r.beginTable([column("Print"), numberColumn("Qty", 40), numberColumn("USD", 60)])
  r.row("Ridge", 3, "54.00")
  r.row(["Mill", "12", "216.00"])
  r.endTable()
  let y = r.y
  r.content.text(r.left, r.y - 11, sfHelvetica, 11, "By hand")
  r.moveTo(r.y - 15)
  r.paragraph("After")
  let pages = r.finished
  doAssert pages.len == 1
  let page = pages[0]
  doAssert page.strings ==
    @[
      "Before", "Print", "Qty", "USD", "Ridge", "3", "54.00", "Mill", "12", "216.00",
      "By hand", "After",
    ]
  # The table starts 15 points below the top of the text, at 190.
  doAssert page.fills == @[Fill(x: 10, y: 161, w: 180, h: 29)]
  doAssert page.rules ==
    @[161.25, 132.25, 103.25].mapIt(Rule(x0: 10, x1: 190, y: it, width: 0.5))
  doAssert page.texts[1 .. 9].mapIt(it.y) ==
    @[172.0, 172, 172, 143, 143, 143, 114, 114, 114]
  for i in [1, 4, 7]:
    doAssert page.texts[i].x == 18, "text starts 8 points from the edge"
  for i in [5, 8]:
    let width = sfHelvetica.textWidth(11, page.texts[i].text)
    doAssert near(page.texts[i].x + width, 122), "a number ends 8 points from the edge"
  for i in [6, 9]:
    let width = sfHelvetica.textWidth(11, page.texts[i].text)
    doAssert near(page.texts[i].x + width, 182)
  doAssert near(page.texts[3].x + sfHelveticaBold.textWidth(11, "USD"), 182)
  doAssert y == 103 - 12, "the gap after the table"
  doAssert page.texts[10].y == y - 11 and page.texts[11].y == y - 15 - 11

block widths:
  var r = small(200)
  r.beginTable([column("a", share(1)), column("b", 60), column("c", share(3))])
  r.row("a", "b", "c")
  r.endTable()
  r.beginTable([column("a", 50), column("b", 40.5)]) # Narrower than the page.
  r.row("a", "b")
  r.endTable()
  r.beginTable([column("a", 100), column("b", 80)]) # Just as wide.
  r.endTable()
  let page = r.finished[0]
  doAssert page.texts.mapIt(it.x) == @[18.0, 48, 108, 18, 48, 108, 18, 68, 18, 68]
  doAssert page.rules.mapIt(it.x1) == @[190.0, 190, 100.5, 100.5]
  doAssert page.fills.mapIt(it.w) == @[180.0, 90.5]

block wrappedCells:
  var r = small(200)
  r.beginTable([column("a", 60), numberColumn("b", 60), column("c", 60)])
  r.row("one two three four", "1\n22", "")
  r.row("next", "", "")
  r.endTable()
  let page = r.finished[0]
  doAssert page.strings ==
    @["a", "b", "c", "one two", "three", "four", "1", "22", "next"]
  # Three lines of 15 points in the first cell set the height of the row: 59 points.
  doAssert page.texts.mapIt(it.y) == @[187.0, 187, 187, 158, 143, 128, 158, 143, 99]
  doAssert page.rules.mapIt(it.y) == @[176.25, 117.25, 88.25]
  doAssert near(page.texts[7].x + sfHelvetica.textWidth(11, "22"), 122)

block emptyCells:
  var r = small(200)
  r.beginTable([column(""), column("b")])
  r.row("", "x")
  r.row("", "")
  r.row(" ", "\t")
  r.endTable()
  let page = r.finished[0]
  doAssert page.strings == @["b", "x"]
  doAssert page.rules.mapIt(it.y) == @[176.25, 147.25, 118.25, 89.25]

block noRows:
  var r = small(75)
  r.beginTable([column("a")])
  r.endTable()
  doAssert r.y == 80
  refused("document has no pages"):
    r.finish()
  r.paragraph("1\n2\n3")
  r.heading("Heading", level = 3) # 17 of the 30 points that are left.
  let y = r.y
  r.beginTable([column("a")])
  doAssert r.y == y
  r.endTable()
  doAssert r.y == y
  refused( # A table without rows does not count.
    "report block 3 (page 1): word"
  ):
    r.paragraph(repeat('W', 100))
  r.paragraph("First\nSecond")
  doAssert r.finished.strings == @[@["1", "2", "3"], @["Heading", "First", "Second"]]

block refusedColumns:
  var r = small(100)
  r.paragraph("Before")
  r.heading("Heading", level = 3)
  let y = r.y
  refused("report block 3 (page 1): table has no column"):
    r.beginTable([])
  for width in [0.0, -1, NaN, Inf, 2e12]:
    refused("table column 2: width not above 0 and up to 1e12: " & $width):
      r.beginTable([column("a"), column("b", width)])
    refused("table column 1: share not above 0 and up to 1e12: " & $width):
      r.beginTable([numberColumn("a", share(width)), column("b")])
  refused("table columns need 181.0 points, the page has 180.0"):
    r.beginTable([column("a", 100), column("b", 81)])
  refused("take 180.0 of 180.0 points and leave nothing for those with a share"):
    r.beginTable([column("a", 100), column("b", 80), column("c")])
  refused("table column 2: 16.0 points wide, the room beside the text takes 16.0"):
    r.beginTable([column("a"), column("", 16)])
  refused( # A share of the 10 points left.
    "table column 3: 10.0 points wide"
  ):
    r.beginTable([column("a", 100), column("b", 70), column("c")])
  refused(
    "table head, column 2: word \"Quantity\" needs 44.616 points, the line has 24"
  ):
    r.beginTable([column("a"), numberColumn("Quantity", 40)])
  doAssert r.y == y
  r.paragraph("After") # No table is open.
  doAssert r.finished.strings == @[@["Before", "Heading", "After"]]

block refusedRows:
  var r = small(100)
  r.beginTable([column("a"), numberColumn("b", 40)])
  r.row("1", "x")
  let y = r.y
  refused("report block 1 (page 1): table row 2: cells given 1, columns 2"):
    r.row("only")
  # A row keeps its number when it is refused, so that it is found in the data given.
  refused("table row 3: cells given 3, columns 2"):
    r.row("1", "2", "3")
  refused("table row 4: cells given 0, columns 2"):
    r.row()
  refused(
    "table row 5, column 2: word \"1234567\" needs 42.812 points, the line has 24"
  ):
    r.row("a", "1234567")
  # 4 lines and the 14 points around them; 86 with the head would fit 100.
  refused("table row 6: it needs 74.0 points and the table's head 29.0, a page has 100"):
    r.row("1\n2\n3\n4", "x")
  var message = ""
  try:
    r.row("a", "\u4e2d")
  except PdfEncodingError as error:
    message = error.msg
  doAssert message.startsWith("report block 1 (page 1): table row 7, column 2: "),
    message
  doAssert "4E2D" in message, message
  doAssert r.y == y, "a refused row left something behind"
  r.row("2", "y")
  r.row("3\n3\n3", "z") # 59 points: with the head exactly 88.
  refused("table row 10: cells given 1, columns 2"):
    r.row("the tenth row given")
  r.endTable()
  doAssert r.finished.strings ==
    @[@["a", "b", "1", "x", "2", "y"], @["a", "b", "3", "3", "3", "z"]]

block cells:
  # Every column ends at 110, so the x of a cell tells the width of its font: a letter of
  # Courier is 0.6 of its size wide.
  proc x(text: string, font: StandardFont, size = 11.0): float64 =
    110 - font.textWidth(size, text)

  var theme = ReportTheme(left: some(10.0), top: some(5.0), bottom: some(5.0))
  theme.boldFont = TextFont(fromFile: false, standard: sfCourier)
  theme.italicFont = TextFont(fromFile: false, standard: sfTimesItalic)
  var r = initReport(PageSize(width: 400, height: 400), theme = theme, footer = "")
  r.beginTable([numberColumn("n", 108)])
  r.row("WWWW")
  r.row(bold("WWWW"))
  r.row(italic("WWWW"))
  r.row(textRun("WWWW", sfCourier, 20))
  r.row(1200)
  r.row(-7'i64)
  r.row(200'u8)
  r.row(@["seq"]) # Rows of text that come from data.
  r.row(["array"])
  doAssert r.y == 395 - 9 * 29 - (13.5 + 20 + theme.lineGap + 0.5), $r.y
  r.endTable()
  let texts = r.finished[0].texts
  doAssert texts.mapIt(it.text) ==
    @["n", "WWWW", "WWWW", "WWWW", "WWWW", "1200", "-7", "200", "seq", "array"]
  for i, (font, size) in [
    (sfHelveticaBold, 11.0),
    (sfHelvetica, 11.0),
    (sfCourier, 11.0),
    (sfTimesItalic, 11.0),
    (sfCourier, 20.0),
    (sfHelvetica, 11.0),
    (sfHelvetica, 11.0),
    (sfHelvetica, 11.0),
    (sfHelvetica, 11.0),
    (sfHelvetica, 11.0),
  ]:
    doAssert texts[i].size == size, $i
    doAssert near(texts[i].x, x(texts[i].text, font, size)), $i & ": " & $texts[i].x
  doAssert near(x("WWWW", sfCourier), 110 - 26.4)
  # How a float is rounded is the caller's: the compiler refuses it, and whatever else
  # would be printed as Nim writes it.
  doAssert compiles(r.row("text", bold("part"), 3))
  doAssert not compiles(r.row(0.1 + 0.2)), "a float is taken as a cell"
  doAssert not compiles(r.row("text", 1.5'f32))
  doAssert not compiles(r.row(some(3))), "an Option is taken as a cell"
  doAssert not compiles(r.row(@[1, 2])), "a seq of numbers is taken as one cell"
  doAssert not compiles(r.row('c')) and not compiles(r.row(true))
  doAssert not compiles(r.row(@["a"], "b"))
  doAssert compiles(r.paragraph("Rows: ", 3)) and not compiles(r.paragraph(0.5))

block highestRow:
  var r = small(88) # The head and a row of three lines, to the point.
  r.beginTable([column("a")])
  refused("table row 1: it needs 74.0 points"):
    r.row("1\n2\n3\n4")
  r.row("1\n2\n3")
  r.row("4\n5\n6")
  r.endTable()
  doAssert r.finished.strings == @[@["a", "1", "2", "3"], @["a", "4", "5", "6"]]

block openTable:
  var r = small(100)
  refused("no open table: start one with beginTable"):
    r.row("a")
  refused("no open table: start one with beginTable"):
    r.endTable()
  r.paragraph("Before")
  r.beginTable([column("a")])
  for given in [false, true]:
    if given:
      r.row("1")
    let y = r.y
    template refusedInside(body: untyped) =
      refused("report block 2 is a table that is still open: close it with endTable"):
        body

    refusedInside:
      r.beginTable([column("b")])
    refusedInside:
      r.paragraph("Inside")
    refusedInside:
      r.paragraph()
    refusedInside:
      r.heading("Inside")
    refusedInside:
      r.space(1)
    refusedInside:
      r.need(1)
    refusedInside:
      r.moveTo(50)
    refusedInside:
      discard r.content
    refusedInside:
      r.newPage()
    refusedInside:
      r.finish()
    doAssert r.y == y
  r.endTable()
  refused("no open table"):
    r.endTable()
  doAssert r.finished.strings == @[@["Before", "a", "1"]]

block pageBreaks:
  proc rows(height: float64, count: int): seq[seq[string]] =
    var r = small(height)
    r.beginTable([column("a")])
    for i in 1 .. count:
      r.row(i)
    r.endTable()
    r.finished.strings

  doAssert rows(116, 3) == @[@["a", "1", "2", "3"]] # The head and three rows fill it.
  doAssert rows(116, 4) == @[@["a", "1", "2", "3"], @["a", "4"]]
  doAssert rows(115.9, 3) == @[@["a", "1", "2"], @["a", "3"]]
  doAssert rows(58, 3) == @[@["a", "1"], @["a", "2"], @["a", "3"]]

block headOnEachPage:
  var r = small(90)
  r.beginTable([column("a")])
  for i in 1 .. 4:
    r.row(i)
  r.endTable()
  for page in r.finished:
    doAssert page.fills == @[Fill(x: 10, y: 66, w: 180, h: 29)]
    doAssert page.rules.mapIt(it.y) == @[66.25, 37.25, 8.25]
    doAssert page.texts.mapIt(it.y) == @[77.0, 48, 19]

block keptTogether:
  # 15 points of text, 17 of the heading, then 29 for the head and 29 for the first row.
  proc before(height: float64): Report =
    result = small(height)
    result.paragraph("Before")
    result.heading("Heading", level = 3)
    result.beginTable([column("a")])

  for (height, pages) in [
    (90.0, @[@["Before", "Heading", "a", "1"]]),
    (89.0, @[@["Before"], @["Heading", "a", "1"]]),
    (75.0, @[@["Before"], @["Heading", "a", "1"]]),
  ]:
    var r = before(height)
    r.row("1")
    r.endTable()
    doAssert r.finished.strings == pages
  var r = before(74)
  refused(
    "needs 29.0 points and the table's head 29.0, with the heading above 75.0, " &
      "a page has 74"
  ):
    r.row("1")
  r.endTable()
  doAssert r.finished.strings == @[@["Before", "Heading"]]
  # Only the first row takes the heading along. The second, 59 points high, fits a page
  # below the head, though not with the heading above: 17 + 29 + 59.
  r = small(90)
  r.heading("Heading", level = 3)
  r.beginTable([column("a")])
  r.row("1")
  r.row("2\n2\n2")
  r.endTable()
  doAssert r.finished.strings == @[@["Heading", "a", "1"], @["a", "2", "2", "2"]]
  r = small(57) # No heading: the head does not stand alone before the first row.
  r.paragraph("Before")
  r.beginTable([column("a")])
  refused("table row 1: it needs 29.0"):
    r.row("1")
  r.endTable()
  doAssert r.finished.strings == @[@["Before"]]
  r = small(72)
  r.paragraph("Before")
  r.beginTable([column("a")])
  r.row("1")
  r.endTable()
  doAssert r.finished.strings == @[@["Before"], @["a", "1"]]

proc lettersOf(page: Content): seq[string] =
  for line in page.bytes.splitLines:
    if line.endsWith("Tj") or "Tj" in line:
      let first = line.find('(')
      let last = line.find(')')
      result.add line[first + 1 ..< last]

block heldBack:
  proc watch(r: var Report, page: var Content) =
    r.beginTable([column("a")])
    doAssert page.lettersOf.len == 0 and r.y == 105
    r.row("1")
    doAssert page.lettersOf.len == 0, "a row was drawn before it was known what follows"
    doAssert r.y == 47
    r.row("2")
    doAssert page.lettersOf == @["a", "1"]
    doAssert r.y == 18
    r.row("3") # On the next page, where it stands below a new head.
    doAssert page.lettersOf == @["a", "1", "2"]
    doAssert r.y == 47
    r.endTable()
    doAssert page.lettersOf == @["a", "3"]
    doAssert r.y == 47 - 12

  var r = small(100)
  r.watch(r.content)

block openScope:
  proc giveInScope(r: var Report, page: var Content) =
    r.beginTable([column("a")])
    r.row("1")
    page.saved:
      r.row("2")
      refused("(page 1): table row 3: unfinished PDF graphics state: a saved block"):
        r.row("3")
    doAssert page.lettersOf == @["a", "1"], "row 2 is no longer held"
    r.row("4")
    page.saved: # Row 4 was taken, but its page cannot end now.
      refused("table row 5: unfinished PDF graphics state"):
        r.row("5")
      refused("report block 1 (page 1): unfinished PDF graphics state"):
        r.endTable()
      doAssert r.y == 47
    r.endTable()

  var r = small(100)
  r.giveInScope(r.content)
  doAssert r.finished.strings == @[@["a", "1", "2"], @["a", "4"]]

  proc firstInScope(r: var Report, page: var Content) =
    page.saved:
      r.beginTable([column("a")])
      refused("table row 1: unfinished PDF graphics state"):
        r.row("1")
      r.endTable()

  r = small(70)
  r.paragraph("Before")
  r.firstInScope(r.content)
  doAssert r.finished.strings == @[@["Before"]]

block openScopeBelowHeadings:
  proc endInScope(r: var Report, page: var Content) =
    r.heading("Major", level = 3)
    r.heading("Minor", level = 3)
    r.beginTable([column("a")])
    r.row("1")
    page.saved:
      refused("unfinished PDF graphics state"):
        r.endTable()
    doAssert page.lettersOf == @["Before"], "a heading was drawn before the refusal"
    r.endTable()

  var r = small(80) # Of 15 + 17 + 17 + 29 + 29 points the last 75 fit one page.
  r.paragraph("Before")
  r.endInScope(r.content)
  doAssert r.finished.strings == @[@["Before", "Major"], @["Minor", "a", "1"]]

block looks:
  let ink = rgb(0.1, 0.2, 0.3)
  var r = small(
    200,
    TableStyle(
      headFont: TextFont(fromFile: false, standard: sfCourier),
      headColor: ink,
      headFill: rgb(0.4, 0.5, 0.6),
      ruleColor: rgb(0.7, 0.8, 0.9),
      ruleWidth: 2,
      cellSide: 3,
      cellAbove: 4,
      cellBelow: 5,
      gap: 6,
    ),
  )
  r.beginTable([column("a")])
  r.row("1")
  r.endTable()
  doAssert r.y == 205 - 2 * 26 - 6
  let bytes = r.content.bytes
  for part in ["0.1 0.2 0.3 rg", "0.4 0.5 0.6 rg", "0.7 0.8 0.9 RG"]:
    doAssert part in bytes, part
  let page = r.finished[0]
  doAssert page.fills == @[Fill(x: 10, y: 179, w: 180, h: 26)]
  doAssert page.rules.mapIt((it.y, it.width)) == @[(180.0, 2.0), (154.0, 2.0)]
  doAssert page.texts.mapIt((it.x, it.y)) == @[(13.0, 190.0), (13.0, 164.0)]
  r = small(200, TableStyle(ruleWidth: 0))
  r.beginTable([column("a")])
  r.row("1")
  r.endTable()
  doAssert r.finished[0].rules.len == 0
  for (style, message) in [
    (TableStyle(ruleWidth: -1), "ruleWidth outside 0..1e12 points: -1.0"),
    (TableStyle(cellSide: NaN), "cellSide outside 0..1e12 points: nan"),
    (TableStyle(cellAbove: Inf), "cellAbove outside 0..1e12 points: inf"),
    (TableStyle(cellBelow: -2), "cellBelow outside 0..1e12 points: -2.0"),
    (TableStyle(gap: 2e12), "gap outside 0..1e12 points: 2"),
    (TableStyle(ruleWidth: 1e-7), "ruleWidth neither 0 nor at least 0.000001"),
    (TableStyle(headColor: rgb(0, 0, 2)), "blue"),
    (TableStyle(headFill: rgb(2, 0, 0)), "red"),
    (TableStyle(ruleColor: rgb(0, 2, 0)), "green"),
  ]:
    refused(message):
      discard small(200, style)

type Expected = object ## What a random table was given and did not refuse.
  words: seq[string] # In the order given, each once: row, column and place.
  heads: seq[string]

proc fillTable(r: var Report, dice: var Rand, columns: int): Expected =
  result = Expected()
  for i in 0 ..< dice.rand(0 .. 40):
    var cells, words: seq[string] = @[]
    for column in 0 ..< columns:
      let count = [0, 1, 1, 1, 2, dice.rand(0 .. 30)][dice.rand(0 .. 5)]
      let given = (0 ..< count).mapIt($i & "/" & $column & "/" & $it)
      cells.add given.join([" ", "\n"][ord(dice.rand(0 .. 9) == 0)])
      words.add given
    try:
      r.row(cells)
      result.words.add words
    except PdfValueError as error:
      doAssert "table row " in error.msg, error.msg

proc rowOf(word: string): int =
  parseInt(word.split('/')[0])

proc checkPages(pages: seq[Page], expected: Expected, bottom: float64) =
  var
    given: seq[string] = @[]
    lastRow = -1 # Of the pages before.
  for page in pages:
    var
      heads, words: seq[string] = @[]
      above = Inf # The lowest text of the rows before.
      row = -1
      lowest = Inf
    for text in page.texts:
      for word in text.text.splitWhitespace:
        if word.startsWith("head"):
          doAssert words.len == 0, "the head stands above the rows"
          heads.add word
        elif '/' in word:
          words.add word
          if word.rowOf != row:
            row = word.rowOf
            above = lowest
          doAssert text.y < above, "rows run into each other"
          lowest = min(lowest, text.y)
          doAssert text.y > bottom, "text below the edge"
    if words.len > 0:
      doAssert words[0].rowOf > lastRow, "row " & $words[0].rowOf & " is on two pages"
      lastRow = words[^1].rowOf
      doAssert page.texts.len == 0 or page.rules[^1].y >= bottom
    if page.rules.len > 0:
      doAssert heads == expected.heads, "a page of the table without its head"
      doAssert page.rules.len > 1, "a head without a row"
    else:
      doAssert heads.len == 0
    given.add words
  doAssert given == expected.words

block randomTables:
  var
    dice = initRand(417)
    tables, longOnes = 0
  for trial in 1 .. 600:
    let columns = dice.rand(1 .. 5)
    let size =
      PageSize(width: dice.rand(150.0 .. 700.0), height: dice.rand(130.0 .. 900.0))
    let gap = dice.rand(0.0 .. 20.0)
    let theme =
      ReportTheme(top: some(5.0), bottom: some(5.0), table: TableStyle(gap: gap))
    var r = initReport(size, theme = theme, footer = "")
    for i in 0 ..< dice.rand(0 .. 12):
      r.paragraph("Before")
    if dice.rand(1) == 0:
      r.heading("Heading")
    var titles: seq[TableColumn] = @[]
    for i in 0 ..< columns:
      let width = dice.rand(50.0 .. 120.0)
      titles.add [
        column("head" & $i),
        column("head" & $i, width),
        numberColumn("head" & $i, share(dice.rand(0.5 .. 3.0))),
      ][dice.rand(0 .. 2)]
    var isOpen = true
    try:
      r.beginTable(titles)
    except PdfValueError:
      isOpen = false # The columns do not fit this page.
    if isOpen:
      var expected = r.fillTable(dice, columns)
      expected.heads = (0 ..< columns).mapIt("head" & $it)
      let y = r.y
      r.endTable()
      doAssert near(r.y, y) or near(r.y, y - gap), "y inside the table was wrong"
      r.paragraph("After")
      let pages = r.finished
      pages.checkPages(expected, r.bottom)
      for i, page in pages:
        if "Heading" in page.strings and expected.words.len > 0:
          doAssert page.rules.len > 1, "the heading stands without the table"
      inc tables
      inc longOnes, ord(pages.len > 2)
  doAssert tables > 300 and longOnes > 100, $tables & " tables, long: " & $longOnes

block totalLook:
  var r = small(200)
  r.beginTable([column("a"), numberColumn("b", 60)])
  r.row("1", "2")
  r.endTable("Total", bold("60"))
  let y = r.y
  let page = r.finished[0]
  doAssert page.strings == @["a", "b", "1", "2", "Total", "60"]
  # Head 205..176, row 176..147, total from 147 on: its rule, the room above, 11 points text.
  doAssert page.rules.len == 3, "the total has a rule below"
  doAssert page.rules[^1].width == 1 and near(page.rules[^1].y, 146.5)
  doAssert near(page.texts[4].y, 147 - 1 - 7 - 11), $page.texts[4].y
  doAssert near(y, 147 - 29.5 - 12), "the height of the total: " & $y

block totalFontAndColour:
  # A plain cell and a number take the head's font, a cell with its own style keeps it.
  var r = initReport(PageA4, footer = "")
  r.beginTable([column("a"), column("b"), column("c"), column("d")])
  r.row("1", "2", "3", "4")
  r.endTable("plain", 7, italic("own"), textRun("run", sfTimesRoman, 9, rgb(1, 0, 0)))
  r.finish()
  var reader = openPdf(r.take())
  let pages = reader.readPages()
  var scan: ContentScanner
  for stream in reader.page(pages, 0).contents:
    scan.addStream(reader.decoded(stream))
  var
    fonts, colours: seq[string] = @[]
    font, colour = ""
    bytes: seq[byte] = @[]
    stroke = ""
    oper = scan.nextOperator()
  while oper != NoOperator:
    case oper
    of op"Tf":
      doAssert scan.readName(2, font)
    of op"rg":
      colour = $scan.number(3) & " " & $scan.number(2) & " " & $scan.number(1)
    of op"RG":
      stroke = $scan.number(3) & " " & $scan.number(2) & " " & $scan.number(1)
    of op"Tj":
      fonts.add font
      colours.add colour
    else:
      discard
    oper = scan.nextOperator()
  let
    head = fonts[0]
    body = fonts[4]
  doAssert head != body
  doAssert fonts[^4] == head and fonts[^3] == head, $fonts
  doAssert fonts[^2] notin [head, body] and fonts[^1] notin [head, body, fonts[^2]]
  doAssert colours[^4] == colours[4], "a plain cell of the total keeps the body colour"
  doAssert stroke == colours[0], "the rule above the total has the head's colour"

block totalTakesTheRowAlong:
  # The head and three rows fill the page: the total takes the third along.
  var r = small(116)
  r.beginTable([column("a")])
  for i in 1 .. 3:
    r.row(i)
  r.endTable("sum")
  doAssert r.finished.strings == @[@["a", "1", "2"], @["a", "3", "sum"]]
  # The total alone would fit below the row, both do not: the row moves with it.
  r = small(130)
  r.beginTable([column("a")])
  for i in 1 .. 3:
    r.row(i)
  r.endTable("sum")
  doAssert r.finished.strings == @[@["a", "1", "2"], @["a", "3", "sum"]]

block totalHigherThanALine:
  var r = small(140)
  r.beginTable([column("a")])
  r.row(1)
  r.row(2)
  r.endTable("x\ny\nz")
  doAssert r.finished.strings == @[@["a", "1"], @["a", "2", "x", "y", "z"]]

block totalWithoutRows:
  var r = small(100)
  r.beginTable([column("a")])
  r.endTable("sum")
  doAssert near(r.y, 105 - 29 - 29.5 - 12), $r.y
  r.paragraph("After")
  doAssert r.finished.strings == @[@["a", "sum", "After"]]
  # A heading above goes with the head and the total.
  r = small(100)
  r.paragraph("Before")
  r.paragraph("Before")
  r.heading("Title", level = 3)
  r.beginTable([column("a")])
  r.endTable("sum")
  doAssert r.finished.strings == @[@["Before", "Before"], @["Title", "a", "sum"]]

block totalUnderAHeading:
  # The heading, the head, the one row and the total move together.
  var r = small(120)
  r.paragraph("Before")
  r.paragraph("Before")
  r.heading("Title", level = 3)
  r.beginTable([column("a")])
  r.row(1)
  r.endTable("sum")
  doAssert r.finished.strings == @[@["Before", "Before"], @["Title", "a", "1", "sum"]]

block refusedTotals:
  var r = small(100)
  r.beginTable([column("a"), column("b")])
  r.row(1, 2)
  let y = r.y
  refused("table total: cells given 1, columns 2"):
    r.endTable("sum")
  refused("table total, column 2: "):
    r.endTable("sum", "wwwwwwwwwwwwwwwwwwwwwwww")
  refused(
    "table total: it needs 74.5 points, the last row 29.0 and the table's head 29.0, " &
      "a page has 100.0"
  ):
    r.endTable("1\n2\n3\n4", "")
  doAssert r.y == y
  r.endTable(["sum", "3"])
  doAssert r.finished.strings == @[@["a", "b", "1", "2", "sum", "3"]]

  r = small(100)
  r.heading("Title", level = 3)
  r.beginTable([column("a")])
  r.row(1)
  refused("with the heading above 104.5, a page has 100.0"):
    r.endTable("x")
  r.endTable()
  doAssert r.finished.strings == @[@["Title", "a", "1"]]

  r = small(70)
  r.beginTable([column("a")])
  refused("table total: it needs 44.5 points and the table's head 29.0, a page has 70"):
    r.endTable("x\ny")
  r.endTable()
  refused("no open table"):
    r.endTable("sum")

block emptyTotal:
  var r = small(200)
  r.beginTable([column("a"), column("b")])
  r.row(1, 2)
  r.endTable("", "")
  doAssert near(r.y, 205 - 29 - 29 - 29.5 - 12), $r.y
  doAssert r.finished[0].rules.len == 3
  # An empty seq of strings is no total.
  r = small(200)
  r.beginTable([column("a")])
  r.row(1)
  r.endTable(newSeq[string]())
  refused("no open table"):
    r.endTable()
  refused("no open table"):
    r.row(1)
  doAssert r.finished[0].rules.len == 2

block totalInAScope:
  proc endInScope(r: var Report, page: var Content) =
    r.beginTable([column("a")])
    r.row(1)
    r.row(2)
    page.saved:
      refused("table total: unfinished PDF graphics state"):
        r.endTable("sum")
    doAssert page.lettersOf == @["a", "1"], "something of the total was drawn"
    r.endTable()

  var r = small(100)
  r.endInScope(r.content)
  doAssert r.finished.strings == @[@["a", "1", "2"]] # The refused total left no trace.

block totalRuleLooks:
  var r = small(200, TableStyle(totalRuleWidth: 0))
  r.beginTable([column("a")])
  r.row(1)
  r.endTable("sum")
  doAssert r.finished[0].rules.len == 2
  for (style, message) in [
    (TableStyle(totalRuleWidth: -1), "totalRuleWidth outside 0..1e12 points: -1.0"),
    (TableStyle(totalRuleWidth: 1e-7), "totalRuleWidth neither 0 nor at least 0.000001"),
  ]:
    refused(message):
      discard small(200, style)

block randomTotals:
  # Tables that end near the foot of a page: the last row and the total share a page.
  var
    dice = initRand(94)
    moved = 0
  for trial in 1 .. 500:
    let
      height = dice.rand(150.0 .. 400.0)
      rows = dice.rand(1 .. 30)
      lines = dice.rand(1 .. 3)
    var r = small(height)
    if dice.rand(1) == 0:
      r.paragraph("Before")
    r.beginTable([column("a")])
    for i in 1 .. rows:
      r.row("r" & $i)
    r.endTable(toSeq(1 .. lines).mapIt("sum").join("\n"))
    let pages = r.finished
    var found = false
    for page in pages:
      let words = page.strings
      if "sum" in words:
        found = true
        doAssert words.find("r" & $rows) >= 0, "the total stands without the last row"
        doAssert words.find("a") == 0 or words[0] == "Before", "no head"
        inc moved, ord(pages.len > 1 and words.filterIt(it.startsWith("r")).len == 1)
      for rule in page.rules:
        doAssert rule.y >= 5, "below the edge"
    doAssert found
  doAssert moved > 20, $moved

when declared(getMaxMem): # Missing with -d:useMalloc, as under AddressSanitizer.
  proc writtenBytes(rows: int): int =
    var r = initReport(PageA4, footer = "")
    r.beginTable([column("Print"), numberColumn("Qty", 60)])
    for i in 1 .. rows:
      r.row("Ridge", i)
      result += r.take().len
    r.endTable()
    r.finish()
    result += r.take().len

  block memoryOfAPage:
    doAssert writtenBytes(2_000) > 0
    let before = getMaxMem()
    let written = writtenBytes(200_000)
    let growth = getMaxMem() - before
    echo "peak grew by ", growth, " bytes for ", written
    doAssert growth < 4_000_000, "200,000 rows took " & $growth & " bytes"
