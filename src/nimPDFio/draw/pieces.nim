## Gathers the letters of a drawing list into pieces, in the order of the content.
##
## Letters that touch form a piece. A blank or a gap of an em ends one. Text in the cell
## of a pattern, in a soft mask or in the drawing of a Type 3 glyph is paint, not text of
## the page, and is left out.

import std/[fenv, hashes, math, options, strbasics, tables, unicode]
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
    tnSkipped =
      "texts or streams that could not be read, left out, also in a layer that is switched off"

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
  OverlapMost* = 0.2
    ## In em. Kerned letters overlap a little. A letter that lies further over the last
    ## one is other text, unless one of the two is an accent.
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
    isAccent: bool ## An accent by itself, which a file sets over a letter.
    takesAccent: bool ## One letter of an alphabet. An accent on a digit is other text.

  Show = object ## What the letters of one operator share.
    run: GlyphRun
    frame: int32
    em, tall: float32
    window: Window
    isUnpainted: bool

  Letter = object ## One glyph as it is shown, a blank too.
    at: Extent
    look: CodeLook
    isSeen: bool
    hasAccent: bool ## An accent stands on it. A second one is other text.

  TextBehind = object ## A text that marks put behind their letters.
    text: string
    look: CodeLook

  Covered = object
    ## The letters of the mark at hand, for which one text is given in their place.
    actual: int32 = -1 ## Index in `actuals` of the list, -1 for none.
    frame: int32 = -1 ## Of the first letter, -1 before it.
    at: Extent ## What the letters on the line of the first take up.
    isSeen: bool
    isUnpainted: bool = true

  Relation = enum ## What a glyph is to the one before it in the content.
    rNext ## It stands where that one ends, or up to `OverlapMost` before.
    rAccent ## One of the two is an accent on the other, or has no width.
    rAgain ## The same letter in the same place, where a second print starts.
    rOver ## Other text that lies over it.
    rApart ## Behind a gap of a word, or before it.

  Edge* = object ## The raw extent shared by the text of one code or /ActualText.
    start*, stop*: float32 ## Along the writing frame.
    bytes*: int32 ## Its byte count in the joined text.

  MatchCursor* = object
    ## Remembers the current word's extent and the next span to check between hits.
    wordAfter*: int ## Zero until the first word.
    edge*, byte*: int
    left*, right*: float32

  Part* = object ## Letters that touch: a word, or a piece of one.
    span*: Extent
    first*, len*: int32 ## Its bytes in `letters`.
    edgeFirst*: int32 ## Index of its first code in `edges`.
    letters: int32 ## How many codes these are.
    noText*, guessed*, twice*: int32 ## How many of its letters the notes count.
    unpainted*, rightToLeft*, isSeen*: bool
    isLeftOut*: bool ## It is a second print or not seen. `dropLeftOut` takes it away.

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
    edges*: seq[Edge] ## One span per code or /ActualText replacement.
    parts*: seq[Part]
    pieces*: seq[Piece]
    last: Letter
      ## The last glyph of the last piece, which may be a blank. Of a letter and its accent
      ## it is the letter, as the next one stands behind that.
    looks: seq[CodeLook] ## One for each entry of the list's `glyphInfo`.
    numbers: Table[string, int32] ## The `text` of a `CodeLook` for each text.
    behind: seq[TextBehind]
    behindAt: Table[int32, int]
      ## The index in `behind` by the first character in the list, as many marks can share
      ## a long text.
    covered: Covered
    isCut*: bool ## Whether there is a letter that is not seen.
    counts*: array[TextNoteKind, int]
    work: int ## Letters gathered and compared, for `stop`.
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
  ## Whether the letters of one are at most twice as large as those of the other.
  max(a.tall, b.tall).float64 <= LargerMost * min(a.tall, b.tall)

func isLevel(a, b: Extent): bool {.inline.} =
  ## Whether letters of comparable size share a baseline, a raised one included.
  abs(between(a.base, b.base)) <= RaisedMost * max(a.tall, b.tall)

func shareRow*(a, b: Extent): bool =
  ## Whether two stand on one row. Letters of comparable size may be raised by up to
  ## 0.6 em of the larger, others only by 0.1 em of the smaller.
  if isComparable(a, b):
    isLevel(a, b)
  else:
    abs(between(a.base, b.base)) <= RowSlack * min(a.tall, b.tall)

func incl*(span: var Extent, more: Extent) {.inline.} =
  ## Widens `span` to take in `more`, with the larger em. The baseline and the height are
  ## those of the taller of the two, of `span` when they are as tall.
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

