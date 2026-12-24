## Before the module existed, importing it failed. The rows of dates first failed in
## `parsePdfDate`. Each guard was removed alone, and the case named beside it failed.
##
## - /Info or an entry written as null counts as absent: infoAbsent, entriesOfOtherKinds
## - the note on an /Info that is no dictionary: infoOfOtherKinds
## - the note on an entry that is no string, and on unreadable bytes: entriesOfOtherKinds,
##   textsOfEveryEncoding
## - the note on a date that is none, and an empty one counts as absent: datesThatAreNone,
##   emptyTexts
## - an object beyond a limit counts as null: entryBeyondLimit
## - a file without a catalog gives the rest: noCatalog
## - a catalog beyond a limit is named by the object /Root refers to, not 0: noCatalog
## - the catalog is read before /Info: tableWithWrongNumbers
## - a header or /Version that is no version, and both notes: versions
## - the higher version counts: versions
## - a file without a header has no version there: headerElsewhere
## - leading blanks, ISO dates, years written as 19 and 100, and year 0: dates,
##   datesThatAreNone

import std/[assertions, options, strutils]
import nimPDFio
from nimPDFio/textstring import PdfDate
import ./fuzz/fdocpages

const
  NoPages = "<</Type/Pages/Kids[]/Count 0>>"
  Catalog = "<</Type/Catalog/Pages 2 0 R>>"
  Keys = ["Title", "Author", "Subject", "Keywords", "Creator", "Producer"]

