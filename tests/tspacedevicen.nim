## Checks the colours of several inks: `[/DeviceN names alternate function attributes]`.
## Before they were read, every block failed with "unsupported DeviceN". What they share
## with a single spot colour is checked in more depth by tspacetint.nim.
##
## Guards, each removed alone, and the block that then failed. Of the names: that there is
## one, that each is a name, that only DeviceN takes a list and only Separation a single
## name: `namesOfNoUse`; how many, before anything else is read: `tooManyNames`. The count of
## entries: `entries`. Inks called None: that none paints, only where the space is chosen
## itself, and that such a space takes all its inputs: `allNone`; that all of them have to be
## None: `someNone`, `allInks`.

import std/[assertions, importutils, random, sequtils, strutils]
import nimPDFio/[limits, objects, parser, reader]
import nimPDFio/draw/spaces
from nimPDFio/draw/resources import Resources, ValueBudget, initResources
from nimPDFio/paint/color import
  MaxColorants, MaxTintDepth, Rgb, colorants, componentCount, csTint, initialValue,
  kind, mends, toRgb
from nimPDFio/paint/spacecache import heldBytes
import ./fuzz/[fdocpages, fdrawpage]

privateAccess(ValueBudget)

type Color = array[3, int] ## Red, green and blue in steps of 255.

const
  Fade = "<</FunctionType 2/Domain[0 1]/C0[0 0 1]/C1[1 0 0]/N 1>>"
    ## One input: a tint of 0.6 gives 0.6, 0 and 0.4.
  Two = [0.6, 0.2] ## The tints that most blocks convert.
  Mixed: Color = [153, 51, 0] ## What `mixer(2)` makes of them: 0.6, 0.2 and 0.
  Faded: Color = [153, 0, 102] ## What `Fade` makes of the first.

proc parsed(text: string): PdfObject =
  var pos = 0
  result = parseObject(text.toOpenArrayByte(0, text.high), pos)

func calculator(inputs: int, program: string): string =
  ## The stream of a function with three outputs.
  "<</FunctionType 4/Domain[" & "0 1 ".repeat(inputs) & "]/Range[0 1 0 1 0 1]/Length " &
    $program.len & ">>stream\n" & program & "\nendstream"

func mixer(inputs: int): string =
  ## Red is the first input, green the second and blue 0.
  calculator(inputs, "{" & "pop ".repeat(inputs - 2) & "0}")

func inks(names, function: string, alternate = "/DeviceRGB"): string =
  "[/DeviceN " & names & " " & alternate & " " & function & "]"

func several(count: int, name = "/Ink"): string =
  ## A list of so many names, each with its number unless they are None.
  result = "["
  for i in 1 .. count:
    result.add name & (if name == "/None": "" else: $i)
  result.add "]"

proc resources(entries: string, budget = ValueBudget()): Resources =
  initResources(parsed("<</ColorSpace<<" & entries & ">>>>").dictVal, budget)

proc space(
    spec: string, more: openArray[string] = [], entries = "", limits = PdfLimits()
): Space =
  ## The space that `spec` stands for beside these entries of `/ColorSpace`. The objects of
  ## `more` have the numbers from 1 on.
  var
    r = openPdf(fileOf(@more & @["null"]), limits)
    res = resources(entries)
  result = res.readSpace(r, parsed(spec))

proc screen(s: Space, tints: openArray[float64]): Color =
  var color = Rgb()
  doAssert s.value.toRgb(tints, color)
  result = [
    int(color.red * 255 + 0.5),
    int(color.green * 255 + 0.5),
    int(color.blue * 255 + 0.5),
  ]

proc check(
    spec: string,
    expected: Color,
    adjusted = false,
    more: openArray[string] = [mixer(2)],
    entries = "",
) =
  ## Converts `Two` in a space of two inks.
  let found = space(spec, more, entries)
  doAssert found.value.kind == csTint and found.value.componentCount == 2, spec
  doAssert found.screen(Two) == expected, spec & " gave " & $found.screen(Two)
  doAssert found.adjusted == adjusted, spec & ": adjusted is " & $found.adjusted
  doAssert found.paints, spec

