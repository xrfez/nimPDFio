## Checks the unpacking of streams: which filters run, in what order and with which parameters,
## where the limits hold, and what comes back, with which notes, from faulty data.
##
## Seen failing with one thing at a time removed from `filters.nim`: every refusal in
## `chainOf` and `filterOf`, the filter count, the row size, the output cap, the clamping and
## the wholeness of a number, each note, the second try behind a bad zlib header and its
## search for that header. Without the number
## taken from the reference, a fault is noted for another object. Without the empty-stream
## check, an empty Flate stream is noted. Without passing over a Crypt filter named Identity,
## or one with no name, that filter is refused.

import std/[assertions, options, strutils]
import nimPDFio/[filters, limits, objects, reader]
from nimPDFio/read/unpack import imageFilterOf
from nimDeflate/deflate as zlib import nil
import ./fuzz/[fcodec, ffilters]

const Text = "BT /F1 12 Tf (Layer one) Tj ET\n"

template bytes(text: string): untyped =
  text.toOpenArrayByte(0, text.high)

func toText(data: openArray[byte]): string =
  result = newStringOfCap(data.len)
  for value in data:
    result.add char(value)

func deflate(data: openArray[byte], level: range[0 .. 9] = 6): string =
  zlib.deflate(data, level).toText

func packed(text: string): string =
  deflate(bytes(text))

func streamOf(entries, data: string): string =
  "<<" & entries & "/Length " & $data.len & ">>\nstream\n" & data & "\nendstream"

func pdfOf(bodies: openArray[string]): string =
  ## A file whose objects are `bodies`, numbered from 1.
  result = "%PDF-1.7\n"
  var xref = "0 " & $(bodies.len + 1) & "\n0000000000 65535 f \n"
  for i, body in bodies:
    xref.add align($result.len, 10, '0') & " 00000 n \n"
    result.add $(i + 1) & " 0 obj\n" & body & "\nendobj\n"
  let table = result.len
  result.add "xref\n" & xref & "trailer\n<</Root 1 0 R>>\nstartxref\n" & $table &
    "\n%%EOF\n"

const First = PdfRef(num: 1)

proc unpack(
    entries, data: string, others: openArray[string] = [], limits = PdfLimits()
): string =
  ## Decodes a stream that is object 1, the objects after it being `others`. Once by the
  ## reference alone, and once after `load` has found the object: the bytes and notes agree.
  let pdf = pdfOf(@[streamOf(entries, data)] & @others)
  var byRef = openPdf(pdf, limits)
  var found = openPdf(pdf, limits)
  result = byRef.decoded(First).toText
  discard found.load(First)
  doAssert found.decoded(First).toText == result
  doAssert byRef.notes == found.notes, $byRef.notes & " and " & $found.notes

proc refused(entries: string, others: openArray[string] = [], data = "x"): string =
  ## Returns the feature that both procs refuse the stream for. `data` is not empty, so a
  ## stream of no bytes, which is not refused, does not hide the refusal.
  var r = openPdf(pdfOf(@[streamOf(entries, data)] & @others))
  result = ""
  try:
    discard r.decodedForImage(First)
  except PdfUnsupportedError as error:
    result = error.feature
    doAssert result in error.msg
  doAssertRaises PdfUnsupportedError:
    discard r.decoded(First)

proc limitHit(entries, data: string, limits: PdfLimits): string =
  result = ""
  try:
    discard unpack(entries, data, limits = limits)
  except PdfLimitError as error:
    result = error.limit

func pngUp(text: string, width: int): string =
  ## Rows of `width` bytes, each the difference to the row above, behind filter byte 2.
  result = ""
  for i, c in text:
    if i mod width == 0:
      result.add '\2'
    let above =
      if i < width:
        0
      else:
        ord(text[i - width])
    result.add char((ord(c) - above) and 0xff)

block noFilter:
  doAssert unpack("", Text) == Text
  doAssert unpack("", "") == ""
  doAssert unpack("/Filter null", Text) == Text
  doAssert unpack("/Filter []", Text) == Text
  doAssert unpack("/F null", Text) == Text

