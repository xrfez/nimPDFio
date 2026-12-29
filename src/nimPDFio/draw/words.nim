## The words and lines of a page, made from its drawing list.
##
## Letters that touch in the order of the content form a piece. Pieces on one baseline are
## put in order by their place and joined to lines, so letters painted out of order come
## right. Text in the cell of a pattern, in a soft mask or in the drawing of a Type 3 glyph
## is paint, not text of the page, and is left out.

import std/[algorithm, fenv, math, sequtils, strbasics, tables, unicode]
import ../[geometry, limits]
import ./list

type
  Quad* = array[4, Point]
    ## Four corners in page points, in the order of the writing whatever its angle: where
    ## the text starts below the letters, where it ends below, ends above, starts above.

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

  TextNoteKind* = enum
    ## What the text of a page lacks or gives otherwise. `$` names it.
    tnNoText = "codes without a text, given as U+FFFD"
    tnGuessed = "letters whose text the file does not say"
    tnUnpainted = "words that are not painted, kept"
    tnTurned = "lines at an angle, each for itself"
    tnOverprint = "lines over other text, given apart"
    tnAsSeen = "lines of right-to-left letters, given in the order seen"
    tnVertical = "letters of vertical writing, one a line"

  TextNote* = object ## One kind of note and how often it holds.
    kind*: TextNoteKind
    count*: int

  Word* = object ## One word of `PageText.text`.
    first*, len*: int32 ## Its bytes in `text`.
    line*: int32 ## Index in `lines`.
    quad*: Quad
      ## From the start of its first letter to the end of its last, and from 0.25 em below
      ## the baseline of its largest letter to 0.75 em above it.
    size*: float32 ## The em of its largest letter in points, measured across the line.
    unpainted*: bool ## All its letters have Tr 3 or 7, as over a scanned page.

  TextLine* = object
    ## Words on one baseline with no gap of an em or more. A blank that the file writes
    ## is no gap, however wide.
    first*, count*: int32 ## Its words in `words`.
    row*: int32 ## Lines of one row share a baseline: the cells of a table's row.
    group*: int32
      ## Lines that follow each other, each at most 1.5 em below the one before.
    angle*: float32
      ## Degrees counterclockwise from 0 to below 360, to a quarter of one. 0 runs to the
      ## right of the unturned page.
    quad*: Quad

  PageText* = object
    ## The text of one page. Nothing in it refers to the reader or the list.
    text*: string
      ## UTF-8 as the file says it. A blank parts words, a tab the lines of one row, a line
      ## feed the lines of a group, an empty line the groups. A code that stands for
      ## several characters gives them all, a blank among them too.
    words*: seq[Word] ## In the order of `text`.
    lines*: seq[TextLine] ## In the order of `text`.
    notes*: seq[TextNote] ## Each kind at most once.

const
  CellGap = 1.0 ## In em. A gap this wide ends a line.
  RaisedMost = 0.6
    ## In em of the larger letter: how far a raised or lowered one may stand.
  LargerMost = 2.0
    ## Letters whose sizes differ more share no line. A drop cap would otherwise join the
    ## line it stands beside.
  RowSlack = 0.1
    ## In em of the smaller: how far the baselines of a row lie apart when the sizes
    ## differ more than that.
  OverlapMost = 0.2 ## In em. Kerned letters overlap a little, other text more.
  StepBackSlack = 0.05 ## In em. For the rounding of a zero-wide accent's place.
  GroupStep = 1.5 ## In em from one baseline to the next.
  CellBelow = 0.25 ## In em. The list does not know how far a font's letters reach.
  Replacement = "\xEF\xBF\xBD" ## U+FFFD.
  FullTurn = 4 * 360 ## In quarter degrees.

