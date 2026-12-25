## Rebuilds the tables of damaged files by a scan for their objects.
##
## Before the scan existed, importing it failed, and each damaged file here was refused.
## Each guard was removed alone, and the case named for it failed. Without the count of
## bytes read again, strings that are not closed take quadratic time (growth). Without the
## check of the bytes after a string, one far away closes it (stringsThatAreNotClosed).
## removed `mark < endobjAfter` (repair.nim:150): embeddedFileWithoutALength failed with
## @[(1, 9), (2, 30), (4, 210), (9, 139)] instead of @[(1, 68), (2, 30), (4, 210), (8, 91), (9, 139)]
## removed nextEndstream.place (repair.nim:148): growth failed with
## streams without an end grow too fast
## removed keywordAt (repair.nim:67): headersThatDoNotCount failed with
## @[(1, 74), (2, 30)] instead of @[(1, 9), (2, 30)]
## removed "Standard", /O or /U (repair.nim:182): unsupportedFiles failed with
## unsupported PDF feature: encryption
## removed `filter.kind == pkName` (repair.nim:182): places failed with
## field 'nameVal' is not accessible
## removed isEncryptionDict (repair.nim:216): unsupportedFiles failed with
## rebuilt, expected: encryption
## removed PdfUnsupportedError (repair.nim:433): trailersThatWereReadDecide failed with
## instead raised 'PdfUnsupportedError'
## removed isEncryptionDict (repair.nim:216): trailersThatWereReadDecide failed with
## nothing was raised
## Of endsInLock, each removed alone: the call failed cutLock with "rebuilt, expected:
## encryption"; hasStandardFilter, the count of the objects that are cut, and that the last
## one is, failed it with unsupported PDF feature: encryption
## removed isClosed (repair.nim:126): stringsThatAreNotClosed failed with @[(1, 9)]
## removed takenFromNextHeader (repair.nim:229): numberTakenFromTheNextHeader failed with
## @[(1, 9), (2, 127), (67, 135)] instead of @[(1, 9), (2, 127), (3, 62), (4, 85), (67, 135)]

import std/[assertions, importutils, strutils]
import nimPDFio/[limits, objects, reader, repair, xref]

const Head = "%PDF-1.4\n"

func obj(num: int, body: string): string =
  $num & " 0 obj\n" & body & "\nendobj\n"

func stream(data: string, length = ""): string =
  let stated =
    if length.len > 0:
      length
    else:
      $data.len
  "<</Length " & stated & ">>\nstream\n" & data & "\nendstream"

const
  Catalog = "<</Type/Catalog>>"
  Embedded =
    Head & "1 0 obj\n(inner)\nendobj\n8 0 obj\n<</Length 1>>\nstream\nx\n" &
    "endstream\nendobj\n9 0 obj\n(inner)\nendobj\ntrailer\n<</Root 9 0 R>>\n%%EOF\n"

proc places(pdf: string, limits = PdfLimits()): seq[(int, int)] =
  ## The numbers and positions of the objects that the scan finds.
  let table = rebuildXref(pdf, limits)
  for entry in table.entries:
    doAssert entry.inUse
    result.add (int(entry.num), table.base + int(entry.offset))

template finds(pdf: string, wanted: varargs[(int, string)]) =
  ## The scan finds these objects and no other, each where the text last stands.
  block:
    var expected: seq[(int, int)] = @[]
    for (num, text) in wanted:
      doAssert pdf.rfind(text) >= 0, text
      expected.add (num, pdf.rfind(text))
    let found = places(pdf)
    doAssert found == expected, $found & " instead of " & $expected

block headersInTheOrderOfTheFile:
  let pdf =
    Head & obj(7, "(a)") & obj(2, "[1 2]") & "3 5 obj 1 endobj 4 0 obj<<>>endobj"
  finds(pdf, (2, "2 0 obj"), (3, "3 5 obj"), (4, "4 0 obj"), (7, "7 0 obj"))
  doAssert rebuildXref(pdf).entryOf(3).gen == 5
  # A header can be broken by lines and comments.
  finds(Head & "1 % one\n0\r\nobj (a) endobj", (1, "1 % one"))

block lastOfANumberWins:
  let pdf = Head & obj(1, "(old)") & obj(2, "(two)") & "1 3 obj\n(new)\nendobj\n"
  finds(pdf, (1, "1 3 obj"), (2, "2 0 obj"))
  doAssert rebuildXref(pdf).superseded == @[int64(Head.len)]

