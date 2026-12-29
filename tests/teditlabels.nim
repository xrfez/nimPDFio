## The labels of picked pages: each page of the saved file has the one that it had.
##
## Before `edit/labels.nim` the labels stayed at their positions, and all blocks but
## `withoutLabels` and `turned` failed.
##
## Each check was removed alone, and the case named beside it failed:
##   What is read: before the pages change, for their number (order); a tree that is a
##   dictionary, and none for a file without one (withoutLabels); the changed file and not
##   the old one (asTheyStand); a start held against the pages of its own range, a broken
##   prefix encoded anew (oddTrees).
##   What shares an entry: the same prefix, also of two ranges, and no number to compare
##   without a style (sharedEntries); the same style (oddTrees); the next number (order).
##   What is written: no style, number or empty prefix where the page has none (oddTrees,
##   sharedEntries); a long prefix once (longLabels); no tree for a file that has none
##   (withoutLabels).
##   Refusals: a catalog in the trailer (catalogInTrailer); all changes taken back
##   (takenBack).

import std/[assertions, importutils, json, os, osproc]
import std/[random, sequtils, strutils, tables, tempfiles, times]
import nimPDFio
import nimPDFio/edit/edit
from nimPDFio/textstring import encodeTextString
import ./fuzz/fdocpages

privateAccess(PdfEdit)

func labelled(count: int, labels: string, objects: varargs[string]): string =
  ## A file of `count` pages. `labels` are entries of the catalog, object 1, and the first
  ## of `objects` is number 3. The pages stand behind them. The tree has an empty
  ## `/Resources` that the pages inherit: qpdf 12 repairs a page that has none.
  let first = 3 + objects.len
  var kids = newStringOfCap(count * 10)
  for i in 0 ..< count:
    kids.add $(first + i) & " 0 R "
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R" & labels & ">>",
      "<</Type/Pages/MediaBox[0 0 9 9]/Resources<<>>/Count " & $count & "/Kids[" & kids &
        "]>>",
    ] & @objects & newSeqWith(count, "<</Type/Page/Parent 2 0 R>>")
  )

func nums(entries: string): string =
  "/PageLabels<</Nums[" & entries & "]>>"

proc save(e: var PdfEdit): string =
  result = ""
  for part in e.wholeFile:
    result.add part

proc labels(pdf: string, limits = PdfLimits()): seq[string] =
  var r = openPdf(pdf, limits)
  result = r.pageLabels(r.readPages).texts

proc entries(pdf: string): string =
  ## `/PageLabels` of a file as it is written, or nothing.
  var r = openPdf(pdf)
  let tree = r.resolve(r.catalog.dict.getOrDefault("PageLabels"))
  result = ""
  if tree.kind != pkNull:
    result.addPdf(tree)

proc picked(pdf: string, picks: openArray[int]): string =
  ## Saves these pages, whose labels have to be those of the old file, soundly written.
  let before = pdf.labels
  var e = editPdf(pdf)
  e.selectPages(picks)
  result = e.save
  var r = openPdf(result)
  let after = r.pageLabels(r.readPages).texts
  doAssert after == picks.mapIt(before[it]), $after & " from " & $before
  doAssert r.notes.len == 0, $r.notes

func rangesIn(pdf: string): int =
  ## The number of ranges in a saved file whose tree is flat.
  let start = pdf.find("/Nums")
  doAssert start >= 0
  result = pdf[start ..< pdf.find("]", start)].count("<<")

const Book = nums("0<</S/r>>4<</S/D>>8<</S/D/P(A-)/St 8>>")
  ## i to iv, 1 to 4, and from A-8 on.

block order:
  let pdf = labelled(12, Book)
  doAssert pdf.labels.join(" ") == "i ii iii iv 1 2 3 4 A-8 A-9 A-10 A-11"
  doAssert pdf.picked([5, 0]).labels == @["2", "i"]
  discard pdf.picked(toSeq(countdown(11, 0)))
  discard pdf.picked(toSeq(countup(0, 11, 2)))
  # A page twice has the same label twice.
  doAssert pdf.picked([8, 1, 8, 8]).labels == @["A-8", "ii", "A-8", "A-8"]

