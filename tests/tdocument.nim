## Opacity was missing. Disabling file reuse duplicated graphics states,
## and omitting the page resource checks broke the exact dictionaries.
## Dropping restore left unbalanced page streams.
## Initially initPdfDocument was missing. Disabling node rollover breaks
## the 32-child bound. Keeping a copy of each stream breaks the heap limit.
## Metadata and input checks were removed separately.
## The Content overload was missing. Disabling font reuse and empty font
## omission separately broke the page resources. The README table was missing.
## Adding a Content copied its bytes and kept the original.
## The drawing example of docs/ was compiled by no test.
## The examples of README.md and docs/ are checked in their unpacked streams.
## Packing at level 0 anyway failed "page copied on its way".
## The old title encoder missed PDFDocEncoding and allowed ESC. Omitting either
## early writer state check validated inputs before rejecting the closed writer.
## Removing the minimum height check let a zero-height page be written. The error
## did not say which side was wrong.
## Keeping the original date offset wrote +01'00' for Berlin in winter.
## Removing the initialization check in pdfDate raised AssertionDefect for an
## unset DateTime. The year checks cover the UTC year across the date boundary.
## A default document wrote a file with no header. Without the early finish
## state check, a default document reports that it has no pages.
## Restoring the raw addPage resources parameter accepts a missing font reference.
## Omitting `{.gcsafe.}` on addObject's forward declaration left finish unusable
## from a thread.

import std/[assertions, importutils, macros, strutils, times]
import nimPDFio
import nimDeflate/inflate

const Sheet = PageSize(width: 612.5, height: 792)

proc numberAfter(body, key: string): int =
  let pos = body.find(key)
  doAssert pos >= 0, "missing " & key
  let start = pos + key.len
  result = parseInt(body[start ..< body.find({' ', '/', '>'}, start)])

proc objectsByNumber(pdf: string): seq[string] =
  # Follow the xref rather than assuming any particular allocation order.
  let table = pdf.rfind("\nxref\n") + 6
  let count = parseInt(pdf[table + 2 ..< pdf.find('\n', table)])
  result = newSeq[string](count)
  var pos = pdf.find('\n', table) + 1
  for i in 1 ..< count:
    pos += 20
    let offset = parseInt(pdf[pos ..< pos + 10])
    let header = $i & " 0 obj\n"
    doAssert pdf.continuesWith(header, offset)
    result[i] = pdf.substr(offset + header.len, pdf.find("\nendobj", offset) - 1)

proc unpacked(pdf: string): string =
  ## `pdf` followed by what each of its packed streams holds.
  result = pdf
  for body in pdf.objectsByNumber():
    if "/Filter/FlateDecode" in body:
      let start = body.find("\nstream\n") + "\nstream\n".len
      let data = body[start ..< body.rfind("\nendstream")]
      let content = inflate(data.toOpenArrayByte(0, data.high), 1 shl 20)
      doAssert content.status == isOk
      for value in content.data:
        result.add char(value)

proc walk(
    objects: seq[string], id, parent: int, visited: var seq[bool], page: var int
) =
  doAssert not visited[id], "duplicate page or node"
  visited[id] = true
  let body = objects[id]
  if parent == 0:
    doAssert "/Parent" notin body, "root has a parent"
  else:
    doAssert body.numberAfter("/Parent ") == parent, "wrong parent"
  if "/Type/Pages" in body:
    let first = body.find("/Kids[") + "/Kids[".len
    let kids = body[first ..< body.find(']', first)].splitWhitespace()
    doAssert kids.len mod 3 == 0
    doAssert kids.len div 3 in 1 .. 32, "invalid child count"
    let before = page
    for i in countup(0, kids.high, 3):
      doAssert kids[i + 1] == "0" and kids[i + 2] == "R"
      walk(objects, parseInt(kids[i]), id, visited, page)
    doAssert body.numberAfter("/Count ") == page - before, "wrong descendant count"
  else:
    doAssert "/Type/Page" in body
    doAssert "/MediaBox[0 0 612.5 792]" in body
    doAssert "/Resources<<>>" in body
    inc page
    let stream = objects[body.numberAfter("/Contents ")]
    doAssert "\nstream\n% page " & $page & "\nendstream" in stream, "wrong page order"

