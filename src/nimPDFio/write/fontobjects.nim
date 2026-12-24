## Builds the PDF objects that put the letters used of a font file into a document: a
## Type 0 font whose codes are the font file's own glyph numbers, two bytes each.

import std/[algorithm, options, sequtils, sets, strutils]
from std/unicode import Rune
import nimDeflate/inflate
import ../objects
import ../fonts/[sfnt, ttsubset]
import ./fontface

const
  TextUnits = 1000.0 # What PDF measures a font in, whatever the units of its file.
  MaxNameLength = 63 # What PostScript asks of a font's name.
  MaxBlockEntries = 100 # What a CMap may list between a begin and its end.
  RegularWeight = 400
  # The bits of a descriptor's /Flags.
  FixedPitchFlag = 1
  SymbolicFlag = 4 # Letters outside the standard Latin set, which any font may write.
  ItalicFlag = 64

type FontUse* = object
  ## What the pages of a document have written so far with the characters of one rank of a
  ## font. Each rank has a font object of its own, over the same font file, since a map
  ## /ToUnicode gives a glyph one character.
  id*: PdfRef ## The font object that the pages name. It is written last.
  used: HashSet[uint16] # A font can have thousands of ranks, each of a few glyphs.

func initFontUse*(id: PdfRef): FontUse =
  ## Starts without a glyph. `id` is reserved for the font object that the pages name.
  FontUse(id: id)

func incl*(use: var FontUse, glyph: uint16) {.inline.} =
  ## Notes that a page shows `glyph`, so that `glyphs` lists it, however often it is noted.
  use.used.incl glyph

func glyphs*(use: FontUse): seq[uint16] =
  ## The glyphs used, in ascending order, whatever the order of the pages.
  sorted(toSeq(use.used))

func inTextUnits(font: SfntFont, length: int): PdfObject =
  toPdf(float64(length) * TextUnits / float64(font.unitsPerEm))

func tagOf(file: string): string =
  ## Six letters that tell one subset of a font from another.
  var number = int64(adler32(file.toOpenArrayByte(0, file.high)))
  result = ""
  for _ in 1 .. 6:
    result.add char(ord('A') + number mod 26)
    number = number div 26

func subsetName*(font: FontFace, file: string): string =
  ## Names the subset `file` of a font. What a PostScript name may not hold is left out of
  ## the font's own: a font file can give any text there, and a PDF name takes no NUL.
  const NameChars =
    {'!' .. '~'} - {'(', ')', '<', '>', '[', ']', '{', '}', '/', '%', '#', '+'}
  var name = ""
  for c in font.name:
    if c in NameChars and name.len < MaxNameLength:
      name.add c
  if name.len == 0:
    name = "Unnamed"
  result = tagOf(file) & "+" & name

func fontDescriptor*(font: FontFace, name: string, file: PdfRef): PdfObject =
  ## Describes the font whose subset is the object `file`.
  let face = addr font.parsed
  var flags = SymbolicFlag
  if face.fixedPitch:
    flags = flags or FixedPitchFlag
  if face.italicAngle != 0:
    flags = flags or ItalicFlag
  var weight, capHeight = 0
  if face.os2.isSome:
    weight = face.os2.get.weightClass
    capHeight = face.os2.get.capHeight
  if weight == 0:
    weight = RegularWeight
  if capHeight == 0:
    capHeight = face.ascent
  var dict = PdfDict()
  dict["Type"] = toPdf(PdfName("FontDescriptor"))
  dict["FontName"] = toPdf(PdfName(name))
  dict["Flags"] = toPdf(flags)
  dict["FontBBox"] = toPdf(
    @[
      face[].inTextUnits(face.xMin),
      face[].inTextUnits(face.yMin),
      face[].inTextUnits(face.xMax),
      face[].inTextUnits(face.yMax),
    ]
  )
  dict["ItalicAngle"] = toPdf(face.italicAngle)
  dict["Ascent"] = face[].inTextUnits(face.ascent)
  dict["Descent"] = face[].inTextUnits(face.descent)
  dict["CapHeight"] = face[].inTextUnits(capHeight)
  # No font file tells its stem width, which an entry is required for. This guess from the
  # weight gives 87 at 400, and Helvetica has 88. Viewers use it only to replace a font.
  dict["StemV"] = toPdf(50 + weight * weight div (65 * 65))
  dict["FontFile2"] = toPdf(file)
  result = toPdf(dict)

