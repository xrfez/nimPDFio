## Reads where the maps on a page lie in the world, from the page's `/LGIDict`, the form
## TerraGo's tools write. `mapPositions` in `mapread` returns these maps with the others.

import std/[math, options, sequtils, strutils]
import ../[decimal, geometry, mapposition, objects, reader]
import ./[mapwork, pages]

type Tie = array[4, float64]
  ## One entry of `/Registration`: page x, page y, world x, world y.

const
  MaxParamDepth = 4
    ## How many dictionaries and arrays of `/Projection` and `/Display` are followed
    ## inside one another. It also ends a circle of references.
  RegistrationSlack = 1.0 ## In the page's units.

func parseNumber(text: string): float64 =
  ## Returns NaN unless the whole text is one decimal number. A huge one is infinite.
  var number = 0.0
  # `parseDecimal` also takes "nan", "inf" and digits parted by underscores.
  let isDecimal = text.allCharsInSet({'0' .. '9', '+', '-', '.', 'e', 'E'})
  if isDecimal and text.len > 0 and parseDecimal(text, number) == text.len:
    result = number
  else:
    result = NaN

proc readNumber(work: var Work, r: var PdfReader, value: sink PdfObject): float64 =
  ## TerraGo writes numbers as strings. Returns NaN for a value that is no number.
  let found = work.lookUp(r, value).value
  case found.kind
  of pkString:
    result = parseNumber(found.strVal)
  of pkInt:
    result = float64(found.intVal)
  of pkReal:
    result = found.realVal
  else:
    result = NaN

proc readNumbers(
    work: var Work, r: var PdfReader, value: sink PdfObject
): Option[seq[float64]] =
  ## Returns none unless the value is a list of finite numbers only.
  result = none(seq[float64])
  var found = work.lookUp(r, value).value
  if found.kind == pkArray:
    var numbers = newSeqOfCap[float64](found.arrayVal.len)
    for number in found.arrayVal.mitems:
      numbers.add work.readNumber(r, move(number))
    if numbers.allIt(it.isFinite):
      result = some(numbers)

proc readMatrix(
    work: var Work, r: var PdfReader, value: sink PdfObject
): Option[Matrix] =
  ## Returns none unless the value is six numbers of a matrix that has an inverse.
  result = none(Matrix)
  let numbers = work.readNumbers(r, value)
  if numbers.isSome:
    if numbers.get.len == 6:
      var matrix: Matrix
      for i, number in numbers.get:
        matrix[i] = number
      if matrix.inverse.isSome:
        result = some(matrix)

proc outline(work: var Work, r: var PdfReader, map: PdfDict, crop: PdfBox): seq[Point] =
  ## The corners of `/Neatline`, or of the crop box when the key is absent. TerraGo's own
  ## programs take the crop box then, as far as is remembered; this is not checked
  ## against a specification. Returns no corners when there is no usable outline.
  var numbers: seq[float64] = @[]
  if "Neatline" in map:
    numbers = work.readNumbers(r, map.getOrDefault("Neatline")).get(@[])
  else:
    numbers = @[
      crop.left, crop.bottom, crop.left, crop.top, crop.right, crop.top, crop.right,
      crop.bottom,
    ]
  result = @[]
  if numbers.len mod 2 == 0 and numbers.len >= 2 * MinPoints and
      numbers.allIt(it.fitsPage):
    for i in 0 ..< numbers.len div 2:
      result.add Point(x: float32(numbers[2 * i]), y: float32(numbers[2 * i + 1]))

proc readTies(
    work: var Work, r: var PdfReader, value: sink PdfObject
): tuple[ties: seq[Tie], allUsed: bool] =
  ## Returns the usable entries of `/Registration`, and whether all of it was usable.
  result = (newSeq[Tie](), false)
  var found = work.lookUp(r, value).value
  if found.kind == pkArray:
    result.allUsed = true
    for entry in found.arrayVal.mitems:
      let numbers = work.readNumbers(r, move(entry)).get(@[])
      if numbers.len == 4 and numbers[0].fitsPage and numbers[1].fitsPage:
        result.ties.add [numbers[0], numbers[1], numbers[2], numbers[3]]
      else:
        result.allUsed = false

func world(matrix: Matrix, x, y: float64): WorldPoint =
  WorldPoint(
    a: matrix[0] * x + matrix[2] * y + matrix[4],
    b: matrix[1] * x + matrix[3] * y + matrix[5],
  )

func differs(matrix: Matrix, tie: Tie): bool =
  ## Whether the tie's world point is, on the page, too far from the tie's page point.
  ## `matrix` must have an inverse.
  let back = matrix.inverse.get
  let there = matrix.world(tie[0], tie[1])
  let (dx, dy) = (tie[2] - there.a, tie[3] - there.b)
  let off = hypot(back[0] * dx + back[2] * dy, back[1] * dx + back[3] * dy)
  not (off <= RegistrationSlack)

proc addFromMatrix(
    work: var Work, r: var PdfReader, map: var MapPosition, dict: PdfDict, holder: int32
): bool =
  ## The control points are the corners of the frame, placed by `/CTM`. `/Registration`
  ## is only compared with it. Returns false, with a note, when the CTM gives no position.
  let matrix = work.readMatrix(r, dict.getOrDefault("CTM"))
  result = false
  if matrix.isSome:
    map.pagePoints = map.frame
    map.worldPoints = map.frame.mapIt(matrix.get.world(float64(it.x), float64(it.y)))
    result = map.worldPoints.allIt(it.a.isFinite and it.b.isFinite)
  if not result:
    r.addNote(nkMapMatrix, holder)
  elif "Registration" in dict:
    let (ties, allUsed) = work.readTies(r, dict.getOrDefault("Registration"))
    if not allUsed:
      r.addNote(nkMapPairs, holder)
    if ties.anyIt(matrix.get.differs(it)):
      r.addNote(nkMapRegistration, holder)

