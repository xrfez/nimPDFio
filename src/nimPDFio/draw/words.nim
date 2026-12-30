## The words and lines of a page, made from its drawing list.
##
## Letters that touch in the order of the content form a piece. Pieces on one baseline are
## put in order by their place and joined to lines, so letters painted out of order come
## right. Text in the cell of a pattern, in a soft mask or in the drawing of a Type 3 glyph
## is paint, not text of the page, and is left out.

import std/[algorithm, sequtils, strbasics]
import ../[geometry, limits]
import ./[list, pieces]

export TextOrder, TextRules, TextNoteKind

type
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

  PageLine* = object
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
    ## The text of a code or /ActualText replacement shares one span for search highlights.
    page*: int = -1
      ## Counted from 0, as in `page(r, pages, i)`, or -1 where it is not known. `pageText`
      ## leaves it -1, as a drawing list does not say which page it is of.
    text*: string
      ## UTF-8 as the file says it. A blank parts words, a tab the lines of one row, a line
      ## feed the lines of a group, an empty line the groups. A code that stands for
      ## several characters gives them all, a blank among them too, and so does a text that
      ## the file puts behind letters.
    edges: seq[Edge]
    wordEdges: seq[int32] # Start of each word's spans, followed by the end of the last.
    words*: seq[Word] ## In the order of `text`.
    lines*: seq[PageLine] ## In the order of `text`.
    notes*: seq[TextNote] ## Each kind at most once, in the order of `TextNoteKind`.
    failed*: string
      ## Why the page could not be read, empty when it could. Only `pageTexts` sets it.

const GroupStep = 1.5 ## In em from one baseline to the next.

type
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
  p.counts[tnOverprint] = 0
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

# Words

func isWordEnd(p: Pieces, a, b: Piece): bool =
  ## Whether `b`, the next piece of the line, starts another word than `a` ends with.
  a.blankAfter or
    isWide(
      between(a.span.stop, b.span.start), max(a.span.em, b.span.em), p.rules.wordGap
    )

iterator parts(p: Pieces, line: Line): tuple[at: int32, startsWord: bool] =
  ## The parts of a line, whose pieces may each hold several words or a part of one.
  var
    at = line.head
    startsWord = true
  while at >= 0:
    let piece = p.pieces[at]
    for n in piece.first ..< piece.first + piece.count:
      yield (n, startsWord)
      startsWord = true
    at = piece.next
    if at >= 0:
      startsWord = p.isWordEnd(piece, p.pieces[at])

proc leaveOutUnseen(p: var Pieces, lines: seq[Line], stop: PdfStop) =
  ## Leaves out the words of which no part is seen, and counts them.
  var
    word: seq[int32]
    work = 0

  template endWord() =
    if not word.anyIt(p.parts[it].isSeen):
      inc p.counts[tnUnseen]
      for part in word:
        p.parts[part].isLeftOut = true
    word.setLen(0)

  for line in lines:
    for part, startsWord in p.parts(line):
      stop.checkStop(work)
      inc work
      if startsWord and word.len > 0:
        endWord()
      word.add part
    endWord()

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

proc addWords(
    page: var PageText, p: var Pieces, line: Line, stop: PdfStop, work: var int
) =
  let frame = p.frames[line.frame]
  var
    span = Extent()
    isAsSeen = false
  for n, startsWord in p.parts(line):
    stop.checkStop(work)
    inc work
    let part = p.parts[n]
    if startsWord:
      if n != p.pieces[line.head].first:
        page.text.add ' ' # Of no word. The limit counts it with the next one.
      page.wordEdges.add page.edges.len.int32
      page.words.add Word(
        first: page.text.len.int32, line: page.lines.len.int32, unpainted: true
      )
      span = part.span
    page.text.addWithin(
      p.letters.toOpenArray(part.first, part.first + part.len - 1), p.maxBytes
    )
    let edgeStop =
      if n < p.parts.high:
        p.parts[n + 1].edgeFirst.int
      else:
        p.edges.len
    page.edges.add p.edges.toOpenArray(part.edgeFirst, edgeStop - 1)
    span.incl part.span
    page.words[^1].len = page.text.len.int32 - page.words[^1].first
    page.words[^1].quad = span.quad(frame)
    page.words[^1].size = span.tall
    page.words[^1].unpainted = page.words[^1].unpainted and part.unpainted
    isAsSeen = isAsSeen or part.rightToLeft
    p.counts[tnNoText] += part.noText
    p.counts[tnGuessed] += part.guessed
    p.counts[tnTwice] += part.twice
    p.counts[tnVertical] += frame.vertical.int # Each letter is a part.
  p.counts[tnAsSeen] += isAsSeen.int

