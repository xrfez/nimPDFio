## Pages of a file picked, put in another order and left out, then saved as a new file.
##
## `picked` saves the picks and compares each page of the new file, object by object and
## stream by stream, with a walk of this file's own (`pagesOf`) over the old one. Before
## `edit/pages.nim` there was no `selectPages`, and this file did not compile.
##
## Each check was removed alone, and the case named beside it failed:
##   The list of pages in edit.nim: read again after a change, though not after one that
##   leaves a page a page, by each of its signs (pagesAsTheyStand); the second walk
##   (tableCorrectedOnTheWay).
##   What a page takes from above: a value of no use passed over and noted, in a page and in
##   a node (damagedTrees); its own first (nestedTree); no node or none that gives it
##   (flatTree, rootsOfOtherKinds); `/Resources` in place shared, once for each node
##   (nestedTree); each object judged once (sharedLargeValues).
##   The new tree: entries that have no place in a root, /Type of a page, a page written in
##   the tree (damagedTrees); a new root, the catalog that leads to it, one in the trailer
##   (rootsOfOtherKinds, flatTree); a copy of a page named twice (aPageTwice); a catalog
##   that is listed as a page (catalogAsAPage).
##   Losses: /Pg, /P but not that of an annotation, what pages showed, what a kept page
##   shows too (contentThatStays); an array read once (sharedLargeValues). A field named
##   only as /Parent, through others, in a circle, and one that is no field (fieldByParent).
##   A parent that is no reference or no dictionary, and an item that is no reference, are
##   not defects (contentThatStays). A widget a kept page shows is not followed, as an item
##   or as the annotation itself (fieldByParent). A chain past maxReferenceHops is refused
##   before a page changes (fieldByParent). An absent /Annots is not a reference (picked).
##   The array of annotations is read once for parents too (sharedLargeValues).
##   Refusals: no pick, an index below 0 or past the end (refusals).

import std/[assertions, importutils, sequtils, sets, strutils, tables, times]
import nimPDFio
import nimPDFio/draw/[interpret, list]
import nimPDFio/edit/edit
import nimPDFio/picture/[pageimages, picture]
import nimPDFio/standins
import ./fuzz/feditpages

privateAccess(PdfEdit)

type
  Body = tuple[num: int, text: string] ## An object that lies in the file.

  Seen = object ## A page as `pagesOf` finds it.
    id: PdfRef
    dict: PdfDict ## With what it inherits.
    own: PdfDict

const Inherited = @["Resources", "MediaBox", "CropBox", "Rotate"]

func at(num: int): PdfRef =
  PdfRef(num: int32(num))

func note(what: PdfNoteKind, num: int): PdfNote =
  PdfNote(what: what, num: int32(num))

func streamOf(data: string, dict = ""): string =
  "<<" & dict & "/Length " & $data.len & ">>\nstream\n" & data & "\nendstream"

func line(offset: int, kind = 'n'): string =
  align($offset, 10, '0') & " 00000 " & kind & " \n"

func fileOf(
    bodies: openArray[Body], root = "1 0 R", wrong = 0, missing = 0, trailer = ""
): string =
  ## A file with a classic table. The entry of the object `wrong` leads elsewhere, and
  ## `missing` has none.
  result = "%PDF-1.4\n"
  var table = "xref\n0 1\n0000000000 65535 f \n"
  for (num, text) in bodies:
    if num != missing:
      table.add $num & " 1\n" & line(result.len + ord(num == wrong))
    result.add $num & " 0 obj\n" & text & "\nendobj\n"
  let start = result.len
  result.add table & "trailer\n<</Size " & $(bodies.mapIt(it.num).max + 1) & "/Root " &
    root & trailer & ">>\nstartxref\n" & $start & "\n%%EOF\n"

func shows(word: string): string =
  streamOf("BT /F 24 Tf 20 20 Td (" & word & ") Tj ET")

func plainFile(count: int, catalog = "", extra: seq[Body] = @[], page = ""): string =
  ## Pages 11, 12 and so on in a flat tree. Their contents are 111, 112 and so on, or
  ## stand behind the last page when there are more than a hundred.
  let contents = 10 + max(count, 100)
  var bodies: seq[Body] = @[
    (1, "<</Type/Catalog/Pages 2 0 R" & catalog & ">>"),
    (
      2,
      "<</Type/Pages/MediaBox[0 0 200 60]/Resources<</Font<</F 3 0 R>>>>/Count " & $count &
        "/Kids[" & toSeq(1 .. count).mapIt($(10 + it) & " 0 R").join(" ") & "]>>",
    ),
    (3, "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"),
  ]
  for i in 1 .. count:
    let annots =
      if page.len > 0:
        page.replace("$i", $i)
      else:
        ""
    bodies.add (
      10 + i,
      "<</Type/Page/Parent 2 0 R/Contents " & $(contents + i) & " 0 R" & annots & ">>",
    )
    bodies.add (contents + i, shows("Word" & $i))
  fileOf(bodies & extra)

