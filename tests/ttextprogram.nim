## Checks what an embedded Type 1 or CFF program gives a font: its kind by its bytes, and its
## own encoding. The programs are built here. Where Poppler and MuPDF agree on an odd font,
## the case expects what they read; the comments say so where they differ.
##
## Before such programs were read, the code 41 was "A" in programsOwnEncoding, not "B".
##
## Guards, each removed alone, under the block that failed first without it:
## programsOwnEncoding: the program's encoding counts (simplefont.nim, `loadNames`).
## namedEncoding: only without a named base (simplefont.nim, `loadNames`).
## unknownEncoding: an unknown name is noted (simplefont.nim, `loadNames`).
## damagedEncoding: a damaged encoding of the program is noted (simplefont.nim, `loadNames`).
## longNames: a name of a CFF font has a limit (cff.nim, `codeName`).
## anyKeyAndSubtype: a PFB file by its first bytes (fontprogram.nim, `readProgram`).
## cutPrograms: a cut Type 1 and a cut CFF program count as damaged (fontprogram.nim,
##   `readType1` and `readCff`); a damaged one counts as none for the encoding
##   (simplefont.nim, `hasProgram`).
## newerCff: a CFF2 program by its first byte (fontprogram.nim, `readProgram`).
## programByCid: no program by CID in a simple font (simplefont.nim, `loadSimple`).

import std/[assertions, options, strutils]
import nimPDFio/[limits, objects, reader]
import nimPDFio/text/font
from ./fuzz/fdocpages import fileOf
from ./fuzz/ffontcff import CffParts, be16, cffFont, cidFont, namedFont
from ./fuzz/ffontsfnt import cmapTable, fontFile, requiredTables
import ./fuzz/ffonttype1

const
  Notdefs = "/Encoding 256 array\n0 1 255 {1 index exch /.notdef put} for\n"
  Turned = Notdefs & "dup 65/B put dup 66/C put dup 67/A put\nreadonly def\n"

func type1(encoding: string): string =
  ## A Type 1 program with the glyphs A to D and this entry for its encoding.
  var parts = smallFont()
  parts.encoding = encoding
  type1Font(parts)

func cff(encoding: string): string =
  ## A CFF program with the glyphs A to D and this encoding, the standard one when empty.
  var parts = namedFont()
  parts.charset = "\0" & be16(34, 35, 36, 37)
  parts.encoding = encoding
  cffFont(parts)

func openType(cff: string): string =
  ## Only the table that a font file in a PDF needs.
  fontFile([(tag: "CFF ", bytes: cff)], "OTTO")

func trueType(): string =
  let table = be16(6, 12, 0, 0x41, 1, 3) # the code 41 has glyph 3
  fontFile(requiredTables() & (tag: "cmap", bytes: cmapTable([(3, 1, table)])))

let
  type1Turned = type1(Turned)
  cffTurned = cff("\0\3CAB")
  turned = [type1Turned, cffTurned, openType(cffTurned)]

func streamOf(data: string, entries = ""): string =
  "<</Length " & $data.len & entries & ">>stream\n" & data & "\nendstream"

proc loaded(
    program: string,
    entries = "",
    name = "Map",
    kind = "Type1",
    key = "FontFile3",
    more = "",
    limits = PdfLimits(),
): PdfFont =
  ## Loads a font with an embedded program. `more` are entries of the program's stream.
  let font =
    "<</Subtype/" & kind & "/BaseFont/" & name & entries &
    "/FirstChar 65/LastChar 68/Widths[500 500 500 500]/FontDescriptor<</Flags 4/" & key &
    " 2 0 R>>>>"
  var r = openPdf(fileOf([font, streamOf(program, more)]), limits)
  result = r.loadFont(toPdf(PdfRef(num: 1)))

func letters(font: PdfFont, first = 65, last = 68): string =
  ## The texts of the codes, "_" for none, "?" behind one that is a guess.
  for code in first .. last:
    let text = font.text(CmapCode(value: uint32(code), size: 1, valid: true))
    result.add if text.source == tsNone: "_" else: text.text
    if text.source == tsGuessed:
      result.add '?'

func status(font: PdfFont): GlyphStatus =
  font.glyph(CmapCode(value: 65, size: 1, valid: true)).status

