# nimPDFio: the API

Everything `import nimPDFio` gives you. Written by `nim apidoc` from the doc comments in `src/`: change those, not this page.
For tasks and examples start at [index.md](index.md).

## nimPDFio/content

### `Opacity`

```text
Opacity = object
  fill*, stroke*: float64
```

Fill and stroke alpha values from transparent (0) to opaque (1).

### `Content`

```text
Content = object
```

A page's uncompressed operators and the fonts, opacity pairs, pictures and layers they use, with the page's links. Assignment copies the drawing and any open blocks, but no font file.

### `PdfPath`

```text
PdfPath = object
```

Reusable geometry. Start with `moveTo` or `rect` before drawing a segment.

### `FillRule`

```text
FillRule = enum
  frNonZero, frEvenOdd
```

Count signed crossings or alternate inside and outside at each crossing.

### `LineCap`

```text
LineCap = enum
  capButt, capRound, capSquare
```

Shape of the ends of open strokes and dashes.

### `LineJoin`

```text
LineJoin = enum
  joinMitre, joinRound, joinBevel
```

Shape at the meeting of two segments.

### `PdfColor`

```text
PdfColor = object
```

Device colour with components from 0 to 1 inclusive. The default is black.

### `==`

```text
func `==`(a, b: Content): bool
```

Compares operators, resources, links and open scopes independently of cache layout.

Raises nothing.

### `bytes`

```text
func bytes(c: Content): lent string
```

Borrows the uncompressed PDF content stream. Raises `PdfValueError` inside a `saved` or `layer` block, where the stream is incomplete.

Raises: PdfValueError.

### `fonts`

```text
func fonts(c: Content): set[StandardFont]
```

Returns the standard fonts selected by the stream's text operators.

Raises nothing.

### `faces`

```text
func faces(c: Content): lent seq[FontFace]
```

Borrows the distinct font files in order of first use, starting with F1.

Raises nothing.

### `opacities`

```text
func opacities(c: Content): lent seq[Opacity]
```

Borrows the distinct opacity pairs in stream order, starting with GS1.

Raises nothing.

### `images`

```text
func images(c: Content): lent seq[ImageHandle]
```

Borrows the distinct pictures in order of first use, starting with Im1.

Raises nothing.

### `layers`

```text
func layers(c: Content): lent seq[LayerHandle]
```

Borrows the distinct layers in order of first use, starting with L1.

Raises nothing.

### `saved`

```text
template saved(c: var Content; body: untyped)
```

Saves the current graphics state and restores it on leaving the block, however it is left. A `PdfValueError` leaving it discards the whole block. After `return`, `break` or any other exception, what was drawn stays. `c` is worked out on entering and on leaving, as in every call inside the block. Keep that expression on the same `Content` throughout. A target missing the matching open block raises `PdfValueError` and leaves the original unfinished. A copy made inside the block has the same block open, so ending on the copy succeeds and leaves the original unfinished. The exit error takes precedence over an exception from the body.

### `layer`

```text
template layer(c: var Content; handle: LayerHandle; body: untyped)
```

Puts what the block draws on a layer of the document, from `addLayer`. In a block within another it shows only while both layers do, whichever is the parent in the list. The same layer may be used again, on any page and inside itself.

The block only marks what is drawn and saves no graphics state. A colour, clip or transform set in it stays in force behind it, up to the end of the `saved` block around both, and takes effect while the layer is hidden too. Those calls need a `saved` block here as elsewhere.

The block is left, or discarded with all it drew, as `saved` is, and `c` is worked out as there. The handle is checked by `addPage`, which knows the document. A variable called `layer` hides this template: Nim then says that the block has no type.

### `text`

```text
proc text(c: var Content; x, y: float64; font: StandardFont; size: float64;
          s: string)
```

Draws one line of UTF-8 text in the fill colour with baseline at (x, y). Raises `PdfEncodingError` for an unsupported character and `PdfValueError` for malformed UTF-8, a size outside 0.000001 to 1e12 points or a non-finite coordinate or magnitude above 1e12. On failure `c` stays unchanged.

Raises: PdfValueError.

### `text`

```text
proc text(c: var Content; x, y: float64; font: FontFace; size: float64;
          s: string)
```

Draws one line of UTF-8 text in the fill colour with baseline at (x, y), in the letters of a font file. `addPage` takes the font along, and `finish` writes it into the file once, with only the letters used, so that every viewer shows them and the text can be searched and copied. Characters that the font draws with one glyph, such as the space and U+00A0, are each copied as themselves. An empty text draws nothing.

Each letter stands for itself, from left to right, as `textWidth` measures it. Whether the font may be put into documents is not judged: see `embedding`.

Raises `PdfEncodingError` for a character that the font lacks, `PdfUnsupportedError` for one of a script that runs from right to left or whose letters join or change places, and `PdfValueError` for malformed UTF-8, a `FontFace` without a font, a size outside 0.000001 to 1e12 points or a non-finite coordinate or magnitude above 1e12. On failure `c` stays unchanged. A `saved` block that a `PdfUnsupportedError` leaves keeps what it drew before.

Raises: PdfError, PdfValueError.

### `line`

```text
proc line(c: var Content; x0, y0, x1, y1, width: float64)
```

Strokes a line of the given width between two points in the current stroke colour, which is black until `setStroke`. The dashes, line caps, stroke opacity, clip and transform in force apply too. The width set by `setLine` does not, and stays as it was. Raises `PdfValueError` without changing `c` for non-finite operands, magnitudes above 1e12 or a width below 0.000001 points.

Raises: PdfValueError.

### `fillRect`

```text
proc fillRect(c: var Content; x, y, w, h: float64; color: PdfColor)
```

Fills a rectangle from its lower left corner in `color` and leaves the current fill colour as it was. Components of `color` must be between 0 and 1 inclusive, and each dimension at least 0.000001 points. All numbers must be finite with magnitude at most 1e12. Invalid input raises `PdfValueError` without changing `c`.

Raises: PdfValueError.

### `image`

```text
proc image(c: var Content; handle: ImageHandle; x, y, w, h: float64)
```

Draws a picture of the document, stretched to `w` by `h` points, with its lower left corner at (x, y). The fill opacity, clip and transform in force apply. Each dimension must be at least 0.000001 points. Invalid numbers raise `PdfValueError` without changing `c`. The handle is checked by `addPage`, which knows the document.

Raises: PdfValueError.

### `link`

```text
proc link(c: var Content; x, y, width, height: float64; target: LinkTarget;
          text = "")
```

Lets a click in a rectangle, given by its lower left corner, lead to `target`: a web address (`toWeb`) or a page of the document (`toPage`). `text` tells what the link is to those who cannot see it.

Nothing is drawn, and no viewer is asked to show a box. A clip and a `layer` block do not bear on a link: it works also while the layer is hidden. `addPage` refuses one that lies wholly outside the page, and `finish` one to a page that never came.

Raises `PdfUnsupportedError` while a `transform` or `rotate` is in force, and `PdfValueError` for a coordinate that is not finite or beyond 1e12, a side below 0.000001 points or lost beside such a corner, a target that is none, and a text that is malformed UTF-8 or holds U+001B. On failure `c` stays unchanged.

Raises: PdfUnsupportedError, PdfValueError.

### `moveTo`

```text
proc moveTo(p: var PdfPath; x, y: float64)
```

Starts a new subpath at (x, y).

Raises: PdfValueError.

### `lineTo`

```text
proc lineTo(p: var PdfPath; x, y: float64)
```

Adds a straight segment from the current point to (x, y).

Raises: PdfValueError.

### `curveTo`

```text
proc curveTo(p: var PdfPath; x1, y1, x2, y2, x, y: float64)
```

Adds a cubic Bézier to (x, y) with two control points in traversal order.

Raises: PdfValueError.

### `close`

```text
proc close(p: var PdfPath)
```

Joins the current point to the start of its subpath.

Raises: PdfValueError.

### `rect`

```text
proc rect(p: var PdfPath; x, y, w, h: float64)
```

Adds a closed rectangle. Both dimensions must be at least 0.000001 points.

Raises: PdfValueError.

### `stroke`

```text
proc stroke(c: var Content; p: PdfPath)
```

Outlines the path using the current line style and stroke colour. An empty path draws nothing.

Raises nothing.

### `fill`

```text
proc fill(c: var Content; p: PdfPath; rule = frNonZero)
```

Fills the path, implicitly closing open subpaths. An empty path draws nothing.

Raises nothing.

### `fillStroke`

```text
proc fillStroke(c: var Content; p: PdfPath; rule = frNonZero)
```

Fills and outlines the path in one drawing operation. An empty path draws nothing.

Raises nothing.

### `polyline`

```text
proc polyline(c: var Content; points: openArray[tuple[x, y: float64]])
```

Strokes at least two points, writing directly into the stream in one pass.

Raises: PdfValueError.

### `clip`

```text
proc clip(c: var Content; p: PdfPath; rule = frNonZero)
```

Intersects the clip with the path for the rest of the current `saved` block. Raises `PdfValueError` for an empty path.

Raises: PdfValueError.

### `transform`

```text
proc transform(c: var Content; a, b, u, v, tx, ty: float64)
```

Maps (x, y) to (a*x + u*y + tx, b*x + v*y + ty) in the current coordinate system for the rest of the `saved` block. The scale and turn numbers a, b, u and v are written without rounding, so that a map far from its origin stays in place and a tiny scale stays above zero. Nonzero magnitudes below 1e-38 among those four numbers raise `PdfValueError`.

Raises: PdfValueError.

### `rotate`

```text
proc rotate(c: var Content; degrees: float64; x = 0.0; y = 0.0)
```

Turns what follows in the `saved` block counterclockwise by `degrees` around the point (x, y) of the current coordinate system, so on top of the transforms before it, as `transform` does. A negative angle turns clockwise. Multiples of 90 degrees are written exactly. A non-finite angle, a non-finite point, or a point or a resulting shift with a magnitude above 1e12 raises `PdfValueError`.

Raises: PdfValueError.

### `setLine`

```text
proc setLine(c: var Content; width = 1.0; cap = capButt; join = joinMitre;
             mitreLimit = 10.0)
```

Sets stroke geometry inside `saved`. Zero width is a device hairline. The mitre limit is a ratio of at least one.

Raises: PdfValueError.

### `setDash`

```text
proc setDash(c: var Content; lengths: openArray[float64]; phase = 0.0)
```

Sets alternating dash and gap lengths inside `saved`. An empty array restores solid lines. Lengths and phase must be non-negative and a non-empty array must have a positive length after rounding.

Raises: PdfValueError.

### `grey`

```text
func grey(value: float64): PdfColor
```

Makes a grey from black (0) to white (1). Checked when selected.

Raises nothing.

### `rgb`

```text
func rgb(r, g, b: float64): PdfColor
```

Makes a red, green, blue colour. Components are checked when selected.

Raises nothing.

### `cmyk`

```text
func cmyk(cyan, magenta, yellow, black: float64): PdfColor
```

Makes a process colour. Components are checked when selected.

Raises nothing.

### `setFill`

```text
proc setFill(c: var Content; color: PdfColor)
```

Sets the fill and text colour inside `saved`. Components must be from 0 to 1 inclusive.

Raises: PdfValueError.

### `setStroke`

```text
proc setStroke(c: var Content; color: PdfColor)
```

Sets the stroke colour inside `saved`. Components must be from 0 to 1 inclusive.

Raises: PdfValueError.

### `setOpacity`

```text
proc setOpacity(c: var Content; fill = 1.0; stroke = 1.0)
```

Sets both opacities inside `saved`. Values outside the range from 0 to 1 inclusive raise `PdfValueError`. Each omitted value defaults to fully opaque.

Raises: PdfValueError.

## nimPDFio/doc/annotations

### `Annotation`

```text
Annotation = object
  id*: PdfRef                ## Its number is 0 when it is written in the list itself.
  dict*: PdfDict             ## Its entries as written, also those that have no field here.
  kind*: AnnotationKind
  subtype*: string ## The name that the file gives the kind, also when that is `akOther`. Empty when
                   ## it gives none (`anKindMissing`).
  box*: Option[PdfBox] ## In the page's units, like `cropBox`. None when the file gives no usable one
                       ## (`anBoxWrong`), and without that fault when the box has no area, as an invisible
                       ## signature has.
  areas*: seq[Quad] ## Where in the box a link reacts, or which text is marked. Empty means all of it.
                    ## The corners stand in order around the edge, whichever order the file has.
  flags*: set[AnnotationFlag] ## Empty when the file's `/F` is no whole number, which is no fault.
  target*: Target            ## Where a click leads. `tgNone` without faults is nowhere.
  appearance*: AppearanceState ## Tells of the look alone: `box` and `flags` can still keep it from showing.
  contents*: string ## What is written in it (`/Contents`), in valid UTF-8, with the line ends of the
                    ## file: CR, LF or CR LF.
  author*: string ## Who made it (`/T`), in valid UTF-8. Empty for a form field (`akWidget`), where
                  ## `/T` is the name of the field.
  modified*: DocumentDate ## When it was last changed (`/M`). The format allows any text, so one without a
                          ## `date` is no fault.
  color*: Option[Rgb] ## `/C`, converted from grey, RGB or CMYK. None when the file gives no colour, as
                      ## with an empty `/C`, and when `/C` is anything else than 1, 3 or 4 numbers from 0
                      ## to 1 (`anColorWrong`).
  field*: string ## The full name of the form field, for `akWidget`: the `/T` of each level from the
                 ## root down, joined by dots, in valid UTF-8. A dot within a `/T` stays as written, and
                 ## an empty `/T` between others leaves two dots.
                 ## Empty for other kinds, and when no level has a `/T`.
                 ## With `anNameWrong` the levels above are missing: only those next to the field stand.
  faults*: set[AnnotationFault] ## What was wrong with it. Empty for a sound one. What is wrong with `target` is in
                                ## the faults of that.
```

One thing that stands on a page. Construct with `annotations`.

### `annotations`

```text
proc annotations(r: var PdfReader; pages: PdfPages; names: var PdfNames;
                 page: PdfPage): seq[Annotation]
```

Lists the annotations of a page in the order in which they are painted, hidden ones too. `pages`, `names` and `page` must belong to the same reader. Use one `names` for all pages of a file, so that its named places are read once. What is wrong with an annotation is told by its `faults`, and the usable rest is there all the same. An entry of `/Annots` that is no dictionary, or cannot be read, is left out with the note `nkAnnotationList`, and so is an `/Annots` that is no array. One that is listed twice is there twice. Raises `PdfLimitError` when the list with its texts and field names and all that was looked up for it exceeds `maxTargetBytes`, or when that is so for its targets and the named places of the file. An annotation in the page counts like one behind a reference. A referenced list is not counted again, and one listed twice is counted twice. Each call starts that count anew. Raises `PdfSyntaxError` when a target needs the catalog and the file has none, and `PdfUnsupportedError` like `lookUp`.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

## nimPDFio/doc/annotwalk

### `AnnotationFault`

```text
AnnotationFault = enum
  anBoxWrong = "its place on the page is missing or is not four numbers",
  anKindMissing = "the file does not say of what kind it is",
  anAreasWrong = "the areas in its box are not wholly usable",
  anStateWrong = "the file gives no usable picture of how it looks", anTextWrong = "what is written in it, its author, date or field name is not readable text",
  anColorWrong = "its colour is not one, three or four numbers from 0 to 1",
  anNameWrong = "the name of its field goes in a circle or has too many levels"
```

What was wrong with an annotation. The text says it to a user.

### `AnnotationFlag`

```text
AnnotationFlag = enum
  afInvisible,              ## Hides an annotation of a kind that the viewer does not know.
  afHidden,                 ## Neither shown nor printed.
  afPrint,                  ## Printed. Without it an annotation shows on the screen only.
  afNoZoom,                 ## Keeps its size at any zoom.
  afNoRotate,               ## Stays upright on a turned page.
  afNoView,                 ## Not shown on the screen, but it can be printed.
  afReadOnly,               ## Does not react to the user.
  afLocked,                 ## Cannot be moved, changed or deleted.
  afToggleNoView,           ## `afNoView` is reversed while the mouse is over it.
  afLockedContents           ## Its text cannot be changed.
```

What `/F` says, in the order of its bits.

### `AnnotationKind`

```text
AnnotationKind = enum
  akOther = "",             ## A kind without a value here, or none given.
  akText = "Text", akLink = "Link", akFreeText = "FreeText", akLine = "Line",
  akSquare = "Square", akCircle = "Circle", akPolygon = "Polygon",
  akPolyLine = "PolyLine", akHighlight = "Highlight", akUnderline = "Underline",
  akSquiggly = "Squiggly", akStrikeOut = "StrikeOut", akCaret = "Caret",
  akStamp = "Stamp", akInk = "Ink", akPopup = "Popup",
  akFileAttachment = "FileAttachment", akWidget = "Widget", akRedact = "Redact",
  akWatermark = "Watermark"
```

`$` gives the `/Subtype`.

### `AppearanceState`

```text
AppearanceState = enum
  asNone,                   ## No usable one, or a popup, which never has one.
  asOff,                    ## The state `/Off` without a picture, as of a box that is not ticked.
  asPainted                  ## A picture.
```

Which look the file gives an annotation.

## nimPDFio/doc/bookmarks

### `Bookmark`

```text
Bookmark = object
  title*: string             ## Valid UTF-8, with any line ends it has. Empty when the file gives no usable one.
  level*: int ## 0 for the outermost ones. A bookmark stands below the nearest one before it whose
              ## level is one less.
  isOpen*: bool              ## Whether the bookmarks below it show before anybody opens it.
  bold*: bool                ## Whether the title is drawn bold.
  italic*: bool              ## Whether the title is drawn italic.
  color*: Option[Rgb]        ## Of the title. None when the file gives no usable one.
  target*: Target            ## Where it leads.
```

One line of the list. Construct with `bookmarks`.

### `bookmarks`

```text
proc bookmarks(r: var PdfReader; pages: PdfPages): seq[Bookmark]
```

Lists the bookmarks from the catalog's `/Outlines` in the order in which a viewer shows them when all are open. Empty when the file has none. `pages` must belong to the same reader. Only `/First` and `/Next` are followed, and each bookmark is listed once. A chain ends where it leads to one listed before or to something that is no bookmark: what would follow there cannot be reached, and the rest of the list goes on. A bookmark at a 0-based level at or past `maxDepth` is left out. An unusable title, colour, style or open state counts as absent. Each of these adds a note, but for a null or missing object, which ends a chain like no entry at all. What is wrong with a target is told by its `faults`, and the bookmark is there all the same. Raises `PdfLimitError` when the list with all that was looked up for it exceeds `maxTargetBytes`, or when that is so for its targets, `PdfSyntaxError` when the file has no catalog, and `PdfUnsupportedError` like `lookUp`.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

## nimPDFio/doc/catalog

### `PdfCatalog`

