## Runs alone: compares how the times of two sizes grow.
##
## A searched stream ends at the last endstream before the next object. The first
## endstream that endobj follows used to cut a quoted pair (quotedPair, fakeTwo). A file
## whose table was rebuilt does end it at the first one (wordsInARebuiltFile).
## removed keywordAt (streamdata.nim:99): endstreamSuffix failed with a longer keyword was read
## as endstream
## removed nextPlace (reader.nim:231): objectBound failed with cut stream consumed the next object
## Each guard was removed alone, and the case named for it failed. An entry of another
## object that lies into a stream used to cut it (entriesThatLie). Without the bound of a
## search, a cut stream reads into its neighbour or table (objectBound, tableBound,
## supersededObjectBound) and many of them take quadratic time (growth).
## Without the length check on a padded stream line, whitespace can be lost or included
## in the data. Without the empty-object check, endobj is an unexpected keyword.
## Without slot accounting, 25,000 integers overfill the cache. Removing either
## ownership hook permits copying a reader.

import std/[assertions, importutils, options, strutils, tables, times]
import nimPDFio/[limits, objects, reader]

privateAccess(PdfReader)
privateAccess(typeof(default(PdfReader).kept))

const
  Head = "%PDF-1.4\n"
  Free = "0000000000 65535 f \n"

func entry(offset: int): string =
  align($offset, 10, '0') & " 00000 n \n"

func closed(body, xref: string): string =
  body & "xref\n" & xref & "trailer\n<</Root 1 0 R>>\nstartxref\n" & $body.len &
    "\n%%EOF\n"

func pdfOf(bodies: openArray[string]): string =
  var body = Head
  var xref = "0 " & $(bodies.len + 1) & "\n" & Free
  for i, text in bodies:
    xref.add entry(body.len)
    body.add $(i + 1) & " 0 obj\n" & text
  result = closed(body, xref)

proc checkStream(pdf, expected, message: string, faults: openArray[PdfNoteKind]) =
  var r = openPdf(pdf)
  for pass in 1 .. 2:
    let stream = r.load(PdfRef(num: 1))
    doAssert stream.kind == pkStream
    doAssert stream.streamData == expected, message
    doAssert "Length" notin stream.streamDict
  var found: seq[PdfNote] = @[]
  for fault in faults:
    found.add PdfNote(what: fault, num: 1)
  doAssert r.notes == found, message & ": " & $r.notes

block objectBound:
  let pdf = pdfOf(
    [
      "<</Length 3>>\nstream\nabc\nendobj\n",
      "<</Length 3>>\nstream\nxyz\nendstream\nendobj\n",
    ]
  )
  checkStream(pdf, "abc", "cut stream consumed the next object", [nkStreamCut])
  var r = openPdf(pdf)
  doAssert r.load(PdfRef(num: 2)).streamData == "xyz"
  let distant =
    pdfOf(["<</Length 22>>\nstream\nabc\n", "42\nendobj\nendstream\nendobj\n"])
  checkStream(
    distant,
    "abc\n2 0 obj\n42\nendobj\n",
    "a length that leads to a later endstream was not believed",
    [],
  )
  checkStream(
    pdfOf(["<</Length 14>>\nstream\nabc\n", "42\nendobj\n"]),
    "abc\n",
    "a cut stream reached the endobj of the next object",
    [nkLengthWrong, nkStreamCut, nkEndobjMissing],
  )

block tableBound:
  let first = pdfOf(["<<>>\nstream\nabc\n"])
  let prev = first.find("\nxref\n") + 1
  let table = first.len
  let pdf =
    first & "xref\n0 1\n" & Free & "trailer\n<</Prev " & $prev &
    " /Root 1 0 R /Extra (endstream)>>\nstartxref\n" & $table & "\n%%EOF\n"
  checkStream(
    pdf,
    "abc\n",
    "cut stream consumed an older cross-reference table",
    [nkLengthMissing, nkStreamCut, nkEndobjMissing],
  )

