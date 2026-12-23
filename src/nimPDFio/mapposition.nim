## Where a map on a page lies in the world.

import std/options
from ./geometry import Point

export Point

type
  MapForm* = enum ## How the file states the position.
    mfIso ## The geospatial measure of ISO 32000-2.
    mfTerraGo ## The older `/LGIDict` on the page, which TerraGo's tools write.

  WorldPoint* = object
    ## A place in the world, with the numbers the file gives or, for a TerraGo map with
    ## a `/CTM`, those the matrix gives. Zero is a real coordinate, not an unknown one.
    ##
    ## In the ISO form, `a` is the latitude and `b` the longitude in degrees, even when
    ## the map's system is a projected one. In the TerraGo form, `a` is x (east) and `b`
    ## is y (north) in the units of the map's `/Projection`: degrees of longitude and
    ## latitude only when that is GEODETIC, else the projection's own linear units.
    a*, b*: float64

  MapSystemKind* = enum
    ## What the file says a coordinate system is: its `/Type` in the ISO form, its
    ## `/ProjectionType` in the TerraGo form. It is not checked against anything else in
    ## the file, which can say otherwise.
    mkUnstated ## Not said, or nothing that is known.
    mkGeographic ## `/GEOGCS`, or GEODETIC.
    mkProjected ## `/PROJCS`, or any other projection type.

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
      ## The kind of the map's own system. In the ISO form, the world points are degrees
      ## in the geographic system that system is based on, whatever the kind. In the
      ## TerraGo form they are in the map's own system, which `params` describes.
    epsg*: int
      ## 0 when the file gives none, or none that can be used. Always 0 in the TerraGo
      ## form.
    wkt*: string
      ## Well-known text, as stored. Empty when the file gives none, and always in the
      ## TerraGo form.
    display*: Option[MapSystem]
      ## ISO form only: the system in which the file asks for positions to be shown.
    params*: seq[(string, string)]
      ## TerraGo form only: what `/Projection` and `/Display` say, in the file's order.
      ## A name is the path of keys and array indexes joined by dots, such as
      ## `Projection.Zone`. A value is the bytes of a string or name as stored, or a
      ## number or boolean as Nim writes it. `Projection` is the system of the world
      ## points; `Display` is the one the file asks positions to be shown in.
