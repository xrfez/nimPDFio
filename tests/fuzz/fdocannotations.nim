## Lists the annotations of the pages of a file whose objects the fuzzer writes.
##
## Build and run it with `nim fuzz fdocannotations`.
## Fuzz settings: release, max_len=4096, timeout=5

import std/[options, sequtils, strutils, unicode]
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/doc/[annotations, annotwalk, pages, targets]
import nimPDFio/paint/color
import ./fdocpages

const Separator = "\n\xFF\n" ## Between the bodies of objects in the fuzzer's input.

proc annotationSeeds*(): seq[string] =
  ## Bodies of the objects of small files, as the fuzzer's input holds them.
  @[
    [
      "<</Type/Catalog/Pages 2 0 R/Dests<</a[3 0 R/Fit]>>/URI<</Base(http://b/c)>>>>",
      "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2>>",
      "<</Type/Page/Annots[5 0 R 6 0 R 5 0 R null 7 3 0 R 9 0 R 10 0 R 11 0 R]>>",
      "<</Type/Page/Annots 8 0 R>>",
      "<</Subtype/Link/Rect[9 1 1 9]/Dest/a/BS<</W 0>>/QuadPoints[1 1 9 1 1 9 9 9]>>",
      "<</Subtype/Widget/F 4/Rect[1 2 3 4]/AS/On/AP<</N<</On 7 0 R>>>>/A<</S/URI/URI(d)>>>>",
      "<</BBox[0 0 1 1]/Length 0>>stream\n\nendstream",
      "[<</Subtype/Popup/Rect[0 0 0 0]>><</Subtype(Link)/F -1/Border[0 0 2]>>8 0 R]",
      "<</Subtype/Highlight/Rect[1 2 3]/QuadPoints[1 2 3 4 5 6 7 8 9 0 1 2]/AS/Off>>",
      "<</Subtype/Text/Contents<FEFF0061D800>/T(\xEF\xBB\xBFb)/M(D:20240315)/C[0 1 1 0]>>",
      "<</Subtype/Widget/T(w)/Parent 12 0 R>>",
      "<</T(a)/Parent<</T<FEFFD800>/Parent 12 0 R>>>>",
    ].join(Separator)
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

proc tryAnnotations(
    r: var PdfReader, pages: PdfPages, names: var PdfNames, i: int
): Option[seq[Annotation]] {.raises: [].} =
  try:
    let page = r.page(pages, i)
    result = some(r.annotations(pages, names, page))
  except PdfError:
    result = none(seq[Annotation])

proc checkAnnotation*(item: Annotation) =
  ## What is told must be usable, and what is missing must be told as a fault.
  doAssert (item.subtype.len == 0) == (anKindMissing in item.faults)
  if item.kind != akOther:
    doAssert item.subtype == $item.kind
  if item.box.isSome:
    let box = item.box.get
    doAssert box.left < box.right and box.bottom < box.top
    doAssert anBoxWrong notin item.faults
  for area in item.areas:
    doAssert area.allIt(it.isFinite)
  if item.appearance != asNone:
    doAssert item.kind != akPopup and anStateWrong notin item.faults
  for text in [item.contents, item.author, item.modified.text, item.field]:
    doAssert validateUtf8(text) == -1
  doAssert item.modified.date.isNone or item.modified.text.len > 0
  doAssert item.kind != akWidget or item.author.len == 0
  doAssert item.kind == akWidget or item.field.len == 0
  doAssert anNameWrong notin item.faults or item.kind == akWidget
  if item.color.isSome:
    let color = item.color.get
    doAssert [color.red, color.green, color.blue].allIt(it in 0.0 .. 1.0)
    doAssert anColorWrong notin item.faults

proc checkFile(file: string) =
  ## Every page is listed twice with the same names, and a reader that keeps nothing must
  ## find the same.
  const
    Few = 1_000_000
    MostPages = 8
  var opened = tryOpen(file, PdfLimits(maxTargetBytes: Few))
  var forgetful = tryOpen(file, PdfLimits(maxTargetBytes: Few, maxCachedBytes: 0))
  doAssert opened.isSome == forgetful.isSome
  if opened.isSome:
    let pages = opened.get.tryPages
    doAssert pages.isSome == forgetful.get.tryPages.isSome
    if pages.isSome:
      var names, others = PdfNames()
      for i in 0 ..< min(pages.get.pageCount, MostPages):
        let found = opened.get.tryAnnotations(pages.get, names, i)
        doAssert $found == $forgetful.get.tryAnnotations(pages.get, others, i)
        if found.isSome:
          for item in found.get:
            checkAnnotation(item)
          doAssert $found == $opened.get.tryAnnotations(pages.get, names, i)
    doAssert opened.get.notes == forgetful.get.notes

proc checkAnnotations*(input: string) {.raises: [].} =
  ## Only a PDF error may stop the listing of a page.
  # Comparing objects has a recursive forward declaration without an effect.
  {.cast(raises: []).}:
    checkFile(fileOf(input.split(Separator)))

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in annotationSeeds():
      writeFile(corpus / ("annotations-" & $i), seed)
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
      checkAnnotations(input)
      result = 0
