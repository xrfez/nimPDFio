## Objects that lie inside an object stream. Before `read/objectstream.nim` each of them was
## refused as "object stream".
##
## What an odd file gives is what qpdf 11.3, mutool 1.21 and pdfinfo 22.12 make of it, or
## most of them where they differ. Each check was removed alone, and the case named beside
## it failed:
##   objectstream.nim: a real past int64, a broken one (countOfObjects); the end of the
##   numbers at /First (sound); what is no number, a syntax error and a limit among them
##   (wordAmongThePairs); numbers that cannot be (absentNumber); the sorting, the index and
##   its bound, the number found, `nkPackedIndex` (indexInTheTable); both ends of the
##   offset (oddOffsets); the keyword `stream`, only after a dictionary and within `Reach`,
##   errors behind a value, each part of a header, the name with #00 of a lost object
##   (oddObjects); a limit passed behind a value, the number of pairs (limits).
##   reader.nim: `isOpening` in `entryOf` and in `fetch`, for the cache and for what is read
##   (lengthOfTheObjectStream, circles); a holder that is not in the file, has an impossible
##   generation, is no stream, is damaged, and its note (unusableObjectStream); both ends of
##   /First (startOfTheObjects); the notes of the filters (cutData); an error that is kept
##   (limits, unsupportedFilter) and raised (circles); keeping at all, and each of the four
##   limits on what is kept (keptObjectStreams); a length in an object stream (circles);
##   forgetting what was opened before the table was corrected (correctedTable).

import std/[assertions, importutils, options, os, osproc, sequtils, strutils, tables]
import nimDeflate/deflate
import nimPDFio
import nimPDFio/[parser, xref]
import nimPDFio/read/objectstream

privateAccess(PdfReader)

type
  Body = tuple[num: int, text: string] ## An object that lies in the file.
  Packed = tuple[num, holder, index: int] ## What the table says of one that does not.

const
  Head = "%PDF-1.5\n"
  Holder = 3'i32 ## The number of the object stream.
  Four = PdfRef(num: 4)
  Five = PdfRef(num: 5)
  Table = 19 ## The number of the table. All objects have lower ones.
  Pairs = "4 0 5 14 "
  Values = "[0 0 200 100] (five)"
  Bodies: array[3, Body] = [
    (1, "<</Type/Catalog/Pages 2 0 R>>"),
    (2, "<</Type/Pages/Kids[6 0 R]/Count 1>>"),
    (6, "<</Type/Page/Parent 2 0 R/MediaBox 4 0 R>>"),
  ]
  Places: array[2, Packed] = [(4, 3, 0), (5, 3, 1)]

func streamOf(dict, data: string, length = "/Length "): string =
  let stated =
    if length == "/Length ":
      length & $data.len
    else:
      length
  "<<" & dict & stated & ">>\nstream\n" & data & "\nendstream"

func holding(
    pairs = Pairs,
    values = Values,
    n = "/N 2",
    first = "/First ",
    kind = "/Type/ObjStm",
    length = "/Length ",
): string =
  ## An object stream that is not packed.
  let start =
    if first == "/First ":
      first & $pairs.len
    else:
      first
  streamOf(kind & n & start, pairs & values, length)

func flate(data: string, level: range[0 .. 9] = 6): string =
  result = ""
  for b in deflate(data.toOpenArrayByte(0, data.high), level):
    result.add char(b)

func row(kind: char, place, detail: int): string =
  ## What the table says of one object, in fields of 1, 4 and 4 bytes.
  result = $kind
  for value in [place, detail]:
    for shift in [24, 16, 8, 0]:
      result.add char(value shr shift and 0xFF)

