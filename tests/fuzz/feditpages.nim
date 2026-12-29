## Picks and turns pages of a file whose objects the fuzzer writes, saves it and reads it
## again, with the labels of its pages and its bookmarks.
##
## Build and run it with `nim fuzz feditpages`.
## Fuzz settings: release, max_len=4096, timeout=5

import std/[options, sequtils, strutils]
import nimPDFio
from nimPDFio/doc/pages as pagetree import leaves
import ./fdocpages

const
  Separator = "\n\xFF\n" ## Between the bodies of objects in the fuzzer's input.
  Limits = PdfLimits(maxPages: 200)
  Everything = {low(SaveLoss) .. high(SaveLoss)}

func editSeeds*(): seq[string] =
  ## Bodies of the objects of small files, as the fuzzer's input holds them.
  result = pageSeeds()
  result.add [
    "<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[7 0 R]>>/StructTreeRoot 8 0 R>>",
    "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox 6 0 R/Rotate 90>>",
    "<</Type/Pages/Kids[5 0 R]/Count 1/Rotate 45/Resources<</Font<<>>>>>>",
    "<</Type/Page/Contents 9 0 R/Annots[7 0 R]/Rotate 30>>", "<</Type/Page>>",
    "[0 0 200 60]", "<</Subtype/Widget/P 4 0 R/V(a)>>", "<</K<</Pg 4 0 R>>>>",
    "<</Length 5>>stream\nBT ET\nendstream",
  ].join(Separator)
  result.add [
    "<</Type/Catalog/Pages 2 0 R/Threads[3 0 R]>>", "<</Type/Page/MediaBox[0 0 9 9]>>",
    "<</F<</P 2 0 R/R[0 0 1 1]>>>>",
  ].join(Separator)

  # Labels that all can be shown, by a tree with kids.
  result.add [
    "<</Type/Catalog/Pages 2 0 R/PageLabels 3 0 R>>",
    "<</Type/Pages/Kids[4 0 R 5 0 R 6 0 R]/Count 3/MediaBox[0 0 9 9]>>",
    "<</Kids[7 0 R<</Nums[0<</S/r>>]>>]>>", "<</Type/Page>>", "<</Type/Page>>",
    "<</Type/Page>>", "<</Nums[2<</S/D/P(A-)/St 8>>1<</S/A/St 0/P<FEFFD800>>>]>>",
  ].join(Separator)

  # Chapters with sections, whose places are an array, a number, a name and an action.
  result.add [
    "<</Type/Catalog/Pages 2 0 R/Outlines 6 0 R/Dests<</b[4 0 R/Fit]>>>>",
    "<</Type/Pages/Kids[3 0 R 4 0 R 5 0 R]/Count 3/MediaBox[0 0 9 9]>>",
    "<</Type/Page>>", "<</Type/Page>>", "<</Type/Page>>",
    "<</First 7 0 R/Last 9 0 R/Count 3>>",
    "<</Title(A)/Dest[3 0 R/Fit]/First 8 0 R/Last 8 0 R/Count 1/Next 9 0 R>>",
    "<</Title(B)/Dest/b/Next 7 0 R>>",
    "<</Title(C)/A<</S/GoTo/D[2/XYZ 1 2 3]>>/First<</Title(D)/Dest[1/FitH 5]>>/Count -1>>",
  ].join(Separator)

func isSame(pages: PdfPages, a, b: int): bool =
  ## Checks whether two places in the list of pages hold the same page.
  a == b or (pages.leaves[a].id.num != 0 and pages.leaves[a].id == pages.leaves[b].id)

