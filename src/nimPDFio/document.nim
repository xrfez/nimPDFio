## Writes a PDF one page at a time from drawing operations or raw streams.

import std/[algorithm, options, sequtils, strutils, tables, times, unicode]
import ./[objects, filewriter, stdfonts, content, textstring]
import ./images/[pixels, png]
import ./write/[fontface, fontobjects, image, infowrite, layer, links]
import ./fonts/[encodings, glyphnames]
import nimDeflate/deflate
from ./geometry import PageSize

export geometry.PageSize

const
  MaxKids = 32
  FilterEntry = "/Filter/FlateDecode" # What a packed stream adds to its dictionary.

type
  PageNode = object
    id: PdfRef
    kids: seq[PdfObject]
    count: int

  RankUses = OrderedTable[int32, FontUse]
    # The font objects of one font file, by the rank of the characters that they copy as.

  PdfDocument* = object
    ## Owns a file writer, shared resource references and one unfinished page
    ## tree node per level.
    ## Start with `initPdfDocument` and write at least one page before `finish`.
    ## Using a document before initialization raises `AssertionDefect`.
    writer: PdfWriter
    info: PdfRef
    about: InfoFields
    isDescribed: bool # `setInfo` changed `about`, so `info` no longer says it.
    fonts: array[StandardFont, PdfRef]
    faces: OrderedTable[FontFace, RankUses] # Written by `finish`, in order of first use.
    states: Table[Opacity, PdfRef]
    images: Table[ImageHandle, PdfRef]
    layers: DocumentLayers # Listed by `finish`.
    pages: PageRefs
    levels: seq[PageNode]
    compressionLevel: int

func mm*(value: float64): float64 {.inline.} =
  ## `value` millimetres in points, for places and lengths on a page.
  value * 72 / 25.4

func inch*(value: float64): float64 {.inline.} =
  ## `value` inches in points, for places and lengths on a page.
  value * 72

func millimetres*(width, height: float64): PageSize =
  ## The page size of `width` by `height` millimetres.
  PageSize(width: mm(width), height: mm(height))

func inches*(width, height: float64): PageSize =
  ## The page size of `width` by `height` inches.
  PageSize(width: inch(width), height: inch(height))

const
  PageA0* = millimetres(841, 1189) ## ISO 216 A0, upright, as are all the named sizes.
  PageA1* = millimetres(594, 841) ## ISO 216 A1.
  PageA2* = millimetres(420, 594) ## ISO 216 A2.
  PageA3* = millimetres(297, 420) ## ISO 216 A3.
  PageA4* = millimetres(210, 297) ## ISO 216 A4.
  PageA5* = millimetres(148, 210) ## ISO 216 A5.
  PageA6* = millimetres(105, 148) ## ISO 216 A6.
  PageB4* = millimetres(250, 353) ## ISO 216 B4, not the larger Japanese one.
  PageB5* = millimetres(176, 250) ## ISO 216 B5, not the larger Japanese one.
  PageLetter* = PageSize(width: 612, height: 792) ## US Letter, 8.5 by 11 inches.
  PageLegal* = PageSize(width: 612, height: 1008) ## US Legal, 8.5 by 14 inches.
  PageTabloid* = PageSize(width: 792, height: 1224) ## US Tabloid, 11 by 17 inches.

func landscape*(size: PageSize): PageSize =
  ## The size lying down: the longer side as the width, whichever way `size` stood.
  if size.width < size.height:
    PageSize(width: size.height, height: size.width)
  else:
    size

proc pdfDate(date: DateTime): PdfDate =
  if not date.isInitialized:
    raise newException(PdfValueError, "PDF creation date is not set")
  let at = date.utc
  result = PdfDate(
    year: at.year,
    month: at.month.ord,
    day: at.monthday,
    hour: at.hour,
    minute: at.minute,
    second: at.second,
    offsetMinutes: some(0),
  )

