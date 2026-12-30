## Where a value stands in the bytes of a file, `valuePlace`, and where each version of the
## file ends, `versionEnds`.
##
## Each check was removed alone, and the case named beside it failed:
##   an object in an object stream (objectStream); a stream (whatHasNoPlace); a null
##   (byReference); the header's position added (junkBeforeTheHeader); `lookUp` before the
##   entry is read, blanks skipped before a value (byReference, commentsAndBlanksBetween);
##   the last of two equal keys (repeatedKey); the bounds, the digits, the length and the
##   emptiness of an index (nestedAndInArrays); a reference followed (byReference); `stop`
##   in an array and in a dictionary (stops).
##   Of `versionEnds`: a table made or corrected by a scan (mendedVersions); the second table
##   of a linearized file, that it stands behind the first, that the first has no end of its
##   own, that a table is named by the `startxref` behind it, that a version starts behind
##   the one before (orderOfTheTables); the end of a stream by its /Length, `endobj`,
##   `startxref`, `%%EOF`, and an error in what stands there (whatIsNotCertain); /Prev 0
##   (prevZero); the header's position added (junkBeforeTheVersions); the line end
##   (versionsOfEachKind); `stop` (stopsInATable).

import std/[assertions, options, random, sequtils, strutils]
import nimPDFio/[limits, objects, parser, reader]
import nimPDFio/read/places
import ./cryptsamples

type Pdf = object ## A file in the making.
  text: string
  offsets: seq[tuple[num, offset: int]] ## Objects that no table lists yet.
  table: int ## The offset of the newest table, 0 before the first.
  ends: seq[int] ## Behind each `%%EOF` that ends a version.

const
  Head = "%PDF-1.5\n"
  Catalog = "<</Type/Catalog/Pages 2 0 R>>"
  Pages = "<</Type/Pages/Kids[]/Count 0>>"
  Sig = PdfRef(num: 3)

func add(pdf: var Pdf, num: int, body: string) =
  pdf.offsets.add (num, pdf.text.len)
  pdf.text.add $num & " 0 obj\n" & body & "\nendobj\n"

func line(offset: int, kind = 'n', gen = 0): string =
  align($offset, 10, '0') & " " & align($gen, 5, '0') & " " & kind & " \n"

func prevEntry(pdf: Pdf): string =
  if pdf.table > 0:
    "/Prev " & $pdf.table
  else:
    ""

func addTable(pdf: var Pdf, more = "", prev = pdf.prevEntry) =
  ## Adds a classic table of the new objects.
  pdf.table = pdf.text.len
  pdf.text.add "xref\n0 1\n" & line(0, 'f', 65535)
  for (num, offset) in pdf.offsets:
    pdf.text.add $num & " 1\n" & line(offset)
  pdf.offsets = @[]
  pdf.text.add "trailer\n<</Root 1 0 R/Size 99" & more & prev & ">>\n"

func addStreamTable(
    pdf: var Pdf, num: int, more = "", packed = "", prev = pdf.prevEntry
) =
  ## Adds a table that is the stream `num`. `packed` is rows of objects 20 and up.
  var data, index = ""
  for (num, offset) in pdf.offsets:
    index.add $num & " 1 "
    data.add '\1' & char(offset shr 8) & char(offset and 0xFF) & '\0'
  if packed.len > 0:
    index.add "20 " & $(packed.len div 4)
    data.add packed
  pdf.table = pdf.text.len
  pdf.add(
    num,
    "<</Type/XRef/W[1 2 1]/Root 1 0 R/Size 99/Index[" & index & "]" & more & prev &
      "/Length " & $data.len & ">>\nstream\n" & data & "\nendstream",
  )
  pdf.offsets = @[]

func finish(pdf: var Pdf, start = $pdf.table, lineEnd = "\n") =
  pdf.text.add "startxref\n" & start & "\n%%EOF" & lineEnd
  pdf.ends.add pdf.text.len