block headersThatDoNotCount:
  let real = obj(1, "(one)")
  # In strings, comments, names and streams, also when the word endobj stands there.
  for body in [
    "(1 0 obj)",
    "[(\n1 0 obj\n(x)\nendobj\n) 5]",
    "<</A(\\) 1 0 obj)/B(1 0 obj)>>",
    "% 1 0 obj\n5",
    "<</A 1 % 0 obj endobj\n>>",
    "[(endobj 1 0 obj (a) endobj)]",
    stream("\n1 0 obj\n(x)\nendobj\n"),
    stream(Embedded),
    stream("1 0 obj (a)", "99999"),
    stream("a stream 1 0 obj (a)", "99999"),
    stream("endstreams 1 0 obj (a)", "99999"),
  ]:
    finds(Head & real & obj(2, body), (1, "1 0 obj\n(one)"), (2, "2 0 obj"))
  finds(Head & real & "% 1 0 obj\n", (1, "1 0 obj\n(one)"))
  # The object they stand in is damaged, but not its strings.
  finds(
    Head & real & obj(2, "<</A(1 0 obj)/B ]>>"), (1, "1 0 obj\n(one)"), (2, "2 0 obj")
  )
  finds(Head & real & "2 0 obj\n<</A(1 0 obj)/B", (1, "1 0 obj\n(one)"), (2, "2 0 obj"))

block objectsThatCannotExist:
  let real = obj(1, "(one)")
  for header in [
    "0 0 obj", "2147483648 0 obj", "1 65536 obj", "99999999999999999999 0 obj"
  ]:
    finds(Head & real & header & "\n(1 0 obj)\nendobj\n", (1, "1 0 obj\n(one)"))
  # Text that only looks like a header.
  for text in ["1 0 object", "1 0 R", "1 (a) 0 obj", "0 obj", "a 1 obj", "-1 0 obj"]:
    finds(Head & real & text & " ", (1, "1 0 obj\n(one)"))
  doAssert places(real, PdfLimits(maxObjects: 1)).len == 1
  try:
    discard rebuildXref(obj(2, "(two)"), PdfLimits(maxObjects: 1))
    doAssert false, "a number above maxObjects was taken"
  except PdfLimitError as error:
    doAssert error.limit == "maxObjects"

block embeddedFileWithoutALength:
  # Read wrongly, as docs/guide/reading.md says: the stream ends at the first endstream or not
  # at all, so the objects of the file in it count and replace earlier ones.
  for length in ["7", "9999", "(a)", "3 0 R"]:
    let pdf =
      Head & obj(1, "(one)") & obj(2, stream(Embedded, length)) & obj(4, "(four)")
    finds(
      pdf,
      (1, "1 0 obj\n(inner)"),
      (2, "2 0 obj"),
      (4, "4 0 obj"),
      (8, "8 0 obj"),
      (9, "9 0 obj"),
    )
    var r = openPdf(pdf)
    doAssert r.load(PdfRef(num: 1)) == toPdf("inner")
  # A right length keeps them out.
  finds(
    Head & obj(1, "(one)") & obj(2, stream(Embedded)) & obj(4, "(four)"),
    (1, "1 0 obj\n(one)"),
    (2, "2 0 obj"),
    (4, "4 0 obj"),
  )

block lengthInALaterObject:
  let data = "a\nendstream\nendobj\n1 0 obj\n(inner)\nendobj\n5 0 obj\n(x)\nendobj\n"
  let pdf = Head & obj(1, "(one)") & obj(2, stream(data, "3 0 R")) & obj(3, $data.len)
  finds(pdf, (1, "1 0 obj\n(one)"), (2, "2 0 obj"), (3, "3 0 obj"))
  # A length that has been seen already is used at once.
  let before =
    Head & obj(3, $data.len) & obj(1, "(one)") & obj(2, stream(data, "3 0 R"))
  finds(before, (1, "1 0 obj\n(one)"), (2, "2 0 obj"), (3, "3 0 obj"))

block numberTakenFromTheNextHeader:
  # An object with no value stored the next header's number. The second scan believed
  # that number as /Length and hid the object in those bytes.
  let early = "ab\nendstream\nendobj\n"
  let between = "3 0 obj\n(three)\nendobj\n"
  let later = "4 0 obj\n<<>>\nstream\nzzzz\nendstream\nendobj\n"
  let prefix = Head & "1 0 obj\n<</Length 2 0 R>>\nstream\n" & early & between & later
  let start = prefix.find("stream\n") + "stream\n".len
  let stolen = prefix.rfind("\nendstream") - start
  let tail = $stolen & " 0 obj"
  let pdf = prefix & "2 0 obj\n" & tail & "\n(tail)\nendobj\n"
  finds(
    pdf, (1, "1 0 obj"), (2, "2 0 obj"), (3, "3 0 obj"), (4, "4 0 obj"), (stolen, tail)
  )

