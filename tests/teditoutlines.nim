## The bookmarks of picked pages: those that led to a removed page go, or stay as headings
## for the ones below them, and all others lead where they did.
##
## Before `edit/outlines.nim` every bookmark stayed, and those of removed pages led to a
## page that is not there: chapterAndSections failed first.
##
## Each check was removed alone, and the case named beside it failed:
##   Whether its page is gone: at all, and what stays below it (chapterAndSections); the
##   first place of a page that is listed twice (pickedTwice); the first copy, a number in
##   place of a page, and one that only a copy would fill (pageNumbers); a page that is the
##   catalog too (catalogIsAPage).
##   What is written: nothing without a change, and then the changed ones alone, none for a
##   target of the root (untouched); /Parent, /Prev, and /Count by its sign, for a
##   bookmark with some below it and for a root with an open one (chapterAndSections);
##   neither /Dest nor /A for a heading (chapterAndSections, targetIsGone); the place where
##   it stood, in /Dest or in the action (pageNumbers); a new object for one that is a page
##   or a node, and none for a root without bookmarks (shared).
##   What cannot be followed: its link, /Last and /Count stay (hiddenEnds, tooDeep), for an
##   unreadable filter too (hiddenByAFilter); its number is cut before it is added (tooDeep).
##   Refusals: a catalog in the trailer (catalogInTrailer); too much read, and all changes
##   taken back (takenBack).
## A named place: mutool 1.27 prints `#nameddest=n1` where 1.21 prints `#page=2`;
## `n2` typed for `n1` failed (mutoolNames).

import std/[assertions, importutils, options, os, osproc]
import std/[random, sequtils, sets, strutils, tables, tempfiles, times]
import nimPDFio
import nimPDFio/edit/edit
import ./fuzz/[fdocpages, feditpages]
import ./mutoolplaces

privateAccess(PdfEdit)

const Root = 7 ## The object that `fileWith` gives the root of the outline.

func fileWith(catalog: string, objects: varargs[string]): string =
  ## Pages 0 to 3 are objects 3 to 6. The first of `objects` is number 7. The tree has an empty
  ## `/Resources` that the pages inherit: qpdf 12 repairs a page that has none.
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R" & catalog & ">>",
      "<</Type/Pages/Kids[3 0 R 4 0 R 5 0 R 6 0 R]/Count 4/MediaBox[0 0 9 9]/Resources<<>>>>",
      "<</Type/Page/Parent 2 0 R>>", "<</Type/Page/Parent 2 0 R>>",
      "<</Type/Page/Parent 2 0 R>>", "<</Type/Page/Parent 2 0 R>>",
    ] & @objects
  )

func listed(objects: varargs[string]): string =
  ## A file whose list begins with the first of `objects`, number 8.
  fileWith("/Outlines 7 0 R", @["<</Type/Outlines/First 8 0 R>>"] & @objects)

func item(title: string, entries = ""): string =
  "<</Title(" & title & ")" & entries & ">>"

func to(page: int): string =
  ## An entry that leads to a page.
  "/Dest[" & $(page + 3) & " 0 R/Fit]"

func at(num: int): PdfRef =
  PdfRef(num: int32(num))

proc save(e: var PdfEdit): string =
  result = ""
  for part in e.wholeFile({low(SaveLoss) .. high(SaveLoss)}):
    result.add part

proc outline(pdf: string, limits = PdfLimits()): string =
  ## The titles, each after as many dots as it is levels deep, and the page: a `-` for no
  ## target, a `?` for a page that is not there, and a `*` for all else.
  var r = openPdf(pdf, limits)
  var lines: seq[string] = @[]
  for bookmark in r.bookmarks(r.readPages):
    let target = bookmark.target
    let place =
      if target.kind == tgPage:
        if target.page.isSome:
          $target.page.get
        else:
          "?"
      elif target.kind == tgNone and target.faults == {}:
        "-"
      else:
        "*"
    lines.add ".".repeat(bookmark.level) & bookmark.title & place
  result = lines.join(" ")

