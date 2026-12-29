## Internal construction of a page drawing list.
## Invalid numbers and glyph references raise PdfValueError and leave the builder unchanged.
## PdfLimitError ends the page. Discard the builder when a limit is exceeded.
import std/[fenv, importutils, options, tables]
import ../geometry
from ../limits import PdfLimitError, limitError
from ../objects import PdfRef, PdfValueError
import ./list

privateAccess(DrawList)
privateAccess(typeof(default(DrawList).spans[0]))

type
  ClipState = object
    bounds: Box ## Before intersection with the parent's bounds.
    depth: int
    hasMask: bool

  GroupFrame = object
    beginAt: int32 ## -1 for a group that paints directly into its parent.
    bounds, painted: Box
    vis: VisId
    knocksOut: bool ## Each item or group right in it counts as one thing.
    blends: bool ## As that of `Group`. One without a group of its own hands it on, too.

  PartFrame* = object ## The page state suspended by `beginPart`.
    first, floor: int

  DrawBuilder* = object
    ## Builds a page by appending segments, clips and items in paint order.
    list: DrawList
    maxClipDepth: int
    maxPoolLen: int ## The list refers to its pools with int32 indices and counts.
    clipStates: seq[ClipState]
    openGroups: seq[GroupFrame]
    groupFloor, partDepth: int
    conjunctions: Table[(int32, int32), VisId]
    sourceIds: Table[PdfRef, int32]

func nonFiniteError(what: string): ref PdfValueError {.noinline, raises: [].} =
  newException(PdfValueError, what & " is not finite")

func requireFinite[T: SomeFloat](values: openArray[T], what: string) {.inline.} =
  for value in values:
    if not (abs(value) <= maximumPositiveValue(T)):
      raise nonFiniteError(what)

func requireBox(b: Box, what: string) {.inline.} =
  if b != EmptyBox:
    requireFinite([b.x0, b.y0, b.x1, b.y1], what)

func requireIndex(index: int32, count: int, what: string) {.inline.} =
  if index.int notin 0 ..< count:
    raise newException(PdfValueError, what & " is not in the drawing list")

func requirePart(part: Part, items: int) {.inline.} =
  if part.first < 0 or part.count < 0 or part.count.int > items - part.first.int:
    raise newException(PdfValueError, "a glyph's part is not in the drawing list")

proc poolError(): ref PdfLimitError {.noinline, raises: [].} =
  limitError("maxPoolLen")

template poolIndex(used, limit: int, extra = 0): int32 =
  # Raise in the caller to keep the append path free of an extra exception check.
  block:
    let first = used
    if first > limit - extra:
      raise poolError()
    first.int32

proc append[T](pool: var seq[T], entry: sink T, limit: int): int32 {.inline.} =
  result = poolIndex(pool.len, limit, 1)
  pool.add(entry)

proc append[T](pool: var seq[T], entries: openArray[T], limit: int): int32 {.inline.} =
  result = poolIndex(pool.len, limit, entries.len)
  pool.add(entries)

proc initDrawBuilder*(
    page: Box,
    maxClipDepth: Natural = 1024,
    maxPoolLen: range[1 .. int32.high.int] = int32.high,
): DrawBuilder =
  ## Start a page with an unconditional rule and a page clip.
  ## The root page clip is excluded from `maxClipDepth`. Each pool, including its
  ## initial entries, is limited to `maxPoolLen`.
  requireBox(page, "a page box edge")
  # Constructed, as a `result` left to itself does not have the defaults of the list in it.
  result = DrawBuilder(maxClipDepth: maxClipDepth, maxPoolLen: maxPoolLen)
  discard result.list.rules.append(VisRule(op: voAlways, layer: NoLayer), maxPoolLen)
  discard
    result.list.clips.append(ClipLink(kind: ckRect, data: -1, box: page), maxPoolLen)
  result.clipStates = @[ClipState(bounds: page)]
  discard result.list.spans.append(default(typeof(result.list.spans[0])), maxPoolLen)

template addSegment(b: var DrawBuilder, verb: PathVerb, p: Point) =
  let point = p
  if not point.isFinite:
    raise nonFiniteError("a point coordinate")
  discard b.list.verbPool.append(verb, b.maxPoolLen)
  discard b.list.pointPool.append(point, b.maxPoolLen)

proc moveTo*(b: var DrawBuilder, p: Point) =
  ## Start a subpath at a page point.
  ## A non-finite point raises PdfValueError and leaves the pending path as it was.
  b.addSegment(pvMove, p)

