## PNG files in a written file. Before there were any, this did not compile.
## Each of these was taken out alone and failed the block named after it:
## the signature and its length, the room for a chunk and its length, that IHDR comes
## first and has 13 bytes, its checksum, both ranges of the size, the depths of a
## colour type and the three methods (wrongHeader); a palette in a grey picture, a
## second one, its length, its colours for the depth and that it is there, whether tRNS
## fits and comes once, both checksums, PLTE and tRNS after the rows, IDAT chunks that
## are apart and unknown critical chunks (wrongChunks); the length of the rows, the four
## checks of the zlib header, the comparison of the size with the rows, less the six
## bytes around them and by division, the status, limit and length of what is unpacked,
## the unknown filter and the entry beyond the palette (wrongData); bytes after the
## stream being allowed (wrongData); the limit of the pixels (limitOfPixels); leaving
## out passes without pixels (interlacedSizes); looking at the low bits alone of a
## colour key (colorKeys). Keeping the file until its rows were written failed
## peakIsFileAndOneCopy.

import std/[assertions, strutils]
import nimPDFio
import nimPDFio/images/png
import nimDeflate/deflate
from nimDeflate/inflate import describe, isBadChecksum, isNoChecksum
import ./fuzz/fpng

const
  Sheet = PageSize(width: 200, height: 100)
  Mebi = 1024 * 1024

template refusal(body: untyped): string =
  ## The message of the `PdfValueError` that `body` raises, without its start.
  const Start = "PDF image from PNG bytes: "
  var message = ""
  try:
    body
  except PdfValueError as e:
    message = e.msg
  doAssert message.startsWith(Start), "accepted, or: " & message
  message[Start.len .. ^1]

when declared(getMaxMem):
  proc addTooShort() =
    # The packed data is long enough to give 36 MB of pixels, but gives 40 KB.
    const Side = 3000
    let file =
      header(Side, Side, 8, 6) &
      chunk("IDAT", text(deflate(newSeq[byte](40_000), level = 0))) & chunk("IEND", "")
    let before = getOccupiedMem()
    var doc = initPdfDocument()
    let message = refusal:
      discard doc.addPng(file)
    doAssert message ==
      "the picture data is damaged: the data is shorter than it should be", message
    let peak = getMaxMem() - before
    doAssert peak < 2 * Mebi, "peak of " & $peak & " bytes for 40 KB of rows"

  # First, since the peak is that of the whole program.
  block nothingOnTheHeadersWord:
    addTooShort()

  proc addPlain() =
    # Rows passed through are not unpacked, so a header and noise will do.
    const Side = 1100
    var file = newStringOfCap(3 * Side * Side + 4096)
    file.add header(Side, Side, 8, 2)
    let size = 3 * Side * Side
    for i, length in [size div 3, size - size div 3]:
      file.add be32(length) & "IDAT"
      let start = file.len
      file.setLen(start + length)
      var seed = 1'u32
      for at in start ..< file.len:
        seed = seed * 1664525 + 1013904223
        file[at] = char(seed shr 24)
      if i == 0:
        file[start] = '\x78'
        file[start + 1] = '\x01'
      file.add be32(0)
    file.add chunk("IEND", "")
    let before = getOccupiedMem() - file.len
    var doc = initPdfDocument()
    discard doc.addPng(move(file))
    let peak = getMaxMem() - before
    # Well below the three that a second copy of the rows would make.
    doAssert peak < size * 5 div 2, "peak of " & $peak & " bytes for a file of " & $size

  block peakIsFileAndOneCopy:
    addPlain()

