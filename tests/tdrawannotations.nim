## Before the looks were painted, the first case gave an empty list. Each line is one check
## taken out alone, or made to pass always, and the case that failed first.
##
## removed list told when wrong (annotwalk.nim:121): listsUnusable
## removed NoView on screen (annotwalk.nim:264): whichOnesShow
## removed Print when printing (annotwalk.nim:266): whichOnesShow
## removed Hidden (annotwalk.nim:268): whichOnesShow
## removed popup (annotwalk.nim:268): popups
## removed Invisible, only unknown kinds (annotwalk.nim:269): whichOnesShow
## removed Invisible hides (annotwalk.nim:269): unknownKinds
## removed auNone in isShown/drawList (interpret.nim:702): listsUnusable
## removed AcroForm is a dictionary (annotwalk.nim:277): placedByItsBox
## removed flag is a boolean (annotwalk.nim:279): staleFields
## removed AcroForm unreadable (annotwalk.nim:280): packedBeyondReach
## removed fault of the box told (annotwalk.nim:302): missingLooks
## removed fault of the state told (annotwalk.nim:302): states
## removed box is there (annotwalk.nim:303): missingLooks
## removed look is there (annotwalk.nim:303): states
## removed no /BM (annotwalk.nim:312): placedByItsBox
## removed /BM normal (annotwalk.nim:313): blendModes
## removed /BM compatible (annotwalk.nim:313): blendModes
## removed /BM is a name (annotwalk.nim:313): blendModes
## removed text upright (annotwalk.nim:306): uprightOnATurnedPage
## removed NoRotate upright (annotwalk.nim:306): uprightOnATurnedPage
## removed only on a turned page (annotwalk.nim:315): uprightOnATurnedPage
## removed only fields are stale (annotwalk.nim:315): staleFields
## removed only when the file says stale (annotwalk.nim:315): states
## removed matrix not flat (appearance.nim:31): looksUnusable
## removed placed matrix sound (appearance.nim:31): placementAlone
## removed form readable (interpret.nim:612): unpackableWithMore
## removed form has a box (interpret.nim:608): looksUnusable
## removed placement there (interpret.nim:610): looksUnusable
## removed place worked out before the look is read (interpret.nim:610): looksUnusable
## removed lacking without a place (interpret.nim:611): looksUnusable
## removed lacking cleared (interpret.nim:615): unpackableWithMore
## removed left out entry is lacking (interpret.nim:628): looksMended
## removed start anew (interpret.nim:589): contentFirst
## removed no /OC is no mark (interpret.nim:592): placedByItsBox
## removed blend told (interpret.nim:600): blendModes
## removed faulty form told (interpret.nim:598): looksMended
## removed list unreadable (interpret.nim:619): packedBeyondReach
## removed wrong list told (interpret.nim:621): listsUnusable
## removed entry is a dictionary (interpret.nim:630): listsUnusable
## removed entry unreadable (interpret.nim:638): packedBeyondReach
## removed holder of the entry (interpret.nim:635): notesNameTheObject
## removed look told as lacking (interpret.nim:641): looksUnusable
## removed lenient for looks (interpret.nim:703): packedBeyondReach
## removed only with annotations (interpret.nim:624): looksBegin
## removed defaults of the list (build.nim:89): looksBegin
## removed start of the looks (interpret.nim:625): contentFirst
## removed saved states (painter.nim:748): depthStartsAnew
## removed state (painter.nim:749): contentFirst
## removed marks of its own (interpret.nim:596): layersLeftOpen
## removed strict rule (visibility.nim:130): contentStaysStrict
## removed lenient rule (visibility.nim:130): packedBeyondReach
## removed strict value (resources.nim:147): contentStaysStrict
## removed note of a value (resources.nim:149): packedBeyondReach

import std/[assertions, options, sequtils, strformat, strutils]
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[appearance, interpret, list, words]
import nimPDFio/picture/picture
import ./fuzz/[fdocpages, fdrawpage]