func pdfOf(
    bodies: openArray[Body], places: openArray[Packed], trailer = "/Root 1 0 R"
): string =
  ## A file whose table is a stream.
  result = Head
  var rows = newSeqWith(Table + 1, row('\0', 0, 0))
  for body in bodies:
    rows[body.num] = row('\1', result.len, 0)
    result.add $body.num & " 0 obj\n" & body.text & "\nendobj\n"
  for place in places:
    rows[place.num] = row('\2', place.holder, place.index)
  let start = result.len
  result.add $Table & " 0 obj\n" &
    streamOf("/Type/XRef/W[1 4 4]/Size " & $(Table + 1) & trailer, rows.join) &
    "\nendobj\nstartxref\n" & $start & "\n%%EOF\n"

func withRow(pdf: string, num: int, row: string): string =
  ## Changes what the table says of one object.
  const Mark = ">>\nstream\n"
  let start = pdf.find(Mark, pdf.rfind("/Type/XRef")) + Mark.len + num * row.len
  result = pdf
  result[start ..< start + row.len] = row

func pdfWith(
    holder: string, places: openArray[Packed] = Places, more: openArray[Body] = []
): string =
  ## One page, whose media box is object 4 in the object stream `holder`.
  pdfOf(@Bodies & @[(int(Holder), holder)] & @more, places)

func note(what: PdfNoteKind, num = Holder): PdfNote =
  PdfNote(what: what, num: num)

const
  Box = [0, 0, 200, 100]
  Unread = [note(nkObjectUnreadable, 4)] ## Object 4 alone is not there.
  Unusable = [note(nkObjectUnreadable), note(nkObjectUnreadable, 4)]
  Miscounted = [note(nkPackedCount)]

func boxed(): PdfObject =
  toPdf(Box.mapIt(toPdf(it)))

proc check(pdf: string, value: PdfObject, noted: openArray[PdfNote]) =
  ## Object 4 is `value` on every way to it, with the same notes whether or not anything is
  ## kept, and the objects that lie in the file load.
  for cap in [PdfLimits().maxCachedBytes, 0]:
    var r = openPdf(pdf, PdfLimits(maxCachedBytes: cap))
    for pass in 1 .. 2:
      let got = r.load(Four)
      doAssert got == value, $got & " with " & $r.notes
      doAssert r.notes == @noted, $r.notes
    var other = openPdf(pdf, PdfLimits(maxCachedBytes: cap))
    let found = other.lookUp(toPdf(Four))
    if value.kind != pkRef:
      doAssert found.value == value and found.id == Four
      doAssert other.resolve(toPdf(Four)) == value
      doAssert other.notes == @noted, $other.notes
    doAssert other.load(PdfRef(num: 1)).kind == pkDict

proc used(pdf: string, noted: openArray[PdfNote] = []) =
  check(pdf, boxed(), noted)
  var r = openPdf(pdf)
  let pages = r.readPages
  doAssert r.page(pages, 0).mediaBox == PdfBox(right: 200, top: 100)
  doAssert r.notes == @noted, $r.notes

proc loadFour(pdf: string, limits = PdfLimits()): PdfObject =
  var r = openPdf(pdf, limits)
  result = r.load(Four)

proc lost(pdf: string, noted: openArray[PdfNote]) =
  check(pdf, toPdf(), noted)

proc notScanned(pdf: string) =
  ## A table that names no object in the file is no reason to look for it there.
  var r = openPdf(pdf)
  discard r.load(Four)
  doAssert not r.scanned

proc five(pdf: string, value = toPdf("five")) =
  ## What is wrong with object 4 leaves the next one alone.
  var r = openPdf(pdf)
  doAssert r.load(Five) == value, $r.notes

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

