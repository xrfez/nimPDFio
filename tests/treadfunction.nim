## Checks that a function is read out of a file: its streams unpacked, its parts and values
## followed. What a function of each type gives is checked in tpaintfunctions.nim.
##
## Seen to fail: with a `readFunction` that refuses everything, each block with a function
## that is used; with one that gives the same function for everything, each block with one
## that is refused. In functionreader.nim, without the refusal of a stream `streamByValue`
## failed, without unpacking `packed`, without the bound on packed bytes `packedParts`,
## with `lookUp` in place of the budget `sharedByThousand`, and without the limits of the
## reader `depth`.

import std/[assertions, sequtils, strutils]
import nimPDFio/[limits, objects, reader]
import nimPDFio/draw/functionreader
import nimPDFio/paint/functions
from nimPDFio/draw/resources import ValueBudget
import ./fuzz/[fdocpages, fdrawfunction]

const
  Linear = "<</FunctionType 2/Domain[0 1]/N 1>>"
  Table = "/FunctionType 0/Domain[0 1]/Range[0 1]/Size[3]/BitsPerSample 8"
  Samples = "\x00\xff\x33"
  Program = "/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]"
  First = PdfRef(num: 1)

func streamOf(dict, data: string): string =
  "<<" & dict & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

func stitched(parts: string): string =
  ## Half of the inputs go to each of two parts, the whole range of it.
  "<</FunctionType 3/Domain[0 1]/Bounds[0.5]/Encode[0 1 0 1]/Functions " & parts & ">>"

func stitchedTimes(part: string, count: int): string =
  ## The same part `count` times.
  "<</FunctionType 3/Domain[0 1]/Bounds[" & "0.5 ".repeat(count - 1) & "]/Encode[" &
    "0 1 ".repeat(count) & "]/Functions[" & repeat(part & " ", count) & "]>>"

func stored(data: string): string =
  ## Zlib data with one block that is not compressed, so that it can be cut anywhere.
  var a, b = 0
  for c in data:
    a = (a + ord(c) + (if a == 0 and b == 0: 1 else: 0)) mod 65521
    b = (b + a) mod 65521
  let size = data.len
  result = "\x78\x01\x01"
  for value in [size, size xor 0xFFFF]:
    result.add char(value and 0xFF)
    result.add char(value shr 8)
  result.add data
  for value in [b, a]:
    result.add char(value shr 8)
    result.add char(value and 0xFF)

proc read(objects: varargs[string]): PdfFunction =
  ## Object 1, by its reference. The reader is gone when it returns.
  var r = openPdf(fileOf(objects))
  result = r.readFunction(ValueBudget(), toPdf(First))

proc gives(f: PdfFunction, input: float64, expected: openArray[float64]) =
  var got = newSeq[float64](f.outputCount)
  f.eval([input], got)
  doAssert got.len == expected.len and
    zip(got, @expected).allIt(abs(it[0] - it[1]) < 1e-6), $got

template refused(part: string, body: untyped) =
  ## The body raises a syntax error whose message holds `part`.
  block:
    var message = ""
    try:
      body
    except PdfSyntaxError as error:
      message = error.msg
    doAssert part in message, "'" & message & "' instead of " & part

template limited(name: string, body: untyped) =
  block:
    var limit = ""
    try:
      body
    except PdfLimitError as error:
      limit = error.limit
    doAssert limit == name, "'" & limit & "' instead of " & name

template unsupported(name: string, body: untyped) =
  block:
    var feature = ""
    try:
      body
    except PdfUnsupportedError as error:
      feature = error.feature
    doAssert feature == name, "'" & feature & "' instead of " & name

# Used

block dictionary:
  read(Linear).gives(0.25, [0.25])
  var r = openPdf(fileOf([Linear]))
  let inPlace = r.load(First)
  doAssert inPlace.kind == pkDict
  r.readFunction(ValueBudget(), inPlace).gives(0.25, [0.25])

block streams:
  let table = read(streamOf(Table, Samples))
  table.gives(0.25, [0.5])
  table.gives(1, [0.2])
  doAssert not table.isApproximated
  read(streamOf(Program, "{dup dup 2 div exch 0}")).gives(0.5, [0.25, 0.5, 0])

block packed:
  read(streamOf(Table & "/Filter/ASCIIHexDecode", "00 FF 33>")).gives(0.25, [0.5])
  read(streamOf(Table & "/Filter/FlateDecode", stored(Samples))).gives(0.25, [0.5])
  read(
    streamOf(Program & "/Filter[3 0 R 2 0 R]", "08 7B647570206475707D 80>"),
    "/RunLengthDecode",
    "/ASCIIHexDecode",
  )
    .gives(0, [0.0, 0, 0])

