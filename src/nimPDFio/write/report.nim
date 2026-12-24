## Writes a report as its blocks fill pages. Drain `take` between calls to write
## the bytes as they become available. The report keeps one open page and lays
## out the current paragraph before drawing it.

import std/options
import ../[content, document, objects, stdfonts]
import ./textlayout

export textlayout.TextFont, textlayout.TextRun, textlayout.textRun

type
  ReportTheme* = object
    ## Fonts, colours and dimensions in points. The bottom margin reserves footer room.
    bodyFont*: TextFont = TextFont(fromFile: false, standard: sfHelvetica)
    boldFont*: TextFont = TextFont(fromFile: false, standard: sfHelveticaBold)
    italicFont*: TextFont = TextFont(fromFile: false, standard: sfHelveticaOblique)
    headingFont*: TextFont = TextFont(fromFile: false, standard: sfHelveticaBold)
    bodySize*: float64 = 11
    headingSizes*: array[1 .. 3, float64] = [23.0, 17, 13]
    bodyColor*: PdfColor = rgb(0.13, 0.17, 0.21)
    headingColor*: PdfColor = rgb(0.11, 0.23, 0.32)
    lineGap*: float64 = 4 ## Minimum room below the baseline.
    headingGap*: float64 = 6 ## Extra room after a heading.
    paragraphGap*: float64 = 10 ## Extra room after a paragraph.
    left*, right*, top*: float64 = 28
    bottom*: float64 = 52

  PartStyle = enum
    psPlain
    psBold
    psItalic
    psRun

  ReportPart* = object ## Paragraph text in a theme style or in an explicit `TextRun`.
    case style: PartStyle
    of psRun:
      run: TextRun
    else:
      text: string

  BlockKind = enum
    bkHeading
    bkParagraph
    bkSpace

  BlockRole = object
    kind: BlockKind
    level, number: int

  PendingHeading = object
    lines: seq[TextLine]
    height: float64
    role: BlockRole

  Report* = object
    ## Owns a document, an open page and headings waiting for their following block.
    ## Start with `initReport` and call `finish` before taking the last byte chunk.
    doc: PdfDocument
    page: Content
    size: PageSize
    theme: ReportTheme
    nextY, pendingHeight: float64
    pending: seq[PendingHeading]
    pagesWritten, blocks: int
    open: bool

const
  FurthestPoint = 1e12
  Rounding = 0.0000001 ## Exact fits can be rounded by the sum of line heights.

func toReportPart*(text: sink string): ReportPart =
  ## Uses the theme's body style.
  ReportPart(style: psPlain, text: text)

func toReportPart*(run: sink TextRun): ReportPart =
  ## Uses the run's font, size and optional colour.
  ReportPart(style: psRun, run: run)

func toReportPart*(part: sink ReportPart): ReportPart {.inline.} =
  ## Keeps the selected style when a paragraph mixes strings and parts.
  part

func bold*(text: sink string): ReportPart =
  ## Uses the theme's bold body font.
  ReportPart(style: psBold, text: text)

func italic*(text: sink string): ReportPart =
  ## Uses the theme's italic body font.
  ReportPart(style: psItalic, text: text)

func left*(r: Report): float64 {.inline.} =
  ## The left text edge in points.
  r.theme.left

func right*(r: Report): float64 {.inline.} =
  ## The right text edge in points.
  r.size.width - r.theme.right

func bottom*(r: Report): float64 {.inline.} =
  ## The bottom text edge in points from the bottom of the page.
  r.theme.bottom

func top(r: Report): float64 {.inline.} =
  r.size.height - r.theme.top

func width(r: Report): float64 {.inline.} =
  r.right - r.left

func height(r: Report): float64 {.inline.} =
  r.top - r.bottom

func fits(height, available: float64): bool {.inline.} =
  height <= available + Rounding

func spacing(value: float64): bool {.inline.} =
  value >= 0 and value <= FurthestPoint

proc initReport*(
    size: PageSize,
    title = "",
    theme = ReportTheme(),
    compressionLevel: range[0 .. 9] = 1,
): Report =
  ## Starts a report with a fixed page size and theme. Raises `PdfValueError`
  ## when the margins or page size leave no room for a body line, or when the
  ## page dimensions, title or theme's body style cannot be represented.
  for (name, side) in [("width", size.width), ("height", size.height)]:
    if not (side >= 1e-6 and side <= FurthestPoint):
      raise newException(
        PdfValueError, "report page " & name & " outside 0.000001..1e12 points"
      )
  result = Report(size: size, theme: theme, open: true)
  if not (
    spacing(theme.left) and spacing(theme.right) and spacing(theme.top) and
    spacing(theme.bottom) and result.width > 0 and result.height > 0
  ):
    raise
      newException(PdfValueError, "report margins leave no room for text on the page")
  if not (spacing(theme.headingGap) and spacing(theme.paragraphGap)):
    raise newException(PdfValueError, "report block spacing outside 0..1e12 points")
  let body =
    TextRun(font: theme.bodyFont, size: theme.bodySize, color: some(theme.bodyColor))
  let line = wrapped([body], result.width, theme.lineGap)[0]
  if not line.height.fits(result.height):
    raise newException(
      PdfValueError,
      "report body line needs " & $line.height & " points, the page has " &
        $result.height,
    )
  result.doc = initPdfDocument(title, compressionLevel)
  result.nextY = result.top

