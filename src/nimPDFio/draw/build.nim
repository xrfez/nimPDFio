## Internal construction of a page drawing list.
## A NaN or infinite number raises PdfValueError where it enters, and a passed limit raises
## PdfLimitError. The refused call leaves the builder unchanged.
import std/[importutils, math, tables]
import ../geometry
from ../limits import PdfLimitError, limitError
from ../objects import PdfValueError
import ./list

privateAccess(DrawList)
privateAccess(typeof(default(DrawList).spans[0]))

type
  ClipState = object
    bounds: Box ## Before intersection with the parent's bounds.
    depth: int
    hasMask: bool

  GroupFrame = object
    beginAt: int ## -1 for a group that paints directly into its parent.
    bounds, painted: Box
    vis: VisId

  DrawBuilder* = object
    ## Builds a page by appending segments, clips and items in paint order.
    list: DrawList
    maxClipDepth: int
    maxPoolLen: int ## The list refers to its pools with int32 indices and counts.
    clipStates: seq[ClipState]
    openGroups: seq[GroupFrame]
    conjunctions: Table[(int32, int32), VisId]

proc initDrawBuilder*(page: Box, maxClipDepth: Natural = 64): DrawBuilder =
  ## Start a page with an unconditional rule, the page clip and a clip-chain depth limit.
  ## The root page clip does not count toward the limit.
  requireFinite(page)
  result.maxClipDepth = maxClipDepth
  result.maxPoolLen = int32.high
  result.list.rules = @[VisRule(op: voAlways, layer: NoLayer)]
  result.list.clips = @[ClipLink(kind: ckRect, data: -1, box: page)]
  result.clipStates = @[ClipState(bounds: page)]
  result.list.spans.setLen(1)

proc poolError(): ref PdfLimitError {.noinline, raises: [].} =
  limitError("maxPoolLen")

template requireRoom[T](b: DrawBuilder, pool: seq[T], extra = 1) =
  # A template for speed, like requireFinite for a point.
  if pool.len > b.maxPoolLen - extra:
    raise poolError()

template addSegment(b: var DrawBuilder, verb: PathVerb, p: Point) =
  requireFinite(p)
  b.requireRoom(b.list.verbPool)
  b.requireRoom(b.list.pointPool)
  b.list.verbPool.add(verb)
  b.list.pointPool.add(p)

proc moveTo*(b: var DrawBuilder, p: Point) =
  ## Start a subpath at a page point.
  ## A refused segment leaves the pending path as it was. Use dropPath to discard that path.
  b.addSegment(pvMove, p)

proc lineTo*(b: var DrawBuilder, p: Point) =
  ## Append a line to a page point.
  b.addSegment(pvLine, p)

proc cubicTo*(b: var DrawBuilder, a, c, p: Point) =
  ## Append a cubic Bézier with two control points and an endpoint.
  requireFinite(a)
  requireFinite(c)
  requireFinite(p)
  b.requireRoom(b.list.verbPool)
  b.requireRoom(b.list.pointPool, 3)
  b.list.verbPool.add(pvCubic)
  b.list.pointPool.add([a, c, p])

proc closePath*(b: var DrawBuilder) =
  ## Close the current subpath.
  b.requireRoom(b.list.verbPool)
  b.list.verbPool.add(pvClose)

proc endPath*(b: var DrawBuilder): PathId =
  ## Keep the pending path and return its ID. A path can serve several items or clips.
  b.requireRoom(b.list.spans)
  var span: typeof(b.list.spans[0])
  span.verb = b.list.verbPool.len.int32
  span.point = b.list.pointPool.len.int32
  result = PathId(b.list.spans.len - 1)
  b.list.spans.add(span)

proc dropPath*(b: var DrawBuilder) =
  ## Discard the segments added since the last committed path.
  b.list.verbPool.setLen(b.list.spans[^1].verb)
  b.list.pointPool.setLen(b.list.spans[^1].point)

