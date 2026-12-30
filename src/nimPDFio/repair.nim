## Rebuilds the table of a damaged PDF file from the objects themselves, or finds a sound one.

import std/[algorithm, options, sequtils, sets, strutils, tables]
import ./[limits, objects, parser, streamdata, xref]
import ./read/soundtable

const
  TableMark = "xref"
  TrailerMark = "trailer"
  HeaderEnd = "obj"
  Digits = {'0' .. '9'}
  LineEnds = {'\r', '\n'}
  RepeatedReads = 4
    ## How many times the file's own length may be read again in search of the end of
    ## strings that are not closed. It keeps the time in step with the file.

type
  FoundObject = object
    num: int32
    gen: uint16
    start: int ## Where its header starts.
    isCatalog: bool
    isLock: bool ## It is an encryption dictionary.
    isCut: bool ## The file ends before the object does.

  FoundTrailer = object ## The dictionary behind `trailer`, or that of a stream table.
    dict: Slice[int] ## Where the dictionary may stand.
    table: TableMark
    root: PdfRef ## The number is 0 without a `/Root` that is a reference.
    isLocked: bool ## It names an `/Encrypt`.
    lock: PdfRef ## What its `/Encrypt` refers to. The number is 0 for any other value.

  SearchedStream = object
    ## A stream whose `/Length` refers to an object that did not give its end.
    afterMark: int
    lengthNum: int32
    stop: int ## Where the search ended the stream.

  NextPlace = object ## The next place of something, kept until the scan has passed it.
    first, at: int = -1

  Outcome = enum
    whole ## The value was read.
    faulty ## It breaks the syntax or a limit.
    unfinished ## It was still open where the bytes given for it end.

  Scanner = object
    limits: PdfLimits
    pos: int
    stringsEnd: int
      ## Before this position `(` starts a string: the parser has read these bytes as
      ## a part of a damaged object or trailer. Elsewhere it is stray text.
    spare: int ## Bytes that may still be read again.
    nextEndobj, nextEndstream: NextPlace
    numbers: Table[int32, int64] ## The objects that are integers, for `/Length`.
    objects: seq[FoundObject]
    trailers: seq[FoundTrailer]
    tables: seq[int]
    searched: seq[SearchedStream]
    hasXrefStream, hasObjectStream: bool
    hasLock: bool ## An encryption dictionary, or the start of one, stands in the file.

when defined(countScannedBytes):
  var scannedBytes* = 0
    ## How many bytes the searches and the parser went over, for the tests of growth.

template countScanned(bytes: int) =
  when defined(countScannedBytes):
    {.cast(noSideEffect).}:
      scannedBytes += bytes

template place(next: var NextPlace, start: int, search: untyped): int =
  ## Runs `search` only when the place found last does not answer for `start`.
  if start < next.first or start > next.at:
    next.at = search
    next.first = start
  next.at

func findKeyword(data, word: string, start: int): int =
  ## Finds a whole keyword, or returns `data.len`.
  result = data.find(word, start)
  while result >= 0 and not keywordAt(data, word, result, data.len):
    result = data.find(word, result + word.len)
  if result < 0:
    result = data.len
  countScanned(result - start)

func endobjAfter(s: var Scanner, data: string, start: int): int =
  ## The position of the next `endobj`, or the end of the file.
  s.nextEndobj.place(start, findKeyword(data, ObjectEnd, start))

func stringEnd(data: string, start, bound: int): int =
  ## The position after the string that starts at `start`, or -1 if it is not closed.
  result = -1
  var pos = start
  var depth = 0
  while result < 0 and pos < bound:
    case data[pos]
    of '\\':
      inc pos
    of '(':
      inc depth
    of ')':
      dec depth
      if depth == 0:
        result = pos + 1
    else:
      discard
    inc pos
  countScanned(pos - start)

