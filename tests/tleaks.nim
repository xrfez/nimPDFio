## Nothing stays in memory when the reading of a value ends early, by an error or because
## another value takes its place, and the caller goes on.
##
## Nim 2.4.2 loses what a call had put into its result when the call stands in the condition
## of a `while` and raises. `readTable` in xref.nim held such a call: with `nextToken` back in
## the condition of its loop, tokensOfTheTable fails.
##
## It also keeps the error that an `except` branch handles for good when a routine called there
## raises. With `rebuildTable` called in the branches of `openPdf`, scanRefused fails, and with
## `readHeader` called again in the branch of `findBody`, entryThatStaysWrong does.
##
## Nor does it free what `result` holds already when `return value` gives another value, or the
## copied key of `table[key] = value` when the call for the value raises. Each was put back
## alone: with `return found` in `findByType` of doc/catalog.nim, catalogAfterAnother fails;
## with `return @[]` in `initColorKey` of paint/images.nim, keyThatHidesNothing; with the call
## in the assignment of `stateChange`, `placed` or `font` of draw/resources.nim,
## resourceBeyondALimit, which names the kind of resource.
##
## The other blocks passed before these were mended, and guard the other places where a value
## breaks off.
##
## With `-d:useMalloc`, as under AddressSanitizer, `getOccupiedMem` is always 0: there the
## numbers here prove nothing, and only the sanitizer's own search for leaks does.

import std/[assertions, strutils]
import nimPDFio/[lexer, limits, objects, parser, reader, textstring, xref]
import nimPDFio/codecs/[ascii, lzw, predictor, runlength]
import nimPDFio/crypto/der
import nimPDFio/doc/catalog
import nimPDFio/draw/[resources, spaces]
import nimPDFio/fonts/[cff, cmap, sfnt, type1]
import nimPDFio/images/[png, raw]
import nimPDFio/paint/[calculator, color, images]
import nimPDFio/read/xrefstream
import ./fuzz/fopen
from ./fuzz/fdocpages import fileOf

const
  Rounds = 200
  Long = repeat("ab", 200)
    ## Long enough that what is lost of it cannot be taken for the memory of an error.

proc grownBy(action: proc()): int =
  ## The bytes in use that `Rounds` calls of `action` leave behind.
  for _ in 1 .. 10:
    # What is allocated once, and the last error, which stays.
    action()
  # Cycles wait for the collector and are not lost.
  GC_fullCollect()
  let before = getOccupiedMem()
  for _ in 1 .. Rounds:
    action()
  GC_fullCollect()
  result = getOccupiedMem() - before

proc leavesNothing(name: string, action: proc()) =
  let grown = grownBy(action)
  doAssert grown < Rounds, name & " left " & $grown & " bytes"

template keepsNothing(name: string, body: untyped) =
  ## `body` must raise a PDF error each time, and leave less than a byte a time.
  block:
    proc refused() =
      var isRefused = false
      try:
        body
      except PdfError:
        isRefused = true
      doAssert isRefused, name & " was not refused"

    leavesNothing(name, refused)

proc parsed(text: string): PdfObject =
  var pos = 0
  result = parseObject(text.toOpenArrayByte(0, text.high), pos)

func tableWith(rows: string): string =
  ## A file with one object, whose table holds `rows`.
  const Body = "%PDF-1.4\n1 0 obj\n(one)\nendobj\n"
  Body & "xref\n" & rows & "\nstartxref\n" & $Body.len & "\n%%EOF\n"

const
  Row = "0 1\n0000000000 65535 f \n"
  BrokenTokens = ["(" & Long, "<" & Long & "x", "/" & Long.repeat(4), "/a#", "1" & Long]

when not defined(useMalloc):
  block memoryIsCounted:
    let held = newString(Rounds)
    doAssert getOccupiedMem() > held.high, "this build does not count its memory"

block tokensOfTheTable:
  for token in BrokenTokens:
    for rows in [token, Row & token, Row & "trailer\n" & token]:
      let file = tableWith(rows)
      keepsNothing("the table of " & rows.substr(0, 40)):
        discard readXref(file)

block openedAllTheSame:
  # The scan finds the object. The error of the table stops in the reader.
  for token in BrokenTokens:
    let file = tableWith(Row & token)
    leavesNothing(token.substr(0, 9)) do():
      var r = openPdf(file)
      doAssert r.load(PdfRef(num: 1)) == toPdf("one")