proc addRule*(
    b: var DrawBuilder, op: VisOp, args: openArray[VisId] = [], layer = NoLayer
): VisId =
  ## Append a visibility rule. Each argument must name an existing rule.
  ## A negation needs exactly one argument. Invalid arguments raise ValueError.
  result = VisId(b.list.rules.len)
  if op == voNot and args.len != 1:
    raise newException(ValueError, "a negation needs one visibility rule")
  for id in args:
    if id.int notin 0 ..< result.int:
      raise newException(ValueError, "a visibility rule must refer to an earlier rule")
  b.requireRoom(b.list.rules)
  b.requireRoom(b.list.ruleArgs, args.len)
  b.list.rules.add(
    VisRule(
      op: op, layer: layer, first: b.list.ruleArgs.len.int32, count: args.len.int32
    )
  )
  b.list.ruleArgs.add(args)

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
  requireFinite(bounds)
  var link =
    ClipLink(parent: parent, kind: kind, data: data, evenOdd: evenOdd, box: bounds)
  if kind == ckRect and parent != WholePage and b.list.clips[parent.int].kind == ckRect:
    link.parent = b.list.clips[parent.int].parent
    link.box = bounds.intersection(b.clipStates[parent.int].bounds)
  let prev = b.clipStates[link.parent.int]
  let depth = prev.depth + 1
  if depth > b.maxClipDepth:
    raise limitError("maxClipDepth")
  b.requireRoom(b.list.clips)
  let state =
    ClipState(bounds: link.box, depth: depth, hasMask: kind == ckMask or prev.hasMask)
  link.box = link.box.intersection(b.list.clips[link.parent.int].box)
  result = ClipId(b.list.clips.len)
  b.list.clips.add(link)
  b.clipStates.add(state)

proc addPathClip*(
    b: var DrawBuilder, parent: ClipId, path: PathId, evenOdd = false
): ClipId =
  ## Attach a path clip using the bounds of its control points.
  b.addClip(parent, ckPath, b.list.box(path), path.int32, evenOdd)

proc removeMask*(b: var DrawBuilder, clip, mask: ClipId): ClipId =
  ## Remove a mask link from a chain, preserving later clips and existing chains.
  ## If the chain does not contain the link, return the original clip.
  var
    at = clip
    later: seq[ClipId] = @[]
  while at != WholePage and at != mask:
    later.add(at)
    at = b.list.clips[at.int].parent
  result = clip
  if at != WholePage:
    # Room for the whole chain, so that a refusal cannot leave half of it behind.
    b.requireRoom(b.list.clips, later.len)
    result = b.list.clips[at.int].parent
    for i in countdown(later.high, 0):
      let id = later[i]
      let link = b.list.clips[id.int]
      result = b.addClip(
        result, link.kind, b.clipStates[id.int].bounds, link.data, link.evenOdd
      )

proc addPaint*(b: var DrawBuilder, paint: Paint): int32 =
  ## Store a paint definition and return its index.
  b.requireRoom(b.list.paints)
  result = b.list.paints.len.int32
  b.list.paints.add(paint)

proc addStyle*(
    b: var DrawBuilder, style: StrokeStyle, dashes: openArray[float32] = []
): int32 =
  ## Store a stroke style and its dash lengths, and return the style index.
  requireFinite([style.width, style.miterLimit, style.dashPhase], "a stroke measure")
  requireFinite(style.pen, "a pen transform")
  requireFinite(dashes, "a dash length")
  b.requireRoom(b.list.styles)
  b.requireRoom(b.list.dashes, dashes.len)
  result = b.list.styles.len.int32
  var stored = style
  stored.dashFirst = b.list.dashes.len.int32
  stored.dashCount = dashes.len.int32
  b.list.dashes.add(dashes)
  b.list.styles.add(stored)

proc addGlyphRun*(
    b: var DrawBuilder, glyphs: openArray[Glyph], m: array[4, float32]
): int32 =
  ## Store glyph placements that share a transform. Each glyph refers to an existing outline path.
  requireFinite(m, "a glyph transform")
  for glyph in glyphs:
    requireFinite([glyph.x, glyph.y], "a glyph origin")
  b.requireRoom(b.list.runs)
  b.requireRoom(b.list.glyphs, glyphs.len)
  result = b.list.runs.len.int32
  b.list.runs.add(
    GlyphRun(first: b.list.glyphs.len.int32, count: glyphs.len.int32, m: m)
  )
  b.list.glyphs.add(glyphs)

proc addImage*(b: var DrawBuilder, image: ImagePlace): int32 =
  ## Store an image placement and return its index.
  requireFinite(image.m, "an image transform")
  b.requireRoom(b.list.images)
  result = b.list.images.len.int32
  b.list.images.add(image)

proc addMask*(b: var DrawBuilder, mask: Mask): int32 =
  ## Store a soft mask backed by a part and return its index.
  b.requireRoom(b.list.masks)
  result = b.list.masks.len.int32
  b.list.masks.add(mask)

func strokeOutset(style: StrokeStyle): float64 =
  let
    pen = style.pen
    extent =
      max(hypot(pen[0].float64, pen[2].float64), hypot(pen[1].float64, pen[3].float64))
    join =
      if style.join == 0:
        max(1.0, style.miterLimit.float64)
      else:
        1.0
    cap =
      if style.cap == 2:
        sqrt(2.0)
      else:
        1.0
  style.width.float64 * 0.5 * extent * max(join, cap)

