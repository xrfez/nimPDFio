## Finds the catalog of a file whose objects the fuzzer writes.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.
## Run with -max_len=4096 -timeout=5.

import std/[options, strutils]
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/catalog

const Separator = "\n\xFF\n" ## Between the bodies of objects in the fuzzer's input.

func fileOf*(objects: openArray[string], trailer = "<</Root 1 0 R>>"): string =
  ## A file whose table lists the given bodies as objects 1, 2 and so on, so that the
  ## fuzzer need not find out about offsets.
  result = "%PDF-1.4\n"
  var table = "xref\n0 " & $(objects.len + 1) & "\n0000000000 65535 f \n"
  for i, text in objects:
    table.add align($result.len, 10, '0') & " 00000 n \n"
    result.add $(i + 1) & " 0 obj\n" & text & "\nendobj\n"
  let start = result.len
  result.add table & "trailer\n" & trailer & "\nstartxref\n" & $start & "\n%%EOF\n"

proc pageSeeds*(): seq[string] =
  ## Bodies of the objects of small files, as the fuzzer's input holds them.
  @[
    ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[]/Count 0>>"].join(Separator),
    ["null", "<</Kids[]/Count 0>>", "<</Type/Catalog/Pages 2 0 R>>"].join(Separator),
  ]

proc tryOpen(data: string, limits: PdfLimits): Option[PdfReader] {.raises: [].} =
  try:
    result = some(openPdf(data, limits))
  except PdfError:
    result = none(PdfReader)

proc tryCatalog(r: var PdfReader): Option[PdfCatalog] {.raises: [].} =
  try:
    result = some(r.catalog)
  except PdfError:
    result = none(PdfCatalog)

proc checkPages*(input: string) {.raises: [].} =
  ## Only a PDF error may stop the search, and a second one must agree with the first.
  let file = fileOf(input.split(Separator))
  var opened = tryOpen(file, PdfLimits(maxPages: 1000))
  if opened.isSome:
    let first = opened.get.tryCatalog
    let notes = opened.get.notes
    let second = opened.get.tryCatalog
    doAssert first.isSome == second.isSome
    doAssert first.isNone or first.get.id == second.get.id
    doAssert opened.get.notes == notes, "looking again added a note"

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in pageSeeds():
      writeFile(corpus / ("pages-" & $i), seed)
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
      checkPages(input)
      result = 0
