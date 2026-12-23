## Reads where the maps on a page lie in the world, from the page's viewports.

import std/[math, options, parseutils, sequtils, sets, strutils]
import ../[limits, mapposition, objects, reader]
import ./pages

type
  Pair = array[2, float64] ## Two numbers that belong together. An unusable one is NaN.

  Work = object ## What reading the maps of one page has met so far.
    bytes: int
    nulls: HashSet[PdfRef]
      ## References that led to nothing, so that a damaged object is parsed only once
      ## however often a list names it.

const
  UnitSquare: seq[Pair] = @[[0.0, 0.0], [0.0, 1.0], [1.0, 1.0], [1.0, 0.0]]
  MinPoints = 3 ## An outline and a position in the world both need as many.
  MaxPageNumber = 3.4e38 ## Just below the largest `float32`.

proc lookUp(work: var Work, r: var PdfReader, value: sink PdfObject): PdfFound =
  ## Many small viewports can name one large object, so what is looked up is limited.
  if value.kind != pkRef:
    result = PdfFound(value: value)
  elif value.refVal in work.nulls:
    result = PdfFound(id: value.refVal)
  else:
    let named = value.refVal
    result = r.lookUp(value)
    if result.value.kind == pkNull:
      work.nulls.incl named
    work.bytes += result.value.memoryBytes
    if work.bytes > r.limits.maxMapBytes:
      raise limitError("maxMapBytes")

func isFinite(number: float64): bool =
  number.classify notin {fcNan, fcInf, fcNegInf}

func fitsPage(number: float64): bool =
  ## False for NaN too.
  abs(number) <= MaxPageNumber

proc readNumber(work: var Work, r: var PdfReader, value: sink PdfObject): float64 =
  ## Returns NaN for a value that is no number.
  let found = work.lookUp(r, value).value
  case found.kind
  of pkInt:
    result = float64(found.intVal)
  of pkReal:
    result = found.realVal
  else:
    result = NaN

proc readPairs(
    work: var Work, r: var PdfReader, value: sink PdfObject
): Option[seq[Pair]] =
  ## Returns none for an absent list, and an empty one for a value that is no list.
  var list = work.lookUp(r, value).value
  case list.kind
  of pkNull:
    result = none(seq[Pair])
  of pkArray:
    var pairs = newSeqWith((list.arrayVal.len + 1) div 2, [NaN, NaN])
    for i, number in list.arrayVal.mpairs:
      pairs[i div 2][i mod 2] = work.readNumber(r, move(number))
    result = some(pairs)
  else:
    result = some(newSeq[Pair]())

proc readBox(
    work: var Work, r: var PdfReader, value: sink PdfObject, userUnit: float64
): Option[PdfBox] =
  ## Returns the box in points. Any two opposite corners are accepted.
  result = none(PdfBox)
  let corners = work.readPairs(r, value).get(@[])
  if corners.len == 2:
    let xs = [corners[0][0] * userUnit, corners[1][0] * userUnit]
    let ys = [corners[0][1] * userUnit, corners[1][1] * userUnit]
    if xs.all(fitsPage) and ys.all(fitsPage):
      let box = PdfBox(left: min(xs), bottom: min(ys), right: max(xs), top: max(ys))
      if box.left < box.right and box.bottom < box.top:
        result = some(box)

func place(box: PdfBox, pair: Pair): Option[Point] =
  ## Turns a place in the unit square, which stands for the box, into one on the page.
  let x = box.left + pair[0] * (box.right - box.left)
  let y = box.bottom + pair[1] * (box.top - box.bottom)
  if x.fitsPage and y.fitsPage:
    result = some(Point(x: float32(x), y: float32(y)))
  else:
    result = none(Point)

proc readMeasure(
    work: var Work, r: var PdfReader, viewport: PdfDict, holder: int32
): Option[PdfDict] =
  ## Returns the measure of a viewport that is a map. A plain drawing scale is none.
  result = none(PdfDict)
  var measure = work.lookUp(r, viewport.getOrDefault("Measure")).value
  case measure.kind
  of pkNull:
    discard
  of pkDict:
    let subtype = work.lookUp(r, measure.dictVal.getOrDefault("Subtype")).value
    if subtype.kind == pkName and string(subtype.nameVal) == "GEO":
      result = some(move(measure.dictVal))
    elif subtype.kind notin {pkNull, pkName} or "GPTS" in measure.dictVal:
      r.addNote(nkViewportWrong, holder)
  else:
    r.addNote(nkViewportWrong, holder)

func isProjected(kind: PdfObject, wkt: string): Option[bool] =
  ## Goes by `/Type`, or else by the first word of the well-known text.
  var word = ""
  if kind.kind == pkName:
    word = string(kind.nameVal)
  if word notin ["PROJCS", "GEOGCS"]:
    discard wkt.parseIdent(word, wkt.skipWhitespace)
  case word.toUpperAscii
  of "PROJCS", "PROJCRS", "PROJECTEDCRS":
    result = some(true)
  of "GEOGCS", "GEOGCRS", "GEOGRAPHICCRS":
    result = some(false)
  else:
    result = none(bool)