const
  Stamp = "/Subtype/Stamp"
  Place = "/Rect[20 30 40 70]"
  Look = "/AP<</N 8 0 R>>" ## The first object of a test.
  Sheet = "/BBox[0 0 10 20]"
  Fill = "0 0 10 20 re f"
  Filled = "fill 0,0,0: 20 30 m 40 30 l 40 70 l 20 70 l h"
    ## `Fill` in a look with the box `Sheet`, twice as large at `Place`.
  Line = "0 0 m 9 9 l S"
  Lined = "stroke 0,0,0: 0 0 m 9 9 l" ## `Line` in the content of the page.

func stream(content: string, entries: string): string =
  &"<<{entries}/Length {content.len}>>stream\n{content}\nendstream"

func form(content = Fill, entries = Sheet): string =
  stream(content, "/Subtype/Form" & entries)

func entry(more = "", start = Stamp & Place & Look): string =
  "<<" & start & more & ">>"

func told(d: PageDrawing): string =
  d.notes.mapIt($it.count & " " & $it.feature).join(", ")

proc check(d: PageDrawing, items: openArray[string], notes = "", name = "") =
  doAssert d.text == @items, name & " gave " & $d.text
  doAssert d.told == notes, name & " told " & d.told

proc page(
    annots: string,
    objects: openArray[string] = [form()],
    content = "",
    use = auView,
    more = "",
    catalog = "",
    limits = PdfLimits(),
): PageDrawing =
  ## Draws a page with these entries in its `/Annots`, and `more` in the page itself.
  let file = pageFile(
    [content], DrawResources, objects, catalog, "/Annots[" & annots & "]" & more
  )
  var r = openPdf(file, limits)
  result = r.drawList(r.page(r.readPages, 0), r.layers, annotations = use)

func clip(d: PageDrawing, item = 0): Box =
  d.list.clips[d.list.items[item].clip.int].box

# Where a look goes

block placedByItsBox:
  page(entry()).check([Filled])
  # Neither corner of the box need be the origin, nor the first to be the lower left one.
  page(entry(), [form("6 8 m 7 9 l S", "/BBox[8 18 6 8]")]).check(
    ["stroke 0,0,0: 20 30 m 30 34 l"]
  )
  page(entry(start = Stamp & "/Rect[40 70 20 30]" & Look)).check([Filled])

block placedByItsMatrix:
  # A quarter turn: the box stands at -20 0 to 0 10, twice as large at 20 30 to 60 50.
  let turned = [form("0 0 m 10 0 l S", Sheet & "/Matrix[0 1 -1 0 0 0]")]
  page(entry(start = Stamp & "/Rect[20 30 60 50]" & Look), turned).check(
    ["stroke 0,0,0: 60 30 m 60 50 l"]
  )
  # A slanted square is 20 wide and 10 high, so the first number doubles.
  let slanted = [form("0 10 m 10 10 l S", "/BBox[0 0 10 10]/Matrix[1 0 1 1 0 0]")]
  page(entry(start = Stamp & "/Rect[0 0 40 10]" & Look), slanted).check(
    ["stroke 0,0,0: 20 10 m 40 10 l"]
  )
  # What the matrix scales or moves makes no difference in the end.
  for matrix in ["3 0 0 3 0 0", "1 0 0 1 7 -9", "0.5 0 0 4 1 1"]:
    page(entry(), [form(entries = Sheet & "/Matrix[" & matrix & "]")]).check([Filled])

block cutToItsBox:
  let d = page(entry(), [form("-50 -50 99 99 re f")])
  doAssert d.clip == Box(x0: 20, y0: 30, x1: 40, y1: 70), $d.clip

