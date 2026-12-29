## Pictures in a written file. Before there were any, `addJpeg` did not compile.
## Each of these was taken out alone and failed the block named after it:
## the size check (wrongData, a DivByZeroDefect), the checks of the channels, of the
## pixels' length, of the alpha's length and each of the three divisions they share
## (wrongData), the translation of the JPEG reader's error (wrongData, a PdfError),
## /Decode only with an Adobe mark or only with four components and /ColorTransform
## only for colour (jpegGoesInUnchanged), /SMask only with alpha (pixelsArePacked),
## the refusal of an unknown handle and looking handles up before fonts are written
## (unknownHandle), the state checks (closedDocument), /XObject only on pages with
## pictures (pagesShareOneObject), dropping the pictures of a discarded block
## (savedAndTransformed), comparing pictures in `==` (drawing), the least width
## (savedAndTransformed) and height (wrongOperands). Numbering handles for each document apart let a foreign
## handle draw another picture (unknownHandle). A packed string that grows failed
## peakIsTwoPictures, and a document that keeps the JPEG bytes failed picturesLeave.
## Reserving only one stored block per 65,535 bytes with nimDeflate 0.7.0 also
## failed peakIsTwoPictures: the packed string grew on a noisy picture. Without the refusal
## of two components in images/dct.nim wrongData fails: `addJpeg` takes the file.

import std/[assertions, os, strutils]
import checksums/md5
import nimPDFio
import nimDeflate/[deflate, inflate]

const
  Dir = currentSourcePath().parentDir / "data" / "jpeg"
  Sheet = PageSize(width: 200, height: 100)
  Image = "<</Type/XObject/Subtype/Image"

proc fixture(name: string): string =
  readFile(Dir / name & ".jpg")

proc written(doc: var PdfDocument): seq[string] =
  ## The objects of the finished document by number, found through its xref table.
  doc.finish()
  let
    pdf = doc.take()
    table = pdf.rfind("\nxref\n0 ") + "\nxref\n0 ".len
    count = parseInt(pdf[table ..< pdf.find('\n', table)])
  result = newSeq[string](count)
  var entry = pdf.find('\n', table) + 1
  for number in 1 ..< count:
    entry += "0000000000 65535 f \n".len
    let
      header = $number & " 0 obj\n"
      start = parseInt(pdf[entry ..< entry + 10])
    doAssert pdf.continuesWith(header, start),
      "object " & $number & " not at its offset"
    result[number] = pdf[start + header.len ..< pdf.find("\nendobj\n", start)]

proc streamOf(dict, data: string): string =
  dict & "/Length " & $data.len & ">>\nstream\n" & data & "\nendstream"

proc unpacked(body: string): string =
  ## The data of a packed stream.
  doAssert "/Filter/FlateDecode" in body, "stream is not packed"
  let start = body.find("\nstream\n") + "\nstream\n".len
  let data = body[start ..< body.rfind("\nendstream")]
  let content = inflate(data.toOpenArrayByte(0, data.high), 1 shl 24)
  doAssert content.status == isOk, content.status.describe
  result = newString(content.data.len)
  for i, value in content.data:
    result[i] = char(value)

proc ramp(size: int): string =
  ## Bytes that pack well and differ from their neighbours.
  result = newString(size)
  for i in 0 ..< size:
    result[i] = char(i mod 251)

template refusal(body: untyped): string =
  ## The message of the `PdfValueError` that `body` raises.
  var message = ""
  try:
    body
  except PdfValueError as e:
    message = e.msg
  doAssert message.len > 0, "accepted"
  message

