## Before the modules existed, importing them failed. Each line is one guard removed
## alone, and the case that failed first.
##
## removed number of the list (annotwalk.nim:116): listUnusable
## removed entry is a dictionary (annotwalk.nim:130): listInCircles
## removed number of a wrong entry (annotwalk.nim:136): oddEntries
## removed note on a wrong entry (annotwalk.nim:136): listInCircles
## removed list is an array (annotwalk.nim:118): noList
## removed no list is no fault (annotwalk.nim:120): noList
## removed subtype is a name (annotwalk.nim:155): kindMissing
## removed kind given (annotwalk.nim:159): entryIsThePage
## removed box of four (annotwalk.nim:176): boxesUnusable
## removed box of numbers (annotwalk.nim:178): boxesUnusable
## removed box with an area (annotwalk.nim:187): boxWithoutArea
## removed /BS is a dictionary (annotwalk.nim:204): oddEntries
## removed /BS before /Border (annotwalk.nim:206): linkWithoutALook
## removed /Border has a width (annotwalk.nim:208): linkWithoutALook
## removed border of 1 by default (annotwalk.nim:211): linkWithoutALook
## removed popup has no look (annotwalk.nim:242): popup
## removed /AP is a dictionary (annotwalk.nim:244): listInCircles
## removed /N is a dictionary (annotwalk.nim:220): looks
## removed /AS is a name (annotwalk.nim:222): looks
## removed state is a stream (annotwalk.nim:224): looks
## removed only /Off may be absent (annotwalk.nim:226): looks
## removed /Off that is there (annotwalk.nim:226): looks
## removed flat box lacks no look (annotwalk.nim:250): boxWithoutArea
## removed plain link lacks no look (annotwalk.nim:250): boxes
## removed only a link (annotwalk.nim:249): looks
## removed link without /AP (annotwalk.nim:249): linkWithoutALook
## removed areas are an array (annotations.nim:67): listInCircles
## removed areas in eights (annotations.nim:70): areasWrong
## removed number of an area (annotations.nim:78): areasWrong
## removed fault of such a number (annotations.nim:82): areasWrong
## removed areas of a link in its box (annotations.nim:90): areasOutside
## removed only of a link (annotations.nim:90): areasOutside
## removed box to compare with (annotations.nim:86): areasWithoutABox
## removed areas of another kind (annotations.nim:94): areasWrong
## removed count of the list (annotations.nim:200): listCounted
## removed count anew for each page (annotations.nim:176): countedAnewForEachPage
## removed lists stay counted (targets.nim:183): namedPlacesStayCounted
## removed inline dictionary (annotwalk.nim:133): inlineCounts
## removed list already counted (annotwalk.nim:132): arrayCountsOnce
## removed only an entry with no number (annotwalk.nim:132): countedTwice
## removed text is a string (annotations.nim:125): listInCircles
## removed mended text is told (annotations.nim:127): textsWrong
## removed no text is told (annotations.nim:130): textsWrong
## removed absent text is no fault (annotations.nim:130): entryIsThePage
## removed no author of a form field (annotations.nim:190): authors
## removed colour is an array (annotations.nim:141): listInCircles
## removed colour of 0, 1, 3 or 4 (annotations.nim:141): colorsWrong
## removed numbers from 0 to 1 (annotations.nim:143): colorsWrong
## removed no numbers, no colour (annotations.nim:145): colors
## removed no array is told (annotations.nim:155): colorsWrong
## removed absent colour is no fault (annotations.nim:155): entryIsThePage
## removed contents counted (annotations.nim:199): textsCounted
## removed author counted (annotations.nim:199): textsCounted
## removed date text counted (annotations.nim:199): textsCounted
## removed a text that is no date (info.nim:118): dates
## removed empty text is no wrong date and wrong date is noted (info.nim:123): tdocinfo
## removed both counts of a text, looked up and decoded: oneTextForMany
## With a `Quad` of its own in annotations.nim, beside that of geometry.nim, this file and
## tdrawwords no longer compile: "ambiguous identifier".

import std/[assertions, options, random, strutils, unicode]
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/doc/[annotations, annotwalk, info, pages, targets]
import nimPDFio/paint/color
import ./fuzz/[fdocannotations, fdocpages]

