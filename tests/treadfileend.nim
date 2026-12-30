## What `fileEnd`, `bytes` and `streamPlace` tell of an open file. Before they existed, no
## public name said which kind of table a file ends with, and this file did not compile.
##
## Each check was removed alone, and the case named beside it failed:
##   xref.nim: `section == 0` before `ptStream` (twoUpdates, a stream behind a classic
##   table counts); the check for a table without entries (noEntryAtAll).
##   reader.nim: `rebuilt` set at opening (offsetsFromTheStart), set by a load
##   (correctedByALoad), and only when that corrected something (nothingToCorrect); no
##   places unless rebuilt (twoUpdates); the number and the generation of the object found
##   at an entry, and where it starts (correctedByALoad); objects in object streams
##   (correctedWithoutTheirTypes); what is no stream (placeOfAStream).
##   xref.nim: a chain of free objects that is a circle, which never ended, that leaves the
##   range of numbers or goes to a number in no table, and object 0 in use
##   (chainOfFreeObjects). tupdate.nim has the chain that leads to an object in use.
## againstQpdf required the last object qpdf listed to equal our highest number. The list
## qpdf 12.3.2 gives for the hybrid file, objects 1 and 2, failed that check.
## lost and shifted had no page, so qpdf 12.3.2 refused to rebuild them: "unable to find
## any pages while recovering damaged file" (againstQpdf, file 3).
## agreesWithQpdf: `shown.len == 0` refused an empty list in both modes (emptyList);
## `shown == found.places` refused a rebuilt file whose offset was wrong and whose
## highest number was unchanged (wrongPlace).

import std/[assertions, os, osproc, sequtils, strscans, strutils, tables]
import std/tempfiles
import nimPDFio/[fileend, limits, objects, reader]

type
  Pdf = object ## A file in the making.
    text: string
    base: int ## Where its offsets count from.
    table: int ## The offset of the newest table.
    offsets: Table[int, int]

  Row = tuple[num: int, kind: char, place, detail: int] ## One entry of a stream table.

const
  Head = "%PDF-1.5\n"
  One = PdfRef(num: 1)
  Two = PdfRef(num: 2)
  Four = PdfRef(num: 4)

func start(junk = "", base = junk.len): Pdf =
  Pdf(text: junk & Head, base: base)

func add(pdf: var Pdf, num: int, body: string, gen = 0) =
  pdf.offsets[num] = pdf.text.len - pdf.base
  pdf.text.add $num & " " & $gen & " obj\n" & body & "\nendobj\n"

func finish(pdf: var Pdf) =
  pdf.text.add "startxref\n" & $pdf.table & "\n%%EOF\n"

func line(offset: int, kind = 'n', gen = 0): string =
  align($offset, 10, '0') & " " & align($gen, 5, '0') & " " & kind & " \n"

func addClassic(pdf: var Pdf, nums: openArray[int], trailer: string, more = "") =
  ## Adds a classic table of these objects. `more` is a subsection as written.
  pdf.table = pdf.text.len - pdf.base
  pdf.text.add "xref\n0 1\n" & line(0, 'f', 65535)
  for num in nums:
    pdf.text.add $num & " 1\n" & line(pdf.offsets[num])
  pdf.text.add more & "trailer\n<</Root 1 0 R" & trailer & ">>\n"

func streamOf(dict, data: string): string =
  "<<" & dict & "/Length " & $data.len & ">>\nstream\n" & data & "\nendstream"

func addStream(
    pdf: var Pdf, num: int, rows: openArray[Row], more = "", kind = "/Type/XRef"
) =
  ## Adds a table that is the stream `num`.
  var data, index = ""
  for row in rows:
    index.add $row.num & " 1 "
    data.add row.kind
    data.add char(row.place shr 8)
    data.add char(row.place and 0xFF)
    data.add char(row.detail)
  pdf.table = pdf.text.len - pdf.base
  pdf.add(
    num,
    streamOf(kind & "/W[1 2 1]/Size 9/Root 1 0 R/Index[" & index & "]" & more, data),
  )