block jpegGoesInUnchanged:
  const Inverted = "/Decode[1 0 1 0 1 0 1 0]"
  for (name, size, space, decode, parms) in [
    ("grey_17x33_q75", "/Width 17/Height 33", "Gray", "", ""),
    ("progressive_grey_7x5", "/Width 7/Height 5", "Gray", "", ""),
    ("ycc420_17x33_q75", "/Width 17/Height 33", "RGB", "", "1"),
    ("rgb_33x17_q90", "/Width 33/Height 17", "RGB", "", "0"),
    ("cmyk_17x9_q50", "/Width 17/Height 9", "CMYK", Inverted, "0"),
    ("ycck_32x24_q90", "/Width 32/Height 24", "CMYK", Inverted, "1"),
    ("enc_cmyk_jfif_24x16", "/Width 24/Height 16", "CMYK", "", "0"),
  ]:
    var doc = initPdfDocument()
    let bytes = fixture(name)
    discard doc.addJpeg(bytes)
    doc.addPage(Sheet, "")
    let transform =
      if parms.len > 0:
        "/DecodeParms<</ColorTransform " & parms & ">>"
      else:
        ""
    let dict =
      Image & size & "/ColorSpace/Device" & space & "/BitsPerComponent 8" & decode &
      "/Filter/DCTDecode" & transform
    let found = doc.written()[1]
    doAssert found == streamOf(dict, bytes),
      name & ": " & found[0 ..< found.find("\nstream")]

block pixelsArePacked:
  const
    Width = 40
    Height = 30
  for (channels, space) in [(1, "Gray"), (3, "RGB")]:
    let pixels = ramp(Width * Height * channels)
    let alpha = ramp(Width * Height + 7)[7 .. ^1]
    let dict =
      Image & "/Width 40/Height 30/ColorSpace/Device" & space & "/BitsPerComponent 8"
    let maskDict =
      Image & "/Width 40/Height 30/ColorSpace/DeviceGray/BitsPerComponent 8"
    for level in [0, 1, 9]:
      var doc = initPdfDocument(compressionLevel = level)
      discard doc.addImage(Width, Height, channels, pixels)
      discard doc.addImage(Width, Height, channels, pixels, alpha)
      doc.addPage(Sheet, "")
      let objects = doc.written() # The picture, then the mask and its picture.
      if level == 0:
        doAssert objects[1] == streamOf(dict, pixels)
        doAssert objects[2] == streamOf(maskDict, alpha)
        doAssert objects[3] == streamOf(dict & "/SMask 2 0 R", pixels)
      else:
        doAssert objects[1].startsWith(dict & "/Filter/FlateDecode/Length ")
        doAssert objects[2].startsWith(maskDict & "/Filter/FlateDecode/Length ")
        doAssert objects[3].startsWith(dict & "/SMask 2 0 R/Filter/FlateDecode/Length ")
        doAssert objects[1].unpacked == pixels and objects[3].unpacked == pixels
        doAssert objects[2].unpacked == alpha
        var packed = ""
        packed.addDeflate(pixels.toOpenArrayByte(0, pixels.high), level)
        doAssert packed in objects[1], "level " & $level & " not used"

block onePixelIsNotPacked:
  var doc = initPdfDocument()
  discard doc.addImage(1, 1, 3, "abc")
  doc.addPage(Sheet, "")
  doAssert doc.written()[1] ==
    streamOf(Image & "/Width 1/Height 1/ColorSpace/DeviceRGB/BitsPerComponent 8", "abc")

block drawing:
  var doc = initPdfDocument()
  let
    first = doc.addImage(1, 1, 1, "a")
    second = doc.addImage(1, 1, 1, "b")
  var c: Content
  c.image(second, 1, 2.5, 30, 40)
  c.image(first, -1, 0, 0.5, 6)
  c.image(second, 5, 6, 7, 8)
  doAssert c.bytes ==
    "q 30 0 0 40 1 2.5 cm /Im1 Do Q\n" & "q 0.5 0 0 6 -1 0 cm /Im2 Do Q\n" &
    "q 7 0 0 8 5 6 cm /Im1 Do Q\n"
  doAssert c.images == @[second, first]

  var other: Content
  other.image(first, 1, 2.5, 30, 40)
  var same: Content
  same.image(second, 1, 2.5, 30, 40)
  doAssert other.bytes == same.bytes and other != same, "pictures not compared"

