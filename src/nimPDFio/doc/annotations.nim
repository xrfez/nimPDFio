## Lists what stands on a page beside its content: links, form fields, stamps and notes.

import std/[fenv, options, sequtils]
import ../[geometry, objects, reader, textstring]
import ../paint/color
import ./[annotwalk, fieldnames, info, nametree, pages, targets]

type
  Quad* = array[4, Point]
    ## A four-sided area in the page's units. The corners stand in order around the edge,
    ## whichever order the file has.

  Annotation* = object ## One thing that stands on a page. Construct with `annotations`.
    id*: PdfRef ## Its number is 0 when it is written in the list itself.
    dict*: PdfDict ## Its entries as written, also those that have no field here.
    kind*: AnnotationKind
    subtype*: string
      ## The name that the file gives the kind, also when that is `akOther`. Empty when
      ## it gives none (`anKindMissing`).
    box*: Option[PdfBox]
      ## In the page's units, like `cropBox`. None when the file gives no usable one
      ## (`anBoxWrong`), and without that fault when the box has no area, as an invisible
      ## signature has.
    areas*: seq[Quad]
      ## Where in the box a link reacts, or which text is marked. Empty means all of it.
    flags*: set[AnnotationFlag]
      ## Empty when the file's `/F` is no whole number, which is no fault.
    target*: Target ## Where a click leads. `tgNone` without faults is nowhere.
    appearance*: AppearanceState
      ## Tells of the look alone: `box` and `flags` can still keep it from showing.
    contents*: string
      ## What is written in it (`/Contents`), in valid UTF-8, with the line ends of the
      ## file: CR, LF or CR LF.
    author*: string
      ## Who made it (`/T`), in valid UTF-8. Empty for a form field (`akWidget`), where
      ## `/T` is the name of the field.
    modified*: DocumentDate
      ## When it was last changed (`/M`). The format allows any text, so one without a
      ## `date` is no fault.
    color*: Option[Rgb]
      ## `/C`, converted from grey, RGB or CMYK. None when the file gives no colour, as
      ## with an empty `/C`, and when `/C` is anything else than 1, 3 or 4 numbers from 0
      ## to 1 (`anColorWrong`).
    field*: string
      ## The full name of the form field, for `akWidget`: the `/T` of each level from the
      ## root down, joined by dots, in valid UTF-8. A dot within a `/T` stays as written, and
      ## an empty `/T` between others leaves two dots.
      ## Empty for other kinds, and when no level has a `/T`.
      ## With `anNameWrong` the levels above are missing: only those next to the field stand.
    faults*: set[AnnotationFault]
      ## What was wrong with it. Empty for a sound one. What is wrong with `target` is in
      ## the faults of that.

func inOrder(corners: Quad): Quad =
  ## Puts the corners in order around the edge, from the first one on. The standard asks for
  ## that order, but most programs write the upper two and then the lower two.
  func area(q: Quad): float64 =
    # Twice the area. It is largest for the order whose sides do not cross.
    result = 0
    for i, a in q:
      let b = q[(i + 1) mod q.len]
      result += float64(a.x) * float64(b.y) - float64(b.x) * float64(a.y)
    result = abs(result)

  result = corners
  for order in [[0, 1, 3, 2], [0, 2, 1, 3]]:
    let other =
      [corners[order[0]], corners[order[1]], corners[order[2]], corners[order[3]]]
    if other.area > result.area:
      result = other

func holds(box: PdfBox, numbers: openArray[float64]): bool =
  ## Whether all points, given as x and y in turn, are in the box or on its edge.
  result = true
  for i in countup(0, numbers.len - 2, 2):
    if numbers[i] notin box.left .. box.right or
        numbers[i + 1] notin box.bottom .. box.top:
      result = false

proc readAreas(r: var PdfReader, seen: var Lookups, item: var Annotation) =
  ## Reads `/QuadPoints`, once the kind and the box of `item` are known.
  const
    PerQuad = 8
    Most = float64(maximumPositiveValue(float32)) ## What a `Point` can hold.
  let points = r.entry(seen, item.dict, "QuadPoints")
  if points.kind == pkArray:
    let numbers = r.readNumbers(seen, points.arrayVal)
    var isInside = true
    if numbers.len mod PerQuad != 0:
      item.faults.incl anAreasWrong
    for start in countup(0, numbers.len - PerQuad, PerQuad):
      var quad: Quad
      var isUsable = true
      for i, corner in quad.mpairs:
        let (x, y) = (numbers[start + 2 * i], numbers[start + 2 * i + 1])
        # Not true for NaN, which stands for what is no number.
        if abs(x) <= Most and abs(y) <= Most:
          corner = Point(x: float32(x), y: float32(y))
        else:
          isUsable = false
      if not isUsable:
        item.faults.incl anAreasWrong
      else:
        item.areas.add quad.inOrder
        if item.box.isSome:
          isInside =
            isInside and
            item.box.get.holds(numbers.toOpenArray(start, start + PerQuad - 1))
    if item.kind == akLink and not isInside:
      # The format then has the whole box react.
      item.areas = @[]
      item.faults.incl anAreasWrong
  elif points.kind != pkNull:
    item.faults.incl anAreasWrong

