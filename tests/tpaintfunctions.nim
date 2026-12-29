## Checks reading and evaluating PDF functions against values worked out by hand.
## Before the module existed, importing it failed. Each `refused`, `limited` and
## `unsupported` case below failed with the check it is about removed, and the clipping cases with
## the clip removed. The cases of `cubicOrder`, `exponentUnfit`, `calculatorWholeReals`,
## `calculatorClipped` and `calculatorStackCheck` failed while such functions were refused, or
## were refused only by `eval`.
##
## Guards, each removed alone, and the block that then failed:
## the clip of the outputs to /Range: `exponentialRange`; the clip of the product in type 2,
## the zero difference there, and clipping the product, not the power alone: `powerOverflow`;
## refusing a program that no way gets through: `calculatorStackCheck`; the largest radix value,
## the base range, the digit below the base, and for a number with an exponent the characters,
## the full length, the finiteness, the digit before it and an exponent of any length, and the
## length limit of both forms: `calculatorPostScriptNumbers`; the end of a word at a
## vertical tab: `calculatorSyntax`; reading a program whose computed count can never fit:
## `calculatorStackCheck`; for the work of a call the count of a `roll` behind a jump, that
## of one no run gets to, and the most that a run may take: `workOfACall`.

import std/[assertions, math, strutils]
import nimPDFio/[limits, objects, parser]
import nimPDFio/paint/[calculator, functions]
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

  # The product is kept finite, not the power alone, which here is past `MaxNumber`.
  let tiny = "0." & repeat('0', 38) & "1"
  function("<</FunctionType 2/Domain[0 10]/N 40/C1[" & tiny & "]>>").gives(
    [10.0], [10.0]
  )

  # The sum is kept finite, not the product: from 3e38 to -3e38 it is twice too large.
  let huge = "3" & repeat('0', 38)
  function("<</FunctionType 2/Domain[0 1]/N 1/C0[" & huge & "]/C1[-" & huge & "]>>")
    .gives([1.0], [-3e38])

block exponentUnfit:
  # A fractional power of a negative number has no value: the lower end of the range, or 0.
  let root = "<</FunctionType 2/Domain[-1 1]/N 0.5/C0[0 1]/C1[1 0]"
  function(root & ">>").gives([-0.25], [0.0, 0])
  function(root & ">>").gives([0.25], [0.5, 0.5])
  let ranged = function(root & "/Range[0.2 1 -3 1]>>")
  ranged.gives([-0.25], [0.2, -3])
  ranged.gives([0.25], [0.5, 0.5])
  # A negative power of zero is infinite, and clipped like any number too large.
  let inverse = "<</FunctionType 2/Domain[-1 1]/N -1/C0[0 1 5]/C1[1 0 5]"
  function(inverse & "/Range[-9 9 -9 9 0 9]>>").gives([0.0], [9.0, -9, 5])
  function(inverse & ">>").gives([0.5], [2.0, -1, 5])
  let unclipped = function(inverse & ">>").values(0.0)
  doAssert unclipped[0] > 1e30 and unclipped[0] < Inf, $unclipped

block exponentialRefused:
  refused("invalid number in /N"):
    discard function("<<" & Exponential & ">>")
  refused("invalid number in /N"):
    discard function("<<" & Exponential & "/N(1)>>")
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
  unsupported("SampledFunctionInputs"):
    discard function(
      "<</FunctionType 0/Domain[0 1 0 1 0 1 0 1 0 1]/Range[0 1]" &
        "/Size[1 1 1 1 1]/BitsPerSample 8>>",
      "a",
    )

block cubicOrder:
  const Table = "<<" & Sampled & "/Size[4]/BitsPerSample 8"
  let data = "\x00\xff\x33\x00"
  let cubic = function(Table & "/Order 3>>", data)
  doAssert cubic.isApproximated
  cubic.gives([0.5], [0.6])
  for exact in [function(Table & ">>", data), function(Table & "/Order 1>>", data)]:
    doAssert not exact.isApproximated
    exact.gives([0.5], [0.6])
  doAssert not function(Linear).isApproximated

  # A function made of parts is as exact as the least exact one, at any depth.
  proc stitched(entries: string): PdfFunction =
    let table = toPdf(parsed(Table & entries & ">>").dictVal, data)
    let pair = parsed(
      "<<" & Stitching & "/Bounds[.5]/Encode[0 1 0 1]/Functions[" & Linear & "1 0 R]>>"
    )
    parseFunction(
      parsed("<<" & Stitching & "/Bounds[]/Encode[0 1]/Functions[2 0 R]>>"),
      resolver(@[table, pair]),
    )

  doAssert stitched("/Order 3").isApproximated
  doAssert not stitched("/Order 1").isApproximated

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

