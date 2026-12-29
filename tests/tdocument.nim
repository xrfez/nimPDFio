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
## Fonts from files were not written. Removed one at a time: without the lookup in `faces`,
## each page reserved a font of its own that `finish` then missed (oneFontForAllPages); the
## two halves of a character past U+FFFF and the gap that ends a run of widths
## (fontObjects); the end of a block at 100 entries (everyLetterReadBack); what `subsetName`
## leaves out, where a NUL made `finish` raise, its longest name and the name of a font
## without one (fontNames). Looking for the page's pictures after its fonts left the font of
## a refused page in the file (refusedPageLeavesNoFont).
## Taking the tag of a subset from the first four bytes of its file alone gave two subsets
## one tag (subsetTags).
## Characters that share a glyph all copied as the lowest one. Removed one at a time: the rank
## in `unicodeMap` and naming a glyph of two ranks once in the font below (sharedGlyphs); the
## glyphs of the further ranks in the font file (sharedGlyphAlone); taking back the glyphs of
## a discarded block (discardedSharedGlyph). Without the lookup of a rank that the document
## has, `finish` misses the object that an earlier letter reserved (fontObjects).
## Page sizes had no names. Returning `size` unchanged from `landscape` failed lyingPageSizes;
## A4 written as 595 by 842 points failed namedPageSizes.
## Sizes in a unit of one's own: `inch` giving 72.27 points failed pageUnits.
## The README example writes a file, so it runs in a temporary folder. Removing its writeFile
## failed the check that the file is there; a changed line of the printed text in the README
## failed the check of that text.
## Copying the use of each glyph to read its font object failed sameAddPageAfterManyGlyphs.

import std/[assertions, importutils, macros, os, strutils, tempfiles, times]
from std/unicode import Rune, toUTF8
import nimPDFio
import nimPDFio/reader
import nimPDFio/doc/pages
import nimPDFio/fonts/[glyf, sfnt]
import nimPDFio/text/font
import nimDeflate/inflate
import ./fuzz/ffontsfnt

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

# The example saves its PDF in the working folder, so it runs in a folder of its own, and
# the file is looked for there. Its variables stay in scope for the checks below.
let readmeHome = getCurrentDir()
let readmeScratch = createTempDir("nimPDFio-readme-", "")
setCurrentDir(readmeScratch)
firstExample("../README.md")
setCurrentDir(readmeHome)
let readmeSaved = readmeScratch / "nimPDFio-invoice.pdf"
let savedPdf =
  if fileExists(readmeSaved):
    readFile(readmeSaved)
  else:
    ""
removeDir(readmeScratch)
doAssert savedPdf == invoice,
  "the README example did not save its PDF as nimPDFio-invoice.pdf in the folder it ran in"

# What the README says the example prints is what it prints.
var printed = ""
for page in reopened.pageTexts:
  printed.add page.text & "\n"
let readme =
  readFile(currentSourcePath().parentDir / ".." / "README.md").replace("\r\n", "\n")
const Fence = "It prints (table cells are parted by tabs):\n\n```text\n"
let claimed = readme.find(Fence)
doAssert claimed >= 0, "the README does not show what its example prints"
doAssert readme.substr(claimed + Fence.len).startsWith(printed & "```\n"),
  "the README shows other text than its example prints:\n" & printed

firstExample("../docs/guide/write-shapes.md")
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

let face = triangleFont([(ord(' '), 4), (ord('A'), 1), (ord('B'), 2), (ord('C'), 258)])

func shows(font: FontFace, text: string): Content =
  result = Content()
  result.text(10, 20, font, 12, text)

proc fileOf(pages: openArray[Content], level: range[0 .. 9] = 0): string =
  var doc = initPdfDocument(compressionLevel = level)
  for page in pages:
    doc.addPage(Sheet, page)
  doc.finish()
  result = doc.take()

proc fontsOf(pdf: string): seq[SfntFont] =
  ## The font files in an unpacked document.
  result = @[]
  for body in pdf.objectsByNumber():
    if "/Length1 " in body:
      let start = body.find("\nstream\n") + "\nstream\n".len
      let file = body[start ..< body.rfind("\nendstream")]
      doAssert file.len == body.numberAfter("/Length1 ")
      result.add parseSfnt(file, 0xFFFF)

