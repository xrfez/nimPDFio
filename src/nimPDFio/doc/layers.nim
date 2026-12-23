## Lists the layers of a file, which PDF calls optional content groups, and tells what a
## choice of them shows.

import std/[deques, hashes, sets, tables]
import ../[layerid, limits, objects, reader, textstring]
import ./[catalog, pages]

export layerid

type
  PdfLayer* = object ## One layer, with its state in the default configuration.
    id*: PdfRef ## The object that marked content names.
    name*: string ## Valid UTF-8. Empty when the file gives no usable name.
    on*: bool
    locked*: bool ## A viewer should not let the reader switch it.
    radioGroups*: seq[int] ## Indices into `PdfLayers.radioGroups`.
    entry*: int = -1 ## Index into `PdfLayers.panel`, or -1 when it is not shown there.

  PanelEntry* = object ## One line of a layer panel: a layer, or a label without one.
    layer*: LayerId = NoLayer ## `NoLayer` for a label.
    label*: string ## Valid UTF-8. Empty for a layer.
    parent*: int = -1 ## Index of the entry it stands below, or -1.

  PdfLayers* = object ## The layers of a file. Construct with `layers`.
    list*: seq[PdfLayer] ## A `LayerId` is an index into it.
    panel*: seq[PanelEntry] ## From top to bottom, so a parent comes before its children.
    radioGroups*: seq[seq[LayerId]] ## At most one layer of each should be on.
    configs*: seq[string]
      ## Names of the configurations besides the default one. Empty for one without a name.
    ids: Table[PdfRef, LayerId]

  LayerOp* = enum ## What a step of a `LayerRule` looks at.
    loLayer ## The switch of one layer.
    loAll ## Whether all earlier steps it names are true.
    loAny ## Whether at least one of them is.
    loNot ## Whether the one earlier step it names is false.

  LayerStep* = object ## One step of a `LayerRule`.
    op*: LayerOp
    layer*: LayerId = NoLayer ## For `loLayer` only.
    first*, count*: int32 ## For the others, a range of `LayerRule.args`.

  LayerRule* = object
    ## When something marked with an `/OC` entry shows. The last step decides. Without
    ## any step, as by default, it always shows. Construct with `layerRule`.
    steps*: seq[LayerStep] ## Each names only steps before it.
    args*: seq[int32] ## Indices into `steps`.

  Listing = object ## The layers while they are being read.
    layers: PdfLayers
    known: Table[PdfRef, LayerId]
      ## What other references in the lists led to, or `NoLayer`, so that a long list of
      ## one large object costs little.
    textBytes: int
    automatic: bool ## An /AS entry would change a state that is left alone.
    usage: seq[seq[string]]
      ## Keys of each layer's /Usage, in list order, so /AS does not look them up again.

  Found = object ## A value and, for notes, the number of the object it stands in.
    value: PdfObject
    num: int32

func `[]`*(layers: PdfLayers, id: LayerId): lent PdfLayer {.inline.} =
  ## Borrows a layer. `id` must come from the same file and not be `NoLayer`.
  layers.list[id.int]

func states*(layers: PdfLayers): seq[bool] =
  ## Returns which layers are on by default, one state per `LayerId`.
  result = newSeqOfCap[bool](layers.list.len)
  for layer in layers.list:
    result.add layer.on

proc peek(r: var PdfReader, value: PdfObject): PdfFound =
  ## Looks up a value the other layers can do without, so an object beyond a limit is
  ## noted and counts as null.
  try:
    result = r.lookUp(value)
  except PdfLimitError:
    # Only a reference can lead to an object that is too large.
    r.addNote(nkObjectUnreadable, value.refVal.num)
    result = PdfFound(id: value.refVal)

proc nameIn(r: var PdfReader, value: PdfObject): string =
  ## The bytes of a name, or an empty string for any other value.
  case value.kind
  of pkName:
    result = string(value.nameVal)
  of pkRef:
    let found = r.peek(value).value
    result =
      if found.kind == pkName:
        string(found.nameVal)
      else:
        ""
  else:
    result = ""

