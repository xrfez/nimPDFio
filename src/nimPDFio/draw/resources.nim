## Looks up the names that a page's content uses. Each name is looked up once, and
## that of a colour space again with another reader or after a correction of its table.

import std/[math, options, tables]
import ../[limits, objects, reader]
import ../paint/spacecache
from ../filters import decoded
import ../text/font
from ../text/fontparts import name
from ./list import BlendMode, DrawImage, Mask, VisId

const NoFont* = -1'i32 ## The name leads to no font dictionary.

type
  ResourceKind* = enum ## The dictionaries of `/Resources` that are read here.
    rkState = "ExtGState"
    rkColourSpace = "ColorSpace"
    rkObject = "XObject"
    rkMark = "Properties"
    rkFont = "Font"

  ColourSpace* = enum
    ## How the operands of a colour are read.
    csGrey
    csRgb
    csCmyk
    csPattern
    csOther ## Read by the number of operands, like the device space with that many.
    csUnknown ## The name leads to no colour space.

  ObjectKind* = enum ## What `Do` places on the page.
    xkUnknown ## The name leads to nothing that can be drawn.
    xkImage
    xkForm

  MaskSpec* = ref object ## The resolved entries of a mask dictionary.
    group*: PdfRef
    mask*: Mask
    faulty*: bool

  StateChange* = object ## What a dictionary of `/ExtGState` sets.
    width*: Option[float64] ## The line width, when `/LW` is set.
    miterLimit*: Option[float64] ## The mitre limit, when `/ML` is set.
    dashPhase*: Option[float64] ## Where a dash pattern starts, when `/D` is set.
    cap*: Option[float64] ## The line cap code, when `/LC` is set.
    join*: Option[float64] ## The line join code, when `/LJ` is set.
    dashes*: Option[seq[float32]] ## Set together with `dashPhase`.
    dashIndex*: int32 = -1
      ## Where the caller keeps `dashes`, once it has looked at them.
    fillAlpha*: Option[float64] ## The opacity of a fill, when `/ca` is set.
    strokeAlpha*: Option[float64] ## The opacity of a stroke, when `/CA` is set.
    blend*: Option[BlendMode] ## How what follows is blended, when `/BM` is set.
    oddBlend*: bool ## `/BM` names no known mode, so `blend` is the normal one.
    alphaIsShape*: Option[bool]
      ## Whether the opacity counts in what an item knocks out, when `/AIS` is set.
    softMask*: PdfObject ## The resolved /SMask entry.
    maskSpec*: MaskSpec ## Read when the operator first needs the dictionary.
    faulty*: bool ## The dictionary, or a value in it, is missing or of the wrong kind.

  LayerMark* = object ## The `/OC` entry of an XObject, or what marked content names.
    value*: PdfObject ## As written, since only the reference tells which layer is meant.
    holder*: int32 ## The number of the object that `value` stands in.
    rule*: Option[VisId] ## Where the caller keeps the rule, once it has read it.

  PlacedObject* = object ## What a name of `/XObject` leads to.
    kind*: ObjectKind
    id*: PdfRef
    image*: Option[DrawImage] ## The image dictionary, when its dimensions fit.
    mark*: LayerMark ## The image's own `/OC` entry.
    softMask: PdfRef
    ownMask: Option[bool]

  Named = object ## One of the dictionaries by name, so that many names are found fast.
    values: Table[string, PdfObject]
    holder: int32
    id: PdfRef ## Its own number, 0 when it stands in the resources themselves.

  ValueBudget* = ref object
    ## Counts what is read for a page, which all its resources share.
    valuesRead: int
    colourBytes: int ## What its colour spaces took, for `maxColourBytes`.
    isLenient*: bool
      ## An object in an object stream that cannot be unpacked counts as null, with a note,
      ## as a damaged one always does. Otherwise it ends the page.

  FontKey = tuple[id: PdfRef, inPlace: bool, name: string]
    ## A font by its own number, or by its name in the dictionary with that number.

  PageFonts* = object
    ## The fonts of a page, which all its resources share. Construct with `initPageFonts`.
    fonts: seq[PdfFont] ## nil for one that `loadFont` refuses.
    refused: Table[int32, string] ## The names of those, by their index.
    known: Table[FontKey, int32]
    bytesLeft: int

  Resources* = object
    ## A resource dictionary and what was found in it. Construct with `initResources`.
    dict: PdfDict
    budget: ValueBudget
    holder: int32 ## The number of the object that `dict` stands in.
    entries: array[ResourceKind, Option[Named]]
    states: Table[string, StateChange]
    spaces: Table[string, ColourSpace]
    objects: Table[string, PlacedObject]
    marks: Table[string, LayerMark]
    lookUps: int
    ownSpaces: Table[SpacePlace, KeptSpace]
      ## The colour spaces that are written in these resources or use their names.
    ownBytes: int
    under: ReadState
      ## The reader, and the state of its table, that the colour spaces and the dictionary
      ## of their names were read with.
    fonts: Table[string, int32]

