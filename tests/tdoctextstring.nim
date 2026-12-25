## First failed with the text module missing. Removing individual byte bounds,
## scalar checks or mark disambiguation breaks the cases below.
## Dates first failed without PdfDate, then with digit, offset and range checks removed.
## An impossible date did not say which field was wrong.
## Z00'00', hours-only offsets and trailing white space or NUL first raised PdfSyntaxError.
## Removing a Z-zero check, a Z apostrophe check, the hours-only sign or apostrophe check,
## or trailing-byte trimming breaks the date cases below.
## Language marks first stayed in the text unless they held two or four ASCII letters.
## Not flagging an unclosed ESC, or letting the encoder write one, breaks the ESC cases.
## Deleting each mark from the text in place, a copy a mark, hangs manyEscapes.
## Compact and colon offsets first raised PdfSyntaxError. Removing the upper low-surrogate
## bound consumes U+E000 after an unpaired high surrogate.
## Dropping signed-offset separator or minute checks accepts malformed dates.
## Leading blanks, ISO dates and years written as 19 and 100 first raised PdfSyntaxError,
## and the year 0 did not. formatPdfDate writes the year 0, which parse refuses.
## Removing a mark an ISO date needs, or the length that a year
## such as 19100 needs behind it, breaks otherSpellings or invalidDates.
## A date that ends before yearEnd's scan, such as 191, first raised IndexDefect
## ("index out of bounds"). Removing the length check before that skipWhile brings it back.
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
  for s in ["þÿX", "ÿþX", "ï»¿X", "\u00ad", "\u007f", "\u009f", "�"]:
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
    ("A\een\eB", "AB", false),
    ("A\efrCA\eB", "AB", false),
    ("A\een-US\eB", "AB", false),
    ("A\eeng\eB", "AB", false),
    ("A\eprice 100\eB", "AB", false),
    ("A\e中é\eB", "AB", false),
    ("A\e\eB", "AB", false),
    ("\een\eA\efrCA\eB", "AB", false),
    ("\een\e\efrCA\eB", "B", false),
    ("A\een\e", "A", false),
    ("\een\e", "", false),
    ("\eAB", "AB", true),
    ("A\eB", "AB", true),
    ("AB\e", "AB", true),
    ("\e", "", true),
    ("A\een\eB\eC", "ABC", true),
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
    for (encoding, raw) in [
      ("UTF-16BE", be), ("UTF-16LE", le), ("UTF-8", "\xef\xbb\xbf" & source)
    ]:
      doAssert decodeTextString(raw) == DecodedText(text: expected, repaired: repaired),
        encoding & " language marks in " & source.escape

block rawByteLanguageMarks:
  # Some files hold the codes as single bytes, even in UTF-16.
  for code in ["en", "enUS"]:
    doAssert decodeTextString("\xfe\xff\0\e" & code & "\0\e\0B") ==
      DecodedText(text: "B"), "UTF-16BE mark of the bytes " & code
    doAssert decodeTextString("\xff\xfe\e\0" & code & "\e\0B\0") ==
      DecodedText(text: "B"), "UTF-16LE mark of the bytes " & code

block repairsAroundLanguageMarks:
  let repaired = DecodedText(text: "�B", repaired: true)
  for raw in [
    "\xfe\xff\xdc\0\0\e\0e\0n\0\e\0B", "\xff\xfe\0\xdc\e\0e\0n\0\e\0B\0",
    "\xef\xbb\xbf\xff\een\eB",
  ]:
    doAssert decodeTextString(raw) == repaired, "a mark must keep an earlier repair"
  for raw in [
    "\xfe\xff\0\e\xdc\0\0\e\0B", "\xff\xfe\e\0\0\xdc\e\0B\0", "\xef\xbb\xbf\e\xff\eB"
  ]:
    doAssert decodeTextString(raw) == DecodedText(text: "B", repaired: true),
      "unreadable bytes inside a mark must be flagged"

block pdfDocHasNoEscape:
  doAssert decodeTextString("A\een\eB") == DecodedText(text: "A˙en˙B")