proc lineTo*(b: var DrawBuilder, p: Point) =
  ## Append a line to a page point.
  b.addSegment(pvLine, p)

proc cubicTo*(b: var DrawBuilder, a, c, p: Point) =
  ## Append a cubic Bézier with two control points and an endpoint.
  if not (a.isFinite and c.isFinite and p.isFinite):
    raise nonFiniteError("a point coordinate")
  discard b.list.verbPool.append(pvCubic, b.maxPoolLen)
  discard b.list.pointPool.append([a, c, p], b.maxPoolLen)

proc closePath*(b: var DrawBuilder) =
  ## Close the current subpath.
  discard b.list.verbPool.append(pvClose, b.maxPoolLen)

proc endPath*(b: var DrawBuilder): PathId =
  ## Keep the pending path and return its ID. A path can serve several items or clips.
  var span: typeof(b.list.spans[0])
  span.verb = poolIndex(b.list.verbPool.len, b.maxPoolLen)
  span.point = poolIndex(b.list.pointPool.len, b.maxPoolLen)
  result = PathId(b.list.spans.append(span, b.maxPoolLen) - 1)

proc dropPath*(b: var DrawBuilder) =
  ## Discard the segments added since the last committed path.
  b.list.verbPool.setLen(b.list.spans[^1].verb)
  b.list.pointPool.setLen(b.list.spans[^1].point)

func isLevel(a, b: float32): bool =
  const Slack = 0.001 # Far less than can be seen.
  abs(a.float64 - b.float64) <= Slack

func areCorners(a, b, c, d: Point): bool =
  ## Whether these are the corners of an upright rectangle, in turn, with a level side
  ## from `a` to `b`.
  isLevel(a.y, b.y) and isLevel(b.x, c.x) and isLevel(c.y, d.y) and isLevel(d.x, a.x)

func isRect(verbs: openArray[PathVerb], p: openArray[Point]): bool =
  ## Whether a path is one upright rectangle. Its last line may go back to the first
  ## corner, and a close may follow.
  result = p.len in 4 .. 5 and verbs.len >= p.len
  if result:
    # With a line for each further point, all that can follow them is a close.
    for i in 1 ..< p.len:
      result = result and verbs[i] == pvLine
    if p.len == 5:
      result = result and isLevel(p[4].x, p[0].x) and isLevel(p[4].y, p[0].y)
    result =
      result and
      (areCorners(p[0], p[1], p[2], p[3]) or areCorners(p[1], p[2], p[3], p[0]))

func pendingRect*(b: DrawBuilder): Option[Box] =
  ## Return the bounds of the pending path when it is a single rectangle with upright
  ## sides, closed or not. A side may lean by a thousandth of a page unit, as it does
  ## after a quarter turn with rounded numbers.
  let first = b.list.spans[^1]
  template points(): untyped =
    b.list.pointPool.toOpenArray(first.point.int, b.list.pointPool.high)

  result = none(Box)
  if isRect(b.list.verbPool.toOpenArray(first.verb.int, b.list.verbPool.high), points()):
    result = some(box(points()))

proc addRule*(
    b: var DrawBuilder, op: VisOp, args: openArray[VisId] = [], layer = NoLayer
): VisId =
  ## Append a visibility rule. Each argument must name an existing rule.
  ## A negation needs exactly one argument. Invalid arguments raise ValueError.
  if op == voNot and args.len != 1:
    raise newException(ValueError, "a negation needs one visibility rule")
  for id in args:
    if id.int notin 0 ..< b.list.rules.len:
      raise newException(ValueError, "a visibility rule must refer to an earlier rule")
  let first = b.list.ruleArgs.append(args, b.maxPoolLen)
  result = VisId(
    b.list.rules.append(
      VisRule(op: op, layer: layer, first: first, count: args.len.int32), b.maxPoolLen
    )
  )

