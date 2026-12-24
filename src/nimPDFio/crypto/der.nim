## Reads the tagged values that certificates and signatures are made of (ASN.1 in BER or DER),
## in bytes that the caller keeps and passes to every call.
##
## A `DerCursor` steps over the values of one range, and `enter` gives the cursor over what a
## value holds. A `DerValue` only says where a value stands: nothing is copied until one of the
## `read` calls asks for it.
##
## BER's freedom in lengths is read, unknown lengths and strings in parts included. A wrong
## content raises only when it is read. `isStrictDer` tells whether a value is DER all through,
## and `holdsDerHeaders` whether every header inside one is.
##
## Damage raises `PdfSyntaxError` with the byte it was found at, and values nested deeper than
## `PdfLimits.maxDepth` raise `PdfLimitError`. A cursor stays where it was when a call raises.

import std/[options, strutils, times]
from std/unicode import Rune, add, validateUtf8
import ../limits

type
  DerClass* = enum ## Who gave a tag its meaning.
    dcUniversal = "universal" ## The standard: `DerInteger`, `DerSequence` and so on.
    dcApplication = "application"
    dcContext = "context" ## The structure that the value stands in, see `contextTag`.
    dcPrivate = "private"

  DerTag* = object ## What a value is.
    class*: DerClass
    number*: int32

  DerValue* = object
    ## Where a value stands. The ranges are offsets into the data that it was read from, and an
    ## empty one ends before it starts.
    tag*: DerTag
    constructed*: bool ## It holds further values, for `enter`.
    content*: Slice[int]
      ## Without the header, and without the end mark of a value of unknown length.
    whole*: Slice[int]
      ## From the first byte of the header to the last one that belongs to the value.
    strictHeader: bool ## The tag and the length are written as DER wants them.
    levels: int ## How many levels of values may still be inside.

  DerCursor* = object ## A place between the values of one range.
    pos, stop: int ## `stop` is the first byte after the range.
    levels: int ## How many levels of values may still follow, counted from here.

  DerBits* = object ## A BIT STRING.
    bytes*: string ## The first bit is the highest one of the first byte.
    unused*: int
      ## Bits at the end of the last byte that do not count, 0 to 7. They are 0.

  Header = object
    tag: DerTag
    constructed: bool
    strict: bool
    start: int ## The first byte of the content.
    size: Option[int] ## Of the content. None when an end mark tells where it ends.

  WrittenTime = object ## The parts of a UTCTime or a GeneralizedTime, all in range.
    year, month, day, hour, minute, second, nanosecond: int
    offset: int ## Minutes that the time is ahead of UTC.
    strict: bool

  Siblings = object ## The values inside one value, while `isStrictDer` walks over them.
    rest: DerCursor
    isSet: bool
    previous: Option[DerValue]
    byBytes, byTag: bool = true ## Whether they are in this order so far.
    shared: bool ## Two of them that follow each other have the same tag.

const
  DerBoolean* = DerTag(number: 1)
    ## `DerBoolean` to `DerBmpString` are the universal tags that X.680 gives these kinds.
  DerInteger* = DerTag(number: 2)
  DerBitString* = DerTag(number: 3)
  DerOctetString* = DerTag(number: 4)
  DerNull* = DerTag(number: 5)
  DerOid* = DerTag(number: 6)
  DerUtf8String* = DerTag(number: 12)
  DerSequence* = DerTag(number: 16)
  DerSet* = DerTag(number: 17)
  DerPrintableString* = DerTag(number: 19)
  DerTeletexString* = DerTag(number: 20)
  DerIa5String* = DerTag(number: 22)
  DerUtcTime* = DerTag(number: 23)
  DerGeneralizedTime* = DerTag(number: 24)
  DerBmpString* = DerTag(number: 30)

  EndMark = DerTag(number: 0) ## Two zero bytes: the tag 0 and the length 0.
  Enumerated = DerTag(number: 10)
  RelativeOid = DerTag(number: 13)
  External = DerTag(number: 8)
  EmbeddedPdv = DerTag(number: 11)
  CharacterString = DerTag(number: 29)
  Holders = [DerSequence, DerSet, External, EmbeddedPdv, CharacterString]
    ## The universal kinds that always hold values.
  Texts =
    [DerUtf8String, DerPrintableString, DerTeletexString, DerIa5String, DerBmpString]
  LongTag = 0x1f ## The number of the tag is in the bytes that follow.
  MaxLengthBytes = 8