func placed(pdf: Pdf, num: int): Row =
  (num, '\1', pdf.offsets[num], 0)

func twoObjects(junk = "", base = junk.len): Pdf =
  result = start(junk, base)
  result.add(1, "<</Type/Catalog/Pages 2 0 R>>")
  result.add(2, "<</Type/Pages/Kids[]/Count 0>>")

func classicFile(): Pdf =
  result = twoObjects()
  result.addClassic([1, 2], "/Size 3")
  result.finish()

proc rightPlaces(found: PdfFileEnd, text: string, nums: openArray[int]) =
  ## Exactly these objects have a place, and it leads to the object's own number.
  doAssert found.rebuilt
  doAssert found.places.mapIt(int(it.id.num)) == @nums, $found.places
  for place in found.places:
    let header = $place.id.num & " " & $place.id.gen & " obj"
    doAssert place.holder == 0 and place.index == 0
    doAssert text.continuesWith(header, found.base + int(place.offset)), $place

proc asRead(found: PdfFileEnd, pdf: Pdf, kind: PdfTableKind, highest: int32) =
  ## The file's own tables were good enough.
  doAssert found.kind == kind, $found.kind
  doAssert found.length == pdf.text.len
  doAssert found.base == pdf.base, $found.base
  doAssert found.tablePosition == pdf.base + pdf.table, $found.tablePosition
  doAssert found.highestNum == highest, $found.highestNum
  doAssert not found.rebuilt and found.places.len == 0

block twoUpdates:
  # Each kind behind the other, and the kind of the newest one counts.
  var pdf = classicFile()
  openPdf(pdf.text).fileEnd.asRead(pdf, ptClassic, 2)
  let first = pdf.table
  pdf.add(3, "(three)")
  pdf.addStream(4, [pdf.placed(3)], "/Prev " & $first)
  pdf.finish()
  let behindClassic = openPdf(pdf.text).fileEnd
  behindClassic.asRead(pdf, ptStream, 3)
  doAssert behindClassic.trailer["Prev"] == toPdf(int64(first))
  doAssert "W" in behindClassic.trailer
  let second = pdf.table
  pdf.add(5, "(five)")
  pdf.addClassic([5], "/Size 6/Prev " & $second)
  pdf.finish()
  let behindStream = openPdf(pdf.text).fileEnd
  behindStream.asRead(pdf, ptClassic, 5)
  doAssert behindStream.trailer["Prev"] == toPdf(int64(second))

func hybridFile(): Pdf =
  result = twoObjects()
  result.add(3, "(hidden)")
  result.addStream(4, [result.placed(3)])
  let hidden = result.table
  result.addClassic([1, 2], "/Size 5/XRefStm " & $hidden, "3 1\n" & line(0, 'f'))
  result.finish()

block hybrid:
  let pdf = hybridFile()
  var r = openPdf(pdf.text)
  r.fileEnd.asRead(pdf, ptClassic, 3)
  doAssert "XRefStm" in r.fileEnd.trailer
  doAssert r.load(PdfRef(num: 3)) == toPdf("hidden")

func linearizedFile(): Pdf =
  ## The newest table stands first, and /Prev leads forward to the one at the end.
  const Digits = 4 # Room for the place of the table behind.
  result = start()
  result.add(3, "<</Linearized 1>>")
  result.add(1, "<</Type/Catalog/Pages 2 0 R>>")
  result.addClassic([1, 3], "/Size 4/Prev " & '?'.repeat(Digits))
  let newest = result.table
  result.text.add "startxref\n0\n%%EOF\n"
  result.add(2, "<</Type/Pages/Kids[]/Count 0>>")
  result.addClassic([2], "/Size 3")
  result.text =
    result.text.replace('?'.repeat(Digits), align($result.table, Digits, '0'))
  result.table = newest
  result.finish()

block linearized:
  let pdf = linearizedFile()
  let found = openPdf(pdf.text).fileEnd
  found.asRead(pdf, ptClassic, 3)
  doAssert found.tablePosition < pdf.text.find("2 0 obj")

