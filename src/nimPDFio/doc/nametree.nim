## Reads the trees in which a file keeps values by name or by number, and bounds what
## looking up the parts of them costs.

import std/[sets, tables]
import ../[limits, objects, reader]

type
  Lookups* = object ## What the names and targets of one file have looked up so far.
    bytes: int

  TreePart* = object ## A piece of a tree.
    value*: PdfObject
    num*: int32 ## For notes: its own number, or that of the object it stands in.

  TreeWalk* = object ## The way through one tree. Construct with `initTreeWalk`.
    pairsKey: string ## Where a node has its pairs.
    wrong, repeated: PdfNoteKind
    met: HashSet[PdfRef] ## The objects used so far: nodes, arrays and names.
    waiting: seq[TreePart] ## Nodes still to be read, the next one last.

func bytes*(seen: Lookups): int {.inline.} =
  ## Approximate memory of all that was looked up.
  seen.bytes

# Trees are read from any `Source` with the `peek`, `addNote` and `limits` of a
# `PdfReader`, so that those of a changed file are told by the same rules.

proc count*[Source](seen: var Lookups, r: Source, bytes: int) =
  ## Adds to what was looked up. Raises `PdfLimitError` past `maxTargetBytes`, and then
  ## at every later call.
  mixin limits
  seen.bytes += bytes
  if seen.bytes > r.limits.maxTargetBytes:
    raise limitError("maxTargetBytes")

proc peek*[Source](seen: var Lookups, r: var Source, value: sink PdfObject): PdfFound =
  ## Looks up a value that the rest of the file can do without, as the reader's `peek`
  ## does: an object that is damaged or beyond a limit is noted and counts as null.
  ## Raises like `count`, as many small values can name one large object.
  mixin peek
  result = r.peek(value)
  if result.id.num != 0:
    seen.count(r, result.value.memoryBytes)

proc initTreeWalk*(
    root: sink PdfObject, holder: int32, pairsKey: string, wrong, repeated: PdfNoteKind
): TreeWalk =
  ## Starts at the root of a tree whose nodes have their pairs in `pairsKey`: `Names` or
  ## `Nums`. `holder` is the number of the object that has the root. A part that cannot be
  ## used is noted as `wrong`, and one that was used before as `repeated`.
  TreeWalk(
    pairsKey: pairsKey,
    wrong: wrong,
    repeated: repeated,
    waiting: @[TreePart(value: root, num: holder)],
  )

proc take[Source](
    walk: var TreeWalk,
    seen: var Lookups,
    r: var Source,
    value: sink PdfObject,
    holder: int32,
    kinds: set[PdfKind],
): TreePart =
  ## Looks up a piece that stands in object `holder`. It is null, with a note, when it is
  ## of another kind, and when its object was used before.
  mixin addNote
  result = TreePart(num: holder)
  let named =
    if value.kind == pkRef:
      value.refVal
    else:
      PdfRef()
  if named.num != 0 and walk.met.containsOrIncl(named):
    # Not loaded again, so that a long list of one large object costs little.
    r.addNote(walk.repeated, named.num)
  else:
    var found = seen.peek(r, value)
    if found.id.num != 0:
      result.num = found.id.num
    if found.id != named and walk.met.containsOrIncl(found.id):
      r.addNote(walk.repeated, found.id.num)
    elif found.value.kind in kinds:
      result.value = move(found.value)
    else:
      r.addNote(walk.wrong, result.num)

proc nextPairs*[Source](
    walk: var TreeWalk, seen: var Lookups, r: var Source, pairs: var TreePart
): bool =
  ## Reads the next array of keys and values in the order of the tree, as they stand there:
  ## a reference is not followed. Returns false when there is none left. An odd entry at
  ## the end of the array is noted, and left to the caller to pass over.
  ## No `/Limits` is relied on. Every node is read once, whatever the depth. What is no
  ## node, or is met again, is left out with a note. Raises `PdfLimitError` past
  ## `maxTargetBytes`, and `PdfUnsupportedError` like `lookUp`.
  mixin addNote
  result = false
  while not result and walk.waiting.len > 0:
    var next = walk.waiting.pop()
    let node = walk.take(seen, r, move(next.value), next.num, {pkDict})
    if node.value.kind == pkDict:
      let own = node.value.dictVal.getOrDefault(walk.pairsKey)
      if own.kind != pkNull:
        pairs = walk.take(seen, r, own, node.num, {pkArray})
        if pairs.value.kind == pkArray:
          result = true
          if pairs.value.arrayVal.len mod 2 != 0:
            r.addNote(walk.wrong, pairs.num)
      let kids = node.value.dictVal.getOrDefault("Kids")
      if kids.kind != pkNull:
        var part = walk.take(seen, r, kids, node.num, {pkArray})
        if part.value.kind == pkArray:
          # From the last to the first, as the next one is taken from the end.
          for i in countdown(part.value.arrayVal.high, 0):
            walk.waiting.add TreePart(
              value: move(part.value.arrayVal[i]), num: part.num
            )

proc readNameTree*[Source](
    r: var Source, seen: var Lookups, root: sink PdfObject, holder: int32
): Table[string, PdfObject] =
  ## Returns the values of a name tree by the bytes of their names, as they stand there:
  ## a reference is not followed. `holder` is the number of the object that has the root.
  ## Neither the order of the names nor any `/Limits` is relied on. The first of two equal
  ## names counts. Every node is read once, whatever the depth. What is no node or name,
  ## or is met again, is left out with a note. Raises `PdfLimitError` past
  ## `maxTargetBytes`, and `PdfUnsupportedError` like `lookUp`.
  mixin addNote
  result = initTable[string, PdfObject]()
  var walk = initTreeWalk(root, holder, "Names", nkNamesWrong, nkNamesRepeated)
  var names = TreePart()
  while walk.nextPairs(seen, r, names):
    for i in countup(0, names.value.arrayVal.len - 2, 2):
      var key = walk.take(
        seen, r, move(names.value.arrayVal[i]), names.num, {pkString, pkName}
      ).value
      if key.kind != pkNull:
        let name =
          if key.kind == pkName:
            string(move(key.nameVal))
          else:
            move(key.strVal)
        if result.hasKeyOrPut(name, move(names.value.arrayVal[i + 1])):
          r.addNote(nkNamesRepeated, names.num)
