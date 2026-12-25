## Layers in a written file, read back by this library. Before there were any, `addLayer`
## did not compile.
## Each of these was taken out alone and failed the block named after it:
## a change of the state refused on a layer outside `saved` (stateNeedsSaved) and allowed
## on one inside (severalPages), the refusal of a foreign parent and of a foreign handle,
## and both before anything is written (unknownHandle), the 64 levels (levels), the state
## check of `addLayer` (closedDocument), dropping the layers of a discarded block
## (exceptions), comparing layers in `==` (layersCompared), /OCProperties only in a file
## with layers (withoutLayers), /Properties only on a page with layers (pageOfOperators),
## an array only below a layer with children (orderOfAdding), /OFF, /Locked and `EMC`
## (mapOfThreeLayers), one Content at both ends of a block and the refusal of an open one
## (blocksDoNotCross). Numbering handles for each document apart let a foreign handle draw
## on another layer (unknownHandle). Looking each name of a page up among all before it
## failed growth.
## Runs alone: that the work grows in step with the number of layers is measured in time.
##
## Seen to fail, for how work grows, with a look at all layers when one is added: growth.

import std/[assertions, monotimes, sequtils, strutils, times]
import checksums/md5
import nimPDFio
import nimPDFio/draw/[interpret, list]

const Sheet = PageSize(width: 200, height: 100)

template refusal(body: untyped): string =
  ## The message of the `PdfValueError` that `body` raises.
  var message = ""
  try:
    body
  except PdfValueError as e:
    message = e.msg
  doAssert message.len > 0, "not refused"
  message

proc finished(doc: var PdfDocument): string =
  doc.finish()
  doc.take()

func listed(known: PdfLayers): seq[string] =
  ## The lines of the list, each with the names of the layers above it.
  result = @[]
  for entry in known.panel:
    let name = known[entry.layer].name
    result.add(
      if entry.parent >= 0:
        result[entry.parent] & "/" & name
      else:
        name
    )

proc shownItems(r: var PdfReader, page: int, on: openArray[bool]): seq[int] =
  ## Which items of a page's drawing list show, from 0.
  let known = r.layers
  let drawing = r.drawList(r.page(r.readPages, page), known)
  doAssert drawing.notes.len == 0
  let shown = drawing.list.shown(on)
  result = @[]
  for i, item in drawing.list.items:
    if shown[item.vis.int]:
      result.add i

block mapOfThreeLayers:
  var doc = initPdfDocument()
  let
    roads = doc.addLayer("Roads")
    names = doc.addLayer("Names", visible = false, parent = roads)
    frame = doc.addLayer("Frame", locked = true)
  var c: Content
  c.layer(roads):
    c.line(1, 2, 3, 4, 1)
    c.layer(names):
      c.line(5, 6, 7, 8, 1)
  c.layer(names):
    c.line(5, 6, 7, 8, 1)
  c.layer(frame):
    c.line(1, 1, 9, 9, 1)
  c.line(0, 0, 9, 9, 1)
  doAssert c.bytes ==
    "/OC /L1 BDC\nq 1 w 1 2 m 3 4 l S Q\n/OC /L2 BDC\nq 1 w 5 6 m 7 8 l S Q\nEMC\nEMC\n" &
    "/OC /L2 BDC\nq 1 w 5 6 m 7 8 l S Q\nEMC\n/OC /L3 BDC\nq 1 w 1 1 m 9 9 l S Q\nEMC\n" &
    "q 1 w 0 0 m 9 9 l S Q\n", c.bytes
  doAssert c.layers == @[roads, names, frame]
  doc.addPage(Sheet, c)
  var r = openPdf(doc.finished)
  let known = r.layers
  doAssert known.list.mapIt(it.name) == @["Roads", "Names", "Frame"]
  doAssert known.listed == @["Roads", "Roads/Names", "Frame"]
  doAssert known.states == @[true, false, true]
  doAssert known.list.mapIt(it.locked) == @[false, false, true]
  for i, layer in known.list:
    let rule = r.layerRule(known, toPdf(layer.id))
    doAssert rule.visible(known.states) == known.states[i]
  # Drawn outside its parent's block, a child shows without the parent.
  doAssert r.shownItems(0, known.states) == @[0, 3, 4]
  doAssert r.shownItems(0, [true, true, true]) == @[0, 1, 2, 3, 4]
  doAssert r.shownItems(0, [false, true, false]) == @[2, 4]
  doAssert r.notes.len == 0, $r.notes

