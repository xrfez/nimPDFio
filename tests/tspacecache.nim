## Checks that a colour space is read once, however often it is chosen. Before spaces were
## kept, every choice read its object again, and `oneRead` failed.
##
## A space written in place is kept with the resources (`inPlace`, `finishedPages`,
## `crossedReaders`). One that a reference leads to is kept in the reader (`oneRead`).
## Resources used with another reader, or after a correction, are read anew
## (`crossedReaders`, `correctedAfterwards`, `correctedMeanwhile`), and so is their
## dictionary of colour spaces: `otherDictionary` failed for each way to it while that was
## kept for good. Without the look at the state in `choose`, `keptAcross` failed. While the
## table of the kept spaces kept its size, `sizes` failed. In place, past `maxCachedBytes`, keeping starts over (`ownGoes`, `noRoom`). Objects, object streams and
## spaces kept by reference share that budget (`oldestGoes`, `objectsMakeRoom`, `threeKinds`).

import
  std/[assertions, deques, importutils, options, random, sequtils, strutils, tables]
import nimPDFio/[limits, objects, parser, reader]
import nimPDFio/draw/spaces
import nimPDFio/paint/[color, functions, spacecache]
from nimPDFio/draw/resources import
  ColourSpace, Resources, ValueBudget, colourSpace, initResources
import ./fuzz/fdrawpage

privateAccess(PdfReader)
privateAccess(Resources)
privateAccess(ValueBudget)
privateAccess(SpaceCache)
privateAccess(typeof(SpaceCache().entries))

const
  D65 = "/WhitePoint[0.9505 1 1.089]"
  NoSpace = "syntax: PDF colour space is neither a name nor an array"

func fileOf(objects: openArray[string], leadsTo: openArray[int] = []): string =
  ## A file with these objects, numbered from 1. The entry of object `i + 1` leads to the
  ## object `leadsTo[i]`, and is free for a 0. Without `leadsTo` each leads to its own.
  result = "%PDF-1.4\n"
  var places = @[0]
  for i, body in objects:
    places.add result.len
    result.add $(i + 1) & " 0 obj\n" & body & "\nendobj\n"
  let table = result.len
  result.add "xref\n0 " & $places.len & "\n0000000000 65535 f \n"
  for i in 1 .. objects.len:
    let target =
      if leadsTo.len > 0:
        leadsTo[i - 1]
      else:
        i
    result.add align($places[target], 10, '0') &
      (if target == 0: " 00000 f \n" else: " 00000 n \n")
  result.add "trailer\n<</Size " & $places.len & "/Root 1 0 R>>\nstartxref\n" & $table &
    "\n%%EOF\n"

func profile(entries: string): string =
  "<<" & entries & "/Length 3>>stream\nabc\nendstream"

proc parsed(text: string): PdfObject =
  var pos = 0
  result = parseObject(text.toOpenArrayByte(0, text.high), pos)

proc resources(entries: string, budget = ValueBudget()): Resources =
  ## Those of a page or a form, with these colour spaces.
  initResources(parsed("<</ColorSpace<<" & entries & ">>>>").dictVal, budget)

proc told(res: var Resources, r: var PdfReader, spec: string): string =
  ## The space in words, or the error.
  try:
    let found = res.readSpace(r, parsed(spec))
    result = ($found.value.kind).substr(2).toLowerAscii()
    if found.adjusted:
      result.add ", adjusted"
  except PdfUnsupportedError as error:
    doAssert error.msg == "unsupported PDF feature: " & error.feature
    result = "unsupported " & error.feature
  except PdfSyntaxError as error:
    doAssert error.offset == -1
    result = "syntax: " & error.msg
  except PdfLimitError as error:
    doAssert error.msg == "PDF limit exceeded: " & error.limit
    result = "limit " & error.limit

proc blind(r: var PdfReader) =
  ## Takes the file away. From here on only a kept space can answer.
  r.data = ""
  r.kept.clear()

proc held(r: PdfReader): int =
  r.keptBytes + r.containerBytes + r.spaces.bytes

