## Checks what fonts say about the codes of a text, with font dictionaries typed in here and
## font programs built byte by byte. Before the module existed, importing it failed.
##
## Guards, each removed alone, under the block that failed first without it:
## codesOfAString: position in the string (font.nim:155).
## codesOfAnotherFont: size of a code (font.nim:147); value of a code (font.nim:147).
## nameLikeAStandardFont: Widths no list or absent (simplefont.nim:154).
## type1OwnEncoding: OpenType only (fontprogram.nim:79); own encoding is a guess
##   (simplefont.nim:67); embedded font named like a standard one (simplefont.nim:73).
## macTableByName: Mac byte only without a name (fontprogram.nim:194).
## oneCharacterForOneGlyph: whole name known (fontprogram.nim:141); one character a name
##   (fontprogram.nim:143); part of a name is a guess (simplefont.nim:220).
## symbolTableUnderAWrongFlag: symbol table by code only without Unicode
##   (fontprogram.nim:190).
## symbolicTextFromUnicodeTable: private characters (fontprogram.nim:217); no-break
##   space (fontprogram.nim:217); shared glyph (fontprogram.nim:223); codes of its own
##   (simplefont.nim:71).
## notEmbedded: guessed encoding noted (simplefont.nim:122).
## trueTypeWithoutEncoding: Windows when a nonsymbolic TrueType names none
##   (simplefont.nim:64); only when the file names none (simplefont.nim:121); that reading
##   is not stated (simplefont.nim:65); the program does not state it (simplefont.nim:263).
## widthsBeforeMetrics: metrics only when /Widths is absent (simplefont.nim:194).
## type3: size of FontMatrix (simplefont.nim:161); scale is a number
##   (simplefont.nim:163).
## damagedToUnicode: unreadable stream (fontparts.nim:126); damaged map caught
##   (charmaps.nim:18); ToUnicode is a stream (charmaps.nim:69); unsound map noted
##   (charmaps.nim:71); missing map noted (charmaps.nim:71).
## damagedWidths: FirstChar range noted (simplefont.nim:142); FirstChar range
##   (simplefont.nim:145); width no number noted (simplefont.nim:150); too few widths
##   noted (simplefont.nim:152); MissingWidth no number noted (simplefont.nim:190).
## damagedEncoding: range of a whole number (fontparts.nim:102); whole numbers only
##   (fontparts.nim:102); name past the codes (simplefont.nim:92); number past the codes
##   noted (simplefont.nim:89); other element noted (simplefont.nim:98); Differences no
##   list (simplefont.nim:102); Encoding no name (simplefont.nim:113); unknown encoding
##   name (simplefont.nim:118).
## damagedProgram: program that is no stream (fontprogram.nim:89); damaged program
##   caught (fontprogram.nim:66); unsupported program caught (fontprogram.nim:64).
## unreadCharacterTable: table in an unread format (fontprogram.nim:98); damaged cmap
##   noted (fontprogram.nim:123); unread cmap format noted (fontprogram.nim:127);
##   character table fault noted (simplefont.nim:210).
## unknownKind: unknown kind is a guess (simplefont.nim:68); unknown kind noted
##   (font.nim:64); simple kinds before DescendantFonts (font.nim:73).
## noFont: font is a dictionary (font.nim:133).
## fontLimits: entry budget (fontparts.nim:56); negative glyph limit
##   (fontprogram.nim:84).
## largeObjectManyTimes: weight of a followed object (fontparts.nim:85).
## mapsInACircle: map in a circle (charmaps.nim:35).
## mapsWithoutEnd: length of a chain of maps (charmaps.nim:36).
## identity: glyphs of the font (compositefont.nim:177); glyph 0
##   (compositefont.nim:177); glyph with a character (compositefont.nim:186); unique
##   character (compositefont.nim:187); CID past a run (cidvalues.nim:128).
## widthsOfCids: CID before the first (cidvalues.nim:127).
## damagedWidthsOfCids: DW no number noted (compositefont.nim:60); DW2 of two
##   (compositefont.nim:66); DW2 numbers (compositefont.nim:69); DW2 no list noted
##   (compositefont.nim:74); room for N numbers (cidvalues.nim:39); all N numbers
##   (cidvalues.nim:47); last CID in a list (cidvalues.nim:61); unusable value noted
##   (cidvalues.nim:63); range without an end (cidvalues.nim:71); range without values
##   (cidvalues.nim:71); odd range noted (cidvalues.nim:73); range up to the last CID
##   (cidvalues.nim:75); start of an entry (cidvalues.nim:85); second element there
##   (cidvalues.nim:85); range after damage (cidvalues.nim:91); passed-over element
##   noted (cidvalues.nim:113); W no list noted (cidvalues.nim:118).
## glyphMaps: odd name of a glyph map (compositefont.nim:87); odd name damages the glyphs
##   (compositefont.nim:89); damaged glyph map (compositefont.nim:98); absent program
##   noted (compositefont.nim:113); end of the glyph map (compositefont.nim:173); status
##   of the program (compositefont.nim:166).
## embeddedCmap: damaged encoding noted (compositefont.nim:47).
## predefinedCmaps: predefined map refused (compositefont.nim:40).
## noEncoding: no encoding refused (compositefont.nim:42).
## cffPrograms: CFF shapes (fontprogram.nim:62); cut CFF table (fontprogram.nim:53).
## damagedDescendant: list of descendants not empty (font.nim:78); descendant is a
##   dictionary (font.nim:80); absent descendant noted (font.nim:107); composite font
##   without its kind (font.nim:113).
## compositeLimits: cost of a list (cidvalues.nim:58); range backwards
##   (cidvalues.nim:76); cost of a range (cidvalues.nim:77); cost of an entry
##   (cidvalues.nim:111).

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
  font.wide(68, 0.123) # outside /Widths: MissingWidth, not the metrics
  font.wide(7, 0.123) # neither
  font.lacksParts({fpProgram})
  # One stated width; the other codes take MissingWidth, or 0 when it is absent.
  let one = loaded(
    "<</Subtype/Type1/BaseFont/Helvetica/FirstChar 65/LastChar 65/Widths[600]" &
      "/FontDescriptor<</Flags 32/MissingWidth 100>>>>"
  )
  one.wide(65, 0.6)
  one.wide(68, 0.1)
  one.wide(88, 0.1)
  let none = loaded(
    "<</Subtype/Type1/BaseFont/Helvetica/FirstChar 65/LastChar 65/Widths[600]" &
      "/FontDescriptor<</Flags 32>>>>"
  )
  none.wide(68, 0)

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