proc addClip*(
    b: var DrawBuilder,
    parent: ClipId,
    kind: ClipKind,
    bounds: Box,
    data = -1'i32,
    evenOdd = false,
): ClipId =
  ## Add a clip or mask with its own bounds in page coordinates.
  ## Consecutive rectangles fold before the depth limit is applied.
  ## A chain past that limit raises PdfLimitError.
  requireBox(bounds, "a clip box edge")
  var link =
    ClipLink(parent: parent, kind: kind, data: data, evenOdd: evenOdd, box: bounds)
  if kind == ckRect and parent != WholePage and b.list.clips[parent.int].kind == ckRect:
    link.parent = b.list.clips[parent.int].parent
    link.box = bounds.intersection(b.clipStates[parent.int].bounds)
  let prev = b.clipStates[link.parent.int]
  let depth = prev.depth + 1
  if depth > b.maxClipDepth:
    raise limitError("maxClipDepth")
  let state =
    ClipState(bounds: link.box, depth: depth, hasMask: kind == ckMask or prev.hasMask)
  link.box = link.box.intersection(b.list.clips[link.parent.int].box)
  result = ClipId(b.list.clips.append(link, b.maxPoolLen))
  b.clipStates.add(state)

proc addPathClip*(
    b: var DrawBuilder, parent: ClipId, path: PathId, evenOdd = false
): ClipId =
  ## Attach a path clip using the bounds of its control points.
  b.addClip(parent, ckPath, b.list.box(path), path.int32, evenOdd)

proc addPaint*(b: var DrawBuilder, paint: Paint): int32 =
  ## Store a paint definition and return its index.
  b.list.paints.append(paint, b.maxPoolLen)

proc addStyle*(
    b: var DrawBuilder, style: StrokeStyle, dashes: openArray[float32] = []
): int32 =
  ## Store a stroke style and its dash lengths, and return the style index.
  ## A negative width raises PdfValueError.
  requireFinite([style.width, style.miterLimit, style.dashPhase], "a stroke measure")
  requireFinite(style.pen, "a pen transform")
  requireFinite(dashes, "a dash length")
  if style.width < 0:
    raise newException(PdfValueError, "a stroke width is negative")
  var stored = style
  stored.dashFirst = b.list.dashes.append(dashes, b.maxPoolLen)
  stored.dashCount = dashes.len.int32
  result = b.list.styles.append(stored, b.maxPoolLen)

proc addFont*(b: var DrawBuilder, font: sink DrawFont): int32 =
  ## Store a font for glyph runs to refer to and return its index.
  b.list.fonts.append(font, b.maxPoolLen)

proc setStandIn*(b: var DrawBuilder, font: int32, standIn: sink string, unshaped: int) =
  ## Say of a stored font which font stands in for it, `""` for none, and how many of its
  ## codes have no shape. That is known only once the last text is shown.
  ## A font that was not added, or a count below 0, raises PdfValueError.
  requireIndex(font, b.list.fonts.len, "a font")
  if unshaped < 0:
    raise newException(PdfValueError, "a count of codes is negative")
  b.list.fonts[font].standIn = standIn
  b.list.fonts[font].unshaped = unshaped

proc addGlyphInfo*(b: var DrawBuilder, info: sink GlyphInfo): int32 =
  ## Store what is known of one code of a font and return its index.
  ## An outline other than -1 must be a finished path, and the part must have been added.
  ## Otherwise, or for a measure that is not finite, PdfValueError is raised.
  requireFinite([info.facts.width], "a glyph width")
  requireFinite(
    [info.vertical.advance, info.vertical.originX, info.vertical.originY],
    "a vertical glyph measure",
  )
  if info.outline != -1:
    requireIndex(info.outline, b.list.pathCount, "a glyph's outline")
  requirePart(info.part, b.list.partItems.len)
  result = b.list.glyphInfo.append(info, b.maxPoolLen)

proc addActual*(b: var DrawBuilder, text: openArray[char]): int32 =
  ## Store the text that a mark puts behind its letters and return its index.
  let first = b.list.actualChars.append(text, b.maxPoolLen)
  b.list.actuals.append(ActualText(first: first, len: text.len.int32), b.maxPoolLen)

proc repeatActual*(b: var DrawBuilder, index: int32): int32 =
  ## Store the text at `index` once more, for another mark that has the same one. It shares
  ## the characters. An index that `addActual` did not give raises PdfValueError.
  requireIndex(index, b.list.actuals.len, "a text behind letters")
  let shared = b.list.actuals[index]
  b.list.actuals.append(shared, b.maxPoolLen)

