## Checks the stream decoders on arbitrary bytes: only the errors they document, output within
## the cap, and a decoded result that survives being encoded again.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, strutils]
import nimPDFio/limits
import nimPDFio/codecs/[ascii, runlength]

const OutputCap = 1 shl 16

type
  Decoder* = proc(src: openArray[byte], maxOut: Natural): string {.
    nimcall, raises: [PdfSyntaxError, PdfLimitError]
  .}
  Encoder* = proc(data: string): string {.nimcall, raises: [].}
  Codec* = object
    name*: string
    decode*: Decoder
    encode*: Encoder ## Plain, and written apart from the decoder it checks.

proc hexEncoded*(data: string): string =
  result = data.toHex & ">"

proc ascii85Encoded*(data: string): string =
  result = ""
  for start in countup(0, data.high, 4):
    let count = min(4, data.len - start)
    var group = 0'i64
    for i in 0 ..< 4:
      group = group * 256 + (if i < count: ord(data[start + i]) else: 0)
    if group == 0 and count == 4:
      result.add 'z'
    else:
      var digits: array[5, char]
      for i in countdown(4, 0):
        digits[i] = char(group mod 85 + ord('!'))
        group = group div 85
      for i in 0 .. count:
        result.add digits[i]
  result.add "~>"

proc runLengthEncoded*(data: string): string =
  result = ""
  var pos = 0
  while pos < data.len:
    var run = 1
    while run < 128 and pos + run < data.len and data[pos + run] == data[pos]:
      inc run
    if run > 1:
      result.add char(257 - run)
      result.add data[pos]
    else:
      while run < 128 and pos + run < data.len and data[pos + run] != data[
          pos + run - 1
      ]
      :
        inc run
      result.add char(run - 1)
      result.add data[pos ..< pos + run]
    pos += run
  result.add char(128)

const Codecs* = [
  Codec(name: "ASCIIHex", decode: asciiHexDecode, encode: hexEncoded),
  Codec(name: "ASCII85", decode: ascii85Decode, encode: ascii85Encoded),
  Codec(name: "RunLength", decode: runLengthDecode, encode: runLengthEncoded),
]

template bytes*(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

proc checkRoundTrip*(codec: Codec, data: string) {.raises: [].} =
  ## Encoded data decodes to itself with exactly the room it needs and not with a byte less.
  let encoded = codec.encode(data)
  try:
    doAssert codec.decode(encoded.bytes, data.len) == data, codec.name & " round trip"
  except PdfSyntaxError, PdfLimitError:
    doAssert false, codec.name & ": " & getCurrentExceptionMsg()
  if data.len > 0:
    try:
      discard codec.decode(encoded.bytes, data.len - 1)
      doAssert false, codec.name & " passed its cap"
    except PdfLimitError:
      discard
    except PdfSyntaxError as error:
      doAssert false, codec.name & ": " & error.msg

proc checkDecoder(codec: Codec, src: openArray[byte]) {.raises: [].} =
  ## Any input gives a documented error or output that is within the cap.
  try:
    let output = codec.decode(src, OutputCap)
    doAssert output.len <= OutputCap, codec.name & " passed its cap"
    codec.checkRoundTrip(output)
  except PdfSyntaxError, PdfLimitError:
    discard

proc codecSeeds*(): seq[string] =
  ## A valid input of each codec, after the byte with which `checkCodec` chooses it.
  result = @[]
  for i, codec in Codecs:
    result.add char(i) & codec.encode("aaaaab\0\0\0\0\xff\xff\xff\xff\xffxyz")

proc checkCodec*(data: openArray[byte]) {.raises: [].} =
  ## Checks the codec that the first byte chooses, with the other bytes as its input.
  if data.len > 0:
    Codecs[int(data[0]) mod Codecs.len].checkDecoder(data.toOpenArray(1, data.high))

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in codecSeeds():
      writeFile(corpus / ("codec-" & $i), seed)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      if len > 0:
        checkCodec(data.toOpenArray(0, int(len) - 1))
      result = 0
