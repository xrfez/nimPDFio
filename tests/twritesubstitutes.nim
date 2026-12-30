## What the standard fonts print for characters that they lack and that come along with text
## copied from elsewhere. Without the module it did not compile.
##
## `breakable`: without it the file did not compile. Each of its rules, and the drop of U+200B
## in the footer, was removed alone and failed everyMark, oddInput or reportLines.
##
## Removed one at a time from substitutes.nim: the drop of the invisible signs failed
## invisible, the hyphen for U+2011 noBreakHyphen, the joining of an accent allPairs. From
## textlayout.nim: leaving out ink that prints nothing failed invisible; the same font for a
## letter and its accent, the check for an empty run, and what is remembered of the accent,
## accentInTheNextRun; what is printed before a soft hyphen, hyphenBeforeSoftHyphen; the
## two fonts of signs, or font files, otherFonts; quoting the text as given, invisible. From
## reportfooter.nim: what the font prints for the footer failed everyPlaceOfAReport, and so
## did the check of its bytes in `printed`.
## Without the space substitution, noBreakSpacesInReports failed.
## Without the check for adjacent dots and hyphens, punctuationRuns put marks inside them.
## Without the check behind dots and hyphens before other signs, addressPairs failed.

import
  std/[assertions, options, os, osproc, random, sequtils, strutils, tempfiles, unicode]
import nimPDFio
import nimPDFio/liberation
import nimPDFio/write/[substitutes, textlayout]
import ./fuzz/[ffontsfnt, fwritelayout]

const
  Plain = sfHelvetica
  Bold = sfHelveticaBold
  Size = 11.0
  Wide = 500.0
  Invisible = ["\u2060", "\uFEFF"]
  LatinFonts = {StandardFont.low .. StandardFont.high} - {sfSymbol, sfZapfDingbats}
  EncodingAdvice =
    ". Try liberationFace() from nimPDFio/liberation or use newFontFace " &
    "with a TrueType font that covers it."

func plain(text: string): TextRun =
  textRun(text, Plain, Size)

func bold(text: string): TextRun =
  textRun(text, Bold, Size)

func measure(text: string): float64 =
  Plain.textWidth(Size, text)

func texts(lines: openArray[TextLine]): seq[string] =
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

template refused(message: string, body: untyped) =
  try:
    body
    doAssert false, "not refused: " & message
  except PdfValueError as error:
    doAssert error.msg == message, error.msg

template refusedAs(kind: typedesc, message: string, body: untyped) =
  try:
    body
    doAssert false, "not refused: " & message
  except kind as error:
    doAssert error.msg == message, error.msg

func needs(shown: string, width: float64): string =
  ## The end of the message for a word that is wider than its line.
  " needs " & shownPoints(measure(shown)) & " points, the line has " & shownPoints(
    width
  )

block allPairs:
  doAssert Pairs.len == 58
  for (letter, pair) in Pairs:
    doAssert precomposed(pair.runeAt(0), pair.runeAt(1)) == letter.runeAt(0), letter
    for font in LatinFonts:
      let lines = wrapped([textRun(pair, font, Size)], Wide)
      doAssert lines.texts == @[letter]
      doAssert lines[0].width == font.textWidth(Size, letter)
    # The two are one place for breaks: a hyphen between letters may end the line.
    let word = pair & "-" & pair
    doAssert wrappedTexts(word, measure(letter & "-")) == @[letter & "-", letter]
    doAssert wrappedTexts("a" & pair & "b", Wide) == @["a" & letter & "b"]
  # No other two characters make a letter.
  var found = 0
  for base in 0 .. 0x2FF:
    for accent in 0x2F0 .. 0x380:
      if precomposed(Rune(base), Rune(accent)) != Rune(0):
        inc found
  doAssert found == Pairs.len, $found

block leastSubstituted:
  # The layout looks at no character below the constant.
  for code in 0 ..< LeastSubstituted:
    doAssert not Rune(code).isSubstituted