block orderOfAdding:
  # Children are added after layers that stand behind them in the list.
  var doc = initPdfDocument()
  let a = doc.addLayer("a")
  let b = doc.addLayer("b")
  let c = doc.addLayer("c", parent = a)
  discard doc.addLayer("d", parent = b)
  discard doc.addLayer("e", parent = a)
  discard doc.addLayer("f", parent = c)
  discard doc.addLayer("g")
  doc.addPage(Sheet, "")
  let pdf = doc.finished
  doAssert "[1 0 R [3 0 R [6 0 R] 5 0 R] 2 0 R [4 0 R] 7 0 R]" in pdf, "the list"
  var r = openPdf(pdf)
  let known = r.layers
  doAssert known.listed == @["a", "a/c", "a/c/f", "a/e", "b", "b/d", "g"], $known.listed
  # The layers themselves keep the order of adding.
  doAssert known.list.mapIt(it.name).join == "abcdefg"
  doAssert r.notes.len == 0, $r.notes

block severalPages:
  var doc = initPdfDocument()
  let
    unused = doc.addLayer("unused", visible = false)
    land = doc.addLayer("land")
    sea = doc.addLayer("sea")
  for (first, second) in [(land, sea), (sea, land)]:
    var c: Content
    c.saved:
      c.layer(first):
        c.setFill(rgb(1, 0, 0)) # Stays in force to the end of the `saved` block.
        c.line(0, 0, 1, 1, 1)
      c.setLine(2)
    c.layer(second):
      c.saved:
        c.setLine(3)
        c.line(0, 0, 1, 1, 1)
    doAssert c.bytes ==
      "q\n/OC /L1 BDC\n1 0 0 rg\nq 1 w 0 0 m 1 1 l S Q\nEMC\n2 w 0 J 0 j 10 M\nQ\n" &
      "/OC /L2 BDC\nq\n3 w 0 J 0 j 10 M\nq 1 w 0 0 m 1 1 l S Q\nQ\nEMC\n", c.bytes
    doc.addPage(Sheet, c)
  doAssert unused notin [land, sea, LayerHandle()]
  let pdf = doc.finished
  doAssert pdf.count("/Type/OCG") == 3, "a layer is written once"
  doAssert "/Properties<</L1 2 0 R/L2 3 0 R>>" in pdf
  doAssert "/Properties<</L1 3 0 R/L2 2 0 R>>" in pdf
  var r = openPdf(pdf)
  doAssert r.layers.listed == @["unused", "land", "sea"]
  doAssert r.shownItems(0, [false, true, false]) == @[0]
  doAssert r.shownItems(1, [false, true, false]) == @[1]

block oddNames:
  let long = "Straße ".repeat(200_000)
  let given =
    @["", "a\0b", "Дороги 道路 😀", "Roads", "Roads", "(\\)\r\n", long]
  doAssert long.len > 1 shl 20
  var doc = initPdfDocument()
  for name in given:
    discard doc.addLayer(name)
  doc.addPage(Sheet, "")
  var r = openPdf(doc.finished)
  doAssert r.layers.list.mapIt(it.name) == given
  doAssert r.notes.len == 0, $r.notes

block refusedNames:
  var doc = initPdfDocument()
  discard doc.take()
  for name in ["\xFF", "a\eb"]:
    let message = refusal:
      discard doc.addLayer(name)
    doAssert "byte 0" in message or "byte 1" in message, message
  doAssert doc.take() == "", "a refused layer was written"
  discard doc.addLayer("a")
  doAssert doc.take().startsWith("1 0 obj\n"), "a refused layer took a number"
  doc.addPage(Sheet, "")
  doAssert "/OCGs[1 0 R]/D" in doc.finished, "a refused layer is listed"

