## Fuzz target for `nimPDFio/inflate`: any bytes, decoded into a fixed buffer and into
## a growing sequence of the same limit, must agree. `tests/tinflate.nim` runs the same
## checks on fixed seeds. Needs clang; from the root of the repository:
##
##   nim c tests/fuzz/finflate.nim
##   bin/finflate -max_len=65536 -max_total_time=60

import std/assertions
import nimPDFio/inflate

proc checkGrowing*(src: openArray[byte], limit: Natural, raw: bool) {.raises: [].} =
  ## Checks the growing form against the fixed one, which `tinflate` holds to a frozen
  ## reference. They differ only where the output stops inside a match or a stored
  ## block: the fixed form writes nothing of it, the growing form what there is.
  var buf = newSeq[byte](limit)
  let fixed =
    if raw:
      inflateRawInto(src, buf)
    else:
      inflateInto(src, buf)
  let grown =
    if raw:
      inflateRaw(src, limit)
    else:
      inflate(src, limit)
  doAssert grown.data.len in fixed.written .. limit
  doAssert grown.data.capacity <= 2 * grown.data.len + 1024, "holds too much memory"
  doAssert grown.used in fixed.used .. src.len
  for i in 0 ..< fixed.written:
    doAssert grown.data[i] == buf[i]
  case fixed.status
  of isTooShort:
    # shorter than the limit is a success here, so bytes after it are named
    let trailing = not raw and fixed.used < src.len
    doAssert grown.status == (if trailing: isTrailing else: isOk)
  of isTooLong:
    # a stored block that claims more than the limit may be cut before it
    if grown.status == isTruncated:
      doAssert grown.used == src.len
    else:
      doAssert grown.status == isTooLong and grown.data.len == limit
  else:
    doAssert grown.status == fixed.status
  if fixed.status notin {isTooLong, isTruncated}:
    doAssert grown.data.len == fixed.written and grown.used == fixed.used

proc exercise*(src: openArray[byte]) {.raises: [].} =
  ## Runs `src` as zlib and as raw deflate, under a limit it often passes and under one
  ## it seldom does.
  for raw in [false, true]:
    checkGrowing(src, src.len mod 4096, raw)
    checkGrowing(src, 32768, raw)

when isMainModule:
  proc initialize(
      argc: ptr cint, argv: ptr cstringArray
  ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
    {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
    result = 0

  proc testOneInput(
      data: ptr UncheckedArray[byte], size: csize_t
  ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
    exercise(data.toOpenArray(0, int(size) - 1))
    result = 0
