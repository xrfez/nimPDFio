## Before the modules existed, importing them failed. Each guard was removed alone, and the
## case named for it failed. Letting an entry inside a stream end it, even one that leads
## to the text of an object header, makes oneMoreEntryAtEveryByte fail.
## An object that holds a name with `#00` could not be loaded: namesWithZeroByte.
## An object that cannot be read was read again for every call. Not keeping what its error
## said makes unreadableObjectReadOnce fail, and keeping it without counting it,
## keptErrorsShareTheCache. While the reader kept the error itself and raised that one
## object for every call, eachCallItsOwnError failed in each of its three parts.

import std/[assertions, importutils, strutils, tables]
import nimPDFio/[document, filewriter, limits, objects, reader, serialize, xref]
import nimPDFio/doc/[layers, pages]
import ./fuzz/fopen
from ./fuzz/fdocpages import fileOf

privateAccess(PdfReader)
privateAccess(typeof(PdfReader().kept[1]))

const Head = "%PDF-1.4\n"

func entry(pdf, mark: string, eol = " \n"): string =
  ## The table line of the last object in `pdf` that starts with `mark`.
  align($pdf.rfind(mark), 10, '0') & " 00000 n" & eol

func closed(body, table: string, trailer = "<</Size 9/Root 1 0 R>>"): string =
  ## Adds a table, a trailer and the end of the file.
  body & "xref\n" & table & "trailer\n" & trailer & "\nstartxref\n" & $body.len &
    "\n%%EOF\n"

func oneObject(mark = "1 0 obj"): string =
  Head & mark & "\n(one)\nendobj\n"

const FreeHead = "0000000000 65535 f \n"

func notesOf(pdf: string): seq[PdfNote] =
  {.cast(noSideEffect).}:
    readXref(pdf).notes

template syntaxError(pdf: string, message: string, at = -1) =
  ## Opening must fail with this message and, when given, at this byte.
  block:
    try:
      discard readXref(pdf)
      doAssert false, "opened, expected: " & message
    except PdfSyntaxError as error:
      doAssert message in error.msg, error.msg
      doAssert at < 0 or error.offset == at, error.msg

template limitError(pdf: string, options: PdfLimits, name: string) =
  block:
    try:
      discard readXref(pdf, options)
      doAssert false, "opened, expected the limit " & name
    except PdfLimitError as error:
      doAssert error.limit == name, error.msg

template unsupported(pdf: string, name: string) =
  block:
    try:
      discard readXref(pdf)
      doAssert false, "opened, expected: " & name
    except PdfUnsupportedError as error:
      doAssert error.feature == name, error.msg

func update(pdf, objects, table: string): string =
  ## Appends an incremental update whose trailer points back to the table before it.
  let prev = pdf.rfind("\nxref\n") + 1
  closed(pdf & objects, table, "<</Size 9/Root 1 0 R/Prev " & $prev & ">>")