block junkBeforeTheHeader:
  const Junk = "HTTP/1.1 200 OK\n\n"
  block offsetsFromTheHeader:
    var pdf = twoObjects(Junk)
    pdf.addClassic([1, 2], "/Size 3")
    pdf.finish()
    let r = openPdf(pdf.text)
    r.fileEnd.asRead(pdf, ptClassic, 2)
    doAssert r.fileEnd.base == Junk.len
    doAssert r.bytes.continuesWith("2 0 obj", r.fileEnd.base + pdf.offsets[2])
  block offsetsFromTheStart:
    var pdf = twoObjects(Junk, base = 0)
    pdf.addClassic([1, 2], "/Size 3")
    pdf.finish()
    let found = openPdf(pdf.text).fileEnd
    doAssert found.base == Junk.len and found.length == pdf.text.len
    found.rightPlaces(pdf.text, [1, 2])

block sizeIsNotBelieved:
  for size in ["/Size 1", "/Size 900", ""]:
    var pdf = twoObjects()
    pdf.addClassic([1, 2], size)
    pdf.finish()
    openPdf(pdf.text).fileEnd.asRead(pdf, ptClassic, 2)

block freeEntriesAtTheEnd:
  var pdf = twoObjects()
  pdf.addClassic([1, 2], "/Size 9", "7 2\n" & line(0, 'f', 1) & line(0, 'f', 1))
  pdf.finish()
  openPdf(pdf.text).fileEnd.asRead(pdf, ptClassic, 8)

