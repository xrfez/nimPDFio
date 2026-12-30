# Put links on a page

A link is a rectangle of a page that leads somewhere when it is clicked: to a web address or to
a page of the same document. You note it in the `Content` that draws the page, and `addPage`
writes it along.

This example writes a list of contents with links and the two pages it leads to, opens the file
again and prints where each link leads:

```nim
import std/options
import nimPDFio

const Blue = rgb(0.1, 0.3, 0.7)

proc linkedLine(c: var Content, x, y: float64, words: string, target: LinkTarget) =
  let width = sfHelvetica.textWidth(11, words)
  c.saved:
    c.setFill(Blue)
    c.setStroke(Blue)
    c.text(x, y, sfHelvetica, 11, words)
    c.line(x, y - 2, x + width, y - 2, 0.5)
  c.link(x, y - 4, width, 15, target, words)

var
  doc = initPdfDocument("Atlas")
  contents: Content
contents.linkedLine(72, 760, "The survey office", toWeb("https://example.org/data"))
for sheet in 1 .. 2:
  # These pages come later. The contents are page 0.
  contents.linkedLine(72, float64(760 - 20 * sheet), "Sheet " & $sheet, toPage(sheet))
doc.addPage(PageA4, contents)

for sheet in 1 .. 2:
  var c: Content
  c.text(72, 760, sfHelveticaBold, 16, "Sheet " & $sheet)
  c.linkedLine(72, 40, "Contents", toPage(0))
  doc.addPage(PageA4, c)
doc.finish()

var
  r = openPdf(doc.take())
  names = PdfNames()
let pages = r.readPages
for number in 0 ..< pages.pageCount:
  for item in r.annotations(pages, names, r.page(pages, number)):
    let place =
      if item.target.kind == tgWeb:
        item.target.address
      else:
        "page " & $item.target.page.get
    echo "page ", number, ", ", item.contents, ": ", place
```

It prints:

```text
page 0, The survey office: https://example.org/data
page 0, Sheet 1: page 1
page 0, Sheet 2: page 2
page 1, Contents: page 0
page 2, Contents: page 0
```

## The rectangle

`c.link(x, y, width, height, target, text)` takes the lower left corner and the size, in points
like all that is drawn.

A viewer shows no box around a link, as the file asks for none. At most the mouse pointer changes
over it. So draw yourself what tells the reader that there is a link. The example takes a colour
and an underline. Three lines draw a text with an underline, and the last one adds the link:

```nim fragment
import nimPDFio

var c: Content
let width = sfHelvetica.textWidth(11, "Our data")
c.text(72, 700, sfHelvetica, 11, "Our data")
c.line(72, 698, 72 + width, 698, 0.5)
c.link(72, 696, width, 15, toWeb("https://example.org/data"), "Our data")
```

`text` says what the link is, for a program that reads the page aloud, for example. A viewer may
show it beside the mouse. It is not drawn, and may be left out.

A rectangle may stand out over the edge of the page. A layer or a clip does not bear on a link:
it works also while its layer is hidden. In a report, `r.content.link` puts a link on the open
page.

## To the web

`toWeb(address)` takes an address with its scheme: `https://example.org`, `mailto:ann@example.org`
or `tel:+41440000000`. Whether it exists is not checked.
The address must be valid UTF-8. Overlong forms, surrogates and values above U+10FFFF raise
`PdfValueError`.

The format wants ASCII, so a space and each byte of a character beyond ASCII are written as `%XX`:
`https://example.org/a ü` becomes `https://example.org/a%20%C3%BC`. What is written as `%XX`
already stays, and so does every other character.

## To a page

`toPage(number)` counts the pages from 0 in the order of adding, as the reader does. The page may
come later. `doc.pageCount` is the number of the page that is added next.

The viewer goes to the page and keeps its zoom. To open it at a place, give a `PagePlace`:

```nim fragment
import std/options
import nimPDFio

var c: Content
c.link(72, 700, 90, 14, toPage(3, PagePlace(top: some(400.0))))
c.link(72, 680, 90, 14, toPage(3, PagePlace(view: pvFit)))
```

The first shows page 3 with the height of 400 points at the upper edge of the window, the second
shows the whole page. [`PlaceView`](../api.md#placeview) lists the other ways, and which numbers
each takes.

## Errors

These raise `PdfValueError` at the call, and the `Content` stays as it was:

- a rectangle with a number that is not finite or beyond 1e12, or with a side of less than
  0.000001 points
- an address that is empty, malformed UTF-8, holds a control character, has no scheme
  (`example.org`) or is a `javascript:` one
- a negative page number, or a place whose numbers do not fit its view
- a text that is malformed UTF-8 or holds the control character U+001B

A link inside `rotate` or `transform` raises `PdfUnsupportedError`. Note it before or behind the
`saved` block, in the coordinates of the page.

`addPage` raises `PdfValueError` for a link that lies wholly outside the page. A report refuses
the same link before drawing or moving its next block or opening a table, including when
`newPage` or `finish` writes the open page. The link stays on the open page. Replace `r.content`
with a corrected `Content`, including any drawing you want to keep, then try the call again.

`finish` also raises `PdfValueError` for a link to a page that never came, and names the page
with the link and the number. Add what is missing and call `finish` again.

[The links of a file](annotations.md) tells more of reading them back.
