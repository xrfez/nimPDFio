## Files with packed objects whose table is sound, but not where the file says.
##
## Before the search for the table, `openPdf` refused every file here that now opens, as
## "cross-reference stream", and `kinds` failed at its first file.
##
## Each check was removed alone, and the block named failed.
##   read/soundtable.nim: a place outside the file, a /Root that is no reference, not in use
##   or of another generation, a table without an entry for the file, the number and the
##   generation of the object found, more than half, only half, each of the three errors,
##   that the table was read, `isSound`: `tablesThatAreNotSound`; entries against the objects
##   in the file: `entriesIntoAStream`; a table that another names, the blanks before it:
##   `tablesThatAreNamed`; one that names itself: `circles`; the count of tries: `manyTables`;
##   the sum of entries, the share of bytes: `limitsOfAllTables`.
##   repair.nim: a search only where objects can be packed: `classicFiles`; the older tables
##   left out of the check of the lock, the objects sorted for it: `kinds`; that check:
##   `locksThatTheTrailerDoesNotName`; `correct` without the search: `aTableThatCanBeRead`.
##   reader.nim: the note: `kinds`.

import std/[assertions, sequtils, strutils]
import nimPDFio
import nimPDFio/[limits, objects, reader, xref]
import nimPDFio/edit/[edit, whole]
import ./cryptsamples

type
  Row = array[3, int] ## The kind, the place and the detail of one object.

  Built = object ## A file on its way, with the rows that its next table gets.
    data: string
    rows: seq[(int, Row)]

  Damage = enum
    wrong
    missing
    zero

const
  Catalog = "<</Type/Catalog/Pages 2 0 R>>"
  Tree = "<</Type/Pages/Kids[3 0 R 5 0 R]/Count 2>>"
  Font = "<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"
  Root = "/Root 1 0 R"
  Table = 13 ## The number of the stream that is the first table.
  Pages = @["one", "two"]
  Found = PdfNote(what: nkTableFound)

func start(): Built =
  # Longer than the blanks and comments that may stand before a table: `startxref 0` leads
  # to none.
  Built(data: "%PDF-1.5\n%\xE2\xE3\xCF\xD3 of a test\n")

func stream(data: string, dict = ""): string =
  "<<" & dict & "/Length " & $data.len & ">>\nstream\n" & data & "\nendstream"

func page(content: int): string =
  "<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]/Resources<</Font<</F1 4 0 R>>>>" &
    "/Contents " & $content & " 0 R>>"

func text(word: string): string =
  stream("BT /F1 12 Tf 20 100 Td (" & word & ") Tj ET")

func add(b: var Built, num: int, body: string) =
  b.rows.add (num, [1, b.data.len, 0])
  b.data.add $num & " 0 obj\n" & body & "\nendobj\n"

func pack(b: var Built, num: int, items: openArray[(int, string)]) =
  ## Adds an object stream with these objects.
  var pairs, bodies = ""
  for i, (item, body) in items:
    pairs.add $item & " " & $bodies.len & " "
    bodies.add body & "\n"
    b.rows.add (item, [2, num, i])
  let dict = "/Type/ObjStm/N " & $items.len & "/First " & $pairs.len
  b.add(num, stream(pairs & bodies, dict))

func tableStream(rows: openArray[(int, Row)], dict: string): string =
  ## A table that is a stream, of these rows in this order.
  var data, index = ""
  for (num, row) in rows:
    index.add $num & " 1 "
    data.add char(row[0])
    for shift in [24, 16, 8, 0]:
      data.add char(row[1] shr shift and 0xFF)
    data.add char(row[2])
  stream(data, "/Type/XRef/Size 99/W[1 4 1]/Index[" & index & "]" & dict)

func addTable(b: var Built, num: int, dict: string): int {.discardable.} =
  ## Adds a stream table of the rows so far, its own included, and returns its place.
  result = b.data.len
  b.rows.add (num, [1, result, 0])
  let body = tableStream(b.rows, dict)
  b.add(num, body)
  b.rows = @[]