proc objects(png: string, level: range[0 .. 9] = 0): seq[string] =
  ## The bodies of the objects written for a file, the first at 1.
  var doc = initPdfDocument(compressionLevel = level)
  discard doc.take()
  discard doc.addPng(png)
  result = @[""]
  var rest = doc.take()
  while rest.len > 0:
    let start = $result.len & " 0 obj\n"
    doAssert rest.startsWith(start), "no object " & $result.len
    # The length is written in front of the data, which may hold any bytes.
    let
      opening = rest.find(">>\nstream\n")
      at = rest.rfind("/Length ", last = opening) + "/Length ".len
      stop = opening + ">>\nstream\n".len + parseInt(rest[at ..< opening])
    result.add rest[start.len ..< stop] & "\nendstream"
    doAssert rest.continuesWith("\nendstream\nendobj\n", stop)
    rest = rest[stop + "\nendstream\nendobj\n".len .. ^1]

proc streamOf(dict, data: string): string =
  dict & "/Length " & $data.len & ">>\nstream\n" & data & "\nendstream"

func imageDict(s: PngSource, space: string, depth: int): string =
  "<</Type/XObject/Subtype/Image/Width " & $s.width & "/Height " & $s.height &
    "/ColorSpace" & space & "/BitsPerComponent " & $depth

block everyKind:
  var plain = 0
  for (name, s) in pngKinds():
    for pieces in [1, 3]:
      let found = objects(encode(s, pieces))
      let isColor = s.colorType in [2, 3, 6]
      if s.interlaced or s.transparency.len > 0 or s.colorType >= 4:
        let (pixels, alpha) = s.pixels
        let dict = imageDict(s, if isColor: "/DeviceRGB" else: "/DeviceGray", 8)
        if alpha.len > 0:
          doAssert '\xFF' in alpha or s.colorType >= 4, name & ": nothing is opaque"
          doAssert found.len == 3, name
          doAssert found[1] == streamOf(imageDict(s, "/DeviceGray", 8), alpha),
            name & ": alpha"
          doAssert found[2] == streamOf(dict & "/SMask 1 0 R", pixels), name
        else:
          doAssert found.len == 2, name
          doAssert found[1] == streamOf(dict, pixels), name
      else:
        inc plain
        var space = if isColor: "/DeviceRGB" else: "/DeviceGray"
        if s.colorType == 3:
          doAssert found[1] == streamOf("<<", s.palette), name & ": palette"
          space = "[/Indexed /DeviceRGB " & $(s.palette.len div 3 - 1) & " 1 0 R]"
        let parms =
          "/DecodeParms<</Predictor 15/Colors " & $channelCount(s.colorType) &
          "/BitsPerComponent " & $s.depth & "/Columns " & $s.width & ">>"
        let dict = imageDict(s, space, s.depth) & "/Filter/FlateDecode" & parms
        doAssert found[^1] == streamOf(dict, packed(filteredRows(s))),
          name & ": " & found[^1].escape
        doAssert found.len == (if s.colorType == 3: 3 else: 2), name
  doAssert plain == 2 * 11, "not every plain kind was written unchanged"

block interlacedSizes:
  # Small pictures leave some of the seven passes without a pixel.
  for width in 1 .. 9:
    for height in 1 .. 9:
      for (colorType, depth) in [(0, 1), (3, 2), (2, 8), (6, 16)]:
        let s = source(colorType, depth, width, height, interlaced = true)
        let found = objects(encode(s))
        doAssert found[^1].endsWith("stream\n" & s.pixels.pixels & "\nendstream"),
          $(width, height, colorType)

block colorKeys:
  # Two colours that differ in their low bytes alone become the same 8 bits.
  let near = PngSource(
    width: 2, height: 1, depth: 16, samples: @[0x1234, 0x1235], transparency: "\x12\x35"
  )
  doAssert objects(encode(near))[1].endsWith("stream\n\xFF\x00\nendstream")
  # Only the bits that a sample has count.
  let high =
    PngSource(width: 2, height: 1, depth: 2, samples: @[1, 2], transparency: "\xFF\xFE")
  doAssert objects(encode(high))[1].endsWith("stream\n\xFF\x00\nendstream")