block oneRead:
  const Times = 10_000
  let budget = ValueBudget()
  var
    r = openPdf(fileOf(["[/CalGray<<" & D65 & ">>]"]))
    page = resources("/Cs1 1 0 R/Cs2 1 0 R", budget)
    form = resources("/Cs1 1 0 R/Cs2 1 0 R", budget)
  doAssert page.told(r, "/Cs1") == "calgray"
  let once = budget.valuesRead
  doAssert once > 0
  for _ in 1 .. Times:
    for name in ["/Cs1", "/Cs2"]:
      doAssert page.told(r, name) == "calgray"
      doAssert form.told(r, name) == "calgray"
  doAssert budget.valuesRead == once, "read " & $(budget.valuesRead div once) & " times"
  # Given as a reference, too, and without the file.
  r.blind()
  doAssert page.told(r, "1 0 R") == "calgray"
  doAssert r.spaces.order.len == 1

block inPlace:
  # Kept for the resources it stands in, and not for others with the same name.
  var
    r = openPdf(fileOf([profile("/N 4")]))
    page = resources("/Cs1[/ICCBased 1 0 R]")
    form = resources("/Cs1[/CalGray<<" & D65 & ">>]")
    copied = resources("")
  for _ in 1 .. 2:
    doAssert page.told(r, "/Cs1") == "cmyk, adjusted"
    doAssert form.told(r, "/Cs1") == "calgray"
    copied = page
    r.blind()
  doAssert copied.told(r, "/Cs1") == "cmyk, adjusted"
  # An array that a caller hands over stands nowhere.
  doAssert copied.told(r, "[/DeviceGray]") == "gray"
  doAssert r.spaces.order.len == 0

block namesOfOtherResources:
  # What a reference leads to can use a name, which each resource dictionary explains in
  # its own way.
  const Behind = ["/Own", "[/ICCBased 3 0 R]", profile("/N 2/Alternate/Own"), "/G"]
  for (spec, rgb, cmyk, none) in [
    ("1 0 R", "rgb", "cmyk", "syntax: PDF has no colour space /Own"),
    ("2 0 R", "rgb, adjusted", "cmyk, adjusted", "syntax: PDF has no colour space /Own"),
    ("4 0 R", "rgb", "cmyk", "gray, adjusted"),
  ]:
    for order in [[0, 1, 2], [2, 1, 0], [1, 2, 0]]:
      var
        r = openPdf(fileOf(Behind))
        all = [
          resources("/Own/DeviceRGB/G/DeviceRGB/Cs1 " & spec),
          resources("/Own[/DeviceCMYK]/G/DeviceCMYK/Cs1 " & spec),
          resources("/Cs1 " & spec),
        ]
      for pass in 1 .. 2:
        for i in order:
          for chosen in [spec, "/Cs1"]:
            let
              got = all[i].told(r, chosen)
              # From /Cs1 the name behind the reference is a second one.
              second = chosen == "/Cs1" and i < 2 and spec != "2 0 R"
              expected = [rgb, cmyk, none][i] & (if second: ", adjusted" else: "")
            doAssert got == expected, spec & " as " & chosen & " gave " & got
        r.blind()

block aliases:
  # The word on a name for a name belongs to the choice and not to the space.
  for order in [["/S0", "/S1"], ["/S1", "/S0"]]:
    let budget = ValueBudget()
    var
      r = openPdf(fileOf(["[/DeviceRGB]"]))
      res = resources("/S0 1 0 R/S1/S0", budget)
    for pass in 1 .. 2:
      for name in order:
        doAssert res.told(r, name) == (if name == "/S0": "rgb" else: "rgb, adjusted")
      doAssert res.told(r, "1 0 R") == "rgb"
      r.blind()
    doAssert budget.valuesRead == 2