block markersThatAreMissing:
  let last = obj(3, stream("z"))
  # Without endstream, the stream does not take the objects after it.
  finds(
    Head & "1 0 obj\n<</Length 9>>\nstream\nabc\nendobj\n" & obj(2, "(two)") & last,
    (1, "1 0 obj"),
    (2, "2 0 obj"),
    (3, "3 0 obj"),
  )
  finds(
    Head & "1 0 obj\n<<>>\nstream\nabc (\n" & obj(2, "(two)") & last,
    (1, "1 0 obj"),
    (2, "2 0 obj"),
    (3, "3 0 obj"),
  )
  # Read wrongly, as docs/guide/reading.md says: a stream that lost both words ends at the first
  # endstream, which is that of the next stream. That one object is lost.
  finds(
    Head & "1 0 obj\n<<>>\nstream\nabc\n" & obj(2, stream("two")) & last,
    (1, "1 0 obj"),
    (3, "3 0 obj"),
  )
  # Without endobj, a number is not taken from the next header.
  finds(
    Head & "1 0 obj\n2 0 obj\n(two)\n3 0 obj\n4\n5 0 obj\n[1]\n",
    (1, "1 0 obj"),
    (2, "2 0 obj"),
    (3, "3 0 obj"),
    (5, "5 0 obj"),
  )
  finds(Head & "1 0 obj\nendobj\n" & obj(2, "(two)"), (1, "1 0 obj"), (2, "2 0 obj"))

block endstreamInALaterObject:
  # The word in an object that is no stream does not reach back to an earlier stream.
  let title = "The endstream keyword"
  let pdf =
    Head & obj(1, stream("abc", "3 0 R")) & obj(3, "3") &
    obj(4, "<</Title(" & title & ")>>")
  finds(pdf, (1, "1 0 obj"), (3, "3 0 obj"), (4, "4 0 obj"))
  var r = openPdf(pdf)
  doAssert r.load(PdfRef(num: 1)).streamData == "abc"
  doAssert r.load(PdfRef(num: 4)).dictVal["Title"] == toPdf(title)

block stringsThatAreNotClosed:
  # Neither the rest of the file nor a parenthesis far away belongs to the string.
  let rest = obj(2, "(two)") & obj(3, "(three)")
  let far = obj(4, stream("binary ) data"))
  for opening in ["<</A (abc", "(abc"]:
    for tail in ["", far]:
      let pdf = Head & "1 0 obj\n" & opening & "\nendobj\n" & rest & tail
      let found = places(pdf)
      doAssert found.len == (if tail.len > 0: 4 else: 3), $found
      doAssert found[1] == (2, pdf.find("2 0 obj"))
  finds(Head & "1 0 obj\n(abc\n" & rest, (1, "1 0 obj"), (2, "2 0 obj"), (3, "3 0 obj"))
  finds(
    Head & "trailer\n<</ID[(ab]>>\n" & rest & far,
    (2, "2 0 obj"),
    (3, "3 0 obj"),
    (4, "4 0 obj"),
  )

block objectCutByTheEnd:
  # What the end of the file cuts does not replace a whole object.
  let start = Head & obj(1, "(old)") & obj(2, stream("old"))
  let whole = places(start)
  for cut in [
    "1 0 obj", "1 0 obj\n", "1 0 obj\n(ne", "1 0 obj\n12", "1 0 obj\n(new)\nendob",
    "1 0 obj\n<</A 1", "1 0 obj\n[", "2 0 obj\n<</Length 3>>\nstream\nne",
    "2 0 obj\n<</Length 3>>\nstr", "2 0 obj\n<</Length 3>>\nstream\nnew\nendstr",
  ]:
    doAssert places(start & cut) == whole, cut.escape
  # It is taken when it is the only one, and a whole one does replace.
  finds(start & "3 0 obj\n(cu", (1, "1 0 obj"), (2, "2 0 obj"), (3, "3 0 obj"))
  finds(start & "1 0 obj\nendobj", (1, "1 0 obj\nendobj"), (2, "2 0 obj"))
  finds(start & "1 0 obj\n(new) endobj", (1, "1 0 obj\n(new)"), (2, "2 0 obj"))
  finds(start & "1 0 obj\n(new) xref\n", (1, "1 0 obj\n(new)"), (2, "2 0 obj"))
  finds(
    start & "2 0 obj\n<</Length 3>>\nstream\nnew\nendstream",
    (1, "1 0 obj"),
    (2, "2 0 obj\n<</Length 3>>\nstream\nnew"),
  )

func trailer(text: string): string =
  "trailer\n" & text & "\nstartxref\n0\n%%EOF\n"

func rootOf(pdf: string): PdfObject =
  {.cast(noSideEffect).}:
    rebuildXref(pdf).trailer.getOrDefault("Root")