proc document*(r: var Report): var PdfDocument {.inline.} =
  ## Gives access to the document for registering resources used on its pages.
  ## Use the report to add and finish pages and to take bytes.
  r.doc

func y*(r: Report): float64 =
  ## The top of the next block in points. When a heading is pending, gives the
  ## position that follows it if drawn on its own before manual drawing.
  result = r.nextY
  if r.pending.len > 0:
    if not (r.pendingHeight - r.theme.headingGap).fits(result - r.bottom):
      result = r.top
    result -= r.pendingHeight

proc requireOpen(r: Report) {.inline.} =
  assert r.open, "report is uninitialised or finished"

proc closePage(r: var Report) =
  # Borrow the stream before moving the page so an open scope can still be closed.
  if r.page.bytes.len > 0:
    if r.page.images.len > 0 or r.page.layers.len > 0:
      # Only pages with handles can be refused by resource lookup.
      r.doc.addPage(r.size, r.page)
      r.page = Content()
    else:
      r.doc.addPage(r.size, move(r.page))
    inc r.pagesWritten
  r.nextY = r.top

proc drawBlock(
    r: var Report, role: BlockRole, lines: openArray[TextLine], space = 0.0
) =
  # The role and logical block number are available here for every fragment.
  case role.kind
  of bkHeading:
    r.nextY = r.page.draw(lines, r.left, r.nextY, r.width) - r.theme.headingGap
  of bkParagraph:
    r.nextY = r.page.draw(lines, r.left, r.nextY, r.width)
  of bkSpace:
    r.nextY -= space

proc flushHeadings(r: var Report, count: int) =
  if count > 0:
    var height = 0.0
    for i in 0 ..< count:
      height += r.pending[i].height + r.theme.headingGap
    if not (height - r.theme.headingGap).fits(r.nextY - r.bottom):
      r.closePage()
    for i in 0 ..< count:
      r.drawBlock(r.pending[i].role, r.pending[i].lines)
    if count == r.pending.len:
      r.pending.setLen(0)
      r.pendingHeight = 0
    else:
      r.pending = r.pending[count ..^ 1]
      r.pendingHeight -= height

proc content*(r: var Report): var Content =
  ## Gives the open page for hand drawing, placing pending headings first.
  ## Close any graphics or layer scope before a page can end.
  r.requireOpen()
  r.flushHeadings(r.pending.len)
  r.page

proc moveTo*(r: var Report, y: float64) =
  ## Sets the top of the next block in points after placing pending headings.
  ## A position below the bottom edge makes the next block start on a fresh page.
  ## Raises `PdfValueError` for a coordinate outside ±1e12 points.
  r.requireOpen()
  if not (abs(y) <= FurthestPoint):
    raise newException(PdfValueError, "report y outside ±1e12 points: " & $y)
  r.flushHeadings(r.pending.len)
  r.nextY = y

proc newPage*(r: var Report) =
  ## Places pending headings, writes the current page if used, and resets y to
  ## the top margin. Raises `PdfValueError` if a drawing scope is still open.
  r.requireOpen()
  discard r.page.bytes
  r.flushHeadings(r.pending.len)
  r.closePage()

proc requireHeight(r: Report, height: float64) =
  if not (height >= 0 and height.fits(r.height)):
    raise newException(
      PdfValueError, "report needs " & $height & " points, a page has " & $r.height
    )

proc need*(r: var Report, height: float64) =
  ## Places pending headings and starts a page if fewer than `height` points
  ## remain. A negative or oversized height or an open scope at a page break
  ## raises `PdfValueError`.
  r.requireOpen()
  r.requireHeight(height)
  if not height.fits(r.y - r.bottom):
    discard r.page.bytes
    r.flushHeadings(r.pending.len)
    r.closePage()
  else:
    r.flushHeadings(r.pending.len)

proc space*(r: var Report, height: float64) =
  ## Advances y by `height` points, starting a page if it does not fit.
  ## A zero height leaves the current position and any pending heading alone.
  r.requireOpen()
  if height != 0:
    r.need(height)
    r.drawBlock(BlockRole(kind: bkSpace, number: r.blocks + 1), [], height)
    inc r.blocks

proc layout(r: Report, runs: openArray[TextRun], role: BlockRole): seq[TextLine] =
  try:
    result = wrapped(runs, r.width, r.theme.lineGap)
  except PdfError as error:
    error.msg =
      "report block " & $role.number & " (page " & $(r.pagesWritten + 1) & "): " &
      error.msg
    raise

proc height(lines: openArray[TextLine]): float64 =
  result = 0.0
  for line in lines:
    result += line.height