block invisible:
  for sign in Invisible:
    for (text, lines) in [
      ("wo" & sign & "rd", @["word"]),
      (sign & "word", @["word"]),
      ("word" & sign, @["word"]),
      (sign, @[""]),
      ("a\n" & sign & "\nb", @["a", "", "b"]),
      ("a" & sign & " b", @["a b"]),
      ("a " & sign & "b", @["a b"]),
      ("a " & sign & " b", @["a  b"]),
      ("a " & sign, @["a"]),
      (sign & sign & "a" & sign & sign, @["a"]),
    ]:
      let got = wrapped([plain(text)], Wide)
      doAssert got.texts == lines, escape(text)
      for i, line in got:
        doAssert line.width == measure(lines[i]), escape(text)
        doAssert line.height == 15
        doAssert line.pieces.len == ord(lines[i].len > 0)
    # Beside a blank, a zero-width space or a soft hyphen the line breaks as without it.
    let narrow = measure("aaa-")
    for text in ["aaa" & sign & " bbb", "aaa " & sign & "bbb", "aaa " & sign & " bbb"]:
      doAssert wrappedTexts(text, narrow) == @["aaa", "bbb"], escape(text)
    doAssert wrappedTexts("aaa" & sign & "\u200Bbbb", narrow) == @["aaa", "bbb"]
    doAssert wrappedTexts("aaa\u200B" & sign & "bbb", narrow) == @["aaa", "bbb"]
    doAssert wrappedTexts("aaa" & sign & "\u00ADbbb", narrow) == @["aaa-", "bbb"]
    doAssert wrappedTexts("aaa\u00AD" & sign & "bbb", narrow) == @["aaa-", "bbb"]
    # Alone it is no word that a soft hyphen could end.
    doAssert wrappedTexts("aaa " & sign & "\u00ADbbb", measure("aaa -")) ==
      @["aaa", "bbb"]
    doAssert wrapped([plain("aaa "), bold(sign), plain("\u00ADbbb")], measure("aaa -")).texts ==
      @["aaa", "bbb"]
    # No line breaks at a hyphen beside it.
    for word in ["aaa-" & sign & "bbb", "aaa" & sign & "-bbb"]:
      refused("word \"" & word & "\"" & needs("aaa-bbb", narrow)):
        discard wrappedTexts(word, narrow)
      doAssert wrappedTexts("c " & word, measure("aaa-bbb")) == @["c", "aaa-bbb"]
    # In a run of its own it draws nothing, and still holds together.
    let own = wrapped([plain("aaa-"), textRun(sign, Bold, 30), plain("bbb")], Wide)
    doAssert own.texts == @["aaa-bbb"] and own[0].height == 15
    doAssertRaises PdfValueError:
      discard wrapped([plain("aaa-"), bold(sign), plain("bbb")], narrow)

block noBreakHyphen:
  let lines = wrapped([plain("A\u20114")], Wide)
  doAssert lines.texts == @["A-4"] and lines[0].width == measure("A-4")
  refused("word \"aaa\u2011bbb\"" & needs("aaa-bbb", 25)):
    discard wrappedTexts("aaa\u2011bbb", 25)
  doAssertRaises PdfValueError:
    discard wrapped([plain("aaa\u2011"), bold("bbb")], 25)
  doAssert wrappedTexts("c aaa\u2011bbb", measure("aaa-bbb")) == @["c", "aaa-bbb"]

block hyphenBeforeSoftHyphen:
  # A soft hyphen shows no second hyphen behind one that is printed, whatever wrote it.
  let narrow = measure("aaa--")
  for hyphen in ["-", "-\u2060", "\u2011", "\u2011\uFEFF"]:
    doAssert wrappedTexts("aaa" & hyphen & "\u00ADbbb", narrow) == @["aaa-", "bbb"]
    doAssert wrapped([plain("aaa" & hyphen), plain("\u00ADbbb")], narrow).texts ==
      @["aaa-", "bbb"]

