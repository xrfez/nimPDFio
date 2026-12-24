## Checks colour spaces made of any numbers, and any colours in them.
##
## The input is read from its start as the parts of a colour space, then as the numbers and the
## bytes of colours. Past its end every byte is 0.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/assertions
import nimPDFio/[limits, objects, parser]
import nimPDFio/paint/[color, functions]

const
  Programs = [
    # Domain, range and program. Some fail for some tints, some compute what is no number.
    ("[0 1]", "[0 1 0 1 0 1]", "{dup 1 exch sub exch 0.5 mul 0}"),
    ("[0 1]", "[0 1]", "{0.5 gt {pop} {1} ifelse}"),
    (
      "[-9 9 0 1]", "[-9000000000 9000000000 0 300 -5 5 0 1]",
      "{2 copy div 1e30 mul exch 300 mul 0}",
    ),
    ("[0 1 0 1 0 1]", "[0 1 0 1]", "{add {} if 1}"),
    ("[0 1 0 1 0 1 0 1]", "[0 100 -99 99 -99 99]", "{pop 100 mul 3 1 roll}"),
  ]
  MaxNesting = MaxTintDepth + 2
  MaxPixels = 8

type Input = object
  bytes: seq[byte]
  pos: int

proc nextByte(input: var Input): byte =
  result = 0
  if input.pos < input.bytes.len:
    result = input.bytes[input.pos]
  inc input.pos

proc nextNumber(input: var Input): float64 =
  # A first byte of 0 to 127 gives an ordinary number, any other the bits of a float64.
  let kind = input.nextByte
  if kind < 128:
    result = (float64(kind) - 32) / 32
  else:
    var bits = 0'u64
    for i in 1 .. 8:
      bits = bits shl 8 or uint64(input.nextByte)
    result = cast[float64](bits)

proc nextNumbers(input: var Input, N: static int): array[N, float64] =
  result = default(array[N, float64])
  for value in result.mitems:
    value = input.nextNumber

proc noObjects(target: PdfRef): PdfObject {.gcsafe, raises: [PdfError].} =
  toPdf()

proc nextFunction(input: var Input): PdfFunction =
  let (domain, range, program) = Programs[int(input.nextByte) mod Programs.len]
  let dict = "<</FunctionType 4/Domain" & domain & "/Range" & range & ">>"
  var pos = 0
  let parsed = parseObject(dict.toOpenArrayByte(0, dict.high), pos)
  result = parseFunction(toPdf(parsed.dictVal, program), noObjects)

proc nextSpace(input: var Input, nesting = 0): ColorSpace =
  let kind =
    if nesting < MaxNesting:
      ColorSpaceKind(int(input.nextByte) mod (ord(high(ColorSpaceKind)) + 1))
    else:
      csGray
  case kind
  of csGray:
    result = DeviceGray
  of csRgb:
    result = DeviceRgb
  of csCmyk:
    result = DeviceCmyk
  of csCalGray:
    result = initCalGray(input.nextNumbers(3), input.nextNumber)
  of csCalRgb:
    result =
      initCalRgb(input.nextNumbers(3), input.nextNumbers(3), input.nextNumbers(9))
  of csLab:
    let white = input.nextNumbers(3)
    let ends = input.nextNumbers(4)
    result = initLab(white, ends[0] .. ends[1], ends[2] .. ends[3])
  of csIndexed:
    let base = input.nextSpace(nesting + 1)
    let highest = int(input.nextByte) - 5
    var table = newSeq[byte](int(input.nextByte))
    for entry in table.mitems:
      entry = input.nextByte
    result = initIndexed(base, highest, table)
  of csTint:
    let alternate = input.nextSpace(nesting + 1)
    let tint = input.nextFunction
    result = initTintSpace(newSeq[string](int(input.nextByte) mod 40), alternate, tint)

proc checkSpace(s: ColorSpace) =
  doAssert s.componentCount in 1 .. MaxColorants
  for i in 0 ..< s.componentCount:
    let range = s.componentRange(i)
    doAssert range.a <= range.b and range.b - range.a < Inf
    doAssert s.initialValue(i) in range

proc checkColor(s: ColorSpace, input: var Input) =
  var components = newSeq[float64](s.componentCount)
  for value in components.mitems:
    value = input.nextNumber
  var color = Rgb(red: NaN, green: NaN, blue: NaN)
  discard s.toRgb(components, color)
  for value in [color.red, color.green, color.blue]:
    doAssert value in 0.0 .. 1.0, "a colour outside the screen"

proc checkPixels(s: ColorSpace, input: var Input) =
  # Pixels in one call are those of a call for each.
  let size = s.componentCount
  var samples = newSeq[byte](MaxPixels * size)
  for sample in samples.mitems:
    sample = input.nextByte
  var together, alone: array[MaxPixels * 3, byte]
  let failed = s.toRgb8(samples, together)
  var failedAlone = 0
  for i in 0 ..< MaxPixels:
    failedAlone +=
      s.toRgb8(
        samples.toOpenArray(i * size, i * size + size - 1),
        alone.toOpenArray(i * 3, i * 3 + 2),
      )
  doAssert together == alone and failed == failedAlone, "pixels depend on neighbours"

proc checkColors*(data: openArray[byte]): bool {.discardable, raises: [].} =
  ## A colour space must raise a PDF error or give colours of 0 to 1. Returns whether it was
  ## made.
  result = false
  var input = Input(bytes: @data)
  try:
    let space = input.nextSpace
    result = true
    checkSpace(space)
    checkColor(space, input)
    checkPixels(space, input)
  except PdfError:
    doAssert not result, "a colour of a sound space raised an error"

proc colorSeeds*(): seq[string] =
  ## Returns a corpus with every kind of space.
  const
    White = "\x3e\x40\x43"
    Gammas = "\x60\x60\x60"
    Matrix = "\x2d\x27\x21\x2b\x37\x24\x26\x22\x3e"
    Colors = "\x30\x40\x50\x60\x00\x40\x80\xff\xff\x80\x40\x00\x01\x02\x03\x04"
  @[
    "\x00" & Colors,
    "\x01" & Colors,
    "\x02" & Colors,
    "\x03" & White & "\x60" & Colors,
    "\x04" & White & Gammas & Matrix & Colors,
    "\x05" & White & "\x00\x7f\x00\x7f" & Colors,
    "\x06\x01\x07\x09\xff\x00\x00\x00\xff\x00\x00\x00\xff" & Colors,
    "\x07\x01\x00\x01" & Colors,
    "\x07\x07\x02\x02\x04\x01\x02" & Colors,
    "\x06\x07\x00\x01\x01\x09\x05\x00\x40\x80\xc0\xff" & Colors,
  ]

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in colorSeeds():
      writeFile(corpus / ("color-" & $i), seed)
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
        checkColors(data.toOpenArray(0, int(len) - 1))
      result = 0