func twoObjects(): Pdf =
  result = Pdf(text: Head)
  result.add(1, Catalog)
  result.add(2, Pages)

func fileOf(bodies: varargs[string]): string =
  ## A file with these objects from number 3 on.
  var pdf = twoObjects()
  for i, body in bodies:
    pdf.add(3 + i, body)
  pdf.addTable()
  pdf.finish()
  result = pdf.text

proc textAt(r: var PdfReader, path: openArray[string], at = Sig): string =
  ## The bytes at the place, or a word for none.
  let place = r.valuePlace(at, path)
  result =
    if place.isSome:
      r.bytes[place.get]
    else:
      "none"

proc check(file: string, path: openArray[string], expected: string) =
  var r = openPdf(file)
  let found = r.textAt(path)
  doAssert found == expected, $path & " gave " & found

block everyKindOfValue:
  let body =
    "<</Contents<00FF>/L(a\\)(b)c)/N/Na#6de/I -12/R 1.5/T true/Z null" &
    "/A[1 2]/D<</K 1>>/ByteRange[0 1 2 3]/Last 7>>"
  for (key, expected) in {
    "Contents": "<00FF>",
    "L": "(a\\)(b)c)",
    "N": "/Na#6de",
    "I": "-12",
    "R": "1.5",
    "T": "true",
    "Z": "null",
    "A": "[1 2]",
    "D": "<</K 1>>",
    "ByteRange": "[0 1 2 3]",
    "Last": "7",
    "Absent": "none",
    "contents": "none",
  }:
    check(fileOf(body), [key], expected)
  check(fileOf(body), [], body)

block nestedAndInArrays:
  let body = "<</V<</Contents<01>/B[5 0 1 [6 <02>]<</Contents<03>>>]>>/Contents<04>>>"
  check(fileOf(body), ["V", "Contents"], "<01>")
  check(fileOf(body), ["Contents"], "<04>")
  check(fileOf(body), ["V", "B", "0"], "5")
  check(fileOf(body), ["V", "B", "2"], "1")
  check(fileOf(body), ["V", "B", "3", "1"], "<02>")
  check(fileOf(body), ["V", "B", "4", "Contents"], "<03>")
  for path in [
    @["V", "B", "5"],
    @["V", "B", "-1"],
    @["V", "B", ""],
    @["V", "B", "1_0"],
    @["V", "B", "99999999999999999999"],
    @["V", "B", "Contents"],
    @["Contents", "0"],
    @["Absent", "Contents"],
  ]:
    check(fileOf(body), path, "none")

block commentsAndBlanksBetween:
  let body =
    "%<00>\r<<%/Contents<01>\n/A\0\f(%)\t/Contents\r\n%<02>\r %>>\n <0 3\r\n>%<04>\n>>"
  check(fileOf(body), ["Contents"], "<0 3\r\n>")

block repeatedKey:
  let file = fileOf("<</Contents<01>/A 1/Contents<02>/B 2>>")
  check(file, ["Contents"], "<02>")
  var r = openPdf(file)
  doAssert r.load(Sig).dictVal["Contents"] == toPdf("\2")

block escapedKey:
  check(fileOf("<</#43ontents<01>>>"), ["Contents"], "<01>")
  check(fileOf("<</Contents<01>/#43ontent#73<02>>>"), ["Contents"], "<02>")
  check(fileOf("<</#43ontents<01>>>"), ["#43ontents"], "none")

block angleBracketsBefore:
  # A search for `<` and `>` goes wrong at each of these.
  for before in [
    "/A(/Contents<01>)", "%/Contents<01>\n", "/A(>)", "/A(\\)<)", "/A<3C>", "/A<<>>",
    "/A<</Contents<01>>>", "/A/Contents ", "/A[/Contents<01>]",
  ]:
    check(fileOf("<<" & before & "/Contents<02>>>"), ["Contents"], "<02>")

