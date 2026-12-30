## An image of a file as pixels and as the bytes of a picture file, with `import nimPDFio`
## alone.
##
## Each of these was taken out of imagefile.nim alone, and the block named here failed:
##
## claimedHeight: the limit on the height that the dictionary claims
## cutAndDamaged: the alpha of an image without a mask whose rows end
## stencils: the alpha of the mask, and that the rows below the image's data stay seen
##   through under it
## softMasks: the halvings of a larger mask, the centre of a pixel, and opaque rows where
##   the data of a mask ends
## noImageAnyMore: the check of `/Subtype`
## fromAnotherReader: width, height and `/ImageMask` read from the file, not from `image`
## whatLeavesTheOwnBytes: a `/ColorTransform` that says what the data says
## eachConditionOfTheOwnBytes: `/SMask`, `/Mask`, a stencil, a missing colour space, one of
##   another kind, `/Decode`, one too short, the number of components, `/ColorTransform`
## jpeg2000: that it is not unpacked, the name of a bare codestream, the check of the first
##   bytes, and the word on `/SMask` and on `/Mask`
## levels: the level of packing
## limitsOfOneImage: one `ImageCount` kept from call to call
## packedStencils: it failed while fax and JBIG2 stencils were refused
## memoryOfALargeOne: with a second copy of the pixels made, the memory passed its bound

import std/[assertions, options, os, osproc, sequtils, strutils, tempfiles]
import nimDeflate/deflate
import nimPDFio
import nimPDFio/images/[ccitt, png]
import ./faxencoder
from ./fuzz/fdocpages import fileOf
from ./fuzz/freadimage import streamObject
from ./timagejbig2text import Layout, encodeText, paint, textHeader
from ./timagejbig2generic import info, region
from ./timagejbig2symbols import dictionary, segment, usual, word

const
  Jpegs = currentSourcePath().parentDir / "data" / "jpeg"
  Named = "/Type/XObject/Subtype/Image"
  Rgb = "/ColorSpace/DeviceRGB/BitsPerComponent 8"
  Gray = "/ColorSpace/DeviceGray/BitsPerComponent 8"
  Dct = "/Filter/DCTDecode"
  Painted = "/X Do"
  Flate = "/Filter/FlateDecode"
  ToRed = "<</FunctionType 2/Domain[0 1]/N 1/C0[1 1 1]/C1[1 0 0]>>"
    ## From white, no ink, to red.

func text(bytes: openArray[byte]): string =
  bytes.mapIt(char(it)).join

func ofBytes(values: openArray[int]): string =
  values.mapIt(char(it)).join

func packed(data: string): string =
  deflate(data.toOpenArrayByte(0, data.high)).text

func size(width, height: int): string =
  "/Width " & $width & "/Height " & $height

proc sample(name: string): string =
  readFile(Jpegs / name)

let
  colourJpeg = sample("ycc420_17x33_q75.jpg")
  colours = sample("ycc420_17x33_q75.rgb")
  grayJpeg = sample("grey_7x5_q75.jpg")
  grays = sample("grey_7x5_q75.stored")

func pdf(entries, data: string, more: openArray[string] = [], first = Named): string =
  ## A file with a page that paints the image, object 5. `more` stands from object 6 on.
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 100 100]>>",
      "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</XObject<</X 5 0 R>>>>>>",
      streamObject("", Painted),
      streamObject(first & entries, data),
    ] & @more
  )

proc listed(r: var PdfReader): PdfImage =
  ## The image of the one page, as a program finds it.
  let page = r.images(r.page(r.readPages, 0))
  doAssert page.images.len == 1, $page
  page.images[0]

proc pixelsOf(
    entries, data: string, more: openArray[string] = [], limits = PdfLimits()
): Pixels =
  var r = openPdf(pdf(entries, data, more), limits)
  r.pixels(r.listed)

proc checkPng(file: ImageFile, p: Pixels) =
  ## The file holds just these pixels.
  doAssert file.kind == ikPng and file.faults == p.faults, $file.faults
  let
    info = pngInfo(file.bytes.toOpenArrayByte(0, file.bytes.high))
    read = readPng(file.bytes).unpack(p.pixels.len + p.alpha.len)
  doAssert (info.width, info.height, read.channels) == (p.width, p.height, p.channels)
  doAssert read.pixels == p.pixels and read.alpha == p.alpha

