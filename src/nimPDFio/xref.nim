## Reads the cross-reference tables of a PDF file, classic ones and streams, and the trailers.

import std/[algorithm, options, parseutils, strutils]
import ./[fileend, lexer, limits, objects, parser, streamdata]
import ./read/xrefstream

const
  Reach* = 256
    ## Bytes in which an object header must be complete, counted from the offset in the
    ## table. The cap keeps many entries along one gap from each reading all of it.
  HeaderMark = "%PDF-"
  StartMark = "startxref"
  EndMark = "%%EOF"
  HeaderWindow = 1024 ## Bytes that may stand before the header.
  StartWindow = 2048 ## Bytes at the end of the file that are searched for `startxref`.
  MaxGap* = 16 ## Bytes that may stand between the place given for a table and `xref`.

type
  PdfNoteKind* = enum
    ## The faults a reader works around instead of refusing the file. The text of each
    ## says to a user what is wrong. At most one of the `nkRebuilt` notes and
    ## `nkTableFound` is given for a file.
    nkFileEnd = "the file does not end with startxref, an offset and %%EOF"
    nkPrevLoop = "/Prev leads back to a cross-reference table already read"
    nkRepeatedEntry = "one cross-reference table gives the object two places"
    nkStreamStart = "the stream keyword is not followed by CR LF or LF"
    nkLengthMissing = "the stream has no usable /Length"
    nkLengthWrong = "the stream's /Length does not lead to endstream"
    nkEndobjMissing = "the object is not followed by endobj"
    nkStreamCut = "the stream ends without endstream"
    nkEmptyObject = "the object has no value before endobj"
    nkNulInName = "a name holds #00, which the standard forbids"
    nkPrevZero = "/Prev 0 ends the chain of cross-reference tables"
    nkTableType = "the stream of a cross-reference table has a missing or wrong /Type"
    nkTableIndex = "the /Index of a cross-reference stream ends in half a pair"
    nkTableRows =
      "a cross-reference stream holds more entries than its /Index or /Size says"
    nkTableRow =
      "a cross-reference stream has entries of unknown kinds, whose objects count as null"
    nkRebuiltUnreadable =
      "the file's table of objects cannot be read, so it was rebuilt from the objects"
    nkRebuiltTooLarge =
      "the file's table of objects exceeds a limit, so it was rebuilt from the objects"
    nkRebuiltMisplaced =
      "the file's table gives a wrong place for an object, so it was rebuilt from the objects"
    nkTableFound =
      "no table where the file says: the last sound one counts, without later changes"
    nkDecodeParms = "/DecodeParms does not give each filter parameters that it can use"
    nkPredictorZero = "/Predictor 0 is no predictor and is read as none"
    nkFlateFrame =
      "the zlib header or checksum of the stream's data is missing or wrong"
    nkDataCut = "the stream's packed data is incomplete"
    nkDataDamaged = "the stream's packed data is damaged"
    nkCryptEntry = "an entry that says how the file is encrypted is missing or wrong"
    nkCryptCut = "an encrypted string or stream does not end with a whole block"
    nkCryptDamaged = "an encrypted string or stream is damaged at its end"
    nkPasswordUnneeded =
      "the file opens without a password, and the one given does not fit"
    nkCryptAdded =
      "an update added the protection, and an older trailer has no /Encrypt"
    nkCryptAbsent =
      "/Encrypt leads to no dictionary, so the file is read as unprotected"
    nkPackedCount = "the object stream's /N is not the number of objects it lists"
    nkPackedIndex =
      "the file's table gives a wrong index for the object in its object stream"
    nkPackedHeader =
      "a header stands before the object in its object stream, and its number was read"
    nkObjectUnreadable = "the object cannot be read and counts as null"
    nkRootWrong = "/Root leads to no catalog, so this one was taken by its /Type"
    nkCatalogType = "the catalog has a missing or wrong /Type"
    nkPageNode = "the page tree holds something that is neither a page nor a node"
    nkPageType = "the page or page tree node has a missing or wrong /Type"
    nkPageKids = "the page tree node has no usable /Kids"
    nkPageKidsLeft = "a page has /Kids, which only a node can show"
    nkPageCount =
      "the page tree node's /Count is not the number of pages found below it"
    nkNodeContents = "the page tree node has /Contents, which only a page can show"
    nkPageLoop = "the page tree node is its own ancestor"
    nkPageRepeated = "the page tree holds the object more than once"
    nkBoxWrong =
      "a page box is not four numbers around an area, or is off the media box"
    nkMediaBoxMissing = "the page has no usable media box and is taken as Letter"
    nkRotateWrong = "/Rotate is not a multiple of 90"
    nkUserUnitWrong = "/UserUnit is not a positive number"
    nkResourcesWrong = "/Resources is not a dictionary"
    nkContentsWrong = "the page's /Contents holds something that is not a stream"
    nkViewportWrong = "the page's /VP holds something that is no viewport or measure"
    nkMapBox = "the map is left out, as its viewport's /BBox is not a usable box"
    nkMapBounds = "the map's /Bounds is no outline, so its viewport's box is the frame"
    nkMapPairs = "some of the map's control points are not usable and are left out"
    nkMapPointsFew =
      "the map is left out, as it has fewer than three usable control points"
    nkMapSystem = "what the map says of its coordinate system is not wholly usable"
    nkMapTerraGo = "/LGIDict holds something that is no dictionary"
    nkMapMatrix = "the map is left out, as its /CTM places no points"
    nkMapNeatline =
      "the map is left out, as its /Neatline, or else the crop box, is no outline"
    nkMapRegistration = "the map's /Registration differs from its /CTM, which is used"
    nkMapParams = "some of the map's /Projection or /Display is left out"
    nkLayerList = "/OCProperties or its /OCGs cannot be used"
    nkLayerGroup = "a layer is no dictionary with an object number of its own"
    nkLayerType = "the layer or membership dictionary has a missing or wrong /Type"
    nkLayerName = "a layer or configuration has a missing or partly unreadable /Name"
    nkLayerConfig = "a configuration of the layers has an entry that cannot be used"
    nkLayerOrder = "/Order holds something that is no listed layer, label or array"
    nkLayerRepeated = "the lists of layers hold the object more than once"
    nkLayerOnAndOff = "the layer is both in /ON and in /OFF"
    nkLayerUnlisted = "pages use layers that /OCProperties does not list"
    nkLayerSearchCut = "the search for unlisted layers left something out at a limit"
    nkLayerRuleWrong = "an /OC value holds something unusable, or no listed layer"
    nkLayerRuleLoop = "the visibility expression is a part of itself"
    nkNamesWrong = "the lists of named places hold something that cannot be used"
    nkNamesRepeated =
      "the tree of named places holds an object or a name more than once"
    nkCatalogMissing = "the file has no catalog that can be read"
    nkInfoWrong = "/Info leads to no dictionary, so it gives nothing"
    nkInfoText = "an entry of /Info is no text string, or is partly unreadable"
    nkInfoDate = "a date in /Info is no date, so only its text is given"
    nkPacketUnread =
      "the catalog's /Metadata leads to no XMP packet that can be read within the limits"
    nkPacketFault =
      "the XMP packet is damaged or partly unreadable, and what could be read counts"
    nkTitleDiffers = "/Info and the XMP packet give different titles"
    nkAuthorDiffers = "/Info and the XMP packet give different authors"
    nkSubjectDiffers = "/Info and the XMP packet give different subjects"
    nkKeywordsDiffers = "/Info and the XMP packet give different keywords"
    nkCreatorDiffers =
      "/Info and the XMP packet name different programs that made the document"
    nkProducerDiffers =
      "/Info and the XMP packet name different programs that made the PDF"
    nkCreatedDiffers = "/Info and the XMP packet give different dates of creation"
    nkModifiedDiffers = "/Info and the XMP packet give different dates of change"
    nkClaimDiffers = "/Info and the XMP packet claim different versions of one standard"
    nkLangWrong = "the catalog's /Lang is no text string, or is partly unreadable"
    nkVersionWrong = "the header or the catalog's /Version gives no version"
    nkBookmarkList =
      "the list of bookmarks ends early at something that is no dictionary"
    nkBookmarkEntry =
      "the title, colour, style or open state of the bookmark is not wholly usable"
    nkBookmarkRepeated =
      "the list of bookmarks leads back to an object already used, and ends there"
    nkBookmarkDepth =
      "what stands below the bookmark is nested too deep and is left out"
    nkPageLabelList = "the list of page labels holds something that cannot be used"
    nkPageLabelRepeated =
      "the list of page labels holds an object or a page more than once"
    nkPageLabelEntry =
      "the prefix, style or start of a range of page labels is not wholly usable"
    nkPageLabelLong =
      "a page label is longer than allowed, so the page has its plain number"
    nkAnnotationList =
      "the page's list of annotations holds something that cannot be used"

  PdfNote* = object ## One fault that was worked around.
    what*: PdfNoteKind
    num*: int32
      ## Number of the object to look at: the faulty one, or the one that holds it when
      ## the faulty one has no number of its own. 0 when the note is about the file as a
      ## whole, or about a stream that the reader did not load, or when nothing with a
      ## number holds the faulty one.

  XrefEntry* = object ## Where one object lies. The default value is a free entry.
    num*: int32
    section: int32 ## The table it was read from. 0 is the newest, but for `putFirst`.
    inUse*: bool
    holder*: int32
      ## The object stream that holds the object, or 0 for one that lies in the file.
    gen*: int64 ## As written, so it can exceed every generation a `PdfRef` can hold.
    offset*: int64
      ## As written. Added to `XrefTable.base` to reach the object. For an object in an
      ## object stream, its index in there.

  XrefTable* = object ## All tables of a file as one.
    base*: int
      ## Where offsets count from: the position of the header, or 0 without a header.
    trailer*: PdfDict
      ## The newest trailer. For a table that is a stream, the dictionary of the stream.
    kind*: PdfTableKind ## The kind of the newest table.
    start*: int = -1
      ## The file position of the newest table, as the last `startxref` or a search gives it,
      ## or -1 when no table was read.
    notes*: seq[PdfNote]
    entries*: seq[XrefEntry] ## One per object number, ascending.
    superseded*: seq[int64] ## Offsets of objects in use that a newer entry replaced.
    tables*: seq[int] ## File positions of the tables, in no order.
    streamRows, streamBytes: int
      ## What the tables that are streams have held so far. Packed, a small file can claim
      ## any amount, so all of them together keep to the limits.

