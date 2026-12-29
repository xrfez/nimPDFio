## Pages of a file picked, put in another order, left out and turned, then saved as a new
## file.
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
##   What stays: only the pages become null, so what the rest of the file leads to is
##   written and no loss is named, and what nothing else leads to is not (whatStays). An
##   absent /Annots is no page (picked).
##   Refusals: no pick, an index below 0 or past the end (refusals). What a refused pick
##   had changed taken back (refusals); the catalog that the reader finds when a change
##   makes no catalog of what /Root names (rootLeadsElsewhere, damagedFiles).
##   `turnPages`: no pick and a page that is not there (turnRefused); a page named twice
##   turned once (turnedByName); what the page shows, from itself and from above, and the
##   note on a value of no use (turnedByName, turnedFromWhatIsShown); an object of its own
##   for a page in the tree and for one listed again (turnedWithoutObject); the changes
##   taken back (turnRefused); each shared object judged once (turnedSharedRotation).
##   The undo of a `put` (putTakenBack).

import
  std/[
    assertions, importutils, math, os, osproc, random, sequtils, sets, strutils, tables,
    tempfiles, times,
  ]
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
  # The third new object has no room. The two before it are taken back with their numbers,
  # so a pick that has room is not refused afterwards.
  e = editPdf(plainFile(2), PdfLimits(maxObjects: 115))
  discard refused(PdfLimitError, e.selectPages([1, 1, 1, 1]))
  doAssert e.changed.len == 0 and e.pageCount == 2
  e.selectPages([1, 1, 0])
  doAssert e.save.words == "Word2 Word2 Word1"

proc given(e: var PdfEdit): string =
  ## The number of pages and the saved file, or what is raised in the place of each.
  try:
    result = $e.pageCount & " pages\n"
  except PdfError as error:
    result = error.msg & "\n"
  try:
    result.add e.save({low(SaveLoss) .. high(SaveLoss)})
  except PdfError as error:
    result.add error.msg

proc pickRefused(e: var PdfEdit, picks: openArray[int]): bool =
  ## Picks pages. Tells whether that was refused, which has to leave the edit as it was.
  let before = e.given
  let changes = e.changed
  result = false
  try:
    e.selectPages(picks)
  except PdfError as error:
    result = true
    doAssert e.changed == changes, "other changes after: " & error.msg
    doAssert e.given == before, "another file after: " & error.msg

block rootLeadsElsewhere:
  # /Root names a page, or the root of the tree, and the reader finds the catalog by its
  # /Type. It stays the catalog when a pick puts a page or the new tree where /Root leads.
  # `picked` cannot compare here: the walk of this file trusts /Root.
  for root in ["12 0 R", "2 0 R"]:
    let pdf = plainFile(3).replace("/Root 1 0 R", "/Root " & root)
    for (picks, words) in [
      (@[0], "Word1"), (@[2, 1], "Word3 Word2"), (@[1, 0, 0], "Word2 Word1 Word1")
    ]:
      var e = editPdf(pdf)
      e.selectPages(picks)
      doAssert e.pageCount == picks.len
      let saved = e.save
      doAssert saved.words == words, saved.words
      var r = openPdf(saved)
      doAssert r.catalog.dict["Type"] == toPdf(PdfName("Catalog"))
      doAssert r.notes.allIt(it.what != nkRootWrong),
        "/Root of the new file is wrong too"

block damagedFiles:
  # 2,000 files with one to three faults each, and a pick of each one that opens.
  let sound = [fileOf(Nested), plainFile(3, "/MediaBox[0 0 200 60]")]
  var rng = initRand(120)
  var refusedPicks = 0
  var kept = 0
  for i in 0 ..< 2000:
    var pdf = sound[i mod sound.len]
    for fault in 0 .. rng.rand(2):
      let at = rng.rand(pdf.high)
      if rng.rand(3) == 0:
        # /Root leads to another object.
        pdf = pdf.replace("/Root 1 0 R", "/Root " & $rng.rand(1 .. 22) & " 0 R")
      elif pdf[at] in Digits:
        # A reference, a count or a place in the file becomes another.
        pdf[at] = rng.sample("0123456789")
      else:
        pdf[at] = rng.sample("/<>[]() R")
    try:
      var e = editPdf(pdf)
      var picks: seq[int] = @[]
      for pick in 0 .. rng.rand(2):
        picks.add rng.rand(max(e.pageCount, 1) - 1)
      if e.pickRefused(picks):
        inc refusedPicks
      else:
        inc kept
    except PdfError:
      discard "a file that does not open, or has no catalog"
  echo refusedPicks, " picks of damaged files refused, ", kept, " kept"
  doAssert refusedPicks >= 20 and kept >= 500, "the faults no longer reach the picking"

