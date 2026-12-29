## Gathers the letters of a drawing list into pieces, in the order of the content.
##
## Letters that touch form a piece. A blank or a gap of an em ends one. Text in the cell
## of a pattern, in a soft mask or in the drawing of a Type 3 glyph is paint, not text of
## the page, and is left out.

import std/[fenv, math, options, strbasics, tables, unicode]
import ../[geometry, limits]
import ./[list, prints, seen]

type
  TextOrder* = enum
    ## In which order the lines of a page are given. A file does not say in which one
    ## they are to be read.
    toContent
      ## As the file wrote them, by the first letter of each: columns stay whole when the
      ## file wrote them so.
    toPosition
      ## Rows from the top, each from its start: a table comes out row by row. Each angle
      ## has rows of its own, and vertical writing keeps the order of the content.

  TextRules* = object
    ## How letters become words and lines. The default suits most pages.
    order*: TextOrder
    wordGap*: float32 = 0.15
      ## A gap of this many em parts two words where no blank stands.
    keepTwice*: bool ## Gives text that is printed twice in one place twice.
    keepUnseen*: bool ## Gives words too that a clip cuts away or that lie off the page.

  TextNoteKind* = enum
    ## What the text of a page lacks or gives otherwise. `$` names it.
    tnNoText = "codes without a text, given as U+FFFD"
    tnGuessed = "letters whose text the file does not say"
    tnTwice = "letters printed twice, given once"
    tnUnseen = "words cut away or off the page, left out"
    tnUnpainted = "words that are not painted, kept"
    tnTurned = "lines at an angle, each for itself"
    tnOverprint = "lines over other text, given apart"
    tnAsSeen = "lines of right-to-left letters, given in the order seen"
    tnVertical = "letters of vertical writing, one a line"

const
  CellGap* = 1.0 ## In em. A gap this wide ends a line.
  RaisedMost = 0.6
    ## In em of the larger letter: how far a raised or lowered one may stand.
  LargerMost = 2.0
    ## Letters whose sizes differ more share no line. A drop cap would otherwise join the
    ## line it stands beside.
  RowSlack = 0.1
    ## In em of the smaller: how far the baselines of a row lie apart when the sizes
    ## differ more than that.
  StepBackSlack = 0.05 ## In em. For the rounding of a zero-wide accent's place.
  OverStart = 0.0001
    ## In em. A letter with a width this near the last one's start lies over it. A longer
    ## operator that starts there, as `16` over `1`, is other text. One letter there is that
    ## letter again. Less than the thinnest letter, so the next one still follows.
  OverlapMost = 0.2
    ## In em. Kerned letters overlap a little. A new operator that lies further over the
    ## last letter may start another word.
  CellBelow* = 0.25 ## In em. The list does not know how far a font's letters reach.
  Replacement = "\xEF\xBF\xBD" ## U+FFFD.
  FullTurn = 4 * 360 ## In quarter degrees.

