## Each guard is named with the case that fails when that guard is removed.
## readBox nonzero extent: unusableBox. fitsPage: notFinite, hugeNumbersInTheFile.
## Corners kept as written: broke by sorting them in readBox again, boxFromEveryCorner
## failed. Distances alone did not show this: a mirrored map has the same distances.
## Every corner of the box can be placed: notFinite.
## Fewer than three control points: tooFewPairs. Measure must be /GEO: unusableViewports.
## A control point needs a usable partner: unusablePairKeepsTheOthersTogether.
## An outline with an unusable corner is not used: unusableBounds.
## maxMapBytes: limitOfMapBytes. An object that led to nothing: damagedObjectNamedOften.
## No list is replaced: everyPart failed when the corners of the box stood in for /LPTS.
## A key that is there and gives nothing usable is noted: everyPart for each part, and
## measureThatIsNoMap for a /Subtype without /GPTS. An absent one is not: noViewport for
## /VP, measureThatIsNoMap for /Subtype, geographicMap and everyPart for the others.
## A system needs /EPSG or /WKT: systems.
## A viewport's note keeps the number of the reference that names it: chainToNothing.
## UserUnit is not applied: largerUnit.
## Broke by giving mapposition its own Point again: samePoint failed to compile,
## ambiguous identifier: 'Point' (geometry.Point, mapposition.Point).

import std/[assertions, math, options, sequtils, strutils]
import nimPDFio/[geometry, limits, mapposition, objects, reader]
import nimPDFio/doc/[mapread, pages]
import ./fuzz/fdocmap

const
  Degrees = "/GPTS[40 -105 41 -105 41 -104 40 -104]"
  Corners = "/LPTS[0 0 0 1 1 1 1 0]"
  Wgs84 = "/GCS<</Type/GEOGCS/EPSG 4326>>"
  Box = "/BBox[100 200 300 600]"

  BoxPoints = @[(100.0, 200.0), (100.0, 600.0), (300.0, 600.0), (300.0, 200.0)]
  DegreePoints = @[(40.0, -105.0), (41.0, -105.0), (41.0, -104.0), (40.0, -104.0)]

