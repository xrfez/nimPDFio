# Take pages out of a file, or change it

`editPdf` opens a file to change it. The changes stay in memory: `wholeFile` gives a new
file, and the bytes that you opened are never touched.

## Pick pages

`selectPages` keeps the pages that you name, in that order, and removes all others. Pages
are counted from 0, so `[2, 0]` is page 3 and then page 1. A program that reads and writes
files passes the bytes in and puts the chunks one behind the other:

```nim fragment
import nimPDFio

var e = editPdf(readFile("map.pdf"))
e.selectPages([2, 0])
var saved = open("map-pages.pdf", fmWrite)
for part in e.wholeFile:
  saved.write part
saved.close()
```

The example makes its file of four pages in memory instead, and touches no file. It prints
`2 pages: Page 3, Page 1`:

```nim
import std/strutils
import nimPDFio

var made = initPdfDocument(title = "Four pages")
for number in 1 .. 4:
  var c: Content
  c.text(72, 700, sfHelvetica, 24, "Page " & $number)
  made.addPage(PageLetter, c)
made.finish()

var e = editPdf(made.take())
e.selectPages([2, 0])
var saved = ""
for part in e.wholeFile:
  saved.add part

var r = openPdf(saved)
let pages = r.readPages
var found: seq[string]
for i in 0 ..< pages.pageCount:
  let drawn = r.decoded(r.page(pages, i).contents[0])
  for number in 1 .. 4:
    if ("Page " & $number) in cast[string](drawn):
      found.add "Page " & $number
echo pages.pageCount, " pages: ", found.join(", ")
```

What comes out:

- Each kept page has the content, size, rotation and resources that it had. What it took
  from the page tree above it now stands in the page.
- A page that you name twice is copied. The copy refers to the same content, images and
  annotations, so it adds little to the file.
- Bookmarks, links and named places stay. Those that led to a removed page lead nowhere.
- Page labels stay too, but they are counted by position in the file. After a change of the
  order a label can stand at another page than before.
- Title, author, layers and attachments stay.

`pageCount(e)` counts the pages as they stand now, and `page(e, i)` gives the object of one.
After `selectPages`, the numbers of the next call count in the new order.

## Split a file

`selectPages` removes the other pages from the opened file, so open it again for each part:

```nim
import nimPDFio

var made = initPdfDocument(title = "Three pages")
for number in 1 .. 3:
  var c: Content
  c.text(72, 700, sfHelvetica, 24, "Page " & $number)
  made.addPage(PageLetter, c)
made.finish()
let original = made.take()

var whole = editPdf(original)
for i in 0 ..< whole.pageCount:
  var e = editPdf(original)
  e.selectPages([i])
  var single = ""
  for part in e.wholeFile:
    single.add part
  echo "page ", i + 1, ": ", single.len, " bytes"
```

Each round copies the bytes of the file and reads its page tree.

## Change an entry

`load` gives a copy of an object, and `put` replaces the object with it. This program
changes the title in the `/Info` dictionary of a file and prints `New title`:

```nim
import nimPDFio

var made = initPdfDocument(title = "Old title")
made.addPage(PageLetter, "")
made.finish()

var e = editPdf(made.take())
let info = e.reader.trailer["Info"].refVal
var entries = e.load(info)
entries.dictVal["Title"] = toPdf("New title")
e.put(info, entries)

var saved = ""
for part in e.wholeFile:
  saved.add part
var r = openPdf(saved)
echo r.documentInfo.title
```

`e.reader` is the file as it was opened, without the changes. In a file from somebody else
`/Info` can be missing or stand in the trailer itself: ask with `getOrDefault`, and check the
`kind` before you use `refVal`. A file without `/Info` ends the program above with an error.
`add` makes a new object. It is written only when something that is written refers to it.

## What saving can lose

`wholeFile` checks the file before it gives the first chunk. When something would be lost
that you did not accept, it raises `PdfLossError`, and nothing was written. `losses` names
the same beforehand:

| `SaveLoss` | What it means |
|---|---|
| `lossSignature` | The file has a digital signature. It is written, but no longer fits the file. |
| `lossUnreadable` | An object that something refers to cannot be read. It becomes null. |
| `lossRemovedStays` | Something other than a page still leads to what a removed page showed: the value of a form field, the structure tree of a tagged file, an article thread. It can be read from the new file. |

Accept what you can live with, such as `e.wholeFile({lossSignature})`. This program removes
the page with a form field. It prints what stays in the file, then saves it all the same:

```nim
import nimPDFio

func dict(entries: varargs[(string, PdfObject)]): PdfObject =
  toPdf(initPdfDict(@entries))

func name(text: string): PdfObject =
  toPdf(PdfName(text))

var w = initPdfWriter()
let tree = w.reserve()
let field = toPdf(
  w.add(
    dict({
      "Type": name("Annot"), "Subtype": name("Widget"), "FT": name("Tx"),
      "T": toPdf("salary"), "V": toPdf("a secret"),
      "Rect": toPdf(@[toPdf(72), toPdf(700), toPdf(272), toPdf(720)]),
    })
  )
)
let box = toPdf(@[toPdf(0), toPdf(0), toPdf(612), toPdf(792)])
let first = w.add(dict({"Type": name("Page"), "Parent": toPdf(tree), "MediaBox": box}))
let second = w.add(
  dict({
    "Type": name("Page"), "Parent": toPdf(tree), "MediaBox": box,
    "Annots": toPdf(@[field]),
  })
)
let kids = toPdf(@[toPdf(first), toPdf(second)])
w.put(tree, dict({"Type": name("Pages"), "Kids": kids, "Count": toPdf(2)}))
let form = dict({"Fields": toPdf(@[field])})
w.finish(
  w.add(dict({"Type": name("Catalog"), "Pages": toPdf(tree), "AcroForm": form}))
)

var e = editPdf(w.take())
e.selectPages([0])
for loss in e.losses(saveWhole):
  echo loss
var saved = ""
for part in e.wholeFile({lossRemovedStays}):
  saved.add part
```

Fonts and images are not named: when a kept page has the same `/Resources` as a removed one,
all of them stay in the file, also those that only the removed page used. Do not rely on
`selectPages` to take something secret out of a file.

## What is refused

| Error | When |
|---|---|
| `PdfValueError` | `selectPages` names no page, or one that is not there: `no page 4 (from 0) among 4 PDF pages`. Or a change leaves the file without a catalog. |
| `PdfUnsupportedError` | The file is protected, with a password or without one. It opens with `editPdf(openPdf(data, password = "..."))`, but `losses` and `wholeFile` refuse it. |
| `PdfLossError` | Saving would lose something, as told above. |
| `PdfSyntaxError`, `PdfLimitError` | As for [reading](../limits.md#the-errors). |

`e.notes` lists the damage that was worked around. An entry of the page tree that is no page,
or that cannot be read, is not counted and not kept.
Files cannot be merged yet, and pages cannot be rotated by a call of their own.