block sound:
  used(pdfWith(holding()))
  five(pdfWith(holding()))
  let whole = "/Type/ObjStm/N 2/First " & $Pairs.len
  used(pdfWith(streamOf(whole & "/Filter/FlateDecode", flate(Pairs & Values))))
  used(pdfWith(streamOf(whole & "/Filter[/AHx/Fl]", flate(Pairs & Values).toHex & ">")))
  for kind in ["", "/Type/Page", "/Type/ObjStm/Extends 3 0 R"]:
    used(pdfWith(holding(kind = kind)))
  # Blanks before an object, and none between two.
  used(pdfWith(holding("4 0 5 15 ", "  [0 0 200 100](five)")))
  used(pdfWith(holding("4 0 5 13 ", "[0 0 200 100](five)")))
  five(pdfWith(holding("4 0 5 13 ", "[0 0 200 100](five)")))
  # Comments and line ends among the numbers.
  used(pdfWith(holding("% 9 9\r\n4 0\n\r5% x\n14\n")))
  # Offsets that do not ascend.
  used(pdfWith(holding("4 7 5 0 ", "(five) [0 0 200 100]")))
  five(pdfWith(holding("4 7 5 0 ", "(five) [0 0 200 100]")))

block lengthOfTheObjectStream:
  # The end of the data is found as for any other stream.
  for length in ["/Length 5", "/Length 99999", "/Length -1"]:
    used(pdfWith(holding(length = length)), [note(nkLengthWrong)])
  # Object 5 lies in this very stream, object 7 in another one.
  let own = holding("4 0 5 14 ", "[0 0 200 100] 23", length = "/Length 5 0 R")
  used(pdfWith(own), [note(nkLengthMissing)])
  five(pdfWith(own), toPdf(23))
  let elsewhere = pdfWith(
    holding(length = "/Length 7 0 R"),
    @Places & @[(7, 8, 0)],
    [(8, holding("7 0 ", "29", "/N 1"))],
  )
  used(elsewhere, [note(nkLengthMissing)])
  used(pdfWith(holding(length = "/Length 7 0 R"), more = [(7, "29")]))

block countOfObjects:
  for n in [
    "/N 1", "/N 9", "", "/N -1", "/N 0", "/N 2000000000", "/N 99999999999999999999",
    "/N 2.5", "/N(2)", "/N 8 0 R",
  ]:
    # Object 4 is among the counted, or past them.
    used(pdfWith(holding(n = n)), Miscounted)
    used(pdfWith(holding("5 14 4 0 ", n = n), [(4, 3, 1), (5, 3, 0)]), Miscounted)
  used(pdfWith(holding(n = "/N 2.0")))
  doAssert wholeNumber(toPdf(1e20)).isNone, "a real past int64 has no whole number here"
  used(pdfWith(holding(n = "/N 7 0 R"), more = [(7, "2")]))
  # A damaged object for the count leaves the objects alone.
  used(
    pdfWith(holding(n = "/N 7 0 R"), more = [(7, "]")]),
    [note(nkObjectUnreadable, 7), note(nkPackedCount)],
  )

block startOfTheObjects:
  for first in ["", "/First -1", "/First 30", "/First 9.5", "/First(9)", "/First 8 0 R"]:
    lost(pdfWith(holding(first = first)), Unusable)
  used(pdfWith(holding(first = "/First 9.0")))
  used(pdfWith(holding(first = "/First 7 0 R"), more = [(7, "9")]))
  # On the last blank of the numbers.
  used(pdfWith(holding("4 0 5 14   ", first = "/First 9")))
  # At the end of the data, which leaves no object.
  lost(pdfWith(holding(values = "", first = "/First 9")), Unread)
  lost(pdfWith(holding("", "", "/N 0", "/First 0")), Unread)

block indexInTheTable:
  let wrong = [note(nkPackedIndex, 4)]
  for index in [1, 2, 40, 65535, 4294967295]:
    used(pdfWith(holding(), [(4, 3, index), (5, 3, 1)]), wrong)
  used(pdfWith(holding("5 14 4 0 "), [(4, 3, 0), (5, 3, 0)]), wrong)
  # The number twice: the index says which, and the first one counts when it does not.
  let twice = holding("4 14 5 0 4 7 ", "(five) [0 0 200 100]", "/N 3")
  let swapped = twice.replace("4 14 5 0 4 7 ", "4 0  5 0 4 7 ")
  used(pdfWith(swapped, [(4, 3, 2), (5, 3, 1)]))
  check(pdfWith(swapped, [(4, 3, 0), (5, 3, 1)]), toPdf("five"), [])
  check(pdfWith(swapped, [(4, 3, 1), (5, 3, 1)]), toPdf("five"), wrong)