proc write(
    p: var Pieces, lines: seq[Line], order: seq[int32], stop: PdfStop
): PageText =
  ## The lines with these indices, one after the other.
  # Room for the most there can be: growing would hold millions of words twice.
  result = PageText(
    text: newStringOfCap(p.letters.len + p.parts.len),
    edges: newSeqOfCap[Edge](p.edges.len),
    wordEdges: newSeqOfCap[int32](p.parts.len + 1),
    words: newSeqOfCap[Word](p.parts.len),
    lines: newSeqOfCap[PageLine](lines.len),
  )
  var
    group = 0'i32
    work = 0
  for i, at in order:
    let line = lines[at]
    if i > 0:
      let between = separator(lines[order[i - 1]], line)
      result.text.add between # Of no word. The limit counts it with the next one.
      group += int32(between == "\n\n")
    let first = result.words.len.int32
    result.addWords(p, line, stop, work)
    let frame = p.frames[line.frame]
    result.lines.add PageLine(
      first: first,
      count: result.words.len.int32 - first,
      row: line.row,
      group: group,
      angle: frame.quarters.float32 / 4,
      quad: line.span.quad(frame),
    )
    p.counts[tnTurned] += int(frame.quarters != 0)
  if result.words.len > 0:
    result.wordEdges.add result.edges.len.int32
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
    page = EmptyBox,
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
  ## A word that is printed again in the same size, less than 0.1 em further along the line
  ## and up to 0.2 em across it, comes once, as for a shadow or a bold look. A word that
  ## differs in a letter from the one under it is given too, and no letter of either is
  ## lost. When each letter is printed twice before the next, the word comes in pieces.
  ##
  ## A letter that lies more than 0.2 em over the one before it starts another word, unless
  ## one of the two is an accent on the other.
  ##
  ## A text that the file puts behind letters, `actual` of their runs, is given once in place
  ## of them all. It counts as one letter, from the start of the first to the end of the last.
  ## An empty one takes them away. When they stand on several lines, or apart by a gap of an
  ## em, only those that go on from the first say where the text stands.
  ##
  ## A word is left out when all of it lies outside `page` or outside the box around its
  ## clip. By default no page box is known, and only clips count. What a clip leaves
  ## visible within its box is not looked at, nor what is painted over a word.
  ##
  ## Text in Hebrew or Arabic is given from left to right, as it is seen, with the note
  ## `tnAsSeen`.
  ##
  ## Text that could not be read is not in the list, and no note tells of it here. The
  ## notes of `drawList` do, and so does `text` of a reader, with `tnSkipped`.
  ##
  ## Raises `PdfLimitError` when `text` passes `limits.maxTextBytes`, to which the letters of
  ## the words that are left out count too, second prints and unseen words alike, and
  ## `PdfStoppedError` when `stop` says so.
  stop.checkStop()
  var
    pieces = l.gather(shown, rules, page, limits.maxTextBytes, stop)
    lines = pieces.joinLines(stop)
  if pieces.isCut:
    pieces.leaveOutUnseen(lines, stop)
    if pieces.counts[tnUnseen] > 0:
      # Seen text is joined again, as unseen text may have stood between or over it.
      pieces.dropLeftOut(stop)
      lines = pieces.joinLines(stop)
  let order =
    case rules.order
    of toContent:
      lines.inContentOrder(pieces.pieces.len, stop)
    of toPosition:
      toSeq(0'i32 ..< lines.len.int32)
  result = pieces.write(lines, order, stop)
  stop.checkStop()

func startWord(page: PageText, n: int): MatchCursor =
  let first = page.wordEdges[n].int
  result = MatchCursor(
    wordAfter: n + 1,
    edge: first,
    byte: page.words[n].first,
    left: page.edges[first].start,
    right: page.edges[first].stop,
  )
  for span in page.edges.toOpenArray(first + 1, page.wordEdges[n + 1] - 1):
    result.left = min(result.left, span.start)
    result.right = max(result.right, span.stop)

func matchQuad*(page: PageText, n, first, stop: int, cursor: var MatchCursor): Quad =
  ## Clips word `n` to the bytes of a hit. The cursor follows nonoverlapping hits in order.
  let word = page.words[n]
  result = word.quad
  if n + 1 < page.wordEdges.len:
    if n + 1 != cursor.wordAfter:
      cursor = page.startWord(n)
    let
      start = max(first, word.first)
      last = min(stop, word.first + word.len)
    # Search reads the joined UTF-8. A rune split across two codes touches both spans.
    while cursor.byte + page.edges[cursor.edge].bytes <= start:
      inc cursor.byte, page.edges[cursor.edge].bytes
      inc cursor.edge
    var
      edge = cursor.edge
      at = cursor.byte
      left = cursor.right
      right = cursor.left
    while at < last:
      let span = page.edges[edge]
      left = min(left, span.start)
      right = max(right, span.stop)
      inc at, span.bytes
      inc edge

    func along(a, b: Point, t: float64): Point =
      Point(x: bounded(a.x * (1 - t) + b.x * t), y: bounded(a.y * (1 - t) + b.y * t))

    # Keep fractions finite even when the word has no width.
    let
      width = between(cursor.left, cursor.right) + 1e-100
      lo = float32(between(cursor.left, left) / width)
      hi = float32(between(cursor.left, right) / width)
    result = [
      along(word.quad[0], word.quad[1], lo),
      along(word.quad[0], word.quad[1], hi),
      along(word.quad[3], word.quad[2], hi),
      along(word.quad[3], word.quad[2], lo),
    ]
