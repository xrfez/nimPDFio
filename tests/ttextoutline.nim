## Checks the shape of each code of a font, with small programs built here and some real
## fonts, if installed. Before `outline` of a font existed, this file did not compile.
##
## Guards, each removed alone, under the block that failed first without it:
## notAByte: code of a simple font is one byte (font.nim, `outline`).
## pastTheEnd: number within the program (fontprogram.nim, `outline`).
## noShapes: a program that cannot be read (compositefont.nim, `glyph`).
## mapToGlyphZero: CID covered by the map (compositefont.nim, `glyphNumber`).
## cidOutsideTheCharset: a CID that the charset lacks is not glyph 0 (fontprogram.nim,
##   `glyphOfCid`).
## heldBytes: of an OpenType file with CFF shapes only the CFF program is kept
##   (fontprogram.nim, `readSfnt`).
## Shown for another reason: codeWithoutAGlyph with none for glyph 0, emptyGlyph with none
## for an empty path, codeWithAGlyph with a font that does not keep its program,
## damagedGlyph with none for an incomplete outline, and groupsOfGlyphs and cutSubroutines
## while a composite font told no glyphs of a CFF program.

import std/[assertions, options, os, strutils, syncio]
from std/unicode import Rune
import nimPDFio/[geometry, objects, reader]
import nimPDFio/fonts/[charstring1, charstring2, cff, glyf, sfnt, type1]
import nimPDFio/text/font
from ./fuzz/fdocpages import fileOf
import ./fuzz/ffontsfnt
from ./fuzz/ffontcff import
  FontDictParts, OpFontMatrix, PrivateParts, cffFont, cidFont, namedFont, number, real
from ./fuzz/ffontcharstring import charstring
from ./fuzz/ffontcharstring1 import charstring1, programFont
from ./fuzz/ffonttype1 import smallFont, type1Font

const NoLimit = 0xFFFF

func triangle(size: int): string =
  simpleGlyph(@[(0, 0, true), (size, 0, true), (0, size, true)])

let
  box = simpleGlyph(@[(0, 0, true), (400, 0, true), (400, 700, true), (0, 700, true)])
  # The glyphs: the box, A, a space, and one that breaks off after its first contour.
  glyphs = [
    box,
    triangle(90),
    "",
    simpleGlyph(
      @[(0, 0, true), (90, 0, true), (0, 90, true)],
      @[(100, 100, true), (200, 100, true), (100, 200, true)],
    )[0 ..< 44],
  ]

func characters(first: int, glyphs: varargs[int]): string =
  ## A character table: the codes from `first` on have these glyphs.
  be16(6, 10 + 2 * glyphs.len, 0, first, glyphs.len) & be16(glyphs)

proc program(
    platform, encoding: int, table: string, more: seq[FontTable] = @[]
): string =
  let cmap = (tag: "cmap", bytes: cmapTable([(platform, encoding, table)]))
  # glyf stays the last table.
  fontFile(more & @[cmap] & glyphFontTables(glyphs))

let
  onlyA = program(3, 1, characters(0x41, 1)) # has A alone
  spaced = program(3, 1, characters(0x20, 2)) # the space alone

func streamOf(data: string, entries = ""): string =
  "<</Length " & $data.len & entries & ">>stream\n" & data & "\nendstream"

proc loaded(font: string, others: varargs[string]): PdfFont =
  ## Loads the font `font`. The objects `others` are 2 0 R, 3 0 R and so on.
  var r = openPdf(fileOf(@[font] & @others))
  result = r.loadFont(toPdf(PdfRef(num: 1)))

func simple(
    encoding = "/WinAnsiEncoding", flags = 32, file = "/FontFile2 2 0 R"
): string =
  "<</Subtype/TrueType/BaseFont/ABCDEF+Map/Encoding" & encoding &
    "/FontDescriptor<</Flags " & $flags & file & ">>>>"

func composite(entries = "", file = "/FontFile2 2 0 R"): string =
  "<</Subtype/Type0/BaseFont/ABCDEF+Map/Encoding/Identity-H/DescendantFonts[" &
    "<</Subtype/CIDFontType2" & entries & "/FontDescriptor<</Flags 4" & file & ">>>>]>>"

func letter(code: int): CmapCode =
  CmapCode(value: uint32(code), size: 1, valid: true)

func pair(cid: int): CmapCode =
  CmapCode(value: uint32(cid), size: 2, valid: true)

