## Render a rectangle of a drawing list into memory.

include ../buildmode

import std/math
import ../[geometry, limits], ../draw/list
from ../objects import PdfValueError
import
  ./[
    blending, clipmask, coverage, imagerows, layers, letters, pageimages, softmask,
    stroke,
  ]

export pageimages except isHeldFor, isPaintable, pageUnder

type Picture* = object
  ## A transparent backdrop with the visible paint operations applied in order.
  rgba*: seq[byte] ## Premultiplied RGBA bytes, top row first, without padding.
  skipped*: array[DrawKind, int]
    ## Picked operations that could not be painted, by kind. For dkGlyphs one count is
    ## either a run that its clip or group keeps from being painted, or whose
    ## fill, outline or both cannot be painted, such as one with a pattern, or one letter
    ## without an outline in a run of which some part is painted. Such a letter counts
    ## wherever it stands, also outside the picture and when no other letter of its run
    ## is painted. Invisible text and text squeezed flat count nothing.

type
  OpenGroup = object
    clip: ClipId
    alpha: float64
    blend: BlendMode
    alphaIsShape: bool
    hasLayer: bool ## Otherwise its parts go straight onto the layer around it.
    cut: PixelBox ## Where that one takes paint.

  Canvas = object ## What one picture is painted with.
    coverage: Coverage
    clips: Clips
    masks: SoftMasks
    layers: Layers
    groups: seq[OpenGroup]
    missing: int ## Groups open, from one that cannot be painted on inwards.
    letters: Letters
    painter: ImagePainter
    stroker: Stroker
    thinLines: ThinLines
    points: seq[Vec] ## Of a stroke's contours.
    toPixels: Matrix
    query: Box ## The part of the page that shows.
    skipped: array[DrawKind, int]
    depth: int ## Layer bound shared by all parts of a picture with masks.
    parts: int ## Parts of the picture painted, each with a walk through all items.

const MaxLayerBytes = 256 * 1024 * 1024
  ## For groups. A picture that needs more is halved.

func initCanvas(list: DrawList, shown: openArray[bool], view: PictureView): Canvas =
  # An item's box holds its pen, except for a hairline and for a thin line painted wider
  # than it is. Both reach less than a pixel past the box, also with their mitres.
  let
    query = view.pageUnder(list, shown)
    coverage = initCoverage(view.width, view.height, view.toPixels)
  Canvas(
    coverage: coverage,
    clips: initClips(coverage),
    layers: initLayers(coverage),
    letters: initLetters(view.toPixels, query),
    toPixels: view.toPixels,
    query: query,
    thinLines: view.thinLines,
  )

func supported(list: DrawList, item: DrawItem): bool =
  # Its clip aside. Of text it is enough that its fill or its outline can be painted.
  case item.kind
  of dkImage:
    true
  of dkFill, dkStroke:
    list.paints[item.paint].kind == pkColour
  of dkGlyphs:
    list.inkOf(item) * {ipFill, ipStroke} != {}
  of dkGroupBegin:
    true
  of dkShading, dkGroupEnd:
    false

func seesBehind(group: Group): bool =
  # Whether anything in it blends with what lies behind it.
  group.blends and not group.isolated

proc beginGroup(canvas: var Canvas, list: DrawList, item: DrawItem) =
  # Open a group under the selected clip. An opaque one in the normal mode looks like its
  # parts painted one by one, but for an isolated one in which something blends, one that
  # knocks out, and one that a group around it takes as a single thing to knock out with.
  let
    group = list.groups[item.data]
    alpha = item.alpha.float64
    cut = canvas.coverage.target.cut
    # Even without opacity it can take away what lies below.
    showsNothing =
      alpha <= 0 and (item.alphaIsShape or not canvas.layers.mixer.keepsShapes)
    area =
      if not showsNothing:
        canvas.clips.extent(canvas.coverage, item.box)
      else:
        PixelBox()
    isStraight =
      area == PixelBox() or (
        alpha >= 1 and item.blend == bmNormal and not (group.blends and group.isolated) and
        not group.knockout and not canvas.layers.mixer.knocksOut and
        canvas.clips.cutsWholePixels(list)
      )
  canvas.groups.add(
    OpenGroup(
      clip: item.clip,
      alpha: alpha,
      blend: item.blend,
      alphaIsShape: item.alphaIsShape,
      hasLayer: not isStraight,
      cut: cut,
    )
  )
  if isStraight:
    canvas.coverage.target.cut = area
  else:
    canvas.layers.open(canvas.coverage, area, group.seesBehind, group.knockout)

