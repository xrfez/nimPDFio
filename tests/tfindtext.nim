## Runs alone: it compares the times that short and long searches take.
##
## The places of a text in a page. The corners expected here are worked out by hand from
## the content: Courier's letters and its blank are 0.6 em wide.
##
## Each check of draw/find.nim was taken out alone, and the block named here failed:
##
## onAPage: the end of a match before the next begins; the words that are looked at
## ligatureOnAPage, softHyphens: U+00AD left out; a line end behind it, and no other blank
## overThreeLines: a quad for each line; the first and the last word of a match
## turned, mirrored, withoutSize: a word larger than its neighbour, the side that is up, a
## line without a length, corners that stay finite
## blanks, blankAtTheEnds: a run of blanks as one, those beyond ASCII too; a `what` without
## a character; blanks at its ends, and those at the ends of the page
## hyphens: what may stand at a line end for a hyphen to go; how many hyphens; U+2010; a
## hyphen of the page that `what` lacks
## hyphenAtTheEnds, hyphensAlone: a hyphen before the first letter; one without letters
## letterCase: `matchCase`, small letters by way of the capital
## wholeWords, insideALigature: each kind of character that makes a word, both ends
## noOverlap: how a search goes on behind a place that failed
## damaged, brokenSigns: broken UTF-8 in the page and in `what`
## eachSign, signsInARow, signsAlone: each range of dashes and quotes, and `matchSigns` for
## each of the two
## dashAtALineEnd: a line end takes only `-` and U+2010; the hyphen that `what` has there is
## the one of the page, with `matchSigns` too, and before its first letter
## workInStep: the three looks that come before the gaps are compared