template bytes*(data: string): untyped =
  ## Views the bytes of a string without copying them.
  data.toOpenArrayByte(0, data.high)

func isPlaced*(entry: XrefEntry): bool {.inline.} =
  ## Checks that the object is in use and lies in the file at its offset.
  entry.inUse and entry.holder == 0

func isKeyword*(token: PdfToken, word: string): bool {.inline.} =
  ## Checks for a keyword by its exact spelling.
  token.kind == tkKeyword and token.text == word

proc readCount(
    data: openArray[byte], pos: var int, limits: PdfLimits, what: string
): PdfToken =
  result = nextToken(data, pos, limits)
  if result.kind != tkInteger or result.intVal < 0:
    raise syntaxError(result.offset, "expected " & what)

proc readObjectHeader*(
    data: string, pos: var int, limits: PdfLimits
): tuple[start: int, num, gen: int64] =
  ## Reads `num gen obj` and advances `pos` past it. `start` is where the number stands,
  ## after any white space and comments. The header must end within `Reach` bytes.
  let last = min(data.len, pos + Reach) - 1
  template near(): untyped =
    data.toOpenArrayByte(0, last)

  let num = readCount(near, pos, limits, "a PDF object number")
  let gen = readCount(near, pos, limits, "a PDF generation number")
  let token = nextToken(near, pos, limits)
  if not token.isKeyword("obj"):
    raise syntaxError(token.offset, "expected the keyword obj")
  result = (num.offset, num.intVal, gen.intVal)

