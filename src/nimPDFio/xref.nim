## Reads the classic cross-reference tables and the trailers of a PDF file.

import std/[algorithm, parseutils, strutils]
import ./[lexer, limits, objects, parser]

const
  HeaderMark = "%PDF-"
  StartMark = "startxref"
  EndMark = "%%EOF"
  HeaderWindow = 1024 ## Bytes that may stand before the header.
  StartWindow = 2048 ## Bytes at the end of the file that are searched for `startxref`.
  # White space of the file format. The vertical tab is not part of it.
  White = {'\0', '\t', '\n', '\f', '\r', ' '}

type
  PdfNoteKind* = enum ## The faults a reader works around instead of refusing the file.
    nkFileEnd = "the file does not end with startxref, an offset and %%EOF"
    nkPrevLoop = "/Prev leads back to a cross-reference table already read"
    nkTableStart = "a cross-reference table numbers its first entry 1 instead of 0"
    nkRepeatedEntry = "one cross-reference table gives the object two places"
    nkStreamStart = "the stream keyword is not followed by CR LF or LF"
    nkLengthMissing = "the stream has no usable /Length"
    nkLengthWrong = "the stream's /Length does not lead to endstream"
    nkEndobjMissing = "the object is not followed by endobj"
    nkStreamCut = "the stream ends without endstream"
    nkEmptyObject = "the object has no value before endobj"

  PdfNote* = object ## One fault that was worked around.
    what*: PdfNoteKind
    num*: int32 ## Number of the object, or 0 when the note is about the whole file.

  XrefEntry* = object ## Where one object lies. The default value is a free entry.
    num: int32
    section: int32 ## The table it was read from. 0 is the newest.
    inUse*: bool
    gen*: int64 ## As written, so it can exceed every generation a `PdfRef` can hold.
    offset*: int64 ## Counted from the header. Not checked against the file's length.

  XrefTable* = object ## All tables of a file as one.
    base*: int ## Position of the header, from which the file's offsets count.
    trailer*: PdfDict ## The newest trailer.
    notes*: seq[PdfNote]
    entries: seq[XrefEntry] ## One per object number, ascending.
    positions: seq[int] ## File positions of tables and indexed objects, ascending.

template bytes*(data: string): untyped =
  ## Views the bytes of a string without copying them.
  data.toOpenArrayByte(0, data.high)

func afterWhite*(data: string, pos: int): int {.inline.} =
  ## Returns the position of the first byte at or after `pos` that is not white space.
  pos + data.skipWhile(White, pos)

func isKeyword*(token: PdfToken, word: string): bool {.inline.} =
  ## Checks for a keyword by its exact spelling.
  token.kind == tkKeyword and token.text == word

proc readCount(data: string, pos: var int, limits: PdfLimits, what: string): int64 =
  let token = nextToken(data.bytes, pos, limits)
  if token.kind != tkInteger or token.intVal < 0:
    raise syntaxError(token.offset, "expected " & what)
  result = token.intVal

proc readObjectHeader*(
    data: string, pos: var int, limits: PdfLimits
): tuple[num, gen: int64] =
  ## Reads `num gen obj` and advances `pos` past it.
  let num = readCount(data, pos, limits, "a PDF object number")
  let gen = readCount(data, pos, limits, "a PDF generation number")
  let token = nextToken(data.bytes, pos, limits)
  if not token.isKeyword("obj"):
    raise syntaxError(token.offset, "expected the keyword obj")
  result = (num, gen)

proc filePosition*(data: string, base: int, offset: int64): int =
  ## Turns an offset that counts from the header at `base` into a position in `data`.
  ## Raises `PdfSyntaxError` when it lies outside the file.
  if offset < 0 or offset > data.len - base:
    raise syntaxError(data.len, "PDF offset " & $offset & " lies outside the file")
  result = base + int(offset)

proc findHeader(data: string): int =
  result = data.find(HeaderMark, 0, HeaderWindow + HeaderMark.high)
  if result < 0:
    raise syntaxError(0, "no PDF header in the first " & $HeaderWindow & " bytes")

proc readStart(table: var XrefTable, data: string, limits: PdfLimits): int64 =
  ## Reads the offset of the newest table from the end of the file.
  let mark = data.rfind(StartMark, max(table.base, data.len - StartWindow))
  if mark < 0:
    raise syntaxError(data.len, "no startxref in the last " & $StartWindow & " bytes")
  var pos = mark + StartMark.len
  result = readCount(data, pos, limits, "the offset of a cross-reference table")
  let fileEnd = afterWhite(data, pos)
  if not data.continuesWith(EndMark, fileEnd) or
      afterWhite(data, fileEnd + EndMark.len) < data.len:
    table.notes.add PdfNote(what: nkFileEnd)

proc readEntry(data: string, pos: var int, limits: PdfLimits): XrefEntry =
  # Read as tokens, because entries of 19 and 21 bytes are met besides the standard 20.
  let offset = readCount(data, pos, limits, "an object's offset")
  let gen = readCount(data, pos, limits, "a PDF generation number")
  let state = nextToken(data.bytes, pos, limits)
  if not (state.isKeyword("n") or state.isKeyword("f")):
    raise syntaxError(state.offset, "expected n or f in a cross-reference entry")
  result = XrefEntry(offset: offset, gen: gen, inUse: state.text == "n")