func contextTag*(number: int32): DerTag =
  ## The tag written `[number]` in the definition of a structure.
  DerTag(class: dcContext, number: number)

func `$`*(tag: DerTag): string =
  ## Like "universal tag 16".
  $tag.class & " tag " & $tag.number

# Headers

func readLongNumber(
    data: openArray[byte], pos: var int, stop: int, strict: var bool
): int32 =
  ## The number of a tag in the bytes from `pos` on, seven bits in each.
  let first = pos
  var number = 0
  var more = true
  while more:
    if pos >= stop:
      raise syntaxError(first, "a tag is cut off")
    let b = int(data[pos])
    if number > (int(int32.high) shr 7):
      raise syntaxError(first, "a tag number is too large")
    number = number shl 7 or (b and 0x7f)
    more = b >= 0x80
    inc pos
  if number < LongTag or data[first] == 0x80:
    strict = false
  result = int32(number)

func readLength(
    data: openArray[byte], pos: var int, stop: int, strict: var bool
): Option[int] =
  ## The length at `pos`, which fits before `stop`. None for an unknown one.
  if pos >= stop:
    raise syntaxError(pos, "a length is missing")
  let first = pos
  let start = int(data[pos])
  inc pos
  var size = 0'u64
  if start < 0x80:
    size = uint64(start)
  elif start > 0x80:
    let count = start - 0x80
    if count > MaxLengthBytes:
      raise syntaxError(first, "a length of " & $count & " bytes")
    if count > stop - pos:
      raise syntaxError(first, "a length is cut off")
    for i in 0 ..< count:
      size = size shl 8 or uint64(data[pos + i])
    if data[pos] == 0 or size < 0x80:
      strict = false
    pos += count
  if start == 0x80:
    strict = false
    result = none(int)
  elif size > uint64(stop - pos):
    raise syntaxError(first, "a value is longer than what it stands in")
  else:
    result = some(int(size))

func readHeader(data: openArray[byte], first, stop: int): Header =
  ## The header at `first`, which must be before `stop`.
  let lead = int(data[first])
  result = Header(
    tag: DerTag(class: DerClass(lead shr 6), number: int32(lead and LongTag)),
    constructed: (lead and 0x20) != 0,
    strict: true,
  )
  var pos = first + 1
  if result.tag.number == LongTag:
    result.tag.number = data.readLongNumber(pos, stop, result.strict)
  if result.tag == EndMark:
    raise syntaxError(first, "an end mark that ends nothing")
  result.size = data.readLength(pos, stop, result.strict)
  if result.size.isNone and not result.constructed:
    raise syntaxError(first, "an unknown length on a value that holds no others")
  result.start = pos

func findEndMark(data: openArray[byte], first, start, stop, levels: int): int =
  ## Where the end mark stands of a value of unknown length, which begins at `first` and its
  ## content at `start`.
  result = start
  var pos = start
  var open = 1 # Values of unknown length whose end mark is still to come.
  while open > 0:
    if pos >= stop:
      raise syntaxError(first, "a value of unknown length without an end mark")
    if pos + 1 < stop and data[pos] == 0 and data[pos + 1] == 0:
      dec open
      result = pos
      pos += 2
    elif open > levels:
      raise limitError("maxDepth")
    else:
      let header = data.readHeader(pos, stop)
      pos = header.start
      if header.size.isSome:
        pos += header.size.get
      else:
        inc open

# Cursors

