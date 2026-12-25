## The line at the foot of a report's pages, with the number of the page and of all pages.
##
## The number of all pages is known only at the end. A page is written long before, so it
## holds just its own part of the line, as "Page 2", and draws a form for the rest, as
## " of 5". All pages share that form, and it is written last. Where the two parts meet has
## to be settled without knowing how wide the form will be: it is taken as wide as with one
## digit, and nearer to the middle of the page if eight digits would otherwise leave it.

import std/[options, parseutils, sequtils, strutils]
import ../[content, document, objects]
import ./[image, reporttheme, textlayout]

const
  PlacedDigits = 1 # Reports of up to nine pages are the most common ones.
  MostDigits = 8
    # A file ends before its offsets pass ten digits, and a page takes more than 100 bytes.

type
  PartKind = enum
    pkText
    pkPage
    pkPages

  Part = object
    kind: PartKind
    text: string # Of `pkText`.

  ReportFooter* = object
    ## The line of one report, checked and measured. The default value draws nothing.
    own: seq[Part] # What differs from page to page: text and `pkPage`.
    shared: seq[Part] # What the form shows: text and `pkPages`.
    sharedFirst: bool # Whether `shared` stands to the left of `own`.
    look: TextRun # The font, size and colour, without text.
    align: TextAlign
    left, right, pageWidth, baseline: float64
    digitWidth: float64 # Of the widest digit.
    line: TextLine # An empty one, for the room above and below the baseline.
    form: ImageHandle # Reserved by the first page that draws it.

func parse(text: string): seq[Part] =
  result = @[]
  var literal = ""
  var i = 0
  while i < text.len:
    if text[i] != '$':
      literal.add text[i]
      inc i
    elif text.continuesWith("$$", i):
      literal.add '$'
      i += 2
    else:
      var name = ""
      i += 1 + text.parseWhile(name, IdentChars, i + 1)
      if name notin ["page", "pages"]:
        raise newException(
          PdfValueError,
          "report footer has \"$" & name &
            "\": it takes $page, $pages, and $$ for a dollar",
        )
      if literal.len > 0:
        result.add Part(kind: pkText, text: move(literal))
        literal = ""
      result.add Part(kind: if name == "page": pkPage else: pkPages)
  if literal.len > 0:
    result.add Part(kind: pkText, text: literal)

func split(footer: var ReportFooter, parts: seq[Part]) =
  ## Shares the line out between the pages and the form, which is one piece of it.
  var
    firstPage, firstPages = parts.len
    lastPage, lastPages = -1
  for i, part in parts:
    case part.kind
    of pkText:
      discard
    of pkPage:
      firstPage = min(firstPage, i)
      lastPage = i
    of pkPages:
      firstPages = min(firstPages, i)
      lastPages = i
  if lastPages < 0:
    footer.own = parts
  elif lastPage < firstPages:
    footer.own = parts[0 .. lastPage]
    footer.shared = parts[lastPage + 1 .. ^1]
  elif lastPages < firstPage:
    footer.shared = parts[0 ..< firstPage]
    footer.own = parts[firstPage .. ^1]
    footer.sharedFirst = true
  else:
    raise newException(
      PdfValueError,
      "report footer mixes $page and $pages: every $page has to stand on the same side " &
        "of every $pages",
    )

func filled(parts: openArray[Part], number: string): string =
  ## The text of `own` or of `shared`, each of which has one number only.
  result = ""
  for part in parts:
    result.add(if part.kind == pkText: part.text else: number)

func widthOf(footer: ReportFooter, parts: openArray[Part], digits: int): float64 =
  ## The width that no number of `digits` digits passes.
  result = 0.0
  for part in parts:
    if part.kind == pkText:
      result += footer.look.textWidth(part.text)
    else:
      result += float64(digits) * footer.digitWidth

proc show(footer: ReportFooter, c: var Content, x, y: float64, text: string) =
  if text.len > 0:
    var run = footer.look
    run.text = text
    c.saved:
      c.setFill(run.color.get)
      c.show(x, y, run)

proc requireShowable(footer: ReportFooter) =
  ## Raises for a size, colour, font or character that no page could take.
  const Digits = "0123456789"
  try:
    var trial = Content()
    for parts in [footer.own, footer.shared]:
      footer.show(trial, 0, 0, parts.filled(Digits))
  except PdfError as error:
    error.msg = "report footer: " & error.msg
    raise

