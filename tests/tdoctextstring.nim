## First failed with the text module missing. Removing individual byte bounds,
## scalar checks, mark disambiguation and escape handling breaks the cases below.
## Dates first failed without PdfDate, then with digit, offset and range checks removed.
## Z00'00', hours-only offsets and trailing white space or NUL first raised PdfSyntaxError.
## Removing a Z-zero check, a Z apostrophe check, the hours-only sign or apostrophe check,
## or trailing-byte trimming breaks the date cases below.
## The old UTF-16 escape truncation lost literal pairs, and marked UTF-8 kept language marks.
## Compact and colon offsets first raised PdfSyntaxError. Removing the upper low-surrogate
## bound consumes U+E000 after an unpaired high surrogate.
## Dropping signed-offset separator or minute checks accepts malformed dates.
import std/[assertions, options, random, strutils, unicode]
import nimPDFio/[limits, objects, textstring]
import ./fuzz/fdoctext

block annexD2:
  # ISO 32000-1, Annex D.2. Outside these rows the byte equals the scalar.
  let accents = "˘ˇˆ˙˝˛˚˜".toRunes
  let symbols =
    "�•†‡…—–ƒ⁄‹›−‰„“”‘’‚™ﬁﬂŁŒŠŸŽıłœšž�€".toRunes
  for b in 0 .. 255:
    let expected =
      case b
      of 24 .. 31:
        accents[b - 24]
      of 127 .. 160:
        symbols[b - 127]
      of 173:
        Rune(0xfffd)
      else:
        Rune(b)
    let raw = $char(b)
    let decoded = decodeTextString(raw)
    doAssert decoded.text == $expected, "wrong mapping at byte " & $b
    doAssert decoded.repaired == (b in [127, 159, 173]), "undefined byte flag"
    if not decoded.repaired:
      doAssert encodeTextString(decoded.text) == raw, "wrong inverse at byte " & $b

block marks:
  const be = "\xfe\xff"
  const le = "\xff\xfe"
  const utf8 = "\xef\xbb\xbf"
  for raw in ["", be, le, utf8]:
    doAssert decodeTextString(raw) == DecodedText()
  doAssert encodeTextString("") == ""
  doAssert encodeTextString("A😀") == be & "\0A\xd8\x3d\xde\0"
  doAssert decodeTextString(le & "A\0\x3d\xd8\0\xde").text == "A😀"
  doAssert decodeTextString(utf8 & "é中😀�") == DecodedText(text: "é中😀�")
  doAssert decodeTextString(be & "\0A\0\e\0e\0n\0\e\0B") == DecodedText(text: "AB")
  doAssert decodeTextString(le & "\e\0f\0r\0C\0A\0\e\0B\0").text == "B"
  doAssert decodeTextString(be & "\0\e\0B").text == "\eB"
  for s in ["þÿX", "ÿþX", "ï»¿X", "\u00ad", "\u007f", "\u009f", "�", "\u001b"]:
    doAssert encodeTextString(s)[0 .. 1] == be, "ambiguous encoding"
    doAssert decodeTextString(encodeTextString(s)) == DecodedText(text: s)
  for (raw, expected) in [
    ("\xd8\0", "�"),
    ("\xdc\0", "�"),
    ("\xd8\0\0A", "�A"),
    ("\xd8\0A", "��"),
    ("\0A\0", "A�"),
    ("\xff\xfd", "�"),
  ].items:
    doAssert decodeTextString(be & raw) ==
      DecodedText(text: expected, repaired: raw != "\xff\xfd"), "UTF-16 repair"
  for bad in [
    "\x80", "\xc0\x80", "\xc2", "\xe0\x80\x80", "\xed\xa0\x80", "\xf0\x80\x80\x80",
    "\xf4\x90\x80\x80", "\xf5\x80\x80\x80", "\xff", "\xe2\x82",
  ]:
    doAssertRaises PdfValueError:
      discard encodeTextString("中" & bad)
    let decoded = decodeTextString(utf8 & bad)
    doAssert decoded.repaired and decoded.text.runeAt(0) == Rune(0xfffd), "UTF-8 repair"
  doAssert decodeTextString(utf8 & "\xe2\x82A").text == "�A"

block highSurrogateBeforeBmp:
  for (encoding, raw) in [
    ("UTF-16BE", "\xfe\xff\xd8\0\xe0\0"), ("UTF-16LE", "\xff\xfe\0\xd8\0\xe0")
  ]:
    doAssert decodeTextString(raw) == DecodedText(text: "�\ue000", repaired: true),
      encoding & " must keep U+E000 after an unpaired high surrogate"

