## Initially failed on the missing draw modules. The clip depth check, clip folding, rule checks
## and the group skipping and omission conditions are exercised separately.
## groupsThatKnockOut: a plain group right in one that knocks out was left out.
## Non-finite numbers and passed limits failed while the builder stored the clip's bounds for a
## NaN box and raised PdfError for the depth. Each check in the builder was then removed alone.
## Before validation moved into addStyle, a negative width with a zero pen was stored.
## Pool limit failures were checked with the capacity guard removed from append.
## The text blocks failed before the list had fonts and glyph infos. Each check of addGlyphInfo
## and addGlyphRun was then removed alone, and each bound of a part and of an index.
import std/[assertions, importutils, options, random]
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

template limited(name: string, body: untyped) =
  block:
    var raised = false
    try:
      body
    except PdfLimitError as err:
      doAssert err.limit == "maxPoolLen", name & " reported the wrong limit"
      raised = true
    doAssert raised, name & " exceeded maxPoolLen without a PdfLimitError"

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

block pendingRectangle:
  # `tdrawclips` has the shapes. Without the count of the verbs, the last one is read
  # past the end of a path with fewer verbs than points.
  var b = initDrawBuilder(Page)
  doAssert b.pendingRect.isNone, "an empty path"
  let p = Point(x: 1, y: 1)
  b.cubicTo(p, p, p)
  b.lineTo(p)
  doAssert b.pendingRect.isNone, "a path that starts with a curve"
  b.dropPath()
  discard b.rectangle(Near)
  doAssert b.pendingRect.isNone, "a rectangle that is committed"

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
  let font = b.addFont(DrawFont())
  let info = b.addGlyphInfo(GlyphInfo(outline: shape.int32))
  let run = b.addGlyphRun(
    [Glyph(info: info, x: 3), Glyph(info: info, x: 5)],
    GlyphRun(font: font, stroke: -1, m: [10'f32, 0, 0, 10]),
  )
  let image = b.addImage(ImagePlace(image: 2, m: IdentityMatrix))
  b.addItem(DrawItem(kind: dkImage, data: image, box: Far, clip: unmasked))
  b.addItem(DrawItem(kind: dkGlyphs, data: run, box: Near))
  let l = b.finish()
  doAssert l.pathCount == 1 and l.runs[run].count == 2
  doAssert l.glyphs[0].info == info and l.glyphs[1].info == info
  doAssert l.verbs(PathId(l.glyphInfo[info].outline)).len == 5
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

block textRoundTrip:
  # "A A": a code with a shape and a blank with an empty path. A third code has no shape.
  var b = initDrawBuilder(Page)
  let
    shape = b.rectangle(Near)
    blank = b.endPath()
    font = b.addFont(
      DrawFont(
        name: "ABCDEF+Sans", kind: ftTrueType, missing: {fpWidths}, embedded: true
      )
    )
    letter = b.addGlyphInfo(
      GlyphInfo(
        code: CmapCode(value: 0x41, size: 1, valid: true),
        facts: SimpleCode(
          text: CodeText(text: "A", source: tsEncoding),
          glyph: CodeGlyph(number: 3, status: gsFound),
          width: 0.6,
        ),
        outline: shape.int32,
      )
    )
    space = b.addGlyphInfo(
      GlyphInfo(
        code: CmapCode(value: 0x20, size: 1, valid: true),
        facts: SimpleCode(text: CodeText(text: " ", source: tsToUnicode), width: 0.25),
        outline: blank.int32,
      )
    )
    shapeless = b.addGlyphInfo(
      GlyphInfo(vertical: VerticalMetrics(advance: -1, originX: 0.3, originY: 0.9))
    )
    paint = b.addPaint(Paint())
    empty = b.addGlyphRun([], GlyphRun(font: font))
  discard b.addGlyphRun([Glyph(info: shapeless)], GlyphRun(font: font, stroke: -1))
  let run = b.addGlyphRun(
    [
      Glyph(info: letter, x: 10, y: 5),
      Glyph(info: space, x: 16, y: 5),
      Glyph(info: letter, x: 18.5, y: 5),
    ],
    GlyphRun(
      first: 77,
      count: 88,
      font: font,
      stroke: paint,
      m: [10'f32, 0, 1, 10],
      right: Point(x: 10, y: 2),
      strokeAlpha: 0.5,
      mode: 3,
    ),
  )
  b.addItem(DrawItem(kind: dkGlyphs, data: run, box: Near))
  let l = b.finish()
  doAssert l.items[0].data == run and l.items[0].box == Near
  let got = l.runs[run]
  doAssert got ==
    GlyphRun(
      first: 1,
      count: 3,
      font: font,
      stroke: paint,
      m: [10'f32, 0, 1, 10],
      right: Point(x: 10, y: 2),
      strokeAlpha: 0.5,
      mode: 3,
    ), "a run keeps all but first and count: " & $got
  doAssert l.runs[empty].count == 0 and l.runs[empty].stroke == -1
  var
    text = ""
    pens: seq[float32] = @[]
  for i in got.first ..< got.first + got.count:
    text.add l.glyphInfo[l.glyphs[i].info].facts.text.text
    pens.add l.glyphs[i].x
  doAssert text == "A A" and pens == @[10'f32, 16, 18.5]
  doAssert l.fonts[got.font] ==
    DrawFont(name: "ABCDEF+Sans", kind: ftTrueType, missing: {fpWidths}, embedded: true)
  doAssert l.verbs(PathId(l.glyphInfo[letter].outline)).len == 5
  doAssert l.verbs(PathId(l.glyphInfo[space].outline)).len == 0
  doAssert l.glyphInfo[shapeless].outline == -1, "a code without a shape"
  doAssert l.glyphInfo[shapeless].vertical.originY == 0.9
  doAssert l.glyphInfo[letter].code.value == 0x41 and
    l.glyphInfo[letter].facts.glyph.number == 3

block glyphSize:
  # A page can hold hundreds of thousands of placements.
  doAssert sizeof(Glyph) == 12

block missingGlyphReferences:
  var b = initDrawBuilder(Page)
  let
    path = b.rectangle(Near)
    font = b.addFont(DrawFont(name: "Sans"))
    paint = b.addPaint(Paint())
    part = b.addPart([DrawItem(kind: dkFill, data: path.int32)])
    info = b.addGlyphInfo(GlyphInfo(outline: path.int32, part: part))
  b.moveTo(Point(x: 1, y: 1)) # A pending path is not yet an outline.

  for outline in [-2'i32, path.int32 + 1, int32.high, int32.low]:
    b.refused(PdfValueError, "outline " & $outline):
      discard b.addGlyphInfo(GlyphInfo(outline: outline))
  for missing in [
    Part(first: -1, count: 1),
    Part(first: 1, count: -1),
    Part(count: 2),
    Part(first: 1, count: 1),
    Part(first: 2),
    Part(first: int32.high, count: int32.high),
  ]:
    b.refused(PdfValueError, $missing):
      discard b.addGlyphInfo(GlyphInfo(part: missing))
  for index in [-1'i32, 1, int32.high]:
    b.refused(PdfValueError, "font " & $index):
      discard b.addGlyphRun([], GlyphRun(font: index, stroke: -1))
    b.refused(PdfValueError, "glyph info " & $index):
      discard b.addGlyphRun(
        [Glyph(info: info), Glyph(info: index)], GlyphRun(font: font, stroke: -1)
      )
  for index in [-2'i32, 1, int32.high]:
    b.refused(PdfValueError, "stroke paint " & $index):
      discard b.addGlyphRun([], GlyphRun(font: font, stroke: index))

  discard b.addGlyphRun([Glyph(info: info)], GlyphRun(font: font, stroke: paint))
  let l = b.finish()
  doAssert l.runs.len == 1 and l.glyphs.len == 1 and l.glyphInfo.len == 1
  doAssert l.glyphInfo[info].part == part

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

block groupsThatKnockOut:
  # A plain group is kept right inside one with `knockout`, where it is one thing to knock
  # out with, and nowhere else.
  var b = initDrawBuilder(Page)
  let clip = b.addClip(WholePage, ckRect, Near)
  discard b.beginGroup(knockout = true, alphaIsShape = true)
  doAssert b.beginGroup(clip) == WholePage, "it cuts the finished group"
  doAssert b.beginGroup(clip) == clip, "one within that one is left out"
  b.addItem(DrawItem(kind: dkShading, box: Page))
  b.endGroup()
  b.endGroup()
  doAssert b.beginGroup() == WholePage # After another one, too.
  b.endGroup()
  b.endGroup()
  doAssert b.beginGroup(clip) == clip
  b.endGroup()
  let l = b.finish()
  doAssert l.groups.len == 3 and l.groups[0].knockout and not l.groups[1].knockout
  doAssert l.items[0].alphaIsShape and not l.items[1].alphaIsShape
  doAssert sizeof(DrawItem) == 44, "the flag takes no room of its own"

block rejectedOperations:
  var b = initDrawBuilder(Page)
  let valid = b.rectangle(Near)
  b.refused(PdfValueError, "a part with a non-finite item box"):
    discard b.addPart(
      [
        DrawItem(kind: dkFill, data: valid.int32),
        DrawItem(kind: dkShading, box: Box(x1: NaN)),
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
    let font = b.addFont(DrawFont())
    let info = b.addGlyphInfo(GlyphInfo(outline: path.int32))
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
          [Glyph(info: info), Glyph(info: info, x: p.x, y: p.y)],
          GlyphRun(font: font, stroke: -1),
        )
      b.refused(PdfValueError, "a text direction"):
        discard b.addGlyphRun([], GlyphRun(font: font, stroke: -1, right: p))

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
    for i in 0 .. 3:
      var m = [1'f32, 0, 0, 1]
      m[i] = bad
      b.refused(PdfValueError, "element " & $i & " of a glyph transform"):
        discard b.addGlyphRun([Glyph(info: info)], GlyphRun(font: font, m: m))
    b.refused(PdfValueError, "a stroke alpha"):
      discard b.addGlyphRun([], GlyphRun(font: font, stroke: -1, strokeAlpha: bad))
    b.refused(PdfValueError, "a glyph width"):
      discard b.addGlyphInfo(GlyphInfo(facts: SimpleCode(width: bad)))
    for vertical in [
      VerticalMetrics(advance: bad),
      VerticalMetrics(originX: bad),
      VerticalMetrics(originY: bad),
    ]:
      b.refused(PdfValueError, "a vertical glyph measure"):
        discard b.addGlyphInfo(GlyphInfo(vertical: vertical))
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
  discard initDrawBuilder(EmptyBox)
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

block negativeStrokeWidth:
  var b = initDrawBuilder(Page)
  for pen in [[0'f32, 0, 0, 0], [1'f32, 0, 0, 1]]:
    b.refused(PdfValueError, "a negative stroke width"):
      discard b.addStyle(StrokeStyle(width: -1, pen: pen), [1'f32])

block poolLimits:
  privateAccess(DrawList)
  doAssert initDrawBuilder(Page).maxPoolLen == int32.high

  type Pool = enum
    verbs
    points
    spans
    rules
    ruleArgs
    clips
    paints
    styles
    dashes
    fonts
    glyphInfo
    runs
    glyphs
    images
    masks
    partItems
    items
    groups

  template atAndPast(name: string, room: int, body: untyped) =
    block:
      var b {.inject.} = initDrawBuilder(Page, maxPoolLen = room)
      body
    block:
      var b {.inject.} = initDrawBuilder(Page, maxPoolLen = room - 1)
      limited(name):
        body

  let
    p = Point(x: 1, y: 1)
    unstroked = GlyphRun(stroke: -1)
    shading = DrawItem(kind: dkShading, box: Near)
  proc fillPool(b: var DrawBuilder, pool: Pool) =
    case pool
    of verbs:
      b.closePath()
      b.closePath()
    of points:
      b.cubicTo(p, p, p)
    of spans:
      discard b.endPath()
    of rules:
      discard b.addRule(voLayer, layer = LayerId(0))
    of ruleArgs:
      discard b.addRule(voAny, [Always, Always])
    of clips:
      discard b.addClip(WholePage, ckRect, Near)
    of paints:
      discard b.addPaint(Paint())
      discard b.addPaint(Paint())
    of styles:
      discard b.addStyle(StrokeStyle())
      discard b.addStyle(StrokeStyle())
    of dashes:
      discard b.addStyle(StrokeStyle(), [1'f32, 2])
    of fonts:
      discard b.addFont(DrawFont())
      discard b.addFont(DrawFont())
    of glyphInfo:
      discard b.addGlyphInfo(GlyphInfo())
      discard b.addGlyphInfo(GlyphInfo())
    of runs:
      # The font is seeded, so that only the pool under test can be full.
      b.list.fonts.setLen(1)
      discard b.addGlyphRun([], unstroked)
      discard b.addGlyphRun([], unstroked)
    of glyphs:
      b.list.fonts.setLen(1)
      b.list.glyphInfo.setLen(1)
      discard b.addGlyphRun([Glyph(), Glyph()], unstroked)
    of images:
      discard b.addImage(ImagePlace())
      discard b.addImage(ImagePlace())
    of masks:
      discard b.addMask(Mask())
      discard b.addMask(Mask())
    of partItems:
      discard b.addPart([shading, shading])
    of items:
      b.addItem(shading)
      b.addItem(shading)
    of groups:
      # A real group already has an item marker. Seed only the group pool to isolate it.
      b.list.groups.setLen(1)
      discard b.beginGroup(isolated = true)

  for pool in Pool:
    let room = if pool == points: 3 else: 2
    atAndPast($pool, room):
      b.fillPool(pool)

  atAndPast("a group's begin marker", 2):
    b.addItem(shading)
    discard b.beginGroup(isolated = true)
  atAndPast("a group's end marker", 2):
    discard b.beginGroup(isolated = true)
    b.endGroup()
  atAndPast("a move's point", 4):
    b.cubicTo(p, p, p)
    b.moveTo(p)
  atAndPast("a line's point", 4):
    b.cubicTo(p, p, p)
    b.lineTo(p)
  atAndPast("a path clip", 3):
    let path = b.endPath()
    let parent = b.addPathClip(WholePage, path)
    discard b.addPathClip(parent, path)
  atAndPast("a reconstructed clip", 4):
    let path = b.endPath()
    let mask = b.addClip(WholePage, ckMask, Near)
    let clip = b.addPathClip(mask, path)
    discard b.removeMask(clip, mask)
  atAndPast("an item's combined rule", 4):
    let outer = b.addRule(voLayer, layer = LayerId(0))
    let inner = b.addRule(voLayer, layer = LayerId(1))
    discard b.beginGroup(vis = outer)
    b.addItem(DrawItem(kind: dkShading, box: Near, vis: inner))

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