proc entry(r: var PdfReader, dict: PdfDict, key: string, holder: int32): Found =
  let found = r.lookUp(dict.getOrDefault(key))
  result = Found(value: found.value, num: holder)
  if found.id.num != 0:
    result.num = found.id.num

proc takeText(list: var Listing, r: var PdfReader, bytes: string, num: int32): string =
  ## Decodes a name or label. Many can refer to one long string, so their sum is bounded.
  if bytes.len > r.limits.maxLayerTextBytes - list.textBytes:
    raise limitError("maxLayerTextBytes")
  list.textBytes += bytes.len
  var decoded = decodeTextString(bytes)
  if decoded.repaired:
    r.addNote(nkLayerName, num)
  result = move(decoded.text)

const StateCategories = ["View", "Print", "Export", "Zoom", "Language", "User"]

func isStateCategory(name: string): bool =
  ## A viewer applies these. CreatorInfo and PageElement never change a state.
  name in StateCategories

proc usageKeys(r: var PdfReader, dict: PdfDict): seq[string] =
  ## Keys of /Usage, or none when it is absent or not a dictionary.
  result = @[]
  let usage = r.peek(dict.getOrDefault("Usage")).value
  if usage.kind == pkDict:
    for key, _ in usage.dictVal.pairs:
      result.add key

proc add(list: var Listing, r: var PdfReader, id: PdfRef, dict: PdfDict) =
  ## Adds a layer that is on and not in the panel.
  if list.layers.list.len >= r.limits.maxLayers:
    raise limitError("maxLayers")
  var layer = PdfLayer(id: id, on: true)
  let name = r.peek(dict.getOrDefault("Name")).value
  if name.kind == pkString:
    layer.name = list.takeText(r, name.strVal, id.num)
  else:
    r.addNote(nkLayerName, id.num)
  list.usage.add r.usageKeys(dict)
  list.layers.ids[id] = LayerId(list.layers.list.len)
  list.layers.list.add layer

proc readGroups(list: var Listing, r: var PdfReader, groups: PdfObject, num: int32) =
  ## Adds the layers of `/OCGs`, an array that stands in object `num`.
  var met: HashSet[PdfRef]
  for group in groups.arrayVal:
    if group.kind == pkRef and met.containsOrIncl(group.refVal):
      r.addNote(nkLayerRepeated, group.refVal.num)
    else:
      let found = r.peek(group)
      if found.id in list.layers.ids:
        r.addNote(nkLayerRepeated, found.id.num)
      elif found.id.num == 0 or found.value.kind != pkDict:
        # Content can name a layer only by its reference.
        r.addNote(nkLayerGroup, if found.id.num != 0: found.id.num else: num)
      else:
        if r.nameIn(found.value.dictVal.getOrDefault("Type")) != "OCG":
          r.addNote(nkLayerType, found.id.num)
        list.add(r, found.id, found.value.dictVal)

proc layerOf(
    r: var PdfReader,
    ids: Table[PdfRef, LayerId],
    known: var Table[PdfRef, LayerId],
    value: PdfObject,
): LayerId =
  ## The listed layer that `value` refers to, or `NoLayer`.
  result = NoLayer
  if value.kind == pkRef:
    let at = value.refVal
    if at in ids:
      result = ids.getOrDefault(at)
    elif at in known:
      result = known.getOrDefault(at)
    else:
      result = ids.getOrDefault(r.peek(value).id, NoLayer)
      known[at] = result

proc layersIn(list: var Listing, r: var PdfReader, group: Found): seq[LayerId] =
  ## The layers an array of a configuration names. Anything else in it is noted.
  result = @[]
  if group.value.kind == pkArray:
    for item in group.value.arrayVal:
      let id = r.layerOf(list.layers.ids, list.known, item)
      if id == NoLayer:
        r.addNote(nkLayerConfig, group.num)
      else:
        result.add id
  elif group.value.kind != pkNull:
    r.addNote(nkLayerConfig, group.num)

