## Checks how a colour space of a file is found by its name. Before the module existed,
## importing it failed.
##
## Guards, each removed alone, and the block that then failed: a device space before a resource
## of its name `deviceSpaces`; the word on a resource that names another one, through every way
## of `checkEachWay`: `deviceSpaces`; the word on a short name, alone and in an array:
## `shortNames`; a name without a resource, and the error's missing offset: `kindsAsBareNames`;
## an empty array, one that starts with no name, a value of another kind, an unknown kind:
## `nothingOfUse`; the names passed on the way: `loops`; the limit, and the first name that does
## not count: `hops`.

import std/[assertions, random, sequtils, strutils]
import nimPDFio/[limits, objects, parser, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/spaces
from nimPDFio/draw/resources import Resources, initResources
from nimPDFio/paint/color import csCmyk, csGray, csRgb, kind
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
  check("/S0", "/S0/S1/S1[/Lab<<>>]", "unsupported Lab")

block shortNames:
  for (name, expected) in {"/G": "gray", "/RGB": "rgb", "/CMYK": "cmyk"}:
    checkEachWay(name, expected & ", adjusted")
    checkEachWay("[" & name & "]", expected & ", adjusted")
    check(name, name & " null", expected & ", adjusted")
    # As a resource, the name is one like any other.
    check(name, name & "/DeviceRGB", "rgb")
    check(name, name & "[/DeviceCMYK]", "cmyk")
    check(name, name & "[/Lab<<>>]", "unsupported Lab")

block kindsNotRead:
  for kind in [
    "CalGray", "CalRGB", "Lab", "Indexed", "Separation", "DeviceN", "Pattern"
  ]:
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
  # One budget for the page: each array read again counts again.
  let file = pageFile(
    [""],
    resources = "<</ColorSpace<</S0 8 0 R>>>>",
    more = ["[/DeviceRGB" & " 0".repeat(100) & "]"],
  )
  var r = openPdf(file, PdfLimits(maxResourceValues: 250))
  let page = r.page(r.readPages, 0)
  var res = initResources(page.resources)
  for i in 1 .. 2:
    doAssert res.readSpace(r, parsed("/S0")).value.kind == csRgb
  limited("maxResourceValues"):
    discard res.readSpace(r, parsed("/S0"))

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
