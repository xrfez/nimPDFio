## Checks the colour that paths and letters get from the operators of a page.
##
## Before the operators used the spaces of the file every block failed: CMYK was a plain sum,
## any space but the device's was read by the count of its numbers and started black, one of
## no use lost the colour, no limit of a space counted, and `stop` was not asked.
##
## Guards of draw/colours.nim, each removed alone, and the block that then failed: that `cs`
## takes a name, that there are enough numbers, the word on a surplus: `operands`; that a
## pattern takes a name: `patterns`; the word on a tint without a value, also on the first
## one, and that such a tint is not kept: `tintWithoutValue`; the word on a space that was
## adjusted: `numbers`, and on the ink None: `inkNone`; the colour kept for a space of no
## use, and that only "Pattern" is a pattern: `unusableSpaces`; that a limit goes through:
## `limitsOfSpaces`; the kept tint forgotten with its space, for a device space and for a
## mix of inks: `sameTintAgain`; the paint looked up anew for another colour: `everyPlace`.
## Without the check in `colourInSpace` of draw/interpret.nim `stopped` failed.
##
## Of the tints that a page may work out: that a tint in force is not counted again, that a
## palette counts, that a page past its limit is no fault of the palette, the budget handed
## on by `cs` and by `sc`: `tintsOfAPage`; the budget of the colour behind a mask and of its
## `/TR`: `tintsOfSoftMasks`; that `cs` and a mask pass `PdfStoppedError` on:
## `stoppedInAPalette`, `tintsOfSoftMasks`.

