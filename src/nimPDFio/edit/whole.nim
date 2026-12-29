## Saves an opened file and its changes as a whole new file.

import std/[algorithm, options, sequtils, sets, tables]
from std/strutils import Digits
import checksums/md5
import ../[filewriter, objects, reader, serialize]
from ../xref import hasType, headerVersion, refuse
from ../doc/pages import TreeKind, treeKind
import ./edit

const
  ChunkBytes = 64 * 1024 ## A chunk is given once it holds about this much.
  WrittenAnew = ["Root", "Info", "ID", "Encrypt"]
    ## Trailer entries written by the new file, or dropped. A protected file is refused.
  TreeNames = ["Page", "Pages"] ## What `/Type` says in the page tree.

type
  NewNumbers = Table[PdfRef, int32]
    ## The new number of each object that is referred to. Not positive for one that is null.

  PageTree = object ## The objects of the file that the reader finds its pages in.
    isNamed: bool ## False where nothing is named, as all pages stay pages without it.
    entries: HashSet[PdfRef] ## Whatever stands in the place of a page or a node.
    lists: HashSet[PdfRef] ## The arrays that a node has as its `/Kids`.
    waiting: seq[PdfRef] ## Entries that were met and not read yet.

  Walk = object ## What the trailer reaches.
    root: PdfFound ## The catalog. It has the number 0 when it stands in the trailer.
    rest: PdfDict ## The entries that the new trailer repeats, with their old numbers.
    waiting: seq[PdfRef] ## Every object referred to, in the order they were met.
    objects: seq[PdfRef]
      ## Those that are written, in the order of their new numbers: first the objects that
      ## lie in no object stream, then one object stream after the other, so that writing
      ## unpacks each of them once.
    numbers: NewNumbers
    links: Table[PdfRef, PdfRef] ## Where an object leads that is itself a reference.
    nulls: HashSet[int32] ## The objects of the file that came out as null.
    losses: set[SaveLoss]
    tree: PageTree

  WholeSave = object ## A new file on its way out.
    walk: Walk
    writer: PdfWriter
    oldId: PdfFileId ## A half that the old file lacks is empty.
    digest: MD5Context ## Of the old identity and all bytes given to `held` so far.
    next: int ## The index in `walk.objects` of the object to write next.
    held: string ## Written, but too large to go into the chunk before it.
    isFinished: bool

func isSignature(dict: PdfDict): bool =
  ## A signature dictionary, or a field whose `/V` is filled. An unsigned field is not.
  let field = dict.getOrDefault("FT")
  let filled =
    field.kind == pkName and string(field.nameVal) == "Sig" and
    dict.getOrDefault("V").kind != pkNull
  dict.getOrDefault("ByteRange").kind != pkNull or dict.hasType("Sig") or
    dict.hasType("DocTimeStamp") or filled

proc meet(walk: var Walk, value: PdfObject) =
  ## Adds the objects that `value` refers to, each once, to those that wait. Only the
  ## nesting within one object recurses.
  case value.kind
  of pkRef:
    if not walk.numbers.hasKeyOrPut(value.refVal, 0):
      walk.waiting.add value.refVal
  of pkArray:
    for item in value.arrayVal:
      walk.meet(item)
  of pkDict:
    if value.dictVal.isSignature:
      walk.losses.incl lossSignature
    for _, item in value.dictVal:
      walk.meet(item)
  of pkStream:
    for key, item in value.streamDict:
      if key != "Length": # The writer states the length itself.
        walk.meet(item)
  of pkNull, pkBool, pkInt, pkReal, pkName, pkString:
    discard

proc take(walk: var Walk, at: PdfRef, value: PdfObject) =
  ## Adds `at` to the objects that are written, unless it is null or only leads to another.
  case value.kind
  of pkNull:
    discard
  of pkRef:
    walk.links[at] = value.refVal
    walk.meet(value)
  else:
    walk.objects.add at
    walk.meet(value)

