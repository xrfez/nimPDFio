# What it refuses, and what its errors mean

## What it refuses

### Build the library

| Compiler message | What helps |
|---|---|
| `nimPDFio builds with C or C++, not JavaScript.` or `nimPDFio needs --mm:orc, --mm:arc, or --mm:atomicArc.` | Use `nim c` or `nim cpp` with `--mm:orc`, `--mm:arc`, or `--mm:atomicArc`. |
| `nimPDFio needs a 64-bit target.` | Build for a 64-bit target, such as `--cpu:amd64` or `--cpu:arm64`. |

`import nimPDFio` and each part that the README or the [guide](index.md) names say so before
anything else. A part that they do not name may stop at another compiler error first.

### Read a file

Each of these messages starts with `unsupported PDF feature: ` and comes with a
`PdfUnsupportedError`, whose `feature` is the name. For a protection that is not known the
message starts with `unsupported PDF encryption: ` instead.

| The message names | The file has | What helps |
|---|---|---|
| `encryption` | A protected file whose tables are lost and whose last trailer does not lead to its `/Encrypt` dictionary, or an older lock that an update dropped | For a lost trailer, an older copy of the file: `qpdf` and Poppler do not open one either. After a dropped lock the older texts stay unreadable in the output of `qpdf --decrypt` as well. |
| `/Filter /Adobe.PubSec`, for example | Protection by certificates, or another kind that is not known | A program that holds the certificate can remove it. `qpdf --decrypt` refuses such a file. |
| `cross-reference stream` or `object stream` | Compressed objects, and no sound table that says where they are. One that is only not where the file says [is found](guide/reading.md#files-with-packed-objects). | Another program may mend it, such as `mutool clean in.pdf out.pdf`. |
| `LZWDecode` or `LZW` | A cross-reference stream packed with LZW. Every other stream packed so is read. | Another program may repack it, such as `qpdf in.pdf out.pdf`. |
| such as `FooDecode` or `predictor 7` | A filter or predictor that this library does not know | Leave the stream out if possible, or repack it. |
| `JBIG2Decode: halftone region`, for example | A JBIG2 image with a part that is not decoded. The picture lacks it, and `images.refusal(i)` has the message. | Another program may repack the image. |
| `/F` | Data in another file | That file is never opened. |
| `DCTDecode`, for example | A filter for pictures | If it is the last filter, `decodedForImage` leaves the data packed. `picture` shows JPEG, fax and JBIG2 images, and `pixels` reads them. `imageFile` gives JPEG 2000 data, `JPXDecode`, as a file of its own. See the [filter table](guide/reading.md#the-data-of-a-stream). |

Not every such part ends the call. A page with one content stream with an unknown filter beside one
that can be read is drawn from the other, and the `notes` of the drawing count the first.
`documentInfo` leaves out an XMP packet with an unknown filter, with the note `nkPacketUnread`.

A font file that you hand to `initStandIn`, to [stand in for a font](guide/draw-a-page.md#fonts-that-the-file-lacks)
that the PDF lacks, can be refused too. These messages start with `unsupported font feature: `:

| The message names | You gave | What helps |
|---|---|---|
| `a font collection as a stand-in` | A `.ttc` file, which holds several fonts | A `.ttf` file with one of them. |
| `a stand-in font without TrueType outlines` | An `.otf` font with CFF outlines, for example | A version of the font with TrueType outlines. |
| `a stand-in font without a readable Unicode table` | A font of symbols, for example | A font of letters. |
| `wOFF` or `wOF2` | A WOFF font | Unpack it to a `.ttf` file with another program. |

`an empty font file at byte 0` is a `PdfSyntaxError`: the string that you passed is empty.

Texts in objects are bytes as the file stores them, often not UTF-8:
`decodeTextString` of `nimPDFio/textstring` turns them into text.

### Write a file

The messages about texts and fonts come with a `PdfUnsupportedError`, and so does a JPEG of a
kind that is not supported and a link inside `transform` or `rotate`. Other faults of pictures
and links come with a `PdfValueError`. What a report says of text, columns and pictures that do
not fit stands in [its guide](guide/write-a-report.md#when-something-does-not-fit).

| The message names | You gave | What helps |
|---|---|---|
| `text from right to left` | Hebrew or Arabic text with a `FontFace` | Put it on the page as a picture that another program made. |
| `text whose letters join or change places` | Devanagari text with a `FontFace`, for example | The same. |
| `an OpenType font with CFF outlines` | An `.otf` font with CFF outlines | A TrueType file (`.ttf`) of the font. |
| `wOFF` | A WOFF font | Unpack it to a `.ttf` file with another program. |
| `JPEG: arithmetic coding is not supported` | A JPEG with arithmetic coding | Save it again without arithmetic coding. |
| `a link inside transform or rotate` | A link in a `saved` block behind `transform` or `rotate` | Note it outside that block, in the coordinates of the page. |
| `PDF link address without a scheme: write https:// before it` | An address such as `example.org` | Write `https://example.org`. |
| `PDF link on page 1 leads to page 9, but the document has 3 pages (counted from 0)` | A link to a page that was not added before `finish` | Add the page and call `finish` again, or correct the number. |
| `PDF image channels neither 1 (grey) nor 3 (RGB): 4` | Pixels in CMYK, or with the alpha among the colours | Convert them to RGB. Alpha is a parameter of its own. |

## The errors

All of them derive from `PdfError`. For a file from somebody else, put `except PdfError` around
the whole reading.

| Error | What happened | Whose fault | What to do |
|---|---|---|---|
| `PdfSyntaxError` | The bytes are no PDF, or the data you asked for is too damaged to use. `no PDF header in the first 1024 bytes at byte 0`. Empty input: `no PDF header in the first 1024 bytes: the input is empty at byte 0`. A file's name: `no PDF header in the first 1024 bytes: openPdf takes a file's bytes, as from readFile(path), not its name at byte 0`. An HTML page: `no PDF header in the first 1024 bytes: this is an HTML page at byte 0`. A ZIP archive: `no PDF header in the first 1024 bytes: this is a ZIP archive at byte 0`. A PNG image: `no PDF header in the first 1024 bytes: this is a PNG image at byte 0`. | The file. Or the program, when it passed a path or a web page. | Look for `%PDF-` in the first bytes. When `offset` gives a location, it counts bytes from 0 in the input. `-1` means no byte location, as in `composite font without a usable /Encoding`. |
| `PdfLimitError` | Something is larger or nested deeper than allowed. `PDF limit exceeded: maxPages` | A limit. The file is unusually large, or made to exhaust the reader. | `limit` is the name. [The table below](#the-limits) says which names can be raised. Raise one for a file you trust; else refuse the file. |
| `PdfStoppedError` | `stop` returned true during `drawList`, `load` of page images, `picture`, `thumbnail`, `pageText`, `text`, `pageTexts` or `findText`. Unpacking one stream, font or image, and one sweep over the pixels, run to their end. | The caller ended the work. | Use the same reader, drawing list and loaded images to try again. |
| `PdfUnsupportedError` | The file or font uses an unsupported feature. Examples are `unsupported PDF feature: encryption` and `unsupported font feature: GBK-EUC-H`, a predefined font encoding. | Nobody's. The file may be sound. | `feature` is the name to show to a user. The tables above say what helps with the common ones. |
| `PdfValueError` | A value cannot be written, or a call does not fit the drawing. `PDF red component outside 0.0..1.0: 255.0` | The program, or the text, font, picture or object it passed. | Correct the value that the message names; for an object out of a file, ask its `kind` first. |

- `PdfEncodingError` is a `PdfValueError` for a character that the font lacks, which is in `rune`.
- `PdfPasswordError` comes when a password does not open a protected file, or none was given
  and the empty one does not. It comes with `the PDF file needs a password` or `the password
  does not open the PDF file`.
- `PdfLossError` comes when saving a changed file would lose something that was not accepted,
  such as a signature or an object that cannot be read. Nothing was written. `losses` names
  it. See
  [what saving can lose](guide/change-a-file.md#what-saving-can-lose).
- A page number that does not exist raises plain `PdfError`: `no page 1 (from 0) among 1 PDF pages`.
  From `selectPages`, `turnPages` and `page` of a `PdfEdit` it is a `PdfValueError` with the same words.
- `dict["Title"]` raises Nim's `KeyError` for a missing key: `missing PDF dictionary key: Title`.
  It is no `PdfError`. Use `getOrDefault`, which gives null, or ask with `"Title" in dict`.
- Reading `dictVal` of an object that is no dictionary raises a `FieldDefect`: ask for `kind` first.
  `addPage` after `finish` raises an `AssertionDefect`. `except PdfError` catches neither.

```nim
import nimPDFio

proc describe(data: string): string =
  try:
    var r = openPdf(data)
    result = $r.readPages.pageCount & " pages"
    for note in r.notes:
      result.add "\n  object " & $note.num & ": " & $note.what
  except PdfUnsupportedError as e:
    result = "sound perhaps, but it needs " & e.feature
  except PdfLimitError as e:
    result = "larger than allowed: " & e.limit
  except PdfError as e:
    result = "no usable PDF: " & e.msg

echo describe("<html>Not found</html>")
```

## Notes

A note is not an error. It says that the file has a fault, that the reader worked around it, and
that what you got may therefore lack something. `$note.what` is a sentence for a user, and
`note.num` is the number of the object, or 0 for the file as a whole.

`r.notes` grows while you read, since objects are read when you ask for them. Look at it last.
A drawing has `notes` of its own. Tables tell what was done about each kind:
[objects and streams](guide/reading.md#faults-that-are-worked-around),
[catalog and pages](guide/pages.md#faults-that-are-worked-around),
[layers](guide/list-the-layers.md#limits-and-faults),
[map positions](guide/map-position.md#faults-that-are-worked-around),
[drawings](guide/draw-a-page.md#what-is-missing).

## The limits

`PdfLimits` bounds single steps of the work, not all memory or time.
[Its fields](api.md#pdflimits) say what each counts and what it is by default, which is meant for files from strangers.
For a file you trust, raise just the field it exceeds. For example,
`openPdf(data, PdfLimits(maxPages: 2_000_000))` raises the page limit. Sizes are in bytes.

A name that is a field of `PdfLimits` can be raised there, unless its row names a ceiling.
Any other is fixed, or a parameter of the call that takes it.

| Field | Raise it for |
|---|---|
| `maxDepth` | Data of a signature, and the levels in the name of a form field. Arrays, dictionaries and those levels go 64 deep at most, however high it is set. |
| `maxNameBytes` | Names longer than the standard allows |
| `maxStringBytes` | A file that keeps large data in strings |
| `maxNumberBytes` | Numbers written with hundreds of digits |
| `maxDictEntries` | A dictionary that lists millions of names |
| `maxObjects` | Files with more objects. 2,147,483,647 is the highest number, however high it is set. |
| `maxPrevHops` | A file saved many hundred times |
| `maxReferenceHops` | Hardly ever: a long chain is a fault |
| `maxFilters` | Hardly ever: files use one or two |
| `maxDecodedStreamBytes` | Large pictures, long page content or large indexes |
| `maxPredictorRowBytes` | Very wide pictures |
| `maxObjectStreamObjects` | Files that pack more objects into one stream |
| `maxPages` | Files with more pages |
| `maxPageTreeDepth` | Files whose tree is a long chain |
| `maxMapBytes` | A map with a huge outline or many control points |
| `maxContentBytes` | Dense maps and drawings |
| `maxForms` | A page that repeats a symbol a million times |
| `maxFormDepth` | Drawings nested by a program |
| `maxStateDepth` | A page that saves its drawing state and never restores it |
| `maxResourceValues` | Pages with very many forms or layers |
| `maxColourBytes` | Pages with very many spot colours or large palettes, for paths and text as for images |
| `maxTintEvaluations` | Photographs of very many pixels in a mix of inks, or spot colours with very long functions. At the default a hostile page can keep the functions of its content busy for about 155 s, and those of its images for as long once more. A lower value shortens both. `stop` ends `drawList` within them, but `load` asks it only between images, and one image can take the whole time. A picture lacks an image past the limit, and its `images.refusal(i)` says `PDF limit exceeded: maxTintEvaluations`. |
| `maxImageBytes` | Pages with very many or very large images. `readImage` adds them up in the `ImageCount` it is given: six images of 100 bytes pass a limit of 350 on one count, and none does with a count started for each page. `pixels` and `imageFile` start one for each call, so it bounds a single image there, and not one that `imageFile` gives as it stands in the file. A soft mask of 20 bytes under three such images adds 60, a colour key nothing. A JBIG2 image also counts a byte for every 8 pixels that were decoded for it or put on its text regions: a scan that is one region counts about twice its unpacked size. A picture lacks an image past the limit: `images.refusal(i)` of its `PageImages`, with `i` the index of its source, then says `PDF limit exceeded: maxImageBytes`. |
| `maxPoolLen` | Dense maps |
| `maxLayers` | Files with more layers |
| `maxLayerDepth` | Deeply nested panels |
| `maxLayerTextBytes` | Files with very many or long layer names |
| `maxLayerSearch` | Files with more to search for layers that no list names |
| `maxTargetBytes` | Files with very large named places. `annotations` starts the count anew for each page, but for the named places. `drawList` counts the annotations of its page, and `selectPages` the page labels, and the bookmarks with their targets. |
| `maxPageLabelBytes` | Page labels longer than 1,024 bytes. No error names this field: a page with a longer label has its plain number in `r.pageLabels(pages)`, with the note `nkPageLabelLong`. |
| `maxGlyphs` | A Type 1 font with more glyphs. A TrueType or OpenType font cannot have more. |
| `maxFontEntries` | Fonts with very long width lists |
| `maxCmapEntries` | Fonts with a longer table from codes to characters |
| `maxCmapTextBytes` | The same |
| `maxTextBytes` | A page with more than 16 MB of text |
| `maxSigners` | A signature by more signers |
| `maxCertificates` | A signature that carries more certificates |
| `maxAttributes` | A signature with very many attributes |
| `maxCachedBytes` | Speed, when a program loads the same objects again and again |

The note `nkRebuiltTooLarge` says that the tables at the end of the file passed a limit, and that
`openPdf` scanned the file for its objects instead. A file with compressed objects has the note
`nkTableFound` then, or is refused.

## Common mistakes

The message is what the compiler or the library says. "Nothing" means that it runs and the file is wrong.

| Wrong | Message | Right |
|---|---|---|
| `openPdf("report.pdf")` | `no PDF header in the first 1024 bytes: openPdf takes a file's bytes, as from readFile(path), not its name at byte 0` | `openPdf(readFile("report.pdf"))`. `newFontFace`, `addPng` and `addJpeg` take the bytes too. |
| `r.thumbnail(page, 200)` with `import nimPDFio` alone | `attempting to call undeclared routine: 'thumbnail'` | `import nimPDFio/picture/thumbnail` too: see [a small picture of each page](guide/images.md#a-small-picture-of-each-page). |
| `writeFile("picture.jpg", r.imageFile(image).bytes)` | Nothing. The bytes may be those of a PNG or JPEG 2000 file. | End the name with `$file.kind`: see [save every picture](guide/images.md#save-every-picture). |
| `use.quad[0]` as the top left corner of a picture | Nothing. It is the bottom left one. | `use.quad[3]`: see [where a picture stands](guide/images.md#where-a-picture-stands-and-how-sharp-it-is). |
| `let r = openPdf(data)` | `undeclared field: 'readPages' for type reader.PdfReader` | `var r = openPdf(data)`, and `r: var PdfReader` as a parameter. Reading changes the reader. |
| `var other = r` | `'=copy' is not available for type <PdfReader>; requires a copy because it's not the last read of 'r'` | `var other = move(r)`, or pass `r` on as `var`. |
| `r.trailer["Root"].dictVal` | `field 'dictVal' is not accessible for type 'PdfObject' using 'kind = pkRef'` | `r.catalog.dict` finds the catalog even if `/Root` is missing. A PDF value may be a reference. |
| `writeFile("a.pdf", doc.take())` before `doc.finish()` | Nothing. Viewers call the file damaged. | `finish` first. `take` gives each byte once: when you call it more than once, write all the pieces in order. |
| `fonts.ask = proc(wish: FontWish): Option[StandIn] = some(initStandIn(readFile(path)))` | `.raise effects differ` | Put `try` around it and `except IOError`: [`ask`](guide/draw-a-page.md#fonts-that-the-file-lacks) may raise `PdfError` alone. |
| The same with a font from a global variable | `Pragma mismatch: got '{..}', but expected '{.gcsafe.}'.` | Set `ask` in a proc that gets the font as a parameter. |
| `c.text(72, 72, ...)` for a line at the top | Nothing. It is at the bottom. | `c.text(72, height - 72, ...)`: y counts from the bottom edge, upwards. |
| `c.text(72, 700, liberationFace(), 12, "中")` | `font "LiberationSans" cannot encode U+4E2D. Use a TrueType font that covers it.` | A [TrueType font file](guide/write-text-in-a-font.md#use-a-font-file) with that character. |
| `c.text(72, 700, sfHelvetica, 12, "n ≤ 10")` | `Helvetica cannot encode U+2264. Try liberationFace() from nimPDFio/liberation or use newFontFace with a TrueType font that covers it.` | A [bundled or custom TrueType font](guide/write-text-in-a-font.md). |
| `c.text(72, 700, sfHelvetica, 12, "a\nb")` | `Helvetica cannot encode U+000A` | Call `text` once for each line: no font writes a line end. |
| `c.image(photo, 72, 72, 4000, 3000)` for 4000 by 3000 pixels | Nothing. The page shows only its lower left corner. | `c.image(photo, 72, 72, 400, 300)`: the size is in points, 72 to an inch. |
| `c.setFill(rgb(1, 0, 0))` on its own | `change PDF graphics state inside saved` | Put it, and what it is for, into a `c.saved:` block. |
| `c.setFill(rgb(255, 128, 0))` inside `c.saved` | `PDF red component outside 0.0..1.0: 255.0` | `c.setFill(rgb(255 / 255, 128 / 255, 0))` inside `c.saved` |

The right forms together, in a program that runs:

```nim
import nimPDFio

const Letter = PageSize(width: 612, height: 792)
func fromTop(y: float64): float64 = Letter.height - y

var doc = initPdfDocument()
let picture = doc.addImage(2, 1, 1, "\x00\xFF")  # 2 by 1 pixels
var label = "n ≤ 10"
if sfHelvetica.firstUnencodable(label) >= 0:
  label = "n <= 10"
var c: Content
c.text(72, fromTop(72), sfHelvetica, 12, label)  # an inch below the top
c.image(picture, 72, fromTop(180), 144, 72)  # 2 by 1 inches
c.saved:
  c.setFill(rgb(255 / 255, 128 / 255, 0))
  c.text(72, fromTop(220), sfHelvetica, 12, "In orange")
doc.addPage(Letter, c)
doc.finish()
var r = openPdf(doc.take())
doAssert "Pages" in r.catalog.dict
var other = move(r)
doAssert other.readPages.pageCount == 1
for image in other.images(other.page(other.readPages, 0)).images:
  let file = other.imageFile(image)
  doAssert "picture." & $file.kind == "picture.png"
  doAssert image.uses[0].quad[3].y > image.uses[0].quad[0].y
```