block refusedAccents:
  for (text, sign) in [
    ("e\u0301\u0301", "U+0301"),
    ("e\u0301\u0308", "U+0308"),
    ("a\u0327\u0301", "U+0327"),
    ("é\u0301", "U+0301"),
    ("x\u0301", "U+0301"),
    ("4\u0301", "U+0301"),
    ("\u0301", "U+0301"),
    ("a \u0301", "U+0301"),
    ("a\n\u0301", "U+0301"),
    ("e\u2060\u0301", "U+0301"),
    ("e\u0304", "U+0304"),
    ("\u30AB\u3099", "U+30AB"),
  ]:
    refused("Helvetica cannot encode " & sign & EncodingAdvice):
      discard wrappedTexts(text, Wide)

block accentInTheNextRun:
  let red = rgb(1, 0, 0)
  for second in [
    textRun("\u0301t\u00E9", Plain, Size),
    textRun("\u0301t\u00E9", Plain, 20),
    textRun("\u0301t\u00E9", Plain, Size, red),
  ]:
    let lines = wrapped([plain("a e"), plain(""), second], Wide)
    let joined = second.size == Size and second.color.isNone
    doAssert lines.texts == @[if joined: "a été" else: "a é|té"], $lines.texts
    let first = lines[0].pieces[0]
    doAssert first.run.size == Size and first.run.color.isNone
    if not joined:
      doAssert near(first.width, measure("a é"))
  # The letter is one place for breaks, and the accent may be all there is of the run.
  let narrow = measure("4é-")
  doAssert wrapped([plain("4e"), plain("\u0301-b")], narrow).texts == @["4é-", "b"]
  doAssert wrapped([plain("4e"), plain("\u0301"), plain("-b")], narrow).texts ==
    @["4é-", "b"]
  refused("word \"ae\u0301\"" & needs("aé", 5)):
    discard wrapped([plain("ae"), plain("\u0301")], 5)
  refused("Helvetica cannot encode U+0301" & EncodingAdvice):
    discard wrapped([plain("e"), plain("\u0301\u0301")], Wide)
  refused("Helvetica cannot encode U+0301" & EncodingAdvice):
    discard wrapped([plain("e\u0301"), plain("\u0301")], Wide)
  refused("Helvetica cannot encode U+0301" & EncodingAdvice):
    discard wrapped([plain("e"), plain("\u0301"), plain("\u0301")], Wide)
  refused("Helvetica-Bold cannot encode U+0301" & EncodingAdvice):
    discard wrapped([plain("e"), bold("\u0301")], Wide)
  let face = layoutFace()
  refused("Helvetica cannot encode U+0301" & EncodingAdvice):
    discard wrapped([textRun("a", face, Size), plain("\u0301")], Wide)
  doAssert wrapped([plain("a"), textRun("\u0301", face, Size)], Wide).texts ==
    @["a|\u0301"]
  # A word joiner alone in a line that ends in a blank leaves no width behind.
  doAssert wrapped([plain("a "), bold("\u2060")], Wide)[0].width == measure("a")

block otherFonts:
  # A font file shows what it holds, and is refused what it lacks.
  let face = layoutFace()
  let given = "a\u0301 a\u2011b a\u2060b \uFEFF"
  doAssert wrapped([textRun(given, face, Size)], Wide).texts == @[given]
  let bare = triangleFont([(0x61, 1)])
  for sign in ["\u0301", "\u2011", "\u2060", "\uFEFF", "\u202F", "\u2007"]:
    let code = toHex(int(sign.runeAt(0)), 4)
    doAssertRaises PdfEncodingError:
      discard wrapped([textRun("a" & sign, bare, Size)], Wide)
    for font in [sfSymbol, sfZapfDingbats]:
      refused($font & " cannot encode U+" & code & EncodingAdvice):
        discard wrapped([textRun(sign, font, Size)], Wide)
    # What is drawn by hand is not looked at.
    var c: Content
    refused("Helvetica cannot encode U+" & code & EncodingAdvice):
      c.text(0, 0, Plain, Size, sign)

