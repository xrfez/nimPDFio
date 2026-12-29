## Describes pictures as PDF image objects and names them by handles. A document
## writes the objects with `addJpeg`, `addPng` and `addImage`.

import std/[atomics, options]
import ../[limits, objects]
import ../images/[dct, png]

type ImageHandle* = object
  ## Stands for one picture of one document, from `addJpeg`, `addPng` or
  ## `addImage`. A plain value to copy, compare and hand to other threads. The
  ## default value stands for no picture.
  id: uint64

var lastId: Atomic[uint64]

proc nextImageHandle*(): ImageHandle =
  ## Makes a handle unlike any other in this process, so that a document knows its
  ## own from those of another document. Nothing of it is written to a file.
  ImageHandle(id: lastId.fetchAdd(1, moRelaxed) + 1)

proc imageDict(
    width, height: int, colorSpace: sink PdfObject, bitsPerComponent: int
): PdfDict =
  result = PdfDict()
  result["Type"] = toPdf(PdfName("XObject"))
  result["Subtype"] = toPdf(PdfName("Image"))
  result["Width"] = toPdf(width)
  result["Height"] = toPdf(height)
  result["ColorSpace"] = colorSpace
  result["BitsPerComponent"] = toPdf(bitsPerComponent)

func deviceSpace(components: int): PdfObject =
  ## The colour space of 1 component (grey), 3 (RGB) or 4 (CMYK).
  let name =
    case components
    of 1: "DeviceGray"
    of 3: "DeviceRGB"
    else: "DeviceCMYK"
  result = toPdf(PdfName(name))

proc imageDict*(width, height, components: int): PdfDict =
  ## Describes an image with 8 bits a component: 1 is grey, 3 RGB and 4 CMYK.
  imageDict(width, height, deviceSpace(components), 8)

proc readJpegInfo(bytes: string): DctInfo =
  try:
    result = jpegInfo(bytes.toOpenArrayByte(0, bytes.high))
  except PdfUnsupportedError as e:
    let error =
      newException(PdfUnsupportedError, "PDF image from JPEG bytes: " & e.msg, e)
    error.feature = e.feature
    raise error
  except PdfError as e:
    raise newException(PdfValueError, "PDF image from JPEG bytes: " & e.msg, e)

proc jpegImage*(bytes: sink string): PdfObject =
  ## Wraps the bytes of a JPEG file, unchanged, as an image. Raises `PdfValueError`
  ## when they have no sound frame header, and `PdfUnsupportedError` for a kind of JPEG
  ## that is not supported.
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

proc pngImage*(png: sink PngFile, palette: PdfRef): PdfObject =
  ## Wraps the packed rows of a PNG file, unchanged, as an image. The file must be
  ## plain (`isPlain`). `palette` is the object that holds its palette, if its pixels
  ## are palette entries.
  let
    info = png.info
    components = if info.color == pcRgb: 3 else: 1
  var space = deviceSpace(components)
  if info.color == pcPalette:
    let last = png.palette.len div 3 - 1
    space =
      toPdf(@[toPdf(PdfName("Indexed")), deviceSpace(3), toPdf(last), toPdf(palette)])
  var parms = PdfDict()
  parms["Predictor"] = toPdf(15) # Each row names its own PNG filter.
  parms["Colors"] = toPdf(components)
  parms["BitsPerComponent"] = toPdf(info.bitDepth)
  parms["Columns"] = toPdf(info.width)
  var dict = imageDict(info.width, info.height, space, info.bitDepth)
  dict["Filter"] = toPdf(PdfName("FlateDecode"))
  dict["DecodeParms"] = toPdf(parms)
  result = toPdf(dict, move(png.packed))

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
