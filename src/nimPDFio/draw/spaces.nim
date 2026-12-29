## Turns a colour space as a file writes it, by name or as an array, into a `ColorSpace`.

import std/[options, sequtils]
import ../[limits, objects, reader]
import ../paint/spacecache
from ../xref import refuse
from ../paint/color import
  ColorSpace, DeviceCmyk, DeviceGray, DeviceRgb, MaxColorants, MaxTintDepth,
  colorantUse, componentCount, cuNone, initCalGray, initCalRgb, initIndexed, initLab,
  initTintSpace, mends
from ../paint/functions import isApproximated, parseFunction
from ./functionreader import readFunction
from ./resources import
  Resources, budget, entry, find, follow, keepOwn, lookUps, number, ownSpace,
  rkColourSpace, takeColour, tints, unpackedColour, whole

const
  DeviceNames = ["DeviceGray", "DeviceRGB", "DeviceCMYK"]
  CalibratedNames = ["CalGray", "CalRGB", "Lab"]

type
  Space* = object
    ## A colour space of the file, ready to convert with. Only `readSpace` makes one: the
    ## default value holds no space. It is kept too, with the reader or these resources, so
    ## that both stay in one thread.
    model: ref ColorSpace # Shared, as a palette can be large.
    adjusted*: bool ## Something was repaired or approximated.

  NameWalk = object ## The way from one name of a resource to the next.
    passed: seq[string]
    adjusted: bool
    shared: bool ## It ended at a space that is the same for all resources of the file.

  Definition = object ## What a file says of a colour space, its references followed.
    family: string ## The name of its kind, never abbreviated.
    parts: seq[PdfObject] ## The whole array. Empty for a space that is just a name.
    adjusted: bool ## The name of its kind was abbreviated.

func value*(s: Space): lent ColorSpace {.inline.} =
  ## The colour space itself.
  s.model[]

func paints*(s: Space): bool {.inline.} =
  ## Whether a mark in a colour of this space shows. False when all its inks are called None.
  s.value.colorantUse != cuNone

func initSpace(value: sink ColorSpace, adjusted: bool): Space =
  result = Space(model: new(ColorSpace), adjusted: adjusted)
  result.model[] = value

func spaceError(message: string): ref PdfSyntaxError =
  result = newException(PdfSyntaxError, message)
  result.offset = -1

func isBuiltIn(name: string): bool =
  ## Whether the name is a colour space by itself, whatever the resources say.
  name in DeviceNames or name == "Pattern"

func unabbreviated(name: string): string =
  ## The short names belong to inline images, but files use them elsewhere, too.
  case name
  of "G": "DeviceGray"
  of "RGB": "DeviceRGB"
  of "CMYK": "DeviceCMYK"
  of "I": "Indexed"
  else: name

func isResourceName(value: PdfObject): bool =
  value.kind == pkName and not isBuiltIn(string(value.nameVal))

proc next(
    walk: var NameWalk, res: var Resources, r: var PdfReader, name: string
): PdfObject =
  ## What the resources, or an abbreviation, say the name stands for. References are not
  ## followed.
  result = res.entry(r, rkColourSpace, name)
  if result.kind == pkNull:
    let full = unabbreviated(name)
    if not isBuiltIn(full):
      raise spaceError("PDF has no colour space /" & name)
    walk.adjusted = true
    result = toPdf(PdfName(full))
  elif name in walk.passed:
    raise spaceError("PDF colour space /" & name & " refers back to itself")
  elif walk.passed.len > r.limits.maxReferenceHops:
    # The first name is the page's own and no hop.
    raise limitError("maxReferenceHops")
  else:
    # A resource that names another one is against the standard, but clear.
    walk.adjusted = walk.adjusted or walk.passed.len > 0
    walk.passed.add name

proc define(
    res: var Resources, r: var PdfReader, spec: sink PdfObject, walk: var NameWalk
): Definition =
  ## Follows references and names of resources until neither is left. Raises
  ## `PdfSyntaxError` when `spec` leads to neither a built-in name nor an array with one.
  result = Definition()
  var value = res.follow(r, spec)
  while value.isResourceName:
    value = res.follow(r, walk.next(res, r, string(value.nameVal)))
  case value.kind
  of pkName:
    result.family = string(value.nameVal)
  of pkArray:
    result.parts = move(value.arrayVal)
    let first =
      if result.parts.len > 0:
        res.follow(r, result.parts[0])
      else:
        toPdf()
    if first.kind != pkName:
      raise spaceError("PDF colour space is an array that starts with no name")
    result.family = unabbreviated(string(first.nameVal))
    result.adjusted = result.family != string(first.nameVal)
  else:
    raise spaceError("PDF colour space is neither a name nor an array")

