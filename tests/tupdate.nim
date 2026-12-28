## Changes and deletions written behind a file with a classic table, read by this library
## and by qpdf, Poppler and MuPDF. A program that is absent is skipped, except on Linux
## with CI set. Before `PdfUpdate` and its `delete` existed nothing could do it, and this
## file did not compile.
##
## Each check was removed alone, and the case named beside it failed:
##   update.nim, opening: the refusal of a rebuilt file (rebuilt), of a stream table
##   (kindsOfTables) and of /Encrypt (protected); a /Size that is no integer, too large
##   or far below zero, and one that is right (wrongSizes); each key left out
##   (trailerEntries, bytesOfAnUpdate, linearized, hybrid); the line end that is added, and
##   CR as one (noLineEnd); offsets and /Prev without the header's place
##   (junkBeforeTheHeader).
##   update.nim, writing: an update not initialized or already finished, in each call
##   (states); an object that is not there or has another generation (unknownObjects,
##   generationThree); the highest number, in `put` and for new objects (highestNumber);
##   the reader's limit (limitOfTheReader); the generation in a row (generationThree).
##   update.nim, ending: bytes given out without a change, and `info` that the trailer has
##   already (nothingChanged); an unknown `info`, and a table without rows
##   (informationDictionary); /ID that is no list or empty (oddIdentities); bytes taken
##   early left out of the MD5 (identity), and the trailer (informationDictionary).
##   filelines.nim: bytes of a refused value (putTwice); unwritten objects (states);
##   offsets past ten digits (offsetPastTenDigits).
##   update.nim, deleting: an object that is not there (highestNumber), one deleted before,
##   also under the highest generation (deletedTwice, highestGeneration); the catalog
##   (deletionRefused); the next generation (bytesOfADeletion), but none after 65535, and
##   that a deletion alone is a change (highestGeneration); that taking back a reserved
##   number is none (madeThenDeleted); /Info leaves the trailer (bytesOfADeletion), and no
##   other object takes it along (informationDeleted); a free entry for an object made or
##   written here (putThenDeleted); the chain of free objects goes on into the older one
##   and starts at object 0 (bytesOfADeletion), which has no row without a deletion
##   (bytesOfAnUpdate).
##   update.nim, the way to the catalog: the objects between `/Root` and it, that only a
##   way to a dictionary counts, and the number of references (wayToTheCatalog); the
##   catalogs found by their /Type, a /Type that is no name or another one, /Pages that are
##   no dictionary, damaged objects, entries that are free or lead to another number or
##   generation (rootLeadsToNone); a catalog without /Type (oneOfTwoCatalogs); one in an
##   object stream, on the way and as its end (packedCatalog); a way that `put` makes
##   longer, shorter or a circle (wayChangedByPut). Before that way was followed, object 1
##   behind an `/Root` that leads through another object could be deleted.
##   xref.nim: a chain in a circle, which never ended, or into what is not free or in no
##   table (noChainToJoin).
## A copy of the stream on its way in `write` failed streamCopiedOnce.
## With a /Prev that skips an update, `read` finds the older text or title (twentyTimes).
## With the checks of `read` taken out as well, qpdf, Poppler and MuPDF each showed it too.

import
  std/[
    algorithm, assertions, importutils, os, osproc, sequtils, strutils, tables,
    tempfiles,
  ]
import nimPDFio
import nimPDFio/reader
import nimPDFio/xref
import nimPDFio/doc/[catalog, pages]
import nimPDFio/edit/update

type
  Pdf = object ## A file in the making.
    text: string
    base: int ## Where its offsets count from.
    table: int ## The offset of the newest table.
    offsets: OrderedTable[int, int]

  Changed = object ## A file with an update, for the programs that check it.
    name, pdf, text, title: string
    claimsMore: bool ## Its /Size is higher than its objects need, as in the old file.

  Cut = object ## A file with deleted objects, for the programs that check it.
    name, pdf: string
    texts: seq[string] ## What its pages show, one text for each.
    title: string ## Empty when the file has no information dictionary.
    isUsed: bool ## A page still refers to contents that were deleted.

const
  Catalog = "<</Type/Catalog/Pages 2 0 R>>"
  Tree = "<</Type/Pages/Kids[3 0 R]/Count 1>>"
  Page =
    "<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]/Contents 4 0 R" &
    "/Resources<</Font<</F<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>>>>>>>"
  Contents = PdfRef(num: 4)
  Info = PdfRef(num: 5)
  Sized = "/Size 6/Root 1 0 R/Info 5 0 R"

var
  made: seq[Changed] = @[]
  cut: seq[Cut] = @[]

func shown(text: string): string =
  "BT /F 12 Tf 9 9 Td (" & text & ") Tj ET"

func streamOf(dict, data: string): string =
  "<<" & dict & "/Length " & $data.len & ">>\nstream\n" & data & "\nendstream"

func titled(title: string): PdfObject =
  toPdf(initPdfDict(@[("Title", toPdf(title))]))

func start(junk = ""): Pdf =
  Pdf(text: junk & "%PDF-1.5\n", base: junk.len)

func add(pdf: var Pdf, num: int, body: string, gen = 0) =
  pdf.offsets[num] = pdf.text.len - pdf.base
  pdf.text.add $num & " " & $gen & " obj\n" & body & "\nendobj\n"

func line(offset: int, kind = 'n', gen = 0): string =
  align($offset, 10, '0') & " " & align($gen, 5, '0') & " " & kind & " \n"

func addTable(pdf: var Pdf, rows, trailer: string) =
  pdf.table = pdf.text.len - pdf.base
  pdf.text.add "xref\n" & rows & "trailer\n<<" & trailer & ">>\n"

func finish(pdf: var Pdf) =
  pdf.text.add "startxref\n" & $pdf.table & "\n%%EOF\n"

func rowsOf(pdf: Pdf, nums: openArray[int]): string =
  result = "0 1\n" & line(0, 'f', 65535)
  for num in nums:
    result.add $num & " 1\n" & line(pdf.offsets[num])

func fiveObjects(junk = ""): Pdf =
  ## A page that shows "Old", in a file with the title "Draft".
  result = start(junk)
  for i, body in [Catalog, Tree, Page, streamOf("", shown("Old")), "<</Title(Draft)>>"]:
    result.add(i + 1, body)

func oldFile(trailer = Sized, junk = "", rows = ""): Pdf =
  ## `rows` are subsections to add to the table, as written.
  result = fiveObjects(junk)
  result.addTable(result.rowsOf([1, 2, 3, 4, 5]) & rows, trailer)
  result.finish()

proc write(old: string, text = "New", title = "Final"): string =
  ## The update that changes what the page shows, and the title.
  let r = openPdf(old)
  var u = initPdfUpdate(r)
  u.put(Contents, toPdf(PdfDict(), shown(text)))
  u.put(Info, titled(title))
  u.finish()
  result = u.take()
  doAssert u.take() == ""