block refusals:
  const Entries =
    "/Lost 9 0 R/Number 1 0 R/Kind 2 0 R/Here[/Indexed]/Pattern1 3 0 R/Far 4 0 R" &
    "/Self/Self/Round 8 0 R/A/B/B/C/C/A"
  var
    r = openPdf(
      fileOf(
        ["7", "[/Indexed 5]", "/Pattern", "5 0 R", "6 0 R", "7 0 R", "null", "8 0 R"]
      ),
      PdfLimits(maxReferenceHops: 3),
    )
    res = resources(Entries)
  const Expected = {
    "/Lost": NoSpace,
    "/Number": NoSpace,
    "/Kind": "syntax: PDF colour space /Indexed has fewer than four entries",
    "/Here": "syntax: PDF colour space /Indexed has fewer than four entries",
    "/Pattern1": "unsupported Pattern",
    "/Far": "limit maxReferenceHops",
    "/Self": "syntax: PDF colour space /Self refers back to itself",
    "/Round": NoSpace,
    "/A": "syntax: PDF colour space /A refers back to itself",
    "/None": "syntax: PDF has no colour space /None",
  }
  for (name, expected) in Expected:
    doAssert res.told(r, name) == expected, name & " gave " & res.told(r, name)
  let notes = r.notes
  doAssert notes == @[PdfNote(what: nkObjectUnreadable, num: 8)]
  r.blind()
  for _ in 1 .. 1000:
    for (name, expected) in Expected:
      doAssert res.told(r, name) == expected, name & " changed"
  doAssert r.notes == notes
  # A caller can do with the error as it likes.
  for _ in 1 .. 2:
    try:
      discard res.readSpace(r, parsed("/Pattern1"))
      doAssert false
    except PdfUnsupportedError as error:
      doAssert error.feature == "Pattern"
      error.feature = "changed"
      error.msg = "changed"

block budgetOfOnePage:
  # That a page has read too much says nothing about the space.
  var
    r = openPdf(
      fileOf(["[/DeviceRGB" & " 0".repeat(100) & "]"]),
      PdfLimits(maxResourceValues: 150),
    )
    page = resources("/S0 1 0 R/S1[/ICCBased 1 0 R]")
    next = resources("/S0 1 0 R")
  discard page.told(r, "/S1")
  doAssert page.told(r, "/S0") == "limit maxResourceValues"
  doAssert next.told(r, "/S0") == "rgb"
  # Kept now, it costs the first page nothing.
  doAssert page.told(r, "/S0") == "rgb"

block correctedAfterwards:
  # Object 1 is missing in the table until object 2 turns out to stand elsewhere.
  var
    r = openPdf(fileOf(["/DeviceRGB", "5"], leadsTo = [0, 1]))
    res = resources("/Behind 1 0 R/Here[1 0 R]")
  for _ in 1 .. 2:
    doAssert res.told(r, "/Behind") == NoSpace
    doAssert res.told(r, "/Here").startsWith("syntax")
  doAssert r.load(PdfRef(num: 2)) == toPdf(5)
  for _ in 1 .. 2:
    doAssert res.told(r, "/Behind") == "rgb"
    doAssert res.told(r, "/Here") == "rgb"
  # Resources met from now on are not taken for those met before.
  var later = resources("/Here[/DeviceGray]")
  doAssert later.told(r, "/Here") == "gray"
  r.blind()
  doAssert res.told(r, "/Behind") == "rgb" and res.told(r, "/Here") == "rgb"

block correctedMeanwhile:
  # The white point is missing when it is asked for, and the gamma brings it to life.
  const Space = "[/CalGray<</WhitePoint 1 0 R/Gamma 2 0 R>>]"
  for entry in ["3 0 R", Space]:
    var
      r = openPdf(fileOf(["[0.9505 1 1.089]", "2.2", Space], leadsTo = [0, 1, 3]))
      res = resources("/Cs1 " & entry)
    doAssert res.told(r, "/Cs1") == "calgray, adjusted"
    for _ in 1 .. 2:
      doAssert res.told(r, "/Cs1") == "calgray", entry & " was kept out of date"
      r.blind()

block keptAcross:
  # The number of parts is missing when it is asked for. The name behind /Alternate is
  # looked up after the correction, with which these resources start over.
  var
    r = openPdf(
      fileOf([profile("/N 2 0 R/Alternate 3 0 R"), "4", "/Own"], leadsTo = [1, 0, 2])
    )
    res = resources("/Cs1[/ICCBased 1 0 R]/Own/DeviceRGB")
  doAssert res.told(r, "/Cs1") == "rgb, adjusted"
  for _ in 1 .. 2:
    doAssert res.told(r, "/Cs1") == "cmyk, adjusted", "kept out of date"

