## Wraps runs of text in several fonts into lines of a given width, and draws the lines on a
## page.
##
## Lines break at blanks, after a hyphen or dash between two letters, and at the signs that
## Unicode has for it: a soft hyphen and a zero-width space. Nothing else parts a word, so a
## price, a date and a range of numbers stay whole. Chinese and Japanese have no blanks: put
## a zero-width space where a line may end. No letter is ever shrunk or cut.

import std/[options, strutils]
from std/unicode import Rune, `==`, add, fastRuneAt, isAlpha, isCombining, runeOffset
import ../[content, objects, stdfonts]
import ./[fontface, substitutes]

type
  TextFont* = object
    ## One of the 14 standard fonts or a font file. Made with `toTextFont`.
    case fromFile*: bool ## True when `face` is used; false when `standard` is used.
    of true:
      face*: FontFace ## The embedded font face when `fromFile` is true.
    of false:
      standard*: StandardFont ## The standard font when `fromFile` is false.

  TextRun* = object ## Text in one font, size and colour. Made with `textRun`.
    text*: string ## The Unicode text to wrap.
    font*: TextFont ## The font used to measure and draw the text.
    size*: float64 ## In points.
    color*: Option[PdfColor]
      ## Without one the text takes the theme's body colour in a report, and elsewhere the
      ## fill colour in force where it is drawn.

  TextPiece* = object
    ## The part of a line that is written in one font, size and colour.
    run*: TextRun ## Its text is what stands on the line.
    x*: float64 ## How far from the start of the line it begins, in points.
    width*: float64 ## In points.

  TextLine* = object ## A line that `wrapped` made. Everything in it can be drawn.
    pieces: seq[TextPiece]
    width, above, below: float64

  TextAlign* = enum
    ## Where text or a picture stands in the width there is for it, such as that between
    ## the margins of a page.
    taLeft
    taRight
    taCentre

  AtomKind = enum
    akInk ## Characters that no line break may part.
    akBlanks
    akBreak ## A place to break that shows nothing.
    akHyphen ## A place to break that shows a hyphen when it is taken.
    akLineEnd ## A line end in the text, or the end of the text.

  Atom = object
    kind: AtomKind
    substitutes: bool ## Whether the font prints something else for some of the ink.
    accent: Rune
      ## The accent at the start of the next run that belongs to the last letter of the ink,
      ## 0 for none.
    run: int
    first: int ## Where it starts in the text of the run, in bytes.
    size: int ## Of ink the bytes, of blanks their number.
    width: float64 ## Of a soft hyphen the width of the hyphen it would show.

  Splitter = object # What is known of the text so far, also from the runs before.
    atoms: seq[Atom]
    last: Rune ## The character read last, 0 at the start of the text.
    before: Rune
      ## The character before `last`. Where accents stand there, it is the one that carries
      ## them: the `e` of an é that is written as `e` and U+0301.
    printed: Rune
      ## What the font prints for `last`, or for the character before it when it prints
      ## nothing for that.
    substitutes: bool
      ## Whether the ink since the last atom holds a substituted character.

const
  ZeroWidthSpace = "\u200B"
  Hair = 0.001 ## Points that text may pass the width by, since sums are rounded.
  TabBlanks = 4
  ShownCharacters = 40 ## How much of a long word an error message shows.
  FurthestPoint = 1e12 ## As far out as `Content` draws.
  BelowPart = 4 / 11
    ## The least room below the baseline, by the size: 15-point lines for 11-point text.
    ## With a whole size above it this holds the letters of every standard font.

func toTextFont*(font: StandardFont): TextFont =
  ## One of the 14 standard fonts, as `toTextFont(sfTimesRoman)`.
  TextFont(fromFile: false, standard: font)

func toTextFont*(font: FontFace): TextFont =
  ## The font of a file, as `toTextFont(newFontFace(bytes))`.
  TextFont(fromFile: true, face: font)

func textRun*[F: StandardFont | FontFace](
    text: sink string, font: F, size: float64
): TextRun =
  ## Text in a font and a size of its own, in points. In a report it takes the theme's body
  ## colour. The text, the font and the size are checked when the run is laid out, in a
  ## report by the call that is given it.
  TextRun(text: text, font: toTextFont(font), size: size)

