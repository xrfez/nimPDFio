## Which style a font without a program wishes for, and which of the fonts handed over it
## gets. Before there was `text/fontwish`, this file did not compile.
##
## Each of these was then removed alone from src/, and the block named here failed:
##
## standardNames: that a standard name or alias gives its style, whatever its descriptor says
## wordsOfNames: each rule that cuts a name into words, that words written together count,
##   that a word inside a longer one does not, and that the mark of a subset is passed over
## descriptors: each flag, the weight, and reading them for simple and composite fonts
## choice: that more of the wished styles win, then fewer others, then the first
## pictorial: that Symbol and ZapfDingbats get the font with their letters
## chosenForEach: that each missing font gets its own choice, which the list names
##
## Of the program that is asked for a font (before `ask`, this file did not compile):
##
## whatIsAsked: that the mark of a subset is taken off the name, and that the names of
##   `Std14Font` come with draw/interpret.nim (without them this file did not compile)
## askedOnce: that the answer is kept for the other codes of a font
## sameReader: a callback draws the same page with a face or with default fonts.
## answers: that none leads to the set, that a page without a set goes on without a font,
##   that this is kept too, and that the fonts given are told from those of the set
## thousandFonts: that equal answers are kept once
## whatItRaises: that `drawList` turns the `ValueError` of its builder into a `PdfError`,
##   and that `ask` can raise nothing else (without either this file did not compile)
## nestedAsks: lowering the depth limit to two refused the third callback.
## nestedError: removing the decrement left the depth full after several errors.
## recursiveAsk: removing the depth check exhausted the stack in debug and release.
## folder: case-sensitive names missed Verdana; removing standard lookup missed ArialMT.
##   Looking up the standard name first picked the wrong face for Arial-Bold.
##   Rescanning would find Late.ttf after the lookup was built.
##   Checking for pcFile missed a symbolic link.
##   Skipping Arial.TTF missed the same name with an upper-case extension.
import std/[assertions, options, os, sequtils, strformat, strutils, tables, tempfiles]
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[interpret, list]
import nimPDFio/text/[font, fontwish]
import ./fuzz/[fdocpages, fdrawpage, ffontsfnt]

const
  B = {fsBold}
  I = {fsItalic}
  S = {fsSerif}
  F = {fsFixed}
  Plain: set[FaceStyle] = {}

block standardNames:
  for (name, styles) in {
    "Helvetica": Plain,
    "Times-Roman": S,
    "Courier": F,
    "Courier-Bold": F + B,
    "Courier-Oblique": F + I,
    "Courier-BoldOblique": F + B + I,
    "Helvetica-Bold": B,
    "Helvetica-Oblique": I,
    "Helvetica-BoldOblique": B + I,
    "Times-Bold": S + B,
    "Times-Italic": S + I,
    "Times-BoldItalic": S + B + I,
    "Symbol": Plain,
    "ZapfDingbats": Plain,
    "Arial": Plain,
    "ArialMT": Plain,
    "Arial,Bold": B,
    "ABCDEF+Arial-BoldMT": B,
    "TimesNewRomanPS": S,
    "TimesNewRomanPS-ItalicMT": S + I,
    "CourierNew": F,
  }:
    doAssert wishedStyles(name, 0, 0) == styles, name
    # The descriptor has no say: every flag and a bold weight change nothing.
    doAssert wishedStyles(name, 1 or 2 or 64 or (1 shl 18), 900) == styles, name

block wordsOfNames:
  for (name, styles) in {
    "": Plain,
    "Verdana": Plain,
    "Calibri": Plain,
    "Arial Narrow": Plain,
    "Qwertz-BoldItalic": B + I,
    "Qwertz,Bold": B,
    "Qwertz Oblique": I,
    "QwertzBold": B,
    "QwertzBoldMT": B,
    "QwertzMTBold": B,
    "QwertzBOLD": B,
    "Qwertz-BOLDITALIC": B + I,
    "qwertz-bold": B,
    "qwertz-bolditalic": B + I,
    "Qwertz-SemiBold": B,
    "Qwertz-Bold2": B,
    "Boldini": Plain,
    "Kobold": Plain,
    "Qwertz-Boldface": Plain,
    "Italica": Plain,
    "ITALIC+Qwertz": Plain,
    "ABCDEF+Qwertz-Italic": I,
  }:
    doAssert wishedStyles(name, 0, 0) == styles, name