func initResources*(
    dict: sink PdfDict, budget = ValueBudget(), holder = 0'i32
): Resources =
  ## Looks names up in `dict`, the `/Resources` of a page or a form. Notes on what is
  ## written in it have the number `holder`, that of the object it stands in.
  Resources(dict: dict, budget: budget, holder: holder)

func valueCount(value: PdfObject): int =
  ## The size of a value, counting long text by its length.
  const TextPerValue = 64
  result = 1
  case value.kind
  of pkArray:
    for element in value.arrayVal:
      result += valueCount(element)
  of pkDict, pkStream:
    let dict = if value.kind == pkDict: value.dictVal else: value.streamDict
    for _, entry in dict:
      result += 1 + valueCount(entry)
  of pkString:
    result += value.strVal.len div TextPerValue
  else:
    discard

proc find*(budget: ValueBudget, r: var PdfReader, value: sink PdfObject): PdfFound =
  ## The value itself, or what it refers to. Many names can lead to the same large
  ## object, which is copied each time, so the limit is on the sum.
  if value.kind == pkRef:
    let id = value.refVal
    try:
      result = r.lookUp(value)
    except PdfUnsupportedError:
      if not budget.isLenient:
        raise
      r.addNote(nkObjectUnreadable, id.num)
      result = PdfFound(id: id)
    budget.valuesRead += valueCount(result.value)
    if budget.valuesRead > r.limits.maxResourceValues:
      raise limitError("maxResourceValues")
  else:
    result = PdfFound(value: value)

proc takeColour*(budget: ValueBudget, r: PdfReader, bytes: Natural) =
  ## Counts memory for the colour spaces of the page. Raises `PdfLimitError` past
  ## `maxColourBytes`.
  budget.colourBytes += bytes
  if budget.colourBytes > r.limits.maxColourBytes:
    raise limitError("maxColourBytes")

func colourBytes*(budget: ValueBudget): int {.inline.} =
  ## What the colour spaces of the page have taken of `maxColourBytes` so far.
  budget.colourBytes

proc unpackedColour*(budget: ValueBudget, r: var PdfReader, id: PdfRef): seq[byte] =
  ## Unpacks a stream that a colour space needs: the table of a palette, the samples of a
  ## function. It counts towards `maxColourBytes` with its packed or its unpacked bytes,
  ## whichever is more, each time: many spaces can name one stream.
  ##
  ## Raises like `decoded`. Raises `PdfLimitError` past `maxColourBytes`: once the page is
  ## past it, nothing more is unpacked. A stream refused at `maxDecodedStreamBytes` had unpacked to that
  ## much, which counts as well: a page that asks for it again and again ends here.
  let packed = r.streamPlace(id).len
  # Asked first: past the limit a page unpacks nothing more.
  budget.takeColour(r, packed)
  try:
    result = r.decoded(id)
  except PdfLimitError as error:
    if error.limit == "maxDecodedStreamBytes":
      # Counted without a word of its own: the caller is told of the stream's limit.
      let refused = max(0, r.limits.maxDecodedStreamBytes - packed)
      budget.colourBytes += min(refused, high(int) - budget.colourBytes)
    raise
  budget.takeColour(r, max(0, result.len - packed))

func budget*(res: Resources): ValueBudget {.inline.} =
  ## What counts the values read for the page of these resources.
  res.budget

func owner*(res: Resources): int32 {.inline.} =
  ## Object number of the resources, or of the object that holds them.
  res.holder

proc follow*(res: Resources, r: var PdfReader, value: sink PdfObject): PdfObject =
  ## The value itself, or what it refers to: null when that is nothing, damaged or a
  ## circle of references. What is read counts towards `maxResourceValues`.
  res.budget.find(r, value).value

proc startOver(res: var Resources, r: PdfReader) =
  ## Drops the colour spaces and the dictionary of their names when they come from another
  ## reader or from before a correction of its table: either can stand under a reference.
  if res.under != r.spaces.state:
    res.entries[rkColourSpace] = none(Named)
    res.spaces.clear()
    res.ownSpaces.clear()
    res.ownBytes = 0
    res.under = r.spaces.state

