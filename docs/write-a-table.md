# Write a table to a PDF file

Save the program below as `squares.nim` and run `nim c -r squares.nim` with
`nimPDFio` on Nim's import path. It opens `squares.pdf` in the current directory,
creating an empty file or truncating an existing one, then writes 60 rows across
three US Letter pages.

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

Each page starts with a fresh `Content`, so the loop draws the header and footer
again. The final page stops at row 60 even though it has room for more. To align
the right edges, `rightText` measures each string with the same font and size it
uses to draw, then subtracts that width from the column's right edge.

Each `addPage` queues the page's bytes for `take`. The program writes and flushes
that chunk before building the next page. After the last page, `finish` writes
the remaining page tree, catalog, cross-reference table and trailer. Write the
final `take` before closing the file so a viewer can open it.

Courier and Courier-Bold use WinAnsiEncoding. For text from another source,
call `sfCourier.firstUnencodable(label)` before measuring or drawing it. A result
of `-1` means every character fits. Otherwise, the result is the UTF-8 byte offset
of the first unsupported character. Replace that character with an equivalent
that fits, such as `->` for `→`, or report the problem to the caller. Check the
replacement before measuring it. Both `textWidth` and `text` raise
`PdfEncodingError` for an unsupported character. Malformed UTF-8 raises
`PdfValueError` during validation, measurement or drawing.
