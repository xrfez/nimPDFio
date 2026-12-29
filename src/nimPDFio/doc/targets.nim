## Tells where a link or a bookmark leads: to a page, another file, a web address or an
## action of the viewer. Nothing is opened, started or run.

import std/[options, strutils, tables]
import ../[objects, reader, textstring]
import ./[catalog, nametree, pages]

type
  PlaceView* = enum ## How a page is brought into the window.
    pvXyz = "XYZ" ## With `left` and `top` in the window's upper left corner, at `zoom`.
    pvFit = "Fit" ## The whole page.
    pvFitH = "FitH" ## Its full width, with `top` at the upper edge of the window.
    pvFitV = "FitV" ## Its full height, with `left` at the left edge of the window.
    pvFitR = "FitR" ## The rectangle `left`, `bottom`, `right`, `top`.
    pvFitB = "FitB" ## The box around all that the page draws.
    pvFitBH = "FitBH" ## The width of that box, with `top` at the upper edge.
    pvFitBV = "FitBV" ## The height of that box, with `left` at the left edge.

  PagePlace* = object
    ## The part of a page to show. By default the window stays as it is.
    ## The numbers that `view` does not name are none.
    view*: PlaceView
    left*, bottom*, right*, top*: Option[float64]
      ## In the page's own units. None means that the window keeps what it has.
    zoom*: Option[float64] ## 1 is the natural size. None keeps the zoom.

  FilePlace* = object ## A place in another PDF file.
    file*: string
      ## The file's name as written, with `/` between folders. Valid UTF-8 when the file
      ## gives it as Unicode, and otherwise the bytes that stand there.
    page*: Option[int] ## Counted from 0. None when only `name` can tell it.
    name*: string ## The bytes of a name to look up in that file. Empty for a `page`.
    place*: PagePlace
      ## The part of that page to show. The default, which leaves the window as it is, when
      ## there is no usable view (`tfViewWrong`) and when `name` tells the place.

  TargetFault* = enum ## What was wrong with a target. The text says it to a user.
    tfPlaceWrong = "the place is no array that begins with a page"
    tfNameUnknown = "the file has no place of this name"
    tfPageGone = "the page is not among the pages of the file"
    tfViewWrong = "the way to show the page is missing, unknown or incomplete"
    tfNumberWrong = "a number of the place is not usable and counts as left out"
    tfActionWrong = "the action lacks its kind or what that kind needs"
    tfActionUnknown = "the action is of a kind that is not read"
    tfFileWrong = "the file to open is not named"
    tfBaseWrong =
      "the web address is relative, and the file gives no usable base for it"

  TargetKind* = enum ## What kind of place a `Target` leads to.
    tgNone ## Nowhere. Without a fault, there was neither a `/Dest` nor an `/A`.
    tgPage ## A page of this file.
    tgFile ## A place in another file.
    tgWeb ## A web address.
    tgNamed ## A command to the viewer, such as `NextPage`.
    tgLaunch ## A program to start, or a file to open with its program.
    tgScript ## JavaScript, which is not read.

  Target* = object ## Where a link or a bookmark leads. Construct with `target`.
    faults*: set[TargetFault]
      ## What was wrong with it. Empty for a sound one. Without a usable view it holds
      ## `tfViewWrong`, and the place is then the default, whose `pvXyz` without numbers
      ## does not come from the file.
    case kind*: TargetKind
    of tgNone:
      name*: string
        ## The bytes of what a fault is about: the name of the place, or else the kind of
        ## the action. Empty when it has none.
    of tgPage:
      page*: Option[int] ## Counted from 0. None when the page is gone.
      place*: PagePlace
      isCounted: bool ## Whether the file gives the page by its number.
    of tgFile:
      other*: FilePlace
    of tgWeb:
      address*: string ## The bytes that stand there, joined with the file's base.
    of tgNamed:
      command*: string
    of tgLaunch:
      program*: string ## Named as in `FilePlace.file`.
    of tgScript:
      discard

  PdfNames* = object
    ## The named places of one file and the base of its web addresses. Starts empty, and
    ## `target` reads each of them once, when it first needs it. Use one for all targets
    ## of a file.
    seen: Lookups ## All that the targets looked up, with what `lists` counts.
    lists: Lookups ## What reading the lists themselves took, once for the file.
    isOpen: bool ## The next five are set.
    holder, treeHolder: int32
      ## For notes: the numbers of the catalog and of the object that has the tree.
    treeRoot, oldPlaces: PdfObject ## `/Names /Dests` and `/Dests`, not yet read.
    base: string
    isRead: bool ## The next two are set.
    tree: Table[string, PdfObject] ## The places by strings, in a name tree.
    old: Table[string, PdfObject] ## The places by names, as in PDF 1.1.

  Address = object
    ## The parts of a web address, each with its punctuation, so that they make up the
    ## address again when put together. A part that is absent is empty.
    scheme, authority, path, query, fragment: string

