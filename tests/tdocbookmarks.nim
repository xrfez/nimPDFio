## Before the module existed, importing it failed. Each line is one guard removed alone,
## and the case that failed first.
##
## removed own number of an object (bookmarks.nim:51): openOrClosed
## removed object used before (bookmarks.nim:52): circles
## removed reference that led to one used before (bookmarks.nim:61): circles
## removed way to nothing forgotten (bookmarks.nim:64): freedObjects
## removed damaged object caught (bookmarks.nim:59): noItems
## removed object beyond a limit caught (bookmarks.nim:59): objectBeyondALimit
## removed what is written in place counted (bookmarks.nim:44): nestedInPlace
## removed what is no dictionary noted (bookmarks.nim:66): noItems
## removed own number of a wrong entry (bookmarks.nim:72): titles
## removed title is a string (bookmarks.nim:78): openOrClosed
## removed note on unreadable bytes (bookmarks.nim:80): titles
## removed note on a title of another kind (bookmarks.nim:83): titles
## removed note on a wrong number (bookmarks.nim:91): openOrClosed
## removed /C is an array (bookmarks.nim:108): orderAndLevels
## removed three numbers in /C (bookmarks.nim:108): colors
## removed numbers from 0 to 1 (bookmarks.nim:116): colors
## removed note on a wrong colour (bookmarks.nim:120): colors
## removed component's number (bookmarks.nim:115): colors
## removed name of a target counted (bookmarks.nim:126): textsLimited
## removed file and place counted, each (bookmarks.nim:128): textsLimited
## removed address counted (bookmarks.nim:130): textsLimited
## removed command counted (bookmarks.nim:132): textsLimited
## removed program counted (bookmarks.nim:134): textsLimited
## removed /Count above 0 (bookmarks.nim:147): openOrClosed
## removed bookmark, title and target counted, each (bookmarks.nim:153): textsLimited
## removed null leads nowhere (bookmarks.nim:159): deepList
## removed maxDepth (bookmarks.nim:160): deepList
## removed root is a dictionary (bookmarks.nim:183): noList
## removed bookmark is a dictionary (bookmarks.nim:188): circles
## removed error of an unreadable object kept (reader.nim:553): oneObjectBehindManyReferences
## removed limit counts as null for `peek` (reader.nim:581): unreadableObjectReadOnce
## removed hop limit counts as null for `peek` (reader.nim:569): goodObjectsStayGood
## removed note at the first reference (reader.nim:572): goodObjectsStayGood
## removed look-up counted (nametree.nim:34): textsLimited
## added a `load` of what is looked up (nametree.nim:32): streamDataStaysInTheFile
##
## Following references by `lookUp` as well parsed one object for every bookmark that led
## to it: oneObjectBehindManyReferences. A walk that calls itself for each level ended in
## deepListOnASmallStack.
##
## Seen to fail, for how work grows, with loading every bookmark met again at every 64th one: longList.

import std/[assertions, importutils, options, os, osproc, strutils]
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/[bookmarks, pages, targets]
import nimPDFio/paint/color
import ./childoutput
import ./fuzz/fdocpages

func note(what: PdfNoteKind, num: int32): PdfNote =
  PdfNote(what: what, num: num)

func fileWith(outlines: string, objects: varargs[string]): string =
  ## Pages 0 to 2 are objects 3 to 5. The first of `objects` is number 6.
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R" & outlines & ">>",
      "<</Type/Pages/Kids[3 0 R 4 0 R 5 0 R]/Count 3/MediaBox[0 0 612 792]>>",
      "<</Type/Page/Parent 2 0 R>>", "<</Type/Page/Parent 2 0 R>>",
      "<</Type/Page/Parent 2 0 R>>",
    ] & @objects
  )

func listed(objects: varargs[string]): string =
  ## A file whose list begins with the first of `objects`, number 7.
  fileWith("/Outlines 6 0 R", @["<</First 7 0 R>>"] & @objects)

func item(title: string, entries = ""): string =
  "<</Title(" & title & ")" & entries & ">>"

proc read(pdf: string, limits = PdfLimits()): (seq[Bookmark], seq[PdfNote]) =
  var r = openPdf(pdf, limits)
  let pages = r.readPages
  let list = r.bookmarks(pages)
  result = (list, r.notes)