block trueTypeWithoutEncoding:
  # No /Encoding: the codes are Windows, and that is a guess from the kind. The program's
  # own names must not make it look stated.
  let names = ownNames(".notdef", "quotesingle", "grave", "eacute", "Euro")
  let font = loaded(trueType(Widths), [streamOf(program([], names = names))])
  font.says(0x27, "\u0027", tsGuessed)
  font.says(0x60, "\u0060", tsGuessed)
  font.says(0xE9, "é", tsGuessed)
  font.says(0x80, "€", tsGuessed)
  font.draws(0x27, 1)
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
  bare.says(65, "A", tsGuessed)
  bare.says(0x27, "\u0027", tsGuessed)
  bare.lacksParts({fpProgram, fpEncoding})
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
  font.says(66, "B", tsGuessed) # an empty ToUnicode entry says nothing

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
  doAssert loaded("<</Subtype/TrueType/DescendantFonts[]>>").kind == ftTrueType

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
  font.lacksParts({fpProgram, fpToUnicode, fpEncoding})

block mapOnAnotherMap:
  let parent = toUnicode("<00> <FF>", "1 beginbfchar <42> <0392> endbfchar")
  let map = "begincmap 1 beginbfchar <41> <0391> endbfchar endcmap"
  let font = loaded(
    trueType(Widths & "/ToUnicode 2 0 R", file = ""),
    [streamOf(map, "/UseCMap 3 0 R"), parent],
  )
  font.says(65, "\u0391", tsToUnicode)
  font.says(66, "\u0392", tsToUnicode)
  font.lacksParts({fpProgram, fpEncoding})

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

# Composite fonts

const TwoBytes = "<0000> <FFFF>"

let Face = [(3, 1, run(0x41, 1, 2))] # A and B, in a font of 47 glyphs

func composite(below: string, entries = "/Encoding/Identity-H"): string =
  ## A Type 0 font above a CIDFontType2 with the program 2 0 R.
  "<</Type/Font/Subtype/Type0/BaseFont/ABCDEF+Map" & entries & "/DescendantFonts[<<" &
    "/Subtype/CIDFontType2/BaseFont/ABCDEF+Map" & below &
    "/FontDescriptor<</Flags 4/FontFile2 2 0 R>>>>]>>"

