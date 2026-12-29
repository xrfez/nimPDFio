## Without the module this file does not compile. Each check in it was also taken out alone and
## a block here failed: the limit at the page information and for a height told later; the
## division that keeps a product from overflowing; one row for a height not known; page
## information that is too short; a width or height of 0; the signature, the order and the page
## count of a file header; the first page information that stands; the flags of that header,
## which a cut may leave out; the end of a stripe that is short, of another page or of none;
## the end of another page; a count of 5 or 6; a header, data and a number past the end of the
## input; the length FFFFFFFF, and that a generic region may have it; what globals pass over; a
## region before the page; the end of the file; the end of the page before a cut; padding that
## is not zero or too long; no page; no height; the status of the globals; stripes below the
## page; the sizes of page numbers and references with both their borders; the long count, its
## bits and its mask; the bit of the colour; and each fault that is told.
##
## The segments of JBIG2 pictures (`nimPDFio/images/jbig2`) in the page and in the globals,
## and the page that is made from them. All data is put together here. What a generic region
## draws is in timagejbig2generic.nim, what a text region draws in timagejbig2text.nim.

import std/[assertions, random, strutils]
import nimPDFio/[limits, objects]
import nimPDFio/images/[jbig2, raw]
import ./fuzz/fjbig2

const
  NoLimit = 1 shl 24
  Unknown = 0xFFFF_FFFF'i64
  Info = 48
  PageEnd = 49
  StripeEnd = 50
  FileEnd = 51
  Extension = 62
  Reserved = 63
  Kinds = {
    16: "pattern dictionary",
    20: "halftone region",
    22: "halftone region",
    23: "halftone region",
    40: "generic refinement region",
    42: "generic refinement region",
    43: "generic refinement region",
    53: "code table",
  }
  Dictionaries = [16, 53]

func bytes(value: int64, count: int): string =
  ## The highest first.
  result = ""
  for i in countdown(count - 1, 0):
    result.add char((value shr (8 * i)) and 0xFF)

func segment(
    kind: int,
    data = "",
    number = 0'i64,
    page = 1'i64,
    references = 0,
    isLong = false,
    isWide = false,
    len = -1'i64,
): string =
  ## `isLong` writes the count of references in its long form, `isWide` the page number in
  ## four bytes. The references are all bits, which no other field here looks like.
  result = bytes(number, 4) & char(kind or (if isWide: 0x40 else: 0))
  if isLong:
    result.add bytes(0xE000_0000 or references, 4)
    result.add repeat('\xff', (references + 1 + 7) div 8)
  else:
    result.add char(references shl 5 or 0x1F)
  let size =
    if number <= 256:
      1
    elif number <= 65_536:
      2
    else:
      4
  result.add repeat('\xff', references * size)
  result.add bytes(page, if isWide: 4 else: 1)
  result.add bytes(if len < 0: data.len.int64 else: len, 4)
  result.add data

func info(width, height: int64, flags = 0): string =
  ## The data of page information, without resolution and stripes.
  bytes(width, 4) & bytes(height, 4) & bytes(0, 8) & char(flags) & bytes(0, 2)