block packedLikePixels:
  let s = source(6, 8, 40, 30)
  let (pixels, alpha) = s.pixels
  for level in [0, 1, 9]:
    var a, b = initPdfDocument(compressionLevel = level)
    discard a.addPng(encode(s))
    discard b.addImage(40, 30, 3, pixels, alpha)
    doAssert a.take() == b.take(), "level " & $level

block otherChunks:
  # What the guide says is not read, and an APNG's other pictures.
  let s = source(2, 8, 5, 4)
  let data = chunk("IDAT", packed(filteredRows(s)))
  let head = header(5, 4, 8, 2)
  let plain = objects(head & data & chunk("IEND", ""))
  let extra =
    chunk("gAMA", be32(45455)) & chunk("iCCP", "x") & chunk("acTL", be32(2) & be32(0)) &
    chunk("fcTL", newString(26)) & chunk("PLTE", "abc")
  let later = chunk("fcTL", newString(26)) & chunk("fdAT", be32(1) & "zz")
  doAssert objects(head & extra & data & later & chunk("IEND", "") & "more") == plain
  # The checksums of rows are not looked at, nor are those of chunks not used.
  var bad = head & chunk("tEXt", "a") & data & chunk("IEND", "")
  for at in [bad.find("IDAT") - 5, bad.find("IEND") - 5]:
    bad[at] = char(ord(bad[at]) xor 1)
  doAssert objects(bad) == plain
  doAssert objects(
    head & chunk("IDAT", "") & data & chunk("IDAT", "") & chunk("IEND", "")
  ) == plain, "empty IDAT chunks"

block literalIsKept:
  # The document takes the bytes over, which must not reach a constant or a copy.
  const File = encode(source(0, 8, 21, 13), 3)
  let mine = File
  doAssert objects(File) == objects(encode(source(0, 8, 21, 13)))
  doAssert mine == encode(source(0, 8, 21, 13), 3)

block headerOnly:
  let s = source(3, 4, 21, 13, interlaced = true)
  let file = encode(s)
  let info = pngInfo(file.toOpenArrayByte(0, 32))
  doAssert info ==
    PngInfo(width: 21, height: 13, bitDepth: 4, color: pcPalette, interlaced: true)

proc refused(file: string, limit: Natural = 64 * Mebi): string =
  ## Why a document refuses the file, which must leave the document as it was.
  var doc = initPdfDocument()
  discard doc.take()
  result = refusal:
    discard doc.addPng(file, limit)
  doAssert doc.take() == "", "a refused picture was written"
  discard doc.addImage(1, 1, 1, "a")
  doAssert doc.take().startsWith("1 0 obj\n"), "a refused picture took a number"

func damaged(file, name: string): string =
  ## The file with one bit of the checksum of its first chunk of this name changed.
  result = file
  let at = file.find(name)
  var len = 0
  for i in at - 4 .. at - 1:
    len = 256 * len + ord(file[i])
  result[at + 4 + len] = char(ord(result[at + 4 + len]) xor 1)

const
  End = chunk("IEND", "")
  Rgb = header(2, 2, 8, 2)
  Indexed = header(2, 2, 1, 3)
  Colors = chunk("PLTE", "abcdef")
let
  rgbData = chunk("IDAT", packed(newString(14)))
  bits = chunk("IDAT", packed("\0\x40\0\x80"))

