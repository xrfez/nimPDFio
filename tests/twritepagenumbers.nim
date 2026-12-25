## The line with the page number at the foot of a report's pages, read from the content
## streams and from the forms that hold it, and by pdftotext where it is installed.
##
## Removed one at a time: the check of a name behind a `$` failed refusedText, and so did the
## name of the footer in an error. The check of the height and the trial of the colour failed
## refusedLook, that of the width widerThanThePage, and measuring by the 0 alone
## digitsOfAFontFile. Without either limit of its place a line left the page in staysOnThePage.
## A form for a line without `$pages`, or for `$$pages`, failed whatTheLineSays, drawing an
## empty line defaultAndNone. Forms kept after they were written, or a second one for a page
## that the document refused, failed refusedPage. Exporting the two doors from nimPDFio failed
## the first check.

import std/[assertions, options, os, osproc, sequtils, strutils, tempfiles]
import nimPDFio
import nimPDFio/draw/scan
import nimPDFio/write/report
import ./fuzz/ffontsfnt

static:
  doAssert not declared(reserveForm) and not declared(putForm),
    "doors for reports alone"

type
  Text = object
    text: string
    x, y, size: float64

  Page = object
    texts: seq[Text] # In stream order, with that of the form where the page draws it.
    form: PdfRef # Absent when it draws none.

func number(o: PdfObject): float64 =
  if o.kind == pkInt:
    float64(o.intVal)
  else:
    o.realVal

proc texts(scan: var ContentScanner, drawn: var string): seq[Text] =
  ## The texts of a stream, and the name of the last object that it draws, at its own size
  ## and place.
  result = @[]
  var
    at = Text()
    bytes: seq[byte] = @[]
    oper = scan.nextOperator()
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
      result.add at
    of op"cm":
      doAssert toSeq(1 .. 6).mapIt(scan.number(it)) == [0.0, 0, 1, 0, 0, 1]
    of op"Do":
      doAssert scan.readName(1, drawn)
    else:
      discard
    oper = scan.nextOperator()

proc shown(pdf: string): seq[Page] =
  var reader = openPdf(pdf)
  result = @[]
  let pages = reader.readPages()
  for i in 0 ..< pages.pageCount:
    let source = reader.page(pages, i)
    var
      scan: ContentScanner
      drawn = ""
    for stream in source.contents:
      scan.addStream(reader.decoded(stream))
    var page = Page(texts: scan.texts(drawn))
    if drawn.len > 0:
      page.form = source.resources["XObject"].dictVal[drawn].refVal
      let form = reader.load(page.form).streamDict
      doAssert form["Subtype"].nameVal == PdfName("Form")
      let box = form["BBox"].arrayVal.mapIt(it.number)
      doAssert box == source.dict["MediaBox"].arrayVal.mapIt(it.number)
      var
        inner: ContentScanner
        nothing = ""
      inner.addStream(reader.decoded(page.form))
      page.texts.add inner.texts(nothing)
      doAssert nothing == ""
    result.add page

func near(a, b: float64): bool =
  abs(a - b) < 0.00001

func line(page: Page): Text =
  ## The foot of a page that has no other text.
  doAssert page.texts.len == 1
  page.texts[0]

func stop(line: Text): float64 =
  line.x + sfHelvetica.textWidth(line.size, line.text)

proc drawnByHand(
    pages: int, footer: string, theme = ReportTheme(), size = PageA4
): string =
  ## Each page has a line drawn by hand and no text.
  var r = initReport(size, theme = theme, footer = footer, compressionLevel = 0)
  for _ in 1 .. pages:
    r.content.line(r.left, r.bottom, r.right, r.bottom, 1)
    r.newPage()
  r.finish()
  r.take()

template refused(message: string, body: untyped) =
  var raised = false
  try:
    body
  except PdfError as error:
    raised = true
    doAssert message in error.msg, error.msg
  doAssert raised, "expected " & message

block whatTheLineSays:
  for (footer, says) in [
    ("Page $page", "Page #"),
    ("Page $page of $pages", "Page # of @"),
    ("$page/$pages", "#/@"),
    ("Seite $page von $pages.", "Seite # von @."),
    ("$pages pages, this is $page.", "@ pages, this is #."),
    ("$pages pages", "@ pages"),
    ("No. $page, p. $page", "No. #, p. #"),
    ("$page of $pages ($pages in all)", "# of @ (@ in all)"),
    ("Page $page of $pages / Seite $page von $pages", "Page # of @ / Seite # von @"),
    ("Ridge Ltd, $$1 a page", "Ridge Ltd, $1 a page"),
    ("$$page $page$$$pages", "$page #$@"),
    ("$$pages: $page", "$pages: #"),
  ]:
    for count in [1, 9, 10, 100]:
      let pages = drawnByHand(count, footer).shown
      doAssert pages.len == count
      for i, page in pages:
        doAssert (page.form != PdfRef()) == ("@" in says), "a form without a total"
        doAssert page.line.text == says.multiReplace(("#", $(i + 1)), ("@", $count)),
          page.line.text

