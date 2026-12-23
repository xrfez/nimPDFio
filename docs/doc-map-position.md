# Where a map on a page lies in the world

`mapPositions` in `nimPDFio/doc/mapread` returns the maps of one page. Each has points of
the page, the same points in the world, and what the file says of a coordinate system. The types
are in `nimPDFio/mapposition`. A page point is `Point` from `nimPDFio/geometry`, which
`mapposition` exports, so a program can import both.

The example writes a one-page file with the library's writer, reads it, and finds where a
point of the page lies in the world. Its made-up map is in a geographic system, so it needs
no library for coordinate systems. "Placing a point" below has the steps for every map.

```nim
import std/math
import nimPDFio/[filewriter, geometry, mapposition, objects, reader]
import nimPDFio/doc/[mapread, pages]

func nums(values: varargs[float64]): PdfObject =
  var items: seq[PdfObject] = @[]
  for value in values:
    items.add toPdf(value)
  toPdf(items)

proc smallMap(): string =
  var measure: PdfDict
  measure["Subtype"] = toPdf(PdfName("GEO"))
  measure["GPTS"] = nums(40.0, -105.0, 41.0, -105.0, 41.0, -104.0, 40.0, -104.0)
  measure["LPTS"] = nums(0.0, 0.0, 0.0, 1.0, 1.0, 1.0, 1.0, 0.0)
  var gcs: PdfDict
  gcs["Type"] = toPdf(PdfName("GEOGCS"))
  gcs["EPSG"] = toPdf(4326)
  measure["GCS"] = toPdf(gcs)
  var viewport: PdfDict
  viewport["BBox"] = nums(100.0, 200.0, 300.0, 600.0)
  viewport["Measure"] = toPdf(measure)
  var page: PdfDict
  page["Type"] = toPdf(PdfName("Page"))
  page["MediaBox"] = nums(0.0, 0.0, 400.0, 800.0)
  page["VP"] = toPdf(@[toPdf(viewport)])
  var w = initPdfWriter()
  let pageRef = w.add(toPdf(page))
  var pages: PdfDict
  pages["Type"] = toPdf(PdfName("Pages"))
  pages["Kids"] = toPdf(@[toPdf(pageRef)])
  pages["Count"] = toPdf(1)
  let pagesRef = w.add(toPdf(pages))
  var catalog: PdfDict
  catalog["Type"] = toPdf(PdfName("Catalog"))
  catalog["Pages"] = toPdf(pagesRef)
  w.finish(w.add(toPdf(catalog)))
  w.take()

type
  Line = array[3, float64] ## The value at x, y is `[0] + [1] * x + [2] * y`.

func at(line: Line, p: Point): float64 =
  line[0] + line[1] * float64(p.x) + line[2] * float64(p.y)

func fit(points: seq[Point], values: seq[float64]): Line =
  ## Least squares, about the middle of the points so that no large numbers cancel.
  let count = float64(points.len)
  var x, y, v = 0.0
  for i, p in points:
    x += float64(p.x) / count
    y += float64(p.y) / count
    v += values[i] / count
  var xx, xy, yy, xv, yv = 0.0
  for i, p in points:
    let (dx, dy, dv) = (float64(p.x) - x, float64(p.y) - y, values[i] - v)
    xx += dx * dx
    xy += dx * dy
    yy += dy * dy
    xv += dx * dv
    yv += dy * dv
  let area = xx * yy - xy * xy
  doAssert area > 1e-9 * xx * yy, "the control points lie on one line"
  let alongX = (xv * yy - yv * xy) / area
  let alongY = (yv * xx - xv * xy) / area
  [v - alongX * x - alongY * y, alongX, alongY]

var r = openPdf(smallMap())
let sheets = r.readPages
for map in r.mapPositions(r.page(sheets, 0)):
  var norths, easts: seq[float64]
  for world in map.worldPoints: # Steps 1 and 2 would transform these.
    norths.add world.a
    easts.add world.b
  let north = fit(map.pagePoints, norths) # Step 3.
  let east = fit(map.pagePoints, easts)
  var worst = 0.0 # Step 4.
  for i, p in map.pagePoints:
    worst = max(worst, hypot(north.at(p) - norths[i], east.at(p) - easts[i]))
  doAssert worst < 1e-6, "the fit misses a control point"
  let here = Point(x: 150, y: 300) # Step 5.
  echo "EPSG ", map.epsg, ": latitude ", north.at(here), ", longitude ", east.at(here)
```