block pageTrees:
  for count in [1, 32, 33, 1024, 1025, 3000]:
    var d = initPdfDocument()
    var pdf = ""
    for i in 1 .. count:
      d.addPage(Sheet, "% page " & $i)
      let chunk = d.take()
      doAssert "/Type/Page/" in chunk
      doAssert "\nstream\n% page " & $i & "\nendstream" in chunk
      pdf.add chunk
    d.finish()
    pdf.add d.take()
    doAssert d.take() == ""
    doAssert pdf.startsWith("%PDF-1.7\n")
    doAssert "/Info" notin pdf
    let objects = objectsByNumber(pdf)
    let catalog = objects[pdf.numberAfter("/Root ")]
    doAssert "/Type/Catalog" in catalog
    let root = catalog.numberAfter("/Pages ")
    doAssert "/Type/Pages" in objects[root]
    var visited = newSeq[bool](objects.len)
    var page = 0
    walk(objects, root, 0, visited, page)
    doAssert page == count
    doAssert pdf.count("/Type/Page/") == count

static:
  var d: PdfDocument
  var fonts, resources: PdfDict
  fonts["F"] = toPdf(PdfRef(num: 77))
  resources["Font"] = toPdf(fonts)
  doAssert not compiles(d.addPage(Sheet, "BT /F 10 Tf ET", resources = resources)),
    "raw addPage accepted a named resource dictionary"
  doAssert not compiles(d.addPage(Sheet, "BT /F 10 Tf ET", resources)),
    "raw addPage accepted a positional resource dictionary"

proc onePage(d: sink PdfDocument): string =
  var d = d
  d.addPage(Sheet, "q\nQ")
  d.finish()
  result = d.take()
  doAssert "/Resources<<>>" in result

block metadata:
  let plain = onePage(initPdfDocument("Plan (A)"))
  doAssert plain == onePage(initPdfDocument("Plan (A)"))
  doAssert "/CreationDate" notin plain
  let info = plain.objectsByNumber()[plain.numberAfter("/Info ")]
  doAssert "/Title(Plan \\(A\\))" in info, "missing ASCII title"
  let unicode =
    onePage(initPdfDocument("Aé水😀", dateTime(2026, mDec, 23, 12, zone = utc())))
  let meta = unicode.objectsByNumber()[unicode.numberAfter("/Info ")]
  var expected = ""
  expected.addPdf(toPdf("\xFE\xFF\x00A\x00\xE9\x6C\x34\xD8\x3D\xDE\x00"))
  doAssert "/Title" & expected in meta, "wrong UTF-16BE title"
  doAssert "/CreationDate(D:20261223120000Z)" in meta, "missing creation date"
  let dated =
    onePage(initPdfDocument(creationDate = dateTime(2026, mJan, 1, zone = utc())))
  doAssert "/Title" notin dated
  doAssert "/CreationDate(D:20260101000000Z)" in dated
  static:
    doAssert not compiles(initPdfDocument("", "yesterday"))
    doAssert not declared(PdfDate), "the facade exported PdfDate"
  doAssertRaises PdfValueError:
    discard initPdfDocument("\xC3")
  doAssertRaises PdfValueError:
    discard initPdfDocument("\xED\xA0\x80")

proc zoneEastOfUtc(seconds: int): Timezone =
  ## A zone of one fixed offset, whatever zone the machine is in.
  proc fromTime(time: Time): ZonedTime {.tags: [], raises: [], gcsafe.} =
    ZonedTime(time: time, utcOffset: -seconds, isDst: false)

  proc fromClock(clock: Time): ZonedTime {.tags: [], raises: [], gcsafe.} =
    fromTime(clock - initDuration(seconds = seconds))

  result = newTimezone("fixed " & $seconds, fromTime, fromClock)

