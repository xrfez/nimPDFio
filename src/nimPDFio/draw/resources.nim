## Looks up the names that a page's content uses. Each name is looked up once.

import std/[options, tables]
import ../[limits, objects, reader]

type
  ResourceKind* = enum ## The dictionaries of `/Resources` that are read here.
    rkState = "ExtGState"
    rkColourSpace = "ColorSpace"
    rkObject = "XObject"

  ColourSpace* = enum
    ## How the operands of a colour are read.
    csGrey
    csRgb
    csCmyk
    csPattern
    csOther ## Read by the number of operands, like the device space with that many.
    csUnknown ## The name leads to no colour space.

  StateChange* = object ## What a dictionary of `/ExtGState` sets.
    width*, miterLimit*, dashPhase*: Option[float64]
    cap*, join*: Option[float64]
    dashes*: Option[seq[float32]] ## Set together with `dashPhase`.
    fillAlpha*, strokeAlpha*: Option[float64]
    faulty*: bool ## The dictionary, or a value in it, is missing or of the wrong kind.

  Resources* = object
    ## A resource dictionary and what was found in it. Construct with `initResources`.
    dict: PdfDict
    entries: array[ResourceKind, Option[Table[string, PdfObject]]]
      ## Each dictionary by name, so that looking up many names stays fast.
    states: Table[string, StateChange]
    spaces: Table[string, ColourSpace]
    valuesRead: int

func initResources*(dict: sink PdfDict): Resources =
  ## Looks names up in `dict`, the `/Resources` of a page.
  Resources(dict: dict)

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

proc follow(res: var Resources, r: var PdfReader, value: PdfObject): PdfObject =
  ## The value itself, or what it refers to. Many names can lead to the same large
  ## object, which is copied each time, so the limit is on the sum.
  result = value
  if value.kind == pkRef:
    result = r.lookUp(value).value
    res.valuesRead += valueCount(result)
    if res.valuesRead > r.limits.maxResourceValues:
      raise limitError("maxResourceValues")

proc entry(
    res: var Resources, r: var PdfReader, kind: ResourceKind, name: string
): PdfObject =
  ## What `name` stands for, or null.
  if res.entries[kind].isNone:
    var named = initTable[string, PdfObject]()
    let dict = res.follow(r, res.dict.getOrDefault($kind))
    if dict.kind == pkDict:
      for key, value in dict.dictVal:
        named[key] = value
    res.entries[kind] = some(named)
  res.follow(r, res.entries[kind].get.getOrDefault(name))

func number(value: PdfObject): Option[float64] =
  case value.kind
  of pkInt:
    some(float64(value.intVal))
  of pkReal:
    some(value.realVal)
  else:
    none(float64)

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

proc readState(res: var Resources, r: var PdfReader, dict: PdfDict): StateChange =
  ## Reads the entries that change how paths are drawn. The others are passed over.
  var
    change = StateChange()
    faulty = false
  template take(key: string, target: untyped) =
    if key in dict:
      target = res.follow(r, dict[key]).number
      faulty = faulty or target.isNone

  take("LW", change.width)
  take("LC", change.cap)
  take("LJ", change.join)
  take("ML", change.miterLimit)
  take("ca", change.fillAlpha)
  take("CA", change.strokeAlpha)
  if "D" in dict:
    res.readDash(r, res.follow(r, dict["D"]), change)
  change.faulty = change.faulty or faulty
  result = change

proc stateChange*(
    res: var Resources, r: var PdfReader, name: string
): lent StateChange =
  ## What the operator `gs` sets with this name. Reads a dictionary once.
  if name notin res.states:
    let value = res.entry(r, rkState, name)
    res.states[name] =
      if value.kind == pkDict:
        res.readState(r, value.dictVal)
      else:
        StateChange(faulty: true)
  result = res.states[name]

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
    if name notin res.spaces:
      res.spaces[name] = res.readSpace(r, res.entry(r, rkColourSpace, name))
    result = res.spaces[name]
