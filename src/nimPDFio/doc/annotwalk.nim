## The rules for the annotations of a page: which entries of `/Annots` count, and what
## their kind, box, flags and look are.

import std/[math, options, sequtils]
import ../[limits, objects, reader]
import ../read/objectstream
import ./[catalog, nametree, pages]

type
  AnnotationKind* = enum ## `$` gives the `/Subtype`.
    akOther = "" ## A kind without a value here, or none given.
    akText = "Text"
    akLink = "Link"
    akFreeText = "FreeText"
    akLine = "Line"
    akSquare = "Square"
    akCircle = "Circle"
    akPolygon = "Polygon"
    akPolyLine = "PolyLine"
    akHighlight = "Highlight"
    akUnderline = "Underline"
    akSquiggly = "Squiggly"
    akStrikeOut = "StrikeOut"
    akCaret = "Caret"
    akStamp = "Stamp"
    akInk = "Ink"
    akPopup = "Popup"
    akFileAttachment = "FileAttachment"
    akWidget = "Widget"
    akRedact = "Redact"
    akWatermark = "Watermark"

  AnnotationFlag* = enum ## What `/F` says, in the order of its bits.
    afInvisible ## Hides an annotation of a kind that the viewer does not know.
    afHidden ## Neither shown nor printed.
    afPrint ## Printed. Without it an annotation shows on the screen only.
    afNoZoom ## Keeps its size at any zoom.
    afNoRotate ## Stays upright on a turned page.
    afNoView ## Not shown on the screen, but it can be printed.
    afReadOnly ## Does not react to the user.
    afLocked ## Cannot be moved, changed or deleted.
    afToggleNoView ## `afNoView` is reversed while the mouse is over it.
    afLockedContents ## Its text cannot be changed.

  AppearanceState* = enum ## Which look the file gives an annotation.
    asNone ## No usable one, or a popup, which never has one.
    asOff ## The state `/Off` without a picture, as of a box that is not ticked.
    asPainted ## A picture.

  AnnotationUse* = enum ## Which annotations of a page a drawing of it shows.
    auNone ## None, only the content of the page.
    auView ## Those that show on the screen.
    auPrint ## Those that are printed.

  AnnotationFault* = enum
    ## What was wrong with an annotation. The text says it to a user.
    anBoxWrong = "its place on the page is missing or is not four numbers"
    anKindMissing = "the file does not say of what kind it is"
    anAreasWrong = "the areas in its box are not wholly usable"
    anStateWrong = "the file gives no usable picture of how it looks"
    anTextWrong =
      "what is written in it, its author, date or field name is not readable text"
    anColorWrong = "its colour is not one, three or four numbers from 0 to 1"
    anNameWrong = "the name of its field goes in a circle or has too many levels"

  AnnotationEntry* = tuple[id: PdfRef, dict: PdfDict]
    ## An annotation as written. Its number is 0 when it is written in the list itself.

  AnnotationList* = object ## What `/Annots` of a page holds, still to be looked up.
    values*: seq[PdfObject]
    isWrong*: bool ## It is there, but is no array that can be read.
    id: PdfRef ## Its own number, 0 when it is written in the page.
    holder: int32 ## For notes: its number, or else that of the page.

  Appearance* = object ## The look of an annotation.
    state*: AppearanceState
    form*: PdfRef ## The form that draws it, when `state` is `asPainted`.

  AnnotationLook* = object ## What a drawing of the page takes from an annotation.
    isShown*: bool ## `form` is to be painted into `box`.
    form*: PdfRef
    box*: PdfBox
    layer*: PdfObject ## Its `/OC`, as written. Null when it belongs to no layer.
    blends*: bool ## It asks for a blend mode of its own.
    lacks*: bool
      ## The file has it show, but it cannot be painted, or not quite as the file has it.

proc entry*(
    r: var PdfReader, seen: var Lookups, dict: PdfDict, key: string
): PdfObject =
  ## Looks up an entry of an annotation. Null when it is absent or cannot be read.
  seen.peek(r, dict.getOrDefault(key)).value

proc readNumber(r: var PdfReader, seen: var Lookups, value: PdfObject): float64 =
  ## NaN stands for what is no number, as the lexer never gives one.
  let found = seen.peek(r, value).value
  case found.kind
  of pkInt:
    float64(found.intVal)
  of pkReal:
    found.realVal
  else:
    NaN

