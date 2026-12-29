## Holds an opened file together with its changed and new objects.

import std/[algorithm, hashes, sets, tables]
import ../[limits, objects, reader, xref]
import ../doc/[catalog, pages]
from ../parser import parseObject

const MaxFileNumber = 8_388_607
  ## The highest object number that the standard lets a file have (ISO 32000-1, annex C).

type
  PdfEdit* = object
    ## An opened file and its changes. Construct with `editPdf`.
    ## It owns the reader, and holds only the objects that were changed or made new: all
    ## others stay in the bytes of the file. The changes are in memory alone, and the bytes
    ## of the file are never touched.
    ## It can be moved or borrowed by a proc. It cannot be copied.
    reader: PdfReader
    changed: Table[PdfRef, PdfObject] ## The changed and the new objects.
    inFile: seq[PdfRef] ## What `refs` of the reader gave last, ascending by number.
    highest: int32
      ## No number up to this one is given to a new object. The part of the file in it is
      ## known once `isWalked`.
    isWalked: bool
    walked: int ## Objects that the walk of the first `add` has read, for the tests.
    pages: PdfPages ## The pages as they stand, once `isListed`.
    isListed: bool ## False again when a change can have changed the pages.
    followed: HashSet[PdfRef]
      ## At least the objects that `pages` was read from: all that `lookUp` came by since.
    removed: HashSet[PdfRef] ## The pages that `removePage` made null.
    leftBehind: HashSet[PdfRef]
      ## What those pages alone showed. The rest of the file may still refer to it.

  Stored* = object ## An object of the file.
    value*: PdfObject ## A stream is here without its data.
    data*: Slice[int] ## Where the data of a stream lies in the bytes of the file.

  SaveWay* = enum ## How a changed file is saved.
    saveWhole ## As a new file, which holds nothing that is no longer reached.

  SaveLoss* = enum
    ## What saving would lose or leave behind. The text of each says it to a user.
    lossSignature = "a digital signature in the file breaks"
    lossUnreadable = "an object that cannot be read is replaced by null"
    lossRemovedStays = "removed content can still be read from the saved file"

  PdfLossError* = object of PdfError
    ## Saving would lose what the caller did not accept. Nothing was written.
    losses*: set[SaveLoss] ## What was not accepted.

proc editPdf*(reader: sink PdfReader): PdfEdit =
  ## Starts changing a file that is open already, and takes ownership of its reader.
  PdfEdit(reader: reader)

proc editPdf*(data: sink string, limits = PdfLimits()): PdfEdit =
  ## Opens a file from its bytes to change it, and takes ownership of them. Raises like
  ## `openPdf`.
  editPdf(openPdf(data, limits))

func reader*(e: PdfEdit): lent PdfReader =
  ## Borrows the reader, which knows nothing of the changes.
  result = e.reader

proc reader*(e: var PdfEdit): var PdfReader =
  ## Borrows the reader to look objects of the file up, as it notes and keeps what it reads.
  result = e.reader

func changes*(e: PdfEdit): lent Table[PdfRef, PdfObject] =
  ## Borrows the changed and the new objects, so that a large one is not copied.
  e.changed

func change*(e: PdfEdit, at: PdfRef): lent PdfObject =
  ## Borrows an object that `changes` has, which the caller has asked before.
  {.cast(raises: []).}:
    result = e.changed[at]

func notes*(e: PdfEdit): seq[PdfNote] =
  ## Lists the faults of the file that were worked around so far, as `notes` of the
  ## reader does. `load`, `resolve` and the first `add` can add to the list.
  e.reader.notes

proc load*(e: var PdfEdit, at: PdfRef): PdfObject =
  ## Returns a copy of the object that `at` refers to, as it was changed last. One that was
  ## not changed is read from the file, and gives and raises what `load` of the reader does.
  e.changed.withValue(at, value):
    result = value[]
  do:
    result = e.reader.load(at)

