## Reads an image whose dictionary, data and size are arbitrary, whole and halved, and so is
## the soft mask that its dictionary may name, or the colour key that it may hold.
##
## Build and run it with `nim fuzz freadimage`.
## Fuzz settings: release, max_len=4096, timeout=5

import std/[assertions, bitops, strutils]
import nimDeflate/deflate
import nimPDFio/[limits, objects, reader]
import nimPDFio/draw/[list, readimage]
import ./[fccitt, fdocpages, fjbig2]

const
  Separator = "\n\xFF\n"
    ## In the fuzzer's input, between the entries and the data of the image, and of a mask
    ## that can follow: object 5.
  Cap = 1 shl 16
  Limits = PdfLimits(
    maxDecodedStreamBytes: Cap,
    maxPredictorRowBytes: Cap,
    maxImageBytes: Cap,
    maxColourBytes: Cap,
  )
  Spot =
    "[/Separation/Spot/DeviceCMYK<</FunctionType 2/Domain[0 1]/N 1/C0[0 0 0 0]/C1[0 1 1 0]>>]"

func streamObject*(entries, data: string): string =
  ## The body of a stream object with these entries beside its `/Length`.
  "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

func slowMeans*(
    pixels, alpha: openArray[byte], width, channels, halvings: int
): seq[byte] =
  ## What halving gives, worked out one cell at a time: each halving makes a cell of the up
  ## to four cells half its size, each counted by the pixels that it covers, and a half goes
  ## to the even number. With an `alpha`, a byte for each pixel, each is counted by its own
  ## as well, which is halved like a gray image, and is 0 where none of the four shows.
  let height = pixels.len div (width * channels)
  result = @pixels
  var shares = @alpha
  for done in 0 ..< halvings:
    let
      side = 1 shl done
      across = (width + side - 1) div side
      down = (height + side - 1) div side
    var halved: seq[byte] = @[]
    for top in countup(0, down - 1, 2):
      for left in countup(0, across - 1, 2):
        for channel in 0 ..< channels:
          var sum, count = 0
          for y in top ..< min(top + 2, down):
            for x in left ..< min(left + 2, across):
              let
                covered =
                  (min((x + 1) * side, width) - x * side) *
                  (min((y + 1) * side, height) - y * side)
                counted =
                  if shares.len > 0:
                    covered * int(shares[y * across + x])
                  else:
                    covered
              sum += counted * int(result[(y * across + x) * channels + channel])
              count += counted
          let whole = sum div max(1, count)
          if count > 0 and (
            2 * (sum mod count) > count or
            (2 * (sum mod count) == count and whole mod 2 == 1)
          ):
            halved.add byte(whole + 1)
          else:
            halved.add byte(whole)
    result = halved
    if shares.len > 0:
      shares = alpha.slowMeans([], width, 1, done + 1)

func slowMeans*(pixels: openArray[byte], width, channels, halvings: int): seq[byte] =
  ## The same without an alpha.
  pixels.slowMeans([], width, channels, halvings)

proc read(file: string, image: DrawImage, halvings: int): ReducedImage =
  var r = openPdf(file, Limits)
  var count = ImageCount()
  result = r.readImage(image, halvings, count)

func checkCells(full, small: ReducedImage) =
  ## `small` holds the means of `full`, which was read without halving it.
  let
    # A stencil has no other plane than this one.
    pixels = if full.colour.bytes.len > 0: full.colour else: full.alpha
    cells = if small.colour.bytes.len > 0: small.colour else: small.alpha
  doAssert pixels.halvings == 0 and pixels.bytes.len <= Cap
  doAssert pixels.height == full.rows and full.rows in 1 .. pixels.fullHeight
  doAssert pixels.bytes.len == pixels.width * pixels.height * pixels.channels
  doAssert small.rows == full.rows and small.faults == full.faults
  let alpha =
    if full.isByAlpha:
      full.alpha.bytes
    else:
      @[]
  doAssert cells.bytes ==
    pixels.bytes.slowMeans(alpha, pixels.width, pixels.channels, cells.halvings)
  doAssert (full.alpha.bytes.len > 0) == (small.alpha.bytes.len > 0)
  if full.colour.bytes.len > 0:
    doAssert full.alpha.channels in [0, 1] and full.alpha.bytes.len <= Cap

proc checkImage*(input: openArray[byte]) {.raises: [].} =
  ## An image gives a PDF error, or cells that are the means of the whole image. The first
  ## bytes say how often it is halved, what is done to the data, and the size.
  # Comparing objects has a recursive forward declaration without an effect.
  {.cast(raises: []).}:
    if input.len >= 4:
      let
        text = substr(input.toOpenArrayChar(4, input.high))
        parts = text.split(Separator)
        halvings = int(input[0] mod 12)
        data =
          if parts.len < 2:
            ""
          elif input[1].testBit(0):
            let packed = deflate(parts[1].toOpenArrayByte(0, parts[1].high))
            substr(packed.toOpenArrayChar(0, packed.high))
          else:
            parts[1]
        filter = if input[1].testBit(0): "/Filter/FlateDecode" else: ""
        # A large size against little data, or one that the data can fill.
        size =
          if input[1].testBit(1):
            1 shl 20
          else:
            1
        image = DrawImage(
          id: PdfRef(num: 2),
          width: int32(int(input[2]) * size),
          height: int32(int(input[3]) * size),
          isStencil: input[1].testBit(2),
        )
        file = fileOf(
          [
            "<</Type/Catalog>>",
            streamObject(parts[0] & filter, data),
            Spot,
            streamObject("", "\x00\x80\xFF\x10\x20\x30"),
            if parts.len > 3:
              streamObject(parts[2], parts[3])
            else:
              "null",
          ]
        )
      try:
        let
          full = file.read(image, 0)
          small = file.read(image, halvings)
        checkCells(full, small)
        if full.colour.bytes.len > 0:
          # Halved where it is held, with its mask: the same as read so.
          let whole = full.colour
          doAssert small.colour.halvings ==
            usableHalvings(whole.width, whole.fullHeight, halvings)
          var held = full
          held.halve(sidesFor(whole.fullWidth, whole.fullHeight, halvings))
          doAssert held == small
      except PdfError:
        discard