proc filePosition*(data: string, base: int, offset: int64): int =
  ## Turns an offset that counts from the header at `base` into a position in `data`.
  ## Raises `PdfSyntaxError` when it lies outside the file.
  if offset < 0 or offset > data.len - base:
    raise syntaxError(data.len, "PDF offset " & $offset & " lies outside the file")
  result = base + int(offset)

func headerPosition*(data: string): int =
  ## Finds the header in the first bytes of the file. Returns -1 when none is there.
  data.find(HeaderMark, 0, HeaderWindow + HeaderMark.high)

func headerVersion*(data: string): string =
  ## Returns the digits and points after `%PDF-`, such as `1.7`. Empty without a header.
  ## `data` is a whole file.
  result = ""
  let mark = headerPosition(data)
  if mark >= 0:
    discard data.parseWhile(result, Digits + {'.'}, mark + HeaderMark.len)

func isHtml(data: string): bool =
  var at = if data.startsWith("\xEF\xBB\xBF"): 3 else: 0
  at += data.skipWhitespace(at)
  let opening = data.substr(at, at + 13).toLowerAscii
  result = opening.startsWith("<!doctype html") or opening.startsWith("<html")

func isFileName(data: string): bool =
  ## Short, one line, and ending as the name of a PDF file does. A URL is not one.
  data.len <= HeaderWindow and data.find({'\r', '\n'}) < 0 and data.find("://") < 0 and
    data.toLowerAscii.endsWith(".pdf")

