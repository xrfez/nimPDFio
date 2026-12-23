## Opens a PDF file held in memory and loads its objects one at a time.

import std/[algorithm, hashes, options, sets, strutils, tables]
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
    places: seq[int] ## Where objects and tables start. Empty until a search needs it.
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
    r: var PdfReader, at: PdfRef, entry: XrefEntry, pos: var int
): PdfObject =
  ## Reads an object without the data of a stream and leaves `pos` after its value.
  pos = filePosition(r.data, r.table.base, entry.offset)
  let start = pos
  let header = readObjectHeader(r.data, pos, r.limits)
  if header.num != int64(at.num) or header.gen != int64(at.gen):
    raise syntaxError(
      start,
      "expected PDF object " & $at.num & " " & $at.gen & ", found " & $header.num & " " &
        $header.gen,
    )
  pos = afterTrivia(r.data, pos, r.data.len)
  if keywordAt(r.data, ObjectEnd, pos, r.data.len):
    r.noted.incl PdfNote(what: nkEmptyObject, num: at.num)
    result = toPdf()
  else:
    result = parseObject(r.data.bytes, pos, r.limits)

proc streamLength(r: var PdfReader, dict: PdfDict): Option[int64] =
  ## Returns the value of `/Length`, or none when no number can be found.
  # Only the values of the objects on the way are read and never their stream data, so
  # a stream whose length refers to a stream cannot recurse.
  var length = dict.getOrDefault("Length")
  var hops = 0
  while length.kind == pkRef:
    let entry = r.entryOf(length.refVal)
    # A chain that is too long, as a circle is, gives no number either.
    if entry.inUse and hops < r.limits.maxReferenceHops:
      inc hops
      var pos = 0
      try:
        length = r.parseValue(length.refVal, entry, pos)
      except PdfSyntaxError:
        length = toPdf()
    else:
      length = toPdf()
  if length.kind == pkInt:
    result = some(length.intVal)
  else:
    result = none(int64)

func afterLineEnd(data: string, pos: int): int =
  ## Skips one line end, which may be missing: CR LF, LF or a lone CR.
  result = pos
  if result < data.len and data[result] == '\r':
    inc result
  if result < data.len and data[result] == '\n':
    inc result

func plainStart(data: string, afterMark: int): int =
  ## Where data starts after `stream` and CR LF or LF, or -1 without such a line end.
  result = afterLineEnd(data, afterMark)
  if result == afterMark or data[result - 1] != '\n':
    result = -1

func statedData(
    data: string, start: int, length: int64, closing: string
): Option[Slice[int]] =
  ## The `length` bytes at `start`, if `closing` follows them after at most one line end.
  result = none(Slice[int])
  if length >= 0 and length <= data.len - start:
    let stop = start + int(length)
    # Only the bytes count, not what follows them: `endstreamendobj` closes as well.
    if data.continuesWith(closing, afterLineEnd(data, stop)):
      result = some(start ..< stop)

func plainData(
    data: string, afterMark: int, length: int64, closing = StreamEnd
): Option[Slice[int]] =
  ## The plain reading: `/Length` bytes after `stream` and its line end.
  result = none(Slice[int])
  let start = plainStart(data, afterMark)
  if start >= 0:
    result = statedData(data, start, length, closing)

func oddStartData(
    data: string, afterMark: int, length: int64, closing = StreamEnd
): Option[Slice[int]] =
  ## The same without the line end `plainData` needs: after blanks and a lone CR, where
  ## these are, or else directly after `stream`. `/Length` tells which it is.
  result = none(Slice[int])
  if plainStart(data, afterMark) < 0:
    var padded = afterMark
    while padded < data.len and data[padded] in {' ', '\t'}:
      inc padded
    result = statedData(data, afterLineEnd(data, padded), length, closing)
    if result.isNone:
      result = statedData(data, afterMark, length, closing)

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
  ## Finds the last complete endobj before `bound`.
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

proc nextPlace(r: var PdfReader, start: int): int =
  ## The first position from `start` on where an object or a table really starts.
  if r.places.len == 0:
    r.places = r.table.listPlaces(r.data, r.limits)
  let i = r.places.lowerBound(start)
  result =
    if i < r.places.len:
      r.places[i]
    else:
      r.data.len