proc shaped(font: SfntFont): seq[int] =
  ## The glyphs that are drawn.
  result = @[]
  for glyph in 0 ..< font.glyphCount:
    if font.outline(glyph).path.verbs.len > 0:
      result.add glyph

block fontObjects:
  # 2048 units to the em: widths are no whole thousandths. Glyph 4 has no shape.
  var tables = triangleTables([(ord(' '), 4), (ord('A'), 1), (0xE9, 2), (0x1F600, 258)])
  for table in tables.mitems:
    if table.tag == "head":
      table.bytes[18 .. 19] = be16(2048)
  tables.add (tag: "name", bytes: nameTable([(1, 0, 0, 6, "Test-Sans")]))
  tables.add (tag: "OS/2", bytes: os2Table(4))
  let font = newFontFace(fontFile(tables))
  let pdf = fileOf([shows(font, "é \u{1F600}A")])
  let objects = pdf.objectsByNumber()
  let page = pdf.find("/Type/Page/")
  doAssert "/Resources<</Font<</F1 1 0 R>>>>" in pdf[page .. ^1]
  let composite = objects[1]
  let (below, map) =
    (composite.numberAfter("/DescendantFonts["), composite.numberAfter("/ToUnicode "))
  let nameStart = composite.find("/BaseFont/") + "/BaseFont/".len
  let name = composite[nameStart ..< composite.find('/', nameStart)]
  doAssert name.len == 16 and name[6 .. ^1] == "+Test-Sans"
  for letter in name[0 .. 5]:
    doAssert letter in {'A' .. 'Z'}
  doAssert composite ==
    "<</Type/Font/Subtype/Type0/BaseFont/" & name &
    "/Encoding/Identity-H/DescendantFonts[" & $below & " 0 R]/ToUnicode " & $map &
    " 0 R>>"
  let descriptor = objects[below].numberAfter("/FontDescriptor ")
  doAssert objects[below] ==
    "<</Type/Font/Subtype/CIDFontType2/BaseFont/" & name &
    "/CIDSystemInfo<</Registry(Adobe)/Ordering(Identity)/Supplement 0>>/FontDescriptor " &
    $descriptor & " 0 R/W[1 [292.96875 341.796875] 4 [439.453125] 258 [12841.796875]]" &
    "/CIDToGIDMap/Identity>>", objects[below]
  # The writer rounds to six decimals. How it rounds a half is not the subject here.
  var numbers = ""
  for length in [-50, -200, 900, 800, 750, -250]:
    numbers.addPdf(toPdf(float64(length) * 1000 / 2048))
    numbers.add ' '
  let n = numbers.splitWhitespace()
  doAssert objects[descriptor].startsWith(
    "<</Type/FontDescriptor/FontName/" & name & "/Flags 4/FontBBox[" &
      n[0 .. 3].join(" ") & "]/ItalicAngle 0/Ascent " & n[4] & "/Descent " & n[5] &
      "/CapHeight "
  ), objects[descriptor]
  doAssert "/StemV 165/FontFile2 " in objects[descriptor]
  doAssert "4 beginbfchar\n<0001> <0041>\n<0002> <00E9>\n<0004> <0020>\n" &
    "<0102> <D83DDE00>\nendbfchar\n" in objects[map]
  # The letters used and glyph 0 are there. The others have neither shape nor width.
  let cut = pdf.fontsOf[0]
  doAssert cut.shaped == @[0, 1, 2, 258]
  for glyph in 0 ..< cut.glyphCount:
    let width =
      if glyph in [0, 1, 2, 4, 258]:
        500 + 100 * glyph
      else:
        0
    doAssert cut.advanceWidth(glyph) == width, $glyph

block everyLetterReadBack:
  # More letters than one block of /ToUnicode may hold, and characters past U+FFFF.
  var pairs: seq[(int, int)] = @[]
  var text = ""
  for glyph in 1 .. 259:
    let code =
      if glyph < 200:
        0x3FF + glyph
      else:
        0x1D300 + glyph
    if glyph != 4:
      pairs.add (code, glyph)
      text.add Rune(code).toUTF8
  let font = triangleFont(pairs)
  for level in [0, 1]:
    let pdf = fileOf([shows(font, text)], level)
    doAssert ("/Filter/FlateDecode" in pdf) == (level > 0)
    if level == 0:
      doAssert pdf.count("100 beginbfchar") == 2 and pdf.count("58 beginbfchar") == 1
    var r = openPdf(pdf)
    let page = r.page(r.readPages, 0)
    let written = r.loadFont(page.resources["Font"].dictVal["F1"])
    doAssert written.embedded and written.missing == {} and written.kind == ftCidType2
    for (code, glyph) in pairs:
      let shown = written.nextCode([byte(glyph shr 8), byte(glyph and 0xFF)], 0)
      doAssert shown.valid and shown.size == 2
      doAssert written.text(shown).text == Rune(code).toUTF8, $glyph
      doAssert abs(
        written.width(shown) * 1000 - font.textWidth(1000, Rune(code).toUTF8)
      ) < 1e-6
      doAssert written.glyph(shown) == CodeGlyph(number: glyph, status: gsFound)
    doAssert r.notes.len == 0