block textAsGiven:
  # A message quotes the text of the caller, and the runs stay as they were.
  let runs = [plain("Cafe\u0301\u2011"), bold("\u2060"), plain("Bar\uFEFF x")]
  let before = runs
  refused("word \"Cafe\u0301\u2011\u2060Bar\uFEFF\"" & needs("Café-Bar", 20)):
    discard wrapped(runs, 20)
  doAssert wrapped(runs, Wide).texts == @["Café-Bar x"]
  for i, run in runs:
    doAssert run.text == before[i].text
  try:
    discard wrappedTexts("e\u0301".repeat(100), 20)
    doAssert false, "a long word was taken"
  except PdfValueError as error:
    doAssert error.msg.startsWith("word \"" & "e\u0301".repeat(20) & "…\" needs 611."),
      error.msg

block randomParagraphs:
  # Lines break where they break without the invisible signs and with the single letters.
  # Beside a hyphen an invisible sign takes away a place to break: see `invisible`.
  var rng = initRand(1512)
  var several = 0
  for _ in 0 ..< 1_000:
    var given = @[plain("")]
    var clean = @[plain("")]
    var afterHyphen = false
    for i in 1 .. 80 + rng.rand(200):
      let kind =
        if i mod 15 == 0:
          6
        else:
          rng.rand(19) # So that no word is too wide.
      var part, simple = ""
      case kind
      of 0 .. 2:
        let (letter, pair) = rng.sample(Pairs)
        part = pair
        simple = letter
      of 3, 4:
        if not afterHyphen:
          part = rng.sample(Invisible)
      of 5:
        part = rng.sample(["\u00AD", "\u200B", "\n", "\u00A0", "x-y"])
        simple = part
      of 6 .. 9:
        part = " "
        simple = part
      else:
        part = $rng.sample({'a' .. 'z', 'A' .. 'Z', '0' .. '9', '.'})
        simple = part
      if rng.rand(30) == 0 and part.runeLen == 2 and simple.runeLen == 1:
        # The accent starts the next run.
        given[^1].text.add part[0]
        given.add given[^1]
        given[^1].text = part.substr(1)
      else:
        given[^1].text.add part
      clean[^1].text.add simple
      if rng.rand(40) == 0:
        let run = textRun("", rng.sample([Plain, Bold, sfTimesRoman]), Size)
        given.add run
        clean.add run
    let width = 180.0 + float64(rng.rand(200))
    let lines = wrapped(given, width)
    let wanted = wrapped(clean, width)
    doAssert lines.texts == wanted.texts, $given
    var a, b: Content
    a.draw(lines, 30, 700, width)
    b.draw(wanted, 30, 700, width)
    doAssert a.bytes == b.bytes
    checkDrawn(lines, width)
    if lines.len > 1:
      inc several
  doAssert several > 900, $several

func reportTheme(font: TextFont): ReportTheme =
  ReportTheme(
    bodyFont: font, boldFont: font, headingFont: font, table: TableStyle(headFont: font)
  )

proc report(text, footer: string, theme = ReportTheme()): string =
  ## A report with the text wherever a report takes text.
  var r = initReport(PageA4, theme = theme, footer = footer)
  r.heading(text)
  r.paragraph(text, bold(text))
  r.paragraph(TextRun(text: text, font: theme.bodyFont, size: Size))
  r.beginTable([column(text)])
  r.row(text)
  r.endTable(text)
  r.finish()
  r.take()

block noBreakSpacesInReports:
  const Given = "10\u202F000\u2007km"
  const Shown = "10\u00A0000\u00A0km"
  for font in LatinFonts:
    let theme = reportTheme(toTextFont(font))
    for numbers in ["", " $page of $pages"]:
      doAssert report(Given, Given & numbers, theme) ==
        report(Shown, Shown & numbers, theme), $font & numbers
  let face = triangleFont(
    (0x20 .. 0x7E).toSeq.mapIt((it, 1)) & @[(0xA0, 2), (0x2007, 3), (0x202F, 4)]
  )
  let theme = reportTheme(toTextFont(face))
  for numbers in ["", " $page of $pages"]:
    let pdf = report(Given, Given & numbers, theme)
    doAssert pdf != report(Shown, Given & numbers, theme)
    doAssert report("10", Given & numbers, theme) != report(
      "10", Shown & numbers, theme
    )

