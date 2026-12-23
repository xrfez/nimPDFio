## Each guard is named with the case that fails when that guard is removed.
## readBox positive extent: unusableBox. fitsPage: notFinite, hugeNumbersInTheFile.
## Fewer than three control points: tooFewPairs. Measure must be /GEO: unusableViewports.
## A control point needs a usable partner: unusablePairKeepsTheOthersTogether.
## An outline with an unusable corner is not used: unusableBounds.
## maxMapBytes: limitOfMapBytes. Damage is not null: damagedList.
## A missing object is not null: brokenList. A chain is judged by the object it reaches: brokenList.
## A failed list is not read as null: brokenList. A failed /LPTS is not replaced: brokenList.
## A failed /Bounds is not replaced when /LPTS is absent: brokenList.
## An absent /Bounds is not a fault: nullListFallsBack.
## A closed outline's repeated corner is not a missing pair: closedOutline.
## That repeat must be the first corner: extraOutlineCorner.
## It is dropped only when it is the one extra pair: closedOutline.
## /Type and the well-known text disagreeing is noted, and the text is believed: systems.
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
  for entries in ["", "/VP null", "/VP[]", "/VP 9 0 R"]:
    doAssert mapFile(entries).read.len == 0, entries

block geographicMap:
  let map = oneMap(Degrees & Corners & Wgs84)
  doAssert map.form == mfIso
  doAssert map.frame.pt == BoxPoints
  doAssert map.pagePoints.pt == BoxPoints
  # Latitude first, as in the file.
  doAssert map.worldPoints.deg == DegreePoints
  doAssert map.epsg == 4326 and map.wkt == "" and not map.projected
  doAssert map.display.isNone and map.params.len == 0

block projectedMap:
  # The world points stay degrees. Nothing is converted.
  const wkt = "PROJCS[\"made up\",GEOGCS[\"x\"]]"
  let map = oneMap(
    Degrees & Corners & "/GCS<</Type/PROJCS/EPSG 32613/WKT(" & wkt & ")>>" &
      "/DCS<</Type/GEOGCS/EPSG 4269>>"
  )
  doAssert map.projected and map.epsg == 32613 and map.wkt == wkt
  doAssert map.worldPoints.deg == DegreePoints
  doAssert map.display == some(MapSystem(epsg: 4269))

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
  doAssert maps[0].projected and maps[0].epsg == 26713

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

block swappedCorners:
  for box in ["[300 600 100 200]", "[100 600 300 200]", "[300 200 100 600]"]:
    let map = oneMap(Degrees & Corners & Wgs84, box = "/BBox" & box)
    doAssert map.frame.pt == BoxPoints and map.pagePoints.pt == BoxPoints, box

block withoutLocalPoints:
  for absent in ["", "/LPTS null"]:
    doAssert oneMap(Degrees & absent & Wgs84).pagePoints.pt == BoxPoints
    let map = oneMap(Degrees & absent & "/Bounds[0 .5 .5 1 1 .5 .5 0]" & Wgs84)
    doAssert map.pagePoints.pt ==
      @[(100.0, 400.0), (200.0, 600.0), (300.0, 400.0), (200.0, 200.0)]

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
    "/GPTS[40 -105 41 -105 41 -104]",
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

block nullListFallsBack:
  # A list the file leaves out or gives as null still uses the corners that stand in.
  doAssert oneMap(Degrees & "/LPTS 0 0 R" & Wgs84).pagePoints.pt == BoxPoints
  doAssert oneMap(Degrees & "/Bounds null" & Wgs84).frame.pt == BoxPoints
  let viaRef = mapFile("/VP[" & geo(Degrees & "/LPTS 4 0 R" & Wgs84) & "]", "null")
  doAssert viaRef.read[0].pagePoints.pt == BoxPoints
  let chain =
    mapFile("/VP[" & geo(Degrees & "/LPTS 4 0 R" & Wgs84) & "]", "5 0 R", "null")
  doAssert chain.read[0].pagePoints.pt == BoxPoints

block brokenList:
  # Object 99 does not exist. Corners are not invented for a reference that fails.
  let left = [note(nkMapPointsFew)]
  for lists in [
    Degrees & "/LPTS 99 0 R",
    Degrees & "/LPTS 99 0 R/Bounds[0 0 0 1 1 1 1 0]",
    Degrees & "/Bounds 99 0 R",
    "/GPTS 99 0 R" & Corners,
  ]:
    let pdf = mapFile("/VP[" & geo(lists & Wgs84) & "]")
    doAssert pdf.read(left).len == 0, lists
  let scaled = mapFile(
    "/UserUnit 2/VP[" & geo(Degrees & "/LPTS 99 0 R" & Wgs84, "/BBox[50 100 150 300]") &
      "]"
  )
  doAssert scaled.read(left).len == 0
  # A reference that leads to a missing object is broken, even when the first one exists.
  let chain = mapFile("/VP[" & geo(Degrees & "/LPTS 4 0 R" & Wgs84) & "]", "5 0 R")
  doAssert chain.read(left).len == 0
  # /LPTS is readable, so an unreadable /Bounds only loses the outline.
  let kept = oneMap(Degrees & Corners & "/Bounds 99 0 R" & Wgs84, [note(nkMapBounds)])
  doAssert kept.pagePoints.pt == BoxPoints and kept.frame.pt == BoxPoints

