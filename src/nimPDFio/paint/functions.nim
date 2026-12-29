## Evaluates the functions stored in PDF files: sampled tables (type 0), exponential
## interpolation (type 2), stitching (type 3) and calculator programs (type 4).
##
## Damaged functions raise `PdfSyntaxError`. Its `offset` counts from the start of a calculator
## program, and is -1 when the error lies in a dictionary, which has no position of its own.

import std/[algorithm, math, sequtils]
import ../[limits, objects]
import ./calculator

const
  MaxFunctionInputs* = 32 ## Maximum inputs of a function.
  MaxFunctionOutputs* = 32
    ## Maximum outputs of a function: a buffer this long always fits.
  MaxSampledInputs* = 4 ## Maximum inputs of a sampled function.
  MaxFunctionParts* = 4096
    ## Maximum functions in one function, itself and every stitched part included.
  MaxNumber = 3.4e38 # Products of two such numbers are still finite in a float64.
  StitchWork = 4 # Choosing a part takes about as long as four steps of a program.

type
  ResolveRef* = proc(target: PdfRef): PdfObject {.closure, gcsafe, raises: [PdfError].}
    ## Returns the object a reference stands for, null when the file lacks it. The data of a
    ## stream must be decoded.

  Interval = tuple[lo, hi: float64]

  FunctionKind = enum
    fnSampled
    fnExponential
    fnStitching
    fnCalculator

  PdfFunction* = object ## A function read by `parseFunction`.
    domain: seq[Interval] # One an input.
    range: seq[Interval] # One an output, or empty: the outputs are not clipped.
    outputCount: int
    approximated: bool
    work: int # What `work` returns.
    case kind: FunctionKind
    of fnSampled:
      sizes: seq[int] # Grid points along each input.
      gridEncode: seq[Interval]
      decode: seq[Interval]
      bitsPerSample: int
      samples: string
    of fnExponential:
      atZero, atOne: seq[float64]
      exponent: float64
    of fnStitching:
      parts: seq[PdfFunction]
      bounds: seq[float64] # The inputs at which one part gives way to the next.
      partEncode: seq[Interval]
    of fnCalculator:
      program: Calculator

  FunctionParser = object
    resolve: ResolveRef
    limits: PdfLimits
    path: seq[PdfRef] # The references that led to the function being read.
    depth: int
    partCount: int
    dataBytes: int
    programLength: int

func functionError(message: string): ref PdfSyntaxError =
  result = newException(PdfSyntaxError, message)
  result.offset = -1

func clip(x: float64, to: Interval): float64 {.inline.} =
  # Written so that NaN becomes the lower end.
  if not (x >= to.lo):
    to.lo
  elif x > to.hi:
    to.hi
  else:
    x

func interpolate(x: float64, source, target: Interval): float64 {.inline.} =
  # Dividing first keeps the ratio within 0 to 1 however narrow the source is.
  if source.lo == source.hi:
    result = target.lo
  else:
    let ratio = (x - source.lo) / (source.hi - source.lo)
    result = target.lo * (1 - ratio) + target.hi * ratio

# Reading values

proc followed(p: var FunctionParser, target: PdfRef): PdfObject =
  # Leaves the references it passed in `path`.
  result = toPdf(target)
  var hops = 0
  while result.kind == pkRef:
    if result.refVal in p.path:
      raise functionError("PDF function refers back to itself")
    if hops >= p.limits.maxReferenceHops:
      raise limitError("maxReferenceHops")
    p.path.add result.refVal
    result = p.resolve(result.refVal)
    inc hops

proc resolvedValue(p: var FunctionParser, target: PdfRef): PdfObject =
  let outer = p.path.len
  result = p.followed(target)
  p.path.setLen outer

proc number(p: var FunctionParser, value: PdfObject, key: string): float64 =
  case value.kind
  of pkInt:
    result = float64(value.intVal)
  of pkReal:
    result = value.realVal
  of pkRef:
    result = p.number(p.resolvedValue(value.refVal), key)
  else:
    raise functionError("missing or invalid number in /" & key & " of a PDF function")
  # The negation also catches NaN.
  if not (abs(result) <= MaxNumber):
    raise functionError("number out of range in /" & key & " of a PDF function")