proc readPart(
    data: string, pos: var int, stop: int, limits: PdfLimits, value: var PdfObject
): tuple[outcome: Outcome, reached: int] =
  ## Reads a value from the bytes before `stop`. `reached` is how far this looked.
  let start = pos
  try:
    value = parseObject(data.toOpenArrayByte(0, stop - 1), pos, limits)
    result = (whole, pos)
  except PdfSyntaxError as error:
    result =
      if error.offset < stop:
        (faulty, error.offset)
      else:
        (unfinished, stop)
  except PdfLimitError:
    result = (faulty, stop)
  countScanned(result.reached - start)

func isClosed(data: string, pos: int): bool =
  ## Checks that an object goes on after its value as it should.
  let next = afterTrivia(data, pos, data.len)
  data.continuesWith(StreamMark, next) or keywordAt(data, ObjectEnd, next, data.len)

proc readValue(s: var Scanner, data: string, value: var PdfObject): bool =
  ## Reads the value of an object at `pos`, which advances only when this succeeds.
  # With the word itself, so that a value that lacks its end is told from a string.
  let stop = min(data.len, s.endobjAfter(data, s.pos) + ObjectEnd.len)
  var read = readPart(data, s.pos, stop, s.limits, value)
  if read.outcome == unfinished and stop < data.len and s.spare > 0:
    # Either a string holds the word endobj, or a string is not closed. Only an object
    # that also ends as it should proves the first.
    var far = s.pos
    let again = readPart(data, far, data.len, s.limits, value)
    if again.outcome == whole and isClosed(data, far):
      s.pos = far
      read = again
    else:
      s.spare -= again.reached - s.pos
  result = read.outcome == whole
  if not result:
    s.stringsEnd = read.reached

func statedStop(data: string, afterMark: int, length: int64): int =
  ## The position after the `endstream` that `/Length` leads to, or -1.
  let span = statedSpan(data, afterMark, length)
  if span.isSome:
    result = afterLineEnd(data, span.get.b + 1) + StreamEnd.len
  else:
    result = -1

func searchedStop(s: var Scanner, data: string, afterMark: int): int =
  ## The position after the first `endstream` behind `afterMark`, or -1 when `endobj`
  ## comes first: the stream then has lost its end, and other objects may follow in it.
  ## What the data is does not count, so data that holds the word is cut there.
  # Each place is kept until the scan has passed it, so that the file is searched once.
  let mark = s.nextEndstream.place(afterMark, findKeyword(data, StreamEnd, afterMark))
  result =
    if mark < s.endobjAfter(data, afterMark):
      mark + StreamEnd.len
    else:
      -1

proc skipStream(s: var Scanner, data: string, dict: PdfDict, afterMark: int): bool =
  ## Moves past the data of a stream. Returns false when nothing closes it, and then
  ## goes on inside it, where the next object may stand.
  let length = dict.getOrDefault("Length")
  var stop = -1
  if length.kind == pkInt:
    stop = statedStop(data, afterMark, length.intVal)
  elif length.kind == pkRef:
    stop = statedStop(data, afterMark, s.numbers.getOrDefault(length.refVal.num, -1))
  if stop < 0:
    stop = s.searchedStop(data, afterMark)
    if length.kind == pkRef:
      s.searched.add SearchedStream(
        afterMark: afterMark, lengthNum: length.refVal.num, stop: stop
      )
  result = stop >= 0
  s.pos = if result: stop else: afterMark

func hasStandardFilter(dict: PdfDict): bool =
  let filter = dict.getOrDefault("Filter")
  filter.kind == pkName and string(filter.nameVal) == "Standard"

func isEncryptionDict(dict: PdfDict): bool =
  ## The dictionary of the standard security handler: `/Filter/Standard`, `/O` and `/U`.
  ## A signature has a `/Filter` and `/R` as well, and a hint stream `/Filter` and `/V`.
  dict.hasStandardFilter and "O" in dict and "U" in dict

