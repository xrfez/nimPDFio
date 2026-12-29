## The text regions of JBIG2 pictures in arithmetic coding, without refinement: the places at
## which symbols of the dictionaries are put, as a rule the letters of a page.
##
## All instances of a region are read before the first one is drawn. Only then is it known
## whether the region has as many as it claims, and which of them are its own.

import std/[bitops, options]
import ../limits
import ./[jbig2arith, jbig2generic, jbig2symbols]

const
  MostInvented = 3
    ## Bytes past the end of data without a marker up to which instances are kept, as rows of
    ## a generic region are.
  MostInventedAtMark = 2
    ## What a decoder can need when the marker is there: 10 bits at most behind the flush of
    ## the standard, on 40,000 regions. Any more are bits of instances that the region lacks.

type
  Corner* = enum
    ## The corner of a symbol that its coordinates tell, in the order of the file's numbers.
    coBottomLeft
    coTopLeft
    coBottomRight
    coTopRight

  TextCoding* = object ## What the header of a text region says.
    stripRows*: int ## 1, 2, 4 or 8 rows, or columns when it is transposed.
    corner*: Corner
    isTransposed*: bool ## The lines of text run down the page.
    operator*: Operator
      ## How a symbol is put on the region. The file has no `opReplace` here.
    isBlack*: bool ## The colour of the region before a symbol is put on it.
    gap*: int ## Is added to every distance between two symbols.
    instances*: int64 ## The number of symbols that it claims to put down.

  TextRegion* = object
    bitmap*: Bitmap
    isWhole*: bool
      ## It has as many instances as it claims, the decoder stopped behind them at the marker
      ## FF AC, and it came to the marker only in the last strip. A region that claims none is
      ## whole.
    shownRows*: int
      ## Rows from the top that are to be shown: `bitmap.height`, or those down to the lowest
      ## symbol when there are fewer instances than claimed.
    lacksSymbols*: bool ## An instance has a number that no symbol has. It is not drawn.

  Instance =
    tuple
      symbol: int ## Its place in the stores, or `NoSymbol`.
      x, y: int64 ## Where its top left pixel is on the region, or outside it.

  Reading = object ## A region while its instances are read.
    decoder: ArithDecoder
    stripSteps, starts, steps, offsets: IntegerContexts
    numbers: SymbolContexts
    strip: int64 ## The first row of the strip.
    start: int64 ## The column at which the strip begins.
    column: int64 ## The one at which the next symbol begins.
    instances: seq[Instance]
    atMark: Option[int]
      ## The instances read before the first strip that began with the decoder on the marker.
      ## The decoder has then taken the last byte of the data: what it reads from there on,
      ## the data cannot tell from a strip that the region does not have.

const NoSymbol = -1

func stop(message: string) {.noinline, noreturn.} =
  ## Ends the reading. What was read before is kept.
  raise syntaxError(0, "JBIG2 text region: " & message)

func checkData(r: Reading, data: openArray[byte]) =
  ## What is decoded long after the end of the data is nobody's.
  let most = if r.decoder.standsOnEndMark(data): MostInventedAtMark else: MostInvented
  if r.decoder.inventedBytes > most:
    stop("the data has ended")

func next(
    r: var Reading, data: openArray[byte], contexts: var IntegerContexts
): Option[int32] =
  result = r.decoder.decodeInteger(data, contexts)
  r.checkData(data)

func nextNumber(
    r: var Reading, data: openArray[byte], contexts: var IntegerContexts
): int64 =
  ## Where only the distance to a next symbol may be out of band.
  let value = r.next(data, contexts)
  if value.isNone:
    stop("a number is missing")
  result = value.get

func sizeOf(
    own, globals: SymbolStore, place: int
): tuple[width, height: int] {.inline.} =
  ## Of the symbol at a place, whichever store has it.
  if own.holds(place):
    result = (own.symbolAt(place).width, own.symbolAt(place).height)
  else:
    result = (globals.symbolAt(place).width, globals.symbolAt(place).height)

func readInstance(
    r: var Reading,
    data: openArray[byte],
    coding: TextCoding,
    symbols: openArray[int],
    own, globals: SymbolStore,
) =
  ## Reads one symbol of a strip. Rows and columns change places in a transposed region.
  var row = r.strip
  if coding.stripRows > 1:
    row += r.nextNumber(data, r.offsets)
  let number = r.decoder.decodeSymbolNumber(data, r.numbers)
  r.checkData(data)
  if number >= symbols.len:
    r.instances.add (NoSymbol, 0'i64, 0'i64)
  else:
    # Whichever corner is told, a symbol begins at the column reached, and the next distance
    # counts from its last one. The corner matters only across the strip.
    let place = symbols[number]
    let (width, height) = sizeOf(own, globals, place)
    if coding.isTransposed:
      if coding.corner in {coBottomRight, coTopRight}:
        row -= width - 1
      r.instances.add (place, row, r.column)
      r.column += height - 1
    else:
      if coding.corner in {coBottomLeft, coBottomRight}:
        row -= height - 1
      r.instances.add (place, r.column, row)
      r.column += width - 1

