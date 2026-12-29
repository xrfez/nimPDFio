## Runs alone: it compares the times that short and long texts take.
## Without the module it did not compile.
##
## Removed one at a time from textlayout.nim: the letter before a hyphen broke signs, the
## accents that this letter may carry, or the Japanese two among them, accents; the letter
## behind it wholeWords, the hyphen before a soft hyphen signs; the check of the
## width broke the block nothing; the size and the font of a run without text, the check of
## its bytes and that of its colour, refusedText; CR LF as one line end, lineEnds; the
## thousandth of a point, exactFit; the rise and the depth of a font file, heights; size,
## colour or font in joining pieces, onePiecePerFont
## and paragraphAcrossRuns; the drop of blanks, blanks; the hyphen shown, and that it must
## fit, breaksWithoutBlanks; the refusal of a wide word, its hyphen and its cut, tooWide; the
## step back to the start of a line, secondWay; the checks of width, place and lines in `draw`
## and the block that takes a drawing back, nothing and refusedPlaces; the block around a
## colour, drawn. A scan of all that came before, at every 256th part, failed growth.
##
## Seen to fail, for how work grows, with a look at all earlier atoms at every 32nd one: growth.
## In fwritelayout.nim, the join of a letter and its accent, the two blanks and the half
## thousandth in the width were each removed alone: secondWayFindings failed.
## Without the standard-font substitution for U+2007 and U+202F, noBreakSpaces failed.

import std/[assertions, options, random, strutils, times, unicode]
import nimPDFio
import nimPDFio/fonts/std14
import nimPDFio/write/textlayout
import ./fuzz/[ffontsfnt, fwritelayout]

const
  Plain = sfHelvetica
  Bold = sfHelveticaBold
  Size = 11.0
  Wide = 500.0

func plain(text: string): TextRun =
  textRun(text, Plain, Size)

func bold(text: string): TextRun =
  textRun(text, Bold, Size)

func measure(text: string): float64 =
  Plain.textWidth(Size, text)

func texts(lines: openArray[textlayout.TextLine]): seq[string] =
  ## What stands in each line, with a bar between pieces.
  result = @[]
  for line in lines:
    var text = ""
    for i, piece in line.pieces:
      if i > 0:
        text.add '|'
      text.add piece.run.text
    result.add text

proc wrappedTexts(text: string, width: float64): seq[string] =
  texts(wrapped([plain(text)], width))

template refused(kind: typedesc, message: string, body: untyped) =
  try:
    body
    doAssert false, "not refused: " & message
  except PdfValueError, PdfUnsupportedError:
    let error = getCurrentException()
    doAssert error of kind, $error.name & ": " & error.msg
    doAssert error.msg == message, error.msg

block paragraphAcrossRuns:
  let runs = [
    plain("Please pay within "),
    bold("30 "),
    plain("days. Prints cost $18 each and ship flat from our studio."),
  ]
  let lines = wrapped(runs, 180)
  doAssert lines.texts ==
    @[
      "Please pay within |30 |days. Prints", "cost $18 each and ship flat from our",
      "studio.",
    ], $lines.texts
  # A word whose parts stand in two runs moves to the next line as a whole.
  let whole = wrapped([plain("one tw"), bold("ice")], measure("one twi"))
  doAssert whole.texts == @["one", "tw|ice"], $whole.texts

block widthsAndPlaces:
  let lines = wrapped([plain("one "), bold("two"), plain(" three four")], 55)
  doAssert lines.texts == @["one |two", "three four"]
  let two = Bold.textWidth(Size, "two")
  doAssert near(lines[0].width, measure("one ") + two)
  doAssert near(lines[0].pieces[1].x, measure("one "))
  doAssert near(lines[0].pieces[1].width, two)
  doAssert near(lines[1].width, measure("three four"))