func initDerCursor*(
    data: openArray[byte], bounds: Slice[int], limits = PdfLimits()
): DerCursor =
  ## A cursor over the values in one range of `data`, such as the content of an OCTET STRING
  ## that wraps others. The range must lie inside `data`. Nesting is counted from here.
  assert bounds.a >= 0 and bounds.b < data.len and bounds.len >= 0
  DerCursor(pos: bounds.a, stop: bounds.b + 1, levels: limits.maxDepth)

func initDerCursor*(data: openArray[byte], limits = PdfLimits()): DerCursor =
  ## A cursor over the values in `data`.
  data.initDerCursor(0 .. data.high, limits)

func hasMore*(c: DerCursor): bool {.inline.} =
  ## Whether any bytes are left in the range. They need not be a sound value.
  c.pos < c.stop

func expectEnd*(c: DerCursor) =
  ## Raises when anything is left in the range.
  if c.hasMore:
    raise syntaxError(c.pos, "unexpected bytes after the last value")

func next*(c: var DerCursor, data: openArray[byte]): DerValue =
  ## Steps over the next value, whatever its tag is. Raises when none is left.
  ##
  ## The time does not depend on the length of the value, unless that is unknown: then its
  ## content is searched for the end mark, again at each level of unknown lengths.
  assert c.stop <= data.len
  if not c.hasMore:
    raise syntaxError(c.pos, "a value is missing")
  if c.levels <= 0:
    raise limitError("maxDepth")
  let header = data.readHeader(c.pos, c.stop)
  result = DerValue(
    tag: header.tag,
    constructed: header.constructed,
    strictHeader: header.strict,
    levels: c.levels - 1,
  )
  if header.size.isSome:
    let after = header.start + header.size.get
    result.content = header.start ..< after
    result.whole = c.pos ..< after
  else:
    let mark = data.findEndMark(c.pos, header.start, c.stop, result.levels)
    result.content = header.start ..< mark
    result.whole = c.pos .. mark + 1
  c.pos = result.whole.b + 1

func wrongTag(offset: int, expected, found: DerTag): ref PdfSyntaxError =
  syntaxError(offset, "expected " & $expected & ", found " & $found)

func expect*(c: var DerCursor, data: openArray[byte], tag: DerTag): DerValue =
  ## Steps over the next value, which must have this tag. Raises when it has another one, or
  ## when none is left.
  var ahead = c
  result = ahead.next(data)
  if result.tag != tag:
    raise wrongTag(c.pos, tag, result.tag)
  c = ahead

func optional*(c: var DerCursor, data: openArray[byte], tag: DerTag): Option[DerValue] =
  ## Steps over the next value if it has this tag. None, and no step, when it has another one
  ## or when none is left.
  result = none(DerValue)
  if c.hasMore:
    var ahead = c
    let value = ahead.next(data)
    if value.tag == tag:
      result = some(value)
      c = ahead

func enter*(value: DerValue): DerCursor =
  ## A cursor over the values that this one holds. Raises when it is not a constructed one.
  if not value.constructed:
    raise syntaxError(value.whole.a, $value.tag & " holds no values")
  DerCursor(pos: value.content.a, stop: value.content.b + 1, levels: value.levels)

func enter*(value: DerValue, tag: DerTag): DerCursor =
  ## Goes into a value that must have this tag.
  if value.tag != tag:
    raise wrongTag(value.whole.a, tag, value.tag)
  value.enter

func unwrapped*(value: DerValue, data: openArray[byte]): DerValue =
  ## The one value that this one holds. Raises when it holds none, or more.
  var rest = value.enter
  result = rest.next(data)
  rest.expectEnd()

# Contents. Each reads what is there, and leaves it to `isStrictDer` how it is written.

func checkTag(value: DerValue, tag: DerTag) =
  ## Refuses a universal tag other than this one. What a value with a tag of another class is,
  ## only the caller knows.
  if value.tag.class == dcUniversal and value.tag != tag:
    raise wrongTag(value.whole.a, tag, value.tag)

