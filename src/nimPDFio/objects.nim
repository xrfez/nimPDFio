## Value types shared by the PDF reader and writer.

include ./buildmode

import std/[algorithm, sequtils]

type
  PdfError* = object of CatchableError ## Base exception for PDF errors.
  PdfValueError* = object of PdfError ## A value cannot be represented in a PDF file.
  PdfName* = distinct string ## Raw bytes of a PDF name, without its leading slash.
  PdfRef* = object
    ## An indirect reference. Object number zero represents an absent reference.
    num*: int32 ## The object number.
    gen*: uint16 ## The generation number.

  PdfKind* = enum
    ## The kinds of values a PDF object can hold.
    pkNull
    pkBool
    pkInt
    pkReal
    pkName
    pkString
    pkArray
    pkDict
    pkStream
    pkRef

  DictEntry = tuple[key: string, value: PdfObject]

  PdfDict* = object ## A dictionary of raw name keys and PDF values in insertion order.
    entries: seq[DictEntry]

  PdfObject* = object ## A PDF object with value semantics. The default value is null.
    case kind*: PdfKind
    of pkNull:
      discard
    of pkBool:
      boolVal*: bool ## The boolean.
    of pkInt:
      intVal*: int64 ## The integer.
    of pkReal:
      realVal*: float64 ## The real number.
    of pkName:
      nameVal*: PdfName ## The name.
    of pkString:
      strVal*: string ## The bytes of the string, unescaped.
    of pkArray:
      arrayVal*: seq[PdfObject] ## The elements in order.
    of pkDict:
      dictVal*: PdfDict ## The dictionary.
    of pkStream:
      streamDict*: PdfDict ## The dictionary of the stream.
      streamData*: string ## The data bytes as stored, still encoded.
    of pkRef:
      refVal*: PdfRef ## The object referred to.

func `==`*(a, b: PdfName): bool {.borrow.} ## Compares the raw bytes of two names.

func `$`*(name: PdfName): string {.borrow.}
  ## Returns the stored bytes verbatim, without adding a slash or decoding `#` escapes.

func toPdf*(): PdfObject {.inline.} =
  ## Returns a PDF null.
  PdfObject(kind: pkNull)

func toPdf*(v: bool): PdfObject {.inline.} =
  ## Wraps a boolean.
  PdfObject(kind: pkBool, boolVal: v)

func toPdf*(v: int64): PdfObject {.inline.} =
  ## Wraps a signed integer.
  PdfObject(kind: pkInt, intVal: v)

func toPdf*(v: float64): PdfObject {.inline.} =
  ## Wraps a real number. Serialization checks its range.
  PdfObject(kind: pkReal, realVal: v)

func toPdf*(v: sink PdfName): PdfObject {.inline.} =
  ## Wraps a raw name. Serialization checks its bytes.
  ## Takes ownership when the caller no longer needs `v`.
  PdfObject(kind: pkName, nameVal: v)

func toPdf*(v: sink string): PdfObject {.inline.} =
  ## Wraps the bytes of a PDF string.
  ## Takes ownership when the caller no longer needs `v`.
  PdfObject(kind: pkString, strVal: v)

func toPdf*(v: sink seq[PdfObject]): PdfObject {.inline.} =
  ## Wraps a sequence as a PDF array.
  ## Takes ownership when the caller no longer needs `v`.
  PdfObject(kind: pkArray, arrayVal: v)

func toPdf*(v: sink PdfDict): PdfObject {.inline.} =
  ## Wraps a dictionary.
  ## Takes ownership when the caller no longer needs `v`.
  PdfObject(kind: pkDict, dictVal: v)

func toPdf*(dict: sink PdfDict, data: sink string): PdfObject {.inline.} =
  ## Wraps a stream dictionary and its encoded data bytes.
  ## Takes ownership of each argument the caller no longer needs.
  PdfObject(kind: pkStream, streamDict: dict, streamData: data)

func toPdf*(v: PdfRef): PdfObject {.inline.} =
  ## Wraps an indirect reference. Serialization checks its object number.
  PdfObject(kind: pkRef, refVal: v)

func findKey(d: PdfDict, key: string): int =
  for i, entry in d.entries:
    if entry.key == key:
      return i
  result = -1

