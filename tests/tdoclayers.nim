## Before the module existed, importing it failed. Each guard was removed alone, and the
## case named beside it failed.
##
## - a group in /OCGs twice, or through a second reference: groupsListedOnce
## - a group must be an object of its own and a dictionary: groupsThatAreNone
## - the notes on /Type and /Name: groupsThatAreNone
## - /OFF after /ON, the note on both, and an unknown /BaseState: statesByDefault
## - an entry that is no layer, and lists that are no arrays: configEntriesWrong
## - a layer or array of /Order used once: orderListedTwice, orderInCircles
## - a text is a label only at the start, and no part of the layer before: orderLabels
## - a radio group used once, and a layer once in it: radioGroups
## - a configuration used once: otherConfigs
## - maxLayers, maxLayerDepth, maxLayerTextBytes: listLimits
## - objects of the search met once: formsInCircles
## - the roles these are met in: objectUsedInTwoWays
## - a listed layer that pages use is not added again: unlistedAfterListed
## - maxLayerSearch, maxLayerDepth and a page beyond a limit in the search: searchLimits
## - an object beyond a limit counts as null: layerBeyondLimit
## - what a reference led to is remembered: largeObjectNamedOften

import std/[assertions, sequtils, strutils, tables, times]
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/[layers, pages]
import ./fuzz/[fdoclayers, fdocpages]

const NoPages = "<</Type/Pages/Kids[]/Count 0>>"

func note(what: PdfNoteKind, num = 0'i32): PdfNote =
  PdfNote(what: what, num: num)

func group(name: string, more = ""): string =
  "<</Type/OCG/Name(" & name & ")" & more & ">>"

func listing(properties: string, objects: varargs[string]): string =
  ## A file without pages. The first of `objects` is number 3.
  fileOf(
    @["<</Type/Catalog/Pages 2 0 R/OCProperties" & properties & ">>", NoPages] & @objects
  )

func abc(config: string, objects: varargs[string]): string =
  ## Layers a, b and c are objects 3, 4 and 5. The first of `objects` is number 6.
  listing(
    "<</OCGs[3 0 R 4 0 R 5 0 R]/D<<" & config & ">>>>",
    @[group("a"), group("b"), group("c")] & @objects,
  )

func drawn(page: string, objects: varargs[string]): string =
  ## One page, object 3, without /OCProperties. The first of `objects` is number 4.
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[3 0 R]/Count 1>>",
      "<</Type/Page/MediaBox[0 0 9 9]" & page & ">>",
    ] & @objects
  )

func form(entries: string): string =
  "<</Type/XObject/Subtype/Form/Length 1" & entries & ">>stream\nx\nendstream"

proc read(
    pdf: string, notes: openArray[PdfNote] = [], limits = PdfLimits()
): PdfLayers =
  ## The layers of a file that must give exactly these notes, in any order.
  var r = openPdf(pdf, limits)
  result = r.layers
  for note in notes:
    doAssert note in r.notes, "missing " & $note & " in " & $r.notes
  doAssert r.notes.len == notes.len, $r.notes

func names(layers: PdfLayers): string =
  layers.list.mapIt(it.name).join(" ")

func lines(layers: PdfLayers): string =
  ## The panel, one word a line, each after as many dots as entries stand above it.
  var texts: seq[string] = @[]
  for entry in layers.panel:
    var text =
      if entry.layer == NoLayer:
        "(" & entry.label & ")"
      else:
        layers[entry.layer].name
    var above = entry.parent
    while above >= 0:
      text.insert "."
      above = layers.panel[above].parent
    texts.add text
  result = texts.join(" ")

template refuses(exceeded: string, body: untyped) =
  block:
    try:
      body
      doAssert false, "expected the limit " & exceeded
    except PdfLimitError as e:
      doAssert e.limit == exceeded, e.msg

block noLayers:
  let none = read(fileOf(["<</Type/Catalog/Pages 2 0 R>>", NoPages]))
  doAssert none.list.len == 0 and none.panel.len == 0 and none.states.len == 0
  doAssert read(listing("<</OCGs[]/D<<>>>>")).list.len == 0

block oneLayer:
  let one = read(listing("<</OCGs[3 0 R]/D<</Order[3 0 R]>>>>", group("Roads")))
  doAssert one.names == "Roads" and one.lines == "Roads"
  let layer = one[LayerId(0)]
  doAssert layer.id == PdfRef(num: 3) and layer.on and not layer.locked
  doAssert layer.entry == 0 and layer.radioGroups.len == 0

