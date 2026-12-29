## Reads the font program that a file holds for a font: TrueType, Type 1 or CFF. Tells the
## encoding that a program brings along, finds the glyphs of one-byte codes and of CIDs, and
## gives their shapes.

import std/[options, strutils, tables]
from std/unicode import Rune, runeAt, runeLen
import ../[limits, objects, reader]
import
  ../fonts/[cff, charstring1, charstring2, encodings, glyf, glyphnames, sfnt, type1]
import ./fontparts

export GlyphOutline

type
  ProgramKind* = enum ## What was read, by the bytes of the program itself.
    fkNone
    fkTrueType
    fkType1
    fkCff

  FontProgram* = object ## A program. It holds the bytes that it was read from.
    status*: GlyphStatus ## `gsFound` when glyphs can be asked for, else why not.
    case kind*: ProgramKind
    of fkNone: discard
    of fkTrueType: font*: SfntFont
    of fkType1: type1*: Type1Font
    of fkCff:
      cff*: CffFont
      inOpenType: bool ## Whether a file with tables wraps the program.

  CodeNames* = array[byte, string] ## A glyph name for each code, "" where it has none.

const
  ProgramKeys = ["FontFile2", "FontFile3", "FontFile"]
  Symbolic = (platform: 3, encoding: 0)
  MacRoman = (platform: 1, encoding: 0)
  SymbolPages = [0, 0xF000, 0xF100, 0xF200]
    ## What fonts add to a byte in their symbol table. One font uses one of them.
  MacOsOnly = {
    "notequal": 0xAD,
    "infinity": 0xB0,
    "lessequal": 0xB2,
    "greaterequal": 0xB3,
    "partialdiff": 0xB6,
    "summation": 0xB7,
    "product": 0xB8,
    "pi": 0xB9,
    "integral": 0xBA,
    "Omega": 0xBD,
    "radical": 0xC3,
    "approxequal": 0xC5,
    "Delta": 0xC6,
    "lozenge": 0xD7,
    "Euro": 0xDB,
    "apple": 0xF0,
  } ## What Mac OS has in its Roman set beyond the MacRomanEncoding of PDF.
  Variants = [0xA0, 0xAD]
    ## The no-break space and the soft hyphen share the glyphs of the plain ones.
  PrivateUse = 0xE000 .. 0xF8FF
  PartsWithoutGlyphs = ["Encoding", "FontName", "FontBBox", "Name INDEX"]
    ## What a Type 1 or CFF program can have damaged with no harm to a glyph. The encoding
    ## has a question of its own, `encodingSound`.

# Reading the program

func readType1(file: sink string, maxGlyphs: int): FontProgram =
  let font = parseType1(file, maxGlyphs)
  result =
    if font.isCut:
      FontProgram(status: gsDamaged)
    else:
      FontProgram(status: gsFound, kind: fkType1, type1: font)

func readCff(file: sink string, maxGlyphs: int, inOpenType = false): FontProgram =
  let font = parseCff(file, maxGlyphs)
  result =
    if font.isCut:
      FontProgram(status: gsDamaged)
    else:
      FontProgram(status: gsFound, kind: fkCff, cff: font, inOpenType: inOpenType)

proc readSfnt(file: sink string, maxGlyphs: int): FontProgram =
  ## Reads a file with tables. Of one with a CFF program that counts, only that is kept.
  let wrapped = cffTable(file)
  result =
    if wrapped.len > 0:
      readCff(file[wrapped], maxGlyphs, inOpenType = true)
    else:
      FontProgram(status: gsFound, kind: fkTrueType, font: parseSfnt(file, maxGlyphs))