func isAccent(text: string): bool =
  ## Whether a text is one accent, as the fonts of TeX have it to be set over a letter, or
  ## one combining mark.
  if text.len in 1 .. 2 and text.runeLen == 1:
    let rune = text.runeAt(0).int32
    result =
      rune in [0x5E'i32, 0x60, 0x7E, 0xA8, 0xAF, 0xB4, 0xB8] or
      rune in 0x02C6'i32 .. 0x02DD'i32 or rune in 0x0300'i32 .. 0x036F'i32

func isLetter(text: string): bool =
  text.len in 1 .. 4 and text.runeLen == 1 and text.runeAt(0).isAlpha

func nextRune*(text: string, i: var int): Rune =
  ## The character at `i`, which moves behind it. A byte that is no UTF-8 is U+FFFD.
  let size = min(text.runeLenAt(i), text.len - i)
  if size == 1 and text[i] < '\x80' or
      size > 1 and validateUtf8(text.toOpenArray(i, i + size - 1)) < 0:
    fastRuneAt(text, i, result)
  else:
    result = Rune(0xFFFD)
    inc i

proc look(text: CodeText, number: int32, stop: PdfStop): CodeLook =
  result = CodeLook(
    text: number,
    isBlank: text.text.isSpace,
    isGuessed: text.source == tsGuessed,
    isAccent: text.text.isAccent,
    takesAccent: text.text.isLetter,
  )
  var i, runes = 0
  while i < text.text.len:
    stop.checkStop(runes)
    inc runes
    let rune = text.text.nextRune(i)
    # Hebrew to Arabic Extended-A, then the ready-made shapes of both.
    if rune.int32 in 0x0590'i32 .. 0x08FF'i32 or rune.int32 in 0xFB1D'i32 .. 0xFDFF'i32 or
        rune.int32 in 0xFE70'i32 .. 0xFEFC'i32:
      result.isRightToLeft = true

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

func hasWidth(at: Extent): bool {.inline.} =
  at.stop > at.start

func middle(at: Extent): float64 {.inline.} =
  (at.start.float64 + at.stop.float64) / 2

func isAccentOn(accent, letter: Letter): bool =
  ## Whether an accent stands on a letter that has none yet.
  accent.look.isAccent and letter.look.takesAccent and not letter.hasAccent and
    accent.at.middle in letter.at.start.float64 .. letter.at.stop.float64

func isAgain(letter, last: Letter): bool =
  ## Whether a letter prints the last one again.
  func print(shown: Letter): Print =
    let at = shown.at
    initPrint(shown.look.text, 0, at.start, at.stop, at.base, at.em, at.tall)

  letter.print.isAgain(last.print)

func relation(letter, last: Letter, em: float32, wordGap: float64): Relation =
  ## The one place that says what a glyph is to the last one. `em` is that of the larger.
  ## Only `rNext` and `rAccent` go on with a piece, the others start one. No letter is
  ## left out here: words are compared when all of them are whole.
  let overlap = between(letter.at.start, last.at.stop)
  if isWide(-overlap, em, wordGap) or
      letter.at.middle < last.at.start - StepBackSlack * em:
    rApart
  elif not letter.at.hasWidth or not last.at.hasWidth or letter.isAccentOn(last) or
      last.isAccentOn(letter):
    # A file sets an accent before its letter, as LaTeX does, or after it.
    rAccent
  elif letter.isAgain(last):
    rAgain
  elif overlap > OverlapMost * em:
    rOver
  else:
    rNext

func toLast(p: Pieces, letter: Letter, frame: int32): Relation =
  ## What a glyph is to the last one of the last piece. In vertical writing each letter
  ## is a piece.
  result = rApart
  if p.pieces.len > 0 and p.pieces[^1].frame == frame and not p.frames[frame].vertical:
    let em = max(p.pieces[^1].span.em, letter.at.em)
    result = relation(letter, p.last, em, p.rules.wordGap)

func addBlank(p: var Pieces, blank: Letter, frame: int32) =
  ## A blank counts whatever its size and height. One that stands apart is just a gap.
  if p.toLast(blank, frame) != rApart:
    p.pieces[^1].blankAfter = true
    p.pieces[^1].reach = max(p.pieces[^1].reach, blank.at.stop)
    p.last = blank

func fits(at, span: Extent): bool =
  ## Whether a letter that goes on from the last one keeps to its piece, which takes up
  ## `span`. In blanks as wide as an em other text can stand, as in a form that is filled
  ## in, so they end a piece but not its line.
  isComparable(span, at) and isLevel(span, at) and
    not isWide(between(span.stop, at.start), max(span.em, at.em), CellGap)

func setLast(p: var Pieces, letter: sink Letter, relation: Relation) =
  ## Keeps the letter that the next one is held against.
  if relation == rAccent and (letter.look.isAccent or not letter.at.hasWidth):
    p.last.hasAccent = p.last.hasAccent or letter.look.isAccent
  else:
    letter.hasAccent = relation == rAccent and p.last.look.isAccent
    p.last = letter

func add(part: var Part, letter: Letter, hasText, isUnpainted: bool) =
  ## Counts a letter that is the next one of `part`, whose bytes are not counted here.
  part.span.incl letter.at
  inc part.letters
  part.unpainted = part.unpainted and isUnpainted
  part.isSeen = part.isSeen or letter.isSeen
  part.rightToLeft = part.rightToLeft or letter.look.isRightToLeft
  part.noText += int32(not hasText)
  part.guessed += letter.look.isGuessed.int32

func add(piece: var Piece, at: Extent) =
  piece.span.incl at
  piece.reach = max(piece.reach, at.stop)
  piece.blankAfter = false

proc addLetter(
    p: var Pieces, letter: Letter, text: string, frame: int32, unpainted: bool
) =
  let
    at = letter.at
    first = p.letters.len.int32
    relation = p.toLast(letter, frame)
    isSame = relation in {rNext, rAccent} and at.fits(p.pieces[^1].span)
  if text.len == 0:
    p.letters.addWithin(Replacement, p.maxBytes)
  else:
    p.letters.addWithin(text, p.maxBytes)
  if not isSame:
    p.pieces.add Piece(span: at, reach: at.stop, first: p.parts.len.int32, frame: frame)
  if not isSame or p.pieces[^1].blankAfter:
    p.parts.add Part(
      span: at, first: first, edgeFirst: p.edges.len.int32, unpainted: true
    )
    inc p.pieces[^1].count
  p.edges.add Edge(start: at.start, stop: at.stop, bytes: p.letters.len.int32 - first)
  p.pieces[^1].add at
  p.parts[^1].add(letter, text.len > 0, unpainted)
  p.parts[^1].len = p.letters.len.int32 - p.parts[^1].first
  p.setLast(letter, relation)
  p.isCut = p.isCut or not letter.isSeen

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

func isSeen(show: Show, at: Extent): bool =
  let below = at.base - CellBelow * at.tall
  show.window.shows(at.start.float64 .. at.stop.float64, below .. below + at.tall)

func cover(p: var Pieces, at: Extent, show: Show) =
  ## Takes a glyph, a blank too, into what the text of its mark is given for. The text
  ## stands on one line: a glyph on another one, or behind a gap that ends a line, does
  ## not move its ends.
  template covered(): untyped =
    p.covered

  if covered.frame < 0:
    covered.frame = show.frame
    covered.at = at
  elif covered.frame == show.frame and at.fits(covered.at) and
      not isWide(between(at.stop, covered.at.start), max(covered.at.em, at.em), CellGap):
    covered.at.incl at
  covered.isSeen = covered.isSeen or show.isSeen(at)
  covered.isUnpainted = covered.isUnpainted and show.isUnpainted

proc addRun(p: var Pieces, l: DrawList, show: Show, stop: PdfStop) =
  let
    run = show.run
    em = hypot(run.m[0].float64, run.m[1].float64)
    frame = p.frames[show.frame]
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
      look = p.looks[glyph.info]
    if run.actual >= 0:
      p.cover(at, show)
    elif look.isBlank:
      p.addBlank(Letter(at: at, look: look), show.frame)
    else:
      p.addLetter(
        Letter(at: at, look: look, isSeen: show.isSeen(at)),
        info.facts.text.text,
        show.frame,
        show.isUnpainted,
      )

proc look(p: var Pieces, text: CodeText, stop: PdfStop): CodeLook =
  let number = p.numbers.mgetOrPut(text.text, p.numbers.len.int32)
  look(text, number, stop)

proc readLooks(p: var Pieces, l: DrawList, stop: PdfStop) =
  p.looks = newSeqOfCap[CodeLook](l.glyphInfo.len)
  for n in 0 ..< l.glyphInfo.len:
    stop.checkStop(n)
    p.looks.add p.look(l.glyphInfo[n].facts.text, stop)

proc textBehind(p: var Pieces, l: DrawList, actual: int32, stop: PdfStop): int =
  ## The index in `behind` of a text that is not empty. It is looked at once.
  let first = l.actuals[actual].first
  result = p.behindAt.getOrDefault(first, -1)
  if result < 0:
    let text = CodeText(text: substr(l.actualText(actual)), source: tsToUnicode)
    result = p.behind.len
    p.behind.add TextBehind(look: p.look(text, stop), text: text.text)
    p.behindAt[first] = result

proc giveCovered(p: var Pieces, l: DrawList, stop: PdfStop) =
  ## Adds the text of the mark that ends as one letter, in place of all its letters. An
  ## empty one takes them away, and one over no letters has no place on the page.
  let covered = p.covered
  if covered.frame >= 0 and l.actuals[covered.actual].len > 0:
    let
      n = p.textBehind(l, covered.actual, stop)
      letter = Letter(at: covered.at, look: p.behind[n].look, isSeen: covered.isSeen)
    if letter.look.isBlank:
      p.addBlank(letter, covered.frame)
    else:
      p.addLetter(letter, p.behind[n].text, covered.frame, covered.isUnpainted)

# Whole words

proc saysSame(p: var Pieces, a, b: Part, stop: PdfStop): bool =
  ## Whether two parts have the same letters.
  result = a.len == b.len
  var i = 0'i32
  while result and i < a.len:
    stop.checkStop(p.work)
    inc p.work
    result = p.letters[a.first + i] == p.letters[b.first + i]
    inc i

proc dropLeftOut*(p: var Pieces, stop: PdfStop) =
  ## Makes the pieces again without the parts that are left out. What stays on the two
  ## sides of such a part are pieces of their own, as if there had never been letters
  ## between them.
  var
    pieces: seq[Piece]
    work = 0
  for piece in p.pieces:
    var goesOn = false
    for n in piece.first ..< piece.first + piece.count:
      stop.checkStop(work)
      inc work
      let
        span = p.parts[n].span
        isFirst = not goesOn
      goesOn = not p.parts[n].isLeftOut
      if goesOn:
        if isFirst:
          pieces.add Piece(span: span, first: n, frame: piece.frame, blankAfter: true)
        inc pieces[^1].count
        pieces[^1].span.incl span
        pieces[^1].reach = span.stop
    if goesOn:
      pieces[^1].reach = piece.reach
      pieces[^1].blankAfter = piece.blankAfter
  p.pieces = pieces

proc leaveOutAgain(p: var Pieces, stop: PdfStop) =
  ## Leaves out each part that prints an earlier one again. One that differs in a letter
  ## is other text, as `16` over `10`, and stays.
  var
    prints = initPrints(p.parts.len)
    isAnyAgain = false
  for piece in p.pieces:
    let vertical = p.frames[piece.frame].vertical
    for n in piece.first ..< piece.first + piece.count:
      stop.checkStop(p.work)
      inc p.work
      let
        part = p.parts[n]
        span = part.span
        said = hash(p.letters.toOpenArray(part.first, part.first + part.len - 1))
        print = initPrint(
          cast[int32](said),
          piece.frame,
          span.start,
          span.stop,
          span.base,
          span.em,
          span.tall,
          vertical,
        )
      for first in prints.again(print):
        if p.saysSame(p.parts[first], part, stop):
          # What is seen or painted once is, whichever print it was.
          p.parts[first].isSeen = p.parts[first].isSeen or part.isSeen
          p.parts[first].unpainted = p.parts[first].unpainted and part.unpainted
          p.parts[first].twice += part.letters
          p.parts[n].isLeftOut = true
          isAnyAgain = true
          break
      if not p.parts[n].isLeftOut:
        prints.add(print, n)
  if isAnyAgain:
    p.dropLeftOut(stop)

proc gather*(
    l: DrawList,
    shown: openArray[bool],
    rules: TextRules,
    page: Box,
    maxBytes: int,
    stop: PdfStop,
): Pieces =
  ## The letters of the layers that show, joined where one goes on from the last, without
  ## the words that are printed twice.
  # A word tells its bytes with an int32.
  result = Pieces(rules: rules, maxBytes: min(maxBytes, int32.high.int))
  # Each span contributes at least one byte and covers at least one glyph.
  result.edges = newSeqOfCap[Edge](min(l.glyphs.len, max(0, result.maxBytes)))
  result.readLooks(l, stop)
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
        if run.actual != result.covered.actual:
          result.giveCovered(l, stop)
          result.covered = Covered(actual: run.actual)
        result.addRun(l, result.showOf(run, frame, window), stop)
    else:
      discard
  result.giveCovered(l, stop)
  if not rules.keepTwice:
    result.leaveOutAgain(stop)
