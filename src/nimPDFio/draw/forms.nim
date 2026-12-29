## Reads the forms (`/Subtype /Form`) that the content of a page draws. Each is read and
## unpacked once, however often it is drawn. What is kept is no more than what was drawn,
## and `maxContentBytes` bounds that.

import std/[hashes, math, options, tables]
import ../[filters, geometry, limits, objects, reader]
import ../paint/[color, functions]
import ./[functionreader, resources, scan, spaces]
from ../doc/pages import PdfBox

type
  GroupEntry* = object ## What the `/Group` of a form or a page asks for.
    isGroup*: bool ## Of transparency. Otherwise the rest but `faulty` is false.
    isolated*, knockout*: bool
    space: PdfObject
    faulty*: bool ## The entry or one of its flags is of the wrong kind.

  Form* = ref object ## Content that `Do` draws as a part of a page.
    matrix*: Matrix
    box*: Option[PdfBox] ## The clip, in the units of the content.
    resources*: ref Resources
      ## Nil when the form has no usable `/Resources`. Names are then the caller's, at each
      ## drawing, and are not kept here.
    content*: ContentScanner
    mark*: LayerMark ## Its value is null for a form that belongs to no layer.
    group*: GroupEntry
    faulty*: bool ## An entry was left out because it is missing or of the wrong kind.
    readable*: bool ## Otherwise `content` is empty.
    running*: bool ## Set by the caller while it draws this form.
    makesMask*: bool ## While this is the root form of a mask.
    maskCycle*: bool ## The form was reached again while making that mask.

  Forms* = object ## The forms of a page. Construct with `initForms`.
    budget: ValueBudget
    known: Table[PdfRef, Form]
    shared: Table[PdfRef, ref Resources] ## Many forms can name one large dictionary.

func initForms*(budget: ValueBudget): Forms =
  ## A form without resources uses those of the content that draws it.
  Forms(budget: budget)

proc share*(forms: var Forms, id: PdfRef, resources: ref Resources) =
  ## Lets the forms that name the dictionary `id` use what was found in it for the page.
  forms.shared[id] = resources

proc readNumbers[N: static int](
    forms: Forms, r: var PdfReader, value: PdfObject
): Option[array[N, float64]] =
  ## The numbers of an array with `N` of them, or none for any other value.
  result = none(array[N, float64])
  if value.kind == pkArray and value.arrayVal.len == N:
    var numbers: array[N, float64]
    for i, element in value.arrayVal:
      let read = forms.budget.find(r, element).value.number
      if read.isNone:
        return
      numbers[i] = read.get
    result = some(numbers)

proc readMatrix(forms: Forms, r: var PdfReader, form: Form, dict: PdfDict) =
  form.matrix = IdentityMatrix
  let value = forms.budget.find(r, dict.getOrDefault("Matrix")).value
  if value.kind != pkNull:
    let matrix = readNumbers[6](forms, r, value)
    if matrix.isSome:
      form.matrix = matrix.get
    else:
      form.faulty = true

proc readBox(forms: Forms, r: var PdfReader, form: Form, dict: PdfDict) =
  ## Reads `/BBox`, which every form must have, from any two opposite corners.
  let value = forms.budget.find(r, dict.getOrDefault("BBox")).value
  let sides = readNumbers[4](forms, r, value)
  if sides.isSome:
    let s = sides.get
    form.box = some(
      PdfBox(
        left: min(s[0], s[2]),
        bottom: min(s[1], s[3]),
        right: max(s[0], s[2]),
        top: max(s[1], s[3]),
      )
    )
  else:
    form.faulty = true

proc readResources(
    forms: var Forms, r: var PdfReader, form: Form, dict: PdfDict, id: PdfRef
) =
  let entry = dict.getOrDefault("Resources")
  if entry.kind == pkRef and entry.refVal in forms.shared:
    form.resources = forms.shared.getOrDefault(entry.refVal)
  else:
    var found = forms.budget.find(r, entry)
    if found.value.kind == pkDict:
      let holder = if found.id.num != 0: found.id.num else: id.num
      new(form.resources)
      form.resources[] = initResources(move(found.value.dictVal), forms.budget, holder)
      if entry.kind == pkRef:
        forms.shared[entry.refVal] = form.resources
    elif found.value.kind != pkNull:
      form.faulty = true

proc readGroup*(budget: ValueBudget, r: var PdfReader, dict: PdfDict): GroupEntry =
  ## Reads the `/Group` of a form or a page. A flag that is no boolean is false.
  result = GroupEntry()
  let entry = dict.getOrDefault("Group")
  if entry.kind != pkNull:
    let group = budget.find(r, entry).value
    if group.kind == pkDict:
      let kind = budget.find(r, group.dictVal.getOrDefault("S")).value
      result.isGroup = kind.kind == pkName and string(kind.nameVal) == "Transparency"
    result.faulty = not result.isGroup
    if result.isGroup:
      let
        isolated = budget.find(r, group.dictVal.getOrDefault("I")).value
        knockout = budget.find(r, group.dictVal.getOrDefault("K")).value
      result.space = group.dictVal.getOrDefault("CS")
      result.isolated = isolated.kind == pkBool and isolated.boolVal
      result.knockout = knockout.kind == pkBool and knockout.boolVal
      result.faulty = {isolated.kind, knockout.kind} - {pkNull, pkBool} != {}