block unicodeName:
  let utf16 = "<</Type/OCG/Name<FEFF0416>>>"
  doAssert read(listing("<</OCGs[3 0 R]/D<<>>>>", utf16)).names == "Ж"
  let cut = "<</Type/OCG/Name<FEFF04>>>"
  doAssert read(listing("<</OCGs[3 0 R]/D<<>>>>", cut), [note(nkLayerName, 3)]).list.len ==
    1

block groupsListedOnce:
  let again =
    listing("<</OCGs[3 0 R 4 0 R 3 0 R 5 0 R]/D<<>>>>", group("a"), group("b"), "3 0 R")
  let layers = read(again, [note(nkLayerRepeated, 3)])
  doAssert layers.names == "a b"
  # Through a second reference alone.
  let other = listing("<</OCGs[3 0 R 4 0 R]/D<<>>>>", group("a"), "3 0 R")
  doAssert read(other, [note(nkLayerRepeated, 3)]).names == "a"

block groupsThatAreNone:
  let layers = read(
    listing(
      "<</OCGs 9 0 R/D<<>>>>",
      group("a"),
      "7",
      "<</Name(untyped)>>",
      "<</Type/OCMD/Name(typed)>>",
      "<</Type/OCG>>",
      "null",
      "[3 0 R 4 0 R 5 0 R 6 0 R 7 0 R 8 0 R 99 0 R null " & group("inline") & "]",
    ),
    [
      note(nkLayerGroup, 4),
      note(nkLayerType, 5),
      note(nkLayerType, 6),
      note(nkLayerName, 7),
      note(nkLayerGroup, 8),
      note(nkLayerGroup, 99),
      note(nkLayerGroup, 9),
    ],
  )
  doAssert layers.names == "a untyped typed "

block listsUnusable:
  doAssert read(listing("[3 0 R]", group("a")), [note(nkLayerList, 1)]).list.len == 0
  doAssert read(listing(" 3 0 R", "7"), [note(nkLayerList, 3)]).list.len == 0
  for groups in ["", "/OCGs 3 0 R"]:
    let num = if groups.len == 0: 1'i32 else: 3'i32
    let pdf = listing("<<" & groups & "/D<<>>>>", group("a"))
    doAssert read(pdf, [note(nkLayerList, num)]).list.len == 0
  # Without a default configuration all are on, and none is in the panel.
  let bare = read(listing("<</OCGs[3 0 R]>>", group("a")), [note(nkLayerConfig, 1)])
  doAssert bare.states == @[true] and bare[LayerId(0)].entry == -1

block statesByDefault:
  doAssert read(abc("")).states == @[true, true, true]
  doAssert read(abc("/OFF[4 0 R]")).states == @[true, false, true]
  doAssert read(abc("/BaseState/OFF")).states == @[false, false, false]
  doAssert read(abc("/BaseState/OFF/ON[4 0 R]")).states == @[false, true, false]
  doAssert read(abc("/BaseState/ON/OFF[3 0 R]")).states == @[false, true, true]
  doAssert read(abc("/BaseState/Unchanged")).states == @[true, true, true]
  doAssert read(abc("/BaseState 6 0 R", "/OFF")).states == @[false, false, false]
  doAssert read(abc("/BaseState/Off"), [note(nkLayerConfig, 1)]).states ==
    @[true, true, true]
  # In both lists: off, whichever stands first in the file, with a note.
  for config in ["/ON[4 0 R]/OFF[4 0 R]", "/OFF[4 0 R]/ON[4 0 R]/BaseState/OFF"]:
    let layers = read(abc(config), [note(nkLayerOnAndOff, 4)])
    doAssert not layers[LayerId(1)].on
  doAssert read(abc("/Locked 6 0 R", "[5 0 R 3 0 R]")).list.mapIt(it.locked) ==
    @[true, false, true]

block configEntriesWrong:
  let layers = read(
    abc(
      "/ON 7/OFF[4 0 R 6 0 R null 7 0 R]/Locked 7 0 R/RBGroups 8/Order 9",
      group("stray"),
      "3 0 R",
    ),
    [note(nkLayerConfig, 1), note(nkLayerConfig, 3)],
  )
  # Object 7 leads to a, so it may stand for a in /OFF.
  doAssert layers.states == @[false, false, true]
  doAssert layers.panel.len == 0 and layers.radioGroups.len == 0
  for config in [
    "/ON 7", "/OFF[null]", "/Locked 7", "/RBGroups 7", "/RBGroups[null]", "/Order 7"
  ]:
    discard read(abc(config), [note(nkLayerConfig, 1)])

