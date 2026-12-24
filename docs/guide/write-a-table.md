# Write a table to a PDF file

Clone nimPDFio and the four packages it uses, nimDeflate, nimJPEGio,
[checksums](https://github.com/nim-lang/checksums) and
[nimcrypto](https://github.com/cheatfate/nimcrypto), into one folder. Save the program
below as `squares.nim` in an empty folder and run:

```sh
nim c -r --path:<clones>/nimPDFio/src --path:<clones>/nimDeflate/src --path:<clones>/nimJPEGio/src --path:<clones>/checksums/src --path:<clones>/nimcrypto squares.nim
```

Replace `<clones>` with the path of the folder that holds the clones. That command
works in an empty folder: it does not need `nimPDFio` already on Nim's import path. The program
opens `squares.pdf` in the current directory, creating an empty file or
truncating an existing one, then writes 60 rows across three US Letter pages
(26, 26 and 8 rows).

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
