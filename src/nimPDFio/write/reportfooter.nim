## The line at the foot of a report's pages, with the number of the page and of all pages.
##
## The number of all pages is known only at the end, and where a centred or right-aligned
## line starts depends on it. So a page that names it draws a form of its own for the whole
## line, and the forms are written last. Any other line goes straight onto its page.

import std/[options, parseutils, strutils]
import ../[content, document, objects]
import ./[image, reporttheme, textlayout]

const MostDigits = 8
  # A file ends before its offsets pass ten digits, and a page takes more than 100 bytes.

type ReportFooter* = object
  ## The line of one report, checked. The default value draws nothing.
  text: string # As the caller gave it.
  namesTotal: bool # Whether `$pages` is in it.
  look: TextRun # The font, size and colour, without text.
  align: TextAlign
  size: PageSize
  left, right, baseline: float64
  forms: seq[ImageHandle]
    # Of the pages from the first on, when the line names the total.

func filled(text, page, pages: string): string =
  ## The line with its numbers put in.
  result = ""
  var i = 0
  while i < text.len:
    if text[i] != '$':
      result.add text[i]
      inc i
    elif text.continuesWith("$$", i):
      result.add '$'
      i += 2
    else:
      var name = ""
      i += 1 + text.parseWhile(name, IdentChars, i + 1)
      case name
      of "page":
        result.add page
      of "pages":
        result.add pages
      else:
        raise newException(
          PdfValueError,
          "report footer has \"$" & name &
            "\": it takes $page, $pages, and $$ for a dollar",
        )

func line(footer: ReportFooter, page, pages: string): string =
  ## What the font prints for the line with its numbers. The line does not wrap, so a
  ## zero-width space, which only says where it might, is left out.
  footer.look.font.printed(footer.text.filled(page, pages).replace("\u200B", ""))

proc show(footer: ReportFooter, c: var Content, text: string) =
  let
    width = footer.look.textWidth(text)
    wanted =
      case footer.align
      of taLeft:
        footer.left
      of taRight:
        footer.right - width
      of taCentre:
        (footer.left + footer.right - width) / 2
    # A line wider than the room between the side margins stays on the page.
    x = max(0.0, min(wanted, footer.size.width - width))
  var run = footer.look
  run.text = text
  c.saved:
    c.setFill(run.color.get)
    c.show(x, footer.baseline, run)

proc requireShowable(footer: ReportFooter) =
  ## Raises for a size, colour, font or character that no page could take, and for a line
  ## that some numbers would make wider than the page.
  var widest = 0.0
  try:
    var trial = Content()
    for digit in '0' .. '9':
      let number = repeat(digit, MostDigits)
      let text = footer.line(number, number)
      footer.show(trial, text)
      widest = max(widest, footer.look.textWidth(text))
  except PdfError as error:
    error.msg = "report footer: " & error.msg
    raise
  if not (widest <= footer.size.width):
    raise newException(
      PdfValueError,
      "report footer needs " & shownPoints(widest) & " points, with " & $MostDigits &
        " digits for each number, the page is " & shownPoints(footer.size.width) &
        " wide",
    )

proc initReportFooter*(text: string, theme: ReportTheme, size: PageSize): ReportFooter =
  ## Prepares the line for pages of `size`. Empty text gives one that draws nothing.
  ## `initReport` tells what `text` may hold and what raises.
  result = ReportFooter()
  if text.len > 0:
    let edges = edges(size, theme)
    result = ReportFooter(
      text: text,
      namesTotal: text.filled("", "") != text.filled("", "1"),
      look: TextRun(
        font: theme.bodyFont, size: theme.footerSize, color: some(theme.footerColor)
      ),
      align: theme.footerAlign,
      size: size,
      left: edges.left,
      right: edges.right,
    )
    result.requireShowable()
    let line = wrapped([result.look], size.width)[0] # For its room above and below.
    if not (line.height <= edges.bottom):
      raise newException(
        PdfValueError,
        "report footer needs " & shownPoints(line.height) &
          " points, the bottom margin has " & shownPoints(edges.bottom) &
          ": footer = \"\" leaves it out",
      )
    result.baseline = (edges.bottom - line.height) / 2 + line.below

proc draw*(
    footer: var ReportFooter, document: var PdfDocument, page: var Content, number: int
) =
  ## Draws the line on the page `number`. It cannot fail outside an open scope.
  if footer.namesTotal:
    # A page that the document refused comes again, and has its form already.
    if footer.forms.len < number:
      footer.forms.add document.reserveForm()
    page.image(footer.forms[number - 1], 0, 0, 1, 1)
  elif footer.text.len > 0:
    footer.show(page, footer.line($number, ""))

proc writeTotal*(footer: var ReportFooter, document: var PdfDocument, pages: int) =
  ## Writes the lines that wait for the number of all pages.
  for i, form in footer.forms:
    var line = Content()
    footer.show(line, footer.line($(i + 1), $pages))
    document.putForm(form, footer.size, line)
  footer.forms.setLen(0)
