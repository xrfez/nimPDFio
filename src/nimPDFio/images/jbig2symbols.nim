## The symbol dictionaries of JBIG2 pictures in arithmetic coding: small bitmaps, as a rule
## the letters of a page, that other segments name by number.
##
## A dictionary is used only when it is whole. Its decoder has to stop at the marker FF AC,
## as that of a region does, but where a region then keeps its rows and says that they may be
## wrong, a dictionary is left out: one wrong symbol would stand in every word that has the
## letter, and look like the file's own.

import std/[options, tables]
import ../limits
import ./[jbig2arith, jbig2generic]

const
  MostInvented = 4
    ## Bytes past the end of the data that a sound dictionary can need: the decoder reads 2
    ## ahead, and an encoder may leave out a last pair that only repeats what is invented.
  LargestSide = int64(high(uint32)) ## A height or a width has 32 bits in the standard.
  EntryBytes = 64 ## About the memory of a symbol without its pixels.
  FreeEntries = 65_536
  PixelsForAnEntry = 32

type
  SymbolCoding* = object ## What the header of a symbol dictionary says.
    bitmaps*: GenericCoding ## Symbols have no predicted rows: `isPredicted` is not used.
    usesContexts*: bool
      ## The contexts of the pixels go on from the last dictionary that it refers to.
    keepsContexts*: bool ## They are kept for a dictionary that refers to this one.
    exported*, added*: int64 ## The symbols it claims to give and to hold.

  DictionaryOutcome* = enum ## What became of a symbol dictionary that was read.
    doSound ## It is used, and gives as many symbols as its header claims.
    doMended ## It gives other symbols in number than its header claims.
    doMissing ## Left out: a dictionary that it refers to is not there or was left out.
    doLeftOut ## Left out: it is cut, damaged or lacks the marker at its end.

  Allowance* = object
    ## What a run of segments may still cost. All that a few bytes can ask for much of is
    ## taken from here before it is done.
    largest: int64 ## Pixels in one symbol.
    pixels: int64 ## Still to be decoded.
    pasted: int64 ## Pixels of symbols still to be put on text regions.
    worked: int64 ## Pixels taken so far, to decode and to put on text regions.
    entries: int64
      ## Symbols, classes, runs and instances in text regions still to be read, and symbols
      ## still to be taken from dictionaries. They cost time and memory also without a pixel.

  Dictionary = object
    isUsable: bool
    symbols: seq[int] ## The places of the symbols it gives.
    keepsContexts: bool
    shape: GenericTemplate
    contexts: seq[ArithContext] ## Empty when no pixel was decoded with them.

  SymbolStore* = object
    ## The dictionaries read so far and the symbols they give. A page has one of its own
    ## beside that of its globals, which it only reads. The place of a symbol counts
    ## through the globals' symbols first.
    first: int ## The place of its first symbol.
    bitmaps: seq[Bitmap]
    dictionaries: seq[Dictionary]
    places: Table[int64, int]
      ## Those of the dictionaries, by the number of their segment.

  Decoding = object ## One dictionary while it is decoded.
    decoder: ArithDecoder
    heights, widths, runs: IntegerContexts
    contexts: seq[ArithContext]
    symbols: seq[Bitmap] ## The new ones.

func times(pixels, factor: int64): int64 =
  ## The largest number there is when the product is larger.
  result =
    if pixels > high(int64) div factor:
      high(int64)
    else:
      factor * pixels

func initAllowance*(maxPixels: Natural): Allowance =
  ## Twice `maxPixels` pixels to decode and 8 times as many to paste, and an entry for every 32
  ## pixels of `maxPixels` beside those that a picture of any size gets.
  let most = int64(maxPixels)
  result = Allowance(
    largest: most,
    pixels: most.times(2),
    pasted: most.times(8),
    entries: FreeEntries + most div PixelsForAnEntry,
  )

func worked*(allowance: Allowance): int64 {.inline.} =
  ## The pixels that were decoded, and those of symbols that were put on text regions.
  allowance.worked

func countPixels*(allowance: var Allowance, width, height: int64) =
  ## Raises `PdfLimitError` when there are fewer left. Divides, because the product of two
  ## numbers from a file can overflow.
  if width > 0:
    if height > allowance.pixels div width:
      raise limitError("maxPixels")
    allowance.pixels -= width * height
    allowance.worked += width * height

func countPasted*(allowance: var Allowance, symbol: Bitmap) =
  ## Raises `PdfLimitError` when there are fewer pixels left to paste than the symbol has.
  let pixels = int64(symbol.width) * symbol.height
  if pixels > allowance.pasted:
    raise limitError("maxPixels")
  allowance.pasted -= pixels
  allowance.worked += pixels

func countEntries*(allowance: var Allowance, count: int) =
  if count > allowance.entries:
    raise limitError("maxPixels")
  allowance.entries -= count

