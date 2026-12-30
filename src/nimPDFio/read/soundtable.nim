## Finds the table of a file that does not say where it is, among those a scan met.

import std/[sequtils, sets]
import ../[limits, objects, streamdata, xref]

const
  MaxTries = 64 ## How many tables are read in search of a sound one.
  LaterShare = 8
    ## What part of `maxDecodedStreamBytes` each table after the first may take. Many
    ## small ones that unpack to the whole limit would otherwise take long.

type TableMark* = object ## A cross-reference table as a scan sees it, by its trailer.
  start*: int
    ## The position of `xref`, or of the header of a stream. -1 for a trailer without one:
    ## no table can be read there.
  older: array[2, int64] ## What `/Prev` and `/XRefStm` give, or 0.

func initTableMark*(start: int, trailer: PdfDict): TableMark =
  ## The table at `start`, whose trailer or stream dictionary is `trailer`.
  func offset(key: string): int64 =
    let value = trailer.getOrDefault(key)
    if value.kind == pkInt: value.intVal else: 0

  TableMark(start: start, older: [offset("Prev"), offset("XRefStm")])

func namedTables(data: string, base: int, marks: openArray[TableMark]): HashSet[int] =
  ## Where the tables stand that another one names.
  result = initHashSet[int]()
  for mark in marks:
    for offset in mark.older:
      if offset > 0 and offset < data.len - base:
        # `readChain` allows blanks before a table.
        let start = base + int(offset)
        let place = afterTrivia(data, start, min(data.len, start + MaxGap + 1))
        if place != mark.start:
          result.incl place

proc isSound(
    table: XrefTable, data: string, objectCount: int, limits: PdfLimits
): bool =
  ## Checks that `/Root` is in use, and that more than half of the entries for objects in
  ## the file lead to their own object.
  let root = table.trailer.getOrDefault("Root")
  result = false
  if root.kind == pkRef:
    let entry = table.entryOf(root.refVal.num)
    result = entry.inUse and entry.gen == int64(root.refVal.gen)
  if result:
    let placed = table.entries.countIt(it.isPlaced)
    # Each right entry needs an object of its own, so a table that claims millions in a
    # small file is not gone through.
    result = placed > 0 and placed div 2 < objectCount
    var wrong = 0
    for entry in table.entries:
      if result and entry.isPlaced:
        let there = objectAt(data, table.base, entry.offset, limits)
        if there.num != entry.num or there.gen != entry.gen:
          inc wrong
          result = wrong < placed - wrong

proc findTable*(
    data: string,
    base: int,
    marks: openArray[TableMark],
    objectCount: int,
    limits: PdfLimits,
): XrefTable =
  ## Reads the last sound table that no other names by `/Prev` or `/XRefStm`, with those it
  ## names. Its `start` is -1 when there is none. `marks` are in the order of the file,
  ## which has `objectCount` object headers, and offsets count from `base`.
  ##
  ## A table is sound when it and all it names can be read, its `/Root` is in use, and more
  ## than half of its entries for objects in the file lead to their own object. No object
  ## stream is opened to tell. Gives up after 64 tables, and once those read held more than
  ## `maxObjects` entries together.
  result = XrefTable(base: base)
  let named = namedTables(data, base, marks)
  var limits = limits
  var tries = 0
  var rows = 0 # Of all tables read, as small ones can all name the same large one.
  var i = marks.high
  while i >= 0 and result.start < 0 and tries < MaxTries and rows <= limits.maxObjects:
    if marks[i].start notin named:
      inc tries
      var table = XrefTable(base: base)
      var isRead = true
      try:
        table.readChain(data, marks[i].start, limits)
      except PdfSyntaxError, PdfLimitError, PdfUnsupportedError:
        isRead = false
      rows += table.entries.len + table.superseded.len
      if isRead and table.isSound(data, objectCount, limits):
        result = move(table)
      if tries == 1:
        limits.maxDecodedStreamBytes = limits.maxDecodedStreamBytes div LaterShare
    dec i
