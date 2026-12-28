## Runs alone: it measures how long many small dictionaries take.
##
## Without the module this file does not compile, and `readGlobals` refused every dictionary.
## Each check in it was also taken out alone and a proc here failed: the limits, for the
## pixels of one symbol and of all, for each side, also of a symbol without pixels, and for
## heights past 32 bits; what counts without a pixel, which is symbols, classes, runs,
## symbols taken from others and contexts, new and taken over; that a dictionary without a
## pixel has no contexts; the marker, before anything is decoded and after the last run, and
## that an empty dictionary needs none; the end of the data, from both sides; a class without
## a height, a side below 0 and a symbol too many; a run that is out of band, below 0 or too
## long; a movable pixel that is not known; contexts that were not kept, are of another
## template or of no dictionary; a dictionary that was left out, for the ones that need it and
## when an earlier one has its number; the count of exports; both refusals by name; a header
## and a segment that are cut; and what globals pass over. A symbol of width 0 that is
## 2,000,000,000 high hung without the check for pixels.
##
## The symbol dictionaries of JBIG2 (`nimPDFio/images/jbig2symbols`) as
## `nimPDFio/images/jbig2` reads them from globals and from a page. Nothing draws a symbol
## yet, so the bitmaps are taken out of the module's own values and compared one by one with
## what was encoded.

import std/[assertions, importutils, options, random, strutils, times]
import nimPDFio/[limits, objects]
import nimPDFio/images/[jbig2generic, raw]
import nimPDFio/images/jbig2 {.all.}
import nimPDFio/images/jbig2symbols {.all.}
import ./timagejbig2arith
from ./timagejbig2generic import
  Coding, Pixels, Place, UsualPlaces, bytes, contextOf, info, region

privateAccess(Jbig2Globals)
privateAccess(Walk)

type
  Letter = object
    width, height: int
    pixels: Pixels ## No rows when one of the sides is 0.

  Contexts = object ## Of the pixels, as one dictionary hands them to the next.
    pixels: EncoderContexts

  Book = object ## What was read from a run of segments.
    symbols, globals: SymbolStore
    faults: set[Jbig2Fault]
    status: DecodeStatus

const
  NoLimit = 1 shl 24
  Unknown = 0xFFFF_FFFF'i64
  UsesContexts = 0x100
  KeepsContexts = 0x200
  LeftOut = {jfDictionaryLeftOut}
  Missing = {jfSegmentMissing, jfDictionaryLeftOut}

func usual(kind: range[0 .. 3]): Coding =
  Coding(kind: kind, movable: UsualPlaces[kind])

func letter(rng: var Rand, width, height: int): Letter =
  ## Noise on the left and a pattern on the right.
  result = Letter(width: width, height: height)
  if width > 0:
    for y in 0 ..< height:
      var row: seq[int] = @[]
      for x in 0 ..< width:
        row.add(
          if x < width div 2:
            rng.rand(1)
          else:
            ord((x + y) mod 4 == 0)
        )
      result.pixels.add row

func letters(seed: int, sizes: openArray[(int, int)]): seq[Letter] =
  ## Symbols of these widths and heights.
  var rng = initRand(seed)
  result = @[]
  for (width, height) in sizes:
    result.add rng.letter(width, height)

const Sizes = [(5, 7), (9, 7), (8, 7), (1, 12), (30, 12), (17, 40)]

let word = letters(1, Sizes) ## The letters that most tests use.

type Encoding = object ## A dictionary while it is encoded.
  e: ArithEncoder
  heights, widths, runs: EncoderContexts
  height: int

proc start(): Encoding =
  Encoding(
    e: initArithEncoder(),
    heights: initIntegerContexts(),
    widths: initIntegerContexts(),
    runs: initIntegerContexts(),
  )

proc class(
    s: var Encoding,
    letters: openArray[Letter],
    height: int64,
    c: var Contexts,
    coding: Coding,
    ends = true,
) =
  ## Symbols of one height. `height` is told as the difference to the class before.
  s.e.encodeInteger(s.heights, height)
  var width = 0
  for l in letters:
    s.e.encodeInteger(s.widths, l.width - width)
    width = l.width
    for y, row in l.pixels:
      for x, pixel in row:
        s.e.encodeBit(c.pixels, l.pixels.contextOf(x, y, coding), pixel)
  if ends:
    s.e.encodeOutOfBand(s.widths)

