## Reads what a page draws: runs the operators of its content and of the forms in it, and
## lists the lines, areas, texts and images they paint, each with the layers that show it.

include ../buildmode

import std/[hashes, options, tables]
import ../[filters, geometry, limits, objects, reader]
import ../doc/[annotwalk, layers, nametree, pages]
from ../fonts/std14 import Std14Font
import ../text/standin
from ../paint/color import TintBudget
import
  ./[
    actualtext, appearance, build, colours, forms, list, painter, resources, scan,
    textpainter, textstate, visibility,
  ]

export AnnotationUse, DrawFeature, Std14Font
export standin except GlyphOutline, outline

const MaxEdge = 3.4e38 ## A page box may be larger than a float32 can say.

type
  DrawNote* = object ## Something that a drawing lacks or shows otherwise.
    feature*: DrawFeature
    count*: int ## How many operators, or streams for `dfContent`, asked for it.

  PageDrawing* = object ## What `drawList` found on a page.
    list*: DrawList
    notes*: seq[DrawNote] ## Each feature at most once, in the order of `DrawFeature`.

  Section = object ## What holds only within the content of the page or of one form.
    inImage: bool ## `BI` came, and the data after `ID` is still to come.
    compatible: int ## Open `BX` sections, in which unknown operators are allowed.
    place: TextPlace ## Where the text stands, which `q` and `Q` do not touch.

  MaskKey =
    tuple[
      form: PdfRef,
      owner: int32,
      matrix: Matrix,
      luminosity: bool,
      backdrop: uint8,
      transfer: seq[byte],
    ]

  MaskUse = object
    index: int32 = -1
    bounds: Box

  Interpreter = object
    painter: Painter
    text: TextPainter
    forms: Forms
    masks: Table[MaskKey, MaskUse]
    section: Section
    contentBytes: int ## Content of the page and of each form drawn so far.
    formsDrawn, formDepth: int
    name: string ## Used again for each name operand.
    stop: PdfStop
    operators: uint ## Shared by the page and all its forms.

# Layers

proc ruleOf(
    p: var Interpreter, r: var PdfReader, layers: PdfLayers, mark: var LayerMark
): VisId =
  ## The rule of a mark, which is told when it names no layer.
  result = p.painter.marks.ruleOf(p.painter.builder, r, layers, mark)
  if result == Always:
    p.painter.tell(dfLayer)

proc openMark(
    p: var Interpreter,
    r: var PdfReader,
    layers: PdfLayers,
    res: var Resources,
    s: ContentScanner,
): bool =
  ## Carries out `BDC`. Every tag has its `EMC`, though only `/OC` can hide something and
  ## only `/Span` puts a text behind letters. False when that text is faulty.
  var
    rule = Always
    actual = -1'i32
  result = true
  if s.readName(2, p.name):
    if p.name == "OC":
      if s.readName(1, p.name):
        rule = p.ruleOf(r, layers, res.mark(r, p.name))
      else:
        p.painter.tell(dfLayer)
    elif p.name == "Span" and p.painter.marks.actual < 0:
      result = p.painter.builder.readActual(r, res, s, p.name, actual)
  p.painter.marks.open(p.painter.builder, rule, actual)

# Forms and images

proc run(
  p: var Interpreter,
  r: var PdfReader,
  layers: PdfLayers,
  fonts: StandIns,
  res: var Resources,
  s: var ContentScanner,
) {.gcsafe, raises: [PdfError, ValueError].}
  ## Only the builder's refusal of unsound rules is a plain `ValueError`. None is made here.

proc countForm(p: var Interpreter, form: Form, limits: PdfLimits) =
  ## Forms that draw each other can ask for far more than the file holds.
  if p.formDepth >= limits.maxFormDepth:
    raise limitError("maxFormDepth")
  if p.formsDrawn >= limits.maxForms:
    raise limitError("maxForms")
  if form.content.len > limits.maxContentBytes - p.contentBytes:
    raise limitError("maxContentBytes")
  inc p.formsDrawn
  p.contentBytes += form.content.len

