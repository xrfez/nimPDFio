## Writes a report as its blocks fill pages. Drain `take` between calls to write
## the bytes as they become available. The report keeps one open page and lays
## out the current paragraph or table row before drawing it. Pictures are blocks of
## their own, given by the handle of `document`.
## A link wholly outside the page raises `PdfValueError` before the report draws
## another block or writes the page. Correct the open `Content` and try the call again.

import std/options
import ../[content, document, objects]
import ./[image, reportfooter, reporttable, reporttheme, textlayout]
from ./links import checkOn

export
  reporttable.ColumnWidth, reporttable.TableColumn, reporttable.TableStyle,
  reporttable.share, reporttable.column, reporttable.numberColumn
export
  reporttheme.ReportTheme, reporttheme.ReportPart, reporttheme.toReportPart,
  reporttheme.bold, reporttheme.italic
export
  textlayout.TextFont, textlayout.toTextFont, textlayout.TextRun, textlayout.textRun,
  textlayout.TextAlign, textlayout.breakable
export options.Option, options.some, options.none # A caller writes margins with them.

type
  BlockKind = enum
    bkHeading
    bkParagraph

  BlockRole = object
    kind: BlockKind
    level, number: int

  PendingHeading = object
    lines: seq[TextLine]
    height: float64 # Of the lines alone.
    above, below: float64 # The theme's gaps; `below` also holds every `space` since.
    role: BlockRole

  Placement = object # Where the waiting headings go, given what follows them.
    newPage: bool
    behind: int # How many stay on the page before, when `newPage`.

  Report* = object
    ## Owns a document, an open page, headings waiting for their following block and
    ## the last row of an open table.
    ## Start with `initReport` and call `finish` before taking the last byte chunk.
    doc: PdfDocument
    page: Content
    size: PageSize
    theme: ReportTheme
    edges: Edges
    footer: ReportFooter
    nextY: float64
    pending: seq[PendingHeading]
    table: Option[ReportTable] # Between `beginTable` and `endTable`.
    pagesWritten, blocks: int
    brokeInSpace: bool # The page was started by a `space`, and nothing came since.
    open: bool

const Rounding = 0.0000001 ## Exact fits can be rounded by the sum of line heights.

func left*(r: Report): float64 {.inline.} =
  ## The left text edge in points.
  r.edges.left

func right*(r: Report): float64 {.inline.} =
  ## The right text edge in points.
  r.edges.right

func bottom*(r: Report): float64 {.inline.} =
  ## The bottom text edge in points from the bottom of the page.
  r.edges.bottom

func top(r: Report): float64 {.inline.} =
  r.edges.top

func width(r: Report): float64 {.inline.} =
  r.right - r.left

func height(r: Report): float64 {.inline.} =
  r.top - r.bottom

func fits(height, available: float64): bool {.inline.} =
  height <= available + Rounding

proc initReport*(
    size: PageSize,
    title = "",
    theme = ReportTheme(),
    compressionLevel: range[0 .. 9] = 1,
    footer = "Page $page",
): Report =
  ## Starts a report with a fixed page size and theme. Raises `PdfValueError`
  ## for a margin outside 0..1e12 points, when the margins or page size leave no
  ## room for a body line, or when the page dimensions, title, theme's body
  ## style or a dimension or colour of `theme.table` cannot be represented.
  ##
  ## `footer` is a line in the middle of the bottom margin of each page, also of one drawn
  ## by hand. In it `$page` is the number of the page, `$pages` the number of all pages and
  ## `$$` a dollar, as in `"Page $page of $pages"` or `"$page/$pages"`. `""` leaves it out.
  ## The theme has its size, its colour and its place: right, centred or left.
  ##
  ## A line with `$pages` is written by `finish`, one small object for each page.
  ##
  ## Also raises `PdfValueError` for another name behind a `$`, for a line that is wider
  ## than the page when each number has eight digits, and for a bottom margin that is lower
  ## than the line. Text that the body font cannot show raises as in a paragraph.
  for (name, side) in [("width", size.width), ("height", size.height)]:
    if not (side >= 1e-6 and side <= FurthestPoint):
      raise newException(
        PdfValueError, "report page " & name & " outside 0.000001..1e12 points"
      )
  theme.check(size)
  result = Report(size: size, theme: theme, edges: edges(size, theme), open: true)
  let body =
    TextRun(font: theme.bodyFont, size: theme.bodySize, color: some(theme.bodyColor))
  let line = wrapped([body], result.width, theme.lineGap)[0]
  if not line.height.fits(result.height):
    raise newException(
      PdfValueError,
      "report body line needs " & $line.height & " points, the page has " &
        $result.height,
    )
  result.footer = initReportFooter(footer, theme, size)
  result.doc = initPdfDocument(title, compressionLevel)
  result.nextY = result.top

