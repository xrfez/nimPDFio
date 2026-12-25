## Lays out and draws the rows of a report's table, and holds the last one back until it is
## known what follows it. Which page a row goes to is decided by `report`, which also hands
## on what a caller needs of this module.

import std/options
import ../[content, objects, stdfonts]
import ./textlayout

type
  ColumnWidth* = object
    ## A width in points or a share of what is left. Made with `share`, or by giving
    ## `column` a number.
    isShare: bool
    amount: float64

  TableColumn* = object ## Made with `column` or `numberColumn`.
    title: string
    width: ColumnWidth
    align: TextAlign

  TableStyle* = object
    ## The look of a table, with dimensions in points. The text of its rows takes the
    ## body font, size, colour and line gap of the theme, and its head the size and gap.
    headFont*: TextFont = TextFont(fromFile: false, standard: sfHelveticaBold)
    headColor*: PdfColor = rgb(0.11, 0.23, 0.32) ## Of the text in the head.
    headFill*: PdfColor = rgb(0.9, 0.94, 0.96) ## Behind the head.
    ruleColor*: PdfColor = rgb(0.78, 0.83, 0.86)
    ruleWidth*: float64 = 0.5 ## Of the rule under the head and each row. 0 draws none.
    cellSide*: float64 = 8 ## Room at the left and at the right of the text in a cell.
    cellAbove*: float64 = 7 ## Room above the text of a row.
    cellBelow*: float64 = 6.5 ## Room between the text of a row and its rule.
    gap*: float64 = 12 ## Extra room after a table.

  PlacedColumn = object # Where the text of a column stands.
    left: float64 # From the left edge of the table.
    width: float64 # Without the room beside the text.
    align: TextAlign

  TableRow* = object ## A row or the head, wrapped and ready to draw.
    cells: seq[seq[TextLine]]
    height: float64

  ReportTable* = object ## An open table: its columns, its look and the row held back.
    style: TableStyle
    lineGap: float64
    columns: seq[PlacedColumn]
    width: float64
    head: TableRow
    given: int
      # Rows given, the refused ones too: a row's number is its place among them.
    held: Option[TableRow] # The last row taken. None only before the first one.
    started: bool # Rows were drawn, so the head stands on the open page.

const
  FurthestPoint = 1e12
  LeastDrawn = 1e-6 ## `Content` draws no thinner line and no narrower rectangle.

func share*(part: float64): ColumnWidth =
  ## A share of the width that the columns with a width in points leave. A column with
  ## `share(2)` gets twice as much as one with `share(1)`.
  ColumnWidth(isShare: true, amount: part)

func column*(title: sink string, width = share(1)): TableColumn =
  ## A column of text, which starts at the left.
  TableColumn(title: title, width: width, align: taLeft)

func column*(title: sink string, width: float64): TableColumn =
  ## A column of text with a width in points, the room beside the text included.
  TableColumn(title: title, width: ColumnWidth(amount: width), align: taLeft)

func numberColumn*(title: sink string, width = share(1)): TableColumn =
  ## A column of numbers, which end at the right, as its title does.
  TableColumn(title: title, width: width, align: taRight)

func numberColumn*(title: sink string, width: float64): TableColumn =
  ## A column of numbers with a width in points, the room beside the text included.
  TableColumn(title: title, width: ColumnWidth(amount: width), align: taRight)

proc check*(style: TableStyle) =
  ## Raises `PdfValueError` for a dimension outside 0..1e12 points, for a rule too thin to
  ## draw, and for a colour of the head's text, of its ground or of the rules with a
  ## component outside 0 to 1.
  for (name, size) in [
    ("ruleWidth", style.ruleWidth),
    ("cellSide", style.cellSide),
    ("cellAbove", style.cellAbove),
    ("cellBelow", style.cellBelow),
    ("gap", style.gap),
  ]:
    if not (size >= 0 and size <= FurthestPoint):
      raise newException(
        PdfValueError, "report table " & name & " outside 0..1e12 points: " & $size
      )
  if style.ruleWidth > 0 and style.ruleWidth < LeastDrawn:
    raise newException(
      PdfValueError,
      "report table ruleWidth neither 0 nor at least 0.000001: " & $style.ruleWidth,
    )
  # A colour is checked where it is selected, so each is tried on a page of its own.
  var trial = Content()
  trial.saved:
    trial.setFill(style.headColor)
    trial.setFill(style.headFill)
    trial.setStroke(style.ruleColor)

proc checkAmounts(columns: openArray[TableColumn]) =
  if columns.len == 0:
    raise newException(PdfValueError, "table has no column")
  for i, column in columns:
    let amount = column.width.amount
    if not (amount > 0 and amount <= FurthestPoint):
      let name = if column.width.isShare: "share" else: "width"
      raise newException(
        PdfValueError,
        "table column " & $(i + 1) & ": " & name & " not above 0 and up to 1e12: " &
          $amount,
      )

