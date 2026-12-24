## Checks the calibrated colour spaces of a file: CalGray, CalRGB and Lab. Before they were
## read, every block failed with "unsupported".
##
## The colours are those of Poppler 22.12 where a dictionary is sound. For CalGray it does not
## adapt the white, and draws 204 183 180 for the neutral 188 here.
##
## Guards, each removed alone, and the block that then failed. Of the arrays: the word on too
## many numbers and the cut after those used, the check that it is an array, references to its
## numbers: `whitePoints`; the refusal of a short one: `ranges`, but for /Gamma: `gammaOfRgb`; a
## missing entry that is no fault: `eachWay`; a reference to the array: `fromAPage`. Of the
## dictionary: its kind, an array that ends before it: `noDictionary`; a reference to it:
## `eachWay`. /Gamma of CalGray: missing: `eachWay`, a reference, no number: `gammaOfGray`. The
## word on what the space mended: `noDictionary`, on an alias: `eachWay`. The alternate of a
## profile: `asAlternate`.

import std/[assertions, random, sequtils, strutils]
import nimPDFio/[limits, objects, parser, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/spaces
from nimPDFio/draw/resources import initResources
from nimPDFio/paint/color import
  ColorSpace, Rgb, componentCount, componentRange, csCalGray, csCalRgb, csGray, csLab,
  kind, toRgb
import ./fuzz/fdrawpage

type Color = array[3, int] ## Red, green and blue in steps of 255.

const
  D65 = "/WhitePoint[0.9505 1 1.089]"
  # The matrix of a screen by rows, where a file has it by columns.
  Turned = "/Matrix[0.4124 0.3576 0.1805 0.2126 0.7152 0.0722 0.0193 0.1192 0.9505]"
  Neutral: Color = [188, 188, 188]
  Pink: Color = [255, 0, 116] # Without a matrix.
  Green: Color = [139, 222, 146] # With the turned one.
  Brick: Color = [191, 88, 70]

proc parsed(text: string): PdfObject =
  var pos = 0
  result = parseObject(text.toOpenArrayByte(0, text.high), pos)

proc space(
    spec: string, more: openArray[string] = [], entries = "", limits = PdfLimits()
): Space =
  ## The space that `spec` stands for on a page with these entries in `/ColorSpace`. The
  ## objects of `more` have the numbers from 8 on.
  let file =
    pageFile([""], resources = "<</ColorSpace<<" & entries & ">>>>", more = more)
  var r = openPdf(file, limits)
  let page = r.page(r.readPages, 0)
  var res = initResources(page.resources)
  result = res.readSpace(r, parsed(spec))

proc screen(s: ColorSpace): Color =
  ## The colour of the family that this file checks with.
  let components =
    case s.kind
    of csCalGray:
      @[0.5]
    of csCalRgb:
      @[0.8, 0.4, 0.2]
    of csLab:
      @[50.0, 40, 30]
    else:
      newSeq[float64](s.componentCount)
  var color = Rgb()
  doAssert s.toRgb(components, color)
  result = [
    int(color.red * 255 + 0.5),
    int(color.green * 255 + 0.5),
    int(color.blue * 255 + 0.5),
  ]

proc check(
    spec: string,
    expected: Color,
    adjusted: bool,
    more: openArray[string] = [],
    entries = "",
) =
  let
    found = space(spec, more, entries)
    got = found.value.screen
  doAssert got == expected, spec & " gave " & $got & " instead of " & $expected
  doAssert found.adjusted == adjusted, spec & ": adjusted is " & $found.adjusted

proc checkRanges(entry: string, a, b: Slice[float64], adjusted: bool) =
  let found = space("[/Lab<<" & D65 & entry & ">>]", ["-128", "[-128 127 8 0 R 127]"])
  doAssert found.value.componentRange(1) == a, entry & " for a"
  doAssert found.value.componentRange(2) == b, entry & " for b"
  doAssert found.adjusted == adjusted, entry & ": adjusted is " & $found.adjusted
  doAssert found.value.screen == Brick, entry & " changed a colour"

block fromAPage:
  let found = space(
    "/Cs1",
    ["[-128 127 -128 127]"],
    "/Cs1[/Lab<</WhitePoint[0.9505 1 1.089]/Range 8 0 R>>]",
  )
  doAssert found.value.kind == csLab
  doAssert found.value.screen == Brick
  doAssert found.value.componentRange(1) == -128.0 .. 127.0
  doAssert not found.adjusted

block eachWay:
  for (kind, entries, expected) in [
    ("CalGray", D65, Neutral),
    ("CalRGB", D65, Pink),
    ("CalRGB", D65 & Turned, Green),
    ("Lab", D65, Brick),
  ]:
    let
      dict = "<<" & entries & ">>"
      value = "[/" & kind & dict & "]"
    check(value, expected, false)
    check("8 0 R", expected, false, [value])
    check("[8 0 R 9 0 R]", expected, false, ["/" & kind, dict])
    check("/S0", expected, false, [], "/S0" & value)
    check("/S0", expected, false, [value], "/S0 8 0 R")
    # A resource that names another one is told of, and not forgotten here.
    check("/S0", expected, true, [], "/S0/S1/S1" & value)

block asAlternate:
  # Only without a usable /N: the number of parts comes first.
  func profile(entries: string): string =
    "<<" & entries & "/Length 0>>stream\n\nendstream"

  const Spec = "[/ICCBased 8 0 R]"
  for (value, expected) in {
    "[/CalGray<<" & D65 & ">>]": Neutral,
    "[/CalRGB<<" & D65 & Turned & ">>]": Green,
    "[/Lab<<" & D65 & ">>]": Brick,
  }:
    for parts in ["", "/N 2", "/N/Three"]:
      check(Spec, expected, true, [profile(parts & "/Alternate" & value)])
      check(Spec, expected, true, [profile(parts & "/Alternate 9 0 R"), value])
      check(
        "/S0",
        expected,
        true,
        [profile(parts & "/Alternate/S1")],
        "/S0" & Spec & "/S1" & value,
      )
    let gray = space(Spec, [profile("/N 1/Alternate" & value)])
    doAssert gray.value.kind == csGray and gray.adjusted

block noDictionary:
  for (kind, expected) in {"CalGray": Neutral, "CalRGB": Pink, "Lab": Brick}:
    for dict in ["", " null", " 99 0 R", " 5", "/Name", "[1 2]", "<<>>"]:
      check("[/" & kind & dict & "]", expected, true)
    # A stream is no dictionary.
    check("[/" & kind & " 8 0 R]", expected, true, ["<</Length 0>>stream\n\nendstream"])

block whitePoints:
  proc checkWhite(white: string, like: string, adjusted: bool) =
    for (kind, rest) in {"CalGray": "", "CalRGB": Turned, "Lab": ""}:
      let sound = space("[/" & kind & "<<" & like & rest & ">>]")
      doAssert not sound.adjusted
      check(
        "[/" & kind & "<<" & white & rest & ">>]",
        sound.value.screen,
        adjusted,
        ["[0.9505 1 9 0 R]", "1.089"],
      )

  let huge = "1" & "0".repeat(40) # Too large to reckon with.
  for white in [
    "",
    "/WhitePoint null",
    "/WhitePoint 5",
    "/WhitePoint/D50",
    "/WhitePoint<<>>",
    "/WhitePoint[]",
    "/WhitePoint[0.9 1]",
    "/WhitePoint[0 0 0]",
    "/WhitePoint[-0.9 -1 -0.8]",
    "/WhitePoint[0.9 1 -0.8]",
    "/WhitePoint[/X 1 0.8]",
    "/WhitePoint[0.9/Y 0.8]",
    "/WhitePoint[0.9 1 null]",
    "/WhitePoint[0.9 1 99 0 R]",
    "/WhitePoint[0.9 1 " & huge & "]",
    "/WhitePoint 99 0 R",
  ]:
    checkWhite(white, D65, true)
  checkWhite("/WhitePoint[1.901 2 2.178]", D65, true)
  checkWhite("/WhitePoint[0.9505 1 1.089 7]", D65, true)
  checkWhite("/WhitePoint 8 0 R", D65, false)
  # An unusual one that can be is used: it changes the colours of Lab and CalRGB.
  const Unusual = "/WhitePoint[0.5 1 0.3]"
  checkWhite(Unusual, Unusual, false)
  doAssert space("[/CalRGB<<" & Unusual & Turned & ">>]").value.screen != Green
  check("[/CalGray<<" & Unusual & ">>]", Neutral, false)

block gammaOfGray:
  const Bent: Color = [128, 128, 128]
  check("[/CalGray<<" & D65 & "/Gamma 2.2>>]", Bent, false)
  check("[/CalGray<<" & D65 & "/Gamma 8 0 R>>]", Bent, false, ["2.2"])
  check("[/CalGray<<" & D65 & "/Gamma null>>]", Neutral, false)
  for gamma in [" 0", " -1", "/Two", "[2.2]", "(2)", " 1" & "0".repeat(40)]:
    check("[/CalGray<<" & D65 & "/Gamma" & gamma & ">>]", Neutral, true)

block gammaOfRgb:
  proc checkGamma(gamma, like: string, adjusted: bool) =
    let sound = space("[/CalRGB<<" & D65 & "/Gamma" & like & ">>]")
    doAssert not sound.adjusted
    check(
      "[/CalRGB<<" & D65 & gamma & ">>]",
      sound.value.screen,
      adjusted,
      ["[2 9 0 R 3]", "1.5"],
    )

  checkGamma("", "[1 1 1]", false)
  checkGamma("/Gamma null", "[1 1 1]", false)
  checkGamma("/Gamma 8 0 R", "[2 1.5 3]", false)
  for gamma in [" 2", "/Two", "[]", "[0 -1/Two]", "<<>>"]:
    checkGamma("/Gamma" & gamma, "[1 1 1]", true)
  # Each part by itself.
  checkGamma("/Gamma[2 1.5]", "[2 1.5 1]", true)
  checkGamma("/Gamma[2 0 3]", "[2 1 3]", true)
  checkGamma("/Gamma[-1 1.5 3]", "[1 1.5 3]", true)
  checkGamma("/Gamma[2/Two 3]", "[2 1 3]", true)
  checkGamma("/Gamma[2 1.5 1" & "0".repeat(40) & "]", "[2 1.5 1]", true)
  checkGamma("/Gamma[2 1.5 3 4]", "[2 1.5 3]", true)

block matrices:
  for matrix in ["", "/Matrix null", "/Matrix[1 0 0 0 1 0 0 0 1]"]:
    check("[/CalRGB<<" & D65 & matrix & ">>]", Pink, false)
  for matrix in [
    "[0.4 0.3 0.1 0.2 0.7 0.1 0 0.1]",
    "[0.4 0.3 0.1 0.2/Name 0.1 0 0.1 0.9]",
    "[0.4 0.3 0.1 0.2 0.7 0.1 0 0.1 1" & "0".repeat(40) & "]",
    "[]",
    " 5",
    "/Name",
  ]:
    check("[/CalRGB<<" & D65 & "/Matrix" & matrix & ">>]", Pink, true)
  let more = [Turned["/Matrix".len .. ^1].replace("0.7152", "9 0 R"), "0.7152"]
  check("[/CalRGB<<" & D65 & "/Matrix 8 0 R>>]", Green, false, more)
  check("[/CalRGB<<" & D65 & Turned.replace("]", " 5]") & ">>]", Green, true)

block ranges:
  const Default = -100.0 .. 100.0
  checkRanges("", Default, Default, false)
  checkRanges("/Range null", Default, Default, false)
  checkRanges("/Range[-20 30 5 90]", -20.0 .. 30.0, 5.0 .. 90.0, false)
  checkRanges("/Range 9 0 R", -128.0 .. 127.0, -128.0 .. 127.0, false)
  checkRanges("/Range[-20 30 5 90 7]", -20.0 .. 30.0, 5.0 .. 90.0, true)
  for range in ["[30 -20 90 5]", "[-20 30]", "[-20 30 5]", "[]", " 5", "/All"]:
    checkRanges("/Range" & range, Default, Default, true)
  # A pair of no use leaves the other one.
  checkRanges("/Range[30 -20 5 90]", Default, 5.0 .. 90.0, true)
  checkRanges("/Range[-20 30 5/High]", -20.0 .. 30.0, Default, true)
  checkRanges("/Range[-20 30 5 1" & "0".repeat(40) & "]", -20.0 .. 30.0, Default, true)

block limitsHold:
  # The numbers behind references count towards the limits like any other value.
  const Spec = "[/Lab<<" & D65 & "/Range 8 0 R>>]"
  let numbers = ["[-128 127" & " 0".repeat(300) & "]"]
  limited("maxResourceValues"):
    discard space(Spec, numbers, limits = PdfLimits(maxResourceValues: 250))
  limited("maxReferenceHops"):
    discard space(
      Spec, ["9 0 R", "10 0 R", "[0 1 0 1]"], limits = PdfLimits(maxReferenceHops: 2)
    )

block anythingWritten:
  # Whatever stands in the dictionary, a space comes of it.
  const Pieces = [
    "8 0 R", "9 0 R", "99 0 R", "null", "3", "-1", "0", "0.5", "(a)", "/Name", "<<>>",
    "[]", "[1 1 1]", "[1 2 3 4]", "[8 0 R 9 0 R 1]", "[0.9 1 0.8]", "true",
  ]
  var random = initRand(11)
  var sound = 0
  for _ in 1 .. 400:
    var dict = ""
    for key in ["WhitePoint", "Gamma", "Matrix", "Range"]:
      if random.rand(3) > 0:
        dict.add "/" & key & " " & random.sample(Pieces)
    let
      kind = random.sample(["CalGray", "CalRGB", "Lab"])
      more = newSeqWith(2, random.sample(Pieces))
      found = space("[/" & kind & "<<" & dict & ">>]", more)
    discard found.value.screen
    if not found.adjusted:
      inc sound
  doAssert sound in 10 .. 390, "one-sided: " & $sound
