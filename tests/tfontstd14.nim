## First failed without std14. Bypassing the glyph or font match admits unknown
## names. Removing subset checks accepts malformed tags or loses tagged fonts.
## Removing missing-height handling breaks Symbol. Changing table sharing,
## notice deduplication or row spacing makes the generated source differ.
import std/[assertions, options, os, strutils, tables]
import nimPDFio/fonts/std14
import ../tools/makestd14

const Root = currentSourcePath.parentDir.parentDir

block adobeMetrics:
  var count = 0
  for font in Std14Font:
    let name = $font
    doAssert std14Font(name) == some(font), name
    doAssert std14Font("ABCDEF+" & name) == some(font), name
    var fields = initTable[string, string]()
    var glyphs = 0
    for line in lines(Root / "tests/data/fonts/afm" / (name & ".afm")):
      if line.startsWith("C "):
        let parts = line.split(';')
        let glyph = parts[2].strip.substr(2)
        let width = parseInt(parts[1].strip.substr(3))
        doAssert font.glyphWidth(glyph) == some(width), name & " " & glyph
        inc glyphs
      else:
        let pair = line.split(' ', 1)
        if pair.len == 2:
          fields[pair[0]] = pair[1].strip
    doAssert glyphs == parseInt(fields["StartCharMetrics"])
    count += glyphs
    for missing in ["", ".notdef", "nosuchglyph", "space\0"]:
      doAssert font.glyphWidth(missing).isNone, name & " missing " & missing
    let m = font.metrics
    for (key, value) in [
      ("Ascender", m.ascent), ("Descender", m.descent), ("CapHeight", m.capHeight)
    ]:
      if key in fields:
        doAssert value == some(parseInt(fields[key])), name & " " & key
      else:
        doAssert value.isNone, name & " " & key
    doAssert m.italicAngle == parseFloat(fields["ItalicAngle"]), name
    doAssert m.fixedPitch == parseBool(fields["IsFixedPitch"]), name
    doAssert m.bbox.join(" ") == fields["FontBBox"], name
  doAssert count == 4172
  doAssert Std14Font.Symbol.glyphWidth("A").isNone
  doAssert Std14Font.Courier.glyphWidth("Alpha").isNone
  doAssert Std14Font.ZapfDingbats.glyphWidth("Alpha").isNone

proc checkStyle(family, ps: string, fonts: array[4, Std14Font]) =
  for i, style in ["", "Bold", "Italic", "BoldItalic"]:
    let suffix =
      if i == 0:
        ""
      else:
        "-" & style
    let comma =
      if i == 0:
        ""
      else:
        "," & style
    for alias in [family & comma, family & suffix, ps & suffix & "MT"]:
      doAssert std14Font(alias) == some(fonts[i]), alias
      doAssert std14Font("ZYXWVU+" & alias) == some(fonts[i]), alias

block aliases:
  checkStyle(
    "Arial", "Arial", [Helvetica, HelveticaBold, HelveticaOblique, HelveticaBoldOblique]
  )
  checkStyle(
    "TimesNewRoman",
    "TimesNewRomanPS",
    [TimesRoman, TimesBold, TimesItalic, TimesBoldItalic],
  )
  checkStyle(
    "CourierNew",
    "CourierNewPS",
    [Courier, CourierBold, CourierOblique, CourierBoldOblique],
  )
  for bad in [
    "", "Arial-Black", "Helvetica-Narrow", "ABCDEF-Arial", "ABCDEFGArial",
    "ABCDE1+Arial", "AbCDEF+Arial", "ABCDE+Arial", "ABCDEFG+Arial", "ABCDEF+",
    "ABCDEF+Arial-Black", "ABCDEF+ABCDEF+Arial", "arial", "Arial\0",
  ]:
    doAssert std14Font(bad).isNone, "unexpected font " & bad

block generated:
  doAssert generateStd14() == readFile(Root / "src/nimPDFio/fonts/std14data.nim")
