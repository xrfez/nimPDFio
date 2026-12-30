## Liberation TrueType fonts for drawing text whose font is missing from a PDF. To write a PDF
## with these fonts, see `nimPDFio/liberation`.
## Pass `liberationFonts()` as the `fonts` argument to `drawList`, or choose a family
## and pass its faces to `standIns`. Keep the result to use on more than one page.

include ./buildmode

import ./text/standin

const liberationLicense* = staticRead("standins/LICENSE")
  ## The copyright notices and SIL Open Font License 1.1 for the bundled fonts.

template liberationFamily(family: static string, styles: set[FaceStyle]): seq[StandIn] =
  block:
    const
      Regular = staticRead("standins/Liberation" & family & "-Regular.ttf")
      Bold = staticRead("standins/Liberation" & family & "-Bold.ttf")
      Italic = staticRead("standins/Liberation" & family & "-Italic.ttf")
      BoldItalic = staticRead("standins/Liberation" & family & "-BoldItalic.ttf")
    @[
      initStandIn(Regular, styles),
      initStandIn(Bold, styles + {fsBold}),
      initStandIn(Italic, styles + {fsItalic}),
      initStandIn(BoldItalic, styles + {fsBold, fsItalic}),
    ]

proc liberationSans*(): seq[StandIn] =
  ## Reads Liberation Sans in regular, bold, italic and bold italic order.
  liberationFamily("Sans", {})

proc liberationSerif*(): seq[StandIn] =
  ## Reads Liberation Serif in regular, bold, italic and bold italic order.
  liberationFamily("Serif", {fsSerif})

proc liberationMono*(): seq[StandIn] =
  ## Reads Liberation Mono in regular, bold, italic and bold italic order.
  liberationFamily("Mono", {fsFixed})

proc liberationFonts*(): StandIns =
  ## Reads all twelve faces of Liberation Sans, Serif and Mono for `drawList`.
  standIns(liberationSans() & liberationSerif() & liberationMono())
