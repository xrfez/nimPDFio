## Converts PDF text strings and reads and writes PDF calendar dates.

include ./buildmode

import std/[options, parseutils, strutils, unicode]
import ./[limits, objects]

type DecodedText* = object ## Decoded PDF text and its repair status.
  text*: string ## Valid UTF-8.
  repaired*: bool
    ## Bytes that could not be read were replaced with U+FFFD, or an ESC (U+001B)
    ## that no later ESC closes was left out. A language mark alone does not set
    ## this. Unreadable bytes inside one do, although the mark is left out.

const
  BeMark = "\xfe\xff"
  LeMark = "\xff\xfe"
  Utf8Mark = "\xef\xbb\xbf"
  Invalid = -1
  # ISO 32000-1, Annex D.2
  PdfDoc = block:
    var codes: array[256, int]
    for b in 0 .. 255:
      codes[b] = b
    for i, n in [0x02d8, 0x02c7, 0x02c6, 0x02d9, 0x02dd, 0x02db, 0x02da, 0x02dc]:
      codes[24 + i] = n
    for i, n in [
      0x2022, 0x2020, 0x2021, 0x2026, 0x2014, 0x2013, 0x0192, 0x2044, 0x2039, 0x203a,
      0x2212, 0x2030, 0x201e, 0x201c, 0x201d, 0x2018, 0x2019, 0x201a, 0x2122, 0xfb01,
      0xfb02, 0x0141, 0x0152, 0x0160, 0x0178, 0x017d, 0x0131, 0x0142, 0x0153, 0x0161,
      0x017e, Invalid, 0x20ac,
    ]:
      codes[128 + i] = n
    codes[127] = Invalid
    codes[173] = Invalid
    codes

func nextUtf8(s: string, pos: var int): int =
  # Consume the maximal valid prefix of a broken sequence.
  let first = ord(s[pos])
  inc pos
  var low = 0x80
  var high = 0xbf
  var remaining = 0
  case first
  of 0 .. 127:
    result = first
  of 0xc2 .. 0xdf:
    remaining = 1
    result = first and 31
  of 0xe0 .. 0xef:
    remaining = 2
    result = first and 15
    case first
    of 0xe0:
      low = 0xa0
    of 0xed:
      high = 0x9f
    else:
      discard
  of 0xf0 .. 0xf4:
    remaining = 3
    result = first and 7
    case first
    of 0xf0:
      low = 0x90
    of 0xf4:
      high = 0x8f
    else:
      discard
  else:
    result = Invalid
  for i in 0 ..< remaining:
    if pos == s.len or ord(s[pos]) notin low .. high:
      return Invalid
    result = (result shl 6) or (ord(s[pos]) and 63)
    inc pos
    low = 0x80
    high = 0xbf

func addScalar(decoded: var DecodedText, n: int) =
  if n == Invalid:
    decoded.repaired = true
    decoded.text.add Rune(0xfffd)
  else:
    decoded.text.add Rune(n)

func codeUnit(s: string, pos: int, little: bool): int =
  let a = ord(s[pos])
  let b = ord(s[pos + 1])
  result =
    if little:
      b * 256 + a
    else:
      a * 256 + b

func omitLanguageMarks(decoded: var DecodedText) =
  # Compact in place, so that many marks cost one pass. An ESC is never kept:
  # it opens a mark, or it closes one by going back to where that mark began.
  var opening = -1
  var write = 0
  for i in 0 ..< decoded.text.len:
    let c = decoded.text[i]
    if c != '\e':
      decoded.text[write] = c
      inc write
    elif opening < 0:
      opening = write
    else:
      write = opening
      opening = -1
  decoded.text.setLen(write)
  if opening >= 0:
    decoded.repaired = true

func decodeUtf16(s: string, little: bool): DecodedText =
  result = DecodedText()
  var pos = 2
  while pos < s.high:
    let unit = codeUnit(s, pos, little)
    pos += 2
    case unit
    of 0xd800 .. 0xdbff:
      let second =
        if pos < s.high:
          codeUnit(s, pos, little)
        else:
          Invalid
      if second in 0xdc00 .. 0xdfff:
        result.addScalar(0x10000 + (unit - 0xd800) * 1024 + second - 0xdc00)
        pos += 2
      else:
        result.addScalar(Invalid)
    of 0xdc00 .. 0xdfff:
      result.addScalar(Invalid)
    else:
      result.addScalar(unit)
  if pos < s.len:
    result.addScalar(Invalid)

