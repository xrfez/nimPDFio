## Where a page is brought into a window: the way to show it, its numbers, and the array
## that a PDF file keeps for them. Reading and changing a file both use it.

import std/[options, sequtils]
import ./objects

type
  PlaceView* = enum ## How a page is brought into the window.
    pvXyz = "XYZ" ## With `left` and `top` in the window's upper left corner, at `zoom`.
    pvFit = "Fit" ## The whole page.
    pvFitH = "FitH" ## Its full width, with `top` at the upper edge of the window.
    pvFitV = "FitV" ## Its full height, with `left` at the left edge of the window.
    pvFitR = "FitR" ## The rectangle `left`, `bottom`, `right`, `top`.
    pvFitB = "FitB" ## The box around all that the page draws.
    pvFitBH = "FitBH" ## The width of that box, with `top` at the upper edge.
    pvFitBV = "FitBV" ## The height of that box, with `left` at the left edge.

  PagePlace* = object
    ## The part of a page to show. By default the window stays as it is.
    ## The numbers that `view` does not name are none.
    view*: PlaceView
    left*, bottom*, right*, top*: Option[float64]
      ## In the page's own units. None means that the window keeps what it has.
    zoom*: Option[float64] ## 1 is the natural size. None keeps the zoom.

func toArray*(place: PagePlace): seq[PdfObject] =
  ## The array of a place, with a null for the page.
  func inFile(number: Option[float64]): PdfObject =
    if number.isSome:
      toPdf(number.get)
    else:
      toPdf()

  let numbers =
    case place.view
    of pvXyz:
      @[place.left, place.top, place.zoom]
    of pvFit, pvFitB:
      @[]
    of pvFitH, pvFitBH:
      @[place.top]
    of pvFitV, pvFitBV:
      @[place.left]
    of pvFitR:
      @[place.left, place.bottom, place.right, place.top]
  result = @[toPdf(), toPdf(PdfName($place.view))] & numbers.map(inFile)
