## Tables are read as written: where the file says they are, numbered as they say, with
## offsets from the header. Each guard was removed alone, and its case failed:
## the 16 bytes allowed before `xref` (tableAfterAGap), the end at `/Prev 0`
## (prevZeroEndsTheChain), the choice of the last `startxref` (cutAfterStartxref).
## A file that needs its objects to say where things lie is refused. Such files stay here
## as cases that expect the error. The comment `Rebuilt:` in each says what a scan over
## the whole file has to give for it, so that no such file is ever read as something else.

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

func plainFile(): string =
  ## One object, whose table lies at `tableOf`.
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  closed(body, "1 1\n" & body.entry("1 0 obj"), "<</Size 2>>")

func tableOf(pdf: string): int =
  pdf.rfind("\nxref\n") + 1

func startingAt(pdf: string, start: int): string =
  ## `pdf` with another offset after its last `startxref`.
  pdf[0 ..< pdf.rfind("startxref")] & "startxref\n" & $start & "\n%%EOF\n"

template refused(pdf: string, message: string) =
  ## Opening must fail with a syntax error that says this.
  block:
    try:
      discard openPdf(pdf)
      doAssert false, "opened, expected: " & message
    except PdfSyntaxError as error:
      doAssert message in error.msg, error.msg

template misplaced(pdf: string, wanted: int32) =
  ## Opening must work, and loading the object must fail rather than give another one.
  block:
    var r = openPdf(pdf)
    doAssertRaises PdfSyntaxError:
      discard r.load(PdfRef(num: wanted))
    doAssert r.notes.len == 0

block tableFromOne:
  # Rebuilt: object 1 is (one), and there is no object 2.
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  let pdf = closed(body, "1 2\n" & FreeHead & body.entry("1 0 obj"), "<</Size 2>>")
  misplaced(pdf, 2)

block tableFromOneWithALyingEntry:
  # Rebuilt: objects 1 and 2 are (one) and (two), and there is no object 3 or 4.
  let body = Head & "1 0 obj\n(one)\nendobj\n2 0 obj\n(two)\nendobj\n"
  let pdf = closed(
    body,
    "1 4\n" & FreeHead & body.entry("1 0 obj") & body.entry("2 0 obj") &
      body.entry("1 0 obj"),
    "<</Size 4>>",
  )
  for num in 2'i32 .. 4:
    misplaced(pdf, num)

block offsetsCountFromTheFirstByte:
  # Rebuilt: object 1 is (one).
  let junk = "   "
  let body = junk & Head & "1 0 obj\n(one)\nendobj\n"
  refused(
    closed(body, "1 1\n" & body.entry("1 0 obj"), "<</Size 2>>"),
    "expected a cross-reference table",
  )
  # Even where the table is found, no object is taken from another place.
  misplaced(
    closed(body, "1 1\n" & body.entry("1 0 obj"), "<</Size 2>>").startingAt(
      body.len - junk.len
    ),
    1,
  )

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

block tableAfterAGap:
  let pdf = plainFile()
  let table = pdf.tableOf
  # The byte before `xref` ends the line above it.
  doAssert readXref(pdf.startingAt(table - 1)).entryOf(1).inUse
  let gap = repeat(' ', 40)
  let apart = pdf[0 ..< table] & gap & pdf[table .. ^1]
  doAssert readXref(apart.startingAt(table + 40 - 16)).entryOf(1).inUse
  doAssert readXref(apart.startingAt(table + 40 - 16)).notes.len == 0
  refused(apart.startingAt(table + 40 - 17), "expected a cross-reference table")

block startxrefALittleOff:
  # Rebuilt: object 1 is (one).
  let pdf = plainFile()
  for shift in [2, 17]:
    refused(pdf.startingAt(pdf.tableOf + shift), "expected")

block startxrefOnALongName:
  # Rebuilt: object 1 is (one), although a limit stops the search for a table here.
  let pdf = plainFile() & "/" & repeat('n', 2000) & "\n"
  try:
    discard openPdf(pdf & "startxref\n" & $plainFile().len & "\n%%EOF\n")
    doAssert false, "opened at a name"
  except PdfLimitError as error:
    doAssert error.limit == "maxNameBytes"

block startxrefBetweenTwoKeywords:
  # Rebuilt: object 1 is (one).
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  let pdf = closed(body, "xref\n1 1\n" & body.entry("1 0 obj"), "<</Size 2>>")
  refused(pdf.startingAt(body.len + 8), "expected a cross-reference table")

block prevZeroEndsTheChain:
  let one = withObjects("(one)", "(two)")
  let pdf = closed(one, "2 1\n" & one.entry("2 0 obj"), "<</Size 3/Prev 0>>")
  var r = openPdf(pdf)
  doAssert r.load(PdfRef(num: 2)) == toPdf("two")
  doAssert r.load(PdfRef(num: 1)).kind == pkNull
  doAssert r.notes == @[PdfNote(what: nkPrevZero)]

func updated(): string =
  ## Object 2 is (two) and then, after an update, (new two).
  let one = withObjects("(one)", "(two)")
  let body = one & "2 0 obj\n(new two)\nendobj\n"
  closed(body, "2 1\n" & body.entry("2 0 obj"), "<</Size 3/Prev " & $one.tableOf & ">>")

block cutAfterStartxref:
  # Rebuilt: object 1 is (one) and object 2 is (new two), which the cut left whole.
  let whole = updated()
  let mark = whole.rfind("startxref")
  refused(whole[0 ..< mark + "startxref".len], "expected the offset")
  # Cut before the keyword, the file ends as it did before the update.
  var r = openPdf(whole[0 ..< mark])
  doAssert r.load(PdfRef(num: 2)) == toPdf("two")
  doAssert r.notes == @[PdfNote(what: nkFileEnd)]

block lastStartxrefLeadsNowhere:
  # Rebuilt: objects 1 and 2 are (one) and (two).
  refused(
    withObjects("(one)", "(two)") & "startxref\n99999\n%%EOF\n", "lies outside the file"
  )

block prevALittleOff:
  # Rebuilt: object 1 is (one) and object 2 is (new two).
  let whole = updated()
  let prev = withObjects("(one)", "(two)").tableOf
  refused(
    whole.replace("/Prev " & $prev, "/Prev " & $(prev + 2)),
    "expected a cross-reference table",
  )
