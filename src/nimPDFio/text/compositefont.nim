## Composite fonts (Type 0): codes of one to four bytes lead through a character map to a
## CID, the number of a character in a collection, and the CID to width and glyph.

import std/options
from std/unicode import Rune, `$`
import ../[limits, objects, reader]
import ../fonts/[cmap, codes, sfnt]
from ../fonts/sfntcmap import unsupported
import ./[charmaps, cidvalues, fontparts, fontprogram]

export VerticalMetrics

type CompositeFont* = object
  encoding, toUnicode: CMap ## `toUnicode` can be nil.
  vertical*: bool ## Whether the font writes in columns.
  defaultWidth: float64
  widths: CidValues[1]
  defaultOriginY, defaultAdvance: float64
  verticals: CidValues[3] ## Advance, origin x, origin y.
  program: FontProgram
  glyphMap: seq[byte]
    ## Two bytes for each CID, its glyph. For a CID past the end the program tells it.
    ## Empty for a program that `usesGlyphMap` denies.
  characters: seq[int32]
    ## The character of each glyph, see `glyphCharacters`. Empty unless the program is
    ## TrueType.

const Em = 1000.0 ## Units of a width in one em.

proc loadEncoding(
    r: var PdfReader, state: var Loading, font: var CompositeFont, dict: PdfDict
) =
  ## Without this map nothing tells where a code ends, so that a font without one is
  ## refused.
  let loaded = r.loadMap(state, dict.getOrDefault("Encoding"))
  if loaded.unknown.len > 0:
    raise unsupported(loaded.unknown)
  if loaded.map == nil:
    let error =
      newException(PdfSyntaxError, "composite font without a usable /Encoding")
    error.offset = -1 # a dictionary has no position of its own
    raise error
  if not loaded.sound:
    state.missing.incl fpEncoding
  font.encoding = loaded.map
  font.vertical = loaded.map.wmode == 1
  let encoding = r.entry(state, dict, "Encoding")
  if encoding.kind == pkStream and
      r.entry(state, encoding.streamDict, "WMode").count(1) == 1:
    font.vertical = true

proc loadMetrics(
    r: var PdfReader, state: var Loading, font: var CompositeFont, dict: PdfDict
) =
  let width = r.entry(state, dict, "DW")
  font.defaultWidth = width.number.get(Em)
  if width.kind != pkNull and width.number.isNone:
    state.missing.incl fpWidths
  font.widths = readCidValues[1](r, state, r.entry(state, dict, "W"))
  font.defaultOriginY = 880
  font.defaultAdvance = -Em
  let vertical = r.entry(state, dict, "DW2")
  if vertical.kind == pkArray and vertical.arrayVal.len == 2:
    let originY = r.element(state, vertical.arrayVal[0]).number
    let advance = r.element(state, vertical.arrayVal[1]).number
    if originY.isSome and advance.isSome:
      font.defaultOriginY = originY.get
      font.defaultAdvance = advance.get
    else:
      state.missing.incl fpWidths
  elif vertical.kind != pkNull:
    state.missing.incl fpWidths
  font.verticals = readCidValues[3](r, state, r.entry(state, dict, "W2"))

proc loadGlyphMap(
    r: var PdfReader, state: var Loading, font: var CompositeFont, dict: PdfDict
) =
  ## Reads /CIDToGIDMap. Only a stream changes anything: a CID it covers has the glyph it
  ## says, every other CID is its own glyph number, as viewers draw it. Noted unless
  ## absent, null, /Identity or a non-empty stream.
  let map = r.find(state, dict.getOrDefault("CIDToGIDMap"))
  var usable = map.value.kind == pkNull or map.value.name == "Identity"
  if map.value.kind == pkStream:
    font.glyphMap = r.streamBytes(state, map.id).get(@[])
    usable = font.glyphMap.len > 0
  if not usable:
    state.missing.incl fpProgram