func checkPlain(value: DerValue, tag: DerTag) =
  ## Refuses a value with another tag, and one that holds others.
  value.checkTag(tag)
  if value.constructed:
    raise syntaxError(value.whole.a, $value.tag & " holds values where it must not")

template slice(data: openArray[byte], bounds: Slice[int]): openArray[byte] =
  data.toOpenArray(bounds.a, bounds.b)

func addBytes(s: var string, data: openArray[byte]) =
  let start = s.len
  s.setLen start + data.len
  for i, b in data:
    s[start + i] = char(b)

iterator parts(
    value: DerValue, data: openArray[byte], partTag, otherTag: DerTag
): Slice[int] {.inline.} =
  ## The content of a string, or in order the contents of the parts that it is written in, which
  ## can have parts themselves. Each part has one of the two tags.
  if not value.constructed:
    yield value.content
  else:
    var open = @[value.enter]
    while open.len > 0:
      if open[^1].hasMore:
        let part = open[^1].next(data)
        if part.tag != partTag and part.tag != otherTag:
          raise wrongTag(part.whole.a, partTag, part.tag)
        if part.constructed:
          open.add part.enter
        else:
          yield part.content
      else:
        discard open.pop()

func joined(value: DerValue, data: openArray[byte], kind: DerTag): string =
  ## The bytes of a string of this kind, which is not a BIT STRING. Its parts are tagged as the
  ## kind or as OCTET STRING: openssl reads both.
  result = ""
  for part in value.parts(data, kind, DerOctetString):
    result.addBytes data.slice(part)

func checkNull*(value: DerValue) =
  ## Raises unless this is a NULL, which has no content.
  value.checkPlain(DerNull)
  if value.content.len > 0:
    raise syntaxError(value.whole.a, "a NULL with content")

func readBool*(value: DerValue, data: openArray[byte]): bool =
  ## Reads a BOOLEAN. Every byte but 0 is true.
  value.checkPlain(DerBoolean)
  if value.content.len != 1:
    raise syntaxError(value.whole.a, "a BOOLEAN of " & $value.content.len & " bytes")
  data[value.content.a] != 0

func digits(data: openArray[byte], content: Slice[int]): Slice[int] =
  ## The bytes of a whole number that are needed: without those before them that only repeat the
  ## sign.
  result = content
  while result.len > 1 and (
    (data[result.a] == 0 and data[result.a + 1] < 0x80) or
    (data[result.a] == 0xff and data[result.a + 1] >= 0x80)
  )
  :
    inc result.a

func readDigits(value: DerValue, data: openArray[byte]): Slice[int] =
  ## Where the needed bytes of an INTEGER stand, at least one.
  value.checkPlain(DerInteger)
  if value.content.len == 0:
    raise syntaxError(value.whole.a, "an INTEGER without content")
  data.digits(value.content)

func readInt*(value: DerValue, data: openArray[byte]): int =
  ## Reads an INTEGER. Raises when it does not fit an `int`, see `readUnsigned`.
  let digits = value.readDigits(data)
  if digits.len > sizeof(int):
    raise syntaxError(value.whole.a, "an INTEGER of " & $digits.len & " bytes")
  result = if data[digits.a] >= 0x80: -1 else: 0
  for i in digits:
    result = result shl 8 or int(data[i])

func readUnsigned*(value: DerValue, data: openArray[byte]): string =
  ## Reads an INTEGER of any size as its bytes, the highest first, without zeros before them.
  ## The number 0 is one zero byte. Raises when the number is negative.
  var digits = value.readDigits(data)
  if data[digits.a] >= 0x80:
    raise syntaxError(value.whole.a, "a negative INTEGER")
  if data[digits.a] == 0 and digits.len > 1:
    inc digits.a
  result = ""
  result.addBytes data.slice(digits)

func areArcs(content: openArray[byte]): bool =
  ## Whether these are the numbers of an OID: at least one, each as short as it can be, and the
  ## last one whole.
  result = content.len > 0 and content[^1] < 0x80
  var starts = true
  for b in content:
    if starts and b == 0x80:
      result = false
    starts = b < 0x80

