## Draws a page whose content the fuzzer writes, whole and cut into two streams, and paints
## a small picture of it. The annotations on the page are the fuzzer's as well.
##
## Build and run it with `nim fuzz fdrawpage`.
## Fuzz settings: release, max_len=4096, timeout=5

import std/[fenv, math, options, sequtils, strformat, strutils]
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[interpret, list]
import nimPDFio/picture/picture
import ./[fdocpages, ffontsfnt]

const Separator = "\n\xFF\n" ## Between the contents in the fuzzer's input.

const DrawResources* = """<</ExtGState<<
/Pen<</LW 3/LC 1/LJ 2/ML 4/D[[2 1] 0.5]>>/Clear<</ca 0.25/CA 0.5>>/Odd<</LW/Wide/CA 0.5>>/Much<</ca 7/CA -1>>/Bad<</D[[2/x]0]>>
/Blend<</BM/Multiply>>/Dodge<</BM/ColorDodge/ca .5>>/Soft<</BM/SoftLight>>/Hue<</BM/Hue/CA .7>>/Plain<</BM[/Normal/Multiply]/SMask/None>>/New<</BM/New>>/Zero<</D[[0]0]>>/Less<</D[[-1]0]>>/Mask<</SMask<</S/Alpha>>>>
/Listed<</BM[/New/Screen/Normal]>>/Null<</LW null/D null/BM null>>/Wrong<</BM 1>>/WrongMask<</SMask 1>>
/Shape<</AIS true>>/NoShape<</AIS false>>/OddShape<</AIS 1>>/NullShape<</AIS null>>
/Away 9 0 R
>>/ColorSpace<<
/Ink[/Separation/Spot/DeviceCMYK<</FunctionType 2/Domain[0 1]/N 1/C0[0 0 0 0]/C1[0 1 1 0]>>]/Profile[/ICCBased 1 0 R]/Same/DeviceRGB/Boxed[/DeviceCMYK]
/Hatch[/Pattern/DeviceRGB]/Empty[]
>>/XObject<<
/Picture 6 0 R/Drawing 7 0 R/Neither 1 0 R/F0 8 0 R/F1 9 0 R/F2 10 0 R
>>/Properties<<
/L0 11 0 R/L1 12 0 R/M<</Type/OCMD/OCGs[11 0 R 12 0 R]/P/AllOff>>
>>/Font<<
/T0 14 0 R/T1 15 0 R/T2 16 0 R/T3 17 0 R/T4 18 0 R
/T5<</Subtype/Type1/BaseFont/Courier/Encoding/WinAnsiEncoding>>
>>>>"""
  ## The names that the content of `pageFile` can use.

const FirstMore* = 8 ## The number of the first object that a test adds.

func pageFile*(
    streams: openArray[string],
    resources = DrawResources,
    more: openArray[string] = [],
    catalog = "",
    page = "",
): string =
  ## A file with one page, 100 units on each side, that is drawn by `streams`. One
  ## that starts with `<</Filter` brings its own dictionary, up to the first line end.
  ## The objects of `more` have the numbers from `FirstMore` on. `catalog` and `page` hold
  ## further entries of the two.
  let firstStream = FirstMore + more.len
  var
    names = ""
    bodies: seq[string] = @[]
  for i, stream in streams:
    names.add $(firstStream + i) & " 0 R "
    let parted = stream.startsWith("<</Filter") and '\n' in stream
    let dict =
      if parted:
        stream.split('\n', 1)[0]
      else:
        "<<>>"
    let data =
      if parted:
        stream.split('\n', 1)[1]
      else:
        stream
    bodies.add dict[0 .. ^3] & "/Length " & $data.len & ">>stream\n" & data &
      "\nendstream"
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R" & catalog & ">>",
      "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 100 100]>>",
      "<</Type/Page/Parent 2 0 R/Resources 4 0 R/Contents[" & names & "]" & page & ">>",
      resources,
      "null",
      "<</Subtype/Image/Length 0>>stream\n\nendstream",
      "<</Subtype/Form/BBox[0 0 1 1]/Length 0>>stream\n\nendstream",
    ] & @more & bodies
  )

