## The shift used to follow a free generation-65535 entry and ignore object headers.
## Removing the agreement check (xref.nim, headersConfirmShift) renumbers an update that
## frees object 1 and rewrites object 2, so object 2 keeps its old value.

import std/[assertions, strutils]
import nimPDFio/[objects, reader, xref]

const
  Head = "%PDF-1.4\n"
  FreeHead = "0000000000 65535 f \n"

func entry(pdf, mark: string): string =
  align($pdf.rfind(mark), 10, '0') & " 00000 n \n"

func closed(body, table, trailer: string): string =
  body & "xref\n" & table & "trailer\n" & trailer & "\nstartxref\n" & $body.len &
    "\n%%EOF\n"

func withObjects(one, two: string): string =
  let body = Head & "1 0 obj\n" & one & "\nendobj\n2 0 obj\n" & two & "\nendobj\n"
  closed(
    body,
    "0 3\n" & FreeHead & body.entry("1 0 obj") & body.entry("2 0 obj"),
    "<</Size 3>>",
  )

block updateFreesOneAndRewritesTwo:
  # The update starts at 1 with the free-list head, then a new object 2. The headers
  # name 2, so the numbers stay.
  let one = withObjects("(one)", "(old two)")
  let changed = "2 0 obj\n(new two)\nendobj\n"
  let body = one & changed
  let prev = one.rfind("\nxref\n") + 1
  let pdf = closed(
    body, "1 2\n" & FreeHead & body.entry("2 0 obj"), "<</Size 3/Prev " & $prev & ">>"
  )
  var r = openPdf(pdf)
  doAssert r.load(PdfRef(num: 2)) == toPdf("new two")
  doAssert r.load(PdfRef(num: 1)).kind == pkNull
  doAssert PdfNote(what: nkTableStart) notin r.notes

block freeListHeadWithoutAHeader:
  # No live header confirms a shift, so object 1 stays freed.
  let one = withObjects("(one)", "(two)")
  let prev = one.rfind("\nxref\n") + 1
  let pdf = closed(one, "1 1\n" & FreeHead, "<</Size 3/Prev " & $prev & ">>")
  var r = openPdf(pdf)
  doAssert r.load(PdfRef(num: 1)).kind == pkNull
  doAssert r.load(PdfRef(num: 2)) == toPdf("two")
  doAssert r.notes.len == 0

block tableFromOneWhenHeadersAgree:
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  let pdf = closed(body, "1 2\n" & FreeHead & body.entry("1 0 obj"), "<</Size 2>>")
  var r = openPdf(pdf)
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert r.notes == @[PdfNote(what: nkTableStart)]
