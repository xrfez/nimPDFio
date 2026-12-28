## A changed file saved as a whole new one. Before `edit/whole.nim` nothing wrote a change to
## a file: a title changed through `put` could not be saved, and this file did not compile.
##
## `compared` reads every saved file object by object against the old one.
##
## Each check in whole.nim was removed alone, and the case named beside it failed:
##   Reading: a syntax error, a limit, an unsupported filter, the note (unreadable); stream
##   data left in the file (largeStreamIsLent).
##   The catalog: a changed one first, one in place of none, none left, one that stands in
##   the trailer (catalogs); the limit of references (identity).
##   The walk: each sign of a signature (signed); objects met once (titleChanged), /Length
##   of a stream (changedAndNew), null (usedAsTheyAre); a circle of links, its note,
##   links already followed (links); notes of another kind and of other objects
##   (unreadable); the second walk (correctedOnTheWay).
##   Before the first chunk: a protected file (protected), values that cannot be written
##   (cannotBeWritten), losses refused and accepted (unreadable).
##   Writing: references to nothing (usedAsTheyAre), changed streams (changedAndNew), no
##   /Info (correctedOnTheWay); each part of the version (versions) and of /ID (identity).
##   The rest of the trailer: what it reaches (trailerEntries), a hole and a signature
##   there (trailerHoles), /Encrypt null (encryptEntries), /ID repairing the table
##   (identityRepairs). An object stream's members, read together (objectStreamOnce).
##   Chunks: their size, large ones alone, each freed before the next (largeStreamIsLent),
##   the last one (manyObjects).

import
  std/[
    assertions, importutils, options, os, osproc, sequtils, sets, strutils, tables,
    tempfiles, times,
  ]
import nimPDFio/[limits, objects, reader, xref]
import nimPDFio/edit/[edit, whole]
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

func packedFile(packed, bodies: openArray[Body], filter = "", more = ""): string =
  ## A file whose table is a stream, and whose objects `packed` lie in an object stream.
  func row(kind, place, index: int): string =
    result = $char(kind)
    for value in [place, index]:
      for shift in [24, 16, 8, 0]:
        result.add char(value shr shift and 0xFF)

  let holder = 20
  var pairs, values = ""
  var rows = newSeqWith(holder + 2, row(0, 0, 0))
  for i, (num, text) in packed:
    pairs.add $num & " " & $values.len & " "
    values.add text & " "
    rows[num] = row(2, holder, i)
  let dict =
    "/Type/ObjStm/N " & $packed.len & "/First " & $pairs.len & "/Length " &
    $(pairs.len + values.len) & filter
  result = "%PDF-1.5\n"
  for (num, text) in @bodies & (holder, streamOf(dict, pairs & values)):
    rows[num] = row(1, result.len, 0)
    result.add $num & " 0 obj\n" & text & "\nendobj\n"
  let start = result.len
  rows[^1] = row(1, start, 0)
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

block objectStreamOnce:
  # Members of one stream are unpacked once, though the walk meets the other stream
  # between them and the cache cannot hold either.
  func row(kind, place, index: int): string =
    result = $char(kind)
    for value in [place, index]:
      for shift in countdown(24, 0, 8):
        result.add char(value shr shift and 0xFF)
  func objStm(members: openArray[(int, string)]): tuple[text: string, data: int] =
    var pairs, values = ""
    for (num, text) in members:
      pairs.add $num & " " & $values.len & " "
      values.add text & " "
    result.data = pairs.len + values.len
    result.text = streamOf(
      "/Type/ObjStm/N " & $members.len & "/First " & $pairs.len & "/Length " &
        $result.data,
      pairs & values,
    )
  let (a, aLen) = objStm(@[(11, "(a1)"), (12, "(a2)"), (13, "(a3)")])
  let (b, bLen) = objStm(@[(21, "(b1)"), (22, "(b2)"), (23, "(b3)")])
  let catalog =
    "<</Type/Catalog/Pages 2 0 R/All[11 0 R 21 0 R 12 0 R 22 0 R 13 0 R 23 0 R]>>"
  var pdf = "%PDF-1.5\n"
  var rows = newSeqWith(33, row(0, 0, 0))
  proc put(num: int, text: string) =
    rows[num] = row(1, pdf.len, 0)
    pdf.add $num & " 0 obj\n" & text & "\nendobj\n"

  put(1, catalog)
  put(2, "<</Type/Pages/Kids[]/Count 0>>")
  put(30, a)
  put(31, b)
  for i, num in [11, 12, 13]:
    rows[num] = row(2, 30, i)
  for i, num in [21, 22, 23]:
    rows[num] = row(2, 31, i)
  let start = pdf.len
  rows[32] = row(1, start, 0)
  let table = rows.join
  pdf.add "32 0 obj\n" &
    streamOf("/Type/XRef/W[1 4 4]/Size 33/Root 1 0 R/Length " & $table.len, table) &
    "\nendobj\nstartxref\n" & $start & "\n%%EOF\n"
  var e = editPdf(pdf, PdfLimits(maxCachedBytes: 1))
  let before = e.reader.unpackedBytes
  discard e.save
  doAssert e.reader.unpackedBytes - before == aLen + bLen,
    $(e.reader.unpackedBytes - before) & " unpacked, once would be " & $(aLen + bLen)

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
  e.put(One, toPdf(initPdfDict(@[("Lang", toPdf("en"))])))
  doAssert "/Lang(en)" in e.save
  e = editPdf(fileOf(Base))
  e.put(One, toPdf())
  e.failsAtOnce(PdfSyntaxError)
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
