# Put pictures on a page

Give a picture to the document first. The document writes it at once and answers
with a handle. Any page of that document can draw the handle, as often as it
likes, and the file still holds the picture once.

This example makes a shaded square and a red disc with a soft edge in memory,
and draws the disc on both pages:

```nim
import std/math
import nimPDFio

const Side = 64
var shade, red, disc: string
for y in 0 ..< Side:
  for x in 0 ..< Side:
    shade.add char(4 * x)
    red.add "\xD0\x20\x20"
    let distance = hypot(float(x) - 31.5, float(y) - 31.5)
    disc.add char(int(255 * clamp((32 - distance) / 8, 0, 1)))

var doc = initPdfDocument()
let
  square = doc.addImage(Side, Side, 1, shade)
  dot = doc.addImage(Side, Side, 3, red, alpha = disc)
for page in 1 .. 2:
  var c: Content
  if page == 1:
    c.image(square, 72, 600, 144, 144)
  c.image(dot, 108, 636, 72, 72)
  doc.addPage(PageSize(width: 612, height: 792), c)
doc.finish()
let pdf = doc.take()
```

## JPEG files

`addJpeg` takes the bytes of a JPEG file and stores them unchanged, so the
picture loses nothing and is not packed again. The handle does not carry the
width or the height. Read them with `jpegInfo` of `nimPDFio/images/dct` before
the bytes are given away. This example reads a file of yours, so the tests
compile it and do not run it:

```nim fragment
import nimPDFio
import nimPDFio/images/dct

var doc = initPdfDocument()
var photo = readFile("photo.jpg")
let info = jpegInfo(photo.toOpenArrayByte(0, photo.high))
let handle = doc.addJpeg(move(photo))
```

`info.width` and `info.height` are the pixel size. Grey, colour and CMYK files
work, baseline or progressive. The colours come from the file's headers. An
Adobe mark in a CMYK file means that its values are stored inverted, and the
PDF file says so. A colour profile or a
camera's note on which way is up is stored with the rest but not used.

Only the headers are read. A file cut off or damaged after them is accepted, and
each viewer shows as much of it as it can. PNG files are not read.

## Pixels

`addImage(width, height, channels, pixels)` takes a string with one byte for each
channel of each pixel: 1 channel is grey, 3 are red, green and blue. The top row
comes first, each row from left to right, with nothing between the rows.

The optional `alpha` is a string with one byte for each pixel in the same order,
from 0 (transparent) to 255 (opaque). An empty alpha means opaque. A mask with
bytes is checked: it must have one byte a pixel. Give the colours as they are,
not multiplied by the alpha.

Pixels and alpha are packed at the `compressionLevel` of `initPdfDocument` when
that makes the file smaller.

## Drawing

`c.image(handle, x, y, w, h)` puts the lower left corner at (x, y) and stretches
the picture to `w` by `h` points. To keep its shape, choose `w` and `h` in the
ratio of its pixels. For a JPEG that ratio is `info.width` to `info.height`
from `jpegInfo`, read before `addJpeg`. Inside `saved`, a `transform` turns or
moves it, a `clip` cuts it, and the fill opacity of `setOpacity` fades it.

A handle is a plain value. A page can be drawn on another thread and added to the
document later.

## Memory

A picture is not kept once it is written: `take` hands its bytes out with the rest
of the file. A last use of a local string is moved, not copied. A variable of a
module is not, so pass `move(pixels)`. Call `take` after each large picture so
that the document does not hold several.

## Errors

These raise `PdfValueError` before anything is written:

- bytes that are no JPEG file, or a kind of JPEG that is not supported
- a width or height below 1, or channels other than 1 and 3
- pixels of another length than the size asks for
- a mask with bytes of another length (an empty alpha means opaque)
- a page that draws a handle of another document, or one that was never set

A drawn width or height below 0.000001 points, or a number that is not finite or
is above 1e12 in magnitude, raises it from `image` and leaves the page as it was.
