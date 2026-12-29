## Finds a text in the words of a page.
##
## The page and what is looked for are folded alike, into characters that compare equal
## when they count as the same. The search goes by the solid ones, which are no hyphens.
## What stands between two of them is compared only where all the solid ones agree, as a
## hyphen at a line end can be read in more than one way.

import std/[fenv, math, unicode]
from std/strutils import Whitespace, continuesWith, toLowerAscii
import ../geometry
import ./words

type
  FindRules* = object ## What counts as the same text. The default finds the most.
    matchCase*: bool ## `Depth` does not find `DEPTH`.
    wholeWords*: bool
      ## `line` does not find `lines`. Letters, digits from 0 to 9, accents and U+FFFD make
      ## a word, so `known` finds a part of `well-known`.
    matchSigns*: bool ## `-` does not find an en dash, nor `'` a curly quote.

  TextMatch* = object ## One place where the text stands.
    page*: int = -1
      ## That of the `PageText`: counted from 0, or -1 where it is not known.
    first*, len*: int32
      ## Its bytes in `PageText.text`. A ligature that it touches is in it whole.
    quads*: seq[Quad]
      ## One for each line it stands on, around the whole words that it touches there.

  Char = object
    rune: Rune ## Folded. A run of blanks is one `Blank`.
    first, stop: int32
      ## Its bytes, `stop` not included. The letters of a ligature have the same.

  Key = object ## A solid character, or a blank alone between two of them.
    at: int32 ## Index in `chars`.
    firm: int32
      ## How many gaps there are up to here that can be read in one way only. A gap is
      ## what stands between two keys: hyphens, and blanks beside them.

  Folded = object
    chars: seq[Char]
    keys: seq[Key]

  Needle = object ## What is looked for.
    text: Folded
    gaps: seq[int32] ## The keys that have a gap before them.
    borders: seq[int32]
      ## For each key, how many keys that end there are also the first ones.
    hyphensAreSolid: bool

const
  Blank = Rune(' ')
  Hyphen = Rune('-')
  TrueHyphenBytes = "\u2010"
  SoftHyphen = Rune(0xAD)
  SoftHyphenBytes = "\u00AD"
  Unknown = Rune(0xFFFD)
  Ligatures: array[0xFB00 .. 0xFB06, string] =
    ["ff", "fi", "fl", "ffi", "ffl", "\u017Ft", "st"]

# Folding

func nextRune(text: string, i: var int): Rune =
  ## The character at `i`, which moves behind it. A byte that is no UTF-8 is U+FFFD.
  let size = min(text.runeLenAt(i), text.len - i)
  if size == 1 and text[i] < '\x80' or
      size > 1 and validateUtf8(text.toOpenArray(i, i + size - 1)) < 0:
    fastRuneAt(text, i, result)
  else:
    result = Unknown
    inc i

func isBlank(rune: Rune): bool {.inline.} =
  if rune.int < 0x80:
    rune.char in Whitespace
  else:
    rune.isWhiteSpace

func smallLetter(rune: Rune): Rune {.inline.} =
  if rune.int < 0x80:
    Rune(rune.char.toLowerAscii)
  else:
    # By way of the capital, as `ς` and `σ` share only that.
    rune.toUpper.toLower

func isDash(rune: Rune): bool {.inline.} =
  rune == Hyphen or rune.int in 0x2010 .. 0x2014 or rune.int == 0x2212

func plainQuote(rune: Rune): Rune {.inline.} =
  ## The quote of a keyboard that stands for one of print; any other character as it is.
  case rune.int
  of 0x2018 .. 0x201B, 0x2032:
    Rune('\'')
  of 0x201C .. 0x201F, 0x2033:
    Rune('"')
  else:
    rune

func isHyphenAt(text: string, first: int32): bool {.inline.} =
  ## Whether a hyphen stands here, `-` or U+2010: writers set no other dash at a line end
  ## for a word that goes on.
  text[first] == '-' or text.continuesWith(TrueHyphenBytes, first)