import std/[assertions, math, random, sequtils, strutils, times]
from std/unicode import Rune, runes, `$`, `==`
import nimPDFio/[geometry, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[build, find, interpret, list, words]
import ./fuzz/[fdrawpage, ffindtext]
import ./plainfind

const
  UnicodeMap =
    "1 begincodespacerange <00> <FF> endcodespacerange 5 beginbfchar <41> <FB01> " &
    "<42> <00AD> <43> <0066> <44> <0069> <45> <006E> endbfchar"
  Resources = """<</Font<<
/C<</Subtype/Type1/BaseFont/Courier/Encoding/WinAnsiEncoding>>
/U<</Subtype/TrueType/BaseFont/My/FirstChar 65/Widths[500 500 500 500 500]/ToUnicode 8 0 R>>
>>>>"""
    ## `/U` has A `ﬁ`, B U+00AD, C `f`, D `i` and E `n`.

proc read(content: string): PageText =
  ## The text of the page that `content` draws. `/C 10 Tf` is set at its start.
  var r = openPdf(
    pageFile(
      ["BT /C 10 Tf " & content & " ET"],
      Resources,
      ["<</Length " & $UnicodeMap.len & ">>stream\n" & UnicodeMap & "\nendstream"],
      "",
    )
  )
  let l = r.drawList(r.page(r.readPages, 0), r.layers).list
  l.pageText(l.shown([]))

func at(x, y: int, shown: string): string =
  "1 0 0 1 " & $x & " " & $y & " Tm (" & shown & ") Tj "

func found(page: PageText, what: string, rules = FindRules()): seq[string] =
  ## The text of each match as the page has it.
  for match in page.findText(what, rules):
    result.add page.text[match.first ..< match.first + match.len]

func found(text, what: string, rules = FindRules()): seq[string] =
  PageText(text: text).found(what, rules)

proc near(quad: Quad, corners: array[4, (float, float)]) =
  for i, (x, y) in corners:
    doAssert abs(quad[i].x - x) < 1e-3 and abs(quad[i].y - y) < 1e-3, $quad

# From a drawn page

block onAPage:
  let page = read(
    at(20, 80, "A deep well and an exam-") & at(20, 68, "ple of a well-") &
      at(20, 56, "known word") & at(200, 56, "Cell")
  )
  doAssert page.text == "A deep well and an exam-\nple of a well-\nknown word\tCell",
    page.text.escape
  doAssert page.found("ell") == ["ell", "ell", "ell"]
  doAssert page.found("deep well") == ["deep well"]
  doAssert page.found("example of") == ["exam-\nple of"]
  doAssert page.found("exam-ple") == ["exam-\nple"]
  doAssert page.found("word cell") == ["word\tCell"]
  doAssert page.found("wellknown") == ["well-\nknown"]
  doAssert page.found("well-known") == ["well-\nknown"]
  # One hyphen goes and the other stays.
  doAssert page.found("example of a well-known") == ["exam-\nple of a well-\nknown"]

block ligatureOnAPage:
  let page = read("/U 10 Tf " & at(20, 50, "AE CDE CBDE"))
  doAssert page.text == "\uFB01n fin f\u00ADin", page.text.escape
  doAssert page.found("fin") == ["\uFB01n", "fin", "f\u00ADin"]
  doAssert page.found("\uFB01n") == ["\uFB01n", "fin", "f\u00ADin"]

# Quads. A letter of Courier is 6 points wide here and stands from 2.5 below its baseline
# to 7.5 above.

block overThreeLines:
  let
    page = read(at(20, 80, "x one two") & at(20, 68, "three") & at(20, 56, "four five"))
    matches = page.findText("ne two three fou")
  doAssert matches.len == 1 and matches[0].quads.len == 3
  matches[0].quads[0].near [(32.0, 77.5), (74.0, 77.5), (74.0, 87.5), (32.0, 87.5)]
  matches[0].quads[1].near [(20.0, 65.5), (50.0, 65.5), (50.0, 75.5), (20.0, 75.5)]
  matches[0].quads[2].near [(20.0, 53.5), (44.0, 53.5), (44.0, 63.5), (20.0, 63.5)]

block turned:
  # Up the page: the letters stand to the left of the baseline at x = 50.
  let up = read("0 1 -1 0 50 20 Tm (ab cd ef) Tj").findText("b c")
  doAssert up.len == 1 and up[0].quads.len == 1
  up[0].quads[0].near [(52.5, 20.0), (52.5, 50.0), (42.5, 50.0), (42.5, 20.0)]
  # Along (0.8, 0.6), from (10, 20), with the last word twice as large: 30 points long
  # and from 5 below the baseline to 15 above, where the first has 2.5 and 7.5.
  let slanted =
    read("0.8 0.6 -0.6 0.8 10 20 Tm (ab ) Tj /C 20 Tf (cd) Tj").findText("ab cd")
  doAssert slanted.len == 1 and slanted[0].quads.len == 1
  slanted[0].quads[0].near [(13.0, 16.0), (46.6, 41.2), (34.6, 57.2), (1.0, 32.0)]

block mirrored:
  # Upside down, so that `above` is lower on the page.
  let match = read("1 0 0 -1 20 50 Tm (ab ) Tj /C 20 Tf (cd) Tj").findText("ab cd")
  match[0].quads[0].near [(20.0, 55.0), (62.0, 55.0), (62.0, 35.0), (20.0, 35.0)]

block withoutSize:
  # Lines without a width or a height, or neither, and a place as far out as there is.
  func page(quads: array[2, Quad]): PageText =
    PageText(
      text: "a b",
      words: @[
        Word(first: 0, len: 1, quad: quads[0]), Word(first: 2, len: 1, quad: quads[1])
      ],
      lines: @[PageLine(count: 2, quad: quads[0])],
    )

  func upright(x0, y0, x1, y1: float32): Quad =
    [Point(x: x0, y: y0), Point(x: x1, y: y0), Point(x: x1, y: y1), Point(x: x0, y: y1)]

  template around(a, b: Quad): Quad =
    page([a, b]).findText("a b")[0].quads[0]

  around(upright(5, 5, 5, 9), upright(5, 4, 5, 8)).near(
    [(5.0, 4.0), (5.0, 4.0), (5.0, 9.0), (5.0, 9.0)]
  )
  around(upright(5, 5, 9, 5), upright(8, 5, 12, 5)).near(
    [(5.0, 5.0), (12.0, 5.0), (12.0, 5.0), (5.0, 5.0)]
  )
  around(upright(5, 5, 5, 5), upright(5, 5, 5, 5)).near(
    [(5.0, 5.0), (5.0, 5.0), (5.0, 5.0), (5.0, 5.0)]
  )
  const Far = 3.4028234e38'f32
  # Along the diagonal, so that the rectangle reaches twice as far to the left.
  let slanted: Quad = [
    Point(x: -Far, y: -Far),
    Point(x: Far, y: Far),
    Point(x: Far, y: Far),
    Point(x: -Far, y: Far),
  ]
  for corner in around(slanted, upright(-Far, -Far, Far, Far)):
    doAssert corner.isFinite

# Blanks

block blanks:
  doAssert "a  \u00A0b\tb a\n\nb".found("a b") == ["a  \u00A0b", "a\n\nb"]
  doAssert "a b".found("a \n b") == ["a b"]
  doAssert "a b ab".found("ab") == ["ab"]
  for what in ["", " ", "\n\t \u00A0", "\u00AD", " \u00AD "]:
    doAssert "a b\u00AD c".found(what).len == 0, what.escape
  doAssert "".found("a").len == 0

block blankAtTheEnds:
  doAssert "lines line\nline".found("line ") == ["line\n"]
  doAssert "line inline\nline".found(" line") == ["\nline"]
  doAssert "a a a".found(" a ") == [" a "]
  doAssert "exam-\nple".found("exam- ") == ["exam-\n"]
  doAssert "exam-\nple".found(" ple") == ["\nple"]

# Hyphens

block hyphens:
  for lineEnd in ["\n", "\n\n", " \n "]:
    let page = "exam-" & lineEnd & "ple"
    for what in ["example", "exam-ple", "exam- ple", page]:
      doAssert page.found(what) == [page], what.escape & " in " & page.escape
    doAssert page.found("exam ple").len == 0
    for what in ["exam--ple", "exam---ple", "--ple"]:
      doAssert page.found(what).len == 0, what & " in " & page.escape
  # Only a hyphen right behind a letter and at a line end can go.
  for page in [
    "exam-ple", "exam- ple", "exam-\tple", "exam -\nple", "exam--\nple", "exam-\n-ple"
  ]:
    doAssert page.found("example").len == 0, page.escape
    doAssert page.found(page) == [page], page.escape
  # The hyphen that `what` has is not the one that the page has for certain.
  doAssert "a-\nb-c".found("a-bc").len == 0
  doAssert "a-\nb-c".found("ab-c") == ["a-\nb-c"]
  doAssert "exam\u2010\nple exam\u2010ple".found("exam-ple") ==
    ["exam\u2010\nple", "exam\u2010ple"]
  doAssert "exam-ple".found("exam\u2010ple") == ["exam-ple"]

block hyphenAtTheEnds:
  doAssert "exam-\nple".found("-ple") == ["-\nple"]
  doAssert "exam-\nple".found("exam-") == ["exam-"]
  doAssert "exam-ple".found("m-") == ["m-"]
  doAssert "a -5 -\n5".found(" -5") == [" -5"]
  doAssert "a-".found("a--").len == 0
  doAssert "-a".found("--a").len == 0

block hyphensAlone:
  doAssert "a-b -- c-\nd".found("-") == ["-", "-", "-", "-"]
  doAssert "a-b -- c".found("--") == ["--"]
  doAssert "a - - b".found("- -") == ["- -"]

block softHyphens:
  doAssert "ex\u00ADam\u00ADple".found("example") == ["ex\u00ADam\u00ADple"]
  doAssert "example".found("ex\u00ADample") == ["example"]
  doAssert "exam\u00AD\nple".found("example") == ["exam\u00AD\nple"]
  doAssert "exam\u00AD\nple".found("exam\u00AD\nple") == ["exam\u00AD\nple"]
  # Elsewhere it takes no blank with it.
  doAssert "a\u00AD b \u00AD\nc".found("a b c") == ["a\u00AD b \u00AD\nc"]
  doAssert "a-\u00AD\nb a- \u00AD\nb".found("ab") == ["a-\u00AD\nb", "a- \u00AD\nb"]

# Dashes and quotes

const
  Signs = FindRules(matchSigns: true)
  Alike = [
    "-\u2010\u2011\u2012\u2013\u2014\u2212", "'\u2018\u2019\u201A\u201B\u2032",
    "\"\u201C\u201D\u201E\u201F\u2033",
  ]

block eachSign:
  for kind in Alike:
    # A name of its own: Nim 2.4.4 crashes in `runes` of an element of a constant.
    let signs = kind
    for a in signs.runes:
      for b in signs.runes:
        let page = "BH" & $a & "12"
        doAssert page.found("bh" & $b & "12") == [page], page.escape & " " & $b
        doAssert page.found("bh" & $b & "12", Signs).len == ord(a == b),
          page.escape & " " & $b
  # Signs of different kinds, and the neighbours of those that are listed, stay apart.
  for page in ["a'b", "a\"b", "a\u2015b", "a\u2017b", "a\u2034b"]:
    doAssert page.found("a-b").len == 0, page.escape
  doAssert "\u2015 \u2017 \u201C \u2034".found("'").len == 0
  doAssert "\u2018 \u2032 \u2034".found("\"").len == 0

block signsInARow:
  doAssert "a\u2013\u2014b".found("a--b") == ["a\u2013\u2014b"]
  doAssert "a--b".found("a\u2212\u2011b") == ["a--b"]
  doAssert "\u201C\u2019a\u2019\u201D".found("\"'a'\"") == ["\u201C\u2019a\u2019\u201D"]

block signsAlone:
  doAssert "a\u2013b \u2212 -".found("-") == ["\u2013", "\u2212", "-"]
  doAssert "a-b".found("\u2014") == ["-"]
  doAssert "a\u2013b -".found("-", Signs) == ["-"]
  doAssert "it\u2019s 'x'".found("\u2032") == ["\u2019", "'", "'"]

block dashAtALineEnd:
  # Only `-` and U+2010 are set there for a word that goes on.
  for dash in ["\u2011", "\u2012", "\u2013", "\u2014", "\u2212"]:
    for lineEnd in ["\n", " \n "]:
      let page = "exam" & dash & lineEnd & "ple"
      for what in ["example", "exam-ple", "exam" & dash & "ple"]:
        doAssert page.found(what).len == 0, page.escape & " " & what.escape
      doAssert page.found("exam- ple") == [page], page.escape
      doAssert page.found("-ple").len == 0, page.escape
  let page = "exam\u2010\nple"
  for what in ["example", "exam\u2010ple", "\u2010ple"]:
    doAssert page.found(what, Signs).len == 1, what.escape
  doAssert page.found("exam-ple", Signs).len == 0
  doAssert page.found("-ple", Signs).len == 0
  doAssert "exam-\nple".found("exam\u2010ple", Signs).len == 0
  doAssert "exam-\nple".found("\u2013ple") == ["-\nple"]
  doAssert "exam-\nple".found("\u2013ple", Signs).len == 0

block dashBesideOthers:
  doAssert "a \u2013 b".found("a - b") == ["a \u2013 b"]
  const Whole = FindRules(wholeWords: true)
  doAssert "well\u2014known".found("known", Whole) == ["known"]
  doAssert "\u2018known\u2019".found("'known'", Whole) == ["\u2018known\u2019"]
  for page in ["a\u00AD\u2013b", "a\u2013\u00ADb"]:
    doAssert page.found("a-b") == [page], page.escape
  doAssert "a\u2010\u00AD\nb".found("ab").len == 1
  doAssert "a\u2013\u00AD\nb".found("ab").len == 0

block brokenSigns:
  for what in ["-\xFF", "\xE2\x80", "'\xC3"]:
    doAssert "-\uFFFD \u2013\uFFFD \u2019\uFFFD \uFFFD\uFFFD".found(what).len == 0,
      what.escape

block signBytes:
  let matches = PageText(text: "1\u20132 1-2").findText("1-2")
  doAssert matches.len == 2
  doAssert (matches[0].first, matches[0].len) == (0'i32, 5'i32)
  doAssert (matches[1].first, matches[1].len) == (6'i32, 3'i32)
  # In WinAnsi, \226 is an en dash and \222 a closing quote.
  let page = read(at(20, 50, "BH\\22612\\222"))
  doAssert page.text == "BH\u201312\u2019", page.text.escape
  let drawn = page.findText("bh-12'")
  doAssert drawn.len == 1 and drawn[0].len == 10 and drawn[0].quads.len == 1
  drawn[0].quads[0].near [(20.0, 47.5), (56.0, 47.5), (56.0, 57.5), (20.0, 57.5)]

# Letters

block letterCase:
  doAssert "Depth DEPTH".found("dEpth") == ["Depth", "DEPTH"]
  doAssert "Depth DEPTH".found("DEPTH", FindRules(matchCase: true)) == ["DEPTH"]
  for (page, what) in {
    "ΟΔΟΣ οδος οδοσ": "οδος",
    "STRAẞE straße": "Straße",
    "İ i": "i",
    "ЖЁ жё": "Жё",
  }:
    doAssert page.found(what) == page.splitWhitespace, page
  doAssert "straße".found("strasse").len == 0

block ligatures:
  const Letters = ["ff", "fi", "fl", "ffi", "ffl", "st", "st"]
  for i, letters in Letters:
    let ligature = $Rune(0xFB00 + i)
    doAssert ("a" & ligature & "b").found("a" & letters & "b") == ["a" & ligature & "b"]
    doAssert ("a" & letters & "b").found("a" & ligature & "b") == ["a" & letters & "b"]
  doAssert "\uFB01 fi".found("fi", FindRules(matchCase: true)) == ["\uFB01", "fi"]
  doAssert "\uFB01".found("FI", FindRules(matchCase: true)).len == 0

block insideALigature:
  # The ligature is in the match whole, and no second match has it too.
  doAssert "o\uFB03ce".found("ice") == ["\uFB03ce"]
  doAssert "o\uFB03ce".found("of") == ["o\uFB03"]
  doAssert "\uFB00 \uFB00".found("f") == ["\uFB00", "\uFB00"]
  doAssert "a\uFB00a".found("af") == ["a\uFB00"]
  doAssert "\uFB00a".found("fa", FindRules(wholeWords: true)).len == 0

block wholeWords:
  const Whole = FindRules(wholeWords: true)
  doAssert "line lines inline line".found("line", Whole) == ["line", "line"]
  doAssert "well-known, known".found("known", Whole) == ["known", "known"]
  doAssert "line7 line\u0301 line\uFFFD élineé line.".found("line", Whole) == ["line"]
  doAssert "a(b)c".found("(b)", Whole) == ["(b)"]
  doAssert "exam-\nple examples".found("example", Whole) == ["exam-\nple"]
  # A match that is refused hides none that begins within it.
  doAssert "xa a a".found("a a", Whole) == ["a a"]

block noOverlap:
  doAssert "aaaa".found("aa") == ["aa", "aa"]
  doAssert "aaaaa".found("aa") == ["aa", "aa"]
  doAssert "abababa".found("aba") == ["aba", "aba"]
  doAssert "aabaaab".found("aaab") == ["aaab"]
  doAssert "ab".found("abc").len == 0
  # What is left of a place that failed has to be the beginning of `what` again.
  doAssert "abacabadcabadx".found("abacabadx").len == 0

block damaged:
  # A byte that is no UTF-8 is a character of its own, which no other hides in.
  doAssert "a\xFFb \xC3a \xE2\x82".found("a") == ["a", "a"]
  doAssert "a\xFFb".found("a\uFFFDb") == ["a\xFFb"]
  doAssert "a\uFFFDb".found("a\uFFFDb") == ["a\uFFFDb"]
  doAssert "a\uFFFDb".found("ab").len == 0
  # Nothing can be said about where such a text stands.
  for what in ["\xFF", "a\xFF", "\xC3", "a\xE2\x82"]:
    doAssert "a\xFF \xC3 \uFFFD a\uFFFD a\xE2\x82".found(what).len == 0, what.escape

# Large pages

block workInStep:
  # A search that begins anew at each letter takes thousands of times as long as the
  # short one. This one takes the same time but for the longer `what`.
  proc seconds(page, what: string): float =
    let started = cpuTime()
    doAssert page.found(what).len == 0
    cpuTime() - started

  let short = seconds("a".repeat(200_000), "ab")
  for (page, what) in {
    "a": "a".repeat(10_000) & "b",
    "a-": "a-".repeat(2_000) & "aa",
    "a-\n": "a".repeat(2_000) & "b",
    "a ": "a ".repeat(2_000) & "aa",
    "a": "a".repeat(2_000) & "-a",
    "-": "-".repeat(2_000) & "a",
    # The one gap without a hyphen comes too often to be met by the end of `what`.
    "a-".repeat(1_599) & "a": "a-".repeat(2_000) & "aa",
  }:
    let long = seconds(page.repeat(200_000 div page.len), what)
    doAssert long < 20 * short + 0.05,
      page.substr(0, 9).escape & ": " & $long & " s, not " & $short
  # Matches that were passed over are not compared again.
  let started = cpuTime()
  doAssert "a-".repeat(100_000).found("a-".repeat(2_000)).len == 50
  doAssert cpuTime() - started < 20 * short + 0.05

# Random texts

block fuzzedTexts:
  var rnd = initRand(75)
  for seed in FindSeeds:
    checkFind(seed)
  for _ in 1 .. 2000:
    checkFind(newSeqWith(rnd.rand(40), char(rnd.rand(255))).join)

block againstPlainSearch:
  var
    rnd = initRand(74)
    matches = 0
  func letters(rnd: var Rand, most: int): seq[string] =
    # The first ones more often, so that `what` stands in the page.
    for _ in 1 .. rnd.rand(most):
      result.add Alphabet[rnd.rand(if rnd.rand(2) > 0: 8 else: Alphabet.high)]

  for round in 1 .. 2000:
    let page = rnd.letters(16)
    var what = rnd.letters(3)
    if rnd.rand(2) > 0 and page.len > 0:
      let first = rnd.rand(page.high)
      what = page[first .. rnd.rand(first .. page.high)]
      # Without some of its hyphens and line ends.
      what.keepItIf(it notin Dashes and it notin ["\n", "\n\n"] or rnd.rand(2) > 0)
    let rules = FindRules(
      matchCase: rnd.rand(3) == 0,
      wholeWords: rnd.rand(3) == 0,
      matchSigns: rnd.rand(3) == 0,
    )
    matches += checkFound(page.join, what.join, rules)
  doAssert matches > 1000, $matches