block tooWide:
  let needed = formatFloat(measure("invoice"), ffDecimal, 3)
  refused(
    PdfValueError, "word \"invoice\" needs " & needed & " points, the line has 20"
  ):
    discard wrapped([plain("an in"), plain("voice")], 20)
  # The smallest part that has to stand together, with its hyphen.
  let part = formatFloat(measure("Donau-"), ffDecimal, 3)
  refused(PdfValueError, "word \"Donau-\" needs " & part & " points, the line has 32"):
    discard wrapped([plain("Donau\u00ADdampf")], 32)
  try:
    discard wrapped([plain("é".repeat(100))], 20)
    doAssert false, "a long word was taken"
  except PdfValueError as error:
    doAssert error.msg.startsWith("word \"" & "é".repeat(40) & "…\" needs 611."),
      error.msg

block exactFit:
  let exact = measure("one two")
  doAssert wrappedTexts("one two", exact) == @["one two"]
  doAssert wrappedTexts("one two", exact - 0.0009) == @["one two"]
  doAssert wrappedTexts("one two", exact - 0.002) == @["one", "two"]
  doAssert wrappedTexts("one", measure("one") - 0.0009) == @["one"]

block lineEnds:
  for mark in ["\r\n", "\r", "\n", "\u2028", "\u2029"]:
    doAssert wrappedTexts("a" & mark & "b", Wide) == @["a", "b"], escape(mark)
    doAssert wrappedTexts("a" & mark & mark & "b", Wide) == @["a", "", "b"],
      escape(mark)
    doAssert wrappedTexts("a" & mark, Wide) == @["a", ""], escape(mark)
  doAssert wrappedTexts("a\n\rb", Wide) == @["a", "", "b"]
  # CR and LF in two runs are still one line end.
  doAssert wrapped([plain("a\r"), bold("\nb")], Wide).texts == @["a", "b"]
  let empty = wrapped([plain("a\n"), textRun("\n", Plain, 22), plain("b")], Wide)
  doAssert empty.len == 3
  doAssert empty[1].pieces.len == 0 and empty[1].width == 0
  doAssert empty[0].height == 15 and empty[1].height == 30 and empty[2].height == 15

block tabs:
  doAssert wrappedTexts("a\tb", Wide) == @["a    b"]
  doAssert wrappedTexts("a\tb", measure("a    b") - 0.01) == @["a", "b"]

block blanks:
  doAssert wrappedTexts("a   b", Wide) == @["a   b"]
  doAssert wrappedTexts("aaa   bbb", measure("aaa   ")) == @["aaa", "bbb"]
  let trailing = wrapped([plain("a "), bold("  ")], measure("a"))
  doAssert trailing.texts == @["a"] and trailing[0].width == measure("a")
  # The blanks at a break are gone although they stand in two runs.
  doAssert wrapped([plain("aaa "), bold(" bbb")], 30).texts == @["aaa", "bbb"]
  doAssert wrappedTexts("  a\n  b", Wide) == @["  a", "  b"]
  doAssert wrappedTexts("  word", measure("word")) == @["word"]

block breaksWithoutBlanks:
  let narrow = measure("aaa bb")
  refused(
    PdfValueError,
    "word \"aaa\u00A0bbb\" needs " & formatFloat(measure("aaa bbb"), ffDecimal, 3) &
      " points, the line has " & formatFloat(narrow, ffDecimal, 3),
  ):
    discard wrappedTexts("aaa\u00A0bbb", narrow)
  doAssert wrappedTexts("c aaa\u00A0bbb", measure("aaa bbb")) == @["c", "aaa\u00A0bbb"]
  # A no-break space keeps its neighbors together, even beside a sign.
  doAssertRaises PdfValueError:
    discard wrappedTexts("19,-\u00A0€", measure("19,-"))
  doAssertRaises PdfValueError:
    discard wrapped([plain("19,-"), bold("\u00A0€")], measure("19,-"))
  doAssertRaises PdfValueError:
    discard wrappedTexts("19\u00A0-€", measure("19\u00A0-"))
  doAssertRaises PdfValueError:
    discard wrapped([plain("19\u00A0-"), bold("€")], measure("19\u00A0-"))
  # A soft hyphen shows only where the line breaks, and only if the hyphen fits too.
  doAssert wrappedTexts("aaa\u00ADbbb", Wide) == @["aaabbb"]
  doAssert wrappedTexts("aaa\u00ADbbb", measure("aaa-")) == @["aaa-", "bbb"]
  doAssert wrappedTexts("aa\u00ADa\u00ADbb", measure("aaa-") - 0.01) == @["aa-", "abb"]
  doAssert wrappedTexts("aaa\u00AD bbb", measure("aaa-")) == @["aaa", "bbb"]
  doAssert wrappedTexts("aaa\u00AD", Wide) == @["aaa"]
  doAssert wrappedTexts("aaa\u200Bbbb", Wide) == @["aaabbb"]
  doAssert wrappedTexts("aaa\u200Bbbb", measure("aaa-")) == @["aaa", "bbb"]

