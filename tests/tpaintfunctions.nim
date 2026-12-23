## Checks reading and evaluating PDF functions against values worked out by hand.
## Before the module existed, importing it failed. Each `refused` case below fails when the
## check it is named after is removed.

import std/[assertions, math, strutils]
import nimPDFio/[limits, objects, parser]
import nimPDFio/paint/functions
import ./fuzz/fpaintfunction

proc parsed(s: string): PdfObject =
  var pos = 0
  result = parseObject(s.toOpenArrayByte(0, s.high), pos)

proc noObjects(target: PdfRef): PdfObject {.gcsafe, raises: [PdfError].} =
  toPdf()

proc resolver(objects: seq[PdfObject]): ResolveRef =
  ## `n 0 R` stands for the object at place n, counted from 1; any other is null.
  result = proc(target: PdfRef): PdfObject {.gcsafe, raises: [PdfError].} =
    if target.num in 1 .. objects.len:
      result = objects[target.num - 1]
    else:
      result = toPdf()

proc function(dict: string): PdfFunction =
  parseFunction(parsed(dict), noObjects)

proc function(dict, data: string): PdfFunction =
  parseFunction(toPdf(parsed(dict).dictVal, data), noObjects)

proc values(f: PdfFunction, inputs: varargs[float64]): seq[float64] =
  result = newSeq[float64](f.outputCount)
  f.eval(inputs, result)

proc near(a, b: openArray[float64]): bool =
  result = a.len == b.len
  if result:
    for i in 0 ..< a.len:
      if not (abs(a[i] - b[i]) < 1e-9):
        return false

template gives(f: PdfFunction, inputs, expected: openArray[float64]) =
  block:
    let got = f.values(inputs)
    doAssert near(got, expected), $got & " instead of " & $(@expected)

template refused(part: string, body: untyped) =
  ## The body raises a syntax error whose message holds `part`.
  block:
    var message = "no error"
    try:
      body
    except PdfSyntaxError as error:
      message = error.msg
    doAssert part in message, "expected '" & part & "': " & message

template limited(expected: string, body: untyped) =
  block:
    var got = "no error"
    try:
      body
    except PdfLimitError as error:
      got = error.limit
    doAssert got == expected, "expected limit " & expected & ": " & got

template unsupported(expected: string, body: untyped) =
  block:
    var got = "no error"
    try:
      body
    except PdfUnsupportedError as error:
      got = error.feature
    doAssert got == expected, "expected feature " & expected & ": " & got

const
  Sampled = "/FunctionType 0/Domain[0 1]/Range[0 1]"
  Exponential = "/FunctionType 2/Domain[0 1]"
  Stitching = "/FunctionType 3/Domain[0 1]"
  Linear = "<</FunctionType 2/Domain[0 1]/N 1>>"
  Falling = "<</FunctionType 2/Domain[0 1]/C0[1]/C1[0]/N 1>>"

block exponential:
  let square = function("<<" & Exponential & "/N 2/C0[1 0 -2]/C1[0 1 2]>>")
  doAssert square.inputCount == 1
  doAssert square.outputCount == 3
  square.gives([0.0], [1.0, 0, -2])
  square.gives([0.5], [0.75, 0.25, -1])
  square.gives([1.0], [0.0, 1, 2])
  # Outside the domain, and what is no number at all.
  square.gives([-3.0], [1.0, 0, -2])
  square.gives([9.0], [0.0, 1, 2])
  square.gives([Inf], [0.0, 1, 2])
  square.gives([NaN], [1.0, 0, -2])

block exponents:
  function("<<" & Exponential & "/N 1>>").gives([0.25], [0.25])
  # Zero to the power zero is one, so the function is /C1 everywhere.
  let constant = function("<<" & Exponential & "/N 0/C0[3]/C1[7]>>")
  constant.gives([0.0], [7.0])
  constant.gives([0.6], [7.0])
  function("<<" & Exponential & "/N 0.5>>").gives([0.25], [0.5])
  function("<</FunctionType 2/Domain[-2 2]/N 3>>").gives([-2.0], [-8.0])
  function("<</FunctionType 2/Domain[1 4]/N -1>>").gives([4.0], [0.25])