proc allocations(pdf: string, limits = PdfLimits()): int =
  ## How many allocations listing the bookmarks takes, once the file is open.
  privateAccess(AllocStats)
  var r = openPdf(pdf, limits)
  let pages = r.readPages
  let before = getAllocStats()
  discard r.bookmarks(pages)
  result = (getAllocStats() - before).allocCount

func told(list: seq[Bookmark]): string =
  ## The titles, each after as many dots as it is levels deep.
  var lines: seq[string] = @[]
  for bookmark in list:
    lines.add ".".repeat(bookmark.level) & bookmark.title
  result = lines.join(" ")

proc check(
    pdf, expected: string, notes: openArray[PdfNote] = [], limits = PdfLimits()
) =
  let (list, noted) = read(pdf, limits)
  doAssert told(list) == expected, "listed: " & told(list)
  doAssert noted == @notes, "noted: " & $noted

proc only(entries: string, notes: openArray[PdfNote] = []): Bookmark =
  ## Reads the only bookmark of a file, object 7. Object 8 is the number 42, 9 is a color,
  ## 10 a title and 11 a style.
  let pdf = listed("<<" & entries & ">>", "42", "[1 0 8 0 R]", "(far)", "3")
  let (list, noted) = read(pdf)
  doAssert list.len == 1, entries & " gave " & $list.len & " bookmarks"
  doAssert noted == @notes, entries & " noted: " & $noted
  result = list[0]

const EntryWrong = note(nkBookmarkEntry, 7)

block orderAndLevels:
  let pdf = listed(
    item("A", "/First 8 0 R/Next 10 0 R"),
    item("B", "/Next 9 0 R"),
    item("C", "/First 11 0 R"),
    item("D", "/First 12 0 R"),
    item("E"),
    item("F"),
  )
  check(pdf, "A .B .C ..E D .F")

block otherLinksDoNotMatter:
  # /Last, /Prev, /Parent and /Type are wrong here, and missing above.
  let pdf = fileWith(
    "/Outlines 6 0 R",
    "<</Type/Font/First 7 0 R/Last 99 0 R/Count -4>>",
    item("A", "/Type 3/Parent 8 0 R/Prev 7 0 R/Last 7 0 R/Next 8 0 R"),
    item("B", "/Parent(x)/Prev 42/Last[]"),
  )
  check(pdf, "A B")

block circles:
  proc check(pdf, expected: string, repeated: int32) =
    # Without the check for a circle the limit ends the list.
    check(
      pdf,
      expected,
      [note(nkBookmarkRepeated, repeated)],
      PdfLimits(maxTargetBytes: 100_000),
    )

  # /Next to an earlier one, to itself and to the parent; /First to the parent.
  check(listed(item("A", "/Next 8 0 R"), item("B", "/Next 7 0 R")), "A B", 7)
  check(listed(item("A", "/Next 7 0 R")), "A", 7)
  for entry in ["/Next", "/First"]:
    check(
      listed(
        item("A", "/Next 8 0 R"),
        item("B", "/First 9 0 R/Next 10 0 R"),
        item("C", entry & " 8 0 R"),
        item("D"),
      ),
      "A B .C D",
      8,
    )
  # To the root, and through a second reference.
  check(listed(item("A", "/First 6 0 R")), "A", 6)
  check(listed(item("A", "/Next 8 0 R"), "7 0 R"), "A", 7)
  # Two entries lead there by one reference, which was then used before as well.
  check(
    listed(item("A", "/First 8 0 R/Next 8 0 R"), "7 0 R"),
    "A",
    [note(nkBookmarkRepeated, 7), note(nkBookmarkRepeated, 8)],
  )

block openOrClosed:
  for (entries, isOpen) in {
    "/Count 1": true,
    "/Count 99": true,
    "/Count 11 0 R": true,
    "/Count -1": false,
    "/Count 0": false,
    "": false,
  }:
    doAssert only(entries).isOpen == isOpen, entries
  doAssert not only("/Count(5)", [EntryWrong]).isOpen
  doAssert not only("/Count 0.5", [EntryWrong]).isOpen