template reads(font: PdfFont, what: string, noted: set[FontPart] = {}) =
  ## The program was read, and gives these letters. Its glyphs are not told.
  block:
    let answer = font
    doAssert answer.letters == what, answer.letters
    doAssert answer.status == gsUnsupported, $answer.status
    doAssert answer.missing == noted + {fpProgram}, $answer.missing
    doAssert answer.embedded

# The encoding

block programsOwnEncoding:
  for program in turned:
    for kind in ["Type1", "MMType1", "TrueType"]:
      loaded(program, kind = kind).reads("BCA_")
    for entries in ["/Encoding null", "/Encoding<<>>", "/Encoding<</Differences[]>>"]:
      loaded(program, entries).reads("BCA_")

block standardEncoding:
  let standard = [type1("/Encoding StandardEncoding def\n"), cff("")]
  for program in standard:
    let font = loaded(program)
    font.reads("ABCD")
    # The text of a code does not depend on the glyph, which these programs lack.
    doAssert font.letters(0x27, 0x27) == "\u2019" and font.letters(32, 32) == " "
  # A Type 1 program must have an encoding. Without one the standard one stands in.
  loaded(type1("")).reads("ABCD", {fpEncoding})

block differences:
  for program in turned:
    loaded(program, "/Encoding<</Differences[66/eacute 68/Omega]>>").reads("BéA\u2126")

block namedEncoding:
  for program in turned:
    # Poppler takes the program's encoding for a named standard one, MuPDF does not.
    for name in ["StandardEncoding", "WinAnsiEncoding", "MacRomanEncoding"]:
      loaded(program, "/Encoding/" & name).reads("ABCD")
      loaded(program, "/Encoding<</BaseEncoding/" & name & ">>").reads("ABCD")
      loaded(program, "/Encoding<</BaseEncoding/" & name & "/Differences[66/eacute]>>")
        .reads("AéCD")
    let windows = loaded(program, "/Encoding/WinAnsiEncoding")
    doAssert windows.letters(0x27, 0x27) == "'"

block unknownEncoding:
  for program in turned:
    loaded(program, "/Encoding/Foo").reads("BCA_", {fpEncoding})
    loaded(program, "/Encoding<</BaseEncoding/Foo/Differences[66/eacute]>>").reads(
      "BéA_", {fpEncoding}
    )
    loaded(program, "/Encoding 7").reads("BCA_", {fpEncoding})

block codesLeftOut:
  # Poppler fills the gaps of a CFF encoding from the standard one, MuPDF does not.
  loaded(cff("\0\1D")).reads("___A")
  loaded(type1(Notdefs & "dup 68/A put\nreadonly def\n")).reads("___A")

block supplements:
  # The codes 65 and 68 beside three plain ones, in both formats.
  let added = "\2" & "D" & be16(34) & "A" & be16(37)
  loaded(cff("\x80\3CAB" & added)).reads("DCAA")
  loaded(cff("\x81\1A\2" & added)).reads("DBCA")

block symbolNames:
  # Both viewers go by the program, whatever the font is called.
  for program in turned:
    for name in ["Symbol", "ZapfDingbats", "ABCDEF+Symbol", "Helvetica"]:
      loaded(program, name = name).reads("BCA_")
      loaded(program, "/Encoding<</Differences[67/B]>>", name).reads("BCB_")

block damagedEncoding:
  loaded(type1(Notdefs & "dup 65/B put dup (x) put\nreadonly def\n")).reads(
    "B___", {fpEncoding}
  )
  # Its last code is that of a glyph the font does not have.
  loaded(cff("\0\5ABCDE")).reads("ABCD", {fpEncoding})

block longNames:
  # One string can name all codes, each of which would hold a copy.
  for (length, letters) in {127: "A.", 128: "_"}:
    var parts = namedFont()
    parts.strings[0] = "A." & repeat('x', length - 2)
    parts.charset = "\0" & be16(391, 34, 35, 36)
    parts.encoding = "\0\1A"
    let font = loaded(cffFont(parts))
    doAssert font.letters(65, 65) == (if letters == "_": "_" else: "A"), $length

# The kind of a program

