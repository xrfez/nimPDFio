# Take pages out of a file, or change it

`editPdf` opens a file to change it. The changes stay in memory: `wholeFile` gives a new
file, and the bytes that you opened are never touched.

## Pick pages

`selectPages` keeps the pages that you name, in that order, and removes all others. Pages
are counted from 0, so `[2, 0]` is page 3 and then page 1. This is no way to take something
secret out of a file: see [What stays of a removed page](#what-stays-of-a-removed-page).
A program that reads and writes files passes the bytes in and puts the chunks one behind the
other:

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
- A bookmark that led to a removed page is taken out, unless one below it stays. See
  [Bookmarks of removed pages](#bookmarks-of-removed-pages).
- Links and named places stay. Those that led to a removed page lead nowhere.
- Each page keeps its label, such as iv or A-3, and a copy has the same one. In a file
  without labels the pages count from 1 again.
- Title, author, layers and attachments stay.

`pageCount(e)` counts the pages as they stand now, and `page(e, i)` gives the object of one.
After `selectPages`, the numbers of the next call count in the new order.

## Bookmarks of removed pages

A bookmark goes with its page. A chapter whose page goes while a section below it stays is
kept as a heading that leads nowhere. `selectPages` returns how many bookmarks that was,
which you can also ignore. This program makes a chapter with two sections, keeps the page of
the second one, and prints `1 removed, 1 leads nowhere: Chapter, Section 2`:

```nim
import std/[sequtils, strutils]
import nimPDFio

var made = initPdfDocument(title = "Three pages")
for number in 1 .. 3:
  made.addPage(PageLetter, "")
made.finish()
var e = editPdf(made.take())

proc bookmark(title: string, page: int, above: PdfRef): PdfDict =
  let place = @[toPdf(e.page(page)), toPdf(PdfName("Fit"))]
  initPdfDict(@{"Title": toPdf(title), "Parent": toPdf(above), "Dest": toPdf(place)})

# Each names the ones around it, so all four get their numbers first.
let ids = newSeqWith(4, toPdf(e.add(toPdf())))
var chapter = bookmark("Chapter", 0, ids[0].refVal)
chapter["First"] = ids[2]
chapter["Last"] = ids[3]
var first = bookmark("Section 1", 1, ids[1].refVal)
first["Next"] = ids[3]
var second = bookmark("Section 2", 2, ids[1].refVal)
second["Prev"] = ids[2]
let list = initPdfDict(@{"First": ids[1], "Last": ids[1]})
for i, dict in [list, chapter, first, second]:
  e.put(ids[i].refVal, toPdf(dict))
let root = e.reader.trailer["Root"].refVal
var catalog = e.load(root)
catalog.dictVal["Outlines"] = ids[0]
e.put(root, catalog)

let lost = e.selectPages([2])
var saved = ""
for part in e.wholeFile:
  saved.add part
var r = openPdf(saved)
let titles = r.bookmarks(r.readPages).mapIt(it.title)
echo lost.removed, " removed, ", lost.leadNowhere, " leads nowhere: ", titles.join(", ")
```

All other bookmarks keep their title, colour and place in the list, and lead to the page
they led to, or to its first copy. That holds also for one that names its page by a number,
which counts from another start in the new file. A bookmark without a target, or to a web
address, another file or a page that was missing before, stays too.
What `bookmarks` cannot follow in a damaged list is left as it is, and `e.notes` tells of
it: see [What can go wrong](bookmarks.md#what-can-go-wrong).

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

## Turn pages

`turnPages` turns the pages that you name by a quarter or a half, on top of how a viewer
shows them: `turnRight` is 90 degrees clockwise, `turnLeft` 90 degrees the other way, and
`turnOver` 180. An angle in the file that is no multiple of 90 is wrong and does not count,
though some viewers round it. To name all pages, use `toSeq(0 ..< e.pageCount)` of `std/sequtils`. This
program turns the second of two pages and prints `0 90`:

```nim
import nimPDFio

var made = initPdfDocument(title = "Two pages")
for number in 1 .. 2:
  var c: Content
  c.text(72, 700, sfHelvetica, 24, "Page " & $number)
  made.addPage(PageLetter, c)
made.finish()

var e = editPdf(made.take())
e.turnPages([1], turnRight)

var saved = ""
for part in e.wholeFile:
  saved.add part
var r = openPdf(saved)
let pages = r.readPages
echo r.page(pages, 0).rotation, " ", r.page(pages, 1).rotation
```

Only the `/Rotate` entry of a named page is written: its content, boxes and annotations stay,
so a stamp turns with its page.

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

Accept what you can live with, such as `e.wholeFile({lossSignature})`.

## What stays of a removed page

`selectPages` picks pages. It does not clean a file, and it is no way to take something
secret out of one. Only the removed pages and what nothing else leads to are left out. What
a removed page showed can stay in the saved file, where a PDF tool or a text editor finds it:
the value of a form field, text in the structure tree of a tagged file, the title of a
bookmark that is kept as a heading, an attachment or the metadata of the whole document, and fonts, images and forms in
`/Resources` that a kept page has too. `losses` names none of it: an empty set means that
saving loses nothing, not that nothing of the removed pages is left.
To pass on only what the kept pages show, use a program made for redaction, or make a new
file from pictures of the pages.

## What is refused

| Error | When |
|---|---|
| `PdfValueError` | `selectPages` or `turnPages` names no page, or one that is not there: `no page 4 (from 0) among 4 PDF pages`. Or a change leaves the file without a catalog. |
| `PdfUnsupportedError` | The file is protected, with a password or without one. It opens with `editPdf(openPdf(data, password = "..."))`, but `losses` and `wholeFile` refuse it. Or `selectPages` would have to change a catalog that is written in the trailer, for the pages, their labels or the bookmarks: a rare fault of the program that made the file. |
| `PdfLossError` | Saving would lose something, as told above. |
| `PdfSyntaxError`, `PdfLimitError` | As for [reading](../limits.md#the-errors). |

`e.notes` lists the damage that was worked around. An entry of the page tree that is no page,
or that cannot be read, is not counted and not kept. In a file where an object
cannot be read, is missing or only refers to another, a page that does not say it is one is
written with `/Type /Page`,
so it stays a page even when its content cannot be read.
Files cannot be merged yet.
