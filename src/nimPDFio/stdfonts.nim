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
    ## metrics. No kerning is applied. Poppler reports regular Courier ± a
    ## little wider: 13.869 pt at size 23, against these 13.8.
    ##
    ## Courier, Helvetica and Times show the characters of WinAnsiEncoding.
    ## `sfSymbol` shows Greek letters and mathematical signs, including €.
    ## `sfZapfDingbats` shows ornaments such as ✓, ★ and ❨❩. Each of these two
    ## has its own set of characters, which has no Latin letters. The space is
    ## in both.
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
    ## Also takes Δ (U+0394), Ω (U+03A9) and μ (U+03BC). They share the glyphs
    ## of increment (U+2206), ohm (U+2126) and micro (U+00B5), and copy out as those.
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

func symbolCode(r: Rune): int {.inline.} =
  SymbolCodes.getOrDefault(int(r), -1)

func dingbatCode(r: Rune): int {.inline.} =
  DingbatCodes.getOrDefault(int(r), -1)

const
  # The two lists come from the Unicode Character Database, version 14.0, by whole blocks,
  # since a new character of a script stands in a block of the script.
  #
  # Left out are scripts whose letters stand as they are typed (Thai, Lao, Tai Viet, New Tai
  # Lue), where only the marks may sit less well than a shaping program puts them; the joiner
  # U+200D, as in emoji made of several; shorthands and hieroglyphs; what came after 14.0.
  RightToLeft = [
    # Bidi_Class R or AL, and the controls RLM, RLE, RLO and RLI.
    0x0590 .. 0x08FF, # Hebrew, Arabic, Syriac, Thaana, N'Ko, Samaritan, Mandaic
    0x200F .. 0x200F,
    0x202B .. 0x202B,
    0x202E .. 0x202E,
    0x2067 .. 0x2067,
    0xFB1D .. 0xFDFF, # Hebrew and Arabic presentation forms
    0xFE70 .. 0xFEFE, # Arabic presentation forms
    0x10800 .. 0x10FFF, # Cypriot to Elymaic
    0x1E800 .. 0x1EFFF, # Mende Kikakui, Adlam, Arabic mathematical letters
  ]
  Joining = [
    # Joining_Type D, R or L, Hangul_Syllable_Type L, V or T, Indic_Positional_Category
    # Left, or Indic_Syllabic_Category Virama, Invisible_Stacker or Consonant_Subjoined.
    0x0900 .. 0x0DFF, # Devanagari to Sinhala
    0x0F00 .. 0x109F, # Tibetan, Myanmar
    0x1100 .. 0x11FF, # Hangul Jamo. The syllables from U+AC00 on are whole.
    0x1780 .. 0x18AF, # Khmer, Mongolian
    0x1900 .. 0x194F, # Limbu
    0x1A00 .. 0x1AAF, # Buginese, Tai Tham
    0x1B00 .. 0x1C4F, # Balinese, Sundanese, Batak, Lepcha
    0xA800 .. 0xA82F, # Syloti Nagri
    0xA840 .. 0xA8FF, # Phags-pa, Saurashtra, more of Devanagari
    0xA960 .. 0xAA7F, # More Hangul Jamo, Javanese, Cham, more of Myanmar
    0xAAE0 .. 0xAAFF, # More of Meetei Mayek
    0xABC0 .. 0xABFF, # Meetei Mayek
    0xD7B0 .. 0xD7FF, # More Hangul Jamo
    0x11000 .. 0x110CF, # Brahmi, Kaithi
    0x11100 .. 0x1184F, # Chakma to Dogra
    0x11900 .. 0x11AAF, # Dives Akuru, Nandinagari, Zanabazar Square, Soyombo
    0x11C00 .. 0x11EFF, # Bhaiksuki to Makasar
  ]

func isIn(r: Rune, ranges: openArray[Slice[int]]): bool =
  result = false
  for range in ranges:
    if int(r) in range:
      return true

func isControl*(r: Rune): bool =
  ## Fonts give line ends and the like a blank glyph, which would hide them in the text.
  ## U+2028 and U+2029 are line ends as well.
  let code = int(r)
  result = code in 0 .. 0x1F or code in 0x7F .. 0x9F or code == 0x2028 or code == 0x2029