proc leftOf*(
    before: seq[Bookmark], pages: PdfPages, picks: openArray[int]
): tuple[list: seq[Bookmark], lost: LostBookmarks] =
  ## What picking these of `pages` has to make of a list of bookmarks. `isOpen` is false
  ## for one that has none below it, as the file need not say it there.
  result = (@[], LostBookmarks())
  for i in countdown(before.high, 0):
    var left = before[i]
    var isGone = false
    if left.target.kind == tgPage and left.target.page.isSome:
      var position = -1
      for at, pick in picks:
        if position < 0 and pages.isSame(pick, left.target.page.get):
          position = at
      isGone = position < 0
      if isGone:
        left.target = Target(kind: tgNone)
      else:
        left.target.page = some(position)
    # Those that stay among the ones below it are the first of the list by now.
    let hasMore = result.list.len > 0 and result.list[0].level > left.level
    left.isOpen = left.isOpen and hasMore
    if isGone and not hasMore:
      inc result.lost.removed
    else:
      result.lost.leadNowhere += ord(isGone)
      result.list.insert(left, 0)

func told*(list: openArray[Bookmark]): seq[string] =
  ## Everything of the bookmarks, but for the faults of a place, which can be mended, and
  ## the state of one that has none below it.
  result = @[]
  for i, bookmark in list:
    var one = bookmark
    if one.target.kind == tgPage:
      one.target.faults = {}
    let hasMore = i < list.high and list[i + 1].level > one.level
    let isOpen = one.isOpen and hasMore
    result.add ".".repeat(one.level) & one.title & " " & $isOpen & $one.bold &
      $one.italic & $one.color & " " & (
      if one.target.kind == tgPage: $one.target.page & $one.target.place
      else: $one.target
    )

proc savedWith(
    file: string, picks: openArray[int], lost: var LostBookmarks
): Option[string] {.raises: [].} =
  ## The new file, or none when something is refused.
  try:
    var e = editPdf(file, Limits)
    lost = e.selectPages(picks)
    doAssert e.pageCount == picks.len, "other pages than picked"
    var saved = ""
    for part in e.wholeFile(Everything):
      saved.add part
    result = some(saved)
  except PdfError:
    result = none(string)

proc savedTurned(file: string, picks: openArray[int]): Option[string] {.raises: [].} =
  ## The same with these pages turned a quarter.
  try:
    var e = editPdf(file, Limits)
    e.turnPages(picks, turnRight)
    var saved = ""
    for part in e.wholeFile(Everything):
      saved.add part
    result = some(saved)
  except PdfError:
    result = none(string)

proc savedPlain(file: string): Option[string] {.raises: [].} =
  ## The new file with nothing changed.
  try:
    var e = editPdf(file, Limits)
    var saved = ""
    for part in e.wholeFile(Everything):
      saved.add part
    result = some(saved)
  except PdfError:
    result = none(string)

proc countOf(file: string): int {.raises: [].} =
  try:
    var e = editPdf(file, Limits)
    result = e.pageCount
  except PdfError:
    result = 0

proc pagesOf(file: string): seq[Option[PdfPage]] {.raises: [].} =
  ## Every page by the rules of the reader, or none for one that it refuses.
  result = @[]
  try:
    var r = openPdf(file, Limits)
    let pages = r.readPages
    for i in 0 ..< pages.pageCount:
      try:
        result.add some(r.page(pages, i))
      except PdfError:
        result.add none(PdfPage)
  except PdfError:
    discard

proc labelsOf(file: string): Option[PageLabels] {.raises: [].} =
  ## None also where a label is too long to be shown, as the plain number of its page
  ## takes its place.
  result = none(PageLabels)
  try:
    var r = openPdf(file, Limits)
    let labels = r.pageLabels(r.readPages)
    if not r.notes.anyIt(it.what == nkPageLabelLong):
      result = some(labels)
  except PdfError:
    discard

proc checkLabels(file, saved: string, count: int, picks: openArray[int]) =
  ## Each page has its old label, where the file labels any.
  let before = file.labelsOf
  let after = saved.labelsOf
  if before.isSome and after.isSome:
    if before.get.fromFile and before.get.texts.len == count:
      for i, pick in picks:
        doAssert after.get.texts[i] == before.get.texts[pick], "another label"