block lastTrailerThatLeadsToACatalog:
  let body = Head & obj(1, Catalog) & obj(2, "(two)") & obj(3, Catalog)
  let one = trailer("<</Root 1 0 R/Info 2 0 R>>")
  let first = toPdf(PdfRef(num: 1))
  doAssert rootOf(body & one) == first
  doAssert rootOf(body & trailer("<</Root 3 0 R>>") & one) == first
  for other in [
    "<</Root 2 0 R>>", "<</Root 9 0 R>>", "<</Root 1 1 R>>", "<</Size 4>>",
    "<</Root (1 0", "<</Root 3 0 R", "[3 0 R]", "",
  ]:
    doAssert rootOf(body & one & trailer(other)) == first, other
  doAssert rebuildXref(body & one).trailer["Info"] == toPdf(PdfRef(num: 2))
  # Not a trailer: in a string, a comment and a stream.
  let fake = "trailer\n<</Root 3 0 R>>"
  for hidden in [
    "% " & fake.replace("\n", " ") & "\n",
    obj(4, "(" & fake & ")"),
    obj(4, stream(fake)),
  ]:
    doAssert rootOf(body & one & hidden) == first, hidden

block catalogWithoutATrailer:
  let body = Head & obj(3, Catalog) & obj(1, Catalog) & obj(2, "<</Type/Pages>>")
  let last = toPdf(PdfRef(num: 1))
  doAssert rootOf(body) == last
  let lost = rebuildXref(body & trailer("<</Root 9 0 R/Info 2 0 R>>")).trailer
  doAssert lost["Root"] == last
  doAssert lost["Info"] == toPdf(PdfRef(num: 2))
  # Without a catalog the last trailer stays as it is.
  let none = Head & obj(1, "(one)")
  doAssert rebuildXref(none).trailer.len == 0
  doAssert rootOf(none & trailer("<</Root 1 0 R>>")) == toPdf(PdfRef(num: 1))

block unsupportedFiles:
  template unsupported(pdf, name: string) =
    try:
      discard rebuildXref(pdf)
      doAssert false, "rebuilt, expected: " & name
    except PdfUnsupportedError as error:
      doAssert error.feature == name

  let one = Head & obj(1, Catalog)
  let objects = obj(2, stream("x").replace("<<", "<</Type/ObjStm"))
  unsupported(one & objects, "object stream")
  unsupported(
    one & objects & obj(3, stream("x").replace("<<", "<</Type/XRef")),
    "cross-reference stream",
  )
  unsupported(one & trailer("<</Root 1 0 R/Encrypt 9 0 R>>"), "encryption")
  discard rebuildXref(one & trailer("<</Root 1 0 R/Encrypt null>>"))
  # Cut before its trailer, only the encryption dictionary tells. A trailer that still
  # names the catalog, but not the dictionary, does not make the file readable.
  let handler = one & obj(2, "<</Filter/Standard/V 1/R 2/O(o)/U(u)/P -4>>")
  unsupported(handler, "encryption")
  unsupported(handler & trailer("<</Root 1 0 R>>"), "encryption")
  unsupported(one & obj(2, "<</Filter/Standard/O(o)/U(u)>>"), "encryption")
  let pubsec = "<</Filter/Adobe.PubSec/V 1/SubFilter/adbe.pkcs7.s4>>"
  # The trailer leads to its dictionary, so the table is rebuilt, whatever protects the file.
  for lock in [pubsec, "<</Filter/Standard/V 1/R 2/O(o)/U(u)/P -4>>"]:
    let pdf = one & obj(2, lock) & trailer("<</Root 1 0 R/Encrypt 2 0 R>>")
    doAssert rebuildXref(pdf).trailer["Encrypt"] == toPdf(PdfRef(num: 2))
  # Any other dictionary is none of the standard handler, nor are those words in data.
  for body in [
    "<</Filter/Standard/R 4>>",
    "<</Filter/Standard/V 1/R 2/O(o)>>",
    "<</Filter/Standard/V 1/R 2/U(u)>>",
    "<</Filter/Adobe.PPKLite/V 1/R 2/O(o)/U(u)>>",
    "<</V 1/R 2/O(o)/U(u)>>",
    stream("x"),
    stream("<</Filter/Standard/V 1/R 2/O(o)/U(u)>>"),
  ]:
    doAssert rebuildXref(one & obj(2, body)).entries.len == 2, body
  # Not recognised, as docs/guide/reading.md says: without a trailer entry, the strings of a
  # file encrypted for certificates come back as they are stored.
  let stored = "\x01\xFEcipher"
  var r = openPdf(one & obj(2, "(" & stored & ")") & obj(3, pubsec))
  doAssert r.load(PdfRef(num: 2)) == toPdf(stored)