func addSolid(f: var Folded, text: string, c: Char) =
  ## Adds a solid character as a key. What stands before it is known only now.
  var firm = 0'i32
  if f.keys.len > 0:
    let
      before = f.chars[^1]
      gap = f.chars.high - f.keys[^1].at
      hasLineEnd = gap > 0 and '\n' in text.toOpenArray(before.first, before.stop - 1)
    firm = f.keys[^1].firm
    if gap == 1 and before.rune == Blank:
      let start = max(0, before.first - SoftHyphenBytes.len)
      if hasLineEnd and text.continuesWith(SoftHyphenBytes, start):
        f.chars.setLen(f.chars.high) # The file says that the word goes on.
      else:
        f.keys.add Key(at: f.chars.high.int32, firm: firm)
    elif gap > 0:
      # Two of them, the last with a line end, are a dash and a blank.
      firm += int32(
        not (gap == 2 and hasLineEnd and text.isHyphenAt(f.chars[^2].first))
      )
  f.keys.add Key(at: f.chars.len.int32, firm: firm)
  f.chars.add c

func folded(text: string, rules: FindRules, hyphensAreSolid: bool): Folded =
  func fold(rune: Rune): Rune =
    if rules.matchCase: rune else: rune.smallLetter

  # No character has fewer bytes than letters.
  result = Folded(chars: newSeqOfCap[Char](text.len), keys: newSeqOfCap[Key](text.len))
  var i = 0
  while i < text.len:
    let
      first = i.int32
      rune = text.nextRune(i)
    if rune.isBlank:
      if result.chars.len > 0 and result.chars[^1].rune == Blank:
        result.chars[^1].stop = i.int32
      else:
        result.chars.add Char(rune: Blank, first: first, stop: i.int32)
    elif rune.isDash:
      let dash =
        Char(rune: if rules.matchSigns: rune else: Hyphen, first: first, stop: i.int32)
      if hyphensAreSolid:
        result.addSolid(text, dash)
      else:
        result.chars.add dash
    elif rune.int in Ligatures.low .. Ligatures.high:
      # A name of its own: Nim 2.4.4 crashes in `runes` of an element of a constant.
      let letters = Ligatures[rune.int]
      for letter in letters.runes:
        result.addSolid(text, Char(rune: fold(letter), first: first, stop: i.int32))
    elif rune != SoftHyphen:
      let sign = if rules.matchSigns: rune else: rune.plainQuote
      result.addSolid(text, Char(rune: fold(sign), first: first, stop: i.int32))

func runeOf(f: Folded, key: int): Rune {.inline.} =
  f.chars[f.keys[key].at].rune

func gapBefore(f: Folded, key: int): int {.inline.} =
  ## How many characters stand between a key and the one before.
  f.keys[key].at - f.keys[key - 1].at - 1

func isLineEnd(f: Folded, key: int): bool {.inline.} =
  ## Whether a hyphen at a line end stands before the key: a hyphen and a blank, which can
  ## also be read as the hyphen alone or as nothing.
  key > 0 and f.gapBefore(key) > 0 and f.keys[key].firm == f.keys[key - 1].firm

func toNeedle(what: string, rules: FindRules): Needle =
  ## Has no keys when `what` is empty, all blank or no UTF-8.
  result = Needle()
  if validateUtf8(what) < 0:
    result.text = what.folded(rules, hyphensAreSolid = false)
    if result.text.keys.len == 0:
      result.hyphensAreSolid = true
      result.text = what.folded(rules, hyphensAreSolid = true)
  var border = 0'i32
  for key in 0 ..< result.text.keys.len:
    if key > 0:
      if result.text.gapBefore(key) > 0:
        result.gaps.add key.int32
      while border > 0 and result.text.runeOf(border) != result.text.runeOf(key):
        border = result.borders[border - 1]
      border += int32(result.text.runeOf(border) == result.text.runeOf(key))
    result.borders.add border

# Searching

