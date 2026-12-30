## Before the modules existed, importing them failed. Each line is one guard removed
## alone. The named case is the first that failed, and the file was put back.
##
## removed nkPageKidsLeft (pages.nim:107): kidsBesideContents failed, missing note num 3
## removed holder as number (pages.nim:197): unusableKids failed, note num 2 became 0
## removed nkPageType (pages.nim:109): kindsWithoutType failed, missing note num 2
## removed nkNodeContents (pages.nim:143): kindsWithoutType failed, missing note num 2
## removed nkPageKids (pages.nim:133): kidsMissing failed, missing note num 2
## removed nkPageCount (pages.nim:162): countIsOnlyAHint failed, missing note num 2
## removed nkPageLoop (pages.nim:171): nodeAboveItself failed, missing note num 2
## removed maxPages (pages.nim:122): treeLimits failed with expected: maxPages
## removed maxPageTreeDepth (pages.nim:140): treeLimits failed, expected maxPageTreeDepth
## removed page index (pages.nim:394): noSuchPage failed with index -1 not in 0 .. 0
## removed cutTo (pages.nim:257): boxesCutToMediaBox failed, crop not cut to media
## removed quarter turns (pages.nim:289): mendsInsideTheTree failed, missing nkRotateWrong
## removed UserUnit > 0 (pages.nim:295): mendsInsideTheTree failed, missing nkUserUnitWrong
## removed nkContentsWrong (pages.nim:381): contents failed, missing note num 3
## removed nkMediaBoxMissing (pages.nim:408): pagesUnderTrailerCatalog failed, no notes
## removed usedKids (pages.nim:134): objectsMetTwice failed, missing note num 6
## removed own number (pages.nim:197): countIsOnlyAHint failed, note num 2 became 1
## removed empty Kids (pages.nim:79): kidsBesideContents failed, extra notes on /Kids[]
## removed realKids as node (pages.nim:100): kidsBesideContents failed, missing nkNodeContents
## removed second look at /Root (catalog.nim:63): hiddenCatalog failed, extra nkRootWrong 1
## removed second search (catalog.nim:60): hiddenCatalogWithoutRoot failed, no catalog
## removed end of the search (catalog.nim:60): the search for no catalog did not end
## removed no note without a catalog (catalog.nim:65): noCatalog failed, nkRootWrong 0
## removed scan for a wrong entry (reader.nim:134): hiddenCatalog failed, no catalog, and
## so did oneWrongEntry
##
## A page with /Type /Page, real /Kids and /Contents dropped those kids and added no note.
## Negative numbers made up for things without one: pagesUnderTrailerCatalog failed with
## the notes -2 and -3.
##
## removed scale check (pages.nim:454): viewScaleRefused failed, no ValueError
## Every displaySizes row failed with displaySize returning a default PageSize.
## Without exchanging the sides for quarter turns, displaySizes got 70 by 160 for 90.
## With the 270 case given `crop.bottom` for `crop.top`, viewMatrices failed.
##
## Seen to fail, for how work grows, with a copy of the open node at each kid: largeObjectListedOften.

import std/[assertions, importutils, sequtils, strutils, tables]
import nimPDFio/[document, geometry, limits, objects, reader]
import nimPDFio/doc/[catalog, pages]
import ./fuzz/fdocpages

privateAccess(PdfReader)
privateAccess(typeof(PdfReader().kept[1]))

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
    var r = openPdf(pdf)
    # Seen to fail with "the PDF file has no document catalog at byte 0", offset 0.
    try:
      discard r.catalog
      doAssert false, "found a catalog"
    except PdfSyntaxError as error:
      doAssert error.msg ==
        "the PDF file has no document catalog, from which its " &
        "pages are found: it is damaged or incomplete", error.msg
      doAssert error.offset == -1
    doAssert r.notes.len == 0, $r.notes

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

func box(left, bottom, right, top: float): PdfBox =
  PdfBox(left: left, bottom: bottom, right: right, top: top)

const Letter = box(0, 0, 612, 792)

func tree(objects: varargs[string]): string =
  ## A file whose page tree starts at object 2, the first one given.
  fileOf(@[Catalog] & @objects)

proc allPages(pdf: string, notes: openArray[PdfNote] = []): seq[PdfPage] =
  ## Every page of a file that must give exactly these notes, in any order.
  var r = openPdf(pdf)
  let pages = r.readPages
  result = @[]
  for i in 0 ..< pages.pageCount:
    result.add r.page(pages, i)
  for note in notes:
    doAssert note in r.notes, "missing " & $note & " in " & $r.notes
  doAssert r.notes.len == notes.len, $r.notes

proc nums(pdf: string, notes: openArray[PdfNote] = []): seq[int] =
  pdf.allPages(notes).mapIt(int(it.id.num))