proc checkLinks(pdf: string) =
  ## Checks every link and number of an outline against ISO 32000-2, 12.3.3.
  type Level = object
    parent: PdfRef
    dict: PdfDict
    before: PdfRef
    next: PdfObject
    count, shown: int

  var r = openPdf(pdf)
  let start = r.catalog.dict.getOrDefault("Outlines")
  if start.kind != pkNull:
    var isAnyOpen = false
    let root = r.resolve(start).dictVal
    var open =
      @[Level(parent: start.refVal, dict: root, next: root.getOrDefault("First"))]
    while open.len > 0:
      var here = open.pop()
      if here.next.kind == pkRef:
        let id = here.next.refVal
        let dict = r.load(id).dictVal
        let title = $dict.getOrDefault("Title")
        doAssert dict["Parent"] == toPdf(here.parent), title & ": /Parent"
        let prev =
          if here.before.num == 0:
            toPdf()
          else:
            toPdf(here.before)
        doAssert dict.getOrDefault("Prev") == prev, title & ": /Prev"
        here.before = id
        here.next = dict.getOrDefault("Next")
        inc here.count
        inc here.shown
        open.add here
        open.add Level(parent: id, dict: dict, next: dict.getOrDefault("First"))
      else:
        doAssert here.next.kind == pkNull
        let last =
          if here.before.num == 0:
            toPdf()
          else:
            toPdf(here.before)
        doAssert here.dict.getOrDefault("Last") == last, "/Last"
        let count = here.dict.getOrDefault("Count")
        if open.len == 0:
          let expected =
            if isAnyOpen:
              toPdf(here.shown)
            else:
              toPdf()
          doAssert count == expected, "/Count of the root: " & $count
        elif here.count == 0:
          doAssert count.kind == pkNull, "/Count without any below"
        else:
          doAssert abs(count.intVal) == here.shown, "/Count " & $count
          if count.intVal > 0:
            isAnyOpen = true
            open[^1].shown += here.shown

proc picked(
    pdf: string,
    picks: openArray[int],
    expected: string,
    lost = (0, 0),
    limits = PdfLimits(),
): string =
  ## Saves these pages, and checks the outline and what the caller is told. With something
  ## lost the links have to be sound.
  var e = editPdf(pdf, limits)
  let told = e.selectPages(picks)
  doAssert (told.removed, told.leadNowhere) == lost, $told
  result = e.save
  let left = result.outline(limits)
  doAssert left == expected, "left: " & left
  if lost != (0, 0) and limits == PdfLimits():
    result.checkLinks

template refused(kind: typedesc, body: untyped): string =
  var said = ""
  try:
    body
    doAssert false, "not refused"
  except kind as error:
    said = error.msg
  said

func inTrailer(pdf: string): string =
  ## The same file with its catalog in the trailer.
  let start = pdf.find("<</Type/Catalog")
  pdf.replace("/Root 1 0 R", "/Root " & pdf[start ..< pdf.find("\nendobj", start)])

let book = fileWith(
  "/Outlines 7 0 R",
  "<</Type/Outlines/First 8 0 R/Last 11 0 R/Count 4>>",
  item("A", to(0) & "/Parent 7 0 R/First 9 0 R/Last 10 0 R/Count 2/Next 11 0 R"),
  item("B", to(1) & "/Parent 8 0 R/Next 10 0 R"),
  item("C", to(2) & "/Parent 8 0 R/Prev 9 0 R"),
  item("D", to(3) & "/Parent 7 0 R/Prev 8 0 R"),
)

block chapterAndSections:
  doAssert book.outline == "A0 .B1 .C2 D3"
  # The chapter goes and its sections stay, the other way round, and one of each.
  discard book.picked([1, 2, 3], "A- .B0 .C1 D2", (0, 1))
  discard book.picked([3, 0], "A1 D0", (2, 0))
  discard book.picked([2], "A- .C0", (2, 1))
  discard book.picked([1, 0], "A1 .B0", (2, 0))
  # A sheet of a closed chapter, three levels deep.
  let deep = listed(
    item("A", to(0) & "/First 9 0 R/Count -1"),
    item("B", to(1) & "/First 10 0 R/Count 2"),
    item("C", to(2) & "/Next 11 0 R"),
    item("D", to(3)),
  )
  let saved = deep.picked([3], "A- .B- ..D0", (1, 2))
  # A is closed, so nothing below it shows, but B is open in it.
  doAssert "/Count -2" in saved and "/Count 1" in saved

block targetIsGone:
  # Neither the place nor an action that counted for nothing beside it stays.
  let saved = listed(
      item("A", to(0) & "/A<</S/URI/URI(http://a.b)>>/First 9 0 R"), item("B", to(1))
    )
    .picked([1], "A- .B0", (0, 1))
  doAssert "http" notin saved

block nothingLeft:
  # The root stays, empty: a legal outline, which needs no change of the catalog.
  for pdf in [book, listed(item("A", to(0) & "/Count 1")).inTrailer]:
    var e = editPdf(pdf)
    let before = pdf.outline.split(' ').len
    if before == 1:
      doAssert e.selectPages([1]).removed == 1
    else:
      # A copy of page 0 alone would keep A.
      discard e.selectPages([0])
      doAssert e.selectPages([0]) == LostBookmarks()
      e = editPdf(pdf.replace("[3 0 R/Fit]", "[4 0 R/Fit]"))
      doAssert e.selectPages([0]) == LostBookmarks(removed: 4)
    let saved = e.save
    var r = openPdf(saved)
    let root = r.resolve(r.catalog.dict["Outlines"])
    if before > 1:
      doAssert $root == $toPdf(initPdfDict(@{"Type": toPdf(PdfName("Outlines"))}))
      doAssert saved.outline == "" and r.notes.len == 0