block titles:
  for (entries, title) in {
    "": "",
    "/Title null": "",
    "/Title()": "",
    "/Title<FEFF00E94E2D>": "é中",
    "/Title<FFFEE9002D4E>": "é中",
    "/Title<EFBBBFC3A9E4B8AD>": "é中",
    "/Title<E9>": "é",
    "/Title 10 0 R": "far",
    "/Title(a\\r\\nb\\tc\\rd)": "a\r\nb\tc\rd",
    "/Title<FEFF0061000D000A0062>": "a\r\nb",
  }:
    doAssert only(entries).title == title, entries
  doAssert only("/Title/Name", [EntryWrong]).title == ""
  # The note is about the object that is wrong.
  doAssert only("/Title 8 0 R", [note(nkBookmarkEntry, 8)]).title == ""
  doAssert only("/Title<FEFF0061D800>", [EntryWrong]).title == "a\uFFFD"

block noItems:
  # What follows one of these cannot be reached, and the rest of the list goes on.
  func file(third: string): string =
    listed(
      item("A", "/First 8 0 R/Next 10 0 R"),
      item("B", "/Next " & third),
      "42",
      item("C"),
      "[1 2]",
      "[",
      "<</Length 3>>\nstream\nabc\nendstream",
    )

  for nothing in ["null", "99 0 R", "9 1 R"]:
    check(file(nothing), "A .B C")
  check(file("42"), "A .B C", [note(nkBookmarkList, 8)])
  check(file("9 0 R"), "A .B C", [note(nkBookmarkList, 9)])
  check(file("11 0 R"), "A .B C", [note(nkBookmarkList, 11)])
  check(file("12 0 R"), "A .B C", [note(nkObjectUnreadable, 12)])
  check(file("13 0 R"), "A .B C", [note(nkBookmarkList, 13)])

block freedObjects:
  # Object 8 is freed by the table. Two bookmarks lead to it, which is no circle.
  let whole =
    listed(item("A", "/First 8 0 R/Next 9 0 R"), item("X"), item("B", "/First 8 0 R"))
  let row = whole.find("0000000000 65535 f")
  let start = row + 8 * 20
  let freed = whole[0 ..< start] & "0000000000 00001 f" & whole[start + 18 .. ^1]
  check(whole, "A .X B", [note(nkBookmarkRepeated, 8)])
  check(freed, "A B")
  # The same through another object, which is one for both or each has its own.
  for second in ["9 0 R", "10 0 R"]:
    check(
      listed(
        item("A", "/First 9 0 R/Next 8 0 R"),
        item("B", "/First " & second),
        "99 0 R",
        "99 0 R",
      ),
      "A B",
    )

block objectBeyondALimit:
  check(
    listed(item("A", "/First 8 0 R/Next 9 0 R"), item("too long a title"), item("B")),
    "A B",
    [note(nkObjectUnreadable, 8)],
    PdfLimits(maxStringBytes: 4),
  )

block writtenInPlace:
  let pdf = fileWith(
    "/Outlines<</First<</Title(A)/First<</Title 5/Next " & item("C") &
      ">>/Next 6 0 R>>>>",
    item("B"),
  )
  check(pdf, "A . .C B", [note(nkBookmarkEntry, 1)])
  # No object has the number 0, and what is written in place has none either.
  check(listed("<</Title(A)/First 0 0 R/Next" & item("B") & ">>"), "A B")

block brokenTargets:
  let pdf = listed(
    item("A", "/Dest[99 0 R/Fit]/Next 8 0 R"),
    item("B", "/Dest(none)/Next 9 0 R"),
    item("C", "/A 42/Next 10 0 R"),
    item("D", "/Dest[5 0 R/Fit]/Next 11 0 R"),
    item("E", "/A<</S/URI/URI(http://a.test/)>>/Next 12 0 R"),
    item("F"),
  )
  let (list, notes) = read(pdf)
  doAssert told(list) == "A B C D E F"
  doAssert notes.len == 0
  doAssert list[0].target.kind == tgPage and list[0].target.page.isNone
  doAssert list[0].target.faults == {tfPageGone}
  doAssert list[1].target.kind == tgNone and list[1].target.faults == {tfNameUnknown}
  doAssert list[2].target.kind == tgNone and list[2].target.faults == {tfActionWrong}
  doAssert list[3].target.page == some(2)
  doAssert list[4].target.address == "http://a.test/"
  doAssert list[5].target.kind == tgNone and list[5].target.faults == {}

