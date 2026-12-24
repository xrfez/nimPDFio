## Measures and encodes UTF-8 text for the 14 standard PDF fonts.

import std/[options, tables]
from std/strutils import align, parseEnum, strip, toHex
from std/unicode import Rune, fastRuneAt, runeAt, size, validateUtf8
import ./objects
import ./fonts/[encodings, glyphnames, std14]

type
  StandardFont* = enum
    ## The 14 fonts every PDF viewer has, so none is stored in the file. The
    ## Courier ones give every character 600 units per thousand of the font
    ## size; the others have a width for each character, taken from Adobe's
    ## metrics. No kerning is applied.
    ##
    ## Courier, Helvetica and Times show the characters of WinAnsiEncoding.
    ## `sfSymbol` shows Greek letters and mathematical signs, `sfZapfDingbats`
    ## ornaments such as ✓ and ★. Each of these two has its own set of
    ## characters, which has no Latin letters. The space is in both.
    sfCourier = "Courier"
    sfCourierBold = "Courier-Bold"
    sfCourierOblique = "Courier-Oblique"
    sfCourierBoldOblique = "Courier-BoldOblique"
    sfHelvetica = "Helvetica"
    sfHelveticaBold = "Helvetica-Bold"
    sfHelveticaOblique = "Helvetica-Oblique"
    sfHelveticaBoldOblique = "Helvetica-BoldOblique"
    sfTimesRoman = "Times-Roman"
    sfTimesBold = "Times-Bold"
    sfTimesItalic = "Times-Italic"
    sfTimesBoldItalic = "Times-BoldItalic"
    sfSymbol = "Symbol"
    ## Also takes Δ, Ω and μ. They share the glyphs of ∆ (increment), Ω (ohm)
    ## and µ (micro), and are copied out of the file as those signs.
    sfZapfDingbats = "ZapfDingbats"

  PdfEncodingError* = object of PdfValueError
    ## A font cannot write a character: a standard font has no code for it, a font file no
    ## sound glyph.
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

proc ownCodes(encoding: SimpleEncoding): Table[int, int] {.compileTime.} =
  ## The code of each character a symbolic font shows, as viewers copy it.
  result = initTable[int, int]()
  for code in byte.low .. byte.high:
    let name = encoding.glyphName(code)
    if name.isSome:
      let text = glyphText(name.get, encoding == SimpleEncoding.ZapfDingbats).text
      result[int(text.runeAt(0))] = int(code)

proc symbolCodes(): Table[int, int] {.compileTime.} =
  result = ownCodes(SimpleEncoding.Symbol)
  # The glyph list reads these three glyphs as signs, people type the letters.
  for (letter, sign) in [(0x0394, 0x2206), (0x03A9, 0x2126), (0x03BC, 0x00B5)]:
    result[letter] = result[sign]

proc advances(font: StandardFont): array[byte, int16] {.compileTime.} =
  ## The width of the glyph behind each code, 0 for a code without one.
  let encoding =
    case font
    of sfSymbol: SimpleEncoding.Symbol
    of sfZapfDingbats: SimpleEncoding.ZapfDingbats
    else: WinAnsiEncoding
  # Both enums spell the BaseFont names.
  let face = parseEnum[Std14Font]($font)
  for code in byte.low .. byte.high:
    let name = encoding.glyphName(code)
    if name.isSome:
      result[code] = int16(face.glyphWidth(name.get).get)

proc allAdvances(): array[StandardFont, array[byte, int16]] {.compileTime.} =
  for font in StandardFont:
    result[font] = advances(font)

const
  CourierFonts = {sfCourier .. sfCourierBoldOblique}
  SymbolCodes = symbolCodes()
  DingbatCodes = ownCodes(SimpleEncoding.ZapfDingbats)
  Advances = allAdvances()

func fontCode(font: StandardFont, r: Rune): int =
  ## The byte that shows `r` in `font`, or -1.
  case font
  of sfSymbol:
    SymbolCodes.getOrDefault(int(r), -1)
  of sfZapfDingbats:
    DingbatCodes.getOrDefault(int(r), -1)
  else:
    winAnsi(r)

iterator characters(
    font: StandardFont, s: string
): tuple[pos: int, r: Rune, code: int] =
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
    yield (start, r, font.fontCode(r))

func firstUnencodable*(font: StandardFont, s: string): int =
  ## Returns the UTF-8 byte index of the first character `font` cannot show,
  ## or -1 if all fit. Invalid UTF-8 raises `PdfValueError`.
  result = -1
  for (pos, _, code) in characters(font, s):
    if code < 0 and result == -1:
      result = pos

iterator winAnsiBytes*(font: StandardFont, s: string): char =
  ## Yields one byte per character, in the encoding of `font`: WinAnsiEncoding,
  ## or the font's own for Symbol and ZapfDingbats. Raises `PdfValueError` for
  ## malformed UTF-8 and `PdfEncodingError` for a character the font cannot show.
  for (_, r, code) in characters(font, s):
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
  ## Returns the advance in points for UTF-8 text at the given point size,
  ## without kerning, as `Content.text` draws it.
  ## Raises `PdfEncodingError` for an unsupported character and `PdfValueError`
  ## for invalid UTF-8 or a size outside 0.000001 to 1e12 points.
  checkSize(size)
  if font in CourierFonts:
    var count = 0
    for _ in font.winAnsiBytes(s):
      inc count
    result = float64(count) * size * 0.6
  else:
    var units = 0
    for b in font.winAnsiBytes(s):
      units += int(Advances[font][byte(b)])
    result = float64(units) * size / 1000