block savedAndTransformed:
  var doc = initPdfDocument()
  let
    kept = doc.addImage(1, 1, 1, "a")
    dropped = doc.addImage(1, 1, 1, "b")
    later = doc.addImage(1, 1, 1, "c")
  var c: Content
  c.saved:
    c.transform(2, 0, 0, 2, 10, 10)
    c.image(kept, 0, 0, 5, 5)
    doAssertRaises PdfValueError:
      c.saved:
        c.image(kept, 0, 0, 1, 1)
        c.image(dropped, 0, 0, 1, 1)
        c.image(later, 0, 0, 0, 1)
  doAssert c.images == @[kept], "a discarded block left its picture"
  c.image(later, 0, 0, 1, 1)
  c.image(dropped, 0, 0, 1, 1)
  doAssert c.images == @[kept, later, dropped]
  doAssert c.bytes ==
    "q\n2 0 0 2 10 10 cm\nq 5 0 0 5 0 0 cm /Im1 Do Q\nQ\n" &
    "q 1 0 0 1 0 0 cm /Im2 Do Q\n" & "q 1 0 0 1 0 0 cm /Im3 Do Q\n"

block pagesShareOneObject:
  var doc = initPdfDocument()
  let
    logo = doc.addJpeg(fixture("grey_7x5_q75"))
    photo = doc.addImage(1, 1, 1, "a")
  var both, swapped, plain: Content
  both.image(logo, 0, 0, 10, 10)
  both.image(photo, 0, 0, 10, 10)
  both.image(logo, 20, 0, 10, 10)
  swapped.image(photo, 0, 0, 10, 10)
  swapped.image(logo, 0, 0, 10, 10)
  swapped.saved:
    swapped.setOpacity(0.5)
    swapped.text(1, 1, sfCourier, 8, "x")
  plain.line(0, 0, 1, 1, 1)
  for page in [both, swapped, both, plain]:
    doc.addPage(Sheet, page)
  let pdf = doc.written().join("\n")
  doAssert pdf.count("/Subtype/Image") == 2, "a picture was written twice"
  doAssert pdf.count("/Resources<</XObject<</Im1 1 0 R/Im2 2 0 R>>>>") == 2
  doAssert "/XObject<</Im1 2 0 R/Im2 1 0 R>>>>/Contents" in pdf
  doAssert pdf.count("/XObject<<") == 3, "a page without pictures lists some"