proc readStates(list: var Listing, r: var PdfReader, config: PdfDict, num: int32) =
  ## Reads `/BaseState`, then `/ON`, then `/OFF`, so a layer in both is off.
  let base = r.nameIn(config.getOrDefault("BaseState"))
  # /Unchanged has nothing before it here, so the layers are on as without an entry.
  if config.getOrDefault("BaseState").kind != pkNull and
      base notin ["ON", "OFF", "Unchanged"]:
    r.addNote(nkLayerConfig, num)
  for layer in list.layers.list.mitems:
    layer.on = base != "OFF"
  var switchedOn = newSeq[bool](list.layers.list.len)
  for id in list.layersIn(r, r.entry(config, "ON", num)):
    list.layers.list[id.int].on = true
    switchedOn[id.int] = true
  for id in list.layersIn(r, r.entry(config, "OFF", num)):
    list.layers.list[id.int].on = false
    if switchedOn[id.int]:
      r.addNote(nkLayerOnAndOff, list.layers.list[id.int].id.num)
  for id in list.layersIn(r, r.entry(config, "Locked", num)):
    list.layers.list[id.int].locked = true

proc readRadioGroups(list: var Listing, r: var PdfReader, config: PdfDict, num: int32) =
  let groups = r.entry(config, "RBGroups", num)
  if groups.value.kind == pkArray:
    var met: HashSet[PdfRef]
    for group in groups.value.arrayVal:
      if group.kind == pkRef and met.containsOrIncl(group.refVal):
        r.addNote(nkLayerRepeated, group.refVal.num)
      else:
        let found = r.peek(group)
        let holder = if found.id.num != 0: found.id.num else: groups.num
        let index = list.layers.radioGroups.len
        var members: seq[LayerId] = @[]
        if found.value.kind == pkNull:
          r.addNote(nkLayerConfig, holder)
        for id in list.layersIn(r, Found(value: found.value, num: holder)):
          # A layer named twice in this group has the group as its last one already.
          let last = list.layers.list[id.int].radioGroups.high
          if last < 0 or list.layers.list[id.int].radioGroups[last] != index:
            list.layers.list[id.int].radioGroups.add index
            members.add id
        if members.len > 0:
          list.layers.radioGroups.add members
  elif groups.value.kind != pkNull:
    r.addNote(nkLayerConfig, groups.num)

type
  OrderLevel = object ## An array of `/Order` while its items are being read.
    parent: int ## The panel entry its items stand below, or -1.
    outer: int ## The one its label stands below.
    last: int ## The layer before the current item, or -1.
    depth: int
    labelled: bool

  OrderWalk = object
    met: HashSet[PdfRef] ## Objects other than layers. Each is used once.

proc addEntry(list: var Listing, entry: sink PanelEntry): int =
  ## Returns the index of the entry.
  result = list.layers.panel.len
  list.layers.panel.add entry

proc readOrder(
  walk: var OrderWalk,
  list: var Listing,
  r: var PdfReader,
  items: PdfObject,
  num: int32,
  level: var OrderLevel,
) {.raises: [PdfError].}

proc addLayer(list: var Listing, r: var PdfReader, level: var OrderLevel, id: LayerId) =
  level.last = -1
  if list.layers[id].entry >= 0:
    r.addNote(nkLayerRepeated, list.layers[id].id.num)
  else:
    level.last = list.addEntry(PanelEntry(layer: id, parent: level.parent))
    list.layers.list[id.int].entry = level.last

