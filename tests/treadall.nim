## With `import nimPDFio` alone, a program that opens a file did not compile: "undeclared
## identifier: 'openPdf'". Each export of a reading module taken out of src/nimPDFio.nim
## alone fails here as an undeclared name, and an export of a name that is left out on
## purpose fails `namesLeftOut`.

import std/assertions
import nimPDFio

proc twoPages(): string =
  var made = initPdfDocument(title = "Two pages")
  for page in 1 .. 2:
    var c: Content
    c.text(20, 20, sfCourier, 12, "Page " & $page)
    made.addPage(PageSize(width: 200, height: float64(100 * page)), c)
  made.finish()
  result = made.take()

block readWhatWasWritten:
  var r = openPdf(twoPages(), PdfLimits(maxPages: 2))
  doAssert r.limits.maxPages == 2

  let catalog: PdfCatalog = r.catalog
  doAssert catalog.id == r.trailer["Root"].refVal
  doAssert r.load(catalog.id).dictVal["Type"].nameVal == PdfName("Catalog")

  let pages: PdfPages = r.readPages
  doAssert pages.pageCount == 2
  for i in 0 ..< pages.pageCount:
    # The name of the variable is that of the proc, as in most programs.
    let page: PdfPage = r.page(pages, i)
    let whole = PdfBox(right: 200, top: float64(100 * (i + 1)))
    doAssert page.mediaBox == whole
    doAssert page.cropBox == whole
    doAssert page.rotation == 0
    let maps: seq[MapPosition] = r.mapPositions(page)
    doAssert maps.len == 0

    let content: seq[byte] = r.decoded(page.contents[0])
    var expected: Content
    expected.text(20, 20, sfCourier, 12, "Page " & $(i + 1))
    doAssert content == @(expected.bytes.toOpenArrayByte(0, expected.bytes.high))
    let forImage: StreamData = r.decodedForImage(page.contents[0])
    doAssert forImage.data == content

  let layers: PdfLayers = r.layers
  doAssert layers.list.len == 0
  doAssert layers.states.len == 0
  # Without an /OC entry there is nothing that hides the content.
  doAssert r.layerRule(layers, toPdf()).visible(layers.states)

  let notes: seq[PdfNote] = r.notes
  doAssert notes.len == 0, $notes

block errorsOfTheReader:
  doAssertRaises PdfSyntaxError:
    discard openPdf("no PDF file")
  try:
    var r = openPdf(twoPages(), PdfLimits(maxPages: 1))
    discard r.readPages
    doAssert false, "two pages passed a limit of one"
  except PdfLimitError as error:
    doAssert error.limit == "maxPages"
  doAssert PdfUnsupportedError is PdfError

block faultIsNoted:
  var r = openPdf(twoPages() & "bytes after the end")
  doAssert r.notes == @[PdfNote(what: nkFileEnd)]

block typesOfTheMaps:
  let map = MapPosition(form: mfTerraGo, pagePoints: @[Point(x: 1, y: 2)])
  doAssert map.kind == mkUnstated
  doAssert WorldPoint(a: 40, b: -105).b == -105
  doAssert NoLayer == LayerId(-1)

block namesLeftOut:
  # What only the library's own modules call, and what is reached by its own path.
  doAssert not declared(addNote)
  doAssert not declared(memoryBytes)
  doAssert not declared(syntaxError)
  doAssert not declared(limitError)
  doAssert not declared(nextToken)
  doAssert not declared(parseObject)
  doAssert not declared(readXref)
  doAssert not declared(rebuildXref)
  doAssert not declared(drawList)
  doAssert not declared(loadFont)
