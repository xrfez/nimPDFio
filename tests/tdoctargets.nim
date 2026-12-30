## Before the modules existed, importing them failed. Each line is one guard removed
## alone, and the case that failed first.
##
## removed maxTargetBytes (nametree.nim:25): namesLimited
## removed limit counts as null for `peek` (reader.nim:574): objectsUnreadable
## removed object met by its reference (nametree.nim:65): treeInCircles
## removed object met through another reference (nametree.nim:72): treeInCircles
## removed kind of a part (nametree.nim:74): treePartsWrong
## removed note on half a pair (nametree.nim:99): treePartsWrong
## removed first of two names (nametree.nim:133): nameTwice
## removed first scheme letter (targets.nim:101): webAddresses
## removed characters of a scheme (targets.nim:102): webAddresses
## removed base with a scheme (targets.nim:407): webAddresses
## removed base is a string (targets.nim:179): webAddresses
## removed base bytes counted (targets.nim:411): longBaseJoinedOften
## removed base counted for the target that reads it (targets.nim:210): baseCountedOnce
## removed tree read once (targets.nim:195): manyNames
## removed /Names is a dictionary (targets.nim:174): treePartsWrong
## removed /Dests is a dictionary (targets.nim:193): treePartsWrong
## removed own number of a wrong list (targets.nim:160): treePartsWrong
## removed number of the tree's holder (targets.nim:173): treePartsWrong
## removed string in /Dests (targets.nim:217): namesInEitherList
## removed name in /Names (targets.nim:213): namesInEitherList
## removed named place counted (targets.nim:221): namesLimited
## removed zoom above 0 (targets.nim:285): numbersAsTheyAre
## removed note on a zoom below 0 (targets.nim:287): numbersAsTheyAre
## removed number of another kind (targets.nim:250): numbersAsTheyAre
## removed unknown view noted (targets.nim:276): viewsUnusable
## removed FitR with all four (targets.nim:297): viewsUnusable
## removed page number in the file (targets.nim:318): pageByNumber
## removed page gone noted (targets.nim:336): pageByNumber
## removed place not empty (targets.nim:332): viewsUnusable
## removed place is an array (targets.nim:332): destBeforeAction
## removed name that is nowhere (targets.nim:348): namesInEitherList
## removed page in another file by number (targets.nim:393): otherFiles
## removed mark of a file name (targets.nim:366): otherFiles
## removed file named (GoToR) (targets.nim:384): otherFiles
## removed file named (Launch) (targets.nim:443): otherActions
## removed command named (targets.nim:439): otherActions
## removed address is a string (targets.nim:435): otherActions
## removed address with javascript: (targets.nim:461): scriptAddresses
## removed blanks in it skipped (targets.nim:439): scriptAddresses
## removed letters in any case (targets.nim:440): scriptAddresses
## removed /Dest before /A (targets.nim:464): destBeforeAction
## removed /A is a dictionary (targets.nim:470): destBeforeAction
## removed page without a number (pages.nim:125): pageFoundByReference
## removed first place of a page (pages.nim:126): pageFoundByReference
##
## Seen to fail, for how work grows, with reading the tree for each name: manyNames; not keeping the error of a damaged object:
## damagedObjectNamedOften.

import std/[algorithm, assertions, enumutils, importutils, options, strutils]
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/[pages, targets]
import ./fuzz/[fdocpages, fdoctargets]

func note(what: PdfNoteKind, num: int32): PdfNote =
  PdfNote(what: what, num: num)

func fileWith(catalog: string, objects: varargs[string]): string =
  ## Pages 0 to 2 are objects 3 to 5. The first of `objects` is number 6.
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R" & catalog & ">>",
      "<</Type/Pages/Kids[3 0 R 4 0 R 5 0 R]/Count 3>>", "<</Type/Page>>",
      "<</Type/Page>>", "<</Type/Page>>",
    ] & @objects
  )

func told(place: PagePlace): string =
  result = $place.view
  for (side, number) in {
    "left": place.left,
    "bottom": place.bottom,
    "right": place.right,
    "top": place.top,
    "zoom": place.zoom,
  }:
    if number.isSome:
      result.add " " & side & " " & $number.get