proc copied(pdf: string, index: int, content: Content): string =
  ## The text that the fonts of a page give for the codes in its `content`.
  result = ""
  var r = openPdf(pdf)
  let fonts = r.page(r.readPages, index).resources["Font"]
  for shown in content.bytes.split('/')[1 .. ^1]:
    let font = r.loadFont(fonts.dictVal[shown[0 ..< shown.find(' ')]])
    let codes = parseHexStr(shown[shown.find('<') + 1 ..< shown.find('>')])
    for at in countup(0, codes.high, 2):
      result.add font.text(font.nextCode([byte(codes[at]), byte(codes[at + 1])], 0)).text
  doAssert r.notes.len == 0

func fontEntries(pdf: string): array[4, int] =
  ## How many fonts for pages, fonts below them, font files and text maps there are.
  [
    pdf.count("/Subtype/Type0"),
    pdf.count("/Subtype/CIDFontType2"),
    pdf.count("/Length1 "),
    pdf.count("begincmap"),
  ]

# U+002D, U+2010 and U+2212 are one drawing, and so are the space and U+00A0.
let shared = triangleFont(
  [(0x20, 4), (0x2D, 1), (0x35, 2), (0x36, 258), (0xA0, 4), (0x2010, 1), (0x2212, 1)]
)

block sharedGlyphs:
  let text = "5-5\u22125\u2010\u2212 \u00A0-"
  let page = shows(shared, text)
  for level in [0, 1]:
    doAssert fileOf([page], level).copied(0, page) == text
  let pdf = fileOf([page])
  doAssert pdf.fontEntries == [3, 1, 1, 3]
  # Each map has the letters shown by its font, and no others.
  for map in [
    "3 beginbfchar\n<0001> <002D>\n<0002> <0035>\n<0004> <0020>\nendbfchar",
    "2 beginbfchar\n<0001> <2010>\n<0004> <00A0>\nendbfchar",
    "1 beginbfchar\n<0001> <2212>\nendbfchar",
  ]:
    doAssert pdf.count(map) == 1, map
  doAssert "/W[1 [600 700] 4 [900]]" in pdf
  doAssert fileOf([shows(shared, text)]) == pdf, "a second run gives other bytes"

block sharedGlyphAlone:
  # Nothing is written for the lowest character, which no page shows.
  let page = shows(shared, "\u2212")
  let pdf = fileOf([page])
  doAssert pdf.fontEntries == [1, 1, 1, 1] and "/Font<</F1T2 1 0 R>>" in pdf
  doAssert pdf.copied(0, page) == "\u2212" and "<002D>" notin pdf
  doAssert pdf.fontsOf[0].shaped == @[0, 1] and "/W[1 [600]]" in pdf
  # Beside a letter of the lowest rank, its glyph is in the font file all the same.
  let beside = fileOf([shows(shared, "5\u2212")])
  doAssert beside.fontEntries == [2, 1, 1, 2]
  doAssert beside.fontsOf[0].shaped == @[0, 1, 2] and "/W[1 [600 700]]" in beside

block sharedGlyphOnLaterPages:
  let (plain, both) = (shows(shared, "5-"), shows(shared, "\u2212-6"))
  let pdf = fileOf([plain, both, both])
  doAssert pdf.fontEntries == [2, 1, 1, 2]
  doAssert pdf.count("/Font<</F1 1 0 R>>") == 1
  doAssert pdf.count("/F1T2 ") == 4, "two in the pages, two in their resources"
  doAssert pdf.copied(0, plain) == "5-"
  for index in [1, 2]:
    doAssert pdf.copied(index, both) == "\u2212-6"
  doAssert pdf.fontsOf[0].shaped == @[0, 1, 2, 258]

