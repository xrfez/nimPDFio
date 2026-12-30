# nimPDFio

nimPDFio reads, writes and changes PDF files in pure Nim, with no C library to install.

- [Reports lay themselves out](docs/guide/write-a-report.md): text and tables flow over
  pages, table headings repeat and pages are numbered.
- [Your TrueType font](docs/guide/write-text-in-a-font.md), or one that comes with the
  package for Latin, Greek and Cyrillic *(new)*, is embedded with only the letters used, and
  the text copies back out.
- [Locked and damaged files open](docs/guide/reading.md): RC4 and AES up to 256 bits with
  the password; many broken tables are mended and listed in `notes`.
- [Text](docs/guide/text.md) and [pictures](docs/guide/images.md) come out of a file, page
  by page. *(new)*
- [Map layers](docs/guide/list-the-layers.md) and a
  [map's position](docs/guide/map-position.md) can be read, and layers and links written.
- [A page becomes a drawing list or pixels](docs/guide/draw-a-page.md). Gradients,
  hatches and images at an angle are not painted yet.

Coding agents: start at [docs/index.md](docs/index.md), one page for each task. The
[API reference](docs/api.md) lists every call and what it raises.

![Rainfall report with a line plot and ruled table. April through July totals are 24, 41, 32 and 58 mm.](docs/images/rainfall-report.png)

The [table guide](docs/guide/write-a-table.md#a-table-with-a-plot) makes this page. You can
also [pick, reorder, turn and split pages](docs/guide/change-a-file.md). *(new)*

## Install

Add one line to your `.nimble` file. For the latest release:

```text
requires "https://github.com/xrfez/nimPDFio#v0.3.0"
```

v0.3.0 lacks what is marked *(new)* above, and it paints no fax or JBIG2 scans. The example
below reads text, so until the next release it needs this line in place of that one:

```text
requires "https://github.com/xrfez/nimPDFio#devel"
```

Use Nim 2.4.2 or newer, a 64-bit target and the ORC (default), ARC or atomic ARC memory
manager; `refc` and `nim js` are unsupported. Nimble and Atlas install nimDeflate,
nimJPEGio, checksums and nimcrypto. The API may still change.

## Write an invoice and read it back

Save this as `invoice.nim` in your Nimble package and run `nimble c -r invoice.nim`. It
writes `nimPDFio-invoice.pdf` in the current directory, replacing any file of that name,
then opens the same bytes and prints their text.

```nim
import std/strutils
import nimPDFio

func money(cents: int): string =
  $(cents div 100) & "." & align($(cents mod 100), 2, '0')

var report = initReport(PageA4, title = "Invoice 417")
report.heading("Invoice 417")
report.paragraph("To Ada Example. Please pay within ", bold("30 days"), ".")
report.beginTable(
  [column("Item", share(3)), numberColumn("Count"), numberColumn("EUR")]
)
var total = 0
for (item, count, price) in [("Oak shelf", 2, 4950), ("Steel bracket", 8, 625)]:
  report.row(item, count, money(count * price))
  total += count * price
report.endTable("Total", "", money(total))
report.finish()
let invoice = report.take()
writeFile("nimPDFio-invoice.pdf", invoice)

var reopened = openPdf(invoice)
for page in reopened.pageTexts:
  echo page.text
```

It prints (table cells are parted by tabs):

```text
Invoice 417
To Ada Example. Please pay within 30 days.

Item	Count	EUR

Oak shelf	2	99.00

Steel bracket	8	50.00

Total	149.00

Page 1
```

Without Nimble, get a checkout, save `invoice.nim` in its folder, whose `nim.cfg` gives the
import paths, and run it (`-b v0.3.0` gets the release):

```sh
git clone -b devel https://github.com/xrfez/nimPDFio && cd nimPDFio
nim depsSync && nim c -r invoice.nim
```

## What it does not do

**Not yet:** joining or stamping files (use `qpdf`), filling forms (use `pdftk`), writing files with a
password (use `qpdf`), or writing right-to-left or letter-joining text (place it as a picture).
**Never:** HTML to PDF (print from a browser), text recognition (use Tesseract) or printing
(use your system's print command).

What it refuses in the files you give it, and what each error means:
[errors and limits](docs/limits.md).

## Docs, tests and licence

The [task index](docs/index.md) leads to the guides and to
[complete example programs](docs/index.md#standalone-examples). CI builds and tests with
Nim 2.4.4 on Linux and Windows and checks written PDFs with qpdf, Poppler and MuPDF. To run
the tests yourself, use the [development container](contrib/devcontainer/README.md):

```sh
nim depsSync
nim test
```

[MIT](LICENSE), with separate terms for the [Adobe glyph lists](tests/data/fonts/LICENSE.md)
and [Adobe font metrics](tests/data/fonts/afm/readme.txt). The bundled Liberation fonts use
the [SIL Open Font License 1.1](src/nimPDFio/standins/LICENSE).
