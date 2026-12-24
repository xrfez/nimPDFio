## Loads simple fonts, whose codes are single bytes: Type 1, MMType1, TrueType and Type 3.
## Everything about the 256 codes is worked out once, so that asking is a table access.

import std/options
from std/unicode import Rune, `$`
import ../[objects, reader]
import ../fonts/[cmap, encodings, glyphnames, std14]
import ./[charmaps, fontparts, fontprogram]

type
  SimpleCode* = object ## What a font says about one byte.
    text*: CodeText
    glyph*: CodeGlyph
    width*: float64 ## In em.

  SimpleCodes* = array[byte, SimpleCode]

  Source = object ## What a font is worked out from.
    kind: FontKind
    dict, descriptor: PdfDict
    baseFont: string
    standard: Option[Std14Font] ## The standard font that the name stands for.
    symbolic: bool
    program: FontProgram

  Names = object ## The encoding of a font as glyph names.
    names: CodeNames
    stated: set[byte] ## Codes whose name is not a guess.

const
  Em = 1000.0 ## Units of a width in one em, except in a Type 3 font.
  SymbolicFlag = 4
  NonsymbolicFlag = 32
  SymbolFonts = {Std14Font.Symbol, Std14Font.ZapfDingbats}

func read(source: Source): bool =
  ## Whether the font program can be asked.
  source.program.status == gsFound

func embedded(source: Source): bool =
  source.program.status != gsNotEmbedded

# The encoding

func namedEncoding(name: string): Option[SimpleEncoding] =
  for encoding in StandardEncoding .. MacExpertEncoding:
    if $encoding == name:
      result = some(encoding)

func defaultEncoding(
    source: Source, kindKnown, absent: bool
): tuple[base: Option[SimpleEncoding], stated: bool] =
  ## The encoding of a font that names none. Not `stated` when it is only likely: a
  ## program's own encoding can differ, and flags can be wrong. A nonsymbolic TrueType
  ## font that names none is read as Windows, which the file did not state.
  let latin = source.standard.isSome and source.standard.get notin SymbolFonts
  if source.kind == ftType3:
    result = (none(SimpleEncoding), false)
  elif source.standard == some(Std14Font.Symbol):
    result = (some(SimpleEncoding.Symbol), not source.embedded)
  elif source.standard == some(Std14Font.ZapfDingbats):
    result = (some(SimpleEncoding.ZapfDingbats), not source.embedded)
  elif not source.symbolic:
    if source.kind == ftTrueType and absent:
      result = (some(WinAnsiEncoding), false)
    else:
      let known = source.kind == ftTrueType or not source.embedded
      result = (some(StandardEncoding), known and kindKnown)
  elif source.read:
    # Without a table for its codes, only the characters of Windows can be meant.
    if source.program.font.hasUnicode and not source.program.font.hasCodes:
      result = (some(WinAnsiEncoding), false)
  elif latin and not source.embedded:
    let usual = if source.kind == ftTrueType: WinAnsiEncoding else: StandardEncoding
    result = (some(usual), false)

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
  ## Works out the encoding: the one the font names, or its default, with /Differences.
  let encoding = r.entry(source.dict, "Encoding")
  var baseName = encoding.name
  var differences = toPdf()
  if encoding.kind == pkDict:
    baseName = r.entry(encoding.dictVal, "BaseEncoding").name
    differences = r.entry(encoding.dictVal, "Differences")
  elif encoding.kind notin {pkNull, pkName}:
    state.missing.incl fpEncoding
  var base = namedEncoding(baseName)
  var stated = true
  if base.isNone:
    if baseName.len > 0:
      state.missing.incl fpEncoding
    (base, stated) =
      source.defaultEncoding(fpSubtype notin state.missing, encoding.kind == pkNull)
    if not stated and not source.embedded and differences.kind == pkNull:
      state.missing.incl fpEncoding
  if base.isSome:
    for code in byte.low .. byte.high:
      result.names[code] = glyphName(base.get, code).get("")
      if stated:
        result.stated.incl code
  r.applyDifferences(state, differences, result)

# The widths

proc readWidths(
    r: var PdfReader, state: var Loading, font: PdfDict, optional: bool
): array[byte, Option[float64]] =
  ## The numbers of /Widths by code. What is missing between /FirstChar and /LastChar, or
  ## is no number, is noted, and so is a font without any unless they are `optional`.
  let widths = r.entry(font, "Widths")
  if widths.kind == pkArray:
    let first = r.entry(font, "FirstChar").count(255)
    let last = r.entry(font, "LastChar").count(high(int32))
    if first < 0:
      state.missing.incl fpWidths
    let start = if "FirstChar" in font: first else: 0
    if start >= 0:
      for code in start .. 255:
        if code - start < widths.arrayVal.len:
          let width = r.element(state, widths.arrayVal[code - start]).number
          result[byte(code)] = width
          if width.isNone:
            state.missing.incl fpWidths
        elif code <= last:
          state.missing.incl fpWidths
  elif widths.kind != pkNull or not optional:
    state.missing.incl fpWidths