proc initDocument(
    title: string, created: Option[PdfDate], compressionLevel: int
): PdfDocument =
  result = PdfDocument(
    writer: initPdfWriter(),
    about: InfoFields(title: title, created: created),
    compressionLevel: compressionLevel,
  )
  let info = result.about.infoDict
  if info.len > 0:
    result.info = result.writer.add(toPdf(info))

proc initPdfDocument*(title = "", compressionLevel: range[0 .. 9] = 1): PdfDocument =
  ## Starts a PDF 1.7 document. Encodes a nonempty UTF-8 title as PDFDocEncoding
  ## or UTF-16BE. Malformed UTF-8 or U+001B raises `PdfValueError`.
  ## `compressionLevel` controls how hard page content, font files and the pixels of
  ## `addImage`, and of the PNG files that `addPng` unpacks, are packed with Flate.
  ## Level 0 writes them as given. Level 1 is the fastest compression and the
  ## default. Higher levels take longer and usually give a smaller file.
  initDocument(title, none(PdfDate), compressionLevel)

proc initPdfDocument*(
    title = "", creationDate: DateTime, compressionLevel: range[0 .. 9] = 1
): PdfDocument =
  ## Starts a document that says when it was made, for example
  ## `initPdfDocument(creationDate = now())` with `now` from std/times.
  ## Writes the instant in UTC through seconds (`D:...Z`). The zone is not kept.
  ## An unset date, a UTC year outside 0 to 9999, or invalid title text raises
  ## `PdfValueError`.
  ## `compressionLevel` sets how hard page content, font files and the pixels of `addImage`,
  ## and of the PNG files that `addPng` unpacks, are packed with Flate, from 0 (as
  ## given) through 1 (fastest, the default) to 9 (slowest, usually smallest).
  initDocument(title, some(pdfDate(creationDate)), compressionLevel)

func replaceWith(field: var string, text: string) =
  ## An empty `text` says nothing about the field, which then stays.
  if text.len > 0:
    field = text

proc setInfo*(
    d: var PdfDocument,
    authors: seq[string] = @[],
    subject = "",
    keywords = "",
    creator = "",
    language = "",
    modified = default(DateTime),
) =
  ## Says what the file is about, at any time before `finish`. What is left out, or
  ## empty, stays as it was, so a later call changes only what it names. The title is
  ## the one given to `initPdfDocument` or `initReport`; the packet carries it.
  ## `authors` holds one name an entry; blank ones are dropped. `creator` names the
  ## program that made the document. `language` is a tag such as `de-CH`: 2 or 3
  ## letters, or `x` or `i` with a subtag; each later one is 1 to 8 letters or digits,
  ## the last at least 2, or 1 after `x`; one after a one-letter subtag other than `x` has
  ## at least 2. `modified` is the date of the last change, written in UTC. It is not
  ## compared with the date of making.
  ##
  ## `finish` writes the fields to `/Info` and the language to the catalog. When
  ## anything beside the title was set, it writes an XMP packet that says the same.
  ##
  ## Raises `PdfValueError`, naming the field, and changes nothing, for text that is
  ## not UTF-8 or holds U+001B; with a packet to write, also for U+0000 to U+0008,
  ## U+000B, U+000C, U+000E to U+001F, U+FFFE and U+FFFF, which XML cannot hold; for a
  ## `language` that is no such tag; and for a `modified` whose year in UTC is outside
  ## 0 to 9999. A call after `finish` is a programming error.
  d.writer.requireOpen()
  var about = d.about
  about.subject.replaceWith(subject)
  about.keywords.replaceWith(keywords)
  about.creator.replaceWith(creator)
  about.language.replaceWith(language)
  let names = authors.filterIt(not it.isEmptyOrWhitespace)
  if names.len > 0:
    about.authors = names
  if modified.isInitialized:
    about.modified = some(pdfDate(modified))
  about.check()
  if about != d.about:
    d.about = about
    d.isDescribed = true