proc save(e: var PdfEdit, accept: set[SaveLoss] = {}): string =
  result = ""
  for part in e.wholeFile(accept):
    result.add part

proc pagesOf(r: var PdfReader): seq[Seen] =
  ## Walks a sound tree: a node has /Kids, and a page takes what the nearest node has.
  proc walk(r: var PdfReader, value: PdfObject, above: PdfDict, found: var seq[Seen]) =
    let dict = r.resolve(value).dictVal
    var here = above
    for key, entry in dict:
      if key in Inherited or "Kids" notin dict:
        here[key] = entry
    if "Kids" in dict:
      for kid in r.resolve(dict["Kids"]).arrayVal:
        r.walk(kid, here, found)
    else:
      let id =
        if value.kind == pkRef:
          value.refVal
        else:
          PdfRef()
      found.add Seen(id: id, dict: here, own: dict)

  result = @[]
  let catalog = r.resolve(r.trailer["Root"]).dictVal
  r.walk(catalog["Pages"], PdfDict(), result)

type Comparison = object
  old, new: PdfReader
  met: Table[PdfRef, PdfRef] ## New objects by the old ones.
  pages: Table[PdfRef, PdfRef] ## The same for pages. A removed one has the number 0.

proc compare(c: var Comparison, old, new: PdfObject) =
  if old.kind == pkRef and old.refVal in c.pages:
    let page = c.pages[old.refVal]
    doAssert new == (if page.num == 0: toPdf() else: toPdf(page)), $old & " " & $new
  elif old.kind == pkRef and old.refVal in c.met:
    doAssert new.refVal == c.met[old.refVal], "a shared object was copied"
  elif old.kind == pkRef:
    c.met[old.refVal] = new.refVal
    c.compare(c.old.load(old.refVal), c.new.load(new.refVal))
  else:
    doAssert old.kind == new.kind, $old & " " & $new
    case old.kind
    of pkArray:
      doAssert old.arrayVal.len == new.arrayVal.len
      for i, item in old.arrayVal:
        c.compare(item, new.arrayVal[i])
    of pkDict, pkStream:
      let (a, b) =
        if old.kind == pkDict:
          (old.dictVal, new.dictVal)
        else:
          doAssert old.streamData == new.streamData, "other data"
          (old.streamDict, new.streamDict)
      doAssert a.len == b.len, $a & " " & $b
      for key, value in a:
        c.compare(value, b[key])
    else:
      doAssert old == new, $old & " " & $new

proc checkFlat(r: var PdfReader, count: int): seq[Seen] =
  ## The tree has one node, and every page has all it needs.
  let root = r.resolve(r.trailer["Root"]).dictVal["Pages"]
  let node = r.resolve(root).dictVal
  doAssert node["Count"] == toPdf(count) and node["Kids"].arrayVal.len == count
  for key in Inherited & "Parent" & "Contents":
    doAssert key notin node, key & " stayed in the root"
  result = r.pagesOf
  doAssert result.mapIt(it.id).toHashSet.len == count, "an object is two pages"
  for page in result:
    doAssert page.own["Parent"] == root and page.own["Type"] == toPdf(PdfName("Page"))

proc comparePages(pdf, saved: string, picks: openArray[int]) =
  var c = Comparison(old: openPdf(pdf), new: openPdf(saved))
  let before = c.old.pagesOf
  let after = c.new.checkFlat(picks.len)
  for page in before:
    c.pages[page.id] = PdfRef()
  for i, pick in picks:
    if c.pages[before[pick].id].num == 0:
      c.pages[before[pick].id] = after[i].id
  for i, pick in picks:
    # What a node held in place is an object now, so its reference is followed first.
    var dict = before[pick].dict
    dict["Type"] = toPdf(PdfName("Page"))
    dict.del("Parent")
    doAssert dict.len + 1 == after[i].own.len, "other entries: " & $after[i].own
    for key, value in dict:
      var there = after[i].own[key]
      if key == "Resources" and value.kind == pkDict:
        there = c.new.resolve(there)
      c.compare(value, there)

proc picked(pdf: string, picks: openArray[int], accept: set[SaveLoss] = {}): string =
  var e = editPdf(pdf)
  e.selectPages(picks)
  doAssert e.pageCount == picks.len
  doAssert e.losses(saveWhole) == accept, $e.losses(saveWhole)
  result = e.save(accept)
  comparePages(pdf, result, picks)

proc words(pdf: string): string =
  ## The words that the pages show, by their content streams, with /Rotate where not 0.
  var r = openPdf(pdf)
  let pages = r.readPages
  var all: seq[string] = @[]
  for i in 0 ..< pages.pageCount:
    let page = r.page(pages, i)
    var word = "-"
    for part in page.contents:
      word = r.load(part).streamData.split({'(', ')'})[1]
    if page.rotation != 0:
      word.add "@" & $page.rotation
    all.add word
  result = all.join(" ")

template refused(kind: typedesc, body: untyped): string =
  var said = ""
  try:
    body
    doAssert false, "not refused"
  except kind as error:
    said = error.msg
  said