proc onePage(entries: string, notes: openArray[PdfNote] = [], above = ""): PdfPage =
  ## Object 3, a page with these entries below a node with the entries `above`.
  let pages = allPages(
    tree(
      "<</Type/Pages/Kids[3 0 R]/Count 1" & above & ">>",
      "<</Type/Page" & entries & ">>",
      "<</Length 1>>stream\nx\nendstream",
      "[4 0 R 4 0 R]",
    ),
    notes,
  )
  doAssert pages.len == 1
  result = pages[0]

const
  Media = "/MediaBox[0 0 100 200]"
  Sized = "/Type/Page" & Media

block whereResourcesStand:
  proc taken(node, page: string, notes: openArray[PdfNote] = []): PdfPage =
    ## Page 3 below node 2, with these entries. Objects 4 and 5 are dictionaries, 6 is
    ## null, 7 refers to 5, and node 8 lists the page as well, with the resources 5 0 R.
    allPages(
      tree(
        "<</Type/Pages/Kids[3 0 R]/Count 1" & Media & node & ">>",
        "<</Type/Page" & page & ">>",
        "<</A 1>>",
        "<</B 2>>",
        "null",
        "5 0 R",
        "<</Type/Pages/Kids[3 0 R]/Count 1/Resources 5 0 R>>",
      ),
      notes,
    )[0]

  let own = taken("/Resources 4 0 R", "/Resources 5 0 R")
  doAssert own.resourcesId == at(5) and "B" in own.resources
  let inherited = taken("/Resources 4 0 R", "")
  doAssert inherited.resourcesId == at(4) and "A" in inherited.resources
  # An entry that is null or no dictionary counts as absent, so the node's are taken.
  doAssert taken("/Resources 4 0 R", "/Resources 6 0 R").resourcesId == at(4)
  let wrong = taken("/Resources 4 0 R", "/Resources 3", [note(nkResourcesWrong, 3)])
  doAssert wrong.resourcesId == at(4) and "A" in wrong.resources
  # The node that lists the page gives them, not the one that /Parent names.
  let elsewhere = taken("/Resources 4 0 R", "/Parent 8 0 R")
  doAssert elsewhere.resourcesId == at(4) and "A" in elsewhere.resources
  # The last reference that leads to the dictionary is the object it is.
  doAssert taken("", "/Resources 7 0 R").resourcesId == at(5)
  # Resources written in place are no object, and neither are none.
  doAssert taken("/Resources<</A 1>>", "").resourcesId == at(0)
  doAssert taken("/Resources 4 0 R", "/Resources<</B 2>>").resourcesId == at(0)
  let none = taken("", "")
  doAssert none.resourcesId == at(0) and none.resources.len == 0

block writtenPages:
  for count in [1, 33, 3000]:
    var r = openPdf(documentOf(count))
    let pages = r.readPages
    doAssert pages.pageCount == count
    for i in 0 ..< count:
      let page = r.page(pages, i)
      doAssert page.mediaBox == box(0, 0, 100, float(i + 1))
      doAssert page.artBox == page.mediaBox
      doAssert page.rotation == 0 and page.userUnit == 1
      doAssert page.contents.len == 1
      doAssert r.load(page.contents[0]).streamData == "(page " & $(i + 1) & ") Tj"
    doAssert r.notes.len == 0

block lastPageLeavesContentAlone:
  var r = openPdf(documentOf(3000))
  let pages = r.readPages
  func streams(r: PdfReader): int =
    for parsed in r.kept.values:
      result += ord(parsed.value.kind == pkStream)
  doAssert r.streams == 0
  let last = r.page(pages, 2999)
  doAssert last.mediaBox.top == 3000
  doAssert r.streams == 1

block pagesOfAnotherFile:
  # A mistake of the caller ends in an empty page and not in a Defect.
  var r = openPdf(documentOf(1))
  let pages = r.readPages
  var other = openPdf(fileOf([]))
  doAssert other.page(pages, 0).dict.len == 0

block noSuchPage:
  var r = openPdf(documentOf(1))
  let pages = r.readPages
  for i in [-1, 1, high(int), low(int)]:
    fails(PdfError, "no page " & $i):
      discard r.page(pages, i)

block orderInUnevenTree:
  let pdf = tree(
    "<</Type/Pages/Kids[3 0 R 4 0 R 7 0 R]/Count 4>>",
    "<<" & Sized & ">>",
    "<</Type/Pages/Kids 8 0 R/Count 2>>",
    "<<" & Sized & ">>",
    "<<" & Sized & ">>",
    "<<" & Sized & ">>",
    "[6 0 R 5 0 R]",
  )
  doAssert pdf.nums == @[3, 6, 5, 7]
  # The tree can be a single page.
  doAssert tree("<<" & Sized & ">>").nums == @[2]
  doAssert tree(NoPages).nums.len == 0

