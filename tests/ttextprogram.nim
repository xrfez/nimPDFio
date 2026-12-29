## Checks what an embedded Type 1 or CFF program gives a font: its kind by its bytes, its own
## encoding, and the glyph of each code or CID. The programs are built here. Where Poppler and
## MuPDF agree on an odd font, the case expects what they read; the comments say so where they
## differ.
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
##
## Before the glyphs of such programs were told, every code had the status gsUnsupported. The
## guards of what came then:
## programsOwnEncoding: only a TrueType program has codes alone (simplefont.nim, `guessTexts`).
## standardEncoding: damage that harms no glyph is not noted (fontprogram.nim, `glyphsSound`).
## longNames: only a TrueType program has a Unicode table (simplefont.nim, `guessTexts`).
## glyphByName: the name before its meaning and before the program's encoding
##   (fontprogram.nim, `codeGlyphs`).
## glyphByOwnEncoding: the first glyph of a meaning (fontprogram.nim, `codeGlyphs`).
## namesThatFindNothing: suffix; several parts (fontprogram.nim, `meaning`).
## nameTwice: the first glyph of a name (fontprogram.nim, `codeGlyphs`).
## glyphWithoutAName: no name is no name to find (fontprogram.nim, `codeGlyphs`); damage is
##   noted (simplefont.nim, `fillGlyphs`).
## dingbats: names of ZapfDingbats in the search (simplefont.nim, `findGlyphs`), in the text,
##   and there not in TrueType (simplefont.nim, `guessTexts`).
##
## Before the CIDs of such programs were told, every code of a composite font had the status
## gsUnsupported. The guards of what came then:
## cidByCharset: a CID goes through the charset; one that it lacks is not glyph 0, so that
##   the outline is none (fontprogram.nim, `glyphOfCid`); only a TrueType program is asked
##   for characters (compositefont.nim, `loadGlyphs`).
## cidIsTheGlyphNumber: only of a program by CID (fontprogram.nim, `glyphOfCid`).
## mapBesideProgramByCid: no map for a program by CID (fontprogram.nim, `usesGlyphMap`).
## mapBesideBareCff: none outside an OpenType file (fontprogram.nim, `usesGlyphMap`).
## mapBesideOpenTypeByName: the map counts there (fontprogram.nim, `usesGlyphMap`).
## damagedCharsets: damage is noted (compositefont.nim, `loadGlyphs`).
## twoKindsOfOutlines: the version of the file (sfnt.nim, `cffTable`).

import std/[assertions, options, strutils]
import nimPDFio/[limits, objects, reader]
import nimPDFio/text/font
from ./fuzz/fdocpages import fileOf
from ./fuzz/ffontcff import
  CffParts, OpCharset, be16, cffFont, cidFont, namedFont, offset
from ./fuzz/ffontsfnt import
  cmapTable, fontFile, glyphFontTables, postTable, requiredTables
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

func glyphAt(font: PdfFont, code: int): CodeGlyph =
  font.glyph(CmapCode(value: uint32(code), size: 1, valid: true))

func status(font: PdfFont): GlyphStatus =
  font.glyphAt(65).status

template reads(font: PdfFont, what: string, noted: set[FontPart] = {}) =
  ## The program was read, and gives these letters.
  block:
    let answer = font
    doAssert answer.letters == what, answer.letters
    doAssert answer.status in {gsNoGlyph, gsFound}, $answer.status
    doAssert answer.missing == noted, $answer.missing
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

# The glyph of a code

type OwnCode = tuple[code: int, name: string] ## An entry of a program's own encoding.

func programs(
    names: openArray[string], own: openArray[OwnCode] = []
): array[2, string] =
  ## A Type 1 and a CFF program whose glyphs from 1 on have these names.
  var type1 = smallFont()
  type1.encoding = Notdefs
  for (code, name) in own:
    type1.encoding.add "dup " & $code & "/" & name & " put\n"
  type1.encoding.add "readonly def\n"
  type1.charstringsHead =
    "2 index /CharStrings " & $(names.len + 1) & " dict dup begin\n"
  type1.glyphs.setLen 1
  var cff = namedFont()
  cff.strings = @names
  cff.charset = "\0"
  cff.charstrings.setLen 1
  for i, name in names:
    type1.glyphs.add (name, name)
    cff.charset.add be16(391 + i)
    cff.charstrings.add "\x0E"
  cff.encoding = "\x80\0" & char(own.len)
  for (code, name) in own:
    cff.encoding.add char(code) & be16(391 + names.find(name))
  result = [type1Font(type1), cffFont(cff)]

