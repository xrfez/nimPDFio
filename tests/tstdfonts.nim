## StandardFont was initially missing. Removing UTF-8 checks, the
## unencodable character checks or the size check broke these cases.

import std/[assertions, strutils, unicode]
import nimPDFio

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
    var c: Content
    c.text(0, 0, font, 10, input)
    doAssert "(" & expected & ") Tj" in c.bytes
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
    doAssert font.firstUnencodable("±3°≤→") == 5, "wrong UTF-8 byte offset"
    doAssert font.firstUnencodable("") == -1
    doAssert font.textWidth(10, "") == 0
    doAssert font.textWidth(12.5, "±3°") == 22.5
    for bad in [0.0, -1.0, 1e-9, 1e13, Inf, -Inf, NaN]:
      doAssertRaises PdfValueError:
        discard font.textWidth(bad, "")
    try:
      discard font.textWidth(12, "a😀")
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
