## JPEG pictures (PDF's DCTDecode) as PDF image samples, decoded by `nimPDFio/jpeg`:
## 8 bits, baseline, extended or progressive Huffman coding.

import std/options
import ../[jpeg, objects]
import ./raw

type JpegInfo* = object ## What the headers of a JPEG stream say.
  width*, height*: int
  components*: int ## 1 grey, 3 colour, 4 CMYK or YCCK
  bitsPerComponent*: int ## 8
  adobe*: bool
    ## an Adobe APP14 segment is there. A four-component file with one usually
    ## stores 255 minus the ink (see `jpegDecode`).

proc headers(src: openArray[byte]): jpeg.JpegResult =
  ## The frame header's facts, whatever the picture's size.
  result = peekJpeg(src, JpegOptions(maxSamples: high(int)))
  if result.status != jsOk:
    raise newException(PdfError, "JPEG: " & describe(result.status))

proc jpegInfo*(src: openArray[byte]): JpegInfo =
  ## Reads the headers of a JPEG stream without decoding it, for a writer that
  ## stores the stream as it is. What follows the frame header is not looked at,
  ## so a stream that is cut or damaged there passes.
  ##
  ## Raises `PdfError` when the headers cannot be read or name a kind of JPEG
  ## that is not supported.
  let info = headers(src).info
  JpegInfo(
    width: info.width,
    height: info.height,
    components: info.components,
    bitsPerComponent: info.precision,
    adobe: info.adobe,
  )

func colourModel(info: jpeg.JpegInfo, colorTransform: Option[int]): JpegColour =
  ## How the components are coded. An Adobe segment in the stream wins over
  ## /ColorTransform; with neither, the stream's own rule decides.
  let transformed =
    if info.adobe:
      some(info.adobeTransform != 0)
    elif colorTransform == some(0):
      some(false)
    elif colorTransform == some(1):
      some(true)
    else:
      none(bool)
  if info.components == 1:
    jcGrey
  elif transformed.isNone:
    info.colour
  elif info.components == 3:
    if transformed.get: jcYCbCr else: jcRgb
  else:
    if transformed.get: jcYcck else: jcCmyk

proc checkSize(info: jpeg.JpegInfo, maxPixels: Natural) =
  if int64(info.width) * int64(info.height) > int64(maxPixels):
    raise newException(
      PdfError,
      "JPEG: a picture of " & $info.width & " x " & $info.height &
        " pixels is over the limit of " & $maxPixels,
    )

func decodedRows(res: jpeg.JpegResult): int =
  ## The rows down to the last row of MCUs that has a decoded one. The good MCUs
  ## are the first ones in reading order.
  var hMax, vMax = 1
  for i in 0 ..< res.info.components:
    hMax = max(hMax, res.info.hSamp[i])
    vMax = max(vMax, res.info.vSamp[i])
  let perRow = (res.info.width + 8 * hMax - 1) div (8 * hMax)
  min(res.info.height, (res.mcus + perRow - 1) div perRow * 8 * vMax)

proc jpegDecode*(
    src: openArray[byte], colorTransform: Option[int], maxPixels: Natural
): RawImage =
  ## Decodes a JPEG stream into 8-bit samples of 1 (grey), 3 (RGB) or 4 (CMYK)
  ## components. A stream that is cut or damaged gives the picture as far as it
  ## goes, with zero samples where nothing was decoded; see `RawImage.status`.
  ##
  ## `colorTransform` is the /ColorTransform of the PDF stream's parameters: 1 says
  ## that three components are YCbCr and four are YCCK, 0 that they are RGB or
  ## CMYK. An Adobe segment in the JPEG data overrides it. With neither (or
  ## another value), three components are YCbCr, unless the stream has no JFIF
  ## segment and names its components R, G and B; four are CMYK.
  ##
  ## Four components come out as stored; nothing is inverted, though Adobe's
  ## programs store 255 minus the ink. In a PDF the image's /Decode array says
  ## so: the caller has to apply /Decode to these samples, and must not invert
  ## them because of an Adobe segment. A writer that puts such a file into a PDF
  ## has to give it the /Decode array `[1 0 1 0 1 0 1 0]`.
  ##
  ## Raises `PdfError` when the picture has more than `maxPixels` pixels (before
  ## its memory is taken) or when nothing of it can be decoded.
  let head = headers(src).info
  checkSize(head, maxPixels)
  let output =
    case head.components
    of 1: joStored
    of 3: joRgb
    else: joCmyk
  let opts = JpegOptions(
    output: output,
    colour: colourModel(head, colorTransform),
    maxSamples: high(int), # `checkSize` is the limit
  )
  result = RawImage(
    width: head.width,
    height: head.height,
    components: head.components,
    bitsPerComponent: head.precision,
    samples: newString(outputSize(head, output)),
  )
  let res =
    decodeJpeg(src, result.samples.toOpenArrayByte(0, result.samples.high), opts)
  if res.written == 0:
    raise newException(PdfError, "JPEG: " & describe(res.status))
  result.status =
    case res.status
    of jsOk: rsWhole
    of jsTruncated: rsCut
    else: rsDamaged
  result.decodedRows = decodedRows(res)
