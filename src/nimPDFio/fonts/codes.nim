## What a font answers about a code: its text, its glyph and its metrics. Also the kinds of
## fonts, and the parts of one that can be at fault.

type
  FontKind* = enum
    ## The kinds of fonts. `$` gives the /Subtype, that of the descendant for a composite
    ## font: the last two.
    ftType1 = "Type1"
    ftMmType1 = "MMType1"
    ftTrueType = "TrueType"
    ftType3 = "Type3"
    ftCidType0 = "CIDFontType0"
    ftCidType2 = "CIDFontType2"

  FontPart* = enum ## A part of a font that can be missing, damaged or not read here.
    fpSubtype = "kind of font"
    fpProgram = "font program"
    fpEncoding = "encoding"
    fpToUnicode = "Unicode map"
    fpWidths = "widths"

  TextSource* = enum ## Where the text of a code comes from.
    tsNone ## Nothing says what the code means.
    tsToUnicode ## The font's /ToUnicode map.
    tsEncoding ## A glyph name of the font's encoding or of its program.
    tsGuessed
      ## Likely, but not said by the file: from the shape's place in the program's
      ## Unicode table, from an encoding the file does not name, or only a part of it.

  CodeText* = object ## The text of a code.
    text*: string ## UTF-8, one character or several. Empty only for `tsNone`.
    source*: TextSource

  GlyphStatus* = enum ## Whether a code has a glyph number, or why it has none.
    gsNoGlyph ## The font program has no glyph for the code.
    gsFound
    gsNotEmbedded ## The file holds no program for the font.
    gsUnsupported
      ## The glyphs of such a program are not told here: Type 1 or CFF in a composite font,
      ## CFF2, WOFF, or the drawings of a Type 3 font.
    gsDamaged ## The program cannot be read.

  CodeGlyph* = object ## The glyph of a code.
    number*: int ## The glyph in the embedded font program. 0 unless found.
    status*: GlyphStatus

  SimpleCode* = object ## What a font says about one code.
    text*: CodeText
    glyph*: CodeGlyph
    width*: float64 ## In em.

  VerticalMetrics* = object ## How a code is set in vertical writing, in em.
    advance*: float64 ## Movement along the column, negative downwards.
    originX*, originY*: float64
      ## The point that is put on the column, counted from the glyph's horizontal origin.
