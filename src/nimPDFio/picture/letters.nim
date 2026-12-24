## Fills the letters of a drawing list's glyph runs, each by itself at its exact place.
import std/options
import ../geometry, ../draw/list
import ./[clipmask, coverage]

type
  TextInk* = enum
    ## What a glyph run leaves on the page.
    tiNothing ## Its text is invisible, or squeezed flat.
    tiFill ## Letters filled with one paint.
    tiUnsupported ## Strokes, a pattern, or a run that the list lacks.

  Bounds = object # Of an outline, in em.
    known: bool
    box: Box

  Letters* = object ## The outline bounds met so far, and work space for one picture.
    toPixels: Matrix
    view: Box ## The part of the page that shows.
    bounds: seq[Bounds] ## One for each entry of the list's `glyphInfo`.
    contour: seq[Vec]
    looked*: int ## Letters compared with the view since the start, to bound the work.
    measured*: int ## Outlines bounded since the start.
    filled*: int ## Outlines filled since the start.

func initLetters*(toPixels: Matrix, view: Box): Letters =
  ## Prepare for a picture that shows the part `view` of the page through `toPixels`.
  Letters(toPixels: toPixels, view: view)

func inkOf*(list: DrawList, item: DrawItem): TextInk =
  ## Tell what an item of kind dkGlyphs paints, whatever its clip and blending are.
  result = tiUnsupported
  if item.data in 0 ..< list.runs.len.int32:
    let m = list.runs[item.data].m
    case list.runs[item.data].mode
    of 3, 7:
      result = tiNothing
    of 0, 4:
      if inverse([m[0].float64, m[1], m[2], m[3], 0, 0]).isNone:
        result = tiNothing
      elif item.paint >= 0:
        result = tiFill
    else:
      discard

func placement(run: GlyphRun, glyph: Glyph, info: GlyphInfo): Matrix =
  # From em to the page. The origin of a vertical glyph comes to lie at the pen, and that
  # of any other is zero.
  let
    x = info.vertical.originX
    y = info.vertical.originY
  [
    run.m[0].float64,
    run.m[1],
    run.m[2],
    run.m[3],
    glyph.x - x * run.right.x - y * run.m[2],
    glyph.y - x * run.right.y - y * run.m[3],
  ]

func bounds(m: Matrix, b: Box): Box {.inline.} =
  # The smallest upright box around a nonempty box seen through `m`.
  let
    (x0, y0, x1, y1) = (b.x0.float64, b.y0.float64, b.x1.float64, b.y1.float64)
    (ax, bx, ay, by) = (m[0] * x0, m[0] * x1, m[2] * y0, m[2] * y1)
    (cx, dx, cy, dy) = (m[1] * x0, m[1] * x1, m[3] * y0, m[3] * y1)
  Box(
    x0: float32(m[4] + min(ax, bx) + min(ay, by)),
    y0: float32(m[5] + min(cx, dx) + min(cy, dy)),
    x1: float32(m[4] + max(ax, bx) + max(ay, by)),
    y1: float32(m[5] + max(cx, dx) + max(cy, dy)),
  )

proc outlineBox(s: var Letters, list: DrawList, info: int32): Box {.inline.} =
  if not s.bounds[info].known:
    inc s.measured
    s.bounds[info] =
      Bounds(known: true, box: list.box(PathId(list.glyphInfo[info].outline)))
  result = s.bounds[info].box

proc addOutline(
    s: var Letters,
    c: var Coverage,
    list: DrawList,
    id: PathId,
    m: Matrix,
    points: var seq[Vec],
) =
  # Add the contours of an outline that `m` puts on the page.
  let
    toPixels = s.toPixels * m
    # The picture's own translation is left to `c`, so that tiles agree.
    place = s.toPixels.linear(Vec(x: m[4], y: m[5]))
  for closed in contours(list.verbs(id), list.points(id), toPixels, points):
    # `points` has to stay as it is: the next contour can begin at its first point.
    s.contour.setLen(0)
    for p in points:
      s.contour.add(p + place)
    c.polygon(s.contour)

proc fill*(
    s: var Letters,
    c: var Coverage,
    clips: Clips,
    list: DrawList,
    item: DrawItem,
    points: var seq[Vec],
    rgba: var openArray[byte],
): int =
  ## Paint the letters of an item for which `inkOf` gives tiFill through the selected clip,
  ## one after the other. Return how many have no outline, wherever they stand.
  ## Every call has to pass the same list.
  const Rounding = 1e-30 # Any growth allows for the rounding of a box to float32.
  let
    run = list.runs[item.data]
    rgb = list.paints[item.paint].rgb
    seen = s.view.intersection(list.clips[item.clip.int].box)
  s.bounds.setLen(list.glyphInfo.len)
  s.looked += run.count.int
  for i in run.first ..< run.first + run.count:
    let
      glyph = list.glyphs[i]
      outline = list.glyphInfo[glyph.info].outline
    if outline < 0:
      inc result
    else:
      let shape = s.outlineBox(list, glyph.info)
      if not shape.isEmpty:
        let
          m = run.placement(glyph, list.glyphInfo[glyph.info])
          box = m.bounds(shape)
        if box.touches(seen):
          inc s.filled
          clips.begin(c, box.grown(Rounding))
          s.addOutline(c, list, PathId(outline), m, points)
          clips.paint(c, false, rgb, item.alpha, rgba)