proc calculator(program: string, outputCount = 1, inputCount = 1): PdfFunction =
  ## A function whose domain and range are wide enough to leave numbers alone.
  function(
    "<</FunctionType 4/Domain[" & repeat("-9999 9999 ", inputCount) & "]/Range[" &
      repeat("-9999999999 9999999999 ", outputCount) & "]>>",
    program,
  )

proc results(program: string, outputCount = 1): seq[float64] =
  ## What a program leaves on the stack above its input, zero.
  calculator(program, outputCount).values(0.0)

proc real(x: SomeNumber): float64 =
  float64(x)

template computes(program: string, expected: varargs[float64, real]) =
  block:
    let got = results("{" & program & "}", expected.len)
    doAssert near(got, expected), program & ": " & $got

template holds(program: string, expected: bool) =
  ## The program leaves a boolean.
  computes(program & " {1} {0} ifelse", float64(ord(expected)))

block calculatorArithmetic:
  computes("-3 abs 3.5 abs", 3, 3.5)
  computes("3 4 add 9.5 1 add", 7, 10.5)
  computes("3 4 sub 1.5 1 sub", -1, 0.5)
  computes("3 -4 mul .5 5 mul", -12, 2.5)
  computes("3 2 div 4 2 div", 1.5, 2)
  computes("7 2 idiv -7 2 idiv", 3, -3)
  computes("5 3 mod 5 2 mod -5 3 mod", 2, 1, -2)
  computes("4.5 neg -3 neg", -4.5, 3)
  computes("3.2 ceiling -4.8 ceiling 99 ceiling", 4, -4, 99)
  computes("3.2 floor -4.8 floor 99 floor", 3, -5, 99)
  computes("3.2 round 6.5 round -4.8 round -6.5 round 99 round", 3, 7, -5, -6, 99)
  computes("3.2 truncate -4.8 truncate 99 truncate", 3, -4, 99)
  computes("2.25 sqrt 0 sqrt", 1.5, 0)
  computes("0 sin 30 sin 90 sin -90 sin 750 sin", 0, 0.5, 1, -1, 0.5)
  computes("0 cos 60 cos 90 cos 180 cos", 1, 0.5, 0, -1)
  computes("0 1 atan 1 0 atan -100 0 atan 4 4 atan 0 -1 atan", 0, 90, 270, 45, 180)
  computes("9 0.5 exp -9 -1 exp 2 10 exp", 3, -1 / 9, 1024)
  computes("10 ln 100 ln 1 ln", 2.302585092994046, 4.605170185988092, 0)
  computes("10 log 100 log", 1, 2)
  computes("3.7 cvi -47.8 cvi 520 cvi", 3, -47, 520)
  computes("3 cvr", 3)

block calculatorIntegers:
  computes("7 abs 1 add 2 mul 1 sub neg round 2 idiv", -7)
  computes("7.9 cvi 2 idiv", 3)
  # Past 32 bits a number stays what it is.
  computes("2147483647 1 add", 2147483648.0)
  computes("-2147483648 neg", 2147483648.0)
  computes("-2147483648 -1 idiv", 2147483648.0)
  computes("4000000000", 4000000000.0)
  computes("4000000000 cvi -2147483649.5 cvi", 4000000000.0, -2147483649.0)
  computes("4000000000 2 idiv 4000000001 2 mod", 2000000000.0, 1)

block calculatorWholeReals:
  for real in ["7.0", "7 cvr", "14 2 div", "49 sqrt", "7.2 floor", "3.5 2 mul"]:
    computes(real & " 2 idiv", 3)
    computes("-15 " & real & " idiv", -2)
  computes("7.0 4.0 mod 7 4.0 mod", 3, 3)
  computes("7.0 3.0 bitshift", 56)
  computes("5.0 3 and 5 2.0 or 5.0 3.0 xor 52.0 not", 1, 7, 6, -53)
  computes("1 2 2.0 copy", 1, 2, 1, 2)
  computes("1 2 1.0 index", 1, 2, 1)
  computes("1 2 3 3.0 1.0 roll", 3, 1, 2)