func asking(names: string): string =
  "/Encoding<</Differences[65" & names & "]>>"

proc finds(
    programs: openArray[string],
    asked: string,
    glyphs: openArray[int],
    name = "Map",
    kind = "Type1",
) =
  ## The codes from 65 on, which the font gives the names `asked`, must have these glyphs.
  for i, program in programs:
    let font = loaded(program, asking(asked), name, kind)
    for k, number in glyphs:
      let expected =
        if number > 0:
          CodeGlyph(number: number, status: gsFound)
        else:
          CodeGlyph(status: gsNoGlyph)
      let got = font.glyphAt(65 + k)
      doAssert got == expected, asked & ", program " & $i & ", name " & $k & ": " & $got

block glyphByName:
  for kind in ["Type1", "MMType1", "TrueType"]:
    programs(["A", "B", "odd"]).finds("/B/odd/A", [2, 3, 1], kind = kind)
  # The name counts before what the program's own encoding has.
  programs(["A", "B"], {65: "B", 66: "A"}).finds("/A/B", [1, 2])

block glyphByOwnEncoding:
  # /.notdef, and a name that is not there, are glyph 0. codeGlyphs does not stop: MuPDF
  # draws the glyph the program's own encoding has for the code, Poppler .notdef.
  let own = programs(["A", "B", "odd"], {65: "B", 66: "A", 67: "odd", 1: "B"})
  own.finds("/nosuch/eacute/.notdef", [2, 1, 3])
  for program in own:
    let font = loaded(program, "/Encoding/WinAnsiEncoding")
    # Both draw it at a code that the font's encoding leaves without a name.
    doAssert font.glyphAt(1) == CodeGlyph(number: 2, status: gsFound)
    doAssert font.letters(1, 1) == "B"
    # The text stays what the font's encoding says.
    doAssert font.glyphAt(67).number == 3 and font.letters(67, 67) == "C"
    doAssert font.glyphAt(2) == CodeGlyph(status: gsNoGlyph)
    # The glyph's name tells the text when that of the code says nothing.
    doAssert loaded(program, asking("/nosuch/odd")).letters(65, 66) == "B_"

block glyphBySameCharacter:
  programs(["Delta"]).finds("/increment/uni2206/Delta", [1, 1, 1])
  programs(["increment"]).finds("/Delta/uni0394/uni2206", [1, 0, 1])
  # Neither Poppler nor MuPDF looks A up for these. They are the same character by its name,
  # so the letter is shown here.
  programs(["A"]).finds("/uni0041/u0041", [1, 1])
  programs(["uni0041"]).finds("/A/u0041", [1, 1])
  # The first of several, but the code's own name before them.
  programs(["B", "uni2206", "increment"]).finds("/Delta/increment", [2, 3])
  # Before the program's own encoding.
  programs(["B", "increment"], {65: "B"}).finds("/Delta", [2])

block namesThatFindNothing:
  let plain = programs(["A", "B", "C", "g1"])
  plain.finds("/A.alt/A.sc/B_C/g36/cid36/36/nosuch", [0, 0, 0, 0, 0, 0, 0])
  programs(["A.alt", "uni00420043"]).finds("/A/B_C", [0, 0])

block nameTwice:
  programs(["B", "A", "A"]).finds("/A", [2])

block glyphWithoutAName:
  # The charset breaks off, so that no glyph has a name for the codes without one.
  var parts = namedFont()
  parts.charset = "\x09"
  parts.encoding = "\0\0"
  let font = loaded(cffFont(parts), "/Encoding/WinAnsiEncoding")
  for code in [1, 65]:
    doAssert font.glyphAt(code) == CodeGlyph(status: gsNoGlyph), $code
  doAssert font.missing == {fpProgram}