proc firstPage(r: var PdfReader): PdfDict =
  let tree = r.load(r.load(r.trailer["Root"].refVal).dictVal["Pages"].refVal)
  r.load(tree.dictVal["Kids"].arrayVal[0].refVal).dictVal

proc read(name, pdf: string, text = "New", title = "Final") =
  ## Has this library read the changed file, and keeps it for the other programs.
  var r = openPdf(pdf)
  for at in r.refs:
    discard r.load(at)
  doAssert not r.fileEnd.rebuilt, name & ": the tables are wrong"
  doAssert r.load(r.trailer["Info"].refVal).dictVal["Title"] == toPdf(title), name
  let content = r.load(r.firstPage["Contents"].refVal)
  doAssert content.streamData == shown(text), name & " shows " & content.streamData
  made.add Changed(name: name, pdf: pdf, text: text, title: title)

func newTrailer(pdf: string): string =
  ## The last trailer, as written.
  let first = pdf.rfind("trailer\n") + "trailer\n".len
  pdf[first ..< pdf.find("\nstartxref", first)]

proc loaded(pdf: string, at: PdfRef): PdfObject =
  var r = openPdf(pdf)
  r.load(at)

proc size(pdf: string): int64 =
  openPdf(pdf).trailer["Size"].intVal

template refused(what: typedesc, words: string, body: untyped) =
  block:
    var message = "nothing was raised"
    try:
      body
    except what as error:
      message = error.msg
    doAssert words in message, message

block theTitleOfAMadeFile:
  var doc = initPdfDocument(title = "Draft")
  var c: Content
  c.text(9, 9, sfHelvetica, 12, "New")
  doc.addPage(PageSize(width: 200, height: 200), c)
  doc.finish()
  let old = doc.take()
  var r = openPdf(old)
  var u = initPdfUpdate(r)
  u.put(r.trailer["Info"].refVal, titled("Final"))
  u.finish()
  let final = old & u.take()
  var changed = openPdf(final)
  let info = changed.load(changed.trailer["Info"].refVal)
  doAssert info.dictVal["Title"] == toPdf("Final")
  made.add Changed(name: "made", pdf: final, text: "New", title: "Final")

block bytesOfAnUpdate:
  # Two runs of numbers, each one subsection, and offsets from the start of the file.
  let old = oldFile().text
  var u = initPdfUpdate(openPdf(old))
  let first = u.add(toPdf(7))
  u.put(PdfRef(num: 2), toPdf(8))
  u.put(PdfRef(num: 1), toPdf(9))
  doAssert first == PdfRef(num: 6)
  u.finish()
  let at = old.len
  doAssert u.take() ==
    "6 0 obj\n7\nendobj\n2 0 obj\n8\nendobj\n1 0 obj\n9\nendobj\n" & "xref\n1 2\n" &
    line(at + 34) & line(at + 17) & "6 1\n" & line(at) &
    "trailer\n<</Root 1 0 R/Info 5 0 R/Size 7/Prev " & $oldFile().table &
    ">>\nstartxref\n" & $(at + 51) & "\n%%EOF\n"

block replaced:
  let old = oldFile().text
  read("replaced", old & write(old))

block added:
  # The page leads to a new object, which was reserved, and that to one more.
  let old = oldFile().text
  var r = openPdf(old)
  var page = r.firstPage
  var u = initPdfUpdate(r)
  let content = u.reserve()
  let info = u.add(titled("Final"))
  doAssert content == PdfRef(num: 6) and info == PdfRef(num: 7)
  page["Contents"] = toPdf(content)
  u.put(PdfRef(num: 3), toPdf(page))
  u.put(content, toPdf(PdfDict(), shown("New")))
  u.finish(info)
  let pdf = old & u.take()
  doAssert pdf.size == 8
  read("added", pdf)

block putTwice:
  # The bytes of the first may be gone already. A value that is refused changes nothing.
  let old = oldFile().text
  for isTaken in [false, true]:
    var u = initPdfUpdate(openPdf(old))
    var pdf = old
    u.put(Contents, toPdf(PdfDict(), shown("Middle")))
    u.put(Info, titled("Middle"))
    if isTaken:
      pdf.add u.take()
    u.put(Contents, toPdf(PdfDict(), shown("New")))
    u.put(Info, titled("Final"))
    refused(PdfValueError, "finite"):
      u.put(Info, toPdf(NaN))
    u.finish()
    pdf.add u.take()
    doAssert pdf.count("5 0 obj\n") == 3, "a refused value left bytes"
    read("put twice", pdf)

block nothingChanged:
  for old in [oldFile().text, oldFile().text.strip]:
    var u = initPdfUpdate(openPdf(old))
    doAssert u.take() == ""
    refused(PdfValueError, "finite"):
      u.put(Info, toPdf(NaN))
    refused(PdfValueError, "finite"):
      discard u.add(toPdf(NaN))
    doAssert u.take() == ""
    # The dictionary that the trailer names already.
    u.finish(Info)
    doAssert u.take() == "", "an update without a change wrote bytes"

block noLineEnd:
  let old = oldFile().text.strip
  let update = write(old)
  doAssert update.startsWith("\n4 0 obj\n")
  read("no line end", old & update)
  for ending in ["\n", "\r\n", "\r"]:
    doAssert write(old & ending).startsWith("4 0 obj\n"), "a needless line end"

block junkBeforeTheHeader:
  let old = oldFile(junk = "junk\nmore junk\n")
  let update = write(old.text)
  doAssert update.newTrailer.endsWith("/Prev " & $old.table & ">>")
  read("junk", old.text & update)

block wrongSizes:
  # What /Size says, and the /Size of an update that adds nothing.
  for (claim, after) in [
    ("/Size 3", 6),
    ("", 6),
    ("/Size 2000000000", 6),
    ("/Size -9000000000", 6),
    ("/Size 0", 6),
    ("/Size(6)", 6),
    ("/Size 9", 9),
    ("/Size 8388607", 8_388_607),
    ("/Size 8388608", 6),
  ]:
    let old = oldFile(claim & "/Root 1 0 R/Info 5 0 R").text
    let pdf = old & write(old)
    doAssert pdf.size == after, claim & " became " & $pdf.size
    read("size " & claim, pdf)
    made[^1].claimsMore = after > 6
  # A free entry uses its number too.
  let old = oldFile("/Size 3/Root 1 0 R/Info 5 0 R", rows = "8 1\n" & line(0, 'f', 1))
  var u = initPdfUpdate(openPdf(old.text))
  doAssert u.add(toPdf(1)) == PdfRef(num: 9)