proc document*(r: var Report): var PdfDocument {.inline.} =
  ## Gives access to the document for registering resources used on its pages.
  ## Use the report to add and finish pages and to take bytes: a page added here has no
  ## footer and is not counted in one.
  result = r.doc

# A heading is drawn only when it is known what follows it, so that it never stands alone
# at the foot of a page. Until then it waits in `pending`. What each call does to it:
#   paragraph   takes it along to the page where the paragraph's first two lines stand.
#   need        takes it along to the page that has the room asked for.
#   picture     takes it along to the page where the whole picture stands.
#   space       leaves it waiting; the space joins the room below it.
#   heading     leaves it waiting; both go on together, unless they fill more than a page.
#   content,    draw it here, or on a fresh page when it does not fit with the room below
#   moveTo      it. How much is drawn by hand after it only `need` can tell.
#   row         takes it along to the page where the table's head and first row stand.
#   beginTable  leaves it waiting: a table without rows draws nothing.
#   endTable    takes it along with the held first row or a total; without either leaves it.
#   newPage,    draw it here if it fits, else on a fresh page: nothing follows it.
#   finish
#   y           tells where `content` would leave off, and draws nothing.
# `document` and `take` do not touch it.
# When several wait and do not fit one page with what follows, the first ones stay behind.
# The last one never does: `paragraph`, `picture`, `need`
# and `space` refuse what cannot stand with it.

func atTop(r: Report): bool {.inline.} =
  r.nextY >= r.top

func waiting(r: Report, first, stop: int, atTop: bool): float64 =
  ## The height of the waiting headings `first ..< stop` with the room around them.
  ## The first has no room above it when it stands at the top of a page.
  result = 0.0
  for i in first ..< stop:
    if i > first or not atTop:
      result += r.pending[i].above
    result += r.pending[i].height + r.pending[i].below

func withHeading(r: Report, height: float64): float64 =
  ## `height` and the last waiting heading above it, at the top of a page.
  r.waiting(max(r.pending.high, 0), r.pending.len, atTop = true) + height

func placement(r: Report, height: float64): Placement =
  ## Finds room for the waiting headings with `height` points below the last of them.
  ## The caller has checked that `withHeading(height)` fits a page.
  let count = r.pending.len
  result = Placement()
  if not (r.waiting(0, count, r.atTop) + height).fits(r.nextY - r.bottom):
    result.newPage = true
    while result.behind < count - 1 and
        not (r.waiting(result.behind, count, atTop = true) + height).fits(r.height):
      inc result.behind

func below(r: Report, place: Placement): float64 =
  ## The y below the waiting headings once they are placed.
  let start = if place.newPage: r.top else: r.nextY
  start - r.waiting(place.behind, r.pending.len, place.newPage or r.atTop)

func belowHeld(r: Report): float64 =
  ## The y below the held row of the open table once it is drawn.
  let place = r.placement(r.table.get.heldHeight(freshPage = false))
  r.below(place) - r.table.get.heldHeight(place.newPage)

func y*(r: Report): float64 =
  ## The top of the next block in points. When a heading is waiting, gives the
  ## position below it as `content` would place it for drawing by hand. Inside a table
  ## gives the position below the last row.
  if r.table.isSome and r.table.get.holdsRow:
    result = r.belowHeld
  elif r.pending.len > 0:
    result = r.below(r.placement(0))
  else:
    result = r.nextY