```text
PdfCatalog = object
  id*: PdfRef                ## Its number is 0 when the catalog stands in the trailer itself.
  dict*: PdfDict
```

The document catalog.

### `catalog`

```text
proc catalog(r: var PdfReader): PdfCatalog
```

Returns the catalog that the trailer's `/Root` leads to. One without `/Type /Catalog` is taken when it has pages, with a note. When `/Root` leads to no catalog, every object is searched for one by its `/Type`, at each call, and the one found is noted. If the search meets a wrong entry, which has the file scanned, `/Root` is followed again, as the object it names may have been hidden. Raises `PdfSyntaxError` when the file has no catalog, and `PdfLimitError` when the one `/Root` names exceeds a limit.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

## nimPDFio/doc/info

### `PdfVersion`

```text
PdfVersion = object
  major*, minor*: int
```

A version of the PDF format, such as 1.7. 0.0 when a file states none.

### `DocumentDate`

```text
DocumentDate = object
  date*: Option[PdfDate] ## None when the text is empty or is no date. Import `nimPDFio/textstring` to name
                         ## its type.
  text*: string              ## The text as written, in valid UTF-8. Empty when absent.
```

A date as a file states it.

### `InfoField`

```text
InfoField = enum
  ifTitle = "title", ifAuthor = "author", ifSubject = "subject",
  ifKeywords = "keywords", ifCreator = "creator", ifProducer = "producer",
  ifCreated = "created", ifModified = "modified"
```

A field that a file can give in `/Info`, in its XMP packet or in both.

### `DocumentInfo`

```text
DocumentInfo = object
  title*: string
  author*: string            ## Several authors of the XMP packet stand with semicolons between them.
  subject*, keywords*: string
  creator*: string           ## The program that made the document the PDF was made from.
  producer*: string          ## The program that made the PDF.
  created*, modified*: DocumentDate
  language*: string          ## The catalog's `/Lang`, such as `en-US`. It is not checked.
  version*: PdfVersion       ## The higher of the header's and the catalog's.
  origins*: array[InfoField, InfoPlace] ## Which place each field was taken from.
  claims*: seq[StandardClaim] ## The standards that the file claims to follow, those of the packet first. Nothing
                              ## has checked whether it does.
```

What a file says about itself. Every text is valid UTF-8, and empty when the file gives none.

### `$`

```text
func `$`(version: PdfVersion): string
```

Writes the version as a file does, such as `1.7`.

Raises nothing.

### `&lt;`

```text
func `<`(a, b: PdfVersion): bool
```

True when `a` is an older version than `b`.

Raises nothing.

### `&lt;=`

```text
func `<=`(a, b: PdfVersion): bool
```

True when `a` is `b` or an older version.

Raises nothing.

### `xmpPacket`

```text
proc xmpPacket(r: var PdfReader): string
```

Returns the bytes of the file's XMP packet as they stand, with the filters of its stream undone and decrypted: XML in the encoding that the file chose. Empty when the catalog has no `/Metadata`. `parseXmp` of `nimPDFio/doc/xmp` reads its fields and tells its faults one by one. The packets of single pages and images are not looked for.

Unpacks the stream at each call. One that cannot be read, such as one beyond `maxDecodedStreamBytes` or with an unknown filter, gives nothing and is noted. One whose packed data is damaged gives the bytes before the damage, with `nkDataDamaged`. A file without a catalog is noted like by `documentInfo`, which tells when `PdfUnsupportedError` is raised.

Raises: PdfError, PdfUnsupportedError.

### `documentInfo`

```text
proc documentInfo(r: var PdfReader): DocumentInfo
```

Returns what the file says about itself: the entries of the `/Info` dictionary that the newest trailer names, the fields of the XMP packet that the catalog's `/Metadata` leads to, the catalog's language, and the version. An `/Info` that only an older trailer names does not count. None of it is checked against the file.

Each field is that of `/Info`, as viewers show it. Where `/Info` has none, or blanks alone, it is the packet's, and `origins` tells which. Where the two say different things, a note such as `nkTitleDiffers` names the field, and nothing is corrected. These count as the same: texts that differ only in blanks at the ends or in the kind and number of blanks and line ends between words; the authors of the packet and one text that has their names in the same order, joined by commas, semicolons, `&` or `and`, a name in double quotes or not; and dates that are the same as far as both are written, whatever their zones: `D:20240315` is any moment of that day. When one of two dates tells no zone, their fields are compared as they stand.

`claims` has what the packet says of PDF/A, PDF/UA and PDF/X, and what older files say in the `/GTS_PDFA1Version` and `/GTS_PDFXVersion` of `/Info`. When both places claim one standard differently, both claims are listed, with a note.

A text or date of `/Info` that is no string is left out, and does not differ from what the packet says. A date that is none, such as one in a month 13, is given as its text alone and never as another date. `parsePdfDate` in `nimPDFio/textstring` tells which spellings are read. All of this is noted, as are an `/Info` that is no dictionary, a packet that cannot be read or has a fault, a version that is none, and a file without a catalog, which has neither a language nor a packet. A catalog beyond a limit is noted under the object `/Root` names; without a usable `/Root`, under 0. What is absent or null is not noted.

Each call unpacks and reads the packet again, however large, so keep the result. An object beyond a limit counts as null, with a note. Raises `PdfUnsupportedError` when an object it needs, other than the packet, lies in an object stream with a filter that `decoded` refuses.

Raises: PdfError, PdfUnsupportedError.

## nimPDFio/doc/infojoin

### `InfoPlace`

```text
InfoPlace = enum
  ipNowhere = "nowhere", ipInfo = "/Info", ipPacket = "the XMP packet"
```

Where a file says something about itself.

### `Standard`

```text
Standard = enum
  stPdfA = "PDF/A",         ## For archives.
  stPdfUa = "PDF/UA",       ## For readers of any ability.
  stPdfX = "PDF/X"           ## For print shops.
```

A standard that narrows what a PDF file may hold.

### `StandardClaim`

```text
StandardClaim = object
  standard*: Standard
  name*: string ## What is claimed, such as `PDF/A-2b`, `PDF/UA-1` or `PDF/X-4`. Put together from
                ## `part` and `level` for the packet's PDF/A and PDF/UA, else as the file writes it.
  part*: string ## The part of PDF/A or PDF/UA, such as `2`. Empty for PDF/X, and for a name in
                ## `/Info` that is not of the form `PDF/A-1b:2005`.
  level*: string             ## The level of PDF/A in capitals, such as `B`. Part 4 may have none.
  places*: set[InfoPlace]    ## Both when `/Info` and the packet claim the same.
```

A standard that a file says it follows. Nothing has checked whether it does.

## nimPDFio/doc/layers

### `PdfLayer`

```text
PdfLayer = object
  id*: PdfRef                ## The object that marked content names.
  name*: string              ## Valid UTF-8. Empty when the file gives no usable name.
  on*: bool
  locked*: bool              ## A viewer should not let the reader switch it.
  radioGroups*: seq[int]     ## Indices into `PdfLayers.radioGroups`.
  entry*: int = -1           ## Index into `PdfLayers.panel`, or -1 when it is not shown there.
```

One layer, with its state in the default configuration.

### `PanelEntry`

```text
PanelEntry = object
  layer*: LayerId = -1'i32   ## `NoLayer` for a label.
  label*: string             ## Valid UTF-8. Empty for a layer.
  parent*: int = -1          ## Index of the entry it stands below, or -1.
```

One line of a layer panel: a layer, or a label without one.

### `PdfLayers`

```text
PdfLayers = object
  list*: seq[PdfLayer]       ## A `LayerId` is an index into it.
  panel*: seq[PanelEntry]    ## From top to bottom, so a parent comes before its children.
  radioGroups*: seq[seq[LayerId]] ## At most one layer of each should be on.
  configs*: seq[string]      ## Names of the configurations besides the default one. Empty for one without a name.
```

The layers of a file. Construct with `layers`.

### `LayerOp`

```text
LayerOp = enum
  loLayer,                  ## The switch of one layer.
  loAll,                    ## Whether all earlier steps it names are true.
  loAny,                    ## Whether at least one of them is.
  loNot                      ## Whether the one earlier step it names is false.
```

What a step of a `LayerRule` looks at.

### `LayerStep`

```text
LayerStep = object
  op*: LayerOp
  layer*: LayerId = -1'i32   ## For `loLayer` only.
  first*, count*: int32      ## For the others, a range of `LayerRule.args`.
```

One step of a `LayerRule`.

### `LayerRule`

```text
LayerRule = object
  steps*: seq[LayerStep]     ## Each names only steps before it.
  args*: seq[int32]          ## Indices into `steps`.
```

When something marked with an `/OC` entry shows. The last step decides. Without any step, as by default, it always shows. Construct with `layerRule`.

### `[]`

```text
func `[]`(layers: PdfLayers; id: LayerId): lent PdfLayer
```

Borrows a layer. `id` must come from the same file and not be `NoLayer`.

Raises nothing.

### `states`

```text
func states(layers: PdfLayers): seq[bool]
```

Returns which layers are on by default, one state per `LayerId`.

Raises nothing.

### `layers`

```text
proc layers(r: var PdfReader; pages: PdfPages; look: openArray[int]): PdfLayers
```

Lists the layers of a file, each once: those of `/OCProperties` in its order, then the unlisted ones that the pages numbered in `look`, from 0, use. These are found in the resources of the pages and of the form XObjects drawn there. They are on, not locked and not in the panel, and there is one note for all of them. No content is read. With an empty `look` nothing is searched. States, locks, panel and radio groups are those of the default configuration. `/AS` and `/Usage` are not read: states that a viewer sets by itself for zoom, print or export are not applied. What cannot be used is left out with a note. `pages` must come from the same reader. Raises `PdfSyntaxError` when the file has no catalog, `PdfError` when there is no such page, and `PdfLimitError` beyond `maxLayers`, `maxLayerDepth` levels of `/Order`, `maxLayerTextBytes`, or a limit in the lists of `/OCProperties`.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

### `layers`

```text
proc layers(r: var PdfReader): PdfLayers
```

Lists the layers of a file and searches all its pages for unlisted ones. Raises like `readPages` too.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

### `layerRule`

```text
proc layerRule(r: var PdfReader; layers: PdfLayers; oc: PdfObject;
               holder = 0'i32): LayerRule
```

Reads the value of an `/OC` entry, or of the entry of `/Properties` that marked content names: a layer, or a membership dictionary with `/VE` or with `/P` and `/OCGs`. Pass it as written, since only the reference tells which layer it is. `layers` must come from the same reader. Notes on a value that is written in place have the number `holder`, that of the object it stands in. `/VE` wins over `/P`, unless nothing in it can be used. What cannot be used, and a layer that `layers` lacks, is left out with a note. When nothing is left, and for a null, the rule always shows. Raises `PdfLimitError` for an expression of more than `maxLayerDepth` levels.

Raises: PdfError, PdfUnsupportedError.

### `visible`

```text
func visible(rule: LayerRule; states: openArray[bool]): bool
```

Tells whether content under this rule shows when the layers are switched as `states` says, one per `LayerId`. A layer beyond the end of `states` is off.

Raises nothing.

## nimPDFio/doc/mapread

### `mapPositions`

```text
proc mapPositions(r: var PdfReader; page: PdfPage): seq[MapPosition]
```

Returns the position of every map on the page: first those of the viewports in `/VP` that have a geospatial measure (`mfIso`), then those of the page's `/LGIDict` (`mfTerraGo`), each form in the file's order. A file can state one map in both forms, and then both are returned. `page` must come from the same reader.

A sheet often has an inset that lies on the main map, and where viewports overlap, the last one that contains a point is the one that counts there.

Page points and the frame are in the page's own units, as its boxes and its drawing are. UserUnit is not applied. `MapPosition` tells what the numbers of the world points are in each form. Nothing is converted, and neither the range of the numbers nor the spread of the points is checked. A key that is there and gives nothing usable is noted.

`/LPTS` and `/Bounds` are places in a unit square, in which (0, 0) is the first corner of `/BBox` as written and (1, 1) the second.

A viewport's map needs a usable `/BBox`, `/GPTS` and `/LPTS`, with three control points at least. Without them it is left out, and nothing stands in for a list that is missing or cannot be read. A control point without a usable partner is left out.

A map in `/LGIDict` has `/Neatline` as its frame, or the page's crop box when the key is absent. A `/Neatline` that is there needs three corners at least, all usable. With `/CTM` the control points are the corners of the frame, and the map is left out when the CTM is not six numbers of an invertible matrix, whatever else the dictionary holds. `/Registration` counts only when the key `/CTM` is absent, and then needs three usable points. Numbers may be written as strings.

Raises `PdfLimitError` when an object the maps need exceeds a limit, and when all of them together exceed `maxMapBytes`.

Raises: PdfError, PdfLimitError, PdfUnsupportedError.

## nimPDFio/doc/pagelabels

### `PageLabels`

```text
PageLabels = object
  texts*: seq[string] ## One for each page, in order, as valid UTF-8. The file may give several pages the
                      ## same one, or an empty one.
  fromFile*: bool ## Whether the file says how to label any of its pages. When it does not, the texts
                  ## are "1", "2", "3" and so on.
```

What a viewer shows as the numbers of the pages. Construct with `pageLabels`.

### `pageLabels`

```text
proc pageLabels(r: var PdfReader; pages: PdfPages): PageLabels
```

Returns what a viewer shows as the number of each page, from the catalog's `/PageLabels`. `pages` must belong to the same reader. The ranges of the file may stand in any order. Of two for one page the later one counts. Pages before the first range are numbered from 1. After Z come AA and BB, and Roman numbers have an M for each thousand. A page whose number is below 1 has the prefix of its range alone. A range that cannot be used is left out, and an unusable prefix, style or start counts as absent. A label longer than `maxPageLabelBytes` gives way to the plain number of the page, counted from 1. Each of these adds a note, and so does a second range for one page. A negative or non-whole page index adds a note. A range that starts at or past the page count adds none, nor does a null or missing `/PageLabels`. Raises `PdfLimitError` when the labels with all that was looked up for them exceed `maxTargetBytes`, `PdfSyntaxError` when the file has no catalog, and `PdfUnsupportedError` like `lookUp`.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

## nimPDFio/doc/pages

### `PdfBox`

```text
PdfBox = object
  left*, bottom*, right*, top*: float64
```

A rectangle in the page's own units, with `left < right` and `bottom < top`.

### `PdfPage`

```text
PdfPage = object
  id*: PdfRef                ## Its number is 0 when the page stands in the page tree itself.
  dict*: PdfDict             ## The page's own entries as written, without inherited ones.
  mediaBox*: PdfBox
  cropBox*: PdfBox           ## The part a viewer shows. Every box lies within the media box.
  bleedBox*, trimBox*, artBox*: PdfBox
  rotation*: int             ## Clockwise turn for display: 0, 90, 180 or 270 degrees.
  userUnit*: float64         ## Size of one unit in points (1/72 inch).
  resources*: PdfDict        ## The page's own or inherited ones. Empty when it has none.
  resourcesId*: PdfRef ## The object that `resources` were read from, on the page or on the node that it
                       ## inherits them from. Its number is 0 when they are written in place, or absent.
  contents*: seq[PdfRef]     ## The streams that together, in order, draw the page.
```

One page. Construct with `page`.

### `PdfPages`

```text
PdfPages = object
```

The order of a file's pages. Construct with `readPages`.

### `readPages`

```text
proc readPages(r: var PdfReader): PdfPages
```

Walks the page tree once and returns its pages in order. Reads each page's dictionary, but neither its resources nor its contents. `/Count` is not relied on. A dictionary with `/Type /Page` is a page unless it has kids and no contents. Kids of that page, and the `/Contents` of a node, are left out with a note. Whatever is no page or node, and a node met a second time, is left out with a note, so a file without a usable tree has no pages. A page or node written inside the tree is noted under the nearest numbered node above it, or else under the catalog, or under 0 when the catalog has no number either. One note then stands for all faults of that kind there. Raises `PdfSyntaxError` when the file has no catalog, and `PdfLimitError` beyond `maxPages` pages, `maxPageTreeDepth` levels of nodes or another limit.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

### `pageCount`

```text
func pageCount(pages: PdfPages): int
```

Returns the number of pages found, whatever number the file claims.

Raises nothing.

### `find`

```text
func find(pages: PdfPages; id: PdfRef): int
```

Returns the number, from 0, of the page that is object `id`, or -1 when no page is. Of a page that is listed twice it is the first. Takes the same time for any file.

Raises nothing.

### `page`

```text
proc page(r: var PdfReader; pages: PdfPages; i: int): PdfPage
```

Returns page `i`, counted from 0. `pages` must come from the same reader. Resources, media box, crop box and rotation come from the page or the nearest node above it that has them. A value that cannot be used is noted and counts as absent. Without a media box the page is Letter, with a note. The crop box defaults to the media box, and the bleed, trim and art box to the crop box. Raises `PdfError` when there is no page `i`, and `PdfLimitError` when an object the page needs exceeds a limit.

Raises: PdfError, PdfLimitError, PdfUnsupportedError.

### `displaySize`

```text
func displaySize(page: PdfPage): PageSize
```

Returns the width and height in points (1/72 inch) of the page as a viewer shows it, cut to the resolved crop box and adjusted for rotation and userUnit. `addPage` raises `PdfValueError` for a side outside 0.000001 to 1e12 points.

Raises nothing.

### `toPixels`

```text
func toPixels(page: PdfPage; scale = 1.0): Matrix
```

Returns the matrix from the page's own coordinates, those of `cropBox` and of annotations, to pixels, `scale` pixels a point. The origin is the top left corner of the page as a viewer shows it, cut to `cropBox`, turned by `rotation` and with units of `userUnit` points, and y increases downwards. Raises `ValueError` unless `scale` times `userUnit` is finite and above 0.

Raises: ValueError.

## nimPDFio/doc/targets

### `FilePlace`

```text
FilePlace = object
  file*: string ## The file's name as written, with `/` between folders. Valid UTF-8 when the file
                ## gives it as Unicode, and otherwise the bytes that stand there.
  page*: Option[int]         ## Counted from 0. None when only `name` can tell it.
  name*: string              ## The bytes of a name to look up in that file. Empty for a `page`.
  place*: PagePlace ## The part of that page to show. The default, which leaves the window as it is, when
                    ## there is no usable view (`tfViewWrong`) and when `name` tells the place.
```

A place in another PDF file.

### `TargetFault`

```text
TargetFault = enum
  tfPlaceWrong = "the place is no array that begins with a page",
  tfNameUnknown = "the file has no place of this name",
  tfPageGone = "the page is not among the pages of the file",
  tfViewWrong = "the way to show the page is missing, unknown or incomplete",
  tfNumberWrong = "a number of the place is not usable and counts as left out",
  tfActionWrong = "the action lacks its kind or what that kind needs",
  tfActionUnknown = "the action is of a kind that is not read",
  tfFileWrong = "the file to open is not named", tfBaseWrong = "the web address is relative, and the file gives no usable base for it"
```

