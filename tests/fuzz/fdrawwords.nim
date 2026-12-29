## Makes the text of a page whose letters the fuzzer places.
##
## Build and run it with `nim fuzz fdrawwords`.
## Fuzz settings: release, max_len=4096, timeout=5

import std/[algorithm, math, sequtils, strutils, unicode]
import nimPDFio/[geometry, limits, objects]
import nimPDFio/draw/[build, list, words]

const
  Texts = [
    "a", "b", " ", "", "fi", "\u05D0", "\u00A0", "\t", "c", "d e", "\u0644", "f", "g",
    "h", "i", "j",
  ] ## The text of each code.
  Widths = [
    0.5, 0.6, 0.25, 0.5, 0.55, 0.5, 0.0, 1.0, 1.0, 0.9, 0.1, -0.5, 0.0, 1e300, 0.22, 0.5
  ] ## In em.
  Matrices: array[16, array[4, float32]] = [
    [10'f32, 0, 0, 10],
    [10, 0, 0, 10],
    [12, 0, 0, 12],
    [7, 0, 0, 7],
    [30, 0, 0, 30],
    [0, 0, 0, 0],
    [0, 0, 0, 10],
    [5, 0, 0, 10],
    [10, 0, 3, 10],
    [10, 0, 0, -10],
    [-10, 0, 0, 10],
    [0, 10, -10, 0],
    [0, -10, 10, 0],
    [8.660254, 5, -5, 8.660254],
    [8.66, 5.01, -5.01, 8.66],
    [3e38, 3e38, -3e38, 3e38],
  ]
  RecordLen = 4

proc placedLetters*(data: string): DrawList =
  ## A list with one run for each letter that `data` places, four bytes each: the code
  ## and the matrix, how far the pen moves both ways in tenths of a point, and the mode,
  ## the font and the layer, or a pen that lies as far out as there is. A letter can also
  ## begin a mark with the text of its code behind it, or go on in the mark before.
  const Switched = VisId(1)
  var
    b = initDrawBuilder(Box(x1: 100, y1: 100))
    pen = Point(x: 20, y: 50)
    actual = -1'i32
  discard b.addRule(voLayer, layer = LayerId(0))
  discard b.addFont(DrawFont(name: "Across"))
  discard b.addFont(DrawFont(name: "Down", vertical: true))
  for i, text in Texts:
    let source =
      if text.len == 0:
        tsNone
      elif i mod 2 == 0:
        tsGuessed
      else:
        tsToUnicode
    discard b.addGlyphInfo(
      GlyphInfo(
        facts: SimpleCode(text: CodeText(text: text, source: source), width: Widths[i]),
        vertical: VerticalMetrics(advance: -1, originX: 0.25, originY: 0.88),
      )
    )
  for at in countup(0, data.len - RecordLen, RecordLen):
    let
      (what, along, up, how) =
        (data[at].ord, data[at + 1].ord, data[at + 2].ord, data[at + 3].ord)
      m = Matrices[what shr 4]
    pen.x += float32(along - 100) / 10
    pen.y += float32(up - 128) / 10
    let
      isFar = how shr 5 == 7
      place =
        if isFar:
          Point(x: 3.4e38, y: -3.4e38)
        else:
          pen
    actual =
      case how shr 5
      of 4:
        b.addActual(Texts[what and 15])
      of 5:
        actual
      else:
        -1
    let run = b.addGlyphRun(
      [Glyph(x: place.x, y: place.y, info: int32(what and 15))],
      GlyphRun(
        font: int32(how shr 3 and 3) div 3,
        m: m,
        right: Point(x: m[0], y: m[1]),
        mode: uint8(how and 7),
        actual: actual,
      ),
    )
    b.addItem(
      DrawItem(kind: dkGlyphs, data: run, vis: if how shr 5 == 6: Switched else: Always)
    )
  result = b.finish()

func lettersOf(l: DrawList, shown: seq[bool]): string =
  ## The text of every letter that shows, in the order of the content, and that of a mark
  ## once in place of its letters.
  var actual = -1'i32
  for item in l.items:
    if shown[item.vis.int]:
      let run = l.runs[item.data]
      if run.actual >= 0:
        if run.actual != actual:
          result.add substr(l.actualText(run.actual))
      else:
        for glyph in l.glyphs[run.first ..< run.first + run.count]:
          let text = l.glyphInfo[glyph.info].facts.text.text
          if text.len == 0:
            result.add "\uFFFD"
          elif not text.isSpace:
            result.add text
      actual = run.actual

func sorted(text: string): seq[Rune] =
  ## The characters without blanks, which can also stand between words.
  for rune in text.runes:
    if not rune.isWhiteSpace:
      result.add rune
  result.sort(
    proc(a, b: Rune): int =
      cmp(a.int, b.int)
  )

func tiled(page: PageText): string =
  ## The text put together from the words and lines alone.
  var word = 0
  for i, line in page.lines:
    if i > 0:
      let before = page.lines[i - 1]
      result.add (
        if line.group != before.group: "\n\n"
        elif line.row == before.row: "\t"
        else: "\n"
      )
    doAssert line.first == word and line.count > 0
    for n in 0 ..< line.count:
      let part = page.words[word]
      doAssert part.line == i and part.len > 0
      if n > 0:
        result.add ' '
      doAssert part.first == result.len
      result.add page.text[part.first ..< part.first + part.len]
      inc word
  doAssert word == page.words.len

proc checkTiled(page: PageText) =
  ## Words and lines tile the text, and every number is one.
  doAssert page.tiled == page.text
  for word in page.words:
    doAssert word.size >= 0
    for corner in word.quad:
      doAssert corner.isFinite
  for line in page.lines:
    doAssert line.angle >= 0 and line.angle < 360
    for corner in line.quad:
      doAssert corner.isFinite
  for note in page.notes:
    doAssert note.count > 0

func isPartOf(some, all: seq[Rune]): bool =
  ## Whether each character of one sorted text is there in the other, as often.
  var n = 0
  for rune in all:
    if n < some.len and some[n] == rune:
      inc n
  result = n == some.len

func without(page: PageText, kind: TextNoteKind): bool =
  not page.notes.anyIt(it.kind == kind)

proc checkLimit(l: DrawList, shown: seq[bool], rules: TextRules, page, kept: PageText) =
  ## The limit that lets `page` pass, the text of `rules`. `kept` is the text of the same
  ## rules with every print kept. The letters of a print left out count too, as they are
  ## gathered before the prints are left out: `page` passes from the length of `kept`, and
  ## a limit below that gives `page` or the error, never another text.
  doAssert l.pageText(shown, rules, limits = PdfLimits(maxTextBytes: kept.text.len)) ==
    page
  for limit in [page.text.len, (page.text.len + kept.text.len) div 2, kept.text.len - 1]:
    try:
      doAssert l.pageText(shown, rules, limits = PdfLimits(maxTextBytes: limit)) == page,
        "a limit gives another text"
    except PdfLimitError as error:
      doAssert error.limit == "maxTextBytes"
  if rules.keepTwice and rules.keepUnseen and kept.text.len > 0:
    # With every print kept, the text passes at its own length and not below.
    try:
      discard
        l.pageText(shown, rules, limits = PdfLimits(maxTextBytes: kept.text.len - 1))
      doAssert false, "a text longer than its limit"
    except PdfLimitError as error:
      doAssert error.limit == "maxTextBytes"

proc checkPage*(l: DrawList, layerOn: bool) =
  ## Every letter that shows is in the text, whatever the order, when all are asked for.
  ## Without the second prints and what lies off the page, the text has no letter more.
  const Middle = Box(x0: 20, y0: 45, x1: 60, y1: 55)
  let
    shown = l.shown([layerOn])
    letters = l.lettersOf(shown).sorted
  for order in TextOrder:
    let
      rules = TextRules(order: order, keepTwice: true, keepUnseen: true)
      every = l.pageText(shown, rules, Middle)
      once = l.pageText(shown, TextRules(order: order))
      seen = l.pageText(shown, TextRules(order: order), Middle)
    for page in [every, once, seen]:
      page.checkTiled
    doAssert every.text.sorted == letters
    doAssert once.text.sorted.isPartOf(letters)
    doAssert seen.text.sorted.isPartOf(once.text.sorted)
    doAssert (once == every) == once.without(tnTwice)
    doAssert (seen == once) == seen.without(tnUnseen)
    # A letter that is seen may be raised by up to 0.6 em of 30 points.
    # Of a mark over several lines, one on another line may be the one that is seen.
    for word in seen.words:
      doAssert l.actuals.len > 0 or box(word.quad).touches(Middle.grown(20))
    l.checkLimit(shown, rules, every, every)
    l.checkLimit(shown, TextRules(order: order), once, every)

proc checkPlaced*(input: string) {.raises: [].} =
  ## Checks the page of `placedLetters`, with its layer on and off.
  try:
    let l = placedLetters(input)
    checkPage(l, true)
    checkPage(l, false)
  except CatchableError as error:
    doAssert false, error.msg

const PlacedSeeds* = [
  # `aab b`, a line below, one letter raised, then one that is turned, mirrored and far.
  "\x00\x64\x80\x00\x00\x96\x80\x00\x01\x96\x80\x00\x02\xA0\x80\x00\x01\x7D\x80\x00",
  "\x00\x64\x80\x00\x00\x00\x08\x00\x31\x96\xA8\x03\xD0\x96\x80\x00\x90\x96\x80\x00\x01\x64\x80\xE0",
  # `a`, then marks with `b` over two lines, with an empty text and with a blank.
  "\x00\x64\x80\x00\x01\xA0\x80\x80\x00\x96\x08\xA0\x03\x96\x80\x80\x02\x96\x80\x80\x00\x96\x80\x00",
  "\x05\x64\x80\x18\x0A\x64\x1C\x18\x03\x64\x1C\xC0\x05\x20\x80\x00\x0A\x20\x80\x00",
  # Letters of a print left out count against the limit: this text passes from 6 bytes, not 5.
  "\x05\x64\x05\x80" &
    "\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF" & "\x18",
]

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in PlacedSeeds:
      writeFile(corpus / ("words-" & $i), seed)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      let size = int(len)
      var input = newString(size)
      if size > 0:
        copyMem(addr input[0], data, size)
      checkPlaced(input)
      result = 0
