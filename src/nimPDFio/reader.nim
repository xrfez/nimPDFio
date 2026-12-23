## Opens a PDF file held in memory and loads its objects one at a time.

import std/[options, sets, strutils, tables]
import ./[lexer, limits, objects, parser, xref]

export PdfNote, PdfNoteKind

const
  StreamMark = "stream"
  StreamEnd = "endstream"

type
  ParsedObject = object
    value: PdfObject ## A stream is here without its data.
    data: Slice[int] ## Where the data of a stream lies in the file.

  PdfReader* = object
    ## An open file. It owns the file's bytes, so copying it copies them.
    ## Construct with `openPdf`.
    data: string
    limits: PdfLimits
    table: XrefTable
    kept: Table[int32, ParsedObject]
    keptBytes: int
    noted: OrderedSet[PdfNote] ## A set, as an object can be parsed more than once.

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

proc parseValue(r: PdfReader, at: PdfRef, entry: XrefEntry, pos: var int): PdfObject =
  ## Reads an object without the data of a stream and leaves `pos` after its value.
  pos = filePosition(r.data, r.table.base, entry.offset)
  let start = pos
  let header = readObjectHeader(r.data, pos, r.limits)
  if header != (int64(at.num), int64(at.gen)):
    raise syntaxError(
      start,
      "expected PDF object " & $at.num & " " & $at.gen & ", found " & $header.num & " " &
        $header.gen,
    )
  result = parseObject(r.data.bytes, pos, r.limits)

proc streamLength(r: PdfReader, dict: PdfDict): Option[int64] =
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

proc dataStart(r: var PdfReader, num: int32, afterMark: int): int =
  ## Skips the line end between the keyword `stream` and the data.
  if r.data.continuesWith("\r\n", afterMark):
    result = afterMark + 2
  elif r.data.continuesWith("\n", afterMark):
    result = afterMark + 1
  else:
    r.noted.incl PdfNote(what: nkStreamStart, num: num)
    result = afterMark + ord(r.data.continuesWith("\r", afterMark))

func endsAfter(r: PdfReader, start: int, length: int64): bool =
  ## Checks that `endstream` follows `length` bytes of data.
  length >= 0 and length <= r.data.len - start and
    r.data.continuesWith(StreamEnd, afterWhite(r.data, start + int(length)))

func beforeLineEnd(data: string, start, stop: int): int =
  ## Leaves out one line end at the end of `data[start ..< stop]`.
  result = stop
  if result > start and data[result - 1] == '\n':
    dec result
  if result > start and data[result - 1] == '\r':
    dec result

proc findData(r: var PdfReader, num: int32, dict: PdfDict, afterMark: int): Slice[int] =
  ## Finds the bytes of a stream by its `/Length`, or by `endstream` if that is wrong.
  let start = r.dataStart(num, afterMark)
  let length = r.streamLength(dict)
  if length.isSome and r.endsAfter(start, length.get):
    result = start ..< start + int(length.get)
  else:
    let what = if length.isSome: nkLengthWrong else: nkLengthMissing
    r.noted.incl PdfNote(what: what, num: num)
    let stop = r.data.find(StreamEnd, start)
    if stop < 0:
      raise syntaxError(start, "PDF stream without endstream")
    result = start ..< beforeLineEnd(r.data, start, stop)

proc parseWhole(r: var PdfReader, at: PdfRef, entry: XrefEntry): ParsedObject =
  ## Reads an object up to its `endobj` and finds the data of a stream.
  var pos = 0
  result = ParsedObject(value: r.parseValue(at, entry, pos))
  var token = nextToken(r.data.bytes, pos, r.limits)
  if result.value.kind == pkDict and token.kind == tkKeyword and
      token.text.startsWith(StreamMark):
    var dict = move(result.value.dictVal)
    result.data = r.findData(at.num, dict, token.offset + StreamMark.len)
    dict.del("Length")
    result.value = toPdf(dict, "")
    pos = r.data.find(StreamEnd, result.data.b + 1) + StreamEnd.len
    token = nextToken(r.data.bytes, pos, r.limits)
  if not token.isKeyword("endobj"):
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

proc keep(r: var PdfReader, num: int32, parsed: ParsedObject) =
  ## Keeps a parsed object unless it alone exceeds the cap.
  let cost = memoryBytes(parsed.value)
  if cost <= r.limits.maxCachedBytes:
    if r.keptBytes > r.limits.maxCachedBytes - cost:
      # Starting over is cheap and favours the objects in use now.
      r.kept = initTable[int32, ParsedObject]()
      r.keptBytes = 0
    r.kept[num] = parsed
    r.keptBytes += cost

func withData(r: PdfReader, parsed: sink ParsedObject): PdfObject =
  ## Gives a stream its data, which stays in the file until a caller asks for it.
  let span = parsed.data
  result = parsed.value
  if result.kind == pkStream:
    result.streamData = r.data.substr(span.a, span.b)

proc load*(r: var PdfReader, at: PdfRef): PdfObject =
  ## Returns the object that `at` refers to, or null when the object is free or absent
  ## or has another generation. An object that is itself a reference comes back as one,
  ## which `resolve` follows.
  ## A stream comes back with its data as stored, still encoded, and without its
  ## `/Length`: the length of `streamData` says it, even where the file's was wrong.
  ## Parsed objects are kept up to about `maxCachedBytes`, streams without their data.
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