block highestNumber:
  const Top = 8_388_606
  let old = oldFile("/Size " & $Top & "/Root 1 0 R/Info 5 0 R").text
  var u = initPdfUpdate(openPdf(old))
  doAssert u.add(toPdf(1)) == PdfRef(num: Top)
  let before = u.take()
  refused(PdfValueError, "8388607 is higher than 8388606"):
    discard u.add(toPdf(1))
  refused(PdfValueError, "8388607 is higher than 8388606"):
    discard u.reserve()
  doAssert u.take() == ""
  u.finish()
  doAssert size(old & before & u.take()) == Top + 1
  # An object of the file can have such a number.
  var file = fiveObjects()
  file.add(Top + 1, "1")
  file.addTable(file.rowsOf([1, 2, 3, 4, 5, Top + 1]), Sized)
  file.finish()
  var beyond = initPdfUpdate(openPdf(file.text))
  refused(PdfValueError, "8388607 is higher than 8388606"):
    beyond.put(PdfRef(num: Top + 1), toPdf(2))
  refused(PdfValueError, "8388607 is higher than 8388606"):
    beyond.delete(PdfRef(num: Top + 1))
  beyond.finish()
  doAssert beyond.take() == ""
  let last = oldFile(rows = $high(int32) & " 1\n" & line(0, 'f')).text
  var full = initPdfUpdate(openPdf(last, PdfLimits(maxObjects: int(high(int32)))))
  refused(PdfValueError, "2147483648 is higher than 8388606"):
    discard full.add(toPdf(1))

block limitOfTheReader:
  # What is written can be opened with the same limits.
  var u = initPdfUpdate(openPdf(oldFile().text, PdfLimits(maxObjects: 6)))
  doAssert u.add(toPdf(1)) == PdfRef(num: 6)
  refused(PdfLimitError, "maxObjects"):
    discard u.add(toPdf(1))

block offsetPastTenDigits:
  privateAccess(PdfUpdate)
  var u = initPdfUpdate(openPdf(oldFile().text))
  u.taken = 9_999_999_999'i64
  u.put(Info, toPdf(1))
  var tooFar = u
  tooFar.put(Contents, toPdf(1))
  discard tooFar.take()
  refused(PdfValueError, "ten digits"):
    tooFar.finish()
  doAssert tooFar.take() == "", "a refused table left bytes"
  u.finish()
  doAssert "9999999999 00000 n \n" in u.take()

func linearizedFile(): Pdf =
  ## The newest table stands first, and /Prev leads forward to the one at the end.
  const Digits = 4
  result = start()
  result.add(6, "<</Linearized 1/L 1/H[1 1]/O 3/E 1/N 1/T 1>>")
  result.add(1, Catalog)
  result.add(3, Page)
  result.add(4, streamOf("", shown("Old")))
  result.addTable(
    result.rowsOf([1, 3, 4, 6]),
    "/Size 7/Root 1 0 R/Info 5 0 R/Prev " & '?'.repeat(Digits),
  )
  let newest = result.table
  result.text.add "startxref\n0\n%%EOF\n"
  result.add(2, Tree)
  result.add(5, "<</Title(Draft)>>")
  result.addTable(result.rowsOf([2, 5]), "/Size 7")
  result.text =
    result.text.replace('?'.repeat(Digits), align($result.table, Digits, '0'))
  result.table = newest
  result.finish()

block linearized:
  let old = linearizedFile()
  let update = write(old.text)
  doAssert update.newTrailer.endsWith("/Size 7/Prev " & $old.table & ">>")
  read("linearized", old.text & update)

block generationThree:
  const Third = PdfRef(num: 4, gen: 3)
  var old = start()
  for i, body in [Catalog, Tree, Page.replace("4 0 R", "4 3 R")]:
    old.add(i + 1, body)
  old.add(4, streamOf("", shown("Old")), gen = 3)
  old.add(5, "<</Title(Draft)>>")
  old.addTable(
    old.rowsOf([1, 2, 3, 5]) & "4 1\n" & line(old.offsets[4], gen = 3), Sized
  )
  old.finish()
  var u = initPdfUpdate(openPdf(old.text))
  u.put(Third, toPdf(PdfDict(), shown("New")))
  u.put(Info, titled("Final"))
  refused(PdfValueError, "no PDF object 4 0"):
    u.put(Contents, toPdf(1))
  u.finish()
  let update = u.take()
  doAssert update.startsWith("4 3 obj\n") and " 00003 n \n" in update
  read("generation 3", old.text & update)

block unknownObjects:
  # No such number, a freed one, another generation, and one that was not given out.
  let old = oldFile(rows = "8 1\n" & line(0, 'f', 1)).text
  var u = initPdfUpdate(openPdf(old))
  for at in [
    PdfRef(num: 7),
    PdfRef(num: 8),
    PdfRef(num: 8, gen: 1),
    PdfRef(num: 4, gen: 1),
    PdfRef(num: 9),
    PdfRef(),
    PdfRef(num: -1),
  ]:
    refused(PdfValueError, "no PDF object " & $at.num & " " & $at.gen):
      u.put(at, toPdf(1))
  let own = u.add(toPdf(1))
  refused(PdfValueError, "no PDF object 9 1"):
    u.put(PdfRef(num: own.num, gen: 1), toPdf(1))
  u.put(own, toPdf(2))

block trailerEntries:
  const Kept =
    "/Root 1 0 R/Info 5 0 R/Text(a\\)\\000b)/List[1 -2.5 /N (s) [null true]]" &
    "/Deep<</A 5 0 R/B<</C 1>>>>/Odd#20Key/x"
  let old = oldFile(
    "/Size 6/DocChecksum/ABCD/W[1 2 1]/Index[0 6]/Filter/FlateDecode/DecodeParms<<>>" &
      "/Length 5/Type/XRef" & Kept
  ).text
  let update = write(old)
  doAssert update.newTrailer == "<<" & Kept & "/Size 6/Prev " & $oldFile().table & ">>",
    update.newTrailer
  read("trailer entries", old & update)

proc half(pdf: string, i: int): string =
  let id = openPdf(pdf).trailer["ID"].arrayVal
  doAssert id.len == 2
  id[i].strVal

block identity:
  const First = "0123456789abcdef"
  let old = oldFile(Sized & "/ID[(" & First & ")(second)]").text
  let pdf = old & write(old)
  read("identity", pdf)
  doAssert pdf.half(0) == First
  doAssert pdf.half(1).len == 16 and pdf.half(1) != "second"
  doAssert write(old) == write(old), "the same input gave other bytes"
  doAssert half(old & write(old, text = "Now"), 1) != pdf.half(1)
  let again = pdf & write(pdf)
  doAssert again.half(0) == First and again.half(1) != pdf.half(1)
  # However the bytes are taken, they are the same.
  var u = initPdfUpdate(openPdf(old))
  u.put(Contents, toPdf(PdfDict(), shown("New")))
  var pieces = u.take()
  u.put(Info, titled("Final"))
  u.finish()
  pieces.add u.take()
  doAssert old & pieces == pdf
  # What only the first chunk holds counts as well.
  var other = initPdfUpdate(openPdf(old))
  other.put(Contents, toPdf(PdfDict(), shown("Now")))
  let chunk = other.take()
  other.put(Info, titled("Final"))
  other.finish()
  doAssert half(old & chunk & other.take(), 1) != pdf.half(1)