block pageInsideTheTree:
  # A page that is no object of its own has no reference, and inherits all the same.
  let pages = allPages(
    tree("<</Type/Pages/Kids[<</Type/Page/Rotate 90>>]/Count 1" & Media & ">>")
  )
  doAssert pages.len == 1
  doAssert pages[0].id == PdfRef()
  doAssert pages[0].rotation == 90 and pages[0].mediaBox == box(0, 0, 100, 200)
  let page = "<</Type/Page/Rotate 90>>"
  doAssert tree("<</Type/Pages/Kids[" & page & page & "]/Count 2" & Media & ">>").nums ==
    @[0, 0]
  # So does a node, and one after another is still read.
  let node = "<</Type/Pages/Count 1/Kids[" & page & "]>>"
  doAssert tree("<</Type/Pages/Kids[" & node & node & "]/Count 2" & Media & ">>").nums ==
    @[0, 0]

block countIsOnlyAHint:
  for count in [
    "", "/Count 0", "/Count 7", "/Count -1", "/Count 99999999999", "/Count/A"
  ]:
    let pdf = tree("<</Type/Pages/Kids[3 0 R]" & count & ">>", "<<" & Sized & ">>")
    doAssert pdf.nums([note(nkPageCount, 2)]) == @[3]
  doAssert tree("<</Type/Pages/Kids[3 0 R]/Count 4 0 R>>", "<<" & Sized & ">>", "1").nums ==
    @[3]

block nodeAboveItself:
  let page = "<<" & Sized & ">>"
  let root = "<</Type/Pages/Kids[2 0 R 3 0 R 4 0 R]/Count 2>>"
  let below = "<</Type/Pages/Kids[2 0 R 5 0 R 3 0 R]/Count 1>>"
  doAssert tree(root, below, page, page).nums(
    [note(nkPageLoop, 2), note(nkPageLoop, 3)]
  ) == @[5, 4]
  # The way back leads through a second reference.
  doAssert tree("<</Type/Pages/Kids[4 0 R 3 0 R]/Count 1>>", page, "2 0 R").nums(
    [note(nkPageLoop, 2)]
  ) == @[3]

block objectsMetTwice:
  let page = "<<" & Sized & ">>"
  # A page is there twice, and inherits from the node it is met below.
  let twice = allPages(
    tree(
      "<</Type/Pages/Kids[3 0 R 4 0 R 6 0 R]/Count 3>>", page,
      "<</Type/Pages/Kids[3 0 R]/Count 1/Rotate 90>>", "null", "3 0 R",
    ),
    [note(nkPageRepeated, 3)],
  )
  doAssert twice.mapIt(int(it.id.num)) == @[3, 3, 3]
  doAssert twice.mapIt(it.rotation) == @[0, 90, 0]
  # A node is there once, and so is an array of kids.
  let node = "<</Type/Pages/Kids[4 0 R]/Count 1>>"
  doAssert tree("<</Type/Pages/Kids[3 0 R 3 0 R]/Count 1>>", node, page).nums(
    [note(nkPageRepeated, 3)]
  ) == @[4]
  let shared = "<</Type/Pages/Kids 6 0 R/Count 1>>"
  doAssert tree(
    "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 1>>", shared, shared, page, "[5 0 R]"
  )
    .nums([note(nkPageRepeated, 6), note(nkPageCount, 4)]) == @[5]

block nodesThatMultiply:
  # Each of 60 nodes names the next one twice, which makes 2^60 ways down.
  var objects: seq[string] = @[]
  for num in 3 .. 62:
    objects.add "<</Type/Pages/Kids[$1 0 R $1 0 R]/Count 0>>" % $num
  objects.add NoPages
  var r = openPdf(tree(objects))
  doAssert r.readPages.pageCount == 0

template allocations(body: untyped): int =
  ## How many allocations `body` takes.
  block:
    privateAccess(AllocStats)
    let before = getAllocStats()
    body
    (getAllocStats() - before).allocCount

proc listedOften(count: int): int =
  ## The allocations of reading a tree that names one page `count` times, with a list and
  ## dictionaries that grow along. A string beside each kid makes a copy of the kids
  ## cost an allocation for each, where one of references alone would cost one in all.
  var entries = ""
  for i in 0 ..< 2 * count div 3:
    entries.add "/K" & $i & " 0"
  let pdf = tree(
    "<</Type/Pages/Kids[" & repeat("3 0 R (x) ", count) & "]>>",
    "<<" & Sized & "/Contents[" & repeat("4 0 R ", count div 3) & "]" & entries & ">>",
    "<</Length 1" & entries & ">>stream\nx\nendstream",
  )
  result = allocations:
    var r = openPdf(pdf)
    let pages = r.readPages
    doAssert pages.pageCount == count
    doAssert r.page(pages, count - 1).contents.len == count div 3

block largeObjectListedOften:
  # Each object is looked at once, and no list is copied for each of its entries. So
  # eight times the file takes at most eight times the allocations, not 64 times.
  let (few, many) = (listedOften(1_000), listedOften(8_000))
  echo "listed often: ", few, " and ", many, " allocations"
  doAssert many <= 8 * few + 200

