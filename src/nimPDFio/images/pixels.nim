## A picture in memory, and the PNG file of one.

from std/strbasics import add
import ../objects
import nimDeflate/[deflater, pieceblocks, pieces]
from nimDeflate/crc32 import crc32

type
  ImageFault* = enum
    ## What was worked around in an image. `$` gives a sentence for a user.
    ifSamples = "the image's data is cut or damaged"
    ifUncertain =
      "parts of the image may be wrong: its data does not end as it should, and may be cut"
    ifSize = "the image's data has another size than its dictionary says"
    ifBits =
      "the image has no usable /BitsPerComponent: read with 8, or fax and JBIG2 data with 1"
    ifColourSpace = "the image's colour space was repaired or approximated"
    ifOwnColours =
      "the image's /ColorSpace does not fit: JPEG data says its colours, other data is gray"
    ifDecode = "the image's /Decode is too short or no list of numbers, and is not used"
    ifColours = "the image has tints for which its colour space gives no colour"
    ifMask = "the image has a mask, which is not used"
    ifMaskMended = "the image's mask was repaired or approximated, or its data is cut"
    ifMatte =
      "the image's colours are mixed with the /Matte of its soft mask, which stays in them"

  Pixels* = object
    ## A picture of 8 bits a channel. `width`, `height`, `channels`, `pixels` and `alpha`
    ## are what `addImage` takes. A plain value: it may be handed to another thread.
    width*, height*: int ## In pixels.
    channels*: int ## 1 is grey, 3 red, green and blue.
    pixels*: string ## `channels` bytes a pixel, rows from the top, no padding.
    alpha*: string
      ## A byte a pixel, from 0, seen through, to 255, opaque. Empty: all opaque.
    faults*: set[ImageFault] ## What was worked around to get the pixels.
    missing*: int ## How many things that belong in the picture it could not show.

const
  Signature = "\x89PNG\r\n\x1A\n"
  MaxSide = int32.high ## The widest and highest picture a PNG file can say.
  UpFilter = 2'u8 ## Each byte is written as its difference from the one above.
  PackedPiece = 64 * 1024 ## The most data bytes of an IDAT chunk.

func holds(bytes, width, height, channels: int): bool =
  # Divides, since the product of the three can be too large for an int.
  let pixels = bytes div channels
  bytes mod channels == 0 and pixels mod width == 0 and pixels div width == height

func checkPixels*(
    width, height, channels, pixelBytes, alphaBytes: int, what = "PDF image"
) =
  ## Raises `PdfValueError` unless the bytes of pixels and of alpha are as many as
  ## a picture of this size has. No alpha bytes at all stand for no alpha.
  let size = $width & " x " & $height
  if width < 1 or height < 1:
    raise newException(PdfValueError, what & " has no pixels: " & size)
  if channels notin [1, 3]:
    raise newException(
      PdfValueError, what & " channels neither 1 (grey) nor 3 (RGB): " & $channels
    )
  if not pixelBytes.holds(width, height, channels):
    raise newException(
      PdfValueError,
      what & " needs " & size & " x " & $channels & " bytes of pixels, got " &
        $pixelBytes,
    )
  if alphaBytes != 0 and not alphaBytes.holds(width, height, 1):
    raise newException(
      PdfValueError, what & " needs " & size & " bytes of alpha, got " & $alphaBytes
    )

func addNumber(file: var string, value: uint32) =
  ## Four bytes, the highest first.
  for shift in countdown(24, 0, 8):
    file.add char((value shr shift) and 255)

func addChunk(file: var string, kind: string, data: openArray[char]) =
  file.addNumber(uint32(data.len))
  let start = file.len
  file.add kind
  file.add data
  file.addNumber(crc32(file.toOpenArrayByte(start, file.high)))

