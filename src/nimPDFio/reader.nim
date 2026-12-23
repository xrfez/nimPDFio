## Opens a PDF file held in memory and loads its objects one at a time.

import std/[hashes, options, sets, strutils, tables]
import ./[lexer, limits, objects, parser, xref]

export PdfNote, PdfNoteKind

const
  StreamMark = "stream"
  StreamEnd = "endstream"
  ObjectEnd = "endobj"
  PdfWhite = {'\0', '\t', '\n', '\f', '\r', ' '}
  TokenBoundary = PdfWhite + {'(', ')', '<', '>', '[', ']', '{', '}', '/', '%'}

type
  ParsedObject = object
    value: PdfObject ## A stream is here without its data.
    data: Slice[int] ## Where the data of a stream lies in the file.

  PdfReader* = object
    ## An open file that owns its bytes and cache. Construct with `openPdf`.
    ## A reader can be moved or borrowed by a proc. It cannot be copied.
    data: string
    limits: PdfLimits
    table: XrefTable
    kept: Table[int32, ParsedObject]
    keptBytes, keptSlots: int
    noted: OrderedSet[PdfNote] ## A set, as an object can be parsed more than once.

proc `=copy`*(dest: var PdfReader, src: PdfReader) {.error.}
proc `=dup`*(src: PdfReader): PdfReader {.error.}

proc openPdf*(data: sink string, limits = PdfLimits()): PdfReader =
  ## Opens a file from its bytes and takes ownership of them. Reads the header, the
  ## cross-reference tables and the trailers, but no object.
  ## Up to 1,024 bytes may precede the header. Offsets in the file count from the
  ## header, while the `offset` of a `PdfSyntaxError` counts from the start of `data`.
  ## Raises `PdfSyntaxError` for a damaged file and `PdfLimitError` for one that
  ## exceeds `limits`. Raises `PdfUnsupportedError` for an encrypted file, a
  ## cross-reference stream and a hybrid file with `/XRefStm`.
  result = PdfReader(limits: limits, table: readXref(data, limits))
  result.data = data
  for note in result.table.notes:
    result.noted.incl note

func trailer*(r: PdfReader): lent PdfDict =
  ## Borrows the newest trailer. Its `/Root` refers to the document catalog.
  r.table.trailer

func notes*(r: PdfReader): seq[PdfNote] =
  ## Lists the faults worked around so far, each once, in the order they were met.
  ## Loading an object can add to the list.
  result = newSeqOfCap[PdfNote](r.noted.len)
  for note in r.noted:
    result.add note

func entryOf(r: PdfReader, at: PdfRef): XrefEntry =
  ## Returns a free entry when the reference names no object.
  result = XrefEntry()
  if at.num > 0:
    let entry = r.table.entryOf(at.num)
    if entry.gen == int64(at.gen):
      result = entry

func afterWhite(data: string, pos, bound: int): int =
  result = pos
  while result < bound and data[result] in PdfWhite:
    inc result

func afterTrivia(data: string, pos, bound: int): int =
  result = afterWhite(data, pos, bound)
  while result < bound and data[result] == '%':
    let eol = data.find({'\r', '\n'}, result, bound - 1)
    if eol < 0:
      result = bound
    else:
      result = afterWhite(data, eol, bound)

func keywordAt(data, word: string, pos, bound: int): bool =
  let last = bound - word.len
  result =
    pos <= last and data.continuesWith(word, pos) and
    (pos == last or data[pos + word.len] in TokenBoundary)

proc parseValue(
    r: var PdfReader, at: PdfRef, entry: XrefEntry, pos, bound: var int
): PdfObject =
  ## Reads an object without the data of a stream and leaves `pos` after its value.
  pos = filePosition(r.data, r.table.base, entry.offset)
  let start = pos
  bound = r.table.nextOffset(start, r.data.len)
  let header = readObjectHeader(r.data, pos, r.limits)
  if header != (int64(at.num), int64(at.gen)):
    raise syntaxError(
      start,
      "expected PDF object " & $at.num & " " & $at.gen & ", found " & $header.num & " " &
        $header.gen,
    )
  pos = afterTrivia(r.data, pos, bound)
  if keywordAt(r.data, ObjectEnd, pos, bound):
    r.noted.incl PdfNote(what: nkEmptyObject, num: at.num)
    result = toPdf()
  else:
    result = parseObject(r.data.toOpenArrayByte(0, bound - 1), pos, r.limits)

