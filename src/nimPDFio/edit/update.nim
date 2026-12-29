## Writes new and changed objects behind the bytes of a file, which stay as they are, and
## marks others as deleted.
## The changed file is the old bytes followed by what `take` returns.

import std/[algorithm, tables]
import checksums/md5
import ../[fileend, limits, objects, reader, serialize]
import ../write/filelines
from ../xref import refuse

const MaxNum = 8_388_606
  # /Size is one more, and some programs lose a file with a larger one.

type
  Row = object ## What the new table says of one object.
    offset: int64
      ## Where the object lies, or `Reserved`. For a free one the number of the next free
      ## object, which `finish` fills in.
    gen: uint16
    isFree: bool

  PdfUpdate* = object
    ## New, changed and deleted objects behind an open file, and the pending bytes that
    ## hold them.
    ## Construct with `initPdfUpdate`, and append each chunk that `take` returns to the
    ## file, in order. It keeps no reference to the reader.
    ## An operation on an update that has not been initialized raises `AssertionDefect`.
    pending: string
    taken: int64 ## Where `pending` starts, counted from the header of the file.
    known: seq[PdfRef] ## The objects of the file, ascending by number.
    rows: Table[int32, Row] ## Every number that was written, reserved or deleted here.
    highest: int32 ## The highest number used, or claimed by the file.
    firstFree: int32 ## Where the file's own chain of free objects starts, or 0.
    maxObjects: int
    trailer: PdfDict ## What the new trailer repeats.
    prev: int64
    digest: MD5Context ## Of the bytes taken. Not kept for a file without `/ID`.
    changed: bool ## Until then `take` gives nothing.
    finished: bool

func claimedNum(trailer: PdfDict): int32 =
  ## The highest object number that `/Size` speaks of, or 0 when it cannot be right.
  let size = trailer.getOrDefault("Size")
  result = 0
  if size.kind == pkInt:
    if size.intVal in 1'i64 .. MaxNum + 1:
      result = int32(size.intVal - 1)

proc initPdfUpdate*(r: PdfReader): PdfUpdate =
  ## Starts an update behind the file that `r` holds. The kind of table that ends the
  ## file must be a classic one, also when a hybrid file adds a stream to it.
  ## Raises `PdfUnsupportedError` for a file whose newest table is a stream, for one
  ## whose tables had to be rebuilt, and for one that is protected.
  ## A wrong table can come to light only when an object is loaded. So load what the
  ## changes need before: the update does not hear of what `r` finds out later.
  let old = r.fileEnd
  if old.rebuilt:
    refuse("an update of a file whose cross-reference table had to be rebuilt")
  if old.kind == ptStream:
    refuse("an update of a file whose newest cross-reference table is a stream")
  if old.trailer.getOrDefault("Encrypt").kind != pkNull:
    refuse("an update of a protected file")
  result = PdfUpdate(
    taken: old.length - old.base,
    known: r.refs,
    highest: max(old.highestNum, old.trailer.claimedNum),
    firstFree: old.firstFree,
    maxObjects: r.limits.maxObjects,
    trailer: old.trailer,
    prev: old.tablePosition - old.base,
  )
  for key in TableKeys:
    result.trailer.del(key)
  result.digest.md5Init()
  if r.bytes[^1] notin {'\n', '\r'}:
    result.pending = "\n"

proc requireInitialized(u: PdfUpdate) {.inline.} =
  doAssert u.taken != 0, "PDF update not initialized"

proc requireOpen(u: PdfUpdate) {.inline.} =
  u.requireInitialized()
  doAssert not u.finished, "PDF update already finished"

func knows(u: PdfUpdate, at: PdfRef): bool =
  ## Checks that the file or the update has an object of this number and generation, and
  ## that it was not deleted here.
  if at.num in u.rows:
    let row = u.rows[at.num]
    result = not row.isFree and row.gen == at.gen
  else:
    let i = u.known.binarySearch(at.num) do(known: PdfRef, num: int32) -> int:
      cmp(known.num, num)
    result = false
    if i >= 0:
      result = u.known[i].gen == at.gen

proc requireNum(num: int64) =
  if num > MaxNum:
    raise newException(
      PdfValueError, "PDF object number " & $num & " is higher than " & $MaxNum
    )

