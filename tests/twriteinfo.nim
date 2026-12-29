## What a written file says about itself, read back by `documentInfo` and by other
## programs. A program that is absent is skipped, except on Linux with CI set, where that
## fails.
##
## Each of these was removed alone and made this file fail: the `pdfDate` of `modified`;
## the copy of `about` that a refused call leaves; the escape of `<`, of `&` and of a
## carriage return; `x-default`; `needsPacket`, once always true; the refusal of each
## character that XML cannot hold; the check of the tag, of UTF-8 and of the year; quoting
## a later author that starts with `&`, or is the word `and` (`and` alone too, `andrea`
## not); the field name on a refused date; a subtag after `x` or `i`; a subtag of at least
## 2 characters; `x` and `i` in either case; the last subtag needing 2 letters unless it
## follows `x`; the 2 letters after a one-letter subtag other than `x`, so that `en-a-b-cc`
## and `en-u-x-a` fail; `x` as the first part, and a later `x`, each letting the part after
## it be one letter. A one-letter subtag that opens an extension or follows `x` was
## refused, so `en-u-co-phonebk`, `de-x-own`, `de-DE-x-a` and `x-a` failed before that was
## allowed.

import
  std/
    [assertions, options, os, osproc, random, sha1, strutils, tempfiles, times, unicode]
import nimPDFio
import nimPDFio/textstring
import nimPDFio/doc/[infojoin, xmp]

let
  made = dateTime(2024, mMar, 15, 10, 20, 30, zone = utc())
  eastOfUtc = newTimezone(
    "+02:00",
    proc(t: Time): ZonedTime =
      ZonedTime(time: t, utcOffset: -7200),
    proc(t: Time): ZonedTime =
      ZonedTime(time: t - initDuration(hours = 2), utcOffset: -7200),
  )
  changed = dateTime(2025, mJan, 2, 1, 4, 5, zone = eastOfUtc) # 2025-01-01T23:04:05Z

proc written(d: var PdfDocument): string =
  d.addPage(PageA4, "")
  d.finish()
  d.take()

proc readBack(
    bytes: string
): tuple[info: DocumentInfo, packet: XmpFields, raw: string] =
  var r = openPdf(bytes)
  result.info = r.documentInfo
  result.raw = r.xmpPacket
  result.packet = parseXmp(result.raw)
  doAssert r.notes.len == 0, $r.notes
  doAssert result.packet.faults == {}, $result.packet.faults

proc checkFields(
    info: DocumentInfo,
    packet: XmpFields,
    title, author, subject, keywords, creator: string,
) =
  for (got, inPacket, expected, field) in [
    (info.title, packet.title, title, ifTitle),
    (info.author, packet.authors.join("; "), author, ifAuthor),
    (info.subject, packet.subject, subject, ifSubject),
    (info.keywords, packet.keywords, keywords, ifKeywords),
    (info.creator, packet.creatorTool, creator, ifCreator),
  ]:
    doAssert got == expected, $field & ": " & got
    doAssert inPacket == expected, $field & " in the packet: " & inPacket
    doAssert info.origins[field] == (if expected.len > 0: ipInfo else: ipNowhere),
      $field

block everyFieldComesBack:
  var d = initPdfDocument("Plan", made)
  d.setInfo(
    authors = @["Ann Lee", "", "  ", "Bo Ek"],
    subject = "Roads",
    keywords = "map, road",
    creator = "planner 2",
    language = "de-CH",
    modified = changed,
  )
  let (info, packet, raw) = d.written.readBack
  checkFields(info, packet, "Plan", "Ann Lee; Bo Ek", "Roads", "map, road", "planner 2")
  doAssert packet.authors == @["Ann Lee", "Bo Ek"]
  doAssert info.language == "de-CH"
  doAssert info.producer == "" and info.origins[ifProducer] == ipNowhere
  doAssert info.created.text == "D:20240315102030Z", info.created.text
  doAssert info.modified.text == "D:20250101230405Z", info.modified.text
  doAssert info.origins[ifCreated] == ipInfo and info.origins[ifModified] == ipInfo
  doAssert packet.created.text == "2024-03-15T10:20:30Z"
  doAssert packet.modified.text == "2025-01-01T23:04:05Z"
  doAssert raw.startsWith("<?xpacket begin=\"\u{FEFF}\"")
  doAssert "<dc:title><rdf:Alt>\n<rdf:li xml:lang=\"x-default\">Plan<" in raw
  doAssert "<dc:description><rdf:Alt>\n<rdf:li xml:lang=\"x-default\">" in raw
  doAssert "<dc:language><rdf:Bag>\n<rdf:li>de-CH</rdf:li>" in raw
  doAssert "Producer" notin raw

