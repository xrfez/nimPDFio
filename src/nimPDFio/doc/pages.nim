## Finds the pages of a file and reads their boxes, rotation, unit and resources.

include ../buildmode

import std/[math, options, sequtils, sets, tables]
import ../[geometry, limits, objects, reader]
import ./catalog

const
  InheritedKeys* = ["Resources", "MediaBox", "CropBox", "Rotate"]
    ## The entries that a page takes from the nodes above it when it has none to use.
  PageKeys = [
    "Contents", "MediaBox", "CropBox", "BleedBox", "TrimBox", "ArtBox", "Resources",
    "Rotate", "UserUnit", "Annots",
  ] ## A dictionary with one of these can be a page without saying so.

type
  PdfBox* = object
    ## A rectangle in the page's own units, with `left < right` and `bottom < top`.
    left*, bottom*, right*, top*: float64

  PdfPage* = object ## One page. Construct with `page`.
    id*: PdfRef ## Its number is 0 when the page stands in the page tree itself.
    dict*: PdfDict ## The page's own entries as written, without inherited ones.
    mediaBox*: PdfBox
    cropBox*: PdfBox ## The part a viewer shows. Every box lies within the media box.
    bleedBox*, trimBox*, artBox*: PdfBox
    rotation*: int ## Clockwise turn for display: 0, 90, 180 or 270 degrees.
    userUnit*: float64 ## Size of one unit in points (1/72 inch).
    resources*: PdfDict ## The page's own or inherited ones. Empty when it has none.
    resourcesId*: PdfRef
      ## The object that `resources` were read from, on the page or on the node that it
      ## inherits them from. Its number is 0 when they are written in place, or absent.
    contents*: seq[PdfRef] ## The streams that together, in order, draw the page.

  PageNode* = object ## A node of the tree, kept for what the pages below inherit.
    id*: PdfRef
    num*: int32
      ## For notes: its own number, or else that of the nearest numbered node above it
      ## or of the catalog. 0 when none of them has one.
    parent*: int ## Index of the node above, or -1. A node stands behind its parent.
    attributes*: PdfDict

  PageLeaf* = object ## A page in its place in the tree.
    id*: PdfRef
    num*: int32
      ## For notes: its own number, or else that of the nearest numbered node above it
      ## or of the catalog. 0 when none of them has one.
    parent*: int ## Index of the node above, or -1.
    dict*: PdfDict ## Only for a page that is no object of its own.

  PageResources = object ## A `/Resources` that can be used, and the object it is.
    dict: PdfDict
    id: PdfRef

  PdfPages* = object ## The order of a file's pages. Construct with `readPages`.
    nodes: seq[PageNode]
    leaves: seq[PageLeaf]
    numbers: Table[PdfRef, int] ## Where each page that is an object stands first.

  TreeKind* = enum ## What the reader takes an entry of the page tree for.
    tkNeither
    tkPage
    tkNode

  Visit = enum
    ## What became of an object that the walk has met.
    vOpen ## A node with kids still to come, so an ancestor of what is met now.
    vDone
    vPage
    vUnusable

  OpenNode = object ## A node whose kids are being visited.
    index: int
    kids: seq[PdfObject]
    next: int
    pagesBefore: int
    count: PdfObject

  Walk = object
    pages: PdfPages
    met: Table[PdfRef, Visit]
    open: seq[OpenNode] ## From the root down to the current node.
    usedKids: HashSet[PdfRef] ## Arrays that a node has taken as its `/Kids`.

  EntryState* = enum ## What a page or node gives for an entry that can be inherited.
    esAbsent
    esWrong ## There, but of no use, so what stands above counts.
    esUsable

const Letter = PdfBox(left: 0, bottom: 0, right: 612, top: 792)

# The walk of the tree takes any `Source` with the `lookUp`, `addNote` and `limits` of a
# `PdfReader`, so that the pages of a changed file are told by the same rules.

proc hasKids[Source](r: var Source, dict: PdfDict): bool =
  mixin lookUp
  let kids = r.lookUp(dict.getOrDefault("Kids")).value
  result = kids.kind == pkArray and kids.arrayVal.len > 0