block exponentialRange:
  let f = function("<<" & Exponential & "/N 1/C0[-1 0]/C1[3 1]/Range[0 1 0.2 0.4]>>")
  f.gives([0.0], [0.0, 0.2])
  f.gives([0.3], [0.2, 0.3])
  f.gives([1.0], [1.0, 0.4])

block powerOverflow:
  let f = function(
    "<</FunctionType 2/Domain[0 1e9]/N 1000/C0[0 1]/C1[1 1]>>".replace(
      "1e9", "1000000000"
    )
  )
  let got = f.values(1e9)
  doAssert got[0] > 1e30 and got[0] < Inf, $got
  doAssert got[1] == 1, $got

block exponentialRefused:
  refused("invalid number in /N"):
    discard function("<<" & Exponential & ">>")
  refused("invalid number in /N"):
    discard function("<<" & Exponential & "/N(1)>>")
  refused("/N of a PDF function with negative inputs"):
    discard function("<</FunctionType 2/Domain[-1 1]/N 0.5>>")
  refused("with zero in its /Domain"):
    discard function("<<" & Exponential & "/N -1>>")
  refused("differ in length"):
    discard function("<<" & Exponential & "/N 1/C0[1 2]>>")
  refused("/Range of a PDF function does not match"):
    discard function("<<" & Exponential & "/N 1/Range[0 1 0 1]>>")
  refused("must have one input"):
    discard function("<</FunctionType 2/Domain[0 1 0 1]/N 1>>")
  limited("maxFunctionOutputs"):
    let ends = "[" & repeat("0 ", MaxFunctionOutputs + 1) & "]"
    discard function("<<" & Exponential & "/N 1/C0" & ends & "/C1" & ends & ">>")

block anyRefused:
  refused("neither a dictionary nor a stream"):
    discard function("[1]")
  refused("neither a dictionary nor a stream"):
    discard function("9 0 R")
  refused("lacks /Domain"):
    discard function("<</FunctionType 2/N 1>>")
  refused("/Domain of a PDF function is not an array"):
    discard function("<</FunctionType 2/Domain 1/N 1>>")
  refused("lacks the end of an interval"):
    discard function("<</FunctionType 2/Domain[0 1 2]/N 1>>")
  refused("reversed interval in /Domain"):
    discard function("<</FunctionType 2/Domain[1 0]/N 1>>")
  refused("reversed interval in /Range"):
    discard function("<<" & Exponential & "/Range[1 0]/N 1>>")
  refused("unknown /FunctionType"):
    discard function("<</FunctionType 1/Domain[0 1]/N 1>>")
  refused("invalid number in /FunctionType"):
    discard function("<</Domain[0 1]/N 1>>")
  for bad in [NaN, Inf, 1e39]:
    var dict = parsed(Linear).dictVal
    dict["C1"] = toPdf(@[toPdf(bad)])
    refused("number out of range in /C1"):
      discard parseFunction(toPdf(dict), noObjects)
  limited("maxFunctionInputs"):
    discard function(
      "<</FunctionType 0/Domain[" & repeat("0 1 ", MaxFunctionInputs + 1) & "]>>", ""
    )
  limited("maxFunctionOutputs"):
    discard function(
      "<<" & Exponential & "/Range[" & repeat("0 1 ", MaxFunctionOutputs + 1) & "]>>"
    )
  # The error belongs to no place in any data.
  try:
    discard function("<<>>")
    doAssert false, "a function without /Domain was read"
  except PdfSyntaxError as error:
    doAssert error.offset == -1

block evalCounts:
  let f = function(Linear)
  var two: array[2, float64]
  refused("1 inputs and 1 outputs, used with 2 and 1"):
    f.eval([0.0, 0.0], two.toOpenArray(0, 0))
  refused("1 inputs and 1 outputs, used with 0 and 1"):
    f.eval([], two.toOpenArray(0, 0))
  refused("1 inputs and 1 outputs, used with 1 and 2"):
    f.eval([0.0], two)