block otherDictionary:
  # The dictionary of the names can stand under a reference, too. `ways` leads to it by a
  # name, by an array that uses a name, and by the operator `cs`.
  func file(space: string): string =
    fileOf(["<</Cs1/" & space & ">>", profile("/Alternate/Cs1"), "5"])

  proc ways(): array[3, Resources] =
    for res in result.mitems:
      res = initResources(parsed("<</ColorSpace 1 0 R>>").dictVal)

  proc check(
      all: var array[3, Resources],
      r: var PdfReader,
      space: string,
      byOperator: ColourSpace,
  ) =
    doAssert all[0].told(r, "/Cs1") == space
    doAssert all[1].told(r, "[/ICCBased 2 0 R]").replace(", adjusted", "") == space
    doAssert all[2].colourSpace(r, "Cs1") == byOperator

  block otherFile:
    var
      a = openPdf(file("DeviceRGB"))
      b = openPdf(file("DeviceCMYK"))
      res = ways()
    for _ in 1 .. 2:
      res.check(a, "rgb", ColourSpace.csRgb)
      res.check(b, "cmyk", ColourSpace.csCmyk)
  block corrected:
    var
      r = openPdf(
        fileOf(["<</Cs1/DeviceRGB>>", profile("/Alternate/Cs1"), "5"], [0, 2, 1])
      )
      res = ways()
    for _ in 1 .. 2:
      res.check(r, "syntax: PDF has no colour space /Cs1", ColourSpace.csUnknown)
    doAssert r.load(PdfRef(num: 3)) == toPdf(5)
    for _ in 1 .. 2:
      res.check(r, "rgb", ColourSpace.csRgb)

proc shades(count: int): ColorSpace =
  initIndexed(DeviceGray, count - 1, newSeq[byte](count))

proc keptAs(space: ColorSpace): KeptSpace =
  result = KeptSpace(model: new(ColorSpace))
  result.model[] = space

block sizes:
  # Whatever a space holds is counted: palettes, names and the tables of functions.
  func noObject(at: PdfRef): PdfObject {.raises: [PdfError].} =
    toPdf()

  const Samples = 100_000
  var table =
    parsed("<</FunctionType 0/Domain[0 1]/Range[0 1]/BitsPerSample 8>>").dictVal
  table["Size"] = toPdf(@[toPdf(Samples)])
  let
    tint = parseFunction(toPdf(table, "x".repeat(Samples)), noObject)
    plain = cost(keptAs(DeviceGray))
  doAssert cost(keptAs(shades(256))) == plain + 256 * sizeof(Rgb)
  let ink = "ink".repeat(1000)
  doAssert cost(keptAs(initTintSpace(@[ink], DeviceGray, tint))) >=
    plain + Samples + ink.len
  # What is allocated beside the spaces is counted, too.
  var
    r = openPdf(fileOf(newSeqWith(200, "/DeviceRGB")))
    names = resources("")
  for i in 1 .. 200:
    discard names.told(r, $i & " 0 R")
    let slots = r.spaces.entries.data.len * sizeof(r.spaces.entries.data[0])
    doAssert r.spaces.bytes >= slots + 2 * i * sizeof(SpacePlace), $i
  # Their memory goes with them, before the last one does.
  let one = r.spaces.bytes div 200
  for left in countdown(199, 0):
    r.spaces.dropOldest(left * one)
    let slots = r.spaces.entries.data.len * sizeof(r.spaces.entries.data[0])
    doAssert r.spaces.order.len == left
    doAssert r.spaces.bytes >= slots, $left & " spaces left " & $slots & " bytes"
    for num in 1'i32 .. 200:
      doAssert r.spaces.find(PdfRef(num: num)).isSome == (num > 200 - left)
  doAssert r.spaces.bytes == 0 and r.spaces.entries.data.len == 0

block oldestGoes:
  const Count = 40
  let
    one = cost(keptAs(DeviceRgb))
    limits = PdfLimits(maxCachedBytes: 10 * one + one div 2)
    budget = ValueBudget()
  var
    r = openPdf(fileOf(newSeqWith(Count, "[/DeviceRGB]")), limits)
    res = resources("", budget)
  for num in 1 .. Count:
    doAssert res.told(r, $num & " 0 R") == "rgb"
    doAssert r.held <= limits.maxCachedBytes
  let read = budget.valuesRead
  for num in countdown(Count, Count - 9):
    doAssert res.told(r, $num & " 0 R") == "rgb"
  doAssert budget.valuesRead == read, "a new one went before an old one"
  doAssert res.told(r, $(Count - 10) & " 0 R") == "rgb"
  doAssert budget.valuesRead > read, "more was kept than there is room for"
  # Objects and spaces share the room.
  for num in 1'i32 .. Count:
    discard r.load(PdfRef(num: num))
    doAssert r.held <= limits.maxCachedBytes, "objects took room twice"
  # A palette that fills most of the room, and one that is larger.
  r.keepSpace(PdfRef(num: 99), keptAs(shades(200)))
  doAssert r.held <= limits.maxCachedBytes
  let before = r.spaces.bytes
  var huge = keptAs(DeviceGray)
  huge.model[] = initTintSpace(
    @["x".repeat(limits.maxCachedBytes)],
    DeviceGray,
    parseFunction(
      parsed("<</FunctionType 2/Domain[0 1]/N 1>>"),
      proc(at: PdfRef): PdfObject {.raises: [PdfError].} =
        toPdf(),
    ),
  )
  r.keepSpace(PdfRef(num: 100), huge)
  doAssert r.spaces.bytes == before