proc columnWidths(columns: openArray[TableColumn], available: float64): seq[float64] =
  ## The width of each column in points, the room beside the text included.
  columns.checkAmounts()
  var fixed, shares = 0.0
  for column in columns:
    if column.width.isShare:
      shares += column.width.amount
    else:
      fixed += column.width.amount
  # Widths that add up to the whole line can pass it by a rounded digit.
  if fixed > available + 0.0000001:
    raise newException(
      PdfValueError,
      "table columns need " & $fixed & " points, the page has " & $available,
    )
  if shares > 0 and fixed >= available:
    raise newException(
      PdfValueError,
      "table columns with a width take " & $fixed & " of " & $available &
        " points and leave nothing for those with a share",
    )
  result = newSeqOfCap[float64](columns.len)
  for column in columns:
    if column.width.isShare:
      result.add (available - fixed) * (column.width.amount / shares)
    else:
      result.add column.width.amount

proc wrapRow(table: ReportTable, name: string, cells: openArray[TextRun]): TableRow =
  ## Wraps each cell in its column. The highest one sets the height of the row.
  if cells.len != table.columns.len:
    raise newException(
      PdfValueError,
      name & ": cells given " & $cells.len & ", columns " & $table.columns.len,
    )
  result = TableRow(cells: newSeqOfCap[seq[TextLine]](cells.len))
  var highest = 0.0
  for i in 0 ..< cells.len:
    try:
      result.cells.add wrapped(
        cells.toOpenArray(i, i), table.columns[i].width, table.lineGap
      )
    except PdfError as error:
      error.msg = name & ", column " & $(i + 1) & ": " & error.msg
      raise
    var height = 0.0
    for line in result.cells[i]:
      height += line.height
    highest = max(highest, height)
  let style = table.style
  result.height = style.cellAbove + highest + style.cellBelow + style.ruleWidth

proc initReportTable*(
    columns: openArray[TableColumn],
    available: float64,
    style: TableStyle,
    body: sink TextRun,
    lineGap: float64,
): ReportTable =
  ## Places the columns in `available` points and wraps their titles, which take the size
  ## of `body`. Raises `PdfValueError` for columns that do not fit and for one without
  ## room for text.
  let widths = columns.columnWidths(available)
  var title = body
  title.font = style.headFont
  title.color = some(style.headColor)
  result = ReportTable(style: style, lineGap: lineGap)
  var titles = newSeqOfCap[TextRun](columns.len)
  for i, column in columns:
    let inner = widths[i] - 2 * style.cellSide
    if not (inner >= LeastDrawn):
      raise newException(
        PdfValueError,
        "table column " & $(i + 1) & ": " & $widths[i] &
          " points wide, the room beside the text takes " & $(2 * style.cellSide),
      )
    result.columns.add PlacedColumn(
      left: result.width + style.cellSide, width: inner, align: column.align
    )
    result.width += widths[i]
    title.text = column.title
    titles.add title
  result.head = result.wrapRow("table head", titles)

proc countRow*(table: var ReportTable) {.inline.} =
  ## Gives the next row its number. A refused row keeps it, so that a message names the
  ## row by its place among those the caller gave.
  inc table.given

func rowName*(table: ReportTable): string =
  ## What a message calls the row counted last: "table row 3".
  "table row " & $table.given

proc wrapped*(table: ReportTable, cells: openArray[TextRun]): TableRow {.inline.} =
  ## Wraps the cells of the row counted last. Raises `PdfValueError` for another number of
  ## cells than columns, and what `wrapped` raises for text, with the row and the column.
  table.wrapRow(table.rowName, cells)

func height*(row: TableRow): float64 {.inline.} =
  ## The height in points, with the room around the text and the rule below.
  row.height

func headHeight*(table: ReportTable): float64 {.inline.} =
  ## The height of the row of column titles in points.
  table.head.height

func holdsRow*(table: ReportTable): bool {.inline.} =
  ## Whether a row was taken and is not drawn yet.
  table.held.isSome

func started*(table: ReportTable): bool {.inline.} =
  ## Whether the head and at least one row were drawn.
  table.started

func heldHeight*(table: ReportTable, freshPage: bool): float64 =
  ## The height of the held row, with the head when that is drawn above it: on a fresh
  ## page, and before the first row on any.
  result = table.held.get.height
  if freshPage or not table.started:
    result += table.head.height

proc hold*(table: var ReportTable, row: sink TableRow) =
  ## Takes a row, to be drawn once it is known what follows it. The one before it must
  ## have been drawn.
  assert not table.holdsRow
  table.held = some(row)

proc draw(table: ReportTable, c: var Content, row: TableRow, x, y: float64) =
  ## Draws the text and the rule of a row or the head, its top at `y`.
  let style = table.style
  if style.ruleWidth > 0:
    let middle = y - row.height + style.ruleWidth / 2
    c.saved:
      c.setStroke(style.ruleColor)
      c.line(x, middle, x + table.width, middle, style.ruleWidth)
  for i, column in table.columns:
    c.draw(
      row.cells[i], x + column.left, y - style.cellAbove, column.width, column.align
    )

proc drawHeld*(
    table: var ReportTable, c: var Content, x, y: float64, freshPage: bool
): float64 =
  ## Draws what `heldHeight` measures with its top left corner at (x, y), and returns the y
  ## below it. No row is held afterwards.
  result = y
  if freshPage or not table.started:
    let height = table.head.height
    c.fillRect(x, y - height, table.width, height, table.style.headFill)
    table.draw(c, table.head, x, y)
    result -= height
  table.draw(c, table.held.get, x, result)
  result -= table.held.get.height
  table.held = none(TableRow)
  table.started = true