block sampledLine:
  let f = function("<<" & Sampled & "/Size[3]/BitsPerSample 8>>", "\x00\xff\x33")
  f.gives([0.0], [0.0])
  f.gives([0.25], [0.5])
  f.gives([0.5], [1.0])
  f.gives([0.75], [0.6])
  f.gives([1.0], [0.2])
  f.gives([-1.0], [0.0])
  f.gives([2.0], [0.2])
  f.gives([NaN], [0.0])

block sampledReversed:
  let data = "\x00\xff\x33"
  function("<<" & Sampled & "/Size[3]/BitsPerSample 8/Encode[2 0]>>", data).gives(
    [0.25], [0.6]
  )
  function("<<" & Sampled & "/Size[3]/BitsPerSample 8/Decode[1 0]>>", data).gives(
    [0.75], [0.4]
  )
  # /Encode past the grid stops at its ends, /Decode past the range at the range.
  let wide = function(
    "<<" & Sampled & "/Size[3]/BitsPerSample 8/Encode[-2 4]/Decode[-1 3]>>", data
  )
  wide.gives([0.1], [0.0])
  wide.gives([0.5], [1.0])
  wide.gives([0.9], [0.0])

block sampledWidths:
  # Two samples: the lowest and highest, then a pattern whose bits all matter.
  for bits in [1, 2, 4, 8, 12, 16, 24, 32]:
    let dict = "<<" & Sampled & "/Size[2]/BitsPerSample " & $bits & ">>"
    let pattern = 0xA5C3_0F69'u64 shr (32 - bits)
    let packed = pattern shl (64 - 2 * bits)
    var data = ""
    for i in 0 ..< (2 * bits + 7) div 8:
      data.add char((packed shr (56 - 8 * i)) and 0xFF)
    let f = function(dict, data)
    f.gives([0.0], [0.0])
    f.gives([1.0], [float64(pattern) / (pow(2.0, float64(bits)) - 1)])

block sampledOutputs:
  # Three outputs of four bits: the second point starts inside a byte.
  let f = function(
    "<</FunctionType 0/Domain[0 1]/Range[0 15 0 15 0 15]/Size[2]/BitsPerSample 4>>",
    "\x12\x3a\xbc",
  )
  f.gives([0.0], [1.0, 2, 3])
  f.gives([1.0], [10.0, 11, 12])
  f.gives([0.5], [5.5, 6.5, 7.5])

block sampledPlane:
  # The first input varies fastest: rows are 0 10 20 and 30 40 90.
  let f = function(
    "<</FunctionType 0/Domain[0 2 0 1]/Range[0 255]/Size[3 2]/BitsPerSample 8>>",
    "\x00\x0a\x14\x1e\x28\x5a",
  )
  f.gives([1.0, 0.0], [10.0])
  f.gives([0.0, 1.0], [30.0])
  f.gives([2.0, 1.0], [90.0])
  f.gives([0.5, 0.5], [20.0])
  f.gives([1.5, 0.5], [40.0])

block sampledFourInputs:
  # The sample at a corner is the number its inputs spell in binary, the first input lowest.
  var data = ""
  for i in 0 .. 15:
    data.add char(i)
  let f = function(
    "<</FunctionType 0/Domain[0 1 0 1 0 1 0 1]/Range[0 255]/Size[2 2 2 2]/BitsPerSample 8>>",
    data,
  )
  f.gives([1.0, 0, 0, 0], [1.0])
  f.gives([0.0, 0, 0, 1], [8.0])
  f.gives([0.5, 0.25, 0.5, 0.75], [0.5 + 0.5 + 2 + 6])

block sampledSinglePoint:
  let f = function("<<" & Sampled & "/Size[1]/BitsPerSample 8>>", "\x33")
  f.gives([0.0], [0.2])
  f.gives([1.0], [0.2])
  # A domain of one point has no width to divide by.
  let point = function(
    "<</FunctionType 0/Domain[2 2]/Range[0 1]/Size[2]/BitsPerSample 8>>", "\x33\xff"
  )
  point.gives([2.0], [0.2])