type
  Frame* = object ## One direction of writing, in which letters are measured.
    along*, up*: Direction ## At a right angle.
    quarters*: int32 ## The angle in quarter degrees.
    vertical*: bool

  Extent* = object ## What letters on one baseline take up in their frame.
    start*, stop*: float32
    base*: float32 ## The baseline of the largest letter. More is higher.
    em*: float32 ## Of the largest letter along the line, which /Tz makes narrow.
    tall*: float32 ## The same em across the line.

  CodeLook = object ## What counts about a code each time it is shown.
    text: int32 ## The same number for all codes with the same text.
    isBlank, isRightToLeft, isGuessed: bool

  Show = object ## What the letters of one operator share.
    run: GlyphRun
    frame: int32
    em, tall: float32
    size: PrintSize
    window: Window
    isUnpainted: bool

  Letter = object
    at: Extent
    print: Print
    info: int32 ## Its index in the list's `glyphInfo`.
    first: int32 ## The part with the letter that it prints again.
    twice: int32 ## How many letters right behind it print it again.
    isSeen: bool

  Part* = object ## Letters that touch: a word, or a piece of one.
    span*: Extent
    first*, len*: int32 ## Its bytes in `letters`.
    noText*, guessed*, twice*: int32 ## How many of its letters the notes count.
    unpainted*, rightToLeft*, isSeen*: bool

  Piece* = object
    ## Parts that follow each other in the content with written blanks between.
    span*: Extent
    reach*: float32 ## Where it ends with the blanks behind it.
    first*, count*: int32 ## Its parts.
    frame*: int32
    next*: int32 = -1 ## The piece that follows in the line.
    blankAfter*: bool

  Pieces* = object ## The letters of a page as the content has them.
    frames*: seq[Frame] ## In the order of the content.
    letters*: string
    parts*: seq[Part]
    pieces*: seq[Piece]
    last: Extent ## The last glyph of the last piece, which may be a blank.
    looks: seq[CodeLook] ## One for each entry of the list's `glyphInfo`.
    waiting: seq[Letter] ## The word at hand, up to here, whatever operators paint it.
    held: Show ## Of the letters that wait.
    prints: Prints
    isCut*: bool ## Whether there is a letter that is not seen.
    counts*: array[TextNoteKind, int]
    work: int ## Letters gathered, for `stop`.
    rules*: TextRules
    maxBytes*: int

func bounded*(value: float64): float32 =
  ## The nearest number that is not infinite: a pen may lie as far out as float32 goes.
  const Largest = maximumPositiveValue(float32).float64
  float32(clamp(value, -Largest, Largest))

func isWide*(gap: float64, em: float32, limit: float64): bool {.inline.} =
  ## Whether a gap has that many em. Letters that touch have none, not even at size 0.
  gap > 0 and gap >= limit * em

func between*(a, b: float32): float64 {.inline.} =
  ## The way from `a` to `b`, which can be longer than a float32 holds.
  b.float64 - a.float64

func isComparable*(a, b: Extent): bool {.inline.} =
  max(a.tall, b.tall).float64 <= LargerMost * min(a.tall, b.tall)

func isLevel(a, b: Extent): bool {.inline.} =
  ## Whether letters of comparable size share a baseline, a raised one included.
  abs(between(a.base, b.base)) <= RaisedMost * max(a.tall, b.tall)

func shareRow*(a, b: Extent): bool =
  if isComparable(a, b):
    isLevel(a, b)
  else:
    abs(between(a.base, b.base)) <= RowSlack * min(a.tall, b.tall)

func incl*(span: var Extent, more: Extent) {.inline.} =
  span.start = min(span.start, more.start)
  span.stop = max(span.stop, more.stop)
  span.em = max(span.em, more.em)
  if more.tall > span.tall:
    span.base = more.base
    span.tall = more.tall

template addWithin*(target: var string, text: openArray[char], maxBytes: int) =
  if text.len > maxBytes - target.len:
    raise limitError("maxTextBytes")
  target.add text

# Pieces, in the order of the content

proc look(text: CodeText, number: int32, stop: PdfStop): CodeLook =
  result = CodeLook(
    text: number, isBlank: text.text.isSpace, isGuessed: text.source == tsGuessed
  )
  var n = 0
  for rune in text.text.runes:
    stop.checkStop(n)
    inc n
    # Hebrew to Arabic Extended-A, then the ready-made shapes of both.
    if rune.int32 in 0x0590'i32 .. 0x08FF'i32 or rune.int32 in 0xFB1D'i32 .. 0xFDFF'i32 or
        rune.int32 in 0xFE70'i32 .. 0xFEFC'i32:
      result.isRightToLeft = true
      break

