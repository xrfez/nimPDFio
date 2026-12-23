# The lines and areas of a page

`drawList` in `nimPDFio/draw/interpret` runs the operators of a page's content and lists what
they paint, first things first. The file comes from `openPdf`:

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

## What it takes

`drawList` unpacks all of the page's content first. These limits of `PdfLimits` raise
`PdfLimitError` when a page passes them:

| Limit | What it bounds |
|---|---|
| `maxContentBytes` | The unpacked content of the page |
| `maxStateDepth` | How many `q` are open at a time |
| `maxPoolLen` | Items, points, styles and other entries of the list, each counted alone |
| `maxResourceValues` | What is read to look up the names in the content |

## What is missing

`notes` says what a page holds that its list lacks, each kind once with a count.

| Note | Counted | What is done |
|---|---|---|
| `dfText` | Each piece of text shown | Left out. |
| `dfImage`, `dfForm` | Each one placed | Left out. |
| `dfShading` | Each one painted | Left out. |
| `dfPattern` | Each path painted with one | The area or line with the pattern is left out. |
| `dfClip` | Each path set as a clip | What follows is drawn whole. |
| `dfLayer` | Each part that belongs to a layer | Drawn as if its layer were on. |
| `dfBlendMode`, `dfSoftMask` | Each time one is set | What follows is drawn without it. |
| `dfColourSpace` | Each time one is set that is no device space | One component is read as grey, three as RGB and four as CMYK. Any other number gives black. A tint of 1 is therefore white. |
| `dfDamage` | Each operator | An operator with wrong operands, an unknown one or a `Q` without its `q` is left out. Of too many operands the last ones are used. A path with a coordinate too large for a `float32` is left out whole, and so is one that is never painted. |
| `dfContent` | Each stream | A stream of the page that cannot be unpacked is left out. When there is no other, its error is raised. |

Passed over without a note are entries that only guide a device or a printer, such as `ri`,
`i`, overprint and halftones, and the spaces `/DefaultGray`, `/DefaultRGB` and `/DefaultCMYK`
that can stand in for the device's.
