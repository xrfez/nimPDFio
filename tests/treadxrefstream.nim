## The table of a file read from a cross-reference stream. Without the stream reader every
## file here was refused as an unsupported cross-reference stream or hybrid table.
##
## What odd tables give is what qpdf 11.3, mutool 1.21 and pdfinfo 22.12 do with the same
## file, or two of them where they differ. Each check was removed alone, and the case
## named beside it failed:
##   xrefstream.nim: the three numbers, the widths, the bytes of a row (oddWidths); /Size,
##   the counts and the pair in /Index (oddIndex); fewer rows, more fields (oddRows); the
##   names of filters and predictor numbers (oddFilters); damaged data (oddFlate); the
##   number of an object stream and numbers past int64 (oddKinds); `maxObjects` for one
##   table, `maxFilters`, `maxDecodedStreamBytes` of plain and packed data (limits).
##   xref.nim: /W and `stream` (notATable); `endstream` and the note of an odd start (oddLength); a number past int32
##   (hugeNumber); /Encrypt (encrypted); an integer in /XRefStm, the free entries behind
##   the stream (hybrid); the sums over all tables (limitsOfAllTables); `isPlaced` in
##   `keepNewest` and `listPlaces` (packedEntriesAreNoPlaces); the room made at once, by
##   adding the entries one at a time (roomForAllRows).
##   repair.nim: `isPlaced` in `correct` (correctionLeavesPackedObjects).

import std/[assertions, base64, sequtils, strutils]
import nimDeflate/deflate
import nimPDFio/[limits, objects, reader, xref]
import nimPDFio/doc/pages

type Row = array[3, uint64] ## The kind, the place and the detail of one object.

const
  Head = "%PDF-1.5\n"
  Objects = Head & "1 0 obj\n(one)\nendobj\n2 0 obj\n(two)\nendobj\n"
  Table = 3'i32 ## The number of the object that holds the table.
  W121 = "/W[1 2 1]"