block unusableKids:
  let page = "<<" & Sized & ">>"
  const Cut = "<<>>stream\nno end"
  for kid in ["null", "7", "(a)", "<<>>", "<</Type/Font>>", ")", "4 0 R", "9 0 R", Cut]:
    var notes = @[note(nkPageNode, 4)]
    if kid in [")", "4 0 R"]:
      notes.add note(nkObjectUnreadable, 4)
    if kid == Cut:
      notes.add [note(nkLengthMissing, 4), note(nkStreamCut, 4)]
    if kid == "9 0 R":
      notes = @[note(nkPageNode, 9)]
    let pdf = tree("<</Type/Pages/Kids[4 0 R 4 0 R 3 0 R]/Count 1>>", page, kid)
    doAssert pdf.nums(notes) == @[3], kid
  # An entry that is no reference is told by the node that has it.
  doAssert tree("<</Type/Pages/Kids[null 3 0 R 5]/Count 1>>", page).nums(
    [note(nkPageNode, 2)]
  ) == @[3]
  doAssert fileOf(["<</Type/Catalog>>"]).nums([note(nkPageNode, 1)]).len == 0

block kidsMissing:
  for kids in ["", "/Kids 3 0 R", "/Kids 9 0 R", "/Kids null"]:
    let pdf = tree("<</Type/Pages/Count 0" & kids & ">>", "<<" & Sized & ">>")
    doAssert pdf.nums([note(nkPageKids, 2)]).len == 0

block kindsWithoutType:
  let root = "<</Kids[3 0 R]/Count 1>>"
  let page = "<<" & Sized & ">>"
  doAssert tree(root, page).nums([note(nkPageType, 2)]) == @[3]
  doAssert tree("<</Type/Page/Kids[3 0 R]/Count 1>>", page).nums([note(nkPageType, 2)]) ==
    @[3]
  let typed = "<</Type/Pages/Kids[3 0 R]/Count 1" & Media & ">>"
  for keys in [
    Media,
    "/Contents 9 0 R",
    "/Resources<<>>",
    "/Rotate 0",
    "/Annots[]",
    "/Type/Pag" & Media,
    "/Type 5" & Media,
    "/Kids null" & Media,
    "/Type/Pages/Contents 9 0 R",
  ]:
    var notes = @[note(nkPageType, 3)]
    if "Contents" in keys:
      notes.add note(nkContentsWrong, 3)
    doAssert tree(typed, "<<" & keys & ">>").nums(notes) == @[3], keys
  # A page with nothing but its /Type is one.
  doAssert tree(typed, "<</Type/Page>>").nums == @[3]
  # A node that also has contents is one, and says that they are not shown.
  doAssert tree("<</Type/Pages/Kids[3 0 R]/Count 1/Contents 3 0 R>>", page).nums(
    [note(nkNodeContents, 2)]
  ) == @[3]

block kidsBesideContents:
  let page = "<<" & Sized & ">>"
  for kind in ["", "/Type 5", "/Type/Font"]:
    let root = "<<" & kind & "/Kids[3 0 R]/Count 1/Contents 9 0 R>>"
    doAssert tree(root, page).nums([note(nkPageType, 2), note(nkNodeContents, 2)]) ==
      @[3], kind
  # Without kids that are there, or with /Type /Page, it is a page. Real kids are noted.
  let below = "<</Type/Pages/Kids[3 0 R]/Count 1" & Media & ">>"
  for kids in ["/Kids[]", "/Kids 9 0 R", "/Kids 7"]:
    doAssert tree(below, "<<" & kids & "/Contents[]>>").nums([note(nkPageType, 3)]) ==
      @[3], kids
  doAssert tree(below, "<</Type/Page/Kids[2 0 R]/Contents[]>>").nums(
    [note(nkPageKidsLeft, 3)]
  ) == @[3]

block pageKidsLeftOut:
  # Broke the note: a page with real /Kids and /Contents kept pageCount 1 and notes empty.
  let child = "<<" & Sized & ">>"
  var r = openPdf(tree("<</Type/Page/Kids[3 0 R]/Contents[]" & Media & ">>", child))
  let found = r.readPages
  doAssert found.pageCount == 1
  let one = r.page(found, 0)
  doAssert one.id.num == 2
  doAssert one.mediaBox == box(0, 0, 100, 200)
  doAssert r.notes == @[note(nkPageKidsLeft, 2)], $r.notes

block pagesUnderTrailerCatalog:
  let page = "<</Type/Page>>"
  let node = "<</Type/Pages/Kids[" & page & " " & page & "]/Count 2>>"
  let catalog = "<</Type/Catalog/Pages " & node & ">>"
  var r = openPdf(fileOf([], "<</Root " & catalog & ">>"))
  let found = r.readPages
  doAssert found.pageCount == 2
  doAssert r.page(found, 0).id.num == 0 and r.page(found, 1).id.num == 0
  doAssert r.page(found, 0).mediaBox == Letter and r.page(found, 1).mediaBox == Letter
  # Nothing above these pages has a number, so one note with 0 stands for both.
  doAssert r.notes == @[note(nkMediaBoxMissing)], $r.notes
  # The same tree in a catalog that is an object is noted by the catalog's number.
  doAssert fileOf([catalog]).nums([note(nkMediaBoxMissing, 1)]) == @[0, 0]