block cutLock:
  # The file ends inside its last object, which has the entry /Filter/Standard.
  let two = Head & obj(1, Catalog) & "2 0 obj\n"
  for lock in [
    "<</V 1/Filter\n /Standard", "<</Filter/Standard/O(o",
    "<</CF<</A 1>>/Filter/Standard/P -", "<</Filter/Standard/O(o)/U(u)>",
  ]:
    try:
      discard rebuildXref(two & lock)
      doAssert false, "rebuilt, expected: encryption"
    except PdfUnsupportedError as error:
      doAssert error.feature == "encryption"
  # The same words elsewhere, in files without a lock.
  const Words = "/Filter /Standard"
  for (body, count) in {
    "<</Subject(How " & Words & " works": 2, # In a string that is cut,
    "<</Subject(How " & Words & " works>>\nendobj\n": 2, # or not closed,
    "<</A 1 %" & Words & " works": 2, # in a comment,
    "<</Length 99>>\nstream\n<<" & Words: 2, # in a stream,
    "<</A<<" & Words: 2, # and as the entry of a dictionary inside this one.
    "<</Kids/Standard": 2,
    "/Standard": 2,
    # The header stands in the string or the stream of an object that is cut as well.
    "<</Subject(3 0 obj<<" & Words: 3,
    "<</Subject(3 0 obj<<" & Words & ">> it works": 3,
    "<</Length 99>>\nstream\n3 0 obj<<" & Words: 3,
  }:
    doAssert rebuildXref(two & body).entries.len == count, body

block positions:
  let pdf = obj(1, "(one)")
  # Without a header, positions count from the first byte.
  doAssert rebuildXref(pdf).base == 0
  doAssert rebuildXref(pdf).entryOf(1).offset == 0
  let table = rebuildXref("1 0 obj junk\n" & Head & pdf & "xref\n0 0\n")
  doAssert table.base == 13
  doAssert table.entryOf(1).offset == Head.len
  doAssert table.tables == @[13 + Head.len + pdf.len]
  doAssert rebuildXref("").entries.len == 0
  doAssert rebuildXref(Head & "no object").entries.len == 0

func closed(body: string, listed: openArray[(string, int)], rest = ""): string =
  ## Adds a table with the header lines and offsets given, and a trailer.
  result = body & "xref\n0 1\n0000000000 65535 f \n"
  for (first, offset) in listed:
    result.add first & " 1\n" & align($offset, 10, '0') & " 00000 n \n"
  result.add "trailer\n<</Size 9/Root 1 0 R" & rest & ">>\nstartxref\n" & $body.len &
    "\n%%EOF\n"

func soundFile(): string =
  ## A catalog, a string, streams with a direct and a later length, and an update.
  let body =
    Head & obj(1, "<</Type/Catalog/Pages 2 0 R>>") & obj(2, "(old\n1 0 obj)") &
    obj(3, stream("some data")) & obj(4, stream("more\n5 0 obj\ndata", "5 0 R")) &
    obj(5, "17")
  var listed: seq[(string, int)] = @[]
  for num in 1 .. 5:
    listed.add ($num, body.find("\n" & $num & " 0 obj\n<<") + 1)
  listed[1][1] = body.find("2 0 obj")
  listed[4][1] = body.rfind("5 0 obj")
  let one = closed(body, listed)
  let changed = one & obj(2, "(new)")
  closed(changed, {"2": one.len}, "/Prev " & $body.len)

proc checkWhole(pdf: string, notes: openArray[PdfNote], lineEnd = "\n") =
  ## Loads all that `soundFile` holds.
  var r = openPdf(pdf)
  doAssert r.resolve(r.trailer["Root"]).dictVal["Pages"] == toPdf(PdfRef(num: 2))
  doAssert r.load(PdfRef(num: 2)) == toPdf("new")
  doAssert r.load(PdfRef(num: 3)).streamData == "some data"
  let more = r.load(PdfRef(num: 4)).streamData
  doAssert more == "more\n5 0 obj\ndata".replace("\n", lineEnd), more.escape
  doAssert r.load(PdfRef(num: 5)) == toPdf(17)
  doAssert r.load(PdfRef(num: 6)).kind == pkNull
  doAssert r.notes == @notes, $r.notes

const
  Unreadable = PdfNote(what: nkRebuiltUnreadable)
  Misplaced = PdfNote(what: nkRebuiltMisplaced)

block soundFileIsNotScanned:
  checkWhole(soundFile(), [])
  privateAccess(PdfReader)
  var r = openPdf(soundFile())
  for num in 0'i32 .. 6:
    discard r.load(PdfRef(num: num))
  doAssert not r.scanned

block wordsInASoundFile:
  # Those words in stream data are not an encryption dictionary, and a closed file
  # is not scanned.
  privateAccess(PdfReader)
  let words = "<</Filter/Standard/V 1/R 2/O(o)/U(u)>> /Adobe.PubSec"
  let body = Head & obj(1, Catalog) & obj(2, stream(words))
  var held = openPdf(closed(body, {"1": Head.len, "2": body.find("2 0 obj")}))
  doAssert held.load(PdfRef(num: 2)).streamData == words
  doAssert held.notes.len == 0
  doAssert not held.scanned

block lineEndsChanged:
  # Every offset is wrong, and so is the length of the stream that holds a line end.
  checkWhole(
    soundFile().replace("\n", "\r\n"),
    [Unreadable, PdfNote(what: nkLengthWrong, num: 4)],
    "\r\n",
  )

