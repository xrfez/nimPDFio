## JBIG2 pictures as a PDF file embeds them (JBIG2Decode): the walk over the segments, and the
## page that they describe. A stream with a region, a dictionary or a code table is refused by
## the name of that kind.
##
## The rules are written from memory of ITU-T T.88 and of ISO 32000.

from std/strutils import repeat
import ../[limits, objects]
import ./raw

const
  FileSignature = [0x97'u8, 0x4A, 0x42, 0x32, 0x0D, 0x0A, 0x1A, 0x0A]
  PageInformationBytes = 19
  Unknown = 0xFFFF_FFFF'i64 ## A page height, or the length of a segment, not told.

type
  Jbig2Fault* = enum ## What was passed over or set right in a picture that was read.
    jfHeaderPassed ## The header of a JBIG2 file stands before the segments.
    jfSegmentSkipped
      ## A segment of a reserved type, or the end of a stripe that is too short or belongs
      ## to no page or to another one.
    jfPageRepeated ## There is more than one page information. The first one counts.

  Kind {.pure.} = enum ## What a segment holds. The text names it in errors.
    SymbolDictionary = "symbol dictionary"
    TextRegion = "text region"
    PatternDictionary = "pattern dictionary"
    HalftoneRegion = "halftone region"
    GenericRegion = "generic region"
    RefinementRegion = "generic refinement region"
    CodeTable = "code table"
    PageInformation = "page information"
    EndOfPage = "end of page"
    EndOfStripe = "end of stripe"
    EndOfFile = "end of file"
    Comment = "profiles or extension" ## Nothing that changes the picture.
    Reserved = "reserved"

  Segment = object
    kind: Kind
    isSound: bool ## The header can be understood.
    page: int64 ## The number of the page that it belongs to.
    start: int64 ## Where its data begins. Past the end of the input for a cut header.
    len: int64 ## Bytes of data by its header, or `Unknown`.

  Page = object
    number: int64
    width: int64
    height: int64 ## Or `Unknown`.
    isBlack: bool ## The colour where nothing is drawn.
    stripeRows: int64 ## Rows down to the end of the last stripe that has ended.
    isOver: bool ## Its end-of-page segment was read.

  Walk = object ## What the segments read so far say.
    hasPage: bool
    page: Page
    faults: set[Jbig2Fault]
    status: DecodeStatus

  Jbig2Globals* = object
    ## What a `/JBIG2Globals` stream says. One value serves every picture that names it.
    walk: Walk

  Jbig2Picture* = object
    image*: RawImage ## 1 component of 1 bit, 0 is black; the size is the page's own.
    faults*: set[Jbig2Fault] ## Those of the globals too.

const
  Regions =
    {Kind.TextRegion, Kind.HalftoneRegion, Kind.GenericRegion, Kind.RefinementRegion}
  Unbuilt = Regions + {Kind.SymbolDictionary, Kind.PatternDictionary, Kind.CodeTable}
    ## The kinds that this module cannot decode.

proc refuse(what: string) {.noinline, noreturn.} =
  raise newException(PdfError, "JBIG2Decode: " & what)

proc refuseFeature(what: string) {.noinline, noreturn.} =
  let feature = "JBIG2Decode: " & what
  let error = newException(PdfUnsupportedError, "unsupported PDF feature: " & feature)
  error.feature = feature
  raise error

func number(src: openArray[byte], at: int64, bytes: int): int64 =
  ## `bytes` bytes from `at` on, the highest first, with zeros after the end of the data.
  result = 0
  for i in at ..< at + bytes:
    result = result shl 8
    if i < src.len:
      result = result or int64(src[int(i)])

func kindOf(code: int64): Kind =
  case code
  of 0: Kind.SymbolDictionary
  of 4, 6, 7: Kind.TextRegion
  of 16: Kind.PatternDictionary
  of 20, 22, 23: Kind.HalftoneRegion
  of 36, 38, 39: Kind.GenericRegion
  of 40, 42, 43: Kind.RefinementRegion
  of 48: Kind.PageInformation
  of 49: Kind.EndOfPage
  of 50: Kind.EndOfStripe
  of 51: Kind.EndOfFile
  of 53: Kind.CodeTable
  of 52, 62: Kind.Comment
  else: Kind.Reserved

func segmentAt(src: openArray[byte], at: int64): Segment =
  ## Reads the header of the segment at `at`. The segments that it refers to are not looked
  ## at.
  let number = src.number(at, 4)
  let flags = src.number(at + 4, 1)
  var pos = at + 5
  var references = src.number(pos, 1) shr 5
  let isSound = references notin 5'i64 .. 6'i64
  if references == 7:
    # The long form: a count of 29 bits, then a bit for each reference and one more.
    references = src.number(pos, 4) and 0x1FFF_FFFF
    pos += 4 + (references + 8) div 8
  else:
    pos += 1
  let referenceBytes =
    if number <= 256:
      1
    elif number <= 65_536:
      2
    else:
      4
  pos += references * referenceBytes
  let pageBytes = if (flags and 0x40) != 0: 4 else: 1
  result = Segment(
    kind: kindOf(flags and 0x3F),
    isSound: isSound,
    page: src.number(pos, pageBytes),
    start: pos + pageBytes + 4,
    len: src.number(pos + pageBytes, 4),
  )

func isPadding(src: openArray[byte], at: int64): bool =
  ## Nothing is left from `at` on, or only zeros that are too few for a segment's number.
  result = at > src.len - 4 and src.number(at, 4) == 0

proc checkRoom(width, height: int64, maxPixels: Natural) =
  ## Divides, because the product of two numbers from a file can overflow.
  if height > maxPixels div width:
    raise limitError("maxPixels")

proc readPage(src: openArray[byte], segment: Segment, maxPixels: Natural): Page =
  if segment.len < PageInformationBytes:
    refuse("the page information has " & $segment.len & " bytes")
  result = Page(
    number: segment.page,
    width: src.number(segment.start, 4),
    height: src.number(segment.start + 4, 4),
    isBlack: (src.number(segment.start + 16, 1) and 4) != 0,
  )
  if result.width == 0 or result.height == 0:
    refuse("the page is " & $result.width & " by " & $result.height & " pixels")
  checkRoom(result.width, if result.height == Unknown: 1 else: result.height, maxPixels)

proc passFileHeader(walk: var Walk, src: openArray[byte]): int64 =
  ## Where the segments begin.
  result = 0
  if src.len >= FileSignature.len and
      src.toOpenArray(0, FileSignature.high) == FileSignature:
    let flags = src.number(FileSignature.len, 1)
    if (flags and 1) == 0:
      # All headers come first there, and the data of all segments after them.
      refuseFeature("file in random-access order")
    let countBytes = if (flags and 2) != 0: 0 else: 4
    walk.faults.incl jfHeaderPassed
    result = FileSignature.len + 1 + countBytes

proc take(walk: var Walk, src: openArray[byte], segment: Segment, maxPixels: Natural) =
  ## Uses a segment whose data is all there.
  let isOfPage = walk.hasPage and segment.page == walk.page.number
  case segment.kind
  of Kind.PageInformation:
    if walk.hasPage:
      walk.faults.incl jfPageRepeated
    else:
      walk.page = src.readPage(segment, maxPixels)
      walk.hasPage = true
  of Kind.EndOfStripe:
    if isOfPage and segment.len >= 4:
      walk.page.stripeRows = src.number(segment.start, 4) + 1
    else:
      walk.faults.incl jfSegmentSkipped
  of Kind.EndOfPage:
    if isOfPage:
      walk.page.isOver = true
  of Kind.Reserved:
    walk.faults.incl jfSegmentSkipped
  else:
    discard

proc readSegments(
    walk: var Walk, src: openArray[byte], maxPixels: Natural, inGlobals: bool
) =
  ## Goes from segment to segment up to the end of the data, an end-of-file segment or one
  ## that cannot be passed.
  var at = walk.passFileHeader(src)
  var ending = dsWhole
  var isDone = false
  while not isDone and not src.isPadding(at):
    let segment = src.segmentAt(at)
    let stop = segment.start + segment.len
    if not segment.isSound:
      ending = dsDamaged
    elif segment.start > src.len:
      ending = dsCut
    elif segment.kind in Unbuilt and
        (segment.len != Unknown or segment.kind == Kind.GenericRegion):
      if segment.kind in Regions and (inGlobals or not walk.hasPage):
        refuse("a " & $segment.kind & " stands before the page information")
      refuseFeature($segment.kind)
    elif stop > src.len:
      ending = dsCut
    else:
      walk.take(src, segment, maxPixels)
    isDone = ending != dsWhole or segment.kind == Kind.EndOfFile
    at = stop
  # What follows the end of the page takes nothing from it.
  walk.status = if walk.hasPage and walk.page.isOver: dsWhole else: ending

func blankImage(page: Page, height: int64, status: DecodeStatus): RawImage =
  let rowBytes = int((page.width + 7) div 8)
  result = RawImage(
    width: int(page.width),
    height: int(height),
    components: 1,
    bitsPerComponent: 1,
    samples: repeat(if page.isBlack: '\x00' else: '\xff', rowBytes * int(height)),
    status: status,
    decodedRows: int(
      if status == dsWhole:
        height
      else:
        min(page.stripeRows, height)
    ),
  )

proc readGlobals*(src: openArray[byte], maxPixels: Natural): Jbig2Globals =
  ## Reads the data of a `/JBIG2Globals` stream. When it is cut or damaged, what stands
  ## before that is used, and no picture that uses it is `dsWhole`.
  ##
  ## Raises `PdfUnsupportedError`, whose `feature` is "JBIG2Decode: " and the kind, for a
  ## dictionary, a code table and a file in random-access order. Raises `PdfError` for a
  ## region, which has no page here, and for page information that cannot be used, and
  ## `PdfLimitError` when that page has more than `maxPixels` pixels.
  result = Jbig2Globals()
  result.walk.readSegments(src, maxPixels, inGlobals = true)

proc jbig2Decode*(
    src: openArray[byte], maxPixels: Natural, globals = Jbig2Globals()
): Jbig2Picture =
  ## Decodes the data of a JBIG2Decode stream: a page in its default colour, as no kind of
  ## region is supported.
  ##
  ## The page information may stand in the globals. The page number of a segment is only
  ## compared with that of the page. When the page information does not tell the height, the
  ## last end of a stripe does.
  ##
  ## The status is `dsCut` when the data ends inside a segment, and `dsDamaged` when the
  ## header of a segment makes no sense, unless the page had ended before; `decodedRows`
  ## then counts the rows of the stripes that had ended. Up to three zeros after the last
  ## segment are padding. A picture is as cut or damaged as its globals.
  ##
  ## Raises `PdfUnsupportedError`, whose `feature` is "JBIG2Decode: " and the kind, for a
  ## region, a dictionary, a code table, a file in random-access order and a page whose
  ## height nothing tells. Raises `PdfError` when there is no page information, or a region
  ## before it, and when the page has no width or height. Raises `PdfLimitError` when it has
  ## more than `maxPixels` pixels, before memory is taken for them.
  var walk = globals.walk
  walk.readSegments(src, maxPixels, inGlobals = false)
  if not walk.hasPage:
    refuse("there is no page information")
  let page = walk.page
  let height = if page.height == Unknown: page.stripeRows else: page.height
  if height == 0:
    refuseFeature("page of unknown height")
  checkRoom(page.width, height, maxPixels)
  result =
    Jbig2Picture(image: page.blankImage(height, walk.status), faults: walk.faults)
  result.image.status = max(walk.status, globals.walk.status)