func wordStop(data: string, start: int): tuple[stop: int, isNumber: bool] =
  ## Finds the end of a word, and whether it holds nothing but digits.
  result = (start, true)
  while result.stop < data.len and data[result.stop] notin TokenBoundary:
    result.isNumber = result.isNumber and data[result.stop] in Digits
    inc result.stop

func endsInside(data: string, pos: int): bool =
  ## Checks that the file ends at `pos` or in a word there other than `endobj`.
  wordStop(data, pos).stop == data.len and not keywordAt(data, ObjectEnd, pos, data.len)

func takenFromNextHeader(data: string, pos: int): bool =
  ## The integer just read is the next object's number, not a value of this one.
  ## Kept as `/Length`, it can hide an object in those bytes.
  let genAt = afterTrivia(data, pos, data.len)
  let gen = wordStop(data, genAt)
  if gen.isNumber and gen.stop > genAt:
    let objAt = afterTrivia(data, gen.stop, data.len)
    result = keywordAt(data, HeaderEnd, objAt, data.len)

proc addTrailer(s: var Scanner, dict: PdfDict, place: Slice[int], tableStart: int) =
  ## Adds the trailer `dict`, which stands at `place` and belongs to the table at
  ## `tableStart`.
  var trailer = FoundTrailer(dict: place, table: initTableMark(tableStart, dict))
  let root = dict.getOrDefault("Root")
  if root.kind == pkRef:
    trailer.root = root.refVal
  let encrypt = dict.getOrDefault("Encrypt")
  trailer.isLocked = encrypt.kind != pkNull
  if encrypt.kind == pkRef:
    trailer.lock = encrypt.refVal
  s.hasLock = s.hasLock or encrypt.kind == pkDict
  s.trailers.add trailer

proc readBody(s: var Scanner, data: string, found: var FoundObject) =
  ## Reads an object after its header, which `pos` has passed.
  let start = afterTrivia(data, s.pos, data.len)
  s.pos = start
  var value = toPdf()
  if not s.readValue(data, value):
    # An empty object comes here as well.
    found.isCut = s.endobjAfter(data, start) == data.len
  else:
    let next = afterTrivia(data, s.pos, data.len)
    if value.kind == pkDict:
      found.isLock = value.dictVal.isEncryptionDict
      s.hasLock = s.hasLock or found.isLock
      if data.continuesWith(StreamMark, next):
        if value.dictVal.hasType("XRef"):
          s.hasXrefStream = true
          s.addTrailer(value.dictVal, start ..< s.pos, found.start)
        # The objects inside such a stream are not looked for.
        s.hasObjectStream = s.hasObjectStream or value.dictVal.hasType("ObjStm")
        if not s.skipStream(data, value.dictVal, next + StreamMark.len):
          found.isCut = s.endobjAfter(data, next) == data.len
      else:
        found.isCut = endsInside(data, next)
        found.isCatalog = value.dictVal.hasType("Catalog")
    else:
      found.isCut = endsInside(data, next)
      if value.kind == pkInt:
        if not takenFromNextHeader(data, s.pos):
          s.numbers[found.num] = value.intVal
        # Start again so a header whose number was read is found. That number is not kept.
        s.pos = start

proc readObject(s: var Scanner, data: string, start: int) =
  ## Reads the object whose header starts at `start` and adds it if it can exist.
  var header = (start: start, num: 0'i64, gen: 0'i64)
  try:
    var pos = start
    header = readObjectHeader(data, pos, s.limits)
  except PdfSyntaxError, PdfLimitError:
    discard # Number 0 stands for no object.
  let canExist =
    header.num in 1'i64 .. int64(high(int32)) and header.gen <= int64(high(uint16))
  var found = FoundObject(start: start)
  if canExist:
    if header.num > s.limits.maxObjects:
      raise limitError("maxObjects")
    found.num = int32(header.num)
    found.gen = uint16(header.gen)
  # Read in any case: what its strings and its stream hold does not count either.
  s.readBody(data, found)
  if canExist:
    s.objects.add found