proc told(
    spec: string,
    more: openArray[string] = [mixer(2)],
    entries = "",
    limits = PdfLimits(),
): string =
  ## How reading the space ended.
  try:
    discard space(spec, more, entries, limits)
    result = "read"
  except PdfUnsupportedError as error:
    result = "unsupported " & error.feature
  except PdfSyntaxError as error:
    result = "syntax: " & error.msg
  except PdfLimitError as error:
    result = "limit " & error.limit

proc refused(spec, part: string, more: openArray[string] = [mixer(2)], entries = "") =
  let got = told(spec, more, entries)
  doAssert got.startsWith("syntax") and part in got, spec & " gave " & got

block eachWay:
  const Mix = inks("[/A/B]", "1 0 R")
  check(Mix, Mixed)
  check("2 0 R", Mixed, more = [mixer(2), Mix])
  check("/S0", Mixed, entries = "/S0" & Mix)
  check("/S0", Mixed, more = [mixer(2), Mix], entries = "/S0 2 0 R")
  check("/S0", Mixed, true, entries = "/S0/S1/S1" & Mix)
  # Each part by itself behind a reference, a single name of the list, too.
  check(
    "[2 0 R 3 0 R 4 0 R 1 0 R 6 0 R]",
    Mixed,
    more = [mixer(2), "/DeviceN", "[/A 5 0 R]", "[/DeviceRGB]", "/B", "<<>>"],
  )
  check(
    "/S0", Mixed, entries = "/S0" & inks("[/A/B]", "1 0 R", "/S1") & "/S1/DeviceRGB"
  )

block namesInOrder:
  # Red is the first input, green the second and blue the last. Input i is i / 40.
  for (count, expected) in {
    2: [6, 13, 13], 3: [6, 13, 19], 8: [6, 13, 51], MaxColorants: [6, 13, 204]
  }:
    let
      above = $(count - 1) & " index "
      program = calculator(count, "{" & above & above & "2 index}")
      found = space(inks(several(count), "1 0 R"), [program])
    doAssert found.value.colorants == (1 .. count).toSeq.mapIt("Ink" & $it)
    doAssert found.screen((1 .. count).toSeq.mapIt(it / 40)) == expected, $count
    doAssert found.paints and not found.adjusted
    for i in 0 ..< count:
      doAssert found.value.initialValue(i) == 1
  # A list of one is a spot colour.
  let single = space(inks("[/A]", Fade))
  doAssert single.value.colorants == @["A"]
  doAssert single.screen([0.6]) == Faded and not single.adjusted

block tooManyNames:
  const Limit = "limit maxColorants"
  let
    most = several(MaxColorants + 1)
    long = several(100_000)
  doAssert told(inks(most, Fade)) == Limit
  doAssert told(inks("1 0 R", Fade), [most]) == Limit
  # Known before anything else is read, also of the names, and where none would paint.
  doAssert told(inks(most, "null", "/Unknown")) == Limit
  doAssert told(inks(several(MaxColorants + 1, "/None"), Fade)) == Limit
  doAssert told(inks("[" & "99 0 R ".repeat(MaxColorants + 1) & "]", Fade)) == Limit
  doAssert told(inks(long, Fade)) == Limit
  doAssert told(inks("[/A/B]", "1 0 R", inks(most, Fade))) == Limit

block namesOfNoUse:
  const
    Missing = "/DeviceN names no ink"
    Nameless = "/DeviceN has an ink without a name"
  for names in ["null", "99 0 R", "[]", "/A", "3", "(A)", "<</A/B>>", "2 0 R"]:
    refused(inks(names, "1 0 R"), Missing, [mixer(2), "[]"])
  for name in ["null", "99 0 R", "3", "(A)", "[/A]"]:
    refused(inks("[/A " & name & "]", "1 0 R"), Nameless)
    refused(inks("[" & name & " /A]", "1 0 R"), Nameless)
    refused(inks("[/None " & name & "]", "1 0 R"), Nameless)
  # A list is no name of a single ink.
  refused("[/Separation[/A]/DeviceRGB" & Fade & "]", "/Separation names no ink")

