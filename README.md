# nimPDFio

A PDF library for Nim, in early development. Today it writes PDF files: pages with
Courier text, lines and filled rectangles, which is enough for a ruled table of
any length. It does not read PDF files yet, and its API may still change.

The goal is a library that reads, writes, and edits PDF files, with support for
layers, georeferenced maps, and page drawing.

## A two-page table

Coordinates start at the bottom left. Each page repeats a shaded header and
uses `textWidth` to align the values on the right. Save `tablePdf` as a PDF file.

```nim
import nimPDFio

var report = initPdfDocument(title = "Squares")
for page in 1..2:
  var c: Content
  c.fillRect(48, 712, 516, 26, rgb(0.9, 0.93, 1.0))
  c.text(56, 720, sfCourierBold, 12, "Number")
  c.text(512, 720, sfCourierBold, 12, "Square")
  c.line(48, 712, 564, 712, 1)
  for row in 1..24:
    let n = (page - 1) * 24 + row
    let value = $(n * n)
    let y = float64(720 - 26 * row)
    c.text(56, y, sfCourier, 12, $n)
    c.text(556 - sfCourier.textWidth(12, value), y, sfCourier, 12, value)
    c.line(48, y - 8, 564, y - 8, 0.5)
  c.text(288, 48, sfCourier, 10, $page & " of 2")
  report.addPage(PageSize(width: 612, height: 792), c)
report.finish()
let tablePdf = report.take()
echo tablePdf[0..7]  # %PDF-1.7
```

Guides: [docs/index.md](docs/index.md)

## Writing pages

For page-by-page output, start with `initPdfDocument()`. Pass a `PageSize` in
points and a `Content` to `addPage`. Each page lists only the fonts it uses,
and pages share font objects. You can also supply raw PDF drawing commands
and an optional resource dictionary. Call `take` after each page to collect
the bytes so far. After at least one page, call `finish` and append one last
`take` to complete the file.
The document accepts a UTF-8 title and an optional caller-supplied PDF creation date.

Use `Content.text` to place UTF-8 text in `sfCourier` or `sfCourierBold`.
`textWidth` measures it in points. Both raise `PdfEncodingError` on a character
outside WinAnsiEncoding. Use `firstUnencodable` to find its byte index before
drawing. All three reject malformed UTF-8 with `PdfValueError`.

Use `initPdfWriter()` to write indirect objects. Call `reserve` for forward
references and `put` to fill them, or `add` to write an object immediately.
Pass the catalog reference to `finish`. Store the bytes from each `take` in
order, including a final call after `finish`.

## Requirements

Nim 2.4.2 or newer. The formatting test also requires
[nph 0.7.0](https://github.com/arnetheduck/nph) on your `PATH`; on Windows it is skipped
when `nph` is missing.

## Tests and documentation

From the repository root, `nim test` without a name runs everything. Pass a
test name to run that test alone. The following command runs the formatting
test.

```sh
nim test tformat
```

This command generates the HTML documentation in `htmldocs/`.

```sh
nim docs
```

## Licence

[MIT](LICENSE)