block references:
  # Every value can be a reference, to another reference as well.
  read(
    "2 0 R", "3 0 R", "<</FunctionType 4 0 R/Domain 5 0 R/C0 6 0 R/C1[7 0 R]/N 4 0 R>>",
    "2", "[8 0 R 1]", "null", "8", "9 0 R", "0",
  )
    .gives(0.5, [2.0])

block parts:
  for functions in ["[2 0 R 3 0 R]", "4 0 R", "[" & Linear & " 3 0 R]"]:
    let f = read(
      stitched(functions),
      Linear,
      streamOf(Table & "/Filter/AHx", "00FF33>"),
      "[2 0 R 5 0 R]",
      "3 0 R",
    )
    f.gives(0.25, [0.5])
    f.gives(0.625, [0.5])
    f.gives(1, [0.2])
    doAssert not f.isApproximated
  # One that stitches others is a part, too.
  read(stitched("[2 0 R 2 0 R]"), stitched("[3 0 R 3 0 R]"), Linear).gives(0.125, [0.5])

block topThreeOfFour:
  read(streamOf(Program, "{0.1 0.2 0.3}")).gives(1, [0.1, 0.2, 0.3])

block cutWithAllSamples:
  # Poppler and MuPDF draw a shading with it, too.
  let whole = stored(Samples & "more than is needed")
  var r = openPdf(
    fileOf([streamOf(Table & "/Filter/FlateDecode", whole[0 ..< whole.len - 12])])
  )
  r.readFunction(ValueBudget(), toPdf(First)).gives(0.25, [0.5])
  doAssert r.notes.anyIt(it.num == 1), "nothing told of the cut"

block correctedMeanwhile:
  # The table leads to object 2 for a 1, which the reader puts right.
  var r = openPdf(fileOf(["null", Linear], first = 1))
  r.readFunction(ValueBudget(), toPdf(PdfRef(num: 2))).gives(0.25, [0.25])

# Mended

block cubic:
  let table = streamOf(Table & "/Order 3", Samples)
  let f = read(table)
  f.gives(0.25, [0.5])
  doAssert f.isApproximated
  doAssert read(stitched("[2 0 R 3 0 R]"), Linear, table).isApproximated

# Refused

block samples:
  for (data, filter) in [
    ("", ""),
    (Samples[0 .. 1], ""),
    ("00FF>", "/Filter/ASCIIHexDecode"),
    (stored(Samples)[0 .. ^6], "/Filter/FlateDecode"),
  ]:
    refused("fewer samples than its /Size"):
      discard read(streamOf(Table & filter, data))
  refused("fewer samples than its /Size"):
    # A dictionary has no samples at all.
    discard read("<<" & Table & ">>")
  refused("too few numbers in /Size"):
    discard read(streamOf(Table.replace("/Size[3]", ""), Samples))
  refused("/BitsPerSample"):
    discard read(streamOf(Table.replace("Sample 8", "Sample 7"), Samples))
  const Five = "/FunctionType 0/Domain[0 1 0 1 0 1 0 1 0 1]/Range[0 1]"
  unsupported("SampledFunctionInputs"):
    discard read(streamOf(Five & "/Size[1 1 1 1 1]/BitsPerSample 8", "a"))

block bounds:
  refused("/Bounds"):
    discard read(stitched("[2 0 R 2 0 R]").replace("/Bounds[0.5]", ""), Linear)
  # A single part needs none.
  read(stitched("[2 0 R]").replace("/Bounds[0.5]", ""), Linear).gives(0.25, [0.25])

block programs:
  for (program, message) in {
    "{dup dup": "unterminated",
    "dup dup}": "lacks its opening brace",
    "": "lacks its opening brace",
    "{dup dup triple}": "unknown operator",
    "{pop pop 1 2 3}": "stack is empty",
    "{dup}": "fewer values than outputs",
  }:
    refused(message):
      discard read(streamOf(Program, program))

block damagedObjects:
  for (part, num) in {"(": 2, "]": 2, "3 0 R": 2}:
    var r = openPdf(fileOf([stitched("[2 0 R 2 0 R]"), part, "2 0 R"]))
    refused("neither a dictionary nor a stream"):
      discard r.readFunction(ValueBudget(), toPdf(First))
    doAssert PdfNote(what: nkObjectUnreadable, num: int32(num)) in r.notes, part
  for obj in ["null", "/Identity", "[2 0 R]", "9 0 R"]:
    refused("neither a dictionary nor a stream"):
      discard read(obj, Linear)
  unsupported("LZWDecode"):
    discard read(streamOf(Table & "/Filter/LZWDecode", Samples))
  unsupported("DCTDecode"):
    discard read(streamOf(Table & "/Filter/DCTDecode", Samples))

block streamByValue:
  # As `lookUp` gives it, without its data, and as `load` does, still packed.
  var r = openPdf(fileOf([streamOf(Table & "/Filter/AHx", "00FF33>")]))
  for stream in [r.lookUp(toPdf(First)).value, r.load(First)]:
    doAssertRaises(PdfValueError):
      discard r.readFunction(ValueBudget(), stream)