proc requireRoom(footer: ReportFooter, bottom: float64) =
  let
    own = footer.widthOf(footer.own, MostDigits)
    shared = footer.widthOf(footer.shared, MostDigits)
  if not (own + shared <= footer.pageWidth):
    raise newException(
      PdfValueError,
      "report footer needs " & shownPoints(own + shared) & " points, with " & $MostDigits &
        " digits for each number, the page is " & shownPoints(footer.pageWidth) & " wide",
    )
  if not (footer.line.height <= bottom):
    raise newException(
      PdfValueError,
      "report footer needs " & shownPoints(footer.line.height) &
        " points, the bottom margin has " & shownPoints(bottom) &
        ": footer = \"\" leaves it out",
    )

proc initReportFooter*(text: string, theme: ReportTheme, size: PageSize): ReportFooter =
  ## Prepares the line for pages of `size`. Empty text gives one that draws nothing.
  ## `initReport` tells what `text` may hold and what raises.
  result = ReportFooter()
  if text.len > 0:
    let edges = edges(size, theme)
    result = ReportFooter(
      look: TextRun(
        font: theme.bodyFont, size: theme.footerSize, color: some(theme.footerColor)
      ),
      align: theme.footerAlign,
      left: edges.left,
      right: edges.right,
      pageWidth: size.width,
    )
    result.split(parse(text))
    result.requireShowable()
    if result.shared.len > 0 or result.own.anyIt(it.kind == pkPage):
      for digit in '0' .. '9':
        result.digitWidth = max(result.digitWidth, result.look.textWidth($digit))
    result.line = wrapped([result.look], size.width)[0]
    result.requireRoom(edges.bottom)
    result.baseline = (edges.bottom - result.line.height) / 2 + result.line.below

func seam(footer: ReportFooter, ownWidth: float64): float64 =
  ## The x where the page's own part and the form meet.
  let
    placed = footer.widthOf(footer.shared, PlacedDigits)
    widest = footer.widthOf(footer.shared, MostDigits)
  var before, after, least, most: float64
  if footer.sharedFirst:
    (before, after) = (placed, ownWidth)
    (least, most) = (widest, footer.pageWidth - ownWidth)
  else:
    (before, after) = (ownWidth, placed)
    (least, most) = (ownWidth, footer.pageWidth - widest)
  let wanted =
    case footer.align
    of taLeft:
      footer.left + before
    of taRight:
      footer.right - after
    of taCentre:
      (footer.left + footer.right + before - after) / 2
  result = max(least, min(wanted, most))

proc drawShared(
    footer: var ReportFooter, document: var PdfDocument, page: var Content, x: float64
) =
  if footer.shared.len > 0:
    if footer.form == ImageHandle():
      footer.form = document.reserveForm()
    page.image(footer.form, x, footer.baseline, 1, 1)

proc draw*(
    footer: var ReportFooter, document: var PdfDocument, page: var Content, number: int
) =
  ## Draws the line on the page `number`. It cannot fail outside an open scope.
  if footer.own.len + footer.shared.len > 0:
    let
      own = footer.own.filled($number)
      ownWidth = footer.look.textWidth(own)
      seam = footer.seam(ownWidth)
    # From left to right, since some viewers copy text in the order of the stream.
    if footer.sharedFirst:
      footer.drawShared(document, page, seam)
      footer.show(page, seam, footer.baseline, own)
    else:
      footer.show(page, seam - ownWidth, footer.baseline, own)
      footer.drawShared(document, page, seam)

proc writeTotal*(footer: var ReportFooter, document: var PdfDocument, pages: int) =
  ## Writes the form with the number of all pages, if a page has drawn it.
  if footer.form != ImageHandle():
    let
      text = footer.shared.filled($pages)
      width = footer.look.textWidth(text)
      start =
        if footer.sharedFirst:
          -width
        else:
          0.0
      spare = footer.look.size # For letters that reach out of their own width or height.
    var drawing = Content()
    footer.show(drawing, start, 0, text)
    document.putForm(
      footer.form,
      [
        start - spare,
        -footer.line.below - spare,
        start + width + spare,
        footer.line.above + spare,
      ],
      drawing,
    )
    footer.form = ImageHandle()
