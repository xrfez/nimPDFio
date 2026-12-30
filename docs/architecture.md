# nimPDFio architecture

Which module does what, and which may import which. What a routine does, raises or costs is in
its doc comment and is not repeated here.

## Layers and imports

The core works on bytes. It opens no files and uses no GUI toolkit.
These rules cover library imports at every depth, including imports through helpers.
`tests/tguardimports.nim` enforces them. Its `Sides` table names the writing and the reading
modules; a module it does not name is shared.

- Shared modules can import only other shared modules.
- Writers can use shared modules and other writers. Readers can use shared modules and other readers.
- Only the root module and modules in `edit/` may import both sides. The root only re-exports APIs.
  Only the root and tests may import `edit/`.
- Optional modules may use shared modules and at most one side. The root never imports them.

## Modules

Every `.nim` file under `src/` has one line here, and `tests/tdocs.nim` fails when one is missing
or names a file that is gone.

### Root

- `src/nimPDFio.nim` re-exports the object model, the writing API with reports, and the APIs to read and to change files for `import nimPDFio`.

### Shared

- `src/nimPDFio/buildmode.nim` checks the compiler configuration.
- `src/nimPDFio/objects.nim` defines PDF values, references and the base errors. It imports no library module.
- `src/nimPDFio/limits.nim` defines the limits a caller sets and the errors raised past them.
- `src/nimPDFio/fileend.nim` defines what an update must know of the file it stands behind.
- `src/nimPDFio/decimal.nim` reads decimal numbers whose exponent may have any number of digits.
- `src/nimPDFio/geometry.nim` defines the points, matrices, paths and boxes of a page.
- `src/nimPDFio/scripts.nim` tells which characters a font cannot write as text, by script.
- `src/nimPDFio/textstring.nim` converts PDF text strings and calendar dates.
- `src/nimPDFio/utf8.nim`: strict UTF-8 decoding for text and addresses.
- `src/nimPDFio/doc/xmp.nim` reads the fields of an XMP packet from its bytes.
- `src/nimPDFio/mapposition.nim` defines where a map on a page lies in the world.
- `src/nimPDFio/places.nim` defines where a page is brought into a window, and the array a file keeps for it.
- `src/nimPDFio/layerid.nim` defines the number that stands for a layer.
- `src/nimPDFio/fonts/codes.nim` defines what a font answers about a code: text, glyph and metrics.
- `src/nimPDFio/fonts/encodings.nim` maps the bytes of a simple font to glyph names.
- `src/nimPDFio/fonts/glyphnames.nim` converts Adobe glyph names to UTF-8 text.
- `src/nimPDFio/fonts/glyphlistdata.nim` holds the generated glyph tables, included by `glyphnames.nim`.
- `src/nimPDFio/fonts/cmap.nim` reads the CMaps that turn text bytes into CIDs or Unicode.
- `src/nimPDFio/fonts/sfnt.nim` reads the tables of TrueType and OpenType font files.
- `src/nimPDFio/fonts/sfntcmap.nim` finds the glyphs of character codes in a font's cmap table.
- `src/nimPDFio/fonts/glyf.nim` reads the outlines of TrueType glyphs.
- `src/nimPDFio/fonts/ttsubset.nim` cuts a TrueType font down to the glyphs used.
- `src/nimPDFio/fonts/cff.nim` reads the structure of CFF fonts: names, CIDs, codes and where the glyph programs lie.
- `src/nimPDFio/fonts/cffdict.nim` reads the lists and dictionaries that CFF fonts are made of.
- `src/nimPDFio/fonts/glyphdrawing.nim` draws the path of a glyph for the programs of every kind of font, within limits.
- `src/nimPDFio/fonts/charstring2.nim` reads the outlines of CFF glyphs.
- `src/nimPDFio/fonts/cffsubset.nim` cuts a CFF font down to the glyphs used.
- `src/nimPDFio/fonts/cffdata.nim` holds the strings, charsets and encodings that all CFF fonts share.
- `src/nimPDFio/fonts/type1.nim` reads the inside of Type 1 fonts: names, codes and the programs of the glyphs.
- `src/nimPDFio/fonts/charstring1.nim` reads the outlines of Type 1 glyphs.
- `src/nimPDFio/fonts/type1scan.nim` cuts the PostScript text of a Type 1 font into tokens.
- `src/nimPDFio/fonts/outline.nim` defines what the outline of a glyph is, for every kind of font.
- `src/nimPDFio/fonts/std14.nim` looks up names and metrics of the 14 standard fonts.
- `src/nimPDFio/fonts/std14data.nim` holds the generated metric tables, included by `std14.nim`.
- `src/nimPDFio/codecs/decoded.nim` defines what the stream decoders return.
- `src/nimPDFio/codecs/ascii.nim` decodes ASCIIHex and ASCII85 stream data.
- `src/nimPDFio/codecs/runlength.nim` decodes run-length stream data.
- `src/nimPDFio/codecs/lzw.nim` decodes LZW stream data.
- `src/nimPDFio/codecs/predictor.nim` undoes TIFF and PNG prediction.
- `src/nimPDFio/crypto/standard.nim` turns passwords into file keys, and encrypts and decrypts strings and streams.
- `src/nimPDFio/crypto/rc4.nim` is the RC4 cipher of old files.
- `src/nimPDFio/crypto/der.nim` reads the tagged values that certificates and signatures are made of.
- `src/nimPDFio/crypto/cms.nim` reads the signature data of a signed PDF into plain values.
- `src/nimPDFio/images/raw.nim` defines a decoded picture as PDF image samples.
- `src/nimPDFio/images/dct.nim` decodes JPEG pictures with the nimJPEGio package.
- `src/nimPDFio/images/ccitt.nim` decodes CCITT fax pictures, Group 3 and Group 4.
- `src/nimPDFio/images/ccitttables.nim` holds the code words of fax coding and the tables to find them.
- `src/nimPDFio/images/jbig2arith.nim` decodes the bits, integers and symbol numbers of JBIG2's arithmetic coding.
- `src/nimPDFio/images/jbig2generic.nim` decodes the generic regions of JBIG2 pictures.
- `src/nimPDFio/images/jbig2symbols.nim` decodes the symbol dictionaries of JBIG2 pictures and keeps their symbols.
- `src/nimPDFio/images/jbig2text.nim` decodes the text regions of JBIG2 pictures, which put those symbols on the page.
- `src/nimPDFio/images/jbig2segments.nim` reads the segments of JBIG2 pictures and their headers.
- `src/nimPDFio/images/jbig2.nim` walks the segments of JBIG2 pictures and makes their page.
- `src/nimPDFio/images/png.nim` takes PNG files apart and unpacks their pixels.
- `src/nimPDFio/images/pixels.nim` holds a picture in memory and writes the PNG file of one.
- `src/nimPDFio/draw/list.nim` defines a page as a list of drawing items in paint order.
- `src/nimPDFio/draw/build.nim` builds that list.

