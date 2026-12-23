## Render a rectangle of a drawing list into memory.
import std/options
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
    list.paints[item.paint].kind == pkColour
  var id = item.clip
  while result and id != WholePage:
    let link = list.clips[id.int]
    result = link.kind == ckRect
    id = link.parent

proc render(
    list: DrawList, shown: openArray[bool], view: PictureView, inv: Matrix
): Picture =
  var margin = 0.0
  for style in list.styles:
    margin = max(
      margin,
      if style.join == 0:
        max(1.0, style.miterLimit * 0.5)
      else:
        1.0,
    )
  let rect = bounds(inv, view, 0)
  let query = bounds(inv, view, margin)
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
      if item.kind == dkStroke:
        try:
          stroker.stroke(c, list, item, view.toPixels, view.width, view.height, points)
        except ValueError:
          inc result.skipped[item.kind]
          c.clear()
      else:
        for closed in contours(list, PathId(item.data), view.toPixels, points):
          c.polygon(points)
      let clip = list.clips[item.clip.int].box
      if clip.x0 > rect.x0 or clip.y0 > rect.y0 or clip.x1 < rect.x1 or clip.y1 < rect.y1:
        c.clipTo(view.toPixels, clip)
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
  ## Invalid pens or patterns and strokes exceeding one million dash steps
  ## are counted as skipped. Subpixel strokes fade to preserve their ink.
  ## Only reads the list. Several threads may draw from one list at once.
  ## Pass the rule values returned by `list.shown(layerOn)`.
  ## A zero dimension gives an empty picture. Raise ValueError for negative
  ## dimensions, an oversized picture, missing rule values or a non-invertible
  ## transform on a nonempty view.
  let
    w = view.width
    h = view.height
  if w < 0 or h < 0 or
      (h > 0 and (w > int.high div 8 or w > min(maxPixels, int.high div 4) div h)):
    raise newException(ValueError, "picture dimensions exceed the pixel or byte limit")
  if w > 0 and h > 0:
    let inv = view.toPixels.inverse()
    if inv.isNone or shown.len < list.rules.len:
      raise newException(
        ValueError, "picture needs an invertible view and all visibility rules"
      )
    result = render(list, shown, view, inv.get)