func textRun*[F: StandardFont | FontFace](
    text: sink string, font: F, size: float64, color: PdfColor
): TextRun =
  ## Text in a font, a size and a colour of its own. The colour is checked with the rest.
  TextRun(text: text, font: toTextFont(font), size: size, color: some(color))

func pieces*(line: TextLine): lent seq[TextPiece] {.inline.} =
  ## Borrows the pieces from left to right. An empty line has none.
  line.pieces

func width*(line: TextLine): float64 {.inline.} =
  ## The width in points, without blanks at the end.
  line.width

func above*(line: TextLine): float64 {.inline.} =
  ## The room above the baseline in points: the largest font size in the line, or more for a
  ## font file whose letters reach higher.
  line.above

func below*(line: TextLine): float64 {.inline.} =
  ## The room below the baseline in points. By default it is 4/11 of the largest
  ## font size, or more for a font file that asks for more.
  line.below

func height*(line: TextLine): float64 {.inline.} =
  ## From the top of this line to the top of the next, in points. With the default
  ## gap a standard font at size 11 takes 15 points.
  line.above + line.below

func `==`*(a, b: TextFont): bool =
  ## Whether both are the same standard font or copies of the same `FontFace`.
  if a.fromFile != b.fromFile:
    result = false
  elif a.fromFile:
    result = a.face == b.face
  else:
    result = a.standard == b.standard

func textWidth*(run: TextRun, s: string): float64 =
  ## The width in points of `s` in the font and size of the run, whatever its own text.
  ## Raises for the font, the size and the text as `Content.text` does.
  if run.font.fromFile:
    result = run.font.face.textWidth(run.size, s)
  else:
    result = run.font.standard.textWidth(run.size, s)

func substitutes(font: TextFont): bool =
  ## Whether characters that the font lacks are printed as `substituted` says. A font file
  ## shows what it holds, and Symbol and ZapfDingbats have no Latin letters.
  not font.fromFile and font.standard notin {sfSymbol, sfZapfDingbats}

func printed*(font: TextFont, text: string): string =
  ## What stands on the page for the text in this font. It differs from the text only in a
  ## standard font, for the characters that `wrapped` names. Raises `PdfValueError` for bytes
  ## that are no UTF-8 in such a font.
  result = text
  if font.substitutes:
    if font.standard.firstUnencodable(text) >= 0:
      result = text.substituted

func shownPoints*(n: float64): string =
  ## A length for an error message, with at most three decimals.
  result = formatFloat(n, ffDecimal, 3)
  result.trimZeros()

func checkWidth(width: float64) =
  if not (width > 0 and width <= FurthestPoint):
    raise newException(
      PdfValueError, "width of the lines not above 0 and up to 1e12 points: " & $width
    )

proc check(run: TextRun) =
  ## Raises for what is wrong with the run as a whole. Characters that the font lacks are
  ## found when they are measured.
  discard run.textWidth("") # The size, and whether there is a font.
  # Raises for bytes that are no UTF-8. What it returns also counts tabs and line ends.
  if run.font.fromFile:
    discard run.font.face.firstUnencodable(run.text)
  else:
    discard run.font.standard.firstUnencodable(run.text)
  if run.color.isSome:
    # A colour is checked where it is selected, so it is tried on a page of its own.
    var trial: Content
    trial.saved:
      trial.setFill(run.color.get)

func kindOf(r: Rune): AtomKind =
  case int(r)
  of ord(' '), ord('\t'): akBlanks
  of ord('\r'), ord('\n'), 0x2028, 0x2029: akLineEnd
  of 0x00AD: akHyphen
  of 0x200B: akBreak
  else: akInk

func isHyphen(r: Rune): bool =
  ## Whether the character is a hyphen or dash that may end a line. U+2011 is the hyphen
  ## that never does, and the figure dash (U+2012) stands between digits.
  int(r) in [ord('-'), 0x2010, 0x2013, 0x2014]

func isAccent(r: Rune): bool =
  ## Whether the character is written behind a letter as a part of it: a combining
  ## diacritical mark, as in an é of two characters, or a voicing mark of Japanese.
  r.isCombining or int(r) in [0x3099, 0x309A]

func inkText(
    run: TextRun, first, size: int, substitutes: bool, accent = Rune(0)
): string {.inline.} =
  ## What ink of the run prints: `size` bytes from `first` on, and the accent behind them.
  result = run.text.substr(first, first + size - 1)
  if substitutes:
    if accent != Rune(0):
      result.add accent
    result = result.substituted