block oddIdentities:
  for (id, start) in [
    ("[5 0 R(b)]", "/ID[5 0 R ("),
    ("[(a)]", "/ID[(a) ("),
    ("[]", "/ID[]/"),
    ("(a)", "/ID(a)/Size"),
    ("", "/Info 5 0 R/Size"),
  ]:
    let entry =
      if id.len > 0:
        "/ID" & id
      else:
        ""
    let update = write(oldFile(Sized & entry).text)
    doAssert start in update.newTrailer, update.newTrailer
    doAssert ("/ID" in update) == (id.len > 0)

block informationDictionary:
  # The trailer has none, and nothing else changes.
  let old = oldFile("/Size 6/Root 1 0 R/ID[(a)(b)]").text
  var u = initPdfUpdate(openPdf(old))
  refused(PdfValueError, "unknown PDF trailer reference"):
    u.finish(PdfRef(num: 6))
  doAssert u.take() == ""
  u.finish(Info)
  let update = u.take()
  doAssert update.startsWith("xref\n0 0\ntrailer\n")
  read("information", old & update, "Old", "Draft")
  var other = initPdfUpdate(openPdf(old))
  other.finish(Contents)
  doAssert half(old & other.take(), 1) != half(old & update, 1)
  # One that takes the place of another.
  let named = oldFile().text
  var second = initPdfUpdate(openPdf(named))
  second.put(Contents, toPdf(PdfDict(), shown("New")))
  second.finish(second.add(titled("Final")))
  read("second information", named & second.take())

func addStream(pdf: var Pdf, num: int, packed: openArray[int], more = "") =
  ## Adds a table that is the stream `num`, with the places of these objects.
  var data, index = ""
  for i in packed:
    let place = pdf.offsets[i]
    index.add $i & " 1 "
    data.add "\1" & char(place shr 8) & char(place and 0xFF) & "\0"
  pdf.table = pdf.text.len - pdf.base
  let dict = "/Type/XRef/W[1 2 1]/Size 9/Root 1 0 R/Info 5 0 R/Index[" & index & "]"
  pdf.add(num, streamOf(dict & more, data))

func streamFile(): Pdf =
  result = fiveObjects()
  result.addStream(6, [1, 2, 3, 4, 5])
  result.finish()

block kindsOfTables:
  # Classic behind a stream is classic, a stream behind a classic table is not.
  var pdf = streamFile()
  refused(PdfUnsupportedError, "newest cross-reference table is a stream"):
    discard initPdfUpdate(openPdf(pdf.text))
  let first = pdf.table
  pdf.add(7, "(more)")
  pdf.addTable(pdf.rowsOf([7]), "/Size 8/Root 1 0 R/Info 5 0 R/Prev " & $first)
  pdf.finish()
  let update = write(pdf.text)
  read("classic behind a stream", pdf.text & update)
  let second = pdf.table
  pdf.add(7, "(again)")
  pdf.addStream(8, [7], "/Prev " & $second)
  pdf.finish()
  refused(PdfUnsupportedError, "newest cross-reference table is a stream"):
    discard initPdfUpdate(openPdf(pdf.text))

block hybrid:
  # The stream holds the title, which the classic table calls free.
  var old = fiveObjects()
  old.addStream(6, [5])
  let hidden = old.table
  old.addTable(
    old.rowsOf([1, 2, 3, 4, 6]) & "5 1\n" & line(0, 'f'),
    "/Size 7/Root 1 0 R/Info 5 0 R/XRefStm " & $hidden,
  )
  old.finish()
  let update = write(old.text)
  doAssert update.newTrailer ==
    "<</Root 1 0 R/Info 5 0 R/Size 7/Prev " & $old.table & ">>", update.newTrailer
  read("hybrid", old.text & update)

block rebuilt:
  # Found at opening, and only when an object is loaded.
  let old = oldFile()
  let lost = old.text.replace("startxref\n" & $old.table, "startxref\n3")
  refused(PdfUnsupportedError, "had to be rebuilt"):
    discard initPdfUpdate(openPdf(lost))
  let
    place = line(old.offsets[4])
    wrong = old.text.replace(place, line(old.offsets[4] + 3))
  var r = openPdf(wrong)
  discard r.load(Contents)
  refused(PdfUnsupportedError, "had to be rebuilt"):
    discard initPdfUpdate(r)

block protected:
  refused(PdfUnsupportedError, "encryption"):
    discard initPdfUpdate(openPdf(oldFile(Sized & "/Encrypt 5 0 R").text))
  # A file opened with its password is refused as well. The entry is put into an open
  # file here, which needs no sample of a protected one.
  privateAccess(PdfReader)
  var r = openPdf(oldFile().text)
  r.table.trailer["Encrypt"] = toPdf(Info)
  refused(PdfUnsupportedError, "protected file"):
    discard initPdfUpdate(r)
  r.table.trailer["Encrypt"] = toPdf()
  discard initPdfUpdate(r)

block twentyTimes:
  # Each changes the text or the title, and the other one is what an earlier update
  # wrote. A /Prev that skips an update shows an older one.
  var
    pdf = oldFile(Sized & "/ID[(a)(b)]").text
    text = "Old"
    title = "Draft"
  for i in 1 .. 20:
    let old = pdf
    var u = initPdfUpdate(openPdf(old))
    if i mod 2 == 1:
      text = "Text" & $i
      u.put(Contents, toPdf(PdfDict(), shown(text)))
    else:
      title = "Title" & $i
      u.put(Info, titled(title))
    u.finish()
    pdf.add u.take()
    doAssert pdf.startsWith(old)
    read("update " & $i, pdf, text, title)
    if i < 19:
      # The other programs get the last two: one shows an earlier title, one a text.
      made.setLen(made.high)

func withFree(head: int, rows: string): Pdf =
  ## `oldFile` with these rows for the objects 8 and 9, and object 0 leading to `head`.
  result = oldFile(rows = "8 2\n" & rows)
  result.text = result.text.replace(line(0, 'f', 65535), line(head, 'f', 65535))

func twoFree(): Pdf =
  ## 0 leads to 8, that to 9, and that back to 0.
  withFree(8, line(9, 'f', 1) & line(0, 'f', 1))

proc freeChain(pdf: string): seq[int] =
  ## The free objects in the order of their chain, which must hold each of them.
  let table = readXref(pdf)
  result = @[]
  var next = table.entryOf(0).offset
  while next != 0:
    let entry = table.entryOf(int32(next))
    doAssert not entry.inUse and int(next) notin result, $next & " after " & $result
    result.add int(next)
    next = entry.offset
  doAssert result.sorted ==
    table.entries.filterIt(not it.inUse and it.num > 0).mapIt(int(it.num)),
    "a free object is not in the chain " & $result

