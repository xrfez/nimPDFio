## Checks the spot colours of a file: `[/Separation name alternate function]`. Before they
## were read, every block failed with "unsupported". The first colour is the one that Poppler
## 22.12 shows.
##
## Guards, each removed alone, and the block that then failed. Of the alternate space: that it
## does not lead back to itself, also through others: `itsOwnAlternate`; that arrays in place
## are not taken for one another, and the count of spots in a row: `otherSpots`; a pattern:
## `alternateOfNoUse`; the word on an alias, and on what the alternate itself mended:
## `eachWay`. The word on cubic interpolation: `functionStreams`, on padded or cut numbers:
## `counts`. The count of entries and the kind of the name: `entries`. The ink None, only
## where it is chosen itself, and `paints`: `inks`. Of `maxColourBytes`: the check, the bytes
## of a stream as stored, and what is kept: `limitFromBothSides`; those unpacked, and the
## limit of a stream that was refused at it: `packedOrUnpacked`; that it is not kept as the
## outcome of a space: `limitOfOnePage`.

import std/[assertions, importutils, random, sequtils, strutils]
import nimPDFio/[limits, objects, parser, reader]
import nimPDFio/draw/spaces
import nimPDFio/paint/spacecache
from nimPDFio/draw/resources import Resources, ValueBudget, initResources
from nimPDFio/paint/color import
  MaxTintDepth, Rgb, colorants, componentCount, csTint, initialValue, kind, toRgb
import ./fuzz/[fdocpages, fdrawpage]

privateAccess(ValueBudget)
privateAccess(PdfReader)

type Color = array[3, int] ## Red, green and blue in steps of 255.

const
  D65 = "/WhitePoint[0.9505 1 1.089]"
  Legend = "<</FunctionType 2/Domain[0 1]/C0[0 0 1]/C1[1 0 0]/N 1>>"
    ## A tint of 0.75 gives 0.75, 0 and 0.25.
  Shown: Color = [191, 0, 64]
  Spot = "[/Separation/Spot/DeviceRGB" & Legend & "]"
  Black: Color = [0, 0, 0]

proc parsed(text: string): PdfObject =
  var pos = 0
  result = parseObject(text.toOpenArrayByte(0, text.high), pos)

func streamOf(dict, data: string): string =
  "<<" & dict & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

func always(components: string): string =
  ## A function that gives these numbers for every tint.
  "<</FunctionType 2/Domain[0 1]/C0[" & components & "]/C1[" & components & "]/N 1>>"

func spot(alternate, function: string): string =
  "[/Separation/Spot " & alternate & " " & function & "]"

proc resources(entries: string, budget = ValueBudget()): Resources =
  initResources(parsed("<</ColorSpace<<" & entries & ">>>>").dictVal, budget)

proc space(
    spec: string, more: openArray[string] = [], entries = "", limits = PdfLimits()
): Space =
  ## The space that `spec` stands for beside these entries of `/ColorSpace`. The objects of
  ## `more` have the numbers from 1 on. The reader is gone when it returns.
  var
    r = openPdf(fileOf(@more & @["null"]), limits)
    res = resources(entries)
  result = res.readSpace(r, parsed(spec))

proc screen(s: Space, tint = 0.75, works = true): Color =
  var color = Rgb()
  doAssert s.value.toRgb([tint], color) == works
  result = [
    int(color.red * 255 + 0.5),
    int(color.green * 255 + 0.5),
    int(color.blue * 255 + 0.5),
  ]

proc check(
    spec: string,
    expected: Color,
    adjusted = false,
    more: openArray[string] = [],
    entries = "",
) =
  let found = space(spec, more, entries)
  doAssert found.value.kind == csTint and found.value.componentCount == 1
  doAssert found.screen == expected, spec & " gave " & $found.screen
  doAssert found.adjusted == adjusted, spec & ": adjusted is " & $found.adjusted
  doAssert found.paints, spec

proc told(
    spec: string, more: openArray[string] = [], entries = "", limits = PdfLimits()
): string =
  ## How reading the space ended.
  try:
    discard space(spec, more, entries, limits)
    result = "read"
  except PdfUnsupportedError as error:
    result = "unsupported " & error.feature
  except PdfSyntaxError as error:
    doAssert error.offset == -1, "no place in the file is known"
    result = "syntax: " & error.msg
  except PdfLimitError as error:
    result = "limit " & error.limit

proc refused(
    spec, part: string, more: openArray[string] = [], entries = "", limits = PdfLimits()
) =
  let got = told(spec, more, entries, limits)
  doAssert got.startsWith("syntax") and part in got, spec & " gave " & got