func readOid*(value: DerValue, data: openArray[byte]): string =
  ## Reads an OBJECT IDENTIFIER as text, like "1.2.840.113549.1.7.2". Raises when a number in it
  ## takes more than 64 bits.
  value.checkPlain(DerOid)
  if not data.slice(value.content).areArcs:
    raise syntaxError(value.whole.a, "a damaged OBJECT IDENTIFIER")
  result = ""
  var arc = 0'u64
  for i in value.content:
    if arc > (uint64.high shr 7):
      raise syntaxError(i, "a number of more than 64 bits in an OBJECT IDENTIFIER")
    arc = arc shl 7 or uint64(data[i] and 0x7f)
    if data[i] < 0x80:
      if result.len == 0:
        # The first two are stored as one. The first is at most 2, and only after a 2 can the
        # second be above 39.
        let first = min(arc div 40, 2)
        result.addInt first
        arc -= first * 40
      result.add '.'
      result.addInt arc
      arc = 0

func readBytes*(value: DerValue, data: openArray[byte]): string =
  ## Reads an OCTET STRING, and joins one that is written in parts. One that is not
  ## `constructed` can be used without a copy: it is the `content`.
  value.checkTag(DerOctetString)
  value.joined(data, DerOctetString)

func unusedMask(unused: int): byte =
  byte((1 shl unused) - 1)

func readBits*(value: DerValue, data: openArray[byte]): DerBits =
  ## Reads a BIT STRING, and joins one that is written in parts.
  value.checkTag(DerBitString)
  result = DerBits()
  for part in value.parts(data, DerBitString, DerBitString):
    if result.unused > 0:
      raise syntaxError(part.a, "a BIT STRING goes on after unused bits")
    if part.len == 0:
      raise syntaxError(value.whole.a, "a BIT STRING without content")
    result.unused = int(data[part.a])
    if result.unused > 7 or (result.unused > 0 and part.len == 1):
      raise syntaxError(part.a, "a BIT STRING with " & $result.unused & " unused bits")
    result.bytes.addBytes data.slice(part.a + 1 .. part.b)
  if result.unused > 0:
    result.bytes[^1] = char(byte(result.bytes[^1]) and not unusedMask(result.unused))

func readBitBytes*(value: DerValue, data: openArray[byte]): string =
  ## Reads a BIT STRING of whole bytes, such as a key or a signature. Raises when it has unused
  ## bits.
  let bits = value.readBits(data)
  if bits.unused > 0:
    raise syntaxError(value.whole.a, "a BIT STRING that is not whole bytes")
  bits.bytes

# Text

func isUtf8(s: string): bool =
  ## Stricter than `validateUtf8`, which lets pass characters written too long, halves of
  ## surrogate pairs and numbers above U+10FFFF.
  result = validateUtf8(s) == -1
  if result:
    for i, c in s:
      case c
      of '\xe0':
        result = result and s[i + 1] >= '\xa0'
      of '\xed':
        result = result and s[i + 1] < '\xa0'
      of '\xf0':
        result = result and s[i + 1] >= '\x90'
      of '\xf4':
        result = result and s[i + 1] < '\x90'
      of '\xf5' .. '\xff':
        result = false
      else:
        discard

func decodeBmp(raw: string): Option[string] =
  ## UTF-8 for characters of two bytes. None for half a character, and for surrogates.
  var text = ""
  var sound = raw.len mod 2 == 0
  for i in countup(1, raw.high, 2):
    let code = ord(raw[i - 1]) shl 8 or ord(raw[i])
    sound = sound and code notin 0xd800 .. 0xdfff
    text.add Rune(code)
  result =
    if sound:
      some(text)
    else:
      none(string)

