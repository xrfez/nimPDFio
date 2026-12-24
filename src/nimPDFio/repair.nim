## Rebuilds the table of a damaged PDF file from the objects themselves.

import std/[algorithm, options, strutils, tables]
import ./[limits, objects, parser, streamdata, xref]

const
  TableMark = "xref"
  TrailerMark = "trailer"
  HeaderEnd = "obj"
  EmbeddedStart = "%PDF-"
  EmbeddedEnd = "%%EOF"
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
    isCut: bool ## The file ends before the object does.

  FoundTrailer = object
    dict: Slice[int] ## Where the dictionary may stand.
    root: PdfRef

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
    nextEndobj, nextStream: NextPlace
    noEmbeddedEnd: bool ## No embedded file ends after `pos`.
    numbers: Table[int32, int64] ## The objects that are integers, for `/Length`.
    objects: seq[FoundObject]
    trailers: seq[FoundTrailer]
    tables: seq[int]
    searched: seq[SearchedStream]
    hasXrefStream, hasObjectStream, isEncrypted: bool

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

func findStreamStart(data: string, start: int): int =
  ## Finds the next keyword `stream` that follows a dictionary, or returns `data.len`.
  result = start
  var found = false
  while not found:
    result = data.find(StreamMark, result)
    if result < 0:
      result = data.len
      found = true
    else:
      var before = result
      while before > start and data[before - 1] in PdfWhite:
        dec before
      found =
        before - 2 >= start and data[before - 1] == '>' and data[before - 2] == '>'
      if not found:
        result += StreamMark.len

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

proc readPart(
    data: string, pos: var int, stop: int, limits: PdfLimits, value: var PdfObject
): tuple[outcome: Outcome, reached: int] =
  ## Reads a value from the bytes before `stop`. `reached` is how far this looked.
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

func nextEmbeddedData(data: string, start: int): int =
  ## Where a later embedded file's data starts, or the end of `data`.
  ## This stream's end is not that file's `%%EOF`.
  result = start
  var found = false
  while not found:
    let streamAt = findStreamStart(data, result)
    if streamAt >= data.len:
      result = data.len
      found = true
    else:
      let dataAt = afterLineEnd(data, streamAt + StreamMark.len)
      if data.continuesWith(EmbeddedStart, dataAt):
        result = dataAt
        found = true
      else:
        result = streamAt + StreamMark.len

func embeddedEnd(s: var Scanner, data: string, start: int): int =
  ## The `endstream` after this embedded file's own `%%EOF`, or -1.
  ## A file without that end does not run on into the next one. The search of the
  ## last `endstream` before the next stream then stops at this stream's own end.
  result = -1
  if data.continuesWith(EmbeddedStart, start) and not s.noEmbeddedEnd:
    let bound = nextEmbeddedData(data, start + EmbeddedStart.len)
    var mark = data.find(EmbeddedEnd, start)
    while mark >= 0 and mark < bound and result < 0:
      let next = afterTrivia(data, mark, bound)
      if keywordAt(data, StreamEnd, next, bound):
        result = next
      else:
        mark = data.find(EmbeddedEnd, mark + EmbeddedEnd.len)
    # Only a search that reached the end of the file can say no embedded file ends.
    if result < 0 and bound == data.len:
      s.noEmbeddedEnd = true

func statedStop(data: string, afterMark: int, length: int64): int =
  ## The position after the `endstream` that `/Length` leads to, or -1.
  let span = statedSpan(data, afterMark, length)
  if span.isSome:
    result = afterLineEnd(data, span.get.b + 1) + StreamEnd.len
  else:
    result = -1

func searchedStop(s: var Scanner, data: string, afterMark: int): int =
  ## The position after the `endstream` that a search finds, or -1.
  let start = afterLineEnd(data, afterMark)
  var mark = s.embeddedEnd(data, start)
  if mark < 0:
    # An endstream after the start of another stream belongs to that one.
    let bound = s.nextStream.place(start, findStreamStart(data, start))
    mark = findStreamEnd(data, start, bound)
  result =
    if mark < 0:
      -1
    else:
      mark + StreamEnd.len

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

func hasType(dict: PdfDict, name: string): bool =
  let kind = dict.getOrDefault("Type")
  kind.kind == pkName and string(kind.nameVal) == name