block objectsMakeRoom:
  # A large object pushes spaces out, rather than going unkept for good.
  let text = "x".repeat(20_000)
  var
    r = openPdf(
      fileOf(@["(" & text & ")"] & newSeqWith(30, "/DeviceRGB")),
      PdfLimits(maxCachedBytes: 24_000),
    )
    res = resources("")
  for num in 2 .. 31:
    discard res.told(r, $num & " 0 R")
  doAssert r.spaces.bytes > 10_000
  doAssert r.load(PdfRef(num: 1)).strVal == text
  doAssert r.kept.len == 1 and r.held <= 24_000
  doAssert res.told(r, "31 0 R") == "rgb"

block noRoom:
  for cap in [0, 1, -1, low(int)]:
    var
      r = openPdf(fileOf(["[/DeviceRGB]", "7"]), PdfLimits(maxCachedBytes: cap))
      res = resources("/S0 1 0 R/S1 2 0 R/S2[/DeviceGray]")
    for _ in 1 .. 3:
      doAssert res.told(r, "/S0") == "rgb"
      doAssert res.told(r, "/S1") == NoSpace
      doAssert res.told(r, "/S2") == "gray"
    doAssert r.spaces.order.len == 0
    doAssert res.ownBytes == 0

block twoReaders:
  var
    first = openPdf(fileOf(["/DeviceRGB"]))
    second = openPdf(fileOf(["/DeviceGray"]))
    ofFirst = resources("/S0 1 0 R/S1[/DeviceRGB]")
    ofSecond = resources("/S0 1 0 R/S1[/DeviceGray]")
  for _ in 1 .. 2:
    for name in ["/S0", "/S1"]:
      doAssert ofFirst.told(first, name) == "rgb"
      doAssert ofSecond.told(second, name) == "gray"

