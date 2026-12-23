## Before the modules existed, importing them failed. Each guard was removed alone, and the
## case named for it failed.

import std/[assertions, math, options, sequtils, strutils]
import nimPDFio/[limits, mapposition, objects, reader]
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
  # The box counts in units of two points each.
  let maps = mapFile(
    "/UserUnit 2/VP[" & geo(Degrees & Corners & Wgs84, "/BBox[50 100 150 300]") & "]"
  ).read
  doAssert maps[0].frame.pt == BoxPoints and maps[0].pagePoints.pt == BoxPoints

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

block tooFewPairs:
  for lists in [
    "",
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
  # A usable /Type counts.
  doAssert not system("/GCS<</Type/GEOGCS/WKT(PROJCS[1])>>").projected
  for gcs in ["", "/GCS 7", "/GCS 9 0 R", "/GCS<</Type/GEOGCS>>"]:
    let map = system(gcs, faulty)
    doAssert map.epsg == 0 and map.wkt == "" and not map.projected, gcs
  doAssert system("/GCS<</EPSG 4326>>", faulty).epsg == 4326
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

block fuzzSeedsPass:
  for seed in mapSeeds():
    checkMaps(seed)
    var changed = seed
    for i, original in seed:
      for c in ['0', '3', ' ', '[', '/', '\xFF']:
        changed[i] = c
        checkMaps(changed)
      changed[i] = original