block byReference:
  # The hole of a signature is the string, not the reference to it.
  let file = fileOf("<</V 4 0 R>>", "<</Contents 5 0 R>>", "6 0 R", "%<\n <0A>")
  check(file, ["V", "Contents"], "<0A>")
  check(file, ["V"], "<</Contents 5 0 R>>")
  # An object with a wrong generation, an absent one, one that cannot be, and a circle.
  for value in ["4 1 R", "9 0 R", "5 0 R"]:
    check(fileOf("<</V " & value & ">>", "<0A>", "5 0 R"), ["V"], "none")
  check(fileOf("<</V 0 0 R>>"), ["V"], "0 0 R") # It is a null, and so parsed.

block whatHasNoPlace:
  # Dictionaries of streams: `load` leaves out /Length, and the data has no end here.
  let stream = "<</Contents<01>/Length 1>>\nstream\nx\nendstream"
  check(fileOf(stream), ["Contents"], "none")
  check(fileOf(stream), [], "none")
  check(fileOf("null"), [], "none")
  check(fileOf(""), [], "none")
  check(fileOf("<</Contents<01>"), ["Contents"], "none")
  var r = openPdf(fileOf("1"))
  doAssert r.valuePlace(PdfRef(num: 77), []).isNone
  doAssert r.valuePlace(PdfRef(), []).isNone

block objectStream:
  # Object 20 lies in one. Object 21 there leads out of it.
  var pdf = twoObjects()
  pdf.add(3, "<</V 20 0 R/W 21 0 R>>")
  pdf.add(4, "<</Contents<01>>>")
  let packed = "20 0 21 18 <</Contents<02>>> 4 0 R"
  pdf.add(
    5,
    "<</Type/ObjStm/N 2/First 11/Length " & $packed.len & ">>\nstream\n" & packed &
      "\nendstream",
  )
  pdf.addStreamTable(6, packed = "\2\0\5\0\2\0\5\1")
  pdf.finish()
  var r = openPdf(pdf.text)
  doAssert r.load(PdfRef(num: 20)).dictVal["Contents"] == toPdf("\2")
  doAssert r.textAt(["V", "Contents"]) == "none"
  doAssert r.textAt(["V"]) == "none"
  doAssert r.textAt(["W", "Contents"]) == "<01>"

block replacedByAnUpdate:
  var pdf = twoObjects()
  pdf.add(3, "<</Contents<01>>>")
  pdf.addTable()
  pdf.finish()
  let old = pdf.text
  pdf.add(3, "<</Contents<02>>>")
  pdf.addTable()
  pdf.finish()
  check(old, ["Contents"], "<01>")
  check(pdf.text, ["Contents"], "<02>")

block junkBeforeTheHeader:
  check("junk\n" & fileOf("<</Contents<01>>>"), ["Contents"], "<01>")

block mendedFile:
  # The place is that of the object which `load` returns: the last one of its number.
  let body = "<</Contents<01>>>"
  let bare = fileOf(body)
  let noTable = bare[0 ..< bare.find("xref")]
  check(noTable & "3 0 obj\n<</Contents<02>>>\nendobj\n", ["Contents"], "<02>")
  # Here the first call finds the entry wrong and has the table corrected.
  let start = bare.find("3 0 obj")
  let wrong = bare.replace(line(start), line(start + 4))
  doAssert wrong != bare
  check(wrong, ["Contents"], "<01>")

block protectedFile:
  # The place holds what stands in the file, which only `load` decrypts. The /Contents of a
  # signature is never encrypted.
  const Info = PdfRef(num: 2)
  let id = "<" & FileId.toHex & ">"
  for sample in Samples:
    let title = "<" & sample.title.toHex & ">"
    var pdf = Pdf(text: Head)
    pdf.add(1, Catalog)
    pdf.add(2, "<</Title" & title & "/V<</ByteRange[0 1]/Contents<0102>>>>>")
    pdf.addTable("/Encrypt " & sample.encrypt & "/ID[" & id & id & "]")
    pdf.finish()
    var r = openPdf(pdf.text, password = "user")
    doAssert r.isProtected, sample.name
    let info = r.load(Info).dictVal
    doAssert info["Title"] == toPdf(Title), sample.name
    doAssert r.textAt(["Title"], Info) == title, sample.name
    doAssert info["V"].dictVal["Contents"] == toPdf("\1\2"), sample.name
    doAssert r.textAt(["V", "Contents"], Info) == "<0102>", sample.name