func decodeText(raw: string, kind: DerTag): Option[string] =
  ## UTF-8 for the content of a string of this kind, which must be one of `Texts`.
  result = none(string)
  if kind == DerBmpString:
    result = decodeBmp(raw)
  elif kind == DerTeletexString:
    var text = ""
    for c in raw:
      text.add Rune(ord(c))
    result = some(text)
  elif kind == DerUtf8String:
    if raw.isUtf8:
      result = some(raw)
  elif raw.allCharsInSet({'\0' .. '\x7f'}):
    result = some(raw)

func readText*(value: DerValue, data: openArray[byte], kind: DerTag): string =
  ## Reads a string of the given kind as UTF-8: a UTF8String, PrintableString, IA5String,
  ## TeletexString (taken as Latin-1) or BMPString. For values whose own tag hides what they are.
  ##
  ## Any ASCII character is taken in a PrintableString. A string in parts is joined, whether
  ## they are tagged as `kind` or as OCTET STRING.
  value.checkTag(kind)
  if kind notin Texts:
    raise syntaxError(value.whole.a, "expected text, found " & $kind)
  let text = decodeText(value.joined(data, kind), kind)
  if text.isNone:
    raise syntaxError(value.whole.a, "damaged text of " & $kind)
  text.get

func readText*(value: DerValue, data: openArray[byte]): string =
  ## Reads a string of the kind that its tag says.
  value.readText(data, value.tag)

# Times

func takeNumber(s: string, pos: var int, digits: int): int =
  ## The number in just so many digits at `pos`. -1, and no step, when there are fewer.
  result = 0
  if digits > s.len - pos:
    result = -1
  else:
    for i in pos ..< pos + digits:
      if result >= 0 and s[i] in Digits:
        result = result * 10 + ord(s[i]) - ord('0')
      else:
        result = -1
    if result >= 0:
      pos += digits

func takeFraction(s: string, pos: var int): int =
  ## The nanoseconds in a fraction at `pos`, further digits cut off. 0, and no step, without one.
  result = 0
  if pos + 1 < s.len and s[pos] in {'.', ','} and s[pos + 1] in Digits:
    inc pos
    var unit = 100_000_000
    while pos < s.len and s[pos] in Digits:
      result += unit * (ord(s[pos]) - ord('0'))
      unit = unit div 10
      inc pos

func takeOffset(s: string, pos: var int, minutesNeeded: bool): Option[int] =
  ## Minutes ahead of UTC from "Z", "+0100" or "+01". None for anything else.
  result = none(int)
  if pos < s.len:
    let sign = s[pos]
    inc pos
    if sign == 'Z':
      result = some(0)
    elif sign in {'+', '-'}:
      let hours = s.takeNumber(pos, 2)
      var minutes = s.takeNumber(pos, 2)
      if minutes < 0 and not minutesNeeded:
        minutes = 0
      if hours in 0 .. 23 and minutes in 0 .. 59:
        let ahead = hours * 60 + minutes
        result = some(
          if sign == '+':
            ahead
          else:
            -ahead
        )

func parseTime(s: string, general: bool): Option[WrittenTime] =
  ## Takes a GeneralizedTime apart if `general`, or else a UTCTime. None for one that is damaged,
  ## names a date or an hour that there is not, or does not tell its distance from UTC.
  var t = WrittenTime()
  var pos = 0
  t.year = s.takeNumber(pos, if general: 4 else: 2)
  if not general:
    # RFC 5280 settles the century.
    t.year += (if t.year >= 50: 1900 else: 2000)
  t.month = s.takeNumber(pos, 2)
  t.day = s.takeNumber(pos, 2)
  t.hour = s.takeNumber(pos, 2)
  t.minute = s.takeNumber(pos, 2)
  t.second =
    if t.minute >= 0:
      s.takeNumber(pos, 2)
    else:
      -1
  let toTheSecond = t.second >= 0
  let fraction = pos
  if general and toTheSecond:
    t.nanosecond = s.takeFraction(pos)
  # The one character that is left can only be a Z: an offset is longer.
  t.strict = toTheSecond and pos == s.high
  if t.strict and pos > fraction:
    t.strict = s[fraction] == '.' and s[pos - 1] != '0'
  if general:
    t.minute = max(t.minute, 0)
  t.second = max(t.second, 0)
  let offset = s.takeOffset(pos, minutesNeeded = not general)
  result = none(WrittenTime)
  if offset.isSome and pos == s.len and t.month in 1 .. 12:
    # Without a year its place is left to the month and the day, and one of them is missing too.
    t.offset = offset.get
    if t.day in 1 .. getDaysInMonth(Month(t.month), t.year) and t.hour in 0 .. 23 and
        t.minute in 0 .. 59 and t.second in 0 .. 59:
      result = some(t)

