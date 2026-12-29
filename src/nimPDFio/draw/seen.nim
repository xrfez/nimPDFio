## Tells which text of a page can be seen: what lies in the box of the page and in the
## boxes around its clips. What a clip hides within its box is not looked at.

import std/options
import ../geometry
import ./list

type
  Direction* = tuple[x, y: float64] ## A unit vector.

  Window* = object
    ## The box in which text of one direction is seen, or the whole of any page.
    box: Option[Box]
    along, up: Direction
    alongRange, upRange: Slice[float64] ## What the box takes up in these directions.

func known*(page: Box): Option[Box] =
  ## The box of a page, or none for an empty one, which stands for a page without bounds.
  if not page.isEmpty:
    result = some(page)

func cutBy*(box: Option[Box], l: DrawList, clip: ClipId): Option[Box] =
  ## The box with that of a clip taken into account.
  if clip == WholePage:
    result = box
  elif box.isNone:
    result = some(l.clips[clip.int].box)
  else:
    result = some(box.get.intersection(l.clips[clip.int].box))

func initWindow*(box: Option[Box], along, up: Direction): Window =
  ## The window for text that runs `along`, with its letters standing `up`.
  result = Window(
    box: box, along: along, up: up, alongRange: Inf .. -Inf, upRange: Inf .. -Inf
  )
  if box.isSome:
    for x in [box.get.x0.float64, box.get.x1]:
      for y in [box.get.y0.float64, box.get.y1]:
        let
          a = x * along.x + y * along.y
          u = x * up.x + y * up.y
        result.alongRange = min(result.alongRange.a, a) .. max(result.alongRange.b, a)
        result.upRange = min(result.upRange.a, u) .. max(result.upRange.b, u)

func meets(a, b: Slice[float64]): bool {.inline.} =
  ## Whether two ranges share more than an end. An empty box shows nothing.
  a.a < b.b and a.b > b.a

func reach(a, b: Slice[float64], x, y: float64): Slice[float64] =
  ## What the rectangle of two ranges takes up on a page axis.
  let
    (a0, a1) = (a.a * x, a.b * x)
    (b0, b1) = (b.a * y, b.b * y)
  min(a0, a1) + min(b0, b1) .. max(a0, a1) + max(b0, b1)

func shows*(window: Window, along, up: Slice[float64]): bool =
  ## Whether a letter that takes up these ranges lies in the window, be it in part.
  if window.box.isNone:
    result = true
  else:
    let box = window.box.get
    # Two rectangles are apart when they are so in the direction of a side of either.
    result =
      box.x0 < box.x1 and box.y0 < box.y1 and along.meets(window.alongRange) and
      up.meets(window.upRange)
    if result and window.along.x != 0 and window.along.y != 0:
      result =
        reach(along, up, window.along.x, window.up.x).meets(
          box.x0.float64 .. box.x1.float64
        ) and
        reach(along, up, window.along.y, window.up.y).meets(
          box.y0.float64 .. box.y1.float64
        )