proc readTrailer(s: var Scanner, data: string) =
  ## Reads the dictionary after `trailer`, which `pos` has passed.
  let start = s.pos
  # A string that is not closed must not reach a parenthesis in some later object.
  let stop = s.endobjAfter(data, start)
  var value = toPdf()
  let read = readPart(data, s.pos, stop, s.limits, value)
  if read.outcome != whole:
    s.stringsEnd = read.reached
  elif value.kind == pkDict:
    let tableStart =
      if s.tables.len > 0:
        s.tables[^1]
      else:
        -1
    s.addTrailer(value.dictVal, start ..< s.pos, tableStart)

proc skipString(s: var Scanner, data: string) =
  ## Moves past the string at `pos`, or past its `(` when it is not closed.
  let stop = stringEnd(data, s.pos, s.stringsEnd)
  if stop >= 0:
    s.pos = stop
  elif s.spare > 0:
    s.spare -= s.stringsEnd - s.pos
    inc s.pos
  else:
    s.pos = s.stringsEnd

proc walk(s: var Scanner, data: string) =
  ## Goes through the file from `pos` and reads each object and each trailer it meets.
  var first, second = -1 # Where the last two words start, while both are numbers.
  while s.pos < data.len:
    case data[s.pos]
    of PdfWhite:
      inc s.pos
    of '%':
      let lineEnd = data.find(LineEnds, s.pos)
      s.pos = if lineEnd < 0: data.len else: lineEnd
    elif data[s.pos] in TokenBoundary:
      if data[s.pos] == '(' and s.pos < s.stringsEnd:
        s.skipString(data)
      else:
        inc s.pos
      first = -1
      second = -1
    else:
      let start = s.pos
      let word = wordStop(data, start)
      s.pos = word.stop
      if word.isNumber:
        first = second
        second = start
      else:
        if keywordAt(data, HeaderEnd, start, data.len):
          if first >= 0:
            s.readObject(data, first)
        elif keywordAt(data, TrailerMark, start, data.len):
          s.readTrailer(data)
        elif keywordAt(data, TableMark, start, data.len):
          s.tables.add start
        first = -1
        second = -1

proc endsInLock(s: Scanner, data: string): bool =
  ## Checks whether the file is cut inside an encryption dictionary, often its last object:
  ## closed behind the name `/Standard`, that object has the entry `/Filter/Standard`.
  ## Words in a string or a comment do not pass, as closing leaves those open.
  const Handler = "/Standard"
  result = false
  # Behind another object that is cut, the last one may be a part of its string or stream.
  if s.objects.countIt(it.isCut) == 1 and s.objects[^1].isCut:
    var pos = s.objects[^1].start
    discard readObjectHeader(data, pos, s.limits)
    let nameAt = data.find(Handler, pos)
    if nameAt >= 0:
      let closed = data.substr(pos, nameAt + Handler.len - 1) & ">>"
      pos = 0
      var value = toPdf()
      discard readPart(closed, pos, closed.len, s.limits, value) # Else it stays null.
      result = value.kind == pkDict and value.dictVal.hasStandardFilter

proc scan(
    data: string, start: int, limits: PdfLimits, numbers = initTable[int32, int64]()
): Scanner =
  result = Scanner(
    limits: limits, pos: start, spare: RepeatedReads * data.len, numbers: numbers
  )
  result.walk(data)
  result.hasLock = result.hasLock or result.endsInLock(data)

func missedLength(s: Scanner, data: string): bool =
  ## Checks for a `/Length` met later that ends its stream elsewhere than the search did.
  result = false
  for stream in s.searched:
    if stream.lengthNum in s.numbers:
      let length = s.numbers.getOrDefault(stream.lengthNum)
      let stop = statedStop(data, stream.afterMark, length)
      if stop >= 0 and stop != stream.stop:
        return true