func pair(cid: int): CmapCode =
  CmapCode(value: uint32(cid), size: 2, valid: true)

template says(font: PdfFont, at: CmapCode, what: string, origin: TextSource) =
  block:
    let answer = font.text(at)
    doAssert answer.text == what and answer.source == origin, $answer

template draws(font: PdfFont, at: CmapCode, glyphNumber: int) =
  block:
    let answer = font.glyph(at)
    doAssert answer == CodeGlyph(number: glyphNumber, status: gsFound), $answer

template lacks(font: PdfFont, at: CmapCode, why: GlyphStatus) =
  block:
    let answer = font.glyph(at)
    doAssert answer == CodeGlyph(number: 0, status: why), $answer

template wide(font: PdfFont, at: CmapCode, em: float64) =
  block:
    let answer = font.width(at)
    doAssert near(answer, em), $answer

template column(font: PdfFont, at: CmapCode, down, x, y: float64) =
  block:
    let answer = font.verticalMetrics(at)
    doAssert near(answer.advance, down) and near(answer.originX, x) and
      near(answer.originY, y), $answer

proc codes(font: PdfFont, text: string): seq[CmapCode] =
  var pos = 0
  while pos < text.len:
    result.add font.nextCode(text.toOpenArrayByte(0, text.high), pos)
    pos += result[^1].size

block identity:
  let face = streamOf(program(Face))
  for encoding in ["/Encoding/Identity-H", "/Encoding 3 0 R"]:
    let font = loaded(composite("/W[1[500 600]]", encoding), [face, "/Identity-H"])
    doAssert font.kind == ftCidType2 and font.embedded and not font.vertical
    doAssert font.name == "ABCDEF+Map"
    doAssert font.codes("\0\1\1\2\3") ==
      @[pair(1), pair(258), CmapCode(value: 3, size: 1)]
    font.draws(pair(1), 1)
    font.lacks(pair(0), gsNoGlyph)
    font.draws(pair(46), 46)
    font.lacks(pair(47), gsNoGlyph) # past the glyphs of the font
    font.wide(pair(2), 0.6)
    font.wide(pair(3), 1) # the default
    font.says(pair(1), "A", tsGuessed) # the Unicode table turned around
    font.says(pair(3), "", tsNone)
    font.says(pair(47), "", tsNone)
    font.lacksParts({})
  doAssert loaded(composite("", "/Encoding/Identity-V"), [face]).vertical

block toUnicodeBeforeTheProgram:
  let map = toUnicode(TwoBytes, "2 beginbfchar <0001> <0391> <02> <0392> endbfchar")
  let font = loaded(
    composite("", "/Encoding/Identity-H/ToUnicode 3 0 R"),
    [streamOf(program(Face)), map],
  )
  font.says(pair(1), "\u0391", tsToUnicode)
  font.says(pair(2), "\u0392", tsToUnicode) # an entry of another length
  let part = toUnicode(TwoBytes, "1 beginbfchar <0001> <0391> endbfchar")
  let half = loaded(
    composite("", "/Encoding/Identity-H/ToUnicode 3 0 R"),
    [streamOf(program(Face)), part],
  )
  half.says(pair(2), "B", tsGuessed)

block widthsOfCids:
  let face = streamOf(program(Face))
  let font = loaded(
    composite("/DW 300/W[1[500 600.5]10 12 700 20[4 0 R]21 21 10 22 5 0 R 3 0 R[1 2]]"),
    [face, "14", "800", "[900]"],
  )
  font.lacksParts({})
  for (cid, em) in {
    0: 0.3,
    1: 0.5,
    2: 0.6005,
    3: 0.3,
    9: 0.3,
    10: 0.7,
    12: 0.7,
    13: 0.3,
    14: 0.001,
    15: 0.002,
    16: 0.3,
    20: 0.8,
    21: 0.01,
    22: 0.9,
    23: 0.3,
    65535: 0.3,
  }:
    font.wide(pair(cid), em)
  # The later of two entries counts, also in the middle of a range.
  let twice = loaded(composite("/W[1 5 500 3[600]4 4 500]"), [face])
  for (cid, em) in {1: 0.5, 2: 0.5, 3: 0.6, 4: 0.5, 5: 0.5, 6: 1.0}:
    twice.wide(pair(cid), em)
  twice.lacksParts({})

