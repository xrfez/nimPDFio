## Links of a written file, read back by this library; toutside.nim asks other programs.
## Before there were any, `link` did not compile. Each of these was taken out alone and
## failed the block named after it:
##
## links.nim: the target that is none, the size lost beside its corner (rectangles), a link
## wholly outside, by each side (outsideThePage), an empty address, malformed UTF-8, a
## control character of one byte and of two, `%XX`, a scheme, its first letter, `javascript:`
## and that in capitals (addresses), a negative page (pagesThatNeverCame), each check of a
## place (places), the object kept for a page ahead (pagesAheadAndBehind), the page that
## never came and which of several is named (pagesThatNeverCame), /Border, /F and /Contents
## (asWritten)
## content.nim: the four numbers (rectangles), a transform in force, its end with `saved`
## and with what is discarded, and that it outlasts a `layer` (movedBlocks), links of a
## discarded block (discarded), links in `==` (compared)
## document.nim: a link in a form (forms), the check of links before anything is written
## (outsideThePage), and of pages before `finish` writes (pagesThatNeverCame)
## report.nim: a page that has nothing but links, a refused page that is kept, and the check
## before the footers are written (reports); leaving the link check to addPage failed
## reportCalls, which checks refusal, unchanged state and a retry for each call.
## Removing the UTF-8 byte structure or scalar/shortest-form check failed
## malformedAddresses on the input that the removed check had refused.

import std/[assertions, math, options, sequtils, strutils]
import nimPDFio
import nimPDFio/[content, document]

const Sheet = PageSize(width: 200, height: 100)

template refusal(body: untyped): string =
  ## The message of the `PdfValueError` that `body` raises.
  var message = ""
  try:
    body
  except PdfValueError as e:
    message = e.msg
  doAssert message.len > 0, "not refused"
  message

template unmade(target: LinkTarget): string =
  refusal:
    discard target

proc finished(doc: var PdfDocument): string =
  doc.finish()
  doc.take()

proc told(data: string): seq[string] =
  ## Each link of a file: its page, box, target and text.
  result = @[]
  var r = openPdf(data)
  let pages = r.readPages
  var names = PdfNames()
  for number in 0 ..< pages.pageCount:
    for item in r.annotations(pages, names, r.page(pages, number)):
      doAssert item.kind == akLink
      doAssert item.faults == {} and item.target.faults == {}, $item.faults
      doAssert item.flags == {afPrint}, $item.flags
      doAssert item.id.num != 0, "not an object of its own"
      let
        box = item.box.get
        target =
          if item.target.kind == tgWeb:
            item.target.address
          else:
            "page " & $item.target.page.get
      result.add [
        $number, $box.left, $box.bottom, $box.right, $box.top, target, item.contents
      ].join(" ").strip
  doAssert r.notes.len == 0

proc written(c: Content): string =
  var doc = initPdfDocument()
  doc.addPage(Sheet, c)
  doc.finished

proc addressOf(target: LinkTarget): string =
  ## The address as the file has it.
  var c: Content
  c.link(1, 1, 5, 5, target)
  c.written.told[0]["0 1.0 1.0 6.0 6.0 ".len .. ^1]

block pagesAheadAndBehind:
  var doc = initPdfDocument()
  doAssert doc.pageCount == 0
  var first, second: Content
  first.link(
    10, 20, 30, 40, toWeb("https://a.example/x?y=1#z"), "The survey öffice Ω"
  )
  first.link(10.5, 20, 30, 40, toPage(2)) # Comes later, as the next one does.
  first.link(1, 2, 3, 4, toPage(1))
  first.link(1, 2, 3, 4, toPage(doc.pageCount)) # The page itself.
  doc.addPage(Sheet, first)
  doAssert doc.pageCount == 1
  second.link(5, 5, 10, 10, toPage(0))
  second.link(5, 5, 10, 10, toPage(2))
  doc.addPage(Sheet, second)
  doc.addPage(Sheet, "0 0 m 9 9 l S") # A page of operators can be led to as well.
  doAssert doc.pageCount == 3
  let data = doc.finished
  doAssert data.told ==
    @[
      "0 10.0 20.0 40.0 60.0 https://a.example/x?y=1#z The survey öffice Ω",
      "0 10.5 20.0 40.5 60.0 page 2", "0 1.0 2.0 4.0 6.0 page 1",
      "0 1.0 2.0 4.0 6.0 page 0", "1 5.0 5.0 15.0 15.0 page 0",
      "1 5.0 5.0 15.0 15.0 page 2",
    ], $data.told