proc fileOf(entries, data: string, more: openArray[string] = []): ImageFile =
  ## What `imageFile` gives. A PNG file is held against `pixels`.
  var r = openPdf(pdf(entries, data, more))
  let image = r.listed
  result = r.imageFile(image)
  if result.kind == ikPng:
    result.checkPng(r.pixels(image))

proc checkIntoNewFile(p: Pixels) =
  ## `addImage` takes the pixels as they are, and reading its file gives them again.
  var
    d = initPdfDocument()
    c = Content()
  let handle = d.addImage(p.width, p.height, p.channels, p.pixels, p.alpha)
  c.image(handle, 0, 0, 10, 10)
  d.addPage(PageSize(width: 100, height: 100), c)
  d.finish()
  var r = openPdf(d.take)
  let again = r.pixels(r.listed)
  doAssert (again.width, again.height, again.channels) == (
    p.width, p.height, p.channels
  )
  doAssert again.pixels == p.pixels and again.alpha == p.alpha
  doAssert again.faults == {}, $again.faults

template refused(E: typedesc[PdfError], words: string, body: untyped) =
  ## `body` raises exactly this error with these words.
  block:
    var said = "nothing"
    try:
      discard body
    except PdfError as error:
      said = $error.name & ": " & error.msg
    doAssert said.startsWith($E & ": ") and words in said, said

when defined(linux):
  proc peakKiB(): int =
    ## The most memory the program has had in use at once, as the system counts it.
    result = 0
    for line in lines("/proc/self/status"):
      if line.startsWith("VmHWM:"):
        result = parseInt(line.splitWhitespace[1])

  # First, since the peak is that of the whole program.
  block memoryOfALargeOne:
    const Bytes = 3000 * 2000 * 3
    var r = openPdf(pdf(size(3000, 2000) & Rgb & Flate, newString(Bytes).packed))
    let
      image = r.listed
      before = peakKiB()
      p = r.pixels(image)
      taken = (peakKiB() - before) * 1024
    doAssert p.pixels.len == Bytes
    doAssert taken < 4 * Bytes, $(taken / Bytes) & " times the pixels"

block jpegsAsTheyAre:
  for (data, space) in [(colourJpeg, Rgb), (grayJpeg, Gray)]:
    let file = fileOf(size(17, 33) & space & Dct, data)
    doAssert file.kind == ikJpeg and file.bytes == data and file.faults == {}
  doAssert ImageFileKind.mapIt($it) == @["jpg", "png", "jp2", "j2k"]

block plainPixels:
  let p = pixelsOf(size(17, 33) & Rgb & Dct, colourJpeg)
  doAssert (p.width, p.height, p.channels, p.missing) == (17, 33, 3, 0)
  doAssert p.pixels == colours and p.alpha == "" and p.faults == {}
  let gray = pixelsOf(size(7, 5) & Gray & Dct, grayJpeg)
  doAssert (gray.width, gray.height, gray.channels) == (7, 5, 1)
  doAssert gray.pixels == grays and gray.alpha == ""

block whatLeavesTheOwnBytes:
  # Nothing here changes what a viewer shows.
  let more = [streamObject("/N 3", "a profile"), "/DeviceRGB", "[0 1 0 1 0 1]", "1"]
  for entries in [
    "/ColorSpace[/DeviceRGB]", "/ColorSpace/RGB", "/ColorSpace 7 0 R",
    "/ColorSpace[/ICCBased 6 0 R]", "/ColorSpace/DeviceRGB/Decode[0 1 0 1 0 1]",
    "/ColorSpace/DeviceRGB/Decode[0.0 1.0 0.0 1.0 0.0 1.0]",
    "/ColorSpace/DeviceRGB/Decode 8 0 R",
    "/ColorSpace/DeviceRGB/DecodeParms<</ColorTransform 1>>",
    "/ColorSpace/DeviceRGB/DecodeParms<</ColorTransform 9 0 R>>",
    "/ColorSpace/DeviceRGB/SMaskInData 1", "/ColorSpace/DeviceRGB/ImageMask false",
  ]:
    let file = fileOf(size(17, 33) & Dct & entries, colourJpeg, more)
    doAssert file.kind == ikJpeg and file.bytes == colourJpeg, entries
  let gray = fileOf(
    size(7, 5) & Dct & "/ColorSpace[/ICCBased 6 0 R]",
    grayJpeg,
    [streamObject("/N 1", "a profile")],
  )
  doAssert gray.kind == ikJpeg and gray.bytes == grayJpeg

