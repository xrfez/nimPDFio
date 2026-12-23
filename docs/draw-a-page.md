# The lines and areas of a page

`drawList` in `nimPDFio/draw/interpret` runs the operators of a page's content, and of the
form XObjects it draws, and lists what they paint, first things first. The file comes from
`openPdf`:

```nim fragment
var r = openPdf(readFile("map.pdf"))
let drawing = r.drawList(r.page(r.readPages, 0))
```

This example makes its page in memory and prints each line and area:

```nim
import nimPDFio
import nimPDFio/reader
import nimPDFio/doc/pages
import nimPDFio/draw/[interpret, list]

var c: Content
var frame: PdfPath
frame.rect(10, 10, 80, 50)
c.saved:
  c.setFill(rgb(1, 0.9, 0.6))
  c.setLine(2)
  c.fillStroke(frame)
var report = initPdfDocument()
report.addPage(PageSize(width: 100, height: 100), c)
report.finish()

var r = openPdf(report.take())
let drawing = r.drawList(r.page(r.readPages, 0))
let page = drawing.list
for item in page.items:
  let path = PathId(item.data)
  echo item.kind, " in ", page.paints[item.paint].rgb, ", ",
    page.points(path).len, " points"
  if item.kind == dkStroke:
    echo "  ", page.styles[item.style].width, " wide"
for note in drawing.notes:
  echo "missing: ", note.count, " ", note.feature
```

## What the list holds

- Coordinates are in the page's own units, the same as those of `cropBox`. `rotation` and
  `userUnit` of the page are not applied. The crop box is the clip `WholePage`.
- An area is a `dkFill` and a line is a `dkStroke`. An operator that does both, such as `B`,
  gives two items that share one path.
- The width and the dashes of a style are in the units that were in force for the line. `pen`
  is the matrix from those units to the page's, without its translation.
- Equal styles and equal colours are stored once.
- Colours are RGB with 8 bits each. CMYK is converted as the standard says for devices without
  a profile: red is 1 - min(1, cyan + black), and so on for the others.

## Forms

`Do` with a form XObject runs the content of the form in its place, at any depth. The form
starts with the graphics state in force and its own `/Matrix`. Whatever it changes or
leaves open ends with it, and a `Q` in it cannot undo a `q` of the page.

- Names are looked up in the form's `/Resources`. A form without that entry uses those of
  the page.
- `/BBox` is a clip of the list, `ckRect`, as long as its sides are upright on the page.
  When the form is turned or slanted by another angle, `dfClip` tells that the clip is
  missing.
- A form without a usable `/BBox` is drawn without its clip, and one with an unusable
  `/Matrix` or `/Resources` as if it had none. `dfDamage` counts each time it is drawn.
- A form is read and unpacked once for a page, however often it is drawn.

## What it takes

`drawList` unpacks all of the page's own content first, and each form when it is first
drawn. These limits of `PdfLimits` raise `PdfLimitError` when a page passes them:

| Limit | What it bounds |
|---|---|
| `maxContentBytes` | The unpacked content of the page, and of each form as often as it is drawn |
| `maxForms` | How many forms are drawn, each counted as often as it is drawn |
| `maxFormDepth` | How deep forms are nested |
| `maxStateDepth` | How many states are saved at a time, by `q` and by each form that is being drawn |
| `maxPoolLen` | Items, points, styles and other entries of the list, each counted alone |
| `maxResourceValues` | What is read to look up the names in the content |

## What is missing

`notes` says what a page holds that its list lacks, each kind once with a count.

| Note | Counted | What is done |
|---|---|---|
| `dfText` | Each piece of text shown | Left out. |
| `dfImage` | Each one placed | Left out. |
| `dfForm` | Each form that would draw itself, directly or through others | Left out there. |
| `dfShading` | Each one painted | Left out. |
| `dfPattern` | Each path painted with one | The area or line with the pattern is left out. |
| `dfClip` | Each path set as a clip, and each turned or slanted `/BBox` | What follows is drawn whole. |
| `dfGroup` | Each transparency group drawn | Its parts are drawn one by one, like those of any form. |
| `dfLayer` | Each part or form that belongs to a layer | Drawn as if its layer were on. |
| `dfBlendMode`, `dfSoftMask` | Each time one is set | What follows is drawn without it. |
| `dfColourSpace` | Each time one is set that is no device space | One component is read as grey, three as RGB and four as CMYK. Any other number gives black. A tint of 1 is therefore white. |
| `dfDamage` | Each operator | An operator with wrong operands, an unknown one or a `Q` without its `q` is left out. Of too many operands the last ones are used. A path with a coordinate too large for a `float32` is left out whole, and so is one that is never painted, or not before the form that follows it. |
| `dfContent` | Each stream, and each use of a form | A stream of the page that cannot be unpacked is left out. When there is no other, its error is raised. A form that cannot be unpacked is left out. |

Passed over without a note are entries that only guide a device or a printer, such as `ri`,
`i`, overprint and halftones, and the spaces `/DefaultGray`, `/DefaultRGB` and `/DefaultCMYK`
that can stand in for the device's.
