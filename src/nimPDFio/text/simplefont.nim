## Loads simple fonts, whose codes are single bytes: Type 1, MMType1, TrueType and Type 3.
## Everything about the 256 codes is worked out once, so that asking is a table access.

import std/options
from std/unicode import Rune, `$`
import ../[objects, reader]
import ../fonts/[cmap, codes, encodings, glyphnames, std14]
import ./[charmaps, fontparts, fontprogram]

export SimpleCode

type
  SimpleCodes* = array[byte, SimpleCode]

  Source = object ## What a font is worked out from.
    kind: FontKind
    dict, descriptor: PdfDict
    baseFont: string
    standard: Option[Std14Font] ## The standard font that the name stands for.
    program: FontProgram

  Names = object ## The encoding of a font as glyph names.
    names: CodeNames
    named: bool ## Whether the font names the encoding.
    stated: set[byte] ## Codes whose name is not a guess.

const
  Em = 1000.0 ## Units of a width in one em, except in a Type 3 font.
  SymbolicFlag = 4
  NonsymbolicFlag = 32
  OwnLetters = {Std14Font.Symbol, Std14Font.ZapfDingbats}
    ## Its own letters, embedded or not.

func read(source: Source): bool =
  ## Whether the font program can be asked for glyphs.
  source.program.status == gsFound

func embedded(source: Source): bool =
  source.program.status != gsNotEmbedded

func hasProgram(source: Source): bool =
  ## Whether the file holds a program that counts. One that cannot be read does not.
  source.program.status notin {gsNotEmbedded, gsDamaged}

func dingbats(source: Source): bool =
  ## Whether its glyph names are those of ZapfDingbats.
  source.standard == some(Std14Font.ZapfDingbats)

# The encoding

func namedEncoding(name: string): Option[SimpleEncoding] =
  for encoding in StandardEncoding .. MacExpertEncoding:
    if $encoding == name:
      result = some(encoding)

func defaultEncoding(
    source: Source
): tuple[base: Option[SimpleEncoding], stated: bool] =
  ## The encoding of a font that names no usable one and whose program brings none, as
  ## common viewers read it: a standard font has its own, and Symbol or ZapfDingbats keeps
  ## it when embedded too, as a guess. A TrueType font has that of Windows, any other the
  ## standard one. Only a standard font without a program is `stated`. /Flags plays no part.
  if source.kind == ftType3:
    result = (none(SimpleEncoding), false)
  elif source.standard.isSome and
      (not source.hasProgram or source.standard.get in OwnLetters):
    let own =
      case source.standard.get
      of Std14Font.Symbol: SimpleEncoding.Symbol
      of Std14Font.ZapfDingbats: SimpleEncoding.ZapfDingbats
      else: StandardEncoding
    result = (some(own), not source.hasProgram)
  elif source.kind == ftTrueType:
    result = (some(WinAnsiEncoding), false)
  else:
    result = (some(StandardEncoding), false)

proc applyDifferences(
    r: var PdfReader, state: var Loading, value: PdfObject, names: var Names
) =
  ## Each number of /Differences sets the code that the names after it count up from.
  if value.kind == pkArray:
    var code = -1 # no place for a name yet
    for item in value.arrayVal:
      state.spend(1)
      let element = r.element(state, item)
      case element.kind
      of pkInt, pkReal:
        code = element.count(255)
        if code < 0:
          state.missing.incl fpEncoding
      of pkName:
        if code in 0 .. 255:
          names.names[byte(code)] = element.name
          names.stated.incl byte(code)
          inc code
        else:
          state.missing.incl fpEncoding
      else:
        state.missing.incl fpEncoding
        if code >= 0:
          inc code # it stands where a name belongs
  elif value.kind != pkNull:
    state.missing.incl fpEncoding