type
  Frame = object ## One direction of writing, in which letters are measured.
    along, up: tuple[x, y: float64] ## Unit vectors, at a right angle.
    quarters: int32 ## The angle in quarter degrees.
    vertical: bool

  Extent = object ## What letters on one baseline take up in their frame.
    start, stop: float32
    base: float32 ## The baseline of the largest letter. More is higher.
    em: float32 ## Of the largest letter along the line, which /Tz makes narrow.
    tall: float32 ## The same em across the line.

  CodeLook = object ## What counts about a code each time it is shown.
    isBlank, isRightToLeft, isGuessed: bool

  Part = object ## Letters that touch: a word, or a piece of one.
    span: Extent
    first, len: int32 ## Its bytes in `letters`.
    unpainted, rightToLeft: bool

  Piece = object
    ## Parts that follow each other in the content with written blanks between.
    span: Extent
    reach: float32 ## Where it ends with the blanks behind it.
    first, count: int32 ## Its parts.
    frame: int32
    next: int32 = -1 ## The piece that follows in the line.
    blankAfter: bool

  Pieces = object ## The letters of a page as the content has them.
    frames: seq[Frame] ## In the order of the content.
    letters: string
    parts: seq[Part]
    pieces: seq[Piece]
    last: Extent ## The last glyph of the last piece, which may be a blank.
    counts: array[TextNoteKind, int]
    wordGap: float64
    maxBytes: int

  Key = object ## What pieces are sorted by, the first that differs.
    group: int32
    place: float32
    piece: int32

  Line = object
    first: int32 ## The piece that the content has first.
    head, tail: int32 ## The pieces at its two ends.
    row, frame: int32
    span: Extent
    reach: float32

# Measures

func bounded(value: float64): float32 =
  ## The nearest number that is not infinite: a pen may lie as far out as float32 goes.
  const Largest = maximumPositiveValue(float32).float64
  float32(clamp(value, -Largest, Largest))

func isWide(gap: float64, em: float32, limit: float64): bool {.inline.} =
  ## Whether a gap has that many em. Letters that touch have none, not even at size 0.
  gap > 0 and gap >= limit * em

func between(a, b: float32): float64 {.inline.} =
  ## The way from `a` to `b`, which can be longer than a float32 holds.
  b.float64 - a.float64

func isComparable(a, b: Extent): bool {.inline.} =
  max(a.tall, b.tall).float64 <= LargerMost * min(a.tall, b.tall)

func isLevel(a, b: Extent): bool {.inline.} =
  ## Whether letters of comparable size share a baseline, a raised one included.
  abs(between(a.base, b.base)) <= RaisedMost * max(a.tall, b.tall)

func shareRow(a, b: Extent): bool =
  if isComparable(a, b):
    isLevel(a, b)
  else:
    abs(between(a.base, b.base)) <= RowSlack * min(a.tall, b.tall)

func incl(span: var Extent, more: Extent) {.inline.} =
  span.start = min(span.start, more.start)
  span.stop = max(span.stop, more.stop)
  span.em = max(span.em, more.em)
  if more.tall > span.tall:
    span.base = more.base
    span.tall = more.tall

func quad(span: Extent, frame: Frame): Quad =
  func corner(along, up: float64): Point =
    Point(
      x: bounded(along * frame.along.x + up * frame.up.x),
      y: bounded(along * frame.along.y + up * frame.up.y),
    )

  let
    below = span.base - CellBelow * span.tall
    above = span.base + (1 - CellBelow) * span.tall
  [
    corner(span.start, below),
    corner(span.stop, below),
    corner(span.stop, above),
    corner(span.start, above),
  ]

template addWithin(target: var string, text: openArray[char], maxBytes: int) =
  if text.len > maxBytes - target.len:
    raise limitError("maxTextBytes")
  target.add text

# Pieces, in the order of the content

proc look(text: CodeText, stop: PdfStop): CodeLook =
  result = CodeLook(isBlank: text.text.isSpace, isGuessed: text.source == tsGuessed)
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

func goesOn(p: Pieces, at: Extent, frame: int32): bool =
  ## Whether a glyph stands where the last one ends.
  if p.pieces.len > 0 and p.pieces[^1].frame == frame and not p.frames[frame].vertical:
    let
      em = max(p.pieces[^1].span.em, at.em)
      middle = (at.start.float64 + at.stop.float64) / 2
    # An accent lies over the last letter. What lies before it goes by its place.
    result =
      not isWide(between(p.last.stop, at.start), em, p.wordGap) and
      middle >= p.last.start - StepBackSlack * em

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

