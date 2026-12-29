## A page in paint order. Each item carries its paint, bounds, clip and visibility.
## Only a group spans multiple items. Paths and glyph outlines share geometry pools.
## Text is kept as runs of placed glyphs, with the meaning of each code beside its shape.

include ../buildmode

import std/math
import ../[geometry, layerid, limits]
import ../fonts/codes
from ../fonts/cmap import CmapCode
from ../objects import PdfRef
export layerid, codes, CmapCode

type
  VisId* = distinct int32 ## Index into a drawing list's visibility rules.
  ClipId* = distinct int32 ## Index of the innermost link in a clip chain.
  PathId* = distinct int32 ## Index into the shared path geometry.

  VisOp* = enum
    ## The operations that combine layer switches.
    voAlways
    voLayer
    voAll
    voAny
    voNot

  VisRule* = object ## A visibility rule with a range of earlier rule IDs in `ruleArgs`.
    op*: VisOp
    layer*: LayerId ## The innermost layer, or NoLayer.
    first*, count*: int32

  ClipKind* = enum
    ## The shape of a clip or soft mask. For ckRect, the box is the shape.
    ckRect
    ckPath
    ckText
    ckMask

  ClipLink* = object
    ## A clip or mask combined with its parent. The box is already cut to the parent's bounds.
    parent*: ClipId
    kind*: ClipKind
    evenOdd*: bool
    data*: int32 ## Path, glyph run or mask index, according to kind.
    box*: Box

  PaintKind* = enum
    ## The source of the colour for a painted item.
    pkColour
    pkTiling
    pkShading

  Paint* = object ## A colour, tiling pattern or shading.
    kind*: PaintKind
    rgb*: array[3, uint8] ## Also the base colour of an uncoloured pattern.
    data*: int32 ## Tiling or shading index.

  StrokeStyle* = object
    ## A stroke's pen and line shape, with a range of entries in `dashes`.
    width*: float32 ## Page points. Zero is a device hairline.
    pen*: array[4, float32] = [1'f32, 0, 0, 1]
      ## Linear transform of the pen in PDF order.
    miterLimit*: float32 = 10
    cap*, join*: uint8 ## PDF line cap and line join codes.
    dashFirst*, dashCount*: int32
    dashPhase*: float32

  Part* = object
    ## A range of `partItems` for a mask, one cell of a tiling pattern or a Type 3 glyph.
    first*, count*: int32

  Mask* = object
    ## A soft mask whose coverage comes from its content's luminosity or alpha.
    content*: Part
    luminosity*: bool
    backdrop*: uint8 ## Luminosity of the backdrop, including outside the form's box.
    transfer*: seq[byte] ## Output for each byte, or empty for the identity.

  Group* = object
    ## A compositing group and the number of items between its begin and end markers.
    inside*: int32
    isolated*: bool
    knockout*: bool
      ## Each item or group right in it is laid over what lies behind this group, and replaces
      ## what stands before it in this group, as far as its shape reaches.
    blends*: bool
      ## Whether an item in it, or a group in it as a whole, has another blend mode than the
      ## normal one. What a group within blends with counts too, unless that one is isolated.

  DrawFont* = object
    ## One font of the page. The list owns no reader and no font program.
    ##
    ## With a font to stand in, one whose encoding cannot be read is listed too. Its `name`
    ## is all that is known then, `missing` has `fpEncoding`, and no run refers to it.
    name*: string ## /BaseFont, with its subset prefix.
    kind*: FontKind
    missing*: set[FontPart]
    embedded*, vertical*: bool
    standIn*: string
      ## The name of the font handed over that gave shapes for this one, "" when none did.
    unshaped*: int ## How many of its codes in `glyphInfo` have no shape.

  GlyphInfo* = object
    ## What is known of one code of one font, shared by all its places.
    code*: CmapCode ## Leading zeros count.
    facts*: SimpleCode ## Text, glyph number, width in em.
    vertical*: VerticalMetrics
    outline*: int32 = -1
      ## PathId of the shape in em, -1 when there is none to be had. A blank has an empty
      ## path.
    part*: Part ## The drawing of a Type 3 glyph, else empty.
    incomplete*: bool
      ## Of a damaged glyph, `outline` has only what could be read. Draw that. For a
      ## search nothing is missing.
    substituted*: bool
      ## `outline` is the font's sign for a missing letter, often a box, as the font has no
      ## glyph for the code. Draw it, as viewers do. A search finds the text in `facts`,
      ## which the page then does not show.
    standIn*: bool
      ## `outline` is not the file's, but that of a font handed over to `drawList`. Who
      ## wants none of those skips it. For a search nothing changes.

  Glyph* = object ## One placement.
    x*, y*: float32
      ## The pen, with the rise, in page points.
      ## In vertical writing the origin of the glyph, `vertical` of its info, comes to
      ## lie here.
    info*: int32 ## Index in glyphInfo.

  GlyphRun* = object ## Placements of one text operator, which share a transform.
    first*, count*: int32
    font*: int32 ## Index in fonts.
    stroke*: int32 = -1 ## Index of a stroke's paint, -1 for none.
    m*: array[4, float32] ## From em to the page, without the translation.
    right*: Point
      ## One em along the line before horizontal scaling: where a vertical glyph's origin
      ## is measured.
    strokeAlpha*: float32
      ## Opacity of the stroke, as `alpha` of the item is that of the fill. It has no
      ## meaning when `stroke` is -1, nor for a search.
    mode*: range[0'u8 .. 7'u8]
      ## Tr. Who draws fills the outlines in modes 0, 2, 4 and 6, then strokes them in
      ## modes 1, 2, 5 and 6 when `stroke` is not -1. Modes 3 and 7 paint nothing. Modes
      ## 4 to 7 also clip what follows, which the list does not hold. Who searches reads
      ## the text in every mode: mode 3 is how a scanned page carries its words.
    actual*: int32 = -1
      ## Index in `actuals` of the text that the file puts behind these letters, -1 for
      ## none. The runs of one mark follow each other and share it: together they read as
      ## that text, given once. Who draws has no use for it.

  ActualText* = object
    ## The place of a text among the characters of all such texts. See `actualText`.
    first*, len*: int32

  DrawImage* = object ## The dictionary metadata of an image XObject.
    id*: PdfRef ## The reference that locates the image in its file.
    width*, height*: int32 ## Dimensions in samples. Zero means to ask the image data.
    isStencil*: bool ## The image uses the current fill paint.
    isSmooth*: bool ## The image asks for interpolation when enlarged.

  ImagePlace* = object
    ## One use of an image, with a transform from the unit square to the page.
    image*: int32 ## Index in `DrawList.sources`.
    m*: Matrix

  BlendMode* = enum
    ## The operation that combines an item with the painted backdrop.
    bmNormal
    bmMultiply
    bmScreen
    bmOverlay
    bmDarken
    bmLighten
    bmColorDodge
    bmColorBurn
    bmHardLight
    bmSoftLight
    bmDifference
    bmExclusion
    bmHue
    bmSaturation
    bmColor
    bmLuminosity

  DrawKind* = enum
    ## The paint operation or group marker carried by an item.
    dkFill
    dkStroke
    dkImage ## An image placement.
    dkGlyphs
    dkShading
    dkGroupBegin
    dkGroupEnd

  DrawItem* = object
    ## An operation with conservative, clipped paint bounds in page coordinates.
    box*: Box
    kind*: DrawKind
    blend*: BlendMode
    evenOdd*: bool
    alphaIsShape*: bool
      ## The opacity and soft mask count in the shape that the item knocks
      ## out with. Without a group that has `knockout` around it, this means nothing.
    alpha*: float32 = 1
    vis*: VisId
    clip*: ClipId
    paint*: int32
      ## The fill paint, or that of the line for dkStroke. It is -1 for a glyph run or
      ## stencil image filled with a pattern, and for every image that is no stencil.
    style*: int32
      ## Stroke style index for dkStroke, and for dkGlyphs when its run has a stroke.
    data*: int32 ## Path, image placement, glyph run, shading or group index.

  DrawFeature* = enum
    ## What a page can hold that its drawing lacks or shows otherwise. `$` gives the name.
    dfText = "text"
    dfStandIn = "stand-in fonts"
    dfImage = "images"
    dfForm = "forms"
    dfShading = "shadings"
    dfPattern = "patterns"
    dfBlendMode = "blend modes"
    dfGroup = "transparency groups"
    dfSoftMask = "soft masks"
    dfColourSpace = "colour spaces"
    dfLayer = "layers"
    dfDamage = "damaged operators"
    dfContent = "unreadable content streams"
    dfAnnotation = "annotations"

  PathSpan = object
    verb, point: int32

  DrawList* = object
    ## The ordered operations and shared data for a page. The default value is empty.
    groupDepth*: int ## Greatest nesting of groups and mask parts during construction.
    looksBegin*: int = int.high
      ## Index in `items` of the first one that belongs to an annotation, as do all after
      ## it. The items before are the page's content. When no annotation is painted it lies
      ## beyond the last item.
    items, partItems: seq[DrawItem]
    rules: seq[VisRule]
    ruleArgs: seq[VisId]
    clips: seq[ClipLink]
    paints: seq[Paint]
    styles: seq[StrokeStyle]
    dashes: seq[float32]
    masks: seq[Mask]
    groups: seq[Group]
    fonts: seq[DrawFont]
    glyphInfo: seq[GlyphInfo]
    runs: seq[GlyphRun]
    glyphs: seq[Glyph]
    actuals: seq[ActualText]
    actualChars: seq[char]
    images: seq[ImagePlace]
    sources: seq[DrawImage]
    # Each span starts a path. The final sentinel gives the end of the last one.
    spans: seq[PathSpan]
    verbPool: seq[PathVerb]
    pointPool: seq[Point]

func `==`*(a, b: VisId): bool {.borrow.} ## Compare two visibility rule IDs.
func `==`*(a, b: ClipId): bool {.borrow.} ## Compare two clip IDs.
func `==`*(a, b: PathId): bool {.borrow.} ## Compare two path IDs.

const
  Always* = VisId(0) ## The rule for unconditional visibility.
  WholePage* = ClipId(0) ## The root clip, covering the page.

func strokeOutset*(style: StrokeStyle): float64 =
  ## How far a stroke can reach from its path, with its joins and caps.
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

func items*(l: DrawList): lent seq[DrawItem] {.inline.} =
  ## Borrow the page items in paint order.
  l.items

func partItems*(l: DrawList): lent seq[DrawItem] {.inline.} =
  ## Borrow the items stored for masks, tiling cells and Type 3 glyphs.
  l.partItems

func rules*(l: DrawList): lent seq[VisRule] {.inline.} =
  ## Borrow the visibility rules in evaluation order.
  l.rules

func ruleArgs*(l: DrawList): lent seq[VisId] {.inline.} =
  ## Borrow the argument pool for the visibility rules.
  l.ruleArgs

func clips*(l: DrawList): lent seq[ClipLink] {.inline.} =
  ## Borrow the clip links. WholePage is the root of each chain.
  l.clips

func paints*(l: DrawList): lent seq[Paint] {.inline.} =
  ## Borrow the paint definitions.
  l.paints

func styles*(l: DrawList): lent seq[StrokeStyle] {.inline.} =
  ## Borrow the stroke styles.
  l.styles

func dashes*(l: DrawList): lent seq[float32] {.inline.} =
  ## Borrow the stroke styles' shared dash lengths.
  l.dashes

func masks*(l: DrawList): lent seq[Mask] {.inline.} =
  ## Borrow the definitions of the soft masks.
  l.masks

func groups*(l: DrawList): lent seq[Group] {.inline.} =
  ## Borrow the compositing groups.
  l.groups

func fonts*(l: DrawList): lent seq[DrawFont] {.inline.} =
  ## Borrow the fonts that the glyph runs refer to.
  l.fonts

func glyphInfo*(l: DrawList): lent seq[GlyphInfo] {.inline.} =
  ## Borrow what is known of the codes that the placed glyphs refer to.
  l.glyphInfo

func runs*(l: DrawList): lent seq[GlyphRun] {.inline.} =
  ## Borrow the glyph run definitions.
  l.runs

func glyphs*(l: DrawList): lent seq[Glyph] {.inline.} =
  ## Borrow the placed glyphs of all runs.
  l.glyphs

func actuals*(l: DrawList): lent seq[ActualText] {.inline.} =
  ## Borrow the texts that the file puts behind letters, `/ActualText`: one for each mark
  ## that has one and lies in no other such mark. A text that no run refers to stands
  ## behind something else than letters, such as a path. Marks that name one property list
  ## share its characters.
  l.actuals

template actualText*(l: DrawList, index: int32): openArray[char] =
  ## View the text at this index of `actuals`, in UTF-8. `substr` makes a string of it.
  ## Bind expensive arguments before calling.
  toOpenArray(
    l.actualChars,
    l.actuals[index].first.int,
    l.actuals[index].first.int + l.actuals[index].len.int - 1,
  )

func images*(l: DrawList): lent seq[ImagePlace] {.inline.} =
  ## Borrow the image placements.
  l.images

func sources*(l: DrawList): lent seq[DrawImage] {.inline.} =
  ## Borrow the sources that image placements refer to, one per reference.
  l.sources

func pathCount*(l: DrawList): int {.inline.} =
  ## Count the stored paths and outlines.
  max(0, l.spans.len - 1)

template points*(l: DrawList, id: PathId): openArray[Point] =
  ## View a path's points directly in the pool. Bind expensive arguments before calling.
  toOpenArray(l.pointPool, l.spans[id.int].point.int, l.spans[id.int + 1].point.int - 1)

template verbs*(l: DrawList, id: PathId): openArray[PathVerb] =
  ## View a path's verbs directly in the pool. Bind expensive arguments before calling.
  toOpenArray(l.verbPool, l.spans[id.int].verb.int, l.spans[id.int + 1].verb.int - 1)

func box*(l: DrawList, id: PathId): Box =
  ## Bound the path, including its Bézier control points.
  box(l.points(id))

func shown*(l: DrawList, layerOn: openArray[bool]): seq[bool] =
  ## Evaluate the rules in ID order for a set of layer switches. An omitted layer is off.
  result = newSeq[bool](l.rules.len)
  for i, rule in l.rules:
    case rule.op
    of voAlways:
      result[i] = true
    of voLayer:
      let layer = rule.layer.int
      result[i] = layer in 0 ..< layerOn.len and layerOn[layer]
    of voAll, voAny:
      let all = rule.op == voAll
      result[i] = all
      for j in rule.first.int ..< (rule.first.int + rule.count.int):
        if result[l.ruleArgs[j].int] != all:
          result[i] = not all
          break
    of voNot:
      result[i] = not result[l.ruleArgs[rule.first.int].int]

func contains*(l: DrawList, part: Part): bool =
  ## Whether the whole range belongs to the list's part items.
  part.first >= 0 and part.count >= 0 and
    part.count.int <= l.partItems.len - part.first.int

template pickNext(l, items, shown, rect, i: untyped) =
  let item = items[i]
  if item.kind == dkGroupEnd or (shown[item.vis.int] and item.box.touches(rect)):
    yield items[i]
    inc i
  elif item.kind == dkGroupBegin:
    i += l.groups[item.data].inside.int + 2
  else:
    inc i

iterator pick*(l: DrawList, shown: openArray[bool], rect: Box): lent DrawItem =
  ## Yield visible items that touch the rectangle, in paint order.
  ## A skipped group is omitted whole. Each yielded group begin has a matching end.
  var i = 0
  while i < l.items.len:
    pickNext(l, l.items, shown, rect, i)

template pickBatches(l, items, shown, rect, first, beyond, stop: untyped) =
  var i = first
  while i < beyond:
    let last = i + min(256, beyond - i)
    while i < last:
      pickNext(l, items, shown, rect, i)
    if i < beyond:
      stop.checkStop()

iterator pick*(
    l: DrawList, shown: openArray[bool], rect: Box, stop: PdfStop
): lent DrawItem =
  ## Yield the same items as `pick`. Checks `stop` between batches of items, even when
  ## none are visible.
  pickBatches(l, l.items, shown, rect, 0, l.items.len, stop)

iterator pick*(
    l: DrawList, part: Part, shown: openArray[bool], rect: Box, stop: PdfStop = nil
): lent DrawItem =
  ## Yield visible items in a part, by the same rule as for the page.
  ## Checks `stop` before a valid part and between batches of items.
  if l.contains(part):
    stop.checkStop()
    let first = part.first.int
    let beyond = first + part.count.int
    pickBatches(l, l.partItems, shown, rect, first, beyond, stop)