proc addOrderItem(
    walk: var OrderWalk,
    list: var Listing,
    r: var PdfReader,
    item: PdfObject,
    num: int32,
    level: var OrderLevel,
    first: bool,
) =
  ## Adds a layer, a label or the array of either that `item` of object `num` is.
  case item.kind
  of pkRef:
    let at = item.refVal
    let id = list.layers.ids.getOrDefault(at, NoLayer)
    if id != NoLayer:
      list.addLayer(r, level, id)
    elif walk.met.containsOrIncl(at):
      r.addNote(nkLayerRepeated, at.num)
    else:
      let found = r.peek(item)
      if found.id != at and found.id.num != 0:
        walk.addOrderItem(list, r, toPdf(found.id), num, level, first)
      else:
        walk.addOrderItem(list, r, found.value, at.num, level, first)
  of pkArray:
    var inner = OrderLevel(
      parent: if level.last >= 0: level.last else: level.parent,
      outer: level.parent,
      last: -1,
      depth: level.depth + 1,
    )
    walk.readOrder(list, r, item, num, inner)
    if inner.labelled:
      # A labelled array is a collection of its own, not part of the layer before it.
      level.last = -1
  elif item.kind == pkString and first:
    let label = list.takeText(r, item.strVal, num)
    level.parent = list.addEntry(PanelEntry(label: label, parent: level.outer))
    level.labelled = true
  else:
    r.addNote(nkLayerOrder, num)

proc readOrder(
    walk: var OrderWalk,
    list: var Listing,
    r: var PdfReader,
    items: PdfObject,
    num: int32,
    level: var OrderLevel,
) =
  if level.depth > r.limits.maxLayerDepth:
    raise limitError("maxLayerDepth")
  for i, item in items.arrayVal:
    walk.addOrderItem(list, r, item, num, level, first = i == 0)

proc readPanel(list: var Listing, r: var PdfReader, config: PdfDict, num: int32) =
  let order = r.lookUp(config.getOrDefault("Order"))
  let holder = if order.id.num != 0: order.id.num else: num
  if order.value.kind == pkArray:
    var walk = OrderWalk()
    walk.met.incl order.id
    var level = OrderLevel(parent: -1, outer: -1, last: -1, depth: 1)
    walk.readOrder(list, r, order.value, holder, level)
  elif order.value.kind != pkNull:
    r.addNote(nkLayerConfig, holder)

proc readConfigNames(
    list: var Listing, r: var PdfReader, properties: PdfDict, num: int32
) =
  let configs = r.entry(properties, "Configs", num)
  if configs.value.kind == pkArray:
    var met: HashSet[PdfRef]
    for config in configs.value.arrayVal:
      if config.kind == pkRef and met.containsOrIncl(config.refVal):
        r.addNote(nkLayerRepeated, config.refVal.num)
      else:
        let found = r.peek(config)
        let holder = if found.id.num != 0: found.id.num else: configs.num
        if found.value.kind == pkDict:
          let name = r.peek(found.value.dictVal.getOrDefault("Name")).value
          if name.kind == pkString:
            list.layers.configs.add list.takeText(r, name.strVal, holder)
          else:
            if name.kind != pkNull:
              r.addNote(nkLayerName, holder)
            list.layers.configs.add ""
        else:
          r.addNote(nkLayerConfig, holder)
  elif configs.value.kind != pkNull:
    r.addNote(nkLayerConfig, configs.num)

proc anyLayerHas(list: var Listing, name: string): bool =
  result = false
  for cats in list.usage:
    if name in cats:
      result = true
      break

proc namedLayerHas(
    list: var Listing, r: var PdfReader, groups: PdfObject, name: string
): bool =
  result = false
  if groups.kind == pkArray:
    for item in groups.arrayVal:
      let id = r.layerOf(list.layers.ids, list.known, item)
      if id != NoLayer:
        if name in list.usage[id.int]:
          result = true
          break

proc categoryPresent(
    list: var Listing, r: var PdfReader, app: PdfDict, name: string
): bool =
  ## Every listed layer when /OCGs is absent, else only the groups it names.
  if "OCGs" notin app:
    result = list.anyLayerHas(name)
  else:
    let groups = r.peek(app.getOrDefault("OCGs")).value
    result = list.namedLayerHas(r, groups, name)

proc categoryNames(r: var PdfReader, value: PdfObject): seq[string] =
  result = @[]
  if value.kind == pkArray:
    for item in value.arrayVal:
      result.add r.nameIn(item)
  elif value.kind == pkName or value.kind == pkRef:
    result.add r.nameIn(value)