block longString:
  let digits = "4F".repeat(1_000_000)
  check(
    fileOf("<</A 1/Contents<" & digits & ">/B 2>>"), ["Contents"], "<" & digits & ">"
  )

proc gap(rng: var Rand): string =
  ## What may stand between two tokens, and at least separates them.
  rng.sample([" ", "\n", "\r\n", "\t \0", " %<</Contents<00>\n", "\r%>>)]\r", "\f"])

proc randomValue(rng: var Rand, depth: int): string =
  const Plain = [
    "null", "true", "-7", "3.25", "12", "/Contents", "/N#61me", "(a(b)\\)<c>)", "()",
    "(\r\n\\101)", "<>", "<4 1\n4>", "<00FF>", "4 0 R", "5 0  R", "0 0 R",
  ]
  let pick = rng.rand(if depth < 4: 9 else: 6)
  case pick
  of 7:
    result = "["
    for i in 0 ..< rng.rand(4):
      result.add rng.gap & rng.randomValue(depth + 1)
    result.add rng.gap & "]"
  of 8, 9:
    result = "<<"
    for i in 0 ..< rng.rand(6):
      let key = rng.sample(["/A", "/B", "/#41", "/Contents", "/Con#74ents", "/V"])
      result.add rng.gap & key & rng.gap & rng.randomValue(depth + 1)
    result.add rng.gap & ">>"
  else:
    result = rng.sample(Plain)

proc agrees(r: var PdfReader, path: seq[string], value: PdfObject): int =
  ## Checks the place of `value`, which `path` leads to, and of all parts of it against what
  ## `load` gave. Returns how many places there were.
  const MaxSteps = 6 # Damage can make an object a part of itself.
  let place = r.valuePlace(Sig, path)
  if place.isNone:
    doAssert value.kind == pkNull, $path & " has no place"
    result = 0
  else:
    result = 1
    var pos = place.get.a
    let there = parseObject(r.bytes.toOpenArrayByte(0, place.get.b), pos)
    doAssert there == value, $path & " leads to another value"
    doAssert pos == place.get.b + 1 and r.bytes[place.get.a] notin Whitespace + {'%'}
    if path.len < MaxSteps:
      if value.kind == pkArray:
        for i, part in value.arrayVal:
          result += r.agrees(path & $i, r.lookUp(part).value)
      elif value.kind == pkDict:
        for key, part in value.dictVal:
          result += r.agrees(path & key, r.lookUp(part).value)

block randomDictionaries:
  var rng = initRand(2026)
  var places = 0
  for round in 1 .. 2000:
    var body = "<<"
    for i in 0 .. rng.rand(8):
      body.add "/K" & $rng.rand(5) & rng.gap & rng.randomValue(1) & rng.gap
    body.add ">>"
    var r = openPdf(fileOf(rng.gap & body, "(four)", "[<05> 4 0 R]"))
    places += r.agrees(@[], r.load(Sig))
  doAssert places > 15_000, $places

func addHybrid(pdf: var Pdf, num: int) =
  ## Adds a classic table and the stream `num` that it names beside /Prev.
  let prev = pdf.prevEntry
  let objects = pdf.offsets
  pdf.addStreamTable(num, prev = "")
  let stream = "/XRefStm " & $pdf.table
  pdf.offsets = objects
  pdf.addTable(stream, prev)

type TableKind = enum
  Classic
  Stream
  Hybrid

