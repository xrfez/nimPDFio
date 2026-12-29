## A changed file saved as a whole new one. Before `edit/whole.nim` nothing wrote a change to
## a file: a title changed through `put` could not be saved, and this file did not compile.
##
## `compared` reads every saved file object by object against the old one.
##
## Each check in whole.nim was removed alone, and the case named beside it failed:
##   Reading: a syntax error, a limit, an unsupported filter, the note (unreadable); stream
##   data left in the file (largeStreamIsLent).
##   The catalog: a changed one first, one in place of none, none left, one that stands in
##   the trailer (catalogs); the limit of references (identity). A missing or wrong `/Type`
##   written as `/Catalog`, not on the page tree (catalogs).
##   The pages: before a page was named in the new file, guessedPages, pagesWithKids,
##   pagesInPlace, oddTrees and damagedFiles failed, with a page unnamed or fewer, and
##   damagedFiles with a page more where `/Kids` of a node became null.
##   The page tree sorted by object stream (pagesInStreams); an array of kids taken once
##   (oddTrees). When it is looked through: always (pagesInStreams, guessedPages), not for
##   an object that is null (guessedPages), a reference (longChain) or a catalog that says
##   `/Page` (catalogInItsTree); a page in place in the catalog of a sound file
##   (pagesInPlace).
##   The walk: each sign of a signature (signed); objects met once (titleChanged), /Length
##   of a stream (changedAndNew), null (usedAsTheyAre); a circle of links, its note,
##   links already followed (links); notes of another kind and of other objects
##   (unreadable); the second walk (correctedOnTheWay).
##   Objects that `delete` of an update took out before: with that call doing nothing
##   deletedByAnUpdate fails.
##   Before the first chunk: a protected file (protected), values that cannot be written
##   (cannotBeWritten), losses refused and accepted (unreadable).
##   Writing: references to nothing (usedAsTheyAre), changed streams (changedAndNew), no
##   /Info (correctedOnTheWay); each part of the version (versions) and of /ID (identity).
##   The rest of the trailer: what it reaches (trailerEntries), a hole and a signature
##   there (trailerHoles), /Encrypt null (encryptEntries), /ID repairing the table
##   (identityRepairs).
##   Object streams: each level of the walk in their order, and the one unpacked last held
##   by the reader (objectStreamOnce); the order of writing (backToAStream). With every
##   value kept that was read, noValueIsKept fails.
##   Chunks: their size, large ones alone, each freed before the next (largeStreamIsLent),
##   the last one (manyObjects).

import
  std/[
    assertions, importutils, math, options, os, osproc, random, sequtils, sets,
    strutils, tables, tempfiles, times,
  ]
import nimPDFio/[limits, objects, reader, xref]
import nimPDFio/doc/pages as pagetree
import nimPDFio/edit/[edit, pages, update, whole]
import nimPDFio/read/protection

privateAccess(PdfEdit)
privateAccess(PdfReader)

type Body = tuple[num: int, text: string] ## An object that lies in the file.

const
  One = PdfRef(num: 1)
  Four = PdfRef(num: 4)
  Eight = PdfRef(num: 8)
  Info = " /Info 8 0 R"
  OfTheOldTable = [
    "Size", "Prev", "XRefStm", "W", "Index", "Filter", "DecodeParms", "Length", "Type",
    "DocChecksum", "ID", "Encrypt",
  ] ## Trailer entries that a new file states anew or not at all.

func streamOf(dict, data: string): string =
  "<<" & dict & ">>\nstream\n" & data & "\nendstream"

func shows(text: string): string =
  let data = "BT /F 24 Tf 20 20 Td (" & text & ") Tj ET"
  streamOf("/Length " & $data.len, data)

func pageOf(contents: int, parent = 2): string =
  "<</Type/Page/Parent " & $parent & " 0 R/MediaBox[0 0 200 60]/Contents " & $contents &
    " 0 R/Resources<</Font<</F 7 0 R>>>>>>"

let Base: seq[Body] = @[
  (1, "<</Type/Catalog/Pages 2 0 R>>"),
  (2, "<</Type/Pages/Kids[3 0 R 5 0 R]/Count 2>>"),
  (3, pageOf(4)),
  (4, shows("First")),
  (5, pageOf(6)),
  (6, shows("Second")),
  (7, "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"),
  (8, "<</Title(Old)>>"),
] ## Two pages, each with a word.

func with(bodies: seq[Body], changes: varargs[Body]): seq[Body] =
  ## Replaces the objects of these numbers, or adds them at the end.
  result = bodies
  for change in changes:
    var isKnown = false
    for body in result.mitems:
      if body.num == change.num:
        body.text = change.text
        isKnown = true
    if not isKnown:
      result.add change

func line(offset: int, kind = 'n', gen = 0): string =
  align($offset, 10, '0') & " " & align($gen, 5, '0') & " " & kind & " \n"

func fileOf(
    bodies: openArray[Body],
    trailer = Info,
    root = "/Root 1 0 R",
    size = -1,
    version = "1.4",
    gens = [(0, 0)],
    wrong = 0,
): string =
  ## A file with a classic table. `gens` gives the generations that are not 0, and the
  ## entry of the object `wrong` leads elsewhere.
  let genOf = gens.toTable
  result = "%PDF-" & version & "\n"
  var table = "xref\n0 1\n" & line(0, 'f', 65535)
  for (num, text) in bodies:
    let gen = genOf.getOrDefault(num)
    table.add $num & " 1\n" & line(result.len + ord(num == wrong), gen = gen)
    result.add $num & " " & $gen & " obj\n" & text & "\nendobj\n"
  let start = result.len
  let stated =
    if size < 0:
      bodies[^1].num + 1
    else:
      size
  result.add table & "trailer\n<</Size " & $stated & root & trailer & ">>\nstartxref\n" &
    $start & "\n%%EOF\n"

func tableRow(kind, place, index: int): string =
  ## A row of a table that is a stream with `/W[1 4 4]`.
  result = $char(kind)
  for value in [place, index]:
    for shift in [24, 16, 8, 0]:
      result.add char(value shr shift and 0xFF)

func packedFile(packed, bodies: openArray[Body], filter = "", more = ""): string =
  ## A file whose table is a stream, and whose objects `packed` lie in an object stream.
  let holder = 20
  var pairs, values = ""
  var rows = newSeqWith(holder + 2, tableRow(0, 0, 0))
  for i, (num, text) in packed:
    pairs.add $num & " " & $values.len & " "
    values.add text & " "
    rows[num] = tableRow(2, holder, i)
  let dict =
    "/Type/ObjStm/N " & $packed.len & "/First " & $pairs.len & "/Length " &
    $(pairs.len + values.len) & filter
  result = "%PDF-1.5\n"
  for (num, text) in @bodies & (holder, streamOf(dict, pairs & values)):
    rows[num] = tableRow(1, result.len, 0)
    result.add $num & " 0 obj\n" & text & "\nendobj\n"
  let start = result.len
  rows[^1] = tableRow(1, start, 0)
  let table = rows.join
  result.add $rows.high & " 0 obj\n" &
    streamOf(
      "/Type/XRef/W[1 4 4]/Size " & $rows.len & "/Root 1 0 R/Info 8 0 R" & more &
        "/Length " & $table.len,
      table,
    ) & "\nendobj\nstartxref\n" & $start & "\n%%EOF\n"

proc save(e: var PdfEdit, accept: set[SaveLoss] = {}): string =
  result = ""
  for part in e.wholeFile(accept):
    doAssert part.len > 0, "an empty chunk"
    result.add part

proc settled(e: var PdfEdit, value: PdfObject): PdfFound =
  ## Follows references through the changes, however many. A circle, or what cannot be
  ## read, is null.
  result = PdfFound(value: value)
  var seen = initHashSet[PdfRef]()
  while result.value.kind == pkRef:
    result.id = result.value.refVal
    result.value = toPdf()
    if not seen.containsOrIncl(result.id):
      try:
        result.value = e.load(result.id)
      except PdfSyntaxError, PdfLimitError, PdfUnsupportedError:
        discard

