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
##
## The blocks from `packetAlone` on did not compile before the packet was read. Its guards,
## each removed alone like those above:
## - the packet where /Info has none or blanks alone, and where it came from: packetAlone,
##   bothPlaces, oneIsEmpty
## - the note on two that differ, and none when one is empty: bothPlaces, oneIsEmpty
## - an entry of /Info that is no text is told once and differs from nothing: infoIsNoText
## - blanks, authors that are blank: sameTexts, sameAuthors
## - zones, a date without one, a date that is none: sameDates
## - dates written less exactly than each other, authors however they are joined and a
##   name with a comma of its own, a claim in small letters: pairsOfBothPlaces, whose
##   rows that were not the same before failed, 29 of them
## - a packet that cannot be read is noted, whatever the reason, under its own number or
##   that of the way to it: packetUnread, packetBehindAnUnreadableStream,
##   packetBeyondItsLimits
## - the note on a fault of the packet: packetDamaged
## - each claim, its form in /Info, the two places of one claim: claimsOfThePacket,
##   claimsOfInfo, claimsOfBoth

import std/[assertions, options, sequtils, strutils]
import nimPDFio
import nimPDFio/crypto/standard
from nimPDFio/textstring import PdfDate, DatePrecision
import ./cryptsamples except hex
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
  doAssert info.modified ==
    DocumentDate(date: some(PdfDate(year: 2025, precision: dpYear)), text: "D:2025")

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
  let day = PdfDate(year: 2024, month: 3, day: 15, precision: dpDay)
  var time = PdfDate(year: 2024, month: 3, day: 15, hour: 12, minute: 30, second: 45)
  func at(date: PdfDate, zone: int): PdfDate =
    result = date
    result.offsetMinutes = some(zone)

  var minute = time
  minute.second = 0
  minute.precision = dpMinute
  var bug = time
  bug.year = 2000
  for (text, date) in [
    ("D:2024", PdfDate(year: 2024, precision: dpYear)),
    ("D:202403", PdfDate(year: 2024, month: 3, precision: dpMonth)),
    ("D:20240315", day),
    (
      "D:2024031512",
      PdfDate(year: 2024, month: 3, day: 15, hour: 12, precision: dpHour),
    ),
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
    ("2024-03", PdfDate(year: 2024, month: 3, precision: dpMonth)),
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
    DocumentDate(date: some(PdfDate(year: 2024, precision: dpYear)), text: "D:2024")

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

# What the packet says, and both places together

const Spaces =
  "xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#' " &
  "xmlns:dc='http://purl.org/dc/elements/1.1/' " &
  "xmlns:pdf='http://ns.adobe.com/pdf/1.3/' xmlns:xmp='http://ns.adobe.com/xap/1.0/' " &
  "xmlns:pdfaid='http://www.aiim.org/pdfa/ns/id/' " &
  "xmlns:pdfuaid='http://www.aiim.org/pdfua/ns/id/' " &
  "xmlns:pdfxid='http://www.npes.org/pdfx/ns/id/'"

func packet(properties: string): string =
  "<rdf:RDF " & Spaces & "><rdf:Description>" & properties &
    "</rdf:Description></rdf:RDF>"

func authors(names: varargs[string]): string =
  "<dc:creator><rdf:Seq>" & names.mapIt("<rdf:li>" & it & "</rdf:li>").join &
    "</rdf:Seq></dc:creator>"

func stream(data: string, entries = ""): string =
  "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

func withMetadata(metadata: string, info = "", objects: varargs[string]): string =
  ## A file whose /Info, object 3, has the entries of `info`. The first of `objects` is
  ## number 4.
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R/Metadata " & metadata & ">>",
      NoPages,
      "<<" & info & ">>",
    ] & @objects,
    "<</Root 1 0 R/Info 3 0 R>>",
  )

func both(info, properties: string): string =
  ## A file with these entries in /Info and these properties in its packet, object 4.
  withMetadata("4 0 R", info, stream(packet(properties)))

const
  Properties = [
    "<dc:title>#</dc:title>", "<dc:creator>#</dc:creator>",
    "<dc:description>#</dc:description>", "<pdf:Keywords>#</pdf:Keywords>",
    "<xmp:CreatorTool>#</xmp:CreatorTool>", "<pdf:Producer>#</pdf:Producer>",
  ] ## In the order of `Keys`, with # for the text.
  Different = [
    nkTitleDiffers, nkAuthorDiffers, nkSubjectDiffers, nkKeywordsDiffers,
    nkCreatorDiffers, nkProducerDiffers,
  ]
  DateKeys = ["CreationDate", "ModDate"]
  DateProperties =
    ["<xmp:CreateDate>#</xmp:CreateDate>", "<xmp:ModifyDate>#</xmp:ModifyDate>"]
  DifferentDates = [nkCreatedDiffers, nkModifiedDiffers]