func addVersion(pdf: var Pdf, kind: TableKind, lineEnd = "\n") =
  ## Writes object 3 anew, and a table of this kind.
  let num = 10 + pdf.ends.len
  pdf.add(3, "<</Contents<0" & $pdf.ends.len & ">>>")
  case kind
  of Classic:
    pdf.addTable()
  of Stream:
    pdf.addStreamTable(num)
  of Hybrid:
    pdf.addHybrid(num)
  pdf.finish(lineEnd = lineEnd)

func versions(kinds: varargs[TableKind]): Pdf =
  result = twoObjects()
  for kind in kinds:
    result.addVersion(kind)

proc checkEnds(file: string, expected: seq[int]) =
  let found = openPdf(file).versionEnds
  doAssert found == expected, $found & " instead of " & $expected

proc checkEnds(pdf: Pdf) =
  checkEnds(pdf.text, pdf.ends)

block versionsOfEachKind:
  for kind in TableKind:
    checkEnds(versions(kind))
    checkEnds(versions(kind, kind))
    checkEnds(versions(kind, kind, kind, kind, kind))
  let mixed = versions(Classic, Stream, Hybrid, Stream, Classic)
  doAssert mixed.ends.len == 5
  checkEnds(mixed)
  # Each end is the end of the file as it was then.
  for i, stop in mixed.ends:
    checkEnds(mixed.text[0 ..< stop], mixed.ends[0 .. i])

block bytesBehindTheLastEnd:
  let pdf = versions(Classic, Stream)
  for junk in [" ", "\n", "\0\0", "%%EOF\n", "9 0 obj\n(late)\nendobj\n"]:
    checkEnds(pdf.text & junk, pdf.ends)
  # A `startxref` that leads back to the older version hides the newer one.
  let back = pdf.text.find("xref\n0 1")
  checkEnds(pdf.text & "startxref\n" & $back & "\n%%EOF\n", pdf.ends[0 .. 0])

block lineEnds:
  for lineEnd in ["", "\r", "\r\n", "\n"]:
    for kind in TableKind:
      var pdf = twoObjects()
      pdf.addVersion(Classic, lineEnd)
      checkEnds(pdf)
      pdf.addVersion(kind, lineEnd)
      checkEnds(pdf)
  # One line end only.
  let pdf = versions(Classic)
  checkEnds(pdf.text & "\n", pdf.ends)

block endMarksElsewhere:
  # In a stream, a string, a comment before `startxref`, and in the data of a table.
  const Mark = "\nendstream\nendobj\nstartxref\n9\n%%EOF\n"
  var pdf = twoObjects()
  pdf.add(4, "<</Length " & $Mark.len & ">>\nstream\n" & Mark & "\nendstream")
  pdf.add(5, "(" & Mark & ")")
  pdf.addTable()
  pdf.text.add "%startxref 9 %%EOF\n"
  pdf.finish()
  pdf.addStreamTable(6, packed = Mark & " ".repeat(4 - Mark.len mod 4))
  pdf.finish()
  checkEnds(pdf)

block prevZero:
  var pdf = twoObjects()
  pdf.addTable("/Prev 0")
  pdf.finish()
  checkEnds(pdf)

const
  First = "@@@@1" ## Stands for the place of the first of two tables.
  Second = "@@@@2"
  None = "0"

func twoTables(firstMore, secondMore, firstNames, secondNames, last: string): string =
  ## Two tables with these trailer entries, and what the `startxref` behind each says. An
  ## empty `firstNames` leaves out the first one.
  ## The file ends with one that says `last`, unless that stands there already.
  var pdf = twoObjects()
  pdf.addTable(firstMore)
  let first = pdf.table
  if firstNames.len > 0:
    pdf.finish(firstNames)
  pdf.addTable(secondMore, prev = "")
  pdf.finish(secondNames)
  if last != secondNames:
    pdf.finish(last)
  result = pdf.text.multiReplace(
    {First: align($first, First.len, '0'), Second: align($pdf.table, Second.len, '0')}
  )

