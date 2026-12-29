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
| `box` | Its place on the page in the page's own units, the same coordinates as the numbers of `cropBox`: not counted from the corner of the crop box, and before `rotation` and `userUnit`. [Where an annotation is on the screen](#where-an-annotation-is-on-the-screen) makes pixels of it. |
| `areas` | The parts of the box where a link reacts, or the text that a highlight marks. A link over two lines has two. Empty means the whole box. |
| `flags` | What the file asks for, such as `afHidden`. Hidden ones are in the list too. |
| `contents` | What is written in it, such as the comment of a note. The line ends are those of the file: CR, LF or CR LF. |
| `author` | Who made it. Empty for a form field, where the same entry of the file is the field's name. |
| `field` | The full name of the form field, as in `address.city`. Empty for other kinds. |
| `modified` | When it was last changed: its `text`, and in `date` its parts where the text is a date. |
| `color` | Its colour as red, green and blue, converted from grey or CMYK where the file has that. None when it names none, as with an empty `/C`, and when `/C` is anything else than 1, 3 or 4 numbers from 0 to 1 (`anColorWrong`). |
| `target` | Where a click leads, told as for [a bookmark](bookmarks.md#where-a-bookmark-leads). |
| `appearance` | `asPainted` when the file has a picture of it, `asOff` for the empty state of a tick box, else `asNone`. |
| `id`, `dict` | The object, and all its entries as written. |
| `faults` | What was wrong with it. |

The fields of a form can stand in a tree: `field` joins the name of each level, from the root
down, with dots. A level without a name adds nothing, so two widgets of one field have the
same name. An empty name is a level too: between two others it leaves two dots, and at the
lower end it adds nothing. A name that holds a dot itself, which the format forbids, stays as written. The
value of a field is not read: it is in `dict`, or in a parent of it.

Other entries stay in `dict` as written: the subject (`/Subj`), the formatted form of the
text (`/RC`, which is XML, while `contents` has the plain text) and the date of creation
(`/CreationDate`).

This lists the comments of a file, with who wrote what on which page:

```nim
import std/options
import nimPDFio
import nimPDFio/textstring

func dict(entries: varargs[(string, PdfObject)]): PdfObject =
  toPdf(initPdfDict(@entries))

func name(text: string): PdfObject =
  toPdf(PdfName(text))

proc comment(author, text, date: string): PdfObject =
  dict(
    {
      "Subtype": name("Text"),
      "Rect": toPdf(@[toPdf(20), toPdf(20), toPdf(40), toPdf(40)]),
      "T": toPdf(encodeTextString(author)),
      "Contents": toPdf(encodeTextString(text)),
      "M": toPdf(date),
    }
  )

var w = initPdfWriter()
let tree = w.reserve()
var kids: seq[PdfObject]
for comments in [
  @[comment("Ann", "Please move the legend.", "D:20240315101500Z")],
  @[comment("Zoë", "Scale bar is missing.", "yesterday")],
]:
  kids.add toPdf(
    w.add(
      dict({"Type": name("Page"), "Parent": toPdf(tree), "Annots": toPdf(comments)})
    )
  )
w.put(tree, dict({"Type": name("Pages"), "Kids": toPdf(kids), "Count": toPdf(2)}))
w.finish(w.add(dict({"Type": name("Catalog"), "Pages": toPdf(tree)})))

var r = openPdf(w.take())
let pages = r.readPages
var names = PdfNames()
for i in 0 ..< pages.pageCount:
  for item in r.annotations(pages, names, r.page(pages, i)):
    if item.contents.len > 0:
      var shownDate = item.modified.text
      if item.modified.date.isSome:
        let date = item.modified.date.get
        shownDate = $date.year & "-" & $date.month & "-" & $date.day
      echo "page ", i + 1, ", ", item.author, " (", shownDate, "): ", item.contents
```

It prints:

```text
page 1, Ann (2024-3-15): Please move the legend.
page 2, Zoë (yesterday): Scale bar is missing.
```

`drawList` paints the annotations that have a look of their own over the content of the page,
and `picture` shows them with it:
[the annotations of a page](draw-a-page.md#annotations) says which, and how to leave them out.

To find the link under a point, go through the list from the end, as the last one lies on
top. Pass over those with `afHidden` or `afNoView`, and look in `areas` when there are any,
else in `box`.

## Where an annotation is on the screen

A viewer shows the part of the page inside `cropBox`, turned clockwise by `rotation`, with
units that are `userUnit` points long. `box` and `areas` know nothing of that: they are in
the coordinates of the page, like the drawing list. `page.toPixels(scale)`, of
`nimPDFio/doc/pages`, is the matrix that takes both to the screen, `scale` pixels a point:

| `rotation` | The matrix, with `k = scale * userUnit` and the sides of `cropBox` |
|---|---|
| 0 | `[k, 0, 0, -k, -k * left, k * top]` |
| 90 | `[0, k, k, 0, -k * bottom, -k * left]` |
| 180 | `[-k, 0, 0, k, k * right, -k * bottom]` |
| 270 | `[0, -k, -k, 0, k * top, k * right]` |

Apply it to the corners of a box, and the link lies where
[the picture](draw-a-page.md#the-page-as-a-picture) of `initPictureView(page, scale)` shows
it.

The example makes one page four times, turned by 0, 90, 180 and 270 degrees. Its crop box
is 50 30 to 250 180, its unit is two points long, and its link has the box 70 50 to 130 70.
At one pixel a point the link is 20 units, so 40 pixels, from the left and from the lower
edge of the crop box, 120 pixels wide and 40 high. Turning the page moves that corner:

```nim
import std/options
import nimPDFio
import nimPDFio/geometry

func dict(entries: varargs[(string, PdfObject)]): PdfObject =
  toPdf(initPdfDict(@entries))

func name(text: string): PdfObject =
  toPdf(PdfName(text))

func numbers(values: varargs[int]): PdfObject =
  var items: seq[PdfObject]
  for value in values:
    items.add toPdf(value)
  toPdf(items)

proc turned(by: int): string =
  ## A file with one page, turned by so many degrees, and one link on it.
  var w = initPdfWriter()
  let tree = w.reserve()
  let page = w.add(
    dict(
      {
        "Type": name("Page"),
        "Parent": toPdf(tree),
        "MediaBox": numbers(0, 0, 300, 200),
        "CropBox": numbers(50, 30, 250, 180),
        "Rotate": toPdf(by),
        "UserUnit": toPdf(2),
        "Annots": toPdf(@[dict({"Subtype": name("Link"), "Rect": numbers(70, 50, 130, 70)})]),
      }
    )
  )
  w.put(
    tree,
    dict({"Type": name("Pages"), "Kids": toPdf(@[toPdf(page)]), "Count": toPdf(1)}),
  )
  w.finish(w.add(dict({"Type": name("Catalog"), "Pages": toPdf(tree)})))
  w.take()

# The left, top, right and bottom edge of the link in pixels, worked out by hand.
const Places = {
  0: "40.0 220.0 to 160.0 260.0",
  90: "40.0 40.0 to 80.0 160.0",
  180: "240.0 40.0 to 360.0 80.0",
  270: "220.0 240.0 to 260.0 360.0",
}
for (turn, place) in Places:
  var r = openPdf(turned(turn))
  let pages = r.readPages
  let page = r.page(pages, 0)
  var names = PdfNames()
  let
    onScreen = page.toPixels
    box = r.annotations(pages, names, page)[0].box.get
    a = onScreen.apply(box.left, box.bottom)
    b = onScreen.apply(box.right, box.top)
    found =
      $min(a.x, b.x) & " " & $min(a.y, b.y) & " to " & $max(a.x, b.x) & " " & $max(a.y, b.y)
  echo "turned by ", turn, ": ", found
  doAssert found == place
```

It prints:

```text
turned by 0: 40.0 220.0 to 160.0 260.0
turned by 90: 40.0 40.0 to 80.0 160.0
turned by 180: 240.0 40.0 to 360.0 80.0
turned by 270: 220.0 240.0 to 260.0 360.0
```

The four corners of an area go through the same matrix one by one. For the link under a
click, take the pixel through `onScreen.inverse` and compare it with the boxes as they are.

## What can go wrong

A page without annotations gives an empty list. One that is damaged never loses the others:
its `faults` say what is wrong, and the rest of it is usable.

| Fault | What is done |
|---|---|
| `anBoxWrong` | `box` is none. A box without a width or height is none too, but is no fault: invisible signatures have one. |
| `anKindMissing` | The kind is `akOther`, and `subtype` is empty. |
| `anAreasWrong` | Areas that lack a number are left out. When an area of a link is not in its box, all of them are, and the whole box counts. |
| `anStateWrong` | The file has no picture of it, or none for its state. No other one is taken for it. A popup, a link without a border and a box without an area need none. |
| `anTextWrong` | `contents`, `author`, the text of `modified` or a part of `field` is mended, or left out when the file has something other than a text there. |
| `anColorWrong` | `color` is none: the file has no array of one, three or four numbers from 0 to 1. An empty array means no colour and is no fault. |
| `anNameWrong` | A level of the field is its own ancestor, or there are more than `maxDepth` levels. `field` has those up to there. |

What stands in the list and is no annotation at all is left out. The reader's `notes` then
have `nkAnnotationList`, with the number of the object, or else of the list or the page.

`annotations` raises `PdfLimitError` when one page takes more than `maxTargetBytes`, its
texts and field names included. An
annotation written in the page counts like one behind a reference. By default there is
room for hundreds of thousands of annotations.