block theStreamIsMetadataAndNotPacked:
  var d = initPdfDocument(compressionLevel = 9)
  d.setInfo(subject = "x".repeat(1000))
  let bytes = d.written
  doAssert "/Type/Metadata/Subtype/XML/Length " in bytes
  doAssert "x".repeat(1000) & "</rdf:li>" in bytes

block aFileOfBeforeDoesNotChange:
  for (title, date, hash) in [
    ("", false, "00C7B26CDCFB6A9DC3076F6B2364656E757AAC98"),
    ("Report", false, "B47F55AF1769302F2C3274C521CA70B67C52CAF3"),
    ("Report", true, "763C8E26D3A0BFEAEB812639200E1859F25EA641"),
  ]:
    for isCalled in [false, true]:
      var d =
        if date:
          initPdfDocument(title, made)
        else:
          initPdfDocument(title)
      if isCalled:
        d.setInfo(authors = @[" "], modified = default(DateTime))
      d.addPage(PageA4, "0 0 m 1 1 l S")
      d.finish()
      doAssert $secureHash(d.take()) == hash, title & " " & $date & " " & $isCalled

block oddText:
  for text in [
    "<&>\"' ]]> &amp;",
    "a\r\nb\rc\nd\te",
    "🗺 map",
    "خريطة الطرق",
    "x".repeat(100_000),
    "é".repeat(100_000),
  ]:
    var d = initPdfDocument(text)
    d.setInfo(authors = @[text], subject = text, keywords = text, creator = text)
    let (info, packet, _) = d.written.readBack
    checkFields(info, packet, text, text, text, text, text)

proc refusal(d: var PdfDocument, field, text: string): string =
  result = ""
  try:
    case field
    of "author":
      d.setInfo(authors = @["fine", text])
    of "subject":
      d.setInfo(subject = text)
    of "keywords":
      d.setInfo(keywords = text)
    of "creator":
      d.setInfo(creator = text)
    else:
      d.setInfo(language = text)
  except PdfValueError as e:
    result = e.msg

block refusedCallsChangeNothing:
  var plain = initPdfDocument("Kept")
  let expected = plain.written
  var d = initPdfDocument("Kept")
  for field in ["author", "subject", "keywords", "creator"]:
    for code in [0, 1, 8, 11, 12, 14, 31, 0xfffe, 0xffff]:
      let message = d.refusal(field, "a" & $Rune(code))
      doAssert message == "PDF " & field & ": U+" & toHex(code, 4) & " cannot be in XMP",
        field & " " & $code & ": " & message
    doAssert d.refusal(field, "a\xff").startsWith("PDF " & field & ": invalid UTF-8"),
      field
    doAssert d.refusal(field, "a\eb").startsWith("PDF " & field & ": U+001B"), field
  for tag in [
    "german", " ", "de CH", "de-", "-CH", "de_CH", "d", "de-abcdefghi", "x", "i", "X",
    "I", "de-a", "zh-Hant-a", "en-x", "en-a-b-cc", "en-u-x-a",
  ]:
    doAssert d.refusal("language", tag) == "PDF language is no tag such as de-CH", tag
  var dateMessage = ""
  try:
    d.setInfo(subject = "s", modified = dateTime(10000, mJan, 1, zone = utc()))
  except PdfValueError as e:
    dateMessage = e.msg
  doAssert dateMessage == "PDF modified: PDF date out of range: year 10000", dateMessage
  doAssert d.written == expected