import std/[assertions, options, sequtils, strformat, strutils]
import nimPDFio/[geometry, limits, objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[interpret, list]
import nimPDFio/picture/picture
import ./fuzz/[fdocpages, fdrawpage]

const
  D65 = "/WhitePoint[0.9505 1 1.089]"
  Legend = "<</FunctionType 2/Domain[0 1]/C0[0 0 1]/C1[1 0 0]/N 1>>"
    ## A tint of 0.75 gives 0.75, 0 and 0.25.
  Spot = "[/Separation/Spot/DeviceRGB" & Legend & "]"
  Line = " 0 0 m 1 1 l "
  FirstObject = [
    # 8: it has no value for a tint above 0.5, and is red ink below it.
    "{0.5 gt {pop} if 0 1 1 0}",
    # 9: the mean of two tints is the grey.
    "{add 2 div}",
  ]
  Spaces =
    "/Spot" & Spot & "/Same" & Spot & "/Alias/Spot" &
    "/Failing[/Separation/Spot/DeviceCMYK 8 0 R]/Two[/DeviceN[/A/B]/DeviceGray 9 0 R]" &
    "/Grey[/CalGray<<" & D65 & ">>]/Cal[/CalRGB<<" & D65 & ">>]/Lab[/Lab<<" & D65 &
    ">>]/LabFrom20[/Lab<<" & D65 & "/Range[20 90 20 90]>>]" &
    "/Table[/Indexed/DeviceRGB 2<336699 00FF00 0000FF>]" &
    "/Short[/Indexed/DeviceRGB 1<336699>]/Profile1[/ICCBased 10 0 R]" &
    "/Profile3[/ICCBased 11 0 R]/Profile4[/ICCBased 12 0 R]" &
    "/None[/Separation/None/DeviceRGB" & Legend & "]/Hatch[/Pattern/DeviceRGB]" &
    "/Loop/Loop/Odd[/Separation/Spot/DeviceRGB]/Foreign[/CalCMYK]/Number 5" &
    "/Packed[/Indexed/DeviceRGB 0 13 0 R]"

func stream(entries, data: string): string =
  "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

func objects(form = "", entries = ""): seq[string] =
  ## Those that `Spaces` needs, from 8 on, and 14, a form.
  @[
    stream("/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1 0 1]", FirstObject[0]),
    stream("/FunctionType 4/Domain[0 1 0 1]/Range[0 1]", FirstObject[1]),
    stream("/N 1", ""),
    stream("/N 3", ""),
    stream("/N 4", ""),
    stream("/Filter/FooDecode", "x"),
    stream("/Subtype/Form/BBox[0 0 100 100]" & entries, form),
  ]

func resources(spaces = Spaces): string =
  "<</ColorSpace<<" & spaces &
    ">>/XObject<</F 14 0 R>>/ExtGState<</M<</SMask<</S/Luminosity/G 14 0 R>>>>>>" &
    "/Font<</T<</Subtype/Type1/BaseFont/Courier/Encoding/WinAnsiEncoding>>>>>>"

proc read(
    content: string, form = "", entries = "", limits = PdfLimits(), page = ""
): PageDrawing =
  var r = openPdf(
    pageFile([content], resources(), objects(form, entries), page = page), limits
  )
  result = r.drawList(r.page(r.readPages, 0))

func colour(d: PageDrawing, paint: int32): string =
  if paint < 0:
    "none"
  else:
    d.list.paints[paint].rgb.join(",")

func colours(d: PageDrawing): string =
  ## Those of all areas, lines and letters. Letters have two.
  var found: seq[string] = @[]
  for item in d.list.items:
    if item.kind in {dkFill, dkStroke}:
      found.add d.colour(item.paint)
    elif item.kind == dkGlyphs:
      found.add d.colour(item.paint) & "/" & d.colour(d.list.runs[item.data].stroke)
  found.join(" ")

func told(d: PageDrawing): string =
  d.notes.mapIt($it.count & " " & $it.feature).join(", ")

func forLines(content: string): string =
  ## The same with the operators for strokes, which are spelled in capitals.
  content
    .split(' ')
    .mapIt(if it in ["g", "rg", "k", "cs", "sc", "scn"]: it.toUpperAscii else: it)
    .join(" ")

proc check(content, colour: string, notes = "") =
  ## What `content` sets for areas and, in capitals, for lines. Neither changes the other.
  for (setting, both) in [
    (content, colour & " 0,0,0"), (content.forLines, "0,0,0 " & colour)
  ]:
    let d = read(setting & Line & "B")
    doAssert d.colours == both, setting & " gave " & d.colours
    doAssert d.told == notes, setting & " told " & d.told

const
  Space = "1 colour spaces"
  Damage = "1 damaged operators"

block numbers:
  # What Poppler 22.12 shows, but for the calibrated grey, which it tints.
  for (content, colour, notes) in [
    ("0 1 1 0 k", "237,28,36", ""),
    ("0.2 0.6 0 0.1 k", "183,92,168", ""),
    ("/DeviceCMYK cs 0.2 0.6 0 0.1 sc", "183,92,168", ""),
    ("0.5 g", "128,128,128", ""),
    ("0.2 0.4 0.8 rg", "51,102,204", ""),
    ("/DeviceGray cs 0.5 sc", "128,128,128", ""),
    ("/DeviceRGB cs 0.2 0.4 0.8 scn", "51,102,204", ""),
    ("/Spot cs 0.75 scn", "191,0,64", ""),
    ("/Spot cs 0.75 sc", "191,0,64", ""),
    ("/Two cs 0.2 0.6 scn", "102,102,102", ""),
    ("/Grey cs 0.5 sc", "188,188,188", ""),
    ("/Cal cs 0.8 0.4 0.2 sc", "255,0,116", ""),
    ("/Lab cs 50 40 30 sc", "191,88,70", ""),
    ("/Table cs 1 sc", "0,255,0", ""),
    ("/Table cs 0.6 sc", "0,255,0", ""),
    ("/Table cs 99 sc", "0,0,255", ""),
    ("/Profile1 cs 0.5 sc", "128,128,128", Space),
    ("/Profile3 cs 0.8 0.4 0.2 sc", "204,102,51", Space),
    ("/Profile4 cs 0.2 0.6 0 0.1 sc", "183,92,168", Space),
    ("/Short cs 1 sc", "0,0,0", Space),
    ("/Alias cs 0.75 scn", "191,0,64", Space),
    ("/RGB cs 0.2 0.4 0.8 sc", "51,102,204", Space),
  ]:
    check(content, colour, notes)

block outOfRange:
  check("2 g", "255,255,255")
  check("2 -1 0.5 rg", "255,0,128")
  check("-1 2 0 0 k", "236,0,140")
  check("/Spot cs 2 scn", "255,0,0")
  check("/Spot cs -1 scn", "0,0,255")

block firstColour:
  # `cs` alone, after a colour that would show if it stayed.
  for (space, colour, notes) in [
    ("DeviceGray", "0,0,0", ""),
    ("DeviceRGB", "0,0,0", ""),
    ("DeviceCMYK", "35,31,32", ""),
    ("Grey", "0,0,0", ""),
    ("Cal", "0,0,0", ""),
    ("Lab", "0,0,0", ""),
    ("LabFrom20", "42,0,0", ""),
    ("Table", "51,102,153", ""),
    ("Spot", "255,0,0", ""),
    ("Two", "255,255,255", ""),
    ("Profile1", "0,0,0", Space),
    ("Profile3", "0,0,0", Space),
    ("Profile4", "35,31,32", Space),
  ]:
    check(&"1 0.5 0 rg /{space} cs", colour, notes)
    # Chosen again, the space starts anew.
    check(
      &"/{space} cs 0.3 0.3 0.3 0.3 rg /{space} cs",
      colour,
      (if notes.len > 0: "2 colour spaces, " else: "") & Damage,
    )

block operands:
  const Orange = "1 0.5 0 rg "
  for (content, colour, notes) in [
    # Too few, or of another kind: the colour stays.
    (Orange & "0.2 0.4 sc", "255,128,0", Damage),
    (Orange & "sc", "255,128,0", Damage),
    (Orange & "(a) 0.4 0.8 sc", "255,128,0", Damage),
    (Orange & "0.4 0.8 (a) sc", "255,128,0", Damage),
    (Orange & "[0.2 0.4 0.8] sc", "255,128,0", Damage),
    (Orange & "0.2 0.4 0.8 k", "255,128,0", Damage),
    (Orange & "g", "255,128,0", Damage),
    ("/Spot cs 0.75 scn scn", "191,0,64", Damage),
    ("/Two cs 0.2 0.6 scn 0.9 scn", "102,102,102", Damage),
    # A name counts for a pattern alone.
    (Orange & "/P0 scn", "255,128,0", Damage),
    (Orange & "0.2 0.4 0.8 /P0 scn", "255,128,0", Damage),
    ("/Spot cs 0.75 scn /P0 scn", "191,0,64", Damage),
    # Of too many the last ones count.
    (Orange & "0.9 0.2 0.4 0.8 sc", "51,102,204", Damage),
    ("/Spot cs 0.9 0.75 scn", "191,0,64", Damage),
    ("/Spot cs (a) 0.75 scn", "191,0,64", Damage),
    # What `cs` takes is a name.
    (Orange & "cs", "255,128,0", Damage),
    (Orange & "1 cs", "255,128,0", Damage),
    (Orange & "(DeviceGray) cs", "255,128,0", Damage),
    (Orange & "[/DeviceGray] cs", "255,128,0", Damage),
    (Orange & "<</A 1>> cs", "255,128,0", Damage),
    (Orange & "/DeviceGray 1 cs", "255,128,0", Damage),
    (Orange & "/DeviceGray /DeviceRGB cs", "0,0,0", Damage),
  ]:
    check(content, colour, notes)

block unusableSpaces:
  # Space and colour stay: the numbers that follow are those of the space before.
  for name in ["Missing", "Loop", "Odd", "Foreign", "Number", "CalRGB", "Packed"]:
    check(&"1 0.5 0 rg /{name} cs", "255,128,0", Space)
    check(&"1 0.5 0 rg /{name} cs 0.2 0.4 0.8 sc", "51,102,204", Space)
    check(&"/Spot cs 0.75 scn /{name} cs", "191,0,64", Space)
    check(&"/Spot cs /{name} cs 0.75 scn", "191,0,64", Space)
    # Each time it is asked for.
    check(&"/{name} cs /{name} cs", "0,0,0", "2 colour spaces")

block tintWithoutValue:
  # The function gives nothing for a tint above a half, so also for the first one.
  check("/Failing cs", "255,255,255", Space)
  check("/Failing cs 0.4 scn", "237,28,36", Space)
  check("/Failing cs 0.4 scn 0.9 scn", "255,255,255", "2 colour spaces")
  check("/Failing cs 0.9 scn 0.9 scn", "255,255,255", "3 colour spaces")
  check("/Failing cs 0.9 scn 0.4 scn", "237,28,36", "2 colour spaces")

block tooMuchWork:
  # 1,100 rolls of 97 pass MaxCalculatorWork for this tint alone. Without the branch for
  # PdfLimitError in `tintToRgb` the colour was that of zeros.
  const Rolls = "{" & "7 ".repeat(97) & "97 1 roll ".repeat(1100) & "}"

  proc drawn(content: string) =
    let more =
      objects() & stream("/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]", Rolls)
    const Heavy = "[/Separation/Ink/DeviceRGB 15 0 R]"
    var r = openPdf(
      pageFile(
        [content],
        resources("/Heavy" & Heavy & "/Palette[/Indexed" & Heavy & " 0<00>]"),
        more,
      )
    )
    discard r.drawList(r.page(r.readPages, 0))

  for content in ["/Heavy cs", "/Heavy CS", "/Palette cs"]:
    limited("maxCalculatorWork"):
      drawn(content)

block sameTintAgain:
  # A colour in force is not converted again, but only while it is in force.
  check("/Spot cs 0.75 scn 0.75 scn", "191,0,64")
  check("/Spot cs 0.75 scn 0 g /Spot cs 0.75 scn", "191,0,64")
  check("/Spot cs 1 scn /Table cs 1 scn", "0,255,0")
  check("/Table cs 1 scn /Spot cs", "255,0,0")
  check("/Table cs 1 scn 1 g", "255,255,255")
  check("/Spot cs 0.75 scn 0.75 0 0 rg", "191,0,0")
  # Of a mix of inks each number counts.
  check("/Two cs 0.2 0.6 scn 0.2 0.8 scn", "128,128,128")
  check("/Table cs 1 scn /Missing cs 1 scn", "0,255,0", Space)
  check("/Spot cs 0.75 scn /Pattern cs /Spot cs", "255,0,0")
  # Under another name it is the same colour, kept once.
  let d = read("/Spot cs 0.75 scn" & Line & "f /Same cs 0.75 scn" & Line & "f")
  doAssert d.colours == "191,0,64 191,0,64" and d.list.paints.len == 1

block inkNone:
  # Its marks should not show. They do, and that is told.
  check("/None cs", "255,255,255", Space)

block patterns:
  const Pattern = "1 patterns"
  for content in [
    "/Pattern cs /P0 scn", "/Pattern cs", "/Hatch cs 1 0 0 /P0 scn", "/Hatch cs /P0 scn"
  ]:
    for (setting, painted) in [(content, "0,0,0"), (content.forLines, "0,0,0")]:
      let d = read(setting & Line & "B")
      doAssert d.colours == painted and d.told == Pattern, setting & d.colours & d.told
  # Numbers alone name no pattern, and a space that follows paints again.
  doAssert read("/Pattern cs 1 0 0 scn" & Line & "f").told == Pattern & ", " & Damage
  check("/Pattern cs /P0 scn /Spot cs 0.75 scn", "191,0,64")
  check("/Pattern cs /P0 scn 0 1 1 0 k", "237,28,36")
  # One that cannot be used leaves the pattern in force.
  doAssert read("/Pattern cs /Missing cs" & Line & "f").told == Pattern & ", " & Space

block savedStates:
  check("/Spot cs 0.75 scn q /Lab cs 50 40 30 sc Q", "191,0,64")
  # The space comes back as well, not only its colour.
  check("/Spot cs q /Lab cs 50 40 30 sc Q 0.75 scn", "191,0,64")
  check("/Spot cs 0.75 scn q 1 g Q 0.75 scn", "191,0,64")
  check("/Spot cs q /Pattern cs /P0 scn Q", "255,0,0")

block everyPlace:
  const
    Area = "0 0 9 9 re f "
    Red = "0 1 1 0 k "
    Tint = "/Spot cs 0.75 scn "
  # A form that sets no colour has its caller's, and what it sets ends with it.
  doAssert read(Tint & "/F Do", Area).colours == "191,0,64"
  doAssert read(Tint & "/F Do " & Area, Red & Area).colours == "237,28,36 191,0,64"
  # The space is the caller's, too, also where the form has names of its own.
  doAssert read("/Spot cs /F Do", "0.75 scn " & Area).colours == "191,0,64"
  const Own = "/Resources<</ColorSpace<</Spot/DeviceGray>>>>"
  doAssert read(Tint & "/F Do", Area & "/Spot cs 1 sc " & Area, Own).colours ==
    "191,0,64 255,255,255"
  # Letters, filled and outlined.
  const Text = "BT /T 9 Tf 2 Tr (a) Tj ET"
  doAssert read(Tint & "0 1 1 0 K " & Text).colours == "191,0,64/237,28,36"
  doAssert read(Red & "/Spot CS 0.75 SCN " & Text).colours == "237,28,36/191,0,64"
  # The look of an annotation starts with a black of its own.
  const Stamp = "/Annots[<</Subtype/Stamp/Rect[0 0 100 100]/AP<</N 14 0 R>>>>]"
  doAssert read(Tint, Area & Tint & Area & Red & Area, page = Stamp).colours ==
    "0,0,0 191,0,64 237,28,36"
  # So does the group of a soft mask, whose marks stand apart.
  let masked = read(
    Tint & "/M gs " & Area,
    Area & Tint & Area & Red & Area,
    "/Group<</S/Transparency/CS/DeviceRGB>>",
  )
  doAssert masked.colours == "191,0,64"
  doAssert masked.list.partItems.filterIt(it.kind == dkFill).mapIt(
    masked.colour(it.paint)
  ) == @["0,0,0", "191,0,64", "237,28,36"]

block pictures:
  # The middle of an area, as `picture` paints it.
  for (content, rgba) in [
    ("0 1 1 0 k", [237'u8, 28, 36, 255]),
    ("/Spot cs 0.75 scn", [191'u8, 0, 64, 255]),
    ("/Lab cs 50 40 30 sc", [191'u8, 88, 70, 255]),
  ]:
    let
      list = read(content & " 0 0 9 9 re f").list
      view = PictureView(toPixels: IdentityMatrix, width: 4, height: 4)
      image = picture(list, list.shown([]), view, 16)
    doAssert image.rgba[20 .. 23] == @rgba, content & " gave " & $image.rgba[20 .. 23]

block limitsOfSpaces:
  proc drawnWith(spaces, content: string, limits = PdfLimits()) =
    var r = openPdf(pageFile([content], resources(spaces), objects()), limits)
    discard r.drawList(r.page(r.readPages, 0))

  # Each ends the page, by its own name: a space is not just left out.
  limited("maxColorants"):
    drawnWith("/S[/DeviceN[" & "/A".repeat(33) & "]/DeviceRGB 9 0 R]", "/S cs")
  limited("maxReferenceHops"):
    drawnWith("/A/B/B/C/C/D/D/E/E/DeviceRGB", "/A CS", PdfLimits(maxReferenceHops: 2))
  limited("maxColourBytes"):
    drawnWith("/S" & Spot, "/S cs", PdfLimits(maxColourBytes: 1))
  limited("maxResourceValues"):
    drawnWith(
      "/S[/Separation/Spot/DeviceCMYK 8 0 R]", "/S cs", PdfLimits(maxResourceValues: 5)
    )

block manyOfThem:
  # Each space is read once, however often it is chosen, so that the page stays within a
  # limit that few readings would pass. Equal colours are kept once.
  const Few = PdfLimits(maxColourBytes: 10_000)
  let
    chosen =
      read("/Spot cs /Same CS /Missing cs ".repeat(10_000) & Line & "B", limits = Few)
    tints =
      read("/Spot cs " & "0.75 scn 0.5 scn ".repeat(50_000) & Line & "f", limits = Few)
  doAssert chosen.colours == "255,0,0 255,0,0"
  doAssert chosen.told == "10000 colour spaces", chosen.told
  doAssert tints.colours == "128,0,128" and tints.notes.len == 0
  doAssert tints.list.paints.len == 1

block stopped:
  # A function can take half a millisecond for one tint, so each of them asks.
  proc asked(content: string): int =
    var calls = 0
    var r = openPdf(pageFile([content], resources(), objects()))
    discard r.drawList(
      r.page(r.readPages, 0),
      stop = proc(): bool {.gcsafe, raises: [].} =
        inc calls
        false,
    )
    result = calls

  let none = asked("")
  for content in ["/Spot cs ", "/Spot CS ", "1 sc ", "1 scn ", "1 SC ", "1 SCN "]:
    doAssert asked(content.repeat(100)) == none + 100, content

const
  Rolls = "{" & "7 ".repeat(97) & "97 1 roll ".repeat(900) & "}"
    ## Just below what one run may take: 97 numbers, 900 times three steps and 97 values.
  HeavyCall = 1 + (97 + 900 * (3 + 97)) div 32 ## What a call of it counts as.
  Colour = "/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]"

func pagesFile(contents: openArray[string], function: string): string =
  ## A file with a page for each content. Both of its spaces stand under a reference:
  ## /Ink goes through `function`, and /Table is a palette of 256 tints of it.
  var
    kids = ""
    pages: seq[string] = @[]
    streams: seq[string] = @[]
    table = ""
  for i in 0 .. 255:
    table.add i.toHex(2)
  for i, content in contents:
    kids.add $(6 + i) & " 0 R "
    pages.add "<</Type/Page/Parent 2 0 R/MediaBox[0 0 9 9]/Contents " &
      $(6 + contents.len + i) &
      " 0 R/Resources<</ColorSpace<</Ink 4 0 R/Table 5 0 R>>>>>>"
    streams.add stream("", content)
  result = fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[" & kids & "]/Count " & $contents.len & ">>",
      function,
      "[/Separation/Ink/DeviceRGB 3 0 R]",
      "[/Indexed 4 0 R 255<" & table & ">]",
    ] & pages & streams
  )

block tintsOfAPage:
  proc draw(contents: openArray[string], function: string, most: int): seq[string] =
    ## All pages, one after another, with one reader.
    var r = openPdf(contents.pagesFile(function), PdfLimits(maxTintEvaluations: most))
    let pages = r.readPages
    result = @[]
    for i in 0 ..< contents.len:
      result.add r.drawList(r.page(pages, i)).colours

  let heavy = stream(Colour, Rolls)
  # The first colour of the space and one tint, which is not counted again while it is in
  # force. Areas and lines count together.
  doAssert draw(["/Ink cs " & "0.5 scn ".repeat(1000) & Line & "f"], Legend, 2) ==
    @["128,0,128"]
  limited("maxTintEvaluations"):
    discard draw(["/Ink cs 0.5 scn 0.6 scn"], Legend, 2)
  limited("maxTintEvaluations"):
    discard draw(["/Ink cs /Ink CS 0.5 SCN"], Legend, 2)
  # The colours of the device call nothing.
  doAssert draw(["0.5 g 1 0 0 rg 0 0 0 1 k" & Line & "f"], Legend, 0) == @["35,31,32"]

  # A long function counts for more, before it is called.
  doAssert draw(["/Ink cs"], heavy, HeavyCall) == @[""]
  limited("maxTintEvaluations"):
    discard draw(["/Ink cs"], heavy, HeavyCall - 1)
  var many = "/Ink cs "
  for i in 1 .. 100_000:
    many.add $(i / 100_000) & " scn "
  limited("maxTintEvaluations"):
    discard draw([many], heavy, 40 * HeavyCall)

  # A palette counts each of its colours, once.
  doAssert draw(["/Table cs ".repeat(1000)], heavy, 256 * HeavyCall) == @[""]
  limited("maxTintEvaluations"):
    discard draw(["/Table cs"], heavy, 256 * HeavyCall - 1)

  # Each page counts anew, and what the reader kept of the first one costs the second
  # nothing: its palette and two more tints would pass the limit.
  const Tints = "/Ink cs 0.5 scn"
  doAssert draw([Tints, Tints, Tints], Legend, 2) == @["", "", ""]
  doAssert draw(["/Table cs", "/Table cs " & Tints], Legend, 256) == @["", ""]

  # That a page is past its limit says nothing about the palette, which the next one uses.
  var r = openPdf(
    ["/Ink cs /Table cs", "/Table cs 255 sc" & Line & "f"].pagesFile(Legend),
    PdfLimits(maxTintEvaluations: 256),
  )
  let pages = r.readPages
  limited("maxTintEvaluations"):
    discard r.drawList(r.page(pages, 0))
  doAssert r.drawList(r.page(pages, 1)).colours == "255,0,0"

proc askedOnce(r: var PdfReader, page: PdfPage, at: int): int =
  ## Draws the page with a `stop` that says true at one call alone, the `at`th, which must
  ## end it all the same. Returns how often it was asked, without an end.
  var calls = 0
  try:
    discard r.drawList(
      page,
      stop = proc(): bool {.gcsafe, raises: [].} =
        inc calls
        calls == at,
    )
    doAssert calls < at, "a page went on after it was stopped"
  except PdfStoppedError:
    doAssert calls == at
  result = calls

block stoppedInAPalette:
  # 256 tints of a heavy function take 0.2 s.
  var r = openPdf(["/Table cs", ""].pagesFile(stream(Colour, Rolls)))
  let pages = r.readPages
  let
    page = r.page(pages, 0)
    none = r.askedOnce(r.page(pages, 1), int.high)
  doAssert r.askedOnce(page, none + 50) == none + 50
  # The reader has nothing half made of it: the palette is read whole now, and then kept.
  let whole = r.askedOnce(page, int.high)
  doAssert whole in none + 100 .. none + 257, $whole
  doAssert r.askedOnce(page, int.high) == none + 1

block tintsOfSoftMasks:
  # The colour behind a mask, the palette that its group names, and the function that changes
  # its values.
  proc maskFile(name, colour, transfer: string): string =
    var table = ""
    for i in 0 .. 255:
      table.add i.toHex(2)
    const
      Group = "/Subtype/Form/BBox[0 0 9 9]/Group<</S/Transparency/CS "
      Mask = "<</SMask<</S/Luminosity/G "
    pageFile(
      ["/" & name & " gs"],
      "<</ExtGState<</Behind" & Mask & "10 0 R/BC[0.5]>>>>/Changed" & Mask &
        "12 0 R/TR 9 0 R>>>>/Table" & Mask & "13 0 R>>>>>>>>",
      [
        stream(Colour, colour),
        stream("/FunctionType 4/Domain[0 1]/Range[0 1]", transfer),
        stream(Group & "11 0 R>>", ""),
        "[/Separation/Ink/DeviceRGB 8 0 R]",
        stream(Group & "/DeviceGray>>", ""),
        stream(Group & "14 0 R>>", ""),
        "[/Indexed 11 0 R 255<" & table & ">]",
      ],
    )

  for (name, count) in [("Behind", 1), ("Changed", 256), ("Table", 256)]:
    proc draw(most: int) =
      var r = openPdf(
        maskFile(name, "{dup dup}", "{0.5 mul}"), PdfLimits(maxTintEvaluations: most)
      )
      discard r.drawList(r.page(r.readPages, 0))

    draw(count)
    limited("maxTintEvaluations"):
      draw(count - 1)

  for name in ["Changed", "Table"]:
    var r = openPdf(maskFile(name, Rolls, Rolls))
    discard r.askedOnce(r.page(r.readPages, 0), 50)
