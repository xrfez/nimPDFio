# Draw a plot

Use points measured from the lower left, with y increasing upwards.
The following example clips a trace to a frame, then draws the border
with the original line style.

```nim
import nimPDFio

var c: Content
var frame: PdfPath
frame.rect(0, 0, 200, 80)
c.saved:
  c.transform(1, 0, 0, 1, 48, 600)
  c.saved:
    c.clip(frame)
    c.setStroke(rgb(0, 0.3, 0.7))
    c.setOpacity(fill = 1, stroke = 0.65)
    c.setLine(1.5, capRound, joinRound)
    c.setDash([4.0, 2.0])
    c.polyline([(-5.0, 10.0), (80.0, 90.0), (205.0, 40.0)])
  c.stroke(frame)
var doc = initPdfDocument()
doc.addPage(PageLetter, c)
doc.finish()
let pdf = doc.take()
```

## A page of your own size

A page takes from 0.000001 to 1e12 points per side. `millimetres(width, height)` and
`inches(width, height)` give a `PageSize`, and `mm` and `inch` turn one length into
points for places on the page.
This wide plot strip is 2000 by 900 mm, with a frame 10 mm inside its edge:

```nim
import nimPDFio

var c: Content
var frame: PdfPath
frame.rect(mm(10), mm(10), mm(1980), mm(880))
c.stroke(frame)
c.text(mm(20), mm(30), sfHelvetica, inch(0.5), "Channel 1")
var doc = initPdfDocument()
doc.addPage(millimetres(2000, 900), c)
doc.finish()
let pdf = doc.take()
```

`pdfinfo` shows `Page size: 5669.29 x 2551.18 pts` for it. Acrobat stops at 200 inches
(5,080 mm) a side; `PageSize` says more.

## Starting a file

Use `initPdfDocument` to start a PDF 1.7 file before adding pages.
A title, a creation date and a compression level are optional:

```nim
import std/times
import nimPDFio

var doc = initPdfDocument(title = "Plot", creationDate = now(), compressionLevel = 6)
```

The title is UTF-8 text. Supply a `DateTime` from std/times to record the instant
in UTC (`D:...Z`). The zone is not kept. An unset `DateTime` or a UTC year
outside 0 to 9999 raises `PdfValueError`. Without the date argument the file has
no date, so the same drawing gives the same bytes each time. `compressionLevel`
sets how hard page content is packed, from 0 (as given) through 1 (fastest, the
default) to 9 (slowest, usually the smallest file).

`addPage` also takes a string of PDF content operators, such as
`0 0 m 72 72 l S`, in place of a `Content`. The page has no resources, so the
string can use only operators that need none; text and opacity need a Content.
The string is not checked, so plain text gives a page that viewers cannot draw.

Use `saved` to change graphics state. The block pairs save and restore
even on early exit. This keeps a clip or transform from affecting later
drawings and lets related operations share a style. Blocks nest. A
`PdfValueError` that leaves the block discards its drawing and resources.
After `return`, `break` or any other exception, what was drawn stays.
The target expression runs when the block opens and again when it closes.
A fixed index stays on the same page when `pages` grows. A changing index,
such as `^1` when a page is added, can select a different page. If the target
has no matching open block, cleanup raises `PdfValueError`, leaves that
target untouched, and leaves the original page unfinished. This error takes
precedence over an exception already leaving the block. A copy made inside
the block has the same block open. Ending on the copy succeeds and leaves
the original unfinished.
Finish the block before reading `bytes` or passing the page to `addPage`.

## Paths and painting

Start a `PdfPath` with `moveTo(x, y)` or `rect(x, y, width, height)`.
Use `lineTo(x, y)` for a segment or `curveTo(x1, y1, x2, y2, x, y)`
for a cubic Bézier with two control points. Use `close()` to join
the ends. Another move or rectangle starts a subpath.

Paint the same path as often as needed with `stroke`, `fill` or `fillStroke`.
An empty path paints nothing. As a clip it raises `PdfValueError`.
Fills and clips implicitly close open subpaths. The default `frNonZero`
counts winding direction. Pass `frEvenOdd` to alternate between inside and
outside at each crossing, for example to cut a hole regardless of direction.
A clip intersects the current clip. A transform applies to subsequent
operations, including paths constructed earlier.
`rotate(30, x, y)` is the transform that turns them 30 degrees counterclockwise
around the point (x, y); a negative angle turns clockwise.

For a long open stroke, pass an array or sequence of pairs of floats to
`polyline`. It writes the points directly to the stream in one pass.

## Styles and limits

Use `grey`, `rgb` or `cmyk` with components from 0 to 1 for `setStroke`
and `setFill`. Text uses the fill colour. `stroke`, `polyline` and `line` use
the stroke colour. Both colours are black until you set them. `line` takes its
own width and keeps the dashes, caps and stroke opacity in force. `fillRect`
takes its own colour and leaves the fill colour as it was.

The default stroke is solid, one point wide, with butt caps, mitre joins
and a mitre limit of 10. `setLine` accepts zero for a device hairline.
Use `setDash(lengths, phase)` for alternating dashes and gaps starting
at an offset into the pattern. Use `setDash([])` to return to solid strokes.

Use `setOpacity(fill, stroke)` inside `saved`. Each number ranges from 0
(transparent) to 1 (opaque). An omitted value is 1, so `setOpacity()`
restores full opacity. Fill opacity also applies to text. Each page names
only the pairs it selects, in first-use order. The document shares one
graphics state object per distinct pair after rounding to six places.

Coordinates are finite with magnitude at most 1e12, rounded to six
decimal places. The first four numbers of `transform`, which scale and
turn, are written in full instead: a point 10,000,000 units from the
origin still lands within 0.001 points. Those four numbers accept zero and
nonzero magnitudes from 1e-38 to 1e12. Rectangle dimensions and the
width passed to `line` must be at least 0.000001 points. Invalid numbers,
segments without a starting point and state changes outside `saved` raise
`PdfValueError` and leave the drawing unchanged. The message names the number,
for example `dash length 3`.