func entryOf(key, text: string): string =
  "/" & key & hex(text)

block packetAlone:
  var properties = "<dc:description>s</dc:description>" & authors(" A", "", "B, C ")
  for (i, text) in [(0, "t"), (3, "k"), (4, "c"), (5, "p")]:
    properties.add Properties[i].replace("#", text)
  properties.add "<xmp:CreateDate>2024-03-15T12:30:45Z</xmp:CreateDate>" &
    "<xmp:ModifyDate>2025</xmp:ModifyDate>"
  let data = stream(packet(properties))
  # Without /Info, with an empty one, and with one that is none.
  for (trailer, notes) in [
    ("", @[]), ("/Info<<>>", @[]), ("/Info 7", @[note(nkInfoWrong)])
  ]:
    let info = fileOf(
        ["<</Type/Catalog/Pages 2 0 R/Metadata 3 0 R>>", NoPages, data],
        "<</Root 1 0 R" & trailer & ">>",
      )
      .read(notes)
    doAssert info.texts == ["t", "A; B, C", "s", "k", "c", "p"]
    doAssert info.created.text == "2024-03-15T12:30:45Z"
    doAssert info.created.date.get.hour == 12
    doAssert info.modified ==
      DocumentDate(date: some(PdfDate(year: 2025, precision: dpYear)), text: "2025")
    for origin in info.origins:
      doAssert origin == ipPacket

block infoAlone:
  let info = withMetadata("null", "/Title(t)/ModDate(D:2025)").read
  doAssert info.origins[ifTitle] == ipInfo and info.origins[ifModified] == ipInfo
  doAssert info.origins[ifAuthor] == ipNowhere and info.origins[ifCreated] == ipNowhere
  doAssert Nothing.origins[ifTitle] == ipNowhere

block bothPlaces:
  for i, key in Keys:
    let field = InfoField(i)
    let same = both(entryOf(key, "One"), Properties[i].replace("#", "One")).read
    doAssert same.texts[i] == "One" and same.origins[field] == ipInfo, key
    let info = both(entryOf(key, "One"), Properties[i].replace("#", "one")).read(
        [note(Different[i], 3)]
      )
    doAssert info.texts[i] == "One" and info.origins[field] == ipInfo, key
  for i, key in DateKeys:
    let property = DateProperties[i].replace("#", "2024-03-16")
    let info =
      both(entryOf(key, "D:20240315"), property).read([note(DifferentDates[i], 3)])
    let date = [info.created, info.modified][i]
    doAssert date.text == "D:20240315" and date.date.get.day == 15, key
  # The note names the object in which the text of /Info stands.
  let apart = withMetadata(
    "4 0 R", "/Title 5 0 R", stream(packet("<dc:title>b</dc:title>")), "(a)"
  )
  doAssert apart.read([note(nkTitleDiffers, 5)]).title == "a"

block oneIsEmpty:
  for i, key in Keys:
    let field = InfoField(i)
    for blank in ["", " \0"]:
      let info = both(entryOf(key, blank), Properties[i].replace("#", "x")).read
      doAssert info.texts[i] == "x" and info.origins[field] == ipPacket, key
    for (entry, expected, origin) in [
      ("", "", ipNowhere), (entryOf(key, "x"), "x", ipInfo)
    ]:
      for property in [Properties[i].replace("#"), Properties[i].replace("#", " ")]:
        # Blanks alone in the packet say nothing, and never become the field.
        let info = both(entry, property).read
        doAssert info.texts[i] == expected and info.origins[field] == origin, key
  # Blanks alone in both places are those of /Info.
  let blanks = both(entryOf("Title", "  "), Properties[0].replace("#", " ")).read
  doAssert blanks.title == "  " and blanks.origins[ifTitle] == ipInfo
  for i, key in DateKeys:
    let date = both(entryOf(key, ""), DateProperties[i].replace("#", "2024")).read
    doAssert [date.created, date.modified][i].text == "2024", key
    var r = openPdf(both("", DateProperties[i].replace("#", " ")))
    let blank = r.documentInfo
    doAssert [blank.created, blank.modified][i].text == "", key
    doAssert blank.origins[InfoField(ord(ifCreated) + i)] == ipNowhere, key
    doAssert both(entryOf(key, "D:2024"), DateProperties[i].replace("#")).read.origins[
      InfoField(ord(ifCreated) + i)
    ] == ipInfo, key

