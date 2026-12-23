# Write a table to a PDF file

Clone the repository. Save the program below as `squares.nim` in an empty
folder and run:

```sh
nim c -r --path:<clone>/src squares.nim
```

Replace `<clone>` with the path of the clone. That command works in an empty
folder: it does not need `nimPDFio` already on Nim's import path. The program
opens `squares.pdf` in the current directory, creating an empty file or
truncating an existing one, then writes 60 rows across three US Letter pages.

PDF coordinates are in points, with 72 points to an inch. A 612 × 792 point page
is 8½ × 11 inches. The origin is at the lower left. Increasing `x` moves right and
increasing `y` moves up. The `y` you pass to `text` is the text baseline, so the
program subtracts from it to move down the rows.

```nim
import nimPDFio

const
  Letter = PageSize(width: 612, height: 792)
  RowCount = 60
  RowsPerPage = 24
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
    c.fillRect(48, 714, 516, 26, [0.9, 0.93, 1.0])
    c.rightText(270, 722, sfCourierBold, "Number")
    c.rightText(552, 722, sfCourierBold, "Square")
    c.line(48, 714, 564, 714, 1)

    let first = (page - 1) * RowsPerPage + 1
    let last = min(first + RowsPerPage - 1, RowCount)
    for n in first..last:
      let y = float64(697 - 25 * (n - first))
      c.rightText(270, y, sfCourier, $n)
      c.rightText(552, y, sfCourier, $(n * n))
      c.line(48, y - 8, 564, y - 8, 0.5)

    c.rightText(564, 48, sfCourier, "Page " & $page & " of " & $PageCount)
    report.addPage(Letter, c)
    output.write(report.take())
    output.flushFile()

  report.finish()
  output.write(report.take())

writeSquares("squares.pdf")
```

`text`, `line` and `fillRect` do not wrap text, clip to the page, or check that
a point lies on the page. A string that starts at a negative `x`, or a row drawn
below `y` 0, is written anyway, and the program exits 0.

`RowsPerPage`, the first baseline `697`, the step `25` and the footer baseline
`48` belong together. The last baseline on a full page is
`697 - 25 * (RowsPerPage - 1)`, and that baseline has to stay above the footer.
With these numbers, 26 rows fit: row 26 is at y 72, row 27 is at y 47 and prints
over the footer, and row 30 is at y -28, off the page. This program uses 24.
`PageCount` follows `RowCount` and `RowsPerPage`, so a longer table adds pages
on its own. If you raise `RowsPerPage`, move `697`, `25` or `48` with it so the
last baseline stays above the footer. Keep the first baseline below the header
rule at 714.

`rightText` subtracts `textWidth` from the column's right edge (270 for the
number, 552 for the square, 564 for the footer). Compare that width with the
column before drawing. The number column runs from the left rule at 48 to 270,
which is 222 points. Courier is fixed-width: each character is 0.6 of the font
size, 7.2 points at size 12, so 30 characters fit in that column and 31 do not.
A 50-character heading is 360 points wide and starts at x -90, off the page.
If you change a column, change its right edge, the rules at 48 and 564, and the
header rectangle (from 48, width 516, so it ends at 564) together, and compare
`textWidth` with the new width. The drawing calls do not do that comparison.

Courier and Courier-Bold use WinAnsiEncoding. `text` and `textWidth` raise
`PdfEncodingError` for a character outside that encoding, and `PdfValueError`
for malformed UTF-8. Because `open` already truncated `squares.pdf`, an
unhandled `PdfEncodingError` leaves the file at 0 bytes. Call
`firstUnencodable` before measuring or drawing text from another source. It
returns `-1` when every character fits, otherwise the UTF-8 byte offset of the
first that does not. Replace that character, for example `<=` for `≤`, and
check the replacement before measuring it.

```nim
import nimPDFio

echo sfCourier.firstUnencodable("n <= 10")  # -1
echo sfCourier.firstUnencodable("n ≤ 10")  # 2
```

Each page starts with a fresh `Content`, so the loop draws the header and footer
again. The final page stops at row 60 even though it has room for more. To align
the right edges, `rightText` measures each string with the same font and size it
uses to draw, then subtracts that width from the column's right edge.

Each `addPage` queues the page's bytes for `take`. The program writes and flushes
that chunk before building the next page. After the last page, `finish` writes
the remaining page tree, catalog, cross-reference table and trailer. Write the
final `take` before closing the file so a viewer can open it.