let Nested: seq[Body] = @[
  (1, "<</Type/Catalog/Pages 2 0 R>>"),
  (
    2,
    "<</Type/Pages/Count 4/Kids[3 0 R 9 0 R]/MediaBox 20 0 R/Rotate 90" &
      "/Resources<</Font<</F 21 0 R>>>>>>",
  ),
  (3, "<</Type/Pages/Parent 2 0 R/Count 3/Kids[4 0 R 8 0 R]/CropBox[0 0 100 50]>>"),
  (4, "<</Type/Pages/Parent 3 0 R/Count 2/Kids[5 0 R 6 0 R]/Rotate 180>>"),
  (5, "<</Type/Page/Parent 4 0 R/Contents 15 0 R>>"),
  (6, "<</Type/Page/Parent 4 0 R/Contents 16 0 R/Rotate 0/MediaBox[0 0 90 90]>>"),
  (8, "<</Type/Page/Parent 3 0 R/Contents 18 0 R/Resources 22 0 R>>"),
  (9, "<</Type/Page/Parent 2 0 R/Contents[19 0 R 15 0 R]/CropBox[0 0 80 40]>>"),
  (15, shows("One")),
  (16, shows("Two")),
  (18, shows("Three")),
  (19, shows("Four")),
  (20, "[0 0 200 60]"),
  (21, "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"),
  (22, "<</Font<</F 21 0 R>>>>"),
] ## Each of the four attributes from one, two or three levels up, or the page's own.

block flatTree:
  let pdf = plainFile(4)
  doAssert pdf.picked([2, 0]).words == "Word3 Word1"
  doAssert "Word2" notin pdf.picked([2, 0]) and "Word4" notin pdf.picked([2, 0])
  doAssert pdf.picked([3, 2, 1, 0]).words == "Word4 Word3 Word2 Word1"
  doAssert pdf.picked([0, 1, 2, 3]).words == "Word1 Word2 Word3 Word4"

block nestedTree:
  let pdf = fileOf(Nested)
  doAssert pdf.picked([3, 1, 0, 2]).words == "One@90 Two One@180 Three@90"
  doAssert pdf.picked([0]).words == "One@180"
  # /Resources in place in a node become one object that the pages share.
  var r = openPdf(pdf.picked([0, 1, 3]))
  let pages = r.pagesOf
  doAssert pages[0].own["Resources"].kind == pkRef
  doAssert pages.allIt(it.own["Resources"] == pages[0].own["Resources"])

block aPageTwice:
  let once = plainFile(3).picked([1])
  let pdf = plainFile(3).picked([1, 0, 1, 1])
  doAssert pdf.words == "Word2 Word1 Word2 Word2"
  doAssert pdf.count("(Word2)") == 1, "the content was copied"
  # A thousand copies cost a dictionary each.
  var picks = newSeqWith(1000, 1)
  let many = plainFile(3).picked(picks)
  doAssert many.count("(Word2)") == 1
  doAssert many.len - once.len < 1000 * 200, $many.len
  # Listed twice in the file: a second object, whichever is picked.
  var bodies = Nested
  bodies[1].text = bodies[1].text.replace("[3 0 R 9 0 R]", "[3 0 R 9 0 R 9 0 R]")
  doAssert fileOf(bodies).picked([4, 3]).words == "One@90 One@90"
  # A page that is picked in one place is not removed in the other.
  doAssert fileOf(bodies).picked([3]).words == "One@90"

block damagedTrees:
  # Each is told by its notes and gives the pages that `readPages` finds.
  proc mended(kids, notes: string, words: string, extra: seq[Body] = @[]) =
    var bodies = @[
      (1, "<</Type/Catalog/Pages 2 0 R>>"),
      (2, "<</Type/Pages/MediaBox[0 0 200 60]" & kids & ">>"),
      (3, "<</Type/Page/Contents 5 0 R>>"),
      (4, "<</Type/Page/Contents 6 0 R/Rotate 45>>"),
      (5, shows("One")),
      (6, shows("Two")),
    ]
    var e = editPdf(fileOf(bodies & extra))
    let count = e.pageCount
    e.selectPages(toSeq(0 ..< count))
    let saved = e.save
    doAssert saved.words == words, saved.words
    doAssert e.notes.mapIt($it.num & " " & $it.what).join("; ").contains(notes) and
      (notes.len > 0 or e.notes.len == 0), $e.notes
    var r = openPdf(saved)
    discard r.checkFlat(count)

  mended("/Count 9/Kids[3 0 R 4 0 R]", $nkPageCount, "One Two")
  mended("/Count 2/Kids[3 0 R 2 0 R 4 0 R]", "2 " & $nkPageLoop, "One Two")
  mended("/Count 2/Kids[3 0 R 5 0 R 4 0 R]", "5 " & $nkPageNode, "One Two")
  mended("/Count 3/Kids[3 0 R 4 0 R 3 0 R]", "3 " & $nkPageRepeated, "One Two One")
  # /Rotate 45 is no rotation: what stands above counts, as `page` says.
  mended("/Count 2/Rotate 90/Kids[3 0 R 4 0 R]", "4 " & $nkRotateWrong, "One@90 Two@90")
  mended("/Count 1/Rotate 30/Kids[3 0 R]", "2 " & $nkRotateWrong, "One")
  mended(
    "/Count 1/Rotate 90/Kids[7 0 R]",
    "7 " & $nkRotateWrong,
    "One@90",
    @[(7, "<</Type/Pages/Count 1/Rotate 45/Kids[3 0 R]>>")],
  )
  mended(
    "/Count 2/Kids[7 0 R 3 0 R]",
    "7 " & $nkPageType,
    "Two One",
    @[(7, "<</Contents 6 0 R>>")],
  )
  # A root is below nothing, and draws nothing.
  mended("/Count 1/Parent 3 0 R/Contents 5 0 R/Kids[3 0 R]", $nkNodeContents, "One")
  # A page written inside the tree becomes an object.
  mended("/Count 2/Kids[<</Type/Page/Contents 6 0 R>>3 0 R]", "", "Two One")