func frameOf(
    p: var Pieces, known: var Table[int32, int32], run: GlyphRun, vertical: bool
): int32 =
  ## The index of the run's frame. Runs within the same quarter degree share the exact
  ## direction of the first, so that their baselines can be compared.
  let
    (a, b, c, d) =
      (run.m[0].float64, run.m[1].float64, run.m[2].float64, run.m[3].float64)
    em = hypot(a, b)
    along =
      if em > 0:
        (x: a / em, y: b / em)
      else:
        (x: 1.0, y: 0.0)
    isMirrored = a * d - b * c < 0
    quarters = floorMod(int32(round(radToDeg(arctan2(along.y, along.x)) * 4)), FullTurn)
    key = quarters * 4 + 2 * isMirrored.int32 + vertical.int32
  result = known.getOrDefault(key, -1)
  if result < 0:
    let side = if isMirrored: -1.0 else: 1.0
    result = p.frames.len.int32
    known[key] = result
    p.frames.add Frame(
      along: along,
      up: (x: -along.y * side, y: along.x * side),
      quarters: quarters,
      vertical: vertical,
    )

func follows(at, last: Extent, em: float32, wordGap: float64): bool =
  ## Whether a glyph stands where the last one ends.
  let middle = (at.start.float64 + at.stop.float64) / 2
  # An accent lies over the last letter, or has no width. A letter with a width that
  # starts where the last one does is other text over it, as `16` over `1`, and does not
  # join the piece. One such letter, the same one, is still that letter again: `isSameWord`
  # says so. What lies before the last letter goes by its place.
  not isWide(between(last.stop, at.start), em, wordGap) and
    middle >= last.start - StepBackSlack * em and
    not (
      at.stop > at.start and last.stop > last.start and
      abs(between(last.start, at.start)) <= OverStart * em
    )

func goesOn(p: Pieces, at: Extent, frame: int32): bool =
  ## Whether a glyph goes on from the last piece.
  if p.pieces.len > 0 and p.pieces[^1].frame == frame and not p.frames[frame].vertical:
    result = at.follows(p.last, max(p.pieces[^1].span.em, at.em), p.rules.wordGap)

func addBlank(p: var Pieces, at: Extent, frame: int32) =
  ## A blank counts whatever its size and height. One that stands apart is just a gap.
  if p.goesOn(at, frame):
    p.pieces[^1].blankAfter = true
    p.pieces[^1].reach = max(p.pieces[^1].reach, at.stop)
    p.last = at

func isSamePiece(p: Pieces, at: Extent, frame: int32): bool =
  ## Whether a letter belongs to the last piece. In blanks as wide as an em other text can
  ## stand, as in a form that is filled in, so they end a piece but not its line.
  if p.goesOn(at, frame):
    let span = p.pieces[^1].span
    result =
      isComparable(span, at) and isLevel(span, at) and
      not isWide(between(span.stop, at.start), max(span.em, at.em), CellGap)

func addLetter(p: var Pieces, letter: Letter, text: string, show: Show) =
  let
    at = letter.at
    first = p.letters.len.int32
  if text.len == 0:
    p.letters.addWithin(Replacement, p.maxBytes)
  else:
    p.letters.addWithin(text, p.maxBytes)
  let isSame = p.isSamePiece(at, show.frame)
  if not isSame:
    p.pieces.add Piece(
      span: at, reach: at.stop, first: p.parts.len.int32, frame: show.frame
    )
  if not isSame or p.pieces[^1].blankAfter:
    p.parts.add Part(span: at, first: first, unpainted: true)
    inc p.pieces[^1].count
  p.pieces[^1].span.incl at
  p.pieces[^1].reach = max(p.pieces[^1].reach, at.stop)
  p.pieces[^1].blankAfter = false
  p.last = at
  template part(): untyped =
    p.parts[^1]

  part.span.incl at
  part.len = p.letters.len.int32 - part.first
  part.unpainted = part.unpainted and show.isUnpainted
  part.isSeen = part.isSeen or letter.isSeen
  part.rightToLeft = part.rightToLeft or p.looks[letter.info].isRightToLeft
  part.noText += int32(text.len == 0)
  part.guessed += p.looks[letter.info].isGuessed.int32
  part.twice += letter.twice

