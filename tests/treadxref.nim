## Tables are read as written: where the file says they are, numbered as they say, with
## offsets from the header. Each guard was removed alone, and its case failed:
## the 16 bytes allowed before `xref` (tableAfterAGap), the end at `/Prev 0`
## (prevZeroEndsTheChain), the choice of the last `startxref` (cutAfterStartxref).
## A file that needs its objects to say where things lie is refused by `readXref`. `openPdf`
## and `load` then find the objects by a scan over the whole file. Without that scan every
## `rebuilt` and `corrected` case failed with the error it names.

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
  doAssert r.notes.len == 0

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

proc checkObjects(r: var PdfReader, texts: openArray[string]) =
  ## The objects from 1 on are these strings, and there is no further one.
  for i, text in texts:
    doAssert r.load(PdfRef(num: int32(i + 1))) == toPdf(text), text

template rebuilt(pdf: string, message: string, texts: openArray[string]) =
  ## Reading the tables must fail with a syntax error that says this, and opening must
  ## find these objects without them.
  block:
    try:
      discard readXref(pdf)
      doAssert false, "read, expected: " & message
    except PdfSyntaxError as error:
      doAssert message in error.msg, error.msg
    var r = openPdf(pdf)
    r.checkObjects(texts)
    doAssert r.load(PdfRef(num: int32(texts.len + 1))).kind == pkNull
    doAssert r.notes == @[PdfNote(what: nkRebuiltUnreadable)]

template corrected(
    pdf: string, first: int32, texts: openArray[string], missing: varargs[int32]
) =
  ## Opening must work without a note. Loading the object `first` has the file scanned,
  ## which finds these objects and not the missing ones.
  block:
    var r = openPdf(pdf)
    doAssert r.notes.len == 0
    try:
      discard r.load(PdfRef(num: first))
    except PdfSyntaxError:
      doAssert first in missing
    doAssert r.notes == @[PdfNote(what: nkRebuiltMisplaced)]
    r.checkObjects(texts)
    for num in missing:
      for pass in 1 .. 2:
        doAssertRaises PdfSyntaxError:
          discard r.load(PdfRef(num: num))
    doAssert r.notes.len == 1

block tableFromOne:
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  let pdf = closed(body, "1 2\n" & FreeHead & body.entry("1 0 obj"), "<</Size 2>>")
  corrected(pdf, 2, ["one"], 2)

block tableFromOneWithALyingEntry:
  let body = Head & "1 0 obj\n(one)\nendobj\n2 0 obj\n(two)\nendobj\n"
  let pdf = closed(
    body,
    "1 4\n" & FreeHead & body.entry("1 0 obj") & body.entry("2 0 obj") &
      body.entry("1 0 obj"),
    "<</Size 4>>",
  )
  for first in 2'i32 .. 4:
    corrected(pdf, first, ["one", "two"], 3, 4)

block offsetsCountFromTheFirstByte:
  let junk = "   "
  let body = junk & Head & "1 0 obj\n(one)\nendobj\n"
  let pdf = closed(body, "1 1\n" & body.entry("1 0 obj"), "<</Size 2>>")
  rebuilt(pdf, "expected a cross-reference table", ["one"])
  # The table can also be found where only its entries are wrong.
  corrected(pdf.startingAt(body.len - junk.len), 1, ["one"])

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
  rebuilt(
    apart.startingAt(table + 40 - 17), "expected a cross-reference table", ["one"]
  )

block startxrefALittleOff:
  let pdf = plainFile()
  for shift in [2, 17]:
    rebuilt(pdf.startingAt(pdf.tableOf + shift), "expected", ["one"])

block startxrefOnALongName:
  # A limit, not the syntax, stops the search for a table here.
  let pdf =
    plainFile() & "/" & repeat('n', 2000) & "\nstartxref\n" & $plainFile().len &
    "\n%%EOF\n"
  try:
    discard readXref(pdf)
    doAssert false, "read a table at a name"
  except PdfLimitError as error:
    doAssert error.limit == "maxNameBytes"
  var r = openPdf(pdf)
  r.checkObjects(["one"])
  doAssert r.notes == @[PdfNote(what: nkRebuiltTooLarge)]

block startxrefBetweenTwoKeywords:
  let body = Head & "1 0 obj\n(one)\nendobj\n"
  let pdf = closed(body, "xref\n1 1\n" & body.entry("1 0 obj"), "<</Size 2>>")
  rebuilt(pdf.startingAt(body.len + 8), "expected a cross-reference table", ["one"])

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
  # The cut left object 2 of the update whole.
  let whole = updated()
  let mark = whole.rfind("startxref")
  rebuilt(
    whole[0 ..< mark + "startxref".len], "expected the offset", ["one", "new two"]
  )
  # Cut before the keyword, the file ends as it did before the update.
  var r = openPdf(whole[0 ..< mark])
  doAssert r.load(PdfRef(num: 2)) == toPdf("two")
  doAssert r.notes == @[PdfNote(what: nkFileEnd)]

block lastStartxrefLeadsNowhere:
  rebuilt(
    withObjects("(one)", "(two)") & "startxref\n99999\n%%EOF\n",
    "lies outside the file",
    ["one", "two"],
  )

block prevALittleOff:
  let whole = updated()
  let prev = withObjects("(one)", "(two)").tableOf
  rebuilt(
    whole.replace("/Prev " & $prev, "/Prev " & $(prev + 2)),
    "expected a cross-reference table",
    ["one", "new two"],
  )
