## Keeps the colour spaces a reference leads to, so that each is read and converted once.
## What could not be read is kept as a `Refusal`, what its error said, as the reader keeps
## it for an object that it could not read. One written in place is kept with the
## resources it stands in.

import std/[deques, hashes, options, tables, typetraits]
import ../[limits, objects]
from ./color import ColorSpace

type
  SpacePlace* = object ## How one resource dictionary chose a colour space.
    id*: PdfRef ## The reference that was chosen. Its number is 0 when `name` counts.
    name*: string ## The name among the resources.

  RefusalKind = enum
    rfSyntax
    rfUnsupported
    rfLimit

  Refusal* = object
    ## What is kept of an error: its kind, its words and its one field. The error itself
    ## is not kept, as raising it twice would hand two callers the same object.
    message: string
    case kind: RefusalKind
    of rfSyntax:
      offset: int
    of rfUnsupported:
      feature: string
    of rfLimit:
      limit: string

  KeptSpace* = object ## What reading a colour space gave: a space or an error.
    model*: ref ColorSpace ## Nil for an error. Shared with all who chose the space.
    adjusted*: bool ## Something was repaired or approximated.
    refusal: Refusal

  Entry = object
    kept: KeptSpace
    bytes: int

  ReadState* = ref object
    ## Stands for one reader between two corrections of its table: what was read under
    ## one of them holds for as long as the reader still has it.

  SpaceCache* = object ## The colour spaces a reference leads to, kept for one file.
    entries: Table[PdfRef, Entry]
    order: Deque[PdfRef] # The oldest first.
    bytes: int
    most: int ## The entries that the table has had room for since it was made.
    state: ReadState

func refusal*(error: ref PdfSyntaxError): Refusal =
  ## Returns what `raiseRefusal` needs to raise an error like this one.
  Refusal(kind: rfSyntax, message: error.msg, offset: error.offset)

func refusal*(error: ref PdfUnsupportedError): Refusal =
  ## Returns what `raiseRefusal` needs to raise an error like this one.
  Refusal(kind: rfUnsupported, message: error.msg, feature: error.feature)

func refusal*(error: ref PdfLimitError): Refusal =
  ## Returns what `raiseRefusal` needs to raise an error like this one.
  Refusal(kind: rfLimit, message: error.msg, limit: error.limit)

func refused*(
    error: ref PdfSyntaxError | ref PdfUnsupportedError | ref PdfLimitError
): KeptSpace =
  ## Keeps the error in place of a space.
  KeptSpace(refusal: refusal(error))

proc raiseRefusal*(refusal: Refusal) {.noreturn.} =
  ## Raises a new error of the kind, with the words and the field, of the one that
  ## `refusal` was made from. Each call raises an error of its own, so that a caller who
  ## holds one, or changes it, leaves the next caller's alone.
  case refusal.kind
  of rfSyntax:
    let error = newException(PdfSyntaxError, refusal.message)
    error.offset = refusal.offset
    raise error
  of rfUnsupported:
    let error = newException(PdfUnsupportedError, refusal.message)
    error.feature = refusal.feature
    raise error
  of rfLimit:
    let error = newException(PdfLimitError, refusal.message)
    error.limit = refusal.limit
    raise error

proc raiseRefusal*(kept: KeptSpace) {.noreturn.} =
  ## Raises the error that was kept in place of a space, with its kind and words.
  raiseRefusal(kept.refusal)

func bytesBehind[T](value: T): int {.raises: [].} =
  ## The memory that a value refers to, without its own size. Goes through every field, so
  ## that whatever palettes and tables a colour space comes to hold are counted.
  result = 0
  when T is string:
    result = value.len
  elif T is seq:
    result = value.len * sizeof(typeof(value[0]))
    when not supportsCopyMem(typeof(value[0])):
      for element in value:
        result += bytesBehind(element)
  elif T is object | tuple:
    for field in fields(value):
      result += bytesBehind(field)

func heldBytes*(space: ColorSpace): int =
  ## Estimates the memory that a space takes beside its own size: nothing for a device
  ## space or a calibrated one.
  bytesBehind(space)

func cost*(kept: KeptSpace): int =
  ## Estimates the memory that keeping this takes.
  const
    Slot = sizeof(tuple[hash: Hash, key: PdfRef, value: Entry])
    # The table and the queue allocate up to four places an entry.
    Fixed = 4 * (Slot + sizeof(PdfRef))
  result = Fixed + bytesBehind(kept.refusal)
  if kept.model != nil:
    result += sizeof(ColorSpace) + heldBytes(kept.model[])

func bytes*(c: SpaceCache): int {.inline.} =
  ## Returns the sum of what the kept spaces cost.
  c.bytes

func initSpaceCache*(): SpaceCache =
  ## An empty one, for a reader that was just opened.
  SpaceCache(state: ReadState())

func state*(c: SpaceCache): ReadState {.inline.} =
  ## Returns what `forget` replaces. What was read under another one is out of date.
  c.state

func find*(c: SpaceCache, id: PdfRef): Option[KeptSpace] =
  ## Returns what is kept for the reference.
  result = none(KeptSpace)
  c.entries.withValue(id, entry):
    result = some(entry.kept)

func put(c: var SpaceCache, id: PdfRef, entry: sink Entry) =
  if c.entries.len == 0:
    # The default is 64 slots.
    c.entries = initTable[PdfRef, Entry](0)
  c.bytes += entry.bytes
  c.entries[id] = entry
  c.order.addLast id
  c.most = max(c.most, c.order.len)

func shrink(c: var SpaceCache) =
  ## Moves the entries to a table and a queue of their size.
  var smaller = SpaceCache(state: c.state)
  for id in c.order:
    var entry = Entry()
    if c.entries.pop(id, entry):
      smaller.put(id, entry)
  c = smaller

func dropOldest*(c: var SpaceCache, most: int) =
  ## Drops the oldest until all others together cost `most` bytes or less.
  while c.bytes > most and c.order.len > 0:
    var entry = Entry()
    if c.entries.pop(c.order.popFirst(), entry):
      c.bytes -= entry.bytes
  # Their memory does not shrink by itself. A table with room for 3 slots an entry, as it
  # has after it grew, takes the 4 that `cost` counts when a quarter of them is gone.
  if 4 * c.order.len < 3 * c.most:
    c.shrink()

func add*(c: var SpaceCache, id: PdfRef, kept: sink KeptSpace) =
  ## Keeps the outcome for a reference that has none. The caller has seen to the room.
  assert id notin c.entries
  let bytes = cost(kept)
  c.put(id, Entry(kept: kept, bytes: bytes))

func forget*(c: var SpaceCache) =
  ## Drops everything, as the file turned out to say something else.
  c = initSpaceCache()