func note(what: PdfNoteKind, num = 3'i32): PdfNote =
  ## Object 3 is the page.
  PdfNote(what: what, num: num)

func pt(points: seq[Point]): seq[(float, float)] =
  points.mapIt((float(it.x), float(it.y)))

func deg(points: seq[WorldPoint]): seq[(float, float)] =
  points.mapIt((it.a, it.b))

func geo(entries: string, box = Box): string =
  ## A viewport with a geospatial measure.
  "<<" & box & "/Measure<</Subtype/GEO" & entries & ">>>>"

proc read(
    pdf: string, notes: openArray[PdfNote] = [], limits = PdfLimits()
): seq[MapPosition] =
  ## The maps of a page that must give exactly these notes.
  var r = openPdf(pdf, limits)
  let pages = r.readPages
  result = r.mapPositions(r.page(pages, 0))
  doAssert r.notes == @notes, $r.notes

proc oneMap(
    entries: string, notes: openArray[PdfNote] = [], box = Box, more: seq[string] = @[]
): MapPosition =
  let maps = mapFile(@["/VP[" & geo(entries, box) & "]"] & more).read(notes)
  doAssert maps.len == 1, entries
  result = maps[0]

block noViewport:
  for entries in ["", "/VP[]"]:
    doAssert mapFile(entries).read.len == 0, entries

block geographicMap:
  let map = oneMap(Degrees & Corners & Wgs84)
  doAssert map.form == mfIso
  doAssert map.frame.pt == BoxPoints
  doAssert map.pagePoints.pt == BoxPoints
  # Latitude first, as in the file.
  doAssert map.worldPoints.deg == DegreePoints
  doAssert map.epsg == 4326 and map.wkt == "" and map.kind == mkGeographic
  doAssert map.display.isNone and map.params.len == 0

block projectedMap:
  # The world points stay degrees. Nothing is converted.
  const wkt = "PROJCS[\"made up\",GEOGCS[\"x\"]]"
  let map = oneMap(
    Degrees & Corners & "/GCS<</Type/PROJCS/EPSG 32613/WKT(" & wkt & ")>>" &
      "/DCS<</Type/GEOGCS/EPSG 4269>>"
  )
  doAssert map.kind == mkProjected and map.epsg == 32613 and map.wkt == wkt
  doAssert map.worldPoints.deg == DegreePoints
  doAssert map.display == some(MapSystem(kind: mkGeographic, epsg: 4269))

block everyPartBehindReferences:
  let pdf = mapFile(
    "/VP 4 0 R", "[5 0 R]", "<</BBox 6 0 R/Measure 7 0 R>>", "[100 14 0 R 300 600]",
    "<</Subtype 8 0 R/GPTS 9 0 R/LPTS 10 0 R/GCS 11 0 R>>", "/GEO",
    "[40 -105 41 -105 41 -104 40 -104]", "[0 0 0 1 1 1 1 0]",
    "<</Type 12 0 R/EPSG 13 0 R>>", "/PROJCS", "26713", "200",
  )
  let maps = pdf.read
  doAssert maps.len == 1
  doAssert maps[0].pagePoints.pt == BoxPoints
  doAssert maps[0].worldPoints.deg == DegreePoints
  doAssert maps[0].kind == mkProjected and maps[0].epsg == 26713

func sheet(part = "", value = ""): string =
  ## The entries of a page with one sound map, in which `part` has another value. An
  ## empty one leaves out its key.
  func entry(name, sound: string): string =
    let written = if name == part: value else: sound
    result =
      if written.len > 0:
        "/" & name & " " & written
      else:
        ""

  let system = entry("Type", "/PROJCS") & entry("EPSG", "26713") & entry("WKT", "(x)")
  let shown =
    entry("DCS/Type", "/GEOGCS") & entry("DCS/EPSG", "4269") & entry("DCS/WKT", "(y)")
  let measure =
    entry("Subtype", "/GEO") & entry("GPTS", "[40 -105 41 -105 41 -104 40 -104]") &
    entry("LPTS", "[0 0 0 1 1 1 1 0]") & entry("Bounds", "[0 0 .5 1 1 0]") &
    entry("GCS", "<<" & system & ">>") &
    entry("DCS", "<<" & shown.replace("/DCS/", "/") & ">>")
  let viewport =
    entry("BBox", "[100 200 300 600]") & entry("Measure", "<<" & measure & ">>")
  result = entry("VP", "[<<" & viewport & ">>]")

block everyPart:
  # Nothing is filled in for a part of a map, whatever is wrong with it. When its key is
  # there, a note always tells.
  const sound = MapPosition(
    form: mfIso,
    frame: @[Point(x: 100, y: 200), Point(x: 200, y: 600), Point(x: 300, y: 200)],
    pagePoints: @[
      Point(x: 100, y: 200),
      Point(x: 100, y: 600),
      Point(x: 300, y: 600),
      Point(x: 300, y: 200),
    ],
    worldPoints: DegreePoints.mapIt(WorldPoint(a: it[0], b: it[1])),
    kind: mkProjected,
    epsg: 26713,
    wkt: "x",
    display: some(MapSystem(kind: mkGeographic, epsg: 4269, wkt: "y")),
  )

  func without(part: string): seq[MapPosition] =
    ## What must be left of the sound map.
    var map = sound
    case part
    of "Bounds":
      map.frame = map.pagePoints
    of "GCS":
      map.kind = mkUnstated
      map.epsg = 0
      map.wkt = ""
    of "Type":
      map.kind = mkUnstated
    of "EPSG":
      map.epsg = 0
    of "WKT":
      map.wkt = ""
    of "DCS":
      map.display = none(MapSystem)
    of "DCS/Type":
      map.display.get.kind = mkUnstated
    of "DCS/EPSG":
      map.display.get.epsg = 0
    of "DCS/WKT":
      map.display.get.wkt = ""
    else:
      result = @[]
      return
    result = @[map]

  doAssert mapFile(sheet()).read == @[sound]
  const
    objects = [")", "0 0 R", "99 0 R", ""] ## Objects 4 to 7.
    faults = {
      "null": @[],
      "99 0 R": @[],
      "4 65536 R": @[],
      "2147483648 0 R": @[],
      "4 1 R": @[],
      "4 0 R": @[note(nkObjectUnreadable, 4)],
      "5 0 R": @[],
      "6 0 R": @[],
      "7 0 R": @[note(nkEmptyObject, 7)],
      "true": @[],
    } ## What is written for a part, and what the reader itself notes about it.
  for (part, own, optional) in [
    ("VP", nkViewportWrong, true),
    ("Measure", nkViewportWrong, true),
    ("Subtype", nkViewportWrong, false),
    ("BBox", nkMapBox, false),
    ("GPTS", nkMapPointsFew, false),
    ("LPTS", nkMapPointsFew, false),
    ("Bounds", nkMapBounds, true),
    ("GCS", nkMapSystem, false),
    ("Type", nkMapSystem, false),
    ("EPSG", nkMapSystem, true),
    ("WKT", nkMapSystem, true),
    ("DCS", nkMapSystem, true),
    ("DCS/Type", nkMapSystem, false),
    ("DCS/EPSG", nkMapSystem, true),
    ("DCS/WKT", nkMapSystem, true),
  ]:
    let left = without(part)
    let absent =
      if optional:
        @[]
      else:
        @[note(own)]
    doAssert mapFile(sheet(part, "")).read(absent) == left, part
    for (value, readerNotes) in faults:
      let pdf = mapFile(@[sheet(part, value)] & @objects)
      doAssert pdf.read(readerNotes & @[note(own)]) == left, part & " " & value

block measureThatIsNoMap:
  # A drawing scale may leave out /Subtype. One that is there must be a name.
  doAssert mapFile("/VP[<</Measure<</X[]>>>>]").read.len == 0
  for value in ["null", "99 0 R", "4 65536 R", "true"]:
    let pdf = mapFile("/VP[<</Measure<</Subtype " & value & ">>>>]")
    doAssert pdf.read([note(nkViewportWrong)]).len == 0, value

block sheetWithInset:
  # All maps are there in the file's order, and what is no map is passed over.
  let inset =
    geo("/GPTS[10 20 11 20 11 21]/LPTS[0 0 0 1 1 1]" & Wgs84, "/BBox[0 0 9 9]")
  let maps = mapFile(
    "/VP[" & geo(Degrees & Corners & Wgs84) & "<</BBox[0 0 5 5]>>" &
      "<</BBox[0 0 5 5]/Measure<</Subtype/RL>>>><</Measure<<>>>>" & inset & "]"
  ).read
  doAssert maps.len == 2
  doAssert maps[0].pagePoints.pt == BoxPoints
  doAssert maps[1].frame.pt == @[(0.0, 0.0), (0.0, 9.0), (9.0, 9.0), (9.0, 0.0)]
  doAssert maps[1].pagePoints.pt == @[(0.0, 0.0), (0.0, 9.0), (9.0, 9.0)]
  doAssert maps[1].worldPoints.deg == @[(10.0, 20.0), (11.0, 20.0), (11.0, 21.0)]

block turnedMap:
  # The outline stands on its corner, and the control points lie elsewhere.
  let map = oneMap(
    "/Bounds[0 .5 .5 1 1 .5 .5 0]/LPTS[.25 .25 .25 .75 .75 .75]" &
      "/GPTS[40 -105 41 -104 40 -103]" & Wgs84
  )
  doAssert map.frame.pt ==
    @[(100.0, 400.0), (200.0, 600.0), (300.0, 400.0), (200.0, 200.0)]
  doAssert map.pagePoints.pt == @[(150.0, 300.0), (150.0, 500.0), (250.0, 500.0)]
  doAssert map.worldPoints.deg == @[(40.0, -105.0), (41.0, -104.0), (40.0, -103.0)]

block boxFromEveryCorner:
  # /LPTS and /Bounds are measured from the first corner of /BBox as it is written to
  # the second, so the places themselves are compared.
  const
    LeftBottom = (100.0, 200.0)
    LeftTop = (100.0, 600.0)
    RightTop = (300.0, 600.0)
    RightBottom = (300.0, 200.0)
  # The places of (0,0), (0,1), (1,1) and (1,0).
  for (box, places) in [
    ("[100 200 300 600]", @[LeftBottom, LeftTop, RightTop, RightBottom]),
    ("[100 600 300 200]", @[LeftTop, LeftBottom, RightBottom, RightTop]),
    ("[300 200 100 600]", @[RightBottom, RightTop, LeftTop, LeftBottom]),
    ("[300 600 100 200]", @[RightTop, RightBottom, LeftBottom, LeftTop]),
  ]:
    let whole = oneMap(Degrees & Corners & Wgs84, box = "/BBox" & box)
    doAssert whole.pagePoints.pt == places, box
    doAssert whole.frame.pt == places, box
    let bounded =
      oneMap(Degrees & Corners & "/Bounds[0 0 0 1 1 1]" & Wgs84, box = "/BBox" & box)
    doAssert bounded.frame.pt == places[0 .. 2], box

block northUpFromTopCorner:
  # As real maps write it: the top corner first, and the southern latitudes at y = 1.
  let map =
    oneMap("/LPTS[0 1 0 0 1 0 1 1]" & Degrees & Wgs84, box = "/BBox[10 90 110 10]")
  doAssert map.pagePoints.pt ==
    @[(10.0, 10.0), (10.0, 90.0), (110.0, 90.0), (110.0, 10.0)]
  doAssert map.worldPoints.deg == DegreePoints

block largerUnit:
  # UserUnit is not applied. The box stays in the page's own units, as the drawing does.
  let raw = @[(50.0, 100.0), (50.0, 300.0), (150.0, 300.0), (150.0, 100.0)]
  let maps = mapFile(
    "/UserUnit 2/VP[" & geo(Degrees & Corners & Wgs84, "/BBox[50 100 150 300]") & "]"
  ).read
  doAssert maps[0].frame.pt == raw and maps[0].pagePoints.pt == raw

block unequalLists:
  let left = [note(nkMapPairs)]
  for lists in [
    "/GPTS[40 -105 41 -105 41 -104]" & Corners,
    Degrees & "/LPTS[0 0 0 1 1 1]",
    Degrees & "/LPTS[0 0 0 1 1 1 1]",
    "/GPTS[40 -105 41 -105 41 -104 40]" & Corners,
  ]:
    let map = oneMap(lists & Wgs84, left)
    doAssert map.pagePoints.pt == BoxPoints[0 .. 2], lists
    doAssert map.worldPoints.deg == DegreePoints[0 .. 2], lists

block unusablePairKeepsTheOthersTogether:
  for lists in [
    "/GPTS[40 -105 (a) -105 41 -104 40 -104]" & Corners,
    "/GPTS[40 -105 41 9 0 R 41 -104 40 -104]" & Corners,
    Degrees & "/LPTS[0 0 null 1 1 1 1 0]",
  ]:
    let map = oneMap(lists & Wgs84, [note(nkMapPairs)])
    doAssert map.pagePoints.pt == @[BoxPoints[0], BoxPoints[2], BoxPoints[3]], lists
    doAssert map.worldPoints.deg == @[DegreePoints[0], DegreePoints[2], DegreePoints[3]]

block tooFewPairs:
  for lists in [
    "",
    "/GPTS null" & Corners,
    "/GPTS[40 -105 41 -105]" & Corners,
    "/GPTS[40 -105 41 -105 41 null]" & Corners,
    "/GPTS 7" & Corners,
    # Neither the corners of /Bounds nor those of the box stand in for the page points.
    Degrees,
    Degrees & "/LPTS[]",
    Degrees & "/Bounds[0 0 0 1 1 1 1 0]",
    Degrees & "/LPTS null/Bounds[0 0 0 1 1 1 1 0]",
  ]:
    let pdf = mapFile("/VP[" & geo(lists & Wgs84) & "]")
    doAssert pdf.read([note(nkMapPointsFew)]).len == 0, lists

block notFinite:
  # The lexer refuses such numbers, but a caller can change a page.
  var r = openPdf(mapFile(""))
  let pages = r.readPages
  var page = r.page(pages, 0)
  func numbers(values: varargs[float, float]): PdfObject =
    toPdf(values.mapIt(toPdf(it)))
  proc mapsWith(r: var PdfReader, box, local, world: PdfObject): seq[MapPosition] =
    let measure = initPdfDict(
      @[("Subtype", toPdf(PdfName("GEO"))), ("LPTS", local), ("GPTS", world)]
    )
    page.dict["VP"] =
      toPdf(@[toPdf(initPdfDict(@[("BBox", box), ("Measure", toPdf(measure))]))])
    r.mapPositions(page)

  let box = numbers(100, 200, 300, 600)
  let square = numbers(0, 0, 0, 1, 1, 1, 1, 0)
  let world = numbers(40, -105, 41, -105, 41, -104, 40, -104)
  # A place too far off for a `float32` is not usable either.
  for wrong in [NaN, Inf, -Inf, 1e39, 1e308]:
    let local = r.mapsWith(box, numbers(0, 0, 0, wrong, 1, 1, 1, 0), world)
    doAssert local[0].pagePoints.pt == @[BoxPoints[0], BoxPoints[2], BoxPoints[3]]
    doAssert r.mapsWith(numbers(0, 0, 9, wrong), square, world).len == 0
  for wrong in [NaN, Inf, -Inf]:
    let there = r.mapsWith(box, square, numbers(40, -105, wrong, 0, 41, -104, 40, -104))
    doAssert there[0].worldPoints.deg ==
      @[DegreePoints[0], DegreePoints[2], DegreePoints[3]]
  # Here x1 + (x2 - x1) rounds past x2, out of what a page can hold.
  let edge = numbers(-2.227490868292893e38, 200, 3.4e38, 600)
  doAssert r.mapsWith(edge, square, world).len == 0
  doAssert r.notes == @[note(nkMapPairs), note(nkMapSystem), note(nkMapBox)]

block hugeNumbersInTheFile:
  let far = "1" & repeat('0', 39)
  let map =
    oneMap(Degrees & "/LPTS[0 0 0 " & far & " 1 1 1 0]" & Wgs84, [note(nkMapPairs)])
  doAssert map.pagePoints.len == 3

block unusableBounds:
  # Without one of its corners an outline would be another one.
  for bounds in ["[0 0 0 1]", "[0 0 0 1 1 1 1]", "[0 0 0 1 1 1 1 (a)]", "7", "[]"]:
    let map =
      oneMap(Degrees & Corners & Wgs84 & "/Bounds " & bounds, [note(nkMapBounds)])
    doAssert map.frame.pt == BoxPoints and map.pagePoints.pt == BoxPoints, bounds

block unusableBox:
  for box in [
    "", "/BBox 7", "/BBox[1 2 3]", "/BBox[1 2 3 4 5]", "/BBox[1 2 3 (a)]",
    "/BBox[1 2 1 9]", "/BBox[1 2 9 2]", "/BBox[9 2 1 2]",
  ]:
    let pdf = mapFile("/VP[" & geo(Degrees & Corners & Wgs84, box) & "]")
    doAssert pdf.read([note(nkMapBox)]).len == 0, box

block systems:
  proc system(gcs: string, notes: openArray[PdfNote] = []): MapPosition =
    oneMap(Degrees & Corners & gcs, notes)

  let faulty = [note(nkMapSystem)]
  # Only /Type tells the kind. A well-known text that says otherwise is handed on as it is.
  for (name, kind) in {"GEOGCS": mkGeographic, "PROJCS": mkProjected}:
    for wkt in ["GEOGCS[1]", "PROJCS[1]", "COMPD_CS[1,PROJCS[2]]", "BOUNDCRS[1]"]:
      let map = system("/GCS<</Type/" & name & "/WKT(" & wkt & ")>>")
      doAssert map.kind == kind and map.wkt == wkt and map.epsg == 0, wkt
  for name in ["", "/Type/CS", "/Type/projcs", "/Type(PROJCS)"]:
    let map = system("/GCS<<" & name & "/WKT(PROJCS[1])>>", faulty)
    doAssert map.kind == mkUnstated and map.wkt == "PROJCS[1]", name
  let bare = system("/GCS<</Type/GEOGCS>>", faulty)
  doAssert bare.kind == mkGeographic and bare.epsg == 0 and bare.wkt == ""
  for epsg in ["0", "-1", "2147483648", "1.5", "/A"]:
    let map = system("/GCS<</Type/PROJCS/WKT(PROJCS[1])/EPSG " & epsg & ">>", faulty)
    doAssert map.epsg == 0 and map.wkt == "PROJCS[1]" and map.kind == mkProjected, epsg
  for wkt in ["7", "()"]:
    let map = system("/GCS<</Type/PROJCS/EPSG 26713/WKT " & wkt & ">>", faulty)
    doAssert map.epsg == 26713 and map.wkt == "", wkt

block unusableViewports:
  let good = geo(Degrees & Corners & Wgs84)
  let faulty = [note(nkViewportWrong)]
  for entry in [
    "7",
    "null",
    "<</Measure 7>>",
    "<</Measure<</Subtype 7>>>>",
    "<</Measure<<" & Degrees & ">>>>",
    "<</Measure<</Subtype/RL" & Degrees & ">>>>",
  ]:
    doAssert mapFile("/VP[" & entry & good & "]").read(faulty).len == 1, entry
  doAssert mapFile("/VP 7").read(faulty).len == 0
  # The note names the viewport when that is an object.
  doAssert mapFile("/VP[4 0 R]", geo(Wgs84)).read([note(nkMapPointsFew, 4)]).len == 0
  let damaged = [note(nkObjectUnreadable, 4), note(nkViewportWrong, 4)]
  doAssert mapFile("/VP[4 0 R" & good & "]", ")").read(damaged).len == 1

block chainToNothing:
  # Object 4 leads to a missing one. However often it is named, it is one fault.
  let pdf = mapFile("/VP[4 0 R 4 0 R]", "99 0 R")
  doAssert pdf.read([note(nkViewportWrong, 4)]).len == 0

block largeListNamedOften:
  # 200 viewports name one list of 20,000 numbers, which takes about 1 MB each time.
  let viewport = "<<" & Box & "/Measure 4 0 R>>"
  let pdf = mapFile(
    "/VP[" & repeat(viewport, 200) & "]",
    "<</Subtype/GEO/GPTS 5 0 R/LPTS 5 0 R" & Wgs84 & ">>",
    "[" & repeat("1 ", 20_000) & "]",
  )
  try:
    discard pdf.read
    doAssert false, "expected a limit"
  except PdfLimitError as e:
    doAssert e.limit == "maxMapBytes"

block limitOfMapBytes:
  let pdf =
    mapFile("/VP[" & geo("/GPTS 4 0 R" & Corners & Wgs84) & "]", "[1 2 3 4 5 6 7 8]")
  let size = toPdf(newSeqWith(8, toPdf(1))).memoryBytes
  doAssert pdf.read(limits = PdfLimits(maxMapBytes: size)).len == 1
  doAssertRaises PdfLimitError:
    discard pdf.read(limits = PdfLimits(maxMapBytes: size - 1))

block damagedObjectNamedOften:
  # It is looked up once, so it counts once towards the limit.
  let pdf =
    mapFile("/VP[" & geo("/GPTS[" & repeat("4 0 R ", 100) & "]" & Wgs84) & "]", ")")
  let notes = [note(nkObjectUnreadable, 4), note(nkMapPointsFew)]
  doAssert pdf.read(notes, PdfLimits(maxMapBytes: toPdf().memoryBytes)).len == 0

block samePoint:
  let page = Point(x: 100, y: 200)
  var asGeometry: geometry.Point = page
  var asMap: mapposition.Point = asGeometry
  doAssert asMap == page
  doAssert asMap.x == 100 and asMap.y == 200

block fuzzSeedsPass:
  for seed in mapSeeds():
    checkMaps(seed)
    var changed = seed
    for i, original in seed:
      for c in ['0', '3', ' ', '[', '/', '\xFF']:
        changed[i] = c
        checkMaps(changed)
      changed[i] = original
