## Checks the JBIG2 decoder on arbitrary bytes, as globals and as a page: only the errors it
## documents, and a picture that fits its own numbers and the room that it needs.
##
## Build and run it with `nim fuzz fjbig2`.

import std/[assertions, strutils]
import nimPDFio/[limits, objects]
import nimPDFio/images/[jbig2, raw]

const
  PixelCap = 1 shl 16
  FileHeader = "\x97JB2\r\n\x1a\n\3" ## In order, with an unknown number of pages.
  # Each segment by its fields: number, type, references, page, length and data.
  Page = "00000000 30 00 01 00000013 00000010 00000008 0000000000000000 00 0000"
  TallPage = "00000000 30 00 01 00000013 00000010 ffffffff 0000000000000000 04 0000"
  WidePage =
    "00000001 70 00 00000001 00000013 00000009 00000003 0000000000000000 04 0000"
  StripeEnd = "00000002 32 00 01 00000004 00000007"
  Ends = "00000003 31 00 01 00000000 00000004 33 00 00 00000000"
  LongCount = "00000101 3e e0000005 00 00010002000300040005 01 00000001 61"
  Mmr = "00000005 26 00 01 00000016 00000010 00000008 0000000000000000 00 01 00000000"
  # The size and the place of a region, then its operator, flags, moved pixels and data.
  Region =
    "00000005 26 00 01 00000027 00000010 00000008 0000000000000000 00" &
    "00 03fffdff02fefefe d249e75759f7c52dd8ec7fffac"
  MovedRegion =
    "00000005 27 00 01 00000021 00000010 00000008 fffffffd00000002 02" &
    "0e f700 d249e75759f7c52dd8ec7fffac"
  EndlessRegion =
    "00000005 26 00 01 ffffffff 00000010 00000008 0000000000000000 04" &
    "0c 02ff d249e75759f7c52dd8ec7fffac 00000006"
  # The flags of a symbol dictionary, its moved pixels, the counts of symbols and the data.
  KeptDictionary = # 4 symbols and their contexts
    "00000001 00 00 01 0000001e 0600 03ff 00000004 00000004" &
    "554b5c3e0e2c86dff5c47b6f5b1bd583ffac"
  GoingDictionary = # 2 symbols and 2 of the one before, with its contexts
    "00000002 00 20 01 01 00000019 0500 03ff 00000004 00000002" &
    "66b9c9bfebff711586593fffac"
  MovedDictionary = # 2 symbols and a count that is mended
    "00000003 00 00 01 0000001f 0000 fafefdff02fefefe 00000009 00000002" &
    "66b3d14cb2bbff80c11f39ffac"
  Letters = # 3 symbols
    "00000001 00 00 01 0000001e 0000 03fffdff02fefefe 00000003 00000003" &
    "556a573092c3652c93cfffac"
  # A region, its flags, the count of its symbols and the data.
  Text =
    "00000004 06 20 01 01 0000001f 00000010 00000008 0000000000000000 00" &
    "0010 00000003 5f310b4740bfffac"
  OddText = # The last corner, transposed, with a gap and a number that no symbol has
    "00000005 07 20 01 01 00000021 0000000c 00000009 fffffffe00000001 02" &
    "7768 00000004 688fdfa036ac33f7ffac"
  GreedyText = # 4 billion symbols claimed
    "00000006 06 20 01 01 0000001f 00000010 00000008 0000000000000000 04" &
    "0010 ee6b2800 5f310b4740bfffac"

func seed(globalsHex, pageHex: string): string =
  ## The length of the globals, the globals and the page.
  let globals = parseHexStr(globalsHex.replace(" ", ""))
  result = char(globals.len) & globals & parseHexStr(pageHex.replace(" ", ""))