proc keepLast(found: var seq[FoundObject], base: int): seq[int64] =
  ## Leaves the last object of each number, in ascending order, and returns the offsets
  ## of the others. An object that the end of the file cuts replaces no whole one.
  result = @[]
  # The sort is stable, so objects of one number stay in the order of the file.
  found.sort do(a, b: FoundObject) -> int:
    cmp(a.num, b.num)
  var kept = 0
  for i in 0 ..< found.len:
    let next = found[i]
    if kept == 0 or found[kept - 1].num != next.num:
      found[kept] = next
      inc kept
    elif next.isCut and not found[kept - 1].isCut:
      result.add next.start - base
    else:
      result.add found[kept - 1].start - base
      found[kept - 1] = next
  found.setLen(kept)

func indexOf(objects: seq[FoundObject], num: int32): int =
  ## Where the object stands in what `keepLast` left, or a negative number.
  objects.binarySearch(num) do(found: FoundObject, num: int32) -> int:
    cmp(found.num, num)

func isCatalog(objects: seq[FoundObject], at: PdfRef): bool =
  let i = objects.indexOf(at.num)
  i >= 0 and objects[i].gen == at.gen and objects[i].isCatalog

func chooseTrailer(s: Scanner): int =
  ## The last trailer whose `/Root` leads to a catalog, else the last one, or -1 when the
  ## file has none.
  result = s.trailers.high
  while result >= 0 and not s.objects.isCatalog(s.trailers[result].root):
    dec result
  if result < 0:
    result = s.trailers.high

proc readAgain(
    s: Scanner, data: string, trailer: FoundTrailer, notes: var seq[PdfNote]
): PdfDict =
  var pos = trailer.dict.a
  var nulInName = false
  result = parseObject(
    data.toOpenArrayByte(0, trailer.dict.b), pos, s.limits, nulInName
  ).dictVal
  if nulInName:
    notes.add PdfNote(what: nkNulInName)

proc mendedTrailer(
    s: Scanner, data: string, chosen: int, notes: var seq[PdfNote]
): PdfDict =
  ## The trailer `chosen`, or an empty one for -1. When its `/Root` leads to no catalog,
  ## it is set to the last catalog, if the file has one.
  result = PdfDict()
  var root = PdfRef()
  if chosen >= 0:
    result = s.readAgain(data, s.trailers[chosen], notes)
    root = s.trailers[chosen].root
  if not s.objects.isCatalog(root):
    var last = FoundObject(start: -1)
    for found in s.objects:
      if found.isCatalog and found.start > last.start:
        last = found
    if last.isCatalog:
      result["Root"] = toPdf(PdfRef(num: last.num, gen: last.gen))