block nothingToInherit:
  # The rotation that is none stays as it stands, and nothing is made up.
  let pdf = fileOf(
    [
      (1, "<</Type/Catalog/Pages 2 0 R>>"),
      (2, "<</Type/Pages/Count 2/Kids[3 0 R 4 0 R]>>"),
      (3, "<</Type/Page/Parent 2 0 R/Rotate 45>>"),
      (4, "<</Type/Page/Parent 2 0 R>>"),
    ]
  )
  var r = openPdf(pdf.picked([1, 0]))
  let pages = r.pagesOf
  doAssert pages[0].own.len == 2 and pages[1].own["Rotate"] == toPdf(45)

block rootsOfOtherKinds:
  let page = "<</Type/Page/Contents 4 0 R/MediaBox[0 0 200 60]>>"
  # The root is a page.
  var bodies: seq[Body] =
    @[(1, "<</Type/Catalog/Pages 2 0 R>>"), (2, page), (4, shows("One"))]
  doAssert fileOf(bodies).picked([0]).words == "One"
  doAssert fileOf(bodies).picked([0, 0]).words == "One One"
  # The root stands in the catalog.
  bodies = @[
    (1, "<</Type/Catalog/Pages<</Type/Pages/Rotate 90/Count 1/Kids[2 0 R]>>>>"),
    (2, page),
    (4, shows("One")),
  ]
  doAssert fileOf(bodies).picked([0]).words == "One@90"
  # And the catalog in the trailer, where nothing can be changed.
  var e = editPdf(fileOf(bodies, root = "<</Type/Catalog/Pages 2 0 R>>"))
  doAssert "catalog that is written in the trailer" in
    refused(PdfUnsupportedError, e.selectPages([0]))
  doAssert e.pageCount == 1 and e.page(0) == at(2) and e.changed.len == 0
  # With a root of its own the tree can change all the same.
  let root = "<</Type/Catalog/Pages 2 0 R>>"
  let plain = plainFile(3).replace("/Root 1 0 R", "/Root " & root)
  e = editPdf(plain)
  e.selectPages([2])
  doAssert e.save.words == "Word3"

block catalogAsAPage:
  # Removed or picked, it stays the catalog: a picked one is copied.
  let pdf =
    plainFile(2, "/MediaBox[0 0 200 60]").replace("[11 0 R 12 0 R]", "[11 0 R 1 0 R ]")
  for (pick, words) in [(0, "Word1"), (1, "-")]:
    var e = editPdf(pdf)
    doAssert e.page(1) == at(1)
    e.selectPages([pick])
    doAssert e.save.words == words
    doAssert e.load(at(1)).dictVal["Type"] == toPdf(PdfName("Catalog"))

block refusals:
  var e = editPdf(plainFile(2))
  doAssert refused(PdfValueError, e.selectPages([])) == "no PDF page picked"
  for pick in [-1, 2, high(int)]:
    let said = "no page " & $pick & " (from 0) among 2 PDF pages"
    doAssert refused(PdfValueError, e.selectPages([0, pick])) == said
    doAssert refused(PdfValueError, (discard e.page(pick))) == said
  doAssert e.changed.len == 0 and e.pageCount == 2
  # No page at all.
  e = editPdf(fileOf([(1, "<</Type/Catalog>>")]))
  doAssert e.pageCount == 0
  discard refused(PdfValueError, e.selectPages([0]))
  # No room for the copy: the pages stay as they were.
  e = editPdf(plainFile(2), PdfLimits(maxObjects: 113))
  discard refused(PdfLimitError, e.selectPages([1, 1, 1]))
  doAssert e.pageCount == 2 and e.save.words == "Word1 Word2"

const Form = "/AcroForm<</Fields[30 0 R]>>"

func widget(more = ""): string =
  "<</Type/Annot/Subtype/Widget/FT/Tx/T(name)/V(Secret)/Rect[0 0 9 9]" & more & ">>"