block names:
  # By a name in /Dests, a string in a tree with kids, an action, and through references.
  let pdf = fileWith(
    "/Outlines 7 0 R/Dests<</old[4 0 R/Fit]>>/Names<</Dests<</Kids[14 0 R 15 0 R]>>>>",
    "<</First 8 0 R>>",
    item("A", "/Dest/old/Next 9 0 R"),
    item("B", "/Dest(one)/Next 10 0 R"),
    item("C", "/A<</S/GoTo/D(two)>>/Next 11 0 R"),
    item("D", "/A 16 0 R/Next 12 0 R"),
    item("E", "/Dest 13 0 R"),
    "[5 0 R/Fit]",
    "<</Names[(one)[4 0 R/Fit]]>>",
    "<</Names[(two)<</D[5 0 R/Fit]>>]>>",
    "<</S/GoTo/D/old>>",
  )
  doAssert pdf.outline == "A1 B1 C2 D1 E2"
  discard pdf.picked([1], "A0 B0 D0", (2, 0))
  discard pdf.picked([2], "C0 E0", (3, 0))
  discard pdf.picked([0, 3], "", (5, 0))

block pageNumbers:
  # A number is wrong in this file, but viewers take it: it must not become another page.
  let pdf = fileWith(
    "/Outlines 7 0 R/Dests<</x[3/Fit]>>",
    "<</First 8 0 R/Last 13 0 R>>",
    item("A", "/Dest[3/XYZ 1 2.5 null]/Next 9 0 R"),
    item("B", "/Dest/x/Next 10 0 R"),
    item("C", "/A 14 0 R/Next 11 0 R"),
    item("D", "/Dest[0/Fit]/Next 12 0 R"),
    item("E", "/Dest[5/Fit]/Next 13 0 R"),
    item("F", "/Dest[15 0 R/FitR 4 3 2 1]"),
    "<</S/GoTo/D[3/FitH 7]/Next<</S/Named/N/Print>>>>",
    "3",
  )
  doAssert pdf.outline == "A3 B3 C3 D0 E? F3"
  let saved = pdf.picked([1, 3], "A1 B1 C1 E? F1", (1, 0))
  # The action keeps what else it does, and each place its view.
  doAssert "/N/Print" in saved
  var r = openPdf(saved)
  let first = r.resolve(r.catalog.dict["Outlines"]).dictVal["First"].refVal
  let third =
    r.load(r.load(r.load(first).dictVal["Next"].refVal).dictVal["Next"].refVal)
  doAssert "Dest" notin third.dictVal
  doAssert third.dictVal["A"].dictVal["D"].arrayVal[0].kind == pkRef, $third
  for view in ["/XYZ 1 2.5 null", "/FitH 7", "/FitR 2 1 4 3"]:
    doAssert view in saved, view
  # With nothing removed, and with so many copies that there is a page 5.
  discard pdf.picked([3, 2, 1, 0], "A0 B0 C0 D3 E? F0")
  discard pdf.picked([3, 2, 1, 0, 0, 0, 0], "A0 B0 C0 D3 E? F0")
  # A page that is written inside the tree can be named in no other way.
  let inside = listed(item("A", "/Dest[1/Fit]/Next 9 0 R"), item("B", to(0))).replace(
      "3 0 R 4 0 R 5", "3 0 R<</Type/Page>>5"
    )
  discard inside.picked([2, 1], "A1", (1, 0))

block pickedTwice:
  # The first copy counts. A page that the file lists twice is one page.
  discard book.picked([3, 1, 3, 0, 1], "A3 .B1 D0", (1, 0))
  let twice = listed(item("A", to(0) & "/Next 9 0 R"), item("B", to(1))).replace(
      "/Kids[3 0 R 4 0 R 5 0 R", "/Kids[3 0 R 4 0 R 3 0 R"
    )
  discard twice.picked([2], "A0", (1, 0))
  discard twice.picked([3, 2, 0], "A1", (1, 0))
  discard twice.replace("[3 0 R/Fit]", "[2/Fit]").picked([3, 0], "A1", (1, 0))

block twoPlaces:
  # The reader takes B below A alone. The other way to it goes, whether B stays or not.
  let pdf = listed(
    item("A", to(0) & "/First 9 0 R/Next 10 0 R"),
    item("B", to(1)),
    item("C", to(2) & "/First 9 0 R/Count 1"),
  )
  doAssert pdf.outline == "A0 .B1 C2"
  discard pdf.picked([0, 2], "A0 C1", (1, 0))
  discard pdf.picked([0, 1], "A0 .B1", (1, 0))
  discard pdf.picked([1, 2], "A- .B0 C1", (0, 1))