block damagedWidthsOfCids:
  let face = streamOf(program(Face))
  for (list, one, seven) in [
    ("/W 7", 1.0, 1.0),
    ("/W[1]", 1.0, 1.0),
    ("/W[1 2]", 1.0, 1.0),
    ("/W[1[500]7]", 0.5, 1.0),
    ("/W[1[500]7 8]", 0.5, 1.0),
    ("/W[/x 1[500]7[600]]", 0.5, 0.6),
    ("/W[7[600]1 2/x 500 1 700 7 7]", 1.0, 0.6), # the rest has lost its places
    ("/W[1 2/x 500 1 700 7[600]]", 1.0, 0.6),
    ("/W[1[/x]7[600]]", 1.0, 0.6),
    ("/W[/x 1 1 500 7[600]]", 1.0, 0.6),
    ("/W[1/x 500 7 7 600]", 1.0, 1.0),
    ("/W[1 1 500 7 2147483647 600]", 0.5, 0.6),
    ("/W[7 1 600 1[500]]", 0.5, 1.0),
    ("/W[7 -1 600 1[500]]", 0.5, 1.0),
    ("/W[1[500]7 99999 600]", 0.5, 0.6),
    ("/W[1[500]65535[500 600]]", 0.5, 1.0),
    ("/W[1[500]65536[500 600]]", 0.5, 1.0),
    ("/W[1 1 500]/DW/x", 0.5, 1.0),
    ("/W[1 1 500]/W2 7", 0.5, 1.0),
    ("/W[1 1 500]/W2[1[1 2]]", 0.5, 1.0),
    ("/W[1 1 500]/DW2[1]", 0.5, 1.0),
    ("/W[1 1 500]/DW2[/x 1]", 0.5, 1.0),
  ]:
    let font = loaded(composite(list), [face])
    font.wide(pair(1), one)
    font.wide(pair(7), seven)
    font.wide(pair(9), if "99999" in list or "2147483647" in list: 0.6 else: 1.0)
    font.column(pair(1), -1, one / 2, 0.88)
    font.draws(pair(1), 1)
    font.says(pair(1), "A", tsGuessed)
    font.lacksParts({fpWidths})

block columns:
  let font = loaded(
    composite(
      "/DW 600/DW2[800 -900]/W2[1[-500 250 700 -400 200 600]5 6 -300 100 500]",
      "/Encoding/Identity-V",
    ),
    [streamOf(program(Face))],
  )
  doAssert font.vertical
  font.column(pair(1), -0.5, 0.25, 0.7)
  font.column(pair(2), -0.4, 0.2, 0.6)
  font.column(pair(6), -0.3, 0.1, 0.5)
  font.column(pair(7), -0.9, 0.3, 0.8)
  font.lacksParts({})
  let simple = loaded("<</Subtype/Type1/BaseFont/Courier>>")
  doAssert not simple.vertical
  doAssert simple.verticalMetrics(byteCode(65)) == VerticalMetrics()

block glyphMaps:
  let face = streamOf(program(Face))
  let map = streamOf("\0\0\0\2\0\1\0\x63\0")
  let font = loaded(composite("/CIDToGIDMap 3 0 R"), [face, map])
  font.draws(pair(1), 2)
  font.says(pair(1), "B", tsGuessed)
  font.draws(pair(2), 1)
  font.lacks(pair(3), gsNoGlyph) # glyph 99 of 47
  font.lacks(pair(4), gsNoGlyph) # the map ends inside its number
  font.lacks(pair(5), gsNoGlyph) # and before this one: a CID is no glyph number
  font.lacksParts({})
  loaded(composite("/CIDToGIDMap/Identity"), [face]).lacksParts({})
  let odd = loaded(composite("/CIDToGIDMap/Identity-H"), [face])
  odd.lacks(pair(1), gsDamaged)
  odd.says(pair(1), "", tsNone)
  odd.lacksParts({fpProgram})
  for damaged in ["7", "9 0 R", "3 0 R"]:
    let other = loaded(
      composite("/W[1[500]]/CIDToGIDMap " & damaged),
      [face, streamOf("\0\0\0\2", "/Filter/LZWDecode")],
    )
    other.lacks(pair(1), gsDamaged)
    other.wide(pair(1), 0.5)
    other.says(pair(1), "", tsNone)
    other.lacksParts({fpProgram})