proc isPrintedAgain(p: var Pieces, show: Show, stop: PdfStop): bool =
  ## Whether the waiting letters print a whole word again that the text has, letter for
  ## letter. Other text over it, as `16` over `10`, does not, though its `1` is there twice.
  if not p.rules.keepTwice:
    for first in p.prints.again(p.waiting[0].print, show.size, p.waiting.len):
      var n = 1'i32
      while n < p.waiting.len and
          p.prints.isAgainAt(first + n, p.waiting[n].print, show.size):
        stop.checkStop(p.work)
        inc p.work
        inc n
      if n == p.waiting.len:
        for i, letter in p.waiting.mpairs:
          letter.first = p.prints.part(first + i.int32)
        return true

proc endWord(p: var Pieces, l: DrawList, stop: PdfStop) =
  ## Adds the letters that wait, unless they are a second print.
  let show = p.held
  if p.waiting.len > 0 and p.isPrintedAgain(show, stop):
    for letter in p.waiting:
      # What is seen or painted once is, whichever print it was.
      template part(): untyped =
        p.parts[letter.first]

      part.isSeen = part.isSeen or letter.isSeen
      part.unpainted = part.unpainted and show.isUnpainted
      part.twice += 1 + letter.twice
  else:
    for i, letter in p.waiting:
      stop.checkStop(p.work)
      inc p.work
      p.addLetter(letter, l.glyphInfo[letter.info].facts.text.text, show)
      if not p.rules.keepTwice:
        let word = if i == 0: p.waiting.len else: 0
        p.prints.add(letter.print, show.size, p.parts.high.int32, word)
  p.waiting.setLen(0)

func isSameWord(p: Pieces, letter: Letter, size: PrintSize, isNewShow: bool): bool =
  ## Whether a letter goes on with the word that waits. The first letter of an operator
  ## does so only behind a letter with a width, or as that letter printed again: over it,
  ## it may start the second print of a word.
  let (at, last) = (letter.at, p.waiting[^1].at)
  # Over the last letter, the same letter is that one again, though it does not follow.
  if at.stop > at.start and last.stop > last.start and
      abs(between(last.start, at.start)) <= OverStart * at.em and
      size.isAgain(letter.print, p.waiting[^1].print):
    return true
  result = at.follows(last, at.em, p.rules.wordGap)
  if result and isNewShow and last.stop > last.start:
    result =
      between(last.stop, at.start) >= -OverlapMost * at.em or
      size.isAgain(letter.print, p.waiting[^1].print)
  elif isNewShow:
    result = false

func hold(p: var Pieces, letter: sink Letter, show: Show) =
  ## Keeps a letter until the end of its word, unless it prints the last one again, as
  ## when each letter of a bold word is printed twice before the next.
  p.isCut = p.isCut or not letter.isSeen
  # Letters without a width stand in one place, though they follow each other.
  if not p.rules.keepTwice and p.waiting.len > 0 and letter.at.stop > letter.at.start and
      show.size.isAgain(letter.print, p.waiting[^1].print):
    p.waiting[^1].isSeen = p.waiting[^1].isSeen or letter.isSeen
    inc p.waiting[^1].twice
  else:
    p.waiting.add letter