block placementAlone:
  func box(left, bottom, right, top: float64): PdfBox =
    PdfBox(left: left, bottom: bottom, right: right, top: top)

  let place = box(20, 30, 40, 70)
  doAssert placement(IdentityMatrix, box(0, 0, 10, 20), place) ==
    some(Matrix([2.0, 0, 0, 2, 20, 30]))
  doAssert placement([-1.0, 0, 0, 1, 0, 0], box(0, 0, 10, 20), place) ==
    some(Matrix([2.0, 0, 0, 2, 40, 30]))
  # The upright box around a flat look can have an area all the same.
  doAssert placement([1.0, 1, 1, 1, 0, 0], box(0, 0, 10, 20), place).isNone
  doAssert placement(IdentityMatrix, box(0, 0, 0, 20), place).isNone
  doAssert placement(IdentityMatrix, box(-1e308, 0, 1e308, 20), place).isNone
  doAssert placement(IdentityMatrix, box(0, 0, 1e-320, 20), place).isNone
  doAssert placement(IdentityMatrix, box(0, 0, 9, 9), box(-1e308, 0, 1e308, 9)).isNone

block thinLook:
  page(entry(), [form("0 0 .001 20 re f", "/BBox[0 0 .001 20]")]).check([Filled])

# Which ones, and in what order

block contentFirst:
  let d = page(
    "8 0 R 9 0 R 8 0 R",
    [
      "<<" & Stamp & Place & "/AP<</N 10 0 R>>>>",
      "<<" & Stamp & "/Rect[0 0 10 20]/AP<</N 11 0 R>>>>",
      form(),
      form("1 0 0 rg " & Fill),
    ],
    Line,
  )
  d.check([Lined, Filled, "fill 255,0,0: 0 0 m 10 0 l 10 20 l 0 20 l h", Filled])
  doAssert d.list.looksBegin == 1

block looksBegin:
  doAssert DrawList().looksBegin == int.high
  # Without annotations the list is no other than one that is made by hand.
  doAssert page("", content = Line).list.looksBegin == int.high
  doAssert page(entry(), content = Line, use = auNone).list.looksBegin == int.high
  # A look without any item, and one that begins with a group.
  doAssert page(entry(), [form("")], Line).list.looksBegin == 1
  let grouped =
    page(entry(), [form(entries = Sheet & "/Group<</S/Transparency/I true>>")])
  doAssert grouped.list.items[grouped.list.looksBegin].kind == dkGroupBegin

block whichOnesShow:
  for (entries, shows) in {
    "": (true, false),
    "/F 4": (true, true), # Print
    "/F 2": (false, false), # Hidden
    "/F 6": (false, false), # Hidden, Print
    "/F 32": (false, false), # NoView
    "/F 36": (false, true), # NoView, Print
    "/F 5": (true, true), # Invisible, but a stamp is known.
    "/F 8": (true, false), # NoZoom
    "/F/x": (true, false),
  }:
    for (use, isShown) in {auNone: false, auView: shows[0], auPrint: shows[1]}:
      let d = page(entry(entries), use = use)
      d.check((if isShown: @[Filled] else: @[]), "", entries & " " & $use)

block unknownKinds:
  const Rest = Place & Look
  for start in ["", "/Subtype/Hologram"]:
    page(entry(start = start & Rest)).check([Filled], "", start)
    page(entry("/F 1", start & Rest)).check([], "", start)

block popups:
  page(entry(start = "/Subtype/Popup" & Place & Look)).check([])
  page(entry(start = "/Subtype/Popup")).check([])

# Which look

block states:
  const Both = "/AP<</N<</Yes 8 0 R/Off 9 0 R>>>>"
  let objects = [form(), form(Line, "/BBox[0 0 10 20]")]
  func box(state: string, looks = Both): string =
    "<</Subtype/Widget" & Place & looks & state & ">>"

  page(box("/AS/Yes"), objects).check([Filled])
  page(box("/AS/Off"), objects).check(["stroke 0,0,0: 20 30 m 38 48 l"])
  # What is not there, or not named, is never guessed.
  for state in ["", "/AS/On", "/AS(Yes)", "/V/Yes"]:
    page(box(state), objects).check([], "1 annotations", state)
  const Ticked = "/AP<</N<</Yes 8 0 R>>>>"
  page(box("/AS/Off", Ticked), objects).check([])
  page(box("/AS/Off", "/AP<</N<</Off 7>>>>"), objects).check([], "1 annotations")
  # The state means nothing to a single look.
  page(box("/AS/No", Look), objects).check([Filled])

