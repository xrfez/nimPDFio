## Turns a colour space as a file writes it, by name or as an array, into a `ColorSpace`.

import std/options
import ../[limits, objects, reader]
import ../paint/spacecache
from ../xref import refuse
from ../paint/color import
  ColorSpace, DeviceCmyk, DeviceGray, DeviceRgb, initCalGray, initCalRgb, initLab, mends
from ./resources import
  Resources, entry, follow, keepOwn, lookUps, number, ownSpace, rkColourSpace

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

func initSpace(value: ColorSpace, adjusted: bool): Space =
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
    res: var Resources, r: var PdfReader, spec: PdfObject, walk: var NameWalk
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

proc build(res: var Resources, r: var PdfReader, definition: Definition): Space =
  case definition.family
  of DeviceNames:
    result = initSpace(deviceSpace(definition.family), definition.adjusted)
  of "ICCBased":
    result = res.readProfiled(r, definition)
  of CalibratedNames:
    result = res.readCalibrated(r, definition)
  of "Pattern", "Indexed", "Separation", "DeviceN":
    refuse(definition.family)
  else:
    raise spaceError("PDF has no colour space of the kind /" & definition.family)

template outcome(body: Space): KeptSpace =
  ## What `body` gives, or the error it raises. `maxResourceValues` says how much one page
  ## has read and nothing about the space, so that it goes through.
  try:
    let space = body
    KeptSpace(model: space.model, adjusted: space.adjusted)
  except PdfSyntaxError as error:
    refused(error)
  except PdfUnsupportedError as error:
    refused(error)
  except PdfLimitError as error:
    if error.limit == "maxResourceValues":
      raise
    refused(error)

proc told(kept: KeptSpace): Space =
  if kept.model == nil:
    raiseRefusal(kept)
  result = Space(model: kept.model, adjusted: kept.adjusted)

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
    result = outcome(res.build(r, res.define(r, reference, walk)))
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
        res.build(r, res.define(r, value, walk))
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
  ## A space that a reference leads to, errors included, is kept in the reader within
  ## `maxCachedBytes`, for the whole file. One that stands in `res`, or uses its names, is
  ## kept with `res` and its copies, and goes when they do. Chosen again, nothing is read,
  ## and nothing counts towards `maxResourceValues`. An array given as `spec` is always
  ## read. Keeping starts over, and `/ColorSpace` is looked up again, when the reader
  ## corrects its table, or when `res` is used with another reader. The spaces kept with
  ## `res` can take up to `maxCachedBytes` for each resource dictionary, beside what the
  ## reader keeps.
  ##
  ## Raises `PdfUnsupportedError` for a kind that is not read yet: its `feature` is the
  ## name of the kind, "Pattern" for a pattern. Raises `PdfSyntaxError` when `spec` leads to
  ## no colour space, and `PdfLimitError` past `maxReferenceHops` or `maxResourceValues`. A
  ## resource that names another resource counts as a reference.
  if spec.kind == pkRef or spec.isResourceName:
    result = told(res.choose(r, spec))
  else:
    var walk = NameWalk()
    result = res.build(r, res.define(r, spec, walk))
  # What a page puts in place of a device space, such as /DefaultRGB, belongs here, where
  # the outcome is kept already: under a reference it serves every page. A substitute that
  # goes deeper, as for the base of a palette, has to be looked up with `entry`, since that
  # keeps the outcome with these resources.