proc named(res: var Resources, r: var PdfReader, kind: ResourceKind): lent Named =
  ## The dictionary of this kind, which is empty when there is none.
  if res.entries[kind].isNone:
    var named = Named(holder: res.holder)
    let found = res.budget.find(r, res.dict.getOrDefault($kind))
    if found.id.num != 0:
      named.holder = found.id.num
      named.id = found.id
    if found.value.kind == pkDict:
      for key, value in found.value.dictVal:
        named.values[key] = value
    res.entries[kind] = some(named)
  result = res.entries[kind].get

proc entry*(
    res: var Resources, r: var PdfReader, kind: ResourceKind, name: string
): PdfObject =
  ## What stands beside `name`, which can be a reference, or null.
  res.startOver(r)
  inc res.lookUps
  res.named(r, kind).values.getOrDefault(name)

func lookUps*(res: Resources): int =
  ## How often `entry` was asked. What is read without another call of it is the same for
  ## all resources of the file.
  res.lookUps

proc ownSpace*(res: var Resources, r: PdfReader, place: SpacePlace): Option[KeptSpace] =
  ## The colour space that these resources keep for the place. None of them is used with
  ## another reader or after a correction of the table.
  res.startOver(r)
  result = none(KeptSpace)
  res.ownSpaces.withValue(place, kept):
    result = some(kept[])

proc keepOwn*(res: var Resources, r: PdfReader, place: SpacePlace, kept: KeptSpace) =
  ## Keeps a colour space that holds for these resources alone, with them. Past
  ## `maxCachedBytes` they start over: what is chosen again is read again.
  let
    cap = r.limits.maxCachedBytes
    bytes = cost(kept) + 2 * place.name.len
  if bytes <= cap:
    if res.ownBytes > cap - bytes or res.ownSpaces.len == 0:
      # Starting over is cheap. The default is 64 slots.
      res.ownSpaces = initTable[SpacePlace, KeptSpace](0)
      res.ownBytes = 0
    res.ownSpaces[place] = kept
    res.ownBytes += bytes

proc find(
    res: var Resources, r: var PdfReader, kind: ResourceKind, name: string
): PdfFound =
  ## What `name` stands for, or null.
  res.budget.find(r, res.entry(r, kind, name))

func number*(value: PdfObject): Option[float64] =
  ## The number, or none for any other value.
  case value.kind
  of pkInt:
    some(float64(value.intVal))
  of pkReal:
    some(value.realVal)
  else:
    none(float64)

func whole*(value: PdfObject): Option[int] =
  ## The number, when it is a whole one of 32 bits.
  result = none(int)
  let number = value.number
  if number.isSome:
    let written = number.get
    if written == written.trunc and abs(written) <= float64(high(int32)):
      result = some(int(written))

proc readDash(
    res: var Resources, r: var PdfReader, value: PdfObject, change: var StateChange
) =
  ## Reads `[lengths phase]`.
  change.faulty = true
  if value.kind == pkArray and value.arrayVal.len == 2:
    let
      lengths = res.follow(r, value.arrayVal[0])
      phase = res.follow(r, value.arrayVal[1]).number
    if lengths.kind == pkArray and phase.isSome:
      var dashes = newSeqOfCap[float32](lengths.arrayVal.len)
      for element in lengths.arrayVal:
        let length = res.follow(r, element).number
        if length.isSome:
          dashes.add float32(length.get)
      if dashes.len == lengths.arrayVal.len:
        change.dashes = some(dashes)
        change.dashPhase = phase
        change.faulty = false

func blendNamed(name: PdfName): Option[BlendMode] =
  const Names: array[BlendMode, string] = [
    "Normal", "Multiply", "Screen", "Overlay", "Darken", "Lighten", "ColorDodge",
    "ColorBurn", "HardLight", "SoftLight", "Difference", "Exclusion", "Hue",
    "Saturation", "Color", "Luminosity",
  ]
  result = none(BlendMode)
  if string(name) == "Compatible":
    result = some(bmNormal)
  else:
    for mode, known in Names:
      if string(name) == known:
        result = some(mode)

proc readBlendMode(
    res: var Resources, r: var PdfReader, value: PdfObject, change: var StateChange
) =
  ## Reads a name, or an array of which the first known name counts. Without one, or with
  ## something else than a name before it, the mode is the normal one, as viewers have it.
  ## Any other value changes nothing.
  if value.kind in {pkName, pkArray}:
    var known = none(BlendMode)
    if value.kind == pkName:
      known = blendNamed(value.nameVal)
    else:
      for element in value.arrayVal:
        let name = res.follow(r, element)
        if name.kind != pkName:
          break
        known = blendNamed(name.nameVal)
        if known.isSome:
          break
    change.blend = some(known.get(bmNormal))
    change.oddBlend = known.isNone
  else:
    change.faulty = true