block sharedEntries:
  # Pages whose labels count on share one, also across two ranges of the old file.
  let pdf = labelled(12, Book)
  doAssert pdf.picked(toSeq(0 .. 11)).rangesIn == 3
  doAssert pdf.picked([1, 2, 3]).rangesIn == 1
  doAssert pdf.picked([9, 10, 1, 2]).rangesIn == 2
  doAssert pdf.picked([1, 3]).rangesIn == 2
  let split = nums("0<</S/D>>1<</S/D/St 2>>2<</S/D/St 3/P(x)>>3<</S/r/St 4>>")
  doAssert labelled(4, split).picked([0, 1, 2, 3]).rangesIn == 3
  # Without a number equal prefixes are enough.
  let covers = nums("0<</P(Cover)>>2<</P(Cover)/St 7>>")
  doAssert labelled(4, covers).picked([3, 0, 1]).rangesIn == 1

block withoutLabels:
  # None are made: the pages count from 1 again.
  for labels in ["", "/PageLabels null", "/PageLabels 99 0 R"]:
    var e = editPdf(labelled(3, labels))
    e.selectPages([2, 0])
    let saved = e.save
    doAssert saved.labels == @["1", "2"] and saved.entries == "", saved.entries

block oddTrees:
  # No entry for page 0, out of order, two for one page, a start of 0 and one below.
  discard labelled(5, nums("3<</S/r>>")).picked([4, 1, 3, 0])
  discard labelled(5, nums("3<</S/A>>0<</S/r>>")).picked([4, 1, 3, 0])
  discard labelled(3, nums("0<</S/A>>1<</S/r>>0<</S/D>>")).picked([2, 0, 1])
  discard labelled(4, nums("0<</S/D/P(p)/St 0>>")).picked([2, 0, 1])
  discard labelled(5, nums("0<</S/r/P(p)/St -2>>")).picked([4, 0, 3, 1])
  # A start below 1 is not written, nor an empty prefix, and an unknown style is none.
  let low = labelled(5, nums("0<</S/r/P(p)/St -2>>")).picked([0, 1, 2, 3])
  doAssert "/P" in low.entries and "/St" notin low.entries, low.entries
  let plain = labelled(2, nums("0<</S/D>>")).picked([0, 1]).entries
  doAssert plain == "<</Nums[0 <</S/D>>]>>", plain
  for wrong in ["/x", "(D)", "7"]:
    let saved = labelled(2, nums("0<</P(x)/S " & wrong & ">>")).picked([1, 0])
    doAssert "/S" notin saved.entries, saved.entries
  # Empty labels stay empty.
  doAssert labelled(3, nums("0<<>>1<</S/D>>")).picked([1, 0]).labels == @["1", ""]
  # Prefixes that are broken, a sound one in each encoding, and a wrong kind.
  for prefix in [
    "<FEFFD800>", "<FEFF4E2D00>", "<EFBBBFC3>", "<FFFE2D4E>", "<FEFF4E2D002D>",
    "<EFBBBFC3A92D>", "<E92D80>", "/x", "42",
  ]:
    discard labelled(3, nums("0<</S/D/P " & prefix & ">>")).picked([2, 0])
  # A number close to the end of what fits.
  let large = labelled(2, nums("0<</S/D/St 9223372036854775805>>"))
  doAssert large.picked([1, 0, 1]).labels[0] == "9223372036854775806"

block pastTheEnd:
  # A range past the last page labels nothing, and it does not do so in a longer file.
  let pdf = labelled(3, nums("3<</S/r>>"))
  doAssert pdf.picked([0, 1, 2, 0]).labels == @["1", "2", "3", "1"]

block longLabels:
  # The reader shows the plain number. What the file has is kept all the same.
  let long = PdfLimits(maxPageLabelBytes: 1_000_000)
  let prefix = "x".repeat(2000)
  for entry in ["/S/A/St 100000", "/S/D/P(" & prefix & ")"]:
    let pdf = labelled(3, nums("0<<" & entry & ">>"))
    let before = pdf.labels(long)
    doAssert before[2].len > 2000 and pdf.labels == @["1", "2", "3"]
    var e = editPdf(pdf)
    e.selectPages([2, 0])
    doAssert e.save.labels(long) == @[before[2], before[0]]
  # A long prefix is written once, however many ranges have it.
  let shared = "y".repeat(1000)
  let saved =
    labelled(200, nums("0<</S/D/P(" & shared & ")>>")).picked(toSeq(countdown(199, 0)))
  doAssert saved.count(shared) == 1 and saved.rangesIn == 200

