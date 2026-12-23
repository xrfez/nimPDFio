## What the modules of a font share: the answers a font gives for a code, and careful
## reading of the values in its dictionaries.

import std/[math, options]
import ../[filters, limits, objects, reader]

type
  FontKind* = enum
    ## The kinds of fonts. `$` gives the /Subtype, that of the descendant for a composite
    ## font: the last two.
    ftType1 = "Type1"
    ftMmType1 = "MMType1"
    ftTrueType = "TrueType"
    ftType3 = "Type3"
    ftCidType0 = "CIDFontType0"
    ftCidType2 = "CIDFontType2"

  FontPart* = enum ## A part of a font that can be missing, damaged or not read here.
    fpSubtype = "kind of font"
    fpProgram = "font program"
    fpEncoding = "encoding"
    fpToUnicode = "Unicode map"
    fpWidths = "widths"

  TextSource* = enum ## Where the text of a code comes from.
    tsNone ## Nothing says what the code means.
    tsToUnicode ## The font's /ToUnicode map.
    tsEncoding ## A glyph name of the font's encoding or of its program.
    tsGuessed
      ## Likely, but not said by the file: from the shape's place in the program's
      ## Unicode table, from an encoding the file does not name, or only a part of it.

  CodeText* = object ## The text of a code.
    text*: string ## UTF-8, one character or several. Empty only for `tsNone`.
    source*: TextSource

  GlyphStatus* = enum ## Whether a code has a glyph number, or why it has none.
    gsNoGlyph ## The font program has no glyph for the code.
    gsFound
    gsNotEmbedded ## The file holds no program for the font.
    gsUnsupported
      ## The program is of a kind not read here: CFF, Type 1, WOFF, or the drawings of a
      ## Type 3 font.
    gsDamaged ## The program, or the map that leads to its glyphs, cannot be read.

  CodeGlyph* = object ## The glyph of a code.
    number*: int ## The glyph in the embedded font program. 0 unless found.
    status*: GlyphStatus

  Loading* = object ## What the reading of one font has met so far.
    missing*: set[FontPart]
    entriesLeft*: int

proc spend*(state: var Loading, entries: int) =
  ## Counts work on the font's lists against `maxFontEntries`.
  if entries > state.entriesLeft:
    raise limitError("maxFontEntries")
  state.entriesLeft -= entries

func weight(value: PdfObject): int =
  ## How much there is to copy in a value, counted in elements and bytes.
  result = 1
  case value.kind
  of pkArray:
    for item in value.arrayVal:
      result += weight(item)
  of pkDict:
    for _, item in value.dictVal:
      result += weight(item)
  of pkStream:
    for _, item in value.streamDict:
      result += weight(item)
  of pkString:
    result += value.strVal.len
  of pkName:
    result += string(value.nameVal).len
  of pkNull, pkBool, pkInt, pkReal, pkRef:
    discard

proc element*(r: var PdfReader, state: var Loading, value: PdfObject): PdfObject =
  ## An element of a list, with a reference followed. A short list can refer to one large
  ## object many times, so that what each reference copies is counted.
  if value.kind == pkRef:
    result = r.lookUp(value).value
    state.spend(weight(result))
  else:
    result = value

func number*(value: PdfObject): Option[float64] =
  case value.kind
  of pkInt:
    result = some(float64(value.intVal))
  of pkReal:
    result = some(value.realVal)
  else:
    result = none(float64)

func count*(value: PdfObject, last: int32): int =
  ## A whole number from 0 to `last`, also one written as `32.0`. Else -1.
  let read = value.number.get(-1)
  result =
    if read >= 0 and read <= float64(last) and read == trunc(read):
      int(read)
    else:
      -1

func name*(value: PdfObject): string =
  ## The bytes of a name, "" for any other value.
  if value.kind == pkName:
    result = string(value.nameVal)

proc entry*(r: var PdfReader, dict: PdfDict, key: string): PdfObject =
  ## The value of a key, with references followed. A stream comes without its data.
  r.lookUp(dict.getOrDefault(key)).value

proc dictAt*(r: var PdfReader, dict: PdfDict, key: string): PdfDict =
  ## The dictionary of a key, empty when there is none.
  let value = r.entry(dict, key)
  if value.kind == pkDict:
    result = value.dictVal

proc streamBytes*(r: var PdfReader, at: PdfRef): Option[seq[byte]] =
  ## The unpacked data of a stream, none when it cannot be unpacked at all.
  try:
    result = some(r.decoded(at))
  except PdfSyntaxError, PdfUnsupportedError:
    result = none(seq[byte])