proc requireKnown(u: PdfUpdate, at: PdfRef, purpose: string) =
  if not u.knows(at):
    raise newException(
      PdfValueError, "no PDF object " & $at.num & " " & $at.gen & " to " & purpose
    )
  requireNum(at.num)

proc nextRef(u: PdfUpdate): PdfRef =
  ## The reference for a new object. Its number is not taken yet.
  # A file opened with a higher limit can hold the highest number there is.
  let num = int64(u.highest) + 1
  requireNum(num)
  if num > u.maxObjects:
    raise limitError("maxObjects")
  result = PdfRef(num: int32(num))

proc write(u: var PdfUpdate, at: PdfRef, o: PdfObject) =
  let start = u.pending.len
  u.pending.addIndirect(at, o)
  u.rows[at.num] = Row(offset: u.taken + start, gen: at.gen)
  u.highest = max(u.highest, at.num)
  u.changed = true

proc reserve*(u: var PdfUpdate): PdfRef =
  ## Allocates a generation-zero reference to write later with `put`. No number that
  ## the file uses or used is given out again.
  ## Raises `PdfValueError` past the number 8,388,606, and `PdfLimitError` past the
  ## `maxObjects` that the file was opened with. Reserving after `finish` is a
  ## programming error.
  u.requireOpen()
  result = u.nextRef()
  u.rows[result.num] = Row(offset: Reserved, gen: result.gen)
  u.highest = result.num

proc put*(u: var PdfUpdate, at: PdfRef, o: PdfObject) =
  ## Replaces an object of the file, or writes one that `reserve` or `add` gave out. It
  ## keeps its number and its generation. The last `put` of an object counts, but the
  ## bytes of each stay in the update.
  ## Raises `PdfValueError`, with nothing written, for an object that neither the file
  ## nor the update has, for one that was deleted, for a number past 8,388,606, and for a
  ## value that cannot be written. Writing after `finish` is a programming error.
  u.requireOpen()
  u.requireKnown(at, "replace")
  u.write(at, o)

proc add*(u: var PdfUpdate, o: PdfObject): PdfRef =
  ## Writes a new object. On an error its number remains available.
  ## Raises as `reserve` does, and `PdfValueError` for a value that cannot be written.
  ## Writing after `finish` is a programming error.
  u.requireOpen()
  result = u.nextRef()
  u.write(result, o)

proc delete*(u: var PdfUpdate, at: PdfRef) =
  ## Takes out an object of the file, or one that `reserve` or `add` gave out. Its number
  ## is not given out again, and references to it read as null: they are not looked for,
  ## so a page has to leave `/Kids` and `/Count` of the page tree as well. Without the root
  ## of that tree a file has no pages. An information dictionary that the trailer names
  ## also leaves the trailer.
  ## This hides nothing: the bytes of the object stay in the file, and some programs
  ## search for them when it is still referred to.
  ## Raises `PdfValueError`, with nothing changed, for an object that neither the file nor
  ## the update has, for one that is deleted already, for a number past 8,388,606, and for
  ## the object that `/Root` of the trailer names, which the trailer cannot do without.
  ## Nothing else is looked at: whether the file still has a catalog is for the caller to
  ## see, as `put` can take it away as well.
  ## Deleting after `finish` is a programming error.
  u.requireOpen()
  u.requireKnown(at, "delete")
  if u.trailer.getOrDefault("Root") == toPdf(at):
    raise newException(
      PdfValueError, "PDF object " & $at.num & " " & $at.gen & " is the catalog"
    )
  # An object made here changed the file when it was written, and never did if it was not.
  if at.num notin u.rows:
    u.changed = true
  # Entries of the highest generation are never used again, so there it stays.
  let gen =
    if at.gen == high(uint16):
      at.gen
    else:
      at.gen + 1
  # One made here gets a free entry too. Without it the highest number would be missing
  # from the table, and qpdf warns when `/Size` is not one more than that.
  u.rows[at.num] = Row(gen: gen, isFree: true)
  if u.trailer.getOrDefault("Info") == toPdf(at):
    u.trailer.del("Info")

func hasIdentity(u: PdfUpdate): bool =
  let id = u.trailer.getOrDefault("ID")
  result = false
  if id.kind == pkArray:
    result = id.arrayVal.len > 0

proc digestPending(u: var PdfUpdate) =
  if u.hasIdentity:
    u.digest.md5Update(u.pending.toOpenArrayByte(0, u.pending.high))