proc writtenDate(date: DateTime): string =
  let pdf = onePage(initPdfDocument(creationDate = date))
  let start = pdf.find("/CreationDate(") + "/CreationDate(".len
  result = pdf[start ..< pdf.find(')', start)]

block unsetCreationDate:
  var date: DateTime
  try:
    discard initPdfDocument(creationDate = date)
    doAssert false, "accepted an unset creation date"
  except PdfValueError as e:
    doAssert e.msg == "PDF creation date is not set", e.msg

block creationDateZones:
  for (seconds, expected) in [
    (3600, "D:20261223113015Z"), # Berlin in winter
    (7200, "D:20261223103015Z"),
    (-18000, "D:20261223173015Z"), # New York in winter
    (-12600, "D:20261223160015Z"),
    (20700, "D:20261223064515Z"),
    (0, "D:20261223123015Z"),
    (1172, "D:20261223121043Z"), # Amsterdam before 1937
    (-1172, "D:20261223124947Z"),
    (86400, "D:20261222123015Z"),
  ]:
    let date = dateTime(2026, mDec, 23, 12, 30, 15, zone = zoneEastOfUtc(seconds))
    doAssert date.writtenDate == expected, date.writtenDate & " for " & expected
  let newYear = dateTime(2026, mDec, 31, 23, 59, 59, zone = zoneEastOfUtc(-3600))
  doAssert newYear.writtenDate == "D:20270101005959Z"
  let lastUtcYear = dateTime(10_000, mJan, 1, zone = zoneEastOfUtc(3600))
  doAssert lastUtcYear.writtenDate == "D:99991231230000Z"

block impossibleCreationDates:
  template rejects(date: DateTime, field: string) =
    try:
      discard initPdfDocument(creationDate = date)
      doAssert false, "accepted " & field
    except PdfValueError as e:
      doAssert e.msg == "PDF date out of range: " & field, e.msg

  rejects(dateTime(10_000, mJan, 1, zone = utc()), "year 10000")
  rejects(dateTime(-1, mJan, 1, zone = utc()), "year -1")
  rejects(
    dateTime(9999, mDec, 31, 23, 59, 59, zone = zoneEastOfUtc(-3600)), "year 10000"
  )
  rejects(dateTime(0, mJan, 1, zone = zoneEastOfUtc(3600)), "year -1")

block titleEncoding:
  let latin = onePage(initPdfDocument("Café"))
  var encoded = ""
  encoded.addPdf(toPdf("Caf\xE9"))
  doAssert "/Title" & encoded in latin, "title did not use PDFDocEncoding"
  doAssertRaises PdfValueError:
    discard initPdfDocument("before\eafter")

block lifecycle:
  var d = initPdfDocument()
  doAssertRaises PdfValueError:
    d.finish()
  doAssertRaises PdfValueError:
    d.addPage(PageSize(width: 0, height: 10), "invalid")
  doAssertRaises PdfValueError:
    d.addPage(PageSize(width: 10, height: 0), "")
  doAssertRaises PdfValueError:
    d.addPage(PageSize(width: 10, height: NaN), "")
  d.addPage(Sheet, "")
  d.finish()
  let pdf = d.take()
  doAssert "invalid" notin pdf
  doAssert "/Count 1" in pdf
  doAssertRaises AssertionDefect:
    d.addPage(Sheet, "")
  doAssertRaises AssertionDefect:
    d.addPage(PageSize(width: 0, height: 0), "")
  var drawing: Content
  drawing.saved:
    doAssertRaises AssertionDefect:
      d.addPage(Sheet, drawing)
  doAssertRaises AssertionDefect:
    d.finish()