proc readTime*(value: DerValue, data: openArray[byte], kind: DerTag): Time =
  ## Reads a UTCTime or a GeneralizedTime, as `kind` says. For values whose own tag hides what
  ## they are. A year of two digits is one from 1950 to 2049.
  ##
  ## Seconds may be missing, and in a GeneralizedTime minutes too. Fractions of a second are cut
  ## to nanoseconds. Raises for a time that does not tell its distance from UTC. A time in parts
  ## is joined, whether they are tagged as `kind` or as OCTET STRING.
  value.checkTag(kind)
  if kind notin [DerUtcTime, DerGeneralizedTime]:
    raise syntaxError(value.whole.a, "expected a time, found " & $kind)
  let written = parseTime(value.joined(data, kind), kind == DerGeneralizedTime)
  if written.isNone:
    raise syntaxError(value.whole.a, "a damaged time")
  let t = written.get
  let clock = dateTime(
    t.year, Month(t.month), t.day, t.hour, t.minute, t.second, t.nanosecond, utc()
  )
  clock.toTime - initDuration(minutes = t.offset)

proc readTime*(value: DerValue, data: openArray[byte]): Time =
  ## Reads a time of the kind that its tag says.
  value.readTime(data, value.tag)

# Strict DER

func isStrictBits(content: openArray[byte]): bool =
  ## Whether the unused bits are fewer than eight, there, and 0.
  result = false
  if content.len > 0 and content[0] <= 7:
    let mask = unusedMask(int(content[0]))
    result =
      if content.len == 1:
        mask == 0
      else:
        (content[^1] and mask) == 0

func isStrictText(raw: string, kind: DerTag): bool =
  const Printable =
    Letters + Digits + {' ', '\'', '(', ')', '+', ',', '-', '.', '/', ':', '=', '?'}
  if kind == DerPrintableString:
    raw.allCharsInSet(Printable)
  else:
    decodeText(raw, kind).isSome

