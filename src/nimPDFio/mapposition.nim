## Where a map on a page lies in the world.

import std/options
from ./geometry import Point

export Point

type
  MapForm* = enum ## How the file states the position.
    mfIso ## The geospatial measure of ISO 32000-2.
    mfTerraGo ## The older `/LGIDict`. It is noted and not returned.

  WorldPoint* = object
    ## A place in the world, with the numbers the file gives. In the ISO form, `a` is the
    ## latitude and `b` the longitude in degrees, even when the map's system is a projected
    ## one. Zero is a real coordinate, not an unknown one.
    a*, b*: float64

  MapSystemKind* = enum
    ## What the file's `/Type` says of a coordinate system. It is not checked against
    ## the EPSG code or the well-known text, which can say otherwise.
    mkUnstated ## No `/Type`, or none that is known.
    mkGeographic ## `/GEOGCS`
    mkProjected ## `/PROJCS`

  MapSystem* = object ## A coordinate system as the file names it.
    kind*: MapSystemKind
    epsg*: int ## 0 when the file gives none, or none that can be used.
    wkt*: string ## Well-known text, as stored. Empty when the file gives none.

  MapPosition* = object ## The position of one map.
    form*: MapForm ## Which of the two forms the position was read from.
    frame*: seq[Point]
      ## The map's outline on the page, in the page's own units, from the origin of its
      ## coordinates and before its rotation. UserUnit is not applied. It need not be a
      ## rectangle. Up to 2,048 units from the origin, a `float32` is up to about
      ## 0.00006 units off. At the default user unit of 1 that is 0.5 mm on the ground at
      ## 1:24,000. A larger user unit scales that ground error by the same amount. Zero
      ## is a real place, not an unknown one.
    pagePoints*: seq[Point]
      ## Control points on the page, in the page's own units, from the origin of its
      ## coordinates and before its rotation. UserUnit is not applied. Up to 2,048 units
      ## from the origin, a `float32` is up to about 0.00006 units off. At the default user
      ## unit of 1 that is 0.5 mm on the ground at 1:24,000. A larger user unit scales
      ## that ground error by the same amount. Zero is a real place, not an unknown one.
    worldPoints*: seq[WorldPoint] ## The same points in the world, in the same order.
    kind*: MapSystemKind
      ## The kind of the map's own system. Whatever it is, the world points of the ISO
      ## form are degrees in the geographic system that system is based on.
    epsg*: int ## 0 when the file gives none, or none that can be used.
    wkt*: string ## Well-known text, as stored. Empty when the file gives none.
    display*: Option[MapSystem]
      ## ISO form only: the system in which the file asks for positions to be shown.
    params*: seq[(string, string)] ## TerraGo form only: names and values as written.
