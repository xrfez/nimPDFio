## Tells when each part of a page shows: which marks (`/OC /Name BDC` up to `EMC`) are open
## and which forms with an `/OC` entry are being drawn, as one rule of the page's list.
## A part shows when all of them show. Of the open marks it also knows the text that one of
## them puts behind the letters in it.

import std/[algorithm, hashes, options, sequtils, sets, tables]
import ../[limits, objects, reader]
import ../doc/layers
import ./[build, list, resources]

type
  InForce = object ## What the open marks say together.
    rule: VisId
    actual: int32 = -1 ## Index in `actuals` of the list, -1 for none.

  Visibility* = object ## The open marks of a page. Construct with `initVisibility`.
    current: InForce
    outer: seq[InForce] ## What was in force before each open mark.
    floor: int ## How many of `outer` belong to content around the one that is running.
    budget: ValueBudget
    listed: HashSet[PdfRef] ## The objects of the file's layers.
    read: Table[PdfRef, VisId]
    switches: Table[int32, VisId] ## By the number of the layer.
    pairs: Table[(int32, int32), VisId]
      ## Two rules that must both hold, the lower first.
    combined: Table[(VisOp, seq[VisId]), VisId] ## All other combinations.

func hash(id: VisId): Hash {.borrow.}

proc initVisibility*(layers: PdfLayers, budget: ValueBudget): Visibility =
  ## Starts a page of the file with these layers, without any mark.
  result = Visibility(budget: budget)
  for layer in layers.list:
    result.listed.incl layer.id

func current*(v: Visibility): VisId {.inline.} =
  ## The rule for what is drawn now.
  v.current.rule

func actual*(v: Visibility): int32 {.inline.} =
  ## Index in `actuals` of the list of the text that an open mark puts behind the letters
  ## that are drawn now, -1 for none.
  v.current.actual

# Rules

proc switch(v: var Visibility, b: var DrawBuilder, layer: LayerId): VisId =
  result = v.switches.getOrDefault(layer.int32, Always)
  if result == Always:
    result = b.addRule(voLayer, layer = layer)
    v.switches[layer.int32] = result

proc both(v: var Visibility, b: var DrawBuilder, first, second: VisId): VisId =
  ## The rule that holds when the two do. A pair met before costs no allocation.
  if first == Always or first == second:
    result = second
  elif second == Always:
    result = first
  else:
    let pair = (min(first.int32, second.int32), max(first.int32, second.int32))
    result = v.pairs.getOrDefault(pair, Always)
    if result == Always:
      result = b.addRule(voAll, [first, second])
      v.pairs[pair] = result

proc combine(
    v: var Visibility, b: var DrawBuilder, op: VisOp, args: seq[VisId]
): VisId =
  ## Combines rules, whose order and repetition make no difference.
  var parts = args
  parts.sort do(x, y: VisId) -> int:
    cmp(x.int32, y.int32)
  parts = parts.deduplicate(isSorted = true)
  if op != voNot and parts.len == 1:
    result = parts[0]
  elif op == voAll and parts.len == 2:
    result = v.both(b, parts[0], parts[1])
  else:
    let key = (op, parts)
    result = v.combined.getOrDefault(key, Always)
    if result == Always:
      result = b.addRule(op, parts)
      v.combined[key] = result

proc add(v: var Visibility, b: var DrawBuilder, rule: LayerRule): VisId =
  ## Puts a rule of the file into the list. One without steps always shows.
  result = Always
  var ids = newSeqOfCap[VisId](rule.steps.len)
  for step in rule.steps:
    if step.op == loLayer:
      result = v.switch(b, step.layer)
    else:
      let
        args = rule.args[step.first ..< step.first + step.count].mapIt(ids[it])
        op =
          case step.op
          of loAny: voAny
          of loNot: voNot
          else: voAll
      result = v.combine(b, op, args)
    ids.add result

proc count(v: Visibility, r: var PdfReader, oc: PdfObject) =
  ## Counts the values that `layerRule` is about to look up for `oc`, since many small
  ## rules can lead to the same large arrays.
  var
    met: HashSet[PdfRef]
    left = @[oc]
  while left.len > 0:
    let part = left.pop()
    if part.kind != pkRef or
        (part.refVal notin v.listed and not met.containsOrIncl(part.refVal)):
      let value = v.budget.find(r, part).value
      if value.kind == pkArray:
        left.add value.arrayVal
      elif value.kind == pkDict:
        left.add value.dictVal.getOrDefault("OCGs")
        left.add value.dictVal.getOrDefault("VE")

proc ruleOf*(
    v: var Visibility,
    b: var DrawBuilder,
    r: var PdfReader,
    layers: PdfLayers,
    mark: var LayerMark,
): VisId =
  ## The rule by which something with this mark shows, read once and then kept in the mark.
  ## `Always` when the mark names none of `layers`, which are those of `initVisibility`.
  if mark.rule.isNone:
    let oc = mark.value
    if layers.list.len == 0:
      mark.rule = some(Always)
        # Not a fault of the file: the caller may have left them out.
    elif oc.kind == pkRef and oc.refVal in v.read:
      mark.rule = some(v.read.getOrDefault(oc.refVal))
    else:
      v.count(r, oc)
      let rule =
        try:
          v.add(b, r.layerRule(layers, oc, mark.holder))
        except PdfUnsupportedError:
          if not v.budget.isLenient:
            raise
          Always
      mark.rule = some(rule)
      if oc.kind == pkRef:
        v.read[oc.refVal] = rule
  result = mark.rule.get

# Marks. They are independent of `q` and `Q`, and only content of its own ends them early.

proc open*(v: var Visibility, b: var DrawBuilder, rule = Always, actual = -1'i32) =
  ## Starts a part that shows only when `rule` does as well. `actual` is the text behind
  ## its letters. That of a mark around it goes first, as it stands for all of the part.
  v.outer.add v.current
  v.current.rule = v.both(b, v.current.rule, rule)
  if v.current.actual < 0:
    v.current.actual = actual

proc close*(v: var Visibility): bool =
  ## Ends the innermost part. False when none was started in the same content.
  result = v.outer.len > v.floor
  if result:
    v.current = v.outer.pop()

proc beginForm*(
    v: var Visibility, b: var DrawBuilder, rule: VisId, independent = false
): int =
  ## Starts a form, in which no `EMC` ends a mark around it. `endForm` takes the result.
  ## An independent form starts with only its own visibility rule, and no text of a mark
  ## around it stands behind its letters.
  if independent:
    v.outer.add v.current
    v.current = InForce(rule: rule)
  else:
    v.open(b, rule)
  result = v.floor
  v.floor = v.outer.len

proc endForm*(v: var Visibility, floor: int) =
  ## Ends a form with all marks that it left open.
  v.outer.setLen(v.floor)
  v.floor = floor
  discard v.close()
