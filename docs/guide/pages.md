# The catalog and pages of a file

## The pages

`readPages` walks the page tree once. `pageCount` is the number of pages it found, and
`page` reads one of them, counted from 0. A program that reads a file passes the file's
bytes to `openPdf`:

```nim fragment
import nimPDFio

var r = openPdf(readFile("report.pdf"))
```

The example makes its two pages in memory instead, so it runs as it stands and touches
no file. It prints the size of every page, turned as a viewer shows it, in points:

```nim
import nimPDFio

var made = initPdfDocument(title = "Report")
made.addPage(PageLetter, "")
made.addPage(landscape(PageA4), "")
made.finish()

var r = openPdf(made.take())
let found = r.readPages
for i in 0 ..< found.pageCount:
  let size = r.page(found, i).displaySize
  echo "page ", i + 1, ": ", size.width, " x ", size.height, " points"
```

`displaySize` returns a `PageSize` in points (1/72 inch) that you can pass to `addPage`, which
raises `PdfValueError` for a side outside 0.000001 to 1e12 points. The size is that of the
crop box, as far as it lies in the media box, times `userUnit`. A page turned by 90 or 270
degrees has its width and height exchanged. An unusable crop box falls back to the media box,
and an absent or nonpositive `/UserUnit` counts as 1. A `/Rotate` that is no multiple of 90 is
passed over: that of a node above counts, or else none.

The walk loads the dictionary of every page, but no content. `page` looks up what that
page needs and leaves its content streams in the file. `load` returns the data of one,
still encoded.