block sharedGlyphNotShown:
  # A text without the further character has the file of a font that lacks it.
  let lacking = triangleFont([(0x20, 4), (0x2D, 1), (0x35, 2), (0x36, 258)])
  let pdf = fileOf([shows(shared, "5-6 -")])
  doAssert pdf == fileOf([shows(lacking, "5-6 -")])
  doAssert pdf.fontEntries == [1, 1, 1, 1]

block discardedSharedGlyph:
  for before in ["", "5-"]:
    var page = shows(shared, before)
    doAssertRaises PdfValueError:
      page.saved:
        page.text(1, 2, shared, 9, "\u2212")
        page.text(1, 2, shared, 9, "\u2010\n")
    doAssert fileOf([page]) == fileOf([shows(shared, before)])
    # Drawn afterwards, it is there again.
    page.text(1, 2, shared, 9, "\u2212")
    doAssert fileOf([page]).copied(0, page) == before & "\u2212"

block sharedGlyphInTwoDocuments:
  # Written by turns, each has only what its own pages show.
  let pages = [
    [shows(shared, "5\u2212"), shows(shared, "-")],
    [shows(shared, "\u00A0"), shows(shared, "\u2010 6")],
  ]
  var docs =
    [initPdfDocument(compressionLevel = 0), initPdfDocument(compressionLevel = 0)]
  for index in 0 .. 1:
    for i, doc in docs.mpairs:
      doc.addPage(Sheet, pages[i][index])
  for i, doc in docs.mpairs:
    doc.finish()
    doAssert doc.take() == fileOf(pages[i])

block oneFontForAllPages:
  var doc = initPdfDocument(compressionLevel = 0)
  var pdf = ""
  for text in ["A", "", "CA", "A"]:
    var c = shows(face, text)
    c.text(1, 2, sfCourier, 9, "x")
    doc.addPage(Sheet, c)
    let chunk = doc.take()
    doAssert ("/F1 " in chunk) == (text.len > 0)
    doAssert "/FontFile2" notin chunk, "the font waits for the letters of all pages"
    pdf.add chunk
  doc.finish()
  pdf.add doc.take()
  doAssert pdf.count("/Subtype/Type0") == 1 and pdf.count("/FontFile2 ") == 1
  doAssert pdf.count("/Font<</Courier 1 0 R/F1 2 0 R>>") == 3
  doAssert pdf.fontsOf[0].shaped == @[0, 1, 258]
  # Pages in another order: the letters are the same, and so is the font.
  let (one, other) = (shows(face, "AB"), shows(face, "CA"))
  doAssert fileOf([one, other]).fontsOf[0].data == fileOf([other, one]).fontsOf[0].data

block severalFonts:
  # The same bytes read twice are two fonts. A page numbers its own.
  let tables = triangleTables([(ord('A'), 1), (ord('B'), 2)])
  let (first, second) = (newFontFace(fontFile(tables)), newFontFace(fontFile(tables)))
  var both = shows(second, "B")
  both.text(1, 2, first, 9, "A")
  let pdf = fileOf([shows(first, "A"), both])
  let fonts = pdf.fontsOf
  doAssert fonts.len == 2
  doAssert fonts[0].shaped == @[0, 1] and fonts[1].shaped == @[0, 2]
  doAssert "/Font<</F1 1 0 R>>" in pdf
  let start = pdf.rfind("/Font<</F1 ")
  let ids = pdf[start ..< pdf.find(">>", start)].splitWhitespace
  doAssert ids[1] != "1" and ids[4] == "1", $ids

block oneContentInTwoDocuments:
  let page = shows(face, "AB")
  let one = fileOf([page])
  doAssert one == fileOf([page]) and one.fontsOf[0].shaped == @[0, 1, 2]
  doAssert fileOf([shows(face, "C"), page]).fontsOf[0].shaped == @[0, 1, 2, 258]

block spacesOnly:
  let pdf = fileOf([shows(face, "  ")])
  doAssert "<00040004> Tj" in pdf
  let cut = pdf.fontsOf[0]
  doAssert cut.shaped == @[0] and cut.advanceWidth(4) == 900

