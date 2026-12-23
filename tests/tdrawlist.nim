## Initially failed on the missing draw modules. The clip depth check, clip folding, rule checks
## and the group skipping and omission conditions are exercised separately.
## Non-finite numbers and passed limits failed while the builder stored the clip's bounds for a
## NaN box and raised PdfError for the depth. Each check in the builder was then removed alone.
import std/[assertions, importutils, random]
import nimPDFio/geometry
import nimPDFio/draw/[build, list]
from nimPDFio/limits import PdfLimitError
from nimPDFio/objects import PdfValueError

privateAccess(DrawBuilder)

const
  Page = Box(x1: 100, y1: 100)
  Near = Box(x0: 1, y0: 1, x1: 6, y1: 6)
  Far = Box(x0: 70, y0: 70, x1: 72, y1: 72)

template refused(b: DrawBuilder, error: typedesc, name: string, body: untyped) =
  ## The call must raise `error` and leave the builder as it was.
  block:
    let before = b
    var raised = false
    try:
      body
    except error:
      raised = true
    doAssert raised, name & " was not refused"
    doAssert b == before, name & " changed the builder"

template limited(b: DrawBuilder, name: string, body: untyped) =
  ## The call must pass the pool limit without storing anything.
  b.refused(PdfLimitError, name):
    try:
      body
    except PdfLimitError as err:
      doAssert err.limit == "maxPoolLen"
      raise

proc rectangle(b: var DrawBuilder, rect: Box): PathId =
  b.moveTo(Point(x: rect.x0, y: rect.y0))
  b.lineTo(Point(x: rect.x1, y: rect.y0))
  b.lineTo(Point(x: rect.x1, y: rect.y1))
  b.lineTo(Point(x: rect.x0, y: rect.y1))
  b.closePath()
  result = b.endPath()

block emptyList:
  let empty = DrawList()
  doAssert empty.items.len == 0 and empty.pathCount == 0 and empty.shown([]).len == 0
  for item in empty.pick(empty.shown([]), Page):
    doAssert false, "empty list yielded an item"
  let built = initDrawBuilder(Page).finish()
  doAssert built.items.len == 0 and built.pathCount == 0 and built.shown([]) == @[true]
  doAssert built.clips[WholePage.int].box == Page
  static:
    doAssert not compiles(
      block:
        var l: DrawList
        l.items.add(DrawItem())
    )