proc readText(
    r: var PdfReader,
    seen: var Lookups,
    dict: PdfDict,
    key: string,
    faults: var set[AnnotationFault],
): string =
  ## Reads a text string. Empty when absent, and with a fault for what is none.
  result = ""
  let value = r.entry(seen, dict, key)
  if value.kind == pkString:
    var decoded = decodeTextString(value.strVal)
    if decoded.repaired:
      faults.incl anTextWrong
    result = move(decoded.text)
  elif value.kind != pkNull:
    faults.incl anTextWrong

proc readColor(
    r: var PdfReader, seen: var Lookups, dict: PdfDict, faults: var set[AnnotationFault]
): Option[Rgb] =
  ## Reads `/C`, where the count of numbers names the colour space. No numbers mean no
  ## colour.
  result = none(Rgb)
  let value = r.entry(seen, dict, "C")
  # The length is checked first, so that a long array is never read.
  if value.kind == pkArray and value.arrayVal.len in {0, 1, 3, 4}:
    let numbers = r.readNumbers(seen, value.arrayVal)
    if not numbers.allIt(it in 0.0 .. 1.0):
      faults.incl anColorWrong
    elif numbers.len > 0:
      let space =
        case numbers.len
        of 1: DeviceGray
        of 3: DeviceRgb
        else: DeviceCmyk
      var color = Rgb()
      # Only a tint space can lack a colour.
      discard space.toRgb(numbers, color)
      result = some(color)
  elif value.kind != pkNull:
    faults.incl anColorWrong

proc annotations*(
    r: var PdfReader, pages: PdfPages, names: var PdfNames, page: PdfPage
): seq[Annotation] =
  ## Lists the annotations of a page in the order in which they are painted, hidden ones
  ## too. `pages`, `names` and `page` must belong to the same reader. Use one `names` for
  ## all pages of a file, so that its named places are read once.
  ## What is wrong with an annotation is told by its `faults`, and the usable rest is there
  ## all the same. An entry of `/Annots` that is no dictionary, or cannot be read, is left
  ## out with the note `nkAnnotationList`, and so is an `/Annots` that is no array. One that
  ## is listed twice is there twice.
  ## Raises `PdfLimitError` when the list with its texts and field names and all that was
  ## looked up for it exceeds `maxTargetBytes`, or when that is so for its targets and the named
  ## places of the file. An annotation in the page counts like one behind a reference. A
  ## referenced list is not counted again, and one listed twice is counted twice. Each call
  ## starts that count anew. Raises `PdfSyntaxError` when a target needs the catalog and the file
  ## has none, and `PdfUnsupportedError` like `lookUp`.
  result = @[]
  var seen = Lookups()
  names.startPage()
  var entries = r.readEntries(seen, page)
  var fields = FieldNames()
  for entry in entries.mitems:
    var item = Annotation(id: entry.id, dict: move(entry.dict))
    item.subtype = r.readSubtype(seen, item.dict, item.faults)
    item.kind = kindOf(item.subtype)
    item.box = r.readBox(seen, item.dict, item.faults)
    r.readAreas(seen, item)
    item.flags = r.readFlags(seen, item.dict)
    item.appearance =
      r.readAppearance(seen, item.dict, item.kind, item.box, item.faults).state
    item.target = r.target(pages, names, item.dict)
    item.contents = r.readText(seen, item.dict, "Contents", item.faults)
    if item.kind == akWidget:
      item.field = fields.fieldName(r, seen, item.id, item.dict, item.faults)
    else:
      item.author = r.readText(seen, item.dict, "T", item.faults)
    item.modified = r.readText(seen, item.dict, "M", item.faults).toDocumentDate
    item.color = r.readColor(seen, item.dict, item.faults)
    # The areas take less than the numbers that they were read from. The texts are new
    # strings, up to three times as long as the file's.
    let texts =
      item.contents.len + item.author.len + item.modified.text.len + item.field.len
    seen.count(r, sizeof(Annotation) + item.subtype.len + item.target.textBytes + texts)
    result.add move(item)