iterator places(page: Folded, needle: Needle): int =
  ## Each key of the page from which on the keys are those of the needle (Knuth, Morris
  ## and Pratt: no key of the page is looked at again).
  let size = needle.text.keys.len
  var same = 0
  for key in 0 ..< page.keys.len:
    let rune = page.runeOf(key)
    while same > 0 and (same == size or needle.text.runeOf(same) != rune):
      same = needle.borders[same - 1]
    same += int(needle.text.runeOf(same) == rune)
    if same == size:
      yield key - size + 1

func gapFits(page: Folded, at: int, needle: Folded, key: int): bool =
  ## Whether what stands before a key of the page can be read as what stands before `key`
  ## in the needle. Either can be nothing.
  let size = needle.gapBefore(key)
  if page.gapBefore(at) == size:
    result = true
    for n in 1 .. size:
      if page.chars[page.keys[at].at - n].rune !=
          needle.chars[needle.keys[key].at - n].rune:
        return false
  else:
    # One alone is a dash, as a blank is a key: it has to be the hyphen of the page.
    result =
      size <= 1 and page.isLineEnd(at) and (
        size == 0 or
        page.chars[page.keys[at].at - 2].rune ==
        needle.chars[needle.keys[key].at - 1].rune
      )

func gapsFit(page: Folded, place: int, needle: Needle, misfit: var int): bool =
  ## Whether the page has the gaps of the needle and no others. `misfit` is the key of the
  ## page whose gap did not fit the last time.
  let firm = page.keys[place + needle.text.keys.high].firm - page.keys[place].firm
  # A gap in the way of one place is mostly in the way of the next ones too. Without this
  # first look, all gaps are compared at each place of a page that nearly repeats them.
  result =
    firm <= needle.gaps.len and
    (misfit <= place or page.gapFits(misfit, needle.text, misfit - place))
  if result:
    var met = 0
    # From the end, as the last misfit is in the way for longest.
    for n in countdown(needle.gaps.high, 0):
      let at = place + needle.gaps[n]
      if not page.gapFits(at, needle.text, needle.gaps[n]):
        misfit = at
        return false
      met += int(not page.isLineEnd(at))
    result = met == firm

func startAt(page: Folded, place: int, needle: Folded): int =
  ## The character of the page with which the needle starts, its hyphens and blanks before
  ## the first key included, or -1 when others stand there.
  let
    lead = needle.keys[0].at.int
    at = page.keys[place].at.int
  if lead == 1 and page.isLineEnd(place) and
      page.chars[at - 2].rune == needle.chars[0].rune:
    result = at - 2
  else:
    result = at - lead
    # Backwards, to stop where the gap of the page does.
    for n in 1 .. lead:
      if n > at or page.chars[at - n].rune != needle.chars[lead - n].rune:
        return -1

func endAt(page: Folded, place: int, needle: Folded): int =
  ## The character of the page with which the needle ends, or -1.
  let
    last = needle.keys[^1].at.int
    at = page.keys[place + needle.keys.high].at.int
  result = at + needle.chars.high - last
  for n in 1 .. needle.chars.high - last:
    if at + n > page.chars.high or page.chars[at + n].rune != needle.chars[last + n].rune:
      return -1

func isInWord(rune: Rune): bool =
  rune == Unknown or rune.int in '0'.ord .. '9'.ord or rune.isAlpha or rune.isCombining

func isWhole(page: Folded, start, last: int): bool =
  ## Whether no word goes on beyond these two characters.
  func isJoined(a, b: int): bool =
    page.chars[a].rune.isInWord and page.chars[b].rune.isInWord

  not (start > 0 and isJoined(start - 1, start)) and
    not (last < page.chars.high and isJoined(last, last + 1))

# Quads

func direction(a, b: Point): tuple[x, y: float64] =
  ## Of length 1, or 0 when the points are the same.
  let
    x = b.x.float64 - a.x.float64
    y = b.y.float64 - a.y.float64
    length = hypot(x, y)
  if length > 0:
    result = (x / length, y / length)
  else:
    result = (0.0, 0.0)