proc jbig2Seeds*(): seq[string] =
  ## Pictures with every kind of segment that is read, whole and cut, two globals and two
  ## pages that lack something, and one picture that is refused.
  result = @[
    seed("", Page),
    seed("", Page & Page & Ends),
    seed("", TallPage & StripeEnd & Ends),
    seed("", WidePage & LongCount),
    seed(TallPage & LongCount, TallPage & StripeEnd),
    seed(LongCount, FileHeader.toHex & Page),
    seed("", Page & Mmr),
    seed("", Page & Region),
    seed("", Page & Region & MovedRegion & Ends),
    seed("", TallPage & EndlessRegion & MovedRegion),
    seed("", TallPage & EndlessRegion & StripeEnd & Ends),
    seed("", Page & Region[0 ..< ^12]),
    seed(KeptDictionary, Page & GoingDictionary & Region),
    seed(KeptDictionary & GoingDictionary & MovedDictionary, Page & Ends),
    seed(Letters, Page & Text & OddText & Ends),
    seed("", TallPage & Letters & OddText & Text),
    seed(Letters, Page & Region & GreedyText),
    seed(Letters, Page & Text[0 ..< ^6]),
    seed("", Page & Text & Letters),
    seed(GoingDictionary & Region, Page & MovedDictionary & KeptDictionary[0 ..< ^4]),
  ]

proc decoded(
    globals, src: openArray[byte], maxPixels: Natural
): Jbig2Picture {.raises: [PdfError].} =
  jbig2Decode(src, maxPixels, readGlobals(globals, maxPixels))

proc checkShape(picture: Jbig2Picture) {.raises: [].} =
  ## The numbers of a picture agree.
  let image = picture.image
  doAssert image.width > 0 and image.height > 0
  doAssert image.width <= PixelCap div image.height
  doAssert image.components == 1 and image.bitsPerComponent == 1
  doAssert image.samples.len == image.height * ((image.width + 7) div 8)
  doAssert image.decodedRows in 0 .. image.height
  if image.status == dsWhole:
    doAssert image.decodedRows == image.height
    doAssert picture.faults * {jfRegionCut, jfRegionLeftOut, jfInstanceLeftOut} == {}

proc checkRoom(globals, src: openArray[byte], picture: Jbig2Picture) {.raises: [].} =
  ## The picture needs the pixels that it has. Regions that reach beyond the page can need
  ## more.
  let needed = picture.image.width * picture.image.height
  try:
    doAssert decoded(globals, src, needed) == picture
  except PdfLimitError:
    discard
  except PdfError as e:
    doAssert false, e.msg
  try:
    discard decoded(globals, src, needed - 1)
    doAssert false, "passed its cap"
  except PdfLimitError:
    discard
  except PdfError as e:
    doAssert false, e.msg

proc checkFileHeader(
    globals, src: openArray[byte], picture: Jbig2Picture
) {.raises: [].} =
  ## The header of a file before the segments changes nothing but the faults.
  var file = @(FileHeader.toOpenArrayByte(0, FileHeader.high))
  file.add src
  try:
    let other = decoded(globals, file, PixelCap)
    doAssert other.image == picture.image
    doAssert other.faults == picture.faults + {jfHeaderPassed}
  except PdfError as e:
    doAssert false, e.msg

proc checkJbig2*(data: openArray[byte]) {.raises: [].} =
  ## The first byte is the length of the globals, which stand before the page.
  if data.len > 0:
    let globalsEnd = min(int(data[0]), data.high)
    template globals(): untyped =
      data.toOpenArray(1, globalsEnd)

    template src(): untyped =
      data.toOpenArray(globalsEnd + 1, data.high)

    try:
      let picture = decoded(globals, src, PixelCap)
      checkShape(picture)
      checkRoom(globals, src, picture)
      if src.len < 8 or src[0] != byte(FileHeader[0]):
        checkFileHeader(globals, src, picture)
    except PdfError:
      discard

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in jbig2Seeds():
      writeFile(corpus / ("jbig2-" & $i), seed)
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
        checkJbig2(data.toOpenArray(0, int(len) - 1))
      result = 0