proc readAutomatic(list: var Listing, r: var PdfReader, config: PdfDict) =
  ## An /AS entry that names a category a group has would change a state we leave.
  let apps = r.peek(config.getOrDefault("AS")).value
  if apps.kind == pkArray:
    for item in apps.arrayVal:
      if not list.automatic:
        let found = r.peek(item)
        if found.value.kind == pkDict:
          let category = r.peek(found.value.dictVal.getOrDefault("Category")).value
          for name in r.categoryNames(category):
            if not list.automatic:
              if isStateCategory(name):
                if list.categoryPresent(r, found.value.dictVal, name):
                  list.automatic = true

proc readProperties(list: var Listing, r: var PdfReader, catalog: PdfCatalog) =
  ## Reads what `/OCProperties` lists. A file without that entry has no such list.
  let properties = r.entry(catalog.dict, "OCProperties", catalog.id.num)
  if properties.value.kind == pkDict:
    let groups = r.entry(properties.value.dictVal, "OCGs", properties.num)
    if groups.value.kind == pkArray:
      list.readGroups(r, groups.value, groups.num)
    else:
      r.addNote(nkLayerList, groups.num)
    let config = r.entry(properties.value.dictVal, "D", properties.num)
    if config.value.kind == pkDict:
      list.readStates(r, config.value.dictVal, config.num)
      list.readRadioGroups(r, config.value.dictVal, config.num)
      list.readPanel(r, config.value.dictVal, config.num)
      list.readAutomatic(r, config.value.dictVal)
    else:
      r.addNote(nkLayerConfig, config.num)
    list.readConfigNames(r, properties.value.dictVal, properties.num)
  elif catalog.dict.getOrDefault("OCProperties").kind != pkNull:
    r.addNote(nkLayerList, properties.num)

# Some programs mark content with layers and leave out /OCProperties, or list only some
# of the layers. The rest can be told only from the resources that name them.

type
  MetAs = enum ## What an object was met as. A damaged file can use one in two ways.
    maResources
    maProperties
    maMark
    maXObjects
    maXObject

  Search = object
    met: HashSet[(MetAs, PdfRef)]
    xObjects: Deque[tuple[id: PdfRef, depth: int]] ## Still to be looked at.
    looked: int

proc meet(
    search: var Search, r: var PdfReader, role: MetAs, value: PdfObject
): PdfFound =
  ## Looks a value up, or returns a null for a reference met before in the same role.
  if value.kind == pkRef and search.met.containsOrIncl((role, value.refVal)):
    result = PdfFound()
  else:
    result = r.peek(value)

func isSpent(search: Search, limits: PdfLimits): bool =
  search.looked >= limits.maxLayerSearch

proc mayLook(search: var Search, r: var PdfReader, depth: int): bool =
  ## Counts one more thing to look at, and notes when a limit forbids it.
  result = not search.isSpent(r.limits) and depth <= r.limits.maxLayerDepth
  if result:
    inc search.looked
  else:
    r.addNote(nkLayerSearchCut)

proc addMarked(
    list: var Listing,
    r: var PdfReader,
    search: var Search,
    mark: PdfObject,
    num: int32,
    depth: int,
) =
  ## Adds the unlisted layers named by `mark`, which is a layer, a membership dictionary
  ## or a part of one, and stands in object `num`.
  if mark.kind in {pkRef, pkArray, pkDict} and search.mayLook(r, depth):
    case mark.kind
    of pkRef:
      let found = search.meet(r, maMark, mark)
      if found.value.kind == pkDict and
          r.nameIn(found.value.dictVal.getOrDefault("Type")) == "OCG":
        if found.id notin list.layers.ids:
          r.addNote(nkLayerUnlisted)
          list.add(r, found.id, found.value.dictVal)
      else:
        list.addMarked(r, search, found.value, found.id.num, depth + 1)
    of pkArray:
      for item in mark.arrayVal:
        list.addMarked(r, search, item, num, depth + 1)
    of pkDict:
      if r.nameIn(mark.dictVal.getOrDefault("Type")) == "OCG":
        r.addNote(nkLayerGroup, num)
      else:
        list.addMarked(r, search, mark.dictVal.getOrDefault("OCGs"), num, depth + 1)
        list.addMarked(r, search, mark.dictVal.getOrDefault("VE"), num, depth + 1)
    else:
      discard