func decodeTextString*(data: string): DecodedText {.raises: [].} =
  ## Reads PDFDocEncoding or marked UTF-8, UTF-16BE or UTF-16LE.
  ## In the marked encodings an ESC (U+001B), the next ESC and whatever stands
  ## between them are a language mark and are left out. An ESC that no later ESC
  ## closes is left out alone, which sets `repaired`. The text never holds U+001B.
  if data.startsWith(BeMark) or data.startsWith(LeMark):
    result = decodeUtf16(data, data.startsWith(LeMark))
    result.omitLanguageMarks()
  elif data.startsWith(Utf8Mark):
    result = DecodedText()
    var pos = Utf8Mark.len
    while pos < data.len:
      result.addScalar(nextUtf8(data, pos))
    result.omitLanguageMarks()
  else:
    result = DecodedText()
    for c in data:
      result.addScalar(PdfDoc[ord(c)])

func addUnit(data: var string, n: int) =
  data.add char(n shr 8)
  data.add char(n and 255)

func encodeUtf16(text: string): string =
  result = BeMark
  for r in text.runes:
    let n = int(r)
    if n <= 0xffff:
      result.addUnit(n)
    else:
      result.addUnit(0xd800 + ((n - 0x10000) shr 10))
      result.addUnit(0xdc00 + (n and 1023))

func encodeTextString*(text: string): string =
  ## Writes PDFDocEncoding when representable without a leading Unicode mark,
  ## otherwise marked UTF-16BE. `decodeTextString` gives the same text back,
  ## unrepaired. Raises PdfValueError for malformed UTF-8 and for U+001B, which
  ## would start a language mark.
  result = ""
  var pos = 0
  var fits = true
  while pos < text.len:
    let n = nextUtf8(text, pos)
    if n == Invalid:
      raise newException(PdfValueError, "invalid UTF-8 before byte " & $pos)
    if n == ord('\e'):
      raise newException(
        PdfValueError, "U+001B at byte " & $(pos - 1) & " cannot be in PDF text"
      )
    if fits:
      let b =
        if n < 256 and PdfDoc[n] == n:
          n
        else:
          PdfDoc.find(n)
      fits = b >= 0
      if fits:
        result.add char(b)
  if not fits or result.startsWith(BeMark) or result.startsWith(LeMark) or
      result.startsWith(Utf8Mark):
    result = encodeUtf16(text)

type
  DatePrecision* = enum
    ## The last field that a date is written to.
    dpYear
    dpMonth
    dpDay
    dpHour
    dpMinute
    dpSecond

  PdfDate* = object
    ## Local calendar fields with an optional signed offset east of UTC in minutes.
    ## Missing month and day default to one. Missing time fields default to zero.
    year*: int ## Four-digit year from 0 through 9999.
    month*: int = 1 ## Month from 1 through 12.
    day*: int = 1 ## Day from 1 through the number of days in the month.
    hour*: int ## Hour from 0 through 23.
    minute*: int ## Minute from 0 through 59.
    second*: int ## Second from 0 through 59.
    offsetMinutes*: Option[int]
      ## Signed minutes east of UTC from -1439 through 1439.
      ## An absent offset leaves the local time's relation to UTC unspecified.
    precision*: DatePrecision = dpSecond
      ## The last field that the text had when `parsePdfDate` read it: `dpDay` for
      ## `D:20240315`, which names the whole day and no moment in it. The fields after it
      ## keep their defaults.

func invalidField(date: PdfDate): string =
  ## Names the first field out of range and its value. Empty for a valid date.
  let leap = date.year mod 4 == 0 and (date.year mod 100 != 0 or date.year mod 400 == 0)
  let days =
    case date.month
    of 2:
      28 + int(leap)
    of 4, 6, 9, 11:
      30
    else:
      31
  result = ""
  for (name, value, allowed) in [
    ("year", date.year, 0 .. 9999),
    ("month", date.month, 1 .. 12),
    ("day", date.day, 1 .. days),
    ("hour", date.hour, 0 .. 23),
    ("minute", date.minute, 0 .. 59),
    ("second", date.second, 0 .. 59),
    ("UTC offset in minutes", date.offsetMinutes.get(0), -1439 .. 1439),
  ]:
    if value notin allowed:
      return name & " " & $value