block absentNumber:
  lost(pdfWith(holding("8 0 5 14 ")), Unread)
  five(pdfWith(holding("8 0 5 14 ")))
  # It is only in the stream that /Extends names.
  let extended = pdfWith(
    holding("8 0 5 14 ", kind = "/Type/ObjStm/Extends 7 0 R"), more = [(7, holding())]
  )
  lost(extended, Unread)
  # Numbers that no object has are counted all the same.
  used(
    pdfWith(
      holding("0 0 -4 0 4294967300 0 4 0 5 14 ", n = "/N 5"), [(4, 3, 3), (5, 3, 4)]
    )
  )
  for num in ["4294967300", "-4294967300"]:
    lost(pdfWith(holding(num & " 0 5 14 ")), Unread)

block oddOffsets:
  for offset in ["999", "-1", "21", $high(int64), $low(int64)]:
    lost(pdfWith(holding("4 " & offset & " 5 14 ")), Unread)
    five(pdfWith(holding("4 " & offset & " 5 14 ")))
  # Inside the object: what stands there is the value.
  check(pdfWith(holding("4 5 5 14 ")), toPdf(200), [])

block wordAmongThePairs:
  for word in ["x", ")", "1.5", "(5)", "9".repeat(600)]:
    let before = holding("4 0 " & word & " 5 14 ")
    used(pdfWith(before), Miscounted)
    let after = holding("5 14 " & word & " 4 0 ")
    lost(pdfWith(after), [note(nkPackedCount), note(nkObjectUnreadable, 4)])
    five(pdfWith(after))
  # Half a pair.
  used(pdfWith(holding("4 0 5 ", n = "/N 1")))

block oddObjects:
  # Null, and no word more.
  check(pdfWith(holding(values = "null          (five)")), toPdf(), [])
  # A header is not looked for: its first number is the value.
  check(
    pdfWith(holding("4 0 5 25 ", "5 0 obj [1 2] endobj     (five)")),
    toPdf(5),
    [note(nkPackedHeader, 4)],
  )
  check(
    pdfWith(holding(values = "5             0 obj")),
    toPdf(5),
    [note(nkPackedHeader, 4)],
  )
  used(pdfWith(holding(values = "[0 0 200 100]  0 obj")))
  for next in ["(five)", ")", "3 (five)", "(cut", "x obj", "stream"]:
    check(pdfWith(holding(values = "5             " & next)), toPdf(5), [])
  check(pdfWith(holding(values = "5 0           (five)")), toPdf(5), [])
  # `endobj` behind a value changes nothing.
  used(pdfWith(holding("4 0 5 21 ", "[0 0 200 100] endobj (five)")))
  # An array that is cut, by the next object and by the end of the data.
  lost(pdfWith(holding(values = "[0 0 200 100  (five)")), Unread)
  lost(
    pdfWith(holding("5 0 4 7 ", "(five) [0 0 200 1"), [(4, 3, 1), (5, 3, 0)]), Unread
  )
  for value in ["foo", "endobj", "]", ">>", "<</A>>", "(a", ""]:
    lost(pdfWith(holding("4 7 5 0 ", "(five) " & value)), Unread)
    five(pdfWith(holding("4 7 5 0 ", "(five) " & value)))
  # A stream cannot lie in there.
  for mark in ["stream\nabc\nendstream", " % x\n stream\r\nabc", "stream"]:
    lost(pdfWith(holding("4 7 5 0 ", "(five) <</Length 3>>" & mark)), Unread)
  # The keyword is looked for in the next 256 bytes, as megabytes can follow.
  # A name or a string of these letters is the next object.
  for next in ["strea", "", ")", "/stream", "(stream)", "stream".align(256 + 1)]:
    check(pdfWith(holding("4 7 5 0 ", "(five) <<>>" & next)), toPdf(PdfDict()), [])
  # What is odd about a name is not told of an object that cannot be read.
  lost(pdfWith(holding("4 7 5 0 ", "(five) <</a#00b 1>>stream")), Unread)
  check(
    pdfWith(holding(values = "/a#00b        (five)")),
    toPdf(PdfName("a\0b")),
    [note(nkNulInName, 4)],
  )

