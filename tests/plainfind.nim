## A plain search to hold `findText` against. It writes out every way in which a page can
## be read, three for each hyphen at a line end, and looks at every place of each. Too slow
## for more than a few such hyphens.

import std/[algorithm, sequtils, strutils, unicode]
import nimPDFio/geometry
import nimPDFio/draw/[find, words]

type
  Unit = object ## One letter, one hyphen or one run of blanks.
    letter: string
    first, stop: int
    endsLine, isAfterSoft, isDash, isHyphen: bool

  Place* = tuple[first, stop: int] ## The bytes of a match, `stop` not included.

const
  Alphabet* = [
    "a", "b", "f", "i", "-", " ", "\n", "\n\n", "\t", "\u00AD", "A", "\uFB01", "\uFB03",
    "\uFFFD", "\u2010", "s", "\u017F", "\uFB05", "t", "\u03C2", "\u03A3", "\u00DF",
    "\u1E9E", "\u0130", ".", "7", "\u2011", "\u2013", "\u2212", "'", "\u2019", "\"",
    "\u201C",
  ] ## What the texts for the plain search are made of.
  Letters = [("\uFB01", "f i"), ("\uFB03", "f f i"), ("\uFB05", "\u017F t")]
  Dashes* = ["-", "\u2010", "\u2011", "\u2012", "\u2013", "\u2014", "\u2212"]
  PlainSigns = [
    ("\u2010", "-"),
    ("\u2011", "-"),
    ("\u2012", "-"),
    ("\u2013", "-"),
    ("\u2014", "-"),
    ("\u2212", "-"),
    ("\u2018", "'"),
    ("\u2019", "'"),
    ("\u201A", "'"),
    ("\u201B", "'"),
    ("\u2032", "'"),
    ("\u201C", "\""),
    ("\u201D", "\""),
    ("\u201E", "\""),
    ("\u201F", "\""),
    ("\u2033", "\""),
  ]
  SmallLetters = [
    ("A", "a"),
    ("\u017F", "s"),
    ("\u03C2", "\u03C3"),
    ("\u03A3", "\u03C3"),
    ("\u1E9E", "\u00DF"),
    ("\u0130", "i"),
  ]
  InWord = [
    "a", "b", "f", "i", "A", "\uFFFD", "s", "\u017F", "t", "\u03C2", "\u03A3", "\u03C3",
    "\u00DF", "\u1E9E", "\u0130", "7",
  ]

func instead(table: openArray[(string, string)], letter: string): string =
  result = letter
  for (a, b) in table:
    if a == letter:
      result = b

func units(text: string, rules: FindRules): seq[Unit] =
  var at = 0
  for rune in text.runes:
    let
      letter = $rune
      stop = at + letter.len
    if letter == "\u00AD":
      result.add Unit(letter: letter, first: at, stop: stop)
    elif letter.isSpace:
      if result.len > 0 and result[^1].letter == " ":
        result[^1].stop = stop
        result[^1].endsLine = result[^1].endsLine or letter == "\n"
      else:
        result.add Unit(letter: " ", first: at, stop: stop, endsLine: letter == "\n")
    else:
      for part in Letters.instead(letter).split(' '):
        var alike = part
        if not rules.matchSigns:
          alike = PlainSigns.instead(alike)
        if not rules.matchCase:
          alike = SmallLetters.instead(alike)
        result.add Unit(
          letter: alike,
          first: at,
          stop: stop,
          isDash: letter in Dashes,
          isHyphen: letter in ["-", "\u2010"],
        )
    at = stop

func withoutSoftHyphens(units: seq[Unit], hyphensAlone: bool): seq[Unit] =
  ## Without the line ends too that follow one between two letters.
  var
    merged: seq[Unit]
    isAfterOne = false
  for unit in units:
    if unit.letter == "\u00AD":
      isAfterOne = true
    else:
      if unit.letter == " " and merged.len > 0 and merged[^1].letter == " ":
        merged[^1].stop = unit.stop
        merged[^1].endsLine = merged[^1].endsLine or unit.endsLine
      else:
        merged.add unit
        merged[^1].isAfterSoft = isAfterOne
      isAfterOne = false
  func isGap(unit: Unit): bool =
    unit.letter == " " or unit.isDash and not hyphensAlone

  for i, unit in merged:
    let goesOn =
      unit.isAfterSoft and unit.endsLine and i > 0 and i < merged.high and
      not merged[i - 1].isGap and not merged[i + 1].isGap
    if not goesOn:
      result.add unit