block geometryPools:
  var b = initDrawBuilder(Page)
  let first = b.rectangle(Near)
  b.moveTo(Point(x: 99, y: 98))
  b.closePath()
  b.dropPath()
  let emptyPath = b.endPath()
  b.moveTo(Point(x: 2, y: 3))
  b.cubicTo(Point(x: 8, y: 12), Point(x: 4, y: 5), Point(x: 5, y: 4))
  let curve = b.endPath()
  let paint = b.addPaint(Paint(kind: pkColour, rgb: [1'u8, 2, 3]))
  let style =
    b.addStyle(StrokeStyle(width: 2, pen: [2'f32, 0, 0, 1], miterLimit: 3), [2'f32, 3])
  b.addItem(DrawItem(kind: dkStroke, data: curve.int32, style: style, paint: paint))
  let clip = b.addClip(WholePage, ckRect, Near)
  b.addItem(
    DrawItem(kind: dkFill, data: first.int32, clip: clip, paint: paint, evenOdd: true)
  )
  let finalEmpty = b.endPath()
  b.moveTo(Point(x: 99))
  let l = b.finish()
  doAssert l.pathCount == 4 and l.points(emptyPath).len == 0 and
    l.verbs(emptyPath).len == 0
  doAssert l.points(finalEmpty).len == 0 and l.verbs(finalEmpty).len == 0
  doAssert l.points(first).len == 4 and l.verbs(first).len == 5,
    "drop preserves preceding path"
  doAssert l.points(curve)[2] == Point(x: 4, y: 5), "drop cuts both pools"
  doAssert l.verbs(curve)[1] == pvCubic and l.verbs(curve).len == 2
  doAssert l.box(curve) == Box(x0: 2, y0: 3, x1: 8, y1: 12), "control point bounds"
  doAssert l.items[0].box.x1 >= 14 and l.items[0].box.y1 >= 18,
    "mitre and transformed pen bounds"
  doAssert l.items[0].box.x0 == 0
  doAssert l.items[1].clip == WholePage and l.items[1].box == Near,
    "redundant rectangle on item"
  doAssert l.items[1].evenOdd and l.paints[paint].rgb == [1'u8, 2, 3]
  doAssert l.styles[style].dashCount == 2 and l.dashes == @[2'f32, 3]

block layerRules:
  var b = initDrawBuilder(Page)
  let
    a = b.addRule(voLayer, layer = LayerId(0))
    c = b.addRule(voLayer, layer = LayerId(1))
    either = b.addRule(voAny, [a, c])
    both = b.addRule(voAll, [a, c])
    notBoth = b.addRule(voNot, [both])
    exclusive = b.addRule(voAll, [either, notBoth], layer = LayerId(1))
    allEmpty = b.addRule(voAll)
    anyEmpty = b.addRule(voAny)
  doAssertRaises ValueError:
    discard b.addRule(voAny, [a, VisId(anyEmpty.int32 + 1)])
  doAssertRaises ValueError:
    discard b.addRule(voAll, [VisId(-1)])
  doAssertRaises ValueError:
    discard b.addRule(voNot)
  doAssertRaises ValueError:
    discard b.addRule(voNot, [a, c])
  let next = b.addRule(voNot, [exclusive])
  let l = b.finish()
  doAssert next.int == anyEmpty.int + 1 and l.ruleArgs.len == 8,
    "rejected rules leave pools unchanged"
  doAssert l.rules[exclusive.int].layer == LayerId(1)
  for first in [false, true]:
    for second in [false, true]:
      let on = l.shown([first, second])
      doAssert on[Always.int] and on[allEmpty.int] and not on[anyEmpty.int]
      doAssert on[a.int] == first and on[c.int] == second
      doAssert on[either.int] == (first or second) and on[both.int] == (
        first and second
      )
      doAssert on[notBoth.int] == not (first and second)
      doAssert on[exclusive.int] == (first xor second)
      doAssert on[next.int] == (first == second)
  doAssert l.shown([true])[c.int] == false, "missing layer is off"

block clipLinks:
  var b = initDrawBuilder(Page, maxClipDepth = 3)
  let path = b.rectangle(Page)
  let outer = b.addPathClip(WholePage, path, evenOdd = true)
  let largeRect = b.addClip(outer, ckRect, Box(x1: 8, y1: 8))
  let folded = b.addClip(largeRect, ckRect, Near)
  let child = b.addPathClip(folded, path)
  var rejected = false
  try:
    discard b.addPathClip(child, path)
  except PdfLimitError as err:
    rejected = true
    doAssert err.limit == "maxClipDepth"
  doAssert rejected, "depth limit did not reject the fourth link"
  let hidden = b.addRule(voLayer, layer = LayerId(0))
  b.addItem(DrawItem(kind: dkFill, vis: hidden, data: path.int32))
  b.addItem(DrawItem(kind: dkFill, clip: folded, data: path.int32))
  let l = b.finish()
  doAssert l.clips.len == child.int + 1, "limit failure leaves the clip pool intact"
  doAssert l.clips[outer.int].evenOdd and l.clips[outer.int].data == path.int32
  doAssert l.clips[folded.int].parent == outer, "adjacent rectangles fold"
  doAssert l.clips[folded.int].kind == ckRect and l.clips[folded.int].data == -1
  doAssert l.clips[folded.int].box == Near
  var picked = 0
  for item in l.pick(l.shown([false]), Near):
    doAssert item.box == Near and item.clip == folded,
      "clip from hidden layer still applies"
    inc picked
  doAssert picked == 1

block masksAndSharedGlyphs:
  var b = initDrawBuilder(Page)
  let shape = b.rectangle(Near)
  let part = b.addPart([DrawItem(kind: dkFill, data: shape.int32)])
  let mask = b.addMask(Mask(content: part, luminosity: true))
  let masked = b.addClip(WholePage, ckMask, Near, mask)
  let wide = Box(x0: 1, y0: 1, x1: 90, y1: 90)
  let rect = b.addClip(masked, ckRect, wide)
  let folded = b.addClip(rect, ckRect, Box(x1: 80, y1: 85))
  let inner = b.addPathClip(folded, shape)
  let unmasked = b.removeMask(folded, masked)
  let unmaskedInner = b.removeMask(inner, masked)
  doAssert b.removeMask(unmasked, masked) == unmasked, "absent mask leaves chain alone"
  let run = b.addGlyphRun(
    [Glyph(outline: shape, x: 3), Glyph(outline: shape, x: 5)], [10'f32, 0, 0, 10]
  )
  let image = b.addImage(ImagePlace(image: 2, m: IdentityMatrix))
  b.addItem(DrawItem(kind: dkImage, data: image, box: Far, clip: unmasked))
  b.addItem(DrawItem(kind: dkGlyphs, data: run, box: Near))
  let l = b.finish()
  doAssert l.pathCount == 1 and l.runs[run].count == 2
  doAssert l.glyphs[0].outline == l.glyphs[1].outline and
    l.verbs(l.glyphs[1].outline).len == 5
  doAssert l.glyphs[1].x == 5 and l.runs[run].m[0] == 10
  doAssert l.images[image].image == 2 and l.items[0].box == Far
  doAssert l.partItems.len == 1 and l.masks[mask].content == part and
    l.masks[mask].luminosity
  doAssert l.clips[folded.int].parent == masked and l.clips[folded.int].box == Near
  doAssert l.clips[unmasked.int].parent == WholePage
  doAssert l.clips[unmasked.int].box == Box(x0: 1, y0: 1, x1: 80, y1: 85),
    "removing a mask restores the original rectangle bounds"
  doAssert l.clips[l.clips[unmaskedInner.int].parent.int].box ==
    l.clips[unmasked.int].box
  var picked = 0
  for item in l.pick(l.shown([]), Page):
    inc picked
  doAssert picked == 2, "mask items cannot enter page paint order"

block groupTransitions:
  var b = initDrawBuilder(Page)
  let clip = b.addClip(WholePage, ckRect, Near)
  let hidden = b.addRule(voLayer, layer = LayerId(0))
  let direct = b.beginGroup(clip, hidden)
  doAssert direct == clip, "plain group passes its clip through"
  b.addItem(DrawItem(kind: dkShading, box: Page, clip: direct))
  b.endGroup()
  let inner = b.beginGroup(clip, isolated = true)
  doAssert inner == WholePage, "composited group restarts clip chains"
  b.addItem(DrawItem(kind: dkShading, box: Page, clip: inner, data: 4))
  b.endGroup()
  let mask = b.addClip(clip, ckMask, Near)
  let afterMask = b.addClip(mask, ckRect, Near)
  doAssert b.beginGroup(afterMask) == WholePage, "mask ancestor needs compositing"
  b.addItem(DrawItem(kind: dkShading, box: Page))
  b.endGroup()
  for reason in 0 .. 2:
    let
      alpha = if reason == 0: 0.5'f32 else: 1'f32
      blend = if reason == 1: bmMultiply else: bmNormal
      knockout = reason == 2
    discard b.beginGroup(alpha = alpha, blend = blend, knockout = knockout)
    b.addItem(DrawItem(kind: dkShading, box: Near))
    b.endGroup()
  let l = b.finish()
  doAssert l.groups.len == 5 and l.items[0].kind == dkShading,
    "only compositing groups have brackets"
  doAssert l.items[0].box == Near and not l.shown([false])[l.items[0].vis.int]
  doAssert l.items[1].clip == clip and l.items[1].box == Near and
    l.items[1].kind == dkGroupBegin
  doAssert l.items[2].clip == WholePage and l.items[2].box == Near,
    "child bounds include outer clip"
  doAssert l.items[3].kind == dkGroupEnd and l.groups[0].inside == 1
  doAssert l.groups[0].isolated and l.groups[^1].knockout

block rejectedOperations:
  var b = initDrawBuilder(Page)
  let valid = b.rectangle(Near)
  let narrow = b.addStyle(StrokeStyle(width: -1))
  b.refused(PdfValueError, "a part with a negative stroke width"):
    discard b.addPart(
      [
        DrawItem(kind: dkFill, data: valid.int32),
        DrawItem(kind: dkStroke, data: valid.int32, style: narrow),
      ]
    )
  let part = b.addPart([DrawItem(kind: dkFill, data: valid.int32)])
  let l = b.finish()
  doAssert part.first == 0 and l.partItems.len == 1,
    "failed parts roll back their items"
  when compileOption("assertions"):
    var direct = initDrawBuilder(Page)
    doAssertRaises AssertionDefect:
      direct.addItem(DrawItem(kind: dkGroupBegin))
    var unclosed = initDrawBuilder(Page)
    discard unclosed.beginGroup(isolated = true)
    doAssertRaises AssertionDefect:
      discard unclosed.finish()

block nonFiniteNumbers:
  const Paintable = {dkImage, dkGlyphs, dkShading}
  for bad in [NaN.float32, Inf.float32, -Inf.float32]:
    doAssertRaises PdfValueError:
      discard initDrawBuilder(Box(x1: bad, y1: 100))
    var b = initDrawBuilder(Page)
    let path = b.rectangle(Near)
    let layer = b.addRule(voLayer, layer = LayerId(0))
    discard b.beginGroup(vis = b.addRule(voNot, [layer]))
    b.moveTo(Point(x: 1, y: 1)) # A pending path, which a refusal must not touch.

    let good = Point(x: 2, y: 2)
    for p in [Point(x: bad), Point(y: bad)]:
      b.refused(PdfValueError, "a move"):
        b.moveTo(p)
      b.refused(PdfValueError, "a line"):
        b.lineTo(p)
      b.refused(PdfValueError, "a first control point"):
        b.cubicTo(p, good, good)
      b.refused(PdfValueError, "a second control point"):
        b.cubicTo(good, p, good)
      b.refused(PdfValueError, "a curve's end"):
        b.cubicTo(good, good, p)
      b.refused(PdfValueError, "a glyph origin"):
        discard b.addGlyphRun(
          [Glyph(outline: path), Glyph(outline: path, x: p.x, y: p.y)], [1'f32, 0, 0, 1]
        )

    let allBad = Box(x0: bad, y0: bad, x1: bad, y1: bad)
    for bounds in [
      allBad,
      Box(x0: bad, x1: 1, y1: 1),
      Box(y0: bad, x1: 1, y1: 1),
      Box(x1: bad, y1: 1),
      Box(x1: 1, y1: bad),
    ]:
      for kind in ClipKind:
        b.refused(PdfValueError, "a clip box"):
          discard b.addClip(WholePage, kind, bounds)
      for kind in Paintable:
        let item = DrawItem(kind: kind, box: bounds, vis: layer)
        b.refused(PdfValueError, "an item box"):
          b.addItem(item)
        b.refused(PdfValueError, "a part item box"):
          discard b.addPart([DrawItem(kind: dkFill, data: path.int32), item])

    for style in [
      StrokeStyle(width: bad),
      StrokeStyle(width: 1, miterLimit: bad),
      StrokeStyle(width: 1, dashPhase: bad),
      StrokeStyle(width: 1, pen: [1'f32, 0, 0, bad]),
    ]:
      b.refused(PdfValueError, "a stroke style"):
        discard b.addStyle(style)
    b.refused(PdfValueError, "a dash length"):
      discard b.addStyle(StrokeStyle(width: 1), [1'f32, bad])
    b.refused(PdfValueError, "a glyph transform"):
      discard b.addGlyphRun([Glyph(outline: path)], [1'f32, 0, bad, 1])
    b.refused(PdfValueError, "an image transform"):
      discard b.addImage(ImagePlace(m: [1.0, 0, 0, 1, 0, bad.float64]))
    b.refused(PdfValueError, "a group alpha"):
      discard b.beginGroup(alpha = bad)
    for item in [
      DrawItem(kind: dkFill, data: path.int32, alpha: bad),
      DrawItem(kind: dkShading, box: Near, alpha: bad),
    ]:
      b.refused(PdfValueError, "an item alpha"):
        b.addItem(item)
      b.refused(PdfValueError, "a part item alpha"):
        discard b.addPart([item])

    b.addItem(DrawItem(kind: dkFill, data: path.int32))
    b.endGroup()
    let l = b.finish()
    doAssert l.items.len == 1 and l.items[0].box == Near, "building goes on"

block finiteExtremes:
  const Most = 3.4028234663852886e38'f32 # The largest finite float32.
  var b = initDrawBuilder(Page)
  b.moveTo(Point(x: -Most, y: -Most))
  b.lineTo(Point(x: Most, y: Most))
  let path = b.endPath()
  let style = b.addStyle(StrokeStyle(width: Most, miterLimit: Most))
  b.addItem(DrawItem(kind: dkStroke, data: path.int32, style: style))
  b.addItem(DrawItem(kind: dkImage, box: Box(x0: -Most, y0: -Most, x1: Most, y1: Most)))
  b.addItem(DrawItem(kind: dkGlyphs, box: EmptyBox))
  let nothing = b.addPathClip(WholePage, b.endPath())
  b.addItem(DrawItem(kind: dkShading, box: Page, clip: nothing))
  let l = b.finish()
  doAssert l.items[0].box == Page and l.items[1].box == Page, "finite boxes are cut"
  doAssert l.items[2].box.isEmpty and l.items[3].box.isEmpty,
    "an empty box and an empty clip are accepted"

block poolLimits:
  privateAccess(DrawList)
  doAssert initDrawBuilder(Page).maxPoolLen == int32.high
  var b = initDrawBuilder(Page)
  let path = b.rectangle(Near)
  let layer = b.addRule(voLayer, layer = LayerId(0))
  let mask = b.addClip(WholePage, ckMask, Near)
  let chain = b.addPathClip(b.addPathClip(mask, path), path)

  template atAndPast(name: string, room: int, call: untyped) =
    ## With exactly `room` entries allowed the call passes. With one fewer it is refused.
    block:
      var kept = b
      kept.maxPoolLen = room
      template d(): var DrawBuilder {.inject.} =
        kept

      call
      kept = b
      kept.maxPoolLen = room - 1
      kept.limited(name):
        call

  let p = Point(x: 1, y: 1)
  # One pool at a time decides: the others are shorter than the room given.
  atAndPast("a close", 6):
    d.closePath()
  atAndPast("a move", 6):
    d.moveTo(p)
  atAndPast("a line", 6):
    d.lineTo(p)
  atAndPast("a curve", 7):
    d.cubicTo(p, p, p)
  block oneLongPool:
    let base = b
    for i in 1 .. 4:
      b.closePath() # Now 9 verbs and 4 points.
    atAndPast("a curve's verb", 10):
      d.cubicTo(p, p, p)
    b = base
    b.cubicTo(p, p, p) # Now 6 verbs and 7 points.
    atAndPast("a move's point", 8):
      d.moveTo(p)
    atAndPast("a line's point", 8):
      d.lineTo(p)
    b = base
  atAndPast("a path", 3):
    discard d.endPath()
  atAndPast("a rule", 3):
    discard d.addRule(voAny)
  atAndPast("rule arguments", 4):
    discard d.addRule(voAny, [layer, layer, layer, layer])
  atAndPast("a clip", 5):
    discard d.addPathClip(chain, path)
  atAndPast("a chain without its mask", 6):
    discard d.removeMask(chain, mask)
  atAndPast("a paint", 1):
    discard d.addPaint(Paint())
  atAndPast("a style", 1):
    discard d.addStyle(StrokeStyle())
  atAndPast("dashes", 2):
    discard d.addStyle(StrokeStyle(), [1'f32, 2])
  atAndPast("a glyph run", 1):
    discard d.addGlyphRun([], [1'f32, 0, 0, 1])
  atAndPast("glyphs", 2):
    discard d.addGlyphRun([Glyph(), Glyph()], [1'f32, 0, 0, 1])
  atAndPast("an image", 1):
    discard d.addImage(ImagePlace())
  atAndPast("a mask", 1):
    discard d.addMask(Mask())
  let shading = DrawItem(kind: dkShading, box: Near)
  atAndPast("part items", 2):
    discard d.addPart([shading, shading])
  atAndPast("an item", 1):
    d.addItem(shading)

  # The groups' pool is the longer one only when items were left out of the page.
  b.list.groups.setLen(3)
  atAndPast("a group", 4):
    discard d.beginGroup(isolated = true)
  b.list.groups.setLen(0)
  b.addItem(shading)
  atAndPast("a group's begin marker", 2):
    discard d.beginGroup(isolated = true)
  discard b.beginGroup(isolated = true)
  atAndPast("a group's end marker", 3):
    d.endGroup()

  # Within a layered group an item also needs a rule. Neither may be stored alone.
  let other = b.addRule(voLayer, layer = LayerId(1))
  discard b.beginGroup(vis = layer)
  var full = b
  full.maxPoolLen = b.list.rules.len
  full.limited("an item's combined rule"):
    full.addItem(DrawItem(kind: dkShading, box: Near, vis: other))
  b.addItem(shading)
  for i in 0 .. b.list.rules.len:
    b.addItem(shading)
  full = b
  full.maxPoolLen = b.list.items.len
  full.limited("an item with a combined rule"):
    full.addItem(DrawItem(kind: dkShading, box: Near, vis: other))
  full.limited("a group with a combined rule"):
    discard full.beginGroup(vis = other, isolated = true)

type Node = object
  id: int32
  vis: VisId
  bounds: Box
  group: bool
  children: seq[Node]

proc tree(rng: var Rand, nextId: var int32, depth: int): Node =
  result = Node(
    id: nextId, vis: VisId(rng.rand(1)), bounds: if rng.rand(1) == 0: Near else: Far
  )
  inc nextId
  if depth < 5 and rng.rand(2) == 0:
    result.group = true
    for i in 0 ..< rng.rand(1 .. 4):
      result.children.add(tree(rng, nextId, depth + 1))

proc emit(b: var DrawBuilder, node: Node) =
  if node.group:
    let clip = b.addClip(WholePage, ckRect, node.bounds)
    discard b.beginGroup(clip, node.vis, isolated = true)
    for child in node.children:
      b.emit(child)
    b.endGroup()
  else:
    b.addItem(DrawItem(kind: dkShading, vis: node.vis, box: node.bounds, data: node.id))

func coverage(node: Node, limit: Box): Box =
  let cut = node.bounds.intersection(limit)
  result = cut
  if node.group:
    result = EmptyBox
    for child in node.children:
      result = result.union(coverage(child, cut))

proc reference(node: Node, limit, rect: Box, layerOn: bool, events: var seq[int32]) =
  if (node.vis == Always or layerOn) and coverage(node, limit).touches(rect):
    if node.group:
      events.add(-1)
      for child in node.children:
        reference(child, node.bounds.intersection(limit), rect, layerOn, events)
      events.add(-2)
    else:
      events.add(node.id)

block randomGroups:
  var rng = initRand(5)
  for round in 0 ..< 2_000:
    var b = initDrawBuilder(Page)
    discard b.addRule(voLayer, layer = LayerId(0))
    let on = rng.rand(1) == 0
    let rect = if rng.rand(1) == 0: Near else: Far
    var nextId = 0'i32
    var expected: seq[int32] = @[]
    for i in 0 ..< rng.rand(1 .. 4):
      let node = tree(rng, nextId, 0)
      b.emit(node)
      reference(node, Page, rect, on, expected)
    let l = b.finish()
    var actual: seq[int32] = @[]
    for item in l.pick(l.shown([on]), rect):
      case item.kind
      of dkGroupBegin:
        actual.add(-1)
      of dkGroupEnd:
        actual.add(-2)
      else:
        actual.add(item.data)
    doAssert actual == expected, "group skipping differs from a recursive walk"

type Tile = array[64, uint8]

proc paint(tile: var Tile, l: DrawList, item: DrawItem) =
  for y in 0 ..< 8:
    for x in 0 ..< 8:
      let p = Point(x: x.float32 + 1.5, y: y.float32 + 1.5)
      let sample = box([p])
      if l.box(PathId(item.data)).touches(sample) and
          l.clips[item.clip.int].box.touches(sample):
        tile[y * 8 + x] = l.paints[item.paint].rgb[0]

block skippablePaint:
  var b = initDrawBuilder(Page)
  let red = b.addPaint(Paint(rgb: [71'u8, 0, 0]))
  let blue = b.addPaint(Paint(rgb: [89'u8, 0, 0]))
  let hidden = b.addRule(voLayer, layer = LayerId(0))
  let back = b.rectangle(Near)
  let outside = b.rectangle(Far)
  let front = b.rectangle(Page)
  let clip = b.addClip(WholePage, ckRect, Box(x0: 4, y0: 4, x1: 12, y1: 12))
  b.addItem(DrawItem(kind: dkFill, data: back.int32, paint: red))
  b.addItem(DrawItem(kind: dkFill, data: front.int32, paint: red, vis: hidden))
  b.addItem(DrawItem(kind: dkFill, data: outside.int32, paint: red))
  b.addItem(DrawItem(kind: dkFill, data: front.int32, paint: blue, clip: clip))
  let l = b.finish()
  let on = l.shown([false])
  var full, picked: Tile
  for item in l.items:
    if on[item.vis.int]:
      full.paint(l, item)
  var count = 0
  for item in l.pick(on, Box(x0: 1, y0: 1, x1: 9, y1: 9)):
    picked.paint(l, item)
    inc count
  doAssert count == 2 and full == picked, "picking preserves tile bytes and paint order"
  doAssert picked[0] == 71 and picked[^1] == 89