block oneFilter:
  for entry in ["/FlateDecode", "/Fl", "[/FlateDecode]", "[/Fl]"]:
    doAssert unpack("/Filter " & entry, packed(Text)) == Text, entry
  for entry in ["/ASCIIHexDecode", "/AHx"]:
    doAssert unpack("/Filter " & entry, hexEncoded(Text)) == Text, entry
  for entry in ["/ASCII85Decode", "/A85"]:
    doAssert unpack("/Filter " & entry, ascii85Encoded(Text)) == Text, entry
  for entry in ["/RunLengthDecode", "/RL"]:
    doAssert unpack("/Filter " & entry, runLengthEncoded(Text)) == Text, entry
  doAssert unpack("/Filter /Fl", packed("")) == ""

block severalFilters:
  let twice = ascii85Encoded(packed(Text))
  doAssert unpack("/Filter [/ASCII85Decode /FlateDecode]", twice) == Text
  let thrice = hexEncoded(runLengthEncoded(packed(Text)))
  doAssert unpack("/Filter [/AHx /RL /Fl]", thrice) == Text

block references:
  # Fails without `resolve` on the value, on an array's element, on the parameters or on one
  # of their numbers.
  doAssert unpack("/Filter 2 0 R", packed(Text), ["/FlateDecode"]) == Text
  doAssert unpack(
    "/Filter 2 0 R", hexEncoded(packed(Text)), ["[/AHx 3 0 R]", "4 0 R", "/Fl"]
  ) == Text
  let rows = packed(pngUp("abcdefgh", 4))
  doAssert unpack(
    "/Filter /Fl /DecodeParms 2 0 R", rows, ["<</Predictor 3 0 R/Columns 4>>", "12"]
  ) == "abcdefgh"
  doAssert unpack(
    "/Filter [/Fl] /DecodeParms [2 0 R]", rows, ["<</Predictor 12/Columns 4>>"]
  ) == "abcdefgh"

block predictors:
  let rows = packed(pngUp("abcdefgh", 4))
  const Parms = "<</Predictor 12/Columns 4>>"
  for entry in ["/DecodeParms " & Parms, "/DP " & Parms, "/DecodeParms [" & Parms & "]"]:
    doAssert unpack("/Filter /FlateDecode " & entry, rows) == "abcdefgh", entry
    doAssert unpack("/Filter [/FlateDecode] " & entry, rows) == "abcdefgh", entry
  # Two bytes a pixel, each the difference to the pixel on the left.
  doAssert unpack(
    "/Filter /Fl /DecodeParms <</Predictor 2/Colors 2/Columns 2>>",
    packed("ab\1\1cd\2\2"),
  ) == "abbccdef"
  # Four bits a sample: 1, +1, +1, +1.
  doAssert unpack(
    "/Filter /Fl /DecodeParms <</Predictor 2/BitsPerComponent 4/Columns 4>>",
    packed("\x11\x11"),
  ) == "\x12\x34"
  doAssert unpack("/Filter /Fl /DecodeParms <</Predictor 1/Columns 4>>", rows) ==
    pngUp("abcdefgh", 4)
  doAssert unpack("/Filter /Fl /DecodeParms null", rows) == pngUp("abcdefgh", 4)
  # A whole number written as a real one.
  doAssert unpack("/Filter /Fl /DecodeParms <</Predictor 12.0/Columns 4.0>>", rows) ==
    "abcdefgh"

block parmsByPosition:
  # Fails when the parameters of the first entry are given to every filter.
  let inner = packed(pngUp("abcdefgh", 4))
  const Parms = "<</Predictor 12/Columns 4>>"
  doAssert unpack(
    "/Filter [/A85 /Fl] /DecodeParms [null " & Parms & "]", ascii85Encoded(inner)
  ) == "abcdefgh"
  doAssert unpack("/Filter [/Fl /Fl] /DecodeParms [null " & Parms & "]", packed(inner)) ==
    "abcdefgh"
  let outer = packed(pngUp(packed("abcdefgh"), 4))
  doAssert unpack("/Filter [/Fl /Fl] /DecodeParms [" & Parms & "]", outer) == "abcdefgh"