block manyPages:
  # More pages than one node of the page tree holds, each led to from the first.
  var
    doc = initPdfDocument()
    contents: Content
  for number in countdown(99, 0):
    contents.link(1, 1, 5, 5, toPage(number))
  doc.addPage(Sheet, contents)
  for _ in 1 .. 99:
    doc.addPage(Sheet, "")
  doAssert doc.finished.told ==
    toSeq(countdown(99, 0)).mapIt("0 1.0 1.0 6.0 6.0 page " & $it)

block asWritten:
  var c: Content
  c.link(1, 2, 3, 4, toWeb("tel:+1"), "Call")
  c.link(1, 2, 3, 4, toPage(0))
  let data = c.written
  const Start = "<</Type/Annot/Subtype/Link/Rect[1 2 4 6]/Border[0 0 0]/F 4"
  doAssert Start & "/Contents(Call)/A<</S/URI/URI(tel:+1)>>>>" in data, data
  doAssert data.count(Start & "/Dest[") == 1, data
  doAssert "/XYZ null null null]" in data
  doAssert c.written == data, "the same calls give other bytes"
  doAssert "/Annots" notin written(Content())

block places:
  proc placeOf(place: PagePlace): PagePlace =
    var
      c: Content
      names = PdfNames()
    c.link(1, 1, 5, 5, toPage(0, place))
    var r = openPdf(c.written)
    let pages = r.readPages
    let target = r.annotations(pages, names, r.page(pages, 0))[0].target
    doAssert target.page == some(0) and target.faults == {}
    target.place

  let sound = [
    PagePlace(),
    PagePlace(top: some(300.5)),
    PagePlace(left: some(-1.0), top: some(0.0), zoom: some(1.5)),
    PagePlace(view: pvFit),
    PagePlace(view: pvFitH, top: some(80.0)),
    PagePlace(view: pvFitBV),
    PagePlace(
      view: pvFitR, left: some(1.0), bottom: some(2.0), right: some(3.0), top: some(4.0)
    ),
  ]
  for place in sound:
    doAssert placeOf(place) == place, $place

  doAssert unmade(toPage(0, PagePlace(top: some(Inf)))) ==
    "PDF place top outside -1e12..1e12: inf"
  doAssert unmade(toPage(0, PagePlace(left: some(NaN)))) ==
    "PDF place left outside -1e12..1e12: nan"
  doAssert unmade(toPage(0, PagePlace(zoom: some(2e12)))) ==
    "PDF place zoom outside -1e12..1e12: 2000000000000.0"
  doAssert unmade(toPage(0, PagePlace(zoom: some(0.0)))) ==
    "PDF place zoom not above 0: 0.0"
  const Unfit = "PDF place with numbers that do not fit its view, "
  doAssert unmade(toPage(0, PagePlace(view: pvFit, top: some(1.0)))) ==
    Unfit & "Fit: see PlaceView"
  doAssert unmade(toPage(0, PagePlace(view: pvFitR, top: some(1.0)))) ==
    Unfit & "FitR: see PlaceView"

block pagesThatNeverCame:
  doAssert unmade(toPage(-1)) == "PDF link to a negative page number: -1"
  var
    doc = initPdfDocument()
    c, d: Content
  doc.addPage(Sheet, "")
  c.link(1, 1, 5, 5, toPage(2))
  c.link(1, 1, 5, 5, toPage(9))
  c.link(1, 1, 5, 5, toPage(3))
  c.link(1, 1, 5, 5, toPage(int.high))
  doc.addPage(Sheet, c)
  d.link(1, 1, 5, 5, toPage(4))
  d.link(1, 1, 5, 5, toPage(9))
  doc.addPage(Sheet, d)
  discard doc.take()
  doAssert refusal(doc.finish()) ==
    "PDF link on page 1 leads to page 9, but the document has 3 pages (counted from 0)"
  doAssert doc.take().len == 0, "written before the refusal"

  # What is missing can still be added.
  var late = initPdfDocument()
  late.addPage(Sheet, d)
  for _ in 1 .. 8:
    late.addPage(Sheet, "")
  doAssert refusal(late.finish()) ==
    "PDF link on page 0 leads to page 9, but the document has 9 pages (counted from 0)"
  late.addPage(Sheet, "")
  doAssert late.finished.told ==
    @["0 1.0 1.0 6.0 6.0 page 4", "0 1.0 1.0 6.0 6.0 page 9"]