proc resolve*(e: var PdfEdit, value: sink PdfObject): PdfObject =
  ## Follows `value` while it is a reference, through changed objects and those of the file,
  ## and returns the first object that is none. Any other value comes back as it is. Raises
  ## like `load`, and `PdfLimitError` after `maxReferenceHops` references, which also ends
  ## a circle of them.
  result = value
  var hops = 0
  while result.kind == pkRef:
    if hops >= e.reader.limits.maxReferenceHops:
      raise limitError("maxReferenceHops")
    inc hops
    result = e.load(result.refVal)

proc readUnchanged*(e: var PdfEdit, at: PdfRef): Stored =
  ## Reads an object of the file and copies no stream data. One that cannot be read is
  ## null and noted.
  try:
    result = Stored(data: e.reader.streamPlace(at))
    if result.data.len > 0:
      # A stream is no reference, so `lookUp` follows nothing here.
      result.value = e.reader.lookUp(toPdf(at)).value
    else:
      result.value = e.reader.load(at)
  except PdfSyntaxError, PdfLimitError, PdfUnsupportedError:
    result = Stored(data: 0 .. -1)
    e.reader.addNote(nkObjectUnreadable, at.num)

proc lookUp*(e: var PdfEdit, value: PdfObject): PdfFound =
  ## Follows `value` through changed objects and those of the file, up to
  ## `maxReferenceHops` references. What cannot be read counts as null.
  result = PdfFound(value: value)
  var hops = 0
  while result.value.kind == pkRef and hops < e.reader.limits.maxReferenceHops:
    inc hops
    result.id = result.value.refVal
    e.followed.incl result.id
    if result.id in e.changed:
      result.value = e.changed.getOrDefault(result.id)
    else:
      result.value = e.readUnchanged(result.id).value

proc isCatalog(e: var PdfEdit, value: PdfObject): bool =
  ## Checks what `/Root` leads to as `catalog` of the reader does: a dictionary with
  ## `/Type /Catalog`, or one whose `/Pages` lead to a dictionary.
  result = false
  if value.kind == pkDict:
    let kind = e.lookUp(value.dictVal.getOrDefault("Type")).value
    result =
      (kind.kind == pkName and string(kind.nameVal) == "Catalog") or
      e.lookUp(value.dictVal.getOrDefault("Pages")).value.kind == pkDict

proc findRoot*(e: var PdfEdit): PdfFound =
  ## Finds the catalog: a changed one that `/Root` leads to, or else the one that the
  ## reader finds, which raises when the file has none. Raises `PdfValueError` when the
  ## changes leave no catalog there, as the saved file would not open.
  result = e.lookUp(e.reader.trailer.getOrDefault("Root"))
  if result.value.kind != pkDict or result.id notin e.changed:
    let known = e.reader.catalog
    result = PdfFound(id: known.id, value: toPdf(known.dict))
    if known.id.num != 0:
      result = e.lookUp(toPdf(known.id))
  if not e.isCatalog(result.value):
    raise newException(
      PdfValueError,
      "PDF object " & $result.id.num & " " & $result.id.gen &
        ", which /Root leads to, is no document catalog after the changes",
    )

func limits*(e: PdfEdit): PdfLimits =
  ## Returns the limits the file was opened with.
  e.reader.limits

proc addNote*(e: var PdfEdit, what: PdfNoteKind, num: int32) =
  ## Adds a fault that was worked around to `notes`.
  e.reader.addNote(what, num)

proc walkPages(e: var PdfEdit) =
  e.followed.clear()
  let root = e.findRoot
  e.pages = e.listPages(root.value.dictVal.getOrDefault("Pages"), root.id.num)

proc pageList*(e: var PdfEdit): lent PdfPages =
  ## Borrows the pages as they stand now, by the rules of `readPages`.
  if not e.isListed:
    let wasRebuilt = e.reader.fileEnd.rebuilt
    e.walkPages
    if e.reader.fileEnd.rebuilt != wasRebuilt:
      # A wrong entry had the table corrected on the way, which can bring pages to life
      # that were null before.
      e.walkPages
    e.isListed = true
  result = e.pages

