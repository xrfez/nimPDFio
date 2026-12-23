## Converts PDF text string values between stored bytes and UTF-8.
import std/[strutils, unicode]
import ./objects

type DecodedText* = object
  ## UTF-8 text and whether decoding replaced damaged input with U+FFFD.
  text*: string
  repaired*: bool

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

func decodeUtf16(s: string, little: bool): DecodedText =
  result = DecodedText()
  var pos = 2
  var escape = -1
  while pos < s.high:
    let unit = codeUnit(s, pos, little)
    pos += 2
    case unit
    of 0x1b:
      # Keep an unmatched escape and its suffix visible.
      if escape >= 0:
        result.text.setLen(escape)
        escape = -1
      else:
        escape = result.text.len
        result.text.add '\e'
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
  ## Omits paired ESC language sequences in UTF-16 and flags replacements.
  if data.startsWith(BeMark) or data.startsWith(LeMark):
    result = decodeUtf16(data, data.startsWith(LeMark))
  else:
    result = DecodedText()
    if data.startsWith(Utf8Mark):
      var pos = Utf8Mark.len
      while pos < data.len:
        result.addScalar(nextUtf8(data, pos))
    else:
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
  ## otherwise marked UTF-16BE. Paired ESCs in UTF-16 delimit language tags.
  ## Raises PdfValueError for malformed UTF-8.
  result = ""
  var pos = 0
  var fits = true
  while pos < text.len:
    let n = nextUtf8(text, pos)
    if n == Invalid:
      raise newException(PdfValueError, "invalid UTF-8 before byte " & $pos)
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