block rectangles:
  var c: Content
  let web = toWeb("https://a.example")
  c.link(1, 1, 5, 5, web)
  let before = c
  for bad in [NaN, Inf, -Inf, 2e12]:
    doAssert refusal(c.link(bad, 1, 5, 5, web)).startsWith(
      "PDF x of the link's corner outside "
    )
    doAssert refusal(c.link(1, bad, 5, 5, web)).startsWith(
      "PDF y of the link's corner outside "
    )
  for bad in [NaN, Inf, 2e12, 0.0, -5.0, 1e-7]:
    doAssert refusal(c.link(1, 1, bad, 5, web)).startsWith("PDF link width outside ")
    doAssert refusal(c.link(1, 1, 5, bad, web)).startsWith("PDF link height outside ")
  const Lost = "PDF link too small for a corner so far out"
  doAssert refusal(c.link(1e11, 1, 1e-6, 5, web)) == Lost
  doAssert refusal(c.link(1, 1e11, 5, 1e-6, web)) == Lost
  doAssert refusal(c.link(1, 1, 5, 5, LinkTarget())) ==
    "PDF link without a target: use toWeb or toPage"
  doAssert refusal(c.link(1, 1, 5, 5, web, "\xFF")) == "invalid UTF-8 before byte 1"
  doAssert refusal(c.link(1, 1, 5, 5, web, "a\e")) ==
    "U+001B at byte 1 cannot be in PDF text"
  doAssert c == before

block outsideThePage:
  let target = toPage(0)
  for (x, y) in [(200.0, 10.0), (-5.0, 10.0), (10.0, 100.0), (10.0, -5.0)]:
    var
      doc = initPdfDocument()
      c: Content
    c.text(1, 1, sfHelvetica, 9, "x")
    c.link(1, 1, 5, 5, toPage(7))
    c.link(x, y, 5, 5, target)
    let start = doc.take()
    doAssert refusal(doc.addPage(Sheet, c)) ==
      "PDF link wholly outside its page: link 2 of the page"
    doAssert doc.take().len == 0, "written before the refusal"
    doAssert doc.pageCount == 0
    # The refused page left nothing behind, also not that page 7 should come.
    doc.addPage(Sheet, "")
    doAssert told(start & doc.finished).len == 0
  var partly: Content
  for (x, y) in [(199.0, 10.0), (-4.0, 10.0), (10.0, 99.0), (10.0, -4.0)]:
    partly.link(x, y, 5, 5, target)
  doAssert partly.written.told ==
    @[
      "0 199.0 10.0 204.0 15.0 page 0", "0 -4.0 10.0 1.0 15.0 page 0",
      "0 10.0 99.0 15.0 104.0 page 0", "0 10.0 -4.0 15.0 1.0 page 0",
    ]

block movedBlocks:
  let target = toPage(0)
  var
    doc = initPdfDocument()
    c: Content
  let roads = doc.addLayer("Roads")

  template refused() =
    let count = c.links.len
    try:
      c.link(1, 1, 5, 5, target)
      doAssert false, "not refused"
    except PdfUnsupportedError as e:
      doAssert e.feature == "a link inside transform or rotate"
      doAssert e.msg == "unsupported PDF feature: a link inside transform or rotate"
    doAssert c.links.len == count

  template accepted() =
    let count = c.links.len
    c.link(1, 1, 5, 5, target)
    doAssert c.links.len == count + 1

  c.saved:
    accepted()
    c.rotate(90)
    refused()
    c.saved:
      refused()
      c.layer(roads):
        refused()
    refused()
  accepted()
  c.saved:
    c.saved:
      c.transform(1, 0, 0, 1, 5, 5)
      refused()
    accepted()
    # A layer ends without taking its transform back.
    c.layer(roads):
      c.transform(1, 0, 0, 1, 5, 5)
    refused()
  accepted()
  c.saved:
    try:
      c.layer(roads):
        c.transform(1, 0, 0, 1, 5, 5)
        raise newException(PdfValueError, "on purpose")
    except PdfValueError:
      discard
    accepted() # The transform went with the block.
    doAssert refusal(c.transform(NaN, 0, 0, 1, 5, 5)).len > 0
    accepted()