block everyPlaceOfAReport:
  # The footer does not wrap, and is a form of its own when it names the number of pages.
  const
    Given = "Cafe\u0301\u2011Ba\u2060r"
    Shown = "Café-Bar"
  for numbers in ["", " $page", " $page of $pages"]:
    doAssert report(Given, Given & numbers) == report(Shown, Shown & numbers), numbers
  # The name of a number ends at a sign that shows nothing.
  doAssert report("a", "$page\u2060s") == report("a", "1s")
  refused("report footer: Helvetica cannot encode U+0301" & EncodingAdvice):
    discard report("a", "x\u0301")
  # Bytes that are no UTF-8 do not become a letter: the second is U+0301, a byte too long.
  for bytes in ["\xFF", "e\xE0\x8C\x81"]:
    doAssertRaises PdfValueError:
      discard report("a", bytes)
    doAssertRaises PdfValueError:
      discard wrapped([plain(bytes)], Wide)

block adviceOnlyWhereAFontWrites:
  # The advice names a font to try. A line end has no font that writes it, and FontFace
  # refuses right-to-left and joined letters, so their message ends at the character. A line
  # end in a footer is refused without advice; in a paragraph, heading or table cell it is
  # taken as a break, which is not refused. Greek and Chinese still get the advice.
  let face = liberationFace()
  var c: Content
  for (text, shown) in [("a\nb", "U+000A"), ("a\tb", "U+0009")]:
    refusedAs(PdfEncodingError, "Helvetica cannot encode " & shown):
      c.text(0, 0, Plain, Size, text)
    refusedAs(PdfEncodingError, "Helvetica cannot encode " & shown):
      discard measure(text)
    refusedAs(PdfEncodingError, "report footer: Helvetica cannot encode " & shown):
      discard report("a", text)
  refusedAs(PdfEncodingError, "font \"LiberationSans\" cannot encode U+000A"):
    c.text(0, 0, face, Size, "a\nb")
  refusedAs(PdfEncodingError, "font \"LiberationSans\" cannot encode U+0009"):
    discard face.textWidth(Size, "a\tb")
  for (text, shown) in [
    ("\u0627", "U+0627"), ("\u05D0", "U+05D0"), ("\u0915", "U+0915")
  ]:
    refusedAs(PdfEncodingError, "Helvetica cannot encode " & shown):
      c.text(0, 0, Plain, Size, text)
    refusedAs(PdfEncodingError, "Helvetica cannot encode " & shown):
      discard wrappedTexts(text, Wide)
    refusedAs(PdfEncodingError, "report footer: Helvetica cannot encode " & shown):
      discard report("a", text)
    refusedAs(
      PdfEncodingError, "report block 1 (page 1): Helvetica-Bold cannot encode " & shown
    ):
      discard report(text, "")
  refusedAs(PdfUnsupportedError, "unsupported text from right to left: U+0627"):
    c.text(0, 0, face, Size, "\u0627")
  refusedAs(PdfUnsupportedError, "unsupported text from right to left: U+05D0"):
    c.text(0, 0, face, Size, "\u05D0")
  refusedAs(
    PdfUnsupportedError, "unsupported text whose letters join or change places: U+0915"
  ):
    c.text(0, 0, face, Size, "\u0915")
  for (text, shown) in [("\u03A9", "U+03A9"), ("\u4E2D", "U+4E2D")]:
    refusedAs(PdfEncodingError, "Helvetica cannot encode " & shown & EncodingAdvice):
      c.text(0, 0, Plain, Size, text)
  doAssert c.bytes == "", "a refused text drew something"

proc popplerText(): string =
  ## Poppler's pdftotext, or "" without it. Xpdf's lays text out in another way.
  result = findExe("pdftotext")
  if result.len > 0 and
      "Poppler" notin execCmdEx(quoteShellCommand([result, "-v"])).output:
    result = ""

func marked(address: string): string =
  ## `breakable`, with its marks shown as `|`.
  breakable(address).replace("\u200B", "|")

