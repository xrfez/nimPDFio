# Write layers that a viewer can switch

Give a layer to the document first. The document answers with a handle, and what a page
draws inside a `layer` block with that handle belongs to the layer. Viewers can let users
switch unlocked layers.

This example writes a map with three layers, opens the file again and prints the list:

```nim
import nimPDFio

var doc = initPdfDocument("Town map")
let
  roads = doc.addLayer("Roads")
  names = doc.addLayer("Road names", visible = false, parent = roads)
  frame = doc.addLayer("Frame", locked = true)

var
  border: PdfPath
  c: Content
border.rect(40, 40, 320, 220)
c.layer(frame):
  c.saved:
    c.setLine(2)
    c.stroke(border)
c.layer(roads):
  c.line(40, 80, 360, 200, width = 6)
  c.line(120, 40, 180, 260, width = 3)
  c.layer(names):
    c.text(190, 120, sfHelvetica, 10, "Station Road")
c.text(40, 24, sfHelvetica, 9, "Always shown: on no layer")
doc.addPage(PageSize(width: 400, height: 300), c)
doc.finish()

var r = openPdf(doc.take())
let map = r.layers
for entry in map.panel:
  let
    found = map[entry.layer]
    indent = if entry.parent >= 0: "  " else: ""
    box = if found.on: "[x] " else: "[ ] "
    lock = if found.locked: " (locked)" else: ""
  echo indent, box, found.name, lock
doAssert map.states == @[true, false, true]
```

It prints:

```text
[x] Roads
  [ ] Road names
[x] Frame (locked)
```

## The list

`addLayer(name, visible, locked, parent)` writes the layer at once.

| Argument | Meaning |
|---|---|
| `name` | The line in the list, in any language. It may be empty, and two layers may have one name. |
| `visible` | Whether the layer shows when the file is opened. `true` unless you say otherwise. |
| `locked` | Whether a viewer should keep its user from switching the layer. |
| `parent` | The layer it stands below in the list. Without one it stands at the top level. |

The list keeps the order of adding, with the children of a layer below it. It can have 64
levels. A layer that no page draws on is listed too.

`parent` only sorts the list. A hidden parent does not hide its children. In the example the
names go away with the roads because their block stands inside the block of the roads.
Drawn outside it, they would show without the roads.

## Drawing on a layer

`c.layer(handle): ...` puts all that the block draws on the layer. Any page can use a
handle, in as many blocks as it likes. In a block within another, a thing shows only while
both layers do. What is drawn outside every block always shows. A [link](write-links.md) works
also while its layer is hidden.

The block marks what is drawn and saves no graphics state. `setFill`, `clip`, `transform`
and the like need a `saved` block as always. In a `saved` block around the layer, a colour
set on the layer stays in force behind it, also while the layer is hidden. Put `saved`
inside the layer, as the frame above does, to keep such changes there.

A `PdfValueError` that leaves the block takes back all that was drawn in it, as with
`saved`. After `return`, `break` or another exception it stays.

Do not call a variable `layer`. It hides the template of that name, and Nim then says of
the block that it "has no type".

A page made of a string of operators, instead of a `Content`, has no layers.

## What viewers do

Viewers differ. One that knows layers opens the page as `visible` says, and may offer a list
for switching unlocked layers. One that does not know layers shows everything. Hiding is no
protection: what a hidden layer holds is in the file, and any program can read it.

[List the layers of a file](list-the-layers.md) tells more of reading them back.

## Errors

These raise `PdfValueError` before anything is written:

- a name that is malformed UTF-8 or holds the control character U+001B
- a parent of another document
- a layer more than 64 levels deep in the list
- a page that draws on a layer of another document, or on a handle that was never set
- a page with a `layer` or `saved` block still open