proc readNumbers*(
    r: var PdfReader, seen: var Lookups, values: openArray[PdfObject]
): seq[float64] =
  ## Reads the numbers of an array. NaN stands for each value that is no number.
  result = newSeqOfCap[float64](values.len)
  for value in values:
    result.add r.readNumber(seen, value)

proc readList*(r: var PdfReader, seen: var Lookups, page: PdfPage): AnnotationList =
  ## Finds the annotations of a page, in paint order. One that is listed twice is there
  ## twice, as it is painted twice. A page without a list has an empty one. What is there
  ## and is no array is noted.
  let written = page.dict.getOrDefault("Annots")
  var found = seen.peek(r, written)
  result = AnnotationList(
    id: found.id, holder: if found.id.num != 0: found.id.num else: page.id.num
  )
  if found.value.kind == pkArray:
    result.values = move(found.value.arrayVal)
  elif written.kind != pkNull:
    result.isWrong = true
    r.addNote(nkAnnotationList, result.holder)

proc readEntry*(
    r: var PdfReader, seen: var Lookups, list: AnnotationList, value: sink PdfObject
): Option[AnnotationEntry] =
  ## Looks up one of the values of `list`. None, with a note, for what is no dictionary.
  result = none(AnnotationEntry)
  var found = seen.peek(r, value)
  if found.value.kind == pkDict:
    # Peek counted a reference. A referenced list already holds an inline entry.
    if found.id.num == 0 and list.id.num == 0:
      seen.count(r, found.value.memoryBytes)
    result = some((found.id, move(found.value.dictVal)))
  else:
    r.addNote(nkAnnotationList, if found.id.num != 0: found.id.num else: list.holder)

proc readEntries*(
    r: var PdfReader, seen: var Lookups, page: PdfPage
): seq[AnnotationEntry] =
  ## Lists the annotations of a page as `readList` finds them and `readEntry` reads them.
  result = @[]
  var list = r.readList(seen, page)
  for value in list.values.mitems:
    var entry = r.readEntry(seen, list, move(value))
    if entry.isSome:
      result.add move(entry.get)

proc readSubtype*(
    r: var PdfReader, seen: var Lookups, dict: PdfDict, faults: var set[AnnotationFault]
): string =
  ## Returns the name of the kind. Empty, with a fault, when the file gives none.
  let name = r.entry(seen, dict, "Subtype")
  result =
    if name.kind == pkName:
      string(name.nameVal)
    else:
      ""
  if result.len == 0:
    faults.incl anKindMissing

func kindOf*(subtype: string): AnnotationKind =
  result = akOther
  for kind in AnnotationKind:
    if $kind == subtype:
      result = kind

proc readBox*(
    r: var PdfReader, seen: var Lookups, dict: PdfDict, faults: var set[AnnotationFault]
): Option[PdfBox] =
  ## Reads `/Rect`, of which any two opposite corners are accepted. None without a fault
  ## is a box without an area, such as that of an invisible signature.
  result = none(PdfBox)
  var sides: seq[float64] = @[]
  let rect = r.entry(seen, dict, "Rect")
  if rect.kind == pkArray and rect.arrayVal.len == 4:
    sides = r.readNumbers(seen, rect.arrayVal)
  if sides.len == 0 or sides.anyIt(it.isNaN):
    faults.incl anBoxWrong
  else:
    let box = PdfBox(
      left: min(sides[0], sides[2]),
      bottom: min(sides[1], sides[3]),
      right: max(sides[0], sides[2]),
      top: max(sides[1], sides[3]),
    )
    if box.left < box.right and box.bottom < box.top:
      result = some(box)