block infoIsNoText:
  for value in ["42", "/One", "9 0 R"]:
    let num = if value == "9 0 R": 9'i32 else: 3
    for i, key in Keys:
      # It is told once: what is no text says nothing that could differ.
      let info = both("/" & key & " " & value, Properties[i].replace("#", "One")).read(
          [note(nkInfoText, num)]
        )
      doAssert info.texts[i] == "One" and info.origins[InfoField(i)] == ipPacket, key
  for i, key in DateKeys:
    let property = DateProperties[i].replace("#", "2024")
    let info = both("/" & key & " 42", property).read([note(nkInfoText, 3)])
    doAssert [info.created, info.modified][i].date ==
      some(PdfDate(year: 2024, precision: dpYear)), key
  doAssert both("/Title 42", "").read([note(nkInfoText, 3)]).title == ""

block sameTexts:
  for (a, b) in [
    (" One ", "One"),
    ("One\0", "One"),
    ("One\rTwo", "One\nTwo"),
    ("One\r\nTwo", "One Two"),
    ("One", "\n One\t"),
  ]:
    let info = both(entryOf("Title", a), "<dc:title>" & b & "</dc:title>").read
    doAssert info.title == a, a.escape
  for (a, b) in [
    ("One Two", "OneTwo"), ("One", "One T"), ("One T", "One"), ("O", "One")
  ]:
    discard both(entryOf("Title", a), "<dc:title>" & b & "</dc:title>").read(
        [note(nkTitleDiffers, 3)]
      )

block sameAuthors:
  let names = authors("Zoe", " Adam ", " ", "Li")
  for text in ["Zoe, Adam, Li", "Zoe; Adam; Li", " Zoe;  Adam; Li "]:
    let info = both(entryOf("Author", text), names).read
    doAssert info.author == text and info.origins[ifAuthor] == ipInfo
  for text in ["Zoe", "Adam, Zoe, Li", "Zoe Adam Li", "Zoe, Adam, Li, Bo"]:
    doAssert both(entryOf("Author", text), names)
      .read([note(nkAuthorDiffers, 3)]).author == text

block sameDates:
  proc check(a, b: string, isSame: bool) =
    let info = both(entryOf("CreationDate", a), DateProperties[0].replace("#", b))
    var r = openPdf(info)
    doAssert r.documentInfo.created.text == a
    doAssert (note(nkCreatedDiffers, 3) in r.notes) != isSame, a & " and " & b

  for (a, b, isSame) in [
    ("D:20240315123045Z", "2024-03-15T12:30:45Z", true),
    ("D:20240315123045+02'00'", "2024-03-15T10:30:45Z", true),
    ("D:20240101003000+01'00'", "2023-12-31T18:30:00-05:00", true),
    ("D:20240315123045+02'00'", "2024-03-15T12:30:45Z", false),
    ("D:20240315123045Z", "2024-03-15T12:30:46Z", false),
    # One of them tells no zone.
    ("D:20240315123045", "2024-03-15T12:30:45+01:00", true),
    ("D:20240315123045+02'00'", "2024-03-15T10:30:45", false),
    ("D:20240301003000+01'00'", "2024-02-29T23:30Z", true),
    ("D:20230301003000+01'00'", "2023-02-28T23:30Z", true),
    ("D:20010101003000+01'00'", "2000-12-31T23:30Z", true),
    ("D:20240315", "2024-03-15T00:00", true),
    # A date that ends with its day is any moment of that day.
    ("D:20240315", "2024-03-15T12:30", true),
    ("D:20240315", "2024-03-16T00:00", false),
    # One of them or both are none.
    ("soon", " soon", true),
    ("soon", "later", false),
    ("soon", "2024-03-15", false),
    ("D:20240315", "soon", false),
  ]:
    check(a, b, isSame)

