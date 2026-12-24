## Unpacks a stream whose filters, parameters and data are all arbitrary.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.
## Run with -max_len=4096 -timeout=5.

import std/[assertions, options, strutils]
import nimPDFio/[filters, limits, objects, reader]
import nimDeflate/deflate
import ./fcodec

const
  OutputCap = 1 shl 16
  Limits = PdfLimits(
    maxFilters: 4, maxDecodedStreamBytes: OutputCap, maxPredictorRowBytes: 1 shl 12
  )

func pdfOf(entries, data: string): string =
  ## Object 1 is the stream and object 2 a reference to parameters.
  result = "%PDF-1.7\n"
  let first = result.len
  result.add "1 0 obj\n<<" & entries & "/Length " & $data.len & ">>\nstream\n"
  result.add data & "\nendstream\nendobj\n"
  let second = result.len
  result.add "2 0 obj\n<</Predictor 15/Columns 3>>\nendobj\n"
  let table = result.len
  result.add "xref\n0 3\n0000000000 65535 f \n"
  for offset in [first, second]:
    result.add align($offset, 10, '0') & " 00000 n \n"
  result.add "trailer\n<<>>\nstartxref\n" & $table & "\n%%EOF\n"

proc filterSeeds*(): seq[string] =
  ## Inputs for `checkFilters`: the entries of a stream's dictionary, a line end, its data.
  let rows = "\2abc\1abc\0abc\4abc\3abc"
  var packed = ""
  for value in deflate(rows.toOpenArrayByte(0, rows.high)):
    packed.add char(value)
  @[
    "/Filter/Fl/DecodeParms 2 0 R\n" & packed,
    "/Filter[/A85/Fl]/DP[null<</Predictor 2/Colors 3/Columns 1>>]\n" &
      ascii85Encoded(packed),
    "/Filter[/AHx/RL/DCT]/DecodeParms[null null<</K 1>>]\n" &
      hexEncoded(runLengthEncoded(rows)),
    "/Filter/FlateDecode\n" & packed.substr(2),
    "/Filter[/AHx/Fl]\n>",
  ]

proc tryUnpack(r: var PdfReader, at: PdfRef): Option[StreamData] {.raises: [].} =
  try:
    result = some(r.decodedForImage(at))
  except PdfError:
    result = none(StreamData)

proc tryDecoded(r: var PdfReader, at: PdfRef): Option[seq[byte]] {.raises: [].} =
  try:
    result = some(r.decoded(at))
  except PdfError:
    result = none(seq[byte])

proc tryOpen(pdf: string): Option[PdfReader] {.raises: [].} =
  try:
    result = some(openPdf(pdf, Limits))
  except PdfError:
    result = none(PdfReader)

proc checkFilters*(input: string) {.raises: [].} =
  ## Only a PDF error may stop a stream. What a filter gives stays within the cap, both procs
  ## agree, and unpacking again changes neither the bytes nor the notes.
  let split = input.find('\n')
  if split >= 0:
    let data = input.substr(split + 1)
    var opened = tryOpen(pdfOf(input.substr(0, split - 1), data))
    if opened.isSome:
      let at = PdfRef(num: 1)
      let image = opened.get.tryUnpack(at)
      let notes = opened.get.notes
      for note in notes:
        doAssert note.num in 0'i32 .. 2'i32
        if note.what in {nkDataCut, nkDataDamaged, nkFlateFrame}:
          doAssert note.num == 1, "a note about the data names another object"
      let plain = opened.get.tryDecoded(at)
      doAssert plain.isSome == (image.isSome and image.get.imageFilter.isNone)
      if image.isSome:
        doAssert image.get.data.len <= max(OutputCap, input.len + 1)
        doAssert image.get.imageFilter.get(fkDct) in {fkDct .. fkJbig2}
      if plain.isSome:
        doAssert plain.get == image.get.data
      doAssert opened.get.notes == notes, "unpacking again changed the notes"

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in filterSeeds():
      writeFile(corpus / ("filters-" & $i), seed)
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
      checkFilters(input)
      result = 0
