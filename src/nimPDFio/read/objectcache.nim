## Keeps the object streams a reader has opened, up to `maxCachedBytes`.
##
## `reader` needs this and so cannot be imported here. The procs are generic for that
## reason: `R` is `PdfReader`, with its table, cache and `lookUp`.

import std/[options, tables]
import ../[limits, objects, xref]
import ../paint/spacecache
import ./[objectstream, unpack]

type Container* = ref object ## An object stream that was opened.
  objects: ObjectStream ## Holds no object when the stream cannot be read.
  error: ref Refusal
    ## A limit or an unsupported filter: each object in the stream raises a new error
    ## from it. Kept, as meeting a limit again can take as long as unpacking the stream.

proc forgetContainers*[R](r: var R) =
  r.containers = default(Table[int32, Container])
  r.containerBytes = 0
  r.lastOpened = nil
  r.lastOpenedNum = 0

proc fill[R](r: var R, container: Container, num: int32) =
  ## Unpacks the object stream `num` into `container`, which stays empty when the stream
  ## cannot be read. What was worked around, or that, is noted.
  let entry = r.table.entryOf(num)
  var isOpen = false
  if entry.isPlaced and entry.gen <= int64(high(uint16)):
    try:
      let at = PdfRef(num: num, gen: uint16(entry.gen))
      let stream = r.withData(at, r.parseWhole(at, r.findBody(at)))
      if stream.kind == pkStream:
        var faults: Faults = {}
        var data = r.unpackStream(stream, keepImage = false, faults).data
        r.unpackedBytes += data.len
        for what in faults:
          r.addNote(what, num)
        let first = wholeNumber(r.lookUp(stream.streamDict.getOrDefault("First")).value)
        if first.isSome and first.get in 0'i64 .. int64(data.len):
          isOpen = true
          container.objects = initObjectStream(move(data), int(first.get), r.limits)
          let count = wholeNumber(r.lookUp(stream.streamDict.getOrDefault("N")).value)
          if count != some(int64(container.objects.count)):
            r.addNote(nkPackedCount, num)
    except PdfSyntaxError:
      discard
  if not isOpen:
    r.addNote(nkObjectUnreadable, num)

proc keep[R](r: var R, num: int32, container: Container) =
  ## Keeps an object stream if `maxCachedBytes` allows. The objects kept so far make room
  ## first, as reading one again costs less, then the oldest colour spaces, and then the
  ## other object streams.
  const Overhead = 256 ## About what the table and the allocator take for one.
  let cap = r.limits.maxCachedBytes
  let size = container.objects.memoryBytes + Overhead
  if size <= cap:
    if size > cap - r.containerBytes - r.keptBytes - r.spaces.bytes:
      r.forgetKept()
    if size > cap - r.containerBytes - r.spaces.bytes:
      r.spaces.dropOldest(cap - r.containerBytes - size)
    if size > cap - r.containerBytes:
      r.forgetContainers()
    r.containers[num] = container
    r.containerBytes += size

proc containerOf[R](r: var R, num: int32): Container {.inline.} =
  ## Returns the object stream `num`, opened at the first call for all of its objects.
  mixin kept
  if r.lastOpenedNum == num and not r.lastOpened.isNil:
    if not r.lastOpened.error.isNil:
      raiseRefusal(r.lastOpened.error[])
    return r.lastOpened
  result = r.containers.getOrDefault(num)
  if result.isNil:
    result = Container()
    r.isOpening = true
    try:
      r.fill(result, num)
    except PdfLimitError as error:
      result.error = kept(error)
    except PdfUnsupportedError as error:
      result.error = kept(error)
    finally:
      r.isOpening = false
    r.keep(num, result)
  r.lastOpened = result
  r.lastOpenedNum = num
  if not result.error.isNil:
    raiseRefusal(result.error[])

proc readPacked*[R](
    r: var R, at: PdfRef
): PdfObject {.inline, gcsafe, raises: [PdfError].} =
  ## Reads an object in use that lies in an object stream. One that cannot be read there
  ## is null and noted.
  mixin entryOf
  let entry = r.entryOf(at)
  let container = r.containerOf(entry.holder)
  var packed = container.objects.read(at.num, entry.offset, r.limits)
  for what in packed.faults:
    r.addNote(what, at.num)
  result = move(packed.value)
