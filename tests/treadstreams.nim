## Without the object bound, a cut stream reads into its neighbour or table.
## The first-marker fallback truncates embedded text. Without the length check
## on a padded stream line, whitespace can be lost or included in the data.
## Without the empty-object check, endobj is an unexpected keyword.
## Without slot accounting, 25,000 integers overfill the cache. Removing either
## ownership hook permits copying a reader.

import std/[assertions, importutils, strutils, tables]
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
    "abc\n",
    "the declared length crossed the object bound",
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
    "abc",
    "an unpaired marker displaced a marker followed by endobj",
    [nkLengthMissing],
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