block signs:
  # A hyphen or dash between two letters may end a line, also at the edge of a run.
  for sign in ["-", "\u2013", "\u2014"]:
    let first = "aaa" & sign
    doAssert wrappedTexts(first & "bbb", Wide) == @[first & "bbb"]
    doAssert wrappedTexts(first & "bbb", measure(first)) == @[first, "bbb"], sign
    doAssert wrapped([plain(first), bold("bbb")], measure(first)).texts ==
      @[first, "bbb"]
    doAssert wrapped([plain("aaa"), plain(sign), plain("bbb")], measure(first)).texts ==
      @[first, "bbb"]
  doAssert wrappedTexts("Maß-Änderung", measure("Änderung")) ==
    @["Maß-", "Änderung"]
  # A soft hyphen behind a hyphen breaks there and shows no second one.
  doAssert wrappedTexts("aaa-\u00ADbbb", measure("aaa--")) == @["aaa-", "bbb"]
  doAssert wrappedTexts("19,-\u00AD€", measure("19,--")) == @["19,-", "€"]
  # A soft hyphen or a zero-width space before the hyphen is where the line breaks: the
  # hyphen behind it then stands between no two letters.
  for (word, lines) in [
    ("aaa\u00AD-bbb", @["aaa-", "-bbb"]), ("aaa\u200B-bbb", @["aaa", "-bbb"])
  ]:
    for cut in 0 ..< word.runeLen:
      let at = word.runeOffset(cut)
      let runs = [plain(word.substr(0, at - 1)), plain(word.substr(at))]
      doAssert wrapped(runs, measure("aaa-")).texts == lines, escape(word)
  # A minus or an option keeps its sign.
  doAssert wrappedTexts("aa -5", measure("aa -")) == @["aa", "-5"]
  doAssert wrappedTexts("a --b", measure("a --")) == @["a", "--b"]

block wholeWords:
  # What has no hyphen or dash between two letters has no place to break: a line that is a
  # hundredth of a point too narrow refuses it, also when it stands in two runs.
  for word in [
    "19,-€", "€19,-", "10–12", "2024-12-24", "24-Dec-2024", "+49-30-12",
    "COVID-19", "A4-B", "3/4", "km/h", "and/or", "http://aa", "a--b", "\"a\"—b",
    "a-(b)", "A4-Blatt", "rock'n'-roll", "a’-b", "“a”-b", "(a)-b", "a]–b",
  ]:
    let width = measure(word)
    doAssert wrappedTexts(word, width) == @[word]
    for cut in 0 ..< word.runeLen:
      let at = word.runeOffset(cut)
      let second = textRun(word.substr(at), Plain, Size, grey(0.5))
      let runs = [plain(word.substr(0, at - 1)), second]
      doAssert wrapped(runs, width).len == 1, word
      doAssertRaises PdfValueError:
        discard wrapped(runs, width - 0.01)

block noBreakSigns:
  # A word with a no-break space of any width, a no-break hyphen or a word joiner stays
  # whole, whatever stands beside the sign.
  let font = triangleFont(
    [
      (0x2D, 2),
      (0x61, 5),
      (0x62, 1),
      (0xA0, 4),
      (0x2007, 3),
      (0x2011, 6),
      (0x202F, 7),
      (0x2060, 8),
      (0xFEFF, 9),
    ]
  )
  for sign in ["\u00A0", "\u2007", "\u2011", "\u202F", "\u2060", "\uFEFF"]:
    for word in ["a-" & sign & "b", "a" & sign & "-b", "a" & sign & "b"]:
      let width = font.textWidth(Size, word)
      let lines = wrapped([textRun(word, font, Size)], width)
      doAssert lines.texts == @[word]
      doAssert lines[0].width == width
      doAssertRaises PdfValueError:
        discard wrapped([textRun(word, font, Size)], width - 0.01)