func addClassic(b: var Built, dict: string): int {.discardable.} =
  ## Adds a classic table of the rows of objects that lie in the file.
  result = b.data.len
  b.data.add "xref\n"
  for (num, row) in b.rows:
    if row[0] == 1:
      b.data.add $num & " 1\n" & align($row[1], 10, '0') & " 00000 n \n"
  b.data.add "trailer\n<</Size 99" & dict & ">>\n"
  b.rows = @[]

func ended(b: Built, table: int): string =
  b.data & "startxref\n" & $table & "\n%%EOF\n"

func objects(): Built =
  ## Two pages. All but their contents lie in object streams.
  result = start()
  result.pack(11, {1: Catalog, 2: Tree})
  result.pack(12, {3: page(8), 4: Font, 5: page(9)})
  result.add(8, text("one"))
  result.add(9, text("two"))

func plain(dict = Root): string =
  var b = objects()
  let table = b.addTable(Table, dict)
  b.ended(table)

func hybrid(classicEntries = "", streamEntries = ""): string =
  ## The stream has the packed objects, and is of use only with the classic table.
  var b = objects()
  let own = b.rows
  b.rows.keepItIf(it[1][0] == 2)
  let table = b.addTable(Table, streamEntries)
  b.rows = own
  let classic = b.addClassic(Root & "/XRefStm " & $table & classicEntries)
  b.ended(classic)

func linearized(blanks = 0): string =
  ## The first table stands at the start and names the main one at the end, or a place this
  ## many blanks before it. It has the first page, the main one the rest.
  const FirstPage = [3, 4, 5, 8, 12, Table]
  result = ""
  var rows: seq[(int, Row)] = @[]
  var main = 0
  # The first round finds the places, which take the same room whatever they are.
  for round in 0 .. 1:
    var b = start()
    let first = b.data.len
    if round == 0:
      rows = FirstPage.mapIt((it, [1, 0, 0]))
    let prev = "/Prev " & align($(main - blanks), 10, '0')
    b.data.add $Table & " 0 obj\n" & tableStream(rows, Root & prev) & "\nendobj\n"
    b.data.add "startxref\n0\n%%EOF\n"
    b.pack(11, {1: Catalog, 2: Tree})
    b.pack(12, {3: page(8), 4: Font, 5: page(9)})
    b.add(8, text("one"))
    b.add(9, text("two"))
    rows = b.rows.filterIt(it[0] in FirstPage) & @[(Table, [1, first, 0])]
    b.rows.keepItIf(it[0] notin FirstPage)
    b.data.add spaces(blanks)
    # It has the catalog, so it is a sound table by itself.
    main = b.addTable(14, Root)
    result = b.ended(first)

func updated(isClassic: bool): string =
  ## Page 1 gets another content.
  var b = objects()
  let old = b.addTable(Table, Root)
  b.data = b.ended(old)
  b.add(8, text("new"))
  let dict = Root & "/Prev " & $old
  let table =
    if isClassic:
      b.addClassic(dict)
    else:
      b.addTable(15, dict)
  b.ended(table)

func protected(isLinearized = false, entries = "/Encrypt 7 0 R"): string =
  ## A title that qpdf encrypted. The lock stands first, and has a high number.
  let known = sample("rc128empty")
  let id = "/ID[<" & FileId.toHex & ">]"
  var b = start()
  b.add(7, known.encrypt)
  b.add(2, "<</Title<" & known.title.toHex & ">>>")
  b.add(1, Catalog)
  b.add(3, "[1]")
  if isLinearized:
    # The older table has a /Root, but does not repeat the lock.
    let last = b.rows.pop
    let main = b.data.len + 1000
    let first = b.addTable(Table, Root & id & entries & "/Prev " & $main)
    b.data.add spaces(main - b.data.len)
    b.rows = @[last]
    b.addTable(14, Root)
    result = b.ended(first)
  else:
    let table = b.addTable(Table, Root & id & entries)
    result = b.ended(table)

