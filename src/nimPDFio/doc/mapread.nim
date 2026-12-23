## Reads where the maps on a page lie in the world, from the page's viewports.

import std/[math, options, parseutils, sequtils, sets, strutils]
import ../[limits, mapposition, objects, reader]
import ./pages

type
  Pair = array[2, float64] ## Two numbers that belong together. An unusable one is NaN.

  ListKind = enum
    lkAbsent ## The file left the list out, or gave null.
    lkFailed ## The list is there, but a broken reference or damage hides it.
    lkPairs

  PointList = object
    kind: ListKind
    pairs: seq[Pair]

  Work = object ## What reading the maps of one page has met so far.
    bytes: int
    nulls: HashSet[PdfRef]
      ## References that led to nothing, so that a damaged object is parsed only once
      ## however often a list names it.
    failed: HashSet[PdfRef]
      ## Of those, the ones that were a broken reference or damage, not null.

const
  UnitSquare: seq[Pair] = @[[0.0, 0.0], [0.0, 1.0], [1.0, 1.0], [1.0, 0.0]]
  MinPoints = 3 ## An outline and a position in the world both need as many.
  MaxPageNumber = 3.4e38 ## Just below the largest `float32`.

func notedDamaged(r: PdfReader, num: int32): bool =
  for note in r.notes:
    if note.num == num and note.what in {nkObjectUnreadable, nkEmptyObject}:
      return true

func objectIsInUse(r: PdfReader, id: PdfRef): bool =
  for known in r.refs:
    if known == id:
      return true

func refFailed(r: PdfReader, id: PdfRef): bool =
  ## A null result that is not an object the file has. An object whose value is
  ## null is the file giving null. `0 0 R` is already null, so it never arrives here.
  if r.notedDamaged(id.num):
    result = true
  else:
    result = not r.objectIsInUse(id)

proc lookUp(work: var Work, r: var PdfReader, value: sink PdfObject): PdfFound =
  ## Many small viewports can name one large object, so what is looked up is limited.
  ## A reference that came back null keeps the caller's id, so a chain is judged once.
  if value.kind != pkRef:
    result = PdfFound(value: value)
  elif value.refVal in work.nulls:
    result = PdfFound(id: value.refVal)
  else:
    let named = value.refVal
    result = r.lookUp(value)
    if result.value.kind == pkNull:
      if refFailed(r, result.id):
        work.failed.incl named
      result.id = named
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

proc readList(work: var Work, r: var PdfReader, value: sink PdfObject): PointList =
  ## A missing key, null, or a reference to null is absent. A broken reference,
  ## damage, or a value that is no list is failed, and is not read as empty.
  var found = work.lookUp(r, value)
  if found.id in work.failed:
    result = PointList(kind: lkFailed)
  elif found.value.kind == pkNull:
    result = PointList(kind: lkAbsent)
  elif found.value.kind == pkArray:
    var pairs = newSeqWith((found.value.arrayVal.len + 1) div 2, [NaN, NaN])
    for i, number in found.value.arrayVal.mpairs:
      pairs[i div 2][i mod 2] = work.readNumber(r, move(number))
    result = PointList(kind: lkPairs, pairs: pairs)
  else:
    result = PointList(kind: lkFailed)

proc readBox(work: var Work, r: var PdfReader, value: sink PdfObject): Option[PdfBox] =
  ## Returns the box in the page's own units. Any two opposite corners are accepted.
  result = none(PdfBox)
  let corners = work.readList(r, value)
  if corners.kind == lkPairs and corners.pairs.len == 2:
    let xs = [corners.pairs[0][0], corners.pairs[1][0]]
    let ys = [corners.pairs[0][1], corners.pairs[1][1]]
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

func crsProjected(word: string): Option[bool] =
  case word.toUpperAscii
  of "PROJCS", "PROJCRS", "PROJECTEDCRS":
    result = some(true)
  of "GEOGCS", "GEOGCRS", "GEOGRAPHICCRS":
    result = some(false)
  else:
    result = none(bool)

func firstWktWord(wkt: string): string =
  var word = ""
  discard wkt.parseIdent(word, wkt.skipWhitespace)
  result = word