proc searchResources(
    list: var Listing,
    r: var PdfReader,
    search: var Search,
    resources: PdfObject,
    num: int32,
    depth: int,
) =
  ## Adds the layers that resources name, and queues their XObjects.
  let found = search.meet(r, maResources, resources)
  if found.value.kind == pkDict:
    let holder = if found.id.num != 0: found.id.num else: num
    let marks =
      search.meet(r, maProperties, found.value.dictVal.getOrDefault("Properties"))
    if marks.value.kind == pkDict:
      let marksNum = if marks.id.num != 0: marks.id.num else: holder
      for _, mark in marks.value.dictVal:
        list.addMarked(r, search, mark, marksNum, 0)
    let drawn =
      search.meet(r, maXObjects, found.value.dictVal.getOrDefault("XObject")).value
    if drawn.kind == pkDict:
      for _, xObject in drawn.dictVal:
        if xObject.kind == pkRef and (maXObject, xObject.refVal) notin search.met and
            search.mayLook(r, depth + 1):
          search.xObjects.addLast (xObject.refVal, depth + 1)

proc searchXObjects(list: var Listing, r: var PdfReader, search: var Search) =
  ## Looks at the dictionaries of the queued images and forms, and of the forms in these.
  while search.xObjects.len > 0:
    let (id, depth) = search.xObjects.popFirst()
    let found = search.meet(r, maXObject, toPdf(id))
    if found.value.kind == pkStream:
      let dict = found.value.streamDict
      list.addMarked(r, search, dict.getOrDefault("OC"), found.id.num, 0)
      # Only a form has resources.
      list.searchResources(
        r, search, dict.getOrDefault("Resources"), found.id.num, depth
      )

proc searchPage(
    list: var Listing, r: var PdfReader, search: var Search, page: PdfPage
) =
  let own = page.dict.getOrDefault("Resources")
  if own.kind == pkRef and r.peek(own).value.kind == pkDict:
    # Pages often share theirs. The reference tells that they were looked at.
    list.searchResources(r, search, own, page.id.num, 0)
  else:
    list.searchResources(r, search, toPdf(page.resources), page.id.num, 0)
  list.searchXObjects(r, search)

proc searchPages(
    list: var Listing, r: var PdfReader, pages: PdfPages, look: openArray[int]
) =
  var search = Search()
  for i in look:
    if search.isSpent(r.limits):
      r.addNote(nkLayerSearchCut)
      break
    var page = PdfPage() # Without resources, should the page exceed a limit.
    try:
      page = r.page(pages, i)
    except PdfLimitError:
      r.addNote(nkLayerSearchCut)
    list.searchPage(r, search, page)

proc layers*(r: var PdfReader, pages: PdfPages, look: openArray[int]): PdfLayers =
  ## Lists the layers of a file, each once: those of `/OCProperties` in its order, then
  ## the unlisted ones that the pages numbered in `look`, from 0, use. These are found in
  ## the resources of the pages and of the form XObjects drawn there. They are on, not
  ## locked and not in the panel, and there is one note for all of them. No content is
  ## read. With an empty `look` nothing is searched.
  ## States, locks, panel and radio groups are those of the default configuration.
  ## When `/AS` names `View`, `Print`, `Export`, `Zoom`, `Language` or `User` and a
  ## group it applies to has that category in `/Usage`, a viewer would change that
  ## state. It is noted, not applied.
  ## What cannot be used is left out with a note. `pages` must come from the same reader.
  ## Raises `PdfSyntaxError` when the file has no catalog, `PdfError` when there is no
  ## such page, and `PdfLimitError` beyond `maxLayers`, `maxLayerDepth` levels of
  ## `/Order`, `maxLayerTextBytes`, or a limit in the lists of `/OCProperties`.
  var list = Listing()
  list.readProperties(r, r.catalog)
  list.searchPages(r, pages, look)
  if list.automatic:
    r.addNote(nkLayerAutomatic)
  result = move(list.layers)

