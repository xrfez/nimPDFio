## StandardFont was initially missing. Removing UTF-8 checks, the
## unencodable character checks or the size check broke these cases.
## Without the other twelve fonts it did not compile. Dropping the three Greek
## letters of Symbol, measuring a proportional font by Courier's advance, or
## taking a symbolic font's characters for WinAnsi ones broke the last blocks.
## Exporting the script questions from `nimPDFio` (the `scriptsStayOut` block) broke that block.

import std/[assertions, os, parseutils, strutils, unicode]
import nimPDFio
import nimPDFio/stdfonts

const
  Courier = {sfCourier, sfCourierBold, sfCourierOblique, sfCourierBoldOblique}
  Symbolic = {sfSymbol, sfZapfDingbats}
  Afm = currentSourcePath().parentDir / "data" / "fonts" / "afm"

block scriptsStayOut:
  # The script questions stand in scripts.nim and are not part of what `import nimPDFio` gives.
  doAssert not compiles(isControl(Rune(0x0A)))
  doAssert not compiles(isRightToLeft(Rune(0x05D0)))
  doAssert not compiles(isJoining(Rune(0x0915)))

block winAnsi:
  # ISO 32000-1, Annex D.2. Use the canonical bullet at 0x95.
  const extras = [
    (0x80, "€"),
    (0x82, "‚"),
    (0x83, "ƒ"),
    (0x84, "„"),
    (0x85, "…"),
    (0x86, "†"),
    (0x87, "‡"),
    (0x88, "ˆ"),
    (0x89, "‰"),
    (0x8A, "Š"),
    (0x8B, "‹"),
    (0x8C, "Œ"),
    (0x8E, "Ž"),
    (0x91, "‘"),
    (0x92, "’"),
    (0x93, "“"),
    (0x94, "”"),
    (0x95, "•"),
    (0x96, "–"),
    (0x97, "—"),
    (0x98, "˜"),
    (0x99, "™"),
    (0x9A, "š"),
    (0x9B, "›"),
    (0x9C, "œ"),
    (0x9E, "ž"),
    (0x9F, "Ÿ"),
  ]
  var input, expected: string
  for b in 0 .. 255:
    if b in 32 .. 126 or b >= 160:
      input.add Rune(b).toUTF8
      if char(b) in {'(', ')', '\\'}:
        expected.add '\\'
      expected.add char(b)
    else:
      for (code, glyph) in extras:
        if b == code:
          input.add glyph
          expected.add char(b)
  for font in StandardFont:
    if font notin Symbolic:
      var c: Content
      c.text(0, 0, font, 10, input)
      doAssert "(" & expected & ") Tj" in c.bytes
      if font in Courier:
        doAssert font.textWidth(10, input) == 218 * 6
      doAssert font.firstUnencodable(input) == -1
  var accepted = 0
  for code in 0 .. 0x10FFFF:
    if code notin 0xD800 .. 0xDFFF:
      let offset = sfCourier.firstUnencodable(Rune(code).toUTF8)
      doAssert offset in [-1, 0]
      if offset == -1:
        inc accepted
  doAssert accepted == 218, "unexpected WinAnsi repertoire"

block metrics:
  for font in StandardFont:
    if font in Symbolic:
      doAssert font.firstUnencodable("  a") == 2, $font
    else:
      doAssert font.firstUnencodable("±3°≤→") == 5, "wrong UTF-8 byte offset"
    if font in Courier:
      doAssert font.textWidth(12.5, "±3°") == 22.5
    doAssert font.firstUnencodable("") == -1
    doAssert font.textWidth(10, "") == 0
    for bad in [0.0, -1.0, 1e-9, 1e13, Inf, -Inf, NaN]:
      doAssertRaises PdfValueError:
        discard font.textWidth(bad, "")
    try:
      discard font.textWidth(12, " 😀")
      doAssert false, "measured unsupported text"
    except PdfEncodingError as e:
      doAssert "U+1F600" in e.msg