proc finish(s: sink Encoding, runs: openArray[int]): string =
  for run in runs:
    s.e.encodeInteger(s.runs, run)
  result = ""
  for value in s.e.finish():
    result.add char(value)

func newContexts(): Contexts =
  Contexts(pixels: newSeq[EncoderContext](1 shl 16))

proc encode(
    letters: openArray[Letter], runs: openArray[int], c: var Contexts, coding = usual(0)
): string =
  ## The coded data of a dictionary. A class ends where the height changes.
  var s = start()
  var first = 0
  var height = 0
  while first < letters.len:
    var stop = first
    while stop < letters.len and letters[stop].height == letters[first].height:
      inc stop
    s.class(letters[first ..< stop], letters[first].height - height, c, coding)
    height = letters[first].height
    first = stop
  result = s.finish(runs)

proc encode(
    letters: openArray[Letter], runs: openArray[int], coding = usual(0)
): string =
  var c = newContexts()
  result = letters.encode(runs, c, coding)

func header(coding: Coding, exported, added: int64, flags = 0): string =
  result = bytes(coding.kind shl 10 or flags, 2)
  for (dx, dy) in coding.movable:
    result.add bytes(dx, 1) & bytes(dy, 1)
  result.add bytes(exported, 4) & bytes(added, 4)

func segment(
    kind: int, number: int64, data: string, references: seq[int] = @[], len = -1'i64
): string =
  ## `number` and the references have to fit in a byte.
  result = bytes(number, 4) & char(kind)
  if references.len < 5:
    result.add char(references.len shl 5)
  else:
    result.add bytes(0xE000_0000 or references.len, 4)
    result.add repeat('\0', (references.len + 8) div 8)
  for reference in references:
    result.add char(reference)
  result.add "\1" & bytes(if len < 0: data.len.int64 else: len, 4) & data

proc dictionary(number: int, letters: openArray[Letter], coding = usual(0)): string =
  ## A segment that gives all its symbols, which are new ones.
  segment(
    0,
    number,
    header(coding, letters.len, letters.len) & letters.encode([0, letters.len], coding),
  )

proc readBook(data: string, room = NoLimit): Book =
  ## As globals.
  let read = readGlobals(data.toOpenArrayByte(0, data.high), room)
  result = Book(symbols: read.symbols, faults: read.faults, status: read.status)

proc readPage(data: string, book = Book(), room = NoLimit): Book =
  ## As a page whose globals are the book.
  var walk = Walk(symbols: initSymbolStore(book.symbols))
  walk.readSegments(data.toOpenArrayByte(0, data.high), room, book.symbols, false)
  result = Book(
    symbols: walk.symbols,
    globals: book.symbols,
    faults: walk.faults,
    status: walk.status,
  )

proc decode(data: string, room = NoLimit, globals = ""): Jbig2Picture =
  jbig2Decode(
    data.toOpenArrayByte(0, data.high),
    room,
    readGlobals(globals.toOpenArrayByte(0, globals.high), room),
  )

func toLetter(bitmap: Bitmap): Letter =
  result = Letter(width: bitmap.width, height: bitmap.height)
  if bitmap.width > 0:
    for y in 0 ..< bitmap.height:
      var row: seq[int] = @[]
      for x in 0 ..< bitmap.width:
        row.add int(bitmap.bits[y * bitmap.rowBytes + x div 8] shr (7 - x mod 8) and 1)
      result.pixels.add row

proc given(book: Book, number: int64): Option[seq[Letter]] =
  ## The symbols that a dictionary gives.
  var allowance = initAllowance(NoLimit)
  let places = gather(book.symbols, book.globals, [number], allowance)
  if places.isNone:
    result = none(seq[Letter])
  else:
    var found: seq[Letter] = @[]
    for place in places.get:
      doAssert book.symbols.holds(place) != book.globals.holds(place)
      if book.globals.holds(place):
        found.add book.globals.symbolAt(place).toLetter
      else:
        found.add book.symbols.symbolAt(place).toLetter
    result = some(found)

