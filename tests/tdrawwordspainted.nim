## Pages of words that are painted over each other, compared with what was painted: every
## word is in the text, a second print of it only once, and no other word is. The pages
## are made from fixed seeds.
##
## Seen to fail on page 0 when letters are left out while they are joined. Each of these
## was taken out alone, and it failed: in draw/pieces.nim `rOver`, `rAccent` for an accent
## before its letter and for one after it, and the accent that `setLast` passes over; in
## draw/prints.nim the reach along the line, set to 0.12 em.

import std/[assertions, algorithm, strutils, unicode]
import nimPDFio/geometry
import nimPDFio/draw/[build, list, words]

const
  Pages = 5000 ## Of 12 places each, read in both orders.
  Size = 10.0
  Letters = ["0", "1", "6", "8", "a", "c", "n", "o", "s", "W", "i", "\u00B4", "\u00A8"]
  Widths = [0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 1.0, 0.278, 0.5, 0.5]
    ## About those of TeX's cmr10, whose accents are as wide as `o`.
  Shifts = [0.0, 0.02, 0.05, 0.09, 0.1, 0.11, 0.2, 0.29, 0.5] ## In em.
  Accented = ["canci\u00B4on", "cancio\u00B4n", "as\u00B4ia", "W\u00B4o", "\u00A8a"]
  AccentFirst = [true, false, true, false, true]
    ## Whether the accent is set before its letter or after it.

type
  Text = object ## What one place of a page has once or twice.
    letters: string
    accentFirst: bool

  Painted = object
    letters: string
    x: float

  Dice = object
    state: uint32

func next(dice: var Dice, most: int): int =
  dice.state = dice.state * 1664525 + 1013904223
  int(dice.state shr 16) mod most

func glyphsOf(text: Text, x, y: float): seq[Glyph] =
  ## The letters behind each other, each accent centred on its letter.
  var
    pen = x
    accents: seq[int]
  for rune in text.letters.runes:
    let info = Letters.find($rune)
    result.add Glyph(x: pen, y: y, info: info.int32)
    if rune.int32 > 127:
      accents.add result.high
    else:
      pen += Widths[info] * Size
  for at in accents:
    let letter = result[
      if text.accentFirst:
        at + 1
      else:
        at - 1
    ]
    result[at].x = letter.x + (Widths[letter.info] - Widths[result[at].info]) * Size / 2

func randomText(dice: var Dice): Text =
  if dice.next(4) == 0:
    let i = dice.next(Accented.len)
    result = Text(letters: Accented[i], accentFirst: AccentFirst[i])
  else:
    for _ in 0 .. dice.next(5):
      result.letters.add Letters[dice.next(4)]

func other(dice: var Dice, first: Text): Text =
  ## A number that differs from `first` in a digit or in its length, or is the same.
  result = first
  if first.letters.allCharsInSet(Digits):
    result.letters[dice.next(first.letters.len)] = Letters[dice.next(4)][0]
    case dice.next(3)
    of 0:
      result.letters.add Letters[dice.next(4)]
    of 1:
      if result.letters.len > 1:
        result.letters.setLen(result.letters.len - 1)
    else:
      discard

proc paint(b: var DrawBuilder, dice: var Dice, text: Text, x, y: float) =
  ## By one operator, by one for each letter, or by two.
  let
    glyphs = text.glyphsOf(x, y)
    cut = [glyphs.len, 1, max(1, glyphs.len div 2)][dice.next(3)]
  for first in countup(0, glyphs.high, cut):
    let run = b.addGlyphRun(
      glyphs.toOpenArray(first, min(first + cut, glyphs.len) - 1),
      GlyphRun(m: [Size.float32, 0, 0, Size]),
    )
    b.addItem(DrawItem(kind: dkGlyphs, data: run))

proc page(seed: int): tuple[list: DrawList, painted: seq[Painted]] =
  var
    dice = Dice(state: seed.uint32 * 2654435761'u32 + 1)
    b = initDrawBuilder(Box(x1: 400, y1: 400))
  discard b.addFont(DrawFont())
  for i, letter in Letters:
    discard b.addGlyphInfo(
      GlyphInfo(facts: SimpleCode(text: CodeText(text: letter), width: Widths[i]))
    )
  for cell in 0 ..< 12:
    let
      (x, y) = (20.0 + 90 * float(cell mod 4), 350.0 - 40 * float(cell div 4))
      first = dice.randomText
      shift = Shifts[dice.next(Shifts.len)]
      kind = dice.next(4)
    b.paint(dice, first, x, y)
    result.painted.add Painted(letters: first.letters, x: x)
    if kind > 0:
      let second =
        case kind
        of 1:
          first
        of 2:
          dice.other(first)
        else:
          dice.randomText
      b.paint(dice, second, x + shift * Size, y - dice.next(2).float)
      if shift == 0.5 and first.letters.runeLen - first.accentFirst.ord == 1:
        # It starts where the only letter of the first one ends, and goes on with it.
        result.painted[^1].letters.add second.letters
      elif second != first or shift >= 0.1:
        result.painted.add Painted(letters: second.letters, x: x + shift * Size)
  result.list = b.finish()

func named(letters: string, x: float): string =
  letters & " at " & x.formatFloat(ffDecimal, 1)

for seed in 0 ..< Pages:
  let (list, painted) = page(seed)
  var expected: seq[string]
  for word in painted:
    expected.add named(word.letters, word.x)
  expected.sort()
  for order in TextOrder:
    let text = list.pageText([true], TextRules(order: order))
    var given: seq[string]
    for word in text.words:
      given.add named(text.text[word.first ..< word.first + word.len], word.quad[0].x)
    given.sort()
    doAssert given == expected,
      "page " & $seed & "\npainted " & $expected & "\ngiven   " & $given