func placed(offset: int): Row =
  [1'u64, uint64(offset), 0]

func packed(rows: openArray[Row], widths: array[3, int] = [1, 2, 1]): string =
  ## The rows as bytes, high byte first.
  result = ""
  for row in rows:
    for i, width in widths:
      for byteAt in countdown(width - 1, 0):
        result.add(
          if byteAt < 8:
            char(row[i] shr (8 * byteAt) and 0xFF)
          else:
            '\0'
        )

func asText(data: openArray[byte]): string =
  result = newString(data.len)
  for i, b in data:
    result[i] = char(b)

func flate(data: string): string =
  asText(deflate(data.toOpenArrayByte(0, data.high)))

func tableObject(data, dict: string, num = $Table, length = "/Length "): string =
  let stated =
    if length == "/Length ":
      length & $data.len
    else:
      length
  num & " 0 obj\n<<" & dict & stated & ">>\nstream\n" & data & "\nendstream\nendobj\n"

func startingAt(body: string, start: int): string =
  body & "startxref\n" & $start & "\n%%EOF\n"

func standardRows(): seq[Row] =
  @[
    [0'u64, 0, 255],
    placed(Head.len),
    placed(Objects.find("2 0 obj")),
    placed(Objects.len),
  ]

func file(data: string, dict: string, length = "/Length "): string =
  ## Two strings, and a table that is a stream.
  startingAt(Objects & tableObject(data, dict, length = length), Objects.len)

func file(dict = "/Type/XRef/Size 4/W[1 2 1]"): string =
  file(packed(standardRows()), dict)

func closed(body, table, trailer: string): string =
  startingAt(body & "xref\n" & table & "trailer\n<<" & trailer & ">>\n", body.len)

func line(offset: int, state = "n"): string =
  align($offset, 10, '0') & " 00000 " & state & " \n"

template used(pdf: string, noted: openArray[PdfNoteKind] = []) =
  ## Both strings load, and only the table's number is in the notes.
  block:
    var r = openPdf(pdf)
    doAssert r.load(PdfRef(num: 1)) == toPdf("one")
    doAssert r.load(PdfRef(num: 2)) == toPdf("two")
    doAssert r.notes == noted.mapIt(PdfNote(what: it, num: Table)), $r.notes

template damaged(pdf: string, message: string) =
  ## Reading the tables fails, and the scan refuses a file with a stream table by name.
  block:
    try:
      discard readXref(pdf)
      doAssert false, "read, expected: " & message
    except PdfSyntaxError as error:
      doAssert message in error.msg, error.msg
    try:
      discard openPdf(pdf)
      doAssert false, "opened, expected: " & message
    except PdfUnsupportedError as error:
      doAssert error.feature == "cross-reference stream", error.msg

template refused(name: string, body: untyped) =
  block:
    try:
      discard body
      doAssert false, "read, expected the feature " & name
    except PdfUnsupportedError as error:
      doAssert error.feature == name, error.msg

template overLimit(name: string, body: untyped) =
  block:
    try:
      discard body
      doAssert false, "read, expected the limit " & name
    except PdfLimitError as error:
      doAssert error.limit == name, error.msg

func pngUp(data: string, columns: int): string =
  ## Each row as its difference to the one above, behind the filter byte 2.
  result = ""
  for i, c in data:
    if i mod columns == 0:
      result.add '\2'
    let above =
      if i < columns:
        0
      else:
        ord(data[i - columns])
    result.add char((ord(c) - above) and 0xFF)

block plainTable:
  used(file())
  let r = openPdf(file("/Type/XRef/Size 4/W[1 2 1]/Root 1 0 R"))
  doAssert r.trailer["Root"] == toPdf(PdfRef(num: 1))
  doAssert r.refs == @[PdfRef(num: 1), PdfRef(num: 2), PdfRef(num: 3)]
  used("junk\n" & file())
  # The object that holds the table loads like any other stream.
  var whole = openPdf(file())
  doAssert whole.load(PdfRef(num: Table)).streamData == packed(standardRows())

block fileOfQpdf:
  # qpdf --object-streams=generate, then preserve with --newline-before-endstream. Its
  # table is packed with a PNG predictor. The page's content is object 6.
  const Made = """
JVBERi0xLjUKJb/3ov4KMSAwIG9iago8PCAvVHlwZSAvT2JqU3RtIC9MZW5ndGggMTc0IC9GaWx0ZXIgL0ZsYXRlRG
Vjb2RlIC9OIDQgL0ZpcnN0IDIwID4+CnN0cmVhbQp4nE2OXQuCMBSG7/sV7z/YpvYFsguFCCII6y68WDpEEA03o/59
ZxuL2Dkw2PM+7xJwpEgzZNjusIbYi1Weg11Upw29cFRgt89Tg5XKqmHqIKUnymkZLQTYqW8N7iRwbB3pIPixo9WjNd
gE4Vm3vSqmN8U4nYSHrV1sJjAWV9pMy9yQyFkOZAkXQT91gJRu/hpjYaGM9jg76uGlbd8osOvysJ50vIgxj1HsC9Qm
SCQKZW5kc3RyZWFtCmVuZG9iago2IDAgb2JqCjw8IC9GaWx0ZXIgL0ZsYXRlRGVjb2RlIC9MZW5ndGggMzcgPj4Kc3
RyZWFtCniccwpR0HczVDA0UghJUzA0AKGQFAWNjExNhZAsBdcQAHQhB20KZW5kc3RyZWFtCmVuZG9iago3IDAgb2Jq
Cjw8IC9UeXBlIC9YUmVmIC9MZW5ndGggMzIgL0ZpbHRlciAvRmxhdGVEZWNvZGUgL0RlY29kZVBhcm1zIDw8IC9Db2
x1bW5zIDQgL1ByZWRpY3RvciAxMiA+PiAvVyBbIDEgMiAxIF0gL1Jvb3QgMiAwIFIgL1NpemUgOCAvSUQgWzwzMTQx
NTkyNjUzNTg5NzkzMjM4NDYyNjQzMzgzMjc5NT48MzE0MTU5MjY1MzU4OTc5MzIzODQ2MjY0MzM4MzI3OTU+XSA+Pg
pzdHJlYW0KeJxjYgACJkYGfhDxiYEJyGNEIv4zKv4FsnIYAC4RA6EKZW5kc3RyZWFtCmVuZG9iagpzdGFydHhyZWYK
Mzk4CiUlRU9GCg=="""
  var r = openPdf(decode(Made.multiReplace(("\n", ""), (" ", ""))))
  doAssert r.refs.len == 7
  doAssert r.trailer["Root"] == toPdf(PdfRef(num: 2))
  doAssert r.load(PdfRef(num: 6)).streamData.len == 37
  # The page and its media box lie in the object stream.
  let found = r.readPages
  doAssert found.pageCount == 1
  doAssert r.page(found, 0).mediaBox == PdfBox(right: 200, top: 200)
  doAssert r.notes.len == 0

block widths:
  let rows = standardRows()
  for widths in [[1, 5, 1], [1, 8, 1], [1, 8, 8], [8, 8, 1], [1, 2, 0]]:
    used(file(packed(rows, widths), "/Type/XRef/Size 4/W[" & widths.join(" ") & "]"))
  # Without a field for it, the kind is 1.
  used(file(packed(rows[1 .. ^1], [0, 2, 1]), "/Type/XRef/Size 4/Index[1 3]/W[0 2 1]"))
  # All three programs pass over a fourth number for which the rows have no field.
  used(file("/Type/XRef/Size 4/W[1 2 1 1]"))

block oddWidths:
  for width in ["", "/W 4", "/W[]", "/W[1 2]", "/W[1 0 R]"]:
    damaged(file("/Type/XRef/Size 4/Q 1" & width), "")
  damaged(file("/Type/XRef/Size 4/W[1 2]"), "no /W of three numbers")
  for width in ["[1 -2 1]", "[1 2 -1]", "[1.0 2 1]", "[1 2000000000 1]", "[1 9 1]"]:
    damaged(file("/Type/XRef/Size 4/W" & width), "unusable width")
  damaged(file("/Type/XRef/Size 4/W[0 0 0]"), "rows of no bytes")

block oddIndex:
  used(file("/Type/XRef/Size 4/Index[0 4]" & W121))
  used(file("/Type/XRef/Size 4/Index null" & W121))
  used(file("/Type/XRef/Size 4/Index[0 4 9]" & W121), [nkTableIndex])
  # Past /Size, which counts only without /Index.
  used(file("/Type/XRef/Size 2/Index[0 4]" & W121))
  for index in ["[]", "[0]", "4"]:
    damaged(file("/Type/XRef/Size 4/Index" & " " & index & W121), "holds no pair")
  for index in ["[-1 4]", "[0 4 5 -1]", "[0 4.0]"]:
    damaged(file("/Type/XRef/Size 4/Index" & index & W121), "holds no counts")
  for size in ["", "/Size -1", "/Size 4.0", "/Size 9 0 R"]:
    damaged(file("/Type/XRef/Index[0 4]" & size & W121), "no usable /Size")

block roomForAllRows:
  # Growing row by row would leave room for more than the 1,000 rows.
  let table = readXref(file(packed(newSeq[Row](1000)), "/Type/XRef/Size 1000" & W121))
  doAssert table.entries.len == 1000
  doAssert table.entries.capacity == 1000, $table.entries.capacity

block sameNumberTwice:
  # The first one counts.
  let again = packed(standardRows() & placed(Head.len))
  var r = openPdf(file(again, "/Type/XRef/Size 4/Index[0 4 2 1]" & W121))
  doAssert r.load(PdfRef(num: 2)) == toPdf("two")
  doAssert r.notes == @[PdfNote(what: nkRepeatedEntry, num: 2)]
  used(
    file(
      packed(standardRows() & standardRows()[2]),
      "/Type/XRef/Size 4/Index[0 4 2 1]" & W121,
    )
  )

block oddRows:
  let data = packed(standardRows())
  damaged(file("/Type/XRef/Size 5" & W121), "fewer rows")
  damaged(file("/Type/XRef/Size 4/Index[0 4 7 1]" & W121), "fewer rows")
  damaged(file("/Type/XRef/Size 9223372036854775807" & W121), "fewer rows")
  damaged(
    file("/Type/XRef/Size 4/Index[0 4 0 9223372036854775807]" & W121), "fewer rows"
  )
  damaged(file(data[0 .. ^3], "/Type/XRef/Size 4" & W121), "fewer rows")
  # More rows than the table says, and a part of one.
  used(file(data & packed([placed(1)]), "/Type/XRef/Size 4" & W121), [nkTableRows])
  used(file(data & "\1", "/Type/XRef/Size 4" & W121))
  # Rows that do have a fourth field would be read askew.
  var wide = ""
  for row in standardRows():
    wide.add packed([row]) & "\7"
  damaged(file(wide, "/Type/XRef/Size 4/W[1 2 1 1]"), "more fields")
  # /Size too small leaves the rest out.
  var r = openPdf(file("/Type/XRef/Size 2" & W121))
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert r.load(PdfRef(num: 2)).kind == pkNull
  doAssert r.notes == @[PdfNote(what: nkTableRows, num: Table)]

block oddKinds:
  # The standard has an unknown kind count as null. An older entry stays hidden.
  for row in [[3'u64, 9, 0], [255'u64, 9, 0], [2'u64, 0, 0], [2'u64, 1 shl 31, 0]]:
    var rows = standardRows()
    rows[2] = row
    var r = openPdf(file(packed(rows, [1, 4, 1]), "/Type/XRef/Size 4/W[1 4 1]"))
    doAssert r.load(PdfRef(num: 1)) == toPdf("one")
    doAssert r.load(PdfRef(num: 2)).kind == pkNull
    doAssert r.notes == @[PdfNote(what: nkTableRow, num: Table)]
  # Numbers past int64 are places outside the file.
  var rows = standardRows()
  rows[1] = [1'u64, high(uint64), high(uint64)]
  let table = readXref(file(packed(rows, [1, 8, 8]), "/Type/XRef/Size 4/W[1 8 8]"))
  doAssert table.entryOf(1).offset == high(int64)
  doAssert table.entryOf(1).gen == high(int64)

block ownEntry:
  # What the table says of its own object does not matter to it.
  for own in [placed(0), placed(Head.len), [0'u64, 0, 0]]:
    used(file(packed(standardRows()[0 .. 2] & own), "/Type/XRef/Size 4" & W121))
  used(file(packed(standardRows()[0 .. 2]), "/Type/XRef/Size 3" & W121))

block filters:
  let data = packed(standardRows())
  let dict = "/Type/XRef/Size 4" & W121
  used(file(flate(data), dict & "/Filter/FlateDecode"))
  used(file(flate(data), dict & "/Filter[/Fl]/DecodeParms[null]"))
  for parms in ["<</Predictor 12/Columns 4>>", "[<</Predictor 12/Columns 4>>]"]:
    used(
      file(flate(pngUp(data, 4)), dict & "/Filter[/FlateDecode]/DecodeParms" & parms)
    )
  used(file(data.toHex & ">", dict & "/Filter/ASCIIHexDecode"))
  used(file(flate(data).toHex & ">", dict & "/Filter[/ASCIIHexDecode/FlateDecode]"))
  used(file(char(data.len - 1) & data & "\x80", dict & "/Filter/RunLengthDecode"))
  # Four zero bytes of a free entry are one z.
  let rows = packed([[0'u64, 0, 0]])
  doAssert readXref(file("z~>", "/Type/XRef/Size 1/Filter/ASCII85Decode" & W121))
    .entryOf(0) == readXref(file(rows, "/Type/XRef/Size 1" & W121)).entryOf(0)

block oddFilters:
  let dict = "/Type/XRef/Size 4" & W121
  for filter in ["LZWDecode", "DCTDecode", "Nothing"]:
    refused(filter, openPdf(file(dict & "/Filter/" & filter)))
  for filter in ["9 0 R", "[9 0 R]", "4"]:
    damaged(file(dict & "/Filter " & filter), "filter")
  let data = flate(packed(standardRows()))
  for parms in ["/Predictor -1", "/Predictor 12/Columns 9 0 R", "/Colors 4294967296"]:
    damaged(
      file(data, dict & "/Filter/FlateDecode/DecodeParms<<" & parms & ">>"), "unusable"
    )
  damaged(
    file(
      data, dict & "/Filter/FlateDecode/DecodeParms<</Predictor 12/Columns 2147483647>>"
    ),
    "fewer rows",
  )

block oddFlate:
  let data = flate(packed(standardRows()))
  let dict = "/Type/XRef/Size 4/Filter/FlateDecode" & W121
  used(file(data & "\r\n\r\n", dict))
  used(file(data[0 .. ^5], dict), [nkFlateFrame])
  used(file(data[0 .. ^2] & char(ord(data[^1]) xor 1), dict), [nkFlateFrame])
  for bad in [data[0 .. ^9], "\x79" & data[1 .. ^1], data[2 .. ^1], ""]:
    damaged(file(bad, dict), "damaged")

block oddLength:
  let data = packed(standardRows())
  let dict = "/Type/XRef/Size 4" & W121
  for length in ["/Length 5", "/Length 25", "/Length 99999", "/Length -1"]:
    used(file(data, dict, length), [nkLengthWrong])
    used(file(flate(data), dict & "/Filter/Fl", length), [nkLengthWrong])
  for length in ["", "/Length 9 0 R", "/Length null"]:
    used(file(data, dict, length), [nkLengthMissing])
  damaged(file(data, dict, "").replace("endstream", "endstrea"), "no endstream")
  # Another line end after `stream`. The offsets before the table stay as they are.
  used(
    file(flate(data), dict & "/Filter/Fl").replace(">>\nstream\n", ">>\nstream\r"),
    [nkStreamStart],
  )

block oddType:
  for kind in ["", "/Type/Page", "/Type(XRef)"]:
    used(file(kind & "/Size 4" & W121), [nkTableType])

block notATable:
  let pdf = file()
  for shift in [3, 12, -7]:
    damaged(startingAt(pdf, Objects.len + shift), "")
  # A dictionary without a stream.
  doAssertRaises PdfSyntaxError:
    discard readXref(pdf.replace("stream\n\0", "strea\n\0"))
  used(startingAt(pdf, Objects.len - 1))
  damaged(startingAt(pdf, Head.len), "expected a cross-reference table")
  damaged(file("/Type/XRef/Size 4"), "expected a cross-reference table")

block hugeNumber:
  let body =
    Objects & tableObject(packed(standardRows()), "/Size 4" & W121, "4294967299")
  let table = readXref(startingAt(body, Objects.len))
  doAssert table.notes == @[PdfNote(what: nkTableType, num: 0)]

block encrypted:
  let dict = "/Type/XRef/Size 4" & W121
  # The newest table names the protection, and the reader opens it.
  refused("/Filter /Foo", openPdf(file(dict & "/Encrypt<</Filter/Foo>>")))
  used(file(dict & "/Encrypt null"))

func classicOne(): string =
  closed(
    Objects,
    "0 3\n0000000000 65535 f \n" & line(Head.len) & line(Objects.find("2 0 obj")),
    "/Size 3",
  )

func updated(pdf, dict: string, num: int): string =
  ## Object 2 becomes (new) in an update whose table is the stream `num`.
  let body = pdf & "2 0 obj\n(new)\nendobj\n"
  startingAt(
    body &
      tableObject(
        packed([placed(pdf.len), placed(body.len)]),
        "/Type/XRef/Size 9/Index[2 1 " & $num & " 1]" & W121 & dict,
        $num,
      ),
    body.len,
  )

block tablesOfBothKinds:
  template check(pdf: string) =
    block:
      var r = openPdf(pdf)
      doAssert r.load(PdfRef(num: 1)) == toPdf("one")
      doAssert r.load(PdfRef(num: 2)) == toPdf("new")
      doAssert r.notes.len == 0

  let prev = "/Prev " & $Objects.len
  check(updated(classicOne(), prev, 3))
  check(updated(file(), prev, 4))
  let body = file() & "2 0 obj\n(new)\nendobj\n"
  let mixed = closed(body, "2 1\n" & line(file().len), "/Size 4" & prev)
  check(mixed)
  # A stream, a classic table, a stream.
  let top = body & mixed[body.len .. ^1]
  let third =
    top &
    tableObject(
      packed([placed(top.len)]),
      "/Type/XRef/Size 6/Index[5 1]" & W121 & "/Prev " & $body.len,
      "5",
    )
  check(startingAt(third, top.len))
  # An update frees an object.
  let freed =
    file() &
    tableObject(
      packed([[0'u64, 0, 1]]), "/Type/XRef/Size 4/Index[2 1]" & W121 & prev, "4"
    )
  var r = openPdf(startingAt(freed, file().len))
  doAssert r.load(PdfRef(num: 2)).kind == pkNull
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")

block oddPrev:
  let dict = "/Type/XRef/Size 4" & W121
  template noted(prev: string, fault: PdfNoteKind) =
    block:
      var r = openPdf(file(dict & "/Prev " & prev))
      doAssert r.load(PdfRef(num: 2)) == toPdf("two")
      doAssert r.notes == @[PdfNote(what: fault)]

  noted($Objects.len, nkPrevLoop)
  noted("0", nkPrevZero)
  damaged(file(dict & "/Prev 20"), "expected")
  damaged(file(dict & "/Prev 999999"), "outside the file")
  damaged(file(dict & "/Prev 20.5"), "not an integer")

func hybrid(
    rows: openArray[Row], table: string, extra = "", place = $Objects.len
): string =
  ## A classic table beside a stream with entries from object 2 on.
  let stream = tableObject(
    packed(rows), "/Type/XRef/Size 4/Index[2 " & $rows.len & "]" & W121 & extra
  )
  closed(Objects & stream, table, "/Size 4/XRefStm " & place)

block hybridFiles:
  let head = "0 2\n0000000000 65535 f \n" & line(Head.len)
  let two = placed(Objects.find("2 0 obj"))
  let whole = "0 3\n0000000000 65535 f \n" & line(Head.len) & line(int(two[1]))
  used(hybrid([two], head))
  # The classic table calls the object free, for programs that read no streams.
  used(hybrid([two], head.replace("0 2", "0 3") & line(0, "f")))
  # What it says is in use counts before the stream.
  used(hybrid([placed(Head.len)], whole))
  # The stream's own /Prev is not followed.
  used(hybrid([two], head, "/Prev 20"))
  # The stream counts before older tables.
  let old = classicOne()
  let body = old & "2 0 obj\n(new)\nendobj\n"
  let stream =
    tableObject(packed([placed(old.len)]), "/Type/XRef/Size 4/Index[2 1]" & W121)
  var r = openPdf(
    closed(
      body & stream, "0 0\n", "/Size 4/XRefStm " & $body.len & "/Prev " & $Objects.len
    )
  )
  doAssert r.load(PdfRef(num: 2)) == toPdf("new")
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert r.notes.len == 0
  # A stream that is not there: the objects are found without the tables, as in every
  # file with a damaged classic table, and refused if one of them is a stream table.
  for place in ["20", "0", "999999", "1.5", $Objects.len]:
    let pdf = closed(Objects, whole, "/Size 3/XRefStm " & place)
    doAssertRaises PdfSyntaxError:
      discard readXref(pdf)
    var rebuilt = openPdf(pdf)
    doAssert rebuilt.load(PdfRef(num: 2)) == toPdf("two")
    doAssert rebuilt.notes == @[PdfNote(what: nkRebuiltUnreadable)]
  damaged(hybrid([two], head, place = "1.5"), "/XRefStm is not an integer")
  refused("encryption", openPdf(hybrid([two], head, "/Encrypt 1 0 R")))

block packedObjects:
  var rows = standardRows()
  rows[2] = [2'u64, 7, 3]
  let pdf = file(packed(rows), "/Type/XRef/Size 4" & W121)
  let entry = readXref(pdf).entryOf(2)
  doAssert entry.inUse and entry.holder == 7 and entry.offset == 3 and entry.gen == 0
  var r = openPdf(pdf)
  doAssert r.refs.len == 3
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert r.load(PdfRef(num: 2, gen: 1)).kind == pkNull
  doAssert r.notes.len == 0
  # The object stream is not in the file.
  doAssert r.load(PdfRef(num: 2)).kind == pkNull
  doAssert r.notes ==
    @[
      PdfNote(what: nkObjectUnreadable, num: 7),
      PdfNote(what: nkObjectUnreadable, num: 2),
    ]
  # A stream whose length is such an object.
  let body = Head & "1 0 obj\n<</Length 2 0 R>>\nstream\nabc\nendstream\nendobj\n"
  let table = tableObject(
    packed([placed(Head.len), rows[2]]), "/Type/XRef/Size 3/Index[1 2]" & W121
  )
  var other = openPdf(startingAt(body & table, body.len))
  doAssert other.load(PdfRef(num: 1)).streamData == "abc"
  doAssert PdfNote(what: nkLengthMissing, num: 1) in other.notes

block packedEntriesAreNoPlaces:
  # The index of an object in its object stream is no offset, though a header stands
  # there: neither in the newest table nor in one that an update replaces.
  let start = Head & "1 0 obj\n<<>>\nstream\n"
  let body = start & "8 0 obj\nendstream\nendobj\n"
  let row = [2'u64, 7, uint64(start.len)]
  let first =
    body &
    tableObject(packed([placed(Head.len), row]), "/Type/XRef/Size 3/Index[1 2]" & W121)
  let second =
    startingAt(first, body.len) &
    tableObject(
      packed([[0'u64, 0, 0]]),
      "/Type/XRef/Size 3/Index[2 1]" & W121 & "/Prev " & $body.len,
    )
  for pdf in [
    startingAt(first, body.len), startingAt(second, startingAt(first, body.len).len)
  ]:
    var r = openPdf(pdf)
    doAssert r.load(PdfRef(num: 1)).streamData == "8 0 obj"

block correctionLeavesPackedObjects:
  # Object 1 has a wrong entry, for which the file is scanned. The scan finds an older
  # object 2, which must not take the place of the one in the object stream. Only
  # without /Type does the scan accept such a file.
  let row = [2'u64, 7, 0]
  let pdf = file(packed([placed(3), row]), "/Size 3/Index[1 2]" & W121)
  var r = openPdf(pdf)
  doAssert r.load(PdfRef(num: 1)) == toPdf("one")
  doAssert r.load(PdfRef(num: 2)).kind == pkNull

block limits:
  overLimit("maxObjects", readXref(file(), PdfLimits(maxObjects: 2)))
  discard readXref(file(), PdfLimits(maxObjects: 3))
  overLimit(
    "maxObjects",
    readXref(
      file("/Type/XRef/Size 4/Index[2147483645 4]" & W121),
      PdfLimits(maxObjects: high(int)),
    ),
  )
  let dict = "/Type/XRef/Size 4" & W121
  let filters = dict & "/Filter[/AHx/AHx]"
  let hex = packed(standardRows()).toHex.toHex & ">"
  discard readXref(file(hex, filters), PdfLimits(maxFilters: 2))
  overLimit("maxFilters", readXref(file(hex, filters), PdfLimits(maxFilters: 1)))
  let data = flate(packed(standardRows()))
  for pdf in [file(), file(data, dict & "/Filter/Fl")]:
    discard readXref(pdf, PdfLimits(maxDecodedStreamBytes: 16))
    overLimit(
      "maxDecodedStreamBytes", readXref(pdf, PdfLimits(maxDecodedStreamBytes: 15))
    )

block limitsOfAllTables:
  # Two tables of four rows with 16 bytes, both of which a small file could repeat.
  let dict = "/Type/XRef/Size 4" & W121
  let again = tableObject(packed(standardRows()), dict & "/Prev " & $Objects.len)
  let pdf = startingAt(file() & again, file().len)
  discard readXref(pdf, PdfLimits(maxObjects: 7, maxDecodedStreamBytes: 32))
  overLimit("maxObjects", readXref(pdf, PdfLimits(maxObjects: 6)))
  overLimit(
    "maxDecodedStreamBytes", readXref(pdf, PdfLimits(maxDecodedStreamBytes: 31))
  )