proc readSystem(
    work: var Work, r: var PdfReader, value: sink PdfObject, holder: int32
): Option[MapSystem] =
  ## Reads a coordinate system. Returns none, without a note, for an absent one.
  result = none(MapSystem)
  let system = work.lookUp(r, value).value
  if system.kind == pkDict:
    var read = MapSystem()
    let epsg = work.lookUp(r, system.dictVal.getOrDefault("EPSG")).value
    let epsgFits = epsg.kind == pkInt and epsg.intVal in 1'i64 .. int64(int32.high)
    if epsgFits:
      read.epsg = int(epsg.intVal)
    var wkt = work.lookUp(r, system.dictVal.getOrDefault("WKT")).value
    let wktFits = wkt.kind == pkString and wkt.strVal.len > 0
    if wktFits:
      read.wkt = move(wkt.strVal)
    let kind = work.lookUp(r, system.dictVal.getOrDefault("Type")).value
    let projected = isProjected(kind, read.wkt)
    read.projected = projected.get(false)

    let isWhole =
      (epsgFits or wktFits) and (epsgFits or epsg.kind == pkNull) and
      (wktFits or wkt.kind == pkNull) and projected.isSome
    if not isWhole:
      r.addNote(nkMapSystem, holder)
    result = some(read)
  elif system.kind != pkNull:
    r.addNote(nkMapSystem, holder)

proc frameOf(
    r: var PdfReader, box: PdfBox, bounds: Option[seq[Pair]], holder: int32
): seq[Point] =
  ## A `/Bounds` with an unusable corner is not used, as without that corner it would
  ## be another outline.
  let corners = bounds.get(UnitSquare).mapIt(box.place(it))
  if corners.len >= MinPoints and corners.allIt(it.isSome):
    result = corners.mapIt(it.get)
  else:
    r.addNote(nkMapBounds, holder)
    result = UnitSquare.mapIt(box.place(it).get)

proc addPairs(map: var MapPosition, box: PdfBox, local, world: seq[Pair]): bool =
  ## Adds the control points that are usable on both sides. Returns whether all were.
  for i in 0 ..< min(local.len, world.len):
    let point = box.place(local[i])
    if point.isSome and world[i].all(isFinite):
      map.pagePoints.add point.get
      map.worldPoints.add WorldPoint(a: world[i][0], b: world[i][1])
  result = map.pagePoints.len == max(local.len, world.len)

proc readMap(
    work: var Work, r: var PdfReader, measure: PdfDict, box: PdfBox, holder: int32
): Option[MapPosition] =
  result = none(MapPosition)
  var map = MapPosition(form: mfIso)
  let bounds = work.readPairs(r, measure.getOrDefault("Bounds"))
  var local = work.readPairs(r, measure.getOrDefault("LPTS"))
  if local.isNone:
    local = bounds
  let world = work.readPairs(r, measure.getOrDefault("GPTS")).get(@[])
  let allUsed = map.addPairs(box, local.get(UnitSquare), world)
  if map.pagePoints.len < MinPoints:
    r.addNote(nkMapPointsFew, holder)
  else:
    if not allUsed:
      r.addNote(nkMapPairs, holder)
    map.frame = r.frameOf(box, bounds, holder)
    var system = work.readSystem(r, measure.getOrDefault("GCS"), holder)
    if system.isSome:
      map.projected = system.get.projected
      map.epsg = system.get.epsg
      map.wkt = move(system.get.wkt)
    else:
      r.addNote(nkMapSystem, holder)
    map.display = work.readSystem(r, measure.getOrDefault("DCS"), holder)
    result = some(map)

proc readViewport(
    work: var Work, r: var PdfReader, value: sink PdfObject, page: PdfPage
): Option[MapPosition] =
  ## Returns none for a viewport that is no map, or no usable one.
  result = none(MapPosition)
  let viewport = work.lookUp(r, value)
  let holder = if viewport.id.num != 0: viewport.id.num else: page.id.num
  if viewport.value.kind != pkDict:
    r.addNote(nkViewportWrong, holder)
  else:
    let measure = work.readMeasure(r, viewport.value.dictVal, holder)
    if measure.isSome:
      let edges = viewport.value.dictVal.getOrDefault("BBox")
      let box = work.readBox(r, edges, page.userUnit)
      if box.isNone:
        r.addNote(nkMapBox, holder)
      else:
        result = work.readMap(r, measure.get, box.get, holder)

proc mapPositions*(r: var PdfReader, page: PdfPage): seq[MapPosition] =
  ## Returns the position of every map on the page, from the viewports in `/VP` that have
  ## a geospatial measure. `page` must come from the same reader.
  ##
  ## The maps are in the file's order. A sheet often has an inset that lies on the main
  ## map, and where viewports overlap, the last one that contains a point is the one
  ## that counts there.
  ##
  ## Page points are in points: the page's units, as in its boxes, times
  ## `page.userUnit`. World points are latitude and longitude in degrees, even when the
  ## map's coordinate system is a projected one. Nothing is converted, and neither the
  ## range of the degrees nor the spread of the points is checked.
  ##
  ## Without `/LPTS`, the world points belong to the corners of `/Bounds`, or else of
  ## the viewport's box. A control point without a usable partner is left out with a
  ## note, and so is a map with fewer than three. A position in the older `/LGIDict` is
  ## noted and not read.
  ## Raises `PdfLimitError` when an object the maps need exceeds a limit, and when all
  ## of them together exceed `maxMapBytes`.
  result = @[]
  if page.dict.getOrDefault("LGIDict").kind != pkNull:
    r.addNote(nkMapTerraGo, page.id.num)
  var work = Work()
  var viewports = work.lookUp(r, page.dict.getOrDefault("VP")).value
  case viewports.kind
  of pkNull:
    discard
  of pkArray:
    for viewport in viewports.arrayVal.mitems:
      var map = work.readViewport(r, move(viewport), page)
      if map.isSome:
        result.add move(map.get)
  else:
    r.addNote(nkViewportWrong, page.id.num)