proc paint(
  canvas: var Canvas,
  list: DrawList,
  images: PageImages,
  shown: openArray[bool],
  item: DrawItem,
) {.gcsafe, raises: [PdfStoppedError, PdfValueError, KeyError].}

proc select(
    canvas: var Canvas,
    list: DrawList,
    images: PageImages,
    shown: openArray[bool],
    id: ClipId,
): bool =
  if list.masks.len == 0 or list.clips[id.int].kind != ckMask:
    result = canvas.clips.select(canvas.coverage, list, id)
  elif canvas.clips.selectMade(list, id):
    result = true
  else:
    let index = list.clips[id.int].data
    if index in 0 ..< list.masks.len.int32:
      let mask = list.masks[index]
      if list.contains(mask.content) and canvas.masks.canPaint(index, list.groupDepth):
        var at = canvas.masks.find(index)
        if at < 0:
          let tile = canvas.masks.tile
          canvas.masks.begin(index)
          var bounds = EmptyBox
          for item in list.pick(mask.content, shown, canvas.query, canvas.coverage.stop):
            bounds = bounds.union(item.box)
          let area = canvas.coverage.under(bounds, Around).intersection(tile)
          canvas.layers.open(canvas.coverage, area, independent = true)
          for item in list.pick(mask.content, shown, canvas.query, canvas.coverage.stop):
            canvas.paint(list, images, shown, item)
          let plane =
            softmask.coverage(mask, area, canvas.layers.pixels(canvas.coverage))
          canvas.layers.lay(canvas.coverage, 0, discardPixels = true)
          at = canvas.masks.keep(index, plane)
        result = canvas.clips.selectSoft(
          canvas.coverage, list, id, canvas.masks.plane(at), canvas.masks.tile
        )
      else:
        result = false

proc endGroup(
    canvas: var Canvas, list: DrawList, images: PageImages, shown: openArray[bool]
) =
  let group = canvas.groups.pop()
  if group.hasLayer:
    # It was found usable when the group began.
    discard canvas.select(list, images, shown, group.clip)
    canvas.layers.mixer.mode = group.blend
    canvas.layers.mixer.alphaIsShape = group.alphaIsShape
    canvas.clips.lay(canvas.coverage, list, canvas.layers, group.alpha)
  canvas.coverage.target.cut = group.cut

proc paintImage(
    canvas: var Canvas, list: DrawList, images: PageImages, item: DrawItem
): bool =
  # Paint one image through the selected clip. False when it cannot be painted.
  result = false
  if list.isPaintable(item):
    let
      place = list.images[item.data]
      index = place.image
    if images.isHeldFor(list, index):
      let softMask = list.clips[item.clip.int].kind == ckMask
      let lay = images[index].lay(place.m, canvas.toPixels, item.alpha, softMask)
      result = lay.stance != stOther
      if lay.stance == stUpright:
        if list.sources[index].isStencil:
          canvas.painter.rgb = list.paints[item.paint].rgb
        canvas.clips.paint(
          canvas.coverage,
          list,
          canvas.painter,
          images[index],
          lay,
          item.alpha,
          canvas.layers.pixels(canvas.coverage),
          canvas.layers.mixer,
        )

proc paintPath(canvas: var Canvas, list: DrawList, item: DrawItem) =
  # Paint an area or a line through the selected clip.
  canvas.clips.begin(canvas.coverage, item.box)
  if item.kind == dkStroke:
    let pixels = canvas.coverage.pixels
    try:
      canvas.stroker.stroke(
        canvas.coverage, list, item, canvas.toPixels, pixels.width, pixels.height,
        canvas.points, canvas.thinLines,
      )
    except ValueError:
      inc canvas.skipped[item.kind]
      canvas.coverage.clear()
  else:
    let path = PathId(item.data)
    canvas.coverage.fill(list.verbs(path), list.points(path))
  canvas.clips.paint(
    canvas.coverage,
    item.kind == dkFill and item.evenOdd,
    list.paints[item.paint].rgb,
    item.alpha,
    canvas.layers.pixels(canvas.coverage),
    canvas.layers.mixer,
  )