func noHeaderMessage(data: string): string =
  ## Says what the data is instead, where its first bytes or its shape tell.
  # The start is the message of 0.3.0, so a check of that start still holds.
  result = "no PDF header in the first " & $HeaderWindow & " bytes"
  if data.len == 0:
    result.add ": the input is empty"
  elif data.startsWith("\x89PNG\r\n\x1A\n"):
    result.add ": this is a PNG image"
  elif data.startsWith("PK\x03\x04"):
    result.add ": this is a ZIP archive"
  elif data.isHtml:
    result.add ": this is an HTML page"
  elif data.isFileName:
    result.add ": openPdf takes a file's bytes, as from readFile(path), not its name"

proc findHeader(data: string): int =
  result = headerPosition(data)
  if result < 0:
    raise syntaxError(0, noHeaderMessage(data))

proc readStart(table: var XrefTable, data: string, limits: PdfLimits): int64 =
  ## Reads the offset of the newest table from the last `startxref`.
  let mark = data.rfind(StartMark, max(table.base, data.len - StartWindow))
  if mark < 0:
    raise syntaxError(data.len, "no startxref in the last " & $StartWindow & " bytes")
  var pos = mark + StartMark.len
  result =
    readCount(data.bytes, pos, limits, "the offset of a cross-reference table").intVal
  let fileEnd = afterWhite(data, pos, data.len)
  if not data.continuesWith(EndMark, fileEnd) or
      afterWhite(data, fileEnd + EndMark.len, data.len) < data.len:
    table.notes.add PdfNote(what: nkFileEnd)

proc readEntry(data: string, pos: var int, limits: PdfLimits): XrefEntry =
  # Read as tokens, because entries of 19 and 21 bytes are met besides the standard 20.
  let offset = readCount(data.bytes, pos, limits, "an object's offset").intVal
  let gen = readCount(data.bytes, pos, limits, "a PDF generation number").intVal
  let state = nextToken(data.bytes, pos, limits)
  if not (state.isKeyword("n") or state.isKeyword("f")):
    raise syntaxError(state.offset, "expected n or f in a cross-reference entry")
  result = XrefEntry(offset: offset, gen: gen, inUse: state.text == "n")

proc readSubsection(
    table: var XrefTable, data: string, pos: var int, section: int32, limits: PdfLimits
) =
  let first =
    readCount(data.bytes, pos, limits, "a cross-reference subsection or trailer").intVal
  let count = readCount(
    data.bytes, pos, limits, "the size of a cross-reference subsection"
  ).intVal
  let maxNum = min(int64(limits.maxObjects), int64(high(int32)))
  # The table grows only with entries that are there, whatever `count` claims.
  for i in 0'i64 ..< count:
    if i > maxNum - first:
      raise limitError("maxObjects")
    var entry = readEntry(data, pos, limits)
    entry.num = int32(first + i)
    entry.section = section
    table.entries.add entry

proc readTable(
    table: var XrefTable, data: string, pos: var int, section: int32, limits: PdfLimits
): PdfDict =
  ## Reads the subsections after `xref` and returns the trailer that follows them.
  var ahead = pos
  # Read outside the condition: Nim 2.4.2 never frees what a call there had put into its
  # result when it raises.
  var token = nextToken(data.bytes, ahead, limits)
  while not token.isKeyword("trailer"):
    table.readSubsection(data, pos, section, limits)
    ahead = pos
    token = nextToken(data.bytes, ahead, limits)
  pos = ahead
  var nulInName = false
  let trailer = parseObject(data.bytes, pos, limits, nulInName)
  if trailer.kind != pkDict:
    raise syntaxError(ahead, "expected a trailer dictionary")
  if nulInName:
    table.notes.add PdfNote(what: nkNulInName)
  result = trailer.dictVal

proc refuse*(feature: string) {.noreturn.} =
  ## Raises `PdfUnsupportedError` for a feature that this reader does not know.
  let error = newException(PdfUnsupportedError, "unsupported PDF feature: " & feature)
  error.feature = feature
  raise error

