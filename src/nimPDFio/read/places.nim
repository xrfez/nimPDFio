## Tells where a value stands in the bytes of an open file, and where each of its versions ends.

import std/[algorithm, options, strutils]
import ../[lexer, limits, objects, parser, reader, streamdata, xref]

type
  Part = object ## A value as it stands in the file.
    place: Slice[int]
    value: PdfObject ## As stored, so the strings of a protected file are encrypted.

  Section = object ## A cross-reference table with what stands behind it.
    prev: int ## The position that `/Prev` gives, or -1 when no older table is named.
    named: int
      ## The position that the `startxref` directly behind the table gives, or -1 when no
      ## `startxref`, offset and `%%EOF` stand there.
    stop: int ## Behind that `%%EOF` and its line end.

proc readPart(data: string, pos: var int, limits: PdfLimits): Part =
  ## Reads the value at or after `pos` and leaves `pos` behind it.
  let start = afterTrivia(data, pos, data.len)
  let value = parseObject(data.bytes, pos, limits)
  result = Part(place: start ..< pos, value: value)

proc objectPart(r: var PdfReader, at: PdfRef): Option[Part] =
  ## The value of the object `at`, or of the one it leads to when it is a reference.
  # `lookUp` has a wrong entry corrected first, so that the entry leads to what `load` reads.
  let found = r.lookUp(toPdf(at))
  let entry = r.entryOf(found.id)
  result = none(Part)
  # A null can stand for an object that is absent or damaged, and the parser reads only
  # the dictionary of a stream.
  if entry.isPlaced and found.value.kind notin {pkNull, pkStream}:
    let base = max(0, headerPosition(r.bytes))
    var pos = filePosition(r.bytes, base, entry.offset)
    discard readObjectHeader(r.bytes, pos, r.limits)
    result = some(readPart(r.bytes, pos, r.limits))

func arrayIndex(step: string): int =
  ## The number that `step` spells in decimal digits, or -1.
  const MaxDigits = 9 # Always fits, and no array is that long.
  result = -1
  if step.len in 1 .. MaxDigits and step.allCharsInSet(Digits):
    result = parseInt(step)

proc findPart(
    data: string, whole: Part, step: string, limits: PdfLimits, stop: PdfStop
): Option[Part] =
  ## The part of an array or a dictionary that `step` names, itself not followed when it is
  ## a reference. `whole` was parsed, so what is read here again is sound.
  result = none(Part)
  var pos = whole.place.a
  case whole.value.kind
  of pkArray:
    let index = arrayIndex(step)
    if index in 0 ..< whole.value.arrayVal.len:
      pos += "[".len
      for i in 0 .. index:
        result = some(readPart(data, pos, limits))
        checkStop(stop, i)
  of pkDict:
    pos += "<<".len
    var count = 0
    var key = nextToken(data.bytes, pos, limits)
    while key.kind != tkDictEnd:
      let part = readPart(data, pos, limits)
      if key.text == step:
        # Not the end of the search: a repeated key counts with its last value.
        result = some(part)
      checkStop(stop, count)
      inc count
      key = nextToken(data.bytes, pos, limits)
  else:
    discard

proc valuePlace*(
    r: var PdfReader, at: PdfRef, path: openArray[string], stop: PdfStop = nil
): Option[Slice[int]] =
  ## Returns where a value stands in `bytes`: exactly its own, so a string with its `<` and
  ## `>` or its brackets, and no blank or comment around it. `parseObject` reads from there
  ## the value that `load` gives, but in a protected file still encrypted. The `/Contents`
  ## beside a `/ByteRange`, a signature, is never encrypted.
  ##
  ## `path` leads from the object `at` to the value. Each step is a key without its slash,
  ## or in an array an index from 0 in decimal digits: `["Kids", "0", "V", "Contents"]`.
  ## Without a step it is the value of the object itself. References are followed on the way
  ## and at its end, so a `/Contents 8 0 R` gives the place of the string in object 8. As in
  ## `load`, a repeated key counts with its last value, and an object that an update
  ## replaced with its newest.
  ##
  ## Returns none when `path` leads to nothing, and when the way passes an object without a
  ## place of its own that the parser reads whole: one in an object stream, a stream, or
  ## one that is null, free, absent or damaged. A file whose table was corrected by a scan
  ## gives the place of the object that `load` returns. That this is the object meant is
  ## then no more certain than for `load`; `fileEnd.rebuilt` tells of it.
  ##
  ## Adds the notes and raises the errors of `lookUp`. Raises `PdfStoppedError` when `stop`,
  ## asked between the entries of a dictionary or array, returns true. Reading one object
  ## is not broken off.
  var part = r.objectPart(at)
  for step in path:
    if part.isSome:
      part = findPart(r.bytes, part.get, step, r.limits, stop)
      if part.isSome:
        if part.get.value.kind == pkRef:
          part = r.objectPart(part.get.value.refVal)
  result =
    if part.isSome:
      some(part.get.place)
    else:
      none(Slice[int])