func inkText(runs: openArray[TextRun], ink: Atom): string {.inline.} =
  runs[ink.run].inkText(ink.first, ink.size, ink.substitutes, ink.accent)

func addInk(s: var Splitter, run: TextRun, number, first, stop: int) =
  ## Adds the bytes from `first` up to `stop`. Ink that prints nothing gets no atom, so that
  ## no soft hyphen takes it for a word and no line ends in the blanks before it.
  if stop > first:
    let text = run.inkText(first, stop - first, s.substitutes)
    if text.len > 0:
      s.atoms.add Atom(
        kind: akInk,
        substitutes: s.substitutes,
        run: number,
        first: first,
        size: stop - first,
        width: run.textWidth(text),
      )
    s.substitutes = false

func takeAccent(s: var Splitter, runs: openArray[TextRun], number: int): int =
  ## Gives an accent at the start of a run to the ink of the run before, when both have the
  ## same font and that has one letter for the accent and the letter before it. Returns the
  ## bytes of the accent, 0 when none was taken.
  result = 0
  if runs[number].text.len > 0 and runs[number].font.substitutes:
    var
      accent: Rune
      stop = 0
    fastRuneAt(runs[number].text, stop, accent)
    if precomposed(s.last, accent) != Rune(0):
      template ink(): untyped = # It ends with that letter.
        s.atoms[^1]

      if runs[ink.run].font == runs[number].font:
        ink.accent = accent
        ink.substitutes = true
        ink.width = runs[ink.run].textWidth(runs.inkText(ink))
        s.before = s.last
        s.last = accent
        result = stop

func noteSubstituted(s: var Splitter, r: Rune) =
  ## Notes that the ink since the last atom holds a substituted character.
  s.substitutes = true
  if not r.isInvisible:
    s.printed = r.visibleSubstitute

func breaksBefore(s: Splitter, r: Rune, kind: AtomKind): bool {.inline.} =
  ## Whether a line may break before the character because a hyphen or dash stands before
  ## it: only between two letters, as in `well-known`. So `19,-`, `10–12`, `2024-12-24` and
  ## `-5` stay whole, and so does a word with a character that no rule here names, such as
  ## a no-break space. The letter before the hyphen may carry accents that are characters of
  ## their own. A soft hyphen behind a hyphen breaks there and shows no second one.
  if kind == akHyphen:
    result = s.printed.isHyphen
  else:
    result = s.last.isHyphen and kind == akInk and s.before.isAlpha and r.isAlpha

func split(s: var Splitter, run: TextRun, number, first: int) =
  ## Adds the atoms of a run from the byte `first` on. A word that runs on into the next run
  ## has no break between.
  let substitutes = run.font.substitutes
  var
    inkStart = first
    blankWidth = -1.0 # Measured for the first blank, as a font may lack it.
    i = first
  while i < run.text.len:
    let start = i
    var r: Rune
    fastRuneAt(run.text, i, r)
    let kind = kindOf(r)
    if s.breaksBefore(r, kind):
      s.addInk(run, number, inkStart, start)
      s.atoms.add Atom(kind: akBreak, run: number, first: start)
      inkStart = start
    if kind != akInk:
      s.addInk(run, number, inkStart, start)
      inkStart = i
    if substitutes and int(r) >= LeastSubstituted and r.isSubstituted:
      s.noteSubstituted(r)
    else:
      s.printed = r
    case kind
    of akInk:
      discard # Added with its neighbours.
    of akBlanks:
      if blankWidth < 0:
        blankWidth = run.textWidth(" ")
      let count = if r == Rune('\t'): TabBlanks else: 1
      s.atoms.add Atom(
        kind: akBlanks,
        run: number,
        first: start,
        size: count,
        width: float64(count) * blankWidth,
      )
    of akHyphen:
      s.atoms.add Atom(
        kind: akHyphen, run: number, first: start, width: run.textWidth("-")
      )
    of akBreak:
      s.atoms.add Atom(kind: akBreak, run: number, first: start)
    of akLineEnd:
      if not (s.last == Rune('\r') and r == Rune('\n')): # CR LF ends one line.
        s.atoms.add Atom(kind: akLineEnd, run: number, first: start)
    if not s.last.isAccent: # An accent goes with the character before it.
      s.before = s.last
    s.last = r
  s.addInk(run, number, inkStart, run.text.len)