func lost(pdf: string, damage = wrong): string =
  ## The file with no `startxref` that leads to its table.
  let at = pdf.rfind("startxref\n")
  case damage
  of wrong:
    pdf[0 ..< at] & "startxref\n77\n%%EOF\n"
  of zero:
    pdf[0 ..< at] & "startxref\n0\n%%EOF\n"
  of missing:
    # Not the older one of an update either: with that, the file opens as it was before.
    # In as many bytes, so that all places stay.
    pdf[0 ..< at].replace("startxref", "%startref") & "%%EOF\n"

proc words(r: var PdfReader): seq[string] =
  for page in r.pageTexts:
    result.add page.text.strip

template opens(pdf: string, expected: seq[string], noted = @[Found]) =
  block:
    var r = openPdf(pdf)
    let found = r.words
    doAssert found == expected, $found
    doAssert r.notes == noted, $r.notes

template refused(pdf, name: string, limits = PdfLimits()) =
  block:
    var feature = "nothing"
    try:
      discard openPdf(pdf, limits)
    except PdfUnsupportedError as error:
      feature = error.feature
    doAssert feature == name, feature

func unsound(count: int, dict = Root): string =
  ## Tables that can be read, but have nothing in use.
  result = ""
  for i in 0 ..< count:
    result.add "20 0 obj\n" & tableStream([(0, [0, 0, 0])], dict) & "\nendobj\n"

func behind(pdf, more: string): string =
  ## The file with `more` behind its table, and no `startxref`.
  pdf[0 ..< pdf.rfind("startxref\n")] & more

block kinds:
  for damage in Damage:
    opens(lost(plain(), damage), Pages)
    opens(lost(hybrid(), damage), Pages)
    opens(lost(linearized(), damage), Pages)
    for isClassic in [false, true]:
      opens(lost(updated(isClassic), damage), @["new", "two"])
    for isLinearized in [false, true]:
      var r = openPdf(lost(protected(isLinearized), damage))
      doAssert r.load(PdfRef(num: 2)).dictVal["Title"] == toPdf(Title)
      doAssert r.load(PdfRef(num: 3)) == toPdf(@[toPdf(1)])
      doAssert r.notes == @[Found], $r.notes
  # The sound files need no search.
  for pdf in [plain(), hybrid(), linearized()]:
    opens(pdf, Pages, @[])

block cutBehindTheTable:
  opens(plain().behind(""), Pages)
  # An update without its table does not count, however long it is.
  let update =
    "8 0 obj\n" & text("new") & "\nendobj\n14 0 obj\n" & text("x".repeat(5000))
  opens(plain().behind("startxref\n77\n%%EOF\n" & update), Pages)

block whatTheFileEndTells:
  let pdf = lost(updated(isClassic = false))
  var r = openPdf(pdf)
  let known = r.fileEnd
  doAssert known.rebuilt
  doAssert known.kind == ptStream
  doAssert known.tablePosition == pdf.find("15 0 obj")
  doAssert known.trailer["Root"] == toPdf(PdfRef(num: 1))
  doAssert known.places.mapIt(int(it.id.num)) == @[1, 2, 3, 4, 5, 8, 9, 11, 12, 13, 15]
  # Written anew, the file has a table at its place.
  var e = editPdf(openPdf(pdf))
  var copy = ""
  for part in e.wholeFile:
    copy.add part
  opens(copy, @["new", "two"], @[])

