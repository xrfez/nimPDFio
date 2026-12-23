## First failed with the encoding module absent. Removing the dash check fills holes.
import std/[assertions, options]
import nimPDFio/fonts/encodings

block coverage:
  for enc in SimpleEncoding:
    var count = 0
    for code in low(byte) .. high(byte):
      if enc.glyphName(code).isSome:
        inc count
    doAssert count == [149, 224, 208, 165, 189, 202][ord(enc)], $enc & " " & $count
    doAssert enc.glyphName(31).isNone
    doAssert enc.glyphName(32) == some("space")

block standard:
  doAssert StandardEncoding.glyphName(39) == some("quoteright")
  doAssert StandardEncoding.glyphName(96) == some("quoteleft")
  doAssert StandardEncoding.glyphName(169) == some("quotesingle")
  doAssert StandardEncoding.glyphName(174) == some("fi")
  doAssert StandardEncoding.glyphName(251) == some("germandbls")
  doAssert StandardEncoding.glyphName(255).isNone

block windows:
  for code in [0x7F, 0x81, 0x8D, 0x8F, 0x90, 0x95, 0x9D]:
    doAssert WinAnsiEncoding.glyphName(byte(code)) == some("bullet")
  doAssert WinAnsiEncoding.glyphName(0x80) == some("Euro")
  doAssert WinAnsiEncoding.glyphName(0xA0) == some("space")
  doAssert WinAnsiEncoding.glyphName(0xAD) == some("hyphen")
  doAssert WinAnsiEncoding.glyphName(255) == some("ydieresis")

block mac:
  doAssert MacRomanEncoding.glyphName(128) == some("Adieresis")
  doAssert MacRomanEncoding.glyphName(0xCA) == some("space")
  doAssert MacRomanEncoding.glyphName(0xDB) == some("currency")
  doAssert MacRomanEncoding.glyphName(0xF0).isNone
  doAssert MacRomanEncoding.glyphName(255) == some("caron")
  doAssert MacExpertEncoding.glyphName(35) == some("centoldstyle")
  doAssert MacExpertEncoding.glyphName(48) == some("zerooldstyle")
  doAssert MacExpertEncoding.glyphName(90) == some("ffl")
  doAssert MacExpertEncoding.glyphName(251) == some("Ringsmall")

block symbolic:
  doAssert Symbol.glyphName(65) == some("Alpha")
  doAssert Symbol.glyphName(97) == some("alpha")
  doAssert Symbol.glyphName(160) == some("Euro")
  doAssert Symbol.glyphName(240).isNone
  doAssert Symbol.glyphName(254) == some("bracerightbt")
  doAssert ZapfDingbats.glyphName(35) == some("a202")
  doAssert ZapfDingbats.glyphName(128) == some("a89")
  doAssert ZapfDingbats.glyphName(161) == some("a101")
  doAssert ZapfDingbats.glyphName(240).isNone
  doAssert ZapfDingbats.glyphName(254) == some("a191")