proc type3Scale(r: var PdfReader, state: var Loading, font: PdfDict): float64 =
  ## The size of one unit of a Type 3 font, in em, along the line of writing.
  let matrix = r.entry(font, "FontMatrix")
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
  ## /Widths first. A code it does not list takes /MissingWidth, or 0. The metrics of a
  ## standard font are used only when /Widths is absent.
  # Only the standard fonts themselves may leave out their widths, not fonts named alike.
  let optional =
    source.standard.isSome and $source.standard.get == source.baseFont and
    not source.embedded
  let widths = r.readWidths(state, source.dict, optional)
  if source.kind == ftType3:
    let scale = r.type3Scale(state, source.dict)
    for code, facts in codes.mpairs:
      facts.width = widths[code].get(0) * scale
  else:
    let missing = r.entry(source.descriptor, "MissingWidth")
    if missing.kind != pkNull and missing.number.isNone:
      state.missing.incl fpWidths
    for code, facts in codes.mpairs:
      var width = widths[code]
      if width.isNone and "Widths" notin source.dict and source.standard.isSome:
        let metric = source.standard.get.glyphWidth(names[code])
        if metric.isSome:
          width = some(float64(metric.get))
      facts.width = width.get(missing.number.get(0)) / Em

# The glyphs and the text

proc fillGlyphs(
    state: var Loading, source: Source, names: CodeNames, codes: var SimpleCodes
) =
  if source.read:
    let glyphs = source.program.font.codeGlyphs(names, source.symbolic)
    for code, facts in codes.mpairs:
      if glyphs[code] > 0:
        facts.glyph = CodeGlyph(number: glyphs[code], status: gsFound)
    if not source.program.font.charactersSound:
      state.missing.incl fpProgram
  else:
    state.missing.incl fpProgram
    for facts in codes.mitems:
      facts.glyph.status = source.program.status

func textOfName(name: string, zapf: bool): CodeText =
  let read = glyphText(name, zapf)
  if read.text.len > 0:
    let source = if read.unknown: tsGuessed else: tsEncoding
    result = CodeText(text: read.text, source: source)

proc guessTexts(source: Source, names: Names, codes: var SimpleCodes) =
  ## Fills in text that neither /ToUnicode nor the encoding gives: from the glyph's name in
  ## the program, its place in the Unicode table, and last from a name that is only likely.
  var characters: seq[int32] = @[]
  var turned = false
  for code, facts in codes.mpairs:
    if facts.text.source == tsNone and facts.glyph.status == gsFound:
      let glyph = facts.glyph.number
      facts.text = textOfName(source.program.font.programName(glyph), zapf = false)
      if facts.text.source == tsNone:
        if not turned: # slow, and most fonts do not need it
          characters = source.program.font.glyphCharacters
          turned = true
        if glyph < characters.len and characters[glyph] > 0:
          facts.text = CodeText(text: $Rune(characters[glyph]), source: tsGuessed)
    if facts.text.source == tsNone and code notin names.stated:
      let zapf = source.standard == some(Std14Font.ZapfDingbats)
      facts.text = textOfName(names.names[code], zapf)
      if facts.text.source != tsNone:
        facts.text.source = tsGuessed

proc fillTexts(
    r: var PdfReader,
    state: var Loading,
    source: Source,
    names: Names,
    codes: var SimpleCodes,
) =
  let toUnicode = r.loadToUnicode(state, source.dict)
  let zapf = source.standard == some(Std14Font.ZapfDingbats)
  for code, facts in codes.mpairs:
    let text = toUnicode.textOf(CmapCode(value: uint32(code), size: 1, valid: true))
    if text.len > 0:
      facts.text = CodeText(text: text, source: tsToUnicode)
    elif code in names.stated:
      facts.text = textOfName(names.names[code], zapf)
    elif source.kind == ftTrueType and not source.symbolic:
      # The kind's encoding, not a name the file or the program stated.
      facts.text = textOfName(names.names[code], zapf)
      if facts.text.source != tsNone:
        facts.text.source = tsGuessed
  source.guessTexts(names, codes)

# The font

proc isSymbolic(r: var PdfReader, source: Source): bool =
  ## Whether the font has characters of its own. Without a usable flag, its name or its
  ## program tells.
  let flags = max(0, r.entry(source.descriptor, "Flags").count(high(int32)))
  let bits = flags and (SymbolicFlag or NonsymbolicFlag)
  if bits == SymbolicFlag:
    result = true
  elif bits != NonsymbolicFlag:
    result =
      (source.standard.isSome and source.standard.get in SymbolFonts) or
      (source.read and source.program.font.looksSymbolic)

proc loadSimple*(
    r: var PdfReader,
    state: var Loading,
    kind: FontKind,
    baseFont: string,
    dict, descriptor: PdfDict,
): tuple[codes: SimpleCodes, embedded: bool] =
  ## Works out text, width and glyph of the 256 codes.
  var source = Source(
    kind: kind,
    dict: dict,
    descriptor: descriptor,
    baseFont: baseFont,
    standard: findStd14Font(baseFont),
  )
  if kind == ftType3:
    source.standard = none(Std14Font)
    let drawings = r.entry(dict, "CharProcs").kind == pkDict
    source.program.status = if drawings: gsUnsupported else: gsNotEmbedded
  else:
    source.program = r.loadProgram(descriptor)
  source.symbolic = r.isSymbolic(source)
  let names = r.loadNames(state, source)
  r.fillWidths(state, source, names.names, result.codes)
  fillGlyphs(state, source, names.names, result.codes)
  r.fillTexts(state, source, names, result.codes)
  result.embedded = source.embedded