block missingLooks:
  for entries in [
    Place,
    Place & "/AP<<>>",
    Place & "/AP<</D 8 0 R/R 8 0 R>>",
    Place & "/AP 8 0 R",
    Place & "/AP<</N 99 0 R>>",
    Look,
    Look & "/Rect[1 2 3]",
    Look & "/Rect[1 2 3/x]",
  ]:
    page(entry(start = Stamp & entries)).check([], "1 annotations", entries)
  # Nothing is lacking where nothing would show.
  for entries in [Look & "/Rect[5 5 5 9]", "/Rect[5 5 9 5]", Place & "/F 2", "/F 34"]:
    page(entry(start = Stamp & entries)).check([], "", entries)

block links:
  const Link = "/Subtype/Link" & Place
  page(entry(start = Link)).check([], "1 annotations")
  page(entry(start = Link & "/BS<</W 0>>")).check([])
  page(entry(start = Link & "/Border[0 0 0]")).check([])
  page(entry(start = Link & Look)).check([Filled])

block looksUnusable:
  for look in [
    form(entries = ""),
    form(entries = "/BBox[0 0 10]"),
    form(entries = "/BBox[0 0 0 20]"),
    form(entries = "/BBox[0 5 10 5]"),
    form(entries = Sheet & "/Matrix[1 0 0 0 0 0]"),
    form(entries = Sheet & "/Matrix[1 1 1 1 0 0]"),
    # Scaled to its place, this one is no longer flat to the last bit.
    form(entries = Sheet & "/Matrix[3 15 9 45 0 0]"),
    form(entries = Sheet & "/Filter/Unheard"),
    form(entries = "/Filter/Unheard"),
    form(entries = "/BBox[0 0 0 20]/Filter/Unheard"),
    form(entries = Sheet & "/Matrix[1 0 0 0 0 0]/Filter/Unheard"),
  ]:
    # The others stay, and so does the page. A look that cannot be unpacked is told as
    # content, once: it may hold what a viewer shows. One without a place shows nowhere,
    # and is told as a readable one without a place is.
    let d = page(
      entry() & entry(start = Stamp & Place & "/AP<</N 9 0 R>>") & entry(),
      [form(), look],
      Line,
    )
    let notes =
      if look == form(entries = Sheet & "/Filter/Unheard"):
        "1 unreadable content streams"
      else:
        "1 annotations"
    d.check([Lined, Filled, Filled], notes, look)

block unpackableWithMore:
  # A note on a turned page and a look with a blend mode of its own would each be told
  # for more, were their look painted. It is not, so the one note says all.
  for annot in [entry(start = "/Subtype/Text" & Place & Look), entry("/BM/Multiply")]:
    var r = openPdf(
      pageFile(
        [Line],
        more = [form(entries = Sheet & "/Filter/Unheard")],
        page = "/Rotate 90/Annots[" & annot & "]",
      )
    )
    r.drawList(r.page(r.readPages, 0)).check(
      [Lined], "1 unreadable content streams", annot
    )

block looksMended:
  page(entry(), [form(entries = Sheet & "/Matrix[2 0 0 2]")]).check(
    [Filled], "1 annotations"
  )
  page(entry(), [form(entries = Sheet & "/Resources 5")]).check(
    [Filled], "1 annotations"
  )

