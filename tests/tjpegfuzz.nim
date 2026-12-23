## Runs the JPEG fuzz target on fixed synthetic seeds and truncated versions.
## Without the JPEG module, compiling this test fails at the decoder import.

import std/os
import nimPDFio/jpeg
import fuzz/fjpeg

const DataDir = currentSourcePath().parentDir / "data" / "jpeg"

static:
  doAssert not declared(Huff)
  doAssert not declared(BitReader)
  doAssert not declared(runScan)
  doAssert not compiles(default(JpegDecoder).planes)
  doAssert not compiles(default(JpegTables).quant)

proc main*() =
  probeJpeg([])
  for name in [
    "grey_1x1_q75", "ycc420_17x33_q75", "progressive_420_7x5", "cmyk_17x9_q50"
  ]:
    let file = readFile(DataDir / (name & ".jpg"))
    var data = newSeq[byte](file.len)
    for i, c in file:
      data[i] = byte(c)
    for size in 0 .. data.len:
      probeJpeg(data.toOpenArray(0, size - 1))

when isMainModule:
  main()