func glyphWidths(font: SfntFont, glyphs: seq[uint16]): PdfObject =
  ## The array /W: the first glyph of each run without a gap, then the widths of the run.
  var runs, widths: seq[PdfObject] = @[]
  for i, glyph in glyphs:
    if widths.len == 0:
      runs.add toPdf(int64(glyph))
    widths.add font.inTextUnits(font.advanceWidth(int(glyph)))
    if i == glyphs.high or glyphs[i + 1] != glyph + 1:
      runs.add toPdf(move(widths))
      widths = @[]
  result = toPdf(runs)

func cidFont*(
    font: FontFace, glyphs: seq[uint16], name: string, descriptor: PdfRef
): PdfObject =
  ## The font below the Type 0 font. It takes a code as the number of a glyph, and has the
  ## width of each of `glyphs`, which are in ascending order.
  var system = PdfDict()
  system["Registry"] = toPdf("Adobe")
  system["Ordering"] = toPdf("Identity")
  system["Supplement"] = toPdf(0)
  var dict = PdfDict()
  dict["Type"] = toPdf(PdfName("Font"))
  dict["Subtype"] = toPdf(PdfName("CIDFontType2"))
  dict["BaseFont"] = toPdf(PdfName(name))
  dict["CIDSystemInfo"] = toPdf(system)
  dict["FontDescriptor"] = toPdf(descriptor)
  dict["W"] = font.parsed.glyphWidths(glyphs)
  dict["CIDToGIDMap"] = toPdf(PdfName("Identity"))
  result = toPdf(dict)

func compositeFont*(name: string, descendant, toUnicode: PdfRef): PdfObject =
  ## The font that pages name, over the object of `cidFont` and that of `unicodeMap`.
  var dict = PdfDict()
  dict["Type"] = toPdf(PdfName("Font"))
  dict["Subtype"] = toPdf(PdfName("Type0"))
  dict["BaseFont"] = toPdf(PdfName(name))
  dict["Encoding"] = toPdf(PdfName("Identity-H"))
  dict["DescendantFonts"] = toPdf(@[toPdf(descendant)])
  dict["ToUnicode"] = toPdf(toUnicode)
  result = toPdf(dict)

func utf16Hex(r: Rune): string =
  ## The UTF-16 of a character in hexadecimal digits, two halves for one past U+FFFF.
  let code = int(r)
  if code <= 0xFFFF:
    result = toHex(code, 4)
  else:
    let rest = code - 0x10000
    result = toHex(0xD800 + rest shr 10, 4) & toHex(0xDC00 + (rest and 0x3FF), 4)

func unicodeMap*(font: FontFace, glyphs: seq[uint16], rank: Natural): string =
  ## The CMap /ToUnicode, by which viewers search and copy text. It gives each glyph the
  ## character of this rank among those that the font draws with it, such as U+00A0 for the
  ## glyph of the space at rank 1.
  result = """
/CIDInit /ProcSet findresource begin
12 dict begin
begincmap
/CIDSystemInfo <</Registry (Adobe) /Ordering (UCS) /Supplement 0>> def
/CMapName /Adobe-Identity-UCS def
/CMapType 2 def
1 begincodespacerange
<0000> <FFFF>
endcodespacerange
"""
  for first in countup(0, glyphs.high, MaxBlockEntries):
    let last = min(glyphs.high, first + MaxBlockEntries - 1)
    result.addInt last - first + 1
    result.add " beginbfchar\n"
    for i in first .. last:
      let glyph = int(glyphs[i])
      result.add "<" & toHex(glyph, 4) & "> <" & utf16Hex(font.characterOf(glyph, rank)) &
        ">\n"
    result.add "endbfchar\n"
  result.add "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n"

func fontFile*(font: FontFace, glyphs: seq[uint16]): string =
  ## The font file with only these glyphs. It cannot fail: `newFontFace` has made a subset of
  ## all glyphs, and `glyphs` yields none that is damaged.
  font.parsed.subset(glyphs)