proc skipClassic(
    data: string, pos: var int, limits: PdfLimits, stop: PdfStop
): PdfDict =
  ## Moves `pos` from the keyword `xref` behind the trailer, which it returns.
  # The table was read at opening, so up to `trailer` it holds numbers, `n` and `f` only.
  var count = 0
  while not nextToken(data.bytes, pos, limits).isKeyword("trailer"):
    checkStop(stop, count)
    inc count
  result = parseObject(data.bytes, pos, limits).dictVal

proc skipStream(data: string, pos: var int, limits: PdfLimits): PdfDict =
  ## Moves `pos` from the header of a cross-reference stream behind its `endobj`, and
  ## returns its dictionary. Raises `PdfSyntaxError` when `/Length` does not lead to the end
  ## of the data: a search for it could stop at a word in the data.
  discard readObjectHeader(data, pos, limits)
  result = parseObject(data.bytes, pos, limits).dictVal
  let afterMark = afterTrivia(data, pos, data.len) + StreamMark.len
  let length = result.getOrDefault("Length")
  var span = none(Slice[int])
  if length.kind == pkInt:
    span = statedSpan(data, afterMark, length.intVal)
  if span.isNone:
    raise syntaxError(afterMark, "the cross-reference stream has no sure end")
  pos = afterLineEnd(data, span.get.b + 1) + StreamEnd.len
  let token = nextToken(data.bytes, pos, limits)
  if not token.isKeyword(ObjectEnd):
    raise syntaxError(token.offset, "expected endobj")

proc readSection(
    data: string, place, base: int, limits: PdfLimits, stop: PdfStop
): Section =
  ## Reads the table at `place` and the `startxref`, offset and `%%EOF` directly behind it.
  const EndMark = "%%EOF"
  var pos = afterTrivia(data, place, data.len)
  let trailer =
    if keywordAt(data, "xref", pos, data.len):
      skipClassic(data, pos, limits, stop)
    else:
      skipStream(data, pos, limits)
  result = Section(prev: -1, named: -1)
  if nextToken(data.bytes, pos, limits).isKeyword("startxref"):
    # What is no integer has the value 0, which leads to no table.
    let named = nextToken(data.bytes, pos, limits).intVal
    pos = afterWhite(data, pos, data.len)
    if data.continuesWith(EndMark, pos):
      result.named = filePosition(data, base, named)
      result.stop = afterLineEnd(data, pos + EndMark.len)
  let prev = trailer.getOrDefault("Prev")
  # /Prev 0 names no table, as the header lies there.
  if prev.kind == pkInt and prev.intVal != 0:
    result.prev = filePosition(data, base, prev.intVal)

proc versionEnds*(r: PdfReader, stop: PdfStop = nil): seq[int] =
  ## Lists where the first version of the file ends and where each update behind it does,
  ## ascending. An end is the position behind `%%EOF` and the one line end that follows it
  ## directly, if one does. So `bytes[0 ..< end]` is the file as it was then, and bytes
  ## behind the last end, even a blank, belong to no version. When an update wrote a line
  ## end first, behind a file that had none, nothing tells, and it counts to that file.
  ##
  ## The ends are found through the cross-reference tables, from the last `startxref` along
  ## `/Prev`, and never by a search for `%%EOF`. Bytes that no table of this chain tells of
  ## count to the version behind them. The two tables of a linearized file are one version,
  ## which ends behind the second.
  ##
  ## The list is empty when the ends are not certain, and never partial. They are certain
  ## when `startxref`, the offset of the version's newest table and `%%EOF` stand directly
  ## behind the last table of each version, and its tables behind the end of the version
  ## that `/Prev` names. A table that is a stream needs a `/Length` that leads to its end. So
  ## the list is empty when `/Prev` leads forward, but for a linearized file, or in a circle,
  ## and for a file whose table was made or corrected by a scan, which a call of `load` can
  ## bring about: see `fileEnd`.
  ##
  ## Raises `PdfStoppedError` when `stop`, asked while the tables are read, returns true.
  let known = r.fileEnd
  result = @[]
  if not known.rebuilt:
    template sectionAt(place: int): Section =
      readSection(r.bytes, place, known.base, r.limits, stop)

    try:
      var place = known.tablePosition
      var bound = r.bytes.len # Where the version behind starts its tables.
      while place >= 0:
        var section = sectionAt(place)
        if section.named != place and section.prev > place:
          # The first table of a linearized file. The `startxref` behind it says 0 or is left
          # out, as qpdf does before a stream. The one behind the second table, at the end of
          # that version, names the first.
          section = sectionAt(section.prev)
        # `bound` falls with each version, so a circle ends here as well.
        if section.named != place or section.stop > bound:
          raise syntaxError(place, "the versions of the file do not follow each other")
        result.add section.stop
        bound = place
        place = section.prev
      result.reverse()
    except PdfSyntaxError, PdfLimitError:
      result = @[]
