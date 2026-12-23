## Feeds complete in-memory JPEG streams to the header, table and image readers.
##
## Build from the repository root with Clang and libFuzzer.
##
##   nim c --path:src --cc:clang --panics:on --noMain:on -d:jpegChecked \
##     -d:noSignalHandler -d:useMalloc --passC:"-fsanitize=fuzzer,address,undefined" \
##     --passL:"-fsanitize=fuzzer,address,undefined" -o:.scratch/fjpeg tests/fuzz/fjpeg.nim
##
## Copy a few small synthetic .jpg fixtures from tests/data/jpeg to a scratch corpus.
## Run .scratch/fjpeg -max_len=16384 -runs=1000 .scratch/jpeg-corpus.

import nimPDFio/jpeg

const
  MaxSide = 64
  BufferSize = MaxSide * MaxSide * 4

proc probeJpeg*(data: openArray[byte]) {.raises: [].} =
  let opts = JpegOptions(
    output: joRgba,
    maxWidth: MaxSide,
    maxHeight: MaxSide,
    maxSamples: BufferSize,
    maxScans: 32,
  )
  let header = peekJpeg(data, opts)
  var tables: JpegTables
  discard readJpegTables(data, tables)

  var pixels: array[BufferSize + 1, byte]
  pixels[^1] = 0xA5
  let decoded = decodeJpeg(data, pixels.toOpenArray(0, BufferSize - 1), opts)
  doAssert pixels[^1] == 0xA5
  doAssert decoded.written in 0 .. BufferSize
  doAssert decoded.mcus in 0 .. decoded.mcusTotal
  if header.ok:
    doAssert outputChannels(header.info, opts.output) == 4
    let size = outputSize(header.info, opts.output)
    doAssert size in 1 .. BufferSize
    doAssert decoded.mcusTotal == header.mcusTotal
    doAssert decoded.written in [0, size]

when isMainModule:
  proc initialize(): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
    {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
    result = 0

  proc testOneInput(
      data: ptr UncheckedArray[byte], len: int
  ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
    probeJpeg(data.toOpenArray(0, len - 1))
    result = 0