proc settleLinks(walk: var Walk, e: var PdfEdit) =
  ## Gives an object that is itself a reference the number of the object it leads to in the
  ## end, as qpdf and Poppler do not follow such an object. A circle leads to nothing.
  const
    Nowhere = -1'i32 # Unlike 0 it tells that the way was followed already.
    OnPath = -2'i32
  var path: seq[PdfRef] = @[]
  for start in walk.waiting:
    var at = start
    while at in walk.links and walk.numbers.getOrDefault(at) == 0:
      walk.numbers[at] = OnPath
      path.add at
      at = walk.links.getOrDefault(at)
    if path.len > 0:
      let number = walk.numbers.getOrDefault(at)
      if number == OnPath:
        walk.losses.incl lossUnreadable
        e.reader.addNote(nkObjectUnreadable, at.num)
      for passed in path:
        walk.numbers[passed] = if number > 0: number else: Nowhere
      path.setLen(0)

proc sortByStream(e: PdfEdit, refs: var openArray[PdfRef]) =
  ## Brings the objects of one object stream together, behind those that lie in none, and
  ## changes the order of nothing else. The reader holds one unpacked object stream whatever
  ## its cache allows, so reading in this order unpacks each of them once.
  type Placed = tuple[stream: int32, at: PdfRef]
  var placed = newSeqOfCap[Placed](refs.len)
  for at in refs:
    placed.add (e.reader.holderOf(at.num), at)
  placed.sort(
    proc(a, b: Placed): int =
      cmp(a.stream, b.stream)
  ) # Stable.
  for i, item in placed:
    refs[i] = item.at

func repeated(trailer: PdfDict): PdfDict =
  ## The entries of an old trailer that say nothing of its table or its bytes.
  result = trailer
  for key in TableKeys:
    result.del(key)
  for key in WrittenAnew:
    result.del(key)

proc meet(tree: var PageTree, e: var PdfEdit, value: PdfObject, holder: int32) =
  ## Adds an entry of the page tree, and all that is written in place in it. `holder` is
  ## the object it stands in, for notes. Only the nesting within one object recurses.
  if value.kind == pkRef:
    if not tree.entries.containsOrIncl(value.refVal):
      tree.waiting.add value.refVal
  elif e.treeKind(value, holder) == tkNode:
    let kids = e.lookUp(value.dictVal.getOrDefault("Kids"))
    if kids.value.kind == pkArray and
        (kids.id.num == 0 or not tree.lists.containsOrIncl(kids.id)):
      for kid in kids.value.arrayVal:
        tree.meet(e, kid, holder)

proc findPageTree(e: var PdfEdit, root: PdfFound): PageTree =
  ## Finds the page tree level by level, each sorted as in `walkOnce`. Unlike `pageList`
  ## it has no limit of pages or depth, as a file beyond them can be saved all the same.
  result = PageTree(isNamed: true)
  result.meet(e, root.value.dictVal.getOrDefault("Pages"), root.id.num)
  while result.waiting.len > 0:
    var level = move(result.waiting)
    e.sortByStream(level)
    for at in level:
      if at in e.changes:
        result.meet(e, e.change(at), at.num)
      else:
        result.meet(e, e.readUnchanged(at).value, at.num)

proc typeName(e: var PdfEdit, dict: PdfDict): string =
  ## The name that `/Type` gives, also through a reference, or an empty one.
  let kind = e.lookUp(dict.getOrDefault("Type")).value
  result =
    if kind.kind == pkName:
      string(kind.nameVal)
    else:
      ""

