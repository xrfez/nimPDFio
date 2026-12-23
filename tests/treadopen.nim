## Before the modules existed, importing them failed. Each guard was removed alone, and the
## case named for it failed.

import std/[assertions, strutils]
import nimPDFio/[limits, objects, xref]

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
  let shifted = closed(body, "1 2\n" & FreeHead & body.entry("1 0 obj"))
  doAssert readXref(shifted).entryOf(1).offset == Head.len
  doAssert notesOf(shifted) == @[PdfNote(what: nkTableStart)]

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
  unsupported(encrypted, "encryption")
  unsupported(update(encrypted, "", "0 0\n"), "encryption")
  unsupported(closed(body, table, "<</XRefStm 9>>"), "hybrid cross-reference table")
  doAssert readXref(closed(body, table, "<</Encrypt null/XRefStm null>>"))
    .entryOf(1).inUse

  let stream = "2 0 obj\n<</Type/XRef/Size 3/W[1 2 1]/Length 0>>\nstream\n\nendstream\n"
  let tail = "startxref\n" & $body.len & "\n%%EOF\n"
  unsupported(body & stream & tail, "cross-reference stream")
  # Another object at the same place is damage, not a feature.
  for kind in ["/Type/Page", "/Type(XRef)", ""]:
    syntaxError(
      body & stream.replace("/Type/XRef", kind) & tail,
      "expected a cross-reference table",
    )
  syntaxError(body & stream.replace(" obj", " job") & tail, "expected the keyword obj")
  unsupported(
    closed(body & stream, table, "<</Prev " & $body.len & ">>"),
    "cross-reference stream",
  )
