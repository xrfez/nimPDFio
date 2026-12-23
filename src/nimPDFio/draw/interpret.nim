## Reads what a page draws: runs the operators of its content and of the forms in it, and
## lists the lines and areas they paint.

import std/[options, tables]
import ../[filters, geometry, limits, objects, reader]
import ../doc/pages
import ./[forms, list, painter, resources, scan]

export DrawFeature

const MaxEdge = 3.4e38 ## A page box may be larger than a float32 can say.

type
  DrawNote* = object ## Something that is missing from a drawing.
    feature*: DrawFeature
    count*: int ## How many operators, or streams for `dfContent`, asked for it.

  PageDrawing* = object ## What `drawList` found on a page.
    list*: DrawList
    notes*: seq[DrawNote] ## Each feature at most once, in the order of `DrawFeature`.

  Section = object ## What holds only within the content of the page or of one form.
    inImage: bool ## `BI` came, and the data after `ID` is still to come.
    compatible: int ## Open `BX` sections, in which unknown operators are allowed.

  Interpreter = object
    painter: Painter
    forms: Forms
    section: Section
    contentBytes: int ## Content of the page and of each form drawn so far.
    formsDrawn, formDepth: int
    name: string ## Used again for each name operand.

# Forms and images

proc run(
  p: var Interpreter, r: var PdfReader, res: var Resources, s: var ContentScanner
) {.raises: [PdfError, ValueError].}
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

proc runForm(p: var Interpreter, r: var PdfReader, form: Form) =
  ## Draws a form. The state after it is the one before it.
  let
    floor = p.painter.beginForm(r.limits)
    section = p.section
  p.section = Section()
  p.painter.transform(form.matrix)
  if form.box.isSome:
    p.painter.clipTo(form.box.get)
  form.running = true
  inc p.formDepth
  form.content.rewind()
  p.run(r, form.resources[], form.content)
  dec p.formDepth
  form.running = false
  p.section = section
  p.painter.endForm(floor)

proc drawForm(p: var Interpreter, r: var PdfReader, id: PdfRef): bool =
  ## False when an entry of the form is left out.
  let form = p.forms.form(r, id)
  result = true
  if not form.readable:
    p.painter.tell(dfContent)
  elif form.running:
    p.painter.tell(dfForm) # It would draw itself without an end.
  else:
    p.countForm(form, r.limits)
    if form.oc.kind != pkNull:
      p.painter.tell(dfLayer)
    if form.grouped:
      p.painter.tell(dfGroup)
    p.runForm(r, form)
    result = not form.faulty

proc placeObject(p: var Interpreter, r: var PdfReader, res: var Resources): bool =
  ## Carries out `Do` for the name in `p.name`.
  let placed = res.placed(r, p.name)
  case placed.kind
  of xkImage:
    p.painter.tell(dfImage)
    result = true
  of xkForm:
    result = p.drawForm(r, placed.id)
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
      op"b*":
    0
  of op"w", op"J", op"j", op"M", op"g", op"G":
    1
  of op"m", op"l":
    2
  of op"rg", op"RG":
    3
  of op"re", op"v", op"y", op"k", op"K":
    4
  of op"c", op"cm":
    6
  else:
    -1

proc perform(
    p: var Interpreter,
    r: var PdfReader,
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
      s.numbers >= 1 and s.readNumbers(2, p.painter.lengths) and
      p.painter.setDash(s.number(1), r.limits)
  of op"gs":
    result =
      s.readName(1, p.name) and p.painter.apply(res.stateChange(r, p.name), r.limits)
  of op"ri", op"i":
    discard # Hints for the device.
  # Paths
  of op"m", op"l", op"c", op"v", op"y", op"h", op"re":
    result = p.painter.extendPath(s, operator, needed)
  of op"S", op"s", op"f", op"F", op"f*", op"B", op"B*", op"b", op"b*", op"n":
    result = p.painter.paintPath(painting(operator))
  of op"W", op"W*":
    p.painter.clips = true
  # Colours
  of op"g":
    p.painter.state.fill.setDevice(csGrey, s, needed)
  of op"G":
    p.painter.state.stroke.setDevice(csGrey, s, needed)
  of op"rg":
    p.painter.state.fill.setDevice(csRgb, s, needed)
  of op"RG":
    p.painter.state.stroke.setDevice(csRgb, s, needed)
  of op"k":
    p.painter.state.fill.setDevice(csCmyk, s, needed)
  of op"K":
    p.painter.state.stroke.setDevice(csCmyk, s, needed)
  of op"cs":
    result = p.painter.selectSpace(r, res, s, p.painter.state.fill)
  of op"CS":
    result = p.painter.selectSpace(r, res, s, p.painter.state.stroke)
  of op"sc", op"scn":
    result = p.painter.setColour(s, p.painter.state.fill)
  of op"SC", op"SCN":
    result = p.painter.setColour(s, p.painter.state.stroke)
  # Shadings, images and forms
  of op"sh":
    result = s.readName(1, p.name)
    if result:
      p.painter.tell(dfShading)
  of op"Do":
    result = s.readName(1, p.name) and p.placeObject(r, res)
  of op"BI":
    p.section.inImage = true
  of op"ID":
    result = p.skipImage(s)
  # Text
  of op"Tj", op"TJ", op"'", op("\""):
    p.painter.tell(dfText)
  of op"BT",
      op"ET",
      op"Tc",
      op"Tw",
      op"Tz",
      op"TL",
      op"Tf",
      op"Tr",
      op"Ts",
      op"Td",
      op"TD",
      op"Tm",
      op"T*",
      op"d0",
      op"d1":
    discard
  # Marked content and compatibility
  of op"BDC":
    if s.readName(2, p.name) and p.name == "OC":
      p.painter.tell(dfLayer)
        # What follows up to `EMC` is drawn as if its layer were on.
  of op"MP", op"DP", op"BMC", op"EMC":
    discard
  of op"BX":
    inc p.section.compatible
  of op"EX":
    p.section.compatible = max(0, p.section.compatible - 1)
  else:
    result = p.section.compatible > 0

proc run(
    p: var Interpreter, r: var PdfReader, res: var Resources, s: var ContentScanner
) =
  ## Carries out the operators of `s`, whose names are those of `res`.
  var operator = s.nextOperator()
  while operator != NoOperator:
    let needed = numbersNeeded(operator)
    # Of too many operands the last count, as in common viewers.
    var sound = not s.damaged and (needed < 0 or s.count == needed)
    if s.numbers < needed or not p.perform(r, res, s, operator, needed):
      sound = false
    if not sound:
      p.painter.tell(dfDamage)
    operator = s.nextOperator()
  if s.count > 0 or s.damaged:
    p.painter.tell(dfDamage) # The content ends before the operator.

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

proc drawList*(r: var PdfReader, page: PdfPage): PageDrawing =
  ## Lists the lines and areas of a page in the order they are painted, with those of the
  ## forms it draws. `page` must come from the same reader.
  let
    budget = ValueBudget()
    resources = new Resources
  resources[] = initResources(page.resources, budget)
  var p = Interpreter(
    painter: initPainter(pageBox(page.cropBox), r.limits),
    forms: initForms(resources, budget),
  )
  var content = p.readContent(r, page.contents)
  p.contentBytes = content.len
  p.run(r, resources[], content)
  result = PageDrawing(list: p.painter.finish())
  for feature, count in p.painter.counts:
    if count > 0:
      result.notes.add DrawNote(feature: feature, count: count)