proc deleting(old: string, ats: varargs[PdfRef]): string =
  ## The file without these objects.
  var u = initPdfUpdate(openPdf(old))
  for at in ats:
    u.delete(at)
  u.finish()
  result = old & u.take()
  var r = openPdf(result)
  for at in ats:
    doAssert at notin r.refs and r.load(at) == toPdf(), $at & " is still there"
    doAssert r.load(PdfRef(num: at.num, gen: at.gen + 1)) == toPdf()
  doAssert not r.fileEnd.rebuilt

func rooted(root: string, more: varargs[(int, string)]): Pdf =
  ## `oldFile` with these objects as well, and this `/Root`.
  result = fiveObjects()
  var nums = @[1, 2, 3, 4, 5]
  for (num, body) in more:
    result.add(num, body)
    nums.add num
  result.addTable(result.rowsOf(nums), "/Size 6/Root " & root & "/Info 5 0 R")
  result.finish()

func chain(count: int): seq[(int, string)] =
  ## The objects from 10 on, each a reference to the next, and the last one to object 1.
  result = @[]
  for i in 0 ..< count:
    let next =
      if i == count - 1:
        1
      else:
        11 + i
    result.add (10 + i, $next & " 0 R")

proc catalogOf(pdf: string): PdfRef =
  var r = openPdf(pdf)
  r.catalog.id

proc refusesCatalog(old: string, ats: varargs[PdfRef]) =
  ## Each of them is refused, and the last of them is the catalog.
  var u = initPdfUpdate(openPdf(old))
  for i, at in ats:
    let words =
      if i == ats.high: " is the catalog" else: " leads from /Root to the catalog"
    refused(PdfValueError, "PDF object " & $at.num & " " & $at.gen & words):
      u.delete(at)
  u.finish()
  doAssert u.take() == "", "a refused deletion changed something"

block wayToTheCatalog:
  const One = PdfRef(num: 1)
  let most = PdfLimits().maxReferenceHops
  for count in [1, 2, most - 1]:
    let old = rooted("10 0 R", chain(count)).text
    doAssert old.catalogOf == One
    refusesCatalog(old, (0 ..< count).mapIt(PdfRef(num: int32(10 + it))) & One)
    # What does not lie on the way can go.
    doAssert deleting(old, Info).catalogOf == One
  # One reference more than a reader follows: such a file has no catalog. Without a part of
  # the way a reader takes the last object that leads to one.
  let long = rooted("10 0 R", chain(most)).text
  doAssertRaises PdfLimitError:
    discard long.catalogOf
  doAssert deleting(long, PdfRef(num: 11)).catalogOf == PdfRef(num: int32(9 + most))
  refusesCatalog(long, One)

block rootLeadsToNone:
  # A reader then takes a catalog by its /Type, and there is no other one.
  const One = PdfRef(num: 1)
  for old in [
    rooted("6 0 R", (6, "7 0 R"), (7, "6 0 R")), # A circle.
    rooted("6 0 R", (6, "6 0 R")),
    rooted("9 0 R"), # In no table.
    rooted("1 3 R"),
    rooted("null"),
    rooted("5 0 R"),
    rooted("6 0 R", (6, ">>")), # Damaged.
    rooted("6 0 R", (6, "<</Type 7 0 R>>"), (7, "/Outlines")),
  ]:
    doAssert old.text.catalogOf == One
    refusesCatalog(old.text, One)
  # The other half of the circle can go.
  let circle = rooted("6 0 R", (6, "7 0 R"), (7, "6 0 R")).text
  doAssert deleting(circle, PdfRef(num: 7)).catalogOf == One
  # An entry that is free, or leads to another object or generation, counts for nothing.
  let good = rooted("6 0 R", (6, "1 0 R"), (7, Catalog))
  for wrong in [
    line(good.offsets[1], 'f'), line(good.offsets[1]), line(good.offsets[6] + 1)
  ]:
    let text = good.text.replace(line(good.offsets[6]), wrong)
    refusesCatalog(text, One)
  # Object 1 lies at byte 9, where its free entry leads as well.
  let freed = rooted("1 0 R", (6, Catalog))
  refusesCatalog(freed.text.replace(line(9), line(9, 'f')), PdfRef(num: 6))
  let other = rooted("6 3 R", (6, "1 0 R"), (7, Catalog))
  let place = line(other.offsets[6])
  let third = other.text.replace(place, line(other.offsets[6], gen = 3))
  doAssert third.catalogOf == PdfRef(num: 7)
  refusesCatalog(third, PdfRef(num: 7))
  # With a /Type that is an object of its own.
  let typed = rooted("9 0 R", (1, "<</Type 6 0 R/Pages 2 0 R>>"), (6, "/Catalog")).text
  refusesCatalog(typed, One)

block oneOfTwoCatalogs:
  # /Root says which one counts, with or without a /Type.
  for body in [Catalog, "<</Pages 7 0 R>>"]:
    let old = rooted("6 0 R", (6, body), (7, Tree)).text
    refusesCatalog(old, PdfRef(num: 6))
    doAssert deleting(old, PdfRef(num: 1)).catalogOf == PdfRef(num: 6)

block catalogInTheTrailer:
  let old = rooted(Catalog, (6, Catalog)).text
  doAssert old.catalogOf == PdfRef()
  doAssert deleting(old, PdfRef(num: 1), PdfRef(num: 6)).catalogOf == PdfRef()

block wayChangedByPut:
  const
    One = PdfRef(num: 1)
    Six = PdfRef(num: 6)
  let old = rooted("6 0 R", (6, "1 0 R")).text
  # Around the old catalog, first over an object that is written after it was named.
  var u = initPdfUpdate(openPdf(old))
  let between = u.reserve()
  u.put(Six, toPdf(between))
  let fresh = u.add(
    toPdf(
      initPdfDict(@{"Type": toPdf(PdfName("Catalog")), "Pages": toPdf(PdfRef(num: 2))})
    )
  )
  u.put(between, toPdf(fresh))
  u.delete(One)
  for (at, words) in [
    (Six, "leads from /Root"), (between, "leads from /Root"), (fresh, "is the catalog")
  ]:
    refused(PdfValueError, words):
      u.delete(at)
  # The way ends sooner, and what was behind it can go.
  u.put(Six, toPdf(initPdfDict(@{"Pages": toPdf(PdfRef(num: 2))})))
  refused(PdfValueError, "is the catalog"):
    u.delete(Six)
  u.delete(between)
  u.delete(fresh)
  u.finish()
  let pdf = old & u.take()
  doAssert pdf.catalogOf == Six
  doAssert freeChain(pdf) == [1, 7, 8]
  # A circle ends too.
  var round = initPdfUpdate(openPdf(old))
  round.put(One, toPdf(Six))
  refused(PdfValueError, "to the catalog"):
    round.delete(Six)

