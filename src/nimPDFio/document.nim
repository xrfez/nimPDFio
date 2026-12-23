## Writes a PDF one page at a time from drawing operations or raw streams.

import std/[options, tables, times]
import ./[objects, serialize, filewriter, stdfonts, content, textstring]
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
    ## Using a document before initialization raises `AssertionDefect`.
    writer: PdfWriter
    info: PdfRef
    fonts: array[StandardFont, PdfRef]
    states: Table[Opacity, PdfRef]
    levels: seq[PageNode]
    compressionLevel: int

proc pdfDate(date: DateTime): PdfDate =
  # std/times counts an offset in seconds west of UTC, a PDF in whole minutes
  # east. Where the two differ by seconds, as in local times before standard
  # zones, the clock time follows the written offset and the instant stays.
  let east = -(date.utcOffset div 60)
  let clock = (date.toTime + initDuration(minutes = east)).utc
  result = PdfDate(
    year: clock.year,
    month: clock.month.ord,
    day: clock.monthday,
    hour: clock.hour,
    minute: clock.minute,
    second: clock.second,
    offsetMinutes: some(east),
  )

proc initDocument(title, formattedDate: string, compressionLevel: int): PdfDocument =
  result = PdfDocument(writer: initPdfWriter(), compressionLevel: compressionLevel)
  var info: PdfDict
  if title.len > 0:
    info["Title"] = toPdf(encodeTextString(title))
  if formattedDate.len > 0:
    info["CreationDate"] = toPdf(formattedDate)
  if info.len > 0:
    result.info = result.writer.add(toPdf(info))

proc initPdfDocument*(title = "", compressionLevel: range[0 .. 9] = 1): PdfDocument =
  ## Starts a PDF 1.7 document. Encodes a nonempty UTF-8 title as PDFDocEncoding
  ## or UTF-16BE. Malformed UTF-8 or U+001B raises `PdfValueError`.
  ## `compressionLevel` controls how hard page content is packed with Flate.
  ## Level 0 writes content as given. Level 1 is the fastest compression and
  ## the default. Higher levels take longer and usually give a smaller file.
  initDocument(title, "", compressionLevel)

proc initPdfDocument*(
    title = "", creationDate: DateTime, compressionLevel: range[0 .. 9] = 1
): PdfDocument =
  ## Starts a document that says when it was made, for example
  ## `initPdfDocument(creationDate = now())` with `now` from std/times.
  ## Writes the date's clock time through seconds and its offset from UTC in
  ## minutes. A year outside 0 to 9999, an offset of a day or more, or invalid
  ## title text raises `PdfValueError`.
  ## `compressionLevel` sets how hard page content is packed with Flate, from 0
  ## (as given) through 1 (fastest, the default) to 9 (slowest, usually smallest).
  initDocument(title, formatPdfDate(pdfDate(creationDate)), compressionLevel)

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

proc contentStream(content: sink string, compressionLevel: int): PdfObject =
  ## A page's stream, packed only where that makes the file smaller.
  var packed = ""
  if compressionLevel > 0:
    packed = deflate(content.toOpenArrayByte(0, content.high), compressionLevel)
  if packed.len > 0 and
      packed.len + ($packed.len).len + FilterEntry.len < content.len + ($content.len).len:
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
  for (name, side) in [("width", size.width), ("height", size.height)]:
    if not (side >= 1e-6 and side <= 1e12):
      raise newException(
        PdfValueError, "PDF page " & name & " outside 0.000001..1e12 points: " & $side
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

  page["Contents"] = toPdf(d.writer.add(contentStream(content, d.compressionLevel)))
  let id = d.writer.reserve()
  page["Parent"] = toPdf(d.appendChild(0, id, 1))
  d.writer.put(id, toPdf(page))

proc addPage*(
    d: var PdfDocument, size: PageSize, content: sink string, resources = PdfDict()
) =
  ## Writes a page and its content immediately. `content` holds PDF content
  ## operators such as `0 0 m 72 72 l S`, not text to show, and is not checked.
  ## It is given unpacked: the document packs it at its compression level when
  ## that makes the file smaller.
  ## `resources` can hold only direct objects. A document hands out no
  ## references, so a `PdfRef` in it cannot work: it is written without an
  ## error and names a missing or unrelated object.
  ## The media box starts at (0, 0). Non-finite dimensions, dimensions outside
  ## 0.000001 to 1e12 points and invalid resources raise
  ## `PdfValueError`. Adding a page after `finish` is a programming error.
  d.writer.requireOpen()
  d.writePage(size, content, resources, {})

proc addPage*(d: var PdfDocument, size: PageSize, content: sink Content) =
  ## Writes a page immediately with exactly the fonts and opacity pairs used
  ## by `content`. Each resource is shared across pages in this document.
  ## The content is packed at the document's compression level if the file shrinks.
  ## Finish all `saved` blocks before calling or `PdfValueError` is raised.
  ## The media box starts at (0, 0). Non-finite dimensions or dimensions outside
  ## 0.000001 to 1e12 points raise `PdfValueError`. Adding after `finish` is a
  ## programming error. A last use of `content` transfers its bytes to the writer.
  d.writer.requireOpen()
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
  ## ten digits. An offset error is final and the document cannot be completed.
  ## Only `take` may follow a successful call.
  d.writer.requireOpen()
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
