## Loads the character maps that a font refers to, with the maps these build on.

import std/options
import ../[limits, objects, reader]
import ../fonts/cmap
import ./fontparts

type LoadedMap* = object
  map*: CMap ## nil when nothing of it can be used.
  sound*: bool ## False when something was left out, of this map or one it builds on.
  unknown*: string
    ## The name of a predefined map that is needed and not known here, or "".

proc parsed(r: PdfReader, data: openArray[byte]): CMap =
  ## Reads a map within the reader's limits, nil when the data holds none.
  try:
    result = parseCmap(data, r.limits.maxCmapEntries, r.limits.maxCmapTextBytes)
  except PdfSyntaxError:
    result = nil
  except PdfLimitError as error:
    raise limitError(
      if error.limit == "maxTextBytes": "maxCmapTextBytes" else: "maxCmapEntries"
    )

proc load(
    r: var PdfReader, state: var Loading, value: PdfObject, path: var seq[PdfRef]
): LoadedMap =
  ## `path` holds the maps that led here: a map among its own parents is damage.
  let found = r.find(state, value)
  result = LoadedMap(map: nil)
  if found.value.kind == pkName:
    let known = predefinedCmap(found.value.name)
    if known.isSome:
      result = LoadedMap(map: known.get, sound: true)
    else:
      result.unknown = found.value.name
  elif found.value.kind == pkStream and found.id notin path:
    if path.len >= r.limits.maxReferenceHops:
      raise limitError("maxReferenceHops")
    path.add found.id
    let data = r.streamBytes(state, found.id)
    if data.isSome:
      result.map = r.parsed(data.get)
    if result.map != nil:
      var aboveSound = true
      var parent = found.value.streamDict.getOrDefault("UseCMap")
      if parent.kind == pkNull and result.map.usecmap.len > 0:
        parent = toPdf(PdfName(result.map.usecmap))
      if parent.kind != pkNull:
        let above = r.load(state, parent, path)
        result.unknown = above.unknown
        aboveSound = above.sound
        if above.map != nil:
          result.map = result.map.withParent(above.map)
      # Asked last: a map can lack code spaces that the one above it has.
      result.sound = aboveSound and not result.map.repaired

proc loadMap*(r: var PdfReader, state: var Loading, value: PdfObject): LoadedMap =
  ## Loads a map given by name or as a stream. Raises `PdfLimitError` when a map, or the
  ## chain of maps it builds on, exceeds a limit.
  var path: seq[PdfRef] = @[]
  result = r.load(state, value, path)

proc loadToUnicode*(r: var PdfReader, state: var Loading, font: PdfDict): CMap =
  ## Loads the /ToUnicode map of a font, nil when it has none that can be used.
  let value = font.getOrDefault("ToUnicode")
  result = nil
  if value.kind != pkNull:
    let loaded = r.loadMap(state, value)
    # A predefined map has CIDs and no text, so one named here says nothing.
    if r.find(state, value).value.kind == pkStream:
      result = loaded.map
    if result == nil or not loaded.sound:
      state.missing.incl fpToUnicode

func textOf*(map: CMap, code: CmapCode): string =
  ## The text of a code, "" when the map has none, as a nil map. Files write two-byte entries for
  ## one-byte codes, so an entry of the same value and another length counts as well.
  result = map.text(code).get("")
  for size in 1 .. 4:
    if result.len == 0 and size != code.size:
      result = map.text(CmapCode(value: code.value, size: size)).get("")
