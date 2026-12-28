## Fills and outlines the letters of a drawing list's glyph runs, each by itself at its
## exact place.
import std/options
import ../[geometry, limits], ../draw/list
import ./[blending, clipmask, coverage, stroke]

type
  InkPart* = enum
    ## A part of what a glyph run asks for.
    ipFill ## Letters filled with one colour.
    ipStroke ## Letters outlined with one colour.
    ipMissing
      ## A fill or an outline that cannot be painted, as it has a pattern, or no paint or
      ## pen in the list. Also a run that the list lacks.

  TextInk* = set[InkPart]
    ## What a glyph run leaves on the page: nothing when its text is invisible or squeezed
    ## flat.

  Bounds = object # Of an outline, in em.
    known: bool
    box: Box

  Letters* = object ## The outline bounds met so far, and work space for one picture.
    toPixels: Matrix
    view: Box ## The part of the page that shows.
    bounds: seq[Bounds] ## One for each entry of the list's `glyphInfo`.
    looked*: int ## Letters compared with the view since the start, to bound the work.
    measured*: int ## Outlines bounded since the start.
    filled*, stroked*: int ## Outlines filled and outlines stroked since the start.
    stroker: Stroker
    points: seq[Vec] ## Of a contour that is stroked.

func initLetters*(toPixels: Matrix, view: Box): Letters =
  ## Prepare for a picture that shows the part `view` of the page through `toPixels`.
  Letters(toPixels: toPixels, view: view)

func hasColour(list: DrawList, paint: int32): bool =
  paint in 0 ..< list.paints.len.int32 and list.paints[paint].kind == pkColour

func inkOf*(list: DrawList, item: DrawItem): TextInk =
  ## Tell what an item of kind dkGlyphs paints, whatever its clip and blending are.
  result = {}
  if item.data notin 0 ..< list.runs.len.int32:
    result = {ipMissing}
  else:
    let
      run = list.runs[item.data]
      m = run.m
    if inverse([m[0].float64, m[1], m[2], m[3], 0, 0]).isSome:
      if run.mode in {0'u8, 2, 4, 6}:
        result.incl(if list.hasColour(item.paint): ipFill else: ipMissing)
      if run.mode in {1'u8, 2, 5, 6}:
        let hasPen = item.style in 0 ..< list.styles.len.int32
        result.incl(if hasPen and list.hasColour(run.stroke): ipStroke else: ipMissing)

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

func offset(s: Letters, m: Matrix): Vec {.inline.} =
  # Where the origin of a letter that `m` puts on the page comes to lie. The picture's own
  # translation is left to Coverage, so that tiles agree.
  s.toPixels.linear(Vec(x: m[4], y: m[5]))

proc paint*(
    s: var Letters,
    c: var Coverage,
    clips: Clips,
    list: DrawList,
    item: DrawItem,
    rgba: var openArray[byte],
    mixer: var Mixer,
): int =
  ## Paint the letters of an item through the selected clip, one after the other, as
  ## `mixer` says: each is filled and then outlined, as far as `inkOf` finds the one and the
  ## other, so that it blends with the letters before it, too, or replaces them. Return what is
  ## missing: one for a part of the run that cannot be painted, an invalid pen or dash
  ## pattern among them, and one for each letter without an outline, wherever it stands. A
  ## run of which nothing can be painted counts one in all.
  ## Every call has to pass the same list.
  const Rounding = 1e-30 # Any growth allows for the rounding of a box to float32.
  let
    run = list.runs[item.data]
    seen = s.view.intersection(list.clips[item.clip.int].box)
  var
    ink = list.inkOf(item)
    outset = 0.0 # How far the pen reaches from an outline, on the page.
  if ipStroke in ink:
    let style = list.styles[item.style]
    try:
      s.stroker.begin(list, style, s.toPixels, c.pixels.width, c.pixels.height, c.stop)
      outset = strokeOutset(style)
    except ValueError:
      ink = ink - {ipStroke} + {ipMissing}
  result = ord(ipMissing in ink)
  if ink * {ipFill, ipStroke} != {}:
    let penSeen = seen.grown(outset) # Where an outline has to lie for its pen to show.
    s.bounds.setLen(list.glyphInfo.len)
    s.looked += run.count.int
    for i in run.first ..< run.first + run.count:
      c.stop.checkStop(i)
      let
        glyph = list.glyphs[i]
        outline = list.glyphInfo[glyph.info].outline
      if outline < 0:
        inc result
      else:
        let shape = s.outlineBox(list, glyph.info)
        if not shape.isEmpty:
          let
            path = PathId(outline)
            m = run.placement(glyph, list.glyphInfo[glyph.info])
            box = m.bounds(shape)
          if ipFill in ink and box.touches(seen):
            inc s.filled
            clips.begin(c, box.grown(Rounding))
            c.fill(list.verbs(path), list.points(path), s.toPixels * m, s.offset(m))
            clips.paint(c, false, list.paints[item.paint].rgb, item.alpha, rgba, mixer)
          if ipStroke in ink and box.touches(penSeen):
            inc s.stroked
            clips.begin(c, box.grown(outset + Rounding))
            s.stroker.stroke(c, list, path, s.toPixels * m, s.offset(m), s.points)
            clips.paint(
              c, false, list.paints[run.stroke].rgb, run.strokeAlpha, rgba, mixer
            )