block circles:
  for (last, first) in {
    "/Next 8 0 R": "",
    "/First 8 0 R": "",
    "/First 9 0 R": "",
    "/Next 7 0 R": "",
    "/Parent 9 0 R": "/Parent 8 0 R",
    "/Prev 9 0 R": "/Prev 9 0 R",
  }:
    let pdf = listed(
      item("A", to(0) & first & "/Next 9 0 R"),
      item("B", to(1) & "/Next 10 0 R"),
      item("C", to(2) & last),
    )
    doAssert pdf.outline == "A0 B1 C2"
    discard pdf.picked([1, 2], "B0 C1", (1, 0))
    discard pdf.picked([0, 2], "A0 C1", (1, 0))
    discard pdf.picked([0, 1], "A0 B1", (1, 0))
    discard pdf.picked([3], "", (3, 0))

block wrongCounts:
  # Only the sign counts. `checkLinks` looks at the numbers.
  for (count, isOpen) in {
    "99": true,
    "-99": false,
    "0": false,
    "2.0": true,
    "(x)": false,
    "null": false,
    "9223372036854775807": true,
    "-9223372036854775808": false,
  }:
    let pdf =
      book.replace("/Count 2", "/Count " & count).replace("/Count 4", "/Count -7")
    var r = openPdf(pdf.picked([0, 1, 2], "A0 .B1 .C2", (1, 0)))
    doAssert r.bookmarks(r.readPages)[0].isOpen == isOpen, count

const Others = {
  "/A<</S/URI/URI(http://a.b)>>": "*",
  "/A<</S/GoToR/F(b.pdf)/D[1/Fit]>>": "*",
  "/A<</S/Named/N/NextPage>>": "*",
  "/A<</S/JavaScript/JS(a)>>": "*",
  "/A<</S/Launch/F(b)>>": "*",
  "/A<</S/Thread/D 0>>": "*",
  "/A 42": "*",
  "/Dest[99 0 R/Fit]": "?",
  "/Dest(nowhere)": "*",
  "/Dest 42": "*",
  "/Dest[]": "*",
  "": "-",
}

block othersStay:
  # What leads to no page of this file stays as it is, also below one that goes.
  for (entries, sign) in Others:
    let whole = "/C[1 0 0.5]/F 3/SE 12 0 R/Own(x)" & entries
    let pdf = listed(
      item("A", to(0) & "/First 9 0 R/Next 10 0 R"), item("B", whole), item("C", to(1))
    )
    let saved = pdf.picked([1], "A- .B" & sign & " C0", (0, 1))
    var r = openPdf(saved)
    let kept = r.bookmarks(r.readPages)[1]
    doAssert kept.bold and kept.italic and kept.color.isSome
    if entries.len > 0 and "99" notin entries:
      let value = entries[(if entries[1] == 'A': 2 else: 5) .. ^1]
      doAssert value.strip in saved.replace(" /", "/"), entries

block hiddenEnds:
  # Nobody knows what stands behind an object that is no bookmark or cannot be read, so
  # the way there stays, and so does a chapter that has nothing else below it.
  for wrong in ["42", "<</Title(", "[1]"]:
    let pdf = fileWith(
      "/Outlines 7 0 R",
      "<</First 8 0 R/Last 11 0 R/Count 9>>",
      item("A", to(0) & "/First 10 0 R/Last 12 0 R/Count 5/Next 9 0 R"),
      item("B", to(1) & "/Next 11 0 R"),
      wrong,
      wrong,
      "null",
    )
    var e = editPdf(pdf)
    let lost = e.selectPages([2])
    doAssert lost == LostBookmarks(removed: 1, leadNowhere: 1), $lost
    doAssert e.notes.anyIt(it.what in {nkBookmarkList, nkObjectUnreadable}), $e.notes
    let a = e.load(at(8)).dictVal
    doAssert a["First"] == toPdf(at(10)) and a["Last"] == toPdf(at(12)), $a
    doAssert a["Count"] == toPdf(5) and a["Next"] == toPdf(at(11)), $a
    let root = e.load(at(Root)).dictVal
    doAssert root["Last"] == toPdf(at(11)) and root["Count"] == toPdf(9), $root
  # The same for one that is written in place.
  let inPlace = listed(item("A", to(0) & "/Next 9 0 R"), item("B", to(1) & "/Next 42"))
  var e = editPdf(inPlace)
  doAssert e.selectPages([0]).removed == 1
  doAssert e.load(at(8)).dictVal["Next"] == toPdf(42)
  # A root that is no dictionary stays, with its note.
  e = editPdf(fileWith("/Outlines 7 0 R", "[8 0 R]"))
  doAssert e.selectPages([1]) == LostBookmarks()
  doAssert e.notes.anyIt(it.what == nkBookmarkList)
  doAssert e.load(at(1)).dictVal["Outlines"] == toPdf(at(7))