block pairsOfBothPlaces:
  # What /Info says, what the packet says, whether the two are the same, and a program
  # that writes the pair so, where one is known. A note tells of each pair that differs,
  # and of no other.
  var wrong: seq[string] = @[]
  proc check(
      info, properties: string, differs: PdfNoteKind, isSame: bool, row: string
  ) =
    var r = openPdf(both(info, properties))
    discard r.documentInfo
    if (note(differs, 3) in r.notes) == isSame:
      wrong.add row & (if isSame: ": a note" else: ": no note")

  const
    Exact = "Acrobat, Ghostscript, LibreOffice"
    Shorter = "a form of the XMP specification, as ExifTool writes it when given so"
    Fraction = "Date.toISOString of JavaScript"
  for (a, b, isSame, writer) in [
    # Both to the second.
    ("D:20240315123045+01'00'", "2024-03-15T12:30:45+01:00", true, Exact),
    ("D:20240315123045Z", "2024-03-15T12:30:45Z", true, Exact),
    ("D:20240315123045Z00'00'", "2024-03-15T12:30:45Z", true, "macOS"),
    ("D:20240315113045Z", "2024-03-15T12:30:45+01:00", true, ""),
    ("D:20240315003045+01'00'", "2024-03-14T23:30:45Z", true, ""),
    ("D:20240315123045", "2024-03-15T12:30:45", true, ""),
    ("D:20240315123045", "2024-03-15T12:30:45+01:00", true, ""),
    ("D:191240315123045", "2024-03-15T12:30:45", true, ""),
    ("D:20240315123045+01'00'", "2024-03-15T12:30:46+01:00", false, ""),
    ("D:20240315123045+02'00'", "2024-03-15T12:30:45Z", false, ""),
    ("D:20240315123045", "2024-03-15T12:31:45+01:00", false, ""),
    # With a fraction of the second, which is left out.
    ("D:20240315123045Z", "2024-03-15T12:30:45.250Z", true, Fraction),
    ("D:20240315123045Z", "2024-03-15T12:30:45.999Z", true, Fraction),
    ("D:20240315123045+01'00'", "2024-03-15T12:30:45.1234567+01:00", true, ""),
    ("D:20240315123045Z", "2024-03-15T12:30:44.999Z", false, ""),
    # The packet to the minute, the day, the month or the year.
    ("D:20240315123045+01'00'", "2024-03-15T12:30+01:00", true, Shorter),
    ("D:20240315113045Z", "2024-03-15T12:30+01:00", true, Shorter),
    ("D:20240315123045", "2024-03-15T12:30", true, Shorter),
    ("D:20240315123045+01'00'", "2024-03-15T12:30", true, Shorter),
    ("D:20240315123045+01'00'", "2024-03-15", true, Shorter),
    ("D:20240315233045-08'00'", "2024-03-15", true, Shorter),
    ("D:20240315123045+01'00'", "2024-03", true, Shorter),
    ("D:20240315123045+01'00'", "2024", true, Shorter),
    ("D:20240315123045+01'00'", "2024-03-15T12:31+01:00", false, ""),
    ("D:20240315123045Z", "2024-03-15T12:30+01:00", false, ""),
    ("D:20240315123045+01'00'", "2024-03-16", false, ""),
    ("D:20240315123045+01'00'", "2024-04", false, ""),
    ("D:20240315123045+01'00'", "2023", false, ""),
    # /Info to the minute, the hour, the day or the year.
    ("D:202403151230", "2024-03-15T12:30:45", true, ""),
    ("D:2024031512", "2024-03-15T12:30:45+01:00", true, ""),
    ("D:20240315", "2024-03-15T12:30:45+01:00", true, ""),
    ("D:20240315", "2024-03-15", true, ""),
    ("D:20240315", "2024-03", true, ""),
    ("D:2024", "2024-03-15T12:30:45Z", true, ""),
    ("D:202403151230", "2024-03-15T12:31:00", false, ""),
    ("D:2024031512", "2024-03-15T13:00", false, ""),
    ("D:20240315", "2024-03-16T00:00:00", false, ""),
    ("D:2024", "2023-12-31T23:59:59Z", false, ""),
  ]:
    check(
      entryOf("CreationDate", a),
      DateProperties[0].replace("#", b),
      nkCreatedDiffers,
      isSame,
      a & " and " & b & " (" & writer & ")",
    )

  const
    Two = "Ann Lee|Bo Chen"
    Three = "Ann Lee|Bo Chen|Cy Diaz"
    Comma = "Lee, Ann|Bo Chen"
  # The names of the packet stand with | between them.
  for (a, names, isSame, writer) in [
    ("Ann Lee; Bo Chen", Two, true, "Acrobat"),
    ("Ann Lee, Bo Chen", Two, true, "ExifTool, hyperxmp"),
    ("Ann Lee;Bo Chen", Two, true, ""),
    ("Ann Lee,Bo Chen", Two, true, ""),
    ("Ann Lee and Bo Chen", Two, true, "typed by hand, as for LaTeX"),
    ("Ann Lee & Bo Chen", Two, true, "typed by hand"),
    ("Ann Lee&Bo Chen", Two, true, ""),
    (" Ann  Lee ;\n Bo Chen ", Two, true, ""),
    ("Ann Lee, Bo Chen, Cy Diaz", Three, true, "ExifTool, hyperxmp"),
    ("Ann Lee, Bo Chen and Cy Diaz", Three, true, "typed by hand"),
    ("Ann Lee, Bo Chen, and Cy Diaz", Three, true, "typed by hand"),
    ("Ann Lee; Bo Chen & Cy Diaz", Three, true, ""),
    ("\"Lee, Ann\"; Bo Chen", Comma, true, "Acrobat"),
    ("Lee, Ann; Bo Chen", Comma, true, ""),
    ("\"Lee, Ann\"", "Lee, Ann", true, "Acrobat"),
    ("Lee, Ann", "Lee, Ann", true, ""),
    ("Lee, Ann", "Lee|Ann", true, ""),
    ("Ann Lee; Bo Chen", "Ann Lee; Bo Chen", true, "Ghostscript, LibreOffice"),
    ("Andy Roe and Sandy Poe", "Andy Roe|Sandy Poe", true, ""),
    ("Sandy Poe, andy roe", "Sandy Poe|andy roe", true, ""),
    ("Ann Lee", Two, false, ""),
    ("Bo Chen; Ann Lee", Two, false, ""),
    ("Ann Lee Bo Chen", Two, false, ""),
    ("Ann LeeBo Chen", Two, false, ""),
    ("Ann LeeandBo Chen", Two, false, ""),
    ("Ann Leeand Bo Chen", Two, false, ""),
    ("Ann Lee andBo Chen", Two, false, ""),
    ("Ann Lee; Bo Chan", Two, false, ""),
    ("Ann Lee; Bo Chen; Cy Diaz", Two, false, ""),
    ("Ann Lee; Bo Chen;", Two, false, ""),
    ("Ann Lee; Bo Chen", Three, false, ""),
    ("Ann Lee; Bo Chen", "Ann Lee, Bo Chen", false, ""),
    ("Ann Lee", "Lee, Ann", false, ""),
    ("Lee; Ann", "Lee, Ann", false, ""),
    ("\"Lee, Ann; Bo Chen", Comma, false, ""),
    ("\"Lee, AnnX; Bo Chen", Comma, false, ""),
    ("Ann; Bo Chen", Comma, false, ""),
  ]:
    check(
      entryOf("Author", a),
      authors(names.split('|')),
      nkAuthorDiffers,
      isSame,
      a & " and " & names & " (" & writer & ")",
    )

  # A text that is no text, blanks alone, and a claim in small letters.
  const Level = "<pdfaid:part>1</pdfaid:part><pdfaid:conformance>#</pdfaid:conformance>"
  for (info, properties, differs, isSame) in [
    ("/Title 42", "<dc:title>One</dc:title>", nkTitleDiffers, true),
    ("/Title/One", "<dc:title>One</dc:title>", nkTitleDiffers, true),
    ("/Title[(One)]", "<dc:title>Two</dc:title>", nkTitleDiffers, true),
    (
      "/CreationDate 2024", "<xmp:CreateDate>2023</xmp:CreateDate>", nkCreatedDiffers,
      true,
    ),
    ("/Title(One)", "<dc:title> \n </dc:title>", nkTitleDiffers, true),
    ("/Title( )", "<dc:title>One</dc:title>", nkTitleDiffers, true),
    ("/Author(Ann Lee)", authors(" ", ""), nkAuthorDiffers, true),
    ("/Title(One  Two)", "<dc:title>One\nTwo</dc:title>", nkTitleDiffers, true),
    ("/Title(One)", "<dc:title>one</dc:title>", nkTitleDiffers, false),
    ("/Title(42)", "<dc:title>One</dc:title>", nkTitleDiffers, false),
    ("/GTS_PDFA1Version(PDF/A-1b:2005)", Level.replace("#", "b"), nkClaimDiffers, true),
    ("/GTS_PDFA1Version(PDF/A-1B)", Level.replace("#", "b"), nkClaimDiffers, true),
    ("/GTS_PDFA1Version(PDF/A-1b:2005)", Level.replace("#", "a"), nkClaimDiffers, false),
  ]:
    check(info, properties, differs, isSame, info & " and " & properties)
  doAssert wrong.len == 0, "\n" & wrong.join("\n")