block listsUnusable:
  proc withList(annots: string): PageDrawing =
    var r = openPdf(pageFile([Line], more = [form()], page = annots))
    r.drawList(r.page(r.readPages, 0))

  for annots in ["", "/Annots null", "/Annots[]"]:
    withList(annots).check([Lined], "", annots)
  for annots in ["/Annots<<>>", "/Annots 8 0 R", "/Annots 99 0 R", "/Annots 7"]:
    withList(annots).check([Lined], "1 annotations", annots)
  page(entry() & " null 99 0 R 7 8 0 R" & entry()).check(
    [Filled, Filled], "4 annotations"
  )
  page("7", use = auNone).check([])

# The state a look begins with

block pageLeftOpen:
  # Both the item and the clip are those of a page without content.
  let alone = page(entry(), [form("-9 -9 99 99 re f")])
  for content in [
    "q q q 3 0 0 3 9 9 cm", "3 0 0 3 9 9 cm", "0 0 1 1 re W n", "0 0 m 9 0 l 0 9 l W n",
    "q 0 0 1 1 re W n /Clear gs /Blend gs 1 0 0 rg", "BT /T0 9 Tf 5 5 Td 3 Tr",
    "/OC /L0 BDC /OC /L1 BDC", "BI /W 1", "BX",
  ]:
    let d = page(
      entry(),
      [form("-9 -9 99 99 re f")],
      content,
      catalog = "/OCProperties<</OCGs[11 0 R 12 0 R]/D<<>>>>",
    )
    doAssert d.text == alone.text, content & " gave " & $d.text
    doAssert d.clip == alone.clip, content & " cut to " & $d.clip
    doAssert d.list.items[0].vis == Always, content

block layersLeftOpen:
  # The same with layers that are there: objects 8 and 9.
  const Resources = "<</Properties<</A 8 0 R>>>>"
  var r = openPdf(
    pageFile(
      ["/OC /A BDC " & Line],
      Resources,
      ["<</Type/OCG/Name(a)>>", form()],
      "/OCProperties<</OCGs[8 0 R]/D<<>>>>",
      "/Annots[" & entry(start = Stamp & Place & "/AP<</N 9 0 R>>") & "]",
    )
  )
  let d = r.drawList(r.page(r.readPages, 0), r.layers)
  d.check([Lined, Filled])
  doAssert d.list.shown([false]) == @[true, false]
  doAssert d.list.items[0].vis != Always and d.list.items[1].vis == Always

block pathLeftOpen:
  # Counted once, and the path does not join the look.
  page(entry(), content = "0 0 m 9 9 l").check([Filled], "1 damaged operators")
  page("", content = "0 0 m 9 9 l").check([], "1 damaged operators")

block looksLeftOpen:
  # Neither what a look leaves open nor what it sets reaches the next one.
  let d = page(
    entry() & entry(start = Stamp & Place & "/AP<</N 9 0 R>>"),
    [form("q 1 0 0 rg 0 0 1 1 re W n 2 0 0 2 0 0 cm /T BMC"), form("0 0 99 99 re f")],
  )
  d.check(["fill 0,0,0: 20 30 m 218 30 l 218 228 l 20 228 l h"])
  doAssert d.clip == Box(x0: 20, y0: 30, x1: 40, y1: 70), $d.clip

block depthStartsAnew:
  let limits = PdfLimits(maxStateDepth: 3)
  page(entry(), content = "q q q", limits = limits).check([Filled])

block layersOfBoth:
  # What the annotation says and what its form says must both hold.
  let objects = [
    "<</Type/OCG/Name(a)>>",
    "<</Type/OCG/Name(b)>>",
    form(),
    form(entries = Sheet & "/OC 9 0 R"),
  ]
  for (annotation, look, states) in [
    ("", 10, [true, true, true]),
    ("/OC 8 0 R", 10, [true, false, true]),
    ("", 11, [true, true, false]),
    ("/OC 8 0 R", 11, [true, false, false]),
  ]:
    let d = page(
      entry(annotation, Stamp & Place & "/AP<</N " & $look & " 0 R>>"),
      objects,
      catalog = "/OCProperties<</OCGs[8 0 R 9 0 R]/D<<>>>>",
    )
    d.check([Filled], "", annotation)
    let vis = d.list.items[0].vis.int
    for i, on in [[true, true], [false, true], [true, false]]:
      doAssert d.list.shown(on)[vis] == states[i], annotation & $look & $on
  # One that names no layer always shows.
  page(entry("/OC 5 0 R")).check([Filled], "1 layers")