block damagedList:
  # A damaged object is not the same as a list the file left out.
  let gone = [note(nkObjectUnreadable, 4), note(nkMapPointsFew)]
  for lists in [
    Degrees & "/LPTS 4 0 R", Degrees & "/Bounds 4 0 R", "/GPTS 4 0 R" & Corners
  ]:
    let pdf = mapFile("/VP[" & geo(lists & Wgs84) & "]", ")")
    doAssert pdf.read(gone).len == 0, lists
  let empty = mapFile("/VP[" & geo(Degrees & "/LPTS 4 0 R" & Wgs84) & "]", "")
  doAssert empty.read([note(nkEmptyObject, 4), note(nkMapPointsFew)]).len == 0
  let kept =
    mapFile("/VP[" & geo(Degrees & Corners & "/Bounds 4 0 R" & Wgs84) & "]", ")")
  let maps = kept.read([note(nkObjectUnreadable, 4), note(nkMapBounds)])
  doAssert maps[0].pagePoints.pt == BoxPoints and maps[0].frame.pt == BoxPoints

block closedOutline:
  # The repeated closing corner is not a missing pair. The frame keeps it.
  let map = oneMap(Degrees & "/Bounds[0 0 0 1 1 1 1 0 0 0]" & Wgs84)
  doAssert map.pagePoints.pt == BoxPoints and map.worldPoints.deg == DegreePoints
  doAssert map.frame.pt == BoxPoints & @[(100.0, 200.0)]
  # A repeated corner with its own world point is a control point, not only a closer.
  let paired = oneMap(
    "/GPTS[40 -105 41 -105 41 -104 40 -104 40 -105]" & "/Bounds[0 0 0 1 1 1 1 0 0 0]" &
      Wgs84
  )
  doAssert paired.pagePoints.len == 5 and paired.frame.len == 5

block extraOutlineCorner:
  # An extra corner that is not the repeated first one is still a missing pair.
  let map =
    oneMap(Degrees & "/Bounds[0 0 0 1 1 1 1 0 .2 .2]" & Wgs84, [note(nkMapPairs)])
  doAssert map.pagePoints.pt == BoxPoints and map.frame.len == 5

block tooFewPairs:
  for lists in [
    "",
    "/GPTS null" & Corners,
    "/GPTS[40 -105 41 -105]" & Corners,
    "/GPTS[40 -105 41 -105 41 null]" & Corners,
    "/GPTS 7" & Corners,
    # Which places a damaged list meant is not guessed.
    Degrees & "/LPTS 7",
    Degrees & "/LPTS[]",
    Degrees & "/Bounds(a)",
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
    "/BBox[1 2 1 9]", "/BBox[1 2 9 2]",
  ]:
    let pdf = mapFile("/VP[" & geo(Degrees & Corners & Wgs84, box) & "]")
    doAssert pdf.read([note(nkMapBox)]).len == 0, box

block systems:
  proc system(gcs: string, notes: openArray[PdfNote] = []): MapPosition =
    oneMap(Degrees & Corners & gcs, notes)

  let faulty = [note(nkMapSystem)]
  # Without a usable /Type, the well-known text tells.
  for (word, projected) in {
    "PROJCS": true,
    "projcrs": true,
    " PROJECTEDCRS ": true,
    "GEOGCS": false,
    "GEOGCRS": false,
    "GEOGRAPHICCRS": false,
  }:
    for kind in ["", "/Type/CS"]:
      let map = system("/GCS<<" & kind & "/WKT(" & word & "[1])>>")
      doAssert map.projected == projected, word
      doAssert map.wkt == word & "[1]" and map.epsg == 0
  # When they disagree, the well-known text is believed: a caller hands that text on.
  let opposed = system("/GCS<</Type/GEOGCS/WKT(PROJCS[1])>>", faulty)
  doAssert opposed.projected and opposed.wkt == "PROJCS[1]"
  doAssert not system("/GCS<</Type/PROJCS/WKT(GEOGCS[1])>>", faulty).projected
  doAssert not system("/GCS<</Type/GEOGCS/WKT(GEOGCS[1])>>").projected
  let shown = system(Wgs84 & "/DCS<</Type/GEOGCS/WKT(PROJCS[1])>>", faulty)
  doAssert shown.display.get.projected and shown.display.get.wkt == "PROJCS[1]"
  for gcs in ["", "/GCS null", "/GCS 7", "/GCS 9 0 R", "/GCS<</Type/GEOGCS>>"]:
    let map = system(gcs, faulty)
    doAssert map.epsg == 0 and map.wkt == "" and not map.projected, gcs
  doAssert system("/GCS<</EPSG 4326>>", faulty).epsg == 4326
  doAssert not system("/GCS<</EPSG 4326>>", faulty).projected
  let torn = mapFile("/VP[" & geo(Degrees & Corners & "/GCS 4 0 R") & "]", ")")
  let tornMap = torn.read([note(nkObjectUnreadable, 4), note(nkMapSystem)])
  doAssert tornMap[0].epsg == 0 and tornMap[0].wkt == "" and not tornMap[0].projected
  for epsg in ["0", "-1", "2147483648", "1.5", "/A"]:
    let map = system("/GCS<</Type/PROJCS/WKT(PROJCS[1])/EPSG " & epsg & ">>", faulty)
    doAssert map.epsg == 0 and map.wkt == "PROJCS[1]" and map.projected, epsg
  for wkt in ["7", "()"]:
    let map = system("/GCS<</Type/PROJCS/EPSG 26713/WKT " & wkt & ">>", faulty)
    doAssert map.epsg == 26713 and map.wkt == "", wkt
  doAssert system(Wgs84 & "/DCS 7", faulty).display.isNone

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

block olderForm:
  let there = [note(nkMapTerraGo)]
  doAssert mapFile("/LGIDict[<<>>]").read(there).len == 0
  let both = mapFile("/LGIDict<<>>/VP[" & geo(Degrees & Corners & Wgs84) & "]")
  doAssert both.read(there).len == 1
  doAssert mapFile("/LGIDict null").read.len == 0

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
