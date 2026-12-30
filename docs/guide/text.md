# The text of a page

`import nimPDFio` is enough for everything here but marking a place in a
picture and the last section.

## A file as plain text

`pageTexts` goes through a file page by page and holds one page at a time:

```nim fragment
import nimPDFio

var r = openPdf(readFile("report.pdf"))
for page in r.pageTexts:
  echo page.text
```

The example below makes its file in memory, so it runs as it stands and touches no file. Its
second page prints a heading twice, a little apart, for a bold look:

```nim
import nimPDFio

var first, second: Content
first.text(10, 80, sfHelvetica, 10, "The well was drilled")
first.text(10, 68, sfHelvetica, 10, "in March.")
second.text(10, 80, sfHelvetica, 10, "Results")
second.text(10.3, 80, sfHelvetica, 10, "Results")
var made = initPdfDocument()
made.addPage(PageSize(width: 200, height: 100), first)
made.addPage(PageSize(width: 200, height: 100), second)
made.finish()

var r = openPdf(made.take())
for page in r.pageTexts:
  echo "page ", page.page + 1
  if page.failed.len > 0:
    echo "cannot be read: ", page.failed
  echo page.text
  for note in page.notes:
    echo "(", note.count, " ", note.kind, ")"
```

It prints:

```text
page 1
The well was drilled
in March.
page 2
Results
(7 letters printed twice, given once)
```

