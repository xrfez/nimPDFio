## Map positions in the `/LGIDict` form.
##
## Each guard of `mapterrago` was removed alone, and the named case failed.
## Only decimal characters, a string that is not empty, parsed whole, and a list of
## finite numbers, an exponent of any length: stringThatIsNoNumber. Six numbers of an invertible matrix, the key
## `/CTM` alone decides, world points finite: unusableMatrix. A neatline that is there
## is even, has three corners and fits the page: unusableNeatline. It is replaced by the
## crop box only when absent: unusableNeatline. A tie has four numbers that fit the
## page: registrationPartlyUsable. Three points without a CTM: registrationTooShort.
## The slack of one page unit: registrationDiffers. The depth of parameters and streams:
## boundedParams. Names count towards maxMapBytes: limitOfMapBytes. What is no system
## or no dictionary is noted: kinds, noDictionary.

import std/[assertions, math, options, sequtils, strutils]
import nimPDFio/[limits, mapposition, objects, reader]
import nimPDFio/doc/[mapread, pages]
import ./fuzz/fdocmap

const
  Ctm = "/CTM[(5.5)(0)(0)(4.5)(100000.5)(200000.25)]"
  Neatline = "/Neatline[(10)(20)(10)(800)(900)(800)(900)(20)]"
  Corners = @[(10.0, 20.0), (10.0, 800.0), (900.0, 800.0), (900.0, 20.0)]
  World = @[
    (100055.5, 200090.25),
    (100055.5, 203600.25),
    (104950.5, 203600.25),
    (104950.5, 200090.25),
  ] ## `Corners` through `Ctm`.
  Registration =
    "/Registration[[(0)(0)(100000.5)(200000.25)][(800)(600)(104400.5)(202700.25)]]"
  ThreeTies = "/Registration[[(1)(2)(300)(400)][(50)(2)(350)(400)][(1)(70)(300)(470)]]"

