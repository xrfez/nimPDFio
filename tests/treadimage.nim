## Checks the way from an image of a file to halved cells. Before the module existed, importing
## it failed.
##
## The cells are held against `decodeImage` of the whole image, whose own test has the colours,
## and means worked out slowly.
##
## Guards, each removed alone, and the block that then failed. The whole rows, what is told of
## missing ones: `rowsOfData`; of damage: `jpegsCutAndDamaged`; a size below 1: `sizes`; the
## range of the bits, whole numbers of 32 bits, the word on bits: `bits`; the missing colour
## space, the ink None, the word on tints: `noColourToGoBy`; the word on a space:
## `coloursBitsAndHalvings`; an entry and a word on `/Decode`: `decodes`; the word on a
## palette, which `readSpace` reads: `palettes`; what the colour space of an image took,
## counted for the page, and apart from the image's data: `paletteOfManyImages`; counted
## when the space is refused, at either limit: `paletteRefused`; a stencil, the size, the components
## and the missing space of a JPEG: `jpegs`; the limits on samples, cells and rows, four inks
## in a row, the count of a JPEG: `limitsOfOneImage`; the count of unpacked data:
## `countedOnce`, as for the check before unpacking ("unpacked past the limit"), counting
## again, an image read before the limit, and one refused at it; the count that the caller
## starts for a page: `pageAfterPage`; data refused at its own limit: `refusedAtItsLimit`;
## the size that the inflater is told, with and without a predictor: `memoryOfOneImage`;
## the other filters: `packedOtherwise`; the word on masks: `masks`; no stream: `noStream`.
## Soft masks, no stream, the image itself, not gray, a stencil, a mask that raises an error:
## `softMasksNotUsed`; its numbers under /CalGray, a word on /Matte: `softMasks`; the word on
## one that was mended, opaque where its data ends: `softMaskCut`; sized by its own:
## `softMaskOfAnotherSize`; as many pixels as one stream may give: `softMaskPastALimit`, as
## for the count before unpacking; a colour space that counts by itself, a mask counted for
## each image: `softMaskCounts`, the second also `largeMaskUnderMany`.
## Colour keys, that one is read, what is no key, an odd count, too few numbers, what is no
## number, the word on one too many and on reals, a reference in it, fractions not cut off, one
## that hides nothing: `colourKeys`; the word on a masked stencil: `masks`,
## `colourKeysOfAnySamples`; the soft mask beside it: `softMasks`, `softMasksNotUsed`.
## Fax and JBIG2 data of a stencil, read without a colour space and bits: `packedStencils`,
## which failed while they were refused, and with either word on them asked of a stencil.
## Fax data. Each entry of its parameters, by reference, a
## missing one that is no fault, a note on one of a wrong kind, a width below 1:
## `faxParameters`, some also `faxes`; the width of its own, wider rows cut off and only
## those, no rows below the image, `/Rows` without `/EndOfBlock` and only one above 0, the
## image's height, its size: `faxesOfAnotherSize`; the word on its bits: `faxesOfOtherColours`;
## its count and limit, no more rows than the data has bits: `limitsOfAFax`.
## JBIG2 data, which was refused by name before `scans`;
## letters under `/JBIG2Globals` that are no stream or an image, and the note:
## `scansWithoutTheirLetters`; the page's height, rows below the image, wider rows:
## `scansOfAnotherSize`; more pages than one: `scansOutOfTheOrdinary`; rows that are not
## certain, and that perhaps cut is not cut: `scansCutAndDamaged`; nothing decoded of what
## is refused by name: `scansRefusedAtOnce`; letters decoded once for the
## images in a row, counted, and dropped: `scansOfOneBook`; a pixel that counts as a byte, what
## a refused page and refused letters count, both forgotten together, the count of the
## rows: `limitsOfAScan`; what a page counts for pixels, shown or not: of letters
## `scansOfOneBook`, of regions, of one refused behind them, more than the limit when more was
## done, and nothing more for one refused at once: `scansOfManyPixels`.
## The calls of functions: one count for the pixels, `tintsOfAPhotograph`, for the images of a
## page, each once, also when it is refused, and for a mask: `tintsOfManyImages`; beside the
## pixels of JBIG2 data, neither count taken for the other: `scanInAHeavyInk`. It failed
## without the pixels in what the data counts, without the tints of a refused image, and with
## the data of an image forgotten that is refused for its tints.
## A refused image forgotten whole, its data: `sameImageAgain`, `paletteRefused`; its
## colours: `sameImageAgain`; when the count refuses it: `coloursThatDoNotFit`.

import std/[assertions, importutils, options, os, random, sequtils, strutils]
import nimDeflate/deflate
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[imagesamples, interpret, list, readimage]
import nimPDFio/images/[ccitt, dct, jbig2, raw]
import nimPDFio/paint/[color, images]
import ./[faxencoder, timagejbig2text]
from ./timagejbig2generic import Coding, blank, encode, info, region, regionHeader
from ./timagejbig2symbols import Letter, dictionary, header, segment, usual, word
from ./fuzz/fdocpages import fileOf
from ./fuzz/fdrawpage import limited, pageFile
from ./fuzz/freadimage import checkImage, imageSeeds, slowMeans, streamObject

const
  Jpegs = currentSourcePath().parentDir / "data" / "jpeg"
  Gray8 = "/ColorSpace/DeviceGray/BitsPerComponent 8"
  Rgb8 = "/ColorSpace/DeviceRGB/BitsPerComponent 8"
  Image = PdfRef(num: 2) ## Where `imageFile` puts it.

func bytes(text: string): seq[byte] =
  @(text.toOpenArrayByte(0, text.high))

func text(data: openArray[byte]): string =
  substr(data.toOpenArrayChar(0, data.high))

func imageFile(entries, data: string, more: openArray[string] = []): string =
  ## A file with the image as object 2 and `more` from object 3 on.
  fileOf(@["<</Type/Catalog>>", streamObject(entries, data)] & @more)

proc read(
    entries, data: string,
    width, height: int,
    halvings = 0,
    more: openArray[string] = [],
    isStencil = false,
    limits = PdfLimits(),
): ReducedImage =
  var r = openPdf(imageFile(entries, data, more), limits)
  var count = ImageCount()
  let image = DrawImage(
    id: Image, width: int32(width), height: int32(height), isStencil: isStencil
  )
  result = r.readImage(image, halvings, count)

template leftOut(E: typedesc, words: string, body: untyped) =
  ## Checks that `body` raises exactly this error, with these words in its message.
  block:
    var said = "nothing"
    try:
      discard body
    except PdfError as error:
      said = $error.name & ": " & error.msg
    doAssert said.startsWith($E & ": ") and words in said, said

func noise(count: int): string =
  var random = initRand(11)
  result = newString(count)
  for value in result.mitems:
    value = char(random.rand(255))

func imageAt(num: int, side = 10): DrawImage =
  DrawImage(id: PdfRef(num: int32(num)), width: int32(side), height: int32(side))

when declared(getMaxMem): # Missing with -d:useMalloc, as under AddressSanitizer.
  block memoryOfOneImage:
    # The peak: this block stands before any that takes much. An inflater that is not told
    # the size doubles its memory step by step, and nearly three times the image stays taken.
    const
      Side = 1000
      Size = Side * Side * 3
    let
      pixels = bytes(noise(Side).repeat(Side * 3))
      # Each row adds the same to the one above. Not zeros: 1 KB of them would unpack to
      # all there is, and the inflater never reserves more than its data can give.
      ups = bytes(('\x02' & noise(Side * 3)).repeat(Side))
      up = "/DecodeParms<</Predictor 12/Colors 3/Columns " & $Side & ">>"
    const Flate = Rgb8 & "/Filter/FlateDecode"
    let files =
      [imageFile(Flate, deflate(pixels).text), imageFile(Flate & up, deflate(ups).text)]
    # Counted from here on for both: what the first leaves free, the second takes again.
    # With a predictor the rows stand twice, before and after it is undone.
    let start = getMaxMem()
    for (file, parms, copies) in [(files[0], "", 1), (files[1], up, 2)]:
      var r = openPdf(file)
      var count = ImageCount()
      let image = r.readImage(imageAt(2, Side), 3, count)
      let taken = getMaxMem() - start
      doAssert image.rows == Side and image.faults == {} and count.bytes >= Size, parms
      doAssert taken in copies * Size .. copies * Size + Size div 2,
        parms & " took " & $taken & " bytes for " & $Size
    # A dictionary that claims 30,000 rows for these: no more is reserved than one stream
    # may give, and of that only what the data fills is used.
    const Limit = 4 * Size
    var r = openPdf(
      imageFile(Rgb8 & "/Filter/FlateDecode", deflate(pixels).text),
      PdfLimits(maxDecodedStreamBytes: Limit),
    )
    var count = ImageCount()
    let before = getMaxMem()
    let image =
      r.readImage(DrawImage(id: Image, width: int32(Side), height: 30_000), 3, count)
    let taken = getMaxMem() - before
    doAssert image.rows == Side and image.faults == {ifSamples} and count.bytes == Size
    doAssert taken < Limit + 2 * Size, "took " & $taken & " bytes for " & $Size
    # A size whose bytes fit no number is no fault of the program.
    leftOut PdfSyntaxError, "no whole row":
      read("/ColorSpace/DeviceCMYK/BitsPerComponent 16", "x", high(int32), high(int32))

block fromTheList:
  const Entries = "/Subtype/Image/Width 2/Height 2" & Rgb8 & "/Filter/FlateDecode"
  let packed = deflate(bytes("\x00\x10\x20\x02\x10\x20\x04\x10\x20\x06\x10\x20")).text
  var r = openPdf(
    pageFile(
      ["9 0 0 9 0 0 cm /Im0 Do"],
      "<</XObject<</Im0 8 0 R>>>>",
      [streamObject(Entries, packed)],
    )
  )
  let page = r.drawList(r.page(r.readPages, 0))
  var count = ImageCount()
  let image = r.readImage(page.list.sources[0], 1, count)
  doAssert count.bytes == 12
  doAssert image.colour ==
    Plane(
      width: 1,
      height: 1,
      channels: 3,
      halvings: 1,
      fullWidth: 2,
      fullHeight: 2,
      bytes: @[byte 3, 16, 32],
    )
  doAssert image.rows == 2 and image.faults == {} and image.alpha == Plane()
  doAssert r.notes.len == 0

block coloursBitsAndHalvings:
  # More pixels than are converted at a time, so that the bands have to join.
  const (Width, Height) = (301, 230)
  let tint =
    "[/Separation/Spot/DeviceRGB<</FunctionType 2/Domain[0 1]/N 1/C0[1 1 1]/C1[1 0 0]>>]"
  for (name, space, faults) in [
    ("/DeviceGray", DeviceGray, {}),
    ("/DeviceRGB", DeviceRgb, {}),
    ("/DeviceCMYK", DeviceCmyk, {}),
    ("[/CalGray<</WhitePoint[1 1 1]/Gamma 2>>]", initCalGray([1.0, 1, 1], 2), {}),
    ("[/CalRGB<</WhitePoint[1 1 1]>>]", initCalRgb([1.0, 1, 1]), {}),
    ("[/Lab<</WhitePoint[.9 1 .8]>>]", initLab([0.9, 1, 0.8]), {}),
    ("[/ICCBased 3 0 R]", DeviceRgb, {ifColourSpace}),
    ("4 0 R", DeviceGray, {}),
    (
      "[/Indexed/DeviceRGB 2<102030405060708090>]",
      initIndexed(DeviceRgb, 2, [byte 16, 32, 48, 64, 80, 96, 112, 128, 144]),
      {},
    ),
  ]:
    for bits in [1, 2, 3, 4, 8, 16]:
      let
        rowBytes = (Width * space.componentCount * bits + 7) div 8
        samples = noise(rowBytes * Height)
        whole = decodeImage(
          RawImage(
            width: Width,
            height: Height,
            components: space.componentCount,
            bitsPerComponent: bits,
            samples: samples,
            decodedRows: Height,
          ),
          space,
          [],
          [],
          high(int),
        )
      for halvings in [0, 3]:
        let
          entries = "/ColorSpace " & name & "/BitsPerComponent " & $bits
          image = read(
            entries,
            samples,
            Width,
            Height,
            halvings,
            [streamObject("/N 3", ""), "/DeviceGray"],
          )
          wanted =
            if halvings == 0:
              whole.pixels
            else:
              whole.pixels.slowMeans(Width, whole.channels, halvings)
        doAssert image.colour.bytes == wanted, name & " of " & $bits & " bits"
        doAssert image.colour.channels == whole.channels
        doAssert image.faults == faults, name & ": " & $image.faults
  let spot = read("/BitsPerComponent 8/ColorSpace" & tint, "\x00\xFF\x33", 3, 1)
  doAssert spot.colour.bytes == @[byte 255, 255, 255, 255, 0, 0, 255, 204, 204]

