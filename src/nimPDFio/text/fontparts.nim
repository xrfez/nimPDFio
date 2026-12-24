## What the modules of a font share: careful reading of the values in its dictionaries,
## and the record of the parts found at fault.

import std/[math, options]
import ../[filters, limits, objects, reader]
import ../fonts/codes

export CodeGlyph, CodeText, FontKind, FontPart, GlyphStatus, TextSource

type Loading* = object ## What the reading of one font has met so far.
  missing*: set[FontPart]
  entriesLeft*: int
  valuesLeft*: int ## What of `maxResourceValues` the font may still take.
  bytesLeft*: int ## How much the streams of the font may still unpack to.

proc spendValues*(state: var Loading, values: int) =
  ## Counts against `maxResourceValues` alone what is no entry of the font's lists: an
  ## object read through a reference, and the table of the characters of its glyphs.
  if values > state.valuesLeft:
    raise limitError("maxResourceValues")
  state.valuesLeft -= values

proc spend*(state: var Loading, entries: int) =
  ## Counts work on the font's lists against `maxFontEntries` and `maxResourceValues`.
  if entries > state.entriesLeft:
    raise limitError("maxFontEntries")
  state.spendValues(entries)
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

proc find*(r: var PdfReader, state: var Loading, value: sink PdfObject): PdfFound =
  ## What `value` is or refers to, as `lookUp` finds it. A reference is read anew each
  ## time, with all that its object holds, so that counts against `maxResourceValues`:
  ## many fonts can name one large object, whatever they use of it.
  let named = value.kind == pkRef
  result = r.lookUp(value)
  if named:
    state.spendValues(weight(result.value))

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

proc entry*(
    r: var PdfReader, state: var Loading, dict: PdfDict, key: string
): PdfObject =
  ## The value of a key, with references followed and counted as `find` does. A stream
  ## comes without its data.
  r.find(state, dict.getOrDefault(key)).value

proc dictAt*(
    r: var PdfReader, state: var Loading, dict: PdfDict, key: string
): PdfDict =
  ## The dictionary of a key, empty when there is none.
  let value = r.entry(state, dict, key)
  if value.kind == pkDict:
    result = value.dictVal

proc streamBytes*(r: var PdfReader, state: var Loading, at: PdfRef): Option[seq[byte]] =
  ## The unpacked data of a stream, none when it cannot be unpacked at all. Counts it
  ## against `maxDecodedStreamBytes`, which all streams of a font share.
  try:
    result = some(r.decoded(at))
  except PdfSyntaxError, PdfUnsupportedError:
    result = none(seq[byte])
  if result.isSome:
    if result.get.len > state.bytesLeft:
      raise limitError("maxDecodedStreamBytes")
    state.bytesLeft -= result.get.len
