## Checks how a colour space of a file is found by its name. Before the module existed,
## importing it failed.
##
## Guards, each removed alone, and the block that then failed: a device space before a resource
## of its name `deviceSpaces`; the word on a resource that names another one, through every way
## of `checkEachWay`: `deviceSpaces`; the word on a short name, alone and in an array:
## `shortNames`; a name without a resource, and the error's missing offset: `kindsAsBareNames`;
## an empty array, one that starts with no name, a value of another kind, an unknown kind:
## `nothingOfUse`; the names passed on the way: `loops`; the limit, and the first name that does
## not count: `hops`. Of a colour profile: a stream and nothing else, and an array that ends
## after the name: `profileOfNoUse`; an alternate of a kind that can stand in: `profileOfNoUse`;
## `/N` behind a reference, and the word that the space is approximated: `profileParts`.

import std/[assertions, random, sequtils, strutils]
import nimPDFio/[limits, objects, parser, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/spaces
from nimPDFio/draw/resources import Resources, initResources
from nimPDFio/paint/color import csCmyk, csGray, csRgb, initialValue, kind
import ./fuzz/fdrawpage

proc parsed(text: string): PdfObject =
  var pos = 0
  result = parseObject(text.toOpenArrayByte(0, text.high), pos)

proc space(
    spec, entries: string, more: openArray[string] = [], limits = PdfLimits()
): Space =
  ## The space that `spec` stands for on a page with these entries in `/ColorSpace`. The
  ## objects of `more` have the numbers from 8 on.
  let file =
    pageFile([""], resources = "<</ColorSpace<<" & entries & ">>>>", more = more)
  var r = openPdf(file, limits)
  let page = r.page(r.readPages, 0)
  var res = initResources(page.resources)
  result = res.readSpace(r, parsed(spec))

proc told(
    spec, entries: string, more: openArray[string] = [], limits = PdfLimits()
): string =
  ## The kind that was found, or how the search ended.
  try:
    let found = space(spec, entries, more, limits)
    result =
      case found.value.kind
      of csGray: "gray"
      of csRgb: "rgb"
      of csCmyk: "cmyk"
      else: "another kind"
    if found.adjusted:
      result.add ", adjusted"
  except PdfUnsupportedError as error:
    result = "unsupported " & error.feature
  except PdfSyntaxError as error:
    doAssert error.offset == -1, "no place in the file is known"
    result = "syntax: " & error.msg
  except PdfLimitError as error:
    result = "limit " & error.limit

proc check(
    spec, entries, expected: string, more: openArray[string] = [], limits = PdfLimits()
) =
  let got = told(spec, entries, more, limits)
  doAssert got == expected, spec & " with " & entries & " gave " & got

proc checkEachWay(value, expected: string, more: openArray[string] = []) =
  ## The value where a page can hold it: given as it is, behind a reference, as a resource
  ## and as a resource behind a reference. `more` keeps its numbers.
  let
    all = @more & @[value]
    behind = $(FirstMore + more.len) & " 0 R"
  check(value, "", expected, all)
  check(behind, "", expected, all)
  check("/S0", "/S0 " & value, expected, all)
  check("/S0", "/S0 " & behind, expected, all)
  if "unsupported" notin expected and "syntax" notin expected:
    let adjusted = expected.replace(", adjusted") & ", adjusted"
    check("/S1", "/S1/S0/S0 " & value, adjusted, all)
    check("/S1", "/S1/S0/S0 " & behind, adjusted, all)
  else:
    check("/S1", "/S1/S0/S0 " & behind, expected, all)

block deviceSpaces:
  for (name, expected) in {"Gray": "gray", "RGB": "rgb", "CMYK": "cmyk"}:
    let device = "/Device" & name
    checkEachWay(device, expected)
    checkEachWay("[" & device & "]", expected)
    checkEachWay("[" & device & " 5]", expected)
    checkEachWay("[8 0 R]", expected, [device])
    # A resource cannot take the name of a device space.
    check(device, device & "[/Lab<<>>]", expected)
    check("/S0", "/S0" & device & device & "[/Lab<<>>]", expected)

block aliases:
  check("/S0", "/S0/S1/S1/DeviceRGB", "rgb, adjusted")
  check("/S0", "/S0/S1/S1/S2/S2[/DeviceCMYK]", "cmyk, adjusted")
  check("/S0", "/S0 8 0 R/S1 9 0 R", "gray, adjusted", ["/S1", "/DeviceGray"])
  check("/S0", "/S0/S1/S1[/Indexed 5]", "unsupported Indexed")

block shortNames:
  for (name, expected) in {"/G": "gray", "/RGB": "rgb", "/CMYK": "cmyk"}:
    checkEachWay(name, expected & ", adjusted")
    checkEachWay("[" & name & "]", expected & ", adjusted")
    check(name, name & " null", expected & ", adjusted")
    # As a resource, the name is one like any other.
    check(name, name & "/DeviceRGB", "rgb")
    check(name, name & "[/DeviceCMYK]", "cmyk")
    check(name, name & "[/Indexed 5]", "unsupported Indexed")

block kindsNotRead:
  for kind in ["Indexed", "Separation", "DeviceN", "Pattern"]:
    checkEachWay("[/" & kind & " 5]", "unsupported " & kind)
  # Only a pattern needs nothing but its name, which no resource can take.
  checkEachWay("/Pattern", "unsupported Pattern")
  check("/Pattern", "/Pattern/DeviceRGB", "unsupported Pattern")

block kindsAsBareNames:
  for kind in [
    "CalGray", "CalRGB", "Lab", "Indexed", "CalCMYK", "ICCBased", "Separation",
    "DeviceN",
  ]:
    checkEachWay("/" & kind, "syntax: PDF has no colour space /" & kind)
    check("/" & kind, "/" & kind & "/DeviceRGB", "rgb")

block nothingOfUse:
  const
    NoSpace = "syntax: PDF colour space is neither a name nor an array"
    NoKind = "syntax: PDF colour space is an array that starts with no name"
  check("/S0", "", "syntax: PDF has no colour space /S0")
  check("/S0", "/S0 null", "syntax: PDF has no colour space /S0")
  check("/S0", "/S0/S1", "syntax: PDF has no colour space /S1")
  check("/", "", "syntax: PDF has no colour space /")
  for value in ["7", "7.5", "true", "(DeviceRGB)", "<</N 3>>"]:
    checkEachWay(value, NoSpace)
    checkEachWay("[" & value & "]", NoKind)
  check("null", "", NoSpace)
  checkEachWay("[]", NoKind)
  checkEachWay("[[/DeviceRGB]]", NoKind)
  checkEachWay("[null/DeviceRGB]", NoKind)
  checkEachWay("[/S9/DeviceRGB]", "syntax: PDF has no colour space of the kind /S9")
  # A reference to an object that the file lacks.
  check("99 0 R", "", NoSpace)
  check("/S0", "/S0 99 0 R", NoSpace)
  check("/G", "/G 99 0 R", NoSpace)
  check("/S0", "/S0[99 0 R]", NoKind)

block loops:
  const Itself = " refers back to itself"
  check("/S0", "/S0/S0", "syntax: PDF colour space /S0" & Itself)
  check("/G", "/G/G", "syntax: PDF colour space /G" & Itself)
  check("/S0", "/S0/S1/S1/S0", "syntax: PDF colour space /S0" & Itself)
  check("/S0", "/S0/S1/S1/S2/S2/S1", "syntax: PDF colour space /S1" & Itself)
  check("/S0", "/S0 8 0 R", "syntax: PDF colour space /S0" & Itself, ["/S0"])
  # Whatever the limit is.
  let far = PdfLimits(maxReferenceHops: 1_000_000)
  check("/S0", "/S0/S1/S1/S0", "syntax: PDF colour space /S0" & Itself, limits = far)
  for (entries, objects) in {"/S0 8 0 R": @["8 0 R"], "/S0 8 0 R": @["9 0 R", "8 0 R"]}:
    check(
      "/S0", entries, "syntax: PDF colour space is neither a name nor an array",
      objects, far,
    )

block hops:
  func chain(names: int): string =
    ## `/S1` leads to the device space through this many names.
    for i in 1 ..< names:
      result.add "/S" & $i & "/S" & $(i + 1)
    result.add "/S" & $names & "/DeviceRGB"

  check("/S1", chain(33), "rgb, adjusted")
  check("/S1", chain(34), "limit maxReferenceHops")
  check("/S1", chain(1), "rgb", limits = PdfLimits(maxReferenceHops: 1))
  check("/S1", chain(2), "rgb, adjusted", limits = PdfLimits(maxReferenceHops: 1))
  check(
    "/S1", chain(3), "limit maxReferenceHops", limits = PdfLimits(maxReferenceHops: 1)
  )
  let objects = ["9 0 R", "10 0 R", "/DeviceRGB"]
  check("/S0", "/S0 8 0 R", "rgb", objects, PdfLimits(maxReferenceHops: 3))
  check(
    "/S0",
    "/S0 8 0 R",
    "limit maxReferenceHops",
    objects,
    PdfLimits(maxReferenceHops: 2),
  )

block valuesRead:
  # One budget for the page: each array read counts, and one that is kept does not again.
  let long = "[/DeviceRGB" & " 0".repeat(100) & "]"
  let file = pageFile(
    [""],
    resources = "<</ColorSpace<</S0 8 0 R/S1 9 0 R/S2 10 0 R>>>>",
    more = [long, long, long],
  )
  var r = openPdf(file, PdfLimits(maxResourceValues: 250))
  let page = r.page(r.readPages, 0)
  var res = initResources(page.resources)
  for name in ["/S0", "/S0", "/S0", "/S1"]:
    doAssert res.readSpace(r, parsed(name)).value.kind == csRgb
  limited("maxResourceValues"):
    discard res.readSpace(r, parsed("/S2"))

func profile(entries: string, data = "rubbish"): string =
  "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

block profileParts:
  # Cs1 of a page whose profile, object 9, is rubbish with four parts.
  let four = space("/Cs1", "/Cs1[/ICCBased 9 0 R]", ["null", profile("/N 4")])
  doAssert four.value.kind == csCmyk and four.adjusted
  doAssert toSeq(0 .. 3).mapIt(four.value.initialValue(it)) == @[0.0, 0, 0, 1]
  for (parts, expected) in {"1": "gray", "3": "rgb", "4": "cmyk"}:
    let got = expected & ", adjusted"
    for entries in [
      "/N " & parts,
      "/N " & parts & ".0",
      "/N " & parts & "/Alternate/DeviceGray/Range[0 9]",
      "/N " & parts & "/Alternate[/Lab<<>>]",
      "/N " & parts & "/Alternate 8 0 R",
    ]:
      checkEachWay("[/ICCBased 8 0 R]", got, [profile(entries)])
    checkEachWay("[/ICCBased 8 0 R 5]", got, [profile("/N 9 0 R"), parts])
    checkEachWay("[/ICCBased 9 0 R]", got, [profile("/N " & parts, ""), "8 0 R"])

block profileAlternate:
  const NoParts = [
    "", "/N 0", "/N 2", "/N 5", "/N -1", "/N 3.5", "/N/Three", "/N(3)", "/N[3]",
    "/N null", "/N 99 0 R",
  ]
  for parts in NoParts:
    checkEachWay(
      "[/ICCBased 8 0 R]", "cmyk, adjusted", [profile(parts & "/Alternate/DeviceCMYK")]
    )
    doAssert told("[/ICCBased 8 0 R]", "", [profile(parts)]).startsWith("syntax")
  for (alternate, expected) in {
    "/DeviceGray": "gray",
    "[/DeviceRGB]": "rgb",
    "9 0 R": "cmyk",
    "/CMYK": "cmyk",
    "[/RGB 5]": "rgb",
    "/S8": "gray",
    "/S9": "gray",
  }:
    check(
      "/S0",
      "/S0[/ICCBased 8 0 R]/S8/DeviceGray/S9/S8",
      expected & ", adjusted",
      [profile("/Alternate " & alternate), "[/DeviceCMYK]"],
    )

block profileOfNoUse:
  const
    NoSpace = "syntax: PDF colour profile has no usable /N and no usable /Alternate"
    NoStream = "syntax: PDF colour space /ICCBased has no stream"
  for alternate in [
    "[/Indexed 5]", "/Pattern", "[/Pattern/DeviceRGB]", "/S0", "[/ICCBased 8 0 R]",
    "[/ICCBased 9 0 R]", "/S9",
  ]:
    check(
      "/S0",
      "/S0[/ICCBased 8 0 R]/S9[/Separation/Spot/DeviceCMYK<<>>]",
      NoSpace,
      [profile("/N 2/Alternate " & alternate), profile("/N 3")],
    )
  for alternate in ["/S7", "/S8", "99 0 R", "3", "<<>>", "[]", "8 0 R"]:
    let got = told(
      "/S0", "/S0[/ICCBased 8 0 R]/S8/S8", [profile("/N 2/Alternate " & alternate)]
    )
    doAssert got.startsWith("syntax"), alternate & " gave " & got
  checkEachWay("[/ICCBased]", NoStream)
  checkEachWay("[/ICCBased null]", NoStream)
  checkEachWay("[/ICCBased 99 0 R]", NoStream)
  checkEachWay("[/ICCBased<</N 3>>]", NoStream)
  checkEachWay("[/ICCBased 3]", NoStream)
  checkEachWay("[/ICCBased/DeviceRGB]", NoStream)
  checkEachWay("[/ICCBased 8 0 R]", NoStream, ["<</N 3/Alternate/DeviceRGB>>"])
  checkEachWay("[/ICCBased 8 0 R]", NoStream, ["8 0 R"])

block profileHops:
  let objects = [profile("/N 9 0 R"), "10 0 R", "11 0 R", "3"]
  let spec = "[/ICCBased 8 0 R]"
  check(spec, "", "rgb, adjusted", objects, PdfLimits(maxReferenceHops: 3))
  check(spec, "", "limit maxReferenceHops", objects, PdfLimits(maxReferenceHops: 2))

block anythingWritten:
  # Whatever the pieces, the search ends with a space or with one of the errors.
  const Pieces = [
    "/S0", "/S1", "/S2", "/G", "/CMYK", "/DeviceRGB", "/Pattern", "/ICCBased", "/Lab",
    "8 0 R", "9 0 R", "10 0 R", "99 0 R", "null", "3", "(a)", "<</N 3>>",
    "[/ICCBased 8 0 R]", "[/ICCBased 9 0 R]", "[/S0]", "[9 0 R 8 0 R]", "[]",
  ]
  var random = initRand(7)
  var found = 0
  for _ in 1 .. 400:
    let
      values = newSeqWith(3, random.sample(Pieces))
      alternate = random.sample(Pieces)
      stream =
        "<</N " & $random.rand(0 .. 4) & "/Alternate " & alternate &
        "/Length 0>>stream\n\nendstream"
      objects = [stream, random.sample(Pieces), random.sample(Pieces)]
      entries = "/S0 " & values[0] & "/S1 " & values[1] & "/S2 " & values[2]
    if not told("/S0", entries, objects).startsWith("syntax"):
      inc found
  doAssert found in 50 .. 350, "one-sided: " & $found