proc numbers(p: var FunctionParser, value: PdfObject, key: string): seq[float64] =
  # Empty for null, which stands for an absent entry.
  result = @[]
  case value.kind
  of pkNull:
    discard
  of pkRef:
    result = p.numbers(p.resolvedValue(value.refVal), key)
  of pkArray:
    for item in value.arrayVal:
      result.add p.number(item, key)
  else:
    raise functionError("/" & key & " of a PDF function is not an array")

proc numbers(p: var FunctionParser, dict: PdfDict, key: string): seq[float64] =
  p.numbers(dict.getOrDefault(key), key)

proc number(p: var FunctionParser, dict: PdfDict, key: string): float64 =
  p.number(dict.getOrDefault(key), key)

proc intervals(p: var FunctionParser, dict: PdfDict, key: string): seq[Interval] =
  let ends = p.numbers(dict, key)
  if ends.len mod 2 != 0:
    raise functionError("/" & key & " of a PDF function lacks the end of an interval")
  result = newSeqOfCap[Interval](ends.len div 2)
  for i in countup(0, ends.len - 2, 2):
    result.add (ends[i], ends[i + 1])

proc clipIntervals(
    p: var FunctionParser, dict: PdfDict, key: string, maxCount: int, limit: string
): seq[Interval] =
  result = p.intervals(dict, key)
  if result.len > maxCount:
    raise limitError(limit)
  for interval in result:
    if interval.lo > interval.hi:
      raise functionError("reversed interval in /" & key & " of a PDF function")

proc mapIntervals(
    p: var FunctionParser,
    dict: PdfDict,
    key: string,
    count: int,
    default: seq[Interval] = @[],
): seq[Interval] =
  # Unlike those of /Domain and /Range, these intervals may be reversed.
  result = p.intervals(dict, key)
  if result.len == 0:
    result = default
  if result.len < count:
    raise functionError("too few intervals in /" & key & " of a PDF function")
  result.setLen count

func checkOutputCount(range: seq[Interval], count: int) =
  if range.len notin [0, count]:
    raise functionError("/Range of a PDF function does not match its outputs")

func checkSingleInput(domain: seq[Interval]) =
  if domain.len != 1:
    raise functionError("PDF function of type 2 or 3 must have one input")

# Sampled functions (type 0)

proc gridSizes(
    p: var FunctionParser, dict: PdfDict, inputCount, pointCount: int
): seq[int] =
  # `pointCount` is how many grid points the data holds, so the product cannot overflow.
  let sizes = p.numbers(dict, "Size")
  if sizes.len < inputCount:
    raise functionError("too few numbers in /Size of a PDF function")
  result = newSeqOfCap[int](inputCount)
  var available = pointCount
  for i in 0 ..< inputCount:
    if sizes[i] < 1 or sizes[i] != floor(sizes[i]):
      raise functionError("invalid /Size of a PDF function")
    if sizes[i] > float64(available):
      raise functionError("PDF function has fewer samples than its /Size")
    let size = int(sizes[i])
    result.add size
    available = available div size

proc sampleBits(p: var FunctionParser, dict: PdfDict): int =
  let bits = p.number(dict, "BitsPerSample")
  if bits notin [1.0, 2.0, 4.0, 8.0, 12.0, 16.0, 24.0, 32.0]:
    raise functionError("invalid /BitsPerSample of a PDF function")
  result = int(bits)

proc isCubic(p: var FunctionParser, dict: PdfDict): bool =
  let order =
    if "Order" in dict:
      p.number(dict, "Order")
    else:
      1.0
  if order notin [1.0, 3.0]:
    raise functionError("invalid /Order of a PDF function")
  result = order == 3

proc parseSampled(
    p: var FunctionParser,
    dict: PdfDict,
    domain, range: seq[Interval],
    data: sink string,
): PdfFunction =
  if range.len == 0:
    raise functionError("sampled PDF function lacks /Range")
  if domain.len > MaxSampledInputs:
    let error =
      newException(PdfUnsupportedError, "sampled PDF function of more than 4 inputs")
    error.feature = "SampledFunctionInputs"
    raise error
  let bits = p.sampleBits(dict)
  let sizes = p.gridSizes(dict, domain.len, data.len * 8 div (bits * range.len))
  var wholeGrid = newSeqOfCap[Interval](sizes.len)
  for size in sizes:
    wholeGrid.add (0.0, float64(size - 1))
  result = PdfFunction(
    kind: fnSampled,
    domain: domain,
    range: range,
    outputCount: range.len,
    approximated: p.isCubic(dict), # `eval` interpolates linearly all the same.
    work: range.len shl sizes.len, # A sample at each corner of a cell.
    sizes: sizes,
    gridEncode: p.mapIntervals(dict, "Encode", domain.len, wholeGrid),
    decode: p.mapIntervals(dict, "Decode", range.len, range),
    bitsPerSample: bits,
    samples: data,
  )