block crossedReaders:
  # The 15 calls of a resources value used with another reader. Before the spaces written
  # in place were kept with the resources, the first on the second reader gave cmyk.
  block crossed:
    var
      a = openPdf(fileOf(["null"]))
      b = openPdf(fileOf(["null"]))
      ofA = resources("/Cs1[/DeviceRGB]")
      ofB = resources("/Cs1[/DeviceCMYK]")
    discard ofA.told(a, "/Cs1")
    discard ofB.told(b, "/Cs1")
    doAssert ofA.told(b, "/Cs1") == "rgb", "A: crossed, in place"
    doAssert ofB.told(a, "/Cs1") == "cmyk", "A: crossed back"
  block reopened:
    let file = fileOf(["null"])
    var res = resources("/Cs1[/CalGray<<" & D65 & ">>]")
    block:
      var first = openPdf(file)
      discard res.told(first, "/Cs1")
    var
      second = openPdf(file)
      other = resources("/Cs1/DeviceRGB")
    discard other.told(second, "/Cs1")
    doAssert res.told(second, "/Cs1") == "calgray", "B: reader gone, file reopened"
  block copied:
    var
      a = openPdf(fileOf(["null"]))
      b = openPdf(fileOf(["null"]))
      page = resources("/Cs1[/DeviceRGB]/Cs2[/DeviceGray]")
      other = resources("/Cs1[/DeviceCMYK]/Cs2[/DeviceCMYK]")
    discard page.told(a, "/Cs1")
    var copy = page
    discard other.told(b, "/Cs1")
    discard other.told(b, "/Cs2")
    doAssert copy.told(b, "/Cs1") == "rgb", "C: copy with the other reader"
    doAssert copy.told(b, "/Cs2") == "gray", "C: copy, a name chosen after the copy"
    doAssert page.told(a, "/Cs2") == "gray", "C: original afterwards"
  block byReference:
    var
      a = openPdf(fileOf(["/DeviceRGB"]))
      b = openPdf(fileOf(["/DeviceGray"]))
      res = resources("/S 1 0 R")
    doAssert res.told(a, "/S") == "rgb", "D: by reference, reader a"
    doAssert res.told(b, "/S") == "gray", "D: by reference, reader b"
    doAssert res.told(a, "/S") == "rgb", "D: by reference, reader a again"
  block oneCorrected:
    let file =
      fileOf(["<</N 3/Length 3>>stream\nabc\nendstream", "5"], leadsTo = [0, 1])
    var
      a = openPdf(file)
      b = openPdf(file)
      res = resources("/Here[/ICCBased 1 0 R]/Behind 1 0 R")
    doAssert a.load(PdfRef(num: 2)) == toPdf(5)
    let afterA = [res.told(a, "/Here"), res.told(a, "/Behind")]
    var
      freshB = resources("/Here[/ICCBased 1 0 R]/Behind 1 0 R")
      b2 = openPdf(file)
    doAssert res.told(b, "/Here") == freshB.told(b2, "/Here"),
      "E: in place, uncorrected reader"
    doAssert res.told(b, "/Behind") == freshB.told(b2, "/Behind"),
      "E: by reference, uncorrected reader"
    doAssert res.told(a, "/Here") == afterA[0], "E: back with the corrected one"
    doAssert b.load(PdfRef(num: 2)) == toPdf(5)
    doAssert b2.load(PdfRef(num: 2)) == toPdf(5)
    var fresh2 = resources("/Here[/ICCBased 1 0 R]/Behind 1 0 R")
    doAssert res.told(b, "/Here") == fresh2.told(b2, "/Here"),
      "E: in place, corrected now"
  block otherFile:
    var
      a = openPdf(fileOf(["<</N 3/Length 3>>stream\nabc\nendstream"]))
      b = openPdf(fileOf(["<</N 4/Length 3>>stream\nabc\nendstream"]))
      res = resources("/In[/ICCBased 1 0 R]")
    doAssert res.told(a, "/In") == "rgb, adjusted",
      "F: in place with a reference, its file"
    doAssert res.told(b, "/In") == "cmyk, adjusted",
      "F: in place with a reference, other file"

block ownGoes:
  # In place, past maxCachedBytes the ones kept so far go. Before that, the second round
  # read nothing again.
  const Count = 40
  let
    one = cost(keptAs(DeviceRgb)) + 8
    budget = ValueBudget()
  var entries = ""
  for i in 1 .. Count:
    entries.add "/S" & $i & "[/ICCBased " & $i & " 0 R]"
  var
    r = openPdf(
      fileOf(newSeqWith(Count, profile("/N 3"))), PdfLimits(maxCachedBytes: 3 * one)
    )
    res = resources(entries, budget)
  for i in 1 .. Count:
    doAssert res.told(r, "/S" & $i) == "rgb, adjusted"
  let read = budget.valuesRead
  for i in 1 .. Count:
    doAssert res.told(r, "/S" & $i) == "rgb, adjusted"
  doAssert budget.valuesRead > read, "more was kept than there is room for"
  doAssert res.ownBytes <= r.limits.maxCachedBytes

block finishedPages:
  # A page that is done leaves nothing in the reader: the spaces written in place go with
  # its resources.
  var r = openPdf(fileOf(["null"]))
  for _ in 1 .. 64:
    var page = resources("/CSp/DeviceRGB/CSpg/DeviceGray")
    doAssert page.told(r, "/CSp") == "rgb"
    doAssert page.told(r, "/CSpg") == "gray"
  doAssert r.spaces.bytes == 0

proc row(kind: char, place, detail: int): string =
  result = $kind
  for value in [place, detail]:
    for shift in [24, 16, 8, 0]:
      result.add char(value shr shift and 0xFF)

proc streamOf(dict, data: string): string =
  "<<" & dict & "/Length " & $data.len & ">>\nstream\n" & data & "\nendstream"

