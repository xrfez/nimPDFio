## First failed with the encoding module absent. Removing the dash check fills holes.
## Glyph tests first failed without glyphnames. Removing scalar, hex, width, prefix,
## suffix or list checks admits invalid names or loses valid characters.
import std/[assertions, options, os, sets, strutils, unicode]
import nimPDFio/fonts/[encodings, glyphnames]
import ../tools/makeglyphlist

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

const root = currentSourcePath.parentDir.parentDir

block specification:
  doAssert glyphText("uni004100") == ""
  doAssert glyphText("uni00e9") == ""
  doAssert glyphText("u041") == ""
  doAssert glyphText("uDFFF") == ""
  doAssert glyphText("Lcommaaccent") == "\u013B"
  doAssert glyphText("uni20AC0308") == "€\u0308"
  doAssert glyphText("u1040C") == "\u{1040C}"
  doAssert glyphText("u0041") == "A"
  doAssert glyphText("u10FFFF") == "\u{10FFFF}"
  doAssert glyphText("uni0000D7FFE000FFFF") == "\0\uD7FF\uE000\uFFFF"
  doAssert glyphText("A.swash_B") == "A"
  doAssert glyphText("f_f_i") == "ffi"
  doAssert glyphText("ffi") == "\uFB03"
  doAssert glyphText("Lcommaaccent_uni20AC0308_u1040C.alternate") ==
    "\u013B€\u0308\u{1040C}"
  doAssert glyphText("_A__missing_B_") == "AB"
  doAssert glyphText("A_uni0041D800_B") == "AB"
  doAssert glyphText("a1") == ""
  doAssert glyphText("a1_A.uni0041", zapf = true) == "✁A"
  for name in [
    "", ".notdef", "unknown", "A\0", "uni", "uni123", "uni00410", "uniD800DC00",
    "u110000", "u0000041", "u00ff", "u+041", "x0041", "xxx0041", "uni0041ZZZZ",
  ]:
    doAssert glyphText(name) == "", "invalid " & name

block reverse:
  doAssert glyphName(Rune(0x2701)) == "uni2701"
  doAssert glyphName(Rune(65)) == "A"
  doAssert glyphName(Rune(0x20AC)) == "Euro"
  doAssert glyphName(Rune(0x2701), zapf = true) == "a1"
  doAssert glyphName(Rune(0x0378)) == "uni0378"
  doAssert glyphName(Rune(0x1F600)) == "u1F600"
  doAssert glyphName(Rune(0x10FFFF)) == "u10FFFF"
  for value in [-1, 0xD800, 0xDFFF, 0x110000]:
    doAssert glyphName(Rune(value)) == "", "invalid scalar " & $value

block adobeLists:
  for zapf in [false, true]:
    let file = if zapf: "zapfdingbats.txt" else: "glyphlist.txt"
    var names: HashSet[string]
    var seen: HashSet[Rune]
    for line in lines(root / "tests/data/fonts" / file):
      if not line.startsWith("#"):
        let fields = line.split(';')
        let name = fields[0]
        names.incl name
        var expected = ""
        for hex in fields[1].split(' '):
          expected.add Rune(parseHexInt(hex))
        doAssert glyphText(name, zapf) == expected, name
        if expected.runeLen == 1:
          let rune = expected.runeAt(0)
          if not seen.containsOrIncl(rune):
            doAssert glyphName(rune, zapf) == name, name
          doAssert glyphText(glyphName(rune, zapf), zapf) == expected, name
    doAssert names.len == (if zapf: 201 else: 4281)
    for enc in SimpleEncoding:
      if (enc == ZapfDingbats) == zapf:
        for code in low(byte) .. high(byte):
          let name = enc.glyphName(code).get("")
          if name != "" and name != "space":
            doAssert name in names, name
            if zapf:
              names.excl name
    if zapf:
      doAssert names.len == 0

block generated:
  doAssert generateGlyphList() == readFile(
    root / "src/nimPDFio/fonts/glyphlistdata.nim"
  )