const Form = "/AcroForm<</Fields[30 0 R]>>"

func widget(more = ""): string =
  "<</Type/Annot/Subtype/Widget/FT/Tx/T(name)/V(Secret)/Rect[0 0 9 9]" & more & ">>"

block whatStays:
  # `selectPages` removes pages and nothing else. Whatever the rest of the file still leads
  # to is written, and no loss is named for it.
  proc staysUntold(pdf: string, stays = true) =
    let saved = pdf.picked([0])
    doAssert ("Secret" in saved) == stays, saved

  # A form field whose box was on page 2: in /Fields, and tied by /Parent alone.
  plainFile(2, Form, @[(30, widget("/P 12 0 R"))], "/Annots[3$i 0 R]")
    .replace("31 0 R", "null  ")
    .replace("32 0 R", "30 0 R").staysUntold
  plainFile(
    2,
    Form,
    @[(30, "<</FT/Tx/T(name)/V(Secret)>>"), (32, "<</Subtype/Widget/Parent 30 0 R>>")],
    "/Annots[3$i 0 R]",
  )
    .replace("/Annots[31 0 R]", "").staysUntold
  # An element of the structure tree and a bead of an article thread on page 2.
  let tree: seq[Body] = @[
    (30, "<</Type/StructTreeRoot/K 31 0 R>>"),
    (31, "<</S/P/P 30 0 R/Pg 12 0 R/K 0/ActualText(Secret)>>"),
  ]
  plainFile(2, "/StructTreeRoot 30 0 R", tree).staysUntold
  let beads: seq[Body] = @[
    (30, "<</F 31 0 R/I<</Title(Secret)>>>>"),
    (31, "<</T 30 0 R/N 31 0 R/V 31 0 R/P 12 0 R/R[0 0 9 9]>>"),
  ]
  plainFile(2, "/Threads[30 0 R]", beads).staysUntold
  # A form that page 2 alone drew, from the resources that both pages have.
  let drawn = streamOf("BT (Secret) Tj ET", "/Type/XObject/Subtype/Form/BBox[0 0 9 9]")
  plainFile(2, extra = @[(30, drawn)])
    .replace("/Font<</F 3 0 R>>", "/Font<</F 3 0 R>>/XObject<</X 30 0 R>>").staysUntold
  # The content of page 2, which the catalog names too.
  doAssert "Word2" in plainFile(2, "/Extra 112 0 R").picked([0])
  # What nothing else leads to goes with its page: its content and its annotations.
  doAssert "Word2" notin plainFile(2).picked([0])
  plainFile(2, "", @[(30, widget())], "/Annots[3$i 0 R]")
    .replace("31 0 R", "null  ")
    .replace("32 0 R", "30 0 R")
    .staysUntold(stays = false)
  # Once the program takes the reference away, the value is not written.
  var e = editPdf(
    plainFile(2, Form, @[(30, widget())], "/Annots[3$i 0 R]")
      .replace("31 0 R", "null  ")
      .replace("32 0 R", "30 0 R")
  )
  e.selectPages([0])
  var catalog = e.load(at(1))
  catalog.dictVal.del("AcroForm")
  e.put(at(1), catalog)
  doAssert e.losses(saveWhole) == {} and "Secret" notin e.save

block deadPointers:
  # All that leads to a removed page stays, with null in the place of the page.
  # `comparePages` checks pages alone, so the catalog is compared here, but for the labels
  # of the pages: tests/teditlabels.nim.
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
  for key in ["Pages", "PageLabels"]:
    old.del(key)
    new.del(key)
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