proc addGlyphRun*(b: var DrawBuilder, glyphs: openArray[Glyph], run: GlyphRun): int32 =
  ## Store the glyphs of one text operator and return the index of their run.
  ## `first` and `count` of `run` are ignored and follow from `glyphs`. The font, the info of
  ## each glyph, and a stroke paint and a text behind the letters other than -1, the default,
  ## must have been added before.
  ## Otherwise, or for a number that is not finite, PdfValueError is raised.
  requireFinite(run.m, "a glyph transform")
  requireFinite([run.right.x, run.right.y], "a text direction")
  requireFinite([run.strokeAlpha], "a stroke alpha")
  requireIndex(run.font, b.list.fonts.len, "a glyph run's font")
  if run.stroke != -1:
    requireIndex(run.stroke, b.list.paints.len, "a glyph run's stroke paint")
  if run.actual != -1:
    requireIndex(run.actual, b.list.actuals.len, "the text behind a glyph run")
  for glyph in glyphs:
    requireFinite([glyph.x, glyph.y], "a glyph origin")
    requireIndex(glyph.info, b.list.glyphInfo.len, "a glyph's info")
  var stored = run
  stored.first = b.list.glyphs.append(glyphs, b.maxPoolLen)
  stored.count = glyphs.len.int32
  result = b.list.runs.append(stored, b.maxPoolLen)

proc addSource*(b: var DrawBuilder, source: DrawImage): int32 =
  ## Return the index of the image source, storing it the first time its reference is used.
  result = b.sourceIds.getOrDefault(source.id, -1)
  if result < 0:
    result = b.list.sources.append(source, b.maxPoolLen)
    b.sourceIds[source.id] = result

proc addImage*(b: var DrawBuilder, image: ImagePlace): int32 =
  ## Store an image placement and return its index.
  requireFinite(image.m, "an image transform")
  result = b.list.images.append(image, b.maxPoolLen)

proc addMask*(b: var DrawBuilder, mask: sink Mask): int32 =
  ## Store a soft mask backed by a part and return its index.
  b.list.masks.append(mask, b.maxPoolLen)

proc prepared(b: DrawBuilder, item: DrawItem): DrawItem =
  requireFinite([item.alpha], "an alpha")
  assert item.kind notin {dkGroupBegin, dkGroupEnd},
    "use the group builder for group markers"
  result = item
  var bounds = item.box
  if item.kind in {dkFill, dkStroke}:
    bounds = b.list.box(PathId(item.data))
    if item.kind == dkStroke:
      bounds = bounds.grown(strokeOutset(b.list.styles[item.style]))
  else:
    # NaN would vanish in the intersection below and leave the clip's bounds.
    requireBox(bounds, "an item box edge")
  let link = b.list.clips[item.clip.int]
  result.box = bounds.intersection(link.box)
  if item.clip != WholePage and link.kind == ckRect and
      bounds.intersection(b.clipStates[item.clip.int].bounds) == bounds:
    result.clip = link.parent

proc addPart*(b: var DrawBuilder, items: openArray[DrawItem]): Part =
  ## Store the items of a mask, tiling cell or Type 3 glyph separately from the page's paint order.
  let first = poolIndex(b.list.partItems.len, b.maxPoolLen)
  try:
    for item in items:
      discard b.list.partItems.append(b.prepared(item), b.maxPoolLen)
  except PdfValueError:
    b.list.partItems.setLen(first)
    raise
  result = Part(first: first, count: items.len.int32)

func inKnockout*(b: DrawBuilder): bool =
  ## Whether a group around the current target needs the shape of its paint.
  for i in b.groupFloor ..< b.openGroups.len:
    if b.openGroups[i].knocksOut:
      return true

proc beginPart*(b: var DrawBuilder): PartFrame =
  ## Begin an independent part whose items can include groups and other parts.
  result = PartFrame(first: b.list.items.len, floor: b.groupFloor)
  b.groupFloor = b.openGroups.len
  inc b.partDepth
  b.list.groupDepth = max(b.list.groupDepth, b.openGroups.len + b.partDepth)

proc endPart*(b: var DrawBuilder, frame: PartFrame, bounds: var Box): Part =
  ## Finish the part begun last and give its paint bounds in page coordinates.
  assert b.openGroups.len == b.groupFloor
  let stop = b.list.items.len
  let first = poolIndex(b.list.partItems.len, b.maxPoolLen, stop - frame.first)
  bounds = EmptyBox
  for i in frame.first ..< stop:
    let item = b.list.items[i]
    bounds = bounds.union(item.box)
    b.list.partItems.add(item)
  b.list.items.setLen(frame.first)
  b.groupFloor = frame.floor
  dec b.partDepth
  result = Part(first: first, count: int32(stop - frame.first))

proc pageBounds*(b: DrawBuilder): Box {.inline.} =
  ## The bounds of the whole page before additional clips.
  b.list.clips[WholePage.int].box