block lookDrawsItself:
  page(entry(), [form(Fill & " /F0 Do")]).check([Filled], "1 forms")

block ownNames:
  # A look without resources uses those of the page.
  page(entry(), [form("/Clear gs " & Fill)]).check(
    [Filled.replace("0,0,0", "0,0,0 at 0.25")]
  )

block textsAndImages:
  # The words of a look are in the list like those of the page.
  const Words = "BT /T5 10 Tf 0 5 Td (seen) Tj ET"
  let written = page(
    entry(), [form(Words, "/BBox[0 0 40 20]")], "BT /T5 10 Tf 5 90 Td (page) Tj ET"
  )
  doAssert written.list.pageText(written.list.shown([])).text == "page\n\nseen"

  # A red pixel, half seen through its soft mask, on the 20 by 40 units of the place.
  const Pixel = "/Subtype/Image/Width 1/Height 1/BitsPerComponent 8/ColorSpace"
  let file = pageFile(
    [""],
    more = [
      form("/I Do", "/BBox[0 0 1 1]/Resources<</XObject<</I 9 0 R>>>>"),
      stream("\xFF\0\0", Pixel & "/DeviceRGB/SMask 10 0 R"),
      stream("\x80", Pixel & "/DeviceGray"),
    ],
    page = "/Annots[" & entry() & "]",
  )
  var r = openPdf(file)
  let
    sheet = r.page(r.readPages, 0)
    drawing = r.drawList(sheet)
    view = initPictureView(sheet)
    shown = drawing.list.shown([])
  doAssert drawing.told == "" and drawing.list.sources.len == 1
  var images: PageImages
  images.load(r, drawing.list, shown, view)
  let painted = drawing.list.picture(images, shown, view, 100 * 100).rgba
  proc at(x, y: int): seq[uint8] =
    painted[4 * (100 * y + x) ..< 4 * (100 * y + x) + 4]

  doAssert at(20, 30) == @[128'u8, 0, 0, 128] and at(39, 69) == at(20, 30), $at(20, 30)
  doAssert at(19, 30) == @[0'u8, 0, 0, 0] and at(40, 69) == at(19, 30)

block standInRefused:
  # What the caller's own proc raises is no damage of the file.
  let
    file = pageFile(
      [""], more = [form("BT /T5 9 Tf (a) Tj ET")], page = "/Annots[" & entry() & "]"
    )
    fonts = StandIns(
      ask: proc(wish: FontWish): Option[StandIn] =
        raise newException(PdfUnsupportedError, "asked")
    )
  var r = openPdf(file)
  var said = ""
  try:
    discard r.drawList(r.page(r.readPages, 0), fonts = fonts)
  except PdfUnsupportedError as error:
    said = error.msg
  doAssert said == "asked"

block missingContents:
  let file = fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 100 100]>>",
      "<</Type/Page/Annots[5 0 R]/Rotate 90/UserUnit 2>>",
      "<</Type/Page/Annots[5 0 R]>>", # The annotation says it is the other page's.
      entry("/P 3 0 R", Stamp & Place & "/AP<</N 6 0 R>>"),
      form(),
    ]
  )
  var r = openPdf(file)
  let pages = r.readPages
  for i in 0 .. 1:
    # The list is in the page's own units, before any turn.
    r.drawList(r.page(pages, i)).check([Filled])

# Told until they are carried out