proc requireOpen(r: Report) =
  ## Every call that ends, moves or adds something outside a table passes here.
  assert r.open, "report is uninitialised or finished"
  if r.table.isSome:
    raise newException(
      PdfValueError,
      "report block " & $(r.blocks + 1) &
        " is a table that is still open: close it with endTable first",
    )

proc requirePageLinks(r: Report) =
  # A page break may draw headings or other fragments before addPage sees the links.
  r.page.links.checkOn(r.size)

proc closePage(r: var Report) =
  # Borrow the stream before moving the page so an open scope can still be closed.
  if r.page.bytes.len > 0 or r.page.links.len > 0:
    # Only pages with handles or links can be refused by the document. The report keeps such
    # a page, without the footer, until it is written.
    var page =
      if r.page.images.len > 0 or r.page.layers.len > 0 or r.page.links.len > 0:
        r.page
      else:
        move(r.page)
    r.footer.draw(r.doc, page, r.pagesWritten + 1)
    r.doc.addPage(r.size, page)
    r.page = Content()
    inc r.pagesWritten
  r.nextY = r.top
  r.brokeInSpace = false

proc drawBlock(r: var Report, role: BlockRole, lines: openArray[TextLine]) =
  # The role and logical block number are available here for every fragment.
  r.nextY = r.page.draw(lines, r.left, r.nextY, r.width)

proc drawHeadings(r: var Report, count: int) =
  ## Draws the first `count` waiting headings from here on.
  let atTop = r.atTop
  for i in 0 ..< count:
    if i > 0 or not atTop:
      r.nextY -= r.pending[i].above
    r.drawBlock(r.pending[i].role, r.pending[i].lines)
    r.nextY -= r.pending[i].below
  r.pending = r.pending[count ..^ 1]

proc leaveHeadings(r: var Report, count: int) =
  ## Draws the first `count` waiting headings and ends the page after them.
  if count > 0:
    # The page ends in the room below the last one, which therefore need not fit.
    let used = r.waiting(0, count, r.atTop) - r.pending[count - 1].below
    if not used.fits(r.nextY - r.bottom):
      r.closePage()
    r.drawHeadings(count)
  r.closePage()

proc place(r: var Report, place: Placement) =
  if place.newPage:
    r.leaveHeadings(place.behind)
  r.drawHeadings(r.pending.len)

proc startByHand(r: var Report) =
  ## Draws every waiting heading before the caller goes on by hand.
  if r.pending.len > 0:
    let place = r.placement(0)
    if place.newPage:
      # Refuses an open scope before anything is drawn into it.
      discard r.page.bytes
      r.requirePageLinks()
    r.place(place)
  r.brokeInSpace = false

proc content*(r: var Report): var Content =
  ## Gives the open page for hand drawing, placing waiting headings first.
  ## Call `need` before it, so that a heading and the drawing share a page.
  ## Close any graphics or layer scope before a page can end.
  r.requireOpen()
  r.startByHand()
  result = r.page

proc moveTo*(r: var Report, y: float64) =
  ## Sets the top of the next block in points after placing waiting headings.
  ## A position below the bottom edge makes the next block start on a fresh page.
  ## Raises `PdfValueError` for a coordinate outside ±1e12 points and for a link wholly outside the open page.
  r.requireOpen()
  if not (abs(y) <= FurthestPoint):
    raise newException(PdfValueError, "report y outside ±1e12 points: " & $y)
  r.startByHand()
  r.nextY = y

proc newPage*(r: var Report) =
  ## Places waiting headings, writes the current page if used, and resets y to
  ## the top margin. Raises `PdfValueError` if a drawing scope is still open or a link
  ## lies wholly outside the page. The link stays on the open page. Replace `r.content`
  ## with corrected content before trying again.
  r.requireOpen()
  discard r.page.bytes
  r.requirePageLinks()
  r.leaveHeadings(r.pending.len)

proc requireHeight(r: Report, height: float64) =
  if not (height >= 0 and height.fits(r.height)):
    raise newException(
      PdfValueError, "report needs " & $height & " points, a page has " & $r.height
    )
  let together = r.withHeading(height)
  if not together.fits(r.height):
    raise newException(
      PdfValueError,
      "report needs " & $together & " points for " & $height &
        " and the heading above, a page has " & $r.height,
    )