func splitAddress(text: string): Address =
  ## Cuts an address as RFC 3986 does in its appendix B.
  result = Address()
  var pos = 0
  let mark = text.find({':', '/', '?', '#'})
  if mark > 0 and text[mark] == ':' and text[0] in Letters and
      allCharsInSet(text[0 ..< mark], Letters + Digits + {'+', '-', '.'}):
    result.scheme = text[0 .. mark]
    pos = mark + 1

  proc cut(ends: set[char], start: int): string =
    var stop = text.find(ends, start)
    if stop < 0:
      stop = text.len
    result = text[pos ..< stop]
    pos = stop

  if text.continuesWith("//", pos):
    result.authority = cut({'/', '?', '#'}, pos + 2)
  result.path = cut({'?', '#'}, pos)
  result.query = cut({'#'}, pos)
  result.fragment = text.substr(pos)

func withoutDots(path: string): string =
  ## Takes the steps `.` and `..` of a path.
  let start = ord(path.startsWith('/'))
  var kept: seq[string] = @[]
  var endsInStep = false
  for segment in path.substr(start).split('/'):
    endsInStep = segment in [".", ".."]
    if not endsInStep:
      kept.add segment
    elif segment == ".." and kept.len > 0:
      kept.setLen(kept.len - 1)
  if endsInStep:
    # The path then names a folder.
    kept.add ""
  result = path[0 ..< start] & kept.join("/")

func joined(base, reference: Address): string =
  ## Resolves a relative address by RFC 3986, 5.2. All other bytes stay as they are.
  # `combine` of std/uri takes `v1./x` for `v1x`, keeps a final `..` and drops the
  # brackets of an IPv6 host.
  var full = reference
  full.scheme = base.scheme
  if reference.authority.len > 0:
    full.path = reference.path.withoutDots
  else:
    full.authority = base.authority
    if reference.path.len == 0:
      full.path = base.path
      if reference.query.len == 0:
        full.query = base.query
    elif reference.path.startsWith('/'):
      full.path = reference.path.withoutDots
    elif base.authority.len > 0 and base.path.len == 0:
      full.path = withoutDots("/" & reference.path)
    else:
      let folder = base.path[0 .. base.path.rfind('/')]
      full.path = withoutDots(folder & reference.path)
  result = full.scheme & full.authority & full.path & full.query & full.fragment

func textBytes*(target: Target): int =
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

func isCounted*(target: Target): bool =
  ## Checks for a page of this file that is given by its number and not as an object, so
  ## that the target leads elsewhere once the pages change.
  target.kind == tgPage and target.isCounted

proc startPage*(names: var PdfNames) =
  ## Forgets what the targets so far looked up, so that a viewer can ask for page after
  ## page without end. What was read once for the whole file stays counted.
  names.seen = names.lists

proc noteWrong[Source](r: var Source, found: PdfFound, holder: int32) =
  ## Notes a list of names under its own number, or that of the object that has it.
  mixin addNote
  r.addNote(nkNamesWrong, if found.id.num != 0: found.id.num else: holder)