template shows(font: PdfFont, code: CmapCode, file: string, glyph: int) =
  ## The font must draw the glyph with this number, whose width no other glyph has.
  block:
    let shape = font.outline(code)
    doAssert shape == some(parseSfnt(file, NoLimit).outline(glyph)), $shape

template showsNothing(font: PdfFont, code: CmapCode, why: GlyphStatus) =
  doAssert font.outline(code).isNone
  doAssert font.glyph(code) == CodeGlyph(status: why), $font.glyph(code)

block codeWithAGlyph:
  let font = loaded(simple(), streamOf(onlyA))
  font.shows(letter(65), onlyA, 1)
  font.shows(letter(65), onlyA, 1) # each time anew
  doAssert font.outline(letter(65)).get.path.verbs.len == 4
  loaded(composite(), streamOf(onlyA)).shows(pair(1), onlyA, 1)
  let map = streamOf("\0\0\0\3\0\1")
  loaded(composite("/CIDToGIDMap 3 0 R"), streamOf(onlyA), map).shows(pair(2), onlyA, 1)

block noWidthsCounted:
  var tables = glyphFontTables(glyphs)
  for table in tables.mitems:
    if table.tag == "hhea":
      table.bytes[34 .. 35] = be16(0)
  let cmap = (tag: "cmap", bytes: cmapTable([(3, 1, characters(0x41, 1))]))
  let file = fontFile(@[cmap] & tables)
  loaded(simple(), streamOf(file)).shows(letter(65), file, 1)
  loaded(composite(), streamOf(file)).shows(pair(1), file, 1)

block openTypeFile:
  # A TrueType program can also stand in an OpenType file.
  let font =
    loaded(simple(file = "/FontFile3 2 0 R"), streamOf(onlyA, "/Subtype/OpenType"))
  font.shows(letter(65), onlyA, 1)

block codeWithoutAGlyph:
  let font = loaded(simple(), streamOf(onlyA))
  for code in [66, 32, 160]: # B, the space and the no-break space
    font.shows(letter(code), onlyA, 0)
    doAssert font.glyph(letter(code)).status == gsNoGlyph
  let named = loaded(simple("<</Differences[65/.notdef]>>"), streamOf(onlyA))
  named.shows(letter(65), onlyA, 0)
  let symbols = program(3, 0, characters(0xF041, 1))
  let symbolic = loaded(simple(" null", flags = 4), streamOf(symbols))
  symbolic.shows(letter(65), symbols, 1)
  symbolic.shows(letter(66), symbols, 0)

block codeWithoutAName:
  let font = loaded(simple("/MacRomanEncoding"), streamOf(onlyA))
  doAssert font.text(letter(7)).source == tsNone
  font.shows(letter(7), onlyA, 0)