proc followLock(
    s: Scanner, data: string, encrypt: PdfObject
): tuple[value: PdfObject, num: int32] =
  ## What `/Encrypt` is or leads to, and the number of that object, 0 for a direct value.
  ## Refuses the file when the scan did not find the object. A table can say that it is
  ## free or absent, and so that nothing is encrypted. A scan can only have missed it.
  result = (encrypt, 0'i32)
  var hops = 0
  while result.value.kind == pkRef:
    let i = s.objects.indexOf(result.value.refVal.num)
    if i < 0 or hops >= s.limits.maxReferenceHops:
      refuse("encryption")
    inc hops
    result.num = s.objects[i].num
    var pos = s.objects[i].start
    discard readObjectHeader(data, pos, s.limits)
    result.value = parseObject(data.bytes, pos, s.limits)
    if data.continuesWith(StreamMark, afterTrivia(data, pos, data.len)):
      result.value = toPdf() # A stream is no dictionary that could be a lock.
    elif result.value.kind != pkDict and not isClosed(data, pos):
      # The rest of a dictionary that has lost its `<<`, for example.
      refuse("encryption")

func hasOtherLockBehind(s: Scanner, chosen: int, lockNum: int32): bool =
  ## Checks whether an update behind the trailer `chosen` changed or dropped its lock, the
  ## object `lockNum`. The scan passed that update's trailer over, or could not read it.
  let own = s.trailers[chosen]
  for i in chosen + 1 .. s.trailers.high:
    let later = s.trailers[i]
    # The last trailer of a linearized file has neither entry, and is no update.
    if later.root.num > 0 or later.isLocked:
      if later.lock.num == 0 or later.lock != own.lock:
        return true
  result = s.objects.anyIt(it.isLock and it.start > own.dict.b and it.num != lockNum)

proc checkLock(s: Scanner, data: string, chosen: int, table: var XrefTable) =
  ## Refuses a file in which something is encrypted, unless the trailer `chosen` tells by
  ## what. Its strings would come out as stored, or decrypted with a wrong key.
  ## Notes `nkCryptAdded` when a trailer before it has a `/Root` but no `/Encrypt`.
  let encrypt = table.trailer.getOrDefault("Encrypt")
  let lock = s.followLock(data, encrypt)
  if lock.value.kind == pkDict:
    if s.hasOtherLockBehind(chosen, lock.num):
      refuse("encryption")
    if s.trailers[0 ..< chosen].anyIt(it.root.num > 0 and not it.isLocked):
      table.notes.add PdfNote(what: nkCryptAdded)
  else:
    let named =
      if encrypt.kind == pkRef:
        encrypt.refVal
      else:
        PdfRef()
    if s.hasLock or s.trailers.anyIt(it.lock.num > 0 and it.lock != named):
      refuse("encryption")

proc checkFoundLock(s: var Scanner, data: string, table: var XrefTable) =
  ## `checkLock` for a table that `findTable` read. The older tables it names were compared
  ## with it when they were read, so they are left out here.
  let older = table.tables.toHashSet
  s.trailers.keepItIf(it.table.start == table.start or it.table.start notin older)
  var chosen = s.trailers.high
  while s.trailers[chosen].table.start != table.start:
    dec chosen
  discard s.objects.keepLast(table.base)
  s.checkLock(data, chosen, table)

proc scanFile(data: string, base: int, limits: PdfLimits): Scanner =
  result = scan(data, base, limits)
  if result.missedLength(data):
    # A stream can hold what looks like its end. Its length, now known, says where to go.
    result = scan(data, base, limits, move(result.numbers))

proc rebuild(s: var Scanner, data: string, base: int, isLockKnown: bool): XrefTable =
  ## Makes a table from the objects that the scan found. Refuses a file with streams that
  ## hold a table or objects, and one whose lock the scan does not find. With `isLockKnown`
  ## it does not look for the lock: a table that could be read says where /Encrypt and /ID are.
  if s.hasXrefStream:
    refuse("cross-reference stream")
  if s.hasObjectStream:
    refuse("object stream")
  result = XrefTable(base: base, tables: move(s.tables))
  result.superseded = s.objects.keepLast(base)
  let chosen = s.chooseTrailer
  result.trailer = s.mendedTrailer(data, chosen, result.notes)
  if not isLockKnown:
    s.checkLock(data, chosen, result)
  result.entries = newSeqOfCap[XrefEntry](s.objects.len)
  for found in s.objects:
    result.entries.add XrefEntry(
      num: found.num, inUse: true, gen: int64(found.gen), offset: found.start - base
    )

proc rebuildXref*(data: string, limits = PdfLimits()): XrefTable =
  ## Builds the table of a file from what stands in it, without its own tables. The last
  ## object of a number wins, and no object is free. `entries` is empty when the file
  ## has no object.
  ## Headers and trailers inside strings, comments and streams do not count. The trailer
  ## is the last one whose `/Root` leads to a catalog. If none does, `/Root` of the last
  ## one is set to the last object of the type `Catalog`.
  ## A stream ends where its `/Length` leads to `endstream`, else behind the first
  ## `endstream` after its start. If `endobj` comes before that word, the stream has lost
  ## its end and the scan reads on inside it. So data that holds one of the two words, in
  ## a stream whose `/Length` cannot be used, is read as part of the file from there on.
  ## Takes time and memory in step with the size of `data`.
  ## A protected file is rebuilt when that trailer names an `/Encrypt` which leads to a
  ## dictionary. The scan needs no key.
  ##
  ## In a file with cross-reference or object streams no table is made, as the scan does not
  ## open an object stream. The last sound table of the file is read instead, with those it
  ## names and their free entries, and `start` tells where it stands. `findTable` says what
  ## is sound. Its trailer has to tell the lock as below, but for the tables it names, which
  ## count as in `readXref`. Without such a table raises `PdfUnsupportedError`.
  ##
  ## Raises `PdfUnsupportedError` for a protected file when the trailer does not tell its
  ## lock: another trailer names an `/Encrypt`, or a dictionary with `/Filter/Standard`,
  ## `/O` and `/U` stands in the file, or the file ends inside one behind its
  ## `/Filter/Standard`, but the trailer has no `/Encrypt`, or one that leads to no
  ## dictionary. Raises it also when the scan does not find the object of the `/Encrypt`,
  ## or finds a damaged one that starts as no dictionary, and when a trailer or an
  ## encryption dictionary behind that trailer tells of an update that changed the lock.
  ## Two kinds of protected files are not recognised. One without a trailer, whose
  ## encryption dictionary is lost, damaged, cut before the end of `/Filter/Standard` or
  ## made for certificates: its strings come back as stored. And one that an update saved
  ## without its lock, when the trailer of that update is lost: the strings of the update,
  ## which are clear, are decrypted into wrong text.
  ## Raises `PdfSyntaxError` when the object of the `/Encrypt` is a damaged dictionary, and
  ## `PdfLimitError` for an object number above `maxObjects`.
  let base = max(0, headerPosition(data))
  var s = scanFile(data, base, limits)
  result = XrefTable()
  if s.hasXrefStream or s.hasObjectStream:
    result = findTable(data, base, s.trailers.mapIt(it.table), s.objects.len, limits)
  if result.start >= 0:
    s.checkFoundLock(data, result)
  else:
    result = s.rebuild(data, base, isLockKnown = false)

proc correct*(table: var XrefTable, data: string, limits = PdfLimits()): bool =
  ## Corrects the entries of a table that was read from `data`, by a scan of the file.
  ## An entry in use that does not lead to its object gets the place of the last such
  ## object. An object that is free or absent comes to life if an entry of another number
  ## leads to it, as in a table that starts at a wrong number. All others stay.
  ## Returns false when nothing was corrected, which includes every file with
  ## cross-reference or object streams, and every other one that `rebuildXref` refuses,
  ## except a protected one whose newest trailer names its /Encrypt.
  var found = XrefTable()
  try:
    let isLockKnown = table.trailer.getOrDefault("Encrypt").kind != pkNull
    let base = max(0, headerPosition(data))
    var s = scanFile(data, base, limits)
    found = s.rebuild(data, base, isLockKnown)
  except PdfUnsupportedError, PdfLimitError:
    discard # The table that could be read is all there is.
  var corrected: seq[XrefEntry] = @[]
  var underOtherNumbers: seq[int64] = @[]
  for entry in table.entries:
    if entry.isPlaced:
      let there = objectAt(data, table.base, entry.offset, limits)
      if there.num != entry.num:
        underOtherNumbers.add there.start - table.base
      if there.num != entry.num or there.gen != entry.gen:
        let last = found.entryOf(entry.num)
        if last.inUse and last.gen == entry.gen:
          corrected.add last
  underOtherNumbers.sort()
  for last in found.entries:
    if underOtherNumbers.binarySearch(last.offset) >= 0 and
        not table.entryOf(last.num).inUse:
      corrected.add last
  result = corrected.len > 0
  if result:
    table.putFirst(corrected)
