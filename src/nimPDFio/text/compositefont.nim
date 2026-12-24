## Composite fonts (Type 0): codes of one to four bytes lead through a character map to a
## CID, the number of a character in a collection, and the CID to width and glyph.

import std/options
from std/unicode import Rune, `$`
import ../[limits, objects, reader]
import ../fonts/[cmap, sfnt]
from ../fonts/sfntcmap import unsupported
import ./[charmaps, cidvalues, fontparts, fontprogram]

type
  VerticalMetrics* = object ## How a code is set in vertical writing, in em.
    advance*: float64 ## Movement along the column, negative downwards.
    originX*, originY*: float64
      ## The point that is put on the column, counted from the glyph's horizontal origin.

  CompositeFont* = object
    encoding, toUnicode: CMap ## `toUnicode` can be nil.
    vertical*: bool ## Whether the font writes in columns.
    defaultWidth: float64
    widths: CidValues[1]
    defaultOriginY, defaultAdvance: float64
    verticals: CidValues[3] ## Advance, origin x, origin y.
    embedded*: bool
    status: GlyphStatus ## `gsFound` when CIDs can lead to glyphs, else why not.
    glyphCount: int
    ownGlyphs: bool
      ## `glyphMap` gives the glyph of a CID. Else both are the same number.
    glyphMap: seq[byte] ## Two bytes for each CID.
    characters: seq[int32] ## The character of each glyph, see `glyphCharacters`.

const Em = 1000.0 ## Units of a width in one em.

proc loadEncoding(
    r: var PdfReader, state: var Loading, font: var CompositeFont, dict: PdfDict
) =
  ## Without this map nothing tells where a code ends, so that a font without one is
  ## refused.
  let loaded = r.loadMap(dict.getOrDefault("Encoding"))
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
  let encoding = r.entry(dict, "Encoding")
  if encoding.kind == pkStream and r.entry(encoding.streamDict, "WMode").count(1) == 1:
    font.vertical = true

proc loadMetrics(
    r: var PdfReader, state: var Loading, font: var CompositeFont, dict: PdfDict
) =
  let width = r.entry(dict, "DW")
  font.defaultWidth = width.number.get(Em)
  if width.kind != pkNull and width.number.isNone:
    state.missing.incl fpWidths
  font.widths = readCidValues[1](r, state, r.entry(dict, "W"))
  font.defaultOriginY = 880
  font.defaultAdvance = -Em
  let vertical = r.entry(dict, "DW2")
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
  font.verticals = readCidValues[3](r, state, r.entry(dict, "W2"))

proc loadGlyphMap(
    r: var PdfReader, state: var Loading, font: var CompositeFont, dict: PdfDict
) =
  ## Reads /CIDToGIDMap. A name other than Identity, or a map that cannot be read, leaves
  ## the font without glyphs: taking CIDs for glyph numbers would draw wrong ones.
  let entry = dict.getOrDefault("CIDToGIDMap")
  if entry.kind != pkNull:
    let map = r.lookUp(entry)
    if map.value.kind == pkName:
      if map.value.name != "Identity": # no other name exists
        state.missing.incl fpProgram
        font.status = gsDamaged
    else:
      var data = none(seq[byte])
      if map.value.kind == pkStream:
        data = r.streamBytes(map.id)
      if data.isSome:
        font.ownGlyphs = true
        font.glyphMap = data.get
      else:
        font.status = gsDamaged

proc loadGlyphs(
    r: var PdfReader,
    state: var Loading,
    font: var CompositeFont,
    dict, descriptor: PdfDict,
) =
  let program = r.loadProgram(descriptor)
  font.status = program.status
  font.embedded = program.status != gsNotEmbedded
  if program.status == gsFound:
    font.glyphCount = program.font.glyphCount
    font.characters = program.font.glyphCharacters
    r.loadGlyphMap(state, font, dict)
  if font.status != gsFound:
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

func glyph*(font: CompositeFont, code: CmapCode): CodeGlyph =
  if font.status != gsFound:
    result = CodeGlyph(status: font.status)
  else:
    let cid = font.cid(code)
    var number = cid
    if font.ownGlyphs:
      number =
        if 2 * cid + 1 < font.glyphMap.len:
          int(font.glyphMap[2 * cid]) shl 8 or int(font.glyphMap[2 * cid + 1])
        else:
          0
    if number in 1 ..< font.glyphCount:
      result = CodeGlyph(number: number, status: gsFound)

func text*(font: CompositeFont, code: CmapCode): CodeText =
  let text = font.toUnicode.textOf(code)
  if text.len > 0:
    result = CodeText(text: text, source: tsToUnicode)
  else:
    let glyph = font.glyph(code).number
    if glyph < font.characters.len:
      if font.characters[glyph] > 0:
        result = CodeText(text: $Rune(font.characters[glyph]), source: tsGuessed)
