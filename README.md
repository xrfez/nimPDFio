# nimPDFio

A PDF library for Nim, in early development. It writes PDF files and opens them.
Its API may still change.

- Writing: pages of text in the 14 standard fonts or a TrueType font, lines, shapes,
  colours, clipping and pictures, enough for a ruled table over many pages or a plot.
- Reading: the pages with their boxes and rotation, the layers, where a map on a
  page lies in the world, and the objects and streams. A damaged file is mended
  where that is possible, and `notes` tells what was worked around.
- It does not draw pages, extract text or change files yet.
- A password-protected file is refused with a `PdfUnsupportedError` that names the
  feature, and so is one that has compressed objects and a damaged table of them.

Release 0.1.0 only writes: it does not open files.

`import nimPDFio` is enough for all of this. The tokenizer, the object parser, the
cross-reference tables and their repair, fonts, colour functions and the drawing list
of a page are not part of it and are imported by their own paths, such as `nimPDFio/lexer`.

The goal is a library that reads, writes, and edits PDF files, with support for
layers, georeferenced maps, and page drawing.

## Getting the library

It needs Nim 2.4.2 or newer. Name it in your package's nimble file:

```text
requires "https://github.com/xrfez/nimPDFio >= 0.1.0"
```

This also brings in [nimDeflate](https://github.com/xrfez/nimDeflate), which
packs pages, [nimJPEGio](https://github.com/xrfez/nimJPEGio), which reads
the headers of JPEG pictures, and [checksums](https://github.com/nim-lang/checksums)
and [nimcrypto](https://github.com/cheatfate/nimcrypto), which only the modules in
`nimPDFio/crypto/` use, for files protected by a password.

Or clone this repository, nimDeflate 0.3.0 or newer and nimJPEGio 0.1.1 or newer,
and give the compiler the three `src` folders:

```sh
git clone https://github.com/xrfez/nimPDFio
git clone https://github.com/xrfez/nimDeflate
git clone https://github.com/xrfez/nimJPEGio
nim c -r --path:nimPDFio/src --path:nimDeflate/src --path:nimJPEGio/src program.nim
```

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

## The pages of a file

`openPdf` takes the bytes of a whole file:

```nim fragment
import nimPDFio

var r = openPdf(readFile("report.pdf"))
```

This example makes a file of two pages in memory instead, opens it, and prints the
size of each page:

```nim
import nimPDFio

var made = initPdfDocument(title = "Two sizes")
made.addPage(PageSize(width: 612, height: 792), "")
made.addPage(PageSize(width: 842, height: 595), "")
made.finish()

var r = openPdf(made.take())
let pages = r.readPages
echo pages.pageCount, " pages"  # 2 pages
for i in 0 ..< pages.pageCount:
  let box = r.page(pages, i).cropBox
  echo "page ", i + 1, ": ", box.right - box.left, " x ", box.top - box.bottom
  # page 1: 612.0 x 792.0
  # page 2: 842.0 x 595.0
```

A box is in the page's own units and as the page lies before it is turned.
[docs/guide/pages.md](docs/guide/pages.md) has the size as a viewer shows it.

Use `layers` to list the layers of a file ([docs/guide/list-the-layers.md](docs/guide/list-the-layers.md)), `mapPositions` for the maps
of a page ([docs/guide/map-position.md](docs/guide/map-position.md)), and `load` and `decoded`
for any object and the data of a stream ([docs/guide/reading.md](docs/guide/reading.md)).

All guides: [docs/index.md](docs/index.md)

## Writing pages

For page-by-page output, start with `initPdfDocument()`. Pass a `PageSize` in
points and a `Content` to `addPage`. Each page lists only the fonts it uses,
and pages share font objects. You can also supply raw PDF drawing commands;
that page has no resources. Call `take` after each page to collect
the bytes so far. After at least one page, call `finish` and append one last
`take` to complete the file.
The document accepts a UTF-8 title and an optional creation date, a `DateTime`.

Use `Content.text` to place UTF-8 text in one of the 14 standard fonts, such as `sfHelvetica`.
`textWidth` measures it in points. Both raise `PdfEncodingError` on a character
the font cannot show. Use `firstUnencodable` to find its byte index before
drawing. All three reject malformed UTF-8 with `PdfValueError`.
For other letters, read a TrueType font file with `newFontFace` and use the
`FontFace` in the same calls. The document holds the letters used, so that the text
shows everywhere and can be searched and copied
([docs/guide/write-text-in-a-font.md](docs/guide/write-text-in-a-font.md)).

Use `addJpeg`, `addPng` or `addImage` to put a JPEG file, a PNG file or pixels into
the document once, and `Content.image` to draw it on any page
([docs/guide/write-images.md](docs/guide/write-images.md)).

Use `initPdfWriter()` to write indirect objects. Call `reserve` for forward
references and `put` to fill them, or `add` to write an object immediately.
Pass the catalog reference to `finish`. Store the bytes from each `take` in
order, including a final call after `finish`.

## Tests and documentation

To build nimPDFio and run its tests without installing Nim locally, use the
[development container](contrib/devcontainer/README.md) with Docker or an
editor that supports dev containers.

The formatting test requires [nph 0.7.0](https://github.com/arnetheduck/nph) on
your `PATH`. Without `nph` it fails on x86-64 Linux and is skipped everywhere else.

A fresh clone needs the Atlas tool (`atlas`) before `nim test`. Fetch the
packages in `atlas.lock`, as CI does when that file lists any:

```sh
atlas rep atlas.lock
```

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

nimPDFio is licensed under the [MIT licence](LICENSE). The bundled Adobe font data has separate terms.

- The Adobe Glyph List and Zapf Dingbats glyph list use the
  [BSD 3-Clause licence](tests/data/fonts/LICENSE.md). The
  [generated glyph tables](src/nimPDFio/fonts/glyphlistdata.nim) include the same notice.
- Adobe's metrics for the 14 standard PDF fonts come with
  [Adobe's AFM terms](tests/data/fonts/afm/readme.txt). The
  [generated metric tables](src/nimPDFio/fonts/std14data.nim) reproduce those terms.