proc writeInfo(d: var PdfDocument, catalog: var PdfDict) =
  ## Writes what `setInfo` set, and names the packet and the language in `catalog`.
  d.info = d.writer.add(toPdf(d.about.infoDict))
  if d.about.needsPacket:
    var dict: PdfDict
    dict["Type"] = toPdf(PdfName("Metadata"))
    dict["Subtype"] = toPdf(PdfName("XML"))
    catalog["Metadata"] = toPdf(d.writer.add(toPdf(dict, d.about.xmpPacket)))
  if d.about.language.len > 0:
    catalog["Lang"] = toPdf(d.about.language)

proc writeNode(w: var PdfWriter, node: PageNode, parent = PdfRef()) =
  var pages: PdfDict
  pages["Type"] = toPdf(PdfName("Pages"))
  if parent.num != 0:
    pages["Parent"] = toPdf(parent)
  pages["Kids"] = toPdf(node.kids)
  pages["Count"] = toPdf(node.count)
  w.put(node.id, toPdf(pages))

# Each level keeps one open node with at most `MaxKids` children and a count of the
# pages below it. A full node is written once a new sibling gives it a parent in the
# next level, which can propagate up the tree. `finish` writes the remaining nodes from
# the bottom up. The last one has no parent and is the catalog's `/Pages` root.
proc appendChild(d: var PdfDocument, level: int, child: PdfRef, count: int): PdfRef =
  # A full node could still be the root. Only a new sibling proves it needs
  # a parent, which may in turn fill the next level.
  if level == d.levels.len:
    d.levels.add PageNode(id: d.writer.reserve())
  elif d.levels[level].kids.len == MaxKids:
    let full = move(d.levels[level])
    let parent = d.appendChild(level + 1, full.id, full.count)
    d.writer.writeNode(full, parent)
    d.levels[level] = PageNode(id: d.writer.reserve())

  d.levels[level].kids.add toPdf(child)
  d.levels[level].count += count
  result = d.levels[level].id

proc toUnicode(chars: seq[string]): string {.compileTime.} =
  result =
    "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n" &
    "/CMapName /Adobe-Identity-UCS def\n/CMapType 2 def\n" &
    "1 begincodespacerange\n<00> <FF>\nendcodespacerange\n"
  # A block may hold 100 entries.
  for first in countup(0, chars.high, 100):
    let last = min(first + 99, chars.high)
    result.add $(last - first + 1) & " beginbfchar\n"
    for i in first .. last:
      result.add chars[i]
    result.add "endbfchar\n"
  result.add "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n"

proc cmapEntries(encoding: SimpleEncoding): seq[string] {.compileTime.} =
  result = @[]
  for code in byte(32) .. byte.high:
    let name = encoding.glyphName(code)
    if name.isSome:
      let text = glyphText(name.get, encoding == SimpleEncoding.ZapfDingbats).text
      result.add "<" & toHex(code) & "> <" & toHex(int(text.runeAt(0)), 4) & ">\n"

proc glyphNames(
    encoding: SimpleEncoding, first, last: int
): seq[string] {.compileTime.} =
  result = @[]
  for code in first .. last:
    let name = encoding.glyphName(byte(code))
    doAssert name.isSome, $encoding & " has no glyph at " & $code
    result.add name.get

const
  # Poppler's list omits these codes, so both it and MuPDF leave the signs blank
  # unless the font object names them. The names are the encoding's, not typed here.
  SymbolNamed = 160 .. 160
  DingbatNamed = 128 .. 141
  SymbolCmap = toUnicode(cmapEntries(SimpleEncoding.Symbol))
  DingbatsCmap = toUnicode(cmapEntries(SimpleEncoding.ZapfDingbats))
  SymbolNames = glyphNames(SimpleEncoding.Symbol, SymbolNamed.a, SymbolNamed.b)
  DingbatNames = glyphNames(SimpleEncoding.ZapfDingbats, DingbatNamed.a, DingbatNamed.b)