block discarded:
  var
    doc = initPdfDocument()
    c: Content
  let roads = doc.addLayer("Roads", visible = false)
  c.link(1, 1, 5, 5, toPage(0))
  try:
    c.saved:
      c.link(2, 2, 5, 5, toPage(8))
      c.layer(roads):
        c.link(3, 3, 5, 5, toPage(9))
      raise newException(PdfValueError, "on purpose")
  except PdfValueError:
    discard
  c.layer(roads):
    c.link(4, 4, 5, 5, toPage(0)) # Works, whether the layer shows or not.
  let copy = c
  c.link(5, 5, 5, 5, toPage(1))
  doc.addPage(Sheet, copy)
  doc.addPage(Sheet, c)
  const Kept = ["1.0 1.0 6.0 6.0 page 0", "4.0 4.0 9.0 9.0 page 0"]
  doAssert doc.finished.told ==
    Kept.mapIt("0 " & it) & Kept.mapIt("1 " & it) & @["1 5.0 5.0 10.0 10.0 page 1"]

block compared:
  var a, b: Content
  a.link(1, 1, 5, 5, toPage(0), "x")
  doAssert a != b
  b.link(1, 1, 5, 5, toPage(0), "y")
  doAssert a != b
  b = Content()
  b.link(1, 1, 5, 5, toPage(0), "x")
  doAssert a == b

block forms:
  var
    doc = initPdfDocument()
    drawing, page: Content
  let form = doc.reserveForm()
  drawing.link(1, 1, 5, 5, toPage(0))
  doAssert refusal(doc.putForm(form, Sheet, drawing)) ==
    "PDF link in a form: only a page can hold one"
  doc.putForm(form, Sheet, Content()) # The form still waits.
  page.image(form, 0, 0, 1, 1)
  doc.addPage(Sheet, page)
  doAssert doc.finished.told.len == 0

block addresses:
  for (given, expected) in {
    "https://a.example/a b": "https://a.example/a%20b",
    "https://a.example/ü/Ω😀": "https://a.example/%C3%BC/%CE%A9%F0%9F%98%80",
    "https://a.example/\xED\x9F\xBF\xEE\x80\x80\xF4\x8F\xBF\xBF":
      "https://a.example/%ED%9F%BF%EE%80%80%F4%8F%BF%BF",
    "https://a.example/\u00A0": "https://a.example/%C2%A0",
    "https://a.example/a%20b%c3%BC%": "https://a.example/a%20b%c3%BC%",
    "https://a.example/(x)\\<y>": "https://a.example/(x)\\<y>",
    "mailto:ann@a.example?subject=Hi there": "mailto:ann@a.example?subject=Hi%20there",
    "tel:+41-44-000": "tel:+41-44-000",
    "x-app+1.0:open": "x-app+1.0:open",
    "https://a.example/?q=javascript:x": "https://a.example/?q=javascript:x",
  }:
    let found = toWeb(given).addressOf
    doAssert found == expected, found
  let long = "https://a.example/" & 'x'.repeat(10_000)
  doAssert toWeb(long).addressOf == long

  doAssert unmade(toWeb("")) == "PDF link address is empty"
  doAssert unmade(toWeb("https://a\xFFb")) ==
    "PDF link address with invalid UTF-8 at byte 9"
  for bad in ["\n", "\0", "\x1F", "\x7F", "\u0080", "\u009F"]:
    doAssert unmade(toWeb("https://a" & bad)) ==
      "PDF link address with a control character at byte 9"
  for bad in [
    "example.org", "/a:b", ":x", "1a:b", " https://a", "java%73cript:x", "ü:x"
  ]:
    doAssert unmade(toWeb(bad)) ==
      "PDF link address without a scheme: write https:// before it"
  for bad in ["javascript:alert(1)", "JavaScript:x"]:
    doAssert unmade(toWeb(bad)) == "PDF link address with javascript:"

block malformedAddresses:
  var accepted: seq[string]
  for (name, bytes) in {
    "invalid continuation": "\xC3A",
    "surrogate": "\xED\xA0\x80",
    "overlong form": "\xE0\x80\xAF",
    "above U+10FFFF": "\xF4\x90\x80\x80",
  }:
    try:
      discard toWeb("https://a" & bytes)
      accepted.add name
    except PdfValueError as error:
      doAssert error.msg == "PDF link address with invalid UTF-8 at byte 9", error.msg
  doAssert accepted.len == 0, "accepted malformed UTF-8: " & accepted.join(", ")