proc loadGlyphs(
    r: var PdfReader,
    state: var Loading,
    font: var CompositeFont,
    dict, descriptor: PdfDict,
) =
  font.program = r.loadProgram(state, descriptor)
  if font.program.kind == fkTrueType:
    font.characters = font.program.font.glyphCharacters
    state.spendValues(font.characters.len)
  if font.program.usesGlyphMap:
    r.loadGlyphMap(state, font, dict)
  if font.program.status != gsFound or not font.program.glyphsSound:
    state.missing.incl fpProgram

proc loadComposite*(
    r: var PdfReader, state: var Loading, dict, descendant, descriptor: PdfDict
): CompositeFont =
  ## Loads the font `dict` with the parts that its `descendant` gives.
  ##
  ## Raises `PdfUnsupportedError`, whose `feature` is the name, for an encoding by a
  ## predefined map other than Identity-H and Identity-V, and `PdfSyntaxError` without a
  ## usable encoding.
  result = CompositeFont()
  r.loadEncoding(state, result, dict)
  result.toUnicode = r.loadToUnicode(state, dict)
  r.loadMetrics(state, result, descendant)
  r.loadGlyphs(state, result, descendant, descriptor)

func embedded*(font: CompositeFont): bool =
  ## Whether the file holds a program for the font, also one that cannot be read.
  font.program.status != gsNotEmbedded

func cid(font: CompositeFont, code: CmapCode): int =
  ## A code that the encoding does not know stands for CID 0.
  font.encoding.cid(code).get(0)

func nextCode*(font: CompositeFont, text: openArray[byte], pos: int): CmapCode =
  font.encoding.nextCode(text, pos)

func widthOf(font: CompositeFont, cid: int): float64 =
  let width = font.widths.find(cid)
  result =
    if width.isSome:
      width.get[0]
    else:
      font.defaultWidth

func width*(font: CompositeFont, code: CmapCode): float64 =
  font.widthOf(font.cid(code)) / Em

func verticalMetrics*(font: CompositeFont, code: CmapCode): VerticalMetrics =
  let cid = font.cid(code)
  let stated = font.verticals.find(cid)
  result =
    if stated.isSome:
      VerticalMetrics(
        advance: stated.get[0] / Em,
        originX: stated.get[1] / Em,
        originY: stated.get[2] / Em,
      )
    else:
      VerticalMetrics(
        advance: font.defaultAdvance / Em,
        originX: font.widthOf(cid) / 2 / Em,
        originY: font.defaultOriginY / Em,
      )

func glyphNumber(font: CompositeFont, code: CmapCode): int =
  ## The glyph that the file asks for, also one past the end of the program. -1 for a CID
  ## that the program's charset lacks.
  let cid = font.cid(code)
  result =
    if 2 * cid + 1 < font.glyphMap.len:
      int(font.glyphMap[2 * cid]) shl 8 or int(font.glyphMap[2 * cid + 1])
    else:
      font.program.glyphOfCid(cid)

func glyph*(font: CompositeFont, code: CmapCode): CodeGlyph =
  if font.program.status != gsFound:
    result = CodeGlyph(status: font.program.status)
  else:
    let number = font.glyphNumber(code)
    if number in 1 ..< font.program.glyphCount:
      result = CodeGlyph(number: number, status: gsFound)

func outline*(font: CompositeFont, code: CmapCode): Option[GlyphOutline] =
  ## The shape of a code in em, that of glyph 0 for one without a glyph.
  font.program.outline(font.glyphNumber(code))

func text*(font: CompositeFont, code: CmapCode): CodeText =
  let text = font.toUnicode.textOf(code)
  if text.len > 0:
    result = CodeText(text: text, source: tsToUnicode)
  else:
    let glyph = font.glyph(code).number
    if glyph < font.characters.len:
      if font.characters[glyph] > 0:
        result = CodeText(text: $Rune(font.characters[glyph]), source: tsGuessed)