block noBreakSpaces:
  for (given, shown) in [
    ("10\u202F000 km", "10\u00A0000 km"),
    ("«\u202Foui\u202F»", "«\u00A0oui\u00A0»"),
    ("\u2007\u2007123", "\u00A0\u00A0123"),
    ("12\u20073\u2007", "12\u00A03\u00A0"),
  ]:
    let lines = wrapped([plain(given)], measure(shown))
    doAssert lines.texts == @[shown], given
    doAssert lines[0].width == wrapped([plain(shown)], measure(shown))[0].width, given
    let word = shown.split(' ')[0]
    doAssert wrappedTexts(given, measure(word))[0] == word, given
    doAssertRaises PdfValueError:
      discard wrappedTexts(given, measure(word) - 0.01)

block randomNoBreakSpaces:
  var rng = initRand(103)
  for i in 0 ..< 20_000:
    let sign = ["\u202F", "\u2007"][i mod 2]
    var given = ""
    for _ in 0 ..< rng.rand(8):
      given.add rng.sample(["a", "e\u0301", "-", " ", "\u200B", "\u00AD", sign])
    given.add sign
    for _ in 0 ..< rng.rand(8):
      given.add rng.sample(["b", "é", "-", " ", "\u200B", "\u00AD", sign])
    let shown = given.replace(sign, "\u00A0")
    let width = 110.0 + float64(rng.rand(70))
    # Keep every word short enough to fit while allowing breaks between them.
    let actual = wrapped([plain([given, given, given].join(" "))], width)
    let expected = wrapped([plain([shown, shown, shown].join(" "))], width)
    doAssert actual == expected, given

block accents:
  # A letter may be written as several characters: the accents behind it are part of it,
  # also where a run ends between them.
  let font = triangleFont(
    [
      (0x2D, 2),
      (0x34, 3),
      (0x61, 5),
      (0x62, 1),
      (0x301, 6),
      (0x308, 7),
      (0x200C, 8),
      (0x200D, 9),
      (0x3099, 11),
      (0x30C8, 12),
      (0xFE0F, 10),
    ]
  )

  proc twoRuns(word: string, cut: int): array[2, TextRun] =
    let at = word.runeOffset(cut)
    [textRun(word.substr(0, at - 1), font, Size), textRun(word.substr(at), font, Size)]

  for (first, rest) in [
    ("a\u0301-", "b"),
    ("a\u0301\u0308-", "ab"),
    ("a-", "b\u0301"),
    ("a\u0308-", "b\u0301a"),
    ("\u30C8\u3099-", "a"),
  ]:
    let word = first & rest
    for cut in 0 ..< word.runeLen:
      doAssert wrapped(twoRuns(word, cut), font.textWidth(Size, first)).texts ==
        @[first, rest], escape(word)
  # Whole stays a word whose hyphen has an accent of its own, whose accent stands on a digit
  # or on nothing, or with a joiner or a variation selector before the hyphen.
  for word in [
    "a-\u0301b", "\u0301-b", "4\u0301-b", "a\u200C-b", "a\u200D-b", "a\uFE0F-b",
    "a\u0301\u200D-b",
  ]:
    let width = font.textWidth(Size, word)
    for cut in 0 ..< word.runeLen:
      doAssert wrapped(twoRuns(word, cut), width).len == 1, escape(word)
      doAssertRaises PdfValueError:
        discard wrapped(twoRuns(word, cut), width - 0.01)

template sameRefusal(font: untyped, given: string) =
  ## `wrapped` must raise what `Content.text` raises, and the page stay as it was.
  var c: Content
  c.line(1, 1, 2, 2, 1)
  let before = c
  var expected, got: ref CatchableError = nil
  try:
    c.text(1, 2, font, Size, given)
  except PdfValueError, PdfUnsupportedError:
    expected = (ref CatchableError)(getCurrentException())
  try:
    c.draw(wrapped([plain("before "), textRun(given, font, Size)], Wide), 1, 2, Wide)
  except PdfValueError, PdfUnsupportedError:
    got = (ref CatchableError)(getCurrentException())
  doAssert expected != nil and got != nil, "not refused: " & escape(given)
  doAssert got.name == expected.name and got.msg == expected.msg, got.msg
  doAssert c == before