proc open[Source](names: var PdfNames, r: var Source) =
  ## Takes from the catalog what targets need, unless that was done before.
  mixin catalog
  if not names.isOpen:
    let catalog = r.catalog
    names.holder = catalog.id.num
    names.oldPlaces = catalog.dict.getOrDefault("Dests")
    names.treeHolder = names.holder
    let before = names.lists.bytes
    let trees = names.lists.peek(r, catalog.dict.getOrDefault("Names"))
    if trees.value.kind == pkDict:
      names.treeRoot = trees.value.dictVal.getOrDefault("Dests")
      if trees.id.num != 0:
        names.treeHolder = trees.id.num
    elif trees.value.kind != pkNull:
      r.noteWrong(trees, names.holder)
    let web = names.lists.peek(r, catalog.dict.getOrDefault("URI")).value
    if web.kind == pkDict:
      let base = names.lists.peek(r, web.dictVal.getOrDefault("Base")).value
      if base.kind == pkString:
        names.base = base.strVal
    names.isOpen = true
    names.seen.count(r, names.lists.bytes - before)

proc read[Source](names: var PdfNames, r: var Source) =
  ## Reads all named places, unless that was done before.
  if not names.isRead:
    names.open(r)
    let before = names.lists.bytes
    if names.treeRoot.kind != pkNull:
      names.tree = r.readNameTree(names.lists, names.treeRoot, names.treeHolder)
    let places = names.lists.peek(r, names.oldPlaces)
    if places.value.kind == pkDict:
      for name, value in places.value.dictVal.pairs:
        names.old[name] = value
    elif places.value.kind != pkNull:
      r.noteWrong(places, names.holder)
    names.isRead = true
    names.seen.count(r, names.lists.bytes - before)

func nameIn(value: PdfObject): string =
  ## The bytes of a name or string, or an empty string for any other value.
  case value.kind
  of pkName:
    string(value.nameVal)
  of pkString:
    value.strVal
  else:
    ""

proc find[Source](names: var PdfNames, r: var Source, name: PdfObject): PdfObject =
  ## Returns what a name or string stands for, or null. Programs accept either kind in
  ## both lists, so the kind only tells which list is asked first.
  names.read(r)
  let key = name.nameIn
  if name.kind == pkName:
    result = names.old.getOrDefault(key)
    if result.kind == pkNull:
      result = names.tree.getOrDefault(key)
  else:
    result = names.tree.getOrDefault(key)
    if result.kind == pkNull:
      result = names.old.getOrDefault(key)
  # Many links can ask for one large value.
  names.seen.count(r, result.memoryBytes)

proc unwrapped[Source](
    names: var PdfNames, r: var Source, value: sink PdfObject
): PdfObject =
  ## Looks up a place, which can be wrapped, once, as the `/D` of a dictionary.
  result = names.seen.peek(r, value).value
  if result.kind == pkDict:
    result = names.seen.peek(r, result.dictVal.getOrDefault("D")).value

proc number[Source](
    names: var PdfNames,
    r: var Source,
    items: seq[PdfObject],
    i: int,
    faults: var set[TargetFault],
): Option[float64] =
  ## Reads a number of a place. One that is missing or null means "as it is".
  result = none(float64)
  if i < items.len:
    let value = names.seen.peek(r, items[i]).value
    case value.kind
    of pkInt:
      result = some(float64(value.intVal))
    of pkReal:
      result = some(value.realVal)
    of pkNull:
      discard
    else:
      faults.incl tfNumberWrong

func viewOf(value: PdfObject): Option[PlaceView] =
  result = none(PlaceView)
  if value.kind == pkName:
    for view in PlaceView:
      if $view == string(value.nameVal):
        result = some(view)

proc readPlace[Source](
    names: var PdfNames,
    r: var Source,
    items: seq[PdfObject],
    faults: var set[TargetFault],
): PagePlace =
  ## Reads what follows the page in the array of a place. Without a usable view the
  ## window stays as it is.
  template number(i: int): Option[float64] =
    names.number(r, items, i, faults)

  result = PagePlace()
  let view =
    if items.len > 1:
      names.seen.peek(r, items[1]).value.viewOf
    else:
      none(PlaceView)
  if view.isNone:
    faults.incl tfViewWrong
  else:
    result.view = view.get
    case view.get
    of pvXyz:
      result.left = number(2)
      result.top = number(3)
      let zoom = number(4).get(0)
      if zoom > 0:
        result.zoom = some(zoom)
      elif zoom < 0:
        faults.incl tfNumberWrong
    of pvFit, pvFitB:
      discard
    of pvFitH, pvFitBH:
      result.top = number(2)
    of pvFitV, pvFitBV:
      result.left = number(2)
    of pvFitR:
      let sides = [number(2), number(3), number(4), number(5)]
      if none(float64) in sides:
        # Half a rectangle cannot be shown.
        result = PagePlace()
        faults.incl tfViewWrong
      else:
        # Any two opposite corners are accepted, as for the boxes of a page.
        result.left = some(min(sides[0].get, sides[2].get))
        result.bottom = some(min(sides[1].get, sides[3].get))
        result.right = some(max(sides[0].get, sides[2].get))
        result.top = some(max(sides[1].get, sides[3].get))