block unknownHandle:
  var doc, other = initPdfDocument()
  let
    known = doc.addLayer("known")
    foreign = other.addLayer("foreign")
  discard doc.take()
  let message = refusal:
    discard doc.addLayer("lost", parent = foreign)
  doAssert message == "the parent of a PDF layer is not in this document", message
  for handle in [foreign, LayerHandle()]:
    var c: Content
    c.text(1, 1, sfCourier, 8, "a font to write")
    c.layer(known):
      c.layer(handle):
        c.line(0, 0, 1, 1, 1)
    let message = refusal:
      doc.addPage(Sheet, c)
    doAssert message ==
      "PDF page draws on a layer that is not in this document: layer 2 of the page",
      message
  doAssert doc.take() == "", "part of something refused was written"

block sameLayerInside:
  var doc = initPdfDocument()
  let one = doc.addLayer("one")
  var c: Content
  c.layer(one):
    c.layer(one):
      c.line(0, 0, 1, 1, 1)
    c.line(0, 0, 1, 1, 1)
  doAssert c.bytes ==
    "/OC /L1 BDC\n/OC /L1 BDC\nq 1 w 0 0 m 1 1 l S Q\nEMC\nq 1 w 0 0 m 1 1 l S Q\nEMC\n"
  doc.addPage(Sheet, c)
  var r = openPdf(doc.finished)
  doAssert r.shownItems(0, [false]).len == 0
  doAssert r.shownItems(0, [true]) == @[0, 1]

proc leaveEarly(c: var Content, handle: LayerHandle, how: int) =
  for _ in 0 .. 1:
    c.layer(handle):
      c.line(0, 0, 1, 1, 1)
      case how
      of 0:
        break
      of 1:
        return
      else:
        raise newException(IOError, "not from drawing")

block exceptions:
  var doc = initPdfDocument()
  let
    before = doc.addLayer("before")
    dropped = doc.addLayer("dropped")
  var c: Content
  c.layer(before):
    c.line(0, 0, 1, 1, 1)
  let kept = c
  let message = refusal:
    c.layer(dropped):
      c.text(0, 0, sfCourier, 8, "a font")
      c.layer(before):
        c.line(0, 0, 1, 1, NaN)
  doAssert "line width" in message, message
  doAssert c == kept, "a discarded block left something"
  doAssert c.layers == @[before], "a discarded block left its layer"
  # Its number is free again.
  let after = doc.addLayer("after")
  c.layer(after):
    discard
  doAssert c.bytes == kept.bytes & "/OC /L2 BDC\nEMC\n"
  # As with `saved`, what was drawn stays when the block is left in another way.
  for how in 0 .. 2:
    var early: Content
    try:
      early.leaveEarly(before, how)
    except IOError:
      doAssert how == 2
    doAssert early == kept, "left by " & $how

block layersCompared:
  # The same operators on another layer are another drawing.
  var doc = initPdfDocument()
  var a, b: Content
  a.layer(doc.addLayer("a")):
    discard
  b.layer(doc.addLayer("b")):
    discard
  doAssert a.bytes == b.bytes and a != b

block blocksDoNotCross:
  var doc = initPdfDocument()
  let one = doc.addLayer("one")
  const Changed =
    " changed inside the block: it ended on another Content than it began on"
  var pages: array[2, Content]
  var k = 0
  var message = refusal:
    pages[k].layer(one):
      k = 1
  doAssert message == "the target of layer" & Changed, message
  message = refusal:
    doc.addPage(Sheet, pages[0])
  doAssert message == "unfinished PDF graphics state: a layer block is still open",
    message
  # Where the other page has a block open too, the layer does not end that one.
  var both: array[2, Content]
  k = 0
  message = refusal:
    both[1].saved:
      both[k].layer(one):
        k = 1
  doAssert message == "the target of layer" & Changed, message

block stateNeedsSaved:
  # A layer saves no drawing state, so a change in it would have no end.
  var doc = initPdfDocument()
  let one = doc.addLayer("one")
  var c: Content
  let message = refusal:
    c.layer(one):
      c.setFill(rgb(1, 0, 0))
  doAssert message == "change PDF graphics state inside saved", message
  c.saved:
    c.layer(one):
      c.layer(one):
        c.setFill(rgb(1, 0, 0))
  doAssert "rg" in c.bytes

