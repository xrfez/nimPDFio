## Describes links as PDF annotations, and keeps the object of each page that one leads to.

import std/[options, parseutils, sequtils, strutils, tables]
from std/unicode import validateUtf8
import ../[filewriter, objects, places, textstring]
from ../geometry import PageSize

type
  LinkKind = enum
    lkNone
    lkWeb
    lkPage

  LinkTarget* = object
    ## Where a link leads, from `toWeb` or `toPage`. The default value leads nowhere, and
    ## `Content.link` refuses it.
    kind: LinkKind
    address: string ## In the bytes of the file.
    page: int
    place: PagePlace

  Link* = object
    ## A rectangle of a page that leads somewhere. Construct with `initLink`.
    left, bottom, right, top: float64
    target: LinkTarget
    text: string ## In the bytes of the file.

  PageAhead = object ## A page that a link names before it comes.
    id: PdfRef
    holder: int ## The page with the first such link.

  PageRefs* = object ## The objects of a document's pages, by their numbers from 0.
    added: seq[PdfRef]
    ahead: Table[int, PageAhead]

func inFile(address: string): string =
  ## The address in ASCII, as the format wants it.
  result = newStringOfCap(address.len)
  for i, c in address:
    # U+0080 to U+009F are controls too. Valid UTF-8 has a byte behind this one.
    if c in {'\0' .. '\x1F', '\x7F'} or (c == '\xC2' and address[i + 1] < '\xA0'):
      raise newException(
        PdfValueError, "PDF link address with a control character at byte " & $i
      )
    elif c in {' ', '\x80' .. '\xFF'}:
      result.add '%'
      result.add toHex(ord(c), 2)
    else:
      result.add c

func toWeb*(address: string): LinkTarget =
  ## Leads to a web address, or to another one with a scheme, such as `mailto:` or `tel:`.
  ## Spaces and characters beyond ASCII are written as `%XX` for each byte. All else stays
  ## as given, also a `%XX` in it.
  ##
  ## Raises `PdfValueError` for an address that is empty, malformed UTF-8, has a control
  ## character or no scheme, and for `javascript:` in any case of letters.
  if address.len == 0:
    raise newException(PdfValueError, "PDF link address is empty")
  let bad = address.validateUtf8
  if bad >= 0:
    raise
      newException(PdfValueError, "PDF link address with invalid UTF-8 at byte " & $bad)
  result = LinkTarget(kind: lkWeb, address: address.inFile)
  let length = address.skipWhile(Letters + Digits + {'+', '-', '.'})
  if address[0] notin Letters or length == address.len or address[length] != ':':
    raise newException(
      PdfValueError, "PDF link address without a scheme: write https:// before it"
    )
  if cmpIgnoreCase(address.substr(0, length - 1), "javascript") == 0:
    raise newException(PdfValueError, "PDF link address with javascript:")

func check(place: PagePlace) =
  ## Refuses numbers that the file could not hold, or would leave out.
  var given = 0
  for (name, number) in {
    "left": place.left,
    "bottom": place.bottom,
    "right": place.right,
    "top": place.top,
    "zoom": place.zoom,
  }:
    if number.isSome:
      inc given
      if not (abs(number.get) <= 1e12):
        raise newException(
          PdfValueError, "PDF place " & name & " outside -1e12..1e12: " & $number.get
        )
  if place.zoom.get(1) <= 0:
    raise newException(PdfValueError, "PDF place zoom not above 0: " & $place.zoom.get)
  let written = place.toArray.countIt(it.kind == pkReal)
  if written != given or (place.view == pvFitR and written != 4):
    raise newException(
      PdfValueError,
      "PDF place with numbers that do not fit its view, " & $place.view &
        ": see PlaceView",
    )

func toPage*(number: int, place = PagePlace()): LinkTarget =
  ## Leads to a page of the same document by its number from 0, in the order of adding. It
  ## may come later: `finish` raises when it never came. `place` says how the page opens.
  ## By default the viewer keeps its zoom.
  ##
  ## Raises `PdfValueError` for a negative number, and for a `place` with a number beyond
  ## 1e12 or not finite, a zoom that is not above 0, a number that its `view` does not
  ## name, or `pvFitR` without all four sides.
  if number < 0:
    raise newException(PdfValueError, "PDF link to a negative page number: " & $number)
  place.check()
  result = LinkTarget(kind: lkPage, page: number, place: place)