func makeRoom(line: var TextLine, run: TextRun, gap: Option[float64]) =
  ## Makes the line as high as the font of the run asks.
  var above = run.size
  var below = gap.get(run.size * BelowPart)
  if run.font.fromFile:
    let face = run.font.face
    above = max(above, face.ascent(run.size))
    below = max(below, max(0.0, face.lineGap(run.size)) - face.descent(run.size))
  line.above = max(line.above, above)
  line.below = max(line.below, below)

func add(
    line: var TextLine, run: TextRun, text: string, width: float64, gap: Option[float64]
) =
  ## Adds text at the end, to the last piece when that is written alike.
  var joins = false
  if line.pieces.len > 0:
    let last = addr line.pieces[^1].run
    joins = last.size == run.size and last.color == run.color and last.font == run.font
  if joins:
    line.pieces[^1].run.text.add text
    line.pieces[^1].width += width
  else:
    let shown = TextRun(text: text, font: run.font, size: run.size, color: run.color)
    line.pieces.add TextPiece(run: shown, x: line.width, width: width)
    line.makeRoom(run, gap)
  line.width += width

func lineOf(
    runs: openArray[TextRun],
    atoms: openArray[Atom],
    first, stop: int,
    gap: Option[float64],
): TextLine =
  ## The line from the atom `first` up to the atom `stop`, at which it ends.
  result = TextLine()
  var last = stop - 1
  while last >= first and atoms[last].kind != akInk:
    dec last
  for i in first .. last:
    let atom = atoms[i]
    case atom.kind
    of akInk:
      result.add(runs[atom.run], runs.inkText(atom), atom.width, gap)
    of akBlanks:
      result.add(runs[atom.run], spaces(atom.size), atom.width, gap)
    of akBreak, akHyphen, akLineEnd:
      discard # Not taken, so nothing is shown.
  let ending = atoms[stop]
  if result.pieces.len == 0:
    result.makeRoom(runs[ending.run], gap)
  elif ending.kind == akHyphen:
    result.add(runs[ending.run], "-", ending.width, gap)

func textBetween(runs: openArray[TextRun], first, stop: Atom): string =
  ## The text as it was given, from the start of one atom to that of another, or enough of
  ## it for an error message.
  result = ""
  for number in first.run .. stop.run:
    if result.len <= ShownCharacters * 4: # Bytes enough for the characters shown.
      let start = if number == first.run: first.first else: 0
      let ending =
        if number == stop.run:
          stop.first
        else:
          runs[number].text.len
      result.add runs[number].text.substr(start, ending - 1)

func tooWide(
    runs: openArray[TextRun], atoms: openArray[Atom], first: int, width: float64
) {.noinline, noreturn.} =
  ## Raises the error for a line whose first word is wider than the line.
  var i = first
  while atoms[i].kind != akInk:
    inc i
  let start = atoms[i]
  var needed = 0.0
  while atoms[i].kind == akInk:
    needed += atoms[i].width
    inc i
  var word = runs.textBetween(start, atoms[i])
  if atoms[i].kind == akHyphen:
    word.add '-'
    needed += atoms[i].width
  let cut = word.runeOffset(ShownCharacters)
  if cut >= 0 and cut < word.len:
    word.setLen(cut)
    word.add "…"
  raise newException(
    PdfValueError,
    "word \"" & word & "\" needs " & shownPoints(needed) & " points, the line has " &
      shownPoints(width),
  )