block reports:
  var r = initReport(PageA4, footer = "Page $page of $pages")
  r.content.link(1, 1, 5, 5, toPage(1)) # Nothing else stands on this page.
  r.newPage()
  r.paragraph("Text")
  r.content.link(900, 1, 5, 5, toPage(0))
  for _ in 1 .. 2:
    # A refused page stays in the report.
    doAssert refusal(r.newPage()) ==
      "PDF link wholly outside its page: link 1 of the page"
  r.content = Content()
  r.content.link(2, 2, 5, 5, toPage(2))
  doAssert refusal(r.finish()) ==
    "PDF link on page 1 leads to page 2, but the document has 2 pages (counted from 0)"
  r.paragraph("The page that was missing")
  r.finish()
  doAssert r.take().told == @["0 1.0 1.0 6.0 6.0 page 1", "1 2.0 2.0 7.0 7.0 page 2"]

type ReportCall = enum
  rcParagraph
  rcHeading
  rcSpace
  rcPicture
  rcBeginTable
  rcRow
  rcRows
  rcEndTable
  rcTotal
  rcNewPage
  rcFinish
  rcNeed
  rcContent
  rcMoveTo

proc call(r: var Report, action: ReportCall, picture: ImageHandle) =
  case action
  of rcParagraph:
    r.paragraph("word ".repeat(3000))
  of rcHeading:
    r.heading("Another heading")
  of rcSpace:
    r.space(20)
  of rcPicture:
    r.picture(picture, 10, 20)
  of rcBeginTable:
    r.beginTable([column("Head")])
  of rcRow:
    r.row("Second")
  of rcRows:
    r.row(["Second"])
  of rcEndTable:
    r.endTable()
  of rcTotal:
    r.endTable(["Total"])
  of rcNewPage:
    r.newPage()
  of rcFinish:
    r.finish()
  of rcNeed:
    r.need(635)
  of rcContent:
    discard r.content
  of rcMoveTo:
    r.moveTo(r.bottom + 60)

proc reportCall(
    r: var Report, page: var Content, action: ReportCall, bad: bool
): string =
  # The mutable page view is obtained before a table opens or a heading waits.
  page.text(1, 1, sfHelvetica, 9, "Before")
  let picture = r.document.addImage(1, 1, 1, "\xFF")
  case action
  of rcParagraph, rcNewPage, rcFinish:
    r.heading("Waiting")
  of rcHeading:
    r.heading("Waiting")
    r.space(650)
  of rcBeginTable:
    r.moveTo(r.bottom + 4)
  of rcRow, rcRows, rcEndTable, rcTotal:
    r.beginTable([column("Head")])
    r.row("First")
  of rcNeed, rcContent, rcMoveTo:
    r.heading("First heading")
    r.heading("Waiting")
    if action != rcNeed:
      r.space(650)
  of rcSpace, rcPicture:
    discard

  result = r.take()
  if bad:
    let mended = page
    page.link(700, 1, 5, 5, toPage(0))
    let before = page
    let y = r.y
    var message = ""
    try:
      r.call(action, picture)
    except PdfValueError as error:
      message = error.msg
    const Outside = "PDF link wholly outside its page: link 1 of the page"
    let prefix =
      case action
      of rcPicture, rcEndTable: "report block 1 (page 1): "
      of rcRow, rcRows: "report block 1 (page 1): table row 2: "
      of rcTotal: "report block 1 (page 1): table total: "
      else: ""
    if message != prefix & Outside:
      return $action & ": " & (if message.len == 0: "link accepted" else: message)
    if page != before or r.y != y or r.take().len != 0:
      return $action & ": moved or drew before refusing the link"
    page = mended

  r.call(action, picture)
  if action in {rcBeginTable, rcRow, rcRows}:
    r.endTable("Total")
  if action != rcFinish:
    r.paragraph("After")
    r.finish()
  result.add r.take()

block reportCalls:
  var failures: seq[string]
  for action in ReportCall:
    var clean = initReport(PageA4)
    var repaired = initReport(PageA4)
    let expected = reportCall(clean, clean.content, action, bad = false)
    let actual = reportCall(repaired, repaired.content, action, bad = true)
    if actual != expected:
      failures.add(
        if actual.startsWith("%PDF"):
          $action & ": retry changed the PDF"
        else:
          actual
      )
  doAssert failures.len == 0, failures.join("\n")
