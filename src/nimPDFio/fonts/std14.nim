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
    names, widths: int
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
      names: parseInt(f[1]),
      widths: parseInt(f[2]),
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
  let index = Names[face.names].binarySearch(name)
  if index >= 0:
    result = some(int(Widths[face.widths][index]))
  else:
    result = none(int)

proc fontNames(): seq[tuple[name: string, font: Std14Font]] {.compileTime.} =
  const aliases = [
    Courier: "CourierNew CourierNewPSMT",
    CourierBold: "CourierNew,Bold CourierNew-Bold CourierNewPS-BoldMT",
    CourierOblique: "CourierNew,Italic CourierNew-Italic CourierNewPS-ItalicMT",
    CourierBoldOblique:
      "CourierNew,BoldItalic CourierNew-BoldItalic CourierNewPS-BoldItalicMT",
    Helvetica: "Arial ArialMT",
    HelveticaBold: "Arial,Bold Arial-Bold Arial-BoldMT",
    HelveticaOblique: "Arial,Italic Arial-Italic Arial-ItalicMT",
    HelveticaBoldOblique: "Arial,BoldItalic Arial-BoldItalic Arial-BoldItalicMT",
    TimesRoman: "TimesNewRoman TimesNewRomanPSMT",
    TimesBold: "TimesNewRoman,Bold TimesNewRoman-Bold TimesNewRomanPS-BoldMT",
    TimesItalic: "TimesNewRoman,Italic TimesNewRoman-Italic TimesNewRomanPS-ItalicMT",
    TimesBoldItalic:
      "TimesNewRoman,BoldItalic TimesNewRoman-BoldItalic TimesNewRomanPS-BoldItalicMT",
    Symbol: "",
    ZapfDingbats: "",
  ]
  result = @[]
  for font in Std14Font:
    result.add ($font, font)
    for alias in aliases[font].splitWhitespace:
      result.add (alias, font)

const BaseNames = fontNames()

func std14Font*(name: string): Option[Std14Font] {.raises: [].} =
  ## Matches a decoded BaseFont name without its slash, including Arial,
  ## CourierNew and TimesNewRoman aliases. Ignores one six-capital subset
  ## tag followed by '+'. Other names return none.
  var start = 0
  if name.len >= 7 and name[6] == '+' and name.skipWhile({'A' .. 'Z'}) == 6:
    start = 7
  for entry in BaseNames:
    if name.toOpenArray(start, name.high) == entry.name.toOpenArray(0, entry.name.high):
      return some(entry.font)
  result = none(Std14Font)