const
  Address = "https://example.com/a/b?x=1&y=%20z#top"
  Parted = "https://|example|.com/|a/|b?|x=|1&|y=|%20z#|top"

block punctuationRuns:
  const Punycode = "https://xn--bcher-kva.example/"
  for (text, marks) in [
    ("a--b", "a|--b"),
    ("../../x", "../|../|x"),
    ("...", "..."),
    ("a.-b", "a|.-b"),
    ("x-.y", "x|-.y"),
    ("-at-start", "-at|-start"),
    (Punycode, "https://|xn|--bcher|-kva|.example/"),
  ]:
    doAssert marked(text) == marks, marked(text)
    let once = breakable(text)
    doAssert breakable(once) == once, text
  doAssert wrappedTexts(breakable(Punycode), 60)[0] == "https://xn"

block addressPairs:
  # Each row gives the signs behind the mark and all the signs allowed ahead.
  const
    Signs = "/\\?&=#;,:.-_~%@a1"
    Rows =
      [("/\\:", "?&=#;,:.-_~%@a1"), ("?&=#;,", Signs), (".-", ""), ("_~%@a1", ".-_~%@")]
  for (behind, allowed) in Rows:
    for left in behind:
      for right in Signs:
        let pair = $left & right
        let expected =
          if right in allowed:
            $left & "|" & right
          else:
            pair
        doAssert marked(pair) == expected, pair
  const Prefix = "https://example.org/a"
  let width = measure(Prefix & "--")
  doAssert wrappedTexts(breakable(Prefix & "--_b"), width) == @[Prefix, "--_b"]
  doAssert wrappedTexts(breakable(Prefix & "--\u200B_b"), width) ==
    @[Prefix & "--", "_b"]
  # The joined piece is 100.859 points. An explicit break lets it fit.
  doAssertRaises PdfValueError:
    discard wrappedTexts(breakable("meeting--_recommendations"), 100)
  doAssert wrappedTexts(breakable("meeting--\u200B_recommendations"), 100) ==
    @["meeting--", "_recommendations"]

block everyMark:
  doAssert marked(Address) == Parted, marked(Address)
  # Behind each sign, and behind a run of slashes of either kind.
  for sign in ["/", "\\", "//", "\\\\", "/\\", "?", "&", "=", "#", ":", ";", ","]:
    doAssert marked("a" & sign & "b") == "a" & sign & "|b", sign
  # In front of each sign.
  for sign in [".", "-", "_", "~", "%", "@"]:
    doAssert marked("a" & sign & "b") == "a|" & sign & "b", sign
  doAssert marked("a://b") == "a://|b"
  doAssert marked("a:\\b") == "a:\\|b"
  doAssert marked("C:\\Users\\Ada\\file.txt") == "C:\\|Users\\|Ada\\|file|.txt"
  doAssert marked("/usr/share/x") == "/|usr/|share/|x"
  doAssert marked("ada@example.com") == "ada|@example|.com"
  doAssert marked("a%2Fb%%41") == "a|%2Fb|%|%41"
  doAssert marked("a/.-b?/c") == "a/|.-b?|/|c"

block oddInput:
  doAssert breakable("") == ""
  for sign in [
    "/", "\\", "?", "&", "=", "#", ":", ";", ",", ".", "-", "_", "~", "%", "@"
  ]:
    doAssert marked(sign) == sign, sign
  # Never at the start or the end.
  doAssert marked(".a/") == ".a/"
  doAssert marked("?&=#;,:.-_~%@") == "?|&|=|#|;|,|:|.-_|~|%|@"
  doAssert marked("a b. c/ d") == "a b|. c/| d"
  # A mark that the text has stays, and gets no second one beside it.
  for text in ["a/\u200Bb", "a\u200B.b", "a.\u200B.b"]:
    doAssert breakable(text).count("\u200B") == (if text == "a.\u200B.b": 2 else: 1),
      text
  doAssert marked("\u200B") == "|"
  # No letter is parted, and bytes that are no UTF-8 stay, to be refused as they were.
  doAssert marked("Zoë/Ærø.Ω") == "Zoë/|Ærø|.Ω"
  doAssert marked("\xC3/\xA4.\xFF") == "\xC3/|\xA4|.\xFF"
  doAssertRaises PdfValueError:
    discard report(breakable("\xC3/\xA4"), "")