block languageMarks:
  for (source, expected, repaired) in [
    ("A\eprice 100\eB", "A\eprice 100\eB", true),
    ("A\efrCA\eB", "AB", false),
    ("\een\eA\efrCA\eB", "AB", false),
    ("A\een\e", "A", false),
    ("\een\e", "", false),
    ("A\eX\eB", "A\eX\eB", true),
    ("A\eeng\eB", "A\eeng\eB", true),
    ("A\eenUSA\eB", "A\eenUSA\eB", true),
    ("A\ee1\eB", "A\ee1\eB", true),
    ("A\eenC1\eB", "A\eenC1\eB", true),
    ("A\eéx\eB", "A\eéx\eB", true),
    ("A\e\eB", "A\e\eB", true),
    ("A\een", "A\een", false),
    ("A\e", "A\e", false),
    ("AB\eC", "AB\eC", false),
    ("\eB", "\eB", false),
    ("\e!?\een\eB", "\e!?B", true),
  ]:
    var be = "\xfe\xff"
    var le = "\xff\xfe"
    for rune in source.runes:
      let hi = char(int(rune) shr 8)
      let lo = char(int(rune) and 255)
      be.add hi
      be.add lo
      le.add lo
      le.add hi
    let decoded = DecodedText(text: expected, repaired: repaired)
    for (encoding, raw) in [
      ("UTF-16BE", be), ("UTF-16LE", le), ("UTF-8", "\xef\xbb\xbf" & source)
    ]:
      doAssert decodeTextString(raw) == decoded,
        encoding & " language marks in " & source.escape
    if expected == source:
      doAssert decodeTextString(encodeTextString(source)) == decoded,
        "literal ESC round trip for " & source.escape
  doAssert decodeTextString("\xef\xbb\xbf\xff\een\e") ==
    DecodedText(text: "�", repaired: true),
    "language mark must preserve an earlier repair"

block roundTrips:
  var rng = initRand(1234)
  for i in 0 ..< 1000:
    var s = ""
    for j in 0 ..< rng.rand(48):
      let n = rng.rand(0x10ffff)
      if n notin 0xd800 .. 0xdfff:
        s.add Rune(n)
    doAssert decodeTextString(encodeTextString(s)) == DecodedText(text: s)

block fuzzSeeds:
  for seed in DocTextSeeds:
    checkDocText(seed)

block dateShapes:
  let full = PdfDate(year: 2024, month: 2, day: 29, hour: 15, minute: 6, second: 7)
  let local = "20240229150607"
  for (value, expected) in [
    ("2024", PdfDate(year: 2024)),
    ("202402", PdfDate(year: 2024, month: 2)),
    ("20240229", PdfDate(year: 2024, month: 2, day: 29)),
    ("2024022915", PdfDate(year: 2024, month: 2, day: 29, hour: 15)),
    ("202402291506", PdfDate(year: 2024, month: 2, day: 29, hour: 15, minute: 6)),
    (local, full),
  ]:
    for prefix in ["", "D:"]:
      let date = parsePdfDate(prefix & value)
      doAssert date == expected
      doAssert parsePdfDate(formatPdfDate(date)) == date
  doAssert formatPdfDate(PdfDate(year: 9)) == "D:00090101000000"
  doAssert parsePdfDate("20000229").day == 29
  for (zone, minutes) in [
    ("Z", 0), ("+05'30'", 330), ("-00'45'", -45), ("+23'59", 1439)
  ]:
    var expected = full
    expected.offsetMinutes = some(minutes)
    for prefix in ["", "D:"]:
      doAssert parsePdfDate(prefix & local & zone) == expected
    let canonical =
      if zone == "+23'59":
        zone & "'"
      else:
        zone
    doAssert formatPdfDate(expected) == "D:" & local & canonical