proc runForm(
    p: var Interpreter,
    r: var PdfReader,
    layers: PdfLayers,
    fonts: StandIns,
    form: Form,
    caller: var Resources,
    rule: VisId,
    asMask = false,
) =
  ## Draws a form that shows by `rule`. The state after it is the one before it.
  ## A form without its own dictionary uses `caller`, and does not keep those names.
  let
    marks = p.painter.marks.beginForm(p.painter.builder, rule, independent = asMask)
    floor = p.painter.beginForm(r.limits)
    section = p.section
    group = form.group.isGroup and (not asMask or form.group.knockout)
  if asMask:
    p.painter.freshState()
  if group:
    p.painter.beginGroup(asMask or form.group.isolated, form.group.knockout)
  p.section = Section()
  p.painter.transform(form.matrix)
  if form.box.isSome:
    p.painter.clipTo(form.box.get)
  form.running = true
  inc p.formDepth
  form.content.rewind()
  if form.resources == nil:
    p.run(r, layers, fonts, caller, form.content)
  else:
    p.run(r, layers, fonts, form.resources[], form.content)
  dec p.formDepth
  form.running = false
  p.section = section
  p.painter.endForm(floor)
  if group:
    p.painter.endGroup()
  p.painter.marks.endForm(marks)

proc drawForm(
    p: var Interpreter,
    r: var PdfReader,
    layers: PdfLayers,
    fonts: StandIns,
    id: PdfRef,
    caller: var Resources,
): bool =
  ## False when an entry of the form is left out.
  let form = p.forms.form(r, id)
  result = true
  if not form.readable:
    p.painter.tell(dfContent)
  elif form.running:
    if form.makesMask:
      form.maskCycle = true
    else:
      p.painter.tell(dfForm) # It would draw itself without an end.
  else:
    p.countForm(form, r.limits)
    if form.group.faulty:
      p.painter.tell(dfGroup)
    let rule =
      if form.mark.value.kind == pkNull:
        Always
      else:
        p.ruleOf(r, layers, form.mark)
    p.runForm(r, layers, fonts, form, caller, rule)
    result = not form.faulty