proc readProgram(data: seq[byte], maxGlyphs: int): FontProgram =
  ## Goes by the first bytes alone: files often name the wrong kind. Common viewers drop a
  ## font whose glyphs are not all there, so that a cut one counts as damaged.
  var file = newString(data.len)
  if data.len > 0:
    copyMem(addr file[0], addr data[0], data.len)
  try:
    result =
      if file.startsWith("%!") or file.startsWith("\x80\1"):
        readType1(file, maxGlyphs)
      elif file.startsWith("\1") or file.startsWith("\2"): # its version
        readCff(file, maxGlyphs)
      else:
        readSfnt(file, maxGlyphs)
  except PdfUnsupportedError:
    result = FontProgram(status: gsUnsupported)
  except PdfSyntaxError:
    result = FontProgram(status: gsDamaged)

proc loadProgram*(
    r: var PdfReader, state: var Loading, descriptor: PdfDict
): FontProgram =
  ## Reads the font file of a descriptor. Neither its key nor its /Subtype counts, nor do
  ## /Length1 to /Length3. The unpacked bytes count against the streams left in `state`.
  ##
  ## Raises `PdfLimitError` for a program with more glyphs than `maxGlyphs`, or when the
  ## streams left in `state` do not suffice.
  result = FontProgram(status: gsNotEmbedded)
  for key in ProgramKeys:
    if result.status == gsNotEmbedded:
      let file = r.find(state, descriptor.getOrDefault(key))
      if file.value.kind == pkStream:
        let data = r.streamBytes(state, file.id)
        result =
          if data.isSome:
            readProgram(data.get, max(0, r.limits.maxGlyphs))
          else:
            FontProgram(status: gsDamaged)
      elif file.value.kind != pkNull:
        result = FontProgram(status: gsDamaged)

# Asking for its encoding

func hasEncoding*(program: FontProgram): bool =
  ## Whether the program itself can give codes the names of glyphs. One by CID names none.
  program.kind in {fkType1, fkCff}

func encodingSound*(program: FontProgram): bool =
  ## False when a part of the program's encoding was damaged, or the standard one stands in.
  case program.kind
  of fkType1:
    "Encoding" notin program.type1.damagedParts
  of fkCff:
    "Encoding" notin program.cff.damagedParts
  of fkNone, fkTrueType:
    true

func codeNames*(program: FontProgram): CodeNames =
  ## The program's own encoding.
  for code, name in result.mpairs:
    case program.kind
    of fkType1:
      name = program.type1.codeName(code)
    of fkCff:
      name = program.cff.codeName(code)
    of fkNone, fkTrueType:
      discard

# Asking for a shape

func glyphCount*(program: FontProgram): int =
  case program.kind
  of fkNone: 0
  of fkTrueType: program.font.glyphCount
  of fkType1: program.type1.glyphCount
  of fkCff: program.cff.glyphCount

func outline*(program: FontProgram, glyph: int): Option[GlyphOutline] =
  ## The shape of a glyph by its number, none past the end of the program or when its status
  ## is not `gsFound`.
  if program.status == gsFound and glyph in 0 ..< program.glyphCount:
    case program.kind
    of fkNone:
      discard
    of fkTrueType:
      result = some(program.font.outline(glyph))
    of fkType1:
      result = some(program.type1.outline(glyph))
    of fkCff:
      result = some(program.cff.outline(glyph))

func usesGlyphMap*(program: FontProgram): bool =
  ## Whether /CIDToGIDMap of a composite font counts beside the program: beside TrueType,
  ## and beside CFF in an OpenType file unless it is keyed by CID. For the others the common
  ## viewers disagree, and the format gives the map to TrueType alone.
  case program.kind
  of fkTrueType:
    true
  of fkCff:
    program.inOpenType and not program.cff.isCid
  of fkNone, fkType1:
    false

func glyphOfCid*(program: FontProgram, cid: int): int =
  ## The glyph of a character of a composite font, when no /CIDToGIDMap tells it. A CFF
  ## program by CID has it in its charset, -1 when that lacks the CID. In any other program
  ## the CID is the glyph number, also one past the end.
  result = cid
  if program.kind == fkCff:
    if program.cff.isCid:
      result = program.cff.glyphOfCid(cid)
      if result == 0 and cid != 0:
        result = -1 # glyph 0 is that of CID 0 alone