proc turns(pdf: string): seq[int] =
  ## How each page stands, by the reader.
  var r = openPdf(pdf)
  let pages = r.readPages
  result = @[]
  for i in 0 ..< pages.pageCount:
    result.add r.page(pages, i).rotation

proc turned(pdf: string, picks: openArray[int], by = turnRight): string =
  var e = editPdf(pdf)
  e.turnPages(picks, by)
  result = e.save

block turnedByName:
  # `Nested` shows One@180 Two Three@90 One@90: from a node, its own 0, and the root twice.
  let pdf = fileOf(Nested)
  for (by, words) in [
    (turnRight, "One@270 Two Three@90 One@90"),
    (turnOver, "One Two Three@90 One@90"),
    (turnLeft, "One@90 Two Three@90 One@90"),
  ]:
    var e = editPdf(pdf)
    e.turnPages([0], by)
    doAssert toSeq(e.changes.keys) == @[at(5)], "more than the page was changed"
    doAssert e.save.words == words, e.save.words
  doAssert pdf.turned([1, 1, 2, 1]).words == "One@180 Two@90 Three@180 One@90"
  # Four turns, and all of them at once.
  var e = editPdf(pdf)
  for turn in 1 .. 4:
    e.turnPages([0, 1, 2, 3], turnRight)
  doAssert e.save.words == pdf.words
  # After a pick the numbers are those of the new order.
  e = editPdf(pdf)
  e.selectPages([3, 0])
  e.turnPages([1], turnLeft)
  doAssert e.save.words == "One@90 One@90", e.save.words

block turnedFromWhatIsShown:
  # What the reader makes of each value, and the turn on top of it.
  for (node, page, shown) in [
    ("", "/Rotate 450", 90),
    ("", "/Rotate -90", 270),
    ("", "/Rotate 90.0", 90),
    ("", "/Rotate 45", 0),
    ("/Rotate 180", "/Rotate 45", 180),
    ("/Rotate 45", "", 0),
    ("/Rotate -270", "", 90),
    ("/Rotate 500 0 R", "", 270),
  ]:
    let pdf = plainFile(1, extra = @[(500, "270")], page = page).replace(
        "/MediaBox", node & "/MediaBox"
      )
    doAssert pdf.turns == @[shown], node & page & " " & $pdf.turns
    var e = editPdf(pdf)
    e.turnPages([0], turnRight)
    doAssert e.save.turns == @[(shown + 90) mod 360], node & page
    let wrong = "45" in node or "45 " in page or page.endsWith("45")
    doAssert e.notes.anyIt(it.what == nkRotateWrong) == wrong, node & page & $e.notes
  # A node in the middle that cannot be used leaves the one above in force.
  let middle = fileOf(Nested).replace("/Rotate 180", "/Rotate 135")
  doAssert middle.turned([0]).turns[0] == 180
  # One object that two pages refer to stays as it is.
  let shared = plainFile(2, extra = @[(500, "90")], page = "/Rotate 500 0 R")
  var e = editPdf(shared)
  e.turnPages([0], turnRight)
  doAssert toSeq(e.changes.keys) == @[at(11)]
  doAssert e.save.words == "Word1@180 Word2@90"

block turnedWithoutObject:
  # A page written inside the tree.
  let inPlace = plainFile(2).replace(
      "/Kids[11 0 R 12 0 R]", "/Kids[<</Type/Page/Contents 111 0 R>> 12 0 R]"
    )
  doAssert inPlace.words == "Word1 Word2"
  doAssert inPlace.turned([0]).words == "Word1@90 Word2"
  # A page listed twice is two pages, as `selectPages` has it.
  let twice =
    plainFile(2).replace("/Kids[11 0 R 12 0 R]", "/Kids[11 0 R 12 0 R 11 0 R]")
  doAssert twice.turned([0]).words == "Word1@90 Word2 Word1"
  doAssert twice.turned([2]).words == "Word1 Word2 Word1@90"
  doAssert twice.turned([0, 2]).words == "Word1@90 Word2 Word1@90"
  # Listed under two nodes, so that each place shows it turned in another way.
  let apart = fileOf(
    [
      (1, "<</Type/Catalog/Pages 2 0 R>>"),
      (2, "<</Type/Pages/Count 2/Kids[3 0 R 4 0 R]/MediaBox[0 0 200 60]>>"),
      (3, "<</Type/Pages/Parent 2 0 R/Count 1/Kids[5 0 R]/Rotate 90>>"),
      (4, "<</Type/Pages/Parent 2 0 R/Count 1/Kids[5 0 R]/Rotate 180>>"),
      (5, "<</Type/Page/Contents 6 0 R>>"),
      (6, shows("Both")),
    ]
  )
  doAssert apart.turned([1]).words == "Both@90 Both@270"