proc paint(
    canvas: var Canvas,
    list: DrawList,
    images: PageImages,
    shown: openArray[bool],
    item: DrawItem,
) =
  # Paint an item, open a group or close one, or count what cannot be painted.
  if item.kind == dkGlyphs and list.inkOf(item) == {}:
    discard # Nothing is missing from the picture either.
  elif canvas.missing > 0:
    inc canvas.skipped[item.kind]
    canvas.missing += ord(item.kind == dkGroupBegin) - ord(item.kind == dkGroupEnd)
  elif item.kind == dkGroupEnd:
    canvas.coverage.stop.checkStop()
    canvas.endGroup(list, images, shown)
  elif not (list.supported(item) and canvas.select(list, images, shown, item.clip)):
    inc canvas.skipped[item.kind]
    canvas.missing = ord(item.kind == dkGroupBegin)
  elif item.kind == dkGroupBegin:
    canvas.coverage.stop.checkStop()
    canvas.beginGroup(list, item)
  else:
    canvas.layers.mixer.mode = item.blend
    canvas.layers.mixer.alphaIsShape = item.alphaIsShape
    if item.kind == dkGlyphs:
      canvas.skipped[dkGlyphs] +=
        canvas.letters.paint(
          canvas.coverage,
          canvas.clips,
          list,
          item,
          canvas.layers.pixels(canvas.coverage),
          canvas.layers.mixer,
        )
    elif item.kind == dkImage:
      canvas.coverage.stop.checkStop()
      if not canvas.paintImage(list, images, item):
        inc canvas.skipped[dkImage]
    else:
      canvas.paintPath(list, item)

proc layerBytes(
    canvas: Canvas, list: DrawList, shown: openArray[bool], part: PixelBox
): int =
  # At most what the layers of a part of the picture take. Each depth keeps the room of its
  # largest group, that of the largest one that keeps what lies behind it, and that of the
  # largest one that keeps its shape, as one around it knocks out.
  var
    largest, behind, shaped: seq[int] = @[]
    depth = 0
    knockoutDepth = int.high ## Of the outermost open group that knocks out.
  for item in list.pick(shown, canvas.query, canvas.coverage.stop):
    if item.kind == dkGroupBegin:
      if depth == largest.len:
        largest.add 0
        behind.add 0
        shaped.add 0
      let
        area = canvas.coverage.under(item.box, Around).intersection(part)
        size = 4 * area.width * area.height
      largest[depth] = max(largest[depth], size)
      if list.groups[item.data].seesBehind:
        behind[depth] = max(behind[depth], size)
      if depth > knockoutDepth:
        shaped[depth] = max(shaped[depth], size div 4)
      elif list.groups[item.data].knockout:
        knockoutDepth = depth
      inc depth
    elif item.kind == dkGroupEnd:
      dec depth
      if depth == knockoutDepth:
        knockoutDepth = int.high
  result = sum(largest) + sum(behind) + sum(shaped)

proc layerDepth(list: DrawList, stop: PdfStop): int =
  # A hand-built list can link masks in a cycle or beyond the limit in canPaint.
  # Keep the full bound for such a link, since a later mark can enter the chain elsewhere.
  let
    limit = max(64, list.groupDepth)
    bound = list.groups.len + min(limit, list.masks.len)
  var
    depths = newSeq[int](list.masks.len)
    visited = 0

  # Pass the list explicitly so that the closure does not copy its pools.
  proc walk(l: DrawList, items: openArray[DrawItem], level: int): int =
    result = 0
    var groups = 0
    for item in items:
      stop.checkStop(visited)
      inc visited
      if item.kind == dkGroupEnd:
        dec groups
      else:
        # A group's mask can be painted at its end, while its layer is still open.
        groups += ord(item.kind == dkGroupBegin)
        var layers = groups
        let link = l.clips[item.clip.int]
        if link.kind == ckMask and link.data in 0 ..< depths.len.int32:
          let index = link.data
          if depths[index] == 0:
            let content = l.masks[index].content
            if l.contains(content):
              depths[index] = bound
              if level < limit:
                let first = content.first.int
                depths[index] =
                  1 +
                  walk(
                    l,
                    l.partItems.toOpenArray(first, first + content.count.int - 1),
                    level + 1,
                  )
          layers += depths[index]
        result = max(result, layers)

  result = min(bound, walk(list, list.items, 0))

func halves(part: PixelBox): array[2, PixelBox] =
  # Cut the longer side, so that a picture of one row can be halved too.
  result = [part, part]
  if part.height >= part.width:
    result[0].bottom = part.top + part.height div 2
    result[1].top = result[0].bottom
  else:
    result[0].right = part.left + part.width div 2
    result[1].left = result[0].right