block orderNested:
  let nested = read(abc("/Order[3 0 R[4 0 R[5 0 R]]]"))
  doAssert nested.lines == "a .b ..c"
  doAssert nested.list.mapIt(it.entry) == @[0, 1, 2]
  doAssert nested.panel.mapIt(it.parent) == @[-1, 0, 1]
  doAssert read(abc("/Order[3 0 R[4 0 R][5 0 R]]")).lines == "a .b .c"
  # Without a layer before it an array adds no level.
  doAssert read(abc("/Order[[3 0 R 4 0 R]5 0 R]")).lines == "a b c"
  doAssert read(abc("/Order 6 0 R", "[3 0 R 7 0 R]", "[5 0 R]")).lines == "a .c"

block orderWithoutLayer:
  let layers = read(abc("/Order[5 0 R 3 0 R]"))
  doAssert layers.names == "a b c" and layers.lines == "c a"
  doAssert layers.list.mapIt(it.entry) == @[1, -1, 0]

block orderLabels:
  doAssert read(abc("/Order[[(One)3 0 R 4 0 R][(Two)5 0 R]]")).lines ==
    "(One) .a .b (Two) .c"
  # A labelled array is a collection beside the layer before it, and ends its level.
  doAssert read(abc("/Order[3 0 R[(In)4 0 R][5 0 R]]")).lines == "a (In) .b c"
  doAssert read(abc("/Order[(Top)3 0 R[4 0 R[6 0 R 5 0 R]]]", "(Deep)")).lines ==
    "(Top) .a ..b ..(Deep) ...c"
  let labelled = read(abc("/Order[[(One)3 0 R]]"))
  doAssert labelled.panel[0].layer == NoLayer and labelled.panel[0].label == "One"
  # A text elsewhere belongs to nothing.
  doAssert read(abc("/Order[3 0 R(late)4 0 R]"), [note(nkLayerOrder, 1)]).lines == "a b"

block orderWithStrangers:
  let order = "/Order[3 0 R 6 0 R 99 0 R null 7 0 R]"
  let layers = read(
    abc(order, group("unlisted"), "[4 0 R 7]"),
    [
      note(nkLayerOrder, 1),
      note(nkLayerOrder, 6),
      note(nkLayerOrder, 7),
      note(nkLayerOrder, 99),
    ],
  )
  doAssert layers.names == "a b c" and layers.lines == "a .b"

block orderListedTwice:
  let layers = read(abc("/Order[3 0 R 4 0 R 3 0 R[5 0 R]]"), [note(nkLayerRepeated, 3)])
  doAssert layers.lines == "a b c" and layers[LayerId(0)].entry == 0
  let array = abc("/Order[3 0 R 6 0 R 4 0 R 6 0 R 7 0 R]", "[5 0 R]", "6 0 R")
  doAssert read(array, [note(nkLayerRepeated, 6)]).lines == "a .c b"

block orderInCircles:
  let own = abc("/Order 6 0 R", "[3 0 R 6 0 R 4 0 R]")
  doAssert read(own, [note(nkLayerRepeated, 6)]).lines == "a b"
  let two = abc("/Order[6 0 R]", "[3 0 R 7 0 R]", "[4 0 R 6 0 R]")
  doAssert read(two, [note(nkLayerRepeated, 6)]).lines == "a .b"
  # Arrays that name the next one twice would stand for 2^40 entries.
  var doubling: seq[string] = @[]
  for i in 0 ..< 40:
    doubling.add "[" & ($(i + 7) & " 0 R ").repeat(2) & "]"
  doubling.add "[4 0 R]"
  var notes: seq[PdfNote] = @[]
  for i in 0 ..< 40:
    notes.add note(nkLayerRepeated, int32(i + 7))
  doAssert read(abc("/Order 6 0 R", doubling), notes).lines == "b"

block radioGroups:
  let layers = read(
    abc("/RBGroups[[3 0 R 4 0 R 3 0 R]6 0 R[]6 0 R null[null]]", "[5 0 R 4 0 R]"),
    [note(nkLayerRepeated, 6), note(nkLayerConfig, 1)],
  )
  doAssert layers.radioGroups == @[@[LayerId(0), LayerId(1)], @[LayerId(2), LayerId(1)]]
  doAssert layers.list.mapIt(it.radioGroups) == @[@[0], @[0, 1], @[1]]

