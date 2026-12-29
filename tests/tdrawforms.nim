## Before forms were drawn, a page of one `Do` gave an empty list, and `onlyAForm` failed.
## Each guard was then removed alone, and the block named here failed:
##
## matrixAndBox: the order of the matrices, a box of four numbers, a box that is turned
## boxesWithin, boxTooLarge: a clip cut to the one around it, and corners that are finite
## stateOfItsOwn: the state restored, `Q` that stops at the form, `BX` and `BI` of their own
## pathsCut: a path left open before a form and at its end
## ownResources, sharedResources: whose names count, and one dictionary read once
## callerResources: a form without resources used the page's /Box, so the square was black;
## two callers whose /G, /L and /C differ
## faultyEntries: each entry of the wrong kind
## drawsItself: the form that is running
## unreadableForm: the content that cannot be unpacked
## groups: the group in the list with its opacity, only one with its /S, and the state in it
## blendedGroups: the mode of the group, the normal one in it, and `blends`, from an item, a
## group with a mode, one within, one that is isolated and one that is left out
## groupsTold: each entry of the wrong kind, a flag that is no boolean, and the same of the
## page, there with knockout, which is not used
## knockoutGroups: the flag of the form handed on, a plain group kept right inside such a
## group and only there, and the opacity as shape that ends where the group begins
## groupsAndLayers: a rule that equals the one around it, which `combined` joined with
## itself, and the rule that a group begins with
## groupsInGroups: a group ended with the form, and the 65th form within the others
## limits: each limit, the budget that all resources share, and that a passed limit is no
## unreadable form
## drawsItself, readOnce: a form read once for all its uses