block defaultAndNone:
  var r = initReport(PageA4)
  r.paragraph("Text")
  r.newPage()
  r.paragraph("More")
  r.finish()
  let pages = r.take().shown
  doAssert pages.mapIt(it.texts.mapIt(it.text)) ==
    @[@["Text", "Page 1"], @["More", "Page 2"]]
  for page in drawnByHand(2, "").shown:
    doAssert page.texts.len == 0 and page.form == PdfRef()

block whereTheLineStands:
  # The text of these pages is 100 points from the left and 40 from the right.
  let right = PageA4.width - 40
  for footer in [
    "Page $page", "Page $page of $pages", "$pages pages, this is $page",
    "Page $page of $pages / Seite $page von $pages",
  ]:
    for align in TextAlign:
      let theme = ReportTheme(footerAlign: align, left: some(100.0), right: some(40.0))
      for count in [1, 9, 10, 12, 100, 1_000]:
        for page in drawnByHand(count, footer, theme).shown:
          let line = page.line
          case align
          of taLeft:
            doAssert near(line.x, 100), line.text
          of taRight:
            doAssert near(line.stop, right), line.text
          of taCentre:
            doAssert near(line.x - 100, right - line.stop), line.text

block heightInTheMargin:
  # The line takes 8 points above its baseline and 32/11 below it.
  for (size, bottom) in [(PageA4, 80.157480), (PageA6, 52.0), (PageA6, 11.0)]:
    let theme = ReportTheme(bottom: some(bottom))
    let page = drawnByHand(1, "$page/$pages", theme, size).shown[0]
    let y = page.line.y
    doAssert near(y - 32 / 11, bottom - (y + 8)), $y

block staysOnThePage:
  # Whatever the margins are.
  let size = PageSize(width: 200, height: 200)
  for footer in ["Report, page $page", "Report, page $page of $pages"]:
    var theme = ReportTheme(left: some(0.0), right: some(170.0))
    for page in drawnByHand(10, footer, theme, size).shown:
      doAssert near(page.line.x, 0)
    theme = ReportTheme(left: some(170.0), right: some(0.0), footerAlign: taLeft)
    for page in drawnByHand(10, footer, theme, size).shown:
      doAssert near(page.line.stop, 200)

block straightOntoThePage:
  # A line without the number of all pages, right behind what the page holds.
  let pdf = drawnByHand(1, "Page $page", size = PageA6)
  doAssert " l S Q\nq\n0.36 0.41 0.46 rg\n" &
    "BT /Helvetica 8 Tf 244.285795 23.454545 Td (Page 1) Tj ET\nQ\n" in pdf
  doAssert "/XObject" notin pdf

block sizeAndColour:
  let theme = ReportTheme(footerSize: 12, footerColor: rgb(0.1, 0.2, 0.3))
  let pdf = drawnByHand(2, "$page of $pages", theme)
  for page in pdf.shown:
    doAssert page.texts.allIt(it.size == 12)
  doAssert pdf.count("0.1 0.2 0.3 rg") == 2

block refusedText:
  for (footer, message) in [
    (
      "$seite",
      "report footer has \"$seite\": it takes $page, $pages, and $$ for a dollar",
    ),
    ("Page $pagevon", "has \"$pagevon\""),
    ("Page $", "has \"$\""),
    ("5 $ a page", "has \"$\""),
    ("Page $page \u6F22", "report footer: "),
    ("Page $page\nof $pages", "report footer: "),
    ("$page of \xFF $pages", "report footer: "),
  ]:
    refused(message):
      discard initReport(PageA4, footer = footer)

block refusedLook:
  for (theme, message) in [
    (ReportTheme(footerSize: 0), "report footer: "),
    (ReportTheme(footerSize: NaN), "report footer: "),
    (ReportTheme(footerColor: rgb(0, 2, 0)), "report footer: "),
    (
      ReportTheme(bottom: some(10.9)),
      "report footer needs 10.909 points, the bottom margin has 10.9",
    ),
  ]:
    refused(message):
      discard initReport(PageA4, theme = theme)
    discard initReport(PageA4, theme = theme, footer = "")
  # Without a number no digit is asked of the font.
  var letters: seq[(int, int)] = @[(ord(' '), 4)]
  for i, letter in "PRadegi": # In the order of the codes.
    letters.add (ord(letter), 5 + i)
  let theme =
    ReportTheme(bodyFont: TextFont(fromFile: true, face: triangleFont(letters)))
  discard initReport(PageA4, theme = theme, footer = "Ridge")
  refused("report footer: "):
    discard initReport(PageA4, theme = theme, footer = "Page $page")

block widerThanThePage:
  # "Page " and " of " take 32.02 points, and sixteen digits 71.168.
  let theme = ReportTheme(left: some(5.0), right: some(5.0))
  refused(
    "needs 103.192 points, with 8 digits for each number, the page is 103.19 wide"
  ):
    discard initReport(
      PageSize(width: 103.19, height: 200),
      theme = theme,
      footer = "Page $page of $pages",
    )
  let size = PageSize(width: 103.2, height: 200)
  let line = drawnByHand(1, "Page $page of $pages", theme, size).shown[0].line
  doAssert line.x >= 0 and line.stop <= 103.2