block otherConfigs:
  func configs(list: string): string =
    listing("<</OCGs[]/D<</Name(default)>>/Configs" & list & ">>", "<</Name(Print)>>")

  doAssert read(configs("[3 0 R<</Name(Screen)>><<>>]")).configs ==
    @["Print", "Screen", ""]
  let odd = read(
    configs("[3 0 R 3 0 R 7<</Name 7>>]"),
    [note(nkLayerRepeated, 3), note(nkLayerConfig, 1), note(nkLayerName, 1)],
  )
  doAssert odd.configs == @["Print", ""]
  doAssert read(configs(" 7"), [note(nkLayerConfig, 1)]).configs.len == 0

block automaticStates:
  let states = "/AS[<</Event/View/Category[/Zoom]/OCGs[3 0 R]>>]"
  doAssert read(abc(states), [note(nkLayerAutomatic)]).states == @[true, true, true]
  let usage = group("a", "/Usage<</Print<</PrintState/OFF>>>>")
  let two = listing("<</OCGs[3 0 R 4 0 R]/D<<>>>>", usage, usage)
  doAssert read(two, [note(nkLayerAutomatic)]).states == @[true, true]

block listLimits:
  let three = abc("/Order[[(One)3 0 R[4 0 R]]]")
  doAssert read(three, limits = PdfLimits(maxLayers: 3)).list.len == 3
  refuses("maxLayers"):
    discard read(three, limits = PdfLimits(maxLayers: 2))
  doAssert read(three, limits = PdfLimits(maxLayerDepth: 3)).panel.len == 3
  refuses("maxLayerDepth"):
    discard read(three, limits = PdfLimits(maxLayerDepth: 2))
  # Three names of one byte and the label.
  doAssert read(three, limits = PdfLimits(maxLayerTextBytes: 6)).list.len == 3
  refuses("maxLayerTextBytes"):
    discard read(three, limits = PdfLimits(maxLayerTextBytes: 5))
  # A chain of arrays far longer than the stack is deep.
  var chain: seq[string] = @[]
  for i in 0 ..< 100_000:
    chain.add "[" & $(i + 7) & " 0 R]"
  refuses("maxLayerDepth"):
    discard read(abc("/Order 6 0 R", chain))

block layerBeyondLimit:
  let pdf = listing("<</OCGs[3 0 R 4 0 R]/D<<>>>>", group("too long"), group("b"))
  let tight = PdfLimits(maxStringBytes: 4)
  let layers = read(pdf, [note(nkObjectUnreadable, 3), note(nkLayerGroup, 3)], tight)
  doAssert layers.names == "b"

const PageMarks = "/Resources<</Properties<</MC0 4 0 R/MC1 5 0 R/MC2 4 0 R>>>>"

block layersOfPage:
  let unlisted = [note(nkLayerUnlisted)]
  let layers = read(drawn(PageMarks, group("Roads"), group("Rivers")), unlisted)
  doAssert layers.names == "Roads Rivers" and layers.panel.len == 0
  doAssert layers.states == @[true, true]
  doAssert layers.list.allIt(not it.locked and it.entry == -1)
  # Inherited resources, and objects of their own at every step.
  func inherited(page: string): string =
    fileOf(
      [
        "<</Type/Catalog/Pages 2 0 R>>",
        "<</Type/Pages/Kids[3 0 R 3 0 R]/Count 2/Resources 4 0 R/MediaBox[0 0 9 9]>>",
        "<</Type/Page" & page & ">>",
        "<</Properties 5 0 R>>",
        "<</MC0 6 0 R>>",
        group("a"),
      ]
    )

  let twice = [note(nkLayerUnlisted), note(nkPageRepeated, 3)]
  doAssert read(inherited(""), twice).names == "a"
  # Resources that cannot be read give way to those above.
  doAssert read(inherited("/Resources 9 0 R"), twice).names == "a"

block layersOfNestedForms:
  # Neither the page nor the first form names the layer itself.
  let nested = drawn(
    "/Resources<</XObject<</F 4 0 R>>>>",
    form("/Resources<</XObject<</G 5 0 R>>>>"),
    form("/Resources 6 0 R"),
    "<</Properties<</MC0 7 0 R>>>>",
    group("Contours"),
  )
  doAssert read(nested, [note(nkLayerUnlisted)]).names == "Contours"