block entries:
  const Few = "/DeviceN has fewer than four entries"
  refused("[/DeviceN]", Few)
  refused("[/DeviceN[/A/B]]", Few)
  refused("[/DeviceN[/A/B]/DeviceRGB]", Few)
  refused("[/DeviceN[/None/None]/DeviceRGB]", Few)
  check("[/DeviceN[/A/B]/DeviceRGB 1 0 R]", Mixed)
  check("[/DeviceN[/A/B]/DeviceRGB 1 0 R<<>>/Sixth]", Mixed)

block allNone:
  # Nothing after the names is looked at.
  for count in [1, 2, 3, MaxColorants]:
    for rest in ["/DeviceRGB 1 0 R", "/Pattern null", "/Unknown 99 0 R", "[/Indexed]3"]:
      let value = "[/DeviceN" & several(count, "/None") & rest & "]"
      for (spec, entries) in {value: "", "2 0 R": "", "/S0": "/S0" & value}:
        let found = space(spec, [mixer(2), value], entries)
        doAssert not found.paints and not found.adjusted, spec
        doAssert found.value.mends == {} and found.value.componentCount == count
        discard found.screen(newSeq[float64](count))
  # As the alternate of another one, it converts.
  const Hidden = inks("[/None/None]", "1 0 R")
  check(
    inks("[/A/B]", "2 0 R", Hidden), Mixed, more = [mixer(2), mixer(2)], adjusted = true
  )
  refused(inks("[/A/B]", "1 0 R", inks("[/None]", Fade, "/Unknown")), "/Unknown")

block someNone:
  # Its input is kept, and the function gets it.
  check(inks("[/None/B]", "1 0 R"), Mixed)
  check(inks("[/A/None]", "1 0 R"), Mixed)
  doAssert space(inks("[/A/None]", "1 0 R"), [mixer(2)]).value.colorants ==
    @["A", "None"]

block allInks:
  # All is a name like any other, and so is one that is there twice.
  let alone = space(inks("[/All]", Fade))
  doAssert alone.screen([0.6]) == Faded and alone.paints and not alone.adjusted
  for names in ["[/All/B]", "[/A/All]", "[/All/None]", "[/All/All]", "[/A/A]"]:
    check(inks(names, "1 0 R"), Mixed)

block attributes:
  proc valuesRead(attributes: string): int =
    let budget = ValueBudget()
    var
      r = openPdf(fileOf([mixer(2), "<</Subtype/NChannel>>", "<</Subtype("]))
      res = resources("", budget)
    let found =
      res.readSpace(r, parsed("[/DeviceN[/A/B]/DeviceRGB 1 0 R " & attributes & "]"))
    doAssert found.screen(Two) == Mixed and not found.adjusted, attributes
    doAssert r.notes.len == 0, attributes
    result = budget.valuesRead

  let without = valuesRead("")
  for attributes in [
    "<</Subtype/DeviceN>>", "<</Subtype/NChannel>>",
    "<</Subtype/NChannel/Process<</ColorSpace/DeviceCMYK/Components[/A/B]>>>>",
    "<</Colorants<</A[/Separation/A/DeviceCMYK null]>>>>",
    "<</Subtype 5/Process[]/Colorants 3/MixingHints(x)>>", "<</Colorants 99 0 R>>",
    "null", "3", "/NChannel", "[]", "2 0 R", "3 0 R", "99 0 R",
  ]:
    doAssert valuesRead(attributes) == without, attributes

block counts:
  # One input: the second tint is cut. Three: the last one is 0, so that blue is.
  check(inks("[/A/B]", Fade), Faded, true)
  check(inks("[/A/B]", "1 0 R"), Mixed, true, [calculator(3, "{}")])
  # Blue is 1 less the third input, which nothing gives.
  check(
    inks("[/A/B]", "1 0 R"), [153, 51, 255], true, [calculator(4, "{pop 1 exch sub}")]
  )
  # One output less than the alternate takes, and two more.
  check(
    inks("[/A/B]", "1 0 R", "/DeviceCMYK"),
    [237, 28, 36],
    true,
    [calculator(2, "{0 1 1}")],
  )
  check(inks("[/A/B]", "1 0 R", "/DeviceGray"), [153, 153, 153], true)

