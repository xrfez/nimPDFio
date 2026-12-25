# Write a table to a PDF file

This page places every line of a table by hand. Take it when you want to decide where each thing
stands, as on a form or beside a plot. For a table that wraps its text, starts new pages and
repeats its head by itself, [write a report](write-a-report.md).

Save the program below as `squares.nim` in a Nimble package that
[requires nimPDFio](../../README.md#install). Compile and run it from that package.
It replaces `squares.pdf` in the current directory and writes 60 rows across
three US Letter pages (26, 26 and 8 rows).

PDF coordinates are in points, with 72 points to an inch. A 612 × 792 point page
is 8½ × 11 inches. The origin is at the lower left. Increasing `x` moves right and
increasing `y` moves up. The `y` you pass to `text` is the text baseline, so the
program subtracts from it to move down the rows.

```nim
import nimPDFio

const
  Left = 48.0  # the table's left and right edges
  Right = PageLetter.width - 48
  NumberRight = 270.0  # right edge of the first column
  SquareRight = Right - 12
  Top = PageLetter.height - 52  # top of the shaded header
  HeaderRule = Top - 26
  FirstRow = HeaderRule - 17  # baseline of the first row
  RowStep = 25.0  # from one baseline down to the next
  Footer = 48.0  # baseline of the page number
  LowestRow = Footer + 24  # clearance for the row rule and page number

static:
  doAssert RowStep > 0 and FirstRow >= LowestRow, "no row fits on this page"

const
  RowsPerPage = int((FirstRow - LowestRow) / RowStep) + 1
  RowCount = 60
  PageCount = (RowCount + RowsPerPage - 1) div RowsPerPage

proc rightText(c: var Content; right, y: float64; font: StandardFont; value: string) =
  const Size = 12
  c.text(right - font.textWidth(Size, value), y, font, Size, value)

proc writeSquares(path: string) =
  let output = open(path, fmWrite)
  defer: output.close()

  var report = initPdfDocument(title = "Squares")
  for page in 1..PageCount:
    var c: Content
    c.fillRect(Left, HeaderRule, Right - Left, Top - HeaderRule, rgb(0.9, 0.93, 1.0))
    c.rightText(NumberRight, HeaderRule + 8, sfCourierBold, "Number")
    c.rightText(SquareRight, HeaderRule + 8, sfCourierBold, "Square")
    c.line(Left, HeaderRule, Right, HeaderRule, 1)

    let first = (page - 1) * RowsPerPage + 1
    let last = min(first + RowsPerPage - 1, RowCount)
    for n in first..last:
      let y = FirstRow - RowStep * float64(n - first)
      c.rightText(NumberRight, y, sfCourier, $n)
      c.rightText(SquareRight, y, sfCourier, $(n * n))
      c.line(Left, y - 8, Right, y - 8, 0.5)

    c.rightText(Right, Footer, sfCourier, "Page " & $page & " of " & $PageCount)
    report.addPage(PageLetter, c)
    output.write(report.take())
    output.flushFile()

  report.finish()
  output.write(report.take())

writeSquares("squares.pdf")
```

`text`, `line` and `fillRect` do not wrap text, clip to the page, or check that
a point lies on the page. A string that starts at a negative `x`, or a row drawn
below `y` 0, is written anyway, and the program exits 0.

Change the layout constants at the top of the program to adjust the table.
The program calculates how many rows fit from the first baseline, the row step
and the clearance above the footer.

A string wider than its column extends to the left of the column.
Compare `textWidth` with `NumberRight - Left` for the number column.
At size 12, that column holds 30 Courier characters.
On a narrower page, move `NumberRight` too, since the square column is
`SquareRight - NumberRight` points wide.

`StandardFont` has all 14 standard fonts. Courier, Helvetica and Times show the
characters of WinAnsiEncoding; `sfSymbol` (α, ∑, €) and `sfZapfDingbats` (✓, ★, ❨❩)
have their own, without Latin letters. `textWidth` applies no kerning, and
neither does `text`. Both raise `PdfEncodingError` for a character the font
cannot show, and `PdfValueError` for malformed UTF-8. For text from another source, call `firstUnencodable`
before `open`, since an error after `open` leaves an empty or incomplete PDF.
`firstUnencodable` returns `-1` when every character
fits, or the UTF-8 byte offset of the first that does not. Replace that
character, for example with `<=` for `≤`, and check the replacement before
measuring it. A font file of yours writes more characters:
see [Write text in a TrueType font](write-text-in-a-font.md).

```nim
import nimPDFio

echo sfCourier.firstUnencodable("n <= 10")  # -1
echo sfCourier.firstUnencodable("n ≤ 10")  # 2
```

Each `addPage` queues the page's bytes for `take`. The program writes and flushes
that chunk before building the next page. After the last page, `finish` writes
the remaining page tree, catalog, cross-reference table and trailer. Write the
final `take` before closing the file so a viewer can open it.

## A table with a plot

The same drawing calls fit a table and plot on a custom-sized page. This program
saves `rainfall.pdf` in the current directory, replacing any file of that name.
To colour the first table like this one, put `setFill` and `setStroke` inside a
`c.saved:` block with the drawing they affect.

```nim
import nimPDFio

const Rainfall = [("Apr", 24), ("May", 41), ("Jun", 32), ("Jul", 58)]
let ink = rgb(0.08, 0.2, 0.25)
let teal = rgb(0.0, 0.45, 0.43)
let tint = rgb(0.9, 0.96, 0.95)
var c: Content
c.saved:
  c.setFill(ink)
  c.text(32, 340, sfHelveticaBold, 27, "Rainfall report")
  c.text(32, 317, sfHelvetica, 12, "Monthly totals in mm for an invented weather station")
  c.fillRect(32, 194, 336, 104, tint)
  c.setStroke(rgb(0.73, 0.85, 0.83))
  for mm in [0, 30, 60]:
    let y = 210.0 + 1.2 * float64(mm)
    c.line(68, y, 352, y, 0.5)
    c.text(60 - sfHelvetica.textWidth(10, $mm), y - 3.5, sfHelvetica, 10, $mm)
  var trace: array[Rainfall.len, (float64, float64)]
  for i, (month, total) in Rainfall:
    let x = 76.0 + 88.0 * float64(i)
    trace[i] = (x, 210.0 + 1.2 * float64(total))
    c.text(x - 8, 176, sfHelvetica, 10, month)
  c.setStroke(teal)
  c.setLine(2.5, capRound, joinRound)
  c.polyline(trace)

  c.fillRect(32, 130, 336, 26, tint)
  c.text(44, 139, sfHelveticaBold, 12, "Month")
  c.text(336 - sfHelveticaBold.textWidth(12, "Rain (mm)"), 139, sfHelveticaBold, 12, "Rain (mm)")
  c.setStroke(rgb(0.73, 0.85, 0.83))
  for i, (month, total) in Rainfall:
    let y = 111.0 - 24.0 * float64(i)
    let value = $total
    c.text(44, y, sfHelvetica, 12, month)
    c.text(336 - sfHelvetica.textWidth(12, value), y, sfHelvetica, 12, value)
    c.line(32, y - 8, 368, y - 8, 0.5)

var report = initPdfDocument(title = "Rainfall report")
report.addPage(PageSize(width: 400, height: 380), c)
report.finish()
writeFile("rainfall.pdf", report.take())
```

Render the page to PNG with Poppler.

```sh
pdftoppm -singlefile -png -scale-to 680 rainfall.pdf rainfall-report
```
