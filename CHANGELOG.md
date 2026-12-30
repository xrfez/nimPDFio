# Changelog

## Unreleased

### Changed

- `drawList` now gives soft masks as `ckMask` links: read the mask content from
  `partItems`. To drop a mask, use the parent of the innermost `ckMask` link.
  The `DrawBuilder.removeMask` procedure is gone. See [Forms](docs/guide/draw-a-page.md#forms).
- A stand-in font callback that recurses past eight calls now raises `PdfError`; 0.3.0 set
  no such bound. See
  [fonts that the file lacks](docs/guide/draw-a-page.md#fonts-that-the-file-lacks).
- When the lists of named places alone pass `maxTargetBytes`, a later `target` that
  needs no name still works. Before, every later lookup raised. See
  [where a bookmark leads](docs/guide/bookmarks.md#where-a-bookmark-leads).
- `drawList` paints the annotations that show on the screen, such as stamps and filled form
  fields, after the page's content. 0.3.0 left them out without a word. Pass
  `annotations = auNone` for the list of before. A `case` that names every `DrawFeature`
  needs the new `dfAnnotation` or an `else`. See
  [Annotations](docs/guide/draw-a-page.md#annotations).
- `drawList` and `picture` paint paths and text in CMYK as printing inks look: `0 1 1 0 k`
  is 237, 28, 36 where 0.3.0 gave 255, 0, 0, and black ink alone is 35, 31, 32, no longer
  0, 0, 0. A program that compares `rgb` of a `Paint` with fixed values has to follow. See
  [Colours](docs/guide/draw-a-page.md#colours).
- A colour space that cannot be used leaves the colour before it in force, and
  `dfColourSpace` counts it also when its name is unknown. 0.3.0 counted that as
  `dfDamage` and went on in black. See [what is missing](docs/guide/draw-a-page.md#what-is-missing).
- A build for a 32-bit target stops at the first statement with `nimPDFio needs a 64-bit target.`,
  not at `value out of range` in `limits.nim`. See [what helps](docs/limits.md#build-the-library).
- `addJpeg` raises `PdfUnsupportedError`, no longer `PdfValueError`, for a JPEG of a kind
  that is not supported, such as one with arithmetic coding. See
  [what it refuses](docs/limits.md#write-a-file).
- The `feature` for a font with CFF outlines that is to be embedded is now
  `an OpenType font with CFF outlines`. See [what it refuses](docs/limits.md#write-a-file).
- `picture` paints lines less than a pixel wide stronger, so that they stay in sight on a
  small picture: a black line a quarter of a pixel wide has an alpha of 128 where 0.3.0 gave
  64. Set `thinLines` of the `PictureView` to `tlArea` for the picture of before. See
  [the page as a picture](docs/guide/draw-a-page.md#the-page-as-a-picture).
- A `case` that names every `PdfNoteKind` needs the new `nkAnnotationList` and `nkTableFound`
  or an `else`, and one that names every `ImageFault` the new `ifUncertain`.
- `target` tells a web address with `javascript:` as `tgScript`, where 0.3.0 gave `tgWeb`. See
  [where a bookmark leads](docs/guide/bookmarks.md#where-a-bookmark-leads).

### Writing

- In text that wraps, as in a report, U+202F and U+2007 were refused by 0.3.0 in the
  standard fonts other than Symbol and ZapfDingbats, and print now as U+00A0 does. See
  [the guide](docs/guide/write-a-report.md).
- `breakable` no longer marks a place right behind a `.` or `-`, so it no longer lets a
  line end there. See [the guide](docs/guide/write-a-report.md).
- `setInfo` gives a file its author, subject, keywords, creator, language and date of
  change, in `/Info` and in an XMP packet. It raises `PdfValueError` for what the file
  cannot hold. See [the guide](docs/guide/say-what-a-file-is.md).
- `editPdf` opens a file to change it: `selectPages` keeps the pages that you name, in that
  order, `turnPages` turns them by a quarter or a half, `put` and `add` change its objects,
  and `wholeFile` gives the new file. See
  [change a file](docs/guide/change-a-file.md).
- Embed bundled Liberation Sans, Serif or Mono in PDFs using `liberationFace` or
  `liberationTheme`. See [the guide](docs/guide/write-text-in-a-font.md#use-a-bundled-font).
- The error for a character that a standard font lacks names the bundled fonts and TrueType
  files, when one of them could write it. See
  [common mistakes](docs/limits.md#common-mistakes).
- `link` of a `Content` puts a link on a page, to a web address (`toWeb`) or to another page
  (`toPage`), also one that comes later. `pageCount` of a document is the number of the page
  added next. See [the guide](docs/guide/write-links.md).

### Reading

- `displaySize` gives the cropped, rotated page dimensions in points. See
  [the pages guide](docs/guide/pages.md#the-pages).
- `readImage` reads a stencil (`/ImageMask true`) packed as fax or JBIG2 data, which 0.3.0
  refused. See
  [the width of fax data](docs/guide/draw-a-page.md#the-page-as-a-picture).
- Streams packed with LZW are read, with and without a predictor. See
  [the data of a stream](docs/guide/reading.md#the-data-of-a-stream).
- A protected file whose `/Encrypt` dictionary has lost its `<<` raises `PdfSyntaxError`.
  0.3.0 opened it as unprotected and gave its texts as they are stored. See
  [files with a password](docs/guide/reading.md#files-with-a-password).
- Metadata that `/EncryptMetadata false` says is clear is given as it stands when its own
  `Crypt` filter is not usable, as with a name that `/CF` lacks. 0.3.0 decrypted it into
  wrong bytes. See [files with a password](docs/guide/reading.md#files-with-a-password).
- `page.toPixels` and `initPictureView(page)` give the matrix and the picture's view of a
  page as a viewer shows it, cropped and turned. See
  [the page as a picture](docs/guide/draw-a-page.md#the-page-as-a-picture).
- `PageImages.load` given another reader discards the images it held and reads them
  anew. 0.3.0 could paint the other file's image. See [the guide](docs/guide/draw-a-page.md).
- `drawList` reads the colours of paths and text in `Separation`, `DeviceN`, `CalGray`,
  `CalRGB`, `Lab` and `Indexed` by the rule of the file. A spot colour of tint 1 is its
  full ink, where 0.3.0 gave white. See [Colours](docs/guide/draw-a-page.md#colours).
- `annotations` lists the links, form fields, stamps and notes of a page, each with its
  box, flags, target, text, author, date, colour and the full name of a form field. See
  [annotations](docs/guide/annotations.md).
- `maxTintEvaluations` of `PdfLimits` ends a page whose spot colours take too much work with
  a `PdfLimitError`. See [what it takes](docs/guide/draw-a-page.md#what-it-takes).
- `pageTexts` gives the text of each page of a file, `text` that of one page, and
  `findText` every place of a text, also where a line end parts it, marked by its letters:
  `BH` in `BH-12` marks just `BH`. All come with `import nimPDFio`. `notes` of a page counts
  what could not be read. See [the text of a page](docs/guide/text.md).
- `pageText` gives the words and lines of a drawing list. A word printed twice in one
  place, as for a shadow, comes once. See
  [from a drawing list](docs/guide/text.md#from-a-drawing-list).
- The text of a page takes what a file puts behind its letters with `/ActualText`, as behind a
  ligature, in place of them. See [what can go wrong](docs/guide/text.md#what-can-go-wrong).
- `images` and `pageImages` list the pictures of a page, each once, with every place where
  the page paints it. See [the pictures of a PDF](docs/guide/images.md#where-a-picture-stands-and-how-sharp-it-is).
- `imageFile` gives a picture of a file as a JPEG, PNG or JPEG 2000 file. See
  [save every picture](docs/guide/images.md#save-every-picture).
- `pixels` gives a picture as bytes. See
  [pixels to work on](docs/guide/images.md#pixels-to-work-on).
- `toPng` makes a PNG file of pixels, with their alpha. See
  [pixels to work on](docs/guide/images.md#pixels-to-work-on).
- `thumbnail`, of `nimPDFio/picture/thumbnail`, paints a small picture of a page. See
  [a small picture of each page](docs/guide/images.md#a-small-picture-of-each-page).
- A file with cross-reference streams or object streams whose `startxref` is wrong or missing
  opens by its last sound table, with the note `nkTableFound`. 0.3.0 refused it. See
  [files with packed objects](docs/guide/reading.md#files-with-packed-objects).

### Examples

- Run a two-page invoice, a rainfall chart, a layered park map, a PDF inspector, or a
  program that prints and searches the text of a PDF or saves its pictures.
  See the [standalone examples](docs/index.md#standalone-examples).

### Drawing a page

- `drawList` stores soft masks set by `gs` and their contents, including the transform
  in force when the mask is set. See [Forms](docs/guide/draw-a-page.md#forms).
- `picture` applies alpha and luminosity masks to fills, strokes, text, images and
  groups. `PageImages.load` includes the images used by visible masks in its held-image
  budget. See [Draw a page](docs/guide/draw-a-page.md).
- Embedded Type 1 and CFF fonts now give their letters to `drawList` and to `picture`, also
  a CFF program in a composite font (`/Type0`) or in an OpenType file. In a composite font
  `/CIDToGIDMap` counts for a CFF program in an OpenType file too, unless the program is
  keyed by CID. See [the guide](docs/guide/draw-a-page.md).
- `picture` shows images packed as fax data (`CCITTFaxDecode`) or as JBIG2 (`JBIG2Decode`),
  as in scanned documents. 0.3.0 left them out. See
  [the guide](docs/guide/draw-a-page.md#the-page-as-a-picture).
- `picture` paints stencil images (`/ImageMask true`) in the colour of its item, also those
  packed as fax or JBIG2 data, so that scans in black and white show. 0.3.0 left them out. See
  [the guide](docs/guide/draw-a-page.md#the-page-as-a-picture).
- A page with a TrueType font whose tables count no glyph widths is drawn with the font's
  own letters, which 0.3.0 left out. See
  [fonts that the file lacks](docs/guide/draw-a-page.md#fonts-that-the-file-lacks).

## 0.3.0

### Changed

- nim-bearssl is no longer installed by default. A program that imports
  `nimPDFio/crypto/pubkey` or `nimPDFio/crypto/chain` adds
  `requires "https://github.com/status-im/nim-bearssl >= 0.3.1"`.
- Update any pin on nimDeflate to `>= 0.7.0 & < 0.8.0`, and any on nimJPEGio to
  `>= 0.6.0 & < 0.7.0`.
- If you draw from `drawList` yourself, handle `dkGroupBegin` and `dkGroupEnd`, which
  `drawList` of 0.2.0 never gave. What stands between them is painted as one thing and
  laid down with `alpha`, `blend` and `clip` of the `dkGroupBegin`. A program that passes
  over the markers paints a half-opaque transparency group solid: the opacity it is drawn
  with stood on each of its items in 0.2.0 and now stands on the `dkGroupBegin` alone.
  [Forms](docs/guide/draw-a-page.md#forms) tells when a group is given, what its markers
  and items carry, and how to pass over one that a layer hides.
- Filling and stroking a path with one operator, such as `B`, with opacity or a blend
  mode gives a group too, with `knockout`. Its `dkGroupBegin` carries none of them: the
  two items keep their own clip, opacity and blend mode.
- If you read `notes`: `dfGroup` no longer counts sound transparency groups, nor
  `dfBlendMode` known blend modes. Read `blend` of each item, which 0.2.0 left at
  `bmNormal`. New in `notes`: `dfBlendMode` counts unknown modes, and `dfGroup` a damaged
  `/Group` and a page that asks for knockout (`/K true`).
- `picture` now paints text and groups, so its pixels differ where a page has them, and
  `skipped[dkGlyphs]` can count single letters. Called as in 0.2.0 it still paints no
  images and counts them in `skipped[dkImage]`: load them with `PageImages.load` and pass
  them ([the page as a picture](docs/guide/draw-a-page.md#the-page-as-a-picture)).
- `documentInfo` can fill fields that 0.2.0 left empty, and adds notes. `origins`
  tells which came from XMP.
- A `case` that names every `DrawFeature` or `PdfNoteKind` needs the new values
  or an `else`.
- If you store `drawList`, `picture` or `decodedForImage` as a proc value, update its type
  or wrap the call with the old signature. They take optional `fonts` and `stop`, `stop`,
  and `sizeHint`, respectively. Calls with the old arguments still work.
- Procs and types of the modules under `nimPDFio/draw` and `nimPDFio/picture` that
  the guide does not name have changed; `strokeOutset` is now in `nimPDFio/draw/list`.

### Reading

- Read the bookmark tree with `bookmarks`. Each entry gives its depth, title, style,
  colour, initial open state and destination. See [bookmarks](docs/guide/bookmarks.md).
- Use `pageLabels` for the labels a viewer shows, such as “iv” and “A-3”. Without labels
  from the file, `fromFile` is false and the labels are “1”, “2”, and so on.
  A label past `maxPageLabelBytes` (1,024 by default) gets its plain number and a note.
  `maxTargetBytes` also bounds the work of reading bookmarks and page labels.
  See [page labels](docs/guide/pages.md#the-labels-of-the-pages).
- `documentInfo` uses XMP for fields that are missing or blank in `/Info`. `origins`
  tells where each value came from, and notes name fields that disagree. `claims` lists
  PDF/A, PDF/UA and PDF/X claims and their sources without checking conformance.
  Use `xmpPacket` for the packet bytes. A `PdfDate` gives the last field present in its
  text through `precision`.

#### Drawing a page

- `drawList` takes stand-in fonts for missing or unreadable fonts. Supply fonts with
  `standIns`, or use its `ask` callback to choose by name and style. The outlines
  come from the stand-in and the text, widths and positions come from the file.
  Import `nimPDFio/standins` for `liberationFonts()` or just Sans, Serif or Mono.
- `picture` in `nimPDFio/picture/picture` paints filled and outlined text, and images.
  It handles mirrored images and quarter turns. Skewed images, other angles and stencil
  images count as skipped. Load the sources for the view with `PageImages.load` and look
  them up by source index. `readImage` can read a source directly, with `extra` halvings
  past the picture size. `maxImageBytes` bounds the unpacked image data for a page.
  See [drawing a page](docs/guide/draw-a-page.md#the-page-as-a-picture).
- Images show through gray soft masks (`/SMask`) and colour keys (arrays under
  `/Mask`). `ReducedImage.maskRows` gives how many rows, from the top, a soft mask of
  another size than its image has data for, and is 0 for every other image. Missing mask
  rows are opaque. An image with a stencil mask or an unusable mask is painted whole and
  reports the fault.
- Set `maxHeldBytes` on `PageImages.load` to limit retained colour and mask planes
  (default 256 MiB). It evicts the least recently used images outside the view. If the
  view alone exceeds the limit, all visible images are halved further, each by the same
  number of steps, the fewest that fit. If even the smallest copies exceed the limit,
  it holds those. `isCoarser` tells whether the source is held with extra halvings due
  to the limit.
- `drawList` gives transparency groups between `dkGroupBegin` and `dkGroupEnd` and
  records each item's blend mode. `dfBlendMode` counts unknown modes. `dfGroup`
  counts damaged group entries and knockout requested for the whole page.
- `picture` paints nested transparency groups with their opacity through path clips,
  and all 16 blend modes for fills, strokes, text, images and groups. In a knockout
  group each item replaces earlier marks as far as its shape reaches. `alphaIsShape`
  makes opacity and a soft mask count in that shape. Pixels hidden by a colour key
  never knock out earlier marks.
- Pass a `stop` callback to `drawList`, `load` or `picture`. A request to stop raises
  `PdfStoppedError` and the reader, drawing list and held images can be used again.
  The drawing list checks during page and form operators and inside long text and
  dash arrays. Unpacking one stream or font runs to completion.

### Writing

- `initReport` lays out headings, paragraphs, pictures and tables across pages.
  Tables can repeat their heading row and keep a total with the last row. Set
  fixed or shared column widths, including columns for whole numbers. Page
  footers can show the current page and total pages. `ReportTheme` controls
  margins, fonts, colours and spacing. Use `bold`, `italic` and `textRun` for
  styled text, with a standard font or an embedded `FontFace`. The report also
  gives access to its document and content for resources and drawing by hand.
  See [the guide](docs/guide/write-a-report.md).
- Report paragraphs using standard fonts print a no-break hyphen as `-`
  and compose a letter with its separate accent where possible. U+2060 and U+FEFF
  remain invisible and prevent a wrap. Use `breakable` for addresses or paths
  that may wrap without adding a printed or copied character.

### Fixed

- A protected file with a lost or damaged cross-reference table can open with
  its password when the recovered trailer leads to its `/Encrypt` dictionary.
  A wrong generation number for that dictionary is accepted with a note. A
  damaged file whose trailer does not lead to the known dictionary is refused.
  See [damaged files](docs/guide/reading.md#damaged-files).
- When one operator fills and strokes a path with partial opacity or a blend
  mode, the stroke now hides the fill where they overlap.

## 0.2.0

### Changed

With `import nimPDFio`:

- Without Nimble, add the `src` folders of nimDeflate, nimJPEGio and checksums, and the
  root of the nimcrypto checkout to the import path. Version 0.1.0 needed only nimDeflate.
  The library needs a 0.5.x of nimDeflate and a 0.4.x of nimJPEGio. Nimble also installs
  checksums, nimcrypto and nim-bearssl.
- `addPdf` writes a real with every digit that reads back as the same number: `0.1 + 0.2`
  is `0.30000000000000004`, where 0.1.0 wrote `0.3`. It also writes a real above `1e12`,
  and a NUL in a name as `#00`; 0.1.0 raised `PdfValueError` for both. Round or check the
  value yourself where you relied on that.
- `initPdfWriter` has a new parameter `version` and `PdfWriter.finish` a new parameter `id`.
  Calls work as before. A proc type that names either signature needs the parameter.
- A loop over `StandardFont` meets twelve more fonts beside Courier and Courier-Bold, and
  only in the Courier fonts is every character 0.6 of the size wide.

With a module imported by its own name:

- `nimPDFio/stdfonts.winAnsiBytes` is now `encodedBytes`.
- `PdfLimits.maxNumberBytes` defaults to 512, not 64. Set it to 64 for the old limit.
- `nextToken` and `parseObject` keep `#00` in a name, for which 0.1.0 raised
  `PdfSyntaxError`. `PdfToken.nulInName`, and the `parseObject` overload with a `nulInName`
  output, tell such a name.
- `parsePdfDate` raises `PdfSyntaxError` for the year 0, which 0.1.0 read.
- In `nimPDFio/draw/list`, `DrawList.glyphInfo[glyph.info].outline` takes the place of
  `Glyph.outline`; `-1` means that there is no outline. `DrawBuilder.addGlyphRun` takes a
  `GlyphRun` in place of the transform array. Register the font and the glyph information
  first with `addFont` and `addGlyphInfo`.
- `initDrawBuilder`'s default `maxClipDepth` is 1024, not 64. Pass 64 for the old limit.
- `RawImage.status` is a `DecodeStatus` in place of a `RawStatus`: write `dsWhole`, `dsCut`
  and `dsDamaged` for `rsWhole`, `rsCut` and `rsDamaged`. For a picture over `maxPixels`,
  `jpegDecode` raises `PdfLimitError`, where 0.1.0 raised plain `PdfError`.
- `jpegDecode` goes on after damage at the next restart marker, where 0.1.0 stopped at
  the damage. In a `dsDamaged` picture, zero samples can lie above `decodedRows` too.
- `jpegDecode` raises `PdfError` for a header that declares more than 512 pixels for each
  byte of data, before it takes memory.
- `jpegDecode` reads a stream without Huffman tables, as webcams write it, with the
  standard ones, unless it is progressive.

### Fixed

- `parsePdfDate` reads ISO 8601 dates such as `2000-01-02T03:04:05Z`, white space before
  the date, and a year written as 19 and the years since 1900, as in `19100` for 2000, when
  all fields through seconds follow. 0.1.0 raised `PdfSyntaxError` for each.
- `parseCalculator` takes a vertical tab for white space in a PDF calculator function, for
  which 0.1.0 raised `PdfSyntaxError`.

### Reading

- Open PDF 1.x and 2.0 from bytes with `openPdf`. Read classic, stream and hybrid
  cross-reference tables, incremental revisions and compressed objects. The reader can
  rebuild some damaged tables and records repairs in `notes`. It refuses some damaged
  files with compressed objects or cross-reference streams.
- Open PDFs with standard password protection using `openPdf(data, password = "...")`.
  The reader refuses certificate protection, unknown encryption methods, protected files
  whose cross-reference tables cannot be read and files whose protection a later update
  dropped.
- Inspect page boxes and rotation, catalog and document metadata, named destinations, layer
  trees and visibility rules, and map positions in ISO and TerraGo/OGC form.
- Unpack Flate streams with predictors, ASCII85, ASCIIHex and RunLength streams. Use
  `decodedForImage` to get the packed bytes and parameters of a final image filter. Stream
  reading refuses LZW and external `/F` data.
- Low-level modules parse CMS signature data and X.509 certificates and verify RSA or
  ECDSA signatures with a supplied public key. `openPdf` gives no signature verdict.
- Use `nimPDFio/draw/interpret` to get page geometry, clips, layer visibility and placed
  text as glyph runs. Each text-showing operator that yields glyphs produces one `dkGlyphs`
  item in page order, with the place, text, width and any available outline of each glyph.
  `nimPDFio/picture/picture` renders supported fills and strokes and counts skipped items.
  The image decoders handle JPEG, CCITT fax and supported JBIG2 data.

### Writing

- Write text with all 14 standard fonts or embed the used glyphs of a TrueType font for
  searchable and copyable text. `finish` writes the font subsets. TrueType text writing
  refuses scripts that require right-to-left or contextual shaping, and font embedding
  refuses CFF outlines.
- Register pictures with `addJpeg`, `addPng` or `addImage`, then place them with `Content.image`.
  `addImage` accepts grayscale or RGB pixels and a separate alpha plane.
- Use named paper sizes, `mm`, `inch`, `millimetres`, `inches`, `landscape` and `Content.rotate`.
- State another version than 1.7 in the header with `initPdfWriter(version = pdf20)`, and
  give the trailer its `/ID` with the `id` of `PdfWriter.finish`. `addPdf`, `PdfWriter.put`
  and `PdfWriter.add` take a `PdfDict` with stream bytes that are encoded already.
- Use `nimPDFio/edit/edit` to change a PDF's objects in memory and `nimPDFio/edit/update` to save
  changes behind the original bytes of an eligible PDF. Incremental writing refuses protected
  PDFs, rebuilt tables and files whose newest table is a stream.
- Give layers with `addLayer(name, visible, locked, parent)` and draw on each inside a
  `Content.layer(handle)` block. Viewers can let users switch unlocked layers. The list
  keeps the order of adding, with children below their parent, and may have 64 levels.

All that is refused, by its message: [limits and errors](docs/limits.md).

## 0.1.0

### Reading

- Tokenize PDF bytes and parse direct objects and references through `nimPDFio/lexer` and
  `nimPDFio/parser`.

### Writing

- Write PDF 1.7 page by page with classic cross-reference tables, optional Flate compression,
  title and creation date. Use standard Courier text, vector paths, colours, clips,
  transforms and opacity to write reports and plots.
