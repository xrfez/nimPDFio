## Opens a PDF file held in memory and loads its objects one at a time.

include ./buildmode

import std/[algorithm, hashes, options, sets, strutils, tables]
import ./[fileend, lexer, limits, objects, parser, repair, streamdata, xref]
import ./read/[objectstream, protection, unpack]
import ./paint/spacecache

export fileend, PdfNote, PdfNoteKind

type
  ParsedObject = object
    value: PdfObject ## A stream is here without its data.
    data: Slice[int] ## Where the data of a stream lies in the file.
    isClear: bool ## A protected file never encrypts it.
    error: ref Refusal
      ## Why the object could not be read: every call raises a new error from it. Kept, as
      ## reading a damaged object again takes as long as the first time.

  Container = ref object ## An object stream that was opened.
    objects: ObjectStream ## Holds no object when the stream cannot be read.
    error: ref Refusal
      ## A limit or an unsupported filter: each object in the stream raises a new error
      ## from it. Kept, as meeting a limit again can take as long as unpacking the stream.

  PdfReader* = object
    ## An open file that owns its bytes and cache. Construct with `openPdf`.
    ## A reader can be moved or borrowed by a proc. It cannot be copied.
    data: string
    limits: PdfLimits
    table: XrefTable
    scanned: bool
      ## The file was read whole in search of its objects, which is done once.
    rebuilt: bool ## The table was made or corrected by that search.
    places: seq[int] ## Where objects and tables start. Empty until a search needs it.
    kept: Table[int32, ParsedObject]
    keptBytes, keptSlots: int
    containers: Table[int32, Container]
    containerBytes, unpackedBytes: int
      ## Cached streams count against `maxCachedBytes`. `unpackedBytes` is every unpack.
    lastOpened: Container
      ## The object stream unpacked last, also when the cache has no room for it, so that
      ## its objects, read one behind the other, unpack it once.
    lastOpenedNum: int32
    isOpening: bool
      ## An object stream, or the protection of the file, is being opened. See `entryOf`.
    protection: Option[Protection] ## None in a file without /Encrypt.
    spaces: SpaceCache
      ## Colour spaces a reference leads to. Shares `maxCachedBytes` with the rest.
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
  r.rebuilt = true

proc unlock(r: var PdfReader, password: string) {.gcsafe, raises: [PdfError].}

proc openPdf*(data: sink string, limits = PdfLimits(), password = ""): PdfReader =
  ## Opens a file from its bytes and takes ownership of them. Reads the header, the
  ## cross-reference tables and the trailers, but no object, except those that the
  ## `/Encrypt` and `/ID` of a protected file refer to.
  ##
  ## A protected file opens with its user's or its owner's `password`, in UTF-8, and
  ## what is loaded from it is clear. These stay as stored, as a protected file never
  ## encrypts them: the `/Encrypt` dictionary and `/ID`, a cross-reference stream, the
  ## `/Contents` of a signature, and what the file says is clear, such as its metadata or
  ## a stream with the `Crypt` filter `Identity`. The empty password is tried as well;
  ## when only that one fits, `notes` says so. What the owner allows is not enforced.
  ##
  ## An `/Encrypt` that leads to a value which is no dictionary, or to no object, is noted,
  ## and the file is read as unprotected. Before an object counts as free or absent there,
  ## the file is scanned as `load` does for a wrong entry. An object of another generation
  ## than the reference says is read, and noted when it is the dictionary that protects the
  ## file. An update that added `/Encrypt` is noted: a table without it stands before the
  ## table whose `/Prev` names it. The two tables of a linearized file are no such update,
  ## as the named one stands behind.
  ##
  ## If these cannot be read or exceed a limit, the whole file is scanned for its objects
  ## and its trailer, and `notes` says so. The last object of a number counts, and an
  ## object that an update freed is there again. A protected file opens like any other
  ## when that trailer leads to its `/Encrypt` dictionary.
  ## Up to 1,024 bytes may precede the header. Offsets in the file count from the
  ## header, while the `offset` of a `PdfSyntaxError` counts from the start of `data`.
  ## Raises the first error, a `PdfSyntaxError` or `PdfLimitError`, when the scan finds
  ## no object, and `PdfLimitError` for an object number above `maxObjects`. Raises
  ## `PdfUnsupportedError` for a damaged file that has cross-reference streams or object
  ## streams, or whose trailer does not lead to the `/Encrypt` that something else tells of.
  ##
  ## For a protected file, raises `PdfPasswordError` when neither password fits,
  ## `PdfUnsupportedError` for a protection that is not known, whose `feature` names it, and
  ## for an `/Encrypt` that only an older trailer has, `PdfSyntaxError` for one that is too
  ## damaged to try a password or that leads to an object which cannot be read, and
  ## `PdfLimitError` for more than `maxFilters` crypt filters.
  result = PdfReader(limits: limits, spaces: initSpaceCache())
  # The scan comes after the `except` branches: Nim 2.4.2 never frees the error that a
  # branch handles when a routine called there raises.
  var failure: ref PdfError = nil
  var why = nkRebuiltUnreadable
  try:
    result.table = readXref(data, limits)
  except PdfSyntaxError as error:
    failure = error
  except PdfLimitError as error:
    failure = error
    why = nkRebuiltTooLarge
  if not failure.isNil:
    result.rebuildTable(data, failure, why)
  result.data = data
  for note in result.table.notes:
    result.noted.incl note
  result.unlock(password)