What was wrong with a target. The text says it to a user.

### `TargetKind`

```text
TargetKind = enum
  tgNone,                   ## Nowhere. Without a fault, there was neither a `/Dest` nor an `/A`.
  tgPage,                   ## A page of this file.
  tgFile,                   ## A place in another file.
  tgWeb,                    ## A web address.
  tgNamed,                  ## A command to the viewer, such as `NextPage`.
  tgLaunch,                 ## A program to start, or a file to open with its program.
  tgScript                   ## JavaScript, also as a `javascript:` address. It is not read.
```

What kind of place a `Target` leads to.

### `Target`

```text
Target = object
  faults*: set[TargetFault] ## What was wrong with it. Empty for a sound one. Without a usable view it holds
                            ## `tfViewWrong`, and the place is then the default, whose `pvXyz` without numbers
                            ## does not come from the file.
  case kind*: TargetKind
  of tgNone:
    name*: string ## The bytes of what a fault is about: the name of the place, or else the kind of
                  ## the action. Empty when it has none.
  of tgPage:
    page*: Option[int]       ## Counted from 0. None when the page is gone.
    place*: PagePlace
  of tgFile:
    other*: FilePlace
  of tgWeb:
    address*: string         ## The bytes that stand there, joined with the file's base.
  of tgNamed:
    command*: string
  of tgLaunch:
    program*: string         ## Named as in `FilePlace.file`.
  of tgScript:
    nil
```

Where a link or a bookmark leads. Construct with `target`.

### `PdfNames`

```text
PdfNames = object
```

The named places of one file and the base of its web addresses. Starts empty, and `target` reads each of them once, when it first needs it. Use one for all targets of a file.

### `target`

```text
proc target(r: var PdfReader; pages: PdfPages; names: var PdfNames;
            dict: PdfDict): Target
```

Tells where a bookmark or a link leads, from its dictionary. `/Dest` counts before `/A`. `pages` and `names` must belong to the same reader. What is wrong is told by `faults`, and the usable rest is there all the same: a page without a usable view is shown as it is, and one that is gone never becomes another page. A fault in the lists of named places is noted once, in the reader's `notes`. Of an action only what stands in it is told: its `/Next` is not followed. An object beyond a limit counts as null, with a note. Raises `PdfLimitError` when all that was looked up for `names` exceeds `maxTargetBytes`, `PdfSyntaxError` when the file has no catalog, and `PdfUnsupportedError` like `lookUp`. `annotations` starts that count anew, except for the lists of named places.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

## nimPDFio/document

### `PdfDocument`

```text
PdfDocument = object
```

Owns a file writer, shared resource references and one unfinished page tree node per level. Start with `initPdfDocument` and write at least one page before `finish`. Using a document before initialization raises `AssertionDefect`.

### `mm`

```text
func mm(value: float64): float64
```

`value` millimetres in points, for places and lengths on a page.

Raises nothing.

### `inch`

```text
func inch(value: float64): float64
```

`value` inches in points, for places and lengths on a page.

Raises nothing.

### `millimetres`

```text
func millimetres(width, height: float64): PageSize
```

The page size of `width` by `height` millimetres.

Raises nothing.

### `inches`

```text
func inches(width, height: float64): PageSize
```

The page size of `width` by `height` inches.

Raises nothing.

### `PageA0`

```text
PageA0 = (width: 2383.9370078740158, height: 3370.393700787402)
```

ISO 216 A0, upright, as are all the named sizes.

### `PageA1`

```text
PageA1 = (width: 1683.7795275590552, height: 2383.9370078740158)
```

ISO 216 A1.

### `PageA2`

```text
PageA2 = (width: 1190.5511811023623, height: 1683.7795275590552)
```

ISO 216 A2.

### `PageA3`

```text
PageA3 = (width: 841.8897637795276, height: 1190.5511811023623)
```

ISO 216 A3.

### `PageA4`

```text
PageA4 = (width: 595.2755905511812, height: 841.8897637795276)
```

ISO 216 A4.

### `PageA5`

```text
PageA5 = (width: 419.52755905511816, height: 595.2755905511812)
```

ISO 216 A5.

### `PageA6`

```text
PageA6 = (width: 297.6377952755906, height: 419.52755905511816)
```

ISO 216 A6.

### `PageB4`

```text
PageB4 = (width: 708.6614173228347, height: 1000.6299212598426)
```

ISO 216 B4, not the larger Japanese one.

### `PageB5`

```text
PageB5 = (width: 498.8976377952756, height: 708.6614173228347)
```

ISO 216 B5, not the larger Japanese one.

### `PageLetter`

```text
PageLetter = (width: 612.0, height: 792.0)
```

US Letter, 8.5 by 11 inches.

### `PageLegal`

```text
PageLegal = (width: 612.0, height: 1008.0)
```

US Legal, 8.5 by 14 inches.

### `PageTabloid`

```text
PageTabloid = (width: 792.0, height: 1224.0)
```

US Tabloid, 11 by 17 inches.

### `landscape`

```text
func landscape(size: PageSize): PageSize
```

The size lying down: the longer side as the width, whichever way `size` stood.

Raises nothing.

### `initPdfDocument`

```text
proc initPdfDocument(title = ""; compressionLevel: range[0 .. 9] = 1): PdfDocument
```

Starts a PDF 1.7 document. Encodes a nonempty UTF-8 title as PDFDocEncoding or UTF-16BE. Malformed UTF-8 or U+001B raises `PdfValueError`. `compressionLevel` controls how hard page content, font files and the pixels of `addImage`, and of the PNG files that `addPng` unpacks, are packed with Flate. Level 0 writes them as given. Level 1 is the fastest compression and the default. Higher levels take longer and usually give a smaller file.

Raises: PdfValueError.

### `initPdfDocument`

```text
proc initPdfDocument(title = ""; creationDate: DateTime;
                     compressionLevel: range[0 .. 9] = 1): PdfDocument
```

Starts a document that says when it was made, for example `initPdfDocument(creationDate = now())` with `now` from std/times. Writes the instant in UTC through seconds (`D:...Z`). The zone is not kept. An unset date, a UTC year outside 0 to 9999, or invalid title text raises `PdfValueError`. `compressionLevel` sets how hard page content, font files and the pixels of `addImage`, and of the PNG files that `addPng` unpacks, are packed with Flate, from 0 (as given) through 1 (fastest, the default) to 9 (slowest, usually smallest).

Raises: PdfValueError.

### `setInfo`

```text
proc setInfo(d: var PdfDocument; authors: seq[string] = @[]; subject = "";
             keywords = ""; creator = ""; language = "";
             modified = default(DateTime))
```

Says what the file is about, at any time before `finish`. What is left out, or empty, stays as it was, so a later call changes only what it names. The title is the one given to `initPdfDocument` or `initReport`; the packet carries it. `authors` holds one name an entry; blank ones are dropped. `creator` names the program that made the document. `language` is a tag such as `de-CH`: 2 or 3 letters, or `x` or `i` with a subtag; each later one is 1 to 8 letters or digits, the last at least 2, or 1 after `x`; one after a one-letter subtag other than `x` has at least 2. `modified` is the date of the last change, written in UTC. It is not compared with the date of making.

`finish` writes the fields to `/Info` and the language to the catalog. When anything beside the title was set, it writes an XMP packet that says the same.

Raises `PdfValueError`, naming the field, and changes nothing, for text that is not UTF-8 or holds U+001B; with a packet to write, also for U+0000 to U+0008, U+000B, U+000C, U+000E to U+001F, U+FFFE and U+FFFF, which XML cannot hold; for a `language` that is no such tag; and for a `modified` whose year in UTC is outside 0 to 9999. A call after `finish` is a programming error.

Raises: PdfValueError.

### `addJpeg`

```text
proc addJpeg(d: var PdfDocument; bytes: sink string): ImageHandle
```

Writes a JPEG file's bytes into the document at once and unchanged, and returns the handle that `Content.image` draws it by. Grey, colour and CMYK files are accepted, baseline or progressive. Only the headers are read: a file cut or damaged after them is written as it is.

Raises `PdfValueError` before anything is written when the bytes are no JPEG, and `PdfUnsupportedError` when they are one of a kind that is not supported. Adding a picture after `finish` is a programming error. A last use of a local `bytes` is moved, not copied. A variable of a module needs `move`. Read width and height with `jpegInfo` of `nimPDFio/images/dct` before the bytes are given away: the handle does not carry them.

Raises: PdfUnsupportedError, PdfValueError.

### `addImage`

```text
proc addImage(d: var PdfDocument; width, height, channels: int;
              pixels: sink string; alpha: sink string = ""): ImageHandle
```

Writes a picture into the document at once and returns the handle that `Content.image` draws it by. `pixels` holds one byte for each of the `channels`, 1 for grey or 3 for RGB, of each pixel: rows from the top, pixels from the left, no padding. `alpha` holds one byte a pixel in the same order, from transparent (0) to opaque (255). An empty `alpha` means opaque. A mask with bytes is checked: it must be one byte a pixel. Both are packed at the document's compression level if the file shrinks.

Raises `PdfValueError` before anything is written for a width or height below 1, another number of channels, pixels of another length than the picture needs, or a mask with bytes of another length. Adding a picture after `finish` is a programming error. A last use of a local is moved, not copied. A variable of a module needs `move`.

Raises: PdfValueError.

### `addPng`

```text
proc addPng(d: var PdfDocument; bytes: sink string;
            maxPixelBytes: Natural = 262144 * 1024): ImageHandle
```

Writes the picture of a PNG file into the document at once and returns the handle that `Content.image` draws it by. Every colour type and depth is accepted. Without transparency and interlacing the packed rows are written unchanged. Otherwise they are unpacked and written as `addImage` does, with 8 bits a channel. Such a picture may take `maxPixelBytes` bytes unpacked, one for each channel and the alpha of each pixel: a small file can hold a huge one.

Raises `PdfValueError` before anything is written when the bytes are no PNG file, are cut, have a header, palette or chunks that do not fit, or unpack to too much. Rows that are written unchanged are not unpacked to look for damage. Adding a picture after `finish` is a programming error. A last use of a local `bytes` is moved, not copied. A variable of a module needs `move`. Read width and height with `pngInfo` of `nimPDFio/images/png` before the bytes are given away: the handle does not carry them.

Raises: PdfLimitError, PdfUnsupportedError, PdfValueError.

### `addLayer`

```text
proc addLayer(d: var PdfDocument; name: string; visible = true; locked = false;
              parent = LayerHandle()): LayerHandle
```

Writes a layer into the document at once and returns the handle that `Content.layer` draws on it by. A viewer that lists layers shows them in the order of adding, each below its `parent`, and lets its user switch them. A layer that no page uses is listed too. `name` is UTF-8 in any language, may be empty, and need not differ from other names.

`visible` and `locked` say how the file opens: whether the layer shows, and whether a viewer should keep its user from switching it.

`parent` only sorts the list. A hidden parent does not hide the layers below it: what they draw shows unless it is drawn inside the parent's `layer` block too.

Raises `PdfValueError` before anything is written for a parent of another document, a layer more than 64 levels deep in the list, and a name that is malformed UTF-8 or holds U+001B. Adding a layer after `finish` is a programming error.

Raises: PdfValueError.

### `pageCount`

```text
func pageCount(d: PdfDocument): int
```

The number of pages added, which `toPage` takes for the page added next.

Raises nothing.

### `addPage`

```text
proc addPage(d: var PdfDocument; size: PageSize; content: sink string)
```

Writes a page and its content immediately. `content` holds PDF content operators such as `0 0 m 72 72 l S`, not text to show, and is not checked. It is given unpacked: the document packs it at its compression level when that makes the file smaller. The page has no resources, so `content` can use only operators that need none; text, opacity, pictures, layers and links need a Content. The media box starts at (0, 0). Non-finite dimensions or dimensions outside 0.000001 to 1e12 points raise `PdfValueError`. Adding a page after `finish` is a programming error.

Raises: PdfValueError.

### `addPage`

```text
proc addPage(d: var PdfDocument; size: PageSize; content: sink Content)
```

Writes a page immediately with exactly the fonts, opacity pairs, pictures and layers used by `content`. Each resource is shared across pages in this document. A picture or layer that is not in this document raises `PdfValueError`, and so does a link that lies wholly outside the page. The links are written with the page, and nothing of them is kept. Of a font file the document notes the letters shown, and `finish` writes them. The content is packed at the document's compression level if the file shrinks. Finish all `saved` and `layer` blocks before calling or `PdfValueError` is raised. The media box starts at (0, 0). Non-finite dimensions or dimensions outside 0.000001 to 1e12 points raise `PdfValueError`. Adding after `finish` is a programming error. A last use of `content` transfers its bytes to the writer.

Raises: PdfValueError.

### `take`

```text
proc take(d: var PdfDocument): string
```

Transfers pending file bytes. Store each chunk in order, including the last chunk returned after `finish`.

Raises nothing.

### `finish`

```text
proc finish(d: var PdfDocument)
```

Writes the font files that pages use, each once with only the letters shown, then the list of layers, the remaining page tree, catalog, cross-reference table and trailer. Raises `PdfValueError` for an empty document, a link to a page that was not added, or an object offset exceeding ten digits. An offset error is final and the document cannot be completed. After the others it can: nothing is written, and pages can be added. Only `take` may follow a successful call.

Raises: PdfSyntaxError, PdfUnsupportedError, PdfValueError.

## nimPDFio/draw/find

### `FindRules`

```text
FindRules = object
  matchCase*: bool           ## `Depth` does not find `DEPTH`.
  wholeWords*: bool ## `line` does not find `lines`. Letters, digits from 0 to 9, accents and U+FFFD make
                    ## a word, so `known` finds a part of `well-known`.
  matchSigns*: bool          ## `-` does not find an en dash, nor `'` a curly quote.
```

What counts as the same text. The default finds the most.

### `TextMatch`

```text
TextMatch = object
  page*: int = -1            ## That of the `PageText`: counted from 0, or -1 where it is not known.
  first*, len*: int32        ## Its bytes in `PageText.text`. A matched Unicode ligature rune is included whole.
  quads*: seq[Quad] ## One for each line, from the first matched glyph to the last. A glyph that
                    ## supplies several characters is marked whole, as is an `/ActualText` replacement.
```

One place where the text stands.

### `findText`

```text
func findText(t: PageText; what: string; rules = FindRules()): seq[TextMatch]
```

Every place of `what` in the page, in the order of its text. None overlaps another: `aa` stands twice in `aaaa`.

A blank in `what` stands for any gap between words, a tab and a line end too, also at its start and end: `line ` does not find the last word of the page. An empty `what` finds nothing, nor does one of blanks alone or one that is no UTF-8.

Letter case does not count, by the pairs of `std/unicode`: `ς` finds `Σ`, but `ss` does not find `ß`. A ligature from U+FB00 to U+FB06 is the same as its letters.

A soft hyphen (U+00AD) never counts, and a word goes on behind one at a line end. A word parted there by `-` or a true hyphen (U+2010) is found with the hyphen and without: `exam-ple` and `example`.

Unless `matchSigns`, dashes and quotes of a kind count as the same: `-` with the hyphens and dashes U+2010 to U+2014 and the minus U+2212; `'` with the curly single quotes U+2018 to U+201B and the prime U+2032; `"` with the curly double quotes U+201C to U+201F and the double prime U+2033.

Each quad keeps the matched words' height. A page constructed from word boxes alone gives the whole boxes.

Vertical writing is given one letter a line, so its words are found only with blanks between the letters.

Takes time in step with the length of the page, whatever the length of `what`. Only a `what` with many hyphens can take longer, on a page that repeats most of it.

Raises nothing.

## nimPDFio/draw/pieces

### `TextOrder`

```text
TextOrder = enum
  toContent, ## As the file wrote them, by the first letter of each: columns stay whole when the
              ## file wrote them so.
  toPosition ## Rows from the top, each from its start: a table comes out row by row. Each angle
             ## has rows of its own, and vertical writing keeps the order of the content.
```

In which order the lines of a page are given. A file does not say in which one they are to be read.

### `TextRules`

```text
TextRules = object
  order*: TextOrder
  wordGap*: float32 = 0.15   ## A gap of this many em parts two words where no blank stands.
  keepTwice*: bool           ## Gives text that is printed twice in one place twice.
  keepUnseen*: bool          ## Gives words too that a clip cuts away or that lie off the page.
```

How letters become words and lines. The default suits most pages.

### `TextNoteKind`

```text
TextNoteKind = enum
  tnNoText = "codes without a text, given as U+FFFD",
  tnGuessed = "letters whose text the file does not say",
  tnTwice = "letters printed twice, given once",
  tnUnseen = "words cut away or off the page, left out",
  tnUnpainted = "words that are not painted, kept",
  tnTurned = "lines at an angle, each for itself",
  tnOverprint = "lines over other text, given apart",
  tnAsSeen = "lines of right-to-left letters, given in the order seen",
  tnVertical = "letters of vertical writing, one a line", tnSkipped = "texts or streams that could not be read, left out, also in a layer that is switched off"
```

What the text of a page lacks or gives otherwise. `$` names it.

## nimPDFio/draw/words

### `TextNote`

```text
TextNote = object
  kind*: TextNoteKind
  count*: int
```

One kind of note and how often it holds.

### `Word`

```text
Word = object
  first*, len*: int32        ## Its bytes in `text`.
  line*: int32               ## Index in `lines`.
  quad*: Quad ## From the start of its first letter to the end of its last, and from 0.25 em below
              ## the baseline of its largest letter to 0.75 em above it.
  size*: float32             ## The em of its largest letter in points, measured across the line.
  unpainted*: bool           ## All its letters have Tr 3 or 7, as over a scanned page.
```

One word of `PageText.text`.

### `PageLine`

```text
PageLine = object
  first*, count*: int32      ## Its words in `words`.
  row*: int32                ## Lines of one row share a baseline: the cells of a table's row.
  group*: int32              ## Lines that follow each other, each at most 1.5 em below the one before.
  angle*: float32 ## Degrees counterclockwise from 0 to below 360, to a quarter of one. 0 runs to the
                  ## right of the unturned page.
  quad*: Quad
```

Words on one baseline with no gap of an em or more. A blank that the file writes is no gap, however wide.

### `PageText`

```text
PageText = object
  page*: int = -1 ## Counted from 0, as in `page(r, pages, i)`, or -1 where it is not known. `pageText`
                  ## leaves it -1, as a drawing list does not say which page it is of.
  text*: string ## UTF-8 as the file says it. A blank parts words, a tab the lines of one row, a line
                ## feed the lines of a group, an empty line the groups. A code that stands for
                ## several characters gives them all, a blank among them too, and so does a text that
                ## the file puts behind letters.
  words*: seq[Word]          ## In the order of `text`.
  lines*: seq[PageLine]      ## In the order of `text`.
  notes*: seq[TextNote]      ## Each kind at most once, in the order of `TextNoteKind`.
  failed*: string            ## Why the page could not be read, empty when it could. Only `pageTexts` sets it.
```