proc loadNames(r: var PdfReader, state: var Loading, source: Source): Names =
  ## Works out the encoding: the one the font names, else that of its program, else its
  ## default, with /Differences.
  let encoding = r.entry(state, source.dict, "Encoding")
  var baseName = encoding.name
  var differences = toPdf()
  if encoding.kind == pkDict:
    baseName = r.entry(state, encoding.dictVal, "BaseEncoding").name
    differences = r.entry(state, encoding.dictVal, "Differences")
  elif encoding.kind notin {pkNull, pkName}:
    state.missing.incl fpEncoding
  var base = namedEncoding(baseName)
  result.named = base.isSome
  var stated = result.named
  if base.isNone and baseName.len > 0:
    state.missing.incl fpEncoding
  if base.isNone and source.program.hasEncoding:
    result.names = source.program.codeNames
    result.stated = {byte.low .. byte.high}
    if not source.program.encodingSound:
      state.missing.incl fpEncoding
  else:
    if base.isNone:
      (base, stated) = source.defaultEncoding
      if not stated and not source.hasProgram and differences.kind == pkNull:
        state.missing.incl fpEncoding
    if base.isSome:
      for code in byte.low .. byte.high:
        result.names[code] = glyphName(base.get, code).get("")
        if stated:
          result.stated.incl code
  r.applyDifferences(state, differences, result)

# The widths

proc readWidths(
    r: var PdfReader, state: var Loading, font: PdfDict, list: openArray[PdfObject]
): array[byte, Option[float64]] =
  ## The numbers of the /Widths `list` by code. What is missing between /FirstChar and
  ## /LastChar, or is no number, is noted.
  let first = r.entry(state, font, "FirstChar").count(255)
  let last = r.entry(state, font, "LastChar").count(high(int32))
  if first < 0:
    state.missing.incl fpWidths
  let start = if "FirstChar" in font: first else: 0
  if start >= 0:
    for code in start .. 255:
      if code - start < list.len:
        let width = r.element(state, list[code - start]).number
        result[byte(code)] = width
        if width.isNone:
          state.missing.incl fpWidths
      elif code <= last:
        state.missing.incl fpWidths

func standardWidths(font: Std14Font, names: CodeNames): array[byte, Option[float64]] =
  for code, name in names:
    let metric = font.glyphWidth(name)
    if metric.isSome:
      result[code] = some(float64(metric.get))

proc type3Scale(r: var PdfReader, state: var Loading, font: PdfDict): float64 =
  ## The size of one unit of a Type 3 font, in em, along the line of writing.
  let matrix = r.entry(state, font, "FontMatrix")
  result = 1 / Em
  if matrix.kind == pkArray and matrix.arrayVal.len == 6:
    let scale = r.element(state, matrix.arrayVal[0]).number
    if scale.isSome:
      result = scale.get
    else:
      state.missing.incl fpWidths
  else:
    state.missing.incl fpWidths

proc fillWidths(
    r: var PdfReader,
    state: var Loading,
    source: Source,
    names: CodeNames,
    codes: var SimpleCodes,
) =
  ## A code takes its number in /Widths, else /MissingWidth, else 0. A /Widths that is no
  ## array gives way to the metrics of the standard font the name stands for, Helvetica's
  ## for any other name, which is noted. Only the numbers of /Widths are in the units of a
  ## Type 3 font: /MissingWidth and the metrics are thousandths of an em in every font.
  let list = r.entry(state, source.dict, "Widths")
  var widths: array[byte, Option[float64]]
  var unit = 1 / Em # of the numbers in `widths`, in em
  if list.kind == pkArray:
    widths = r.readWidths(state, source.dict, list.arrayVal)
    if source.kind == ftType3:
      unit = r.type3Scale(state, source.dict)
  else:
    # Only the standard fonts themselves may leave out their widths, not fonts named alike.
    let itself = source.standard.isSome and $source.standard.get == source.baseFont
    if source.embedded or not itself or source.kind == ftType3:
      state.missing.incl fpWidths
    widths = source.standard.get(Helvetica).standardWidths(names)
  let missing = r.entry(state, source.descriptor, "MissingWidth")
  if missing.kind != pkNull and missing.number.isNone:
    state.missing.incl fpWidths
  for code, facts in codes.mpairs:
    facts.width =
      if widths[code].isSome:
        widths[code].get * unit
      else:
        missing.number.get(0) / Em

# The glyphs and the text

proc isSymbolic(r: var PdfReader, state: var Loading, descriptor: PdfDict): bool =
  ## Whether /Flags says, without contradiction, that the font has characters of its own.
  let flags = max(0, r.entry(state, descriptor, "Flags").count(high(int32)))
  result = (flags and (SymbolicFlag or NonsymbolicFlag)) == SymbolicFlag

