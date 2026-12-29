## Lists the bookmarks of a file, which a viewer shows beside the pages.

import std/[options, sets]
import ../[limits, objects, reader, textstring]
import ../paint/color
import ../read/objectstream
import ./[catalog, nametree, pages, targets]

type
  Bookmark* = object ## One line of the list. Construct with `bookmarks`.
    title*: string
      ## Valid UTF-8, with any line ends it has. Empty when the file gives no usable one.
    level*: int
      ## 0 for the outermost ones. A bookmark stands below the nearest one before it whose
      ## level is one less.
    isOpen*: bool ## Whether the bookmarks below it show before anybody opens it.
    bold*: bool ## Whether the title is drawn bold.
    italic*: bool ## Whether the title is drawn italic.
    color*: Option[Rgb] ## Of the title. None when the file gives no usable one.
    target*: Target ## Where it leads.

  OutlinePart* = object
    ## The root of the list, a bookmark, or an end that hides what follows.
    value*: PdfObject ## The dictionary, or null for such an end.
    id*: PdfRef ## The object that it is. Its number is 0 when it is written in place.
    num*: int32 ## For notes: its own number, or that of the object it stands in.
    level*: int ## As in `Bookmark`, and -1 for the root.
    link*: PdfObject
      ## For an end that hides what follows: the value that leads there. Otherwise null.

  OutlineWalk* = object ## The way through the list. Starts empty.
    met: HashSet[PdfRef]
      ## The objects loaded so far as the root or a bookmark, or on the way to one.
    waiting: seq[OutlinePart]
      ## Where the walk goes on, not yet looked up. The next one last, and at most one of
      ## each level.
    seen*: Lookups ## What the bookmarks hold besides their targets.

# The list is walked in any `Source` with the `catalog`, `load`, `peek`, `addNote` and
# `limits` of a `PdfReader`, so that the bookmarks of a changed file are told by the same
# rules.

proc takeDict[Source](
    walk: var OutlineWalk, r: var Source, next: sink OutlinePart
): OutlinePart =
  ## Looks up the root of the list or a bookmark. It is null where a chain ends: with a
  ## note when what stands there is no dictionary or was used before.
  mixin load, addNote
  result = next
  var link = toPdf()
  if result.value.kind == pkRef:
    link = result.value
  else:
    # It was copied out of all that it stands in.
    walk.seen.count(r, result.value.memoryBytes)
  # Step by step and not by `peek`: an object used before is not loaded again, so that a
  # long list of references to one large object costs little.
  var passed: seq[PdfRef] = @[]
  var isRepeated = false
  while result.value.kind == pkRef:
    let at = result.value.refVal
    result.value = toPdf()
    result.id = at
    result.num = at.num
    if walk.met.containsOrIncl(at):
      r.addNote(nkBookmarkRepeated, at.num)
      isRepeated = true
    else:
      passed.add at
      try:
        result.value = r.load(at)
      except PdfSyntaxError, PdfLimitError:
        r.addNote(nkObjectUnreadable, at.num)
        result.link = link
      except PdfUnsupportedError:
        when Source is PdfReader:
          raise
        else:
          # Nothing but the bookmarks may need this object.
          r.addNote(nkObjectUnreadable, at.num)
          result.link = link
  if result.value.kind == pkNull and not isRepeated:
    # A way to nothing is no bookmark: another one may lead there, and adds no note.
    for at in passed:
      walk.met.excl at
  elif result.value.kind notin {pkNull, pkDict}:
    r.addNote(nkBookmarkList, result.num)
    result.link =
      if link.kind == pkRef:
        link
      else:
        move(result.value)
    result.value = toPdf()

func follow(walk: var OutlineWalk, item: OutlinePart, key: string, level: int) =
  ## Has the walk go on where an entry of `item` leads.
  if item.value.kind == pkDict:
    let value = item.value.dictVal.getOrDefault(key)
    if value.kind != pkNull:
      walk.waiting.add OutlinePart(value: value, num: item.num, level: level)

proc startOutline*[Source](walk: var OutlineWalk, r: var Source): OutlinePart =
  ## Returns the root of the list, whose `value` is null when the file has none, and has
  ## `nextPart` begin below it. Raises like `bookmarks`.
  mixin catalog
  let catalog = r.catalog
  let outlines = catalog.dict.getOrDefault("Outlines")
  result =
    walk.takeDict(r, OutlinePart(value: outlines, num: catalog.id.num, level: -1))
  walk.follow(result, "First", 0)

