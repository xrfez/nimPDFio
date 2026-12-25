## An opened file and its changes. Before `edit/edit.nim` nothing could hold a change, and
## this file did not compile.
##
## Each check in edit.nim was removed alone, and the case named beside it failed:
##   `load`: asking the changes first (largeStreamStaysInTheFile). `resolve`: its limit
##   (readerThatIsOpen).
##   `put`: the check of the reference, its generation (generations); of a new object
##   (readChangedAndNew); asking the reader again (correctedTable); counting what the
##   object refers to (referencesOfChangedObjects).
##   `add`: `maxObjects`, the largest number of a reference (limitOfNumbers); counting what
##   the object refers to (referencesOfChangedObjects); one walk alone (oneWalk); the walk
##   counted once per object (walkCounted: a doubled walk counts 24, no count 0).
##   The walk: arrays, dictionaries, streams, an object that is a reference, the trailer,
##   numbers that no object can get (deadReferences); /Length, the places in a rebuilt
##   file, what is no object, the position of the header (deadLength); each of the two
##   errors, the note (unreadableObjects); the second look at a corrected table
##   (correctedTable); stream data left in the file (largeStreamStaysInTheFile).
##   What the file has: freed numbers (unknownNumbers); the kind of /Size (deadLength),
##   both of its bounds (sizes).
## manyObjects holds the allocations of the first new object against those of loading
## every object once. A walk that loads objects again failed that check.
##
## Seen to fail, for how work grows, with loading every object again at every 64th one in the walk: manyObjects.

import
  std/[assertions, importutils, os, osproc, sequtils, sets, strutils, tables, tempfiles]
import nimPDFio/[limits, objects, reader]
import nimPDFio/edit/edit

privateAccess(PdfEdit)
privateAccess(PdfReader)

type
  Body = tuple[num: int, text: string] ## An object that lies in the file.
  Packed = tuple[num, holder, index: int] ## What a table says of one that does not.

const
  Head = "%PDF-1.5\n"
  One = PdfRef(num: 1)
  Two = PdfRef(num: 2)
  Three = PdfRef(num: 3)
  Four = PdfRef(num: 4)
  Five = PdfRef(num: 5)
  Catalog: Body = (1, "<</Type/Catalog/Pages 2 0 R>>")
  Pages: Body = (2, "<</Type/Pages/Kids[]/Count 0>>")

func line(offset: int, kind = 'n', gen = 0): string =
  align($offset, 10, '0') & " " & align($gen, 5, '0') & " " & kind & " \n"

func streamOf(dict, data: string): string =
  "<<" & dict & ">>\nstream\n" & data & "\nendstream"

func fileOf(
    bodies: openArray[Body], trailer = "/Size 3", more = "", gens = [(0, 0)]
): string =
  ## A file with a classic table. `more` is a subsection as written, and `gens` gives the
  ## generations that are not 0.
  let genOf = gens.toTable
  result = Head
  var table = "xref\n0 1\n" & line(0, 'f', 65535)
  for body in bodies:
    let gen = genOf.getOrDefault(body.num)
    table.add $body.num & " 1\n" & line(result.len, 'n', gen)
    result.add $body.num & " " & $gen & " obj\n" & body.text & "\nendobj\n"
  let start = result.len
  result.add table & more & "trailer\n<</Root 1 0 R" & trailer & ">>\nstartxref\n" &
    $start & "\n%%EOF\n"

func small(three = "(three)", trailer = "/Size 4"): string =
  ## Objects 1 to 3, the last of them as given.
  fileOf([Catalog, Pages, (3, three)], trailer)

func row(kind: char, place, detail: int): string =
  ## What a table that is a stream says of one object, in fields of 1, 4 and 4 bytes.
  result = $kind
  for value in [place, detail]:
    for shift in [24, 16, 8, 0]:
      result.add char(value shr shift and 0xFF)

