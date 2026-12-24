## Opens a PDF file held in memory and loads its objects one at a time.

import std/[algorithm, hashes, options, sets, strutils, tables]
import ./[lexer, limits, objects, parser, repair, streamdata, xref]

export PdfNote, PdfNoteKind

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
    scanned: bool
      ## The file was read whole in search of its objects, which is done once.
    places: seq[int] ## Where objects and tables start. Empty until a search needs it.
    kept: Table[int32, ParsedObject]
    keptBytes, keptSlots: int
    noted: OrderedSet[PdfNote] ## A set, as an object can be parsed more than once.

  PdfFound* = object ## What `lookUp` found.
    id*: PdfRef ## The last reference followed. Its number is 0 for a direct value.
    value*: PdfObject ## Never a reference. A stream is here without its data.

proc `=copy`*(dest: var PdfReader, src: PdfReader) {.error.}
proc `=dup`*(src: PdfReader): PdfReader {.error.}

proc rebuildTable(
    r: var PdfReader, data: string, error: ref PdfError, why: PdfNoteKind
) =
  ## Replaces the tables that `error` made unreadable. Raises `error` when the file has
  ## no object at all.
  r.table = rebuildXref(data, r.limits)
  if r.table.entries.len == 0:
    raise error
  r.table.notes.add PdfNote(what: why)
  r.scanned = true

proc openPdf*(data: sink string, limits = PdfLimits()): PdfReader =
  ## Opens a file from its bytes and takes ownership of them. Reads the header, the
  ## cross-reference tables and the trailers, but no object.
  ## If these cannot be read or exceed a limit, the whole file is scanned for its objects
  ## and its trailer, and `notes` says so. The last object of a number counts, and an
  ## object that an update freed is there again.
  ## Up to 1,024 bytes may precede the header. Offsets in the file count from the
  ## header, while the `offset` of a `PdfSyntaxError` counts from the start of `data`.
  ## Raises the first error, a `PdfSyntaxError` or `PdfLimitError`, when the scan finds
  ## no object, and `PdfLimitError` for an object number above `maxObjects`. Raises
  ## `PdfUnsupportedError` for a trailer `/Encrypt` entry, and for a damaged file with
  ## cross-reference streams or object streams.
  result = PdfReader(limits: limits)
  try:
    result.table = readXref(data, limits)
  except PdfSyntaxError as error:
    result.rebuildTable(data, error, nkRebuiltUnreadable)
  except PdfLimitError as error:
    result.rebuildTable(data, error, nkRebuiltTooLarge)
  result.data = data
  for note in result.table.notes:
    result.noted.incl note

func trailer*(r: PdfReader): lent PdfDict =
  ## Borrows the newest trailer. Its `/Root` refers to the document catalog. For a table
  ## that is a stream it is the stream's dictionary, with entries such as `/W`. It is empty
  ## when a damaged file has neither a trailer nor a catalog.
  r.table.trailer

func limits*(r: PdfReader): PdfLimits =
  ## Returns the limits the file was opened with.
  r.limits

func notes*(r: PdfReader): seq[PdfNote] =
  ## Lists the faults worked around so far, each once, in the order they were met.
  ## Loading an object or unpacking its data can add to the list.
  result = newSeqOfCap[PdfNote](r.noted.len)
  for note in r.noted:
    result.add note