let face = layoutFace()

block refusedText:
  sameRefusal(Plain, "a \u4E2D b")
  sameRefusal(Plain, "a \u05D0 b")
  sameRefusal(Plain, "a\x0Bb")
  sameRefusal(Plain, "tab\there \xFF")
  sameRefusal(Plain, "\xC0\x80")
  sameRefusal(face, "a x")
  sameRefusal(face, "a \u05D0")
  sameRefusal(face, "a \u0915")
  sameRefusal(face, "a b\xE2\x82")
  sameRefusal(FontFace(), "a")
  # Also when nothing is there to measure.
  refused(PdfValueError, "FontFace without a font"):
    discard wrapped([textRun("", FontFace(), Size)], Wide)
  refused(PdfValueError, "invalid PDF font size 0.0"):
    discard wrapped([textRun("", Plain, 0)], Wide)
  refused(PdfValueError, "PDF green component outside 0.0..1.0: 2.0"):
    discard wrapped([textRun("a", Plain, Size, rgb(0, 2, 0))], Wide)
  # A font of digits has no blank and no hyphen, and needs none unless the text does.
  let digits = triangleFont([(0x31, 1)])
  doAssert wrapped([textRun("11", digits, Size)], Wide).texts == @["11"]
  doAssertRaises PdfEncodingError:
    discard wrapped([textRun("1 1", digits, Size)], Wide)
  doAssertRaises PdfEncodingError:
    discard wrapped([textRun("1\u00AD1", digits, Size)], Wide)

block nothing:
  doAssert wrapped([], Wide).len == 0
  let empty = wrapped([plain("")], Wide)
  doAssert empty.len == 1 and empty[0].pieces.len == 0 and empty[0].height == 15
  doAssert wrapped([plain(""), bold("")], Wide).len == 1
  doAssert wrapped([plain("   ")], Wide).texts == @[""]
  for width in [0.0, -1.0, NaN, Inf, 1.1e12]:
    let message = "width of the lines not above 0 and up to 1e12 points: " & $width
    refused(PdfValueError, message):
      discard wrapped([], width)
    refused(PdfValueError, message):
      var c: Content
      c.draw([], 0, 0, width)

block heights:
  for font in StandardFont:
    let line = wrapped([textRun(" ", font, Size)], Wide)[0]
    doAssert line.above == 11 and line.below == 4 and line.height == 15
    # The letters of every standard font stay inside the line.
    let metrics = parseEnum[Std14Font]($font).metrics
    if metrics.ascent.isSome:
      doAssert metrics.ascent.get.float64 * Size / 1000 <= line.above
      doAssert -metrics.descent.get.float64 * Size / 1000 <= line.below
  let mixed = wrapped([plain("a "), textRun("b", Bold, 22), plain(" c")], Wide)[0]
  doAssert mixed.above == 22 and mixed.below == 8
  # A big blank that falls away at the end does not count.
  doAssert wrapped([plain("a"), textRun(" ", Plain, 40)], Wide)[0].height == 15
  # A font file that reaches higher and lower than the size. A gap that it asks for between
  # the lines is added below, and one below zero counts as none.
  for (gap, below) in [(90, 7.59), (0, 6.6), (-220, 6.6)]:
    var tables = triangleTables([(0x61, 1)])
    for table in tables.mitems:
      if table.tag == "hhea":
        table.bytes[4 .. 9] = be16(1500, -600, gap)
    let tall = newFontFace(fontFile(tables))
    let line = wrapped([textRun("a", tall, Size), plain("b")], Wide)[0]
    doAssert line.above == tall.ascent(Size) and line.above > 11
    doAssert near(line.below, below), $gap