proc treeKind*[Source](r: var Source, value: PdfObject, num: int32): TreeKind =
  ## Tells pages from nodes by their keys, as `/Type` can be missing or wrong.
  mixin lookUp, addNote
  result = tkNeither
  if value.kind == pkDict:
    template has(key: string): bool =
      value.dictVal.getOrDefault(key).kind != pkNull

    let kind = r.lookUp(value.dictVal.getOrDefault("Type")).value
    let name =
      if kind.kind == pkName:
        string(kind.nameVal)
      else:
        ""
    # No single sign is trusted. A node shows at least two of these three.
    let signs = ord(name == "Pages") + ord(has("Kids")) + ord(not has("Contents"))
    let realKids = r.hasKids(value.dictVal)
    if name == "Page":
      # It says it is a page, so only kids that are there outweigh that.
      result = if not has("Contents") and realKids: tkNode else: tkPage
    elif signs >= 2 or realKids:
      # Contents beside kids must not hide the pages below.
      result = tkNode
    elif PageKeys.anyIt(has(it)):
      result = tkPage
    if result == tkPage and realKids:
      # Kids of a page are not walked. Without a note that loss is silent.
      r.addNote(nkPageKidsLeft, num)
    if result != tkNeither and name != (if result == tkNode: "Pages" else: "Page"):
      r.addNote(nkPageType, num)

func current(walk: Walk): int =
  ## Index of the node whose kids are being visited, or -1 above the root.
  if walk.open.len > 0:
    # `[^1]` would copy the node with all its kids.
    walk.open[walk.open.high].index
  else:
    -1

proc addLeaf(
    walk: var Walk, id: PdfRef, num: int32, dict: sink PdfDict, limits: PdfLimits
) =
  if walk.pages.leaves.len >= limits.maxPages:
    raise limitError("maxPages")
  if id.num != 0:
    discard walk.pages.numbers.hasKeyOrPut(id, walk.pages.leaves.len)
  walk.pages.leaves.add PageLeaf(id: id, num: num, parent: walk.current, dict: dict)

proc takeKids[Source](
    walk: var Walk, r: var Source, num: int32, dict: PdfDict
): seq[PdfObject] =
  ## Returns the kids of a node, or none when an earlier node had the same array.
  mixin lookUp, addNote
  result = @[]
  var kids = r.lookUp(dict.getOrDefault("Kids"))
  if kids.value.kind != pkArray:
    r.addNote(nkPageKids, num)
  elif kids.id.num != 0 and walk.usedKids.containsOrIncl(kids.id):
    r.addNote(nkPageRepeated, kids.id.num)
  else:
    result = move(kids.value.arrayVal)

proc openNode[Source](
    walk: var Walk, r: var Source, id: PdfRef, num: int32, dict: PdfDict
) =
  mixin addNote, limits
  if walk.open.len >= r.limits.maxPageTreeDepth:
    raise limitError("maxPageTreeDepth")
  if dict.getOrDefault("Contents").kind != pkNull:
    r.addNote(nkNodeContents, num)
  var node = PageNode(id: id, num: num, parent: walk.current)
  for key in InheritedKeys:
    if key in dict:
      node.attributes[key] = dict.getOrDefault(key)
  walk.open.add OpenNode(
    index: walk.pages.nodes.len,
    kids: walk.takeKids(r, num, dict),
    pagesBefore: walk.pages.leaves.len,
    count: dict.getOrDefault("Count"),
  )
  walk.pages.nodes.add node

proc closeNode[Source](walk: var Walk, r: var Source) =
  mixin lookUp, addNote
  let node = walk.open.pop()
  let id = walk.pages.nodes[node.index].id
  let num = walk.pages.nodes[node.index].num
  let count = r.lookUp(node.count).value
  if count.kind != pkInt or count.intVal != walk.pages.leaves.len - node.pagesBefore:
    r.addNote(nkPageCount, num)
  if id.num != 0:
    walk.met[id] = vDone

proc meetAgain[Source](walk: var Walk, r: var Source, id: PdfRef) =
  ## A page listed twice is shown twice. A node is not, as nodes that repeat each other
  ## could stand for any number of pages.
  mixin addNote, limits
  case walk.met.getOrDefault(id)
  of vOpen:
    r.addNote(nkPageLoop, id.num)
  of vDone:
    r.addNote(nkPageRepeated, id.num)
  of vPage:
    r.addNote(nkPageRepeated, id.num)
    walk.addLeaf(id, id.num, PdfDict(), r.limits)
  of vUnusable:
    discard

