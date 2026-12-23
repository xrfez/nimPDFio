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
    ## latitude and `b` the longitude in degrees, even when `MapPosition.projected` is
    ## true. Zero is a real coordinate, not an unknown one.
    a*, b*: float64

  MapSystem* = object ## A coordinate system as the file names it.
    projected*: bool
      ## False when the system is geographic, and when nothing says it is projected.
    epsg*: int ## 0 when the file gives none, or none that can be used.
    wkt*: string ## Well-known text, as stored. Empty when the file gives none.

  MapPosition* = object ## The position of one map.
    form*: MapForm
    frame*: seq[Point]
      ## The map's outline on the page, in the page's own units, from the origin of its
      ## coordinates and before its rotation. UserUnit is not applied. It need not be a
      ## rectangle. Up to 2,048 units from the origin, a `float32` is at most 0.00006
      ## units off. At the default user unit of 1 that is 0.5 mm on the ground at
      ## 1:24,000. A larger user unit scales that ground error by the same amount. Zero
      ## is a real place, not an unknown one.
    pagePoints*: seq[Point]
      ## Control points on the page, in the page's own units, from the origin of its
      ## coordinates and before its rotation. UserUnit is not applied. Up to 2,048 units
      ## from the origin, a `float32` is at most 0.00006 units off. At the default user
      ## unit of 1 that is 0.5 mm on the ground at 1:24,000. A larger user unit scales
      ## that ground error by the same amount. Zero is a real place, not an unknown one.
    worldPoints*: seq[WorldPoint] ## The same points in the world, in the same order.
    projected*: bool
      ## False when the system is geographic, and when nothing says it is projected.
      ## When true, the world points of the ISO form are degrees in the geographic
      ## system it is based on, so they must be projected before they are used as its
      ## coordinates.
    epsg*: int ## 0 when the file gives none, or none that can be used.
    wkt*: string ## Well-known text, as stored. Empty when the file gives none.
    display*: Option[MapSystem]
      ## ISO form only: the system in which the file asks for positions to be shown.
    params*: seq[(string, string)] ## TerraGo form only: names and values as written.