proc need*(r: var Report, height: float64) =
  ## Makes sure that `height` points remain on the page. Call it before drawing by
  ## hand. Starts a page if fewer remain, and takes waiting headings along to it.
  ##
  ## Raises `PdfValueError` for a negative height, for one that does not fit a page
  ## together with the heading above it, and for an open scope or wholly off-page link
  ## at a page break. The report then stays as it was.
  r.requireOpen()
  r.requireHeight(height)
  let place = r.placement(height)
  if place.newPage:
    discard r.page.bytes
    r.requirePageLinks()
  r.place(place)

proc space*(r: var Report, height: float64) =
  ## Advances y by `height` points. A space that does not fit ends the page, and the
  ## next one starts at its top. A space after a heading keeps the heading waiting, and
  ## moves with it to the page of what follows. Use `moveTo(r.y - h)` for room at the
  ## top of a page. After a space has ended the page, a second one is swallowed too,
  ## until something else comes.
  ## Raises `PdfValueError` like `need`, including for a wholly off-page link even when
  ## the space would fit.
  r.requireOpen()
  r.requirePageLinks()
  if height != 0:
    r.requireHeight(height)
    if r.pending.len > 0:
      r.pending[^1].below += height
    elif not height.fits(r.nextY - r.bottom):
      r.closePage()
      r.brokeInSpace = true
    elif not r.brokeInSpace or not r.atTop:
      r.nextY -= height
    inc r.blocks

template naming(r: Report, body: untyped) =
  ## Puts the numbers of the block being given and of the open page before the message of
  ## an error.
  try:
    body
  except PdfError as error:
    error.msg =
      "report block " & $(r.blocks + 1) & " (page " & $(r.pagesWritten + 1) & "): " &
      error.msg
    raise

proc layout(r: Report, runs: openArray[TextRun]): seq[TextLine] =
  r.naming:
    result = wrapped(runs, r.width, r.theme.lineGap)

proc height(lines: openArray[TextLine]): float64 =
  result = 0.0
  for line in lines:
    result += line.height

proc heading*(r: var Report, text: sink string, level: range[1 .. 3] = 1) =
  ## Queues a heading at one of three theme sizes. A following paragraph keeps
  ## its first two lines with the heading, or its only line if it has one.
  ## Consecutive headings stay together when there is room. A `space` between
  ## them and what follows counts as well. Before drawing by hand, `need` keeps
  ## the heading with the drawing.
  ## Empty text consumes no space. Text that cannot fit raises `PdfValueError`, as does a
  ## link wholly outside the open page.
  r.requireOpen()
  r.requirePageLinks()
  if text.len > 0:
    let role = BlockRole(kind: bkHeading, level: level, number: r.blocks + 1)
    let run = TextRun(
      text: text,
      font: r.theme.headingFont,
      size: r.theme.headingSizes[level],
      color: some(r.theme.headingColor),
    )
    let lines = r.layout([run])
    let height = lines.height
    if not height.fits(r.height):
      raise newException(
        PdfValueError,
        "report block " & $role.number & " heading needs " & $height &
          " points, a page has " & $r.height,
      )
    let above = r.theme.headingAbove[level]
    if r.pending.len > 0 and
        not (r.waiting(0, r.pending.len, atTop = true) + above + height).fits(r.height):
      discard r.page.bytes
      r.leaveHeadings(r.pending.len)
    var used = r.waiting(0, r.pending.len, r.atTop) + height
    if r.pending.len > 0 or not r.atTop:
      used += above
    if not used.fits(r.nextY - r.bottom):
      discard r.page.bytes
    r.pending.add PendingHeading(
      lines: lines,
      height: height,
      above: above,
      below: r.theme.headingBelow[level],
      role: role,
    )
    inc r.blocks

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
  var least = keep
  while cuts[least] == 0:
    inc least
  let start = lines.toOpenArray(0, least - 1).height
  if not r.withHeading(start).fits(r.height):
    raise newException(
      PdfValueError,
      "report block " & $role.number & " cannot fit its lines on pages of " & $r.height &
        " points",
    )
  let place = r.placement(start)
  let available =
    if place.newPage:
      r.height - r.waiting(place.behind, r.pending.len, atTop = true)
    else:
      r.nextY - r.bottom - r.waiting(0, r.pending.len, r.atTop)
  var stop = firstCut(lines, cuts, available, keep)
  if place.newPage or stop < lines.len:
    discard r.page.bytes
  r.place(place)
  var first = 0
  while first < stop:
    r.drawBlock(role, lines.toOpenArray(first, stop - 1))
    first = stop
    if first < lines.len:
      r.closePage()
      stop = cuts[first]
  r.nextY -= r.theme.paragraphGap