block typedPageWithoutKids:
  let below = "<</Type/Pages/Kids[3 0 R]/Count 1" & Media & ">>"
  for kids in ["/Kids[]", "/Kids 9 0 R", "/Kids 7", "/Kids 4 0 R"]:
    doAssert tree(below, "<</Type/Page" & kids & ">>", "[]").nums == @[3], kids
  doAssert tree("<</Type/Page/Kids[]" & Media & ">>").nums == @[2]

block kidsArrayFirstMetAsKid:
  let pdf = tree(
    "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 1>>",
    "[5 0 R]",
    "<</Type/Pages/Kids 3 0 R/Count 1>>",
    "<<" & Sized & ">>",
  )
  doAssert pdf.nums([note(nkPageNode, 3)]) == @[5]

block mendsInsideTheTree:
  # A page or node written in the tree is noted by the object that holds it.
  let page = "<</Type/Page>>"
  discard allPages(
    tree(
      "<</Type/Pages/Kids[" & page & " 3 0 R]/Count 2>>",
      "<</Type/Pages/Kids[" & page & "]/Count 1>>",
    ),
    [note(nkMediaBoxMissing, 2), note(nkMediaBoxMissing, 3)],
  )
  let faulty =
    "<</MediaBox[0 0 9 9]/CropBox[20 20 30 30]/TrimBox 7/Rotate 1/UserUnit 0" &
    "/Resources 7/Contents 7>>"
  let node = "<</Kids[" & faulty & "]/Count 5/Contents 7>>"
  let found = allPages(
    tree(
      "<</Type/Pages/Kids[3 0 R]/Count 1>>",
      "<</Type/Pages/Kids[" & node & " null]/Count 1>>",
    ),
    [
      note(nkPageType, 3),
      note(nkNodeContents, 3),
      note(nkPageCount, 3),
      note(nkPageNode, 3),
      note(nkBoxWrong, 3),
      note(nkRotateWrong, 3),
      note(nkUserUnitWrong, 3),
      note(nkResourcesWrong, 3),
      note(nkContentsWrong, 3),
    ],
  )
  doAssert found.len == 1
  # A node written inside another passes the number on.
  let inner = "<</Type/Pages/Kids 7/Count 0>>"
  discard allPages(
    tree("<</Type/Pages/Kids[<</Type/Pages/Kids[" & inner & "]/Count 0>>]/Count 0>>"),
    [note(nkPageKids, 2)],
  )

block treeLimits:
  let pdf = documentOf(33)
  template readWith(options: PdfLimits): int =
    var r = openPdf(pdf, options)
    r.readPages.pageCount

  doAssert readWith(PdfLimits(maxPages: 33, maxPageTreeDepth: 2)) == 33
  fails(PdfLimitError, "maxPages"):
    discard readWith(PdfLimits(maxPages: 32))
  fails(PdfLimitError, "maxPageTreeDepth"):
    discard readWith(PdfLimits(maxPageTreeDepth: 1))
  # One page listed often counts each time.
  fails(PdfLimitError, "maxPages"):
    var r = openPdf(
      tree("<</Type/Pages/Kids[3 0 R 3 0 R 3 0 R]>>", "<<" & Sized & ">>"),
      PdfLimits(maxPages: 2),
    )
    discard r.readPages

block veryDeepTree:
  # The walk does not recurse, so the caller's limit alone counts.
  var objects: seq[string] = @[]
  for num in 3 .. 50_002:
    objects.add "<</Type/Pages/Kids[" & $num & " 0 R]/Count 1>>"
  objects.add "<<" & Sized & ">>"
  var r = openPdf(tree(objects), PdfLimits(maxPageTreeDepth: 50_000))
  let pages = r.readPages
  doAssert pages.pageCount == 1
  doAssert r.page(pages, 0).id == at(50_002)

block boxes:
  let page = onePage(
    "/MediaBox[10 20 110.5 220]/CropBox[20 30 100 200]/BleedBox[21 31 99 199]" &
      "/TrimBox[22 32 98 198]/ArtBox[23 33 97 197]"
  )
  doAssert page.mediaBox == box(10, 20, 110.5, 220)
  doAssert page.cropBox == box(20, 30, 100, 200)
  doAssert page.bleedBox == box(21, 31, 99, 199)
  doAssert page.trimBox == box(22, 32, 98, 198)
  doAssert page.artBox == box(23, 33, 97, 197)