block sampledRefused:
  proc sampled(entries: string, data = "\x00\xff"): PdfFunction =
    function("<<" & Sampled & entries & ">>", data)

  refused("lacks /Range"):
    discard function("<</FunctionType 0/Domain[0 1]/Size[2]/BitsPerSample 8>>", "ab")
  refused("fewer samples"):
    discard sampled("/Size[3]/BitsPerSample 8")
  refused("fewer samples"):
    discard function("<<" & Sampled & "/Size[2]/BitsPerSample 8>>")
  refused("fewer samples"):
    discard function(
      "<</FunctionType 0/Domain[0 1 0 1 0 1]/Range[0 1]/BitsPerSample 1" &
        "/Size[2000000000 2000000000 2000000000]>>",
      "ab",
    )
  for size in ["0", "-1", "1.5"]:
    refused("invalid /Size"):
      discard sampled("/Size[" & size & "]/BitsPerSample 8")
  refused("too few numbers in /Size"):
    discard sampled("/BitsPerSample 8")
  for bits in ["0", "3", "33", "-8"]:
    refused("invalid /BitsPerSample"):
      discard sampled("/Size[2]/BitsPerSample " & bits)
  refused("invalid /Order"):
    discard sampled("/Size[2]/BitsPerSample 8/Order 2")
  refused("too few intervals in /Encode"):
    discard function(
      "<</FunctionType 0/Domain[0 1 0 1]/Range[0 1]/Size[1 1]/BitsPerSample 8" &
        "/Encode[0 1]>>",
      "a",
    )
  refused("too few intervals in /Decode"):
    discard function(
      "<</FunctionType 0/Domain[0 1]/Range[0 1 0 1]/Size[1]/BitsPerSample 8/Decode[0 1]>>",
      "ab",
    )
  unsupported("CubicSplineInterpolation"):
    discard sampled("/Size[2]/BitsPerSample 8/Order 3")
  unsupported("SampledFunctionInputs"):
    discard function(
      "<</FunctionType 0/Domain[0 1 0 1 0 1 0 1 0 1]/Range[0 1]" &
        "/Size[1 1 1 1 1]/BitsPerSample 8>>",
      "a",
    )
  doAssert sampled("/Size[2]/BitsPerSample 8/Order 1").outputCount == 1

block stitching:
  let f = function(
    "<<" & Stitching & "/Bounds[0.25 0.5]/Encode[0 1 0 1 1 0]/Functions[" & Linear &
      Falling & "<</FunctionType 2/Domain[0 1]/N 2/C1[4]>>]>>"
  )
  f.gives([0.0], [0.0])
  f.gives([0.125], [0.5])
  # A bound belongs to the part above it, the end of the domain to the last part.
  f.gives([0.25], [1.0])
  f.gives([0.375], [0.5])
  f.gives([0.5], [4.0])
  f.gives([0.75], [1.0])
  f.gives([1.0], [0.0])
  f.gives([-1.0], [0.0])
  f.gives([2.0], [0.0])

block stitchingEdges:
  let one = function(
    "<<" & Stitching & "/Bounds[]/Encode[0 0.5]/Range[0.1 1]/Functions[" & Linear & "]>>"
  )
  one.gives([1.0], [0.5])
  one.gives([0.0], [0.1])
  # An empty part between equal bounds is passed over; one at the end is a single point.
  let equal = function(
    "<<" & Stitching & "/Bounds[0.5 0.5 1]/Encode[0 1 0 1 0 1 0.25 1]/Functions[" &
      Linear & Falling & Linear & Linear & "]>>"
  )
  equal.gives([0.5], [0.0])
  equal.gives([0.75], [0.5])
  equal.gives([1.0], [0.25])