block malformed:
  for bad in [
    "\x80", "\xFF", "\xC0\xAF", "\xC2", "\xE2\x82", "\xF0\x90\x80", "\xE2A\x80",
    "\xE0\x81\x81", "\xF0\x80\x80\x80", "\xED\xA0\x80", "\xF4\x90\x80\x80",
    "\xF8\x88\x80\x80\x80",
  ]:
    doAssertRaises PdfValueError:
      discard sfCourier.firstUnencodable("a" & bad)
    doAssertRaises PdfValueError:
      discard sfCourierBold.textWidth(12, bad)

block textFonts:
  # From Adobe's metrics. "AV" would be narrower with kerning.
  const widths: array[sfCourier .. sfTimesBoldItalic, float] = [
    3000.0, 3000.0, 3000.0, 3000.0, 2667.0, 2834.0, 2667.0, 2834.0, 2750.0, 2805.0,
    2472.0, 2640.0,
  ]
  for font, width in widths:
    doAssert font.textWidth(1000, "AV.im") == width, $font
    doAssert font.firstUnencodable("Ω✓") == 0, $font

block symbolicFonts:
  # The AFM files give the code of each glyph in a symbolic font and its width.
  for (font, characters) in [(sfSymbol, 192), (sfZapfDingbats, 202)]:
    var widths: array[256, int]
    for line in lines(Afm / $font & ".afm"):
      var code, width, at: int
      if line.startsWith("C "):
        at = 2 + line.parseInt(code, 2)
        at = line.find("WX ", at) + 3
        doAssert line.parseInt(width, at) > 0, line
        if code >= 0:
          widths[code] = width
    var count = 0
    var seen: set[char]
    for code in 0 .. 0xFFFF:
      let s = $Rune(code)
      if code notin 0xD800 .. 0xDFFF and font.firstUnencodable(s) == -1:
        inc count
        for b in font.encodedBytes(s):
          seen.incl b
          doAssert font.textWidth(1000, s) == float(widths[ord(b)]),
            $font & " U+" & toHex(code, 4)
    doAssert count == characters, $font & " " & $count
    for code in 0 .. 255:
      doAssert (char(code) in seen) == (widths[code] > 0), $font & " " & $code

  for (font, text, bytes) in [
    (sfSymbol, "αβ∑", "ab\xE5"),
    (sfSymbol, "ΔΩμ", "DWm"),
    (sfSymbol, "∆\u2126µ", "DWm"),
    (sfSymbol, "(∴)", "\\(\\\\\\)"),
    (sfZapfDingbats, "✓", "3"),
  ]:
    var c: Content
    c.text(0, 0, font, 10, text)
    doAssert "(" & bytes & ") Tj" in c.bytes, c.bytes

  for (font, lacking) in [
    (sfSymbol, "a"),
    (sfSymbol, "-"),
    (sfSymbol, "✓"),
    (sfZapfDingbats, "a"),
    (sfZapfDingbats, "α"),
  ]:
    doAssert font.firstUnencodable(" " & lacking) == 1
    var c: Content
    doAssertRaises PdfEncodingError:
      c.text(0, 0, font, 10, lacking)
    doAssert c.bytes == ""
    doAssertRaises PdfEncodingError:
      discard font.textWidth(10, lacking)

block wideRun:
  # 2,274,877 Helvetica W overflow a 32-bit int before scaling (944 * count).
  const count = 2_274_877
  var wide = newStringOfCap(count)
  for _ in 1 .. count:
    wide.add 'W'
  doAssert sfHelvetica.textWidth(1000, wide) == 944.0 * count

block encodingAdvice:
  # Without the advice, the error names the character but gives no way to write it.
  var c: Content
  try:
    c.text(72, 700, sfHelvetica, 12, "≤")
    doAssert false, "Helvetica accepted U+2264"
  except PdfEncodingError as error:
    doAssert error.rune == Rune(0x2264)
    doAssert error.msg ==
      "Helvetica cannot encode U+2264. Try liberationFace() from " &
      "nimPDFio/liberation or use newFontFace with a TrueType font that covers it.",
      error.msg