func hasType*(dict: PdfDict, name: string): bool =
  ## Checks for a `/Type` that is this name.
  let kind = dict.getOrDefault("Type")
  kind.kind == pkName and string(kind.nameVal) == name

func isProtected(trailer: PdfDict): bool =
  # A key whose value is null counts as absent.
  trailer.getOrDefault("Encrypt").kind != pkNull

proc meetTrailer(table: var XrefTable, trailer: PdfDict, section: int32) =
  ## Keeps the newest trailer, which is met first. Refuses a file when it does not name the
  ## `/Encrypt` that an older one names: nothing tells yet which objects that one covers.
  if section == 0:
    table.trailer = trailer
  elif trailer.isProtected and not table.trailer.isProtected:
    refuse("encryption")

proc findRows(
    table: var XrefTable, data: string, num: int32, dict: PdfDict, afterMark: int
): Slice[int] =
  ## Finds the data of a table that is a stream. Without a `/Length` that leads to its
  ## end, it goes on to the first `endstream`. That cannot pass a part for the whole, as
  ## the rows are counted.
  if plainStart(data, afterMark) < 0:
    table.notes.add PdfNote(what: nkStreamStart, num: num)
  let length = dict.getOrDefault("Length")
  var stated = none(Slice[int])
  if length.kind == pkInt:
    stated = statedSpan(data, afterMark, length.intVal)
  if stated.isSome:
    result = stated.get
  else:
    let start = afterLineEnd(data, afterMark)
    let stop = data.find(StreamEnd, start)
    if stop < 0:
      raise syntaxError(start, "the cross-reference stream has no endstream")
    let what = if length.kind == pkInt: nkLengthWrong else: nkLengthMissing
    table.notes.add PdfNote(what: what, num: num)
    result = start ..< stop

proc addRows(table: var XrefTable, rows: RowTable, num, section: int32) =
  ## Adds the entries of the stream `num`, and a note for each thing worked around in it.
  const notes: array[RowFault, PdfNoteKind] =
    [rfHalfPair: nkTableIndex, rfMoreRows: nkTableRows, rfFlateFrame: nkFlateFrame]
  for fault in rows.faults:
    table.notes.add PdfNote(what: notes[fault], num: num)
  var hasUnknown = false
  var next = table.entries.len
  # Room for all of them at once, as a table can hold millions.
  table.entries.setLen(next + rows.rowCount)
  for row in rows.rows:
    var entry = XrefEntry(num: row.num, section: section)
    case row.kind
    of rkFree, rkPlaced:
      entry.inUse = row.kind == rkPlaced
      entry.offset = row.place
      entry.gen = row.detail
    of rkPacked:
      entry.inUse = true
      entry.holder = int32(row.place)
      entry.offset = row.detail
    of rkUnknown:
      hasUnknown = true
    table.entries[next] = entry
    inc next
  # One note for all of them, as a small file can hold millions.
  if hasUnknown:
    table.notes.add PdfNote(what: nkTableRow, num: num)

proc readStreamTable(
    table: var XrefTable, data: string, start: int, section: int32, limits: PdfLimits
): PdfDict =
  ## Reads the table that is the stream at `start`, and returns its dictionary.
  # Nothing here is ever encrypted, not even in an encrypted file.
  var pos = start
  let header = readObjectHeader(data, pos, limits)
  let value = parseObject(data.bytes, pos, limits)
  let mark = afterTrivia(data, pos, data.len)
  if value.kind != pkDict or "W" notin value.dictVal or
      not data.continuesWith(StreamMark, mark):
    raise syntaxError(header.start, "expected a cross-reference table")
  result = value.dictVal
  table.meetTrailer(result, section)
  let num =
    if header.num <= high(int32):
      int32(header.num)
    else:
      0'i32
  if not result.hasType("XRef"):
    table.notes.add PdfNote(what: nkTableType, num: num)
  let span = table.findRows(data, num, result, mark + StreamMark.len)
  let rows = readRowTable(
    result,
    data.toOpenArrayByte(span.a, span.b),
    header.start,
    max(0, limits.maxDecodedStreamBytes - table.streamBytes),
    limits,
  )
  table.streamBytes += rows.unpackedBytes
  # One more than the objects, for the entry of number 0.
  if rows.rowCount - 1 > limits.maxObjects - table.streamRows:
    raise limitError("maxObjects")
  table.streamRows += rows.rowCount
  table.addRows(rows, num, section)