proc packedFile(): string =
  ## Object 4 is `/DeviceRGB`. Object 5 lies in the object stream 3.
  const Table = 10
  var
    pdf = "%PDF-1.5\n"
    rows = newSeqWith(Table + 1, row('\0', 0, 0))
  for (num, body) in [
    (1, "<</Type/Catalog/Pages 2 0 R>>"),
    (2, "<</Type/Pages/Kids[6 0 R]/Count 1>>"),
    (6, "<</Type/Page/Parent 2 0 R/MediaBox[0 0 1 1]>>"),
    (4, "/DeviceRGB"),
    (3, streamOf("/Type/ObjStm/N 1/First 4", "5 0 null")),
  ]:
    rows[num] = row('\1', pdf.len, 0)
    pdf.add $num & " 0 obj\n" & body & "\nendobj\n"
  rows[5] = row('\2', 3, 0)
  let start = pdf.len
  pdf.add $Table & " 0 obj\n" &
    streamOf("/Type/XRef/W[1 4 4]/Size " & $(Table + 1) & "/Root 1 0 R", rows.join) &
    "\nendobj\nstartxref\n" & $start & "\n%%EOF\n"
  result = pdf

block threeKinds:
  # A referenced space, the objects and an object stream share maxCachedBytes. The stream
  # takes the room: a space already kept goes, and one read afterwards is not kept.
  let pdf = packedFile()
  var wide = openPdf(pdf)
  doAssert wide.load(PdfRef(num: 5)).kind == pkNull
  let streamBytes = wide.containerBytes
  var probe = resources("")
  doAssert probe.told(wide, "4 0 R") == "rgb"
  let
    spaceBytes = wide.spaces.bytes
    cap = max(streamBytes, spaceBytes)
  doAssert streamBytes > 0 and spaceBytes > 0
  doAssert streamBytes + spaceBytes > cap
  var full = openPdf(pdf, PdfLimits(maxCachedBytes: cap))
  doAssert full.load(PdfRef(num: 5)).kind == pkNull
  var page = resources("")
  doAssert page.told(full, "4 0 R") == "rgb"
  doAssert full.spaces.order.len == 0, "a space was kept beside a full object stream"
  doAssert full.held <= cap
  var spacesFirst = openPdf(pdf, PdfLimits(maxCachedBytes: cap))
  var early = resources("")
  doAssert early.told(spacesFirst, "4 0 R") == "rgb"
  doAssert spacesFirst.spaces.bytes > 0
  doAssert spacesFirst.load(PdfRef(num: 5)).kind == pkNull
  doAssert spacesFirst.containerBytes > 0
  doAssert spacesFirst.spaces.bytes == 0, "a stream left a space in the way"
  doAssert spacesFirst.held <= cap

block sameAsReadAnew:
  # Whatever was chosen before, and by whom, a choice gives what a fresh reader gives.
  const Pieces = [
    "/S0",
    "/S1",
    "/S2",
    "/G",
    "/CMYK",
    "/DeviceRGB",
    "/Pattern",
    "/Lab",
    "1 0 R",
    "2 0 R",
    "3 0 R",
    "99 0 R",
    "null",
    "3",
    "[/ICCBased 1 0 R]",
    "[/ICCBased 2 0 R]",
    "[/DeviceGray]",
    "[2 0 R]",
    "[]",
    "[/CalGray<<" & D65 & ">>]",
    "[/Lab 3 0 R]",
  ]
  var random = initRand(11)
  proc entries(random: var Rand): string =
    for name in ["/S0 ", "/S1 ", "/S2 ", "/G "]:
      result.add name & random.sample(Pieces)

  for _ in 1 .. 300:
    let
      alternate = random.sample(Pieces)
      file = fileOf(
        [
          profile("/N " & $random.rand(0 .. 4) & "/Alternate " & alternate),
          random.sample(Pieces),
          random.sample(Pieces),
        ]
      )
      all = [random.entries, random.entries]
      limits = PdfLimits(
        maxReferenceHops: 3, maxCachedBytes: random.sample([0, 9000, 1 shl 20])
      )
    var
      r = openPdf(file, limits)
      used = [resources(all[0]), resources(all[1])]
    for _ in 1 .. 25:
      let
        i = random.rand(0 .. 1)
        spec = random.sample(Pieces)
        got = used[i].told(r, spec)
      var
        fresh = openPdf(file, limits)
        own = resources(all[i])
      let expected = own.told(fresh, spec)
      doAssert got == expected, spec & " gave " & got & " instead of " & expected
      doAssert r.held <= limits.maxCachedBytes
      for note in fresh.notes:
        doAssert note in r.notes