func showOf(p: Pieces, run: GlyphRun, frame: int32, window: Option[Box]): Show =
  let
    (a, b, c, d) =
      (run.m[0].float64, run.m[1].float64, run.m[2].float64, run.m[3].float64)
    em = hypot(a, b)
    tall =
      if em > 0:
        abs(a * d - b * c) / em
      else:
        hypot(c, d)
  result = Show(
    run: run,
    isUnpainted: run.mode in {3'u8, 7},
    frame: frame,
    em: bounded(em),
    tall: bounded(tall),
    window: initWindow(window, p.frames[frame].along, p.frames[frame].up),
  )
  result.size = initPrintSize(result.em, result.tall, p.frames[frame].vertical)

proc addRun(p: var Pieces, l: DrawList, show: Show, stop: PdfStop) =
  let
    run = show.run
    em = hypot(run.m[0].float64, run.m[1].float64)
    frame = p.frames[show.frame]
  if p.waiting.len > 0 and (
    p.held.frame != show.frame or p.held.em != show.em or p.held.tall != show.tall or
    p.held.isUnpainted != show.isUnpainted
  ):
    p.endWord(l, stop)
  p.held = show
  for i in run.first ..< run.first + run.count:
    stop.checkStop(p.work)
    inc p.work
    let glyph = l.glyphs[i]
    template info(): untyped =
      l.glyphInfo[glyph.info]

    var (x, y) = (glyph.x.float64, glyph.y.float64)
    if frame.vertical:
      # The pen is at the top of the letter. The origin of its line is what counts.
      x -= info.vertical.originX * run.right.x + info.vertical.originY * run.m[2]
      y -= info.vertical.originX * run.right.y + info.vertical.originY * run.m[3]
    let
      pen = x * frame.along.x + y * frame.along.y
      behind = pen + info.facts.width * em
      at = Extent(
        start: bounded(min(pen, behind)),
        stop: bounded(max(pen, behind)),
        base: bounded(x * frame.up.x + y * frame.up.y),
        em: show.em,
        tall: show.tall,
      )
      isBlank = p.looks[glyph.info].isBlank
    if isBlank:
      p.endWord(l, stop)
      p.addBlank(at, show.frame)
    else:
      let
        below = at.base - CellBelow * at.tall
        isSeen = show.window.shows(
          at.start.float64 .. at.stop.float64, below .. below + at.tall
        )
        print = show.size.initPrint(
          p.looks[glyph.info].text, show.frame, at.start, at.stop, at.base
        )
        letter = Letter(at: at, print: print, info: glyph.info, isSeen: isSeen)
      # `16` over `1` starts where that letter does, and has more letters. It is another
      # word, not an accent and not that letter printed again. One letter there is.
      if i == run.first and run.count > 1 and p.waiting.len > 0 and at.stop > at.start and
          p.waiting[^1].at.stop > p.waiting[^1].at.start and
          abs(between(p.waiting[^1].at.start, at.start)) <= OverStart * at.em:
        p.endWord(l, stop)
      if p.waiting.len > 0 and not p.isSameWord(letter, show.size, i == run.first):
        p.endWord(l, stop)
      p.hold(letter, show)

proc looksOf(l: DrawList, stop: PdfStop): seq[CodeLook] =
  var numbers: Table[string, int32]
  result = newSeqOfCap[CodeLook](l.glyphInfo.len)
  for n in 0 ..< l.glyphInfo.len:
    stop.checkStop(n)
    template text(): untyped =
      l.glyphInfo[n].facts.text

    let number = numbers.mgetOrPut(text.text, numbers.len.int32)
    result.add look(text, number, stop)

proc gather*(
    l: DrawList,
    shown: openArray[bool],
    rules: TextRules,
    page: Box,
    maxBytes: int,
    stop: PdfStop,
): Pieces =
  ## The letters of the layers that show, joined where one goes on from the last.
  # A word tells its bytes with an int32.
  result = Pieces(rules: rules, maxBytes: min(maxBytes, int32.high.int))
  result.looks = l.looksOf(stop)
  if not rules.keepTwice:
    result.prints = initPrints(l.glyphs.len)
  var
    windows = @[page.known]
      ## One for the page and one for each group around the item, whose clip is not in the
      ## clips of its items.
    known: Table[int32, int32]
  for n in 0 ..< l.items.len:
    stop.checkStop(n)
    template item(): untyped =
      l.items[n]

    case item.kind
    of dkGroupBegin:
      windows.add windows[^1].cutBy(l, item.clip)
    of dkGroupEnd:
      discard windows.pop()
    of dkGlyphs:
      if shown[item.vis.int]:
        let
          run = l.runs[item.data]
          frame = result.frameOf(known, run, l.fonts[run.font].vertical)
          window =
            if rules.keepUnseen:
              none(Box)
            else:
              windows[^1].cutBy(l, item.clip)
        result.addRun(l, result.showOf(run, frame, window), stop)
    else:
      discard
  result.endWord(l, stop)