block eachConditionOfTheOwnBytes:
  # The same JPEG with one thing that a viewer of its bytes would not know.
  let
    mask = streamObject(Named & size(17, 33) & Gray, "\x80".repeat(17 * 33))
    stencil = streamObject(Named & size(1, 1) & "/ImageMask true", "\x00")
    calibrated = "[/CalRGB<</WhitePoint[0.95 1 1.09]>>]"
    more = [
      mask,
      stencil,
      streamObject("/N 4", "a profile"),
      streamObject("/Alternate" & calibrated, "a profile"),
    ]
  for (entries, faults) in {
    "/ColorSpace/DeviceRGB/SMask 6 0 R": {},
    "/ColorSpace/DeviceRGB/Mask[0 9 0 9 0 9]": {},
    "/ColorSpace/DeviceRGB/Mask 7 0 R": {ifMask},
    "/ColorSpace/DeviceRGB/SMask 99 0 R": {ifMask},
    "/ColorSpace/DeviceRGB/Decode[1 0 0 1 0 1]": {},
    "/ColorSpace/DeviceRGB/Decode[0 1 0 1 0 0.5]": {},
    "/ColorSpace/DeviceRGB/Decode[0 1]": {ifDecode},
    "/ColorSpace/DeviceRGB/Decode[0 1 0 1 0/A]": {ifDecode},
    "/ColorSpace/DeviceRGB/Decode 3": {ifDecode},
    "/ColorSpace/DeviceRGB/DecodeParms<</ColorTransform 0>>": {},
    "/ColorSpace[/Lab<</WhitePoint[0.95 1 1.09]>>]": {},
    "/ColorSpace" & calibrated: {},
    "/ColorSpace[/ICCBased 9 0 R]": {ifColourSpace},
    "/ColorSpace/DeviceGray": {ifOwnColours},
    "/ColorSpace/DeviceCMYK": {ifOwnColours},
    "/ColorSpace[/ICCBased 8 0 R]": {ifOwnColours, ifColourSpace},
    "": {ifOwnColours},
  }.items:
    let file = fileOf(size(17, 33) & Dct & entries, colourJpeg, more)
    doAssert file.kind == ikPng, entries
    doAssert file.faults == faults, entries & " " & $file.faults
  let gray =
    fileOf(size(7, 5) & Dct & "/ColorSpace[/CalGray<</WhitePoint[1 1 1]>>]", grayJpeg)
  doAssert gray.kind == ikPng and gray.faults == {}
  # Its bytes are no stencil, and there is nothing else to give.
  refused PdfSyntaxError, "a stencil of JPEG data":
    fileOf(size(17, 33) & Dct & Rgb & "/ImageMask true", colourJpeg)

block coloursOfAJpeg:
  let
    inverted = pixelsOf(size(17, 33) & Rgb & Dct & "/Decode[1 0 1 0 1 0]", colourJpeg)
    spot = "/ColorSpace[/Separation/Spot/DeviceRGB " & ToRed & "]"
    tints = pixelsOf(size(7, 5) & Dct & spot, grayJpeg)
    table = toSeq(0 .. 255).mapIt(ofBytes([255 - it, it, 7])).join
    palette = "/ColorSpace[/Indexed/DeviceRGB 255 6 0 R]"
    found = pixelsOf(size(7, 5) & Dct & palette, grayJpeg, [streamObject("", table)])
  for i, value in colours:
    doAssert int(inverted.pixels[i]) == 255 - int(value)
  doAssert tints.channels == 3 and found.channels == 3
  for i, value in grays:
    let rest = 255 - int(value)
    doAssert tints.pixels[3 * i ..< 3 * i + 3] == ofBytes([255, rest, rest])
    doAssert found.pixels[3 * i ..< 3 * i + 3] == ofBytes([rest, int(value), 7])
  for entries in [spot, "/ColorSpace[/Indexed/DeviceRGB 255 6 0 R]"]:
    let file = fileOf(size(7, 5) & Dct & entries, grayJpeg, [streamObject("", table)])
    doAssert file.kind == ikPng

