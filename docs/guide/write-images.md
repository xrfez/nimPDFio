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
  doc.addPage(PageLetter, c)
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
each viewer shows as much of it as it can.

## PNG files

`addPng` takes the bytes of a PNG file: grey, colour or palette, 1 to 16 bits,
with or without transparency, interlaced or not. `pngInfo` of
`nimPDFio/images/png` reads the width and the height from the first 33 bytes:

```nim fragment
import nimPDFio
import nimPDFio/images/png

var doc = initPdfDocument()
var logo = readFile("logo.png")
let info = pngInfo(logo.toOpenArrayByte(0, logo.high))
let handle = doc.addPng(move(logo))
```

A file without transparency that is not interlaced goes in as it is packed. It
loses nothing, 16 bits included, and is not unpacked. So only the length of the
packed data and the header in front of it are checked. When the data is damaged
further on, the file is accepted, and each viewer shows as much of it as it can.

A file with transparency or interlaced rows is unpacked, and damage in it is found.
It is written like the pixels of `addImage`: 16 bits a channel become 8, palette
colours become red, green and blue, and transparency becomes an alpha mask.
Unpacked, it takes one byte for each channel and the alpha of each pixel. A small
file can hold a huge picture, so more than 256 MiB of these bytes are refused.
`maxPixelBytes` sets another limit.

The checksums of the header, the palette and the transparency are checked. These
parts of a file are not read, and nothing says so when a file has them:

- gamma, colour profiles and other notes on what the colours mean
- the resolution: you choose the size on the page
- texts and dates
- the pictures of an animated file (APNG) after the one that every viewer shows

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
ratio of its pixels. For a file that ratio is `info.width` to `info.height`
from `jpegInfo` or `pngInfo`, read before the file is added. Inside `saved`, a
`transform` turns or moves it, a `clip` cuts it, and the fill opacity of
`setOpacity` fades it.

A handle is a plain value. A page can be drawn on another thread and added to the
document later.

## Memory

A picture is not kept once it is written: `take` hands its bytes out with the rest
of the file. A last use of a local string is moved, not copied. A variable of a
module is not, so pass `move(pixels)`. Call `take` after each large picture so
that the document does not hold several.

A JPEG file, or a PNG file that goes in as it is packed, needs memory for its bytes
and the copy in the document. A PNG file that is unpacked needs several times the
memory of its pixels for a moment.

## Errors

A JPEG file of a kind that is not supported, such as one with arithmetic coding, raises
`PdfUnsupportedError` before anything is written, and `feature` names the kind.

These raise `PdfValueError` before anything is written:

- bytes that are no JPEG file
- bytes that are no PNG file, or one that is cut, has a header, palette or chunks
  that do not fit, or is found damaged
- a PNG file that unpacks to more than `maxPixelBytes`
- a width or height below 1, or channels other than 1 and 3
- pixels of another length than the size asks for
- a mask with bytes of another length (an empty alpha means opaque)
- a page that draws a handle of another document, or one that was never set

A drawn width or height below 0.000001 points, or a number that is not finite or
is above 1e12 in magnitude, raises it from `image` and leaves the page as it was.
