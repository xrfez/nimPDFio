# The catalog and pages of a file

## The catalog

The catalog is the dictionary from which the pages, bookmarks and layers of a file
hang. `catalog` in `nimPDFio/doc/catalog` returns it with its reference:

```nim
import std/syncio
import nimPDFio
import nimPDFio/[objects, reader]
import nimPDFio/doc/catalog

var report = initPdfDocument(title = "Report")
report.addPage(PageSize(width: 612, height: 792), "")
report.finish()
writeFile("report.pdf", report.take())

var r = openPdf(readFile("report.pdf"))
let found = r.catalog
echo found.id.num, ": ", found.dict.len, " entries"
```

It is the dictionary that the trailer's `/Root` leads to. When `/Root` leads to no
catalog, all objects are searched for a dictionary with `/Type /Catalog`. One whose
`/Pages` leads to a dictionary is preferred, then the one with the highest number.
A file without any catalog raises `PdfSyntaxError`.

## The pages

`readPages` in `nimPDFio/doc/pages` walks the page tree once. `pageCount` is the number
of pages it found, and `page` reads one of them, counted from 0:

```nim
import std/syncio
import nimPDFio
import nimPDFio/[objects, reader]
import nimPDFio/doc/pages

var report = initPdfDocument(title = "Report")
report.addPage(PageSize(width: 612, height: 792), "")
report.finish()
writeFile("report.pdf", report.take())

var r = openPdf(readFile("report.pdf"))
let found = r.readPages
for i in 0 ..< found.pageCount:
  let one = r.page(found, i)
  echo one.cropBox, " turned by ", one.rotation
```

The walk loads the dictionary of every page, but no content. `page` looks up what that
page needs and leaves its content streams in the file. `load` returns the data of one,
still encoded.

| Field | Meaning |
|---|---|
| `id`, `dict` | The page's reference and its own entries. The reference has number 0 when the page is written inside the tree. |
| `mediaBox`, `cropBox` | The page's own box, or that of the nearest node above. The crop box defaults to the media box. |
| `bleedBox`, `trimBox`, `artBox` | The page's own box. Each defaults to the crop box. |
| `rotation` | 0, 90, 180 or 270 degrees clockwise, own or from the nearest node above. |
| `userUnit` | The size of one unit in points, 1 by default. The boxes are in units, not in points. |
| `resources` | The page's own dictionary, or that of the nearest node above. It is not merged with others. |
| `contents` | References of the content streams in order. |

A box has `left < right` and `bottom < top`, whichever corners the file names, and is cut
to the media box. "Above" is the way the walk came down. `/Parent` is not consulted.

A file can have up to `maxPages` pages and `maxPageTreeDepth` levels of nodes. Beyond
that `readPages` raises `PdfLimitError`. An index without a page raises `PdfError`.

## Faults that are worked around

These are added to the reader's `notes`, each once per object. A fault in a page or node that is written
inside the tree has the number of the object that holds it. When that holder has no number, the note's
number is negative and different for each fault, because 0 would fold them into one.

| Note | What is done |
|---|---|
| `nkObjectUnreadable` | A damaged object, or a circle of references, counts as null. So does an object beyond a limit that is only met in the search for a catalog. |
| `nkRootWrong` | The catalog was found by its `/Type`. The note has its number. |
| `nkCatalogType` | The dictionary at `/Root` is used, as it has pages, although its `/Type` is not `/Catalog`. |
| `nkPageNode` | An entry of the tree that is neither page nor node is left out. The note has its number, or that of the node which holds it. When it is the catalog's number, `/Pages` is missing. |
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
