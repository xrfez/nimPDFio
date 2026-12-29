## Picks the pages of an opened file, puts them in another order, leaves others out and
## turns them.

import std/[algorithm, math, options, sequtils, sets, tables]
import ../objects
import ../doc/pages
from ../reader import PdfFound
from ../xref import refuse
import ./[edit, labels, outlines]

export outlines.LostBookmarks

type
  PageTurn* = enum
    ## How far `turnPages` turns a page, on top of how it stands. The value is the
    ## clockwise turn in degrees.
    turnRight = 90
    turnOver = 180
    turnLeft = 270

  Asked = tuple[key: int, at: PdfRef]
    ## An entry of `InheritedKeys` and what it refers to.

  Flattening = object ## The pages of the old tree on their way into a flat one.
    old: PdfPages
    states: Table[Asked, EntryState]
      ## Each object is judged once, as thousands of pages may share a large one.
    givers: array[InheritedKeys.len, seq[int]]
      ## For each key and node of the old tree, the node that gives the entry to the pages
      ## below: this one or one above it, or -1.
    shared: Table[int, PdfRef]
      ## The object made of the `/Resources` that are written in place in a node.

proc pageCount*(e: var PdfEdit): int =
  ## Returns the number of pages as they stand now, by the rules of `readPages`: whatever
  ## number the file claims, and a page that is listed twice counts twice.
  ## The first call walks the page tree, and so does the next one after a `put` that can
  ## have changed it. An entry of the tree that is no page, or cannot be read, is left out
  ## and noted. Raises `PdfSyntaxError` when the file has no catalog, `PdfValueError` when
  ## the changes leave none, and `PdfLimitError` beyond `maxPages` or `maxPageTreeDepth`.
  e.pageList.pageCount

proc checkIndex(e: var PdfEdit, index: int) =
  let count = e.pageCount
  if index < 0 or index >= count:
    raise newException(
      PdfValueError, "no page " & $index & " (from 0) among " & $count & " PDF pages"
    )

proc checkPicks(e: var PdfEdit, picks: openArray[int]) =
  if picks.len == 0:
    raise newException(PdfValueError, "no PDF page picked")
  for pick in picks:
    e.checkIndex(pick)

proc page*(e: var PdfEdit, index: int): PdfRef =
  ## Returns the object that page `index` is, counted from 0 as the pages stand now, for
  ## `load` and `put`. Its number is 0 for a page that is written inside the page tree.
  ## Raises `PdfValueError` when there is no such page, and what `pageCount` raises.
  e.checkIndex(index)
  result = e.pageList.leaves[index].id

proc state(
    flat: var Flattening, e: var PdfEdit, key: int, value: PdfObject
): EntryState =
  ## Tells whether a page can use `value` for the entry `key` of `InheritedKeys`.
  if value.kind == pkRef:
    let asked = (key, value.refVal)
    if asked notin flat.states:
      flat.states[asked] = e.entryState(InheritedKeys[key], value)
    result = flat.states.getOrDefault(asked)
  else:
    result = e.entryState(InheritedKeys[key], value)

proc startFlattening(e: var PdfEdit): Flattening =
  result = Flattening(old: e.pageList)
  for key, name in InheritedKeys:
    result.givers[key] = newSeq[int](result.old.nodes.len)
    for i, node in result.old.nodes:
      let state = result.state(e, key, node.attributes.getOrDefault(name))
      if state == esWrong:
        e.addNote(faultOf(name), node.num)
      result.givers[key][i] =
        if state == esUsable:
          i
        elif node.parent >= 0:
          result.givers[key][node.parent]
        else:
          -1

proc entryOf(flat: var Flattening, e: var PdfEdit, node, key: int): PdfObject =
  ## Returns the entry of a node for a page below. `/Resources` written in place become an
  ## object that all of these pages refer to, as a copy in each could take any room.
  result = flat.old.nodes[node].attributes.getOrDefault(InheritedKeys[key])
  if result.kind == pkDict:
    if node notin flat.shared:
      flat.shared[node] = e.add(result)
    result = toPdf(flat.shared.getOrDefault(node))

proc flatPage(flat: var Flattening, e: var PdfEdit, index: int, root: PdfRef): PdfDict =
  ## Returns the dictionary of a page that has all it needs and hangs from `root`.
  let leaf = flat.old.leaves[index]
  result = e.pageDict(leaf)
  result["Type"] = toPdf(PdfName("Page"))
  result["Parent"] = toPdf(root)
  if leaf.parent >= 0:
    for key, name in InheritedKeys:
      let giver = flat.givers[key][leaf.parent]
      # Without a giver the page's own value stays, even one that nobody can use.
      if giver >= 0:
        let own = flat.state(e, key, result.getOrDefault(name))
        if own == esWrong:
          e.addNote(faultOf(name), leaf.num)
        if own != esUsable:
          result[name] = flat.entryOf(e, giver, key)