const
  Box = "/Rect[10 20 110 40]"
  Link = "/Subtype/Link" & Box & "/Border[0 0 0]" ## Sound without a look.
  Stamp = "/Subtype/Stamp" & Box
  Sound: set[AnnotationFault] = {}
  NoFlags: set[AnnotationFlag] = {}
  Look = "<</BBox[0 0 1 1]/Length 0>>stream\n\nendstream"

func note(num: int32, what = nkAnnotationList): PdfNote =
  PdfNote(what: what, num: num)

func fileWith(page: string, objects: varargs[string]): string =
  ## Pages 0 and 1 are objects 3 and 4, and `page` holds entries of the first. The first of
  ## `objects` is number 5.
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R/Dests<</there[4 0 R/Fit]>>>>",
      "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 300 300]>>",
      "<</Type/Page" & page & ">>",
      "<</Type/Page>>",
    ] & @objects
  )

proc read(
    pdf: string, notes: openArray[PdfNote] = [], limits = PdfLimits()
): seq[Annotation] =
  ## The annotations of page 0, once the reader's notes are as expected.
  var r = openPdf(pdf, limits)
  let pages = r.readPages
  var names = PdfNames()
  let page = r.page(pages, 0)
  result = r.annotations(pages, names, page)
  doAssert r.notes == @notes, "noted: " & $r.notes

proc one(entries: string, objects: varargs[string]): Annotation =
  ## The only annotation of a page, with these entries.
  let found = read(fileWith("/Annots[<<" & entries & ">>]", objects))
  doAssert found.len == 1, entries & " gave " & $found.len
  result = found[0]

func subtypes(found: seq[Annotation]): string =
  for item in found:
    result.add item.subtype & " "

func box(left, bottom, right, top: float64): Option[PdfBox] =
  some(PdfBox(left: left, bottom: bottom, right: right, top: top))

func quad(corners: varargs[(int, int)]): Quad =
  for i, (x, y) in corners:
    result[i] = Point(x: float32(x), y: float32(y))

block noList:
  for page in ["", "/Annots null", "/Annots[]", "/Annots 5 0 R"]:
    doAssert read(fileWith(page, "[]")).len == 0, page

block listUnusable:
  # What is wrong is told under its own number, or else that of the page.
  for (page, num) in {
    "/Annots<<" & Stamp & ">>": 3'i32,
    "/Annots 42": 3,
    "/Annots 5 0 R": 5,
    "/Annots 6 0 R": 6,
    "/Annots 99 0 R": 99,
  }:
    let found = read(fileWith(page, "<<" & Stamp & ">>", Look), [note(num)])
    doAssert found.len == 0, page

block listDamaged:
  doAssert read(
    fileWith("/Annots 5 0 R", "[<<"), [note(5, nkObjectUnreadable), note(5)]
  ).len == 0

block listInCircles:
  let itself = [note(5, nkObjectUnreadable), note(5)]
  doAssert read(fileWith("/Annots 5 0 R", "5 0 R"), itself).len == 0
  let found = read(fileWith("/Annots 5 0 R", "[5 0 R<<" & Stamp & ">>]"), [note(5)])
  doAssert found.subtypes == "Stamp "

block oddEntries:
  # Each is left out alone, and the sound ones around it stay in order.
  for (entry, notes) in {
    "null": @[note(3)],
    "7": @[note(3)],
    "(a)": @[note(3)],
    "[]": @[note(3)],
    "99 0 R": @[note(99)],
    "5 0 R": @[note(5)],
    "6 0 R": @[note(6, nkObjectUnreadable), note(6)],
    "7 0 R": @[note(7, nkObjectUnreadable), note(7)],
  }:
    let found = read(
      fileWith(
        "/Annots[<<" & Stamp & ">>" & entry & "<<" & Link & ">>]",
        Look,
        "<</a[",
        "7 0 R",
      ),
      notes,
    )
    doAssert found.subtypes == "Stamp Link ", entry & " gave " & found.subtypes

