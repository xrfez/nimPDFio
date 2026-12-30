## Bundled Liberation TrueType fonts for writing PDFs. To draw text in a file that lacks
## its font, see `nimPDFio/standins`. The family and style are constants: a value known only
## at run time is a type mismatch, so a `case` calls the proc once for each choice.

include ./buildmode

import ./write/[fontface, reporttable, reporttheme, textlayout]

type
  LiberationFamily* = enum
    ## The bundled typefaces.
    lfSans = "Sans"
    lfSerif = "Serif"
    lfMono = "Mono"

  LiberationStyle* = enum
    ## The four faces of each family.
    lsRegular = "Regular"
    lsBold = "Bold"
    lsItalic = "Italic"
    lsBoldItalic = "BoldItalic"

proc liberationFace*(
    family: static[LiberationFamily] = lfSans,
    style: static[LiberationStyle] = lsRegular,
): FontFace =
  ## Reads the selected face. Only the selected font's bytes are linked by this call.
  ## Keep the result to use in any number of documents or threads.
  const bytes = staticRead("standins/Liberation" & $family & "-" & $style & ".ttf")
  newFontFace(bytes)

proc liberationTheme*(family: static[LiberationFamily] = lfSans): ReportTheme =
  ## Reads a family for the body, bold, italic, heading and table heading of a report.
  ## Page numbers use the body face. Keep the theme to use in more than one report.
  ## For bold italic, use a `textRun` with `liberationFace(family, lsBoldItalic)`.
  let bold = toTextFont(liberationFace(family, lsBold))
  ReportTheme(
    bodyFont: toTextFont(liberationFace(family)),
    boldFont: bold,
    italicFont: toTextFont(liberationFace(family, lsItalic)),
    headingFont: bold,
    table: TableStyle(headFont: bold),
  )