block flagsAndWeights:
  doAssert wishedStyles("Verdana", 32, 0) == Plain
  doAssert wishedStyles("Verdana", 1, 0) == F
  doAssert wishedStyles("Verdana", 2, 0) == S
  doAssert wishedStyles("Verdana", 64, 0) == I
  doAssert wishedStyles("Verdana", 1 shl 18, 0) == B
  # Symbolic and Script say nothing of the style.
  doAssert wishedStyles("Verdana", 4 or 8, 0) == Plain
  doAssert wishedStyles("Verdana", 0, 699) == Plain
  doAssert wishedStyles("Verdana", 0, 700) == B
  doAssert wishedStyles("Qwertz-Bold", 32, 400) == B
  doAssert wishedStyles("Qwertz-Italic", 2, 700) == S + B + I

func fontDict(composite: bool, name, descriptor: string): string =
  let base =
    if name.len > 0:
      "/BaseFont/" & name
    else:
      ""
  if composite:
    &"<</Subtype/Type0{base}/Encoding/Identity-H/DescendantFonts[<<" &
      &"/Subtype/CIDFontType2{descriptor}>>]>>"
  else:
    &"<</Subtype/TrueType{base}{descriptor}>>"

proc loaded(dict: string): PdfFont =
  var r = openPdf(fileOf(["<</Type/Catalog>>", dict, "64", "<<>>"]))
  r.loadFont(toPdf(PdfRef(num: 2)))

block descriptors:
  for composite in [false, true]:
    for (entries, flags, weight, styles) in [
      ("/Flags 2/FontWeight 700", 2, 700.0, S + B),
      ("/Flags 3 0 R", 64, 0.0, I),
      ("/Flags 64.0/FontWeight 700.0", 64, 700.0, I + B),
      ("/Flags 64.5/FontWeight 699.5", 0, 699.5, Plain),
      ("/Flags -1/FontWeight -700", 0, -700.0, Plain),
      ("/Flags 1099511627776", 0, 0.0, Plain),
      ("/Flags/x/FontWeight/Bold", 0, 0.0, Plain),
      ("/Flags 4 0 R/FontWeight(900)", 0, 0.0, Plain),
      ("/Flags 9 0 R", 0, 0.0, Plain),
      ("", 0, 0.0, Plain),
    ]:
      let font =
        loaded(fontDict(composite, "Verdana", "/FontDescriptor<<" & entries & ">>"))
      doAssert font.flags == flags and font.fontWeight == weight,
        entries & " " & $font.flags & " " & $font.fontWeight
      doAssert wishedStyles(font.name, font.flags, font.fontWeight) == styles, entries
    let bare = loaded(fontDict(composite, "Verdana", ""))
    doAssert bare.flags == 0 and bare.fontWeight == 0

proc face(
    name: string, letters: openArray[(int, int)], styles: set[FaceStyle] = {}
): StandIn =
  var record = ""
  for c in name:
    record.add '\0'
    record.add c
  initStandIn(
    fontFile(
      @[
        (tag: "name", bytes: nameTable([(3, 1, 0x409, 6, record)])),
        (tag: "cmap", bytes: charTable(letters)),
      ] & glyphFontTables(
        ["", simpleGlyph(@[(0, 0, true), (9, 0, true), (0, 9, true)])]
      )
    ),
    styles,
  )

proc given(fonts: StandIns, dicts: openArray[string], text = "(A) Tj"): seq[string] =
  ## Draws a page that shows `text` in each of the fonts, and tells which each one got.
  var names, content = ""
  for i, dict in dicts:
    names.add &"/F{i} {dict}"
    content.add &"/F{i} 9 Tf {text} "
  var r = openPdf(pageFile(["BT " & content & "ET"], "<</Font<<" & names & ">>>>", []))
  let list = r.drawList(r.page(r.readPages, 0), fonts = fonts).list
  list.fonts.mapIt(it.standIn)

func simple(name: string, descriptor = ""): string =
  fontDict(false, name, "/Encoding/WinAnsiEncoding" & descriptor)

# Glyph 0 stands for no letter, so each character leads to glyph 1.
func letters(codes: openArray[int]): seq[(int, int)] =
  for code in codes:
    result.add (code, 1)

proc styled(name: string, styles: set[FaceStyle] = {}): StandIn =
  face(name, letters([0x41, 0x42]), styles)