block legend:
  let found = space("/Spot", entries = "/Spot" & Spot)
  doAssert found.value.colorants == @["Spot"]
  doAssert found.value.initialValue(0) == 1
  doAssert found.screen == Shown
  doAssert found.screen(0) == [0, 0, 255] and found.screen(1) == [255, 0, 0]

block eachWay:
  check(Spot, Shown)
  check("1 0 R", Shown, more = [Spot])
  check("/S0", Shown, entries = "/S0" & Spot)
  check("/S0", Shown, more = [Spot], entries = "/S0 1 0 R")
  # A resource that names another one is told of.
  check("/S0", Shown, true, entries = "/S0/S1/S1" & Spot)
  # Each part by itself behind a reference, and behind a name.
  check(
    "[1 0 R 2 0 R 3 0 R 4 0 R]",
    Shown,
    more = ["/Separation", "/Spot", "[/DeviceRGB]", Legend],
  )
  check("/S0", Shown, entries = "/S0" & spot("/S1", Legend) & "/S1/DeviceRGB")
  check(
    "/S0", Shown, true, entries = "/S0" & spot("/S1", Legend) & "/S1/S2/S2/DeviceRGB"
  )

block alternates:
  for (alternate, components, expected) in [
    ("/DeviceGray", "0.5", [128, 128, 128]),
    ("/DeviceRGB", "0.75 0 0.25", Shown),
    ("/DeviceCMYK", "0 1 1 0", [237, 28, 36]),
    ("[/CalGray<<" & D65 & ">>]", "0.5", [188, 188, 188]),
    ("[/CalRGB<<" & D65 & ">>]", "0.8 0.4 0.2", [255, 0, 116]),
    ("[/Lab<<" & D65 & ">>]", "50 40 30", [191, 88, 70]),
  ]:
    check(spot(alternate, always(components)), expected)
    check(spot("1 0 R", always(components)), expected, more = [alternate])
    check(
      "/S0",
      expected,
      entries = "/S0" & spot("/S1", always(components)) & "/S1" & alternate,
    )

block toldOfAlternate:
  # A profile becomes the device space with as many parts, and the repairs are passed on.
  for (parts, components, expected) in [
    ("1", "0.5", [128, 128, 128]),
    ("3", "0.75 0 0.25", Shown),
    ("4", "0 1 1 0", [237, 28, 36]),
  ]:
    check(
      spot("[/ICCBased 1 0 R]", always(components)),
      expected,
      true,
      [streamOf("/N " & parts, "rubbish")],
    )
  check(spot("[/CalGray]", always("0.5")), [188, 188, 188], true)
  check(
    spot("[/CalGray<</WhitePoint[0.9505 1 1.089 7]>>]", always("0.5")),
    [188, 188, 188],
    true,
  )
  check(spot("/RGB", Legend), Shown, true)
  check(spot("[/RGB]", Legend), Shown, true)

func chain(length: int): string =
  ## So many spot colours in a row, all in place. Each inner one gets the tint as it is.
  result = Spot
  for _ in 2 .. length:
    result = spot(result, "<</FunctionType 2/Domain[0 1]/N 1>>")

block otherSpots:
  check(chain(2), Shown)
  check(chain(MaxTintDepth), Shown)
  doAssert told(chain(MaxTintDepth + 1)) == "limit maxTintDepth"
  # The same by references, which could go on for as long as the file.
  func links(length: int): seq[string] =
    result = @[Spot]
    for i in 1 ..< length:
      result.add spot($i & " 0 R", "<</FunctionType 2/Domain[0 1]/N 1>>")

  check($MaxTintDepth & " 0 R", Shown, more = links(MaxTintDepth))
  doAssert told("9 0 R", links(9)) == "limit maxTintDepth"
  doAssert told("20000 0 R", links(20_000)) == "limit maxTintDepth"
  # That it goes too deep from one says nothing about the others.
  var
    r = openPdf(fileOf(links(9)))
    res = resources("")
  doAssertRaises(PdfLimitError):
    discard res.readSpace(r, parsed("9 0 R"))
  doAssert res.readSpace(r, parsed("8 0 R")).screen == Shown

block notReadYet:
  # By its name, wherever it stands.
  const Palette = "[/Indexed 5]"
  doAssert told(spot(Palette, Legend)) == "unsupported Indexed"
  doAssert told(spot("1 0 R", Legend), [Palette]) == "unsupported Indexed"
  doAssert told(spot(spot(Palette, Legend), Legend)) == "unsupported Indexed"