func checkSide(allowance: Allowance, side: int64) =
  ## Also for a symbol without pixels, whose other side is 0.
  if side > min(allowance.largest, LargestSide):
    raise limitError("maxPixels")

func countContexts(allowance: var Allowance, contexts: int) =
  ## Contexts of a byte each: 65,536 of them for a dictionary that can be of 40 bytes.
  allowance.countEntries(contexts div EntryBytes)

func refuse(message: string) {.noinline, noreturn.} =
  ## Ends a dictionary that cannot be used. `addDictionary` leaves it out.
  raise syntaxError(0, "JBIG2 symbol dictionary: " & message)

func initSymbolStore*(globals = SymbolStore()): SymbolStore =
  ## An empty one, for the segments that are read after those of `globals`.
  result = SymbolStore(first: globals.bitmaps.len)

func bytes*(store: SymbolStore): int =
  ## About the memory that it takes.
  result = 0
  for bitmap in store.bitmaps:
    result += EntryBytes + bitmap.bits.len
  for dictionary in store.dictionaries:
    result +=
      EntryBytes + dictionary.symbols.len * sizeof(int) +
      dictionary.contexts.len * sizeof(ArithContext)

func addSymbols(
    store: SymbolStore, dictionary: int, places: var seq[int], allowance: var Allowance
): bool =
  ## Adds the symbols that a dictionary gives. False when it was left out.
  allowance.countEntries(store.dictionaries[dictionary].symbols.len)
  places.add store.dictionaries[dictionary].symbols
  result = store.dictionaries[dictionary].isUsable

func gather*(
    own, globals: SymbolStore, references: openArray[int64], allowance: var Allowance
): Option[seq[int]] =
  ## The places of all symbols that the segments of these numbers give, in their order. None
  ## when one of them is not a symbol dictionary that was read before and can be used. Raises
  ## `PdfLimitError` for more symbols than are allowed.
  var places: seq[int] = @[]
  var isComplete = true
  for number in references:
    if isComplete:
      let ownPlace = own.places.getOrDefault(number, -1)
      let globalPlace = globals.places.getOrDefault(number, -1)
      isComplete =
        if ownPlace >= 0:
          own.addSymbols(ownPlace, places, allowance)
        elif globalPlace >= 0:
          globals.addSymbols(globalPlace, places, allowance)
        else:
          false
  result =
    if isComplete:
      some(places)
    else:
      none(seq[int])

func holds*(store: SymbolStore, place: int): bool =
  ## The symbol at a place that `gather` gave is in this store and not in the other one.
  result = place - store.first in 0 ..< store.bitmaps.len

func symbolAt*(store: SymbolStore, place: int): lent Bitmap =
  ## A symbol that the store holds.
  result = store.bitmaps[place - store.first]

func keptContexts(before: Dictionary, shape: GenericTemplate): seq[ArithContext] =
  ## Those that a dictionary kept, empty when they are still new.
  if not before.keepsContexts:
    refuse("the one before kept no contexts")
  if before.shape != shape:
    refuse("the contexts are of another template")
  result = before.contexts

func contextsBefore(
    own, globals: SymbolStore, references: openArray[int64], shape: GenericTemplate
): seq[ArithContext] =
  ## Those of the last dictionary referred to. All of them are there.
  if references.len == 0:
    refuse("it goes on from no other one")
  let ownPlace = own.places.getOrDefault(references[^1], -1)
  if ownPlace >= 0:
    result = own.dictionaries[ownPlace].keptContexts(shape)
  else:
    let place = globals.places.getOrDefault(references[^1], -1)
    result = globals.dictionaries[place].keptContexts(shape)

func hasEndMark(data: openArray[byte]): bool =
  ## Coded data never holds FF AC itself.
  result = false
  for i in 0 ..< data.high:
    if data[i] == 0xff and data[i + 1] == 0xac:
      return true

func checkData(s: Decoding) =
  ## What is decoded long after the end of the data is nobody's.
  if s.decoder.inventedBytes > MostInvented:
    refuse("the data has ended")

func next(
    s: var Decoding, data: openArray[byte], contexts: var IntegerContexts
): Option[int32] =
  result = s.decoder.decodeInteger(data, contexts)
  s.checkData()

func decodeSymbol(
    s: var Decoding,
    data: openArray[byte],
    width, height: int64,
    coding: GenericCoding,
    allowance: var Allowance,
) =
  ## Adds the next new symbol. One without pixels has no data, and keeps its number.
  allowance.countEntries(1)
  allowance.checkSide(width)
  if width > 0 and height > allowance.largest div width:
    raise limitError("maxPixels")
  allowance.countPixels(width, height)
  if width > 0 and height > 0 and s.contexts.len == 0:
    # Only now: they are larger than most dictionaries without a pixel.
    allowance.countContexts(contextCount(coding.shape))
    s.contexts = newSeq[ArithContext](contextCount(coding.shape))
  s.symbols.add s.decoder.decodeBitmap(
    data, s.contexts, int(width), int(height), coding
  )
  s.checkData()