func around(a, b, line: Quad): Quad =
  ## The smallest rectangle around two words that lies as their line does.
  let up = direction(line[0], line[3])
  var along = direction(line[0], line[1])
  if along == (0.0, 0.0):
    along = (up.y, -up.x) # Without a height too, all is one point.
  let
    side = if along.x * up.y - along.y * up.x < 0: -1.0 else: 1.0 # Mirrored text.
    rise = (x: -along.y * side, y: along.x * side)

  func measure(p: Point, way: tuple[x, y: float64]): float64 =
    (p.x.float64 - line[0].x) * way.x + (p.y.float64 - line[0].y) * way.y

  func bounded(value: float64): float32 =
    const Largest = maximumPositiveValue(float32).float64
    float32(clamp(value, -Largest, Largest))

  func corner(x, y: float64): Point =
    Point(
      x: bounded(line[0].x + x * along.x + y * rise.x),
      y: bounded(line[0].y + x * along.y + y * rise.y),
    )

  let
    start = min(a[0].measure(along), b[0].measure(along))
    stop = max(a[1].measure(along), b[1].measure(along))
    below = min(a[0].measure(rise), b[0].measure(rise))
    above = max(a[3].measure(rise), b[3].measure(rise))
  [corner(start, below), corner(stop, below), corner(stop, above), corner(start, above)]

func quadsOf(t: PageText, first, stop: int32, word: var int): seq[Quad] =
  ## The quads of the words with bytes in `first ..< stop`. `word` moves on to the first
  ## of them.
  while word < t.words.len and t.words[word].first + t.words[word].len <= first:
    inc word
  result = @[]
  var
    n = word
    line = -1'i32
  while n < t.words.len and t.words[n].first < stop:
    let quad = t.words[n].quad
    if t.words[n].line == line:
      result[^1] = around(result[^1], quad, t.lines[line].quad)
    else:
      result.add quad
      line = t.words[n].line
    inc n

func findText*(t: PageText, what: string, rules = FindRules()): seq[TextMatch] =
  ## Every place of `what` in the page, in the order of its text. None overlaps another:
  ## `aa` stands twice in `aaaa`.
  ##
  ## A blank in `what` stands for any gap between words, a tab and a line end too, also at
  ## its start and end: `line ` does not find the last word of the page. An empty `what`
  ## finds nothing, nor does one of blanks alone or one that is no UTF-8.
  ##
  ## Letter case does not count, by the pairs of `std/unicode`: `ς` finds `Σ`, but `ss`
  ## does not find `ß`. A ligature from U+FB00 to U+FB06 is the same as its letters.
  ##
  ## A soft hyphen (U+00AD) never counts, and a word goes on behind one at a line end. A
  ## word parted there by `-` or a true hyphen (U+2010) is found with the hyphen and
  ## without: `exam-ple` and `example`.
  ##
  ## Unless `matchSigns`, dashes and quotes of a kind count as the same: `-` with the
  ## hyphens and dashes U+2010 to U+2014 and the minus U+2212; `'` with the curly single
  ## quotes U+2018 to U+201B and the prime U+2032; `"` with the curly double quotes U+201C
  ## to U+201F and the double prime U+2033.
  ##
  ## Vertical writing is given one letter a line, so its words are found only with blanks
  ## between the letters.
  ##
  ## Takes time in step with the length of the page, whatever the length of `what`. Only a
  ## `what` with many hyphens can take longer, on a page that repeats most of it.
  result = @[]
  let needle = what.toNeedle(rules)
  if needle.text.keys.len > 0:
    let page = t.text.folded(rules, needle.hyphensAreSolid)
    var
      behind = 0'i32 ## Where the last match ends.
      word, misfit = 0
    for place in page.places(needle):
      # Asked first, as comparing the gaps takes longer.
      if page.chars[page.keys[place].at].first >= behind:
        if page.gapsFit(place, needle, misfit):
          let
            start = page.startAt(place, needle.text)
            last = page.endAt(place, needle.text)
          if start >= 0 and last >= 0:
            let
              first = page.chars[start].first
              stop = page.chars[last].stop
            if first >= behind and (not rules.wholeWords or page.isWhole(start, last)):
              result.add TextMatch(
                page: t.page,
                first: first,
                len: stop - first,
                quads: t.quadsOf(first, stop, word),
              )
              behind = stop