block uprightOnATurnedPage:
  for turn in [0, 90, 180, 270]:
    let
      more = "/Rotate " & $turn
      notes = if turn == 0: "" else: "1 annotations"
    page(entry(), more = more).check([Filled])
    page(entry("/F 16"), more = more).check([Filled], notes, more)
    page(entry(start = "/Subtype/Text" & Place & Look), more = more).check(
      [Filled], notes, more
    )

block blendModes:
  for (mode, notes) in {
    "null": "",
    "/Normal": "",
    "/Compatible": "",
    "/Multiply": "1 blend modes",
    "[/Normal]": "1 blend modes",
    "7": "1 blend modes",
  }:
    page(entry("/BM " & mode)).check([Filled], notes, mode)

block staleFields:
  const
    Field = "/Subtype/Widget" & Place & Look
    Stale = "/AcroForm<</NeedAppearances true>>"
  page(entry(start = Field), catalog = Stale).check([Filled], "1 annotations")
  page(entry(), catalog = Stale).check([Filled])
  page(entry("/F 2", Field), catalog = Stale).check([])
  for catalog in ["/AcroForm<</NeedAppearances false>>", "/AcroForm<<>>", "/AcroForm 7"]:
    page(entry(start = Field), catalog = catalog).check([Filled], "", catalog)

# Objects that nothing can unpack

func packedFile(objects: openArray[string], packed: openArray[int]): string =
  ## A file with a cross-reference stream. The objects `packed` lie in an object stream
  ## with an unknown filter.
  func bytes(value, count: int): string =
    for i in countdown(count - 1, 0):
      result.add char((value shr (8 * i)) and 255)

  let
    holder = objects.len + 1
    table = objects.len + 2
  result = "%PDF-1.7\n"
  var rows = bytes(0, 7)
  for i, text in objects:
    if i + 1 in packed:
      rows.add bytes(2, 1) & bytes(holder, 4) & bytes(packed.find(i + 1), 2)
    else:
      rows.add bytes(1, 1) & bytes(result.len, 4) & bytes(0, 2)
      result.add $(i + 1) & " 0 obj\n" & text & "\nendobj\n"
  rows.add bytes(1, 1) & bytes(result.len, 4) & bytes(0, 2)
  result.add $holder & " 0 obj\n" &
    stream("x", &"/Type/ObjStm/N {packed.len}/First 1/Filter/Unheard") & "\nendobj\n"
  let start = result.len
  rows.add bytes(1, 1) & bytes(start, 4) & bytes(0, 2)
  result.add $table & " 0 obj\n" &
    stream(rows, &"/Type/XRef/Size {table + 1}/W[1 4 2]/Root 1 0 R") &
    "\nendobj\nstartxref\n" & $start & "\n%%EOF\n"

proc packed(
    annots, more: string, catalog = "", use = auView, notes: openArray[PdfNote] = []
): PageDrawing =
  ## Draws a page whose object 5 cannot be unpacked, 6 is a layer, 7 a look with the
  ## entries `more` and 8 a sound one.
  let file = packedFile(
    [
      "<</Type/Catalog/Pages 2 0 R/OCProperties<</OCGs[6 0 R]/D<<>>>>" & catalog & ">>",
      "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 100 100]>>",
      "<</Type/Page/Contents 9 0 R/Annots" & annots & ">>",
      "null",
      "(packed)",
      "<</Type/OCG/Name(a)>>",
      form(entries = Sheet & more),
      form(),
      stream(Line, ""),
    ],
    [5],
  )
  var r = openPdf(file)
  result = r.drawList(r.page(r.readPages, 0), r.layers, annotations = use)
  doAssert notes.allIt(it in r.notes), "noted " & $r.notes

