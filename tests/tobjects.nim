## Runs alone: measures dictionary construction growth using the monotonic clock.
## With the object model absent, the public `toPdf` overloads fail to compile.
## Disabling key matching, membership, lookup, replacement, fallback, deletion,
## or the kind check breaks the corresponding dictionary or equality assertions.
## Restoring borrowed constructor parameters breaks the corresponding storage checks.
## Building the bulk dictionary with repeated `[]=` breaks the growth check.
## Ignoring key order in the sort, starting a new run for each pair, or keeping
## every position breaks bulk construction.
## Restoring radix grouping breaks the long-key allocation bound. Restoring the
## borrowed bulk constructor breaks the last value's storage check.
## Copying a key in bulk construction, not moving it, breaks the key's storage check.
## Without `==` or `$` for `PdfName` the name checks fail to compile.
##
## Seen to fail, for how work grows, with comparing all keys of a large dictionary: the growth
## check; an allocation for each byte of the first key: the long-key check.

import std/[algorithm, assertions, importutils, monotimes, strutils, times]
import nimPDFio

proc checkMoves() =
  block stringStorage:
    var bytes = newString(16)
    bytes[0] = 'A'
    let storage = addr bytes[0]
    let obj = toPdf(bytes)
    doAssert addr(obj.strVal[0]) == storage, "toPdf copied the string"

  block nameStorage:
    var bytes = newString(16)
    bytes[0] = 'A'
    var name = PdfName(bytes)
    let storage = addr string(name)[0]
    let obj = toPdf(name)
    doAssert addr(string(obj.nameVal)[0]) == storage, "toPdf copied the name"

  block arrayStorage:
    var values = @[toPdf(42)]
    let storage = addr values[0]
    let obj = toPdf(values)
    doAssert addr(obj.arrayVal[0]) == storage, "toPdf copied the array"

  block dictStorage:
    var dict: PdfDict
    dict["Key"] = toPdf(42)
    let storage = addr dict["Key"]
    let obj = toPdf(dict)
    doAssert addr(obj.dictVal["Key"]) == storage, "toPdf copied the dictionary"

  block streamStorage:
    var dict: PdfDict
    dict["Key"] = toPdf(42)
    let entry = addr dict["Key"]
    var data = newString(1_000_000)
    let storage = addr data[0]
    let obj = toPdf(dict, data)
    doAssert addr(obj.streamData[0]) == storage, "toPdf copied the stream data"
    doAssert addr(obj.streamDict["Key"]) == entry, "toPdf copied the stream dictionary"

proc checkBulkDict() =
  let entries = @[
    ("B", toPdf("first")),
    ("", toPdf(1)),
    ("B\0", toPdf(2)),
    ("B", toPdf("second")),
    ("B\0\xFF", toPdf(3)),
    ("A", toPdf(4)),
    ("", toPdf(5)),
    ("B", toPdf("last")),
    ("B\0", toPdf(6)),
  ]
  let dict = initPdfDict(entries)
  var scanned: PdfDict
  for key, value in entries.items:
    scanned[key] = value
  doAssert toPdf(dict) == toPdf(scanned), "bulk dictionary changed key order or values"
  doAssert initPdfDict(@[]).len == 0, "no pairs must produce an empty dictionary"
  doAssert initPdfDict(@[("", toPdf(1))])[""] == toPdf(1), "a single key must be kept"

proc bulkTime(size: int): int64 =
  var entries = newSeq[tuple[key: string, value: PdfObject]](size)
  for i in 0 ..< size:
    entries[i] = ("Key" & $i, toPdf(i))
  var samples: array[3, int64]
  for sample in samples.mitems:
    let start = getMonoTime()
    let dict = initPdfDict(entries)
    sample = (getMonoTime() - start).inNanoseconds
    doAssert dict.len == size, "bulk dictionary dropped distinct keys"
  samples.sort()
  result = samples[1]

proc pairedKeyAllocations(paddingLen: int): int =
  ## The allocations of building a dictionary of 4,000 keys that pair off, each pair
  ## sharing all but its last byte.
  privateAccess(AllocStats)
  let padding = repeat('x', paddingLen)
  var entries = newSeq[tuple[key: string, value: PdfObject]](4_000)
  for i in 0 ..< entries.len:
    let group = i div 2
    let prefix = $char(group shr 8) & char(group and 255)
    entries[i] = (prefix & padding & char(ord('a') + i mod 2), toPdf(i))
  let before = getAllocStats()
  let dict = initPdfDict(move(entries))
  result = (getAllocStats() - before).allocCount
  doAssert dict.len == 4_000, "bulk dictionary merged keys differing in the last byte"

proc checkBulkMoves() =
  privateAccess PdfDict
  var entries: seq[tuple[key: string, value: PdfObject]] =
    @[("", toPdf(1)), ("A", toPdf(2)), ("", toPdf(newString(16)))]
  # Keys built at run time: copying a literal would share its bytes anyway.
  entries[0].key = newString(16)
  entries[2].key = newString(16)
  let keyStorage = addr entries[0].key[0]
  entries[2].value.strVal[0] = 'A'
  let valueStorage = addr entries[2].value.strVal[0]
  let dict = initPdfDict(entries)
  doAssert addr(dict.entries[0].key[0]) == keyStorage, "initPdfDict copied a key"
  doAssert addr(dict.entries[0].value.strVal[0]) == valueStorage,
    "initPdfDict copied the last value of a repeated key"

