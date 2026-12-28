# Changelog

## Unreleased

### Dependencies

- nim-bearssl is no longer installed by default. A program that imports
  `nimPDFio/crypto/pubkey` or `nimPDFio/crypto/chain` adds
  `requires "https://github.com/status-im/nim-bearssl >= 0.3.1"`.
- nimDeflate now requires `>= 0.7.0 & < 0.8.0`. Compressed stream bytes can differ
  from earlier releases for the same content.

### Writing

- Write a report with `initReport`: headings, text, tables with a total, pictures and page
  numbers, laid out on as many pages as they need. See [the guide](docs/guide/write-a-report.md).
- Text copied from Word, a web page or a Mac prints in the standard fonts of a report: a
  no-break hyphen as `-`, a letter and its accent stored apart as one letter, and nothing for
  the invisible signs U+2060 and U+FEFF. No line breaks at any of them, unless a soft hyphen,
  U+200B or a blank stands beside it.
- `breakable` marks where a web address, a file path or an e-mail address may wrap in a
  report, without a sign more in what is printed or copied.

### Reading

- Pass `stop` to `drawList` to stop between streams, during page and form operators, or
  inside one long text or dash array. It raises `PdfStoppedError`, and the reader can draw
  again.
- Pass `stop` to `load` or `picture` to stop loading or painting a view. The list and
  images already loaded can be used again after `PdfStoppedError`.
- `r.pageLabels(pages)` returns the number that a viewer shows for each page, such as "iv" or
  "A-3". A file without labels of its own gives "1", "2", "3", and `fromFile` is false. See
  [the guide](docs/guide/pages.md#the-labels-of-the-pages).
- `PdfLimits.maxPageLabelBytes` bounds one label, by default to 1,024 bytes.

### Drawing a page

- `readImage` takes `extra`, halvings beyond what a picture of the given sides needs, and
  `ReducedImage.maskRows` says how many rows a soft mask of another size had.
- Set `maxHeldBytes` on `PageImages.load` to bound retained image and mask bytes.
  It evicts the least recently shown images outside the window and uses coarser copies
  for the whole window under pressure. Query those copies with `isCoarser`.
- Import `nimPDFio/standins` and pass `liberationFonts()` to `drawList` to supply twelve
  Liberation faces for missing fonts, or load just Sans, Serif or Mono.
- The list of `drawList` has the transparency groups of a page: the parts of one stand
  between a `dkGroupBegin` and a `dkGroupEnd` item, which has the opacity. A program that
  paints the list by itself and passes over these two shows such parts too strongly. The
  note `dfGroup` counts only the groups that are damaged, and a page that asks for knockout.
- `blend` of an item in the list of `drawList` is the blend mode that the page asks for, one
  of 16. The note `dfBlendMode` counts only what names no known mode, no longer every use.
- `picture` paints all 16 blend modes, of areas, lines, texts, images and groups. Such items
  were left out before, or drawn in the normal mode.
- `picture` paints groups with their opacity, isolated or not, in one another and under any
  clip of paths.
- In a group with `knockout`, `picture` lays each item over what is behind the group, not
  over the items before it. `drawList` hands on the `/K` of a group, and the `/AIS` of the
  page as `alphaIsShape` of an item.
- An area and its outline painted by one operator, such as `B`, with an opacity below 1 or a
  blend mode, stand in a group with `knockout` in the list of `drawList`. The line then hides
  the area under it, where both showed before.

### Reading

- A protected file whose cross-reference table is lost or damaged opens with its password.
  `openPdf` raised `PdfUnsupportedError` for it. It still does when the last trailer does not
  lead to the file's `/Encrypt` dictionary, as after a cut. See
  [the guide](docs/guide/reading.md#damaged-files).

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
- Read what a file says about itself with `documentInfo`: the fields of `/Info`, and those of
  the XMP packet where `/Info` has none. `origins` tells which it was, and a note names each
  field in which the two differ. `claims` lists the PDF/A, PDF/UA and PDF/X that the file
  claims to follow, unchecked. `xmpPacket` returns the bytes of the packet. The `precision`
  of a `PdfDate` tells the last field that its text had.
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
  `nimPDFio/picture/picture` renders supported fills, strokes, text and upright
  images and counts skipped items. Its `load` reads the images that a view shows. An image
  shows through its soft mask, `/SMask`, and without the colours that a colour key, an array
  under `/Mask`, leaves out. A stencil mask, a stream under `/Mask`, is not used yet.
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
