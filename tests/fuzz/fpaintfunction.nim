## Checks reading and evaluating PDF functions.
##
## The input is a row of PDF objects, then the data every stream among them gets. The first
## dictionary is the function; `n 0 R` stands for the object at place n, counted from 1. A
## dictionary with /Length is a stream.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, math]
import nimPDFio/[limits, objects, parser]
import nimPDFio/paint/functions

const
  MaxObjects = 16
  FuzzLimits = PdfLimits(maxDecodedStreamBytes: 1 shl 16)

proc functionSeeds*(): seq[string] =
  ## Returns a corpus with every type of function.
  @[
    "<</FunctionType 0/Domain[0 1 0 1]/Range[0 1]/Size[2 2]/BitsPerSample 8/Length 4>>|\x00\x40\x80\xff",
    "<</FunctionType 0/Domain[-1 1]/Range[0 1 0 9]/Size[3]/BitsPerSample 12" &
      "/Encode[2 0]/Decode[1 0 0 9]/Length 9>>|\x01\x23\x45\x67\x89\xab\xcd\xef\x01",
    "<</FunctionType 2/Domain[0 1]/C0[1 0 0.5]/C1[0 1 .25]/N 1.5>>|",
    "<</FunctionType 3/Domain[0 1]/Bounds[0.5]/Encode[0 1 1 0]/Functions[2 0 R 2 0 R]>>" &
      "<</FunctionType 2/Domain[0 1]/N 1>>|",
    "<</FunctionType 4/Domain[-1 1 0 1]/Range[0 1 0 9]/Length 9>>|" &
      "{2 copy gt {exch pop 3 mul} {pop dup 0 lt {neg} if} ifelse % note\n dup sqrt 1 index}",
    "<</FunctionType 0/Domain[0 1]/Range[0 1]/Size[4]/BitsPerSample 8/Order 3/Length 4>>|abcd",
    "<</FunctionType 2/Domain[-1 1]/Range[0 1 0 1]/C0[1 0]/C1[0 1]/N -0.5>>|",
    "<</FunctionType 4/Domain[-9 9 0 9]/Range[0 1]/Length 9>>|" &
      "{cvi dup 3.0 bitshift 7 and exch 2 idiv 5 mod xor 2 -1 roll 1 index true not {pop} if}",
    "<</FunctionType 4/Domain[-9 9]/Range[0 1 0 1]/Length 9>>|" &
      "{cvi 1 1 index div cvi 2 idiv exch dup 0 mod exch 0 idiv 2 copy atan 3 1 roll pop}",
    "<</FunctionType 4/Domain[-9 9]/Range[0 1]/Length 9>>|" &
      "{dup sin exch cos atan 90 div 2 exp 1 add ln round truncate cvr 0.5 eq {1} {0} ifelse}",
    "<</FunctionType 3/Domain[0 1]/Bounds[]/Encode[0 1]/Functions[1 0 R]>>|",
  ]

proc splitInput(data: openArray[byte]): tuple[objects: seq[PdfObject], rest: string] =
  result = (@[], "")
  var pos = 0
  try:
    while result.objects.len < MaxObjects:
      result.objects.add parseObject(data, pos)
  except PdfError:
    discard # What is no object is the data of the streams.
  if pos < data.len and char(data[pos]) == '|':
    inc pos
  for i in pos ..< data.len:
    result.rest.add char(data[i])

proc resolver(objects: seq[PdfObject]): ResolveRef =
  result = proc(target: PdfRef): PdfObject {.gcsafe, raises: [PdfError].} =
    if target.num in 1 .. objects.len:
      result = objects[target.num - 1]
    else:
      result = toPdf()

proc checkEval(f: PdfFunction) {.raises: [].} =
  var inputs: array[MaxFunctionInputs, float64]
  var outputs: array[MaxFunctionOutputs, float64]
  for x in [0.0, 1.0, -1.0, 0.3, 7.5, 1e300, -1e300, Inf, NegInf, NaN]:
    for i, input in inputs.mpairs:
      input = x / float64(i + 1)
    try:
      f.eval(
        inputs.toOpenArray(0, f.inputCount - 1),
        outputs.toOpenArray(0, f.outputCount - 1),
      )
      for i in 0 ..< f.outputCount:
        doAssert abs(outputs[i]) < Inf, "output is not finite"
    except PdfError:
      discard

proc checkFunction*(data: openArray[byte]): bool {.discardable, raises: [].} =
  ## A function must raise a PDF error or give finite outputs. Returns whether it was read.
  result = false
  var (objects, rest) = splitInput(data)
  for obj in objects.mitems:
    if obj.kind == pkDict and "Length" in obj.dictVal:
      obj = toPdf(obj.dictVal, rest)
  if objects.len > 0:
    try:
      let f = parseFunction(objects[0], resolver(objects), FuzzLimits)
      result = true
      checkEval(f)
    except PdfError:
      discard

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in functionSeeds():
      writeFile(corpus / ("function-" & $i), seed)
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
        checkFunction(data.toOpenArray(0, int(len) - 1))
      result = 0
