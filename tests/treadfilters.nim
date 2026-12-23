## Checks the unpacking of streams: which filters run, in what order and with which parameters,
## where the limits hold, and what comes back, with which notes, from faulty data.
##
## Seen failing with one thing at a time removed from `filters.nim`: every refusal in
## `chainOf` and `filterOf`, the filter count, the row size, the output cap, the clamping and
## the wholeness of a number, each note, the search for a zlib header, the checks of its
## check bits and of the checksum, and the bounds before reading either. Without the
## comparison in `numberOf` a fault is noted for another object with a similar stream.

import std/[assertions, options, strutils]
import nimPDFio/[filters, limits, objects, reader]
import nimPDFio/codecs/deflate
import ./fuzz/[fcodec, ffilters]

const Text = "BT /F1 12 Tf (Layer one) Tj ET\n"

template bytes(text: string): untyped =
  text.toOpenArrayByte(0, text.high)

func toText(data: openArray[byte]): string =
  result = newStringOfCap(data.len)
  for value in data:
    result.add char(value)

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
  ## Decodes a stream that is object 1, the objects after it being `others`. The stream is
  ## given once as a reference and once as a value, which must not matter.
  let pdf = pdfOf(@[streamOf(entries, data)] & @others)
  var byRef = openPdf(pdf, limits)
  var byValue = openPdf(pdf, limits)
  result = byRef.decoded(toPdf(First)).toText
  doAssert byValue.decoded(byValue.load(First)).toText == result
  doAssert byRef.notes == byValue.notes, $byRef.notes & " and " & $byValue.notes

proc refused(entries: string, others: openArray[string] = []): string =
  ## Returns the feature that both procs refuse the stream for.
  var r = openPdf(pdfOf(@[streamOf(entries, "")] & @others))
  result = ""
  try:
    discard r.decodedForImage(toPdf(First))
  except PdfUnsupportedError as error:
    result = error.feature
    doAssert result in error.msg
  doAssertRaises PdfUnsupportedError:
    discard r.decoded(toPdf(First))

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
      let at = toPdf(PdfRef(num: int32(num + 1)))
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
  let image = plain.decodedForImage(toPdf(First))
  doAssert image.data.toText == Text
  doAssert image.imageFilter.isNone and image.imageParms.len == 0

block unsupported:
  doAssert refused("/Filter /LZWDecode") == "LZWDecode"
  doAssert refused("/Filter [/A85 /LZW]") == "LZWDecode"
  doAssert refused("/Filter [/Crypt /FlateDecode]") == "Crypt"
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
      discard r.decoded(toPdf(First))
      doAssert false, number
    except PdfUnsupportedError as error:
      doAssert error.feature.startsWith("predictor "), error.feature

block noStream:
  var r = openPdf(pdfOf(["<</Length 3>>", "3 0 R", streamOf("", "abc")]))
  for value in [toPdf(), toPdf(1), toPdf(First), toPdf(PdfRef(num: 9))]:
    doAssertRaises PdfValueError:
      discard r.decoded(value)
    doAssertRaises PdfValueError:
      discard r.decodedForImage(value)
  doAssert r.decoded(toPdf(PdfRef(num: 2))).toText == "abc"

block filterCount:
  let limits = PdfLimits(maxFilters: 2)
  let twice = hexEncoded(hexEncoded(Text))
  doAssert unpack("/Filter [/AHx /AHx]", twice, limits = limits) == Text
  doAssert limitHit("/Filter [/AHx /AHx /AHx]", hexEncoded(twice), limits) ==
    "maxFilters"
  doAssert limitHit("/Filter [" & "/AHx ".repeat(9) & "]", "", PdfLimits()) ==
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
  let pdf = pdfOf(@["null", streamOf(entries, data)] & @others)
  let at = PdfRef(num: 2)
  for byValue in [false, true]:
    var r = openPdf(pdf)
    let stream =
      if byValue:
        r.load(at)
      else:
        toPdf(at)
    for pass in 1 .. 2:
      let got = r.decoded(stream).toText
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
  notes("/Filter /Fl", "", "", [nkDataCut])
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
  let image = r.decodedForImage(toPdf(First))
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
  # Two streams of one length and with the same first and last 64 bytes: the one that was
  # loaded first is no longer known, and must not be taken for the other.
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
  let first = r.load(First)
  let second = r.load(PdfRef(num: 2))
  let third = r.load(PdfRef(num: 3))
  doAssert r.numberOf(third.streamData) == 3
  doAssert r.numberOf(second.streamData) == 2
  doAssert r.numberOf(first.streamData) == 0
  doAssert r.numberOf("never loaded") == 0
  # A reference always leads to the right number.
  discard r.decoded(toPdf(First))
  discard r.decoded(toPdf(PdfRef(num: 4)))
  doAssert r.notes ==
    @[PdfNote(what: nkDataCut, num: 1), PdfNote(what: nkDataCut, num: 3)]
  var own = openPdf(pdf)
  discard own.decoded(toPdf(initPdfDict(@{"Filter": toPdf(PdfName("AHx"))}), "61"))
  doAssert own.notes == @[PdfNote(what: nkDataCut, num: 0)]

block fuzzTwin:
  for seed in filterSeeds():
    checkFilters(seed)
    for i in 0 ..< seed.len:
      checkFilters(seed.substr(0, i))
      var changed = seed
      changed[i] = char(ord(changed[i]) xor (1 shl (i mod 8)))
      checkFilters(changed)
