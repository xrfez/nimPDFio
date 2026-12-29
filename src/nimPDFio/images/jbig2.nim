## JBIG2 pictures as a PDF file embeds them (JBIG2Decode): the walk over the segments, and the
## page that they describe, on which generic regions and text regions in arithmetic coding are
## put. A stream with another kind of region or dictionary, or with a code table, is refused by
## the name of that kind.
##
## The rules are written from memory of ITU-T T.88 and of ISO 32000.

import std/options
from std/strutils import repeat
import ../[limits, objects]
import ./[jbig2generic, jbig2symbols, jbig2text, raw]

const
  FileSignature = [0x97'u8, 0x4A, 0x42, 0x32, 0x0D, 0x0A, 0x1A, 0x0A]
  PageInformationBytes = 19
  RegionInformationBytes = 17 ## The size, the place and the operator of a region.
  Unknown = 0xFFFF_FFFF'i64 ## A page height, or the length of a segment, not told.
  NoRow = high(int64) ## Below every row that a page can have.

type
  Jbig2Fault* = enum ## What was passed over or set right in a picture that was read.
    jfHeaderPassed ## The header of a JBIG2 file stands before the segments.
    jfSegmentSkipped
      ## A segment of a reserved type, or the end of a stripe that is too short or belongs
      ## to no page or to another one. In globals also a region and all that describes a
      ## page.
    jfSegmentMissing
      ## A symbol dictionary or a text region refers to a segment that is not a symbol
      ## dictionary read before it, or that was left out; or a text region refers to none. It
      ## is left out too.
    jfDictionaryLeftOut
      ## A symbol dictionary is cut or damaged, lacks the marker FF AC at its end or needs one
      ## that is missing. None of its symbols can be used: a wrong one could stand in every
      ## word.
    jfCountMended
      ## A symbol dictionary gives more or fewer symbols than it claims. Those that are marked
      ## in it count.
    jfPageRepeated ## There is more than one page information. The first one counts.
    jfRegionCut
      ## The decoder of a region did not stop at its marker FF AC: the data was cut, its
      ## encoder left the end out, or other bytes stand where the end should be, which
      ## cannot be told apart. Rows are drawn as decoded up to 3 bytes that are not there;
      ## none of the region's rows is certain, and every one may still be right.
      ##
      ## A text region also has this when it claims more or fewer symbols than its data
      ## holds, or when the decoder came to the marker before its last strip: that strip is
      ## drawn, and may be one that only the claim adds. What the data does not hold is not
      ## drawn, nor what goes beyond the claim.
    jfInstanceLeftOut
      ## A text region names a symbol by a number that its dictionaries do not have. All
      ## others are drawn.
    jfRegionLeftOut
      ## A region has no data, or its header asks for what the standard does not have.
    jfHeightFromRegions
      ## Neither the page information nor the end of a stripe tells the height. The page
      ## ends with its lowest region.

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
    number: int64
    kind: Kind
    isSound: bool ## The header can be understood.
    isIntermediate: bool ## A region that is not for the page but for other segments.
    references: int64 ## The number of segments that it refers to.
    referencesStart: int64 ## Where their numbers begin.
    page: int64 ## The number of the page that it belongs to.
    start: int64 ## Where its data begins. Past the end of the input for a cut header.
    len: int64 ## Bytes of data by its header, or `Unknown`.

  Page = object
    number: int64
    width: int64
    height: int64 ## Or `Unknown`.
    isBlack: bool ## The colour where nothing is drawn.
    stripeRows: int64 ## Rows down to the end of the last stripe that has ended.
    regionRows: int64 ## Rows down to the lowest end of a region since then.
    decodedRows: int64
      ## Rows down to the last one that a region drew or a sound stripe reached.
    uncertainRow: int64
      ## The top of the highest region that is not whole or was left out, or `NoRow`.
    hasGap: bool ## A region of the stripe that has not ended yet lacks rows.
    isOver: bool ## Its end-of-page segment was read.
    pixels: Bitmap ## The rows that a region has reached so far. It has none before that.

  Region = object ## What the segment of every kind of region begins with.
    width, height: int64
    x, y: int64 ## Where its top left corner is on the page. It can be off the page.
    operator: int64 ## An `Operator`, if there is one of that number.

  GenericHeader = object ## What follows in the segment of a generic region.
    isMmr: bool
    hasMoreMovable: bool ## 12 movable pixels in place of 4.
    coding: GenericCoding
    start: int64 ## Where the coded pixels begin.

  TextHeader = object ## What follows in the segment of a text region.
    isHuffman: bool
    isRefined: bool ## Symbols are changed where they are put.
    coding: TextCoding
    start: int64 ## Where the coded instances begin.

  DictionaryHeader = object ## The header of a symbol dictionary's segment.
    isHuffman: bool
    isRefined: bool ## Symbols are made from others.
    coding: SymbolCoding
    start: int64 ## Where the coded symbols begin.

  Walk = object ## What the segments read so far say.
    isChecking: bool
      ## Only the headers are read, to refuse what cannot be decoded. Nothing is decoded.
    hasPage: bool
    page: Page
    faults: set[Jbig2Fault]
    symbols: SymbolStore
    allowance: Allowance
    regionStatus: DecodeStatus ## The worst that a region had.
    status: DecodeStatus

  Jbig2Globals* = object
    ## The dictionaries of a `/JBIG2Globals` stream. One value serves every picture that
    ## names it, and none decodes them again. `Jbig2Globals()` holds none.
    symbols: SymbolStore
    faults: set[Jbig2Fault]
    status: DecodeStatus

  Jbig2Picture* = object
    image*: RawImage ## 1 component of 1 bit, 0 is black; the size is the page's own.
    faults*: set[Jbig2Fault] ## Those of the globals too.
    certainRows*: int
      ## Rows from the top that are the picture's own: those above every region that is cut,
      ## lacks a symbol or was left out, never more than `image.decodedRows`.

const
  Regions =
    {Kind.TextRegion, Kind.HalftoneRegion, Kind.GenericRegion, Kind.RefinementRegion}
  OfPage = Regions + {Kind.PageInformation, Kind.EndOfPage, Kind.EndOfStripe}
    ## The kinds that mean nothing in globals.
  Drawn = {Kind.GenericRegion, Kind.TextRegion}
    ## The regions that are decoded, as far as the input goes when it ends inside one.
  Unbuilt = Regions + {Kind.PatternDictionary, Kind.CodeTable} - Drawn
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

func referenceBytes(number: int64): int =
  ## The size of each reference in the header of segment `number`.
  if number <= 256:
    1
  elif number <= 65_536:
    2
  else:
    4

func segmentAt(src: openArray[byte], at: int64): Segment =
  ## Reads the header of the segment at `at`. Its references are not looked at.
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
  let referencesStart = pos
  pos += references * number.referenceBytes
  let pageBytes = if (flags and 0x40) != 0: 4 else: 1
  result = Segment(
    number: number,
    kind: kindOf(flags and 0x3F),
    isSound: isSound,
    isIntermediate: (flags and 0x3F) in [4'i64, 20, 36, 40],
    references: references,
    referencesStart: referencesStart,
    page: src.number(pos, pageBytes),
    start: pos + pageBytes + 4,
    len: src.number(pos + pageBytes, 4),
  )

func referencesOf(src: openArray[byte], segment: Segment): seq[int64] =
  ## The numbers of the segments that it refers to. Its header has to be all there.
  let bytes = segment.number.referenceBytes
  result = newSeqOfCap[int64](segment.references)
  for i in 0 ..< segment.references:
    result.add src.number(segment.referencesStart + i * bytes, bytes)

func isPadding(src: openArray[byte], at: int64): bool =
  ## Nothing is left from `at` on, or only zeros that are too few for a segment's number.
  result = at > src.len - 4 and src.number(at, 4) == 0

func signed(number: int64): int64 =
  ## A number of 32 bits, the highest of which is its sign.
  result =
    if number >= 0x8000_0000:
      number - 0x1_0000_0000
    else:
      number

func readMovable(src: openArray[byte], at: int64, coding: var GenericCoding): int64 =
  ## Reads the movable pixels that stand at `at`, and tells where they end.
  result = at
  for i in 0 ..< movablePixels(coding.shape):
    coding.movable[i] = (
      x: int(cast[int8](src.number(result, 1))),
      y: int(cast[int8](src.number(result + 1, 1))),
    )
    result += 2

func regionAt(src: openArray[byte], at: int64): Region =
  ## Reads what a region at `at` begins with. What is missing at the end of the data is 0.
  result = Region(
    width: src.number(at, 4),
    height: src.number(at + 4, 4),
    x: signed(src.number(at + 8, 4)),
    y: signed(src.number(at + 12, 4)),
    operator: src.number(at + 16, 1) and 7,
  )

func genericAt(src: openArray[byte], at: int64): GenericHeader =
  ## Reads the rest of the header of a generic region that begins at `at`. What is missing at
  ## the end of the data is 0.
  let flags = src.number(at + RegionInformationBytes, 1)
  var coding = GenericCoding(
    shape: GenericTemplate((flags shr 1) and 3), isPredicted: (flags and 8) != 0
  )
  let isMmr = (flags and 1) != 0
  var start = at + RegionInformationBytes + 1
  if not isMmr:
    start = src.readMovable(start, coding)
  result = GenericHeader(
    isMmr: isMmr,
    hasMoreMovable: not isMmr and coding.shape == 0 and (flags and 16) != 0,
    coding: coding,
    start: start,
  )

func textAt(src: openArray[byte], at: int64): TextHeader =
  ## Reads the rest of the header of a text region that begins at `at`, in arithmetic coding
  ## without refinement. Of another one only the flags mean what they say. What is missing at
  ## the end of the data is 0.
  let flags = src.number(at + RegionInformationBytes, 2)
  let gap = int((flags shr 10) and 31) # 5 bits, the highest of which is the sign.
  let counts = at + RegionInformationBytes + 2
  result = TextHeader(
    isHuffman: (flags and 1) != 0,
    isRefined: (flags and 2) != 0,
    coding: TextCoding(
      stripRows: 1 shl ((flags shr 2) and 3),
      corner: Corner((flags shr 4) and 3),
      isTransposed: (flags and 0x40) != 0,
      operator: Operator((flags shr 7) and 3),
      isBlack: (flags and 0x200) != 0,
      gap:
        if gap > 15:
          gap - 32
        else:
          gap,
      instances: src.number(counts, 4),
    ),
    start: counts + 4,
  )

func dictionaryAt(src: openArray[byte], at: int64): DictionaryHeader =
  ## Reads the header of a symbol dictionary in arithmetic coding without refinement. Of
  ## another one only the flags mean what they say. What is missing at the end is 0.
  let flags = src.number(at, 2)
  var bitmaps = GenericCoding(shape: GenericTemplate((flags shr 10) and 3))
  let counts = src.readMovable(at + 2, bitmaps)
  result = DictionaryHeader(
    isHuffman: (flags and 1) != 0,
    isRefined: (flags and 2) != 0,
    coding: SymbolCoding(
      bitmaps: bitmaps,
      usesContexts: (flags and 0x100) != 0,
      keepsContexts: (flags and 0x200) != 0,
      exported: src.number(counts, 4),
      added: src.number(counts + 4, 4),
    ),
    start: counts + 8,
  )

func markerAfter(src: openArray[byte], at: int64): int64 =
  ## Where the FF AC stands that ends arithmetically coded data, or the end of the input.
  ## Such data never holds these two bytes itself.
  result = src.len
  for i in at ..< int64(src.high):
    if src[int(i)] == 0xFF and src[int(i) + 1] == 0xAC:
      return i

func endOf(src: openArray[byte], segment: Segment): int64 =
  ## Where the segment ends, past the end of the input for one that is cut. Only a generic
  ## region ends by itself: with a marker and the number of its rows.
  if segment.kind == Kind.GenericRegion and segment.len == Unknown:
    result = src.markerAfter(src.genericAt(segment.start).start) + 6
  else:
    result = segment.start + segment.len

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
    uncertainRow: NoRow,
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
    if src.len > FileSignature.len and (flags and 1) == 0:
      # All headers come first there, and the data of all segments after them.
      refuseFeature("file in random-access order")
    let countBytes = if (flags and 2) != 0: 0 else: 4
    walk.faults.incl jfHeaderPassed
    result = FileSignature.len + 1 + countBytes

func reachDown(page: var Page, rows: int64) =
  ## Gives the page's picture at least `rows` rows.
  if page.pixels.height == 0:
    page.pixels = initBitmap(int(page.width), 0)
  if rows > page.pixels.height:
    let first = page.pixels.bits.len
    page.pixels.height = int(rows)
    page.pixels.bits.setLen(page.pixels.rowBytes * int(rows))
    if page.isBlack:
      for i in first ..< page.pixels.bits.len:
        page.pixels.bits[i] = 0xFF

func hasOperator(region: Region): bool =
  ## The standard has the one that it asks for.
  result = region.operator <= ord(Operator.high)

func isPossible(coding: GenericCoding): bool =
  ## Each movable pixel is known when it is needed.
  result = true
  for i in 0 ..< movablePixels(coding.shape):
    if not coding.movable[i].canBeKnown:
      result = false

func topOnPage(region: Region): int64 =
  ## The first row of the page that the region reaches, or `NoRow` when it has no rows or
  ## all of them are above the page.
  let top = max(region.y, 0)
  result = if region.y + region.height > top: top else: NoRow

proc distrust(walk: var Walk, top: int64, status: DecodeStatus) =
  ## Notes a region that is not all right from row `top` of the page on.
  walk.regionStatus = max(walk.regionStatus, status)
  walk.page.uncertainRow = min(walk.page.uncertainRow, top)

proc leaveOut(walk: var Walk, top: int64, status: DecodeStatus) =
  ## Passes over a region that would reach the page at row `top`.
  walk.faults.incl jfRegionLeftOut
  walk.distrust(top, status)
  walk.page.hasGap = true

proc makeRoom(walk: var Walk, region: Region, maxPixels: Natural): int64 =
  ## Checks the size of a region before it is decoded. Tells how many rows the page has for it.
  walk.allowance.countPixels(region.width, region.height)
  result = walk.page.height
  if result == Unknown:
    result = region.y + region.height
    checkRoom(walk.page.width, result, maxPixels)
    walk.page.regionRows = max(walk.page.regionRows, result)

proc put(
    walk: var Walk,
    region: Region,
    bitmap: Bitmap,
    isWhole: bool,
    shownRows: int,
    pageRows: int64,
) =
  ## Puts the first `shownRows` rows of a decoded region on a page of `pageRows` rows.
  if not isWhole:
    walk.faults.incl jfRegionCut
    walk.distrust(region.topOnPage, dsCut)
  if shownRows < region.height:
    walk.page.hasGap = true
  let first = max(region.y, 0)
  let stop = min(region.y + shownRows, pageRows)
  if first < stop:
    walk.page.reachDown(pageRows)
    walk.page.decodedRows = max(walk.page.decodedRows, stop)
    for row in first ..< stop:
      walk.page.pixels.putRow(
        int(row), bitmap, int(row - region.y), region.x, Operator(region.operator)
      )

proc takeGeneric(
    walk: var Walk,
    src: openArray[byte],
    segment: Segment,
    stop: int64,
    maxPixels: Natural,
) =
  ## Uses a generic region that ends at `stop`, or with the input when that comes first.
  var region = src.regionAt(segment.start)
  let header = src.genericAt(segment.start)
  var dataEnd = min(stop, src.len)
  if segment.len == Unknown and stop <= src.len:
    dataEnd -= 4
    region.height = min(region.height, src.number(dataEnd, 4))
  # Of an intermediate region nothing is drawn: all that could use one is refused.
  if not segment.isIntermediate:
    # A header that is not all there does not tell where the region is.
    let top = if header.start > dataEnd: 0'i64 else: region.topOnPage
    if header.start >= dataEnd:
      walk.leaveOut(top, dsCut)
    elif not (region.hasOperator and header.coding.isPossible):
      walk.leaveOut(top, dsDamaged)
    else:
      let pageRows = walk.makeRoom(region, maxPixels)
      let decoded = decodeGeneric(
        src.toOpenArray(int(header.start), int(dataEnd) - 1),
        int(region.width),
        int(region.height),
        header.coding,
      )
      walk.put(region, decoded.bitmap, decoded.isWhole, decoded.shownRows, pageRows)

proc takeText(
    walk: var Walk,
    src: openArray[byte],
    segment: Segment,
    stop: int64,
    maxPixels: Natural,
    globals: SymbolStore,
) =
  ## Uses a text region that ends at `stop`, or with the input when that comes first.
  let region = src.regionAt(segment.start)
  let header = src.textAt(segment.start)
  let dataEnd = min(stop, src.len)
  # Of an intermediate region nothing is drawn: all that could use one is refused.
  if not segment.isIntermediate:
    # A header that is not all there does not tell where the region is.
    let top = if header.start > dataEnd: 0'i64 else: region.topOnPage
    let symbols =
      gather(walk.symbols, globals, src.referencesOf(segment), walk.allowance)
    if header.start > dataEnd or
        (header.start == dataEnd and header.coding.instances > 0):
      walk.leaveOut(top, dsCut)
    elif not region.hasOperator:
      walk.leaveOut(top, dsDamaged)
    elif segment.references == 0 or symbols.isNone:
      walk.faults.incl jfSegmentMissing
      walk.leaveOut(top, dsDamaged)
    else:
      let pageRows = walk.makeRoom(region, maxPixels)
      let decoded = decodeText(
        src.toOpenArray(int(header.start), int(dataEnd) - 1),
        int(region.width),
        int(region.height),
        header.coding,
        symbols.get,
        walk.symbols,
        globals,
        walk.allowance,
      )
      if decoded.lacksSymbols:
        walk.faults.incl jfInstanceLeftOut
        walk.distrust(top, dsDamaged)
      walk.put(region, decoded.bitmap, decoded.isWhole, decoded.shownRows, pageRows)

proc takeDictionary(
    walk: var Walk,
    src: openArray[byte],
    segment: Segment,
    stop: int64,
    globals: SymbolStore,
) =
  ## Uses a symbol dictionary that ends at `stop`, or leaves it out when the input ends
  ## before that.
  let header = src.dictionaryAt(segment.start)
  var outcome = doLeftOut
  if stop > src.len or header.start > stop:
    walk.symbols.leaveOut(segment.number)
  else:
    outcome = walk.symbols.addDictionary(
      globals,
      segment.number,
      src.referencesOf(segment),
      header.coding,
      src.toOpenArray(int(header.start), int(stop) - 1),
      walk.allowance,
    )
  case outcome
  of doSound:
    discard
  of doMended:
    walk.faults.incl jfCountMended
  of doMissing:
    walk.faults.incl {jfSegmentMissing, jfDictionaryLeftOut}
  of doLeftOut:
    walk.faults.incl jfDictionaryLeftOut

proc refuseUnread(src: openArray[byte], segment: Segment) =
  ## Refuses a dictionary or a region whose flags ask for a coding that is not built.
  case segment.kind
  of Kind.SymbolDictionary:
    let header = src.dictionaryAt(segment.start)
    if header.isHuffman:
      refuseFeature("symbol dictionary in Huffman coding")
    if header.isRefined:
      refuseFeature("symbol dictionary with refinement")
  of Kind.TextRegion:
    let header = src.textAt(segment.start)
    if header.isHuffman:
      refuseFeature("text region in Huffman coding")
    if header.isRefined:
      refuseFeature("text region with refinement")
  else:
    let header = src.genericAt(segment.start)
    if header.isMmr:
      refuseFeature("generic region in MMR")
    if header.hasMoreMovable:
      refuseFeature("generic region with 12 movable pixels")

proc decode(
    walk: var Walk,
    src: openArray[byte],
    segment: Segment,
    stop: int64,
    maxPixels: Natural,
    globals: SymbolStore,
) =
  ## Uses a segment that holds pixels, or only checks that it can be decoded.
  if walk.isChecking:
    src.refuseUnread(segment)
  else:
    case segment.kind
    of Kind.SymbolDictionary:
      walk.takeDictionary(src, segment, stop, globals)
    of Kind.TextRegion:
      walk.takeText(src, segment, stop, maxPixels, globals)
    else:
      walk.takeGeneric(src, segment, stop, maxPixels)

proc endStripe(page: var Page, rows: int64) =
  page.stripeRows = rows
  page.regionRows = 0
  if not page.hasGap:
    page.decodedRows = max(page.decodedRows, rows)
  page.hasGap = false

proc take(
    walk: var Walk,
    src: openArray[byte],
    segment: Segment,
    stop: int64,
    maxPixels: Natural,
    globals: SymbolStore,
) =
  ## Uses a segment whose data is all there, or a region that may be cut.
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
      walk.page.endStripe(src.number(segment.start, 4) + 1)
    else:
      walk.faults.incl jfSegmentSkipped
  of Kind.EndOfPage:
    if isOfPage:
      walk.page.isOver = true
  of Drawn:
    # Common viewers draw a region whatever its page number is. It is another page's only
    # when there is one, or when this one has ended.
    if isOfPage or not (walk.page.isOver or jfPageRepeated in walk.faults):
      walk.decode(src, segment, stop, maxPixels, globals)
    else:
      walk.faults.incl jfSegmentSkipped
  of Kind.Reserved:
    walk.faults.incl jfSegmentSkipped
  else:
    discard

proc passSegments(
    walk: var Walk,
    src: openArray[byte],
    maxPixels: Natural,
    globals: SymbolStore,
    inGlobals: bool,
) =
  ## Goes from segment to segment up to the end of the data, an end-of-file segment or one
  ## that cannot be passed.
  var at = walk.passFileHeader(src)
  var ending = dsWhole
  var isDone = false
  while not isDone and not src.isPadding(at):
    let segment = src.segmentAt(at)
    let stop = src.endOf(segment)
    if not segment.isSound:
      ending = dsDamaged
    elif segment.start > src.len:
      ending = dsCut
    elif inGlobals and segment.kind in OfPage:
      walk.faults.incl jfSegmentSkipped
    elif segment.kind in Regions and not walk.hasPage and
        (segment.len != Unknown or segment.kind in Drawn):
      refuse("a " & $segment.kind & " stands before the page information")
    elif segment.kind in Unbuilt and segment.len != Unknown:
      refuseFeature($segment.kind)
    elif segment.kind == Kind.SymbolDictionary:
      walk.decode(src, segment, stop, maxPixels, globals)
    elif stop <= src.len or segment.kind in Drawn:
      walk.take(src, segment, stop, maxPixels, globals)
    if stop > src.len:
      ending = max(ending, dsCut)
    isDone = ending != dsWhole or segment.kind == Kind.EndOfFile
    at = stop
  # What follows the end of the page takes nothing from it.
  walk.status = if walk.hasPage and walk.page.isOver: dsWhole else: ending
  walk.status = max(walk.status, walk.regionStatus)

proc readSegments(
    walk: var Walk,
    src: openArray[byte],
    maxPixels: Natural,
    globals: SymbolStore,
    inGlobals: bool,
) =
  ## Reads the data after a first walk over its headers alone: a last segment that is refused
  ## would else cost all the pixels before it. One allowance serves both walks.
  var check = Walk(isChecking: true, allowance: initAllowance(maxPixels))
  check.passSegments(src, maxPixels, globals, inGlobals)
  walk.allowance = check.allowance
  walk.passSegments(src, maxPixels, globals, inGlobals)

func image(page: Page, height: int64, status: DecodeStatus): RawImage =
  ## The page as a PDF has it, where 0 is black. What no region reached has its colour.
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
        min(page.decodedRows, height)
    ),
  )
  for i in 0 ..< min(result.samples.len, page.pixels.bits.len):
    result.samples[i] = char(not page.pixels.bits[i])