The text of one page. Nothing in it refers to the reader or the list. The text of a code or /ActualText replacement shares one span for search highlights.

### `pageText`

```text
proc pageText(l: DrawList; shown: openArray[bool]; rules = TextRules();
              page = EmptyBox; limits = PdfLimits(); stop: PdfStop = nil): PageText
```

The words and lines of a drawing list for one choice of layers, `l.shown(layerOn)`.

A word ends at a blank, or at a gap of `wordGap` behind a letter's own end. Letters keep to their baseline when they are raised by up to 0.6 em and at most twice as large as each other. Within a line they are given by their place, whatever the order in which they were painted. Ligatures, accents and hyphens stay as the file has them.

A word that is printed again in the same size, less than 0.1 em further along the line and up to 0.2 em across it, comes once, as for a shadow or a bold look. A word that differs in a letter from the one under it is given too, and no letter of either is lost. When each letter is printed twice before the next, the word comes in pieces.

A letter that lies more than 0.2 em over the one before it starts another word, unless one of the two is an accent on the other.

A text that the file puts behind letters, `actual` of their runs, is given once in place of them all. It counts as one letter, from the start of the first to the end of the last. An empty one takes them away. When they stand on several lines, or apart by a gap of an em, only those that go on from the first say where the text stands.

A word is left out when all of it lies outside `page` or outside the box around its clip. By default no page box is known, and only clips count. What a clip leaves visible within its box is not looked at, nor what is painted over a word.

Text in Hebrew or Arabic is given from left to right, as it is seen, with the note `tnAsSeen`.

Text that could not be read is not in the list, and no note tells of it here. The notes of `drawList` do, and so does `text` of a reader, with `tnSkipped`.

Raises `PdfLimitError` when `text` passes `limits.maxTextBytes`, to which the letters of the words that are left out count too, second prints and unseen words alike, and `PdfStoppedError` when `stop` says so.

Raises: PdfLimitError, PdfStoppedError.

## nimPDFio/edit/edit

### `PdfEdit`

```text
PdfEdit = object
```

An opened file and its changes. Construct with `editPdf`. It owns the reader, and holds only the objects that were changed or made new: all others stay in the bytes of the file. The changes are in memory alone, and the bytes of the file are never touched. It can be moved or borrowed by a proc. It cannot be copied.

### `SaveWay`

```text
SaveWay = enum
  saveWhole                  ## As a new file, which holds nothing that is no longer reached.
```

How a changed file is saved.

### `SaveLoss`

```text
SaveLoss = enum
  lossSignature = "a digital signature in the file breaks",
  lossUnreadable = "an object that cannot be read is replaced by null",
  lossRemovedStays = "removed content can still be read from the saved file"
```

What saving would lose or leave behind. The text of each says it to a user. `lossRemovedStays` belongs to a save that adds the changes behind the old bytes: saving as a whole never names it, whatever `selectPages` removed.

### `PdfLossError`

```text
PdfLossError = object of PdfError
  losses*: set[SaveLoss]     ## What was not accepted.
```

Saving would lose what the caller did not accept. Nothing was written.

### `editPdf`

```text
proc editPdf(reader: sink PdfReader): PdfEdit
```

Starts changing a file that is open already, and takes ownership of its reader.

Raises nothing.

### `editPdf`

```text
proc editPdf(data: sink string; limits = PdfLimits()): PdfEdit
```

Opens a file from its bytes to change it, and takes ownership of them. Raises like `openPdf`.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

### `reader`

```text
func reader(e: PdfEdit): lent PdfReader
```

Borrows the reader, which knows nothing of the changes.

Raises nothing.

### `reader`

```text
proc reader(e: var PdfEdit): var PdfReader
```

Borrows the reader to look objects of the file up, as it notes and keeps what it reads.

Raises nothing.

### `notes`

```text
func notes(e: PdfEdit): seq[PdfNote]
```

Lists the faults of the file that were worked around so far, as `notes` of the reader does. `load`, `resolve` and the first `add` can add to the list.

Raises nothing.

### `load`

```text
proc load(e: var PdfEdit; at: PdfRef): PdfObject
```

Returns a copy of the object that `at` refers to, as it was changed last. One that was not changed is read from the file, and gives and raises what `load` of the reader does.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

### `resolve`

```text
proc resolve(e: var PdfEdit; value: sink PdfObject): PdfObject
```

Follows `value` while it is a reference, through changed objects and those of the file, and returns the first object that is none. Any other value comes back as it is. Raises like `load`, and `PdfLimitError` after `maxReferenceHops` references, which also ends a circle of them.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

### `put`

```text
proc put(e: var PdfEdit; at: PdfRef; o: sink PdfObject)
```

Replaces an object of the file, or one that `add` made. The last one put counts. The object is not read, so a damaged one can be replaced too. Whether `o` can be written is not checked. Raises `PdfValueError`, and changes nothing, when `add` gave no such reference and the file has no object in use with this number and this generation. An object that the reader finds only once it has corrected the file's table counts from then on.

Raises: PdfValueError.

### `add`

```text
proc add(e: var PdfEdit; o: sink PdfObject): PdfRef
```

Adds a new object and returns its reference, of generation 0. For objects that refer to each other, add one as null first and `put` it once the other is there. The number is above every one that the tables of the file list, freed ones included, above `/Size`, and above every one that the file or a changed object refers to: a reference to an object that is missing must not lead to the new one. A `/Size` above 8,388,607 is wrong and counts for nothing. The first call reads every object of the file for that, but copies no stream data. An object that cannot be read is passed over, and `notes` says so. Raises `PdfLimitError` when the number would exceed `maxObjects`.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

## nimPDFio/edit/outlines

### `LostBookmarks`

```text
LostBookmarks = object
  removed*: int              ## Taken out, as nothing below them stays.
  leadNowhere*: int          ## Kept without a target, as others below them stay. They are headings now.
```

What `selectPages` did to bookmarks that led to removed pages.

## nimPDFio/edit/pages

### `PageTurn`

```text
PageTurn = enum
  turnRight = 90, turnOver = 180, turnLeft = 270
```

How far `turnPages` turns a page, on top of how it stands. The value is the clockwise turn in degrees.

### `pageCount`

```text
proc pageCount(e: var PdfEdit): int
```

Returns the number of pages as they stand now, by the rules of `readPages`: whatever number the file claims, and a page that is listed twice counts twice. The first call walks the page tree, and so does the next one after a `put` that can have changed it. An entry of the tree that is no page, or cannot be read, is left out and noted. Raises `PdfSyntaxError` when the file has no catalog, `PdfValueError` when the changes leave none, and `PdfLimitError` beyond `maxPages` or `maxPageTreeDepth`.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `page`

```text
proc page(e: var PdfEdit; index: int): PdfRef
```

Returns the object that page `index` is, counted from 0 as the pages stand now, for `load` and `put`. Its number is 0 for a page that is written inside the page tree. Raises `PdfValueError` when there is no such page, and what `pageCount` raises.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `selectPages`

```text
proc selectPages(e: var PdfEdit; picks: openArray[int]): LostBookmarks
```

Keeps these pages in this order, counted from 0 as they stand now, and removes all others. A page named once stays the object it was. Named again, or listed twice in the file, it is copied: the copy refers to the same content streams, resources and annotations.

The page tree becomes flat, below its old root. The resources, media box, crop box and rotation that a page inherits are put into the page, by the rules of `page` of the reader. A box that a page lacks everywhere stays missing. Entries of the tree that `pageCount` does not count are left out.

A bookmark that led to a removed page is taken out, unless one below it stays: then it stays too, without a target. The result counts both. All other bookmarks stay, also those that led to no page of this file, and one that gives its page by a number gets the page itself. An outline of which nothing is left stays, empty. What `bookmarks` of the reader cannot follow is left as it is, with the same note.

The object of a removed page becomes null, so links and named places that lead to it stay, and lead nowhere. Each page keeps the label that `pageLabels` of the reader gave it, a copy too, though the file counts labels by position: `/PageLabels` is written anew. A file without any gets none, so its pages count from 1 again, and one that is no dictionary stays, with a note. Nothing else of the file is removed. What only a removed page showed stays in the saved file wherever something else leads to it: the value of a form field, the structure tree, the title of a bookmark that has others below it, an attachment, and fonts, images and forms in `/Resources` that a kept page has too. `losses` does not name it, so this is no way to take something secret out of a file.

Raises `PdfValueError` for no pick or for a page that is not there, what `pageCount` raises, and `PdfLimitError` when a new object would exceed `maxObjects`, or the labels or the bookmarks `maxTargetBytes`. Raises `PdfUnsupportedError` when `/Pages`, `/PageLabels` or an `/Outlines` that is no object of its own has to change in a catalog that is written in the trailer. After an error the changes are what they were before the call, also in a damaged file where a later step fails. What the reader noted or corrected meanwhile stays, so `losses` can name more.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `turnPages`

```text
proc turnPages(e: var PdfEdit; picks: openArray[int]; by: PageTurn)
```

Turns these pages, counted from 0 as they stand now, on top of how a viewer shows them: by the rules of `page` of the reader, so an inherited `/Rotate` counts and one that is no multiple of 90 does not, though some viewers round such a one. A page named twice is turned once.

Only `/Rotate` of the named pages is written. Contents, boxes and annotations stay as they are, so what was stamped on a page turns with it.

A named page that is written inside the page tree, or that the file lists twice, needs an object of its own first. The page tree then becomes flat as `selectPages` of all pages makes it.

Raises `PdfValueError` for no pick or for a page that is not there, what `pageCount` raises, and, where the tree becomes flat, what `selectPages` raises. After an error the changes are what they were before the call. What the reader noted or corrected meanwhile stays.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

## nimPDFio/edit/whole

### `losses`

```text
proc losses(e: var PdfEdit; way: SaveWay): set[SaveLoss]
```

Tells what saving in this way would lose, which the caller then has to accept. Reads every object that is written, and adds to `notes` which ones cannot be read and, where `wholeFile` names the pages, what in the page tree had to be guessed. Raises what saving raises before its first chunk, except `PdfLossError`. It tells nothing of what `selectPages` removed: an empty set does not mean that nothing of a removed page is left in the file.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `wholeFile`

```text
iterator wholeFile(e: var PdfEdit; accept: set[SaveLoss] = {}): string
```

Yields the changed file as a new one, in chunks to be written one behind the other. A chunk is given as soon as it holds 64 KB, and a larger stream comes in one piece. Do not change `e` before the last chunk is there. Afterwards it can be changed further and saved again.

Everything that the trailer reaches is written once, as it was changed last, and numbered anew from 1: first what lay in no object stream, then what each object stream held. The entries of the trailer are repeated, but those that describe the old table or the old bytes: `/Size`, `/Prev`, `/XRefStm`, `/DocChecksum` and those of a stream table. Nothing else is written: the old tables and object streams, and new objects that nothing refers to are left out. A reference to an object that is null or absent becomes null, and one to an object that is itself a reference leads to where that one led. When `/Root` leads to no catalog, the one that `catalog` finds is taken, and one whose `/Type` is missing or wrong is written with `/Type /Catalog`. Data of streams is written as stored. The new file has the pages that `readPages` finds in the changed one, in a sound file as they are. When anything that the trailer reaches is null, absent or itself a reference, or the catalog says `/Page` or `/Pages`, pages are named: one whose `/Type` is missing or wrong is written with `/Type /Page`, also where its `/Contents`, by which alone it was known for one, become null. Where that is not enough, an entry that would be null is an empty array: `/Contents` of a page that has `/Kids` too, or that is the catalog, and `/Kids` of a node. A catalog that says `/Page` or `/Pages` and stands in its own page tree is named for its place there.

The header states version 2.0 when the header or the catalog of the old file does, and 1.7 otherwise. The first half of `/ID` stays. The second is the MD5 digest of both old halves and of all bytes in front of the new table, so the same input gives the same file. Without an old first half, both are that digest.

An unchanged stream stays in the bytes of the file until it is written. What saving needs beside them is room for the largest stream and the new numbers, the reader's cache of up to `maxCachedBytes`, and one unpacked object stream beyond it. An object stream that the cache does not hold is unpacked once to write it, and before that once for each step from the trailer at which one of its objects is first referred to. So a chain that alternates between two such streams unpacks one at every step, and so do streams whose `/Length` lies now in one and now in the other. Where pages are named, a stream that holds pages or nodes is unpacked once more for each level of the page tree they are on. `losses` followed by `wholeFile` looks for what the trailer reaches twice.

All checks come before the first chunk. Raises `PdfLossError` when something would be lost that is not in `accept`: `lossSignature` or `lossUnreadable`, as `losses` tells. An accepted signature is written as it was, but no longer fits the file. Raises `PdfValueError` for a changed object that cannot be written and for changes that leave `/Root` without a catalog, `PdfUnsupportedError` for a protected file, and what `catalog` raises for a file without a catalog.

Raises: PdfError, PdfLimitError, PdfLossError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

## nimPDFio/fileend

### `TableKeys`

```text
TableKeys = ["Size", "Prev", "XRefStm", "W", "Index", "Filter", "DecodeParms",
             "Length", "Type", "DocChecksum"]
```

Trailer entries that describe the old table, or the old bytes.

### `PdfTableKind`

```text
PdfTableKind = enum
  ptClassic, ## Lines of text and a trailer. The table of a hybrid file is one too: its trailer
              ## names a stream in `/XRefStm`.
  ptStream                   ## A stream, whose dictionary is the trailer.
```

How a cross-reference table is stored.

### `PdfObjectPlace`

```text
PdfObjectPlace = object
  id*: PdfRef
  holder*: int32             ## The object stream that holds the object, or 0 for one that lies in the file.
  offset*: int64 ## Where the object's number stands, counted from `PdfFileEnd.base`. 0 for an object
                 ## in an object stream.
  index*: int64 ## The index in the object stream, as the file's table gives it. 0 for an object
                ## that lies in the file.
```

Where one object in use lies.

### `PdfFileEnd`

```text
PdfFileEnd = object
  kind*: PdfTableKind        ## The kind of the newest table. Classic for a file that was opened without one.
  length*: int               ## Bytes in the file, any before the header included.
  base*: int ## Where the header stands, or 0 without a header. Every offset in the file counts
             ## from here.
  tablePosition*: int ## Where the last `startxref` leads to, counted from the start of the file. So
                      ## `/Prev` of an update is `tablePosition - base`, but not when `rebuilt`: the table
                      ## there is a wrong one, or one that no `startxref` leads to and a search found. -1
                      ## when no table could be read at opening.
  highestNum*: int32 ## The highest object number in the tables, free ones included. `/Size` can say
                     ## another, and has no part in it.
  firstFree*: int32 ## The free object that the entry of object 0 leads to. From there each leads to the
                    ## next, and the last to 0. 0 when the file has none, or no such chain.
  trailer*: PdfDict ## The newest trailer, with the entries that describe its table, such as `/XRefStm`
                    ## or `/W`.
  rebuilt*: bool ## The tables of the file are wrong or missing, and the reader made or corrected its
                 ## own, or had to search for them. An update then needs a whole new table.
  places*: seq[PdfObjectPlace] ## Every object that can be reached, ascending by number. Empty unless `rebuilt`.
```

The state of a file that an update has to go on from.

## nimPDFio/filewriter

### `NewFileVersion`

```text
NewFileVersion = enum
  pdf14 = "1.4", pdf15 = "1.5", pdf16 = "1.6", pdf17 = "1.7", pdf20 = "2.0"
```

The versions of the format that a new file can state, as its header spells them.

### `PdfFileId`

```text
PdfFileId = object
  original*: string          ## Stays the same in every later version of the file.
  current*: string           ## Differs in each version. In a new file it equals `original`.
```

Two byte strings that tell a file from others, for `/ID` in its trailer.

### `PdfWriter`

```text
PdfWriter = object
```

Owns the pending bytes and one absolute offset per indirect object. Construct with `initPdfWriter` and append each chunk in order. An operation on a writer that has not been initialized raises `AssertionDefect`.

### `initPdfWriter`

```text
func initPdfWriter(version = pdf17): PdfWriter
```

Starts a file with a header that states `version`, and a binary marker. Whether the objects written later keep to that version is not checked.

Raises nothing.

### `reserve`

```text
proc reserve(w: var PdfWriter): PdfRef
```

Allocates a generation-zero reference to write later with `put`. Reserving after `finish` is a programming error.

Raises nothing.

### `put`

```text
proc put(w: var PdfWriter; at: PdfRef; dict: PdfDict; data: openArray[char])
```

Writes a reserved stream from encoded bytes that stay with the caller: the same bytes as for the object `toPdf(dict, data)`. The data is copied once, into the pending bytes. `/Length` is written from `data`, whatever `dict` says. An invalid or reused reservation or writing after `finish` is a programming error. A `PdfValueError` from serialization leaves the reservation open. Room for the data and 1,024 bytes is set aside first, so writing needs memory for one copy of the data while all the other bytes of the object fit in that margin. Pending bytes grow by half.

Raises: PdfValueError.

### `put`

```text
proc put(w: var PdfWriter; at: PdfRef; o: PdfObject)
```

Writes a reserved object. An invalid or reused reservation or writing after `finish` is a programming error. A `PdfValueError` from serialization leaves the reservation open. A stream is written as by the `put` that borrows its data.

Raises: PdfValueError.

### `add`

```text
proc add(w: var PdfWriter; o: PdfObject): PdfRef
```

Reserves and writes an object. On `PdfValueError` the number remains available. Writing after `finish` is a programming error.

Raises: PdfValueError.

### `add`

```text
proc add(w: var PdfWriter; dict: PdfDict; data: openArray[char]): PdfRef
```

Reserves and writes a stream from encoded bytes that stay with the caller, as `put` does. On `PdfValueError` the number remains available. Writing after `finish` is a programming error.

Raises: PdfValueError.

### `take`

```text
proc take(w: var PdfWriter): string
```

Transfers all bytes since the previous call, including the header on the first call. Take once more after `finish` to collect the trailer.

Raises nothing.

### `finish`

```text
proc finish(w: var PdfWriter; root: PdfRef; info = PdfRef();
            id = none(PdfFileId); rest = PdfDict())
```

Appends the cross-reference table and trailer. Supply the catalog as `root` and optionally the information dictionary as `info`. `id` is written as `/ID`, in hexadecimal. Without it the file has none: none is made up. Raises `PdfValueError`, with nothing written, for unwritten objects, unknown trailer references, object offsets exceeding ten digits or an `id` with an empty half. Only `take` may follow success. `rest` holds further entries of the trailer, for a file that repeats those of another. Its references are not checked. Raises `PdfValueError` when it has one of the entries that are written here, one that describes the table or the bytes of the other file, such as `/Prev`, or `/Encrypt`, as nothing is encrypted here.

Raises: PdfValueError.

## nimPDFio/filters