block anyKeyAndSubtype:
  let segmented = segment('\1', type1Turned) & "\x80\3"
  for key in ["FontFile", "FontFile2", "FontFile3"]:
    for subtype in ["", "/Subtype/Type1C", "/Subtype/OpenType", "/Subtype/Foo"]:
      for program in @turned & segmented:
        loaded(program, key = key, more = subtype).reads("BCA_")
      let font =
        loaded(trueType(), "/Encoding/WinAnsiEncoding", key = key, more = subtype)
      let glyph = font.glyph(CmapCode(value: 65, size: 1, valid: true))
      doAssert glyph == CodeGlyph(number: 3, status: gsFound), key & subtype
      doAssert font.missing == {}

block trueTypeAsBefore:
  # The standard encoding is a guess in a Type 1 font, that of Windows in a TrueType font.
  for (kind, quote) in {"Type1": "\u2019?", "TrueType": "'?"}:
    let font = loaded(trueType(), kind = kind, key = "FontFile")
    doAssert font.letters(65, 65) == "A?" and font.letters(0x27, 0x27) == quote
    doAssert font.missing == {}

block wrongLengths:
  for lengths in ["", "/Length1 0/Length2 0/Length3 0", "/Length1 99999/Length2(x)"]:
    loaded(type1Turned, key = "FontFile", more = lengths).reads("BCA_")

# Programs that cannot be read

template isDamaged(font: PdfFont, what: string, noted: set[FontPart] = {}) =
  block:
    let answer = font
    doAssert answer.letters == what, answer.letters
    doAssert answer.status == gsDamaged, $answer.status
    doAssert answer.missing == noted + {fpProgram}, $answer.missing
    doAssert answer.embedded
    doAssert answer.outline(CmapCode(value: 65, size: 1, valid: true)).isNone

func manyGlyphs(): tuple[type1, cff: string] =
  ## Programs that consist of glyphs for the most part, as real ones do.
  var type1 = smallFont()
  type1.encoding = Turned
  type1.charstringsHead = "2 index /CharStrings 65 dict dup begin\n"
  var cff = namedFont()
  cff.charset = "\2" & be16(34, 63)
  cff.encoding = "\0\3CAB"
  cff.charstrings.setLen 1
  for i in 1 .. 60:
    type1.glyphs.add ("g" & $i, repeat('x', 50))
  for i in 1 .. 64:
    cff.charstrings.add repeat('\x8B', 50) & "\x0E"
  result = (type1Font(type1), cffFont(cff))

block cutPrograms:
  let whole = manyGlyphs()
  for program in [whole.type1, whole.cff, openType(whole.cff)]:
    loaded(program).reads("BCA_")
    loaded(program[0 ..< program.len * 6 div 10]).isDamaged("A?B?C?D?", {fpEncoding})

block unreadPrograms:
  for program in ["", "garbage", "%!PS-AdobeFont-1.0", "\1\0\4\1", "\x80\1", "OTTO"]:
    loaded(program).isDamaged("A?B?C?D?", {fpEncoding})
    loaded(program, "/Encoding/WinAnsiEncoding").isDamaged("ABCD")
    # As without a program, a standard font has an encoding that is no guess.
    loaded(program, name = "Helvetica").isDamaged("ABCD")
    loaded(program, name = "Symbol").isDamaged("\u0391\u0392\u03A7\u2206")
  loaded(type1Turned, more = "/Filter/LZWDecode").isDamaged("A?B?C?D?", {fpEncoding})

block newerCff:
  for program in ["\2\0\5", openType("\2\0\5")]:
    let font = loaded(program)
    doAssert font.status == gsUnsupported and font.letters == "A?B?C?D?"
    doAssert font.missing == {fpProgram}

block programByCid:
  let program = cffFont(cidFont())
  for file in [program, openType(program)]:
    loaded(file).isDamaged("A?B?C?D?", {fpEncoding})
    loaded(file, "/Encoding/WinAnsiEncoding").isDamaged("ABCD")

block glyphLimit:
  for program in turned:
    loaded(program, limits = PdfLimits(maxGlyphs: 5)).reads("BCA_")
    try:
      discard loaded(program, limits = PdfLimits(maxGlyphs: 4))
      doAssert false, "no limit"
    except PdfLimitError as error:
      doAssert error.limit == "maxGlyphs"
