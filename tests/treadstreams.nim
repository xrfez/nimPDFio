## Without the object bound, a cut stream reads into its neighbour or table.
## The first-marker fallback truncates embedded text. Without the length check
## on a padded stream line, whitespace can be lost or included in the data.

import std/[assertions, strutils]
import nimPDFio/[objects, reader]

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