block choice:
  let fonts =
    standIns(styled("Sans"), styled("Bold", B), styled("Serif", S), styled("Mono", F))
  let got = fonts.given(
    [
      simple("Arial"),
      simple("Times-Roman"),
      simple("Courier"),
      simple("Arial-BoldMT"),
      simple("Verdana"),
      simple("Verdana", "/FontDescriptor<</Flags 2>>"),
    ]
  )
  doAssert got == @["Sans", "Serif", "Mono", "Bold", "Sans", "Serif"], $got
  # Two wished styles beat one, whatever stands first.
  let two = standIns(styled("Bold", B), styled("BoldSerif", B + S))
  doAssert two.given([simple("Times-Bold")]) == @["BoldSerif"]
  # Then fewer styles that nobody wished for.
  let others = standIns(styled("BoldItalic", B + I), styled("Bold", B))
  doAssert others.given([simple("Arial,Bold")]) == @["Bold"]
  doAssert others.given([simple("Arial")]) == @["Bold"]
  # Then the one handed over first.
  doAssert standIns(styled("Bold", B), styled("Serif", S)).given([simple("Times-Bold")]) ==
    @["Bold"]
  # No font of any wished style: the nearest, never none.
  doAssert standIns(styled("Serif", S)).given([simple("Courier-Bold")]) == @["Serif"]
  doAssert standIns().len == 0
  doAssert standIns().given([simple("Arial")]) == @[""]

block composite:
  let map =
    "1 begincodespacerange <0000> <FFFF> endcodespacerange\n" &
    "1 beginbfchar <0007> <0041> endbfchar"
  let dict =
    "<</Subtype/Type0/BaseFont/Two/Encoding/Identity-H/ToUnicode 8 0 R" &
    "/DescendantFonts[<</Subtype/CIDFontType2/FontDescriptor<</Flags 2>>>>]>>"
  var r = openPdf(
    pageFile(
      ["BT /F 9 Tf <0007> Tj ET"],
      "<</Font<</F " & dict & ">>>>",
      [&"<</Length {map.len}>>stream\n{map}\nendstream"],
    )
  )
  let fonts = standIns(styled("Sans"), styled("Serif", S))
  let list = r.drawList(r.page(r.readPages, 0), fonts = fonts).list
  doAssert list.fonts[0].standIn == "Serif", list.fonts[0].standIn

block pictorial:
  let fonts = standIns(
    styled("Sans"),
    face("Greek", letters([0x3B1, 0x3B2]), S),
    face("Signs", letters([0x2701]), F),
  )
  doAssert fonts.given(
    [simple("Symbol").replace("/Encoding/WinAnsiEncoding")], "(ab) Tj"
  ) == @["Greek"]
  doAssert fonts.given(
    [simple("ZapfDingbats").replace("/Encoding/WinAnsiEncoding")], "(!) Tj"
  ) == @["Signs"]
  # Any other font goes by its style alone, also when the one taken lacks the letter: none
  # is then named.
  let late = standIns(face("Greek", letters([0x3B1])), styled("Sans"))
  doAssert late.given([simple("Verdana")]) == @[""]

block chosenForEach:
  let fonts =
    standIns(styled("Sans"), styled("Bold", B), styled("Serif", S), styled("Mono", F))
  const Names = ["Arial", "Arial-BoldMT", "Times-Roman", "Courier"]
  var dicts: seq[string] = @[]
  for i in 0 ..< 1000:
    dicts.add simple(Names[i mod 4])
  let got = fonts.given(dicts, "(AB) Tj")
  doAssert got.len == 1000
  for i, name in got:
    doAssert name == ["Sans", "Bold", "Serif", "Mono"][i mod 4], $i & " " & name

# A program that is asked

type
  Questions = ref object
    wishes: seq[FontWish]

  NoFontError = object of PdfError

proc asking(
    questions: Questions, answers: seq[(string, StandIn)] = @[], faces = StandIns()
): StandIns =
  ## Writes down each question, and answers with the font that has the wished name.
  result = faces
  result.ask = proc(wish: FontWish): Option[StandIn] =
    result = none(StandIn)
    questions.wishes.add wish
    for (name, face) in answers:
      if name == wish.name:
        result = some(face)

func names(questions: Questions): seq[string] =
  questions.wishes.mapIt(it.name)

proc draw(r: var PdfReader, fonts: StandIns): PageDrawing =
  r.drawList(r.page(r.readPages, 0), fonts = fonts)