block colors:
  func rgb(red, green, blue: float64): Option[Rgb] =
    some(Rgb(red: red, green: green, blue: blue))

  doAssert only("/C[1 0 0]").color == rgb(1, 0, 0)
  doAssert only("/C[0.25 0.5 1.0]").color == rgb(0.25, 0.5, 1)
  doAssert only("").color.isNone
  for entries in [
    "/C[1.01 0 0]", "/C[0 0 -0.5]", "/C[0 0]", "/C[0 0 0 0]", "/C[]", "/C[0 0/a]",
    "/C 1", "/C[0 null 0]",
  ]:
    doAssert only(entries, [EntryWrong]).color.isNone, entries
  # An array of its own, whose last number is 42: the note is that component.
  doAssert only("/C 9 0 R", [note(nkBookmarkEntry, 8)]).color.isNone
  doAssert only("/C[1 0 8 0 R]", [note(nkBookmarkEntry, 8)]).color.isNone

block styles:
  for (entries, italic, bold) in [
    ("", false, false),
    ("/F 0", false, false),
    ("/F 1", true, false),
    ("/F 2", false, true),
    ("/F 11 0 R", true, true),
    ("/F 4", false, false),
  ]:
    let bookmark = only(entries)
    doAssert (bookmark.italic, bookmark.bold) == (italic, bold), entries
  for entries in ["/F 1.5", "/F(3)", "/F/Bold"]:
    let bookmark = only(entries, [EntryWrong])
    doAssert not bookmark.italic and not bookmark.bold, entries

block noList:
  check(fileWith(""), "")
  check(fileWith("/Outlines null"), "")
  check(fileWith("/Outlines 99 0 R"), "")
  check(fileWith("/Outlines 6 0 R", "<</Count 0>>"), "")
  check(fileWith("/Outlines 42"), "", [note(nkBookmarkList, 1)])
  check(fileWith("/Outlines 6 0 R", "[7 0 R]"), "", [note(nkBookmarkList, 6)])

const Levels = 100_000

proc deepFile(): string =
  ## Each bookmark stands below the one before. The first one has another beside it, and
  ## so has the last one that is read by default.
  var items: seq[string] = @[]
  for i in 0 ..< Levels:
    var entries = "/First " & $(i + 8) & " 0 R"
    if i == 0:
      entries.add "/Next " & $(Levels + 8) & " 0 R"
    elif i == MaxPdfDepth - 1:
      entries.add "/Next " & $(Levels + 9) & " 0 R"
    items.add item($i, entries)
  items.add item("last")
  items.add item("beside the first")
  items.add item("beside a deep one")
  result = listed(items)

block deepList:
  let (list, notes) = read(deepFile())
  doAssert list.len == MaxPdfDepth + 2
  for i in 0 ..< MaxPdfDepth:
    doAssert list[i].level == i and list[i].title == $i
  doAssert list[^2].title == "beside a deep one" and list[^2].level == MaxPdfDepth - 1
  doAssert list[^1].title == "beside the first" and list[^1].level == 0
  # The bookmark whose /First was left out.
  doAssert notes == @[note(nkBookmarkDepth, 7 + MaxPdfDepth - 1)]
  check(
    listed(item("A", "/First 8 0 R"), item("B", "/First null")),
    "A .B",
    limits = PdfLimits(maxDepth: 2),
  )

proc readWholeDepth(count: ptr int) {.thread.} =
  {.cast(gcsafe).}:
    let (list, notes) = read(deepFile(), PdfLimits(maxDepth: Levels + 1))
    if notes.len == 0 and list[^3].level == Levels:
      count[] = list.len

block deepListOnASmallStack:
  # A thread of Nim has a stack of 2 MB: 20 bytes for each level.
  var count = 0
  var thread: Thread[ptr int]
  createThread(thread, readWholeDepth, addr count)
  joinThread(thread)
  doAssert count == Levels + 3