block embeddedCmap:
  # One byte up to 7F, else two. Code 41 is CID 1, and 8141 on are CIDs 2 and 3.
  let map =
    "begincmap 2 begincodespacerange <00> <7F> <8100> <9FFF> endcodespacerange " &
    "1 begincidchar <41> 1 endcidchar 1 begincidrange <8141> <8142> 2 endcidrange endcmap"
  let face = streamOf(program(Face))
  let font = loaded(
    composite("/DW 100/W[0[250 500 600]]", "/Encoding 3 0 R"), [face, streamOf(map)]
  )
  let codes = font.codes("A\x81\x42B\xFF")
  doAssert codes ==
    @[
      CmapCode(value: 0x41, size: 1, valid: true),
      CmapCode(value: 0x8142, size: 2, valid: true),
      CmapCode(value: 0x42, size: 1, valid: true),
      CmapCode(value: 0xFF, size: 1),
    ]
  font.draws(codes[0], 1)
  font.draws(codes[1], 3)
  font.lacks(codes[2], gsNoGlyph) # no CID, which counts as 0
  font.wide(codes[0], 0.5)
  font.wide(codes[2], 0.25)
  font.says(codes[0], "A", tsGuessed)
  font.lacksParts({})
  doAssert not font.vertical
  # Vertical by the map itself, or by its dictionary.
  let own = streamOf(map.replace("begincmap", "begincmap /WMode 1 def"))
  doAssert loaded(composite("", "/Encoding 3 0 R"), [face, own]).vertical
  let above = streamOf(map, "/WMode 1")
  doAssert loaded(composite("", "/Encoding 3 0 R"), [face, above]).vertical
  # A damaged map still cuts codes.
  let cut = loaded(composite("", "/Encoding 3 0 R"), [face, streamOf(map[0 .. ^9])])
  cut.draws(codes[0], 1)
  cut.lacksParts({fpEncoding})

block cmapOnIdentity:
  let map = "begincmap 1 begincidchar <0041> 1 endcidchar endcmap"
  for (entries, text) in {
    "/UseCMap/Identity-H": map,
    "": map.replace("begincmap", "begincmap /Identity-H usecmap"),
  }:
    let font = loaded(
      composite("", "/Encoding 3 0 R"),
      [streamOf(program(Face)), streamOf(text, entries)],
    )
    font.draws(pair(0x41), 1)
    font.draws(pair(2), 2)
    font.lacksParts({})

block predefinedCmaps:
  let map =
    streamOf("begincmap 1 begincidchar <41> 1 endcidchar endcmap", "/UseCMap/GBK-EUC-H")
  for encoding in ["/GBK-EUC-H", "3 0 R", "4 0 R"]:
    try:
      discard loaded(
        composite("", "/Encoding " & encoding),
        [streamOf(program(Face)), map, "/GBK-EUC-H"],
      )
      doAssert false, encoding
    except PdfUnsupportedError as error:
      doAssert error.feature == "GBK-EUC-H"
  # What a text map builds on is not needed for the rest of it.
  let font = loaded(
    composite("", "/Encoding/Identity-H/ToUnicode 3 0 R"),
    [
      streamOf(program(Face)),
      streamOf(
        "begincmap 1 beginbfchar <0001> <0391> endbfchar endcmap",
        "/UseCMap/Adobe-GB1-UCS2",
      ),
    ],
  )
  font.says(pair(1), "\u0391", tsToUnicode)
  font.lacksParts({fpToUnicode})

block noEncoding:
  for encoding in ["", "/Encoding 7", "/Encoding 9 0 R", "/Encoding 2 0 R"]:
    try:
      discard loaded(composite("", encoding), [streamOf("nothing")])
      doAssert false, encoding
    except PdfSyntaxError as error:
      doAssert error.offset == -1 and "/Encoding" in error.msg, error.msg

block damagedCompositeProgram:
  for (file, why) in {
    streamOf("not a font"): gsDamaged,
    "null": gsNotEmbedded,
    streamOf(program(Face).replace("hmtx", "CFF ")): gsDamaged,
  }:
    let font = loaded(composite("/W[1[500]]/CIDToGIDMap 7"), [file])
    font.lacks(pair(1), why)
    font.wide(pair(1), 0.5)
    font.says(pair(1), "", tsNone)
    font.lacksParts({fpProgram})
    doAssert font.embedded == (why != gsNotEmbedded)