proc addNamedEncoding(dict: var PdfDict, first: int, names: openArray[string]) =
  var differences = @[toPdf(int64(first))]
  for name in names:
    differences.add toPdf(PdfName(name))
  var encoding: PdfDict
  encoding["Type"] = toPdf(PdfName("Encoding"))
  encoding["Differences"] = toPdf(differences)
  dict["Encoding"] = toPdf(encoding)

proc addToUnicode(d: var PdfDocument, dict: var PdfDict, cmap: string) =
  # MuPDF copies ZapfDingbats as its codes without this, and Poppler drops Symbol's euro.
  dict["ToUnicode"] = toPdf(d.writer.add(toPdf(PdfDict(), cmap)))

proc fontObject(d: var PdfDocument, font: StandardFont): PdfRef =
  var dict: PdfDict
  dict["Type"] = toPdf(PdfName("Font"))
  dict["Subtype"] = toPdf(PdfName("Type1"))
  dict["BaseFont"] = toPdf(PdfName($font))
  # Widths stay off these two: the standard wants FirstChar, LastChar, Widths and
  # a descriptor together, or none of them.
  case font
  of sfSymbol:
    addNamedEncoding(dict, SymbolNamed.a, SymbolNames)
    d.addToUnicode(dict, SymbolCmap)
  of sfZapfDingbats:
    addNamedEncoding(dict, DingbatNamed.a, DingbatNames)
    d.addToUnicode(dict, DingbatsCmap)
  else:
    dict["Encoding"] = toPdf(PdfName("WinAnsiEncoding"))
  result = d.writer.add(toPdf(dict))

func note(use: var FontUse, glyph: uint16): PdfRef =
  ## Notes that a page shows `glyph`, and gives the font object that the pages name.
  use.incl glyph
  result = use.id

proc noteGlyph(uses: var RankUses, w: var PdfWriter, shown: FaceGlyph): PdfRef =
  ## Gives the font object of the glyph's rank, reserved at the rank's first glyph.
  if shown.rank notin uses:
    uses[shown.rank] = initFontUse(w.reserve())
  # Not `[]`, which would put `KeyError` in the raises list of `addPage`. The use is
  # changed in place: a copy of it would copy every glyph noted so far.
  result = uses.mgetOrPut(shown.rank, default(FontUse)).note(shown.glyph)

proc faceObject(d: var PdfDocument, font: FontFace, shown: FaceGlyph): PdfRef =
  ## Notes that a page shows a glyph of a font file, and gives the font object to show it
  ## with. The object is reserved when a page first shows a character of that rank.
  result = d.faces.mgetOrPut(font, RankUses()).noteGlyph(d.writer, shown)

proc fontResources(d: var PdfDocument, page: Content): PdfDict =
  ## Names the page's fonts, and notes which letters of the font files it shows.
  result = PdfDict()
  for font in page.fonts:
    if d.fonts[font].num == 0:
      d.fonts[font] = d.fontObject(font)
    result[$font] = toPdf(d.fonts[font])
  for shown in page.faceGlyphs:
    var name = ""
    name.addFaceName(shown)
    result[name] = toPdf(d.faceObject(page.faces[shown.face], shown))

proc imageResources(d: PdfDocument, used: openArray[ImageHandle]): PdfDict =
  result = PdfDict()
  for i, handle in used:
    let id = d.images.getOrDefault(handle)
    if id.num == 0:
      raise newException(
        PdfValueError,
        "PDF page draws a picture that is not in this document: image " & $(i + 1) &
          " of the page",
      )
    result["Im" & $(i + 1)] = toPdf(id)

proc layerResources(d: PdfDocument, used: openArray[LayerHandle]): PdfDict =
  var entries = newSeqOfCap[(string, PdfObject)](used.len)
  for i, handle in used:
    let group = d.layers.group(handle)
    if group.num == 0:
      raise newException(
        PdfValueError,
        "PDF page draws on a layer that is not in this document: layer " & $(i + 1) &
          " of the page",
      )
    entries.add ("L" & $(i + 1), toPdf(group))
  result = initPdfDict(entries)