proc meet[Source](walk: var Walk, r: var Source, kid: sink PdfObject, holder: int32) =
  ## Adds the page or opens the node that `kid` leads to. `holder` is the note number of
  ## the node or catalog that has the entry.
  mixin lookUp, addNote, limits
  let named =
    if kid.kind == pkRef:
      kid.refVal
    else:
      PdfRef()
  if named in walk.met:
    # Not loaded again, so that a long list of one large object costs little.
    walk.meetAgain(r, named)
  else:
    var found = r.lookUp(kid)
    if found.id in walk.met:
      walk.meetAgain(r, found.id)
    else:
      # A note names an object that can be looked up, so nothing gets a made-up number.
      let num = if found.id.num != 0: found.id.num else: holder
      let kind = r.treeKind(found.value, num)
      if found.id.num != 0:
        walk.met[found.id] = [vUnusable, vPage, vOpen][ord(kind)]
      case kind
      of tkNeither:
        r.addNote(nkPageNode, num)
      of tkNode:
        walk.openNode(r, found.id, num, found.value.dictVal)
      of tkPage:
        let own =
          if found.id.num == 0:
            move(found.value.dictVal)
          else:
            PdfDict()
        walk.addLeaf(found.id, num, own, r.limits)

proc listPages*[Source](r: var Source, tree: sink PdfObject, holder: int32): PdfPages =
  ## Walks the page tree that `tree`, the `/Pages` of the catalog, leads to. `holder` is
  ## the number of the catalog, or 0.
  var walk = Walk()
  walk.meet(r, tree, holder)
  while walk.open.len > 0:
    let top = walk.open.high
    let next = walk.open[top].next
    if next < walk.open[top].kids.len:
      inc walk.open[top].next
      let above = walk.pages.nodes[walk.open[top].index].num
      walk.meet(r, move(walk.open[top].kids[next]), above)
    else:
      walk.closeNode(r)
  result = move(walk.pages)

proc readPages*(r: var PdfReader): PdfPages =
  ## Walks the page tree once and returns its pages in order. Reads each page's
  ## dictionary, but neither its resources nor its contents.
  ## `/Count` is not relied on. A dictionary with `/Type /Page` is a page unless it has
  ## kids and no contents. Kids of that page, and the `/Contents` of a node, are left
  ## out with a note. Whatever is no page or node, and a node met a second time, is
  ## left out with a note, so a file without a usable tree has no pages.
  ## A page or node written inside the tree is noted under the nearest numbered node
  ## above it, or else under the catalog, or under 0 when the catalog has no number
  ## either. One note then stands for all faults of that kind there.
  ## Raises `PdfSyntaxError` when the file has no catalog, and `PdfLimitError` beyond
  ## `maxPages` pages, `maxPageTreeDepth` levels of nodes or another limit.
  let catalog = r.catalog
  result = r.listPages(catalog.dict.getOrDefault("Pages"), catalog.id.num)

func pageCount*(pages: PdfPages): int {.inline.} =
  ## Returns the number of pages found, whatever number the file claims.
  pages.leaves.len

func nodes*(pages: PdfPages): lent seq[PageNode] {.inline.} =
  ## Borrows the nodes of the tree, from the root down.
  pages.nodes

func leaves*(pages: PdfPages): lent seq[PageLeaf] {.inline.} =
  ## Borrows the pages in their order.
  pages.leaves

func find*(pages: PdfPages, id: PdfRef): int =
  ## Returns the number, from 0, of the page that is object `id`, or -1 when no page is.
  ## Of a page that is listed twice it is the first. Takes the same time for any file.
  pages.numbers.getOrDefault(id, -1)

func number(value: PdfObject): Option[float64] =
  # The lexer refuses a number too large for a `float64`.
  case value.kind
  of pkInt:
    some(float64(value.intVal))
  of pkReal:
    some(value.realVal)
  else:
    none(float64)

func isEmpty(box: PdfBox): bool =
  not (box.left < box.right and box.bottom < box.top)

func cutTo(box, bounds: PdfBox): PdfBox =
  PdfBox(
    left: max(box.left, bounds.left),
    bottom: max(box.bottom, bounds.bottom),
    right: min(box.right, bounds.right),
    top: min(box.top, bounds.top),
  )

# Each of these returns none for a value that cannot be used.

proc readBox[Source](r: var Source, found: PdfFound): Option[PdfBox] =
  ## Any two opposite corners are accepted.
  mixin lookUp
  result = none(PdfBox)
  if found.value.kind == pkArray and found.value.arrayVal.len == 4:
    var sides: array[4, float64]
    for i, side in found.value.arrayVal:
      let read = r.lookUp(side).value.number
      if read.isNone:
        return
      sides[i] = read.get
    let box = PdfBox(
      left: min(sides[0], sides[2]),
      bottom: min(sides[1], sides[3]),
      right: max(sides[0], sides[2]),
      top: max(sides[1], sides[3]),
    )
    if not box.isEmpty:
      result = some(box)

