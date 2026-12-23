## Checks what fonts say about the codes of a text, with font dictionaries typed in here and
## font programs built byte by byte. Before the module existed, importing it failed.
##
## Guards, each removed alone, under the block that failed first without it:
## codesOfAString: position in the string (font.nim:84).
## codesOfAnotherFont: size of a code (font.nim:88); value of a code (font.nim:88).
## nameLikeAStandardFont: Widths no list or absent (simplefont.nim:155).
## type1OwnEncoding: OpenType only (fontprogram.nim:70); own encoding is a guess
##   (simplefont.nim:69); embedded font named like a standard one (simplefont.nim:75).
## macTableByName: Mac byte only without a name (fontprogram.nim:185).
## oneCharacterForOneGlyph: whole name known (fontprogram.nim:132); one character a name
##   (fontprogram.nim:134); part of a name is a guess (simplefont.nim:220).
## symbolTableUnderAWrongFlag: symbol table by code only without Unicode
##   (fontprogram.nim:181).
## symbolicTextFromUnicodeTable: private characters (fontprogram.nim:208); no-break
##   space (fontprogram.nim:208); shared glyph (fontprogram.nim:214); codes of its own
##   (simplefont.nim:73).
## notEmbedded: guessed encoding noted (simplefont.nim:123).
## type3: size of FontMatrix (simplefont.nim:162); scale is a number
##   (simplefont.nim:164).
## damagedToUnicode: unreadable stream (fontparts.nim:116); damaged map caught
##   (charmaps.nim:18); ToUnicode is a stream (charmaps.nim:69); unsound map noted
##   (charmaps.nim:71); missing map noted (charmaps.nim:71).
## damagedWidths: FirstChar range noted (simplefont.nim:143); FirstChar range
##   (simplefont.nim:146); width no number noted (simplefont.nim:151); too few widths
##   noted (simplefont.nim:153); MissingWidth no number noted (simplefont.nim:190).
## damagedEncoding: range of a whole number (fontparts.nim:92); whole numbers only
##   (fontparts.nim:92); name past the codes (simplefont.nim:94); number past the codes
##   noted (simplefont.nim:91); other element noted (simplefont.nim:100); Differences no
##   list (simplefont.nim:104); Encoding no name (simplefont.nim:115); unknown encoding
##   name (simplefont.nim:120).
## damagedProgram: program that is no stream (fontprogram.nim:80); damaged program
##   caught (fontprogram.nim:57); unsupported program caught (fontprogram.nim:55).
## unreadCharacterTable: table in an unread format (fontprogram.nim:89); damaged cmap
##   noted (fontprogram.nim:114); unread cmap format noted (fontprogram.nim:118);
##   character table fault noted (simplefont.nim:210).
## unknownKind: unknown kind is a guess (simplefont.nim:70); unknown kind noted
##   (font.nim:53).
## noFont: font is a dictionary (font.nim:63).
## fontLimits: entry budget (fontparts.nim:46); negative glyph limit
##   (fontprogram.nim:75).
## largeObjectManyTimes: weight of a followed object (fontparts.nim:75).
## mapsInACircle: map in a circle (charmaps.nim:35).
## mapsWithoutEnd: length of a chain of maps (charmaps.nim:36).

import std/[assertions, math, options, strutils]
import nimPDFio/[limits, objects, parser, reader]
import nimPDFio/text/font
import ./fuzz/[fdocpages, ftextfont]
from ./fuzz/ffontsfnt import
  FontTable, be16, be32, cmapSegments, cmapTable, fontFile, postTable, requiredTables

# Files and programs

func streamOf(data: string, entries = ""): string =
  "<</Length " & $data.len & entries & ">>stream\n" & data & "\nendstream"

proc parsed(s: string): PdfObject =
  var pos = 0
  result = parseObject(s.toOpenArrayByte(0, s.high), pos)

proc loaded(
    font: string, others: openArray[string] = [], limits = PdfLimits()
): PdfFont =
  ## Loads the font `font`. The objects `others` are 2 0 R, 3 0 R and so on.
  var r = openPdf(fileOf(@[font] & @others), limits)
  result = r.loadFont(toPdf(PdfRef(num: 1)))