block useWithoutInit:
  var d: PdfDocument
  doAssertRaises AssertionDefect:
    d.addPage(Sheet, "")
  var drawing: Content
  doAssertRaises AssertionDefect:
    d.addPage(Sheet, drawing)
  doAssertRaises AssertionDefect:
    d.finish()
  doAssertRaises AssertionDefect:
    discard d.take()

block finalOffsetError:
  privateAccess(PdfDocument)
  privateAccess(PdfWriter)
  var d = initPdfDocument()
  d.addPage(Sheet, "")
  discard d.take()
  d.writer.taken = 10_000_000_000'i64
  doAssertRaises PdfValueError:
    d.finish()
  doAssertRaises AssertionDefect:
    d.finish()

proc drainPage(d: var PdfDocument) =
  d.addPage(Sheet, repeat(' ', 4096))
  doAssert d.take().len > 4096

block retainedMemory:
  let baseline = getOccupiedMem()
  var d = initPdfDocument(compressionLevel = 0)
  var peak = 0
  for i in 1 .. 3000:
    d.drainPage()
    peak = max(peak, getOccupiedMem() - baseline)
  echo "Peak bytes retained after take: ", peak
  doAssert peak < 512 * 1024, "retained page data"
  d.finish()
  doAssert d.take().endsWith("%%EOF\n")

when declared(getMaxMem): # Missing with -d:useMalloc, as under AddressSanitizer.
  proc addLargePage() =
    var doc = initPdfDocument(compressionLevel = 0)
    var c: Content
    var p: PdfPath
    for _ in 1 .. 1000:
      p.rect(1, 2, 3, 4)
    while c.bytes.len < 8 * 1024 * 1024:
      c.fill(p)
    let size = c.bytes.len
    let (used, peak) = (getOccupiedMem(), getMaxMem())
    doc.addPage(Sheet, c)
    # The writer's own bytes stay and the page's are freed. Collecting them
    # takes the page once more beside the caller's. A copy adds another.
    doAssert getOccupiedMem() - used < size, "page kept after its last use"
    doAssert getMaxMem() - peak < size div 2 * 3, "page copied on its way"

  block movedContent:
    addLargePage()

proc fontPages(): string =
  var doc = initPdfDocument()
  var regular, bold, both, drawing: Content
  regular.text(1, 2, sfCourier, 10, "±3°")
  bold.text(1, 2, sfCourierBold, 11, "Title")
  both = bold
  both.text(1, 20, sfCourier, 10, "body")
  drawing.line(1, 2, 3, 4, 1)
  result = doc.take()
  for bad in [0.0, NaN, Inf, 1e13]:
    for (name, size) in [
      ("width", PageSize(width: bad, height: 792)),
      ("height", PageSize(width: 612, height: bad)),
    ]:
      try:
        doc.addPage(size, both)
        doAssert false, "accepted " & name
      except PdfValueError as e:
        doAssert e.msg == "PDF page " & name & " outside 0.000001..1e12 points: " & $bad,
          e.msg
    doAssert doc.take() == "", "font written before checking page size"
  for page in [regular, both, bold, regular, drawing, Content()]:
    doc.addPage(Sheet, page)
    let chunk = doc.take()
    doAssert "\nstream\n" & page.bytes & "\nendstream" in chunk
    doAssert "/Type/Page/" in chunk
    result.add chunk
  doc.finish()
  result.add doc.take()
  doAssertRaises AssertionDefect:
    doc.addPage(Sheet, regular)

block fontResources:
  let pdf = fontPages()
  doAssert pdf == fontPages()
  doAssert pdf.count("/Type/Font/") == 2, "expected one object per font"
  let objects = pdf.objectsByNumber()
  var page = 0
  const expected =
    [{sfCourier}, {sfCourier, sfCourierBold}, {sfCourierBold}, {sfCourier}, {}, {}]
  for body in objects:
    if "/Type/Page/" in body:
      if expected[page] == {}:
        doAssert "/Resources<<>>" in body, "unexpected fonts on a text-free page"
      else:
        var keys = ""
        for font in expected[page]:
          let key = "/" & $font & " "
          let id = body.numberAfter(key)
          keys.add key & $id & " 0 R"
          doAssert objects[id] ==
            "<</Type/Font/Subtype/Type1/BaseFont/" & $font &
            "/Encoding/WinAnsiEncoding>>"
        doAssert "/Resources<</Font<<" & keys & ">>>>" in body, "wrong page fonts"
      inc page
  doAssert page == expected.len

