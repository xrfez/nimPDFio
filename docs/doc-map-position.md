# Where a map on a page lies in the world

`mapPositions` in `nimPDFio/doc/mapread` returns the maps of one page. Each has points of
the page, the same points in the world, and the name of a coordinate system. The types
are in `nimPDFio/mapposition`. A page point is `Point` from `nimPDFio/geometry`, which
`mapposition` exports, so a program can import both.

The example writes a one-page file with the library's writer, reads it, and prints each
control point with the latitude and longitude the file gives for it.

```nim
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

var r = openPdf(smallMap())
let sheets = r.readPages
for map in r.mapPositions(r.page(sheets, 0)):
  echo "EPSG ", map.epsg, ", projected: ", map.projected
  for i, point in map.pagePoints:
    let here: Point = point
    let world = map.worldPoints[i]
    echo here.x, " ", here.y, " is latitude ", world.a, ", longitude ", world.b
```

The library reads what the file says and converts nothing. Working out the coordinates of
any other point takes a library for coordinate systems.

## What is read

The geospatial form of ISO 32000-2 is read: the entries of the page's `/VP` whose
`/Measure` has the `/Subtype /GEO`. Other viewports, such as a plain drawing scale, are
passed over.

| Field | From | Meaning |
|---|---|---|
| `frame` | `/BBox`, `/Bounds` | The map's outline on the page. Without `/Bounds`, or when it cannot be read, the corners of the viewport's box. |
| `pagePoints` | `/LPTS` | Control points on the page. Without `/LPTS`, or when it is null, the corners of `/Bounds`, or else of the box. A list that is there but cannot be read is not replaced: the map is left out. |
| `worldPoints` | `/GPTS` | The same points in the world, in the same order: latitude, then longitude, in degrees. |
| `epsg`, `wkt`, `projected` | `/GCS` | The map's coordinate system. `projected` is false when the system is geographic, or when nothing says it is projected. `epsg` is 0 and `wkt` is empty when the file gives none. |
| `display` | `/DCS` | The system in which the file asks for positions to be shown, when it has one. |

The corners of a box without `/Bounds` are lower left, upper left, upper right and lower
right. The box is the same whichever two opposite corners the file names. A closed
`/Bounds` may repeat its first corner at the end. That repeat is kept on the frame and is
not a control point when it is the only extra pair.

**World points are degrees even when `projected` is true.** They belong to the geographic
system on which the projected one is based. Project them first to get coordinates in the
system that `epsg` and `wkt` name.

**Page points and the frame are in the page's own units**, the same as its boxes and its
drawing, before the page is turned by its `rotation`. UserUnit is not applied, so a page
point compares directly with a box. Multiply a coordinate by the page's `userUnit` to get
points (1/72 inch). A page point is a pair of `float32`. Up to 2,048 units from the
origin, that is at most 0.00006 units off along each axis. At the default user unit of 1
that is 0.00006 points, or 0.5 mm on the ground at 1:24,000. A larger user unit scales
that ground error by the same amount. Up to 4,096 units, the error doubles.

**A page can have several maps.** They are in the file's order. An inset often lies on the
main map, and the last map that contains a point is the one that counts there.

Whether the degrees are in range, and whether the control points lie on one line, is not
checked.

## Limits

Objects looked up for the maps of one page may take up to `maxMapBytes`, 64 MiB by
default. One that several maps name counts each time. Beyond that, `mapPositions` raises
`PdfLimitError`.

## Faults that are worked around

These are added to the reader's `notes`, each once. A note has the number of the viewport,
or of the page when the viewport is written inside it.

| Note | What is done |
|---|---|
| `nkViewportWrong` | `/VP`, an entry of it, or its `/Measure` is left out. So is a measure with `/GPTS` that is not marked as `/GEO`. |
| `nkMapBox` | The map is left out, as nothing says where on the page it is. |
| `nkMapBounds` | The viewport's box is the frame. An outline that cannot be read, or that has an unusable corner, is not used at all. |
| `nkMapPairs` | The control points with a usable partner are used. The lists differ in length, or hold something that is no finite number. A closed `/Bounds` that repeats its first corner is not a missing pair when that repeat is the only extra one; the frame keeps it. |
| `nkMapPointsFew` | The map is left out. A list that is there but cannot be read is not treated as missing, so the corners of the box or of `/Bounds` are not assumed. |
| `nkMapSystem` | What could be read of `/GCS` or `/DCS` is there. When `/Type` and the first word of the well-known text name different kinds, the text is believed and this note is added. When neither says the system is projected, `projected` is false. |
| `nkMapTerraGo` | The page has a position in the older `/LGIDict` form, which is not read. |