block hiddenByAFilter:
  # An object stream with a filter that is not read, which only the bookmarks need.
  let start =
    listed(item("A", to(0) & "/Next 9 0 R"), item("B", to(1) & "/Next 20 0 R"))
  var pdf = start[0 ..< start.find("xref\n")]
  let packed = pdf.len
  pdf.add "10 0 obj\n<</Type/ObjStm/N 1/First 5/Length 9/Filter/JBIG2Decode>>stream\n" &
    "20 0 <<>>\nendstream\nendobj\n"
  let table = pdf.len
  var entries = "\0\0\0\0"
  func entry(kind, a, b: int): string =
    $char(kind) & $char(a shr 8) & $char(a and 255) & $char(b)

  for num in 1 .. 9:
    entries.add entry(1, pdf.find("\n" & $num & " 0 obj") + 1, 0)
  entries.add entry(1, packed, 0) & entry(1, table, 0) & entry(2, 10, 0)
  pdf.add "11 0 obj\n<</Type/XRef/W[1 2 1]/Index[0 12 20 1]/Size 21/Root 1 0 R/Length " &
    $entries.len & ">>stream\n" & entries & "\nendstream\nendobj\nstartxref\n" & $table &
    "\n%%EOF\n"
  var r = openPdf(pdf)
  doAssert "JBIG2Decode" in
    refused(
      PdfUnsupportedError,
      block:
        discard r.bookmarks(r.readPages),
    )
  var e = editPdf(pdf)
  doAssert e.selectPages([1]).removed == 1
  doAssert e.load(at(9)).dictVal["Next"] == toPdf(at(20))
  doAssert e.losses(saveWhole) == {lossUnreadable}

block tooDeep:
  # The way below the last level stays, with what its owner says of it.
  let pdf = listed(
    item("A", to(0) & "/First 9 0 R/Count 7"),
    item("B", to(1) & "/First 10 0 R/Last 10 0 R/Count 5/Next 11 0 R"),
    item("C", to(2)),
    item("D", to(3)),
  )
  let limits = PdfLimits(maxDepth: 2)
  var e = editPdf(pdf, limits)
  doAssert e.selectPages([0]) == LostBookmarks(removed: 1, leadNowhere: 1)
  doAssert e.notes == @[PdfNote(what: nkBookmarkDepth, num: 9)], $e.notes
  let b = e.load(at(9)).dictVal
  doAssert b["First"] == toPdf(at(10)) and b["Count"] == toPdf(5)
  # B, and the five that it says are open below it.
  doAssert e.load(at(8)).dictVal["Count"] == toPdf(6)
  doAssert e.save.outline == "A0 .B- ..C?"
  # What two of them say can pass every number.
  let large = "/Count 9223372036854775807"
  e = editPdf(
    pdf.replace("/Count 5", large).replace(to(3), to(3) & "/First 10 0 R" & large),
    limits,
  )
  doAssert e.selectPages([0, 3]).leadNowhere == 1

block shared:
  # The root is the page tree as well, or a bookmark a page: each gets its own object.
  let first = "/Kids[3 0 R 4 0 R 5 0 R 6 0 R]/Count 4"
  let tree = fileWith(
      "/Outlines 2 0 R", item("A", to(0) & "/Next 8 0 R"), item("B", to(1))
    )
    .replace(first, first & "/First 7 0 R")
  doAssert tree.outline == "A0 B1"
  var r = openPdf(tree.picked([1, 2, 3], "B0", (1, 0)))
  doAssert r.readPages.pageCount == 3 and r.notes.len == 0, $r.notes
  discard tree.picked([0, 1, 2, 3], "A0 B1")
  let page = listed(item("A", to(1) & "/Next 3 0 R"), item("C", to(2))).replace(
      "3 0 obj\n<<", "3 0 obj\n<</Title(P)/Next 9 0 R"
    )
  doAssert page.outline == "A1 P- C2"
  # The bookmark is not lost with its page, and the pages stay pages.
  for picks in [@[1, 2], @[0, 1, 2]]:
    let place = $picks.find(1)
    let saved = page.picked(picks, "A" & place & " P- C" & $picks.find(2))
    saved.checkLinks
    var r = openPdf(saved)
    doAssert r.readPages.pageCount == picks.len
  # Without a bookmark it is no matter what the root is.
  var e = editPdf(fileWith("/Outlines 2 0 R"))
  e.selectPages([1])
  doAssert e.load(at(1)).dictVal["Outlines"] == toPdf(at(2))
  # A list of names and one of labels that are the root too keep what they hold.
  let lists = fileWith(
    "/Outlines 7 0 R/PageLabels 7 0 R/Names<</Dests 7 0 R>>",
    "<</First 8 0 R/Nums[0<</S/r>>]/Names[(x)[4 0 R/Fit]]>>",
    item("A", to(0) & "/Next 9 0 R"),
    item("B", "/Dest(x)"),
  )
  r = openPdf(lists.picked([2, 1], "B1", (1, 0)))
  doAssert r.pageLabels(r.readPages).texts == @["iii", "ii"]
  # An action that two bookmarks share, and a place.
  let both = listed(
    item("A", "/A 10 0 R/First 9 0 R/Next 11 0 R"),
    item("B", to(1)),
    "<</S/GoTo/D[0/Fit]>>",
    item("C", "/A 10 0 R"),
  )
  discard both.picked([1], "A- .B0", (1, 1))
  discard both.picked([1, 0], "A1 .B0 C1")