block stitchingRefused:
  proc stitched(entries: string): PdfFunction =
    function("<<" & Stitching & entries & ">>")

  refused("lacks /Functions"):
    discard stitched("/Bounds[]/Encode[0 1]")
  refused("/Functions of a PDF function is not an array"):
    discard stitched("/Bounds[]/Encode[0 1]/Functions " & Linear)
  refused("has no parts"):
    discard stitched("/Bounds[]/Encode[]/Functions[]")
  refused("too few numbers in /Bounds"):
    discard stitched("/Bounds[]/Encode[0 1 0 1]/Functions[" & Linear & Linear & "]")
  refused("too few intervals in /Encode"):
    discard stitched("/Bounds[.5]/Encode[0 1]/Functions[" & Linear & Linear & "]")
  for bounds in ["0.6 0.5", "-1 0.5", "0.5 2"]:
    refused("/Bounds of a PDF function out of order"):
      discard stitched(
        "/Bounds[" & bounds & "]/Encode[0 1 0 1 0 1]/Functions[" & Linear & Linear &
          Linear & "]"
      )
  refused("differ in their outputs"):
    discard stitched(
      "/Bounds[.5]/Encode[0 1 0 1]/Functions[" & Linear &
        "<</FunctionType 2/Domain[0 1]/N 1/C0[0 0]/C1[1 1]>>]"
    )
  refused("/Range of a PDF function does not match"):
    discard stitched("/Range[0 1 0 1]/Bounds[]/Encode[0 1]/Functions[" & Linear & "]")
  refused("must have one input"):
    discard function(
      "<</FunctionType 3/Domain[0 1 0 1]/Bounds[]/Encode[0 1]/Functions[" & Linear &
        "]>>"
    )
  let plane = toPdf(
    parsed("<</FunctionType 0/Domain[0 1 0 1]/Range[0 1]/Size[1 1]/BitsPerSample 8>>").dictVal,
    "a",
  )
  refused("stitched PDF function must have one input"):
    discard parseFunction(
      parsed("<<" & Stitching & "/Bounds[]/Encode[0 1]/Functions[1 0 R]>>"),
      resolver(@[plane]),
    )

block references:
  let table =
    toPdf(parsed("<<" & Sampled & "/Size[2]/BitsPerSample 5 0 R>>").dictVal, "\x00\xff")
  let objects = @[
    parsed(
      "<</FunctionType 3/Domain 3 0 R/Bounds[4 0 R]/Encode[0 1 1 0]/Functions 6 0 R>>"
    ),
    table,
    parsed("[0 1]"),
    parsed("0.5"),
    parsed("8"),
    parsed("[2 0 R 7 0 R]"),
    parsed("2 0 R"),
  ]
  # The same part twice is no loop.
  let f = parseFunction(toPdf(PdfRef(num: 1)), resolver(objects))
  f.gives([0.25], [0.5])
  f.gives([0.5], [1.0])
  f.gives([1.0], [0.0])
  # Nor is the same number twice.
  parseFunction(
    parsed("<<" & Exponential & "/N 1/C0[4 0 R 0]/C1[4 0 R 4 0 R]>>"), resolver(objects)
  )
    .gives([0.5], [0.5, 0.25])
  # An optional entry that refers to nothing counts as absent.
  function("<<" & Exponential & "/N 1/C1 9 0 R>>").gives([0.5], [0.5])

block selfReference:
  let itself = "<<" & Stitching & "/Bounds[]/Encode[0 1]/Functions[1 0 R]>>"
  refused("refers back to itself"):
    discard parseFunction(parsed(itself), resolver(@[parsed(itself)]))
  refused("refers back to itself"):
    discard parseFunction(toPdf(PdfRef(num: 1)), resolver(@[parsed(itself)]))
  let other = "<<" & Stitching & "/Bounds[]/Encode[0 1]/Functions[2 0 R]>>"
  refused("refers back to itself"):
    discard
      parseFunction(toPdf(PdfRef(num: 1)), resolver(@[parsed(other), parsed(itself)]))
  refused("refers back to itself"):
    discard
      parseFunction(parsed("1 0 R"), resolver(@[parsed("2 0 R"), parsed("1 0 R")]))
  limited("maxReferenceHops"):
    var chain: seq[PdfObject]
    for i in 1 .. 40:
      chain.add toPdf(PdfRef(num: int32(i + 1)))
    discard parseFunction(parsed("1 0 R"), resolver(chain))

proc nested(levels: int): string =
  ## A function of `levels` levels, each stitching just the next.
  result = Linear
  for i in 2 .. levels:
    result = "<<" & Stitching & "/Bounds[]/Encode[0 1]/Functions[" & result & "]>>"

