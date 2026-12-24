## Before marks were read, every item had the rule `Always`, and `marks` failed.
## Each guard was then removed alone, and the block named here failed:
##
## marks: the tag /OC, the `EMC` of other tags, a mark whose operands are no names,
## and one with too few, which still opens
## asVisible: each operation of a rule, rules that are joined
## acrossStates, leftOpen: marks apart from `q` and `Q`, `EMC` that stops at the form, the
## marks a form leaves open, and an `EMC` too many
## rulesInCircles: a rule within itself, looked up once
## formsOfLayers: the /OC of a form, a null one, the marks around it
## storedOnce: each table of rules, their order and repetition
## namesNoLayer, withoutLayers: what is told, and what is no fault of the file
## holders: the number in a note, from each place that can hold a mark
## largeArrays: the values a rule leads to, and one rule read once for many names

import std/[assertions, sequtils, strformat, strutils]
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[interpret, list]
import ./fuzz/[fdocpages, fdrawpage]

const
  L = " 0 0 m 1 1 l S "
  Listed = "/OCProperties<</OCGs[8 0 R 9 0 R 10 0 R]/D<<>>>>"
  Groups = ["<</Type/OCG/Name(a)>>", "<</Type/OCG/Name(b)>>", "<</Type/OCG/Name(c)>>"]
    ## Objects 8, 9 and 10. What a test adds starts at 11.
  Names = "/A 8 0 R/B 9 0 R/C 10 0 R"
  All = [true, true, true]

func form(content: string, entries = ""): string =
  &"<</Subtype/Form/BBox[0 0 100 100]{entries}/Length {content.len}>>stream\n" &
    &"{content}\nendstream"

func names(marks = "", forms = ""): string =
  &"<</Properties<<{Names}{marks}>>/XObject<<{forms}/I 6 0 R>>>>"

proc open(
    streams: openArray[string],
    resources = names(),
    more: openArray[string] = [],
    catalog = Listed,
    limits = PdfLimits(),
): PdfReader =
  openPdf(pageFile(streams, resources, @Groups & @more, catalog), limits)

proc draw(r: var PdfReader): PageDrawing =
  let known = r.layers
  result = r.drawList(r.page(r.readPages, 0), known)

proc drawn(
    content: string, marks = "", forms = "", more: openArray[string] = []
): PageDrawing =
  var r = open([content], names(marks, forms), more)
  result = r.draw

func seen(d: PageDrawing, on: varargs[bool]): string =
  ## The numbers of the items that show, from 0.
  let shown = d.list.shown(on)
  for i, item in d.list.items:
    if shown[item.vis.int]:
      result.add $i

func told(d: PageDrawing): string =
  d.notes.mapIt($it.count & " " & $it.feature).join(", ")

iterator choices(): array[3, bool] =
  for bits in 0 .. 7:
    yield [(bits and 1) != 0, (bits and 2) != 0, (bits and 4) != 0]

block marks:
  let d = drawn(L & "/OC /A BDC" & L & "EMC" & L & "/OC /B BDC" & L & "EMC")
  doAssert d.told == ""
  doAssert d.list.items[0].vis == Always and d.list.items[2].vis == Always
  doAssert d.seen(true, true) == "0123"
  doAssert d.seen(false, true) == "023"
  doAssert d.seen(true, false) == "012"
  doAssert d.seen() == "02", "a layer beyond the end is off"
  # A mark within others shows when all of them do.
  let nested = drawn(
    "/OC /A BDC" & L & "/OC /B BDC" & L & "/OC /C BDC" & L & "EMC" & L & "EMC" & L &
      "EMC" & L
  )
  for on in choices():
    let
      a = on[0]
      ab = a and on[1]
      abc = ab and on[2]
      want = [a, ab, abc, ab, a, true]
    doAssert nested.seen(on) == toSeq(0 .. 5).filterIt(want[it]).join("")
  # An area and its outline both belong to the layer.
  doAssert drawn("/OC /A BDC 0 0 5 5 re B EMC 0 0 5 5 re f").seen(false) == "2"
  # Other marks hide nothing, but each has its own end.
  for other in [
    "/Span BMC", "/Span /A BDC", "/Span <</A 1>> BDC", "/OC BMC", "/A BDC", "BDC"
  ]:
    let d = drawn("/OC /A BDC " & other & L & "EMC" & L & "EMC" & L)
    doAssert d.seen(false) == "2" and d.seen(true) == "012", other
    # A mark with too few operands still opens, and the count tells of it.
    let want = if other in ["/A BDC", "BDC"]: "1 damaged operators" else: ""
    doAssert d.told == want, other & " told " & d.told