proc readRotation[Source](r: var Source, found: PdfFound): Option[int] =
  result = none(int)
  let degrees = found.value.number
  if degrees.isSome and degrees.get.floorMod(90.0) == 0:
    result = some(int(degrees.get.floorMod(360.0)))

proc readUserUnit(r: var PdfReader, found: PdfFound): Option[float64] =
  result = found.value.number.filter(
    proc(unit: float64): bool =
      unit > 0
  )

proc readResources(r: var PdfReader, found: PdfFound): Option[PageResources] =
  ## `found.id` is the last reference that led to the dictionary: the object it is.
  result =
    if found.value.kind == pkDict:
      some(PageResources(dict: found.value.dictVal, id: found.id))
    else:
      none(PageResources)

proc entryState*[Source](r: var Source, key: string, value: PdfObject): EntryState =
  ## Tells whether `page` would take `value` for `key`, one of `InheritedKeys`.
  mixin lookUp
  let found = r.lookUp(value)
  if found.value.kind == pkNull:
    result = esAbsent
  else:
    let isUsable =
      case key
      of "Resources":
        found.value.kind == pkDict
      of "Rotate":
        r.readRotation(found).isSome
      else:
        r.readBox(found).isSome
    result = if isUsable: esUsable else: esWrong

func faultOf*(key: string): PdfNoteKind =
  ## The note for a value of `key`, one of `InheritedKeys`, that cannot be used.
  case key
  of "Resources": nkResourcesWrong
  of "Rotate": nkRotateWrong
  else: nkBoxWrong

type
  ReadProc[T] =
    proc(r: var PdfReader, found: PdfFound): Option[T] {.nimcall, raises: [PdfError].}

  Entry[T] = object ## How to read one entry of a page.
    key: string
    read: ReadProc[T]
    fault: PdfNoteKind ## Noted for a value that cannot be used.

const
  Resources =
    Entry[PageResources](key: "Resources", read: readResources, fault: nkResourcesWrong)
  Rotate =
    Entry[int](key: "Rotate", read: readRotation[PdfReader], fault: nkRotateWrong)
  UserUnit = Entry[float64](key: "UserUnit", read: readUserUnit, fault: nkUserUnitWrong)

func box(key: string): Entry[PdfBox] =
  Entry[PdfBox](key: key, read: readBox[PdfReader], fault: nkBoxWrong)

proc own[T](r: var PdfReader, dict: PdfDict, num: int32, entry: Entry[T]): Option[T] =
  ## Reads an entry of `dict`. One that cannot be used is noted and counts as absent.
  result = none(T)
  let found = r.lookUp(dict.getOrDefault(entry.key))
  if found.value.kind != pkNull:
    result = entry.read(r, found)
    if result.isNone:
      r.addNote(entry.fault, num)

proc inherited[T](
    r: var PdfReader, pages: PdfPages, page: PdfPage, leaf: int, entry: Entry[T]
): Option[T] =
  ## Reads an entry of the page, or else of the nearest node above that has it.
  result = r.own(page.dict, pages.leaves[leaf].num, entry)
  var above = pages.leaves[leaf].parent
  while result.isNone and above >= 0:
    result = r.own(pages.nodes[above].attributes, pages.nodes[above].num, entry)
    above = pages.nodes[above].parent

proc within(
    r: var PdfReader, num: int32, box: Option[PdfBox], media, default: PdfBox
): PdfBox =
  ## Cuts a box to the media box. Returns `default` for one that is absent or outside.
  result = default
  if box.isSome:
    let cut = box.get.cutTo(media)
    if cut.isEmpty:
      r.addNote(nkBoxWrong, num)
    else:
      result = cut

proc readContents(r: var PdfReader, dict: PdfDict, num: int32): seq[PdfRef] =
  ## Returns the page's content streams, which stay in the file.
  result = @[]
  let contents = r.lookUp(dict.getOrDefault("Contents"))
  case contents.value.kind
  of pkStream:
    result.add contents.id
  of pkArray:
    # An object is loaded once, however often the array names it.
    var streams: Table[PdfRef, PdfRef]
    for part in contents.value.arrayVal:
      let named =
        if part.kind == pkRef:
          part.refVal
        else:
          PdfRef()
      if named notin streams:
        let found = r.lookUp(part)
        streams[named] =
          if found.value.kind == pkStream:
            found.id
          else:
            PdfRef()
      let stream = streams.getOrDefault(named)
      if stream.num != 0:
        result.add stream
      else:
        r.addNote(nkContentsWrong, num)
  else:
    if contents.id.num != 0 or contents.value.kind != pkNull:
      r.addNote(nkContentsWrong, num)