proc missingFontPage(): PdfReader =
  openPdf(
    pageFile(["BT /F 9 Tf (AB) Tj ET"], "<</Font<</F " & simple("Arial") & ">>>>")
  )

proc drawsWith(next: StandIns, face: StandIn): StandIns =
  result.ask = proc(wish: FontWish): Option[StandIn] =
    var r = missingFontPage()
    let drawing = r.draw(next)
    doAssert drawing.list.fonts[0].standIn == "Mine"
    result = some(face)

block nestedError:
  proc refusing(): StandIns =
    result.ask = proc(wish: FontWish): Option[StandIn] =
      raise newException(NoFontError, "nested ask refused")

  var r = missingFontPage()
  let face = styled("Mine")
  let fonts = drawsWith(refusing(), face)
  for page in 1 .. 20:
    var raised = ""
    try:
      discard r.draw(fonts)
    except PdfError as error:
      raised = error.msg
    doAssert raised == "nested ask refused", "page " & $page & ": " & raised
  doAssert r.draw(drawsWith(standIns(face), face)) == r.draw(standIns(face))

block nestedAsks:
  proc third(face: StandIn): StandIns =
    result.ask = proc(wish: FontWish): Option[StandIn] =
      some(face)

  var r = missingFontPage()
  let face = styled("Mine")
  let fonts = drawsWith(drawsWith(third(face), face), face)
  doAssert r.draw(fonts) == r.draw(standIns(face))

proc checkRecursiveAsk() =
  var
    r = missingFontPage()
    fonts = StandIns()
    questions = 0
  fonts.ask = proc(wish: FontWish): Option[StandIn] =
    inc questions
    discard r.draw(fonts)
    result = none(StandIn)
  defer:
    fonts.ask = nil

  var raised = ""
  try:
    discard r.draw(fonts)
  except PdfError as error:
    raised = error.msg
  doAssert raised == "Stand-in font ask nesting exceeds 8", raised
  doAssert questions == 8, $questions
  let recovered = r.draw(standIns(styled("Mine")))
  doAssert recovered.list.fonts[0].standIn == "Mine"

block recursiveAsk:
  checkRecursiveAsk()

block whatIsAsked:
  let questions = Questions()
  discard questions.asking.given(
    [
      simple("ABCDEF+Arial,Bold"),
      simple("Qwertz-Italic", "/FontDescriptor<</Flags 2>>"),
      simple("", "/FontDescriptor<</Flags 1/FontWeight 700>>"),
      fontDict(true, "Two", "/FontDescriptor<</Flags 64>>"),
      # One name, and another look.
      simple("Verdana", "/FontDescriptor<</Flags 2>>"),
      simple("Verdana", "/FontDescriptor<</Flags 64>>"),
    ]
  )
  doAssert questions.wishes ==
    @[
      FontWish(name: "Arial,Bold", standard: some(HelveticaBold), styles: B),
      FontWish(name: "Qwertz-Italic", styles: S + I),
      FontWish(name: "", styles: F + B),
      FontWish(name: "Two", styles: I),
      FontWish(name: "Verdana", styles: S),
      FontWish(name: "Verdana", styles: I),
    ], $questions.wishes

block askedOnce:
  # The page has the font under two names, and a form that is drawn twice has it as well.
  let form = "BT /H 9 Tf (AB) Tj ET"
  var r = openPdf(
    pageFile(
      ["BT /F 9 Tf (A) Tj (BA) Tj /G 9 Tf (AB) Tj ET /X Do /X Do"],
      "<</Font<</F 8 0 R/G 8 0 R/Unused 10 0 R>>/XObject<</X 9 0 R>>>>",
      [
        simple("Arial"),
        "<</Subtype/Form/BBox[0 0 100 100]/Resources<</Font<</H 8 0 R>>>>/Length " &
          &"{form.len}>>stream\n{form}\nendstream",
        simple("Courier"),
      ],
    )
  )
  # Whatever the answer is, it holds for the page.
  for (answers, name) in {@[("Arial", styled("Mine"))]: "Mine", @[]: ""}:
    let questions = Questions()
    let fonts = questions.asking(answers)
    doAssert r.draw(fonts).list.fonts.mapIt(it.standIn) == @[name]
    doAssert questions.names == @["Arial"], $questions.names
    discard r.draw(fonts)
    doAssert questions.names == @["Arial", "Arial"], "the next page asks again"