block packetUnread:
  let good = packet("<dc:title>x</dc:title>")
  proc rest(pdf: string, notes: openArray[PdfNote], limits = PdfLimits()) =
    let info = pdf.read(notes, limits)
    doAssert info.title == "" and info.author == "a", $info
    var r = openPdf(pdf, limits)
    doAssert r.xmpPacket == ""
    doAssert note(nkPacketUnread, notes[^1].num) in r.notes

  for value in ["7", "(x)", "/x", "[4 0 R]", "<</Type/Metadata>>"]:
    withMetadata(value, "/Author(a)", stream(good)).rest([note(nkPacketUnread, 1)])
    withMetadata("4 0 R", "/Author(a)", value).rest([note(nkPacketUnread, 4)])
  withMetadata("9 0 R", "/Author(a)").rest([note(nkPacketUnread, 9)])
  withMetadata("4 0 R", "/Author(a)", "null").rest([note(nkPacketUnread, 4)])
  withMetadata("4 0 R", "/Author(a)", "<</Length").rest(
    [note(nkObjectUnreadable, 4), note(nkPacketUnread, 4)]
  )
  # A reference to a reference leads to the packet, and the note names the packet.
  doAssert withMetadata("5 0 R", "", stream(good), "4 0 R").read.title == "x"
  for filter in ["JPXDecode", "FooDecode", "DCTDecode"]:
    withMetadata("5 0 R", "/Author(a)", stream(good, "/Filter/" & filter), "4 0 R").rest(
      [note(nkPacketUnread, 4)]
    )
  let packed = withMetadata(
    "4 0 R", "/Author(a)", stream(good.toHex & ">", "/Filter/ASCIIHexDecode")
  )
  doAssert packed.read.title == "x"
  let small = PdfLimits(maxDecodedStreamBytes: good.len - 1)
  packed.rest([note(nkPacketUnread, 4)], small)
  # The object itself is beyond a limit.
  withMetadata("4 0 R", "/Author(a)", stream(good, "/A(" & 'x'.repeat(200) & ")")).rest(
    [note(nkObjectUnreadable, 4), note(nkPacketUnread, 4)],
    PdfLimits(maxStringBytes: 100),
  )

