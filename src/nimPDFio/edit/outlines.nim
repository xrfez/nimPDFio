## Takes the bookmarks that led to removed pages out of a file whose pages were picked.

import std/[options, sequtils, sets]
import ../objects
import ../doc/[bookmarks, catalog, nametree, pages, targets]
from ../reader import PdfFound
from ../xref import refuse
import ./edit

type
  LostBookmarks* = object
    ## What `selectPages` did to bookmarks that led to removed pages.
    removed*: int ## Taken out, as nothing below them stays.
    leadNowhere*: int
      ## Kept without a target, as others below them stay. They are headings now.

  Entry = object
    ## The root of the outline, a bookmark, or an end that hides what follows. The indices
    ## are those of `PickedOutline.entries`, where 0 is the root and so stands for none.
    id: PdfRef ## Its number is 0 when the dictionary needs an object of its own.
    dict: PdfDict ## Only for one that needs an object.
    link: PdfObject ## The value that leads to a hidden end. Null for all others.
    parent: int
    isOpen: bool
    leadsGone: bool ## Whether its page is removed.
    place: seq[PdfObject]
      ## The new array of its place, but for the page. Empty when the old one still holds.
    position: int ## The picked page for `place`, or -1 for none.
    claimed: int64 ## What the file says is visible below it.
    # The rest is known once all are read.
    stays: bool
    first, last, prev, next: int ## Among those that stay.
    visible: int64 ## The bookmarks that show below it when it is open.
    hidesMore: bool ## Whether what stands below it ends in a hidden end.

  PickedOutline* = object
    ## The outline of picked pages. Construct with `pickedOutline`.
    entries: seq[Entry]
      ## Each stands behind its parent and the ones before it. Empty when the outline stays
      ## as it is.
    lost: LostBookmarks

  Pick = object ## What tells where a bookmark leads once the pages are picked.
    old: PdfPages
    nodes: HashSet[PdfRef] ## Of the old page tree.
    positions: seq[int]
      ## For each old page, the first picked page that is the same, or -1.
    count: int
    catalog: PdfRef
    names: PdfNames

func firstPlace(pages: PdfPages, page: int): int =
  ## Of a page that the file lists twice, the first place in the list stands for both.
  let id = pages.leaves[page].id
  if id.num != 0:
    pages.find(id)
  else:
    page

func positionsOf(pages: PdfPages, picks: openArray[int]): seq[int] =
  ## Returns `Pick.positions`.
  result = newSeqWith(pages.pageCount, -1)
  for i, pick in picks:
    let page = pages.firstPlace(pick)
    if result[page] < 0:
      result[page] = i
  for page in 0 ..< result.len:
    result[page] = result[pages.firstPlace(page)]

func toArray(place: PagePlace): seq[PdfObject] =
  ## The array of a place, with a null for the page.
  func inFile(number: Option[float64]): PdfObject =
    if number.isSome:
      toPdf(number.get)
    else:
      toPdf()

  let numbers =
    case place.view
    of pvXyz:
      @[place.left, place.top, place.zoom]
    of pvFit, pvFitB:
      @[]
    of pvFitH, pvFitBH:
      @[place.top]
    of pvFitV, pvFitBV:
      @[place.left]
    of pvFitR:
      @[place.left, place.bottom, place.right, place.top]
  result = @[toPdf(), toPdf(PdfName($place.view))] & numbers.map(inFile)

func aim(entry: var Entry, target: Target, pick: Pick) =
  ## Takes over where a bookmark leads once the pages are picked.
  if target.kind == tgPage:
    if target.page.isSome:
      let page = target.page.get
      entry.position = pick.positions[page]
      entry.leadsGone = entry.position < 0
      # A number would now be that of another page. A catalog that is a page as well stays
      # the catalog, and the picked page becomes a new object.
      if not entry.leadsGone and
          (target.isCounted or pick.old.leaves[page].id == pick.catalog):
        entry.place = target.place.toArray
    elif target.isCounted and pick.count > pick.old.pageCount:
      # The number of no page could become that of a copy.
      entry.position = -1
      entry.place = target.place.toArray