block inksOfAJpeg:
  const
    Inks = "/ColorSpace/DeviceCMYK"
    Inverted = "/Decode[1 0 1 0 1 0 1 0]"
  for (name, across, down, decode) in [
    ("cmyk_17x9_q50.jpg", 17, 9, Inverted),
    ("ycck_32x24_q90.jpg", 32, 24, Inverted),
    ("enc_cmyk_jfif_24x16.jpg", 24, 16, ""),
  ]:
    let
      entries = size(across, down) & Dct & Inks & decode
      p = pixelsOf(entries, sample(name))
    doAssert (p.width, p.height, p.channels) == (across, down, 3) and p.faults == {}
    doAssert fileOf(entries, sample(name)).kind == ikPng

block behindAnotherFilter:
  let twice = size(17, 33) & Rgb & "/Filter[/FlateDecode/DCTDecode]"
  let file = fileOf(twice, colourJpeg.packed)
  doAssert file.kind == ikJpeg and file.bytes == colourJpeg
  # The parameters are those of the last filter.
  let parms = "/DecodeParms[null<</ColorTransform 0>>]"
  doAssert fileOf(twice & parms, colourJpeg.packed).kind == ikPng

block samplesOfEveryDepth:
  # A row of samples, the greatest first.
  const Rows = [
    (1, "\xA0", @[255, 0, 255]),
    (2, "\xD8", @[255, 85, 170]),
    (4, "\xF0\x80", @[255, 0, 136]),
    (8, "\xFF\x00\x80", @[255, 0, 128]),
    (16, "\xFF\xFF\x00\xFF\x80\x01", @[255, 1, 128]),
  ]
  for (bits, row, values) in Rows:
    let entries = size(3, 2) & "/ColorSpace/DeviceGray/BitsPerComponent " & $bits
    let p = pixelsOf(entries, row & row)
    doAssert (p.width, p.height, p.channels) == (3, 2, 1)
    doAssert p.pixels == ofBytes(values & values), $bits & " " & p.pixels.escape
    doAssert fileOf(entries & Flate, packed(row & row)).kind == ikPng
  let rgb = pixelsOf(size(1, 2) & Rgb & Flate, packed("abcdef"))
  doAssert rgb.pixels == "abcdef" and rgb.channels == 3
  let palette = "/ColorSpace[/Indexed/DeviceRGB 2<010203 040506 070809>]"
  let found = pixelsOf(size(3, 1) & palette & "/BitsPerComponent 4", "\x20\x10")
  doAssert found.pixels == ofBytes([7, 8, 9, 1, 2, 3, 4, 5, 6])

block faxAndScan:
  const Bit = "/ColorSpace/DeviceGray/BitsPerComponent 1"
  let
    rows = @["0110000011", "1111100000", "0000000000"]
    fax = rows.encode(CcittParams(k: -1, columns: 10)).toBytes.text
    entries =
      size(10, 3) & Bit & "/Filter/CCITTFaxDecode/DecodeParms<</K -1/Columns 10>>"
    p = pixelsOf(entries, fax)
  doAssert p.pixels == rows.join.mapIt(if it == '1': '\0' else: '\xFF').join
  doAssert fileOf(entries, fax).kind == ikPng

  const
    Upright = Layout(corner: 1)
    Line = [(0, 1, 2), (1, 7, 2), (2, 17, 2)]
  let
    letters = streamObject("", dictionary(1, word))
    page = segment(
      6, 2, Upright.textHeader(60, 20, Line.len) & Upright.encodeText(word, Line), @[1]
    )
    scan = size(60, 20) & Bit & "/Filter/JBIG2Decode/DecodeParms<</JBIG2Globals 6 0 R>>"
    scanned = pixelsOf(scan, info(60, 20) & page, [letters])
    black = Upright.paint(word, Line, 60, 20)
  for y in 0 ..< 20:
    for x in 0 ..< 60:
      doAssert (scanned.pixels[y * 60 + x] == '\0') == (black[y][x] == 1)
  doAssert fileOf(scan, info(60, 20) & page, [letters]).kind == ikPng