block scanRefused:
  # The table cannot be read, and the scan raises an error of its own, or finds nothing.
  const Broken = "xref\n(x\n"
  for (name, body) in {
    "an object number above the limit": "99999999 0 obj\n(one)\nendobj\n",
    "an object stream": "1 0 obj\n<</Type/ObjStm>>stream\n\nendstream\nendobj\n",
    "no object": "",
  }:
    let file = "%PDF-1.5\n" & body & Broken
    keepsNothing("a file with " & name):
      discard openPdf(file)
  # The same when it is a limit that stops the reading of the table.
  const
    Body = "%PDF-1.5\n99999999 0 obj\n(one)\nendobj\n"
    File = Body & "xref\n/abc\nstartxref\n" & $Body.len & "\n%%EOF\n"
    Short = PdfLimits(maxNameBytes: 2)
  doAssertRaises PdfLimitError:
    discard readXref(File, Short)
  keepsNothing("a file whose table and scan pass a limit"):
    discard openPdf(File, Short)

block entryThatStaysWrong:
  # The scan meets a number above the limit, so that it corrects nothing.
  const
    Body = "%PDF-1.4\n99999999 0 obj\n(one)\nendobj\n"
    File =
      Body & "xref\n1 1\n0000000003 00000 n \ntrailer\n<</Size 2>>\nstartxref\n" &
      $Body.len & "\n%%EOF\n"
  var r = openPdf(File)
  keepsNothing("an object that is not where its entry says"):
    discard r.load(PdfRef(num: 1))

block seedsCutShort:
  # Each small file cut at up to ten lengths, evenly spread, opened and all its objects
  # loaded.
  for seed in openSeeds():
    leavesNothing("a cut file") do():
      var size = 0
      while size < seed.len:
        checkOpen(seed.substr(0, size))
        size += seed.len div 10 + 1

block signAfterAnObject:
  # The object is read whole, and then the token after it breaks off or is a stray one.
  const Id = PdfRef(num: 1)
  for tail in ["(" & Long, "<" & Long & "x", "/a#", ")", "2 0 R]"]:
    let
      whole = "<</A(" & Long & ")>>" & tail
      file = fileOf([whole, "<</Length 1 0 R>>stream\nabc\nendstream"])
    for limits in [PdfLimits(), PdfLimits(maxCachedBytes: 0)]:
      proc read(what: string, action: proc(r: var PdfReader)) =
        leavesNothing(what & " before " & tail.substr(0, 9)) do():
          var r = openPdf(file, limits)
          try:
            r.action()
          except PdfSyntaxError:
            discard

      read("load") do(r: var PdfReader):
        discard r.load(Id)
      read("lookUp") do(r: var PdfReader):
        discard r.lookUp(toPdf(Id))
      read("resolve") do(r: var PdfReader):
        discard r.resolve(toPdf(Id))
      read("streamPlace") do(r: var PdfReader):
        discard r.streamPlace(Id)
      read("the length of a stream") do(r: var PdfReader):
        discard r.load(PdfRef(num: 2))
      read("the search for the catalog") do(r: var PdfReader):
        discard r.catalog

block catalogAfterAnother:
  # The trailer leads to no catalog. The search goes from the last object to the first, and
  # one whose pages are found takes the place of one without.
  const File = fileOf(
    [
      "null", "<</Kids[]/Count 0>>", "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Catalog/Pages 9 0 R>>",
    ]
  )
  leavesNothing("the search for the catalog") do():
    var r = openPdf(File)
    doAssert r.catalog.id.num == 3

block resourceBeyondALimit:
  # The name is new, and what it stands for leads to more values than a page may have.
  const
    Limits = PdfLimits(maxResourceValues: 20)
    Bodies =
      ["[" & repeat("0 ", 40) & "]", "<</Subtype 1 0 R/Length 0>>stream\n\nendstream"]
  let
    file = fileOf(Bodies)
    name = repeat("ab", Rounds) # Made at run time, as a constant is never copied.
  proc entry(kind, value: string): PdfDict =
    var names = PdfDict()
    names[name] = parsed(value)
    result = PdfDict()
    result[kind] = toPdf(names)

  template refuses(kind, value: string, body: untyped) =
    let dict = entry(kind, value)
    keepsNothing(kind):
      var
        r {.inject.} = openPdf(file, Limits)
        res {.inject.} = initResources(dict)
      body

  refuses("ExtGState", "<</LW 1 0 R>>"):
    discard res.stateChange(r, name)
  refuses("ColorSpace", "1 0 R"):
    discard res.readSpace(r, toPdf(PdfName(name)))
  refuses("XObject", "2 0 R"):
    discard res.placed(r, name)
  refuses("Font", "1 0 R"):
    var fonts = initPageFonts(Limits)
    discard res.font(r, fonts, name)