block packedCatalog:
  # Behind a table that is a stream an update is refused. Behind a classic one that
  # follows it, the catalog is found in its object stream.
  var old = fiveObjects()
  old.add(6, streamOf("/Type/ObjStm/N 1/First 4", "8 0 " & Catalog))
  old.add(9, "8 0 R")
  old.table = old.text.len
  func placed(offset: int): string =
    "\1" & char(offset shr 8) & char(offset and 0xFF) & "\0"

  var rows = ""
  for num in 1 .. 6:
    rows.add placed(old.offsets[num])
  rows.add placed(old.table) & "\2\0\6\0" & placed(old.offsets[9])
  old.add(
    7, streamOf("/Type/XRef/W[1 2 1]/Size 10/Root 9 0 R/Info 5 0 R/Index[1 9]", rows)
  )
  old.finish()
  refused(PdfUnsupportedError, "newest cross-reference table is a stream"):
    discard initPdfUpdate(openPdf(old.text))
  let first = old.table
  old.addTable("0 0\n", "/Size 10/Root 9 0 R/Info 5 0 R/Prev " & $first)
  old.finish()
  doAssert old.text.catalogOf == PdfRef(num: 8)
  refusesCatalog(old.text, PdfRef(num: 9), PdfRef(num: 8))
  # Another catalog is not the one that counts.
  doAssert deleting(old.text, PdfRef(num: 1)).catalogOf == PdfRef(num: 8)

block otherRootsOfAFile:
  # The page tree, /Info and /ID behind references: a file without them still opens.
  let old = rooted(
      "1 0 R/ID 9 0 R/Old true",
      (1, "<</Type/Catalog/Pages 6 0 R>>"),
      (6, "2 0 R"),
      (7, "5 0 R"),
      (9, "[(first)(second)]"),
    ).text
    .replace("/Info 5 0 R", "/Info 7 0 R")
  for (num, pages) in [(2, 0), (6, 0), (5, 1), (7, 1), (9, 1)]:
    let pdf = deleting(old, PdfRef(num: int32(num)))
    var r = openPdf(pdf)
    doAssert r.catalog.id == PdfRef(num: 1)
    doAssert r.readPages.pageCount == pages, $num
    doAssert ("Info" in r.trailer) == (num != 7)

block signedObject:
  # The bytes that a signature covers stay, whatever is deleted.
  let old = rooted(
    "1 0 R",
    (6, "<</FT/Sig/V 7 0 R>>"),
    (7, "<</Type/Sig/ByteRange[0 9 20 9]/Contents<00>>>"),
  ).text
  for at in [Contents, PdfRef(num: 7)]:
    let pdf = deleting(old, at)
    doAssert pdf.startsWith(old)
    doAssert pdf.catalogOf == PdfRef(num: 1)

block bytesOfADeletion:
  # The two rows of the older free objects are not repeated.
  let old = twoFree()
  var u = initPdfUpdate(openPdf(old.text))
  u.delete(Info)
  u.put(PdfRef(num: 2), toPdf(8))
  u.delete(Contents)
  u.finish()
  let update = u.take()
  doAssert update ==
    "2 0 obj\n8\nendobj\nxref\n0 1\n" & line(4, 'f', 65535) & "2 1\n" &
    line(old.text.len) & "4 2\n" & line(5, 'f', 1) & line(8, 'f', 1) &
    "trailer\n<</Root 1 0 R/Size 10/Prev " & $old.table & ">>\nstartxref\n" &
    $(old.text.len + 17) & "\n%%EOF\n", update
  doAssert freeChain(old.text & update) == [4, 5, 8, 9]

block deletionRefused:
  # Nothing is changed by any of them.
  var u = initPdfUpdate(openPdf(twoFree().text))
  for at in [
    PdfRef(num: 7),
    PdfRef(num: 8),
    PdfRef(num: 8, gen: 1),
    PdfRef(num: 4, gen: 1),
    PdfRef(num: 10),
    PdfRef(),
    PdfRef(num: -1),
  ]:
    refused(PdfValueError, "no PDF object " & $at.num & " " & $at.gen & " to delete"):
      u.delete(at)
  refused(PdfValueError, "PDF object 1 0 is the catalog"):
    u.delete(PdfRef(num: 1))
  u.put(PdfRef(num: 1), toPdf(1))
  refused(PdfValueError, "PDF object 1 0 is the catalog"):
    u.delete(PdfRef(num: 1))
  u = initPdfUpdate(openPdf(twoFree().text))
  refused(PdfValueError, "catalog"):
    u.delete(PdfRef(num: 1))
  u.finish()
  doAssert u.take() == ""

block deletedTwice:
  # Under its new generation it is not there either.
  var u = initPdfUpdate(openPdf(oldFile().text))
  u.delete(Contents)
  for at in [Contents, PdfRef(num: 4, gen: 1)]:
    refused(PdfValueError, "no PDF object 4 " & $at.gen & " to delete"):
      u.delete(at)
    refused(PdfValueError, "no PDF object 4 " & $at.gen & " to replace"):
      u.put(at, toPdf(1))
  doAssert u.add(toPdf(1)) == PdfRef(num: 6), "a deleted number was given out"

block putThenDeleted:
  let old = oldFile().text
  for isTaken in [false, true]:
    var u = initPdfUpdate(openPdf(old))
    var pdf = old
    u.put(Info, titled("Middle"))
    if isTaken:
      pdf.add u.take()
    u.delete(Info)
    refused(PdfValueError, "no PDF object 5 0"):
      u.put(Info, titled("Final"))
    refused(PdfValueError, "unknown PDF trailer reference"):
      u.finish(Info)
    u.finish()
    pdf.add u.take()
    doAssert freeChain(pdf) == [5]
    doAssert pdf.loaded(Info) == toPdf()
    cut.add Cut(name: "put, then deleted", pdf: pdf, texts: @["Old"])

block highestGeneration:
  const Last = PdfRef(num: 6, gen: 65535)
  var old = fiveObjects()
  old.add(6, "(six)", gen = 65535)
  old.addTable(
    old.rowsOf([1, 2, 3, 4, 5]) & "6 1\n" & line(old.offsets[6], gen = 65535),
    "/Size 7/Root 1 0 R/Info 5 0 R",
  )
  old.finish()
  var u = initPdfUpdate(openPdf(old.text))
  u.delete(Last)
  refused(PdfValueError, "no PDF object 6 65535 to delete"):
    u.delete(Last)
  refused(PdfValueError, "no PDF object 6 65535 to replace"):
    u.put(Last, toPdf(1))
  u.finish()
  let update = u.take()
  doAssert "6 1\n" & line(0, 'f', 65535) in update, update
  doAssert (old.text & update).loaded(Last) == toPdf()
  cut.add Cut(
    name: "generation 65535", pdf: old.text & update, texts: @["Old"], title: "Draft"
  )