proc pageResources(d: var PdfDocument, page: Content): PdfDict =
  # First, since these can refuse the page and the others write objects.
  let pictures = d.imageResources(page.images)
  let layers = d.layerResources(page.layers)
  let fonts = d.fontResources(page)
  result = PdfDict()
  if fonts.len > 0:
    result["Font"] = toPdf(fonts)
  if page.opacities.len > 0:
    var graphics: PdfDict
    for i, state in page.opacities:
      var id = d.states.getOrDefault(state)
      if id.num == 0:
        var dict: PdfDict
        dict["Type"] = toPdf(PdfName("ExtGState"))
        dict["ca"] = toPdf(state.fill)
        dict["CA"] = toPdf(state.stroke)
        id = d.writer.add(toPdf(dict))
        d.states[state] = id
      graphics["GS" & $(i + 1)] = toPdf(id)
    result["ExtGState"] = toPdf(graphics)
  if pictures.len > 0:
    result["XObject"] = toPdf(pictures)
  if layers.len > 0:
    result["Properties"] = toPdf(layers)

func streamRoom(bytes: int, picture: bool): int =
  ## Bytes set aside for the packed form of `bytes` bytes. A page asks for one
  ## stored block at most: it packs to a fraction, and a page longer than a block
  ## would reserve a second copy of itself for nothing. Pixels and a mask ask for
  ## the longest result, allowing a stored block per 16,383 input bytes as
  ## nimDeflate documents for levels 1 to 9. Pixels may pack badly, and a string
  ## that grows holds its old bytes and its new ones at once.
  if picture:
    bytes + 5 * (bytes div 16383 + 1) + 6
  else:
    min(bytes, 65535) + 11

proc packedStream(
    dict: sink PdfDict, content: sink string, compressionLevel: int, picture: bool
): PdfObject =
  ## A stream of `content`, packed only where that makes the file smaller.
  ## `picture` says that the content is pixels or a mask, not a page or part of a font.
  var packed = ""
  if compressionLevel > 0:
    packed = newStringOfCap(streamRoom(content.len, picture))
    packed.addDeflate(content.toOpenArrayByte(0, content.high), compressionLevel)
  if packed.len > 0 and
      packed.len + ($packed.len).len + FilterEntry.len < content.len + ($content.len).len:
    dict["Filter"] = toPdf(PdfName("FlateDecode"))
    result = toPdf(dict, packed)
  else:
    result = toPdf(dict, content)

func hasPicture*(d: PdfDocument, handle: ImageHandle): bool =
  ## Whether `handle` stands for a picture of this document or a form that it has
  ## reserved, so that `addPage` accepts a page that draws it.
  handle in d.images

proc register(d: var PdfDocument, picture: PdfRef): ImageHandle =
  result = nextImageHandle()
  d.images[result] = picture

proc addJpeg*(d: var PdfDocument, bytes: sink string): ImageHandle =
  ## Writes a JPEG file's bytes into the document at once and unchanged, and
  ## returns the handle that `Content.image` draws it by. Grey, colour and CMYK
  ## files are accepted, baseline or progressive. Only the headers are read: a file
  ## cut or damaged after them is written as it is.
  ##
  ## Raises `PdfValueError` before anything is written when the bytes are no JPEG, and
  ## `PdfUnsupportedError` when they are one of a kind that is not supported. Adding a
  ## picture after `finish` is a programming error. A last use of a local `bytes` is
  ## moved, not copied. A variable of a module needs `move`. Read width and height with
  ## `jpegInfo` of `nimPDFio/images/dct` before the bytes are given away: the handle
  ## does not carry them.
  d.writer.requireOpen()
  result = d.register(d.writer.add(jpegImage(bytes)))

