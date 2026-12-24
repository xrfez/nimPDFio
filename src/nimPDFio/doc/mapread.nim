## Reads where the maps on a page lie in the world, from the page's viewports and its
## `/LGIDict`.

import std/[math, options, sequtils]
import ../[mapposition, objects, reader]
import ./[mapterrago, mapwork, pages]

type
  Pair = array[2, float64] ## Two numbers that belong together. An unusable one is NaN.
  MapBox = array[2, Pair]
    ## Two opposite corners as `/BBox` writes them. They are not sorted: the order says
    ## which way the unit square lies on the page.

const UnitSquare: seq[Pair] = @[[0.0, 0.0], [0.0, 1.0], [1.0, 1.0], [1.0, 0.0]]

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

proc readList(work: var Work, r: var PdfReader, value: sink PdfObject): seq[Pair] =
  ## Returns no pairs for anything that is no list, whatever the reason.
  result = @[]
  var found = work.lookUp(r, value).value
  if found.kind == pkArray:
    result = newSeqWith((found.arrayVal.len + 1) div 2, [NaN, NaN])
    for i, number in found.arrayVal.mpairs:
      result[i div 2][i mod 2] = work.readNumber(r, move(number))

func place(box: MapBox, pair: Pair): Option[Point] =
  ## Turns a place in the unit square into one on the page: (0, 0) is the box's first
  ## corner and (1, 1) its second.
  let x = box[0][0] + pair[0] * (box[1][0] - box[0][0])
  let y = box[0][1] + pair[1] * (box[1][1] - box[0][1])
  if x.fitsPage and y.fitsPage:
    result = some(Point(x: float32(x), y: float32(y)))
  else:
    result = none(Point)

proc readBox(work: var Work, r: var PdfReader, value: sink PdfObject): Option[MapBox] =
  ## Returns none for an empty box, and for one with a corner that cannot be placed.
  result = none(MapBox)
  let corners = work.readList(r, value)
  if corners.len == 2:
    let box = [corners[0], corners[1]]
    let hasExtent = box[0][0] != box[1][0] and box[0][1] != box[1][1]
    # All four corners: at the limit of a page number, rounding can push one past it.
    if hasExtent and UnitSquare.allIt(box.place(it).isSome):
      result = some(box)

proc readMeasure(
    work: var Work, r: var PdfReader, viewport: PdfDict, holder: int32
): Option[PdfDict] =
  ## Returns the measure of a viewport that is a map. A plain drawing scale is none.
  result = none(PdfDict)
  if "Measure" in viewport:
    var measure = work.lookUp(r, viewport.getOrDefault("Measure")).value
    if measure.kind != pkDict:
      r.addNote(nkViewportWrong, holder)
    else:
      let subtype = work.lookUp(r, measure.dictVal.getOrDefault("Subtype")).value
      if subtype.kind == pkName and string(subtype.nameVal) == "GEO":
        result = some(move(measure.dictVal))
      elif "GPTS" in measure.dictVal or
          ("Subtype" in measure.dictVal and subtype.kind != pkName):
        r.addNote(nkViewportWrong, holder)

func systemKind(typeName: PdfObject): MapSystemKind =
  result = mkUnstated
  if typeName.kind == pkName:
    case string(typeName.nameVal)
    of "GEOGCS":
      result = mkGeographic
    of "PROJCS":
      result = mkProjected
    else:
      discard

proc readSystem(
    work: var Work, r: var PdfReader, measure: PdfDict, key: string, holder: int32
): Option[MapSystem] =
  ## Reads what it can of the coordinate system under `key`, and notes what it cannot.
  ## Returns none, without a note, when the key is absent.
  result = none(MapSystem)
  if key in measure:
    let system = work.lookUp(r, measure.getOrDefault(key)).value
    if system.kind != pkDict:
      r.addNote(nkMapSystem, holder)
    else:
      let typeName = work.lookUp(r, system.dictVal.getOrDefault("Type")).value
      var read = MapSystem(kind: systemKind(typeName))
      let epsg = work.lookUp(r, system.dictVal.getOrDefault("EPSG")).value
      let epsgFits = epsg.kind == pkInt and epsg.intVal in 1'i64 .. int64(int32.high)
      if epsgFits:
        read.epsg = int(epsg.intVal)
      var wkt = work.lookUp(r, system.dictVal.getOrDefault("WKT")).value
      let wktFits = wkt.kind == pkString and wkt.strVal.len > 0
      if wktFits:
        read.wkt = move(wkt.strVal)
      let isWhole =
        read.kind != mkUnstated and (epsgFits or wktFits) and
        (epsgFits or "EPSG" notin system.dictVal) and
        (wktFits or "WKT" notin system.dictVal)
      if not isWhole:
        r.addNote(nkMapSystem, holder)
      result = some(read)