block supersededObjectBound:
  let first = pdfOf(["<<>>\nstream\nabc\n", "42\nendobj\n"])
  let prev = first.find("\nxref\n") + 1
  let updated = first & "2 0 obj\n43\nendobj\n"
  let pdf = closed(updated, "2 1\n" & entry(first.len)).replace(
      "<</Root 1 0 R>>\nstartxref\n" & $updated.len,
      "<</Root 1 0 R /Prev " & $prev & ">>\nstartxref\n" & $updated.len,
    )
  checkStream(
    pdf,
    "abc\n",
    "cut stream consumed a superseded object",
    [nkLengthMissing, nkStreamCut, nkEndobjMissing],
  )

block embeddedMarkers:
  checkStream(
    pdfOf(["<<>>\nstream\nBT (endstream) Tj ET\nendstream\nendobj\n"]),
    "BT (endstream) Tj ET",
    "an embedded marker ended the stream",
    [nkLengthMissing],
  )
  checkStream(
    pdfOf(["<</Length 1>>\nstream\na endstream b\nendstream\nendobj\n"]),
    "a endstream b",
    "a wrong length selected an embedded marker",
    [nkLengthWrong],
  )
  checkStream(
    pdfOf(["<<>>\nstream\na endstream b\nendstream 5\n"]),
    "a endstream b",
    "fallback failed to use the last candidate",
    [nkLengthMissing, nkEndobjMissing],
  )
  checkStream(
    pdfOf(["<<>>\nstream\nabc\nendstream % comment\nendobj\nendstream 5\n"]),
    "abc\nendstream % comment\nendobj",
    "a stray endstream after the object was left out of the data",
    [nkLengthMissing, nkEndobjMissing],
  )
  checkStream(
    pdfOf(["<<>>\nstream\nabc\nendstreamSuffix\nendobj\n"]),
    "abc\nendstreamSuffix",
    "a longer keyword was read as endstream",
    [nkLengthMissing, nkStreamCut],
  )
  let contents = "a\nendstream\nendobj\nb"
  let exact =
    "<</Length " & $contents.len & ">>\nstream\n" & contents & "\nendstream\nendobj\n"
  checkStream(pdfOf([exact]), contents, "an exact length lost to binary data", [])

block paddedLine:
  checkStream(
    pdfOf(["<</Length 3>>\nstream  \r\nabc\nendstream\nendobj\n"]),
    "abc",
    "the declared length did not confirm the padded line",
    [nkStreamStart],
  )
  checkStream(
    pdfOf(["<<>>\nstream  \r\nabc\nendstream\nendobj\n"]),
    "  \r\nabc",
    "unconfirmed padding was dropped",
    [nkStreamStart, nkLengthMissing],
  )
  checkStream(
    pdfOf(["<</Length 2 0 R>>\nstream\t\nabc\nendobj\n", "3\nendobj\n"]),
    "abc",
    "a reference did not confirm the padded line of a cut stream",
    [nkStreamStart, nkStreamCut],
  )

block statedLength:
  # Only the bytes at the end of the data count, whatever follows them.
  checkStream(
    pdfOf(["<</Length 3>>\nstream\nabc\nendstreamendobj\n"]),
    "abc",
    "endobj directly after endstream hid it",
    [],
  )
  checkStream(
    pdfOf(["<</Length 3>>\nstream\nabc\nendstream", "5\nendobj\n"]),
    "abc",
    "a number directly after endstream hid it",
    [nkEndobjMissing],
  )
  let inside = "a\nendstream endobj\nb"
  checkStream(
    pdfOf(["<</Length " & $inside.len & ">>\nstream\n" & inside & "\nendstream\n"]),
    inside,
    "a right length without endobj lost to embedded markers",
    [nkEndobjMissing],
  )
  # Five bytes from the line end on would end at endstream as well.
  checkStream(
    pdfOf(["<</Length 5>>\nstream\r\nabcendstream\nendobj\n"]),
    "abc",
    "the line end after stream was read as data",
    [nkLengthWrong],
  )

block farEndobj:
  # What follows endstream is looked at for 256 bytes only.
  for (gap, faults) in [(248, @[]), (252, @[nkEndobjMissing])]:
    checkStream(
      pdfOf(["<</Length 3>>\nstream\nabc\nendstream" & repeat(' ', gap) & "endobj\n"]),
      "abc",
      "endobj after " & $gap & " blanks",
      faults,
    )