block layersOfXObjects:
  # The /OC of a form or image, and a membership dictionary, name layers too.
  let marked = drawn(
    "/Resources<</XObject<</I 4 0 R/F 5 0 R>>>>",
    form("/OC 6 0 R").replace("/Form", "/Image"),
    form("/OC<</Type/OCMD/OCGs[7 0 R 6 0 R]/VE[/Not[/And 8 0 R 7 0 R]]>>"),
    group("a"),
    group("b"),
    group("c"),
  )
  doAssert read(marked, [note(nkLayerUnlisted)]).names == "a b c"

block propertiesThatAreNoLayers:
  let other = "/Resources<</Properties<</P 4 0 R/Q<</MCID 1>>/R 7/S 99 0 R>>>>"
  doAssert read(drawn(other, "<</Type/Metadata/Name(x)>>")).list.len == 0
  let inline = "/Resources<</Properties<</P" & group("inline") & ">>>>"
  doAssert read(drawn(inline), [note(nkLayerGroup, 3)]).list.len == 0

block unlistedAfterListed:
  let pdf = fileOf(
    [
      "<</Type/Catalog/Pages 2 0 R/OCProperties" &
        "<</OCGs[5 0 R]/D<</BaseState/OFF/Order[5 0 R]/Locked[5 0 R]>>>>>>",
      "<</Type/Pages/Kids[3 0 R]/Count 1>>",
      "<</Type/Page/MediaBox[0 0 9 9]/Resources<</Properties<</A 4 0 R/B 5 0 R>>>>>>",
      group("found"),
      group("listed"),
    ]
  )
  let layers = read(pdf, [note(nkLayerUnlisted)])
  doAssert layers.names == "listed found" and layers.states == @[false, true]
  doAssert layers.list.mapIt(it.locked) == @[true, false]
  # All that the pages use are listed, so there is nothing to note.
  doAssert read(pdf.replace("/A 4 0 R", "/A 5 0 R")).names == "listed"

block chosenPages:
  let pdf = fileOf(
    [
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 9 9]>>",
      "<</Type/Page/Resources<</Properties<</A 5 0 R>>>>>>",
      "<</Type/Page/Resources<</Properties<</A 6 0 R>>>>>>",
      group("first"),
      group("second"),
    ]
  )
  var r = openPdf(pdf)
  let pages = r.readPages
  doAssert r.layers.names == "first second"
  doAssert r.layers(pages, [1]).names == "second"
  doAssert r.layers(pages, [1, 0]).names == "second first"
  doAssert r.layers(pages, []).list.len == 0
  doAssertRaises PdfError:
    discard r.layers(pages, [2])

block formsInCircles:
  let circle = drawn(
    "/Resources 5 0 R",
    form("/Resources 5 0 R"),
    "<</XObject<</F 4 0 R/G 6 0 R>>/Properties<</A 7 0 R>>>>",
    form("/Resources<</XObject<</F 4 0 R/G 6 0 R/H 8 0 R>>>>/OC 9 0 R"),
    group("a"),
    "6 0 R",
    "<</Type/OCMD/OCGs[7 0 R]/VE 10 0 R>>",
    "[/Or 10 0 R 9 0 R]",
  )
  doAssert read(circle, [note(nkLayerUnlisted)]).names == "a"
  # Forms that draw the next one through two references would be drawn 2^40 times.
  var doubling: seq[string] = @[]
  for i in 0 ..< 40:
    let next = $(2 * i + 6) & " 0 R/B " & $(2 * i + 7) & " 0 R"
    doubling.add form("/Resources<</XObject<</A " & next & ">>>>")
    doubling.add $(2 * i + 4) & " 0 R"
  doubling.add form("/OC 86 0 R")
  doubling.add "84 0 R"
  doubling.add group("a")
  doAssert read(
    drawn("/Resources<</XObject<</A 4 0 R>>>>", doubling), [note(nkLayerUnlisted)]
  ).names == "a"