block contentThatStays:
  proc loses(pdf: string, picks: openArray[int], stays: bool) =
    var e = editPdf(pdf)
    e.selectPages(picks)
    let losses =
      if stays:
        {lossRemovedStays}
      else:
        {}
    doAssert e.losses(saveWhole) == losses, $e.losses(saveWhole)
    if stays:
      try:
        for part in e.wholeFile({lossSignature, lossUnreadable}):
          doAssert false, "written in spite of the loss"
        doAssert false, "not refused"
      except PdfLossError as error:
        doAssert error.losses == losses and $lossRemovedStays in error.msg
    comparePages(pdf, e.save(losses), picks)

  # A form field on page 2, which /Annots of the page names, with a /P and without.
  for p in ["", "/P 12 0 R"]:
    var pdf = plainFile(2, Form, @[(30, widget(p))], "/Annots[3$i 0 R]")
    pdf = pdf.replace("31 0 R", "null  ").replace("32 0 R", "30 0 R")
    pdf.loses([0], stays = true)
    pdf.loses([1], stays = false)
  # The array of annotations is an object, which both pages have: the field is still shown.
  let shared =
    plainFile(2, Form, @[(30, widget("/P 12 0 R")), (31, "[30 0 R]")], "/Annots 31 0 R")
  shared.loses([0], stays = false)
  # An annotation that nothing else refers to goes with its page.
  plainFile(2, "", @[(30, widget())], "/Annots[30 0 R]").loses([0], stays = false)
  # The structure tree: an element, and an item of its kids that names the page itself.
  for item in ["/Pg 1$ 0 R/K 0", "/K[<</Type/MCR/Pg 1$ 0 R/MCID 0>>]"]:
    for page in 1 .. 2:
      let element =
        "<</S/P/P 30 0 R/ActualText(Secret)" & item.replace("$", $page) & ">>"
      plainFile(
        2,
        "/StructTreeRoot 30 0 R",
        @[(30, "<</Type/StructTreeRoot/K 31 0 R>>"), (31, element)],
      )
        .loses([0], stays = page == 2)
  # An article thread with a bead on page 2.
  let beads: seq[Body] = @[
    (30, "<</F 31 0 R/I<</Title(Thread)>>>>"),
    (31, "<</T 30 0 R/N 31 0 R/V 31 0 R/P 12 0 R/R[0 0 9 9]>>"),
  ]
  plainFile(2, "/Threads[30 0 R]", beads).loses([0], stays = true)
  plainFile(2, "/Threads[30 0 R]", beads).loses([1], stays = false)
  # The content of a page is reached from elsewhere.
  plainFile(2, "/Extra 112 0 R").loses([0], stays = true)
  plainFile(2, "/Extra 111 0 R").loses([0], stays = false)
  # The second selection still knows what the first one removed.
  var e = editPdf(plainFile(3, "/Extra 113 0 R"))
  e.selectPages([0, 1])
  e.selectPages([1])
  doAssert e.losses(saveWhole) == {lossRemovedStays}
  # Once the program takes the reference away, nothing is left to name.
  var catalog = e.load(at(1))
  catalog.dictVal.del("Extra")
  e.put(at(1), catalog)
  doAssert e.losses(saveWhole) == {} and e.save.words == "Word2"