proc drawn*(
    streams: openArray[string], limits = PdfLimits(), resources = DrawResources
): PageDrawing =
  ## What the only page of `pageFile` draws, without the layers of the file.
  var r = openPdf(pageFile(streams, resources), limits)
  result = r.drawList(r.page(r.readPages, 0))

func text*(list: DrawList, id: PathId): string =
  ## A path in the spelling of its operators.
  var at = 0
  let points = list.points(id).toSeq
  for verb in list.verbs(id):
    let count = [1, 1, 3, 0][ord(verb)]
    for p in points[at ..< at + count]:
      result.add &"{p.x:g} {p.y:g} "
    at += count
    result.add ["m ", "l ", "c ", "h "][ord(verb)]
  result = result.strip

func text*(d: PageDrawing): seq[string] =
  ## Each fill and stroke as kind, colour, blend mode and opacity when they are not the
  ## usual ones, and path. A group begins as `group`, with `isolated` and `knockout` before
  ## it, its mode and its opacity, and ends as `end`. An opacity that is a shape says so.
  for item in d.list.items:
    var line = ""
    case item.kind
    of dkGroupBegin:
      let group = d.list.groups[item.data]
      line = if group.isolated: "isolated " else: ""
      line.add if group.knockout: "knockout group" else: "group"
    of dkGroupEnd:
      line = "end"
    else:
      let c = d.list.paints[item.paint].rgb
      line = if item.kind == dkFill: "fill" else: "stroke"
      if item.evenOdd:
        line.add "*"
      line.add &" {c[0]},{c[1]},{c[2]}"
    if item.blend != bmNormal:
      line.add " in " & ($item.blend)[2 .. ^1]
    if item.alpha != 1:
      line.add &" at {item.alpha:g}"
    if item.alphaIsShape:
      line.add " as shape"
    if item.kind in {dkFill, dkStroke}:
      line.add ": " & d.list.text(PathId(item.data))
    result.add line

template limited*(name: string, body: untyped) =
  ## Checks that `body` ends at the limit with this name.
  block:
    var raised = false
    try:
      body
    except PdfLimitError as error:
      doAssert error.limit == name, error.msg
      raised = true
    doAssert raised, name & " was passed without an error"