block alternateOfNoUse:
  # A pattern is not "unsupported Pattern", which says that the space itself is one.
  for alternate in ["/Pattern", "[/Pattern]", "[/Pattern/DeviceRGB]", "2 0 R"]:
    refused(spot(alternate, Legend), "a pattern as its alternate", ["null", "/Pattern"])
  refused(spot("/Unknown", Legend), "no colour space /Unknown")
  refused(spot("[/Unknown]", Legend), "no colour space of the kind /Unknown")
  for alternate in ["null", "99 0 R", "3", "(DeviceRGB)", "<<>>"]:
    refused(spot(alternate, Legend), "neither a name nor an array")
  refused(spot("[/ICCBased 99 0 R]", Legend), "no stream")

block itsOwnAlternate:
  const Itself = "its own alternate"
  refused("1 0 R", Itself, [spot("1 0 R", Legend)])
  refused("1 0 R", Itself, [spot("2 0 R", Legend), spot("1 0 R", Legend)])
  refused("1 0 R", Itself, [spot("2 0 R", Legend), "1 0 R"])
  refused("/S0", Itself, entries = "/S0" & spot("/S0", Legend))
  refused("/S0", Itself, entries = "/S0" & spot("/S1", Legend) & "/S1/S0")
  refused("/S0", Itself, [spot("/S0", Legend)], "/S0 1 0 R")
  # Through an array in place, too.
  refused("1 0 R", Itself, [spot(spot("1 0 R", Legend), Legend)])
  refused(
    "/S0", "refers back to itself", entries = "/S0" & spot("/S1", Legend) & "/S1/S1"
  )
  # Once in a row and once more beside it is no circle.
  check(
    "[/Separation/A 1 0 R 2 0 R]",
    Shown,
    more = [Spot, "<</FunctionType 2/Domain[0 1]/N 1>>"],
  )

block functionOfNoUse:
  for function in [
    "null",
    "99 0 R",
    "/Identity",
    "[" & Legend & "]",
    "3",
    "<<>>",
    "<</FunctionType 1/Domain[0 1]>>",
    "<</FunctionType 2/Domain[0 1 0 1]/N 1>>",
    "<</FunctionType 2/N 1>>",
    "2 0 R",
    "3 0 R",
  ]:
    refused(
      spot("/DeviceRGB", function), "PDF function", ["null", "2 0 R", "/Identity"]
    )
  refused(
    spot("/DeviceRGB", "1 0 R"),
    "refers back to itself",
    ["<</FunctionType 3/Domain[0 1]/Bounds[]/Encode[0 1]/Functions[1 0 R]>>"],
  )

block counts:
  # Zeros for what the function does not give, and nothing for what is too much.
  check(spot("/DeviceRGB", always("0.75")), [191, 0, 0], true)
  check(spot("/DeviceRGB", always("0.75 0")), [191, 0, 0], true)
  check(spot("/DeviceRGB", always("0.75 0 0.25 1")), Shown, true)
  check(spot("/DeviceGray", always("0.5 1 1")), [128, 128, 128], true)
  check(
    spot("/DeviceRGB", "1 0 R"),
    [191, 0, 0],
    true,
    [streamOf("/FunctionType 4/Domain[0 1 0 1]/Range[0 1 0 1 0 1]", "{0}")],
  )

block functionStreams:
  const Table =
    "/FunctionType 0/Domain[0 1]/Range[0 1 0 1 0 1]/Size[2]/BitsPerSample 8/Filter/AHx"
  let samples = "0000FF FF0000>"
  check(spot("/DeviceRGB", "1 0 R"), Shown, more = [streamOf(Table, samples)])
  # Cubic interpolation is replaced by linear.
  check(
    spot("/DeviceRGB", "1 0 R"), Shown, true, [streamOf(Table & "/Order 3", samples)]
  )
  check(
    spot("/DeviceRGB", "1 0 R"),
    Shown,
    more = [
      streamOf(
        "/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]", "{0 1 index 1 exch sub}"
      )
    ],
  )

block failingTint:
  # Above a half, the program takes more from the stack than there is.
  let found = space(
    spot("/DeviceRGB", "1 0 R"),
    [
      streamOf(
        "/FunctionType 4/Domain[0 1]/Range[0 1 0 1 0 1]",
        "{dup 0.5 gt {pop pop} {dup dup} ifelse}",
      )
    ],
  )
  doAssert not found.adjusted
  doAssert found.screen(0.5) == [128, 128, 128]
  doAssert found.screen(0.75, works = false) == Black
  doAssert found.screen(0.25) == [64, 64, 64]