block catalogIsAPage:
  # The catalog stays what it is, and the picked page becomes another object.
  let pdf = listed(item("A", "/Dest[1 0 R/Fit]/Next 9 0 R"), item("B", to(1)))
    .replace("/Kids[3 0 R", "/Kids[1 0 R")
    .replace("<</Type/Catalog", "<</Type/Page")
  doAssert pdf.outline == "A0 B1"
  discard pdf.picked([2, 0], "A1", (1, 0))

block inPlace:
  # The outline is written in the catalog, and the bookmarks in one another.
  let nested =
    "/Outlines<</First<</Title(A)" & to(0) & "/First<</Title(B)" & to(1) &
    "/Next<</Title(C)" & to(2) & ">>>>/Next<</Title(D)" & to(3) & ">>>>>>"
  let pdf = fileWith(nested)
  doAssert pdf.outline == "A0 .B1 .C2 D3"
  discard pdf.picked([0, 2, 3], "A0 .C1 D2", (1, 0))
  discard pdf.picked([1], "A- .B0", (2, 1))
  discard pdf.picked([3, 2, 1, 0], "A3 .B2 .C1 D0")

block catalogInTrailer:
  discard book.inTrailer.picked([1, 2, 3], "A- .B0 .C1 D2", (0, 1))
  let pdf = fileWith("/Outlines<</First 7 0 R>>", item("A", to(0))).inTrailer
  # Nothing has to change.
  discard pdf.picked([0, 1], "A0")
  var e = editPdf(pdf)
  doAssert "bookmarks for a catalog that is written in the trailer" in
    refused(PdfUnsupportedError, e.selectPages([1]))
  doAssert e.changed.len == 0 and e.pageCount == 4

block takenBack:
  # The bookmarks read too much, before any change.
  var e = editPdf(book, PdfLimits(maxTargetBytes: 500))
  doAssert "maxTargetBytes" in refused(PdfLimitError, e.selectPages([1]))
  doAssert e.changed.len == 0 and e.pageCount == 4
  # A name that takes much, so that the target passes the limit and not the walk.
  # There is no room for the bookmarks when the pages are changed already: two for the
  # root and A, and none for B. The inherited /Resources, copied into the pages, is one
  # object of its own.
  let pdf = fileWith(
    "/Outlines<</First<</Title(A)" & to(0) & "/First<</Title(B)" & to(1) &
      "/Next<</Title(C)" & to(2) & ">>>>>>>>"
  )
  for room in 6 .. 9:
    e = editPdf(pdf, PdfLimits(maxObjects: room))
    doAssert "maxObjects" in refused(PdfLimitError, e.selectPages([0, 1]))
    doAssert e.changed.len == 0 and e.pageCount == 4
    doAssert e.save.outline == pdf.outline
  e = editPdf(pdf, PdfLimits(maxObjects: 10))
  doAssert e.selectPages([0, 1]).removed == 1

block secondPick:
  # The outline and the pages as they stand, and what a program has put.
  var e = editPdf(book)
  doAssert e.selectPages([3, 2, 1]) == LostBookmarks(leadNowhere: 1)
  doAssert e.selectPages([2, 0]) == LostBookmarks(removed: 1)
  doAssert e.save.outline == "A- .B0 D1"
  # A led nowhere before this call, so it stays, like any heading.
  doAssert e.selectPages([1]) == LostBookmarks(removed: 1)
  doAssert e.save.outline == "A- D0"
  e = editPdf(book)
  var changed = e.load(at(11))
  changed.dictVal["Dest"] = toPdf(@[toPdf(at(3)), toPdf(PdfName("Fit"))])
  e.put(at(11), changed)
  doAssert e.selectPages([0]).removed == 2
  doAssert e.save.outline == "A0 D0"

