## Reads the forms (`/Subtype /Form`) that the content of a page draws. Each is read and
## unpacked once, however often it is drawn. What is kept is no more than what was drawn,
## and `maxContentBytes` bounds that.

import std/[hashes, options, tables]
import ../[filters, geometry, limits, objects, reader]
import ./[resources, scan]
from ../doc/pages import PdfBox

type
  Form* = ref object ## Content that `Do` draws as a part of a page.
    matrix*: Matrix
    box*: Option[PdfBox] ## The clip, in the units of the content.
    resources*: ref Resources
      ## Nil when the form has no usable `/Resources`. Names are then the caller's, at each
      ## drawing, and are not kept here.
    content*: ContentScanner
    mark*: LayerMark ## Its value is null for a form that belongs to no layer.
    grouped*: bool ## It is a transparency group.
    faulty*: bool ## An entry was left out because it is missing or of the wrong kind.
    readable*: bool ## Otherwise `content` is empty.
    running*: bool ## Set by the caller while it draws this form.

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

proc readGroup(forms: Forms, r: var PdfReader, form: Form, dict: PdfDict) =
  let group = forms.budget.find(r, dict.getOrDefault("Group")).value
  if group.kind == pkDict:
    let kind = forms.budget.find(r, group.dictVal.getOrDefault("S")).value
    form.grouped = kind.kind == pkName and string(kind.nameVal) == "Transparency"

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
      forms.readGroup(r, result, found.streamDict)
      r.readContent(result, id)
    forms.known[id] = result
