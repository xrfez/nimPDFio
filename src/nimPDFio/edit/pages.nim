## Picks the pages of an opened file, puts them in another order and leaves others out.

import std/[sets, tables]
import ../objects
import ../doc/pages
from ../limits import limitError
from ../reader import PdfFound
from ../xref import refuse
import ./edit

type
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

proc shownBy(e: var PdfEdit, page: PdfDict, seen: var HashSet[PdfRef]): seq[PdfRef] =
  ## Lists the content streams and the annotations of a page. An array that is an object is
  ## read for the first page that has it, and `seen` remembers it.
  result = @[]
  for key in ["Contents", "Annots"]:
    let value = page.getOrDefault(key)
    if value.kind != pkRef or not seen.containsOrIncl(value.refVal):
      let found = e.lookUp(value)
      if found.value.kind == pkArray:
        for item in found.value.arrayVal:
          if item.kind == pkRef:
            result.add item.refVal
      else:
        result.add found.id # The number 0 of an absent entry matches no object.

proc parentsOf(
    e: var PdfEdit, annot: PdfObject, seen: var HashSet[PdfRef]
): seq[PdfRef] =
  ## What `annot` names as `/Parent`, and what that names. A circle ends. Past
  ## `maxReferenceHops` a field could stay reachable and unnamed, so the call is refused.
  result = @[]
  var current = annot
  var hops = 0
  let limit = e.limits.maxReferenceHops
  while true:
    let found = e.lookUp(current)
    if found.value.kind != pkDict:
      break
    let parent = found.value.dictVal.getOrDefault("Parent")
    if parent.kind != pkRef:
      break
    if seen.containsOrIncl(parent.refVal):
      break
    if hops >= limit:
      raise limitError("maxReferenceHops")
    inc hops
    result.add parent.refVal
    current = toPdf(parent.refVal)

proc parentsOfRemoved(
    e: var PdfEdit, old: PdfPages, kept, keptParts: HashSet[PdfRef]
): seq[PdfRef] =
  ## What the annotations of removed pages belong to. One a kept page shows is still shown.
  ## An array that is an object is read for the first removed page that has it.
  result = @[]
  var seen = initHashSet[PdfRef]()
  var read = initHashSet[PdfRef]()
  for leaf in old.leaves:
    if leaf.id.num != 0 and leaf.id notin kept:
      let value = e.pageDict(leaf).getOrDefault("Annots")
      if value.kind != pkRef or not read.containsOrIncl(value.refVal):
        let annots = e.lookUp(value)
        if annots.value.kind == pkArray:
          for item in annots.value.arrayVal:
            if item.kind == pkRef:
              if item.refVal notin keptParts:
                result.add e.parentsOf(item, seen)
            else:
              result.add e.parentsOf(item, seen)
        elif annots.id.num != 0 and annots.id notin keptParts:
          result.add e.parentsOf(toPdf(annots.id), seen)

proc removeOthers(
    e: var PdfEdit, old: PdfPages, kept: HashSet[PdfRef], pages: openArray[PdfDict]
) =
  ## Removes the pages that are not in `kept`. `pages` are the ones that stay.
  ## Parents are collected first, so a chain past the bound leaves the pages as they were.
  var seen = initHashSet[PdfRef]()
  var keptParts = initHashSet[PdfRef]()
  for page in pages:
    for part in e.shownBy(page, seen):
      keptParts.incl part
  let parents = e.parentsOfRemoved(old, kept, keptParts)
  seen.clear()
  for leaf in old.leaves:
    # A page that was listed twice is null the second time, and shows nothing more.
    if leaf.id.num != 0 and leaf.id notin kept:
      let parts = e.shownBy(e.pageDict(leaf), seen)
      e.removePage(leaf.id, parts)
  for part in parents:
    e.leaveBehind(part)
  seen.clear()
  for page in pages:
    for part in e.shownBy(page, seen):
      e.keepPart(part)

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

proc selectPages*(e: var PdfEdit, picks: openArray[int]) =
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
  ## The object of a removed page becomes null, so bookmarks, links and named places that
  ## lead to it stay, and lead nowhere. Page labels are counted by position in the file:
  ## they stay too, and may now name another page.
  ## When something else than a page still leads to what a removed page showed, such as the
  ## value of a form field, the structure tree or an article thread, saving names
  ## `lossRemovedStays`. A field that a removed annotation names only as `/Parent` counts
  ## the same way, also when the field does not name the annotation. The chain of parents
  ## stops at a circle and at `maxReferenceHops`. It does not name fonts and images that a
  ## removed page used from resources that a kept page has too: they stay in the file.
  ##
  ## Raises `PdfValueError` for no pick or for a page that is not there, what `pageCount`
  ## raises, and `PdfLimitError` when a new object would exceed `maxObjects` or a chain of
  ## parents passes `maxReferenceHops`. Raises `PdfUnsupportedError` when `/Pages` has to
  ## change in a catalog that is written in the trailer. The pages are unchanged after an
  ## error.
  if picks.len == 0:
    raise newException(PdfValueError, "no PDF page picked")
  for pick in picks:
    e.checkIndex(pick)
  var flat = e.startFlattening
  let root = e.findTree(flat.old)
  # In a damaged tree the catalog can be a page. It stays the catalog whatever is picked.
  var kept = toHashSet([e.findRoot.id])
  var kids = newSeqOfCap[PdfObject](picks.len)
  var pages = newSeqOfCap[PdfDict](picks.len)
  # `add` alone can fail, and what it made is reached by nothing before the first `put`.
  for pick in picks:
    var id = flat.old.leaves[pick].id
    if id.num == 0 or kept.containsOrIncl(id):
      id = e.add(toPdf())
    kids.add toPdf(id)
    pages.add flat.flatPage(e, pick, root)
  e.removeOthers(flat.old, kept, pages)
  for i, page in pages.mpairs:
    e.put(kids[i].refVal, toPdf(move(page)))
  e.putTree(root, kids)
