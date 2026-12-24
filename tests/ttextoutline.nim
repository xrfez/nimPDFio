## Checks the shape of each code of a font, with small programs built here and one real
## font, if installed. Before `outline` of a font existed, this file did not compile.
##
## Guards, each removed alone, under the block that failed first without it:
## notAByte: code of a simple font is one byte (font.nim, `outline`).
## pastTheEnd: number within the program (fontprogram.nim, `outline`).
## noShapes: only a TrueType program gives shapes (fontprogram.nim, `outline`).
## mapToGlyphZero: CID covered by the map (compositefont.nim, `glyphNumber`).
## heldBytes: of an OpenType file with CFF shapes only the CFF program is kept
##   (fontprogram.nim, `readSfnt`).
## Shown for another reason: codeWithoutAGlyph with none for glyph 0, emptyGlyph with none
## for an empty path, codeWithAGlyph with a font that does not keep its program, and
## damagedGlyph with none for an incomplete outline.

import std/[assertions, options, os, syncio]
from std/unicode import Rune
import nimPDFio/[geometry, objects, reader]
import nimPDFio/fonts/[glyf, sfnt]
import nimPDFio/text/font
from ./fuzz/fdocpages import fileOf
import ./fuzz/ffontsfnt
from ./fuzz/ffontcff import cffFont, namedFont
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

const PadSize = 1_000_000

let
  cff = cffFont(namedFont())
  openType = fontFile(
    requiredTables() &
      @[(tag: "CFF ", bytes: cff), (tag: "pad ", bytes: newString(PadSize))]
  )

block noShapes:
  let others = [
    streamOf("bad"),
    streamOf(cff),
    streamOf(openType, "/Subtype/OpenType"),
    streamOf(type1Font(smallFont())),
  ]
  for (file, why) in {
    "": gsNotEmbedded,
    "/FontFile2 2 0 R": gsDamaged,
    "/FontFile2 7": gsDamaged,
    "/FontFile3 3 0 R": gsUnsupported, # CFF
    "/FontFile3 4 0 R": gsUnsupported, # CFF in an OpenType file
    "/FontFile 5 0 R": gsUnsupported, # Type 1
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
    let largeCff = streamOf(cff & padding)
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
