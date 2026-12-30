## The words and lines of a page. The texts and corners expected here are worked out by hand
## from the content: Courier's letters and its blank are 0.6 em wide.
## Recording one span per rune instead of per code breaks spansOfLongCode.
##
## Each rule and each check of draw/words.nim was taken out alone, and the block named here
## failed:
##
## blanks, oddBlanks: a blank ends a word, whatever its width, size and place; blanks bridge
## a gap; a blank before a letter that is painted later
## gaps: the gap between words, inside a piece and between two; the gap that ends a line
## tableRows, shuffled, backOnTheLine: a step back; a cell on the left; the place of a line
## in the content; `shuffled` failed with only letters that touch blanks held together
## linesAndGroups, upwards: the step to the next line, and its direction
## raised, dropCap, twoSizes: the height and the size of letters on one line and in one row;
## the largest letter as the measure of a row
## over: text over text, the overlap of kerned letters, the line that goes on
## anglesApart, mirrored: a frame of its own for each angle and each mirror image, in a
## piece, a row and a step
## sizes, sizeZero, farPens: the baseline of the largest letter; a size of 0 across and along
## the line, and in a gap; corners that stay finite
## asTheFileSays: the slack for an accent without a width
## unpainted: both modes, and a word with a painted letter in one piece or in two
## hiddenLayer, asSeen: the switch of a layer; the range of right-to-left letters
## vertical: one letter a line, in a piece and in a row, and the order of the content
## longCode, limitOfText: the limit before each letter, U+FFFD too, and before each word
## everyStepAsks: each question to `stop`, that inside the sort too
##
## Without asking stop in either the glyph span expansion or the word span conversion,
## everyStepAsks sees fewer questions for a code that stands for many runes.
## If an unmapped glyph has no span, unknownGlyph marks the whole word.
##
## No test reaches the ceiling of 2 GB for `maxTextBytes`: it would take a text of that size.