block reference:
  let pdf =
    pdfWith(holding(values = "8 0 R         (five)"), more = [(8, "[0 0 200 100]")])
  check(pdf, toPdf(PdfRef(num: 8)), [])
  var r = openPdf(pdf)
  doAssert r.resolve(toPdf(Four)) == boxed()
  doAssert r.lookUp(toPdf(Four)).id == PdfRef(num: 8)
  let pages = r.readPages
  doAssert r.page(pages, 0).mediaBox == PdfBox(right: 200, top: 100)
  # To itself.
  var circle = openPdf(pdfWith(holding(values = "4 0 R         (five)")))
  overLimit("maxReferenceHops", circle.resolve(toPdf(Four)))
  doAssert circle.lookUp(toPdf(Four)).value == toPdf()
  doAssert circle.notes == @Unread

block cutData:
  let dict = "/Type/ObjStm/N 2/First 9/Filter/FlateDecode"
  # Stored, so that the bytes before the cut are known: 7 before the text and 4 after it.
  let data = flate(Pairs & Values, 0)
  doAssert data.len == Pairs.len + Values.len + 11
  let late = pdfWith(streamOf(dict, data[0 .. ^8]))
  used(late, [note(nkDataCut)])
  five(late, toPdf())
  let early = pdfWith(streamOf(dict, data[0 .. ^14]))
  lost(early, [note(nkDataCut), note(nkObjectUnreadable, 4)])
  # Before the first object.
  lost(
    pdfWith(streamOf(dict, data[0 ..< 12])),
    [note(nkDataCut), note(nkObjectUnreadable), note(nkObjectUnreadable, 4)],
  )

block unusableObjectStream:
  # Placed in another one, or in itself.
  let another = [(4, 3, 0), (5, 3, 1), (3, 7, 0)]
  lost(pdfOf(@Bodies & @[(7, holding("3 0 ", "<<>>", "/N 1"))], another), Unusable)
  lost(pdfOf(Bodies, [(4, 3, 0), (3, 3, 0)]), Unusable)
  notScanned(pdfOf(Bodies, [(4, 3, 0), (3, 3, 0)]))
  # No stream, damaged, and absent.
  lost(pdfWith("<</Type/ObjStm/N 2/First 9>>"), Unusable)
  lost(pdfWith("[1 2"), Unusable)
  lost(pdfOf(Bodies, Places), Unusable)
  # The table holds the object that is the object stream itself.
  var r = openPdf(pdfOf(Bodies, [(4, 4, 0)]))
  doAssert r.load(Four).kind == pkNull
  doAssert r.notes == @Unread
  # A generation is no obstacle, unless no reference can have it.
  let sound = pdfWith(holding())
  let place = sound.find("3 0 obj")
  let ofSeven = sound.replace("3 0 obj", "3 7 obj")
  used(ofSeven.withRow(3, row('\1', place, 7)))
  let impossible = ofSeven.withRow(3, row('\1', place, 65536 + 7))
  lost(impossible, Unusable)
  notScanned(impossible)

