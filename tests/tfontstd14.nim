## First failed without std14. Bypassing the glyph or font match admits unknown
## names. Removing subset checks accepts malformed tags or loses tagged fonts.
## Removing missing-height handling breaks Symbol. Changing table sharing,
## notice deduplication or row spacing makes the generated source differ.
## Removing any alias, or the dropping of spaces, loses a name in `aliases` or
## `spaces`. Leaving Adobe's terms out of the tool fails `adobeTerms`.
import std/[assertions, options, os, strutils, tables]
import nimPDFio/fonts/std14
import ../tools/makestd14

const Root = currentSourcePath.parentDir.parentDir

block adobeMetrics:
  var count = 0
  for font in Std14Font:
    let name = $font
    doAssert findStd14Font(name) == some(font), name
    doAssert findStd14Font("ABCDEF+" & name) == some(font), name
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

proc checkFont(name: string, font: Std14Font) =
  doAssert findStd14Font(name) == some(font), name
  doAssert findStd14Font("ZYXWVU+" & name) == some(font), "subset of " & name

proc checkStyles(family: string, fonts: array[4, Std14Font]) =
  checkFont(family, fonts[0])
  for i, style in ["Bold", "Italic", "BoldItalic"]:
    checkFont(family & "," & style, fonts[i + 1])
    checkFont(family & "-" & style, fonts[i + 1])

proc checkPostScript(family: string, fonts: array[4, Std14Font]) =
  for i, style in ["", "-Bold", "-Italic", "-BoldItalic"]:
    checkFont(family & style & "MT", fonts[i])

const
  CourierFonts = [Courier, CourierBold, CourierOblique, CourierBoldOblique]
  HelveticaFonts = [Helvetica, HelveticaBold, HelveticaOblique, HelveticaBoldOblique]
  TimesFonts = [TimesRoman, TimesBold, TimesItalic, TimesBoldItalic]
  SymbolFonts = [Std14Font.Symbol, Symbol, Symbol, Symbol]

block aliases:
  for family in ["Courier", "CourierNew"]:
    checkStyles(family, CourierFonts)
  for family in ["Helvetica", "Arial"]:
    checkStyles(family, HelveticaFonts)
  for family in ["Times", "TimesNewRoman", "TimesNewRomanPS"]:
    checkStyles(family, TimesFonts)
  for family in ["Symbol", "SymbolMT"]:
    checkStyles(family, SymbolFonts)
  checkPostScript("CourierNewPS", CourierFonts)
  checkPostScript("Arial", HelveticaFonts)
  checkPostScript("TimesNewRomanPS", TimesFonts)

block spaces:
  checkStyles("Courier New", CourierFonts)
  checkStyles("Times New Roman", TimesFonts)
  checkFont(" Times New Roman, Bold Italic ", TimesBoldItalic)
  checkFont("Zapf Dingbats", ZapfDingbats)
  doAssert findStd14Font("ABCDEF + Courier New") == some(Courier)

block lookalikes:
  for bad in [
    "", "Arial-Black", "Helvetica-Narrow", "ABCDEF-Arial", "ABCDEFGArial",
    "ABCDE1+Arial", "AbCDEF+Arial", "ABCDE+Arial", "ABCDEFG+Arial", "ABCDEF+",
    "ABCDEF+Arial-Black", "ArialNarrow", "ArialNarrow,Bold", "ArialNarrow-Bold",
    "Arial Narrow", "Arial Black", "ArialUnicodeMS", "Arial Unicode MS",
    "TimesNewRomanMT", "TimesTen", "Symbols", "Helvetica,", "Helvetica,Black", " ",
    "ABCDEF+ ", "ABCDEF+ABCDEF+Arial", "arial", "Arial\0",
  ]:
    doAssert findStd14Font(bad).isNone, "unexpected font " & bad

block adobeTerms:
  # Compared as words, so that the test does not depend on the tool's line breaks.
  let readme = readFile(Root / "tests/data/fonts/afm/readme.txt")
  let start = readme.find("This file and the 14 PostScript(R) AFM files")
  doAssert start >= 0
  let terms = readme.substr(start).splitWhitespace.join(" ")
  doAssert terms.endsWith("to support the use of the AFM files.")
  var head = ""
  for line in lines(Root / "src/nimPDFio/fonts/std14data.nim"):
    if line.startsWith("#"):
      head.add line.substr(1) & " "
  doAssert terms in head.splitWhitespace.join(" "), "Adobe's terms are not in full"

block generated:
  doAssert generateStd14() == readFile(Root / "src/nimPDFio/fonts/std14data.nim")
