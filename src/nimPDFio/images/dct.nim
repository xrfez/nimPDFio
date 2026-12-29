## JPEG pictures (PDF's DCTDecode) as PDF image samples, decoded by `nimJPEGio`:
## 8 bits, baseline, extended or progressive Huffman coding.

include ../buildmode

import std/options
import nimJPEGio
import ../[limits, objects]
import ./raw

const MaxPixelsPerByte = 512 ## A block of 64 pixels takes at least one bit of the data.

type DctInfo* = object ## What the headers of a JPEG stream say.
  width*, height*: int
  components*: int ## 1 grey, 3 colour, 4 CMYK or YCCK
  bitsPerComponent*: int ## 8
  adobeTransform*: Option[int]
    ## the transform byte of the last Adobe APP14 mark before the first scan (none:
    ## no mark). With a mark and four components a writer sets the image's /Decode to
    ## `[1 0 1 0 1 0 1 0]`: such a file stores 255 minus the ink.
  colorTransform*: int
    ## the /ColorTransform a writer gives a stream of three or four components: 1
    ## for YCbCr and YCCK, 0 for RGB and CMYK. 0 for grey, which needs no entry.

func unsupportedFeature(status: JpegStatus): string =
  ## Names the kind of a sound JPEG that the status refuses, empty for any other status.
  case status
  of jsArithmetic: "JPEG with arithmetic coding"
  of jsLossless: "lossless JPEG"
  of jsHierarchical: "hierarchical JPEG"
  of jsPrecision: "JPEG with samples of other than 8 bits"
  of jsDnl: "JPEG with its height in a DNL marker"
  of jsComponents: "JPEG with other than 1, 3 or 4 components"
  else: ""

func refusal(status: JpegStatus, reason: string): ref PdfError =
  ## A `PdfUnsupportedError` for a kind that is not supported, a `PdfError` for a fault.
  let feature = unsupportedFeature(status)
  if feature.len == 0:
    newException(PdfError, "JPEG: " & reason)
  else:
    (ref PdfUnsupportedError)(msg: "JPEG: " & reason, feature: feature)

proc scanHeaders(src: openArray[byte]): JpegInfo =
  ## Facts a decode uses, read through the first scan header. A cut or damaged
  ## stream after an accepted frame still returns them: the peek is sound there,
  ## and it does not check a table that follows the frame.
  let res = peekJpeg(src, JpegOptions(output: joStored, maxSamples: high(int)))
  # The decoder reads two components as stored, but nothing says which colours they are.
  if res.info.components == 2 or res.status == jsComponents:
    raise refusal(jsComponents, "only 1, 3 or 4 components are supported")
  if res.mcusTotal == 0:
    raise refusal(res.status, describe(res.status))
  result = res.info

func colourModel(info: JpegInfo, colorTransform: Option[int]): JpegColour =
  ## How the components are coded. An Adobe mark before the first scan wins over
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

proc jpegInfo*(src: openArray[byte]): DctInfo =
  ## Reads the headers of a JPEG stream up to its first scan, without decoding it,
  ## for a writer that stores the stream as it is. A stream cut or damaged after
  ## its frame header still gives the frame and any Adobe mark read on the way to
  ## the first scan. A table after the frame is not checked, so a mark after a
  ## table a decode would refuse is still reported.
  ##
  ## Raises `PdfError` when no frame was accepted: the bytes are not a JPEG stream,
  ## a marker or table before the frame is not valid, the data ends too soon, the
  ## frame header is not valid or it is larger than the decoder allows. For a kind that
  ## is not supported, such as one of two components or with arithmetic coding, the error
  ## is a `PdfUnsupportedError`.
  let info = scanHeaders(src)
  DctInfo(
    width: info.width,
    height: info.height,
    components: info.components,
    bitsPerComponent: info.precision,
    adobeTransform: (if info.adobe: some(info.adobeTransform) else: none(int)),
    colorTransform: (if colourModel(info, none(int)) in {jcYCbCr, jcYcck}: 1 else: 0),
  )

proc checkSize(info: JpegInfo, maxPixels: Natural) =
  ## Raises `PdfLimitError` when the picture has more than `maxPixels` pixels.
  if int64(info.width) * int64(info.height) > int64(maxPixels):
    raise limitError("maxPixels")

proc checkData(info: JpegInfo, dataLen: int) =
  ## Raises `PdfError` when `dataLen` bytes cannot hold a picture of this size.
  if int64(info.width) * int64(info.height) > int64(dataLen) * MaxPixelsPerByte:
    raise newException(
      PdfError,
      "JPEG: " & $info.width & " x " & $info.height & " pixels in " & $dataLen &
        " bytes of data",
    )