block wrongData:
  let jpeg = fixture("grey_64x48_q75")
  var noRows = jpeg
  let frame = noRows.find("\xFF\xC0")
  noRows[frame + 5] = '\0'
  noRows[frame + 6] = '\0'
  var doc = initPdfDocument()
  discard doc.take()
  var twoComponents = noRows
  twoComponents[frame + 6] = '\x30'
  twoComponents[frame + 3] = '\x0E' # the length of a frame header of two
  twoComponents[frame + 9] = '\x02'
  twoComponents.insert("\x02\x11\x00", frame + 13)
  for bytes in ["", "not a picture", jpeg[0 ..< 30]]:
    let message = refusal:
      discard doc.addJpeg(bytes)
    doAssert message.startsWith("PDF image from JPEG bytes: JPEG: "), message
  # A sound file of a kind that is not supported. Seen to fail as a PdfValueError.
  var kinds = @[
    (
      twoComponents, "JPEG with other than 1, 3 or 4 components",
      "only 1, 3 or 4 components are supported",
    )
  ]
  for (at, value, feature, said) in [
    (1, '\xC9', "JPEG with arithmetic coding", "arithmetic coding is not supported"),
    (1, '\xC3', "lossless JPEG", "lossless JPEG is not supported"),
    (1, '\xC5', "hierarchical JPEG", "hierarchical JPEG is not supported"),
    (
      4, '\x0C', "JPEG with samples of other than 8 bits",
      "only 8-bit samples are supported",
    ),
    (
      9, '\x05', "JPEG with other than 1, 3 or 4 components",
      "only 1, 3 or 4 components are supported",
    ),
  ]:
    var altered = jpeg
    altered[frame + at] = value
    kinds.add (altered, feature, said)
  var noHeight = jpeg
  noHeight[frame + 5] = '\0'
  noHeight[frame + 6] = '\0'
  kinds.add (
    noHeight, "JPEG with its height in a DNL marker",
    "a frame height defined by a DNL marker is not supported",
  )
  for (bytes, feature, said) in kinds:
    try:
      discard doc.addJpeg(bytes)
      doAssert false, "accepted: " & said
    except PdfUnsupportedError as error:
      doAssert error.feature == feature, error.feature
      doAssert error.msg == "PDF image from JPEG bytes: JPEG: " & said, error.msg
  for (width, height, channels, pixels, alpha, expected) in [
    (0, 2, 1, 0, 0, "PDF image has no pixels: 0 x 2"),
    (2, 0, 1, 0, 0, "PDF image has no pixels: 2 x 0"),
    (-2, -2, 1, 4, 0, "PDF image has no pixels: -2 x -2"),
    (2, 2, 0, 0, 0, "PDF image channels neither 1 (grey) nor 3 (RGB): 0"),
    (2, 2, 4, 16, 0, "PDF image channels neither 1 (grey) nor 3 (RGB): 4"),
    (2, 3, 3, 17, 0, "PDF image needs 2 x 3 x 3 bytes of pixels, got 17"),
    (2, 3, 3, 19, 0, "PDF image needs 2 x 3 x 3 bytes of pixels, got 19"),
    (2, 3, 3, 21, 0, "PDF image needs 2 x 3 x 3 bytes of pixels, got 21"),
    (2, 3, 1, 7, 0, "PDF image needs 2 x 3 x 1 bytes of pixels, got 7"),
    (2, 3, 1, 8, 0, "PDF image needs 2 x 3 x 1 bytes of pixels, got 8"),
    (2, 3, 1, 0, 0, "PDF image needs 2 x 3 x 1 bytes of pixels, got 0"),
    (2, 3, 3, 18, 18, "PDF image needs 2 x 3 bytes of alpha, got 18"),
    (2, 3, 3, 18, 5, "PDF image needs 2 x 3 bytes of alpha, got 5"),
    (
      high(int),
      high(int),
      3,
      3,
      0,
      "PDF image needs $1 x $1 x 3 bytes of pixels, got 3" % $high(int),
    ),
  ]:
    let message = refusal:
      discard doc.addImage(width, height, channels, ramp(pixels), ramp(alpha))
    doAssert message == expected, message
  doAssert doc.take() == "", "a refused picture was written"
  let handle = doc.addImage(1, 1, 1, "a")
  doAssert doc.take().startsWith("1 0 obj\n"), "a refused picture took a number"
  doAssert handle != ImageHandle()

block wrongOperands:
  var doc = initPdfDocument()
  let handle = doc.addImage(1, 1, 1, "a")
  var c: Content
  for (x, y, w, h, name) in [
    (NaN, 0.0, 1.0, 1.0, "x of the image's corner"),
    (0.0, 1e13, 1.0, 1.0, "y of the image's corner"),
    (0.0, 0.0, 0.0, 1.0, "image width"),
    (0.0, 0.0, 1.0, -1.0, "image height"),
    (0.0, 0.0, Inf, 1.0, "image width"),
  ]:
    let message = refusal:
      c.image(handle, x, y, w, h)
    doAssert message.startsWith("PDF " & name & " outside "), message
    doAssert c == Content(), "a refused picture changed the drawing"