proc check(
    book: Book,
    number: int64,
    expected: openArray[Letter],
    faults: set[Jbig2Fault] = {},
    what = "",
    status = dsWhole,
) =
  let found = book.given(number)
  doAssert found.isSome, what & ": the dictionary is left out"
  doAssert found.get.len == expected.len, what & ": " & $found.get.len & " symbols"
  for i, l in expected:
    doAssert found.get[i] == l, what & ": symbol " & $i & " differs"
  doAssert book.faults == faults, what & ": " & $book.faults
  doAssert book.status == status, what & ": " & $book.status

proc checkLeftOut(
    book: Book, number: int64, faults = LeftOut, what = "", status = dsWhole
) =
  doAssert book.given(number).isNone, what & ": the dictionary is used"
  doAssert book.faults == faults, what & ": " & $book.faults
  doAssert book.status == status, what & ": " & $book.status

template errorOf(body: untyped): ref PdfError =
  block:
    var error: ref PdfError = nil
    try:
      discard body
    except PdfError as e:
      error = e
    doAssert error != nil, "nothing was raised"
    error

template lacks(what: string, body: untyped) =
  let error = errorOf(body)
  doAssert error of PdfUnsupportedError, error.msg
  doAssert (ref PdfUnsupportedError)(error).feature == "JBIG2Decode: " & what, error.msg

template passesLimit(body: untyped) =
  let error = errorOf(body)
  doAssert error of PdfLimitError, error.msg
  doAssert (ref PdfLimitError)(error).limit == "maxPixels"

proc scannedBook() =
  ## The globals of a book, and pages of it that have more letters of their own.
  let book = dictionary(1, word).readBook
  book.check(1, word)
  let more = letters(2, [(3, 3), (12, 9)])
  let page = info(16, 8) & dictionary(2, more)
  let read = page.readPage(book)
  read.check(2, more)
  read.check(1, word)
  # A page's own number stands before the same one in the globals.
  (info(16, 8) & dictionary(1, more)).readPage(book).check(1, more)
  # Two pages of one value, and a picture that says nothing against it.
  for _ in 1 .. 2:
    let picture = page.decode(globals = dictionary(1, word))
    doAssert picture.faults == {} and picture.image.status == dsWhole
    doAssert picture.certainRows == 8

proc everyTemplate() =
  ## Also with the movable pixels in odd places, most of them outside the small bitmaps.
  for kind in 0 .. 3:
    dictionary(1, word, usual(kind)).readBook.check(1, word, what = "template " & $kind)
    for (dx, dy) in [(-1, 0), (-128, 0), (127, -1), (-128, -128), (0, -1), (-9, -5)]:
      var coding = usual(kind)
      for place in coding.movable.mitems:
        place = (dx, dy)
      dictionary(1, word, coding).readBook.check(1, word, what = $(kind, dx, dy))
  # Rows that are the one above again: a symbol has no bit that would tell so.
  var bars = Letter(width: 20, height: 30)
  for _ in 1 .. 30:
    bars.pixels.add @[1, 1, 0, 0, 0, 1, 1, 0, 0, 0, 1, 1, 0, 0, 0, 1, 1, 0, 0, 0]
  for kind in 0 .. 3:
    dictionary(1, [bars], usual(kind)).readBook.check(1, [bars])

proc unknownPixels() =
  ## A movable pixel that is decoded only after it is needed.
  for kind in 0 .. 3:
    for i in 0 ..< UsualPlaces[kind].len:
      for place in [(0, 0), (1, 0), (-1, 1)]:
        var coding = usual(kind)
        coding.movable[i] = place
        let data = header(coding, 6, 6) & word.encode([0, 6], usual(kind))
        segment(0, 1, data).readBook.checkLeftOut(1, what = $(kind, i, place))