func program(cmaps: openArray[(int, int, string)], glyphs = 47, names = ""): string =
  ## A TrueType program with the given character tables and, with `names`, a post table.
  var tables = requiredTables()
  for table in tables.mitems:
    if table.tag == "maxp":
      table.bytes = be32(0x10000) & be16(glyphs)
  if cmaps.len > 0:
    var subtables: seq[tuple[platform, encoding: int, bytes: string]] = @[]
    for (platform, encoding, bytes) in cmaps:
      subtables.add (platform, encoding, bytes)
    tables.add (tag: "cmap", bytes: cmapTable(subtables))
  if names.len > 0:
    tables.add (tag: "post", bytes: postTable(0x20000, names))
  result = fontFile(tables)

func run(first: int, glyphs: varargs[int]): string =
  ## A character table: codes from `first` on have these glyphs.
  be16(6, 10 + 2 * glyphs.len, 0, first, glyphs.len) & be16(glyphs)

func ownNames(names: varargs[string]): string =
  ## The names of glyphs 0, 1 and so on for a post table.
  result = be16(names.len)
  for i in 0 ..< names.len:
    result.add be16(258 + i)
  for name in names:
    result.add char(name.len) & name

func toUnicode(space, entries: string): string =
  streamOf(
    "begincmap 1 begincodespacerange " & space & " endcodespacerange " & entries &
      " endcmap"
  )

# Questions

func byteCode(code: int): CmapCode =
  CmapCode(value: uint32(code), size: 1, valid: true)

func near(a, b: float64): bool =
  abs(a - b) < 1e-9

template says(font: PdfFont, at: int, what: string, origin: TextSource) =
  block:
    let answer = font.text(byteCode(at))
    doAssert answer.text == what and answer.source == origin, $answer

template draws(font: PdfFont, at, glyphNumber: int) =
  block:
    let answer = font.glyph(byteCode(at))
    doAssert answer == CodeGlyph(number: glyphNumber, status: gsFound), $answer

template lacks(font: PdfFont, at: int, why: GlyphStatus) =
  block:
    let answer = font.glyph(byteCode(at))
    doAssert answer == CodeGlyph(number: 0, status: why), $answer

template wide(font: PdfFont, at: int, em: float64) =
  block:
    let answer = font.width(byteCode(at))
    doAssert near(answer, em), $answer

template lacksParts(font: PdfFont, parts: set[FontPart]) =
  doAssert font.missing == parts, $font.missing

template limited(name: string, body: untyped) =
  block:
    try:
      body
      doAssert false, "expected the limit " & name
    except PdfLimitError as error:
      doAssert error.limit == name, error.limit

const
  # Codes 65 to 67 are A, eacute and Omega; the characters U+0041, U+00E9 and U+03A9.
  Letters = "/Encoding<</BaseEncoding/WinAnsiEncoding/Differences[66/eacute/Omega]>>"
  Widths = "/FirstChar 65/LastChar 67/Widths[500 600 700.5]"

func trueType(entries: string, flags = 32, file = "/FontFile2 2 0 R"): string =
  "<</Type/Font/Subtype/TrueType/BaseFont/ABCDEF+Map" & entries &
    "/FontDescriptor<</Flags " & $flags & "/MissingWidth 250" & file & ">>>>"

# The parts of a string