block palettes:
  const Three = "[/Indexed/DeviceGray 2 "
  # Index 3 and 255 lie past the table and take its last colour.
  for table in ["<0A141E>]", "3 0 R]"]:
    let image = read(
      "/BitsPerComponent 8/ColorSpace" & Three & table,
      "\x00\x01\x02\x03\xFF",
      5,
      1,
      more = [streamObject("", "\x0A\x14\x1E")],
    )
    doAssert image.colour.bytes ==
      @[byte 10, 10, 10, 20, 20, 20, 30, 30, 30, 30, 30, 30, 30, 30, 30]
    doAssert image.faults == {}
  for spec in [
    "[/Indexed/DeviceGray/None<0A141E>]", # No highest index.
    "[/Indexed/DeviceGray 9<0A141E>]", # A table that ends early.
    "[/I/DeviceGray 2<0A141E>]",
    "[/Indexed/G 2<0A141E>]",
  ]:
    let image = read("/BitsPerComponent 8/ColorSpace" & spec, "\x02\x01", 2, 1)
    doAssert image.colour.bytes == @[byte 30, 30, 30, 20, 20, 20], spec
    doAssert image.faults == {ifColourSpace}, spec
  # Bytes past the last colour are of no interest.
  let longer =
    read("/BitsPerComponent 8/ColorSpace[/Indexed/G 1<0A141E>]", "\x00\x01", 2, 1)
  doAssert longer.colour.bytes == @[byte 10, 10, 10, 20, 20, 20]
  for (spec, words) in {
    "[/Indexed/DeviceGray 2<>]": "without a colour",
    "[/Indexed/DeviceGray 2 7]": "without a table",
    "[/Indexed[/Indexed/DeviceGray 0<00>]0<00>]": "has /Indexed as its base",
    "[/Indexed/Pattern 0<00>]": "has /Pattern as its base",
  }:
    leftOut PdfSyntaxError, words:
      read("/BitsPerComponent 8/ColorSpace" & spec, "\x00", 1, 1)
  leftOut PdfSyntaxError, "fewer than four entries":
    read("/BitsPerComponent 8/ColorSpace[/Indexed/DeviceGray 2]", "\x00", 1, 1)
  leftOut PdfSyntaxError, "without a table":
    read("/BitsPerComponent 8/ColorSpace[/Indexed/DeviceGray 2 null]", "\x00", 1, 1)
  limited("maxColourBytes"):
    discard read(
      "/BitsPerComponent 8/ColorSpace" & Three & "3 0 R]",
      "\x00",
      1,
      1,
      more = [streamObject("", newString(2000))],
      limits = PdfLimits(maxColourBytes: 1000),
    )

block rowsOfData:
  for (data, rows, faults) in [
    ("\x01\x02\x03\x04\x05\x06\x07\x08", 4, {}),
    ("\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0A\x0B", 4, {}), # Too much.
    ("\x01\x02\x03\x04\x05\x06", 3, {ifSamples}),
    ("\x01\x02\x03\x04\x05", 2, {ifSamples}), # Half a row counts as none.
  ]:
    let image = read(Gray8, data, 2, 4)
    doAssert image.rows == rows and image.colour.fullHeight == 4
    doAssert image.colour.height == rows, "rows without data were made up"
    doAssert image.colour.bytes == bytes(data[0 ..< 2 * rows])
    doAssert image.faults == faults
  # The mean of the rows that are there, without white from below.
  let halved = read(Gray8, "\x01\x03\x05\x07\x0A\x0C", 2, 4, 1)
  doAssert halved.colour.bytes == @[byte 4, 11] and halved.colour.height == 2
  for data in ["", "\x01"]:
    leftOut PdfSyntaxError, "no whole row":
      read(Gray8, data, 2, 4)

block cutFlate:
  let
    samples = noise(100 * 80)
    packed = deflate(bytes(samples)).text
  var r =
    openPdf(imageFile(Gray8 & "/Filter/FlateDecode", packed[0 ..< packed.len div 2]))
  var count = ImageCount()
  let image = r.readImage(DrawImage(id: Image, width: 100, height: 80), 0, count)
  doAssert image.rows in 30 .. 40 and image.faults == {ifSamples}
  doAssert image.colour.bytes == bytes(samples[0 ..< 100 * image.rows])
  doAssert r.notes == @[PdfNote(what: nkDataCut, num: 2)]

block sizes:
  for halvings in [0, 1, 8, 1000]:
    let dot = read(Gray8, "\x07", 1, 1, halvings).colour
    doAssert dot.bytes == @[byte 7] and dot.halvings == 0
  let line = read(Gray8, noise(4000), 1, 4000, 8).colour
  doAssert (line.width, line.height, line.halvings) == (1, 16, 8)
  doAssert line.bytes == bytes(noise(4000)).slowMeans(1, 1, 8)
  doAssert read(Gray8, noise(1000), 100, 10, 20).colour.halvings == 7
  for (width, height) in [(0, 5), (5, 0), (-1, 5)]:
    leftOut PdfSyntaxError, "size of " & $width & " x " & $height:
      read(Gray8, "\x00\x00\x00\x00\x00", width, height)

block farTooLarge:
  # Some 100 bytes that say to be 2.7 GB. A row takes 90,000, so that what is there is one.
  let packed = deflate(newSeq[byte](95_000)).text
  doAssert packed.len < 150
  let before = getMaxMem()
  let image = read(Rgb8 & "/Filter/FlateDecode", packed, 30_000, 30_000)
  doAssert image.rows == 1 and image.colour.bytes.len == 90_000
  doAssert image.colour.fullHeight == 30_000 and image.faults == {ifSamples}
  doAssert getMaxMem() - before < 16 * 1024 * 1024, "memory for rows that are not there"
  # A JPEG of a few bytes that says the same.
  var jpeg = readFile(Jpegs / "enc_grey_h2v2_20x20.jpg")
  let frame = jpeg.find("\xFF\xC0")
  for at in [frame + 5, frame + 7]:
    jpeg[at] = char(9_000 shr 8)
    jpeg[at + 1] = char(9_000 and 255)
  leftOut PdfError, "9000 x 9000 pixels in":
    read("/Filter/DCTDecode", jpeg, 9_000, 9_000)
  doAssert getMaxMem() - before < 16 * 1024 * 1024,
    "memory for a JPEG that is not there"

block bits:
  for entry in [
    "", "/BitsPerComponent null", "/BitsPerComponent/Eight", "/BitsPerComponent 7.5",
    "/BitsPerComponent 99999999999999999999999",
  ]:
    let image = read("/ColorSpace/DeviceGray" & entry, "\x01\x02", 2, 1)
    doAssert image.colour.bytes == @[byte 1, 2] and image.faults == {ifBits}, entry
  for wrong in ["0", "17", "-8", "2147483647"]:
    leftOut PdfSyntaxError, wrong & " bits a component":
      read("/ColorSpace/DeviceGray/BitsPerComponent " & wrong, "\x01\x02", 2, 1)

block decodes:
  for (decode, first, faults) in [
    ("[1 0]", 254, {}),
    ("[1 0 9 9 9]", 254, {}),
    ("[0 .5]", 0, {}),
    ("null", 1, {}),
    ("[1]", 1, {ifDecode}),
    ("[]", 1, {ifDecode}),
    ("[1/x]", 1, {ifDecode}),
    ("7", 1, {ifDecode}),
  ]:
    let image = read(Gray8 & "/Decode " & decode, "\x01\xFF", 2, 1)
    doAssert image.colour.bytes[0] == byte(first), decode & ": " & $image.colour.bytes
    doAssert image.faults == faults, decode

block noColourToGoBy:
  leftOut PdfSyntaxError, "no colour space":
    read("/BitsPerComponent 8", "\x00", 1, 1)
  leftOut PdfSyntaxError, "no colour space":
    read("/BitsPerComponent 8/ColorSpace 9 0 R", "\x00", 1, 1)
  leftOut PdfSyntaxError, "PDF has no colour space /CS0":
    read("/BitsPerComponent 8/ColorSpace/CS0", "\x00", 1, 1)
  leftOut PdfUnsupportedError, "Pattern":
    read("/BitsPerComponent 8/ColorSpace[/Pattern/DeviceRGB]", "\x00", 1, 1)
  leftOut PdfSyntaxError, "None":
    read(
      "/BitsPerComponent 8/ColorSpace[/Separation/None/DeviceGray<<>>]", "\x00", 1, 1
    )
  # A calculator that has no colour for the tints above a half.
  let program = streamObject(
    "/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]",
    "{0.5 gt {1 1 add copy 1} {1 0 1} ifelse}",
  )
  let image = read(
    "/BitsPerComponent 8/ColorSpace[/Separation/S/DeviceRGB 3 0 R]",
    "\x00\xFF",
    2,
    1,
    more = [program],
  )
  doAssert image.colour.bytes == @[byte 255, 0, 255, 0, 0, 0]
  doAssert image.faults == {ifColours}
  # A function that passes a limit gives no colour at all: the image is left out by its name.
  const Rolls = "{" & "7 ".repeat(97) & "97 1 roll ".repeat(1100) & "}"
  limited("maxCalculatorWork"):
    discard read(
      "/BitsPerComponent 8/ColorSpace[/Separation/S/DeviceRGB 3 0 R]",
      "\x00",
      1,
      1,
      more = [streamObject("/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]", Rolls)],
    )

block jpegs:
  proc jpeg(name, entries: string, width, height: int, halvings = 0): ReducedImage =
    read(
      entries & "/Filter/DCTDecode",
      readFile(Jpegs / name & ".jpg"),
      width,
      height,
      halvings,
    )

  let gray = bytes(readFile(Jpegs / "grey_64x48_rst3.stored"))
  let colour = bytes(readFile(Jpegs / "progressive_64x48.rgb"))
  for halvings in [0, 2]:
    let image = jpeg("progressive_64x48", Rgb8, 64, 48, halvings)
    doAssert image.colour.bytes == colour.slowMeans(64, 3, halvings)
    doAssert image.faults == {} and image.rows == 48
  # Its own size, colours and depth, whatever the dictionary says or lacks.
  let own = jpeg("grey_64x48_rst3", "", 0, 0)
  doAssert own.colour.bytes == gray and own.colour.fullWidth == 64
  doAssert own.faults == {ifSize, ifOwnColours}
  doAssert jpeg("grey_64x48_rst3", Gray8, 64, 47).faults == {ifSize}
  doAssert jpeg("grey_64x48_rst3", Gray8, 63, 48).faults == {ifSize}
  doAssert jpeg("grey_64x48_rst3", "/ColorSpace/DeviceGray/BitsPerComponent 1", 64, 48).colour.bytes ==
    gray
  let unfit = jpeg("progressive_64x48", Gray8, 64, 48)
  doAssert unfit.colour.bytes == colour and unfit.faults == {ifOwnColours}
  let inks =
    jpegDecode(bytes(readFile(Jpegs / "cmyk_32x24_q90.jpg")), none(int), 1 shl 20)
  const Inverted = [1.0, 0, 1, 0, 1, 0, 1, 0]
  for entries in ["", "/ColorSpace/DeviceCMYK"]:
    let image = jpeg("cmyk_32x24_q90", entries & "/Decode[1 0 1 0 1 0 1 0]", 32, 24)
    doAssert image.colour.bytes ==
      decodeImage(inks, DeviceCmyk, Inverted, [], 1 shl 20).pixels
  # The stream's parameters say that the three components are red, green and blue.
  doAssert jpeg("enc_prog_420_7x3", Rgb8 & "/DecodeParms<</ColorTransform 0>>", 7, 3).colour.bytes ==
    bytes(readFile(Jpegs / "enc_prog_420_7x3.stored"))
  leftOut PdfSyntaxError, "a stencil of JPEG data":
    read(
      "/Filter/DCTDecode",
      readFile(Jpegs / "grey_64x48_rst3.jpg"),
      64,
      48,
      isStencil = true,
    )
  leftOut PdfError, "JPEG: ":
    read("/Filter/DCTDecode", "no JPEG", 1, 1)

block jpegsCutAndDamaged:
  let
    whole = readFile(Jpegs / "grey_64x48_rst3.jpg")
    scan = whole.find("\xFF\xDA")
    entries = Gray8 & "/Filter/DCTDecode"
  let cut = read(entries, whole[0 ..< scan + (whole.len - scan) div 2], 64, 48)
  doAssert cut.rows in 8 .. 40 and cut.faults == {ifSamples}
  doAssert cut.colour.bytes.len == 64 * cut.rows and cut.colour.fullHeight == 48
  # A restart marker out of order leaves the last rows, so that only the status tells of it.
  var broken = whole
  broken[whole.find("\xFF\xD3", scan) + 1] = '\xD5'
  let damaged = read(entries, broken, 64, 48)
  doAssert damaged.rows == 48 and damaged.faults == {ifSamples}
  leftOut PdfSyntaxError, "no whole row":
    read(entries, whole[0 ..< scan + 10], 64, 48)

block packedOtherwise:
  for (filter, feature) in [("/JPXDecode", "JPXDecode"), ("/FooDecode", "FooDecode")]:
    var name = ""
    try:
      discard read("/Filter" & filter, "\x00", 1, 1)
    except PdfUnsupportedError as error:
      name = error.feature
    doAssert name == feature

func size(width, height: int): string =
  "/Width " & $width & "/Height " & $height

const
  FaxWidth = 61 ## Its rows end inside a byte.
  FaxHeight = 40
  Bit = "/ColorSpace/DeviceGray/BitsPerComponent 1"

func drawing(width = FaxWidth, height = FaxHeight): Rows =
  ## Rings and slanted lines, with short and long runs.
  result = @[]
  for y in 0 ..< height:
    var row = '0'.repeat(width)
    for x in 0 ..< width:
      if (x * x + 3 * y * y) mod 97 < 40 or (x + 2 * y) mod 23 < 5:
        row[x] = '1'
    result.add row