func told(page: Option[int]): string =
  if page.isSome:
    $page.get
  else:
    "none"

func told(target: Target): string =
  ## One line for a target, with its faults at the end.
  result =
    case target.kind
    of tgNone:
      "nowhere " & target.name
    of tgPage:
      "page " & told(target.page) & " " & told(target.place)
    of tgFile:
      "file " & target.other.file & " page " & told(target.other.page) & " name " &
        target.other.name & " " & told(target.other.place)
    of tgWeb:
      "web " & target.address
    of tgNamed:
      "command " & target.command
    of tgLaunch:
      "launch " & target.program
    of tgScript:
      "script"
  for fault in target.faults:
    result.add " {" & fault.symbolName & "}"

proc ask(r: var PdfReader, pages: PdfPages, names: var PdfNames, item: string): Target =
  ## `item` holds the entries of a bookmark, which is read as the only object of a file
  ## of its own.
  var other = openPdf(fileOf(["<<" & item & ">>"]))
  result = r.target(pages, names, other.lookUp(toPdf(PdfRef(num: 1))).value.dictVal)

proc lead(
    pdf, item, expected: string, notes: openArray[PdfNote] = [], limits = PdfLimits()
) =
  var r = openPdf(pdf, limits)
  let pages = r.readPages
  var names = PdfNames()
  let found = told(r.ask(pages, names, item))
  doAssert found == expected, item & " gave: " & found
  doAssert r.notes == @notes, item & " noted: " & $r.notes

proc leadEach(pdf: string, cases: openArray[(string, string)]) =
  for (item, expected) in cases:
    lead(pdf, item, expected)

const Plain = fileWith("")

block destBeforeAction:
  leadEach(
    Plain,
    {
      "": "nowhere ",
      "/Dest[5 0 R/Fit]/A<</S/GoTo/D[3 0 R/Fit]>>": "page 2 Fit",
      "/A<</S/GoTo/D[4 0 R/FitH 7]>>": "page 1 FitH top 7.0",
      # What leads to nothing is as good as absent.
      "/Dest 99 0 R/A<</S/GoTo/D[4 0 R/Fit]>>": "page 1 Fit",
      "/Dest 42/A<</S/GoTo/D[4 0 R/Fit]>>": "nowhere  {tfPlaceWrong}",
      "/A 42": "nowhere  {tfActionWrong}",
    },
  )

block everyView:
  leadEach(
    Plain,
    {
      "/Dest[5 0 R/XYZ 1 2.5 3]": "page 2 XYZ left 1.0 top 2.5 zoom 3.0",
      "/Dest[5 0 R/Fit]": "page 2 Fit",
      "/Dest[5 0 R/FitH 7]": "page 2 FitH top 7.0",
      "/Dest[5 0 R/FitV 7]": "page 2 FitV left 7.0",
      "/Dest[5 0 R/FitR 10 20 110 220]":
        "page 2 FitR left 10.0 bottom 20.0 right 110.0 top 220.0",
      "/Dest[5 0 R/FitR 110 220 10 20]":
        "page 2 FitR left 10.0 bottom 20.0 right 110.0 top 220.0",
      "/Dest[5 0 R/FitB]": "page 2 FitB",
      "/Dest[5 0 R/FitBH 7]": "page 2 FitBH top 7.0",
      "/Dest[5 0 R/FitBV 7]": "page 2 FitBV left 7.0",
    },
  )

block numbersAsTheyAre:
  leadEach(
    Plain,
    {
      "/Dest[5 0 R/XYZ null null null]": "page 2 XYZ",
      "/Dest[5 0 R/XYZ]": "page 2 XYZ",
      "/Dest[5 0 R/XYZ 5]": "page 2 XYZ left 5.0",
      "/Dest[5 0 R/XYZ 0 0 0]": "page 2 XYZ left 0.0 top 0.0",
      "/Dest[5 0 R/XYZ null -3 -1]": "page 2 XYZ top -3.0 {tfNumberWrong}",
      "/Dest[5 0 R/XYZ/a 3 1]": "page 2 XYZ top 3.0 zoom 1.0 {tfNumberWrong}",
      "/Dest[5 0 R/FitH]": "page 2 FitH",
      "/Dest[5 0 R/FitBV null]": "page 2 FitBV",
    },
  )