proc exports() =
  ## New symbols and those of two others, with some kept back.
  let (first, second, third) =
    (word, letters(3, [(4, 4), (6, 4)]), letters(4, [(2, 5), (7, 6), (7, 7)]))
  let base = dictionary(1, first) & dictionary(2, second)
  let all = second & first & third
  proc taking(runs: openArray[int], count: int, references = @[2, 1]): string =
    base & segment(0, 3, header(usual(0), count, 3) & third.encode(runs), references)

  taking([0, 11], 11).readBook.check(3, all)
  taking([1, 3, 4, 2, 1], 5).readBook.check(3, all[1 .. 3] & all[8 .. 9])
  taking([11], 0).readBook.check(3, [])
  taking([0, 1, 0, 1, 0, 0, 9], 2).readBook.check(3, all[0 .. 1])
  taking([0, 11], 11).readPage.check(3, all)
  taking([0, 5], 5, @[2]).readBook.check(3, second & third)
  # The same one twice, and more references than the short count holds.
  taking([0, 7], 7, @[2, 2]).readBook.check(3, second & second & third)
  let six = taking([0, 15], 15, @[2, 2, 2, 2, 2, 2])
  six.readBook.check(3, second & second & second & second & second & second & third)
  # From the globals, from the page and through one that only hands on.
  let handing =
    segment(0, 4, header(usual(0), 9, 0) & newSeq[Letter]().encode([1, 9, 1]), @[3])
  let read = (
    segment(0, 3, header(usual(0), 11, 3) & third.encode([0, 11]), @[2, 1]) & handing
  ).readPage(base.readBook)
  read.check(3, all)
  read.check(4, all[1 .. 9])

proc wrongRuns() =
  for runs in [@[0, 7], @[7], @[3, 4], @[-1, 7], @[0, 5], @[6 + 1, -1], @[0, 5, -1, 2]]:
    segment(0, 1, header(usual(0), 6, 6) & word.encode(runs)).readBook.checkLeftOut(
      1, what = $runs
    )
  # A run that is out of band.
  var s = start()
  var c = newContexts()
  s.class(word[0 .. 2], 7, c, usual(0))
  s.e.encodeOutOfBand(s.runs)
  s.e.encodeInteger(s.runs, 3)
  segment(0, 1, header(usual(0), 3, 3) & s.finish([])).readBook.checkLeftOut(1)