block circles:
  # Poppler and MuPDF draw nothing with a function that is its own part.
  for objects in [
    @[stitched("[1 0 R 1 0 R]")],
    @[stitched("[2 0 R 1 0 R]"), Linear],
    @[stitched("[2 0 R 2 0 R]"), stitched("[1 0 R 1 0 R]")],
    @[stitched("[2 0 R 2 0 R]"), "1 0 R"],
    @[stitched("1 0 R")],
    @[Linear.replace("[0 1]", " 1 0 R")],
  ]:
    var r = openPdf(fileOf(objects))
    refused("refers back to itself"):
      discard r.readFunction(ValueBudget(), toPdf(First))
    let inPlace = r.load(First)
    doAssertRaises(PdfSyntaxError):
      discard r.readFunction(ValueBudget(), inPlace)

# Limits

block depth:
  func chain(count: int): seq[string] =
    ## Each function is the only part of the one before.
    for i in 2 .. count:
      result.add stitched("[" & $i & " 0 R]")
    result.add Linear

  const Few = PdfLimits(maxDepth: 5)
  for (count, limits) in {5: Few, MaxPdfDepth: PdfLimits(maxDepth: 1000)}:
    var r = openPdf(fileOf(chain(count)), limits)
    r.readFunction(ValueBudget(), toPdf(First)).gives(0, [0.0])
    var deeper = openPdf(fileOf(chain(count + 1)), limits)
    limited("maxDepth"):
      discard deeper.readFunction(ValueBudget(), toPdf(First))

block hops:
  let objects = ["2 0 R", "3 0 R", "4 0 R", Linear]
  var r = openPdf(fileOf(objects), PdfLimits(maxReferenceHops: 4))
  r.readFunction(ValueBudget(), toPdf(First)).gives(0.5, [0.5])
  var short = openPdf(fileOf(objects), PdfLimits(maxReferenceHops: 3))
  limited("maxReferenceHops"):
    discard short.readFunction(ValueBudget(), toPdf(First))

proc readWithin(maxBytes: int, objects: varargs[string]) =
  var r = openPdf(fileOf(objects), PdfLimits(maxDecodedStreamBytes: maxBytes))
  discard r.readFunction(ValueBudget(), toPdf(First))

block unpackedBytes:
  # 128 bytes for each two of the file, and the end of the data.
  let table = streamOf(Table & "/Filter/RunLengthDecode", "\x81a\x81a\x80")
  readWithin(256, table)
  limited("maxDecodedStreamBytes"):
    readWithin(255, table)
  # All parts together.
  readWithin(512, stitched("[2 0 R 2 0 R]"), table)
  limited("maxDecodedStreamBytes"):
    readWithin(511, stitched("[2 0 R 2 0 R]"), table)

block packedParts:
  # Nothing comes out of this data, however long it takes to go through it.
  let spaces = streamOf(
    "/FunctionType 2/Domain[0 1]/N 1/Filter/ASCIIHexDecode", " ".repeat(99) & ">"
  )
  readWithin(1000, stitchedTimes("2 0 R", 10), spaces)
  limited("maxDecodedStreamBytes"):
    readWithin(1000, stitchedTimes("2 0 R", 11), spaces)

block sharedByThousand:
  # Each use of the shared part counts, within one function and across those of a page.
  let shared = "[" & "0 1 ".repeat(20) & "]"
  let table = streamOf(Table & "/Unused " & shared, Samples)
  read(stitchedTimes("2 0 R", 1000), table).gives(0, [0.0])
  limited("maxFunctionParts"):
    discard read(stitchedTimes("2 0 R", MaxFunctionParts), table)
  const Most = PdfLimits(maxResourceValues: 10_000)
  var r = openPdf(fileOf([stitchedTimes("2 0 R", 1000), table]), Most)
  limited("maxResourceValues"):
    discard r.readFunction(ValueBudget(), toPdf(First))
  var
    functions = newSeqWith(1000, stitched("[1001 0 R 1001 0 R]"))
    budget = ValueBudget()
    count = 0
  functions.add table
  var page = openPdf(fileOf(functions), Most)
  limited("maxResourceValues"):
    for num in 1'i32 .. 1000:
      discard page.readFunction(budget, toPdf(PdfRef(num: num)))
      inc count
  doAssert count in 10 .. 100, $count

block fuzzTwin:
  let seeds = functionFileSeeds()
  for i, seed in seeds:
    # The last seed is a function that contains itself.
    doAssert checkFunctionFile(seed) == (i < seeds.high), seed
    for stop in 0 .. seed.len:
      checkFunctionFile(seed[0 ..< stop])
    for at in 0 ..< seed.len:
      for c in ['0', '9', ' ', '\xff']:
        var damaged = seed
        damaged[at] = c
        checkFunctionFile(damaged)