block levels:
  # 64 levels are what `layers` reads.
  var doc = initPdfDocument()
  var last = LayerHandle()
  for level in 1 .. 64:
    last = doc.addLayer($level, parent = last)
  discard doc.take()
  let message = refusal:
    discard doc.addLayer("65", parent = last)
  doAssert message == "PDF layer more than 64 levels deep in the list", message
  doAssert doc.take() == ""

  var deep = initPdfDocument()
  last = LayerHandle()
  for level in 1 .. 64:
    last = deep.addLayer($level, parent = last)
  deep.addPage(Sheet, "")
  var r = openPdf(deep.finished)
  let known = r.layers
  doAssert known.panel.high == 63
  doAssert known.listed[^1] == toSeq(1 .. 64).join("/")

block closedDocument:
  var doc = initPdfDocument()
  doc.addPage(Sheet, "")
  doc.finish()
  # The state is checked before the name.
  doAssertRaises AssertionDefect:
    discard doc.addLayer("\xFF")

block pageOfOperators:
  var doc = initPdfDocument()
  discard doc.addLayer("one")
  doc.addPage(Sheet, "/OC /L1 BDC 0 0 m 1 1 l S EMC")
  let pdf = doc.finished
  doAssert "/Properties" notin pdf

block withoutLayers:
  var doc = initPdfDocument("Plain")
  let dot = doc.addImage(1, 1, 3, "abc")
  for page in 1 .. 2:
    var c: Content
    c.saved:
      c.setOpacity(fill = 0.5)
      c.setFill(rgb(1, 0, 0))
      c.text(10, 20, sfHelvetica, 12, "Page " & $page)
    c.line(1, 2, 3, 4, 1)
    c.image(dot, 50, 50, 10, 10)
    doc.addPage(Sheet, c)
  doc.addPage(Sheet, "0 0 m 9 9 l S")
  let pdf = doc.finished
  # Taken from the library as it was before it wrote layers.
  let pinned = (pdf.len, getMD5(pdf))
  doAssert pinned == (1584, "81be8baa7a5f26ae1b17eb2468af08f6"), $pinned

proc layered(count, used: int, nested: bool): string =
  ## A file of `count` layers, the first `used` of them on one page.
  var doc = initPdfDocument()
  var c: Content
  var parent = LayerHandle()
  for i in 0 ..< count:
    let handle = doc.addLayer("Layer " & $i, visible = i mod 2 == 0, parent = parent)
    if nested and i == 0:
      parent = handle
    if i < used:
      c.layer(handle):
        c.line(0, 0, 1, 1, 1)
  doc.addPage(Sheet, c)
  result = doc.finished

block manyLayers:
  let pdf = layered(100_000, 10_000, nested = false)
  var r = openPdf(pdf)
  let known = r.layers
  doAssert known.list.len == 100_000 and known.panel.len == 100_000
  doAssert known.list[99_999].name == "Layer 99999" and not known.list[99_999].on
  doAssert r.shownItems(0, known.states).len == 5_000

proc fastest(count, used: int, nested: bool): float =
  ## The least seconds of three runs, which other work on the machine disturbs least.
  result = Inf
  for _ in 1 .. 3:
    let start = getMonoTime()
    doAssert layered(count, used, nested).len > 0
    result = min(result, inMicroseconds(getMonoTime() - start).float / 1e6)

block growth:
  # On the clock, as only a count inside the comparing of layers would see each look at
  # all the others. 64 times the layers may take ten times 64 as long; that takes 4096.
  for (what, small, large, used, nested) in [
    ("in the file", 1_000, 64_000, false, false),
    ("below one layer", 1_000, 64_000, false, true),
    ("on one page", 1_000, 64_000, true, false),
  ]:
    let
      few = fastest(small, if used: small else: 0, nested)
      many = fastest(large, if used: large else: 0, nested)
    doAssert many < 640 * few + 0.05, what & ": " & $few & " s, then " & $many & " s"