block boxDefaults:
  let page = onePage(Media & "/CropBox[10 10 50 50]")
  for other in [page.bleedBox, page.trimBox, page.artBox]:
    doAssert other == page.cropBox
  doAssert page.cropBox == box(10, 10, 50, 50)
  doAssert onePage(Media).cropBox == box(0, 0, 100, 200)

block boxCorners:
  for corners in ["[100 200 0 0]", "[0 200 100 0]", "[100 0 0 200]"]:
    doAssert onePage("/MediaBox" & corners).mediaBox == box(0, 0, 100, 200)
  doAssert onePage("/MediaBox[-5 -6 5 6]").mediaBox == box(-5, -6, 5, 6)

block boxesCutToMediaBox:
  let page = onePage(
    Media & "/CropBox[-10 50 90 900]/BleedBox[5 -5 200 40]/TrimBox[-1 -1 101 201]" &
      "/ArtBox[50 60 70 80]"
  )
  doAssert page.cropBox == box(0, 50, 90, 200)
  doAssert page.bleedBox == box(5, 0, 100, 40)
  doAssert page.trimBox == page.mediaBox
  doAssert page.artBox == box(50, 60, 70, 80)
  for key in ["CropBox", "BleedBox", "TrimBox", "ArtBox"]:
    let outside = onePage(Media & "/" & key & "[100 0 300 200]", [note(nkBoxWrong, 3)])
    doAssert outside.cropBox == page.mediaBox and outside.artBox == page.mediaBox

block mediaBoxMissing:
  doAssert onePage("", [note(nkMediaBoxMissing, 3)]).mediaBox == Letter
  for value in [
    "[0 0 0 0]", "[0 0 100 0]", "[0 0 0 100]", "[0 0 100]", "[0 0 1 1 1]", "[0 0 /A 1]",
    "7", "[0 0 null 1]", "[]", "[/A 0 100 200]",
  ]:
    let page =
      onePage("/MediaBox " & value, [note(nkBoxWrong, 3), note(nkMediaBoxMissing, 3)])
    doAssert page.mediaBox == Letter and page.cropBox == Letter, value

block rotation:
  for (written, turned) in {
    "0": 0,
    "90": 90,
    "180": 180,
    "270": 270,
    "360": 0,
    "450": 90,
    "-90": 270,
    "-180": 180,
    "-270": 90,
    "-360": 0,
    "-810": 270,
    "90.0": 90,
  }:
    doAssert onePage(Media & "/Rotate " & written).rotation == turned, written
  for written in ["45", "-1", "90.5", "/R", "[90]"]:
    let page = onePage(Media & "/Rotate " & written, [note(nkRotateWrong, 3)])
    doAssert page.rotation == 0, written

block userUnit:
  doAssert onePage(Media & "/UserUnit 2.5").userUnit == 2.5
  for written in ["0", "-1", "/A"]:
    doAssert onePage(Media & "/UserUnit " & written, [note(nkUserUnitWrong, 3)]).userUnit ==
      1
  # It is not inherited.
  doAssert onePage(Media, above = "/UserUnit 2").userUnit == 1

block displaySizes:
  const Crop = "/CropBox[10 20 80 180]"
  var mismatches: seq[string] = @[]
  for (label, entries, notes, width, height) in [
    ("0", Crop & "/Rotate 0", @[], 70.0, 160.0),
    ("90", Crop & "/Rotate 90", @[], 160.0, 70.0),
    ("180", Crop & "/Rotate 180", @[], 70.0, 160.0),
    ("270", Crop & "/Rotate 270", @[], 160.0, 70.0),
    ("45", Crop & "/Rotate 45", @[note(nkRotateWrong, 3)], 70.0, 160.0),
    ("-90", Crop & "/Rotate -90", @[], 160.0, 70.0),
    ("450", Crop & "/Rotate 450", @[], 160.0, 70.0),
    ("partly outside", "/CropBox[-10 50 90 900]", @[], 90.0, 150.0),
    ("empty", "/CropBox[10 20 10 180]", @[note(nkBoxWrong, 3)], 100.0, 200.0),
    ("outside", "/CropBox[100 0 300 200]", @[note(nkBoxWrong, 3)], 100.0, 200.0),
    ("reversed corners", "/CropBox[80 180 10 20]", @[], 70.0, 160.0),
    ("UserUnit 2", Crop & "/UserUnit 2", @[], 140.0, 320.0),
    ("UserUnit 0", Crop & "/UserUnit 0", @[note(nkUserUnitWrong, 3)], 70.0, 160.0),
    ("UserUnit -2", Crop & "/UserUnit -2", @[note(nkUserUnitWrong, 3)], 70.0, 160.0),
    ("UserUnit absent", Crop, @[], 70.0, 160.0),
    ("crop, turn and unit", Crop & "/Rotate 90/UserUnit 2", @[], 320.0, 140.0),
  ]:
    let size = onePage(Media & entries, notes).displaySize
    if size != PageSize(width: width, height: height):
      mismatches.add label & " got " & $size
  doAssert mismatches.len == 0, mismatches.join(", ")