block tags:
  for tag in [
    "de", "gsw", "de-CH", "zh-Hant-TW", "es-419", "x-own", "i-klingon", "X-private",
    "I-klingon", "en-u-co-phonebk", "de-x-own", "de-DE-x-a", "x-a", "en-a-bb-cc",
  ]:
    var d = initPdfDocument()
    d.setInfo(language = tag)
    doAssert d.written.readBack.info.language == tag

proc randomName(rng: var Rand): string =
  const Core = ["a", "Z", "&", "and", ";", ",", "\"", "'", "Co", "and Partners", "& Co"]
  result = Core[rng.rand(Core.high)]
  for i in 0 ..< rng.rand(3):
    result.add Core[rng.rand(Core.high)]
  result = " ".repeat(rng.rand(3)) & result & " ".repeat(rng.rand(3))

block aLaterNameThatJoins:
  var d = initPdfDocument("T")
  d.setInfo(authors = @["Ann", "& Co", "and Partners"])
  var r = openPdf(d.written)
  let info = r.documentInfo
  let packet = parseXmp(r.xmpPacket)
  doAssert r.notes.len == 0, $r.notes
  doAssert sameAuthors(info.author, packet.authors), info.author
  doAssert packet.authors == @["Ann", "& Co", "and Partners"]

block andIsAWordOnly:
  # `and` is quoted in /Info only as a word of its own: "andrea rossi" is not, "and Bo"
  # and "and" are, since a viewer would read them as a join.
  var d = initPdfDocument("T")
  d.setInfo(authors = @["Ann", "andrea rossi", "and Bo", "and"])
  var r = openPdf(d.written)
  doAssert r.documentInfo.author == "Ann; andrea rossi; \"and Bo\"; \"and\"",
    r.documentInfo.author

block authorsComeBack:
  # A later name that starts with `&`, or is the word `and`, is quoted in /Info, or documentInfo
  # notes that the authors differ. 500 lists, each of 1 to 5 names.
  var rng = initRand(11)
  for n in 0 ..< 500:
    var names: seq[string] = @[]
    for i in 0 ..< rng.rand(1 .. 5):
      names.add rng.randomName
    var d = initPdfDocument("T")
    d.setInfo(authors = names)
    var r = openPdf(d.written)
    let info = r.documentInfo
    let packet = parseXmp(r.xmpPacket)
    doAssert r.notes.len == 0, $names & " " & $r.notes
    doAssert sameAuthors(info.author, packet.authors), $names & " -> " & info.author
    var kept: seq[string] = @[]
    for name in names:
      if not name.isEmptyOrWhitespace:
        kept.add name
    doAssert packet.authors == kept, $packet.authors & " vs " & $kept
    doAssert info.origins[ifAuthor] == ipInfo

block theTitleOfTheStartMustFitThePacket:
  var d = initPdfDocument("a\x01")
  var message = ""
  try:
    d.setInfo(creator = "c")
  except PdfValueError as e:
    message = e.msg
  doAssert message == "PDF title: U+0001 cannot be in XMP", message
  var plain = initPdfDocument("a\x01")
  doAssert d.written == plain.written

block setTwice:
  var d = initPdfDocument("Kept")
  d.setInfo(authors = @["A", "B"], keywords = "k")
  d.addPage(PageA4, "")
  d.setInfo(authors = @["C"], modified = made)
  d.setInfo()
  let (info, packet, _) = d.written.readBack
  checkFields(info, packet, "Kept", "C", "", "k", "")
  doAssert info.created.text == "" and packet.created.text == ""
  doAssert info.modified.text == "D:20240315102030Z"

block changedBeforeMade:
  var d = initPdfDocument(creationDate = changed)
  d.setInfo(modified = made)
  let info = d.written.readBack.info
  doAssert info.created.text == "D:20250101230405Z"
  doAssert info.modified.text == "D:20240315102030Z"