block imageLast:
  const Jpeg = "\xff\xd8 not really \xff\xd9"
  for (name, kind) in {
    "DCTDecode": fkDct,
    "DCT": fkDct,
    "JPXDecode": fkJpx,
    "CCITTFaxDecode": fkCcitt,
    "CCF": fkCcitt,
    "JBIG2Decode": fkJbig2,
  }:
    var r = openPdf(
      pdfOf(
        [
          streamOf("/Filter /" & name & "/DecodeParms <</K -1>>", Jpeg),
          streamOf(
            "/Filter [/Fl /" & name & "]/DecodeParms [null <</K 4>>]", packed(Jpeg)
          ),
        ]
      )
    )
    for num, k in [-1'i64, 4]:
      let at = PdfRef(num: int32(num + 1))
      let image = r.decodedForImage(at)
      doAssert image.data.toText == Jpeg
      doAssert image.imageFilter == some(kind)
      doAssert image.imageParms["K"].intVal == k
      try:
        discard r.decoded(at)
        doAssert false, "decoded returned the packed data of an image"
      except PdfUnsupportedError as error:
        doAssert error.feature == $kind
    doAssert r.notes.len == 0
  var plain = openPdf(pdfOf([streamOf("/Filter /Fl/DP <</K 1>>", packed(Text))]))
  let image = plain.decodedForImage(First)
  doAssert image.data.toText == Text
  doAssert image.imageFilter.isNone and image.imageParms.len == 0

block unsupported:
  doAssert refused("/Filter /LZWDecode") == "LZWDecode"
  doAssert refused("/Filter [/A85 /LZW]") == "LZWDecode"
  doAssert refused("/Filter [/DCTDecode /FlateDecode]") == "DCTDecode"
  doAssert refused("/Filter [/DCT /JPXDecode]") == "DCTDecode"
  doAssert refused("/Filter /FooDecode") == "FooDecode"
  doAssert refused("/Filter /flatedecode") == "flatedecode"
  doAssert refused("/Filter 7") == "filter"
  doAssert refused("/Filter [/Fl null]") == "filter"
  # A filter that is lost is not a stream without one.
  doAssert refused("/Filter 9 0 R") == "filter"
  doAssert refused("/F (other.bin)") == "/F"
  doAssert refused("/F 2 0 R/FFilter /Fl", ["<</F (other.bin)>>"]) == "/F"

block unknownPredictor:
  for number in ["3", "-1", "16", "/Up", "12.5", "9 0 R"]:
    var r = openPdf(
      pdfOf(
        [
          streamOf(
            "/Filter /Fl/DecodeParms <</Predictor " & number & ">>", packed(Text)
          )
        ]
      )
    )
    try:
      discard r.decoded(First)
      doAssert false, number
    except PdfUnsupportedError as error:
      doAssert error.feature.startsWith("predictor "), error.feature

block noStream:
  var r = openPdf(pdfOf(["<</Length 3>>", "3 0 R", streamOf("", "abc")]))
  for at in [PdfRef(num: 1), PdfRef(num: 9), PdfRef(num: 0)]:
    doAssertRaises PdfValueError:
      discard r.decoded(at)
    doAssertRaises PdfValueError:
      discard r.decodedForImage(at)
  doAssert r.decoded(PdfRef(num: 2)).toText == "abc"
  doAssert r.decodedForImage(PdfRef(num: 2)).data.toText == "abc"

block filterCount:
  let limits = PdfLimits(maxFilters: 2)
  let twice = hexEncoded(hexEncoded(Text))
  doAssert unpack("/Filter [/AHx /AHx]", twice, limits = limits) == Text
  doAssert limitHit("/Filter [/AHx /AHx /AHx]", hexEncoded(twice), limits) ==
    "maxFilters"
  doAssert limitHit("/Filter [" & "/AHx ".repeat(9) & "]", "x", PdfLimits()) ==
    "maxFilters"

block outputSize:
  # Fails when a step is given no cap or the cap of another step.
  let zeros = '\0'.repeat(1000)
  let limits = PdfLimits(maxDecodedStreamBytes: 1000)
  let less = PdfLimits(maxDecodedStreamBytes: 999)
  let steps = {
    "/AHx": hexEncoded(zeros),
    "/A85": ascii85Encoded(zeros),
    "/RL": runLengthEncoded(zeros),
    "/Fl": packed(zeros),
  }
  for (name, data) in steps:
    doAssert unpack("/Filter " & name, data, limits = limits) == zeros
    doAssert limitHit("/Filter " & name, data, less) == "maxDecodedStreamBytes", name
    # The large output lies between two small ones: ">" ends hexadecimal digits at once.
    let digits = ">" & '0'.repeat(999)
    let inner = {
      "/AHx": hexEncoded(digits),
      "/A85": ascii85Encoded(digits),
      "/RL": runLengthEncoded(digits),
      "/Fl": packed(digits),
    }
    for (first, middle) in inner:
      if first == name:
        let chain = "/Filter [" & first & " /AHx]"
        doAssert unpack(chain, middle, limits = limits) == ""
        doAssert limitHit(chain, middle, less) == "maxDecodedStreamBytes", first
  for cap in [0, -1]:
    let none = PdfLimits(maxDecodedStreamBytes: cap)
    doAssert limitHit("/Filter /Fl", packed("a"), none) == "maxDecodedStreamBytes"
    doAssert limitHit("/Filter /AHx", "61>", none) == "maxDecodedStreamBytes"

block rowSize:
  let limits = PdfLimits(maxPredictorRowBytes: 8)
  const Claim = "/Filter /Fl/DecodeParms <</Predictor $1/Colors $2/Columns $3>>"
  let row = packed("\0abcdefgh")
  doAssert unpack(Claim % ["10", "2", "4"], row, limits = limits) == "abcdefgh"
  for (colors, columns) in {"3": "3", "1": "9", "2147483647": "99999999999999999999"}:
    for predictor in ["2", "15"]:
      doAssert limitHit(Claim % [predictor, colors, columns], row, limits) ==
        "maxPredictorRowBytes"
  # Without prediction the layout is of no interest.
  doAssert unpack(Claim % ["1", "9", "9"], packed(Text), limits = limits) == Text

proc notes(
    entries, data, expected: string,
    faults: openArray[PdfNoteKind],
    others: openArray[string] = [],
) =
  ## Object 2 is the stream, so that a note about object 1 or about none is noticed.
  ## Once the object is decoded from the reference alone, and once after `load` found it.
  let pdf = pdfOf(@["null", streamOf(entries, data)] & @others)
  let at = PdfRef(num: 2)
  for found in [false, true]:
    var r = openPdf(pdf)
    if found:
      discard r.load(at)
    for pass in 1 .. 2:
      let got = r.decoded(at).toText
      doAssert got == expected, entries & " gave " & escape(got)
    var wanted: seq[PdfNote] = @[]
    for fault in faults:
      wanted.add PdfNote(what: fault, num: 2)
    doAssert r.notes == wanted, entries & " noted " & $r.notes

func without(data: string, count: int): string =
  data.substr(0, data.high - count)

block cutData:
  # Stored, so that the bytes before the cut are known: a header of 2 and one of 5 bytes, the
  # text, a checksum of 4.
  let whole = deflate(bytes(Text), 0)
  doAssert whole.len == Text.len + 11
  notes("/Filter /Fl", whole.without(5), Text.without(1), [nkDataCut])
  notes("/Filter /Fl", whole.without(14), Text.without(10), [nkDataCut])
  notes("/Filter /Fl", "x", "", [nkDataCut])
  notes("/Filter /Fl", "x\x9c", "", [nkDataCut])
  notes("/Filter /AHx", "6162", "ab", [nkDataCut])
  notes("/Filter /A85", ascii85Encoded("abcdefgh").without(2), "abcdefgh", [nkDataCut])
  notes("/Filter /RL", "\4abc", "abc", [nkDataCut])

block damagedData:
  # The second stored block's length does not match its complement.
  let first = deflate(bytes(Text), 0).without(4)
  var damaged = first & "\1\5\0\0\0hello"
  damaged[2] = '\0' # the first block is no longer the last
  notes("/Filter /Fl", damaged, Text, [nkDataDamaged])
  notes("/Filter /AHx", "6162?63>", "ab", [nkDataDamaged])
  notes(
    "/Filter /A85",
    ascii85Encoded("abcd").without(2) & "\x7f~>",
    "abcd",
    [nkDataDamaged],
  )

block faultAtEachStep:
  # Fails when a step is not run on what a faulty one before it gave.
  let inner = deflate(bytes("abcdefgh"), 0)
  notes("/Filter [/AHx /Fl]", hexEncoded(inner).without(1), "abcdefgh", [nkDataCut])
  notes("/Filter [/AHx /Fl]", hexEncoded(inner.without(6)), "abcdef", [nkDataCut])
  notes(
    "/Filter [/AHx /Fl]",
    hexEncoded(inner.without(6)).without(1) & "?",
    "abcdef",
    [nkDataCut, nkDataDamaged],
  )
  const Parms = "/DecodeParms <</Predictor 12/Columns 4>>"
  let rows = deflate(bytes(pngUp("abcdefgh", 4)), 0)
  notes("/Filter /Fl" & Parms, rows.without(6), "abcdef", [nkDataCut])
  # A last row that is short in whole Flate data, and a row with an unknown filter.
  notes("/Filter /Fl" & Parms, packed("\2abcd\0ef"), "abcdef", [nkDataCut])
  notes("/Filter /Fl" & Parms, packed("\0abcd\7efgh"), "abcd", [nkDataDamaged])
  # A row that cannot be. Two negative sizes are no large row.
  for layout in [
    "/Colors 0", "/Columns -4/Colors -999999999", "/BitsPerComponent 7", "/Columns /X"
  ]:
    notes(
      "/Filter /Fl/DecodeParms <</Predictor 12" & layout & ">>",
      rows,
      "",
      [nkDataDamaged],
    )

block imageAfterFault:
  let pdf = pdfOf([streamOf("/Filter [/AHx /DCT]", "6162")])
  var r = openPdf(pdf)
  let image = r.decodedForImage(First)
  doAssert image.data.toText == "ab" and image.imageFilter == some(fkDct)
  doAssert r.notes == @[PdfNote(what: nkDataCut, num: 1)]

block zlibFrame:
  let whole = packed(Text)
  let raw = whole.substr(2).without(4)
  var wrongSum = whole
  wrongSum[^1] = char(ord(wrongSum[^1]) xor 1)
  var wrongHeader = whole
  wrongHeader[1] = '\0'
  notes("/Filter /Fl", whole & "\r\n", Text, [])
  notes("/Filter /Fl", whole & "garbage", Text, [])
  notes("/Filter /Fl", raw, Text, [nkFlateFrame])
  notes("/Filter /Fl", wrongSum, Text, [nkFlateFrame])
  notes("/Filter /Fl", wrongHeader, Text, [nkFlateFrame])
  for missing in 1 .. 4:
    notes("/Filter /Fl", whole.without(missing), Text, [nkFlateFrame])
  # The method's four bits alone make no header: this is raw data whose window size is off.
  notes("/Filter /Fl", "\x88\x1c" & raw, "", [nkDataDamaged])
  # One byte, of a block type that does not exist, is damaged and not cut.
  notes("/Filter /Fl", "\6", "", [nkDataDamaged])
  # A wrong header on cut data: the cut alone is noted.
  notes("/Filter /Fl", wrongHeader.without(10), Text.without(5), [nkDataCut])
  # A header that asks for a preset dictionary, its check bits right.
  notes("/Filter /Fl", "\x78\xbb" & whole.substr(2), Text, [nkFlateFrame])

block mendedParms:
  let rows = packed(pngUp("abcdefgh", 4))
  const Parms = "<</Predictor 12/Columns 4>>"
  notes(
    "/Filter /Fl/DecodeParms <</Predictor 0/Columns 4>>",
    packed(Text),
    Text,
    [nkPredictorZero],
  )
  notes(
    "/Filter [/AHx /Fl]/DecodeParms " & Parms,
    hexEncoded(rows),
    "abcdefgh",
    [nkDecodeParms],
  )
  for entry in ["7", "9 0 R", "[7]", "[9 0 R]"]:
    notes("/Filter /Fl/DecodeParms " & entry, packed(Text), Text, [nkDecodeParms])
  notes("/Filter /Fl/DecodeParms 3 0 R", packed(Text), Text, [nkDecodeParms], ["null"])
  notes("/Filter /Fl/DecodeParms [null 7]", packed(Text), Text, [])
  notes("/DecodeParms 7", Text, Text, [])

block numbers:
  # Two streams with the same ends. Loading the second must not make a note about the
  # first name the second. Object 4 is a reference to object 3: the note names the stream.
  let ends = "61".repeat(40)
  let pdf = pdfOf(
    [
      streamOf("/Filter /AHx", ends & "62" & ends),
      streamOf("/Filter /AHx", ends & "63" & ends),
      streamOf("/Filter /AHx", "6162"),
      "3 0 R",
    ]
  )
  var r = openPdf(pdf)
  discard r.load(PdfRef(num: 2))
  discard r.load(First)
  discard r.decoded(PdfRef(num: 2))
  doAssert r.notes == @[PdfNote(what: nkDataCut, num: 2)]
  discard r.decoded(First)
  discard r.decoded(PdfRef(num: 4))
  doAssert r.notes ==
    @[
      PdfNote(what: nkDataCut, num: 2),
      PdfNote(what: nkDataCut, num: 1),
      PdfNote(what: nkDataCut, num: 3),
    ]
  let image = r.decodedForImage(PdfRef(num: 2))
  doAssert image.data.len > 0 and image.imageFilter.isNone
  doAssert r.notes.len == 3

block fuzzTwin:
  for seed in filterSeeds():
    checkFilters(seed)
    for i in 0 ..< seed.len:
      checkFilters(seed.substr(0, i))
      var changed = seed
      changed[i] = char(ord(changed[i]) xor (1 shl (i mod 8)))
      checkFilters(changed)

block emptyStream:
  ## Seen failing: an empty Flate stream noted a fault, and two of them made unpacking
  ## the loaded first object note object 2.
  for entries in [
    "", "/Filter /Fl", "/Filter /LZWDecode",
    "/Filter /Crypt /DecodeParms <</Name /StdCF>>", "/Filter [/AHx /Fl]",
  ]:
    var r = openPdf(pdfOf([streamOf(entries, "")]))
    doAssert r.decoded(First).len == 0, entries
    let image = r.decodedForImage(First)
    doAssert image.data.len == 0 and image.imageFilter.isNone, entries
    doAssert r.notes.len == 0, entries & " noted " & $r.notes
  var both = openPdf(pdfOf([streamOf("/Filter /Fl", ""), streamOf("/Filter /Fl", "")]))
  discard both.load(First)
  discard both.load(PdfRef(num: 2))
  doAssert both.decoded(First).len == 0
  doAssert both.decodedForImage(PdfRef(num: 2)).data.len == 0
  doAssert both.notes.len == 0, "empty streams noted " & $both.notes
  doAssert refused("/F (other.bin)", data = "") == "/F"

block sizeHints:
  ## Seen failing: a hint of the largest number overflowed where a PNG row adds its byte.
  ## A hint, right or wrong, changes no byte and no note.
  const Rows = "\x02abc\x02\x01\x01\x01" # Two rows of three, each on the one above.
  for (entries, data, wanted) in [
    ("/Filter /Fl", packed(Text), Text),
    ("/Filter /Fl /DecodeParms <</Predictor 12 /Columns 3>>", packed(Rows), "abcbcd"),
    ("/Filter [/Fl /Fl]", packed(packed(Text)), Text),
  ]:
    for hint in [0, 1, wanted.len, 3 * wanted.len, high(int)]:
      var r = openPdf(pdfOf([streamOf(entries, data)]))
      let image = r.decodedForImage(First, hint)
      doAssert image.data.toText == wanted, entries & " with " & $hint
      doAssert r.notes.len == 0, entries & " with " & $hint & " noted " & $r.notes

block imageFilterBeforeUnpacking:
  var r = openPdf(
    pdfOf(
      [
        streamOf("/Filter [/Fl /DCT]", "x"),
        streamOf("/Filter /Fl", "x"),
        streamOf("", "x"),
        streamOf("/Filter /LZWDecode", "x"),
      ]
    )
  )
  proc named(num: int): Option[FilterKind] =
    r.imageFilterOf(r.load(PdfRef(num: int32(num))).streamDict)

  doAssert named(1) == some(fkDct) and named(2).isNone and named(3).isNone
  doAssert r.notes.len == 0, "noted without unpacking: " & $r.notes
  doAssertRaises(PdfUnsupportedError):
    discard named(4)

block cryptIdentity:
  ## Seen failing: /Crypt named /Identity, and /Crypt with no name, were refused.
  doAssert unpack("/Filter /Crypt", Text) == Text
  doAssert unpack("/Filter /Crypt /DecodeParms <</Name /Identity>>", Text) == Text
  doAssert unpack("/Filter [/Crypt /Fl]", packed(Text)) == Text
  doAssert unpack(
    "/Filter [/Crypt /Fl] /DecodeParms [<</Name /Identity>> null]", packed(Text)
  ) == Text
  doAssert unpack("/Filter [/Crypt /AHx]", hexEncoded(Text)) == Text
  doAssert unpack(
    "/Filter [/AHx /Crypt] /DecodeParms [null <</Name /Identity>>]", hexEncoded(Text)
  ) == Text
  doAssert unpack("/Filter /Crypt /DecodeParms <</Name 2 0 R>>", Text, ["/Identity"]) ==
    Text
  var plain = openPdf(pdfOf([streamOf("/Filter /Crypt", Text)]))
  let passed = plain.decodedForImage(First)
  doAssert passed.data.toText == Text and passed.imageFilter.isNone
  doAssert plain.notes.len == 0
  const Jpeg = "\xff\xd8 not really \xff\xd9"
  var around = openPdf(
    pdfOf(
      [
        streamOf("/Filter [/Crypt /DCT] /DecodeParms [<</Name /Identity>> null]", Jpeg),
        streamOf("/Filter [/DCT /Crypt]", Jpeg),
      ]
    )
  )
  for num in [1'i32, 2]:
    let image = around.decodedForImage(PdfRef(num: num))
    doAssert image.data.toText == Jpeg and image.imageFilter == some(fkDct)
    doAssertRaises PdfUnsupportedError:
      discard around.decoded(PdfRef(num: num))
  doAssert around.notes.len == 0
  doAssert refused("/Filter /Crypt /DecodeParms <</Name /StdCF>>") == "StdCF"
  doAssert refused("/Filter [/Crypt /Fl] /DecodeParms [<</Name /StdCF>> null]") ==
    "StdCF"
  doAssert refused("/Filter /Crypt /DecodeParms <</Name 7>>") == "Crypt"
  doAssert refused("/Filter /Crypt /DecodeParms <</Name /identity>>") == "identity"
  doAssert refused(
    "/Filter [/DCT /Crypt /Fl] /DecodeParms [null <</Name /Identity>> null]"
  ) == "DCTDecode"