proc readState(res: var Resources, r: var PdfReader, dict: PdfDict): StateChange =
  ## Reads the entries that change how paths are drawn, and passes over the others. A null
  ## entry counts as absent.
  var
    change = StateChange()
    faulty = false
  template take(key: string, target: untyped) =
    let value = res.follow(r, dict.getOrDefault(key))
    if value.kind != pkNull:
      target = value.number
      faulty = faulty or target.isNone

  take("LW", change.width)
  take("LC", change.cap)
  take("LJ", change.join)
  take("ML", change.miterLimit)
  take("ca", change.fillAlpha)
  take("CA", change.strokeAlpha)
  let dash = res.follow(r, dict.getOrDefault("D"))
  if dash.kind != pkNull:
    res.readDash(r, dash, change)
  let mode = res.follow(r, dict.getOrDefault("BM"))
  if mode.kind != pkNull:
    res.readBlendMode(r, mode, change)
  let isShape = res.follow(r, dict.getOrDefault("AIS"))
  if isShape.kind != pkNull:
    # What is no boolean counts as false, as viewers have it.
    change.alphaIsShape = some(isShape.kind == pkBool and isShape.boolVal)
    faulty = faulty or isShape.kind != pkBool
  change.softMask = res.follow(r, dict.getOrDefault("SMask"))
  if change.softMask.kind notin {pkNull, pkName, pkDict}:
    faulty = true
  change.faulty = change.faulty or faulty
  result = change

proc stateChange*(res: var Resources, r: var PdfReader, name: string): var StateChange =
  ## What the operator `gs` sets with this name. Reads a dictionary once.
  if name notin res.states:
    let value = res.find(r, rkState, name).value
    # Read before it is stored, here and below: Nim 2.4.2 never frees the copied name when
    # the call for the value raises.
    let change =
      if value.kind == pkDict:
        res.readState(r, value.dictVal)
      else:
        StateChange(faulty: true)
    res.states[name] = change
  result = res.states.mgetOrPut(name)

func spaceNamed(name: PdfName): ColourSpace =
  case string(name)
  of "DeviceGray": csGrey
  of "DeviceRGB": csRgb
  of "DeviceCMYK": csCmyk
  of "Pattern": csPattern
  else: csUnknown

proc readSpace(res: var Resources, r: var PdfReader, value: PdfObject): ColourSpace =
  result = csUnknown
  if value.kind == pkName:
    result = spaceNamed(value.nameVal)
  elif value.kind == pkArray and value.arrayVal.len > 0:
    let family = res.follow(r, value.arrayVal[0])
    if family.kind == pkName:
      result = spaceNamed(family.nameVal)
      if result == csUnknown:
        result = csOther

proc colourSpace*(res: var Resources, r: var PdfReader, name: string): ColourSpace =
  ## The colour space that `cs` or `CS` selects with this name.
  result = spaceNamed(PdfName(name))
  if result == csUnknown:
    res.startOver(r)
    if name notin res.spaces:
      let space = res.readSpace(r, res.find(r, rkColourSpace, name).value)
      res.spaces[name] = space
    result = res.spaces.getOrDefault(name)

proc readObjectKind(
    res: var Resources, r: var PdfReader, value: PdfObject
): ObjectKind =
  result = xkUnknown
  if value.kind == pkStream:
    let subtype = res.follow(r, value.streamDict.getOrDefault("Subtype"))
    if subtype.kind == pkName:
      case string(subtype.nameVal)
      of "Image":
        result = xkImage
      of "Form":
        result = xkForm
      else:
        discard