block madeThenDeleted:
  # The highest number, one between others, and one that was only reserved.
  let old = oldFile().text
  for doomed in [@[6], @[8], @[6, 7, 8]]:
    var u = initPdfUpdate(openPdf(old))
    doAssert u.add(toPdf("six")).num == 6
    doAssert u.reserve().num == 7
    doAssert u.add(toPdf("eight")).num == 8
    for num in doomed:
      u.delete(PdfRef(num: int32(num)))
    if 7 notin doomed:
      u.put(PdfRef(num: 7), toPdf("seven"))
    doAssert u.reserve().num == 9
    u.delete(PdfRef(num: 9))
    u.finish()
    let pdf = old & u.take()
    doAssert freeChain(pdf) == doomed & @[9]
    doAssert pdf.size == 10
    let alive = openPdf(pdf).refs.mapIt(int(it.num))
    doAssert alive == toSeq(1 .. 8).filterIt(it notin doomed), $alive
    cut.add Cut(
      name: "made, then deleted " & $doomed, pdf: pdf, texts: @["Old"], title: "Draft"
    )
  # Nothing was written, so nothing is.
  var u = initPdfUpdate(openPdf(old))
  u.delete(u.reserve())
  doAssert u.take() == ""
  u.finish()
  doAssert u.take() == ""

block informationDeleted:
  let old = oldFile().text
  let pdf = deleting(old, Info)
  doAssert "Info" notin openPdf(pdf).trailer
  doAssert "Info" in openPdf(deleting(old, Contents)).trailer
  cut.add Cut(name: "no information", pdf: pdf, texts: @["Old"])
  # A new one can take its place.
  var u = initPdfUpdate(openPdf(old))
  u.delete(Info)
  u.finish(u.add(titled("Final")))
  read("other information", old & u.take(), "Old")

block stillReferredTo:
  let pdf = deleting(oldFile().text, Contents)
  var r = openPdf(pdf)
  doAssert r.load(r.firstPage["Contents"].refVal) == toPdf()
  cut.add Cut(name: "no contents", pdf: pdf, title: "Draft", isUsed: true)

block behindADeletion:
  # The first update changes other objects, and the second deletes one more.
  let first = deleting(twoFree().text, Info)
  doAssert freeChain(first) == [5, 8, 9]
  var u = initPdfUpdate(openPdf(first))
  doAssert u.add(titled("Final")).num == 10
  refused(PdfValueError, "no PDF object 5 0"):
    u.put(Info, toPdf(1))
  u.put(Contents, toPdf(PdfDict(), shown("New")))
  u.finish(PdfRef(num: 10))
  let update = u.take()
  doAssert "f \n" notin update, "a free object was repeated"
  let second = first & update
  doAssert freeChain(second) == [5, 8, 9]
  read("behind a deletion", second)
  let third = deleting(second, PdfRef(num: 10))
  doAssert freeChain(third) == [10, 5, 8, 9]
  doAssert third.loaded(Info) == toPdf()
  cut.add Cut(name: "deleted again", pdf: third, texts: @["New"])

block noChainToJoin:
  # What the file has is left alone, and the new objects make a chain of their own.
  for (head, rows) in [
    (1, line(0, 'f', 1) & line(0, 'f', 1)), # In use.
    (7, line(0, 'f', 1) & line(0, 'f', 1)), # In no table.
    (2_000_000_000, line(0, 'f', 1) & line(0, 'f', 1)),
    (9_999_999_999, line(0, 'f', 1) & line(0, 'f', 1)),
    (8, line(9, 'f', 1) & line(8, 'f', 1)), # A circle.
    (8, line(9, 'f', 1) & line(5, 'f', 1)), # Into the object that is deleted.
  ]:
    let old = withFree(head, rows).text
    let pdf = deleting(old, Contents, Info)
    doAssert pdf[old.len .. ^1].startsWith(
      "xref\n0 1\n" & line(4, 'f', 65535) & "4 2\n" & line(5, 'f', 1) & line(0, 'f', 1)
    ), pdf[old.len .. ^1]

block hiddenOrPacked:
  # An object that only the stream of a hybrid file has, and one in an object stream.
  var hybrid = fiveObjects()
  hybrid.addStream(6, [5])
  let hidden = hybrid.table
  hybrid.addTable(
    hybrid.rowsOf([1, 2, 3, 4, 6]) & "5 1\n" & line(0, 'f'),
    "/Size 7/Root 1 0 R/Info 5 0 R/XRefStm " & $hidden,
  )
  hybrid.finish()
  doAssert hybrid.text.loaded(Info).kind == pkDict
  cut.add Cut(name: "hidden", pdf: deleting(hybrid.text, Info), texts: @["Old"])
  var packed = streamFile()
  packed.add(7, streamOf("/Type/ObjStm/N 1/First 4", "8 0 (eight)"))
  let first = packed.table
  packed.table = packed.text.len
  func placed(offset: int): string =
    "\1" & char(offset shr 8) & char(offset and 0xFF) & "\0"

  packed.add(
    9,
    streamOf(
      "/Type/XRef/W[1 2 1]/Size 10/Root 1 0 R/Info 5 0 R/Index[7 3]/Prev " & $first,
      placed(packed.offsets[7]) & "\2\0\7\0" & placed(packed.table),
    ),
  )
  let second = packed.table
  packed.addTable("0 1\n" & line(0, 'f', 65535), "/Size 10/Root 1 0 R/Prev " & $second)
  packed.finish()
  const Eight = PdfRef(num: 8)
  doAssert packed.text.loaded(Eight) == toPdf("eight")
  cut.add Cut(name: "packed", pdf: deleting(packed.text, Eight), texts: @["Old"])

block aPageByHand:
  # Its object and its contents are freed, and the page tree is written without it.
  var doc = initPdfDocument(title = "Draft")
  for text in ["One", "Two", "Three"]:
    var c: Content
    c.text(9, 9, sfHelvetica, 12, text)
    doc.addPage(PageSize(width: 200, height: 200), c)
  doc.finish()
  let old = doc.take()
  for gone in 0 .. 2:
    var r = openPdf(old)
    let root = r.load(r.trailer["Root"].refVal).dictVal["Pages"].refVal
    var tree = r.load(root).dictVal
    var kids = tree["Kids"].arrayVal
    let page = kids[gone].refVal
    let contents = r.load(page).dictVal["Contents"].refVal
    kids.delete(gone)
    tree["Kids"] = toPdf(kids)
    tree["Count"] = toPdf(kids.len)
    var u = initPdfUpdate(r)
    u.delete(page)
    u.delete(contents)
    u.put(root, toPdf(tree))
    u.finish()
    var texts = @["One", "Two", "Three"]
    texts.delete(gone)
    let pdf = old & u.take()
    doAssert freeChain(pdf) == sorted([int(page.num), int(contents.num)])
    cut.add Cut(
      name: "page " & $gone & " deleted", pdf: pdf, texts: texts, title: "Draft"
    )