const Kinds = [
  "8 0 R", "<</Type/OCMD/OCGs 9 0 R>>", "<</Type/OCMD/OCGs[8 0 R 9 0 R 10 0 R]>>",
  "<</Type/OCMD/OCGs[8 0 R 9 0 R]/P/AllOn>>",
  "<</Type/OCMD/OCGs[9 0 R 8 0 R]/P/AnyOff>>",
  "<</Type/OCMD/OCGs[8 0 R 10 0 R]/P/AllOff>>",
  "<</Type/OCMD/VE[/And 8 0 R[/Not 9 0 R][/Or 10 0 R[/Not 8 0 R]]]>>",
  "<</Type/OCMD/VE[/Or[/And 8 0 R 9 0 R][/And 9 0 R 10 0 R]]>>",
] ## Values of an /OC entry.

block asVisible:
  # Every kind of value, alone, within each other one, and as the entry of a form, shows
  # for each choice of the layers when the file's own rules say so.
  var content, marks, forms = ""
  var more: seq[string] = @[]
  for i, kind in Kinds:
    content.add &"/OC /M{i} BDC" & L & "EMC\n"
    marks.add &"/M{i} {11 + i} 0 R"
    more.add kind
  for i, outer in Kinds:
    for j, inner in Kinds:
      content.add &"/OC /M{i} BDC /OC /M{j} BDC" & L & "EMC EMC\n"
  for i, kind in Kinds:
    content.add &"/OC /M{i} BDC /F{i} Do EMC\n"
    forms.add &"/F{i} {11 + Kinds.len + i} 0 R"
  for i in 0 .. Kinds.high:
    more.add form(L, "/OC " & Kinds[(i + 3) mod Kinds.len])
  var r = open([content], names(marks, forms), more)
  let known = r.layers
  let rules = toSeq(11'i32 ..< 11 + Kinds.len.int32).mapIt(
      r.layerRule(known, toPdf(PdfRef(num: it)))
    )
  let d = r.drawList(r.page(r.readPages, 0), known)
  doAssert d.told == "", d.told
  for on in choices():
    let one = rules.mapIt(it.visible(on))
    var want = one
    for outer in one:
      want.add one.mapIt(it and outer)
    for i in 0 .. one.high:
      want.add one[i] and one[(i + 3) mod one.len]
    let shown = d.list.shown(on)
    doAssert d.list.items.mapIt(shown[it.vis.int]) == want, $on

block acrossStates:
  # A mark does not end with the state it was opened in, and closing it restores none.
  let d = drawn(
    "q /OC /A BDC Q" & L & "EMC" & L & "/OC /B BDC q 1 0 0 1 5 5 cm EMC" & L & "Q" & L
  )
  doAssert d.seen(false, false) == "123" and d.seen(true, false) == "0123"
  doAssert d.told == "" and
    d.text[2 .. 3] == @["stroke 0,0,0: 5 5 m 6 6 l", "stroke 0,0,0: 0 0 m 1 1 l"]

block leftOpen:
  # From one stream of the page into the next one, and up to its end.
  var r = open(["/OC /A BDC", L, "EMC" & L & "/OC /B BDC", L])
  let d = r.draw
  doAssert d.seen(false, true) == "12" and d.seen(true, false) == "01" and d.told == ""
  # A mark that a form leaves open ends with the form.
  let left = drawn("/F0 Do" & L, forms = "/F0 11 0 R", more = [form("/OC /A BDC" & L)])
  doAssert left.seen(false) == "1" and left.told == ""
  # An `EMC` in a form does not end a mark of the page.
  let ended = drawn(
    "/OC /A BDC /F0 Do" & L & "EMC" & L,
    forms = "/F0 11 0 R",
    more = [form("EMC EMC" & L & "/OC /B BDC /T BMC")],
  )
  doAssert ended.seen(false) == "2" and ended.seen(true) == "012", ended.seen(true)
  doAssert ended.told == "2 damaged operators"
  let extra = drawn("EMC" & L & "/OC /A BDC EMC EMC" & L)
  doAssert extra.seen() == "01" and extra.told == "2 damaged operators"