func note(what: PdfNoteKind, num = 3'i32): PdfNote =
  ## Object 3 is the page.
  PdfNote(what: what, num: num)

func pt(points: seq[Point]): seq[(float, float)] =
  points.mapIt((float(it.x), float(it.y)))

func coords(points: seq[WorldPoint]): seq[(float, float)] =
  points.mapIt((it.a, it.b))

proc read(
    pdf: string, notes: openArray[PdfNote] = [], limits = PdfLimits()
): seq[MapPosition] =
  ## The maps of a page that must give exactly these notes.
  var r = openPdf(pdf, limits)
  let pages = r.readPages
  result = r.mapPositions(r.page(pages, 0))
  doAssert r.notes == @notes, $r.notes

proc oneMap(entries: string, notes: openArray[PdfNote] = []): MapPosition =
  let maps = mapFile("/LGIDict<<" & entries & ">>").read(notes)
  doAssert maps.len == 1, entries
  result = maps[0]

proc noMap(entries: string, what: PdfNoteKind) =
  doAssert mapFile("/LGIDict<<" & entries & ">>").read([note(what)]).len == 0, entries

block matrixAndNeatline:
  let map = oneMap("/Type/LGIDict/Version(2.1)" & Ctm & Neatline)
  doAssert map.form == mfTerraGo
  doAssert map.frame.pt == Corners and map.pagePoints.pt == Corners
  doAssert map.worldPoints.coords == World
  doAssert map.kind == mkUnstated and map.epsg == 0 and map.wkt == ""
  doAssert map.params.len == 0

block turningMatrix:
  # The terms are those of a PDF matrix: b and c are not swapped.
  let map = oneMap("/CTM[0 2 -3 0 100 200]/Neatline[0 0 10 0 0 1]")
  doAssert map.worldPoints.coords == @[(100.0, 200.0), (100.0, 220.0), (97.0, 200.0)]

block everyShape:
  # One dictionary or an array of them, direct and by reference, numbers too.
  let body = "<<" & Ctm & Neatline & ">>"
  let list = "[(10)(20)(10)(800)(900)(800)(900) 5 0 R]"
  for pdf in [
    mapFile("/LGIDict" & body),
    mapFile("/LGIDict[" & body & "]"),
    mapFile("/LGIDict 4 0 R", body),
    mapFile("/LGIDict 4 0 R", "[5 0 R]", body),
    mapFile("/LGIDict[4 0 R]", body),
    mapFile("/LGIDict<<" & Ctm & "/Neatline 4 0 R>>", list, "(20)"),
    mapFile("/LGIDict<</CTM 4 0 R" & Neatline & ">>", Ctm[4 ..^ 1]),
  ]:
    let maps = pdf.read
    doAssert maps.len == 1
    doAssert maps[0].worldPoints.coords == World
  doAssert mapFile("/LGIDict[" & body & body & "]").read.len == 2
  doAssert mapFile("/LGIDict[]").read.len == 0
  doAssert mapFile("").read.len == 0

block noDictionary:
  doAssert mapFile("/LGIDict 99 0 R").read([note(nkMapTerraGo, 99)]).len == 0
  for entry in ["null", "7"]:
    doAssert mapFile("/LGIDict " & entry).read([note(nkMapTerraGo)]).len == 0, entry
  doAssert mapFile("/LGIDict[7<<" & Ctm & ">>]").read([note(nkMapTerraGo)]).len == 1
  doAssert mapFile("/LGIDict 4 0 R", "7").read([note(nkMapTerraGo, 4)]).len == 0
  # The note has the number of the dictionary.
  doAssert mapFile("/LGIDict 4 0 R", "<<>>").read([note(nkMapPointsFew, 4)]).len == 0

block stringThatIsNoNumber:
  for wrong in [
    "(a)", "()", "( 5)", "(5pt)", "(1_0)", "(1-2)", "(1.2.3)", "(5+)", "(nan)", "(inf)",
    "(1e999)", "(1e18446744073709551618)", "(1e999999999999999999999999999999)", "true",
    "null",
  ]:
    let ctm = "/CTM[(5.5)(0)(0)(4.5)" & wrong & "(2)]"
    noMap(ctm & Neatline, nkMapMatrix)
    noMap(Ctm & "/Neatline[0 0 0 9 9 " & wrong & "]", nkMapNeatline)
  let map = oneMap("/CTM[(+1e1)(0)(0)(10)(-.5)(5.)]/Neatline[0 0 0 1 1 1]")
  doAssert map.worldPoints.coords == @[(-0.5, 5.0), (-0.5, 15.0), (9.5, 15.0)]
  # In 64 bits the exponents are 1, 1, 2 and 2.
  let long = oneMap(
    "/CTM[(1e0000000000000000000001)(1e-18446744073709551617)(0)(10)" &
      "(0e18446744073709551618)(1e0000000000000000000002)]/Neatline[0 0 0 1 1 1]"
  )
  doAssert long.worldPoints.coords == @[(0.0, 100.0), (0.0, 110.0), (10.0, 110.0)]

block unusableMatrix:
  # A CTM that is there leaves no room for /Registration.
  for ctm in [
    "null", "7", "[1 0 0 1 0]", "[1 0 0 1 0 0 0]", "[1 2 2 4 0 0]", "[0 0 0 0 0 0]"
  ]:
    noMap("/CTM " & ctm & Neatline & ThreeTies, nkMapMatrix)
  # World points too large to be numbers.
  noMap(
    "/CTM[(1e308)(0)(0)(1e308)(0)(0)]/Neatline[0 0 0 9 9 9]" & ThreeTies, nkMapMatrix
  )

block unusableNeatline:
  # The crop box does not stand in for an outline that is there.
  for neatline in [
    "null",
    "7",
    "[]",
    "[0 0 1 1]",
    "[0 0 1 1 2]",
    "[0 0 1 1 2 2 3]",
    "[0 0 0 1 1 (" & "1" & repeat('0', 39) & ")]",
  ]:
    noMap(Ctm & "/Neatline " & neatline, nkMapNeatline)

block cropBoxWithoutNeatline:
  let map = mapFile("/CropBox[100 200 300 600]/LGIDict<<" & Ctm & ">>").read[0]
  let box = @[(100.0, 200.0), (100.0, 600.0), (300.0, 600.0), (300.0, 200.0)]
  doAssert map.frame.pt == box and map.pagePoints.pt == box
  doAssert map.worldPoints[0] == WorldPoint(a: 100550.5, b: 200900.25)

block registrationWithoutMatrix:
  let map = oneMap(ThreeTies & Neatline)
  doAssert map.frame.pt == Corners
  doAssert map.pagePoints.pt == @[(1.0, 2.0), (50.0, 2.0), (1.0, 70.0)]
  doAssert map.worldPoints.coords == @[(300.0, 400.0), (350.0, 400.0), (300.0, 470.0)]
  # The crop box is the frame here too.
  doAssert oneMap(ThreeTies).frame.len == 4

block registrationTooShort:
  for entries in [
    "", Registration, "/Registration 7", "/Registration null",
    "/Registration[[1 2 3 4][5 6 7 8][9 9 9 (a)]]",
  ]:
    noMap(entries, nkMapPointsFew)

block registrationPartlyUsable:
  let ties = ThreeTies[0 ..^ 2]
  for wrong in [
    "7", "[1 2 3]", "[1 2 3 4 5]", "[1 2 3 (a)]", "[(1" & repeat('0', 39) & ") 2 3 4]"
  ]:
    let map = oneMap(ties & wrong & "]", [note(nkMapPairs)])
    doAssert map.pagePoints.len == 3, wrong
    # With a CTM the same fault is noted, and the CTM stands.
    let both =
      oneMap(Ctm & Neatline & "/Registration[" & wrong & "]", [note(nkMapPairs)])
    doAssert both.worldPoints.coords == World, wrong
  let none = oneMap(Ctm & "/Registration 7", [note(nkMapPairs)])
  doAssert none.pagePoints.len == 4

block registrationAgrees:
  # The second point is (800, 600) through the CTM. Half a page unit off says nothing.
  doAssert oneMap(Ctm & Neatline & Registration).worldPoints.coords == World
  let near = Registration.replace("(800)", "(800.5)")
  doAssert oneMap(Ctm & Neatline & near).worldPoints.coords == World

block registrationDiffers:
  # The page place of the second point was multiplied by 0.3048.
  let feet = Registration.replace("(800)(600)", "(243.84)(182.88)")
  let differs = [note(nkMapRegistration)]
  doAssert oneMap(Ctm & Neatline & feet, differs).worldPoints.coords == World
  for off in ["(801.5)(600)", "(800)(598.5)"]:
    discard oneMap(Ctm & Registration.replace("(800)(600)", off), differs)

block projection:
  let entries =
    Ctm & "/Projection<</Type/Projection/ProjectionType(SPCS)/Datum(AAA)/Zone(0000)>>" &
    "/Display<</ProjectionType(GEODETIC)/Datum<</Code(BBB)/ToWGS84<</dx 1.5>>>>" &
    "/List[7 true null]>>"
  let map = oneMap(entries)
  doAssert map.kind == mkProjected and map.display.isNone
  doAssert map.params ==
    @[
      ("Projection.Type", "Projection"),
      ("Projection.ProjectionType", "SPCS"),
      ("Projection.Datum", "AAA"),
      ("Projection.Zone", "0000"),
      ("Display.ProjectionType", "GEODETIC"),
      ("Display.Datum.Code", "BBB"),
      ("Display.Datum.ToWGS84.dx", "1.5"),
      ("Display.List.0", "7"),
      ("Display.List.1", "true"),
      ("Display.List.2", "null"),
    ]

block kinds:
  for (system, kind) in {
    "": mkUnstated,
    "/Projection<<>>": mkUnstated,
    "/Display<</ProjectionType(GEODETIC)>>": mkUnstated,
    "/Projection<</ProjectionType(GEODETIC)>>": mkGeographic,
    "/Projection<</ProjectionType/GEODETIC>>": mkGeographic,
    "/Projection<</ProjectionType(UT)>>": mkProjected,
    "/Projection 4 0 R": mkUnstated,
  }:
    let maps = mapFile("/LGIDict<<" & Ctm & system & ">>", "<<>>").read
    doAssert maps[0].kind == kind, system
  for system in [
    "/Projection 7", "/Projection null", "/Display(x)",
    "/Projection<</ProjectionType 7>>", "/Projection<</ProjectionType()>>",
  ]:
    doAssert oneMap(Ctm & system, [note(nkMapSystem)]).kind == mkUnstated, system

block boundedParams:
  let deep =
    oneMap(Ctm & "/Display<</A<</B<</C<</D(x)/E<<>>>>>>>>>>", [note(nkMapParams)])
  doAssert deep.params == @[("Display.A.B.C.D", "x")]
  # A circle of references ends at the same depth.
  let circle = mapFile("/LGIDict<<" & Ctm & "/Display 4 0 R>>", "<</A 4 0 R>>")
  doAssert circle.read([note(nkMapParams)])[0].params.len == 0
  # The data of a stream is no value.
  let stream = mapFile(
    "/LGIDict<<" & Ctm & "/Display<</S 4 0 R>>>>", "<</Length 1>>stream\nx\nendstream"
  )
  doAssert stream.read([note(nkMapParams)])[0].params.len == 0

block limitOfMapBytes:
  # Long names that are built over and over count, even with nothing below them.
  let key = "/" & repeat('k', 1000)
  let pdf = mapFile(
    "/LGIDict<<" & Ctm & "/Display<<" & key & "[" & repeat("<<>>", 100) & "]>>>>"
  )
  doAssertRaises PdfLimitError:
    discard pdf.read(limits = PdfLimits(maxMapBytes: 50_000))
  doAssert pdf.read[0].params.len == 0

block bothForms:
  let viewport =
    "<</BBox[0 0 9 9]/Measure<</Subtype/GEO/GPTS[1 2 3 4 5 6]/LPTS[0 0 0 1 1 1]" &
    "/GCS<</Type/GEOGCS/EPSG 4326>>>>>>"
  let maps = mapFile("/LGIDict<<" & Ctm & Neatline & ">>/VP[" & viewport & "]").read
  doAssert maps.len == 2
  doAssert maps[0].form == mfIso and maps[1].form == mfTerraGo
  doAssert maps[1].worldPoints.coords == World