func digits(s: string, start, width: int): int =
  result = 0
  for i in start ..< start + width:
    if i >= s.len or s[i] notin Digits:
      raise newException(PdfSyntaxError, "expected a PDF date digit at byte " & $i)
    result = result * 10 + ord(s[i]) - ord('0')

const DateWhite = {'\0', '\t', '\v', '\n', '\f', '\r', ' '}

func dateBounds(s: string): Slice[int] =
  ## Leaves out white space and NUL bytes on both sides, then the prefix D:.
  result = 0 .. s.high
  while result.b >= 0 and s[result.b] in DateWhite:
    dec result.b
  while result.a < result.b and s[result.a] in DateWhite:
    inc result.a
  if s.continuesWith("D:", result.a):
    result.a += 2

func parseOffset(s: string, start, finish: int): Option[int] =
  let n = finish - start
  case n
  of 1:
    if s[start] != 'Z':
      raise newException(PdfSyntaxError, "expected Z or signed PDF date offset")
    result = some(0)
  of 3, 4:
    if s[start] notin {'+', '-'}:
      raise newException(PdfSyntaxError, "expected Z or signed PDF date offset")
    let hours = digits(s, start + 1, 2)
    if n == 4 and s[finish - 1] != '\'':
      raise newException(PdfSyntaxError, "invalid signed PDF date offset")
    let sign = if s[start] == '-': -1 else: 1
    result = some(sign * hours * 60)
  of 5, 6, 7:
    let hours = digits(s, start + 1, 2)
    let minuteStart = finish - (if n == 7: 3 else: 2)
    let minutes = digits(s, minuteStart, 2)
    if s[start] == 'Z':
      # Acrobat and macOS write Z00'00' for UTC. Any other number is another zone.
      if s[start + 3] != '\'':
        raise newException(PdfSyntaxError, "invalid Z PDF date offset")
      if n == 7 and s[finish - 1] != '\'':
        raise newException(PdfSyntaxError, "invalid Z PDF date offset")
      if hours != 0:
        raise newException(PdfSyntaxError, "non-zero hours after Z in PDF date")
      if minutes != 0:
        raise newException(PdfSyntaxError, "non-zero minutes after Z in PDF date")
      result = some(0)
    else:
      let validSeparator =
        case n
        of 5:
          true
        of 6:
          s[start + 3] in {'\'', ':'}
        else:
          s[start + 3] == '\'' and s[finish - 1] == '\''
      if s[start] notin {'+', '-'} or not validSeparator or minutes > 59:
        raise newException(PdfSyntaxError, "invalid signed PDF date offset")
      let sign = if s[start] == '-': -1 else: 1
      result = some(sign * (hours * 60 + minutes))
  else:
    raise newException(PdfSyntaxError, "invalid PDF date offset length")

func expect(s: string, at: int, allowed: set[char]) =
  if at >= s.len or s[at] notin allowed:
    raise newException(PdfSyntaxError, "malformed ISO date at byte " & $at)

func parseIsoDate(s: string, start, finish: int): PdfDate =
  ## Reads YYYY-MM, YYYY-MM-DD, or a whole date, T or a space, and HH:mm or HH:mm:ss.
  ## Only a time can have a fraction of its second and an offset.
  result = PdfDate(
    year: digits(s, start, 4), month: digits(s, start + 5, 2), precision: dpMonth
  )
  if finish > start + 7:
    s.expect(start + 7, {'-'})
    result.day = digits(s, start + 8, 2)
    result.precision = dpDay
  if finish > start + 10:
    s.expect(start + 10, {'T', ' '})
    result.hour = digits(s, start + 11, 2)
    s.expect(start + 13, {':'})
    result.minute = digits(s, start + 14, 2)
    result.precision = dpMinute
    var pos = start + 16
    if pos < finish and s[pos] == ':':
      result.second = digits(s, pos + 1, 2)
      result.precision = dpSecond
      pos += 3
      if pos < finish and s[pos] == '.':
        s.expect(pos + 1, Digits)
        pos += 1 + s.skipWhile(Digits, pos + 1)
    if pos < finish:
      result.offsetMinutes = parseOffset(s, pos, finish)

