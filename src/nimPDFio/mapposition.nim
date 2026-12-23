## Where a map on a page lies in the world.

import std/options

type
  Point* = object
    ## A place on the page in points (1/72 inch), from the origin of the page's
    ## coordinates and before the page's rotation. Up to 2,048 points from the origin,
    ## a `float32` is at most 0.00006 points off, which is 0.5 mm on the ground at
    ## 1:24,000.
    x*, y*: float32

  MapForm* = enum ## How the file states the position.
    mfIso ## The geospatial measure of ISO 32000-2.
    mfTerraGo ## The older `/LGIDict` of TerraGo and the OGC.

  WorldPoint* = object
    ## A place in the world, with the numbers the file gives. In the ISO form, `a` is the
    ## latitude and `b` the longitude in degrees, even when `MapPosition.projected` is
    ## true.
    a*, b*: float64

  MapSystem* = object ## A coordinate system as the file names it.
    projected*: bool
    epsg*: int ## 0 when the file gives none.
    wkt*: string ## Well-known text, as stored. Empty when the file gives none.

  MapPosition* = object ## The position of one map.
    form*: MapForm
    frame*: seq[Point] ## The map's outline on the page. It need not be a rectangle.
    pagePoints*: seq[Point] ## Control points on the page.
    worldPoints*: seq[WorldPoint] ## The same points in the world, in the same order.
    projected*: bool
      ## The system that `epsg` and `wkt` name is a projected one. The world points of
      ## the ISO form are then degrees in the geographic system it is based on, so they
      ## must be projected before they are used as its coordinates.
    epsg*: int ## 0 when the file gives none.
    wkt*: string ## Well-known text, as stored. Empty when the file gives none.
    display*: Option[MapSystem]
      ## ISO form only: the system in which the file asks for positions to be shown.
    params*: seq[(string, string)] ## TerraGo form only: names and values as written.