proc streamLength(r: var PdfReader, dict: PdfDict): Option[int64] =
  ## Returns the value of `/Length`, or none when no number can be found.
  # Only the values of the objects on the way are read and never their stream data, so
  # a stream whose length refers to a stream cannot recurse.
  var length = dict.getOrDefault("Length")
  var hops = 0
  while length.kind == pkRef:
    if hops >= r.limits.maxReferenceHops:
      raise limitError("maxReferenceHops")
    inc hops
    let entry = r.entryOf(length.refVal)
    if entry.inUse:
      var pos, bound = 0
      try:
        length = r.parseValue(length.refVal, entry, pos, bound)
      except PdfSyntaxError:
        length = toPdf()
    else:
      length = toPdf()
  if length.kind == pkInt:
    result = some(length.intVal)
  else:
    result = none(int64)

func afterLineEnd(data: string, pos, bound: int): int =
  result = pos
  if result < bound and data[result] == '\r':
    inc result
  if result < bound and data[result] == '\n':
    inc result

func lengthMark(data: string, start, bound: int, length: Option[int64]): int =
  result = -1
  if length.isSome and length.get >= 0 and length.get <= bound - start:
    result = afterWhite(data, start + int(length.get), bound)

proc dataStart(
    r: var PdfReader, num: int32, afterMark, bound: int, length: Option[int64]
): int =
  ## Starts after the line ending. Padding requires a length and a closing marker.
  result = afterLineEnd(r.data, afterMark, bound)
  if result == afterMark or r.data[result - 1] != '\n':
    r.noted.incl PdfNote(what: nkStreamStart, num: num)
    var padded = afterMark
    while padded < bound and r.data[padded] in {' ', '\t'}:
      inc padded
    let start = afterLineEnd(r.data, padded, bound)
    if padded > afterMark and start > padded:
      let mark = lengthMark(r.data, start, bound, length)
      if mark >= 0 and (
        keywordAt(r.data, StreamEnd, mark, bound) or
        keywordAt(r.data, ObjectEnd, mark, bound)
      ):
        result = start

func findStreamEnd(data: string, start, bound: int): int =
  ## Prefers a marker followed by endobj. Retains the last candidate as a fallback.
  result = -1
  var pos = start
  while pos < bound:
    let mark = data.find(StreamEnd, pos, bound - 1)
    if mark < 0:
      break
    pos = mark + StreamEnd.len
    if keywordAt(data, StreamEnd, mark, bound):
      result = mark
      pos = afterTrivia(data, pos, bound)
      if keywordAt(data, ObjectEnd, pos, bound):
        break

func findObjectEnd(data: string, start, bound: int): int =
  ## Uses the last complete endobj before the next indexed position.
  result = -1
  var pos = start
  while pos < bound:
    let mark = data.find(ObjectEnd, pos, bound - 1)
    if mark < 0:
      break
    pos = mark + ObjectEnd.len
    if (mark == start or data[mark - 1] in TokenBoundary) and
        keywordAt(data, ObjectEnd, mark, bound):
      result = mark

func beforeLineEnd(data: string, start, stop: int): int =
  ## Leaves out one line end at the end of `data[start ..< stop]`.
  result = stop
  if result > start and data[result - 1] == '\n':
    dec result
  if result > start and data[result - 1] == '\r':
    dec result

proc findData(
    r: var PdfReader, num: int32, dict: PdfDict, afterMark, bound: int
): Slice[int] =
  ## Finds the stream data and records the repairs within its indexed object.
  let length = r.streamLength(dict)
  let start = r.dataStart(num, afterMark, bound, length)
  let declared = lengthMark(r.data, start, bound, length)
  var mark = declared
  if mark < 0 or not keywordAt(r.data, StreamEnd, mark, bound) or
      not keywordAt(
        r.data, ObjectEnd, afterTrivia(r.data, mark + StreamEnd.len, bound), bound
      ):
    mark = findStreamEnd(r.data, start, bound)
  let cut = mark < 0
  let closing =
    if cut:
      findObjectEnd(r.data, start, bound)
    else:
      mark
  let confirmed = declared >= 0 and declared == closing
  if not confirmed:
    let what = if length.isSome: nkLengthWrong else: nkLengthMissing
    r.noted.incl PdfNote(what: what, num: num)
  if cut:
    r.noted.incl PdfNote(what: nkStreamCut, num: num)
  if closing < 0 or (
    not cut and
    not keywordAt(
      r.data, ObjectEnd, afterTrivia(r.data, closing + StreamEnd.len, bound), bound
    )
  ):
    r.noted.incl PdfNote(what: nkEndobjMissing, num: num)
  let stop =
    if confirmed:
      start + int(length.get)
    elif closing >= 0:
      beforeLineEnd(r.data, start, closing)
    else:
      bound
  result = start ..< stop