proc exportsClaimed() =
  ## The flags count, whatever the header claims.
  for claimed in [0'i64, 1, 3, 5, 6, 4_000_000_000, Unknown]:
    segment(0, 1, header(usual(0), claimed, 6) & word.encode([1, 4, 1])).readBook.check(
      1, word[1 .. 4], {jfCountMended}, $claimed
    )

proc symbolsClaimed() =
  ## Four billion with data for four, and other counts that the data does not have.
  let four = word[0 .. 3]
  for claimed in [5'i64, 6, 100, 65_536, 4_000_000_000, Unknown]:
    for kind in 0 .. 3:
      let data =
        header(usual(kind), claimed, claimed) & four.encode([0, 4], usual(kind))
      let read = (segment(0, 1, data) & dictionary(2, word)).readBook
      read.checkLeftOut(1, what = $claimed)
      read.check(2, word, LeftOut)
  # By its header this one is empty. Its data is not looked at.
  segment(0, 1, header(usual(0), 4, 0) & four.encode([0, 4])).readBook.check(
    1, [], {jfCountMended}
  )
  for claimed in 1 .. 3:
    segment(0, 1, header(usual(0), 4, claimed) & four.encode([0, 4])).readBook
      .checkLeftOut(1, what = $claimed)

  # One more in a class, and exports that fit all of them.
  segment(0, 1, header(usual(0), 3, 2) & word[0 .. 2].encode([0, 3])).readBook
    .checkLeftOut(1, what = "two of three")
  # What is coded after the last run belongs to symbols that nobody told of.
  segment(0, 1, header(usual(0), 4, 4) & four.encode([0, 4, 900, 80, 7000, 5, 600])).readBook
    .checkLeftOut(1, what = "more data")

proc emptySymbols() =
  ## They keep their numbers, and a class may have none.
  let odd = letters(5, [(0, 0), (4, 0), (0, 6), (5, 6), (0, 6), (0, 0), (7, 3)])
  dictionary(1, odd).readBook.check(1, odd)
  dictionary(1, odd[0 .. 2]).readBook.check(1, odd[0 .. 2])
  var s = start()
  var c = newContexts()
  s.class([], 7, c, usual(0))
  s.class(word[0 .. 2], 0, c, usual(0))
  s.class([], 100, c, usual(0))
  s.class([], -95, c, usual(0))
  s.class(word[3 .. 3], 0, c, usual(0))
  segment(0, 1, header(usual(0), 4, 4) & s.finish([0, 4])).readBook.check(
    1, word[0 .. 3]
  )
  # Without a symbol there is nothing that a marker could vouch for.
  for data in ["", "\0", newSeq[Letter]().encode([])]:
    segment(0, 1, header(usual(0), 0, 0) & data).readBook.check(1, [])

proc wrongSizes() =
  ## A class without a height or below 0, a width below 0, a number that no picture needs,
  ## and a class that does not end.
  proc read(s: sink Encoding, count: int): Book =
    segment(0, 1, header(usual(0), count, count) & s.finish([0, count])).readBook

  var c = newContexts()
  var s = start()
  s.e.encodeOutOfBand(s.heights)
  s.class(word[0 .. 2], 7, c, usual(0))
  s.read(3).checkLeftOut(1, what = "no height")
  s = start()
  s.class([], -1, c, usual(0))
  s.class([Letter()], 1, c, usual(0))
  s.read(1).checkLeftOut(1, what = "a height of -1")
  s = start()
  s.class([Letter(width: -1), Letter()], 0, c, usual(0))
  s.read(2).checkLeftOut(1, what = "a width of -1")
  for size in [4_000_000_000'i64, -4_000_000_000]:
    s = start()
    s.class([Letter()], size, c, usual(0))
    s.read(1).checkLeftOut(1, what = $size)
  s = start()
  c = newContexts()
  s.class(word[0 .. 2], 7, c, usual(0), ends = false)
  s.read(3).checkLeftOut(1, what = "a class without an end")

proc cutData() =
  ## At every byte: the length of the segment agrees, or the input ends there.
  let whole = header(usual(1), 6, 6) & word.encode([0, 6], usual(1))
  doAssert whole.endsWith("\xff\xac")
  for stop in 0 ..< whole.len:
    let read = (segment(0, 1, whole[0 ..< stop]) & dictionary(2, word)).readBook
    read.checkLeftOut(1, what = "cut at " & $stop)
    read.check(2, word, LeftOut)
    # Zeros of a file that was not written to its end.
    let zeros = whole[0 ..< stop] & repeat('\0', whole.len - stop)
    if stop > 14:
      segment(0, 1, zeros).readBook.checkLeftOut(1, what = "zeros from " & $stop)
  let data = segment(0, 1, whole)
  for stop in data.len - whole.len ..< data.len:
    data[0 ..< stop].readBook.checkLeftOut(1, what = "ends at " & $stop, status = dsCut)
    (info(16, 8) & data[0 ..< stop]).readPage.checkLeftOut(1, status = dsCut)
  segment(0, 1, whole, len = Unknown).readBook.checkLeftOut(1, status = dsCut)
  # What follows the marker is nobody's.
  segment(0, 1, whole & "\0\0").readBook.check(1, word)
  # A page that no region draws on is whole without the dictionary.
  let picture = (info(16, 8) & segment(0, 1, whole[0 ..< ^2])).decode
  doAssert picture.faults == LeftOut and picture.image.status == dsWhole
  doAssert picture.certainRows == 8

proc missingOnes() =
  ## What a dictionary refers to is absent, left out, of another kind, later or itself.
  let needing = segment(0, 5, header(usual(0), 6, 6) & word.encode([6, 6]), @[3])
  let bad = segment(0, 3, header(usual(0), 6, 6) & word.encode([0, 6])[0 ..< ^2])
  let itself = segment(0, 3, header(usual(0), 6, 6) & word.encode([0, 6]), @[3])
  for (what, before, after) in [
    ("absent", "", ""),
    ("left out", bad, ""),
    ("extension", segment(62, 3, "a"), ""),
    ("later", "", dictionary(3, word)),
    ("itself", itself, ""),
  ]:
    (before & needing & after).readBook.checkLeftOut(5, Missing, what)
    (before & needing & after).readPage.checkLeftOut(5, Missing, what)
    needing.readPage(before.readBook).checkLeftOut(5, Missing, what)
  itself.readBook.checkLeftOut(3, Missing)
  # One of two is there. Those that need the one left out are left out too.
  let two = segment(0, 5, header(usual(0), 6, 6) & word.encode([0, 6]), @[1, 3])
  let next = segment(0, 6, header(usual(0), 6, 6) & word.encode([0, 6]), @[5])
  let read = (dictionary(1, word) & two & next).readBook
  read.checkLeftOut(5, Missing)
  read.checkLeftOut(6, Missing)
  read.check(1, word, Missing)
  # One that was left out is not found under the same number in the globals, or before.
  let book = dictionary(3, word).readBook
  needing.readPage(book).check(5, word)
  (bad & needing).readPage(book).checkLeftOut(5, Missing)
  (dictionary(3, word) & bad & needing).readBook.checkLeftOut(5, Missing)
  (dictionary(3, word) & itself).readBook.checkLeftOut(3, Missing)
  (dictionary(3, word) & segment(0, 3, "short") & needing).readBook.checkLeftOut(
    5, Missing
  )
  let cut = (dictionary(3, word) & dictionary(3, word)[0 ..< ^1]).readBook
  cut.checkLeftOut(3, status = dsCut)

proc keptContexts() =
  for kind in 0 .. 3:
    let coding = usual(kind)
    let more = letters(6, [(11, 8), (13, 8), (13, 9)])
    var c = newContexts()
    let kept = segment(
      0, 1, header(coding, 6, 6, KeepsContexts) & word.encode([0, 6], c, coding)
    )
    let middle = c
    let follower = segment(
      0,
      2,
      header(coding, 3, 3, UsesContexts or KeepsContexts) &
        more.encode([6, 3], c, coding),
      @[1],
    )
    let last = segment(
      0, 3, header(coding, 3, 3, UsesContexts) & more.encode([3, 3], c, coding), @[2]
    )
    let read = (kept & follower & last).readBook
    read.check(1, word)
    read.check(2, more)
    read.check(3, more)
    # A page goes on from the globals, and leaves them as they were.
    let book = kept.readBook
    for _ in 1 .. 2:
      (follower & last).readPage(book).check(3, more)
    # The last one that is referred to counts.
    c = middle
    let two = segment(
      0,
      4,
      header(coding, 3, 3, UsesContexts) & more.encode([12, 3], c, coding),
      @[5, 1],
    )
    (kept & dictionary(5, word, coding) & two).readBook.check(4, more)
    # Contexts that no pixel was decoded with are new ones.
    let nothing = segment(0, 1, header(coding, 0, 0, KeepsContexts))
    let fresh = segment(
      0, 2, header(coding, 6, 6, UsesContexts) & word.encode([0, 6], coding), @[1]
    )
    (nothing & fresh).readBook.check(2, word)

proc contextsThatDoNotFit() =
  for before in 0 .. 3:
    var c = newContexts()
    let kept = segment(
      0,
      1,
      header(usual(before), 6, 6, KeepsContexts) & word.encode([0, 6], c, usual(before)),
    )
    for kind in 0 .. 3:
      if kind != before:
        # The coded data is sound but for the template.
        let odd = segment(
          0,
          2,
          header(usual(kind), 6, 6, UsesContexts) & word.encode([6, 6], usual(kind)),
          @[1],
        )
        (kept & odd).readBook.checkLeftOut(2, what = $(before, kind))
        let empty = segment(0, 1, header(usual(before), 0, 0, KeepsContexts))
        let new = segment(
          0,
          2,
          header(usual(kind), 6, 6, UsesContexts) & word.encode([0, 6], usual(kind)),
          @[1],
        )
        (empty & new).readBook.checkLeftOut(2, what = "new " & $(before, kind))
  let going = header(usual(0), 6, 6, UsesContexts)
  # From one that kept none, and from none.
  (dictionary(1, []) & segment(0, 2, going & word.encode([0, 6]), @[1])).readBook.checkLeftOut(
    2
  )
  segment(0, 2, going & word.encode([0, 6])).readBook.checkLeftOut(2)

proc limits() =
  proc read(classes: openArray[(int64, int)], count: int, room: int): Book =
    ## Classes by how much higher they are and the width of their one symbol. No pixel is
    ## coded.
    var s = start()
    var c = newContexts()
    for (height, width) in classes:
      s.class([Letter(width: width)], height, c, usual(0))
    result = segment(0, 1, header(usual(0), count, count) & s.finish([0, count]))
      .readBook(room)

  for width in [0, 1, 100]:
    passesLimit read([(2_000_000_000'i64, width)], 1, NoLimit)
  # The heights add up to more than 32 bits hold.
  let taller = (2_000_000_000'i64, 0)
  passesLimit read([taller, taller, taller], 3, high(int))
  passesLimit read([(1'i64, 2_000_000_000)], 1, NoLimit)
  passesLimit read([(0'i64, 2_000_000_000)], 1, NoLimit)
  passesLimit read([(5000'i64, 5000)], 1, NoLimit)
  # One symbol, and all together twice as many pixels.
  let small = letters(7, [(10, 10), (10, 10), (1, 1), (10, 10)])
  dictionary(1, small[0 .. 1]).readBook(100).check(1, small[0 .. 1])
  passesLimit dictionary(1, small[0 .. 0]).readBook(99)
  passesLimit dictionary(1, small[0 .. 2]).readBook(100)
  passesLimit (dictionary(1, small[0 .. 1]) & dictionary(2, small[2 .. 2])).readBook(
    100
  )
  # A page begins anew, and its regions count with its symbols.
  let book = dictionary(1, small[0 .. 1]).readBook(100)
  let page = info(10, 10) & dictionary(2, small[0 .. 0])
  let drawn = segment(38, 3, small[0].pixels.region(usual(0)))
  (page & drawn).readPage(book, 100).check(2, small[0 .. 0])
  passesLimit (page & drawn & drawn).readPage(book, 100)
  passesLimit (page & dictionary(3, small[0 .. 1])).readPage(book, 100)

proc manyFromFew() =
  ## Little data that asks for much without a pixel, or for the memory of contexts.
  let kept = segment(
    0, 1, header(usual(0), 1, 1, KeepsContexts) & letters(1, [(1, 1)]).encode([0, 1])
  )
  kept.repeat(60).readBook(1000).check(1, letters(1, [(1, 1)]))
  passesLimit kept.repeat(70).readBook(1000)
  # Contexts that are only handed on are as many. A dictionary without a pixel has none.
  # The first one is told of a symbol, and gives none.
  let goesOn =
    header(usual(0), 0, 0, UsesContexts or KeepsContexts) & newSeq[Letter]().encode([1])
  let handing = segment(0, 2, goesOn, @[1]) & segment(0, 1, goesOn, @[2])
  (kept & handing.repeat(15)).readBook(1000).check(1, [])
  passesLimit (kept & handing.repeat(35)).readBook(1000)
  dictionary(1, [Letter()]).repeat(70).readBook(1).check(1, [Letter()])
  # Each one takes all symbols of the one before twice.
  var doubling = dictionary(0, word)
  for i in 1 .. 14:
    doubling.add segment(
      0,
      i,
      header(usual(0), 0, 0) & newSeq[Letter]().encode([0, 6 shl i]),
      @[i - 1, i - 1],
    )
  passesLimit doubling.readBook(1000)
  # Symbols, classes and runs of nothing.
  var s = start()
  var c = newContexts()
  s.class(newSeq[Letter](70_000), 0, c, usual(0))
  let symbols = segment(0, 1, header(usual(0), 70_000, 70_000) & s.finish([0, 70_000]))
  doAssert symbols.len < 200
  symbols.readBook.check(1, newSeq[Letter](70_000))
  passesLimit symbols.readBook(1)
  s = start()
  for _ in 1 .. 70_000:
    s.class([], 0, c, usual(0))
  s.class([Letter()], 0, c, usual(0))
  let classes = segment(0, 1, header(usual(0), 1, 1) & s.finish([0, 1]))
  classes.readBook.check(1, [Letter()])
  passesLimit classes.readBook(1)
  let runs =
    segment(0, 1, header(usual(0), 1, 1) & [Letter()].encode(newSeq[int](70_001) & 1))
  runs.readBook.check(1, [Letter()])
  passesLimit runs.readBook(1)

proc otherSegmentsInGlobals() =
  ## A region or a page there is passed over, and the dictionary behind it read.
  let mark = letters(8, [(16, 8)])[0].pixels.region(usual(0))
  for odd in [
    info(16, 8),
    segment(38, 9, mark),
    segment(36, 9, mark),
    segment(6, 9, "text"),
    segment(22, 9, "halftone"),
    segment(42, 9, "refined"),
    segment(49, 9, ""),
    segment(50, 9, "\0\0\0\7"),
    info(0, 0),
    segment(38, 9, mark & "\0\0\0\x08", len = Unknown),
  ]:
    (odd & dictionary(1, word)).readBook.check(1, word, {jfSegmentSkipped})
    (dictionary(1, word) & odd).readBook.check(1, word, {jfSegmentSkipped})
    let picture = info(16, 8).decode(globals = odd)
    doAssert picture.faults == {jfSegmentSkipped}
    doAssert picture.image.samples == repeat('\xff', 16)
    doAssert picture.image.status == dsWhole

proc refusedByName() =
  for flags in [1, 3]:
    let huffman = segment(0, 1, bytes(flags, 2) & repeat('\0', 30))
    lacks("symbol dictionary in Huffman coding", huffman.readBook)
    lacks("symbol dictionary in Huffman coding", (info(16, 8) & huffman).decode)
  let refined = segment(0, 1, bytes(2, 2) & repeat('\0', 30))
  lacks("symbol dictionary with refinement", refined.readBook)
  lacks("symbol dictionary with refinement", (info(16, 8) & refined).decode)
  let text = segment(6, 2, "text", @[1])
  lacks("text region", (info(16, 8) & text).decode(globals = dictionary(1, word)))
  lacks("text region", (info(16, 8) & dictionary(1, word) & text).decode)

proc smallDictionaries(count: int) =
  ## The decoder reaches the marker of every one, however little data there is.
  var rng = initRand(9)
  for i in 1 .. count:
    var some: seq[Letter] = @[]
    let largest = rng.sample([1, 4, 20])
    for _ in 0 .. rng.rand(4):
      some.add rng.letter(rng.rand(largest), rng.rand(largest))
    let coding = usual(rng.rand(3))
    let first = rng.rand(some.high)
    let data =
      header(coding, some.len - first, some.len) &
      some.encode([first, some.len - first], coding)
    segment(0, 1, data).readBook.check(1, some[first .. ^1], what = "number " & $i)

proc manyDictionaries(count: int): float =
  ## The seconds for dictionaries of no symbols, each of which refers to the one before.
  var data = ""
  for i in 1 .. count:
    data.add bytes(i, 4) & "\0\x20" &
      bytes(
        i - 1,
        if i <= 256:
          1
        elif i <= 65_536:
          2
        else:
          4,
      ) & "\1" & bytes(18, 4) &
      header(usual(0), 0, 0, KeepsContexts or (if i > 2: UsesContexts else: 0))
  data = segment(0, 0, header(usual(0), 0, 0, KeepsContexts)) & data
  let started = cpuTime()
  let read = data.readBook(1)
  result = cpuTime() - started
  read.check(count, [])

when isMainModule:
  scannedBook()
  everyTemplate()
  unknownPixels()
  exports()
  wrongRuns()
  exportsClaimed()
  symbolsClaimed()
  emptySymbols()
  wrongSizes()
  cutData()
  missingOnes()
  keptContexts()
  contextsThatDoNotFit()
  limits()
  manyFromFew()
  otherSegmentsInGlobals()
  refusedByName()
  smallDictionaries(when defined(release): 20_000 else: 300)
  let seconds = manyDictionaries(100_000)
  doAssert seconds < 10, "100,000 empty dictionaries took " & $seconds & " s"
  when defined(release):
    echo "a million empty dictionaries: ", manyDictionaries(1_000_000), " s"
    var sizes: seq[(int, int)] = @[]
    for _ in 1 .. 1000:
      sizes.add (30, 40)
    let book = dictionary(1, letters(10, sizes))
    var least = 1e9
    for _ in 1 .. 20:
      let started = cpuTime()
      discard book.readBook
      least = min(least, cpuTime() - started)
    echo "1,000 symbols of 30 by 40: ", least * 1000, " ms, ", book.len, " bytes"