block untouched:
  # A pick that removes no page with a bookmark writes the pages alone, however odd the
  # outline is.
  # A target of the root counts for nothing, and the number of no page stays one.
  let odd = book
    .replace("/Count 2", "/Count 7")
    .replace("/Dest[6 0 R/Fit]", "/Dest[9/Fit]")
    .replace("/Type/Outlines", "/Type/Outlines" & to(3))
  var e = editPdf(odd)
  doAssert e.selectPages([2, 0, 1]) == LostBookmarks()
  for num in Root .. 11:
    doAssert at(num) notin e.changed, $num
  # Of a sound outline only the neighbours of a bookmark that goes are written.
  e = editPdf(book)
  doAssert e.selectPages([0, 1, 2]).removed == 1
  doAssert at(9) notin e.changed and at(8) in e.changed

block many:
  # 100,000 beside each other, of which every other goes, and 10,000 in one another.
  const Flat = 100_000
  const Deep = 10_000
  var flat, deep: seq[string] = @[]
  for i in 0 ..< Flat:
    let next =
      if i < Flat - 1:
        "/Next " & $(i + 9) & " 0 R"
      else:
        ""
    flat.add item("x", to(i mod 2) & next)
  for i in 0 ..< Deep:
    let first =
      if i < Deep - 1:
        "/First " & $(i + 9) & " 0 R/Count 1"
      else:
        ""
    deep.add item("x", to(i mod 2) & first)
  for (what, pdf, limits, lost) in [
    ("flat", listed(flat), PdfLimits(), LostBookmarks(removed: Flat div 2)),
    (
      "deep",
      listed(deep),
      PdfLimits(maxDepth: Deep),
      LostBookmarks(removed: 1, leadNowhere: Deep div 2 - 1),
    ),
    ("too deep", listed(deep), PdfLimits(), LostBookmarks(leadNowhere: 32)),
  ]:
    var e = editPdf(pdf, limits)
    let start = cpuTime()
    let told = e.selectPages([0])
    let seconds = cpuTime() - start
    doAssert told == lost, $told
    let saved = e.save
    var r = openPdf(saved, limits)
    doAssert r.bookmarks(r.readPages).len ==
      (if what == "flat": Flat div 2 elif what == "deep": Deep - 1 else: 64)
    if what != "too deep":
      saved.checkLinks
    echo what, ": picked in ", seconds.formatFloat(ffDecimal, 2), " s"
    doAssert seconds < 20, $seconds & " s"

# Random outlines, against the model in tests/fuzz/feditpages.nim and outside programs.

proc randomFile(rand: var Rand): string =
  ## A sound outline of up to 14 bookmarks, but for the numbers of pages, with all kinds
  ## of targets.
  let count = 1 + rand.rand(13)
  var kids = newSeq[seq[int]](count + 1)
  for i in 1 .. count:
    kids[rand.rand(max(0, i - 4) .. i - 1)].add i
  var parents = newSeq[int](count + 1)
  var shown = newSeq[int](count + 1)
  var isOpen = newSeqWith(count + 1, rand.rand(1) == 0)
  for i in countdown(count, 0):
    for kid in kids[i]:
      parents[kid] = i
      shown[i] += 1 + (if isOpen[kid]: shown[kid] else: 0)

  func named(i: int): string =
    $(i + Root) & " 0 R"

  func around(i: int): string =
    result = ""
    if kids[i].len > 0:
      let count =
        if isOpen[i] or i == 0:
          shown[i]
        else:
          -shown[i]
      result.add "/First " & named(kids[i][0]) & "/Last " & named(kids[i][^1]) &
        "/Count " & $count

  # One kind of list for a file, as mutool looks for a string in the tree only when there
  # is no /Dests.
  let isOld = rand.rand(1) == 0
  var objects = @["<</Type/Outlines" & around(0) & ">>"]
  for i in 1 .. count:
    let page = rand.rand(3)
    let place = "[" & $(page + 3) & " 0 R/XYZ 1 " & $i & " 0]"
    let name =
      if isOld:
        "/n" & $page
      else:
        "(n" & $page & ")"
    let target = rand.sample(
      [
        "/Dest" & place,
        "/Dest" & place,
        "/A<</S/GoTo/D" & place & ">>",
        "/Dest" & name,
        "/Dest" & name,
        "/A<</S/GoTo/D" & name & ">>",
        "/Dest[" & $page & "/FitH 5]",
        "/A<</S/URI/URI(http://a.b/)>>",
        "",
      ]
    )
    let beside = kids[parents[i]]
    let at = beside.find(i)
    var entries = around(i) & "/Parent " & named(parents[i]) & target
    if at > 0:
      entries.add "/Prev " & named(beside[at - 1])
    if at < beside.high:
      entries.add "/Next " & named(beside[at + 1])
    if rand.rand(3) == 0:
      entries.add "/F " & $rand.rand(1 .. 3) & "/C[0 0.5 1]"
    objects.add item("t" & $i, entries)
  var places = ""
  for page in 0 .. 3:
    let name =
      if isOld:
        "/n" & $page
      else:
        "(n" & $page & ")"
    places.add name & "[" & $(page + 3) & " 0 R/Fit]"
  let lists =
    if isOld:
      "/Dests<<" & places & ">>"
    else:
      "/Names<</Dests<</Names[" & places & "]>>>>"
  result = fileWith("/Outlines 7 0 R" & lists, objects)