block writeDisplaySize:
  let size = onePage(Media & "/CropBox[10 20 80 180]/Rotate 90/UserUnit 2").displaySize
  var made = initPdfDocument("Same size")
  made.addPage(size, "")
  made.finish()
  doAssert made.take().allPages[0].displaySize == PageSize(width: 320, height: 140)

block inheritedKeys:
  let above = "/MediaBox[0 0 50 60]/CropBox[1 2 30 40]/Rotate 90/Resources<</A 1>>"
  let bare = onePage("", above = above)
  doAssert bare.mediaBox == box(0, 0, 50, 60)
  doAssert bare.cropBox == box(1, 2, 30, 40)
  doAssert bare.rotation == 90
  doAssert bare.resources["A"] == toPdf(1)
  doAssert bare.dict.len == 1
  # A null counts as absent.
  doAssert onePage("/Rotate null/MediaBox 9 0 R", above = above).rotation == 90
  let own = onePage(
    "/MediaBox[0 0 7 8]/CropBox[0 0 5 6]/Rotate 0/Resources<</B 2>>", above = above
  )
  doAssert own.mediaBox == box(0, 0, 7, 8)
  doAssert own.cropBox == box(0, 0, 5, 6)
  doAssert own.rotation == 0
  doAssert own.resources.len == 1 and own.resources["B"] == toPdf(2)
  # The other boxes are not inherited.
  doAssert onePage(Media, above = "/TrimBox[0 0 5 5]").trimBox == box(0, 0, 100, 200)

block nearestNodeAbove:
  let pages = allPages(
    tree(
      "<</Type/Pages/Kids[3 0 R 5 0 R]/Count 2/Rotate 90/MediaBox[0 0 10 10]>>",
      "<</Type/Pages/Kids[4 0 R]/Count 1/Rotate 180>>",
      # /Parent names the wrong node, and the way down counts.
      "<</Type/Page/Parent 2 0 R>>",
      "<</Type/Page/Parent 3 0 R>>",
    )
  )
  doAssert pages.mapIt(it.rotation) == @[180, 90]
  doAssert pages[0].mediaBox == box(0, 0, 10, 10)

block unusableValueLeavesTheOneAbove:
  let page = onePage(
    "/Rotate 45/Resources 7",
    [note(nkRotateWrong, 3), note(nkResourcesWrong, 3)],
    above = Media & "/Rotate 90/Resources<</A 1>>",
  )
  doAssert page.rotation == 90 and page.resources.len == 1
  # The note is about the node that has the value.
  doAssert onePage(Media, [note(nkRotateWrong, 2)], above = "/Rotate 1").rotation == 0

block valuesBehindReferences:
  let pages = allPages(
    tree(
      "<</Type/Pages/Kids[3 0 R]/Count 1/Resources 4 0 R/Rotate 6 0 R>>",
      "<</Type/Page/MediaBox 5 0 R/UserUnit 7 0 R>>", "<</Font<<>>>>",
      "[0 0 6 0 R 6 0 R]", "90", "2",
    )
  )
  doAssert "Font" in pages[0].resources
  doAssert pages[0].mediaBox == box(0, 0, 90, 90)
  doAssert pages[0].rotation == 90 and pages[0].userUnit == 2

block contents:
  doAssert onePage(Media).contents.len == 0
  doAssert onePage(Media & "/Contents null").contents.len == 0
  doAssert onePage(Media & "/Contents 4 0 R").contents == @[at(4)]
  doAssert onePage(Media & "/Contents[4 0 R]").contents == @[at(4)]
  doAssert onePage(Media & "/Contents 5 0 R").contents == @[at(4), at(4)]
  doAssert onePage(Media & "/Contents[]").contents.len == 0
  for value in ["9 0 R", "7", "<<>>", "[9 0 R]", "[null]", "3 0 R"]:
    let page = onePage(Media & "/Contents " & value, [note(nkContentsWrong, 3)])
    doAssert page.contents.len == 0, value
  let mixed =
    onePage(Media & "/Contents[9 0 R 4 0 R 3 4 0 R]", [note(nkContentsWrong, 3)])
  doAssert mixed.contents == @[at(4), at(4)]

block damagedPartsLeaveThePage:
  let pages = allPages(
    tree(
      "<</Type/Pages/Kids[3 0 R]/Count 1" & Media & ">>",
      "<</Type/Page/MediaBox 4 0 R/Contents[5 0 R 7 0 R]/Resources 6 0 R>>",
      ")",
      "<<>>stream\nno end",
      "6 0 R",
      ")",
    ),
    [
      note(nkObjectUnreadable, 4),
      note(nkObjectUnreadable, 6),
      note(nkObjectUnreadable, 7),
      note(nkContentsWrong, 3),
      note(nkLengthMissing, 5),
      note(nkStreamCut, 5),
    ],
  )
  doAssert pages[0].mediaBox == box(0, 0, 100, 200)
  # A stream that is cut short still draws what it has.
  doAssert pages[0].contents == @[at(5)]

