## Checks the stream decoders on arbitrary bytes: only the errors they document, output within
## the cap, a status that agrees with the input, and a decoded result that survives being
## encoded again.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, sequtils, strutils]
import nimPDFio/limits
import nimPDFio/codecs/[ascii, decoded, lzw, predictor, runlength]

const OutputCap = 1 shl 16

type
  Decoder* = proc(src: openArray[byte], maxOut: Natural): Decoded {.
    nimcall, raises: [PdfLimitError]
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

proc lzwEncoded*(data: string): string =
  ## A code for each byte, without a dictionary. The reader still makes an entry for each, so
  ## the codes widen as they would, up to a full table.
  result = ""
  var held = 0
  var bits = 0
  template put(code, width: int) =
    held = ((held shl width) or code) and 0xffffff
    bits += width
    while bits >= 8:
      bits -= 8
      result.add char((held shr bits) and 0xff)

  var width = 9
  put(256, width)
  for i, c in data:
    put(ord(c), width)
    # The first code makes no entry; each later one does. Early change widens one sooner.
    if width < 12 and 258 + i + 1 >= 1 shl width:
      inc width
  put(257, width)
  put(0, 7)

proc lzwEarly(
    src: openArray[byte], maxOut: Natural
): Decoded {.nimcall, raises: [PdfLimitError].} =
  lzwDecode(src, true, maxOut)

const Codecs* = [
  Codec(name: "ASCIIHex", decode: asciiHexDecode, encode: hexEncoded),
  Codec(name: "ASCII85", decode: ascii85Decode, encode: ascii85Encoded),
  Codec(name: "RunLength", decode: runLengthDecode, encode: runLengthEncoded),
  Codec(name: "LZW", decode: lzwEarly, encode: lzwEncoded),
]

template bytes*(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

proc checkFault*(output: Decoded, size: int) {.raises: [].} =
  ## The offset fits the status, for an input of `size` bytes.
  case output.status
  of dsWhole:
    doAssert output.offset == 0
  of dsCut:
    doAssert output.offset == size
  of dsDamaged:
    doAssert output.offset in 0 .. size

proc checkRoundTrip*(codec: Codec, data: string) {.raises: [].} =
  ## Encoded data decodes to itself with exactly the room it needs and not with a byte less.
  let encoded = codec.encode(data)
  try:
    doAssert codec.decode(encoded.bytes, data.len) == Decoded(data: data),
      codec.name & " round trip"
  except PdfLimitError:
    doAssert false, codec.name & ": " & getCurrentExceptionMsg()
  if data.len > 0:
    try:
      discard codec.decode(encoded.bytes, data.len - 1)
      doAssert false, codec.name & " passed its cap"
    except PdfLimitError:
      discard

proc checkDecoder(codec: Codec, src: openArray[byte]) {.raises: [].} =
  ## Any input gives output within the cap, or the error that says it would pass it.
  try:
    let output = codec.decode(src, OutputCap)
    doAssert output.data.len <= OutputCap, codec.name & " passed its cap"
    output.checkFault(src.len)
    codec.checkRoundTrip(output.data)
  except PdfLimitError:
    discard

func rowBytes*(p: Predictor): int =
  (p.colors * p.bitsPerComponent * p.columns + 7) div 8

proc pngPredicted*(raw: string, p: Predictor, filters: openArray[byte]): string =
  ## Filters each row of `raw` with its own entry of `filters`, straight from the definitions.
  result = ""
  let size = p.rowBytes
  let step = (p.colors * p.bitsPerComponent + 7) div 8
  for start in countup(0, raw.high, size):
    let row = start div size
    proc at(row, column: int): int =
      if row < 0 or column < 0:
        0
      else:
        ord(raw[row * size + column])

    result.add char(filters[row])
    for column in 0 ..< min(size, raw.len - start):
      let a = at(row, column - step)
      let b = at(row - 1, column)
      let c = at(row - 1, column - step)
      let guess =
        case filters[row]
        of 0:
          0
        of 1:
          a
        of 2:
          b
        of 3:
          (a + b) div 2
        else:
          let distances = [abs(b - c), abs(a - c), abs(a + b - c - c)]
          [a, b, c][distances.minIndex]
      result.add char((at(row, column) - guess) and 0xff)

proc tiffPredicted*(raw: string, p: Predictor): string =
  ## Takes from each sample of `raw` the one a pixel to its left, on samples spread out one to
  ## an int. In a row cut inside a sample of two bytes the missing byte counts as zero.
  result = ""
  let bits = p.bitsPerComponent
  for start in countup(0, raw.high, p.rowBytes):
    let row = raw[start ..< start + min(p.rowBytes, raw.len - start)]
    var samples: seq[int] = @[]
    for bit in 0 ..< row.len * 8:
      if bit mod bits == 0:
        samples.add 0
      let value = (ord(row[bit div 8]) shr (7 - bit mod 8)) and 1
      samples[^1] = samples[^1] or (value shl (bits - 1 - bit mod bits))
    for i in countdown(min(samples.len, p.colors * p.columns) - 1, p.colors):
      samples[i] = (samples[i] - samples[i - p.colors]) and ((1 shl bits) - 1)
    for i in 0 ..< row.len:
      var value = 0
      for bit in i * 8 ..< i * 8 + 8:
        value =
          value * 2 + ((samples[bit div bits] shr (bits - 1 - bit mod bits)) and 1)
      result.add char(value)

proc sameAfterPredicting(data: openArray[byte], p: Predictor, output: string): bool =
  ## Predicting the output again gives the input.
  if p.predictor in 0 .. 1:
    result = output.bytes == data
  elif p.predictor == 2:
    let again = tiffPredicted(output, p)
    # The low byte that a cut takes from a sample can carry into the high byte that is left.
    let cut = p.bitsPerComponent == 16 and data.len mod 2 == 1
    let sure = data.len - ord(cut)
    result =
      again.len == data.len and
      again.toOpenArrayByte(0, sure - 1) == data.toOpenArray(0, sure - 1)
  else:
    var filters: seq[byte] = @[]
    for offset in countup(0, data.high, p.rowBytes + 1):
      filters.add data[offset]
    let again = pngPredicted(output, p, filters)
    # A row cut right after its filter byte leaves nothing in the output.
    result =
      data.len - again.len in 0 .. 1 and again.bytes == data.toOpenArray(0, again.high)

func possible(p: Predictor): bool =
  ## The layout of `p` has rows, or is not used.
  result =
    p.predictor in 0 .. 1 or
    p.colors > 0 and p.columns > 0 and p.bitsPerComponent in [1, 2, 4, 8, 16] and
    p.colors * p.bitsPerComponent <= (high(int) - 8) div p.columns

proc checkPredictor*(data: openArray[byte], p: Predictor) {.raises: [].} =
  ## Any input gives output that leads back to the input, up to the fault if there is one, and
  ## needs exactly the room it takes. Only an unknown predictor is an error.
  var output = Decoded()
  try:
    output = unpredict(data, p, data.len)
  except PdfUnsupportedError:
    doAssert p.predictor notin [0, 1, 2, 10, 11, 12, 13, 14, 15], $p
    return
  except PdfLimitError:
    doAssert false, "more output than input: " & $p
  output.checkFault(data.len)
  if p.possible:
    let used = if output.status == dsDamaged: output.offset else: data.len
    doAssert sameAfterPredicting(data.toOpenArray(0, used - 1), p, output.data), $p
  else:
    doAssert output == Decoded(status: dsDamaged), $p
  try:
    doAssert unpredict(data, p, output.data.len) == output, $p
    if output.data.len > 0:
      discard unpredict(data, p, output.data.len - 1)
      doAssert false, "passed its cap: " & $p
  except PdfLimitError:
    doAssert output.data.len > 0, $p
  except PdfUnsupportedError:
    doAssert false, getCurrentExceptionMsg()

proc fuzzedPredictor(choice: array[4, byte]): Predictor =
  ## Mostly small layouts that work, some impossible ones, and some of enormous size.
  let columns = int(choice[3])
  result = Predictor(
    predictor: int(choice[0]) mod 18,
    colors: int(choice[1]) mod 8,
    bitsPerComponent: [1, 2, 4, 8, 16, 3][int(choice[2]) mod 6],
    columns:
      if choice[0] < 200:
        columns
      else:
        high(int) shr (columns mod 63),
  )

proc codecSeeds*(): seq[string] =
  ## A valid input of each codec, after the byte with which `checkCodec` chooses it.
  result = @[]
  for i, codec in Codecs:
    result.add char(i) & codec.encode("aaaaab\0\0\0\0\xff\xff\xff\xff\xffxyz")
  let raw = "abcdefghijklmnopqrstuvwxyz0123456789"
  let png = Predictor(predictor: 12, colors: 3, bitsPerComponent: 8, columns: 2)
  let rows = pngPredicted(raw, png, [0'u8, 1, 2, 3, 4, 4])
  result.add char(Codecs.len) & "\x0c\x03\x03\x02" & rows
  for bits in 0 .. 4:
    result.add char(Codecs.len) & "\x02\x03" & char(bits) & "\x03" & raw

proc checkLateChange(src: openArray[byte]) {.raises: [].} =
  ## LZW without early change keeps to its cap and its status too.
  try:
    let output = lzwDecode(src, false, OutputCap)
    doAssert output.data.len <= OutputCap, "LZW passed its cap"
    output.checkFault(src.len)
  except PdfLimitError:
    discard

proc checkCodec*(data: openArray[byte]) {.raises: [].} =
  ## Checks the codec that the first byte chooses, with the other bytes as its input. The
  ## number after the decoders' chooses `unpredict`, laid out by the four bytes that follow.
  if data.len > 0:
    let choice = int(data[0]) mod (Codecs.len + 1)
    if choice < Codecs.len:
      Codecs[choice].checkDecoder(data.toOpenArray(1, data.high))
      if Codecs[choice].name == "LZW":
        checkLateChange(data.toOpenArray(1, data.high))
    elif data.len >= 5:
      let p = fuzzedPredictor([data[1], data[2], data[3], data[4]])
      checkPredictor(data.toOpenArray(5, data.high), p)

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