func sampleAt(f: PdfFunction, index: int): float64 =
  # Samples follow each other without padding, the high bit first.
  let first = index * f.bitsPerSample
  let last = first + f.bitsPerSample - 1
  var bits = 0'u64
  for i in first shr 3 .. last shr 3:
    bits = (bits shl 8) or uint64(f.samples[i])
  bits = bits shr (7 - (last and 7))
  result = float64(bits and ((1'u64 shl f.bitsPerSample) - 1))

func evalSampled(
    f: PdfFunction, inputs: openArray[float64], outputs: var openArray[float64]
) =
  # Weighs the samples at the corners of the grid cell the inputs fall into.
  var fractions: array[MaxSampledInputs, float64]
  var steps: array[MaxSampledInputs, int] # Grid points to the next one along an input.
  var origin = 0
  var stride = 1 # The first input varies fastest.
  for i, size in f.sizes:
    let encoded = interpolate(inputs[i], f.domain[i], f.gridEncode[i])
    let position = clip(encoded, (0.0, float64(size - 1)))
    let lower = int(position)
    fractions[i] = position - float64(lower)
    steps[i] = stride
    origin += lower * stride
    stride *= size

  for value in outputs.mitems:
    value = 0
  for corner in 0 ..< 1 shl f.sizes.len:
    var weight = 1.0
    var point = origin
    for i in 0 ..< f.sizes.len:
      if (corner shr i and 1) == 1:
        weight *= fractions[i]
        point += steps[i]
      else:
        weight *= 1 - fractions[i]
    # A corner past the end of the grid always has weight zero.
    if weight > 0:
      for i in 0 ..< f.outputCount:
        outputs[i] += weight * f.sampleAt(point * f.outputCount + i)

  let sampleRange = (0.0, float64((1'u64 shl f.bitsPerSample) - 1))
  for i, value in outputs.mpairs:
    value = interpolate(value, sampleRange, f.decode[i])

# Exponential functions (type 2)

proc parseExponential(
    p: var FunctionParser, dict: PdfDict, domain, range: seq[Interval]
): PdfFunction =
  checkSingleInput(domain)
  let exponent = p.number(dict, "N")
  var atZero = p.numbers(dict, "C0")
  var atOne = p.numbers(dict, "C1")
  if atZero.len == 0:
    atZero = @[0.0]
  if atOne.len == 0:
    atOne = @[1.0]
  if atZero.len != atOne.len:
    raise functionError("/C0 and /C1 of a PDF function differ in length")
  if atZero.len > MaxFunctionOutputs:
    raise limitError("maxFunctionOutputs")
  checkOutputCount(range, atZero.len)
  result = PdfFunction(
    kind: fnExponential,
    domain: domain,
    range: range,
    outputCount: atZero.len,
    work: atZero.len,
    atZero: atZero,
    atOne: atOne,
    exponent: exponent,
  )

func evalExponential(f: PdfFunction, x: float64, outputs: var openArray[float64]) =
  let power = pow(x, f.exponent)
  if power.isNaN:
    # A fractional power of a negative number.
    for i, value in outputs.mpairs:
      value =
        if f.range.len == 0:
          0.0
        else:
          f.range[i].lo
  else:
    for i, value in outputs.mpairs:
      let step = f.atOne[i] - f.atZero[i]
      # The power can be infinite, and infinity times zero is NaN.
      let product =
        if step == 0:
          0.0
        else:
          power * step
      value = clip(f.atZero[i] + product, (-MaxNumber, MaxNumber))

# Stitching functions (type 3)

proc parsePart(
  p: var FunctionParser, dict: PdfDict, data: sink string
): PdfFunction {.gcsafe, raises: [PdfError].}

proc parsePart(p: var FunctionParser, obj: sink PdfObject): PdfFunction =
  let outer = p.path.len
  if obj.kind == pkRef:
    obj = p.followed(obj.refVal)
  case obj.kind
  of pkDict:
    result = p.parsePart(obj.dictVal, "")
  of pkStream:
    result = p.parsePart(obj.streamDict, move(obj.streamData))
  else:
    raise functionError("PDF function is neither a dictionary nor a stream")
  p.path.setLen outer

proc parseParts(p: var FunctionParser, value: PdfObject): seq[PdfFunction] =
  result = @[]
  case value.kind
  of pkRef:
    result = p.parseParts(p.resolvedValue(value.refVal))
  of pkArray:
    for item in value.arrayVal:
      # A nested dictionary is borrowed: a copy a level would add up.
      if item.kind == pkDict:
        result.add p.parsePart(item.dictVal, "")
      else:
        result.add p.parsePart(item)
  else:
    raise functionError("/Functions of a PDF function is not an array")

func checkParts(parts: seq[PdfFunction]) =
  if parts.len == 0:
    raise functionError("stitching PDF function has no parts")
  for part in parts:
    if part.domain.len != 1:
      raise functionError("stitched PDF function must have one input")
    if part.outputCount != parts[0].outputCount:
      raise functionError("stitched PDF functions differ in their outputs")

proc partBounds(
    p: var FunctionParser, dict: PdfDict, domain: Interval, partCount: int
): seq[float64] =
  result = p.numbers(dict, "Bounds")
  if result.len < partCount - 1:
    raise functionError("too few numbers in /Bounds of a PDF function")
  result.setLen partCount - 1
  var previous = domain.lo
  for bound in result:
    if bound < previous or bound > domain.hi:
      raise
        functionError("/Bounds of a PDF function out of order or outside its /Domain")
    previous = bound

proc parseStitching(
    p: var FunctionParser, dict: PdfDict, domain, range: seq[Interval]
): PdfFunction =
  checkSingleInput(domain)
  let parts =
    try:
      p.parseParts(dict["Functions"])
    except KeyError:
      raise functionError("stitching PDF function lacks /Functions")
  checkParts(parts)
  checkOutputCount(range, parts[0].outputCount)
  # Read before the constructor: raising inside it leaks the fields already copied.
  let bounds = p.partBounds(dict, domain[0], parts.len)
  let partEncode = p.mapIntervals(dict, "Encode", parts.len)
  result = PdfFunction(
    kind: fnStitching,
    domain: domain,
    range: range,
    outputCount: parts[0].outputCount,
    approximated: parts.anyIt(it.approximated),
    work: StitchWork + parts.mapIt(it.work).max,
    bounds: bounds,
    partEncode: partEncode,
    parts: parts,
  )

proc eval*(
  f: PdfFunction, inputs: openArray[float64], outputs: var openArray[float64]
) {.gcsafe, raises: [PdfError].}

proc evalStitching(f: PdfFunction, x: float64, outputs: var openArray[float64]) =
  # A bound belongs to the part above it.
  let i = f.bounds.upperBound(x)
  let source = (
    lo:
      if i == 0:
        f.domain[0].lo
      else:
        f.bounds[i - 1],
    hi:
      if i == f.bounds.len:
        f.domain[0].hi
      else:
        f.bounds[i],
  )
  f.parts[i].eval([interpolate(x, source, f.partEncode[i])], outputs)

# Calculator functions (type 4)

proc parseCalculator(
    p: var FunctionParser, domain, range: seq[Interval], data: string
): PdfFunction =
  if range.len == 0:
    raise functionError("calculator PDF function lacks /Range")
  let program = parseCalculator(
    data.toOpenArrayByte(0, data.high),
    domain.len,
    range.len,
    MaxCalculatorLength - p.programLength,
    p.limits,
  )
  p.programLength += program.len
  result = PdfFunction(
    kind: fnCalculator,
    domain: domain,
    range: range,
    outputCount: range.len,
    work: program.work,
    program: program,
  )

# Any function

proc parsePart(p: var FunctionParser, dict: PdfDict, data: sink string): PdfFunction =
  # Shared parts are read once for each use, so their number and data are counted in total.
  if p.partCount >= MaxFunctionParts:
    raise limitError("maxFunctionParts")
  if p.depth >= min(p.limits.maxDepth, MaxPdfDepth):
    raise limitError("maxDepth")
  if data.len > p.limits.maxDecodedStreamBytes - p.dataBytes:
    raise limitError("maxDecodedStreamBytes")
  inc p.partCount
  inc p.depth
  p.dataBytes += data.len

  let domain = p.clipIntervals(dict, "Domain", MaxFunctionInputs, "maxFunctionInputs")
  let range = p.clipIntervals(dict, "Range", MaxFunctionOutputs, "maxFunctionOutputs")
  if domain.len == 0:
    raise functionError("PDF function lacks /Domain")
  let functionType = p.number(dict, "FunctionType")
  if functionType == 0:
    result = p.parseSampled(dict, domain, range, data)
  elif functionType == 2:
    result = p.parseExponential(dict, domain, range)
  elif functionType == 3:
    result = p.parseStitching(dict, domain, range)
  elif functionType == 4:
    result = p.parseCalculator(domain, range, data)
  else:
    raise functionError("unknown /FunctionType of a PDF function")
  dec p.depth

proc parseFunction*(
    obj: sink PdfObject, resolve: ResolveRef, limits = PdfLimits()
): PdfFunction =
  ## Reads a function from its dictionary or stream, or from a reference to one. The data of a
  ## stream must be decoded. `resolve` is called for every reference met.
  ##
  ## Raises `PdfSyntaxError` for a damaged function and for one that contains itself.
  ## Raises `PdfUnsupportedError` for a sampled function of more than `MaxSampledInputs`
  ## inputs. Raises `PdfLimitError` past `MaxFunctionInputs`, `MaxFunctionOutputs` or
  ## `MaxFunctionParts`, when functions nest deeper than `limits.maxDepth`, when all their data
  ## together passes `limits.maxDecodedStreamBytes`, and when all their calculator programs
  ## together pass `MaxCalculatorLength`.
  ##
  ## A function that asks for cubic interpolation is read, but see `isApproximated`.
  var parser = FunctionParser(resolve: resolve, limits: limits)
  result = parser.parsePart(obj)

func inputCount*(f: PdfFunction): int {.inline.} =
  ## Returns how many inputs `eval` takes.
  f.domain.len

func outputCount*(f: PdfFunction): int {.inline.} =
  ## Returns how many outputs `eval` computes.
  f.outputCount

func isApproximated*(f: PdfFunction): bool {.inline.} =
  ## Returns whether `eval` computes less exactly than the file asks: a sampled function, or one
  ## stitched into this one, asks for cubic interpolation and gets linear interpolation.
  f.approximated

func work*(f: PdfFunction): int {.inline.} =
  ## Returns the most work that one `eval` can take, in steps of a calculator program, each a
  ## few nanoseconds. Known before the call, so that a caller can bound its time.
  f.work

proc eval*(
    f: PdfFunction, inputs: openArray[float64], outputs: var openArray[float64]
) =
  ## Computes the outputs for `inputs`, which are first clipped to the function's domain. The
  ## outputs are clipped to its range when it has one, and are always finite. Allocates nothing.
  ##
  ## Where an exponential function has no value, its outputs are the lower ends of its range, or
  ## 0 without one. In a calculator program a division by zero gives the largest or the lowest
  ## number, and an operator that has no value, as zero divided by zero, gives 0.
  ##
  ## Raises `PdfSyntaxError` unless there are exactly `inputCount` inputs and `outputCount`
  ## outputs, and when a calculator program finds missing or wrong operands. Raises
  ## `PdfLimitError` when one passes its limit of stack or work.
  if inputs.len != f.domain.len or outputs.len != f.outputCount:
    raise functionError(
      "PDF function has " & $f.domain.len & " inputs and " & $f.outputCount &
        " outputs, used with " & $inputs.len & " and " & $outputs.len
    )
  var clipped: array[MaxFunctionInputs, float64]
  for i, interval in f.domain:
    clipped[i] = clip(inputs[i], interval)
  case f.kind
  of fnSampled:
    f.evalSampled(clipped.toOpenArray(0, inputs.high), outputs)
  of fnExponential:
    f.evalExponential(clipped[0], outputs)
  of fnStitching:
    f.evalStitching(clipped[0], outputs)
  of fnCalculator:
    f.program.run(clipped.toOpenArray(0, inputs.high), outputs)
  for i, interval in f.range:
    outputs[i] = clip(outputs[i], interval)