block mailBeforeTheHeader:
  let mail = "From: a@example.org\r\nSubject: 3 0 obj (\r\n" & repeat("x: y\r\n", 76)
  let pdf = soundFile()
  doAssert mail.len in 495 .. 505
  # Offsets that count from the header are right as they are.
  checkWhole(mail & pdf, [])
  # They count from the first byte when the file was written with the mail.
  var shifted = pdf
  for keyword in ["startxref\n", "/Prev "]:
    var pos = shifted.find(keyword)
    while pos >= 0:
      let first = pos + keyword.len
      var last = first
      while shifted[last] in {'0' .. '9'}:
        inc last
      let moved = parseInt(shifted[first ..< last]) + mail.len
      shifted = shifted[0 ..< first] & $moved & shifted[last .. ^1]
      pos = shifted.find(keyword, first)
  checkWhole(mail & shifted, [Unreadable])
  # More than a kilobyte hides the header.
  checkWhole(mail & mail & mail & pdf, [Unreadable])

block lastKilobyteMissing:
  var body = Head & obj(1, Catalog)
  var listed = @{"1": Head.len}
  for num in 2 .. 200:
    listed.add ($num, body.len)
    body.add obj(num, "(text " & $num & ")")
  let pdf = closed(body, listed)
  for lost in [1024, 9_000]:
    let cut = pdf[0 .. ^(lost + 1)]
    var r = openPdf(cut)
    doAssert r.trailer["Root"] == toPdf(PdfRef(num: 1))
    var whole = 0
    for num in 2 .. 200:
      if cut.contains("(text " & $num & ")\nendobj"):
        inc whole
        doAssert r.load(PdfRef(num: int32(num))) == toPdf("text " & $num)
    doAssert whole == (if lost == 1024: 199 else: whole) and whole > 50
    doAssert r.notes == @[Unreadable]

block newerTableIsGarbage:
  let pdf = soundFile()
  let table = pdf.rfind("\nxref\n") + 1
  let trailer = pdf.rfind("trailer")
  for garbage in ["\x01\xFE(((\x00%", "xref\n0 9\n("]:
    checkWhole(pdf[0 ..< table] & garbage & "\n" & pdf[trailer .. ^1], [Unreadable])
  # So long a number passes a limit.
  checkWhole(
    pdf[0 ..< table] & repeat('9', PdfLimits().maxNumberBytes + 1) & "\n" &
      pdf[trailer .. ^1],
    [PdfNote(what: nkRebuiltTooLarge)],
  )
  # The trailer is gone as well, and the older one leads to the same catalog.
  let mark = pdf.rfind("startxref")
  checkWhole(pdf[0 ..< table] & "garbage\n" & pdf[mark .. ^1], [Unreadable])

block hiddenHeaders:
  # In a string, a comment and an embedded file.
  let hidden =
    obj(6, "(1 0 obj\n(x)\nendobj\n)") & "% 1 0 obj (x) endobj\n" &
    obj(7, stream(Embedded))
  var r = openPdf(Head & obj(1, Catalog) & hidden)
  doAssert r.load(PdfRef(num: 1)).dictVal.len == 1
  doAssert r.load(PdfRef(num: 7)).streamData == Embedded
  doAssert r.load(PdfRef(num: 9)).kind == pkNull
  doAssert r.notes == @[Unreadable]

func withPlace(pdf: string, num, offset: int): string =
  ## Another offset in the first entry of an object.
  let line = pdf.find("\n" & $num & " 1\n") + 1 + len($num & " 1\n")
  pdf[0 ..< line] & align($offset, 10, '0') & pdf[line + 10 .. ^1]

block oneEntryLies:
  let pdf = soundFile()
  for place in [3, pdf.find("3 0 obj"), 99_999]:
    checkWhole(pdf.withPlace(1, place), [Misplaced])
  # So long a number is no object header either, though it passes a limit.
  let body = Head & obj(1, Catalog) & "% " & repeat('9', 90) & "\n"
  var long = openPdf(closed(body, {"1": body.find("99")}))
  doAssert long.load(PdfRef(num: 1)).kind == pkDict
  doAssert long.notes == @[Misplaced]
  # The entry of an object that only holds the length of a stream.
  var r = openPdf(pdf.withPlace(5, 3))
  doAssert r.load(PdfRef(num: 4)).streamData == "more\n5 0 obj\ndata"
  doAssert r.notes == @[Misplaced]