block formsOfLayers:
  let d = drawn(
    "/OC /B BDC /F0 Do EMC /F0 Do /F2 Do" & L,
    forms = "/F0 11 0 R/F1 12 0 R/F2 13 0 R",
    more = [form(L & "/F1 Do", "/OC 8 0 R"), form(L, "/OC 10 0 R"), form(L, "/OC null")],
  )
  doAssert d.told == ""
  for on in choices():
    let want =
      [on[0] and on[1], on[0] and on[1] and on[2], on[0], on[0] and on[2], true, true]
    doAssert d.seen(on) == toSeq(0 .. 5).filterIt(want[it]).join(""), $on
  # An image's own layer applies only to that image.
  var r = open(
    ["/P Do" & L],
    "<</XObject<</P 11 0 R>>>>",
    ["<</Subtype/Image/OC 8 0 R/Length 0>>stream\n\nendstream"],
  )
  let im = r.draw
  doAssert im.told == ""
  doAssert im.seen(true) == "01" and im.seen(false) == "1"

block rulesInCircles:
  var r = open(
    ["/OC /M BDC" & L], names("/M<</Type/OCMD/VE 11 0 R>>"), ["[/Or 11 0 R 8 0 R]"]
  )
  let d = r.draw
  doAssert d.seen(true) == "0" and d.seen(false) == ""
  doAssert r.notes == @[PdfNote(what: nkLayerRuleLoop, num: 11)], $r.notes

block storedOnce:
  # Many ways to ask for a, one for a and b, and one for a or b.
  let d = drawn(
    ["A", "A", "A2", "A3", "A4"].mapIt("/OC /" & it & " BDC" & L & "EMC").join(" ") &
      " /OC /A BDC /T BMC /OC /A BDC" & L & "EMC" & L & "EMC /OC /B BDC" & L & "EMC EMC" &
      " /OC /B BDC /OC /A BDC" & L & "EMC EMC /OC /Both BDC" & L & "EMC /OC /AB BDC" & L &
      "EMC" & " /OC /BA BDC" & L & "EMC /OC /AB2 BDC" & L & "EMC",
    marks =
      "/A2 11 0 R/A3<</Type/OCMD/OCGs 8 0 R>>/A4<</Type/OCMD/VE[/And 8 0 R 8 0 R]>>" &
      "/Both<</Type/OCMD/OCGs[9 0 R 8 0 R]/P/AllOn>>" &
      "/AB<</Type/OCMD/OCGs[8 0 R 9 0 R]>>/BA<</Type/OCMD/OCGs[9 0 R 8 0 R]>>" &
      "/AB2<</Type/OCMD/VE[/Or 8 0 R 9 0 R 8 0 R]>>",
    more = ["8 0 R"],
  )
  doAssert d.told == ""
  doAssert d.list.rules.mapIt(it.op) == @[voAlways, voLayer, voLayer, voAll, voAny],
    $d.list.rules
  let ids = d.list.items.mapIt(it.vis.int)
  doAssert ids == @[1, 1, 1, 1, 1, 1, 1, 3, 3, 3, 4, 4, 4], $ids

block namesNoLayer:
  for mark in ["/None", "/Stray", "/Nobody", "<</Type/OCG>>", "7", "/Number"]:
    let d = drawn(
      "/OC " & mark & " BDC" & L & "EMC /OC /A BDC /OC " & mark & " BDC" & L & "EMC EMC",
      marks = "/Stray 1 0 R/Nobody<</Type/OCMD/OCGs[]>>/Number 5/ 8 0 R",
    )
    doAssert d.seen(false) == "0" and d.seen(true) == "01", mark
    doAssert d.told == "2 layers", mark & " told " & d.told
  let d = drawn("/F0 Do", forms = "/F0 11 0 R", more = [form(L, "/OC 99 0 R")])
  doAssert d.seen() == "0" and d.told == "1 layers"
  var r = open(["/OC /A BDC" & L], "<</Properties 7>>")
  doAssert r.draw.told == "1 layers"

