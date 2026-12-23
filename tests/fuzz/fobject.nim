## Checks object parsing and the stability of the writer's representation.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/assertions
import nimPDFio/[objects, parser, serialize]

proc objectSeeds*(): seq[string] =
  ## Serializes a corpus that covers each kind of value accepted by the parser.
  var dict: PdfDict
  dict["name#"] = toPdf(PdfName("A/B"))
  dict["string"] = toPdf("a(b)\\\0\r\n\xff")
  dict["ref"] = toPdf(PdfRef(num: 42, gen: 17))
  let objects = [
    toPdf(dict),
    toPdf(@[toPdf(), toPdf(false), toPdf(-7), toPdf(-0.5)]),
    toPdf(high(int64)),
    toPdf(PdfRef(num: high(int32), gen: high(uint16))),
  ]
  for value in objects:
    var seed = ""
    seed.addPdf(value)
    result.add seed

proc canonicalObject(s: string): PdfObject {.raises: [].} =
  var pos = 0
  try:
    result = parseObject(s.toOpenArrayByte(0, s.high), pos)
    doAssert pos == s.len, "parser left bytes from the writer"
  except PdfError as error:
    doAssert false, "parser rejected writer output: " & error.msg

proc encode(s: var string, value: PdfObject) =
  # The writer's recursive forward declaration lacks an effect annotation.
  {.cast(raises: [PdfValueError]).}:
    s.addPdf(value)

proc checkObject*(data: openArray[byte], start: int) {.raises: [].} =
  ## A parse must report a PDF error or produce a value whose writable form is stable.
  var pos = start
  var value: PdfObject
  try:
    value = parseObject(data, pos)
  except PdfError:
    doAssert pos == start, "parser advanced on error"
    return
  doAssert pos > start and pos <= data.len, "parser returned an invalid cursor"
  var encoded = ""
  try:
    encode(encoded, value)
  except PdfValueError:
    # The writer has a narrower real-number range than the reader.
    return

  # Serialization rounds reals to six decimal places.
  let canonical = canonicalObject(encoded)
  var encodedAgain = ""
  try:
    encode(encodedAgain, canonical)
  except PdfValueError as error:
    doAssert false, "writer rejected its own output: " & error.msg
  # Object equality also has a recursive forward declaration without an effect.
  {.cast(raises: []).}:
    doAssert canonicalObject(encodedAgain) == canonical,
      "unstable PDF object round trip"

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in objectSeeds():
      writeFile(corpus / ("object-" & $i), seed)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      let size = int(len)
      if size == 0:
        checkObject([], 0)
      else:
        checkObject(data.toOpenArray(0, size - 1), 0)
        if size >= 2:
          let start = (int(data[0]) * 256 + int(data[1])) mod size
          checkObject(data.toOpenArray(0, size - 1), start)
      result = 0
