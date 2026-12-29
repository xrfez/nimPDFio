## Wraps text into lines and holds them against a second way to find them, which tries every
## place where a line may end and measures each from the start. Then the lines are drawn, and
## the text is read back from the operators.
##
## The first byte is the width. A byte below 6 starts a run of another font, size or colour.
## 255 takes the byte behind it as it is, 254 stands for a letter that no font here has, 253
## for an acute accent written as a character of its own (U+0301), 252 for a word joiner, 251
## for U+FEFF and 250 for a no-break hyphen, which only the font file has. Any other byte
## stands for a character of the `Alphabet`.
##
## Build and run it with `nim fuzz fwritelayout`.
##
## Fuzz settings: max_len=512

import std/[assertions, math, strutils, unicode]
import nimPDFio
import nimPDFio/stdfonts
import nimPDFio/write/[fontface, textlayout]
import ./ffontsfnt

const
  Hair = 0.001 # As `wrapped` allows.
  Soft = Rune(0x00AD)
  Space = Rune(0x20)
  ZeroWidth = Rune(0x200B)
  Alphabet = [
    "a", "b", "c", " ", "1", "b", "-", "/", " ", "\u2013", "\u00AD", "\u200B", "\u00A0",
    "\t", "\r", "\n", "\u2028", "\u2029", "ab", "\u2014",
  ]
  Pairs* = [
    # Each character of WinAnsiEncoding that the Unicode Character Database (14.0) splits
    # into two, with the two.
    ("À", "A\u0300"),
    ("Á", "A\u0301"),
    ("Â", "A\u0302"),
    ("Ã", "A\u0303"),
    ("Ä", "A\u0308"),
    ("Å", "A\u030A"),
    ("Ç", "C\u0327"),
    ("È", "E\u0300"),
    ("É", "E\u0301"),
    ("Ê", "E\u0302"),
    ("Ë", "E\u0308"),
    ("Ì", "I\u0300"),
    ("Í", "I\u0301"),
    ("Î", "I\u0302"),
    ("Ï", "I\u0308"),
    ("Ñ", "N\u0303"),
    ("Ò", "O\u0300"),
    ("Ó", "O\u0301"),
    ("Ô", "O\u0302"),
    ("Õ", "O\u0303"),
    ("Ö", "O\u0308"),
    ("Ù", "U\u0300"),
    ("Ú", "U\u0301"),
    ("Û", "U\u0302"),
    ("Ü", "U\u0308"),
    ("Ý", "Y\u0301"),
    ("à", "a\u0300"),
    ("á", "a\u0301"),
    ("â", "a\u0302"),
    ("ã", "a\u0303"),
    ("ä", "a\u0308"),
    ("å", "a\u030A"),
    ("ç", "c\u0327"),
    ("è", "e\u0300"),
    ("é", "e\u0301"),
    ("ê", "e\u0302"),
    ("ë", "e\u0308"),
    ("ì", "i\u0300"),
    ("í", "i\u0301"),
    ("î", "i\u0302"),
    ("ï", "i\u0308"),
    ("ñ", "n\u0303"),
    ("ò", "o\u0300"),
    ("ó", "o\u0301"),
    ("ô", "o\u0302"),
    ("õ", "o\u0303"),
    ("ö", "o\u0308"),
    ("ù", "u\u0300"),
    ("ú", "u\u0301"),
    ("û", "u\u0302"),
    ("ü", "u\u0308"),
    ("ý", "y\u0301"),
    ("ÿ", "y\u0308"),
    ("Š", "S\u030C"),
    ("š", "s\u030C"),
    ("Ÿ", "Y\u0308"),
    ("Ž", "Z\u030C"),
    ("ž", "z\u030C"),
  ]

type
  Letter* = object ## A character and the run it stands in.
    r*: Rune
      ## An accent of its own that a standard font prints with the letter before it is one
      ## character with that letter.
    run*: int
    shown*: string ## What the font prints for it.

  Shown* = object ## What one `text` call of a page shows.
    x*, y*: float64
    text*: string

func isInk(letter: Letter): bool =
  letter.r notin [Space, Soft, ZeroWidth] and letter.shown.len > 0

func isHyphen(r: Rune): bool =
  r.toUTF8 in ["-", "\u2010", "\u2013", "\u2014"]

func isAccent(r: Rune): bool =
  ## A mark that is written behind its letter: an accent, or a voicing mark of Japanese.
  r.isCombining or r.toUTF8 in ["\u3099", "\u309A"]