proc noteLength(r: var PdfReader, num: int32, length: Option[int64]) =
  let what = if length.isSome: nkLengthWrong else: nkLengthMissing
  r.noted.incl PdfNote(what: what, num: num)

proc noteMissingEndobj(r: var PdfReader, num: int32, pos, bound: int) =
  if not keywordAt(r.data, ObjectEnd, afterTrivia(r.data, pos, bound), bound):
    r.noted.incl PdfNote(what: nkEndobjMissing, num: num)

proc cutData(
    r: var PdfReader,
    num: int32,
    afterMark: int,
    length: Option[int64],
    start, bound: int,
): Slice[int] =
  ## Data without `endstream`: what `/Length` says if `endobj` follows it, else all up to
  ## the last `endobj`, else up to `bound`.
  var stated = none(Slice[int])
  if length.isSome:
    stated = plainData(r.data, afterMark, length.get, ObjectEnd)
    if stated.isNone:
      stated = oddStartData(r.data, afterMark, length.get, ObjectEnd)
  if stated.isSome and stated.get.b < bound:
    result = stated.get
    r.noted.incl PdfNote(what: nkStreamCut, num: num)
  else:
    r.noteLength(num, length)
    r.noted.incl PdfNote(what: nkStreamCut, num: num)
    let closing = findObjectEnd(r.data, start, bound)
    if closing >= 0:
      result = start ..< beforeLineEnd(r.data, start, closing)
    else:
      result = start ..< bound
      r.noted.incl PdfNote(what: nkEndobjMissing, num: num)

proc searchData(
    r: var PdfReader, num: int32, afterMark: int, length: Option[int64]
): Slice[int] =
  ## Searches for the end of data that `/Length` does not give, up to the next place
  ## where an object or a table really starts.
  # The parts of the file between two such places do not overlap, so that the searches
  # for all streams together read the file once.
  var start = plainStart(r.data, afterMark)
  if start < 0:
    r.noted.incl PdfNote(what: nkStreamStart, num: num)
    start = afterLineEnd(r.data, afterMark)
  let bound = r.nextPlace(start)
  let mark = findStreamEnd(r.data, start, bound)
  if mark < 0:
    result = r.cutData(num, afterMark, length, start, bound)
  else:
    r.noteLength(num, length)
    r.noteMissingEndobj(num, mark + StreamEnd.len, bound)
    result = start ..< beforeLineEnd(r.data, start, mark)

proc findData(r: var PdfReader, num: int32, dict: PdfDict, afterMark: int): Slice[int] =
  ## Finds the data of a stream: where `/Length` says, then the same from an odd start,
  ## and only then by a search. The first two see nothing of the table, so that no entry
  ## can change a stream whose `/Length` is right.
  let length = r.streamLength(dict)
  var stated = none(Slice[int])
  if length.isSome:
    stated = plainData(r.data, afterMark, length.get)
    if stated.isNone:
      stated = oddStartData(r.data, afterMark, length.get)
      if stated.isSome:
        r.noted.incl PdfNote(what: nkStreamStart, num: num)
  if stated.isSome:
    result = stated.get
    let closing = afterLineEnd(r.data, result.b + 1) + StreamEnd.len
    # Capped, as the lengths of many streams can lead to one `endstream`.
    r.noteMissingEndobj(num, closing, min(r.data.len, closing + Reach))
  else:
    result = r.searchData(num, afterMark, length)

proc parseWhole(r: var PdfReader, at: PdfRef, entry: XrefEntry): ParsedObject =
  ## Reads an object up to its `endobj` and finds the data of a stream.
  var pos = 0
  result = ParsedObject(value: r.parseValue(at, entry, pos))
  let token = nextToken(r.data.bytes, pos, r.limits)
  if result.value.kind == pkDict and token.kind == tkKeyword and
      token.text.startsWith(StreamMark):
    var dict = move(result.value.dictVal)
    result.data = r.findData(at.num, dict, token.offset + StreamMark.len)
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
  ## A `/Length` that leads to `endstream` is believed. Otherwise the end of the data is
  ## searched for up to the next object or cross-reference table. Notes record any
  ## repaired length, start or missing closing marker.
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
