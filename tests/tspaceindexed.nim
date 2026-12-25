## Checks a palette (an Indexed colour space) as `readSpace` reads it, and what its table
## costs a page. Before `readSpace` read one, every block ended in "unsupported Indexed".
##
## Guards, each removed alone, and the block that then failed. The four entries, a base
## that is a palette or a pattern, asked before it is read, and a palette as an alternate
## space: `refused`; the short name: `repairs`; a base read as a part of its palette, so that
## a spot colour goes through its function: `bases`. The bytes of a table that count:
## `oneTableUnderMany`; the limit of a stream that was refused at it, and the question
## before anything is unpacked: `refusedAtItsLimit`; a stream as the table itself: `refused`.

import std/[assertions, importutils, strutils]
import nimDeflate/deflate
import nimPDFio/[limits, objects, parser, reader]
import nimPDFio/draw/spaces
from nimPDFio/draw/resources import Resources, ValueBudget, initResources
from nimPDFio/paint/color import Rgb, componentCount, csIndexed, kind, toRgb
from ./fuzz/fdocpages import fileOf
from ./fuzz/fdrawpage import limited

privateAccess(ValueBudget)

const
  Three = "<0A141E>" ## Three grays: 10, 20 and 30.
  Held = 3 * sizeof(Rgb) ## What a kept palette of three colours counts.

proc parsed(text: string): PdfObject =
  var pos = 0
  result = parseObject(text.toOpenArrayByte(0, text.high), pos)

func streamOf(dict, data: string): string =
  "<<" & dict & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

func packed(data: openArray[byte], cut = 0): string =
  ## A stream with this data, deflated, without the last `cut` bytes of that.
  let bytes = deflate(data)
  streamOf("/Filter/FlateDecode", substr(bytes.toOpenArrayChar(0, bytes.high - cut)))

proc resources(entries: string, budget = ValueBudget()): Resources =
  initResources(parsed("<</ColorSpace<<" & entries & ">>>>").dictVal, budget)

proc grays(s: Space, count: int): seq[int] =
  ## The red of the first `count` colours of a palette, in steps of 255.
  doAssert s.value.kind == csIndexed and s.value.componentCount == 1
  result = @[]
  for index in 0 ..< count:
    var color = Rgb()
    doAssert s.value.toRgb([float64(index)], color)
    result.add int(color.red * 255 + 0.5)

proc told(spec: string, objects: openArray[string] = [], entries = ""): string =
  ## The first four colours of the palette, or how reading it ended. The objects have the
  ## numbers from 1 on.
  var
    r = openPdf(fileOf(@objects & @["null"]))
    res = resources(entries)
  try:
    let found = res.readSpace(r, parsed(spec))
    result = found.grays(4).join(" ")
    if found.adjusted:
      result.add ", adjusted"
  except PdfUnsupportedError as error:
    result = "unsupported " & error.feature
  except PdfSyntaxError as error:
    result = "syntax: " & error.msg

block eachWay:
  # In place, behind a reference, as a resource and as a resource behind a reference; the
  # table a string or a stream. An index past the highest takes the last colour.
  for table in [Three, "1 0 R"]:
    let
      spec = "[/Indexed/DeviceGray 2 " & table & "]"
      objects = [streamOf("", "\x0A\x14\x1E"), spec]
    for (chosen, entries) in {
      spec: "", "2 0 R": "", "/S0": "/S0" & spec, "/S1": "/S1 2 0 R"
    }:
      doAssert told(chosen, objects, entries) == "10 20 30 30", chosen & " of " & table

block repairs:
  for (spec, expected) in {
    "[/Indexed/DeviceGray 1" & Three & "]": "10 20 20 20", # Bytes past the last colour.
    "[/Indexed/DeviceGray 9" & Three & "]": "10 20 30 0, adjusted", # Filled with zeros.
    "[/Indexed/DeviceGray/None" & Three & "]": "10 20 30 30, adjusted",
    "[/Indexed/DeviceGray 2.5" & Three & "]": "10 20 30 30, adjusted",
    "[/I/DeviceGray 2" & Three & "]": "10 20 30 30, adjusted",
    "[/Indexed/G 2" & Three & "]": "10 20 30 30, adjusted",
    "[/Indexed[/ICCBased 1 0 R]2" & Three & "]": "10 20 30 30, adjusted",
  }:
    let found = told(spec, [streamOf("/N 1", "")])
    doAssert found == expected, spec & ": " & found

block bases:
  # Any space that is read: behind a reference, a resource, calibrated, a spot colour. The
  # table's bytes are tints for the function, whatever the ink is called.
  const Darker = "<</FunctionType 2/Domain[0 1]/C0[0]/C1[0.5]/N 1>>"
  for (base, expected) in {
    "1 0 R": "0 128 255 255",
    "/Base": "0 128 255 255",
    "[/Separation/Spot/DeviceGray" & Darker & "]": "0 64 128 128",
    "[/Separation/None/DeviceGray" & Darker & "]": "0 64 128 128",
  }:
    let found =
      told("[/Indexed " & base & " 2<0080FF>]", ["/DeviceGray"], "/Base/DeviceGray")
    doAssert found == expected, base & ": " & found
  doAssert told("[/Indexed[/CalGray<</WhitePoint[1 1 1]>>]2<0080FF>]").startsWith("0 ")