block answers:
  let
    faces = standIns(styled("Sans"), styled("Serif", S))
    dicts = [simple("Arial"), simple("Times-Roman"), simple("Courier")]
    mine = @[("Arial", styled("Mine", S + B)), ("Courier", styled("Other"))]
  # What it gives is taken, whatever its style. None leaves the font to the set, if any.
  doAssert Questions().asking(mine, faces).given(dicts) == @["Mine", "Serif", "Other"]
  doAssert Questions().asking(mine).given(dicts) == @["Mine", "", "Other"]
  doAssert Questions().asking(faces = faces).given(dicts) == @["Sans", "Serif", "Sans"]
  doAssert Questions().asking.given(dicts) == @["", "", ""]

block noneChangesNothing:
  var r = openPdf(
    pageFile(
      ["BT /F 9 Tf (AB) Tj /G 9 Tf (AC) Tj ET"],
      "<</Font<</F " & simple("Arial") & "/G " & simple("Times-Bold") & ">>>>",
    )
  )
  for faces in [StandIns(), standIns(styled("Sans"), styled("Serif", S))]:
    doAssert r.draw(Questions().asking(faces = faces)) == r.draw(faces)

block answerWithoutTheLetters:
  var r = openPdf(
    pageFile(["BT /F 9 Tf (ACD) Tj ET"], "<</Font<</F " & simple("Arial") & ">>>>")
  )
  let fonts = Questions().asking(@[("Arial", styled("Mine"))], standIns(styled("Sans")))
  let font = r.draw(fonts).list.fonts[0]
  doAssert font.standIn == "Mine" and font.unshaped == 2, $font

proc largestMemory(fonts: int): int =
  ## The memory in use, at most, while a page asks for so many fonts and gets one of 1 MB.
  type Peak = ref object
    questions, bytes: int

  let
    peak = Peak()
    large = initStandIn(
      fontFile(
        triangleTables([(0x41, 3)]) & @[(tag: "zzzz", bytes: repeat('z', 1_000_000))]
      )
    )
  var asked = StandIns()
  asked.ask = proc(wish: FontWish): Option[StandIn] =
    inc peak.questions
    peak.bytes = max(peak.bytes, getOccupiedMem())
    result = some(large)
  let before = getOccupiedMem()
  discard asked.given(newSeqWith(fonts, simple("Arial")))
  doAssert peak.questions == fonts, $peak.questions
  result = peak.bytes - before

block thousandFonts:
  # Each is asked for. The one answer is kept once, not a thousand times.
  let bytes = largestMemory(1000)
  doAssert bytes < 100_000_000, $bytes

proc drawsOrRaisesPdfError(
    r: var PdfReader, fonts: StandIns
): PageDrawing {.gcsafe, raises: [PdfError].} =
  r.draw(fonts)

block whatItRaises:
  proc refusing(name: string): StandIns =
    result = StandIns()
    result.ask = proc(wish: FontWish): Option[StandIn] =
      if wish.name == name:
        raise newException(NoFontError, "no " & name)
      result = some(styled("Mine"))

  var r = openPdf(
    pageFile(
      ["BT /F 9 Tf (AB) Tj /G 9 Tf (AB) Tj ET"],
      "<</Font<</F " & simple("Arial") & "/G " & simple("Courier") & ">>>>",
    )
  )
  let before = r.drawsOrRaisesPdfError(refusing("Times"))
  var raised = ""
  try:
    discard r.drawsOrRaisesPdfError(refusing("Courier"))
  except NoFontError as error:
    raised = error.msg
  doAssert raised == "no Courier"
  doAssert r.drawsOrRaisesPdfError(refusing("Times")) == before
  # An error of another kind has to be turned into one of these first.
  doAssert not compiles(
    StandIns(
      ask: proc(wish: FontWish): Option[StandIn] =
        some(initStandIn(readFile(wish.name)))
    )
  )

proc drawsWhileAsked(): tuple[outer, inner: PageDrawing, questions: int] =
  ## Draws a page, and once more each time it is asked for a font, with the same reader.
  type Seen = ref object
    r: PdfReader
    inner: PageDrawing
    questions: int

  let seen = Seen(
    r: openPdf(
      pageFile(
        ["BT /F 9 Tf (A) Tj /G 9 Tf (AB) Tj ET /X Do"],
        "<</Font<</F " & simple("Arial") & "/G 8 0 R>>/XObject<</X 9 0 R>>>>",
        [
          simple("Courier"),
          "<</Subtype/Form/BBox[0 0 100 100]/Length 20>>stream\n" &
            "BT /G 9 Tf (B) Tj ET\nendstream",
        ],
      ),
      PdfLimits(maxCachedBytes: 0),
    )
  )
  let faces = standIns(styled("Sans"))
  var fonts = faces
  fonts.ask = proc(wish: FontWish): Option[StandIn] =
    inc seen.questions
    let bare = seen.r.drawList(seen.r.page(seen.r.readPages, 0))
    doAssert bare.list.fonts.allIt(it.standIn.len == 0)
    seen.inner = seen.r.draw(faces)
    result = none(StandIn)
  result.outer = seen.r.draw(fonts)
  result.inner = seen.inner
  result.questions = seen.questions

