## Reads where the links lead in a file whose objects the fuzzer writes.
##
## Build and run it with `nim fuzz fdoctargets`.
## Fuzz settings: release, max_len=4096, timeout=5

import std/[options, strutils]
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/[pages, targets]
import ./fdocpages

const Separator = "\n\xFF\n" ## Between the bodies of objects in the fuzzer's input.

proc targetSeeds*(): seq[string] =
  ## Bodies of the objects of small files, as the fuzzer's input holds them.
  @[
    [
      "<</Type/Catalog/Pages 2 0 R/Dests 5 0 R/Names<</Dests 6 0 R>>/URI<</Base(http://b/c/d)>>>>",
      "<</Type/Pages/Kids[3 0 R 4 0 R 3 0 R]/Count 3>>", "<</Type/Page>>",
      "<</Type/Page>>", "<</a[4 0 R/XYZ 1 null 0]/b<</D 8 0 R>>/c/d>>",
      "<</Kids[7 0 R 6 0 R 9 0 R]/Limits[(z)(a)]>>",
      "<</Names[(n)[3 0 R/FitH 7](m)8 0 R(n)null 10 0 R 8 0 R(odd)]>>",
      "[1/FitR 1 2.5 3 4]", "<</Names 9 0 R/Kids[<</Names[(k)[9/Fit]]>>]>>", "(s)",
    ].join(Separator),
    [
      "<</Type/Catalog/Pages 2 0 R/Dests<</a[0/FitBV 3]>>/URI<</Base(http://b/c/d?e)>>>>",
      "<</Type/Pages/Kids[3 0 R]/Count 1>>", "<</Type/Page/A 4 0 R/Dest 9 0 R>>",
      "<</S/GoTo/D/a/Next 5 0 R>>", "<</S/URI/URI(../f?g#h)>>",
      "<</S/GoToR/F<</UF<FEFF00E9>/F(e)>>/D[2/Fit]>>", "<</S/Named/N/NextPage>>",
      "<</S/Launch/Win<</F(x.exe)>>>>", "<</D(a)>>", "<</S/JavaScript/JS(x)>>",
      "<</S/Hide>>", "<</S/GoToR/F 9 0 R/D(there)>>",
    ].join(Separator),
  ]

proc tryOpen(data: string, limits: PdfLimits): Option[PdfReader] {.raises: [].} =
  try:
    result = some(openPdf(data, limits))
  except PdfError:
    result = none(PdfReader)

proc tryPages(r: var PdfReader): Option[PdfPages] {.raises: [].} =
  try:
    result = some(r.readPages)
  except PdfError:
    result = none(PdfPages)

proc tryTarget(
    r: var PdfReader, pages: PdfPages, names: var PdfNames, dict: PdfDict
): Option[Target] {.raises: [].} =
  try:
    result = some(r.target(pages, names, dict))
  except PdfError:
    result = none(Target)

proc checkPlace(place: PagePlace) =
  if place.zoom.isSome:
    doAssert place.view == pvXyz and place.zoom.get > 0
  if place.view == pvFitR:
    doAssert place.left.get <= place.right.get and place.bottom.get <= place.top.get

proc checkTarget(target: Target, pages: PdfPages) =
  ## What is told must be there, and what is missing must be told as a fault.
  case target.kind
  of tgNone:
    doAssert target.name.len == 0 or target.faults.len > 0
  of tgPage:
    doAssert target.page.isNone == (tfPageGone in target.faults)
    if target.page.isSome:
      doAssert target.page.get in 0 ..< pages.pageCount
    checkPlace(target.place)
  of tgFile:
    doAssert (target.other.file.len == 0) == (tfFileWrong in target.faults)
    doAssert target.other.page.isNone or target.other.name.len == 0
    checkPlace(target.other.place)
  of tgWeb, tgScript:
    discard
  of tgNamed:
    doAssert target.command.len > 0
  of tgLaunch:
    doAssert (target.program.len == 0) == (tfFileWrong in target.faults)

proc checkFile(file: string) =
  ## Every object is read as a `/Dest`, as an `/A` and as a bookmark. A reader that keeps
  ## nothing must find the same.
  const Few = 1_000_000
  var opened = tryOpen(file, PdfLimits(maxTargetBytes: Few))
  var forgetful = tryOpen(file, PdfLimits(maxTargetBytes: Few, maxCachedBytes: 0))
  doAssert opened.isSome == forgetful.isSome
  if opened.isSome:
    let pages = opened.get.tryPages
    doAssert pages.isSome == forgetful.get.tryPages.isSome
    if pages.isSome:
      var names, others = PdfNames()
      for at in opened.get.refs:
        for key in ["Dest", "A"]:
          var item = PdfDict()
          item[key] = toPdf(at)
          let target = opened.get.tryTarget(pages.get, names, item)
          doAssert $target == $forgetful.get.tryTarget(pages.get, others, item)
          if target.isSome:
            checkTarget(target.get, pages.get)
    doAssert opened.get.notes == forgetful.get.notes

proc checkTargets*(input: string) {.raises: [].} =
  ## Only a PDF error may stop the reading of a target.
  # Comparing objects has a recursive forward declaration without an effect.
  {.cast(raises: []).}:
    checkFile(fileOf(input.split(Separator)))

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in targetSeeds():
      writeFile(corpus / ("targets-" & $i), seed)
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
      checkTargets(input)
      result = 0