proc addImage*(
    d: var PdfDocument,
    width, height, channels: int,
    pixels: sink string,
    alpha: sink string = "",
): ImageHandle =
  ## Writes a picture into the document at once and returns the handle that
  ## `Content.image` draws it by. `pixels` holds one byte for each of the
  ## `channels`, 1 for grey or 3 for RGB, of each pixel: rows from the top, pixels
  ## from the left, no padding. `alpha` holds one byte a pixel in the same order,
  ## from transparent (0) to opaque (255). An empty `alpha` means opaque. A mask
  ## with bytes is checked: it must be one byte a pixel. Both are packed at the
  ## document's compression level if the file shrinks.
  ##
  ## Raises `PdfValueError` before anything is written for a width or height below
  ## 1, another number of channels, pixels of another length than the picture
  ## needs, or a mask with bytes of another length. Adding a picture after
  ## `finish` is a programming error. A last use of a local is moved, not copied.
  ## A variable of a module needs `move`.
  d.writer.requireOpen()
  checkPixels(width, height, channels, pixels.len, alpha.len)
  var dict = imageDict(width, height, channels)
  if alpha.len > 0:
    let mask = packedStream(
      imageDict(width, height, 1), alpha, d.compressionLevel, picture = true
    )
    dict["SMask"] = toPdf(d.writer.add(mask))
  let packed = packedStream(dict, pixels, d.compressionLevel, picture = true)
  result = d.register(d.writer.add(packed))

proc addPng*(
    d: var PdfDocument, bytes: sink string, maxPixelBytes: Natural = 256 * 1024 * 1024
): ImageHandle =
  ## Writes the picture of a PNG file into the document at once and returns the
  ## handle that `Content.image` draws it by. Every colour type and depth is
  ## accepted. Without transparency and interlacing the packed rows are written
  ## unchanged. Otherwise they are unpacked and written as `addImage` does, with 8
  ## bits a channel. Such a picture may take `maxPixelBytes` bytes unpacked, one for
  ## each channel and the alpha of each pixel: a small file can hold a huge one.
  ##
  ## Raises `PdfValueError` before anything is written when the bytes are no PNG
  ## file, are cut, have a header, palette or chunks that do not fit, or unpack to
  ## too much. Rows that are written unchanged are not unpacked to look for damage.
  ## Adding a picture after `finish` is a programming error. A last use of a local
  ## `bytes` is moved, not copied. A variable of a module needs `move`. Read width
  ## and height with `pngInfo` of `nimPDFio/images/png` before the bytes are given
  ## away: the handle does not carry them.
  d.writer.requireOpen()
  var png = readPng(bytes)
  if png.isPlain:
    var palette = PdfRef()
    if png.info.color == pcPalette:
      # An object of its own, since the room set aside for a stream has none for it.
      palette = d.writer.add(toPdf(PdfDict(), png.palette))
    result = d.register(d.writer.add(pngImage(png, palette)))
  else:
    let info = png.info
    var image = png.unpack(maxPixelBytes)
    result = d.addImage(
      info.width, info.height, image.channels, move(image.pixels), move(image.alpha)
    )

proc reserveForm*(d: var PdfDocument): ImageHandle =
  ## Reserves a drawing for pages to show before it is known what is in it. A page draws it
  ## by `Content.image`; at (0, 0) with a `w` and `h` of 1 it keeps its place and size.
  ## `putForm` has to write it before `finish`, which fails for good without it.
  d.writer.requireOpen()
  result = d.register(d.writer.reserve())