## Placing a point

The library reads what the file says and converts nothing. `form` tells what the world
points are. The steps from an `mfIso` map to the coordinates of any point of the page:

1. Hand `wkt`, or `epsg` when there is no `wkt`, to a library for coordinate systems, and
   ask it for the geographic system on which that system is based. The world points are
   degrees in that system's datum, which need not be WGS 84. When the file gives neither,
   nothing says which datum it is.
2. Transform the world points from the geographic system into the map's own. For a map in a
   geographic system this changes nothing, so it needs no case of its own: do not branch on
   `kind`, which only repeats what the file says and can be wrong. `a` is the latitude;
   many libraries want the longitude first.
3. Fit an affine transform from the page points to those coordinates by least squares. It
   takes three points at least that do not lie on one line.
4. Put the control points themselves through the fit. When one lands far from its
   coordinates, do not place the map: the points or the system are not what the file says.
5. Put any point of the page through the fit. Its coordinates are in the map's own system.

For an `mfTerraGo` map, `a` is x (east) and `b` is y (north) already in the map's own
system, so steps 1 and 2 fall away. That system is described by the `Projection.` entries
of `params`, with no EPSG code and no well-known text; a program has to turn those names
into a system itself. `kind` is `mkGeographic` when `/ProjectionType` is GEODETIC, and
then `a` is the longitude and `b` the latitude in degrees.

## What is read

Two forms are read. A file can state one map in both, and then both are returned, first
the ones of ISO 32000-2.

The geospatial form of ISO 32000-2 is read: the entries of the page's `/VP` whose
`/Measure` has the `/Subtype /GEO`. Other viewports, such as a plain drawing scale, are
passed over.

| Field | From | Meaning |
|---|---|---|
| `frame` | `/BBox`, `/Bounds` | The map's outline on the page. Without a usable `/Bounds`, the corners of the viewport's box. |
| `pagePoints` | `/LPTS` | Control points on the page. |
| `worldPoints` | `/GPTS` | The same points in the world, in the same order: latitude, then longitude, in degrees. |
| `epsg`, `wkt`, `kind` | `/GCS` | The map's coordinate system. `epsg` is 0 and `wkt` is empty when the file gives none. `kind` is what `/Type` says: `mkGeographic`, `mkProjected`, or `mkUnstated` when it says neither. It is not checked against the other two. |
| `display` | `/DCS` | The system in which the file asks for positions to be shown, when it has one. |

**No position is made up.** A viewport's map needs a usable `/BBox`, `/GPTS` and `/LPTS`. When one of
them is missing or cannot be read, whatever the reason, the map is left out with a note, and
no corners stand in for its control points. The other entries may be missing. One that is
there, even as null, and cannot be used is passed over with a note.

The corners of a box without `/Bounds` are lower left, upper left, upper right and lower
right. The box is the same whichever two opposite corners the file names.

**In the ISO form, world points are degrees even when the system is projected.** They belong to the geographic
system on which the projected one is based.

**Page points and the frame are in the page's own units**, the same as its boxes and its
drawing, before the page is turned by its `rotation`. UserUnit is not applied, so a page
point compares directly with a box. Multiply a coordinate by the page's `userUnit` to get
points (1/72 inch). A page point is a pair of `float32`. Up to 2,048 units from the
origin, that is up to about 0.00006 units off along each axis. At the default user unit of 1
that is 0.00006 points, or 0.5 mm on the ground at 1:24,000. A larger user unit scales
that ground error by the same amount. Up to 4,096 units, the error doubles.