proc readEntry(
    pick: var Pick, e: var PdfEdit, walk: var OutlineWalk, part: var OutlinePart
): Entry =
  ## Reads what matters of the root, a bookmark or a hidden end, and empties `part`.
  result = Entry(id: part.id, link: move(part.link))
  if part.value.kind == pkDict:
    let claimed = walk.readNumber(e, part, "Count")
    result.isOpen = claimed > 0
    # Any number can stand there. As many of these as there can be add up.
    result.claimed = clamp(claimed, 0, int64(high(int32)))
    if part.level >= 0:
      result.aim(e.readTarget(pick.old, pick.names, part.value.dictVal), pick)
    if pick.old.find(part.id) >= 0 or part.id in pick.nodes:
      # The pages are written anew, and have a `/Count` and a `/Parent` of their own.
      result.id = PdfRef()
    if result.id.num == 0:
      result.dict = move(part.value.dictVal)
  walk.seen.count(e, sizeof(Entry) + result.place.len * sizeof(PdfObject))

func settle(entries: var seq[Entry]): LostBookmarks =
  ## Decides which bookmarks stay, and links them to each other.
  result = LostBookmarks()
  # What stands below or behind a bookmark comes later in the list, so it is settled first.
  for i in countdown(entries.high, 1):
    let hasMore = entries[i].first != 0
    entries[i].stays = not entries[i].leadsGone or hasMore
    result.removed += ord(not entries[i].stays)
    result.leadNowhere += ord(entries[i].leadsGone and hasMore)
    if entries[i].stays:
      let parent = entries[i].parent
      let following = entries[parent].first
      entries[i].next = following
      if following == 0:
        entries[parent].last = i
        entries[parent].hidesMore = entries[i].link.kind != pkNull
      else:
        entries[following].prev = i
      entries[parent].first = i
      inc entries[parent].visible
      if entries[i].isOpen:
        # Where some cannot be counted, the word of the file has to do.
        entries[parent].visible +=
          (if entries[i].hidesMore: entries[i].claimed
          else: entries[i].visible)

proc pickedOutline*(e: var PdfEdit, picks: openArray[int]): PickedOutline =
  ## Reads the outline as the file stands now, by the rules of `bookmarks` of the reader,
  ## and finds what has to change in it. `picks` must be pages that are there. Raises
  ## `PdfLimitError` past `maxTargetBytes`, and like `findRoot`.
  result = PickedOutline()
  var walk = OutlineWalk()
  var part = walk.startOutline(e)
  if part.value.kind == pkDict and "First" in part.value.dictVal:
    var pick = Pick(old: e.pageList, count: picks.len, catalog: e.findRoot.id)
    pick.nodes = pick.old.nodes.mapIt(it.id).toHashSet
    pick.positions = pick.old.positionsOf(picks)
    var latest: seq[int] = @[] # The last entry of each level, from the root down.
    var mustChange = false
    var isMore = true
    while isMore:
      latest.setLen(part.level + 1)
      var entry = pick.readEntry(e, walk, part)
      if latest.len > 0:
        entry.parent = latest[^1]
      mustChange =
        mustChange or entry.leadsGone or entry.place.len > 0 or entry.id != part.id
      latest.add result.entries.len
      result.entries.add entry
      isMore = walk.nextPart(e, part)
    if mustChange:
      result.lost = result.entries.settle
    else:
      result = PickedOutline()

proc update(dict: var PdfDict, key: string, value: sink PdfObject): bool =
  ## Gives an entry its value, null for none, and tells whether that is another one.
  result = dict.getOrDefault(key) != value
  if result:
    if value.kind == pkNull:
      dict.del(key)
    else:
      dict[key] = value