block entryBeyondALimit:
  let found = read(
    fileWith("/Annots[5 0 R<<" & Stamp & ">>]", "<</Contents(" & "x".repeat(99) & ")>>"),
    [note(5, nkObjectUnreadable), note(5)],
    PdfLimits(maxStringBytes: 50),
  )
  doAssert found.subtypes == "Stamp "

block entryIsThePage:
  # A dictionary like any other, which is not walked again.
  let found = read(fileWith("/Annots[3 0 R<<" & Stamp & ">>]"))
  doAssert found.len == 2 and found[0].id == PdfRef(num: 3)
  doAssert found[0].faults == {anBoxWrong, anKindMissing, anStateWrong}

block listedTwice:
  let found = read(fileWith("/Annots[5 0 R 6 0 R 5 0 R]", "<<" & Link & ">>", "<<>>"))
  doAssert found.len == 3
  doAssert found[0].id == PdfRef(num: 5) and found[2].id == found[0].id
  doAssert found[2].box == found[0].box and found[2].box.isSome
  doAssert found[0].dict.len == 3, "the entries as written are lost"

block tenThousand:
  var list = ""
  for i in 0 ..< 10_000:
    list.add "<</Subtype/Link/Rect[" & $i & " 0 " & $(i + 1) & " 9]/A 5 0 R>>"
  let found = read(fileWith("/Annots[" & list & "]", "<</S/URI/URI(http://a/)>>"))
  doAssert found.len == 10_000
  for i, item in found:
    doAssert item.box == box(float64(i), 0, float64(i + 1), 9)
    doAssert item.target.address == "http://a/"

block pageOfAnotherFile:
  # Its references lead to other objects here, or to none.
  var other = openPdf(fileWith("/Annots[5 0 R 6 0 R 7 0 R]", "<<>>", "<<>>", "<<>>"))
  let page = other.page(other.readPages, 0)
  var r = openPdf(fileWith("", "<<" & Stamp & ">>", "42"))
  var names = PdfNames()
  doAssert r.annotations(r.readPages, names, page).subtypes == "Stamp "
  doAssert r.notes == @[note(6), note(7)], $r.notes