block unknownHandle:
  var doc, other = initPdfDocument()
  let
    known = doc.addImage(1, 1, 1, "a")
    foreign = other.addImage(1, 1, 1, "a")
  discard doc.take()
  for handle in [foreign, ImageHandle()]:
    var c: Content
    c.text(1, 1, sfCourier, 8, "a font to write")
    c.image(known, 0, 0, 1, 1)
    c.image(handle, 0, 0, 1, 1)
    let message = refusal:
      doc.addPage(Sheet, c)
    doAssert message ==
      "PDF page draws a picture that is not in this document: image 2 of the page",
      message
    doAssert doc.take() == "", "part of a refused page was written"

block closedDocument:
  var doc = initPdfDocument()
  doc.addPage(Sheet, "")
  doc.finish()
  # The state is checked before the data.
  doAssertRaises AssertionDefect:
    discard doc.addJpeg("")
  doAssertRaises AssertionDefect:
    discard doc.addPng("")
  doAssertRaises AssertionDefect:
    discard doc.addImage(0, 0, 0, "")

proc album(): string =
  var doc = initPdfDocument()
  let
    photo = doc.addJpeg(fixture("ycc420_17x33_q75"))
    chart = doc.addImage(40, 30, 3, ramp(3600), ramp(1200))
  for page in 1 .. 2:
    var c: Content
    c.image(chart, 0, 0, 40, 30)
    c.image(photo, 50, 0, 17, 33)
    doc.addPage(Sheet, c)
  doc.finish()
  result = doc.take()

block sameBytes:
  let pdf = album()
  doAssert pdf == album(), "a handle reached the file"
  # Pinned, so that every platform must give these very bytes.
  let pinned = (pdf.len, getMD5(pdf))
  doAssert pinned == (2751, "32a444ed781f28a9b73868d57ec7cc5d"),
    "other bytes: " & $pinned

when compileOption("threads"):
  type Job = object
    handle: ImageHandle
    page: Content

  proc build(job: ptr Job) {.thread.} =
    job.page.image(job.handle, 1, 2, 3, 4)

  block contentOfAnotherThread:
    var doc = initPdfDocument()
    var job = Job(handle: doc.addImage(1, 1, 1, "a"))
    var worker: Thread[ptr Job]
    createThread(worker, build, addr job)
    joinThread(worker)
    doc.addPage(Sheet, job.page)
    doAssert "/XObject<</Im1 1 0 R>>" in doc.written().join("\n")

when declared(getMaxMem):
  proc addNoise() =
    const Side = 1200
    var pixels = newString(Side * Side * 3)
    var seed = 1'u32
    for c in pixels.mitems:
      seed = seed * 1664525 + 1013904223
      c = char(seed shr 24)
    let size = pixels.len
    let before = getOccupiedMem() - size
    var doc = initPdfDocument()
    discard doc.addImage(Side, Side, 3, move(pixels))
    let peak = getMaxMem() - before
    doAssert peak < 3 * size, "peak of " & $peak & " bytes for a picture of " & $size

  # Before the larger pictures below, since the peak is that of the whole program.
  # The data and its packed form at once, and the tables of the packing.
  block peakIsTwoPictures:
    addNoise()

when declared(getOccupiedMem):
  proc largeJpeg(): string =
    # In a proc of its own, so that no temporary string outlives it.
    result = fixture("grey_64x48_q75")
    result.setLen(4_000_000)

  proc addLargePictures() =
    var doc = initPdfDocument()
    let side = 2000
    let before = getOccupiedMem()
    var
      pixels = ramp(side * side * 3)
      alpha = ramp(side * side)
      jpeg = largeJpeg()
    let picture = doc.addImage(side, side, 3, move(pixels), move(alpha))
    let photo = doc.addJpeg(move(jpeg))
    doAssert picture != photo
    block:
      let chunk = doc.take()
      doAssert chunk.len > 4_000_000
    let kept = getOccupiedMem() - before
    doAssert kept < 100_000, "a picture is kept: " & $kept & " bytes"

  block picturesLeave:
    addLargePictures()