block fieldByParent:
  # The field has no /Kids. Only /Parent of a widget on a removed page ties them.
  proc onRemoved(
      extra: seq[Body], annot: string, catalog = "/AcroForm<</Fields[30 0 R]>>"
  ): string =
    result = plainFile(2, catalog, extra, "/Annots[3$i 0 R]")
    result = result.replace("/Annots[31 0 R]", "")
    result = result.replace("/Annots[32 0 R]", annot)

  proc namesLoss(pdf: string, picks: openArray[int] = [0], secret = "HIDDENSECRET") =
    var e = editPdf(pdf)
    e.selectPages(picks)
    doAssert e.losses(saveWhole) == {lossRemovedStays}, $e.losses(saveWhole)
    let saved = e.save({lossRemovedStays})
    doAssert secret in saved, "the value of the field was dropped"
    comparePages(pdf, saved, picks)

  proc noLoss(pdf: string, picks: openArray[int] = [0]) =
    var e = editPdf(pdf)
    e.selectPages(picks)
    doAssert e.losses(saveWhole) == {}, $e.losses(saveWhole)

  let field = "<</FT/Tx/T(name)/V(HIDDENSECRET)>>"
  let widget = "<</Subtype/Widget/Parent 30 0 R/Rect[0 0 1 1]>>"
  onRemoved(@[(30, field), (31, widget)], "/Annots[31 0 R]").namesLoss
  # A chain of three, and a circle, which has to end and still name the field.
  onRemoved(
    @[
      (30, field),
      (31, "<</Subtype/Widget/Parent 32 0 R/Rect[0 0 1 1]>>"),
      (32, "<</Parent 30 0 R>>"),
    ],
    "/Annots[31 0 R]",
  ).namesLoss
  onRemoved(
    @[(30, "<</FT/Tx/T(name)/V(HIDDENSECRET)/Parent 31 0 R>>"), (31, widget)],
    "/Annots[31 0 R]",
  ).namesLoss
  # /Parent is no field. It stays reachable, so the loss is named. A name, or an object
  # that is no dictionary, is not a defect.
  onRemoved(
    @[(30, "<</V(HIDDENSECRET)>>"), (31, widget)], "/Annots[31 0 R]", "/Extra 30 0 R"
  ).namesLoss
  noLoss(
    onRemoved(
      @[(31, "<</Subtype/Widget/Parent/Nope/Rect[0 0 1 1]>>")], "/Annots[31 0 R]", ""
    )
  )
  noLoss(
    onRemoved(
      @[(31, "<</Subtype/Widget/Parent 32 0 R/Rect[0 0 1 1]>>"), (32, "5")],
      "/Annots[31 0 R]",
      "",
    )
  )
  # Radio buttons on two pages, one kept: the same loss as a field that names both in /Kids.
  let kids = "<</FT/Tx/T(name)/V(HIDDENSECRET)/Kids[31 0 R 32 0 R]>>"
  let onFirst = "<</Subtype/Widget/Parent 30 0 R/Rect[0 0 1 1]>>"
  let onSecond = "<</Subtype/Widget/Parent 30 0 R/Rect[2 2 3 3]>>"
  plainFile(2, Form, @[(30, field), (31, onFirst), (32, onSecond)], "/Annots[3$i 0 R]").namesLoss
  plainFile(2, Form, @[(30, kids), (31, onFirst), (32, onSecond)], "/Annots[3$i 0 R]").namesLoss
  noLoss(
    plainFile(
      2, Form, @[(30, field), (31, onFirst), (32, onSecond)], "/Annots[3$i 0 R]"
    ),
    [0, 1],
  )
  # The same widget on a kept page is still shown, as an item and as the annotation itself.
  noLoss(
    plainFile(2, Form, @[(30, field), (31, widget), (32, "[31 0 R]")], "/Annots 32 0 R")
  )
  noLoss(plainFile(2, Form, @[(30, field), (31, widget)], "/Annots 31 0 R"))
  # Written in the page, not as an object.
  onRemoved(@[(30, field)], "/Annots[<</Subtype/Widget/Parent 30 0 R/Rect[0 0 1 1]>>]").namesLoss
  # Past the bound the pages stay as they were.
  let chain = onRemoved(
    @[
      (30, field),
      (31, "<</Subtype/Widget/Parent 32 0 R/Rect[0 0 1 1]>>"),
      (32, "<</Parent 30 0 R>>"),
    ],
    "/Annots[31 0 R]",
  )
  var limited = editPdf(chain, PdfLimits(maxReferenceHops: 1))
  doAssert "maxReferenceHops" in refused(PdfLimitError, limited.selectPages([0]))
  doAssert limited.pageCount == 2
  doAssert limited.load(at(30)).dictVal["V"].strVal == "HIDDENSECRET"

block deadPointers:
  # All that leads to a removed page stays, with null in the place of the page.
  # `comparePages` checks pages alone, so the catalog is compared here.
  let pdf = plainFile(
    2,
    "/OpenAction[12 0 R/Fit]/Dests<</a[12 0 R/Fit]/b[11 0 R/Fit]>>" &
      "/PageLabels<</Nums[0<</S/r>>1<</S/D>>]>>/Outlines 30 0 R",
    @[
      (30, "<</First 31 0 R/Last 31 0 R/Count 1>>"),
      (31, "<</Title(Second)/Parent 30 0 R/Dest[12 0 R/Fit]>>"),
      (32, "<</Type/Annot/Subtype/Link/Rect[0 0 9 9]/Dest[12 0 R/XYZ 0 0 0]>>"),
    ],
    "/Annots[32 0 R]",
  )
  let saved = pdf.picked([0])
  var c = Comparison(old: openPdf(pdf), new: openPdf(saved))
  c.pages[at(12)] = PdfRef()
  c.pages[at(11)] = c.new.pagesOf[0].id
  var old = c.old.load(at(1)).dictVal
  var new = c.new.catalog.dict
  old.del("Pages")
  new.del("Pages")
  c.compare(toPdf(old), toPdf(new))
  doAssert "Word2" notin saved