block viewsUnusable:
  leadEach(
    Plain,
    {
      "/Dest[5 0 R/FitR 10 20]": "page 2 XYZ {tfViewWrong}",
      "/Dest[5 0 R]": "page 2 XYZ {tfViewWrong}",
      "/Dest[5 0 R/Foo 1 2 3]": "page 2 XYZ {tfViewWrong}",
      "/Dest[5 0 R/fit]": "page 2 XYZ {tfViewWrong}",
      "/Dest[]": "nowhere  {tfPlaceWrong}",
    },
  )

block pageByNumber:
  leadEach(
    Plain,
    {
      "/Dest[2/Fit]": "page 2 Fit",
      "/Dest[0/Fit]": "page 0 Fit",
      "/Dest[3/Fit]": "page none Fit {tfPageGone}",
      "/Dest[99/Fit]": "page none Fit {tfPageGone}",
      "/Dest[-1/Fit]": "page none Fit {tfPageGone}",
      "/Dest[9223372036854775807/Fit]": "page none Fit {tfPageGone}",
    },
  )

block pageGone:
  # Object 6 is a font, 7 a page that the tree lacks, 8 leads to page 1, 9 is a number.
  let pdf = fileWith("", "<</Type/Font>>", "<</Type/Page/Parent 2 0 R>>", "4 0 R", "2")
  leadEach(
    pdf,
    {
      "/Dest[99 0 R/FitH 7]": "page none FitH top 7.0 {tfPageGone}",
      "/Dest[6 0 R/Fit]": "page none Fit {tfPageGone}",
      "/Dest[7 0 R/Fit]": "page none Fit {tfPageGone}",
      "/Dest[4 1 R/Fit]": "page none Fit {tfPageGone}",
      "/Dest[null/Fit]": "page none Fit {tfPageGone}",
      "/Dest[8 0 R/Fit]": "page 1 Fit",
      "/Dest[9 0 R/Fit]": "page 2 Fit",
    },
  )

block pageFoundByReference:
  let pdf = fileOf(
    [
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[<</Type/Page>>3 0 R 4 0 R 3 0 R]/Count 4>>", "<</Type/Page>>",
      "<</Type/Page>>",
    ]
  )
  var r = openPdf(pdf)
  let pages = r.readPages
  doAssert pages.find(PdfRef(num: 3)) == 1, "not the first place of a page listed twice"
  doAssert pages.find(PdfRef(num: 4)) == 2
  doAssert pages.find(PdfRef()) == -1, "a page without a number was found"
  doAssert pages.find(PdfRef(num: 2)) == -1

const
  Tree = "/Names<</Dests 6 0 R>>"
  Third = "[5 0 R/Fit]"

block namesInEitherList:
  let pdf = fileWith(
    "/Dests<</old[4 0 R/Fit]/both[4 0 R/Fit]/wrapped<</D[3 0 R/Fit]>>/bad 42>>" & Tree,
    "<</Names[(both)[5 0 R/Fit](far)7 0 R(new)[5 0 R/Fit](twice)8 0 R]>>",
    "<</D[5 0 R/FitH 7]>>",
    "<</D<</D[5 0 R/Fit]>>>>",
  )
  leadEach(
    pdf,
    {
      "/Dest/old": "page 1 Fit",
      "/Dest(new)": "page 2 Fit",
      "/Dest/new": "page 2 Fit",
      "/Dest(old)": "page 1 Fit",
      "/A<</S/GoTo/D(new)>>": "page 2 Fit",
      "/A<</S/GoTo/D/old>>": "page 1 Fit",
      # Each kind of string has a list that is asked first.
      "/Dest/both": "page 1 Fit",
      "/Dest(both)": "page 2 Fit",
      "/Dest<</D(new)>>": "page 2 Fit",
      "/Dest<</D[4 0 R/Fit]>>": "page 1 Fit",
      "/Dest(wrapped)": "page 0 Fit",
      "/Dest(far)": "page 2 FitH top 7.0",
      "/Dest(twice)": "nowhere twice {tfPlaceWrong}",
      "/Dest<</D<</D[4 0 R/Fit]>>>>": "nowhere  {tfPlaceWrong}",
      "/Dest(bad)": "nowhere bad {tfPlaceWrong}",
      "/Dest(none)": "nowhere none {tfNameUnknown}",
      "/A<</S/GoTo/D/none>>": "nowhere none {tfNameUnknown}",
    },
  )
  lead(Plain, "/Dest(none)", "nowhere none {tfNameUnknown}")

