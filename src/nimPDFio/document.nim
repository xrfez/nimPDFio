## Writes a PDF one page at a time from drawing operations or raw streams.

import std/tables
from std/strutils import allCharsInSet
from std/unicode import runes, validateUtf8
import ./[objects, serialize, filewriter, stdfonts, content]
import ./codecs/deflate

const
  MaxKids = 32
  FilterEntry = "/Filter/FlateDecode" # What a packed stream adds to its dictionary.

type
  PageSize* = object ## Page dimensions in points (1/72 inch).
    width*, height*: float64

  PageNode = object
    id: PdfRef
    kids: seq[PdfObject]
    count: int

  PdfDocument* = object
    ## Owns a file writer, shared resource references and one unfinished page
    ## tree node per level.
    ## Start with `initPdfDocument` and write at least one page before `finish`.
    writer: PdfWriter
    info: PdfRef
    fonts: array[StandardFont, PdfRef]
    states: Table[Opacity, PdfRef]
    levels: seq[PageNode]
    level: int

proc addUnit(bytes: var string, unit: int) =
  bytes.add char(unit shr 8)
  bytes.add char(unit and 0xFF)

proc titleBytes(title: string): string =
  if title.allCharsInSet({'\0' .. '\x7F'}):
    result = title
  else:
    if validateUtf8(title) != -1:
      raise newException(PdfValueError, "invalid UTF-8 in PDF title")
    result = "\xFE\xFF"
    for rune in title.runes:
      let code = int(rune)
      if code in 0xD800 .. 0xDFFF or code > 0x10FFFF:
        raise newException(PdfValueError, "invalid Unicode scalar in PDF title")
      if code <= 0xFFFF:
        result.addUnit(code)
      else:
        let pair = code - 0x10000
        result.addUnit(0xD800 + (pair shr 10))
        result.addUnit(0xDC00 + (pair and 0x3FF))

proc initPdfDocument*(
    title = "", creationDate = "", level: range[0 .. 9] = 1
): PdfDocument =
  ## Starts a PDF 1.7 document. ASCII titles stay ASCII. Other UTF-8 titles
  ## become UTF-16BE with a byte order mark. Invalid text raises `PdfValueError`.
  ## Supply `creationDate` as a PDF date such as `D:20261223`. Empty fields
  ## are omitted and the library never reads the clock.
  ## `level` is how hard page content is packed (/FlateDecode), from 1, the
  ## fastest and the default, to 9. A higher level takes longer and usually gives
  ## a smaller file.
  ## Level 0 writes content as it is, so that the file can be read as text.
  result = PdfDocument(writer: initPdfWriter(), level: level)
  var info: PdfDict
  if title.len > 0:
    info["Title"] = toPdf(titleBytes(title))
  if creationDate.len > 0:
    info["CreationDate"] = toPdf(creationDate)
  if info.len > 0:
    result.info = result.writer.add(toPdf(info))

proc writeNode(w: var PdfWriter, node: PageNode, parent = PdfRef()) =
  var pages: PdfDict
  pages["Type"] = toPdf(PdfName("Pages"))
  if parent.num != 0:
    pages["Parent"] = toPdf(parent)
  pages["Kids"] = toPdf(node.kids)
  pages["Count"] = toPdf(node.count)
  w.put(node.id, toPdf(pages))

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

proc fontResources(d: var PdfDocument, used: set[StandardFont]): PdfDict =
  var fonts: PdfDict
  for font in used:
    if d.fonts[font].num == 0:
      var dict: PdfDict
      dict["Type"] = toPdf(PdfName("Font"))
      dict["Subtype"] = toPdf(PdfName("Type1"))
      dict["BaseFont"] = toPdf(PdfName($font))
      dict["Encoding"] = toPdf(PdfName("WinAnsiEncoding"))
      d.fonts[font] = d.writer.add(toPdf(dict))
    fonts[$font] = toPdf(d.fonts[font])
  result = PdfDict()
  result["Font"] = toPdf(fonts)