func imageSize(value: PdfObject): int64 =
  if value.kind == pkInt:
    result = max(0'i64, value.intVal)

func imageFlag(value: PdfObject): bool =
  if value.kind == pkBool:
    result = value.boolVal

proc readImage(
    res: Resources, r: var PdfReader, id: PdfRef, dict: PdfDict
): Option[DrawImage] =
  ## Reads only the metadata needed to describe one image in the list.
  let
    width = imageSize(res.follow(r, dict.getOrDefault("Width")))
    height = imageSize(res.follow(r, dict.getOrDefault("Height")))
  if max(width, height) <= int32.high:
    result = some(
      DrawImage(
        id: id,
        width: width.int32,
        height: height.int32,
        isStencil: imageFlag(res.follow(r, dict.getOrDefault("ImageMask"))),
        isSmooth: imageFlag(res.follow(r, dict.getOrDefault("Interpolate"))),
      )
    )

proc placed*(res: var Resources, r: var PdfReader, name: string): var PlacedObject =
  ## What the operator `Do` places with this name, with room to cache the image's rule.
  if name notin res.objects:
    let found = res.find(r, rkObject, name)
    let kind = res.readObjectKind(r, found.value)
    var placed = PlacedObject(kind: kind, id: found.id)
    if kind == xkImage:
      let dict = found.value.streamDict
      placed.image = res.readImage(r, found.id, dict)
      let mask = dict.getOrDefault("SMask")
      if mask.kind == pkRef:
        placed.softMask = mask.refVal
      placed.mark = LayerMark(value: dict.getOrDefault("OC"), holder: found.id.num)
    res.objects[name] = placed
  result = res.objects.mgetOrPut(name)

proc ownsMask*(placed: var PlacedObject, r: var PdfReader, res: Resources): bool =
  ## Whether the image supplies its own mask stream. Resolve it only when it would override
  ## a mask in force, and cache the result for subsequent placements.
  if placed.softMask.num != 0:
    if placed.ownMask.isNone:
      placed.ownMask = some(res.follow(r, toPdf(placed.softMask)).kind == pkStream)
    result = placed.ownMask.get

proc mark*(res: var Resources, r: var PdfReader, name: string): var LayerMark =
  ## What the operator `BDC` marks content with by this name. The value is null when the
  ## name leads to nothing.
  if name notin res.marks:
    let value = res.named(r, rkMark).values.getOrDefault(name)
    res.marks[name] = LayerMark(value: value, holder: res.named(r, rkMark).holder)
  result = res.marks.mgetOrPut(name)

# Fonts

func initPageFonts*(limits: PdfLimits): PageFonts =
  ## The streams of all fonts of a page together may unpack to `maxDecodedStreamBytes`.
  PageFonts(bytesLeft: limits.maxDecodedStreamBytes)

func `[]`*(fonts: PageFonts, index: int32): PdfFont {.inline.} =
  ## A font by the index that `font` gave, but not by `NoFont`. It is nil when `loadFont`
  ## refuses the font.
  fonts.fonts[index]

func refusedName*(fonts: PageFonts, index: int32): string =
  ## The /BaseFont of a font that is nil, "" when it has none.
  fonts.refused.getOrDefault(index)

proc refuse(fonts: var PageFonts, r: var PdfReader, baseFont: sink PdfObject): int32 =
  ## Keeps the place and the name of a font that cannot be loaded.
  fonts.fonts.add nil
  result = int32(fonts.fonts.high)
  fonts.refused[result] =
    try:
      r.lookUp(baseFont).value.name
    except PdfUnsupportedError:
      ""

proc load(
    fonts: var PageFonts, r: var PdfReader, budget: ValueBudget, value: sink PdfObject
): int32 =
  ## A font takes 1,024 from the page's `maxResourceValues`, then the entries of its lists.
  ## What it does not use is handed back, also when loading it raises.
  let baseFont =
    if value.kind == pkDict:
      value.dictVal.getOrDefault("BaseFont")
    else:
      toPdf()
  var valuesLeft = r.limits.maxResourceValues - budget.valuesRead
  try:
    fonts.fonts.add r.loadFont(value, fonts.bytesLeft, valuesLeft)
    result = int32(fonts.fonts.high)
  except PdfLimitError:
    raise
  except PdfValueError:
    result = NoFont
  except PdfError:
    result = fonts.refuse(r, baseFont)
  finally:
    budget.valuesRead = r.limits.maxResourceValues - valuesLeft

proc findFont(
    res: var Resources, r: var PdfReader, fonts: var PageFonts, name: string
): int32 =
  ## Loads a font unless another name, or the resources of another form, led to it before.
  var found = res.find(r, rkFont, name)
  let key: FontKey =
    if found.id.num != 0:
      (found.id, false, "")
    else:
      (res.named(r, rkFont).id, true, name)
  if key in fonts.known:
    result = fonts.known.getOrDefault(key)
  else:
    result = fonts.load(r, res.budget, move(found.value))
    if key.id.num != 0:
      fonts.known[key] = result

proc font*(
    res: var Resources, r: var PdfReader, fonts: var PageFonts, name: string
): int32 =
  ## The index in `fonts` of the font that `Tf` chooses with this name, or `NoFont`. What a
  ## name leads to is looked up once and a font is loaded once, also one that cannot be
  ## loaded.
  if name notin res.fonts:
    let index = res.findFont(r, fonts, name)
    res.fonts[name] = index
  result = res.fonts.getOrDefault(name)