proc paint(
    canvas: var Canvas,
    list: DrawList,
    images: PageImages,
    shown: openArray[bool],
    part: PixelBox,
    maxLayerBytes: int,
) =
  # Paint a part of the picture, in halves when its layers would take too much. A pixel is
  # the same whatever part it is painted with.
  let pixels = part.width * part.height
  # Few groups fit however large they are, and need no look at the list.
  let halvesNeeded =
    if list.masks.len == 0:
      list.groups.len > maxLayerBytes div (9 * pixels) and
        canvas.layerBytes(list, shown, part) > maxLayerBytes
    else:
      canvas.depth > maxLayerBytes div (9 * pixels)
  if pixels > 1 and halvesNeeded:
    for half in part.halves:
      canvas.coverage.stop.checkStop()
      canvas.paint(list, images, shown, half, maxLayerBytes)
  else:
    canvas.coverage.target.cut = part
    if list.masks.len > 0:
      canvas.masks = initSoftMasks(part)
      canvas.clips = initClips(canvas.coverage)
    reset(canvas.skipped) # Every part goes through all items and counts the same ones.
    inc canvas.parts
    for item in list.pick(shown, canvas.query, canvas.coverage.stop):
      canvas.paint(list, images, shown, item)

proc paintCanvas(
    list: DrawList,
    images: PageImages,
    shown: openArray[bool],
    view: PictureView,
    maxLayerBytes = MaxLayerBytes,
    stop: PdfStop = nil,
): Canvas =
  result = initCanvas(list, shown, view)
  result.coverage.stop = stop
  if list.masks.len > 0:
    # A mask can be needed at any group depth. Count each layer as large as the part.
    let pixels = view.width * view.height
    if list.groups.len + list.masks.len > maxLayerBytes div (9 * pixels):
      result.depth = list.layerDepth(stop)
  result.paint(list, images, shown, result.coverage.pixels, maxLayerBytes)