### `decodedForImage`

```text
proc decodedForImage(r: var PdfReader; at: PdfRef; sizeHint: Natural = 0): StreamData
```

Undoes the filters of the stream `at` refers to, up to an image filter at the end of the chain. `imageFilter` names that one, and is none when all filters are undone. A stream without filters gives a copy of its data. A stream with no bytes gives no bytes and no note, whatever its filters.

`sizeHint` is the number of bytes expected of `data`, as the width, height and depth of an image state it. Flate data then takes its memory at once: without a hint a large stream leaves nearly three times its size taken while it is unpacked. A wrong hint changes no result, and reserves no more than the packed data could fill.

Of data that is cut or damaged, each filter gives what could be read, and `notes` then says so with the number of the stream object. A reference to a reference is followed, and the note names the stream.

A `Crypt` filter named `Identity`, or with no name, changes nothing and is passed over. Any other name raises `PdfUnsupportedError`, whose `feature` is that name. In a protected file every such filter is passed over, as `load` has decrypted the data.

Raises `PdfUnsupportedError`, whose `feature` names it, for an unknown filter or predictor, an image filter before another filter, and `/F`, data in another file. Raises `PdfLimitError` when there are more than `maxFilters` filters, when any one of them gives more than `maxDecodedStreamBytes`, and when a predictor's row takes more than `maxPredictorRowBytes`. Raises `PdfValueError` when `at` is no stream, and like `load` when the object cannot be read.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `decoded`

```text
proc decoded(r: var PdfReader; at: PdfRef): seq[byte]
```

Undoes all filters of the stream `at` refers to, and returns the bytes of page content, a font file and the like. `nextToken` and `parseObject` take them as they are.

Treats faults and raises like `decodedForImage`, and raises `PdfUnsupportedError` for a stream whose last filter is an image filter.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

## nimPDFio/geometry

### `PageSize`

```text
PageSize = object
  width*, height*: float64
```

Page dimensions in points (1/72 inch). A page of any side above 0 is written, within the 0.000001 to 1e12 points that `addPage` takes. The format's older rule and Acrobat stop at 200 inches (14,400 points, 5,080 mm) a side; other viewers show larger pages.

### `Point`

```text
Point = object
  x*, y*: float32
```

A point in page coordinates.

### `Quad`

```text
Quad = array[4, Point]
```

Four corners in the units of the page, in order around the edge. Around a text they go by its writing, whatever its angle: where it starts below the letters, where it ends below, ends above, starts above.

## nimPDFio/imagefile

### `ImageFileKind`

```text
ImageFileKind = enum
  ikJpeg = "jpg", ikPng = "png", ikJp2 = "jp2", ## JPEG 2000 in its file format.
  ikJ2k = "j2k"              ## JPEG 2000 as a bare codestream, without that format around it.
```

`$` gives the usual ending of such a file's name.

### `ImageFile`

```text
ImageFile = object
  kind*: ImageFileKind
  bytes*: string
  faults*: set[ImageFault] ## What was worked around for a PNG. Empty for a JPEG. For JPEG 2000 `ifMask` when
                           ## the image has a mask outside its data, which `bytes` lack.
```

An image as the bytes of a picture file.

### `pixels`

```text
proc pixels(r: var PdfReader; image: PdfImage): Pixels
```

Reads an image whole, with 8 bits a channel: 16 bits are rounded. Gray stays gray, and every other colour becomes red, green and blue as the page shows it, but for a colour profile, which is not applied. `alpha` holds the soft mask or the colour key; a mask of another size is fitted to the image. A stencil gives black pixels, and as `alpha` where the page would paint. Rows that the file has no data for are seen through. `faults` tells of those and of all else that was worked around, such as a mask that is not used. `missing` stays 0.

Unpacks the image each time and keeps nothing. For 5000 by 4000 pixels in RGB, 60 MB of `pixels`, a call was measured to take 170 MB at most while it ran; a mask or a predictor adds to that. Let go of each picture before the next: all those of a file seldom fit into memory.

Only `id` of `image` is used, and everything else is read from the file, so `image` must come from the same reader. Another file has another object by that number: its image is given, if it is one. `maxImageBytes` holds for each call by itself.

Every error is a `PdfError` and leaves the reader usable: `PdfUnsupportedError` for data that is not decoded, whose `feature` names it, such as `JPXDecode` for JPEG 2000; `PdfSyntaxError` for an object that is no image, a size below 1, no colour space and no whole row of data; `PdfLimitError` when the image passes `maxImageBytes`, or its samples or `pixels` pass `maxDecodedStreamBytes`.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `imageFile`

```text
proc imageFile(r: var PdfReader; image: PdfImage; level: range[0 .. 9] = 6): ImageFile
```

Gives an image as a file to save, with `$kind` as the ending of its name.

JPEG data comes as it stands in the file, `ikJpeg`, when a viewer then shows what the page shows: gray or RGB, in a colour space of as many components that is a device space or a colour profile, and with no mask, no colour key, no `/Decode` that changes anything and no `/ColorTransform` other than that of the data. The profile stays behind. In a calibrated space, `CalGray` or `CalRGB`, the image becomes a PNG file. A viewer may turn the picture as its Exif data says, which a page does not. Only the headers are read: data that is cut or damaged behind them is given as it is, with no word in `faults`.

JPEG 2000 data comes as it stands too, `ikJp2` or `ikJ2k`, since it is not decoded here. Only its first bytes are checked. The size, colour space, `/Decode` and mask that the PDF gives beside it are left out.

Any other image becomes a PNG file, `ikPng`, of what `pixels` gives, packed at `level`, from 0, stored, to 9. That takes longer than reading the pixels, and holds them beside the file. A program that packs on other threads calls `pixels` here and `toPng` there.

Takes `image` and raises as `pixels` does. Data that comes as it stands is not unpacked, so `maxDecodedStreamBytes` alone bounds it. `PdfSyntaxError` for JPEG 2000 data that does not start as such.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

## nimPDFio/imagelist

### `ImageUse`

```text
ImageUse = object
  quad*: Quad ## The corners on the page, in order: bottom left, bottom right, top right and top
              ## left. The top left corner of the image is the fourth, `quad[3]`, not the first,
              ## however the page turns or mirrors it. Those of a text have the same order. A
              ## corner too far out for a `float32` lies at the end of its range.
  width*, height*: float ## The lengths of its bottom and its left side in points of 1/72 inch, with the
                         ## `userUnit` of the page counted in.
  shown*: bool               ## False in a layer that the file switches off at first.
```

One time that a page paints an image.

### `PdfImage`

```text
PdfImage = object
  id*: PdfRef                ## Its object, the same on every page that paints it.
  width*, height*: int       ## In pixels, as its dictionary says, 0 where that is unusable.
  isStencil*: bool           ## It has no colours, and says where the colour in force is painted.
  repeated*: bool            ## An earlier page of the same loop had it. Only `pageImages` sets it.
  uses*: seq[ImageUse]       ## In the order of painting, at least one.
```

An image of a file, and where one page paints it.

### `ImageNoteKind`

```text
ImageNoteKind = enum
  inInline = "images that stand in the content itself or have an impossible size, not listed",
  inPattern = "things painted with a pattern, which may hold images", inSkipped = "forms and streams of content that cannot be unpacked, which may hold images"
```

What a list of images lacks. `$` gives words for a user.

### `ImageNote`

```text
ImageNote = object
  kind*: ImageNoteKind
  count*: int
```

One kind of note and how often it holds.

### `ImageList`

```text
ImageList = object
  page*: int = -1            ## Counted from 0, as in `page(r, pages, i)`, or -1 where it is not known.
  images*: seq[PdfImage]     ## Each once, in the order in which the page first paints them.
  notes*: seq[ImageNote]     ## Each kind at most once, in the order of `ImageNoteKind`.
  failed*: string            ## Why the page could not be read, empty when it could. Only `pageImages` sets it.
```

The images of one page. Nothing in it refers to the reader.

### `images`

```text
proc images(r: var PdfReader; page: PdfPage; stop: PdfStop = nil): ImageList
```

The images that a page paints, each once, with every place where it paints it: in its content, in its forms, and in the annotations that show on the screen. An image in a layer that is switched off is there too, with `shown` false, and so is one that a clip or the edge of the page cuts away. No image is unpacked. `page` must come from the same reader.

`notes` counts what may hold images that are not listed. `inSkipped` counts each stream of content and each form that cannot be unpacked, the look of an annotation among them, which may hold images or not. It counts nothing that hides no image: an annotation without a look for its state, or with one that has no place on the page, a form that draws itself, whose images are listed, and a damaged operator, as a `Do` of a wrong `/Subtype` is. `drawList` of `nimPDFio/draw/interpret` tells of those. A stream whose data is cut or damaged is used as far as it unpacks, and `notes` of the reader says so.

No note tells of these: an image that the page names and does not paint, an image object whose matrix has no inverse, as when it has no width on the page (one in the content itself counts as `inInline` even then), the soft mask of an image, an image object that the content of a soft mask paints, and what is in the letters of a Type 3 font. The masks and letters shape what the page shows and are no pictures on it.

`page` of the result is found by the page's `id`: of a page that is listed twice it is the first, and it is -1 for one that has no object of its own.

Looks through all pages of the file for its layers each time. `pageImages` does so once.

Every error is a `PdfError`: `PdfLimitError` when the page passes a limit, and `PdfStoppedError` when `stop` returns true.

Raises: PdfError, PdfLimitError, PdfStoppedError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `pageImages`

```text
iterator pageImages(r: var PdfReader; stop: PdfStop = nil): ImageList
```

The images of each page in turn, as `images` gives them, holding the list of one page at a time. An image that an earlier page of the same loop had comes again with `repeated`: a loop that passes over those meets each image of the file once.

A page that cannot be read comes without images and says why in `failed`, and the next one follows. A passed limit and a `stop` that returns true end the loop with `PdfLimitError` and `PdfStoppedError`. `stop` is not asked while the pages and layers of the file are listed, before the first page.

Raises: PdfError, PdfLimitError, PdfStoppedError, PdfSyntaxError, PdfUnsupportedError.

## nimPDFio/images/pixels

### `Pixels`

```text
Pixels = object
  width*, height*: int       ## In pixels.
  channels*: int             ## 1 is grey, 3 red, green and blue.
  pixels*: string            ## `channels` bytes a pixel, rows from the top, no padding.
  alpha*: string             ## A byte a pixel, from 0, seen through, to 255, opaque. Empty: all opaque.
  faults*: set[ImageFault]   ## What was worked around to get the pixels.
  missing*: int              ## How many things that belong in the picture it could not show.
```

A picture of 8 bits a channel. `width`, `height`, `channels`, `pixels` and `alpha` are what `addImage` takes. A plain value: it may be handed to another thread.

### `ImageFault`

```text
ImageFault = enum
  ifSamples = "the image\'s data is cut or damaged", ifUncertain = "parts of the image may be wrong: its data does not end as it should, and may be cut",
  ifSize = "the image\'s data has another size than its dictionary says", ifBits = "the image has no usable /BitsPerComponent: read with 8, or fax and JBIG2 data with 1",
  ifColourSpace = "the image\'s colour space was repaired or approximated", ifOwnColours = "the image\'s /ColorSpace does not fit: JPEG data says its colours, other data is gray", ifDecode = "the image\'s /Decode is too short or no list of numbers, and is not used",
  ifColours = "the image has tints for which its colour space gives no colour",
  ifMask = "the image has a mask, which is not used", ifMaskMended = "the image\'s mask was repaired or approximated, or its data is cut", ifMatte = "the image\'s colours are mixed with the /Matte of its soft mask, which stays in them"
```

What was worked around in an image. `$` gives a sentence for a user.

### `toPng`

```text
func toPng(p: Pixels; level: range[0 .. 9] = 6): string
```

The bytes of a PNG file with these pixels: grey or RGB, of 8 bits, with alpha when `alpha` is not empty. `level` is that of the packing, from 0, stored, to 9. `faults` and `missing` are not written. While it runs it takes the file, two rows of the picture and under 1 MB for the packing; a file under half the size of the rows is taken twice.

Raises `PdfValueError` for a width or height below 1 or above 2147483647, another number of channels, pixels of another length than the picture needs, or an alpha with bytes of another length.

Raises: PdfValueError.

## nimPDFio/layerid

### `LayerId`

```text
LayerId = distinct int32
```

Index into the list of a file's layers.

### `==`

```text
func `==`(a, b: LayerId): bool
```

Compare two layer IDs.

Raises nothing.

### `NoLayer`

```text
NoLayer = -1'i32
```

Stands where no layer is meant.

## nimPDFio/limits

### `MaxPdfDepth`

```text
MaxPdfDepth = 64
```

Maximum supported container nesting.

### `PdfLimits`

```text
PdfLimits = object
  maxDepth*: int = 64 ## Nesting of arrays and dictionaries, where a value above `MaxPdfDepth` counts as
                      ## `MaxPdfDepth`, of the values in the data of a signature, and of the levels in the
                      ## name of a form field.
  maxNameBytes*: int = 1024  ## Decoded bytes in one name.
  maxStringBytes*: int = 16777216 ## Decoded bytes in one string.
  maxNumberBytes*: int = 512 ## Bytes in one number token.
  maxDictEntries*: int = 1000000 ## Input pairs in one dictionary, including repeated keys.
  maxObjects*: int = 8388607 ## Highest object number.
  maxPrevHops*: int = 256    ## Steps from the newest cross-reference table to older ones, by `/Prev`.
  maxReferenceHops*: int = 32 ## References followed one after another to reach one value.
  maxFilters*: int = 8       ## Entries in the `/Filter` array of one stream.
  maxDecodedStreamBytes*: int = 268435456 ## Bytes that undoing one filter of a stream may give.
  maxPredictorRowBytes*: int = 16777216 ## Bytes in one row that a predictor undoes, by the stream's parameters.
  maxObjectStreamObjects*: int = 1000000 ## Objects that one object stream lists.
  maxPages*: int = 1000000   ## Pages in the page tree.
  maxPageTreeDepth*: int = 64 ## Nesting of the nodes of the page tree.
  maxMapBytes*: int = 67108864 ## Approximate memory of the objects looked up for the map positions of one page.
  maxContentBytes*: int = 268435456 ## Unpacked content of one page: all its streams, and its forms each time that they
                                    ## are drawn.
  maxForms*: int = 1000000   ## Form XObjects drawn on one page. One counts each time that it is drawn.
  maxFormDepth*: int = 64    ## Nesting of the form XObjects that a page draws.
  maxStateDepth*: int = 4096 ## Graphics states that a page's content saves at a time.
  maxResourceValues*: int = 10000000 ## Values read to look up the names in a page's content, and to load its fonts. An
                                     ## object counts each time it is read, with all it holds.
  maxColourBytes*: int = 67108864 ## Memory for the colour spaces of one page, above all for the functions of its spot
                                  ## colours.
  maxTintEvaluations*: int = 200000000 ## Calls of the functions of spot colours for one page: for a colour of its content,
                                       ## for each entry of a palette and, for its images together, for each pixel of a mix
                                       ## of inks that differs from the one before. A long function counts as one more for
                                       ## each 32 steps. The images count apart from the content.
  maxImageBytes*: int64 = 4294967296 ## Unpacked data of all images of one page, each counted once, or of the one image that
                                     ## `pixels` or `imageFile` reads, and a byte for every 8 pixels that JBIG2 data had
                                     ## decoded or put on its text regions.
  maxPoolLen*: int = 20000000 ## Entries in one list of a page's drawing, such as its points.
  maxLayers*: int = 100000   ## Layers of one file.
  maxLayerDepth*: int = 64 ## Nesting of the layer panel and of visibility expressions. The search for layers
                           ## that no list names goes no deeper either: it leaves the note `nkLayerSearchCut`
                           ## and raises no error.
  maxLayerTextBytes*: int = 16777216 ## The names and labels of all layers together, as stored in the file.
  maxLayerSearch*: int = 10000000 ## Things looked at in the search for layers that no list names. The search ends
                                  ## there with the note `nkLayerSearchCut` and raises no error.
  maxTargetBytes*: int = 536870912 ## Approximate memory of the objects looked up for the named places of a file and
                                   ## for all targets read with them. An object counts each time it is looked up.
                                   ## `annotations` counts the targets of each page anew, but not the places.
                                   ## Counted apart, it also bounds the list of bookmarks together with the titles,
                                   ## colours and other entries looked up for it, the labels of all pages together
                                   ## with what is looked up for them, also when `selectPages` reads them, and the
                                   ## annotations of one page in the same way,
                                   ## whether `annotations` lists them or `drawList` paints them.
  maxPageLabelBytes*: int = 1024 ## UTF-8 bytes in the label of one page. A longer label raises no error: the page
                                 ## has its plain number instead, with the note `nkPageLabelLong`.
  maxGlyphs*: int = 65535    ## Glyphs in one font program.
  maxFontEntries*: int = 1000000 ## Entries read from the lists of one font.
  maxCmapEntries*: int = 262144 ## Mappings and code space ranges in one character map.
  maxCmapTextBytes*: int = 16777216 ## UTF-8 bytes of all texts in one character map.
  maxTextBytes*: int = 16777216 ## UTF-8 bytes in the text of one page, with what stands between its words. The
                                ## letters of words left out count too, second prints and unseen words alike.
                                ## Each stored span covers at least one of these bytes. All bytes from the same
                                ## code or /ActualText replacement share its span.
  maxSigners*: int = 100     ## Signers in the data of one signature.
  maxCertificates*: int = 100 ## Certificates in the data of one signature.
  maxAttributes*: int = 1000 ## Attributes of all signers in the data of one signature together.
  maxCachedBytes*: int = 67108864 ## Approximate memory for the parsed objects that a reader keeps. A colour space
                                  ## written in place is kept with the resources it stands in, not here: those can
                                  ## take up to as much again for each resource dictionary. Exceeding it raises no
                                  ## error: what is not kept is read again. The object stream unpacked last is held
                                  ## beyond it, whatever its size, until another one is read.
```

Bounds for reading PDF data. Sizes are in bytes. Each comment names the chief thing that its field counts; a like thing elsewhere in a file may be held to the same field, and `PdfLimitError.limit` then names that field.

### `PdfSyntaxError`

```text
PdfSyntaxError = object of PdfError
  offset*: int               ## Zero-based byte offset into the input.
```

Invalid PDF syntax or input offset.

### `PdfLimitError`

```text
PdfLimitError = object of PdfError
  limit*: string ## Name of the limit: a field of `PdfLimits`, a parameter of the call, or a ceiling
                 ## built into the library.
```

A reader resource limit was exceeded.

### `PdfUnsupportedError`

```text
PdfUnsupportedError = object of PdfError
  feature*: string           ## Name of the feature.
```

A PDF feature is unsupported.

### `PdfPasswordError`

```text
PdfPasswordError = object of PdfError
```

Neither the password given nor the empty one opens a protected file.

### `PdfStoppedError`

