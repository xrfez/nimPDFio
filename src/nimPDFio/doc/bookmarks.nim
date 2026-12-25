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

  Part = object ## A piece of the list.
    value: PdfObject
    num: int32 ## For notes: its own number, or that of the object it stands in.

  Step = object ## A place where the walk goes on.
    next: Part ## Not yet looked up.
    level: int

  Walk = object
    found: seq[Bookmark]
    met: HashSet[PdfRef]
      ## The objects loaded so far as the root or a bookmark, or on the way to one.
    waiting: seq[Step] ## The next one last, and at most one of each level.
    seen: Lookups ## What the bookmarks hold besides their targets.
    names: PdfNames

proc takeDict(walk: var Walk, r: var PdfReader, next: sink Part): Part =
  ## Looks up the root of the list or a bookmark. It is null where a chain ends: with a
  ## note when what stands there is no dictionary or was used before.
  result = next
  if result.value.kind != pkRef:
    # It was copied out of all that it stands in.
    walk.seen.count(r, result.value.memoryBytes)
  # Step by step and not by `peek`: an object used before is not loaded again, so that a
  # long list of references to one large object costs little.
  var passed: seq[PdfRef] = @[]
  var isRepeated = false
  while result.value.kind == pkRef:
    let at = result.value.refVal
    result = Part(num: at.num)
    if walk.met.containsOrIncl(at):
      r.addNote(nkBookmarkRepeated, at.num)
      isRepeated = true
    else:
      passed.add at
      try:
        result.value = r.load(at)
      except PdfSyntaxError, PdfLimitError:
        r.addNote(nkObjectUnreadable, at.num)
  if result.value.kind == pkNull and not isRepeated:
    # A way to nothing is no bookmark: another one may lead there, and adds no note.
    for at in passed:
      walk.met.excl at
  elif result.value.kind notin {pkNull, pkDict}:
    r.addNote(nkBookmarkList, result.num)
    result.value = toPdf()

proc entry(walk: var Walk, r: var PdfReader, item: Part, key: string): Part =
  var found = walk.seen.peek(r, item.value.dictVal.getOrDefault(key))
  result = Part(value: move(found.value), num: item.num)
  if found.id.num != 0:
    result.num = found.id.num

proc readTitle(walk: var Walk, r: var PdfReader, item: Part): string =
  let title = walk.entry(r, item, "Title")
  result = ""
  if title.value.kind == pkString:
    var decoded = decodeTextString(title.value.strVal)
    if decoded.repaired:
      r.addNote(nkBookmarkEntry, title.num)
    result = move(decoded.text)
  elif title.value.kind != pkNull:
    r.addNote(nkBookmarkEntry, title.num)

proc readNumber(walk: var Walk, r: var PdfReader, item: Part, key: string): int64 =
  ## Reads a whole number. One that is missing or unusable is 0.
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

proc readColor(walk: var Walk, r: var PdfReader, item: Part): Option[Rgb] =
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

func textBytes(target: Target): int =
  ## What the texts of a target take. They can come from a small packed object.
  case target.kind
  of tgNone:
    target.name.len
  of tgFile:
    target.other.file.len + target.other.name.len
  of tgWeb:
    target.address.len
  of tgNamed:
    target.command.len
  of tgLaunch:
    target.program.len
  of tgPage, tgScript:
    0

proc read(walk: var Walk, r: var PdfReader, pages: PdfPages, item: Part, level: int) =
  ## Adds a bookmark to the list.
  const
    Italic = 1
    Bold = 2
  let style = walk.readNumber(r, item, "F")
  let bookmark = Bookmark(
    title: walk.readTitle(r, item),
    level: level,
    isOpen: walk.readNumber(r, item, "Count") > 0,
    bold: (style and Bold) != 0,
    italic: (style and Italic) != 0,
    color: walk.readColor(r, item),
    target: r.target(pages, walk.names, item.value.dictVal),
  )
  walk.seen.count(r, sizeof(Bookmark) + bookmark.title.len + bookmark.target.textBytes)
  walk.found.add bookmark

proc follow(walk: var Walk, r: var PdfReader, item: Part, key: string, level: int) =
  ## Has the walk go on where an entry of `item` leads, unless that is too deep.
  let value = item.value.dictVal.getOrDefault(key)
  if value.kind != pkNull:
    if level < r.limits.maxDepth:
      walk.waiting.add Step(next: Part(value: value, num: item.num), level: level)
    else:
      r.addNote(nkBookmarkDepth, item.num)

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
  var walk = Walk()
  let catalog = r.catalog
  let outlines = catalog.dict.getOrDefault("Outlines")
  let root = walk.takeDict(r, Part(value: outlines, num: catalog.id.num))
  if root.value.kind == pkDict:
    walk.follow(r, root, "First", 0)
  while walk.waiting.len > 0:
    let step = walk.waiting.pop()
    let item = walk.takeDict(r, step.next)
    if item.value.kind == pkDict:
      walk.read(r, pages, item, step.level)
      # The last one added is taken next: what stands below a bookmark comes first.
      walk.follow(r, item, "Next", step.level)
      walk.follow(r, item, "First", step.level + 1)
  result = move(walk.found)
