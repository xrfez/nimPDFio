# Write a report

You give headings, text, tables and pictures from top to bottom. The report wraps the text,
starts new pages and numbers them.

Reports come with the release after 0.2.0. Until that is out, your `.nimble` file must require
the development branch, `devel`, in place of the [install](../../README.md#install) line:

```text
requires "https://github.com/xrfez/nimPDFio#devel"
```

Save this program as `invoice.nim` in that Nimble package, then compile and run it. The program
writes `invoice.pdf` in the current directory and replaces any file of that name.

```nim
import std/strformat
import nimPDFio

const Items = [("Oak shelf, 90 cm", 2, 4950), ("Steel bracket", 8, 625), ("Delivery", 1, 1200)]

func money(cents: int): string = # For amounts from 0 up.
  &"{cents div 100}.{cents mod 100:02}"

var r = initReport(PageA4, title = "Invoice 417")
r.heading("Invoice 417")
r.paragraph("To Ada Example, 1 Sample Street. Please pay within ", bold("30 days"), ".")
r.beginTable([
  column("Item", share(3)), numberColumn("Count"), numberColumn("Price"), numberColumn("Amount")
])
var total = 0
for (item, count, price) in Items:
  r.row(item, count, money(price), money(count * price))
  total += count * price
r.endTable("Total", "", "", money(total))
r.paragraph("Thank you for your order.")
r.finish()
writeFile("invoice.pdf", r.take())
```

You get one A4 page: the heading, a line of text, a table with a tinted head, a total of 161.00
in bold, a last line, and "Page 1" at the foot. `finish` completes the file and `take` hands over
its bytes, so call them in this order.

The other programs on this page end with the bytes in `pdf`. Save them with `writeFile` as above.
Lengths are in points, 72 to an inch; `mm(20)` and `inch(1)` convert. `PageLetter` is US Letter.

## Text

A paragraph takes any number of parts and joins them: strings, whole numbers, `bold`, `italic`
and `textRun`, which has a font, a size and a colour of its own. A heading has level 1, 2 or 3.

```nim
import nimPDFio

var r = initReport(PageA4)
r.heading("Site visit")
r.heading("Findings", 2)
r.paragraph("We checked ", 12, " joints. ", bold("Two are loose"), " and ", italic("one"), " is wet.")
r.paragraph("Status: ", textRun("urgent", sfCourierBold, 11, rgb(0.7, 0.1, 0.1)))
r.space(20)
r.paragraph("First line\nSecond line")
r.newPage()
r.paragraph("On a page of its own.")
r.finish()
let pdf = r.take()
```

A heading never stands alone at the foot of a page: it moves on with what follows it.

Text copied from Word, a web page or a Mac may hold characters that the standard fonts lack. A
no-break hyphen (`\u2011`) prints as `-`, the invisible `\u2060` and `\uFEFF` print nothing, and
no line breaks at any of them, unless a soft hyphen, `\u200B` or a blank stands beside it. A letter and its accent stored apart (`e\u0301`) print as one, `é`.

## Tables, columns and the total

`beginTable` takes the columns, `row` one cell for each of them, and `endTable` closes the table.
A column has a width in points or a `share` of what the others leave; without either it has
`share(1)`. A `numberColumn` ends at the right.

```nim
import std/strutils
import nimPDFio

const Readings = [("North", 12.5), ("South", 7.25), ("West", 0.1 + 0.2)]

var r = initReport(PageA4)
r.beginTable([column("Place", share(2)), column("Note", share(3)), numberColumn("Rain, mm", 90)])
var sum = 0.0
for (place, rain) in Readings:
  let note = if rain > 10: bold("wet") else: italic("dry")
  r.row(place, note, formatFloat(rain, ffDecimal, 2))
  sum += rain
r.endTable("Total", "", formatFloat(sum, ffDecimal, 2))

r.beginTable([column("Name"), column("Town")])
for line in ["Ada,Exampleton", "Ben,Sampleford"]:
  r.row(line.split(','))
r.endTable()
r.finish()
let pdf = r.take()
```

A cell takes what a paragraph takes. A float does not compile, since only you know how many
digits to show: write it as text with `formatFloat`. Count money in whole cents and write it as
text too, like `money` in the invoice, so that no sum is off by a rounded digit.

Long text wraps in its cell. A table that reaches the next page repeats its head there, no row is
torn, and the total stays with the last row.

## Pictures

Give the picture to `r.document` once and draw it as often as you like, with the width and height
you want. `taLeft`, `taCentre` and `taRight` place it.

```nim
import nimPDFio

var r = initReport(PageA4)
let checks = r.document.addImage(2, 2, 1, "\x20\xC0\xC0\x20") # 2 by 2 grey pixels.
r.heading("Two sizes")
r.picture(checks, 200, 200, taCentre)
r.picture(checks, 40, 40)
r.finish()
let pdf = r.take()
```

For a file of yours use `addJpeg` or `addPng`. `picture` stretches to the size you give, so work
out the height from the pixels to keep the shape. The tests compile this program and do not run it:

```nim fragment
import nimPDFio
import nimPDFio/images/dct

var r = initReport(PageA4)
var bytes = readFile("photo.jpg")
let info = jpegInfo(bytes.toOpenArrayByte(0, bytes.high))
let photo = r.document.addJpeg(move(bytes))
r.picture(photo, 300, 300 * info.height / info.width)
r.finish()
writeFile("photo.pdf", r.take())
```

[Put pictures on a page](write-images.md) tells which files work.

## Page numbers

Each page says "Page 1", "Page 2" and so on. `footer` changes the line: `$page` is the number of
the page, `$pages` the number of all pages, and `$$` a dollar. The rest is your text, in any
language that the font can write. An empty `footer` leaves the line out.

```nim
import nimPDFio

for footer in ["Page $page of $pages", "Seite $page von $pages", ""]:
  var r = initReport(PageA4, footer = footer)
  r.paragraph("First page")
  r.newPage()
  r.paragraph("Second page")
  r.finish()
  let pdf = r.take()
```

## A look of your own

A `ReportTheme` holds fonts, sizes, colours, gaps and margins. Name what you want to change; the
rest stays. The four fonts and that of a table's head are set one by one.

```nim
import nimPDFio

const Green = rgb(0.1, 0.35, 0.25)
let theme = ReportTheme(
  bodyFont: toTextFont(sfTimesRoman),
  boldFont: toTextFont(sfTimesBold),
  italicFont: toTextFont(sfTimesItalic),
  headingFont: toTextFont(sfTimesBold),
  bodySize: 12,
  headingColor: Green,
  left: some(mm(25)),
  right: some(mm(25)),
  footerAlign: taCentre,
  table: TableStyle(
    headFont: toTextFont(sfTimesBold), headColor: Green, headFill: rgb(0.9, 0.95, 0.92)
  ),
)
var r = initReport(PageA4, theme = theme)
r.heading("In Times")
r.paragraph("Plain, ", bold("bold"), " and ", italic("italic"), ".")
r.beginTable([column("Item"), numberColumn("Count")])
r.row("Shelf", 2)
r.endTable()
r.finish()
let pdf = r.take()
```

`toTextFont(newFontFace(readFile("DejaVuSans.ttf")))` takes a TrueType file, which you need for
Greek or Cyrillic text, for example: [write text in a TrueType font](write-text-in-a-font.md).
All fields: [ReportTheme](../api.md#reporttheme) and [TableStyle](../api.md#tablestyle).

## Draw between the blocks

`need` makes sure that there is room, `content` is the open page, and `moveTo` says where the
next block starts. `r.y` is the top of the free room, `r.left` and `r.right` are its edges. `y`
counts upwards from the bottom of the page, so subtract to go down.

```nim
import nimPDFio

var r = initReport(PageA4)
r.heading("Rain by month", 2)
r.need(90)
let base = r.y - 70
for i, rain in [24.0, 41, 32, 58]:
  r.content.fillRect(r.left + 50 * float(i), base, 30, rain, rgb(0.2, 0.5, 0.6))
r.content.line(r.left, base, r.right, base, 0.5)
r.content.text(r.left, base - 14, sfHelvetica, 9, "April to July, in mm")
r.moveTo(base - 20)
r.paragraph("The text goes on below the drawing.")
r.finish()
let pdf = r.take()
```

[Draw a plot](write-shapes.md) has the other shapes.

## Thousands of rows

A full page is ready at once. Take the bytes while you add rows and write them to the file, and
the program holds about a page of them at a time. This one replaces `rows.pdf`:

```nim
import nimPDFio

let output = open("rows.pdf", fmWrite)
var r = initReport(PageA4)
r.beginTable([numberColumn("Number"), numberColumn("Square")])
for n in 1 .. 5_000:
  r.row(n, n * n)
  output.write(r.take())
r.endTable()
r.finish()
output.write(r.take())
output.close()
```

Keep the pieces in order, with the last one after `finish`. Without it viewers call the file
damaged.

## When something does not fit

Nothing is cut or shrunk. What cannot be laid out raises a `PdfValueError` that names the block,
and in a table the row and the column. A refused paragraph, picture or row leaves the report as
it was, so the program can go on:

```nim
import nimPDFio

var r = initReport(PageA4)
r.beginTable([column("Part", 80), column("Address")])
try:
  r.row("Superstructure", "https://example.com/parts")
except PdfValueError as error:
  echo error.msg
  r.row("Super\u00ADstructure", breakable("https://example.com/parts"))
r.endTable()
r.finish()
let pdf = r.take()
```

It prints the first message of this table. The second row may break. A web address is not
parted by itself: `breakable` gives it back with a zero-width space wherever a line may end,
behind a `/` or `=` and in front of a `.` or `-` for instance, and what is printed and copied
is the address. File paths and e-mail addresses take it too. By hand, a line may end at a soft
hyphen (`\u00AD`), which shows a hyphen there, and at a zero-width space (`\u200B`), which
shows nothing. A piece without such a place that is wider than its line is still refused.

| The message says | What helps |
|---|---|
| `table row 1, column 1: word "Superstructure" needs 72.138 points, the line has 64` | A wider column, or a place to break as above. |
| `Helvetica cannot encode U+2264` | Another character, such as `<=` for `≤`, or a theme with a [font file](write-text-in-a-font.md). |
| `table row 3: cells given 1, columns 2` | One cell for each column, `""` for an empty one. Rows count from 1, refused ones too. |
| `table columns need 600.0 points, the page has 425.0` | Narrower columns, a `share`, smaller margins or `PageA4.landscape`. |
| `picture needs 600.0 points of width, the margins leave 425.0` | A smaller width, or smaller margins. |
| `is a table that is still open: close it with endTable first` | Call `endTable` before the next block. |
| `report footer has "$5": it takes $page, $pages, and $$ for a dollar` | `$$5` |
| `PDF document has no pages` | Add a block before `finish`. |
| `type mismatch` at a `row`, from the compiler | A float in a cell: `formatFloat(x, ffDecimal, 2)`. |

Reports have no tables in tables, no merged cells, no newspaper columns, no text around pictures,
no straight right edges and no hyphenation by language.

More messages and what they mean: [errors and limits](../limits.md).