func deviceSpace(name: string): ColorSpace =
  ## The space with one of the `DeviceNames`.
  case name
  of "DeviceGray": DeviceGray
  of "DeviceRGB": DeviceRgb
  else: DeviceCmyk

proc part(
    res: Resources, r: var PdfReader, definition: Definition, i: Positive
): PdfObject =
  ## What stands at place `i` of the array, after the name at 0. Null past its end.
  if i < definition.parts.len:
    result = res.follow(r, definition.parts[i])
  else:
    result = toPdf()

proc numbers[N: static int](
    res: Resources,
    r: var PdfReader,
    entry: PdfObject,
    absent: array[N, float64],
    adjusted: var bool,
    allowShort = false,
): array[N, float64] =
  ## The first `N` numbers of an array, or `absent` without an entry. NaN stands for each
  ## that is missing or no number, and for all of a short array unless `allowShort`: the
  ## constructors of colour spaces replace NaN and tell of it. More than `N` are
  ## `adjusted` here.
  let value = res.follow(r, entry)
  if value.kind == pkNull:
    result = absent
  else:
    for number in result.mitems:
      number = NaN
    if value.kind == pkArray:
      let count = value.arrayVal.len
      adjusted = adjusted or count > N
      if count >= N or allowShort:
        for i in 0 ..< min(count, N):
          result[i] = res.follow(r, value.arrayVal[i]).number.get(NaN)

proc readCalibrated(res: Resources, r: var PdfReader, definition: Definition): Space =
  ## Reads `[/CalGray dict]`, `[/CalRGB dict]` or `[/Lab dict]`. Without a dictionary every
  ## entry counts as absent, of which only the white point has to be there.
  const NoWhite = [NaN, NaN, NaN]
  var value = res.part(r, definition, 1)
  let dict =
    if value.kind == pkDict:
      move(value.dictVal)
    else:
      PdfDict()
  var adjusted = definition.adjusted
  let white = res.numbers(r, dict.getOrDefault("WhitePoint"), NoWhite, adjusted)
  var space = ColorSpace()
  case definition.family
  of "CalGray":
    let gamma = res.follow(r, dict.getOrDefault("Gamma"))
    space = initCalGray(
      white,
      if gamma.kind == pkNull:
        1.0
      else:
        gamma.number.get(NaN),
    )
  of "CalRGB":
    const Identity = [1.0, 0, 0, 0, 1, 0, 0, 0, 1]
    let gamma = res.numbers(
      r, dict.getOrDefault("Gamma"), [1.0, 1, 1], adjusted, allowShort = true
    )
    let matrix = res.numbers(r, dict.getOrDefault("Matrix"), Identity, adjusted)
    space = initCalRgb(white, gamma, matrix)
  else:
    const Widest = [-100.0, 100, -100, 100]
    let ends = res.numbers(r, dict.getOrDefault("Range"), Widest, adjusted)
    space = initLab(white, ends[0] .. ends[1], ends[2] .. ends[3])
  result = initSpace(space, adjusted or space.mends != {})

proc standIn(res: var Resources, r: var PdfReader, profile: PdfDict): ColorSpace =
  ## The device space with as many parts as the colour profile. When their number says
  ## nothing, it is `/Alternate`, which has to be a device space or a calibrated one.
  let count = res.follow(r, profile.getOrDefault("N")).number.get(0.0)
  if count == 1:
    result = DeviceGray
  elif count == 3:
    result = DeviceRgb
  elif count == 4:
    result = DeviceCmyk
  else:
    var walk = NameWalk()
    let alternate = res.define(r, profile.getOrDefault("Alternate"), walk)
    case alternate.family
    of DeviceNames:
      result = deviceSpace(alternate.family)
    of CalibratedNames:
      result = res.readCalibrated(r, alternate).value
    else:
      raise spaceError("PDF colour profile has no usable /N and no usable /Alternate")

proc readProfiled(res: var Resources, r: var PdfReader, definition: Definition): Space =
  ## Reads `[/ICCBased stream]`. The profile itself is not looked at, so that the space is
  ## always an approximation.
  let profile = res.part(r, definition, 1)
  if profile.kind != pkStream:
    raise spaceError("PDF colour space /ICCBased has no stream")
  result = initSpace(res.standIn(r, profile.streamDict), adjusted = true)