func filterRow(p: Pixels, y: int, above, filtered: var seq[byte]) =
  ## Puts row `y` into `filtered` as a PNG file holds it, the alpha of each pixel behind
  ## its channels. `above` holds the row before, unfiltered, and takes this one.
  let
    hasAlpha = p.alpha.len > 0
    first = y * p.width
  var at = 0
  template put(sample: char) =
    let value = byte(sample)
    filtered[at + 1] = value - above[at]
    above[at] = value
    inc at

  for i in first ..< first + p.width:
    for c in 0 ..< p.channels:
      put(p.pixels[i * p.channels + c])
    if hasAlpha:
      put(p.alpha[i])

func addImageData(file: var string, p: Pixels, level: range[0 .. 9]) =
  ## Adds the IDAT chunks. Filters and packs a row at a time, so that no filtered copy
  ## of the picture is made.
  let rowBytes = p.width * (p.channels + ord(p.alpha.len > 0))
  var
    packer = initDeflater(dfZlib, level)
    packed = newString(PackedPiece)
    filled = 0
    above = newSeq[byte](rowBytes)
    filtered = newSeq[byte](rowBytes + 1)
  filtered[0] = UpFilter
  # The filter was chosen by measuring "none", "sub", "up" and, for each row the one of
  # all five with the smallest differences, on a made-up photograph, a chart, a scanned
  # page and a gradient. "up" was never more than 7 % larger than the smallest, at levels
  # 1 and 6; "none" was up to 11 times as large and "sub" up to 5 times. Choosing for
  # each row took 1.4 to 4.9 times as long as "up".
  for y in 0 ..< p.height:
    p.filterRow(y, above, filtered)
    var
      taken = 0
      state = fsNeedOutput
    while state == fsNeedOutput:
      let step = packer.feed(
        filtered.toOpenArray(taken, filtered.high),
        packed.toOpenArrayByte(filled, packed.high),
        final = y == p.height - 1,
      )
      taken += step.consumed
      filled += step.written
      state = step.state
      if state != fsNeedInput:
        file.addChunk("IDAT", packed.toOpenArray(0, filled - 1))
        filled = 0

func toPng*(p: Pixels, level: range[0 .. 9] = 6): string =
  ## The bytes of a PNG file with these pixels: grey or RGB, of 8 bits, with alpha when
  ## `alpha` is not empty. `level` is that of the packing, from 0, stored, to 9. `faults`
  ## and `missing` are not written. While it runs it takes the file, two rows of the
  ## picture and under 1 MB for the packing; a file under half the size of the rows is
  ## taken twice.
  ##
  ## Raises `PdfValueError` for a width or height below 1 or above 2147483647, another
  ## number of channels, pixels of another length than the picture needs, or an alpha
  ## with bytes of another length.
  if p.width > MaxSide or p.height > MaxSide:
    raise newException(
      PdfValueError,
      "PNG image is wider or higher than " & $MaxSide & ": " & $p.width & " x " &
        $p.height,
    )
  checkPixels(
    p.width, p.height, p.channels, p.pixels.len, p.alpha.len, what = "PNG image"
  )
  let colour = (if p.channels == 3: 2 else: 0) + (if p.alpha.len > 0: 4 else: 0)
  var header = ""
  header.addNumber(uint32(p.width))
  header.addNumber(uint32(p.height))
  # 8 bits, the colour type, then Deflate, the one set of filters and no interlacing.
  header.add "\x08" & char(colour) & "\0\0\0"
  # Room for the largest file at once: a string that grows holds its old bytes beside its
  # new ones. Pages of the room that are not written take no memory. Packing and the
  # frames of the chunks add less than a thousandth to the rows.
  let
    rows = (p.width * (p.channels + ord(p.alpha.len > 0)) + 1) * p.height
    room = rows + rows div 1024 + 1024
  result = newStringOfCap(room)
  result.add Signature
  result.addChunk("IHDR", header)
  result.addImageData(p, level)
  result.addChunk("IEND", "")
  # A picture that packs well would leave the caller most of the room for nothing.
  if result.len < room div 2:
    result = result.substr(0)