block packetBehindAnUnreadableStream:
  # /Metadata leads to object 6 in the object stream 5, whose filter is not known.
  func row(kind, place, index: int): string =
    char(kind) & char(place shr 8) & char(place and 255) & char(index)

  let bodies = [
    "<</Type/Catalog/Pages 2 0 R/Metadata 6 0 R>>",
    NoPages,
    "<</Title(t)>>",
    "null",
    stream("6 0 4 0 R", "/Type/ObjStm/N 1/First 4/Filter/FooDecode"),
  ]
  var pdf = "%PDF-1.5\n"
  var rows = row(0, 0, 0)
  for i, body in bodies:
    rows.add row(1, pdf.len, 0)
    pdf.add $(i + 1) & " 0 obj\n" & body & "\nendobj\n"
  rows.add row(2, 5, 0) & row(1, pdf.len, 0)
  let start = pdf.len
  pdf.add "7 0 obj\n" & stream(rows, "/Type/XRef/Size 8/W[1 2 1]/Root 1 0 R/Info 3 0 R") &
    "\nendobj\nstartxref\n" & $start & "\n%%EOF\n"
  doAssert pdf.read([note(nkPacketUnread, 6)]).title == "t"

block packetBeyondItsLimits:
  # These are the limits of its texts and elements: the bytes are there all the same.
  let long = both("/Author(a)", "<dc:title>" & 'x'.repeat(200) & "</dc:title>")
  let limits = PdfLimits(maxStringBytes: 100)
  let info = long.read([note(nkPacketUnread, 4)], limits)
  doAssert info.title == "" and info.author == "a"
  var r = openPdf(long, limits)
  doAssert r.xmpPacket.len > 200 and r.notes.len == 0