block dingbats:
  # What `a1` means is known in ZapfDingbats alone.
  let program = programs(["a1"], {66: "a1"})
  program.finds("/uni2701/a1", [1, 1], name = "ZapfDingbats")
  program.finds("/uni2701", [0])
  for file in program:
    let font = loaded(file, asking("/uni2701/nosuch"), "ZapfDingbats")
    doAssert font.letters(65, 66) == "\u2701\u2701"
  # The names in a TrueType program are not read so.
  let tables = @[
    (tag: "cmap", bytes: cmapTable([(3, 0, be16(6, 12, 0, 0x41, 1, 3))])),
    (tag: "post", bytes: postTable(0x20000, be16(4, 0, 36, 258, 259) & "\3one\2a1")),
  ]
  let trueTypeFile = fontFile(requiredTables() & tables)
  let font = loaded(trueTypeFile, asking("/nosuch"), "ZapfDingbats", "TrueType")
  doAssert font.glyphAt(65).number == 3 and font.letters(65, 65) == "_"

block damagedParts:
  # Noted when a glyph can suffer from it.
  let whole = programs(["A", "B"])
  for (entry, noted) in {"FontMatrix": {fpProgram}, "FontName": {}, "FontBBox": {}}:
    let program = whole[0].replace("/" & entry, "/X" & entry)
    let font = loaded(program, asking("/A"))
    doAssert font.status == gsFound and font.missing == noted, entry

# The glyph of a CID

proc composite(
    program: string, entries = "", kind = "CIDFontType0", map = ""
): PdfFont =
  ## Loads a composite font with an embedded program. `entries` are those of its descendant,
  ## which can name the stream `map` as 3 0 R.
  let font =
    "<</Subtype/Type0/BaseFont/Map/Encoding/Identity-H/DescendantFonts[<</Subtype/" &
    kind & entries & "/FontDescriptor<</Flags 4/FontFile3 2 0 R>>>>]>>"
  var r = openPdf(fileOf([font, streamOf(program), streamOf(map)]))
  result = r.loadFont(toPdf(PdfRef(num: 1)))

template leads(font: PdfFont, cids: openArray[(int, int)], noted: set[FontPart] = {}) =
  ## Each CID has this glyph, 0 for none.
  block:
    let answer = font
    for (cid, number) in cids:
      let code = CmapCode(value: uint32(cid), size: 2, valid: true)
      let expected =
        if number > 0:
          CodeGlyph(number: number, status: gsFound)
        else:
          CodeGlyph(status: gsNoGlyph)
      doAssert answer.glyph(code) == expected, $cid & ": " & $answer.glyph(code)
      # Only CID 0 shows the sign for a missing letter.
      doAssert answer.outline(code).isSome == (number > 0 or cid == 0), $cid
    doAssert answer.missing == noted, $answer.missing
    doAssert answer.embedded

const
  CidKinds = ["CIDFontType0", "CIDFontType2"]
  WithMap = "/CIDToGIDMap 3 0 R"
  ToGlyph3 = "\0\3\0\3\0\3\0\3\0\3\0\3\0\3\0\3\0\3\0\3\0\3" ## For the CIDs 0 to 10.

func byCid(charset: string): string =
  ## A program by CID with five glyphs.
  var parts = cidFont()
  parts.charset = charset
  cffFont(parts)

block cidByCharset:
  # Poppler reads the CID as the glyph number in an OpenType file, MuPDF does not.
  let program = cffFont(cidFont())
  for file in [program, openType(program)]:
    for kind in CidKinds:
      composite(file, kind = kind).leads(
        {0: 0, 1: 0, 4: 0, 10: 1, 11: 2, 12: 3, 13: 0, 499: 0, 500: 4, 65535: 0}
      )
  composite(byCid("\0" & be16(7, 8, 9, 65535))).leads({65534: 0, 65535: 4, 4: 0})

block cidIsTheGlyphNumber:
  # Poppler shows the sign for a missing letter for every code of a Type 1 program.
  for program in turned:
    for kind in CidKinds:
      composite(program, kind = kind).leads(
        {0: 0, 1: 1, 2: 2, 4: 4, 5: 0, 65: 0, 65535: 0}
      )