func hidden(objects: openArray[string], trailer = "<</Root 1 0 R>>"): string =
  ## A file whose table starts at 1 instead of 0, which hides object 1.
  fileOf(objects, trailer, first = 1)

const FivePages = [
  Catalog,
  "<</Type/Pages/Kids[3 0 R 4 0 R 5 0 R 6 0 R 7 0 R]/Count 5" & Media & ">>",
  "<</Type/Page>>",
  "<</Type/Page>>",
  "<</Type/Page>>",
  "<</Type/Page>>",
  "<</Type/Page>>",
]

block hiddenCatalog:
  # The table lists an object 8, which the file does not have.
  let pdf = hidden(FivePages)
  let corrected = [note(nkRebuiltMisplaced), note(nkObjectUnreadable, 8)]
  checkCatalog(pdf, 1, corrected)
  doAssert pdf.nums(corrected) == @[3, 4, 5, 6, 7]
  # Without its end the file has no whole table and no trailer.
  let cut = pdf[0 ..< pdf.len - 200]
  doAssert "xref" in cut and "trailer" notin cut
  checkCatalog(cut, 1, [note(nkRebuiltUnreadable)])
  doAssert cut.nums([note(nkRebuiltUnreadable)]) == @[3, 4, 5, 6, 7]

block hiddenCatalogBesideAnother:
  # /Root wins over the catalog that the search met first.
  checkCatalog(
    hidden([Catalog, NoPages, Catalog]),
    1,
    [note(nkRebuiltMisplaced), note(nkObjectUnreadable, 4)],
  )

block hiddenCatalogWithoutRoot:
  # The objects that came to life are searched too.
  checkCatalog(
    hidden([Catalog, NoPages], "<<>>"),
    1,
    [note(nkRebuiltMisplaced), note(nkObjectUnreadable, 3), note(nkRootWrong, 1)],
  )

block oneWrongEntry:
  # Each object in turn, from the catalog to the contents, stands elsewhere than its
  # entry says.
  let objects = [
    Catalog, "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox 4 0 R>>",
    "<</Type/Page/Contents 5 0 R>>", "[0 0 100 200]",
    "<</Length 3>>stream\n0 g\nendstream",
  ]
  let sound = fileOf(objects)
  for num in 1 .. objects.len:
    let place = align($sound.find($num & " 0 obj"), 10, '0')
    let pdf = sound.replace(place & " 00000 n", "0000000002 00000 n")
    doAssert pdf != sound
    let pages = pdf.allPages([note(nkRebuiltMisplaced)])
    doAssert pages.len == 1 and pages[0].id == at(3), $num
    doAssert pages[0].mediaBox == box(0, 0, 100, 200), $num
    doAssert pages[0].contents == @[at(5)], $num

block fuzzSeedsPass:
  for seed in pageSeeds():
    checkPages(seed)
    var changed = seed
    for i, original in seed:
      for c in ['0', '3', ' ', '[', '/', '\xFF']:
        changed[i] = c
        checkPages(changed)
      changed[i] = original

func turnedPage(rotation: int, userUnit = 1.5): PdfPage =
  PdfPage(cropBox: box(50, 30, 250, 180), rotation: rotation, userUnit: userUnit)

block viewMatrices:
  # 0.7 pixels a point and units of 1.5 points: 1.05 pixels a unit, so the crop box of
  # 200 x 150 units is 210 x 157.5 pixels. For each turn: the page's corner that a viewer
  # shows at the top left, the opposite one, and where each goes, as does (70, 50).
  let turns = {
    0: ((50.0, 180.0), (250.0, 30.0), (210.0, 157.5), (21.0, 136.5)),
    90: ((50.0, 30.0), (250.0, 180.0), (157.5, 210.0), (21.0, 21.0)),
    180: ((250.0, 30.0), (50.0, 180.0), (210.0, 157.5), (189.0, 21.0)),
    270: ((250.0, 180.0), (50.0, 30.0), (157.5, 210.0), (136.5, 189.0)),
  }
  for (rotation, expected) in turns:
    let (first, last, size, inner) = expected
    let m = turnedPage(rotation).toPixels(0.7)
    for (place, pixel) in [(first, (0.0, 0.0)), (last, size), ((70.0, 50.0), inner)]:
      let got = m.apply(place[0], place[1])
      doAssert abs(got.x - pixel[0]) < 1e-3 and abs(got.y - pixel[1]) < 1e-3,
        $rotation & ": " & $got

block viewScaleRefused:
  for scale in [0.0, -1.0, NaN, Inf]:
    doAssertRaises ValueError:
      discard turnedPage(0).toPixels(scale)
  # Too large a product of two finite numbers.
  doAssertRaises ValueError:
    discard turnedPage(0, userUnit = 1e200).toPixels(1e200)