proc build(
  res: var Resources,
  r: var PdfReader,
  definition: sink Definition,
  way: seq[PdfObject] = @[],
): Space {.gcsafe, raises: [PdfError].}

proc readAlternate(
    res: var Resources, r: var PdfReader, spec: sink PdfObject, way: seq[PdfObject]
): Space =
  ## Reads the alternate space of a tint space. `way` holds the alternate spaces passed
  ## before it, with null for an array in place, which cannot lead back to itself.
  let place =
    if spec.kind in {pkName, pkRef}:
      spec
    else:
      toPdf()
  if place.kind != pkNull and place in way:
    raise spaceError("PDF colour space is its own alternate space")
  var walk = NameWalk()
  let definition = res.define(r, spec, walk)
  if definition.family == "Pattern":
    # `refuse` would tell the caller that the tint space is itself a pattern.
    raise spaceError("PDF colour space has a pattern as its alternate space")
  result = res.build(r, definition, way & place)
  result.adjusted = result.adjusted or walk.adjusted

proc unpaintedInks(names: sink seq[string]): ColorSpace =
  ## Stands for inks that are all called None, whose colour nobody sees.
  proc noObject(target: PdfRef): PdfObject {.gcsafe, raises: [PdfError].} =
    toPdf()

  let unit = @[toPdf(0), toPdf(1)]
  var tint = PdfDict()
  # Only a calculator takes any number of inputs. This one gives the last of them.
  tint["FunctionType"] = toPdf(4)
  tint["Domain"] = toPdf(cycle(unit, names.len))
  tint["Range"] = toPdf(unit)
  result = initTintSpace(names, DeviceGray, parseFunction(toPdf(tint, "{}"), noObject))

proc inkNames(
    res: Resources, r: var PdfReader, family: string, entry: sink PdfObject
): seq[string] =
  ## The inks of a tint space: a single name for Separation, a list for DeviceN.
  var
    value = res.follow(r, entry)
    names: seq[PdfObject] = @[]
  if family == "DeviceN" and value.kind == pkArray:
    names = move(value.arrayVal)
  elif family == "Separation" and value.kind == pkName:
    names = @[move(value)]
  if names.len == 0:
    raise spaceError("PDF colour space /" & family & " names no ink")
  # `initTintSpace` checks this, too, but only after everything has been read.
  if names.len > MaxColorants:
    raise limitError("maxColorants")
  result = @[]
  for element in names:
    let name = res.follow(r, element)
    if name.kind != pkName:
      raise spaceError("PDF colour space /" & family & " has an ink without a name")
    result.add string(name.nameVal)

proc readTint(
    res: var Resources,
    r: var PdfReader,
    definition: sink Definition,
    way: seq[PdfObject],
): Space =
  ## Reads `[/Separation name alternate function]` or `[/DeviceN names alternate function
  ## attributes]`, whose attributes are not needed and not looked at. `way` holds the
  ## alternate spaces that led here and is empty for a space that is chosen itself.
  if way.len >= MaxTintDepth:
    raise limitError("maxTintDepth")
  if definition.parts.len < 4:
    raise spaceError(
      "PDF colour space /" & definition.family & " has fewer than four entries"
    )
  # Each part can be large, so that it is moved.
  let inks = res.inkNames(r, definition.family, move(definition.parts[1]))
  if way.len == 0 and inks.allIt(it == "None"):
    result = initSpace(unpaintedInks(inks), adjusted = false)
  else:
    var alternate = res.readAlternate(r, move(definition.parts[2]), way)
    let
      tint = r.readFunction(res.budget, move(definition.parts[3]))
      isApproximated = tint.isApproximated
    var space = initTintSpace(inks, move(alternate.model[]), tint)
    let adjusted = alternate.adjusted or isApproximated or space.mends != {}
    result = initSpace(move(space), adjusted)

