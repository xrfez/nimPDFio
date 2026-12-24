## Page content is packed where that makes the file smaller. Before it was, the
## first block failed with "page is not packed". Removing `packed.len > 0` wrote
## empty streams at level 0; removing `+ FilterEntry.len` packed a page that the
## filter entry made larger; removing the whole size test packed noise; keeping
## the unpacked page alive failed the last block. Ignoring decimal length
## widths kept the one-byte saving in lengthDigits from packing. Capping
## compression at 7 made level 8 fail with the distinct-level fixture.
## Asking for the longest stored result for a page failed pageAsksForOneBlock
## with "page asked for 70016".

import std/[assertions, importutils, strutils]
import nimPDFio
import nimDeflate/[inflate, deflate]

const Sheet = PageSize(width: 612, height: 792)

type Stream = object
  packed: bool
  data: string

proc bytesOf(text: string): seq[byte] =
  result = @(text.toOpenArrayByte(0, text.high))

proc deflated(src: openArray[byte], level: range[0 .. 9]): string =
  result.addDeflate(src, level)

proc streams(pdf: string): seq[Stream] =
  ## The page streams of `pdf` in file order, each as long as its /Length says.
  var pos = pdf.find("/Length ")
  while pos >= 0:
    let digits = pos + "/Length ".len
    let dictEnd = pdf.find(">>\nstream\n", digits)
    let start = dictEnd + ">>\nstream\n".len
    let length = parseInt(pdf[digits ..< dictEnd])
    doAssert pdf.continuesWith("\nendstream", start + length), "wrong /Length"
    let dictStart = pdf.rfind("obj\n", last = pos)
    result.add Stream(
      packed: "/Filter/FlateDecode" in pdf[dictStart ..< pos],
      data: pdf[start ..< start + length],
    )
    pos = pdf.find("/Length ", start + length)

proc unpack(s: Stream): string =
  let content = inflate(s.data.bytesOf, 1 shl 24)
  doAssert content.status == isOk, content.status.describe
  result = newString(content.data.len)
  for i, value in content.data:
    result[i] = char(value)

proc drawing(page: int): Content =
  for row in 1 .. 30:
    result.text(56, float64(750 - 20 * row), sfCourier, 12, $(page * row))
    result.line(48, float64(745 - 20 * row), 564, float64(745 - 20 * row), 0.5)

proc written(pages: openArray[string], level: range[0 .. 9]): string =
  var doc = initPdfDocument(compressionLevel = level)
  for page in pages:
    doc.addPage(Sheet, page)
  doc.finish()
  result = doc.take()

block everyPageUnpacks:
  for count in [1, 3000]:
    var doc = initPdfDocument()
    for i in 1 .. count:
      doc.addPage(Sheet, drawing(i))
    doc.finish()
    let found = doc.take().streams
    doAssert found.len == count
    for i, stream in found:
      doAssert stream.packed, "page is not packed"
      doAssert stream.unpack == drawing(i + 1).bytes, "wrong page content"

block levels:
  var page = ""
  for i in 1 .. 1500:
    page.add $i & " 0 m " & $(i mod 100) & " 42 l S\n"
  let bytes = page.bytesOf
  var packed: array[1 .. 9, string]
  for level in 1 .. 9:
    let found = written([page], level).streams
    doAssert found[0].packed
    packed[level] = deflated(bytes, level)
    doAssert found[0].data == packed[level], "level " & $level & " not used"
    for earlier in 1 ..< level:
      doAssert packed[level] != packed[earlier],
        "fixture does not distinguish levels " & $earlier & " and " & $level
  let plain = written([page], 0)
  doAssert "/Filter" notin plain
  doAssert plain.streams == @[Stream(data: page)], "level 0 changed the content"
  var byDefault = initPdfDocument()
  byDefault.addPage(Sheet, page)
  byDefault.finish()
  doAssert byDefault.take() == written([page], 1), "default level is not 1"

block noGain:
  var noise = ""
  var seed = 1'u32
  for _ in 1 .. 100_000:
    seed = seed * 1664525 + 1013904223
    noise.add char(seed shr 24)
  # Packing saves a few bytes here, fewer than the filter entry takes.
  const barely = "0 0 m 1 1 l 0 0 m 1 1 l S\n"
  let saved = barely.len - deflated(barely.bytesOf, 1).len
  doAssert saved in 1 .. "/Filter/FlateDecode".len, "saved " & $saved
  for page in ["", "q\nQ\n", barely, noise]:
    let found = written([page], 1).streams
    doAssert found == @[Stream(data: page)], "packed for no gain"

block lengthDigits:
  var page = repeat(' ', 100)
  var seed = 1'u32
  for i in 0 ..< 71:
    seed = seed * 1664525 + 1013904223
    page[i] = char(ord(' ') + int(seed shr 24) mod 95)
  let packed = deflated(page.bytesOf, 1)
  doAssert packed.len == 81, "fixture must save one byte after accounting for /Length"
  doAssert written([page], 1).streams == @[Stream(packed: true, data: packed)],
    "ignored smaller /Length field"

block sameBytes:
  let page = drawing(3).bytes
  let pdf = written([page, page], 1)
  doAssert pdf == written([page, page], 1)
  # Pinned, so that every platform must give these very bytes.
  let pinned = (pdf.len, adler32(pdf.bytesOf))
  doAssert pinned == (1364, 3538033225'u32), "other bytes: " & $pinned

block pageAsksForOneBlock:
  # A page reserves one stored block, not a second copy of its bytes.
  privateAccess(PdfDocument)
  const Bytes = 70_000
  var doc = initPdfDocument()
  doc.addPage(Sheet, newString(Bytes))
  doAssert doc.packRoom[1] == min(Bytes, 65535) + 11,
    "page asked for " & $doc.packRoom[1]
  var drawn: Content
  while drawn.bytes.len <= 65535:
    drawn.line(0, 0, 1, 1, 1)
  let drawnBytes = drawn.bytes.len
  var fromContent = initPdfDocument()
  fromContent.addPage(Sheet, drawn)
  doAssert fromContent.packRoom[1] == min(drawnBytes, 65535) + 11,
    "content page asked for " & $fromContent.packRoom[1]

when declared(getOccupiedMem):
  proc addLargePage() =
    var doc = initPdfDocument()
    var page = repeat("12.5 40 m 90.25 41 l S\n", 200_000)
    let size = page.len
    let used = getOccupiedMem()
    doc.addPage(Sheet, move(page))
    doAssert getOccupiedMem() < used - size div 2, "unpacked page kept"

  block packedPageLeaves:
    addLargePage()