block circles:
  # Each needs an object that lies in the other to be unpacked, or in itself.
  let filter = "/Type/ObjStm/Filter "
  let itself = pdfWith(holding(kind = filter & "5 0 R"))
  var r = openPdf(itself)
  refused("filter", r.load(Four))
  doAssert r.load(PdfRef(num: 1)).kind == pkDict
  let pair = pdfWith(
    holding(kind = filter & "8 0 R"),
    [(4, 3, 0), (5, 3, 1), (8, 7, 0)],
    [(7, holding("8 0 ", "/Fl", "/N 1", kind = filter & "5 0 R"))],
  )
  for order in [[4'i32, 8], [8'i32, 4]]:
    var r = openPdf(pair)
    for num in order:
      refused("filter", r.load(PdfRef(num: num)))
  # What opening one stream hid is not kept: object 8 is a stream whose length lies in 3.
  let hidden = pdfWith(
    holding("4 0 5 14 ", "[0 0 200 100] 1", n = "/N 8 0 R"),
    more = [(8, streamOf("", "a\nendstream\nb", "/Length 5 0 R"))],
  )
  for cap in [PdfLimits().maxCachedBytes, 0]:
    var r = openPdf(hidden, PdfLimits(maxCachedBytes: cap))
    doAssert r.load(Four) == boxed()
    doAssert r.load(PdfRef(num: 8)).streamData == "a"
  # Nor does what was kept before change what opening one says.
  let later = pdfWith(
    holding(),
    [(4, 3, 0), (5, 7, 0)],
    [
      (7, holding("5 0 ", "3", "/N 1")),
      (8, streamOf("", "abc", "/Length 5 0 R")),
      (3, holding(n = "/N 8 0 R")),
    ],
  )
  for cap in [PdfLimits().maxCachedBytes, 0]:
    var r = openPdf(later, PdfLimits(maxCachedBytes: cap))
    doAssert r.load(PdfRef(num: 8)).streamData == "abc"
    doAssert r.notes.len == 0
    doAssert r.load(Four) == boxed()
    doAssert r.notes == @[note(nkLengthMissing, 8), note(nkPackedCount)], $r.notes

block waysToAnObject:
  # The catalog, the page tree, a layer, and the length, filter and parameters of a stream.
  const Objects = [
    (1, "<</Type/Catalog/Pages 2 0 R/OCProperties 10 0 R>>"),
    (2, "<</Type/Pages/Kids[6 0 R]/Count 1/MediaBox 4 0 R>>"),
    (4, "[0 0 200 100]"),
    (6, "<</Type/Page/Parent 2 0 R/Contents 7 0 R>>"),
    (10, "<</OCGs[11 0 R]/D<</OFF[11 0 R]>>>>"),
    (11, "<</Type/OCG/Name(Roads)>>"),
    (12, "/FlateDecode"),
    (13, "<</Predictor 14 0 R/Columns 4>>"),
    (14, "12"),
  ]
  let content = flate("\2q Q \2\0\0\0\0")
  var pairs, values = ""
  var places: seq[Packed] = @[]
  for i, (num, text) in @Objects & @[(15, $content.len)]:
    pairs.add $num & " " & $values.len & " "
    values.add text & "\n"
    places.add (num, 3, i)
  let pdf = pdfOf(
    [
      (3, holding(pairs, values, "/N " & $places.len)),
      (7, streamOf("/Filter 12 0 R/DecodeParms 13 0 R", content, "/Length 15 0 R")),
    ],
    places,
  )
  var r = openPdf(pdf)
  doAssert r.catalog.id == PdfRef(num: 1)
  let pages = r.readPages
  let page = r.page(pages, 0)
  doAssert page.mediaBox == PdfBox(right: 200, top: 100)
  doAssert r.decoded(page.contents[0]) == @(toOpenArrayByte("q Q q Q ", 0, 7))
  let layers = r.layers
  doAssert layers.list.len == 1 and layers.list[0].name == "Roads"
  doAssert r.refs.len == places.len + 2
  doAssert r.notes.len == 0, $r.notes