block unreadable:
  # It stays as it is, with a note.
  for (tree, kept) in {
    "42": toPdf(42), "[/x]": toPdf(@[toPdf(PdfName("x"))]), "3 0 R": toPdf("x")
  }:
    var e = editPdf(labelled(3, "/PageLabels " & tree, "(x)"))
    e.selectPages([2, 0])
    doAssert e.notes.anyIt(it.what == nkPageLabelList), $e.notes
    let saved = e.save
    var r = openPdf(saved)
    let there = r.resolve(r.catalog.dict["PageLabels"])
    doAssert there == kept, $there

block circle:
  # The part that can be read counts.
  let pdf = labelled(
    3, "/PageLabels 3 0 R", "<</Kids[4 0 R 3 0 R]>>", "<</Nums[0<</S/r>>]/Kids[3 0 R]>>"
  )
  doAssert pdf.picked([2, 0]).labels == @["iii", "i"]

block asTheyStand:
  # The labels of an earlier pick, and those that a program has put.
  var e = editPdf(labelled(12, Book))
  e.selectPages([8, 5, 0])
  e.selectPages([2, 0, 1])
  doAssert e.save.labels == @["i", "A-8", "2"]
  e = editPdf(labelled(3, "/PageLabels 3 0 R", "<</Nums[0<</S/r>>]>>"))
  var range = initPdfDict(@{"S": toPdf(PdfName("A"))})
  let list = toPdf(@[toPdf(0), toPdf(range)])
  e.put(PdfRef(num: 3), toPdf(initPdfDict(@{"Nums": list})))
  e.selectPages([2, 0])
  doAssert e.save.labels == @["C", "A"]

block turned:
  # A turn that has to write the tree anew keeps the order, and so the labels.
  let pdf = labelled(3, Book).replace("/Kids[3 0 R 4 0 R", "/Kids[3 0 R 3 0 R")
  var e = editPdf(pdf)
  e.turnPages([0], turnRight)
  doAssert e.save.labels == @["i", "ii", "iii"]

block labelsLeadToPages:
  # A tree that hangs from a page which is removed, and one that is the page tree itself.
  let hanging = "<</Type/Page/Parent 2 0 R/Nums[0<</S/r>>]>>"
  let pdf = labelled(3, "/PageLabels 3 0 R").replace(
      "3 0 obj\n<</Type/Page/Parent 2 0 R>>", "3 0 obj\n" & hanging
    )
  discard pdf.picked([2, 1])
  discard labelled(2, "/PageLabels 2 0 R").picked([1, 0])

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

block catalogInTrailer:
  # A catalog in the trailer cannot change. Without labels nothing has to.
  var e = editPdf(labelled(3, Book).inTrailer)
  doAssert "page labels for a catalog that is written in the trailer" in
    refused(PdfUnsupportedError, e.selectPages([2, 0]))
  doAssert e.changed.len == 0 and e.pageCount == 3
  e = editPdf(labelled(3, "").inTrailer)
  e.selectPages([2, 0])
  doAssert e.save.labels == @["1", "2"]

block takenBack:
  # The labels read too much, before any change.
  let pdf =
    labelled(3, "/PageLabels 3 0 R", "<</Nums[0<</S/r/P(" & "x".repeat(999) & ")>>]>>")
  var e = editPdf(pdf, PdfLimits(maxTargetBytes: 500))
  doAssert "maxTargetBytes" in refused(PdfLimitError, e.selectPages([2, 0]))
  doAssert e.changed.len == 0 and e.pageCount == 3
  # The new tree finds no room when the pages are changed already. There is room for the
  # prefix, and none for the tree behind it. The inherited /Resources, copied into the
  # pages, is one object of its own.
  for room in [6, 7, 8]:
    e = editPdf(pdf, PdfLimits(maxObjects: room))
    doAssert "maxObjects" in refused(PdfLimitError, e.selectPages([2, 0]))
    doAssert e.changed.len == 0 and e.pageCount == 3
    doAssert e.save.labels == pdf.labels
  e = editPdf(pdf, PdfLimits(maxObjects: 9))
  e.selectPages([2, 0])

block many:
  # 100,000 pages: with one range, with one each, and with one each once they are picked.
  const Count = 100_000
  var each = newStringOfCap(Count * 30)
  for i in 0 ..< Count:
    each.add $i & "<</S/D/P(p)/St " & $(2 * i + 1) & ">>"
  let backwards = toSeq(countdown(Count - 1, 0))
  for (what, labels, picks) in [
    ("one range", nums("0<</S/D/St 5>>"), toSeq(0 ..< Count)),
    ("a range each", nums(each), backwards),
    ("one range backwards", nums("0<</S/r/P(p)>>"), backwards),
  ]:
    let pdf = labelled(Count, labels)
    let before = pdf.labels
    let start = cpuTime()
    var e = editPdf(pdf)
    e.selectPages(picks)
    let seconds = cpuTime() - start
    let after = e.save.labels
    for i, pick in picks:
      doAssert after[i] == before[pick]
    echo Count,
      " pages, ", what, ": picked in ", seconds.formatFloat(ffDecimal, 1), " s"
    doAssert seconds < 30, $seconds & " s"