func withEntry(body: string, objects: openArray[int], extra: int): string =
  ## A file whose table lists the objects and one more entry, which leads to `extra`.
  var xref = "0 " & $(objects.len + 2) & "\n" & Free
  for at in objects:
    xref.add entry(at)
  closed(body, xref & entry(extra))

block entriesThatLie:
  let data = "0123456789abcdefghij"
  let right =
    Head & "1 0 obj\n<</Length 20>>\nstream\n" & data & "\nendstream\nendobj\n"
  for extra in [right.find("abc"), right.find("Length")]:
    checkStream(
      right.withEntry([Head.len], extra),
      data,
      "a right length lost to the entry of another object",
      [],
    )
  # A search is bounded by real headers only, and from the data on.
  let lost =
    Head & "1 0 obj\n<</Note(5 0 obj)>>\nstream\n" & data & "\nendstream\nendobj\n"
  for extra in [lost.find("abc"), lost.find("5 0 obj")]:
    checkStream(
      lost.withEntry([Head.len], extra),
      data,
      "a search ended where no object starts",
      [nkLengthMissing],
    )
  # An entry may lead to the blanks or the comment before a header.
  let next = "abc  %c\n2 0 obj\n(two)\nendobj\n"
  let cut = Head & "1 0 obj\n<<>>\nstream\n" & next
  for extra in [cut.find("  %c"), cut.find("%c")]:
    checkStream(
      cut.withEntry([Head.len], extra),
      "abc  %c\n",
      "a search ended before the next header",
      [nkLengthMissing, nkStreamCut, nkEndobjMissing],
    )

block entryBeforeItsObject:
  let body = Head & "\n1 0 obj\n(one)\nendobj\n"
  var r = openPdf(body.withEntry([Head.len], Head.len + 1))
  doAssert r.load(PdfRef(num: 1)) == toPdf("one"), "two entries on one object"
  doAssert r.notes.len == 0
  # The header must be complete within 256 bytes. Farther away, a scan finds it.
  for gap in [249, 250]:
    let far = Head & repeat(' ', gap) & "1 0 obj\n(one)\nendobj\n"
    r = openPdf(far.withEntry([Head.len], Head.len))
    doAssert r.load(PdfRef(num: 1)) == toPdf("one")
    doAssert (r.notes.len == 0) == (gap == 249)

func atOneGap(count: int): string =
  ## Entries of object 1 that all lead to one run of blanks as long as the table.
  var xref = ""
  for i in 1 .. count:
    xref.add "1 1\n" & entry(Head.len)
  closed(Head & repeat(' ', xref.len) & "1 0 obj\n1\nendobj\n", xref)

func withoutEnds(count: int, header = " 0 obj\n"): string =
  ## Streams with neither a length nor any closing keyword.
  var body = Head
  var xref = "1 " & $count & "\n"
  for num in 1 .. count:
    xref.add entry(body.len)
    body.add $num & header & "<<>>stream\nabc\n"
  closed(body, xref)

template seconds(body: untyped): float =
  ## The shortest of five runs.
  block:
    var best = Inf
    for run in 1 .. 5:
      let start = cpuTime()
      body
      best = min(best, cpuTime() - start)
    best

proc openOnly(pdf: string) =
  discard openPdf(pdf)

proc loadAll(pdf: string, count: int) =
  var r = openPdf(pdf)
  for num in 1'i32 .. int32(count):
    doAssert r.load(PdfRef(num: num)).streamData == "abc\n"

block growth:
  # Twice the input takes about twice the time. Quadratic work would take four times it.
  let few = atOneGap(8_000)
  let many = atOneGap(16_000)
  let opening = [seconds(openOnly(few)), seconds(openOnly(many))]
  doAssert opening[1] < 3 * opening[0], "opening grows too fast: " & $opening
  for header in [" 0 obj\n", " %\n0 obj"]:
    # Small sizes first, so that quadratic work is met before it takes minutes.
    for count in [2_500, 10_000]:
      let half = withoutEnds(count, header)
      let whole = withoutEnds(2 * count, header)
      let loading = [seconds(loadAll(half, count)), seconds(loadAll(whole, 2 * count))]
      doAssert loading[1] < 3 * loading[0], "searching grows too fast: " & $loading