block treeOutOfOrder:
  let pdf = fileWith(
    Tree,
    "<</Kids[7 0 R 8 0 R]>>",
    "<</Limits[(x)(y)]/Names[(z)[3 0 R/Fit](m)[4 0 R/Fit]]>>",
    "<</Limits[(q)(p)]/Names[(k)[3 0 R/Fit](a)" & Third & "]>>",
  )
  lead(pdf, "/Dest(a)", "page 2 Fit")
  lead(pdf, "/Dest(m)", "page 1 Fit")

block treeInCircles:
  let good = "<</Names[(a)" & Third & "]>>"
  let around = fileWith(Tree, "<</Kids[7 0 R 8 0 R]>>", "<</Kids[6 0 R]>>", good)
  lead(around, "/Dest(a)", "page 2 Fit", [note(nkNamesRepeated, 6)])
  let itself = fileWith(Tree, "<</Kids[6 0 R 7 0 R]>>", good)
  lead(itself, "/Dest(a)", "page 2 Fit", [note(nkNamesRepeated, 6)])
  # Through a second reference to the same node.
  let hidden = fileWith(Tree, "<</Kids[8 0 R 7 0 R]>>", good, "6 0 R")
  lead(hidden, "/Dest(a)", "page 2 Fit", [note(nkNamesRepeated, 6)])
  # Nodes that share an array of kids.
  let shared = fileWith(Tree, "<</Kids 7 0 R>>", "[<</Kids 7 0 R>>8 0 R]", good)
  lead(shared, "/Dest(a)", "page 2 Fit", [note(nkNamesRepeated, 7)])

block nameTwice:
  let once = fileWith(Tree, "<</Names[(a)" & Third & "(a)[3 0 R/Fit]]>>")
  lead(once, "/Dest(a)", "page 2 Fit", [note(nkNamesRepeated, 6)])
  let apart = fileWith(
    Tree,
    "<</Kids[7 0 R 8 0 R]>>",
    "<</Names[(a)" & Third & "]>>",
    "<</Names[(a)[3 0 R/Fit]]>>",
  )
  lead(apart, "/Dest(a)", "page 2 Fit", [note(nkNamesRepeated, 8)])