block manyEscapes:
  for (mark, esc) in [
    ("\xfe\xff", "\0\e"), ("\xff\xfe", "\e\0"), ("\xef\xbb\xbf", "\e")
  ]:
    let closed = mark & esc.repeat(3_000_000 div esc.len)
    doAssert decodeTextString(closed) == DecodedText()
    doAssert decodeTextString(closed & esc) == DecodedText(repaired: true)

block encoderRefusesEscape:
  for (text, at) in [("\e", 0), ("A\eB", 1), ("A\een\eB", 1), ("中\e", 3)]:
    var message = ""
    try:
      discard encodeTextString(text)
    except PdfValueError as error:
      message = error.msg
    doAssert message.startsWith("U+001B at byte " & $at & " "),
      "encoding " & text.escape & " gave the message " & message.escape

block roundTrips:
  var rng = initRand(1234)
  for i in 0 ..< 1000:
    var s = ""
    for j in 0 ..< rng.rand(48):
      let n = rng.rand(0x10ffff)
      if n notin 0xd800 .. 0xdfff and n != ord('\e'):
        s.add Rune(n)
    doAssert decodeTextString(encodeTextString(s)) == DecodedText(text: s)

block fuzzSeeds:
  for seed in DocTextSeeds:
    checkDocText(seed)

block dateShapes:
  let full = PdfDate(year: 2024, month: 2, day: 29, hour: 15, minute: 6, second: 7)
  let local = "20240229150607"
  for (value, expected) in [
    ("2024", PdfDate(year: 2024, precision: dpYear)),
    ("202402", PdfDate(year: 2024, month: 2, precision: dpMonth)),
    ("20240229", PdfDate(year: 2024, month: 2, day: 29, precision: dpDay)),
    ("2024022915", PdfDate(year: 2024, month: 2, day: 29, hour: 15, precision: dpHour)),
    (
      "202402291506",
      PdfDate(year: 2024, month: 2, day: 29, hour: 15, minute: 6, precision: dpMinute),
    ),
    (local, full),
  ]:
    for prefix in ["", "D:"]:
      let date = parsePdfDate(prefix & value)
      doAssert date == expected
      # All fields are written, so the date read back is exact to the second.
      var written = date
      written.precision = dpSecond
      doAssert parsePdfDate(formatPdfDate(date)) == written
  doAssert formatPdfDate(PdfDate(year: 9)) == "D:00090101000000"
  doAssert formatPdfDate(PdfDate(year: 0)) == "D:00000101000000"
  doAssertRaises PdfSyntaxError:
    discard parsePdfDate(formatPdfDate(PdfDate(year: 0)))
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
  doAssert parsePdfDate("2024" & trail) == PdfDate(year: 2024, precision: dpYear)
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

block otherSpellings:
  let day = PdfDate(year: 2024, month: 3, day: 15, precision: dpDay)
  var time = PdfDate(year: 2024, month: 3, day: 15, hour: 12, minute: 30, second: 45)
  time.offsetMinutes = some(60)
  for prefix in ["", " ", "\0\t\v\n\f\r ", "D:", " D:"]:
    doAssert parsePdfDate(prefix & "20240315") == day, prefix
    doAssert parsePdfDate(prefix & "2024-03-15") == day, prefix
    doAssert parsePdfDate(prefix & "2024-03") ==
      PdfDate(year: 2024, month: 3, precision: dpMonth), prefix
    doAssert parsePdfDate(prefix & "2024-03-15T12:30:45+01:00") == time, prefix
    doAssert parsePdfDate(prefix & "2024-03-15 12:30:45.999+01:00\n") == time, prefix
  time.offsetMinutes = none(int)
  time.second = 0
  time.precision = dpMinute
  doAssert parsePdfDate("2024-03-15T12:30") == time
  doAssert parsePdfDate("2024-03-15T12:30+01:00").precision == dpMinute
  time.second = 45
  time.precision = dpSecond
  doAssert parsePdfDate("2024-03-15T12:30:45.5").precision == dpSecond
  for (text, year) in [
    ("191000315123045", 2000), ("191240315123045", 2024), ("19100 0315123045", 2000)
  ]:
    time.year = year
    doAssert parsePdfDate(text) == time, text
  # Fourteen digits are a date of 1910, whatever program wrote them.
  time.year = 1910
  doAssert parsePdfDate("19100315123045") == time