proc checkNames() =
  doAssert PdfName("A") == PdfName("A"), "equal names must compare equal"
  doAssert PdfName("A") != PdfName("a"), "names must compare byte for byte"
  doAssert $PdfName("A /#\0") == "A /#\0", "`$` must give the raw bytes"

proc main*() =
  checkMoves()
  checkBulkDict()
  # On the clock, as the comparing of keys is the hot loop. 64 times the keys may take
  # ten times 64 as long; work that grows with the square takes 4096 times.
  let small = bulkTime(1_000)
  let large = bulkTime(64_000)
  doAssert large < 640 * small + 10_000_000,
    "bulk dictionary grew too quickly (64x input): " & $small & " ns vs " & $large &
      " ns"
  # Grouping keys byte by byte would allocate for each byte that two of them share.
  let shortKeys = pairedKeyAllocations(0)
  let longKeys = pairedKeyAllocations(997)
  doAssert longKeys <= shortKeys + 100,
    "long paired keys took more work: " & $shortKeys & " and " & $longKeys &
      " allocations"
  checkBulkMoves()
  checkNames()
  block conversions:
    doAssert toPdf() == PdfObject(kind: pkNull)
    doAssert toPdf(true) == PdfObject(kind: pkBool, boolVal: true)
    doAssert toPdf(high(int64)) == PdfObject(kind: pkInt, intVal: high(int64))
    doAssert toPdf(3.25) == PdfObject(kind: pkReal, realVal: 3.25)
    doAssert toPdf(PdfName("A")) == PdfObject(kind: pkName, nameVal: PdfName("A"))
    doAssert toPdf("A\0") == PdfObject(kind: pkString, strVal: "A\0")
    let r = PdfRef(num: 42, gen: 3)
    doAssert toPdf(r) == PdfObject(kind: pkRef, refVal: r)
    doAssert toPdf(@[toPdf(r)]) == PdfObject(kind: pkArray, arrayVal: @[toPdf(r)])
    var d: PdfDict
    d["A"] = toPdf(r)
    doAssert toPdf(d) == PdfObject(kind: pkDict, dictVal: d)
    doAssert toPdf(d, "\0") == PdfObject(
      kind: pkStream, streamDict: d, streamData: "\0"
    )
    doAssert default(PdfObject).kind == pkNull

  block dictionary:
    var d: PdfDict
    doAssert d.len == 0
    doAssertRaises KeyError:
      discard d["missing"]
    doAssert d.getOrDefault("missing", toPdf(9)) == toPdf(9), "missing key fallback"
    doAssert d.getOrDefault("missing") == toPdf()
    d["Z"] = toPdf(1)
    d["A"] = toPdf(2)
    d["Z"] = toPdf(3)
    d["M"] = toPdf(4)
    doAssert d.len == 3, "replacing a key must keep the length"
    doAssert d["Z"] == toPdf(3), "replaced key must return its new value"
    doAssert d["A"] == toPdf(2), "lookup must match the requested key"
    doAssert "A" in d and "a" notin d, "membership must match case"
    doAssert d.getOrDefault("A", toPdf(9)) == toPdf(2), "present key must beat fallback"

    d.del("missing")
    doAssert d.len == 3, "deleting a missing key must leave the dictionary unchanged"
    d.del("Z")
    doAssert d.len == 2 and "Z" notin d, "delete must remove a present key"
    d["Z"] = toPdf(5)
    var keys: seq[string]
    var values: seq[PdfObject]
    for key, value in d:
      keys.add key
      values.add value
    doAssert keys == @["A", "M", "Z"],
      "delete and reinsert must preserve insertion order"
    doAssert values == @[toPdf(2), toPdf(4), toPdf(5)]

  block equality:
    doAssert toPdf() != toPdf(false), "different kinds must compare unequal"
    doAssert toPdf(true) != toPdf(false)
    doAssert toPdf(2) != toPdf(3)
    doAssert toPdf(2) != toPdf(2.0)
    doAssert toPdf(2.0) != toPdf(2.5)
    doAssert toPdf(PdfName("A")) != toPdf(PdfName("B"))
    doAssert toPdf("A") != toPdf("B")
    doAssert toPdf(PdfRef(num: 1)) != toPdf(PdfRef(num: 1, gen: 1))
    doAssert toPdf(@[toPdf(1)]) != toPdf(@[toPdf(2)])

    var a, b: PdfDict
    a["Z"] = toPdf(1)
    a["A"] = toPdf(2)
    b["A"] = toPdf(2)
    b["Z"] = toPdf(1)
    doAssert toPdf(a) != toPdf(b), "dictionary key order must count"
    b = a
    b["A"] = toPdf(3)
    doAssert toPdf(a) != toPdf(b), "dictionary values must count"
    b = a
    b.del("A")
    b["B"] = toPdf(2)
    doAssert toPdf(a) != toPdf(b), "dictionary keys must count"
    b.del("B")
    doAssert toPdf(a) != toPdf(b), "dictionary length must count"
    doAssert toPdf(a, "A") != toPdf(b, "A")
    doAssert toPdf(a, "A") != toPdf(a, "B")

  block valueOwnership:
    var child: PdfDict
    child["N"] = toPdf(1)
    var source = @[toPdf(child)]
    var original = toPdf(source)
    let snapshot = original
    child["N"] = toPdf(2)
    source[0] = toPdf(child)
    original.arrayVal[0].dictVal["N"] = toPdf(3)
    doAssert snapshot.arrayVal[0].dictVal["N"] == toPdf(1)
    doAssert source[0].dictVal["N"] == toPdf(2)
    doAssert original.arrayVal[0].dictVal["N"] == toPdf(3)

when isMainModule:
  main()