func imageSeeds*(): seq[string] =
  ## An input for each way that samples are stored, each kind of colour space, masks of some
  ## sizes and colour keys.
  const
    Data = Separator & "\x00\x40\x80\xC0\xFF\x20\x60\xA0\xE0\x10\x50\x90"
    Masked = "/ColorSpace/DeviceGray/BitsPerComponent 8/SMask 5 0 R" & Data & Separator
  result = @[
    "\x01\x00\x03\x04/ColorSpace/DeviceGray/BitsPerComponent 8" & Data,
    "\x01\x01\x02\x02/ColorSpace/DeviceRGB/BitsPerComponent 8/Decode[1 0 1 0 1 0]" & Data,
    "\x02\x00\x03\x01/ColorSpace/DeviceCMYK/BitsPerComponent 8/Mask[1 2]" & Data,
    "\x01\x01\x05\x04/ColorSpace[/Indexed/DeviceRGB 3<000000FF000000FF00>]/BitsPerComponent 2" &
      Data,
    "\x03\x01\x05\x04/ColorSpace[/Indexed 3 0 R 5 4 0 R]/BitsPerComponent 4" & Data,
    "\x01\x01\x02\x03/ColorSpace 3 0 R/BitsPerComponent 16" & Data,
    "\x01\x00\x02\x02/ColorSpace[/Lab<</WhitePoint[.9 1 .8]>>]/BitsPerComponent 3" & Data,
    "\x01\x00\x02\x02/ColorSpace[/ICCBased 4 0 R]" & Data,
    "\x02\x04\x09\x05/ImageMask true/Decode[1 0]" & Data,
    "\x08\x03\x01\x01/ColorSpace/DeviceGray/BitsPerComponent 1" & Data,
    "\x01\x00\x08\x08/Filter/DCTDecode" & Separator,
    "\x01\x00\x08\x08/Filter/JPXDecode" & Data,
    "\x01\x00\x02\x02/ColorSpace/DeviceRGB/BitsPerComponent 8/Mask[0 0 64 64 128 128]" &
      Data,
    "\x02\x00\x05\x04/ColorSpace/DeviceGray/BitsPerComponent 4/Mask[4 9 1 1]/Decode[1 0]" &
      Data,
    "\x01\x00\x03\x02/ColorSpace/DeviceGray/BitsPerComponent 16/Mask[.5 32896.5]" & Data,
    "\x01\x01\x05\x04/ColorSpace[/Indexed/DeviceRGB 1<000000FF0000>]/BitsPerComponent 2/Mask[2 3]" &
      Data,
    "\x01\x00\x03\x01/ColorSpace/DeviceCMYK/BitsPerComponent 8/Mask[0 1 0 99 0 200 0 255]" &
      Data,
    "\x01\x00\x03\x04" & Masked &
      "/Width 3/Height 4/ColorSpace/DeviceGray/BitsPerComponent 8" & Data,
    "\x02\x00\x04\x03" & Masked &
      "/Width 5/Height 9/ColorSpace/DeviceGray/BitsPerComponent 4/Decode[1 0]" & Data,
    "\x01\x00\x02\x05" & Masked &
      "/Width 1/Height 1/ColorSpace/DeviceGray/BitsPerComponent 16/Matte[0]" & Data,
    "\x01\x00\x18\x0A/BitsPerComponent 1/Filter/CCITTFaxDecode/DecodeParms<</K -1/Columns 24>>" &
      Separator & Faxes[0].data,
  ]
  # Pages of 16 by 8, each after its globals and a byte with their length.
  for scan in jbig2Seeds():
    let letters = 1 + ord(scan[0])
    result.add "\x01\x00\x10\x08/BitsPerComponent 1/Filter/JBIG2Decode" &
      "/DecodeParms<</JBIG2Globals 5 0 R>>" & Separator & scan[letters .. ^1] & Separator &
      Separator & scan[1 ..< letters]

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in imageSeeds():
      writeFile(corpus / ("image-" & $i), seed)
    # Pictures small enough for the fuzzer to change.
    for name in ["cmyk_17x9_q50", "enc_grey_h2v2_20x20", "enc_prog_420_7x3"]:
      let jpeg = readFile("tests/data/jpeg" / name & ".jpg")
      writeFile(corpus / name, "\x01\x00\x07\x03/Filter/DCTDecode" & Separator & jpeg)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      if len > 0:
        checkImage(data.toOpenArray(0, int(len) - 1))
      result = 0