proc nextPart*[Source](
    walk: var OutlineWalk, r: var Source, part: var OutlinePart
): bool =
  ## Takes the next bookmark, by the rules of `bookmarks`, or an end that hides what
  ## follows: an object that is unreadable or no bookmark, or one that lies too deep.
  ## Returns false when there is none left.
  mixin addNote, limits
  result = false
  while not result and walk.waiting.len > 0:
    part = walk.waiting.pop()
    if part.level < r.limits.maxDepth:
      part = walk.takeDict(r, move(part))
      # The last one added is taken next: what stands below a bookmark comes first.
      walk.follow(part, "Next", part.level)
      walk.follow(part, "First", part.level + 1)
    else:
      r.addNote(nkBookmarkDepth, part.num)
      part.link = move(part.value)
    result = part.value.kind == pkDict or part.link.kind != pkNull

proc entry[Source](
    walk: var OutlineWalk, r: var Source, item: OutlinePart, key: string
): OutlinePart =
  var found = walk.seen.peek(r, item.value.dictVal.getOrDefault(key))
  result = OutlinePart(value: move(found.value), num: item.num)
  if found.id.num != 0:
    result.num = found.id.num

proc readTitle(walk: var OutlineWalk, r: var PdfReader, item: OutlinePart): string =
  let title = walk.entry(r, item, "Title")
  result = ""
  if title.value.kind == pkString:
    var decoded = decodeTextString(title.value.strVal)
    if decoded.repaired:
      r.addNote(nkBookmarkEntry, title.num)
    result = move(decoded.text)
  elif title.value.kind != pkNull:
    r.addNote(nkBookmarkEntry, title.num)

proc readNumber*[Source](
    walk: var OutlineWalk, r: var Source, item: OutlinePart, key: string
): int64 =
  ## Reads a whole number. One that is missing or unusable is 0.
  mixin addNote
  let value = walk.entry(r, item, key)
  let number = value.value.wholeNumber
  result = number.get(0)
  if number.isNone and value.value.kind != pkNull:
    r.addNote(nkBookmarkEntry, value.num)

func share(value: PdfObject): float64 =
  ## The amount of a primary colour, or -1 for what is no number.
  case value.kind
  of pkInt:
    float64(value.intVal)
  of pkReal:
    value.realVal
  else:
    -1

proc readColor(
    walk: var OutlineWalk, r: var PdfReader, item: OutlinePart
): Option[Rgb] =
  let color = walk.entry(r, item, "C")
  result = none(Rgb)
  var noted = color.num
  if color.value.kind == pkArray and color.value.arrayVal.len == 3:
    var shares: array[3, float64]
    var areUsable = true
    for i, value in color.value.arrayVal:
      let found = walk.seen.peek(r, value)
      shares[i] = found.value.share
      if shares[i] notin 0.0 .. 1.0 and found.id.num != 0:
        noted = found.id.num
      areUsable = areUsable and shares[i] in 0.0 .. 1.0
    if areUsable:
      result = some(Rgb(red: shares[0], green: shares[1], blue: shares[2]))
  if result.isNone and color.value.kind != pkNull:
    r.addNote(nkBookmarkEntry, noted)

proc read(
    walk: var OutlineWalk,
    r: var PdfReader,
    pages: PdfPages,
    names: var PdfNames,
    item: OutlinePart,
): Bookmark =
  const
    Italic = 1
    Bold = 2
  let style = walk.readNumber(r, item, "F")
  result = Bookmark(
    title: walk.readTitle(r, item),
    level: item.level,
    isOpen: walk.readNumber(r, item, "Count") > 0,
    bold: (style and Bold) != 0,
    italic: (style and Italic) != 0,
    color: walk.readColor(r, item),
    target: r.target(pages, names, item.value.dictVal),
  )
  walk.seen.count(r, sizeof(Bookmark) + result.title.len + result.target.textBytes)

proc bookmarks*(r: var PdfReader, pages: PdfPages): seq[Bookmark] =
  ## Lists the bookmarks from the catalog's `/Outlines` in the order in which a viewer
  ## shows them when all are open. Empty when the file has none. `pages` must belong to
  ## the same reader.
  ## Only `/First` and `/Next` are followed, and each bookmark is listed once. A chain ends
  ## where it leads to one listed before or to something that is no bookmark: what would
  ## follow there cannot be reached, and the rest of the list goes on. A bookmark at a
  ## 0-based level at or past `maxDepth` is left out. An unusable title, colour, style or
  ## open state counts as absent. Each of these adds a note, but for a null or missing
  ## object, which ends a chain like no entry at all. What is wrong with a target is told
  ## by its `faults`, and the bookmark is there all the same.
  ## Raises `PdfLimitError` when the list with all that was looked up for it exceeds
  ## `maxTargetBytes`, or when that is so for its targets, `PdfSyntaxError` when the file
  ## has no catalog, and `PdfUnsupportedError` like `lookUp`.
  result = @[]
  var walk = OutlineWalk()
  var names = PdfNames()
  var part = walk.startOutline(r)
  while walk.nextPart(r, part):
    if part.value.kind == pkDict:
      result.add walk.read(r, pages, names, part)