func grays(rows: Rows, black = 0'u8): seq[byte] =
  result = @[]
  for row in rows:
    for pixel in row:
      result.add(
        if pixel == '1':
          black
        else:
          255 - black
      )

func fax(rows: Rows, k = -1, endOfBlock = true, marking = mkNone): string =
  let params = CcittParams(k: k, columns: rows[0].len, endOfBlock: endOfBlock)
  rows.encode(params, marking).toBytes.text

func faxed(parms: string, entries = Bit): string =
  entries & "/Filter/CCITTFaxDecode/DecodeParms<<" & parms & ">>"

proc readFax(
    parms, data: string,
    entries = Bit,
    width = FaxWidth,
    height = FaxHeight,
    halvings = 0,
    more: openArray[string] = [],
    limits = PdfLimits(),
): ReducedImage =
  read(faxed(parms, entries), data, width, height, halvings, more, limits = limits)

block faxes:
  let
    rows = drawing()
    white = rows.grays
    g4 = rows.fax
  const G4 = "/K -1/Columns 61"
  doAssert white.count(0) in 400 .. 2000
  # Each kind of coding, whole and halved.
  for (parms, data) in [
    (G4, g4),
    ("/Columns 61", rows.fax(0)),
    ("/K 4/Columns 61", rows.fax(4)),
    ("/K 0/Columns 61/EndOfLine true", rows.fax(0, marking = mkBefore)),
  ]:
    for halvings in [0, 1, 3]:
      let image = readFax(parms, data, halvings = halvings)
      doAssert image.colour.bytes == white.slowMeans(FaxWidth, 1, halvings), parms
      doAssert image.rows == FaxHeight and image.faults == {}, parms
  # The way of every image of one bit.
  for (entries, parms, black) in [
    (Bit, G4 & "/BlackIs1 true", 255'u8),
    (Bit & "/Decode[1 0]", G4, 255),
    (Bit & "/Decode[1 0]", G4 & "/BlackIs1 true", 0),
    ("/ColorSpace[/ICCBased 3 0 R]/BitsPerComponent 1", G4, 0),
  ]:
    let image = readFax(parms, g4, entries, more = [streamObject("/N 1", "")])
    doAssert image.colour.bytes == rows.grays(black), entries & parms
  for (space, dark, light) in [
    ("[/Indexed/DeviceRGB 1<0A141EFF8000>]", [10'u8, 20, 30], [255'u8, 128, 0]),
    (
      "[/Separation/Spot/DeviceRGB<</FunctionType 2/Domain[0 1]/N 1/C0[1 1 1]/C1[1 0 0]>>]",
      [255'u8, 255, 255],
      [255'u8, 0, 0],
    ),
  ]:
    var wanted: seq[byte] = @[]
    for gray in white:
      wanted.add(if gray == 0: dark else: light)
    let image = readFax(G4, g4, "/ColorSpace" & space & "/BitsPerComponent 1")
    doAssert image.colour.bytes == wanted and image.faults == {}, space

block faxesInAChain:
  const Last = "/CCITTFaxDecode]/DecodeParms[null<</K -1/Columns 61>>]"
  let data = drawing().fax
  for (filter, packed) in [
    ("/ASCIIHexDecode", data.toHex & ">"), ("/FlateDecode", deflate(data.bytes).text)
  ]:
    let image = read(Bit & "/Filter[" & filter & Last, packed, FaxWidth, FaxHeight)
    doAssert image.colour.bytes == drawing().grays and image.faults == {}, filter
  leftOut PdfUnsupportedError, "CCITTFaxDecode before another filter":
    read(Bit & "/Filter[/CCITTFaxDecode/FlateDecode]", data, FaxWidth, FaxHeight)

block faxParameters:
  # By reference, and each of a wrong kind, which counts as missing and is noted. The
  # defaults are those that leave the data as it is.
  let
    rows = drawing(1728, 6)
    g3 = rows.fax(0)
    g4 = rows.fax
  proc notes(parms, data: string, black = 0'u8): int =
    var r = openPdf(imageFile(faxed(parms), data, ["-1", "1728", "true"]))
    var count = ImageCount()
    let image = r.readImage(DrawImage(id: Image, width: 1728, height: 6), 0, count)
    doAssert image.colour.bytes == rows.grays(black), parms
    result = r.notes.len
    for note in r.notes:
      doAssert note == PdfNote(what: nkDecodeParms, num: Image.num), parms

  doAssert notes("", g3) == 0
  doAssert notes("/K null/Columns null/BlackIs1 null", g3) == 0
  doAssert notes("/K 3 0 R/Columns 4 0 R/BlackIs1 5 0 R", g4, 255) == 0
  doAssert notes("/K -1.0/Columns 1728.0", g4) == 0
  for parms in [
    "/K/None", "/K .5", "/K 9 0 R", "/Columns(1728)", "/BlackIs1 1", "/EndOfLine 1",
    "/EncodedByteAlign/true", "/EndOfBlock 0/Rows 2", "/EndOfBlock false/Rows/Two",
    "/DamagedRowsBeforeError true",
  ]:
    doAssert notes(parms, g3) == 1, parms
  let aligned = rows.encode(CcittParams(k: -1, encodedByteAlign: true)).toBytes.text
  doAssert notes("/K -1/EncodedByteAlign true", aligned) == 0
  for columns in ["0", "-61"]:
    leftOut PdfSyntaxError, "/Columns " & columns:
      readFax("/K -1/Columns " & columns, g4)

block faxesOfAnotherSize:
  let rows = drawing()
  const G4 = "/K -1/Columns 61"
  # Wider rows are cut off, whether they take as many bytes or more.
  for wider in [64, 100]:
    let image = readFax("/K -1/Columns " & $wider, drawing(wider).fax)
    doAssert image.colour.bytes == rows.grays, $wider
    doAssert image.colour.fullWidth == FaxWidth and image.faults == {ifSize}, $wider
  # Narrower ones are as wide as the image.
  let narrow = readFax("/K -1/Columns 50", drawing(50).fax)
  doAssert narrow.colour.bytes == drawing(50).grays and narrow.colour.fullWidth == 50
  doAssert narrow.faults == {ifSize}
  # More rows than the image has are not looked at, whatever ends the data.
  let long = drawing(height = 90)
  for (parms, data) in [
    (G4, long.fax),
    (G4 & "/Rows 90/EndOfBlock false", long.fax(endOfBlock = false)),
    (G4 & "/Rows 0/EndOfBlock false", long.fax(endOfBlock = false)),
    (G4 & "/Rows -7/EndOfBlock false", long.fax(endOfBlock = false)),
    # /Rows does not count beside a pattern at the end.
    (G4 & "/Rows 20", rows.fax),
  ]:
    let image = readFax(parms, data)
    doAssert image.colour.bytes == rows.grays and image.faults == {}, parms
    doAssert image.colour.fullHeight == FaxHeight, parms
  # Where the data has fewer, or /Rows ends it, the rest is open and told.
  for (parms, data) in [
    (G4, drawing(height = 25).fax),
    (G4 & "/Rows 25/EndOfBlock false", long.fax(endOfBlock = false)),
  ]:
    let image = readFax(parms, data)
    doAssert image.colour.bytes == drawing(height = 25).grays, parms
    doAssert image.rows == 25 and image.colour.fullHeight == FaxHeight, parms
    doAssert image.faults == {ifSamples}, parms
  for (width, height) in [(0, FaxHeight), (FaxWidth, 0)]:
    leftOut PdfSyntaxError, "size of " & $width & " x " & $height:
      readFax(G4, rows.fax, width = width, height = height)

block faxesOfOtherColours:
  # Its own depth and colours, whatever the dictionary says or lacks.
  const G4 = "/K -1/Columns 61"
  let rows = drawing()
  for (entries, faults) in [
    ("/ColorSpace/DeviceGray/BitsPerComponent 8", {ifBits}),
    ("/ColorSpace/DeviceGray/BitsPerComponent/One", {ifBits}),
    ("/ColorSpace/DeviceGray", {ifBits}),
    ("/BitsPerComponent 1", {ifOwnColours}),
    ("/ColorSpace/DeviceRGB/BitsPerComponent 1", {ifOwnColours}),
  ]:
    let image = readFax(G4, rows.fax, entries)
    doAssert image.colour.bytes == rows.grays and image.faults == faults, entries
  leftOut PdfSyntaxError, "no colour space /Foo":
    readFax(G4, rows.fax, "/ColorSpace/Foo/BitsPerComponent 1")

block faxesCutAndDamaged:
  let
    rows = drawing()
    white = rows.grays
    g4 = rows.fax
    lines = rows.fax(0, marking = mkBefore)
  const
    G4 = "/K -1/Columns 61"
    Lines = "/K 0/Columns 61/EndOfLine true"
  for (parms, data) in [(G4, g4), (Lines, lines)]:
    let cut = readFax(parms, data[0 ..< data.len div 2])
    doAssert cut.rows in 10 .. 30 and cut.faults == {ifSamples}, parms
    doAssert cut.colour.bytes == white[0 ..< cut.rows * FaxWidth], parms
  # Group 4 ends at the damage: 16 zeros stand in no code.
  let half = g4.len div 2
  let hurt = readFax(G4, g4[0 ..< half] & "\0\0" & g4[half + 2 ..^ 1])
  doAssert hurt.rows in 10 .. 30 and hurt.faults == {ifSamples}
  doAssert hurt.colour.bytes == white[0 ..< hurt.rows * FaxWidth]
  # With codes between the rows, the one above stands in for the damaged row.
  var bits = rows.encode(CcittParams(k: 0, columns: FaxWidth), mkBefore).split(Mark)
  bits[11] = "0000001" & bits[11]
  let passed = readFax(Lines, bits.join(Mark).toBytes.text)
  doAssert passed.colour.bytes == (rows[0 .. 9] & rows[9] & rows[11 .. ^1]).grays
  doAssert passed.rows == FaxHeight and passed.faults == {ifSamples}
  # Data of another kind, none, and none that is a row.
  doAssert ifSamples in readFax(G4, rows.fax(0)).faults
  for (parms, data) in [(G4, ""), ("/K 0/Columns 61", g4), ("/K 4/Columns 61", g4)]:
    leftOut PdfSyntaxError, "no whole row":
      readFax(parms, data)

block faxMasks:
  let
    rows = drawing()
    entries = size(FaxWidth, FaxHeight) & faxed("/K -1/Columns 61")
  let image = read(
    Gray8 & "/SMask 3 0 R",
    '\x40'.repeat(FaxWidth * FaxHeight),
    FaxWidth,
    FaxHeight,
    more = [streamObject(entries, rows.fax)],
  )
  doAssert image.alpha.bytes == rows.grays and image.faults == {}
  # A colour key holds the bits as they are decoded, black here.
  let keyed = readFax("/K -1/Columns 61", rows.fax, Bit & "/Mask[0 0]")
  doAssert keyed.alpha.bytes == rows.grays and keyed.alphaIsShape
  let other = readFax("/K -1/Columns 61/BlackIs1 true", rows.fax, Bit & "/Mask[0 0]")
  doAssert other.alpha.bytes == rows.grays(255)

block limitsOfAFax:
  const
    Size = 8 * FaxHeight
    G4 = "/K -1/Columns 61"
  # Of alike rows, so that it is smaller packed.
  let data = newSeqWith(FaxHeight, '0'.repeat(30) & '1'.repeat(31)).fax
  doAssert data.len < Size
  for (name, small, enough) in [
    (
      "maxImageBytes",
      PdfLimits(maxImageBytes: Size - 1),
      PdfLimits(maxImageBytes: Size),
    ),
    (
      "maxDecodedStreamBytes",
      PdfLimits(maxDecodedStreamBytes: Size - 1),
      PdfLimits(maxDecodedStreamBytes: Size),
    ),
  ]:
    limited(name):
      discard readFax(G4, data, halvings = 8, limits = small)
    doAssert readFax(G4, data, halvings = 8, limits = enough).rows == FaxHeight
  # What it unpacks to counts for the page, and once.
  var r = openPdf(imageFile(faxed(G4), data))
  var count = ImageCount()
  for _ in 1 .. 2:
    discard
      r.readImage(DrawImage(id: Image, width: FaxWidth, height: FaxHeight), 0, count)
    doAssert count.bytes == Size
  # A size is claimed that little data cannot have. The count is of the memory taken: that
  # of 800 rows, a bit each, would be 6 MB, and of all that are claimed 450.
  var huge = openPdf(imageFile(faxed("/K -1/Columns 60000"), "\xAB".repeat(100)))
  count = ImageCount()
  let claimed =
    huge.readImage(DrawImage(id: Image, width: 60_000, height: 60_000), 12, count)
  doAssert claimed.rows in 1 .. 800 and claimed.faults == {ifSamples}
  doAssert count.bytes == 800 * 7500
  # Refused before any row is decoded.
  limited("maxDecodedStreamBytes"):
    discard readFax("/K -1/Columns 2147483647", data, width = 60_000, height = 60_000)

const
  ScanWidth = 60
  ScanHeight = 40
  Upright = Layout(corner: 1)
  Shared = "/JBIG2Globals 3 0 R"
  Line = [(0, 1, 2), (1, 7, 2), (2, 17, 2), (3, 27, 2), (4, 29, 16), (0, 3, 30)]
    ## Six letters of `word`, as a scanner's program puts them on a page.

let
  letters = dictionary(1, word) ## What a book has under `/JBIG2Globals`.
  black = Upright.paint(word, Line, ScanWidth, ScanHeight) ## Where 1 is black.
  scanInfo = info(ScanWidth, ScanHeight)
  textPart = segment(
    6,
    2,
    Upright.textHeader(ScanWidth, ScanHeight, Line.len) & Upright.encodeText(word, Line),
    @[1],
  )
  genericPart = segment(38, 3, black.region(usual(0)))
  scan = scanInfo & textPart
  drawn = scanInfo & genericPart ## The same page, which needs no letters.

proc scanned(width = ScanWidth, height = ScanHeight, ink = 0'u8): seq[byte] =
  ## The grays of the page, cut off at this size.
  result = @[]
  for row in black[0 ..< height]:
    for pixel in row[0 ..< width]:
      result.add(
        if pixel == 1:
          ink
        else:
          255 - ink
      )

func jbig2(parms = Shared, entries = Bit): string =
  entries & "/Filter/JBIG2Decode/DecodeParms<<" & parms & ">>"

proc readScan(
    data: string,
    parms = Shared,
    entries = Bit,
    width = ScanWidth,
    height = ScanHeight,
    halvings = 0,
    globals = streamObject("", letters),
    limits = PdfLimits(),
): ReducedImage =
  read(jbig2(parms, entries), data, width, height, halvings, [globals], limits = limits)

block scans:
  # With and without the shared letters, whole and halved.
  for (parms, data) in [
    (Shared, scan), ("", drawn), ("", scanInfo & letters & textPart), (Shared, drawn)
  ]:
    for halvings in [0, 1, 3]:
      let image = readScan(data, parms, halvings = halvings)
      doAssert image.colour.bytes == scanned().slowMeans(ScanWidth, 1, halvings)
      doAssert image.rows == ScanHeight and image.faults == {}
  doAssert readScan(scan, entries = Bit & "/Decode[1 0]").colour.bytes ==
    scanned(ink = 255)
  for (space, dark, light) in [
    ("[/Indexed/DeviceRGB 1<0A141EFF8000>]", [10'u8, 20, 30], [255'u8, 128, 0]),
    (
      "[/Separation/Spot/DeviceRGB<</FunctionType 2/Domain[0 1]/N 1/C0[1 1 1]/C1[1 0 0]>>]",
      [255'u8, 255, 255],
      [255'u8, 0, 0],
    ),
  ]:
    var wanted: seq[byte] = @[]
    for gray in scanned():
      wanted.add(if gray == 0: dark else: light)
    let image = readScan(scan, entries = "/ColorSpace" & space & "/BitsPerComponent 1")
    doAssert image.colour.bytes == wanted and image.faults == {}, space

block scansInAChain:
  const Last = "/JBIG2Decode]/DecodeParms[null<<" & Shared & ">>]"
  for (filter, packed) in [
    ("/ASCIIHexDecode", scan.toHex & ">"), ("/FlateDecode", deflate(scan.bytes).text)
  ]:
    let image = read(
      Bit & "/Filter[" & filter & Last,
      packed,
      ScanWidth,
      ScanHeight,
      more = [streamObject("/Filter/ASCIIHexDecode", letters.toHex & ">")],
    )
    doAssert image.colour.bytes == scanned() and image.faults == {}, filter
  leftOut PdfUnsupportedError, "JBIG2Decode before another filter":
    read(Bit & "/Filter[/JBIG2Decode/FlateDecode]", scan, ScanWidth, ScanHeight)

block scansWithoutTheirLetters:
  # What holds no letters counts as none, with a note: the page that needs none shows.
  for (parms, globals, notes) in [
    ("", "null", 0),
    ("/JBIG2Globals null", "null", 0),
    (Shared, "null", 1),
    (Shared, "7", 1),
    (Shared, "<</A 1>>", 1),
    ("/JBIG2Globals 9 0 R", "null", 1),
    ("/JBIG2Globals 7", "null", 1),
    ("/JBIG2Globals 0 0 R", "null", 0), # The reader gives it as null.
    ("/JBIG2Globals 2 0 R", "null", 1), # The image itself.
    (Shared, streamObject("/Filter/DCTDecode", letters), 1),
  ]:
    var r = openPdf(imageFile(jbig2(parms), drawn, [globals]))
    var count = ImageCount()
    let image =
      r.readImage(DrawImage(id: Image, width: ScanWidth, height: ScanHeight), 0, count)
    doAssert image.colour.bytes == scanned() and image.faults == {}, parms & globals
    doAssert r.notes.len == notes, parms & globals & $r.notes
    for note in r.notes:
      doAssert note == PdfNote(what: nkDecodeParms, num: Image.num)
    doAssert count.globalsBytes == 0
    leftOut PdfSyntaxError, "no whole row":
      readScan(scan, parms, globals = globals)
  # Damaged ones have no letters to use, and their status is the picture's.
  let cut = streamObject("", letters[0 ..< ^9])
  doAssert readScan(drawn, globals = cut).faults == {ifSamples}
  leftOut PdfSyntaxError, "no whole row":
    readScan(scan, globals = cut)
  leftOut PdfUnsupportedError, "FooDecode":
    readScan(scan, globals = streamObject("/Filter/FooDecode", letters))

block scansOfAnotherSize:
  # A page wider or higher than the image is cut off, whether that is within a byte or not.
  for (width, height) in [(57, 40), (50, 40), (60, 25), (33, 10)]:
    let image = readScan(scan, width = width, height = height)
    doAssert image.colour.bytes == scanned(width, height), $(width, height)
    doAssert (image.colour.fullWidth, image.colour.fullHeight) == (width, height)
    doAssert image.rows == height and image.faults == {ifSize}, $(width, height)
  # A narrower one is as wide as the image, and below a lower one it is open.
  let narrow = readScan(scan, width = 100)
  doAssert narrow.colour.bytes == scanned() and narrow.colour.fullWidth == ScanWidth
  doAssert narrow.faults == {ifSize}
  for height in [90, 60_000]:
    let low = readScan(scan, height = height)
    doAssert low.colour.bytes == scanned() and low.rows == ScanHeight
    doAssert low.colour.fullHeight == height and low.faults == {ifSize, ifSamples}
  for (width, height) in [(0, ScanHeight), (ScanWidth, 0)]:
    leftOut PdfSyntaxError, "size of " & $width & " x " & $height:
      readScan(scan, width = width, height = height)

block scansOfOtherColours:
  for (entries, faults) in [
    ("/ColorSpace/DeviceGray/BitsPerComponent 8", {ifBits}),
    ("/ColorSpace/DeviceGray", {ifBits}),
    ("/BitsPerComponent 1", {ifOwnColours}),
    ("/ColorSpace/DeviceRGB/BitsPerComponent 1", {ifOwnColours}),
  ]:
    let image = readScan(scan, entries = entries)
    doAssert image.colour.bytes == scanned() and image.faults == faults, entries

block scansOutOfTheOrdinary:
  # The header of a .jb2 file is passed over.
  let ends = segment(49, 4, "") & segment(51, 5, "")
  let file = readScan("\x97JB2\r\n\x1a\n\1\0\0\0\1" & scan & ends)
  doAssert file.colour.bytes == scanned() and file.faults == {}
  # Of two pages the first shows, and it is told that there was more.
  var second = [scanInfo, segment(38, 3, blank(20, 20, 1).region(usual(0)))]
  for part in second.mitems:
    part[6] = '\2' # The number of the page that a segment belongs to.
  let two = readScan(scan & second.join)
  doAssert two.colour.bytes == scanned() and two.faults == {ifSamples}
  leftOut PdfError, "no page information":
    readScan("")

block scansRefusedByName:
  let
    plain = Upright.textHeader(ScanWidth, ScanHeight, 6)
    places = plain[0 ..< 17]
  for (data, message) in [
    (
      segment(6, 2, Upright.textHeader(60, 40, 6, flags = 1), @[1]),
      "JBIG2Decode: text region in Huffman coding",
    ),
    (
      segment(6, 2, Upright.textHeader(60, 40, 6, flags = 2), @[1]),
      "JBIG2Decode: text region with refinement",
    ),
    (segment(38, 2, places & "\1data"), "JBIG2Decode: generic region in MMR"),
    (segment(22, 2, plain), "JBIG2Decode: halftone region"),
    (segment(42, 2, plain), "JBIG2Decode: generic refinement region"),
  ]:
    leftOut PdfUnsupportedError, message:
      readScan(scanInfo & data)
  leftOut PdfUnsupportedError, "JBIG2Decode: symbol dictionary in Huffman coding":
    readScan(scan, globals = streamObject("", segment(0, 1, header(usual(0), 1, 1, 1))))

block scansRefusedAtOnce:
  # The region and the letters are too large, which only decoding them would tell. So the
  # refusal names the kind behind them, and the image counts only its packed data.
  let
    halftone = segment(22, 4, Upright.textHeader(ScanWidth, ScanHeight, 6))
    data = info(ScanWidth, ScanHeight) & genericPart.repeat(3) & halftone
    small = PdfLimits(maxDecodedStreamBytes: ScanWidth * ScanHeight)
    wide = dictionary(1, [Letter(width: 61, height: 40, pixels: blank(61, 40, 1))])
  var r = openPdf(imageFile(jbig2(""), data, []), small)
  var count = ImageCount()
  leftOut PdfUnsupportedError, "JBIG2Decode: halftone region":
    r.readImage(DrawImage(id: Image, width: ScanWidth, height: ScanHeight), 0, count)
  doAssert count.bytes == data.len, $count.bytes
  leftOut PdfUnsupportedError, "JBIG2Decode: pattern dictionary":
    readScan(
      scan, globals = streamObject("", wide & segment(16, 5, "data")), limits = small
    )

block scansCutAndDamaged:
  # Without its end the data may be whole or not. What shows is told as uncertain.
  let noEnd = black.region(usual(0))[0 ..< ^2]
  let unsure = readScan(scanInfo & segment(38, 3, noEnd))
  doAssert unsure.colour.bytes == scanned() and unsure.faults == {ifUncertain}
  # Not when the image ends above the first row that is not certain.
  let below = segment(38, 3, black.region(usual(0), y = 40)[0 ..< ^2])
  let above = info(ScanWidth, 80) & genericPart & below
  doAssert readScan(above).faults == {ifSize}
  doAssert readScan(above, height = 41).faults == {ifSize, ifUncertain}
  # Rows that are missing are left open, and told as well.
  let cut = readScan(drawn[0 ..< ^60])
  doAssert cut.rows in 1 .. 39 and cut.faults == {ifSamples, ifUncertain}
  # A letter that the dictionary does not have: this is damage.
  let odd =
    Upright.textHeader(ScanWidth, ScanHeight, 2) &
    Upright.encodeText(word, [(0, 1, 2), (7, 9, 2)])
  doAssert readScan(scanInfo & segment(6, 2, odd, @[1])).faults ==
    {ifSamples, ifUncertain}

block scanMasks:
  let image = read(
    Gray8 & "/SMask 3 0 R",
    '\x40'.repeat(ScanWidth * ScanHeight),
    ScanWidth,
    ScanHeight,
    more = [
      streamObject(size(ScanWidth, ScanHeight) & jbig2("/JBIG2Globals 4 0 R"), scan),
      streamObject("", letters),
    ],
  )
  doAssert image.alpha.bytes == scanned() and image.faults == {}
  let keyed = readScan(scan, entries = Bit & "/Mask[0 0]")
  doAssert keyed.alpha.bytes == scanned() and keyed.alphaIsShape

block scansOfOneBook:
  # The letters are decoded for the first image, and again only after others were.
  const Pages = 200
  var bodies = @["<</Type/Catalog>>"]
  for i in 0 ..< Pages:
    bodies.add streamObject(jbig2("/JBIG2Globals " & $(Pages + 2) & " 0 R"), scan)
  bodies.add streamObject("", letters)
  bodies.add streamObject("", letters & letters)
  bodies.add streamObject(jbig2("/JBIG2Globals " & $(Pages + 3) & " 0 R"), scan)
  var r = openPdf(fileOf(bodies))
  var count = ImageCount()
  func page(num: int): DrawImage =
    DrawImage(id: PdfRef(num: int32(num)), width: ScanWidth, height: ScanHeight)

  # What a page counts, more than it has packed: its rows, and its decoded pixels with those
  # of the letters put on them.
  var pasted, inLetters = 0
  for (number, _, _) in Line:
    pasted += word[number].width * word[number].height
  for letter in word:
    inLetters += letter.width * letter.height
  let
    Each = ScanHeight * 8 + (ScanWidth * ScanHeight + pasted + 7) div 8
    work = (inLetters + 7) div 8 # Counts with the memory of the letters.
  for i in 0 ..< Pages:
    let image = r.readImage(page(i + 2), 0, count)
    doAssert image.colour.bytes == scanned() and image.faults == {}
    doAssert count.bytes == count.globalsBytes + work + (i + 1) * Each, "decoded again"
  let first = count.globalsBytes
  let firstCost = first + work
  doAssert first > letters.len
  # Others take their place.
  discard r.readImage(page(Pages + 4), 0, count)
  let second = count.globalsBytes
  let secondCost = second + 2 * work
  doAssert second > first
  doAssert count.bytes == firstCost + secondCost + (Pages + 1) * Each
  # The image that had them decoded before counts them once, another one anew.
  discard r.readImage(page(2), 0, count)
  doAssert count.globalsBytes == first
  doAssert count.bytes == firstCost + secondCost + (Pages + 1) * Each
  count.dropGlobals()
  doAssert count.globalsBytes == 0
  discard r.readImage(page(3), 0, count)
  doAssert count.bytes == 2 * firstCost + secondCost + (Pages + 1) * Each

block limitsOfAScan:
  # A pixel counts as a byte here, and the bytes of the rows for the page.
  const Pixels = ScanWidth * ScanHeight
  limited("maxDecodedStreamBytes"):
    discard readScan(drawn, "", limits = PdfLimits(maxDecodedStreamBytes: Pixels - 1))
  let enough = PdfLimits(maxDecodedStreamBytes: Pixels)
  doAssert readScan(drawn, "", limits = enough).rows == ScanHeight
  # The letters have a limit of their own, and each that is refused counts what it cost.
  var bodies = @["<</Type/Catalog>>"]
  bodies.add streamObject(jbig2("/JBIG2Globals 4 0 R"), drawn)
  bodies.add streamObject(jbig2(""), info(60_000, 60_000) & genericPart)
  bodies.add streamObject(
    "", dictionary(1, [Letter(width: 61, height: 40, pixels: blank(61, 40, 1))])
  )
  let small = PdfLimits(maxDecodedStreamBytes: Pixels)
  for num in [2, 3]:
    var r = openPdf(fileOf(bodies), small)
    var count = ImageCount()
    for i in 1 .. 2:
      let before = count.bytes
      limited("maxDecodedStreamBytes"):
        discard r.readImage(
          DrawImage(id: PdfRef(num: int32(num)), width: ScanWidth, height: ScanHeight),
          0,
          count,
        )
      doAssert count.bytes - before >= Pixels, "a refusal costs nothing"
  # One refused for its data is forgotten with its letters: decoded again, they count again.
  let wide = info(ScanWidth + 1, ScanHeight) & genericPart
  var told = 0'i64
  discard readGlobals(letters.toOpenArrayByte(0, letters.high), Pixels, told)
  let lettersWork = (told + 7) div 8
  var r = openPdf(imageFile(jbig2(), wide, [streamObject("", letters)]), small)
  var count = ImageCount()
  for i in 1 .. 2:
    let before = count.bytes
    limited("maxDecodedStreamBytes"):
      discard r.readImage(
        DrawImage(id: Image, width: ScanWidth, height: ScanHeight), 0, count
      )
    let lettersCost = count.globalsBytes + lettersWork
    doAssert count.bytes == before + Pixels + wide.len + lettersCost, "forgotten"
    count.dropGlobals()
  # 60,000 by 60,000 claimed by the page: refused before memory is taken.
  limited("maxDecodedStreamBytes"):
    discard readScan(info(60_000, 60_000) & genericPart, "")
  # The page's limit, for the letters and for the rows.
  let all = readScan(scan, limits = PdfLimits(maxImageBytes: 100_000))
  doAssert all.rows == ScanHeight
  limited("maxImageBytes"):
    discard readScan(scan, limits = PdfLimits(maxImageBytes: letters.len))
  # Beside its rows the page counts a byte for every 8 pixels that were decoded.
  const Counted = 8 * ScanHeight + Pixels div 8
  limited("maxImageBytes"):
    discard readScan(drawn, "", limits = PdfLimits(maxImageBytes: Counted - 1))
  doAssert readScan(drawn, "", limits = PdfLimits(maxImageBytes: Counted)).rows ==
    ScanHeight

block scansOfManyPixels:
  # What the pixels that a decoder worked through count, whether they show or not.
  func endless(width, height: int, y = 0'i64): string =
    ## Two bytes that keep the decoder busy for every pixel.
    segment(38, 3, regionHeader(width, height, usual(0), y = y) & "\xff\xac")

  proc counted(
      data: string, times: int, limits = PdfLimits(), letters = "", refusal = ""
  ): seq[int64] =
    ## What the page counts after each time that the image is asked for.
    var r = openPdf(
      imageFile(
        jbig2(if letters == "": "" else: Shared), data, [streamObject("", letters)]
      ),
      limits,
    )
    var count = ImageCount()
    result = @[]
    for _ in 1 .. times:
      var said = ""
      try:
        discard r.readImage(DrawImage(id: Image, width: 16, height: 8), 0, count)
      except PdfError as error:
        said = error.msg
      doAssert refusal in said and (refusal == "") == (said == ""), said
      result.add count.bytes

  let small = info(16, 8)
  # 512 million pixels off the page: only the 69 bytes themselves.
  let off = small & endless(1 shl 20, 512, y = -512)
  doAssert off.len == 69 and off.counted(2) == @[69'i64, 69]
  # Nor on a page of unknown height, which is then refused: nothing tells its height.
  let
    unknown = "page of unknown height"
    above = info(16, 0xFFFF_FFFF) & endless(1024, 256, y = -256)
  doAssert above.counted(2, refusal = unknown) == @[above.len.int64, above.len]
  # The letters of the page are decoded, and then it is refused. It counts so each time,
  # until the page is full.
  let
    large = Letter(width: 512, height: 512, pixels: blank(512, 512, 0))
    tall = info(16, 0xFFFF_FFFF) & dictionary(1, [large])
    cost = int64(tall.len + 512 * 512 div 8)
  doAssert tall.counted(3, refusal = unknown) == @[cost, 2 * cost, 3 * cost]
  var r = openPdf(imageFile(jbig2(""), tall, []), PdfLimits(maxImageBytes: 3 * cost))
  var count = ImageCount()
  for _ in 1 .. 3:
    leftOut PdfUnsupportedError, unknown:
      r.readImage(DrawImage(id: Image, width: 16, height: 8), 0, count)
  for _ in 1 .. 2:
    limited("maxImageBytes"):
      discard r.readImage(DrawImage(id: Image, width: 16, height: 8), 0, count)
  doAssert count.bytes == 3 * cost + tall.len, "decoded past the limit"
  # Refused by its headers, it has decoded nothing and counts its data once.
  for (flags, name) in {"\1": "generic region in MMR", "\x10": "12 movable pixels"}:
    var refused = small & endless(1024, 256) & endless(16, 8)
    refused[^11] = flags[0] # Behind the size, the place and the operator.
    doAssert refused.counted(2, refusal = name) == @[refused.len.int64, refused.len]
  # A thousand regions over each other, within the limit: more than their own bytes.
  let many = info(64, 64) & endless(64, 64).repeat(1000)
  doAssert many.counted(1, PdfLimits(maxDecodedStreamBytes: 2_048_000)) ==
    @[int64(64 * 8 + 1000 * 64 * 8)]
  # The same image a thousand times on a page counts once.
  let one = small & endless(16, 8)
  doAssert one.counted(1000) == repeat(int64(one.len), 1000)
  let wide = info(640, 8) & endless(640, 8)
  doAssert wide.counted(1000) == repeat(2 * 640'i64, 1000)
  # A sound scan of 5,000 x 7,000 counts its rows and as much again. Rows that are each the
  # one above code the same whatever their width is.
  let
    coding = Coding(kind: 0, isPredicted: true, movable: usual(0).movable)
    rows = regionHeader(5000, 7000, coding) & blank(16, 7000, 0).encode(coding)
  doAssert counted(info(5000, 7000) & segment(38, 3, rows), 1) == @[2 * 625 * 7000'i64]
  # A letter as large as the page, put down as often as the limit allows: the work before
  # the refusal is more than the limit, and counts.
  let
    letter = [Letter(width: 60, height: 40, pixels: blank(60, 40, 1))]
    text = Upright.textHeader(60, 40, 8) & Upright.encodeText(letter, newSeq[Placed](8))
    full = info(60, 40) & segment(6, 2, text, @[1]) & endless(60, 40).repeat(2)
    refused = full.counted(
      2,
      PdfLimits(maxDecodedStreamBytes: 2400),
      dictionary(1, letter),
      "maxDecodedStreamBytes",
    )
  doAssert refused[1] - refused[0] == full.len + (2 + 8) * 2400 div 8, $refused

block masks:
  for entry in ["/Mask 3 0 R", "/Mask 9 0 R", "/Mask/None", "/Mask 7"]:
    let image = read(Gray8 & entry, "\x01", 1, 1, more = [streamObject(Gray8, "\x00")])
    doAssert image.colour.bytes == @[byte 1] and image.alpha == Plane(), entry
    doAssert image.faults == {ifMask}, entry
  doAssert read(Gray8 & "/SMask null", "\x01", 1, 1).faults == {}
  # One that would do for an image is not used for a stencil.
  let stencil = read(
    "/SMask 3 0 R",
    "\x40",
    2,
    1,
    more = [streamObject(size(2, 1) & Gray8, "\x10\x20")],
    isStencil = true,
  )
  doAssert stencil.faults == {ifMask} and stencil.alpha.bytes == @[byte 255, 0]

# Colour keys

func hidden(image: ReducedImage): string =
  ## A `-` for each pixel that is seen through, a `#` for each that shows whole. An image
  ## without an alpha is shown as "whole".
  result = ""
  if image.alpha == Plane():
    result = "whole"
  for alpha in image.alpha.bytes:
    result.add(
      case alpha
      of 0: '-'
      of 255: '#'
      else: '?'
    )

block colourKeys:
  # What pdftoppm and mutool leave out of four pixels, where they agree.
  const Pixels = "\1\2\3" & "\xC8\x1E\x28" & "\1\2\4" & "\3\2\1"
  for (key, shows, faults) in [
    ("[1 1 2 2 3 3]", "-###", {}),
    ("[0 3 0 3 0 4]", "-#--", {}),
    ("[-5 1 2 300 3 3]", "-###", {}),
    # Too few, an odd count, none, and what is no number.
    ("[1 1 2 2]", "whole", {ifMask}),
    ("[1 1 2 2 3]", "whole", {ifMask}),
    ("[1 1 2 2 3 3 4]", "whole", {ifMask}),
    ("[]", "whole", {ifMask}),
    ("[/One 1 2 2 3 3]", "whole", {ifMask}),
    ("[1 1 2 2 3 (3)]", "whole", {ifMask}),
    ("[1 1 2 2 3 9 0 R]", "whole", {ifMask}),
    # Too many: the first count.
    ("[1 1 2 2 3 3 200 200]", "-###", {ifMaskMended}),
    ("[1 1 2 2 3 3 /Two 9]", "-###", {ifMaskMended}),
    # Least over greatest and beyond the samples: nothing is hidden, nor is it told.
    ("[1 1 2 2 3 2]", "whole", {}),
    ("[300 400 2 2 3 3]", "whole", {}),
    ("[-9 -1 2 2 3 3]", "whole", {}),
    # Reals.
    ("[1.0 1.0 2.0 2.0 3.0 3.0]", "-###", {ifMaskMended}),
    ("[1 1 2 2 3.0 3]", "-###", {ifMaskMended}),
    ("[.5 1.5 1.5 2.5 2.5 3.5]", "-###", {ifMaskMended}),
    ("[1.2 1.8 2 2 3 3]", "whole", {ifMaskMended}),
    ("[1 1" & repeat('9', 40) & " 2 2 3 3]", "-###", {ifMaskMended}),
    # References, one of them to the array itself.
    ("[3 0 R 1 2 2 3 3]", "-###", {}),
    ("4 0 R", "-###", {}),
  ]:
    for decode in ["", "/Decode[1 0 1 0 1 0]"]:
      let
        image = read(
          Rgb8 & decode & "/Mask " & key,
          Pixels,
          4,
          1,
          more = ["1", "[3 0 R 1 2 2 3 3]"],
        )
        plain = read(Rgb8 & decode, Pixels, 4, 1)
      doAssert image.hidden == shows, key & decode & ": " & image.hidden
      doAssert image.alphaIsShape == (image.alpha.bytes.len > 0), key & decode
      doAssert image.faults == faults, key & decode & ": " & $image.faults
      doAssert image.colour == plain.colour, "the colours stay as they are"
  # A fraction is no smaller number: 0 lies outside .5 to 1.5, and 2 as well.
  doAssert read(Gray8 & "/Mask[.5 1.5]", "\0\1\2\3", 4, 1).hidden == "#-##"
  # Halved, the ground is nowhere in the cells. Where all is hidden they are black.
  let half = read(Rgb8 & "/Mask[1 1 2 2 3 3]", Pixels, 4, 1, 1)
  doAssert half.alpha.bytes == @[byte 128, 255] and half.alphaIsShape
  doAssert half.colour.bytes == @[byte 200, 30, 40, 2, 2, 2]
  let none = read(Gray8 & "/Mask[7 9]", "\7\x08\x09\7", 2, 2, 1)
  doAssert none.alpha.bytes == @[byte 0] and none.colour.bytes == @[byte 0]
  # An image whose data is cut has no alpha below it either.
  let short = read(Gray8 & "/Mask[1 1]", "\1\2\3\1", 2, 3)
  doAssert short.hidden == "-##-" and short.rows == 2 and short.faults == {ifSamples}
  # A key takes nothing of the limit.
  var r = openPdf(imageFile(Rgb8 & "/Mask[1 1 2 2 3 3]", Pixels))
  var count = ImageCount()
  discard r.readImage(DrawImage(id: Image, width: 4, height: 1), 0, count)
  doAssert count.bytes == Pixels.len
  # One that cannot be read within a limit leaves the image whole.
  let long = "[" & "1 ".repeat(1000) & "]"
  for (limit, shows, faults) in [
    (500, "whole", {ifMask}), (5000, "-###", {ifMaskMended})
  ]:
    let image = read(
      Rgb8 & "/Mask 3 0 R",
      "\1\1\1\2\2\2\3\3\3\4\4\4",
      4,
      1,
      more = [long],
      limits = PdfLimits(maxResourceValues: limit),
    )
    doAssert image.hidden == shows and image.faults == faults, $limit

block colourKeysOfAnySamples:
  for (entries, data, width, shows) in [
    ("/ColorSpace/DeviceGray/BitsPerComponent 1/Mask[1 1]", "\x50", 4, "#-#-"),
    ("/ColorSpace/DeviceGray/BitsPerComponent 4/Mask[5 6]", "\x56\x74", 4, "--##"),
    (Gray8 & "/Mask[86 255]", "\x55\x56\xFF\0", 4, "#--#"),
    (
      "/ColorSpace/DeviceCMYK/BitsPerComponent 8/Mask[1 1 2 2 3 3 4 4]",
      "\1\2\3\4" & "\1\2\3\5" & "\0\2\3\4",
      3,
      "-##",
    ),
    # All 16 bits count: pdftoppm takes no key here, mutool the upper 8 alone.
    (
      "/ColorSpace/DeviceGray/BitsPerComponent 16/Mask[258 258]", "\1\2\1\3\2\2\1\2", 4,
      "-##-",
    ),
    # The index, also one past the table.
    (
      "/ColorSpace[/Indexed/DeviceRGB 1<000000FFFFFF>]/BitsPerComponent 8/Mask[1 1]",
      "\0\1\5\0", 4, "#-##",
    ),
    (
      "/ColorSpace[/Indexed/DeviceRGB 1<000000FFFFFF>]/BitsPerComponent 8/Mask[5 5]",
      "\0\1\5\0", 4, "##-#",
    ),
  ]:
    let image = read(entries, data, width, 1)
    doAssert image.hidden == shows and ifMask notin image.faults, entries
  # A stencil with a key stays as it is, and that is told.
  let stencil = read("/Mask[0 0]", "\x50", 4, 1, isStencil = true)
  doAssert stencil.alpha.bytes == @[byte 255, 0, 255, 0] and stencil.faults == {ifMask}

block colourKeysOfJpegs:
  # The decoded samples, before any change of colour space and before /Decode, as pdftoppm and
  # mutool take them.
  for (name, space, width, height, key) in [
    ("grey_64x48_rst3", "DeviceGray", 64, 48, @[63, 187]),
    ("cmyk_32x24_q90", "DeviceCMYK", 32, 24, @[62, 184, 62, 185, 38, 136, 85, 231]),
  ]:
    let
      samples = bytes(readFile(Jpegs / name & ".stored"))
      channels = key.len div 2
    var alpha: seq[byte] = @[]
    for first in countup(0, samples.high, channels):
      var isHidden = true
      for i in 0 ..< channels:
        isHidden = isHidden and int(samples[first + i]) in key[2 * i] .. key[2 * i + 1]
      alpha.add(if isHidden: 0 else: 255)
    doAssert 0'u8 in alpha and 255'u8 in alpha
    for decode in ["", "/Decode[" & "1 0 ".repeat(channels) & "]"]:
      let entries =
        "/ColorSpace/" & space & "/BitsPerComponent 8/Filter/DCTDecode" & decode
      let plain = read(entries, readFile(Jpegs / name & ".jpg"), width, height)
      for halvings in [0, 1, 3]:
        let image = read(
          entries & "/Mask[" & key.join(" ") & "]",
          readFile(Jpegs / name & ".jpg"),
          width,
          height,
          halvings,
        )
        doAssert image.alpha.bytes == alpha.slowMeans(width, 1, halvings), name
        doAssert image.colour.bytes ==
          plain.colour.bytes.slowMeans(alpha, width, plain.colour.channels, halvings)

block softMasks:
  # Of the size of the image, 12 by 9: each depth, /Decode, packed or not, and a JPEG.
  const (Width, Height) = (12, 9)
  let colours = noise(Width * Height * 3)
  for bits in 1 .. 16:
    let samples = noise((Width * bits + 7) div 8 * Height)
    for (decode, numbers) in [("", @[]), ("/Decode[1 0]", @[1.0, 0.0])]:
      let
        wanted = decodeImage(
          RawImage(
            width: Width,
            height: Height,
            components: 1,
            bitsPerComponent: bits,
            samples: samples,
            decodedRows: Height,
          ),
          DeviceGray,
          numbers,
          [],
          high(int),
        ).pixels
        entries =
          size(Width, Height) & "/ColorSpace/DeviceGray/BitsPerComponent " & $bits &
          decode
      for mask in [
        streamObject(entries, samples),
        streamObject(entries & "/Filter/FlateDecode", deflate(bytes(samples)).text),
        # A mask's own mask is not looked at, and nothing is told of it.
        streamObject(entries & "/SMask 2 0 R/Mask[0 1]", samples),
      ]:
        for halvings in [0, 1, 3]:
          let image =
            read(Rgb8 & "/SMask 3 0 R", colours, Width, Height, halvings, [mask])
          doAssert image.isByAlpha and image.faults == {}, $image.faults
          doAssert image.alpha.bytes == wanted.slowMeans(Width, 1, halvings), $bits
          doAssert image.colour.bytes ==
            bytes(colours).slowMeans(wanted, Width, 3, halvings)
  let
    jpeg = readFile(Jpegs / "grey_64x48_rst3.jpg")
    gray = bytes(readFile(Jpegs / "grey_64x48_rst3.stored"))
    ground = noise(64 * 48)
    image = read(
      Gray8 & "/SMask 3 0 R",
      ground,
      64,
      48,
      2,
      [streamObject(size(64, 48) & Gray8 & "/Filter/DCTDecode", jpeg)],
    )
  doAssert image.alpha.bytes == gray.slowMeans(64, 1, 2) and image.faults == {}
  doAssert image.colour.bytes == bytes(ground).slowMeans(gray, 64, 1, 2)
  # A JPEG with the mask, sized by the JPEG and not by its dictionary.
  let masked = read(
    Rgb8 & "/Filter/DCTDecode/SMask 3 0 R",
    readFile(Jpegs / "progressive_64x48.jpg"),
    9,
    9,
    more = [streamObject(size(64, 48) & Gray8, ground)],
  )
  doAssert masked.isByAlpha and masked.alpha.bytes == bytes(ground)
  doAssert masked.faults == {ifSize}
  for (entry, faults) in [
    ("/ColorSpace/DeviceGray", {}),
    # The numbers of a mask are shares: no gamma changes them.
    ("/ColorSpace[/CalGray<</WhitePoint[1 1 1]/Gamma 3>>]", {}),
    ("/ColorSpace/DeviceGray/Matte[0]", {ifMatte}),
    ("/ColorSpace/DeviceGray/Matte null", {}),
    ("/ColorSpace/DeviceGray/Decode[1]", {ifMaskMended}),
    ("/ColorSpace/DeviceGray/Decode[1]/Matte[0]", {ifMaskMended, ifMatte}),
  ]:
    # Beside /Mask the soft mask counts.
    for beside in ["", "/Mask 9 0 R", "/Mask[1 1]"]:
      let image = read(
        Gray8 & "/SMask 3 0 R" & beside,
        "\x01\x02",
        2,
        1,
        more = [streamObject(size(2, 1) & "/BitsPerComponent 8" & entry, "\x40\x80")],
      )
      doAssert image.alpha.bytes == @[byte 64, 128] and not image.alphaIsShape, entry
      doAssert image.faults == faults, entry & " " & $image.faults

block softMasksNotUsed:
  # Whatever is wrong with the mask, the image comes whole, and that is told.
  const Good = size(2, 1) & Gray8
  for (name, mask) in {
    "nothing": "null",
    "no stream": "<</Width 2/Height 1>>",
    "a number": "7",
    "not gray": streamObject(size(2, 1) & Rgb8, "\1\2\3\4\5\6"),
    "a palette": streamObject(
      size(2, 1) & "/BitsPerComponent 8/ColorSpace[/Indexed/G 1<0A14>]", "\0\1"
    ),
    "no colour space": streamObject(size(2, 1) & "/BitsPerComponent 8", "\1\2"),
    "a stencil": streamObject(Good & "/ImageMask true", "\1\2"),
    "no size": streamObject(Gray8, "\1\2"),
    "too deep": streamObject(
      size(2, 1) & "/ColorSpace/DeviceGray/BitsPerComponent 17", "\1\2\3\4\5\6"
    ),
    "no whole row": streamObject(Good, "\1"),
    "JPEG 2000": streamObject(Good & "/Filter/JPXDecode", "\1\2"),
    "no JPEG": streamObject(Good & "/Filter/DCTDecode", "\1\2"),
    "a JPEG in colour": streamObject(
      size(64, 48) & Gray8 & "/Filter/DCTDecode",
      readFile(Jpegs / "progressive_64x48.jpg"),
    ),
  }:
    for beside in ["", "/Mask[1 1]"]:
      let image = read(Gray8 & "/SMask 3 0 R" & beside, "\x01\x05", 2, 1, 1, [mask])
      doAssert image.colour.bytes == @[byte 3] and image.alpha == Plane(), name
      doAssert image.faults == {ifMask}, name & ": " & $image.faults
  # Its own mask, by a reference that leads to nothing, and no reference at all.
  for entry in ["2 0 R", "9 0 R", "7", "/None"]:
    let image = read(Good & "/SMask " & entry, "\x01\x05", 2, 1)
    doAssert image.colour.bytes == @[byte 1, 5] and image.alpha == Plane(), entry
    doAssert image.faults == {ifMask}, entry

block softMaskOfAnotherSize:
  # Of each its own cells, by its own size: the colours are plain means then.
  let colours = noise(16 * 16)
  for (width, height, halvings, wanted) in [
    # An image halved so is one that shows each 2 to 4 cells of itself as a pixel.
    (1, 1, 0, 0),
    (1, 1, 4, 0),
    (8, 8, 0, 0),
    (8, 8, 2, 1),
    (32, 32, 0, 1),
    (128, 128, 0, 3),
    (128, 128, 2, 5),
    (128, 16, 0, 0),
    (15, 16, 1, 0),
    (16, 17, 1, 1),
  ]:
    let
      samples = noise(width * height)
      image = read(
        Gray8 & "/SMask 3 0 R",
        colours,
        16,
        16,
        halvings,
        [streamObject(size(width, height) & Gray8, samples)],
      )
      name = $width & " x " & $height & " under halvings " & $halvings
    doAssert image.faults == {} and not image.isByAlpha, name
    doAssert image.colour.bytes == bytes(colours).slowMeans(16, 1, halvings), name
    doAssert image.alpha.halvings == wanted, name & ": " & $image.alpha.halvings
    doAssert image.alpha.bytes == bytes(samples).slowMeans(width, 1, wanted), name

block softMaskFarLarger:
  # 10,000 x 10,000 of one bit over 10 x 10, with data for 64 rows. For a picture of 100
  # pixels a side it is halved 5 times, and no room is taken for the rows below.
  let mask = streamObject(
    size(10_000, 10_000) & "/ColorSpace/DeviceGray/BitsPerComponent 1",
    newString(80_000),
  )
  var r = openPdf(imageFile(Gray8 & "/SMask 3 0 R", noise(100), [mask]))
  var count = ImageCount()
  let image = r.readImage(imageAt(2), PictureSides(across: 100, down: 100), count)
  doAssert image.colour.halvings == 0 and image.alpha.halvings == 5
  doAssert (image.alpha.width, image.alpha.height) == (313, 2)
  doAssert image.alpha.bytes == newSeq[byte](626) and image.faults == {ifMaskMended}
  doAssert count.bytes == 80_100

block softMaskCut:
  # Opaque where its data ends, and the colours counted so.
  for (data, alpha, faults) in [
    ("\x00\x80\x40\x20\x10\x08", @[byte 0, 128, 64, 32, 16, 8], {}),
    ("\x00\x80\x40\x20\x10\x08\x07", @[byte 0, 128, 64, 32, 16, 8], {}),
    ("\x00\x80\x40\x20\x10", @[byte 0, 128, 64, 32, 255, 255], {ifMaskMended}),
    ("\x00\x80", @[byte 0, 128, 255, 255, 255, 255], {ifMaskMended}),
  ]:
    let mask = streamObject(size(2, 3) & Gray8, data)
    for halvings in 0 .. 2:
      let image = read(Gray8 & "/SMask 3 0 R", "\1\2\3\4\5\6", 2, 3, halvings, [mask])
      doAssert image.alpha.bytes == alpha.slowMeans(2, 1, halvings)
      doAssert image.colour.bytes ==
        [byte 1, 2, 3, 4, 5, 6].slowMeans(alpha, 2, 1, halvings)
      doAssert image.faults == faults
  # The image ends before its mask: the rows of both that it has count.
  let short = read(
    Gray8 & "/SMask 3 0 R",
    "\1\2\3\4",
    2,
    3,
    more = [streamObject(size(2, 3) & Gray8, "\1\2\3\4\5\6")],
  )
  doAssert short.rows == 2 and short.alpha.bytes == @[byte 1, 2, 3, 4]
  doAssert short.faults == {ifSamples}
  # Of another size it holds the rows that are there, and says how many there should be.
  let other = read(
    Gray8 & "/SMask 3 0 R",
    "\1",
    1,
    1,
    more = [streamObject(size(1, 9) & Gray8, "\7\7")],
  )
  doAssert other.alpha.height == cellsOf(2, other.alpha.halvings)
  doAssert other.alpha.fullHeight == 9 and other.faults == {ifMaskMended}

block softMaskCounts:
  # For each image that names it, as each unpacks it, and once more when it is an image
  # itself. The same image read again counts nothing.
  let
    mask = streamObject(size(4, 5) & Gray8, noise(20))
    image = streamObject(Gray8 & "/SMask 2 0 R", noise(100))
  var r = openPdf(fileOf(["<</Type/Catalog>>", mask, image, image, image]))
  var count = ImageCount()
  for (num, side, counted) in [
    (3, 10, 120), (3, 10, 120), (4, 10, 240), (5, 10, 360), (2, 4, 380), (4, 10, 380)
  ]:
    discard r.readImage(imageAt(num, side), 0, count)
    doAssert count.bytes == counted, $num & " counted " & $count.bytes
  # The table of a palette under the image counts for the image alone.
  let
    table = streamObject("/Filter/FlateDecode", deflate(newSeq[byte](2000)).text)
    entries = "/BitsPerComponent 8/ColorSpace[/Indexed/DeviceGray 2 3 0 R]/SMask 2 0 R"
  var palette = openPdf(
    fileOf(["<</Type/Catalog>>", mask, table, streamObject(entries, newString(100))])
  )
  var once = ImageCount()
  discard palette.readImage(imageAt(4), 0, once)
  let used = once.bytes
  doAssert used in 2120 .. 2200, $used

block largeMaskUnderMany:
  # One mask of 1,000 x 1,000 pixels in 1 bit under 1,000 images of one pixel: the page ends
  # at its limit, however small the file is. Each mask is unpacked, 125,000 bytes.
  const
    Limit = 1_000_000
    Images = 1000
  let mask = streamObject(
    size(1000, 1000) & "/ColorSpace/DeviceGray/BitsPerComponent 1/Filter/FlateDecode",
    deflate(newSeq[byte](125_000)).text,
  )
  var objects = @["<</Type/Catalog>>", mask]
  for _ in 1 .. Images:
    objects.add streamObject(Gray8 & "/SMask 2 0 R", "\x40")
  let file = fileOf(objects)
  doAssert file.len < 200_000
  var
    r = openPdf(file, PdfLimits(maxImageBytes: Limit))
    count = ImageCount()
    through, whole, refused = 0
  for num in 3 ..< 3 + Images:
    try:
      if r.readImage(imageAt(num, 1), 0, count).faults == {ifMask}:
        inc whole
      else:
        inc through
    except PdfLimitError as error:
      doAssert error.limit == "maxImageBytes"
      inc refused
  doAssert (through, whole, refused) == (7, 1, Images - 8), $(through, whole, refused)
  doAssert count.bytes == 8 * 125_001
  # What was read before the limit still is, and counts nothing.
  doAssert r.readImage(imageAt(3, 1), 0, count).faults == {}
  doAssert r.readImage(imageAt(10, 1), 0, count).faults == {ifMask}
  doAssert count.bytes == 8 * 125_001

block softMaskPastALimit:
  let
    # Unpacking it leaves a note.
    cut = deflate(bytes(noise(50))).text[0 .. 40]
    mask = streamObject(size(5, 10) & Gray8 & "/Filter/FlateDecode", cut)
    image = streamObject(Gray8 & "/SMask 2 0 R", noise(100))
  block theCount:
    # The image fits and its mask does not. Asked for again, the mask is refused before it
    # is unpacked: a second reader, which has told of nothing yet, has no note to give. It
    # is a JPEG, whose data is unpacked before its colour space, which counts too.
    const Limits = PdfLimits(maxImageBytes: 110)
    let
      packed = deflate(bytes(readFile(Jpegs / "grey_64x48_rst3.jpg"))).text
      jpeg = streamObject(
        size(64, 48) & Gray8 & "/Filter[/FlateDecode/DCTDecode]", packed[0 .. ^9]
      )
      file = fileOf(["<</Type/Catalog>>", jpeg, image, image])
    var count = ImageCount()
    privateAccess(PdfReader)
    var opened = 0'u64
    for asked in ["first", "again"]:
      var r = openPdf(file, Limits)
      # A count starts anew for another reader: both pass for the first.
      if asked == "first":
        opened = r.opening
      r.opening = opened
      let whole = r.readImage(imageAt(3), 0, count)
      doAssert whole.faults == {ifMask} and whole.colour.bytes == bytes(noise(100))
      doAssert (r.notes.len > 0) == (asked == "first"), asked
    # No other image fits from then on.
    var r = openPdf(file, Limits)
    r.opening = opened
    limited("maxImageBytes"):
      discard r.readImage(imageAt(4), 0, count)
  block countedFull:
    let two =
      fileOf(["<</Type/Catalog>>", mask, streamObject(Gray8, noise(100)), image])
    var r = openPdf(two, PdfLimits(maxImageBytes: 199))
    var count = ImageCount()
    discard r.readImage(imageAt(3), 0, count)
    limited("maxImageBytes"):
      discard r.readImage(imageAt(4), 0, count)
    doAssert r.notes.len == 0
  block itsData:
    # The unpacked mask passes the limit of a stream, which counts as for an image.
    let
      large = streamObject(
        size(40, 50) & Gray8 & "/Filter/FlateDecode", deflate(bytes(noise(2000))).text
      )
      masked = fileOf(["<</Type/Catalog>>", large, image])
    var r = openPdf(masked, PdfLimits(maxDecodedStreamBytes: 1000))
    var count = ImageCount()
    for asked in 1 .. 2:
      doAssert r.readImage(imageAt(3), 0, count).faults == {ifMask}
      doAssert count.bytes == 100 + 1000 * asked
  block itsCells:
    # 200 bytes of one bit a pixel are 1,600 cells. The mask is refused however few of them
    # a view needs, or it would come and go with the view.
    let
      packed = streamObject(
        size(40, 40) & "/ColorSpace/DeviceGray/BitsPerComponent 1", noise(200)
      )
      masked = fileOf(["<</Type/Catalog>>", packed, image])
    for (limit, faults) in [(1599, {ifMask}), (1600, {})]:
      for halvings in [0, 3]:
        var r = openPdf(masked, PdfLimits(maxDecodedStreamBytes: limit))
        var count = ImageCount()
        doAssert r.readImage(imageAt(3), halvings, count).faults == faults, $limit

block stencils:
  # 0 paints. Ten columns, so that the rest of the second byte is padding.
  for (decode, painted) in [("", 0'u8), ("/Decode[0 1]", 0), ("/Decode[1 0]", 255)]:
    let entries = "/BitsPerComponent 8" & decode # The depth is that of a stencil.
    let image = read(entries, "\xFF\x00\x0F\xFF", 10, 2, isStencil = true)
    let open = 255'u8 - painted
    var wanted =
      repeat(painted, 8) & repeat(open, 2) & repeat(open, 4) & repeat(painted, 6)
    doAssert image.alpha.bytes == wanted, decode
    doAssert image.colour == Plane() and image.faults == {}
  let half = read("", "\x40\x80", 2, 2, 1, isStencil = true)
  doAssert half.alpha.bytes == @[byte 128] and half.alpha.channels == 1

block countedOnce:
  const Limits = PdfLimits(maxImageBytes: 150)
  let
    gray = streamObject(Gray8, noise(100))
    # Unpacking it leaves a note.
    cut = streamObject(
      Gray8 & "/Filter/FlateDecode", deflate(bytes(noise(50))).text[0 .. 40]
    )
  var r = openPdf(fileOf(["<</Type/Catalog>>", gray, gray, cut]), Limits)
  var count = ImageCount()
  proc ask(num: int, side = 10, halvings = 0): ReducedImage =
    r.readImage(imageAt(num, side), halvings, count)

  # Read again, as after it was dropped, and halved otherwise.
  for halvings in [0, 0, 3, 1, 0]:
    doAssert ask(2, halvings = halvings).rows == 10
  doAssert count.bytes == 100
  for _ in 1 .. 2:
    limited("maxImageBytes"):
      discard ask(3)
  # From then on nothing new is unpacked, but what was read before still is.
  limited("maxImageBytes"):
    discard ask(4, 1)
  doAssert r.notes.len == 0, "unpacked past the limit"
  doAssert ask(2).rows == 10 and count.bytes == 200

block pageAfterPage:
  # A long document loses no page: the count is that of a page, and the reader keeps none.
  let gray = streamObject(Gray8, noise(100))
  var r = openPdf(
    fileOf(["<</Type/Catalog>>", gray, gray, gray, gray, gray, gray]),
    PdfLimits(maxImageBytes: 350),
  )
  for num in 2 .. 7:
    var page = ImageCount()
    doAssert r.readImage(imageAt(num), 0, page).rows == 10 and page.bytes == 100
  # On one page the same data under six numbers counts for each: the fourth passes the limit.
  var page = ImageCount()
  for num in 2 .. 4:
    doAssert r.readImage(imageAt(num), 0, page).rows == 10
  for num in 5 .. 7:
    limited("maxImageBytes"):
      discard r.readImage(imageAt(num), 0, page)
  doAssert page.bytes == 400

block countedBeforeItFails:
  # What cannot be shown was unpacked all the same: 100 bytes are no row of 1,000.
  let useless = streamObject(Gray8, noise(100))
  var r = openPdf(
    fileOf(["<</Type/Catalog>>", useless, useless]), PdfLimits(maxImageBytes: 150)
  )
  var count = ImageCount()
  leftOut PdfSyntaxError, "no whole row":
    r.readImage(imageAt(2, 1000), 0, count)
  limited("maxImageBytes"):
    discard r.readImage(imageAt(3), 0, count)
  # What the dictionary rules out is not unpacked, so that it counts nothing.
  let spaceless = streamObject("/BitsPerComponent 8", noise(100))
  var other = openPdf(fileOf(["<</Type/Catalog>>", spaceless]))
  var none = ImageCount()
  leftOut PdfSyntaxError, "no colour space":
    other.readImage(imageAt(2), 0, none)
  doAssert none.bytes == 0

block refusedAtItsLimit:
  # Data that passes the limit of one stream was unpacked as far as that, which counts each
  # time: a page of such images ends at `maxImageBytes`, and the next is not unpacked.
  let
    large =
      streamObject(Gray8 & "/Filter/FlateDecode", deflate(bytes(noise(2000))).text)
    cut = streamObject(
      Gray8 & "/Filter/FlateDecode", deflate(bytes(noise(50))).text[0 .. 40]
    )
  var r = openPdf(
    fileOf(["<</Type/Catalog>>", large, large, cut]),
    PdfLimits(maxDecodedStreamBytes: 1000, maxImageBytes: 2500),
  )
  var count = ImageCount()
  for (num, counted) in [(2, 1000), (3, 2000), (2, 3000)]:
    limited("maxDecodedStreamBytes"):
      discard r.readImage(imageAt(num, 40), 0, count)
    doAssert count.bytes == counted
  for num in [2, 4]:
    limited("maxImageBytes"):
      discard r.readImage(imageAt(num, 1), 0, count)
  doAssert count.bytes == 3000 and r.notes.len == 0, "unpacked past the limit"

func paletteOver(table: int, data: string): string =
  ## An image whose palette of three grays is written in place, its table by reference.
  streamObject(
    "/BitsPerComponent 8/ColorSpace[/Indexed/DeviceGray 2 " & $table & " 0 R]", data
  )

block paletteOfManyImages:
  # Small images over one table that unpacks to much. Nothing of a space written in place
  # is kept, so that the table counts for each image: the page ends at `maxImageBytes`.
  let
    packed = deflate(newSeq[byte](2000)).text
    table = streamObject("/Filter/FlateDecode", packed)
    small = paletteOver(2, "\x00\x01\x02\x00")
    # Unpacking the table of this one leaves a note.
    cut = streamObject("/Filter/FlateDecode", packed[0 .. ^9])
  var r = openPdf(
    fileOf(
      ["<</Type/Catalog>>", table, small, small, small, small, paletteOver(8, "x"), cut]
    ),
    PdfLimits(maxImageBytes: 7000),
  )
  var count = ImageCount()
  # Read again, the table is unpacked again and counts nothing more.
  for (num, counted) in [(3, 2004), (3, 2004), (4, 4008), (5, 6012)]:
    doAssert r.readImage(imageAt(num, 2), 0, count).rows == 2
    doAssert count.bytes == counted, $num & " counted " & $count.bytes
  for (num, side) in [(6, 2), (7, 1)]:
    limited("maxImageBytes"):
      discard r.readImage(imageAt(num, side), 0, count)
  doAssert r.notes.len == 0, "unpacked past the limit"

block paletteRefused:
  # A table refused at a limit was unpacked that far, which counts each time: asked for
  # again, by this image or another, it is unpacked again.
  let
    packed = deflate(newSeq[byte](2000)).text
    table = streamObject("/Filter/FlateDecode", packed)
    small = paletteOver(2, "\x00\x01\x02\x00")
    cut = streamObject("/Filter/FlateDecode", packed[0 .. ^9])
    file = fileOf(["<</Type/Catalog>>", table, small, small, paletteOver(6, "x"), cut])
  for (limits, name, each) in [
    (PdfLimits(maxColourBytes: 1000, maxImageBytes: 5000), "maxColourBytes", 2000),
    (
      PdfLimits(maxDecodedStreamBytes: 1000, maxImageBytes: 2500),
      "maxDecodedStreamBytes",
      1000,
    ),
  ]:
    var r = openPdf(file, limits)
    var count = ImageCount()
    for (num, times) in [(3, 1), (4, 2), (3, 3)]:
      limited(name):
        discard r.readImage(imageAt(num, 2), 0, count)
      doAssert count.bytes == times * each, name & " counted " & $count.bytes
    for (num, side) in [(5, 1), (3, 2)]:
      limited("maxImageBytes"):
        discard r.readImage(imageAt(num, side), 0, count)
    doAssert r.notes.len == 0, "unpacked past the limit"

proc unpackings(
    file: string, limits: PdfLimits, nums: openArray[int], side: int, refusal: string
): tuple[times: int, bytes: int64] =
  ## Asks for the images in turn until the count of the page ends it, and once more for
  ## each. Every refusal before that, by the name `refusal`, was an unpacking.
  var r = openPdf(file, limits)
  var count = ImageCount()
  var ended = false
  for i in 0 ..< 100:
    try:
      discard r.readImage(imageAt(nums[i mod nums.len], side), 0, count)
      doAssert false, "an image was read"
    except PdfLimitError as error:
      if error.limit == "maxImageBytes":
        ended = true
        break
      doAssert error.limit == refusal, error.limit
      inc result.times
  doAssert ended, "asked 100 times, the count at " & $count.bytes
  result.bytes = count.bytes
  for num in nums:
    limited("maxImageBytes"):
      discard r.readImage(imageAt(num, side), 0, count)
  doAssert count.bytes == result.bytes

block sameImageAgain:
  # One image asked for again and again ends the count as soon as different images do.
  proc check(
      name, image: string,
      more: openArray[string],
      limits: PdfLimits,
      side: int,
      refusal: string,
  ) =
    # The images are objects 2 to 11, and `more` from 12 on.
    var objects = @["<</Type/Catalog>>"]
    for _ in 1 .. 10:
      objects.add image
    objects.add more
    let
      file = fileOf(objects)
      different =
        unpackings(file, limits, [2, 3, 4, 5, 6, 7, 8, 9, 10, 11], side, refusal)
      same = unpackings(file, limits, [2], side, refusal)
    doAssert same == different, name & ": " & $same & ", not " & $different

  let
    zeros = deflate(newSeq[byte](20_000)).text
    table = streamObject("/Filter/FlateDecode", zeros)
    palette = "/BitsPerComponent 8/ColorSpace[/Indexed/DeviceGray 2 12 0 R]"
    strict = PdfLimits(maxDecodedStreamBytes: 10_000, maxImageBytes: 50_000)
  check(
    "data refused",
    streamObject(palette & "/Filter/FlateDecode", zeros),
    [streamObject("", "\x00\x80\xFF")],
    strict,
    200,
    "maxDecodedStreamBytes",
  )
  check(
    "palette refused",
    streamObject(palette, "\x00"),
    [table],
    strict,
    1,
    "maxDecodedStreamBytes",
  )
  check(
    "tint samples refused",
    streamObject(
      "/BitsPerComponent 8/ColorSpace[/Separation/X/DeviceGray 12 0 R]", "\x00"
    ),
    [
      streamObject(
        "/FunctionType 0/Domain[0 1]/Range[0 1]/Size[20000]/BitsPerSample 8" &
          "/Filter/FlateDecode",
        zeros,
      )
    ],
    strict,
    1,
    "maxDecodedStreamBytes",
  )
  check(
    "a JPEG under a refused palette",
    streamObject(
      palette & "/Filter/DCTDecode", readFile(Jpegs / "progressive_64x48.jpg")
    ),
    [table],
    strict,
    64,
    "maxDecodedStreamBytes",
  )

block coloursThatDoNotFit:
  # A palette that takes the count past its limit: the image is forgotten, so that asking
  # again is refused before its table is unpacked. A second reader tells: unpacking the
  # cut table would leave a note, which a reader lists once.
  let
    cut = streamObject("/Filter/FlateDecode", deflate(newSeq[byte](2000)).text[0 .. ^9])
    file = fileOf(["<</Type/Catalog>>", cut, paletteOver(2, "\x00")])
    limits = PdfLimits(maxImageBytes: 1000)
  var count = ImageCount()
  privateAccess(PdfReader)
  var opened = 0'u64
  for asked in ["first", "again"]:
    var r = openPdf(file, limits)
    # A count starts anew for another reader: both pass for the first.
    if asked == "first":
      opened = r.opening
    r.opening = opened
    limited("maxImageBytes"):
      discard r.readImage(imageAt(3, 1), 0, count)
    doAssert (r.notes.len > 0) == (asked == "first"), asked

block paletteKept:
  # A palette behind a reference is kept by the reader like any space: under five images
  # its table is unpacked once, and counts with the first.
  const Entries = "/BitsPerComponent 8/ColorSpace 3 0 R"
  let
    table = streamObject("/Filter/FlateDecode", deflate(newSeq[byte](2000)).text)
    small = streamObject(Entries, "\x00\x01\x02\x00")
    file = fileOf(
      [
        "<</Type/Catalog>>", table, "[/Indexed/DeviceGray 2 2 0 R]", small, small,
        small, small, small,
      ]
    )
  var r = openPdf(file)
  var count = ImageCount()
  for num in 4 .. 8:
    doAssert r.readImage(imageAt(num, 2), 0, count).rows == 2
  doAssert count.bytes == 2000 + 3 * sizeof(Rgb) + 5 * 4, $count.bytes
  # So is the error of one that was refused: the second image unpacks nothing.
  var strict = openPdf(file, PdfLimits(maxDecodedStreamBytes: 1000))
  var refused = ImageCount()
  for num in 4 .. 5:
    limited("maxDecodedStreamBytes"):
      discard strict.readImage(imageAt(num, 2), 0, refused)
    doAssert refused.bytes == 1000, $refused.bytes

block limitsOfOneImage:
  # A JPEG counts what it unpacks to, not its packed data.
  let jpeg = readFile(Jpegs / "progressive_64x48.jpg")
  const Entries = Rgb8 & "/Filter/DCTDecode"
  doAssert jpeg.len < 64 * 48 * 3 - 1
  limited("maxImageBytes"):
    discard
      read(Entries, jpeg, 64, 48, limits = PdfLimits(maxImageBytes: 64 * 48 * 3 - 1))
  discard read(Entries, jpeg, 64, 48, limits = PdfLimits(maxImageBytes: 64 * 48 * 3))
  limited("maxDecodedStreamBytes"):
    discard read(
      Entries,
      jpeg,
      64,
      48,
      8,
      limits = PdfLimits(maxDecodedStreamBytes: 64 * 48 * 3 - 1),
    )
  # 1,000 bytes of samples become 24,000 of colours, unless they are halved.
  const Two = "/BitsPerComponent 1/ColorSpace[/Indexed/DeviceRGB 1<000000FFFFFF>]"
  const Small = PdfLimits(maxDecodedStreamBytes: 23_999)
  limited("maxDecodedStreamBytes"):
    discard read(Two, noise(1000), 80, 100, limits = Small)
  doAssert read(Two, noise(1000), 80, 100, 1, limits = Small).rows == 100
  # One row of them, halved or not.
  limited("maxPredictorRowBytes"):
    discard read(
      Two, noise(1000), 8000, 1, 8, limits = PdfLimits(maxPredictorRowBytes: 23_999)
    )
  # Four inks take more room than three colours.
  limited("maxPredictorRowBytes"):
    discard read(
      "/ColorSpace/DeviceCMYK/BitsPerComponent 8",
      noise(400),
      100,
      1,
      limits = PdfLimits(maxPredictorRowBytes: 399),
    )

block noStream:
  var r = openPdf(imageFile("", "", ["7"]))
  var count = ImageCount()
  for num in [1, 3, 9]:
    leftOut PdfSyntaxError, "object " & $num & " is no stream":
      r.readImage(imageAt(num, 1), 0, count)

block seeds:
  # The inputs that the fuzzer starts from, and each cut and changed a little.
  for seed in imageSeeds():
    for i in 0 .. seed.high:
      checkImage(bytes(seed[0 .. i]))
      var changed = bytes(seed)
      changed[i] = changed[i] xor 0x11
      checkImage(changed)

block tintsOfAPhotograph:
  # 4,000 x 4,000 pixels in one ink. The function is called for each tint of a band of 16
  # rows, not for each pixel: 250 times 256 calls.
  const
    Side = 4000
    Ink = "/BitsPerComponent 8/ColorSpace[/Separation/S/DeviceRGB 3 0 R]"
    Colour = "/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]"
    Rolls = "{" & "7 ".repeat(97) & "97 1 roll ".repeat(900) & "}"
  var data = newString(Side * Side)
  for i, sample in data.mpairs:
    sample = char(i and 255)
  proc read(program: string, most: int): ReducedImage =
    read(
      Ink,
      data,
      Side,
      Side,
      halvings = 3,
      more = [streamObject(Colour, program)],
      limits = PdfLimits(maxTintEvaluations: most),
    )

  let shown = read("{dup dup}", 250 * 256)
  doAssert shown.rows == Side and shown.faults == {}
  limited("maxTintEvaluations"):
    discard read("{dup dup}", 250 * 256 - 1)
  limited("maxTintEvaluations"):
    discard read(Rolls, 250 * 256)

block tintsOfManyImages:
  const
    Colour = "/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]"
    Ink = "[/Separation/S/DeviceRGB 2 0 R]"
    Spot = "/BitsPerComponent 8/ColorSpace" & Ink
    Table = "/BitsPerComponent 8/ColorSpace[/Indexed" & Ink & " 3<00112233>]"
    Four = "\0\1\2\3"
  let
    gray = streamObject(Gray8 & "/SMask 8 0 R", Four)
    file = fileOf(
      [
        "<</Type/Catalog>>",
        streamObject(Colour, "{dup dup}"),
        streamObject(Spot, Four),
        streamObject(Spot, Four),
        streamObject(Spot, Four),
        streamObject(Table, "\0"), # Its palette is read, and then a row is missing.
        gray,
        streamObject(size(2, 2) & Table, Four), # Not gray, so that it is no soft mask.
      ]
    )
  proc page(most: int): (PdfReader, ImageCount) =
    (openPdf(file, PdfLimits(maxTintEvaluations: most)), ImageCount())

  # Four tints each: two images, read again and again, and no third one on that page.
  var (r, count) = page(8)
  for num in [3, 3, 4, 3, 4]:
    doAssert r.readImage(imageAt(num, 2), 0, count).rows == 2
  for _ in 1 .. 2:
    limited("maxTintEvaluations"):
      discard r.readImage(imageAt(5, 2), 0, count)
  doAssert r.readImage(imageAt(3, 2), 1, count).rows == 2
  # The next page counts anew.
  var next = ImageCount()
  doAssert r.readImage(imageAt(5, 2), 0, next).rows == 2

  # What a refused image took is gone: here all but one, too few for another.
  var (strict, spent) = page(3)
  for num in [3, 4]:
    limited("maxTintEvaluations"):
      discard strict.readImage(imageAt(num, 2), 0, spent)
  var (other, refused) = page(8)
  for _ in 1 .. 2:
    leftOut PdfSyntaxError, "no whole row":
      other.readImage(imageAt(6, 2), 0, refused)
  limited("maxTintEvaluations"):
    discard other.readImage(imageAt(6, 2), 0, refused)

  # A mask that is not used took its part, too.
  var (masked, both) = page(7)
  doAssert masked.readImage(imageAt(7, 2), 0, both).faults == {ifMask}
  limited("maxTintEvaluations"):
    discard masked.readImage(imageAt(3, 2), 0, both)

block scanInAHeavyInk:
  # A page with JBIG2 data in a spot colour whose function is heavy pays for both, once.
  const
    Rolls = "{" & "7 ".repeat(97) & "97 1 roll ".repeat(900) & "}"
    Ink = Bit & "/ColorSpace[/Separation/S/DeviceRGB 3 0 R]"
    Pixels = ScanWidth * ScanHeight div 8 # What those that were decoded count.
    Calls = 2 # One for paper and one for ink.
  proc page(
      limits: PdfLimits, refusal = "", entries = jbig2("", Ink), data = drawn
  ): seq[(int64, int)] =
    ## The bytes and the tints that the page has counted each time the image is asked for.
    let function = streamObject("/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]", Rolls)
    var r = openPdf(imageFile(entries, data, [function]), limits)
    var count = ImageCount()
    result = @[]
    for _ in 1 .. 3:
      let image = DrawImage(id: Image, width: ScanWidth, height: ScanHeight)
      if refusal == "":
        doAssert r.readImage(image, 0, count).rows == ScanHeight
      else:
        limited(refusal):
          discard r.readImage(image, 0, count)
      let left = count.tintBudget(PdfRef(num: 99), limits).most
      result.add (count.bytes, limits.maxTintEvaluations - left)

  let
    shown = page(PdfLimits())
    (bytes, tints) = shown[0]
    aCall = tints div Calls
    # As many rows that no decoder made, in the same ink.
    plain = page(PdfLimits(), entries = Ink, data = "\x0F".repeat(8 * ScanHeight))
  doAssert shown == repeat((bytes, tints), 3), $shown
  doAssert plain == repeat((bytes - Pixels, tints), 3), $plain & $shown
  doAssert aCall > 900 * 97 div 32 and tints == Calls * aCall, $shown
  doAssert page(PdfLimits(maxImageBytes: bytes, maxTintEvaluations: tints)) == shown
  # Refused for the last tint: the pixels were decoded, and one call made.
  doAssert page(PdfLimits(maxTintEvaluations: tints - 1), "maxTintEvaluations") ==
    repeat((bytes, tints - aCall), 3)
  # Refused for its pixels: no function was called.
  let few = page(PdfLimits(maxImageBytes: Pixels), "maxImageBytes")
  doAssert few == repeat((few[0][0], 0), 3) and few[0][0] > Pixels, $few

block packedStencils:
  # Sample 0 paints, and `/Decode[1 0]` turns that round. No colour space and no bits belong
  # to a stencil, so that neither is missed.
  let
    rows = drawing()
    g4 = rows.fax
    inked = rows.grays(255) # The coverage where black paints.
    blank = rows.grays(0)
  const G4 = "/K -1/Columns 61"
  proc stencil(
      entries, data: string,
      width = FaxWidth,
      height = FaxHeight,
      halvings = 0,
      limits = PdfLimits(),
  ): ReducedImage =
    read(
      entries,
      data,
      width,
      height,
      halvings,
      [streamObject("", letters)],
      isStencil = true,
      limits = limits,
    )

  proc checkAll(entries, data: string, cover: seq[byte], width = FaxWidth) =
    for halvings in 0 .. 3:
      let image = stencil(entries, data, width, halvings = halvings)
      doAssert image.alpha.bytes == cover.slowMeans(width, 1, halvings), entries
      doAssert image.colour.bytes.len == 0 and image.rows == FaxHeight
      doAssert image.faults == {}, entries & $image.faults

  for (entries, data, cover) in [
    (faxed(G4, ""), g4, inked),
    (faxed(G4 & "/BlackIs1 true", ""), g4, blank),
    (faxed(G4, "/Decode[1 0]"), g4, blank),
    (faxed(G4 & "/BlackIs1 true", "/Decode[1 0]"), g4, inked),
    (faxed("/Columns 61", ""), rows.fax(0), inked),
    (faxed("/K 4/Columns 61", ""), rows.fax(4), inked),
    (
      "/Filter[/FlateDecode/CCITTFaxDecode]/DecodeParms[null<<" & G4 & ">>]",
      deflate(g4.bytes).text,
      inked,
    ),
  ]:
    checkAll(entries, data, cover)
  let ink = scanned(ink = 255)
  for (entries, data) in [
    (jbig2(Shared, ""), scan),
    (jbig2("", ""), drawn),
    (
      "/Filter[/ASCIIHexDecode/JBIG2Decode]/DecodeParms[null<<" & Shared & ">>]",
      scan.toHex & ">",
    ),
  ]:
    checkAll(entries, data, ink, ScanWidth)

  # Rows without data are not painted, and told of.
  let cut = stencil(faxed(G4, ""), g4[0 ..< g4.len div 2])
  doAssert cut.rows in 10 .. 30 and cut.faults == {ifSamples}
  doAssert cut.alpha.bytes == inked[0 ..< cut.rows * FaxWidth]
  let cutScan = stencil(jbig2("", ""), drawn[0 ..< ^60], ScanWidth)
  doAssert cutScan.rows in 1 .. 39 and cutScan.faults == {ifSamples, ifUncertain}
  doAssert cutScan.alpha.bytes == ink[0 ..< cutScan.rows * ScanWidth]
  leftOut PdfSyntaxError, "no whole row":
    stencil(faxed(G4, ""), "")
  leftOut PdfError, "no page information":
    stencil(jbig2("", ""), "", ScanWidth)

  # The limits are those of an image of fax data.
  limited("maxImageBytes"):
    discard
      stencil(faxed(G4, ""), g4, limits = PdfLimits(maxImageBytes: 8 * FaxHeight - 1))