block discardedFontLeavesNoTrace:
  var plain: Content
  plain.text(1, 2, sfCourier, 9, "x")
  var page = plain
  doAssertRaises PdfValueError:
    page.saved:
      page.text(1, 2, face, 9, "AB")
      page.text(1, 2, face, 9, "\n")
  doAssert fileOf([page]) == fileOf([plain])
  # Of a font that is used elsewhere, the discarded letters are not in the file.
  var shown = shows(face, "A")
  doAssertRaises PdfValueError:
    shown.saved:
      shown.text(1, 2, face, 9, "B\n")
  doAssert fileOf([shown]) == fileOf([shows(face, "A")])

block refusedPageLeavesNoFont:
  var other = initPdfDocument()
  let foreign = other.addImage(1, 1, 1, "x")
  var doc = initPdfDocument(compressionLevel = 0)
  doAssertRaises PdfValueError:
    doc.addPage(PageSize(width: 0, height: 1), shows(face, "A"))
  var page = shows(face, "A")
  page.image(foreign, 0, 0, 1, 1)
  doAssertRaises PdfValueError:
    doc.addPage(Sheet, page)
  doc.addPage(Sheet, "")
  doc.finish()
  doAssert doc.take() == fileOf([Content()])

block subsetTags:
  proc tagOf(text: string): string =
    ## The six letters before the name of the font in a file that shows `text`.
    let pdf = fileOf([shows(face, text)])
    let start = pdf.find("/FontName/") + "/FontName/".len
    result = pdf[start ..< pdf.find('+', start)]

  doAssert tagOf("A") == tagOf("A")
  doAssert tagOf("A") != tagOf("B"), "two subsets share a tag"
  # Pinned, so that every platform must give these very letters.
  doAssert tagOf("A") == "VIGHHI", "other tag: " & tagOf("A")

block fontNames:
  proc named(name: string): string =
    ## The font's name in the file, without the six letters.
    let table = nameTable([(3, 1, 0x409, 6, name)])
    let tables = triangleTables([(ord('A'), 1)]) & (tag: "name", bytes: table)
    let pdf = fileOf([shows(newFontFace(fontFile(tables)), "A")])
    let start = pdf.find("/FontName/") + "/FontName/".len + "ABCDEF+".len
    result = pdf[start ..< pdf.find('/', start)]

  func wide(name: string): string =
    result = ""
    for c in name:
      result.add '\0'
      result.add c

  doAssert named(wide("Ann-Bold")) == "Ann-Bold"
  doAssert named(wide("A\0n (n)/#+")) == "Ann"
  doAssert named(wide(repeat('n', 200))) == repeat('n', 63)
  doAssert named("") == "Unnamed" and named(wide("\0")) == "Unnamed"

block shortBearing:
  # hmtx ends before the last bearing. The font in the document has it, as 0.
  var tables = triangleTables([(ord('A'), 1), (ord('Z'), 259)])
  for table in tables.mitems:
    if table.tag == "hmtx":
      table.bytes.setLen(table.bytes.len - 2)
  let cut = fileOf([shows(newFontFace(fontFile(tables)), "Z")]).fontsOf[0]
  doAssert cut.damagedTables.len == 0 and cut.advanceWidth(259) == 26400
  doAssert cut.leftSideBearing(259) == 0

type PageTask = object
  font: FontFace
  first: int
  pages: array[5, Content]

proc drawPages(task: ptr PageTask) {.thread.} =
  for i, page in task.pages.mpairs:
    page.text(1, 2, task.font, 9, ["A", "BA", "C "][(task.first + i) mod 3])