block jpeg2000:
  const
    Jpx = "/Width 3/Height 2/Filter/JPXDecode"
    InFile = "\x00\x00\x00\x0CjP  \r\n\x87\n and its boxes"
    Bare = "\xFF\x4F\xFF\x51 and its tiles"
  let mask = streamObject(Named & size(3, 2) & Gray, "abcdef")
  for (data, kind) in [(InFile, ikJp2), (Bare, ikJ2k)]:
    let file = fileOf(Jpx, data)
    doAssert file.kind == kind and file.bytes == data and file.faults == {}
    doAssert fileOf(Jpx & "/SMask 6 0 R", data, [mask]).faults == {ifMask}
    doAssert fileOf(Jpx & "/Mask[0 1]", data).faults == {ifMask}
    # This mask is in the data, and stays there.
    doAssert fileOf(Jpx & "/SMaskInData 1", data).faults == {}
    let behind = size(3, 2) & "/Filter[/FlateDecode/JPXDecode]"
    doAssert fileOf(behind, data.packed).bytes == data
    var r = openPdf(pdf(Jpx, data))
    try:
      discard r.pixels(r.listed)
      doAssert false, "pixels of JPEG 2000"
    except PdfUnsupportedError as error:
      doAssert error.feature == "JPXDecode"
  for data in ["", "\xFF\x4F", "\x00\x00\x00\x0CjP", colourJpeg]:
    refused PdfSyntaxError, "no JPEG 2000":
      fileOf(Jpx, data)

block stencils:
  const Mask = "/ImageMask true"
  let p = pixelsOf(size(9, 2) & Mask, "\x55\x00\xAA\x80")
  doAssert (p.width, p.height, p.channels) == (9, 2, 1)
  doAssert p.pixels == "\0".repeat(18)
  doAssert p.alpha == "\xFF\0\xFF\0\xFF\0\xFF\0\xFF" & "\0\xFF\0\xFF\0\xFF\0\xFF\0"
  let turned = pixelsOf(size(9, 2) & Mask & "/Decode[1 0]", "\x55\x00\xAA\x80")
  doAssert turned.alpha == p.alpha.mapIt(char(255 - int(it))).join
  let cut = pixelsOf(size(9, 2) & Mask, "\x55\x00")
  doAssert cut.alpha == p.alpha[0 ..< 9] & "\0".repeat(9) and cut.faults == {ifSamples}
  doAssert fileOf(size(9, 2) & Mask, "\x55\x00\xAA\x80").kind == ikPng
  p.checkIntoNewFile
  refused PdfSyntaxError, "no whole row":
    pixelsOf(size(9, 2) & Mask & "/Filter/CCITTFaxDecode", "")

proc viewed(
    entries, data: string, more: openArray[string], width, height: int
): seq[string] =
  ## Which pixels of the image each viewer that is here paints black, over a white page.
  ## Four points to a pixel, so that the middle of each is no matter of rounding.
  const Zoom = 4
  let
    (across, down) = (width * Zoom, height * Zoom)
    content = "q " & $across & " 0 0 " & $down & " 0 0 cm /X Do Q"
    file = fileOf(
      @[
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 " & $across & " " & $down & "]>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</XObject<</X 5 0 R>>>>>>",
        streamObject("", content),
        streamObject(Named & entries, data),
      ] & @more
    )
    folder = createTempDir("stencil", "")
    input = folder / "page.pdf"
    output = folder / "page.pgm"
  defer:
    removeDir(folder)
  writeFile(input, file)
  result = @[]
  for (name, args) in [
    (
      "mutool",
      @["draw", "-q", "-r", "72", "-A", "0", "-c", "gray", "-o", output, input],
    ),
    (
      "pdftoppm",
      @[
        "-r",
        "72",
        "-gray",
        "-aa",
        "no",
        "-aaVector",
        "no",
        "-singlefile",
        input,
        folder / "page",
      ],
    ),
  ]:
    let tool = findExe(name)
    if tool.len == 0:
      echo "Skipping the stencils in ", name
    else:
      discard execProcess(tool, args = args, options = {poStdErrToStdOut})
      let
        image = readFile(output)
        header = "P5\n" & $across & " " & $down & "\n255\n"
      doAssert image.startsWith(header), name & ": " & image[0 ..< min(20, image.len)]
      var painted = newString(width * height)
      for y in 0 ..< height:
        for x in 0 ..< width:
          let at = (y * Zoom + Zoom div 2) * across + x * Zoom + Zoom div 2
          painted[y * width + x] = if image[header.len + at] < '\x80': '\xFF' else: '\0'
      result.add painted
      removeFile(output)