block orderOfTheTables:
  func ends(text: string): seq[int] =
    ## Behind each line `%%EOF`.
    result = @[]
    var at = text.find("%%EOF\n")
    while at >= 0:
      result.add at + 6
      at = text.find("%%EOF\n", at + 6)

  let usual = twoTables("", "/Prev " & First, First, Second, Second)
  checkEnds(usual, usual.ends)
  let linearized = twoTables("/Prev " & Second, "", None, First, First)
  checkEnds(linearized, linearized.ends[1 .. 1])
  # qpdf 11 writes none behind a first table that is a stream.
  let untold = twoTables("/Prev " & Second, "", "", First, First)
  checkEnds(untold, untold.ends)
  for text in [
    # /Prev leads forward, and each table ends a version of its own, or the second names none.
    twoTables("/Prev " & Second, "", First, Second, First),
    twoTables("/Prev " & Second, "", None, None, First),
    # Linearized, but the first table has an end of its own as well.
    twoTables("/Prev " & Second, "", First, First, First),
    # In a circle: of two, the same linearized, and of one.
    twoTables("/Prev " & Second, "/Prev " & First, First, Second, Second),
    twoTables("/Prev " & Second, "/Prev " & First, None, First, First),
    twoTables("", "/Prev " & Second, First, Second, Second),
    # The newer table names none, and the older one names it.
    twoTables("", "/Prev " & First, Second, None, Second),
    # The older one names none.
    twoTables("", "/Prev " & First, None, Second, Second),
    twoTables("", "/Prev " & First, "", Second, Second),
  ]:
    doAssert openPdf(text).notes.allIt(it.what in {nkPrevLoop, nkFileEnd})
    checkEnds(text, @[])

block updatesOfALinearizedFile:
  let text = twoTables("/Prev " & Second, "", None, First, First)
  var pdf = Pdf(text: text, table: text.find("xref\n0 1"), ends: @[text.len])
  pdf.addVersion(Classic)
  checkEnds(pdf)
  pdf.addVersion(Stream)
  checkEnds(pdf)

block junkBeforeTheVersions:
  let pdf = versions(Classic, Stream)
  checkEnds("junk\n" & pdf.text, pdf.ends.mapIt(it + 5))

func changed(text: string, start: int, old, new: string): string =
  ## Replaces the first `old` from `start` on.
  let at = text.find(old, start)
  doAssert at >= 0, old
  result = text[0 ..< at] & new & text.substr(at + old.len)

block whatIsNotCertain:
  # Each part that must stand behind the table of an older version is changed in turn.
  let pdf = versions(Stream, Classic)
  let table = pdf.text.find("10 0 obj")
  for (old, new) in {
    "startxref": "startxrfe",
    "startxref": "(more) startxref",
    "startxref\n": "startxref (",
    "startxref\n" & $table: "startxref\n" & $(table + 1),
    "startxref\n" & $table: "startxref\n99999",
    "startxref\n" & $table: "startxref\n" & $table & ".0",
    "startxref\n": "startxref\n" & '0'.repeat(600), # Beyond `maxNumberBytes`.
    "%%EOF": "%_EOF",
    "%%EOF": "%\n%%EOF",
    # A stream whose end was searched for, and one without its `endobj`.
    "/Length ": "/Length 9",
    "endobj": "endjbo",
  }:
    let text = pdf.text.changed(table, old, new)
    # The newest table has moved, if the length changed.
    let moved = text.len - pdf.text.len
    let last = text.rfind("startxref\n") + "startxref\n".len
    checkEnds(text[0 ..< last] & $(pdf.table + moved) & "\n%%EOF\n", @[])