block onePiecePerFont:
  let lines = wrapped([plain("one "), plain("two"), plain(" three")], Wide)
  doAssert lines.texts == @["one two three"]
  var c: Content
  c.draw(lines, 10, 100, Wide)
  doAssert c.bytes.shownOn.len == 1
  let red = rgb(1, 0, 0)
  let kinds = wrapped(
    [
      plain("a"),
      textRun("b", Plain, Size, red),
      textRun("c", Plain, Size, red),
      textRun("d", Plain, 12, red),
      textRun("a", face, 12, red),
      textRun("b", face, 12, red),
      textRun("c", layoutFace(), 12, red),
    ],
    Wide,
  )
  doAssert kinds.texts == @["a|bc|d|ab|c"], $kinds.texts

block drawn:
  let lines = wrapped(
    [plain("right "), textRun("red", Plain, Size, rgb(1, 0, 0)), bold(" end")], 45
  )
  doAssert lines.texts == @["right |red", "end"]
  for (align, first, second) in [
    (taLeft, 0.0, 0.0),
    (taRight, 60 - lines[0].width, 60 - lines[1].width),
    (taCentre, 30 - lines[0].width / 2, 30 - lines[1].width / 2),
  ]:
    var c: Content
    doAssert c.draw(lines, 100, 200, 60, align) == 170
    let shown = c.bytes.shownOn
    doAssert shown.len == 3
    doAssert near(shown[0].x, 100 + first) and shown[0].y == 189
    doAssert near(shown[1].x, 100 + first + measure("right ")) and shown[1].y == 189
    doAssert near(shown[2].x, 100 + second) and shown[2].y == 174
    # The colour ends with its piece.
    doAssert c.bytes.count("1 0 0 rg\nBT") == 1
    doAssert "(red) Tj ET\nQ\nBT /Helvetica-Bold" in c.bytes, c.bytes
  var c: Content
  doAssert c.draw([], 0, 77, 60) == 77
  doAssert c.bytes.shownOn.len == 0

block refusedPlaces:
  let lines = wrapped([plain("two one")], measure("one"))
  var c: Content
  c.text(1, 1, Plain, 9, "before")
  let before = c
  refused(PdfValueError, "line 2 needs 18.348 points, there are 18"):
    c.draw(lines, 10, 100, 18)
  c.draw(lines, 10, 100, lines[1].width - 0.0009)
  c = before
  for (x, name) in [(NaN, "nan"), (Inf, "inf"), (-1.1e12, "-1100000000000.0")]:
    refused(PdfValueError, "x of the lines outside ±1e12: " & name):
      c.draw([], x, 100, 60)
    refused(PdfValueError, "y of the lines outside ±1e12: " & name):
      c.draw([], 10, x, 60)
  # The first line has room above the furthest point, the second has not.
  doAssertRaises PdfValueError:
    c.draw(lines, 10, -1e12 + 20, 60)
  doAssert c == before

block textOfThePage:
  # The words that a page shows are the words given.
  let words =
    "Größe 10–12 (Maß) costs 5 Euro \\ and more—see page 3/4 of the well-known price list"
  for width in [60.0, 90.0, 200.0, Wide]:
    let lines = wrapped([plain(words)], width)
    checkDrawn(lines, width)
    var c: Content
    c.draw(lines, 30, 700, width)
    var text = ""
    for i, shown in c.bytes.shownOn:
      if i > 0 and not text.endsWith("—") and not text.endsWith("-"):
        text.add ' '
      text.add shown.text
    doAssert text == words, text
  let lines = wrapped([textRun("ab c\u00A0a a-b", face, Size)], 40)
  checkDrawn(lines, 40)
  checkDrawn(wrapped([plain("€")], Wide), Wide)
  # The same from a file that was written and opened.
  var doc = initPdfDocument()
  var c: Content
  c.draw(wrapped([plain(words)], 90), 30, 700, 90)
  let operators = c.bytes
  doc.addPage(PageA4, c)
  doc.finish()
  var r = openPdf(doc.take())
  let page = r.page(r.readPages(), 0)
  doAssert page.contents.len == 1
  doAssert r.decoded(page.contents[0]) == @(
    operators.toOpenArrayByte(0, operators.high)
  )