proc putForm*(
    d: var PdfDocument, form: ImageHandle, size: PageSize, drawing: sink Content
) =
  ## Writes the drawing of a form, cut off at a page of `size`. `form` is one from
  ## `reserveForm` of this document that is not written yet: any other handle is a
  ## programming error. Raises `PdfValueError` like `addPage` for the content, and for a
  ## link in it, which only a page can hold.
  d.writer.requireOpen()
  if drawing.links.len > 0:
    raise newException(PdfValueError, "PDF link in a form: only a page can hold one")
  var content = drawing
  let bytes = content.takeBytes()
  var dict = PdfDict()
  dict["Type"] = toPdf(PdfName("XObject"))
  dict["Subtype"] = toPdf(PdfName("Form"))
  dict["BBox"] = toPdf(@[toPdf(0), toPdf(0), toPdf(size.width), toPdf(size.height)])
  dict["Resources"] = toPdf(d.pageResources(content))
  d.writer.put(
    d.images.getOrDefault(form),
    packedStream(dict, bytes, d.compressionLevel, picture = false),
  )

proc addLayer*(
    d: var PdfDocument,
    name: string,
    visible = true,
    locked = false,
    parent = LayerHandle(),
): LayerHandle =
  ## Writes a layer into the document at once and returns the handle that
  ## `Content.layer` draws on it by. A viewer that lists layers shows them in the order
  ## of adding, each below its `parent`, and lets its user switch them. A layer that no
  ## page uses is listed too. `name` is UTF-8 in any language, may be empty, and need
  ## not differ from other names.
  ##
  ## `visible` and `locked` say how the file opens: whether the layer shows, and whether
  ## a viewer should keep its user from switching it.
  ##
  ## `parent` only sorts the list. A hidden parent does not hide the layers below it:
  ## what they draw shows unless it is drawn inside the parent's `layer` block too.
  ##
  ## Raises `PdfValueError` before anything is written for a parent of another document,
  ## a layer more than 64 levels deep in the list, and a name that is malformed UTF-8 or
  ## holds U+001B. Adding a layer after `finish` is a programming error.
  d.writer.requireOpen()
  let layer = d.layers.initLayer(visible, locked, parent)
  let group = d.writer.add(layerGroup(name))
  result = d.layers.add(layer, group)

func pageCount*(d: PdfDocument): int {.inline.} =
  ## The number of pages added, which `toPage` takes for the page added next.
  d.pages.len

proc writePage(
    d: var PdfDocument,
    size: PageSize,
    content: sink string,
    drawn: Content, # What names the resources of `content`.
) =
  for (name, side) in [("width", size.width), ("height", size.height)]:
    if not (side >= 1e-6 and side <= 1e12):
      raise newException(
        PdfValueError, "PDF page " & name & " outside 0.000001..1e12 points: " & $side
      )
  drawn.links.checkOn(size)
  var page: PdfDict
  page["Type"] = toPdf(PdfName("Page"))
  page["MediaBox"] = toPdf(@[toPdf(0), toPdf(0), toPdf(size.width), toPdf(size.height)])
  page["Resources"] = toPdf(d.pageResources(drawn))
  let packed = packedStream(PdfDict(), content, d.compressionLevel, picture = false)
  page["Contents"] = toPdf(d.writer.add(packed))
  let id = d.pages.add(d.writer)
  page["Parent"] = toPdf(d.appendChild(0, id, 1))
  if drawn.links.len > 0:
    page["Annots"] = toPdf(d.pages.writeLinks(d.writer, drawn.links))
  d.writer.put(id, toPdf(page))

proc addPage*(d: var PdfDocument, size: PageSize, content: sink string) =
  ## Writes a page and its content immediately. `content` holds PDF content
  ## operators such as `0 0 m 72 72 l S`, not text to show, and is not checked.
  ## It is given unpacked: the document packs it at its compression level when
  ## that makes the file smaller.
  ## The page has no resources, so `content` can use only operators that need
  ## none; text, opacity, pictures, layers and links need a Content.
  ## The media box starts at (0, 0). Non-finite dimensions or dimensions outside
  ## 0.000001 to 1e12 points raise `PdfValueError`. Adding a page after
  ## `finish` is a programming error.
  d.writer.requireOpen()
  d.writePage(size, content, Content())