proc headerNumber(data: string, base: int, offset: int64, limits: PdfLimits): int64 =
  ## Number in the header at `offset`, or -1 when no header stands there.
  result = -1
  if offset >= 0 and base >= 0 and offset <= int64(data.len - base):
    var pos = base + int(offset)
    try:
      result = readObjectHeader(data, pos, limits).num
    except PdfSyntaxError, PdfLimitError:
      result = -1

proc headersConfirmShift(
    data: string, base: int, entries: openArray[XrefEntry], limits: PdfLimits
): bool =
  ## True when a live header carries the number one lower and no header carries another.
  var confirmed = false
  var contradicted = false
  for entry in entries:
    if entry.inUse and not contradicted:
      let found = headerNumber(data, base, entry.offset, limits)
      if found >= 0:
        if found == int64(entry.num) - 1:
          confirmed = true
        else:
          contradicted = true
  result = confirmed and not contradicted

proc readSubsection(
    table: var XrefTable,
    data: string,
    pos: var int,
    section: int32,
    opensTable: bool,
    limits: PdfLimits,
) =
  let first = readCount(data, pos, limits, "a cross-reference subsection or trailer")
  let count = readCount(data, pos, limits, "the size of a cross-reference subsection")
  let maxNum = min(int64(limits.maxObjects), int64(high(int32)))
  let start = table.entries.len
  # The table grows only with entries that are there, whatever `count` claims.
  for i in 0'i64 ..< count:
    if i > maxNum - first:
      raise limitError("maxObjects")
    var entry = readEntry(data, pos, limits)
    entry.num = int32(first + i)
    entry.section = section
    table.entries.add entry

  # A table that starts at 1 is object 0's table only when the objects say so.
  if opensTable and first == 1 and count > 0 and
      headersConfirmShift(
        data, table.base, table.entries.toOpenArray(start, table.entries.high), limits
      ):
    for i in start ..< table.entries.len:
      dec table.entries[i].num
    table.notes.add PdfNote(what: nkTableStart)

proc readTable(
    table: var XrefTable, data: string, pos: var int, section: int32, limits: PdfLimits
): PdfDict =
  ## Reads the subsections after `xref` and returns the trailer that follows them.
  var ahead = pos
  var opensTable = true
  while not nextToken(data.bytes, ahead, limits).isKeyword("trailer"):
    table.readSubsection(data, pos, section, opensTable, limits)
    opensTable = false
    ahead = pos
  pos = ahead
  let trailer = parseObject(data.bytes, pos, limits)
  if trailer.kind != pkDict:
    raise syntaxError(ahead, "expected a trailer dictionary")
  result = trailer.dictVal

proc isXrefStream(data: string, start: int, limits: PdfLimits): bool =
  var pos = start
  discard readObjectHeader(data, pos, limits)
  let value = parseObject(data.bytes, pos, limits)
  if value.kind == pkDict:
    let kind = value.dictVal.getOrDefault("Type")
    result = kind.kind == pkName and string(kind.nameVal) == "XRef"

proc refuse(feature: string) {.noreturn.} =
  let error = newException(PdfUnsupportedError, "unsupported PDF feature: " & feature)
  error.feature = feature
  raise error

proc readSection(
    table: var XrefTable, data: string, start: int, section: int32, limits: PdfLimits
): PdfDict =
  ## Reads the table at `start` with its trailer, which it returns.
  var pos = start
  let token = nextToken(data.bytes, pos, limits)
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
    elif table.entries[kept - 1].section == entry.section and
        table.entries[kept - 1] != entry:
      table.notes.add PdfNote(what: nkRepeatedEntry, num: entry.num)
  table.entries.setLen(kept)

proc readXref*(data: string, limits = PdfLimits()): XrefTable =
  ## Finds the header and `startxref`, then reads the newest table and those its
  ## `/Prev` chain leads to. The newest entry of an object wins, and the first one
  ## within a table. `/Size` is not consulted.
  ## Raises `PdfSyntaxError`, `PdfLimitError` or `PdfUnsupportedError`.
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
      next = filePosition(data, result.base, prev.intVal)
      if next in visited:
        result.notes.add PdfNote(what: nkPrevLoop)
        hasNext = false
      elif visited.len > limits.maxPrevHops:
        raise limitError("maxPrevHops")
  # A superseded object still marks a boundary in its revision.
  result.positions = move(visited)
  for entry in result.entries:
    if entry.inUse and entry.offset <= data.len - result.base:
      result.positions.add result.base + int(entry.offset)
  result.positions.sort()
  result.keepNewest()

func entryOf*(table: XrefTable, num: int32): XrefEntry =
  ## Returns the entry of an object, or a free entry when no table lists it.
  let i = table.entries.binarySearch(num) do(entry: XrefEntry, key: int32) -> int:
    cmp(entry.num, key)
  if i >= 0:
    result = table.entries[i]
  else:
    result = XrefEntry()

func nextOffset*(table: XrefTable, start, fileEnd: int): int =
  ## Finds the first indexed object or table after `start`, or returns `fileEnd`.
  let i = table.positions.upperBound(start)
  result =
    if i < table.positions.len:
      table.positions[i]
    else:
      fileEnd