block pagesAsTheyStand:
  var e = editPdf(plainFile(3))
  doAssert toSeq(0 .. 2).mapIt(e.page(it)) == @[at(11), at(12), at(13)]
  # A page that stays one keeps the list, so a loop over all pages walks the tree once.
  var page = e.load(at(12))
  page.dictVal["Rotate"] = toPdf(90)
  e.put(at(12), page)
  e.put(at(112), e.load(at(112)))
  doAssert e.isListed, "the tree is walked again for a page that stays one"
  doAssert e.pageCount == 3
  # The changed page is what is picked.
  e.selectPages([1, 0])
  doAssert e.page(0) == at(12) and e.save.words == "Word2@90 Word1"
  # The tree itself, a node in place of a page, and a page that is none any more.
  e = editPdf(plainFile(3))
  doAssert e.pageCount == 3
  var tree = e.load(at(2))
  tree.dictVal["Kids"] = toPdf(@[toPdf(at(13)), toPdf(at(11))])
  tree.dictVal["Rotate"] = toPdf(180)
  e.put(at(2), tree)
  doAssert e.pageCount == 2 and e.page(0) == at(13)
  e.selectPages([0])
  doAssert e.save.words == "Word3@180"
  e = editPdf(plainFile(3))
  doAssert e.pageCount == 3
  e.put(
    at(12),
    toPdf(
      initPdfDict(@{"Type": toPdf(PdfName("Page")), "Kids": toPdf(@[toPdf(at(11))])})
    ),
  )
  doAssert toSeq(0 ..< e.pageCount).mapIt(e.page(it)) == @[at(11), at(11), at(13)]
  e.put(at(11), toPdf(initPdfDict(@{"Type": toPdf(PdfName("Font"))})))
  doAssert e.pageCount == 1
  # An entry that was no page becomes one.
  e = editPdf(plainFile(2).replace("/Kids[11 0 R 12 0 R]", "/Kids[11 0 R 3 0 R ]"))
  doAssert e.pageCount == 1
  e.put(at(3), toPdf(initPdfDict(@{"Type": toPdf(PdfName("Page"))})))
  doAssert e.pageCount == 2 and e.page(1) == at(3)
  # Another tree in the catalog.
  e = editPdf(plainFile(3))
  doAssert e.pageCount == 3
  e.put(at(1), toPdf(initPdfDict(@{"Pages": toPdf(at(13))})))
  doAssert e.pageCount == 1 and e.page(0) == at(13)
  e.selectPages([0])
  doAssert e.save.words == "Word3"

block twice:
  var e = editPdf(fileOf(Nested))
  e.selectPages([3, 2, 0, 0])
  e.selectPages([3, 1])
  let saved = e.save
  doAssert saved.words == "One@180 Three@90"
  comparePages(fileOf(Nested), saved, [0, 2])

block pageInObjectStream:
  # The pages 11 and 12 of a file whose table is a stream.
  let holder = 5
  var pairs, values = ""
  var bodies = @[(4, shows("Packed")), (6, shows("Second"))]
  let packed = {
    1: "<</Type/Catalog/Pages 2 0 R>>",
    2: "<</Type/Pages/Count 2/Kids[3 0 R 7 0 R]/MediaBox[0 0 200 60]>>",
    3: "<</Type/Page/Parent 2 0 R/Contents 4 0 R>>",
    7: "<</Type/Page/Parent 2 0 R/Contents 6 0 R>>",
  }
  var rows: array[9, tuple[kind, place, index: int]]
  for i, (num, text) in packed:
    pairs.add $num & " " & $values.len & " "
    values.add text & " "
    rows[num] = (2, holder, i)
  bodies.add (holder, streamOf(pairs & values, "/Type/ObjStm/N 4/First " & $pairs.len))
  var pdf = "%PDF-1.5\n"
  for (num, text) in bodies:
    rows[num] = (1, pdf.len, 0)
    pdf.add $num & " 0 obj\n" & text & "\nendobj\n"
  let start = pdf.len
  rows[8] = (1, start, 0)
  var table = ""
  for row in rows:
    table.add [
      char(row.kind), char(row.place shr 8), char(row.place and 255), char(row.index)
    ].join
  pdf.add "8 0 obj\n" & streamOf(table, "/Type/XRef/W[1 2 1]/Size 9/Root 1 0 R") &
    "\nendobj\nstartxref\n" & $start & "\n%%EOF\n"
  doAssert pdf.picked([1, 0, 1]).words == "Second Packed Second"
  doAssert pdf.picked([0]).words == "Packed"

block tableCorrectedOnTheWay:
  # Page 11 has no entry. That of page 12 leads to it, which has the file scanned, but only
  # when page 11 was taken for null already.
  let sound = plainFile(2)
  let entry = "11 1\n" & line(sound.find("11 0 obj"))
  let wrong = "12 1\n" & line(sound.find("12 0 obj"))
  doAssert entry in sound and wrong in sound
  let pdf =
    sound.replace(entry, "").replace(wrong, "12 1\n" & line(sound.find("11 0 obj")))
  var e = editPdf(pdf)
  doAssert e.pageCount == 2, "a page that the scan found is missing"
  e.selectPages([1, 0])
  doAssert e.save.words == "Word2 Word1"