proc compared(
    e: var PdfEdit, pdf: string, notes: openArray[PdfNoteKind] = []
): Table[PdfRef, PdfRef] =
  ## Compares all that the trailers reach, and gives the new reference of each object.
  ## `notes` are the faults that the new file still has.
  result = initTable[PdfRef, PdfRef]()
  var saved = editPdf(pdf)
  var pairs: seq[tuple[old, new: PdfObject]] = @[]
  for key, value in e.reader.trailer:
    if key notin OfTheOldTable:
      pairs.add (value, saved.reader.trailer.getOrDefault(key))
  for key, _ in saved.reader.trailer:
    doAssert key in ["Size", "ID"] or key notin OfTheOldTable, key & " was repeated"
  proc addDicts(old, new: PdfDict) =
    var a, b: seq[(string, PdfObject)] = @[]
    for key, value in old:
      if key != "Length" or value.kind != pkRef:
        a.add (key, value)
    for key, value in new:
      b.add (key, value)
    doAssert a.mapIt(it[0]) == b.mapIt(it[0]), "other keys"
    for i in 0 .. a.high:
      pairs.add (a[i][1], b[i][1])

  while pairs.len > 0:
    let pair = pairs.pop
    let old = e.settled(pair.old)
    if old.value.kind == pkNull:
      doAssert pair.new.kind == pkNull, "a reference to nothing: " & $pair.new
    elif old.id.num != 0 and old.id in result:
      doAssert pair.new == toPdf(result[old.id]), "a shared object was written twice"
    else:
      var new = pair.new
      if new.kind == pkRef:
        if old.id.num != 0:
          result[old.id] = new.refVal
        new = saved.load(new.refVal)
      doAssert new.kind == old.value.kind, $old.id & " became " & $new.kind
      case new.kind
      of pkArray:
        doAssert new.arrayVal.len == old.value.arrayVal.len
        for i, item in old.value.arrayVal:
          pairs.add (item, new.arrayVal[i])
      of pkDict:
        addDicts(old.value.dictVal, new.dictVal)
      of pkStream:
        doAssert new.streamData == old.value.streamData, $old.id & ": other data"
        addDicts(old.value.streamDict, new.streamDict)
      else:
        doAssert new == old.value, $old.value & " became " & $new
  doAssert saved.notes.mapIt(it.what) == @notes, "in the new file: " & $saved.notes
  doAssert saved.reader.refs.allIt(it.gen == 0)
  doAssert saved.reader.fileEnd.highestNum == saved.reader.refs.len

proc output(tool: string, args: varargs[string]): string =
  let (text, status) = execCmdEx(quoteShellCommand(@[tool] & @args))
  doAssert status == 0, tool & ": " & text
  result = text

proc readOutside(pdf: string, words = @["First", "Second"]) =
  ## Has qpdf check the file, and Poppler and MuPDF read the word of each page.
  let folder = createTempDir("whole", "")
  defer:
    removeDir(folder)
  let path = folder / "saved.pdf"
  writeFile(path, pdf)
  if findExe("qpdf").len > 0:
    let said = output("qpdf", "--check", path)
    doAssert "WARNING" notin said, said
  if findExe("pdftotext").len > 0:
    doAssert output("pdftotext", path, "-").splitWhitespace == words
  if findExe("mutool").len > 0:
    discard output("mutool", "draw", "-q", "-F", "txt", "-o", folder / "text", path)
    doAssert readFile(folder / "text").splitWhitespace == words

proc savedWell(pdf: string, notes: openArray[PdfNoteKind] = [], count = 8) =
  ## Saves a file that has both pages, and compares it here and outside.
  var e = editPdf(pdf)
  let saved = e.save
  doAssert e.notes.mapIt(it.what) == @notes, $e.notes
  let numbers = e.compared(saved)
  doAssert numbers.len == count and openPdf(saved).refs.len == count, $numbers
  readOutside(saved)

proc refuses(pdf: string, loss: SaveLoss): string =
  ## Saving must name this loss alone before the first chunk. Gives the file that is saved
  ## once it is accepted.
  var e = editPdf(pdf)
  doAssert e.losses(saveWhole) == {loss}
  for accept in [{}, {low(SaveLoss) .. high(SaveLoss)} - {loss}]:
    var chunks = 0
    try:
      for part in e.wholeFile(accept):
        inc chunks
      doAssert false, "saved in spite of " & $loss
    except PdfLossError as error:
      doAssert error.losses == {loss} and $loss in error.msg, error.msg
    doAssert chunks == 0, "refused after the first chunk"
  result = e.save({loss})
  discard e.compared(result)

func item(value: PdfObject, key: string): PdfObject =
  value.dictVal.getOrDefault(key)

proc catalogDict(pdf: string): PdfDict =
  var r = openPdf(pdf)
  r.resolve(r.trailer["Root"]).dictVal

func keysOf(d: PdfDict): seq[string] =
  for key, _ in d:
    result.add key

when declared(getMaxMem): # Missing with -d:useMalloc, as under AddressSanitizer.
  block largeStreamIsLent:
    # Comes first: the high-water mark of any other block would hide a copy.
    # A debug build takes the digest of 100 MB in many seconds.
    const Size = (when defined(release): 100 else: 16) * 1024 * 1024
    proc run() =
      var pdf = newStringOfCap(2 * Size + 2048)
      var table = "xref\n0 5\n" & line(0, 'f', 65535)
      pdf.add "%PDF-1.7\n"
      for num, text in [
        "<</Type/Catalog/Pages 2 0 R/Large 3 0 R/Half 4 0 R>>",
        "<</Type/Pages/Kids[]/Count 0>>",
      ]:
        table.add line(pdf.len)
        pdf.add $(num + 1) & " 0 obj\n" & text & "\nendobj\n"
      for (num, size) in [(3, Size), (4, Size div 2)]:
        table.add line(pdf.len)
        pdf.add $num & " 0 obj\n<</Length " & $size & ">>\nstream\n"
        pdf.setLen(pdf.len + size)
        pdf.add "\nendstream\nendobj\n"
      let start = pdf.len
      pdf.add table & "trailer\n<</Root 1 0 R/Size 5>>\nstartxref\n" & $start &
        "\n%%EOF\n"
      var e = editPdf(move(pdf))
      let opened = getOccupiedMem()
      doAssert getMaxMem() < opened + Size div 8
      var total = 0
      for part in e.wholeFile:
        total += part.len
      let peak = getMaxMem() - opened
      echo "a stream of ", Size, " bytes: at most ", peak, " beyond the opened file"
      doAssert total > Size + Size div 2
      doAssert peak < Size + Size div 8, "a stream was held twice: " & $peak

    run()

block titleChanged:
  # The case that could not be saved.
  var e = editPdf(fileOf(Base))
  e.put(Eight, toPdf(initPdfDict(@[("Title", toPdf("New"))])))
  let saved = e.save
  var r = openPdf(saved)
  doAssert r.resolve(r.trailer["Info"]).item("Title") == toPdf("New")
  doAssert e.compared(saved).len == 8
  readOutside(saved)

block usedAsTheyAre:
  let plain = fileOf(Base)
  savedWell(plain)
  savedWell("junk before\n" & plain)
  savedWell(plain & "junk behind", [nkFileEnd])
  savedWell(plain.strip(leading = false))
  savedWell(
    fileOf(Base.with((3, pageOf(4).replace(" 0 R/Res", " 3 R/Res"))), gens = [(4, 3)])
  )
  savedWell(fileOf(Base, size = 3))
  savedWell(fileOf(Base.with((1, "<</Type/Catalog/Pages 2 0 R/Dead 40 0 R>>"))))
  savedWell(fileOf(Base.with((5, pageOf(6, parent = 7)))))

block linearized:
  if findExe("qpdf").len == 0:
    echo "Skipping the linearized file (qpdf is absent)"
  else:
    let folder = createTempDir("whole", "")
    defer:
      removeDir(folder)
    writeFile(folder / "plain.pdf", fileOf(Base))
    discard
      output("qpdf", "--linearize", folder / "plain.pdf", folder / "linearized.pdf")
    let pdf = readFile(folder / "linearized.pdf")
    doAssert "/Linearized" in pdf
    var e = editPdf(pdf)
    doAssert "/Linearized" notin e.save
    savedWell(pdf)

block mendedByTheReader:
  let wrongLength = shows("First").replace("/Length ", "/Length 9")
  savedWell(fileOf(Base, wrong = 4), [nkRebuiltMisplaced])
  savedWell(fileOf(Base.with((4, wrongLength))), [nkLengthWrong])
  savedWell(
    fileOf(Base).replace("(Old)>>\nendobj", "(Old)>>       "), [nkEndobjMissing]
  )
  let whole = fileOf(Base)
  savedWell(
    whole[0 ..< whole.find("xref")] & "trailer\n<</Root 1 0 R/Info 8 0 R>>\n",
    [nkRebuiltUnreadable],
  )