proc parseWhole(r: var PdfReader, at: PdfRef, entry: XrefEntry): ParsedObject =
  ## Reads an object up to its `endobj` and finds the data of a stream.
  var pos, bound = 0
  result = ParsedObject(value: r.parseValue(at, entry, pos, bound))
  let token = nextToken(r.data.toOpenArrayByte(0, bound - 1), pos, r.limits)
  if result.value.kind == pkDict and token.kind == tkKeyword and
      token.text.startsWith(StreamMark):
    var dict = move(result.value.dictVal)
    result.data = r.findData(at.num, dict, token.offset + StreamMark.len, bound)
    dict.del("Length")
    result.value = toPdf(dict, "")
  elif not token.isKeyword(ObjectEnd):
    r.noted.incl PdfNote(what: nkEndobjMissing, num: at.num)

func memoryBytes(o: PdfObject): int {.raises: [].}

func memoryBytes(dict: PdfDict): int =
  result = 0
  for key, value in dict:
    result += sizeof(string) + key.len + memoryBytes(value)

func memoryBytes(o: PdfObject): int =
  ## Estimates the memory an object takes, without what the allocator adds.
  result = sizeof(PdfObject)
  case o.kind
  of pkName:
    result += string(o.nameVal).len
  of pkString:
    result += o.strVal.len
  of pkArray:
    for value in o.arrayVal:
      result += memoryBytes(value)
  of pkDict:
    result += memoryBytes(o.dictVal)
  of pkStream:
    result += memoryBytes(o.streamDict) + o.streamData.len
  of pkNull, pkBool, pkInt, pkReal, pkRef:
    discard

const
  InitialCacheSlots = 4
  CacheSlotBytes = sizeof(tuple[hash: Hash, key: int32, value: ParsedObject])

func slotsAfterInsert(r: PdfReader): int =
  # Match std/tables: initTable(0) has four slots, and it doubles before an
  # insert when fewer than four slots remain or occupancy exceeds two thirds.
  let count = r.kept.len
  result = r.keptSlots
  if result == 0:
    result = InitialCacheSlots
  elif result - count < 4 or result < count + count div 2:
    result *= 2

proc keep(r: var PdfReader, num: int32, parsed: ParsedObject) =
  ## Budgets the table's full allocation and the payloads outside its slots.
  let cap = r.limits.maxCachedBytes
  let payload = memoryBytes(parsed.value) - sizeof(PdfObject)
  let minimum = InitialCacheSlots * CacheSlotBytes
  if cap >= minimum and payload <= cap - minimum:
    var slots = r.slotsAfterInsert()
    let keptPayloads = r.keptBytes - r.keptSlots * CacheSlotBytes
    if keptPayloads > cap - payload - slots * CacheSlotBytes:
      # Starting over is cheap and favours the objects in use now.
      r.kept = default(Table[int32, ParsedObject])
      r.keptBytes = 0
      r.keptSlots = 0
      slots = InitialCacheSlots
    if r.keptSlots == 0:
      r.kept = initTable[int32, ParsedObject](0)
    r.kept[num] = parsed
    r.keptBytes += payload + (slots - r.keptSlots) * CacheSlotBytes
    r.keptSlots = slots

func withData(r: PdfReader, parsed: sink ParsedObject): PdfObject =
  ## Gives a stream its data, which stays in the file until a caller asks for it.
  let span = parsed.data
  result = parsed.value
  if result.kind == pkStream:
    result.streamData = r.data.substr(span.a, span.b)

proc load*(r: var PdfReader, at: PdfRef): PdfObject =
  ## Returns the object that `at` refers to, or null when the object is free or absent
  ## or has another generation. An empty object returns null and adds a note.
  ## An object that is itself a reference comes back as one, which `resolve` follows.
  ## A stream comes back with its data as stored, still encoded, and without its
  ## `/Length`: the length of `streamData` says it, even where the file's was wrong.
  ## Stream recovery ends at the next object or cross-reference table. Notes record
  ## any repaired length, start or missing closing marker.
  ## Parsed objects and their cache slots are kept up to about `maxCachedBytes`.
  ## A cached stream holds the position of its data.
  ## Raises `PdfSyntaxError` when the file has no such object at the place its table
  ## gives, or when the object is damaged, and `PdfLimitError` when it exceeds a limit.
  let entry = r.entryOf(at)
  if not entry.inUse:
    result = toPdf()
  elif at.num in r.kept:
    result = r.withData(r.kept.getOrDefault(at.num))
  else:
    let parsed = r.parseWhole(at, entry)
    r.keep(at.num, parsed)
    result = r.withData(parsed)

proc resolve*(r: var PdfReader, value: sink PdfObject): PdfObject =
  ## Follows `value` while it is a reference and returns the first object that is none.
  ## Any other value comes back as it is. Raises like `load`, and `PdfLimitError` after
  ## `maxReferenceHops` references, which also ends a circle of them.
  result = value
  var hops = 0
  while result.kind == pkRef:
    if hops >= r.limits.maxReferenceHops:
      raise limitError("maxReferenceHops")
    inc hops
    result = r.load(result.refVal)