proc readGlobals*(src: openArray[byte], maxPixels: Natural): Jbig2Globals =
  ## Decodes the symbol dictionaries of a `/JBIG2Globals` stream, in arithmetic coding and
  ## without refinement. One that cannot be used is left out (`jfDictionaryLeftOut`). A region
  ## or a page is passed over (`jfSegmentSkipped`). When the data is cut or damaged, what
  ## stands before that is used, and no picture that uses it is `dsWhole`.
  ##
  ## Raises `PdfUnsupportedError`, whose `feature` is "JBIG2Decode: " and the kind, for a
  ## symbol dictionary in Huffman coding or with refinement, a pattern dictionary, a code
  ## table and a file in random-access order, before anything is decoded. Raises
  ## `PdfLimitError` when a symbol has more than `maxPixels` pixels or is higher than that,
  ## when all symbols together have more than twice as many, and when there are more than
  ## `maxPixels div 32 + 65_536` symbols. Each symbol that one dictionary takes from another
  ## counts as one more, and so do a class of heights and a run of exports; the contexts of a
  ## dictionary count as up to 1,024.
  var walk = Walk()
  walk.readSegments(src, maxPixels, SymbolStore(), inGlobals = true)
  result =
    Jbig2Globals(symbols: move walk.symbols, faults: walk.faults, status: walk.status)

