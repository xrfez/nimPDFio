## Reads the font program that a file holds for a font: TrueType, Type 1 or CFF. Tells the
## encoding that a program brings along. In a TrueType program, finds the glyphs of one-byte
## codes and gives their shapes.

import std/[options, strutils, tables]
from std/unicode import Rune, runeAt, runeLen
import ../[limits, objects, reader]
import ../fonts/[cff, encodings, glyf, glyphnames, sfnt, type1]
import ./fontparts

export GlyphOutline

type
  ProgramKind* = enum ## What was read, by the bytes of the program itself.
    fkNone
    fkTrueType
    fkType1
    fkCff

  FontProgram* = object ## A program. It holds the bytes that it was read from.
    status*: GlyphStatus
      ## `gsFound` when glyphs can be asked for, which is so for `fkTrueType` alone, else why
      ## not. A Type 1 or CFF program that was read has `gsUnsupported`.
    case kind*: ProgramKind
    of fkNone: discard
    of fkTrueType: font*: SfntFont
    of fkType1: type1*: Type1Font
    of fkCff: cff*: CffFont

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
  LastBasic = 0xFFFF
  LastScanned = 0x3FFFF ## No later plane has characters that a font draws as text.

# Reading the program

func readType1(file: sink string, maxGlyphs: int): FontProgram =
  let font = parseType1(file, maxGlyphs)
  result =
    if font.isCut:
      FontProgram(status: gsDamaged)
    else:
      FontProgram(status: gsUnsupported, kind: fkType1, type1: font)

func readCff(file: sink string, maxGlyphs: int): FontProgram =
  let font = parseCff(file, maxGlyphs)
  result =
    if font.isCut:
      FontProgram(status: gsDamaged)
    else:
      FontProgram(status: gsUnsupported, kind: fkCff, cff: font)

proc readSfnt(file: sink string, maxGlyphs: int): FontProgram =
  ## Reads a file with tables. Of one that wraps a CFF program, only that is kept.
  let wrapped = cffTable(file)
  result =
    if wrapped.len > 0:
      readCff(file[wrapped], maxGlyphs)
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
      let file = r.lookUp(descriptor.getOrDefault(key))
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

func outline*(program: FontProgram, glyph: int): Option[GlyphOutline] =
  ## The shape of a glyph by its number, none past the end of the program. Only a TrueType
  ## program gives shapes.
  if program.kind == fkTrueType:
    if glyph in 0 ..< program.font.glyphCount:
      result = some(program.font.outline(glyph))

# Asking its character tables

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

func programName*(font: SfntFont, glyph: int): string =
  ## The program's name for a glyph, "" when it has none that can be read.
  try:
    result = font.glyphName(glyph)
  except PdfUnsupportedError:
    result = ""

proc glyphCharacters*(font: SfntFont): seq[int32] =
  ## Turns the Unicode table around: the character of each glyph, 0 for a glyph without
  ## one and -1 for a glyph that several characters share. Glyphs past the end have none.
  ## Private characters are left out, as they say nothing.
  let last =
    if not font.hasUnicode:
      -1
    elif font.hasFullUnicode:
      LastScanned
    else:
      LastBasic
  try:
    for code in 0x20 .. last:
      if code notin 0xD800 .. 0xDFFF and code notin PrivateUse and code notin Variants:
        let glyph = font.glyphOf(Rune(code))
        if glyph > 0:
          if glyph >= result.len:
            result.setLen(glyph + 1)
          result[glyph] =
            if result[glyph] == 0:
              int32(code)
            else:
              -1
  except PdfUnsupportedError, PdfSyntaxError:
    result = @[]
