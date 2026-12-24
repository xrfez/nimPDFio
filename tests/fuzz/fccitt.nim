## Checks the fax decoder on arbitrary bytes: only the errors it documents, a picture that
## fits its own numbers, and the same rows whichever way they are asked for.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, strutils]
import nimPDFio/[limits, objects]
import nimPDFio/images/[ccitt, raw]

const
  PixelCap = 1 shl 16
  HeadBytes = 4 ## Bytes that choose the parameters.

type Fax* = object
  name*: string
  params*: CcittParams
  data*: string

func fax(
    name: string, k: int, endOfLine, encodedByteAlign, endOfBlock: bool, hex: string
): Fax =
  result = Fax(
    name: name,
    params: CcittParams(
      k: k,
      endOfLine: endOfLine,
      encodedByteAlign: encodedByteAlign,
      endOfBlock: endOfBlock,
      columns: 24,
    ),
    data: parseHexStr(hex),
  )

const Faxes* = [
  ## One picture of 24 columns and 10 rows in every kind of coding, encoded by libtiff 4.5.0
  ## (all but one, see below)
  ## (TIFFWriteEncodedStrip, then TIFFReadRawStrip). It uses each code of a mode. libtiff
  ## writes no pattern at the end of Group 3 data.
  fax("Group 4", -1, false, false, true, "3316d430a247e0810cbfc793502f9501b8008008"),
  # Not from libtiff: the encoder of tests/timageccitt.nim, with an end-of-line code before
  # rows 1, 4 and 7 (counted from 0) and the pattern at the end.
  fax(
    "Group 4, codes before some rows", -1, false, false, true,
    "3316002d430a247e0020810cbfc780093502f9501b80080080",
  ),
  fax(
    "Group 3, rows alone", 0, false, false, false,
    "00198b3001a1500051a00074e60028d0002ffe80014680013502e0026a05c00540",
  ),
  fax(
    "Group 3, mixed", 1, false, false, false,
    "001cc598009a800d1a0004247e00346800117f800d1a00044d40b800cd40b8008a80dc",
  ),
  fax(
    "Group 3, rows alone, fill", 0, true, true, false,
    "000198b30001a1500001468001d39800014680017ff400014680013502e0013502e00150",
  ),
  fax(
    "Group 3, mixed, fill", 1, true, true, false,
    "0001cc598001350001a3400001091f8001a340000117f80001a340000113502e00019a8170011501b8",
  ),
  fax(
    "no end-of-line codes", 0, false, true, false,
    "98b3a1504680d39846807ff40046803502e03502e050",
  ),
]

proc decoded(
    src: openArray[byte], params: CcittParams, maxPixels: Natural
): RawImage {.raises: [PdfLimitError].} =
  try:
    result = ccittDecode(src, params, maxPixels)
  except PdfLimitError as e:
    raise e
  except PdfError as e:
    doAssert false, e.msg

proc checkShape(image: RawImage, params: CcittParams) {.raises: [].} =
  ## The numbers of a picture agree with each other and with the parameters.
  let rowBytes = (image.width + 7) div 8
  doAssert image.width == params.columns
  doAssert image.components == 1 and image.bitsPerComponent == 1
  doAssert image.samples.len == image.height * rowBytes
  doAssert image.decodedRows in 0 .. image.height
  if image.status == dsWhole:
    doAssert image.height > 0 and image.decodedRows == image.height
  else:
    doAssert image.height >= params.rows
  if not params.endOfBlock and params.rows > 0:
    doAssert image.height <= params.rows
  let white = if params.blackIs1: '\x00' else: '\xff'
  if image.status == dsCut:
    for i in image.decodedRows * rowBytes ..< image.samples.len:
      doAssert image.samples[i] == white, "a row that was not read is not white"

proc checkRoom(
    src: openArray[byte], params: CcittParams, image: RawImage
) {.raises: [].} =
  ## The picture needs exactly the pixels it has, or those of the rows that were claimed.
  let needed = params.columns * max(1, max(params.rows, image.height))
  try:
    doAssert decoded(src, params, needed) == image
  except PdfLimitError:
    doAssert false, "refused with exactly the room it needs"
  try:
    discard decoded(src, params, needed - 1)
    doAssert false, "passed its cap"
  except PdfLimitError:
    discard

proc checkSameRows(
    src: openArray[byte], params: CcittParams, image: RawImage
) {.raises: [PdfLimitError].} =
  ## Swapping the colours swaps every bit, and asking for fewer rows gives the first ones.
  var swapped = params
  swapped.blackIs1 = not params.blackIs1
  let other = decoded(src, swapped, PixelCap)
  doAssert other.samples.len == image.samples.len and other.status == image.status
  for i in 0 ..< other.samples.len:
    doAssert ord(other.samples[i]) == (ord(image.samples[i]) xor 0xff)
  if image.decodedRows > 0:
    var fewer = params
    fewer.rows = (image.decodedRows + 1) div 2
    fewer.endOfBlock = false
    let first = decoded(src, fewer, PixelCap)
    doAssert first.height == fewer.rows
    doAssert first.samples == image.samples[
      0 ..< fewer.rows * ((image.width + 7) div 8)
    ]

func fuzzedParams(head: openArray[byte]): CcittParams =
  ## Mostly small pictures, some of common widths and some of enormous size.
  let flags = int(head[0])
  let columns = int(head[2])
  let rows = int(head[3])
  result = CcittParams(
    k: flags mod 3 - 1,
    endOfLine: (flags and 8) != 0,
    encodedByteAlign: (flags and 16) != 0,
    endOfBlock: (flags and 32) != 0,
    blackIs1: (flags and 64) != 0,
    columns: columns + 1,
    rows: rows mod 32,
    damagedRowsBeforeError: rows,
  )
  if head[1] > 250:
    result.rows = high(int) shr (rows mod 63)
  elif head[1] > 240:
    result.columns = high(int) shr (columns mod 63)
  elif head[1] > 160:
    result.columns = 1728 + 8 * columns

proc ccittSeeds*(): seq[string] =
  ## Each of `Faxes` after the bytes that choose its parameters.
  result = @[]
  for fax in Faxes:
    var flags = 0
    while fuzzedParams([byte(flags), 0, 23, 0]) != fax.params:
      inc flags
    result.add char(flags) & "\0\x17\0" & fax.data

proc checkCcitt*(data: openArray[byte]) {.raises: [].} =
  ## Decodes the bytes after the first four with the parameters that those choose.
  if data.len >= HeadBytes:
    let params = fuzzedParams(data.toOpenArray(0, HeadBytes - 1))
    template src(): untyped =
      data.toOpenArray(HeadBytes, data.high)

    try:
      let image = decoded(src, params, PixelCap)
      checkShape(image, params)
      checkRoom(src, params, image)
      checkSameRows(src, params, image)
    except PdfLimitError:
      discard

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in ccittSeeds():
      writeFile(corpus / ("ccitt-" & $i), seed)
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
        checkCcitt(data.toOpenArray(0, int(len) - 1))
      result = 0
