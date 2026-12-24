## Reads the classic cross-reference tables and the trailers of a PDF file.

import std/[algorithm, parseutils, strutils]
import ./[lexer, limits, objects, parser, streamdata]

const
  Reach* = 256
    ## Bytes in which an object header must be complete, counted from the offset in the
    ## table. The cap keeps many entries along one gap from each reading all of it.
  HeaderMark = "%PDF-"
  StartMark = "startxref"
  EndMark = "%%EOF"
  HeaderWindow = 1024 ## Bytes that may stand before the header.
  StartWindow = 2048 ## Bytes at the end of the file that are searched for `startxref`.
  MaxGap = 16 ## Bytes that may stand between the place given for a table and `xref`.

type
  PdfNoteKind* = enum
    ## The faults a reader works around instead of refusing the file. The text of each
    ## says to a user what is wrong. At most one `nkRebuilt` note is given for a file.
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
    nkRebuiltUnreadable =
      "the file's table of objects cannot be read, so it was rebuilt from the objects"
    nkRebuiltTooLarge =
      "the file's table of objects exceeds a limit, so it was rebuilt from the objects"
    nkRebuiltMisplaced =
      "the file's table gives a wrong place for an object, so it was rebuilt from the objects"
    nkDecodeParms = "/DecodeParms does not give each filter a dictionary or null"
    nkPredictorZero = "/Predictor 0 is no predictor and is read as none"
    nkFlateFrame =
      "the zlib header or checksum of the stream's data is missing or wrong"
    nkDataCut = "the stream's packed data is incomplete"
    nkDataDamaged = "the stream's packed data is damaged"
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
    gen*: int64 ## As written, so it can exceed every generation a `PdfRef` can hold.
    offset*: int64 ## As written. Added to `XrefTable.base` to reach the object.

  XrefTable* = object ## All tables of a file as one.
    base*: int
      ## Where offsets count from: the position of the header, or 0 without a header.
    trailer*: PdfDict ## The newest trailer.
    notes*: seq[PdfNote]
    entries*: seq[XrefEntry] ## One per object number, ascending.
    superseded*: seq[int64] ## Offsets of objects in use that a newer entry replaced.
    tables*: seq[int] ## File positions of the tables, in no order.

template bytes*(data: string): untyped =
  ## Views the bytes of a string without copying them.
  data.toOpenArrayByte(0, data.high)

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

proc findHeader(data: string): int =
  result = headerPosition(data)
  if result < 0:
    raise syntaxError(0, "no PDF header in the first " & $HeaderWindow & " bytes")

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
  while not nextToken(data.bytes, ahead, limits).isKeyword("trailer"):
    table.readSubsection(data, pos, section, limits)
    ahead = pos
  pos = ahead
  var nulInName = false
  let trailer = parseObject(data.bytes, pos, limits, nulInName)
  if trailer.kind != pkDict:
    raise syntaxError(ahead, "expected a trailer dictionary")
  if nulInName:
    table.notes.add PdfNote(what: nkNulInName)
  result = trailer.dictVal

proc isXrefStream(data: string, start: int, limits: PdfLimits): bool =
  var pos = start
  discard readObjectHeader(data, pos, limits)
  let value = parseObject(data.bytes, pos, limits)
  if value.kind == pkDict:
    let kind = value.dictVal.getOrDefault("Type")
    result = kind.kind == pkName and string(kind.nameVal) == "XRef"

proc refuse*(feature: string) {.noreturn.} =
  ## Raises `PdfUnsupportedError` for a feature that this reader does not know.
  let error = newException(PdfUnsupportedError, "unsupported PDF feature: " & feature)
  error.feature = feature
  raise error

proc readSection(
    table: var XrefTable, data: string, start: int, section: int32, limits: PdfLimits
): PdfDict =
  ## Reads the table at `start` with its trailer, which it returns.
  var pos = start
  let token = nextToken(data.bytes, pos, limits)
  # Without this cap, tables placed along one long gap would each read all of it.
  if token.offset - start > MaxGap:
    raise syntaxError(start, "expected a cross-reference table")
  if token.kind == tkInteger and isXrefStream(data, start, limits):
    refuse("cross-reference stream")
  if not token.isKeyword("xref"):
    raise syntaxError(token.offset, "expected a cross-reference table")
  result = table.readTable(data, pos, section, limits)
  # A key whose value is null counts as absent.
  if result.getOrDefault("XRefStm").kind != pkNull:
    refuse("hybrid cross-reference table")
  if result.getOrDefault("Encrypt").kind != pkNull:
    refuse("encryption")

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
      if entry.inUse:
        table.superseded.add entry.offset
  table.entries.setLen(kept)

proc readXref*(data: string, limits = PdfLimits()): XrefTable =
  ## Finds the header and the last `startxref`, then reads the newest table and those its
  ## `/Prev` chain leads to, each where the file says it is and numbered as written.
  ## The newest entry of an object wins, and the first one within a table. `/Size` is
  ## not consulted. Nothing is searched for: a table that is not at its place raises
  ## `PdfSyntaxError`. Also raises `PdfLimitError` and `PdfUnsupportedError`.
  result = XrefTable(base: findHeader(data))
  var next = filePosition(data, result.base, result.readStart(data, limits))
  var visited: seq[int] = @[]
  var hasNext = true
  while hasNext:
    let trailer = result.readSection(data, next, int32(visited.len), limits)
    if visited.len == 0:
      result.trailer = trailer
    visited.add next
    let prev = trailer.getOrDefault("Prev")
    hasNext = prev.kind != pkNull
    if hasNext:
      if prev.kind != pkInt:
        raise syntaxError(next, "/Prev is not an integer in the trailer of the table")
      elif prev.intVal == 0:
        # The header lies there, so this can only mean that no table is left.
        result.notes.add PdfNote(what: nkPrevZero)
        hasNext = false
      else:
        next = filePosition(data, result.base, prev.intVal)
        if next in visited:
          result.notes.add PdfNote(what: nkPrevLoop)
          hasNext = false
        elif visited.len > limits.maxPrevHops:
          raise limitError("maxPrevHops")
  result.tables = move(visited)
  result.keepNewest()

func refs*(table: XrefTable): seq[PdfRef] =
  ## Lists the objects in use that a reference can name, ascending by number.
  result = @[]
  for entry in table.entries:
    if entry.inUse and entry.num > 0 and entry.gen <= int64(high(uint16)):
      result.add PdfRef(num: entry.num, gen: uint16(entry.gen))

func entryOf*(table: XrefTable, num: int32): XrefEntry =
  ## Returns the entry of an object, or a free entry when no table lists it.
  let i = table.entries.binarySearch(num) do(entry: XrefEntry, key: int32) -> int:
    cmp(entry.num, key)
  if i >= 0:
    result = table.entries[i]
  else:
    result = XrefEntry()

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
    if entry.inUse:
      result.addPlace(data, table.base, entry.offset, limits)
  for offset in table.superseded:
    result.addPlace(data, table.base, offset, limits)
  result.sort()