when declared(getMaxMem): # Missing with -d:useMalloc, as under AddressSanitizer.
  type SeenPage = object
    doc: ptr PdfDocument
    page: ptr Content
    peak: int

  proc addOnItsOwnThread(job: ptr SeenPage) {.thread.} =
    # The allocator's peak of a thread is that of its own calls only.
    job.doc[].addPage(Sheet, job.page[])
    job.peak = getMaxMem()

  block sameAddPageAfterManyGlyphs:
    # Copying the use of each glyph to read its font object copied every glyph noted so far.
    # With 40,000 glyphs a copy is over 1 MB, more than the 528 KB a thread's allocator starts with.
    const Glyphs = 40_000
    var glyphs = newSeq[string](Glyphs + 1)
    var pairs: seq[(int, int)] = @[]
    let letter = simpleGlyph(@[(0, 0, true), (90, 0, true), (0, 50, true)])
    for n in 1 .. Glyphs:
      glyphs[n] = letter
      pairs.add (0x20000 + n - 1, n)
    let font = newFontFace(
      fontFile(
        glyphFontTables(glyphs, long = true) & (tag: "cmap", bytes: charTable(pairs))
      )
    )

    proc textOf(count: int): string =
      for n in 1 .. count:
        result.add toUTF8(Rune(0x20000 + n - 1))

    proc peakAfter(noted: int): int =
      var doc = initPdfDocument(compressionLevel = 0)
      var first, again: Content
      first.text(10, 20, font, 12, textOf(noted))
      again.text(10, 20, font, 12, textOf(200))
      doc.addPage(Sheet, first)
      var job = SeenPage(doc: addr doc, page: addr again)
      var thread: Thread[ptr SeenPage]
      createThread(thread, addOnItsOwnThread, addr job)
      joinThread(thread)
      result = job.peak

    let (few, many) = (peakAfter(200), peakAfter(Glyphs))
    echo "Peak bytes of a page after 200 and after 40,000 glyphs: ", few, " and ", many
    doAssert many - few < 32 * 1024,
      "the glyphs noted so far were copied for each glyph shown"

block fontPagesFromThreads:
  proc drawn(threaded: bool): string =
    var tasks: array[4, PageTask]
    var threads: array[4, Thread[ptr PageTask]]
    for i, task in tasks.mpairs:
      task.font = face
      task.first = 5 * i
      if threaded:
        createThread(threads[i], drawPages, addr task)
      else:
        drawPages(addr task)
    if threaded:
      joinThreads(threads)
    var pages: seq[Content] = @[]
    for task in tasks:
      pages.add task.pages
    result = fileOf(pages, 1)

  doAssert drawn(threaded = true) == drawn(threaded = false)

block namedPageSizes:
  for (size, width, height) in [
    (PageA0, 841.0, 1189.0),
    (PageA1, 594.0, 841.0),
    (PageA2, 420.0, 594.0),
    (PageA3, 297.0, 420.0),
    (PageA4, 210.0, 297.0),
    (PageA5, 148.0, 210.0),
    (PageA6, 105.0, 148.0),
    (PageB4, 250.0, 353.0),
    (PageB5, 176.0, 250.0),
    (PageLetter, 215.9, 279.4),
    (PageLegal, 215.9, 355.6),
    (PageTabloid, 279.4, 431.8),
  ]:
    doAssert abs(size.width / 72 * 25.4 - width) < 1e-9 and
      abs(size.height / 72 * 25.4 - height) < 1e-9, $size

block pageUnits:
  # 25.4 mm are an inch, and an inch is 72 points.
  doAssert mm(25.4) == 72.0 and mm(0) == 0.0 and mm(-50.8) == -144.0
  doAssert inch(1) == 72.0 and inch(8.5) == 612.0 and inch(-2) == -144.0
  doAssert inches(8.5, 11) == PageSize(width: 612, height: 792)
  doAssert inches(200, 1) == PageSize(width: 14400, height: 72)
  doAssert millimetres(25.4, 5080) == PageSize(width: 72, height: 14400)
  let strip = millimetres(2000, 900)
  doAssert abs(strip.width - 5669.291338582677) < 1e-9, $strip
  doAssert abs(strip.height - 2551.181102362205) < 1e-9, $strip

  var d = initPdfDocument()
  for (size, side) in [
    (millimetres(0, 900), "width"),
    (millimetres(2000, -1), "height"),
    (millimetres(NaN, 900), "width"),
    (inches(1, 0), "height"),
    (inches(-1, 1), "width"),
    (inches(1, NaN), "height"),
  ]:
    try:
      d.addPage(size, "")
      doAssert false, "accepted " & $size
    except PdfValueError as e:
      doAssert e.msg.startsWith("PDF page " & side & " outside"), e.msg
  d.addPage(strip, "")
  d.finish()
  doAssert "/MediaBox[0 0 5669.29" in d.take()

block lyingPageSizes:
  const Lying = landscape(PageA4)
  doAssert Lying == PageSize(width: PageA4.height, height: PageA4.width)
  doAssert landscape(Lying) == Lying
  doAssert landscape(PageSize(width: 5, height: 5)) == PageSize(width: 5, height: 5)
  # A side that is no number must still reach `addPage`, which refuses it.
  let odd = landscape(PageSize(width: NaN, height: 5))
  doAssert odd.width != odd.width and odd.height == 5