proc walkOnce(e: var PdfEdit): Walk =
  ## Finds everything that the trailer reaches, and gives it its new numbers. The walk
  ## keeps no object: it goes level by level, the objects that one level refers to sorted
  ## by their object stream.
  result = Walk(root: e.findRoot, rest: repeated(e.reader.trailer))
  if result.root.id.num != 0:
    result.meet(toPdf(result.root.id))
  else:
    result.meet(result.root.value)
  result.meet(e.reader.trailer.getOrDefault("Info"))
  for _, value in result.rest:
    result.meet(value)
  var next = 0
  while next < result.waiting.len:
    let levelEnd = result.waiting.len
    e.sortByStream(result.waiting.toOpenArray(next, levelEnd - 1))
    while next < levelEnd:
      let at = result.waiting[next]
      inc next
      if at in e.changes:
        result.take(at, e.change(at))
      else:
        let value = e.readUnchanged(at).value
        result.take(at, value)
        if value.kind == pkNull:
          result.nulls.incl at.num
  e.sortByStream(result.objects)
  for i, at in result.objects:
    result.numbers[at] = int32(i + 1)
  result.settleLinks(e)
  # Null is what the reader gives for an absent object, and for one in an object stream
  # that cannot be read. Only the second is noted.
  for note in e.notes:
    if note.what == nkObjectUnreadable and note.num in result.nulls:
      result.losses.incl lossUnreadable
  # The reader tells pages by which entries are not null, by `/Type` and by `/Kids`. All
  # three stay as they are when each object met is written as itself. One that is null
  # takes an entry away. One that is a reference is left out, so the reader comes to the
  # end of a chain that was longer than `maxReferenceHops`. Apart from that only the
  # `/Type` of the catalog changes, which counts when it named a page or a node.
  if result.objects.len < result.waiting.len or
      e.typeName(result.root.value.dictVal) in TreeNames:
    result.tree = e.findPageTree(result.root)

func renumbered(value: PdfObject, numbers: NewNumbers): PdfObject {.gcsafe, raises: [].}

func renumbered(dict: PdfDict, numbers: NewNumbers): PdfDict =
  var entries = newSeqOfCap[tuple[key: string, value: PdfObject]](dict.len)
  for key, value in dict:
    entries.add (key, renumbered(value, numbers))
  result = initPdfDict(entries)

func renumbered(value: PdfObject, numbers: NewNumbers): PdfObject =
  ## Copies a value with the new numbers in its references. One to nothing becomes null.
  case value.kind
  of pkRef:
    let number = numbers.getOrDefault(value.refVal)
    result =
      if number > 0:
        toPdf(PdfRef(num: number))
      else:
        toPdf()
  of pkArray:
    var items = newSeqOfCap[PdfObject](value.arrayVal.len)
    for item in value.arrayVal:
      items.add renumbered(item, numbers)
    result = toPdf(items)
  of pkDict:
    result = toPdf(renumbered(value.dictVal, numbers))
  of pkNull, pkBool, pkInt, pkReal, pkName, pkString, pkStream:
    # A stream within a value cannot be written. The writer refuses it.
    result = value

proc checkChanged(e: PdfEdit, walk: Walk) =
  ## Raises `PdfValueError` for a changed object that cannot be written, as the first
  ## chunk is out by the time that the writer meets it.
  for at in walk.objects:
    if at in e.changes:
      var text = ""
      if e.change(at).kind == pkStream:
        text.addPdf(renumbered(e.change(at).streamDict, walk.numbers), "")
      else:
        text.addPdf(renumbered(e.change(at), walk.numbers))

proc oldIdentity(e: var PdfEdit): PdfFileId {.gcsafe, raises: [PdfError].}

proc planWhole(e: var PdfEdit): tuple[walk: Walk, oldId: PdfFileId] =
  ## Finds what is written, what that loses, and the old `/ID`. A repair on the way, from
  ## the walk or from `/ID`, is followed by both again.
  if e.reader.isProtected:
    refuse("saving a protected file, which has to keep its protection")
  var wasRebuilt = e.reader.fileEnd.rebuilt
  result.walk = e.walkOnce
  result.oldId = e.oldIdentity
  while e.reader.fileEnd.rebuilt != wasRebuilt:
    # A wrong entry had the table corrected, which happens once. It can bring objects to
    # life that were null before, or make a stream's length unreadable.
    wasRebuilt = e.reader.fileEnd.rebuilt
    result.walk = e.walkOnce
    result.oldId = e.oldIdentity
  e.checkChanged(result.walk)

proc losses*(e: var PdfEdit, way: SaveWay): set[SaveLoss] =
  ## Tells what saving in this way would lose, which the caller then has to accept. Reads
  ## every object that is written, and adds to `notes` which ones cannot be read and, where
  ## `wholeFile` names the pages, what in the page tree had to be guessed. Raises
  ## what saving raises before its first chunk, except `PdfLossError`.
  ## It tells nothing of what `selectPages` removed: an empty set does not mean that
  ## nothing of a removed page is left in the file.
  case way
  of saveWhole:
    result = e.planWhole.walk.losses