func isEncryptionDict(dict: PdfDict): bool =
  ## An encryption dictionary: `/Filter` and `/V`, `/R`, or both `/O` and `/U`.
  ## A trailer need not name it. The strings of that file are not content.
  let filter = dict.getOrDefault("Filter")
  result =
    filter.kind == pkName and
    ("V" in dict or "R" in dict or ("O" in dict and "U" in dict))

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
      s.isEncrypted = s.isEncrypted or value.dictVal.isEncryptionDict
      if data.continuesWith(StreamMark, next):
        s.hasXrefStream = s.hasXrefStream or value.dictVal.hasType("XRef")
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
    var trailer = FoundTrailer(dict: start ..< s.pos)
    let root = value.dictVal.getOrDefault("Root")
    if root.kind == pkRef:
      trailer.root = root.refVal
    s.trailers.add trailer
    if value.dictVal.getOrDefault("Encrypt").kind != pkNull:
      s.isEncrypted = true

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

proc scan(
    data: string, start: int, limits: PdfLimits, numbers = initTable[int32, int64]()
): Scanner =
  result = Scanner(
    limits: limits, pos: start, spare: RepeatedReads * data.len, numbers: numbers
  )
  result.walk(data)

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

func isCatalog(objects: seq[FoundObject], at: PdfRef): bool =
  let i = objects.binarySearch(at.num) do(found: FoundObject, num: int32) -> int:
    cmp(found.num, num)
  i >= 0 and objects[i].gen == at.gen and objects[i].isCatalog

proc readAgain(s: Scanner, data: string, trailer: FoundTrailer): PdfDict =
  var pos = trailer.dict.a
  parseObject(data.toOpenArrayByte(0, trailer.dict.b), pos, s.limits).dictVal

proc chooseTrailer(s: Scanner, data: string): PdfDict =
  ## The last trailer whose `/Root` leads to a catalog. Else the last one with its
  ## `/Root` set to the last catalog, if the file has one.
  var chosen = s.trailers.high
  while chosen >= 0 and not s.objects.isCatalog(s.trailers[chosen].root):
    dec chosen
  if chosen >= 0:
    result = s.readAgain(data, s.trailers[chosen])
  else:
    result = PdfDict()
    if s.trailers.len > 0:
      result = s.readAgain(data, s.trailers[^1])
    var last = FoundObject(start: -1)
    for found in s.objects:
      if found.isCatalog and found.start > last.start:
        last = found
    if last.isCatalog:
      result["Root"] = toPdf(PdfRef(num: last.num, gen: last.gen))

proc rebuildXref*(data: string, limits = PdfLimits()): XrefTable =
  ## Builds the table of a file from what stands in it, without its own tables. The last
  ## object of a number wins, and no object is free. `entries` is empty when the file
  ## has no object.
  ## Headers and trailers inside strings, comments and streams do not count. The trailer
  ## is the last one whose `/Root` leads to a catalog. If none does, `/Root` of the last
  ## one is set to the last object of the type `Catalog`.
  ## Takes time and memory in step with the size of `data`.
  ## Raises `PdfUnsupportedError` for a file with cross-reference or object streams and
  ## for an encrypted one. An encryption dictionary met in the scan refuses the file,
  ## whether a trailer names it or nobody does. Raises `PdfLimitError` for an object
  ## number above `maxObjects`.
  let base = max(0, headerPosition(data))
  var s = scan(data, base, limits)
  if s.missedLength(data):
    # A stream can hold what looks like its end. Its length, now known, says where to go.
    s = scan(data, base, limits, move(s.numbers))
  if s.hasXrefStream:
    refuse("cross-reference stream")
  if s.hasObjectStream:
    refuse("object stream")
  if s.isEncrypted:
    refuse("encryption")
  result = XrefTable(base: base, tables: move(s.tables))
  result.superseded = s.objects.keepLast(base)
  result.trailer = s.chooseTrailer(data)
  result.entries = newSeqOfCap[XrefEntry](s.objects.len)
  for found in s.objects:
    result.entries.add XrefEntry(
      num: found.num, inUse: true, gen: int64(found.gen), offset: found.start - base
    )

proc correct*(table: var XrefTable, data: string, limits = PdfLimits()): bool =
  ## Corrects the entries of a table that was read from `data`, by a scan of the file.
  ## An entry in use that does not lead to its object gets the place of the last such
  ## object. An object that is free or absent comes to life if an entry of another number
  ## leads to it, as in a table that starts at a wrong number. All others stay.
  ## Returns false when nothing was corrected, which includes every file that
  ## `rebuildXref` refuses.
  var found = XrefTable()
  try:
    found = rebuildXref(data, limits)
  except PdfUnsupportedError, PdfLimitError:
    discard # The table that could be read is all there is.
  var corrected: seq[XrefEntry] = @[]
  var underOtherNumbers: seq[int64] = @[]
  for entry in table.entries:
    if entry.inUse:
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
