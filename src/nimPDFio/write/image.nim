## Describes pictures as PDF image objects and names them by handles. A document
## writes the objects with `addJpeg` and `addImage`.

import std/[atomics, options]
import ../objects
import ../images/dct

type ImageHandle* = object
  ## Stands for one picture of one document, from `addJpeg` or `addImage`. A
  ## plain value to copy, compare and hand to other threads. The default value
  ## stands for no picture.
  id: uint64

var lastId: Atomic[uint64]

proc nextImageHandle*(): ImageHandle =
  ## Makes a handle unlike any other in this process, so that a document knows its
  ## own from those of another document. Nothing of it is written to a file.
  ImageHandle(id: lastId.fetchAdd(1, moRelaxed) + 1)

proc imageDict*(width, height, components: int): PdfDict =
  ## Describes an image with 8 bits a component: 1 is grey, 3 RGB and 4 CMYK.
  let colorSpace =
    case components
    of 1: "DeviceGray"
    of 3: "DeviceRGB"
    else: "DeviceCMYK"
  result = PdfDict()
  result["Type"] = toPdf(PdfName("XObject"))
  result["Subtype"] = toPdf(PdfName("Image"))
  result["Width"] = toPdf(width)
  result["Height"] = toPdf(height)
  result["ColorSpace"] = toPdf(PdfName(colorSpace))
  result["BitsPerComponent"] = toPdf(8)

proc readJpegInfo(bytes: string): DctInfo =
  try:
    result = jpegInfo(bytes.toOpenArrayByte(0, bytes.high))
  except PdfError as e:
    raise newException(PdfValueError, "PDF image from JPEG bytes: " & e.msg, e)

proc jpegImage*(bytes: sink string): PdfObject =
  ## Wraps the bytes of a JPEG file, unchanged, as an image. Raises `PdfValueError`
  ## when they have no frame header or are of an unsupported kind of JPEG.
  let info = readJpegInfo(bytes)
  var dict = imageDict(info.width, info.height, info.components)
  if info.components == 4 and info.adobeTransform.isSome:
    # Adobe's programs store 255 minus the ink.
    var inverted: seq[PdfObject]
    for _ in 1 .. info.components:
      inverted.add [toPdf(1), toPdf(0)]
    dict["Decode"] = toPdf(inverted)
  dict["Filter"] = toPdf(PdfName("DCTDecode"))
  if info.components > 1:
    var parms: PdfDict
    parms["ColorTransform"] = toPdf(info.colorTransform)
    dict["DecodeParms"] = toPdf(parms)
  result = toPdf(dict, bytes)

func holds(bytes, width, height, channels: int): bool =
  # Divides, since the product of the three can be too large for an int.
  let pixels = bytes div channels
  bytes mod channels == 0 and pixels mod width == 0 and pixels div width == height

proc checkPixels*(width, height, channels, pixelBytes, alphaBytes: int) =
  ## Raises `PdfValueError` unless the bytes of pixels and of alpha are as many as
  ## a picture of this size has. No alpha bytes at all stand for no alpha.
  let size = $width & " x " & $height
  if width < 1 or height < 1:
    raise newException(PdfValueError, "PDF image has no pixels: " & size)
  if channels notin [1, 3]:
    raise newException(
      PdfValueError, "PDF image channels neither 1 (grey) nor 3 (RGB): " & $channels
    )
  if not pixelBytes.holds(width, height, channels):
    raise newException(
      PdfValueError,
      "PDF image needs " & size & " x " & $channels & " bytes of pixels, got " &
        $pixelBytes,
    )
  if alphaBytes != 0 and not alphaBytes.holds(width, height, 1):
    raise newException(
      PdfValueError, "PDF image needs " & size & " bytes of alpha, got " & $alphaBytes
    )