block entries:
  const Few = "fewer than four"
  refused("[/Separation]", Few)
  refused("[/Separation/Spot]", Few)
  refused("[/Separation/Spot/DeviceRGB]", Few)
  refused("[/Separation/None/DeviceRGB]", Few)
  refused("[/Separation/DeviceRGB" & Legend & "]", Few)
  for name in ["null", "99 0 R", "(Spot)", "3", "[/Spot]"]:
    refused("[/Separation " & name & "/DeviceRGB" & Legend & "]", "names no ink")
  check("[/Separation/Spot/DeviceRGB" & Legend & "/Fifth]", Shown)

block inks:
  # All is an ink like any other, None paints nothing, whatever stands after it.
  check(Spot.replace("/Spot", "/All"), Shown)
  for rest in [
    "/DeviceRGB" & Legend,
    "/Pattern" & Legend,
    "/Unknown null",
    "99 0 R 99 0 R",
    "[/Indexed 5]/Identity",
    "1 0 R " & Legend,
  ]:
    let value = "[/Separation/None " & rest & "]"
    for (spec, more, entries) in {
      value: @["null"], "2 0 R": @["null", value], "/S0": @["null"]
    }.mapIt((it[0], it[1], "/S0" & value)):
      let found = space(spec, more, entries)
      doAssert not found.paints and not found.adjusted, spec
      doAssert found.value.componentCount == 1 and found.value.initialValue(0) == 1
      discard found.screen
  check(
    "[/Separation/Spot[/Separation/None/DeviceRGB" & Legend & "]" & always("0.75") & "]",
    Shown,
  )
  refused("[/Separation/Spot[/Separation/None/Unknown null]" & Legend & "]", "/Unknown")
  # Chosen again, it is still told.
  var
    r = openPdf(fileOf(["[/Separation/None/DeviceGray null]"]))
    res = resources("/S0 1 0 R/S1[/Separation/None/DeviceGray null]/S2/DeviceGray")
  for _ in 1 .. 2:
    doAssert not res.readSpace(r, parsed("/S0")).paints
    doAssert not res.readSpace(r, parsed("/S1")).paints
    doAssert res.readSpace(r, parsed("/S2")).paints

proc chosen(
    entries: string, names: openArray[string], objects: openArray[string], maxBytes: int
): int =
  ## What the page counts once it has chosen all names.
  let budget = ValueBudget()
  var
    r = openPdf(fileOf(objects), PdfLimits(maxColourBytes: maxBytes))
    res = resources(entries, budget)
  for name in names:
    discard res.readSpace(r, parsed(name))
  result = budget.colourBytes

const Shade = "/FunctionType 0/Domain[0 1]/Range[0 1]/Size[3]/BitsPerSample 8"

block limitFromBothSides:
  func table(size: int): string =
    streamOf(Shade, "s".repeat(size))

  let
    value = spot("/DeviceGray", "1 0 R")
    held = heldBytes(space(value, [table(300)]).value)
  doAssert held > 300
  # The stream and what is kept, by reference and in place, and a second one like the first.
  for (entries, names, count) in {
    "/S0 2 0 R/S1 3 0 R": (@["/S0"], 1),
    "/S0" & value & "/S1" & value: (@["/S0", "/S0", "/S0"], 1),
    "/S0" & value & "/S1 2 0 R": (@["/S0", "/S1", "/S0", "2 0 R"], 2),
  }.mapIt((it[0], it[1][0], it[1][1])):
    let
      objects = [table(300), value, value]
      needed = count * (300 + held)
    doAssert chosen(entries, names, objects, needed) == needed
    limited("maxColourBytes"):
      discard chosen(entries, names, objects, needed - 1)
  # An array of the caller's is not kept: only its function counts.
  doAssert chosen("", [value, value], [table(300)], 600) == 600
  limited("maxColourBytes"):
    discard chosen("", [value, value], [table(300)], 599)
  # What holds nothing costs nothing.
  doAssert chosen(
    "/S0[/Lab<<" & D65 & ">>]", ["/S0", "/DeviceGray", "[/RGB]"], ["null"], 0
  ) == 0