proc readIndexed(
    res: var Resources, r: var PdfReader, definition: sink Definition
): Space =
  ## Reads `[/Indexed base highest table]`, a palette of up to 256 colours of its base.
  ## The table is a string or a stream. It is `adjusted` when the base is, when the table
  ## is too short for its colours, which are then filled with zeros, and when the highest
  ## index is no whole number: the table then says how many colours there are. Bytes past
  ## the last colour are ignored.
  if definition.parts.len < 4:
    raise spaceError("PDF colour space /Indexed has fewer than four entries")
  # A file cannot hold one there; a caller can build it.
  if definition.parts[3].kind == pkStream:
    raise spaceError("PDF colour space /Indexed expected a reference to its table")
  var walk = NameWalk()
  let inner = res.define(r, move(definition.parts[1]), walk)
  # Asked before it is read: a palette that is its own base would never end.
  if inner.family in ["Indexed", "Pattern"]:
    raise spaceError("PDF colour space /Indexed has /" & inner.family & " as its base")
  let
    # Null marks the base as a part of this space, as an alternate space is one: a spot
    # colour there is read through its function, whatever its ink is called.
    base = res.build(r, inner, @[toPdf()])
    table = res.budget.find(r, move(definition.parts[3]))
    written = res.follow(r, move(definition.parts[2])).whole
    size = base.value.componentCount
    tints = res.tints
  proc palette(colours: openArray[byte]): ColorSpace =
    initIndexed(base.value, written.get(colours.len div size - 1), colours, tints)

  var space = ColorSpace()
  case table.value.kind
  of pkString:
    space = palette(table.value.strVal.toOpenArrayByte(0, table.value.strVal.high))
  of pkStream:
    # No filter stops early: the stream is unpacked whole, however few colours are used,
    # and counts whole.
    space = palette(res.budget.unpackedColour(r, table.id))
  else:
    raise spaceError("PDF colour space /Indexed is without a table")
  let adjusted =
    definition.adjusted or walk.adjusted or base.adjusted or written.isNone or
    space.mends != {}
  result = initSpace(move(space), adjusted)

proc build(
    res: var Resources,
    r: var PdfReader,
    definition: sink Definition,
    way: seq[PdfObject] = @[],
): Space =
  ## Makes the space. `way` is that of `readTint`.
  case definition.family
  of DeviceNames:
    result = initSpace(deviceSpace(definition.family), definition.adjusted)
  of "ICCBased":
    result = res.readProfiled(r, definition)
  of CalibratedNames:
    result = res.readCalibrated(r, definition)
  of "Separation", "DeviceN":
    result = res.readTint(r, definition, way)
  of "Indexed":
    if way.len > 0:
      # As the alternate of a spot colour it is against the standard, and not read.
      refuse(definition.family)
    else:
      result = res.readIndexed(r, definition)
  of "Pattern":
    refuse(definition.family)
  else:
    raise spaceError("PDF has no colour space of the kind /" & definition.family)

template outcome(body: Space): KeptSpace =
  ## What `body` gives, or the error it raises. `maxResourceValues`, `maxColourBytes` and
  ## `maxTintEvaluations` say how much one page has taken and nothing about the space, so
  ## that they go through.
  try:
    let space = body
    KeptSpace(model: space.model, adjusted: space.adjusted)
  except PdfSyntaxError as error:
    refused(error)
  except PdfUnsupportedError as error:
    refused(error)
  except PdfLimitError as error:
    if error.limit in ["maxResourceValues", "maxColourBytes", "maxTintEvaluations"]:
      raise
    refused(error)

proc told(kept: KeptSpace): Space =
  if kept.model == nil:
    raiseRefusal(kept)
  result = Space(model: kept.model, adjusted: kept.adjusted)

proc readToKeep(
    res: var Resources, r: var PdfReader, spec: PdfObject, walk: var NameWalk
): Space =
  ## Reads a space that is kept afterwards, so that what it holds counts for the page.
  result = res.build(r, res.define(r, spec, walk))
  res.budget.takeColour(r, heldBytes(result.value))

proc readBehind(
    res: var Resources, r: var PdfReader, reference: PdfObject, walk: var NameWalk
): KeptSpace =
  ## The space that a reference leads to. It is kept for the whole file, unless finding it
  ## took a name, which other resources can use for something else.
  let
    id = reference.refVal
    found = r.spaces.find(id)
  if found.isSome:
    walk.shared = true
    result = found.get
  else:
    let
      lookUps = res.lookUps
      state = r.spaces.state
    result = outcome(res.readToKeep(r, reference, walk))
    walk.shared = res.lookUps == lookUps
    # Across a correction of the table, a part of it can be out of date.
    if walk.shared and r.spaces.state == state:
      r.keepSpace(id, result)

proc choose(res: var Resources, r: var PdfReader, spec: PdfObject): KeptSpace =
  ## The space of a reference or of a name of the resources, read unless it is kept.
  var own = SpacePlace()
  if spec.kind == pkRef:
    own.id = spec.refVal
  else:
    own.name = string(spec.nameVal)
  let found = res.ownSpace(r, own)
  if found.isSome:
    result = found.get
  else:
    let state = r.spaces.state
    var
      walk = NameWalk()
      value = spec
    result = outcome:
      while value.isResourceName:
        value = walk.next(res, r, string(value.nameVal))
      if value.kind == pkRef:
        told(res.readBehind(r, value, walk))
      else:
        res.readToKeep(r, value, walk)
    result.adjusted = result.adjusted or walk.adjusted
    # Looking a name up after a correction has these resources start over, and a part
    # read before it would then count as new.
    if not walk.shared and r.spaces.state == state:
      res.keepOwn(r, own, result)