proc picture*(
    list: DrawList,
    images: PageImages,
    shown: openArray[bool],
    view: PictureView,
    maxPixels: Natural,
    stop: PdfStop = nil,
): Picture =
  ## Draw colour fills, strokes, text and upright images through clips of any shape, and
  ## groups of them. Count unsupported operations, such as text that is filled or outlined
  ## with a pattern or items under a text clip, in `skipped`. Alpha and luminosity
  ## masks are rendered in the tile and multiply the opacity of the operations under them.
  ## A mask with missing content counts each affected operation in `skipped`.
  ## A group is painted by itself and laid over what is behind it with its opacity, cut once
  ## by its own clip. An opaque one in the normal blend mode shows as its parts would without
  ## it, unless it is isolated and something in it blends, or stands in one that knocks out.
  ## In a group with `knockout` each item, each letter and each group in it replaces what was
  ## painted before it in the group, as far as it reaches, and lies over what is behind the
  ## group alone. Its opacity and soft mask do not count for how far it
  ## reaches, unless it has `alphaIsShape`. What a colour key hides and
  ## what a stencil leaves open is never part of an image.
  ## All 16 blend modes are painted, those of groups too. An item blends with all that is
  ## painted below it, but in an isolated group only with what that holds. Where there is
  ## nothing it shows its own colour, as over an empty page. Colours are blended as red, green
  ## and blue, whatever space a group names for it.
  ## Each layer is rounded to 8 bits a colour, so the colours of many groups in one another
  ## can drift: in the normal mode by up to 5 of 255 when each has an opacity of 0.9, by 1
  ## when it is 0.5. In `bmHue` and `bmSaturation`, and in `bmColorDodge` and `bmColorBurn`,
  ## where a colour can jump at the least change of what it is mixed from, they can drift
  ## further.
  ## Invalid pens or dash patterns are counted as skipped. Strokes under a pixel wide
  ## fade as the view's `thinLines` says, by default with the square root of their width.
  ## Their caps and joins keep only their area, and a long mitre can become a bevel.
  ## Every dash is drawn by itself, with its own two caps. Joins appear only inside a
  ## dash that turns a corner. Where the ends of two meet inside one pixel, that spot
  ## can be a little too dark. A dash without length shows its cap, and none begins
  ## on the end of an open line. A stroke turns
  ## solid, at its original opacity, when its dashes and gaps average under a quarter of
  ## a pixel where the pen makes them shortest, or when it has more than 4,194,304 of
  ## them. This depends on the stroke and the scale, never on the tile. Every tile
  ## walks all dashes of a stroke that it picks, also those it does not show.
  ## Each item is smoothed by itself, so fills that share an edge can show a faint
  ## seam. Coverage is exact to a few bytes except where outlines cross or coincide
  ## within a pixel. A stroke that turns tighter than its pen is wide can gain up
  ## to a pixel of width. A hairline's mitre is a bevel.
  ## The edge of a clip is as soft as that of a fill of the same path. A rectangle that
  ## is upright in the picture instead shows every pixel it touches whole, and at least
  ## one column and row. One edge may reach 1/1000 of a pixel into the next. Of clips
  ## inside one another the smallest coverage counts in each pixel, so a repeated clip
  ## changes nothing. A clip path without area lets nothing through.
  ## Letters are painted one by one at their exact places: with opacity, letters that
  ## overlap are darker there. Each is filled by the nonzero rule and then outlined, as the
  ## mode of its text says, so the fill of the next letter covers the outline of the one
  ## before where they overlap. An outline is drawn as the stroke of a path is, with a pen
  ## that keeps its width whatever the size and slant of the text. Under a pixel wide it is
  ## as strong as the area it covers, whatever `thinLines` says. When only the fill or
  ## only the outline can be painted, that one is, and the run is counted. A font's sign for
  ## a missing letter is painted. Invisible text, blanks and text squeezed flat paint
  ## nothing and are not counted.
  ## Images come from `images`, as `load` read them for this view, and are painted in the
  ## order of the list. One that `images` holds for another list, with another source at
  ## that place, counts in `skipped`. A pixel shows the mean of the image over its square, so
  ## an image that is enlarged shows blocks. An opaque image takes every pixel it touches whole, by
  ## the rule of an upright rectangle that clips, so images side by side show no joint. With
  ## an opacity, a soft mask or a colour key it takes the pixels whose centre it covers, and
  ## shows through the mean of its mask there. So does a stencil: it is painted in the one
  ## colour of its item, in each pixel as strongly as the part of it that the samples paint.
  ## None is thinner than one column or row. Rows that the file has no data for stay open.
  ## Images that were not read, stencils that a pattern fills, and images that are skewed,
  ## at any angle but a quarter turn, or more than 2^33 pixels
  ## from the page's origin are counted in `skipped`. One without area counts nothing. An
  ## image whose own mask is not used is painted whole: `images` tells of it in `faults`.
  ## Beyond 2^30 pixels from the page's origin, rounding can make lines disappear.
  ## Each group that is not opaque, that blends or knocks out, or whose clip cuts pixels,
  ## takes four bytes for every pixel of its part of the picture while it is painted, and
  ## eight when something in it blends with what is behind it. A group within one that knocks
  ## out takes one more. For a list with soft masks the bound counts nine bytes per pixel
  ## at each depth of groups and masks. A picture whose layers could take more than
  ## 256 MB is painted in halves, or smaller parts, with the same outcome.
  ## The work space takes about eight bytes for every pixel of the largest item's
  ## or clip's visible box, and 20 bytes for each entry of the list's `glyphInfo` once
  ## text is painted. A fill, that of a letter too, or a clip keeps nothing of its path, and
  ## its work grows with the path's segments, for every letter that shows: a curve costs its
  ## steps near the picture and a look at the rest, in a turned view as in an upright one. A
  ## stroke, and the outline of a letter that its pen can bring into the picture, keeps each
  ## contour whole, with up to 8,192 points a curve. The coverage
  ## of clips is kept for the items that follow, in up to half as much again: four bytes
  ## for every pixel of the picture, and 64 clips. The one used longest ago goes first.
  ## Only reads the list and the images. Several threads may draw from them at once.
  ## Pass the rule values returned by `list.shown(layerOn)`.
  ## A zero dimension gives an empty picture. Raise ValueError for negative
  ## dimensions, an oversized picture, missing rule values or a non-invertible
  ## transform on a nonempty view.
  ## Asks `stop` on this thread. When it returns true, raises `PdfStoppedError`.
  ## Scanning and painting soft-mask items also check `stop`. One sweep of pixels may
  ## finish. The list and images can be used again.
  stop.checkStop()
  let
    w = view.width
    h = view.height
    # Room for four bytes of colour, the work space and its margins.
    limit = min(maxPixels, int.high div 64)
  if w < 0 or h < 0 or (h > 0 and w > min(limit div h, int32.high.int)) or
      (w > 0 and h > int32.high.int):
    raise newException(ValueError, "picture dimensions exceed the pixel or byte limit")
  if w > 0 and h > 0:
    var canvas = paintCanvas(list, images, shown, view, stop = stop)
    stop.checkStop()
    result = Picture(rgba: canvas.layers.take, skipped: canvas.skipped)

proc picture*(
    list: DrawList,
    shown: openArray[bool],
    view: PictureView,
    maxPixels: Natural,
    stop: PdfStop = nil,
): Picture =
  ## Draw a page as above without its images, which are counted in `skipped`.
  ## Asks `stop` and raises `PdfStoppedError` as above.
  picture(list, PageImages(), shown, view, maxPixels, stop)
