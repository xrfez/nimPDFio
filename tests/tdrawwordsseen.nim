## Text that is printed twice, and text that is cut away or lies off the page. The texts
## expected here are worked out by hand: Courier's letters and its blank are 0.6 em wide.
##
## Each check was taken out alone, and the block named here failed:
##
## In draw/prints.nim:
## offsets: both distances, and the cells beside that of the letter
## atAnyAngle: the slack for rounding, the frame
## sizesAndFonts: the size along and across, and the cells of a size a rounding away
## fontsOfTheSystem, crowdedPlace: half the width of thin letters
## wordsInOneSlot: the most letters that are compared
## verticalWriting: the direction of a column
##
## In draw/pieces.nim:
## bothKept: `keepTwice` for a word and for a letter
## letterByLetter, overAnotherWord: a whole word, whatever operators paint it
## noLetterLost: every word `keepTwice` gives is in the text
## ordersOfPrints: a word goes on across operators, and ends at a blank, a gap and a step back
## overTheLastLetter: a letter with a width that starts where the last one does
## comparisonAsks: `stop` inside the comparison
## withoutWidth: letters that stand in one place
## clippedGroup: the start and the end of a group
## millionInOnePlace: each question to `stop` while letters are gathered
##
## In draw/words.nim:
## offThePage: `keepUnseen`
## whatIsNoted, unseenAndTwice: what a second print tells about the first, and the notes
## that count only what is given
## halfOffInPieces: that the parts of a word are seen together
## unseenBetween: how pieces go on when one between them is left out, and the count of
## lines over others, which starts anew
## everyStepAsks: each question to `stop` after the pieces, with `everyStepAsks` of
## tdrawwords.nim
##
## In draw/seen.nim:
## offsets, offThePage: a page that is not known, the two directions, an edge alone
## clips: the page and the clip together, one without an area; fontsOfTheSystem: none
## turnedText: the box around turned text

