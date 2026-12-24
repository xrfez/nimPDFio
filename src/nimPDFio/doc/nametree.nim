## Reads the trees in which a file keeps values by name, and bounds what looking up the
## parts of them costs.

import std/[sets, tables]
import ../[limits, objects, reader]

type
  Lookups* = object ## What the names and targets of one file have looked up so far.
    bytes: int
    nulls: HashSet[PdfRef]
      ## Every reference of a chain that led to nothing, so that a damaged object is
      ## parsed only once however often it is named.

  Part = object ## A piece of the tree.
    value: PdfObject
    num: int32 ## For notes: its own number, or that of the object it stands in.

  Walk = object
    names: Table[string, PdfObject]
    met: HashSet[PdfRef] ## The objects used so far: nodes, arrays and keys.
    waiting: seq[Part] ## Nodes still to be read, the next one last.

proc count*(seen: var Lookups, r: PdfReader, bytes: int) =
  ## Adds to what was looked up. Raises `PdfLimitError` past `maxTargetBytes`, and then
  ## at every later call.
  seen.bytes += bytes
  if seen.bytes > r.limits.maxTargetBytes:
    raise limitError("maxTargetBytes")

proc followChain*(
    seen: var Lookups,
    r: var PdfReader,
    value: sink PdfObject,
    met: var HashSet[PdfRef],
    checkMet: bool,
): PdfFound =
  ## Follows `value` while it is a reference. Every reference of a chain that led to
  ## nothing is remembered, so that object is parsed once however often it is named.
  ## When `checkMet`, a reference already in `met` is a bookmark used before: it is noted
  ## and the chain is not remembered as leading to nothing. A stream comes back without
  ## its data, as `lookUp` leaves it.
  let start =
    if value.kind == pkRef:
      value.refVal
    else:
      PdfRef()
  result = PdfFound(value: value)
  var passed: seq[PdfRef] = @[]
  var repeated = false
  while result.value.kind == pkRef:
    let at = result.value.refVal
    if not checkMet and at in passed:
      r.addNote(nkObjectUnreadable, at.num)
      result = PdfFound(id: at)
    elif not checkMet and passed.len >= r.limits.maxReferenceHops:
      r.addNote(nkObjectUnreadable, start.num)
      result = PdfFound(id: start)
    else:
      passed.add at
      if at in seen.nulls:
        result = PdfFound(id: at)
      elif checkMet and met.containsOrIncl(at):
        r.addNote(nkBookmarkRepeated, at.num)
        repeated = true
        result = PdfFound(id: at)
      else:
        result = PdfFound(id: at)
        try:
          result.value = r.load(at)
        except PdfSyntaxError, PdfLimitError:
          r.addNote(nkObjectUnreadable, at.num)
          result.value = toPdf()
        if result.value.kind == pkStream:
          result.value = toPdf(move(result.value.streamDict), "")
  if result.value.kind == pkNull and not repeated:
    for at in passed:
      seen.nulls.incl at

proc peek*(seen: var Lookups, r: var PdfReader, value: sink PdfObject): PdfFound =
  ## Looks up a value that the rest of the file can do without, so an object beyond a
  ## limit is noted and counts as null. Every reference of a chain that led to nothing
  ## is remembered. Raises like `count`, as many small values can name one large object.
  if value.kind != pkRef:
    result = PdfFound(value: value)
  elif value.refVal in seen.nulls:
    result = PdfFound(id: value.refVal)
  else:
    var met = initHashSet[PdfRef]()
    result = seen.followChain(r, value, met, checkMet = false)
    seen.count(r, result.value.memoryBytes)

proc take(
    walk: var Walk,
    seen: var Lookups,
    r: var PdfReader,
    value: sink PdfObject,
    holder: int32,
    kinds: set[PdfKind],
): Part =
  ## Looks up a piece that stands in object `holder`. It is null, with a note, when it is
  ## of another kind, and when its object was used before.
  result = Part(num: holder)
  let named =
    if value.kind == pkRef:
      value.refVal
    else:
      PdfRef()
  if named.num != 0 and walk.met.containsOrIncl(named):
    # Not loaded again, so that a long list of one large object costs little.
    r.addNote(nkNamesRepeated, named.num)
  else:
    var found = seen.peek(r, value)
    if found.id.num != 0:
      result.num = found.id.num
    if found.id != named and walk.met.containsOrIncl(found.id):
      r.addNote(nkNamesRepeated, found.id.num)
    elif found.value.kind in kinds:
      result.value = move(found.value)
    else:
      r.addNote(nkNamesWrong, result.num)

proc addNames(walk: var Walk, seen: var Lookups, r: var PdfReader, names: var Part) =
  ## Adds the pairs of a `/Names` array. The first of two equal names counts.
  let len = names.value.arrayVal.len
  if len mod 2 != 0:
    r.addNote(nkNamesWrong, names.num)
  for i in countup(0, len - 2, 2):
    var key = walk.take(
      seen, r, move(names.value.arrayVal[i]), names.num, {pkString, pkName}
    ).value
    if key.kind != pkNull:
      let name =
        if key.kind == pkName:
          string(move(key.nameVal))
        else:
          move(key.strVal)
      if walk.names.hasKeyOrPut(name, move(names.value.arrayVal[i + 1])):
        r.addNote(nkNamesRepeated, names.num)

proc readNameTree*(
    r: var PdfReader, seen: var Lookups, root: sink PdfObject, holder: int32
): Table[string, PdfObject] =
  ## Returns the values of a name tree by the bytes of their names, as they stand there:
  ## a reference is not followed. `holder` is the number of the object that has the root.
  ## Neither the order of the names nor any `/Limits` is relied on. Every node is read
  ## once, whatever the depth. What is no node or name, or is met again, is left out with
  ## a note. Raises `PdfLimitError` past `maxTargetBytes`, and `PdfUnsupportedError` like
  ## `lookUp`.
  var walk = Walk(waiting: @[Part(value: root, num: holder)])
  while walk.waiting.len > 0:
    var next = walk.waiting.pop()
    let node = walk.take(seen, r, move(next.value), next.num, {pkDict})
    if node.value.kind == pkDict:
      let names = node.value.dictVal.getOrDefault("Names")
      if names.kind != pkNull:
        var part = walk.take(seen, r, names, node.num, {pkArray})
        if part.value.kind == pkArray:
          walk.addNames(seen, r, part)
      let kids = node.value.dictVal.getOrDefault("Kids")
      if kids.kind != pkNull:
        var part = walk.take(seen, r, kids, node.num, {pkArray})
        if part.value.kind == pkArray:
          # From the last to the first, as the next one is taken from the end.
          for i in countdown(part.value.arrayVal.high, 0):
            walk.waiting.add Part(value: move(part.value.arrayVal[i]), num: part.num)
  result = move(walk.names)