proc layers*(r: var PdfReader): PdfLayers =
  ## Lists the layers of a file and searches all its pages for unlisted ones.
  ## Raises like `readPages` too.
  let pages = r.readPages
  var look = newSeqOfCap[int](pages.pageCount)
  for i in 0 ..< pages.pageCount:
    look.add i
  result = r.layers(pages, look)

# A rule is a list of steps instead of a tree, so that a part of an expression that is
# named many times is there once, and one pass from the first step to the last gives the
# answer.

const
  Unusable = -1'i32 ## Stands for a step where there is none.
  Unfinished = -2'i32 ## An expression whose parts are being read.

type RuleReader = object
  rule: LayerRule
  steps: Table[PdfRef, int32] ## The step each expression became, or one of the above.
  known: Table[PdfRef, LayerId]

proc addStep(b: var RuleReader, op: LayerOp, args: openArray[int32]): int32 =
  ## Returns the index of the step.
  result = int32(b.rule.steps.len)
  let first = int32(b.rule.args.len)
  b.rule.args.add args
  b.rule.steps.add LayerStep(op: op, first: first, count: int32(args.len))

proc addStep(b: var RuleReader, layer: LayerId): int32 =
  result = int32(b.rule.steps.len)
  b.rule.steps.add LayerStep(op: loLayer, layer: layer)

proc addExpression(
  b: var RuleReader,
  r: var PdfReader,
  layers: PdfLayers,
  parts: PdfObject,
  num: int32,
  depth: int,
): int32 {.raises: [PdfError].}

proc addOperand(
    b: var RuleReader,
    r: var PdfReader,
    layers: PdfLayers,
    operand: PdfObject,
    num: int32,
    depth: int,
): int32 =
  ## Adds a layer or an expression that stands in object `num`.
  result = Unusable
  case operand.kind
  of pkRef:
    let at = operand.refVal
    if at in layers.ids:
      result = b.addStep(layers.ids.getOrDefault(at))
    elif at in b.steps:
      result = b.steps.getOrDefault(at)
      if result == Unfinished:
        r.addNote(nkLayerRuleLoop, at.num)
        result = Unusable
    else:
      b.steps[at] = Unfinished
      let found = r.peek(operand)
      if found.id != at:
        result = b.addOperand(r, layers, toPdf(found.id), num, depth)
      else:
        result = b.addOperand(r, layers, found.value, at.num, depth)
      b.steps[at] = result
  of pkArray:
    result = b.addExpression(r, layers, operand, num, depth + 1)
  else:
    r.addNote(nkLayerRuleWrong, num)

proc addExpression(
    b: var RuleReader,
    r: var PdfReader,
    layers: PdfLayers,
    parts: PdfObject,
    num: int32,
    depth: int,
): int32 =
  ## Adds `[/And ...]`, `[/Or ...]` or `[/Not ...]`. An operand that cannot be used is
  ## left out, and an expression that has none left cannot be used either.
  if depth > r.limits.maxLayerDepth:
    raise limitError("maxLayerDepth")
  result = Unusable
  let name =
    if parts.arrayVal.len > 1:
      r.nameIn(parts.arrayVal[0])
    else:
      ""
  if name in ["And", "Or"] or (name == "Not" and parts.arrayVal.len == 2):
    var args: seq[int32] = @[]
    for i in 1 .. parts.arrayVal.high:
      let step = b.addOperand(r, layers, parts.arrayVal[i], num, depth)
      if step != Unusable:
        args.add step
    if args.len > 0:
      let op =
        case name
        of "And": loAll
        of "Or": loAny
        else: loNot
      result = b.addStep(op, args)
  else:
    r.addNote(nkLayerRuleWrong, num)