func trailer*(r: PdfReader): lent PdfDict =
  ## Borrows the newest trailer. Its `/Root` refers to the document catalog. For a table
  ## that is a stream it is the stream's dictionary, with entries such as `/W`. It is empty
  ## when a damaged file has neither a trailer nor a catalog.
  result = r.table.trailer

func bytes*(r: PdfReader): lent string =
  ## Borrows the whole file as it was given to `openPdf`. The strings and streams of a
  ## protected file are encrypted there.
  result = r.data

func limits*(r: PdfReader): PdfLimits =
  ## Returns the limits the file was opened with.
  r.limits

func notes*(r: PdfReader): seq[PdfNote] =
  ## Lists the faults worked around so far, each once, in the order they were met.
  ## Loading an object or unpacking its data can add to the list.
  result = newSeqOfCap[PdfNote](r.noted.len)
  for note in r.noted:
    result.add note

func isProtected*(r: PdfReader): bool =
  ## Whether the file is encrypted, so that `load` decrypts what it returns.
  r.protection.isSome

func holderOf*(r: PdfReader, num: int32): int32 =
  ## The object stream that holds object `num`, or 0 when it stands in the file.
  r.table.entryOf(num).holder

proc addNote*(r: var PdfReader, what: PdfNoteKind, num = 0'i32) =
  ## Adds a fault worked around by a module that builds on the reader. A note that is
  ## already in the list is not added again.
  r.noted.incl PdfNote(what: what, num: num)

func refs*(r: PdfReader): seq[PdfRef] =
  ## Lists the objects in use, ascending by number. None of them is loaded, so some
  ## may turn out to be damaged. A scan that corrects the table can add to the list.
  r.table.refs

func reachablePlaces(r: PdfReader): seq[PdfObjectPlace] =
  ## Lists the objects in use, without those whose entry leads elsewhere even after the
  ## scan: `load` cannot reach them either.
  result = @[]
  for at in r.table.refs:
    let entry = r.table.entryOf(at.num)
    if entry.holder > 0:
      result.add PdfObjectPlace(id: at, holder: entry.holder, index: entry.offset)
    else:
      # An entry may lead to white space or a comment before the object.
      let there = objectAt(r.data, r.table.base, entry.offset, r.limits)
      if there.num == int64(at.num) and there.gen == int64(at.gen):
        result.add PdfObjectPlace(id: at, offset: there.start - r.table.base)

func fileEnd*(r: PdfReader): PdfFileEnd =
  ## Tells what an update behind this file has to go on from.
  ## A wrong entry is found only when an object is loaded through it, as `load` says. So
  ## `rebuilt`, `places` and `highestNum` can change with a call of `load`.
  ## Copies the trailer. For a file whose tables were rebuilt it also reads the header of
  ## every object, and leaves out of `places` those that `load` does not find.
  result = PdfFileEnd(
    kind: r.table.kind,
    length: r.data.len,
    base: r.table.base,
    tablePosition: r.table.start,
    highestNum: r.table.highestNum,
    trailer: r.table.trailer,
    rebuilt: r.rebuilt,
  )
  if r.rebuilt:
    result.places = r.reachablePlaces

func entryOf(r: PdfReader, at: PdfRef): XrefEntry =
  ## Returns a free entry when the reference names no object.
  # Opening an object stream can ask for its /Length, /N or /Filter. These cannot lie in an
  # object stream themselves, whichever it is: a circle of them would never end, and what
  # an object gives would depend on where the circle was entered. Nor can what /Encrypt
  # refers to, as it takes the key to read an object stream.
  result = XrefEntry()
  if at.num > 0:
    let entry = r.table.entryOf(at.num)
    if entry.gen == int64(at.gen) and not (r.isOpening and entry.holder > 0):
      result = entry

proc forgetKept(r: var PdfReader) =
  r.kept = default(Table[int32, ParsedObject])
  r.keptBytes = 0
  r.keptSlots = 0

proc forgetContainers(r: var PdfReader) =
  r.containers = default(Table[int32, Container])
  r.containerBytes = 0
  r.lastOpened = nil
  r.lastOpenedNum = 0

proc correctTable(r: var PdfReader) =
  ## Corrects the table by a scan of the file, unless that was done before.
  if not r.scanned:
    r.scanned = true
    if r.table.correct(r.data, r.limits):
      r.rebuilt = true
      r.noted.incl PdfNote(what: nkRebuiltMisplaced)
      # A stream may have been read without the object that holds its length.
      r.forgetKept()
      r.forgetContainers()
      r.spaces.forget()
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
  var isMisplaced = false
  try:
    result = r.readHeader(at, r.entryOf(at))
  except PdfSyntaxError, PdfLimitError:
    isMisplaced = true
  if isMisplaced:
    # Not in the branch above, where a second error would keep the first in memory.
    r.correctTable()
    # An entry that the scan could not correct raises its error again.
    result = r.readHeader(at, r.entryOf(at))

proc parseValue(r: var PdfReader, num: int32, pos: var int): PdfObject =
  ## Reads object `num` from `pos`, the position after its header, without the data of a
  ## stream, and leaves `pos` after its value.
  pos = afterTrivia(r.data, pos, r.data.len)
  if keywordAt(r.data, ObjectEnd, pos, r.data.len):
    r.noted.incl PdfNote(what: nkEmptyObject, num: num)
    result = toPdf()
  else:
    var nulInName = false
    result = parseObject(r.data.bytes, pos, r.limits, nulInName)
    if nulInName:
      r.noted.incl PdfNote(what: nkNulInName, num: num)

proc parsePacked(r: var PdfReader, at: PdfRef): PdfObject {.gcsafe, raises: [PdfError].}

proc streamLength(r: var PdfReader, dict: PdfDict): Option[int64] =
  ## Returns the value of `/Length`, or none when no number can be found.
  # Only the values of the objects on the way are read and never their stream data, so
  # a stream whose length refers to a stream cannot recurse. An object stream that has to
  # be opened for one can, but only once: `entryOf` hides what lies in the next.
  var length = dict.getOrDefault("Length")
  var hops = 0
  while length.kind == pkRef:
    # A chain that is too long, as a circle is, gives no number either.
    let entry = r.entryOf(length.refVal)
    if entry.inUse and hops < r.limits.maxReferenceHops:
      inc hops
      var pos = 0
      try:
        length =
          if entry.holder > 0:
            r.parsePacked(length.refVal)
          else:
            pos = r.findBody(length.refVal)
            r.parseValue(length.refVal.num, pos)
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

func isTable(r: PdfReader, num: int32, stream: PdfDict): bool =
  ## Whether object `num` is a cross-reference stream, also one whose /Type is wrong.
  result = stream.hasType("XRef")
  if not result and "W" in stream:
    let start =
      objectAt(r.data, r.table.base, r.table.entryOf(num).offset, r.limits).start
    for place in r.table.tables:
      if afterTrivia(r.data, place, r.data.len) == start:
        result = true

proc decryptStrings(r: var PdfReader, at: PdfRef, parsed: var ParsedObject) =
  ## Makes the strings of an object clear that lies in a protected file by itself. Those of
  ## an object in an object stream are clear once that stream is.
  parsed.isClear =
    r.protection.get.isClear(at.num) or
    (parsed.value.kind == pkStream and r.isTable(at.num, parsed.value.streamDict))
  if not parsed.isClear:
    var faults: CryptFaults = {}
    r.protection.get.decryptStrings(at, parsed.value, faults)
    for what in faults:
      r.addNote(what, at.num)

proc parseWhole(r: var PdfReader, at: PdfRef, body: int): ParsedObject =
  ## Reads an object from `body`, the position after its header, up to its `endobj` and
  ## finds the data of a stream. Its strings are clear, its data is not.
  var pos = body
  result = ParsedObject(value: r.parseValue(at.num, pos))
  let token = nextToken(r.data.bytes, pos, r.limits)
  if result.value.kind == pkDict and token.kind == tkKeyword and
      token.text.startsWith(StreamMark):
    var dict = move(result.value.dictVal)
    result.data = r.findData(at.num, dict, token.offset + StreamMark.len)
    dict.del("Length")
    result.value = toPdf(dict, "")
  elif not token.isKeyword(ObjectEnd):
    r.noted.incl PdfNote(what: nkEndobjMissing, num: at.num)
  if r.isProtected:
    r.decryptStrings(at, result)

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
  KeptErrorBytes = 1024 ## What a kept error counts for: more than its words take.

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
  let cap = r.limits.maxCachedBytes - r.containerBytes
  var payload = memoryBytes(parsed.value) - sizeof(PdfObject)
  if not parsed.error.isNil:
    payload += KeptErrorBytes
  let minimum = InitialCacheSlots * CacheSlotBytes
  if cap >= minimum and payload <= cap - minimum:
    var slots = r.slotsAfterInsert()
    let keptPayloads = r.keptBytes - r.keptSlots * CacheSlotBytes
    if keptPayloads > cap - r.spaces.bytes - payload - slots * CacheSlotBytes:
      # Starting over is cheap and favours the objects in use now.
      r.forgetKept()
      r.spaces.dropOldest(cap - payload - minimum)
      slots = InitialCacheSlots
    if r.keptSlots == 0:
      r.kept = initTable[int32, ParsedObject](0)
    r.kept[num] = parsed
    r.keptBytes += payload + (slots - r.keptSlots) * CacheSlotBytes
    r.keptSlots = slots

func spaces*(r: PdfReader): lent SpaceCache =
  ## Borrows the colour spaces a reference leads to. `keepSpace` adds to them.
  r.spaces

proc keepSpace*(r: var PdfReader, id: PdfRef, kept: sink KeptSpace) =
  ## Keeps what reading a colour space gave, for a reference that has nothing yet. To stay
  ## within `maxCachedBytes`, the parsed objects go first, as they are cheap to read again,
  ## then the oldest spaces. One that cannot sit beside the object streams, or is too large
  ## by itself, is not kept. Object streams are not dropped.
  let
    room = r.limits.maxCachedBytes - r.containerBytes
    bytes = cost(kept)
  if bytes <= room:
    if r.keptBytes + r.spaces.bytes > room - bytes:
      r.forgetKept()
      r.spaces.dropOldest(room - bytes)
    r.spaces.add(id, kept)

proc kept(
    error: ref PdfSyntaxError | ref PdfLimitError | ref PdfUnsupportedError
): ref Refusal =
  ## Keeps what later calls need to raise an error like this one. On the heap, so that an
  ## object that could be read pays one nil for it.
  result = new(Refusal)
  result[] = refusal(error)

proc fetch(r: var PdfReader, at: PdfRef): ParsedObject =
  ## Returns an object without the data of a stream, or null when it is not in use.
  ## Every object asked for by its reference is read here, so that a wrong entry has the
  ## file scanned whoever asks, and an object that cannot be read is read once: what its
  ## error said is kept in its place and raised as a new error for every call, whichever
  ## reference leads to it.
  let entry = r.entryOf(at)
  if not entry.inUse:
    result = ParsedObject()
  elif r.isOpening:
    # Nothing is kept of what is read now, as `entryOf` hides some objects from it.
    result = r.parseWhole(at, r.findBody(at))
  elif at.num in r.kept:
    result = r.kept.getOrDefault(at.num)
  else:
    try:
      if entry.holder > 0:
        result = ParsedObject(value: r.parsePacked(at))
      else:
        result = r.parseWhole(at, r.findBody(at))
    except PdfSyntaxError as error:
      result = ParsedObject(error: kept(error))
    except PdfLimitError as error:
      result = ParsedObject(error: kept(error))
    except PdfUnsupportedError as error:
      result = ParsedObject(error: kept(error))
    r.keep(at.num, result)
  if not result.error.isNil:
    raiseRefusal(result.error[])

proc follow(r: var PdfReader, value: sink PdfObject, limitsRaise: bool): PdfFound =
  ## Follows `value` while it is a reference: what `lookUp` and `peek` share. An object
  ## beyond a limit, or more references than `maxReferenceHops`, raises `PdfLimitError`
  ## when `limitsRaise`, and else counts as null and is noted like a damaged object.
  result = PdfFound(value: value)
  var followed: seq[PdfRef] = @[]
  while result.value.kind == pkRef:
    result.id = result.value.refVal
    if result.id in followed:
      r.addNote(nkObjectUnreadable, result.id.num)
      result.value = toPdf()
    elif followed.len >= r.limits.maxReferenceHops:
      if limitsRaise:
        raise limitError("maxReferenceHops")
      # No object of the chain is at fault, so the note names where it was entered.
      result = PdfFound(id: followed[0])
      r.addNote(nkObjectUnreadable, result.id.num)
    else:
      followed.add result.id
      try:
        result.value = r.fetch(result.id).value
      except PdfSyntaxError:
        r.addNote(nkObjectUnreadable, result.id.num)
        result.value = toPdf()
      except PdfLimitError:
        if limitsRaise:
          raise
        r.addNote(nkObjectUnreadable, result.id.num)
        result.value = toPdf()

proc lookUp*(r: var PdfReader, value: sink PdfObject): PdfFound =
  ## Follows `value` while it is a reference, and leaves the data of a stream in the
  ## file. A damaged object, or a circle of references, counts as null and is noted.
  ## Raises `PdfLimitError` when an object exceeds a limit, and after
  ## `maxReferenceHops` references that form no circle. Raises `PdfUnsupportedError` for
  ## an object whose object stream has a filter that `decoded` refuses.
  r.follow(value, limitsRaise = true)

proc peek*(r: var PdfReader, value: sink PdfObject): PdfFound =
  ## Follows `value` like `lookUp`, for a value that the rest of the file can do
  ## without: an object that exceeds a limit counts as null too and is noted, and so do
  ## more references than `maxReferenceHops`, noted at the first of them. Raises
  ## `PdfUnsupportedError` like `lookUp`.
  r.follow(value, limitsRaise = false)

proc withData(r: var PdfReader, at: PdfRef, parsed: sink ParsedObject): PdfObject =
  ## Gives the stream `at` its data, which stays in the file until a caller asks for it.
  # Stored data leaves the file here and nowhere else, so it is decrypted here.
  let
    span = parsed.data
    isEncrypted = r.isProtected and not parsed.isClear
  result = parsed.value
  if result.kind == pkStream:
    result.streamData = r.data.substr(span.a, span.b)
    if isEncrypted:
      let entries = r.cryptEntries(result.streamDict)
      var faults: CryptFaults = {}
      result.streamData =
        r.protection.get.decryptData(at, entries, move(result.streamData), faults)
      for what in faults:
        r.addNote(what, at.num)

proc load*(r: var PdfReader, at: PdfRef): PdfObject =
  ## Returns the object that `at` refers to, or null when the object is free or absent
  ## or has another generation. An empty object returns null and adds a note.
  ## An object that is itself a reference comes back as one, which `resolve` follows.
  ## A stream comes back with its data as stored, still encoded, and without its
  ## `/Length`: the length of `streamData` says it, even where the file's was wrong.
  ## In a protected file, strings and data are decrypted, and a note names an object where
  ## they are cut or damaged. The `/Encrypt` dictionary, `/ID`, cross-reference streams and
  ## the `/Contents` of a dictionary with a `/ByteRange`, a signature, come as they stand.
  ## A `/Length` that leads to `endstream` is believed. Otherwise the end of the data is
  ## searched for up to the next object or cross-reference table. Notes record any
  ## repaired length, start or missing closing marker.
  ## Parsed objects and their cache slots are kept up to about `maxCachedBytes`, which
  ## they share with unpacked object streams and the colour spaces of `keepSpace`.
  ## A cached stream holds the position of its data.
  ## The first entry that leads to no object, or to another one, has the whole file
  ## scanned for its objects, once. The entries that are wrong then lead to the last
  ## object of their number, and `notes` says so. An object that was null because its
  ## table starts at a wrong number can be loaded from then on.
  ## Raises `PdfSyntaxError` when the scan does not find the object either, or would
  ## refuse the file, or when the object is damaged, and `PdfLimitError` when it exceeds
  ## a limit. Such an object is read once: the kind, the words and the `offset`, `limit`
  ## or `feature` of its error are kept like a parsed object, and every call raises an
  ## error of its own with them, which the caller may hold or change.
  ## An object that lies in an object stream is null instead, and noted, when it cannot be
  ## read there. The object stream is unpacked at the first call for one of its objects and
  ## kept up to `maxCachedBytes`, ahead of the parsed objects and of colour spaces kept by
  ## reference. Raises `PdfLimitError`
  ## when it takes more than `maxDecodedStreamBytes` or lists more than
  ## `maxObjectStreamObjects` objects, and `PdfUnsupportedError`, whose `feature` names it,
  ## for a filter that `decoded` refuses. Raises that also when the crypt filter of a stream
  ## has an unknown method.
  r.withData(at, r.fetch(at))

proc streamPlace*(r: var PdfReader, at: PdfRef): Slice[int] =
  ## Returns where the data of the stream `at` lies in `bytes`, still encoded: the same
  ## bytes that `load` gives as `streamData`, but in a protected file still encrypted. The
  ## slice is empty for a stream without data, for an object of another kind, and for one
  ## that is free or absent. An object that is itself a reference is not followed.
  ## Adds the notes and raises the errors of `load`, but copies no data.
  let parsed = r.fetch(at)
  result = 0 .. -1
  if parsed.value.kind == pkStream:
    result = parsed.data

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

func headerOf(r: PdfReader, num: int32): PdfRef =
  ## Returns what stands in the header that the entry of object `num` leads to. The number
  ## is 0 when the object is free or absent, or when no header of that number stands there.
  result = PdfRef()
  let entry = r.table.entryOf(num)
  if entry.isPlaced:
    let there = objectAt(r.data, r.table.base, entry.offset, r.limits)
    if there.num == int64(num) and there.gen <= int64(high(uint16)):
      result = PdfRef(num: num, gen: uint16(there.gen))

proc readAnyGeneration(
    r: var PdfReader, at: PdfRef, isOther: var bool
): PdfObject {.raises: [PdfError].} =
  ## Reads what /Encrypt refers to by its number, and sets `isOther` when the reference, the
  ## entry and the header differ in their generation. The object counts as free or absent, and
  ## so as null, only when it still is after the table was corrected. Raises
  ## `PdfSyntaxError` for one that cannot be read, and for one in an object stream, which
  ## takes the key to read.
  if r.table.entryOf(at.num).holder > 0:
    raise newException(
      PdfSyntaxError, "damaged PDF encryption: /Encrypt lies in an object stream"
    )
  var there = r.headerOf(at.num)
  if there.num == 0 or (there != at and int64(there.gen) != r.table.entryOf(at.num).gen):
    # The entry is wrong, or a table that is numbered wrongly lacks the object.
    r.correctTable()
    there = r.headerOf(at.num)
  let entry = r.table.entryOf(at.num)
  if entry.inUse:
    # Without a header of that number, `readHeader` raises for the reference as written.
    let id = if there.num > 0: there else: at
    result = r.parseWhole(id, r.readHeader(id, entry)).value
    if id != at or entry.gen != int64(at.gen):
      isOther = true
  else:
    result = toPdf()

proc unlock(r: var PdfReader, password: string) =
  ## Opens the protection of a file whose newest trailer has /Encrypt. A null counts as none,
  ## and so does any other value that is read and is no dictionary, which is noted.
  let encrypt = r.table.trailer.getOrDefault("Encrypt")
  if encrypt.kind != pkNull:
    # Nothing is kept of what is read before the key is known.
    r.isOpening = true
    r.protection =
      r.openProtection(encrypt, r.table.trailer.getOrDefault("ID"), password)
    r.isOpening = false

proc fill(r: var PdfReader, container: Container, num: int32) =
  ## Unpacks the object stream `num` into `container`, which stays empty when the stream
  ## cannot be read. What was worked around, or that, is noted.
  let entry = r.table.entryOf(num)
  var isOpen = false
  if entry.isPlaced and entry.gen <= int64(high(uint16)):
    try:
      let at = PdfRef(num: num, gen: uint16(entry.gen))
      let stream = r.withData(at, r.parseWhole(at, r.findBody(at)))
      if stream.kind == pkStream:
        var faults: Faults = {}
        var data = r.unpackStream(stream, keepImage = false, faults).data
        r.unpackedBytes += data.len
        for what in faults:
          r.addNote(what, num)
        let first = wholeNumber(r.lookUp(stream.streamDict.getOrDefault("First")).value)
        if first.isSome and first.get in 0'i64 .. int64(data.len):
          isOpen = true
          container.objects = initObjectStream(move(data), int(first.get), r.limits)
          let count = wholeNumber(r.lookUp(stream.streamDict.getOrDefault("N")).value)
          if count != some(int64(container.objects.count)):
            r.addNote(nkPackedCount, num)
    except PdfSyntaxError:
      discard
  if not isOpen:
    r.addNote(nkObjectUnreadable, num)

proc keep(r: var PdfReader, num: int32, container: Container) =
  ## Keeps an object stream if `maxCachedBytes` allows. The objects kept so far make room
  ## first, as reading one again costs less, then the oldest colour spaces, and then the
  ## other object streams.
  const Overhead = 256 ## About what the table and the allocator take for one.
  let cap = r.limits.maxCachedBytes
  let size = container.objects.memoryBytes + Overhead
  if size <= cap:
    if size > cap - r.containerBytes - r.keptBytes - r.spaces.bytes:
      r.forgetKept()
    if size > cap - r.containerBytes - r.spaces.bytes:
      r.spaces.dropOldest(cap - r.containerBytes - size)
    if size > cap - r.containerBytes:
      r.forgetContainers()
    r.containers[num] = container
    r.containerBytes += size

proc containerOf(r: var PdfReader, num: int32): Container =
  ## Returns the object stream `num`, opened at the first call for all of its objects.
  if r.lastOpenedNum == num and not r.lastOpened.isNil:
    if not r.lastOpened.error.isNil:
      raiseRefusal(r.lastOpened.error[])
    return r.lastOpened
  result = r.containers.getOrDefault(num)
  if result.isNil:
    result = Container()
    r.isOpening = true
    try:
      r.fill(result, num)
    except PdfLimitError as error:
      result.error = kept(error)
    except PdfUnsupportedError as error:
      result.error = kept(error)
    finally:
      r.isOpening = false
    r.keep(num, result)
  r.lastOpened = result
  r.lastOpenedNum = num
  if not result.error.isNil:
    raiseRefusal(result.error[])

proc parsePacked(r: var PdfReader, at: PdfRef): PdfObject =
  ## Reads an object in use that lies in an object stream. One that cannot be read there
  ## is null and noted.
  let entry = r.entryOf(at)
  let container = r.containerOf(entry.holder)
  var packed = container.objects.read(at.num, entry.offset, r.limits)
  for what in packed.faults:
    r.addNote(what, at.num)
  result = move(packed.value)