block codesOfAString:
  let font = loaded("<</Subtype/Type1/BaseFont/Helvetica>>")
  let text = "A\xFF\0"
  var pos = 0
  var values: seq[uint32] = @[]
  while pos < text.len:
    let code = font.nextCode(text.toOpenArrayByte(0, text.high), pos)
    doAssert code.size == 1 and code.valid
    values.add code.value
    pos += code.size
  doAssert values == @[65'u32, 255, 0]
  for past in [3, 4, -1, int.high]:
    doAssert font.nextCode(text.toOpenArrayByte(0, text.high), past).size == 0

block codesOfAnotherFont:
  let font = loaded("<</Subtype/Type1/BaseFont/Helvetica>>")
  for code in [CmapCode(), CmapCode(value: 65, size: 2), CmapCode(value: 321, size: 1)]:
    doAssert font.text(code) == CodeText() and font.width(code) == 0
    doAssert font.glyph(code) == CodeGlyph()

# Type 1 and MMType1

block standardFont:
  let font = loaded("<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>")
  doAssert font.kind == ftType1 and font.name == "Helvetica" and not font.embedded
  font.says(65, "A", tsEncoding)
  font.says(39, "\u2019", tsEncoding) # StandardEncoding has the curved quote here
  font.says(7, "", tsNone)
  font.wide(65, 0.667)
  font.wide(7, 0)
  font.lacks(65, gsNotEmbedded)
  font.lacksParts({fpProgram})

block standardSymbolFonts:
  let symbol = loaded("<</Subtype/Type1/BaseFont/Symbol>>")
  symbol.says(97, "\u03B1", tsEncoding)
  symbol.wide(97, 0.631)
  symbol.lacksParts({fpProgram})
  let dingbats = loaded("<</Subtype/Type1/BaseFont/ZapfDingbats>>")
  dingbats.says(33, "\u2701", tsEncoding)
  dingbats.wide(33, 0.974)
  # A name that only the list of this font knows.
  let changed =
    loaded("<</Subtype/Type1/BaseFont/ZapfDingbats/Encoding<</Differences[65/a1]>>>>")
  changed.says(65, "\u2701", tsEncoding)

block nameLikeAStandardFont:
  # Its metrics are used, but the file should have given them.
  let font =
    loaded("<</Subtype/TrueType/BaseFont/Arial,Bold/Encoding/WinAnsiEncoding>>")
  font.wide(65, 0.722)
  font.lacksParts({fpProgram, fpWidths})

block widthsBeforeMetrics:
  let font = loaded(
    "<</Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding" & Widths &
      "/FontDescriptor<</Flags 32/MissingWidth 123>>>>"
  )
  font.wide(65, 0.5)
  font.wide(67, 0.7005)
  font.wide(68, 0.722) # the metrics
  font.wide(7, 0.123) # neither
  font.lacksParts({fpProgram})

block type1Program:
  # Its text and widths are there although the program is not read.
  let font = loaded(
    "<</Subtype/MMType1/BaseFont/Map_367" & Letters & Widths &
      "/FontDescriptor<</Flags 32/FontFile 2 0 R>>>>",
    [streamOf("%!PS-AdobeFont")],
  )
  doAssert font.kind == ftMmType1 and font.embedded
  font.says(66, "é", tsEncoding)
  font.wide(66, 0.6)
  font.lacks(66, gsUnsupported)
  font.lacksParts({fpProgram})

block type1OwnEncoding:
  # The program has an encoding of its own, so that the standard one is a guess.
  func entries(flags: int): string =
    "<</Subtype/Type1/BaseFont/Map/FontDescriptor<</FontFile3 2 0 R/Flags " & $flags &
      ">>/Encoding<</Differences[66/eacute]>>" & Widths & ">>"

  let latin = loaded(entries(32), [streamOf("\1\0", "/Subtype/Type1C")])
  latin.says(65, "A", tsGuessed)
  latin.says(66, "é", tsEncoding)
  latin.lacks(65, gsUnsupported)
  let symbolic = loaded(entries(4), [streamOf("\1\0", "/Subtype/Type1C")])
  symbolic.says(65, "", tsNone)
  symbolic.says(66, "é", tsEncoding)
  let arial = loaded(entries(4).replace("/Map", "/ArialMT"), [streamOf("\1\0")])
  arial.says(65, "", tsNone)

# TrueType with names

block nonsymbolicTrueType:
  let font =
    loaded(trueType(Letters & Widths), [streamOf(program([(3, 1, run(0x41, 9))]))])
  doAssert font.kind == ftTrueType and font.embedded and font.name == "ABCDEF+Map"
  font.draws(65, 9)
  font.lacks(66, gsNoGlyph)
  font.says(65, "A", tsEncoding)
  font.says(66, "é", tsEncoding)
  font.says(67, "\u2126", tsEncoding) # the glyph list has the ohm sign for Omega
  font.wide(65, 0.5)
  font.wide(68, 0.25)
  font.lacksParts({})

block macTableByName:
  # Mac OS has eacute at 0x8E, and Omega, which the encoding of PDF leaves out, at 0xBD.
  let font =
    loaded(trueType(Letters & Widths), [streamOf(program([(1, 0, run(0x41, 5))]))])
  font.draws(65, 5)
  let high = loaded(
    trueType(Letters & Widths),
    [streamOf(program([(1, 0, run(0x8E, @[6] & newSeq[int](46) & @[7]))]))],
  )
  high.draws(66, 6)
  high.draws(67, 7)
  high.lacks(142, gsNoGlyph) # 0x8E is Zcaron in this encoding, not eacute

block oneCharacterForOneGlyph:
  # The parts of a name must not pass for the whole.
  let font = loaded(
    trueType("/Encoding<</Differences[65/A_nosuch/A_B/A.alt]>>" & Widths),
    [streamOf(program([(3, 1, run(0x41, 9, 10))]))],
  )
  font.lacks(65, gsNoGlyph)
  font.lacks(66, gsNoGlyph)
  font.draws(67, 9)
  font.says(65, "A", tsGuessed)
  font.says(66, "AB", tsEncoding)

block unicodeTableFirst:
  let tables = [(1, 0, run(0x41, 5)), (3, 1, run(0x41, 9))]
  loaded(trueType(Letters & Widths), [streamOf(program(tables))]).draws(65, 9)

block namesInTheProgram:
  let names = ownNames(".notdef", "A", "eacute", "cedar")
  let font = loaded(
    trueType(
      "/Encoding<</BaseEncoding/WinAnsiEncoding/Differences[66/eacute/cedar/.notdef]>>" &
        Widths
    ),
    [streamOf(program([], names = names))],
  )
  font.draws(66, 2)
  font.draws(67, 3)
  font.says(67, "", tsNone) # a name that means no character
  font.lacks(68, gsNoGlyph)

block symbolTableUnderAWrongFlag:
  let font =
    loaded(trueType(Letters & Widths), [streamOf(program([(3, 0, run(0xF041, 8, 9))]))])
  font.draws(65, 8)
  font.draws(66, 9)
  # Beside a Unicode table the symbols say nothing about a name that it lacks.
  let both = [(3, 0, run(0xF041, 8, 9)), (3, 1, run(0x41, 5))]
  loaded(trueType(Letters & Widths), [streamOf(program(both))]).lacks(66, gsNoGlyph)

block macBytesNeedNoName:
  # 0x80 is Euro here. The Mac table has Adieresis at that byte, which must not be drawn.
  let font = loaded(
    trueType("/Encoding/WinAnsiEncoding" & Widths),
    [streamOf(program([(1, 0, run(0x80, 5))]))],
  )
  font.lacks(128, gsNoGlyph)
  font.draws(196, 5)

# Symbolic TrueType

block symbolTable:
  for page in [0, 0xF000, 0xF100, 0xF200]:
    let font = loaded(
      trueType(Widths, flags = 4),
      [
        streamOf(
          program(
            [(3, 0, run(page + 0x41, 2, 1, 3)), (1, 0, run(0x41, 7, 7, 7, 7))],
            names = ownNames(".notdef", "eacute", "A", "x1"),
          )
        )
      ],
    )
    font.draws(65, 2)
    font.draws(66, 1)
    font.draws(68, 7) # only the Mac table has it
    font.says(65, "A", tsEncoding) # the names of the program
    font.says(66, "é", tsEncoding)
    font.says(67, "", tsNone)
    font.lacksParts({})

block symbolicTextFromUnicodeTable:
  # Glyph 2 has the characters B and b, so that its text is unknown. The no-break space
  # does not count beside the space.
  let unicode =
    [(3, 0, run(1, 1, 2, 3, 4)), (0, 3, run(0x41, 1, 2)), (3, 1, cmapSegments())]
  let font = loaded(trueType(Widths, flags = 4), [streamOf(program(unicode[0 .. 1]))])
  font.draws(1, 1)
  font.says(1, "A", tsGuessed)
  font.says(3, "", tsNone)
  font.says(65, "", tsNone) # the codes are the font's own, so that 65 need not be A
  var shared = newSeq[int](0x81)
  shared[0] = 3 # U+0020
  shared[0x22] = 2 # U+0042
  shared[0x42] = 2 # U+0062
  shared[0x80] = 3 # U+00A0
  let other = loaded(
    trueType(Widths, flags = 4),
    [streamOf(program([unicode[0], (3, 1, run(0x20, shared))]))],
  )
  other.says(2, "", tsNone)
  other.says(3, " ", tsGuessed)
  # A private character is no text.
  let private = [unicode[0], (3, 1, run(0xE041, 1))]
  loaded(trueType(Widths, flags = 4), [streamOf(program(private))]).says(1, "", tsNone)

block symbolicWithEncoding:
  # The encoding names the text. The symbol table gives the glyph, else the names do.
  let symbols = [(3, 0, run(0xF041, 8)), (3, 1, run(0x41, 9, 10))]
  let font = loaded(
    trueType("/Encoding/WinAnsiEncoding" & Widths, flags = 4),
    [streamOf(program(symbols))],
  )
  font.draws(65, 8)
  font.draws(66, 10)
  font.says(65, "A", tsEncoding)

block symbolicWithoutCodes:
  # Nothing but a Unicode table: the characters of Windows are the only way in.
  let font =
    loaded(trueType(Widths, flags = 4), [streamOf(program([(3, 1, run(0x41, 9))]))])
  font.draws(65, 9)
  font.says(65, "A", tsGuessed)

block noFlags:
  # The program tells whether it is symbolic when the flags do not.
  let dict =
    "<</Subtype/TrueType/BaseFont/Map" & Widths & "/FontDescriptor<</FontFile2 2 0 R>>>>"
  let font = loaded(dict, [streamOf(program([(3, 0, run(0xF041, 8))]))])
  font.draws(65, 8)
  font.says(65, "", tsNone)

block notEmbedded:
  # Only a name, widths and flags, as whole files of maps have them.
  let latin = loaded(trueType("/Encoding/WinAnsiEncoding" & Widths, file = ""))
  latin.says(128, "€", tsEncoding)
  latin.wide(65, 0.5)
  latin.lacks(65, gsNotEmbedded)
  latin.lacksParts({fpProgram})
  let bare = loaded(trueType(Widths, file = ""))
  bare.says(65, "A", tsEncoding)
  let symbols = loaded(trueType(Widths, flags = 4, file = ""))
  symbols.says(65, "", tsNone)
  symbols.wide(65, 0.5)
  symbols.lacksParts({fpProgram, fpEncoding})
  let arial = loaded(
    "<</Subtype/TrueType/BaseFont/Arial" & Widths & "/FontDescriptor<</Flags 4>>>>"
  )
  arial.says(65, "A", tsGuessed)
  arial.lacksParts({fpProgram, fpEncoding})

# Type 3

block type3:
  let font = loaded(
    "<</Subtype/Type3/FontMatrix[.01 0 0 .01 0 0]/CharProcs<</A 2 0 R>>" &
      "/Encoding<</Differences[65/A/odd]>>/FirstChar 65/LastChar 66/Widths[50 60]>>",
    [streamOf("0 0 m")],
  )
  doAssert font.kind == ftType3 and font.embedded and font.name == ""
  font.says(65, "A", tsEncoding)
  font.says(66, "", tsNone)
  font.says(67, "", tsNone)
  font.wide(65, 0.5)
  font.wide(67, 0)
  font.lacks(65, gsUnsupported)
  font.lacksParts({fpProgram})
  let bare = loaded("<</Subtype/Type3/Widths[500]/FirstChar 65>>")
  bare.wide(65, 0.5)
  bare.lacksParts({fpProgram, fpEncoding, fpWidths})
  for matrix in ["[]", "[.01]", "[/x 0 0 0 0 0]", "7"]:
    let damaged = loaded(
      "<</Subtype/Type3/CharProcs<<>>/Encoding<<>>/FirstChar 65/Widths[500]/FontMatrix " &
        matrix & ">>"
    )
    damaged.wide(65, 0.5)
    damaged.lacksParts({fpProgram, fpWidths})

# /ToUnicode

block twoByteEntriesForOneByteCodes:
  for space in ["<00> <FF>", "<0000> <FFFF>"]:
    for entries in [
      "1 beginbfrange <0041> <0043> <0391> endbfrange",
      "1 beginbfrange <41> <43> <0391> endbfrange",
    ]:
      let font = loaded(
        trueType(Letters & Widths & "/ToUnicode 3 0 R"),
        [streamOf(program([(3, 1, run(0x41, 9))])), toUnicode(space, entries)],
      )
      font.says(65, "\u0391", tsToUnicode)
      font.says(67, "\u0393", tsToUnicode)
      font.says(68, "D", tsEncoding) # the map has no entry
      font.draws(65, 9)
      font.lacksParts({})

block severalCharacters:
  let font = loaded(
    trueType(Widths & "/ToUnicode 2 0 R", file = ""),
    [toUnicode("<00> <FF>", "2 beginbfchar <41> <00660069> <42> <> endbfchar")],
  )
  font.says(65, "fi", tsToUnicode)
  font.says(66, "B", tsEncoding) # an empty text says nothing

# Damage in one part leaves the others

block damagedToUnicode:
  let file = streamOf(program([(3, 1, run(0x41, 9))]))
  for (value, others) in {
    "3 0 R": "no map at all", "3 0 R": "", "/Identity-H": "", "7": "", "9 0 R": ""
  }:
    let font = loaded(
      trueType(Letters & Widths & "/ToUnicode " & value), [file, streamOf(others)]
    )
    font.says(65, "A", tsEncoding)
    font.wide(65, 0.5)
    font.draws(65, 9)
    font.lacksParts({fpToUnicode})
  # What is left of a cut map is used.
  let cut = loaded(
    trueType(Letters & Widths & "/ToUnicode 3 0 R"),
    [file, streamOf("begincmap 2 beginbfchar <41> <0391> <42> <03")],
  )
  cut.says(65, "\u0391", tsToUnicode)
  cut.says(66, "é", tsEncoding)
  cut.lacksParts({fpToUnicode})
  let packed = loaded(
    trueType(Letters & Widths & "/ToUnicode 3 0 R"),
    [file, streamOf("begincmap", "/Filter/LZWDecode")],
  )
  packed.says(65, "A", tsEncoding)
  packed.lacksParts({fpToUnicode})

block damagedWidths:
  let file = streamOf(program([(3, 1, run(0x41, 9, 10))]))
  for (entries, first, second) in [
    ("/FirstChar 65/LastChar 67/Widths[500 600]", 0.5, 0.6),
    ("/FirstChar 65/LastChar 66/Widths[/x 600]", 0.25, 0.6),
    ("/FirstChar 65/LastChar 66/Widths[500 9 0 R]", 0.5, 0.25),
    ("/LastChar 66/Widths[500 600]", 0.25, 0.25),
    ("/FirstChar(A)/LastChar 66/Widths[500 600]", 0.25, 0.25),
    ("/FirstChar -9223372036854775808/Widths[500 600]", 0.25, 0.25),
    ("/FirstChar 9223372036854775807/Widths[500 600]", 0.25, 0.25),
    ("/FirstChar 65/LastChar 66/Widths 500", 0.25, 0.25),
    ("", 0.25, 0.25),
  ]:
    let font = loaded(trueType(Letters & entries), [file])
    font.wide(65, first)
    font.wide(66, second)
    font.says(65, "A", tsEncoding)
    font.draws(65, 9)
    font.lacksParts({fpWidths})
  let unplaced = loaded(trueType("/FirstChar(A)/Widths[500 600]"), [file])
  for code in 0 .. 255:
    unplaced.wide(code, 0.25)
  # Without /FirstChar the first width is for code 0.
  loaded(trueType("/LastChar 1/Widths[500 600]"), [file]).wide(1, 0.6)
  let missing = loaded(
    "<</Subtype/TrueType/BaseFont/Map/Encoding/WinAnsiEncoding" & Widths &
      "/FontDescriptor<</Flags 32/MissingWidth/x/FontFile2 2 0 R>>>>",
    [file],
  )
  missing.wide(68, 0)
  missing.lacksParts({fpWidths})

block widthsByReference:
  let font = loaded(
    trueType("/FirstChar 3 0 R/LastChar 66/Widths 4 0 R"),
    [streamOf(program([])), "65.0", "[500 5 0 R]", "600"],
  )
  font.wide(66, 0.6)
  font.lacksParts({})

block damagedEncoding:
  let file = streamOf(program([(3, 1, run(0x41, 9, 10, 11))]))
  for (encoding, text) in {
    "/NoSuchEncoding": "A",
    "7": "A",
    "<</BaseEncoding/Odd>>": "A",
    "<</Differences 7>>": "A",
    "<</Differences[/B 65/C]>>": "C",
    "<</Differences[256/B 65/C]>>": "C",
    "<</Differences[-1/B 65/C]>>": "C",
    "<</Differences[256 65/C]>>": "C",
    "<</Differences[64(x)/C]>>": "C",
    "<</Differences[255/x/B 65/C]>>": "C",
    "<</Differences[1.5/B 65/C]>>": "C",
  }:
    let font = loaded(trueType(Widths & "/Encoding" & " " & encoding), [file])
    font.says(65, text, tsEncoding)
    font.draws(65, if text == "A": 9 else: 11)
    font.says(0, "", tsNone)
    font.wide(65, 0.5)
    font.lacksParts({fpEncoding})

block encodingByReference:
  let font = loaded(
    trueType(Widths & "/Encoding 2 0 R", file = ""),
    [
      "<</BaseEncoding 3 0 R/Differences 4 0 R>>", "/MacRomanEncoding", "[5 0 R/B]",
      "65",
    ],
  )
  font.says(65, "B", tsEncoding)
  font.says(0x8E, "é", tsEncoding)

block damagedProgram:
  for (file, why) in {
    streamOf("not a font"): gsDamaged,
    streamOf(""): gsDamaged,
    streamOf(program([])[0 .. 60]): gsDamaged,
    streamOf("wOFF" & program([])): gsUnsupported,
    streamOf(program([]), "/Filter/LZWDecode"): gsDamaged,
    "(no stream)": gsDamaged,
    "null": gsNotEmbedded,
  }:
    let font = loaded(trueType(Letters & Widths), [file])
    font.lacks(65, why)
    font.says(65, "A", tsEncoding)
    font.wide(65, 0.5)
    font.lacksParts({fpProgram})
    doAssert font.embedded == (why != gsNotEmbedded)

block unreadCharacterTable:
  # Format 2 is not read. The other table still is.
  let tables = [(3, 0, be16(2, 6, 0)), (1, 0, run(0x41, 7))]
  let font = loaded(trueType(Widths, flags = 4), [streamOf(program(tables))])
  font.draws(65, 7)
  font.lacksParts({fpProgram})
  # A table that leads past the font's glyphs.
  let past =
    loaded(trueType(Widths, flags = 4), [streamOf(program([(1, 0, run(0x41, 7, 99))]))])
  past.draws(65, 7)
  past.lacks(66, gsNoGlyph)
  past.lacksParts({fpProgram})

block openTypeFile:
  let dict = trueType(Letters & Widths, file = "/FontFile3 2 0 R")
  let file = program([(3, 1, run(0x41, 9))])
  loaded(dict, [streamOf(file, "/Subtype/OpenType")]).draws(65, 9)
  loaded(dict, [streamOf(file, "/Subtype/Type1C")]).lacks(65, gsUnsupported)

block unknownKind:
  let file = streamOf(program([(3, 1, run(0x41, 9))]))
  let font = loaded(
    "<</BaseFont/Map/FontDescriptor<</Flags 32/FontFile2 2 0 R>>" & Widths & ">>",
    [file],
  )
  doAssert font.kind == ftTrueType
  font.draws(65, 9)
  font.lacksParts({fpSubtype})
  let empty = loaded("<<>>")
  doAssert empty.kind == ftType1 and empty.name == ""
  empty.says(65, "A", tsGuessed)
  empty.lacksParts({fpSubtype, fpProgram, fpWidths, fpEncoding})
  doAssert loaded("<</CharProcs<<>>>>").kind == ftType3

block nameOfTheDescriptor:
  doAssert loaded("<</Subtype/Type1/FontDescriptor<</FontName/Map>>>>").name == "Map"

block noFont:
  for value in ["null", "[]", "7", "9 0 R", "2 0 R"]:
    try:
      discard loaded(value, ["1 0 R"])
      doAssert false, value
    except PdfValueError:
      discard

block givenAsADictionary:
  var r = openPdf(fileOf(["null"]))
  let font = r.loadFont(parsed("<</Subtype/Type1/BaseFont/Courier>>"))
  font.wide(65, 0.6)

# Limits

block fontLimits:
  let file = streamOf(program([(3, 1, run(0x41, 9))]))
  let map = toUnicode("<00> <FF>", "2 beginbfchar <41> <0041> <42> <0042> endbfchar")
  let dict = trueType(Widths & "/Encoding<</Differences[65/A/B]>>/ToUnicode 3 0 R")
  discard loaded(
    dict,
    [file, map],
    PdfLimits(maxGlyphs: 47, maxFontEntries: 3, maxCmapEntries: 3, maxCmapTextBytes: 2),
  )
  limited("maxGlyphs"):
    discard loaded(dict, [file, map], PdfLimits(maxGlyphs: 46))
  limited("maxGlyphs"):
    discard loaded(dict, [file, map], PdfLimits(maxGlyphs: -1))
  limited("maxFontEntries"):
    discard loaded(dict, [file, map], PdfLimits(maxFontEntries: 2))
  limited("maxCmapEntries"):
    discard loaded(dict, [file, map], PdfLimits(maxCmapEntries: 2))
  limited("maxCmapTextBytes"):
    discard loaded(dict, [file, map], PdfLimits(maxCmapTextBytes: 1))

block largeObjectManyTimes:
  # Each reference would copy the whole object: 20,000 times 200,000 numbers.
  let large = "[" & "0 ".repeat(200_000) & "]"
  let many = "[" & "3 0 R ".repeat(20_000) & "]"
  limited("maxFontEntries"):
    discard loaded(
      trueType(Widths & "/Encoding<</Differences 2 0 R>>", file = ""), [many, large]
    )

block mapsInACircle:
  let map = "begincmap 1 beginbfchar <41> <0391> endbfchar endcmap"
  let font = loaded(
    trueType(Widths & "/ToUnicode 2 0 R", file = ""),
    [streamOf(map, "/UseCMap 3 0 R"), streamOf(map, "/UseCMap 2 0 R")],
  )
  font.says(65, "\u0391", tsToUnicode)
  font.lacksParts({fpProgram, fpToUnicode})

block mapOnAnotherMap:
  let parent = toUnicode("<00> <FF>", "1 beginbfchar <42> <0392> endbfchar")
  let map = "begincmap 1 beginbfchar <41> <0391> endbfchar endcmap"
  let font = loaded(
    trueType(Widths & "/ToUnicode 2 0 R", file = ""),
    [streamOf(map, "/UseCMap 3 0 R"), parent],
  )
  font.says(65, "\u0391", tsToUnicode)
  font.says(66, "\u0392", tsToUnicode)
  font.lacksParts({fpProgram})

block mapsWithoutEnd:
  # Four maps, each on the next one.
  let map = "begincmap 1 beginbfchar <41> <0391> endbfchar endcmap"
  var maps: seq[string] = @[]
  for next in 3 .. 5:
    maps.add streamOf(map, "/UseCMap " & $next & " 0 R")
  maps.add toUnicode("<00> <FF>", "")
  let dict = trueType(Widths & "/ToUnicode 2 0 R", file = "")
  loaded(dict, maps, PdfLimits(maxReferenceHops: 4)).says(65, "\u0391", tsToUnicode)
  limited("maxReferenceHops"):
    discard loaded(dict, maps, PdfLimits(maxReferenceHops: 3))

block nothingAllocated:
  let font =
    loaded(trueType(Letters & Widths), [streamOf(program([(3, 1, run(0x41, 9))]))])
  var sum = 0.0
  let start = getAllocStats()
  for code in 0 .. 255:
    sum += font.width(byteCode(code)) + float(font.glyph(byteCode(code)).number)
  let asked = getAllocStats()
  doAssert asked == start and sum > 0, "a width or a glyph allocated memory"
  # The counter runs only with the define in this file's .nims.
  discard newSeq[int](int(sum))
  doAssert getAllocStats() != asked, "allocations are not counted"

block fuzzTwin:
  for seed in fontSeeds():
    checkFonts(seed)
    for stop in countup(0, seed.len, 7):
      checkFonts(seed[0 ..< stop])
    for at in countup(0, seed.high, 5):
      var damaged = seed
      damaged[at] = char(ord(damaged[at]) xor 0x15)
      checkFonts(damaged)