block packedStencils:
  const
    Width = 61
    Height = 40
    G4 = "/K -1/Columns 61"
    Upright = Layout(corner: 1)
    Line = [(0, 1, 2), (1, 7, 2), (2, 17, 2)]
  var rows: seq[string] = @[]
  for y in 0 ..< Height:
    var row = '0'.repeat(Width)
    for x in 0 ..< Width:
      if (x * x + 3 * y * y) mod 97 < 40 or (x + 2 * y) mod 23 < 5:
        row[x] = '1'
    rows.add row
  proc fax(k: int): string =
    rows.encode(CcittParams(k: k, columns: Width)).toBytes.text

  func faxed(parms: string, more = ""): string =
    size(Width, Height) & "/ImageMask true" & more &
      "/Filter/CCITTFaxDecode/DecodeParms<<" & parms & ">>"

  let
    g4 = fax(-1)
    inked = rows.join.mapIt(if it == '1': '\xFF' else: '\0').join
    blank = inked.mapIt(char(255 - int(it))).join
    letters = streamObject("", dictionary(1, word))
    text =
      info(60, 20) &
      segment(
        6,
        2,
        Upright.textHeader(60, 20, Line.len) & Upright.encodeText(word, Line),
        @[1],
      )
    black = Upright.paint(word, Line, 60, 20)
    scan = size(60, 20) & "/ImageMask true/Filter/JBIG2Decode"
    shared = scan & "/DecodeParms<</JBIG2Globals 6 0 R>>"
    generic = info(60, 20) & segment(38, 2, black.region(usual(0)))
  var scanned = ""
  for row in black:
    for pixel in row:
      scanned.add(if pixel == 1: '\xFF' else: '\0')

  proc check(
      entries, data: string,
      cover: string,
      more: openArray[string] = [],
      width = Width,
      height = Height,
  ) =
    let p = pixelsOf(entries, data, more)
    doAssert (p.width, p.height, p.channels, p.faults) == (width, height, 1, {}),
      entries
    doAssert p.pixels == '\0'.repeat(width * height) and p.alpha == cover, entries
    doAssert fileOf(entries, data, more).kind == ikPng
    for painted in viewed(entries, data, more, width, height):
      doAssert painted == cover, entries

  check(faxed(G4), g4, inked)
  check(faxed(G4 & "/BlackIs1 true"), g4, blank)
  check(faxed(G4, "/Decode[1 0]"), g4, blank)
  check(faxed(G4 & "/BlackIs1 true", "/Decode[1 0]"), g4, inked)
  check(faxed("/Columns 61"), fax(0), inked)
  check(faxed("/K 4/Columns 61"), fax(4), inked)
  check(shared, text, scanned, [letters], 60, 20)
  check(scan, generic, scanned, width = 60, height = 20)

  # Where the data ends nothing is painted. MuPDF paints there, so only the rows that
  # there are stand against the viewers.
  let
    half = g4[0 ..< g4.len div 2]
    cut = pixelsOf(faxed(G4), half)
    there = cut.alpha.rfind('\xFF') div Width * Width
  doAssert cut.faults == {ifSamples} and there in 10 * Width .. 30 * Width
  doAssert cut.alpha[0 ..< there] == inked[0 ..< there]
  doAssert cut.alpha[there + Width .. ^1] == '\0'.repeat(inked.len - there - Width)
  doAssert fileOf(faxed(G4), half).kind == ikPng
  for painted in viewed(faxed(G4), half, [], Width, Height):
    doAssert painted[0 ..< there] == inked[0 ..< there]

block softMasks:
  const Masked = "/SMask 6 0 R"
  proc masked(across, down: int, data: string, entries = Gray, width = 4): Pixels =
    ## A gray image of `width` by 4 pixels with this mask.
    pixelsOf(
      size(width, 4) & Gray & Masked,
      "abcdefghijklmnop",
      [streamObject(Named & size(across, down) & entries, data)],
    )

  let same = masked(4, 4, "ABCDEFGHIJKLMNOP")
  doAssert same.alpha == "ABCDEFGHIJKLMNOP" and same.pixels == "abcdefghijklmnop"
  doAssert masked(4, 4, "ABCDE").alpha == "ABCD" & "\xFF".repeat(12) # Its rows end.

  # Smaller: each cell over four pixels. With a row that its data lacks: opaque.
  doAssert masked(2, 2, "ABCD").alpha == "AABBAABBCCDDCCDD"
  let short = masked(2, 2, "AB")
  doAssert short.alpha == "AABBAABB" & "\xFF".repeat(8)
  doAssert short.faults == {ifMaskMended}
  # The pixel in the middle of three has its centre in the second half.
  doAssert masked(2, 4, "ABCDEFGH", width = 3).alpha == "ABBCDDEFFGHH"

  # Larger: it comes halved, so its cells are not its pixels.
  for times in [2, 3, 4, 8]:
    var large = ""
    for row in ["ABCD", "EFGH", "IJKL", "MNOP"]:
      large.add row.mapIt(repeat(it, times)).join.repeat(times)
    let p = masked(4 * times, 4 * times, large)
    doAssert p.alpha == "ABCDEFGHIJKLMNOP", $times & ": " & p.alpha.escape
    doAssert masked(4 * times, 4 * times, large[0 ..< large.len div 2]).alpha ==
      "ABCDEFGH" & "\xFF".repeat(8), $times

  let matted = masked(2, 2, "ABCD", Gray & "/Matte[0]")
  doAssert matted.faults == {ifMatte} and matted.alpha == "AABBAABBCCDDCCDD"
  for p in [same, short, matted]:
    p.checkIntoNewFile

  let photo = pixelsOf(
    size(17, 33) & Rgb & Dct & Masked,
    colourJpeg,
    [streamObject(Named & size(1, 1) & Gray, "\x80")],
  )
  doAssert photo.pixels == colours and photo.alpha == "\x80".repeat(17 * 33)