block calculatorLogic:
  holds("true", true)
  holds("false", false)
  holds("4.0 4 eq", true)
  holds("4 5 eq", false)
  holds("true true eq", true)
  holds("true 1 eq", false)
  holds("4 5 ne", true)
  holds("4 4 ne", false)
  holds("5 4 gt", true)
  holds("4 4 gt", false)
  holds("4 4 ge", true)
  holds("3 4 ge", false)
  holds("3 4 lt", true)
  holds("4 4 lt", false)
  holds("4 4 le", true)
  holds("5 4 le", false)
  holds("true false and", false)
  holds("true true and", true)
  holds("true false or", true)
  holds("false false or", false)
  holds("true true xor", false)
  holds("true false xor", true)
  holds("true not", false)
  computes("99 1 and 52 7 and", 1, 4)
  computes("17 5 or", 21)
  computes("7 3 xor 12 3 xor", 4, 15)
  computes("52 not", -53)
  computes("7 3 bitshift 142 -3 bitshift", 56, 17)
  computes("1 31 bitshift 1 32 bitshift 1 -32 bitshift", -2147483648.0, 0, 0)
  computes("-1 -28 bitshift", 15)

block calculatorStack:
  computes("1 2 3 pop", 1, 2)
  computes("1 2 exch", 2, 1)
  computes("1 dup", 1, 1)
  computes("1 2 3 2 copy", 1, 2, 3, 2, 3)
  computes("1 2 0 copy", 1, 2)
  computes("1 2 3 0 index", 1, 2, 3, 3)
  computes("1 2 3 2 index", 1, 2, 3, 1)
  computes("1 2 3 3 1 roll", 3, 1, 2)
  computes("1 2 3 3 -1 roll", 2, 3, 1)
  computes("1 2 3 3 0 roll", 1, 2, 3)
  computes("1 2 3 2 5 roll", 1, 3, 2)
  computes("1 2 3 3 2147483647 roll", 3, 1, 2)
  computes("1 2 0 7 roll", 1, 2)

block calculatorConditions:
  computes("5 true {pop 6} if", 6)
  computes("5 false {pop 6} if", 5)
  computes("true {1}{2} ifelse false {1}{2} ifelse", 1, 2)
  computes("5 true {} if false {}{} ifelse", 5)
  let sign = calculator(
    "{dup 0 lt {pop -1} {dup 0 gt {5 gt {2} {1} ifelse} {pop 0} ifelse} ifelse}"
  )
  for (x, y) in {-3.0: -1.0, 0.0: 0.0, 3.0: 1.0, 7.0: 2.0}:
    sign.gives([x], [y])
  let clamped = calculator("{dup 1 gt {pop 1 dup 0 gt {2 mul} if} if}")
  clamped.gives([0.5], [0.5])
  clamped.gives([9.0], [2.0])

block calculatorSyntax:
  computes("% a comment } {" & "\r1%\n2 add", 3)
  computes("1 true{2}if", 1, 2)
  computes("1\v3\vadd", 4)
  computes("true\v{1}\v{2}\vifelse\v3", 1, 3)
  doAssert results("  %x" & "\n{4}\n%end\n\x00") == @[4.0]
  refused("lacks its opening brace at byte 0"):
    discard calculator("")
  refused("lacks its opening brace at byte 1"):
    discard calculator(" 1 }")
  refused("unterminated PDF calculator function at byte 3"):
    discard calculator("{1 ")
  refused("expected if in a PDF calculator function at byte 10"):
    discard calculator("{true {1 }")
  refused("data after the end of a PDF calculator function at byte 4"):
    discard calculator("{1} }")
  refused("unknown operator in a PDF calculator function at byte 3"):
    discard calculator("{1 foo}")
  for word in ["if", "ifelse", "Add", "ab_s", "(push)", "inf"]:
    refused(" at byte 1"):
      discard calculator("{" & word & "}")
  refused("expected if in a PDF calculator function at byte 9"):
    discard calculator("{true {1}ifelse}")
  refused("expected ifelse in a PDF calculator function at byte 12"):
    discard calculator("{true {1}{2}if}")
  refused("unexpected token in a PDF calculator function at byte 1"):
    discard calculator("{/abs}")
  refused("calculator PDF function lacks /Range"):
    discard function("<</FunctionType 4/Domain[0 1]>>", "{}")