func rightToLeft*(r: Rune): bool =
  ## Whether `r` is a letter of a script that runs from right to left, which `FontFace` refuses.
  r.isIn(RightToLeft)

func joining*(r: Rune): bool =
  ## Whether `r` is a letter of a script whose letters join or change places: `FontFace` refuses it.
  r.isIn(Joining)

proc cannotEncode(font: StandardFont, r: Rune) {.noinline, noreturn.} =
  let hex = toHex(int(r)).strip(leading = true, trailing = false, chars = {'0'})
  var message = $font & " cannot encode U+" & hex.align(4, '0')
  # FontFace refuses these too, so the advice would name a font that fails as well.
  if not (r.isControl or r.rightToLeft or r.joining):
    message.add ". Try liberationFace() from nimPDFio/liberation or use newFontFace " &
      "with a TrueType font that covers it."
  raise (ref PdfEncodingError)(msg: message, rune: r)

template walkCodes(s: string, codeOf: untyped, body: untyped) =
  # One encoding for the whole string: `codeOf` is chosen by the caller.
  let bad = validateUtf8(s)
  if bad >= 0:
    raise newException(PdfValueError, "invalid UTF-8 at byte " & $bad)
  var i = 0
  while i < s.len:
    let start {.inject.} = i
    var r {.inject.}: Rune
    fastRuneAt(s, i, r)
    # validateUtf8 checks byte structure but permits non-shortest forms and non-scalars.
    if i - start != r.size or int(r) in 0xD800 .. 0xDFFF or int(r) > 0x10FFFF:
      raise newException(PdfValueError, "invalid UTF-8 at byte " & $start)
    let code {.inject.} = codeOf(r)
    body

func firstUnencodable*(font: StandardFont, s: string): int =
  ## Returns the UTF-8 byte index of the first character `font` cannot show,
  ## or -1 if all fit. Invalid UTF-8 raises `PdfValueError`.
  result = -1
  case font
  of sfSymbol:
    walkCodes(s, symbolCode):
      if code < 0 and result == -1:
        result = start
  of sfZapfDingbats:
    walkCodes(s, dingbatCode):
      if code < 0 and result == -1:
        result = start
  else:
    walkCodes(s, winAnsi):
      if code < 0 and result == -1:
        result = start

iterator encodedBytes*(font: StandardFont, s: string): char {.inline.} =
  ## Yields one byte per character, in the encoding of `font`: WinAnsiEncoding,
  ## or the font's own for Symbol and ZapfDingbats. The encoding is chosen once
  ## for `s`. Raises `PdfValueError` for malformed UTF-8 and `PdfEncodingError`
  ## for a character the font cannot show.
  case font
  of sfSymbol:
    walkCodes(s, symbolCode):
      if code < 0:
        cannotEncode(font, r)
      yield char(code)
  of sfZapfDingbats:
    walkCodes(s, dingbatCode):
      if code < 0:
        cannotEncode(font, r)
      yield char(code)
  else:
    walkCodes(s, winAnsi):
      if code < 0:
        cannotEncode(font, r)
      yield char(code)

func checkSize*(size: float64) =
  ## Raises `PdfValueError` unless the font size is finite and between
  ## 0.000001 and 1e12 points, inclusive.
  if not (size >= 1e-6 and size <= 1e12):
    raise newException(PdfValueError, "invalid PDF font size " & $size)

func textWidth*(font: StandardFont, size: float64, s: string): float64 =
  ## Returns the advance in points for UTF-8 text at the given point size,
  ## without kerning, as `Content.text` draws it.
  ## Raises `PdfEncodingError` for an unsupported character. The message names a TrueType font
  ## to try only for a character one can write: not for a line end or a script `FontFace` refuses.
  ## Raises `PdfValueError` for invalid UTF-8 or a size outside 0.000001 to 1e12 points.
  checkSize(size)
  if font in CourierFonts:
    var count = 0
    for _ in font.encodedBytes(s):
      inc count
    result = float64(count) * size * 0.6
  else:
    # A 32-bit int overflows on about 2.3 million Helvetica W before scaling.
    var units: int64 = 0
    for b in font.encodedBytes(s):
      units += int64(Advances[font][byte(b)])
    result = float64(units) * size / 1000