Packing and unpacking deflate data come from the nimDeflate package, as JPEG
decoding comes from nimJPEGio, AES from nimcrypto, and MD5, SHA-1 and SHA-2 from checksums.

### Optional

- `src/nimPDFio/liberation.nim`: the bundled Liberation font families for writing PDFs.
- `src/nimPDFio/standins.nim`: the bundled Liberation font families for missing PDF text fonts.
- `src/nimPDFio/picture/thumbnail.nim` paints a small picture of a page.
- `src/nimPDFio/crypto/pubkey.nim` tells whether an RSA or ECDSA signature is right, with the nim-bearssl package.
- `src/nimPDFio/crypto/x509.nim` reads a certificate into plain values.
- `src/nimPDFio/crypto/chain.nim` looks for a way from a signer's certificate to a trusted one.

### Writing

- `src/nimPDFio/serialize.nim` turns a PDF object into file bytes.
- `src/nimPDFio/write/filelines.nim` frames objects and forms the lines of a cross-reference table, for a new file and an update.
- `src/nimPDFio/filewriter.nim` writes indirect objects and the cross-reference table.
- `src/nimPDFio/write/fontface.nim` reads TrueType font files and measures text in them.
- `src/nimPDFio/write/fontobjects.nim` describes the letters used of a font file as PDF font objects.
- `src/nimPDFio/stdfonts.nim` measures and encodes text for the 14 standard fonts.
- `src/nimPDFio/write/infowrite.nim`: the `/Info` dictionary and the XMP packet of a written file.
- `src/nimPDFio/write/image.nim` describes pictures as PDF image objects and names them by handles.
- `src/nimPDFio/write/layer.nim` describes layers as optional content groups, names them by handles and orders their list.
- `src/nimPDFio/write/links.nim` describes links as annotations and keeps the objects of the pages they lead to.
- `src/nimPDFio/content.nim` builds the drawing operators of a page.
- `src/nimPDFio/write/substitutes.nim`: what the standard fonts print for characters that they lack.
- `src/nimPDFio/write/textlayout.nim` wraps text in several fonts into lines and draws them.
- `src/nimPDFio/document.nim` writes a document page by page.
- `src/nimPDFio/write/reporttable.nim`: the columns, look and rows of a report's table.
- `src/nimPDFio/write/reporttheme.nim`: a report's theme, its text styles and margins.
- `src/nimPDFio/write/reportfooter.nim`: the line with the page number at the foot of a report's pages.
- `src/nimPDFio/write/report.nim`: report blocks and streaming pagination.