```text
PdfStoppedError = object of PdfError
```

The caller stopped drawing, loading images, painting a page or taking its text.

### `PdfStop`

```text
PdfStop = proc (): bool {.closure, gcsafe, raises: [].}
```

Return true to stop the current call. Runs on the caller's thread.

## nimPDFio/mapposition

### `MapForm`

```text
MapForm = enum
  mfIso,                    ## The geospatial measure of ISO 32000-2.
  mfTerraGo                  ## The older `/LGIDict` on the page, which TerraGo's tools write.
```

How the file states the position.

### `WorldPoint`

```text
WorldPoint = object
  a*, b*: float64
```

A place in the world, with the numbers the file gives or, for a TerraGo map with a `/CTM`, those the matrix gives. Zero is a real coordinate, not an unknown one.

In the ISO form, `a` is the latitude and `b` the longitude in degrees, even when the map's system is a projected one. In the TerraGo form, `a` is x (east) and `b` is y (north) in the units of the map's `/Projection`: degrees of longitude and latitude only when that is GEODETIC, else the projection's own linear units.

### `MapSystemKind`

```text
MapSystemKind = enum
  mkUnstated,               ## Not said, or nothing that is known.
  mkGeographic,             ## `/GEOGCS`, or GEODETIC.
  mkProjected                ## `/PROJCS`, or any other projection type.
```

What the file says a coordinate system is: its `/Type` in the ISO form, its `/ProjectionType` in the TerraGo form. It is not checked against anything else in the file, which can say otherwise.

### `MapSystem`

```text
MapSystem = object
  kind*: MapSystemKind
  epsg*: int                 ## 0 when the file gives none, or none that can be used.
  wkt*: string               ## Well-known text, as stored. Empty when the file gives none.
```

A coordinate system as the file names it.

### `MapPosition`

```text
MapPosition = object
  form*: MapForm             ## Which of the two forms the position was read from.
  frame*: seq[Point] ## The map's outline on the page, in the page's own units, from the origin of its
                     ## coordinates and before its rotation. UserUnit is not applied. It need not be a
                     ## rectangle. Up to 2,048 units from the origin, a `float32` is up to about
                     ## 0.00006 units off. At the default user unit of 1 that is 0.5 mm on the ground at
                     ## 1:24,000. A larger user unit scales that ground error by the same amount. Zero
                     ## is a real place, not an unknown one.
  pagePoints*: seq[Point] ## Control points on the page, in the page's own units, from the origin of its
                          ## coordinates and before its rotation. UserUnit is not applied. Up to 2,048 units
                          ## from the origin, a `float32` is up to about 0.00006 units off. At the default user
                          ## unit of 1 that is 0.5 mm on the ground at 1:24,000. A larger user unit scales
                          ## that ground error by the same amount. Zero is a real place, not an unknown one.
  worldPoints*: seq[WorldPoint] ## The same points in the world, in the same order.
  kind*: MapSystemKind ## The kind of the map's own system. In the ISO form, the world points are degrees
                       ## in the geographic system that system is based on, whatever the kind. In the
                       ## TerraGo form they are in the map's own system, which `params` describes.
  epsg*: int ## 0 when the file gives none, or none that can be used. Always 0 in the TerraGo
             ## form.
  wkt*: string ## Well-known text, as stored. Empty when the file gives none, and always in the
               ## TerraGo form.
  display*: Option[MapSystem] ## ISO form only: the system in which the file asks for positions to be shown.
  params*: seq[(string, string)] ## TerraGo form only: what `/Projection` and `/Display` say, in the file's order.
                                 ## A name is the path of keys and array indexes joined by dots, such as
                                 ## `Projection.Zone`. A value is the bytes of a string or name as stored, or a
                                 ## number or boolean as Nim writes it. `Projection` is the system of the world
                                 ## points; `Display` is the one the file asks positions to be shown in.
```

The position of one map.

## nimPDFio/objects

### `PdfError`

```text
PdfError = object of CatchableError
```

Base exception for PDF errors.

### `PdfValueError`

```text
PdfValueError = object of PdfError
```

A value cannot be represented in a PDF file.

### `PdfName`

```text
PdfName = distinct string
```

Raw bytes of a PDF name, without its leading slash.

### `PdfRef`

```text
PdfRef = object
  num*: int32                ## The object number.
  gen*: uint16               ## The generation number.
```

An indirect reference. Object number zero represents an absent reference.

### `PdfKind`

```text
PdfKind = enum
  pkNull, pkBool, pkInt, pkReal, pkName, pkString, pkArray, pkDict, pkStream,
  pkRef
```

The kinds of values a PDF object can hold.

### `PdfDict`

```text
PdfDict = object
```

A dictionary of raw name keys and PDF values in insertion order.

### `PdfObject`

```text
PdfObject = object
  case kind*: PdfKind
  of pkNull:
    nil
  of pkBool:
    boolVal*: bool           ## The boolean.
  of pkInt:
    intVal*: int64           ## The integer.
  of pkReal:
    realVal*: float64        ## The real number.
  of pkName:
    nameVal*: PdfName        ## The name.
  of pkString:
    strVal*: string          ## The bytes of the string, unescaped.
  of pkArray:
    arrayVal*: seq[PdfObject] ## The elements in order.
  of pkDict:
    dictVal*: PdfDict        ## The dictionary.
  of pkStream:
    streamDict*: PdfDict     ## The dictionary of the stream.
    streamData*: string      ## The data bytes as stored, still encoded.
  of pkRef:
    refVal*: PdfRef          ## The object referred to.
```

A PDF object with value semantics. The default value is null.

### `==`

```text
func `==`(a, b: PdfName): bool
```

Compares the raw bytes of two names.

Raises nothing.

### `$`

```text
func `$`(name: PdfName): string
```

Returns the stored bytes verbatim, without adding a slash or decoding `#` escapes.

Raises nothing.

### `toPdf`

```text
func toPdf(): PdfObject
```

Returns a PDF null.

Raises nothing.

### `toPdf`

```text
func toPdf(v: bool): PdfObject
```

Wraps a boolean.

Raises nothing.

### `toPdf`

```text
func toPdf(v: int64): PdfObject
```

Wraps a signed integer.

Raises nothing.

### `toPdf`

```text
func toPdf(v: float64): PdfObject
```

Wraps a real number. Serialization checks its range.

Raises nothing.

### `toPdf`

```text
func toPdf(v: sink PdfName): PdfObject
```

Wraps a raw name. Serialization checks its bytes. Takes ownership when the caller no longer needs `v`.

Raises nothing.

### `toPdf`

```text
func toPdf(v: sink string): PdfObject
```

Wraps the bytes of a PDF string. Takes ownership when the caller no longer needs `v`.

Raises nothing.

### `toPdf`

```text
func toPdf(v: sink seq[PdfObject]): PdfObject
```

Wraps a sequence as a PDF array. Takes ownership when the caller no longer needs `v`.

Raises nothing.

### `toPdf`

```text
func toPdf(v: sink PdfDict): PdfObject
```

Wraps a dictionary. Takes ownership when the caller no longer needs `v`.

Raises nothing.

### `toPdf`

```text
func toPdf(dict: sink PdfDict; data: sink string): PdfObject
```

Wraps a stream dictionary and its encoded data bytes. Takes ownership of each argument the caller no longer needs.

Raises nothing.

### `toPdf`

```text
func toPdf(v: PdfRef): PdfObject
```

Wraps an indirect reference. Serialization checks its object number.

Raises nothing.

### `len`

```text
func len(d: PdfDict): int
```

Returns the number of entries.

Raises nothing.

### `contains`

```text
func contains(d: PdfDict; key: string): bool
```

Checks for a key by its exact bytes.

Raises nothing.

### `[]`

```text
func `[]`(d: PdfDict; key: string): lent PdfObject
```

Borrows the value for `key`. Raises `KeyError` if the key is absent.

Raises: KeyError.

### `[]=`

```text
proc `[]=`(d: var PdfDict; key: string; value: sink PdfObject)
```

Replaces a value in place or appends an entry for a new key.

Raises nothing.

### `initPdfDict`

```text
func initPdfDict(entries: sink seq[tuple[key: string, value: PdfObject]]): PdfDict
```

Builds a dictionary from raw keys and values. A repeated key keeps its first position and its last value. Takes ownership when the caller no longer needs `entries`. Takes O(n log n) time for bounded key lengths.

Raises nothing.

### `getOrDefault`

```text
func getOrDefault(d: PdfDict; key: string; default = PdfObject()): PdfObject
```

Returns the value for `key`, or `default` if it is absent.

Raises nothing.

### `del`

```text
proc del(d: var PdfDict; key: string)
```

Removes `key` if present, preserving the order of the other entries.

Raises nothing.

### `pairs`

```text
iterator pairs(d: PdfDict): (string, lent PdfObject)
```

Iterates over raw keys and their values in insertion order.

Raises nothing.

### `==`

```text
func `==`(a, b: PdfObject): bool
```

Compares kind and content recursively, including dictionary key order.

Raises nothing.

## nimPDFio/pagetext

### `text`

```text
proc text(r: var PdfReader; page: PdfPage; rules = TextRules();
          stop: PdfStop = nil): PageText
```

The words and lines of a page as a viewer shows it at first: with the layers that the file switches on, and with the text of stamps, filled form fields and other annotations that show on the screen, after that of the page. `page` must come from the same reader.

A page without text, such as a scan, gives an empty `text` and no error. `notes` tells what is guessed or left out. `tnSkipped` counts each operator whose text has no usable font or that loses letters too far out for a `float32` (when the font is not in the file, only if all are lost), and each stream or form that cannot be unpacked, the look of an annotation among them, which may hold text or not, also in a layer that is switched off. It counts nothing that hides no text: a damaged operator, a form that draws itself, and an annotation without a look for its state, or with one that has no place on the page. `drawList` of `nimPDFio/draw/interpret` tells of those. A stream whose data is cut or damaged is used as far as it unpacks, and `notes` of the reader says so. No note tells of text that a pattern paints.

`page` of the result is found by the page's `id`: of a page that is listed twice it is the first, and it is -1 for one that has no object of its own.

Looks through all pages of the file for its layers each time. `pageTexts` does so once.

Every error is a `PdfError`: `PdfLimitError` when the text passes `maxTextBytes` or the page another limit, and `PdfStoppedError` when `stop` returns true.

Raises: PdfError, PdfLimitError, PdfStoppedError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `pageTexts`

```text
iterator pageTexts(r: var PdfReader; rules = TextRules(); stop: PdfStop = nil): PageText
```

The text of each page in turn, as `text` gives it, holding one page at a time.

A page that cannot be read comes without text and says why in `failed`, and the next one follows. A passed limit and a `stop` that returns true end the loop with `PdfLimitError` and `PdfStoppedError`. `stop` is not asked while the pages and layers of the file are listed, before the first page.

Raises: PdfError, PdfLimitError, PdfStoppedError, PdfSyntaxError, PdfUnsupportedError.

### `findText`

```text
proc findText(r: var PdfReader; what: string; find = FindRules();
              rules = TextRules(); stop: PdfStop = nil): seq[TextMatch]
```

Every place of `what` in the file, page by page. Reads all pages: to find several texts, go through `pageTexts` once and search each page.

A page that cannot be read has no places, and nothing here tells of it. `failed` of `pageTexts` does. Raises like `pageTexts`.

Raises: PdfError, PdfLimitError, PdfStoppedError, PdfSyntaxError, PdfUnsupportedError.

## nimPDFio/paint/color

### `Rgb`

```text
Rgb = object
  red*, green*, blue*: float64
```

A colour of the screen (sRGB), each part 0 to 1.

## nimPDFio/places

### `PlaceView`

```text
PlaceView = enum
  pvXyz = "XYZ",            ## With `left` and `top` in the window's upper left corner, at `zoom`.
  pvFit = "Fit",            ## The whole page.
  pvFitH = "FitH",          ## Its full width, with `top` at the upper edge of the window.
  pvFitV = "FitV",          ## Its full height, with `left` at the left edge of the window.
  pvFitR = "FitR",          ## The rectangle `left`, `bottom`, `right`, `top`.
  pvFitB = "FitB",          ## The box around all that the page draws.
  pvFitBH = "FitBH",        ## The width of that box, with `top` at the upper edge.
  pvFitBV = "FitBV"          ## The height of that box, with `left` at the left edge.
```

How a page is brought into the window.

### `PagePlace`

```text
PagePlace = object
  view*: PlaceView
  left*, bottom*, right*, top*: Option[float64] ## In the page's own units. None means that the window keeps what it has.
  zoom*: Option[float64]     ## 1 is the natural size. None keeps the zoom.
```

The part of a page to show. By default the window stays as it is. The numbers that `view` does not name are none.

## nimPDFio/read/unpack

### `FilterKind`

```text
FilterKind = enum
  fkAsciiHex = "ASCIIHexDecode", fkAscii85 = "ASCII85Decode",
  fkLzw = "LZWDecode", fkFlate = "FlateDecode", fkRunLength = "RunLengthDecode",
  fkCrypt = "Crypt", fkDct = "DCTDecode", fkJpx = "JPXDecode",
  fkCcitt = "CCITTFaxDecode", fkJbig2 = "JBIG2Decode"
```

The filters of the PDF standard. `$` gives the full name.

### `StreamData`

```text
StreamData = object
  data*: seq[byte]           ## Bytes, not text: inflated data comes in this form and is moved here, never copied.
  imageFilter*: Option[FilterKind] ## `fkDct` to `fkJbig2` when `data` is still packed for that image decoder.
  imageParms*: PdfDict       ## The parameters of `imageFilter`. Values inside can be references.
```

A stream after its byte filters.

## nimPDFio/reader

### `PdfReader`

```text
PdfReader = object
```

An open file that owns its bytes and cache. Construct with `openPdf`. A reader can be moved or borrowed by a proc. It cannot be copied.

### `PdfFound`

```text
PdfFound = object
  id*: PdfRef                ## The last reference followed. Its number is 0 for a direct value.
  value*: PdfObject          ## Never a reference. A stream is here without its data.
```

What `lookUp` found.

### `openPdf`

```text
proc openPdf(data: sink string; limits = PdfLimits(); password = ""): PdfReader
```

Opens a file from its bytes and takes ownership of them. Reads the header, the cross-reference tables and the trailers, but no object, except those that the `/Encrypt` and `/ID` of a protected file refer to.

A protected file opens with its user's or its owner's `password`, in UTF-8, and what is loaded from it is clear. These stay as stored, as a protected file never encrypts them: the `/Encrypt` dictionary and `/ID`, a cross-reference stream, the `/Contents` of a signature, and what the file says is clear, such as its metadata or a stream with the `Crypt` filter `Identity`. The empty password is tried as well; when only that one fits, `notes` says so. What the owner allows is not enforced.

An `/Encrypt` that leads to a value which is no dictionary, or to no object, is noted, and the file is read as unprotected. Before an object counts as free or absent there, the file is scanned as `load` does for a wrong entry. An object of another generation than the reference says is read, and noted when it is the dictionary that protects the file. An update that added `/Encrypt` is noted: a table without it stands before the table whose `/Prev` names it. The two tables of a linearized file are no such update, as the named one stands behind.

If these cannot be read or exceed a limit, the whole file is scanned for its objects and its trailer, and `notes` says so. The last object of a number counts, and an object that an update freed is there again. A protected file opens like any other when that trailer leads to its `/Encrypt` dictionary. In a file with cross-reference streams or object streams the last sound table counts instead, with `nkTableFound` in `notes`: one that can be read, whose `/Root` is in use and most of whose entries lead to their objects. Changes behind it are not shown. Up to 1,024 bytes may precede the header. Offsets in the file count from the header, while the `offset` of a `PdfSyntaxError` counts from the start of `data`. Raises the first error, a `PdfSyntaxError` or `PdfLimitError`, when the scan finds no object, and `PdfLimitError` for an object number above `maxObjects`. Raises `PdfUnsupportedError` for a damaged file that has cross-reference streams or object streams but no sound table, or whose trailer does not lead to the `/Encrypt` that something else tells of.

For a protected file, raises `PdfPasswordError` when neither password fits, `PdfUnsupportedError` for a protection that is not known, whose `feature` names it, and for an `/Encrypt` that only an older trailer has, `PdfSyntaxError` for one that has lost its `<<`, is too damaged to try a password or leads to an object which cannot be read, and `PdfLimitError` for more than `maxFilters` crypt filters.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

### `trailer`

```text
func trailer(r: PdfReader): lent PdfDict
```

Borrows the newest trailer. Its `/Root` refers to the document catalog. For a table that is a stream it is the stream's dictionary, with entries such as `/W`. It is empty when a damaged file has neither a trailer nor a catalog.

Raises nothing.

### `bytes`

```text
func bytes(r: PdfReader): lent string
```

Borrows the whole file as it was given to `openPdf`. The strings and streams of a protected file are encrypted there.

Raises nothing.

### `limits`

```text
func limits(r: PdfReader): PdfLimits
```

Returns the limits the file was opened with.

Raises nothing.

### `notes`

```text
func notes(r: PdfReader): seq[PdfNote]
```

Lists the faults worked around so far, each once, in the order they were met. Loading an object or unpacking its data can add to the list.

Raises nothing.

### `holderOf`

```text
func holderOf(r: PdfReader; num: int32): int32
```

The object stream that holds object `num`, or 0 when it stands in the file.

Raises nothing.

### `refs`

```text
func refs(r: PdfReader): seq[PdfRef]
```

Lists the objects in use, ascending by number. None of them is loaded, so some may turn out to be damaged. A scan that corrects the table can add to the list.

Raises nothing.

### `fileEnd`

```text
func fileEnd(r: PdfReader): PdfFileEnd
```

Tells what an update behind this file has to go on from. A wrong entry is found only when an object is loaded through it, as `load` says. So `rebuilt`, `places` and `highestNum` can change with a call of `load`. Copies the trailer and follows the chain of free objects. For a file whose tables were rebuilt it also reads the header of every object, and leaves out of `places` those that `load` does not find.

Raises nothing.

### `lookUp`

```text
proc lookUp(r: var PdfReader; value: sink PdfObject): PdfFound
```

Follows `value` while it is a reference, and leaves the data of a stream in the file. A damaged object, or a circle of references, counts as null and is noted. Raises `PdfLimitError` when an object exceeds a limit, and after `maxReferenceHops` references that form no circle. Raises `PdfUnsupportedError` for an object whose object stream has a filter that `decoded` refuses.

Raises: PdfError, PdfLimitError, PdfUnsupportedError.

### `load`

```text
proc load(r: var PdfReader; at: PdfRef): PdfObject
```