func isVersion2(text: string): bool =
  ## Checks for a version from 2.0 on.
  text.len == 3 and text[0] in {'2' .. '9'} and text[1] == '.' and text[2] in Digits

proc newVersion(e: var PdfEdit, catalog: PdfDict): NewFileVersion =
  ## The higher of 1.7 and what the old header and the catalog state.
  let stated = e.lookUp(catalog.getOrDefault("Version")).value
  if isVersion2(headerVersion(e.reader.bytes)) or
      (stated.kind == pkName and isVersion2(string(stated.nameVal))):
    result = pdf20
  else:
    result = pdf17

proc oldIdentity(e: var PdfEdit): PdfFileId =
  ## Returns the two halves of `/ID`, each empty when the file has no such string.
  let id = e.lookUp(e.reader.trailer.getOrDefault("ID")).value
  var halves: array[2, string] = ["", ""]
  if id.kind == pkArray:
    for i in 0 ..< min(id.arrayVal.len, halves.len):
      let half = e.lookUp(id.arrayVal[i]).value
      if half.kind == pkString:
        halves[i] = half.strVal
  result = PdfFileId(original: halves[0], current: halves[1])

proc update(digest: var MD5Context, bytes: string) =
  digest.md5Update(bytes.toOpenArrayByte(0, bytes.high))

proc startWhole(e: var PdfEdit, accept: set[SaveLoss]): WholeSave =
  ## Makes every check that a save needs.
  let plan = e.planWhole
  result = WholeSave(walk: plan.walk, oldId: plan.oldId)
  let refused = result.walk.losses - accept
  if refused != {}:
    var message = "saving the PDF file would lose something"
    for loss in refused:
      message.add "; " & $loss
    let error = newException(PdfLossError, message)
    error.losses = refused
    raise error
  result.writer = initPdfWriter(e.newVersion(result.walk.root.value.dictVal))
  result.digest.md5Init()
  result.digest.update(result.oldId.original)
  result.digest.update(result.oldId.current)

proc named(e: var PdfEdit, value: PdfObject, name: string): PdfObject =
  ## A dictionary whose `/Type` becomes `name` when it is missing or wrong, which is where
  ## the reader had to guess. No other entry changes.
  result = value
  if e.typeName(value.dictVal) != name:
    var dict = value.dictVal
    dict["Type"] = toPdf(PdfName(name))
    result = toPdf(dict)

func isWrittenAsNull(walk: Walk, value: PdfObject): bool =
  value.kind == pkNull or
    (value.kind == pkRef and walk.numbers.getOrDefault(value.refVal) <= 0)

proc namedEntry(
  walk: Walk, e: var PdfEdit, value: PdfObject, num: int32, isCatalog = false
): PdfObject {.gcsafe, raises: [PdfError].}

proc namedKids(walk: Walk, e: var PdfEdit, kids: PdfObject, num: int32): PdfObject =
  ## The `/Kids` of a node, in which each page that is written in place is named.
  result = kids
  if kids.kind == pkArray:
    result = toPdf(kids.arrayVal.mapIt(walk.namedEntry(e, it, num)))

proc namedPage(
    walk: Walk, e: var PdfEdit, page: PdfObject, isCatalog: bool
): PdfObject =
  ## A page that the reader takes for one again. In a damaged tree the catalog can be a
  ## page too, and be named `/Catalog` after this.
  result = e.named(page, "Page")
  if walk.isWrittenAsNull(page.dictVal.getOrDefault("Contents")):
    let kids = e.lookUp(page.dictVal.getOrDefault("Kids")).value
    if isCatalog or (kids.kind == pkArray and kids.arrayVal.len > 0):
      # Beside kids, or without `/Type /Page`, only `/Contents` tell a page from a node or
      # from nothing. An empty array draws as little as null does.
      var dict = result.dictVal
      dict["Contents"] = toPdf(newSeq[PdfObject]())
      result = toPdf(dict)

proc namedNode(walk: Walk, e: var PdfEdit, node: PdfObject, num: int32): PdfObject =
  ## A node that the reader takes for one again: without `/Kids` it could become a page.
  result = node
  let kids = node.dictVal.getOrDefault("Kids")
  if kids.kind != pkNull:
    var dict = node.dictVal
    dict["Kids"] =
      if walk.isWrittenAsNull(kids):
        toPdf(newSeq[PdfObject]())
      else:
        walk.namedKids(e, kids, num)
    result = toPdf(dict)