block packedOrUnpacked:
  # The longer of the two counts: 128 bytes for each two, or none for a hundred.
  let long = streamOf(Shade & "/Filter/RunLengthDecode", "\x81a\x81a\x80")
  doAssert chosen("", [spot("/DeviceGray", "1 0 R")], [long], 256) == 256
  limited("maxColourBytes"):
    discard chosen("", [spot("/DeviceGray", "1 0 R")], [long], 255)
  let blank = streamOf(
    "/FunctionType 2/Domain[0 1]/N 1/Filter/ASCIIHexDecode", " ".repeat(99) & ">"
  )
  doAssert chosen("", [spot("/DeviceGray", "1 0 R")], [blank], 100) == 100
  limited("maxColourBytes"):
    discard chosen("", [spot("/DeviceGray", "1 0 R")], [blank], 99)
  # Samples refused at the limit of one stream had unpacked to that much, which counts.
  let
    refused = streamOf(Shade & "/Filter/RunLengthDecode", "\x81a".repeat(16) & "\x80")
    budget = ValueBudget()
  var
    r = openPdf(fileOf([refused]), PdfLimits(maxDecodedStreamBytes: 1000))
    res = resources("", budget)
  limited("maxDecodedStreamBytes"):
    discard res.readSpace(r, parsed(spot("/DeviceGray", "1 0 R")))
  doAssert budget.colourBytes == 1000, $budget.colourBytes

block sharedByThousand:
  # A thousand spot colours over one function of 100,000 bytes. Forms share the limit.
  const Many = 1000
  var
    objects = newSeqWith(Many, spot("/DeviceGray", $(Many + 1) & " 0 R"))
    r = PdfReader()
    count = 0
  objects.add streamOf(Shade, "s".repeat(100_000))
  r = openPdf(fileOf(objects), PdfLimits(maxColourBytes: 2_000_000))
  let budget = ValueBudget()
  limited("maxColourBytes"):
    for num in 1 .. Many:
      var form = resources("/S0 " & $num & " 0 R", budget)
      discard form.readSpace(r, parsed("/S0"))
      inc count
  doAssert count == 9, $count
  doAssert r.spaces.bytes < 2_000_000
  # Chosen ten thousand times, one of them counts once.
  var
    page = resources("/S0 1 0 R")
    bytes = -1
  let own = ValueBudget()
  page = resources("/S0 1 0 R", own)
  for _ in 1 .. 10_000:
    discard page.readSpace(r, parsed("/S0"))
    doAssert bytes in [-1, own.colourBytes]
    bytes = own.colourBytes

block limitOfOnePage:
  # That a page has taken too much says nothing about the space.
  for (entries, chosen) in {
    "/S0 2 0 R": "/S0", "/S0" & spot("/DeviceGray", "1 0 R"): "/S0"
  }:
    let
      objects = [streamOf(Shade, "s".repeat(3000)), spot("/DeviceGray", "1 0 R")]
      budget = ValueBudget()
    var
      r = openPdf(fileOf(objects), PdfLimits(maxColourBytes: 10_000))
      page = resources(entries, budget)
    budget.colourBytes = 5_000
    limited("maxColourBytes"):
      discard page.readSpace(r, parsed(chosen))
    budget.colourBytes = 0
    doAssert page.readSpace(r, parsed(chosen)).screen(0.5) == [115, 115, 115]

block anythingWritten:
  # Whatever the pieces, a space comes of it that converts, or one of the errors.
  const Pieces = [
    "/S0", "/S1", "1 0 R", "2 0 R", "3 0 R", "99 0 R", "null", "3", "(a)", "/None",
    "/DeviceRGB", "/CMYK", "/Pattern", "[/ICCBased 3 0 R]", "[/Lab]", "[/S0]", "[]",
    Spot, Legend, Legend, "/Identity",
  ]
  var
    random = initRand(5)
    read = 0
  for _ in 1 .. 1000:
    proc any(): string =
      if random.rand(2) > 0:
        result = "[/Separation " & random.sample(["/Spot", "/None", "/All", "4 0 R"])
        for _ in 1 .. random.rand(1 .. 3):
          result.add " " & random.sample(Pieces)
        result.add "]"
      else:
        result = random.sample(Pieces)

    let
      objects = [
        any(),
        any(),
        streamOf("/N 3/FunctionType 4/Domain[0 1]/Range[0 1]", "{}"),
        "/Ink",
      ]
      entries = "/S0 " & any() & "/S1 " & any()
    if told("/S0", objects, entries) == "read":
      inc read
      var color = Rgb()
      let value = space("/S0", objects, entries).value
      discard value.toRgb(newSeq[float64](value.componentCount), color)
  doAssert read in 100 .. 900, "one-sided: " & $read
