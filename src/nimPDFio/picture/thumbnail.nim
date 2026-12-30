## Paints a small picture of a page.

include ../buildmode
import std/math
import ../[limits, reader]
import ../doc/[layers, pages]
import ../draw/[interpret, list]
import ../images/pixels
from ../objects import PdfValueError
import ./picture

export pixels

func viewOf(page: PdfPage, width: Positive, maxPixels: Natural): PictureView =
  ## The whole page, `width` pixels wide.
  let
    crop = page.cropBox
    sides = [crop.right - crop.left, crop.top - crop.bottom]
    isTurned = page.rotation in [90, 270]
    across = sides[ord(isTurned)]
    up = sides[ord(not isTurned)]
    # Rounded as `initPictureView` does it, which can come to no row at all.
    height = max(1.0, ceil(width.float * (up / across) - 1e-6))
  # `picture` asks too, but only after the page and its images were read.
  if width.float * height > maxPixels.float:
    raise limitError("maxPixels")
  result = initPictureView(page, width.float / across / page.userUnit)
  result.height = height.int

func onWhite(painted: Picture, view: PictureView): string =
  ## Red, green and blue of each pixel, laid on white paper.
  result = newString(3 * view.width * view.height)
  for i in 0 ..< view.width * view.height:
    let paper = 255 - painted.rgba[4 * i + 3].int
    for c in 0 .. 2:
      # A premultiplied colour is never above its opacity, so the sum fits a byte.
      result[3 * i + c] = char(painted.rgba[4 * i + c].int + paper)

func countMissing(notes: openArray[DrawNote], skipped: array[DrawKind, int]): int =
  ## What a viewer shows and the picture lacks. Notes of what is shown in another way, such
  ## as a colour without its profile, are left aside: sound pages have them too. So are
  ## those of damage that other programs pass over as well.
  var told: array[DrawFeature, int]
  for note in notes:
    told[note.feature] = note.count
  # A text with a pattern, or with letters that have no shape, stands in the notes and in
  # `skipped`. A sum would count it twice, so the larger of the two counts. The marks that
  # begin and end a group are nothing by themselves.
  result =
    told[dfImage] + told[dfShading] + told[dfContent] + told[dfAnnotation] +
    max(told[dfText] + told[dfPattern], skipped[dkGlyphs]) + skipped[dkFill] +
    skipped[dkStroke] + skipped[dkImage] + skipped[dkShading]

proc thumbnail*(
    r: var PdfReader,
    page: PdfPage,
    width: Positive,
    fonts = StandIns(),
    maxPixels: Natural = 4_000_000,
    stop: PdfStop = nil,
): Pixels =
  ## Paints the page as a viewer shows it at first, `width` pixels wide and as high as its
  ## shape asks, at least 1, on white paper: red, green and blue, without alpha. It shows
  ## the layers that the file switches on, and the stamps and filled fields that show on
  ## the screen. `page` must come from the same reader.
  ##
  ## Many files name fonts such as Helvetica or Times and do not hold them. Their text is
  ## left out unless `fonts` gives the letters, as it does for `drawList`: pass
  ## `liberationFonts()` of `nimPDFio/standins`, read once for all pages, or fonts of your
  ## own.
  ##
  ## `missing` of the result is 0 when nothing was left out. It counts:
  ## - images that cannot be read, inline images, and images at a slant,
  ## - areas, lines, texts and stencils with a pattern, and shadings,
  ## - letters without a shape, as of a font that neither the file nor `fonts` holds, and
  ##   texts that should clip what follows,
  ## - content that cannot be unpacked,
  ## - annotations without a usable look, among them links that ask for a border, and form
  ##   fields whose look may be out of date.
  ##
  ## What `drawList` leaves out counts in a hidden layer too. What is shown in another way
  ## than the file means, such as a colour without its profile, does not count: the `notes`
  ## of `drawList` and the `faults` of `PageImages` tell of it.
  ##
  ## Lines less than a pixel wide are painted as `tlVisible` of `ThinLines` says. For
  ## another choice, paint the page with `picture`.
  ##
  ## Each image of the page is read once, and nothing is kept for the next call.
  ##
  ## Every error is a `PdfError`. Raises `PdfLimitError` with the limit `maxPixels`, before
  ## it reads anything, when the picture would have more pixels, as that of a page a hundred
  ## times as high as wide can, and `PdfValueError` when a side would have more than
  ## 2147483647 or the page is too large for its numbers. `stop` is asked as `drawList`,
  ## `load` and `picture` do, and ends the call with `PdfStoppedError`.
  try:
    let
      view = page.viewOf(width, maxPixels)
      layers = r.layers
      drawing = r.drawList(page, layers, fonts, stop)
      shown = drawing.list.shown(layers.states)
    var images = PageImages()
    images.load(r, drawing.list, shown, view, stop = stop)
    let painted = drawing.list.picture(images, shown, view, maxPixels, stop)
    result = Pixels(
      width: view.width,
      height: view.height,
      channels: 3,
      pixels: painted.onWhite(view),
      missing: countMissing(drawing.notes, painted.skipped),
    )
  except ValueError as error:
    # The view and the painter have it for a page box that no picture can be made of.
    raise newException(PdfValueError, error.msg, error)
