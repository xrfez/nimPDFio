## Reads the text of the pages of a file, and finds a text in them.

import ./[geometry, limits, objects, reader]
import ./doc/[layers, pages]
import ./draw/[find, interpret, list, words]

type
  FilePageText* = object ## The text of a page of a file, as `pageTexts` gives it.
    page*: int ## Counted from 0, as in `page(r, pages, i)`.
    content*: PageText ## `text`, `words`, `lines` and `notes` give its parts too.
    failed*: string ## Why the page could not be read. Empty when it could.

  FileTextMatch* = object ## One place in a file where a text stands.
    page*: int ## Counted from 0, as in `page(r, pages, i)`.
    first*, len*: int32 ## Its bytes in the `text` of the page, as in `TextMatch`.
    quads*: seq[Quad]
      ## One for each line it stands on, around the whole words that it touches there.

proc textOf(
    r: var PdfReader, page: PdfPage, layers: PdfLayers, rules: TextRules, stop: PdfStop
): PageText =
  let list = r.drawList(page, layers, stop = stop).list
  result = list.pageText(
    list.shown(layers.states), rules, list.clips[WholePage.int].box, r.limits, stop
  )

proc text*(
    r: var PdfReader, page: PdfPage, rules = TextRules(), stop: PdfStop = nil
): PageText =
  ## The words and lines of a page as a viewer shows it at first: with the layers that the
  ## file switches on, and with the text of stamps, filled form fields and other annotations
  ## that show on the screen, after that of the page. `page` must come from the same reader.
  ##
  ## A page without text, such as a scan, gives an empty `text` and no error. `notes` tells
  ## what is guessed or left out, but not of text whose font cannot be read, which is
  ## missing. `drawList` counts that as `dfText`.
  ##
  ## Looks through all pages of the file for its layers each time. `pageTexts` does so once.
  ##
  ## Every error is a `PdfError`: `PdfLimitError` when the text passes `maxTextBytes` or
  ## the page another limit, and `PdfStoppedError` when `stop` returns true.
  result = r.textOf(page, r.layers, rules, stop)

proc readText(
    r: var PdfReader,
    pages: PdfPages,
    i: int,
    layers: PdfLayers,
    rules: TextRules,
    stop: PdfStop,
): FilePageText =
  result = FilePageText(page: i)
  try:
    result.content = r.textOf(r.page(pages, i), layers, rules, stop)
  except PdfLimitError:
    raise
  except PdfStoppedError:
    raise # Not joined with the one above: `Exception` would be inferred then.
  except PdfError as error:
    result.failed = error.msg

iterator pageTexts*(
    r: var PdfReader, rules = TextRules(), stop: PdfStop = nil
): FilePageText =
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

func text*(p: FilePageText): lent string {.inline.} =
  ## The text of the page, as in `PageText`.
  result = p.content.text

func words*(p: FilePageText): lent seq[Word] {.inline.} =
  ## The words in the order of the text.
  result = p.content.words

func lines*(p: FilePageText): lent seq[TextLine] {.inline.} =
  ## The lines in the order of the text.
  result = p.content.lines

func notes*(p: FilePageText): lent seq[TextNote] {.inline.} =
  ## What is guessed, left out or given otherwise.
  result = p.content.notes

func findText*(p: FilePageText, what: string, find = FindRules()): seq[FileTextMatch] =
  ## Every place of `what` on the page, by the rules of `findText` for a `PageText`.
  result = @[]
  for match in p.content.findText(what, find):
    result.add FileTextMatch(
      page: p.page, first: match.first, len: match.len, quads: match.quads
    )

proc findText*(
    r: var PdfReader,
    what: string,
    find = FindRules(),
    rules = TextRules(),
    stop: PdfStop = nil,
): seq[FileTextMatch] =
  ## Every place of `what` in the file, page by page. Reads all pages: to find several
  ## texts, go through `pageTexts` once and search each page.
  ##
  ## A page that cannot be read has no places, and nothing here tells of it. `failed` of
  ## `pageTexts` does. Raises like `pageTexts`.
  result = @[]
  for page in r.pageTexts(rules, stop):
    result.add page.findText(what, find)