block pageWithoutANumber:
  let pdf = fileOf(
    [
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Count 1/Kids[<</Type/Page/MediaBox[0 0 9 9]/Annots[7<<" & Stamp &
        ">>]>>]>>",
    ]
  )
  doAssert read(pdf, [note(0)]).subtypes == "Stamp "

block boxes:
  for (rect, expected) in {
    "[10 20 110 40]": box(10, 20, 110, 40),
    "[110 40 10 20]": box(10, 20, 110, 40),
    "[10 40 110 20]": box(10, 20, 110, 40),
    "[-1.5 5 0 R 2 3]": box(-1.5, 3, 2, 7),
    "[0 0 1" & "0".repeat(30) & " 5]": box(0, 0, 1e30, 5),
    "6 0 R": box(1, 2, 3, 4),
  }:
    let found = one("/Subtype/Link/Border[0 0 0]/Rect " & rect, "7", "[1 2 3 4]")
    doAssert found.box == expected, rect & " gave " & $found.box
    doAssert found.faults == {}, rect & " gave " & $found.faults

block boxesUnusable:
  for rect in [
    "", "/Rect null", "/Rect[1 2 3]", "/Rect[1 2 3 4 5]", "/Rect[1 2 3 (4)]",
    "/Rect[1 2 3 null]", "/Rect 9", "/Rect 99 0 R",
  ]:
    let found = one("/Subtype/Link/Border[0 0 0]" & rect)
    doAssert found.box.isNone and found.faults == {anBoxWrong}, rect

block boxWithoutArea:
  # An invisible signature. It has nothing to show, so it lacks no look.
  for rect in ["[0 0 0 0]", "[5 5 5 9]", "[5 5 9 5]"]:
    let found = one("/Subtype/Widget/Rect" & rect)
    doAssert found.box.isNone and found.faults == {}, rect & " gave " & $found.faults

block numberNotFinite:
  # The lexer refuses it, so the object that holds it counts as null.
  let pdf = fileWith(
    "/Annots[5 0 R<<" & Stamp & ">>]", "<</Rect[0 0 1 1" & "0".repeat(400) & "]>>"
  )
  doAssert read(pdf, [note(5, nkObjectUnreadable), note(5)]).subtypes == "Stamp "

block kinds:
  for kind in AnnotationKind:
    if kind != akOther:
      let found = one("/Subtype/" & $kind & Box)
      doAssert found.kind == kind and found.subtype == $kind
      doAssert anKindMissing notin found.faults
  for name in ["Screen", "link"]:
    let found = one("/Subtype/" & name & Box & "/AP<</N 5 0 R>>", Look)
    doAssert found.kind == akOther and found.subtype == name and found.faults == {}

block kindMissing:
  for entry in ["", "/Subtype(Link)", "/Subtype/", "/Subtype null", "/Subtype 5"]:
    let found = one(entry & Box & "/AP<</N 5 0 R>>", Look)
    doAssert found.kind == akOther and found.subtype == "", entry
    doAssert found.box.isSome and found.faults == {anKindMissing}, entry

block looks:
  const
    States = "/AP<</N<</Yes 5 0 R/Bad 7/Off null>>>>"
    Ticked = "/AP<</N<</Yes 5 0 R/Off 5 0 R>>>>"
  for (entries, expected) in {
    "/AP<</N 5 0 R>>": (asPainted, Sound),
    "/AP<</N 5 0 R>>/AS/Else": (asPainted, Sound),
    States & "/AS/Yes": (asPainted, Sound),
    States & "/AS/Off": (asOff, Sound),
    Ticked & "/AS/Off": (asPainted, Sound),
    # Another state is never guessed at.
    States & "/AS/No": (asNone, {anStateWrong}),
    States & "/AS/Bad": (asNone, {anStateWrong}),
    States & "/AS(Yes)": (asNone, {anStateWrong}),
    States & "/V/Yes": (asNone, {anStateWrong}),
    "/AP<</N<</Off 7>>>>/AS/Off": (asNone, {anStateWrong}),
    "/AS/Yes": (asNone, {anStateWrong}),
    "/AS/Off": (asNone, {anStateWrong}),
    "/Border[0 0 0]": (asNone, {anStateWrong}),
    "": (asNone, {anStateWrong}),
    "/AP<<>>": (asNone, {anStateWrong}),
    "/AP 5 0 R": (asNone, {anStateWrong}),
    "/AP<</D 5 0 R/R 5 0 R>>": (asNone, {anStateWrong}),
    "/AP<</N 99 0 R>>": (asNone, {anStateWrong}),
    "/AP<</N 7>>/AS/Yes": (asNone, {anStateWrong}),
  }:
    let found = one("/Subtype/Widget" & Box & entries, Look)
    doAssert (found.appearance, found.faults) == expected,
      entries & " gave " & $found.appearance & " " & $found.faults

block linkWithoutALook:
  # Only a link that should have a border lacks one.
  for (entries, faults) in {
    "": {anStateWrong},
    "/Border[0 0 1]": {anStateWrong},
    "/Border[0 0 0.5]": {anStateWrong},
    "/Border[0 0]": {anStateWrong},
    "/BS<</S/S>>": {anStateWrong},
    "/BS<</W 2>>/Border[0 0 0]": {anStateWrong},
    "/Border[0 0 0]": Sound,
    "/Border[0 0 0.0]": Sound,
    "/BS<</W 0>>": Sound,
    "/BS<</W 0>>/Border[0 0 1]": Sound,
    "/BS<</S/S>>/Border[0 0 0]": Sound,
    "/Border[0 0 0]/AP<</D 5 0 R>>": {anStateWrong},
  }:
    let found = one("/Subtype/Link" & Box & entries, Look)
    doAssert found.appearance == asNone and found.faults == faults,
      entries & " gave " & $found.faults

block popup:
  for look in ["", "/AP<</N 5 0 R>>"]:
    let found = one("/Subtype/Popup" & Box & look, Look)
    doAssert found.kind == akPopup and found.box.isSome
    doAssert found.appearance == asNone and found.faults == {}, look

block flags:
  for (written, expected) in {
    "": NoFlags,
    "/F 0": NoFlags,
    "/F 4": {afPrint},
    "/F 4.0": {afPrint},
    "/F 2": {afHidden},
    "/F 33": {afInvisible, afNoView},
    "/F 1023": {afInvisible .. afLockedContents},
    "/F 1536": {afLockedContents},
    # Written as a signed number of 32 bits.
    "/F -1": {afInvisible .. afLockedContents},
    "/F -2147483644": {afPrint},
    "/F(4)": NoFlags,
    "/F 4.5": NoFlags,
  }:
    let found = one(Link & written)
    doAssert found.flags == expected and found.faults == {},
      written & " gave " & $found.flags

block areas:
  const
    Round = quad((10, 20), (50, 20), (50, 30), (10, 30))
    Second = quad((60, 20), (90, 20), (90, 40), (60, 40))
  for (points, expected) in {
    # Around the edge, as the format has it, and by rows, as most programs write it.
    "10 20 50 20 50 30 10 30": @[Round],
    "10 30 50 30 10 20 50 20": @[quad((10, 30), (50, 30), (50, 20), (10, 20))],
    "10 20 50 30 50 20 10 30": @[Round],
    "10 20 50 20 50 30 10 30 60 20 90 20 90 40 60 40": @[Round, Second],
    "": @[],
  }:
    let found = one(Link & "/QuadPoints[" & points & "]")
    doAssert found.areas.len == expected.len, points
    for i, area in found.areas:
      if points.startsWith("10 20 50 30"):
        # The first corner stays the first, and its neighbours are those of the edge.
        doAssert area[0] == Round[0] and area[2] == Round[2], $area
      else:
        doAssert area == expected[i], points & " gave " & $area
    doAssert found.faults == {}, points

block areasWrong:
  const Round = "10 20 50 20 50 30 10 30"
  for (points, count) in {
    "[1 2 3 4 5 6 7]": 0,
    "[" & Round & " 10 20 50 20]": 1,
    "[" & Round & " 10 20 50 20 50 30 10(30)]": 1,
    "[10 20 50 20 50 30 10 null " & Round & "]": 1,
    "[" & Round & " 1" & "0".repeat(39) & " 20 50 20 50 30 10 30]": 1,
    "7": 0,
    "<<>>": 0,
  }:
    for kind in ["/Subtype/Highlight", "/Subtype/Link/Border[0 0 0]"]:
      let found = one(kind & Box & "/AP<</N 5 0 R>>/QuadPoints " & points, Look)
      doAssert found.areas.len == count, points & " gave " & $found.areas.len
      doAssert found.faults == {anAreasWrong}, points & " gave " & $found.faults

block areasOutside:
  const Outside = "/QuadPoints[10 20 50 20 50 30 10 30 10 20 111 20 50 30 10 30]"
  # Then the whole box of a link reacts. Marked text may lie anywhere.
  let link = one(Link & Outside)
  doAssert link.areas.len == 0 and link.faults == {anAreasWrong}
  let mark = one("/Subtype/Highlight" & Box & "/AP<</N 5 0 R>>" & Outside, Look)
  doAssert mark.areas.len == 2 and mark.faults == {}

block areasWithoutABox:
  # There is nothing to compare them with.
  let found = one("/Subtype/Link/Border[0 0 0]/QuadPoints[1 1 9 1 9 5 1 5]")
  doAssert found.areas.len == 1 and found.faults == {anBoxWrong}

block areasByTheMillion:
  let points = "[" & "10 20 50 20 50 30 10 30 ".repeat(125_000) & "]"
  let found = one(Link & "/QuadPoints 5 0 R", points)
  doAssert found.areas.len == 125_000 and found.faults == {}

block targets:
  for (entries, expected) in {
    "/Dest[4 0 R/Fit]": some(1),
    "/Dest/there": some(1),
    "/Dest(there)": some(1),
    "/Dest[3 0 R/Fit]/A<</S/GoTo/D[4 0 R/Fit]>>": some(0),
    "/A<</S/GoTo/D/there/Next<</S/URI/URI(x)>>>>": some(1),
  }:
    let found = one(Link & entries)
    doAssert found.target.kind == tgPage and found.target.page == expected, entries
    doAssert found.faults == {}
  doAssert one(Link).target.kind == tgNone and one(Link).target.faults == {}
  let lost = one(Link & "/Dest(nowhere)")
  doAssert lost.target.faults == {tfNameUnknown} and lost.faults == {}
  # A button of a form leads somewhere too.
  let button =
    one("/Subtype/Widget" & Box & "/AP<</N 5 0 R>>/A<</S/Named/N/NextPage>>", Look)
  doAssert button.target.command == "NextPage"

proc limitAfter(pdf: string, bytes, calls: int): string =
  ## The limit met when page 0 is asked for `calls` times with one `names`, or "".
  result = ""
  var r = openPdf(pdf, PdfLimits(maxTargetBytes: bytes))
  let pages = r.readPages
  let page = r.page(pages, 0)
  var names = PdfNames()
  for _ in 1 .. calls:
    try:
      discard r.annotations(pages, names, page)
    except PdfLimitError as error:
      result = error.limit

proc leastBytes(pdf: string): int =
  ## The least limit with which page 0 can be asked for once.
  var low = 0
  result = 50_000_000
  while result - low > 1:
    let middle = (low + result) div 2
    if limitAfter(pdf, middle, 1) == "":
      result = middle
    else:
      low = middle

block countedAnewForEachPage:
  # A viewer that turns the pages without end never meets the limit.
  let web = "<</S/URI/URI(http://a/" & "x".repeat(10_000) & ")>>"
  let pdf = fileWith("/Annots[" & "<</A 5 0 R>>".repeat(20) & "]", web)
  let least = leastBytes(pdf)
  doAssert least > 20 * 10_000, "the targets were not counted"
  doAssert limitAfter(pdf, least, 100) == ""
  doAssert limitAfter(pdf, least - 1, 1) == "maxTargetBytes"

block namedPlacesStayCounted:
  # Read once, they stay in memory: a later page has only what they leave.
  let
    large = "[4 0 R/Fit" & " 0".repeat(20_000) & "]"
    pdf = fileOf(
      [
        "<</Type/Catalog/Pages 2 0 R/Names<</Dests 6 0 R>>>>",
        "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 9 9]>>",
        "<</Type/Page/Annots[<</Dest(a)>>]>>",
        "<</Type/Page/Annots[<</Dest 5 0 R>>]>>",
        large,
        "<</Names[" & "(a)[4 0 R/Fit]".repeat(5_000) & "]>>",
      ]
    )

  proc limitOnSecond(bytes: int, isFirstAsked: bool): string =
    result = ""
    var r = openPdf(pdf, PdfLimits(maxTargetBytes: bytes))
    let pages = r.readPages
    var names = PdfNames()
    if isFirstAsked:
      discard r.annotations(pages, names, r.page(pages, 0))
    try:
      discard r.annotations(pages, names, r.page(pages, 1))
    except PdfLimitError as error:
      result = error.limit

  let least = leastBytes(pdf)
  doAssert limitOnSecond(least, isFirstAsked = false) == ""
  doAssert limitOnSecond(least, isFirstAsked = true) == "maxTargetBytes"

block inlineCounts:
  # 4000 numbers written in the page count like that array behind a reference.
  let points = "[" & "0 ".repeat(4000) & "]"
  let inline = fileWith("/Annots[<<" & Link & "/QuadPoints" & points & ">>]")
  let byRef = fileWith("/Annots[<<" & Link & "/QuadPoints 5 0 R>>]", points)
  doAssert limitAfter(inline, 2000, 1) == "maxTargetBytes",
    "the numbers in the page were not counted"
  doAssert limitAfter(byRef, 2000, 1) == "maxTargetBytes"

block arrayCountsOnce:
  # A referenced /Annots of one inline dictionary counts that dictionary once, inside
  # the array, not again as the entry. One reference of it counts the dictionary once.
  let fat = "<</Subtype/Stamp/Contents(" & "x".repeat(80_000) & ")>>"
  let inArray = fileWith("/Annots 5 0 R", "[" & fat & "]")
  let once = fileWith("/Annots[5 0 R]", fat)
  let arrayLeast = leastBytes(inArray)
  let onceLeast = leastBytes(once)
  doAssert arrayLeast < onceLeast + 40_000,
    "the inline dictionary was counted again: " & $arrayLeast & " against " & $onceLeast

block countedTwice:
  # The same dictionary named twice counts twice, once each time it is looked up. What
  # is bulky in it is nothing that the listing copies.
  let fat = "<</Subtype/Stamp/NM(" & "x".repeat(80_000) & ")>>"
  let once = fileWith("/Annots[5 0 R]", fat)
  let twice = fileWith("/Annots[5 0 R 5 0 R]", fat)
  let onceLeast = leastBytes(once)
  let twiceLeast = leastBytes(twice)
  let again = twiceLeast - onceLeast
  doAssert again > 60_000, "a second reference was not counted: " & $again
  doAssert again < 120_000, "a reference was counted again: " & $again

block listCounted:
  # A small page can name one large object without end.
  let large = "<</Subtype/Stamp/Contents(" & "x".repeat(100_000) & ")>>"
  let pdf = fileWith("/Annots[" & "5 0 R ".repeat(10_000) & "]", large)
  doAssert limitAfter(pdf, 100_000_000, 1) == "maxTargetBytes"
  # An empty one takes four bytes in the page, and far more in the list.
  let empty = fileWith("/Annots[" & "<<>>".repeat(100_000) & "]")
  doAssert limitAfter(empty, 10_000_000, 1) == "maxTargetBytes"
  doAssert limitAfter(empty, 100_000_000, 1) == ""

# Text, author, date and colour

func utf16(text: string): string =
  ## The hex string of an ASCII text in UTF-16BE.
  result = "<FEFF"
  for c in text:
    result.add "00" & toHex(ord(c), 2)
  result.add ">"

proc written(entry: string, objects: varargs[string]): Annotation =
  ## The only annotation of a page, a sound stamp with `entry`.
  result = one(Stamp & "/AP<</N 5 0 R>>" & entry, @[Look] & @objects)

proc isMended(entry: string, objects: varargs[string]): bool =
  anTextWrong in written(entry, objects).faults

block textsAsWritten:
  for (entry, text) in {
    "/Contents" & utf16("a b"): "a b",
    "/Contents(\xEF\xBB\xBFgr\xC3\xBC\xC3\x9F)": "gr\u00FC\u00DF",
    "/Contents(gr\xFC\xDF\\200)": "gr\u00FC\u00DF\u2022",
    "/Contents(a\\rb\\r\\nc\\nd)": "a\rb\r\nc\nd",
    "/Contents 6 0 R": "far",
    "/Contents 99 0 R": "",
    "": "",
  }:
    let found = written(entry, "(far)")
    doAssert found.contents == text, entry & " gave " & found.contents.escape
    doAssert found.faults == Sound, entry
    doAssert validateUtf8(found.contents) == -1

block textsWrong:
  # Half a pair in UTF-16 is mended, the rest of the text stays.
  let mended = written("/Contents<FEFF0061D800>")
  doAssert mended.contents == "a\uFFFD" and mended.faults == {anTextWrong}
  for entry in ["/Contents/name", "/Contents 7", "/Contents 5 0 R", "/T 7", "/M 7"]:
    let found = written(entry)
    doAssert found.faults == {anTextWrong}, entry
    doAssert found.contents == "" and found.author == "" and found.modified.text == ""

block authors:
  doAssert written("/T(Ann)").author == "Ann"
  for kind in ["Link", "Popup"]:
    let found = one("/Subtype/" & kind & Box & "/Border[0 0 0]/T(Ann)")
    doAssert found.author == "Ann" and found.faults == Sound, kind
  # The /T of a form field is the name of the field, which is no author.
  let field = one("/Subtype/Widget" & Box & "/AP<</N 5 0 R>>/T(name)", Look)
  doAssert field.author == "" and field.field == "name" and field.faults == Sound

block dates:
  let full = written("/M(D:20240315101112+02'00')").modified
  doAssert full.text == "D:20240315101112+02'00'"
  doAssert full.date.get.year == 2024 and full.date.get.offsetMinutes == some(120)
  let iso = written("/M(2024-05-01)")
  doAssert iso.modified.date.get.month == 5 and iso.faults == Sound
  let loose = written("/M(yesterday)")
  doAssert loose.modified.text == "yesterday" and loose.modified.date.isNone
  doAssert loose.faults == Sound
  doAssert written("/M 99 0 R").faults == Sound
  doAssert isMended("/M<FEFFD800>")

func rgb(red, green, blue: float64): Option[Rgb] =
  some(Rgb(red: red, green: green, blue: blue))

proc painted(space: ColorSpace, numbers: varargs[float64]): Option[Rgb] =
  var color = Rgb()
  doAssert space.toRgb(numbers, color)
  result = some(color)

block colors:
  for (entry, color) in {
    "": none(Rgb),
    "/C[]": none(Rgb),
    "/C 99 0 R": none(Rgb),
    "/C[0.5]": rgb(0.5, 0.5, 0.5),
    "/C[1 0 0.25]": rgb(1, 0, 0.25),
    "/C[6 0 R 0 0]": rgb(1, 0, 0),
    "/C[0 1 1 0]": painted(DeviceCmyk, 0.0, 1.0, 1.0, 0.0),
  }:
    let found = written(entry, "1")
    doAssert found.color == color, entry & " gave " & $found.color
    doAssert found.faults == Sound, entry

block colorsWrong:
  for entry in [
    "/C[0 1]", "/C[0 0 0 0 0]", "/C[2]", "/C[0 -0.1 0]", "/C[0 /a 0]", "/C/red", "/C 1"
  ]:
    let found = written(entry)
    doAssert found.color.isNone and found.faults == {anColorWrong}, entry

block longColorIsNotRead:
  # Each of its numbers is a reference to a large object, which reading would count.
  let pdf = fileWith(
    "/Annots[<<" & Stamp & "/C[" & "5 0 R ".repeat(100) & "]>>]",
    "(" & "x".repeat(100_000) & ")",
  )
  doAssert limitAfter(pdf, 1_000_000, 1) == ""

block textsCounted:
  # A decoded text is a new string, kept in the list beside what was looked up for it.
  for key in ["Contents", "T", "M"]:
    let pdf = fileWith(
      "/Annots[<<" & Stamp & "/" & key & " 5 0 R>>]", "(" & "x".repeat(100_000) & ")"
    )
    doAssert leastBytes(pdf) > 200_000, key

block oneTextForMany:
  # 10,000 annotations that each name one text of 1 MB would hold 10 GB.
  let pdf = fileWith(
    "/Annots[" & "<</Subtype/Text/Contents 5 0 R>>".repeat(10_000) & "]",
    "(" & "x".repeat(1_000_000) & ")",
  )
  doAssert limitAfter(pdf, 20_000_000, 1) == "maxTargetBytes"

block randomPages:
  # No Defect, and what is told stays usable.
  const Values = [
    "(a)", "<FEFF00>", "<FFFE61>", "(\xEF\xBB\xBF\xC3)", "(D:2024)", "(D:99999999)",
    "7", "-1.5", "/n", "null", "[]", "[0]", "[0 1]", "[1 0 1]", "[0 0 0 1]",
    "[5 0 R 6 0 R 99 0 R]", "[[0]]", "5 0 R", "6 0 R", "7 0 R", "<<>>", "true",
  ]
  var random = initRand(20240315)
  var faulty = 0
  for page in 1 .. 1000:
    var list = ""
    for _ in 0 ..< random.rand(5):
      list.add "<<" & random.sample(["", "/Subtype/Widget", "/Subtype/Text", Stamp])
      for key in ["Contents", "T", "M", "C"]:
        if random.rand(1) == 0:
          list.add "/" & key & " " & random.sample(Values)
      list.add ">>"
    var r = openPdf(fileWith("/Annots[" & list & "]", "5 0 R", Look, "(\xFE\xFF\xD8)"))
    let pages = r.readPages
    var names = PdfNames()
    for item in r.annotations(pages, names, r.page(pages, 0)):
      checkAnnotation(item)
      if anTextWrong in item.faults or anColorWrong in item.faults:
        inc faulty
  doAssert faulty > 100, "the pages are too tame: " & $faulty

block seedsOfFuzzing:
  # The checks of the fuzz target hold for its seeds, whole and cut anywhere.
  for seed in annotationSeeds():
    for size in 0 .. seed.len:
      checkAnnotations(seed[0 ..< size])