proc readFlags*(
    r: var PdfReader, seen: var Lookups, dict: PdfDict
): set[AnnotationFlag] =
  ## None for a `/F` that is no whole number. A negative one is taken by its bits.
  result = {}
  let bits = r.entry(seen, dict, "F").wholeNumber.get(0)
  for flag in AnnotationFlag:
    if (bits and (1'i64 shl ord(flag))) != 0:
      result.incl flag

proc isBorderless(r: var PdfReader, seen: var Lookups, dict: PdfDict): bool =
  ## Whether a link asks for no border. `/BS` counts before `/Border`.
  var width = NaN
  let style = r.entry(seen, dict, "BS")
  if style.kind == pkDict:
    width = r.readNumber(seen, style.dictVal.getOrDefault("W"))
  if width.isNaN:
    let border = r.entry(seen, dict, "Border")
    if border.kind == pkArray and border.arrayVal.len > 2:
      width = r.readNumber(seen, border.arrayVal[2])
  # Not true for NaN: a border without a width is 1 wide.
  result = width <= 0

proc readState(r: var PdfReader, seen: var Lookups, dict, looks: PdfDict): Appearance =
  ## Picks the look in `/N`, of several the one that `/AS` names. A look that is not
  ## there is never replaced by another one, which could show a ticked box as empty.
  result = Appearance(state: asNone)
  let normal = seen.peek(r, looks.getOrDefault("N"))
  if normal.value.kind == pkStream:
    result = Appearance(state: asPainted, form: normal.id)
  elif normal.value.kind == pkDict:
    let state = r.entry(seen, dict, "AS")
    if state.kind == pkName:
      let look = seen.peek(r, normal.value.dictVal.getOrDefault(string(state.nameVal)))
      if look.value.kind == pkStream:
        result = Appearance(state: asPainted, form: look.id)
      elif look.value.kind == pkNull and string(state.nameVal) == "Off":
        # The format lets a writer leave this one out.
        result.state = asOff

proc readAppearance*(
    r: var PdfReader,
    seen: var Lookups,
    dict: PdfDict,
    kind: AnnotationKind,
    box: Option[PdfBox],
    faults: var set[AnnotationFault],
): Appearance =
  ## Tells which look there is. Its absence is a fault where something should show: not
  ## in a popup, in a box without an area, or in a link without a border. Call it after
  ## `readBox`, with the same `faults`.
  result = Appearance(state: asNone)
  if kind != akPopup:
    let looks = r.entry(seen, dict, "AP")
    if looks.kind == pkDict:
      result = r.readState(seen, dict, looks.dictVal)
    let
      isFlat = box.isNone and anBoxWrong notin faults
      isPlainLink =
        kind == akLink and looks.kind == pkNull and r.isBorderless(seen, dict)
    if result.state == asNone and not isFlat and not isPlainLink:
      faults.incl anStateWrong

# What a drawing takes

func isShown(
    kind: AnnotationKind, flags: set[AnnotationFlag], use: AnnotationUse
): bool =
  ## Whether the file has it show. The window of a popup is the viewer's own.
  let isWanted =
    case use
    of auNone:
      false
    of auView:
      afNoView notin flags
    of auPrint:
      afPrint in flags
  result =
    isWanted and afHidden notin flags and kind != akPopup and
    not (kind == akOther and afInvisible in flags)

proc hasStaleFields*(r: var PdfReader, seen: var Lookups): bool =
  ## Whether the file asks for new looks of its form fields (`/NeedAppearances`), so that
  ## those it has may show an older value.
  result = false
  try:
    let form = r.entry(seen, r.catalog.dict, "AcroForm")
    if form.kind == pkDict:
      let flag = r.entry(seen, form.dictVal, "NeedAppearances")
      result = flag.kind == pkBool and flag.boolVal
  except PdfUnsupportedError:
    discard # The fields themselves can be sound, so nothing is lost for them.

proc readLook*(
    r: var PdfReader,
    seen: var Lookups,
    page: PdfPage,
    dict: PdfDict,
    use: AnnotationUse,
    staleFields: bool,
): AnnotationLook =
  ## Tells what a drawing of `page` paints for the annotation `dict`, one of its own.
  ## `staleFields` is what `hasStaleFields` says of the file.
  result = AnnotationLook()
  var faults: set[AnnotationFault] = {}
  let
    kind = kindOf(r.readSubtype(seen, dict, faults))
    flags = r.readFlags(seen, dict)
  if isShown(kind, flags, use):
    let
      box = r.readBox(seen, dict, faults)
      look = r.readAppearance(seen, dict, kind, box, faults)
    result.lacks = faults * {anBoxWrong, anStateWrong} != {}
    if box.isSome and look.state == asPainted:
      let
        mode = r.entry(seen, dict, "BM")
        staysUpright = kind == akText or afNoRotate in flags
      result.isShown = true
      result.form = look.form
      result.box = box.get
      result.layer = dict.getOrDefault("OC")
      result.blends =
        mode.kind != pkNull and
        not (mode.kind == pkName and string(mode.nameVal) in ["Normal", "Compatible"])
      result.lacks =
        (staysUpright and page.rotation != 0) or (kind == akWidget and staleFields)