proc pageNumber[Source](
    names: var PdfNames,
    r: var Source,
    pages: PdfPages,
    value: PdfObject,
    isCounted: var bool,
): Option[int] =
  ## Finds a page by its reference, or by its number from 0, which programs accept too.
  ## `isCounted` tells a number, also one that no page has.
  var number = -1
  if value.kind == pkRef:
    number = pages.find(value.refVal)
  if number < 0:
    let found = names.seen.peek(r, value)
    isCounted = found.value.kind == pkInt
    if isCounted:
      if found.value.intVal in 0'i64 ..< int64(pages.pageCount):
        number = int(found.value.intVal)
    else:
      number = pages.find(found.id)
  result =
    if number >= 0:
      some(number)
    else:
      none(int)

proc pageTarget[Source](
    names: var PdfNames, r: var Source, pages: PdfPages, place: PdfObject, name = ""
): Target =
  ## Reads the array of a place in this file. `name` is what led to it.
  if place.kind == pkArray and place.arrayVal.len > 0:
    result = Target(kind: tgPage)
    result.page = names.pageNumber(r, pages, place.arrayVal[0], result.isCounted)
    if result.page.isNone:
      result.faults.incl tfPageGone
    result.place = names.readPlace(r, place.arrayVal, result.faults)
  else:
    result = Target(kind: tgNone, name: name, faults: {tfPlaceWrong})

proc placeTarget[Source](
    names: var PdfNames, r: var Source, pages: PdfPages, value: sink PdfObject
): Target =
  ## Follows a place of this file: an array, or a name for one.
  let place = names.unwrapped(r, value)
  if place.kind in {pkName, pkString}:
    let named = names.find(r, place)
    if named.kind == pkNull:
      result = Target(kind: tgNone, name: place.nameIn, faults: {tfNameUnknown})
    else:
      result = names.pageTarget(r, pages, names.unwrapped(r, named), place.nameIn)
  else:
    result = names.pageTarget(r, pages, place)

proc fileName[Source](
    names: var PdfNames, r: var Source, value: sink PdfObject
): string =
  ## Reads a file specification: a string, or a dictionary whose Unicode name counts
  ## first. Empty when it names no file.
  result = ""
  let spec = names.seen.peek(r, value).value
  if spec.kind == pkString:
    # Only a mark tells Unicode here. Other bytes are in the writer's own encoding.
    let isMarked =
      spec.strVal.startsWith("\xfe\xff") or spec.strVal.startsWith("\xff\xfe") or
      spec.strVal.startsWith("\xef\xbb\xbf")
    result =
      if isMarked:
        decodeTextString(spec.strVal).text
      else:
        spec.strVal
  elif spec.kind == pkDict:
    let unicode = names.seen.peek(r, spec.dictVal.getOrDefault("UF")).value
    if unicode.kind == pkString:
      result = decodeTextString(unicode.strVal).text
    for key in ["F", "Unix", "Mac", "DOS"]:
      if result.len == 0:
        let name = names.seen.peek(r, spec.dictVal.getOrDefault(key)).value
        if name.kind == pkString:
          result = names.fileName(r, name)

proc fileTarget[Source](names: var PdfNames, r: var Source, action: PdfDict): Target =
  ## Reads a place in another file. Its pages can be told by their numbers alone.
  result = Target(kind: tgFile)
  result.other.file = names.fileName(r, action.getOrDefault("F"))
  if result.other.file.len == 0:
    result.faults.incl tfFileWrong
  let place = names.unwrapped(r, action.getOrDefault("D"))
  case place.kind
  of pkName, pkString:
    result.other.name = place.nameIn
  of pkArray:
    if place.arrayVal.len > 0:
      let page = names.seen.peek(r, place.arrayVal[0]).value
      if page.kind == pkInt and page.intVal in 0'i64 .. int64(high(int32)):
        result.other.page = some(int(page.intVal))
    if result.other.page.isNone:
      result.faults.incl tfPageGone
    result.other.place = names.readPlace(r, place.arrayVal, result.faults)
  else:
    result.faults.incl tfPlaceWrong