func namedKind(
    typeName: PdfObject, wkt: string
): tuple[projected: Option[bool], disagree: bool] =
  ## The well-known text is believed when both name a kind and they differ, as that
  ## text is what a caller hands to a coordinate library.
  let named =
    if typeName.kind == pkName:
      crsProjected(string(typeName.nameVal))
    else:
      none(bool)
  let written = crsProjected(firstWktWord(wkt))
  if named.isSome and written.isSome:
    if named.get != written.get:
      result = (written, true)
    else:
      result = (written, false)
  elif written.isSome:
    result = (written, false)
  else:
    result = (named, false)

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
    let named = namedKind(kind, read.wkt)
    read.projected = named.projected.get(false)

    let isWhole =
      (epsgFits or wktFits) and (epsgFits or epsg.kind == pkNull) and
      (wktFits or wkt.kind == pkNull) and named.projected.isSome
    if named.disagree or not isWhole:
      r.addNote(nkMapSystem, holder)
    result = some(read)
  elif system.kind != pkNull:
    r.addNote(nkMapSystem, holder)

proc frameOf(
    r: var PdfReader, box: PdfBox, bounds: PointList, holder: int32
): seq[Point] =
  ## A `/Bounds` with an unusable corner is not used, as without that corner it would
  ## be another outline. One that cannot be read is not used either.
  let placed =
    if bounds.kind == lkPairs:
      bounds.pairs.mapIt(box.place(it))
    else:
      newSeq[Option[Point]]()
  if bounds.kind == lkPairs and placed.len >= MinPoints and placed.allIt(it.isSome):
    result = placed.mapIt(it.get)
  else:
    if bounds.kind != lkAbsent:
      r.addNote(nkMapBounds, holder)
    result = UnitSquare.mapIt(box.place(it).get)

func dropClosingRepeat(bounds: PointList, worldCount: int): PointList =
  ## A closed outline repeats its first corner. That repeat is not a missing pair
  ## when it is the only extra one. The frame keeps the full outline.
  result = bounds
  if bounds.pairs.len == worldCount + 1 and bounds.pairs.len >= 2 and
      bounds.pairs[^1] == bounds.pairs[0]:
    result.pairs = bounds.pairs[0 ..< bounds.pairs.high]

func pagePointList(local, bounds: PointList, worldCount: int): PointList =
  ## The only place that chooses page points. Corners of `/Bounds`, then of the box,
  ## stand in only for a list the file leaves out or gives as null.
  if local.kind == lkFailed:
    result = PointList(kind: lkFailed)
  elif local.kind == lkPairs:
    result = local
  elif bounds.kind == lkFailed:
    result = PointList(kind: lkFailed)
  elif bounds.kind == lkPairs:
    result = bounds.dropClosingRepeat(worldCount)
  else:
    result = PointList(kind: lkPairs, pairs: UnitSquare)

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
  let bounds = work.readList(r, measure.getOrDefault("Bounds"))
  let local = work.readList(r, measure.getOrDefault("LPTS"))
  let world = work.readList(r, measure.getOrDefault("GPTS"))
  let worldPairs =
    if world.kind == lkPairs:
      world.pairs
    else:
      newSeq[Pair]()
  let points = pagePointList(local, bounds, worldPairs.len)
  let allUsed = map.addPairs(box, points.pairs, worldPairs)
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
      let box = work.readBox(r, edges)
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
  ## Page points and the frame are in the page's own units, as its boxes and its
  ## drawing are. UserUnit is not applied. World points are latitude and longitude in
  ## degrees, even when the map's coordinate system is a projected one. Nothing is
  ## converted, and neither the range of the degrees nor the spread of the points is
  ## checked.
  ##
  ## Without `/LPTS`, or when it is null, the world points belong to the corners of
  ## `/Bounds`, or else of the viewport's box. A list that is there but cannot be read
  ## is not replaced by those corners: the map is left out. A control point without a
  ## usable partner is left out with a note, and so is a map with fewer than three. A
  ## position in the older `/LGIDict` is noted and not read.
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