block tablesThatAreNotSound:
  # Six objects lie in the file: 6, 8, 9, 11, 12 and the table itself.
  func shifted(nums: openArray[int]): string =
    var b = objects()
    b.add(6, "(more)")
    for (num, row) in b.rows.mitems:
      if num in nums:
        inc row[1]
    b.addTable(Table, Root)
    b.data

  opens(shifted([]), Pages)
  discard openPdf(shifted([6, 9]))
  refused(shifted([6, 8, 9]), "cross-reference stream")
  refused(shifted([6, 8, 9, 12]), "cross-reference stream")
  # Entries that lead to each other's objects.
  var swapped = objects()
  swapped.add(6, "(more)")
  for (i, k) in [(2, 6), (7, 8)]:
    swap(swapped.rows[i][1], swapped.rows[k][1])
  swapped.addTable(Table, Root)
  refused(swapped.data, "cross-reference stream")
  # An entry with a wrong generation does not lead to its object either.
  refused(
    lost(plain()).multiReplace(
      ("8 0 obj", "8 1 obj"), ("9 0 obj", "9 1 obj"), ("12 0 obj", "12 1 obj")
    ),
    "cross-reference stream",
  )
  for root in ["", "/Root 7 0 R", "/Root 1 1 R", "/Root<</Type/Catalog>>"]:
    refused(lost(plain(root)), "cross-reference stream")
  var freed = objects()
  freed.rows[0][1] = [0, 0, 0]
  freed.addTable(Table, Root)
  refused(freed.data, "cross-reference stream")
  # With an older table that is not there, or a filter that no table may have.
  for place in ["20", "9999", "-5", $high(int64), "(a)"]:
    refused(lost(plain(Root & "/Prev " & place)), "cross-reference stream")
  refused(lost(plain(Root & "/Filter/LZWDecode")), "cross-reference stream")
  # Nothing but packed objects, so no entry shows that the table belongs to this file.
  let packedOnly = objects().rows.filterIt(it[1][0] == 2)
  refused(
    objects().data & "20 0 obj\n" & tableStream(packedOnly, Root) & "\nendobj\n",
    "cross-reference stream",
  )
  # No table at all, and a trailer alone.
  refused(objects().data, "object stream")
  refused(objects().data & "trailer\n<<" & Root & ">>\n", "object stream")

block classicFiles:
  # Their objects are all found by the scan, which mends more than their table tells.
  var b = start()
  b.add(1, "<</Type/Catalog>>")
  b.add(2, "(two)")
  b.addClassic(Root)
  var r = openPdf(b.data)
  doAssert r.notes == @[PdfNote(what: nkRebuiltUnreadable)], $r.notes
  doAssert r.fileEnd.tablePosition == -1

block entriesIntoAStream:
  # Ten entries lead to headers in the data of a stream, where the scan finds no object.
  # The file has three, so the table speaks for something else.
  var b = start()
  b.add(1, Catalog)
  var data = ""
  let inside = b.data.len + "2 0 obj\n<</Length 999>>\nstream\n".len
  for num in 30 .. 39:
    b.rows.add (num, [1, inside + data.len, 0])
    data.add $num & " 0 obj\n"
  data.add spaces(999 - data.len)
  b.data.add "2 0 obj\n" & stream(data) & "\nendobj\n"
  b.addTable(Table, Root)
  refused(b.data, "cross-reference stream")

block tablesThatAreNamed:
  # The newest table of an update has no usable /W. The older one, which it names, would
  # show the state before the update.
  for isClassic in [false, true]:
    let pdf = lost(updated(isClassic))
    let place = pdf.rfind(if isClassic: "00000 n" else: "/W[1")
    var broken = pdf
    broken[place + 1] = '?'
    refused(broken, "cross-reference stream")
  # The stream of a hybrid file, whose classic table cannot be read.
  let mixed = lost(hybrid(streamEntries = Root))
  refused(mixed.replace("trailer\n", "0 1\ntrailer\n"), "cross-reference stream")
  # The first table of a linearized file leads to blanks before the main one, which is
  # sound by itself, stands last and does not have the first page.
  for blanks in [1, 16]:
    opens(lost(linearized(blanks)), Pages)

block circles:
  func circle(names: array[2, int]): string =
    ## Two tables, each with a /Prev that leads to the table of this index.
    var places = [0, 0]
    result = ""
    for round in 0 .. 1:
      var b = objects()
      let rows = b.rows
      for i in 0 .. 1:
        b.rows = rows
        let prev = "/Prev " & align($places[names[i]], 6, '0')
        places[i] = b.addTable(Table + i, Root & prev)
      result = b.data

  # No table is the newest.
  refused(circle([1, 0]), "cross-reference stream")
  # One that names itself is named by no other.
  opens(circle([0, 1]), Pages, @[PdfNote(what: nkPrevLoop), Found])