block wrongHeader:
  for (file, expected) in {
    "": "this is no PNG file",
    "\xFF\xD8\xFF\xE0 a JPEG file": "this is no PNG file",
    PngSignature: "the file ends too soon",
    Rgb[0 ..< 32]: "the file ends too soon",
    PngSignature & chunk("CgBI", "abcd") & Rgb[8 .. ^1]:
      "it does not start with a header",
    PngSignature & chunk("IHDX", be32(2) & be32(2) & "\x08\x02\0\0\0"):
      "it does not start with a header",
    PngSignature & chunk("IHDR", newString(12)): "it does not start with a header",
    damaged(Rgb, "IHDR"): "the checksum of its IHDR chunk does not match",
    header(0, 2, 8, 2): "a size of 0 x 2",
    header(2, 0, 8, 2): "a size of 2 x 0",
    header(1'i64 shl 31, 2, 8, 2): "a size of 2147483648 x 2",
    header(2, 0xFFFFFFFF, 8, 2): "a size of 2 x 4294967295",
    header(2, 2, 8, 1): "unknown colour type 1",
    header(2, 2, 8, 7): "unknown colour type 7",
    header(2, 2, 3, 0): "colour type 0 with 3 bits a sample",
    header(2, 2, 4, 2): "colour type 2 with 4 bits a sample",
    header(2, 2, 16, 3): "colour type 3 with 16 bits a sample",
    header(2, 2, 4, 4): "colour type 4 with 4 bits a sample",
    header(2, 2, 2, 6): "colour type 6 with 2 bits a sample",
    header(2, 2, 8, 2, 2): "unknown interlace method 2",
    PngSignature & chunk("IHDR", be32(2) & be32(2) & "\x08\x02\x01\0\0"):
      "unknown compression or filter method",
    PngSignature & chunk("IHDR", be32(2) & be32(2) & "\x08\x02\0\x01\0"):
      "unknown compression or filter method",
  }:
    doAssert refused(file) == expected, refused(file)

block wrongChunks:
  let doubled = chunk("tRNS", "\0\1\0\1\0\1")
  for (file, expected) in {
    Rgb & rgbData: "the file ends too soon",
    Rgb & rgbData[0 ..^ 2]: "the file ends too soon",
    Rgb & "\xFF\xFF\xFF\xFFIDAT" & newString(40): "the file ends too soon",
    Rgb & "\x7F\xFF\xFF\xFFIDAT" & newString(40): "the file ends too soon",
    Rgb & rgbData & chunk("tEXt", "") & rgbData & End: "its IDAT chunks are apart",
    Rgb & chunk("ABCD", "") & rgbData & End: "unknown chunk \"ABCD\"",
    Rgb & chunk("\0\0\0\0", "") & rgbData & End:
      "unknown chunk \"\\x00\\x00\\x00\\x00\"",
    Indexed & bits & End: "it has no palette",
    Indexed & bits & Colors & End: "a PLTE chunk after the picture data",
    Indexed & Colors & Colors & bits & End: "a second palette",
    Indexed & chunk("PLTE", "") & bits & End: "a palette of 0 bytes",
    Indexed & chunk("PLTE", "abcd") & bits & End: "a palette of 4 bytes",
    Indexed & chunk("PLTE", "abcdefghi") & bits & End:
      "a palette of 3 colours for 1 bits a pixel",
    Rgb & chunk("PLTE", newString(771)) & rgbData & End: "a palette of 771 bytes",
    header(2, 2, 8, 0) & Colors & bits & End: "a grey picture with a palette",
    header(2, 2, 8, 4) & Colors & bits & End: "a grey picture with a palette",
    damaged(Indexed & Colors & bits & End, "PLTE"):
      "the checksum of its PLTE chunk does not match",
    damaged(Rgb & doubled & rgbData & End, "tRNS"):
      "the checksum of its tRNS chunk does not match",
    Rgb & rgbData & doubled & End: "a tRNS chunk after the picture data",
    Rgb & doubled & doubled & rgbData & End:
      "a tRNS chunk that does not fit the picture",
    Rgb & chunk("tRNS", "\0\1") & rgbData & End:
      "a tRNS chunk that does not fit the picture",
    header(2, 2, 8, 0) & doubled & bits & End:
      "a tRNS chunk that does not fit the picture",
    header(2, 2, 8, 6) & doubled & bits & End:
      "a tRNS chunk that does not fit the picture",
    Indexed & chunk("tRNS", "\0") & Colors & bits & End:
      "a tRNS chunk that does not fit the picture",
    Indexed & Colors & chunk("tRNS", "\0\1\2") & bits & End:
      "a tRNS chunk that does not fit the picture",
  }:
    doAssert refused(file) == expected, refused(file)

block wrongData:
  func file(head, data: string): string =
    head & chunk("IDAT", data) & End

  let good = packed(newString(14))
  let masked = header(2, 2, 8, 6)
  let unpackable = packed("\0abcdefgh\0ABCDEFGH")
  var badSum, badBlock = unpackable
  badSum[^1] = char(ord(badSum[^1]) xor 1)
  badBlock[2] = '\x07'
  for (bytes, expected) in {
    Rgb & End: "it holds no picture data",
    Rgb.file(good[0 .. 5]): "it holds no picture data",
    Rgb.file("\x77\x09" & good[2 .. ^1]): "the picture data has no zlib header",
    Rgb.file("\x88\x1C" & good[2 .. ^1]): "the picture data has no zlib header",
    Rgb.file("\x78\x02" & good[2 .. ^1]): "the picture data has no zlib header",
    Rgb.file("\x78\x20" & good[2 .. ^1]): "the picture data has no zlib header",
    header(high(int32), high(int32), 16, 6).file(good):
      "too little picture data for 2147483647 x 2147483647 pixels",
    header(high(int32), high(int32), 16, 6, 1).file(good):
      "too little picture data for 2147483647 x 2147483647 pixels",
    header(8 * 1031 + 1, 1, 1, 0).file("\x78\x01a1234"):
      "too little picture data for 8249 x 1 pixels",
    masked.file(good):
      "the picture data is damaged: the data is shorter than it should be",
    masked.file(packed(newString(19))):
      "the picture data is damaged: the data is longer than it should be",
    masked.file(badSum): "the picture data is damaged: " & isBadChecksum.describe,
    masked.file(badBlock): "the picture data is damaged: a block has the reserved type",
    masked.file(unpackable[0 ..^ 5]):
      "the picture data is damaged: " & isNoChecksum.describe,
    masked.file(packed("\5" & newString(17))): "a row has an unknown filter",
    header(2, 2, 2, 3, 1) & chunk("PLTE", "abcdefghi") &
      chunk("IDAT", packed("\0\0\0\0\0\xC0")) & End: "a pixel has colour 3 of 3",
  }:
    doAssert refused(bytes) == expected, expected & ", not " & refused(bytes)
  # One more pixel than these bytes can give is refused above.
  doAssert objects(header(8 * 1031, 1, 1, 0).file("\x78\x01a1234")).len == 2
  # A header with too small a window passes; the bytes after a stream do no harm.
  doAssert objects(masked.file(unpackable & "more")) == objects(masked.file(unpackable))

block limitOfPixels:
  let s = source(6, 8, 21, 13)
  let most = 21 * 13 * 4
  let message = "21 x 13 pixels take more than " & $(most - 1) & " bytes unpacked"
  doAssert refused(encode(s), most - 1) == message
  doAssert refused(encode(s), 0) == "21 x 13 pixels take more than 0 bytes unpacked"
  var doc = initPdfDocument()
  discard doc.addPng(encode(s), most)
  # A picture that is not unpacked has no limit.
  discard doc.addPng(encode(source(2, 8, 21, 13)), 0)

block cutAnywhere:
  for (name, s) in pngKinds():
    let file = encode(s, 2)
    for stop in 0 ..< file.len:
      doAssert not accepts(file[0 ..< stop]), name & " cut at " & $stop

block fuzzTwin:
  for seed in pngSeeds():
    doAssert accepts(seed)
    for at in 0 ..< seed.len:
      for flip in [1, 0x20, 0x80]:
        var other = seed
        other[at] = char(ord(other[at]) xor flip)
        checkPng(other)
