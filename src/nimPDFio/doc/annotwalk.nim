## The rules for the annotations of a page: which entries of `/Annots` count, and what
## their kind, box, flags and look are.

import std/[math, options, sequtils]
import ../[objects, reader]
import ../read/objectstream
import ./[nametree, pages]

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

  AnnotationFault* = enum
    ## What was wrong with an annotation. The text says it to a user.
    anBoxWrong = "its place on the page is missing or is not four numbers"
    anKindMissing = "the file does not say of what kind it is"
    anAreasWrong = "the areas in its box are not wholly usable"
    anStateWrong = "the file gives no usable picture of how it looks"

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

proc readEntries*(
    r: var PdfReader, seen: var Lookups, page: PdfPage
): seq[tuple[id: PdfRef, dict: PdfDict]] =
  ## Lists the annotations of a page in paint order. One that is listed twice is there
  ## twice, as it is painted twice. What is no dictionary is left out with a note.
  result = @[]
  let written = page.dict.getOrDefault("Annots")
  var list = seen.peek(r, written)
  let holder = if list.id.num != 0: list.id.num else: page.id.num
  if list.value.kind == pkArray:
    for value in list.value.arrayVal.mitems:
      var found = seen.peek(r, move(value))
      if found.value.kind == pkDict:
        # Peek counted a reference. A referenced list already holds an inline entry.
        if found.id.num == 0 and list.id.num == 0:
          seen.count(r, found.value.memoryBytes)
        result.add (found.id, move(found.value.dictVal))
      else:
        r.addNote(nkAnnotationList, if found.id.num != 0: found.id.num else: holder)
  elif written.kind != pkNull:
    r.addNote(nkAnnotationList, holder)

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

proc readState(
    r: var PdfReader, seen: var Lookups, dict, looks: PdfDict
): AppearanceState =
  ## Picks the look in `/N`, of several the one that `/AS` names. A look that is not
  ## there is never replaced by another one, which could show a ticked box as empty.
  result = asNone
  let normal = r.entry(seen, looks, "N")
  if normal.kind == pkStream:
    result = asPainted
  elif normal.kind == pkDict:
    let state = r.entry(seen, dict, "AS")
    if state.kind == pkName:
      let look = r.entry(seen, normal.dictVal, string(state.nameVal))
      if look.kind == pkStream:
        result = asPainted
      elif look.kind == pkNull and string(state.nameVal) == "Off":
        # The format lets a writer leave this one out.
        result = asOff

proc readAppearance*(
    r: var PdfReader,
    seen: var Lookups,
    dict: PdfDict,
    kind: AnnotationKind,
    box: Option[PdfBox],
    faults: var set[AnnotationFault],
): AppearanceState =
  ## Tells which look there is. Its absence is a fault where something should show: not
  ## in a popup, in a box without an area, or in a link without a border. Call it after
  ## `readBox`, with the same `faults`.
  result = asNone
  if kind != akPopup:
    let looks = r.entry(seen, dict, "AP")
    if looks.kind == pkDict:
      result = r.readState(seen, dict, looks.dictVal)
    let
      isFlat = box.isNone and anBoxWrong notin faults
      isPlainLink =
        kind == akLink and looks.kind == pkNull and r.isBorderless(seen, dict)
    if result == asNone and not isFlat and not isPlainLink:
      faults.incl anStateWrong