proc paragraph*(r: var Report, parts: varargs[ReportPart, toReportPart]) =
  ## Wraps strings, whole numbers, `bold`, `italic` and `textRun` parts together.
  ## Paragraphs of four or more lines keep at least two lines together on each page.
  ## Empty text consumes no space. A layout error gives the block number and
  ## leaves the report as it was before the call. So does the error for a link wholly
  ## outside the open page.
  ## A `from ... import` that names `paragraph` has to name `toReportPart` too.
  r.requireOpen()
  r.requirePageLinks()
  var runs: seq[TextRun]
  for part in parts:
    let run = r.theme.resolve(part)
    if run.text.len > 0:
      runs.add run
  if runs.len > 0:
    let role = BlockRole(kind: bkParagraph, number: r.blocks + 1)
    let lines = r.layout(runs)
    r.flow(lines, role)
    inc r.blocks

proc requireSize(r: Report, width, height: float64) =
  ## Raises for a picture that cannot be drawn or that no page can hold.
  for (name, side) in [("width", width), ("height", height)]:
    if not (side >= 1e-6 and side <= FurthestPoint):
      raise newException(
        PdfValueError, "picture " & name & " outside 0.000001..1e12 points: " & $side
      )
  if not width.fits(r.width):
    raise newException(
      PdfValueError,
      "picture needs " & $width & " points of width, the margins leave " & $r.width,
    )
  r.requireHeight(height)

proc picture*(
    r: var Report,
    handle: ImageHandle,
    width, height: float64,
    align: TextAlign = taLeft,
) =
  ## Draws a picture as a block of its own, stretched to `width` by `height` points, at
  ## the left, the centre or the right between the margins. `handle` comes from
  ## `r.document.addPng`, `addJpeg` or `addImage`, and may be used any number of times:
  ## the file holds the picture once. The room after it is that after a paragraph.
  ##
  ## A picture that does not fit the rest of the page starts the next one. Of several
  ## waiting headings the last always goes with it, those before it when there is room.
  ## It is never cut or shrunk. Text does not run around it, the
  ## height is not worked out from the width, there is no caption, and no text for
  ## screen readers is written.
  ##
  ## Raises `PdfValueError` for a handle that is not of this report's document, a width
  ## or height outside 0.000001..1e12 points, a width beyond the margins, a height that
  ## does not fit a page together with the heading above it, an open table, a link wholly
  ## outside the open page and an open scope at a page break. The report then stays as it was.
  r.requireOpen()
  r.naming:
    if not r.doc.hasPicture(handle):
      raise newException(PdfValueError, "picture handle is not of this document")
    r.requireSize(width, height)
    let place = r.placement(height)
    if place.newPage:
      discard r.page.bytes
    r.requirePageLinks()
    r.place(place)
    let x =
      case align
      of taLeft:
        r.left
      of taRight:
        r.right - width
      of taCentre:
        r.left + (r.width - width) / 2
    r.page.image(handle, x, r.nextY - height, width, height)
    r.nextY -= height + r.theme.paragraphGap
  inc r.blocks

proc requireTable(r: Report) =
  if r.table.isNone:
    raise
      newException(PdfValueError, "report has no open table: start one with beginTable")