proc findGlyphs(
    r: var PdfReader, state: var Loading, source: Source, names: Names
): tuple[glyphs: array[byte, int], sound: bool] =
  ## The glyph of each code, 0 for none, and whether what leads to them is undamaged.
  if source.program.kind == fkTrueType:
    # A guessed name does not come before the font's own table for the codes.
    let byCode =
      r.isSymbolic(state, source.descriptor) or
      (not names.named and source.program.font.hasOnlyCodes)
    result.glyphs = source.program.font.codeGlyphs(names.names, byCode)
    result.sound = source.program.font.charactersSound
  else:
    result.glyphs = source.program.codeGlyphs(names.names, source.dingbats)
    result.sound = source.program.glyphsSound

proc fillGlyphs(
    r: var PdfReader,
    state: var Loading,
    source: Source,
    names: Names,
    codes: var SimpleCodes,
) =
  if source.read:
    let (glyphs, sound) = r.findGlyphs(state, source, names)
    for code, facts in codes.mpairs:
      if glyphs[code] > 0:
        facts.glyph = CodeGlyph(number: glyphs[code], status: gsFound)
    if not sound:
      state.missing.incl fpProgram
  else:
    state.missing.incl fpProgram
    for facts in codes.mitems:
      facts.glyph.status = source.program.status

func textOfName(name: string, zapf: bool): CodeText =
  if name.len > 0: # many codes have none
    let read = glyphText(name, zapf)
    if read.text.len > 0:
      let source = if read.unknown: tsGuessed else: tsEncoding
      result = CodeText(text: read.text, source: source)

proc guessTexts(
    state: var Loading, source: Source, names: CodeNames, codes: var SimpleCodes
) =
  ## Fills in text that neither /ToUnicode nor the encoding gives. A name that is only
  ## likely gives it, unless the program goes by codes alone and has a name for the glyph.
  ## Without either, the glyph's name or its place in the Unicode table does.
  let trueType = source.program.kind == fkTrueType
  let programFirst = trueType and source.program.font.hasOnlyCodes
  let zapf = source.dingbats
  var characters: seq[int32] = @[]
  var turned = false
  for code, facts in codes.mpairs:
    if facts.text.source == tsNone:
      var likely = textOfName(names[code], zapf)
      if likely.source != tsNone:
        likely.source = tsGuessed
      if facts.glyph.status == gsFound and (programFirst or likely.source == tsNone):
        let glyph = facts.glyph.number
        let name = source.program.programName(glyph)
        facts.text = textOfName(name, zapf and not trueType)
        if facts.text.source == tsNone and trueType:
          if not turned: # slow, and most fonts do not need it
            characters = source.program.font.glyphCharacters
            state.spendValues(characters.len)
            turned = true
          if glyph < characters.len and characters[glyph] > 0:
            facts.text = CodeText(text: $Rune(characters[glyph]), source: tsGuessed)
      if facts.text.source == tsNone:
        facts.text = likely

proc fillTexts(
    r: var PdfReader,
    state: var Loading,
    source: Source,
    names: Names,
    codes: var SimpleCodes,
) =
  let toUnicode = r.loadToUnicode(state, source.dict)
  let zapf = source.dingbats
  for code, facts in codes.mpairs:
    let text = toUnicode.textOf(CmapCode(value: uint32(code), size: 1, valid: true))
    if text.len > 0:
      facts.text = CodeText(text: text, source: tsToUnicode)
    elif code in names.stated:
      facts.text = textOfName(names.names[code], zapf)
  state.guessTexts(source, names.names, codes)

# The font

proc loadSimple*(
    r: var PdfReader,
    state: var Loading,
    kind: FontKind,
    baseFont: string,
    dict, descriptor: PdfDict,
): tuple[codes: SimpleCodes, program: FontProgram] =
  ## Works out text, width and glyph of the 256 codes, and hands on the program that has
  ## the shapes.
  var source = Source(
    kind: kind,
    dict: dict,
    descriptor: descriptor,
    baseFont: baseFont,
    standard: findStd14Font(baseFont),
  )
  if kind == ftType3:
    let drawings = r.entry(state, dict, "CharProcs").kind == pkDict
    source.program.status = if drawings: gsUnsupported else: gsNotEmbedded
  else:
    source.program = r.loadProgram(state, descriptor)
    if source.program.kind == fkCff and source.program.cff.isCid:
      # Its glyphs have no names that a code could lead to. Common viewers draw nothing.
      source.program = FontProgram(status: gsDamaged)
  let names = r.loadNames(state, source)
  r.fillWidths(state, source, names.names, result.codes)
  r.fillGlyphs(state, source, names, result.codes)
  r.fillTexts(state, source, names, result.codes)
  result.program = source.program