block countedBlanks:
  # Seven bytes lead to endstream only when the blanks count as data.
  checkStream(
    pdfOf(["<</Length 7>>\nstream  \r\nabc\nendstream\nendobj\n"]),
    "  \r\nabc",
    "blanks that the length counts were dropped",
    [nkStreamStart],
  )

block emptyObject:
  var r = openPdf(pdfOf([" % empty\nendobj\n", "null\nendobj\n"]))
  for pass in 1 .. 2:
    doAssert r.load(PdfRef(num: 1)).kind == pkNull, "empty object did not load as null"
    doAssert r.load(PdfRef(num: 2)).kind == pkNull
  doAssert r.notes == @[PdfNote(what: nkEmptyObject, num: 1)], "wrong empty-object note"

block emptyLengthObject:
  var r =
    openPdf(pdfOf(["<</Length 2 0 R>>\nstream\nabc\nendstream\nendobj\n", "endobj\n"]))
  doAssert r.load(PdfRef(num: 1)).streamData == "abc"
  doAssert r.notes ==
    @[PdfNote(what: nkEmptyObject, num: 2), PdfNote(what: nkLengthMissing, num: 1)],
    "empty length object did not get its own note"

block cacheSlots:
  const cap = 1_000_000
  var bodies = newSeqOfCap[string](25_000)
  for n in 1 .. 25_000:
    bodies.add $n & "\nendobj\n"
  var r = openPdf(pdfOf(bodies), PdfLimits(maxCachedBytes: cap))
  for n in 1'i32 .. 25_000:
    doAssert r.load(PdfRef(num: n)) == toPdf(n), "cache changed an integer"
    let bytes = r.kept.data.len * sizeof(r.kept.data[0])
    doAssert bytes <= cap, "cache slots exceeded maxCachedBytes"
  doAssert r.keptBytes == r.kept.data.len * sizeof(r.kept.data[0]),
    "cache accounting disagreed with allocated slots"
  doAssert r.kept.len > 0, "cache stopped retaining small objects"

block cacheBelowOneTable:
  for cap in [1, low(int)]:
    var r = openPdf(pdfOf(["1\nendobj\n"]), PdfLimits(maxCachedBytes: cap))
    doAssert r.load(PdfRef(num: 1)) == toPdf(1)
    doAssert r.kept.data.len == 0, "cache allocated slots below their minimum budget"

static:
  doAssert not compiles(
    block:
      var a, b: PdfReader
      `=copy`(b, a)
  ), "PdfReader allows a copy"
  doAssert not compiles(
    block:
      var a: PdfReader
      discard `=dup`(a)
  ), "PdfReader allows duplication"

func borrowed(r: PdfReader): seq[PdfNote] =
  r.notes

block movedReader:
  var source = openPdf(pdfOf(["42\nendobj\n"]))
  var target = openPdf(pdfOf(["1\nendobj\n"]))
  discard source.load(PdfRef(num: 1))
  discard target.load(PdfRef(num: 1))
  doAssert borrowed(source).len == 0
  target = move(source)
  doAssert target.load(PdfRef(num: 1)) == toPdf(42), "moving lost the reader's data"
  doAssert borrowed(target).len == 0

func offBy(pdf: string): string =
  ## Moves `startxref` three bytes past the table, so the file is rebuilt.
  let mark = pdf.rfind("startxref\n")
  doAssert mark >= 0, "no startxref"
  let digits = mark + "startxref\n".len
  let line = pdf.find('\n', digits)
  result = pdf[0 ..< digits] & $(parseInt(pdf[digits ..< line]) + 3) & pdf[line .. ^1]

const
  Quote = "BT (endstream\nendobj\n2 0 obj\n(fake two)\nendobj\n) Tj ET"
  EmbeddedPdf =
    Head & "1 0 obj\n(inner)\nendobj\n8 0 obj\n<</Length 1>>\nstream\nx\n" &
    "endstream\nendobj\n9 0 obj\n(inner)\nendobj\ntrailer\n<</Root 9 0 R>>\n%%EOF\n"

