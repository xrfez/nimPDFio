## Draws a page whose content the fuzzer writes, whole and cut into two streams.
##
## Build with Clang, -d:release, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.
## Run with -max_len=4096 -timeout=5.

import std/[math, strutils]
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[interpret, list]
import ./fdocpages

const DrawResources* = """<</ExtGState<<
/Pen<</LW 3/LC 1/LJ 2/ML 4/D[[2 1] 0.5]>>/Clear<</ca 0.25/CA 0.5>>/Odd<</LW/Wide/CA 0.5>>/Much<</ca 7/CA -1>>/Bad<</D[[2/x]0]>>
/Blend<</BM/Multiply>>/Plain<</BM[/Normal/Multiply]/SMask/None>>/New<</BM/New>>/Zero<</D[[0]0]>>/Less<</D[[-1]0]>>/Mask<</SMask<</S/Alpha>>>>
/Listed<</BM[/New/Screen/Normal]>>/Null<</LW null/D null/BM null>>/Wrong<</BM 1>>/WrongMask<</SMask 1>>
/Away 9 0 R
>>/ColorSpace<<
/Ink[/Separation/Spot/DeviceCMYK<<>>]/Profile[/ICCBased 1 0 R]/Same/DeviceRGB/Boxed[/DeviceCMYK]
/Hatch[/Pattern/DeviceRGB]/Empty[]
>>/XObject<<
/Picture 6 0 R/Drawing 7 0 R/Neither 1 0 R
>>>>"""
  ## The names that the content of `pageFile` can use.

func pageFile*(streams: openArray[string], resources = DrawResources): string =
  ## A file with one page, 100 units on each side, that is drawn by `streams`. One
  ## that starts with `<</Filter` brings its own dictionary, up to the first line end.
  const FirstStream = 8
  var
    names = ""
    bodies: seq[string] = @[]
  for i, stream in streams:
    names.add $(FirstStream + i) & " 0 R "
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
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 100 100]>>",
      "<</Type/Page/Parent 2 0 R/Resources 4 0 R/Contents[" & names & "]>>",
      resources,
      "null",
      "<</Subtype/Image/Length 0>>stream\n\nendstream",
      "<</Subtype/Form/BBox[0 0 1 1]/Length 0>>stream\n\nendstream",
    ] & bodies
  )

proc drawn*(
    streams: openArray[string], limits = PdfLimits(), resources = DrawResources
): PageDrawing =
  ## What the only page of `pageFile` draws.
  var r = openPdf(pageFile(streams, resources), limits)
  result = r.drawList(r.page(r.readPages, 0))

func drawSeeds*(): seq[string] =
  ## Content with each operator that is read.
  @[
    "q 2 0 0 2 1 1 cm 1 w 1 J 2 j 4 M [3 1] 0 d 0 0 m 5 5 l 1 2 3 4 5 6 c 1 2 3 4 v\n" &
      "7 8 9 1 y h B Q 1 1 5 5 re f* 0 0 m 3 3 l s 1 2 3 4 re W n Q",
    "0.5 g 1 0 0 RG 0 1 1 0 k /Pen gs /Clear gs /Ink cs 0.5 scn /Profile CS 1 0 0 SCN\n" &
      "/Pattern cs /P0 scn 0 0 9 9 re b* /Odd gs /Blend gs /Plain gs /Mask gs",
    "BT /F1 9 Tf 1 0 0 1 5 5 Tm (a\\)b(c)) Tj [(d) -20 <6566>] TJ ET /Drawing Do /S sh\n" &
      "/OC /L0 BDC /Span <</A [1 2 <</B (x)>>]>> BDC EMC EMC BX what EX /Picture Do",
    "BI /W 2 /H 2 /BPC 8 /CS /G ID \x01EI\xFF\x02 EI 1 1 m % left\n9 9 l S 5 [1 2 (",
  ]

proc checkDrawing(d: PageDrawing) =
  ## Every index must lead somewhere, and every number must be usable.
  for item in d.list.items:
    doAssert item.kind in {dkFill, dkStroke}
    let path = PathId(item.data)
    doAssert item.data in 0 ..< d.list.pathCount
    doAssert d.list.verbs(path).len > 0 and d.list.verbs(path)[0] == pvMove
    for p in d.list.points(path):
      doAssert p.isFinite
    doAssert item.alpha in 0'f32 .. 1'f32
    doAssert d.list.paints[item.paint].kind == pkColour
    if item.kind == dkStroke:
      let style = d.list.styles[item.style]
      doAssert style.width >= 0 and style.cap <= 2 and style.join <= 2
  for i, style in d.list.styles:
    for other in d.list.styles.toOpenArray(max(0, i - 5), i - 1):
      doAssert style != other or style.dashCount > 0, "a style is stored twice"
  for length in d.list.dashes:
    doAssert length >= 0 and length.classify != fcInf
  for note in d.notes:
    doAssert note.count > 0

proc checkDraw*(content: string) {.raises: [].} =
  ## A page drawn from any bytes is a usable list, or a limit is passed.
  # Comparing objects has a recursive forward declaration without an effect.
  {.cast(raises: []).}:
    try:
      checkDrawing(drawn([content], PdfLimits(maxStateDepth: 50)))
      let middle = content.len div 2
      checkDrawing(drawn([content[0 ..< middle], content[middle .. ^1]]))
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