proc take*(u: var PdfUpdate): string =
  ## Transfers all bytes since the previous call. Take once more after `finish` to
  ## collect the table and the trailer. Empty as long as nothing was changed.
  u.requireInitialized()
  result = ""
  if u.changed:
    if not u.finished:
      u.digestPending()
    u.taken += u.pending.len
    result = move(u.pending)

proc linkFree(u: var PdfUpdate, nums: var seq[int32]) =
  ## Puts the objects deleted here at the head of the file's chain of free objects: 0
  ## leads to the first, each to the next, and the last to where the chain started before.
  ## `nums` are the numbers in `rows`, ascending, and gets the 0.
  # The format asks for this chain, and that a table lists what changed. So the table must
  # have the objects deleted here and object 0, which now leads elsewhere. It need not
  # repeat the file's older free objects: their entries hold through `/Prev`, and none of
  # them changes, as only the head of the chain moves. Without a deletion nothing is said.
  # qpdf 11.3, MuPDF 1.21 and Poppler 22.12 do not follow the chain. They read files just
  # the same where it leaves out the older ones, lacks object 0 or goes in a circle.
  var next = u.firstFree
  for i in countdown(nums.high, 0):
    let num = nums[i]
    if u.rows[num].isFree:
      u.rows[num].offset = next
      next = num
  if next != u.firstFree:
    u.rows[0] = Row(offset: next, gen: high(uint16), isFree: true)
    nums.insert(0'i32, 0)

proc addRows(u: var PdfUpdate, nums: seq[int32]) =
  ## Writes the rows of these objects, each run of numbers as one subsection.
  if nums.len == 0:
    u.pending.addSubsection(0, 0)
  var first = 0
  while first < nums.len:
    var next = first + 1
    while next < nums.len and nums[next] == nums[next - 1] + 1:
      inc next
    u.pending.addSubsection(nums[first], next - first)
    for num in nums.toOpenArray(first, next - 1):
      let row = u.rows[num]
      u.pending.addRow(row.offset, row.gen, if row.isFree: 'f' else: 'n')
    first = next

proc renewIdentity(u: var PdfUpdate, trailer: string) =
  ## Keeps the first half of `/ID`. The second becomes the MD5 of all new bytes up to the
  ## trailer, and of `trailer`, which still has the old second half.
  if u.hasIdentity:
    u.digestPending()
    u.digest.md5Update(trailer.toOpenArrayByte(0, trailer.high))
    var sum: MD5Digest
    u.digest.md5Final(sum)
    var current = newString(sum.len)
    for i, b in sum:
      current[i] = char(b)
    u.trailer["ID"] = toPdf(@[u.trailer["ID"].arrayVal[0], toPdf(current)])

proc finish*(u: var PdfUpdate, info = PdfRef()) =
  ## Appends a classic cross-reference table of the objects written or deleted, and a
  ## trailer that repeats the entries of the file's newest one. The first half of `/ID`
  ## stays, and the second is made from the new bytes, so the same changes give the same
  ## bytes. A file without `/ID` gets none. Writes nothing at all when nothing changed.
  ## `info` is for a file that has no information dictionary. If its trailer names one,
  ## `info` takes the place of that.
  ## Raises `PdfValueError`, with nothing written, for unwritten objects, an unknown
  ## `info` and object offsets exceeding ten digits. Only `take` may follow success.
  u.requireOpen()
  var nums = newSeqOfCap[int32](u.rows.len)
  for num, row in u.rows:
    requireRow(num, row.offset)
    nums.add num
  if info.num != 0:
    if not u.knows(info):
      raise newException(PdfValueError, "unknown PDF trailer reference")
    if u.trailer.getOrDefault("Info") != toPdf(info):
      u.trailer["Info"] = toPdf(info)
      u.changed = true
  # Without a change, `take` gives out nothing of what follows.
  nums.sort()
  u.trailer["Size"] = toPdf(int64(u.highest) + 1)
  u.trailer["Prev"] = toPdf(u.prev)
  var trailer = ""
  trailer.addPdf(toPdf(u.trailer))
  let table = u.taken + u.pending.len
  u.linkFree(nums)
  u.pending.addTableStart()
  u.addRows(nums)
  u.renewIdentity(trailer)
  trailer.setLen(0)
  trailer.addPdf(toPdf(u.trailer))
  u.pending.addTableEnd(trailer, table)
  u.finished = true
