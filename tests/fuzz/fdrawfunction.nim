## Reads and evaluates a function out of a file whose objects the fuzzer writes. Object 1 is
## the function.
##
## Build and run it with `nim fuzz fdrawfunction`.
## Fuzz settings: release, max_len=4096, timeout=5

import std/[assertions, options, strutils]
import nimPDFio/[limits, objects, reader]
import nimPDFio/draw/functionreader
import nimPDFio/paint/functions
from nimPDFio/draw/resources import ValueBudget
import ./[fdocpages, fpaintfunction]

const
  Separator = "\n\xFF\n" ## Between the bodies of objects in the fuzzer's input.
  FuzzLimits = PdfLimits(maxDecodedStreamBytes: 1 shl 16, maxResourceValues: 100_000)

func streamOf(dict, data: string): string =
  ## The body of a stream object.
  "<<" & dict & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

func functionFileSeeds*(): seq[string] =
  ## The objects of files with every type of function.
  const
    Table = "/FunctionType 0/Domain[0 1]/Range[0 1]/Size[4]/BitsPerSample 8"
    Program = "/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]"
    Line = "<</FunctionType 2/Domain[0 1]/C0[0]/C1 3 0 R/N 1>>"
    Joined = "<</FunctionType 3/Domain[0 1]/Bounds[0.5]/Encode[0 1 1 0]/Functions["
  @[
    Line & Separator & "null" & Separator & "[0.5]",
    streamOf(Table, "abcd"),
    streamOf(Table & "/Order 3/Filter/ASCIIHexDecode", "00 40 80 FF>"),
    streamOf(Table & "/Filter[/AHx 2 0 R]", "03 61 62 63 64 80>") & Separator &
      "/RunLengthDecode",
    streamOf(Program, "{dup dup 2 div exch 1 exch sub 9 4 1 roll}"),
    [Joined & "2 0 R 4 0 R]>>", "4 0 R", "null", streamOf(Table, "\x00\xff\x33\x80")].join(
      Separator
    ),
    [Joined & "2 0 R 2 0 R]>>", "<</FunctionType 2/Domain[0 1]/N 1.5>>"].join(Separator),
    Joined & "1 0 R 1 0 R]>>",
  ]

proc tryRead(r: var PdfReader, obj: PdfObject): Option[PdfFunction] =
  try:
    result = some(r.readFunction(ValueBudget(), obj))
  except PdfError:
    result = none(PdfFunction)

proc checkFunctionFile*(input: string): bool {.discardable, raises: [].} =
  ## Object 1 is a function that gives finite numbers, or a PDF error. Read again, it is
  ## the same. Returns whether it was read.
  result = false
  # Comparing objects has a recursive forward declaration without an effect.
  {.cast(raises: []).}:
    try:
      var r = openPdf(fileOf(input.split(Separator)), FuzzLimits)
      let first = toPdf(PdfRef(num: 1))
      # The first reading can correct the table, which gives later ones other objects.
      discard r.tryRead(first)
      let read = r.tryRead(first)
      if read.isSome:
        result = true
        checkEval(read.get)
      let written = r.load(PdfRef(num: 1))
      if read.isSome and written.kind == pkDict:
        # In place it takes one reference less.
        doAssert r.tryRead(written).isSome, "in place it is refused"
    except PdfError:
      discard

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in functionFileSeeds():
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
      let size = int(len)
      var input = newString(size)
      if size > 0:
        copyMem(addr input[0], data, size)
      checkFunctionFile(input)
      result = 0