block calculatorPostScriptNumbers:
  computes("1e2 1.5e-2 1E+2 -.5e1 2.e1", 100, 0.015, 100, -5, 20)
  computes("16#10 8#17 2#101 36#z 16#fF", 16, 15, 5, 35, 255)
  computes("16#FFFFFFFF 16#80000000 16#7FFFFFFF", -1, -2147483648.0, 2147483647)
  computes("1e2% note\n1e-400\v", 100, 0)
  # In 64 bits the exponents are 1, 2 and 2.
  computes(
    "1e-18446744073709551617 0e18446744073709551618 1e0000000000000000000002", 0, 0, 100
  )
  for word in [
    "1e", "1e+", ".e1", "1e1.5", "1ee1", "1_0e1", "1e400", "-1e400", "16#", "#1", "1#0",
    "37#1", "16#G", "2#2", "-16#1", "+16#1", "16#1.0", "16#100000000",
    "99999999999999999999#1", "1e18446744073709551618", "-1e18446744073709551618",
    "1e999999999999999999999999999999",
  ]:
    refused(" at byte 1"):
      discard calculator("{" & word & "}")
  refused("unknown operator"):
    discard calculator("{e5}")
  limited("maxNumberBytes"):
    discard calculator("{1e" & repeat('0', PdfLimits().maxNumberBytes) & "}")

block calculatorClipped:
  # The range ends where the clipped result shows, whether it is the largest or the lowest.
  const Most = 9999999999.0
  for program in [
    "1 0 div", "1 0.0 div", "7 0 idiv", "7.0 0.0 idiv", "0 -1 exp", "10 999 exp",
    "10 300 exp dup mul", "10 308 exp dup add", "1 0 div cvi", "1 0 div round",
    "1 0 div 2 idiv",
  ]:
    computes(program, Most)
  for program in ["-1 0 div", "-7 0 idiv", "0 ln", "0 log", "10 308 exp neg dup add"]:
    computes(program, -Most)
  # No number at all.
  for program in [
    "0 0 div", "0 0 idiv", "0 0 mod", "7 0 mod", "-1 sqrt", "-1 ln", "-1 log",
    "-8 0.5 exp", "0 0 atan", "0 0 neg atan",
  ]:
    computes(program, 0)
  # A zero has no sign that would turn the result round.
  computes("1 0 neg div 1 0 -5 mul div 1 -0.0 div", Most, Most, Most)
  # The program goes on with the clipped number.
  computes("0 0 div 5 add 1 0 div 0 gt {8} {9} ifelse", 5, 8)
  # Integer operators keep to numbers a float64 holds exactly.
  computes("1 0 div 9007199254740992 idiv", 1)
  computes("1 0 div 1 and 1 0 div 1 bitshift", 0, 0)
  # Infinity divided by itself would be no number.
  computes("1 0 div dup div", 1)

  # One bad input leaves the others alone, and is clipped to the range of the function.
  let inverse = function(
    "<</FunctionType 4/Domain[-1 1]/Range[-5 5 0.5 5]>>", "{1 1 index div exch dup div}"
  )
  inverse.gives([0.5], [2.0, 1])
  inverse.gives([0.0], [5.0, 0.5])
  inverse.gives([-0.5], [-2.0, 1])

block calculatorStackCheck:
  # Refused before any run: no way through the program leaves enough on the stack.
  for program in [
    "pop pop", "pop dup", "exch", "add", "pop abs", "pop not", "pop {1} if", "pop 1 eq",
    "pop 1 and", "1 roll pop pop", "pop index", "pop copy", "pop pop 1 1",
    "true {pop pop} {pop pop} ifelse 1", "true {pop} {pop} ifelse pop",
    "true {1} {pop} ifelse pop pop pop",
  ]:
    refused("stack is empty"):
      discard calculator("{" & program & "}")
  refused("stack is empty in a PDF calculator function at byte 13"):
    discard calculator("{pop 1 1 add add}")
  for program in [
    "-1 copy", "2 copy", "-1 index", "2 index", "1 index", "-1 0 roll", "2 0 roll",
    "true {1} if 3 copy",
  ]:
    refused("count does not fit the stack"):
      discard calculator("{" & program & "}")
  refused("fewer values than outputs at the end of a PDF calculator function at byte 3"):
    discard calculator("{1}", 3)
  refused("fewer values than outputs"):
    discard calculator("{true {pop} {pop} ifelse}")
  refused("fewer values than outputs"):
    discard function("<</FunctionType 4/Domain[0 1]/Range[0 1 0 1]>>", "{}")
  # What some way through the program provides for is read, and runs that way.
  computes("true {1 2} {} ifelse add", 3)
  computes("true {1 2} if add", 3)
  computes("1 2 true {2} {1} ifelse copy", 1, 2, 1, 2)
  computes("1 2 3 3 true {1} {2} ifelse roll", 3, 1, 2)
  computes("1 2 3 true {3} {9} ifelse 1 roll", 3, 1, 2)
  computes("1 2 1 1 add copy pop pop add", 3)
  computes("7 true {1} {5} ifelse index", 7, 0)
  # A branch that would take too much is read, and fails only when a run takes it.
  computes("false {pop pop} if 1", 1)
  computes("true {1} {pop pop} ifelse", 1)
  computes("false {pop pop} {2} ifelse", 2)
  computes("false {5 copy} if 1", 1)
  computes("false {pop add {1} {2} ifelse} if 3", 3)
  computes("false {pop pop 9} {2} ifelse 1 copy", 2, 2)
  for program in ["true {pop pop} if 1", "false {1} {pop pop} ifelse"]:
    let f = calculator("{" & program & "}")
    refused("stack is empty"):
      discard f.values(0.0)
  refused("count does not fit the stack"):
    discard results("{true {5 copy} if 1}")
  # No way through works, but only a run finds out what 1 and 1 add up to.
  let doomed = calculator("{1 1 add copy}")
  refused("count does not fit the stack"):
    discard doomed.values(0.0)
  # Each of these could double the stack, as far as reading the program can tell.
  computes(repeat("0 cvi copy ", 100), 0)

