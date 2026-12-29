## The segments of JBIG2 pictures as they stand in the data: their headers, and what the
## regions and the symbol dictionaries among them begin with. Nothing is judged or decoded
## here. What the data ends before is read as zeros.

import ./[jbig2generic, jbig2symbols, jbig2text]

const
  RegionInformationBytes = 17 ## The size, the place and the operator of a region.
  Unknown* = 0xFFFF_FFFF'i64 ## A page height, or the length of a segment, not told.

type
  Kind* {.pure.} = enum ## What a segment holds. The text names it in errors.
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

  Segment* = object
    number*: int64
    kind*: Kind
    isSound*: bool ## The header can be understood.
    isIntermediate*: bool ## A region that is not for the page but for other segments.
    references*: int64 ## The number of segments that it refers to.
    referencesStart*: int64 ## Where their numbers begin.
    page*: int64 ## The number of the page that it belongs to.
    start*: int64 ## Where its data begins. Past the end of the input for a cut header.
    len*: int64 ## Bytes of data by its header, or `Unknown`.

  Region* = object ## What the segment of every kind of region begins with.
    width*, height*: int64
    x*, y*: int64 ## Where its top left corner is on the page. It can be off the page.
    operator*: int64 ## An `Operator`, if there is one of that number.

  GenericHeader* = object ## What follows in the segment of a generic region.
    isMmr*: bool
    hasMoreMovable*: bool ## 12 movable pixels in place of 4.
    coding*: GenericCoding
    start*: int64 ## Where the coded pixels begin.

  TextHeader* = object ## What follows in the segment of a text region.
    isHuffman*: bool
    isRefined*: bool ## Symbols are changed where they are put.
    coding*: TextCoding
    start*: int64 ## Where the coded instances begin.

  DictionaryHeader* = object ## The header of a symbol dictionary's segment.
    isHuffman*: bool
    isRefined*: bool ## Symbols are made from others.
    coding*: SymbolCoding
    start*: int64 ## Where the coded symbols begin.

func number*(src: openArray[byte], at: int64, bytes: int): int64 =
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

func segmentAt*(src: openArray[byte], at: int64): Segment =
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

func referencesOf*(src: openArray[byte], segment: Segment): seq[int64] =
  ## The numbers of the segments that it refers to. Its header has to be all there.
  let bytes = segment.number.referenceBytes
  result = newSeqOfCap[int64](segment.references)
  for i in 0 ..< segment.references:
    result.add src.number(segment.referencesStart + i * bytes, bytes)

func isPadding*(src: openArray[byte], at: int64): bool =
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

func regionAt*(src: openArray[byte], at: int64): Region =
  ## Reads what a region at `at` begins with. What is missing at the end of the data is 0.
  result = Region(
    width: src.number(at, 4),
    height: src.number(at + 4, 4),
    x: signed(src.number(at + 8, 4)),
    y: signed(src.number(at + 12, 4)),
    operator: src.number(at + 16, 1) and 7,
  )

func genericAt*(src: openArray[byte], at: int64): GenericHeader =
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

func textAt*(src: openArray[byte], at: int64): TextHeader =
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

func dictionaryAt*(src: openArray[byte], at: int64): DictionaryHeader =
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

func endOf*(src: openArray[byte], segment: Segment): int64 =
  ## Where the segment ends, past the end of the input for one that is cut. Only a generic
  ## region ends by itself: with a marker and the number of its rows.
  if segment.kind == Kind.GenericRegion and segment.len == Unknown:
    result = src.markerAfter(src.genericAt(segment.start).start) + 6
  else:
    result = segment.start + segment.len