block keyThatHidesNothing:
  # The ranges gathered so far are given up for an empty answer, without an error.
  leavesNothing("a colour key") do():
    # The lowest green is above the highest, so that no pixel is left out.
    let raw = RawImage(
      width: 1,
      height: 1,
      components: 3,
      bitsPerComponent: 8,
      samples: "abc",
      decodedRows: 1,
    )
    doAssert raw.decodeImage(DeviceRgb, [], [0.0, 255.0, 9.0, 1.0, 0.0, 255.0], 9).alpha.len ==
      0

block tokensAndObjects:
  for text in [
    "(" & Long,
    "(" & Long & "\\",
    "<" & Long & "x",
    "<" & Long,
    "/" & Long.repeat(4),
    "1e" & Long,
    repeat('9', 600),
  ]:
    keepsNothing("the token " & text.substr(0, 9)):
      var pos = 0
      discard nextToken(text.toOpenArrayByte(0, text.high), pos)
    for around in [
      "[(" & Long & ")", "<</" & Long & "(" & Long & ")/B", "<</A[/" & Long & "<<"
    ]:
      let whole = around & " " & text
      keepsNothing("the object " & around.substr(0, 9) & text.substr(0, 9)):
        var pos = 0
        discard parseObject(whole.toOpenArrayByte(0, whole.high), pos)
  for text in ["(" & Long, "<" & Long & "x"]:
    keepsNothing("the string bytes " & text.substr(0, 9)):
      var pos = 0
      var bytes: seq[byte] = @[]
      discard readStringBytes(text.toOpenArrayByte(0, text.high), pos, bytes)

block decodersPastTheirLimit:
  let zeros = repeat("\x00" & Long.substr(0, 9), 20)
  template bytes(text: string): untyped =
    text.toOpenArrayByte(0, text.high)

  keepsNothing("ASCIIHex"):
    discard asciiHexDecode(repeat("61", 400).bytes, 300)
  keepsNothing("ASCII85"):
    discard ascii85Decode(repeat("87cUR", 100).bytes, 300)
  keepsNothing("LZW"):
    # Nothing but the code for "a": nine bits each, eight of them in nine bytes.
    discard
      lzwDecode(repeat("\x30\x98\x4c\x26\x13\x09\x84\xc2\x61", 60).bytes, true, 100)
  keepsNothing("RunLength"):
    discard runLengthDecode(repeat("\xf0a", 100).bytes, 300)
  for kind in [2, 12]:
    keepsNothing("predictor " & $kind):
      discard unpredict(zeros.bytes, Predictor(predictor: kind, columns: 10), 90)

block otherValues:
  keepsNothing("text that is not UTF-8"):
    discard encodeTextString(Long & "€\xff")
  keepsNothing("a date"):
    discard parsePdfDate("D:20260101" & Long)
  keepsNothing("an OBJECT IDENTIFIER"):
    let text = "\x06\x20" & repeat("\x2a", 16) & repeat("\xff", 15) & "\x7f"
    var rest = initDerCursor(text.toOpenArrayByte(0, text.high))
    let value = rest.next(text.toOpenArrayByte(0, text.high))
    discard value.readOid(text.toOpenArrayByte(0, text.high))
  keepsNothing("the filters of a table"):
    var dict = PdfDict()
    dict["Size"] = toPdf(1)
    dict["W"] = toPdf(@[toPdf(1), toPdf(1), toPdf(1)])
    dict["Filter"] = toPdf(@[toPdf(PdfName(Long)), toPdf(1)])
    discard readRowTable(dict, [0'u8, 0, 0], 0, 100, PdfLimits())
  keepsNothing("a calculator function"):
    let source = "{ 1 2 add { " & Long & " } if }"
    discard parseCalculator(source.toOpenArrayByte(0, source.high), 1, 1, 1000)

block fontsAndPictures:
  let map =
    "begincmap 1 begincodespacerange <00> <ff> endcodespacerange 100 beginbfchar " &
    repeat("<41> <0041004200430044> ", 100) & "endbfchar endcmap"
  for (entries, textBytes) in [(20, 10_000), (1000, 100)]:
    keepsNothing("a character map"):
      discard parseCmap(map.toOpenArrayByte(0, map.high), entries, textBytes)
  keepsNothing("a CFF font"):
    discard parseCff("\x01\x00\x04\x01\x00\x01\x01\x01\x20" & Long, 100)
  keepsNothing("a TrueType font"):
    discard parseSfnt("\x00\x01\x00\x00\x00\x02" & Long, 100)
  keepsNothing("a Type 1 font"):
    discard
      parseType1("%!PS-AdobeFont-1.0\n/FontName /" & Long & " def eexec " & Long, 100)
  keepsNothing("a PNG file"):
    discard readPng("\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR" & Long)