proc frameOf(
    work: var Work, r: var PdfReader, measure: PdfDict, box: MapBox, holder: int32
): seq[Point] =
  ## Without `/Bounds` the frame is the box. An outline with an unusable corner is not
  ## used, as without that corner it would be another one.
  let corners = work.readList(r, measure.getOrDefault("Bounds"))
  let placed = corners.mapIt(box.place(it))
  if placed.len >= MinPoints and placed.allIt(it.isSome):
    result = placed.mapIt(it.get)
  else:
    if "Bounds" in measure:
      r.addNote(nkMapBounds, holder)
    result = UnitSquare.mapIt(box.place(it).get)

proc addPairs(map: var MapPosition, box: MapBox, local, world: seq[Pair]): bool =
  ## Adds the control points that are usable on both sides. Returns whether all were.
  for i in 0 ..< min(local.len, world.len):
    let point = box.place(local[i])
    if point.isSome and world[i].all(isFinite):
      map.pagePoints.add point.get
      map.worldPoints.add WorldPoint(a: world[i][0], b: world[i][1])
  result = map.pagePoints.len == max(local.len, world.len)

proc readMap(
    work: var Work, r: var PdfReader, measure: PdfDict, box: MapBox, holder: int32
): Option[MapPosition] =
  ## Returns none when `/GPTS` and `/LPTS` give no position. Nothing stands in for them.
  result = none(MapPosition)
  var map = MapPosition(form: mfIso)
  let local = work.readList(r, measure.getOrDefault("LPTS"))
  let world = work.readList(r, measure.getOrDefault("GPTS"))
  let allUsed = map.addPairs(box, local, world)
  if map.pagePoints.len < MinPoints:
    r.addNote(nkMapPointsFew, holder)
  else:
    if not allUsed:
      r.addNote(nkMapPairs, holder)
    map.frame = work.frameOf(r, measure, box, holder)
    var system = work.readSystem(r, measure, "GCS", holder)
    if system.isSome:
      map.kind = system.get.kind
      map.epsg = system.get.epsg
      map.wkt = move(system.get.wkt)
    else:
      r.addNote(nkMapSystem, holder) # Unlike /DCS, every map must have one.
    map.display = work.readSystem(r, measure, "DCS", holder)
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
      let box = work.readBox(r, edges)
      if box.isNone:
        r.addNote(nkMapBox, holder)
      else:
        result = work.readMap(r, measure.get, box.get, holder)

proc mapPositions*(r: var PdfReader, page: PdfPage): seq[MapPosition] =
  ## Returns the position of every map on the page: first those of the viewports in
  ## `/VP` that have a geospatial measure (`mfIso`), then those of the page's `/LGIDict`
  ## (`mfTerraGo`), each form in the file's order. A file can state one map in both
  ## forms, and then both are returned. `page` must come from the same reader.
  ##
  ## A sheet often has an inset that lies on the main map, and where viewports overlap,
  ## the last one that contains a point is the one that counts there.
  ##
  ## Page points and the frame are in the page's own units, as its boxes and its
  ## drawing are. UserUnit is not applied. `MapPosition` tells what the numbers of the
  ## world points are in each form. Nothing is converted, and neither the range of the
  ## numbers nor the spread of the points is checked. A key that is there and gives
  ## nothing usable is noted.
  ##
  ## `/LPTS` and `/Bounds` are places in a unit square, in which (0, 0) is the first
  ## corner of `/BBox` as written and (1, 1) the second.
  ##
  ## A viewport's map needs a usable `/BBox`, `/GPTS` and `/LPTS`, with three control
  ## points at least. Without them it is left out, and nothing stands in for a list that
  ## is missing or cannot be read. A control point without a usable partner is left out.
  ##
  ## A map in `/LGIDict` has `/Neatline` as its frame, or the page's crop box when the
  ## key is absent. A `/Neatline` that is there needs three corners at least, all usable.
  ## With `/CTM` the control points are the corners of the frame, and the map is left
  ## out when the CTM is not six numbers of an invertible matrix, whatever else the
  ## dictionary holds. `/Registration` counts only when the key `/CTM` is absent, and
  ## then needs three usable points. Numbers may be written as strings.
  ##
  ## Raises `PdfLimitError` when an object the maps need exceeds a limit, and when all
  ## of them together exceed `maxMapBytes`.
  result = @[]
  var work = Work()
  if "VP" in page.dict:
    var viewports = work.lookUp(r, page.dict.getOrDefault("VP")).value
    if viewports.kind != pkArray:
      r.addNote(nkViewportWrong, page.id.num)
    else:
      for viewport in viewports.arrayVal.mitems:
        var map = work.readViewport(r, move(viewport), page)
        if map.isSome:
          result.add move(map.get)
  result.add work.terraGoPositions(r, page)
