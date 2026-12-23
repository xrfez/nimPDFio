## JPEG pictures (PDF's DCTDecode) as PDF image samples, decoded by `nimPDFio/jpeg`:
## 8 bits, baseline, extended or progressive Huffman coding.

import std/options
import ../[jpeg, objects]
import ./raw

type DctInfo* = object ## What the headers of a JPEG stream say.
  width*, height*: int
  components*: int ## 1 grey, 3 colour, 4 CMYK or YCCK
  bitsPerComponent*: int ## 8
  adobeTransform*: Option[int]
    ## the Adobe APP14 transform byte when that mark stands before the first
    ## scan (none: no mark). A writer sets /ColorTransform from it: 0 when the
    ## byte is 0, 1 when the byte is anything else, and leaves the entry out
    ## when there is no mark.

proc headers(src: openArray[byte]): jpeg.JpegResult =
  ## The frame header's facts, whatever the picture's size.
  result = peekJpeg(src, JpegOptions(maxSamples: high(int)))
  if result.status != jsOk:
    raise newException(PdfError, "JPEG: " & describe(result.status))

func adobeBeforeScan(src: openArray[byte]): Option[int] =
  ## Transform byte of the last Adobe APP14 segment before the first scan.
  ## `peekJpeg` stops at the frame header, so a mark after it is read here.
  ## A length that does not fit ends the walk: a damaged header raises nothing.
  if src.len >= 2 and src[0] == 0xFF and src[1] == 0xD8:
    var p = 2
    var walking = true
    while walking and p < src.len:
      if src[p] != 0xFF:
        walking = false
      else:
        while p < src.len and src[p] == 0xFF:
          inc p
        if p >= src.len:
          walking = false
        else:
          let m = int(src[p])
          inc p
          if m == 0 or m == 0xD8 or m == 0xD9:
            walking = false
          elif m == 0x01 or (m >= 0xD0 and m <= 0xD7):
            discard
          elif p + 1 >= src.len:
            walking = false
          else:
            let len = (int(src[p]) shl 8) or int(src[p + 1])
            if len < 2 or int64(p) + int64(len) > int64(src.len):
              walking = false
            elif m == 0xDA:
              walking = false
            else:
              let a = p + 2
              let b = p + len
              if m == 0xEE and b - a >= 12 and src[a] == byte('A') and
                  src[a + 1] == byte('d') and src[a + 2] == byte('o') and
                  src[a + 3] == byte('b') and src[a + 4] == byte('e'):
                result = some(int(src[a + 11]))
              p = b

proc jpegInfo*(src: openArray[byte]): DctInfo =
  ## Reads the headers of a JPEG stream without decoding it, for a writer that
  ## stores the stream as it is. Markers are walked up to the first scan, so an
  ## Adobe mark after the frame header is seen; a cut or a damaged length there
  ## ends that walk and the headers still pass.
  ##
  ## Raises `PdfError` when the headers cannot be read or name a kind of JPEG
  ## that is not supported.
  let info = headers(src).info
  DctInfo(
    width: info.width,
    height: info.height,
    components: info.components,
    bitsPerComponent: info.precision,
    adobeTransform: adobeBeforeScan(src),
  )

func colourModel(
    info: jpeg.JpegInfo, adobe: Option[int], colorTransform: Option[int]
): JpegColour =
  ## How the components are coded. An Adobe mark before the first scan wins over
  ## /ColorTransform; with neither, the stream's own rule decides.
  let transformed =
    if adobe.isSome:
      some(adobe.get != 0)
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
  ## A file cut before anything was decoded is `rsCut` with no decoded rows.
  ##
  ## `colorTransform` is the /ColorTransform of the PDF stream's parameters: 1 says
  ## that three components are YCbCr and four are YCCK, 0 that they are RGB or
  ## CMYK. An Adobe mark anywhere before the first scan wins over it, whether the
  ## mark stands before the frame header or after it. With neither (or another
  ## value), three components are YCbCr, unless the stream has no JFIF segment
  ## and names its components R, G and B; four are CMYK.
  ##
  ## YCCK comes out as CMYK. A file that already stores CMYK is not converted.
  ## Nothing is inverted, though a four-component file with an Adobe mark stores
  ## 255 minus the ink. The caller applies the image's /Decode array to these
  ## samples, and must not invert them because of an Adobe mark. The /Decode
  ## array for a writer is for four-component files with an Adobe mark only:
  ## `[1 0 1 0 1 0 1 0]`. A four-component file without that mark is not inverted.
  ##
  ## Raises `PdfError` when the picture has more than `maxPixels` pixels (before
  ## its memory is taken) or when no scan was started, so nothing can be decoded.
  let head = headers(src).info
  checkSize(head, maxPixels)
  let adobe = adobeBeforeScan(src)
  let output =
    case head.components
    of 1: joStored
    of 3: joRgb
    else: joCmyk
  let opts = JpegOptions(
    output: output,
    colour: colourModel(head, adobe, colorTransform),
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
