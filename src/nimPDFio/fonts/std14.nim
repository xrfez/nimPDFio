## Adobe metrics and BaseFont names for the 14 standard PDF fonts.
import std/[algorithm, options, parseutils, strutils]

include std14data

type
  Std14Font* {.pure.} = enum
    ## Each string value is the canonical PDF BaseFont name.
    Courier = "Courier"
    CourierBold = "Courier-Bold"
    CourierOblique = "Courier-Oblique"
    CourierBoldOblique = "Courier-BoldOblique"
    Helvetica = "Helvetica"
    HelveticaBold = "Helvetica-Bold"
    HelveticaOblique = "Helvetica-Oblique"
    HelveticaBoldOblique = "Helvetica-BoldOblique"
    TimesRoman = "Times-Roman"
    TimesBold = "Times-Bold"
    TimesItalic = "Times-Italic"
    TimesBoldItalic = "Times-BoldItalic"
    Symbol = "Symbol"
    ZapfDingbats = "ZapfDingbats"

  Std14Metrics* = object
    ## Distances are in thousandths of the font size. Symbol and ZapfDingbats
    ## omit ascent, descent and cap height in their Adobe metrics.
    ascent*, descent*, capHeight*: Option[int]
    bbox*: array[4, int] ## Left, bottom, right and top.
    italicAngle*: float ## Degrees counterclockwise from vertical.
    fixedPitch*: bool ## All glyphs have the same advance.

  Face = object
    nameTable, widthTable: int ## Indexes into Names and Widths.
    metrics: Std14Metrics

func height(field: string): Option[int] {.compileTime.} =
  if field == "-":
    none(int)
  else:
    some(parseInt(field))

proc readFaces(): array[Std14Font, Face] {.compileTime.} =
  for line in FaceData.strip.splitLines:
    let f = line.splitWhitespace()
    let font = parseEnum[Std14Font](f[0])
    result[font] = Face(
      nameTable: parseInt(f[1]),
      widthTable: parseInt(f[2]),
      metrics: Std14Metrics(
        ascent: height(f[3]),
        descent: height(f[4]),
        capHeight: height(f[5]),
        bbox: [parseInt(f[6]), parseInt(f[7]), parseInt(f[8]), parseInt(f[9])],
        italicAngle: parseFloat(f[10]),
        fixedPitch: parseBool(f[11]),
      ),
    )

proc readNames(): seq[seq[string]] {.compileTime.} =
  result = @[]
  for row in NameData.split("\n\n"):
    result.add row.splitWhitespace()

proc readWidths(): seq[seq[int16]] {.compileTime.} =
  result = @[]
  for row in WidthData.split("\n\n"):
    var widths: seq[int16] = @[]
    for word in row.splitWhitespace:
      widths.add int16(parseInt(word))
    result.add widths

const
  Faces = readFaces()
  Names = readNames()
  Widths = readWidths()

func metrics*(font: Std14Font): Std14Metrics {.inline, raises: [].} =
  ## Returns the font-wide metrics from Adobe's AFM file.
  Faces[font].metrics

func glyphWidth*(font: Std14Font, name: string): Option[int] {.raises: [].} =
  ## Returns the advance in thousandths of the font size, or none if the
  ## exact glyph name is absent, even for a fixed-pitch font.
  let face = Faces[font]
  let index = Names[face.nameTable].binarySearch(name)
  if index >= 0:
    result = some(int(Widths[face.widthTable][index]))
  else:
    result = none(int)

proc fontNames(): seq[tuple[name: string, font: Std14Font]] {.compileTime.} =
  # Written without spaces. Arial Narrow, Arial Black and Arial Unicode MS have other widths.
  const aliases = [
    Courier: "CourierNew CourierNewPSMT",
    CourierBold: "Courier,Bold CourierNew,Bold CourierNew-Bold CourierNewPS-BoldMT",
    CourierOblique:
      "Courier,Italic Courier-Italic " &
      "CourierNew,Italic CourierNew-Italic CourierNewPS-ItalicMT",
    CourierBoldOblique:
      "Courier,BoldItalic Courier-BoldItalic " &
      "CourierNew,BoldItalic CourierNew-BoldItalic CourierNewPS-BoldItalicMT",
    Helvetica: "Arial ArialMT",
    HelveticaBold: "Helvetica,Bold Arial,Bold Arial-Bold Arial-BoldMT",
    HelveticaOblique:
      "Helvetica,Italic Helvetica-Italic Arial,Italic Arial-Italic Arial-ItalicMT",
    HelveticaBoldOblique:
      "Helvetica,BoldItalic Helvetica-BoldItalic " &
      "Arial,BoldItalic Arial-BoldItalic Arial-BoldItalicMT",
    TimesRoman: "Times TimesNewRoman TimesNewRomanPS TimesNewRomanPSMT",
    TimesBold:
      "Times,Bold TimesNewRoman,Bold TimesNewRoman-Bold " &
      "TimesNewRomanPS,Bold TimesNewRomanPS-Bold TimesNewRomanPS-BoldMT",
    TimesItalic:
      "Times,Italic TimesNewRoman,Italic TimesNewRoman-Italic " &
      "TimesNewRomanPS,Italic TimesNewRomanPS-Italic TimesNewRomanPS-ItalicMT",
    TimesBoldItalic:
      "Times,BoldItalic TimesNewRoman,BoldItalic TimesNewRoman-BoldItalic " &
      "TimesNewRomanPS,BoldItalic TimesNewRomanPS-BoldItalic TimesNewRomanPS-BoldItalicMT",
    Symbol:
      "Symbol,Bold Symbol-Bold Symbol,Italic Symbol-Italic " &
      "Symbol,BoldItalic Symbol-BoldItalic " &
      "SymbolMT SymbolMT,Bold SymbolMT-Bold SymbolMT,Italic SymbolMT-Italic " &
      "SymbolMT,BoldItalic SymbolMT-BoldItalic",
    ZapfDingbats: "",
  ]
  result = @[]
  for font in Std14Font:
    result.add ($font, font)
    for alias in aliases[font].splitWhitespace:
      result.add (alias, font)

const BaseNames = fontNames()

func findStd14Font*(name: string): Option[Std14Font] {.raises: [].} =
  ## Finds the standard font that a decoded BaseFont name, without its slash,
  ## stands for. Besides the 14 names it knows Courier, CourierNew, Helvetica,
  ## Arial, Times, TimesNewRoman, TimesNewRomanPS, Symbol and SymbolMT, each
  ## alone or with Bold, Italic or BoldItalic after a comma or a hyphen, and
  ## PostScript names such as Arial-BoldMT. Every style of Symbol gives Symbol,
  ## which has one set of widths. Case matters, spaces do not. Other names
  ## return none.
  ##
  ## Use the result as a last resort: the file's own `/Widths` and embedded
  ## font come first. A subset mark (six capitals and '+') is ignored here,
  ## but it means that the file carries its own font, whose widths may differ.
  ## A caller that falls back on these widths should report it, so that they
  ## are not taken for the file's own.
  let compact = name.replace(" ", "")
  var start = 0
  if compact.len >= 7 and compact[6] == '+' and compact.skipWhile({'A' .. 'Z'}) == 6:
    start = 7
  for entry in BaseNames:
    if compact.toOpenArray(start, compact.high) ==
        entry.name.toOpenArray(0, entry.name.high):
      return some(entry.font)
  result = none(Std14Font)