proc addFromRegistration(
    work: var Work, r: var PdfReader, map: var MapPosition, dict: PdfDict, holder: int32
): bool =
  ## Returns false, with a note, when `/Registration` gives fewer than three points.
  var allUsed = true
  if "Registration" in dict:
    let read = work.readTies(r, dict.getOrDefault("Registration"))
    allUsed = read.allUsed
    for tie in read.ties:
      map.pagePoints.add Point(x: float32(tie[0]), y: float32(tie[1]))
      map.worldPoints.add WorldPoint(a: tie[2], b: tie[3])
  result = map.pagePoints.len >= MinPoints
  if not result:
    r.addNote(nkMapPointsFew, holder)
  elif not allUsed:
    r.addNote(nkMapPairs, holder)

proc addParams(
    work: var Work,
    r: var PdfReader,
    params: var seq[(string, string)],
    name: string,
    value: sink PdfObject,
    depth = 0,
): bool =
  ## Adds the value under `name`, and what a dictionary or array holds under `name`, a
  ## dot and the key or index. Returns false when something had to be left out.
  result = true
  # A long name is built again for every entry below it, so it counts every time.
  work.count(r, name.len)
  var found = work.lookUp(r, value).value
  var text = ""
  case found.kind
  of pkDict, pkArray:
    if depth == MaxParamDepth:
      result = false
    elif found.kind == pkDict:
      for key, entry in found.dictVal:
        if not work.addParams(r, params, name & "." & key, entry, depth + 1):
          result = false
    else:
      for i, entry in found.arrayVal.mpairs:
        if not work.addParams(r, params, name & "." & $i, move(entry), depth + 1):
          result = false
  of pkStream:
    result = false
  of pkString:
    text = move(found.strVal)
  of pkName:
    text = string(found.nameVal)
  of pkBool:
    text = $found.boolVal
  of pkInt:
    text = $found.intVal
  of pkReal:
    text = $found.realVal
  of pkNull, pkRef:
    text = "null"
  if found.kind notin {pkDict, pkArray, pkStream}:
    params.add (name, text)

proc systemKind(
    work: var Work, r: var PdfReader, projection: PdfDict, holder: int32
): MapSystemKind =
  ## Every `/ProjectionType` but GEODETIC names a projection.
  result = mkUnstated
  if "ProjectionType" in projection:
    let value = work.lookUp(r, projection.getOrDefault("ProjectionType")).value
    let name =
      case value.kind
      of pkString:
        value.strVal
      of pkName:
        string(value.nameVal)
      else:
        ""
    if name == "GEODETIC":
      result = mkGeographic
    elif name.len > 0:
      result = mkProjected
    else:
      r.addNote(nkMapSystem, holder)

proc addSystems(
    work: var Work, r: var PdfReader, map: var MapPosition, dict: PdfDict, holder: int32
) =
  ## Keeps `/Projection` and `/Display` as written, and takes the kind from the former.
  for key in ["Projection", "Display"]:
    if key in dict:
      let system = work.lookUp(r, dict.getOrDefault(key)).value
      if system.kind != pkDict:
        r.addNote(nkMapSystem, holder)
      else:
        if key == "Projection":
          map.kind = work.systemKind(r, system.dictVal, holder)
        if not work.addParams(r, map.params, key, system):
          r.addNote(nkMapParams, holder)

proc readMap(
    work: var Work, r: var PdfReader, value: sink PdfObject, page: PdfPage
): Option[MapPosition] =
  ## Returns none, with a note, for an entry of `/LGIDict` that gives no position.
  result = none(MapPosition)
  let found = work.lookUp(r, value)
  let holder = if found.id.num != 0: found.id.num else: page.id.num
  if found.value.kind != pkDict:
    r.addNote(nkMapTerraGo, holder)
  else:
    let dict = addr found.value.dictVal
    var map = MapPosition(form: mfTerraGo)
    map.frame = work.outline(r, dict[], page.cropBox)
    if map.frame.len == 0:
      r.addNote(nkMapNeatline, holder)
    else:
      let placed =
        if "CTM" in dict[]:
          work.addFromMatrix(r, map, dict[], holder)
        else:
          work.addFromRegistration(r, map, dict[], holder)
      if placed:
        work.addSystems(r, map, dict[], holder)
        result = some(map)

proc terraGoPositions*(
    work: var Work, r: var PdfReader, page: PdfPage
): seq[MapPosition] =
  ## Returns the maps of the page's `/LGIDict`, one dictionary or an array of them, in
  ## the file's order. `mapPositions` tells the rules.
  result = @[]
  if "LGIDict" in page.dict:
    var found = work.lookUp(r, page.dict.getOrDefault("LGIDict"))
    var entries: seq[PdfObject] = @[]
    if found.value.kind == pkArray:
      entries = move(found.value.arrayVal)
    else:
      # By its reference, so that a note has the number of the dictionary.
      entries.add page.dict.getOrDefault("LGIDict")
    for entry in entries.mitems:
      var map = work.readMap(r, move(entry), page)
      if map.isSome:
        result.add move(map.get)