block cutDates:
  # Every prefix of each form: a date or PdfSyntaxError, never a Defect.
  let forms = [
    "191", "D:191", "191 ", "1910", "191 0", "D:1910", "  191", "\0D:191",
    "D:191000315123045+01'00'", "D:19100 0315123045+01'00'",
    "D:19100031512304 5+01'00'", "191000315123045", "19100 0315123045",
    "D:20240229150607Z", "D:20240229150607+05'30'", "D:20240229150607+05:30",
    "D:20240229150607+05", "D:20240229150607Z00'00'", "20240229150607",
    "2024-03-15T12:30:45.999+01:00", "2024-03-15 12:30:45.999Z00'00'",
    "2024-03-15T12:30:45+01:00", " D:2024-03-15T12:30", "2024-03",
  ]
  for form in forms:
    for n in 0 .. form.len:
      let text = form[0 ..< n]
      try:
        discard parsePdfDate(text)
      except PdfSyntaxError:
        discard
      except Defect as error:
        doAssert false,
          "date " & text.escape & " raised " & $error.name & ": " & error.msg
  doAssert parsePdfDate("1910") == PdfDate(year: 1910, precision: dpYear)
  doAssert parsePdfDate("D:1910") == PdfDate(year: 1910, precision: dpYear)
  for text in ["191", "D:191", "191 ", "191 0", "  191", "\0D:191"]:
    doAssertRaises PdfSyntaxError:
      discard parsePdfDate(text)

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
    "20240101235959+24", "20240101235959+24'", "20240101235959 Z", "D: 20200101120000Z",
    "0000", "00000101000000", "19100", "1910003", "19100031512304", "1910003151230455",
    "19100  0315123045", "19990 0315123045", "191000315123060", "2024-3-15", "2024-03-",
    "2024-03/15", "2024-03-15T", "2024-03-15T12", "2024-03-15T12-30",
    "2024-03-15T12:30:", "2024-03-15T12:30:45.", "2024-03-15T12:30:60",
    "2024-03-15 T12:30", "2024-03-15Z", "2024-04-31", "0000-01-01", "20240101235959\0Z",
  ]:
    doAssertRaises PdfSyntaxError:
      discard parsePdfDate(value)
  for zone in [
    "X0530", "X05:30", "Z0000", "Z00:00", "+05X30", "+05:3", "+053X", "+2400", "+24:00",
    "+2360", "-23:60",
  ]:
    doAssertRaises PdfSyntaxError:
      discard parsePdfDate("D:20240229150607" & zone)
  for (value, field) in [
    ("20241301", "month 13"),
    ("20230229", "day 29"),
    ("20260230", "day 30"),
    ("2024010124", "hour 24"),
    ("202401012360", "minute 60"),
    ("20240101235960", "second 60"),
    ("20240101235959+24'00'", "UTC offset in minutes 1440"),
  ]:
    try:
      discard parsePdfDate(value)
      doAssert false, "accepted " & value
    except PdfSyntaxError as e:
      doAssert e.msg == "PDF date out of range: " & field, e.msg
  for (date, field) in [
    (PdfDate(year: 10000), "year 10000"),
    (PdfDate(year: 2026, month: 0), "month 0"),
    (PdfDate(year: 2026, month: 2, day: 30), "day 30"),
    (PdfDate(year: 1, hour: -1), "hour -1"),
    (PdfDate(year: 1, minute: 60), "minute 60"),
    (PdfDate(year: 1, second: 60), "second 60"),
    (PdfDate(year: 1, offsetMinutes: some(-1440)), "UTC offset in minutes -1440"),
  ]:
    try:
      discard formatPdfDate(date)
      doAssert false, "accepted " & field
    except PdfValueError as e:
      doAssert e.msg == "PDF date out of range: " & field, e.msg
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