import std/[algorithm, assertions, math, random, strutils]
import nimPDFio/[geometry, limits, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[build, find, interpret, list, pieces, words]
import ./fuzz/[fdrawpage, fdrawwords]

func stream(data: string): string =
  "<</Length " & $data.len & ">>stream\n" & data & "\nendstream"

func unicodeMap(entries: string): string =
  stream(
    "1 begincodespacerange <0000> <FFFF> endcodespacerange 1 beginbfchar " & entries &
      " endbfchar"
  )

const
  LongLetters = 20_000 ## In the one code of `/L`.
  Resources = """<</Font<<
/C<</Subtype/Type1/BaseFont/Courier/Encoding/WinAnsiEncoding>>
/G<</Subtype/TrueType/BaseFont/My/FirstChar 97/Widths[500 500]>>
/M<</Subtype/Type1/BaseFont/My/FirstChar 65/Widths[500 500 500 500 500 300 0 1000 100 250 500 500 500 400 100 0]
/Encoding<</Differences[65/fi/uni05D0/uni05D1/uni0644/g36/acute/space/space/space/uni00A0/e/a/c/uni0009/hyphen/grave]>>>>
/V 8 0 R/L 10 0 R
>>/Properties<<
/L0 12 0 R/L1 13 0 R
>>>>"""
    ## `/M` has A `fi`, B and C Hebrew, D Arabic, E without a text, F an accent, G to I
    ## blanks of 0, 1 and 0.1 em, J a hard blank, K `e`, L `a`, M `c`, N a tab, O a hyphen
    ## 0.1 em wide, P an accent without a width.
  More = [
    "<</Subtype/Type0/BaseFont/Down/Encoding/Identity-V/ToUnicode 9 0 R" &
      "/DescendantFonts[<</Subtype/CIDFontType2/DW 500>>]>>",
    unicodeMap("<0001> <0061>"),
    "<</Subtype/Type0/BaseFont/Long/Encoding/Identity-H/ToUnicode 11 0 R" &
      "/DescendantFonts[<</Subtype/CIDFontType2/DW 500>>]>>",
    unicodeMap("<0001> <" & "0061".repeat(LongLetters) & ">"),
    "<</Type/OCG/Name(On)>>",
    "<</Type/OCG/Name(Off)>>",
  ]

proc listOf(content: string): DrawList =
  ## The page that `content` draws. `/C 10 Tf` is set at its start.
  var r = openPdf(
    pageFile(
      ["BT /C 10 Tf " & content & " ET"],
      Resources,
      More,
      "/OCProperties<</OCGs[12 0 R 13 0 R]/D<<>>>>",
    )
  )
  r.drawList(r.page(r.readPages, 0), r.layers).list

proc read(content: string, order = toContent): PageText =
  let l = listOf(content)
  l.pageText(l.shown([true, false]), TextRules(order: order))

proc gives(content, inContent, byPosition: string) =
  ## Checks the text in both orders.
  for (order, expected) in {toContent: inContent, toPosition: byPosition}:
    let text = content.read(order).text
    doAssert text == expected, $order & ": " & escape(text) & " from " & content

proc gives(content, expected: string) =
  gives(content, expected, expected)

func at[X, Y](x: X, y: Y, shown: string): string =
  ## Shows a string at a place, or an array.
  let operator = if shown.startsWith('['): " TJ " else: " Tj "
  "1 0 0 1 " & $x & " " & $y & " Tm " & shown & operator

func counted(page: PageText, kind: TextNoteKind): int =
  for note in page.notes:
    if note.kind == kind:
      result += note.count

proc near(quad: Quad, corners: array[4, (float, float)]) =
  for i, (x, y) in corners:
    doAssert abs(quad[i].x - x) < 1e-3 and abs(quad[i].y - y) < 1e-3, $quad

# Words

block blanks:
  gives at(20, 50, "(Hello big world)"), "Hello big world"
  # Several blanks are one, and those at the ends of a line none.
  gives at(20, 50, "(  a   b )"), "a b"
  gives at(20, 50, "(   )"), ""

block oddBlanks:
  # Of 0 em, 1 em and 0.1 em, U+00A0 of 0.25 em, and a tab of 0.4 em.
  for blank in ["G", "H", "I", "J", "N"]:
    gives "/M 10 Tf " & at(20, 50, "(L" & blank & "M)"), "a c"
  # A blank ends a word whatever its size, and one below the line too.
  gives at(20, 50, "(a) Tj /M 1 Tf (I) Tj /C 10 Tf (b)"), "a b"
  gives at(20, 50, "(a) Tj -9 Ts /M 10 Tf (G) Tj 0 Ts /C 10 Tf (b)"), "a b"
  # It counts too when the next letter is painted later.
  gives at(20, 50, "(a) Tj /M 10 Tf (G) Tj /C 10 Tf") & at(80, 20, "(-)") &
    at(26, 50, "(b)"), "a b\n\n-"

block gaps:
  # The letters are 0.6 em wide, so a gap of 0.14 em starts 0.74 em after the letter.
  gives at(20, 50, "[(AB)-140(CD)]"), "ABCD"
  gives at(20, 50, "[(AB)-160(CD)]"), "AB CD"
  gives at(20, 50, "[(AB)-980(CD)]"), "AB CD"
  gives at(20, 50, "[(AB)-1020(CD)]"), "AB\tCD"
  # The gap counts in the em along the line, which 50 Tz halves.
  gives "50 Tz " & at(20, 50, "[(AB)-160(CD)]"), "AB CD"
  let l = listOf(at(20, 50, "[(AB)-160(CD)-400(EF)]"))
  doAssert l.pageText([true], TextRules(wordGap: 0.3)).text == "ABCD EF"
  # A wide `wordGap` parts no line less.
  let wide = listOf(at(20, 50, "[(AB)-1100(CD)]"))
  doAssert wide.pageText([true], TextRules(wordGap: 5)).text == "AB\tCD"

block wordsApart:
  # Each word by an operator of its own, without a blank: gaps of 0.6 em.
  gives at(20, 50, "(the)") & at(44, 50, "(red)") & at(68, 50, "(fox)"), "the red fox"
  # A word in two operators that touch.
  gives at(20, 50, "(wo)") & at(32, 50, "(rd)"), "word"

# Lines

block linesAndGroups:
  gives at(20, 80, "(one)") & at(20, 68, "(two)") & at(20, 53.5, "(six)") &
    at(20, 38, "(ten)"), "one\ntwo\nsix\n\nten"
  let page = read(
    at(20, 80, "(one)") & at(20, 68, "(two)") & at(20, 53.5, "(six)") &
      at(20, 38, "(ten)")
  )
  doAssert page.lines.len == 4
  doAssert page.lines[2].group == 0 and page.lines[3].group == 1
  doAssert page.lines[3].row == 3 and page.lines[3].first == 3
  # The line below is measured by the larger of the two, across the line under Tz too.
  gives "50 Tz " & at(20, 80, "(one)") & at(20, 68, "(two)"), "one\ntwo"
  gives at(20, 80, "(one)") & "/C 18 Tf " & at(20, 55, "(two)"), "one\ntwo"

block upwards:
  gives at(20, 50, "(low)") & at(20, 62, "(top)"), "low\n\ntop", "top\nlow"

block columns:
  let left = at(5, 80, "(a1)") & at(5, 68, "(a2)")
  let right = at(55, 80, "(b1)") & at(55, 68, "(b2)")
  gives left & right, "a1\na2\n\nb1\nb2", "a1\tb1\na2\tb2"

block tableRows:
  gives at(5, 80, "(x)") & at(40, 80, "(10)") & at(5, 68, "(y)") & at(40, 68, "(20)"),
    "x\t10\ny\t20"
  # A cell that the content has after the one on its right is no next cell.
  gives at(40, 80, "(10)") & at(5, 80, "(x)"), "10\n\nx", "x\t10"

block shuffled:
  var pieces: seq[string]
  for i, letter in "hello world":
    pieces.add at(10 + 6 * i, 50, "(" & letter & ")")
  let mixed = [8, 3, 0, 10, 2, 9, 1, 5, 7, 4, 6]
  var content = ""
  for i in mixed:
    content.add pieces[i]
  # The blank is painted between others, and its 0.6 em are a gap.
  gives content, "hello world"
  # From right to left, with letters of 0.25 em, which step back by less than an em.
  gives "/M 10 Tf 40 Tz " & at(24, 50, "(M)") & at(22, 50, "(L)") & at(20, 50, "(K)"),
    "eac"
  # What fills the room of blanks stands between the words beside them.
  gives at(5, 50, "(To:        by:)") & at(29, 50, "(Ann)"), "To: Ann by:"

block backOnTheLine:
  gives at(50, 50, "(two)") & at(10, 50, "(one)"), "two\n\none", "one\ttwo"
  gives at(34, 50, "(two)") & at(10, 50, "(one)"), "one two"
  # A line stands where its first letter in the content does, not its leftmost.
  gives at(34, 50, "(two)") & at(10, 80, "(top)") & at(10, 50, "(one)"),
    "one two\n\ntop", "top\n\none two"

block raised:
  gives at(20, 50, "(x) Tj /C 7 Tf 4 Ts (2) Tj 0 Ts /C 10 Tf (+y)"), "x2+y"
  gives at(20, 50, "(H) Tj /C 7 Tf -3 Ts (2) Tj 0 Ts /C 10 Tf (O)"), "H2O"
  # A raised sign at the start is no measure for what stands lower than the letters behind
  # it, whether it touches them or not.
  for x in [23, 26]:
    gives "/C 5 Tf " & at(20, 56, "(1)") & "/C 10 Tf " & at(x, 50, "(CO)") &
      at(x + 15, 47, "(2)"), (if x == 23: "1CO 2" else: "1 CO 2")
  # Up to 0.6 em, but no farther.
  gives at(20, 50, "(a) Tj 5.9 Ts (b)"), "ab"
  gives at(20, 50, "(a) Tj 6.1 Ts (b)"), "a\n\nb", "b\na"

block dropCap:
  # 36 points high on the baseline of the third line, or a point below.
  for down in [0, 1]:
    let content =
      "/C 36 Tf " & at(5, 46 - down, "(O)") & "/C 10 Tf " & at(30, 70, "(nce)") &
      at(30, 58, "(upon)") & at(30, 46, "(a time)")
    gives content, "O\n\nnce\nupon\na time", "nce\nupon\nO\ta time"

block twoSizes:
  gives at(20, 50, "(cost) Tj /C 20 Tf (99)"), "cost99"
  gives at(20, 50, "(cost) Tj /C 21 Tf (99)"), "cost\t99"

block over:
  # Another text over the first: neither is mixed into the other.
  let page = read(at(20, 50, "(first)") & at(23, 50, "(OVER)"))
  doAssert page.text == "first\tOVER" and page.counted(tnOverprint) == 1
  # The line that reaches farthest goes on.
  gives at(10, 50, "(abcdefgh)") & at(20, 50, "(X)") & at(60, 50, "(i)"),
    "abcdefgh i\tX", "abcdefgh i\tX"
  # Kerned pieces overlap by up to 0.2 em.
  gives at(20, 50, "(A)") & at(80, 20, "(-)") & at(24.2, 50, "(V)"), "AV\n\n-"

block printedTwice:
  # More of it is in tdrawwordsseen.nim.
  gives at(20, 50, "(ab)") & at(20.2, 50, "(ab)"), "ab"

# Angles

func turned(degrees, x, y: float, shown: string): string =
  let (s, c) = (sin(degrees.degToRad), cos(degrees.degToRad))
  for number in [c, s, -s, c, x, y]:
    result.add number.formatFloat(ffDecimal, 6) & " "
  result.add "Tm " & shown & " Tj "

block angles:
  for degrees in [30.0, 45, 90, 180, 270, 359.75]:
    let page = read(turned(degrees, 50, 50, "(ab cd)"))
    doAssert page.text == "ab cd" and page.lines[0].angle == degrees
    doAssert page.counted(tnTurned) == 1
  doAssert read(turned(359.95, 50, 50, "(ab)")).lines[0].angle == 0
  doAssert read(at(20, 50, "(ab)")).notes.len == 0

block anglesApart:
  # Each angle has rows of its own, in the order of the content.
  gives turned(90, 20, 20, "(up)") & at(40, 40, "(a)") & at(40, 60, "(b)") &
    turned(90, 10, 20, "(on)"), "up\n\na\n\nb\n\non", "on\nup\n\nb\n\na"
  # Measured in its own direction, the `b` would go on from the `a`, or stand below it.
  for x in [-50.0, -38]:
    gives at(20, 50, "(a)") & turned(90, x, 26, "(b)"), "a\n\nb"
  # The next line of text that runs upwards stands to the right.
  gives turned(90, 20, 20, "(one)") & turned(90, 32, 20, "(two)"), "one\ntwo"

block curve:
  var content = ""
  for i, letter in "arc":
    content.add turned(60 - 30.0 * i.float, 20 + 20.0 * i.float, 50, "(" & letter & ")")
  let page = read(content)
  doAssert page.text == "a\n\nr\n\nc" and page.counted(tnTurned) == 2

block mirrored:
  # Upside down: the next line of such text is the one above.
  let page = read("1 0 0 -1 20 50 Tm (ab) Tj 1 0 0 -1 20 62 Tm (cd) Tj")
  doAssert page.text == "ab\ncd" and page.lines[0].angle == 0
  page.words[0].quad.near([(20.0, 52.5), (32.0, 52.5), (32.0, 42.5), (20.0, 42.5)])
  # Not the same line as text on its baseline that is not mirrored.
  gives "1 0 0 -1 20 50 Tm (ab) Tj " & at(32, 50, "(cd)"), "ab\n\ncd"
  # To the left, as in a mirror.
  let left = read("-1 0 0 1 50 50 Tm (ab) Tj")
  doAssert left.text == "ab" and left.lines[0].angle == 180
  left.words[0].quad.near([(50.0, 47.5), (38.0, 47.5), (38.0, 57.5), (50.0, 57.5)])

# Places

block quads:
  let page = read(at(20, 50, "(ab cde)"))
  page.words[0].quad.near([(20.0, 47.5), (32.0, 47.5), (32.0, 57.5), (20.0, 57.5)])
  page.words[1].quad.near([(38.0, 47.5), (56.0, 47.5), (56.0, 57.5), (38.0, 57.5)])
  page.lines[0].quad.near([(20.0, 47.5), (56.0, 47.5), (56.0, 57.5), (20.0, 57.5)])
  doAssert page.words[1].first == 3 and page.words[1].len == 3
  doAssert page.words[0].size == 10 and page.lines[0].count == 2

block turnedQuads:
  read(turned(90, 50, 20, "(ab)")).words[0].quad.near(
    [(52.5, 20.0), (52.5, 32.0), (42.5, 32.0), (42.5, 20.0)]
  )
  # At 30 degrees along is (0.86603, 0.5) and up (-0.5, 0.86603).
  read(turned(30, 20, 50, "(ab)")).words[0].quad.near(
    [(21.25, 47.83494), (31.6423, 53.83494), (26.6423, 62.49519), (16.25, 56.49519)]
  )

block sizes:
  # The size is that across the line, which Tz leaves, and the largest letter's.
  let narrow = read("50 Tz " & at(20, 50, "(ab)")).words[0]
  doAssert narrow.size == 10
  narrow.quad.near([(20.0, 47.5), (26.0, 47.5), (26.0, 57.5), (20.0, 57.5)])
  let mixed = read(at(20, 50, "(a) Tj /C 16 Tf (b)")).words[0]
  doAssert mixed.size == 16
  mixed.quad.near([(20.0, 46.0), (35.6, 46.0), (35.6, 62.0), (20.0, 62.0)])
  # So is the baseline: that of the H.
  let low = read(at(20, 50, "(H) Tj -3 Ts /C 5 Tf (2)")).words[0]
  low.quad.near([(20.0, 47.5), (29.0, 47.5), (29.0, 57.5), (20.0, 57.5)])

block sizeZero:
  let page = read("/C 0 Tf " & at(20, 50, "(ab c)"))
  doAssert page.text == "ab c" and page.words[0].size == 0
  page.words[0].quad.near([(20.0, 50.0), (20.0, 50.0), (20.0, 50.0), (20.0, 50.0)])
  # Letters without a width, but with a height.
  let flat = read("0 Tz " & at(20, 50, "(ab)"))
  doAssert flat.text == "ab" and flat.words[0].size == 10

# What the letters say

block asTheFileSays:
  # A ligature, an accent behind its letter and a hyphen at the end of a line.
  gives "/M 10 Tf " & at(20, 50, "(AK)"), "\uFB01e"
  gives "/M 10 Tf " & at(20, 50, "(K)") & at(21, 50, "(F)") & at(25, 50, "(L)"), "e´a"
  # One without a width stands where its letter starts, or a little before.
  gives "/M 10 Tf " & at(20, 50, "(K)") & at(19.8, 50, "(P)") & at(25, 50, "(L)"), "e`a"
  gives at(20, 50, "(exam-)") & at(20, 38, "(ple)"), "exam-\nple"

block withoutText:
  let page = read("/M 10 Tf " & at(20, 50, "(KEEL)"))
  doAssert page.text == "e\uFFFD\uFFFDa"
  doAssert page.notes == @[TextNote(kind: tnNoText, count: 2)]
  doAssert $page.notes[0].kind == "codes without a text, given as U+FFFD"

block guessed:
  let page = read("/G 10 Tf " & at(20, 50, "(ab)"))
  doAssert page.text == "ab" and page.counted(tnGuessed) == 2

block unpainted:
  # Modes 3 and 7 paint nothing. White letters are painted.
  let page = read(
    at(5, 50, "(a) Tj 3 Tr ( b) Tj 0 Tr (c) Tj 3 Tr ( d) Tj 7 Tr ( e)") & "0 Tr 1 g " &
      at(5, 30, "(f)")
  )
  doAssert page.text == "a bc d e\n\nf"
  var flags: seq[bool]
  for word in page.words:
    flags.add word.unpainted
  doAssert flags == @[false, false, true, true, false]
  doAssert page.counted(tnUnpainted) == 2
  # One painted letter is enough, also when the other is painted first.
  doAssert read(at(20, 50, "(a) Tj 3 Tr (b)")).notes.len == 0
  doAssert read("3 Tr " & at(26, 50, "(b)") & "0 Tr " & at(20, 50, "(a)")).notes.len == 0

block hiddenLayer:
  let l = listOf(
    "/OC /L0 BDC " & at(20, 50, "(on)") & "EMC /OC /L1 BDC " & at(20, 38, "(off)") &
      "EMC"
  )
  doAssert l.pageText(l.shown([true, false])).text == "on"
  doAssert l.pageText(l.shown([false, true])).text == "off"
  doAssert l.pageText(l.shown([true, true])).text == "on\noff"
  doAssert l.pageText(l.shown([false, false])) == PageText()

block asSeen:
  # Stored from right to left, and given from left to right.
  let page = read(
    "/M 10 Tf " & at(30, 50, "(B)") & at(25, 50, "(C)") & at(20, 50, "(D)") & "/C 10 Tf " &
      at(20, 38, "(ab)")
  )
  doAssert page.text == "\u0644\u05D1\u05D0\nab" and page.counted(tnAsSeen) == 1

block vertical:
  # Two columns of two letters, a letter an em below the other.
  let content = "/V 10 Tf " & at(60, 80, "<00010001>") & at(40, 80, "<00010001>")
  gives content, "a\na\n\na\na"
  let page = read(content)
  doAssert page.counted(tnVertical) == 4 and page.lines.len == 4
  # The pen is 0.25 em right of the letter's origin and 0.88 em above it.
  page.words[0].quad.near([(57.5, 68.7), (62.5, 68.7), (62.5, 78.7), (57.5, 78.7)])
  # Letters that would touch on one line stay apart all the same.
  gives "/V 10 Tf " & at(20, 80, "<0001>") & at(25, 80, "<0001>"), "a\n\na"

# Pages of other kinds

block emptyPages:
  gives "", ""
  doAssert DrawList().pageText([]) == PageText()
  doAssert listOf("ET 0 0 9 9 re f BT").pageText([true]) == PageText()

block farPens:
  # A pen that is no number never comes into a list, and one far out has corners.
  gives at("1" & '0'.repeat(200), 50, "(a)") & at(20, 50, "(b)"), "b"
  let far = "1" & '0'.repeat(31)
  let page = read(at(far, 50, "(a)") & at(20, far, "(b)") & at(20, 50, "(c)"))
  doAssert page.text == "a\n\nb\n\nc"
  let long = read("/C 3" & '0'.repeat(38) & " Tf " & at(20, 50, "(ab)"))
  for corner in long.words[0].quad:
    doAssert corner.isFinite

block longCode:
  # One code of 20,000 letters, shown 5,000 times: 100 MB of text from 90 KB.
  let l = listOf("/L 10 Tf " & at(20, 50, "<" & "0001".repeat(5000) & ">"))
  limited("maxTextBytes"):
    discard l.pageText([true])
  let few = listOf("/L 10 Tf " & at(20, 50, "<00010001>"))
  doAssert few.pageText([true]).text.len == 2 * LongLetters
  # The call ends at the letter that is too much, not after the last one: before `stop`
  # is asked a second time.
  for font in ["/C", "/M"]:
    let l = listOf(font & " 10 Tf " & at(20, 50, "(" & 'E'.repeat(2560) & ")"))
    var asked = 0
    let ask = proc(): bool =
      inc asked
    limited("maxTextBytes"):
      discard l.pageText([true], limits = PdfLimits(maxTextBytes: 5), stop = ask)
    doAssert asked == 1

block limitOfText:
  # What stands between the words counts too, and the last byte still fits.
  let l = listOf(at(20, 80, "(a b)") & at(20, 50, "(c)"))
  for most in 0 .. 5:
    limited("maxTextBytes"):
      discard l.pageText([true], limits = PdfLimits(maxTextBytes: most))
  doAssert l.pageText([true], limits = PdfLimits(maxTextBytes: 6)).text == "a b\n\nc"

# Many letters. The work is counted by how often `stop` is asked: once for 256 steps.

proc asks(l: DrawList, order = toContent): int =
  var count = 0
  let ask = proc(): bool =
    inc count
  discard l.pageText([true], TextRules(order: order), stop = ask)
  result = count

proc scattered(places: openArray[Point], infos = 1, text = "a"): DrawList =
  ## A list with one letter at each place.
  var b = initDrawBuilder(Box(x1: 100, y1: 100))
  let font = b.addFont(DrawFont())
  for _ in 1 .. infos:
    discard b.addGlyphInfo(
      GlyphInfo(facts: SimpleCode(text: CodeText(text: text), width: 0.5))
    )
  var glyphs: seq[Glyph]
  for place in places:
    glyphs.add Glyph(x: place.x, y: place.y)
  let run = b.addGlyphRun(glyphs, GlyphRun(font: font, m: [1, 0, 0, 1]))
  b.addItem(DrawItem(kind: dkGlyphs, data: run))
  b.finish()

block spansOfLongCode:
  # With one span per rune, gather keeps 16 million spans instead of 1,000.
  var places = newSeq[Point](1_000)
  for i, place in places.mpairs:
    place.x = 0.5 * i.float32
  let
    l = scattered(places, text = "a".repeat(16_000))
    gathered = l.gather([true], TextRules(), EmptyBox, PdfLimits().maxTextBytes, nil)
  doAssert gathered.edges.len == 1_000, "one span per code"
  doAssert gathered.letters.len == 16_000_000
  doAssert l.pageText([true]).text.len == 16_000_000

func down(count: int): seq[Point] =
  ## Places below each other, each a line.
  for i in 0 ..< count:
    result.add Point(x: 20, y: float32(-2 * i))

const
  Many = 2560 ## Ten times as many as there are steps between two questions.
  Ends = 2 ## `stop` is asked at the start and before the text is returned.

block unknownGlyph:
  # An unmapped glyph contributes one replacement rune and keeps its own pen.
  let page = read("/M 10 Tf " & at(20, 50, "(EA)"))
  let hits = page.findText("f")
  doAssert hits.len == 1 and hits[0].quads.len == 1
  hits[0].quads[0].near([(25.0, 47.5), (30.0, 47.5), (30.0, 57.5), (25.0, 57.5)])

block everyStepAsks:
  let
    one = @[Point()]
    same = newSeq[Point](Many)
  doAssert scattered(one).asks == Ends
  # Reading many codes or many runes of one code asks. Their spans are per code.
  doAssert scattered(one, infos = Many).asks == Ends + 10
  doAssert scattered(one, text = "a".repeat(Many)).asks == Ends + 10
  # The letters of a run, which all print the first one again. They are read, compared as
  # words, each with the first, and dropped.
  doAssert scattered(same).asks == Ends + 4 * 10 - 1
  # Items that are no text.
  doAssert listOf("ET " & "0 0 9 9 re f ".repeat(Many) & "BT").asks == Ends + 10

  # As many lines. Two sorts find them in order, each with the comparisons counted here.
  var
    numbers = newSeq[int](Many)
    compared = 0
  for i, number in numbers.mpairs:
    number = i
  numbers.sort do(a, b: int) -> int:
    inc compared
    cmp(a, b)
  # Letters read, words compared, places, rows, lines, words, and once more all words.
  let steps = 7 * 10 + 2 * (compared div 256)
  doAssert scattered(down(Many)).asks(toPosition) == Ends + steps
  # The order of the content takes two more.
  doAssert scattered(down(Many)).asks == Ends + steps + 2 * 10

block stopped:
  # Each of its questions can end the call, and it can be made again.
  let l = scattered(down(300))
  let total = l.asks
  for n in 1 .. total:
    var left = n
    var raised = false
    let ask = proc(): bool =
      dec left
      left == 0
    try:
      discard l.pageText([true], stop = ask)
    except PdfStoppedError:
      raised = true
    doAssert raised and left == 0
  doAssert l.asks == total

block workInStep:
  # Twice the letters take little more than twice the steps: shuffled on one baseline,
  # and each on a line of its own.
  proc steps(count: int, onOneLine: bool): int =
    var places: seq[Point]
    for i in 0 ..< count:
      places.add (if onOneLine: Point(x: float32(2 * i))
      else: Point(y: float32(2 * i)))
    var rnd = initRand(5)
    rnd.shuffle(places)
    scattered(places).asks

  for onOneLine in [false, true]:
    doAssert steps(100_000, onOneLine) < steps(50_000, onOneLine) * 9 div 4

# Random pages

proc randomPage(rnd: var Rand): string =
  ## Letters for `placedLetters`. Most stand close behind the one before.
  result = newString(4 * rnd.rand(60))
  for c in result.mitems:
    c = char(rnd.rand(255))
  for i in countup(0, result.high, 4):
    if rnd.rand(9) > 0:
      result[i + 1] = char(100 + rnd.rand(70))
      result[i + 2] = char(128)
      if rnd.rand(2) > 0:
        result[i] = char(result[i].ord and 15)
        result[i + 3] = '\0'

block randomPages:
  var rnd = initRand(71)
  for seed in PlacedSeeds:
    checkPlaced(seed)
  for _ in 1 .. 2000:
    checkPlaced(rnd.randomPage)

block fourThreads:
  type Job = object
    list: ptr DrawList
    text: PageText

  proc work(job: ptr Job) {.thread.} =
    job.text = job.list[].pageText([true, true])

  var
    rnd = initRand(4)
    threads: array[4, Thread[ptr Job]]
    jobs: array[4, Job]
  for _ in 1 .. 50:
    var list = placedLetters(rnd.randomPage)
    let expected = list.pageText([true, true])
    for i, job in jobs.mpairs:
      job.list = addr list
      createThread(threads[i], work, addr job)
    joinThreads(threads)
    for job in jobs:
      doAssert job.text == expected