proc layoutFace*(): FontFace {.raises: [PdfError].} =
  ## A font with the characters a, b, c, 1, blank, no-break space, hyphen, slash, two dashes,
  ## the acute accent that is written behind its letter (U+0301), and the no-break hyphen, the
  ## word joiner and U+FEFF.
  newFontFace(
    fontFile(
      triangleTables(
        [
          (0x20, 4),
          (0x2D, 2),
          (0x2F, 3),
          (0x31, 9),
          (0x61, 5),
          (0x62, 1),
          (0x63, 7),
          (0xA0, 4),
          (0x301, 10),
          (0x2011, 11),
          (0x2013, 6),
          (0x2014, 8),
          (0x2060, 12),
          (0xFEFF, 13),
        ]
      )
    )
  )

func widthIn*(run: TextRun, text: string): float64 =
  ## What `text` measures in the font and size of the run.
  if run.font.fromFile:
    run.font.face.textWidth(run.size, text)
  else:
    run.font.standard.textWidth(run.size, text)

func widthOf(runs: openArray[TextRun], letters: openArray[Letter]): float64 =
  result = 0
  for letter in letters:
    result += runs[letter.run].widthIn(letter.shown)

func oneLetter(letter, accent: Rune): string =
  ## The character that a standard font prints for the two, "" when it has none.
  result = ""
  for (one, pair) in Pairs:
    if pair == letter.toUTF8 & accent.toUTF8:
      result = one

func shownFor(run: TextRun, r: Rune): string =
  ## What the font of the run prints for the character. A font file prints what it holds.
  result = r.toUTF8
  if not run.font.fromFile:
    if result == "\u2011":
      result = "-"
    elif result in ["\u2007", "\u202F"]:
      result = "\u00A0"
    elif result in ["\u2060", "\uFEFF"]:
      result = ""

func paragraphs(runs: openArray[TextRun]): seq[seq[Letter]] =
  ## The letters between line ends, tabs written as blanks.
  result = @[newSeq[Letter]()]
  var before = Rune(0)
  for number, run in runs:
    for r in run.text.runes:
      case int(r)
      of 0x0D, 0x2028, 0x2029:
        result.add newSeq[Letter]()
      of 0x0A:
        if before != Rune(0x0D):
          result.add newSeq[Letter]()
      of 0x09:
        for _ in 1 .. 4:
          result[^1].add Letter(r: Space, run: number, shown: " ")
      elif r.isAccent and not run.font.fromFile and oneLetter(before, r).len > 0 and
          runs[result[^1][^1].run].font == run.font:
        let letter = oneLetter(before, r)
        result[^1][^1].r = letter.runeAt(0)
        result[^1][^1].shown = letter
      else:
        result[^1].add Letter(r: r, run: number, shown: run.shownFor(r))
      before = r

func shownBefore(p: seq[Letter], stop: int): int =
  ## The place of the last letter before `stop` that shows something, -1 for none.
  result = stop - 1
  while result >= 0 and p[result].shown.len == 0:
    dec result

func endsAfterHyphen(p: seq[Letter], stop: int): bool =
  ## Whether a line may end at `stop` because a hyphen or dash stands before it: one between
  ## two letters, or one that a soft hyphen follows. The letter before it may carry accents.
  ## A no-break hyphen counts before a soft hyphen when it is shown as a hyphen.
  result = false
  if p[stop].r == Soft:
    let hyphen = p.shownBefore(stop)
    result = hyphen >= 0 and p[hyphen].shown.runeAt(0).isHyphen
  elif p[stop - 1].r.isHyphen:
    var letter = stop - 2
    while letter >= 0 and p[letter].r.isAccent:
      dec letter
    result = letter >= 0 and p[letter].r.isAlpha and p[stop].r.isAlpha

func endsAtSoft(p: seq[Letter], first, stop: int): bool =
  ## Whether a line may end at `stop` because of a soft hyphen, which needs a word before it.
  result = false
  if p[stop - 1].r == Soft:
    let word = p.shownBefore(stop - 1)
    result = word >= first and p[word].isInk and not p.endsAfterHyphen(stop - 1)

func mayEnd(p: seq[Letter], first, stop: int): bool =
  p[stop - 1].r in [Space, ZeroWidth] or p.endsAtSoft(first, stop) or
    p.endsAfterHyphen(stop)

func lineLetters(p: seq[Letter], first, stop: int): seq[Letter] =
  ## What a line from `first` to `stop` shows.
  var last = stop - 1
  while last >= first and not p[last].isInk:
    dec last
  result = @[]
  for letter in p.toOpenArray(first, last):
    if letter.r notin [Soft, ZeroWidth]:
      result.add letter
  if stop < p.len and p.endsAtSoft(first, stop):
    result.add Letter(r: Rune('-'), run: p[stop - 1].run, shown: "-")

