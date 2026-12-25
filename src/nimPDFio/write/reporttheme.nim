## The look of a report and what follows from it alone: the styles of its text and where
## the text stands on a page.

import std/options
import ../[content, objects, stdfonts]
from ../document import PageSize
import ./[reporttable, textlayout]

type
  ReportTheme* = object
    ## Fonts, colours and dimensions in points. A margin left at `none` is worked out
    ## from the page's size, for lines of 60 to 90 letters on A4 and Letter. Set one
    ## with `some(36.0)`; the others are still worked out.
    ##
    ## Set a font with `toTextFont`, as in `ReportTheme(bodyFont: toTextFont(sfTimesRoman))`.
    ## `toTextFont(newFontFace(bytes))` takes a font file. The fonts that are not set stay
    ## as they are, and the head of a table has its own in `table.headFont`.
    bodyFont*: TextFont = TextFont(fromFile: false, standard: sfHelvetica)
    boldFont*: TextFont = TextFont(fromFile: false, standard: sfHelveticaBold)
    italicFont*: TextFont = TextFont(fromFile: false, standard: sfHelveticaOblique)
    headingFont*: TextFont = TextFont(fromFile: false, standard: sfHelveticaBold)
    bodySize*: float64 = 11
    headingSizes*: array[1 .. 3, float64] = [23.0, 17, 13]
    bodyColor*: PdfColor = rgb(0.13, 0.17, 0.21)
    headingColor*: PdfColor = rgb(0.11, 0.23, 0.32)
    lineGap*: float64 = 4 ## Minimum room below the baseline.
    headingAbove*: array[1 .. 3, float64] = [18.0, 14, 8]
      ## Extra room above a heading of each level, none at the top of a page.
    headingBelow*: array[1 .. 3, float64] = [10.0, 6, 3]
      ## Extra room below a heading of each level.
    paragraphGap*: float64 = 8 ## Extra room after a paragraph.
    left*, right*: Option[float64]
      ## `none` leaves a column of 425 points in the middle, with margins of at least 28.
    top*: Option[float64] ## `none` is a twelfth of the page's height, at least 28.
    bottom*: Option[float64] ## `none` is 10 more than `top` at `none`, at least 52.
    footerSize*: float64 = 8 ## Of the line with the page number, in `bodyFont`.
    footerColor*: PdfColor = rgb(0.36, 0.41, 0.46)
    footerAlign*: TextAlign = taRight ## Where that line stands between the side margins.
    table*: TableStyle ## The look of every table.

  PartStyle = enum
    psPlain
    psBold
    psItalic
    psRun

  ReportPart* = object
    ## Text of a paragraph or of a table's cell in a theme style or in an explicit
    ## `TextRun`.
    case style: PartStyle
    of psRun:
      run: TextRun
    else:
      text: string

  Edges* = object
    ## Where the text of a page ends, in points from the left and the bottom of the page.
    left*, right*, top*, bottom*: float64

const FurthestPoint* = 1e12 ## The largest coordinate or length a report takes.

func toReportPart*(text: sink string): ReportPart =
  ## Uses the theme's body style.
  ReportPart(style: psPlain, text: text)

func toReportPart*(run: sink TextRun): ReportPart =
  ## Uses the run's font, size and optional colour.
  ReportPart(style: psRun, run: run)

func toReportPart*(part: sink ReportPart): ReportPart {.inline.} =
  ## Keeps the selected style when a paragraph mixes strings and parts.
  part

func toReportPart*(number: SomeInteger): ReportPart =
  ## Writes a whole number in digits, in the theme's body style. There is none for a
  ## float: how it is rounded is the caller's, as in `formatFloat(x, ffDecimal, 2)`.
  ReportPart(style: psPlain, text: $number)

func bold*(text: sink string): ReportPart =
  ## Uses the theme's bold body font.
  ReportPart(style: psBold, text: text)

func italic*(text: sink string): ReportPart =
  ## Uses the theme's italic body font.
  ReportPart(style: psItalic, text: text)

func edges*(size: PageSize, theme: ReportTheme): Edges =
  ## The edges of the text on a page of `size`, with the margins at `none` worked out.
  let side = max(28.0, (size.width - 425) / 2)
  let top = max(28.0, size.height / 12)
  Edges(
    left: theme.left.get(side),
    right: size.width - theme.right.get(side),
    top: size.height - theme.top.get(top),
    bottom: theme.bottom.get(max(52.0, top + 10)),
  )

func spacing(value: float64): bool {.inline.} =
  value >= 0 and value <= FurthestPoint

proc requireMargins(theme: ReportTheme) =
  for (name, margin) in [
    ("left", theme.left),
    ("right", theme.right),
    ("top", theme.top),
    ("bottom", theme.bottom),
  ]:
    if not spacing(margin.get(0)):
      raise newException(
        PdfValueError,
        "report margin " & name & " outside 0..1e12 points: " & $margin.get,
      )

proc requireRoom(theme: ReportTheme, size: PageSize) =
  let
    edges = edges(size, theme)
    width = edges.right - edges.left
    height = edges.top - edges.bottom
  if not (width > 0 and height > 0):
    raise newException(
      PdfValueError,
      "report margins leave no room for text on the page: width " & $width & ", height " &
        $height & " points",
    )

proc requireGaps(theme: ReportTheme) =
  var gapsFit = spacing(theme.paragraphGap)
  for level in 1 .. 3:
    gapsFit =
      gapsFit and spacing(theme.headingAbove[level]) and
      spacing(theme.headingBelow[level])
  if not gapsFit:
    raise newException(PdfValueError, "report block spacing outside 0..1e12 points")

proc check*(theme: ReportTheme, size: PageSize) =
  ## Raises `PdfValueError` for a margin or gap outside 0..1e12 points, for margins that
  ## leave no room for text on a page of `size`, and for a dimension or colour of `table`
  ## that cannot be represented.
  theme.requireMargins()
  theme.requireRoom(size)
  theme.requireGaps()
  theme.table.check()

func resolve*(theme: ReportTheme, part: ReportPart, plainFont: TextFont): TextRun =
  ## The run that `part` stands for, with `plainFont` for text without a style of its own.
  let color = some(theme.bodyColor)
  case part.style
  of psRun:
    result = part.run
    result.color = some(result.color.get(theme.bodyColor))
  of psPlain, psBold, psItalic:
    let font = [plainFont, theme.boldFont, theme.italicFont][part.style.ord]
    result = TextRun(text: part.text, font: font, size: theme.bodySize, color: color)

func resolve*(theme: ReportTheme, part: ReportPart): TextRun {.inline.} =
  ## The run that `part` stands for, with plain text in the theme's body font.
  theme.resolve(part, theme.bodyFont)