block correctedOnTheWay:
  # Object 2 has no entry, and that of object 3 leads to it. The walk meets object 2 first,
  # when it is still null, and object 3 has the table corrected.
  let catalog = "<</Type/Catalog/All[2 0 R 3 0 R]>>"
  let pdf = fileOf([(1, catalog), (2, "(two)"), (3, "(three)")], trailer = "")
  let entry = "2 1\n" & line(pdf.find("2 0 obj"))
  let last = "3 1\n" & line(pdf.find("3 0 obj"))
  doAssert entry in pdf and last in pdf
  var e = editPdf(
    pdf.replace(entry, "4 1\n" & line(0, 'f')).replace(
      last, "3 1\n" & line(pdf.find("2 0 obj"))
    )
  )
  let saved = e.save
  doAssert e.notes == @[PdfNote(what: nkRebuiltMisplaced)]
  doAssert "(two)" in saved and "(three)" in saved
  doAssert e.compared(saved).len == 3

block exactValues:
  let odd =
    "[99999999999999999999 -9223372036854775808 47.12345678901 0.0000001 -0.0 .5 " &
    "/A#00B /#23#20 (\\000\\r\\n\\\\\\)) <ff00> true null]"
  # qpdf warns of the name with a zero byte alone.
  savedWell(fileOf(Base.with((8, "<</Odd " & odd.replace("/A#00B ", "") & ">>"))))
  let pdf = fileOf(Base.with((8, "<</Odd " & odd & ">>")))
  var e = editPdf(pdf)
  let saved = e.save
  let numbers = e.compared(saved, [nkNulInName])
  var before = openPdf(pdf)
  var after = openPdf(saved)
  doAssert before.load(Eight) == after.load(numbers[Eight])
  doAssert after.load(numbers[Eight]).item("Odd").arrayVal[2] == toPdf(47.12345678901)

block objectStreams:
  let pdf =
    packedFile(Base.filterIt(it.num notin [4, 6]), Base.filterIt(it.num in [4, 6]))
  savedWell(pdf)
  var e = editPdf(pdf)
  let saved = e.save
  doAssert "/ObjStm" notin saved and "/XRef" notin saved
  doAssert saved.startsWith("%PDF-1.7\n")

proc startAt(pdf: string): int =
  let at = pdf.rfind("startxref\n") + "startxref\n".len
  parseInt(pdf[at ..< pdf.find('\n', at)])

proc withTrailer(pdf, extra: string): string =
  ## An update whose newest trailer adds `extra` and names the previous table.
  let prev = pdf.startAt
  result = pdf
  let start = result.len
  result.add "xref\n0 1\n" & line(0, 'f', 65535) & "trailer\n<</Size 9/Root 1 0 R" &
    extra & "/Prev " & $prev & ">>\nstartxref\n" & $start & "\n%%EOF\n"

proc breakStart(pdf: string): string =
  let at = pdf.rfind("startxref\n") + "startxref\n".len
  pdf[0 ..< at] & "3" & pdf[pdf.find('\n', at) .. ^1]

block trailerEntries:
  # What only another entry of the trailer reaches is kept. The checksum of the old
  # bytes is not, nor is an entry that only an older trailer has.
  let source = streamOf("/Type/EmbeddedFile/Length 6", "source")
  let bodies =
    Base.with((9, source), (10, "<</More 11 0 R>>"), (11, "(deep)"), (12, "(old)"))
  let extra =
    "/AdditionalStreams[/text#2Fplain 9 0 R]/DocChecksum/AB/Mine 10 0 R/Direct<</A[1 2]>>"
  let classic = fileOf(bodies, Info & extra & "/OldOnly 12 0 R")
  savedWell(classic, count = 12)
  var e = editPdf(classic)
  var r = openPdf(e.save)
  doAssert r.trailer["OldOnly"].kind == pkRef
  doAssert r.resolve(r.trailer["AdditionalStreams"].arrayVal[1]).streamData == "source"
  doAssert r.resolve(r.resolve(r.trailer["Mine"]).item("More")) == toPdf("deep")
  doAssert r.trailer["Direct"].item("A").arrayVal.len == 2
  doAssert "DocChecksum" notin r.trailer
  let updated = classic.withTrailer("/Kept 9 0 R")
  var u = editPdf(updated)
  let updatedSaved = u.save
  var updatedReader = openPdf(updatedSaved)
  doAssert updatedReader.resolve(updatedReader.trailer["Kept"]).streamData == "source"
  doAssert "OldOnly" notin updatedReader.trailer and "Prev" notin updatedReader.trailer
  let packed = packedFile(
    @[(10, "(packed)")],
    Base.with((9, source)),
    more = "/AdditionalStreams[/text#2Fplain 9 0 R]/DocChecksum/AB",
  )
  var p = editPdf(packed)
  let packedSaved = p.save
  var packedReader = openPdf(packedSaved)
  doAssert packedReader.resolve(packedReader.trailer["AdditionalStreams"].arrayVal[1]).streamData ==
    "source"
  doAssert "DocChecksum" notin packedReader.trailer
  doAssert "W" notin packedReader.trailer
  let hybrid = packed.withTrailer("/XRefStm " & $packed.startAt & "/Odd 9 0 R")
  var h = editPdf(hybrid)
  let hybridSaved = h.save
  var hybridReader = openPdf(hybridSaved)
  doAssert hybridReader.resolve(hybridReader.trailer["Odd"]).streamData == "source"
  doAssert "XRefStm" notin hybridReader.trailer
  let rebuilt = classic.breakStart
  var b = editPdf(rebuilt)
  let rebuiltSaved = b.save
  var rebuiltReader = openPdf(rebuiltSaved)
  doAssert rebuiltReader.resolve(rebuiltReader.trailer["AdditionalStreams"].arrayVal[1]).streamData ==
    "source"
  doAssert b.notes.len > 0

block trailerHoles:
  # An entry that leads to nothing is null. A signature reached only so is a loss, and
  # a changed object reached only so is written.
  let missing = fileOf(Base, Info & "/Gone 12 0 R")
  var e = editPdf(missing)
  let saved = e.save
  doAssert openPdf(saved).trailer["Gone"].kind == pkNull
  let signature =
    "<</Filter/Adobe.PPKLite/ByteRange[0 10 20 30]/Contents<308200ff28295c>>>"
  let signed = fileOf(Base.with((9, signature)), Info & "/Sig 9 0 R")
  let kept = signed.refuses(lossSignature)
  doAssert "Adobe.PPKLite" in kept
  var changed = editPdf(fileOf(Base.with((9, "(old)")), Info & "/Mine 9 0 R"))
  changed.put(PdfRef(num: 9), toPdf("changed"))
  doAssert "(changed)" in changed.save

block encryptEntries:
  for trailer in [Info & "/Encrypt null", Info & "/Encrypt 12 0 R"]:
    var e = editPdf(fileOf(Base, trailer))
    doAssert not e.reader.isProtected, trailer
    doAssert "Encrypt" notin openPdf(e.save).trailer, trailer

block identityRepairs:
  # Object 2 is free, so the walk takes it for null and does not correct the table. /ID
  # leads elsewhere, and that correction brings object 2 to life. Both must run again,
  # or the save would leave it out.
  var pdf = "%PDF-1.4\n"
  proc addObj(num: int, text: string): int =
    result = pdf.len
    pdf.add $num & " 0 obj\n" & text & "\nendobj\n"

  let catalog = addObj(1, "<</Type/Catalog/Pages 2 0 R>>")
  let pages = addObj(2, "(alive)")
  discard addObj(10, "[(one)(two)]")
  let xref = pdf.len
  pdf.add "xref\n0 11\n" & line(0, 'f', 65535)
  for num in 1 .. 10:
    let offset =
      if num == 1:
        catalog
      elif num == 10:
        pages
      else:
        0
    pdf.add line(offset, if offset == 0: 'f' else: 'n')
  pdf.add "trailer\n<</Size 11/Root 1 0 R/ID 10 0 R>>\nstartxref\n" & $xref & "\n%%EOF\n"
  var e = editPdf(pdf)
  let saved = e.save
  doAssert "(alive)" in saved
  doAssert e.notes == @[PdfNote(what: nkRebuiltMisplaced)]

type Packing = object ## A file of object streams, and what each unpacks to.
  pdf: string
  unpacked: seq[int]

