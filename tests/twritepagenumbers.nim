## The line with the page number at the foot of a report's pages, read from the content
## streams and from the form that they share, and by pdftotext where it is installed.
## Without reportfooter.nim none of this compiled.
##
## Removed one at a time: the check of a name behind a `$`, and that of `$page` on both sides
## of `$pages`, failed refusedText, and so did the trial of the text at the start. The check
## of the height failed refusedLook, that of the width widerThanThePage. Without either
## limit of the place where the two parts meet staysOnThePage failed. A form reserved for
## each page, or written without having been drawn, failed whatTheLineSays, as did an empty
## text and a form for a line without a total. Drawing or checking an empty line failed
## defaultAndNone and refusedLook, asking for digits without a number refusedLook too.
## Measuring by the 0 alone failed digitsOfAFontFile. Moving a page before its pictures are
## looked up, or keeping the form after it was written, failed refusedPage. Exporting the
## two doors from nimPDFio failed the first check.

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
    box: array[4, float64] # Of the form, on the page.

func number(o: PdfObject): float64 =
  if o.kind == pkInt:
    float64(o.intVal)
  else:
    o.realVal

proc texts(
    scan: var ContentScanner,
    cm: var array[6, float64],
    drawn: var string,
    before: var int,
): seq[Text] =
  ## The texts of a stream, the last object that it draws, with its matrix, and the number
  ## of texts before it.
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
      for i in 0 .. 5:
        cm[i] = scan.number(6 - i)
    of op"Do":
      doAssert scan.readName(1, drawn)
      before = result.len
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
      cm: array[6, float64]
      drawn = ""
      before = 0
    for stream in source.contents:
      scan.addStream(reader.decoded(stream))
    var page = Page()
    page.texts = scan.texts(cm, drawn, before)
    if drawn.len > 0:
      page.form = source.resources["XObject"].dictVal[drawn].refVal
      let form = reader.load(page.form).streamDict
      doAssert form["Subtype"].nameVal == PdfName("Form") and
        cm[0 .. 3] == [1.0, 0, 0, 1]
      for side in 0 .. 3:
        page.box[side] = cm[4 + side mod 2] + form["BBox"].arrayVal[side].number
      var
        inner: ContentScanner
        noCm: array[6, float64]
        nothing = ""
        none = 0
      inner.addStream(reader.decoded(page.form))
      for text in inner.texts(noCm, nothing, none):
        var moved = text
        moved.x += cm[4]
        moved.y += cm[5]
        page.texts.insert(moved, before)
      doAssert nothing == ""
    result.add page

func near(a, b: float64): bool =
  abs(a - b) < 0.00001

func width(text: Text): float64 =
  sfHelvetica.textWidth(text.size, text.text)

func line(page: Page): string =
  ## What a reader sees of a page without other text. Its parts touch one another.
  result = ""
  for i in 0 .. page.texts.high:
    doAssert page.texts[i].text.len > 0, "an empty text"
    if i > 0:
      let last = page.texts[i - 1]
      doAssert near(last.x + last.width, page.texts[i].x) and last.y == page.texts[i].y
    result.add page.texts[i].text

func start(page: Page): float64 =
  page.texts[0].x

func stop(page: Page): float64 =
  page.texts[^1].x + page.texts[^1].width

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
    ("Ridge Ltd, $$1 a page", "Ridge Ltd, $1 a page"),
    ("$$page $page$$$pages", "$page #$@"),
  ]:
    for count in [1, 9, 10, 100]:
      let pages = drawnByHand(count, footer).shown
      doAssert pages.len == count
      for i, page in pages:
        doAssert (page.form != PdfRef()) == ("@" in says), "a form without a total"
        doAssert page.line == says.multiReplace(("#", $(i + 1)), ("@", $count)),
          page.line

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

block atTheRight:
  let edge = initReport(PageA4).right
  var place = -1.0
  for (count, further) in [(1, 0), (9, 0), (10, 1), (100, 2), (1_000, 3)]:
    let pages = drawnByHand(count, "Page $page of $pages").shown
    for page in pages:
      doAssert near(page.stop, edge + 4.448 * float64(further)), $count
      # The total stands at one place in every report, with its box around it.
      place = max(place, page.texts[1].x)
      doAssert near(page.texts[1].x, place)
      doAssert page.box[0] < place and page.box[2] > page.stop
  for count in [9, 10]:
    for page in drawnByHand(count, "Page $page").shown:
      doAssert near(page.stop, edge)
    for page in drawnByHand(count, "$pages pages, this is $page").shown:
      doAssert near(page.stop, edge)
      doAssert page.box[0] < page.start and page.box[2] > page.texts[0].x