block sameReader:
  let drawn = drawsWhileAsked()
  doAssert drawn.questions == 2
  doAssert drawn.outer.list.glyphs.len == 4 and drawn.outer.notes.len == 1
  doAssert drawn.outer == drawn.inner

# As in the guide.
proc asking(paths: Table[string, string]): StandIns =
  result.ask = proc(wish: FontWish): Option[StandIn] =
    var path = paths.getOrDefault(wish.name.toLowerAscii)
    if path.len == 0 and wish.standard.isSome:
      let font = wish.standard.get
      # A PDF that names Arial means Helvetica; its file is called arial.ttf.
      let name =
        if font in {Helvetica .. HelveticaBoldOblique}:
          "arial"
        else:
          ($font).toLowerAscii
      path = paths.getOrDefault(name)
    try:
      if path.len > 0:
        result = some(initStandIn(readFile(path), wish.styles))
    except IOError, PdfError:
      echo "no font for ", wish.name, ": ", getCurrentExceptionMsg()

proc fontsIn(folder: string): StandIns =
  var paths: Table[string, string]
  for _, path in walkDir(folder):
    if cmpIgnoreCase(path.splitFile.ext, ".ttf") == 0:
      paths[path.splitFile.name.toLowerAscii] = path
  result = asking(paths)

block folder:
  let dir = createTempDir("ttextwish-", "")
  defer:
    removeDir(dir)
  createDir(dir / "fonts")
  let file = fontFile(
    @[(tag: "cmap", bytes: charTable(letters([0x41])))] &
      glyphFontTables(["", simpleGlyph(@[(0, 0, true), (9, 0, true), (0, 9, true)])])
  )
  writeFile(dir / "fonts" / "verdana.ttf", file)
  writeFile(dir / "fonts" / "Arial.TTF", file)
  writeFile(dir / "fonts" / "courier.ttf", file)
  let bold = fontFile(
    @[(tag: "name", bytes: nameTable([(3, 1, 0x409, 6, "\0B\0o\0l\0d")]))] &
      @[(tag: "cmap", bytes: charTable(letters([0x41])))] &
      glyphFontTables(["", simpleGlyph(@[(0, 0, true), (9, 0, true), (0, 9, true)])])
  )
  writeFile(dir / "fonts" / "arial-bold.ttf", bold)
  writeFile(dir / "fonts" / "Broken.ttf", "no font")
  writeFile(dir / "Outside.ttf", file)
  when not defined(windows):
    createSymlink("verdana.ttf", dir / "fonts" / "Linked.ttf")
  let fonts = fontsIn(dir / "fonts")
  when not defined(windows):
    let linked = fonts.given([simple("Linked")])
    doAssert linked == @["unnamed font"], "linked font: " & $linked
  let named = fonts.given([simple("Verdana")])
  doAssert named == @["unnamed font"], "case-insensitive name: " & $named
  let upperCaseExtension = fonts.given([simple("Arial")])
  doAssert upperCaseExtension == @["unnamed font"],
    "upper-case extension: " & $upperCaseExtension
  let aliases = fonts.given(
    [simple("Arial"), simple("ArialMT"), simple("Arial,Bold"), simple("CourierNew")]
  )
  doAssert aliases == @["unnamed font", "unnamed font", "unnamed font", "unnamed font"],
    "standard font fallback: " & $aliases
  let exact = fonts.given([simple("Arial-Bold")])
  doAssert exact == @["Bold"], "exact name before standard font: " & $exact
  writeFile(dir / "fonts" / "Late.ttf", file)
  # A name out of the file never leads out of the folder. #2F is the slash.
  let missing = fonts.given([simple("Late"), simple("Broken"), simple("..#2FOutside")])
  doAssert missing == @["", "", ""], "missing from the index: " & $missing