block cffPrograms:
  # A CFF program in a file with tables: its glyph numbers are not told.
  let wrapped = streamOf(
    fontFile(requiredTables() & (tag: "CFF ", bytes: "\1\0\4\1"), version = "OTTO"),
    "/Subtype/OpenType",
  )
  let cut = streamOf(
    fontFile(requiredTables() & (tag: "CFF ", bytes: "\1\0\4\1"), "OTTO")[0 .. ^2],
    "/Subtype/OpenType",
  )
  for file in [wrapped, cut, streamOf("\1\0\4\1", "/Subtype/CIDFontType0C")]:
    let font = loaded(
      composite("/W[1[500]]").replace("Type2", "Type0").replace("File2", "File3"),
      [file],
    )
    doAssert font.kind == ftCidType0 and font.embedded
    font.lacks(pair(1), gsUnsupported)
    font.wide(pair(1), 0.5)
    font.lacksParts({fpProgram})

block damagedDescendant:
  let map = toUnicode(TwoBytes, "1 beginbfchar <0001> <0391> endbfchar")
  for descendant in [
    "", "/DescendantFonts[]", "/DescendantFonts[7]", "/DescendantFonts 7"
  ]:
    let font = loaded(
      "<</Subtype/Type0/Encoding/Identity-H/ToUnicode 2 0 R" & descendant & ">>", [map]
    )
    doAssert font.kind == ftCidType2 and font.name == ""
    font.says(pair(1), "\u0391", tsToUnicode)
    font.wide(pair(1), 1)
    font.lacksParts({fpSubtype, fpProgram, fpWidths})
  # The descendant without its array, and a font that does not say what it is.
  let font = loaded(
    "<</Encoding/Identity-H/DescendantFonts 3 0 R>>",
    [
      streamOf(program(Face)),
      "<</Subtype/CIDFontType2/BaseFont/Below/W[1[500]]" &
        "/FontDescriptor<</FontFile2 2 0 R>>>>",
    ],
  )
  doAssert font.name == "Below"
  font.draws(pair(1), 1)
  font.wide(pair(1), 0.5)
  font.lacksParts({fpSubtype})

block compositeLimits:
  let face = streamOf(program(Face))
  proc load(lists: string, entries: int) =
    discard
      loaded(composite(lists), [face, "[1 2 3]"], PdfLimits(maxFontEntries: entries))

  # One for the start of an entry, and one for each CID or element.
  for (lists, cost) in {
    "/W[1 10 500]": 11,
    "/W[1[1 2 3]]": 4,
    "/W2[1[1 2 3]]": 4,
    "/W[1 3 0 R]": 8,
    "/W[10 1 500 1 9 500]": 11,
  }:
    load(lists, cost)
    limited("maxFontEntries"):
      load(lists, cost - 1)
  # A short list names all CIDs again and again.
  limited("maxFontEntries"):
    load("/W[" & "0 65535 1 ".repeat(100_000) & "]", PdfLimits().maxFontEntries)

block nothingAllocated:
  let font =
    loaded(trueType(Letters & Widths), [streamOf(program([(3, 1, run(0x41, 9))]))])
  let below = loaded(
    composite("/W[1[500]]/W2[2[1 2 3]]/CIDToGIDMap 3 0 R"),
    [streamOf(program(Face)), streamOf("\0\0\0\1")],
  )
  var sum = 0.0
  let start = getAllocStats()
  for code in 0 .. 255:
    sum += font.width(byteCode(code)) + float(font.glyph(byteCode(code)).number)
    sum += below.width(pair(code)) + float(below.glyph(pair(code)).number)
    sum += below.verticalMetrics(pair(code)).originY
  let asked = getAllocStats()
  doAssert asked == start and sum > 0, "a width or a glyph allocated memory"
  # The counter runs only with the define in this file's .nims.
  discard newSeq[int](int(sum))
  doAssert getAllocStats() != asked, "allocations are not counted"

block fuzzTwin:
  for seed in fontSeeds():
    checkFonts(seed)
    let step = seed.len div 12 + 1
    for at in countup(0, seed.high, step):
      checkFonts(seed[0 ..< at])
      var damaged = seed
      damaged[at] = char(ord(damaged[at]) xor 0x15)
      checkFonts(damaged)
