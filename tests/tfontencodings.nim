## First failed with the encoding module absent. Removing the dash check fills holes.
## Glyph tests first failed without glyphnames. Removing scalar, hex, width, prefix,
## suffix or list checks admits invalid names or loses valid characters. Never setting
## `unknown` hides the lost part of a joined name.
import std/[assertions, options, os, sets, strutils, unicode]
import nimPDFio/fonts/[encodings, glyphnames]
import ../tools/makeglyphlist
import ./fuzz/fglyphname

func known(text: string): GlyphText =
  GlyphText(text: text)

func partial(text: string): GlyphText =
  GlyphText(text: text, unknown: true)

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
  doAssert glyphText("uni004100") == partial("")
  doAssert glyphText("uni00e9") == partial("")
  doAssert glyphText("u041") == partial("")
  doAssert glyphText("uDFFF") == partial("")
  doAssert glyphText("Lcommaaccent") == known("\u013B")
  doAssert glyphText("uni20AC0308") == known("€\u0308")
  doAssert glyphText("u1040C") == known("\u{1040C}")
  doAssert glyphText("u0041") == known("A")
  doAssert glyphText("u10FFFF") == known("\u{10FFFF}")
  doAssert glyphText("uni0000D7FFE000FFFF") == known("\0\uD7FF\uE000\uFFFF")
  doAssert glyphText("A.swash_B") == known("A")
  doAssert glyphText("f_f_i") == known("ffi")
  doAssert glyphText("ffi") == known("\uFB03")
  doAssert glyphText("Lcommaaccent_uni20AC0308_u1040C.alternate") ==
    known("\u013B€\u0308\u{1040C}")
  doAssert glyphText("_A__missing_B_") == partial("AB")
  doAssert glyphText("A_uni0041D800_B") == partial("AB")
  doAssert glyphText("a1") == partial("")
  doAssert glyphText("a1_A.uni0041", zapf = true) == known("✁A")
  for name in [
    "", ".notdef", "unknown", "A\0", "uni", "uni123", "uni00410", "uniD800DC00",
    "u110000", "u0000041", "u00ff", "u+041", "x0041", "xxx0041", "uni0041ZZZZ",
  ]:
    doAssert glyphText(name) == partial(""), "invalid " & name

block unknownParts:
  doAssert glyphText("Alpha_Beta") == known("ΑΒ")
  for name in ["Alpha_nosuch_Beta", "nosuch_Alpha_Beta", "Alpha_Beta_nosuch.alt"]:
    doAssert glyphText(name) == partial("ΑΒ"), name
  for name in ["_A", "A_", "A_.alt"]:
    doAssert glyphText(name) == partial("A"), "empty part in " & name
  # What follows the dot is no part of the name.
  doAssert glyphText("A.nosuch_uniD800") == known("A")
  doAssert glyphText("A_a1") == partial("A")
  doAssert glyphText("A_a1", zapf = true) == known("A✁")

block adobeLists:
  for zapf in [false, true]:
    let file = if zapf: "zapfdingbats.txt" else: "glyphlist.txt"
    var names: HashSet[string]
    for line in lines(root / "tests/data/fonts" / file):
      if not line.startsWith("#"):
        let fields = line.split(';')
        let name = fields[0]
        names.incl name
        var expected = ""
        for hex in fields[1].split(' '):
          expected.add Rune(parseHexInt(hex))
        doAssert glyphText(name, zapf) == known(expected), name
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

block licence:
  # The terms ask to keep "the above copyright notice", so it must stand above them.
  const notice = "Copyright 2002-2019 Adobe (http://www.adobe.com/).\n"
  doAssert readFile(root / "tests/data/fonts/LICENSE.md").startsWith(notice)
  for file in ["glyphlist.txt", "zapfdingbats.txt"]:
    doAssert ("# " & notice) in readFile(root / "tests/data/fonts" / file), file

block fuzzTwin:
  for seed in glyphNameSeeds():
    checkGlyphName(seed.toOpenArrayByte(0, seed.high))