when declared(getMaxMem):
  block streamCopiedOnce:
    # Each stream is larger than all that is free, so that a second copy shows as growth.
    let old = oldFile().text
    for (isNew, size) in [(false, 16 shl 20), (true, 80 shl 20)]:
      var u = initPdfUpdate(openPdf(old))
      let stream = toPdf(PdfDict(), repeat('x', size))
      let before = getTotalMem()
      doAssert getFreeMem() < size
      if isNew:
        discard u.add(stream)
      else:
        u.put(Contents, stream)
      let grown = getMaxMem() - before
      doAssert grown < size div 4 * 5, "a stream was copied twice: " & $grown
      doAssert u.take().len > size

block states:
  template defect(words: string, body: untyped) =
    refused(AssertionDefect, words):
      body

  var u: PdfUpdate
  defect("not initialized"):
    discard u.reserve()
  defect("not initialized"):
    u.put(Info, toPdf(1))
  defect("not initialized"):
    discard u.add(toPdf(1))
  defect("not initialized"):
    u.delete(Info)
  defect("not initialized"):
    discard u.take()
  defect("not initialized"):
    u.finish()
  u = initPdfUpdate(openPdf(oldFile().text))
  let at = u.reserve()
  doAssert u.take() == ""
  refused(PdfValueError, "unwritten PDF object 6"):
    u.finish()
  doAssert u.take() == ""
  u.put(at, toPdf(1))
  u.finish()
  defect("already finished"):
    discard u.reserve()
  defect("already finished"):
    u.put(Info, toPdf(1))
  defect("already finished"):
    discard u.add(toPdf(1))
  defect("already finished"):
    u.delete(Info)
  defect("already finished"):
    u.finish()

proc findProgram(name, flag, answer: string): string =
  ## Where a program is, or "" when it is absent or another one of the same name.
  result = findExe(name)
  if result.len > 0 and answer notin execCmdEx(quoteShellCommand([result, flag])).output:
    result = ""
  if result.len == 0:
    when defined(linux):
      doAssert not existsEnv("CI"), name & " is absent on Linux CI"
    echo "Skipping ", name, " (absent)"

proc answer(tool: string, args: varargs[string]): string =
  let (output, status) = execCmdEx(quoteShellCommand(@[tool] & @args))
  doAssert status == 0, tool & " failed on " & $args & ":\n" & output
  result = output

proc checkByQpdf(qpdf, path: string, file: Changed) =
  # Only what the catalog reaches is written, so the old page cannot be there.
  let whole = answer(
    qpdf, "--warning-exit-0", "--no-warn", "--qdf", "--object-streams=disable", path,
    "-",
  )
  doAssert "(" & file.text & ") Tj" in whole, file.name & " in qpdf"
  doAssert "/Title (" & file.title & ")" in whole, file.name & " in qpdf"
  let (output, status) = execCmdEx(quoteShellCommand([qpdf, "--check", path]))
  if file.claimsMore:
    # It says the same of the old file, whose claim the update keeps to.
    doAssert status == 3 and output.count("WARNING") == 1 and
      "reported number of objects" in output, file.name & ": " & output
  else:
    doAssert status == 0, file.name & ": " & output

proc checkCut(qpdf, pdfinfo, pdftotext, mutool, path: string, file: Cut) =
  ## The pages that are left show what they did, and nothing is wrong with the file.
  let pages = if file.isUsed: 1 else: file.texts.len
  if qpdf.len > 0:
    let checked = answer(qpdf, "--check", path)
    doAssert "WARNING" notin checked, file.name & ": " & checked
    doAssert answer(qpdf, "--show-npages", path).strip == $pages, file.name
  if pdfinfo.len > 0:
    let lines = answer(pdfinfo, path).splitLines
    doAssert lines.countIt(it.splitWhitespace == ["Pages:", $pages]) == 1, file.name
    let titles = lines.filterIt(it.startsWith("Title:")).mapIt(it.splitWhitespace[1])
    doAssert titles == [file.title].filterIt(it.len > 0), file.name & $titles
  if pdftotext.len > 0:
    let shown = answer(pdftotext, path, "-").splitWhitespace
    # Poppler finds the deleted contents again when a page asks for them.
    doAssert shown == file.texts or file.isUsed, file.name & " in Poppler: " & $shown
  if mutool.len > 0:
    let words = answer(mutool, "draw", "-q", "-F", "txt", path).splitWhitespace
    let shown = words.filterIt(it in ["Old", "New", "One", "Two", "Three"])
    doAssert shown == file.texts, file.name & " in mutool: " & $words

proc checkOutside(dir: string) =
  ## A wrong /Prev shows the old page without a word, so the new text and title count.
  let
    qpdf = findProgram("qpdf", "--version", "qpdf version")
    pdfinfo = findProgram("pdfinfo", "-v", "Poppler")
    pdftotext = findProgram("pdftotext", "-v", "Poppler")
    mutool = findProgram("mutool", "-v", "mutool version")
    path = dir / "file.pdf"
  if qpdf.len > 0:
    writeFile(dir / "old.pdf", oldFile().text)
    discard
      answer(qpdf, "--linearize", "--object-streams=disable", dir / "old.pdf", path)
    let old = readFile(path)
    var r = openPdf(old)
    var u = initPdfUpdate(r)
    u.put(r.trailer["Info"].refVal, titled("Final"))
    u.put(r.firstPage["Contents"].refVal, toPdf(PdfDict(), shown("New")))
    u.finish()
    read("linearized by qpdf", old & u.take())
  for file in made:
    writeFile(path, file.pdf)
    if qpdf.len > 0:
      checkByQpdf(qpdf, path, file)
    if pdfinfo.len > 0:
      let words = answer(pdfinfo, path).splitWhitespace()
      doAssert words[0 .. 1] == @["Title:", file.title], file.name & " in pdfinfo"
    if pdftotext.len > 0:
      doAssert answer(pdftotext, path, "-").strip == file.text,
        file.name & " in Poppler"
    if mutool.len > 0:
      let words = answer(mutool, "draw", "-q", "-F", "txt", path).splitWhitespace()
      doAssert file.text in words and "Old" notin words or file.text == "Old",
        file.name & " in mutool"
      doAssert "/Title(" & file.title & ")" in answer(mutool, "info", path),
        file.name & " in mutool"
  for file in cut:
    writeFile(path, file.pdf)
    checkCut(qpdf, pdfinfo, pdftotext, mutool, path, file)

block outside:
  let dir = createTempDir("update-", "")
  try:
    checkOutside(dir)
  finally:
    removeDir(dir)