proc namedEntry(
    walk: Walk, e: var PdfEdit, value: PdfObject, num: int32, isCatalog = false
): PdfObject =
  ## An entry of the page tree that says what the reader took it for, by its own rule.
  case e.treeKind(value, num)
  of tkPage:
    result = walk.namedPage(e, value, isCatalog)
  of tkNode:
    result = walk.namedNode(e, value, num)
  of tkNeither:
    result = value

proc namedCatalog(walk: Walk, e: var PdfEdit, value: PdfObject): PdfObject =
  ## A catalog with `/Type /Catalog`. A page tree that is written in place in it is named
  ## where the others are.
  result = e.named(value, "Catalog")
  let pages = value.dictVal.getOrDefault("Pages")
  if walk.tree.isNamed and pages.kind == pkDict:
    var dict = result.dictVal
    dict["Pages"] = walk.namedEntry(e, pages, walk.root.id.num)
    result = toPdf(dict)

proc rewritten(walk: Walk, e: var PdfEdit, at: PdfRef, value: PdfObject): PdfObject =
  ## An object, but no stream, as the new file has it.
  result = value
  if at in walk.tree.entries:
    result = walk.namedEntry(e, result, at.num, isCatalog = at == walk.root.id)
  if at in walk.tree.lists:
    result = walk.namedKids(e, result, at.num)
  if at == walk.root.id:
    # A catalog in its own page tree that says `/Page` or `/Pages` is named as there, as
    # that is what the pages were told by. The reader finds the catalog by its `/Pages` then.
    if at notin walk.tree.entries or e.typeName(value.dictVal) notin TreeNames:
      result = walk.namedCatalog(e, result)
  result = renumbered(result, walk.numbers)

proc writeObject(save: var WholeSave, e: var PdfEdit, at: PdfRef) =
  ## Writes one object. They come in the order of their new numbers, so the writer gives
  ## each the number that the walk gave it.
  if at in e.changes:
    if e.change(at).kind == pkStream:
      let dict = renumbered(e.change(at).streamDict, save.walk.numbers)
      discard save.writer.add(dict, e.change(at).streamData)
    else:
      discard save.writer.add(save.walk.rewritten(e, at, e.change(at)))
  else:
    let stored = e.readUnchanged(at)
    if stored.value.kind == pkStream:
      let dict = renumbered(stored.value.streamDict, save.walk.numbers)
      discard
        save.writer.add(dict, e.reader.bytes.toOpenArray(stored.data.a, stored.data.b))
    else:
      discard save.writer.add(save.walk.rewritten(e, at, stored.value))

proc newRef(save: var WholeSave, value: PdfObject): PdfRef =
  ## Returns the new reference for an entry of the trailer. A value that stands in the
  ## trailer itself becomes an object, as the new trailer only has references.
  let moved = renumbered(value, save.walk.numbers)
  case moved.kind
  of pkNull:
    result = PdfRef()
  of pkRef:
    result = moved.refVal
  else:
    result = save.writer.add(moved)

proc writeEnd(save: var WholeSave, e: var PdfEdit): string =
  ## Writes the table and the trailer.
  let root =
    if save.walk.root.id.num != 0:
      save.newRef(toPdf(save.walk.root.id))
    else:
      save.newRef(save.walk.namedCatalog(e, save.walk.root.value))
  let info = save.newRef(e.reader.trailer.getOrDefault("Info"))
  result = save.writer.take
  save.digest.update(result)
  var sum: MD5Digest
  save.digest.md5Final(sum)
  var id = PdfFileId(original: save.oldId.original, current: newString(sum.len))
  for i, value in sum:
    id.current[i] = char(value)
  if id.original.len == 0:
    id.original = id.current
  save.writer.finish(
    root, info, some(id), renumbered(save.walk.rest, save.walk.numbers)
  )
  result.add save.writer.take
  save.isFinished = true