proc webTarget[Source](
    names: var PdfNames, r: var Source, address: sink string
): Target =
  result = Target(kind: tgWeb, address: address)
  let reference = splitAddress(result.address)
  if reference.scheme.len == 0:
    names.open(r)
    let base = splitAddress(names.base)
    if base.scheme.len == 0:
      result.faults.incl tfBaseWrong
    else:
      # Each address holds the whole base.
      names.seen.count(r, names.base.len)
      result.address = base.joined(reference)

proc programName[Source](names: var PdfNames, r: var Source, action: PdfDict): string =
  ## The file that a launch action starts, for any system or else for one of them.
  result = names.fileName(r, action.getOrDefault("F"))
  for key in ["Win", "Mac", "Unix"]:
    if result.len == 0:
      # Only for Windows does the standard say what stands there: a dictionary with /F.
      result = names.fileName(r, action.getOrDefault(key))

proc actionTarget[Source](
    names: var PdfNames, r: var Source, pages: PdfPages, action: PdfDict
): Target =
  ## Reads an action. What `/Next` holds is not followed.
  let kind = names.seen.peek(r, action.getOrDefault("S")).value.nameIn
  result = Target(kind: tgNone, name: kind, faults: {tfActionWrong})
  case kind
  of "GoTo":
    result = names.placeTarget(r, pages, action.getOrDefault("D"))
  of "GoToR":
    result = names.fileTarget(r, action)
  of "URI":
    let address = names.seen.peek(r, action.getOrDefault("URI")).value
    if address.kind == pkString:
      result = names.webTarget(r, address.strVal)
  of "Named":
    let command = names.seen.peek(r, action.getOrDefault("N")).value.nameIn
    if command.len > 0:
      result = Target(kind: tgNamed, command: command)
  of "Launch":
    result = Target(kind: tgLaunch, program: names.programName(r, action))
    if result.program.len == 0:
      result.faults.incl tfFileWrong
  of "JavaScript":
    result = Target(kind: tgScript)
  elif kind.len > 0:
    result.faults = {tfActionUnknown}

proc readTarget*[Source](
    r: var Source, pages: PdfPages, names: var PdfNames, dict: PdfDict
): Target =
  ## `target` for any `Source` with the `catalog`, `peek`, `addNote` and `limits` of a
  ## `PdfReader`, so that the targets of a changed file are told by the same rules.
  result = Target(kind: tgNone)
  let place = names.seen.peek(r, dict.getOrDefault("Dest")).value
  if place.kind != pkNull:
    result = names.placeTarget(r, pages, place)
  else:
    let action = names.seen.peek(r, dict.getOrDefault("A")).value
    if action.kind == pkDict:
      result = names.actionTarget(r, pages, action.dictVal)
    elif action.kind != pkNull:
      result.faults.incl tfActionWrong

proc target*(
    r: var PdfReader, pages: PdfPages, names: var PdfNames, dict: PdfDict
): Target =
  ## Tells where a bookmark or a link leads, from its dictionary. `/Dest` counts before
  ## `/A`. `pages` and `names` must belong to the same reader.
  ## What is wrong is told by `faults`, and the usable rest is there all the same: a page
  ## without a usable view is shown as it is, and one that is gone never becomes another
  ## page. A fault in the lists of named places is noted once, in the reader's `notes`.
  ## Of an action only what stands in it is told: its `/Next` is not followed.
  ## An object beyond a limit counts as null, with a note. Raises `PdfLimitError` when all
  ## that was looked up for `names` exceeds `maxTargetBytes`, `PdfSyntaxError` when the
  ## file has no catalog, and `PdfUnsupportedError` like `lookUp`. `annotations` starts
  ## that count anew, except for the lists of named places.
  r.readTarget(pages, names, dict)