type Listed = object ## The bookmarks of a file.
  list: seq[Bookmark]
  pages: PdfPages
  isWhole: bool ## Whether nothing can stand behind them that is not in the list.

proc bookmarksOf(file: string): Option[Listed] {.raises: [].} =
  const Hiding = {nkBookmarkList, nkBookmarkDepth, nkObjectUnreadable}
  try:
    var r = openPdf(file, Limits)
    var listed = Listed(pages: r.readPages)
    listed.list = r.bookmarks(listed.pages)
    listed.isWhole = not r.notes.anyIt(it.what in Hiding)
    result = some(listed)
  except PdfError:
    result = none(Listed)

proc checkBookmarks(
    file, saved: string, count: int, picks: openArray[int], lost: LostBookmarks
) =
  ## Those stay that have to, and each leads where it did.
  let before = file.bookmarksOf
  let after = saved.bookmarksOf
  if before.isSome and after.isSome and before.get.pages.pageCount == count:
    let expected = before.get.list.leftOf(before.get.pages, picks)
    if before.get.isWhole:
      doAssert after.get.list.told == expected.list.told, "other bookmarks"
      doAssert lost == expected.lost, "bookmarks wrongly counted"
    else:
      # A chapter with something below it that cannot be read stays too.
      doAssert after.get.list.len >= expected.list.len, "a bookmark is lost"
      doAssert lost.removed <= expected.lost.removed, "too many bookmarks removed"

proc checkPicks(file: string, count: int, picks: openArray[int]) =
  var lost = LostBookmarks()
  let saved = file.savedWith(picks, lost)
  if saved.isSome:
    let before = file.pagesOf
    let after = saved.get.pagesOf
    doAssert after.len == picks.len, "the new file has other pages than picked"
    checkLabels(file, saved.get, count, picks)
    checkBookmarks(file, saved.get, count, picks, lost)
    # A table corrected on the way can bring pages to life that the reader took for null.
    if before.len == count:
      for i, pick in picks:
        if before[pick].isSome and after[i].isSome:
          let (a, b) = (before[pick].get, after[i].get)
          doAssert a.mediaBox == b.mediaBox and a.cropBox == b.cropBox
          doAssert a.rotation == b.rotation and a.userUnit == b.userUnit
          doAssert a.contents.len == b.contents.len and
            a.resources.len == b.resources.len

proc checkTurns(file: string, picks: openArray[int]) =
  ## Compares with a save of nothing changed, as that alone can lose a page: one whose
  ## only sign of being a page is a `/Contents` that cannot be read, which becomes null.
  let saved = file.savedTurned(picks)
  let plain = file.savedPlain
  if saved.isSome and plain.isSome:
    let before = plain.get.pagesOf
    let after = saved.get.pagesOf
    if before.len > picks[0]:
      doAssert after.len == before.len, "a turn changed the number of pages"
      for i in 0 ..< before.len:
        if before[i].isSome and after[i].isSome:
          let turn = if i in picks: 90 else: 0
          doAssert after[i].get.rotation == (before[i].get.rotation + turn) mod 360
          doAssert after[i].get.mediaBox == before[i].get.mediaBox

proc checkEdit*(input: string) {.raises: [].} =
  ## Only a PDF error may stop a call, and what is saved has the pages picked or turned.
  {.cast(raises: []).}:
    let objects = input.split(Separator)
    for first in [0, 1]:
      let file = fileOf(objects, first = first)
      let count = file.countOf
      if count > 0:
        checkPicks(file, count, [count - 1, 0, count - 1])
        checkPicks(file, count, [count div 2])
        checkTurns(file, [count - 1, 0, count - 1])

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in editSeeds():
      writeFile(corpus / ("edit-" & $i), seed)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      let size = int(len)
      var input = newString(size)
      if size > 0:
        copyMem(addr input[0], data, size)
      checkEdit(input)
      result = 0