block chainOfFreeObjects:
  # Object 0 leads to 7, that to 8, and that to the object named here.
  for (last, first) in [
    (0, 7'i32), (7, 0), (8, 0), (2, 0), (5, 0), (9, 0), (9_999_999_999, 0)
  ]:
    var pdf = twoObjects()
    pdf.addClassic([1, 2], "/Size 9", "7 2\n" & line(8, 'f', 1) & line(last, 'f', 1))
    pdf.finish()
    pdf.text = pdf.text.replace(line(0, 'f', 65535), line(7, 'f', 65535))
    let found = openPdf(pdf.text).fileEnd
    doAssert found.firstFree == first, $last & " gave " & $found.firstFree
  # Without free objects, and where object 0 is called one in use.
  var pdf = classicFile()
  doAssert openPdf(pdf.text).fileEnd.firstFree == 0
  pdf = twoObjects()
  pdf.addClassic([1, 2], "/Size 9", "7 1\n" & line(0, 'f', 1))
  pdf.finish()
  pdf.text = pdf.text.replace(line(0, 'f', 65535), line(7, 'n', 65535))
  doAssert openPdf(pdf.text).fileEnd.firstFree == 0

block noEntryAtAll:
  let pdf = Head & "xref\n0 0\ntrailer\n<<>>\nstartxref\n9\n%%EOF\n"
  let found = openPdf(pdf).fileEnd
  doAssert found.highestNum == 0 and not found.rebuilt

block rebuiltAtOpening:
  var bare = twoObjects()
  bare.add(6, "(six)", gen = 2)
  let noTable = bare.text & "trailer\n<</Root 1 0 R/Size 3>>\n"
  bare.addClassic([1, 2, 6], "/Size 7")
  bare.table = 5
  bare.finish()
  for text in [bare.text, noTable]:
    let found = openPdf(text).fileEnd
    found.rightPlaces(text, [1, 2, 6])
    doAssert found.places[2].id == PdfRef(num: 6, gen: 2)
    doAssert found.kind == ptClassic and found.tablePosition == -1
    doAssert found.highestNum == 6 and found.length == text.len
    doAssert found.trailer["Root"] == toPdf(One)

func misplaced(): Pdf =
  ## Object 2 has a wrong place. White space precedes object 1 at its place. Object 5 is
  ## nowhere, and its entry leads to object 2. Object 6 has another generation than its
  ## entry says. A free entry comes last.
  result = twoObjects()
  result.add(6, "(six)", gen = 1)
  dec result.offsets[1]
  let right = result.offsets[2]
  result.offsets[2] = 3
  result.offsets[5] = right
  result.addClassic([1, 2, 5, 6], "/Size 3", "8 1\n" & line(0, 'f', 1))
  result.offsets[2] = right
  result.finish()

block correctedByALoad:
  let pdf = misplaced()
  var r = openPdf(pdf.text)
  r.fileEnd.asRead(pdf, ptClassic, 8)
  doAssert r.load(Two).kind == pkDict
  let found = r.fileEnd
  found.rightPlaces(pdf.text, [1, 2])
  doAssert found.places[1].offset == pdf.offsets[2]
  # What was read of the newest table still holds.
  doAssert found.kind == ptClassic and found.tablePosition == pdf.table
  doAssert found.highestNum == 8
  for num in [5'i32, 6]:
    doAssertRaises PdfSyntaxError:
      discard r.load(PdfRef(num: num))

block nothingToCorrect:
  # The file was searched, but the search did not change the table.
  var pdf = twoObjects()
  pdf.offsets[5] = 4
  pdf.addClassic([1, 2, 5], "/Size 6")
  pdf.finish()
  var r = openPdf(pdf.text)
  doAssertRaises PdfSyntaxError:
    discard r.load(PdfRef(num: 5))
  r.fileEnd.asRead(pdf, ptClassic, 5)

func packedFile(tableType, holderType: string, wrong = false): Pdf =
  ## Object 4 lies in the object stream 3. If `wrong`, object 2 has a wrong place.
  result = twoObjects()
  result.add(3, streamOf(holderType & "/N 1/First 4", "4 0 (four)"))
  var two = result.placed(2)
  if wrong:
    two.place = 3
  result.addStream(
    5, [result.placed(1), two, result.placed(3), (4, '\2', 3, 0)], kind = tableType
  )
  result.finish()

block objectStreams:
  block tablesThatCanBeRead:
    let pdf = packedFile("/Type/XRef", "/Type/ObjStm")
    var r = openPdf(pdf.text)
    r.fileEnd.asRead(pdf, ptStream, 4)
    doAssert r.load(Four) == toPdf("four")
  block foundAtOpening:
    # The table is not where the last startxref leads. Such a file was refused.
    var pdf = packedFile("/Type/XRef", "/Type/ObjStm")
    let table = pdf.table
    pdf.table = 5
    pdf.finish()
    let r = openPdf(pdf.text)
    let found = r.fileEnd
    doAssert found.rebuilt and found.kind == ptStream
    doAssert found.tablePosition == table
    doAssert found.places ==
      @[
        PdfObjectPlace(id: One, offset: pdf.offsets[1]),
        PdfObjectPlace(id: Two, offset: pdf.offsets[2]),
        PdfObjectPlace(id: PdfRef(num: 3), offset: pdf.offsets[3]),
        PdfObjectPlace(id: Four, holder: 3),
      ]
  block notCorrected:
    let pdf = packedFile("/Type/XRef", "/Type/ObjStm", wrong = true)
    var r = openPdf(pdf.text)
    doAssertRaises PdfSyntaxError:
      discard r.load(Two)
    r.fileEnd.asRead(pdf, ptStream, 4)
  block correctedWithoutTheirTypes:
    # The scan does not know the streams for what they are, and corrects the table.
    let pdf = packedFile("", "", wrong = true)
    var r = openPdf(pdf.text)
    discard r.load(Two)
    let found = r.fileEnd
    doAssert found.rebuilt and found.kind == ptStream
    doAssert found.places ==
      @[
        PdfObjectPlace(id: One, offset: pdf.offsets[1]),
        PdfObjectPlace(id: Two, offset: pdf.offsets[2]),
        PdfObjectPlace(id: PdfRef(num: 3), offset: pdf.offsets[3]),
        PdfObjectPlace(id: Four, holder: 3, index: 0),
      ], $found.places
    doAssert r.load(Four) == toPdf("four")

block indexInTheObjectStream:
  var pdf = twoObjects()
  pdf.add(3, streamOf("/N 2/First 8", "6 0 4 2 1 (four)"))
  var two = pdf.placed(2)
  two.place = 3
  pdf.addStream(
    5, [pdf.placed(1), two, pdf.placed(3), (4, '\2', 3, 1), (6, '\2', 3, 0)], kind = ""
  )
  pdf.finish()
  var r = openPdf(pdf.text)
  discard r.load(Two)
  let place = r.fileEnd.places[3]
  doAssert place == PdfObjectPlace(id: Four, holder: 3, index: 1), $place

block fileIsNotCopied:
  var text = classicFile().text
  let given = text
  let address = addr text[0]
  let r = openPdf(move(text))
  doAssert r.bytes == given
  doAssert addr(r.bytes[0]) == address

proc sameData(r: var PdfReader, at: PdfRef, data: string) =
  let place = r.streamPlace(at)
  doAssert place.len == data.len, $place
  doAssert r.bytes[place] == data
  doAssert r.load(at).streamData == data

block placeOfAStream:
  const Junk = "junk\n"
  for junk in ["", Junk]:
    var pdf = twoObjects(junk)
    pdf.add(3, streamOf("", "some data"))
    pdf.add(4, "<</Length 2>>\nstream\nwrong length\nendstream")
    pdf.add(5, streamOf("", ""))
    pdf.add(6, "3 0 R")
    pdf.addClassic([1, 2, 3, 4, 5, 6], "/Size 8", "7 1\n" & line(0, 'f', 1))
    pdf.finish()
    var r = openPdf(pdf.text)
    r.sameData(PdfRef(num: 3), "some data")
    doAssert r.notes.len == 0
    r.sameData(Four, "wrong length")
    doAssert r.notes == @[PdfNote(what: nkLengthWrong, num: 4)], $r.notes
    r.sameData(PdfRef(num: 5), "")
    # No stream, a reference to one, a free object, an absent one, another generation.
    for at in [
      One, PdfRef(num: 6), PdfRef(num: 7), PdfRef(num: 70), PdfRef(num: 3, gen: 1)
    ]:
      doAssert r.streamPlace(at).len == 0, $at

block placeInOtherFiles:
  var packed = openPdf(packedFile("/Type/XRef", "/Type/ObjStm").text)
  doAssert packed.streamPlace(Four).len == 0
  packed.sameData(PdfRef(num: 3), "4 0 (four)")
  # The place that a load corrects, and an object that is nowhere.
  var pdf = twoObjects()
  pdf.add(4, streamOf("", "moved"))
  pdf.offsets[4] = 3
  pdf.offsets[5] = 4
  pdf.addClassic([1, 2, 4, 5], "/Size 6")
  pdf.finish()
  var r = openPdf(pdf.text)
  r.sameData(Four, "moved")
  doAssert r.fileEnd.rebuilt
  doAssertRaises PdfSyntaxError:
    discard r.streamPlace(PdfRef(num: 5))

proc shownByQpdf(path: string): seq[PdfObjectPlace] =
  ## The table that qpdf reads or rebuilds. It warns with exit code 3.
  let run = execCmdEx(
    quoteShellCommand(["qpdf", "--show-xref", path]), {poUsePath, poStdErrToStdOut}
  )
  doAssert run.exitCode in [0, 3], run.output
  for shown in run.output.splitLines:
    var num, gen, offset, holder, index: int
    if shown.scanf("$i/$i: uncompressed; offset = $i", num, gen, offset):
      result.add PdfObjectPlace(
        id: PdfRef(num: int32(num), gen: uint16(gen)), offset: offset
      )
    elif shown.scanf(
      "$i/$i: compressed; stream = $i, index = $i", num, gen, holder, index
    ):
      result.add PdfObjectPlace(
        id: PdfRef(num: int32(num), gen: uint16(gen)),
        holder: int32(holder),
        index: index,
      )

func pagedFile(junk = "", base = junk.len): Pdf =
  ## Catalog, page tree and one page. qpdf 12 rebuilds a damaged file only when a page
  ## is there.
  result = start(junk, base)
  result.add(1, "<</Type/Catalog/Pages 2 0 R>>")
  result.add(2, "<</Type/Pages/Kids[3 0 R]/Count 1>>")
  result.add(3, "<</Type/Page/Parent 2 0 R/MediaBox[0 0 3 3]>>")

proc writtenNums(pdf: Pdf): seq[int32] =
  ## The object numbers this test wrote into the file.
  for num in pdf.offsets.keys:
    result.add int32(num)

proc agreesWithQpdf(
    shown: seq[PdfObjectPlace],
    found: PdfFileEnd,
    known: openArray[int32],
    wrote: int32,
    hybrid: bool,
): bool =
  ## qpdf 11.3 lists every object of a hybrid file, the one behind /XRefStm included.
  ## qpdf 12.3.2 lists only the classic table, objects 1 and 2. For a hybrid file either
  ## list must be among `known`, and the highest number is `wrote`. Any other file must
  ## match qpdf's list strictly.
  if shown.len == 0:
    result = false
  elif hybrid:
    result = found.highestNum == wrote
    for place in shown:
      if place.id.num notin known:
        result = false
  elif found.rebuilt:
    result = shown[^1].id.num == found.highestNum and shown == found.places
  else:
    result = shown[^1].id.num == found.highestNum

block againstQpdf:
  # qpdf 11.3 lists objects 1, 2 and 3. qpdf 12.3.2 lists only objects 1 and 2.
  const HybridHighest = 3'i32
    # Highest number hybridFile's tables list. Object 4 is the stream.
  block hybridEitherVersion:
    let pdf = hybridFile()
    let found = openPdf(pdf.text).fileEnd
    let known = writtenNums(pdf)
    let listedBy12 = @[
      PdfObjectPlace(id: PdfRef(num: 1), offset: int64(pdf.offsets[1])),
      PdfObjectPlace(id: PdfRef(num: 2), offset: int64(pdf.offsets[2])),
    ]
    doAssert agreesWithQpdf(listedBy12, found, known, HybridHighest, true), $listedBy12
    var wrongHighest = found
    wrongHighest.highestNum = 2
    doAssert not agreesWithQpdf(listedBy12, wrongHighest, known, HybridHighest, true)
    let unknown = @[
      PdfObjectPlace(id: PdfRef(num: 1), offset: int64(pdf.offsets[1])),
      PdfObjectPlace(id: PdfRef(num: 9)),
    ]
    doAssert not agreesWithQpdf(unknown, found, known, HybridHighest, true), $unknown
    block emptyList:
      # An empty list is not qpdf's table, whichever mode asks.
      doAssert not agreesWithQpdf(@[], found, known, HybridHighest, true)
      doAssert not agreesWithQpdf(@[], found, known, HybridHighest, false)
    block wrongPlace:
      # One offset differs. The highest number does not, so only place equality refuses it.
      var rebuilt =
        PdfFileEnd(rebuilt: true, highestNum: listedBy12[^1].id.num, places: listedBy12)
      doAssert agreesWithQpdf(listedBy12, rebuilt, known, HybridHighest, false)
      var shown = listedBy12
      inc shown[0].offset
      doAssert not agreesWithQpdf(shown, rebuilt, known, HybridHighest, false)
  if findExe("qpdf").len == 0:
    doAssert not (defined(linux) and existsEnv("CI")), "qpdf is not installed"
    echo "skipped: qpdf is not installed"
  else:
    let dir = createTempDir("nimpdfio-fileend-", "")
    defer:
      removeDir(dir)
    # A page, so qpdf 12 rebuilds a file whose table it cannot read.
    var lost = pagedFile()
    lost.addClassic([1, 2, 3], "/Size 4")
    lost.finish()
    lost.table = 5
    lost.finish()
    var shifted = pagedFile("junk\n", base = 0)
    shifted.addClassic([1, 2, 3], "/Size 4")
    shifted.finish()
    for i, pdf in [classicFile(), hybridFile(), linearizedFile(), lost, shifted]:
      let path = dir / $i & ".pdf"
      writeFile(path, pdf.text)
      let shown = shownByQpdf(path)
      let found = openPdf(pdf.text).fileEnd
      doAssert agreesWithQpdf(shown, found, writtenNums(pdf), HybridHighest, i == 1),
        $i & ": " & $shown