block calculatorOperands:
  # The checks of a run, for what depends on the way through the program.
  for program in ["false {1 2} if add", "true {pop} if", "false {1} if pop pop 1"]:
    refused("stack is empty"):
      discard results("{" & program & "}")
  refused("stack is empty in a PDF calculator function at byte 16"):
    discard results("{false {1 2} if add}")
  for count in ["-1 cvi", "2 cvi"]:
    for operator in ["copy", "index", "0 roll"]:
      refused("count does not fit the stack"):
        discard results("{" & count & " " & operator & "}")
  refused("count does not fit the stack"):
    discard results("{1 0 div copy}")
  refused("index is past the stack"):
    discard results("{1 cvi index}")
  for program in [
    "true abs", "true 1 add", "1 true lt", "true sqrt", "true cvi", "true"
  ]:
    refused("expected a number"):
      discard results("{" & program & "}")
  for program in [
    "1.5 1 bitshift", "1 1.5 mod", "7.5 2 idiv", "true 2 idiv", "0.5 copy",
    "1 0.5 index", "true copy", "1 1.5 roll",
  ]:
    refused("expected an integer"):
      discard results("{" & program & "}")
  for program in ["1 {2} if", "1.0 {2}{3} ifelse"]:
    refused("expected a boolean"):
      discard results("{" & program & "}")
  refused("expected an integer or a boolean"):
    discard results("{1.5 not}")
  for program in ["true 1 and", "1 true or", "1.5 1 or", "1 1.5 xor"]:
    refused("expected two integers or two booleans"):
      discard results("{" & program & "}")

block calculatorLimits:
  # The input is the first of the hundred values.
  doAssert results("{" & repeat("7 ", MaxCalculatorStack - 1) & "}") == @[7.0]
  limited("maxCalculatorStack"):
    discard results("{" & repeat("7 ", MaxCalculatorStack) & "}")
  limited("maxCalculatorStack"):
    discard results("{" & repeat("7 ", 59) & "50 copy}")

  let longest = "{" & repeat("neg ", MaxCalculatorLength) & "}"
  doAssert results(longest) == @[0.0]
  limited("maxCalculatorLength"):
    discard calculator("{" & repeat("neg ", MaxCalculatorLength + 1) & "}")
  # The programs of all parts are counted together.
  let part =
    toPdf(parsed("<</FunctionType 4/Domain[0 1]/Range[0 1]>>").dictVal, longest)
  limited("maxCalculatorLength"):
    discard parseFunction(
      parsed("<<" & Stitching & "/Bounds[.5]/Encode[0 1 0 1]/Functions[1 0 R 1 0 R]>>"),
      resolver(@[part]),
    )

  # A thousand rolls of 97 values pass the limit, although the program is short.
  let full = "{" & repeat("7 ", 97)
  doAssert results(full & repeat("97 1 roll ", 900) & "}") == @[7.0]
  limited("maxCalculatorWork"):
    discard results(full & repeat("97 1 roll ", 1100) & "}")

  proc nestedProgram(levels: int): string =
    # The braces of the program itself are a level.
    "{5" & repeat(" true {", levels - 1) & repeat("} if", levels - 1) & "}"

  doAssert results(nestedProgram(MaxPdfDepth)) == @[5.0]
  limited("maxDepth"):
    discard calculator(nestedProgram(MaxPdfDepth + 1))
  limited("maxDepth"):
    discard calculator(repeat("{", 100_000))
  # The caller can lower the depth, not raise it.
  let empty = parsed("<</FunctionType 4/Domain[0 1]/Range[0 1]>>").dictVal
  for (levels, maxDepth) in {3: 2, MaxPdfDepth + 1: high(int)}:
    limited("maxDepth"):
      discard parseFunction(
        toPdf(empty, nestedProgram(levels)), noObjects, PdfLimits(maxDepth: maxDepth)
      )