func bytes*(globals: Jbig2Globals): int =
  ## About the memory that the dictionaries take.
  globals.symbols.bytes

proc jbig2Decode*(
    src: openArray[byte], maxPixels: Natural, globals = Jbig2Globals()
): Jbig2Picture =
  ## Decodes the data of a JBIG2Decode stream: a page with its generic regions and its text
  ## regions in arithmetic coding, the latter without refinement.
  ##
  ## When the page information does not tell the height, the last end of a stripe does, or a
  ## region that comes after that and ends lower (`jfHeightFromRegions`). A region is cut
  ## where it leaves the page. It is drawn whatever its page number is, unless there is a
  ## second page or the page had ended before.
  ##
  ## The status is `dsCut` when the data ends inside a segment, or a region's decoder did not
  ## stop at the marker FF AC, and `dsDamaged` when the header of a segment or of a region makes
  ## no sense, or a text region lacks a dictionary or a symbol. What follows the end of the page
  ## changes it only by a region that is drawn. `decodedRows` then counts the rows down to the
  ## last one that a region or a sound stripe reached. `certainRows` counts those above every
  ## region that is not whole, lacks a symbol or was left out: 0 when the header of one is cut,
  ## because its place is not known. Up to three zeros after the last segment are padding. A
  ## picture is as cut or damaged as its globals.
  ##
  ## A region is whole only when its decoder stopped at FF AC. A text region is whole only when,
  ## as well, the decoder was not already on that marker before its last strip: the strip is
  ## drawn and not vouched for. When the decoder did not stop at the marker, the data was cut,
  ## its encoder left the end out, or other bytes stand where the end should be, which cannot be
  ## told apart (`jfRegionCut`, perhaps cut): rows are drawn as decoded up to 3 bytes that are
  ## not there, and any row of the region may hold wrong pixels. Every one may still be right.
  ## The page shows below the rows that were drawn.
  ##
  ## The symbol dictionaries of the page are read as in `readGlobals`, and can refer to those
  ## of the globals. One that is left out changes only the faults, and the text regions that
  ## need it are left out with it.
  ##
  ## Raises `PdfUnsupportedError`, whose `feature` is "JBIG2Decode: " and the kind, for any other
  ## region, a generic one in MMR or with 12 movable pixels, a text region in Huffman coding or
  ## with refinement and what `readGlobals` raises it for, all before anything is decoded, and
  ## for a page whose height nothing tells.
  ## Raises `PdfError` when there is no page information, or a region before it, and when the
  ## page has no width or height. Raises `PdfLimitError` when the page has more than `maxPixels`
  ## pixels, or its regions and symbols more than twice as many in all, before memory is taken
  ## for them; when the symbols that text regions put on them have more than 8 times as many; and
  ## for its symbols as `readGlobals` does, where each one that a region takes from a dictionary
  ## or puts down counts as one more. What the globals cost does not count again.
  var walk = Walk(faults: globals.faults, symbols: initSymbolStore(globals.symbols))
  walk.readSegments(src, maxPixels, globals.symbols, inGlobals = false)
  if not walk.hasPage:
    refuse("there is no page information")
  let page = walk.page
  var height = page.height
  if height == Unknown:
    height = max(page.stripeRows, page.regionRows)
    if page.regionRows > page.stripeRows:
      walk.faults.incl jfHeightFromRegions
  if height == 0:
    refuseFeature("page of unknown height")
  checkRoom(page.width, height, maxPixels)
  result = Jbig2Picture(image: page.image(height, walk.status), faults: walk.faults)
  result.certainRows = int(min(page.uncertainRow, result.image.decodedRows))
  result.image.status = max(walk.status, globals.status)