func rowsOfFirst(res: JpegResult): int =
  ## The rows down to the last row of MCUs that has a good one, in a picture whose good
  ## MCUs are the first in reading order.
  var hMax, vMax = 1
  for i in 0 ..< res.info.components:
    hMax = max(hMax, res.info.hSamp[i])
    vMax = max(vMax, res.info.vSamp[i])
  let perRow = (res.info.width + 8 * hMax - 1) div (8 * hMax)
  result = min(res.info.height, (res.mcus + perRow - 1) div perRow * 8 * vMax)

proc rowsOfDamaged(src: openArray[byte], info: JpegInfo): int =
  ## The rows of a damaged picture down to the last row of MCUs that has a decoded one, 0
  ## when none has. For a picture whose good MCUs can lie anywhere: only the alpha of
  ## `joRgba` tells the decoded ones from filled ones, 255 against 0. The guesses behind a
  ## bad code of a sequential scan, up to the next restart marker, have 255 too.
  ##
  ## This costs a second decode of `src`, without the full transform: at an eighth of the
  ## size a block is one pixel of 4 bytes, and an MCU is filled or not as at full size. A
  ## progressive stream takes its memory for coefficients again.
  let opts = JpegOptions(
    output: joRgba,
    scale: jscEighth,
    maxSamples: high(int), # the full decode took more
    maxSourceBlocks: high(int),
  )
  var pixels = newSeq[byte](outputSize(info, opts))
  discard decodeJpeg(src, pixels, opts)
  var last = pixels.high # the alpha of the last decoded pixel, below 0 without one
  while last >= 0 and pixels[last] != 255:
    dec last, 4
  let rowBytes = 4 * outputWidth(info, jscEighth)
  result = min(info.height, (last + rowBytes) div rowBytes * 8)

proc jpegDecode*(
    src: openArray[byte], colorTransform: Option[int], maxPixels: Natural
): RawImage =
  ## Decodes a JPEG stream into 8-bit samples of 1 (grey), 3 (RGB) or 4 (CMYK)
  ## components. A stream that is cut or damaged gives the picture as far as it
  ## goes, with zero samples where nothing was decoded; see `RawImage.status`.
  ## A file cut before anything was decoded is `dsCut` with no decoded rows.
  ##
  ## In a sequential picture what follows a bad code, up to the next restart marker or
  ## the end of the scan, is a guess: samples that look like any others, often in wrong
  ## colours or out of place. Without restart markers the rest of the scan is lost, and
  ## `decodedRows` ends with the last rows that have sound data: below it stand guesses
  ## or zero samples. With them decoding goes on at the next one, so in a `dsDamaged`
  ## picture guesses and zero samples can also lie above `decodedRows`, which then ends
  ## with the last rows that were decoded and can count rows of guesses.
  ## Finding those rows decodes a damaged stream a second time, at an eighth of the
  ## size, if it is progressive or has restart markers.
  ##
  ## A stream without Huffman tables, as webcams write it, is read with the standard
  ## ones, unless it is progressive.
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
  ## Raises `PdfLimitError` when the picture has more than `maxPixels` pixels (before
  ## its memory is taken). Raises `PdfError` when no scan was started, so nothing can
  ## be decoded, and when the header declares more than 512 pixels for each byte of
  ## `src`, also before memory is taken. Raises `PdfUnsupportedError` for a kind that is
  ## not supported, such as a picture of two components.
  let head = scanHeaders(src)
  checkSize(head, maxPixels)
  checkData(head, src.len)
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
    samples: newString(outputSize(head, opts)),
  )
  let res =
    decodeJpeg(src, result.samples.toOpenArrayByte(0, result.samples.high), opts)
  if res.written == 0:
    raise newException(PdfError, "JPEG: " & describe(res.status))
  result.status =
    case res.status
    of jsOk: dsWhole
    of jsTruncated: dsCut
    else: dsDamaged
  result.decodedRows =
    case result.status
    of dsWhole:
      head.height
    of dsCut:
      rowsOfFirst(res) # in a progressive picture too
    of dsDamaged:
      if res.info.progressive or res.info.restartInterval > 0:
        rowsOfDamaged(src, head)
      else:
        # Nothing is good again behind the damage, and the alpha would count the guesses.
        # The interval is that of the first scan: one set only for a later scan is not seen.
        rowsOfFirst(res)