proc requireRowFits(r: Report, row: TableRow) =
  ## Raises for a row that no page can hold below the head of the table, and for a first
  ## row that no page can hold together with the heading above the table.
  let head = r.table.get.headHeight
  # The heading waits until the first row is drawn, yet only that row has to stand with it.
  let first = not r.table.get.holdsRow
  let together =
    if first:
      r.withHeading(head + row.height)
    else:
      head + row.height
  if not together.fits(r.height):
    let heading =
      if first and r.pending.len > 0:
        ", with the heading above " & $together
      else:
        ""
    raise newException(
      PdfValueError,
      "it needs " & $row.height & " points and the table's head " & $head & heading &
        ", a page has " & $r.height,
    )

proc requireTotalFits(r: Report, total: TableRow) =
  ## Raises for a total that no page can hold together with the last row, the head of the
  ## table and, before the first row is drawn, the heading above the table.
  let
    table = r.table.get
    head = table.headHeight
    together = r.withHeading(head + table.heldRowHeight + total.height)
  if not together.fits(r.height):
    let
      row =
        if table.holdsRow:
          ", the last row " & $table.heldRowHeight
        else:
          ""
      heading =
        if r.pending.len > 0:
          ", with the heading above " & $together
        else:
          ""
    raise newException(
      PdfValueError,
      "it needs " & $total.height & " points" & row & " and the table's head " & $head &
        heading & ", a page has " & $r.height,
    )

func startsPage(r: Report, row: TableRow): bool =
  ## Whether a row given now goes to a fresh page, once the held one is drawn.
  if r.table.get.holdsRow:
    result = not row.height.fits(r.belowHeld - r.bottom)
  else:
    result = r.placement(r.table.get.headHeight + row.height).newPage

proc drawHeld(r: var Report, total = none(TableRow)) =
  ## Draws the held row and `total` below it, as far as there are any, both on this page
  ## or both below the head on a fresh one. Raises before anything is drawn when a drawing
  ## scope keeps the page from ending.
  if r.table.get.holdsRow or total.isSome:
    let place = r.placement(r.table.get.heldHeight(freshPage = false, total))
    if place.newPage:
      discard r.page.bytes
    r.place(place)
    r.nextY = r.table.get.drawHeld(r.page, r.left, r.nextY, place.newPage, total)

proc beginTable*(r: var Report, columns: openArray[TableColumn]) =
  ## Starts a table as wide as the text, or narrower when every column has a width in
  ## points. Give it its rows with `row` and close it with `endTable`, which also takes
  ## a total. Until then every other call that draws, moves or ends a page raises `PdfValueError`.
  ##
  ## The titles of the columns are the head. It is drawn with the first row, so that a
  ## table without rows and without a total leaves no trace, and again on each page that
  ## the table reaches.
  ##
  ## Raises `PdfValueError` for no column, a width or share not above 0 and up to 1e12,
  ## widths that do not fit the page or leave nothing for the shares, a column without
  ## room for text, a title with a word wider than its column, and a link wholly outside
  ## the open page. The report then stays as it was.
  r.requireOpen()
  r.requirePageLinks()
  let body = r.theme.resolve(toReportPart(""))
  r.naming:
    r.table =
      some(initReportTable(columns, r.width, r.theme.table, body, r.theme.lineGap))

proc row*(r: var Report, cells: varargs[ReportPart, toReportPart]) =
  ## Adds a row to the open table, with one cell for each column. A cell is what a
  ## paragraph takes as a part: a string, `bold`, `italic`, a `textRun`, or a whole number.
  ## A float does not compile: format it first, which says how it is rounded.
  ##
  ## Text wraps in its cell as in a paragraph, and the highest cell sets the height of
  ## the row. A row is never torn: one that does not fit goes to the next page, below a
  ## new head. The first one takes the heading above the table along.
  ##
  ## The row is checked at once and drawn when the next one or `endTable` comes, so
  ## memory does not grow with the number of rows.
  ##
  ## A `from ... import` that names `row` has to name `toReportPart` too.
  ##
  ## Raises `PdfValueError` for a row without exactly one cell for each column, for a word
  ## wider than its column, for a row that is higher than a page with the head above it,
  ## for a link wholly outside the open page, and for an open scope at a page break. The
  ## message has the numbers of row and column,
  ## counted from 1. Every row given is counted, so a refused one keeps its number, and
  ## the table goes on with the next as if it had not been given.
  r.requireTable()
  var runs = newSeqOfCap[TextRun](cells.len)
  for cell in cells:
    runs.add r.theme.resolve(cell)
  r.table.get.countRow()
  r.naming:
    let row = r.table.get.wrapped(runs)
    try:
      r.requirePageLinks()
      r.requireRowFits(row)
      # Checked before the held row is drawn, so that a refused one leaves it held.
      if r.startsPage(row):
        discard r.page.bytes
      r.drawHeld()
    except PdfError as error:
      error.msg = r.table.get.rowName & ": " & error.msg
      raise
    r.table.get.hold(row)