proc pageDict*[Source](r: var Source, leaf: PageLeaf): PdfDict =
  ## Returns the page's own entries as written.
  mixin lookUp
  result = leaf.dict
  if leaf.id.num != 0:
    var found = r.lookUp(toPdf(leaf.id))
    if found.value.kind == pkDict:
      result = move(found.value.dictVal)

proc page*(r: var PdfReader, pages: PdfPages, i: int): PdfPage =
  ## Returns page `i`, counted from 0. `pages` must come from the same reader.
  ## Resources, media box, crop box and rotation come from the page or the nearest node
  ## above it that has them. A value that cannot be used is noted and counts as absent.
  ## Without a media box the page is Letter, with a note. The crop box defaults to the
  ## media box, and the bleed, trim and art box to the crop box.
  ## Raises `PdfError` when there is no page `i`, and `PdfLimitError` when an object the
  ## page needs exceeds a limit.
  if i < 0 or i >= pages.leaves.len:
    raise newException(
      PdfError, "no page " & $i & " (from 0) among " & $pages.leaves.len & " PDF pages"
    )
  let leaf = pages.leaves[i]
  result = PdfPage(id: leaf.id, dict: r.pageDict(leaf))
  let num = leaf.num
  let media = r.inherited(pages, result, i, box("MediaBox"))
  if media.isNone:
    r.addNote(nkMediaBoxMissing, num)
  result.mediaBox = media.get(Letter)
  let crop = r.inherited(pages, result, i, box("CropBox"))
  result.cropBox = r.within(num, crop, result.mediaBox, result.mediaBox)
  let bleed = r.own(result.dict, num, box("BleedBox"))
  result.bleedBox = r.within(num, bleed, result.mediaBox, result.cropBox)
  let trim = r.own(result.dict, num, box("TrimBox"))
  result.trimBox = r.within(num, trim, result.mediaBox, result.cropBox)
  let art = r.own(result.dict, num, box("ArtBox"))
  result.artBox = r.within(num, art, result.mediaBox, result.cropBox)

  result.rotation = r.inherited(pages, result, i, Rotate).get(0)
  result.userUnit = r.own(result.dict, num, UserUnit).get(1.0)
  var resources = r.inherited(pages, result, i, Resources)
  if resources.isSome:
    result.resourcesId = resources.get.id
    result.resources = move(resources.get.dict)
  result.contents = r.readContents(result.dict, num)

func displaySizeInUnits*(page: PdfPage): PageSize =
  ## The turned crop box in the page's own units, not in points: for the size of a page
  ## use `displaySize`. Rendering applies its scale to
  ## these sides in the same order as it does to the coordinates.
  let crop = page.cropBox
  result = PageSize(width: crop.right - crop.left, height: crop.top - crop.bottom)
  if page.rotation in [90, 270]:
    swap(result.width, result.height)

func displaySize*(page: PdfPage): PageSize =
  ## Returns the width and height in points (1/72 inch) of the page as a viewer
  ## shows it, cut to the resolved crop box and adjusted for rotation and userUnit.
  ## `addPage` raises `PdfValueError` for a side outside 0.000001 to 1e12 points.
  let size = page.displaySizeInUnits
  PageSize(width: size.width * page.userUnit, height: size.height * page.userUnit)

func toPixels*(page: PdfPage, scale = 1.0): Matrix =
  ## Returns the matrix from the page's own coordinates, those of `cropBox` and of
  ## annotations, to pixels, `scale` pixels a point. The origin is the top left corner of
  ## the page as a viewer shows it, cut to `cropBox`, turned by `rotation` and with units of
  ## `userUnit` points, and y increases downwards. Raises `ValueError` unless `scale` times
  ## `userUnit` is finite and above 0.
  let
    k = scale * page.userUnit
    crop = page.cropBox
  if not (k > 0 and k < Inf):
    raise
      newException(ValueError, "scale times userUnit is not finite and above 0: " & $k)
  case page.rotation
  of 90:
    [0.0, k, k, 0, -k * crop.bottom, -k * crop.left]
  of 180:
    [-k, 0, 0, k, k * crop.right, -k * crop.bottom]
  of 270:
    [0.0, -k, -k, 0, k * crop.top, k * crop.right]
  else:
    [k, 0, 0, -k, -k * crop.left, k * crop.top]