proc pageResources(
    d: var PdfDocument, used: set[StandardFont], states: openArray[Opacity]
): PdfDict =
  result = PdfDict()
  if used != {}:
    result = d.fontResources(used)
  if states.len > 0:
    var graphics: PdfDict
    for i, state in states:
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

proc contentStream(content: sink string, level: int): PdfObject =
  ## A page's stream, packed only where that makes the file smaller.
  var packed = ""
  if level > 0:
    packed = deflate(content.toOpenArrayByte(0, content.high), level)
  if packed.len > 0 and packed.len + FilterEntry.len < content.len:
    var dict: PdfDict
    dict["Filter"] = toPdf(PdfName("FlateDecode"))
    result = PdfObject(kind: pkStream, streamDict: dict, streamData: packed)
  else:
    result = PdfObject(kind: pkStream, streamData: content)

proc writePage(
    d: var PdfDocument,
    size: PageSize,
    content: sink string,
    resources: PdfDict,
    used: set[StandardFont],
    states: openArray[Opacity] = [],
) =
  if not (size.width >= 1e-6 and size.height >= 1e-6):
    raise newException(
      PdfValueError, "PDF page dimensions must be at least 0.000001 points"
    )
  var page: PdfDict
  page["Type"] = toPdf(PdfName("Page"))
  page["MediaBox"] = toPdf(@[toPdf(0), toPdf(0), toPdf(size.width), toPdf(size.height)])
  page["Resources"] = toPdf(resources)
  # Validate caller values before writing even the first shared resource.
  var check = ""
  check.addPdf(toPdf(page))
  if used != {} or states.len > 0:
    page["Resources"] = toPdf(d.pageResources(used, states))

  page["Contents"] = toPdf(d.writer.add(contentStream(content, d.level)))
  let id = d.writer.reserve()
  page["Parent"] = toPdf(d.appendChild(0, id, 1))
  d.writer.put(id, toPdf(page))

proc addPage*(
    d: var PdfDocument, size: PageSize, content: sink string, resources = PdfDict()
) =
  ## Writes a page and its content immediately. `content` is given unpacked:
  ## the document packs it at its level when that makes the file smaller.
  ## The media box starts at (0, 0). Dimensions must be positive and
  ## representable at six decimal places. Invalid dimensions or resources
  ## raise `PdfValueError`. Adding a page after `finish` is a programming error.
  d.writePage(size, content, resources, {})

proc addPage*(d: var PdfDocument, size: PageSize, content: sink Content) =
  ## Writes a page immediately with exactly the fonts and opacity pairs used
  ## by `content`. Each resource is shared across pages in this document.
  ## The content is packed at the document's level when that makes the file smaller.
  ## Finish all `saved` blocks before calling or `PdfValueError` is raised.
  ## The media box starts at (0, 0). Non-finite dimensions or dimensions outside
  ## 0.000001 to 1e12 points raise `PdfValueError`. Adding after `finish` is a
  ## programming error. A last use of `content` transfers its bytes to the writer.
  var page = content
  let bytes = page.takeBytes()
  d.writePage(size, bytes, PdfDict(), page.fonts, page.opacities)

proc take*(d: var PdfDocument): string {.inline.} =
  ## Transfers pending file bytes. Store each chunk in order, including the
  ## last chunk returned after `finish`.
  d.writer.take()

proc finish*(d: var PdfDocument) =
  ## Writes the remaining page tree, catalog, cross-reference table and trailer.
  ## Raises `PdfValueError` for an empty document or an object offset exceeding
  ## ten digits. Only `take` may follow a successful call.
  if d.levels.len == 0:
    raise newException(PdfValueError, "PDF document has no pages")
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
  d.writer.put(catalog, toPdf(dict))
  d.writer.finish(catalog, d.info)