- `page.page` counts from 0. It is -1 where the number is not known.
- A reader belongs to [one thread at a time](draw-a-page.md#what-the-list-holds).
- `page.text` is one string in UTF-8. A blank parts words, a line feed the lines, an empty
  line the paragraphs, and a tab the cells that stand beside each other.
- `page.failed` says why a page could not be read. The loop goes on with the next page.
- `page.notes` tells what the text lacks or guesses.
- `page.words` and `page.lines` tell where each word and line stands.

For one page, `r.text(r.page(r.readPages, 0))` gives the same, and raises an error when the
page cannot be read. Take `pageTexts` for many pages: `text` looks through the whole file for
its layers each time.

The text is that of the page as a viewer shows it when it opens the file. Layers that the file
switches off are left out. What could not be read still counts, also in a layer that is
switched off. Stamps, filled form fields and other annotations that show on the screen are
part of it, after the text of the page itself.

A file with a password is opened with `openPdf(data, password = "...")`. See
[files with a password](reading.md#files-with-a-password).

## Where a word stands

`findText` gives every place of a text in the file:

```nim
import nimPDFio

var c: Content
c.text(20, 60, sfHelvetica, 10, "Well BH-12 is dry")
var made = initPdfDocument()
made.addPage(PageSize(width: 200, height: 100), c)
made.finish()

var r = openPdf(made.take())
for hit in r.findText("bh-12"):
  let start = hit.quads[0][0]
  echo "page ", hit.page + 1, ", ", start.x, " to the right, ", start.y, " up"
```

It prints `page 1, 42.22 to the right, 57.5 up`.

- Places are counted from the lower left corner of most pages, in units of 1/72 inch
  unless the page has a `userUnit` of its own.
- `quads` has one item for each line that the place touches. Its four corners follow the
  matched glyphs at the height of their words, from start below to end below, end above and
  start above. For example, `BH` in `BH-12` marks just `BH`. A hit in part of a ligature
  marks the whole glyph. Each character of an `/ActualText` replacement shares the span
  of the covered glyphs that continue from its first glyph on the same line. A
  replacement over no glyphs has no place on the page.
- Capitals and small letters count as the same, and `line` finds `lines` too.
  `FindRules(matchCase: true, wholeWords: true)` is stricter.
- Dashes and quotes of a kind count as the same, so `BH-12` typed on a keyboard finds it set
  with an en dash. A hyphen, an en dash, an em dash and a minus count as `-`. Straight and
  curly quotes count as one another, and a prime as in 5′ or 6″ counts as the quote like it. `FindRules(matchSigns: true)` tells
  them apart.
- A blank stands for any gap, a line end too. A word that a hyphen parts at a line end is
  found with the hyphen and without. An empty text and one of blanks alone find nothing.

A page that cannot be read has no places, and `findText` does not say so. `failed` of
`pageTexts` does. To look for several words, go through `pageTexts` once and call
`page.findText` for each. Each extracted page keeps one span for the text of each code
or `/ActualText` replacement, so it can be searched after the drawing list has been freed.
Each span covers at least one byte counted by `maxTextBytes`.

To mark a place in a picture of the page, take each corner through `page.toPixels(scale)`, a matrix
whose `apply` comes with `import nimPDFio/geometry`. See
[the page as a picture](draw-a-page.md#the-page-as-a-picture) for the picture, and
[where an annotation is on the screen](annotations.md#where-an-annotation-is-on-the-screen)
for the matrix.

## The rows of a table

A file holds a table as letters at places, in any order. This one writes it column by column.
With `toPosition` the lines come from the top of the page down. A tab stands between cells that
are at least one font size apart:

```nim
import std/strutils
import nimPDFio

var c: Content
for i, name in ["Well", "BH-12", "BH-13"]:
  c.text(20, 80 - 12 * float(i), sfHelvetica, 10, name)
for i, depth in ["Depth", "31.5", "28.0"]:
  c.text(90, 80 - 12 * float(i), sfHelvetica, 10, depth)
var made = initPdfDocument()
made.addPage(PageSize(width: 200, height: 100), c)
made.finish()

var r = openPdf(made.take())
let page = r.text(r.page(r.readPages, 0), TextRules(order: toPosition))
for row in page.text.splitLines:
  echo row.split('\t')
```

It prints:

```text
@["Well", "Depth"]
@["BH-12", "31.5"]
@["BH-13", "28.0"]
```

An empty cell leaves no tab behind, so the cells after it move up. `page.lines` has the
place of each cell, to tell its column.

## What can go wrong

| What you see | Why | What to do |
|---|---|---|
| No text, and `failed` is empty | The page is a scan: a picture of letters, not letters. | The library does not recognise letters in pictures. |
| U+FFFD (�) in place of letters, or wrong letters | The file says how a letter looks but not which one it is. Notes: `tnNoText` and `tnGuessed`. | Nothing in the file helps. A viewer copies the same. |
| A word is missing that a viewer shows | Its font cannot be read, letters of it lie too far out for a `float32` (when the font is not in the file, only all of them count), or a part of the page's content cannot be unpacked, the look of a stamp or a form field included. The note `tnSkipped` counts each, also in a layer that is switched off. | Nothing gives the word. The `notes` of `drawList` say more, also of damaged operators and of stamps and form fields without a look, which `tnSkipped` leaves out. See [what is missing](draw-a-page.md#what-is-missing). |
| A word is missing that you know is in the file | It lies off the page, is cut away (`tnUnseen`) or is in a layer that is off. | `TextRules(keepUnseen: true)` for the first two, and [a drawing list](#from-a-drawing-list) for the layers. |
| Text that no viewer shows | It is there but not painted (`tnUnpainted`), as behind a scan whose letters another program recognised. | `unpainted` of a word tells. |
| Two columns run into each other | With `toPosition` each row goes across the page. | Take the default, `toContent`, which keeps the order of the file. |
| Lines in an odd order | The file wrote them so, and does not say in which order to read. | Try `toPosition`. |
| Hebrew or Arabic back to front | Such lines come from left to right, as they are seen (`tnAsSeen`). | Turn them yourself for now. |
| Each letter on a line of its own | The writing is vertical (`tnVertical`). | Join them yourself for now. |

A text that is printed twice in one place, for a shadow or a bold look, comes once:

- A word that differs from the one under it in a letter or a digit is given too, so `16`
  printed over `10` gives both. `TextRules(keepTwice: true)` gives everything twice.
- When a file prints each letter of a word twice before the next letter, the word comes in
  pieces: `ab` comes as `a`, `ab` and `b`.
- An accent that the file sets over a letter by itself stays in the word, before or after
  its letter as in the file.
- Letters set more than 0.2 em into each other come apart. An em is the size of the font.

A file can say what letters read as, with `/ActualText`: for a ligature, or a sign from a font
without a meaning. That text comes in place of all of them, once, and joins the letters beside
it. An empty one takes them away. When they stand on several lines or in several columns, the
text stands with those on the line of the first. A text over no letters, such as over a drawn
initial, has no place among the words and is not given.

A page whose text passes `maxTextBytes` ends the loop with `PdfLimitError`, as other limits
do: see [errors and limits](../limits.md). A `stop` that returns true ends it with
`PdfStoppedError`.

## From a drawing list

A program that already holds the [drawing list](draw-a-page.md) of a page, with layers that
its user switches, makes the text from that. `pageText` takes what shows from `shown`:

```nim
import nimPDFio
import nimPDFio/draw/[interpret, list]

var made = initPdfDocument()
let wells = made.addLayer("Wells")
var c: Content
c.text(10, 80, sfHelvetica, 10, "Map 4")
c.layer(wells):
  c.text(10, 40, sfHelvetica, 10, "BH-12")
made.addPage(PageSize(width: 200, height: 100), c)
made.finish()

var r = openPdf(made.take())
let
  drawing = r.drawList(r.page(r.readPages, 0), r.layers).list
  text = drawing.pageText(drawing.shown([false])) # The only layer is off.
echo text.text
```

It prints `Map 4`. Pass the box of the page as `page` to leave out what lies off it. A list
does not say which page it is of, so `page` of the text is -1. Nor does it hold what could not
be read: look at the `notes` that `drawList` gives beside it, as `tnSkipped` is not set here.