block realOffsets:
  let utc = PdfDate(year: 2020, month: 1, day: 1, hour: 12, offsetMinutes: some(0))
  doAssert parsePdfDate("D:20200101120000Z00'00'") == utc
  doAssert parsePdfDate("20200101120000Z00'00") == utc
  doAssert formatPdfDate(utc) == "D:20200101120000Z"
  let full = PdfDate(year: 2024, month: 2, day: 29, hour: 15, minute: 6, second: 7)
  let local = "20240229150607"
  for (zone, minutes) in [
    ("Z00'00'", 0),
    ("Z00'00", 0),
    ("+02", 120),
    ("+02'", 120),
    ("-05", -300),
    ("-05'", -300),
    ("+00", 0),
    ("-00", 0),
    ("+00'", 0),
    ("-00'", 0),
    ("+00'00", 0),
    ("-00'00", 0),
    ("+00'00'", 0),
    ("-00'00'", 0),
  ]:
    var expected = full
    expected.offsetMinutes = some(minutes)
    for prefix in ["", "D:"]:
      doAssert parsePdfDate(prefix & local & zone) == expected, zone
  doAssert formatPdfDate(parsePdfDate(local & "+02")) == "D:" & local & "+02'00'"
  doAssert formatPdfDate(parsePdfDate(local & "-05'")) == "D:" & local & "-05'00'"
  doAssert formatPdfDate(parsePdfDate(local & "+00'00'")) == "D:" & local & "Z"
  let trail = " \0\t\v\n\f\r"
  doAssert parsePdfDate("2024" & trail) == PdfDate(year: 2024)
  doAssert parsePdfDate("D:20200101120000Z" & trail) == utc
  doAssert parsePdfDate(local & "Z00'00'" & trail) ==
    PdfDate(
      year: 2024,
      month: 2,
      day: 29,
      hour: 15,
      minute: 6,
      second: 7,
      offsetMinutes: some(0),
    )
  doAssert parsePdfDate(local & "+02" & trail).offsetMinutes == some(120)
  doAssert parsePdfDate(local & "+05'30'" & trail).offsetMinutes == some(330)
  doAssert parsePdfDate(local & "+23'59" & trail).offsetMinutes == some(1439)
  doAssertRaises PdfSyntaxError:
    discard parsePdfDate("D:20200101120000Z01'00'")
  doAssertRaises PdfSyntaxError:
    discard parsePdfDate("D:20200101120000Z00'01'")
  doAssertRaises PdfSyntaxError:
    discard parsePdfDate("D:20200101120000Z00'00X")
  doAssertRaises PdfSyntaxError:
    discard parsePdfDate("D:20200101120000Z00X00")
  doAssertRaises PdfSyntaxError:
    discard parsePdfDate("D:20200101120000Z02")
  doAssertRaises PdfSyntaxError:
    discard parsePdfDate("D:20200101120000+02X")
  doAssertRaises PdfSyntaxError:
    discard parsePdfDate("D:20200101120000+01'00X")

block compactAndColonOffsets:
  let local = "20240229150607"
  let trail = " \0\t"
  for (zone, minutes, canonical) in [
    ("+05:30", 330, "+05'30'"),
    ("+0530", 330, "+05'30'"),
    ("+0200", 120, "+02'00'"),
    ("-00:45", -45, "-00'45'"),
    ("-0045", -45, "-00'45'"),
    ("+00:00", 0, "Z"),
    ("-0000", 0, "Z"),
    ("+23:59", 1439, "+23'59'"),
    ("-2359", -1439, "-23'59'"),
  ]:
    for prefix in ["", "D:"]:
      for suffix in ["", trail]:
        let date = parsePdfDate(prefix & local & zone & suffix)
        doAssert date.offsetMinutes == some(minutes), zone
        doAssert formatPdfDate(date) == "D:" & local & canonical, zone
        doAssert parsePdfDate(formatPdfDate(date)) == date, zone

block invalidDates:
  for value in [
    "", "D:", "202", "2A24", "20240", "202400", "202413", "20240431", "19000229",
    "20230229", "20240100", "2024010124", "202401012360", "20240101235960",
    "20240101235959X", "20240101235959Z!", "20240101235959X01'00'",
    "20240101235959+01:00'", "20240101235959+24'00'", "20240101235959-01'60'",
    "20240101235959+01'0", "20240101235959+01'00X", "20240101235959+ab'00'",
    "20240101235959+01'00''", "20240101235959Z01'00'", "20240101235959Z00'01'",
    "20240101235959Z01'00", "20240101235959Z00'01", "20240101235959Z00'00X",
    "20240101235959Z00X00", "20240101235959Z00'00''", "20240101235959Z02",
    "20240101235959Z02'", "20240101235959+02X", "20240101235959+2", "20240101235959+2'",
    "20240101235959+24", "20240101235959+24'", "20240101235959 Z", " 20240101235959Z",
    "D: 20200101120000Z", "20240101235959\0Z",
  ]:
    doAssertRaises PdfSyntaxError:
      discard parsePdfDate(value)
  for zone in [
    "X0530", "X05:30", "Z0000", "Z00:00", "+05X30", "+05:3", "+053X", "+2400", "+24:00",
    "+2360", "-23:60",
  ]:
    doAssertRaises PdfSyntaxError:
      discard parsePdfDate("D:20240229150607" & zone)
  for date in [
    PdfDate(year: 10000),
    PdfDate(year: -1),
    PdfDate(year: 1, month: 13),
    PdfDate(year: 2023, month: 2, day: 29),
    PdfDate(year: 1, hour: -1),
    PdfDate(year: 1, offsetMinutes: some(low(int))),
    PdfDate(year: 1, offsetMinutes: some(1440)),
  ]:
    doAssertRaises PdfValueError:
      discard formatPdfDate(date)
