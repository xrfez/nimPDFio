# Changelog

## Not released yet

### Reading

- Open PDF 1.x and 2.0 from bytes with `openPdf`. Read classic, stream and hybrid
  cross-reference tables, incremental revisions and compressed objects. The reader can
  rebuild some damaged tables and records repairs in `notes`.
- Inspect page boxes and rotation, catalog and document metadata, named destinations, layer
  trees and visibility rules, and map positions in ISO and TerraGo/OGC form.
- Unpack Flate streams with predictors, ASCII85, ASCIIHex and RunLength streams. Use
  `decodedForImage` to get the packed bytes and parameters of a final image filter.
- Low-level modules can read standard password encryption dictionaries and decrypt individual
  objects, parse CMS signature data and X.509 certificates, and verify RSA or ECDSA signatures
  with a supplied public key. `openPdf` gives no signature verdict.
- Use `nimPDFio/draw/interpret` to get page geometry, clips, layer visibility and placed
  text as glyph runs: one `dkGlyphs` item for each text operator, in page order, with the
  place, text, width and any available outline of each glyph. `nimPDFio/picture/picture` renders
  supported fills and strokes and counts skipped items. The image decoders handle JPEG,
  CCITT fax and supported JBIG2 data.

### Writing

- Write text with all 14 standard fonts or embed the used glyphs of a TrueType font for
  searchable and copyable text. `finish` writes the font subsets.
- Register pictures with `addJpeg`, `addPng` or `addImage`, then place them with `Content.image`.
  `addImage` accepts grayscale or RGB pixels and a separate alpha plane.
- Use named paper sizes, `mm`, `inch`, `millimetres`, `inches`, `landscape` and `Content.rotate`.
- Use `nimPDFio/edit/edit` to change a PDF's objects in memory and `nimPDFio/edit/update` to save
  changes behind the original bytes of an eligible PDF.
- Give layers with `addLayer(name, visible, locked, parent)` and draw on each inside a
  `Content.layer(handle)` block. A viewer that lists layers lets its user switch each one. The
  list keeps the order of adding, with children below their parent, and may have 64 levels.

### Changed

- The dependency minimums are nimDeflate 0.5.0 and nimJPEGio 0.3.0. Nimble also installs
  checksums, nimcrypto and nim-bearssl. Without Nimble, `import nimPDFio` also needs the `src`
  folders of nimJPEGio and checksums on the path.
- `initPdfWriter()` gains `version: NewFileVersion` with the same `pdf17` default.
  `PdfWriter.finish` gains an optional `id: Option[PdfFileId]` for the trailer `/ID` and rejects
  an ID with an empty half. Existing calls work. Update proc types that name the old signatures.
- `addPdf`, `PdfWriter.put` and `PdfWriter.add` have overloads for a `PdfDict` and borrowed
  encoded stream bytes. `addPdf` now serializes finite reals with round-trip precision, including
  magnitudes above `1e12`. A NUL in a name is written as `#00`. Validate or round explicitly if
  you rely on the old checks or six-decimal rounding.
- `StandardFont` now includes Helvetica, Times, Symbol and Zapf Dingbats. `Content.text`,
  `textWidth` and `firstUnencodable` use the selected font's encoding. Use `textWidth` for
  non-Courier advances. `PdfEncodingError` also covers missing glyphs in a `FontFace`.
  Direct users of `nimPDFio/stdfonts.winAnsiBytes` should call `encodedBytes` instead.
- `Content` now tracks images and font files. `fonts` reports standard fonts and `faces`
  reports font files. `addPage` raises `PdfValueError` for pictures outside its document.
  `initPdfDocument` applies `compressionLevel` to font files and applicable image data,
  as well as page content.
- `PdfLimits.maxNumberBytes` defaults to 512. Set it to 64 to retain the old token limit.
  `nextToken` and `parseObject` keep `#00` in names. Check `PdfToken.nulInName` or use the
  `parseObject` overload with a `nulInName` output to detect it.
- `LayerId`, its `==` and `NoLayer` live in `nimPDFio/layerid` and remain available through
  `nimPDFio/draw/list`.
  Use `DrawList.glyphInfo[glyph.info].outline` in place of `Glyph.outline`. Outline `-1`
  means unavailable. `DrawBuilder.addGlyphRun` takes a `GlyphRun` in place of the transform
  array. Register the font and glyph information first with `addFont` and `addGlyphInfo`.
  `Part` and `partItems` also hold Type 3 glyph drawings.
- `RawImage.status` uses `DecodeStatus` in place of `RawStatus`. Import it from
  `nimPDFio/images/raw` and replace `rsWhole`, `rsCut` and `rsDamaged` with `dsWhole`,
  `dsCut` and `dsDamaged`. `jpegDecode` raises `PdfLimitError` when it exceeds `maxPixels`.
- `initDrawBuilder`'s default `maxClipDepth` is 1024, not 64. Pass 64 to keep the old limit.
- `parsePdfDate` now raises `PdfSyntaxError` for year zero, which 0.1.0 accepted.
- The fonts of a page count together against `maxResourceValues`: each takes 1,024 first, then
  one for each entry of its lists, and gives back what it does not use. A font loaded alone
  gets the whole limit.

### Refused

- `openPdf` refuses encrypted PDFs and some damaged files with compressed objects
  or cross-reference streams. Stream reading refuses LZW and external `/F` data. Incremental
  writing refuses protected PDFs, rebuilt tables and files whose newest table is a stream.
- TrueType text writing refuses scripts that require right-to-left or contextual shaping,
  and font embedding refuses CFF outlines. See [limits and errors](docs/limits.md).

### Fixed

- `parseCalculator` accepts vertical tabs between PDF calculator function operators and
  operands. An invalid computed stack count is reported when the function runs.
- `parsePdfDate` reads common ISO-style dates, leading padding and older year encodings
  such as `19100` for 2000.
- `parsePdfDate` no longer raises `IndexDefect` for a date that ends early in its year.

## 0.1.0

### Reading

- Tokenize PDF bytes and parse direct objects and references through `nimPDFio/lexer` and
  `nimPDFio/parser`.

### Writing

- Write PDF 1.7 page by page with classic cross-reference tables, optional Flate compression,
  title and creation date. Use standard Courier text, vector paths, colours, clips,
  transforms and opacity to write reports and plots.