block entriesOfOneTable:
  let body = oneObject()
  let pdf = closed(body, "0 2\n" & FreeHead & body.entry("1 0 obj"))
  let table = readXref(pdf)
  doAssert table.notes.len == 0
  doAssert table.trailer["Root"] == toPdf(PdfRef(num: 1))
  doAssert table.entryOf(1).inUse and table.entryOf(1).offset == Head.len
  for num in [0'i32, 2, -1, high(int32)]:
    doAssert not table.entryOf(num).inUse

block entriesOfOddLength:
  # 19 and 21 bytes instead of 20.
  let body = oneObject() & "2 0 obj\n2\nendobj\n"
  for eol in ["\n", "\r", " \n", "\r\n", " \r\n", "  \r\n"]:
    let table = readXref(
      closed(
        body,
        "0 3\n0000000000 65535 f" & eol & body.entry("1 0 obj", eol) &
          body.entry("2 0 obj", eol),
      )
    )
    doAssert table.entryOf(1).offset == body.find("1 0 obj")
    doAssert table.entryOf(2).offset == body.find("2 0 obj")

block tableNumberedFromOne:
  let body = oneObject()
  # The numbers are taken as written, whatever the entries look like.
  let shifted = readXref(closed(body, "1 2\n" & FreeHead & body.entry("1 0 obj")))
  doAssert not shifted.entryOf(1).inUse
  doAssert shifted.entryOf(2).offset == Head.len
  doAssert shifted.notes.len == 0

  # Tables that rightly start at 1, or free object 1 as an update does.
  let right = closed(body, "1 1\n" & body.entry("1 0 obj"))
  doAssert readXref(right).entryOf(1).offset == Head.len
  let freed = update(right, "", "1 1\n0000000000 00001 f \n")
  doAssert not readXref(freed).entryOf(1).inUse
  let second =
    closed(body, "0 1\n" & FreeHead & "1 2\n" & FreeHead & body.entry("1 0 obj"))
  doAssert readXref(second).entryOf(2).offset == Head.len
  let inUse =
    closed(body, "1 1\n" & body.entry("1 0 obj").replace("00000 n", "65535 n"))
  doAssert readXref(inUse).entryOf(1).offset == Head.len
  for pdf in [right, freed, second, inUse]:
    doAssert notesOf(pdf).len == 0
  doAssert readXref(closed(body, "1 0\n")).notes.len == 0

block bytesBeforeTheHeader:
  let body = oneObject()
  let pdf = closed(body, "1 1\n" & body.entry("1 0 obj"))
  for junk in ["\n", "HTTP/1.1 200 OK\r\n\r\n", repeat('\xFF', 1024)]:
    let table = readXref(junk & pdf)
    doAssert table.base == junk.len
    doAssert table.entryOf(1).offset == Head.len
  syntaxError(repeat(' ', 1025) & pdf, "no PDF header", 0)
  syntaxError("", "no PDF header", 0)

block endOfTheFile:
  let body = oneObject()
  let pdf = closed(body, "1 1\n" & body.entry("1 0 obj"))
  let fileEnd = @[PdfNote(what: nkFileEnd)]
  for tail in ["", "\n", "\0\0 \r\n"]:
    doAssert notesOf(pdf & tail).len == 0
  doAssert notesOf(pdf & "junk") == fileEnd
  doAssert notesOf(pdf[0 ..< pdf.rfind("%%EOF")]) == fileEnd
  # The keyword itself must lie in the last 2,048 bytes.
  let afterKeyword = pdf.len - pdf.rfind("startxref")
  doAssert notesOf(pdf & repeat('x', 2048 - afterKeyword)) == fileEnd
  syntaxError(pdf & repeat('x', 2049 - afterKeyword), "no startxref")

block newestEntryWins:
  let first = oneObject() & "2 0 obj\n(two)\nendobj\n"
  let one =
    closed(first, "0 3\n" & FreeHead & first.entry("1 0 obj") & first.entry("2 0 obj"))
  let second = one & "1 0 obj\n(new one)\nendobj\n"
  let two =
    update(one, "1 0 obj\n(new one)\nendobj\n", "1 1\n" & second.entry("1 0 obj"))
  let three = update(two, "", "2 1\n0000000000 00001 f \n")
  doAssert readXref(two).entryOf(1).offset == one.len
  doAssert readXref(two).entryOf(2).offset == first.find("2 0 obj")
  doAssert readXref(three).entryOf(1).offset == one.len
  doAssert not readXref(three).entryOf(2).inUse
  doAssert "Prev" notin readXref(one).trailer
  doAssert readXref(three).trailer["Prev"].intVal == two.rfind("\nxref\n") + 1
  doAssert notesOf(three).len == 0

  limitError(three, PdfLimits(maxPrevHops: 1), "maxPrevHops")
  doAssert readXref(three, PdfLimits(maxPrevHops: 2)).entryOf(1).inUse

block objectListedTwiceInOneTable:
  let body = oneObject() & "1 0 obj\n(again)\nendobj\n"
  let other = align($body.find("1 0 obj"), 10, '0') & " 00000 n \n"
  let pdf = closed(body, "1 1\n" & body.entry("1 0 obj") & "1 1\n" & other)
  doAssert readXref(pdf).entryOf(1).offset == body.rfind("1 0 obj")
  doAssert notesOf(pdf) == @[PdfNote(what: nkRepeatedEntry, num: 1)]
  # Saying the same thing twice needs no choice.
  let same = closed(body, "1 1\n" & other & "1 1\n" & other)
  doAssert notesOf(same).len == 0

block prevLoops:
  let body = oneObject()
  let table = "1 1\n" & body.entry("1 0 obj")
  let itself = closed(body, table, "<</Prev " & $body.len & ">>")
  doAssert notesOf(itself) == @[PdfNote(what: nkPrevLoop)]
  # The older table points forward to the newer one.
  let old = body & "xref\n" & table & "trailer\n<</Prev 0000000>>\n"
  let pair = closed(
    old.replace("0000000", align($old.len, 7, '0')),
    table,
    "<</Prev " & $body.len & ">>",
  )
  doAssert notesOf(pair) == @[PdfNote(what: nkPrevLoop)]
  doAssert readXref(pair).entryOf(1).inUse

block damagedPrev:
  let body = oneObject()
  let table = "1 1\n" & body.entry("1 0 obj")
  doAssert readXref(closed(body, table, "<</Prev null>>")).entryOf(1).inUse
  syntaxError(
    closed(body, table, "<</Prev 5 0 R>>"), "/Prev is not an integer", body.len
  )
  for prev in ["-1", "99999", $high(int64)]:
    syntaxError(closed(body, table, "<</Prev " & prev & ">>"), "lies outside the file")
  syntaxError(closed(body, table, "<</Prev 9>>"), "cross-reference table")

block damagedTables:
  let body = oneObject()
  let line = body.entry("1 0 obj")
  syntaxError(closed(body, "1 2\n" & line), "expected an object's offset")
  syntaxError(closed(body, "1 1\n" & line & line), "expected")
  syntaxError(closed(body, "1 1\n" & line.replace(" n", " x")), "expected n or f")
  syntaxError(closed(body, "-1 1\n" & line), "expected a cross-reference subsection")
  syntaxError(closed(body, "1 -1\n"), "expected the size", body.len + 7)
  syntaxError(closed(body, "1 1\n" & line, "[1]"), "expected a trailer dictionary")
  syntaxError(closed(body, "1 1\n" & line, "9"), "expected a trailer dictionary")
  syntaxError(body & "xref\n1 1\n" & line & "startxref\n" & $body.len, "expected")
  # `startxref` leads to something else than a table.
  for start in ["0", "9", "12", "-1", "99999", "(a)", ""]:
    syntaxError(body & "startxref\n" & start & "\n%%EOF\n", "")

block claimedNumbersCostNothing:
  let body = oneObject()
  let line = body.entry("1 0 obj")
  let before = getMaxMem()
  syntaxError(closed(body, "0 8000000\n" & FreeHead), "expected an object's offset")
  syntaxError(closed(body, "0 " & $high(int64) & "\n" & FreeHead), "expected")
  doAssert readXref(closed(body, "8000000 1\n" & line)).entryOf(8_000_000).inUse
  doAssert getMaxMem() - before < 1_000_000

block objectNumberLimit:
  let body = oneObject()
  let line = body.entry("1 0 obj")
  let few = PdfLimits(maxObjects: 7)
  doAssert readXref(closed(body, "7 1\n" & line), few).entryOf(7).inUse
  limitError(closed(body, "7 2\n" & line & line), few, "maxObjects")
  limitError(closed(body, $high(int64) & " 1\n" & line), PdfLimits(), "maxObjects")
  limitError(
    closed(body, "2147483648 1\n" & line),
    PdfLimits(maxObjects: high(int)),
    "maxObjects",
  )

block unsupportedFeatures:
  let body = oneObject()
  let table = "1 1\n" & body.entry("1 0 obj")
  let encrypted = closed(body, table, "<</Encrypt 2 0 R>>")
  # The newest trailer has it: the reader decrypts. When only an older one has, it is refused.
  doAssert readXref(encrypted).entryOf(1).inUse
  unsupported(update(encrypted, "", "0 0\n"), "encryption")
  doAssert readXref(closed(body, table, "<</Encrypt null/XRefStm null>>"))
    .entryOf(1).inUse

block otherObjectsAreNoTables:
  # Files whose table is a stream are in treadxrefstream.nim.
  let body = oneObject()
  let other = "2 0 obj\n<</Type/XRef/Size 3/Length 0>>\nstream\n\nendstream\n"
  let tail = "startxref\n" & $body.len & "\n%%EOF\n"
  syntaxError(body & other & tail, "expected a cross-reference table")
  syntaxError(body & other.replace(" obj", " job") & tail, "expected the keyword obj")

func fileOf(objects: varargs[string]): string =
  ## A file whose table lists the given bodies as objects 1, 2 and so on.
  var body = Head
  var table = "0 " & $(objects.len + 1) & "\n" & FreeHead
  for i, text in objects:
    let mark = $(i + 1) & " 0 obj\n"
    table.add align($body.len, 10, '0') & " 00000 n \n"
    body.add mark & text & "\nendobj\n"
  result = closed(body, table)

proc loadOnly(pdf: string, num = 1'i32, options = PdfLimits()): PdfObject =
  var r = openPdf(pdf, options)
  result = r.load(PdfRef(num: num))

template damaged(pdf: string, message: string, at = -1) =
  ## Opening must work and loading object 1 must fail.
  block:
    var r = openPdf(pdf)
    try:
      discard r.load(PdfRef(num: 1))
      doAssert false, "loaded, expected: " & message
    except PdfSyntaxError as error:
      doAssert message in error.msg, error.msg
      doAssert at < 0 or error.offset == at, error.msg

template overLimit(name: string, body: untyped) =
  block:
    try:
      body
      doAssert false, "expected the limit " & name
    except PdfLimitError as error:
      doAssert error.limit == name, error.msg

block writtenObjectsLoadEqual:
  var dict: PdfDict
  dict["A#B"] = toPdf(PdfName("x y"))
  dict["Nested"] = toPdf(@[toPdf(@[toPdf(1), toPdf()]), toPdf(PdfDict())])
  var streamDict: PdfDict
  streamDict["Type"] = toPdf(PdfName("Metadata"))
  let values = [
    toPdf(dict),
    toPdf(),
    toPdf(false),
    toPdf(low(int64)),
    toPdf(-0.25),
    toPdf(PdfName("")),
    toPdf("\0()\\\r\n\xFF"),
    toPdf(PdfRef(num: 1)),
    toPdf(streamDict, "\r\n\0 endstream-like bytes\r\n"),
    toPdf(PdfDict(), ""),
    toPdf(PdfDict(), "endstream\nendobj\n10 0 obj"),
  ]
  var w = initPdfWriter()
  var refs: seq[PdfRef] = @[]
  for value in values:
    refs.add w.add(value)
  w.finish(refs[0], refs[0])
  var r = openPdf(w.take())
  for pass in 1 .. 2:
    for i, at in refs:
      doAssert r.load(at) == values[i], $values[i].kind
  doAssert r.trailer["Info"] == toPdf(refs[0])
  doAssert r.notes.len == 0

func pageText(page: int): string =
  "BT (page " & $page & ") Tj ET"

proc documentOf(pages: int): string =
  var d = initPdfDocument("Pages")
  for page in 1 .. pages:
    d.addPage(PageSize(width: 100, height: 200), pageText(page))
  d.finish()
  result = d.take()

proc checkEveryObject(pdf: string): int =
  ## Compares each object's file text with that of the loaded value, and returns how
  ## many objects the file holds.
  var r = openPdf(pdf)
  var pos = pdf.find("\n", pdf.find("\n") + 1) + 1
  while not pdf.continuesWith("xref\n", pos):
    let num = parseInt(pdf[pos ..< pdf.find(' ', pos)])
    var text = $num & " 0 obj\n"
    text.addPdf(r.load(PdfRef(num: int32(num))))
    text.add "\nendobj\n"
    doAssert pdf.continuesWith(text, pos), "object " & $num & " differs"
    pos += text.len
    inc result
  doAssert r.notes.len == 0

proc pageContents(r: var PdfReader, node: PdfObject): seq[string] =
  for kid in r.resolve(node.dictVal["Kids"]).arrayVal:
    let child = r.resolve(kid)
    if "Kids" in child.dictVal:
      result.add r.pageContents(child)
    else:
      result.add r.resolve(child.dictVal["Contents"]).streamData

block documentsLoadEqual:
  for pages in [1, 33, 3000]:
    let pdf = documentOf(pages)
    let objects = checkEveryObject(pdf)
    var r = openPdf(pdf)
    doAssert objects == r.trailer["Size"].intVal - 1
    let catalog = r.resolve(r.trailer["Root"])
    let contents = r.pageContents(r.resolve(catalog.dictVal["Pages"]))
    doAssert contents.len == pages
    for i, text in contents:
      doAssert text == pageText(i + 1)

block severalUpdates:
  let one = fileOf("(one)", "(two)", "(three)")
  let changed = "2 0 obj\n(new two)\nendobj\n"
  let two = update(one, changed, "2 1\n" & (one & changed).entry("2 0 obj"))
  let again = "2 1 obj\n(newest)\nendobj\n"
  let line = (two & again).entry("2 1 obj").replace("00000 n", "00001 n")
  let three = update(two, again, "2 2\n" & line & "0000000000 00001 f \n")
  doAssert loadOnly(two, 2) == toPdf("new two")
  var r = openPdf(three)
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert r.load(PdfRef(num: 2, gen: 1)) == toPdf("newest")
  doAssert r.load(PdfRef(num: 2)).kind == pkNull
  doAssert r.load(PdfRef(num: 3)).kind == pkNull
  doAssert r.notes.len == 0

func linearized(): string =
  ## The first page's table comes first in the file and points to the main table.
  let head =
    Head & "4 0 obj\n<</Linearized 1>>\nendobj\n" & "xref\n4 2\n" & Head.entry("%PDF") &
    "FIVE...... 00000 n \ntrailer\n<</Size 6/Root 5 0 R/Prev MAIN..>>\n" &
    "startxref\n0\n%%EOF\n"
  let body = head & "5 0 obj\n<</Type/Catalog>>\nendobj\n" & "1 0 obj\n(one)\nendobj\n"
  let lines = FreeHead & body.entry("1 0 obj") & body.entry("5 0 obj")
  let whole =
    body & "xref\n0 2\n" & lines[0 ..< 40] & "trailer\n<</Size 4>>\nstartxref\n" &
    $(head.find("\nxref") + 1) & "\n%%EOF\n"
  result = whole
    .replace("0000000000 00000 n", align($Head.len, 10, '0') & " 00000 n")
    .replace("FIVE......", align($body.rfind("5 0 obj"), 10, '0'))
    .replace("MAIN..", align($body.len, 6, '0'))

block linearizedFile:
  var r = openPdf(linearized())
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert r.load(PdfRef(num: 4)).dictVal["Linearized"] == toPdf(1)
  doAssert r.resolve(r.trailer["Root"]).dictVal["Type"] == toPdf(PdfName("Catalog"))
  doAssert r.trailer["Size"] == toPdf(6)
  doAssert r.notes.len == 0

block freeAndAbsent:
  var r = openPdf(fileOf("(one)"))
  for at in [
    PdfRef(),
    PdfRef(num: 0, gen: 65535),
    PdfRef(num: 2),
    PdfRef(num: -1),
    PdfRef(num: high(int32)),
    PdfRef(num: 1, gen: 1),
  ]:
    doAssert r.load(at).kind == pkNull
    doAssert r.resolve(toPdf(at)).kind == pkNull
  # Object 0 is never there, whatever the table says.
  let zero = Head & "0 0 obj\n(zero)\nendobj\n"
  doAssert loadOnly(closed(zero, "0 1\n" & zero.entry("0 0 obj")), 0).kind == pkNull

block references:
  var r = openPdf(fileOf("2 0 R", "3 0 R", "(end)", "4 0 R", "6 0 R", "5 0 R", "9 0 R"))
  doAssert r.load(PdfRef(num: 1)) == toPdf(PdfRef(num: 2))
  doAssert r.resolve(toPdf(PdfRef(num: 1))) == toPdf("end")
  doAssert r.resolve(toPdf(12)) == toPdf(12)
  doAssert r.resolve(toPdf(PdfRef(num: 7))).kind == pkNull
  for circle in [4'i32, 5]:
    doAssert r.load(PdfRef(num: circle)).kind == pkRef
    overLimit("maxReferenceHops"):
      discard r.resolve(toPdf(PdfRef(num: circle)))
  for hops in 2 .. 3:
    var limited =
      openPdf(fileOf("2 0 R", "3 0 R", "(end)"), PdfLimits(maxReferenceHops: hops))
    if hops == 3:
      doAssert limited.resolve(toPdf(PdfRef(num: 1))) == toPdf("end")
    else:
      overLimit("maxReferenceHops"):
        discard limited.resolve(toPdf(PdfRef(num: 1)))

func streamFile(stream: string, length = "7 0 R"): string =
  ## Object 1 is the given stream and the others are lengths to refer to.
  fileOf(
    stream, "4", "2 0 R", "(4)", "5 0 R", "<</Length 1 0 R>>\nstream\nx\nendstream", ")"
  )

template streamIs(text, expected: string, faults: varargs[PdfNoteKind]) =
  block:
    var r = openPdf(streamFile(text))
    for pass in 1 .. 2:
      let value = r.load(PdfRef(num: 1))
      doAssert value.kind == pkStream
      doAssert value.streamData == expected, value.streamData.escape
      doAssert "Length" notin value.streamDict
      let span = r.kept[1].data
      doAssert span.b - span.a + 1 == expected.len, $span
    var found: seq[PdfNote] = @[]
    for fault in faults:
      found.add PdfNote(what: fault, num: 1)
    doAssert r.notes == found, $r.notes

block streamLengths:
  streamIs("<</Length 4>>stream\nabcd\nendstream", "abcd")
  streamIs("<</Length 4>>\nstream\nabcdendstream", "abcd")
  # One line end may follow the data, so more than that is taken for data.
  streamIs("<</Length 4>>\nstream\nabcd \r\n\nendstream", "abcd \r\n", nkLengthWrong)
  streamIs("<</Length 2 0 R>>\nstream\nabcd\nendstream", "abcd")
  streamIs("<</Length 3 0 R>>\nstream\nabcd\nendstream", "abcd")
  streamIs("<</Length 13>>\nstream\nabcdendstream\nendstream", "abcdendstream")
  streamIs("<</Length 4>> % a comment\nstream\nabcd\nendstream", "abcd")

  streamIs("<<>>\nstream\nabcd\nendstream", "abcd", nkLengthMissing)
  # Not a number, free, a string, a stream that refers back, and damaged.
  for length in ["(4)", "null", "4.0", "99 0 R", "4 0 R", "6 0 R", "7 0 R"]:
    streamIs(
      "<</Length " & length & ">>\nstream\nabcd\nendstream", "abcd", nkLengthMissing
    )
  for length in ["0", "3", "6", "8", "-1", "-99999", "99999", $high(int64)]:
    streamIs(
      "<</Length " & length & ">>\nstream\nabcd\nendstream", "abcd", nkLengthWrong
    )
  for lineEnd in ["", "\n", "\r", "\r\n"]:
    streamIs("<<>>stream\nab" & lineEnd & "endstream", "ab", nkLengthMissing)
    streamIs("<<>>stream\n" & lineEnd & "endstream", "", nkLengthMissing)
  streamIs("<<>>stream\nab\n\nendstream", "ab\n", nkLengthMissing)

  # An object that is a reference to itself.
  streamIs("<</Length 5 0 R>>\nstream\nabcd\nendstream", "abcd", nkLengthMissing)
  streamIs("<</Length 4>>\nstream\nabcd", "abcd", nkStreamCut)

  # A length that an update freed is gone, even where its old place is still given.
  let old = streamFile("<</Length 2 0 R>>\nstream\nabcd\nendstream")
  let line = old.entry("2 0 obj").replace(" n", " f")
  var r = openPdf(update(old, "", "2 1\n" & line))
  doAssert r.load(PdfRef(num: 1)).streamData == "abcd"
  doAssert r.notes == @[PdfNote(what: nkLengthMissing, num: 1)]

block streamStarts:
  streamIs("<</Length 4>>\nstream\r\nabcd\nendstream", "abcd")
  streamIs("<</Length 4>>\nstream\n\rbcd\nendstream", "\rbcd")
  streamIs("<</Length 4>>\nstream\rabcd\rendstream", "abcd", nkStreamStart)
  streamIs("<</Length 4>>\nstreamabcd\nendstream", "abcd", nkStreamStart)
  streamIs("<<>>stream\rabcd\rendstream", "abcd", nkStreamStart, nkLengthMissing)
  streamIs("<<>>stream\rendstream", "", nkStreamStart, nkLengthMissing)

block endOfObject:
  let whole = fileOf("(one)")
  doAssert loadOnly(whole.replace("endobj", "      ")) == toPdf("one")
  var r = openPdf(whole.replace("endobj", "      "))
  discard r.load(PdfRef(num: 1))
  doAssert r.notes == @[PdfNote(what: nkEndobjMissing, num: 1)]
  streamIs("<</Length 1>>stream\nx\nendstream 5", "x", nkEndobjMissing)
  # `stream` belongs to a dictionary only.
  r = openPdf(fileOf("[1]\nstream\nx\nendstream"))
  doAssert r.load(PdfRef(num: 1)).kind == pkArray
  doAssert r.notes == @[PdfNote(what: nkEndobjMissing, num: 1)]

block entriesThatPointElsewhere:
  let body = Head & "1 0 obj\n(one)\nendobj\n2 0 obj\n(1 0 obj)\nendobj\n"
  proc pointing(offset: SomeInteger): string =
    closed(body, "1 1\n" & align($offset, 10, '0') & " 00000 n \n")

  doAssert loadOnly(pointing(Head.len)) == toPdf("one")
  let second = body.find("2 0 obj")
  let elsewhere = {
    second.int64: "expected PDF object 1 0, found 2 0",
    second.int64 + 1: "expected a PDF generation number",
    Head.len.int64 + 9: "expected a PDF object number",
    # Its own line in the table.
    int64(body.len + "xref\n1 1\n".len): "expected the keyword obj",
    9_999_999_999: "lies outside the file",
    high(int64): "lies outside the file",
    int64(closed(body, body.entry("1 0 obj")).len + 4): "expected",
  }
  for (offset, message) in elsewhere:
    # A scan finds the object. Where the file has none, the first error stays.
    var r = openPdf(pointing(offset))
    for pass in 1 .. 2:
      doAssert r.load(PdfRef(num: 1)) == toPdf("one")
    doAssert r.notes == @[PdfNote(what: nkRebuiltMisplaced)]
    damaged(pointing(offset).replace("1 0 obj\n(one)", "7 0 obj\n(one)"), message)
  damaged(
    fileOf("(one)").replace("1 0 obj", "1 1 obj"), "expected PDF object 1 0, found 1 1"
  )

block twoObjectsWithOneNumber:
  # The table decides, not the order in the file.
  let body = Head & "1 0 obj\n(first)\nendobj\n1 0 obj\n(second)\nendobj\n"
  let first = "1 1\n" & align($Head.len, 10, '0') & " 00000 n \n"
  doAssert loadOnly(closed(body, first)) == toPdf("first")
  doAssert loadOnly(closed(body, "1 1\n" & body.entry("1 0 obj"))) == toPdf("second")

block offsetsAfterJunk:
  let junk = "junk before the file\n"
  let pdf = junk & streamFile("<</Length 2 0 R>>stream\nabcd\nendstream")
  doAssert loadOnly(pdf).streamData == "abcd"
  # Errors count from the start of the data.
  damaged(junk & fileOf(")"), "unexpected PDF delimiter", junk.len + Head.len + 8)

block keptObjects:
  let text = repeat('x', 1000)
  let pdf =
    fileOf("(" & text & ")", "(" & text & ")", "<<>>stream\n" & text & "endstream")
  func cap(bytes: int): PdfLimits =
    PdfLimits(maxCachedBytes: bytes)

  template keptAfterAll(bytes: int): int =
    var r = openPdf(pdf, cap(bytes))
    for pass in 1 .. 2:
      for num in 1'i32 .. 3:
        let value = r.load(PdfRef(num: num))
        doAssert (if num == 3: value.streamData else: value.strVal) == text
        doAssert r.keptBytes <= bytes
    r.kept.len

  doAssert keptAfterAll(1_000_000) == 3
  doAssert keptAfterAll(0) == 0
  # Room for one string, the stream's dictionary and their cache slots.
  doAssert keptAfterAll(1800) == 2
  doAssert keptAfterAll(500) == 1

  # A caller's change stays with the caller.
  var r = openPdf(pdf)
  var value = r.load(PdfRef(num: 1))
  value.strVal[0] = 'y'
  # Without the file's bytes, only what was kept can answer.
  r.data = ""
  doAssert r.load(PdfRef(num: 1)).strVal == text

block namesWithZeroByte:
  # The object is kept whole, and a note says what is odd about it.
  const
    Page = "<</Type/Page/Tag/a#00b>>"
    Odd = "<</Size 9/Root 1 0 R/#00 5>>"
  let body = Head & "1 0 obj\n" & Page & "\nendobj\n"
  let entries = "0 2\n" & FreeHead & body.entry("1 0 obj")
  var r = openPdf(closed(body, entries))
  doAssert r.notes.len == 0
  var written = ""
  written.addPdf(r.load(PdfRef(num: 1)))
  doAssert written == Page
  doAssert r.notes == @[PdfNote(what: nkNulInName, num: 1)]

  # In a trailer, read by the table or found by the scan.
  let sound = closed(body, entries, Odd)
  doAssert openPdf(sound).notes == @[PdfNote(what: nkNulInName)]
  let scanned = openPdf(body & "trailer\n" & Odd & "\n")
  doAssert PdfNote(what: nkNulInName) in scanned.notes, $scanned.notes
  doAssert scanned.trailer["\0"] == toPdf(5)

block readerLimitsReachObjects:
  overLimit("maxStringBytes"):
    discard loadOnly(fileOf("(12345)"), 1, PdfLimits(maxStringBytes: 4))

func withEntryAt(pdf: string, place: int): string =
  ## Adds an update that changes no object and lists object 99 at `place`.
  let prev = pdf[pdf.rfind("startxref") + 9 .. ^1].splitWhitespace[0].parseInt
  let first = pdf.find("trailer", prev) + "trailer".len
  let trailer = pdf[first ..< pdf.find("startxref", first)].strip
  # The last of two equal keys counts.
  closed(
    pdf,
    "99 1\n" & align($place, 10, '0') & " 00000 n \n",
    trailer[0 ..< ^2] & "/Prev " & $prev & ">>",
  )

proc checkOneMoreEntry(pdf: string, isSound = true) =
  ## Loads every object while an entry of another one leads to each byte in turn.
  const last = 9'i32
  proc loadAll(r: var PdfReader): seq[PdfObject] =
    for num in 1 .. last:
      result.add r.load(PdfRef(num: num))

  var whole = openPdf(pdf)
  let values = whole.loadAll()
  doAssert (whole.notes.len == 0) == isSound, $whole.notes
  for place in 0 .. pdf.len:
    var r = openPdf(pdf.withEntryAt(place))
    doAssert r.loadAll() == values, "an object changed with an entry at " & $place
    doAssert r.notes == whole.notes, $place & ": " & $r.notes

block oneMoreEntryAtEveryByte:
  func streamOf(data: string, lineEnd = "\n", ending = "\nendstream"): string =
    "<</Length " & $data.len & ">>stream" & lineEnd & data & ending

  let seeds = openSeeds()
  var sound = @[seeds[0], seeds[2], linearized()]
  sound.add fileOf("(1 0 obj)", "[1 0 R % 3 0 obj\n]", "<</K(\n\n)>>", "\n \n5")
  sound.add fileOf(
    streamOf("a\nendstream\nendobj\n5 0 obj\n(b)\nendobj\n", "\r\n", "\r\nendstream"),
    streamOf("", ending = "endstream"),
    "<</Length 4 0 R>>\nstream\n6 0 obj\nendstream",
    "7",
    streamOf("  \r\n"),
  )
  sound.add sound[^1].replace("endstream\nendobj", "endstreamendobj ")
  for pdf in sound:
    checkOneMoreEntry(pdf)
  # A mended file keeps its objects and notes too, when every header in it is listed.
  checkOneMoreEntry(seeds[1], isSound = false)
  checkOneMoreEntry(
    fileOf(
      "<</Length 9>>stream\nabc\nendstream", "<<>>stream\rabc", "(three)", "",
      "<</Length 3>>stream \nabc\nendstream",
    ),
    isSound = false,
  )

block cutAtEveryByte:
  # Every object that is whole stays, and only a cut before the first one is refused.
  let one = fileOf("(one)", "<</Length 3>>stream\nabc\nendstream", "[1 0 R 2 0 R]")
  let changed = "1 0 obj\n(new)\nendobj\n"
  let two = update(one, changed, "1 1\n" & (one & changed).entry("1 0 obj"))
  let firstStart = Head.len + "1 0 obj".len
  let firstEnd = one.find("endobj")
  let secondEnd = one.find("endstream") + "endstream".len
  for size in 0 .. two.len:
    let cut = two[0 ..< size]
    checkOpen(cut)
    if size < firstStart:
      doAssertRaises PdfSyntaxError:
        discard openPdf(cut)
    else:
      var r = openPdf(cut)
      if size >= firstEnd:
        # Until the keyword of the update stands there, the file reads as before it.
        let isNew = size >= two.rfind("startxref") + "startxref".len
        doAssert r.load(PdfRef(num: 1)) == toPdf(if isNew: "new" else: "one"), $size
      if size >= secondEnd:
        doAssert r.load(PdfRef(num: 2)).streamData == "abc", $size
      # A file that was cut is not passed over in silence.
      let isWhole = size in [one.len - 1, one.len, two.len - 1, two.len]
      doAssert (r.notes.len == 0) == isWhole, $size

block cutLinearizedFile:
  # The table at the front is not taken for the file's newest without the end of the file.
  let whole = linearized()
  let last = whole.find("(one)\nendobj")
  for size in Head.len + "4 0 obj".len .. whole.rfind("startxref") + "startxref\n".len:
    let cut = whole[0 ..< size]
    checkOpen(cut)
    var r = openPdf(cut)
    doAssert r.notes[0] == PdfNote(what: nkRebuiltUnreadable), $size
    if size >= last + "(one)".len:
      doAssert r.load(PdfRef(num: 1)) == toPdf("one")
      let catalog = r.resolve(r.trailer["Root"])
      doAssert catalog.dictVal["Type"] == toPdf(PdfName("Catalog"))

block changedBytes:
  for seed in openSeeds() & linearized():
    checkOpen(seed)
    checkOpen(pointedAtLastTable(seed))
    var changed = seed
    for i, original in seed:
      for c in ['\0', '9', ' ', '(']:
        changed[i] = c
        checkOpen(changed)
      changed[i] = original

type Door = enum ## A way to ask the reader for an object.
  byLoad
  byLookUp
  byPeek

proc errorOf(r: var PdfReader, num: int32, door = byLoad): ref PdfError =
  ## The error that asking for an object raises, or nil.
  result = nil
  try:
    case door
    of byLoad:
      discard r.load(PdfRef(num: num))
    of byLookUp:
      discard r.lookUp(toPdf(PdfRef(num: num)))
    of byPeek:
      discard r.peek(toPdf(PdfRef(num: num)))
  except PdfError as error:
    result = error

func told(error: ref PdfError): string =
  ## The kind of an error, its words and its one field.
  result = "no error"
  if not error.isNil:
    result = $error.name & ": " & error.msg
    if error of PdfSyntaxError:
      result.add ", offset " & $(ref PdfSyntaxError)(error).offset
    elif error of PdfLimitError:
      result.add ", limit " & (ref PdfLimitError)(error).limit
    elif error of PdfUnsupportedError:
      result.add ", feature " & (ref PdfUnsupportedError)(error).feature

block unreadableObjectReadOnce:
  # Object 2 is damaged and 3 is beyond a limit. Each is read once: with its bytes mended
  # in the reader's copy of the file, only what was kept can still refuse it.
  const Mended = [("[(a)<<", "[(a)] "), ("(too long)", "(ok)      ")]
  var r =
    openPdf(fileOf(["<<>>", Mended[0][0], Mended[1][0]]), PdfLimits(maxStringBytes: 4))
  for i, (broken, sound) in Mended:
    let
      num = int32(i + 2)
      first = r.errorOf(num)
      at = r.data.find(broken)
    doAssert not first.isNil
    r.data[at ..< at + broken.len] = sound
    for _ in 0 ..< 1000:
      let again = r.errorOf(num)
      doAssert not again.isNil, "object " & $num & " was read again"
      doAssert again.told == first.told, again.told
  doAssert r.errorOf(2) of PdfSyntaxError and r.errorOf(3) of PdfLimitError
  # As null for `peek`, noted by their own numbers, and an error for `lookUp`.
  for num in [2'i32, 3]:
    let found = r.peek(toPdf(PdfRef(num: num)))
    doAssert found.value.kind == pkNull and found.id.num == num
  doAssert r.notes ==
    @[
      PdfNote(what: nkObjectUnreadable, num: 2),
      PdfNote(what: nkObjectUnreadable, num: 3),
    ]
  doAssertRaises(PdfLimitError):
    discard r.lookUp(toPdf(PdfRef(num: 3)))

block eachCallItsOwnError:
  # What the reader keeps of an error is its kind, its words and its one field. Every
  # call raises a new error with them, which its caller may change or hold.
  const Catalog = "<</Type/Catalog/Pages 2 0 R/X(too long)>>"
  let
    plain = fileOf([Catalog, "<</Kids[]/Count 0>>", "[(a)<<"])
    small = PdfLimits(maxStringBytes: 4)
    damagedAt = plain.find("[(a)<<") + "[(a)<<".len + 1
  var packed = ""
  for seed in openSeeds():
    if "/Type/ObjStm" in seed:
      packed = seed # Its objects 4 to 7 lie in an object stream.
  doAssert packed.len > 0
  for (pdf, limits, num, expected) in [
    (
      plain,
      small,
      3'i32,
      "PdfSyntaxError: expected a PDF dictionary name at byte " & $damagedAt &
        ", offset " & $damagedAt,
    ),
    (
      plain,
      small,
      1'i32,
      "PdfLimitError: PDF limit exceeded: maxStringBytes " &
        "(PdfLimits.maxStringBytes can be raised), limit maxStringBytes",
    ),
    (
      packed,
      PdfLimits(maxObjectStreamObjects: 1),
      5'i32,
      "PdfLimitError: PDF limit exceeded: maxObjectStreamObjects " &
        "(PdfLimits.maxObjectStreamObjects can be raised), limit maxObjectStreamObjects",
    ),
    (
      packed.replace("/Type/ObjStm", "/Filter/Foo "),
      PdfLimits(),
      5'i32,
      "PdfUnsupportedError: unsupported PDF feature: Foo as a filter, feature Foo",
    ),
  ]:
    var r = openPdf(pdf, limits)
    let held = r.errorOf(num)
    doAssert held.told == expected, held.told
    doAssert not r.kept.getOrDefault(num).error.isNil, "nothing is kept of " & expected
    let trace = held.getStackTrace
    # A caller that changes its error changes nobody else's.
    held.msg = "object " & $num & ": " & held.msg
    var later = @[r.errorOf(num), r.errorOf(num)]
    if not (held of PdfSyntaxError):
      # A damaged object is null for `lookUp`, and one beyond a limit for `peek` too.
      later.add r.errorOf(num, byLookUp)
    if held of PdfUnsupportedError:
      later.add r.errorOf(num, byPeek)
    for i, error in later:
      doAssert error.told == expected, error.told
      doAssert error != held, "a call raised the error that another caller holds"
      doAssert i == 0 or error != later[i - 1]
    # An error that the program holds keeps the stack trace of its own call.
    doAssert held.getStackTrace == trace, "a later call wrote into a held error"
    if pdf != plain:
      # An object stream is refused once for all of its objects: without the file, the
      # next of them is refused in the same words.
      r.data = ""
      doAssert r.errorOf(num + 1).told == expected, r.errorOf(num + 1).told

  # The catalog is beyond a limit. While its error is handled, whoever asks for it again
  # gets an error of their own: handled, it leaves the first one current, and then none.
  var r = openPdf(plain, small)
  let root = toPdf(PdfRef(num: 1))
  try:
    discard r.readPages
    doAssert false, "the catalog was read"
  except PdfLimitError as first:
    doAssertRaises(PdfLimitError):
      discard r.layers
    doAssert r.errorOf(1, byLookUp) of PdfLimitError
    doAssert r.peek(root).value.kind == pkNull # Catches the error itself.
    doAssert r.errorOf(3) of PdfSyntaxError
    doAssert getCurrentException() == first, "a handler lost the error it handles"
  doAssert getCurrentException().isNil, "an error stays current after its handlers"

block keptErrorsShareTheCache:
  # Each of many damaged objects leaves its error behind, within maxCachedBytes.
  const Count = 20_000
  var objects = @["<<>>"]
  for _ in 0 ..< Count:
    objects.add "<<"
  var r = openPdf(fileOf(objects), PdfLimits(maxCachedBytes: 1 shl 20))
  let before = getOccupiedMem()
  for num in 2 .. Count + 1:
    doAssertRaises(PdfSyntaxError):
      discard r.load(PdfRef(num: int32(num)))
  echo "errors kept in ", getOccupiedMem() - before, " bytes"
  doAssert getOccupiedMem() - before < 3 shl 19, "errors are kept without a limit"

block whatIsNoPdf:
  ## Seen to fail with the one message "no PDF header in the first 1024 bytes" for all.
  const
    Name = "openPdf takes a file's bytes, as from readFile(path), not its name"
    Empty = "the input is empty"
    Html = "this is an HTML page"
    Other = "in the first 1024 bytes"
  for (data, said) in [
    ("report.pdf", Name),
    ("/home/me/My Report.PDF", Name),
    ("", Empty),
    ("<!DOCTYPE html><title>Not found</title>", Html),
    ("\xEF\xBB\xBF\r\n <HTML><body></body></html>", Html),
    ("PK\x03\x04\x14\0", "this is a ZIP archive"),
    ("\x89PNG\r\n\x1A\n\0\0\0\x0DIHDR", "this is a PNG image"),
    ("report.pdf\n", Other),
    ("see\nreport.pdf", Other),
    ("report.txt", Other),
    (repeat('a', 1021) & ".pdf", Other),
  ]:
    try:
      discard openPdf(data)
      doAssert false, "opened: " & data
    except PdfSyntaxError as error:
      doAssert error.msg == "no PDF header: " & said & " at byte 0" or
        said == Other and error.msg == "no PDF header " & Other & " at byte 0",
        error.msg
      doAssert error.offset == 0

block limitsSayWhetherTheyCanBeRaised:
  ## Seen to fail with the bare "PDF limit exceeded: maxPages".
  for (name, said) in [
    ("maxPages", "PdfLimits.maxPages can be raised"),
    ("maxDepth", "PdfLimits.maxDepth can be raised; arrays and dictionaries stop at 64"),
    (
      "maxPoolLen",
      "PdfLimits.maxPoolLen, or the parameter of initDrawBuilder, can be raised",
    ),
    ("maxClipDepth", "a parameter of initDrawBuilder, which can be raised"),
    ("maxPixels", "a parameter of the call, which can be raised"),
    ("maxEntries", "a parameter of the call, which can be raised"),
    ("maxCalculatorWork", "fixed by the library"),
    ("MaxSymbolCodeLength", "fixed by the library"),
  ]:
    let error = limitError(name)
    doAssert error.msg == "PDF limit exceeded: " & name & " (" & said & ")", error.msg
    doAssert error.limit == name