block symbolicFontObjects:
  # Failed when a font object was found by the name followed by `/`, so Helvetica
  # without /Encoding was skipped. Also failed without the named differences, and
  # with /FirstChar, /LastChar or /Widths on Symbol or ZapfDingbats.
  var doc = initPdfDocument()
  var c: Content
  for font in StandardFont:
    c.text(1, 2, font, 10, " ")
  doc.addPage(Sheet, c)
  doc.finish()
  let pdf = doc.take()
  doAssert pdf.count("/Type/Font/") == 14
  let objects = pdf.objectsByNumber()
  var page = ""
  for body in objects:
    if "/Type/Page/" in body:
      page = body
  doAssert page.len > 0, "no page"
  const DingbatDifferences =
    "[128 /a89 /a90 /a93 /a94 /a91 /a92 /a205 /a85 /a206 /a86 /a87 /a88 /a95 /a96]"
  for font in StandardFont:
    let body = objects[page.numberAfter("/" & $font & " ")]
    if font == sfSymbol:
      doAssert body.startsWith(
        "<</Type/Font/Subtype/Type1/BaseFont/Symbol/Encoding<</Type/Encoding/Differences[160 /Euro]>>/ToUnicode "
      ), body
      doAssert "/FirstChar" notin body and "/LastChar" notin body and
        "/Widths" notin body, body
      doAssert "/FontDescriptor" notin body, body
      let cmap = objects[body.numberAfter("/ToUnicode ")]
      doAssert "<61> <03B1>" in cmap, cmap
    elif font == sfZapfDingbats:
      doAssert body.startsWith(
        "<</Type/Font/Subtype/Type1/BaseFont/ZapfDingbats/Encoding<</Type/Encoding/Differences" &
          DingbatDifferences & ">>/ToUnicode "
      ), body
      doAssert "/FirstChar" notin body and "/LastChar" notin body and
        "/Widths" notin body, body
      doAssert "/FontDescriptor" notin body, body
      let cmap = objects[body.numberAfter("/ToUnicode ")]
      doAssert "<33> <2713>" in cmap, cmap
    else:
      doAssert body ==
        "<</Type/Font/Subtype/Type1/BaseFont/" & $font & "/Encoding/WinAnsiEncoding>>",
        body

macro firstExample(file: static string): untyped =
  ## Compiles the first Nim block of a document, as a reader would paste it.
  let text = staticRead(file).replace("\r\n", "\n")
  let start = text.find("```nim\n") + "```nim\n".len
  let stop = text.find("\n```", start)
  doAssert stop > start, "missing example in " & file
  result = parseStmt(text[start ..< stop])

firstExample("../README.md")
let tableText = tablePdf.unpacked()
doAssert tablePdf.count("/Type/Page/") == 2
doAssert "(1 of 2) Tj" in tableText and "(2 of 2) Tj" in tableText
doAssert tableText.count(" re f Q") == 2
doAssert tableText.count(" l S Q") == 50
doAssert tablePdf.endsWith("%%EOF\n")

firstExample("../docs/write-shapes.md")
let shapesText = pdf.unpacked()
doAssert "\n1 0 0 1 48 600 cm\nq\n0 0 200 80 re W n\n0 0.3 0.7 RG\n" in shapesText
doAssert "0 0 200 80 re S\nQ\n" in shapesText and pdf.endsWith("%%EOF\n")