block turnRefused:
  var e = editPdf(plainFile(2))
  doAssert refused(PdfValueError, e.turnPages([], turnRight)) == "no PDF page picked"
  for pick in [-1, 2]:
    let said = "no page " & $pick & " (from 0) among 2 PDF pages"
    doAssert refused(PdfValueError, e.turnPages([0, pick], turnRight)) == said
  doAssert e.changed.len == 0
  # Room for one copy and not for the next: the one that was made does not stay.
  let thrice =
    plainFile(3).replace("/Kids[11 0 R 12 0 R 13 0 R]", "/Kids[11 0 R 11 0 R 11 0 R]")
  e = editPdf(thrice, PdfLimits(maxObjects: 115))
  discard refused(PdfLimitError, e.turnPages([0], turnRight))
  doAssert e.changed.len == 0, $e.changed
  doAssert e.pageCount == 3 and e.save.words == "Word1 Word1 Word1"

block putTakenBack:
  # An object put twice, one added and then put: all as before after `endUndo`.
  var e = editPdf(plainFile(2))
  e.put(at(11), toPdf(1))
  let before = e.changes
  e.startUndo
  e.put(at(11), toPdf(2))
  e.put(at(12), toPdf(3))
  e.put(at(12), toPdf(4))
  e.put(e.add(toPdf(5)), toPdf(6))
  e.endUndo(takeBack = true)
  doAssert e.changes == before, $e.changes
  doAssert e.pageCount == 1

proc output(tool: string, args: varargs[string]): string =
  let (text, status) = execCmdEx(quoteShellCommand(@[tool] & @args))
  doAssert status == 0, tool & ": " & text
  result = text

proc present(tool: string): bool =
  result = findExe(tool).len > 0
  if not result:
    doAssert not (defined(linux) and existsEnv("CI")), tool & " is absent on Linux CI"
    echo "Skipping ", tool, " (absent)"

proc randomTree(rng: var Rand): tuple[pdf: string, count: int] =
  ## Nodes and pages with and without a `/Rotate`, some behind a reference, some pages
  ## written inside the tree and some listed again. Every node has an empty `/Resources`
  ## that its pages inherit: qpdf 12 repairs a page that has none, its own or above it.
  const Values = ["0", "90", "180", "270", "450", "-90", "500 0 R"]
  var bodies: seq[Body] = @[(1, "<</Type/Catalog/Pages 2 0 R>>"), (500, "270")]
  var next = 3
  var count = 0
  var listed: seq[string] = @[]

  proc turn(rng: var Rand): string =
    if rng.rand(2) == 0:
      "/Rotate " & rng.sample(Values)
    else:
      ""

  proc node(rng: var Rand, num, depth: int, parent: string) =
    var kids = ""
    let before = count
    for i in 0 .. rng.rand(3):
      let kind = rng.rand(9)
      if kind < 3 and depth < 4:
        let child = next
        inc next
        rng.node(child, depth + 1, "/Parent " & $num & " 0 R")
        kids.add $child & " 0 R "
      elif kind == 3 and listed.len > 0:
        kids.add rng.sample(listed)
        inc count
      else:
        let own = rng.turn
        let page = "<</Type/Page/Parent " & $num & " 0 R" & own & ">>"
        inc count
        if kind == 4:
          kids.add page
        else:
          bodies.add (next, page)
          kids.add $next & " 0 R "
          # One with a `/Rotate` of its own stands the same wherever it is listed again,
          # also for MuPDF's script, which goes up by `/Parent`.
          if own.len > 0:
            listed.add $next & " 0 R "
          inc next
    bodies.add (
      num,
      "<</Type/Pages/MediaBox[0 0 200 60]/Resources<<>>" & parent & rng.turn & "/Count " &
        $(count - before) & "/Kids[" & kids & "]>>",
    )

  rng.node(2, 0, "")
  result = (fileOf(bodies), count)