**A page can have several maps.** They are in the file's order. An inset often lies on the
main map, and the last map that contains a point is the one that counts there.

### TerraGo's `/LGIDict`

The page's `/LGIDict` is one dictionary or an array of them, each a map. Numbers may be
written as strings or as numbers.

| Field | From | Meaning |
|---|---|---|
| `frame` | `/Neatline` | The map's outline on the page. Without the key, the corners of the page's crop box. |
| `pagePoints` | `/CTM` or `/Registration` | With a CTM, the corners of the frame. |
| `worldPoints` | `/CTM` or `/Registration` | The same points in the units of `/Projection`. |
| `kind` | `/Projection` | By `/ProjectionType`: `mkGeographic` for GEODETIC, `mkProjected` for any other, `mkUnstated` without one. |
| `params` | `/Projection`, `/Display` | Names and values as written, nested names joined by a dot, such as `Projection.Zone`. |

`/CTM` is a PDF matrix from page points to world units, and it decides. A CTM that is
there and unusable leaves the map out, also when there is a `/Registration`. Only when the
key `/CTM` is absent are the entries of `/Registration` (page x, page y, world x, world y)
the control points, three at least. With a CTM they are only compared with it, and one that
lies more than a page unit away is noted. A `/Neatline` that is there and unusable leaves
the map out: the crop box does not stand in for it. Parameters are followed four levels
deep. `/Type`, `/Version` and `/Description` are not read.

That the crop box is the outline of a map without a `/Neatline` follows what TerraGo's own
programs do, as far as is remembered; it is not checked against a specification.

Whether the degrees are in range, and whether the control points lie on one line, is not
checked.

## Limits

Objects looked up for the maps of one page, and the names built for `params`, may take up
to `maxMapBytes`, 64 MiB by default. One that several maps name counts each time. Beyond that, `mapPositions` raises
`PdfLimitError`.

## Faults that are worked around

These are added to the reader's `notes`, each once. A note has the number of the viewport,
or of the page when the viewport is written inside it.

| Note | What is done |
|---|---|
| `nkViewportWrong` | `/VP`, an entry of it, or its `/Measure` is left out. So is a measure with `/GPTS` that is not marked as `/GEO`, or one whose `/Subtype` is no name. |
| `nkMapBox` | The map is left out, as nothing says where on the page it is. |
| `nkMapBounds` | The viewport's box is the frame. An outline that cannot be read, has fewer than three corners, or has an unusable one is not used at all. |
| `nkMapPairs` | The usable control points are used. `/GPTS` and `/LPTS` differ in length or hold something that is no finite number, or a part of `/Registration` cannot be used. |
| `nkMapPointsFew` | The map is left out, as there are fewer than three usable control points: in `/GPTS` and `/LPTS`, or, without a `/CTM`, in `/Registration`. |
| `nkMapSystem` | What could be read of the system is there. In the ISO form, `/GCS` is missing, or `/GCS` or `/DCS` is no dictionary, has no known `/Type`, has neither a usable `/EPSG` nor a usable `/WKT`, or has one of them that cannot be used. In the TerraGo form, `/Projection` or `/Display` is no dictionary, or `/ProjectionType` is no name or string. |
| `nkMapTerraGo` | `/LGIDict`, or an entry of it, is no dictionary and is left out. |
| `nkMapMatrix` | The map is left out, as `/CTM` is not six numbers of a matrix with an inverse, or places a corner beyond any number. |
| `nkMapNeatline` | The map is left out, as `/Neatline`, or without it the crop box, is not three usable corners or more. |
| `nkMapRegistration` | `/CTM` is used. A point of `/Registration` lies elsewhere. |
| `nkMapParams` | What is nested too deeply in `/Projection` or `/Display`, or is a stream, is not in `params`. |