block centredAndLeft:
  for footer in ["Page $page of $pages", "$pages pages, this is $page", "Page $page"]:
    for (count, digits) in [(9, 0.0), (10, 1.0)]:
      let off =
        if "$pages" in footer:
          digits * 4.448 / 2
        else:
          0.0
      let theme =
        ReportTheme(footerAlign: taCentre, left: some(100.0), right: some(40.0))
      for page in drawnByHand(count, footer, theme).shown:
        let middle = (page.start + page.stop) / 2
        doAssert near(abs(middle - (PageA4.width + 60) / 2), off), footer
  let theme = ReportTheme(footerAlign: taLeft, left: some(50.0))
  for page in drawnByHand(10, "Page $page of $pages", theme).shown:
    doAssert near(page.start, 50)

block heightInTheMargin:
  # The line takes 8 points above its baseline and 32/11 below it.
  for (size, bottom) in [(PageA4, 80.157480), (PageA6, 52.0), (PageA6, 11.0)]:
    let theme = ReportTheme(bottom: some(bottom))
    let page = drawnByHand(1, "$page/$pages", theme, size).shown[0]
    let y = page.texts[0].y
    doAssert near(y - 32 / 11, bottom - (y + 8)), $y
    doAssert page.box[1] < y - 32 / 11 and page.box[3] > y + 8

block staysOnThePage:
  # Room for eight digits of the total, whatever the margins are.
  let size = PageSize(width: 200, height: 200)
  let digits = 8 * 4.448
  var theme = ReportTheme(left: some(0.0), right: some(0.0))
  for page in drawnByHand(10, "$page of $pages", theme, size).shown:
    doAssert near(page.texts[1].x + sfHelvetica.textWidth(8, " of ") + digits, 200)
  theme.footerAlign = taLeft
  for page in drawnByHand(10, "$pages: $page", theme, size).shown:
    doAssert near(page.texts[1].x, digits + sfHelvetica.textWidth(8, ": "))
  # The page's own part stays on it too.
  theme.left = some(170.0)
  for page in drawnByHand(10, "$pages pages, this is $page", theme, size).shown:
    doAssert near(page.stop, 200)
  theme = ReportTheme(left: some(0.0), right: some(170.0))
  for page in drawnByHand(10, "Page $page of $pages", theme, size).shown:
    doAssert near(page.start, 0)

block sizeAndColour:
  let theme = ReportTheme(footerSize: 12, footerColor: rgb(0.1, 0.2, 0.3))
  let pdf = drawnByHand(2, "$page of $pages", theme)
  for page in pdf.shown:
    doAssert page.texts.allIt(it.size == 12)
  doAssert pdf.count("0.1 0.2 0.3 rg") == 3, "two pages and the form"

block refusedText:
  for (footer, message) in [
    (
      "$seite",
      "report footer has \"$seite\": it takes $page, $pages, and $$ for a dollar",
    ),
    ("Page $pagevon", "has \"$pagevon\""),
    ("Page $", "has \"$\""),
    ("5 $ a page", "has \"$\""),
    ("$page of $pages, $page", "report footer mixes $page and $pages"),
    ("$pages, $page, $pages", "report footer mixes $page and $pages"),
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
  let page = drawnByHand(
    1, "Page $page of $pages", theme, PageSize(width: 103.2, height: 200)
  ).shown[0]
  doAssert page.start >= 0 and page.stop <= 103.2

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
    doAssert result[^1].count("/Subtype/Form") == 1

  let first = chunks()
  doAssert first == chunks(), "the same calls gave other bytes"
  let pages = first.join.shown
  doAssert pages.allIt(it.form == pages[0].form)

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
  doAssert pages.len == 1 and pages[0].line == "1/1"

block digitsOfAFontFile:
  # The font file keeps the digit that the form alone shows. The widest digit counts.
  var letters: seq[(int, int)] = @[(ord('/'), 5)]
  for i in 0 .. 9:
    letters.add (ord('0') + i, 10 + i)
  let face = triangleFont(letters)
  let theme =
    ReportTheme(bodyFont: TextFont(fromFile: true, face: face), right: some(200.0))
  let pdf = drawnByHand(3, "$page/$pages", theme)
  doAssert "<000D> <0033>" in pdf and "<000E> <0034>" notin pdf
  let own = "Td <000B> Tj"
  let x = pdf[0 ..< pdf.find(own)].splitWhitespace[^2].parseFloat
  let stop = x + face.textWidth(8, "1/") + face.textWidth(8, "9")
  doAssert near(stop, PageA4.width - 200), $stop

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
    # The place of each object in the file is kept, 8 bytes for each of 200,000.
    doAssert forms == 0 and growth < 6_000_000, $growth
    r.finish()
    let last = r.take()
    doAssert last.count("/Subtype/Form") == 1 and "( of 100000) Tj" in last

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
    ]:
      let file = folder / "report.pdf"
      writeFile(file, drawnByHand(12, footer))
      let (output, code) = execCmdEx(quoteShellCommand([tool, file, "-"]))
      doAssert code == 0, output
      let lines = output.replace("\f", "").splitLines.filterIt(it.len > 0)
      doAssert lines == toSeq(1 .. 12).mapIt(says.replace("#", $it)), output