Returns the object that `at` refers to, or null when the object is free or absent or has another generation. An empty object returns null and adds a note. An object that is itself a reference comes back as one, which `resolve` follows. A stream comes back with its data as stored, still encoded, and without its `/Length`: the length of `streamData` says it, even where the file's was wrong. In a protected file, strings and data are decrypted, and a note names an object where they are cut or damaged. The `/Encrypt` dictionary, `/ID`, cross-reference streams and the `/Contents` of a dictionary with a `/ByteRange`, a signature, come as they stand. A `/Length` that leads to `endstream` is believed. Otherwise the end of the data is searched for up to the next object or cross-reference table. Notes record any repaired length, start or missing closing marker. Parsed objects and their cache slots are kept up to about `maxCachedBytes`, which they share with unpacked object streams and the colour spaces of `keepSpace`. A cached stream holds the position of its data. The first entry that leads to no object, or to another one, has the whole file scanned for its objects, once. The entries that are wrong then lead to the last object of their number, and `notes` says so. An object that was null because its table starts at a wrong number can be loaded from then on. Raises `PdfSyntaxError` when the scan does not find the object either, or would refuse the file, or when the object is damaged, and `PdfLimitError` when it exceeds a limit. Such an object is read once: the kind, the words and the `offset`, `limit` or `feature` of its error are kept like a parsed object, and every call raises an error of its own with them, which the caller may hold or change. An object that lies in an object stream is null instead, and noted, when it cannot be read there. The object stream is unpacked at the first call for one of its objects and kept up to `maxCachedBytes`, ahead of the parsed objects and of colour spaces kept by reference. Raises `PdfLimitError` when it takes more than `maxDecodedStreamBytes` or lists more than `maxObjectStreamObjects` objects, and `PdfUnsupportedError`, whose `feature` names it, for a filter that `decoded` refuses. Raises that also when the crypt filter of a stream has an unknown method.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

### `streamPlace`

```text
proc streamPlace(r: var PdfReader; at: PdfRef): Slice[int]
```

Returns where the data of the stream `at` lies in `bytes`, still encoded: the same bytes that `load` gives as `streamData`, but in a protected file still encrypted. The slice is empty for a stream without data, for an object of another kind, and for one that is free or absent. An object that is itself a reference is not followed. Adds the notes and raises the errors of `load`, but copies no data.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

### `resolve`

```text
proc resolve(r: var PdfReader; value: sink PdfObject): PdfObject
```

Follows `value` while it is a reference and returns the first object that is none. Any other value comes back as it is. Raises like `load`, and `PdfLimitError` after `maxReferenceHops` references, which also ends a circle of them.

Raises: PdfError, PdfLimitError, PdfSyntaxError, PdfUnsupportedError.

## nimPDFio/serialize

### `addPdf`

```text
proc addPdf(dst: var string; o: PdfObject)
```

Appends the file bytes of one PDF object. Supply any separator needed between the existing bytes in `dst` and the object. A real is written without an exponent, in the fewest digits that read back as the same float64. That takes at most 327 bytes. A whole one below 1e17 has no point, so it reads back as an integer. A zero byte in a name is written as `#00`. Raises `PdfValueError` for non-finite reals, nested streams, and non-positive reference numbers. On error, `dst` retains its original bytes. A stream's `/Length` is written from its data. Stream data is appended directly after the stream dictionary is validated. Use a separate destination string when appending a stream.

Raises: PdfValueError.

### `addPdf`

```text
proc addPdf(dst: var string; dict: PdfDict; data: openArray[char])
```

Appends the file bytes of a stream whose encoded data stays with the caller: the same bytes, and the same errors, as for `toPdf(dict, data)`, without a string of the data on the way. `data` must not be part of `dst`.

Raises: PdfValueError.

## nimPDFio/stdfonts

### `StandardFont`

```text
StandardFont = enum
  sfCourier = "Courier", sfCourierBold = "Courier-Bold",
  sfCourierOblique = "Courier-Oblique",
  sfCourierBoldOblique = "Courier-BoldOblique", sfHelvetica = "Helvetica",
  sfHelveticaBold = "Helvetica-Bold", sfHelveticaOblique = "Helvetica-Oblique",
  sfHelveticaBoldOblique = "Helvetica-BoldOblique",
  sfTimesRoman = "Times-Roman", sfTimesBold = "Times-Bold",
  sfTimesItalic = "Times-Italic", sfTimesBoldItalic = "Times-BoldItalic", sfSymbol = "Symbol", ## Also takes Δ (U+0394), Ω (U+03A9) and μ (U+03BC). They share the glyphs
                                                                                                ## of increment (U+2206), ohm (U+2126) and micro (U+00B5), and copy out as those.
  sfZapfDingbats = "ZapfDingbats"
```

The 14 fonts every PDF viewer has, so none is stored in the file. The Courier ones give every character 600 units per thousand of the font size; the others have a width for each character, taken from Adobe's metrics. No kerning is applied. Poppler reports regular Courier ± a little wider: 13.869 pt at size 23, against these 13.8.

Courier, Helvetica and Times show the characters of WinAnsiEncoding. `sfSymbol` shows Greek letters and mathematical signs, including €. `sfZapfDingbats` shows ornaments such as ✓, ★ and ❨❩. Each of these two has its own set of characters, which has no Latin letters. The space is in both.

### `PdfEncodingError`

```text
PdfEncodingError = object of PdfValueError
  rune*: Rune                ## The first unsupported character.
```

A font cannot write a character: a standard font has no code for it, a font file no sound glyph.

### `firstUnencodable`

```text
func firstUnencodable(font: StandardFont; s: string): int
```

Returns the UTF-8 byte index of the first character `font` cannot show, or -1 if all fit. Invalid UTF-8 raises `PdfValueError`.

Raises: PdfValueError.

### `textWidth`

```text
func textWidth(font: StandardFont; size: float64; s: string): float64
```

Returns the advance in points for UTF-8 text at the given point size, without kerning, as `Content.text` draws it. Raises `PdfEncodingError` for an unsupported character. The message names a TrueType font to try only for a character one can write: not for a line end or a script `FontFace` refuses. Raises `PdfValueError` for invalid UTF-8 or a size outside 0.000001 to 1e12 points.

Raises: PdfEncodingError, PdfValueError.

## nimPDFio/write/fontface

### `FontFace`

```text
FontFace = object
```

A TrueType font file, read once to measure text and to write it with `Content.text`.

A copy is another name for the same font and equal to it. It costs no memory, and any number of threads may use copies at once, each its own, because nothing in the font changes. The font is freed with its last copy. The default value is no font: every call raises `PdfValueError` for it.

### `EmbeddingLevel`

```text
EmbeddingLevel = enum
  elUnstated,               ## The file does not say, or the table that would is missing or damaged.
  elInstallable,            ## Without limit.
  elRestricted,             ## Not without leave of the font's maker.
  elPreviewPrint,           ## In documents that are read and printed.
  elEditable                 ## Also in documents that are edited.
```

How far a font file lets itself be put into documents: fsType in its OS/2 table.

### `EmbeddingRights`

```text
EmbeddingRights = object
  level*: EmbeddingLevel
  wholeFontOnly*: bool       ## The font asks not to be cut down to the letters used.
  bitmapsOnly*: bool         ## Only bitmaps may be embedded, not the outlines.
```

What a font file says about being embedded.

### `=destroy`

```text
proc `=destroy`(font: FontFace)
```

Lets go of the font, which is freed with its last copy.

Raises nothing.

### `=wasMoved`

```text
proc `=wasMoved`(font: var FontFace)
```

Leaves the default value, which is no font.

Raises nothing.

### `=dup`

```text
proc `=dup`(source: FontFace): FontFace
```

Gives another name for the same font.

Raises nothing.

### `=copy`

```text
proc `=copy`(target: var FontFace; source: FontFace)
```

Makes `target` another name for the font of `source`.

Raises nothing.

### `newFontFace`

```text
proc newFontFace(data: sink string; index: Natural = 0): FontFace
```

Reads a TrueType font file and keeps its bytes. `index` picks a font of a collection. For the bundled fonts, use `liberationFace` of `nimPDFio/liberation`.

Every glyph is looked at here, so that the font itself cannot fail later. A character whose glyph is damaged counts as one that the font lacks: ask `firstUnencodable`. Reading the same bytes twice gives two fonts, each with bytes of its own. Whether the font may be embedded is not judged: see `embedding`.

Raises `PdfSyntaxError` for a damaged file and when a glyph lacks a width, as all do when hhea counts none. A left side bearing that hmtx does not hold does not refuse the font: the outline moves nothing. `PdfUnsupportedError` is raised for CFF outlines, a WOFF file and a font without a Unicode table, as symbol fonts are. A table of only letters this build does not write is kept; `textWidth` refuses them by the script's name.

Raises: PdfLimitError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `name`

```text
func name(font: FontFace): string
```

The font's PostScript name, such as `DejaVuSans-Bold`, empty when the file has none.

Raises: PdfValueError.

### `embedding`

```text
func embedding(font: FontFace): EmbeddingRights
```

What the font file says about being embedded in documents. Nothing in the library acts on it: whether the font may be embedded is the caller's to decide.

Raises: PdfValueError.

### `ascent`

```text
func ascent(font: FontFace; size: float64): float64
```

How far the font reaches above the baseline, in points at the given size. Raises `PdfValueError` for a size outside 0.000001 to 1e12 points.

Raises: PdfValueError.

### `descent`

```text
func descent(font: FontFace; size: float64): float64
```

How far the font reaches below the baseline, in points: a negative number. Raises as `ascent` does.

Raises: PdfValueError.

### `lineGap`

```text
func lineGap(font: FontFace; size: float64): float64
```

The room in points that the font wants between the descent of one line and the ascent of the next, often 0. Raises as `ascent` does.

Raises: PdfValueError.

### `firstUnencodable`

```text
func firstUnencodable(font: FontFace; s: string): int
```

Returns the UTF-8 byte index of the first character that `textWidth` refuses, or -1 if it takes them all. Invalid UTF-8 raises `PdfValueError`.

Raises: PdfValueError.

### `textWidth`

```text
func textWidth(font: FontFace; size: float64; s: string): float64
```

Returns the advance in points for UTF-8 text at the given point size: the widths that the font file has for the letters, added up. Each letter stands for itself, from left to right: there is no kerning, and there are no ligatures. Marks of Thai, Lao, Tai Viet and New Tai Lue, and U+200D, may sit poorly.

Raises `PdfEncodingError` for a character that the font lacks and for a control character such as a line end, including U+2028 and U+2029, `PdfUnsupportedError` for one of a script that runs from right to left or whose letters join or change places, and `PdfValueError` for invalid UTF-8 or a size outside 0.000001 to 1e12 points.

Raises: PdfEncodingError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

## nimPDFio/write/image

### `ImageHandle`

```text
ImageHandle = object
```

Stands for one picture of one document, from `addJpeg`, `addPng` or `addImage`. A plain value to copy, compare and hand to other threads. The default value stands for no picture.

## nimPDFio/write/layer

### `LayerHandle`

```text
LayerHandle = object
```

Stands for one layer of one document, from `addLayer`. A plain value to copy, compare and hand to other threads. The default value stands for no layer.

## nimPDFio/write/links

### `LinkTarget`

```text
LinkTarget = object
```

Where a link leads, from `toWeb` or `toPage`. The default value leads nowhere, and `Content.link` refuses it.

### `toPage`

```text
func toPage(number: int; place = PagePlace()): LinkTarget
```

Leads to a page of the same document by its number from 0, in the order of adding. It may come later: `finish` raises when it never came. `place` says how the page opens. By default the viewer keeps its zoom.

Raises `PdfValueError` for a negative number, and for a `place` with a number beyond 1e12 or not finite, a zoom that is not above 0, a number that its `view` does not name, or `pvFitR` without all four sides.

Raises: PdfValueError.

### `toWeb`

```text
func toWeb(address: string): LinkTarget
```

Leads to a web address, or to another one with a scheme, such as `mailto:` or `tel:`. Spaces and characters beyond ASCII are written as `%XX` for each byte. All else stays as given, also a `%XX` in it.

Raises `PdfValueError` for an empty address, malformed UTF-8 (including overlong forms, surrogates and values above U+10FFFF), a control character, a missing scheme or `javascript:` in any case of letters.

Raises: PdfValueError.

## nimPDFio/write/report

### `Report`

```text
Report = object
```

Owns a document, an open page, headings waiting for their following block and the last row of an open table. Start with `initReport` and call `finish` before taking the last byte chunk.

### `left`

```text
func left(r: Report): float64
```

The left text edge in points.

Raises nothing.

### `right`

```text
func right(r: Report): float64
```

The right text edge in points.

Raises nothing.

### `bottom`

```text
func bottom(r: Report): float64
```

The bottom text edge in points from the bottom of the page.

Raises nothing.

### `initReport`

```text
proc initReport(size: PageSize; title = ""; theme = ReportTheme();
                compressionLevel: range[0 .. 9] = 1; footer = "Page $page"): Report
```

Starts a report with a fixed page size and theme. Raises `PdfValueError` for a margin outside 0..1e12 points, when the margins or page size leave no room for a body line, or when the page dimensions, title, theme's body style or a dimension or colour of `theme.table` cannot be represented.

`footer` is a line in the middle of the bottom margin of each page, also of one drawn by hand. In it `$page` is the number of the page, `$pages` the number of all pages and `$$` a dollar, as in `"Page $page of $pages"` or `"$page/$pages"`. `""` leaves it out. The theme has its size, its colour and its place: right, centred or left.

A line with `$pages` is written by `finish`, one small object for each page.

Also raises `PdfValueError` for another name behind a `$`, for a line that is wider than the page when each number has eight digits, and for a bottom margin that is lower than the line. Text that the body font cannot show raises as in a paragraph.

Raises: PdfEncodingError, PdfError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `document`

```text
proc document(r: var Report): var PdfDocument
```

Gives access to the document for registering resources used on its pages. Use the report to add and finish pages and to take bytes: a page added here has no footer and is not counted in one.

Raises nothing.

### `y`

```text
func y(r: Report): float64
```

The top of the next block in points. When a heading is waiting, gives the position below it as `content` would place it for drawing by hand. Inside a table gives the position below the last row.

Raises nothing.

### `content`

```text
proc content(r: var Report): var Content
```

Gives the open page for hand drawing, placing waiting headings first. Call `need` before it, so that a heading and the drawing share a page. Close any graphics or layer scope before a page can end.

Raises: PdfEncodingError, PdfError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `moveTo`

```text
proc moveTo(r: var Report; y: float64)
```

Sets the top of the next block in points after placing waiting headings. A position below the bottom edge makes the next block start on a fresh page. Raises `PdfValueError` for a coordinate outside ±1e12 points and for a link wholly outside the open page.

Raises: PdfEncodingError, PdfError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `newPage`

```text
proc newPage(r: var Report)
```

Places waiting headings, writes the current page if used, and resets y to the top margin. Raises `PdfValueError` if a drawing scope is still open or a link lies wholly outside the page. The link stays on the open page. Replace `r.content` with corrected content before trying again.

Raises: PdfEncodingError, PdfError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `need`

```text
proc need(r: var Report; height: float64)
```

Makes sure that `height` points remain on the page. Call it before drawing by hand. Starts a page if fewer remain, and takes waiting headings along to it.

Raises `PdfValueError` for a negative height, for one that does not fit a page together with the heading above it, and for an open scope or wholly off-page link at a page break. The report then stays as it was.

Raises: PdfEncodingError, PdfError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `space`

```text
proc space(r: var Report; height: float64)
```

Advances y by `height` points. A space that does not fit ends the page, and the next one starts at its top. A space after a heading keeps the heading waiting, and moves with it to the page of what follows. Use `moveTo(r.y - h)` for room at the top of a page. After a space has ended the page, a second one is swallowed too, until something else comes. Raises `PdfValueError` like `need`, including for a wholly off-page link even when the space would fit.

Raises: PdfEncodingError, PdfError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `heading`

```text
proc heading(r: var Report; text: sink string; level: range[1 .. 3] = 1)
```

Queues a heading at one of three theme sizes. A following paragraph keeps its first two lines with the heading, or its only line if it has one. Consecutive headings stay together when there is room. A `space` between them and what follows counts as well. Before drawing by hand, `need` keeps the heading with the drawing. Empty text consumes no space. Text that cannot fit raises `PdfValueError`, as does a link wholly outside the open page.

Raises: PdfEncodingError, PdfError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `paragraph`

```text
proc paragraph(r: var Report; parts: varargs[ReportPart, toReportPart])
```

Wraps strings, whole numbers, `bold`, `italic` and `textRun` parts together. Paragraphs of four or more lines keep at least two lines together on each page. Empty text consumes no space. A layout error gives the block number and leaves the report as it was before the call. So does the error for a link wholly outside the open page. A `from ... import` that names `paragraph` has to name `toReportPart` too.

Raises: PdfEncodingError, PdfError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

### `picture`

```text
proc picture(r: var Report; handle: ImageHandle; width, height: float64;
             align: TextAlign = taLeft)
```

Draws a picture as a block of its own, stretched to `width` by `height` points, at the left, the centre or the right between the margins. `handle` comes from `r.document.addPng`, `addJpeg` or `addImage`, and may be used any number of times: the file holds the picture once. The room after it is that after a paragraph.

A picture that does not fit the rest of the page starts the next one. Of several waiting headings the last always goes with it, those before it when there is room. It is never cut or shrunk. Text does not run around it, the height is not worked out from the width, there is no caption, and no text for screen readers is written.

Raises `PdfValueError` for a handle that is not of this report's document, a width or height outside 0.000001..1e12 points, a width beyond the margins, a height that does not fit a page together with the heading above it, an open table, a link wholly outside the open page and an open scope at a page break. The report then stays as it was.

Raises: PdfError, PdfValueError.

### `beginTable`

```text
proc beginTable(r: var Report; columns: openArray[TableColumn])
```

Starts a table as wide as the text, or narrower when every column has a width in points. Give it its rows with `row` and close it with `endTable`, which also takes a total. Until then every other call that draws, moves or ends a page raises `PdfValueError`.

The titles of the columns are the head. It is drawn with the first row, so that a table without rows and without a total leaves no trace, and again on each page that the table reaches.

Raises `PdfValueError` for no column, a width or share not above 0 and up to 1e12, widths that do not fit the page or leave nothing for the shares, a column without room for text, a title with a word wider than its column, and a link wholly outside the open page. The report then stays as it was.

Raises: PdfError, PdfValueError.

### `row`

```text
proc row(r: var Report; cells: varargs[ReportPart, toReportPart])
```

Adds a row to the open table, with one cell for each column. A cell is what a paragraph takes as a part: a string, `bold`, `italic`, a `textRun`, or a whole number. A float does not compile: format it first, which says how it is rounded.

Text wraps in its cell as in a paragraph, and the highest cell sets the height of the row. A row is never torn: one that does not fit goes to the next page, below a new head. The first one takes the heading above the table along.

The row is checked at once and drawn when the next one or `endTable` comes, so memory does not grow with the number of rows.

A `from ... import` that names `row` has to name `toReportPart` too.

