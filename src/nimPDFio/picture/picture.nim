## Render a rectangle of a drawing list into memory.
import std/[math, options]
import ../geometry, ../draw/list
import ./[coverage, stroke]

type
  PictureView* = object
    ## The page-to-pixel transform and the output dimensions in pixels.
    toPixels*: Matrix ## The origin is at the top left and y increases downwards.
    width*, height*: int

  Picture* = object
    ## A transparent backdrop with the visible paint operations applied in order.
    rgba*: seq[byte] ## Premultiplied RGBA bytes, top row first, without padding.
    skipped*: array[DrawKind, int]
      ## Picked operations that could not be painted, by kind.

func bounds(inv: Matrix, view: PictureView, margin: float64): Box =
  # The part of the page under the view and a margin of pixels around it.
  let
    x = view.width.float64 + margin
    y = view.height.float64 + margin
  box(
    [
      inv.apply(-margin, -margin),
      inv.apply(x, -margin),
      inv.apply(-margin, y),
      inv.apply(x, y),
    ]
  )

func supported(list: DrawList, item: DrawItem, depth: int): bool =
  result =
    depth == 0 and item.kind in {dkFill, dkStroke} and item.blend == bmNormal and
    not item.alpha.isNaN and list.paints[item.paint].kind == pkColour
  var id = item.clip
  while result and id != WholePage:
    let link = list.clips[id.int]
    result = link.kind == ckRect
    id = link.parent

proc fill(
    c: var Coverage,
    verbs: openArray[PathVerb],
    pts: openArray[Point],
    m: Matrix,
    points: var seq[Vec],
) =
  for closed in contours(verbs, pts, m, points):
    c.polygon(points)

proc render(
    list: DrawList, shown: openArray[bool], view: PictureView, inv: Matrix
): Picture =
  # An item's box holds its pen, except for a hairline. That one has no mitres and
  # reaches less than a pixel past its line.
  let query = bounds(inv, view, 1)
  var
    c = initCoverage(view.width, view.height, view.toPixels)
    points: seq[Vec] = @[]
    stroker: Stroker
    depth = 0
  result.rgba = newSeq[byte](view.width * view.height * 4)
  for item in list.pick(shown, query):
    if not list.supported(item, depth):
      inc result.skipped[item.kind]
      if item.kind == dkGroupBegin:
        inc depth
      elif item.kind == dkGroupEnd:
        dec depth
    else:
      c.begin(item.box, list.clips[item.clip.int].box)
      if item.kind == dkStroke:
        try:
          stroker.stroke(c, list, item, view.toPixels, view.width, view.height, points)
        except ValueError:
          inc result.skipped[item.kind]
          c.clear()
      else:
        let path = PathId(item.data)
        c.fill(list.verbs(path), list.points(path), view.toPixels, points)
      c.paint(
        item.kind == dkFill and item.evenOdd,
        list.paints[item.paint].rgb,
        item.alpha,
        result.rgba,
      )

proc picture*(
    list: DrawList, shown: openArray[bool], view: PictureView, maxPixels: Natural
): Picture =
  ## Draw colour fills and strokes with rectangular clips. Count unsupported operations,
  ## including all picked members of compositing groups, in `skipped`.
  ## Invalid pens or patterns, strokes exceeding one million dash steps and items
  ## whose alpha is NaN are counted as skipped. Strokes under a pixel wide
  ## fade to preserve their ink, and their caps and joins keep only their area.
  ## Coverage is exact to a few bytes except in pixels where outlines cross or coincide.
  ## The work space takes up to eight bytes a pixel.
  ## Only reads the list. Several threads may draw from one list at once.
  ## Pass the rule values returned by `list.shown(layerOn)`.
  ## A zero dimension gives an empty picture. Raise ValueError for negative
  ## dimensions, an oversized picture, missing rule values or a non-invertible
  ## transform on a nonempty view.
  let
    w = view.width
    h = view.height
    # Room for four bytes of colour, the work space and its margins.
    limit = min(maxPixels, int.high div 64)
  if w < 0 or h < 0 or (h > 0 and w > min(limit div h, int32.high.int)) or
      (w > 0 and h > int32.high.int):
    raise newException(ValueError, "picture dimensions exceed the pixel or byte limit")
  if w > 0 and h > 0:
    let inv = view.toPixels.inverse()
    if inv.isNone or shown.len < list.rules.len:
      raise newException(
        ValueError, "picture needs an invertible view and all visibility rules"
      )
    result = render(list, shown, view, inv.get)