proc opacityPages(): string =
  var doc = initPdfDocument()
  var first, second, last: Content
  first.saved:
    first.setOpacity(0.25, 0.75)
    first.text(0, 0, sfCourier, 10, "a")
    first.saved:
      first.setOpacity(0.75, 0.25)
      first.line(0, 0, 1, 2, 1)
    first.setOpacity(0.25000001, 0.75)
  second.saved:
    second.setOpacity(0.75, 0.25)
    second.setOpacity(0.25, 0.75)
  last.saved:
    last.setOpacity(0.75, 0.25)
  doAssert first.bytes == """
q
/GS1 gs
BT /Courier 10 Tf 0 0 Td (a) Tj ET
q
/GS2 gs
q 1 w 0 0 m 1 2 l S Q
Q
/GS1 gs
Q
""",
    "unbalanced nested drawing"
  doAssert second.bytes == "q\n/GS1 gs\n/GS2 gs\nQ\n"
  doAssert last.bytes == "q\n/GS1 gs\nQ\n"
  result = doc.take()
  doAssertRaises PdfValueError:
    doc.addPage(PageSize(width: Inf, height: 100), first)
  doAssert doc.take() == "", "resources written before page validation"
  for page in [first, second, last, Content()]:
    doc.addPage(PageSize(width: 100, height: 100), page)
    result.add doc.take()
  doc.finish()
  result.add doc.take()

block opacityResources:
  let pdf = opacityPages()
  doAssert pdf == opacityPages()
  doAssert pdf.count("/Type/ExtGState") == 2, "duplicate opacity"
  doAssert "2 0 obj\n<</Type/ExtGState/ca 0.25/CA 0.75>>" in pdf
  doAssert "3 0 obj\n<</Type/ExtGState/ca 0.75/CA 0.25>>" in pdf
  doAssert "/Resources<</Font<</Courier 1 0 R>>/ExtGState<</GS1 2 0 R/GS2 3 0 R>>>>" in
    pdf
  doAssert "/Resources<</ExtGState<</GS1 3 0 R/GS2 2 0 R>>>>" in pdf
  doAssert "/Resources<</ExtGState<</GS1 3 0 R>>>>" in pdf
  doAssert pdf.count("/Resources<<>>") == 1, "unexpected resources on empty page"
  doAssert pdf.count("/GS1 gs\n") == 4
  doAssert pdf.count("/GS2 gs\n") == 2

proc writeOwned(slot: ptr string) {.thread.} =
  var doc = initPdfDocument("Report", dateTime(2026, mDec, 24, 9, 30, 0, zone = utc()))
  var drawn: Content
  drawn.saved:
    drawn.setOpacity(0.5, 0.25)
    drawn.text(72, 700, sfCourier, 12, "Hello")
    drawn.fillRect(36, 40, 80, 24, rgb(0.2, 0.4, 0.8))
  doc.addPage(Sheet, drawn)
  doc.addPage(Sheet, "0 0 m 72 36 l S\n")
  var bytes = doc.take()
  doc.finish()
  bytes.add doc.take()
  var writer = initPdfWriter()
  let held = writer.reserve()
  let named = writer.add(toPdf(PdfName("Mark")))
  var catalog: PdfDict
  catalog["Type"] = toPdf(PdfName("Catalog"))
  catalog["Mark"] = toPdf(named)
  writer.put(held, toPdf(catalog))
  writer.finish(held)
  bytes.add writer.take()
  slot[] = bytes

block writtenOnAnyThread:
  var main = ""
  writeOwned(addr main)
  doAssert "/Title(Report)" in main
  doAssert "/CreationDate(D:20261224093000Z)" in main
  doAssert "/BaseFont/Courier" in main
  doAssert "/Type/ExtGState" in main
  doAssert main.count("/Type/Page/") == 2
  doAssert main.count("%%EOF\n") == 2
  var slots: array[3, string]
  var threads: array[3, Thread[ptr string]]
  for i in 0 .. slots.high:
    createThread(threads[i], writeOwned, addr slots[i])
  joinThreads(threads)
  for made in slots:
    doAssert made == main, "a thread wrote different bytes"