proc findTree(e: var PdfEdit, old: PdfPages): PdfRef =
  ## Returns the root of the page tree. One that is written in place, or that is itself a
  ## page, makes room for a new object, to which `/Pages` of the catalog then has to lead.
  result = PdfRef()
  if old.nodes.len > 0:
    result = old.nodes[0].id
  if result.num == 0:
    if e.findRoot.id.num == 0:
      refuse("a new page tree for a catalog that is written in the trailer")
    result = e.add(toPdf())

proc putTree(e: var PdfEdit, root: PdfRef, kids: sink seq[PdfObject]) =
  ## Writes the root of the flat tree, and leads the catalog to it.
  var node = PdfDict()
  let old = e.lookUp(toPdf(root)).value
  if old.kind == pkDict:
    node = old.dictVal
  for key in InheritedKeys:
    # Every page has its own now. What is left here is an entry that no page could use.
    node.del(key)
  for key in ["Parent", "Contents"]:
    node.del(key)
  node["Type"] = toPdf(PdfName("Pages"))
  node["Count"] = toPdf(kids.len)
  node["Kids"] = toPdf(kids)
  e.put(root, toPdf(node))
  let catalog = e.findRoot
  if e.lookUp(catalog.value.dictVal.getOrDefault("Pages")).id != root:
    var dict = catalog.value.dictVal
    dict["Pages"] = toPdf(root)
    e.put(catalog.id, toPdf(dict))

proc flatten(e: var PdfEdit, picks: openArray[int]): seq[PdfRef] =
  ## Makes the flat tree of these pages, and returns the object that each of them is now.
  ## Any step can fail, also after the first change.
  result = newSeqOfCap[PdfRef](picks.len)
  var flat = e.startFlattening
  let root = e.findTree(flat.old)
  # In a damaged tree the catalog can be a page. It stays the catalog whatever is picked.
  var kept = toHashSet([e.findRoot.id])
  var kids = newSeqOfCap[PdfObject](picks.len)
  var pages = newSeqOfCap[PdfDict](picks.len)
  for pick in picks:
    var id = flat.old.leaves[pick].id
    if id.num == 0 or kept.containsOrIncl(id):
      id = e.add(toPdf())
    kids.add toPdf(id)
    result.add id
    pages.add flat.flatPage(e, pick, root)
  for leaf in flat.old.leaves:
    # A page that is written inside the tree goes with the old `/Kids`.
    if leaf.id.num != 0 and leaf.id notin kept:
      e.put(leaf.id, toPdf())
  for i, page in pages.mpairs:
    e.put(result[i], toPdf(move(page)))
  e.putTree(root, kids)

proc selectPages*(
    e: var PdfEdit, picks: openArray[int]
): LostBookmarks {.discardable.} =
  ## Keeps these pages in this order, counted from 0 as they stand now, and removes all
  ## others. A page named once stays the object it was. Named again, or listed twice in the
  ## file, it is copied: the copy refers to the same content streams, resources and
  ## annotations.
  ##
  ## The page tree becomes flat, below its old root. The resources, media box, crop box and
  ## rotation that a page inherits are put into the page, by the rules of `page` of the
  ## reader. A box that a page lacks everywhere stays missing. Entries of the tree that
  ## `pageCount` does not count are left out.
  ##
  ## A bookmark that led to a removed page is taken out, unless one below it stays: then it
  ## stays too, without a target. The result counts both. All other bookmarks stay, also
  ## those that led to no page of this file, and one that gives its page by a number gets
  ## the page itself. An outline of which nothing is left stays, empty. What `bookmarks` of
  ## the reader cannot follow is left as it is, with the same note.
  ##
  ## The object of a removed page becomes null, so links and named places that lead to it
  ## stay, and lead nowhere. Each page keeps the label that `pageLabels` of the reader gave
  ## it, a copy too, though the file counts labels by position: `/PageLabels` is written
  ## anew. A file without any gets none, so its pages count from 1 again, and one that is no
  ## dictionary stays, with a note.
  ## Nothing else of the file is removed. What only a removed page showed stays in the
  ## saved file wherever something else leads to it: the value of a form field, the
  ## structure tree, the title of a bookmark that has others below it, an attachment, and
  ## fonts, images and forms in `/Resources` that a kept page has too. `losses` does not
  ## name it, so this is no way to take something secret out of a file.
  ##
  ## Raises `PdfValueError` for no pick or for a page that is not there, what `pageCount`
  ## raises, and `PdfLimitError` when a new object would exceed `maxObjects`, or the labels
  ## or the bookmarks `maxTargetBytes`. Raises `PdfUnsupportedError` when `/Pages`,
  ## `/PageLabels` or an `/Outlines` that is no object of its own has to change in a catalog
  ## that is written in the trailer. After an error the changes are what they were before
  ## the call, also in a damaged file where a later step fails. What the reader noted or
  ## corrected meanwhile stays, so `losses` can name more.
  e.checkPicks(picks)
  e.startUndo
  try:
    # Read first: the changes can take away what the labels and bookmarks are read from.
    let labels = e.pickedLabels(picks)
    let outline = e.pickedOutline(picks)
    let pages = e.flatten(picks)
    result = e.putOutline(outline, pages)
    e.putLabels(labels)
    e.endUndo(takeBack = false)
  except PdfError:
    e.endUndo(takeBack = true)
    raise