proc readContent(r: var PdfReader, form: Form, id: PdfRef) =
  try:
    form.content.addStream(r.decoded(id))
    form.readable = true
  except PdfLimitError:
    raise
  except PdfError:
    form.readable = false

proc form*(forms: var Forms, r: var PdfReader, id: PdfRef): Form =
  ## Returns the form that is object `id`. Its content must be rewound before it is run.
  ## An entry that cannot be used is left out. Raises only `PdfLimitError`.
  result = forms.known.getOrDefault(id)
  if result == nil:
    result = Form()
    let found = forms.budget.find(r, toPdf(id)).value
    if found.kind == pkStream:
      result.mark =
        LayerMark(value: found.streamDict.getOrDefault("OC"), holder: id.num)
      forms.readMatrix(r, result, found.streamDict)
      forms.readBox(r, result, found.streamDict)
      forms.readResources(r, result, found.streamDict, id)
      result.group = forms.budget.readGroup(r, found.streamDict)
      r.readContent(result, id)
    forms.known[id] = result

proc transfer(r: var PdfReader, budget: ValueBudget, dict: PdfDict, spec: MaskSpec) =
  # Keep the operand as a reference if it points to a stream.
  let entry = dict.getOrDefault("TR")
  let value = budget.find(r, entry).value
  if entry.kind != pkNull and
      not (value.kind == pkName and string(value.nameVal) == "Identity"):
    try:
      let fn = r.readFunction(budget, if value.kind == pkStream: entry else: value)
      if fn.inputCount == 1 and fn.outputCount == 1:
        var values = newSeq[byte](256)
        var output: array[1, float64]
        var identity = true
        for i in 0 .. 255:
          budget.tints.take(fn)
          fn.eval([i / 255], output)
          values[i] = byte(round(clamp(output[0], 0.0, 1.0) * 255))
          identity = identity and values[i] == byte(i)
        if not identity:
          spec.mask.transfer = values
      else:
        spec.faulty = true
    except PdfLimitError:
      raise
    except PdfStoppedError:
      raise
    except PdfError:
      spec.faulty = true

proc backdrop(
    r: var PdfReader,
    res: var Resources,
    space: ColorSpace,
    entry: PdfObject,
    spec: MaskSpec,
) =
  let value = res.follow(r, entry)
  let count = space.componentCount
  var components = newSeq[float64](count)
  var usable = true
  case value.kind
  of pkNull:
    for i in 0 ..< count:
      components[i] = space.initialValue(i)
  of pkArray:
    spec.faulty = spec.faulty or value.arrayVal.len != count
    for i in 0 ..< min(count, value.arrayVal.len):
      let component = res.follow(r, value.arrayVal[i]).number
      usable = usable and component.isSome
      components[i] = component.get(0.0)
  else:
    usable = false
  if usable:
    var rgb: Rgb
    usable = space.toRgb(components, rgb, res.tints)
    if usable:
      spec.mask.backdrop =
        byte(round(255 * (0.3 * rgb.red + 0.59 * rgb.green + 0.11 * rgb.blue)))
  spec.faulty = spec.faulty or not usable

proc maskSpec*(
    forms: var Forms, r: var PdfReader, caller: var Resources, dict: PdfDict
): MaskSpec =
  ## Reads usable mask entries and records whether any were substituted.
  result = MaskSpec()
  let kind = caller.follow(r, dict.getOrDefault("S"))
  let mode =
    if kind.kind == pkName:
      string(kind.nameVal)
    else:
      ""
  if mode in ["Alpha", "Luminosity"]:
    let found = forms.budget.find(r, dict.getOrDefault("G"))
    if found.id.num != 0 and found.value.kind == pkStream:
      let subtype = caller.follow(r, found.value.streamDict.getOrDefault("Subtype"))
      let form =
        if subtype.kind == pkName and string(subtype.nameVal) == "Form":
          forms.form(r, found.id)
        else:
          nil
      if form != nil and form.readable:
        result.group = found.id
        result.mask.luminosity = mode == "Luminosity"
        result.faulty =
          form.faulty or not form.group.isGroup or form.group.faulty or
          form.group.space.kind == pkNull
        template readBackdrop(res: var Resources) =
          let entry = dict.getOrDefault("BC")
          var space = DeviceRgb
          if form.group.isGroup and form.group.space.kind != pkNull:
            try:
              let read = res.readSpace(r, form.group.space)
              space = read.value
              result.faulty = result.faulty or read.adjusted
            except PdfLimitError:
              raise
            except PdfStoppedError:
              raise
            except PdfError:
              result.faulty = true
          r.backdrop(res, space, entry, result)

        if result.mask.luminosity:
          if form.resources == nil:
            readBackdrop(caller)
          else:
            readBackdrop(form.resources[])
        r.transfer(forms.budget, dict, result)
  result.faulty = result.faulty or result.group.num == 0