block manyTables:
  # Only 64 are tried.
  opens(plain().behind(unsound(63)), Pages)
  refused(plain().behind(unsound(64)), "cross-reference stream")
  # Those that others name are none of them.
  var b = objects()
  var last = b.addTable(Table, Root)
  for i in 1 .. 70:
    b.add(8, text($i))
    last = b.addTable(Table, Root & "/Prev " & $last)
  opens(b.data, @["70", "two"])

block limitsOfAllTables:
  # The entries of the tables that were tried count together against `maxObjects`.
  func free(count: int): string =
    let rows = (0 ..< count).toSeq.mapIt((it, [0, 0, 0]))
    "20 0 obj\n" & tableStream(rows, Root) & "\nendobj\n"

  let limits = PdfLimits(maxObjects: 30)
  discard openPdf(plain().behind(free(30)), limits)
  refused(plain().behind(free(31)), "cross-reference stream", limits)
  # An eighth of `maxDecodedStreamBytes` is left for each table after the first. The
  # sound one has ten rows of six bytes.
  let sound = plain().behind("")
  discard openPdf(sound, PdfLimits(maxDecodedStreamBytes: 60))
  let two = plain().behind(unsound(1))
  discard openPdf(two, PdfLimits(maxDecodedStreamBytes: 480))
  refused(two, "cross-reference stream", PdfLimits(maxDecodedStreamBytes: 479))

block tablesThatDoNotCount:
  # Each would be a sound table, with another /Root, if it stood in the file itself.
  let whole = plain().behind("")
  let eight = align($whole.find("8 0 obj"), 10, '0')
  let classic = "xref 8 1 " & eight & " 00000 n trailer <</Root 8 0 R>>"
  let packed =
    "20 0 obj\n" & tableStream([(8, [1, whole.find("8 0 obj"), 0])], "/Root 8 0 R") &
    "\nendobj\n"
  for table in [classic, packed]:
    let taken = openPdf(whole & table & "\n")
    doAssert taken.trailer["Root"] == toPdf(PdfRef(num: 8))
  for hidden in [
    "21 0 obj\n" & stream(classic) & "\nendobj\n",
    "21 0 obj\n" & stream(packed) & "\nendobj\n",
    "21 0 obj\n(" & classic & ")\nendobj\n",
    "% " & classic & "\n",
  ]:
    opens(whole & hidden, Pages)

block passwords:
  let known = sample("aes256")
  var b = start()
  b.add(7, known.encrypt)
  b.add(2, "<</Title<" & known.title.toHex & ">>>")
  b.add(1, Catalog)
  b.addTable(Table, Root & "/Encrypt 7 0 R")
  doAssertRaises PdfPasswordError:
    discard openPdf(b.data, password = "wrong")
  var r = openPdf(b.data, password = "user")
  doAssert r.load(PdfRef(num: 2)).dictVal["Title"] == toPdf(Title)

block locksThatTheTrailerDoesNotName:
  refused(lost(protected(entries = "")), "encryption")
  # A table behind it that cannot be used has another lock, or none.
  let locked = protected().behind("")
  discard openPdf(locked & unsound(1, Root & "/Encrypt 7 0 R"))
  refused(locked & unsound(1, Root & "/Encrypt 8 0 R"), "encryption")
  refused(locked & unsound(1), "encryption")

block aTableThatCanBeRead:
  # A wrong entry has `load` scan the file. The table is where the file says, so that the
  # search for one would find nothing better.
  var b = objects()
  inc b.rows[^1][1][1]
  let table = b.addTable(Table, Root)
  var r = openPdf(b.ended(table))
  doAssertRaises PdfSyntaxError:
    discard r.load(PdfRef(num: 9))
  doAssert r.notes.len == 0, $r.notes
  doAssert not r.fileEnd.rebuilt
  doAssert r.load(PdfRef(num: 8)).kind == pkStream