func isStrictPlain(value: DerValue, data: openArray[byte], kind: DerTag): bool =
  ## Whether the content of a value that holds no others is DER for this kind.
  let content = value.content
  if kind == DerBoolean:
    result = content.len == 1 and data[content.a] in [0'u8, 0xff]
  elif kind in [DerInteger, Enumerated]:
    result = content.len > 0 and data.digits(content) == content
  elif kind == DerBitString:
    result = data.slice(content).isStrictBits
  elif kind == DerNull:
    result = content.len == 0
  elif kind in [DerOid, RelativeOid]:
    result = data.slice(content).areArcs
  elif kind in Texts:
    result = isStrictText(value.joined(data, kind), kind)
  elif kind in [DerUtcTime, DerGeneralizedTime]:
    let written = parseTime(value.joined(data, kind), kind == DerGeneralizedTime)
    result = written.isSome and written.get.strict
  else:
    result = true

func hasDerHeader(value: DerValue, kind: DerTag): bool =
  ## Whether the header is the one DER allows for this kind.
  value.strictHeader and
    (kind.class != dcUniversal or value.constructed == (kind in Holders))

func isStrictAlone(value: DerValue, data: openArray[byte], kind: DerTag): bool =
  ## Whether a value is DER as far as it does not depend on the values that it holds.
  value.hasDerHeader(kind) and
    (value.constructed or kind.class != dcUniversal or value.isStrictPlain(data, kind))

func holdsDerHeaders*(value: DerValue, data: openArray[byte]): bool =
  ## Whether every header inside this value is the one DER allows for its kind: the shortest
  ## length, known, and constructed only for a kind that holds values. One with a tag that is
  ## not universal may be constructed or not. The value's own header is not looked at. What a
  ## value says, and the order in a SET, are not either. False when anything inside is damaged.
  ##
  ## Raises `PdfLimitError` when the values are nested too deeply.
  result = true
  var open: seq[DerCursor] = @[]
  if value.constructed:
    open.add value.enter
  try:
    while result and open.len > 0:
      if open[^1].hasMore:
        let inner = open[^1].next(data)
        result = inner.hasDerHeader(inner.tag)
        if inner.constructed:
          open.add inner.enter
      else:
        discard open.pop()
  except PdfSyntaxError:
    result = false

func comesFirst*(data: openArray[byte], a, b: Slice[int]): bool =
  ## Whether the bytes of `a` sort before those of `b`, or are the same: the order of the values
  ## in a SET OF. Both ranges must lie inside `data`, and an empty one comes first.
  let size = min(a.len, b.len)
  var i = 0
  while i < size and data[a.a + i] == data[b.a + i]:
    inc i
  result =
    if i < size:
      data[a.a + i] < data[b.a + i]
    else:
      a.len <= b.len

func inOrder(s: var Siblings, value: DerValue, data: openArray[byte]): bool =
  ## Whether a SET can still be in order with its next value, see `isSorted`.
  if s.isSet and s.previous.isSome:
    let previous = s.previous.get
    let (a, b) = (previous.tag, value.tag)
    s.byBytes = s.byBytes and data.comesFirst(previous.whole, value.whole)
    s.byTag = s.byTag and (a.class, a.number) < (b.class, b.number)
    s.shared = s.shared or a == b
  s.previous = some(value)
  result = s.byBytes or s.byTag

func isSorted(s: Siblings): bool =
  ## Whether all the values of a SET were in order. One with a definition for each value has no
  ## tag twice and is sorted by tag. A tag that comes twice shows a SET OF, which is sorted by
  ## the bytes of its values.
  s.byTag or (s.shared and s.byBytes)

func isStrictDer*(value: DerValue, data: openArray[byte], kind: DerTag): bool =
  ## Whether a value and all that it holds are written in the only way that DER allows, taken
  ## as one of the given kind: `DerSet` for signed attributes, whose own tag hides that they
  ## are a SET and have an order. False also when anything inside is damaged.
  ##
  ## A SET whose values all have different tags must be sorted by tag, and one in which a tag
  ## comes twice by the bytes of its values.
  ##
  ## A time must be in UTC and to the second. A GeneralizedTime may have a fraction, after a
  ## point and with no zero at its end (X.690 11.7). Certificates allow none: a caller who reads
  ## a certificate checks this itself.
  ##
  ## Of a value inside with a tag that is not a universal one, and of a universal kind
  ## that no `read` call here takes, only the header is checked, and the values that it holds.
  ##
  ## Raises `PdfLimitError` when the values are nested too deeply.
  result = value.isStrictAlone(data, kind)
  var open: seq[Siblings] = @[]
  if result and value.constructed:
    open.add Siblings(rest: value.enter, isSet: kind == DerSet)
  try:
    while result and open.len > 0:
      if open[^1].rest.hasMore:
        let inner = open[^1].rest.next(data)
        result = inner.isStrictAlone(data, inner.tag) and open[^1].inOrder(inner, data)
        if inner.constructed:
          open.add Siblings(rest: inner.enter, isSet: inner.tag == DerSet)
      else:
        result = open.pop().isSorted
  except PdfSyntaxError:
    result = false

func isStrictDer*(value: DerValue, data: openArray[byte]): bool =
  ## Whether a value is DER all through, taken as what its tag says.
  value.isStrictDer(data, value.tag)