func packing(groups: openArray[seq[Body]], bodies: openArray[Body]): Packing =
  ## A file whose table is a stream, with one object stream for each of `groups`. Their
  ## numbers follow the highest of the objects.
  var highest = 0
  for group in @groups & @[@bodies]:
    for (num, _) in group:
      highest = max(highest, num)
  result = Packing(pdf: "%PDF-1.5\n")
  var rows = newSeqWith(highest + groups.len + 2, tableRow(0, 0, 0))
  var plain = @bodies
  for i, group in groups:
    let holder = highest + 1 + i
    var pairs, values = ""
    for index, (num, text) in group:
      pairs.add $num & " " & $values.len & " "
      values.add text & " "
      rows[num] = tableRow(2, holder, index)
    result.unpacked.add pairs.len + values.len
    plain.add (
      holder,
      streamOf(
        "/Type/ObjStm/N " & $group.len & "/First " & $pairs.len & "/Length " &
          $result.unpacked[^1],
        pairs & values,
      ),
    )
  for (num, text) in plain:
    rows[num] = tableRow(1, result.pdf.len, 0)
    result.pdf.add $num & " 0 obj\n" & text & "\nendobj\n"
  let start = result.pdf.len
  rows[^1] = tableRow(1, start, 0)
  let table = rows.join
  result.pdf.add $rows.high & " 0 obj\n" &
    streamOf(
      "/Type/XRef/W[1 4 4]/Size " & $rows.len & "/Root 1 0 R/Length " & $table.len,
      table,
    ) & "\nendobj\nstartxref\n" & $start & "\n%%EOF\n"

func catalogTo(nums: openArray[int]): seq[Body] =
  ## A catalog that refers to these objects in this order, and an empty page tree.
  var all = ""
  for num in nums:
    all.add $num & " 0 R "
  @[
    (1, "<</Type/Catalog/Pages 2 0 R/All[" & all & "]>>"),
    (2, "<</Type/Pages/Kids[]/Count 0>>"),
  ]

const
  First = 10 ## The number of the first packed object.
  Mega = 1024 * 1024
  Caches = [0, Mega, 64 * Mega]

func inTurn(streams, members, bytes: int): Packing =
  ## The catalog names one object of each stream, then the next of each. The numbers of
  ## one stream's objects lie apart too. An object takes about `bytes`.
  var groups = newSeq[seq[Body]](streams)
  for i in 0 ..< streams * members:
    let text = "(member " & $(First + i) & ' '.repeat(bytes) & ")"
    groups[i mod streams].add (First + i, text)
  packing(groups, catalogTo(toSeq(First ..< First + streams * members)))

func scattered(streams, members, bytes: int): Packing =
  ## As `inTurn`, but which stream holds an object, and when it is named, is mixed.
  let count = streams * members
  var groups = newSeq[seq[Body]](streams)
  var order: seq[int] = @[]
  for i in 0 ..< count:
    # 7919 is a prime and divides no count used here, so each object comes up once.
    let mixed = i * 7919 mod count
    let text = "(member " & $(First + mixed) & ' '.repeat(bytes) & ")"
    groups[i div members].add (First + mixed, text)
    order.add First + i
  packing(groups, catalogTo(order))

proc unpackedBy(e: var PdfEdit, saved: var string): tuple[walk, save: int] =
  ## Counts the bytes that `losses` unpacks, and then those that `wholeFile` does. At each
  ## chunk the reader keeps no more than its limit.
  let before = e.reader.unpackedBytes
  doAssert e.losses(saveWhole) == {}
  result.walk = e.reader.unpackedBytes - before
  saved = ""
  for part in e.wholeFile:
    saved.add part
    let r {.cursor.} = e.reader
    doAssert r.keptBytes + r.containerBytes <= r.limits.maxCachedBytes
  result.save = e.reader.unpackedBytes - before - result.walk

proc unpackedBy(file: Packing, cache: int): tuple[walk, save: int] =
  ## The same for a file that nobody changed. The new file has every object.
  var e = editPdf(file.pdf, PdfLimits(maxCachedBytes: cache))
  var saved = ""
  result = e.unpackedBy(saved)
  doAssert "/ObjStm" notin saved
  discard e.compared(saved)

block objectStreamOnce:
  # Bytes unpacked are counted, never the clock. Without a cache the walk unpacks each
  # object stream once, and so does the writing, however many there are.
  for (name, few, many) in [
    ("many streams", inTurn(50, 2, 10), inTurn(200, 2, 10)),
    ("many objects", inTurn(3, 200, 10), inTurn(3, 800, 10)),
    ("scattered", scattered(20, 20, 10), scattered(80, 20, 10)),
    ("above 1 MB", scattered(8, 8, 8000), scattered(32, 8, 8000)),
  ]:
    for file in [few, many]:
      let all = file.unpacked.sum
      for cache in Caches:
        let (walk, save) = file.unpackedBy(cache)
        let told =
          name & ", cache " & $cache & ": " & $walk & " and " & $save & " of " & $all
        doAssert walk == all, told
        if cache == 0:
          doAssert save == 2 * all, told
        elif all < cache div 2:
          doAssert save == 0, told
        else:
          doAssert save <= 2 * all, told

block pagesInStreams:
  # In a sound file the page tree is not read once more. In another it is read level by
  # level too: pages listed in mixed order over many object streams unpack each of them
  # once more for the walk, not once for each page.
  var groups: seq[seq[Body]] = @[newSeq[Body]()]
  var kids = ""
  for i in 0 ..< 1600:
    if groups[^1].len == 20:
      groups.add @[]
    groups[^1].add (First + i, "<</Type/Page/Parent 2 0 R>>")
    kids.add $(First + i * 7919 mod 1600) & " 0 R "
  for (more, times) in [("", 1), ("/Lost 9999 0 R", 2)]:
    let bodies = [
      (1, "<</Type/Catalog/Pages 2 0 R" & more & ">>"),
      (2, "<</Type/Pages/Count 1600/Kids[" & kids & "]>>"),
    ]
    let file = packing(groups, bodies)
    let all = file.unpacked.sum
    doAssert file.unpackedBy(0) == (times * all, (times + 1) * all), more

block backToAStream:
  # The catalog leads to a stream, that to a second, and that to the first again: three
  # steps to walk. The writing unpacks each once, though the walk met them as a, b, a.
  func file(triples: int): Packing =
    var groups: seq[seq[Body]] = @[]
    var starts: seq[int] = @[]
    for i in 0 ..< triples:
      let num = First + 3 * i
      starts.add num
      groups.add @[
        (num, "<</Next " & $(num + 1) & " 0 R>>"), (num + 2, "(end " & $i & ")")
      ]
      groups.add @[(num + 1, "<</Next " & $(num + 2) & " 0 R>>")]
    packing(groups, catalogTo(starts))

  for triples in [10, 40]:
    let packed = file(triples)
    let all = packed.unpacked.sum
    var twice = 0 # The streams that the walk comes back to.
    for i in countup(0, packed.unpacked.high, 2):
      twice += packed.unpacked[i]
    for cache in Caches:
      let (walk, save) = packed.unpackedBy(cache)
      let told = $triples & ", cache " & $cache & ": " & $walk & " and " & $save
      if cache == 0:
        doAssert walk == all + twice, told
        doAssert save - walk == all, told & ": the writing unpacks a stream again"
      else:
        doAssert walk == all and save == 0, told

block largerThanTheCache:
  # The first stream alone is above 1 MB, the small ones are not. They stay in the cache.
  for (small, members) in [(5, 20), (20, 80)]:
    var groups: seq[seq[Body]] = @[@[]]
    var order: seq[int] = @[]
    for i in 0 ..< members:
      groups[0].add (First + i, "(" & 'x'.repeat(2 * Mega div members) & ")")
    for i in 0 ..< small:
      groups.add @[(First + members + i, "(small " & $i & ")")]
    for i in 0 ..< max(small, members):
      if i < members:
        order.add First + i
      if i < small:
        order.add First + members + i
    let file = packing(groups, catalogTo(order))
    let all = file.unpacked.sum
    let (walk, save) = file.unpackedBy(Mega)
    doAssert walk == all, $walk & " of " & $all
    doAssert save == 2 * file.unpacked[0], $save & " of " & $file.unpacked[0]

block changedMember:
  # A changed object is not read from its stream, and one whose objects are all changed
  # is not unpacked.
  for streams in [5, 20]:
    let file = inTurn(streams, 3, 10)
    var e = editPdf(file.pdf, PdfLimits(maxCachedBytes: 0))
    e.put(PdfRef(num: First + 1), toPdf("one changed")) # In the second stream.
    for member in 0 ..< 3: # All of the first.
      e.put(PdfRef(num: int32(First + member * streams)), toPdf("all changed"))
    var saved = ""
    let before = e.reader.unpackedBytes
    let (walk, save) = e.unpackedBy(saved)
    let read = file.unpacked.sum - file.unpacked[0]
    doAssert before == 0 and walk == read and save == 2 * read, $walk & " and " & $save
    doAssert saved.count("(one changed)") == 1 and saved.count("(all changed)") == 3
    doAssert saved.count("(member ") == 3 * streams - 4
    discard e.compared(saved)