block longInput:
  # Time in step with the length: a scan back over the run would not end in the test's time.
  let slashes = repeat('/', 1_000_000)
  doAssert breakable(slashes) == slashes
  let dotsAndHyphens = ".-".repeat(500_000)
  doAssert breakable(dotsAndHyphens) == dotsAndHyphens
  doAssert breakable(repeat("a.", 500_000)).len == 1_000_000 + 500_000 * 3

block reportLines:
  # A column of 100 points: the address wraps and every line fits, in both kinds of font.
  let lines = wrapped([plain(breakable(Address))], 100)
  doAssert lines.len > 1
  for line in lines:
    doAssert line.width <= 100.001, $line.width
  doAssert lines.mapIt(it.pieces.mapIt(it.run.text).join).join == Address
  doAssertRaises PdfValueError:
    discard wrapped([plain(Address)], 100)
  doAssertRaises PdfValueError:
    discard wrapped([plain(breakable(repeat('a', 40) & "/b"))], 100)

  # A font file needs no glyph for the mark, which is never printed.
  let bare = triangleFont((0x20 .. 0x7E).toSeq.mapIt((it, 1)))
  let filed = wrapped([textRun(breakable(Address), bare, Size)], 100)
  doAssert filed.len > 1
  doAssert filed.mapIt(it.pieces.mapIt(it.run.text).join).join == Address

  for theme in [ReportTheme(), reportTheme(toTextFont(bare))]:
    # The footer does not wrap: the marks are left out of it.
    for numbers in ["", " $page of $pages"]:
      doAssert report("a", breakable(Address) & numbers, theme) ==
        report("a", Address & numbers, theme)

    # A heading, a paragraph, bold, a run of its own and a cell.
    let parted = breakable(Address)
    var r = initReport(PageA4, theme = theme, footer = "")
    r.heading(parted)
    let run = TextRun(text: parted, font: theme.bodyFont, size: Size)
    r.paragraph(parted, " ", bold(parted), " ", run)
    r.beginTable([column("Address", 100)])
    r.row(parted)
    r.row(bold(parted))
    r.endTable()
    r.finish()
    let tool = popplerText()
    if tool.len == 0:
      echo "Skipping Poppler's pdftotext (absent)"
    else:
      let folder = createTempDir("breakable", "")
      defer:
        removeDir(folder)
      let file = folder / "report.pdf"
      writeFile(file, r.take())
      let (output, code) = execCmdEx(quoteShellCommand([tool, file, "-"]))
      doAssert code == 0, output
      let flat = output.multiReplace(("\n", ""), ("\f", ""), (" ", ""))
      doAssert flat.count(Address) == 6, output
      doAssert "\u200B" notin output

block copiedText:
  let tool = popplerText()
  if tool.len == 0:
    echo "Skipping Poppler's pdftotext (absent)"
  else:
    var every = ""
    var letters = ""
    for (letter, pair) in Pairs:
      every.add pair
      letters.add letter
    let folder = createTempDir("substitutes", "")
    defer:
      removeDir(folder)
    let file = folder / "report.pdf"
    var r = initReport(PageA4, footer = "")
    r.paragraph("\uFEFFno\u2060break A4\u2011size")
    r.paragraph(every)
    r.paragraph("10\u202F000 km «\u202Foui\u202F»")
    r.paragraph("12\u20073")
    r.paragraph("10\u00A0000 km «\u00A0oui\u00A0»")
    r.finish()
    writeFile(file, r.take())
    let (output, code) = execCmdEx(quoteShellCommand([tool, file, "-"]))
    doAssert code == 0, output
    let lines = output.replace("\f", "").splitLines.filterIt(it.len > 0)
    doAssert lines ==
      @[
        "nobreak A4-size", letters, "10 000 km « oui »", "12 3", "10 000 km « oui »"
      ], output