block notesNameTheObject:
  # A rule written in the annotation is noted under its number, or else that of the page.
  for (annots, objects, num) in [
    ("[" & entry("/OC 7") & "]", @[form()], 3'i32),
    ("[9 0 R]", @[form(), entry("/OC 7")], 9),
  ]:
    var r = openPdf(
      pageFile(
        [""],
        DrawResources,
        objects & @["<</Type/OCG/Name(a)>>"],
        &"/OCProperties<</OCGs[{FirstMore + objects.len} 0 R]/D<<>>>>",
        "/Annots" & annots,
      )
    )
    r.drawList(r.page(r.readPages, 0), r.layers).check([Filled], "1 layers")
    doAssert r.notes == @[PdfNote(what: nkLayerRuleWrong, num: num)], $r.notes

block contentStaysStrict:
  # What the content of the page itself lacks ends it as before.
  for names in ["ExtGState<</N 5 0 R>>", "Properties<</N<</Type/OCMD/P 5 0 R>>>>"]:
    let file = packedFile(
      [
        "<</Type/Catalog/Pages 2 0 R/OCProperties<</OCGs[7 0 R]/D<<>>>>>>",
        "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 100 100]>>",
        "<</Type/Page/Contents 4 0 R/Resources<</" & names & ">>>>",
        stream("/N gs /OC /N BDC", ""),
        "(packed)",
        form(),
        "<</Type/OCG/Name(a)>>",
      ],
      [5],
    )
    var r = openPdf(file)
    let known = r.layers
    doAssertRaises PdfUnsupportedError:
      discard r.drawList(r.page(r.readPages, 0), known)

block packedBeyondReach:
  const
    Sound = "<<" & Stamp & Place & "/AP<</N 8 0 R>>>>"
    Second = "/AP<</N 7 0 R>>"
  packed(" 5 0 R", "").check([Lined], "1 annotations")
  packed("[5 0 R" & Sound & "]", "").check([Lined, Filled], "1 annotations")
  for entries in [
    Place & "/AP 5 0 R",
    Place & "/AP<</N 5 0 R>>",
    "/Rect 5 0 R" & Second,
    Place & Second & "/F 5 0 R",
  ]:
    packed("[<<" & Stamp & entries & ">>" & Sound & "]", "").check(
      [Lined, Filled], "1 annotations", entries
    )
  # Of a look that needs such an object, what is sound stays.
  const First = "[<<" & Stamp & Place & Second & ">>" & Sound & "]"
  packed(First, "/Resources 5 0 R", notes = [PdfNote(what: nkObjectUnreadable, num: 5)])
    .check([Lined, Filled, Filled])
  packed(First, "/BBox 5 0 R").check([Lined, Filled], "1 annotations")
  packed(First, "/Group 5 0 R").check([Lined, Filled, Filled], "1 transparency groups")
  packed(First, "/OC<</Type/OCMD/OCGs[5 0 R]>>").check(
    [Lined, Filled, Filled], "1 layers"
  )
  packed(
    "[" & entry(start = "/Subtype/Widget" & Place & Second) & "]", "", "/AcroForm 5 0 R"
  )
    .check([Lined, Filled])

# What it may cost

block limitsPassed:
  limited("maxForms"):
    discard page(entry().repeat(3), limits = PdfLimits(maxForms: 2))
  page(entry().repeat(3), limits = PdfLimits(maxForms: 2), use = auNone).check([])
  limited("maxContentBytes"):
    discard page(
      entry(), [form(Fill & ' '.repeat(99))], limits = PdfLimits(maxContentBytes: 99)
    )
  limited("maxTargetBytes"):
    discard page(entry().repeat(9), limits = PdfLimits(maxTargetBytes: 999))
  limited("maxFormDepth"):
    discard page(entry(), [form("/F1 Do"), form()], limits = PdfLimits(maxFormDepth: 1))

block manyStamps:
  const Count = 10_000
  let shared = page(entry().repeat(Count))
  doAssert shared.list.items.len == Count and shared.told == ""
  var
    annots = ""
    looks: seq[string] = @[]
  for i in 0 ..< Count:
    annots.add entry(start = Stamp & Place & &"/AP<</N {FirstMore + i} 0 R>>")
    looks.add form()
  let own = page(annots, looks)
  doAssert own.text == shared.text and own.told == ""
