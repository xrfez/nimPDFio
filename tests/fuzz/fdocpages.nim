## Reads the catalog, every page and the page labels of a file whose objects the fuzzer
## writes.
##
## Build and run it with `nim fuzz fdocpages`.
## Fuzz settings: release, max_len=4096, timeout=5

import std/[options, strutils, unicode]
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/[catalog, pagelabels, pages]

const Separator = "\n\xFF\n" ## Between the bodies of objects in the fuzzer's input.

func fileOf*(
    objects: openArray[string], trailer = "<</Root 1 0 R>>", first = 0
): string =
  ## A file whose table lists the given bodies as objects 1, 2 and so on, so that the
  ## fuzzer need not find out about offsets. A `first` of 1 numbers the table wrongly:
  ## object 1 is free in it, and each other entry leads to the object before.
  result = "%PDF-1.4\n"
  var table = "xref\n" & $first & " " & $(objects.len + 1) & "\n0000000000 65535 f \n"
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
    # The search for a catalog meets one without pages first.
    [
      "null", "<</Kids[]/Count 0>>", "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Catalog/Pages 9 0 R>>",
    ].join(Separator),
    [
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[3 0 R 4 0 R 2 0 R]/Count 3/MediaBox[0 0 612 792]/Rotate 90>>",
      "<</Type/Page/CropBox[500 700 10 10]/TrimBox[20 20 30 30]/Contents 5 0 R>>",
      "<</Type/Pages/Kids[6 0 R 3 0 R]/Count 2/Resources<</Font<<>>>>/CropBox 7 0 R>>",
      "<</Length 5>>stream\nBT ET\nendstream",
      "<</Contents[5 0 R 5 0 R null]/UserUnit 2.5/Rotate -90/BleedBox[1 1 9 9]>>",
      "[8 0 R 0 300 300]", "7 0 R",
    ].join(Separator),
    [
      "<</Type/Catalog/Pages 2 0 R/PageLabels 4 0 R>>",
      "<</Type/Pages/Kids[3 0 R 3 0 R 3 0 R 3 0 R]/Count 4>>", "<</Type/Page>>",
      "<</Kids[5 0 R 4 0 R 6 0 R]/Limits[9 1]/Nums[3 7 0 R 0<</S/r>>0<</S/D>>1]>>",
      "<</Nums[1<</S/A/St 26/P<FEFF4E2D>>>-2<</S/a>>]>>", "<</Nums 8 0 R>>",
      "<</S/R/St 3999/P 9 0 R>>", "[2.0<</S/a/St 2147483648>>]", "(p\200)",
    ].join(Separator),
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

proc tryPages(r: var PdfReader): Option[PdfPages] {.raises: [].} =
  try:
    result = some(r.readPages)
  except PdfError:
    result = none(PdfPages)

proc tryPage(
    r: var PdfReader, pages: PdfPages, i: int
): Option[PdfPage] {.raises: [].} =
  try:
    result = some(r.page(pages, i))
  except PdfError:
    result = none(PdfPage)

proc tryLabels(r: var PdfReader, pages: PdfPages): Option[PageLabels] {.raises: [].} =
  try:
    result = some(r.pageLabels(pages))
  except PdfError:
    result = none(PageLabels)

func liesIn(box, bounds: PdfBox): bool =
  bounds.left <= box.left and box.left < box.right and box.right <= bounds.right and
    bounds.bottom <= box.bottom and box.bottom < box.top and box.top <= bounds.top

proc checkPage(page: PdfPage) =
  for box in [page.mediaBox, page.cropBox, page.bleedBox, page.trimBox, page.artBox]:
    doAssert box.liesIn(page.mediaBox), $box
  doAssert page.rotation in [0, 90, 180, 270]
  doAssert page.userUnit > 0
  for at in page.contents:
    doAssert at.num > 0

proc checkLabels(labels: PageLabels, count: int, limits: PdfLimits) =
  doAssert labels.texts.len == count
  for i, text in labels.texts:
    doAssert validateUtf8(text) == -1
    if text != $(i + 1):
      doAssert labels.fromFile and text.len <= limits.maxPageLabelBytes

func same(a, b: PdfPage): bool =
  a.id == b.id and toPdf(a.dict) == toPdf(b.dict) and a.mediaBox == b.mediaBox and
    a.cropBox == b.cropBox and a.rotation == b.rotation and
    toPdf(a.resources) == toPdf(b.resources) and a.contents == b.contents

proc checkFile(file: string) =
  ## A reader that keeps nothing must find the same pages and labels.
  var opened = tryOpen(file, PdfLimits(maxPages: 1000))
  var forgetful = tryOpen(file, PdfLimits(maxPages: 1000, maxCachedBytes: 0))
  doAssert opened.isSome == forgetful.isSome
  if opened.isSome:
    let catalog = opened.get.tryCatalog
    let again = opened.get.tryCatalog
    doAssert catalog.isSome == again.isSome
    doAssert catalog.isNone or catalog.get.id == again.get.id
    let pages = opened.get.tryPages
    doAssert pages.isSome == forgetful.get.tryPages.isSome
    if pages.isSome:
      for i in 0 ..< pages.get.pageCount:
        let page = opened.get.tryPage(pages.get, i)
        let other = forgetful.get.tryPage(pages.get, i)
        doAssert page.isSome == other.isSome
        if page.isSome:
          checkPage(page.get)
          doAssert same(page.get, other.get), "keeping objects changed a page"
      let labels = opened.get.tryLabels(pages.get)
      doAssert labels == forgetful.get.tryLabels(pages.get)
      if labels.isSome:
        checkLabels(labels.get, pages.get.pageCount, opened.get.limits)
    doAssert opened.get.notes == forgetful.get.notes

proc checkPages*(input: string) {.raises: [].} =
  ## Only a PDF error may stop the reading of the pages, also when the table of the file
  ## is numbered wrongly.
  # Comparing objects has a recursive forward declaration without an effect.
  {.cast(raises: []).}:
    let objects = input.split(Separator)
    for first in [0, 1]:
      checkFile(fileOf(objects, first = first))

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
