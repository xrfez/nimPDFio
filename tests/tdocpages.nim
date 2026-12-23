## Before the modules existed, importing them failed. Each guard was removed alone, and the
## case named for it failed.

import std/[assertions, strutils]
import nimPDFio/[document, limits, objects, reader]
import nimPDFio/doc/catalog
import ./fuzz/fdocpages

const
  Catalog = "<</Type/Catalog/Pages 2 0 R>>"
  NoPages = "<</Type/Pages/Kids[]/Count 0>>"

func note(what: PdfNoteKind, num = 0'i32): PdfNote =
  PdfNote(what: what, num: num)

func at(num: int32): PdfRef =
  PdfRef(num: num)

proc documentOf(pages: int): string =
  var d = initPdfDocument("Pages")
  for page in 1 .. pages:
    d.addPage(PageSize(width: 100, height: float(page)), "(page " & $page & ") Tj")
  d.finish()
  result = d.take()

proc checkCatalog(
    pdf: string, num: int32, notes: openArray[PdfNote] = [], limits = PdfLimits()
) =
  ## The catalog must be object `num`, or stand in the trailer for 0.
  var r = openPdf(pdf, limits)
  let found = r.catalog
  doAssert found.id == at(num), $found.id
  doAssert "Pages" in found.dict
  doAssert r.notes == @notes, $r.notes

template fails(error: typedesc, message: string, body: untyped) =
  block:
    try:
      body
      doAssert false, "expected: " & message
    except error as e:
      doAssert message in e.msg, e.msg

block catalogOfWrittenFile:
  var r = openPdf(documentOf(1))
  let found = r.catalog
  doAssert toPdf(found.id) == r.trailer["Root"]
  doAssert found.dict["Type"] == toPdf(PdfName("Catalog"))
  doAssert r.notes.len == 0

block catalogFromRoot:
  checkCatalog(fileOf([Catalog, NoPages]), 1)
  # Through a second reference, and in the trailer itself.
  checkCatalog(fileOf(["3 0 R", NoPages, Catalog]), 3)
  checkCatalog(fileOf([NoPages, NoPages], "<</Root" & Catalog & ">>"), 0)
  checkCatalog(fileOf(["<</Type 3 0 R/Pages 2 0 R>>", NoPages, "/Catalog"]), 1)

block catalogWithoutType:
  for kind in ["", "/Type/Catalogue", "/Type 7"]:
    let pdf = fileOf(["<<" & kind & "/Pages 2 0 R>>", NoPages, Catalog])
    checkCatalog(pdf, 1, [note(nkCatalogType, 1)])

block catalogByType:
  # /Root is absent, null, no dictionary, a stream, another dictionary, or no object.
  for root in [
    "null", "7", "<</Type/Font>>", "<</Pages 9 0 R>>", "<</Pages[3]>>",
    "<</Type/Catalog/Pages 2 0 R>>stream\nx\nendstream",
  ]:
    var notes = @[note(nkRootWrong, 3)]
    if "stream" in root:
      notes.insert note(nkLengthMissing, 1)
    checkCatalog(fileOf([root, NoPages, Catalog]), 3, notes)
  for trailer in ["<<>>", "<</Root 9 0 R>>", "<</Root 2 0 R>>", "<</Root 1 1 R>>"]:
    checkCatalog(fileOf([Catalog, NoPages], trailer), 1, [note(nkRootWrong, 1)])

block catalogBehindDamage:
  # A damaged object, and a circle of references, do not end the search.
  let damaged = [note(nkObjectUnreadable, 1), note(nkRootWrong, 3)]
  checkCatalog(fileOf([")", NoPages, Catalog]), 3, damaged)
  checkCatalog(fileOf(["1 0 R", NoPages, Catalog]), 3, damaged)
  checkCatalog(
    fileOf(["4 0 R", NoPages, Catalog, "1 0 R"]),
    3,
    [note(nkObjectUnreadable, 1), note(nkObjectUnreadable, 4), note(nkRootWrong, 3)],
  )

block catalogBestOfSeveral:
  # The highest number wins, unless its pages cannot be found.
  let pages = "<</Type/Catalog/Pages 1 0 R>>"
  checkCatalog(fileOf([NoPages, pages, pages], "<<>>"), 3, [note(nkRootWrong, 3)])
  let without = "<</Type/Catalog/Pages 9 0 R>>"
  checkCatalog(fileOf([NoPages, pages, without], "<<>>"), 2, [note(nkRootWrong, 2)])
  checkCatalog(fileOf([NoPages, without, without], "<<>>"), 3, [note(nkRootWrong, 3)])

block catalogBesideLargeObject:
  # Only an object that the search does not need may exceed a limit.
  let tight = PdfLimits(maxStringBytes: 4)
  checkCatalog(
    fileOf([NoPages, "<</Type/Catalog/Pages 1 0 R>>", "(12345)"], "<<>>"),
    2,
    [note(nkObjectUnreadable, 3), note(nkRootWrong, 2)],
    tight,
  )
  fails(PdfLimitError, "maxStringBytes"):
    var r = openPdf(fileOf(["(12345)", NoPages, Catalog]), tight)
    discard r.catalog

block noCatalog:
  for pdf in [fileOf([]), fileOf(["null", NoPages])]:
    fails(PdfSyntaxError, "no document catalog"):
      var r = openPdf(pdf)
      discard r.catalog

block referencesUpToLimit:
  let chain = fileOf(["2 0 R", "3 0 R", "<</Type/Catalog/Pages 3 0 R>>"])
  checkCatalog(chain, 3, limits = PdfLimits(maxReferenceHops: 3))
  fails(PdfLimitError, "maxReferenceHops"):
    var r = openPdf(chain, PdfLimits(maxReferenceHops: 2))
    discard r.catalog

block objectsInUse:
  var r =
    openPdf(fileOf(["(a)", "(b)"]).replace("0000000009 00000 n", "0000000009 00000 f"))
  doAssert r.refs == @[at(2)]
  r =
    openPdf(fileOf(["(a)", "(b)"]).replace("0000000009 00000 n", "0000000009 65536 n"))
  doAssert r.refs == @[at(2)]
  # Object 0 is never one, whatever its entry says.
  r = openPdf(fileOf(["(a)"]).replace("65535 f", "00000 n"))
  doAssert r.refs == @[at(1)]

block streamDataStaysInFile:
  var r = openPdf(fileOf(["<</Length 3>>stream\nabc\nendstream"]))
  let found = r.lookUp(toPdf(at(1)))
  doAssert found.id == at(1)
  doAssert found.value.kind == pkStream and found.value.streamData == ""
  doAssert r.load(at(1)).streamData == "abc"

block fuzzSeedsPass:
  for seed in pageSeeds():
    checkPages(seed)