block memberLeadsElsewhere:
  # Each object of the first half is only a reference to one in a stream of the other
  # half. Such a stream has nothing to write, so the writing does not unpack it.
  for pairs in [5, 20]:
    var links, ends: seq[seq[Body]] = @[]
    for i in 0 ..< pairs:
      links.add @[(First + i, $(First + pairs + (i + 1) mod pairs) & " 0 R")]
      ends.add @[(First + pairs + i, "(end " & $i & ")")]
    let file = packing(links & ends, catalogTo(toSeq(First ..< First + pairs)))
    let all = file.unpacked.sum
    let written = file.unpacked[pairs .. ^1].sum
    for cache in Caches:
      let (walk, save) = file.unpackedBy(cache)
      let told = "cache " & $cache & ": " & $walk & " and " & $save & " of " & $all
      doAssert walk == all, told
      doAssert save == (if cache == 0: all + written else: 0), told

when declared(getOccupiedMem):
  block noValueIsKept:
    # What a save holds beside the reader's cache does not grow with the objects read.
    proc heldBySave(streams: int): int =
      var groups = newSeq[seq[Body]](streams)
      for i in 0 ..< streams * 10:
        groups[i mod streams].add (First + i, "[" & "1 ".repeat(500) & "]")
      let file = packing(groups, catalogTo(toSeq(First ..< First + streams * 10)))
      var e = editPdf(file.pdf, PdfLimits(maxCachedBytes: 0))
      let opened = getOccupiedMem()
      result = 0
      for part in e.wholeFile:
        result = max(result, getOccupiedMem() - opened)

    let few = heldBySave(10)
    let many = heldBySave(40)
    doAssert many < few + 100 * 1024, $few & " bytes held, then " & $many

block unreadable:
  let damaged = Base.with((1, "<</Type/Catalog/Pages 2 0 R/Bad 9 0 R>>"), (9, "<</A"))
  let saved = fileOf(damaged).refuses(lossUnreadable)
  doAssert "/Bad null" in saved
  readOutside(saved)
  # A stream whose /Length cannot be read for a limit.
  let long = Base.with((4, streamOf("/Length 9 0 R", "abc")), (9, "(12345678)"))
  var e = editPdf(fileOf(long), PdfLimits(maxStringBytes: 7))
  doAssert e.losses(saveWhole) == {lossUnreadable}
  doAssert e.notes == @[PdfNote(what: nkObjectUnreadable, num: 4)]
  doAssert "/Contents null" in e.save({lossUnreadable})
  # In an object stream the reader gives null and says so, or refuses all of them.
  let packed = @[(8, "<</Title")]
  discard packedFile(packed, Base[0 .. 6]).refuses(lossUnreadable)
  discard packedFile([Base[7]], Base[0 .. 6], "/Filter/No").refuses(lossUnreadable)
  # What nothing reaches, and what was replaced, is no loss.
  savedWell(fileOf(Base.with((9, "<</A"))))
  e = editPdf(fileOf(damaged))
  e.put(PdfRef(num: 9), toPdf("whole"))
  doAssert e.losses(saveWhole) == {}
  # Nor is it one when `add` has met it, or an object that is null or empty.
  e = editPdf(fileOf(Base.with((9, "<</A"))))
  discard e.add(toPdf())
  doAssert e.notes == @[PdfNote(what: nkObjectUnreadable, num: 9)]
  doAssert e.losses(saveWhole) == {}
  for nothing in ["null", ""]:
    e = editPdf(fileOf(Base.with((8, nothing))))
    doAssert e.losses(saveWhole) == {}
    doAssert "Info" notin openPdf(e.save).trailer

block signed:
  const Contents = "\x30\x82\x00\xFF()\\"
  const Hex = "<308200ff28295c>"
  for signature in [
    "<</Filter/Adobe.PPKLite/ByteRange[0 10 20 30]/Contents" & Hex & ">>",
    "<</Type/Sig/Contents" & Hex & ">>",
    "<</Type/DocTimeStamp/Contents" & Hex & ">>",
  ]:
    for (field, extra) in {
      "<</FT/Sig/V 10 0 R>>": @[(10, signature)],
      "<</FT/Sig/V[" & signature & "]>>": @[],
    }:
      let bodies =
        Base.with((1, "<</Type/Catalog/Pages 2 0 R/F 9 0 R>>"), (9, field)) & extra
      let saved = fileOf(bodies).refuses(lossSignature)
      readOutside(saved)
      var r = openPdf(saved)
      var value = r.resolve(r.trailer["Root"]).item("F")
      value = r.resolve(value).item("V")
      value =
        if value.kind == pkArray:
          value.arrayVal[0]
        else:
          r.resolve(value)
      doAssert value.item("Contents") == toPdf(Contents)
  # A filled field whose value has no /Type and no /ByteRange.
  let filled = "<</FT/Sig/V<</Filter/Adobe.PPKLite/Contents" & Hex & ">>>>"
  discard fileOf(Base.with((1, "<</Type/Catalog/Pages 2 0 R/F 9 0 R>>"), (9, filled)))
    .refuses(lossSignature)
  # A field that is not signed yet, and a signature that nothing reaches.
  savedWell(
    fileOf(
      Base.with(
        (1, "<</Type/Catalog/Pages 2 0 R/F<</FT/Sig/ByteRange null>>>>"),
        (9, "<</Type/Sig>>"),
      )
    )
  )

block deletedByAnUpdate:
  # The object is gone, and what referred to it is null.
  proc deleting(old: string, at: PdfRef): string =
    var u = initPdfUpdate(openPdf(old))
    u.delete(at)
    u.finish()
    old & u.take()

  let pdf = deleting(deleting(fileOf(Base), Four), Eight)
  var e = editPdf(pdf)
  doAssert e.losses(saveWhole) == {}
  let saved = e.save
  doAssert e.compared(saved).len == 6 and openPdf(saved).refs.len == 6
  doAssert "First" notin saved and "Second" in saved and saved.count("null") == 1
  doAssert "Info" notin openPdf(saved).trailer
  readOutside(saved, @["Second"])
  # What a signature covers is deleted, and the signature is still there to be lost.
  let signedBy = "<</Type/Sig/ByteRange[0 10 20 30]/Contents<00>>>"
  let signed =
    fileOf(Base.with((1, "<</Type/Catalog/Pages 2 0 R/F 9 0 R>>"), (9, signedBy)))
  discard deleting(signed, Four).refuses(lossSignature)
  var unsigned = editPdf(deleting(signed, PdfRef(num: 9)))
  doAssert unsigned.losses(saveWhole) == {}
  doAssert "/F null" in unsigned.save

block sharedAndCircular:
  var bodies = Base.with((1, "<</Type/Catalog/Pages 2 0 R/All 9 0 R>>"))
  bodies.add (9, "[" & "10 0 R ".repeat(1000) & "]")
  bodies.add (10, "<</Up 9 0 R/Me 10 0 R>>")
  savedWell(fileOf(bodies), count = 10)

block links:
  # An object that is itself a reference: 9 leads to 11, and 12 and 13 to each other.
  let catalog = "<</Type/Catalog/Pages 9 0 R/A 10 0 R/B 11 0 R>>"
  let good = Base.with((1, catalog), (9, "2 0 R"), (10, "11 0 R"), (11, "(end)"))
  savedWell(fileOf(good), count = 9)
  let circle =
    Base.with((1, "<</Type/Catalog/Pages 2 0 R/C 12 0 R/D 14 0 R>>")) &
    @[(12, "13 0 R"), (13, "12 0 R"), (14, "12 0 R")]
  var e = editPdf(fileOf(circle))
  doAssert e.losses(saveWhole) == {lossUnreadable}
  doAssert e.notes == @[PdfNote(what: nkObjectUnreadable, num: 12)]
  let saved = fileOf(circle).refuses(lossUnreadable)
  doAssert "/C null/D null" in saved
  readOutside(saved)

block longChains:
  # The objects lead to each other, or are themselves references: to a string or to nothing.
  const Count = 100_000
  for (before, after, last, written) in [
    ("<</Next ", ">>", "(the end)", Count),
    ("", "", "(the end)", 1),
    ("", "", "null", 0),
  ]:
    var bodies = @[(1, "<</Type/Catalog/First 2 0 R>>")]
    for num in 2 .. Count:
      bodies.add (num, before & $(num + 1) & " 0 R" & after)
    bodies.add (Count + 1, last)
    var e = editPdf(fileOf(bodies, trailer = ""))
    let saved = e.save
    doAssert openPdf(saved).refs.len == written + 1
    doAssert ("(the end)" in saved) == (written > 0)