proc readHybridStream(
    table: var XrefTable,
    data: string,
    place: PdfObject,
    first: int,
    section: int32,
    limits: PdfLimits,
) =
  ## Reads the stream that the `/XRefStm` of a classic table names. The entries of the
  ## classic table start at `first`. Those it calls free come after the stream's: it says
  ## so of the objects in object streams, for programs that know no such streams.
  if place.kind != pkInt:
    raise syntaxError(table.base, "/XRefStm is not an integer")
  let start = filePosition(data, table.base, place.intVal)
  var free: seq[XrefEntry] = @[]
  var kept = first
  for i in first ..< table.entries.len:
    let entry = table.entries[i]
    if entry.inUse:
      table.entries[kept] = entry
      inc kept
    else:
      free.add entry
  table.entries.setLen(kept)
  # The stream's own /Prev is not followed: the chain is the one of the classic tables.
  discard table.readStreamTable(data, start, section, limits)
  table.entries.add free
  table.tables.add start

proc readSection(
    table: var XrefTable, data: string, start: int, section: int32, limits: PdfLimits
): PdfDict =
  ## Reads the table at `start` with its trailer, which it returns. The stream of a
  ## hybrid file takes the number after `section`.
  var pos = start
  let token = nextToken(data.bytes, pos, limits)
  # Without this cap, tables placed along one long gap would each read all of it.
  if token.offset - start > MaxGap:
    raise syntaxError(start, "expected a cross-reference table")
  if token.kind == tkInteger:
    result = table.readStreamTable(data, start, section, limits)
    if section == 0:
      table.kind = ptStream
  elif token.isKeyword("xref"):
    let first = table.entries.len
    result = table.readTable(data, pos, section, limits)
    table.meetTrailer(result, section)
    let stream = result.getOrDefault("XRefStm")
    if stream.kind != pkNull:
      table.readHybridStream(data, stream, first, section + 1, limits)
  else:
    raise syntaxError(token.offset, "expected a cross-reference table")

proc keepNewest(table: var XrefTable) =
  ## Leaves one entry per object number, in ascending order.
  # The sort is stable and the newest table was read first, so its entry comes first.
  table.entries.sort do(a, b: XrefEntry) -> int:
    cmp(a.num, b.num)
  var kept = 0
  for i in 0 ..< table.entries.len:
    let entry = table.entries[i]
    if kept == 0 or table.entries[kept - 1].num != entry.num:
      table.entries[kept] = entry
      inc kept
    else:
      if table.entries[kept - 1].section == entry.section and
          table.entries[kept - 1] != entry:
        table.notes.add PdfNote(what: nkRepeatedEntry, num: entry.num)
      if entry.isPlaced:
        table.superseded.add entry.offset
  table.entries.setLen(kept)

proc readChain*(table: var XrefTable, data: string, start: int, limits: PdfLimits) =
  ## Reads the table at `start` and those its `/Prev` chain leads to. After an error
  ## `table` holds the entries read until then.
  table.start = start
  var next = start
  var visited: seq[int] = @[]
  var hasNext = true
  var addedCrypt = false
  while hasNext:
    # Two numbers for each table, as a classic one can come with a stream.
    let place = next
    let trailer = table.readSection(data, next, int32(2 * visited.len), limits)
    if not addedCrypt and visited.len > 0 and table.trailer.isProtected and
        not trailer.isProtected and place < visited[^1]:
      table.notes.add PdfNote(what: nkCryptAdded)
      addedCrypt = true
    visited.add next
    let prev = trailer.getOrDefault("Prev")
    hasNext = prev.kind != pkNull
    if hasNext:
      if prev.kind != pkInt:
        raise syntaxError(next, "/Prev is not an integer in the trailer of the table")
      elif prev.intVal == 0:
        # The header lies there, so this can only mean that no table is left.
        table.notes.add PdfNote(what: nkPrevZero)
        hasNext = false
      else:
        next = filePosition(data, table.base, prev.intVal)
        if next in visited:
          table.notes.add PdfNote(what: nkPrevLoop)
          hasNext = false
        elif visited.len > limits.maxPrevHops:
          raise limitError("maxPrevHops")
  table.tables.add visited
  table.keepNewest()