proc checkSearched(pdf, expected, message: string, faults: openArray[PdfNoteKind]) =
  ## The same data on a sound table and when `startxref` is three bytes off.
  for rebuilt in [false, true]:
    let text =
      if rebuilt:
        offBy(pdf)
      else:
        pdf
    var r = openPdf(text)
    let stream = r.load(PdfRef(num: 1))
    let where = if rebuilt: " rebuilt" else: ""
    doAssert stream.kind == pkStream, message & where
    doAssert stream.streamData == expected,
      message & where & ": " & stream.streamData.escape
    var found: seq[PdfNote] = @[]
    if rebuilt:
      found.add PdfNote(what: nkRebuiltUnreadable)
    for fault in faults:
      found.add PdfNote(what: fault, num: 1)
    doAssert r.notes == found, message & where & ": " & $r.notes

proc streamOf(data: string, length = ""): string =
  let dict =
    if length.len > 0:
      "<</Length " & length & ">>"
    else:
      "<<>>"
  dict & "\nstream\n" & data & "\nendstream\nendobj\n"

block quotedPair:
  let body = streamOf(Quote)
  checkStream(
    pdfOf([body]), Quote, "a quoted endstream ended the stream", [nkLengthMissing]
  )
  checkStream(
    pdfOf([streamOf(Quote, "5")]),
    Quote,
    "a short length kept the first quoted endstream",
    [nkLengthWrong],
  )
  checkSearched(
    pdfOf([streamOf(Quote, $Quote.len)]),
    Quote,
    "a right length lost the quoted stream",
    [],
  )
  checkStream(
    pdfOf(["<<>>\nstream\n" & Quote & "\nendstream\n"]),
    Quote,
    "a quoted pair hid the missing endobj",
    [nkLengthMissing, nkEndobjMissing],
  )
  checkSearched(
    pdfOf([streamOf("abc\nnotendstream\nendobj\nxyz")]),
    "abc\nnotendstream\nendobj\nxyz",
    "notendstream ended the stream",
    [nkLengthMissing],
  )
  checkSearched(
    pdfOf(["<<>>\nstream\nabc\nendstream\nendobj\n endstream\n"]),
    "abc\nendstream\nendobj\n ",
    "a blank before the last endstream was ignored",
    [nkLengthMissing, nkEndobjMissing],
  )

block embeddedPdf:
  checkStream(
    pdfOf([streamOf(EmbeddedPdf)]),
    EmbeddedPdf,
    "an embedded PDF without a length was cut",
    [nkLengthMissing],
  )
  checkStream(
    pdfOf([streamOf(EmbeddedPdf, "9999")]),
    EmbeddedPdf,
    "an embedded PDF with a wrong length was cut",
    [nkLengthWrong],
  )
  checkSearched(
    pdfOf([streamOf(EmbeddedPdf, $EmbeddedPdf.len)]),
    EmbeddedPdf,
    "an embedded PDF with its length was cut",
    [],
  )
  let led = "xxxxx" & EmbeddedPdf
  var r = openPdf(pdfOf([streamOf(led)]))
  doAssert r.load(PdfRef(num: 1)).streamData == led,
    "leading bytes did not keep the embedded file"

block fakeTwo:
  var r = openPdf(pdfOf(["1\nendobj\n", "(two)\nendobj\n", streamOf(Quote)]))
  doAssert r.load(PdfRef(num: 2)) == toPdf("two"), "object 2 was the quoted one"
  doAssert r.load(PdfRef(num: 3)).streamData == Quote, "quoted stream was cut"

block wordsInARebuiltFile:
  # Read wrongly, as docs/guide/reading.md says: without a usable length, the stream ends at the
  # word in its data, and the header after that counts as an object.
  for (length, data, two, fault) in [
    ("", "BT (", "fake two", some(nkLengthMissing)),
    ("5", "BT (", "fake two", some(nkLengthWrong)),
    ($Quote.len, Quote, "two", none(PdfNoteKind)),
  ]:
    let pdf = pdfOf(["1\nendobj\n", "(two)\nendobj\n", streamOf(Quote, length)])
    var r = openPdf(offBy(pdf))
    doAssert r.load(PdfRef(num: 2)) == toPdf(two), "length " & length
    let found = r.load(PdfRef(num: 3)).streamData
    doAssert found == data, "length " & length & ": " & found.escape
    var notes = @[PdfNote(what: nkRebuiltUnreadable)]
    if fault.isSome:
      notes.add PdfNote(what: fault.get, num: 3)
    doAssert r.notes == notes, $r.notes