func isStillPage(e: PdfEdit, at: PdfRef, o: PdfObject): bool =
  ## Checks that `at` is in the list of pages and that `o` in its place leaves it there.
  result = false
  if e.pages.find(at) >= 0 and o.kind == pkDict:
    result = o.dictVal.hasType("Page") and "Kids" notin o.dictVal

func lastNumber(e: PdfEdit): int32 =
  ## The highest number that a new object can have.
  int32(clamp(e.reader.limits.maxObjects, 0, int(high(int32))))

func highestRef(o: PdfObject, most: int32): int32 =
  ## The highest object number up to `most` that `o` refers to, or 0. No new object gets a
  ## number above `most`, so a reference to one can stay as dead as it is.
  result = 0
  case o.kind
  of pkRef:
    if o.refVal.num <= most:
      result = o.refVal.num
  of pkArray:
    for value in o.arrayVal:
      result = max(result, highestRef(value, most))
  of pkDict:
    for _, value in o.dictVal:
      result = max(result, highestRef(value, most))
  of pkStream:
    for _, value in o.streamDict:
      result = max(result, highestRef(value, most))
  of pkNull, pkBool, pkInt, pkReal, pkName, pkString:
    discard

proc highestInObjects(r: var PdfReader, most: int32, walked: var int): int32 =
  ## The highest number that an object in use refers to. An object that cannot be read is
  ## passed over and noted. Each object read adds one to `walked`.
  result = 0
  for at in r.refs:
    inc walked
    try:
      # Unlike `load`, this copies no stream data. It follows an object that is itself a
      # reference: `id` is then where that led, and every object on the way is in use.
      let found = r.lookUp(toPdf(at))
      result = max(result, highestRef(toPdf(found.id), most))
      result = max(result, highestRef(found.value, most))
    except PdfLimitError, PdfUnsupportedError:
      r.addNote(nkObjectUnreadable, at.num)

proc offsetsInFile(r: PdfReader): Table[int32, int64] =
  ## Where the objects lie, counted from the header. For one in an object stream, which
  ## is never a stream itself, the value means nothing.
  result = initTable[int32, int64]()
  let known = r.fileEnd
  if known.rebuilt:
    for place in known.places:
      result[place.id.num] = place.offset
  else:
    for entry in readXref(r.bytes, r.limits).entries:
      result[entry.num] = entry.offset

proc readAgain(r: PdfReader, base: int, offset: int64): PdfObject =
  ## Parses the object at `offset` as it stands in the file. Null when there is none.
  try:
    var pos = filePosition(r.bytes, base, offset)
    discard readObjectHeader(r.bytes, pos, r.limits)
    result = parseObject(r.bytes.bytes, pos, r.limits)
  except PdfError:
    # The note was about the stream of a table, which is read without its entry.
    result = toPdf()

proc highestInLengths(r: PdfReader, most: int32): int32 =
  ## The highest number that a `/Length` refers to in vain. The reader takes `/Length` out
  ## of the dictionary of a stream, but notes each one that gives no number, so only the
  ## dictionaries of those streams are read again.
  result = 0
  var nums: seq[int32] = @[]
  for note in r.notes:
    if note.what == nkLengthMissing:
      nums.add note.num
  if nums.len > 0:
    let offsets = r.offsetsInFile
    let base = r.fileEnd.base
    for num in nums:
      let dict = r.readAgain(base, offsets.getOrDefault(num, -1))
      result = max(result, highestRef(dict, most))

proc highestInFile(r: var PdfReader, most: int32, walked: var int): int32 =
  ## The highest number that the file has, claims in `/Size` or refers to. Reads every object.
  let wasRebuilt = r.fileEnd.rebuilt
  result = r.highestInObjects(most, walked)
  let known = r.fileEnd
  if known.rebuilt != wasRebuilt:
    # A wrong entry had the table corrected on the way. That can bring objects to life, and
    # change what was read before.
    result = max(result, r.highestInObjects(most, walked))
  result = max(result, r.highestInLengths(most))
  result = max(result, highestRef(toPdf(known.trailer), most))
  result = max(result, known.highestNum)
  let size = known.trailer.getOrDefault("Size")
  if size.kind == pkInt and size.intVal in 1'i64 .. MaxFileNumber:
    result = max(result, int32(size.intVal))