func len*(d: PdfDict): int {.inline.} =
  ## Returns the number of entries.
  d.entries.len

func contains*(d: PdfDict, key: string): bool {.inline.} =
  ## Checks for a key by its exact bytes.
  d.findKey(key) >= 0

func `[]`*(d: PdfDict, key: string): lent PdfObject =
  ## Borrows the value for `key`. Raises `KeyError` if the key is absent.
  let i = d.findKey(key)
  if i < 0:
    raise newException(KeyError, "missing PDF dictionary key: " & key)
  else:
    result = d.entries[i].value

proc `[]=`*(d: var PdfDict, key: string, value: sink PdfObject) =
  ## Replaces a value in place or appends an entry for a new key.
  let i = d.findKey(key)
  if i >= 0:
    d.entries[i].value = value
  else:
    d.entries.add (key, value)

func repeatsKey(entries: openArray[DictEntry]): bool =
  ## Compares every key with all before it, which suits a few entries only.
  result = false
  for i in 1 ..< entries.len:
    for earlier in 0 ..< i:
      if entries[earlier].key == entries[i].key:
        return true

func mergeRepeats(entries: sink seq[DictEntry]): seq[DictEntry] =
  ## Gives each key its first position and its last value.
  var order = toSeq(0 ..< entries.len)
  # The sort is stable, so pairs with equal keys stay in input order.
  order.sort do(a, b: int) -> int:
    cmp(entries[a].key, entries[b].key)

  # Store one-based positions so zero marks pairs that do not survive.
  var lastPositions = newSeq[int](entries.len)
  var first = 0
  for i, position in order:
    if entries[order[first]].key != entries[position].key:
      first = i
    lastPositions[order[first]] = position + 1

  var count = 0
  for last in lastPositions:
    count += ord(last != 0)
  result = newSeqOfCap[DictEntry](count)
  for position, last in lastPositions:
    if last != 0:
      result.add (move(entries[position].key), move(entries[last - 1].value))

func initPdfDict*(entries: sink seq[tuple[key: string, value: PdfObject]]): PdfDict =
  ## Builds a dictionary from raw keys and values. A repeated key keeps its first
  ## position and its last value. Takes ownership when the caller no longer needs
  ## `entries`. Takes O(n log n) time for bounded key lengths.
  const FewEntries = 16 # Up to here comparing all keys costs less than sorting them.
  if entries.len <= FewEntries and not entries.repeatsKey:
    result = PdfDict(entries: entries)
  else:
    result = PdfDict(entries: mergeRepeats(entries))

func getOrDefault*(d: PdfDict, key: string, default = PdfObject()): PdfObject =
  ## Returns the value for `key`, or `default` if it is absent.
  let i = d.findKey(key)
  if i >= 0:
    result = d.entries[i].value
  else:
    result = default

proc del*(d: var PdfDict, key: string) =
  ## Removes `key` if present, preserving the order of the other entries.
  let i = d.findKey(key)
  if i >= 0:
    d.entries.delete(i)

iterator pairs*(d: PdfDict): (string, lent PdfObject) =
  ## Iterates over raw keys and their values in insertion order.
  for entry in d.entries:
    yield (entry.key, entry.value)

iterator mpairs*(d: var PdfDict): (string, var PdfObject) =
  ## Iterates over raw keys and their values, which can be changed in place.
  for entry in d.entries.mitems:
    yield (entry.key, entry.value)

func `==`*(a, b: PdfObject): bool {.raises: [].}

func `==`*(a, b: PdfObject): bool =
  ## Compares kind and content recursively, including dictionary key order.
  if a.kind != b.kind:
    result = false
  else:
    case a.kind
    of pkNull:
      result = true
    of pkBool:
      result = a.boolVal == b.boolVal
    of pkInt:
      result = a.intVal == b.intVal
    of pkReal:
      result = a.realVal == b.realVal
    of pkName:
      result = a.nameVal == b.nameVal
    of pkString:
      result = a.strVal == b.strVal
    of pkArray:
      result = a.arrayVal == b.arrayVal
    of pkDict:
      result = a.dictVal.entries == b.dictVal.entries
    of pkStream:
      result =
        a.streamDict.entries == b.streamDict.entries and a.streamData == b.streamData
    of pkRef:
      result = a.refVal == b.refVal
