# The pictures of a PDF

`import nimPDFio` is enough for everything here but making a
[small picture of a page](#a-small-picture-of-each-page).

## Save every picture

`pageImages` goes through a file page by page and lists the pictures that each page shows.
`imageFile` gives one as the bytes of a picture file, and `$file.kind` is the ending of its
name. This program saves each picture of `report.pdf` once, and goes on when one cannot be
given. It replaces files named `picture1.jpg`, `picture2.png` and so on:

```nim fragment
import nimPDFio

var r = openPdf(readFile("report.pdf"))
var count = 0
for page in r.pageImages:
  if page.failed.len > 0:
    echo "page ", page.page + 1, " cannot be read: ", page.failed
  for image in page.images:
    if not image.repeated:
      try:
        let file = r.imageFile(image)
        inc count
        writeFile("picture" & $count & "." & $file.kind, file.bytes)
      except PdfError as error:
        echo "page ", page.page + 1, ": a picture is left out, ", error.msg
```

A picture that stands on several pages comes on each of them, with `repeated` set after the
first. Within one page it comes once, however often the page paints it.

The example below makes its file in memory, with a photograph on two pages and a drawing
with a see-through half. It prints what it would write. `nimJPEGio`, which comes with
nimPDFio, makes the photograph:

```nim
import nimPDFio
import nimJPEGio

var samples = newSeq[byte](60 * 40 * 3)
for i, sample in samples.mpairs:
  sample = byte(i mod 251)
var jpeg: seq[byte]
doAssert encodeJpeg(samples, 60, 40, jpeg) == jsOk
var photo = ""
for b in jpeg:
  photo.add char(b)

var made = initPdfDocument()
let
  photograph = made.addJpeg(photo)
  drawing = made.addImage(2, 1, 1, "\x00\x80", alpha = "\xFF\x00")
var first, second: Content
first.image(photograph, 10, 40, 60, 40)
first.image(drawing, 10, 10, 40, 20)
second.image(photograph, 10, 10, 60, 40)
made.addPage(PageSize(width: 100, height: 100), first)
made.addPage(PageSize(width: 100, height: 100), second)
made.finish()

var r = openPdf(made.take())
var count = 0
for page in r.pageImages:
  if page.failed.len > 0:
    echo "page ", page.page + 1, " cannot be read: ", page.failed
  for image in page.images:
    if not image.repeated:
      try:
        let file = r.imageFile(image)
        inc count
        echo "picture", count, ".", file.kind, ": ", image.width, " by ", image.height,
          " pixels"
      except PdfError as error:
        echo "page ", page.page + 1, ": a picture is left out, ", error.msg
```

It prints:

```text
picture1.jpg: 60 by 40 pixels
picture2.png: 2 by 1 pixels
```

A JPEG comes as it stands in the file where a viewer then shows what the page shows. Other
pictures become PNG files, see-through parts included. [`imageFile`](../api.md#imagefile)
says which is which.

## Where a picture stands, and how sharp it is

`images` lists the pictures of one page. Each has a `uses` item for every place where the
page paints it. This picture of 300 by 150 pixels is painted 144 points wide and 72 high,
and 72 points are an inch:

```nim
import nimPDFio

var made = initPdfDocument()
let map = made.addImage(300, 150, 1, newString(300 * 150))
var c: Content
c.image(map, 72, 600, 144, 72)
made.addPage(PageLetter, c)
made.finish()

var r = openPdf(made.take())
let found = r.images(r.page(r.readPages, 0))
for image in found.images:
  for use in image.uses:
    let topLeft = use.quad[3]
    echo "top left at ", topLeft.x, ", ", topLeft.y
    echo use.width, " by ", use.height, " points"
    echo image.width.float / (use.width / 72), " by ",
      image.height.float / (use.height / 72), " pixels an inch"
for note in found.notes:
  echo "not listed: ", note.count, " ", note.kind
```

It prints:

```text
top left at 72.0, 672.0
144.0 by 72.0 points
150.0 by 150.0 pixels an inch
```

- Places are counted as [those of a word](text.md#where-a-word-stands) are.
- `quad` holds the corners of the picture itself: bottom left, bottom right, top right and
  top left. They turn and mirror with it, so `quad[3]` is where its first pixel lies.
- `use.width` is the length of the bottom side and `use.height` that of the left one, also
  for a turned picture.
- `use.shown` is false in a layer that the file switches off.
- `image.width` and `image.height` are 0 when the file gives no usable size.

## Pixels to work on

`pixels` gives a picture as bytes, 8 bits a channel: `channels` is 1 for gray and 3 for
red, green and blue. `alpha` is empty, or one byte a pixel from 0, seen through, to 255.
`addImage` takes these as they are, and `toPng` makes a PNG file of them:

```nim
import nimPDFio

var made = initPdfDocument()
let drawing = made.addImage(2, 1, 1, "\x00\x80", alpha = "\xFF\x00")
var c: Content
c.image(drawing, 10, 10, 40, 20)
made.addPage(PageSize(width: 100, height: 100), c)
made.finish()

var r = openPdf(made.take())
for image in r.images(r.page(r.readPages, 0)).images:
  let picture = r.pixels(image)
  echo picture.width, " by ", picture.height, ", channels: ", picture.channels
  for i, a in picture.alpha:
    if a == '\0':
      echo "pixel ", i, " is seen through"
  for fault in picture.faults:
    echo "not exact: ", fault
  let png = picture.toPng
  echo png[1 .. 3]
```

It prints:

```text
2 by 1, channels: 1
pixel 1 is seen through
PNG
```

## A small picture of each page

`thumbnail` paints a page as a viewer shows it, as many pixels wide as you ask, on white
paper. It comes with `import nimPDFio/picture/thumbnail`. Many files name fonts such as
Helvetica and do not hold them: without letters to stand in, their text is left out.
`liberationFonts()` of `nimPDFio/standins` brings letters. Read them once for all pages:

```nim
import nimPDFio
import nimPDFio/picture/thumbnail
import nimPDFio/standins

var c: Content
c.text(20, 60, sfHelvetica, 12, "Well log")
var made = initPdfDocument()
made.addPage(PageSize(width: 200, height: 100), c)
made.finish()

var r = openPdf(made.take())
let
  pages = r.readPages
  fonts = liberationFonts()
for i in 0 ..< pages.pageCount:
  let small = r.thumbnail(r.page(pages, i), 100, fonts)
  echo "page ", i + 1, ": ", small.width, " by ", small.height, ", missing ",
    small.missing
  let png = small.toPng # The bytes of a file such as page1.png.
```

It prints `page 1: 100 by 50, missing 0`. `missing` counts what a viewer shows and the
picture lacks, such as inline pictures and letters that no font gives a shape.

## What can go wrong

| What you see | Why | What to do |
|---|---|---|
| One photograph comes as several strips | The file holds it cut up. | The corners in `uses` tell where each strip goes. |
| A picture that you see is not listed | It stands in the content itself (an inline image) or in a pattern. Notes: `inInline` and `inPattern`; `inSkipped` for content that cannot be unpacked. A picture in the letters of a Type 3 font gets no note. | `thumbnail` does not paint them either, and counts inline pictures and patterns in `missing`. |
| A `.jp2` or `.j2k` file, and `pixels` raises `PdfUnsupportedError` with the feature `JPXDecode` | JPEG 2000 is not decoded here, so its bytes come as they are. The size, colours and mask that the PDF gives beside them are not in the file, and `ifMask` says that a mask is left out. | Open the file with a program that reads JPEG 2000. |
| A black shape where the page shows a colour | A stencil: `isStencil` is true. It says where to paint, and the page chooses the colour. | Its `alpha` is the shape. Paint it in the colour you want. `thumbnail` paints it in that of the page. |
| A rectangle where the page shows a cut-out | Its mask is a second picture that is not read, a stream under `/Mask`. `faults` has `ifMask`. | Nothing here reads it. Soft masks and colour keys are in `alpha`. |
| The colours differ from the page's | CMYK and spot colours become RGB, and a colour profile is not applied, also one that stays behind in a JPEG. | Compare with a viewer that ignores profiles, or manage the colours yourself. |
| The file looks turned, mirrored, whole or bare where the page does not | The file holds the picture as stored. The page places it, may cut part away, and may write text or draw lines over it. | The corners tell the placing. For what the page shows, take a picture of the page. |
| A saved JPEG opens turned on its side | A viewer may follow the Exif data in a JPEG, which a page does not. | Read the picture with `pixels`, which does not turn it, or remove the Exif data. |
| A saved JPEG is cut or gray at the bottom | Its bytes come unchecked, and `faults` stays empty. | Read it with `pixels`: `faults` tells of a cut, and a `PdfError` that no row can be read. A changed byte can go untold. `toPng` saves what is left. `thumbnail` paints what is left and does not raise. |
| The program runs out of memory | Pictures are large when unpacked: 20 million pixels of RGB are 60 MB, and reading one takes up to 170 MB, more with a mask. | Save each and let it go before the next. Do not keep a `seq[Pixels]`. |

`imageFile` and `pixels` raise a `PdfError` for a picture that cannot be given, and the
reader stays usable, so a loop goes on with the next one. A picture too large for the
[limits](../limits.md#the-limits) raises `PdfLimitError`. Making a PNG takes far longer
than reading the pixels. To use several processors, call `pixels` on the thread of the
reader and `toPng` on others: `Pixels` is a plain value.