import std/[assertions, math, os, strutils]
from std/unicode import Rune
import nimPDFio/[geometry, limits, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[build, interpret, list, words]
import nimPDFio/fonts/sfnt
import ./fuzz/fdrawpage

const Resources = """<</Font<<
/C<</Subtype/Type1/BaseFont/Courier/Encoding/WinAnsiEncoding>>
/B<</Subtype/Type1/BaseFont/Courier-Bold/Encoding/WinAnsiEncoding>>
/H<</Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>
/M<</Subtype/Type1/BaseFont/My/FirstChar 65/Widths[0 0 500 50]/Encoding<</Differences[65/acute/e/g36/space]>>>>
/V 8 0 R
>>/ExtGState<</Half<</ca 0.5>>>>/XObject<</F 10 0 R>>>>"""
  ## `/M` has A an accent and B an `e`, both without a width, C without a text, and D a
  ## blank of 0.05 em.

const More = [
  "<</Subtype/Type0/BaseFont/Down/Encoding/Identity-V/ToUnicode 9 0 R" &
    "/DescendantFonts[<</Subtype/CIDFontType2/DW 500>>]>>",
  "<</Length 109>>stream\n" &
    "1 begincodespacerange <0000> <FFFF> endcodespacerange 2 beginbfchar <0001> <0061> <0002> <0062> endbfchar    " &
    "\nendstream",
  # A form with a group, whose text is to the right of x 40.
  "<</Type/XObject/Subtype/Form/BBox[0 0 200 200]/Group<</S/Transparency>>/Resources" &
    "<</Font<</C<</Subtype/Type1/BaseFont/Courier/Encoding/WinAnsiEncoding>>>>>>" &
    "/Length 62>>stream\nBT /C 10 Tf 1 0 0 1 10 50 Tm (in) Tj 1 0 0 1 60 50 Tm (out) Tj ET \nendstream",
]

proc listOf(content: string): DrawList =
  ## The page of 100 by 100 points that `content` draws.
  var r = openPdf(pageFile([content], Resources, More))
  r.drawList(r.page(r.readPages, 0), r.layers).list

const
  Every = TextRules(keepTwice: true, keepUnseen: true)
  Sheet = Box(x1: 100, y1: 100) ## The page of `listOf`.

proc read(content: string, rules = TextRules(), page = EmptyBox): PageText =
  listOf(content).pageText([true], rules, page)

func counted(page: PageText, kind: TextNoteKind): int =
  for note in page.notes:
    if note.kind == kind:
      result += note.count

proc gives(content, expected: string, twice = 0, unseen = 0, page = EmptyBox) =
  ## Checks the text by content, what is counted, and that both orders have the same
  ## words.
  for order in TextOrder:
    let text = content.read(TextRules(order: order), page)
    if order == toContent:
      doAssert text.text == expected, escape(text.text) & " from " & content
    doAssert text.words.len == expected.splitWhitespace.len, escape(text.text)
    doAssert text.counted(tnTwice) == twice, $text.notes & " from " & content
    doAssert text.counted(tnUnseen) == unseen, $text.notes & " from " & content

func at(x, y: float, shown: string, font = "/C 10"): string =
  ## Shows a string at a place, or an array.
  let operator = if shown.startsWith('['): " TJ " else: " Tj "
  "BT " & font & " Tf 1 0 0 1 " & $x & " " & $y & " Tm " & shown & operator & "ET "

func turned(degrees, x, y: float, shown: string): string =
  result = "BT /C 10 Tf "
  let (s, c) = (sin(degrees.degToRad), cos(degrees.degToRad))
  for number in [c, s, -s, c, x, y]:
    result.add number.formatFloat(ffDecimal, 6) & " "
  result.add "Tm " & shown & " Tj ET "

# Printed twice

block offsets:
  # By less than 0.1 em along the line and 0.2 em across it, to every side. Exactly 0.1 em
  # along is another letter.
  for (along, isAgain) in {
    0.0: true, 0.5: true, 0.99: true, 1.0: false, 1.05: false, 1.1: false
  }:
    for sign in [-1.0, 1.0]:
      let content = at(20, 50, "(abc)") & at(20 + sign * along, 50, "(abc)")
      if isAgain:
        gives content, "abc", twice = 3
      else:
        doAssert content.read.text.count("abc") == 2 and content.read.notes.len < 2
        doAssert content.read.counted(tnTwice) == 0
  for (across, isAgain) in {0.0: true, 1.0: true, 2.0: true, 2.1: false}:
    for sign in [-1.0, 1.0]:
      let content = at(20, 50, "(abc)") & at(20, 50 + sign * across, "(abc)")
      if isAgain:
        gives content, "abc", twice = 3
      else:
        doAssert content.read.text.count("abc") == 2
        doAssert content.read.counted(tnTwice) == 0
  # Both ways at once, and beside the edges of the cells, which are 16 points wide.
  for x in [15.0, 15.5, 16, 31.5, 32]:
    for y in [15.0, 16, 31, 32, 33]:
      gives at(x, y, "(ab)") & at(x + 0.9, y - 2, "(ab)"), "ab", twice = 2
      gives at(x, y, "(ab)") & at(x - 0.9, y + 2, "(ab)"), "ab", twice = 2

block atAnyAngle:
  for degrees in [30.0, 90, 180]:
    let along = (x: cos(degrees.degToRad), y: sin(degrees.degToRad))
    gives turned(degrees, 50, 50, "(ab cd)") &
      turned(degrees, 50 + 0.9 * along.x, 50 + 0.9 * along.y, "(ab cd)"),
      "ab cd", twice = 4
    doAssert read(
      turned(degrees, 50, 50, "(abc)") &
        turned(degrees, 50 + 1.5 * along.x, 50 + 1.5 * along.y, "(abc)")
    )
      .counted(tnTwice) == 0
  # At another angle it is other text, also where both directions are measured from.
  doAssert read(at(0, 0, "(a)") & turned(30, 0, 0, "(a)")).counted(tnTwice) == 0

block ordersOfPrints:
  # A letter, a word, a line or a page is printed before its second print.
  gives at(20, 50, "(a)") & at(20.3, 50, "(a)") & at(26, 50, "(b)") & at(
    26.3, 50, "(b)"
  ), "ab", twice = 2
  # Pieces of a word, each printed twice before the next, are no whole words: both are given.
  gives at(20, 50, "(ab)") & at(20.3, 50, "(ab)") & at(32, 50, "(cd)") &
    at(32.3, 50, "(cd)"), "ab\tabcd\tcd"
  gives at(20, 50, "(ab cd)") & at(20.3, 50, "(ab cd)") & at(20, 38, "(ef)") &
    at(20.3, 38, "(ef)"), "ab cd\nef", twice = 6
  gives at(20, 50, "(ab cd)") & at(20, 38, "(ef)") & at(60, 10, "(other)") &
    at(20.3, 50, "(ab cd)") & at(20.3, 38, "(ef)"), "ab cd\nef\n\nother", twice = 6
  # Within one operator, each letter for itself.
  gives at(20, 50, "[(a)570(ab)570(b)]"), "ab", twice = 2
  gives at(20, 50, "[(ton)1800(ton)]"), "ton", twice = 3
  # In other pieces than the first time.
  gives at(20, 50, "(hello)") & at(20.3, 50, "(he)") & at(32.3, 50, "(llo)"),
    "hello", twice = 5
  gives at(20, 50, "(he)") & at(32, 50, "(llo)") & at(20.3, 50, "(hello)"),
    "hello", twice = 5
  # Only the words that are there already are left out.
  gives at(20, 50, "(ab)") & at(20.3, 50, "(ab cd)"), "ab cd", twice = 2

block threePrints:
  gives at(20, 50, "(ab)") & at(20.4, 50, "(ab)") & at(20.8, 50, "(ab)"),
    "ab", twice = 4
  gives at(20, 50, "(ab)") & at(19.5, 50, "(ab)") & at(20.5, 50, "(ab)"),
    "ab", twice = 4
  gives at(20, 50, "[(a)570(a)570(ab)570(b)570(b)]"), "ab", twice = 4

block sizesAndFonts:
  # The same letter in another font is there twice, one in another size is not.
  gives at(20, 50, "(ab)") & at(20.3, 50, "(ab)", "/B 10"), "ab", twice = 2
  gives at(20, 50, "(a)") & at(20.3, 50, "(a)", "/H 10"), "a", twice = 1
  gives at(20, 50, "(ab)") & at(20.3, 50, "(ab)", "/C 10.05"), "ab", twice = 2
  for size in ["/C 9", "/C 11", "/C 20"]:
    let page = read(at(20, 50, "(ab)") & at(20, 50, "(ab)", size))
    doAssert page.text.count("ab") == 2 and page.counted(tnTwice) == 0
  # The size just above and just below a power of two.
  gives at(20, 50, "(ab)", "/C 15.99") & at(20, 50, "(ab)", "/C 16.01"), "ab", twice = 2
  gives at(20, 50, "(ab)", "/C 16.01") & at(20, 50, "(ab)", "/C 15.99"), "ab", twice = 2
  # Narrowed by Tz, which counts along the line only.
  let narrow = "BT /C 10 Tf 50 Tz 1 0 0 1 "
  gives narrow & "20 50 Tm (ab) Tj ET " & narrow & "20.4 52 Tm (ab) Tj ET", "ab", 2
  # 0.5 points is 0.1 em of the narrowed size: another letter, not a second print.
  doAssert read(narrow & "20 50 Tm (ab) Tj ET " & narrow & "20.5 50 Tm (ab) Tj ET").words.len ==
    2
  doAssert read(narrow & "20 50 Tm (ab) Tj ET " & narrow & "20.6 50 Tm (ab) Tj ET").words.len ==
    2
  # A letter as high but wider, and one as wide but lower, are of another size.
  for other in ["100 Tz /C 10", "100 Tz /C 5"]:
    let page = read(narrow & "20 50 Tm (a) Tj ET " & at(20, 50, "(a)", other))
    doAssert page.text.count('a') == 2 and page.counted(tnTwice) == 0

block overAnotherWord:
  # Letters in common are no second print when the word is another.
  gives at(20, 50, "(ton)") & at(20, 50, "(ten)"), "ton\tten"
  gives at(20, 50, "(1,250)") & at(20, 50, "(1,300)"), "1,250\t1,300"
  gives at(20, 50, "[(ton)1800(ten)]"), "ton\tten"

block letterByLetter:
  # Whatever operators paint a word, other text over it loses no letter.
  func spelled(x: float, word: string): string =
    for i, letter in word:
      result.add at(x + 6 * i.float, 50, "(" & letter & ")")

  for (under, over) in [("10", "16"), ("ton", "ten"), ("10", "106"), ("106", "10")]:
    for content in [
      spelled(20, under) & spelled(20, over),
      at(20, 50, "(" & under & ")") & spelled(20, over),
      spelled(20, under) & at(20, 50, "(" & over & ")"),
    ]:
      gives content, under & "\t" & over
  # A whole word again is one: by letters, by one operator, half and half.
  for content in [
    spelled(20, "ton") & spelled(20.3, "ton"),
    at(20, 50, "(ton)") & spelled(20.3, "ton"),
    spelled(20, "ton") & at(20.3, 50, "(ton)"),
    spelled(20, "ton") & at(20.3, 50, "(t)") & at(26.3, 50, "(on)"),
  ]:
    gives content, "ton", twice = 3
  gives spelled(20, "ton") & spelled(20, "ten") & spelled(20, "ten"), "ton\tten", 3

proc paintedOver(seed: int): DrawList =
  ## Words of 2 to 5 letters painted over each other at two places, each by one operator,
  ## by letters of its own, or half and half, in either paint order.
  var
    state = seed.uint32 * 2654435761'u32 + 1
    b = initDrawBuilder(Sheet)

  proc next(most: int): int =
    state = state * 1664525 + 1013904223
    int(state shr 16) mod most

  let font = b.addFont(DrawFont())
  for letter in 'a' .. 'e':
    discard b.addGlyphInfo(
      GlyphInfo(facts: SimpleCode(text: CodeText(text: $letter), width: 0.6))
    )
  type Painted = object
    glyphs: seq[Glyph]
    cut: int

  var words: seq[Painted]
  for word in 0 .. 1 + next(3):
    var glyphs: seq[Glyph]
    let (x, y) = (20 + 0.3 * next(2).float, 50 - 1.0 * next(2).float)
    for i in 0 .. 1 + next(4):
      glyphs.add Glyph(x: x + 6 * i.float, y: y, info: next(5).int32)
    words.add Painted(glyphs: glyphs, cut: [glyphs.len, 1, glyphs.len div 2][next(3)])
  if next(2) == 1:
    var flipped: seq[Painted]
    for i in countdown(words.high, 0):
      flipped.add words[i]
    words = flipped
  for word in words:
    var first = 0
    while first < word.glyphs.len:
      let run = b.addGlyphRun(
        word.glyphs.toOpenArray(first, min(first + word.cut, word.glyphs.len) - 1),
        GlyphRun(font: font, m: [10, 0, 0, 10]),
      )
      b.addItem(DrawItem(kind: dkGlyphs, data: run))
      first += word.cut
  b.finish()

block noLetterLost:
  # Every word that `keepTwice` gives is in the text, unless an equal one stands there,
  # and the text has no other word.
  func isThere(page: PageText, text: string, word: Word): bool =
    for other in page.words:
      if page.text[other.first ..< other.first + other.len] == text and
          abs(other.quad[0].x - word.quad[0].x) < 1.06 and
          abs(other.quad[0].y - word.quad[0].y) < 2.06:
        return true

  for seed in 0 ..< 20_000:
    let l = paintedOver(seed)
    for order in TextOrder:
      let
        all = l.pageText([true], TextRules(order: order, keepTwice: true))
        once = l.pageText([true], TextRules(order: order))
      for word in all.words:
        let text = all.text[word.first ..< word.first + word.len]
        doAssert once.isThere(text, word), $seed & " lost " & text & " of " & all.text
      for word in once.words:
        let text = once.text[word.first ..< word.first + word.len]
        doAssert all.isThere(text, word), $seed & " made " & text & " of " & all.text

block overTheLastLetter:
  # A digit over the last one is no accent. Both words are given, and `keepTwice` too.
  let content = at(20, 50, "(1)") & at(20, 50, "(16)")
  gives content, "1\t16"
  doAssert content.read(TextRules(keepTwice: true)).text == "1\t16"

block tightLetters:
  # Helvetica's `l` is 0.222 em wide and `1` is 0.556 em. Set at half their width or a little
  # more they are still two.
  gives at(20, 50, "(ll)", "/H 10"), "ll"
  gives at(20, 50, "(11)", "/H 10"), "11"
  gives at(20, 50, "[(l)105(l)105(l)]", "/H 10"), "lll"
  gives at(20, 50, "(l)", "/H 10") & at(21.17, 50, "(l)", "/H 10"), "ll"

block withoutWidth:
  # These stand in one place, though they follow each other.
  gives at(20, 50, "(BB)", "/M 10"), "ee"
  gives at(20, 50, "(BB)", "/M 10") & at(20.3, 50, "(BB)", "/M 10"), "ee", twice = 2
  gives at(20, 50, "(aab)", "/C 0"), "aab"
  gives at(20, 50, "(aab)", "/C 0") & at(20, 50, "(aab)", "/C 0"), "aab", twice = 3

block whatIsNoted:
  # Codes that are left out are not counted as codes without a text.
  let page = read(at(20, 50, "(C)", "/M 10") & at(20.3, 50, "(C)", "/M 10"))
  doAssert page.text == "\uFFFD" and page.counted(tnNoText) == 1
  doAssert $page.notes[^1].kind == "letters printed twice, given once"
  # A word that is painted once is painted.
  let hidden = "3 Tr " & at(20, 50, "(ab)") & "0 Tr "
  for content in [hidden & at(20, 50, "(ab)"), at(20, 50, "(ab)") & hidden]:
    doAssert content.read.words.len == 1 and not content.read.words[0].unpainted
  doAssert read(hidden & hidden).words[0].unpainted

block verticalWriting:
  # Down the page is along the line here.
  func column(x, y: float): string =
    at(x, y, "<00010002>", "/V 10")
  for (x, y, words) in [(0.0, 0.9, 2), (2.0, 0.0, 2), (0.0, 1.0, 4), (2.1, 0.0, 4)]:
    doAssert read(column(50, 80) & column(50 + x, 80 - y)).words.len == words

block bothKept:
  let content = at(20, 50, "(ab)") & at(20.3, 50, "(ab)")
  let page = content.read(TextRules(keepTwice: true))
  doAssert page.text == "ab\tab" and page.counted(tnTwice) == 0
  doAssert at(20, 50, "[(a)570(a)]").read(TextRules(keepTwice: true)).text == "aa"

# Whole lists

proc lettersAt(
    places: openArray[Point], text = "a", width = 0.5, size = 10'f32
): DrawList =
  ## A list with one letter at each place, each by an operator of its own.
  var b = initDrawBuilder(Box(x1: 100, y1: 100))
  let font = b.addFont(DrawFont())
  discard b.addGlyphInfo(
    GlyphInfo(facts: SimpleCode(text: CodeText(text: text), width: width))
  )
  for place in places:
    let run = b.addGlyphRun(
      [Glyph(x: place.x, y: place.y)], GlyphRun(font: font, m: [size, 0, 0, size])
    )
    b.addItem(DrawItem(kind: dkGlyphs, data: run))
  b.finish()

block dottedLine:
  # 10,000 points at 0.25 em, each by its own operator, and then the whole line again.
  var places: seq[Point]
  for i in 0 ..< 10_000:
    places.add Point(x: 2.5 * i.float32, y: 50)
  doAssert lettersAt(places, ".", 0.25).pageText([true]).text == '.'.repeat(10_000)
  for i in 0 ..< 10_000:
    places.add Point(x: 2.5 * i.float32 + 0.5, y: 49.5)
  let page = lettersAt(places, ".", 0.25).pageText([true])
  doAssert page.text == '.'.repeat(10_000) and page.counted(tnTwice) == 10_000

block fontsOfTheSystem:
  # Letters at their own widths, at 0.7 and at half of them, are never taken for second prints.
  const
    Folder = "/usr/share/fonts/"
    Files = [
      "opentype/urw-base35/NimbusSansNarrow-Regular.otf",
      "opentype/urw-base35/Z003-MediumItalic.otf",
      "opentype/urw-base35/NimbusRoman-Regular.otf", "truetype/dejavu/DejaVuSans.ttf",
      "truetype/dejavu/DejaVuSansMono.ttf",
    ]
  var widths: seq[seq[float]] = @[@[0.9, 0.2, 0.5, 0.5, 0.05, 0.1, 0.13]]
    ## Of the letters below, by font. The first is of no font. Its last three are thinner than any.
  const Letters = "minuw1."
  for file in Files:
    if fileExists(Folder & file):
      let font = parseSfnt(readFile(Folder & file), 100_000)
      widths.add @[]
      for letter in Letters:
        widths[^1].add font.advanceWidth(font.glyphOf(Rune(letter))) / font.unitsPerEm
  for ofFont in widths:
    var b = initDrawBuilder(Box(x1: 100, y1: 100))
    let font = b.addFont(DrawFont())
    for i, letter in Letters:
      discard b.addGlyphInfo(
        GlyphInfo(facts: SimpleCode(text: CodeText(text: $letter), width: ofFont[i]))
      )
    var
      expected: seq[string]
      y = 0'f32
    for size in [1'f32, 6, 7.5, 8, 10, 12, 16, 72]:
      for share in [1.0, 0.7, 0.5]:
        for text in ["minimum", "www", "1111", "...."]:
          for isOneRun in [true, false]:
            var
              glyphs: seq[Glyph]
              x = 10.0
            for letter in text:
              let info = Letters.find(letter)
              glyphs.add Glyph(x: x.float32, y: y, info: info.int32)
              x += share * ofFont[info] * size
            let run = GlyphRun(font: font, m: [size, 0, 0, size])
            if isOneRun:
              b.addItem(DrawItem(kind: dkGlyphs, data: b.addGlyphRun(glyphs, run)))
            else:
              for glyph in glyphs:
                b.addItem(DrawItem(kind: dkGlyphs, data: b.addGlyphRun([glyph], run)))
            expected.add text
            y -= 200
    let page = b.finish().pageText([true])
    doAssert page.text.splitWhitespace == expected, page.text
    doAssert page.counted(tnTwice) == 0

proc asks(l: DrawList, page = EmptyBox): int =
  ## How often `stop` is asked, once for 256 steps.
  var count = 0
  let ask = proc(): bool =
    inc count
  discard l.pageText([true], page = page, stop = ask)
  result = count

block millionInOnePlace:
  # In one operator, and each by its own.
  var b = initDrawBuilder(Sheet)
  discard b.addFont(DrawFont())
  discard
    b.addGlyphInfo(GlyphInfo(facts: SimpleCode(text: CodeText(text: "a"), width: 0.5)))
  let run = b.addGlyphRun(newSeq[Glyph](1_000_000), GlyphRun(m: [10, 0, 0, 10]))
  b.addItem(DrawItem(kind: dkGlyphs, data: run))
  let l = b.finish()
  let page = l.pageText([true])
  doAssert page.text == "a" and page.counted(tnTwice) == 999_999
  doAssert l.asks in 1_000_000 div 256 .. 1_000_000 div 256 + 10

  let many = lettersAt(newSeq[Point](100_000))
  doAssert many.pageText([true]).counted(tnTwice) == 99_999
  # Its items and its letters. Each letter after the first prints the one before it again.
  doAssert many.asks in 200_000 div 256 .. 200_000 div 256 + 10

block crowdedPlace:
  # 100 letters thinner than any font has them, in 1 point. They are one word, so a letter
  # over one in the middle is other text. What is missed is given twice.
  var places: seq[Point]
  for i in 0 ..< 100:
    places.add Point(x: 20 + 0.01 * i.float32, y: 50)
  # One letter over a word of 100 is no word printed again. The last one, twice, is.
  for (again, twice) in {99: 1, 40: 0, 0: 0}:
    let page = lettersAt(places & places[again], width = 0.001).pageText([true])
    doAssert page.counted(tnTwice) == twice
    doAssert page.text.count('a') == 101 - twice

proc twoLetterWords(n: int, reprint: seq[int] = @[]): DrawList =
  ## `n` distinct words of two letters, first letters in one cell, then those of `reprint`
  ## painted again at the same places.
  var b = initDrawBuilder(Sheet)
  let font = b.addFont(DrawFont())
  var infos: seq[int32]
  for i in 0 .. n:
    infos.add b.addGlyphInfo(
      GlyphInfo(facts: SimpleCode(text: CodeText(text: $i), width: 0.6))
    )
  proc place(i: int) =
    let run = b.addGlyphRun(
      [Glyph(x: 20, y: 50, info: infos[i]), Glyph(x: 26, y: 50, info: infos[n])],
      GlyphRun(font: font, m: [10, 0, 0, 10]),
    )
    b.addItem(DrawItem(kind: dkGlyphs, data: run))

  for i in 0 ..< n:
    place(i)
  for i in reprint:
    place(i)
  b.finish()

block wordsInOneSlot:
  # 80 words share a cell. Only the last 64 entries there are looked at, so an old word
  # printed again is kept and a recent one is left out. Without that cap the old one goes too.
  let page = twoLetterWords(80, @[0, 79]).pageText([true])
  func times(page: PageText, text: string): int =
    for word in page.words:
      if page.text[word.first ..< word.first + word.len] == text:
        inc result
  doAssert times(page, "0" & $80) == 2
  doAssert times(page, "79" & $80) == 1
  doAssert page.counted(tnTwice) == 2

proc repeatedWord(n: int): DrawList =
  ## One word of two letters, painted `n` times at one place, each by its own operator.
  var b = initDrawBuilder(Sheet)
  let font = b.addFont(DrawFont())
  let first =
    b.addGlyphInfo(GlyphInfo(facts: SimpleCode(text: CodeText(text: "a"), width: 0.6)))
  let second =
    b.addGlyphInfo(GlyphInfo(facts: SimpleCode(text: CodeText(text: "b"), width: 0.6)))
  for _ in 0 ..< n:
    let run = b.addGlyphRun(
      [Glyph(x: 20, y: 50, info: first), Glyph(x: 26, y: 50, info: second)],
      GlyphRun(font: font, m: [10, 0, 0, 10]),
    )
    b.addItem(DrawItem(kind: dkGlyphs, data: run))
  b.finish()

block comparisonAsks:
  # Each second print of a word of two letters asks `stop` inside the comparison. Without
  # that ask, the count is short.
  let l = repeatedWord(512)
  doAssert l.pageText([true]).counted(tnTwice) == 511 * 2
  doAssert l.asks == 10

# Cut away or off the page

func clipped(clip, text: string): string =
  "q " & clip & " W n " & text & "Q "

block offThePage:
  # Courier's letters stand from 2.5 points below the line to 7.5 above it.
  for (x, y) in [(110.0, 50.0), (-20.0, 50.0), (50.0, 110.0), (50.0, -10.0)]:
    let content = at(20, 50, "(in)") & at(x, y, "(off)")
    gives content, "in", unseen = 1, page = Sheet
    doAssert content.read.words.len == 2 # No page is known.
    doAssert content.read(TextRules(keepUnseen: true), Sheet) == content.read
    doAssert content.read(TextRules(keepUnseen: true), Sheet).counted(tnUnseen) == 0
  # Half off to each side, and with only its edge on that of the page.
  for (x, y) in [(94.0, 50.0), (-6.0, 50.0), (50.0, 95.0), (50.0, -5.0)]:
    gives at(x, y, "(half)"), "half", page = Sheet
  for (x, y) in [(100.0, 50.0), (-24.0, 50.0), (50.0, 102.5), (50.0, -7.5)]:
    gives at(x, y, "(edge)"), "", unseen = 1, page = Sheet
  gives at(110, 50, "(all off)"), "", unseen = 2, page = Sheet

block halfOffInPieces:
  # The word is one, whatever the operators and their order.
  gives at(88, 50, "(wo)") & at(100, 50, "(rd)"), "word", page = Sheet
  gives at(88, 50, "(wo)") & at(20, 20, "(-)") & at(100, 50, "(rd)"),
    "word\n\n-", page = Sheet
  gives at(100, 50, "(rd)") & at(20, 20, "(-)") & at(88, 50, "(wo)"),
    "word\n\n-", page = Sheet
  gives at(100, 50, "(rd)") & at(120, 20, "(off)") & at(88, 50, "(wo)"),
    "word", unseen = 1, page = Sheet
  gives at(88, 50, "(wo rd)"), "wo", unseen = 1, page = Sheet

block pageOffTheOrigin:
  let box = Box(x0: 200, y0: -300, x1: 300, y1: -200)
  gives at(20, 50, "(origin)") & at(220, -250, "(in)"), "in", unseen = 1, page = box

block clips:
  gives clipped("0 0 40 100 re", at(20, 50, "(in)") & at(50, 50, "(out)")) &
    at(70, 50, "(on)"), "in\ton", unseen = 1
  gives clipped("0 0 40 100 re", at(38, 50, "(half)")), "half"
  # One without an area shows nothing, though the words lie around it.
  for clip in ["25 52 0 0 re", "25 0 0 100 re", "0 52 100 0 re"]:
    gives clipped(clip, at(20, 50, "(ab)")), "", unseen = 1
  gives at(20, 50, "(ab)"), "", unseen = 1, page = Box(x0: 25, x1: 25, y1: 100)
  gives at(20, 50, "(ab)"), "", unseen = 1, page = Box(y0: 52, x1: 100, y1: 52)
  # Within each other: seen is what lies in both.
  gives clipped(
    "0 0 50 100 re",
    clipped("40 0 60 100 re", at(20, 50, "(a)") & at(42, 50, "(b)") & at(60, 50, "(c)")),
  ), "b", unseen = 2
  # Of a square turned by 30 degrees, the box around it counts.
  gives clipped(
    "50 50 m 84.64 70 l 64.64 104.64 l 30 84.64 l h",
    at(31, 55, "(box)") & at(5, 55, "(off)"),
  ), "box", unseen = 1
  # A clip and the page: the word lies in each, but in no part of both.
  gives clipped("50 0 50 100 re", at(45, 50, "(ab)")),
    "", unseen = 1, page = Box(x1: 50, y1: 100)

block clippedGroup:
  # The clip cuts the group as a whole, and its text does not name it.
  gives clipped("0 0 40 100 re", "/Half gs /F Do ") & at(60, 20, "(on)"),
    "in\n\non", unseen = 1

block turnedText:
  # Beside the page in the direction of its edges, or in that of the line alone.
  gives turned(45, 112, 50, "(ab)") & at(20, 50, "(in)"), "in", unseen = 1, page = Sheet
  gives turned(45, 98, -15, "(abcd)") & at(20, 50, "(in)"),
    "in", unseen = 1, page = Sheet
  gives turned(45, 90, 50, "(ab)"), "ab", page = Sheet
  gives turned(90, 112, 50, "(ab)"), "", unseen = 1, page = Sheet

block unseenBetween:
  # What is left stands as if the unseen text had never been there.
  const Away = "0 0 5 5 re"
  gives at(20, 50, "(ab)") & clipped(Away, at(38, 50, "(xy)")) & at(56, 50, "(cd)"),
    "ab\tcd", unseen = 1
  gives at(20, 50, "(ab )") & clipped(Away, at(38, 50, "(xy )")) & at(56, 50, "(cd)"),
    "ab\tcd", unseen = 1
  gives at(20, 50, "(ab )") & clipped(Away, at(38, 50, "(l)", "/H 10")) &
    at(40.3, 50, "( cd ef)"), "ab\tcd ef", unseen = 1
  gives at(20, 50, "(ab)") & clipped(Away, at(34, 50, "(l)", "/H 10")) &
    at(39, 50, "(cd)"), "ab cd", unseen = 1
  # Two narrow blanks around it part two words all the same.
  gives at(20, 50, "(ab)") & at(32, 50, "(D)", "/M 10") &
    clipped(Away, at(32.5, 50, "(B)", "/M 10")) & at(32.5, 50, "(D)", "/M 10") &
    at(33, 50, "(cd)"), "ab cd", unseen = 1
  # What stands behind the last word goes on as before: over blanks, or in the word.
  gives clipped(Away, at(20, 50, "(xy )")) & at(38, 50, "(ab    )") & at(74, 50, "(cd)"),
    "ab cd", unseen = 1
  gives clipped(Away, at(20, 50, "(xy )")) & at(38, 50, "(wo)") & at(20, 20, "(-)") &
    at(50, 50, "(rd)"), "word\n\n-", unseen = 1
  # Seen text over it is not parted by it.
  let over = read(clipped(Away, at(23, 50, "(hidden)")) & at(20, 50, "(ab cd)"))
  doAssert over.text == "ab cd" and over.counted(tnOverprint) == 0

block unseenAndTwice:
  # A word is seen when one of its prints is.
  let away = clipped("0 0 5 5 re", at(20, 50, "(ab)"))
  gives away & at(20, 50, "(ab)"), "ab", twice = 2
  gives at(20, 50, "(ab)") & away, "ab", twice = 2
  gives away & away, "", unseen = 1
  let sliver = clipped("20 0 5 100 re", at(19.8, 50, "[(a)570(a)]"))
  gives sliver, "a", twice = 1
  gives at(100, 50, "[(a)620(a)]"), "a", twice = 1, page = Sheet
  # The notes tell about the text that is given.
  let page = read(at(20, 50, "(a)") & clipped("0 0 5 5 re", at(20, 20, "(C)", "/M 10")))
  doAssert page.text == "a" and page.notes == @[TextNote(kind: tnUnseen, count: 1)]
  doAssert $page.notes[0].kind == "words cut away or off the page, left out"

block limitOfUnseen:
  # Unseen words count too, as they are held for a while.
  let l = listOf(at(20, 50, "(ab)") & at(120, 50, "(cd)"))
  limited("maxTextBytes"):
    discard l.pageText([true], page = Sheet, limits = PdfLimits(maxTextBytes: 3))
  doAssert l.pageText([true], page = Sheet, limits = PdfLimits(maxTextBytes: 4)).text ==
    "ab"

block everyStepAsks:
  # 2,560 words, a line each. When all are off the page, two steps over them are taken
  # that a page of seen words does without, and four are not: the two that find the order
  # of the content, and the two over the words that are given.
  var places: seq[Point]
  for i in 0 ..< 2560:
    places.add Point(x: 20, y: float32(-20 * i))
  let l = lettersAt(places)
  doAssert l.asks(Box(x0: 500, x1: 600, y1: 100)) == l.asks + 2 * 10 - 4 * 10
