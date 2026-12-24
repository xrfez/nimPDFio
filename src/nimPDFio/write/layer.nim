## Describes layers as PDF optional content groups and names them by handles. A
## document writes them with `addLayer`, and the list that a viewer shows with `finish`.

import std/[algorithm, atomics, tables]
import ../[limits, objects, textstring]

type
  LayerHandle* = object
    ## Stands for one layer of one document, from `addLayer`. A plain value to copy,
    ## compare and hand to other threads. The default value stands for no layer.
    id: uint64

  Layer* = object ## Where a layer stands in the list, and how a file opens with it.
    parent: int ## Its place among the layers of the document, or -1.
    depth: int ## Levels of the list down to it, 1 for a layer without a parent.
    visible, locked: bool

  DocumentLayers* = object ## The layers of one document in the order of adding.
    list: seq[tuple[layer: Layer, group: PdfRef]]
    places: Table[LayerHandle, int]

var lastId: Atomic[uint64]

proc nextLayerHandle(): LayerHandle =
  # Unlike any other in this process, so that a document knows its own from those of
  # another document. Nothing of it is written to a file.
  LayerHandle(id: lastId.fetchAdd(1, moRelaxed) + 1)

func len*(layers: DocumentLayers): int {.inline.} =
  ## Returns how many layers the document has.
  layers.list.len

func group*(layers: DocumentLayers, handle: LayerHandle): PdfRef =
  ## Returns the object of a layer, or the absent reference for a handle that is none
  ## of this document's.
  let place = layers.places.getOrDefault(handle, -1)
  result =
    if place >= 0:
      layers.list[place].group
    else:
      PdfRef()

func initLayer*(
    layers: DocumentLayers, visible, locked: bool, parent: LayerHandle
): Layer =
  ## Prepares a layer that stands below `parent` in the list, or at its top level
  ## without one. Raises `PdfValueError` when the parent is not in this document, and
  ## for a level below the 64th, which `layers` would refuse to read.
  result = Layer(parent: -1, depth: 1, visible: visible, locked: locked)
  if parent != LayerHandle():
    result.parent = layers.places.getOrDefault(parent, -1)
    if result.parent < 0:
      raise
        newException(PdfValueError, "the parent of a PDF layer is not in this document")
    result.depth = layers.list[result.parent].layer.depth + 1
    if result.depth > MaxPdfDepth:
      raise newException(
        PdfValueError,
        "PDF layer more than " & $MaxPdfDepth & " levels deep in the list",
      )

proc add*(layers: var DocumentLayers, layer: Layer, group: PdfRef): LayerHandle =
  ## Lists a layer that the document has written as the object `group`.
  result = nextLayerHandle()
  layers.places[result] = layers.list.len
  layers.list.add (layer, group)

proc layerGroup*(name: string): PdfObject =
  ## Describes a layer. Raises `PdfValueError` for a name that PDF text cannot hold.
  toPdf(
    initPdfDict(
      @[("Type", toPdf(PdfName("OCG"))), ("Name", toPdf(encodeTextString(name)))]
    )
  )

func order*(layers: DocumentLayers): PdfObject =
  ## The list as a viewer shows it: each layer, followed by an array of those below it.
  # Children come after their parent, so from last to first each has all of its own when
  # it goes to its parent. Each level is thus gathered back to front.
  var levels = newSeq[seq[PdfObject]](layers.len + 1) # The top one, then one a layer.
  for place in countdown(layers.list.high, 0):
    let (layer, group) = layers.list[place]
    var below = move(levels[place + 1])
    if below.len > 0:
      below.reverse()
      levels[layer.parent + 1].add toPdf(below)
    levels[layer.parent + 1].add toPdf(group)
  levels[0].reverse()
  result = toPdf(move(levels[0]))

proc properties*(layers: DocumentLayers, order: PdfRef): PdfObject =
  ## Describes all layers for the catalog: which there are, which start hidden, which
  ## are locked, and the object that holds their `order`.
  var groups, hidden, locked: seq[PdfObject]
  for (layer, group) in layers.list:
    groups.add toPdf(group)
    if not layer.visible:
      hidden.add toPdf(group)
    if layer.locked:
      locked.add toPdf(group)
  var config = PdfDict()
  config["Order"] = toPdf(order)
  if hidden.len > 0:
    config["OFF"] = toPdf(hidden)
  if locked.len > 0:
    config["Locked"] = toPdf(locked)
  result = toPdf(initPdfDict(@[("OCGs", toPdf(groups)), ("D", toPdf(config))]))