func stripeEnd(lastRow: int64, page = 1'i64): string =
  segment(StripeEnd, bytes(lastRow, 4), page = page)

func fileHeader(flags: int, pages = ""): string =
  "\x97JB2\r\n\x1a\n" & char(flags) & pages

const MmrRegion = repeat('\0', 17) & "\1data"

let small = segment(Info, info(16, 8))
let tall = segment(Info, info(16, Unknown)) # its height is not known

proc globals(data: string, room = NoLimit): Jbig2Globals =
  readGlobals(data.toOpenArrayByte(0, data.high), room)

proc decode(data: string, room = NoLimit, globals = Jbig2Globals()): Jbig2Picture =
  jbig2Decode(data.toOpenArrayByte(0, data.high), room, globals)

proc check(
    picture: Jbig2Picture,
    faults: set[Jbig2Fault] = {},
    status = dsWhole,
    height = 8,
    decoded = height,
) =
  ## A white page, 16 pixels wide.
  let image = picture.image
  doAssert image.width == 16 and image.height == height, "height is " & $image.height
  doAssert image.components == 1 and image.bitsPerComponent == 1
  doAssert image.samples == repeat('\xff', 2 * height), "samples differ"
  doAssert image.status == status, $image.status
  doAssert image.decodedRows == decoded, "decodedRows is " & $image.decodedRows
  doAssert picture.faults == faults, $picture.faults

template errorOf(body: untyped): ref PdfError =
  ## The error that `body` raises.
  block:
    var error: ref PdfError = nil
    try:
      discard body
    except PdfError as e:
      error = e
    doAssert error != nil, "nothing was raised"
    error

template refuses(what: string, body: untyped) =
  ## A plain `PdfError` with `what` in its message.
  let error = errorOf(body)
  doAssert not (error of PdfLimitError or error of PdfUnsupportedError), error.msg
  doAssert what in error.msg, error.msg

template lacks(what: string, body: untyped) =
  let error = errorOf(body)
  doAssert error of PdfUnsupportedError, error.msg
  doAssert (ref PdfUnsupportedError)(error).feature == "JBIG2Decode: " & what, error.msg

template passesLimit(body: untyped) =
  let error = errorOf(body)
  doAssert error of PdfLimitError, error.msg
  doAssert (ref PdfLimitError)(error).limit == "maxPixels"

block pageAlone:
  # The three zeros after it are padding.
  let data = "000000003000010000001300000010000000080000000000000000000000000000"
  data.parseHexStr.decode.check()
  (small & "\0").decode.check()
  (small & "\0\0\1").decode.check(status = dsCut, decoded = 0)
  (small & "\0\0\0\0").decode.check(status = dsCut, decoded = 0)

block pageColour:
  # A 1 is black there and white in a PDF. Only the third bit of the flags is the colour.
  let black = segment(Info, info(9, 3, 0b100)).decode.image
  doAssert black.samples == repeat('\0', 6) and black.status == dsWhole
  let white = segment(Info, info(9, 3, 0b1111_1011)).decode.image
  doAssert white.samples == repeat('\xff', 6) and white.width == 9

block segmentsThatChangeNothing:
  let ends = segment(PageEnd) & segment(FileEnd, page = 0)
  (small & ends).decode.check()
  (segment(Extension, "\x20\0\0\0a\0b\0\0") & small & segment(Extension, "?") & ends).decode.check()
  (small & segment(52, "profiles")).decode.check()
  # Nothing is read after the end of the file, nor taken from the page after its end.
  (small & segment(FileEnd) & segment(Info, info(1, 1))).decode.check()
  (small & segment(PageEnd) & "\r\n").decode.check()
  (small & segment(PageEnd, page = 2) & "\r\n").decode.check(
    status = dsCut, decoded = 0
  )
  (segment(PageEnd) & small & "\r\n").decode.check(status = dsCut, decoded = 0)

block otherPageNumbers:
  segment(Info, info(16, 8), page = 0).decode.check()
  segment(Info, info(16, 8), page = 255).decode.check()
  segment(Info, info(16, 8), page = 0x0102_0304, isWide = true).decode.check()

block kindsNotBuilt:
  for (kind, name) in Kinds:
    let bare = segment(kind, "data")
    lacks(name, (small & bare).decode)
    # Also when its data is cut.
    lacks(name, (small & bare[0 ..< ^2]).decode)
    if kind in Dictionaries:
      lacks(name, bare.decode)
      lacks(name, globals(bare))
    else:
      refuses(name & " stands before the page", (bare & small).decode)
      small.decode(globals = globals(bare)).check({jfSegmentSkipped})

block genericRegions:
  for kind in [36, 38, 39]:
    let region = segment(kind, MmrRegion)
    lacks("generic region in MMR", (small & region).decode)
    lacks("generic region in MMR", (small & region[0 ..< ^2]).decode)
    refuses("generic region stands before the page", (region & small).decode)
    refuses(
      "generic region stands before the page", region.decode(globals = globals(small))
    )
    small.decode(globals = globals(region)).check({jfSegmentSkipped})

block headerSizes:
  # A field of the wrong size moves the segment behind it.
  let last = stripeEnd(7)
  for number in [0'i64, 1, 256, 257, 65_536, 65_537, 0xFFFF_FFFF]:
    for isWide in [false, true]:
      for (references, isLong) in {
        0: false,
        1: false,
        4: false,
        0: true,
        5: true,
        6: true,
        7: true,
        8: true,
        300: true,
      }:
        let odd = segment(Extension, "abc", number, 1, references, isLong, isWide)
        (tall & odd & last).decode.check()
        (tall & last).decode(globals = globals(odd)).check()
        # Every place in the header where the data can end.
        for stop in 4 ..< odd.len:
          (small & odd[0 ..< stop]).decode.check(status = dsCut, decoded = 0)

block countsThatMeanNothing:
  for count in [5, 6]:
    let odd = segment(Extension, "", references = count)
    (small & odd).decode.check(status = dsDamaged, decoded = 0)
    small.decode(globals = globals(odd)).check(status = dsDamaged)
    refuses("no page information", (odd & small).decode)
  # The largest count there is.
  let most = bytes(70_000, 4) & "\x3e" & repeat('\xff', 20)
  (small & most).decode.check(status = dsCut, decoded = 0)

block fileHeaders:
  for header in [fileHeader(1, "\0\0\0\1"), fileHeader(3)]:
    (header & small).decode.check({jfHeaderPassed})
    small.decode(globals = globals(header)).check({jfHeaderPassed})
  lacks("file in random-access order", (fileHeader(0, "\0\0\0\1") & small).decode)
  lacks("file in random-access order", globals(fileHeader(2)))
  # Cut, or not quite the signature.
  let whole = fileHeader(1, "\0\0\0\1")
  for stop in 8 ..< whole.len:
    refuses("no page information", whole[0 ..< stop].decode)
  small.decode(globals = globals(whole[0 ..< 8])).check({jfHeaderPassed})
  refuses("no page information", ("\x97JB2\r\n\x1a\r" & "\3" & small).decode)

block reservedKinds:
  for kind in [Reserved, 1, 37, 54]:
    let odd = segment(kind, "unknown")
    (odd & tall & odd & stripeEnd(7)).decode.check({jfSegmentSkipped})
    small.decode(globals = globals(odd)).check({jfSegmentSkipped})

block pageInGlobals:
  # It is passed over, and describes no page.
  let other = segment(Info, info(32, 4, 0b100))
  for odd in [other, tall, stripeEnd(3), segment(PageEnd), segment(Info, "short")]:
    small.decode(globals = globals(odd)).check({jfSegmentSkipped})
    (tall & stripeEnd(7)).decode(globals = globals(odd)).check({jfSegmentSkipped})
    refuses("no page information", "".decode(globals = globals(odd)))
  small.decode(globals = globals(other[0 ..< ^1])).check(
    {jfSegmentSkipped}, status = dsCut
  )
  small.decode(globals = globals("")).check()

block moreThanOnePage:
  let other = segment(Info, info(32, 4, 0b100), page = 2)
  (small & other).decode.check({jfPageRepeated})
  (small & segment(PageEnd) & other).decode.check({jfPageRepeated})
  (small & segment(Info, "short")).decode.check({jfPageRepeated})
  # The stripes of the second are not those of the first.
  (tall & stripeEnd(7) & other & stripeEnd(3, page = 2)).decode.check(
    {jfPageRepeated, jfSegmentSkipped}
  )

block noPage:
  for data in ["", "\0", "\0\0\0\0", segment(PageEnd), segment(FileEnd) & small]:
    refuses("no page information", data.decode)
  refuses("no page information", "noise, and more of it".decode)
  refuses("no page information", segment(Extension, "a").decode)
  for stop in 0 ..< small.len:
    refuses("no page information", small[0 ..< stop].decode)
  refuses("18 bytes", segment(Info, info(16, 8)[0 ..< 18]).decode)
  # More than its fields is passed by the length.
  (segment(Info, info(16, Unknown) & "more") & stripeEnd(7)).decode.check()

block noSize:
  for (width, height) in [
    (0'i64, 8'i64), (16'i64, 0'i64), (0'i64, 0'i64), (0'i64, Unknown)
  ]:
    let empty = segment(Info, info(width, height))
    refuses($width & " by " & $height, empty.decode)

block limits:
  small.decode(room = 128).check()
  passesLimit small.decode(room = 127)
  passesLimit small.decode(room = 0)
  # The limit comes before the region is refused, and before any memory is taken.
  let region = segment(38, MmrRegion & repeat('\0', 79))
  let huge = segment(Info, info(65_535, 65_535)) & region
  doAssert huge.len == 142
  passesLimit huge.decode
  for size in [4_000_000_000'i64, Unknown - 1]:
    passesLimit segment(Info, info(size, size)).decode
    passesLimit segment(Info, info(size, size)).decode(room = high(int))
  # A height that comes later.
  (tall & stripeEnd(7)).decode(room = 128).check()
  passesLimit (tall & stripeEnd(7)).decode(room = 127)
  passesLimit (tall & stripeEnd(Unknown)).decode
  passesLimit (tall & region).decode(room = 15)
  lacks("generic region in MMR", (tall & region).decode(room = 16))

block cutData:
  let comment = segment(Extension, "comment")
  for stop in small.len + 4 ..< small.len + comment.len:
    (small & comment)[0 ..< stop].decode.check(status = dsCut, decoded = 0)
  # The stripes that had ended are whole.
  (small & stripeEnd(4) & comment[0 ..< ^1]).decode.check(status = dsCut, decoded = 5)
  (small & stripeEnd(40) & comment[0 ..< ^1]).decode.check(status = dsCut)
  (tall & stripeEnd(7) & comment[0 ..< ^1]).decode.check(status = dsCut)
  # Cut globals may lack what the picture needs. The page itself was read to its end.
  small.decode(globals = globals(comment[0 ..< ^1])).check(status = dsCut)
  (small & segment(PageEnd)).decode(globals = globals(comment[0 ..< ^1])).check(
    status = dsCut
  )

block unknownLengths:
  for kind in 0 .. 63:
    let endless = segment(kind, MmrRegion, len = Unknown)
    if kind in [36, 38, 39]:
      lacks("generic region in MMR", (small & endless).decode)
      refuses("generic region", endless.decode)
    elif kind in [4, 6, 7]:
      # Its header is not all there. An intermediate one is not drawn anyway.
      let left =
        if kind == 4:
          {}
        else:
          {jfRegionLeftOut}
      (small & endless).decode.check(left, dsCut, decoded = 0)
      refuses("text region stands before the page", endless.decode)
      small.decode(globals = globals(endless)).check({jfSegmentSkipped}, dsCut)
    elif kind == 0:
      # A dictionary of no use to anybody. What follows it cannot be found.
      let left = {jfDictionaryLeftOut}
      (small & endless).decode.check(left, dsCut, decoded = 0)
      small.decode(globals = globals(endless)).check(left, dsCut)
    else:
      # In globals the kinds that belong to a page are passed over.
      const ofPage = {20, 22, 23, 40, 42, 43, 48, 49, 50}
      let skipped =
        if kind in ofPage:
          {jfSegmentSkipped}
        else:
          {}
      (small & endless).decode.check(status = dsCut, decoded = 0)
      refuses("no page information", (endless & small).decode)
      small.decode(globals = globals(endless)).check(skipped, dsCut)

block heightFromStripes:
  (tall & stripeEnd(3) & stripeEnd(7)).decode.check()
  (tall & stripeEnd(3) & stripeEnd(7) & segment(PageEnd)).decode.check()
  # The height of the page information is the height, whatever the stripes say.
  (small & stripeEnd(3)).decode.check()
  (small & stripeEnd(Unknown)).decode.check()
  lacks("page of unknown height", tall.decode)
  lacks("page of unknown height", (tall & segment(PageEnd)).decode)
  # Ends that tell nothing: too short, of another page or before the page.
  let short = segment(StripeEnd, "\0\0\7")
  (tall & stripeEnd(7) & short).decode.check({jfSegmentSkipped})
  (tall & stripeEnd(7) & stripeEnd(9, page = 2)).decode.check({jfSegmentSkipped})
  (stripeEnd(9) & small).decode.check({jfSegmentSkipped})
  (stripeEnd(9, page = 0) & small).decode.check({jfSegmentSkipped})
  lacks("page of unknown height", (stripeEnd(7) & tall).decode)

block referencesAhead:
  # To a later segment and to itself: not judged yet.
  for target in ["\1", "\5"]:
    let data = bytes(1, 4) & char(Extension) & "\x20" & target & "\1" & bytes(0, 4)
    (small & data & stripeEnd(7)).decode.check()

block fuzzTwin:
  var rng = initRand(4)
  for seed in jbig2Seeds():
    for stop in 0 .. seed.len:
      checkJbig2(seed.toOpenArrayByte(0, stop - 1))
    for _ in 1 .. 2000:
      var damaged = seed
      for _ in 0 .. rng.rand(3):
        damaged[rng.rand(damaged.high)] = rng.rand(char)
      checkJbig2(damaged.toOpenArrayByte(0, damaged.high))