block colourKeys:
  let p = pixelsOf(size(3, 2) & Gray & "/Mask[98 99]", "abcdef")
  doAssert p.pixels.len == 6 and p.alpha == "\xFF\0\0\xFF\xFF\xFF"
  # Rows that lack data are seen through as well.
  let cut = pixelsOf(size(3, 3) & Gray & "/Mask[98 99]", "abcdef")
  doAssert cut.alpha == p.alpha & "\0\0\0" and cut.pixels.len == 9

block cutAndDamaged:
  let
    entries = size(4, 4) & Gray
    cut = pixelsOf(entries, "abcdefghij")
  doAssert (cut.width, cut.height) == (4, 4)
  doAssert cut.pixels == "abcdefgh" & "\0".repeat(8)
  doAssert cut.alpha == "\xFF".repeat(8) & "\0".repeat(8)
  doAssert cut.faults == {ifSamples}
  doAssert fileOf(entries, "abcdefghij").faults == {ifSamples}
  cut.checkIntoNewFile
  # Seen through below its data also where the mask goes on.
  for mask in [(4, 4), (1, 1), (2, 2)]:
    let
      data = streamObject(Named & size(mask[0], mask[1]) & Gray, "\x80".repeat(16))
      masked = pixelsOf(entries & "/SMask 6 0 R", "abcdefghij", [data])
    doAssert masked.alpha == "\x80".repeat(8) & "\0".repeat(8), $mask

  let
    noise = toSeq(0 ..< 100 * 100).mapIt(char((it * it * 31 + it div 7) and 255)).join
    half = noise.packed[0 ..< noise.packed.len div 2]
    damaged = pixelsOf(size(100, 100) & Gray & Flate, half)
    rows = damaged.alpha.count('\xFF') div 100
  doAssert rows in 1 .. 99 and damaged.faults == {ifSamples}
  doAssert damaged.pixels == noise[0 ..< rows * 100] & "\0".repeat((100 - rows) * 100)

  # The bytes of a JPEG are given unchecked. Unpacked, its lower rows are missing.
  let
    whole = sample("ycc420_64x48_q95.jpg")
    part = whole[0 ..< whole.len div 2]
    photo = size(64, 48) & Rgb & Dct
    file = fileOf(photo, part)
    unpacked = pixelsOf(photo, part)
  doAssert file.kind == ikJpeg and file.bytes == part and file.faults == {}
  doAssert unpacked.faults == {ifSamples} and unpacked.alpha.endsWith("\0")
  doAssert unpacked.alpha.startsWith("\xFF") and unpacked.pixels.len == 64 * 48 * 3
  # Not a JPEG at all.
  refused PdfError, "JPEG":
    fileOf(photo, "no picture")

block claimedHeight:
  # Three bytes of data must not take memory for the rows that the dictionary claims.
  for entries in [Gray, "/ImageMask true"]:
    refused PdfLimitError, "maxDecodedStreamBytes":
      pixelsOf(size(1, 2_000_000_000) & entries, "abc")

block withoutASize:
  for (across, down) in [(0, 0), (0, 5), (5, 0), (-3, 5)]:
    refused PdfSyntaxError, "size of":
      pixelsOf(size(across, down) & Gray, "abc")
  # A JPEG knows its own.
  let p = pixelsOf(size(0, 0) & Rgb & Dct, colourJpeg)
  doAssert (p.width, p.height) == (17, 33) and p.faults == {ifSize}

