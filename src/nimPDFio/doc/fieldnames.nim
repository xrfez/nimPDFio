## The full names of form fields: the `/T` of each level from the root down, joined by
## dots.

import std/tables
import ../[limits, objects, reader, textstring]
import ./[annotwalk, nametree]

type
  Level = ref object ## A field or widget, as far as names go. Nil is none.
    hasName: bool ## It has a `/T` that is text, which can be empty.
    name: string
    isWrong: bool ## Its `/T` is mended or is no text.
    parent: PdfRef ## Its number is 0 when `/Parent` is no reference.
    inline: Level ## A `/Parent` written in the dictionary itself.

  FieldNames* = object
    ## The parents of the fields looked up so far. Starts empty. Use one for all the
    ## widgets of a page, with the same `Lookups`.
    parents: Table[PdfRef, Level]
      ## A parent has many fields, and counting it for each would refuse a sound form.

proc readLevel(r: var PdfReader, seen: var Lookups, dict: PdfDict): Level =
  result = Level()
  let text = r.entry(seen, dict, "T")
  if text.kind == pkString:
    var decoded = decodeTextString(text.strVal)
    result.hasName = true
    result.isWrong = decoded.repaired
    result.name = move(decoded.text)
  else:
    result.isWrong = text.kind != pkNull
  let parent = dict.getOrDefault("Parent")
  if parent.kind == pkRef:
    result.parent = parent.refVal
  elif parent.kind == pkDict:
    result.inline = r.readLevel(seen, parent.dictVal)

proc parentOf(
    fields: var FieldNames, r: var PdfReader, seen: var Lookups, level: Level
): Level =
  ## The level above, or nil when there is none that is a dictionary.
  if level.parent.num == 0:
    result = level.inline
  elif level.parent in fields.parents:
    result = fields.parents.getOrDefault(level.parent)
  else:
    result = nil
    let found = seen.peek(r, toPdf(level.parent)).value
    if found.kind == pkDict:
      result = r.readLevel(seen, found.dictVal)
    fields.parents[level.parent] = result

proc fieldName*(
    fields: var FieldNames,
    r: var PdfReader,
    seen: var Lookups,
    id: PdfRef,
    dict: PdfDict,
    faults: var set[AnnotationFault],
): string =
  ## Returns the full name of the field of the widget `dict`, the object `id`. A level
  ## without a `/T` adds nothing, so a widget that is no field of its own has the name of
  ## its parent. An empty `/T` is a level, so two dots can meet, but one at the lower end
  ## adds nothing. A dot within a `/T` stays as written.
  ## Sets `anTextWrong` for a `/T` that is mended or is no text, and `anNameWrong` when a
  ## level is its own ancestor or there are more than `maxDepth` of them, the widget
  ## counted. The name then has the levels up to there.
  ## Raises like `peek`.
  let most = min(r.limits.maxDepth, MaxPdfDepth)
  var
    levels = @[r.readLevel(seen, dict)]
    met = @[id]
  while true:
    let below = levels[^1]
    if below.parent.num != 0 and below.parent in met:
      faults.incl anNameWrong
      break
    let above = fields.parentOf(r, seen, below)
    if above == nil:
      break
    if levels.len >= most:
      faults.incl anNameWrong
      break
    met.add below.parent
    levels.add above

  for level in levels:
    if level.isWrong:
      faults.incl anTextWrong

  # qpdf gives an empty name a dot of its own, but none at the lower end.
  var lowest = 0
  while lowest < levels.len and levels[lowest].name.len == 0:
    inc lowest
  result = ""
  var isFirst = true
  for i in countdown(levels.high, lowest):
    if levels[i].hasName:
      if not isFirst:
        result.add '.'
      result.add levels[i].name
      isFirst = false