block unsupportedFilter:
  var r = openPdf(pdfWith(holding(kind = "/Type/ObjStm/Filter/LZWDecode")))
  for pass in 1 .. 2:
    refused("LZWDecode", r.load(Four))
    refused("LZWDecode", r.lookUp(toPdf(Five)))
  doAssert r.load(PdfRef(num: 1)).kind == pkDict
  # Met once for all objects of the stream, as a limit is.
  r.data = ""
  refused("LZWDecode", r.load(Four))
  refused("DCTDecode", loadFour(pdfWith(holding(kind = "/Filter/DCT"))))
  refused("/F", loadFour(pdfWith(holding(kind = "/F(other)"))))

block limits:
  let pdf = pdfWith(holding())
  for (limits, name) in {
    "maxObjectStreamObjects": PdfLimits(maxObjectStreamObjects: 1),
    "maxStringBytes": PdfLimits(maxStringBytes: 3),
  }.mapIt((it[1], it[0])):
    var r = openPdf(pdf, limits)
    overLimit(name, r.load(Five))
    overLimit(name, r.lookUp(toPdf(Five)))
  discard loadFour(pdf, PdfLimits(maxObjectStreamObjects: 2))
  # What follows an object can pass a limit that the object itself keeps.
  let beforeString = pdfWith(holding(values = "5             (five)"))
  doAssert loadFour(beforeString, PdfLimits(maxStringBytes: 3)) == toPdf(5)
  let data = flate(Pairs & Values & ' '.repeat(1000))
  let packed = pdfWith(streamOf("/Type/ObjStm/N 2/First 9/Filter/FlateDecode", data))
  discard loadFour(packed, PdfLimits(maxDecodedStreamBytes: 1029))
  var r = openPdf(packed, PdfLimits(maxDecodedStreamBytes: 1028))
  overLimit("maxDecodedStreamBytes", r.load(Four))
  # Met once for all objects of the stream: the data is not unpacked again.
  r.data = ""
  overLimit("maxDecodedStreamBytes", r.load(Five))

func manyObjects(streams, perStream: int): string =
  ## Object streams 1 to `streams`, each with the strings of the objects after them.
  result = Head
  var rows = row('\0', 0, 0)
  for i in 0 ..< streams:
    var pairs, values = ""
    for j in 0 ..< perStream:
      let num = streams + i * perStream + j + 1
      pairs.add $num & " " & $values.len & " "
      values.add "(" & $num & ")\n"
    rows.add row('\1', result.len, 0)
    let dict = "/Type/ObjStm/N " & $perStream & "/First " & $pairs.len & "/Filter/Fl"
    result.add $(i + 1) & " 0 obj\n" & streamOf(dict, flate(pairs & values)) &
      "\nendobj\n"
  for i in 0 ..< streams:
    for j in 0 ..< perStream:
      rows.add row('\2', i + 1, j)
  let start = result.len
  let size = streams * (perStream + 1) + 1
  result.add $size & " 0 obj\n" & streamOf("/Type/XRef/W[1 4 4]/Size " & $size, rows) &
    "\nendobj\nstartxref\n" & $start & "\n%%EOF\n"

func keptBytesOf(r: PdfReader): int =
  r.keptBytes + r.containerBytes