### Reading

- `src/nimPDFio/lexer.nim` reads tokens from PDF bytes.
- `src/nimPDFio/parser.nim` parses one PDF object from bytes.
- `src/nimPDFio/reader.nim` opens a file held in memory and loads its objects.
- `src/nimPDFio/xref.nim` reads the cross-reference tables and trailers of a file.
- `src/nimPDFio/read/xrefstream.nim` reads the rows of a table that is stored as a stream.
- `src/nimPDFio/read/soundtable.nim` finds the table of a file that does not say where it is.
- `src/nimPDFio/read/objectstream.nim` finds and parses the objects inside an object stream.
- `src/nimPDFio/read/objectcache.nim` keeps the object streams a reader has opened.
- `src/nimPDFio/read/places.nim`: where a value stands in the bytes of an opened file, and where each of its versions ends.
- `src/nimPDFio/read/unpack.nim` undoes the filters of one stream, for the reader and for `filters`.
- `src/nimPDFio/read/decrypt.nim` opens protected files by their encryption dictionary and decrypts their strings and streams.
- `src/nimPDFio/read/protection.nim` joins `decrypt` to the reader: what it takes from an open file, and what a protected file leaves clear.
- `src/nimPDFio/repair.nim` rebuilds the table of a damaged file from its objects.
- `src/nimPDFio/imagefile.nim`: an image of an opened file as pixels, or as the bytes of a picture file.
- `src/nimPDFio/imagelist.nim`: the images of each page of an opened file, with their places.
- `src/nimPDFio/pagetext.nim`: the text of a page of an opened file, and a search through all pages.
- `src/nimPDFio/streamdata.nim` finds where the data of a stream starts and ends.
- `src/nimPDFio/filters.nim` unpacks the streams of a file, found by their references.
- `src/nimPDFio/doc/catalog.nim` finds the document catalog.
- `src/nimPDFio/doc/info.nim` reads what a file says about itself: title, author, dates, language, version and the standards it claims.
- `src/nimPDFio/doc/infojoin.nim` joins what `/Info` and the XMP packet of a file say.
- `src/nimPDFio/doc/pages.nim` walks the page tree and reads the boxes, rotation and resources of a page.
- `src/nimPDFio/doc/mapread.nim` reads the map positions of a page, in the ISO form.
- `src/nimPDFio/doc/mapterrago.nim` reads a map position in TerraGo's form.
- `src/nimPDFio/doc/mapwork.nim` bounds what reading a map position may cost.
- `src/nimPDFio/doc/layers.nim` lists the layers of a file and tells which content shows.
- `src/nimPDFio/doc/bookmarks.nim` lists the bookmarks of a file.
- `src/nimPDFio/doc/targets.nim` tells where a link or a bookmark leads.
- `src/nimPDFio/doc/annotations.nim`: the annotations of a page as a list, with their areas and targets.
- `src/nimPDFio/doc/fieldnames.nim`: the full name of the form field of a widget.
- `src/nimPDFio/doc/annotwalk.nim`: the rules for the entries, box, flags and look of an annotation.
- `src/nimPDFio/doc/pagelabels.nim` tells what a viewer shows as the number of each page.
- `src/nimPDFio/doc/nametree.nim` reads the trees in which a file keeps values by name or by number.
- `src/nimPDFio/draw/interpret.nim` reads what a page and its forms draw into a drawing list.
- `src/nimPDFio/draw/actualtext.nim`: the text that a mark puts behind its letters.
- `src/nimPDFio/draw/appearance.nim`: where the look of an annotation lies on its page.
- `src/nimPDFio/draw/forms.nim` reads the forms that a page draws.
- `src/nimPDFio/draw/functionreader.nim` reads a function of the file with all its parts.
- `src/nimPDFio/draw/painter.nim` keeps the drawing state and adds what is painted to the list.
- `src/nimPDFio/draw/colours.nim`: the colour that the content sets for areas or for lines.
- `src/nimPDFio/draw/resources.nim` looks up the names that a page's content uses.
- `src/nimPDFio/draw/spaces.nim` turns a colour space of the file into one to convert with.
- `src/nimPDFio/draw/imagesamples.nim` unpacks the samples that the file holds for an image, with their layout and colours.
- `src/nimPDFio/draw/readimage.nim` reads an image of the file as colours, halved as often as asked.
- `src/nimPDFio/draw/scan.nim` cuts a page's content into operators and operands.
- `src/nimPDFio/draw/textpainter.nim` turns the text operators into runs of glyphs in the list.
- `src/nimPDFio/draw/textstate.nim` works out where each glyph of a page's text goes.
- `src/nimPDFio/draw/visibility.nim` tells which layers each part of a page belongs to.
- `src/nimPDFio/draw/words.nim`: the words and lines of a page, from its drawing list.
- `src/nimPDFio/draw/pieces.nim`: the pieces of a page's text, in the order of the content.
- `src/nimPDFio/draw/find.nim`: the places of a text in the words of a page.
- `src/nimPDFio/draw/prints.nim`: the words of a page, to find those printed twice.
- `src/nimPDFio/draw/seen.nim`: which text lies in the boxes of the page and its clips.
- `src/nimPDFio/picture/picture.nim` draws a rectangle of a page's drawing list as pixels in memory.
- `src/nimPDFio/picture/pageimages.nim` reads the images that a view of a page shows, and holds them.
- `src/nimPDFio/picture/imagerows.nim` paints the cells of an image onto the pixels of a picture.
- `src/nimPDFio/picture/clipmask.nim` works out what the clips of a drawing list let through.
- `src/nimPDFio/picture/softmask.nim` converts and caches soft masks for a tile.
- `src/nimPDFio/picture/blending.nim` mixes rows of pixels into a layer by the blend modes.
- `src/nimPDFio/picture/layers.nim` holds the layers that groups are painted on, and lays them over each other.
- `src/nimPDFio/picture/letters.nim` paints the letters of a page's texts, filled and as outlines.
- `src/nimPDFio/picture/stroke.nim` turns lines, their joins, ends and dashes into outlines.
- `src/nimPDFio/picture/coverage.nim` works out how much of each pixel an outline covers.
- `src/nimPDFio/picture/curves.nim` holds positions in pixels and the straight steps of a curve.
- `src/nimPDFio/picture/stretches.nim` tells what of a curve or a dash can be left out, and which stretches are one edge.
- `src/nimPDFio/picture/composite.nim` lays the coverage of a row onto pixels or a clip's mask.
- `src/nimPDFio/text/font.nim` tells the text, width, glyph and shape of each code of a shown text.
- `src/nimPDFio/text/simplefont.nim` loads fonts whose codes are single bytes.
- `src/nimPDFio/text/compositefont.nim` loads fonts whose codes lead through a character map.
- `src/nimPDFio/text/fontprogram.nim` reads the font program that a file holds: its kind, its encoding and its glyphs.
- `src/nimPDFio/text/standin.nim` finds the letters of a font that stands in for one the file lacks.
- `src/nimPDFio/text/fontwish.nim` picks the font that stands in for a missing one by its style.
- `src/nimPDFio/text/charmaps.nim` loads the character maps that a font refers to.
- `src/nimPDFio/text/cidvalues.nim` reads the width lists of a composite font.
- `src/nimPDFio/text/fontparts.nim` holds what the font modules share.
- `src/nimPDFio/paint/functions.nim` evaluates the functions stored in PDF files.
- `src/nimPDFio/paint/calculator.nim` runs the calculator programs of type 4 functions.
- `src/nimPDFio/paint/color.nim` holds the colour spaces and turns their colours into RGB.
- `src/nimPDFio/paint/spacecache.nim` keeps the colour spaces a reference leads to.
- `src/nimPDFio/paint/cie.nim` turns colours measured by the CIE into the sRGB of screens.
- `src/nimPDFio/paint/cmyk.nim` turns amounts of the four printing inks into RGB.
- `src/nimPDFio/paint/images.nim` turns the samples of an image into pixels that can be drawn.
- `src/nimPDFio/paint/planes.nim` holds an image as cells and halves it as its rows arrive.

### Changing

- `src/nimPDFio/edit/edit.nim` holds an opened file together with its changed and new objects.
- `src/nimPDFio/edit/pages.nim`: picks the pages of an opened file, puts them in another order, leaves others out and turns them.
- `src/nimPDFio/edit/labels.nim`: gives picked pages the labels that they had.
- `src/nimPDFio/edit/outlines.nim`: takes out the bookmarks that led to removed pages.
- `src/nimPDFio/edit/whole.nim`: saves an opened file and its changes as a whole new file.
- `src/nimPDFio/edit/update.nim` writes new, changed and deleted objects behind the bytes of a file.

### Benchmark

- `tools/bench.nim`: Linux benchmark for `nim bench [job substring]`: each job beside the MuPDF call that does the same work, and its Callgrind instructions, when mutool is installed.
- `tools/benchfiles.nim`: deterministic report, map and small-object PDF fixtures for the benchmark.
- `tools/benchlist.js`: MuPDF's side of the drawing jobs, for `mutool run`.