func mutoolLines(list: seq[Bookmark]): seq[string] =
  ## As tests/tdocbookmarks.nim tells it, without the place.
  result = @[]
  for i, bookmark in list:
    let sign =
      if i == list.high or list[i + 1].level <= bookmark.level:
        "|"
      elif bookmark.isOpen:
        "-"
      else:
        "+"
    let where =
      case bookmark.target.kind
      of tgPage:
        "#page=" & $(bookmark.target.page.get + 1)
      of tgWeb:
        bookmark.target.address
      else:
        "(null)"
    result.add sign & "\t".repeat(bookmark.level + 1) & '"' & bookmark.title & "\"\t" &
      where

proc hasTool(name: string): bool =
  result = findExe(name).len > 0
  if not result:
    doAssert not (defined(linux) and existsEnv("CI")), name & " is absent on Linux CI"
    echo "Skipping ", name, " (absent)"

proc output(tool: string, args: varargs[string]): string =
  let (text, status) = execCmdEx(quoteShellCommand(@[tool] & @args))
  doAssert status == 0, tool & ": " & text
  result = text

block mutoolNames:
  # Typed-in lines of mutool 1.21 and 1.27: the newer one prints the name of a named place.
  var r = openPdf(
    fileWith("/Names<</Dests<</Names[(n1)[4 0 R/Fit](n2)[5 0 R/Fit]]>>>>", "<<>>")
  )
  let pages = r.readPages
  var names = PdfNames()
  for line in ["|\t\"t1\"\t#page=2&view=Fit", "|\t\"t1\"\t#nameddest=n1"]:
    let read = mutoolPlace(line, r, pages, names)
    doAssert read == "|\t\"t1\"\t#page=2", read

block randomOutlines:
  var rand = initRand(31)
  let hasQpdf = hasTool("qpdf")
  let hasMutool = hasTool("mutool")
  let hasPdfinfo = hasTool("pdfinfo")
  let folder = createTempDir("outlines", "")
  defer:
    removeDir(folder)
  let path = folder / "saved.pdf"
  var all = LostBookmarks()
  for round in 1 .. 300:
    let pdf = rand.randomFile
    let picks = newSeqWith(1 + rand.rand(4), rand.rand(3))
    var r = openPdf(pdf)
    let pages = r.readPages
    let before = r.bookmarks(pages)
    doAssert r.notes.len == 0, $r.notes
    let expected = before.leftOf(pages, picks)
    var e = editPdf(pdf)
    let lost = e.selectPages(picks)
    doAssert lost == expected.lost, $round & " " & $lost
    all.removed += lost.removed
    all.leadNowhere += lost.leadNowhere
    let saved = e.save
    r = openPdf(saved)
    let after = r.bookmarks(r.readPages)
    doAssert r.notes.len == 0, $r.notes
    doAssert after.told == expected.list.told, $round & " " & $after.told
    if lost != LostBookmarks():
      saved.checkLinks
    writeFile(path, saved)
    if hasQpdf:
      let checked = output("qpdf", "--check", path)
      doAssert "WARNING" notin checked, checked
    if hasMutool:
      # It warns of every heading and web address, also in the old file.
      let shown = output("mutool", "show", path, "outline").splitLines
      var names = PdfNames()
      let pages = r.readPages
      var lines: seq[string] = @[]
      for line in shown:
        if line.len > 0 and not line.startsWith("warning: unknown link uri") and
            not line.startsWith("warning: ... repeated"):
          lines.add mutoolPlace(line, r, pages, names)
      doAssert lines == after.mutoolLines, $round & " " & lines.join("\n")
    if hasPdfinfo:
      let told = output("pdfinfo", path)
      doAssert "rror" notin told and "arning" notin told, told
  echo "300 outlines: ",
    all.removed, " bookmarks removed, ", all.leadNowhere, " lead nowhere"
  doAssert all.removed > 300 and all.leadNowhere > 50