block keptObjectStreams:
  const Streams = 50
  const PerStream = 40
  let pdf = manyObjects(Streams, PerStream)
  let first = int32(Streams + 1)
  # Each is unpacked once: when the first object of each was read, the file is gone.
  var r = openPdf(pdf)
  for i in 0 ..< Streams:
    discard r.load(PdfRef(num: first + int32(i * PerStream)))
  doAssert r.containers.len == Streams
  let data = move(r.data)
  # An order that jumps from one to the next, and that of the file.
  for j in 0 ..< PerStream:
    for i in 0 ..< Streams:
      let num = first + int32(i * PerStream + j)
      doAssert r.load(PdfRef(num: num)) == toPdf($num)
  r.data = data
  let whole = r.keptBytesOf
  doAssert whole > 0
  # With less memory each value is the same, and what is kept stays within the limit.
  # Two object streams just fit in some of the limits, but not beside the objects.
  let one = r.containerBytes div Streams
  let tight = countup(2 * one, 2 * one + 400, 100).toSeq
  for cap in @[0, low(int), 600, 20_000, whole - 1] & tight:
    var small = openPdf(pdf, PdfLimits(maxCachedBytes: cap))
    var held = 0
    for j in 0 ..< PerStream:
      for i in 0 ..< Streams:
        let num = first + int32(i * PerStream + j)
        doAssert small.load(PdfRef(num: num)) == toPdf($num)
        doAssert small.keptBytesOf <= max(0, cap), $small.keptBytesOf & " of " & $cap
        held = max(held, small.containers.len)
    doAssert small.notes.len == 0
    doAssert held > 0 == (cap >= one), $held & " with " & $cap

block correctedTable:
  # Object 8 is not in the table, and the entry of object 9 leads to it. Without a /First
  # the object stream is of no use until object 9 is loaded, which has the file scanned.
  let bodies = @Bodies & @[(3, holding(kind = "", first = "/First 8 0 R")), (8, "9")]
  let whole = pdfOf(bodies, Places)
  let pdf = whole
    .withRow(9, row('\1', whole.find("8 0 obj"), 0))
    .withRow(8, row('\0', 0, 0))
    .replace("/Type/XRef", "/Tipe/XRef") # The scan refuses a file with a stream table.
  var r = openPdf(pdf)
  doAssert r.load(Four).kind == pkNull
  doAssertRaises PdfSyntaxError:
    discard r.load(PdfRef(num: 9))
  doAssert note(nkRebuiltMisplaced, 0) in r.notes, $r.notes
  doAssert r.load(Four) == boxed()

proc qpdf(args: varargs[string]): string =
  let run = execCmdEx(quoteShellCommand(@["qpdf"] & @args), {poUsePath})
  doAssert run.exitCode == 0, run.output
  result = run.output

proc shown(text: string): PdfObject =
  ## Parses what qpdf prints of an object. Of a stream that is the dictionary.
  let start = max(0, text.find("<<", max(0, text.find("Dictionary:"))))
  let source =
    if text.startsWith("Object is stream"):
      text.substr(start)
    else:
      text
  var pos = 0
  result = parseObject(source.toOpenArrayByte(0, source.high), pos)
  if result.kind == pkDict:
    result.dictVal.del("Length")

block sameAsQpdf:
  # A file of the library, whose objects qpdf puts into object streams.
  if findExe("qpdf").len == 0:
    doAssert not (defined(linux) and existsEnv("CI")), "qpdf is not installed"
    echo "skipped: qpdf is not installed"
  else:
    var made = initPdfDocument(title = "Many (pages)")
    for i in 1 .. 60:
      var c: Content
      c.text(20, 20, sfCourier, 12, "Page " & $i)
      made.addPage(PageSize(width: 200, height: 100.5 + float64(i)), c)
    made.finish()
    let source = getTempDir() / "plain.pdf"
    let target = getTempDir() / "packed.pdf"
    writeFile(source, made.take())
    discard qpdf("--object-streams=generate", source, target)
    var r = openPdf(readFile(target))
    let pages = r.readPages
    doAssert pages.pageCount == 60
    for i in 0 ..< 60:
      let box = r.page(pages, i).mediaBox
      doAssert box == PdfBox(right: 200, top: 101.5 + float64(i)), $box
    var packed = 0
    for at in r.refs:
      if r.table.entryOf(at.num).holder > 0:
        inc packed
        doAssert r.load(at) == shown(qpdf("--show-object=" & $at.num, target)), $at
    doAssert packed > 60, $packed
    doAssert r.notes.len == 0, $r.notes
    removeFile(source)
    removeFile(target)