proc addPage*(d: var PdfDocument, size: PageSize, content: sink Content) =
  ## Writes a page immediately with exactly the fonts, opacity pairs, pictures and
  ## layers used by `content`. Each resource is shared across pages in this document.
  ## A picture or layer that is not in this document raises `PdfValueError`, and so does a
  ## link that lies wholly outside the page.
  ## The links are written with the page, and nothing of them is kept.
  ## Of a font file the document notes the letters shown, and `finish` writes them.
  ## The content is packed at the document's compression level if the file shrinks.
  ## Finish all `saved` and `layer` blocks before calling or `PdfValueError` is raised.
  ## The media box starts at (0, 0). Non-finite dimensions or dimensions outside
  ## 0.000001 to 1e12 points raise `PdfValueError`. Adding after `finish` is a
  ## programming error. A last use of `content` transfers its bytes to the writer.
  d.writer.requireOpen()
  var page = content
  let bytes = page.takeBytes()
  d.writePage(size, bytes, page)

proc take*(d: var PdfDocument): string {.inline.} =
  ## Transfers pending file bytes. Store each chunk in order, including the
  ## last chunk returned after `finish`.
  d.writer.take()

func glyphs(uses: RankUses): seq[uint16] =
  ## The glyphs that a font file needs for all its font objects, in ascending order.
  result = @[]
  for use in uses.values:
    result.add use.glyphs
  result = result.sorted.deduplicate(isSorted = true)

proc writeFont(
    w: var PdfWriter, font: FontFace, uses: RankUses, compressionLevel: int
) =
  ## Writes a font file with the letters used, and the objects that describe it.
  let glyphs = uses.glyphs
  let file = font.fontFile(glyphs)
  let name = font.subsetName(file)
  var dict = PdfDict()
  dict["Length1"] = toPdf(file.len)
  let
    program = w.add(packedStream(dict, file, compressionLevel, picture = false))
    descriptor = w.add(font.fontDescriptor(name, program))
    descendant = w.add(font.cidFont(glyphs, name, descriptor))
  for rank, use in uses:
    let map = packedStream(
      PdfDict(), font.unicodeMap(use.glyphs, rank), compressionLevel, picture = false
    )
    w.put(use.id, compositeFont(name, descendant, w.add(map)))

func requireLinkedPages*(d: PdfDocument) =
  ## Raises `PdfValueError` when a link leads to a page that was not added.
  d.pages.requireAll()

proc finish*(d: var PdfDocument) =
  ## Writes the font files that pages use, each once with only the letters shown, then the
  ## list of layers, the remaining page tree, catalog, cross-reference table and trailer.
  ## Raises `PdfValueError` for an empty document, a link to a page that was not added, or
  ## an object offset exceeding ten digits. An offset error is final and the document cannot
  ## be completed. After the others it can: nothing is written, and pages can be added.
  ## Only `take` may follow a successful call.
  d.writer.requireOpen()
  if d.levels.len == 0:
    raise newException(PdfValueError, "PDF document has no pages")
  d.requireLinkedPages()
  for font, uses in d.faces:
    d.writer.writeFont(font, uses, d.compressionLevel)
  let catalog = d.writer.reserve()
  # Attaching a last child can grow the tree, so recheck the height each time.
  var level = 0
  while level < d.levels.high:
    let node = move(d.levels[level])
    let parent = d.appendChild(level + 1, node.id, node.count)
    d.writer.writeNode(node, parent)
    inc level
  let root = d.levels[^1]
  d.writer.writeNode(root)
  var dict: PdfDict
  dict["Type"] = toPdf(PdfName("Catalog"))
  dict["Pages"] = toPdf(root.id)
  if d.layers.len > 0:
    # The order is an object of its own, so that its levels do not add to the catalog's.
    let order = d.writer.add(d.layers.order)
    dict["OCProperties"] = d.layers.properties(order)
  if d.isDescribed:
    d.writeInfo(dict)
  d.writer.put(catalog, toPdf(dict))
  d.writer.finish(catalog, d.info)