block mendedVersions:
  let pdf = versions(Classic, Classic)
  checkEnds(pdf.text.replace("startxref\n" & $pdf.table, "startxref\n7"), @[])
  # Here the table is corrected by the first `load` of the misplaced object.
  let place = pdf.text.rfind("3 0 obj")
  var r = openPdf(pdf.text.replace(line(place), line(place + 4)))
  doAssert r.versionEnds == pdf.ends
  discard r.load(Sig)
  doAssert r.fileEnd.rebuilt and r.versionEnds.len == 0

proc stopAfter(calls: int): PdfStop =
  ## Says stop at the call behind this many.
  var left = calls
  result = proc(): bool {.gcsafe, raises: [].} =
    dec left
    left < 0

block stops:
  let entries = toSeq(0 ..< 600).mapIt("/K" & $it & " 1").join
  var r = openPdf(fileOf("<<" & entries & ">>", "[" & "1 ".repeat(600) & "]"))
  for (at, path) in [(Sig, "K0"), (PdfRef(num: 4), "599")]:
    doAssert r.valuePlace(at, [path], stopAfter(2)).isSome
    doAssertRaises PdfStoppedError:
      discard r.valuePlace(at, [path], stopAfter(1))
    doAssert r.valuePlace(at, [path]).isSome

block stopsInATable:
  var pdf = twoObjects()
  for num in 3 .. 90:
    pdf.add(num, "1")
  pdf.addTable()
  pdf.finish()
  let r = openPdf(pdf.text)
  doAssert r.versionEnds(stopAfter(1)) == pdf.ends
  doAssertRaises PdfStoppedError:
    discard r.versionEnds(stopAfter(0))

block limitsOnTheWay:
  # `lookUp` raises for a chain of references that is too long.
  var r = openPdf(
    fileOf("<</V 4 0 R>>", "5 0 R", "6 0 R", "<01>"), PdfLimits(maxReferenceHops: 2)
  )
  doAssertRaises PdfLimitError:
    discard r.valuePlace(Sig, ["V"])

proc damaged(rng: var Rand, file: string): string =
  ## Changes, drops, doubles or cuts a few pieces.
  result = file
  for i in 0 .. rng.rand(3):
    let at = rng.rand(result.high)
    let stop = min(result.high, at + rng.rand(12))
    case rng.rand(5)
    of 0:
      result[at] = char(rng.rand(255))
    of 1:
      result[at] = rng.sample("<>()[]/%0123456789 \n")
    of 2:
      result.delete(at .. stop)
    of 3:
      result.insert(result[at .. stop], rng.rand(result.high))
    of 4:
      result[at] = rng.sample("0123456789")
    else:
      if rng.rand(9) == 0:
        result.setLen(at + 1)

block damagedFiles:
  # Whatever the damage, a place holds what `load` gives, a file cut at the end of a version
  # has the ends up to there, and nothing but a PdfError is raised.
  var rng = initRand(77)
  var classic = twoObjects()
  classic.add(3, "<</V 4 0 R/A[1<02>(three)]/Contents<01>/Contents<02>>>")
  var streams = classic
  classic.add(4, "<</Contents<0A0B>/ByteRange[0 1 2 3]>>")
  classic.addTable()
  classic.finish()
  classic.add(3, "<</V 4 0 R/Contents 5 0 R>>")
  classic.add(5, "<05>")
  classic.addTable()
  classic.finish()
  streams.add(4, "<</Contents<0A0B>>>")
  streams.addStreamTable(6)
  streams.finish()
  var places, ends = 0
  for round in 1 .. 5000:
    let file = rng.damaged(if round mod 2 == 0: classic.text else: streams.text)
    try:
      var r = openPdf(file)
      let stops = r.versionEnds
      for i, stop in stops:
        checkEnds(file[0 ..< stop], stops[0 .. i])
      ends += stops.len
      if not r.isProtected:
        let value = r.lookUp(toPdf(Sig)).value
        if value.kind != pkStream:
          places += r.agrees(@[], value)
    except PdfError:
      discard
  doAssert places > 10_000 and ends > 1000, $places & " " & $ends