proc nextPiece(save: var WholeSave, e: var PdfEdit): string =
  ## Writes the next object, or the end of the file.
  if save.next < save.walk.objects.len:
    save.writeObject(e, save.walk.objects[save.next])
    inc save.next
    result = save.writer.take
    save.digest.update(result)
  else:
    result = save.writeEnd(e)

proc nextChunk(save: var WholeSave, e: var PdfEdit): string =
  ## Gathers small objects into one chunk, and gives a large one by itself without
  ## copying it. Empty at the end.
  result = move(save.held)
  while result.len < ChunkBytes and save.held.len == 0 and not save.isFinished:
    var piece = save.nextPiece(e)
    if result.len == 0:
      result = move(piece)
    elif piece.len < ChunkBytes:
      result.add piece
    else:
      save.held = move(piece)

iterator wholeFile*(e: var PdfEdit, accept: set[SaveLoss] = {}): string =
  ## Yields the changed file as a new one, in chunks to be written one behind the other.
  ## A chunk is given as soon as it holds 64 KB, and a larger stream comes in one piece.
  ## Do not change `e` before the last chunk is there. Afterwards it can be changed further
  ## and saved again.
  ##
  ## Everything that the trailer reaches is written once, as it was changed last, and
  ## numbered anew from 1: first what lay in no object stream, then what each object stream
  ## held. The entries of the trailer are repeated, but those that describe the old table or
  ## the old bytes: `/Size`, `/Prev`, `/XRefStm`, `/DocChecksum` and those of a stream
  ## table. Nothing else is written: the old tables and object streams, and new objects
  ## that nothing refers to are left out.
  ## A reference to an object that is null or absent becomes null, and one to an object that
  ## is itself a reference leads to where that one led. When `/Root` leads to no catalog,
  ## the one that `catalog` finds is taken, and one whose `/Type` is missing or wrong is
  ## written with `/Type /Catalog`. Data of streams is written as stored.
  ## The new file has the pages that `readPages` finds in the changed one, in a sound file
  ## as they are. When anything that the trailer reaches is null, absent or itself a
  ## reference, or the catalog says `/Page` or `/Pages`, pages are named: one whose
  ## `/Type` is missing or wrong is written with `/Type /Page`, also where its `/Contents`,
  ## by which alone it was known for one, become null. Where that is not enough, an entry
  ## that would be null is an empty array: `/Contents` of a page that has `/Kids` too, or
  ## that is the catalog, and `/Kids` of a node. A catalog that says `/Page` or `/Pages` and
  ## stands in its own page tree is named for its place there.
  ##
  ## The header states version 2.0 when the header or the catalog of the old file does, and
  ## 1.7 otherwise. The first half of `/ID` stays. The second is the MD5 digest of both old
  ## halves and of all bytes in front of the new table, so the same input gives the same
  ## file. Without an old first half, both are that digest.
  ##
  ## An unchanged stream stays in the bytes of the file until it is written. What saving
  ## needs beside them is room for the largest stream and the new numbers, the reader's
  ## cache of up to `maxCachedBytes`, and one unpacked object stream beyond it.
  ## An object stream that the cache does not hold is unpacked once to write it, and before
  ## that once for each step from the trailer at which one of its objects is first referred
  ## to. So a chain that alternates between two such streams unpacks one at every step, and
  ## so do streams whose `/Length` lies now in one and now in the other. Where pages are
  ## named, a stream that holds pages or nodes is unpacked once more for each level of the
  ## page tree they are on.
  ## `losses` followed by `wholeFile` looks for what the trailer reaches twice.
  ##
  ## All checks come before the first chunk. Raises `PdfLossError` when something would be
  ## lost that is not in `accept`: `lossSignature` or `lossUnreadable`, as `losses` tells.
  ## An accepted signature is written as it was, but no longer fits the file. Raises
  ## `PdfValueError` for a changed object that cannot be written and for changes that leave
  ## `/Root` without a catalog, `PdfUnsupportedError` for a protected file, and what
  ## `catalog` raises for a file without a catalog.
  var save = e.startWhole(accept)
  while not save.isFinished or save.held.len > 0:
    # Yielded without the variable, a chunk would live on while the next one is made.
    let chunk = save.nextChunk(e)
    yield chunk