block pictures:
  # Five kinds of pages: text, lines and areas, an image, a layer, and one turned and cut.
  var doc = initPdfDocument()
  let image = doc.addImage(2, 2, 3, "\xFF\0\0\0\xFF\0\0\0\xFF\xFF\xFF\0")
  let roads = doc.addLayer("Roads")
  const Size = PageSize(width: 100, height: 60)
  var c: Content
  c.text(10, 20, sfHelvetica, 20, "Text")
  doc.addPage(Size, c)
  c = Content()
  c.saved:
    c.setFill(rgb(1, 0.5, 0))
    c.setOpacity(0.5, 1)
    c.fillRect(10, 10, 40, 30, rgb(0, 0, 1))
  c.line(5, 5, 90, 50, 3)
  doc.addPage(Size, c)
  c = Content()
  c.image(image, 10, 10, 40, 40)
  doc.addPage(Size, c)
  c = Content()
  c.layer(roads):
    c.fillRect(20, 20, 50, 20, rgb(0, 1, 0))
  doc.addPage(Size, c)
  c = Content()
  c.text(30, 30, sfTimesBold, 12, "Turned")
  doc.addPage(Size, c)
  doc.finish()
  # The last page takes its turn and its cut from the tree.
  var made = editPdf(doc.take())
  let last = made.page(4)
  var page = made.load(last)
  let tree = page.dictVal["Parent"].refVal
  var node = made.load(tree)
  node.dictVal["Rotate"] = toPdf(90)
  node.dictVal["CropBox"] = toPdf(@[toPdf(20), toPdf(20), toPdf(80), toPdf(50)])
  made.put(tree, node)
  for i in 0 .. 3:
    let id = made.page(i)
    page = made.load(id)
    page.dictVal["Rotate"] = toPdf(0)
    page.dictVal["CropBox"] = page.dictVal["MediaBox"]
    made.put(id, page)
  let pdf = made.save

  proc paint(pdf: string, index: int): tuple[page: PdfPage, picture: Picture] =
    var r = openPdf(pdf)
    result.page = r.page(r.readPages, index)
    let list = r.drawList(result.page, r.layers, liberationFonts()).list
    let shown = list.shown(r.layers.states)
    let view = PictureView(toPixels: [2.0, 0, 0, -2, 0, 120], width: 200, height: 120)
    var images: PageImages
    images.load(r, list, shown, view)
    result.picture = list.picture(images, shown, view, 1_000_000)

  const Picks = [4, 2, 0, 3, 1, 4]
  let saved = pdf.picked(Picks)
  for i, pick in Picks:
    let before = pdf.paint(pick)
    let after = saved.paint(i)
    doAssert before.picture.rgba.anyIt(it != 0), "nothing painted"
    doAssert before.picture == after.picture, "another picture of page " & $pick
    doAssert before.page.rotation == after.page.rotation
    doAssert before.page.cropBox == after.page.cropBox
  doAssert saved.paint(0).page.rotation == 90 and saved.paint(0).page.cropBox.left == 20

block largeResourcesInPlace:
  # A megabyte in place in the root, for 500 pages: one object, not 500 copies.
  let large = "/Resources<</Font<<>>/Large(" & 'x'.repeat(1_000_000) & ")>>"
  let pdf = plainFile(500).replace("/Resources<</Font<</F 3 0 R>>>>", large)
  var e = editPdf(pdf)
  e.selectPages(toSeq(0 ..< 500))
  doAssert e.save.len < 1_500_000

block sharedLargeValues:
  # A megabyte of /Resources that 2,000 pages refer to under a root that has some too, and
  # one array of annotations for all: each is read once: 0.3 s in all.
  # Judged for each page the resources take 14 s, and the annotations 56 s.
  let names = toSeq(1 .. 40_000).mapIt("/N" & $it & " 3 0 R").join
  let annots = "[" & "3 0 R ".repeat(100_000) & "]"
  let pdf = plainFile(
    2000,
    extra = @[(9001, "<</Font<<" & names & ">>>>"), (9002, annots)],
    page = "/Resources 9001 0 R/Annots 9002 0 R",
  )
  let start = cpuTime()
  var e = editPdf(pdf)
  e.selectPages(toSeq(countdown(1999, 1000)))
  let seconds = cpuTime() - start
  doAssert e.pageCount == 1000
  echo "shared values: ", seconds.formatFloat(ffDecimal, 1), " s"
  doAssert seconds < 5, $seconds & " s"

block manyPages:
  # Each page is asked for and put back. With a walk of the tree for each this takes hours.
  const Count = 5000
  let start = cpuTime()
  var e = editPdf(plainFile(Count))
  for i in 0 ..< Count:
    let id = e.page(i)
    e.put(id, e.load(id))
  e.selectPages(toSeq(countdown(Count - 1, 0)))
  let saved = e.save
  let seconds = cpuTime() - start
  var r = openPdf(saved)
  let pages = r.checkFlat(Count)
  let first = r.load(pages[0].own["Contents"].refVal).streamData
  doAssert first == "BT /F 24 Tf 20 20 Td (Word" & $Count & ") Tj ET"
  echo Count, " pages: ", seconds.formatFloat(ffDecimal, 1), " s"
  doAssert seconds < 60, $seconds & " s"

block fuzzSeeds:
  for seed in editSeeds():
    checkEdit(seed)