block objectUsedInTwoWays:
  # Naming the layer as an XObject first must not hide it, nor a dictionary that serves
  # as resources and as properties.
  let twice = drawn(
    "/Resources 4 0 R", "<</XObject<</A 5 0 R>>/Properties 4 0 R/B 5 0 R>>", group("a")
  )
  doAssert read(twice, [note(nkLayerUnlisted)]).names == "a"
  let xObject = drawn(
    "/Resources<</XObject<</A 5 0 R/F 4 0 R>>>>",
    form("/Resources<</Properties<</B 5 0 R>>>>"),
    group("a"),
  )
  doAssert read(xObject, [note(nkLayerUnlisted)]).names == "a"

block searchLimits:
  let pdf = drawn(
    "/Resources<</Properties<</A 5 0 R>>/XObject<</F 4 0 R>>>>",
    form("/Resources<</Properties<</B 6 0 R>>>>"),
    group("a"),
    group("b"),
  )
  let found = [note(nkLayerUnlisted)]
  let cut = [note(nkLayerUnlisted), note(nkLayerSearchCut)]
  doAssert read(pdf, found, PdfLimits(maxLayerSearch: 3)).names == "a b"
  doAssert read(pdf, cut, PdfLimits(maxLayerSearch: 2)).names == "a"
  doAssert read(pdf, found, PdfLimits(maxLayerDepth: 1)).names == "a b"
  doAssert read(pdf, cut, PdfLimits(maxLayerDepth: 0)).names == "a"
  # A page beyond a limit leaves those of the others.
  let two = fileOf(
    [
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 9 9]>>",
      "<</Type/Page/Resources 6 0 R>>",
      "<</Type/Page/Resources<</Properties<</A 5 0 R>>>>>>",
      group("a"),
      "<</Font(too long)>>",
    ]
  )
  doAssert read(two, cut, PdfLimits(maxStringBytes: 4)).names == "a"
  doAssert read(two, cut, PdfLimits(maxStringBytes: 4, maxLayerSearch: 1)).names == "a"

block pagesAfterLimit:
  # The search is over after the first page, and says so although nothing is counted.
  let pdf = fileOf(
    [
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 9 9]>>",
      "<</Type/Page/Resources<</Properties<</A 5 0 R>>>>>>",
      "<</Type/Page>>",
      group("a"),
    ]
  )
  let cut = [note(nkLayerUnlisted), note(nkLayerSearchCut)]
  doAssert read(pdf, cut, PdfLimits(maxLayerSearch: 1)).names == "a"

block largeObjectNamedOften:
  # Copying the array at every mention would take most of a minute.
  let large = "[" & "7 ".repeat(100_000) & "]"
  let often = "[" & "6 0 R ".repeat(5_000) & "]"
  let started = cpuTime()
  let layers = read(
    listing(
      "<</OCGs 7 0 R/D<</ON 7 0 R/OFF 7 0 R/Order 7 0 R/RBGroups 7 0 R>>" &
        "/Configs 7 0 R>>",
      group("a"),
      group("b"),
      group("c"),
      large,
      often,
    ),
    [
      note(nkLayerGroup, 6),
      note(nkLayerRepeated, 6),
      note(nkLayerConfig, 7),
      note(nkLayerConfig, 6),
      note(nkLayerOrder, 6),
    ],
  )
  doAssert layers.list.len == 0
  doAssert cpuTime() - started < 10, "a large object was looked up at every mention"

block manyLayers:
  # Every list names every layer, in an order that is the worst for a search by position.
  const Count = 10_000
  var objects: seq[string] = @[]
  var forward, backward = ""
  for i in 0 ..< Count:
    objects.add group("layer " & $i)
    forward.add $(i + 3) & " 0 R "
    backward.add $(Count - i + 2) & " 0 R "
  let config =
    "/D<</BaseState/OFF/ON[" & backward & "]/Locked[" & backward & "]/Order[" & backward &
    "]/RBGroups[[" & backward & "]]>>"
  let pdf = listing("<</OCGs[" & forward & "]" & config & ">>", objects)
  let started = cpuTime()
  let layers = read(pdf)
  let took = cpuTime() - started
  echo Count, " layers listed in ", formatFloat(took * 1000, ffDecimal, 1), " ms"
  doAssert layers.list.len == Count and layers.panel.len == Count
  doAssert layers.list.allIt(it.on and it.locked and it.radioGroups == @[0])
  doAssert layers[LayerId(0)].entry == Count - 1
  doAssert took < 10

block seedsOfFuzzing:
  # The checks of the fuzz target hold for its seeds, whole and cut anywhere.
  for seed in layerSeeds():
    for size in 0 .. seed.len:
      checkLayers(seed[0 ..< size])