block calculatorFunction:
  # The inputs lie on the stack in order, the outputs come off it likewise, both clipped.
  let f = function(
    "<</FunctionType 4/Domain[0 1 0 10]/Range[0 5 -1 1 0 100]>>",
    "{2 copy add 3 1 roll sub 42}",
  )
  f.gives([1.0, 2.0], [3.0, -1.0, 42.0])
  f.gives([9.0, 3.5], [4.5, -1.0, 42.0])
  f.gives([0.5, 99.0], [5.0, -1.0, 42.0])
  # What lies below the outputs is left alone.
  calculator("{1 2 3}", 2).gives([0.0], [2.0, 3.0])

block refusedFreed:
  # Failed while the entries were read inside the constructor of the function.
  let refusals = [
    "<<" & Stitching & "/Encode[0 1 0 1]/Functions[" & Linear & Linear & "]>>",
    "<<" & Stitching & "/Bounds[]/Functions[" & Linear & "]>>",
  ]
  for dict in refusals:
    proc refuse() =
      try:
        discard function(dict)
        doAssert false, "not refused: " & dict
      except PdfSyntaxError:
        discard

    refuse()
    let occupied = getOccupiedMem()
    for i in 1 .. 100:
      refuse()
    doAssert getOccupiedMem() == occupied, "memory kept after refusing " & dict

block noAllocation:
  let table =
    toPdf(parsed("<<" & Sampled & "/Size[2]/BitsPerSample 8>>").dictVal, "\x00\xff")
  let program = toPdf(
    parsed("<</FunctionType 4/Domain[0 1]/Range[0 1]>>").dictVal,
    "{dup 0.8 lt {1 1 roll} {dup mul sqrt 1 copy pop} ifelse}",
  )
  let f = parseFunction(
    parsed(
      "<<" & Stitching & "/Bounds[.3 .6]/Encode[0 1 0 1 0 1]/Functions[1 0 R " & Linear &
        " 2 0 R]>>"
    ),
    resolver(@[table, program]),
  )
  var outputs = [0.0]
  let start = getAllocStats()
  for x in [0.25, 0.5, 0.7, 0.9]:
    f.eval([x], outputs)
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

block workOfACall:
  # Known without a call, so that nothing in a program can hide it.
  proc program(source: string): int =
    function("<</FunctionType 4/Domain[0 1]/Range[0 1]>>", source).work

  doAssert program("{}") == 0
  doAssert program("{1 mul}") == 2
  # Both branches count: unless, a, jump, b.
  doAssert program("{0.5 gt {1} {0} ifelse}") == 6
  # `roll` turns 3 values, as many as the stack can hold when the count is worked out, and
  # so it does when a branch was passed on the way to it.
  doAssert program("{dup dup 3 1 roll}") == 5 + 3
  doAssert program("{dup dup 2 1 add 1 roll}") == 7 + 5
  doAssert program("{dup dup 0.5 gt {3} {1} ifelse 1 roll}") == 10 + 4
  # One that no run gets to turns nothing.
  doAssert program("{0.5 gt {pop pop pop 1 1 roll} {1} ifelse}") == 11
  doAssert program("{" & "1 ".repeat(90) & "90 1 roll ".repeat(2000) & "}") ==
    MaxCalculatorWork
  const Line = "<</FunctionType 2/Domain[0 1]/N 1/C0[0 0 0]/C1[1 1 1]>>"
  doAssert function(Line).work == 3
  doAssert function(
    "<</FunctionType 3/Domain[0 1]/Bounds[]/Encode[0 1]/Functions[" & Line & "]>>"
  ).work == 4 + 3
  # Four corners of three samples.
  doAssert function(
    "<</FunctionType 0/Domain[0 1 0 1]/Range[0 1 0 1 0 1]/Size[2 2]/BitsPerSample 8>>",
    "123456789abc",
  ).work == 12