func drawSeeds*(): seq[string] =
  ## Content with each operator that is read.
  @[
    "q 2 0 0 2 1 1 cm 1 w 1 J 2 j 4 M [3 1] 0 d 0 0 m 5 5 l 1 2 3 4 5 6 c 1 2 3 4 v\n" &
      "7 8 9 1 y h B Q 1 1 5 5 re f* 0 0 m 3 3 l s 1 2 3 4 re W n Q",
    "0.5 g 1 0 0 RG 0 1 1 0 k /Pen gs /Clear gs /Ink cs 0.5 scn /Profile CS 1 0 0 SCN\n" &
      "/Pattern cs /P0 scn 0 0 9 9 re b* /Odd gs /Blend gs /Plain gs /Mask gs",
    "BT /F1 9 Tf 1 0 0 1 5 5 Tm (a\\)b(c)) Tj [(d) -20 <6566>] TJ ET /Drawing Do /S sh\n" &
      "/OC /L0 BDC /Span <</A [1 2 <</B (x)>>]>> BDC EMC EMC BX what EX /Picture Do",
    [
      "q 2 0 0 2 0 0 cm /F0 Do Q /F1 Do /F2 Do", "0 0 m 9 9 l S /F1 Do Q",
      "/F2 Do q /F0 Do", "1 0 0 rg 0 0 9 9 re f /Pen gs 1 1 m",
    ].join(Separator),
    "/OC /L0 BDC q /OC /M BDC 0 0 m 9 9 l S Q /F1 Do EMC /F0 Do EMC EMC /T BMC\n" &
      "0 0 5 5 re f\n\xFF\n/OC /L1 BDC EMC EMC 0 0 m 1 1 l S\n\xFF\n/OC /L1 BDC 0 0 5 5 re B",
    "BT /T0 9 Tf 5 50 Td 1 Tc 2 Tw 90 Tz 3 Ts 12 TL (AB C) Tj 2 Tr [(D) -20 <414G>] TJ\n" &
      "T* 1 2 (A) \" (B) ' q /T1 5 Tf 1 0 0 1 9 9 Tm <0001000200> Tj Q 1 1 TD (A) Tj ET",
    "/Span <</ActualText (fi)/B <</C [(x)]>>>> BDC BT /T0 9 Tf 5 50 Td (AB) Tj /F0 Do EMC\n" &
      "/Span <</#41ctualText <FEFFD800>>> BDC (A) Tj /Span /L0 BDC (B) Tj ET EMC\n\xFF\n" &
      "/Span <</ActualText 5/ActualText()>> BDC BT /T1 5 Tf <0001> Tj ET",
    "BT /T2 9 Tf 50 90 Td <00010002> Tj /T3 9 Tf 7 Tr (A) Tj /T4 9 Tf (A) Tj ET\n" &
      "/T5 1 Tf (x) Tj /F0 Do\n\xFF\n(A) Tj BT /T0 3 Tf (B) Tj",
    # The second form is a group, and its content draws the third.
    "/Clear gs 5 5 60 60 re W n /F1 Do 0 1 0 rg 0 0 m 90 20 l 20 90 l f\n\xFF\n\n\xFF\n" &
      "1 0 0 rg 0 0 40 9 re f /Clear gs 0 0 9 40 re f /F2 Do\n\xFF\n1 w 0 0 m 30 30 l S",
    # Groups in one another that blend, over areas and lines that do.
    "0 1 0 rg 0 0 70 70 re f /Soft gs 9 9 80 60 re B /Clear gs /Blend gs /F1 Do\n\xFF\n" &
      "/Hue gs 1 0 0 rg 0 0 40 9 re b /Clear gs /F2 Do /Dodge gs 0 0 9 40 re f\n\xFF\n" &
      "/Listed gs 4 w 0 0 m 30 30 l S /Dodge gs 0 0 30 20 re f",
    # A plain group and a letter in one that knocks out, with opacities that are shapes or not.
    "0 1 0 rg 0 0 70 70 re f /Clear gs /F0 Do /Shape gs /F0 Do\n\xFF\n" &
      "/Clear gs 0 0 40 40 re B /F1 Do /Shape gs /F1 Do 9 9 30 9 re b /Blend gs\n" &
      "BT /T0 40 Tf 5 5 Td (AB) Tj ET /NoShape gs /Much gs 5 0 9 40 re f\n\xFF\n" &
      "/Clear gs 1 0 0 rg 0 0 9 9 re f 4 0 9 9 re f",
    # A letter that the clip around its group cuts, not one in the group.
    "/Clear gs 9 9 60 60 re W n /F0 Do\n\xFF\nBT /T0 60 Tf 1 1 Td (AB) Tj ET",
    "BI /W 2 /H 2 /BPC 8 /CS /G ID \x01EI\xFF\x02 EI 1 1 m % left\n9 9 l S 5 [1 2 (",
    # Looks of forms, after content that leaves a clip, a mark and a path open.
    "/OC /L0 BDC q 3 0 0 3 9 9 cm 0 0 1 1 re W n 0 0 m 5 5 l\n\xFF\n" &
      "0 0 50 50 re f q\n\xFF\n/Clear gs 9 9 m 20 20 l S\n\xFF\n/F0 Do\n\xFF\n" &
      "[<</Subtype/Stamp/Rect[20 30 40 70]/AP<</N 8 0 R>>/OC 12 0 R/BM/Multiply>>\n" &
      "<</Subtype/Widget/F 4/Rect[90 9 9 90]/AS/On/AP<</N<</On 9 0 R/Off 10 0 R>>>>>>\n" &
      "<</Subtype/Text/F 16/Rect[5 5 9 9]/AP<</N 10 0 R>>>>7 null 5 0 R]",
  ]