func addLetter(
    p: var Pieces, text: string, at: Extent, frame: int32, isUnpainted: bool
) =
  let first = p.letters.len.int32
  if text.len == 0:
    inc p.counts[tnNoText]
    p.letters.addWithin(Replacement, p.maxBytes)
  else:
    p.letters.addWithin(text, p.maxBytes)
  let isSame = p.isSamePiece(at, frame)
  if not isSame:
    p.pieces.add Piece(span: at, reach: at.stop, first: p.parts.len.int32, frame: frame)
  if not isSame or p.pieces[^1].blankAfter:
    p.parts.add Part(span: at, first: first, unpainted: true)
    inc p.pieces[^1].count
  p.pieces[^1].span.incl at
  p.pieces[^1].reach = max(p.pieces[^1].reach, at.stop)
  p.pieces[^1].blankAfter = false
  p.parts[^1].span.incl at
  p.parts[^1].len = p.letters.len.int32 - p.parts[^1].first
  p.parts[^1].unpainted = p.parts[^1].unpainted and isUnpainted
  p.last = at

proc addRun(
    p: var Pieces,
    l: DrawList,
    looks: openArray[CodeLook],
    run: GlyphRun,
    frame: int32,
    stop: PdfStop,
    work: var int,
) =
  let
    (a, b, c, d) =
      (run.m[0].float64, run.m[1].float64, run.m[2].float64, run.m[3].float64)
    em = hypot(a, b)
    tall =
      if em > 0:
        abs(a * d - b * c) / em
      else:
        hypot(c, d)
    (along, up) = (p.frames[frame].along, p.frames[frame].up)
    isVertical = p.frames[frame].vertical
  for i in run.first ..< run.first + run.count:
    stop.checkStop(work)
    inc work
    let
      glyph = l.glyphs[i]
      look = looks[glyph.info]
    template info(): untyped =
      l.glyphInfo[glyph.info]

    var (x, y) = (glyph.x.float64, glyph.y.float64)
    if isVertical:
      # The pen is at the top of the letter. The origin of its line is what counts.
      x -= info.vertical.originX * run.right.x + info.vertical.originY * c
      y -= info.vertical.originX * run.right.y + info.vertical.originY * d
    let
      pen = x * along.x + y * along.y
      behind = pen + info.facts.width * em
      at = Extent(
        start: bounded(min(pen, behind)),
        stop: bounded(max(pen, behind)),
        base: bounded(x * up.x + y * up.y),
        em: bounded(em),
        tall: bounded(tall),
      )
    if look.isBlank:
      p.addBlank(at, frame)
    else:
      p.addLetter(info.facts.text.text, at, frame, run.mode in {3'u8, 7})
      p.parts[^1].rightToLeft = p.parts[^1].rightToLeft or look.isRightToLeft
      p.counts[tnGuessed] += look.isGuessed.int
      p.counts[tnVertical] += isVertical.int

proc gather(
    l: DrawList, shown: openArray[bool], wordGap: float64, maxBytes: int, stop: PdfStop
): Pieces =
  ## The visible letters, joined where one goes on from the last.
  # A word tells its bytes with an int32.
  result = Pieces(wordGap: wordGap, maxBytes: min(maxBytes, int32.high.int))
  var
    looks = newSeqOfCap[CodeLook](l.glyphInfo.len)
    known: Table[int32, int32]
    work = 0
  for n in 0 ..< l.glyphInfo.len:
    stop.checkStop(n)
    looks.add look(l.glyphInfo[n].facts.text, stop)
  for n in 0 ..< l.items.len:
    stop.checkStop(n)
    if l.items[n].kind == dkGlyphs and shown[l.items[n].vis.int]:
      let
        run = l.runs[l.items[n].data]
        frame = result.frameOf(known, run, l.fonts[run.font].vertical)
      result.addRun(l, looks, run, frame, stop, work)

# Lines, by position

proc sort(keys: var seq[Key], stop: PdfStop) =
  ## Asks `stop` within, as sorting millions of pieces is one long step otherwise.
  var asked = 0
  keys.sort do(a, b: Key) -> int:
    stop.checkStop(asked)
    inc asked
    result = cmp(a.group, b.group)
    if result == 0:
      result = cmp(a.place, b.place)
    if result == 0:
      result = cmp(a.piece, b.piece)

proc inRows(p: Pieces, stop: PdfStop): seq[Key] =
  ## The pieces row by row from the top of each frame, and along each row. `group` is the
  ## row.
  result = newSeqOfCap[Key](p.pieces.len)
  for i, piece in p.pieces:
    stop.checkStop(i)
    # Without a place of its own, vertical writing stays in the order of the content.
    let place =
      if p.frames[piece.frame].vertical:
        0'f32
      else:
        -piece.span.base
    result.add Key(group: piece.frame, place: place, piece: i.int32)
  result.sort(stop)
  var
    row, frame = -1'i32
    largest = Extent() # The raised letter that may stand first is no measure for a row.
  for i, key in result.mpairs:
    stop.checkStop(i)
    let piece = p.pieces[key.piece]
    if piece.frame != frame or p.frames[frame].vertical or
        not shareRow(largest, piece.span):
      inc row
      frame = piece.frame
      largest = piece.span
    elif piece.span.tall > largest.tall:
      largest = piece.span
    key.group = row
    key.place = piece.span.start
  result.sort(stop)

proc joinLines(p: var Pieces, stop: PdfStop): seq[Line] =
  ## Joins the pieces of each row where no gap of an em parts them.
  result = newSeqOfCap[Line](p.pieces.len)
  var
    row = -1'i32
    open = 0 ## The line of the row that reaches farthest. Only it can go on.
  for i, key in p.inRows(stop):
    stop.checkStop(i)
    let piece = p.pieces[key.piece]
    var isOver, joins = false
    if key.group == row:
      let
        line = result[open]
        em = max(line.span.em, piece.span.em)
      isOver = between(line.span.stop, piece.span.start) < -OverlapMost * em
      joins =
        not isOver and not isWide(between(line.reach, piece.span.start), em, CellGap) and
        isComparable(p.pieces[line.tail].span, piece.span)
    if joins:
      p.pieces[result[open].tail].next = key.piece
      result[open].tail = key.piece
      result[open].first = min(result[open].first, key.piece)
      result[open].span.incl piece.span
      result[open].reach = max(result[open].reach, piece.reach)
    else:
      p.counts[tnOverprint] += isOver.int
      result.add Line(
        first: key.piece,
        head: key.piece,
        tail: key.piece,
        row: key.group,
        frame: piece.frame,
        span: piece.span,
        reach: piece.reach,
      )
      if key.group != row or piece.span.stop > result[open].span.stop:
        open = result.high
      row = key.group

proc inContentOrder(lines: seq[Line], pieces: int, stop: PdfStop): seq[int32] =
  ## The indices of the lines by the piece that the content has first, which is another
  ## one for each line.
  var lineAt = newSeq[int32](pieces) # One more than the index of the line, or 0.
  for i, line in lines:
    stop.checkStop(i)
    lineAt[line.first] = i.int32 + 1
  result = newSeqOfCap[int32](lines.len)
  for i, line in lineAt:
    stop.checkStop(i)
    if line > 0:
      result.add line - 1

# The text

func separator(a, b: Line): string =
  ## What stands between two lines that follow each other.
  let step = between(b.span.base, a.span.base)
  result = "\n\n"
  if a.row == b.row:
    if b.span.start >= a.span.start:
      result = "\t"
  elif a.frame == b.frame and step > 0 and
      step <= GroupStep * max(a.span.tall, b.span.tall):
    result = "\n"

func isWordEnd(p: Pieces, a, b: Piece): bool =
  ## Whether `b`, the next piece of the line, starts another word than `a` ends with.
  a.blankAfter or
    isWide(between(a.span.stop, b.span.start), max(a.span.em, b.span.em), p.wordGap)

proc addWords(
    page: var PageText, p: var Pieces, line: Line, stop: PdfStop, work: var int
) =
  ## Adds the words of one line, whose pieces may each hold several or a part of one.
  let frame = p.frames[line.frame]
  var
    span = Extent()
    at = line.head
    isNew = true
    isAsSeen = false
  while at >= 0:
    let piece = p.pieces[at]
    for n in piece.first ..< piece.first + piece.count:
      stop.checkStop(work)
      inc work
      let part = p.parts[n]
      if isNew:
        if at != line.head or n > piece.first:
          page.text.add ' ' # Counted with the word behind it.
        page.words.add Word(
          first: page.text.len.int32, line: page.lines.len.int32, unpainted: true
        )
        span = part.span
      page.text.addWithin(
        p.letters.toOpenArray(part.first, part.first + part.len - 1), p.maxBytes
      )
      span.incl part.span
      page.words[^1].len = page.text.len.int32 - page.words[^1].first
      page.words[^1].quad = span.quad(frame)
      page.words[^1].size = span.tall
      page.words[^1].unpainted = page.words[^1].unpainted and part.unpainted
      isAsSeen = isAsSeen or part.rightToLeft
      isNew = true
    at = piece.next
    if at >= 0:
      isNew = p.isWordEnd(piece, p.pieces[at])
  p.counts[tnAsSeen] += isAsSeen.int

proc write(
    p: var Pieces, lines: seq[Line], order: seq[int32], stop: PdfStop
): PageText =
  ## The lines with these indices, one after the other.
  # Room for the most there can be: growing would hold millions of words twice.
  result = PageText(
    text: newStringOfCap(p.letters.len + p.parts.len),
    words: newSeqOfCap[Word](p.parts.len),
    lines: newSeqOfCap[TextLine](lines.len),
  )
  var
    group = 0'i32
    work = 0
  for i, at in order:
    let line = lines[at]
    if i > 0:
      let between = separator(lines[order[i - 1]], line)
      result.text.add between # Counted with the word behind it.
      group += int32(between == "\n\n")
    let first = result.words.len.int32
    result.addWords(p, line, stop, work)
    let frame = p.frames[line.frame]
    result.lines.add TextLine(
      first: first,
      count: result.words.len.int32 - first,
      row: line.row,
      group: group,
      angle: frame.quarters.float32 / 4,
      quad: line.span.quad(frame),
    )
    p.counts[tnTurned] += int(frame.quarters != 0)
  for n, word in result.words:
    stop.checkStop(n)
    p.counts[tnUnpainted] += word.unpainted.int
  for kind, count in p.counts:
    if count > 0:
      result.notes.add TextNote(kind: kind, count: count)

proc pageText*(
    l: DrawList,
    shown: openArray[bool],
    rules = TextRules(),
    limits = PdfLimits(),
    stop: PdfStop = nil,
): PageText =
  ## The words and lines of a drawing list for one choice of layers, `l.shown(layerOn)`.
  ##
  ## A word ends at a blank, or at a gap of `wordGap` behind a letter's own end. Letters
  ## keep to their baseline when they are raised by up to 0.6 em and at most twice as
  ## large as each other. Within a line they are given by their place, whatever the order
  ## in which they were painted. Ligatures, accents and hyphens stay as the file has them.
  ##
  ## Text printed twice is given twice, and so is what a clip cuts away or what lies off
  ## the page. Text in Hebrew or Arabic is given from left to right, as it is seen, with
  ## the note `tnAsSeen`.
  ##
  ## Raises `PdfLimitError` when `text` passes `limits.maxTextBytes`, and
  ## `PdfStoppedError` when `stop` says so.
  stop.checkStop()
  var pieces = l.gather(shown, rules.wordGap, limits.maxTextBytes, stop)
  let
    lines = pieces.joinLines(stop)
    order =
      case rules.order
      of toContent:
        lines.inContentOrder(pieces.pieces.len, stop)
      of toPosition:
        toSeq(0'i32 ..< lines.len.int32)
  result = pieces.write(lines, order, stop)
  stop.checkStop()