proc isInFile(e: var PdfEdit, at: PdfRef): bool =
  ## Checks that the file has an object in use with this number and generation.
  proc byNumber(known: PdfRef, num: int32): int =
    cmp(known.num, num)

  var i = e.inFile.binarySearch(at.num, byNumber)
  if i < 0:
    # The list was not asked for yet, or a corrected table has brought objects to life. It
    # takes none away and changes no generation.
    e.inFile = e.reader.refs
    i = e.inFile.binarySearch(at.num, byNumber)
  result = i >= 0 and e.inFile[i] == at

proc put*(e: var PdfEdit, at: PdfRef, o: sink PdfObject) =
  ## Replaces an object of the file, or one that `add` made. The last one put counts. The
  ## object is not read, so a damaged one can be replaced too. Whether `o` can be written
  ## is not checked.
  ## Raises `PdfValueError`, and changes nothing, when `add` gave no such reference and
  ## the file has no object in use with this number and this generation. An object that
  ## the reader finds only once it has corrected the file's table counts from then on.
  if at notin e.changed and not e.isInFile(at):
    raise newException(PdfValueError, "no PDF object " & $at.num & " " & $at.gen)
  e.highest = max(e.highest, highestRef(o, e.lastNumber))
  if at in e.followed and not e.isStillPage(at, o):
    e.isListed = false
  e.changed[at] = o

proc add*(e: var PdfEdit, o: sink PdfObject): PdfRef =
  ## Adds a new object and returns its reference, of generation 0. For objects that refer
  ## to each other, add one as null first and `put` it once the other is there.
  ## The number is above every one that the tables of the file list, freed ones included,
  ## above `/Size`, and above every one that the file or a changed object refers to: a
  ## reference to an object that is missing must not lead to the new one. A `/Size` above
  ## 8,388,607 is wrong and counts for nothing.
  ## The first call reads every object of the file for that, but copies no stream data. An
  ## object that cannot be read is passed over, and `notes` says so.
  ## Raises `PdfLimitError` when the number would exceed `maxObjects`.
  let most = e.lastNumber
  if not e.isWalked:
    e.highest = max(e.highest, e.reader.highestInFile(most, e.walked))
    e.isWalked = true
  let used = max(e.highest, highestRef(o, most))
  if used >= most:
    raise limitError("maxObjects")
  e.highest = used + 1
  result = PdfRef(num: e.highest)
  e.changed[result] = o

proc removePage*(e: var PdfEdit, at: PdfRef, parts: openArray[PdfRef]) =
  ## Makes a page null, so that whatever refers to it leads nowhere. `parts` are the
  ## objects that it showed.
  e.put(at, toPdf())
  e.removed.incl at
  for part in parts:
    e.leftBehind.incl part

proc keepPart*(e: var PdfEdit, part: PdfRef) =
  ## Takes back what `removePage` said of an object that a page of the file shows too.
  e.leftBehind.excl part

proc leaveBehind*(e: var PdfEdit, part: PdfRef) =
  ## Marks an object that a removed annotation belongs to, so a save names it when the
  ## object stays reachable.
  e.leftBehind.incl part

func isLeftBehind*(e: PdfEdit, at: PdfRef): bool =
  ## Checks for an object that only removed pages showed.
  at in e.leftBehind

func tellsOfRemoved*(e: PdfEdit, dict: PdfDict): bool =
  ## Checks for a piece of the structure tree or of an article thread that says it is
  ## about a removed page.
  result = false
  if e.removed.len > 0:
    for key in ["Pg", "P"]:
      let page = dict.getOrDefault(key)
      if page.kind == pkRef and page.refVal in e.removed:
        # An annotation has a /P too, but which page shows it is said by /Annots alone.
        result = result or key == "Pg" or "Subtype" notin dict