func expectedLines*(runs: openArray[TextRun], width: float64): seq[seq[Letter]] =
  ## The lines that `wrapped` must give. Raises `PdfValueError` for a word too wide.
  result = @[]
  for p in runs.paragraphs:
    var first = 0
    while first <= p.len:
      var stop = p.len
      var shown = p.lineLetters(first, stop)
      while stop > first and runs.widthOf(shown) > width + Hair:
        dec stop
        while stop > first and not p.mayEnd(first, stop):
          dec stop
        if stop > first:
          shown = p.lineLetters(first, stop)
      if stop == p.len:
        result.add shown
        first = p.len + 1
      elif stop == first:
        raise newException(PdfValueError, "too wide")
      else:
        if shown.len > 0:
          result.add shown
        first = stop
        while not p[first].isInk:
          inc first

func shownOn*(operators: string, faces: openArray[FontFace] = []): seq[Shown] =
  ## Reads the text of a page back from its operators and the font files it uses.
  result = @[]
  for line in operators.splitLines:
    if line.startsWith("BT "):
      let fields = line.split(' ', maxsplit = 6)
      doAssert fields[3] == "Tf", line
      let codes = line.substr(line.find(" Td ") + 4)
      var shown = Shown(x: parseFloat(fields[4]), y: parseFloat(fields[5]))
      if codes[0] == '(':
        var i = 1
        while codes[i] != ')':
          if codes[i] == '\\':
            inc i
          case codes[i]
          of '\x96':
            shown.text.add "\u2013"
          of '\x97':
            shown.text.add "\u2014"
          of '\x80':
            shown.text.add "\u20AC"
          of '\x82':
            shown.text.add "\u201A"
          of '\x83':
            shown.text.add "\u0192"
          of '\x84':
            shown.text.add "\u201E"
          of '\x85':
            shown.text.add "\u2026"
          of '\x86':
            shown.text.add "\u2020"
          of '\x87':
            shown.text.add "\u2021"
          of '\x88':
            shown.text.add "\u02C6"
          of '\x89':
            shown.text.add "\u2030"
          of '\x8A':
            shown.text.add "\u0160"
          of '\x8B':
            shown.text.add "\u2039"
          of '\x8C':
            shown.text.add "\u0152"
          of '\x8E':
            shown.text.add "\u017D"
          of '\x91':
            shown.text.add "\u2018"
          of '\x92':
            shown.text.add "\u2019"
          of '\x93':
            shown.text.add "\u201C"
          of '\x94':
            shown.text.add "\u201D"
          of '\x95':
            shown.text.add "\u2022"
          of '\x98':
            shown.text.add "\u02DC"
          of '\x99':
            shown.text.add "\u2122"
          of '\x9A':
            shown.text.add "\u0161"
          of '\x9B':
            shown.text.add "\u203A"
          of '\x9C':
            shown.text.add "\u0153"
          of '\x9E':
            shown.text.add "\u017E"
          of '\x9F':
            shown.text.add "\u0178"
          else:
            shown.text.add Rune(codes[i]).toUTF8
          inc i
      else:
        # A blank and a no-break space share a glyph. A further one is F1T1.
        var name = fields[1]
        for part in line.split("> Tj"):
          let at = part.find('<')
          if at >= 0:
            if '/' in part:
              name = part.substr(part.find('/') + 1).split(' ')[0]
            let rank =
              if 'T' in name:
                parseInt(name.split('T')[1])
              else:
                0
            let face = faces[parseInt(name.split('T')[0].substr(1)) - 1]
            for i in countup(at + 1, part.high, 4):
              let glyph = parseHexInt(part[i .. i + 3])
              shown.text.add face.characterOf(glyph, rank).toUTF8
      result.add shown

func near*(a, b: float64): bool =
  abs(a - b) <= 1e-6 * max(1, abs(a))

proc checkDrawn*(lines: seq[textlayout.TextLine], width: float64) =
  ## Draws the lines and holds the page against them.
  var c: Content
  let below = c.draw(lines, 30, 700, width, taCentre)
  let shown = shownOn(c.bytes, c.faces)
  var at = 0
  var top = 700.0
  for line in lines:
    for piece in line.pieces:
      doAssert shown[at].text == piece.run.text, shown[at].text & "|" & piece.run.text
      doAssert near(shown[at].x, 30 + (width - line.width) / 2 + piece.x)
      doAssert near(shown[at].y, top - line.above)
      inc at
    top -= line.above + line.below
  doAssert at == shown.len and near(top, below)