block mapBesideProgramByCid:
  # The charset alone tells the glyph. MuPDF goes by the map.
  let program = cffFont(cidFont())
  for kind in CidKinds:
    for file in [program, openType(program)]:
      composite(file, WithMap, kind, ToGlyph3).leads({1: 0, 10: 1, 11: 2})

block mapBesideBareCff:
  # The CID is the glyph number, also in a Type 1 program. MuPDF goes by the map.
  for kind in CidKinds:
    for file in [type1Turned, cffTurned]:
      composite(file, WithMap, kind, ToGlyph3).leads({1: 1, 2: 2, 4: 4})
      composite(file, "/CIDToGIDMap 7", kind).leads({1: 1, 2: 2, 4: 4})

block mapBesideOpenTypeByName:
  # The map tells the glyph, as for TrueType.
  let file = openType(cffTurned)
  for kind in CidKinds:
    composite(file, WithMap, kind, ToGlyph3).leads({0: 3, 1: 3, 4: 3, 10: 3, 11: 0})
    # Past the end of the map the CID is the glyph number.
    composite(file, WithMap, kind, "\0\0\0\3\0").leads({1: 3, 2: 2, 4: 4, 5: 0})
    # The program has no glyph 99.
    composite(file, WithMap, kind, "\0\0\0\x63").leads({1: 0, 2: 2})
    composite(file, "/CIDToGIDMap/Identity", kind).leads({1: 1, 2: 2, 4: 4})
    composite(file, "/CIDToGIDMap 7", kind).leads({1: 1, 2: 2, 4: 4}, {fpProgram})

block charsetRanges:
  # The ranges 10 to 12 and 11 to 12: the first glyph of a CID counts.
  composite(byCid("\1" & be16(10) & "\2" & be16(11) & "\1")).leads(
    {10: 1, 11: 2, 12: 3, 13: 0}
  )
  # A range for more glyphs than the program has.
  composite(byCid("\2" & be16(10, 900))).leads({10: 1, 13: 4, 14: 0})

block damagedCharsets:
  # What was read before the damage counts. MuPDF and Poppler drop most such programs.
  composite(byCid("\2" & be16(65534, 9))).leads({65534: 1, 65535: 2, 1: 0}, {fpProgram})
  composite(byCid("\x09")).leads({0: 0, 1: 0, 10: 0}, {fpProgram})
  # The file ends inside the charset.
  const Place = 77777
  var parts = cidFont()
  parts.charset = ""
  parts.topEnd = offset(Place) & OpCharset
  let start = cffFont(parts)
  let file = start.replace(offset(Place), offset(start.len))
  composite(file & "\1" & be16(10) & "\3").leads({10: 1, 13: 4})
  composite(file & "\1" & be16(10) & "\1").leads({10: 1, 11: 2, 12: 0}, {fpProgram})

block twoKindsOfOutlines:
  # Both viewers go by the version of a file that has a TrueType and a CFF program.
  let table = be16(6, 12, 0, 0x41, 1, 3) # the code 41 has glyph 3
  let outlines =
    glyphFontTables(["", "", "", ""]) & (tag: "cmap", bytes: cmapTable([(3, 1, table)]))
  let cid = outlines & (tag: "CFF ", bytes: cffFont(cidFont()))
  let named = outlines & (tag: "CFF ", bytes: cffTurned)
  for kind in CidKinds:
    composite(fontFile(cid, "OTTO"), kind = kind).leads({1: 0, 3: 0, 10: 1, 500: 4})
    composite(fontFile(cid), kind = kind).leads({1: 1, 3: 3, 4: 0, 10: 0})
  const Windows = "/Encoding/WinAnsiEncoding"
  doAssert loaded(fontFile(named, "OTTO"), Windows).glyphAt(65).number == 1
  doAssert loaded(fontFile(named), Windows).glyphAt(65).number == 3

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
  loaded(type1Turned, more = "/Filter/FooDecode").isDamaged("A?B?C?D?", {fpEncoding})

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