proc heading*(r: var Report, text: sink string, level: range[1 .. 3] = 1) =
  ## Queues a heading at one of three theme sizes. A following paragraph keeps
  ## its first two lines with the heading, or its only line if it has one.
  ## Consecutive headings stay together when there is room. Hand drawing and
  ## explicit page breaks place any pending headings first.
  ## Empty text consumes no space. Text that cannot fit raises `PdfValueError`.
  r.requireOpen()
  if text.len > 0:
    let role = BlockRole(kind: bkHeading, level: level, number: r.blocks + 1)
    let run = TextRun(
      text: text,
      font: r.theme.headingFont,
      size: r.theme.headingSizes[level],
      color: some(r.theme.headingColor),
    )
    let lines = r.layout([run], role)
    let height = lines.height
    if not height.fits(r.height):
      raise newException(
        PdfValueError,
        "report block " & $role.number & " heading needs " & $height &
          " points, a page has " & $r.height,
      )
    if not (r.pendingHeight + height).fits(r.height):
      discard r.page.bytes
      r.flushHeadings(r.pending.len)
    if not (r.pendingHeight + height).fits(r.nextY - r.bottom):
      discard r.page.bytes
    r.pending.add PendingHeading(lines: lines, height: height, role: role)
    r.pendingHeight += height + r.theme.headingGap
    inc r.blocks

func resolve(theme: ReportTheme, part: ReportPart): TextRun =
  let color = some(theme.bodyColor)
  case part.style
  of psRun:
    result = part.run
    result.color = some(result.color.get(theme.bodyColor))
  of psPlain, psBold, psItalic:
    let font = [theme.bodyFont, theme.boldFont, theme.italicFont][part.style.ord]
    result = TextRun(text: part.text, font: font, size: theme.bodySize, color: color)

func pageCuts(lines: openArray[TextLine], capacity: float64, minimum: int): seq[int] =
  ## For each line, the furthest legal cut on a fresh page. Zero means that the
  ## suffix cannot be paginated. Working backwards lets a cut account for tall
  ## lines on later pages as well as the last one or two lines.
  result = newSeq[int](lines.len + 1)
  result[^1] = lines.len
  var
    stop = lines.len
    best = stop
    used = 0.0
  for first in countdown(lines.high, 0):
    used += lines[first].height
    while stop > first and not used.fits(capacity):
      dec stop
      used -= lines[stop].height
    best = min(best, stop)
    while best > first and result[best] == 0:
      dec best
    if best - first >= minimum:
      result[first] = best

func firstCut(
    lines: openArray[TextLine], cuts: openArray[int], available: float64, minimum: int
): int =
  result = 0
  var used = 0.0
  for i, line in lines:
    used += line.height
    if not used.fits(available):
      break
    if i + 1 >= minimum and cuts[i + 1] != 0:
      result = i + 1

proc flow(r: var Report, lines: openArray[TextLine], role: BlockRole) =
  let minimum = if lines.len >= 4: 2 else: 1
  let cuts = pageCuts(lines, r.height, minimum)
  let keep =
    if r.pending.len > 0:
      min(2, lines.len)
    else:
      minimum
  var head = r.pendingHeight
  var stop = firstCut(lines, cuts, r.nextY - r.bottom - head, keep)
  let startPage = stop == 0
  var earlier = 0
  if startPage:
    stop = firstCut(lines, cuts, r.height - head, keep)
    while stop == 0 and earlier < r.pending.high:
      head -= r.pending[earlier].height + r.theme.headingGap
      inc earlier
      stop = firstCut(lines, cuts, r.height - head, keep)
    if stop == 0:
      raise newException(
        PdfValueError,
        "report block " & $role.number & " cannot fit its lines on pages of " & $r.height &
          " points",
      )
  if startPage or stop < lines.len:
    discard r.page.bytes
  if startPage:
    r.flushHeadings(earlier)
    r.closePage()
  r.flushHeadings(r.pending.len)
  var first = 0
  while first < stop:
    r.drawBlock(role, lines.toOpenArray(first, stop - 1))
    first = stop
    if first < lines.len:
      r.closePage()
      stop = cuts[first]
  r.nextY -= r.theme.paragraphGap

proc paragraph*(r: var Report, parts: varargs[ReportPart, toReportPart]) =
  ## Wraps strings, `bold`, `italic` and `textRun` parts together. Paragraphs
  ## of four or more lines keep at least two lines together on each page.
  ## Empty text consumes no space. A layout error gives the block number and
  ## leaves the report as it was before the call.
  r.requireOpen()
  var runs: seq[TextRun]
  for part in parts:
    let run = r.theme.resolve(part)
    if run.text.len > 0:
      runs.add run
  if runs.len > 0:
    let role = BlockRole(kind: bkParagraph, number: r.blocks + 1)
    let lines = r.layout(runs, role)
    r.flow(lines, role)
    inc r.blocks

proc take*(r: var Report): string {.inline.} =
  ## Transfers PDF bytes written so far. Keep every chunk in order, including
  ## the one after `finish`. The open page stays in the report.
  r.doc.take()

proc finish*(r: var Report) =
  ## Places any final headings and writes the last page and the PDF trailer.
  ## Raises `PdfValueError` for an empty report or an open drawing scope.
  ## After success use `take` to collect the last bytes.
  r.requireOpen()
  r.newPage()
  r.doc.finish()
  r.open = false