block dataInAnotherFile:
  let elsewhere = streamOf("/F(data.bin)/FFilter/FlateDecode/Length 3", "abc")
  let catalog = (1, "<</Type/Catalog/Pages 2 0 R/Data 9 0 R>>")
  let pdf = fileOf(Base.with(catalog, (9, elsewhere)))
  var e = editPdf(pdf)
  doAssert "/F(data.bin)/FFilter/FlateDecode" in e.save
  savedWell(pdf, count = 9)

block withoutPages:
  var e = editPdf(fileOf([(1, "<</Type/Catalog/Lang(en)>>")], trailer = ""))
  let saved = e.save
  doAssert e.compared(saved).len == 1
  doAssert "Info" notin openPdf(saved).trailer

proc failsAtOnce(e: var PdfEdit, kind: typedesc) =
  ## Saving, and asking for the losses, must raise this before the first chunk.
  var chunks = 0
  doAssertRaises kind:
    for part in e.wholeFile({low(SaveLoss) .. high(SaveLoss)}):
      inc chunks
  doAssert chunks == 0
  doAssertRaises kind:
    discard e.losses(saveWhole)

block catalogs:
  var e = editPdf(fileOf([(1, "(no catalog)")], trailer = ""))
  e.failsAtOnce(PdfSyntaxError)
  # A changed catalog counts, also in place of none.
  e.put(
    One, toPdf(initPdfDict(@{"Type": toPdf(PdfName("Catalog")), "Lang": toPdf("en")}))
  )
  doAssert "/Lang(en)" in e.save
  # What the changes leave must be one by the reader's rules, or the saved file would not
  # open: /Type /Catalog, or pages.
  for value in [
    toPdf(),
    toPdf(1),
    toPdf(PdfDict()),
    toPdf(initPdfDict(@{"Lang": toPdf("en")})),
    toPdf(initPdfDict(@{"Pages": toPdf(1)})),
  ]:
    e = editPdf(fileOf(Base))
    e.put(One, value)
    e.failsAtOnce(PdfValueError)
  e = editPdf(fileOf(Base))
  e.put(One, toPdf(initPdfDict(@{"Pages": toPdf(PdfRef(num: 2))})))
  let bare = e.save
  doAssert keysOf(catalogDict(bare)) == @["Pages", "Type"]
  doAssert catalogDict(bare).hasType("Catalog")
  doAssert editPdf(bare).notes.len == 0
  readOutside(bare)
  # A wrong /Type is replaced. The other entries stay, in their order.
  e = editPdf(fileOf(Base))
  e.put(
    One,
    toPdf(
      initPdfDict(
        @{
          "Type": toPdf(PdfName("Page")),
          "Pages": toPdf(PdfRef(num: 2)),
          "Lang": toPdf("en"),
        }
      )
    ),
  )
  let wrong = catalogDict(e.save)
  doAssert keysOf(wrong) == @["Type", "Pages", "Lang"]
  doAssert wrong.hasType("Catalog") and wrong.getOrDefault("Lang") == toPdf("en")
  # /Type that leads to another name is named. One that leads to /Catalog stays a reference.
  e = editPdf(fileOf(Base.with((9, "/Page"))))
  e.put(
    One,
    toPdf(initPdfDict(@{"Type": toPdf(PdfRef(num: 9)), "Pages": toPdf(PdfRef(num: 2))})),
  )
  doAssert catalogDict(e.save).hasType("Catalog")
  e = editPdf(fileOf(Base.with((9, "/Catalog"))))
  e.put(
    One,
    toPdf(initPdfDict(@{"Type": toPdf(PdfRef(num: 9)), "Pages": toPdf(PdfRef(num: 2))})),
  )
  doAssert catalogDict(e.save).getOrDefault("Type").kind == pkRef
  # The page tree's root, a node and a page have none. Only the catalog is named.
  let tree = Base.with(
    (1, "<</Pages 2 0 R>>"),
    (2, "<</Kids[9 0 R]/Count 1>>"),
    (3, "<</Parent 9 0 R/MediaBox[0 0 200 60]/Contents 4 0 R>>"),
    (9, "<</Parent 2 0 R/Kids[3 0 R]/Count 1>>"),
  )
  e = editPdf(fileOf(tree))
  var r = openPdf(e.save)
  let rootDict = r.resolve(r.trailer["Root"]).dictVal
  doAssert rootDict.hasType("Catalog") and keysOf(rootDict) == @["Pages", "Type"]
  let pages = r.resolve(rootDict["Pages"]).dictVal
  doAssert "Type" notin pages
  let node = r.resolve(pages["Kids"].arrayVal[0]).dictVal
  doAssert "Type" notin node
  let page = r.resolve(node["Kids"].arrayVal[0]).dictVal
  doAssert "Type" notin page
  # /Root leads elsewhere: the reader finds the catalog.
  e = editPdf(fileOf(Base, root = "/Root 7 0 R"))
  readOutside(e.save)
  doAssert e.notes == @[PdfNote(what: nkRootWrong, num: 1)]
  # Both entries stand in the trailer itself.
  let root = "/Root<</Type/Catalog/Pages 2 0 R>>"
  e = editPdf(fileOf(Base, trailer = "/Info<</Title(In) /Font 7 0 R>>", root = root))
  let saved = e.save
  doAssert e.compared(saved).len == 6
  doAssert openPdf(saved).refs.len == 8
  readOutside(saved)
  # A catalog that stands in the trailer, with no /Type or a wrong one, is named too.
  e = editPdf(fileOf(Base, root = "/Root<</Pages 2 0 R/Lang(en)>>"))
  let stood = catalogDict(e.save)
  doAssert keysOf(stood) == @["Pages", "Lang", "Type"] and stood.hasType("Catalog")
  readOutside(e.save)
  e = editPdf(fileOf(Base, root = "/Root<</Type/Page/Pages 2 0 R>>"))
  doAssert catalogDict(e.save).hasType("Catalog")
  readOutside(e.save)

proc marks(pdf: string): seq[int] =
  ## The number under `/Mark` of each page that the reader finds, or -1.
  var r = openPdf(pdf)
  let listed = r.readPages
  for leaf in listed.leaves:
    let mark = r.pageDict(leaf).getOrDefault("Mark")
    result.add (if mark.kind == pkInt: int(mark.intVal) else: -1)

proc saveAll(e: var PdfEdit): string =
  e.save({low(SaveLoss) .. high(SaveLoss)})

proc resaved(pdf: string, limits = PdfLimits()): string =
  var e = editPdf(pdf, limits)
  e.saveAll

const
  Sheet = "/Mark 3/MediaBox[0 0 200 60]/Resources<</Font<</F 7 0 R>>>>"
  Unreadable = (9, "<</A") ## An object that is written as null.

func damaged(bodies: seq[Body]): seq[Body] =
  ## The same objects, with something in `/Info` that is written as null.
  bodies.with((8, "<</Title 9 0 R>>"), Unreadable)

proc guessed(page: string, tree = "/Type/Pages/Kids[3 0 R 5 0 R]/Count 2"): string =
  ## A file whose object 3 is `page`, and object 2 the root of the page tree.
  fileOf(Base.with((2, "<<" & tree & ">>"), (3, page), Unreadable))

proc keepsPages(pdf: string, expected: seq[int]): string =
  ## Saves the file as it is, picked and turned: each has the pages that the reader found.
  doAssert pdf.marks == expected, "before: " & $pdf.marks & "\n" & pdf
  var e = editPdf(pdf)
  result = e.saveAll
  doAssert result.marks == expected, "saved: " & $result.marks & "\n" & pdf
  if expected.len > 0:
    e = editPdf(pdf)
    e.selectPages([expected.high, 0])
    let picked = e.saveAll.marks
    doAssert picked == @[expected[^1], expected[0]], "picked: " & $picked & "\n" & pdf
    e = editPdf(pdf)
    e.turnPages([0], turnRight)
    let turned = e.saveAll
    doAssert turned.marks == expected, "turned: " & $turned.marks & "\n" & pdf

proc pageAt(pdf: string, index: int): PdfDict =
  var r = openPdf(pdf)
  let listed = r.readPages
  r.pageDict(listed.leaves[index])