proc readXref*(data: string, limits = PdfLimits()): XrefTable =
  ## Finds the header and the last `startxref`, then reads the newest table and those its
  ## `/Prev` chain leads to, each where the file says it is and numbered as written.
  ## A table can be a stream, and a classic one can name a stream in `/XRefStm`, which
  ## counts before the older tables and before what the classic one calls free.
  ## The newest entry of an object wins, and the first one within a table. `/Size` is
  ## only consulted for a stream without `/Index`. No table is searched for: one that is
  ## not at its place raises `PdfSyntaxError`, as does a stream with fewer entries than
  ## it says. Also raises `PdfUnsupportedError`, as for an `/Encrypt` that only an older
  ## trailer has, and `PdfLimitError`, for which the entries of all streams together count
  ## against `maxObjects`, and their unpacked bytes against `maxDecodedStreamBytes`.
  ## Notes `nkCryptAdded` when the newest trailer has `/Encrypt` and a table without it stands
  ## before the table whose `/Prev` names it, as an update stands behind what it updates: an
  ## update added the protection. The two tables of a linearized file are one writing, the
  ## named one behind the one that names it, so they are not noted, updated or not.
  result = XrefTable(base: findHeader(data))
  let start = filePosition(data, result.base, result.readStart(data, limits))
  result.readChain(data, start, limits)

func refs*(table: XrefTable): seq[PdfRef] =
  ## Lists the objects in use that a reference can name, ascending by number.
  result = @[]
  for entry in table.entries:
    if entry.inUse and entry.num > 0 and entry.gen <= int64(high(uint16)):
      result.add PdfRef(num: entry.num, gen: uint16(entry.gen))

func highestNum*(table: XrefTable): int32 =
  ## Returns the highest object number that a table lists, free ones included, or 0.
  result = 0
  if table.entries.len > 0:
    result = table.entries[^1].num

func entryOf*(table: XrefTable, num: int32): XrefEntry =
  ## Returns the entry of an object, or a free entry when no table lists it.
  let i = table.entries.binarySearch(num) do(entry: XrefEntry, key: int32) -> int:
    cmp(entry.num, key)
  if i >= 0:
    result = table.entries[i]
  else:
    result = XrefEntry()

func firstFree*(table: XrefTable): int32 =
  ## Returns the number that the entry of object 0 leads to, where the chain of free
  ## objects starts. 0 when none is free, and when the chain goes in a circle or leads to
  ## anything but free objects: then nothing can be linked to it.
  let start = table.entryOf(0)
  var
    next = start.offset
    hops = 0
    isChain = not start.inUse
  while isChain and next != 0:
    isChain = hops < table.entries.len and next in 1'i64 .. int64(table.highestNum)
    if isChain:
      let entry = table.entryOf(int32(next))
      isChain = entry.num == next and not entry.inUse
      next = entry.offset
      inc hops
  result =
    if isChain:
      int32(start.offset)
    else:
      0

proc putFirst*(table: var XrefTable, entries: seq[XrefEntry]) =
  ## Adds entries that count before those the table has for the same objects.
  var all = newSeqOfCap[XrefEntry](entries.len + table.entries.len)
  for entry in entries:
    all.add entry
    all[^1].section = -1
  all.add table.entries
  table.entries = move(all)
  table.keepNewest()

proc objectAt*(
    data: string, base: int, offset: int64, limits: PdfLimits
): tuple[start: int, num, gen: int64] =
  ## Reads the object header that `offset` leads to. `start` is -1 when none is there.
  try:
    var pos = filePosition(data, base, offset)
    result = readObjectHeader(data, pos, limits)
  except PdfSyntaxError, PdfLimitError:
    result = (-1, -1'i64, -1'i64)

proc addPlace(
    places: var seq[int], data: string, base: int, offset: int64, limits: PdfLimits
) =
  ## Adds the position of the object header that `offset` leads to, if one stands there.
  let start = objectAt(data, base, offset, limits).start
  if start >= 0:
    places.add start

proc listPlaces*(table: XrefTable, data: string, limits: PdfLimits): seq[int] =
  ## Lists where the tables lie and where an entry, superseded ones included, leads to
  ## an object header, whatever its number. The positions ascend and are never empty.
  result = table.tables
  for entry in table.entries:
    if entry.isPlaced:
      result.addPlace(data, table.base, entry.offset, limits)
  for offset in table.superseded:
    result.addPlace(data, table.base, offset, limits)
  result.sort()