proc combined(b: var DrawBuilder, outer, inner: VisId): VisId =
  if outer == Always or outer == inner:
    result = inner
  else:
    let key = (outer.int32, inner.int32)
    result = b.conjunctions.getOrDefault(key, Always)
    if result == Always:
      result = b.addRule(voAll, [outer, inner])
      b.conjunctions[key] = result

proc addItem*(b: var DrawBuilder, item: DrawItem) =
  ## Append a paint operation with bounds cut to its clip and any enclosing groups.
  ## Path bounds are computed from the shared path and stroke style, and item.box is ignored.
  ## Other kinds use item.box, which may be EmptyBox. That of glyphs has room for their
  ## stroke, see `strokeOutset`.
  ## Expand a device-space query for hairlines before picking their geometric bounds.
  var draw = b.prepared(item)
  if b.openGroups.len > b.groupFloor:
    draw.box = draw.box.intersection(b.openGroups[^1].bounds)
    draw.vis = b.combined(b.openGroups[^1].vis, draw.vis)
    b.openGroups[^1].painted = b.openGroups[^1].painted.union(draw.box)
    b.openGroups[^1].blends = b.openGroups[^1].blends or draw.blend != bmNormal
  discard b.list.items.append(draw, b.maxPoolLen)

proc beginGroup*(
    b: var DrawBuilder,
    clip = WholePage,
    vis = Always,
    alpha = 1'f32,
    blend = bmNormal,
    isolated = false,
    knockout = false,
    alphaIsShape = false,
): ClipId =
  ## Enter a group and return the starting clip for its contents.
  ## A compositing group's clip applies once to the finished group.
  ## A group that paints directly into its parent passes its clip to its contents. None does
  ## right inside one with `knockout`, where its parts would knock each other out.
  requireFinite([alpha], "an alpha")
  let composited =
    alpha != 1 or blend != bmNormal or isolated or knockout or
    b.clipStates[clip.int].hasMask or
    (b.openGroups.len > b.groupFloor and b.openGroups[^1].knocksOut)
  var frame = GroupFrame(
    beginAt: -1,
    bounds: b.list.clips[clip.int].box,
    painted: EmptyBox,
    vis: vis,
    knocksOut: knockout,
  )
  if b.openGroups.len > b.groupFloor:
    frame.bounds = frame.bounds.intersection(b.openGroups[^1].bounds)
    frame.vis = b.combined(b.openGroups[^1].vis, vis)
  result = clip
  if composited:
    let group =
      b.list.groups.append(Group(isolated: isolated, knockout: knockout), b.maxPoolLen)
    frame.beginAt = b.list.items.append(
      DrawItem(
        kind: dkGroupBegin,
        box: EmptyBox,
        clip: clip,
        vis: frame.vis,
        alpha: alpha,
        blend: blend,
        alphaIsShape: alphaIsShape,
        data: group,
      ),
      b.maxPoolLen,
    )
    frame.vis = Always
    result = WholePage
  b.openGroups.add(frame)
  b.list.groupDepth = max(b.list.groupDepth, b.openGroups.len + b.partDepth)

proc endGroup*(b: var DrawBuilder) =
  ## Leave the current group, fixing its bounds and count of enclosed operations.
  let frame = b.openGroups.pop()
  var blendsOutside = frame.blends # With what lies behind the group.
  if frame.beginAt >= 0:
    let group = b.list.items[frame.beginAt].data
    let endAt = b.list.items.append(
      DrawItem(kind: dkGroupEnd, box: EmptyBox, data: group), b.maxPoolLen
    )
    b.list.groups[group].inside = endAt - frame.beginAt - 1
    b.list.groups[group].blends = frame.blends
    b.list.items[frame.beginAt].box = frame.painted
    blendsOutside =
      b.list.items[frame.beginAt].blend != bmNormal or
      (frame.blends and not b.list.groups[group].isolated)
  if b.openGroups.len > b.groupFloor:
    b.openGroups[^1].painted = b.openGroups[^1].painted.union(frame.painted)
    b.openGroups[^1].blends = b.openGroups[^1].blends or blendsOutside

proc beginLooks*(b: var DrawBuilder) =
  ## Says that the items to come belong to the annotations of the page.
  b.list.looksBegin = b.list.items.len

proc finish*(b: sink DrawBuilder): DrawList =
  ## Take the finished page after its groups are closed. A pending path is discarded.
  assert b.openGroups.len == 0, "close all groups before finishing a drawing list"
  b.dropPath()
  result = b.list
