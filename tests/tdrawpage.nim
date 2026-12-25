## Before the module existed, importing it failed. Each guard was then removed alone, and
## the block named here failed:
##
## damagedOperators: the operands an operator needs, their number and kind, surplus and
## unreadable ones, a segment without a point, `Q` without `q`, the ranges of width, cap,
## join, mitre limit and dashes, unusable entries of `gs`, unknown colour spaces, unknown
## operators outside `BX`, an array that an operator interrupts
## refusedNumbers: a finite number, the path left out whole, the refused stroke
## joinedStreams: strings, hex strings and inline images that end with their stream
## passedOver: the text after `EI`, and the white space before it
## contentThatEndsTooSoon: operands without an operator, a path that is never painted
## limits: each limit, once for each place that checks it
## unreadableStreams: a passed limit, and the error when no stream can be read
## colours, opacity, patternsPaintNothing, hugePageBox: the ranges named there
## blendModes: the first known name of an array, what is no name before it, an unknown one
## told, `Compatible`, and the mode before that a number or null leaves
## blendedItems: the mode of each kind of item
## areaAndOutline: a group for an opacity of each part and for a blend mode, no line without
## opacity, and none left out where it stands alone
## opacityAsShape: each value of /AIS, `Q`, and the flag of each kind of item
## toldOnce: each feature's count, `ID` without `BI`, wrong blend modes and masks, null
## entries, objects that are neither image nor form
## numbersLikeTheLexer: a double minus, a missing digit, a sign or point too many
## operandRule: the count in `run` ignored a name, and `deviceRedefined` noted a key:
## `9 /DeviceRGB cs`, a bare `BMC` and `/DefaultRGB` null then passed
## whereThePathEnds, nothingToUndo: each point was placed by the matrix in force at its own
## operator, so those written before a `cm` or a `Q` stayed where they were
## refusedWhereItEnds: the refused path stayed in the builder and led the next one
## limits: an open path counted no points, so one that never ends had no limit
## sameNumbers: the numbers of the content were rounded before the matrix