# Asking a Type 1 or CFF program by names

func programName*(program: FontProgram, glyph: int): string =
  ## The program's name for a glyph, "" when it has none that can be read.
  case program.kind
  of fkNone:
    result = ""
  of fkTrueType:
    try:
      result = program.font.glyphName(glyph)
    except PdfUnsupportedError:
      result = ""
  of fkType1:
    result = program.type1.glyphName(glyph)
  of fkCff:
    result = program.cff.glyphName(glyph)

func ownGlyph(program: FontProgram, code: byte): int =
  ## The glyph that the program's own encoding has for a code, 0 for none.
  case program.kind
  of fkType1:
    program.type1.glyphOf(code)
  of fkCff:
    program.cff.glyphOf(code)
  of fkNone, fkTrueType:
    0

func meaning(name: string, zapf: bool): string =
  ## The character that a glyph name stands for, "" when that is not known. A name with a
  ## suffix, as `A.alt`, or of several parts, as `f_i`, stands for a shape of its own.
  if '.' notin name and '_' notin name:
    result = glyphText(name, zapf).text

func codeGlyphs*(program: FontProgram, names: CodeNames, zapf: bool): array[byte, int] =
  ## Finds the glyph of every code in a Type 1 or CFF program, 0 where it has none: by the
  ## code's name, else by what the name means, else by the program's own encoding. Of several
  ## glyphs the first counts. `zapf` tells that the names are those of ZapfDingbats.
  ##
  ## `.notdef`, and a name the program does not have, are glyph 0. That is not a find, so
  ## the search goes on to the program's own encoding, as MuPDF draws it. Stopping at 0
  ## would show the sign for a missing letter instead.
  var byName, byMeaning = initTable[string, int]()
  for glyph in 0 ..< program.glyphCount:
    let name = program.programName(glyph)
    discard byName.hasKeyOrPut(name, glyph)
    # Glyph 0 is .notdef, so that all names without a meaning lead to it.
    discard byMeaning.hasKeyOrPut(meaning(name, zapf), glyph)
  byName.del "" # what a glyph without a name was put under
  for code, name in names:
    var glyph = byName.getOrDefault(name)
    if glyph == 0:
      glyph = byMeaning.getOrDefault(meaning(name, zapf))
    if glyph == 0:
      glyph = program.ownGlyph(code)
    result[code] = glyph

func glyphsSound*(program: FontProgram): bool =
  ## False when a part of a Type 1 or CFF program was damaged on which its glyphs depend.
  let damaged =
    case program.kind
    of fkType1:
      program.type1.damagedParts
    of fkCff:
      program.cff.damagedParts
    of fkNone, fkTrueType:
      @[]
  result = true
  for part in damaged:
    result = result and part in PartsWithoutGlyphs

# Asking the character tables of a TrueType program

template orNone(search: untyped): int =
  ## A table in a format not read here has no glyphs.
  try:
    search
  except PdfUnsupportedError, PdfSyntaxError:
    0

func hasSymbols(font: SfntFont): bool =
  font.hasCmap(Symbolic.platform, Symbolic.encoding)

func hasFullUnicode(font: SfntFont): bool =
  font.hasCmap(3, 10) or font.hasCmap(0, 4) or font.hasCmap(0, 6)

func hasUnicode*(font: SfntFont): bool =
  ## Whether a table leads from Unicode characters to glyphs.
  result = font.hasCmap(3, 1) or font.hasFullUnicode
  for encoding in 0 .. 3:
    result = result or font.hasCmap(0, encoding)

func hasOnlyCodes*(font: SfntFont): bool =
  ## Whether its tables lead from the codes of a text to glyphs, and none from characters.
  let codes = font.hasSymbols or font.hasCmap(MacRoman.platform, MacRoman.encoding)
  result = codes and not font.hasUnicode