block pageAfterPage:
  proc chunks(): seq[string] =
    var r = initReport(PageA6, footer = "Page $page of $pages")
    result = @[]
    for i in 1 .. 40:
      r.paragraph("Page by page")
      r.newPage()
      result.add r.take()
      doAssert result[^1].count("/Type/Page/") == 1 and "/Subtype/Form" notin result[^1]
    r.finish()
    result.add r.take()
    doAssert result[^1].count("/Subtype/Form") == 40

  let first = chunks()
  doAssert first == chunks(), "the same calls gave other bytes"
  let forms = first.join.shown.mapIt(it.form.num)
  doAssert forms.deduplicate.len == 40, "each page has its own"

block refusedPage:
  # A page that the document refuses stays as it was, without a line in it.
  var other = initPdfDocument()
  let foreign = other.addImage(1, 1, 3, "\0\0\0")
  var r = initReport(PageA4, footer = "$page/$pages")
  r.content.image(foreign, 10, 10, 1, 1)
  let before = r.content.bytes
  for _ in 1 .. 2:
    refused("not in this document"):
      r.newPage()
    doAssert r.content.bytes == before
  # Nor does the form that it asked for keep the report from going on.
  r.content = Content()
  refused("document has no pages"):
    r.finish()
  r.content.line(0, 0, 9, 9, 1)
  r.finish()
  let pages = r.take().shown
  doAssert pages.len == 1 and pages[0].line.text == "1/1"

  # A page that comes again after a refusal has one form.
  r = initReport(PageA4, footer = "$page/$pages")
  r.content.image(foreign, 10, 10, 1, 1)
  refused("not in this document"):
    r.newPage()
  r.content = Content()
  r.content.line(0, 0, 9, 9, 1)
  r.finish()
  doAssert r.take().count("/Subtype/Form") == 1

block digitsOfAFontFile:
  # The font file keeps the digit that the forms alone show.
  var letters: seq[(int, int)] = @[(ord('/'), 5)]
  for i in 0 .. 9:
    letters.add (ord('0') + i, 10 + i)
  let face = triangleFont(letters)
  let theme =
    ReportTheme(bodyFont: TextFont(fromFile: true, face: face), right: some(200.0))
  let pdf = drawnByHand(3, "$page/$pages", theme)
  doAssert "<000D> <0033>" in pdf and "<000E> <0034>" notin pdf
  let last = "Td <000D0005000D> Tj"
  let x = pdf[0 ..< pdf.find(last)].splitWhitespace[^2].parseFloat
  doAssert near(x + face.textWidth(8, "3/3"), PageA4.width - 200), $x
  # The widest digit decides whether a line fits its page.
  refused("report footer needs "):
    discard initReport(
      PageSize(width: 16 * face.textWidth(8, "9"), height: 200),
      theme = ReportTheme(bodyFont: theme.bodyFont, left: some(1.0), right: some(1.0)),
      footer = "$page/$pages",
    )

when declared(getMaxMem): # Missing with -d:useMalloc, as under AddressSanitizer.
  block memoryOfAPage:
    var
      r = initReport(PageA4, footer = "Page $page of $pages", compressionLevel = 0)
      bytes, forms = 0
    let before = getMaxMem()
    for _ in 1 .. 100_000:
      r.content.line(9, 9, 99, 9, 1)
      r.newPage()
      let chunk = r.take()
      bytes += chunk.len
      forms += chunk.count("/Subtype/Form")
    let growth = getMaxMem() - before
    echo "peak grew by ", growth, " bytes for ", bytes
    # Of each page its form's handle is kept, and where its three objects are in the file.
    doAssert forms == 0 and growth < 25_000_000, $growth
    r.finish()
    let last = r.take()
    doAssert last.count("/Subtype/Form") == 100_000
    doAssert "(Page 100000 of 100000) Tj" in last

proc popplerText(): string =
  ## Poppler's pdftotext, or "" without it. Xpdf's lays text out in another way.
  result = findExe("pdftotext")
  if result.len > 0 and
      "Poppler" notin execCmdEx(quoteShellCommand([result, "-v"])).output:
    result = ""

block copiedAsOneLine:
  let tool = popplerText()
  if tool.len == 0:
    echo "Skipping Poppler's pdftotext (absent)"
  else:
    let folder = createTempDir("pagenumbers", "")
    defer:
      removeDir(folder)
    for (footer, says) in [
      ("Page $page of $pages", "Page # of 12"),
      ("Seite $page von $pages", "Seite # von 12"),
      ("$pages pages, this is $page", "12 pages, this is #"),
      ("Page $page of $pages / Seite $page von $pages", "Page # of 12 / Seite # von 12"),
    ]:
      let file = folder / "report.pdf"
      writeFile(file, drawnByHand(12, footer))
      let (output, code) = execCmdEx(quoteShellCommand([tool, file, "-"]))
      doAssert code == 0, output
      let lines = output.replace("\f", "").splitLines.filterIt(it.len > 0)
      doAssert lines == toSeq(1 .. 12).mapIt(says.replace("#", $it)), output
