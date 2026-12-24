## Measures and encodes UTF-8 text for the standard Courier fonts.

from std/strutils import align, strip, toHex
from std/unicode import Rune, fastRuneAt, size, validateUtf8
import ./objects

type
  StandardFont* = enum
    ## Standard PDF fonts with a fixed advance of 600 units per thousand.
    sfCourier = "Courier"
    sfCourierBold = "Courier-Bold"

  PdfEncodingError* = object of PdfValueError
    ## A font cannot write a character: a standard font has no WinAnsiEncoding byte for it, a
    ## font file no sound glyph.
    rune*: Rune ## The first unsupported character.

func winAnsi(r: Rune): int =
  # ISO 32000-1, Annex D.2. Use 0x95 for bullet, leaving its fallback slots unused.
  case int(r)
  of 0x20 .. 0x7E, 0xA0 .. 0xFF:
    int(r)
  of 0x20AC:
    0x80
  of 0x201A:
    0x82
  of 0x0192:
    0x83
  of 0x201E:
    0x84
  of 0x2026:
    0x85
  of 0x2020:
    0x86
  of 0x2021:
    0x87
  of 0x02C6:
    0x88
  of 0x2030:
    0x89
  of 0x0160:
    0x8A
  of 0x2039:
    0x8B
  of 0x0152:
    0x8C
  of 0x017D:
    0x8E
  of 0x2018:
    0x91
  of 0x2019:
    0x92
  of 0x201C:
    0x93
  of 0x201D:
    0x94
  of 0x2022:
    0x95
  of 0x2013:
    0x96
  of 0x2014:
    0x97
  of 0x02DC:
    0x98
  of 0x2122:
    0x99
  of 0x0161:
    0x9A
  of 0x203A:
    0x9B
  of 0x0153:
    0x9C
  of 0x017E:
    0x9E
  of 0x0178:
    0x9F
  else:
    -1

iterator characters(s: string): tuple[pos: int, r: Rune, code: int] =
  let bad = validateUtf8(s)
  if bad >= 0:
    raise newException(PdfValueError, "invalid UTF-8 at byte " & $bad)
  var i = 0
  while i < s.len:
    let start = i
    var r: Rune
    fastRuneAt(s, i, r)
    # validateUtf8 checks byte structure but permits non-shortest forms and non-scalars.
    if i - start != r.size or int(r) in 0xD800 .. 0xDFFF or int(r) > 0x10FFFF:
      raise newException(PdfValueError, "invalid UTF-8 at byte " & $start)
    yield (start, r, winAnsi(r))

func firstUnencodable*(font: StandardFont, s: string): int =
  ## Returns the UTF-8 byte index of the first character outside WinAnsiEncoding,
  ## or -1 if all fit. Invalid UTF-8 raises `PdfValueError`.
  result = -1
  for (pos, _, code) in characters(s):
    if code < 0 and result == -1:
      result = pos

iterator winAnsiBytes*(font: StandardFont, s: string): char =
  ## Yields one byte per character. Raises `PdfValueError` for malformed UTF-8
  ## and `PdfEncodingError` for a character outside WinAnsiEncoding.
  for (_, r, code) in characters(s):
    if code < 0:
      let hex = toHex(int(r)).strip(leading = true, trailing = false, chars = {'0'})
      let message = $font & " cannot encode U+" & hex.align(4, '0')
      raise (ref PdfEncodingError)(msg: message, rune: r)
    yield char(code)

func checkSize*(size: float64) =
  ## Raises `PdfValueError` unless the font size is finite and between
  ## 0.000001 and 1e12 points, inclusive.
  if not (size >= 1e-6 and size <= 1e12):
    raise newException(PdfValueError, "invalid PDF font size " & $size)

func textWidth*(font: StandardFont, size: float64, s: string): float64 =
  ## Returns the advance in points for UTF-8 text at the given point size.
  ## Raises `PdfEncodingError` for an unsupported character and `PdfValueError`
  ## for invalid UTF-8 or a size outside 0.000001 to 1e12 points.
  checkSize(size)
  var count = 0
  for _ in font.winAnsiBytes(s):
    inc count
  result = float64(count) * size * 0.6