block treePartsWrong:
  proc wrong(tree: string, num = 6'i32) =
    let pdf = fileWith(Tree, tree, "<</Names[(a)" & Third & "]>>")
    lead(pdf, "/Dest(a)", "page 2 Fit", [note(nkNamesWrong, num)])

  wrong("<</Kids[42 7 0 R]>>")
  wrong("<</Kids[99 0 R 7 0 R]>>", 99)
  wrong("<</Names 42/Kids[7 0 R]>>")
  wrong("<</Names[42 43(b)44]/Kids[7 0 R]>>")
  wrong("<</Names[(b)44(c)]/Kids[7 0 R]>>")
  proc unusable(catalog: string, num: int32) =
    lead(
      fileWith(catalog, "42"),
      "/Dest(a)",
      "nowhere a {tfNameUnknown}",
      [note(nkNamesWrong, num)],
    )

  unusable("/Names 42", 1)
  unusable("/Names 6 0 R", 6)
  unusable("/Dests 42", 1)
  unusable("/Dests 6 0 R", 6)
  unusable("/Names<</Dests 42>>", 1)
  unusable("/Names<</Dests 6 0 R>>", 6)
  let kidsWrong = fileWith("/Names 6 0 R", "<</Dests<</Kids 42>>>>")
  lead(kidsWrong, "/Dest(a)", "nowhere a {tfNameUnknown}", [note(nkNamesWrong, 6)])

block otherFiles:
  leadEach(
    Plain,
    {
      "/A<</S/GoToR/F(o.pdf)/D[99/FitH 7]>>": "file o.pdf page 99 name  FitH top 7.0",
      "/A<</S/GoToR/F(o.pdf)/D(there)>>": "file o.pdf page none name there XYZ",
      "/A<</S/GoToR/F(o.pdf)/D/there>>": "file o.pdf page none name there XYZ",
      "/A<</S/GoToR/F<</UF<FEFF00E9>/F(e)>>/D[0/Fit]>>": "file é page 0 name  Fit",
      "/A<</S/GoToR/F<</F(e)>>/D[0/Fit]>>": "file e page 0 name  Fit",
      "/A<</S/GoToR/F<FEFF00E9>/D[0/Fit]>>": "file é page 0 name  Fit",
      "/A<</S/GoToR/F(\xE9)/D[0/Fit]>>": "file \xE9 page 0 name  Fit",
      # A reference says nothing about another file.
      "/A<</S/GoToR/F(o.pdf)/D[5 0 R/Fit]>>":
        "file o.pdf page none name  Fit {tfPageGone}",
      "/A<</S/GoToR/F(o.pdf)/D[-1/Fit]>>": "file o.pdf page none name  Fit {tfPageGone}",
      "/A<</S/GoToR/F(o.pdf)/D[9223372036854775807/Fit]>>":
        "file o.pdf page none name  Fit {tfPageGone}",
      "/A<</S/GoToR/F(o.pdf)>>": "file o.pdf page none name  XYZ {tfPlaceWrong}",
      "/A<</S/GoToR/D[1/Fit]>>": "file  page 1 name  Fit {tfFileWrong}",
    },
  )

block otherActions:
  leadEach(
    Plain,
    {
      "/A<</S/Named/N/NextPage>>": "command NextPage",
      "/A<</S/Named>>": "nowhere Named {tfActionWrong}",
      "/A<</S/Launch/F(x.exe)>>": "launch x.exe",
      "/A<</S/Launch/Win<</F(y.exe)>>>>": "launch y.exe",
      "/A<</S/Launch>>": "launch  {tfFileWrong}",
      "/A<</S/JavaScript/JS(app.alert\\(1\\))>>": "script",
      "/A<</S/JavaScript/JS(x)/Next<</S/GoTo/D[5 0 R/Fit]>>>>": "script",
      "/A<</S/Foo/Next<</S/GoTo/D[5 0 R/Fit]>>>>": "nowhere Foo {tfActionUnknown}",
      "/A<</D[5 0 R/Fit]>>": "nowhere  {tfActionWrong}",
      "/A<</S/GoTo>>": "nowhere  {tfPlaceWrong}",
      "/A<</S/URI>>": "nowhere URI {tfActionWrong}",
    },
  )

func web(address: string): string =
  "/A<</S/URI/URI(" & address & ")>>"

proc joins(base, address, expected: string) =
  lead(fileWith("/URI<</Base(" & base & ")>>"), web(address), "web " & expected)

block webAddresses:
  const Base = "http://base.test/d/p/index"
  joins(Base, "q", "http://base.test/d/p/q")
  # What is absolute stays as it stands, also where a step could be taken.
  joins(Base, "https://a.test/x/../y", "https://a.test/x/../y")
  joins(Base, "mailto:me@a.test", "mailto:me@a.test")
  joins(Base, "caf\xC3\xA9 au lait", "http://base.test/d/p/caf\xC3\xA9 au lait")
  # A colon behind something that is no scheme.
  joins(Base, "a b:c", "http://base.test/d/p/a b:c")
  joins(Base, "1a:b", "http://base.test/d/p/1a:b")
  joins("http://[::1]:80/a/", "q", "http://[::1]:80/a/q")
  joins("http://base.test", "q", "http://base.test/q")
  joins("file:///d/", "q", "file:///d/q")
  const Unjoined = " {tfBaseWrong}"
  lead(Plain, web("p/q"), "web p/q" & Unjoined)
  lead(Plain, web("http://a.test/caf\xC3\xA9 x"), "web http://a.test/caf\xC3\xA9 x")
  lead(fileWith("/URI<</Base(d/p)>>"), web("q"), "web q" & Unjoined)
  lead(fileWith("/URI<</Base 42>>"), web("q"), "web q" & Unjoined)

block scriptAddresses:
  leadEach(
    Plain,
    {
      web("javascript:app.alert\\(1\\)"): "script",
      web("JavaScript:x"): "script",
      # Browsers take these for the same.
      web(" \\njava\\tscript:x"): "script",
      web("javascripts:x"): "web javascripts:x",
      web("http://a.test/javascript:x"): "web http://a.test/javascript:x",
    },
  )
  joins("http://base.test/", "javascript", "http://base.test/javascript")
  lead(fileWith("/URI<</Base(javascript:)>>"), web("x"), "script")

block addressesOfTheStandard:
  # The examples of RFC 3986, 5.4, and steps next to names that end in dots.
  for (address, expected) in {
    "g:h": "g:h",
    "g": "http://a/b/c/g",
    "./g": "http://a/b/c/g",
    "g/": "http://a/b/c/g/",
    "/g": "http://a/g",
    "//g": "http://g",
    "?y": "http://a/b/c/d;p?y",
    "g?y": "http://a/b/c/g?y",
    "#s": "http://a/b/c/d;p?q#s",
    "g#s": "http://a/b/c/g#s",
    "g?y#s": "http://a/b/c/g?y#s",
    ";x": "http://a/b/c/;x",
    "g;x": "http://a/b/c/g;x",
    "": "http://a/b/c/d;p?q",
    ".": "http://a/b/c/",
    "./": "http://a/b/c/",
    "..": "http://a/b/",
    "../": "http://a/b/",
    "../g": "http://a/b/g",
    "../..": "http://a/",
    "../../": "http://a/",
    "../../g": "http://a/g",
    "../../../g": "http://a/g",
    "/./g": "http://a/g",
    "/../g": "http://a/g",
    "g.": "http://a/b/c/g.",
    "..g": "http://a/b/c/..g",
    "./../g": "http://a/b/g",
    "./g/.": "http://a/b/c/g/",
    "g/./h": "http://a/b/c/g/h",
    "g/../h": "http://a/b/c/h",
    "g;x=1/../y": "http://a/b/c/y",
    "g?y/../x": "http://a/b/c/g?y/../x",
    "g#s/../x": "http://a/b/c/g#s/../x",
    "v1./h": "http://a/b/c/v1./h",
    "v1../h": "http://a/b/c/v1../h",
  }:
    joins("http://a/b/c/d;p?q", address, expected)

block objectsUnreadable:
  # An object beyond a limit counts as null, and the rest is still there.
  let pdf =
    fileWith(Tree, "<</Kids[7 0 R 8 0 R]>>", "(too long)", "<</Names[(a)[2/Fit]]>>")
  lead(
    pdf,
    "/Dest(a)",
    "page 2 Fit",
    [note(nkObjectUnreadable, 7), note(nkNamesWrong, 7)],
    PdfLimits(maxStringBytes: 4),
  )

proc namesTree(count: int): string =
  ## A tree with `count` names, 100 to a leaf, the last ones first.
  var kids = ""
  var leaves: seq[string] = @[]
  for i in 0 ..< count div 100:
    var leaf = "<</Names["
    for j in 0 ..< 100:
      leaf.add "(n" & $(i * 100 + j) & ")[" & $(j mod 3) & "/XYZ " & $j & " 5 0]"
    leaves.add leaf & "]>>"
    kids.add $(i + 7) & " 0 R "
  leaves.reverse()
  result = fileWith(Tree, @["<</Kids[" & kids & "]>>"] & leaves)

proc limitOf(pdf: string, names: openArray[string], bytes: int): string =
  ## The limit met when the names are asked for in turn, or "" when none is.
  result = ""
  var r = openPdf(pdf, PdfLimits(maxTargetBytes: bytes))
  let pages = r.readPages
  var known = PdfNames()
  for name in names:
    try:
      discard r.ask(pages, known, "/Dest(" & name & ")")
    except PdfLimitError as error:
      result = error.limit

template allocations(body: untyped): int =
  ## How many allocations `body` takes.
  block:
    privateAccess(AllocStats)
    let before = getAllocStats()
    body
    (getAllocStats() - before).allocCount

proc askedByName(count: int): int =
  ## The allocations of asking for each of the `count` names of a tree.
  let pdf = namesTree(count)
  var r = openPdf(pdf)
  let pages = r.readPages
  var names = PdfNames()
  var item = PdfDict()
  result = allocations:
    for i in 0 ..< count:
      item["Dest"] = toPdf("n" & $i)
      let target = r.target(pages, names, item)
      doAssert target.kind == tgPage and target.page == some(i mod 100 mod 3)
  doAssert r.notes.len == 0

block manyNames:
  # Reading the tree again for each name would take some 64 times the allocations.
  let (few, many) = (askedByName(500), askedByName(4_000))
  echo "names: ", few, " and ", many, " allocations"
  doAssert many <= 8 * few + 200, "the tree was read more than once"

block namesLimited:
  let pdf = namesTree(1000)
  # The least that one reading of the tree and one place take.
  var low = 0
  var high = 10_000_000
  while high - low > 1:
    let middle = (low + high) div 2
    if limitOf(pdf, ["n1"], middle) == "":
      high = middle
    else:
      low = middle
  doAssert high > 1000 * sizeof(PdfObject), "the names were not counted"
  doAssert limitOf(pdf, ["n1"], low) == "maxTargetBytes"
  # A second name takes its place alone, not the tree again.
  doAssert limitOf(pdf, ["n1", "n2"], high + high div 10) == ""
  doAssert limitOf(pdf, ["n1", "n2"], high) == "maxTargetBytes"

block largeObjectNamedOften:
  # Every target looks up the same megabyte, which has to end at the limit.
  let large = "[2/Fit" & " 0".repeat(500_000) & "]"
  var r = openPdf(fileWith("", large), PdfLimits(maxTargetBytes: 100_000_000))
  let pages = r.readPages
  var names = PdfNames()
  var item = PdfDict()
  item["Dest"] = toPdf(PdfRef(num: 6))
  var read = 0
  try:
    while read < 1000:
      doAssert r.target(pages, names, item).page == some(2)
      inc read
  except PdfLimitError as error:
    doAssert error.limit == "maxTargetBytes"
  doAssert read in 1 .. 20, "a large object was looked up without a limit"

block largePlaceAskedOften:
  # The same for a megabyte that a name stands for.
  let place = "(a)[2/Fit" & " 0".repeat(500_000) & "]"
  var r = openPdf(
    fileWith(Tree, "<</Names[" & place & "]>>"), PdfLimits(maxTargetBytes: 200_000_000)
  )
  let pages = r.readPages
  var names = PdfNames()
  var read = 0
  try:
    while read < 1000:
      doAssert r.ask(pages, names, "/Dest(a)").page == some(2)
      inc read
  except PdfLimitError as error:
    doAssert error.limit == "maxTargetBytes"
  doAssert read in 1 .. 20, "a large place was copied without a limit"

block longBaseJoinedOften:
  let base = "http://b/" & "x".repeat(1_000_000) & "/"
  var r = openPdf(
    fileWith("/URI<</Base(" & base & ")>>"), PdfLimits(maxTargetBytes: 10_000_000)
  )
  let pages = r.readPages
  var names = PdfNames()
  var joined = 0
  try:
    while joined < 1000:
      discard r.ask(pages, names, web("q"))
      inc joined
  except PdfLimitError as error:
    doAssert error.limit == "maxTargetBytes"
  doAssert joined in 1 .. 20, "a long base was joined without a limit"

block baseCountedOnce:
  # Reading the base counts for the target that asks for it first, beside the address.
  let base = "<</Base(http://b/" & "x".repeat(1_000_000) & "/)>>"
  var r = openPdf(fileWith("/URI 6 0 R", base), PdfLimits(maxTargetBytes: 1_500_000))
  let pages = r.readPages
  var names = PdfNames()
  doAssertRaises PdfLimitError:
    discard r.ask(pages, names, web("q"))

block oneObjectNamedOften:
  # A destination is a chain to an object beyond a limit, then that object itself: one
  # note, with the number of the object. tdocbookmarks counts that it is read once.
  let pdf = fileWith("", "7 0 R", "(too long)")
  var r = openPdf(pdf, PdfLimits(maxStringBytes: 4))
  let pages = r.readPages
  var names = PdfNames()
  doAssert r.ask(pages, names, "/Dest 6 0 R").kind == tgNone
  doAssert r.ask(pages, names, "/Dest 7 0 R").kind == tgNone
  doAssert r.notes == @[note(nkObjectUnreadable, 7)], "noted: " & $r.notes

block namedPlaceBeyondALimit:
  # A name is a chain to an object beyond a limit, then that object is named directly.
  let pdf = fileWith("/Dests 6 0 R", "<</a 7 0 R>>", "8 0 R", "(too long)")
  var r = openPdf(pdf, PdfLimits(maxStringBytes: 4))
  let pages = r.readPages
  var names = PdfNames()
  doAssert r.ask(pages, names, "/Dest(a)").kind == tgNone
  doAssert r.ask(pages, names, "/Dest 8 0 R").kind == tgNone
  doAssert r.notes == @[note(nkObjectUnreadable, 8)], "noted: " & $r.notes

proc askedDamaged(times: int): int =
  ## The allocations of asking `times` times for a target that is a damaged object.
  let damaged = "[" & "0 ".repeat(200_000) & "<<"
  var r = openPdf(fileWith("", damaged))
  let pages = r.readPages
  var names = PdfNames()
  var item = PdfDict()
  item["Dest"] = toPdf(PdfRef(num: 6))
  doAssert r.target(pages, names, item).kind == tgNone
  result = allocations:
    for _ in 1 .. times:
      doAssert r.target(pages, names, item).kind == tgNone

block damagedObjectNamedOften:
  # It never is in the cache, so it would be parsed for each target. Raising its error
  # again takes a few allocations; parsing it again takes some twenty more.
  let each = (askedDamaged(800) - askedDamaged(100)) div 700
  echo "damaged: ", each, " allocations each"
  doAssert each <= 8, "a damaged object was parsed for every target: " & $each

block nameKeysThatRepeat:
  # A key that is an object of its own is read once.
  let pdf = fileWith(Tree, "<</Names[7 0 R" & Third & "7 0 R[3 0 R/Fit]]>>", "(a)")
  lead(pdf, "/Dest(a)", "page 2 Fit", [note(nkNamesRepeated, 7)])

block deepTree:
  # A chain of nodes far longer than the stack is deep.
  var chain: seq[string] = @[]
  for i in 0 ..< 100_000:
    chain.add "<</Kids[" & $(i + 7) & " 0 R]>>"
  chain.add "<</Names[(a)" & Third & "]>>"
  lead(fileWith(Tree, chain), "/Dest(a)", "page 2 Fit")

block withoutCatalog:
  # The pages are of another file, as this one has none.
  var whole = openPdf(Plain)
  let pages = whole.readPages
  var r = openPdf(fileOf(["42"]))
  var names = PdfNames()
  doAssertRaises PdfSyntaxError:
    discard r.ask(pages, names, "/Dest(a)")

block seedsOfFuzzing:
  # The checks of the fuzz target hold for its seeds, whole and cut anywhere.
  for seed in targetSeeds():
    for size in 0 .. seed.len:
      checkTargets(seed[0 ..< size])