func longListFile(count: int): string =
  ## A list whose every bookmark has all the entries that a program writes.
  var items = newSeqOfCap[string](count)
  for i in 0 ..< count:
    var entries =
      "/Parent 6 0 R/Count 0/Dest[" & $(i mod 3 + 3) & " 0 R/XYZ null 700 null]"
    if i > 0:
      entries.add "/Prev " & $(i + 6) & " 0 R"
    if i < count - 1:
      entries.add "/Next " & $(i + 8) & " 0 R"
    items.add item("Sheet " & $i, entries)
  result = listed(items)

block longList:
  const Count = 50_000
  # Eight times the bookmarks take at most eight times the allocations. Reading the list
  # again for each bookmark would take some 64 times.
  let few = allocations(longListFile(Count div 8))
  let many = allocations(longListFile(Count))
  doAssert many <= 8 * few + 100,
    "the list was read more than once: " & $few & ", then " & $many
  let pdf = longListFile(Count)
  # A twentieth of a million fits into a twentieth of the default.
  let (list, notes) =
    read(pdf, PdfLimits(maxTargetBytes: PdfLimits().maxTargetBytes div 20))
  doAssert list.len == Count and notes.len == 0
  for i in 0 ..< Count:
    doAssert list[i].title == "Sheet " & $i and list[i].target.page == some(i mod 3)

proc limited(pdf: string, bytes: int) =
  var limit = ""
  try:
    discard read(pdf, PdfLimits(maxTargetBytes: bytes))
  except PdfLimitError as error:
    limit = error.limit
  doAssert limit == "maxTargetBytes", "the list was read without a limit"

func chain(count: int, entries: string, others: varargs[string]): string =
  ## `count` bookmarks with the same entries. The first of `others` is object 7 + count.
  ## For each bookmark `#` is a reference to another of them.
  var items: seq[string] = @[]
  for i in 0 ..< count:
    let next =
      if i < count - 1:
        "/Next " & $(i + 8) & " 0 R"
      else:
        ""
    items.add "<<" & entries.replace("#", $(i + 7 + count) & " 0 R") & next & ">>"
  result = listed(items & @others)

block textsLimited:
  # In a packed object stream such texts take next to nothing of the file.
  let long = "x".repeat(100_000)
  limited(chain(20, "/Title(" & long & ")"), 1_000_000)
  limited(chain(20, "/Dest(" & long & ")"), 1_000_000)
  limited(chain(20, "/A<</S/URI/URI(http://" & long & ")>>"), 1_000_000)
  limited(chain(20, "/A<</S/Named/N(" & long & ")>>"), 1_000_000)
  limited(chain(20, "/A<</S/Launch/F(" & long & ")>>"), 1_000_000)
  limited(chain(20, "/A<</S/GoToR/F(" & long & ")/D[0/Fit]>>"), 1_000_000)
  limited(chain(20, "/A<</S/GoToR/F(f)/D(" & long & ")>>"), 1_000_000)
  # One long title named by all.
  limited(chain(20, "/Title 27 0 R", "(" & long & ")"), 1_000_000)
  # One large object that is no title, named by all: only looking it up is counted.
  limited(chain(20, "/Title 27 0 R", "[" & "0 ".repeat(100_000) & "]"), 1_000_000)
  # Bookmarks without any text.
  limited(chain(1000, ""), 1000 * sizeof(Bookmark) - 1)

block oneObjectBehindManyReferences:
  # Each bookmark has a reference of its own to the same object, which is loaded once:
  # loading it takes an allocation for each of its strings.
  const
    Count = 300
    Large = 7 + 2 * Count
    Strings = 2000
  proc check(before, after: string, listed: int, notes: openArray[PdfNote]) =
    func file(strings: int): string =
      var own: seq[string] = @[]
      for i in 0 ..< Count:
        own.add $Large & " 0 R"
      own.add before & "(x)".repeat(strings) & after
      chain(Count, "/First #", own)

    let (list, noted) = read(file(Strings))
    doAssert list.len == listed
    doAssert noted == @notes, "noted: " & $noted
    # Parsed, kept and handed out: three copies of the strings at most.
    let loads = (allocations(file(Strings)) - allocations(file(0))) div Strings
    doAssert loads <= 3, "the object was loaded for every bookmark: " & $loads

  check("[", "<<", Count, [note(nkObjectUnreadable, Large)])
  check("[", "]", Count, [note(nkBookmarkList, Large), note(nkBookmarkRepeated, Large)])
  check("<</K[", "]>>", Count + 1, [note(nkBookmarkRepeated, Large)])