proc checkLayout*(runs: seq[TextRun], width: float64): int =
  ## Raises what `wrapped` raises for text that cannot be written, and an `AssertionDefect`
  ## for a line that is not right. Returns the number of lines, 0 for a word too wide.
  var expected: seq[seq[Letter]] = @[]
  var isTooWide = false
  let lines =
    try:
      wrapped(runs, width)
    except PdfValueError as error:
      if error.msg.startsWith("word "):
        isTooWide = true
      else:
        raise
      @[]
  try:
    expected = expectedLines(runs, width)
  except PdfEncodingError as error:
    # Also a `PdfValueError`, but it says nothing about the width.
    doAssert false, "a character was taken that this check cannot show: " & error.msg
  except PdfValueError:
    doAssert isTooWide, "a word that is too wide was taken"
    return 0
  doAssert not isTooWide, "a text was refused that has room: " & $runs
  doAssert lines.len == expected.len,
    $lines.len & " lines, not " & $expected.len & ": " & $runs
  for i, line in lines:
    var text, wanted = ""
    var sum = 0.0
    for number, piece in line.pieces:
      doAssert near(piece.x, sum)
      doAssert near(piece.width, piece.run.widthIn(piece.run.text))
      text.add piece.run.text
      sum += piece.run.widthIn(piece.run.text)
      if number > 0:
        let before = line.pieces[number - 1].run
        doAssert before.font != piece.run.font or before.size != piece.run.size or
          before.color != piece.run.color, "two pieces of one kind"
    for letter in expected[i]:
      wanted.add letter.shown
    doAssert text == wanted,
      "line " & $i & ": " & escape(text) & ", not " & escape(wanted)
    doAssert near(line.width, sum) and line.width <= width + 2 * Hair
  checkDrawn(lines, width)
  result = lines.len

proc runsOf*(data: openArray[byte], face: FontFace): seq[TextRun] =
  ## The runs that the bytes describe.
  result = @[textRun("", sfHelvetica, 11)]
  var i = 0
  while i < data.len:
    case data[i]
    of 0:
      result.add textRun("", sfHelvetica, 11)
    of 1:
      result.add textRun("", sfHelveticaBold, 11)
    of 2:
      result.add textRun("", sfCourier, 7.3)
    of 3:
      result.add textRun("", sfTimesRoman, 11, rgb(0.5, 0, 1))
    of 4:
      result.add textRun("", face, 11)
    of 5:
      result.add textRun("", face, 20, grey(0.5))
    of 250:
      result[^1].text.add "\u2011"
    of 251:
      result[^1].text.add "\uFEFF"
    of 252:
      result[^1].text.add "\u2060"
    of 253:
      result[^1].text.add "\u0301"
    of 254:
      result[^1].text.add "\u05D0"
    of 255:
      inc i
      if i < data.len:
        result[^1].text.add char(data[i])
    else:
      result[^1].text.add Alphabet[int(data[i]) mod Alphabet.len]
    inc i

proc checkBytes*(
    data: openArray[byte], face: FontFace
): int {.raises: [], discardable.} =
  ## Any text must be wrapped as the second way does it, or be refused with a PDF error.
  ## Returns the number of lines, 0 for a text that was refused.
  result = 0
  if data.len > 0:
    try:
      let runs = runsOf(data.toOpenArray(1, data.high), face)
      # All text here measures whole thousandths of a point. The half keeps every sum away
      # from `width + Hair`, where the order of adding would decide what fits.
      result = checkLayout(runs, 1.0005 + float64(data[0]) * 0.8)
    except PdfError:
      discard
    except ValueError as error:
      doAssert false, "a page that cannot be read back: " & error.msg

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    # Alphabet: 20 a, 21 b, 22 c, 23 blank, 26 hyphen, 30 soft hyphen, 35 LF. 1 is bold,
    # 4 the font file, 253 an accent, 252 a word joiner, 250 a no-break hyphen.
    for i, seed in [
      @[80'u8, 20, 21, 23, 20, 21, 1, 22, 26, 20, 21, 23, 22, 22],
      @[40'u8, 4, 20, 21, 30, 21, 5, 20, 23, 23, 21, 31, 22],
      @[60'u8, 20, 34, 35, 21, 35, 3, 27, 21, 27, 20, 33, 21],
      @[200'u8, 20, 255, 0xC3, 255, 0xA9, 21, 254],
      @[120'u8, 4, 20, 253, 26, 21, 20, 23, 21, 253, 253, 26, 20, 5, 21, 26, 253, 20],
      @[60'u8, 20, 253, 26, 20, 23, 252, 21, 250, 20, 252, 30, 21, 23, 252, 30, 20],
      @[80'u8, 20, 0, 253, 21, 26, 251, 30, 21, 1, 252, 23, 252, 3, 20, 253, 250, 21],
      # An o and its accent, given as they are: 255 and the byte o, then 253.
      @[
        0x3C'u8, 0xE8, 0x6A, 0x23, 0xED, 0xFF, 0x6F, 0xFD, 0xE8, 0xE8, 0x03, 0x1B, 0x11,
        0x03, 0x2B, 0x1B, 0x05, 0x00,
      ],
    ]:
      writeFile(corpus / ("layout-" & $i), seed)
  else:
    var face: FontFace

    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      face = layoutFace()
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      if len > 0:
        checkBytes(data.toOpenArray(0, int(len) - 1), face)
      result = 0