import std/[assertions, random, sequtils, strformat, strutils]
import nimPDFio/[content, document, geometry, lexer, limits, objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[build, interpret, list, scan]
import ./fuzz/fdrawpage

func style(d: PageDrawing, item = 0): string =
  ## Width, cap, join, mitre limit, dash and pen of a stroke.
  let s = d.list.styles[d.list.items[item].style]
  let dash = d.list.dashes[s.dashFirst ..< s.dashFirst + s.dashCount].mapIt(&"{it:g}")
  &"{s.width:g} {s.cap} {s.join} {s.miterLimit:g} [{dash.join(\" \")}] {s.dashPhase:g} " &
    &"{s.pen[0]:g} {s.pen[1]:g} {s.pen[2]:g} {s.pen[3]:g}"

func damage(d: PageDrawing): int =
  for note in d.notes:
    if note.feature == dfDamage:
      result = note.count

proc check(content: string, items: openArray[string], damage = 0) =
  let d = drawn([content])
  doAssert d.text == @items, content & "\ngave " & $d.text
  doAssert d.damage == damage, content & "\nhas the notes " & $d.notes

block writerAndBuilderAgree:
  var c: Content
  var shape: PdfPath
  shape.moveTo(10, 10)
  shape.lineTo(20, 10)
  shape.curveTo(21, 12, 22, 14, 20, 20)
  shape.close()
  shape.rect(12, 12, 4, 4)
  c.saved:
    c.transform(2, 0, 0, 2, 5, 5)
    c.setStroke(rgb(1, 0, 0))
    c.setFill(cmyk(0, 1, 1, 0))
    c.setLine(1.5, capRound, joinBevel)
    c.setDash([4.0, 2.0], 1)
    c.fillStroke(shape, frEvenOdd)
    c.stroke(shape)
  c.saved:
    c.setFill(grey(1))
    c.fill(shape)
  var doc = initPdfDocument()
  doc.addPage(PageSize(width: 100, height: 100), c)
  doc.finish()
  var r = openPdf(doc.take())
  let got = r.drawList(r.page(r.readPages, 0))

  var b = initDrawBuilder(Box(x1: 100, y1: 100))
  proc addShape(b: var DrawBuilder, scale, move: float32): int32 =
    func at(x, y: float32): Point =
      Point(x: x * scale + move, y: y * scale + move)

    b.moveTo(at(10, 10))
    b.lineTo(at(20, 10))
    b.cubicTo(at(21, 12), at(22, 14), at(20, 20))
    b.closePath()
    b.moveTo(at(12, 12))
    b.lineTo(at(16, 12))
    b.lineTo(at(16, 16))
    b.lineTo(at(12, 16))
    b.closePath()
    b.endPath().int32

  let
    style = b.addStyle(
      StrokeStyle(width: 1.5, pen: [2'f32, 0, 0, 2], cap: 1, join: 2, dashPhase: 1),
      [4'f32, 2],
    )
    both = b.addShape(2, 5)
    red = b.addPaint(Paint(rgb: [255'u8, 0, 0]))
  b.addItem(DrawItem(kind: dkFill, evenOdd: true, paint: red, data: both))
  b.addItem(DrawItem(kind: dkStroke, style: style, paint: red, data: both))
  let line = b.addShape(2, 5)
  b.addItem(DrawItem(kind: dkStroke, style: style, paint: red, data: line))
  let area = b.addShape(1, 0)
  let white = b.addPaint(Paint(rgb: [255'u8, 255, 255]))
  b.addItem(DrawItem(kind: dkFill, paint: white, data: area))
  doAssert got.list == b.finish(), $got.text
  doAssert got.notes.len == 0

block pathOperators:
  check("1 2 m 3 4 l S", ["stroke 0,0,0: 1 2 m 3 4 l"])
  check("1 2 m 1 1 2 2 3 3 c S", ["stroke 0,0,0: 1 2 m 1 1 2 2 3 3 c"])
  check("1 2 m 3 4 l 5 5 6 6 v S", ["stroke 0,0,0: 1 2 m 3 4 l 3 4 5 5 6 6 c"])
  check("1 2 m 5 5 6 6 y S", ["stroke 0,0,0: 1 2 m 5 5 6 6 6 6 c"])
  check("1 2 3 4 re S", ["stroke 0,0,0: 1 2 m 4 2 l 4 6 l 1 6 l h"])
  # After a closed subpath the next one starts where that did.
  check("1 2 m 3 4 l h 5 6 l S", ["stroke 0,0,0: 1 2 m 3 4 l h 1 2 m 5 6 l"])
  check("1 2 3 4 re h 9 9 l S", ["stroke 0,0,0: 1 2 m 4 2 l 4 6 l 1 6 l h 1 2 m 9 9 l"])
  # A point that nothing follows draws nothing, but a closed one is a dot.
  check("50 60 m 1 2 m 3 4 l 90 90 m S", ["stroke 0,0,0: 1 2 m 3 4 l"])
  check("1 2 m S 1 2 m h S", ["stroke 0,0,0: 1 2 m h"])

block paintingOperators:
  const Line = "1 2 m 3 4 l"
  for (operator, kinds, ending) in [
    ("S", @["stroke"], ""),
    ("s", @["stroke"], " h"),
    ("f", @["fill"], ""),
    ("F", @["fill"], ""),
    ("f*", @["fill*"], ""),
    ("B", @["fill", "stroke"], ""),
    ("B*", @["fill*", "stroke"], ""),
    ("b", @["fill", "stroke"], " h"),
    ("b*", @["fill*", "stroke"], " h"),
    ("n", @[], ""),
  ]:
    check(Line & " " & operator, kinds.mapIt(it & " 0,0,0: " & Line & ending))
    check(operator, []) # Without a path nothing is painted, and nothing is wrong.
  let d = drawn([Line & " B"])
  doAssert d.list.pathCount == 1, "an area and its outline share the path"

block stateOperators:
  check(
    "q 1 0 0 1 10 20 cm 0 0 m 1 1 l S Q 0 0 m 1 1 l S",
    ["stroke 0,0,0: 10 20 m 11 21 l", "stroke 0,0,0: 0 0 m 1 1 l"],
  )
  # The matrix of `cm` comes before the one in force.
  check(
    "2 0 0 2 0 0 cm 1 0 0 1 5 5 cm 0 0 m 1 1 l S", ["stroke 0,0,0: 10 10 m 12 12 l"]
  )
  let d = drawn(["q 1 0 0 RG 5 w 0.5 g /Clear gs Q 0 0 m 1 1 l B"])
  doAssert d.text == @["fill 0,0,0: 0 0 m 1 1 l", "stroke 0,0,0: 0 0 m 1 1 l"]
  doAssert d.style(1) == "1 0 0 10 [] 0 1 0 0 1", d.style(1)

block lineStyles:
  const Line = " 0 0 m 1 1 l S "
  doAssert drawn(["3 w 1 J 2 j 4 M [2 1] 5 d" & Line]).style == "3 1 2 4 [2 1] 5 1 0 0 1"
  doAssert drawn(["[2] 5 d [] 0 d" & Line]).style == "1 0 0 10 [] 0 1 0 0 1"
  doAssert drawn(["0 w 0 2 -1 0 7 8 cm" & Line]).style == "0 0 0 10 [] 0 0 2 -1 0"
  doAssert drawn(["/Pen gs" & Line]).style == "3 1 2 4 [2 1] 0.5 1 0 0 1"
  # Equal styles and colours are stored once, whatever was set in between.
  let d = drawn(
    [
      "2 w[3]0 d 1 0 0 RG" & Line & "5 w[]0 d 0 G q" & Line & "Q 2 w [3.0] 0 d 1 0 0 RG" &
        Line & "2 w" & Line
    ]
  )
  doAssert d.list.styles.len == 2 and d.list.dashes == @[3'f32], $d.list.styles
  doAssert d.list.items.mapIt(it.style) == @[0'i32, 1, 0, 0]
  doAssert d.list.paints.len == 2

block opacity:
  check(
    "/Clear gs 0 0 m 1 1 l f 0 0 m 1 1 l S",
    ["fill 0,0,0 at 0.25: 0 0 m 1 1 l", "stroke 0,0,0 at 0.5: 0 0 m 1 1 l"],
  )

  check(
    "/Much gs 0 0 m 1 1 l f 0 0 m 1 1 l S",
    ["fill 0,0,0: 0 0 m 1 1 l", "stroke 0,0,0 at 0: 0 0 m 1 1 l"],
  )

block areaAndOutline:
  # The line knocks out the area where either can be seen through.
  const
    Line = "0 0 m 1 1 l"
    Area = "fill 0,0,0: " & Line
    Outline = "stroke 0,0,0"
  check(
    "/Clear gs " & Line & " B",
    [
      "knockout group",
      "fill 0,0,0 at 0.25: " & Line,
      Outline & " at 0.5: " & Line,
      "end",
    ],
  )
  check(
    "/Odd gs " & Line & " B",
    ["knockout group", Area, Outline & " at 0.5: " & Line, "end"],
    1,
  )
  check(
    "/Odd gs /Dodge gs /Listed gs " & Line & " b*",
    [
      "knockout group",
      "fill* 0,0,0 in Screen at 0.5: " & Line & " h",
      Outline & " in Screen at 0.5: " & Line & " h",
      "end",
    ],
    1,
  )
  check(
    "/Blend gs " & Line & " B",
    [
      "knockout group",
      "fill 0,0,0 in Multiply: " & Line,
      Outline & " in Multiply: " & Line,
      "end",
    ],
  )
  # A line without opacity is left out, and an area without one is not.
  check("/Much gs " & Line & " B", [Area])
  check("/Much gs /Blend gs " & Line & " B", ["fill 0,0,0 in Multiply: " & Line])
  # Nor is there a group where a pattern paints one of them.
  check("/Clear gs /Pattern cs /P0 scn " & Line & " B", [Outline & " at 0.5: " & Line])
  let d = drawn(["0 0 5 5 re W n /Clear gs 1 1 m 9 9 l B 1 1 m 9 9 l W* B"])
  doAssert d.list.groups.len == 2 and d.list.groups[1].knockout
  doAssert d.list.items[0].clip == WholePage and d.list.items[1].clip != WholePage,
    "the parts have the clip, and the group has none"
  doAssert d.list.pathCount == 2, "an area and its outline share the path"

block opacityAsShape:
  proc shapes(content: string): seq[bool] =
    drawn([content]).list.items.mapIt(it.alphaIsShape)

  const Line = " 0 0 m 1 1 l S "
  doAssert shapes(Line & "q /Shape gs" & Line & "/NullShape gs" & Line & "Q" & Line) ==
    [false, true, true, false]
  doAssert shapes("/Shape gs /NoShape gs" & Line) == [false]
  # What is no boolean counts as false, and is told.
  check("/Shape gs /OddShape gs" & Line, ["stroke 0,0,0: 0 0 m 1 1 l"], 1)
  doAssert shapes("/Shape gs /Clear gs 0 0 m 1 1 l B") == [false, true, true, false]

proc checkColour(setting, colour: string, damage = 0) =
  check(setting & " 0 0 m 1 1 l f", ["fill " & colour & ": 0 0 m 1 1 l"], damage)
  # The operators for strokes are spelled in capitals.
  var words = setting.split(' ')
  for word in words.mitems:
    if word in ["g", "rg", "k", "cs", "sc", "scn"]:
      word = word.toUpperAscii
  check(
    words.join(" ") & " 0 0 m 1 1 l S", ["stroke " & colour & ": 0 0 m 1 1 l"], damage
  )

block colours:
  checkColour("0.5 g", "128,128,128")
  checkColour("1 0.5 0 rg", "255,128,0")
  checkColour("0.25 0 1 0.5 k", "64,128,0")
  checkColour("2 -1 0 rg", "255,0,0")
  checkColour("/DeviceGray cs 1 sc", "255,255,255")
  checkColour("/DeviceRGB cs 0 1 0 sc", "0,255,0")
  checkColour("/DeviceCMYK cs 0 1 0 0 scn", "255,0,255")
  checkColour("1 0 0 rg /DeviceRGB cs", "0,0,0")
  checkColour("/Same cs 0 0 1 sc", "0,0,255")
  checkColour("/Boxed cs 0 0 0 0 sc", "255,255,255")

block otherColourSpaces:
  checkColour("/Ink cs 0.2 scn", "51,51,51")
  checkColour("/Profile cs 0 1 0 scn", "0,255,0")
  checkColour("/Profile cs 0 1 0 0 scn", "255,0,255")
  checkColour("1 g /Ink cs 0.2 0.3 scn", "0,0,0")

block patternsPaintNothing:
  check("/Pattern cs /P0 scn 0 0 m 1 1 l B", ["stroke 0,0,0: 0 0 m 1 1 l"])
  check("/Hatch CS 1 0 0 /P0 SCN 0 0 m 1 1 l B", ["fill 0,0,0: 0 0 m 1 1 l"])
  let d = drawn(["/Pattern cs /P0 scn 0 0 m 1 1 l f 1 0 0 rg 0 0 m 1 1 l f"])
  doAssert d.text == @["fill 255,0,0: 0 0 m 1 1 l"]
  doAssert d.list.pathCount == 1, "a path nobody paints is not kept"

block passedOver:
  const Line = " 1 2 m 3 4 l S"
  for content in [
    "BT /F1 9 Tf 1 0 0 1 5 5 Tm (a\\)b(c) S \\\\) Tj [(d]) -20 <65>] TJ (e) ' 1 2 (f) \" ET",
    "0.5 Tc 1 Tw 90 Tz 9 TL 1 Tr 2 Ts 1 2 Td 1 2 TD T* /Perceptual ri 1 i",
    "/S0 sh /Drawing Do", "/OC /L0 BDC /Span <</A[1<</B(>>)>>]>> BDC EMC EMC",
    "/T MP /T /P DP /T BMC EMC", "BX what 1 2 ever EX", "% 9 9 m 5 5 l S\n",
    "BI /W 2 /H 1 /CS /G /BPC 8 ID \x01\x02 EI",
    "BI /W 9 ID S EI\x01 S EI \xFF 1 1 m 2 2 l S\nEI", "BI /F /AHx ID 0102>EI",
    "BI ID xEI 9 9 m 8 8 l S\nEI",
  ]:
    check(content & Line, ["stroke 0,0,0:" & Line[0 .. ^3]])

proc missing(content: string): string =
  ## The notes of a page with this content, as a program would show them.
  drawn([content]).notes.mapIt($it.count & " " & $it.feature).join(", ")

block toldOnce:
  const Line = " 0 G 1 2 m 3 4 l S "
  for (content, notes) in [
    ("BT (a) Tj [(b) 5] TJ (c) ' 1 2 (d) \" 5 5 Td ET", "4 text"),
    ("/Picture Do /Picture Do BI ID x EI", "1 images"),
    ("/Drawing Do", ""),
    ("0 0 5 5 re W n 0 0 5 5 re W* f", ""),
    ("/S0 sh /S0 sh", "2 shadings"),
    (
      "/Pattern cs /P0 scn 0 0 m 1 1 l f /Pattern CS /P0 SCN 0 0 m 1 1 l B",
      "2 patterns",
    ),
    ("/Blend gs /Plain gs /Listed gs", ""),
    ("/New gs /New gs", "2 blend modes"),
    ("/Mask gs /Plain gs", "1 soft masks"),
    ("/Ink cs /Profile CS", "2 colour spaces"),
    ("/OC /L0 BDC EMC /Span /P BDC EMC /OC BMC EMC", "1 layers"),
    ("/DeviceRGB cs /Same cs /Boxed CS /Pattern cs 0 g", ""),
    ("/Pen gs /Null gs", ""),
    ("ID", "1 damaged operators"),
    ("sh Do", "2 damaged operators"),
    ("/Neither Do /None Do", "2 damaged operators"),
    ("/Wrong gs /WrongMask gs", "2 damaged operators"),
    ("BI ID \x01", "1 images, 1 damaged operators"),
    ("(a) Tj 0 0 5 5 re W n (b) Tj Q", "2 text, 1 damaged operators"),
  ]:
    doAssert missing(content) == notes, content & " gave " & missing(content)
    # The rest of the page is drawn all the same.
    if "\x01" notin content:
      let list = drawn([content & Line]).list
      let last = list.items[^1]
      doAssert last.kind == dkStroke and list.text(PathId(last.data)) == "1 2 m 3 4 l",
        content

block blendModes:
  # Each value of /BM, set after /BM /Screen. The first known name of an array counts.
  const Area = " 0 0 m 1 1 l f"
  proc check(value, mode: string, notes = "") =
    let
      states = &"<</ExtGState<</Before<</BM/Screen>>/S<</BM {value}>>>>>>"
      file = pageFile(["/Before gs /S gs" & Area], states, ["/Hue", "[8 0 R]"])
    var r = openPdf(file)
    let
      d = r.drawList(r.page(r.readPages, 0))
      told = d.notes.mapIt($it.count & " " & $it.feature).join(", ")
      item = d.list.items[0]
    doAssert item.blend == parseEnum[BlendMode]("bm" & mode) and told == notes,
      &"{value} gave {item.blend}, {told}"

  for mode in BlendMode:
    let name = ($mode)[2 .. ^1]
    check("/" & name, name)
    check(&"[/{name}/Darken]", name)
    check(&"[/Foo/{name}]", name)
  for normal in ["/Compatible", "[/Compatible/Hue]"]:
    check(normal, "Normal")
  for odd in [
    "/Foo", "/multiply", "/bmHue", "[]", "[/Foo/Bar]", "[5/Multiply]",
    "[null/Multiply]", "[/Foo 5/Multiply]", "[[/Multiply]]",
  ]:
    check(odd, "Normal", "1 blend modes")
  check("[/Multiply 5]", "Multiply")
  for number in ["5", "true", "(Multiply)", "<</Multiply 1>>"]:
    check(number, "Screen", "1 damaged operators")
  check("null", "Screen")
  check("99 0 R", "Screen")
  check("8 0 R", "Hue")
  check("9 0 R", "Hue")
  # A dash that is damaged says nothing of the mode, and the other way round.
  check("/Foo/D 1", "Normal", "1 blend modes, 1 damaged operators")

block blendedItems:
  # What is painted has the mode in force, which `Q` restores.
  proc modes(content: string): string =
    const States =
      "/ExtGState<</M<</BM/Multiply>>/N<</BM/Normal/AIS false>>/S<</AIS true>>>>"
    var r = openPdf(
      pageFile(
        [content],
        "<<" & States & "/XObject<</I 8 0 R/F 9 0 R>>/Font<</T 10 0 R>>>>",
        [
          "<</Subtype/Image/Width 1/Height 1/BitsPerComponent 8/ColorSpace/DeviceGray" &
            "/Length 1>>stream\nx\nendstream",
          "<</Subtype/Form/BBox[0 0 9 9]/Length 20>>stream\n0 0 m 1 1 l S /N gs \nendstream",
          "<</Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>",
        ],
      )
    )
    let list = r.drawList(r.page(r.readPages, 0)).list
    var names: seq[string] = @[]
    for item in list.items:
      let shape = if item.alphaIsShape: " Shape" else: ""
      names.add &"{($item.kind)[2 .. ^1]} {($item.blend)[2 .. ^1]}{shape}"
    result = names.join(", ")

  const Both = "0 0 m 1 1 l B "
  const Together = "GroupBegin Normal, Fill Multiply, Stroke Multiply, GroupEnd Normal"
  doAssert modes("/M gs " & Both) == Together
  doAssert modes("q /M gs " & Both & "Q " & Both) ==
    Together & ", Fill Normal, Stroke Normal"
  doAssert modes("/M gs BT /T 9 Tf (a) Tj ET /N gs BT /T 9 Tf (a) Tj ET") ==
    "Glyphs Multiply, Glyphs Normal"
  doAssert modes("/M gs /I Do /N gs /I Do") == "Image Multiply, Image Normal"
  # So it has the flag of /AIS.
  doAssert modes("/S gs /I Do BT /T 9 Tf (a) Tj ET " & Both & "/N gs /I Do") ==
    "Image Normal Shape, Glyphs Normal Shape, Fill Normal Shape, Stroke Normal Shape, " &
    "Image Normal"
  # A form that is no group hands the mode on, and what it sets ends with it.
  doAssert modes("/M gs /F Do 0 0 m 1 1 l S") == "Stroke Multiply, Stroke Multiply"

block damagedOperators:
  const
    Line = " 1 2 m 3 4 l S"
    Drawn = "stroke 0,0,0: 1 2 m 3 4 l"
  for content in [
    "Q", "1 m", "(x) 2 m 1 J S", "what", "w", "/A w", "-1 w", "3 J", "1.5 j", "0 M",
    "[1 (x)] 0 d", "[-1 2] 0 d", "[0 0] 0 d", "[1 2] d", "1 0 d", "/None gs", "gs",
    "/None cs", "/Empty cs", "1 cs", "sc", "1 0 rg", "/Pattern cs 1 scn 0 g",
    "1 0 0 1 5 cm", "]", "9 9 l", "h", "1 1 2 2 v", "true false S", "1-2 g", "1 . g",
    "/Away gs", "EI", "ID",
  ]:
    let d = drawn([content & Line])
    doAssert d.text[^1] == Drawn and d.damage > 0,
      content & " gave " & $d.text & $d.notes
  check("1 m" & Line, [Drawn], 1)
  check("2 Q Q" & Line, [Drawn], 2)
  # An operator without operands must not find those of the one before.
  # The 64 names are surplus, and the bare `gs` is left out.
  check(
    "/Clear ".repeat(64) & "gs 0 0 m gs" & Line, ["stroke 0,0,0 at 0.5: 1 2 m 3 4 l"], 2
  )
  check("/Bad gs" & Line, [Drawn], 1)
  for entry in ["Zero", "Less"]:
    check(&"[] 0 d /{entry} gs /{entry} gs" & Line, [Drawn], 2)
  doAssert drawn(["/Bad gs" & Line]).style == "1 0 0 10 [] 0 1 0 0 1"
  # Words that are values are operands, not two unknown operators.
  check("true null Q" & Line, [Drawn], 1)
  # Of too many operands the last count.
  check("7 8 1 2 m 3 4 l S", [Drawn], 1)
  # A dictionary is used without its unusable entry.
  check("/Odd gs" & Line, ["stroke 0,0,0 at 0.5: 1 2 m 3 4 l"], 1)
  # An array without an end stops at the next operator.
  check("[3 2 0 d" & Line, [Drawn], 1)
  check("[3 (S" & Line, [], 1)

block refusedNumbers:
  const Huge = "1" & '0'.repeat(50)
  const Line = " 1 2 m 3 4 l S"
  for operator in [" 5 m", " 5 l", " 5 5 5 5 5 c", " 5 5 5 v", " 5 5 5 y", " 5 5 5 re"]:
    # Without one of its points the path would be another one.
    check(
      "1 1 m " & Huge & operator & " 2 2 l 5 5 5 5 re B" & Line,
      ["stroke 0,0,0: 1 2 m 3 4 l"],
      1,
    )
  check(Huge & " w" & Line & " 1 w" & Line, ["stroke 0,0,0: 1 2 m 3 4 l"], 1)
  check(Huge & " 0 0 1 0 0 cm" & Line, [], 1)
  check('9'.repeat(400) & " g" & Line, ["stroke 0,0,0: 1 2 m 3 4 l"], 1)

block contentThatEndsTooSoon:
  check("1 2 m 3 4 l", [], 1)
  check("1 2 m 3 4 l S 5 6", ["stroke 0,0,0: 1 2 m 3 4 l"], 1)
  check("1 2 m 3 4 l S (5", ["stroke 0,0,0: 1 2 m 3 4 l"], 1)
  check(
    "q q 1 2 m 3 4 l S BI /W 1 ID \x01 1 2 m 3 4 l S", ["stroke 0,0,0: 1 2 m 3 4 l"], 1
  )
  check("", [])

block joinedStreams:
  # A break ends a token, but neither the operands nor the state nor the path.
  let d = drawn(["2 w 1 2 m 3", "", "4 l", "S (x", "1 2 m 3 4 l S"])
  doAssert d.text == newSeqWith(2, "stroke 0,0,0: 1 2 m 3 4 l"), $d.text
  doAssert d.style(1) == "2 0 0 10 [] 0 1 0 0 1" and d.damage == 1, $d.notes
  # What has no end in its stream does not reach into the next one.
  for cut in ["(x", "<65", "BI ID \x01"]:
    doAssert drawn([cut, "1 2 m 3 4 l S 1 2 m 3 4 l S"]).text[^1] ==
      "stroke 0,0,0: 1 2 m 3 4 l", cut
    doAssert drawn([cut, "n 1 2 m 3 4 l S"]).text.len == 1, cut
  # A page can draw one stream several times.
  let once = "1 0 0 1 1 0 cm 0 0 m 1 1 l S"
  var r = openPdf(pageFile([once, "0 G"]))
  var page = r.page(r.readPages, 0)
  page.contents = @[page.contents[0], page.contents[1], page.contents[0]]
  doAssert r.drawList(page).text ==
    @["stroke 0,0,0: 1 0 m 2 1 l", "stroke 0,0,0: 2 0 m 3 1 l"]

block unreadableStreams:
  const Packed = "<</Filter/LZWDecode>>\nx"
  let d = drawn([Packed, "1 2 m 3 4 l S"])
  doAssert d.text.len == 1
  doAssert d.notes == @[DrawNote(feature: dfContent, count: 1)], $d.notes
  doAssertRaises PdfUnsupportedError:
    discard drawn([Packed])
  # A limit ends the page, even beside a stream that can be read.
  limited("maxDecodedStreamBytes"):
    discard drawn(
      ["<</Filter/ASCIIHexDecode>>\n202020>", "n"], PdfLimits(maxDecodedStreamBytes: 2)
    )

block limits:
  const Line = "0 0 m 1 1 l S "
  limited("maxStateDepth"):
    discard drawn(["q q q q"], PdfLimits(maxStateDepth: 3))
  doAssert drawn(["q q q Q q " & Line], PdfLimits(maxStateDepth: 3)).text.len == 1
  limited("maxContentBytes"):
    discard drawn([Line, Line], PdfLimits(maxContentBytes: 2 * Line.len - 1))
  doAssert drawn([Line, Line], PdfLimits(maxContentBytes: 2 * Line.len)).text.len == 2
  limited("maxPoolLen"):
    discard drawn([Line.repeat(9)], PdfLimits(maxPoolLen: 8))
  # A path that never ends counts, too.
  limited("maxPoolLen"):
    discard drawn(["0 0 m " & "1 1 l ".repeat(19)], PdfLimits(maxPoolLen: 8))
  doAssert drawn(["0 0 m " & "1 1 l ".repeat(7)], PdfLimits(maxPoolLen: 8)).damage == 1
  limited("maxPoolLen"):
    discard drawn(["[1]0 d [2]0 d [3]0 d"], PdfLimits(maxPoolLen: 2))
  limited("maxPoolLen"):
    discard drawn([Line], PdfLimits(maxPoolLen: 0))
  limited("maxResourceValues"):
    discard drawn(
      ["/Pen gs"],
      PdfLimits(maxResourceValues: 1),
      "<</ExtGState 5 0 R>>".replace("5 0 R", "2 0 R"),
    )
  var r = openPdf(pageFile([Line, Line]), PdfLimits(maxContentBytes: 2 * Line.len))
  var page = r.page(r.readPages, 0)
  page.contents.add page.contents[0]
  limited("maxContentBytes"):
    discard r.drawList(page)

block hugePageBox:
  var r = openPdf(pageFile(["0 0 m 1 1 l S"]))
  var page = r.page(r.readPages, 0)
  page.cropBox = PdfBox(left: -1e300, bottom: 0, right: 1e300, top: 1)
  doAssert r.drawList(page).text.len == 1

block longInputInOneReading:
  # Reading any of these again from each start would take hours.
  const Count = 400_000
  for content in [
    "BI ID x ", "(", "[", "<<", "<", "[ (", "BI ID EI\x01", "/", "%", "[1 S ", "1 ",
    "1 2 m ", ") ", "BX ",
  ]:
    discard drawn([content.repeat(Count)])
  discard drawn(["1".repeat(4_000_000) & " w"])
  let dashes = "<</ExtGState<</L<</D[[" & "1 ".repeat(20_000) & "]0]>>>>>>"
  discard drawn(["/L gs ".repeat(Count)], resources = dashes)

func scanned(data: string): string =
  ## The numbers before the first operator, and what is wrong with them.
  var s = ContentScanner()
  s.addStream(cast[seq[byte]](@data))
  let operator = s.nextOperator()
  doAssert operator == op"S", data
  for i in countdown(s.numbers, 1):
    result.add $(s.number(i) + 0.0) & " " # A negative zero is a zero.
  if s.damaged:
    result.add "damaged"

func lexed(data: string): string =
  var pos = 0
  let bytes = cast[seq[byte]](@data)
  try:
    var token = nextToken(bytes, pos)
    while token.kind in {tkInteger, tkReal}:
      let number =
        if token.kind == tkInteger:
          float64(token.intVal)
        else:
          token.realVal
      result.add $(number + 0.0) & " "
      token = nextToken(bytes, pos)
  except PdfSyntaxError:
    result = "damaged"

block numbersLikeTheLexer:
  for word in [
    "0", "-0", "--5", "---5", "+5", "+-5", "-+5", "--+5", ".5", "-.5", "5.", ".", "-",
    "+", "--", "1.2.3", "1-2", "1.-2", "00012", "9007199254740993", "0.1", "-123.456",
    "1234567.891", "0.000001",
  ]:
    doAssert scanned(word & " S") == lexed(word & " S"),
      word & ": " & scanned(word & " S") & " and " & lexed(word & " S")
  var rng = initRand(11)
  for round in 1 .. 20_000:
    # Up to 15 digits both give the nearest float64.
    var word = if rng.rand(2) == 0: "-" else: ""
    for digit in 1 .. 1 + rng.rand(7):
      word.add char(ord('0') + rng.rand(9))
    word.add '.'
    for digit in 1 .. rng.rand(7):
      word.add char(ord('0') + rng.rand(9))
    doAssert scanned(word & " S") == lexed(word & " S"), word
  # A letter ends a number, as in common viewers. More digits than a float64 holds count
  # by their place.
  doAssert scanned("1 2.5S") == "1.0 2.5 "
  doAssert scanned("1" & '0'.repeat(30) & " S") == "1e+30 "
  doAssert scanned("0." & '0'.repeat(400) & "1 S") == "0.0 "

block operandRule:
  # One count for every operator. A /Default* key is not read, so it is no note.
  const
    Fill = " 10 10 80 80 re f"
    Rect = "10 10 m 90 10 l 90 90 l 10 90 l h"
    Stroke = " 10 50.5 m 90 50.5 l S"
    Line = "10 50.5 m 90 50.5 l"
    States = "<</ExtGState<</A<</LW 20>>/B<</LW 40>>>>>>"
    Solid = "1 0 0 10 [] 0 1 0 0 1"
    Red = "fill 255,0,0: " & Rect

  proc fillRow(content, colour: string, faults: int) =
    check(content & Fill, ["fill " & colour & ": " & Rect], faults)

  proc strokeRow(content, colour: string, faults: int) =
    check(content & Stroke, ["stroke " & colour & ": " & Line], faults)

  fillRow("0 0 1 rg g", "0,0,255", 1)
  fillRow("0 0 1 rg 0.2 0.8 g", "204,204,204", 1)
  fillRow("0 0 1 rg 1 0 rg", "0,0,255", 1)
  fillRow("0 0 1 rg 0.2 0.4 0.6 0.8 rg", "102,153,204", 1)
  fillRow("0 0 1 rg 0 1 1 k", "0,0,255", 1)
  fillRow("0 0 1 rg 1 0 1 0 0 k", "255,0,255", 1)
  fillRow("0.5 g sc", "128,128,128", 1)
  fillRow("0.5 g 0.2 0.8 sc", "204,204,204", 1)
  fillRow("0 0 1 rg 1 0 scn", "0,0,255", 1)
  fillRow("0 0 1 rg 0.2 0.4 0.6 0.8 scn", "102,153,204", 1)
  fillRow("0 0 1 rg cs", "0,0,255", 1)
  fillRow("9 /DeviceRGB cs 1 0 0 sc", "255,0,0", 1)
  strokeRow("0 0 1 RG G", "0,0,255", 1)
  strokeRow("0 0 1 RG 0.2 0.8 G", "204,204,204", 1)
  strokeRow("0 0 1 RG 1 0 RG", "0,0,255", 1)
  strokeRow("0 0 1 RG 0.2 0.4 0.6 0.8 RG", "102,153,204", 1)
  strokeRow("0 0 1 RG 0 1 1 K", "0,0,255", 1)
  strokeRow("0 0 1 RG 1 0 1 0 0 K", "255,0,255", 1)
  strokeRow("0.5 G SC", "128,128,128", 1)
  strokeRow("0.5 G 0.2 0.8 SC", "204,204,204", 1)
  strokeRow("0 0 1 RG 1 0 SCN", "0,0,255", 1)
  strokeRow("0 0 1 RG 0.2 0.4 0.6 0.8 SCN", "102,153,204", 1)
  strokeRow("0 0 1 RG CS", "0,0,255", 1)
  strokeRow("9 /DeviceRGB CS 1 0 0 SC", "255,0,0", 1)
  # A pattern name and its tint are the operands, not a surplus.
  check("/Hatch CS 1 0 0 /P0 SCN 0 0 m 1 1 l B", ["fill 0,0,0: 0 0 m 1 1 l"])

  proc styled(content, want: string, faults: int, resources = "") =
    let used = if resources.len == 0: DrawResources else: resources
    let d = drawn([content & Stroke], resources = used)
    doAssert d.text == @["stroke 0,0,0: " & Line], content & " " & $d.text
    doAssert d.style == want, content & " style " & d.style
    doAssert d.damage == faults, content & " " & $d.notes

  styled("[10 10] 0 d [20 20] d", "1 0 0 10 [10 10] 0 1 0 0 1", 1)
  styled("9 [20 20] 0 d", "1 0 0 10 [20 20] 0 1 0 0 1", 1)
  styled("[20 20] 0 20 d", Solid, 1)
  styled("/B gs gs", "40 0 0 10 [] 0 1 0 0 1", 1, States)
  styled("1 /A gs", "20 0 0 10 [] 0 1 0 0 1", 1, States)
  styled("/A 1 gs", Solid, 1, States)
  styled("20 w w", "20 0 0 10 [] 0 1 0 0 1", 1)
  styled("20 40 w", "40 0 0 10 [] 0 1 0 0 1", 1)
  check("10 10 80 re f", [], 1)
  check("0 10 10 80 80 re f", ["fill 0,0,0: " & Rect], 1)

  proc placed(content, formContent, resources, entries: string): PageDrawing =
    let body =
      "<</Subtype/Form" & entries & "/Length " & $formContent.len & ">>stream\n" &
      formContent & "\nendstream"
    var r = openPdf(pageFile([content], resources, [body]))
    result = r.drawList(r.page(r.readPages, 0))

  let drawnForm =
    placed("9 /F0 Do", Fill[1 .. ^1], "<</XObject<</F0 8 0 R>>>>", "/BBox[0 0 100 100]")
  doAssert drawnForm.text == @["fill 0,0,0: " & Rect], $drawnForm.text
  doAssert drawnForm.damage == 1, $drawnForm.notes
  let marked = drawn(["9 /T BMC" & Fill & " EMC"])
  doAssert marked.text == @["fill 0,0,0: " & Rect], $marked.text
  doAssert marked.damage == 1, $marked.notes
  let bare = drawn(["BMC" & Fill & " EMC"])
  doAssert bare.text == @["fill 0,0,0: " & Rect], $bare.text
  doAssert bare.damage == 1, $bare.notes
  # The same count, reached from inside a form.
  let inForm = placed(
    "/F0 Do",
    "0 0 1 rg 0.2 0.8 g" & Fill,
    "<</XObject<</F0 8 0 R>>>>",
    "/BBox[0 0 100 100]",
  )
  doAssert inForm.text == @["fill 204,204,204: " & Rect], $inForm.text
  doAssert inForm.damage == 1, $inForm.notes

  proc quiet(content, resources, colour: string) =
    let d = drawn([content & Fill], resources = resources)
    doAssert d.text == @["fill " & colour & ": " & Rect], resources & " " & $d.text
    doAssert d.notes.len == 0, resources & " " & $d.notes

  proc quietForm(content, entries, pageRes, colour, where: string) =
    let d = placed("/F0 Do", content & Fill, pageRes, entries)
    doAssert d.text == @["fill " & colour & ": " & Rect], where & " " & $d.text
    doAssert d.notes.len == 0, where & " " & $d.notes

  const Cal = "[/CalRGB<</WhitePoint[1 1 1]>>]"
  for value in ["null", "5", "[]", "[/DeviceRGB]", "/DeviceGray", Cal]:
    let key = "<</ColorSpace<</DefaultRGB " & value & ">>>>"
    quiet("1 0 0 rg", key, "255,0,0")
    quietForm(
      "1 0 0 rg",
      "/BBox[0 0 100 100]/Resources" & key,
      "<</XObject<</F0 8 0 R>>>>",
      "255,0,0",
      "own " & value,
    )
    quietForm(
      "1 0 0 rg",
      "/BBox[0 0 100 100]",
      "<</ColorSpace<</DefaultRGB " & value & ">>/XObject<</F0 8 0 R>>>>",
      "255,0,0",
      "caller " & value,
    )
  const
    Grey = "[/CalGray<</WhitePoint[1 1 1]>>]"
    Lab = "[/Lab<</WhitePoint[1 1 1]>>]"
  for value in ["null", Grey]:
    let key = "<</ColorSpace<</DefaultGray " & value & ">>>>"
    quiet("0.5 g", key, "128,128,128")
    quietForm(
      "0.5 g",
      "/BBox[0 0 100 100]/Resources" & key,
      "<</XObject<</F0 8 0 R>>>>",
      "128,128,128",
      "grey own " & value,
    )
    quietForm(
      "0.5 g",
      "/BBox[0 0 100 100]",
      "<</ColorSpace<</DefaultGray " & value & ">>/XObject<</F0 8 0 R>>>>",
      "128,128,128",
      "grey caller " & value,
    )
  for value in ["/DeviceRGB", Lab]:
    let key = "<</ColorSpace<</DefaultCMYK " & value & ">>>>"
    quiet("0 1 0 0 k", key, "255,0,255")
    quietForm(
      "0 1 0 0 k",
      "/BBox[0 0 100 100]/Resources" & key,
      "<</XObject<</F0 8 0 R>>>>",
      "255,0,255",
      "cmyk own " & value,
    )
    quietForm(
      "0 1 0 0 k",
      "/BBox[0 0 100 100]",
      "<</ColorSpace<</DefaultCMYK " & value & ">>/XObject<</F0 8 0 R>>>>",
      "255,0,255",
      "cmyk caller " & value,
    )

block whereThePathEnds:
  # The matrix at the operator that ends the path places every point, including those
  # written before a `cm`. Placed at its own operator, the first rectangle stayed at 10,10.
  const
    Moved = "20 20 m 60 20 l 60 60 l 20 60 l h"
    At = "10 10 20 20 re 2 0 0 2 0 0 cm "
  check(At & "f", ["fill 0,0,0: " & Moved])
  check(At & "F", ["fill 0,0,0: " & Moved])
  check(At & "f*", ["fill* 0,0,0: " & Moved])
  check(At & "S", ["stroke 0,0,0: " & Moved])
  check(At & "s", ["stroke 0,0,0: " & Moved])
  check(At & "B", ["fill 0,0,0: " & Moved, "stroke 0,0,0: " & Moved])
  check(At & "B*", ["fill* 0,0,0: " & Moved, "stroke 0,0,0: " & Moved])
  check(At & "b", ["fill 0,0,0: " & Moved, "stroke 0,0,0: " & Moved])
  check(At & "b*", ["fill* 0,0,0: " & Moved, "stroke 0,0,0: " & Moved])
  check(At & "n", [])
  check("10 10 20 20 re W 2 0 0 2 0 0 cm f", ["fill 0,0,0: " & Moved])
  check("10 10 20 20 re W* 2 0 0 2 0 0 cm S", ["stroke 0,0,0: " & Moved])
  # Points written before the change and points written after it.
  check(
    "10 10 10 10 re 2 0 0 2 0 0 cm 30 30 10 10 re f",
    ["fill 0,0,0: 20 20 m 40 20 l 40 40 l 20 40 l h 60 60 m 80 60 l 80 80 l 60 80 l h"],
  )
  check(
    "10 10 m 30 10 l 1 0 0 1 0 40 cm 30 30 l 10 30 l h f",
    ["fill 0,0,0: 10 50 m 30 50 l 30 70 l 10 70 l h"],
  )
  # A point noted by `m` is not in the path yet, and a close returns to it.
  check(
    "10 10 m 2 0 0 2 0 0 cm 30 10 l 30 30 l 10 30 l h f",
    ["fill 0,0,0: 20 20 m 60 20 l 60 60 l 20 60 l h"],
  )
  check(
    "10 10 m 30 10 l 2 0 0 2 0 0 cm 30 30 l h f",
    ["fill 0,0,0: 20 20 m 60 20 l 60 60 l h"],
  )
  check(
    "10 10 m 20 20 l 30 30 m 2 0 0 2 0 0 cm 40 40 l f",
    ["fill 0,0,0: 20 20 m 40 40 l 60 60 m 80 80 l"],
  )
  check(
    "10 10 m 20 12 30 14 40 16 c 2 0 0 2 0 0 cm 5 6 7 8 v f",
    ["fill 0,0,0: 20 20 m 40 24 60 28 80 32 c 80 32 10 12 14 16 c"],
  )
  # Width 2 under a scale of 2 is 4 on the page, so the ink runs from 18,18 to 62,62.
  let stroke = drawn(["2 w 10 10 20 20 re 2 0 0 2 0 0 cm S"])
  doAssert stroke.text == @["stroke 0,0,0: " & Moved], $stroke.text
  doAssert stroke.style == "2 0 0 10 [] 0 2 0 0 2", stroke.style
  # `q` with `cm`, then `Q` before the path ends, puts the points back.
  check(
    "10 10 20 20 re q 2 0 0 2 0 0 cm Q f",
    ["fill 0,0,0: 10 10 m 30 10 l 30 30 l 10 30 l h"],
  )
  check("10 10 20 20 re q 2 0 0 2 0 0 cm f Q", ["fill 0,0,0: " & Moved])
  check(
    "q 2 0 0 2 0 0 cm 10 10 20 20 re Q f",
    ["fill 0,0,0: 10 10 m 30 10 l 30 30 l 10 30 l h"],
  )
  check(
    "10 10 m q 2 0 0 2 0 0 cm 30 10 l Q 30 30 l 10 30 l h f",
    ["fill 0,0,0: 10 10 m 30 10 l 30 30 l 10 30 l h"],
  )
  # A turn, not only a scale. (10, 20) and (30, 40) go to (-15, 16) and (-35, 36).
  check("10 20 m 30 40 l 0 1 -1 0 5 6 cm f", ["fill 0,0,0: -15 16 m -35 36 l"])
  # No matrix change inside the path: a coordinate a float32 barely holds stays exact.
  let kept = drawn(["1000000.5 2000000.25 m 1000001.5 2000000.25 l S"])
  let again = drawn(["1000000.5 2000000.25 m 1 0 0 1 0 0 cm 1000001.5 2000000.25 l S"])
  doAssert kept.list.points(PathId(0)) == again.list.points(PathId(0))
  doAssert kept.list.points(PathId(0))[0] == Point(x: 1000000.5'f32, y: 2000000.25'f32)

block nothingToUndo:
  # A matrix that has no area, or is too large, counts only when the path ends under it.
  const
    Upright = "fill 0,0,0: 10 10 m 30 10 l 30 30 l 10 30 l h"
    Huge = "1" & '0'.repeat(39)
  check("q 0 0 0 0 5 6 cm 10 10 20 20 re Q f", [Upright])
  check(
    "1 0 0 0 0 0 cm 10 20 30 40 re 0 1 -1 0 0 0 cm f",
    ["fill 0,0,0: -20 0 m -20 0 l -60 0 l -60 0 l h"],
  )
  check("q 0 0 0 0 5 6 cm Q", [])
  for content in [
    "0 0 0 0 5 6 cm 10 10 20 20 re 2 0 0 2 0 0 cm f", "10 10 20 20 re 0 0 0 0 5 6 cm f"
  ]:
    check(content, ["fill 0,0,0: 5 6 m 5 6 l 5 6 l 5 6 l h"])
  check(&"q {Huge} 0 0 {Huge} 0 0 cm 10 10 20 20 re Q f", [Upright])
  check(&"10 10 20 20 re q {Huge} 0 0 1 0 0 cm Q f", [Upright])
  # Points far away and close together keep the distance between them.
  check(
    "10 10 80 80 re q 0.01 0 0 0.01 -50000 -40000 cm Q f",
    ["fill 0,0,0: 10 10 m 90 10 l 90 90 l 10 90 l h"],
  )
  check(
    "q 0.01 0 0 0.01 -50000 -40000 cm 10 10 80 80 re Q f",
    ["fill 0,0,0: 10 10 m 90 10 l 90 90 l 10 90 l h"],
  )

block refusedWhereItEnds:
  # The matrix that ends the path takes it out of reach. It is left out whole and told
  # once, and nothing of it goes over to the next path.
  const Huge = "1" & '0'.repeat(39)
  for operator in ["S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "W n", "W* f"]:
    for path in ["10 10 20 20 re", "0 0 m 1 1 2 2 3 3 c"]:
      let d = drawn([&"q {path} {Huge} 0 0 1 0 0 cm {operator} Q 1 2 m 3 4 l S"])
      doAssert d.text == @["stroke 0,0,0: 1 2 m 3 4 l"], operator & " gave " & $d.text
      doAssert d.list.pathCount == 1, operator & " kept " & $d.list.pathCount
      doAssert d.damage == 1, operator & " told " & $d.notes

block sameNumbers:
  # Without a change inside the path, each point is the matrix applied to the numbers
  # of the content, rounded once.
  const
    X = 5_000_000.3
    Y = 4_999_999.7
  for m in [
    IdentityMatrix,
    [0.01, 0.0, 0.0, 0.01, -49_990.0, -49_980.0],
    [0.6, 0.8, -0.8, 0.6, 1_000_000.1, -7_000_000.2],
    [1.0, 0.3, 0.7, 1.0, 0.0, 0.0],
  ]:
    let
      matrix = m.mapIt($it).join(" ")
      d = drawn(
        [
          &"{matrix} cm {X} {Y} 7.1 9.3 re {X} {Y} m 1.1 2.2 {Y} {X} 3.3 4.4 c " &
            &"5.5 {X} 6.6 {Y} v {X} 7.7 8.8 {Y} y h {Y} {X} l f"
        ]
      )
    var expected: seq[Point] = @[]
    for (x, y) in [
      (X, Y),
      (X + 7.1, Y),
      (X + 7.1, Y + 9.3),
      (X, Y + 9.3), # re
      (X, Y),
      (1.1, 2.2),
      (Y, X),
      (3.3, 4.4), # m, c
      (3.3, 4.4),
      (5.5, X),
      (6.6, Y), # v
      (X, 7.7),
      (8.8, Y),
      (8.8, Y), # y
      (X, Y),
      (Y, X), # l after h
    ]:
      expected.add m.apply(x, y)
    doAssert d.list.points(PathId(0)).toSeq == expected, matrix

block fuzzSeeds:
  for seed in drawSeeds():
    checkDraw(seed)
    for cut in 0 .. seed.len:
      checkDraw(seed[0 ..< cut])