func note(what: PdfNoteKind, num = 0'i32): PdfNote =
  PdfNote(what: what, num: num)

func hex(bytes: string): string =
  "<" & bytes.toHex & ">"

func fileWith(info: string, objects: varargs[string]): string =
  ## `info` is what the trailer says of /Info. The first of `objects` is number 3.
  fileOf(@[Catalog, NoPages] & @objects, "<</Root 1 0 R" & info & ">>")

func catalogWith(entries: string, objects: varargs[string]): string =
  ## The first of `objects` is number 3.
  fileOf(@["<</Type/Catalog/Pages 2 0 R" & entries & ">>", NoPages] & @objects)

proc read(
    pdf: string, notes: openArray[PdfNote] = [], limits = PdfLimits()
): DocumentInfo =
  ## What a file says that must give exactly these notes.
  var r = openPdf(pdf, limits)
  result = r.documentInfo
  doAssert r.notes == @notes, $r.notes

func texts(info: DocumentInfo): array[6, string] =
  ## In the order of `Keys`.
  [info.title, info.author, info.subject, info.keywords, info.creator, info.producer]

proc titleOf(value: string, notes: openArray[PdfNote] = []): string =
  fileWith("/Info 3 0 R", "<</Title " & value & ">>").read(notes).title

const Nothing = DocumentInfo(version: PdfVersion(major: 1, minor: 4))

block everyEntry:
  let info = fileWith(
    "/Info 3 0 R",
    "<</Title(t)/Author(a)/Subject(s)/Keywords(k, l)/Creator(c)/Producer(p)" &
      "/CreationDate(D:20240229150607+05'30')/ModDate(D:2025)/Trapped/True>>",
  ).read
  doAssert info.texts == ["t", "a", "s", "k, l", "c", "p"]
  doAssert info.created.text == "D:20240229150607+05'30'"
  doAssert info.created.date ==
    some(
      PdfDate(
        year: 2024,
        month: 2,
        day: 29,
        hour: 15,
        minute: 6,
        second: 7,
        offsetMinutes: some(330),
      )
    )
  doAssert info.modified == DocumentDate(
    date: some(PdfDate(year: 2025)), text: "D:2025"
  )

block writtenByTheLibrary:
  var made = initPdfDocument(title = "Größe 😀")
  made.addPage(PageSize(width: 10, height: 10), "")
  made.finish()
  let info = made.take().read
  doAssert info.title == "Größe 😀"
  doAssert info.version == PdfVersion(major: 1, minor: 7)

block infoAbsent:
  # Object 3 is damaged, which is noted as soon as anybody loads it.
  for info in ["", "/Info null"]:
    doAssert fileWith(info, "<</Title").read == Nothing, info

block infoOfOtherKinds:
  for value in ["7", "[(a)]", "(a)", "/Title"]:
    doAssert fileWith("/Info " & value).read([note(nkInfoWrong)]) == Nothing, value
    doAssert fileWith("/Info 3 0 R", value).read([note(nkInfoWrong, 3)]) == Nothing,
      value
  doAssert fileWith("/Info 9 0 R").read([note(nkInfoWrong, 9)]) == Nothing
  doAssert fileWith("/Info 3 0 R", "null").read([note(nkInfoWrong, 3)]) == Nothing
  doAssert fileWith("/Info 3 0 R", "<</Title").read(
    [note(nkObjectUnreadable, 3), note(nkInfoWrong, 3)]
  ) == Nothing

block infoInTheTrailer:
  let info = fileWith("/Info<</Title(t)/Author 7/CreationDate(x)>>").read(
      [note(nkInfoText), note(nkInfoDate)]
    )
  doAssert info.title == "t"

block onlyInAnOlderTrailer:
  let old = fileWith("/Info 3 0 R", "<</Title(old)>>")
  proc updated(info: string): string =
    # The update brings no object of its own, only a trailer.
    let older = old[old.rfind("startxref") + len("startxref") .. ^1].splitWhitespace[0]
    let start = old.len
    old & "xref\n0 0\ntrailer\n<</Root 1 0 R/Prev " & older & info & ">>\nstartxref\n" &
      $start & "\n%%EOF\n"

  doAssert old.read.title == "old"
  doAssert updated("").read == Nothing
  doAssert updated("/Info 3 0 R").read.title == "old"

block entriesOfOtherKinds:
  for key in Keys:
    doAssert fileWith("/Info 3 0 R", "<</" & key & " null>>").read == Nothing, key
    for value in ["/a", "7", "[(a)]", "true", "<</a(b)>>"]:
      let pdf = fileWith("/Info 3 0 R", "<</" & key & " " & value & ">>")
      doAssert pdf.read([note(nkInfoText, 3)]) == Nothing, key & " " & value
    for (value, number) in [("(a)", 0'i32), ("7", 4), ("null", 4)]:
      let pdf = fileWith("/Info 3 0 R", "<</" & key & " 4 0 R>>", value)
      if number == 0:
        doAssert pdf.read.texts[Keys.find(key)] == "a", key
      else:
        doAssert pdf.read([note(nkInfoText, number)]) == Nothing, key
    doAssert fileWith("/Info 3 0 R", "<</" & key & " 9 0 R>>").read(
      [note(nkInfoText, 9)]
    ) == Nothing, key
  for key in ["CreationDate", "ModDate"]:
    doAssert fileWith("/Info 3 0 R", "<</" & key & " null>>").read == Nothing, key
    for value in ["/D:2024", "2024", "[(D:2024)]"]:
      let pdf = fileWith("/Info 3 0 R", "<</" & key & " " & value & ">>")
      doAssert pdf.read([note(nkInfoText, 3)]) == Nothing, key & " " & value

block textsOfEveryEncoding:
  doAssert titleOf(hex("\xfe\xff\0A\x04\x16")) == "AЖ"
  doAssert titleOf(hex("\xff\xfeA\0\x16\x04")) == "AЖ"
  doAssert titleOf(hex("\xef\xbb\xbfAЖ")) == "AЖ"
  doAssert titleOf(hex("\xfe\xff\0\e\0e\0n\0\e\0B")) == "B"
  doAssert titleOf(hex("A\x80\xe9")) == "A•é"
  doAssert titleOf(hex("A\x7f"), [note(nkInfoText, 3)]) == "A�"
  doAssert titleOf(hex("\xfe\xff\0A\0"), [note(nkInfoText, 3)]) == "A�"
  doAssert titleOf(hex("A\0B")) == "A\0B"
  doAssert titleOf(hex("\xfe\xff\0A\0\0\0B")) == "A\0B"

block emptyTexts:
  let empty = "<</Title()/Author<FEFF>/CreationDate()/ModDate()>>"
  doAssert fileWith("/Info 3 0 R", empty).read == Nothing

func dated(text: string): string =
  fileWith("/Info 3 0 R", "<</CreationDate" & hex(text) & "/ModDate 4 0 R>>", hex(text))

block dates:
  let day = PdfDate(year: 2024, month: 3, day: 15)
  var time = PdfDate(year: 2024, month: 3, day: 15, hour: 12, minute: 30, second: 45)
  func at(date: PdfDate, zone: int): PdfDate =
    result = date
    result.offsetMinutes = some(zone)

  var minute = time
  minute.second = 0
  var bug = time
  bug.year = 2000
  for (text, date) in [
    ("D:2024", PdfDate(year: 2024)),
    ("D:202403", PdfDate(year: 2024, month: 3)),
    ("D:20240315", day),
    ("D:2024031512", PdfDate(year: 2024, month: 3, day: 15, hour: 12)),
    ("D:202403151230", minute),
    ("D:20240315123045", time),
    ("20240315123045", time),
    ("D:20240315123045Z", time.at(0)),
    ("D:20240315123045Z00'00'", time.at(0)),
    ("D:20240315123045+01'00'", time.at(60)),
    ("D:20240315123045+01'00", time.at(60)),
    ("D:20240315123045+0100", time.at(60)),
    ("D:20240315123045+01:00", time.at(60)),
    ("D:20240315123045+01", time.at(60)),
    ("D:20240315123045-00'30'", time.at(-30)),
    ("  D:20240315123045Z", time.at(0)),
    ("\t\n20240315 ", day),
    ("2024-03-15T12:30:45+01:00", time.at(60)),
    ("2024-03-15T12:30:45Z", time.at(0)),
    ("2024-03-15T12:30:45.250-00:30", time.at(-30)),
    ("2024-03-15T12:30:45", time),
    ("2024-03-15T12:30+01:00", minute.at(60)),
    ("2024-03-15T12:30", minute),
    ("2024-03-15 12:30:45", time),
    ("2024-03-15", day),
    ("2024-03", PdfDate(year: 2024, month: 3)),
    (" D:2024-03-15T12:30:45Z", time.at(0)),
    ("D:191000315123045", bug),
    ("D:19100 0315123045", bug),
    ("D:191000315123045Z", bug.at(0)),
  ]:
    let info = dated(text).read
    doAssert info.created == DocumentDate(date: some(date), text: text), text
    doAssert info.modified == info.created, text
  # A date in UTF-16 is the same date.
  doAssert dated("\xfe\xff\0D\0:\x002\x000\x002\x004").read.created ==
    DocumentDate(date: some(PdfDate(year: 2024)), text: "D:2024")

block datesThatAreNone:
  for text in [
    "D:20241315123045", "D:20240431", "D:20240315123060", "D:00000101000000", "D:19100",
    "D:1910003", "yesterday", " ", "15.03.2024", "2024-13-15", "2024-04-31",
    "2024-03-15T12:30:60Z", "0000-03-15", "2024-3-15", "2024-03-15T", "2024-03-15T12",
    "2024-03-15T12:30:45.", "2024-03-15T12:30:45 Z", "2024-03-15Z", "2024-03-15X12:30",
    "2024-03/15", "2024-03-15T12-30", "2024-03-15T12:30:45+25:00",
  ]:
    let info = dated(text).read([note(nkInfoDate, 3), note(nkInfoDate, 4)])
    doAssert info.created == DocumentDate(text: text), text
    doAssert info.modified == info.created, text

block language:
  doAssert catalogWith("/Lang(en-US)").read.language == "en-US"
  doAssert catalogWith("/Lang 3 0 R", hex("\xfe\xff\0d\0e")).read.language == "de"
  doAssert catalogWith("/Lang null").read == Nothing
  doAssert catalogWith("/Lang/en").read([note(nkLangWrong, 1)]) == Nothing
  doAssert catalogWith("/Lang 9 0 R").read([note(nkLangWrong, 9)]) == Nothing
  doAssert catalogWith("/Lang<7F>").read([note(nkLangWrong, 1)]).language == "�"

block versions:
  func file(header, version: string): string =
    # The header keeps its length, so that the table stays right.
    catalogWith(version).replace("%PDF-1.4\n", header)

  for (header, stated, expected) in [
    ("%PDF-1.4\n", "", "1.4"),
    ("%PDF-1.4\n", "/Version/1.7", "1.7"),
    ("%PDF-1.4\n", "/Version/2.0", "2.0"),
    ("%PDF-1.6\n", "/Version/1.3", "1.6"),
    ("%PDF-2.0\n", "/Version/1.7", "2.0"),
    ("%PDF-1.4\n", "/Version null", "1.4"),
    ("%PDF-1.4%", "", "1.4"),
  ]:
    doAssert $file(header, stated).read.version == expected, header & stated
  for stated in ["(1.7)", "1.7", "/1", "/1.7.1", "/x.7", "/1.x", "/1.70", "/1,7", "/"]:
    let info = file("%PDF-1.4\n", "/Version " & stated).read([note(nkVersionWrong, 1)])
    doAssert $info.version == "1.4", stated
  for header in ["%PDF-x.y\n", "%PDF-1.\n\n", "%PDF-1.44", "%PDF-\n\n\n\n"]:
    let wrong = [note(nkVersionWrong)]
    doAssert $file(header, "/Version/1.5").read(wrong).version == "1.5", header
    doAssert $file(header, "").read(wrong).version == "0.0", header
  doAssert catalogWith("/Version 3 0 R", "/1.6").read.version ==
    PdfVersion(major: 1, minor: 6)
  doAssert catalogWith("/Version 3 0 R", "(1.6)").read([note(nkVersionWrong, 3)]) ==
    Nothing

block headerElsewhere:
  # Offsets count from the header, whatever stands before it.
  doAssert ("junk\n" & catalogWith("/Lang(en)")).read ==
    DocumentInfo(language: "en", version: PdfVersion(major: 1, minor: 4))
  let headless = catalogWith("/Lang(en)").replace("%PDF-1.4\n", "%no-1.4\n\n")
  doAssert headless.read([note(nkRebuiltUnreadable), note(nkVersionWrong)]) ==
    DocumentInfo(language: "en")

block versionsCompared:
  let old = PdfVersion(major: 1, minor: 7)
  let new = PdfVersion(major: 2, minor: 0)
  doAssert old < new and old <= new and old <= old
  doAssert not (new < old) and not (new <= old) and not (old < old)
  doAssert max(old, new) == new and max(new, old) == new

block entryBeyondLimit:
  let long = "(" & 'x'.repeat(200) & ")"
  let limits = PdfLimits(maxStringBytes: 100)
  let info = fileWith("/Info 3 0 R", "<</Title 4 0 R/Author(a)>>", long).read(
      [note(nkObjectUnreadable, 4), note(nkInfoText, 4)], limits
    )
  doAssert info.texts == ["", "a", "", "", "", ""]
  doAssert fileWith("/Info 3 0 R", "<</Title" & long & ">>").read(
    [note(nkObjectUnreadable, 3), note(nkInfoWrong, 3)], limits
  ) == Nothing

block noCatalog:
  let info = fileOf(["7", NoPages, "<</Title(t)>>"], "<</Root 1 0 R/Info 3 0 R>>")
  doAssert info.read([note(nkCatalogMissing)]).title == "t"
  let limits = PdfLimits(maxStringBytes: 100)
  let long = "/Lang(" & 'x'.repeat(200) & ")"
  let large = fileOf(
    ["<</Type/Catalog/Pages 2 0 R" & long & ">>", NoPages, "<</Title(t)>>"],
    "<</Root 1 0 R/Info 3 0 R>>",
  )
  doAssert large.read([note(nkCatalogMissing, 1)], limits).title == "t"

block tableWithWrongNumbers:
  # /Info is object 1, which such a table calls free until the file is scanned.
  let info =
    fileOf(["<</Title(t)>>", NoPages, Catalog], "<</Root 3 0 R/Info 1 0 R>>", first = 1)
  doAssert info.read([note(nkRebuiltMisplaced)]).title == "t"

block readTwice:
  var r = openPdf(fileWith("/Info 3 0 R", "<</Title(t)/Author 7>>"))
  doAssert r.documentInfo == r.documentInfo
  doAssert r.notes.len == 1