block packetDamaged:
  let whole = packet("<dc:title>x</dc:title><pdf:Producer>p</pdf:Producer>")
  let cut = whole.substr(0, whole.find("p</pdf"))
  let info =
    withMetadata("4 0 R", "/Author(a)", stream(cut)).read([note(nkPacketFault, 4)])
  doAssert info.texts == ["x", "a", "", "", "", ""]
  # Damage in the packed data keeps what comes before it.
  let hexed = whole.toHex.substr(0, 2 * whole.find("<pdf:Pro") - 1) & "?"
  let broken = withMetadata("4 0 R", "", stream(hexed, "/Filter/ASCIIHexDecode"))
  var r = openPdf(broken)
  doAssert r.documentInfo.title == "x"
  doAssert r.notes == @[note(nkDataDamaged, 4), note(nkPacketFault, 4)], $r.notes
  doAssert r.xmpPacket == whole.substr(0, whole.find("<pdf:Pro") - 1)
  # Data that cannot be unpacked at all leaves no packet, and is told as damaged data.
  let noData = withMetadata("4 0 R", "", stream("no deflate", "/Filter/FlateDecode"))
  doAssert noData.read([note(nkDataDamaged, 4)]) == Nothing
  for other in ["no xml", "<html/>"]:
    doAssert withMetadata("4 0 R", "", stream(other)).read([note(nkPacketFault, 4)]) ==
      Nothing
  # An empty packet, and one of blanks, says nothing and is no fault.
  for nothing in ["", "  \n"]:
    doAssert withMetadata("4 0 R", "", stream(nothing)).read == Nothing

block onlyTheCatalogsPacket:
  let pdf = fileOf(
    [
      Catalog,
      "<</Type/Pages/Kids[3 0 R]/Count 1/Metadata 4 0 R>>",
      "<</Type/Page/MediaBox[0 0 9 9]/Metadata 4 0 R>>",
      stream(packet("<dc:title>x</dc:title>")),
    ]
  )
  doAssert pdf.read == Nothing
  var r = openPdf(pdf)
  doAssert r.xmpPacket == ""

block packetBytes:
  let bytes = "\xef\xbb\xbf" & packet("<dc:title>x</dc:title>") & "\0\xff\r\n "
  var r = openPdf(
    withMetadata("4 0 R", "", stream(bytes.toHex & ">", "/Filter/ASCIIHexDecode"))
  )
  doAssert r.xmpPacket == bytes and r.notes.len == 0

block packetWithoutCatalog:
  var r = openPdf(fileOf(["7", NoPages], "<</Root 1 0 R>>"))
  doAssert r.xmpPacket == "" and r.notes == @[note(nkCatalogMissing)]

block largePacket:
  # Each pair of bytes gives 128 blanks, as padding behind the packet. No limit on a text
  # counts for the packet as a whole.
  let good = packet("<dc:title>x</dc:title>")
  var data = ""
  for c in good:
    data.add "\0" & c
  let pdf = withMetadata(
    "4 0 R",
    "",
    stream(data & "\x81 ".repeat(20_000) & "\x80", "/Filter/RunLengthDecode"),
  )
  var r = openPdf(pdf, PdfLimits(maxStringBytes: 1000))
  let info = r.documentInfo
  doAssert info.title == "x"
  doAssert r.documentInfo == info and r.notes.len == 0
  doAssert r.xmpPacket.len == good.len + 20_000 * 128

func claim(
    standard: Standard, name, part, level: string, places: set[InfoPlace]
): StandardClaim =
  StandardClaim(
    standard: standard, name: name, part: part, level: level, places: places
  )

const
  ArchivePart = "<pdfaid:part>2</pdfaid:part>"
  ArchiveLevel = "<pdfaid:conformance>B</pdfaid:conformance>"
  Print = "<pdfxid:GTS_PDFXVersion>PDF/X-4</pdfxid:GTS_PDFXVersion>"

block claimsOfThePacket:
  let all = ArchivePart & ArchiveLevel & "<pdfuaid:part>1</pdfuaid:part>" & Print
  doAssert both("", all).read.claims ==
    @[
      claim(stPdfA, "PDF/A-2b", "2", "B", {ipPacket}),
      claim(stPdfUa, "PDF/UA-1", "1", "", {ipPacket}),
      claim(stPdfX, "PDF/X-4", "", "", {ipPacket}),
    ]
  doAssert both("", "<pdfaid:part> 4 </pdfaid:part>").read.claims ==
    @[claim(stPdfA, "PDF/A-4", "4", "", {ipPacket})]
  doAssert both("", ArchiveLevel & "<pdfuaid:part> </pdfuaid:part>").read.claims.len == 0