block totals:
  # Parsing the text nests two containers a level, so the depth of functions is set lower.
  let options = PdfLimits(maxDepth: 5)
  parseFunction(parsed(nested(5)), noObjects, options).gives([0.5], [0.5])
  limited("maxDepth"):
    discard parseFunction(parsed(nested(6)), noObjects, options)

  # No option raises the depth past the library's own.
  var chain: seq[PdfObject]
  for i in 2 .. MaxPdfDepth + 1:
    chain.add parsed(
      "<<" & Stitching & "/Bounds[]/Encode[0 1]/Functions[" & $i & " 0 R]>>"
    )
  chain.add parsed(Linear)
  let deepest = PdfLimits(maxDepth: high(int))
  parseFunction(chain[1], resolver(chain), deepest).gives([0.5], [0.5])
  limited("maxDepth"):
    discard parseFunction(chain[0], resolver(chain), deepest)

  proc wide(partCount: int): PdfObject =
    parsed(
      "<<" & Stitching & "/Bounds[" & repeat("0 ", partCount - 1) & "]/Encode[" &
        repeat("0 1 ", partCount) & "]/Functions[" & repeat("1 0 R ", partCount) & "]>>"
    )

  # The stitching function itself is one of the total.
  let line = resolver(@[parsed(Linear)])
  parseFunction(wide(MaxFunctionParts - 1), line).gives([0.5], [0.5])
  limited("maxFunctionParts"):
    discard parseFunction(wide(MaxFunctionParts), line)

  # Ten levels that each use the next one ten times would be ten billion functions.
  var shared: seq[PdfObject]
  for i in 2 .. 11:
    shared.add parsed(
      "<<" & Stitching & "/Bounds[0 0 0 0 0 0 0 0 0]/Encode[" & repeat("0 1 ", 10) &
        "]/Functions[" & repeat($i & " 0 R ", 10) & "]>>"
    )
  shared.add parsed(Linear)
  limited("maxFunctionParts"):
    discard parseFunction(shared[0], resolver(shared))

  # Two uses of one table hold its data twice.
  let table = toPdf(
    parsed("<<" & Sampled & "/Size[2]/BitsPerSample 8>>").dictVal, repeat('a', 100)
  )
  let twice = "<<" & Stitching & "/Bounds[.5]/Encode[0 1 0 1]/Functions[1 0 R 1 0 R]>>"
  discard parseFunction(
    parsed(twice), resolver(@[table]), PdfLimits(maxDecodedStreamBytes: 200)
  )
  limited("maxDecodedStreamBytes"):
    discard parseFunction(
      parsed(twice), resolver(@[table]), PdfLimits(maxDecodedStreamBytes: 199)
    )

block noAllocation:
  let table =
    toPdf(parsed("<<" & Sampled & "/Size[2]/BitsPerSample 8>>").dictVal, "\x00\xff")
  let f = parseFunction(
    parsed(
      "<<" & Stitching & "/Bounds[.5]/Encode[0 1 0 1]/Functions[1 0 R " & Linear & "]>>"
    ),
    resolver(@[table]),
  )
  var outputs = [0.0]
  let start = getAllocStats()
  f.eval([0.25], outputs)
  f.eval([0.75], outputs)
  let evaluated = getAllocStats()
  doAssert evaluated == start, "eval allocated memory"
  # The counter runs only with the define in this file's .nims.
  discard newSeq[int](outputs.len)
  doAssert getAllocStats() != evaluated, "allocations are not counted"

block fuzzTwin:
  let seeds = functionSeeds()
  for i, seed in seeds:
    # The last seed is a function that contains itself.
    doAssert checkFunction(seed.toOpenArrayByte(0, seed.high)) == (i < seeds.high), seed
    for stop in 0 .. seed.len:
      checkFunction(seed.toOpenArrayByte(0, stop - 1))
    for at in 0 ..< seed.len:
      for c in ['0', '9', '-', ' ', '\xff']:
        var damaged = seed
        damaged[at] = c
        checkFunction(damaged.toOpenArrayByte(0, damaged.high))
