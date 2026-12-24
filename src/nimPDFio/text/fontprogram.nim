## Reads the font program that a file holds for a font, finds the glyphs of one-byte codes
## in it, and gives their shapes.

import std/[options, tables]
from std/unicode import Rune, runeAt, runeLen
import ../[limits, objects, reader]
import ../fonts/[encodings, glyf, glyphnames, sfnt]
import ./fontparts

export GlyphOutline

type
  FontProgram* = object
    status*: GlyphStatus ## `gsFound` when `font` was read, else why it was not.
    font*: SfntFont ## Holds the bytes of the font file. Empty unless `gsFound`.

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

func hasCffShapes(font: SfntFont): bool =
  ## Whether the file wraps a CFF program, whose glyphs have an order of their own.
  try:
    result = font.tableRange("CFF ").len > 0 or font.tableRange("CFF2").len > 0
  except PdfSyntaxError: # it is there, and cut
    result = true

proc parsed(data: seq[byte], maxGlyphs: int): FontProgram =
  var file = newString(data.len)
  if data.len > 0:
    copyMem(addr file[0], addr data[0], data.len)
  try:
    let font = parseSfnt(file, maxGlyphs)
    result =
      if font.hasCffShapes:
        FontProgram(status: gsUnsupported)
      else:
        FontProgram(status: gsFound, font: font)
  except PdfUnsupportedError:
    result = FontProgram(status: gsUnsupported)
  except PdfSyntaxError:
    result = FontProgram(status: gsDamaged)

proc loadProgram*(r: var PdfReader, descriptor: PdfDict): FontProgram =
  ## Reads the font file of a descriptor. Only TrueType programs are read, also those in an
  ## OpenType file.
  result = FontProgram(status: gsNotEmbedded)
  for key in ProgramKeys:
    if result.status == gsNotEmbedded:
      let file = r.lookUp(descriptor.getOrDefault(key))
      if file.value.kind == pkStream:
        let openType =
          key == "FontFile3" and
          r.entry(file.value.streamDict, "Subtype").name == "OpenType"
        if key == "FontFile2" or openType:
          let data = r.streamBytes(file.id)
          result =
            if data.isSome:
              parsed(data.get, max(0, r.limits.maxGlyphs))
            else:
              FontProgram(status: gsDamaged)
        else:
          result = FontProgram(status: gsUnsupported)
      elif file.value.kind != pkNull:
        result = FontProgram(status: gsDamaged)

# Asking for a shape

func outline*(program: FontProgram, glyph: int): Option[GlyphOutline] =
  ## The shape of a glyph by its number, none past the end of the program. One that was not
  ## read has no glyphs.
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