proc ownRotation(
    flat: var Flattening, e: var PdfEdit, attributes: PdfDict, num: int32
): Option[int] =
  ## Returns the turn that the `/Rotate` of a page or node gives, or none when it has none
  ## that the reader can use.
  result = none(int)
  let value = attributes.getOrDefault("Rotate")
  case flat.state(e, InheritedKeys.find("Rotate"), value)
  of esUsable:
    let found = e.lookUp(value).value
    let degrees =
      if found.kind == pkInt:
        float64(found.intVal)
      else:
        found.realVal
    result = some(int(degrees.floorMod(360.0)))
  of esWrong:
    e.addNote(faultOf("Rotate"), num)
  of esAbsent:
    discard

proc needsOwnObjects(pages: PdfPages, picks: openArray[int]): bool =
  ## Checks for a picked page that no object of its own stands for: one written inside the
  ## tree, or one whose object is listed again, which would turn along.
  var listed, again = initHashSet[PdfRef]()
  for leaf in pages.leaves:
    if listed.containsOrIncl(leaf.id):
      again.incl leaf.id
  result = false
  for pick in picks:
    let id = pages.leaves[pick].id
    result = result or id.num == 0 or id in again

proc turn(e: var PdfEdit, picks: seq[int], by: PageTurn) =
  ## Writes the new `/Rotate` of these pages. `picks` are ascending and name each once.
  ## Any step can fail, also after the first change.
  if e.pageList.needsOwnObjects(picks):
    discard e.flatten(toSeq(0 ..< e.pageCount))
  let pages = e.pageList
  var flat = Flattening()
  # A node stands behind its parent, so each is judged once for all the pages below it.
  var above = newSeq[int](pages.nodes.len)
  for i, node in pages.nodes:
    let own = flat.ownRotation(e, node.attributes, node.num)
    above[i] = own.get(
      if node.parent >= 0:
        above[node.parent]
      else:
        0
    )
  for pick in picks:
    let leaf = pages.leaves[pick]
    var dict = e.pageDict(leaf)
    let inherited =
      if leaf.parent >= 0:
        above[leaf.parent]
      else:
        0
    let now = flat.ownRotation(e, dict, leaf.num).get(inherited)
    dict["Rotate"] = toPdf((now + ord(by)) mod 360)
    e.put(leaf.id, toPdf(move(dict)))

proc turnPages*(e: var PdfEdit, picks: openArray[int], by: PageTurn) =
  ## Turns these pages, counted from 0 as they stand now, on top of how a viewer shows
  ## them: by the rules of `page` of the reader, so an inherited `/Rotate` counts and one
  ## that is no multiple of 90 does not, though some viewers round such a one. A page
  ## named twice is turned once.
  ##
  ## Only `/Rotate` of the named pages is written. Contents, boxes and annotations stay as
  ## they are, so what was stamped on a page turns with it.
  ##
  ## A named page that is written inside the page tree, or that the file lists twice, needs
  ## an object of its own first. The page tree then becomes flat as `selectPages` of all
  ## pages makes it.
  ##
  ## Raises `PdfValueError` for no pick or for a page that is not there, what `pageCount`
  ## raises, and, where the tree becomes flat, what `selectPages` raises. After an error the
  ## changes are what they were before the call. What the reader noted or corrected
  ## meanwhile stays.
  e.checkPicks(picks)
  e.startUndo
  try:
    e.turn(sorted(picks).deduplicate(isSorted = true), by)
    e.endUndo(takeBack = false)
  except PdfError:
    e.endUndo(takeBack = true)
    raise