proc readSpace*(res: var Resources, r: var PdfReader, spec: PdfObject): Space =
  ## Reads the colour space that `spec` stands for: a name, which is looked up in `res`
  ## unless it is a device space or Pattern, an array, or a reference to either.
  ##
  ## A space with a colour profile (ICCBased) becomes the device space with as many parts,
  ## or its `/Alternate` when their number is of no use, `adjusted`.
  ##
  ## A calibrated space (CalGray, CalRGB, Lab) is made even when its dictionary is missing.
  ## It is `adjusted` when an entry of no use got its default, when the white point was
  ## missing or of no use and became that of sRGB, or was scaled to a Y of 1, and when an
  ## array holds more numbers than are used. `/BlackPoint` is not looked at.
  ##
  ## A spot colour (Separation) or a mix of up to `MaxColorants` inks (DeviceN) is converted
  ## by its function to its alternate space, which can be any space read here, up to
  ## `MaxTintDepth` spot colours and mixes in a row included. It is `adjusted` when the
  ## alternate is, when the function takes or gives another count of numbers than it should,
  ## and when the function is approximated. The attributes of DeviceN are not looked at.
  ## The ink All is one like any other, and so is None among others. A space whose inks are
  ## all called None does not paint, see `paints`: its alternate and its function are not
  ## looked at, unless it is itself the alternate of another one.
  ##
  ## A palette (Indexed) holds up to 256 colours of its base, which can be any space read
  ## here but a palette or a pattern; a spot colour there is read through its function,
  ## whatever its inks are called. The table is a string or a stream. The palette is
  ## `adjusted` when its base is, when the table ends before the last colour, which is
  ## then filled with zeros, and when the highest index is no whole number: the table then
  ## says how many colours there are. Bytes past the last colour are ignored.
  ##
  ## A space that a reference leads to, errors included, is kept in the reader within
  ## `maxCachedBytes`, for the whole file. One that stands in `res`, or uses its names, is
  ## kept with `res` and its copies, and goes when they do. Chosen again, nothing is read,
  ## and nothing counts towards `maxResourceValues` or `maxColourBytes`. An array given as
  ## `spec` is always read. Keeping starts over, and `/ColorSpace` is looked up again, when the reader
  ## corrects its table, or when `res` is used with another reader. The spaces kept with
  ## `res` can take up to `maxCachedBytes` for each resource dictionary, beside what the
  ## reader keeps.
  ##
  ## Raises `PdfUnsupportedError` for a kind that is not read yet: its `feature` is the
  ## name of the kind, "Pattern" for a pattern, and "Indexed" for a palette as an alternate
  ## space. Raises `PdfSyntaxError` when `spec` leads to no colour space, and for a spot
  ## colour or a mix of inks that lacks a name, or whose alternate space is a pattern or
  ## leads back to itself; for a palette with fewer than four entries, without a table or
  ## with an empty one, and for one whose base is a palette or a pattern. For any other
  ## fault of an alternate space or a base it raises as for a space that is chosen, and
  ## for one of a function like `readFunction`. Raises `PdfLimitError` past
  ## `maxReferenceHops`, `maxResourceValues`, `maxColourBytes`, `MaxColorants` or
  ## `MaxTintDepth`. A resource that names another resource counts as a reference. For the
  ## colours of a palette it raises like `toRgb` too, whose calls count in `tints` of the
  ## budget of `res`.
  ##
  ## A table that is a stream is unpacked whole each time that its palette is read, and
  ## raises like `decoded`. It counts towards `maxColourBytes` with its packed or its
  ## unpacked bytes, whichever is more, and with `maxDecodedStreamBytes` when it is refused
  ## there. Past `maxColourBytes` nothing more is unpacked.
  if spec.kind == pkRef or spec.isResourceName:
    result = told(res.choose(r, spec))
  else:
    var walk = NameWalk()
    result = res.build(r, res.define(r, spec, walk))
  # What a page puts in place of a device space, such as /DefaultRGB, belongs here, where
  # the outcome is kept already: under a reference it serves every page. A substitute that
  # goes deeper, as for the base of a palette, has to be looked up with `entry`, since that
  # keeps the outcome with these resources.