block withoutLayers:
  let content = "/OC /A BDC" & L & "EMC /F0 Do"
  for known in [false, true]:
    var r = open([content], names(forms = "/F0 11 0 R"), [form(L, "/OC 9 0 R")])
    let page = r.page(r.readPages, 0)
    let d =
      if known:
        r.drawList(page, r.layers)
      else:
        r.drawList(page)
    doAssert d.seen() == (if known: "" else: "01")
    doAssert d.told == (if known: "" else: "2 layers")
    doAssert r.notes.len == 0, "it is no fault of the file"

block unlistedLayers:
  # Some files mark content and have no /OCProperties.
  var r = open(["/OC /B BDC" & L & "EMC"], catalog = "")
  let known = r.layers
  let d = r.drawList(r.page(r.readPages, 0), known)
  doAssert d.told == ""
  for i, layer in known.list:
    var on = newSeqWith(known.list.len, true)
    on[i] = false
    doAssert d.seen(on) == (if layer.name == "b": "" else: "0"), layer.name

block holders:
  # The number in the note on a wrong mark is that of the object it stands in.
  const
    Wrong = "<</Type/OCMD/OCGs 7>>"
    Direct = "<</Properties<</W" & Wrong & ">>>>"
    Forms = "<</XObject<</F0 11 0 R>>>>"
    Marked = "/OC /W BDC EMC"

  proc checkNote(pdf: string, num: int32) =
    var r = openPdf(pdf)
    discard r.draw
    doAssert r.notes == @[PdfNote(what: nkLayerRuleWrong, num: num)], $r.notes

  proc checkNote(content, resources: string, num: int32, more: openArray[string] = []) =
    checkNote(pageFile([content], resources, @Groups & @more, Listed), num)

  checkNote(Marked, Direct, 4)
  checkNote(Marked, "<</Properties 11 0 R>>", 11, ["<</W" & Wrong & ">>"])
  checkNote(Marked, "<</Properties<</W 11 0 R>>>>", 11, [Wrong])
  checkNote("/F0 Do", Forms, 11, [form(L, "/OC" & Wrong)])
  checkNote("/F0 Do", Forms, 11, [form(Marked, "/Resources" & Direct)])
  checkNote("/F0 Do", Forms, 12, [form(Marked, "/Resources 12 0 R"), Direct])
  # Resources in the page itself.
  checkNote(
    fileOf(
      [
        "<</Type/Catalog/Pages 2 0 R/OCProperties<</OCGs[5 0 R]/D<<>>>>>>",
        "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 9 9]>>",
        "<</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources" & Direct & ">>",
        "<</Length 14>>stream\n" & Marked & "\nendstream",
        Groups[0],
      ]
    ),
    3,
  )

block largeArrays:
  # Each of 100 rules leads to the same 1,000 numbers, which are read for each of them.
  const Count = 100
  let long = "[/Or " & "0 ".repeat(1_000) & "8 0 R]"
  var marks, same, content = ""
  for i in 0 ..< Count:
    marks.add &"/M{i}<</Type/OCMD/VE[/Not 11 0 R]>>"
    same.add &"/M{i} 12 0 R"
    content.add &"/OC /M{i} BDC EMC "

  proc draw(marks: string, limit: int) =
    var r = open(
      [content],
      names(marks),
      [long, "<</Type/OCMD/VE[/Not 11 0 R]>>"],
      limits = PdfLimits(maxResourceValues: limit),
    )
    doAssert r.draw.told == ""

  limited("maxResourceValues"):
    draw(marks, 50_000)
  draw(marks, 200_000)
  # Layers are not looked up for a rule, so that they do not count again.
  draw(marks.replace("11 0 R", "8 0 R"), 400)
  # Many names for one rule read it once.
  draw(same, 5_000)
  # The members of /OCGs count like the parts of /VE.
  limited("maxResourceValues"):
    draw(marks.replace("/VE[/Not 11 0 R]", "/OCGs 11 0 R"), 50_000)
