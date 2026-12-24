## Before clips were kept, the triangle of `onlyWhatFollows` was no link of the list, and
## its fill named `WholePage`. Each guard was then removed alone, and the block named here
## failed:
##
## ruleOfItsOwn: `W*` apart from `W`, and from the rule of the painting operator
## onlyWhatFollows: the clip set after the items, and taken off for the next path
## rectangles: each condition of an upright rectangle, the path that is dropped, the one
## that is kept for its paint
## pathsForClipsOnly: a path kept without paint, and the clip of a path with a pattern
## withoutArea: a box that is only a line, a lone point, a path that is not there
## stateOfTheClip: `q`, `Q` and forms, a mark that hides
## turnedForms: the four corners, and corners that are finite
## refusedPaths: the clip of a path that is left out
## neverPainted: the clip of a path that a form or the end of the content cuts off
## deepChains: the depth, at 1,024 and past it
## whereItEnds: the path was placed by the matrix in force at its first operator, so a `cm`
## before `n` kept 10,10 to 30,30; the lone point was taken without the matrix

import std/[assertions, sequtils, strformat, strutils]
import nimPDFio/[geometry, limits, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[interpret, list]
import ./fuzz/fdrawpage

const
  Page = " 0 0 100 100 re f" ## An item that no smaller clip can hold.
  Triangle = "10 10 m 90 10 l 90 90 l h"
  Nested = "10 10 80 80 re 30 30 40 40 re"
  NestedPath = "10 10 m 90 10 l 90 90 l 10 90 l h 30 30 m 70 30 l 70 70 l 30 70 l h"

func told(d: PageDrawing): string =
  d.notes.mapIt($it.count & " " & $it.feature).join(", ")

func link(d: PageDrawing, id: ClipId): string =
  ## A link as its kind and shape. A box without area is `nothing`.
  let c = d.list.clips[id.int]
  case c.kind
  of ckRect:
    if c.box.isEmpty:
      result = "nothing"
    else:
      result = &"rect {c.box.x0:g} {c.box.y0:g} {c.box.x1:g} {c.box.y1:g}"
  of ckPath:
    let mark = if c.evenOdd: "path*: " else: "path: "
    result = mark & d.list.text(PathId(c.data))
  else:
    result = $c.kind

func clips(d: PageDrawing, item = 0): seq[string] =
  ## The chain of an item, the innermost link first and without the page's own.
  var at = d.list.items[item].clip
  while at != WholePage:
    result.add d.link(at)
    at = d.list.clips[at.int].parent

proc check(content: string, chain: openArray[string], paths = 1, item = 0, notes = "") =
  ## The chain of an item, how many paths are kept, and what is told.
  let d = drawn([content & Page])
  doAssert d.clips(item) == @chain, content & "\ngave " & $d.clips(item)
  doAssert d.list.pathCount == paths, content & "\nkept " & $d.list.pathCount
  doAssert d.told == notes, content & "\ntold " & d.told

func form(content: string, entries = "/BBox[0 0 100 100]"): string =
  &"<</Subtype/Form{entries}/Length {content.len}>>stream\n{content}\nendstream"

proc page(content: string, more: varargs[string]): PageDrawing =
  ## Draws with the forms `/F0` and `/F1`, or an object in the place of the second.
  const Names = "<</XObject<</F0 8 0 R/F1 9 0 R>>/Properties<</L 9 0 R>>>>"
  const Listed = "/OCProperties<</OCGs[9 0 R]/D<<>>>>"
  var r = openPdf(pageFile([content], Names, more, Listed))
  let known = r.layers
  result = r.drawList(r.page(r.readPages, 0), known)

block onlyWhatFollows:
  let d = drawn(["q " & Triangle & " W n" & Page & " Q 0 0 10 10 re f"])
  doAssert d.clips(0) == @["path: " & Triangle], $d.clips(0)
  doAssert d.list.items[1].clip == WholePage and d.told == ""
  # What the path itself paints is cut by the clip before it.
  let both = drawn(["0 0 60 60 re W n " & Triangle & " W f" & Page & Page])
  doAssert both.clips(0) == @["rect 0 0 60 60"], $both.clips(0)
  for item in 1 .. 2:
    doAssert both.clips(item) == @["path: " & Triangle, "rect 0 0 60 60"]
  # A stroke shows whole, and only the fill after it is cut.
  let stroke = drawn(["10 w 30 30 40 40 re W S 1 0 0 rg" & Page])
  doAssert stroke.list.items[0].clip == WholePage
  doAssert stroke.clips(1) == @["rect 30 30 70 70"], $stroke.clips(1)

block everyEndOfAPath:
  for (operator, items) in [
    ("n", 0),
    ("S", 1),
    ("s", 1),
    ("f", 1),
    ("F", 1),
    ("f*", 1),
    ("B", 2),
    ("B*", 2),
    ("b", 2),
    ("b*", 2),
  ]:
    for (clip, kind) in [("W", "path: "), ("W*", "path*: ")]:
      let content = &"{Triangle} {clip} {operator}"
      # The path of the clip is that of the items.
      check(content, [kind & Triangle], paths = 2, item = items)
      let d = drawn([content & Page])
      for item in 0 ..< items:
        doAssert d.list.items[item].clip == WholePage
        doAssert d.list.items[item].data == 0, "the path is kept twice"

block ruleOfItsOwn:
  check(Nested & " W* n", ["path*: " & NestedPath], paths = 2)
  check(Nested & " W n", ["path: " & NestedPath], paths = 2)
  check(Nested & " W* W n", ["path: " & NestedPath], paths = 2)
  check(Nested & " W W* n", ["path*: " & NestedPath], paths = 2)
  for (operators, clip, fill) in [("W* f", true, false), ("W f*", false, true)]:
    let d = drawn([Nested & " " & operators & Page])
    doAssert d.list.items[0].evenOdd == fill, operators
    doAssert d.list.clips[d.list.items[1].clip.int].evenOdd == clip, operators

block whereWStands:
  check("W 10 10 40 40 re n", ["rect 10 10 50 50"])
  check("10 10 40 40 re W 2 0 0 2 0 0 cm n", ["rect 20 20 100 100"])
  # A path that goes on after `W` clips with all of it.
  check("10 10 80 80 re W 30 30 40 40 re n", ["path: " & NestedPath], paths = 2)
  check(
    "10 10 80 80 re W 30 30 40 40 re f", ["path: " & NestedPath], paths = 2, item = 1
  )
  # `W` holds for one path only.
  check("10 10 40 40 re W n " & Triangle & " n", ["rect 10 10 50 50"])

block rectangles:
  const Rect = ["rect 10 20 50 80"]
  for content in [
    "10 20 40 60 re", "50 80 -40 -60 re", "10 20 40 60 re h", "10 20 40 60 re 5 5 m",
    "5 5 m 10 20 40 60 re", "10 20 m 50 20 l 50 80 l 10 80 l",
    "10 20 m 50 20 l 50 80 l 10 80 l h", "10 20 m 50 20 l 50 80 l 10 80 l 10 20 l",
    "10 20 m 50 20 l 50 80 l 10 80 l 10 20 l h", "10 20 m 10 80 l 50 80 l 50 20 l h",
    "50 80 m 50 20 l 10 20 l 10 80 l h", "q 0 1 -1 0 50 20 cm 0 0 60 40 re",
    "q 0.00000001 1 -1 0.00000001 50 20 cm 0 0 60 40 re",
  ]:
    check(content & " W n", Rect)
    check(content & " W* n", Rect)
  # The path is kept when something else needs it.
  check("10 20 40 60 re W f", Rect, paths = 2, item = 1)
  for path in [
    "10 20 m 50 20 l 50 80 l h", # An open triangle is closed by itself.
    "10 20 m 50 20 l 50 80 l",
    "10 20 m 51 21 l 50 80 l 10 80 l h", # One corner after the other out of its place
    "10 20 m 50 20 l 51 80 l 10 80 l h",
    "10 20 m 50 20 l 50 80 l 11 81 l h",
    "11 20 m 50 20 l 50 80 l 10 80 l h",
    "10 20 m 10 80 l 51 80 l 50 20 l h", # The same for one that starts upright
    "10 21 m 10 80 l 50 80 l 50 20 l h",
    "10 20 m 11 80 l 50 80 l 50 20 l h",
    "10 20 m 10 80 l 50 80 l 51 20 l h",
    "10 20 m 10 80 l 50 81 l 50 20 l h",
    "10 20 m 50 20 l 50 80 l 10 80 l 10 30 l h", # It does not end where it began.
    "10 20 m 50 20 l 50 80 l 10 80 l 15 20 l h",
    "10 20 m 50 20 l 50 80 l 10 80 l 10 20 l 60 90 l h",
    "10 20 m 50 20 50 20 50 80 c",
    "10 20 m 50 20 l 50 80 10 80 10 20 c h",
    "10 20 m 50 20 50 80 10 80 c h 10 20 m h",
    "10 20 m 50 20 l 50 80 l 10 80 l h 10 20 m 30 30 l",
    "10 20 m 50 20 l h 10 20 m 10 80 l",
    "10 20 m 50 20 l h 10 20 m 10 20 l 10 80 l",
  ]:
    check(path & " W n", ["path: " & path], paths = 2)
  let slanted = drawn(["q 1 0.1 0 1 0 0 cm 10 20 40 60 re W n Q q" & Page])
  doAssert slanted.list.clips[1].kind == ckPath

block pathsForClipsOnly:
  check(
    "/Pattern cs /P0 scn " & Triangle & " W f 0 g",
    ["path: " & Triangle],
    paths = 2,
    notes = "1 patterns",
  )
  check(
    "/Pattern cs /P0 scn 10 20 40 60 re W f 0 g",
    ["rect 10 20 50 80"],
    notes = "1 patterns",
  )
  check("10 10 m 60 60 l W n", ["path: 10 10 m 60 60 l"], paths = 2)

block withoutArea:
  for content in [
    "10 10 m W n", "10 10 0 40 re W n", "10 10 40 0 re W n", "200 200 40 40 re W n",
    "0 0 0 0 0 0 cm 10 10 40 40 re W n 1 0 0 1 0 0 cm",
    "10 10 20 20 re W n 60 60 20 20 re W n", "10 10 0 40 re W n 0 0 100 100 re W n",
  ]:
    check(content, ["nothing"])
  let flat = drawn(["0 0 0 0 0 0 cm " & Triangle & " W n" & Page])
  let box = flat.list.clips[flat.list.items[0].clip.int].box
  doAssert box.x0 == box.x1 and box.y0 == box.y1
  # A hairline in a clip that is only a line does not show either.
  for clip in ["10 10 0 40 re", "10 10 m"]:
    let hairline = drawn([clip & " W n 0 w 10 10 m 10 50 l S 10 10 m h S"])
    for item in 0 .. 1:
      doAssert hairline.clips(item) == @["nothing"], clip
      doAssert hairline.list.items[item].box.isEmpty, clip
  # Without any path there is nothing to clip with, whatever the operator.
  for operator in ["n", "f", "s"]:
    check(
      "10 10 40 40 re W n W " & operator,
      ["rect 10 10 50 50"],
      notes = "1 damaged operators",
    )
    check("W " & operator, [], notes = "1 damaged operators")

block chains:
  check("10 10 40 40 re W n 30 30 40 40 re W n", ["rect 30 30 50 50"])
  check(
    "0 0 60 60 re W n " & Triangle & " W n 20 0 60 50 re W* n",
    ["rect 20 10 60 50", "path: " & Triangle, "rect 0 0 60 60"],
    paths = 2,
  )

block stateOfTheClip:
  check("q 10 10 40 40 re W n Q", [])
  check("10 10 40 40 re W n q " & Triangle & " W n Q", ["rect 10 10 50 50"], paths = 2)
  let d = page("/F0 Do" & Page, form(Triangle & " W n" & Page), "null")
  doAssert d.clips(0) == @["path: " & Triangle, "rect 0 0 100 100"], $d.clips(0)
  doAssert d.list.items[1].clip == WholePage, "the clip ends with the form"
  let within =
    page("10 10 40 40 re W n /F0 Do" & Page, form(Triangle & " W n" & Page), "")
  doAssert within.clips(0) == @["path: " & Triangle, "rect 10 10 50 50"]
  doAssert within.clips(1) == @["rect 10 10 50 50"]
  # A mark hides what is painted, not the clip that is set within it.
  let hidden = page(
    "/OC /L BDC 10 10 40 40 re W n" & Page & " EMC" & Page,
    "null",
    "<</Type/OCG/Name(L)>>",
  )
  let shown = hidden.list.shown([false])
  doAssert not shown[hidden.list.items[0].vis.int]
  doAssert shown[hidden.list.items[1].vis.int]
  doAssert hidden.clips(1) == @["rect 10 10 50 50"], $hidden.clips(1)

block turnedForms:
  const Turn = "/BBox[0 0 40 40]/Matrix[0.6 0.8 -0.8 0.6 50 0]"
  let d = page("/F0 Do" & Page, form("-99 -99 300 300 re f", Turn), "null")
  doAssert d.clips(0) == @["path: 50 0 m 74 32 l 42 56 l 18 24 l h"], $d.clips(0)
  doAssert d.list.items[1].clip == WholePage and d.told == ""
  let eighth = page(
    "0.70710678 0.70710678 -0.70710678 0.70710678 50 0 cm /F0 Do",
    form("-99 -99 300 300 re f", "/BBox[0 0 40 40]"),
    "null",
  )
  let link = eighth.list.clips[eighth.list.items[0].clip.int]
  doAssert link.kind == ckPath and eighth.list.points(PathId(link.data)).len == 4
  doAssert abs(link.box.y1 - 56.5685) < 0.001 and link.box.x0 < 21.72
  # A box out of reach is left out, and the clip around the form stays.
  let far = page(
    "10 10 40 40 re W n /F0 Do" & Page,
    form("0 0 m 60 0 l f" & Page, "/BBox[0 0 1" & '0'.repeat(50) & " 9]"),
    "null",
  )
  # Neither its first side nor its rule goes over to a path of the form.
  for item in 0 .. 2:
    doAssert far.clips(item) == @["rect 10 10 50 50"], $far.clips(item)
  doAssert far.text[0] == "fill 0,0,0: 0 0 m 60 0 l", far.text[0]
  doAssert far.told == "1 damaged operators", far.told
  doAssert page("/F0 Do", form(Page, "/BBox[5 5 5 9]"), "null").clips == @["nothing"]

block refusedPaths:
  const
    Huge = "1" & '0'.repeat(50)
    Before = "10 10 40 40 re W n "
  for path in [
    &"0 0 m {Huge} 5 l 9 9 l W n",
    &"0 0 m W {Huge} 5 l n",
    &"{Huge} 0 m W n",
    &"0 0 {Huge} 9 re W f",
  ]:
    check(Before & path, ["rect 10 10 50 50"], notes = "1 damaged operators")
  # The path goes with a stroke that cannot be made.
  check(
    Before & &"q {Huge} w " & Triangle & " W B Q",
    ["rect 10 10 50 50"],
    notes = "1 damaged operators",
  )
  let refused = drawn([Before & &"{Huge} w " & Triangle & " W B" & Page])
  doAssert refused.clips == @["rect 10 10 50 50"], $refused.clips

block neverPainted:
  # The form ends the path and what `W` asks, also of a point alone.
  for path in [Triangle, "10 10 m"]:
    # The other damage is the missing /BBox, whose clip would take the place of this one.
    let before = page(path & " W /F0 Do" & Page & Page, form("", ""), "null")
    doAssert before.told == "2 damaged operators", path & " told " & before.told
    let within = page("/F0 Do" & Page & Page, form(path & " W"), "null")
    doAssert within.told == "1 damaged operators", path & " told " & within.told
    for d in [before, within]:
      doAssert d.list.items.allIt(it.clip == WholePage), path

block whereItEnds:
  # Each operator that ends a path, with and without `W`, places the rectangle by the
  # matrix then in force. A `cm` before the path is built does not.
  for (operator, item) in [
    ("n", 0),
    ("S", 1),
    ("s", 1),
    ("f", 1),
    ("F", 1),
    ("f*", 1),
    ("B", 2),
    ("B*", 2),
    ("b", 2),
    ("b*", 2),
  ]:
    let paths = if operator == "n": 1 else: 2
    check("10 10 20 20 re 2 0 0 2 0 0 cm " & operator, [], paths = paths, item = item)
    for rule in ["W", "W*"]:
      check(
        "10 10 20 20 re " & rule & " 2 0 0 2 0 0 cm " & operator,
        ["rect 20 20 60 60"],
        paths = paths,
        item = item,
      )
  # `q` with `cm`, and `Q`, between the first point and the end.
  check("10 10 20 20 re W q 2 0 0 2 0 0 cm Q n", ["rect 10 10 30 30"])
  check("q 2 0 0 2 0 0 cm 10 10 20 20 re W Q n", ["rect 10 10 30 30"])
  # `n` inside `q` sets the clip under the scaled matrix; `Q` puts that clip back.
  let inside = drawn(["10 10 20 20 re W q 2 0 0 2 0 0 cm n 0 0 5 5 re f Q" & Page])
  doAssert inside.clips(0) == @["rect 20 20 60 60"], $inside.clips(0)
  doAssert inside.list.items[1].clip == WholePage
  # A lone point is placed there too, and refused when that is out of reach.
  const
    Huge = "1" & '0'.repeat(39)
    Tiny = "0." & '0'.repeat(38) & "1"
  check(&"q {Huge} 0 0 1 0 0 cm 10 10 m W Q n", ["nothing"])
  check(
    &"10 10 m W {Huge} 0 0 1 0 0 cm n {Tiny} 0 0 1 0 0 cm",
    [],
    notes = "1 damaged operators",
  )
  # A form's matrix is in force from its start, and gone at its end.
  let formed = page(
    "/F0 Do 0 0 10 10 re f",
    form("10 10 10 10 re 1 0 0 1 5 0 cm f", "/BBox[0 0 200 200]/Matrix[2 0 0 2 0 0]"),
    "null",
  )
  doAssert formed.text[0] == "fill 0,0,0: 30 20 m 50 20 l 50 40 l 30 40 l h",
    formed.text[0]
  doAssert formed.text[1] == "fill 0,0,0: 0 0 m 10 0 l 10 10 l 0 10 l h", formed.text[1]
  doAssert formed.list.items[1].clip == WholePage

block deepChains:
  func nested(count: int): string =
    "q " & repeat(Triangle & " W n ", count) & Page & " Q" & Page

  for count in [100, 1_024]:
    let d = drawn([nested(count)])
    doAssert d.clips(0).len == count and d.list.items[1].clip == WholePage
  limited("maxClipDepth"):
    discard drawn([nested(1_025)])