block secondWay:
  # The same checks as the fuzz target.
  var rng = initRand(11)
  var wrappedOnes = 0
  for _ in 0 ..< 20_000:
    var data = newSeq[byte](1 + rng.rand(40))
    for b in data.mitems:
      b = byte(rng.rand(255))
      if b < 6 and rng.rand(2) > 0: # Fewer changes of the font, for longer words.
        b = 23
    if checkBytes(data, face) > 1:
      inc wrappedOnes
  doAssert wrappedOnes > 5_000, $wrappedOnes
  # Accents written apart, which only the font file has: 4 and 5 start a run in it, 253 is
  # an accent, the others are a, b, a hyphen, a dash, a blank and the two signs to break at.
  var withAccents = 0
  for _ in 0 ..< 5_000:
    var data = @[byte(40 + rng.rand(120)), 4]
    for _ in 0 .. rng.rand(11):
      data.add rng.sample([20'u8, 21, 253, 253, 26, 26, 29, 23, 30, 31, 5])
    if checkBytes(data, face) > 1:
      inc withAccents
  doAssert withAccents > 500, $withAccents
  # What the standard fonts print otherwise than it is written: 250 is a no-break hyphen, 251
  # and 252 show nothing, 253 is an accent, which only an a takes, 0 starts a run in the
  # same font and 4 one in the font file.
  var withSubstitutes = 0
  for _ in 0 ..< 20_000:
    var data = @[byte(20 + rng.rand(80))]
    if rng.rand(3) == 0:
      data.add 4
    for _ in 0 .. 4 + rng.rand(20):
      case rng.rand(12)
      of 0, 1, 2:
        data.add [20'u8, 253]
      of 3:
        data.add [20'u8, 0, 253]
      else:
        data.add rng.sample([20'u8, 21, 23, 23, 23, 26, 30, 31, 250, 251, 252, 252, 0])
    if checkBytes(data, face) > 1:
      inc withSubstitutes
  doAssert withSubstitutes > 5_000, $withSubstitutes

block secondWayFindings:
  # What the check of the fuzz target once got wrong itself.
  proc linesOf(hex: string): int =
    let data = parseHexStr(hex)
    checkBytes(data.toOpenArrayByte(0, data.high), face)

  # An o and its accent print as one letter, on the third of four lines.
  doAssert linesOf("3CE86A23EDFF6FFDE8E8031B11032B1B0500") == 4
  for (_, pair) in Pairs:
    doAssert checkLayout(@[plain(pair)], Wide) == 1
  for blank in ["\u2007", "\u202F"]:
    doAssert checkLayout(@[plain("a" & blank & "b")], Wide) == 1
  # Each measures 0.0005 more than the line, so it fits. With 0.001 more, a sum by letters
  # and one by words differed in the last bit.
  doAssert linesOf("2F1A1A1B1B1A1614160216") == 1
  doAssert linesOf("2F16141A16141A1A0216") == 1

proc seconds(runs: openArray[TextRun], width: float64): float64 =
  ## The shortest of three times that it takes to wrap the runs, or to refuse them.
  result = Inf
  for _ in 1 .. 3:
    let start = cpuTime()
    try:
      doAssert wrapped(runs, width).len > 0
    except PdfValueError as error:
      doAssert error.msg.len < 300
    result = min(result, cpuTime() - start)

block growth:
  # On the clock, as a count would stand in the loop over each character. 64 times the
  # text may take ten times 64 as long; quadratic work takes 4096 times.
  const Short = 1 shl 14
  for (part, width) in [
    ("some words of a text ", 200.0), # Ordinary lines.
    ("some words of a text ", 1e9), # One line.
    ("x", 200.0), # A word too wide.
    ("x\u00AD", 200.0),
    ("x\u00AD", 1e9),
    ("\n", 200.0),
    (" ", 200.0),
    ("-", 200.0),
  ]:
    let short = part.repeat(Short div part.len)
    let once = seconds([plain(short)], width)
    let long = seconds([plain(short.repeat(64))], width)
    doAssert long < 640 * once + 0.05,
      escape(part) & ": " & $once & " s, then " & $long & " s"
  var letters = newSeq[TextRun]()
  for i in 0 ..< 1 shl 16:
    letters.add(
      if i mod 2 == 0:
        plain("x")
      else:
        bold("y")
    )
  let once = seconds(letters.toOpenArray(0, letters.len div 64 - 1), 1e9)
  doAssert seconds(letters, 1e9) < 640 * once + 0.05