block afterFinish:
  var d = initPdfDocument()
  discard d.written
  doAssertRaises(AssertionDefect):
    d.setInfo(subject = "late")

block report:
  var r = initReport(PageA4, "Sheet")
  r.paragraph("text")
  r.document.setInfo(authors = @["Ann"], language = "en")
  r.finish()
  let (info, packet, _) = r.take().readBack
  checkFields(info, packet, "Sheet", "Ann", "", "", "")
  doAssert info.language == "en"

proc program(name: string): string =
  result = findExe(name)
  if result.len == 0:
    when defined(linux):
      doAssert not existsEnv("CI"), name & " is absent on Linux CI"
    echo "skipped: no ", name

proc run(command: openArray[string]): string =
  let (output, status) = execCmdEx(quoteShellCommand(command))
  doAssert status == 0, command[0] & ": " & output
  output

# Reads each packet of the files with Python's XML parser and prints every text, in
# hexadecimal, a line a file.
const ReadPackets = """
import sys, xml.dom.minidom
for path in sys.argv[1:]:
    with open(path, 'rb') as f:
        dom = xml.dom.minidom.parseString(f.read())
    texts = []
    for name in ['dc:title', 'dc:creator', 'dc:description', 'pdf:Keywords', 'xmp:CreatorTool']:
        element = dom.getElementsByTagName(name)[0]
        entries = element.getElementsByTagName('rdf:li') or [element]
        for entry in entries:
            entry.normalize()
            texts.append(entry.firstChild.data.encode('utf-8').hex())
    print(' '.join(texts))
"""

proc randomText(rng: var Rand): string =
  const Signs = [
    "a", "Z", " ", "<", ">", "&", "\"", "'", "]]>", "\r", "\n", "\t", "é", "€", "ع",
    "🗺", "\u{85}", "\u{2028}", "\u{FEFF}", ";", ",",
  ]
  result = "a" # So that no name is blank.
  for i in 0 ..< rng.rand(20):
    result.add Signs[rng.rand(Signs.high)]

block otherPrograms:
  let dir = createTempDir("twriteinfo", "")
  defer:
    removeDir(dir)
  var d = initPdfDocument("Plan é€")
  d.setInfo(
    authors = @["Ann", "Bo"],
    subject = "Roads <&>",
    keywords = "map",
    creator = "planner",
    modified = made,
  )
  let file = dir / "one.pdf"
  writeFile(file, d.written)
  let pdfinfo = program("pdfinfo")
  if pdfinfo.len > 0:
    let shown = run([pdfinfo, "-enc", "UTF-8", file])
    for line in [
      "Title:           Plan é€", "Author:          Ann; Bo",
      "Subject:         Roads <&>", "Keywords:        map", "Creator:         planner",
      "Metadata Stream: yes",
    ]:
      doAssert line in shown, shown
    doAssert "<rdf:li>Bo</rdf:li>" in run([pdfinfo, "-meta", file])
  let mutool = program("mutool")
  if mutool.len > 0:
    let shown = run([mutool, "show", file, "trailer/Root/Metadata/Subtype"])
    doAssert shown.strip == "/XML", shown
  let python = program("python3")
  if python.len > 0:
    var
      rng = initRand(7)
      command = @[python, "-I", "-c", ReadPackets]
      expected: seq[string]
    for i in 0 ..< 200:
      var texts: seq[string]
      for j in 0 ..< 6:
        texts.add rng.randomText
      var d = initPdfDocument(texts[0])
      d.setInfo(
        authors = @[texts[1], texts[2]],
        subject = texts[3],
        keywords = texts[4],
        creator = texts[5],
      )
      var r = openPdf(d.written)
      let path = dir / $i & ".xml"
      writeFile(path, r.xmpPacket)
      command.add path
      var line: seq[string]
      for text in texts:
        line.add text.toHex.toLowerAscii
      expected.add line.join(" ")
    doAssert run(command).strip.splitLines == expected