func readStrip(
    r: var Reading,
    data: openArray[byte],
    coding: TextCoding,
    symbols: openArray[int],
    own, globals: SymbolStore,
    allowance: var Allowance,
) =
  ## Reads the symbols of one strip, of which there is at least one, and the end of the strip.
  r.strip += r.nextNumber(data, r.stripSteps) * coding.stripRows
  r.start += r.nextNumber(data, r.starts)
  r.column = r.start
  var isOver = false
  while not isOver:
    allowance.countEntries(1)
    r.readInstance(data, coding, symbols, own, globals)
    let step = r.next(data, r.steps)
    if step.isNone:
      isOver = true
    elif r.instances.len == coding.instances:
      stop("there are more instances than it claims")
    else:
      r.column += int64(step.get) + coding.gap

func readInstances(
    data: openArray[byte],
    coding: TextCoding,
    symbols: openArray[int],
    own, globals: SymbolStore,
    allowance: var Allowance,
): tuple[instances: seq[Instance], isWhole: bool] =
  ## Those that the data holds, but not more than claimed. No sum can overflow: each number
  ## has 32 bits, and memory ends long before there are enough of them.
  let codeLength =
    if symbols.len > 1:
      fastLog2(symbols.len - 1) + 1
    else:
      0
  var r =
    Reading(decoder: initArithDecoder(data), numbers: initSymbolContexts(codeLength))
  result.isWhole = false
  try:
    # The data begins with a number of strips to go back, above the region. Every strip, the
    # first one too, then tells how far to go on from the one before (T.88 6.4.5).
    r.strip = -r.nextNumber(data, r.stripSteps) * coding.stripRows
    while r.instances.len < coding.instances:
      if r.atMark.isNone and r.decoder.standsOnEndMark(data):
        r.atMark = some(r.instances.len)
      r.readStrip(data, coding, symbols, own, globals, allowance)
    # A sound region ends on the marker, so every instance claimed beyond its own begins
    # there, and is never called whole. The price: a last strip of the region's own that is
    # so short that the decoder had the marker before it is kept, and not vouched for.
    result.isWhole = r.atMark.isNone and r.decoder.standsOnEndMark(data)
  except PdfSyntaxError:
    if r.atMark.isSome:
      # The claim is wrong, so the strips that began on the marker are taken for invented.
      r.instances.setLen(r.atMark.get)
  result.instances = move r.instances

func paste(
    bitmap: var Bitmap,
    symbol: Bitmap,
    x, y: int64,
    operator: Operator,
    allowance: var Allowance,
): int =
  ## Puts the part of a symbol that is on the bitmap there. Tells the row below its last one,
  ## or 0 when no pixel of it is on the bitmap.
  result = 0
  let first = max(y, 0)
  let stop = min(y + symbol.height, bitmap.height)
  if x < bitmap.width and x + symbol.width > 0 and first < stop:
    allowance.countPasted(symbol)
    for row in first ..< stop:
      bitmap.putRow(int(row), symbol, int(row - y), x, operator)
    result = int(stop)

func decodeText*(
    data: openArray[byte],
    width, height: Natural,
    coding: TextCoding,
    symbols: openArray[int],
    own, globals: SymbolStore,
    allowance: var Allowance,
): TextRegion =
  ## Decodes a region of `width` by `height` pixels from its coded data alone, with the symbols
  ## that `gather` found in the two stores. It takes memory for all pixels, so check the size
  ## of one from a file.
  ##
  ## When the region claims more instances than its data holds, those of the strips that began
  ## before the decoder came to the marker FF AC are drawn, or without a marker those that
  ## need no more than 3 bytes that are not there. A region that has all it claims, but whose
  ## last strip began on the marker, keeps every instance and is not whole: one instance too
  ## many reads like that. A claim that is too low is not seen: the instances behind it are
  ## not read. Raises `PdfLimitError` when more instances or more pixels of
  ## symbols are put down than allowed.
  result = TextRegion(
    bitmap: initBitmap(width, height),
    isWhole: true,
    shownRows: height,
    lacksSymbols: false,
  )
  if coding.isBlack:
    for bits in result.bitmap.bits.mitems:
      bits = 0xFF
  if coding.instances > 0:
    let read = readInstances(data, coding, symbols, own, globals, allowance)
    result.isWhole = read.isWhole
    var lowest = 0
    for (place, x, y) in read.instances:
      if place == NoSymbol:
        result.lacksSymbols = true
      else:
        let bottom =
          if own.holds(place):
            result.bitmap.paste(own.symbolAt(place), x, y, coding.operator, allowance)
          else:
            result.bitmap.paste(
              globals.symbolAt(place), x, y, coding.operator, allowance
            )
        lowest = max(lowest, bottom)
    if read.instances.len < coding.instances:
      result.shownRows = lowest