proc addNote*(r: var PdfReader, what: PdfNoteKind, num = 0'i32) =
  ## Adds a fault worked around by a module that builds on the reader. A note that is
  ## already in the list is not added again.
  r.noted.incl PdfNote(what: what, num: num)

func refs*(r: PdfReader): seq[PdfRef] =
  ## Lists the objects in use, ascending by number. None of them is loaded, so some
  ## may turn out to be damaged. A scan that corrects the table can add to the list.
  r.table.refs

func entryOf(r: PdfReader, at: PdfRef): XrefEntry =
  ## Returns a free entry when the reference names no object.
  result = XrefEntry()
  if at.num > 0:
    let entry = r.table.entryOf(at.num)
    if entry.gen == int64(at.gen):
      result = entry

proc forgetKept(r: var PdfReader) =
  r.kept = default(Table[int32, ParsedObject])
  r.keptBytes = 0
  r.keptSlots = 0

proc correctTable(r: var PdfReader) =
  ## Corrects the table by a scan of the file, unless that was done before.
  if not r.scanned:
    r.scanned = true
    if r.table.correct(r.data, r.limits):
      r.noted.incl PdfNote(what: nkRebuiltMisplaced)
      # A stream may have been read without the object that holds its length.
      r.forgetKept()
      r.places.setLen(0)

proc readHeader(r: PdfReader, at: PdfRef, entry: XrefEntry): int =
  ## Returns the position after the header of an object, which must be the one asked for.
  let start = filePosition(r.data, r.table.base, entry.offset)
  result = start
  let header = readObjectHeader(r.data, result, r.limits)
  if header.num != int64(at.num) or header.gen != int64(at.gen):
    raise syntaxError(
      start,
      "expected PDF object " & $at.num & " " & $at.gen & ", found " & $header.num & " " &
        $header.gen,
    )

proc findBody(r: var PdfReader, at: PdfRef): int =
  ## Returns the position after the header of an object in use. If its entry leads
  ## elsewhere, the scan has to say where the object is.
  try:
    result = r.readHeader(at, r.entryOf(at))
  except PdfSyntaxError, PdfLimitError:
    r.correctTable()
    # An entry that the scan could not correct raises its error again.
    result = r.readHeader(at, r.entryOf(at))

proc parseValue(r: var PdfReader, at: PdfRef, pos: var int): PdfObject =
  ## Reads an object in use without the data of a stream, and leaves `pos` after its
  ## value.
  # An object in an object stream has no bytes of its own in the file. Whoever asks for
  # one, `streamLength` included, comes through here, so this is the place to unpack it.
  if r.entryOf(at).holder > 0:
    refuse("object stream")
  pos = r.findBody(at)
  pos = afterTrivia(r.data, pos, r.data.len)
  if keywordAt(r.data, ObjectEnd, pos, r.data.len):
    r.noted.incl PdfNote(what: nkEmptyObject, num: at.num)
    result = toPdf()
  else:
    var nulInName = false
    result = parseObject(r.data.bytes, pos, r.limits, nulInName)
    if nulInName:
      r.noted.incl PdfNote(what: nkNulInName, num: at.num)

proc streamLength(r: var PdfReader, dict: PdfDict): Option[int64] =
  ## Returns the value of `/Length`, or none when no number can be found.
  # Only the values of the objects on the way are read and never their stream data, so
  # a stream whose length refers to a stream cannot recurse.
  var length = dict.getOrDefault("Length")
  var hops = 0
  while length.kind == pkRef:
    # A chain that is too long, as a circle is, gives no number either.
    if r.entryOf(length.refVal).inUse and hops < r.limits.maxReferenceHops:
      inc hops
      var pos = 0
      try:
        length = r.parseValue(length.refVal, pos)
      except PdfSyntaxError:
        length = toPdf()
    else:
      length = toPdf()
  if length.kind == pkInt:
    result = some(length.intVal)
  else:
    result = none(int64)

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

proc parseWhole(r: var PdfReader, at: PdfRef): ParsedObject =
  ## Reads an object up to its `endobj` and finds the data of a stream.
  var pos = 0
  result = ParsedObject(value: r.parseValue(at, pos))
  let token = nextToken(r.data.bytes, pos, r.limits)
  if result.value.kind == pkDict and token.kind == tkKeyword and
      token.text.startsWith(StreamMark):
    var dict = move(result.value.dictVal)
    result.data = r.findData(at.num, dict, token.offset + StreamMark.len)
    dict.del("Length")
    result.value = toPdf(dict, "")
  elif not token.isKeyword(ObjectEnd):
    r.noted.incl PdfNote(what: nkEndobjMissing, num: at.num)

func memoryBytes*(o: PdfObject): int {.raises: [].}

func memoryBytes(dict: PdfDict): int =
  result = 0
  for key, value in dict:
    result += sizeof(string) + key.len + memoryBytes(value)

func memoryBytes*(o: PdfObject): int =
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
      r.forgetKept()
      slots = InitialCacheSlots
    if r.keptSlots == 0:
      r.kept = initTable[int32, ParsedObject](0)
    r.kept[num] = parsed
    r.keptBytes += payload + (slots - r.keptSlots) * CacheSlotBytes
    r.keptSlots = slots

proc withData(r: var PdfReader, parsed: sink ParsedObject): PdfObject =
  ## Gives a stream its data, which stays in the file until a caller asks for it.
  # Stored data leaves the file here and nowhere else, so decryption belongs here. A
  # cross-reference stream is never encrypted: `readXref` reads it on its own, and one
  # that is loaded by its number has to come back as it is.
  let span = parsed.data
  result = parsed.value
  if result.kind == pkStream:
    result.streamData = r.data.substr(span.a, span.b)

proc fetch(r: var PdfReader, at: PdfRef): ParsedObject =
  ## Returns an object without the data of a stream, or null when it is not in use.
  ## Every object asked for by its reference is read here, so that a wrong entry has the
  ## file scanned whoever asks.
  if not r.entryOf(at).inUse:
    result = ParsedObject()
  elif at.num in r.kept:
    result = r.kept.getOrDefault(at.num)
  else:
    result = r.parseWhole(at)
    r.keep(at.num, result)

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
  ## The first entry that leads to no object, or to another one, has the whole file
  ## scanned for its objects, once. The entries that are wrong then lead to the last
  ## object of their number, and `notes` says so. An object that was null because its
  ## table starts at a wrong number can be loaded from then on.
  ## Raises `PdfSyntaxError` when the scan does not find the object either, or would
  ## refuse the file, or when the object is damaged, and `PdfLimitError` when it exceeds
  ## a limit. Raises `PdfUnsupportedError` for an object inside an object stream, and for
  ## a stream whose `/Length` is one.
  r.withData(r.fetch(at))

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

proc lookUp*(r: var PdfReader, value: sink PdfObject): PdfFound =
  ## Follows `value` while it is a reference, and leaves the data of a stream in the
  ## file. A damaged object, or a circle of references, counts as null and is noted.
  ## Raises `PdfLimitError` when an object exceeds a limit, and after
  ## `maxReferenceHops` references that form no circle. Raises `PdfUnsupportedError` for
  ## an object inside an object stream.
  result = PdfFound(value: value)
  var followed: seq[PdfRef] = @[]
  while result.value.kind == pkRef:
    result.id = result.value.refVal
    if result.id in followed:
      r.addNote(nkObjectUnreadable, result.id.num)
      result.value = toPdf()
    elif followed.len >= r.limits.maxReferenceHops:
      raise limitError("maxReferenceHops")
    else:
      followed.add result.id
      try:
        result.value = r.fetch(result.id).value
      except PdfSyntaxError:
        r.addNote(nkObjectUnreadable, result.id.num)
        result.value = toPdf()