block nestedInPlace:
  # What is written in place is copied once for each level that it stands in.
  var nested = item("x".repeat(100_000))
  for _ in 0 ..< 30:
    nested = "<</Next" & nested & ">>"
  limited(fileWith("/Outlines<</First" & nested & ">>"), 1_000_000)

block unreadableObjectReadOnce:
  # Every bookmark has a reference of its own that leads to one object, which breaks off
  # or passes a limit after `Strings` strings: reading it takes that many allocations.
  const Strings = 2000
  proc parses(count: int, entries, ending: string, limits = PdfLimits()): int =
    func file(strings: int): string =
      var own: seq[string] = @[]
      for i in 0 ..< count:
        own.add $(7 + 2 * count) & " 0 R"
      own.add "[" & "(x)".repeat(strings) & ending
      chain(count, entries, own)

    result =
      (allocations(file(Strings), limits) - allocations(file(0), limits)) div Strings

  for entries in [
    "/Title #", "/Dest #", "/C #", "/C[0 # 1]", "/A #", "/A<</S/GoTo/D #>>",
    "/A<</S/URI/URI #>>", "/F #", "/Count #", "/First #",
  ]:
    let damaged = parses(8, entries, "<<")
    doAssert damaged == 1,
      entries & ": a damaged object was read " & $damaged & " times"
    let large = parses(8, entries, "(too long)]", PdfLimits(maxStringBytes: 4))
    doAssert large == 1, entries & ": a too large object was read " & $large & " times"
  doAssert parses(2000, "/Title #", "<<") == 1

  # What is listed and noted: the object by its own number, once.
  const Count = 8
  let damaged = int32(7 + 2 * Count)
  var own: seq[string] = @[]
  for i in 0 ..< Count:
    own.add $damaged & " 0 R"
  for (broken, limits) in [
    ("[(x)<<", PdfLimits()), ("(too long)", PdfLimits(maxStringBytes: 4))
  ]:
    let (list, notes) = read(chain(Count, "/Title #", own & @[broken]), limits)
    doAssert list.len == Count
    for bookmark in list:
      doAssert bookmark.title == ""
    doAssert notes == @[note(nkObjectUnreadable, damaged)], "noted: " & $notes
  # A chain that ends at nothing: missing and null add no note.
  let gone = chain(2, "/Title #", @["11 0 R", "11 0 R"])
  let ended = chain(2, "/Title #", @["11 0 R", "11 0 R", "null"])
  let (quiet, quietNotes) = read(gone)
  let (empty, emptyNotes) = read(ended)
  doAssert quiet.len == 2 and quiet[0].title == "" and quiet[1].title == ""
  doAssert empty.len == 2 and empty[0].title == "" and empty[1].title == ""
  doAssert quietNotes.len == 0 and emptyNotes.len == 0

block streamDataStaysInTheFile:
  # Every title names one object. A stream takes no more allocations than a dictionary
  # with the same entries: its data is copied for none of them.
  const Count = 50
  func file(title: string): string =
    chain(Count, "/Title " & $(7 + Count) & " 0 R", title)

  let stream = "<</K(v)/Length 4000>>\nstream\n" & "x".repeat(4000) & "\nendstream"
  let copies = allocations(file(stream)) - allocations(file("<</K(v)>>"))
  doAssert abs(copies) < Count div 2, "the data of a stream was copied: " & $copies
  let (list, notes) = read(file(stream))
  doAssert list.len == Count
  doAssert notes == @[note(nkBookmarkEntry, 7 + Count)], "noted: " & $notes