proc initLink*(x, y, width, height: float64, target: LinkTarget, text: string): Link =
  ## Describes a link over a rectangle, whose numbers the caller has checked. Raises
  ## `PdfValueError` for a target that is none, for a size that is lost beside a corner
  ## far out, and for a text that PDF cannot hold.
  if target.kind == lkNone:
    raise newException(PdfValueError, "PDF link without a target: use toWeb or toPage")
  result = Link(left: x, bottom: y, right: x + width, top: y + height, target: target)
  if result.right == x or result.top == y:
    raise newException(PdfValueError, "PDF link too small for a corner so far out")
  if text.len > 0:
    result.text = encodeTextString(text)

func checkOn*(links: openArray[Link], size: PageSize) =
  ## Raises `PdfValueError` for a link of which nothing is on a page of `size`.
  for i, link in links:
    if link.right <= 0 or link.top <= 0 or link.left >= size.width or
        link.bottom >= size.height:
      raise newException(
        PdfValueError,
        "PDF link wholly outside its page: link " & $(i + 1) & " of the page",
      )

func len*(pages: PageRefs): int {.inline.} =
  ## Returns how many pages were added.
  pages.added.len

proc add*(pages: var PageRefs, w: var PdfWriter): PdfRef =
  ## Counts the next page, and returns the object to write it to.
  let number = pages.added.len
  var early: PageAhead
  if pages.ahead.pop(number, early):
    result = early.id
  else:
    result = w.reserve()
  pages.added.add result

proc find(pages: var PageRefs, w: var PdfWriter, number: int): PdfRef =
  ## The object of a page that the page added last leads to.
  if number < pages.added.len:
    result = pages.added[number]
  else:
    result = pages.ahead.getOrDefault(number).id
    if result.num == 0:
      result = w.reserve()
      pages.ahead[number] = PageAhead(id: result, holder: pages.added.high)

proc writeLinks*(
    pages: var PageRefs, w: var PdfWriter, links: openArray[Link]
): seq[PdfObject] =
  ## Writes the links of the page added last, and returns its `/Annots`.
  # Objects of their own, since the structure of a tagged file can name nothing else.
  result = newSeqOfCap[PdfObject](links.len)
  for link in links:
    var dict = PdfDict()
    dict["Type"] = toPdf(PdfName("Annot"))
    dict["Subtype"] = toPdf(PdfName("Link"))
    dict["Rect"] =
      toPdf(@[toPdf(link.left), toPdf(link.bottom), toPdf(link.right), toPdf(link.top)])
    # Some viewers paint a black box round a link that says nothing of its border.
    dict["Border"] = toPdf(@[toPdf(0), toPdf(0), toPdf(0)])
    dict["F"] = toPdf(4) # Printed, as an archive file must say of each annotation.
    if link.text.len > 0:
      dict["Contents"] = toPdf(link.text)
    if link.target.kind == lkWeb:
      var action = PdfDict()
      action["S"] = toPdf(PdfName("URI"))
      action["URI"] = toPdf(link.target.address)
      dict["A"] = toPdf(action)
    else:
      var place = link.target.place.toArray
      place[0] = toPdf(pages.find(w, link.target.page))
      dict["Dest"] = toPdf(place)
    result.add toPdf(w.add(toPdf(dict)))

func requireAll*(pages: PageRefs) =
  ## Raises `PdfValueError` when a link leads to a page that never came.
  if pages.ahead.len > 0:
    # Objects are numbered in the order in which links first named them.
    var first = (id: int32.high, holder: 0, page: 0)
    for number, page in pages.ahead:
      first = min(first, (page.id.num, page.holder, number))
    raise newException(
      PdfValueError,
      "PDF link on page " & $first.holder & " leads to page " & $first.page &
        ", but the document has " & $pages.len & " pages (counted from 0)",
    )
