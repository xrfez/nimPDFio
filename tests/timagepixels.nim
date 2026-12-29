## `Pixels` and the PNG file that `toPng` makes of them, read back by our own reader.
##
## Each of these was broken alone and failed the block named after it: the filter taken
## from the byte before instead of the one above (fourKinds); the alpha left out of the
## rows (fourKinds); one call of the packer for each row, so that what finds no room is
## lost (piecesOfAPackedFile); the level not passed on (levels); the check of the
## largest side, and each of the four checks of the sizes (oddSizes); a copy of all
## filtered rows before packing, or no room reserved for the file (memoryOfALargeOne);
## the reserved room kept (roomIsGivenBack).

import std/[assertions, random, strutils]
import nimPDFio
import nimPDFio/images/png
import nimPDFio/draw/[interpret, list, readimage]
import nimPDFio/paint/planes

const Sheet = PageSize(width: 200, height: 100)

proc noise(size: int, seed = 1): string =
  var r = initRand(seed)
  result = newString(size)
  for c in result.mitems:
    c = char(r.rand(255))

proc picture(width, height, channels: int, masked: bool): Pixels =
  result = Pixels(
    width: width,
    height: height,
    channels: channels,
    pixels: noise(width * height * channels),
  )
  if masked:
    result.alpha = noise(width * height, seed = 2)

proc checkReadBack(p: Pixels, level = 6) =
  let
    file = p.toPng(level)
    info = file.toOpenArrayByte(0, file.high).pngInfo
  doAssert info.width == p.width and info.height == p.height and info.bitDepth == 8
  doAssert not info.interlaced
  let read = readPng(file).unpack(p.pixels.len + p.alpha.len)
  doAssert read.channels == p.channels, $read.channels
  doAssert read.pixels == p.pixels, "other pixels"
  doAssert read.alpha == p.alpha, "other alpha"

template refusal(body: untyped): string =
  ## The message of the `PdfValueError` that `body` raises.
  var message = ""
  try:
    body
  except PdfValueError as e:
    message = e.msg
  doAssert message.len > 0, "accepted"
  message

when defined(linux):
  proc peakKiB(): int =
    ## The most memory the program has had in use at once, as the system counts it.
    result = 0
    for line in lines("/proc/self/status"):
      if line.startsWith("VmHWM:"):
        result = parseInt(line.splitWhitespace[1])

  # First, since the peak is that of the whole program.
  block memoryOfALargeOne:
    # 5000 x 4000, 60 MB of pixels that pack into a little over half of that.
    var
      p = Pixels(width: 5000, height: 4000, channels: 3, pixels: newString(60_000_000))
      r = initRand(1)
    for i, c in p.pixels.mpairs:
      c = char((i div 21 + i div 75_000 + r.rand(7)) and 255)
    let before = peakKiB()
    let file = p.toPng(1)
    let more = (peakKiB() - before) * 1024
    doAssert before > 0 and file.len > 20_000_000, $file.len
    doAssert more < file.len + 8 * 1024 * 1024,
      "peak of " & $more & " bytes more for a file of " & $file.len

block roomIsGivenBack:
  let p = Pixels(width: 2000, height: 2000, channels: 1, pixels: newString(4_000_000))
  let before = getOccupiedMem()
  let file = p.toPng
  let kept = getOccupiedMem() - before
  doAssert file.len < 100_000
  doAssert kept < 2 * file.len + 64 * 1024,
    $kept & " bytes held for a file of " & $file.len

block fourKinds:
  for channels in [1, 3]:
    for masked in [false, true]:
      picture(17, 9, channels, masked).checkReadBack()

block oddShapes:
  for (width, height) in [(1, 1), (300, 1), (1, 300), (1, 100_000)]:
    picture(width, height, 3, true).checkReadBack()
  var seenThrough = picture(5, 4, 3, false)
  seenThrough.alpha = newString(20)
  seenThrough.checkReadBack()

block piecesOfAPackedFile:
  # Noise does not pack, so the file needs several IDAT chunks of 64 KB.
  for (width, height) in [(400, 300), (100_000, 2)]:
    let p = picture(width, height, 3, false)
    doAssert p.toPng.count("IDAT") > 4
    p.checkReadBack()

block levels:
  var p = picture(200, 100, 1, false)
  for i, c in p.pixels.mpairs:
    c = char(i mod 7)
  for level in [0, 1, 9]:
    p.checkReadBack(level)
  doAssert p.toPng(0).len > p.pixels.len
  doAssert p.toPng(1).len < p.pixels.len div 4

block oddSizes:
  proc message(p: Pixels): string =
    refusal:
      discard p.toPng

  let good = picture(4, 3, 3, true)
  var p = good
  p.width = 0
  doAssert p.message == "PNG image has no pixels: 0 x 3"
  p = good
  p.height = 0
  doAssert p.message == "PNG image has no pixels: 4 x 0"
  for channels in [2, 4]:
    p = picture(4, 3, channels, false)
    doAssert p.message == "PNG image channels neither 1 (grey) nor 3 (RGB): " & $channels
  for length in [35, 37]:
    p = good
    p.pixels.setLen(length)
    doAssert p.message == "PNG image needs 4 x 3 x 3 bytes of pixels, got " & $length
  for length in [11, 13]:
    p = good
    p.alpha.setLen(length)
    doAssert p.message == "PNG image needs 4 x 3 bytes of alpha, got " & $length
  when sizeof(int) > 4:
    p = good
    p.width = int(int32.high) + 1
    doAssert p.message.startsWith("PNG image is wider or higher than 2147483647: ")
    p = good
    p.height = int(int32.high) + 1
    doAssert p.message.startsWith("PNG image is wider or higher than 2147483647: ")

block sameInANewFile:
  # `addImage` takes the pixels, `addPng` the file made of them. A plain PNG goes in with
  # its rows as they are, so the two are compared as a reader sees them.
  for channels in [1, 3]:
    for masked in [false, true]:
      let p = picture(13, 7, channels, masked)
      var doc = initPdfDocument()
      var content = Content()
      content.image(doc.addImage(13, 7, channels, p.pixels, p.alpha), 0, 0, 50, 50)
      content.image(doc.addPng(p.toPng), 60, 0, 50, 50)
      doc.addPage(Sheet, content)
      doc.finish()
      var r = openPdf(doc.take())
      let list = r.drawList(r.page(r.readPages, 0)).list
      doAssert list.sources.len == 2
      var
        count = ImageCount()
        seen: seq[ReducedImage] = @[]
      for image in list.sources:
        seen.add r.readImage(image, 0, count)
      doAssert seen[0] == seen[1], "addImage and addPng differ"
      doAssert seen[0].faults == {}