func yearEnd(s: string, start: int): int =
  ## Finds where the month stands. Some old programs wrote 19 and the years since 1900,
  ## so 19100 for 2000. That is read only before all fields through seconds, as those 15
  ## digits are one more than any other date has.
  result = start + 4
  if s.continuesWith("191", start):
    let blank = int(s.continuesWith(" ", start + 5))
    let digitAt = start + 5 + blank
    # skipWhile raises IndexDefect when its start is more than one past the end.
    if digitAt <= s.len:
      if s.skipWhile(Digits, digitAt) == 10:
        result = digitAt

func parseFields(s: string, start, finish: int): PdfDate =
  ## Reads the year and as many two-digit fields as there are, then an offset.
  let fields = yearEnd(s, start)
  result =
    if fields > start + 4:
      PdfDate(year: 1900 + digits(s, start + 2, 3))
    else:
      PdfDate(year: digits(s, start, 4))
  result.precision = dpYear
  let size = finish - fields
  if size > 0:
    result.month = digits(s, fields, 2)
    result.precision = dpMonth
  if size > 2:
    result.day = digits(s, fields + 2, 2)
    result.precision = dpDay
  if size > 4:
    result.hour = digits(s, fields + 4, 2)
    result.precision = dpHour
  if size > 6:
    result.minute = digits(s, fields + 6, 2)
    result.precision = dpMinute
  if size > 8:
    result.second = digits(s, fields + 8, 2)
    result.precision = dpSecond
  if size > 10:
    result.offsetMinutes = parseOffset(s, fields + 10, finish)

func parsePdfDate*(data: string): PdfDate =
  ## Reads a four-digit year and successive two-digit fields through seconds.
  ## Accepts an optional D: prefix and, after seconds, Z, Z00'00' or a signed
  ## offset of HH, HH', HH'mm', HH:mm or HHmm. The final apostrophe in HH'mm'
  ## and Z00'00' is optional. A signed offset of zero is UTC. White space and NUL
  ## bytes before and after the date are ignored.
  ##
  ## Also reads an ISO 8601 date with hyphens: YYYY-MM, YYYY-MM-DD, or a day, T or a
  ## space, HH:mm or HH:mm:ss, and one of the offsets above. A fraction of the second is
  ## left out. A year written as 19 and the years since 1900, as in 19100 for 2000, is
  ## read when all fields through seconds follow. `precision` tells the last field that
  ## the text had.
  ##
  ## Raises PdfSyntaxError for a malformed or impossible date, and for the year 0.
  let bounds = dateBounds(data)
  let finish = bounds.b + 1
  result =
    if data.continuesWith("-", bounds.a + 4):
      parseIsoDate(data, bounds.a, finish)
    else:
      parseFields(data, bounds.a, finish)
  let invalid =
    if result.year == 0:
      "year 0" # A program that knows no date writes zeros.
    else:
      result.invalidField
  if invalid.len > 0:
    raise newException(PdfSyntaxError, "PDF date out of range: " & invalid)

func formatPdfDate*(date: PdfDate): string =
  ## Writes D: and all fields through seconds, whatever the `precision`. A known offset
  ## is written as Z for UTC or signed HH'mm' otherwise. Omits an absent offset.
  ## Writes the year 0, which `parsePdfDate` refuses.
  ## Raises PdfValueError for invalid fields.
  let invalid = date.invalidField
  if invalid.len > 0:
    raise newException(PdfValueError, "PDF date out of range: " & invalid)
  result = "D:" & align($date.year, 4, '0')
  for n in [date.month, date.day, date.hour, date.minute, date.second]:
    result.add align($n, 2, '0')
  if date.offsetMinutes.isSome:
    let minutes = date.offsetMinutes.get
    if minutes == 0:
      result.add 'Z'
    else:
      result.add(if minutes < 0: '-' else: '+')
      result.add align($(abs(minutes) div 60), 2, '0')
      result.add '\''
      result.add align($(abs(minutes) mod 60), 2, '0')
      result.add '\''