func packedFile(
    values: array[2, string], holder = "/Type/ObjStm", length = "/Length "
): string =
  ## A file whose table is the stream 7, and whose objects 4 and 5 lie in the object
  ## stream 3. The entry of the table's own stream leads nowhere.
  let pairs = "4 0 5 " & $(values[0].len + 1) & " "
  let data = pairs & values.join(" ")
  let bodies = [
    Catalog,
    Pages,
    (3, streamOf(holder & "/N 2/First " & $pairs.len & "/Length " & $data.len, data)),
  ]
  var rows = newSeqWith(8, row('\0', 0, 0))
  result = Head
  for body in bodies:
    rows[body.num] = row('\1', result.len, 0)
    result.add $body.num & " 0 obj\n" & body.text & "\nendobj\n"
  rows[4] = row('\2', 3, 0)
  rows[5] = row('\2', 3, 1)
  rows[7] = row('\1', 3, 0)
  let table = rows.join
  let stated =
    if length == "/Length ":
      length & $table.len
    else:
      length
  let start = result.len
  result.add "7 0 obj\n" &
    streamOf("/Type/XRef/W[1 4 4]/Size 8/Root 1 0 R" & stated, table) &
    "\nendobj\nstartxref\n" & $start & "\n%%EOF\n"

func note(what: PdfNoteKind, num = 0'i32): PdfNote =
  PdfNote(what: what, num: num)

proc refuses(e: var PdfEdit, at: PdfRef) =
  ## `put` must refuse the reference and leave everything as it was.
  let before = e.load(at)
  try:
    e.put(at, toPdf("refused"))
    doAssert false, "replaced " & $at
  except PdfValueError as error:
    doAssert $at.num & " " & $at.gen in error.msg, error.msg
  doAssert e.load(at) == before

proc overLimit(e: var PdfEdit, limit: string, value: PdfObject, resolves = false) =
  ## Following `value`, or else adding it, must pass this limit.
  try:
    if resolves:
      discard e.resolve(value)
    else:
      discard e.add(value)
    doAssert false, "no limit was met"
  except PdfLimitError as error:
    doAssert error.limit == limit, error.limit

proc firstNew(pdf: string, notes: openArray[PdfNote] = [], limits = PdfLimits()): int =
  ## The number of the first new object. The second must be the next one, the file must
  ## have had neither, and these must be the notes.
  var e = editPdf(pdf, limits)
  let first = e.add(toPdf("first"))
  let second = e.add(toPdf("second"))
  doAssert second.num == first.num + 1
  doAssert first.gen == 0 and second.gen == 0
  doAssert e.load(first) == toPdf("first") and e.load(second) == toPdf("second")
  doAssert e.notes == @notes, $e.notes
  var r = openPdf(pdf, limits)
  doAssert r.load(first) == toPdf() and first notin r.refs
  result = int(first.num)

when declared(getMaxMem): # Missing with -d:useMalloc, as under AddressSanitizer.
  proc fileWithLargeStream(size: int): string =
    let start = "3 0 obj\n<</Length " & $size & ">>\nstream\n"
    result = newStringOfCap(size + 1024)
    result.add Head & "1 0 obj\n<</Type/Catalog/Pages 2 0 R>>\nendobj\n"
    let two = result.len
    result.add "2 0 obj\n<</Type/Pages/Kids[]/Count 0>>\nendobj\n"
    let three = result.len
    result.add start
    result.setLen(result.len + size)
    result.add "\nendstream\nendobj\n"
    let table = result.len
    result.add "xref\n0 4\n" & line(0, 'f', 65535) & line(Head.len) & line(two) &
      line(three) & "trailer\n<</Root 1 0 R/Size 4>>\nstartxref\n" & $table & "\n%%EOF\n"

  block largeStreamStaysInTheFile:
    # Comes first: the high-water mark of any other block would hide a copy.
    const Size = 20 * 1024 * 1024
    var pdf = fileWithLargeStream(Size)
    let baseline = getTotalMem()
    doAssert getFreeMem() < Size
    var e = editPdf(move(pdf))
    e.put(Two, toPdf("changed"))
    let added = e.add(e.load(One))
    doAssert e.load(added) == e.load(One)
    var moved = move(e)
    discard moved.add(toPdf())
    let growth = getMaxMem() - baseline
    doAssert growth < Size div 4, "the unchanged stream was copied: " & $growth
    doAssert moved.notes.len == 0
    doAssert moved.load(Three).streamData.len == Size

block readChangedAndNew:
  var e = editPdf(small("[1 0 R 2 0 R]"))
  let original = toPdf(@[toPdf(One), toPdf(Two)])
  doAssert e.load(Three) == original
  e.put(Three, toPdf(1))
  doAssert e.load(Three) == toPdf(1)
  e.put(Three, toPdf(2))
  doAssert e.load(Three) == toPdf(2), "the last change does not count"
  doAssert e.load(Two).dictVal["Count"] == toPdf(0), "another object changed"
  let added = e.add(toPdf("new"))
  doAssert e.load(added) == toPdf("new")
  e.put(added, toPdf("newer"))
  doAssert e.load(added) == toPdf("newer")
  doAssert e.load(Three) == toPdf(2)
  # A stream keeps the data it was put with, and what is lent out is a copy.
  e.put(Three, toPdf(initPdfDict(@[("A", toPdf(true))]), "data"))
  var lent = e.load(Three)
  lent.streamData.add " and more"
  doAssert e.load(Three).streamData == "data"
  # An object can be changed to null, which is not the same as unchanged.
  e.put(Three, toPdf())
  doAssert e.load(Three) == toPdf()

block readerThatIsOpen:
  # What the reader was opened with, and what it has noted, comes along.
  var r = openPdf(small("(three)") & "junk", PdfLimits(maxReferenceHops: 1))
  var e = editPdf(move(r))
  doAssert e.notes == @[note(nkFileEnd)]
  e.put(Two, toPdf(Three))
  doAssert e.resolve(toPdf(Three)) == toPdf("three")
  e.overLimit("maxReferenceHops", toPdf(Two), resolves = true)

block referencesThroughChanges:
  var e = editPdf(small("2 0 R"))
  # From a file's object to a changed one, on to a new one, and back to the file.
  let added = e.add(toPdf(One))
  e.put(Two, toPdf(added))
  doAssert e.resolve(toPdf(Three)).dictVal["Type"] == toPdf(PdfName("Catalog"))
  doAssert e.load(Three) == toPdf(Two), "load follows no reference"
  doAssert e.resolve(toPdf(7)) == toPdf(7)
  doAssert e.resolve(toPdf(PdfRef(num: 99))) == toPdf()

block circles:
  let direct = toPdf(Three)
  # As the reader treats a circle in a file.
  var file = openPdf(small("3 0 R"))
  try:
    discard file.resolve(direct)
    doAssert false, "the reader left the circle"
  except PdfLimitError as error:
    doAssert error.limit == "maxReferenceHops"
  var e = editPdf(small())
  e.put(Three, direct)
  doAssert e.load(Three) == direct
  e.overLimit("maxReferenceHops", direct, resolves = true)
  e.put(Three, toPdf(Two))
  e.put(Two, toPdf(Three))
  e.overLimit("maxReferenceHops", direct, resolves = true)
  doAssert e.add(toPdf()).num == 5
  let first = e.add(toPdf())
  let second = e.add(toPdf(first))
  e.put(first, toPdf(second))
  e.overLimit("maxReferenceHops", toPdf(first), resolves = true)
  # A circle in the file does not stop the first new object.
  doAssert firstNew(small("3 0 R"), [note(nkObjectUnreadable, 3)]) == 5

block deadReferences:
  # Object 32 is missing. The highest entry is 31 and /Size is 32.
  var bodies = @[Catalog, Pages]
  for num in 3 .. 31:
    bodies.add (num, "(" & $num & ")")
  bodies[^1].text = "<</Next 32 0 R>>"
  doAssert firstNew(fileOf(bodies, "/Size 32")) == 33
  for (three, expected) in {
    "40 0 R": 41,
    "[1 [2 40 0 R] 30 0 R]": 41,
    "<</A<</B 40 0 R>>>>": 41,
    "[40 7 R]": 41,
    "[8388608 0 R 40 0 R 2147483647 0 R]": 41, # Numbers that no new object can get.
    streamOf("/A 40 0 R/Length 3", "abc"): 41,
  }:
    doAssert firstNew(small(three)) == expected, three
  doAssert firstNew(small(trailer = "/Size 4/Info 40 0 R")) == 41
  let chain =
    fileOf([Catalog, Pages, (3, "4 0 R"), (4, "5 0 R"), (5, "40 0 R")], "/Size 6")
  doAssert firstNew(chain) == 41

block deadLength:
  # The reader does not show the /Length of a stream.
  let noted = [note(nkLengthMissing, 3)]
  doAssert firstNew(small(streamOf("/Length 40 0 R", "abc")), noted) == 41
  doAssert firstNew(small(streamOf("", "abc")), noted) == 5
  # The same in a file without a table, with bytes in front of the header.
  let whole = small(streamOf("/Length 40 0 R", "abc"))
  let torn = "junk\n" & whole[0 ..< whole.find("xref")]
  doAssert firstNew(torn, [note(nkRebuiltUnreadable), noted[0]]) == 41
  doAssert firstNew("junk\n" & whole, noted) == 41
  # The note can be about the stream of a table, whose own entry leads elsewhere.
  doAssert firstNew(
    packedFile(["(four)", "(five)"], length = ""),
    [note(nkLengthMissing, 7), note(nkObjectUnreadable, 7)],
  ) == 9

block sizes:
  for (size, expected) in {
    "/Size 4": 5,
    "/Size 100": 101,
    "/Size 1": 4,
    "/Size 0": 4,
    "/Size -7": 4,
    "/Size -9000000000": 4,
    "/Size 8388606": 8_388_607, # The last number that is allowed.
    "/Size 8388608": 4,
    "/Size 2000000000": 4,
    "/Size 99999999999999999999": 4,
    "/Size(4)": 4,
    "/Size 50.0": 4,
    "": 4,
  }:
    var e = editPdf(small(trailer = size))
    let added = e.add(toPdf())
    doAssert added.num == expected, size & ": " & $added

block unreadableObjects:
  # Object 3 is damaged, and object 4 behind it still counts.
  let damaged = fileOf([Catalog, Pages, (3, "<</A"), (4, "40 0 R")], "/Size 5")
  doAssert firstNew(damaged, [note(nkObjectUnreadable, 3)]) == 41
  let long = fileOf([Catalog, Pages, (3, "(12345678)"), (4, "40 0 R")], "/Size 5")
  let limits = PdfLimits(maxStringBytes: 7)
  doAssert firstNew(long, [note(nkObjectUnreadable, 3)], limits) == 41
  let unknown = packedFile(["(4)", "(5)"], "/Type/ObjStm/Filter/NoSuchDecode")
  let lost = [4'i32, 5, 7].mapIt(note(nkObjectUnreadable, it))
  doAssert firstNew(unknown, lost) == 9
  # A damaged object can be replaced without being read.
  var e = editPdf(damaged)
  e.put(Three, toPdf("whole"))
  doAssert e.load(Three) == toPdf("whole") and e.notes.len == 0

block objectStream:
  let pdf = packedFile(["(four)", "[2 0 R 40 0 R]"])
  doAssert firstNew(pdf, [note(nkObjectUnreadable, 7)]) == 41
  var e = editPdf(pdf)
  e.put(Four, toPdf("new four"))
  doAssert e.load(Four) == toPdf("new four")
  doAssert e.load(Five).arrayVal[0] == toPdf(Two), "the neighbour changed"
  e.put(Five, toPdf(Four))
  doAssert e.resolve(toPdf(Five)) == toPdf("new four")
  # The object stream itself is one more object, and those in it stay as they were.
  var other = editPdf(pdf)
  other.put(Three, toPdf())
  doAssert other.load(Four) == toPdf("four")

block generations:
  let old = PdfRef(num: 3, gen: 3)
  let pdf = fileOf([Catalog, Pages, (3, "(three)")], "/Size 4", gens = [(3, 3)])
  var e = editPdf(pdf)
  e.refuses(Three)
  e.refuses(PdfRef(num: 3, gen: 4))
  e.put(old, toPdf("changed"))
  doAssert e.load(old) == toPdf("changed")
  doAssert e.load(Three) == toPdf(), "generation 0 leads to generation 3"
  e.refuses(Three)
  let added = e.add(toPdf())
  e.refuses(PdfRef(num: added.num, gen: 1))

block unknownNumbers:
  # Object 5 was freed, and object 4 has no entry.
  let pdf = fileOf([Catalog, Pages, Pages], "/Size 3", "5 1\n" & line(0, 'f', 1))
  var e = editPdf(pdf)
  for num in [0'i32, -1, 4, 5, 6, high(int32)]:
    e.refuses(PdfRef(num: num))
  e.refuses(PdfRef(num: 5, gen: 1))
  doAssert e.add(toPdf()).num == 6, "a freed number was given out"
  for num in [4'i32, 5, 7]:
    e.refuses(PdfRef(num: num))

block rebuiltTable:
  let whole = small("[40 0 R]")
  let torn = whole[0 ..< whole.find("xref")]
  doAssert firstNew(torn, [note(nkRebuiltUnreadable)]) == 41
  var e = editPdf(torn)
  e.put(Three, toPdf(5))
  doAssert e.load(Three) == toPdf(5)
  e.refuses(Four)

block correctedTable:
  # The table starts at 1 where it should start at 0, so that object 4 has no entry in
  # use until a wrong entry is met. Only object 1 refers to 40.
  let body = Head & "1 0 obj\n[40 0 R]\nendobj\n"
  let two = body.len
  let bodies = body & "2 0 obj\n(two)\nendobj\n"
  let pdf =
    bodies & "xref\n1 3\n" & line(0, 'f', 65535) & line(Head.len) & line(two) &
    "trailer\n<</Root 2 0 R/Size 3>>\nstartxref\n" & $bodies.len & "\n%%EOF\n"
  let noted = [note(nkRebuiltMisplaced), note(nkObjectUnreadable, 3)]
  doAssert firstNew(pdf, noted) == 41
  var e = editPdf(pdf)
  e.refuses(One)
  doAssert e.load(Two) == toPdf("two")
  e.put(One, toPdf("changed"))
  doAssert e.load(One) == toPdf("changed")

block limitOfNumbers:
  # Objects 1 to 3 and /Size 4 leave the numbers 5 and 6.
  var e = editPdf(small(), PdfLimits(maxObjects: 6))
  doAssert e.add(toPdf()).num == 5
  doAssert e.add(toPdf()).num == 6
  for again in 1 .. 2:
    e.overLimit("maxObjects", toPdf())
  e.refuses(PdfRef(num: 7))
  e.put(Three, toPdf("changed"))
  var full = editPdf(small(trailer = "/Size 8388607"))
  full.overLimit("maxObjects", toPdf())
  # No number above the largest that a reference can hold, whatever the limit.
  var most = editPdf(small("2147483646 0 R"), PdfLimits(maxObjects: high(int)))
  doAssert most.add(toPdf()).num == high(int32)
  most.overLimit("maxObjects", toPdf())

block referencesOfChangedObjects:
  # They stay dead as well: before the first new object, after it, and in a new one.
  let limits = PdfLimits(maxObjects: 100)
  var e = editPdf(small(), limits)
  e.put(Three, toPdf(PdfRef(num: 40)))
  doAssert e.add(toPdf()).num == 41
  e.put(Three, toPdf(PdfRef(num: 50)))
  doAssert e.add(toPdf()).num == 51
  doAssert e.add(toPdf(PdfRef(num: 60))).num == 61
  e.put(Three, toPdf(PdfRef(num: 101))) # No new object can get this number.
  doAssert e.add(toPdf()).num == 62
  e.overLimit("maxObjects", toPdf(PdfRef(num: 100)))
  doAssert e.add(toPdf()).num == 63, "a refused object used up numbers"

block oneWalk:
  # Object 3 is noted each time that it is met, so the notes tell of a walk.
  var e = editPdf(small("<</A"))
  e.put(Two, toPdf("changed"))
  discard e.load(One)
  doAssert e.notes.len == 0, "the file was walked before the first new object"
  discard e.add(toPdf())
  doAssert e.notes == @[note(nkObjectUnreadable, 3)]
  e.reader.noted.clear()
  discard e.add(toPdf())
  e.put(Two, toPdf("again"))
  doAssert e.notes.len == 0, "the file was walked again"

block walkCounted:
  # A sound file of 12 objects: the first `add` reads each once, so `walked` counts 12. A
  # second walk inside that `add`, or one at the second `add`, would count 24.
  var bodies = @[Catalog, Pages]
  for num in 3 .. 12:
    bodies.add (num, "(object " & $num & ")")
  var e = editPdf(fileOf(bodies, "/Size 13"))
  doAssert e.walked == 0, "the file was walked before the first new object"
  doAssert e.add(toPdf()).num == 14, "/Size 13 counts as a number in use"
  doAssert e.walked == 12, "the first new object read " & $e.walked & " objects"
  doAssert e.add(toPdf()).num == 15
  doAssert e.walked == 12, "the second new object walked the file again"

template allocations(body: untyped): int =
  ## How many allocations `body` takes.
  block:
    privateAccess(AllocStats)
    let before = getAllocStats()
    body
    (getAllocStats() - before).allocCount

proc checkManyObjects(count: int) =
  ## The first new object of a file of `count` objects reads each once, and nothing after
  ## it walks the file again. Counted in allocations, against loading every object once.
  var bodies = @[Catalog]
  for num in 2 .. count:
    bodies.add (num, "<</Next " & $(num mod count + 1) & " 0 R/Box[0 0 612 792]>>")
  let data = fileOf(bodies, "/Size " & $(count + 1))
  var other = openPdf(data)
  let reading = allocations:
    for at in other.refs:
      discard other.load(at)
  var e = editPdf(data)
  let first = allocations:
    doAssert e.add(toPdf()).num == count + 2
  doAssert e.walked == count
  let second = allocations:
    doAssert e.add(toPdf()).num == count + 3
  doAssert e.walked == count, "the second new object walked the file again"
  let changes = allocations:
    for num in 1'i32 .. 500:
      e.put(PdfRef(num: num), toPdf())
  echo count,
    " objects: reading ", reading, ", first ", first, ", second ", second,
    ", 500 changes ", changes, " allocations"
  doAssert first <= 2 * reading,
    "the first new object took " & $first & " against reading " & $reading
  doAssert second <= 10, "the second new object took " & $second
  # A few tables grow with the changes; a walk at each would take thousands each.
  doAssert changes <= 2_000, "500 changes took " & $changes

block manyObjects:
  # A walk that grows faster than the file takes more than reading it, at either size.
  checkManyObjects(1_000)
  checkManyObjects(8_000)

proc compiled(folder, statement: string): tuple[output: string, exitCode: int] =
  ## Compiles a proc that lends an edit out and then does `statement` with it.
  let root = currentSourcePath().parentDir.parentDir
  let program = folder / "ownership.nim"
  # The program lives in a temp folder, where tests/config.nims does not reach, and a
  # nim.cfg from `atlas rep` has no src line, so src goes first.
  var paths: seq[string] = @["--path:" & (root / "src")]
  for line in lines(root / "nim.cfg"):
    if line.startsWith("--path:"):
      paths.add "--path:" &
        absolutePath(line["--path:".len .. ^1].strip(chars = {'"'}), root)
  var args = @[
    getCurrentCompilerExe(),
    "c",
    "--compileOnly",
    "--hints:off",
    "--warnings:off",
    "--nimcache:" & folder / "cache",
  ]
  args.add paths
  args.add program
  writeFile(
    program,
    """
import nimPDFio/edit/edit
proc count(e: PdfEdit): int = e.notes.len
proc run(data: string) =
  var e = editPdf(data)
  echo e.count
  """ &
      statement & """

  echo other.count
  echo e.count
run("")
""",
  )
  execCmdEx(quoteShellCommand(args))

block movedNotCopied:
  let folder = createTempDir("edit", "")
  defer:
    removeDir(folder)
  let moved = compiled(folder, "let other = move(e)")
  doAssert moved.exitCode == 0, moved.output
  let copied = compiled(folder, "let other = e")
  doAssert copied.exitCode != 0, "an edit can be copied"
  doAssert "is not available for type <PdfEdit>" in copied.output, copied.output