# Random trees, against a model of this file's own and against qpdf.

type
  Range = object
    first: int
    style, prefix: string ## The style is a letter, or empty.
    start: int

  Label = tuple[style, prefix: string, number: int]

func labelOf(ranges: openArray[Range], page: int): Label =
  ## The last of the ranges that start nearest before the page.
  result = ("D", "", page + 1)
  var nearest = -1
  for one in ranges:
    if one.first <= page and one.first >= nearest:
      nearest = one.first
      result = (one.style, one.prefix, one.start + page - one.first)
  if result.style.len == 0 or result.number < 1:
    result = ("", result.prefix, 0)

func inFile(one: Range): string =
  result = $one.first & "<<"
  if one.style.len > 0:
    result.add "/S/" & one.style
  if one.prefix.len > 0:
    result.add "/P<" & encodeTextString(one.prefix).toHex & ">"
  if one.start != 1:
    result.add "/St " & $one.start
  result.add ">>"

proc randomFile(rand: var Rand, count: int, ranges: seq[Range]): string =
  ## The ranges in any order, flat or parted into kids.
  if rand.rand(1) == 0:
    result = labelled(count, nums(ranges.map(inFile).join))
  else:
    var kids: seq[string] = @[]
    var refs = ""
    for part in ranges.distribute(1 + rand.rand(ranges.len - 1)):
      kids.add "<</Nums[" & part.map(inFile).join & "]>>"
      refs.add $(kids.len + 2) & " 0 R "
    result = labelled(count, "/PageLabels<</Kids[" & refs & "]>>", kids)

proc output(tool: string, args: varargs[string]): string =
  let (text, status) = execCmdEx(quoteShellCommand(@[tool] & @args))
  doAssert status == 0, tool & ": " & text
  result = text

proc qpdfLabels(path: string, count: int): seq[Label] =
  var ranges: seq[Range] = @[]
  let said = output("qpdf", "--json=1", "--json-key=pagelabels", path)
  for item in parseJson(said)["pagelabels"]:
    let label = item["label"]
    var prefix = label{"/P"}.getStr
    if prefix.endsWith(" 0 R"):
      # A long one is an object of its own.
      let at = "--show-object=" & prefix.split(' ')[0]
      prefix = output("qpdf", at, path).strip(chars = {'(', ')', '\n'})
    ranges.add Range(
      first: item["index"].getInt,
      style: label{"/S"}.getStr.strip(trailing = false, chars = {'/'}),
      prefix: prefix,
      start: label{"/St"}.getInt(1),
    )
  result = toSeq(0 ..< count).mapIt(ranges.labelOf(it))

block randomTrees:
  var rand = initRand(23)
  let hasQpdf = findExe("qpdf").len > 0
  if not hasQpdf:
    doAssert not (defined(linux) and existsEnv("CI")), "qpdf is absent on Linux CI"
    echo "Skipping qpdf (absent)"
  let folder = createTempDir("labels", "")
  defer:
    removeDir(folder)
  let path = folder / "saved.pdf"
  for tree in 1 .. 300:
    let count = 1 + rand.rand(14)
    let ranges = newSeqWith(
      1 + rand.rand(5),
      Range(
        first: rand.rand(count + 2),
        style: rand.sample(["", "D", "R", "r", "A", "a"]),
        prefix: rand.sample(["", "", "A-", "Übersicht ", "中", "(\\", "p".repeat(70)]),
        start: rand.sample([1, 1, 1, 0, -3, 25, 3998, rand.rand(5000)]),
      ),
    )
    let picks = newSeqWith(1 + rand.rand(2 * count), rand.rand(count - 1))
    let saved = rand.randomFile(count, ranges).picked(picks)
    if hasQpdf:
      writeFile(path, saved)
      let checked = output("qpdf", "--check", path)
      doAssert "WARNING" notin checked, checked
      let shown = path.qpdfLabels(picks.len)
      doAssert shown == picks.mapIt(ranges.labelOf(it)), $tree & " " & $ranges