func decodeSymbols(
    s: var Decoding,
    data: openArray[byte],
    coding: SymbolCoding,
    allowance: var Allowance,
) =
  ## Decodes the new symbols. Those of one height form a class. A class tells how much higher
  ## it is than the last one, and each symbol how much wider than the one before it.
  var height = 0'i64
  while s.symbols.len < coding.added:
    allowance.countEntries(1)
    let taller = s.next(data, s.heights)
    if taller.isNone:
      refuse("a class has no height")
    height += taller.get
    if height < 0:
      refuse("a height is below 0")
    allowance.checkSide(height)
    var width = 0'i64
    var wider = s.next(data, s.widths)
    while wider.isSome:
      width += wider.get
      if width < 0:
        refuse("a width is below 0")
      if s.symbols.len >= coding.added:
        refuse("there are more symbols than it claims")
      s.decodeSymbol(data, width, height, coding.bitmaps, allowance)
      wider = s.next(data, s.widths)

func decodeExports(
    s: var Decoding, data: openArray[byte], total: int, allowance: var Allowance
): seq[Slice[int]] =
  ## Which of `total` symbols the dictionary gives. Runs of those that it keeps to itself and
  ## of those that it gives take turns.
  result = @[]
  var first = 0
  var isGiven = false
  while first < total:
    allowance.countEntries(1)
    let run = s.next(data, s.runs)
    if run.isNone or run.get < 0 or run.get > total - first:
      refuse("a run of exports does not fit")
    if isGiven:
      result.add first ..< first + int(run.get)
    first += int(run.get)
    isGiven = not isGiven

func decode(
    own: var SymbolStore,
    globals: SymbolStore,
    references: openArray[int64],
    taken: seq[int],
    coding: SymbolCoding,
    data: openArray[byte],
    allowance: var Allowance,
): Dictionary =
  ## Decodes a dictionary that takes the symbols at the places `taken` from others, and
  ## stores the new ones that it gives. Raises `PdfSyntaxError` when it cannot be used; then
  ## nothing is stored.
  let shape = coding.bitmaps.shape
  for i in 0 ..< movablePixels(shape):
    if not coding.bitmaps.movable[i].canBeKnown:
      refuse("a movable pixel is not known yet when it is needed")
  # Asked first, because the numbers in foreign bytes can pass every limit, and that would
  # cost the page. Without a symbol nothing is decoded that a marker could vouch for.
  let isEmpty = taken.len == 0 and coding.added == 0
  if not isEmpty and not data.hasEndMark:
    refuse("the marker at its end is missing")
  var s = Decoding(decoder: initArithDecoder(data))
  if coding.usesContexts:
    s.contexts = own.contextsBefore(globals, references, shape)
    allowance.countContexts(s.contexts.len)
  s.decodeSymbols(data, coding, allowance)
  let runs = s.decodeExports(data, taken.len + s.symbols.len, allowance)
  if not isEmpty and not s.decoder.standsOnEndMark(data):
    refuse("the data does not end with the last run")
  result = Dictionary(isUsable: true, keepsContexts: coding.keepsContexts, shape: shape)
  if coding.keepsContexts:
    result.contexts = move s.contexts
  for run in runs:
    for i in run:
      if i < taken.len:
        result.symbols.add taken[i]
      else:
        result.symbols.add own.first + own.bitmaps.len
        own.bitmaps.add move s.symbols[i - taken.len]

func leaveOut*(own: var SymbolStore, number: int64) =
  ## Notes a dictionary that cannot be used, so that none of the same number stands in for it.
  own.places[number] = own.dictionaries.len
  own.dictionaries.add Dictionary()

func addDictionary*(
    own: var SymbolStore,
    globals: SymbolStore,
    number: int64,
    references: openArray[int64],
    coding: SymbolCoding,
    data: openArray[byte],
    allowance: var Allowance,
): DictionaryOutcome =
  ## Decodes the dictionary of segment `number` from its coded data alone and keeps it in
  ## `own`, or notes there that it was left out. Raises `PdfLimitError` when a symbol or all
  ## that is decoded passes what is allowed.
  own.leaveOut(number) # Until it is decoded: it cannot refer to itself.
  let taken = gather(own, globals, references, allowance)
  if taken.isNone:
    result = doMissing
  else:
    try:
      own.dictionaries[^1] =
        own.decode(globals, references, taken.get, coding, data, allowance)
      let given = own.dictionaries[^1].symbols.len
      result = if given == coding.exported: doSound else: doMended
    except PdfSyntaxError:
      result = doLeftOut