block noImageAnyMore:
  # Another object stands where the list found an image.
  var r = openPdf(
    pdf(
      size(1, 1) & Gray,
      "a",
      [
        "<</Subtype/Image>>",
        "null",
        streamObject("/ImageMask true/Width 8/Height 1", "a"),
        streamObject(size(1, 1) & Gray & "/Subtype/Form", "a"),
      ],
    )
  )
  for (num, words) in [
    (4, "object 4 is no image"),
    (6, "object 6 is no stream"),
    (7, "object 7 is no stream"),
    (8, "object 8 is no image"),
    (9, "object 9 is no image"),
    (99, "object 99 is no stream"),
    (0, "object 0 is no stream"),
  ]:
    let image =
      PdfImage(id: PdfRef(num: int32(num)), width: 8, height: 1, isStencil: true)
    refused PdfSyntaxError, words:
      r.pixels(image)
    refused PdfSyntaxError, words:
      r.imageFile(image)
  doAssert r.pixels(r.listed).pixels == "a" # The reader goes on.

block fromAnotherReader:
  # The object of that number, whole, with its own size and kind: never a mix of the two.
  var
    first = openPdf(pdf(size(3, 2) & Gray, "abcdef"))
    other = openPdf(pdf(size(9, 1) & "/ImageMask true", "\x55\x00"))
    empty = openPdf(fileOf(@["<</Type/Catalog/Pages 2 0 R>>"]))
  let
    image = first.listed
    stencil = other.listed
  doAssert other.pixels(image) == other.pixels(stencil)
  doAssert first.pixels(stencil).pixels == "abcdef"
  refused PdfSyntaxError, "object 5 is no stream":
    empty.pixels(image)

block limitsOfOneImage:
  let entries = size(20, 10) & Rgb
  for limit in [599, 600]:
    var r =
      openPdf(pdf(entries, "a".repeat(600)), PdfLimits(maxDecodedStreamBytes: limit))
    let image = r.listed
    if limit < 600:
      refused PdfLimitError, "maxDecodedStreamBytes":
        r.pixels(image)
      refused PdfLimitError, "maxDecodedStreamBytes":
        r.imageFile(image)
    else:
      doAssert r.pixels(image).pixels.len == 600

  # Each call counts for itself, also for another image, which a count of both would
  # refuse. One that is too large by itself is refused.
  var r = openPdf(
    pdf(entries, "a".repeat(600), [streamObject(Named & entries, "b".repeat(600))]),
    PdfLimits(maxImageBytes: 700),
  )
  let images = [r.listed, PdfImage(id: PdfRef(num: 6))]
  for i in 1 .. 100:
    let image = images[i mod 2]
    doAssert r.pixels(image).pixels.len == 600
    doAssert r.imageFile(image).kind == ikPng
  refused PdfLimitError, "maxImageBytes":
    pixelsOf(entries, "a".repeat(600), limits = PdfLimits(maxImageBytes: 599))

  # The function of a colour space counts while the space is read, too.
  let spots = "/ColorSpace[/Indexed[/Separation/Spot/DeviceRGB " & ToRed & "]255 6 0 R]"
  var tinted = openPdf(
    pdf(size(7, 5) & Dct & spots, grayJpeg, [streamObject("", "a".repeat(256))]),
    PdfLimits(maxTintEvaluations: 100),
  )
  refused PdfLimitError, "maxTintEvaluations":
    tinted.imageFile(tinted.listed)

block levels:
  let data = "abcd".repeat(1000)
  var r = openPdf(pdf(size(40, 100) & Gray, data))
  let image = r.listed
  doAssert r.imageFile(image, 0).bytes.len > 4000
  doAssert r.imageFile(image).bytes.len < 1000

block jpegIntoNewFile:
  # `addJpeg` states the colour transform that the data has, and it is a JPEG again.
  for data in [colourJpeg, sample("rgb_33x17_q90.jpg"), grayJpeg]:
    var
      d = initPdfDocument()
      c = Content()
    c.image(d.addJpeg(data), 0, 0, 10, 10)
    d.addPage(PageSize(width: 100, height: 100), c)
    d.finish()
    var r = openPdf(d.take)
    let file = r.imageFile(r.listed)
    doAssert file.kind == ikJpeg and file.bytes == data