block filterThatIsNoEncryption:
  # A signature has a /Filter with /R and /V, and a hint stream a /Filter with /V.
  # Neither has the file refused, whether its table is lost or has one wrong entry.
  const
    Signature =
      "<</Type/Sig/Filter/Adobe.PPKLite/SubFilter/adbe.pkcs7.detached/R 65537/V 0>>"
    Hints = "<</Filter/FlateDecode/S 36/V 60/Length 3>>\nstream\nabc\nendstream"
  for part in [Signature, Hints]:
    let body = Head & obj(1, Catalog) & obj(2, part) & obj(3, "(three)")
    finds(body, (1, "1 0 obj"), (2, "2 0 obj"), (3, "3 0 obj"))
    let wrongEntry =
      closed(body, {"1": Head.len, "2": body.find("2 0 obj"), "3": Head.len})
    for (pdf, note) in {body: Unreadable, wrongEntry: Misplaced}:
      var r = openPdf(pdf)
      doAssert r.load(PdfRef(num: 3)) == toPdf("three")
      doAssert r.load(PdfRef(num: 2)).kind in {pkDict, pkStream}
      doAssert r.notes == @[note], $r.notes

block correctionLeavesTheOthers:
  let body =
    Head & obj(1, Catalog) & obj(2, "(first)") & obj(3, "(freed)") & obj(2, "(second)") &
    "4 1 obj\n(four)\nendobj\n"
  let pdf = closed(
    body,
    {
      "1": 3,
      "2": body.find("2 0 obj"),
      "4": body.find("4 1 obj"),
      "5": 3,
      "7": 3,
      "8": body.rfind("2 0 obj"),
    },
  )
  var r = openPdf(pdf)
  proc checkOthers(r: var PdfReader) =
    doAssert r.load(PdfRef(num: 2)) == toPdf("first"), "the table chose this one"
    doAssert r.load(PdfRef(num: 3)).kind == pkNull, "no entry leads to it"

  r.checkOthers()
  doAssert r.load(PdfRef(num: 1)).kind == pkDict
  r.checkOthers()
  # The file has these with another generation or not at all.
  for num in [4'i32, 5, 7]:
    for pass in 1 .. 2:
      doAssertRaises PdfSyntaxError:
        discard r.load(PdfRef(num: num))
  doAssert r.load(PdfRef(num: 4, gen: 1)).kind == pkNull
  doAssert r.notes == @[Misplaced]

block trailersThatWereReadDecide:
  # A tool that saves a file without its encryption can leave the dictionary behind.
  const Handler = "<</Filter/Standard/V 1/R 2/O(o)/U(u)/P -4>>"
  let body =
    Head & obj(1, "<</Type/Catalog>>") & obj(2, "(two)") & obj(3, Handler) &
    obj(4, "(four)")
  let at = [Head.len, body.find("2 0 obj"), body.find("3 0 obj"), body.find("4 0 obj")]
  # The table is sound and its trailer names no /Encrypt: the file opens as it is.
  var sound = openPdf(closed(body, {"1": at[0], "2": at[1], "3": at[2], "4": at[3]}))
  doAssert sound.load(PdfRef(num: 2)) == toPdf("two")
  doAssert sound.notes.len == 0
  # One wrong entry: the scan would refuse the file, so it corrects nothing and raises
  # nothing. The other objects load, and the wrong entry keeps its own error.
  var wrong = openPdf(closed(body, {"1": at[0], "2": at[1], "3": at[2], "4": 3}))
  doAssert wrong.load(PdfRef(num: 2)) == toPdf("two")
  doAssertRaises PdfSyntaxError:
    discard wrong.load(PdfRef(num: 4))
  doAssert wrong.load(PdfRef(num: 2)) == toPdf("two")
  doAssert wrong.notes.len == 0, $wrong.notes
  # Without tables the dictionary speaks: the scan cannot know it met every trailer.
  doAssertRaises PdfUnsupportedError:
    discard openPdf(body & "trailer\n<</Root 1 0 R>>\n")
  # A trailer of the chain that names /Encrypt refuses, also an older one.
  let old = closed(body, {"1": at[0], "2": at[1]}, "/Encrypt 3 0 R")
  let update = old & obj(5, "(five)")
  let newest =
    update & "xref\n5 1\n" & align($old.len, 10, '0') & " 00000 n \n" &
    "trailer\n<</Size 9/Root 1 0 R/Prev " & $body.len & ">>\nstartxref\n" & $update.len &
    "\n%%EOF\n"
  doAssertRaises PdfUnsupportedError:
    discard openPdf(newest)

block nothingToCorrect:
  # A scan that finds nothing better, or refuses the file, leaves the first error.
  let body = Head & obj(1, Catalog) & obj(2, "(two)")
  let streams = body & obj(3, stream("x").replace("<<", "<</Type/ObjStm"))
  for (text, num) in [(body, 5), (streams, 2)]:
    var r = openPdf(closed(text, {$num: 3}))
    for pass in 1 .. 2:
      try:
        discard r.load(PdfRef(num: int32(num)))
        doAssert false, "loaded"
      except PdfSyntaxError as error:
        doAssert "expected a PDF object number" in error.msg, error.msg
    doAssert r.notes.len == 0

block streamReadBeforeTheCorrection:
  # The search already ends at the last endstream, so the first load has the whole data.
  # The correction still finds object 1, whose number the length names.
  let data = "a\nendstream\nendobj"
  let body = Head & obj(1, $data.len) & obj(3, stream(data, "1 0 R"))
  for limits in [PdfLimits(), PdfLimits(maxCachedBytes: 0)]:
    var r = openPdf(closed(body, {"2": Head.len, "3": body.find("3 0 obj")}), limits)
    doAssert r.load(PdfRef(num: 3)).streamData == data,
      "first load cut a quoted endstream"
    doAssertRaises PdfSyntaxError:
      discard r.load(PdfRef(num: 2))
    doAssert r.load(PdfRef(num: 3)).streamData == data

block boundsAfterTheCorrection:
  # The end of a cut stream is searched for up to the objects that the scan has found.
  let body = Head & "3 0 obj\n<<>>\nstream\nabc\n" & obj(4, "(four)")
  for limits in [PdfLimits(), PdfLimits(maxCachedBytes: 0)]:
    var r = openPdf(closed(body, {"3": Head.len, "4": 3}), limits)
    doAssert r.load(PdfRef(num: 3)).streamData == "abc\n4 0 obj\n(four)"
    doAssert r.load(PdfRef(num: 4)) == toPdf("four")
    doAssert r.load(PdfRef(num: 3)).streamData == "abc\n"

block filesWithoutAnObject:
  template refused(pdf, message: string) =
    try:
      discard openPdf(pdf)
      doAssert false, "opened"
    except PdfSyntaxError as error:
      doAssert message in error.msg, error.msg

  refused("", "no PDF header")
  refused(Head & "1 0 R trailer <</Root 1 0 R>>", "no startxref")
  refused(Head & "startxref\n99999\n%%EOF", "lies outside the file")
  # Object streams are refused by name when the table is damaged.
  try:
    discard openPdf(Head & obj(1, stream("x").replace("<<", "<</Type/XRef")))
    doAssert false, "opened"
  except PdfUnsupportedError as error:
    doAssert error.feature == "cross-reference stream"

proc scanned(pdf: string): int =
  ## How many bytes the scan of the file goes over, those read again included.
  let before = scannedBytes
  discard rebuildXref(pdf)
  result = scannedBytes - before

block growth:
  # Twice the input is twice the work. Quadratic work would be four times it.
  for (name, part) in {
    "objects": "1 0 obj <</A 1>> endobj ",
    "headers": "1 0 obj ",
    "strings that are not closed": "1 0 obj ( ",
    "strings that are not closed before endobj": "1 0 obj ( endobj ",
    "strings that hold endobj": "1 0 obj (endobj) endobj ",
    "arrays that are not closed": "1 0 obj [ ",
    "streams without an end": "1 0 obj <<>>stream\nabc ",
    "streams with an end that no endobj follows": "1 0 obj <<>>stream\na endstream ",
    "embedded files without an end": "1 0 obj <<>>stream\n%PDF-%%EOF\n",
    "embedded files that are cut": "1 0 obj<<>>stream\n%PDF-\nendstream endobj\n",
    "streams after a comment": "1 0 obj <<>>%\nstream\nabc ",
    "streams with a length that is lost":
      "1 0 obj <</Length 2 0 R>>stream\nabc endstream endobj ",
    "words that only start as endstream": "1 0 obj<<>>stream\nx endstreamX ",
    "trailers": "trailer <</Root 1 0 R>> ",
    "trailers that are not closed": "trailer <</A( ",
    "one line of comment": "% 1 0 obj ",
    "ends of a stream": "endstream ",
  }:
    let work = [scanned(repeat(part, 1_000)), scanned(repeat(part, 2_000))]
    doAssert work[1] < 3 * work[0] + 100, name & " grow too fast: " & $work

block oneScanForAFile:
  # Many entries that lead nowhere have the file scanned once.
  const Count = 300
  var table = "xref\n1 " & $Count & "\n"
  for num in 1 .. Count:
    table.add "0000000003 00000 n \n"
  let body = Head & obj(Count + 1, Catalog)
  let pdf = body & table & "trailer\n<<>>\nstartxref\n" & $body.len & "\n%%EOF\n"
  let once = pdf.scanned
  var r = openPdf(pdf)
  let before = scannedBytes
  for num in 1 .. Count:
    doAssertRaises PdfSyntaxError:
      discard r.load(PdfRef(num: int32(num)))
  doAssert scannedBytes - before == once, $(scannedBytes - before, once)

block memoryInStepWithTheFile:
  let before = getMaxMem()
  let pdf = repeat("1 0 obj ", 100_000)
  discard rebuildXref(pdf)
  doAssert getMaxMem() - before < 30 * pdf.len