block guessedPages:
  # Missing or wrong, also through a reference: named where any object is null.
  for kind in ["", "/Type/Pages", "/Type/Font", "/Type 1", "/Type 9 0 R", "/Type 8 0 R"]:
    let page = "<<" & kind & Sheet & "/Contents 4 0 R>>"
    let saved = fileOf(Base.with((3, page)).damaged).keepsPages(@[3, -1])
    doAssert saved.pageAt(0).hasType("Page"), kind
    readOutside(saved)
    # A sound file has the page as it was.
    if kind != "/Type 9 0 R":
      let kept = fileOf(Base.with((3, page))).keepsPages(@[3, -1]).pageAt(0)
      doAssert not kept.hasType("Page") and ("Type" in kept) == (kind != ""), kind
    # `/Contents` that cannot be read, or that are missing, were the only sign of a page.
    for lost in ["9 0 R", "30 0 R"]:
      let bare = guessed("<<" & kind & "/Mark 3/Contents " & lost & ">>")
      let page = bare.keepsPages(@[3, -1]).pageAt(0)
      doAssert page.hasType("Page") and page.getOrDefault("Contents").kind == pkNull
  # The other entries stay in order.
  let bare = Base.with((3, "<<" & Sheet & ">>")).damaged
  let missing = fileOf(bare).keepsPages(@[3, -1]).pageAt(0)
  doAssert keysOf(missing) == @["Mark", "MediaBox", "Resources", "Type"]
  # A name behind a reference that is right stays a reference.
  let named = fileOf(Base.with((3, "<</Type 10 0 R/Mark 3>>"), (10, "/Page")).damaged)
  doAssert named.keepsPages(@[3, -1]).pageAt(0).getOrDefault("Type").kind == pkRef

block pagesWithKids:
  for kind in ["", "/Type/Page"]:
    let empty = guessed("<<" & kind & Sheet & "/Kids[]/Contents 9 0 R>>")
    let page = empty.keepsPages(@[3, -1]).pageAt(0)
    doAssert page.hasType("Page") and
      page.getOrDefault("Kids") == toPdf(newSeq[PdfObject]())
    doAssert page.getOrDefault("Contents").kind == pkNull
  # Kids that are there outweigh `/Type /Page` once `/Contents` are null: an empty array
  # keeps the page, and its kids.
  for contents in ["9 0 R", "30 0 R", "4 0 R"]:
    let full =
      guessed("<</Type/Page" & Sheet & "/Kids[5 0 R]/Contents " & contents & ">>")
    let page = full.keepsPages(@[3, -1]).pageAt(0)
    doAssert page.getOrDefault("Kids").arrayVal.len == 1
    doAssert (page.getOrDefault("Contents").kind == pkRef) == (contents == "4 0 R")
  # A node stays a node: with kids and `/Contents`, and with `/Kids` that become null.
  let node =
    guessed("<</Mark 3/Kids[5 0 R]/Contents 9 0 R>>", "/Type/Pages/Kids[3 0 R]")
  let kept = node.resaved
  doAssert node.marks == @[-1] and kept.marks == @[-1]
  doAssert "/Type/Page/Mark" notin kept
  for lost in [
    "/Kids 9 0 R/MediaBox[0 0 9 9]", "/Type/Pages/Kids 30 0 R/Contents 4 0 R"
  ]:
    discard guessed("<<" & lost & ">>").keepsPages(@[-1])

block pagesInPlace:
  # Written in `/Kids`, in an array of its own, in a node in place, and in the catalog.
  const Lost = "<</Mark 3/Contents 9 0 R>>"
  for (kids, more) in [
    ("[" & Lost & "5 0 R]", "null"),
    ("10 0 R", "[" & Lost & "5 0 R]"),
    ("[<</Kids 10 0 R>>5 0 R]", "[" & Lost & "]"),
    ("[<</Kids[" & Lost & "]>>5 0 R]", "null"),
  ]:
    let bodies =
      Base.with((2, "<</Type/Pages/Kids " & kids & ">>"), Unreadable, (10, more))
    doAssert fileOf(bodies).keepsPages(@[3, -1]).pageAt(0).hasType("Page")
  for pages in [Lost, "<</Kids[" & Lost & "]>>"]:
    let catalog = "<</Type/Catalog/Pages" & pages & ">>"
    discard fileOf(Base.with((1, catalog), Unreadable)).keepsPages(@[3])
    # In the trailer nothing can be picked, as no object holds the catalog.
    var e = editPdf(fileOf(Base.with(Unreadable), root = "/Root" & catalog))
    doAssert e.pageCount == 1 and e.saveAll.marks == @[3]
  # A sound file has it as it was.
  let sound = "<</Type/Catalog/Pages<</Mark 3/Contents 4 0 R>>>>"
  let kept = fileOf(Base.with((1, sound))).keepsPages(@[3]).pageAt(0)
  doAssert "Type" notin kept

block oddTrees:
  # Listed twice, and as the kid of itself.
  let twice =
    guessed("<</Mark 3/Contents 9 0 R>>", "/Type/Pages/Kids[3 0 R 3 0 R 2 0 R]")
  discard twice.keepsPages(@[3, 3])
  # The same object is the root and a page below a node, or the array of kids and a kid.
  let both = "/Mark 2/Type/Page/Kids[3 0 R]/Contents 9 0 R"
  discard guessed("<</Kids[2 0 R]>>", both).keepsPages(@[2])
  let listed = Base.with((2, "<</Type/Pages/Kids 10 0 R>>"), (10, "[10 0 R 3 0 R]"))
  discard fileOf(listed.damaged).keepsPages(@[-1])
  # An array of kids that holds a node with the same array: the reader takes it once.
  let again = Base.with(
    (2, "<</Type/Pages/Kids 10 0 R>>"), (10, "[<</Kids 10 0 R>><</Mark 3/Rotate 0>>]")
  )
  discard fileOf(again.damaged).keepsPages(@[3])
  # A node without /Kids gets none.
  let bare = fileOf(Base.with((2, "<</Type/Pages/Count 0>>")).damaged).keepsPages(@[])
  doAssert "<</Type/Pages/Count 0>>" in bare
  # What is an array where a page belongs is no page, and neither is what stands in it.
  let array =
    Base.with((2, "<</Type/Pages/Kids[10 0 R]>>"), (10, "[<</Contents 4 0 R>>]"))
  doAssert "/Type/Page>>" notin fileOf(array.damaged).resaved
  # The catalog is its own page tree. It stays `/Catalog`, unless it says `/Page`.
  for (kind, more) in [
    ("/Type/Catalog", "/Contents 9 0 R"),
    ("/Type/Catalog", "/Annots 9 0 R"),
    ("", "/Contents 9 0 R"),
    ("/Type/Page", "/Kids[3 0 R]/Contents 9 0 R"),
  ]:
    let catalog = "<<" & kind & "/Mark 1/Pages 1 0 R" & more & ">>"
    var e = editPdf(fileOf(Base.with((1, catalog), Unreadable)))
    let saved = e.saveAll
    doAssert saved.marks == @[1], catalog
    doAssert catalogDict(saved).hasType("Catalog") == (kind != "/Type/Page")

block catalogInItsTree:
  # Nothing is null, but as `/Catalog` the first would be a node and the second a page.
  for (entries, expected) in [
    ("/Type/Page/Mark 1/Kids[]/Pages 1 0 R", @[1]),
    ("/Type/Pages/Mark 1/MediaBox[0 0 9 9]/Pages 1 0 R", @[]),
  ]:
    let pdf = fileOf(Base.with((1, "<<" & entries & ">>")))
    doAssert pdf.marks == expected and pdf.resaved.marks == expected, entries

block longChain:
  # The way to `/Type` is too long to be followed, so this is a page. The new file leads
  # there at once, to a name that would make a node of it.
  var bodies = Base.with((3, "<</Mark 3/MediaBox[0 0 9 9]/Type 10 0 R>>"))
  let last = 10 + PdfLimits().maxReferenceHops
  for num in 10 ..< last:
    bodies.add (num, $(num + 1) & " 0 R")
  bodies.add (last, "/Pages")
  var e = editPdf(fileOf(bodies))
  doAssert e.pageCount == 2
  let saved = e.saveAll.marks
  doAssert saved == @[3, -1], $saved

block moreThanTheReaderLists:
  # A limit on the pages stops their list, but not a save.
  let limits = PdfLimits(maxPages: 1, maxPageTreeDepth: 1)
  doAssert fileOf(Base.damaged).resaved(limits) == fileOf(Base.damaged).resaved

proc randomEntry(rng: var Rand, choices: openArray[string]): string =
  ## One of the choices, each `#` in it a random object.
  result = ""
  for letter in rng.sample(choices):
    if letter == '#':
      result.add $rng.rand(1 .. 10) & " 0 R"
    else:
      result.add letter