func charactersSound*(font: SfntFont): bool =
  ## False when a character table was damaged, or is in a format not read here.
  result = "cmap" notin font.damagedTables
  try:
    discard font.glyphOf(Rune(0x20))
    for key in [Symbolic, MacRoman]:
      discard font.glyphOf(key.platform, key.encoding, 0x20)
  except PdfUnsupportedError:
    result = false

func symbolGlyph(font: SfntFont, code: int): int =
  for page in SymbolPages:
    if result == 0:
      result = orNone(font.glyphOf(Symbolic.platform, Symbolic.encoding, page + code))

func macGlyph(font: SfntFont, code: int): int =
  orNone(font.glyphOf(MacRoman.platform, MacRoman.encoding, code))

func unicodeGlyph(font: SfntFont, name: string): int =
  let character = glyphText(name)
  if not character.unknown and character.text.len > 0:
    let rune = character.text.runeAt(0)
    if character.text.runeLen == 1:
      result = orNone(font.glyphOf(rune))

proc macCodes(): Table[string, int] {.compileTime.} =
  ## The byte of each glyph name in the Roman set of Mac OS.
  for code in countdown(255, 0): # the lower of two bytes with one name counts
    let name = glyphName(MacRomanEncoding, byte(code))
    if name.isSome:
      result[name.get] = code
  for (name, code) in MacOsOnly:
    result[name] = code

const MacCodes = macCodes()

proc findNamed(font: SfntFont, names: CodeNames, glyphs: var array[byte, int]) =
  ## Finds glyphs by the program's own names for codes that have none yet.
  var wanted = initTable[string, seq[byte]]()
  for code, name in names:
    if glyphs[code] == 0 and name.len > 0:
      wanted.mgetOrPut(name, @[]).add code
  if wanted.len > 0:
    try:
      for glyph in 1 ..< font.glyphCount:
        for code in wanted.getOrDefault(font.glyphName(glyph)):
          if glyphs[code] == 0:
            glyphs[code] = glyph
    except PdfUnsupportedError:
      discard # an old format of names, which has none for us

proc codeGlyphs*(font: SfntFont, names: CodeNames, byCode: bool): array[byte, int] =
  ## Finds the glyph of every code, 0 where the font has none.
  ##
  ## The font is asked by the code itself first when `byCode`, else by the code's name. The
  ## other way is used too where nothing contradicts it, as flags are often wrong.
  let hasUnicode = font.hasUnicode
  for code, name in names:
    var glyph = 0
    if byCode:
      glyph = font.symbolGlyph(int(code))
    if glyph == 0 and name.len > 0:
      glyph = font.unicodeGlyph(name)
    if glyph == 0 and byCode:
      glyph = font.macGlyph(int(code))
    if glyph == 0 and name in MacCodes:
      glyph = font.macGlyph(MacCodes.getOrDefault(name))
    result[code] = glyph
  font.findNamed(names, result)
  if not byCode and not hasUnicode:
    for code, glyph in result.mpairs:
      if glyph == 0:
        glyph = font.symbolGlyph(int(code))
      if glyph == 0 and names[code].len == 0:
        glyph = font.macGlyph(int(code))

proc glyphCharacters*(font: SfntFont): seq[int32] =
  ## Turns the Unicode table around: the character of each glyph, 0 for a glyph without
  ## one and -1 for a glyph that several characters share. Glyphs past the end have none.
  ## Private characters are left out, as they say nothing. A table whose ranges are out of
  ## order loses a character that `glyphOf` would still find: the walk follows the table.
  if font.hasUnicode:
    try:
      for (rune, glyph) in font.characters:
        let code = int(rune)
        if code >= 0x20 and code notin 0xD800 .. 0xDFFF and code notin PrivateUse and
            code notin Variants and glyph > 0:
          if glyph >= result.len:
            result.setLen(glyph + 1)
          result[glyph] =
            if result[glyph] == 0:
              int32(code)
            else:
              -1
    except PdfUnsupportedError, PdfSyntaxError:
      result = @[]