block goodObjectsStayGood:
  # Objects 9 to 48 are references, each to the next, and 49 is a title. From 9 that is
  # more than maxReferenceHops, from 29 it is not.
  var objects = @["<</Title 9 0 R/Next 8 0 R>>", "<</Title 29 0 R>>"]
  for num in 9 .. 48:
    objects.add $(num + 1) & " 0 R"
  objects.add "(far)"
  check(listed(objects), " far", [note(nkObjectUnreadable, 9)])
  # The table lacks object 10, a title, and the entry of bookmark 8 leads to it, until
  # that has the file scanned. Before, the title is not there by way of object 9; after,
  # it is.
  let whole =
    listed("<</Title 9 0 R/Next 8 0 R>>", "<</Title 10 0 R>>", "10 0 R", "(found)")
  let row = whole.find("0000000000 65535 f")
  var wrong = whole[0 ..< row + 10 * 20] & whole[row + 11 * 20 .. ^1]
  wrong[row + 8 * 20 ..< row + 8 * 20 + 10] =
    whole[row + 10 * 20 ..< row + 10 * 20 + 10]
  check(
    wrong.replace("xref\n0 11\n", "xref\n0 10\n"),
    " found",
    [note(nkRebuiltMisplaced, 0)],
  )

block withoutCatalog:
  # The pages are of another file, as this one has none.
  var whole = openPdf(fileWith(""))
  let pages = whole.readPages
  var r = openPdf(fileOf(["42"]))
  doAssertRaises PdfSyntaxError:
    discard r.bookmarks(pages)

const Sound = [
  item(
    "Überblick",
    "/Count 2/First 8 0 R/Next 10 0 R/Last 9 0 R/Parent 6 0 R/Dest[3 0 R/Fit]",
  ),
  item("Sheet 1", "/Next 9 0 R/Parent 7 0 R/Dest[4 0 R/Fit]"),
  item("Sheet 2", "/Prev 8 0 R/Parent 7 0 R/Dest[5 0 R/Fit]"),
  item(
    "Anhang",
    "/Count -1/First 11 0 R/Last 11 0 R/Prev 7 0 R/Parent 6 0 R/Dest[5 0 R/Fit]",
  ),
  item("Legend", "/Parent 10 0 R/Dest[3 0 R/Fit]"),
]

proc soundFile(): string =
  var objects = @["<</Type/Outlines/First 7 0 R/Last 10 0 R/Count 4>>"]
  for text in Sound:
    # This source is UTF-8, which a title tells by a mark.
    objects.add text.replace("/Title(", "/Title(\xEF\xBB\xBF")
  result = fileWith("/Outlines 6 0 R", objects)

block sameAsMutool:
  ## Each line of `mutool show FILE outline` is a sign for what stands below (`-` open,
  ## `+` closed, `|` nothing), a tab for each level and one more, the title in quotes, a
  ## tab and `#page=` with the page from 1.
  let (list, notes) = read(soundFile())
  doAssert notes.len == 0
  var lines: seq[string] = @[]
  for i, bookmark in list:
    let sign =
      if i == list.high or list[i + 1].level <= bookmark.level:
        "|"
      elif bookmark.isOpen:
        "-"
      else:
        "+"
    lines.add sign & "\t".repeat(bookmark.level + 1) & '"' & bookmark.title &
      "\"\t#page=" & $(bookmark.target.page.get + 1)
  doAssert lines ==
    @[
      "-\t\"Überblick\"\t#page=1", "|\t\t\"Sheet 1\"\t#page=2",
      "|\t\t\"Sheet 2\"\t#page=3", "+\t\"Anhang\"\t#page=3", "|\t\t\"Legend\"\t#page=1",
    ]
  let tool = findExe("mutool")
  if tool.len == 0:
    echo "Skipping MuPDF's mutool (absent)"
  else:
    let path = getTempDir() / "tdocbookmarks.pdf"
    writeFile(path, soundFile())
    let process = startProcess(tool, args = ["show", path, "outline"], options = {})
    let output = process.outputStream.readToEnd()
    doAssert process.waitForExit() == 0
    process.close()
    removeFile(path)
    var shown: seq[string] = @[]
    for line in output.strip(leading = false).splitLines:
      shown.add line.split('&')[0]
    doAssert shown == lines, "mutool shows: " & output

block cutAnywhere:
  # Only a PDF error may stop the reading, wherever the file ends or a byte is wrong.
  let whole = soundFile()
  proc readAny(pdf: string) =
    try:
      discard read(pdf)
    except PdfError:
      discard

  for size in 0 .. whole.len:
    readAny(whole[0 ..< size])
  for i in 0 ..< whole.len:
    for wrong in ['\0', '0', '9', '/', '<', '[']:
      var other = whole
      other[i] = wrong
      readAny(other)