proc randomDict(rng: var Rand, mark: int): string =
  ## A page, a node or neither, each sign of which can be missing, wrong or unreadable.
  const
    Types = ["", "", "/Type/Page", "/Type/Page", "/Type/Pages", "/Type/Font", "/Type #"]
    Kids = [
      "", "", "", "/Kids[]", "/Kids #", "/Kids[#]", "/Kids[# #]", "/Kids[# # #]",
      "/Kids[<</Mark 90/Contents #>>#]", "/Kids[<</Kids #/Contents #>>#]",
    ]
    Contents = ["", "/Contents #", "/Contents 9 0 R", "/Contents[#]"]
    Others = ["", "", "/MediaBox[0 0 9 9]", "/Annots 9 0 R", "/Rotate 90"]
  result = "<</Mark " & $mark
  for choices in [@Types, @Kids, @Contents, @Others]:
    result.add rng.randomEntry(choices)
  result.add ">>"

proc randomFile(rng: var Rand, isDamaged: bool): string =
  ## A file of random pages and nodes. Without damage hardly any object of it is null.
  let start = rng.randomEntry(["2 0 R", "2 0 R", "2 0 R", "#", "[#]", "<</Kids[#]>>"])
  var bodies: seq[Body] = @[(1, "<</Type/Catalog/Pages " & start & ">>")]
  for num in 2 .. 6:
    bodies.add (num, rng.randomDict(num))
  bodies.add (7, rng.randomEntry(["/Page", "/Pages", "#", "null"]))
  bodies.add (8, rng.randomEntry(["[# #]", "[#<</Mark 80/Contents #>>]", "[]"]))
  bodies.add if isDamaged:
    Unreadable
  else:
    (9, "[10 0 R]")
  bodies.add (10, streamOf("/Length 5", "BT ET"))
  result = fileOf(bodies, trailer = "")

block damagedFiles:
  const Files = 2000
  var rng = initRand(17)
  for isDamaged in [true, false]:
    var pages, losing = 0
    for _ in 1 .. Files:
      let pdf = rng.randomFile(isDamaged)
      var e = editPdf(pdf)
      let count = e.pageCount
      let before = pdf.marks
      doAssert before.len == count
      losing += ord(count > 0 and e.losses(saveWhole) != {})
      pages += count
      discard pdf.keepsPages(before)
    echo pages, " pages in ", Files, " files, ", losing, " with pages lose something"
    doAssert pages > Files div 2 and (losing > Files div 4) == isDamaged

block changedAndNew:
  var e = editPdf(fileOf(Base))
  let added = e.add(toPdf("reached"))
  let lost = e.add(toPdf("not reached"))
  let dict = initPdfDict(@[("Length", toPdf(lost)), ("Of", toPdf(added))])
  let data = e.add(toPdf(dict, "new data"))
  e.put(Eight, toPdf(initPdfDict(@[("A", toPdf(added)), ("B", toPdf(data))])))
  e.put(Four, toPdf())
  let saved = e.save
  doAssert "(reached)" in saved and "new data" in saved
  doAssert "not reached" notin saved, "an object for /Length alone was written"
  doAssert "First" notin saved and "/Contents null" in saved
  doAssert e.compared(saved).len == 9
  readOutside(saved, @["Second"])
  # It can be changed further, and a changed object of the file still has its number.
  e.put(Eight, toPdf(initPdfDict(@[("Title", toPdf("Later"))])))
  doAssert "(Later)" in e.save

block lengthObjects:
  # The old file has the length of a stream in an object of its own.
  let data = "BT /F 24 Tf 20 20 Td (First) Tj ET"
  let bodies = Base.with((4, streamOf("/Length 9 0 R", data)), (9, $data.len))
  savedWell(fileOf(bodies))

block cannotBeWritten:
  let nested = toPdf(@[toPdf(PdfDict(), "inner")])
  for bad in [toPdf(Inf), nested, toPdf(initPdfDict(@[("A", toPdf(NaN))]), "data")]:
    var e = editPdf(fileOf(Base))
    e.put(Eight, bad)
    e.failsAtOnce(PdfValueError)

block protected:
  var e = editPdf(fileOf(Base))
  e.reader.protection = some(Protection())
  e.failsAtOnce(PdfUnsupportedError)
  try:
    discard e.save
  except PdfUnsupportedError as error:
    doAssert "protect" in error.feature, error.feature

block versions:
  for (header, catalog, expected) in [
    ("1.4", "", "1.7"),
    ("1.7", "/Version/1.5", "1.7"),
    ("2.0", "", "2.0"),
    ("1.4", "/Version/2.0", "2.0"),
    ("1.4", "/Version 9 0 R", "2.0"),
    ("1.4", "/Version(2.0)", "1.7"),
    ("1.4", "/Version/9", "1.7"),
  ]:
    let bodies =
      Base.with((1, "<</Type/Catalog/Pages 2 0 R" & catalog & ">>"), (9, "/2.0"))
    var e = editPdf(fileOf(bodies, version = header))
    doAssert e.save.startsWith("%PDF-" & expected & "\n"), header & " " & catalog

proc idOf(pdf: string): seq[string] =
  openPdf(pdf).trailer["ID"].arrayVal.mapIt(it.strVal)

block identity:
  proc saved(trailer: string, title = "Old", more: varargs[Body]): seq[string] =
    var texts: seq[string] = @[]
    for again in 1 .. 2:
      var e =
        editPdf(fileOf(Base.with((8, "<</Title(" & title & ")>>")).with(more), trailer))
      texts.add e.save
    doAssert texts[0] == texts[1], "the same input gave other bytes"
    result = texts[0].idOf

  let first = saved(Info & "/ID[(one)(two)]")
  doAssert first[0] == "one" and first[1].len == 16
  # The second half depends on the old halves and on the content.
  doAssert saved(Info & "/ID[(one)(three)]")[1] != first[1]
  doAssert saved(Info & "/ID[(another)(two)]")[1] != first[1]
  doAssert saved(Info & "/ID[(one)(two)]", "New")[1] != first[1]
  doAssert saved("/Info<</A 1>>/ID[(one)(two)]")[1] !=
    saved("/Info<</A 2>>/ID[(one)(two)]")[1]
  doAssert saved(Info & "/ID 9 0 R", more = (9, "[(one)(two)]")) == first
  doAssert saved(Info & "/ID[(one)]")[0] == "one"
  doAssert saved(Info & "/ID[(one) 2 (three)]")[0] == "one"
  # Without one, or without a usable one: object 9 is a circle.
  for id in ["", "/ID[]", "/ID(one)", "/ID[1 2]", "/ID 40 0 R", "/ID 9 0 R"]:
    let made = saved(Info & id, more = (9, "9 0 R"))
    doAssert made.len == 2 and made[0].len == 16 and made[0] == made[1], id

block chunks:
  # Small objects are gathered, and a large one goes by itself.
  const Kilo = 1024
  var bodies = Base
  var all = "["
  for num in 9 .. 308:
    all.add $num & " 0 R "
    let size =
      if num == 200:
        300 * Kilo
      else:
        Kilo
    bodies.add (num, streamOf("/Length " & $size, 'x'.repeat(size)))
  bodies = bodies.with((8, "<</All " & all & "]>>"))
  var e = editPdf(fileOf(bodies))
  var sizes: seq[int] = @[]
  for part in e.wholeFile:
    sizes.add part.len
  doAssert sizes.len in 6 .. 8, $sizes
  doAssert sizes.countIt(it > 300 * Kilo) == 1, $sizes
  for size in sizes:
    doAssert size < 66 * Kilo or size in 300 * Kilo .. 301 * Kilo, $sizes
  doAssert sizes[0] >= 64 * Kilo, $sizes
  savedWell(fileOf(bodies), count = 308)

block manyObjects:
  # Reports the time, and that of qpdf for the same file. Neither has a limit. The time that
  # counts is that of a release build.
  const Count = when defined(release): 200_000 else: 20_000
  var bodies = @[(1, "<</Type/Catalog/Pages 2 0 R/First 3 0 R>>")]
  bodies.add (2, "<</Type/Pages/Kids[]/Count 0>>")
  for num in 3 .. Count:
    bodies.add (num, "<</Next " & $(num mod Count + 1) & " 0 R/Box[0 0 612 792]>>")
  let pdf = fileOf(bodies, trailer = "")
  var start = epochTime()
  var e = editPdf(pdf)
  let saved = e.save
  echo Count, " objects saved in ", formatFloat(epochTime() - start, ffDecimal, 2), " s"
  let r = openPdf(saved)
  doAssert r.refs.len == Count and r.notes.len == 0, $r.notes
  if findExe("qpdf").len > 0:
    let folder = createTempDir("whole", "")
    defer:
      removeDir(folder)
    writeFile(folder / "in.pdf", pdf)
    start = epochTime()
    discard output("qpdf", folder / "in.pdf", folder / "out.pdf")
    echo "qpdf took ", formatFloat(epochTime() - start, ffDecimal, 2), " s"