`page.toPixels(scale)` takes the page's own coordinates to the pixels of the page as a viewer
shows it: see [where an annotation is](annotations.md#where-an-annotation-is-on-the-screen).

| Field | Meaning |
|---|---|
| `id`, `dict` | The page's reference and its own entries. The reference has number 0 when the page is written inside the tree. |
| `mediaBox`, `cropBox` | The page's own box, or that of the nearest node above. The crop box defaults to the media box. |
| `bleedBox`, `trimBox`, `artBox` | The page's own box. Each defaults to the crop box. |
| `rotation` | 0, 90, 180 or 270 degrees clockwise, own or from the nearest node above. |
| `userUnit` | The size of one unit in points, 1 by default. The boxes are in units, not in points. |
| `resources` | The page's own dictionary, or that of the nearest node above. It is not merged with others. |
| `resourcesId` | The object that `resources` were read from, on the page or on that node. Its number is 0 when they are written in place, or absent. |
| `contents` | References of the content streams in order. |

A box has `left < right` and `bottom < top`, whichever corners the file names, and is cut
to the media box. "Above" is the way the walk came down. `/Parent` is not consulted.

A file can have up to `maxPages` pages and `maxPageTreeDepth` levels of nodes. Beyond
that `readPages` raises `PdfLimitError`. An index without a page raises `PdfError`.

## The labels of the pages

A viewer often shows "iv" or "A-3" as the number of a page, as the file asks. `pageLabels`
returns these texts, one for each page:

```nim fragment
import nimPDFio

var r = openPdf(readFile("report.pdf"))
let labels = r.pageLabels(r.readPages)
echo "The first page is called ", labels.texts[0]
```

The example makes a file with two pages of preface, two of text and an appendix in memory,
and touches no file. Its last lines read the labels:

```nim
import nimPDFio

func dict(entries: varargs[(string, PdfObject)]): PdfObject =
  toPdf(initPdfDict(@entries))

func name(text: string): PdfObject =
  toPdf(PdfName(text))

var w = initPdfWriter()
let tree = w.reserve()
var pages: seq[PdfObject]
for _ in 1 .. 5:
  pages.add toPdf(w.add(dict({"Type": name("Page"), "Parent": toPdf(tree)})))
w.put(
  tree, dict({"Type": name("Pages"), "Kids": toPdf(pages), "Count": toPdf(5)})
)
# Each range starts at a page, counted from 0, and goes on up to the next one.
let ranges = toPdf(
  @[
    toPdf(0), dict({"S": name("r")}),
    toPdf(2), dict({"S": name("D")}),
    toPdf(4), dict({"S": name("D"), "P": toPdf("A-"), "St": toPdf(3)}),
  ]
)
let labelTree = dict({"Nums": ranges})
w.finish(
  w.add(
    dict({"Type": name("Catalog"), "Pages": toPdf(tree), "PageLabels": labelTree})
  )
)

var r = openPdf(w.take())
let labels = r.pageLabels(r.readPages)
for i, text in labels.texts:
  echo "page ", i + 1, " is called ", text
```

It prints:

```text
page 1 is called i
page 2 is called ii
page 3 is called 1
page 4 is called 2
page 5 is called A-3
```

`fromFile` is false when the file does not say how to label any page. The texts are the plain
numbers "1", "2", "3" and so on then. A label is for people: two pages can have the same one,
and it can be empty. `page` takes the index of a page, not its label.

| In the file | The labels |
|---|---|
| Style `D`; `R` or `r`; `A` or `a` | 1, 2, 3; Roman numbers; A to Z, then AA to ZZ, AAA to ZZZ |
| No style | The prefix alone |
| Roman 4,000 and more | An M for each thousand: MMMM |
| A start below 1 | The prefix alone, up to the page with the number 1 |
| Pages before the first range | 1, 2, 3 |
| Two ranges that start at one page | The later one counts, with a note |

A label takes up to `maxPageLabelBytes`, 1,024 by default. `pageLabels` raises `PdfLimitError`
when all labels, with what was looked up for them, take more than `maxTargetBytes`.

## The catalog

The catalog is the dictionary from which the pages, bookmarks and layers of a file
hang. `catalog` returns it with its reference.
This example, too, makes its page in memory:

```nim
import nimPDFio

var made = initPdfDocument(title = "Report")
made.addPage(PageLetter, "")
made.finish()

var r = openPdf(made.take())
let found = r.catalog
echo found.id.num, ": ", found.dict.len, " entries"
```

It is the dictionary that the trailer's `/Root` leads to. When `/Root` leads to no
catalog, all objects are searched for a dictionary with `/Type /Catalog`. One whose
`/Pages` leads to a dictionary is preferred, then the one with the highest number.
If the search meets a wrong entry in the file's table, the file is scanned as
[reading.md](reading.md) tells, and `/Root` is followed once more: a table that starts at
a wrong number can hide the catalog until then.
A file without any catalog raises `PdfSyntaxError`.

## Faults that are worked around

These are added to the reader's `notes`, each once per object. A page or node written
inside the tree has no number: its faults are noted under the nearest numbered node
above it, or else under the catalog. Only when the catalog has no number either, as it is
written in the trailer, is the note's number 0. One note then stands for all faults of
that kind there.

| Note | What is done |
|---|---|
| `nkObjectUnreadable` | A damaged object, or a circle of references, counts as null. So does an object beyond a limit that is only met in the search for a catalog. |
| `nkRootWrong` | The catalog was found by its `/Type`. The note has its number. |
| `nkCatalogType` | The dictionary at `/Root` is used, as it has pages, although its `/Type` is not `/Catalog`. |
| `nkPageNode` | An entry of the tree that is neither page nor node is left out. With the catalog's number, `/Pages` is missing or unusable, or the entry is in a node written in the catalog. |
| `nkPageType` | A page or node is told by its keys. With `/Type /Page` it is a page, unless it has a `/Kids` array with entries and no `/Contents`. Otherwise such an array makes a node, even beside `/Contents`. |
| `nkPageKidsLeft` | Kids of a page are not walked. The note says they were left out. |
| `nkNodeContents` | The `/Contents` of a node is not shown. |
| `nkPageKids` | A node without an array of kids has no pages. |
| `nkPageCount` | The pages found count, not `/Count`. |
| `nkPageLoop` | A node met below itself is left out there. |
| `nkPageRepeated` | A page listed twice is there twice. A node or an array of kids is used only the first time. |
| `nkBoxWrong` | A box that is not four numbers around an area counts as absent, and so does one outside the media box. |
| `nkMediaBoxMissing` | The page gets Letter size, 612 by 792 units. |
| `nkRotateWrong`, `nkUserUnitWrong`, `nkResourcesWrong` | The value counts as absent, so that of the node above or the default is used. |
| `nkContentsWrong` | What is no stream is left out of `contents`. |
| `nkPageLabelList` | `/PageLabels` that is no dictionary gives no labels. In its tree, what is no node or no range is left out. A range with a negative or non-whole page index is left out too; one that starts at or past the page count is passed over without a note. |
| `nkPageLabelRepeated` | A part of the tree of labels is used only the first time. Of two ranges that start at one page the later one counts. |
| `nkPageLabelEntry` | An unusable prefix or style of a range counts as absent, and an unusable start as 1. Unreadable bytes of a prefix became U+FFFD. |
| `nkPageLabelLong` | A label is longer than `maxPageLabelBytes`. The page has its plain number, counted from 1, instead. |