proc makeMask(
    p: var Interpreter,
    r: var PdfReader,
    layers: PdfLayers,
    fonts: StandIns,
    spec: MaskSpec,
    caller: var Resources,
): MaskUse =
  let form = p.forms.form(r, spec.group)
  result = MaskUse()
  if not form.running:
    let key: MaskKey = (
      spec.group,
      (if form.resources == nil: caller.owner else: 0'i32),
      p.painter.state.matrix,
      spec.mask.luminosity,
      spec.mask.backdrop,
      spec.mask.transfer,
    )
    result = p.masks.getOrDefault(key, MaskUse())
    if key notin p.masks:
      p.countForm(form, r.limits)
      let frame = p.painter.builder.beginPart()
      let path = p.painter.suspendPath()
      form.makesMask = true
      p.runForm(r, layers, fonts, form, caller, Always, asMask = true)
      form.makesMask = false
      p.painter.resumePath(path)
      var mask = spec.mask
      mask.content = p.painter.builder.endPart(frame, result.bounds)
      if not form.maskCycle:
        let outside = if mask.luminosity: mask.backdrop else: 0'u8
        let level =
          if mask.transfer.len == 0:
            outside
          else:
            mask.transfer[outside]
        if level != 0:
          result.bounds = p.painter.builder.pageBounds
        result.index = p.painter.builder.addMask(mask)
      form.maskCycle = false
      p.masks[key] = result

proc graphicsState(
    p: var Interpreter,
    r: var PdfReader,
    layers: PdfLayers,
    fonts: StandIns,
    res: var Resources,
    name: string,
): bool =
  template change(): untyped =
    res.stateChange(r, name)

  result = p.painter.apply(change, r.limits)
  case change.softMask.kind
  of pkDict:
    if change.maskSpec == nil:
      change.maskSpec = p.forms.maskSpec(r, res, change.softMask.dictVal)
    let spec = change.maskSpec
    var use = MaskUse()
    if spec.group.num != 0:
      use = p.makeMask(r, layers, fonts, spec, res)
    p.painter.setMask(use.index, use.bounds)
    if spec.faulty or use.index < 0:
      p.painter.tell(dfSoftMask)
  of pkName:
    if string(change.softMask.nameVal) == "None":
      p.painter.setMask(-1)
    else:
      p.painter.tell(dfSoftMask)
  else:
    discard

proc placeObject(
    p: var Interpreter,
    r: var PdfReader,
    layers: PdfLayers,
    fonts: StandIns,
    placed: var PlacedObject,
    res: var Resources,
): bool =
  ## Carries out `Do` with the resource it names.
  case placed.kind
  of xkImage:
    if p.painter.state.matrix.inverse.isSome:
      if placed.image.isSome:
        let rule =
          if placed.mark.value.kind == pkNull:
            Always
          else:
            p.ruleOf(r, layers, placed.mark)
        let ownMask = p.painter.hasMask() and placed.ownsMask(r, res)
        p.painter.marks.open(p.painter.builder, rule)
        p.painter.addImage(placed.image.get, ownMask)
        discard p.painter.marks.close()
      else:
        p.painter.tell(dfImage)
    result = true
  of xkForm:
    result = p.drawForm(r, layers, fonts, placed.id, res)
  of xkUnknown:
    result = false

proc skipImage(p: var Interpreter, s: var ContentScanner): bool =
  ## Carries out `ID`, which only has a meaning after `BI`.
  result = p.section.inImage
  if result:
    p.section.inImage = false
    p.painter.tell(dfImage)
    result = s.skipImageData()

# The operators

proc colourInSpace(
    p: var Interpreter,
    r: var PdfReader,
    res: var Resources,
    s: ContentScanner,
    operator: OperatorCode,
): bool =
  ## Carries out an operator that chooses a colour space, or a colour in it.
  # The file's own function for a spot colour can take half a millisecond each time.
  p.stop.checkStop()
  case operator
  of op"cs":
    p.painter.state.fill.selectSpace(r, res, s, p.name, p.painter.counts)
  of op"CS":
    p.painter.state.stroke.selectSpace(r, res, s, p.name, p.painter.counts)
  of op"sc", op"scn":
    p.painter.state.fill.setColour(s, res.tints, p.name, p.painter.counts)
  else:
    p.painter.state.stroke.setColour(s, res.tints, p.name, p.painter.counts)

func numbersNeeded(operator: OperatorCode): int =
  ## How many numbers an operator takes, or -1 for one that looks at its operands itself.
  case operator
  of op"q",
      op"Q",
      op"h",
      op"W",
      op"W*",
      op"n",
      op"S",
      op"s",
      op"f",
      op"F",
      op"f*",
      op"B",
      op"B*",
      op"b",
      op"b*",
      op"BT",
      op"ET",
      op"T*":
    0
  of op"w",
      op"J",
      op"j",
      op"M",
      op"g",
      op"G",
      op"Tc",
      op"Tw",
      op"Tz",
      op"TL",
      op"Tr",
      op"Ts":
    1
  of op"m", op"l", op"Td", op"TD":
    2
  of op"rg", op"RG":
    3
  of op"re", op"v", op"y", op"k", op"K":
    4
  of op"c", op"cm", op"Tm":
    6
  else:
    -1

func operandsNeeded(operator: OperatorCode): int =
  ## How many operands an operator takes, of whatever kind, or -1 for one whose number
  ## depends on the colour space or that is not carried out.
  case operator
  of op("\""):
    3
  of op"d", op"BDC", op"DP", op"Tf":
    2
  of op"gs",
      op"cs",
      op"CS",
      op"Do",
      op"sh",
      op"BMC",
      op"MP",
      op"ri",
      op"i",
      op"Tj",
      op"TJ",
      op"'":
    1
  else:
    numbersNeeded(operator)

proc perform(
    p: var Interpreter,
    r: var PdfReader,
    layers: PdfLayers,
    fonts: StandIns,
    res: var Resources,
    s: var ContentScanner,
    operator: OperatorCode,
    needed: int,
): bool =
  ## Carries out an operator that has the numbers it needs. The groups are those of the
  ## standard's list. False means that it was left out, or a part of it.
  template n(i: int): float64 =
    s.number(needed - i)

  result = true
  case operator
  # Graphics state
  of op"q":
    p.painter.save(r.limits)
  of op"Q":
    result = p.painter.restore()
  of op"cm":
    p.painter.transform([n(0), n(1), n(2), n(3), n(4), n(5)])
  of op"w":
    result = p.painter.setWidth(n(0))
  of op"J":
    result = p.painter.setShape(p.painter.state.line.cap, n(0))
  of op"j":
    result = p.painter.setShape(p.painter.state.line.join, n(0))
  of op"M":
    result = p.painter.setMiterLimit(n(0))
  of op"d":
    result =
      s.numbers >= 1 and s.readNumbers(2, p.painter.lengths, p.stop) and
      p.painter.setDash(s.number(1), r.limits)
  of op"gs":
    result = s.readName(1, p.name) and p.graphicsState(r, layers, fonts, res, p.name)
  of op"ri", op"i":
    discard # Hints for the device.
  # Paths
  of op"m", op"l", op"c", op"v", op"y", op"h", op"re":
    result = p.painter.extendPath(s, operator, needed)
  of op"S", op"s", op"f", op"F", op"f*", op"B", op"B*", op"b", op"b*", op"n":
    result = p.painter.paintPath(painting(operator))
  of op"W":
    p.painter.clipRule = crNonZero
  of op"W*":
    p.painter.clipRule = crEvenOdd
  # Colours
  of op"g":
    p.painter.state.fill.setDevice(scGrey, s, needed)
  of op"G":
    p.painter.state.stroke.setDevice(scGrey, s, needed)
  of op"rg":
    p.painter.state.fill.setDevice(scRgb, s, needed)
  of op"RG":
    p.painter.state.stroke.setDevice(scRgb, s, needed)
  of op"k":
    p.painter.state.fill.setDevice(scCmyk, s, needed)
  of op"K":
    p.painter.state.stroke.setDevice(scCmyk, s, needed)
  of op"cs", op"CS", op"sc", op"SC", op"scn", op"SCN":
    result = p.colourInSpace(r, res, s, operator)
  # Shadings, images and forms
  of op"sh":
    result = s.readName(1, p.name)
    if result:
      p.painter.tell(dfShading)
  of op"Do":
    result =
      s.readName(1, p.name) and
      p.placeObject(r, layers, fonts, res.placed(r, p.name), res)
  of op"BI":
    p.section.inImage = true
  of op"ID":
    result = p.skipImage(s)
  # Text
  of op"BT",
      op"ET",
      op"Tc",
      op"Tw",
      op"Tz",
      op"TL",
      op"Tr",
      op"Ts",
      op"Td",
      op"TD",
      op"Tm",
      op"T*":
    result = p.painter.setText(p.section.place, s, operator, needed)
  of op"Tf":
    result = p.text.selectFont(p.painter, r, res, s)
  of op"Tj", op"TJ", op"'", op("\""):
    result =
      p.text.showText(p.painter, p.section.place, fonts, s, operator, r.limits, p.stop)
  of op"d0", op"d1":
    discard
  # Marked content and compatibility
  of op"BDC":
    result = p.openMark(r, layers, res, s)
  of op"BMC":
    p.painter.marks.open(p.painter.builder)
  of op"EMC":
    result = p.painter.marks.close()
  of op"MP", op"DP":
    discard
  of op"BX":
    inc p.section.compatible
  of op"EX":
    p.section.compatible = max(0, p.section.compatible - 1)
  else:
    result = p.section.compatible > 0

proc run(
    p: var Interpreter,
    r: var PdfReader,
    layers: PdfLayers,
    fonts: StandIns,
    res: var Resources,
    s: var ContentScanner,
) =
  ## Carries out the operators of `s`, whose names are those of `res`.
  s.stop = p.stop
  var operator = s.nextOperator()
  while operator != NoOperator:
    inc p.operators
    if (p.operators and 255) == 0:
      p.stop.checkStop()
    let
      needed = numbersNeeded(operator)
      operands = operandsNeeded(operator)
    # Of too many operands the last ones count, and dfDamage tells of them.
    var sound = not s.damaged and (operands < 0 or s.count == operands)
    if s.numbers < needed or not p.perform(r, layers, fonts, res, s, operator, needed):
      sound = false
    if not sound:
      p.painter.tell(dfDamage)
    operator = s.nextOperator()
  if s.count > 0 or s.damaged:
    p.painter.tell(dfDamage) # The content ends before the operator.
  if p.section.place.isOpen:
    p.painter.tell(dfDamage) # It ends before the ET.

# The page

proc readContent(
    p: var Interpreter, r: var PdfReader, streams: openArray[PdfRef]
): ContentScanner =
  ## Unpacks and joins the streams of a page. One that cannot be read is left out, unless
  ## there is no other.
  result = ContentScanner()
  var
    places: Table[PdfRef, Slice[int]] ## A page can name a stream more than once.
    failure: ref PdfError = nil
    unreadable = 0
  for at in streams:
    p.stop.checkStop()
    let first = result.len
    if at in places:
      let place = places.getOrDefault(at)
      if place.len > r.limits.maxContentBytes - result.len:
        raise limitError("maxContentBytes")
      result.repeatStream(place)
    else:
      try:
        var part = r.decoded(at)
        if part.len > r.limits.maxContentBytes - result.len:
          raise limitError("maxContentBytes")
        result.addStream(move(part))
      except PdfLimitError:
        raise
      except PdfError as error:
        failure = error
        inc unreadable
        p.painter.tell(dfContent)
      places[at] = first ..< result.len
  if unreadable > 0 and unreadable == places.len:
    raise failure

func pageBox(box: PdfBox): Box =
  func edge(at: float64): float32 =
    float32(clamp(at, -MaxEdge, MaxEdge))

  Box(x0: edge(box.left), y0: edge(box.bottom), x1: edge(box.right), y1: edge(box.top))

proc pageResources(
    page: PdfPage, forms: var Forms, budget: ValueBudget
): ref Resources =
  ## The page's resources. Its forms share them when they name the object that `page`
  ## read them from, be it the page's own or one that it inherits.
  let isNamed = page.resourcesId.num != 0
  # As far as it is known, for notes.
  let holder = if isNamed: page.resourcesId.num else: page.id.num
  new(result)
  result[] = initResources(page.resources, budget, holder)
  if isNamed:
    forms.share(page.resourcesId, result)

# The annotations

proc paintLook(
    p: var Interpreter,
    r: var PdfReader,
    layers: PdfLayers,
    fonts: StandIns,
    look: var AnnotationLook,
    holder: int32,
    caller: var Resources,
) =
  ## Paints the look of an annotation, which object `holder` has, into its box. Sets
  ## `look.lacks` when it has no place or an entry of it is left out, and clears it when
  ## `dfContent` tells of it. One without resources of its own uses `caller`.
  let form = p.forms.form(r, look.form)
  var placed = none(Matrix)
  if form.box.isSome:
    placed = placement(form.matrix, form.box.get, look.box)
  if placed.isNone:
    look.lacks = true
  elif not form.readable:
    # Told as for `Do`, and only so: it may hold what a viewer shows.
    p.painter.tell(dfContent)
    look.lacks = false
  else:
    # What the page or the annotation before has left open must not move or cut it.
    p.painter.startAnew()
    var mark = LayerMark(value: look.layer, holder: holder)
    let rule =
      if mark.value.kind == pkNull:
        Always
      else:
        p.ruleOf(r, layers, mark)
    let marks = p.painter.marks.beginForm(p.painter.builder, rule, independent = true)
    p.painter.transform(placed.get)
    if not p.drawForm(r, layers, fonts, look.form, caller):
      look.lacks = true
    p.painter.marks.endForm(marks)
    if look.blends:
      p.painter.tell(dfBlendMode)

proc drawAnnotations(
    p: var Interpreter,
    r: var PdfReader,
    layers: PdfLayers,
    fonts: StandIns,
    page: PdfPage,
    use: AnnotationUse,
    caller: var Resources,
) =
  ## Paints what stands on the page beside its content, in the order of `/Annots`. Damage
  ## in one annotation loses no more than that one.
  var
    seen = Lookups()
    list = AnnotationList()
  try:
    list = r.readList(seen, page)
  except PdfUnsupportedError:
    list.isWrong = true
  if list.isWrong:
    p.painter.tell(dfAnnotation)
  var staleFields = false
  if list.values.len > 0:
    p.painter.builder.beginLooks()
    staleFields = r.hasStaleFields(seen)
  for value in list.values.mitems:
    p.stop.checkStop()
    var
      look = AnnotationLook(lacks: true)
      holder = page.id.num
    try:
      let entry = r.readEntry(seen, list, move(value))
      if entry.isSome:
        if entry.get.id.num != 0:
          holder = entry.get.id.num
        look = r.readLook(seen, page, entry.get.dict, use, staleFields)
    except PdfUnsupportedError:
      discard # It stays one that is lacking.
    if look.isShown:
      p.paintLook(r, layers, fonts, look, holder, caller)
    if look.lacks:
      p.painter.tell(dfAnnotation)

proc drawList*(
    r: var PdfReader,
    page: PdfPage,
    layers = PdfLayers(),
    fonts = StandIns(),
    stop: PdfStop = nil,
    annotations = auView,
): PageDrawing =
  ## Lists the lines, areas, texts and image placements of a page in paint order,
  ## including those of its forms. Soft-mask marks are stored separately in parts.
  ## Image stream data stays in the file.
  ## `page` must come from the same reader.
  ##
  ## `layers` says which layer each `LayerId` in the rules of the list means. Read them
  ## once with `layers(r)` and pass them for all pages of the file. `list.shown` then
  ## tells what a choice of layers shows. What belongs to a layer that is not in `layers`
  ## always shows, and `dfLayer` counts it, which is the case for all without `layers`.
  ##
  ## `fonts` gives the letters of fonts that the file lacks, or that cannot be read here.
  ## Each such font gets the one of `fonts` whose style is nearest to its own, as
  ## `standIns` says. Their shapes are copied into the list, which needs no font
  ## afterwards. The text, the places and the widths stay those of the file. `standIn` of a font and of a glyph info
  ## says where that was done, and `dfStandIn` counts it.
  ##
  ## `annotations` says which stamps, form fields and other annotations are painted after
  ## the content, each with the look that the file gives it: those that show on the screen,
  ## those that print, or none. `looksBegin` of the list tells where they start.
  ## `dfAnnotation` counts each that should show and has no usable look, or that is not
  ## shown quite as the file has it. A look with a place that cannot be unpacked counts
  ## for `dfContent` instead, as a form does. Damage in one never loses the page.
  ##
  ## Every error is a `PdfError`, also one that `ask` of `fonts` raises, which is passed on
  ## as it is. No list is left then, and `r` can be used on.
  ## `stop`, when given, is called on this thread. If it returns true, raises
  ## `PdfStoppedError`. The operator loop also asks it inside soft-mask forms,
  ## and it is asked at each annotation and each `cs`, `sc` and `scn`, and between the
  ## colours of a palette whose function takes long.
  ## Inside a long text or dash array it is asked every 256 codes or
  ## numbers. In a `TJ` array each member counts as well as each code.
  ## A long array that is only passed over, a dictionary inside one, and the
  ## pass over an array before it is read, are asked every 256 tokens. It is also asked
  ## every 256 operands, every 64 kB of a literal string that is passed over, and every
  ## 64 kB of bytes that a hex string gives.
  ## Unpacking one stream or font runs to completion.
  stop.checkStop()
  let budget =
    ValueBudget(tints: TintBudget(most: r.limits.maxTintEvaluations, stop: stop))
  var p = Interpreter(
    painter:
      initPainter(pageBox(page.cropBox), initVisibility(layers, budget), r.limits),
    text: initTextPainter(r.limits),
    forms: initForms(budget),
    stop: stop,
  )
  let resources = pageResources(page, p.forms, budget)
  var content = p.readContent(r, page.contents)
  p.contentBytes = content.len
  # A list starts on nothing, as an isolated group does, so a sound one changes nothing.
  # Its parts do not knock each other out, whatever it says, as viewers have it.
  let group = budget.readGroup(r, page.dict)
  if group.faulty or group.knockout:
    p.painter.tell(dfGroup)
  try:
    p.run(r, layers, fonts, resources[], content)
    if annotations != auNone:
      budget.isLenient = true
      p.drawAnnotations(r, layers, fonts, page, annotations, resources[])
  except ValueError as error:
    # The builder has it for unsound rules, which are not made here.
    raise newException(PdfValueError, error.msg, error)
  p.text.finish(p.painter)
  stop.checkStop()
  result = PageDrawing(list: p.painter.finish())
  for feature, count in p.painter.counts:
    if count > 0:
      result.notes.add DrawNote(feature: feature, count: count)
