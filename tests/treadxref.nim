## The shift used to follow a free generation-65535 entry and ignore object headers.
## Removing the agreement check (xref.nim, headersConfirmShift) renumbers an update that
## frees object 1 and rewrites object 2, so object 2 keeps its old value.
## Offsets used to count only from the header, so three leading bytes made a byte-0 table
## unreadable. Removing the byte-0 origin (placeOf from 0) leaves that file unreadable.
## A startxref two bytes late was refused: removing the nearby-marker search does that
## again, and removing its uniqueness check accepts two `xref` keywords 8 bytes apart.
## /Prev 0 was followed to the header. A startxref cut off hid the revision before it;
## removing the older-startxref fallback does that again.

import std/[assertions, strutils]
import nimPDFio/[limits, objects, reader, xref]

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

block offsetsCountFromTheFirstByte:
  # Three leading spaces, offsets from byte 0. Counting from the header lands inside xref.
  let junk = "   "
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  let objAt = junk.len + body.find("1 0 obj")
  let xrefAt = junk.len + body.len
  let pdf =
    junk & body & "xref\n1 1\n" & align($objAt, 10, '0') &
    " 00000 n \ntrailer\n<</Size 2>>\n" & "startxref\n" & $xrefAt & "\n%%EOF\n"
  doAssert readXref(pdf).base == 0
  var r = openPdf(pdf)
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert r.notes == @[PdfNote(what: nkOffsetBase)]

block bytesBeforeTheHeaderStillCountFromIt:
  let junk = "   "
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  let pdf = junk & closed(body, "1 1\n" & body.entry("1 0 obj"), "<</Size 2>>")
  let table = readXref(pdf)
  doAssert table.base == junk.len
  doAssert table.notes.len == 0
  var r = openPdf(pdf)
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert r.notes.len == 0

block startxrefTwoBytesLate:
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  let pdf = closed(body, "1 1\n" & body.entry("1 0 obj"), "<</Size 2>>")
  let late = pdf.replace(
    "startxref\n" & $body.len & "\n", "startxref\n" & $(body.len + 2) & "\n"
  )
  var r = openPdf(late)
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert r.notes == @[PdfNote(what: nkTableNear)]

block startxrefOneByteEarlyInWhitespace:
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  let pdf = closed(body, "1 1\n" & body.entry("1 0 obj"), "<</Size 2>>")
  let early = pdf.replace(
    "startxref\n" & $body.len & "\n", "startxref\n" & $(body.len - 1) & "\n"
  )
  var r = openPdf(early)
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert r.notes.len == 0

block startxrefSeventeenBytesOff:
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  let pdf = closed(body, "1 1\n" & body.entry("1 0 obj"), "<</Size 2>>")
  let far = pdf.replace(
    "startxref\n" & $body.len & "\n", "startxref\n" & $(body.len + 17) & "\n"
  )
  doAssertRaises PdfSyntaxError:
    discard openPdf(far)

block twoTableStartsWithinSixteenBytes:
  # Pointing between two `xref` keywords is not mended.
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  let hinted = body.len + 8
  let pdf =
    body & "xref\nxref\n1 1\n" & body.entry("1 0 obj") &
    "trailer\n<</Size 2>>\nstartxref\n" & $hinted & "\n%%EOF\n"
  doAssertRaises PdfSyntaxError:
    discard openPdf(pdf)

block preambleAndStartxrefALittleOff:
  let junk = "   "
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  let objAt = junk.len + body.find("1 0 obj")
  let xrefAt = junk.len + body.len
  let pdf =
    junk & body & "xref\n1 1\n" & align($objAt, 10, '0') &
    " 00000 n \ntrailer\n<</Size 2>>\n" & "startxref\n" & $(xrefAt + 2) & "\n%%EOF\n"
  var r = openPdf(pdf)
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert PdfNote(what: nkOffsetBase) in r.notes
  doAssert PdfNote(what: nkTableNear) in r.notes

block prevZeroEndsTheChain:
  let one = withObjects("(one)", "(two)")
  let pdf = closed(one, "2 1\n" & one.entry("2 0 obj"), "<</Size 3/Prev 0>>")
  var r = openPdf(pdf)
  doAssert r.load(PdfRef(num: 2)) == toPdf("two")
  doAssert r.load(PdfRef(num: 1)).kind == pkNull
  doAssert r.notes == @[PdfNote(what: nkPrevZero)]

block cutAfterStartxref:
  let one = withObjects("(one)", "(two)")
  let changed = "2 0 obj\n(new two)\nendobj\n"
  let body = one & changed
  let prev = one.rfind("\nxref\n") + 1
  let whole =
    closed(body, "2 1\n" & body.entry("2 0 obj"), "<</Size 3/Prev " & $prev & ">>")
  let cut = whole[0 ..< whole.rfind("startxref") + "startxref".len]
  var r = openPdf(cut)
  doAssert r.load(PdfRef(num: 2)) == toPdf("two")
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert PdfNote(what: nkFileEnd) in r.notes

block lastStartxrefLeadsNowhere:
  let one = withObjects("(one)", "(two)")
  var r = openPdf(one & "startxref\n99999\n%%EOF\n")
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert r.load(PdfRef(num: 2)) == toPdf("two")
  doAssert PdfNote(what: nkFileEnd) in r.notes

block severalUpdatesCutAfterStartxref:
  let one = withObjects("(one)", "(old)")
  let changed = "2 0 obj\n(mid)\nendobj\n"
  let body = one & changed
  let prev = one.rfind("\nxref\n") + 1
  let two =
    closed(body, "2 1\n" & body.entry("2 0 obj"), "<</Size 3/Prev " & $prev & ">>")
  let again = "2 0 obj\n(new)\nendobj\n"
  let body3 = two & again
  let prev2 = two.rfind("\nxref\n") + 1
  let three =
    closed(body3, "2 1\n" & body3.entry("2 0 obj"), "<</Size 3/Prev " & $prev2 & ">>")
  let cut = three[0 ..< three.rfind("startxref") + "startxref".len]
  var r = openPdf(cut)
  doAssert r.load(PdfRef(num: 2)) == toPdf("mid")
  doAssert PdfNote(what: nkFileEnd) in r.notes

block olderStartxrefOutsideTheWindow:
  let one = withObjects("(one)", "(two)")
  let cut = one & repeat('x', 2048) & "startxref"
  doAssertRaises PdfSyntaxError:
    discard openPdf(cut)
