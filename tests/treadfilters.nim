## Checks the unpacking of streams: which filters run, in what order, with which parameters,
## and where the limits hold.
##
## Seen failing, one thing removed from `filters.nim` at a time: see each block's comment.

import std/[assertions, options, strutils]
import nimPDFio/[filters, limits, objects, reader]
import nimPDFio/codecs/deflate
import ./fuzz/fcodec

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
