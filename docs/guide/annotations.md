# The annotations of a page

Annotations are what stands on a page beside its content: links, form fields, stamps,
highlights and notes. `annotations` lists them for one page in the order in which they are
painted. A program that reads a file passes the file's bytes to `openPdf`:

```nim fragment
import nimPDFio

var r = openPdf(readFile("catalogue.pdf"))
let pages = r.readPages
var names = PdfNames()
for i in 0 ..< pages.pageCount:
  for item in r.annotations(pages, names, r.page(pages, i)):
    echo "page ", i + 1, ": ", item.kind
```

`names` keeps the named places of the file, so use the same one for all of its pages.

The example makes a page with four links in memory instead, so it runs as it stands and
touches no file. The second half lists the links with their boxes:

```nim
import std/options
import nimPDFio

func dict(entries: varargs[(string, PdfObject)]): PdfObject =
  toPdf(initPdfDict(@entries))

func name(text: string): PdfObject =
  toPdf(PdfName(text))

func numbers(values: varargs[int]): PdfObject =
  var items: seq[PdfObject]
  for value in values:
    items.add toPdf(value)
  toPdf(items)

func link(rect: PdfObject, more: (string, PdfObject)): PdfObject =
  dict({"Subtype": name("Link"), "Rect": rect, "Border": numbers(0, 0, 0), more[0]: more[1]})

var w = initPdfWriter()
let tree = w.reserve()
let page = w.reserve()
let web = dict({"S": name("URI"), "URI": toPdf("https://example.org/")})
let top = toPdf(@[toPdf(page), name("Fit")])
w.put(
  page,
  dict(
    {
      "Type": name("Page"),
      "Parent": toPdf(tree),
      "MediaBox": numbers(0, 0, 300, 200),
      "Annots": toPdf(
        @[
          link(numbers(20, 150, 120, 170), ("A", web)),
          link(numbers(120, 120, 20, 100), ("Dest", top)),
          link(numbers(20, 50, 120, 70), ("Dest", toPdf("sheet 9"))),
          link(numbers(20, 20, 120), ("A", web)),
        ]
      ),
    }
  ),
)
w.put(
  tree,
  dict({"Type": name("Pages"), "Kids": toPdf(@[toPdf(page)]), "Count": toPdf(1)}),
)
w.finish(w.add(dict({"Type": name("Catalog"), "Pages": toPdf(tree)})))

func told(box: Option[PdfBox]): string =
  if box.isSome:
    let b = box.get
    result = $b.left & " " & $b.bottom & " to " & $b.right & " " & $b.top
  else:
    result = "no box"

func told(target: Target): string =
  if target.kind == tgWeb:
    result = target.address
  elif target.kind == tgPage and target.page.isSome:
    result = "page " & $(target.page.get + 1)
  else:
    result = "nowhere"
  for fault in target.faults:
    result.add " (" & $fault & ")"

var r = openPdf(w.take())
let pages = r.readPages
var names = PdfNames()
for item in r.annotations(pages, names, r.page(pages, 0)):
  if item.kind == akLink:
    echo item.box.told, ": ", item.target.told
    for fault in item.faults:
      echo "  ", fault
```

It prints:

```text
20.0 150.0 to 120.0 170.0: https://example.org/
20.0 100.0 to 120.0 120.0: page 1
20.0 50.0 to 120.0 70.0: nowhere (the file has no place of this name)
no box: https://example.org/
  its place on the page is missing or is not four numbers
```

| Field | Meaning |
|---|---|
| `kind`, `subtype` | What it is. A kind without a value of its own is `akOther`, and `subtype` has its name. |
| `box` | Its place on the page, from the lower left corner of `cropBox`, in units of `userUnit`, before `rotation`. [The pages](pages.md#the-pages) says how that becomes pixels. |
| `areas` | The parts of the box where a link reacts, or the text that a highlight marks. A link over two lines has two. Empty means the whole box. |
| `flags` | What the file asks for, such as `afHidden`. Hidden ones are in the list too. |
| `target` | Where a click leads, told as for [a bookmark](bookmarks.md#where-a-bookmark-leads). |
| `appearance` | `asPainted` when the file has a picture of it, `asOff` for the empty state of a tick box, else `asNone`. |
| `id`, `dict` | The object, and all its entries as written. |
| `faults` | What was wrong with it. |

`drawList` and `picture` give the content of a page without its annotations.

To find the link under a point, go through the list from the end, as the last one lies on
top. Pass over those with `afHidden` or `afNoView`, and look in `areas` when there are any,
else in `box`.

## What can go wrong

A page without annotations gives an empty list. One that is damaged never loses the others:
its `faults` say what is wrong, and the rest of it is usable.

| Fault | What is done |
|---|---|
| `anBoxWrong` | `box` is none. A box without a width or height is none too, but is no fault: invisible signatures have one. |
| `anKindMissing` | The kind is `akOther`, and `subtype` is empty. |
| `anAreasWrong` | Areas that lack a number are left out. When an area of a link is not in its box, all of them are, and the whole box counts. |
| `anStateWrong` | The file has no picture of it, or none for its state. No other one is taken for it. A popup, a link without a border and a box without an area need none. |

What stands in the list and is no annotation at all is left out. The reader's `notes` then
have `nkAnnotationList`, with the number of the object, or else of the list or the page.

`annotations` raises `PdfLimitError` when one page takes more than `maxTargetBytes`. An
annotation written in the page counts like one behind a reference. By default there is
room for hundreds of thousands of annotations.