proc oddlyListed(pdf: string): bool =
  ## Checks for a page that stands inside the tree, or that is listed twice.
  var r = openPdf(pdf)
  let pages = r.readPages
  let ids = toSeq(0 ..< pages.pageCount).mapIt(r.page(pages, it).id)
  result = ids.anyIt(it.num == 0) or ids.toHashSet.len < ids.len

block turnedRandomTrees:
  var rng = initRand(58)
  let folder = createTempDir("turned", "")
  defer:
    removeDir(folder)
  let
    path = folder / "saved.pdf"
    script = folder / "rotate.js"
  writeFile(
    script,
    """var d = new PDFDocument(scriptArgs[0]);
for (var i = 0; i < d.countPages(); i++) {
  var p = d.findPage(i);
  while (p && p.get("Rotate") == null) p = p.get("Parent");
  print(p ? p.get("Rotate").resolve().valueOf() : 0);
}""",
  )
  let
    hasQpdf = present("qpdf")
    hasInfo = present("pdfinfo")
    hasMutool = present("mutool")
  var judged = 0
  for tree in 1 .. 300:
    let (pdf, count) = rng.randomTree
    var picks: seq[int] = @[]
    for i in 0 .. rng.rand(3):
      picks.add rng.rand(count - 1)
    let by = rng.sample([turnRight, turnOver, turnLeft])
    var expected = pdf.turns
    for pick in picks.toHashSet:
      expected[pick] = (expected[pick] + ord(by)) mod 360
    let saved = pdf.turned(picks, by)
    doAssert saved.turns == expected, $tree & " " & pdf
    # A page that was not named stays inside the tree, or listed twice, as the file had
    # it. Poppler does not count the first and qpdf warns of both: those files are
    # compared by nimPDFio alone.
    if saved.oddlyListed:
      continue
    inc judged
    writeFile(path, saved)
    if hasQpdf:
      let said = output("qpdf", "--check", path)
      doAssert "WARNING" notin said, said
    if hasInfo:
      let said = output("pdfinfo", "-f", "1", "-l", $count, path)
      let shown = said.splitLines
        .filterIt(it.startsWith("Page ") and " rot:" in it)
        .mapIt(it.splitWhitespace[^1].parseInt)
      doAssert shown == expected, $tree & " pdfinfo " & $shown & " " & pdf
    if hasMutool:
      # MuPDF gives the number as it is written.
      let shown = output("mutool", "run", script, path).splitWhitespace.mapIt(
          floorMod(it.parseInt, 360)
        )
      doAssert shown == expected, $tree & " mutool " & $shown & " " & pdf
  echo judged, " of 300 random trees judged outside"
  doAssert judged >= 150

block turnedSharedRotation:
  # A `/Rotate` that is an array of 100,000 entries, one object for 2,000 pages: judged
  # once. Judged for each page this takes a minute.
  let large = "[" & "3 0 R ".repeat(100_000) & "]"
  let pdf = plainFile(2000, extra = @[(9001, large)], page = "/Rotate 9001 0 R")
  let start = cpuTime()
  var e = editPdf(pdf)
  e.turnPages(toSeq(0 ..< 2000), turnRight)
  let seconds = cpuTime() - start
  echo "shared rotation: ", seconds.formatFloat(ffDecimal, 1), " s"
  doAssert seconds < 5, $seconds & " s"

block turnedManyPages:
  # One page of 100,000, then all of them.
  const Count = 100_000
  let pdf = plainFile(Count)
  var start = cpuTime()
  var e = editPdf(pdf)
  e.turnPages([Count - 1], turnRight)
  let one = cpuTime() - start
  start = cpuTime()
  e.turnPages(toSeq(0 ..< Count), turnRight)
  let all = cpuTime() - start
  doAssert e.changed.len == Count
  echo Count,
    " pages: one turned in ",
    one.formatFloat(ffDecimal, 2),
    " s, all in ",
    all.formatFloat(ffDecimal, 2),
    " s"
  doAssert one + all < 60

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