proc wrap(
    runs: openArray[TextRun], width: float64, gap: Option[float64]
): seq[TextLine] =
  checkWidth(width)
  result = @[]
  var splitter = Splitter()
  for number, run in runs:
    run.check()
    splitter.split(run, number, splitter.takeAccent(runs, number))
  if runs.len > 0:
    splitter.atoms.add Atom(kind: akLineEnd, run: runs.high, first: runs[^1].text.len)
  template atoms(): untyped =
    splitter.atoms

  var
    first = 0 # Where the line starts.
    stop = -1 # The last place where the line can break, -1 for none.
    used = 0.0
    i = 0
  while i < atoms.len:
    let kind = atoms[i].kind
    let fits = used + atoms[i].width <= width + Hair
    case kind
    of akInk:
      if fits:
        used += atoms[i].width
      elif stop < 0:
        tooWide(runs, atoms, first, width)
      else:
        let line = lineOf(runs, atoms, first, stop, gap)
        if line.pieces.len > 0: # Else blanks that leave no room for the first word.
          result.add line
        first = stop + 1 # Behind all blanks, as each of them sets `stop`.
        # Back to the start of the new line. It can lie before `i` only when the ink since
        # fitted, but not with the hyphen that a break there would show.
        i = first - 1
        used = 0
        stop = -1
    of akBlanks:
      used += atoms[i].width
      stop = i
    of akBreak:
      stop = i
    of akHyphen:
      # After a blank or another break there is no word to put a hyphen to.
      if fits and i > first and atoms[i - 1].kind == akInk:
        stop = i
    of akLineEnd:
      result.add lineOf(runs, atoms, first, i, gap)
      first = i + 1
      used = 0
      stop = -1
    inc i

func mayPart(address: string, i: int): bool =
  ## Whether `breakable` lets a line end between the bytes `i - 1` and `i`.
  let
    behind = address[i - 1]
    ahead = address[i]
  if behind in {'/', '\\'}:
    result = ahead notin {'/', '\\'} # A run of them stays together.
  elif behind == ':':
    result = ahead notin {'/', '\\'} # As in `https://` and `C:\`.
  elif behind in {'?', '&', '=', '#', ';', ','}:
    result = true
  else:
    # So that no line ends in what reads as the end of a sentence.
    result = behind notin {'.', '-'} and ahead in {'.', '-', '_', '~', '%', '@'}

func markedAt(address: string, i: int): bool =
  ## Whether a zero-width space of the text's own ends or starts at the byte `i`.
  (
    i >= ZeroWidthSpace.len and
    address.continuesWith(ZeroWidthSpace, i - ZeroWidthSpace.len)
  ) or address.continuesWith(ZeroWidthSpace, i)

func breakable*(address: string): string =
  ## The text with a zero-width space (U+200B) wherever a line may end in it, for a web
  ## address, a file path, an e-mail address or other text without blanks. A report prints
  ## and a reader copies the address, without a sign more.
  ##
  ## A line may end in these places.
  ##
  ## - Behind a run of `/` or ``\``, so `https://` stays whole.
  ##
  ## - Behind `?`, `&`, `=`, `#`, `;`, `,`, and behind a `:` that no `/` or ``\`` follows.
  ##
  ## - In front of `.`, `-`, `_`, `~`, `%` and `@`, unless the preceding character is
  ##   `.` or `-`. This avoids adding a break after a full stop or hyphen that could
  ##   read as the sentence's punctuation.
  ##
  ## No mark is added at the start or the end, between `%` and two hex digits, or beside a
  ## zero-width space that the text holds, which stays. Nothing is checked and nothing
  ## raises: bytes that are no UTF-8 stay, and are refused where the text is laid out.
  ##
  ## A piece without such a place that is wider than its line is still refused, by name.
  ## Use the result where text is wrapped, as in a report: `Content.text` in a standard font
  ## cannot encode U+200B.
  result = newStringOfCap(address.len)
  for i, c in address:
    if i > 0 and address.mayPart(i) and not address.markedAt(i):
      result.add ZeroWidthSpace
    result.add c