Raises `PdfValueError` for a row without exactly one cell for each column, for a word wider than its column, for a row that is higher than a page with the head above it, for a link wholly outside the open page, and for an open scope at a page break. The message has the numbers of row and column, counted from 1. Every row given is counted, so a refused one keeps its number, and the table goes on with the next as if it had not been given.

Raises: PdfError, PdfValueError.

### `row`

```text
proc row(r: var Report; cells: openArray[string])
```

Adds a row of plain text, for cells that come from data as an array or a seq.

Raises: PdfError, PdfValueError.

### `endTable`

```text
proc endTable(r: var Report; cells: varargs[ReportPart, toReportPart])
```

Draws the last row and closes the table. The next block, or what is drawn by hand, goes on below it.

Cells given here are the total, one for each column, taken as `row` takes them: `r.endTable("Total", "", "60.40")`. A plain cell takes the font of the head, a rule stands above the total and none below it; `TableStyle` has its values. The total is never on a page without the last row: when both do not fit, the row goes to the next page with it, below the head. A table without rows draws nothing, unless it has a total: that is a result of its own, so the head and the total are drawn.

A `from ... import` that names `endTable` has to name `toReportPart` too.

Raises `PdfValueError` without an open table, for a link wholly outside the open page, and for an open scope at a page break. For a total it also raises what `row` raises for cells, and when the total, the last row and the head, together with a heading that still waits above the table, are higher than a page. The message names the total and the column. The table then stays open and as it was, so that another total can be given.

Raises: PdfError, PdfValueError.

### `endTable`

```text
proc endTable(r: var Report; cells: openArray[string])
```

Closes the table with a total of plain text, for cells that come from data as an array or a seq. An empty one ends the table without a total.

Raises: PdfError, PdfValueError.

### `take`

```text
proc take(r: var Report): string
```

Transfers PDF bytes written so far. Keep every chunk in order, including the one after `finish`. The open page stays in the report. Without `finish` the chunks are no complete PDF.

Raises nothing.

### `finish`

```text
proc finish(r: var Report)
```

Places any final headings and writes the last page, the footers if they name the number of all pages, and the PDF trailer. Raises `PdfValueError` for an empty report, an open table, an open drawing scope or a link to a page that never came. A link wholly outside the page also raises and stays on the open page. Replace `r.content` with corrected content before trying again. After success use `take` to collect the last bytes.

Raises: PdfEncodingError, PdfError, PdfSyntaxError, PdfUnsupportedError, PdfValueError.

## nimPDFio/write/reporttable

### `ColumnWidth`

```text
ColumnWidth = object
```

A width in points or a share of what is left. Made with `share`, or by giving `column` a number.

### `TableColumn`

```text
TableColumn = object
```

Made with `column` or `numberColumn`.

### `TableStyle`

```text
TableStyle = object
  headFont*: TextFont = (fromFile: false, face: (shared: nil),
                         standard: sfHelveticaBold)
  headColor*: PdfColor = (space: csRgb, channels: [0.11, 0.23, 0.32, 0.0]) ## Of the text in the head and of the rule above the total.
  headFill*: PdfColor = (space: csRgb, channels: [0.9, 0.94, 0.96, 0.0]) ## Behind the head.
  ruleColor*: PdfColor = (space: csRgb, channels: [0.78, 0.83, 0.86, 0.0])
  ruleWidth*: float64 = 0.5  ## Of the rule under the head and each row. 0 draws none.
  cellSide*: float64 = 8.0   ## Room at the left and at the right of the text in a cell.
  cellAbove*: float64 = 7.0  ## Room above the text of a row.
  cellBelow*: float64 = 6.5  ## Room between the text of a row and its rule.
  totalRuleWidth*: float64 = 1.0 ## Of the rule above the total, in `headColor`. 0 draws none.
  gap*: float64 = 12.0       ## Extra room after a table.
```

The look of a table, with dimensions in points. A plain cell takes the body font, size and colour of the theme; `bold`, `italic` and a `textRun` take their own. The head takes the theme's size and line gap. A plain cell of the total takes `headFont`.

### `share`

```text
func share(part: float64): ColumnWidth
```

A share of the width that the columns with a width in points leave. A column with `share(2)` gets twice as much as one with `share(1)`.

Raises nothing.

### `column`

```text
func column(title: sink string; width = share(1)): TableColumn
```

A column of text, which starts at the left.

Raises nothing.

### `column`

```text
func column(title: sink string; width: float64): TableColumn
```

A column of text with a width in points, the room beside the text included.

Raises nothing.

### `numberColumn`

```text
func numberColumn(title: sink string; width = share(1)): TableColumn
```

A column of numbers, which end at the right, as its title does.

Raises nothing.

### `numberColumn`

```text
func numberColumn(title: sink string; width: float64): TableColumn
```

A column of numbers with a width in points, the room beside the text included.

Raises nothing.

## nimPDFio/write/reporttheme

### `ReportTheme`

```text
ReportTheme = object
  bodyFont*: TextFont = (fromFile: false, face: (shared: nil),
                         standard: sfHelvetica)
  boldFont*: TextFont = (fromFile: false, face: (shared: nil),
                         standard: sfHelveticaBold)
  italicFont*: TextFont = (fromFile: false, face: (shared: nil),
                           standard: sfHelveticaOblique)
  headingFont*: TextFont = (fromFile: false, face: (shared: nil),
                            standard: sfHelveticaBold)
  bodySize*: float64 = 11.0
  headingSizes*: array[1 .. 3, float64] = [23.0, 17.0, 13.0]
  bodyColor*: PdfColor = (space: csRgb, channels: [0.13, 0.17, 0.21, 0.0])
  headingColor*: PdfColor = (space: csRgb, channels: [0.11, 0.23, 0.32, 0.0])
  lineGap*: float64 = 4.0    ## Minimum room below the baseline.
  headingAbove*: array[1 .. 3, float64] = [18.0, 14.0, 8.0] ## Extra room above a heading of each level, none at the top of a page.
  headingBelow*: array[1 .. 3, float64] = [10.0, 6.0, 3.0] ## Extra room below a heading of each level.
  paragraphGap*: float64 = 8.0 ## Extra room after a paragraph.
  left*, right*: Option[float64] ## `none` leaves a column of 425 points in the middle, with margins of at least 28.
  top*: Option[float64]      ## `none` is a twelfth of the page's height, at least 28.
  bottom*: Option[float64]   ## `none` is 10 more than `top` at `none`, at least 52.
  footerSize*: float64 = 8.0 ## Of the line with the page number, in `bodyFont`.
  footerColor*: PdfColor = (space: csRgb, channels: [0.36, 0.41, 0.46, 0.0])
  footerAlign*: TextAlign = taRight ## Where that line stands between the side margins.
  table*: TableStyle         ## The look of every table.
```

Fonts, colours and dimensions in points. A margin left at `none` is worked out from the page's size, for lines of 60 to 90 letters on A4 and Letter. Set one with `some(36.0)`; the others are still worked out.

Set a font with `toTextFont`, as in `ReportTheme(bodyFont: toTextFont(sfTimesRoman))`. `toTextFont(newFontFace(bytes))` takes a font file. The fonts that are not set stay as they are, and the head of a table has its own in `table.headFont`.

### `ReportPart`

```text
ReportPart = object
  case
  of psRun:
  else:
```

Text of a paragraph or of a table's cell in a theme style or in an explicit `TextRun`.

### `toReportPart`

```text
func toReportPart(text: sink string): ReportPart
```

Uses the theme's body style.

Raises nothing.

### `toReportPart`

```text
func toReportPart(run: sink TextRun): ReportPart
```

Uses the run's font, size and optional colour.

Raises nothing.

### `toReportPart`

```text
func toReportPart(part: sink ReportPart): ReportPart
```

Keeps the selected style when a paragraph mixes strings and parts.

Raises nothing.

### `toReportPart`

```text
func toReportPart(number: SomeInteger): ReportPart
```

Writes a whole number in digits, in the theme's body style. There is none for a float: how it is rounded is the caller's, as in `formatFloat(x, ffDecimal, 2)`.

### `bold`

```text
func bold(text: sink string): ReportPart
```

Uses the theme's bold body font.

Raises nothing.

### `italic`

```text
func italic(text: sink string): ReportPart
```

Uses the theme's italic body font.

Raises nothing.

## nimPDFio/write/textlayout

### `TextFont`

```text
TextFont = object
  case fromFile*: bool       ## True when `face` is used; false when `standard` is used.
  of true:
    face*: FontFace          ## The embedded font face when `fromFile` is true.
  of false:
    standard*: StandardFont  ## The standard font when `fromFile` is false.
```

One of the 14 standard fonts or a font file. Made with `toTextFont`.

### `toTextFont`

```text
func toTextFont(font: StandardFont): TextFont
```

One of the 14 standard fonts, as `toTextFont(sfTimesRoman)`.

Raises nothing.

### `toTextFont`

```text
func toTextFont(font: FontFace): TextFont
```

The font of a file, as `toTextFont(newFontFace(bytes))`.

Raises nothing.

### `TextRun`

```text
TextRun = object
  text*: string              ## The Unicode text to wrap.
  font*: TextFont            ## The font used to measure and draw the text.
  size*: float64             ## In points.
  color*: Option[PdfColor] ## Without one the text takes the theme's body colour in a report, and elsewhere the
                           ## fill colour in force where it is drawn.
```

Text in one font, size and colour. Made with `textRun`.

### `textRun`

```text
func textRun[F: StandardFont | FontFace](text: sink string; font: F;
    size: float64): TextRun
```

Text in a font and a size of its own, in points. In a report it takes the theme's body colour. The text, the font and the size are checked when the run is laid out, in a report by the call that is given it.

### `textRun`

```text
func textRun[F: StandardFont | FontFace](text: sink string; font: F;
    size: float64; color: PdfColor): TextRun
```

Text in a font, a size and a colour of its own. The colour is checked with the rest.

### `TextAlign`

```text
TextAlign = enum
  taLeft, taRight, taCentre
```

Where text or a picture stands in the width there is for it, such as that between the margins of a page.

### `breakable`

```text
func breakable(address: string): string
```

The text with a zero-width space (U+200B) wherever a line may end in it, for a web address, a file path, an e-mail address or other text without blanks. A report prints and a reader copies the address, without a sign more.

A line may end in these places.

- Behind a run of `/` or `\`, so `https://` stays whole.

- Behind `?`, `&`, `=`, `#`, `;`, `,`, and behind a `:` that no `/` or `\` follows.

- In front of `.`, `-`, `_`, `~`, `%` and `@`, unless the preceding character is `.` or `-`. This avoids adding a break after a full stop or hyphen that could read as the sentence's punctuation.

No mark is added at the start or the end, between `%` and two hex digits, or beside a zero-width space that the text holds, which stays. Nothing is checked and nothing raises: bytes that are no UTF-8 stay, and are refused where the text is laid out.

A piece without such a place that is wider than its line is still refused, by name. Use the result where text is wrapped, as in a report: `Content.text` in a standard font cannot encode U+200B.

Raises nothing.

## nimPDFio/xref

### `PdfNote`

```text
PdfNote = object
  what*: PdfNoteKind
  num*: int32 ## Number of the object to look at: the faulty one, or the one that holds it when
              ## the faulty one has no number of its own. 0 when the note is about the file as a
              ## whole, or about a stream that the reader did not load, or when nothing with a
              ## number holds the faulty one.
```

One fault that was worked around.

### `PdfNoteKind`

```text
PdfNoteKind = enum
  nkFileEnd = "the file does not end with startxref, an offset and %%EOF",
  nkPrevLoop = "/Prev leads back to a cross-reference table already read",
  nkRepeatedEntry = "one cross-reference table gives the object two places",
  nkStreamStart = "the stream keyword is not followed by CR LF or LF",
  nkLengthMissing = "the stream has no usable /Length",
  nkLengthWrong = "the stream\'s /Length does not lead to endstream",
  nkEndobjMissing = "the object is not followed by endobj",
  nkStreamCut = "the stream ends without endstream",
  nkEmptyObject = "the object has no value before endobj",
  nkNulInName = "a name holds #00, which the standard forbids",
  nkPrevZero = "/Prev 0 ends the chain of cross-reference tables", nkTableType = "the stream of a cross-reference table has a missing or wrong /Type",
  nkTableIndex = "the /Index of a cross-reference stream ends in half a pair", nkTableRows = "a cross-reference stream holds more entries than its /Index or /Size says", nkTableRow = "a cross-reference stream has entries of unknown kinds, whose objects count as null", nkRebuiltUnreadable = "the file\'s table of objects cannot be read, so it was rebuilt from the objects", nkRebuiltTooLarge = "the file\'s table of objects exceeds a limit, so it was rebuilt from the objects", nkRebuiltMisplaced = "the file\'s table gives a wrong place for an object, so it was rebuilt from the objects", nkTableFound = "no table where the file says: the last sound one counts, without later changes", nkDecodeParms = "/DecodeParms does not give each filter parameters that it can use",
  nkPredictorZero = "/Predictor 0 is no predictor and is read as none", nkFlateFrame = "the zlib header or checksum of the stream\'s data is missing or wrong",
  nkDataCut = "the stream\'s packed data is incomplete",
  nkDataDamaged = "the stream\'s packed data is damaged", nkCryptEntry = "an entry that says how the file is encrypted is missing or wrong",
  nkCryptCut = "an encrypted string or stream does not end with a whole block",
  nkCryptDamaged = "an encrypted string or stream is damaged at its end", nkPasswordUnneeded = "the file opens without a password, and the one given does not fit", nkCryptAdded = "an update added the protection, and an older trailer has no /Encrypt", nkCryptAbsent = "/Encrypt leads to no dictionary, so the file is read as unprotected", nkPackedCount = "the object stream\'s /N is not the number of objects it lists", nkPackedIndex = "the file\'s table gives a wrong index for the object in its object stream", nkPackedHeader = "a header stands before the object in its object stream, and its number was read",
  nkObjectUnreadable = "the object cannot be read and counts as null", nkRootWrong = "/Root leads to no catalog, so this one was taken by its /Type",
  nkCatalogType = "the catalog has a missing or wrong /Type", nkPageNode = "the page tree holds something that is neither a page nor a node",
  nkPageType = "the page or page tree node has a missing or wrong /Type",
  nkPageKids = "the page tree node has no usable /Kids",
  nkPageKidsLeft = "a page has /Kids, which only a node can show", nkPageCount = "the page tree node\'s /Count is not the number of pages found below it", nkNodeContents = "the page tree node has /Contents, which only a page can show",
  nkPageLoop = "the page tree node is its own ancestor",
  nkPageRepeated = "the page tree holds the object more than once", nkBoxWrong = "a page box is not four numbers around an area, or is off the media box", nkMediaBoxMissing = "the page has no usable media box and is taken as Letter",
  nkRotateWrong = "/Rotate is not a multiple of 90",
  nkUserUnitWrong = "/UserUnit is not a positive number",
  nkResourcesWrong = "/Resources is not a dictionary", nkContentsWrong = "the page\'s /Contents holds something that is not a stream", nkViewportWrong = "the page\'s /VP holds something that is no viewport or measure", nkMapBox = "the map is left out, as its viewport\'s /BBox is not a usable box", nkMapBounds = "the map\'s /Bounds is no outline, so its viewport\'s box is the frame", nkMapPairs = "some of the map\'s control points are not usable and are left out", nkMapPointsFew = "the map is left out, as it has fewer than three usable control points", nkMapSystem = "what the map says of its coordinate system is not wholly usable",
  nkMapTerraGo = "/LGIDict holds something that is no dictionary",
  nkMapMatrix = "the map is left out, as its /CTM places no points", nkMapNeatline = "the map is left out, as its /Neatline, or else the crop box, is no outline", nkMapRegistration = "the map\'s /Registration differs from its /CTM, which is used",
  nkMapParams = "some of the map\'s /Projection or /Display is left out",
  nkLayerList = "/OCProperties or its /OCGs cannot be used",
  nkLayerGroup = "a layer is no dictionary with an object number of its own", nkLayerType = "the layer or membership dictionary has a missing or wrong /Type", nkLayerName = "a layer or configuration has a missing or partly unreadable /Name", nkLayerConfig = "a configuration of the layers has an entry that cannot be used", nkLayerOrder = "/Order holds something that is no listed layer, label or array",
  nkLayerRepeated = "the lists of layers hold the object more than once",
  nkLayerOnAndOff = "the layer is both in /ON and in /OFF",
  nkLayerUnlisted = "pages use layers that /OCProperties does not list", nkLayerSearchCut = "the search for unlisted layers left something out at a limit", nkLayerRuleWrong = "an /OC value holds something unusable, or no listed layer",
  nkLayerRuleLoop = "the visibility expression is a part of itself", nkNamesWrong = "the lists of named places hold something that cannot be used", nkNamesRepeated = "the tree of named places holds an object or a name more than once",
  nkCatalogMissing = "the file has no catalog that can be read",
  nkInfoWrong = "/Info leads to no dictionary, so it gives nothing",
  nkInfoText = "an entry of /Info is no text string, or is partly unreadable",
  nkInfoDate = "a date in /Info is no date, so only its text is given", nkPacketUnread = "the catalog\'s /Metadata leads to no XMP packet that can be read within the limits", nkPacketFault = "the XMP packet is damaged or partly unreadable, and what could be read counts",
  nkTitleDiffers = "/Info and the XMP packet give different titles",
  nkAuthorDiffers = "/Info and the XMP packet give different authors",
  nkSubjectDiffers = "/Info and the XMP packet give different subjects",
  nkKeywordsDiffers = "/Info and the XMP packet give different keywords", nkCreatorDiffers = "/Info and the XMP packet name different programs that made the document", nkProducerDiffers = "/Info and the XMP packet name different programs that made the PDF", nkCreatedDiffers = "/Info and the XMP packet give different dates of creation", nkModifiedDiffers = "/Info and the XMP packet give different dates of change", nkClaimDiffers = "/Info and the XMP packet claim different versions of one standard", nkLangWrong = "the catalog\'s /Lang is no text string, or is partly unreadable",
  nkVersionWrong = "the header or the catalog\'s /Version gives no version", nkBookmarkList = "the list of bookmarks ends early at something that is no dictionary", nkBookmarkEntry = "the title, colour, style or open state of the bookmark is not wholly usable", nkBookmarkRepeated = "the list of bookmarks leads back to an object already used, and ends there", nkBookmarkDepth = "what stands below the bookmark is nested too deep and is left out", nkPageLabelList = "the list of page labels holds something that cannot be used", nkPageLabelRepeated = "the list of page labels holds an object or a page more than once", nkPageLabelEntry = "the prefix, style or start of a range of page labels is not wholly usable", nkPageLabelLong = "a page label is longer than allowed, so the page has its plain number", nkAnnotationList = "the page\'s list of annotations holds something that cannot be used"
```

The faults a reader works around instead of refusing the file. The text of each says to a user what is wrong. At most one of the `nkRebuilt` notes and `nkTableFound` is given for a file.