block claimsOfInfo:
  for (text, part, level) in [
    ("PDF/A-1b:2005", "1", "B"),
    ("PDF/A-1a", "1", "A"),
    ("PDF/A-4", "4", ""),
    ("PDF/A-", "", ""),
    ("PDF/A-b", "", ""),
    ("PDF/A-1b 2005", "", ""),
    ("something", "", ""),
  ]:
    doAssert withMetadata("null", "/GTS_PDFA1Version( " & text & ")").read.claims ==
      @[claim(stPdfA, text, part, level, {ipInfo})], text
  doAssert withMetadata("null", "/GTS_PDFXVersion(PDF/X-1:2001)").read.claims ==
    @[claim(stPdfX, "PDF/X-1:2001", "", "", {ipInfo})]
  doAssert withMetadata("null", "/GTS_PDFXVersion(PDF/A-1b)").read.claims ==
    @[claim(stPdfX, "PDF/A-1b", "", "", {ipInfo})]
  doAssert withMetadata("null", "/GTS_PDFXVersion( )").read.claims.len == 0
  doAssert withMetadata("null", "/GTS_PDFXVersion/x")
    .read([note(nkInfoText, 3)]).claims.len == 0

block claimsOfBoth:
  let archive = ArchivePart & ArchiveLevel
  doAssert both("/GTS_PDFA1Version(PDF/A-2b:2011)", archive).read.claims ==
    @[claim(stPdfA, "PDF/A-2b", "2", "B", {ipInfo, ipPacket})]
  doAssert both("/GTS_PDFXVersion(PDF/X-4)", Print).read.claims ==
    @[claim(stPdfX, "PDF/X-4", "", "", {ipInfo, ipPacket})]
  let differs = [note(nkClaimDiffers, 3)]
  for (text, part, level) in [
    ("PDF/A-1b:2005", "1", "B"), ("PDF/A-2u", "2", "U"), ("PDF/A 2b", "", "")
  ]:
    doAssert both("/GTS_PDFA1Version(" & text & ")", archive).read(differs).claims ==
      @[
        claim(stPdfA, "PDF/A-2b", "2", "B", {ipPacket}),
        claim(stPdfA, text, part, level, {ipInfo}),
      ], text
  doAssert both("/GTS_PDFXVersion(PDF/X-3)", Print).read(differs).claims.mapIt(it.name) ==
    @["PDF/X-4", "PDF/X-3"]
  # Claims of two standards do not contradict each other.
  doAssert both("/GTS_PDFXVersion(PDF/X-4)", archive).read.claims.mapIt(it.name) ==
    @["PDF/A-2b", "PDF/X-4"]

block protectedPacket:
  # With /EncryptMetadata false the packet is clear, and the texts of /Info are not.
  for (name, isClear) in [("aes128", false), ("aes128clear", true)]:
    let lock = dict(sample(name).encrypt)
    let key = EncryptParams(
      v: 4,
      r: 4,
      keyBits: 128,
      p: int32(lock["P"].intVal),
      o: lock["O"].strVal,
      u: lock["U"].strVal,
      id0: FileId,
      encryptMetadata: not isClear,
    ).fileKey("user").get
    proc locked(num: int32, plain: string): string =
      key.encrypt(
        cmAesV2, num, 0, plain.toOpenArrayByte(0, plain.high), default(array[16, byte])
      )

    let xml = packet("<dc:title>x</dc:title><dc:creator>b</dc:creator>")
    let data =
      if isClear:
        xml
      else:
        locked(4, xml)
    let id = hex(FileId)
    let pdf = fileOf(
      [
        "<</Type/Catalog/Pages 2 0 R/Metadata 4 0 R>>",
        NoPages,
        "<</Author" & hex(locked(3, "a")) & ">>",
        stream(data, "/Type/Metadata"),
      ],
      "<</Root 1 0 R/Info 3 0 R/ID[" & id & id & "]/Encrypt " & sample(name).encrypt &
        ">>",
    )
    var r = openPdf(pdf, password = "user")
    let info = r.documentInfo
    doAssert info.title == "x" and info.author == "a", name
    doAssert r.notes == @[note(nkAuthorDiffers, 3)], $r.notes
    doAssert r.xmpPacket == xml, name

block packetReadTwice:
  var r = openPdf(both("/Title(a)", "<dc:title>b</dc:title><dc:creator>"))
  let info = r.documentInfo
  doAssert info == r.documentInfo and r.notes.len == 2, $r.notes