block refused:
  const Start = "syntax: PDF colour space /Indexed "
  for (spec, expected) in {
    "[/Indexed/DeviceGray 2]": Start & "has fewer than four entries",
    "[/Indexed/DeviceGray 2 null]": Start & "is without a table",
    "[/Indexed/DeviceGray 2 7]": Start & "is without a table",
    "[/Indexed/DeviceGray 2 3 0 R]": Start & "is without a table",
    "[/Indexed/DeviceGray 2<>]": "syntax: Indexed PDF colour space without a colour",
    "[/Indexed/DeviceGray 2 1 0 R]": "syntax: Indexed PDF colour space without a colour",
    "[/Indexed[/Indexed/DeviceGray 0<00>]0<00>]": Start & "has /Indexed as its base",
    "[/Indexed/Pattern 0<00>]": Start & "has /Pattern as its base",
    "[/Indexed[/Pattern]0<00>]": Start & "has /Pattern as its base",
    # A palette that is its own base ends at once.
    "2 0 R": Start & "has /Indexed as its base",
    "[/Separation/Spot[/Indexed/DeviceGray 0<00>]<<>>]": "unsupported Indexed",
  }:
    let found = told(spec, [streamOf("", ""), "[/Indexed 2 0 R 0<00>]"])
    doAssert found == expected, spec & ": " & found
  # A stream as the entry itself: no file holds that, a caller can build it.
  var spec = parsed("[/Indexed/DeviceGray 2 null]")
  spec.arrayVal[3] = PdfObject(kind: pkStream)
  var
    r = openPdf(fileOf(["null"]))
    res = resources("")
    said = ""
  try:
    discard res.readSpace(r, spec)
  except PdfSyntaxError as error:
    said = error.msg
  doAssert said == "PDF colour space /Indexed expected a reference to its table", said

proc chosen(
    entries: string,
    names: openArray[string],
    objects: openArray[string],
    limits = PdfLimits(),
): int =
  ## What the page has counted towards `maxColourBytes` once it has chosen all names.
  let budget = ValueBudget()
  var
    r = openPdf(fileOf(objects), limits)
    res = resources(entries, budget)
  for name in names:
    discard res.readSpace(r, parsed(name))
  result = budget.colourBytes

block oneTableUnderMany:
  # Nothing remembers a table: under four spaces it is unpacked four times, and counts so.
  # A space that is chosen again is kept, and reads nothing.
  const Space = "[/Indexed/DeviceGray 2 1 0 R]"
  let
    objects = [packed(newSeq[byte](300)), Space]
    entries = "/S0" & Space & "/S1" & Space & "/S2 2 0 R/S3" & Space
    names = ["/S0", "/S1", "/S0", "/S2", "/S3", "/S2", "2 0 R"]
    needed = 4 * (300 + Held)
  doAssert chosen(entries, names, objects) == needed
  doAssert chosen(entries, names, objects, PdfLimits(maxColourBytes: needed)) == needed
  limited("maxColourBytes"):
    discard chosen(entries, names, objects, PdfLimits(maxColourBytes: needed - 1))
  # An array of the caller's is not kept, so that only its table counts, each time.
  doAssert chosen("", [Space, Space], objects) == 600
  # Packed or unpacked, whichever is more: 99 blanks unpack to nothing.
  let blank = streamOf("/Filter/ASCIIHexDecode", " ".repeat(99) & ">")
  try:
    discard chosen("", [Space], [blank])
    doAssert false, "an empty table was read"
  except PdfSyntaxError:
    discard
  limited("maxColourBytes"):
    discard chosen("", [Space], [blank], PdfLimits(maxColourBytes: 99))

block refusedAtItsLimit:
  # A table that passes the limit of one stream had unpacked to that much, which counts for
  # each space that names it. The page ends at `maxColourBytes`, and unpacks nothing more.
  const Entries =
    "/S0[/Indexed/DeviceGray 2 1 0 R]/S1[/Indexed/DeviceGray 2 1 0 R]" &
    "/S2[/Indexed/DeviceGray 2 1 0 R]/S3[/Indexed/DeviceGray 2 2 0 R]"
  let
    large = packed(newSeq[byte](2000))
    # Unpacking it leaves a note.
    cut = packed(newSeq[byte](2000), cut = 8)
    budget = ValueBudget()
  var
    r = openPdf(
      fileOf([large, cut]), PdfLimits(maxDecodedStreamBytes: 1000, maxColourBytes: 2500)
    )
    res = resources(Entries, budget)
  # A refusal is kept like a space: asked for again, nothing is unpacked or counted.
  for (name, counted) in {"/S0": 1000, "/S1": 2000, "/S0": 2000, "/S2": 3000}:
    limited("maxDecodedStreamBytes"):
      discard res.readSpace(r, parsed(name))
    doAssert budget.colourBytes == counted, name & " counted " & $budget.colourBytes
  limited("maxColourBytes"):
    discard res.readSpace(r, parsed("/S3"))
  doAssert r.notes.len == 0, "unpacked past the limit"