proc prepared(b: DrawBuilder, item: DrawItem): DrawItem =
  assert item.kind notin {dkGroupBegin, dkGroupEnd},
    "use the group builder for group markers"
  requireFinite([item.alpha], "an alpha")
  result = item
  var bounds = item.box
  if item.kind in {dkFill, dkStroke}:
    bounds = b.list.box(PathId(item.data))
    if item.kind == dkStroke:
      bounds = bounds.grown(strokeOutset(b.list.styles[item.style]))
  else:
    # NaN would vanish in the intersection below and leave the clip's bounds.
    requireFinite(bounds)
  let link = b.list.clips[item.clip.int]
  result.box = bounds.intersection(link.box)
  if item.clip != WholePage and link.kind == ckRect and
      bounds.intersection(b.clipStates[item.clip.int].bounds) == bounds:
    result.clip = link.parent

proc addPart*(b: var DrawBuilder, items: openArray[DrawItem]): Part =
  ## Store a mask or tiling cell's items separately from the page's paint order.
  b.requireRoom(b.list.partItems, items.len)
  result = Part(first: b.list.partItems.len.int32, count: items.len.int32)
  try:
    for item in items:
      b.list.partItems.add(b.prepared(item))
  except PdfValueError:
    b.list.partItems.setLen(result.first)
    raise

proc combined(b: var DrawBuilder, outer, inner: VisId): VisId =
  if outer == Always:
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
  ## Other kinds use item.box, which may be EmptyBox. A stroke with a negative width raises
  ## PdfValueError.
  ## Expand a device-space query for hairlines before picking their geometric bounds.
  var draw = b.prepared(item)
  b.requireRoom(b.list.items)
  if b.openGroups.len > 0:
    draw.box = draw.box.intersection(b.openGroups[^1].bounds)
    draw.vis = b.combined(b.openGroups[^1].vis, draw.vis)
    b.openGroups[^1].painted = b.openGroups[^1].painted.union(draw.box)
  b.list.items.add(draw)

proc beginGroup*(
    b: var DrawBuilder,
    clip = WholePage,
    vis = Always,
    alpha = 1'f32,
    blend = bmNormal,
    isolated = false,
    knockout = false,
): ClipId =
  ## Enter a group and return the starting clip for its contents.
  ## A compositing group's clip applies once to the finished group.
  ## A group that paints directly into its parent passes its clip to its contents.
  requireFinite([alpha], "an alpha")
  let composited =
    alpha != 1 or blend != bmNormal or isolated or knockout or
    b.clipStates[clip.int].hasMask
  if composited:
    b.requireRoom(b.list.items)
    b.requireRoom(b.list.groups)
  var frame = GroupFrame(
    beginAt: -1, bounds: b.list.clips[clip.int].box, painted: EmptyBox, vis: vis
  )
  if b.openGroups.len > 0:
    frame.bounds = frame.bounds.intersection(b.openGroups[^1].bounds)
    frame.vis = b.combined(b.openGroups[^1].vis, vis)
  result = clip
  if composited:
    frame.beginAt = b.list.items.len
    b.list.items.add(
      DrawItem(
        kind: dkGroupBegin,
        box: EmptyBox,
        clip: clip,
        vis: frame.vis,
        alpha: alpha,
        blend: blend,
        data: b.list.groups.len.int32,
      )
    )
    b.list.groups.add(Group(isolated: isolated, knockout: knockout))
    frame.vis = Always
    result = WholePage
  b.openGroups.add(frame)

proc endGroup*(b: var DrawBuilder) =
  ## Leave the current group, fixing its bounds and count of enclosed operations.
  if b.openGroups[^1].beginAt >= 0:
    b.requireRoom(b.list.items)
  let frame = b.openGroups.pop()
  if frame.beginAt >= 0:
    let group = b.list.items[frame.beginAt].data
    b.list.groups[group].inside = (b.list.items.len - frame.beginAt - 1).int32
    b.list.items[frame.beginAt].box = frame.painted
    b.list.items.add(DrawItem(kind: dkGroupEnd, box: EmptyBox, data: group))
  if b.openGroups.len > 0:
    b.openGroups[^1].painted = b.openGroups[^1].painted.union(frame.painted)

proc finish*(b: sink DrawBuilder): DrawList =
  ## Take the finished page after its groups are closed. A pending path is discarded.
  assert b.openGroups.len == 0, "close all groups before finishing a drawing list"
  b.dropPath()
  result = b.list