block compositeGlyphZero:
  let font = loaded(composite(), streamOf(onlyA))
  font.shows(pair(0), onlyA, 0)
  let half = font.nextCode([1'u8], 0)
  doAssert half.size == 1 and not half.valid
  font.shows(half, onlyA, 0)

block mapToGlyphZero:
  # The map covers CIDs 0 and 1. The next is its own glyph number.
  let font =
    loaded(composite("/CIDToGIDMap 3 0 R"), streamOf(onlyA), streamOf("\0\1\0\0"))
  font.shows(pair(0), onlyA, 1)
  font.shows(pair(1), onlyA, 0)
  font.shows(pair(2), onlyA, 2)

block pastTheEnd:
  let font = loaded(composite(), streamOf(onlyA))
  font.shows(pair(3), onlyA, 3)
  for cid in [4, 5, 0xFFFF]:
    font.showsNothing(pair(cid), gsNoGlyph)
  let far =
    loaded(composite("/CIDToGIDMap 3 0 R"), streamOf(onlyA), streamOf("\0\0\0\4"))
  far.showsNothing(pair(1), gsNoGlyph)

block emptyGlyph:
  let font = loaded(simple(), streamOf(spaced))
  font.shows(letter(32), spaced, 2)
  let shape = loaded(composite(), streamOf(spaced)).outline(pair(2))
  doAssert shape.isSome and shape.get.path == Path() and not shape.get.incomplete
  doAssert shape.get.advance == 0.7'f32

block damagedGlyph:
  let file = program(3, 1, characters(0x41, 3))
  for (font, code) in {
    loaded(simple(), streamOf(file)): letter(65),
    loaded(composite(), streamOf(file)): pair(3),
  }:
    font.shows(code, file, 3)
    let shape = font.outline(code).get
    doAssert shape.incomplete and shape.path.verbs.len == 4, $shape

# Type 1 and CFF

type Programs = tuple[type1, cff: string]

const BoxGlyph = "20 0 rmoveto 100 hlineto 200 vlineto -100 hlineto"

func programs(
    notdef = "", matrix: array[4, string] = [".001", "0", "0", ".001"]
): Programs =
  ## Two programs with the glyphs .notdef and A, the latter 600 units wide.
  const A = "10 0 rmoveto 300 hlineto 500 vlineto"
  var parts = programFont(
    {
      ".notdef": charstring1("0 250 hsbw " & notdef & " endchar"),
      "A": charstring1("0 600 hsbw " & A & " endchar"),
    }
  )
  parts.matrix = "/FontMatrix[" & matrix.join(" ") & " 0 0]readonly def\n"
  var cff = namedFont()
  for item in matrix:
    cff.top.add real(item)
  cff.top.add number(0) & number(0) & OpFontMatrix
  # The operators used have the same names and meaning in both kinds. The first number says
  # how far the width is from 600.
  cff.charstrings =
    @[charstring("-350 " & notdef & " endchar"), charstring("0 " & A & " endchar")]
  cff.charset = "\0\0\x22"
  cff.encoding = "\0\1A"
  result = (type1Font(parts), cffFont(cff))

func rect(x0, y0, x1, y1: float32): Box =
  Box(x0: x0, y0: y0, x1: x1, y1: y1)

func outlines(programs: Programs, glyph: int): array[2, GlyphOutline] =
  ## The shapes as the programs themselves give them.
  [
    parseType1(programs.type1, NoLimit).outline(glyph),
    parseCff(programs.cff, NoLimit).outline(glyph),
  ]

proc fonts(
    programs: Programs, entries = "/Encoding/WinAnsiEncoding"
): array[2, PdfFont] =
  for i, program in [programs.type1, programs.cff]:
    result[i] = loaded(
      "<</Subtype/Type1/BaseFont/Map" & entries &
        "/FirstChar 65/LastChar 65/Widths[900]/FontDescriptor<</FontFile3 2 0 R>>>>",
      streamOf(program),
    )

block namedGlyph:
  let files = programs(BoxGlyph)
  for i, font in files.fonts:
    let shape = font.outline(letter(65))
    doAssert shape == some(files.outlines(1)[i]), $shape
    doAssert shape.get.path.points.box == rect(0.01, 0, 0.31, 0.5), $shape
    doAssert shape.get.advance == 0.6'f32 and font.width(letter(65)) == 0.9
    doAssert not shape.get.incomplete

block notdefOfNames:
  # Empty, a box, and missing.
  for notdef in ["", BoxGlyph]:
    let files = programs(notdef)
    for i, font in files.fonts:
      let shape = font.outline(letter(66))
      doAssert font.glyph(letter(66)) == CodeGlyph(status: gsNoGlyph)
      doAssert shape == some(files.outlines(0)[i]), $shape
      doAssert (shape.get.path == Path()) == (notdef.len == 0), $shape
  var parts = programFont({"A": charstring1("0 600 hsbw endchar")})
  let missing = fonts((type1Font(parts), cffFont(namedFont())))[0]
  doAssert missing.glyph(letter(65)).number == 1
  doAssert missing.outline(letter(66)) == some(GlyphOutline())
  doAssert missing.missing == {fpProgram} # The format requires the glyph.

block matrixSizesTheShape:
  # The program's matrix sizes and shears the shape. /Widths alone moves the pen.
  for (matrix, box) in {
    [".0005", "0", "0", ".0005"]: rect(0.005, 0, 0.155, 0.25),
    [".002", "0", "0", ".001"]: rect(0.02, 0, 0.62, 0.5),
    [".001", "0", ".0005", ".001"]: rect(0.01, 0, 0.56, 0.5),
  }:
    for font in programs(BoxGlyph, matrix).fonts:
      let got = font.outline(letter(65)).get.path.points.box
      for (a, b) in {got.x0: box.x0, got.y0: box.y0, got.x1: box.x1, got.y1: box.y1}:
        doAssert abs(a - b) < 1e-5, $matrix & ": " & $got
      doAssert font.width(letter(65)) == 0.9

# CFF in composite fonts

func cidProgram(top: string, matrices: openArray[string]): string =
  ## A program by CID whose glyphs 1 and 2, with the CIDs 10 and 11, are the box that the
  ## subroutine 0 of their group draws. The one of the second group is twice as high. Glyph 4,
  ## CID 500, calls none, and glyph 0 is higher than all.
  func box(height: int): string =
    "0 0 rmoveto 100 hlineto " & $height & " vlineto -100 hlineto "

  func matrix(size: string): string =
    if size.len > 0:
      result =
        real(size) & number(0) & number(0) & real(size) & number(0) & number(0) &
        OpFontMatrix

  const Call = "-107 callsubr endchar"
  var parts = cidFont()
  parts.top.add matrix(top)
  parts.charstrings = @[
    charstring(box(900) & "endchar"),
    charstring(Call),
    charstring(Call),
    charstring("endchar"),
    charstring(box(300) & "endchar"),
  ]
  parts.fontDictSelect = "\0\0\0\1\0\0"
  parts.fontDicts.setLen 0
  for i, size in matrices:
    let subr = charstring(box(200 * (i + 1)) & "return")
    parts.fontDicts.add FontDictParts(
      dict: matrix(size), private: PrivateParts(subrs: @[subr])
    )
  cffFont(parts)

const Cff = "/FontFile3 2 0 R"

func height(font: PdfFont, cid: int): float32 =
  font.outline(pair(cid)).get.path.points.box.y1

block groupsOfGlyphs:
  # The matrix of a group goes before that of the whole font. Poppler and MuPDF agree.
  for (top, matrices, heights) in [
    ("", ["", ""], [0.2, 0.4]),
    ("", [".001", ".0005"], [0.2, 0.2]),
    ("", ["", ".002"], [0.2, 0.8]),
    (".001", ["1", ".5"], [0.2, 0.2]),
    (".002", ["", ""], [0.4, 0.8]),
    (".002", ["", ".5"], [0.4, 0.4]),
    ("1", [".001", ".002"], [0.2, 0.8]),
    (".001", [".001", ".001"], [0.0002, 0.0004]),
  ]:
    let font = loaded(composite(file = Cff), streamOf(cidProgram(top, matrices)))
    for i, height in heights:
      doAssert abs(font.height(10 + i) - height) < 1e-5, top & $matrices & $i
    doAssert font.missing == {}

block cidOutsideTheCharset:
  let program = cidProgram("", ["", ""])
  let openType = fontFile(requiredTables() & (tag: "CFF ", bytes: program), "OTTO")
  for file in [program, openType]:
    let font = loaded(composite(file = Cff), streamOf(file))
    for cid in [1, 4, 13, 0xFFFF]:
      font.showsNothing(pair(cid), gsNoGlyph)
    # CID 0 itself is the sign for a missing letter, and CID 12 a space.
    doAssert abs(font.height(0) - 0.9) < 1e-5
    doAssert font.outline(pair(12)).get.path == Path()

block cutSubroutines:
  # The letters without a call are left, marked, as their groups are cut off too. MuPDF and
  # Poppler drop such a program.
  let whole = cidProgram("", ["", ""])
  let cut = whole[0 ..< whole.find(charstring("200 vlineto -100 hlineto return"))]
  let font = loaded(composite(file = Cff), streamOf(cut))
  doAssert font.missing == {fpProgram} and abs(font.height(500) - 0.3) < 1e-5
  for cid in [10, 11]:
    let shape = font.outline(pair(cid)).get
    doAssert font.glyph(pair(cid)).status == gsFound
    doAssert shape.incomplete and shape.path == Path()

const PadSize = 1_000_000

let
  bareCff = cffFont(namedFont())
  openType = fontFile(
    requiredTables() &
      @[(tag: "CFF ", bytes: bareCff), (tag: "pad ", bytes: newString(PadSize))]
  )

block noShapes:
  let others = [
    streamOf("bad"),
    streamOf(bareCff[0 .. 80]),
    streamOf(fontFile([(tag: "CFF2", bytes: "\2\0\5")], "OTTO"), "/Subtype/OpenType"),
    streamOf(""),
  ]
  for (file, why) in {
    "": gsNotEmbedded,
    "/FontFile2 2 0 R": gsDamaged,
    "/FontFile2 7": gsDamaged,
    "/FontFile3 3 0 R": gsDamaged, # CFF cut before its glyphs
    "/FontFile3 4 0 R": gsUnsupported, # CFF2 in an OpenType file
    "/FontFile3 5 0 R": gsDamaged,
  }:
    for code in [65, 66, 0]:
      loaded(simple(file = file), others).showsNothing(letter(code), why)
      loaded(composite(file = file), others).showsNothing(pair(code), why)
  let drawings = loaded("<</Subtype/Type3/CharProcs<<>>/Encoding<<>>>>")
  drawings.showsNothing(letter(65), gsUnsupported)
  loaded("<</Subtype/Type1/BaseFont/Helvetica>>").showsNothing(
    letter(65), gsNotEmbedded
  )

block notAByte:
  let font = loaded(simple(), streamOf(onlyA))
  for code in [CmapCode(), pair(65), letter(65 + 256)]:
    font.showsNothing(code, gsNoGlyph)

when declared(getOccupiedMem) and not defined(useMalloc):
  proc held(font: string, file: string): int =
    ## The bytes that a loaded font keeps from its reader's end on.
    discard loaded(font, file) # what is set up once
    GC_fullCollect()
    let before = getOccupiedMem()
    let kept = loaded(font, file)
    GC_fullCollect()
    result = getOccupiedMem() - before
    doAssert kept.embedded

  block heldBytes:
    let padding = newString(PadSize)
    let large =
      streamOf(program(3, 1, characters(0x41, 1), @[(tag: "pad ", bytes: padding)]))
    let largeCff = streamOf(bareCff & padding)
    let largeType1 = streamOf(type1Font(smallFont()) & padding)
    for file in [large, largeCff, largeType1]:
      for font in [simple(), composite()]:
        let bytes = font.held(file)
        doAssert bytes in PadSize ..< PadSize + PadSize div 4, "not one copy: " & $bytes
    let shapeless = streamOf(openType, "/Subtype/OpenType")
    for font in [
      simple(file = "/FontFile3 2 0 R"), composite(file = "/FontFile3 2 0 R")
    ]:
      let bytes = font.held(shapeless)
      doAssert bytes < PadSize div 4, "the file around the program is kept: " & $bytes

block installedType1Fonts:
  const Folder = "/usr/share/fonts/type1/urw-base35"
  var checked = 0
  for name in ["Z003-MediumItalic", "D050000L", "NimbusSans-Regular"]:
    let path = Folder / name & ".t1"
    if fileExists(path):
      let file = readFile(path)
      let whole = parseType1(file, NoLimit)
      let plain = fonts((file, file))[0]
      if name != "D050000L":
        let shape = plain.outline(letter(65))
        doAssert shape == some(whole.outline(whole.glyphOf("A")))
        doAssert shape.get.path.verbs.len > 0 and plain.missing == {}
      # Every glyph by its name, as many at a time as there are codes.
      for first in countup(1, whole.glyphCount - 1, 256):
        let last = min(first + 255, whole.glyphCount - 1)
        var names = "/Encoding<</Differences[0"
        for glyph in first .. last:
          names.add '/' & whole.glyphName(glyph)
        let font = fonts((file, file), names & "]>>")[0]
        for glyph in first .. last:
          let code = letter(glyph - first)
          let where = name & " " & whole.glyphName(glyph)
          doAssert font.glyph(code) == CodeGlyph(number: glyph, status: gsFound), where
          doAssert font.outline(code) == some(whole.outline(glyph)), where
          inc checked
  if checked == 0:
    echo "no known Type 1 font installed: installedType1Fonts not checked"

block installedFont:
  const Places = [
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    "/usr/share/fonts/TTF/DejaVuSans.ttf", "/usr/share/fonts/dejavu/DejaVuSans.ttf",
    "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf", "C:/Windows/Fonts/arial.ttf",
  ]
  var file = ""
  for place in Places:
    if file.len == 0 and fileExists(place):
      file = readFile(place)
  if file.len > 0:
    let whole = parseSfnt(file, NoLimit)
    let one = loaded(simple(), streamOf(file))
    let two = loaded(composite(), streamOf(file))
    for code in {'A' .. 'Z', 'a' .. 'z'}:
      let glyph = whole.glyphOf(Rune(code))
      let expected = whole.outline(glyph).path.points.box
      doAssert glyph > 0 and not expected.isEmpty, $code
      doAssert one.outline(letter(ord(code))).get.path.points.box == expected, $code
      doAssert two.outline(pair(glyph)).get.path.points.box == expected, $code
    let space = one.outline(letter(32))
    doAssert space.isSome and space.get.path == Path()
  else:
    echo "no known font installed: installedFont not checked"
