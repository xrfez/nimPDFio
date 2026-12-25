## Render a rectangle of a drawing list into memory.

include ../buildmode

import ../geometry, ../draw/list
import ./[clipmask, coverage, imagerows, letters, pageimages, stroke]

export pageimages except hasColours, isHeldFor, pageUnder

type Picture* = object
  ## A transparent backdrop with the visible paint operations applied in order.
  rgba*: seq[byte] ## Premultiplied RGBA bytes, top row first, without padding.
  skipped*: array[DrawKind, int]
    ## Picked operations that could not be painted, by kind. For dkGlyphs one count is
    ## either a run that its clip, group or blending keeps from being painted, or whose
    ## fill, outline or both cannot be painted, such as one with a pattern, or one letter
    ## without an outline in a run of which some part is painted. Such a letter counts
    ## wherever it stands, also outside the picture and when no other letter of its run
    ## is painted. Invisible text and text squeezed flat count nothing.

func supported(list: DrawList, item: DrawItem, depth: int): bool =
  # Its clip aside. Of text it is enough that its fill or its outline can be painted.
  depth == 0 and item.blend == bmNormal and (
    item.kind == dkImage or
    (item.kind in {dkFill, dkStroke} and list.paints[item.paint].kind == pkColour) or
    (item.kind == dkGlyphs and list.inkOf(item) * {ipFill, ipStroke} != {})
  )

proc paintImage(
    painter: var ImagePainter,
    c: var Coverage,
    clips: var Clips,
    list: DrawList,
    images: PageImages,
    item: DrawItem,
    toPixels: Matrix,
    rgba: var openArray[byte],
): bool =
  # Paint one image through the selected clip. False when it cannot be painted.
  result = false
  if list.hasColours(item):
    let
      place = list.images[item.data]
      index = place.image
    if images.isHeldFor(list, index):
      let lay = images[index].lay(place.m, toPixels, item.alpha)
      result = lay.stance != stOther
      if lay.stance == stUpright:
        clips.paint(c, list, painter, images[index], lay, item.alpha, rgba)

proc render(
    list: DrawList, images: PageImages, shown: openArray[bool], view: PictureView
): Picture =
  # An item's box holds its pen, except for a hairline. That one has no mitres and
  # reaches less than a pixel past its line.
  let query = view.pageUnder(list, shown)
  var
    c = initCoverage(view.width, view.height, view.toPixels)
    clips = initClips(c)
    points: seq[Vec] = @[] # Of a stroke's contours.
    stroker: Stroker
    letters = initLetters(view.toPixels, query)
    painter = ImagePainter()
    depth = 0
  result.rgba = newSeq[byte](view.width * view.height * 4)
  for item in list.pick(shown, query):
    if item.kind == dkGlyphs and list.inkOf(item) == {}:
      discard # Nothing is missing from the picture either.
    elif not (list.supported(item, depth) and clips.select(c, list, item.clip)):
      inc result.skipped[item.kind]
      if item.kind == dkGroupBegin:
        inc depth
      elif item.kind == dkGroupEnd:
        dec depth
    elif item.kind == dkGlyphs:
      result.skipped[dkGlyphs] += letters.paint(c, clips, list, item, result.rgba)
    elif item.kind == dkImage:
      if not painter.paintImage(
        c, clips, list, images, item, view.toPixels, result.rgba
      ):
        inc result.skipped[dkImage]
    else:
      clips.begin(c, item.box)
      if item.kind == dkStroke:
        try:
          stroker.stroke(c, list, item, view.toPixels, view.width, view.height, points)
        except ValueError:
          inc result.skipped[item.kind]
          c.clear()
      else:
        let path = PathId(item.data)
        c.fill(list.verbs(path), list.points(path))
      clips.paint(
        c,
        item.kind == dkFill and item.evenOdd,
        list.paints[item.paint].rgb,
        item.alpha,
        result.rgba,
      )

proc picture*(
    list: DrawList,
    images: PageImages,
    shown: openArray[bool],
    view: PictureView,
    maxPixels: Natural,
): Picture =
  ## Draw colour fills, strokes, text and upright images through clips of any shape. Count
  ## unsupported operations, such as text that is filled or outlined with a pattern, all
  ## picked members of compositing groups and all items under a clip of text or a soft mask,
  ## in `skipped`.
  ## Invalid pens or dash patterns are counted as skipped. Strokes under a pixel
  ## wide fade to preserve their ink, and their caps and joins keep only their area.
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
  ## that keeps its width whatever the size and slant of the text. When only the fill or
  ## only the outline can be painted, that one is, and the run is counted. A font's sign for
  ## a missing letter is painted. Invisible text, blanks and text squeezed flat paint
  ## nothing and are not counted.
  ## Images come from `images`, as `load` read them for this view, and are painted in the
  ## order of the list. One that `images` holds for another list, with another source at
  ## that place, counts in `skipped`. A pixel shows the mean of the image over its square, so an image
  ## that is enlarged shows blocks. An opaque image takes every pixel it touches whole, by
  ## the rule of an upright rectangle that clips, so images side by side show no joint. With
  ## an opacity, a soft mask or a colour key it takes the pixels whose centre it covers, and
  ## shows through the mean of its mask there. None is thinner than one column or row. Rows
  ## that the file has no data for stay open. Images that were not read, stencils,
  ## and images that are skewed, at any angle but a quarter turn, or more than 2^33 pixels
  ## from the page's origin are counted in `skipped`. One without area counts nothing. An
  ## image whose own mask is not used is painted whole: `images` tells of it in `faults`.
  ## Beyond 2^30 pixels from the page's origin, rounding can make lines disappear.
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
  let
    w = view.width
    h = view.height
    # Room for four bytes of colour, the work space and its margins.
    limit = min(maxPixels, int.high div 64)
  if w < 0 or h < 0 or (h > 0 and w > min(limit div h, int32.high.int)) or
      (w > 0 and h > int32.high.int):
    raise newException(ValueError, "picture dimensions exceed the pixel or byte limit")
  if w > 0 and h > 0:
    result = render(list, images, shown, view)

proc picture*(
    list: DrawList, shown: openArray[bool], view: PictureView, maxPixels: Natural
): Picture =
  ## Draw a page as above without its images, which are counted in `skipped`.
  picture(list, PageImages(), shown, view, maxPixels)
