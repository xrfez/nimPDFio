## Reads the text of the pages of a file, and finds a text in them.

import ./[limits, objects, reader]
import ./doc/[layers, pages]
import ./draw/[find, interpret, list, words]

proc isTold(l: DrawList, run: GlyphRun, stop: PdfStop, work: var int): bool =
  ## Whether `dfText` counts a text although its letters are in the list: one that should
  ## clip what follows it, or that paints a letter whose shape is not known, as in any font
  ## that is not in the file. That such a text also lost a letter, as one placed too far
  ## out for a float32, cannot be told from the list.
  const Unpainted = 3
  result = run.mode > Unpainted
  if run.mode < Unpainted:
    var i = run.first
    while not result and i < run.first + run.count:
      stop.checkStop(work)
      inc work
      result = l.glyphInfo[l.glyphs[i].info].outline < 0
      inc i

proc skipped(l: DrawList, notes: openArray[DrawNote], stop: PdfStop): int =
  ## How many texts and streams of content `drawList` left out.
  result = 0
  for note in notes:
    if note.feature in {dfText, dfContent}:
      result += note.count
  if result > 0:
    var work = 0
    for run in l.runs:
      result -= l.isTold(run, stop, work).int

proc textOf(
    r: var PdfReader, page: PdfPage, layers: PdfLayers, rules: TextRules, stop: PdfStop
): PageText =
  let drawing = r.drawList(page, layers, stop = stop)
  result = drawing.list.pageText(
    drawing.list.shown(layers.states),
    rules,
    drawing.list.clips[WholePage.int].box,
    r.limits,
    stop,
  )
  let count = drawing.list.skipped(drawing.notes, stop)
  if count > 0:
    result.notes.add TextNote(kind: tnSkipped, count: count)

proc text*(
    r: var PdfReader, page: PdfPage, rules = TextRules(), stop: PdfStop = nil
): PageText =
  ## The words and lines of a page as a viewer shows it at first: with the layers that the
  ## file switches on, and with the text of stamps, filled form fields and other annotations
  ## that show on the screen, after that of the page. `page` must come from the same reader.
  ##
  ## A page without text, such as a scan, gives an empty `text` and no error. `notes` tells
  ## what is guessed or left out. `tnSkipped` counts each operator whose text has no usable
  ## font or that loses letters too far out for a `float32` (when the font is not in the
  ## file, only if all are lost), and each stream or form that cannot be unpacked, the look
  ## of an annotation among them, which may hold text or not, also in a layer that is
  ## switched off. It counts nothing that hides no text: a damaged operator, a form that
  ## draws itself, and an annotation without a look for its state, or with one that has no
  ## place on the page. `drawList` of `nimPDFio/draw/interpret` tells of those. A stream
  ## whose data is cut or damaged is used as far as it unpacks, and `notes` of the reader
  ## says so. No note tells of text that a pattern paints.
  ##
  ## `page` of the result is found by the page's `id`: of a page that is listed twice it is
  ## the first, and it is -1 for one that has no object of its own.
  ##
  ## Looks through all pages of the file for its layers each time. `pageTexts` does so once.
  ##
  ## Every error is a `PdfError`: `PdfLimitError` when the text passes `maxTextBytes` or
  ## the page another limit, and `PdfStoppedError` when `stop` returns true.
  result = r.textOf(page, r.layers, rules, stop)
  result.page = r.readPages.find(page.id)

proc readText(
    r: var PdfReader,
    pages: PdfPages,
    i: int,
    layers: PdfLayers,
    rules: TextRules,
    stop: PdfStop,
): PageText =
  try:
    result = r.textOf(r.page(pages, i), layers, rules, stop)
  except PdfLimitError:
    raise
  except PdfStoppedError:
    raise # Not joined with the one above: `Exception` would be inferred then.
  except PdfError as error:
    result = PageText(failed: error.msg)
  result.page = i

iterator pageTexts*(
    r: var PdfReader, rules = TextRules(), stop: PdfStop = nil
): PageText =
  ## The text of each page in turn, as `text` gives it, holding one page at a time.
  ##
  ## A page that cannot be read comes without text and says why in `failed`, and the next
  ## one follows. A passed limit and a `stop` that returns true end the loop with
  ## `PdfLimitError` and `PdfStoppedError`. `stop` is not asked while the pages and layers
  ## of the file are listed, before the first page.
  let
    pages = r.readPages
    layers = r.layers
  for i in 0 ..< pages.pageCount:
    yield r.readText(pages, i, layers, rules, stop)

proc findText*(
    r: var PdfReader,
    what: string,
    find = FindRules(),
    rules = TextRules(),
    stop: PdfStop = nil,
): seq[TextMatch] =
  ## Every place of `what` in the file, page by page. Reads all pages: to find several
  ## texts, go through `pageTexts` once and search each page.
  ##
  ## A page that cannot be read has no places, and nothing here tells of it. `failed` of
  ## `pageTexts` does. Raises like `pageTexts`.
  result = @[]
  for page in r.pageTexts(rules, stop):
    result.add page.findText(what, find)
