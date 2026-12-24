## Reads the maps of a page whose entries and objects the fuzzer writes.
##
## Build with Clang, -d:release, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.
## Run with -max_len=4096 -timeout=5.

import std/[math, options, sequtils, strutils]
import nimPDFio/[limits, mapposition, objects, reader]
import nimPDFio/doc/[mapread, pages]
import ./fdocpages

const Separator = "\n\xFF\n" ## Between the bodies of objects in the fuzzer's input.

func mapFile*(objects: varargs[string]): string =
  ## A file with one page, whose first body holds the entries of that page. The others
  ## are objects 4, 5 and so on.
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[3 0 R]/Count 1>>",
      "<</Type/Page/MediaBox[0 0 1000 1000]" & objects[0] & ">>",
    ] & objects[1 ..^ 1]
  )

proc mapSeeds*(): seq[string] =
  ## Bodies of the objects of small files, as the fuzzer's input holds them.
  @[
    "/VP[<</BBox[0 0 100 100]/Measure<</Subtype/GEO/GPTS[1 2 3 4 5 6 7 8]" &
      "/LPTS[0 0 0 1 1 1 1 0]/GCS<</Type/GEOGCS/EPSG 4326>>>>>>]",
    [
      "/LGIDict[11 0 R 12 0 R]/UserUnit 2/VP[4 0 R 5 0 R 7 0 R 4 0 R]",
      "<</BBox[90 90 10 10]/Measure 6 0 R>>",
      "<</BBox[20 20 30 30]/Measure<</Subtype/GEO/GPTS 8 0 R/LPTS[0 0 0 1 1 1]" &
        "/DCS 9 0 R/GCS 9 0 R>>>>",
      "<</Subtype/GEO/Bounds[0 .5 .5 1 1 .5 .5 0]/GPTS 8 0 R/LPTS 10 0 R" &
        "/GCS<</WKT(GEOGCS[])>>>>",
      "<</Measure<</Subtype/RL>>>>",
      "[1.5 2 3 4 5 6 null 8 9]",
      "<</Type/PROJCS/EPSG 32613/WKT(PROJCS[\"x\"])>>",
      "[0 .5 .5 1 1 .5 .5 0]",
      "<</CTM[(2)(0)(0)(2)(100)(200)]/Neatline[(1)(1)(1)(9)(9)(9)]" &
        "/Registration[[(0)(0)(100)(200)][(5)(5)(1)(2)]]" &
        "/Projection<</ProjectionType(GEODETIC)/Datum<</A[1 2]>>>>/Display<<>>>>",
      "<</Registration[[0 0 1 2][9 0 3 4][0 9 5 (6)]]/Projection 11 0 R>>",
    ].join(Separator),
  ]

proc tryPage(file: string, limits: PdfLimits): Option[(PdfReader, PdfPage)] =
  result = none((PdfReader, PdfPage))
  try:
    var r = openPdf(file, limits)
    let pages = r.readPages
    if pages.pageCount > 0:
      let page = r.page(pages, 0)
      result = some((move(r), page))
  except PdfError:
    discard

proc tryMaps(r: var PdfReader, page: PdfPage): Option[seq[MapPosition]] {.raises: [].} =
  try:
    result = some(r.mapPositions(page))
  except PdfError:
    result = none(seq[MapPosition])

func isFinite(number: float64): bool =
  number.classify notin {fcNan, fcInf, fcNegInf}

proc checkMap(map: MapPosition) =
  if map.form == mfIso:
    doAssert map.params.len == 0
  else:
    doAssert map.epsg == 0 and map.wkt == "" and map.display.isNone
  doAssert map.frame.len >= 3 and map.pagePoints.len >= 3
  doAssert map.pagePoints.len == map.worldPoints.len
  for point in map.frame & map.pagePoints:
    doAssert point.x.isFinite and point.y.isFinite
  doAssert map.worldPoints.allIt(it.a.isFinite and it.b.isFinite)
  doAssert map.epsg >= 0

func canHoldMap(input: string): bool =
  ## Whether the input names every part without which there is no map. A name can hide
  ## its letters only behind `#`.
  '#' in input or "LGIDict" in input or ["BBox", "GPTS", "LPTS"].allIt(it in input)

proc checkFile(file: string, canHoldMap: bool) =
  ## A reader that keeps nothing must find the same maps, and no part is made up.
  var opened = tryPage(file, PdfLimits(maxMapBytes: 1_000_000))
  var forgetful = tryPage(file, PdfLimits(maxMapBytes: 1_000_000, maxCachedBytes: 0))
  doAssert opened.isSome == forgetful.isSome
  if opened.isSome:
    let maps = opened.get[0].tryMaps(opened.get[1])
    doAssert maps == forgetful.get[0].tryMaps(forgetful.get[1])
    doAssert opened.get[0].notes == forgetful.get[0].notes
    doAssert canHoldMap or maps.get(@[]).len == 0
    for map in maps.get(@[]):
      checkMap(map)

proc checkMaps*(input: string) {.raises: [].} =
  ## Only a PDF error may stop the reading of the maps.
  {.cast(raises: []).}:
    checkFile(mapFile(input.split(Separator)), input.canHoldMap)

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in mapSeeds():
      writeFile(corpus / ("map-" & $i), seed)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      let size = int(len)
      var input = newString(size)
      if size > 0:
        copyMem(addr input[0], data, size)
      checkMaps(input)
      result = 0
