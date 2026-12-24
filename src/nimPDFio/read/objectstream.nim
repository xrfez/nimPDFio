## Finds and parses the objects that lie inside an object stream.
##
## The data starts with a pair of numbers for each object: its own number, and where it
## starts, counted from `/First`. The objects follow in any order.

import std/[algorithm, math, options, strutils]
import ../[lexer, limits, objects, parser, streamdata, xref]

type
  Place = object ## One pair of numbers.
    num, index: int32
    offset: int64 ## As written.

  ObjectStream* = object ## The unpacked data of one object stream.
    data: seq[byte]
    first: int ## Where offsets count from.
    places: seq[Place] ## Ascending by number, then by index.
    count*: int ## The pairs found, also those with a number that cannot be.

  PackedObject* = object ## What an object stream gives for one object.
    value*: PdfObject ## Never a stream. Null when the object cannot be read.
    faults*: set[PdfNoteKind] ## What was worked around in it.

func wholeNumber*(value: PdfObject): Option[int64] =
  ## The number `value` is, also when it is written as `2.0`.
  const Bound = float64(1'i64 shl 53) ## Up to here a real holds every whole number.
  result = none(int64)
  if value.kind == pkInt:
    result = some(value.intVal)
  elif value.kind == pkReal:
    if abs(value.realVal) <= Bound and value.realVal == trunc(value.realVal):
      result = some(int64(value.realVal))

func compare(a, b: Place): int =
  result = cmp(a.num, b.num)
  if result == 0:
    result = cmp(a.index, b.index)

proc nextNumber(data: openArray[byte], pos: var int, limits: PdfLimits): Option[int64] =
  ## Reads a whole number, or gives none for anything else and at the end of `data`.
  result = none(int64)
  try:
    let token = nextToken(data, pos, limits)
    if token.kind == tkInteger:
      result = some(token.intVal)
  except PdfSyntaxError, PdfLimitError:
    discard # What is no number ends the pairs, whatever it is.

proc readPlaces(s: var ObjectStream, limits: PdfLimits) =
  ## Reads the pairs before `first`, up to the first thing that is no pair.
  template header(): untyped =
    s.data.toOpenArray(0, s.first - 1)

  let maxCount = min(limits.maxObjectStreamObjects, int(high(int32)))
  var pos = 0
  var num = nextNumber(header, pos, limits)
  while num.isSome:
    let offset = nextNumber(header, pos, limits)
    if offset.isSome:
      if s.count >= maxCount:
        raise limitError("maxObjectStreamObjects")
      if num.get in 1'i64 .. int64(high(int32)):
        s.places.add Place(
          num: int32(num.get), index: int32(s.count), offset: offset.get
        )
      inc s.count
      num = nextNumber(header, pos, limits)
    else:
      num = none(int64)

proc initObjectStream*(
    data: sink seq[byte], first: int, limits: PdfLimits
): ObjectStream =
  ## Reads which objects `data` holds, and none of the objects. `first` is the value of
  ## `/First` and must lie in `data` or at its end. Raises `PdfLimitError` for more than
  ## `maxObjectStreamObjects` pairs.
  assert first in 0 .. data.len
  result = ObjectStream(data: data, first: first)
  result.readPlaces(limits)
  if not result.places.isSorted(compare):
    result.places.sort(compare)

func memoryBytes*(s: ObjectStream): int =
  ## Estimates the memory it takes, without what the allocator adds.
  sizeof(ObjectStream) + s.data.capacity + s.places.capacity * sizeof(Place)

func find(s: ObjectStream, num: int32, index: int64): int =
  ## The place of the object `num`: the one with this index among those of the number,
  ## else the first of them, or -1 when there is none.
  # A place never has an index past int32, so the bounded one finds none either.
  let wanted = Place(num: num, index: int32(min(index, int64(high(int32)))))
  result = s.places.binarySearch(wanted, compare)
  if result < 0:
    result = s.places.lowerBound(Place(num: num), compare)
    if result == s.places.len or s.places[result].num != num:
      result = -1

proc tokenAfter(s: ObjectStream, pos: var int, limits: PdfLimits): PdfToken =
  ## Reads a token that ends within `Reach` bytes. Anything else counts as the end.
  # Only a short keyword or number is of interest, and what follows can be megabytes.
  let last = min(s.data.len, pos + Reach) - 1
  try:
    result = nextToken(s.data.toOpenArray(0, last), pos, limits)
  except PdfSyntaxError, PdfLimitError:
    result = PdfToken()

proc startsStream(s: ObjectStream, pos: int, limits: PdfLimits): bool =
  ## Checks for the keyword that makes the dictionary before `pos` a stream.
  var cursor = pos
  let token = s.tokenAfter(cursor, limits)
  result = token.kind == tkKeyword and token.text.startsWith(StreamMark)

proc endsHeader(s: ObjectStream, pos: int, limits: PdfLimits): bool =
  ## Checks that the number before `pos` is the first one of a header such as `5 0 obj`.
  var cursor = pos
  if s.tokenAfter(cursor, limits).kind == tkInteger:
    result = s.tokenAfter(cursor, limits).isKeyword("obj")
  else:
    result = false

proc read*(s: ObjectStream, num: int32, index: int64, limits: PdfLimits): PackedObject =
  ## Parses the object `num`. `index` is what the table of the file says of its place among
  ## the others. It only decides between two objects of the same number, and
  ## `nkPackedIndex` is a fault when it names neither.
  ##
  ## An object that is not there, is a stream or cannot be parsed is null, with the fault
  ## `nkObjectUnreadable`. Raises `PdfLimitError` when it exceeds a limit.
  result = PackedObject()
  let i = s.find(num, index)
  var isRead = false
  if i >= 0:
    let place = s.places[i]
    if place.index != index:
      result.faults.incl nkPackedIndex
    if place.offset in 0'i64 .. int64(s.data.len - s.first):
      var pos = s.first + int(place.offset)
      var nulInName = false
      try:
        result.value = parseObject(s.data, pos, limits, nulInName)
        isRead = result.value.kind != pkDict or not s.startsStream(pos, limits)
      except PdfSyntaxError:
        discard
      if isRead and nulInName:
        result.faults.incl nkNulInName
      if result.value.kind == pkInt and s.endsHeader(pos, limits):
        result.faults.incl nkPackedHeader
  if not isRead:
    result.value = toPdf()
    result.faults.incl nkObjectUnreadable