import std/[assertions, sequtils, strformat, strutils]
import nimPDFio/[geometry, limits, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[interpret, list]
import ./fuzz/fdrawpage

const
  Line = "0 0 m 1 1 l S"
  Drawn = "stroke 0,0,0: 0 0 m 1 1 l"
  Whole = "/BBox[0 0 100 100]"

func form(content: string, entries = Whole): string =
  &"<</Subtype/Form{entries}/Length {content.len}>>stream\n{content}\nendstream"

func names(count: int, more = ""): string =
  ## Resources that name the objects from 8 on `/F0`, `/F1` and so on.
  result = "<</XObject<<"
  for i in 0 ..< count:
    result.add &"/F{i} {8 + i} 0 R"
  result.add ">>" & more & ">>"

proc page(
    content: string, forms: openArray[string], limits = PdfLimits(), more = ""
): PageDrawing =
  var r = openPdf(pageFile([content], names(forms.len, more), forms), limits)
  result = r.drawList(r.page(r.readPages, 0))

func told(d: PageDrawing): string =
  d.notes.mapIt($it.count & " " & $it.feature).join(", ")

func clip(d: PageDrawing, item = 0): string =
  ## The box of an item's clip.
  let box = d.list.clips[d.list.items[item].clip.int].box
  &"{box.x0:g} {box.y0:g} {box.x1:g} {box.y1:g}"

proc check(d: PageDrawing, items: openArray[string], notes = "") =
  doAssert d.text == @items, "gave " & $d.text
  doAssert d.told == notes, "told " & d.told

block onlyAForm:
  # As in many maps: the page is one form, and this one draws three others.
  let d = page(
    "/F0 Do",
    [
      form("/F1 Do /F2 Do /F3 Do"),
      form(Line),
      form("1 0 0 rg 1 2 3 4 re f"),
      form(Line),
    ],
  )
  d.check([Drawn, "fill 255,0,0: 1 2 m 4 2 l 4 6 l 1 6 l h", Drawn])

block matrixAndBox:
  # The matrix of the form comes before the one in force, and the box before both.
  let d = page(
    "2 0 0 2 0 0 cm /F0 Do",
    [form("0 0 m 9 9 l S", "/Matrix[1 0 0 1 5 6]/BBox[4 3 1 2]")],
  )
  d.check(["stroke 0,0,0: 10 12 m 28 30 l"])
  doAssert d.clip == "12 16 18 18", d.clip
  doAssert page("/F0 Do", [form("0 0 9 9 re f", "/BBox[1 1 2 2]")]).clip == "1 1 2 2"
  # A quarter turn leaves the rectangle upright, also one with rounded numbers.
  for matrix in ["0 1 -1 0 50 0", "0.00000001 1 -1 0.00000001 50 0"]:
    let turned =
      page("/F0 Do", [form("0 0 m 9 9 l S", &"/BBox[0 0 10 20]/Matrix[{matrix}]")])
    doAssert turned.clip == "30 0 50 10" and turned.told == "", turned.clip
  for matrix in ["1 1 -1 1 0 0", "1 0.1 0 1 0 0", "1 0 0.1 1 0 0"]:
    let slanted =
      page("/F0 Do", [form("0 0 m 9 9 l S", &"/BBox[0 0 10 20]/Matrix[{matrix}]")])
    let link = slanted.list.clips[slanted.list.items[0].clip.int]
    doAssert link.kind == ckPath and slanted.told == "", slanted.told
  # Content that lies within the box needs no clip.
  doAssert page("/F0 Do", [form(Line, "/BBox[-9 -9 9 9]")]).list.items[0].clip ==
    WholePage

block boxesWithin:
  let d = page(
    "/F0 Do 0 0 m 99 99 l S",
    [form("/F1 Do", "/BBox[10 10 50 50]"), form("0 0 m 99 99 l S", "/BBox[0 20 30 90]")],
  )
  doAssert d.clip == "10 20 30 50", d.clip
  doAssert d.list.items[1].clip == WholePage, "the clip ends with the form"

block boxTooLarge:
  let huge = '9'.repeat(60)
  page("/F0 Do", [form(Line, &"/BBox[-{huge} 0 {huge} 9]")]).check(
    [Drawn], "1 damaged operators"
  )

block stateOfItsOwn:
  # A form starts with the state in force, and what it sets ends with it.
  page(
    "1 0 0 RG /F0 Do 0 0 m 1 1 l S",
    [form("0 0 m 1 1 l S 0 1 0 RG 1 0 0 1 5 5 cm q q 0 0 m 1 1 l S")],
  )
    .check(
      [
        "stroke 255,0,0: 0 0 m 1 1 l", "stroke 0,255,0: 5 5 m 6 6 l",
        "stroke 255,0,0: 0 0 m 1 1 l",
      ]
    )
  # It cannot restore what the page saved, and the page still can.
  page("q 1 0 0 RG /F0 Do 0 0 m 1 1 l S Q 0 0 m 1 1 l S", [form("Q Q")]).check(
    ["stroke 255,0,0: 0 0 m 1 1 l", Drawn], "2 damaged operators"
  )
  page("/F0 Do Q", [form("q q")]).check([], "1 damaged operators")
  # Neither goes `BX` into a form or out of it, nor `BI`.
  page("BX /F0 Do what", [form("what BX")]).check([], "1 damaged operators")
  page("/F0 Do what EX", [form("BX BX")]).check([], "1 damaged operators")
  page("BI /F0 Do", [form("ID x EI")]).check([], "3 damaged operators")

block pathsCut:
  page("5 5 m 6 6 l W /F0 Do S " & Line, [form("7 7 l S " & Line)]).check(
    [Drawn, Drawn], "2 damaged operators"
  )
  page("/F0 Do 7 7 l S " & Line, [form("5 5 m 6 6 l W")]).check(
    [Drawn], "2 damaged operators"
  )

block ownResources:
  const
    Red = "/ColorSpace<</C/DeviceRGB>>"
    Grey = "/Resources<</ColorSpace<</C/DeviceGray>>/XObject<</F1 9 0 R>>>>"
    Set = "/C cs 0.2 0.4 1 sc 0 0 m 1 1 l f"
    Rgb = "fill 51,102,255: 0 0 m 1 1 l"
  # Without resources of its own a form uses those of the content that draws it.
  page("/F0 Do", [form(Set)], more = Red).check([Rgb])
  page("/F0 Do", [form(Set, Whole & "/Resources null")], more = Red).check([Rgb])
  page("/F0 Do", [form("/F1 Do", Whole & Grey), form(Set)], more = Red).check(
    ["fill 255,255,255: 0 0 m 1 1 l"], "1 damaged operators"
  )
  # With some, nothing of the page's counts.
  page("/F0 Do", [form(Set, Whole & Grey)], more = Red).check(
    ["fill 255,255,255: 0 0 m 1 1 l"], "1 damaged operators"
  )
  page("/F0 Do", [form(Set, Whole & "/Resources<<>>")], more = Red).check(
    # The name is unknown, so the grey of the page's start stays, which takes one number.
    ["fill 255,255,255: 0 0 m 1 1 l"],
    "1 colour spaces, 1 damaged operators",
  )

block callerResources:
  # A form without /Resources takes the names of whoever draws it, at that drawing.
  # The page's /Box is black. A caller with its own /Box draws the other colour.
  const
    Square = "0 0 1 1 re f"
    Red = "fill 255,0,0: 0 0 m 1 0 l 1 1 l 0 1 l h"
    Blue = "fill 0,0,255: 0 0 m 1 0 l 1 1 l 0 1 l h"
    Black = "fill 0,0,0: 0 0 m 1 0 l 1 1 l 0 1 l h"
    RedBox = form("1 0 0 rg " & Square)
    BlueBox = form("0 0 1 rg " & Square)
    BlackBox = form("0 g " & Square)
    Bare = form("/Box Do")
  proc draw(content, resources: string, forms: openArray[string]): PageDrawing =
    var r = openPdf(pageFile([content], resources, forms))
    result = r.drawList(r.page(r.readPages, 0))

  # From the page: the page is the caller.
  draw("/F0 Do", "<</XObject<</F0 8 0 R/Box 9 0 R>>>>", [Bare, BlackBox]).check([Black])
  # From a form that has its own /Box. The page's black square must not win.
  draw(
    "/F0 Do",
    "<</XObject<</F0 8 0 R/Box 11 0 R>>>>",
    [
      form("/In Do", Whole & "/Resources<</XObject<</Box 10 0 R/In 9 0 R>>>>"), Bare,
      RedBox, BlackBox,
    ],
  )
    .check([Red])
  # Two callers of one form, one name, two squares. The page's /Box is neither.
  draw(
    "/F0 Do /F1 Do",
    "<</XObject<</F0 8 0 R/F1 9 0 R/Box 13 0 R>>>>",
    [
      form("/In Do", Whole & "/Resources<</XObject<</Box 11 0 R/In 10 0 R>>>>"),
      form("/In Do", Whole & "/Resources<</XObject<</Box 12 0 R/In 10 0 R>>>>"),
      Bare,
      RedBox,
      BlueBox,
      BlackBox,
    ],
  )
    .check([Red, Blue])
  # Three deep: the middle form has no dictionary, so the inner one still sees the outer.
  draw(
    "/F0 Do",
    "<</XObject<</F0 8 0 R/Box 12 0 R>>>>",
    [
      form(
        "/Mid Do", Whole & "/Resources<</XObject<</Box 11 0 R/Mid 9 0 R/In 10 0 R>>>>"
      ),
      form("/In Do"),
      Bare,
      RedBox,
      BlackBox,
    ],
  )
    .check([Red])
  # A dictionary that is present but lacks the name does not borrow it.
  draw(
    "/F0 Do",
    "<</XObject<</F0 8 0 R/Box 11 0 R>>>>",
    [
      form("/In Do", Whole & "/Resources<</XObject<</Box 10 0 R/In 9 0 R>>>>"),
      form("/Box Do", Whole & "/Resources<<>>"),
      RedBox,
      BlackBox,
    ],
  )
    .check([], "1 damaged operators")
  # Two callers of one bare form, whose /G, /L and /C differ.
  proc widthOf(d: PageDrawing, item: int): string =
    &"{d.list.styles[d.list.items[item].style].width:g}"

  let bare = "/G gs 0 0 m 5 0 l S /C cs 1 sc 0 0 1 1 re f /OC /L BDC 2 2 m 3 3 l S EMC"
  var r = openPdf(
    pageFile(
      ["/F0 Do /F1 Do"],
      "<</XObject<</F0 8 0 R/F1 9 0 R>>>>",
      [
        form(
          "/In Do",
          Whole & "/Resources<</ExtGState<</G<</LW 4>>>>/ColorSpace<</C/DeviceGray>>" &
            "/Properties<</L 11 0 R>>/XObject<</In 10 0 R>>>>",
        ),
        form(
          "/In Do",
          Whole & "/Resources<</ExtGState<</G<</LW 9>>>>/ColorSpace<</C/DeviceRGB>>" &
            "/Properties<</L 12 0 R>>/XObject<</In 10 0 R>>>>",
        ),
        form(bare),
        "<</Type/OCG/Name(a)>>",
        "<</Type/OCG/Name(b)>>",
      ],
      "/OCProperties<</OCGs[11 0 R 12 0 R]/D<<>>>>",
    )
  )
  let d = r.drawList(r.page(r.readPages, 0), r.layers)
  const
    Stroke = "stroke 0,0,0: 0 0 m 5 0 l"
    Marked = "stroke 0,0,0: 2 2 m 3 3 l"
    White = "fill 255,255,255: 0 0 m 1 0 l 1 1 l 0 1 l h"
    Dark = "fill 0,0,0: 0 0 m 1 0 l 1 1 l 0 1 l h"
  d.check([Stroke, White, Marked, Stroke, Dark, Marked], "1 damaged operators")
  doAssert widthOf(d, 0) == "4" and widthOf(d, 3) == "9"
  proc seen(on: varargs[bool]): string =
    let shown = d.list.shown(on)
    for i, item in d.list.items:
      if shown[item.vis.int]:
        result.add $i

  doAssert seen(true, false) == "01234", seen(true, false)
  doAssert seen(false, true) == "01345", seen(false, true)

block sharedResources:
  # Reading the 1,000 states again for each form would take over 100,000 values.
  var states = "<</ExtGState<<"
  for i in 0 ..< 1_000:
    states.add &"/S{i}<</LW 2>>"
  const Count = 100
  var objects = newSeqWith(Count, form("/S7 gs " & Line, Whole & "/Resources 108 0 R"))
  objects.add states & ">>>>"
  let content = toSeq(0 ..< Count).mapIt("/F" & $it & " Do").join(" ")
  let d = page(content, objects, limits = PdfLimits(maxResourceValues: 20_000))
  doAssert d.list.items.len == Count and d.list.styles.len == 1 and d.notes.len == 0

block faultyEntries:
  # What can be used is drawn, and each use of the form is told.
  for entries in [
    "",
    "/BBox[0 0 1]",
    "/BBox[0 0 1/x]",
    "/BBox 7",
    Whole & "/Matrix[1 0 0 1]",
    Whole & "/Matrix[1 0 0 1 0(x)]",
    Whole & "/Resources 7",
  ]:
    page("/F0 Do /F0 Do", [form(Line, entries)]).check(
      [Drawn, Drawn], "2 damaged operators"
    )
  # A reference in the place of a value, or of a number in it, is followed.
  let d = page(
    "/F0 Do",
    [form("0 0 m 9 9 l S", "/BBox 9 0 R/Matrix 10 0 R"), "[0 11 0 R 5 5]", "null", "2"],
  )
  doAssert d.clip == "0 2 5 5" and d.told == "", d.clip & d.told

block drawsItself:
  page("/F0 Do " & Line, [form(Line & " /F0 Do /F0 Do " & Line)]).check(
    [Drawn, Drawn, Drawn], "2 forms"
  )
  # In a circle of two, and once more after the first has ended.
  page("/F0 Do /F1 Do", [form(Line & " /F1 Do"), form("/F0 Do")]).check(
    [Drawn, Drawn], "2 forms"
  )
  # Another reference to the same form leads to it all the same.
  page("/F0 Do", [form(Line & " /F1 Do"), "8 0 R"]).check([Drawn], "1 forms")

block unreadableForm:
  page("/F0 Do /F0 Do " & Line, [form("x", Whole & "/Filter/FooDecode")]).check(
    [Drawn], "2 unreadable content streams"
  )
  page("/F0 Do /F1 Do /F9 Do", [form(""), "<</Subtype/Form>>"]).check(
    [], "2 damaged operators"
  )

block formOfALayer:
  page("/F0 Do", [form(Line, Whole & "/OC 4 0 R")]).check([Drawn], "1 layers")

func group(content: string, more = "", entries = Whole): string =
  ## A form that is a transparency group.
  form(content, entries & "/Group<</S/Transparency" & more & ">>")

const Half =
  "/ExtGState<</Half<</ca .5/CA .25>>/Clear<</ca 0>>/Hue<</BM/Hue>>/Usual<</BM/Normal>>>>"

block groups:
  # One that changes nothing is left out.
  page("/F0 Do /F0 Do", [group(Line)]).check([Drawn, Drawn])
  page("/F0 Do", [group(Line, "/I true")]).check(["isolated group", Drawn, "end"])
  # The opacity in force counts for the group, and what is in it starts without.
  page("/Half gs /F0 Do " & Line, [group(Line & " 0 0 1 1 re f")], more = Half).check(
    [
      "group at 0.5", Drawn, "fill 0,0,0: 0 0 m 1 0 l 1 1 l 0 1 l h", "end",
      "stroke 0,0,0 at 0.25: 0 0 m 1 1 l",
    ]
  )
  # Also in one that is left out, whose own opacity is that of areas.
  page("/Line gs /F0 Do", [group(Line)], more = "/ExtGState<</Line<</CA .5>>>>").check(
    [Drawn]
  )
  # A form that is no group hands its opacity on.
  page("/Half gs /F0 Do", [form(Line)], more = Half).check(
    ["stroke 0,0,0 at 0.25: 0 0 m 1 1 l"]
  )
  page("/Clear gs /F0 Do", [group("")], more = Half).check(["group at 0", "end"])

  # The clip around a group cuts the group, and one in it, such as its box, its parts.
  let
    d = page(
      "0 0 9 9 re W n /Half gs /F0 Do",
      [group("0 0 m 99 99 l S", entries = "/BBox[2 2 50 50]")],
      more = Half,
    )
    parts = d.list.items
  d.check(["group at 0.5", "stroke 0,0,0: 0 0 m 99 99 l", "end"])
  doAssert d.clip(0) == "0 0 9 9" and d.clip(1) == "2 2 50 50", d.clip(1)
  doAssert parts[0].box == parts[1].box and parts[0].box.x1 == 9

block blendedGroups:
  # The mode in force counts for the group, which is one for that alone, and what is in it
  # starts in the normal one.
  page("/Hue gs /F0 Do " & Line, [group(Line)], more = Half).check(
    ["group in Hue", Drawn, "end", "stroke 0,0,0 in Hue: 0 0 m 1 1 l"]
  )
  page("/Hue gs /Half gs /F0 Do", [group(Line, "/I true")], more = Half).check(
    ["isolated group in Hue at 0.5", Drawn, "end"]
  )
  page("/Hue gs /F0 Do", [form(Line)], more = Half).check(
    ["stroke 0,0,0 in Hue: 0 0 m 1 1 l"]
  )
  # A group says whether something in it blends, down to the next one that is isolated.
  proc blends(content: string, forms: openArray[string]): seq[bool] =
    page(content, forms, more = Half).list.groups.mapIt(it.blends)

  const
    Blended = "/Hue gs " & Line
    Inner = "/Half gs /F1 Do"
  doAssert blends(Inner, ["", group(Line)]) == [false]
  doAssert blends(Inner, ["", group(Blended)]) == [true]
  doAssert blends(Inner, ["", group(Blended & " /Usual gs " & Line)]) == [true]
  doAssert blends("/Half gs /F0 Do", [group(Inner), group(Blended)]) == [true, true]
  doAssert blends("/Half gs /F0 Do", [group(Inner), group(Blended, "/I true")]) ==
    [false, true]
  doAssert blends("/Half gs /F0 Do", [group("/Hue gs /F1 Do"), group(Line, "/I true")]) ==
    [true, false]
  # Through one that is left out, as it changes nothing, and through a form without a group.
  for between in [group("/F2 Do"), form("/F2 Do")]:
    doAssert blends("/Half gs /F0 Do", [group("/F1 Do"), between, form(Blended)]) ==
      [true]
  # One that does not blend, after one that does, changes nothing.
  doAssert blends(
    "/Half gs /F0 Do", [group("/F1 Do /F2 Do"), group(Blended), group(Line)]
  ) == [true]
  # What comes before or after a group is no part of it.
  doAssert blends(Blended & " /Usual gs /Half gs /F0 Do " & Blended, [group(Line)]) ==
    [false]

block knockoutGroups:
  proc drawn(content: string, forms: openArray[string], items: openArray[string]) =
    page(content, forms, more = "/ExtGState<</Shape<</AIS true>>>>").check(items)

  for (flags, name) in [
    ("/K true", "knockout group"),
    ("/I true/K true", "isolated knockout group"),
    ("/I true/K false", "isolated group"),
  ]:
    drawn("/F0 Do", [group(Line, flags)], [name, Drawn, "end"])
  # A plain group right in it is one thing, but what is in that one is not.
  const
    Outer = "/F1 Do " & Line
    AsShape = Drawn.replace(":", " as shape:")
  drawn(
    "/F0 Do",
    [group(Outer, "/K true"), group("/F2 Do"), group(Line)],
    ["knockout group", "group", Drawn, "end", Drawn, "end"],
  )
  # A form that is no group hands on its parts one by one, and what follows is outside.
  drawn(
    "/F0 Do /F2 Do",
    [group(Outer, "/K true"), form("/F2 Do"), group(Line)],
    ["knockout group", "group", Drawn, "end", Drawn, "end", Drawn],
  )
  # The opacity of the group is a shape, that of what is in it is not.
  drawn(
    "/Shape gs /F0 Do " & Line,
    [group(Line & " /Shape gs " & Line, "/K true")],
    ["knockout group as shape", Drawn, AsShape, "end", AsShape],
  )

block groupsTold:
  proc told(group: string, items: openArray[string], notes: string) =
    page("/F0 Do /F0 Do", [form(Line, Whole & "/Group" & group), "null", "10 0 R"])
      .check(items, notes)

  for odd in [
    "<<>>", "<</S/Foo/I true>>", " 7", "/Transparency", " 99 0 R", " 10 0 R",
    "<</S 99 0 R>>",
  ]:
    odd.told([Drawn, Drawn], "2 transparency groups")
  " null".told([Drawn, Drawn], "")
  "<</S/Transparency/I null/K false>>".told([Drawn, Drawn], "")
  "<</S/Transparency/I 1>>".told([Drawn, Drawn], "2 transparency groups")
  "<</S/Transparency/K/true>>".told([Drawn, Drawn], "2 transparency groups")

  # The page can be a group, too. A list starts on nothing, as an isolated one does.
  for (group, notes) in [
    ("", ""),
    ("<</S/Transparency/I true/CS/DeviceRGB>>", ""),
    ("<</S/Transparency/K true>>", "1 transparency groups"),
    ("<</K true>>", "1 transparency groups"),
    ("<</S/Foo>>", "1 transparency groups"),
    (" 7", "1 transparency groups"),
    (" 99 0 R", "1 transparency groups"),
  ]:
    let
      file = pageFile([Line])
      entry =
        if group == "":
          ""
        else:
          "/Group" & group
      grouped = file.replace("/Type/Page/Parent", "/Type/Page" & entry & "/Parent")
    var r = openPdf(grouped)
    r.drawList(r.page(r.readPages, 0)).check([Drawn], notes)

block groupsAndLayers:
  # Objects 11 and 12 are the layers.
  const
    Marks = "/Properties<</A 11 0 R/B 12 0 R>>"
    Marked = "/OC /B BDC 0 0 m 1 1 l S EMC " & Line
  proc drawn(content, inner: string, more = Half & Marks): DrawList =
    let file = pageFile(
      [content],
      names(2, more),
      [
        group(Marked, inner, Whole & "/OC 11 0 R"), "null", "null",
        "<</Type/OCG/Name(a)>>", "<</Type/OCG/Name(b)>>",
      ],
      "/OCProperties<</OCGs[11 0 R 12 0 R]/D<<>>>>",
    )
    var r = openPdf(file)
    let pages = r.readPages
    result = r.drawList(r.page(pages, 0), r.layers(pages, [0])).list

  func showing(list: DrawList, on: openArray[bool]): int =
    ## How many items a choice of the layers shows, markers aside.
    let shown = list.shown(on)
    for item in list.pick(shown, Box(x1: 100, y1: 100)):
      if item.kind == dkStroke:
        inc result

  for (content, inner) in [
    ("/F0 Do", ""), ("/F0 Do", "/I true"), ("/Half gs /F0 Do", "")
  ]:
    let list = drawn(content, inner)
    doAssert list.showing([true, true]) == 2
    doAssert list.showing([true, false]) == 1
    doAssert list.showing([false, true]) == 0,
      "a hidden group takes a shown layer along"
    for rule in list.rules:
      if rule.op == voAll:
        doAssert rule.count == 2 and
          list.ruleArgs[rule.first] != list.ruleArgs[rule.first + 1],
          "a rule joined with itself"

block groupsInGroups:
  proc nested(count: int): PageDrawing =
    var chain: seq[string] = @[]
    for i in 1 .. count:
      chain.add group(
        if i < count:
          &"/Half gs /F{i} Do"
        else:
          Line
      )
    result = page("/F0 Do", chain, more = Half)

  let d = nested(64)
  doAssert d.list.groups.len == 63 and d.list.items.len == 2 * 63 + 1
  doAssert d.list.groups[0].inside == 2 * 62 + 1 and d.told == ""
  limited("maxFormDepth"):
    discard nested(65)

block limits:
  var chain: seq[string] = @[]
  for i in 1 .. 5:
    chain.add form(
      if i < 5:
        &"/F{i} Do"
      else:
        Line
    )
  page("/F0 Do", chain, limits = PdfLimits(maxFormDepth: 5)).check([Drawn])
  limited("maxFormDepth"):
    discard page("/F0 Do", chain, limits = PdfLimits(maxFormDepth: 4))
  page("/F1 Do /F2 Do", chain, limits = PdfLimits(maxForms: 7)).check([Drawn, Drawn])
  limited("maxForms"):
    discard page("/F1 Do /F2 Do", chain, limits = PdfLimits(maxForms: 6))
  # The content of a form counts each time that it is drawn.
  const Used = "/F0 Do /F0 Do".len + 2 * Line.len
  page("/F0 Do /F0 Do", [form(Line)], limits = PdfLimits(maxContentBytes: Used)).check(
    [Drawn, Drawn]
  )
  limited("maxContentBytes"):
    discard
      page("/F0 Do /F0 Do", [form(Line)], limits = PdfLimits(maxContentBytes: Used - 1))
  # The states that the page saved count in the form as well, and a form saves one.
  page("q /F0 Do", [form("q")], limits = PdfLimits(maxStateDepth: 3)).check([])
  limited("maxStateDepth"):
    discard page("q /F0 Do", [form("q q")], limits = PdfLimits(maxStateDepth: 3))
  limited("maxDecodedStreamBytes"):
    discard page(
      "/F0 Do",
      [form("202020202020202020>", Whole & "/Filter/ASCIIHexDecode")],
      limits = PdfLimits(maxDecodedStreamBytes: 8),
    )
  # All resources of a page share one budget.
  const Own = Whole & "/Resources<</ExtGState 11 0 R>>"
  let states = "<</S<<>>/T[" & "0 ".repeat(100) & "]>>"
  limited("maxResourceValues"):
    discard page(
      "/F0 Do /F1 Do /F2 Do",
      [form("/S gs", Own), form("/S gs", Own), form("/S gs", Own), states],
      limits = PdfLimits(maxResourceValues: 300),
    )

block redefinedOnAForm:
  const
    Cal = "/Resources<</ColorSpace<</DefaultRGB[/CalRGB<</WhitePoint[1 1 1]>>]>>>>"
    Page = "/ColorSpace<</DefaultRGB[/CalRGB<</WhitePoint[1 1 1]>>]>>"
    Set = "1 0 0 rg 0 0 m 1 1 l f"
    Red = "fill 255,0,0: 0 0 m 1 1 l"
  page("/F0 Do", [form(Set, Whole & Cal)]).check([Red])
  page("/F0 Do", [form(Set)], more = Page).check([Red])
  page("/F0 Do", [form(Set, Whole & "/Resources<<>>")], more = Page).check([Red])

block drawnAMillionTimes:
  # Ten forms that each draw the next one ten times ask for ten thousand million lines.
  var forms: seq[string] = @[]
  for i in 1 .. 10:
    forms.add form(
      if i < 10:
        repeat("/F" & $i & " Do ", 10)
      else:
        Line
    )
  limited("maxForms"):
    discard page("/F0 Do", forms)

block readOnce:
  let d = page(
    "/F0 Do ".repeat(1_000), [form(Line)], limits = PdfLimits(maxResourceValues: 30)
  )
  doAssert d.list.items.len == 1_000