func reaches(list: DrawList, run: GlyphRun): Box =
  ## Bounds of the outlines of a run in horizontal writing, each point placed alone.
  result = EmptyBox
  for glyph in list.glyphs[run.first ..< run.first + run.count]:
    let outline = list.glyphInfo[glyph.info].outline
    if outline >= 0:
      for p in list.points(PathId(outline)):
        let placed = Point(
          x: run.m[0] * p.x + run.m[2] * p.y + glyph.x,
          y: run.m[1] * p.x + run.m[3] * p.y + glyph.y,
        )
        if placed.isFinite:
          result.extend(placed)

type OpenGroup = tuple[stop: int, bounds: Box]
  ## Where a group ends, and what its clip and those of the groups around it leave.

proc checkRun(list: DrawList, item: DrawItem, bounds: Box) =
  ## Checks the text of an operator, whose places and shapes must be numbers. The groups
  ## around it cut its box to `bounds`.
  let run = list.runs[item.data]
  doAssert run.count > 0 and list.fonts[run.font].name.len >= 0
  doAssert run.stroke in -1 ..< list.paints.len and run.strokeAlpha in 0'f32 .. 1'f32
  if run.actual != -1:
    let actual = list.actuals[run.actual]
    doAssert substr(list.actualText(run.actual)).len == actual.len
  doAssert run.stroke == -1 or list.styles[item.style].width >= 0
  for term in run.m:
    doAssert abs(term) <= maximumPositiveValue(float32)
  for glyph in list.glyphs[run.first ..< run.first + run.count]:
    doAssert Point(x: glyph.x, y: glyph.y).isFinite
    let info = list.glyphInfo[glyph.info]
    doAssert info.outline in -1 ..< list.pathCount
    doAssert info.outline >= 0 or not (info.incomplete or info.substituted)
  if run.mode in [3'u8, 7]:
    doAssert item.box == EmptyBox
  elif not list.fonts[run.font].vertical:
    let
      clip = list.clips[item.clip.int].box.intersection(bounds)
      placed = list.reaches(run).intersection(clip)
      # The box is worked out in 64 bits, a point here in 32.
      slack =
        1e-5 *
        max([1'f32, abs(placed.x0), abs(placed.x1), abs(placed.y0), abs(placed.y1)])
    if not placed.isEmpty and slack < 1:
      doAssert not item.box.isEmpty and
        placed.intersection(item.box.grown(slack)) == placed, $placed & $item.box

func bounds(list: DrawList, open: openArray[OpenGroup]): Box =
  ## What the groups that are open leave of the page.
  if open.len > 0:
    open[^1].bounds
  else:
    list.clips[WholePage.int].box

proc checkGroup(list: DrawList, begin: int, open: var seq[OpenGroup]) =
  ## Checks the item at `begin`, which starts a group. `open` holds those around it.
  let
    item = list.items[begin]
    stop = begin + list.groups[item.data].inside.int + 1
  doAssert item.data in 0 ..< list.groups.len
  doAssert stop < list.items.len and (open.len == 0 or stop < open[^1].stop)
  doAssert list.items[stop].kind == dkGroupEnd and list.items[stop].data == item.data
  for i in begin + 1 ..< stop:
    let part = list.items[i].box # Empty boxes can differ from one another.
    doAssert part.isEmpty or item.box.union(part) == item.box,
      "a part lies beside its group"
  open.add (stop, list.clips[item.clip.int].box.intersection(list.bounds(open)))

proc checkDrawing(d: PageDrawing) =
  ## Every index must lead somewhere, and every number must be usable.
  doAssert d.list.looksBegin == int.high or d.list.looksBegin in 0 .. d.list.items.len
  var open: seq[OpenGroup] = @[] # The groups around an item.
  for i, item in d.list.items:
    case item.kind
    of dkGroupBegin:
      d.list.checkGroup(i, open)
    of dkGroupEnd:
      doAssert open.pop().stop == i, "groups end in turn"
    of dkGlyphs:
      d.list.checkRun(item, d.list.bounds(open))
    of dkImage:
      doAssert item.data in 0 ..< d.list.images.len
      let place = d.list.images[item.data]
      doAssert place.image in 0 ..< d.list.sources.len
      doAssert place.m.inverse.isSome
      let source = d.list.sources[place.image]
      doAssert source.width >= 0 and source.height >= 0
      doAssert source.isStencil or item.paint == -1
    of dkFill, dkStroke:
      let path = PathId(item.data)
      doAssert item.data in 0 ..< d.list.pathCount
      doAssert d.list.verbs(path).len > 0 and d.list.verbs(path)[0] == pvMove
      for p in d.list.points(path):
        doAssert p.isFinite
    else:
      doAssert false, "unexpected draw item " & $item.kind
    doAssert item.clip.int in 0 ..< d.list.clips.len
    doAssert item.vis.int in 0 ..< d.list.rules.len
    doAssert item.alpha in 0'f32 .. 1'f32
    if item.kind in {dkFill, dkStroke} or
        (item.kind in {dkGlyphs, dkImage} and item.paint != -1):
      doAssert d.list.paints[item.paint].kind == pkColour
    if item.kind == dkStroke:
      let style = d.list.styles[item.style]
      doAssert style.width >= 0 and style.cap <= 2 and style.join <= 2
  doAssert open.len == 0
  for i, style in d.list.styles:
    for other in d.list.styles.toOpenArray(max(0, i - 5), i - 1):
      doAssert style != other or style.dashCount > 0, "a style is stored twice"
  for i, clip in d.list.clips:
    if i > 0:
      doAssert clip.parent.int in 0 ..< i and clip.kind in {ckRect, ckPath}
      doAssert clip.kind == ckRect or clip.data in 0 ..< d.list.pathCount
  for i, rule in d.list.rules:
    for j in rule.first ..< rule.first + rule.count:
      doAssert d.list.ruleArgs[j].int < i
  doAssert d.list.shown([true, false]).len == d.list.rules.len
  for length in d.list.dashes:
    doAssert length >= 0 and length.classify != fcInf
  for note in d.notes:
    doAssert note.count > 0

proc checkPicture(list: DrawList) =
  ## A picture has all its pixels, premultiplied, and a tile is its part of the whole.
  const
    Side = 24
    Whole = PictureView(toPixels: [0.24, 0, 0, -0.24, 0, 24], width: Side, height: Side)
  let
    shown = list.shown([true, true])
    rgba = list.picture(shown, Whole, Side * Side).rgba
  doAssert rgba.len == 4 * Side * Side
  for i, value in rgba:
    doAssert value <= rgba[i or 3], "a colour exceeds its opacity"
  var tile = Whole
  tile.toPixels[5] -= Side div 2
  tile.height = Side div 2
  doAssert list.picture(shown, tile, Side * Side).rgba ==
    rgba[2 * Side * Side ..< 4 * Side * Side]

func bodies(contents: openArray[string]): seq[string] =
  ## Forms of different kinds with these contents, and layers. `DrawResources` names them.
  const Entries = [
    "/BBox[0 0 50 50]/Group<</S/Transparency/K true>>",
    "/OC 11 0 R/BBox[9 9 0 0]/Matrix[0 1 -1 0 9 0]/Group<</S/Transparency>>",
    "/BBox[0 0 50 50]/Matrix[1 1 0 1 0 0]/Resources<</XObject<</F0 9 0 R/F2 8 0 R>>>>" &
      "/OC<</Type/OCMD/VE[/Not 12 0 R]>>",
  ]
  result = @[]
  for i, entries in Entries:
    let content =
      if i < contents.len:
        contents[i]
      else:
        ""
    result.add "<</Subtype/Form" & entries & "/Length " & $content.len & ">>stream\n" &
      content & "\nendstream"

let
  Shapes = glyphFontTables(
    [
      simpleGlyph(@[(0, 0, true), (400, 0, true), (0, 700, true)]),
      simpleGlyph(@[(0, 0, true), (500, 0, true), (0, 500, true)]),
      simpleGlyph(@[(-90, -50, true), (250, 0, true), (0, 250, false)]),
      "",
      "\0\1\0\0",
    ]
  )
  Program = fontFile(
    @[(tag: "cmap", bytes: charTable({0x20: 3, 0x41: 1, 0x42: 2, 0x43: 4}))] & Shapes
  )
  Bare = fontFile(Shapes)
    ## Without characters, as a composite font takes long to turn a table of them around.

func fileStream(data: string): string =
  "<</Length " & $data.len & ">>stream\n" & data & "\nendstream"

proc fontObjects(): seq[string] =
  ## The two layers and the fonts that `DrawResources` names, from object 11 on.
  func composite(encoding, program: string): string =
    "<</Subtype/Type0/BaseFont/C/Encoding/" & encoding & "/DescendantFonts[<<" &
      "/Subtype/CIDFontType2/DW 500/FontDescriptor<<" & program & ">>>>]>>"

  @[
    "<</Type/OCG/Name(a)>>",
    "<</Type/OCG/Name(b)>>",
    fileStream(Program),
    "<</Subtype/TrueType/BaseFont/A/Encoding/WinAnsiEncoding/FirstChar 32/Widths[" &
      "600 ".repeat(96) & "]/FontDescriptor<</Flags 32/FontFile2 13 0 R>>>>",
    composite("Identity-H", "/FontFile2 19 0 R"),
    composite("Identity-V", "/FontFile2 19 0 R"),
    "<</Subtype/Type3/FontMatrix[.1 0 0 .1 0 0]/Encoding<</Differences[65/A]>>" &
      "/CharProcs<<>>/FirstChar 65/Widths[9]>>",
    composite("90ms-RKSJ-H", ""),
    fileStream(Bare),
  ]

let Face = standIns(initStandIn(Program))
  ## Stands in for the fonts above that have no program.

proc drawnWithLayers(
    streams, more: openArray[string], limits: PdfLimits, fonts: StandIns
): PageDrawing =
  ## The last object of `more` is the list of annotations.
  let annots = "/Annots " & $(FirstMore + more.high) & " 0 R"
  var r = openPdf(pageFile(streams, more = more, page = annots), limits)
  let
    pages = r.readPages
    known = r.layers(pages, [0])
  result = r.drawList(r.page(pages, 0), known, fonts)

proc checkDraw*(input: string) {.raises: [].} =
  ## A page drawn from any bytes is a usable list, or a limit is passed. The page's
  ## content stands before those of its forms, and the list of its annotations comes last.
  # Comparing objects has a recursive forward declaration without an effect.
  {.cast(raises: []).}:
    try:
      let
        parts = input.split(Separator, 4)
        content = parts[0]
        annots =
          if parts.len > 4:
            parts[4]
          else:
            "[]"
        more = bodies(parts.toOpenArray(1, min(3, parts.high))) & fontObjects() & annots
        middle = content.len div 2
        # Few forms, as three that draw each other soon ask for a million.
        limits = PdfLimits(maxStateDepth: 50, maxForms: 40)
      for fonts in [StandIns(), Face]:
        let drawing = drawnWithLayers([content], more, limits, fonts)
        checkDrawing(drawing)
        checkPicture(drawing.list)
        checkDrawing(
          drawnWithLayers(
            [content[0 ..< middle], content[middle .. ^1]],
            more,
            PdfLimits(maxForms: 40),
            fonts,
          )
        )
    except PdfLimitError:
      discard

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in drawSeeds():
      writeFile(corpus / ("draw-" & $i), seed)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      let size = int(len)
      var input = newString(size)
      if size > 0:
        copyMem(addr input[0], data, size)
      checkDraw(input)
      result = 0