block otherSpaces:
  const Itself = "its own alternate"
  # Over a spot colour, under one, and over another mix.
  const Spot = "[/Separation/Spot/DeviceRGB" & Fade & "]"
  check(
    inks("[/A/B]", "1 0 R", inks("[/C/D/E]", "2 0 R")),
    Mixed,
    more = [mixer(2), mixer(3)],
  )
  check(inks("[/A/B]", "1 0 R", Spot), Faded, true)
  let under =
    space("[/Separation/Spot" & inks("[/A/B/C]", "1 0 R") & Fade & "]", [mixer(3)])
  doAssert under.screen([0.6]) == [153, 0, 0] and not under.adjusted
  # A circle, also through a spot colour, and the count of spaces in a row.
  refused("2 0 R", Itself, [mixer(2), inks("[/A/B]", "1 0 R", "2 0 R")])
  refused(
    "2 0 R",
    Itself,
    [mixer(2), inks("[/A/B]", "1 0 R", "3 0 R"), "[/Separation/Spot 2 0 R" & Fade & "]"],
  )
  refused("/S0", Itself, entries = "/S0" & inks("[/A/B]", "1 0 R", "/S0"))
  var chain = inks("[/A/B]", "1 0 R")
  for _ in 2 .. MaxTintDepth:
    chain = inks("[/A/B]", "1 0 R", chain)
  check(chain, Mixed, true)
  doAssert told(inks("[/A/B]", "1 0 R", chain)) == "limit maxTintDepth"
  # Alternates and functions of no use.
  doAssert told(inks("[/A/B]", "1 0 R", "[/Indexed 5]")) == "unsupported Indexed"
  refused(inks("[/A/B]", "1 0 R", "/Pattern"), "a pattern as its alternate")
  refused(inks("[/A/B]", "1 0 R", "null"), "neither a name nor an array")
  refused(inks("[/A/B]", "null"), "PDF function")
  # What was approximated or mended is told.
  check(inks("[/A/B]", "1 0 R", "/RGB"), Mixed, true)

block countedAndKept:
  # Its function and what is kept count once, however often it is chosen.
  let
    value = inks("[/A/B]", "1 0 R")
    needed = "{0}".len + heldBytes(space(value, [mixer(2)]).value)
  for entries in ["/S0" & value, "/S0 2 0 R"]:
    for most in [needed, needed - 1]:
      let budget = ValueBudget()
      var
        r = openPdf(fileOf([mixer(2), value]), PdfLimits(maxColourBytes: most))
        res = resources(entries, budget)
      if most < needed:
        limited("maxColourBytes"):
          discard res.readSpace(r, parsed("/S0"))
      else:
        discard res.readSpace(r, parsed("/S0"))
        let read = budget.valuesRead
        for _ in 1 .. 100:
          doAssert res.readSpace(r, parsed("/S0")).screen(Two) == Mixed
        doAssert budget.colourBytes == needed and budget.valuesRead == read

block anythingWritten:
  # Whatever the pieces, a space comes of it that converts, or one of the errors.
  const Pieces = [
    "[/A/B]", "[/None/None]", "[/A 4 0 R]", "4 0 R", "[]", "[3]", "/S0", "/S1", "1 0 R",
    "2 0 R", "3 0 R", "99 0 R", "null", "/DeviceRGB", "/CMYK", "[/Lab]", Fade, Fade,
  ]
  var
    random = initRand(7)
    read = 0
  proc any(): string =
    result = "[/DeviceN " & random.sample(["[/A/B]", "[/A/None]", "[/All]", "5 0 R"])
    for piece in [["/DeviceRGB", "/S1"], [Fade, "3 0 R"]]:
      result.add " " &
        (if random.rand(3) > 0: random.sample(piece)
        else: random.sample(Pieces))
    result.add "]"

  for _ in 1 .. 1000:
    let
      objects = [any(), any(), mixer(2), "/Ink", "[/None/C 4 0 R]"]
      entries = "/S0 " & any() & "/S1 " & any()
    if told("/S0", objects, entries) == "read":
      inc read
      let value = space("/S0", objects, entries).value
      var color = Rgb()
      discard value.toRgb(newSeq[float64](value.componentCount), color)
  doAssert read in 100 .. 900, "one-sided: " & $read