func linkTo(outline: PickedOutline, at: int): PdfObject =
  ## The value that leads to an entry, null for none.
  if at == 0:
    toPdf()
  elif outline.entries[at].link.kind != pkNull:
    outline.entries[at].link
  else:
    toPdf(outline.entries[at].id)

proc relink(outline: PickedOutline, i: int, dict: var PdfDict): bool =
  ## Leads a bookmark or the root to those around it that stay, and tells whether that
  ## changes anything.
  template entry(): untyped =
    outline.entries[i]

  result = dict.update("First", outline.linkTo(entry.first))
  if not entry.hidesMore:
    # Behind a hidden end nobody knows the last one, or how many there are.
    var count = toPdf()
    if i == 0:
      # The standard has the root say it only when a bookmark is open.
      if outline.entries.anyIt(it.stays and it.isOpen and it.first != 0):
        count = toPdf(entry.visible)
    elif entry.first != 0:
      count = toPdf(
        if entry.isOpen:
          entry.visible
        else:
          -entry.visible
      )
    result = dict.update("Last", outline.linkTo(entry.last)) or result
    result = dict.update("Count", count) or result
  if i > 0:
    result = dict.update("Parent", toPdf(outline.entries[entry.parent].id)) or result
    result = dict.update("Prev", outline.linkTo(entry.prev)) or result
    result = dict.update("Next", outline.linkTo(entry.next)) or result

proc retarget(
    e: var PdfEdit, entry: Entry, pages: openArray[PdfRef], dict: var PdfDict
) =
  ## Takes the target from a bookmark whose page is gone, or writes its new place.
  if entry.leadsGone:
    dict.del("Dest")
    dict.del("A")
  else:
    var place = entry.place
    if entry.position >= 0:
      place[0] = toPdf(pages[entry.position])
    if e.lookUp(dict.getOrDefault("Dest")).value.kind != pkNull:
      dict["Dest"] = toPdf(place)
    else:
      # In a copy, as others can share the action. It can hold more than the place.
      var action = e.lookUp(dict.getOrDefault("A")).value.dictVal
      action["D"] = toPdf(place)
      dict["A"] = toPdf(action)

func isWritten(entries: openArray[Entry], i: int): bool =
  ## Checks for the root or a bookmark that stays. A hidden end is left as it is.
  entries[i].link.kind == pkNull and (i == 0 or entries[i].stays)

proc putOutline*(
    e: var PdfEdit, outline: sink PickedOutline, pages: openArray[PdfRef]
): LostBookmarks =
  ## Writes the outline once `pages`, the picked ones, are the pages of the file, and tells
  ## what became of the bookmarks. An outline that loses all of them keeps its empty root.
  ## Raises `PdfUnsupportedError` when a catalog that is written in the trailer would have
  ## to change, and `PdfLimitError` like `add`.
  result = outline.lost
  var isNew = newSeq[bool](outline.entries.len)
  for i in 0 .. outline.entries.high:
    if outline.entries.isWritten(i) and outline.entries[i].id.num == 0:
      outline.entries[i].id = e.add(toPdf())
      isNew[i] = true
  for i in 0 .. outline.entries.high:
    if outline.entries.isWritten(i):
      var dict =
        if isNew[i]:
          move(outline.entries[i].dict)
        else:
          e.load(outline.entries[i].id).dictVal
      var isChanged = outline.relink(i, dict) or isNew[i]
      if outline.entries[i].leadsGone or outline.entries[i].place.len > 0:
        e.retarget(outline.entries[i], pages, dict)
        isChanged = true
      if isChanged:
        e.put(outline.entries[i].id, toPdf(move(dict)))
  if isNew.len > 0 and isNew[0]:
    let root = e.findRoot
    if root.id.num == 0:
      refuse("new bookmarks for a catalog that is written in the trailer")
    var dict = root.value.dictVal
    dict["Outlines"] = toPdf(outline.entries[0].id)
    e.put(root.id, toPdf(dict))