func readings(units: seq[Unit]): seq[seq[Unit]] =
  ## Every way to read the page: `x-|y` as it stands, as `x-y` and as `xy`.
  result = @[newSeq[Unit]()]
  var i = 0
  while i < units.len:
    let isParted =
      i > 0 and i + 2 < units.len and units[i].isHyphen and not units[i - 1].isDash and
      units[i - 1].letter != " " and units[i + 1].endsLine and not units[i + 2].isDash
    if isParted:
      result =
        result.mapIt(it & units[i] & units[i + 1]) & result.mapIt(it & units[i]) & result
      i += 2
    else:
      for reading in result.mitems:
        reading.add units[i]
      inc i

func plainFind*(text, what: string, rules: FindRules): seq[Place] =
  ## What `findText` has to find, for texts of `Alphabet`.
  let
    hyphensAlone =
      what.runes.toSeq.allIt($it in Dashes or $it == "\u00AD" or it.isWhiteSpace)
    needle = what.units(rules).withoutSoftHyphens(hyphensAlone)
  var places: seq[Place]
  if needle.anyIt(it.letter != " "):
    for page in text.units(rules).withoutSoftHyphens(hyphensAlone).readings:
      for at in 0 .. page.len - needle.len:
        let last = at + needle.high
        var fits = true
        for i, unit in needle:
          fits = fits and unit.letter == page[at + i].letter
        if rules.wholeWords:
          fits =
            fits and
            not (at > 0 and page[at - 1].letter in InWord and page[at].letter in InWord)
          fits =
            fits and
            not (
              last < page.high and page[last].letter in InWord and
              page[last + 1].letter in InWord
            )
        if fits:
          places.add (page[at].first, page[last].stop)
  places.sort()
  result = @[]
  for place in places:
    if result.len == 0 or place.first >= result[^1].stop:
      result.add place

func asPage*(text: string): PageText =
  ## A page with this text. Its words stand on lines 20 points apart, at 10 for each byte,
  ## and every second one is twice as large.
  result = PageText(text: text)
  var
    at = 0
    line = -1'i32
    isNewLine = true
  for rune in text.runes:
    let size = rune.size
    if rune.isWhiteSpace:
      isNewLine = isNewLine or rune in ['\n'.Rune, '\t'.Rune]
    else:
      if isNewLine:
        inc line
        result.lines.add PageLine(first: result.words.len.int32)
      if isNewLine or result.words[^1].first + result.words[^1].len < at:
        result.words.add Word(first: at.int32, line: line)
        inc result.lines[line].count
      isNewLine = false
      result.words[^1].len = int32(at + size) - result.words[^1].first
    at += size
  for n, word in result.words.mpairs:
    let
      (x0, x1) = (10 * word.first.float32, 10 * float32(word.first + word.len))
      (y0, y1) =
        (-20 * word.line.float32, -20 * word.line.float32 + 5 + 5 * float32(n mod 2))
    word.quad = [
      Point(x: x0, y: y0), Point(x: x1, y: y0), Point(x: x1, y: y1), Point(x: x0, y: y1)
    ]
  for line in result.lines.mitems:
    line.quad = result.words[line.first].quad

proc checkFound*(text, what: string, rules: FindRules): int =
  ## Holds `findText` against the plain search, and its quads against the words that each
  ## match touches. Returns how many matches there are.
  let
    page = text.asPage
    found = page.findText(what, rules)
    context = text.escape & " " & what.escape & " " & $rules
  doAssert found.mapIt((first: it.first.int, stop: int(it.first + it.len))) ==
    plainFind(text, what, rules), context & " " & $found
  for match in found:
    var boxes: seq[array[4, float32]]
    var line = -1'i32
    for word in page.words:
      if word.first < match.first + match.len and word.first + word.len > match.first:
        let box = [word.quad[0].x, word.quad[0].y, word.quad[2].x, word.quad[2].y]
        if word.line != line:
          boxes.add box
          line = word.line
        else:
          boxes[^1] = [
            min(boxes[^1][0], box[0]),
            min(boxes[^1][1], box[1]),
            max(boxes[^1][2], box[2]),
            max(boxes[^1][3], box[3]),
          ]
    doAssert match.quads.mapIt([it[0].x, it[0].y, it[2].x, it[2].y]) == boxes, context
  result = found.len