proc addMembers(
    b: var RuleReader, r: var PdfReader, layers: PdfLayers, dict: PdfDict, num: int32
) =
  ## Adds what `/P` says about `/OCGs`, which is one layer or an array of them.
  let policy = r.nameIn(dict.getOrDefault("P"))
  if dict.getOrDefault("P").kind != pkNull and
      policy notin ["AllOn", "AnyOn", "AnyOff", "AllOff"]:
    r.addNote(nkLayerRuleWrong, num)
  let groups = dict.getOrDefault("OCGs")
  var args: seq[int32] = @[]
  let only = r.layerOf(layers.ids, b.known, groups)
  if only != NoLayer:
    args.add b.addStep(only)
  else:
    let found = r.peek(groups)
    let holder = if found.id.num != 0: found.id.num else: num
    if found.value.kind == pkArray:
      for group in found.value.arrayVal:
        let layer = r.layerOf(layers.ids, b.known, group)
        if layer == NoLayer:
          r.addNote(nkLayerRuleWrong, holder)
        else:
          args.add b.addStep(layer)
    elif groups.kind != pkNull:
      r.addNote(nkLayerRuleWrong, holder)
  if args.len > 0:
    case policy
    of "AllOn":
      discard b.addStep(loAll, args)
    of "AnyOff":
      discard b.addStep(loNot, [b.addStep(loAll, args)])
    of "AllOff":
      discard b.addStep(loNot, [b.addStep(loAny, args)])
    else:
      discard b.addStep(loAny, args)

proc isMembership(r: var PdfReader, dict: PdfDict, num: int32): bool =
  ## Tells a membership dictionary by its `/Type`, or with a note by its entries.
  let name = r.nameIn(dict.getOrDefault("Type"))
  result = name == "OCMD"
  if name notin ["OCMD", "OCG"] and ("OCGs" in dict or "VE" in dict):
    r.addNote(nkLayerType, num)
    result = true

proc layerRule*(
    r: var PdfReader, layers: PdfLayers, oc: PdfObject, holder = 0'i32
): LayerRule =
  ## Reads the value of an `/OC` entry, or of the entry of `/Properties` that marked
  ## content names: a layer, or a membership dictionary with `/VE` or with `/P` and
  ## `/OCGs`. Pass it as written, since only the reference tells which layer it is.
  ## `layers` must come from the same reader. Notes on a value that is written in place
  ## have the number `holder`, that of the object it stands in.
  ## `/VE` wins over `/P`, unless nothing in it can be used. What cannot be used, and a
  ## layer that `layers` lacks, is left out with a note. When nothing is left, and for a
  ## null, the rule always shows.
  ## Raises `PdfLimitError` for an expression of more than `maxLayerDepth` levels.
  var b = RuleReader()
  let layer = r.layerOf(layers.ids, b.known, oc)
  if layer != NoLayer:
    discard b.addStep(layer)
  elif oc.kind != pkNull:
    let found = r.peek(oc)
    let num = if found.id.num != 0: found.id.num else: holder
    if found.value.kind == pkDict and r.isMembership(found.value.dictVal, num):
      let expression = found.value.dictVal.getOrDefault("VE")
      if expression.kind == pkNull or
          b.addOperand(r, layers, expression, num, 0) == Unusable:
        # An expression that cannot be used has added no step.
        b.addMembers(r, layers, found.value.dictVal, num)
    else:
      r.addNote(nkLayerRuleWrong, num)
  result = move(b.rule)

func visible*(rule: LayerRule, states: openArray[bool]): bool =
  ## Tells whether content under this rule shows when the layers are switched as `states`
  ## says, one per `LayerId`. A layer beyond the end of `states` is off.
  result = true
  var values = newSeq[bool](rule.steps.len)
  for i, step in rule.steps:
    case step.op
    of loLayer:
      let layer = step.layer.int
      result = layer in 0 ..< states.len and states[layer]
    of loAll, loAny:
      let sought = step.op == loAny
      result = not sought
      for j in step.first ..< step.first + step.count:
        if values[rule.args[j]] == sought:
          result = sought
          break
    of loNot:
      result = not values[rule.args[step.first]]
    values[i] = result