proc wrapped*(runs: openArray[TextRun], width: float64): seq[TextLine] =
  ## Fills lines of at most `width` points with the text of the runs, one after the other. A
  ## word that runs on from one run into the next stays whole. A thousandth of a point too
  ## much still fits.
  ##
  ## - Blanks stay inside a line and are gone where it breaks, at the end and at the start of
  ##   the next. Blanks at the start of the text and behind a line end indent, unless the
  ##   first word then has no room. A tab is four blanks.
  ## - Inside a word a line breaks in three places only: after a hyphen or dash (`-`, U+2010,
  ##   U+2013, U+2014) between two letters, as in `well-known`; at a zero-width space
  ##   (U+200B); and at a soft hyphen (U+00AD), which shows a hyphen only there.
  ## - A letter may carry accents written behind it as characters of their own, as in file
  ##   names from macOS: U+0300 to U+036F, the four smaller blocks of such marks, and the
  ##   voicing marks of Japanese (U+3099, U+309A). A character next to the hyphen that is
  ##   not a letter keeps the word whole, other than the two signs above that give a break
  ##   (U+200B, U+00AD): a digit, an apostrophe, a quote, a bracket, a joiner (U+200C,
  ##   U+200D), a variation selector, an accent on the hyphen itself.
  ## - So `19,-`, `10–12`, `2024-12-24`, `A4-size` and `km/h` stay whole, and a web address
  ##   breaks at no slash or dot. Put a zero-width space where such a word may break, as
  ##   `breakable` does for a web address: wider than the line and without one, it is
  ##   refused.
  ## - A no-break space (U+00A0, U+202F, U+2007) and a no-break hyphen (U+2011) keep what
  ##   stands beside them together. Font files use their own glyphs for these characters.
  ## - The standard fonts, all but `sfSymbol` and `sfZapfDingbats`, print U+202F and U+2007
  ##   as U+00A0, with its width. They print a no-break hyphen as `-` and nothing for
  ##   a word joiner (U+2060) and for U+FEFF, which still keep what
  ##   stands beside them together. They print a letter and an accent behind it as one letter
  ##   if they have it: `e` and U+0301 as é. The accent may start the next run, in the same
  ##   font: the letter then has the size and the colour of the first. The pieces of a line
  ##   hold the text as it is printed, an error message quotes it as it was given.
  ## - CR LF, CR, LF, U+2028 and U+2029 end a line. One at the end of the text is followed by
  ##   an empty line. An empty line is as high as the font of the run in which it ends.
  ## - No runs give no lines, runs without text one empty line.
  ##
  ## Raises `PdfValueError` for a word that is wider than the line, with its width, for a
  ## width not above 0 and up to 1e12 points, and for a component of a colour outside 0 to 1.
  ## Text and size are refused as `Content.text` refuses them. A soft hyphen needs a font
  ## with a hyphen, also where the line does not break.
  wrap(runs, width, none(float64))

proc wrapped*(runs: openArray[TextRun], width, lineGap: float64): seq[TextLine] =
  ## Wraps with at least `lineGap` points below each baseline. A font file can ask
  ## for more room. Raises `PdfValueError` for a gap outside 0 to 1e12 points.
  if not (lineGap >= 0 and lineGap <= FurthestPoint):
    raise newException(PdfValueError, "line gap outside 0..1e12 points: " & $lineGap)
  wrap(runs, width, some(lineGap))

proc check(lines: openArray[TextLine], x, y, width: float64) =
  checkWidth(width)
  for (name, n) in [("x", x), ("y", y)]:
    if not (abs(n) <= FurthestPoint):
      raise newException(PdfValueError, name & " of the lines outside ±1e12: " & $n)
  for number, line in lines:
    if line.width > width + Hair:
      raise newException(
        PdfValueError,
        "line " & $(number + 1) & " needs " & shownPoints(line.width) &
          " points, there are " & shownPoints(width),
      )

proc show*(c: var Content, x, y: float64, run: TextRun) =
  ## Draws the text of the run from (x, y) on, in the fill colour in force there.
  if run.font.fromFile:
    c.text(x, y, run.font.face, run.size, run.text)
  else:
    c.text(x, y, run.font.standard, run.size, run.text)

proc draw*(
    c: var Content, lines: openArray[TextLine], x, y, width: float64, align = taLeft
): float64 {.discardable.} =
  ## Draws lines below one another between `x` and `x + width`, the top of the first at `y`,
  ## and returns the y below the last. No lines return `y`.
  ##
  ## Raises `PdfValueError` for a line wider than `width`, a width not above 0 and up to
  ## 1e12 points and a place more than 1e12 points out. On failure `c` stays unchanged.
  lines.check(x, y, width)
  result = y
  c.saved: # Takes everything back when a line lies too far out.
    for line in lines:
      let start =
        case align
        of taLeft:
          x
        of taRight:
          x + width - line.width
        of taCentre:
          x + (width - line.width) / 2
      let baseline = result - line.above
      for piece in line.pieces:
        if piece.run.color.isSome:
          c.saved:
            c.setFill(piece.run.color.get)
            c.show(start + piece.x, baseline, piece.run)
        else:
          c.show(start + piece.x, baseline, piece.run)
      result -= line.height