proc row*(r: var Report, cells: openArray[string]) =
  ## Adds a row of plain text, for cells that come from data as an array or a seq.
  var parts = newSeqOfCap[ReportPart](cells.len)
  for cell in cells:
    parts.add toReportPart(cell)
  r.row(parts)

proc totalRow(r: Report, cells: openArray[ReportPart]): TableRow =
  ## Wraps the cells of a total, the plain ones in the font of the head.
  var runs = newSeqOfCap[TextRun](cells.len)
  for cell in cells:
    runs.add r.theme.resolve(cell, plainFont = r.theme.table.headFont)
  r.table.get.wrappedTotal(runs)

proc endTable*(r: var Report, cells: varargs[ReportPart, toReportPart]) =
  ## Draws the last row and closes the table. The next block, or what is drawn by hand,
  ## goes on below it.
  ##
  ## Cells given here are the total, one for each column, taken as `row` takes them:
  ## `r.endTable("Total", "", "60.40")`. A plain cell takes the font of the head, a rule
  ## stands above the total and none below it; `TableStyle` has its values. The total is
  ## never on a page without the last row: when both do not fit, the row goes to the next
  ## page with it, below the head. A table without rows draws nothing, unless it has a
  ## total: that is a result of its own, so the head and the total are drawn.
  ##
  ## A `from ... import` that names `endTable` has to name `toReportPart` too.
  ##
  ## Raises `PdfValueError` without an open table, for a link wholly outside the open page,
  ## and for an open scope at a page break.
  ## For a total it also raises what `row` raises for cells, and when the total, the last
  ## row and the head, together with a heading that still waits above the table, are
  ## higher than a page. The message names the total and the column.
  ## The table then stays open and as it was, so that another total can be given.
  r.requireTable()
  r.naming:
    if cells.len == 0:
      r.requirePageLinks()
      r.drawHeld()
    else:
      let total = r.totalRow(cells)
      try:
        r.requirePageLinks()
        r.requireTotalFits(total)
        r.drawHeld(some(total))
      except PdfError as error:
        error.msg = "table total: " & error.msg
        raise
  if r.table.get.started:
    r.nextY -= r.theme.table.gap
    inc r.blocks
  r.table = none(ReportTable)

proc endTable*(r: var Report, cells: openArray[string]) =
  ## Closes the table with a total of plain text, for cells that come from data as an
  ## array or a seq. An empty one ends the table without a total.
  var parts = newSeqOfCap[ReportPart](cells.len)
  for cell in cells:
    parts.add toReportPart(cell)
  r.endTable(parts)

proc take*(r: var Report): string {.inline.} =
  ## Transfers PDF bytes written so far. Keep every chunk in order, including
  ## the one after `finish`. The open page stays in the report. Without `finish`
  ## the chunks are no complete PDF.
  r.doc.take()

proc finish*(r: var Report) =
  ## Places any final headings and writes the last page, the footers if they name the
  ## number of all pages, and the PDF trailer.
  ## Raises `PdfValueError` for an empty report, an open table, an open drawing scope or a
  ## link to a page that never came. A link wholly outside the page also raises and stays
  ## on the open page. Replace `r.content` with corrected content before trying again.
  ## After success use `take` to collect the last bytes.
  r.newPage()
  r.doc.requireLinkedPages() # The number of all pages can be written once only.
  r.footer.writeTotal(r.doc, r.pagesWritten)
  r.doc.finish()
  r.open = false
