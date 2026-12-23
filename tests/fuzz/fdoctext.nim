## Checks UTF-8 output and PDF date round trips on arbitrary input.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, unicode]
import nimPDFio/[limits, objects, textstring]

const DocTextSeeds* = [
  "", "\0\xad\x9f\xff", "A\efrCA\eB", "A\eprice 100\eB", "\xe2\x82A", "\xd8\0\xe0\0",
  "\0\xd8\0\xe0", "2024", "D:20240229150607Z", "D:20240229150607+05:30",
  "D:20240229150607-2359", "20240229150607Z00'00'",
]

proc checkDate(input: string) {.raises: [].} =
  var date: PdfDate
  try:
    date = parsePdfDate(input)
  except PdfSyntaxError:
    return
  try:
    doAssert parsePdfDate(formatPdfDate(date)) == date, "PDF date changed on round trip"
  except PdfError as error:
    doAssert false, "PDF date failed to round trip: " & error.msg

proc checkDocText*(data: string) {.raises: [].} =
  ## Checks arbitrary bytes with no added mark and with each Unicode mark.
  for mark in ["", "\xef\xbb\xbf", "\xfe\xff", "\xff\xfe"]:
    let input = mark & data
    doAssert decodeTextString(input).text.validateUtf8() == -1,
      "decoder emitted invalid UTF-8"
    checkDate(input)

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in DocTextSeeds:
      writeFile(corpus / ("doctext-" & $i), seed)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      var input = newString(int(len))
      for i in 0 ..< input.len:
        input[i] = char(data[i])
      checkDocText(input)
      result = 0
