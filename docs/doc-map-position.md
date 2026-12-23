# Where a map on a page lies in the world

`mapPositions` in `nimPDFio/doc/mapread` returns the maps of one page. Each has points of
the page, the same points in the world, and the name of a coordinate system. The types
are in `nimPDFio/mapposition`.

```nim
import nimPDFio/[mapposition, reader]
import nimPDFio/doc/[mapread, pages]

var r = openPdf(readFile("map.pdf"))
let sheets = r.readPages
for map in r.mapPositions(r.page(sheets, 0)):
  echo "EPSG ", map.epsg, ", projected: ", map.projected
  for i, point in map.pagePoints:
    let world = map.worldPoints[i]
    echo point.x, " ", point.y, " is latitude ", world.a, ", longitude ", world.b
```

The library reads what the file says and converts nothing. Working out the coordinates of
any other point takes a library for coordinate systems.

## What is read

The geospatial form of ISO 32000-2 is read: the entries of the page's `/VP` whose
`/Measure` has the `/Subtype /GEO`. Other viewports, such as a plain drawing scale, are
passed over.

| Field | From | Meaning |
|---|---|---|
| `frame` | `/BBox`, `/Bounds` | The map's outline on the page. Without `/Bounds`, the corners of the viewport's box. |
| `pagePoints` | `/LPTS` | Control points on the page. Without `/LPTS`, the corners of `/Bounds`, or else of the box. |
| `worldPoints` | `/GPTS` | The same points in the world, in the same order: latitude, then longitude, in degrees. |
| `epsg`, `wkt`, `projected` | `/GCS` | The map's coordinate system: its EPSG number, its well-known text, or both. |
| `display` | `/DCS` | The system in which the file asks for positions to be shown, when it has one. |

The corners of a box without `/Bounds` are lower left, upper left, upper right and lower
right. The box is the same whichever two opposite corners the file names.

**World points are degrees even when `projected` is true.** They belong to the geographic
system on which the projected one is based. Project them first to get coordinates in the
system that `epsg` and `wkt` name.

**Page points are in points**, 1/72 inch, before the page is turned by its `rotation`.
The boxes of a page are in its own units, so multiply those by `userUnit` to compare. A
page point is a pair of `float32`. Up to 2,048 points from the origin, that is at most
0.00006 points off along each axis, or 0.5 mm on the ground at 1:24,000. Up to 4,096
points it is 1 mm.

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
| `nkMapBounds` | The viewport's box is the frame. An outline with an unusable corner is not used at all. |
| `nkMapPairs` | The control points with a usable partner are used. The lists differ in length, or hold something that is no finite number. |
| `nkMapPointsFew` | The map is left out. When `/LPTS` or `/Bounds` is there and damaged, no other points are assumed. |
| `nkMapSystem` | What could be read of `/GCS` or `/DCS` is there. When neither its `/Type` nor its text says that it is projected, `projected` is false. |
| `nkMapTerraGo` | The page has a position in the older `/LGIDict` form, which is not read. |
