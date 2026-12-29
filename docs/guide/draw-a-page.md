# The lines, areas, texts and images of a page

`drawList` in `nimPDFio/draw/interpret` runs the operators of a page's content, and of the
form XObjects it draws, and lists what they paint, first things first. The file comes from
`openPdf`:

```nim fragment
import nimPDFio/reader
import nimPDFio/doc/pages
import nimPDFio/draw/interpret

var r = openPdf(readFile("map.pdf"))
let drawing = r.drawList(r.page(r.readPages, 0))
```

This example makes its page in memory and prints each line and area. The `data` of only these
two kinds is a `PathId`. [Images](#images) and [texts](#text) are read in other ways, told
further down:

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
  if item.kind in {dkFill, dkStroke}:
    let path = PathId(item.data)
    echo item.kind, " in ", page.paints[item.paint].rgb, ", ",
      page.points(path).len, " points"
    if item.kind == dkStroke:
      echo "  ", page.styles[item.style].width, " wide"
for note in drawing.notes:
  echo "missing: ", note.count, " ", note.feature
```

## What the list holds

- Coordinates are in the page's own units, the same as those of `cropBox`. A path is placed
  by the matrix in force at the operator that ends it, also when a `cm` or a `Q` changed the
  matrix while it was open. `rotation` and `userUnit` of the page are not applied. The crop
  box is the clip `WholePage`.
- An area is a `dkFill`, a line is a `dkStroke`, text is `dkGlyphs`, and an image XObject
  gives a `dkImage`. An operator that fills and strokes, such as `B`, gives two items
  that share one path.
- The width and the dashes of a style are in the units that were in force for the line. `pen`
  is the matrix from those units to the page's, without its translation.
- Equal styles, colours and visibility rules are stored once.
- A reader belongs to one thread at a time, while a finished list may be read by any number
  of threads at once.
- Colours are RGB with 8 bits each, converted by the [rule of the file](#colours).

## Colours

`rgb` of a `Paint` is what a screen shows of the colour that the file sets for a path or a
text. An image in the same space is converted by the same rule.

- CMYK is shown as common printing inks look on paper, as in Poppler: `0 1 1 0 k` is
  237, 28, 36, and black ink alone, `0 0 0 1 k`, is 35, 31, 32. Only all four inks
  together give 0, 0, 0.
- A spot colour (`Separation`) and a mix of inks (`DeviceN`) go through the function that the
  file gives for them. `CalGray`, `CalRGB` and `Lab` go through their white point and gamma,
  with white shown as the white of the screen, and `Indexed` takes the colour from its
  palette.
- A space with a colour profile (`ICCBased`) counts as grey, RGB or CMYK by its number of
  parts. The profile is not applied, which `dfColourSpace` counts.
- A space that is chosen starts with its first colour: black for most, the full ink for a
  spot colour, the first entry of a palette.
- A space that cannot be used changes nothing: the space and the colour before it stay, and
  the numbers that follow are read in that space. `dfColourSpace` counts it.

## Images

The `data` of a `dkImage` item is the index of its placement in `images`. The placement has
a matrix `m`, which says where the image lies on the page, and the index `image` of its
source in `sources`, which says what the image is. An image drawn many times has many
placements and one source. This makes a page with an image of two pixels, reads it back,
and prints the place, the size and what the data is:

```nim
import std/options
import nimPDFio
import nimPDFio/[geometry, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[interpret, list]
import nimPDFio/images/dct

var report = initPdfDocument()
let twoPixels = report.addImage(2, 1, 3, "\xFF\x00\x00" & "\x00\x00\xFF")
var c: Content
c.image(twoPixels, 10, 20, 80, 40)
report.addPage(PageSize(width: 100, height: 100), c)
report.finish()

var r = openPdf(report.take())
let page = r.drawList(r.page(r.readPages, 0)).list
for item in page.items:
  if item.kind == dkImage:
    let place = page.images[item.data]
    let source = page.sources[place.image]
    echo "top left ", place.m.apply(0, 1), ", bottom right ", place.m.apply(1, 0)
    if source.isStencil and item.paint >= 0:
      echo "a stencil in ", page.paints[item.paint].rgb
    let stream = r.decodedForImage(source.id)
    if stream.imageFilter == some(fkDct):
      let info = jpegInfo(stream.data)
      echo "a JPEG file of ", info.width, " by ", info.height, " pixels"
    elif stream.imageFilter.isSome:
      echo "packed with ", stream.imageFilter.get
    else:
      echo source.width, " by ", source.height, " pixels, ", stream.data.len,
        " bytes of samples"
```

- `m` maps a square with sides of 1 to the page, and the image fills that square. Its top
  row lies at y = 1 and its left column at x = 0. The upper left corner of the pixel in
  column `i` and row `j`, both counted from 0, is `m.apply(i / width, 1 - j / height)`.
- The list holds no data of an image. `decodedForImage` reads it by the `id` of the source.
  For a JPEG, `imageFilter` is `fkDct` and `data` is the JPEG file, still packed. When
  `imageFilter` is none, `data` is plain samples, the top row first. How many bits and
  which colours they are stands in the image's dictionary, `r.load(source.id).streamDict`,
  under `/BitsPerComponent`, `/ColorSpace` and `/Decode`. `resolve` follows a value that
  is a reference.
  [The data of a stream](reading.md#the-data-of-a-stream) lists the other filters.
- A `width` or `height` of 0 means that the dictionary gives no usable one. A JPEG file
  knows its own size, and `jpegInfo` of `nimPDFio/images/dct` reads it. Plain samples do
  not say how wide or high the image is.
- `isStencil` means that the samples are no colours: each says whether its pixel is painted.
  The colour is `paints[item.paint]`. A `paint` of -1 means that the stencil is painted with
  a pattern, which the list does not hold and no note counts. For an image that is no
  stencil `paint` is always -1.
- `alpha` of the item is the opacity for the whole image. The masks of the image itself,
  `/SMask` and `/Mask` in its dictionary, are not in the list, and no note tells of them.
  The `alpha` given to `addImage` is such a mask, an `/SMask`.
  [`picture`](#the-page-as-a-picture) reads and applies that kind, and an array under `/Mask`.
- `isSmooth` means that the file asks for smooth steps between the pixels when the image is
  enlarged.
- An image whose matrix has no inverse, such as one without any width on the page, is left
  out without a note.

## The page as a picture

`picture` in `nimPDFio/picture/picture` paints the list into pixels in memory: areas, lines,
texts, images and [transparency groups](#forms). The images are read first, by `load`, for the view that is to be
painted. This paints a page at two pixels a point:

```nim
import std/options
import nimPDFio
import nimPDFio/reader
import nimPDFio/doc/pages
import nimPDFio/draw/[interpret, list]
import nimPDFio/picture/picture

var report = initPdfDocument()
let twoPixels = report.addImage(2, 1, 3, "\xFF\x00\x00" & "\x00\x00\xFF")
var c: Content
c.image(twoPixels, 10, 20, 80, 40)
report.addPage(PageSize(width: 100, height: 100), c)
report.finish()

var r = openPdf(report.take())
let source = r.page(r.readPages, 0)
let page = r.drawList(source).list
let shown = page.shown([])
let view = initPictureView(source, scale = 2)

var images: PageImages
images.load(r, page, shown, view)
let drawn = page.picture(images, shown, view, maxPixels = 1_000_000)
echo drawn.rgba.len, " bytes, ", drawn.skipped[dkImage], " images missing"
let window = initPictureView(source, 4, some(PictureTile(left: 160, top: 160, width: 80, height: 60)))
let west = initPictureView(source, 4, some(PictureTile(left: 160, top: 160, width: 40, height: 60)))
let east = initPictureView(source, 4, some(PictureTile(left: 200, top: 160, width: 40, height: 60)))
images.load(r, page, shown, window)
discard page.picture(images, shown, west, maxPixels = 1_000_000)
discard page.picture(images, shown, east, maxPixels = 1_000_000)
let obsolete = proc(): bool {.gcsafe, raises: [].} = true
try: discard page.picture(images, shown, view, 1_000_000, stop = obsolete)
except PdfStoppedError: discard
for i in 0 ..< page.sources.len:
  if images.refusal(i) != "":
    echo "left out: ", images.refusal(i)
  elif i in images:
    for fault in images[i].faults:
      echo "not exact: ", fault
```

`initPictureView` shows the page as a viewer does: the part inside `cropBox`, turned by
`rotation`, with units of `userUnit` points, `scale` pixels a point. The width and height are
rounded up to whole pixels. The window on the screen is itself a tile of that picture and may
be smaller than the page. Call `load` once with the window, then paint its tiles from the
same images: not the whole page, and not each tile. Above, `window` is that window and
`west` and `east` are two tiles of it, in pixels of the whole picture. `some` is from
`std/options`.

`thinLines`, the last parameter of `initPictureView` and a field of the view, says how strong
a line less than a pixel wide looks, as most lines of a map do on a small picture of it. A
line of width 0 is always a pixel wide, and the outlines of letters keep to `tlArea`.

- `tlVisible`, the default: fainter the thinner, by the square root of the width, so that a
  quarter of a pixel shows as a half. Fine lines stay in sight and can still be told apart.
- `tlArea`: as strong as the area it covers. The thinnest lines vanish.
- `tlFull`: in full colour, a pixel wide. It suits a drawing of few lines. On a map, towns
  and steep slopes become patches.

Pass `stop` to drop a tile. Drawing the list, finding the images and painting the tile
all check it while visiting soft-mask contents. One stream, font, image or pixel sweep
runs to completion.

- Call `load` for the whole window whenever its view changes. Keep one `PageImages` per page.
  `load` halves an image until 2 to 4 of its cells lie under a pixel.
  Set `maxHeldBytes` to limit the held colour and mask planes (default 256 MiB).
  Images outside the window go in order of least recent use. If the window alone needs more
  room, all visible images are halved further, each by the same number of steps, the fewest
  that fit. If even the smallest copies exceed the limit, those copies are held.
  `images.isCoarser(i)` tells whether a source is held with extra halvings due to the limit.
  A finer or evicted copy is read again. Halving a copy already held needs no file read.
- An image is asked for by the index of its source in `page.sources`. The index means
  nothing in another list: given one, `load` lets go of what does not agree with it, and
  `picture` counts it in `skipped`. Given a reader of another file, `load` lets go of what
  was held and reads it anew. Keep one `PageImages` for each open file, since going to and
  fro between two with one reads everything anew each time. Never paint one file's list
  from a `PageImages` last loaded for another: their lists can name alike what is not alike.
- To paint the window in tiles, call `load` once with that window, then `picture` for
  each tile of it, not for the whole page and not once per tile. A tile is always equal
  to its part of that window.
- Several threads may paint from one list and one `PageImages` at once. `load` changes the
  `PageImages`, so nothing may paint from it meanwhile.
- A pixel is the mean of the part of the image that lies under it. An enlarged image shows
  its pixels as blocks, also when `isSmooth` asks for more.
- Images that touch each other show no line between them. An image is never thinner than a
  pixel. Rows that the file has no data for stay transparent.
- An image shows through its soft mask, the gray image under `/SMask`: not at all where that
  is 0, and whole where it is 255. A colour that the mask hides does not show in the edge
  either. The mask can have another size than the image, and is halved by its own. Rows that
  it has no data for are opaque.
- A colour key, an array under `/Mask`, names the samples that are seen through, such as
  `[1 1 2 2 3 3]` for the colour (1, 2, 3). They are compared as the file holds them, before
  `/Decode` and before the image is halved, and the colour left out does not show in the edge.
- Images of plain samples, JPEG images and those packed as fax data (`CCITTFaxDecode`, Group 3
  and Group 4) or as JBIG2 (`JBIG2Decode`) are read. JPEG 2000 images are refused, and
  `refusal` names the filter.
- Of JBIG2, generic regions, text regions and symbol dictionaries in arithmetic coding are
  read. An image with anything else is refused, and `refusal` names it: Huffman coding,
  refinement, a halftone region or a generic region in MMR.
- Fax and JBIG2 data shows with one bit a pixel and with its own width, `/Columns` or that of
  the JBIG2 page, whatever the dictionary says. A wider row is cut to the image's width, and
  a narrower one is stretched to it, both with the fault `ifSize`. Of data that is cut or
  damaged the rows that can be read are shown, with `ifSamples`.
- JBIG2 data that does not end as it should may have been cut, or its program left the end
  out. Its rows are shown, some may be wrong, and the fault is `ifUncertain`.
- The pages of a scanned book often share their letters, under `/JBIG2Globals`. `load` decodes
  them once for all images that follow one another with the same ones, and the `PageImages`
  keeps them as long as its images leave room under `maxHeldBytes`. A new `PageImages` decodes
  them again. Given the list of the next page of the same file, the old one need not, but
  `maxImageBytes` and `maxTintEvaluations` then hold for all those pages together.
- Images turned by a quarter and mirrored ones are painted. Those at another angle, skewed
  ones and stencils are not yet, and `skipped[dkImage]` counts them, as it does an image that
  was refused or not loaded.
- An image is painted whole and has the fault `ifMask` when its soft mask cannot be used, such
  as one in colour, or its colour key, such as one with too few numbers, and when it has a
  stencil mask, a stream under `/Mask`. A key with numbers too many or with fractions is used
  and has the fault `ifMaskMended`. With `ifMatte` its
  colours are mixed with another one, the `/Matte` of the mask, and are shown so.
- A group is laid over what is behind it as one thing: two areas that overlap in a group at
  half opacity show no darker part where they do.
- In a group that knocks out, each item, each letter and each group replaces what the group
  held there, and lies over what is behind the group alone. A see-through item leaves nothing
  of those before it, and one without any opacity leaves a hole. An image with a soft mask
  does so in all of its rectangle, one with a colour key only where the key hides nothing.
  With `alphaIsShape`, an item takes away only as much as it covers with its own colour.
- All 16 blend modes are painted, for areas, lines, images, groups and texts, where each
  letter blends by itself. Something blends with all that is painted below it, but in an
  isolated group only with what lies in that. Over nothing it shows its own colour. The
  colours are blended as red, green and blue, also where the `/CS` of a group names another
  space, and no note tells of that.
- `picture` without `images` paints the rest of the page and counts all images as skipped.

## Clips

`clip` of an item is the innermost link of a chain in the list's `clips`. The item shows
where all links from there to `WholePage` let it through. An item that lies within a
rectangle names the next link outwards instead.

- `W` and `W*` clip what comes after the path, not what the path itself paints. `evenOdd` of
  the link is their own rule. That of the item is the painting operator's.
- A path that is one upright rectangle on the page is a `ckRect`, whose `box` is the shape.
  A rectangle within another gives one link with what they share. Every other path is a
  `ckPath`, and `data` is its `PathId`, the same as that of the items it paints.
- A clip without area, such as that of a single point, hides everything after it. The items
  stay in the list, with an empty `box`.
- A clip ends with the `Q` or the form around it. One that is set in a hidden layer cuts what
  follows the layer, too.

## Text

Each operator that shows text gives one `dkGlyphs` item. Its `data` is the index of a run in
`runs`, which has a range of `glyphs`, one for each code. `glyphInfo` says once for each code
of a font what it means, how wide it is and which shape it has. This prints the text of a
page with the place of each operator:

```nim
import nimPDFio
import nimPDFio/reader
import nimPDFio/doc/pages
import nimPDFio/draw/[interpret, list]

var c: Content
c.text(10, 60, sfHelvetica, 12, "Depth")
c.text(10, 40, sfHelvetica, 12, "1,250 m")
var report = initPdfDocument()
report.addPage(PageSize(width: 100, height: 100), c)
report.finish()

var r = openPdf(report.take())
let page = r.drawList(r.page(r.readPages, 0)).list
for item in page.items:
  if item.kind == dkGlyphs:
    let run = page.runs[item.data]
    var text = ""
    for i in run.first ..< run.first + run.count:
      text.add page.glyphInfo[page.glyphs[i].info].facts.text.text
    let start = page.glyphs[run.first]
    echo text, " at ", start.x, ", ", start.y, " in ", page.fonts[run.font].name
```

- An operator is not a word or a line: a file can show a word in pieces, or a whole line at
  once with its gaps made by numbers. The items are in the order of the page.
- A file can say what a piece of its text reads as, with `/Span <</ActualText (fi)>> BDC` up
  to `EMC`: for a ligature, a drawn initial or a symbol from a font without a meaning. The runs
  in such a mark have its text in `actual`, the index for `page.actualText(run.actual)`, and
  others have -1. The runs of one mark follow each other and read as that text together. Of
  marks in each other the outermost counts, as the standard has it. The glyphs keep their own
  texts, and what is painted does not change. A text over no letters, such as over a path, is
  in `actuals` and no run refers to it.
- `x` and `y` of a glyph are its pen on the page. A point of the outline, which is in em,
  comes to lie at `m` of the run applied to it, plus the pen. In a `vertical` font the
  glyph's own origin is taken off first: `originX` of the info times `right`, and `originY`
  times the last two numbers of `m`.
- `mode` of the run says what is painted: `paint` and `alpha` of the item fill, and `stroke`,
  `strokeAlpha` and `style` of the item are those of the outline. The pen of that style is
  measured on the page, not in em, so the size of the text does not change it. In mode 2
  `picture` fills and outlines each letter before the next one. When the fill or the outline
  has a pattern, it paints the other one and counts the run in `skipped[dkGlyphs]`. It
  paints modes 5 and 6 as 1 and 2, and nothing is clipped by the letters.
- The item's `box` is around the outlines, with room for their stroke. A code without an
  outline takes its cell there, as wide as the code and from 0.25 em below the line to 1 em
  above it. A text that nothing is painted of, such as one in mode 3 over a scanned page,
  has an empty `box`, so that `pick` passes over it. Go through `items` to search a page.
- `outline` is -1 when the font has no shape that can be read: a font that is not in the
  file, one whose program is damaged or of a newer kind (CFF2), and a Type 3 font. So it is
  for a code of a composite font (`/Type0`) whose glyph the program does not have. The text
  is there all the same. No font of the computer takes the place of a font, but you can
  [hand one over](#fonts-that-the-file-lacks).
- In a composite font `/CIDToGIDMap` says which glyph a code has when the program is
  TrueType, or CFF in an OpenType file. It does not count for a bare CFF program, nor for a
  CFF program that is keyed by CID, whose own table tells the glyph.
- Of a damaged glyph the outline holds what could be read, and `incomplete` is set. For any
  other code without a glyph it is the font's own sign for a missing letter, as in other
  programs, and `substituted` is set. No note counts either.
- The font, its size, the spacings and the mode follow `q` and `Q`. The place of the text
  does not, and a form has one of its own.
- A font is read once for a page, however many names and forms choose it. The entry `/Font`
  of a dictionary that `gs` names is not read, and no note tells of it.

### Words and lines

`text(r, page)` and `pageTexts(r)` join the letters to words and lines, and `findText` finds
a word. See [the text of a page](text.md), also for
[a list that you hold already](text.md#from-a-drawing-list).

### Fonts that the file lacks

For a PDF that names an unembedded font such as Arial, Times New Roman or Courier New,
pass `liberationFonts()` from `nimPDFio/standins` (since 0.3.0) to `drawList`. It supplies
Liberation Sans, Serif and Mono in regular, bold, italic and bold italic. Here they serve Helvetica.

```nim
import nimPDFio
import nimPDFio/draw/[interpret, list]
import nimPDFio/standins

var c: Content
c.text(10, 40, sfHelvetica, 12, "Depth")
var report = initPdfDocument()
report.addPage(PageSize(width: 100, height: 100), c)
report.finish()

var r = openPdf(report.take())
let drawing = r.drawList(r.page(r.readPages, 0), r.layers, liberationFonts())
for font in drawing.list.fonts:
  if font.standIn.len > 0:
    echo font.name, " is drawn with ", font.standIn
  if font.unshaped > 0:
    echo font.name, " has ", font.unshaped, " codes without a letter"
```

To bundle one family, pass `standIns(liberationSans())`, `standIns(liberationSerif())`
or `standIns(liberationMono())`. Include the copyright notices and licence text from
`liberationLicense` when distributing a program that contains the fonts.

You can also supply your own TrueType font:

```nim fragment
import nimPDFio
import nimPDFio/draw/interpret

let fonts = standIns(initStandIn(readFile("DejaVuSans.ttf")))
var r = openPdf(readFile("map.pdf"))
let drawing = r.drawList(r.page(r.readPages, 0), r.layers, fonts)
```

With fonts in several styles, say what each one is, and each missing font gets the nearest:

```nim fragment
import nimPDFio/draw/interpret

let styled = standIns(
  initStandIn(readFile("DejaVuSans.ttf")),
  initStandIn(readFile("DejaVuSans-Bold.ttf"), {fsBold}),
  initStandIn(readFile("DejaVuSerif.ttf"), {fsSerif}),
  initStandIn(readFile("DejaVuSansMono.ttf"), {fsFixed}),
)
```

Read the fonts once and pass them for every page. One `StandIns` may be shared by threads that
each draw from a reader of their own.

Set `ask` to look up fonts by name without regard to case. This program indexes `fonts`
once. It makes a `fonts` folder in its current working directory, even if it is started from
another folder. Put a font there and run the program again. For example, `arial.ttf` serves
Arial and its aliases, including `ArialMT` and `Arial,Bold`.

```nim fragment
import std/[options, os, strutils, tables]
import nimPDFio
import nimPDFio/draw/[interpret, list]

proc asking(paths: Table[string, string]): StandIns =
  result.ask = proc(wish: FontWish): Option[StandIn] =
    var path = paths.getOrDefault(wish.name.toLowerAscii)
    if path.len == 0 and wish.standard.isSome:
      let font = wish.standard.get
      # A PDF that names Arial means Helvetica; its file is called arial.ttf.
      let name = if font in {Helvetica..HelveticaBoldOblique}: "arial" else: ($font).toLowerAscii
      path = paths.getOrDefault(name)
    try:
      if path.len > 0:
        result = some(initStandIn(readFile(path), wish.styles))
    except IOError, PdfError:
      echo "no font for ", wish.name, ": ", getCurrentExceptionMsg()

createDir("fonts")
var paths: Table[string, string]
for _, path in walkDir("fonts"):
  if cmpIgnoreCase(path.splitFile.ext, ".ttf") == 0:
    paths[path.splitFile.name.toLowerAscii] = path
var c: Content
c.text(10, 50, sfHelvetica, 20, "Map")
var doc = initPdfDocument()
doc.addPage(PageSize(width: 100, height: 100), c)
doc.finish()

var r = openPdf(doc.take())
let drawing = r.drawList(r.page(r.readPages, 0), fonts = asking(paths))
for font in drawing.list.fonts:
  if font.standIn.len > 0:
    echo font.name, " is drawn with ", font.standIn
  else:
    echo font.name, " has no letters"
```

- `ask` is called once for each missing font of a page, also when the forms of the page use it,
  and not for one that no text shows. Two fonts of one name are two questions. The next page asks
  again, so keep what you have read when there are many pages.
- `name` of the wish is what the file says, without the mark of a subset, and may be empty. It
  can hold `../`: compare it with the names of the files you have, as above, and build no path
  from it. `standard` is the standard font that the name stands for, `Helvetica` for
  `ArialMT`. The example uses it as a fallback. `styles` are those that a font of the set would be
  picked by.
- What it gives is taken, whatever its style, and letters that it lacks are counted in
  `unshaped`. With none, the font gets the nearest of the set, for `ask` can be set on what
  `standIns` returns. Without a set it stays without letters.
- An error that it raises ends `drawList` and reaches you as it is. No list is left, and the
  reader can be used on. The compiler lets it raise `PdfError` and what derives from it, so
  that `drawList` raises nothing else: catch `IOError` and `OSError` in it, or raise a
  `PdfError` instead.
- The compiler also wants it safe for threads, so it can use no global `string`, `seq` or `ref`.
  Make it in a proc, as above, and it can use what the proc was given.
- It may use the same reader to draw another page with other fonts. A ninth nested call
  to `ask` on the same thread ends `drawList` with a `PdfError`.
- Threads that share one `StandIns` run its `ask` at the same time, so what it uses must not
  change. Do not copy such a `StandIns` to another thread. A closure made in `ask` that uses what
  `ask` captured is counted without regard to other threads, as a copy is: make it in a proc that
  is given the values. The simple way is to make one `StandIns` on each thread.

Whichever way the fonts come:

- The font stands in where the file has no program for a font, or one that cannot be read
  here: damaged, or CFF2. Of a TrueType program that is cut off, the letters that it still
  has are drawn, and the font gives the others. That needs whole tables that lead to the
  letters. In most fonts one of them, `loca`, stands behind the letters in `glyf`, so that
  it is cut off too, and the font gives all letters. A Type 1 or CFF program that ends
  before the last of its glyphs counts as damaged, so the font gives all its letters. Of a
  CFF program that is cut off behind its glyphs, in the subroutines that they share, the
  letters that can still be drawn are drawn, and the font gives the others. It never
  replaces the drawings of a Type 3 font, nor a letter that a sound program just does not
  have.
- The letter is found by the text of the code. A code without a text, with one of several
  characters, or with a character that the font lacks stays without a shape. `unshaped` of
  the font counts such codes, with or without a font handed over.
- The text, its places and its widths are those of the file. A letter that is wider than the
  file says is narrowed to that width, so that it does not run into the next one. In a
  `vertical` font none is.
- `standIn` of a font in the list has the name of the font handed over, `standIn` of a glyph
  info is true for each of its letters, and `dfStandIn` counts the operators. To leave those
  letters out, pass over the glyphs whose info says so.
- A font whose encoding cannot be read has no letters all the same, and `ask`
  is not called for it. With a font handed over, or with `ask`, it is in `fonts` too, with its name, `fpEncoding` in `missing` and no run.
- The shapes are copied into the list, each once. Drawing the list needs no font, and it
  counts them toward `maxPoolLen`.
- A missing font wishes for a style. A standard name or one of its other spellings, such as
  `Arial,Bold`, says which. For any other name, the words Bold, Italic and Oblique in it
  count, with the descriptor's flags for fixed pitch, serif, italic and forced bold and a
  `/FontWeight` of 700 or more. `Boldini` is not bold: the word has to stand on its own.
- It gets the font with most of those styles, then with fewest others, then the one handed
  over first, so some font is always taken. Symbol and ZapfDingbats get the one with most
  of their letters. `standIn` of the font in the list names it.
- One font alone stands in for all, whatever their style. A collection (`.ttc`), and a font
  with CFF outlines, which most `.otf` files are, raise `PdfUnsupportedError`.

## Forms

`Do` with a form XObject runs the content of the form in its place, at any depth. The form
starts with the graphics state in force and its own `/Matrix`. Whatever it changes or
leaves open ends with it, and a `Q` in it cannot undo a `q` of the page.

- Names are looked up in the form's `/Resources`. A form without that entry uses those of
  the content that draws it, looked up again at each drawing. Two callers can therefore
  find two different things under one name. A dictionary that is present but lacks a name
  does not take that name from the caller.
- `/BBox` is a clip of the list: a `ckRect` when its sides are upright on the page, and a
  `ckPath` of its four corners when the form is turned or slanted by another angle.
- A form without a usable `/BBox`, or with one whose corners are too large for a `float32`,
  is drawn without its clip, and one with an unusable `/Matrix` or `/Resources` as if it
  had none. `dfDamage` counts each time it is drawn.
- A form is read and unpacked once for a page, however often it is drawn.
- A soft mask set by `gs` is the innermost link of the operation's clip chain.
  Its alpha or luminosity comes from a range of `partItems`. Its placement uses the
  transform at `gs`. An image with its own soft mask uses that mask instead.
- `picture` keeps the last product of a soft mask and its clip in each part of the tile.
  Marks with the same mask, parent clip and box can reuse it across `q` and `Q`.
  The mask multiplies opacity and counts toward the shape used for knockout when
  `alphaIsShape` is set. The mask form has its own graphics state and visibility marks.
- The luminosity mask's backdrop reaches outside the mask form. The mask's transfer
  is applied after the alpha or luminosity is found.
- A form with `/S /Transparency` under `/Group` is a transparency group: its parts are put
  together first, and the result is laid over the page with one opacity. Its parts stand
  between a `dkGroupBegin` and a `dkGroupEnd`. `alpha`, `clip` and `vis` of the first are
  those of the finished group, and `groups[item.data]` tells how many items lie between and
  whether the group is isolated and whether its parts knock each other out (`knockout`).
  The `dkGroupEnd` always has the rule `Always`: when the `dkGroupBegin` does not show,
  pass over the `inside` items after it and the `dkGroupEnd` too, as `pick` does. The
  clips of its parts start at `WholePage` again. The opacity and the blend mode in force at
  the `Do` are those of the group, and its content starts opaque and in the normal mode.
- A group that is opaque, in the normal mode, not isolated and without `knockout` looks like
  its parts drawn one by one. It gives its parts alone, whose clips go on from the one in
  force. Right inside a group with `knockout` it is listed all the same, as one thing.
- An area and its outline that one operator paints, such as `B`, stand in a group with
  `knockout` when one of them can be seen through or they blend, so that the line hides the
  area under it. The `dkGroupBegin` of such a group has no opacity, clip or blend mode of
  its own: the two items keep theirs. A line without any opacity is left out there. Text
  that is filled and outlined stays one item.
- `alphaIsShape` of an item is the `/AIS` of the page. Only in a group with `knockout` does
  it change anything.
- `blend` of an item is the mode that its colours are mixed in with what lies behind it, as
  `/BM` of the page sets it. `blends` of a group tells whether anything in it has another one
  than `bmNormal`. When it is false, an isolated group looks like one that is not.

## Layers

Pass `drawList` the layers of the file, and `shown` tells which items a choice of them shows.
Read the layers once, for all pages. The `LayerId` in the list's `rules` is an index into
their `list`, and `shown` takes one `bool` for each. This example writes a page with two
layers, one inside the other:

```nim
import nimPDFio/[filewriter, objects, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[interpret, list]

func dict(entries: varargs[(string, PdfObject)]): PdfDict =
  initPdfDict(@entries)

func layer(name: string): PdfObject =
  toPdf(dict({"Type": toPdf(PdfName("OCG")), "Name": toPdf(name)}))

const Drawing = """
0 0 100 100 re S
/OC /Roads BDC
  10 10 m 90 90 l S
  /OC /Names BDC 40 40 20 5 re f EMC
EMC"""

var w = initPdfWriter()
let roads = toPdf(w.add(layer("Roads")))
let names = toPdf(w.add(layer("Names")))
let marks = toPdf(dict({"Roads": roads, "Names": names}))
let box = toPdf(@[toPdf(0), toPdf(0), toPdf(100), toPdf(100)])
let parent = w.reserve()
let page = w.add(
  toPdf(
    dict(
      {
        "Type": toPdf(PdfName("Page")),
        "Parent": toPdf(parent),
        "MediaBox": box,
        "Resources": toPdf(dict({"Properties": marks})),
        "Contents": toPdf(w.add(toPdf(dict(), Drawing))),
      }
    )
  )
)
let kids = toPdf(@[toPdf(page)])
w.put(
  parent,
  toPdf(dict({"Type": toPdf(PdfName("Pages")), "Kids": kids, "Count": toPdf(1)})),
)
let properties = dict({"OCGs": toPdf(@[roads, names]), "D": toPdf(dict())})
w.finish(
  w.add(
    toPdf(
      dict(
        {
          "Type": toPdf(PdfName("Catalog")),
          "Pages": toPdf(parent),
          "OCProperties": toPdf(properties),
        }
      )
    )
  )
)

var r = openPdf(w.take())
let known = r.layers
let drawing = r.drawList(r.page(r.readPages, 0), known)
for states in [known.states, @[true, false], @[false, true]]:
  let shown = drawing.list.shown(states)
  var count = 0
  for item in drawing.list.items:
    if shown[item.vis.int]:
      inc count
  echo states, " shows ", count, " of ", drawing.list.items.len
```

- Marked content (`/OC /Name BDC` up to `EMC`), forms and images can have an `/OC` rule.
  A drawing item shows when its own rule and all enclosing rules allow it. An item with
  no applicable rule has the rule `Always`.
- A mark is independent of `q` and `Q`. It goes on from one stream of the page to the next and
  may stay open at the end. A mark opened in a form ends with the form at the latest, and an
  `EMC` in the form does not end a mark around it.
- [List the layers of a file](list-the-layers.md) tells what an `/OC` entry can say.

## Annotations

What stands on a page beside its content, such as stamps, filled form fields and notes, can
bring a look of its own: a form in its `/AP`. `drawList` paints these looks after the content,
in the order of `/Annots`. The parameter `annotations` says which:

| Value | Painted |
|---|---|
| `auView`, the default | What shows on the screen: all but those with the flag `afHidden` or `afNoView`. |
| `auPrint` | What prints: those with `afPrint` and without `afHidden`. |
| `auNone` | None, so the list has the content of the page alone. |

This makes a page with a line and a stamp, and tells the two apart:

```nim
import nimPDFio
import nimPDFio/draw/[interpret, list]

func dict(entries: varargs[(string, PdfObject)]): PdfDict =
  initPdfDict(@entries)

func numbers(values: varargs[int]): PdfObject =
  var items: seq[PdfObject]
  for value in values:
    items.add toPdf(value)
  toPdf(items)

var w = initPdfWriter()
let tree = w.reserve()
let look = w.add(
  toPdf(
    dict({"Subtype": toPdf(PdfName("Form")), "BBox": numbers(0, 0, 10, 10)}),
    "1 0 0 rg 0 0 10 10 re f",
  )
)
let stamp = dict(
  {
    "Subtype": toPdf(PdfName("Stamp")),
    "Rect": numbers(60, 60, 90, 80),
    "AP": toPdf(dict({"N": toPdf(look)})),
  }
)
let page = w.add(
  toPdf(
    dict(
      {
        "Type": toPdf(PdfName("Page")),
        "Parent": toPdf(tree),
        "MediaBox": numbers(0, 0, 100, 100),
        "Contents": toPdf(w.add(toPdf(dict(), "10 10 m 90 90 l S"))),
        "Annots": toPdf(@[toPdf(stamp)]),
      }
    )
  )
)
let kids = toPdf(@[toPdf(page)])
w.put(
  tree,
  toPdf(dict({"Type": toPdf(PdfName("Pages")), "Kids": kids, "Count": toPdf(1)})),
)
w.finish(w.add(toPdf(dict({"Type": toPdf(PdfName("Catalog")), "Pages": toPdf(tree)}))))

var r = openPdf(w.take())
let source = r.page(r.readPages, 0)
for use in [auView, auPrint]:
  let page = r.drawList(source, annotations = use).list
  for i, item in page.items:
    let part = if i < page.looksBegin: "content" else: "annotation"
    echo use, ": ", part, " in ", item.box
```

The stamp shows on the screen only, as it lacks the flag for printing.

- The items from `looksBegin` on belong to annotations. When none is painted, `looksBegin`
  lies beyond the last item. A search of the page's text finds the words of the looks as well.
- The look is moved and scaled so that its `/BBox`, turned by its `/Matrix`, fills the `/Rect`
  of the annotation, and is cut to it. It begins with the state of a new page, whatever the
  content or the look before has left open.
- Of several looks, as a tick box has, the one that `/AS` names is painted. When it is not
  there no other takes its place, as that could show a ticked box as empty.
- An annotation without a usable look is left out, and `dfAnnotation` counts it. None is made
  up, not even the border of a link. Nothing is counted where nothing should show: a hidden
  annotation, a popup, a box without an area, a link without a border, and a tick box that is
  off and has no look for that.
- `afInvisible` hides only what is `akOther`, a kind that has no value in `AnnotationKind`.
- An `/OC` of the annotation and one of its look are rules like all others, and must both hold.
- A look is painted as the file has it. A highlight that does not ask for a blend mode covers
  its text.

[`annotations`](annotations.md) lists them with their boxes, flags and targets.

## What it takes

`drawList` unpacks all of the page's own content first, and each form when it is first
drawn. Pass `stop` to end it with `PdfStoppedError` and draw again with the same reader.
A page that passes one of these fields of `PdfLimits` raises `PdfLimitError`:
`maxContentBytes`, `maxForms`, `maxFormDepth`, `maxStateDepth`, `maxPoolLen`,
`maxDecodedStreamBytes`, `maxStringBytes`, `maxResourceValues`, `maxColourBytes`,
`maxTintEvaluations`, `maxReferenceHops`, `maxLayerDepth` or, for what its annotations
hold, `maxTargetBytes`.
[Its fields](../api.md#pdflimits) say what each bounds, and
[the limits](../limits.md#the-limits) when to raise it. The fonts of a page count together: a
stream once for each font that names it.

More than 1,024 clips within each other raise `PdfLimitError` as well, where rectangles
directly within each other count as one. So do a mix of more than 32 inks, more than eight spot
colours that each stand for the next, and a spot colour whose function runs more than about
100,000 steps for one tint. An image with such a colour is left out, and `images.refusal(i)`
names the limit.

## What is missing

`notes` says what a page holds that its list lacks or shows otherwise, each kind once with a
count.

| Note | Counted | What is done |
|---|---|---|
| `dfText` | Each operator, once, that shows text of which something is missing | Text without a usable font is left out: no `Tf`, one whose name leads to no font, or a font whose encoding cannot be read. So are the letters that stand too far away for a `float32`, or are too large. A code without a shape stays in the list without one, and is counted unless the mode paints nothing. In modes 4 to 7 the text is listed, but what follows is not clipped to it. |
| `dfStandIn` | Each operator, once, that paints letters of the [font handed over](#fonts-that-the-file-lacks) | They are in the list, but look different from what the author saw. |
| `dfImage` | Each inline image and each image placement with a dimension greater than 2,147,483,647 | Left out. |
| `dfForm` | Each form that would draw itself, directly or through others | Left out there. |
| `dfShading` | Each one painted | Left out. |
| `dfPattern` | Each path or text painted with one | The area or line with the pattern is left out. A text stays, with a `paint` or a `stroke` of -1. |
| `dfGroup` | Each drawing of a form whose `/Group` is damaged, and once such a `/Group` of the page, or one that asks for knockout (`/K true`) | The parts of a page do not knock each other out, as in other programs. A `/Group` without `/S /Transparency` counts as none, and an `/I` or `/K` that is neither true nor false as false. |
| `dfLayer` | Each part, form or image marked with `/OC` that names no layer among those passed | It always shows, or as the marks around it say. |
| `dfBlendMode` | Each time a `/BM` is set that names no known mode, or whose array has something else than a name before the first known one, and each annotation with a `/BM` of its own that is neither `/Normal` nor `/Compatible` | What follows has the normal mode, and so has the annotation as a whole. |
| `dfSoftMask` | Each use of a damaged soft mask or an unknown mask name | A group that cannot be read or a dictionary without a known mask subtype clears the mask. A bad transfer uses the identity. An unknown name leaves the current mask in force. |
| `dfColourSpace` | Each operator, once, that chooses a colour space which cannot be used or is not shown just as the file means it, or that sets a spot colour whose function gives nothing for it | A space that cannot be used leaves space and colour as they were. One with a colour profile is shown without it. One with a part of no use is shown with a usual value in its place. A spot colour without a value is shown as if its function gave zeros. An ink called `/None` should leave no mark, but does. |
| `dfDamage` | Each operator | An operator takes the operands directly before it. With more before those it is carried out, with fewer or one of another kind it is left out, a mark excepted, which still opens; each is counted. Programs that show PDFs differ in both cases. An unknown operator or a `Q` or `EMC` without its beginning is left out. An `/ActualText` that is no string is left out, and one that cannot be read whole has U+FFFD for what is damaged; each mark with it is counted. A path with a coordinate too large for a `float32` is left out whole, and so is one that is never painted, or not before the form that follows it. The clip such a path was to set is left out with it. A `W` or `W*` without any path sets no clip. Text shown outside `BT` and `ET` is listed, and so is text after a `BT` within another, or without an `ET`. A `Tr` other than 0 to 7 changes nothing. What is neither a string nor a number in the array of a `TJ` is passed over alone. A wrong digit in a hex string counts as 0, and half a code at the end of a string as a code. A stroke of text that is too wide is left out alone. |
| `dfContent` | Each stream, each use of a form, and each look of an annotation | A stream of the page that cannot be unpacked is left out. When there is no other, its error is raised. A form that cannot be unpacked is left out, and so is such a look of an annotation, which `dfAnnotation` counts as well. |
| `dfAnnotation` | Each [annotation](#annotations), once, that should show and cannot be painted as the file has it, each entry of `/Annots` that is none, and once an `/Annots` that is no list | Without a place, a look for its state or a look that can be unpacked, it is left out. When only an entry of its look is unusable, such as `/Matrix` or `/Resources`, the rest is painted. A note (`akText`) and one with `afNoRotate` should stay upright on a turned page, and turn with it here. A form field is painted with the look it has, also when the file says that looks may be out of date (`/NeedAppearances true`). |

Passed over without a note are entries that only guide a device or a printer, such as `ri`,
`i`, overprint and halftones. `/DefaultGray`, `/DefaultRGB` and `/DefaultCMYK` are not read:
`g`, `rg`, `k` and the device spaces are drawn as the device's colours, also in a file that
redefines them, and no note tells of it.
