## Runs alone: compares how the times of two sizes grow.
##
## Before the scan existed, importing it failed. Each guard was removed alone, and the
## case named for it failed.

import std/[assertions, strutils, times]
import nimPDFio/[limits, objects, repair, xref]

const Head = "%PDF-1.4\n"

func obj(num: int, body: string): string =
  $num & " 0 obj\n" & body & "\nendobj\n"

func stream(data: string, length = ""): string =
  let stated =
    if length.len > 0:
      length
    else:
      $data.len
  "<</Length " & stated & ">>\nstream\n" & data & "\nendstream"

const
  Catalog = "<</Type/Catalog>>"
  Embedded =
    Head & "1 0 obj\n(inner)\nendobj\n8 0 obj\n<</Length 1>>\nstream\nx\n" &
    "endstream\nendobj\n9 0 obj\n(inner)\nendobj\ntrailer\n<</Root 9 0 R>>\n%%EOF\n"

proc places(pdf: string, limits = PdfLimits()): seq[(int, int)] =
  ## The numbers and positions of the objects that the scan finds.
  let table = rebuildXref(pdf, limits)
  for entry in table.entries:
    doAssert entry.inUse
    result.add (int(entry.num), table.base + int(entry.offset))

template finds(pdf: string, wanted: varargs[(int, string)]) =
  ## The scan finds these objects and no other, each where the text last stands.
  block:
    var expected: seq[(int, int)] = @[]
    for (num, text) in wanted:
      doAssert pdf.rfind(text) >= 0, text
      expected.add (num, pdf.rfind(text))
    let found = places(pdf)
    doAssert found == expected, $found & " instead of " & $expected

block headersInTheOrderOfTheFile:
  let pdf =
    Head & obj(7, "(a)") & obj(2, "[1 2]") & "3 5 obj 1 endobj 4 0 obj<<>>endobj"
  finds(pdf, (2, "2 0 obj"), (3, "3 5 obj"), (4, "4 0 obj"), (7, "7 0 obj"))
  doAssert rebuildXref(pdf).entryOf(3).gen == 5
  # A header can be broken by lines and comments.
  finds(Head & "1 % one\n0\r\nobj (a) endobj", (1, "1 % one"))

block lastOfANumberWins:
  let pdf = Head & obj(1, "(old)") & obj(2, "(two)") & "1 3 obj\n(new)\nendobj\n"
  finds(pdf, (1, "1 3 obj"), (2, "2 0 obj"))
  doAssert rebuildXref(pdf).superseded == @[int64(Head.len)]

block headersThatDoNotCount:
  let real = obj(1, "(one)")
  # In strings, comments, names and streams, also when the word endobj stands there.
  for body in [
    "(1 0 obj)",
    "[(\n1 0 obj\n(x)\nendobj\n) 5]",
    "<</A(\\) 1 0 obj)/B(1 0 obj)>>",
    "% 1 0 obj\n5",
    "<</A 1 % 0 obj endobj\n>>",
    "[(endobj 1 0 obj (a) endobj)]",
    stream("\n1 0 obj\n(x)\nendobj\n"),
    stream(Embedded),
    stream("1 0 obj (a)", "99999"),
    stream("a stream 1 0 obj (a)", "99999"),
  ]:
    finds(Head & real & obj(2, body), (1, "1 0 obj\n(one)"), (2, "2 0 obj"))
  finds(Head & real & "% 1 0 obj\n", (1, "1 0 obj\n(one)"))
  # The object they stand in is damaged, but not its strings.
  finds(
    Head & real & obj(2, "<</A(1 0 obj)/B ]>>"), (1, "1 0 obj\n(one)"), (2, "2 0 obj")
  )
  finds(Head & real & "2 0 obj\n<</A(1 0 obj)/B", (1, "1 0 obj\n(one)"), (2, "2 0 obj"))

block objectsThatCannotExist:
  let real = obj(1, "(one)")
  for header in [
    "0 0 obj", "2147483648 0 obj", "1 65536 obj", "99999999999999999999 0 obj"
  ]:
    finds(Head & real & header & "\n(1 0 obj)\nendobj\n", (1, "1 0 obj\n(one)"))
  # Text that only looks like a header.
  for text in ["1 0 object", "1 0 R", "1 (a) 0 obj", "0 obj", "a 1 obj", "-1 0 obj"]:
    finds(Head & real & text & " ", (1, "1 0 obj\n(one)"))
  doAssert places(real, PdfLimits(maxObjects: 1)).len == 1
  try:
    discard rebuildXref(obj(2, "(two)"), PdfLimits(maxObjects: 1))
    doAssert false, "a number above maxObjects was taken"
  except PdfLimitError as error:
    doAssert error.limit == "maxObjects"

block embeddedFileWithoutALength:
  # Its own streams and objects do not end the stream that holds it.
  for length in ["7", "9999", "(a)", "3 0 R"]:
    finds(
      Head & obj(1, "(one)") & obj(2, stream(Embedded, length)) & obj(4, "(four)"),
      (1, "1 0 obj\n(one)"),
      (2, "2 0 obj"),
      (4, "4 0 obj"),
    )

block lengthInALaterObject:
  let data = "a\nendstream\nendobj\n1 0 obj\n(inner)\nendobj\n5 0 obj\n(x)\nendobj\n"
  let pdf = Head & obj(1, "(one)") & obj(2, stream(data, "3 0 R")) & obj(3, $data.len)
  finds(pdf, (1, "1 0 obj\n(one)"), (2, "2 0 obj"), (3, "3 0 obj"))
  # A length that has been seen already is used at once.
  let before =
    Head & obj(3, $data.len) & obj(1, "(one)") & obj(2, stream(data, "3 0 R"))
  finds(before, (1, "1 0 obj\n(one)"), (2, "2 0 obj"), (3, "3 0 obj"))

block markersThatAreMissing:
  let last = obj(3, stream("z"))
  # Without endstream, the stream does not take the objects after it.
  finds(
    Head & "1 0 obj\n<</Length 9>>\nstream\nabc\nendobj\n" & obj(2, "(two)") & last,
    (1, "1 0 obj"),
    (2, "2 0 obj"),
    (3, "3 0 obj"),
  )
  finds(
    Head & "1 0 obj\n<<>>\nstream\nabc (\n" & obj(2, "(two)") & last,
    (1, "1 0 obj"),
    (2, "2 0 obj"),
    (3, "3 0 obj"),
  )
  # Without endobj, a number is not taken from the next header.
  finds(
    Head & "1 0 obj\n2 0 obj\n(two)\n3 0 obj\n4\n5 0 obj\n[1]\n",
    (1, "1 0 obj"),
    (2, "2 0 obj"),
    (3, "3 0 obj"),
    (5, "5 0 obj"),
  )
  finds(Head & "1 0 obj\nendobj\n" & obj(2, "(two)"), (1, "1 0 obj"), (2, "2 0 obj"))

block stringsThatAreNotClosed:
  # Neither the rest of the file nor a parenthesis far away belongs to the string.
  let rest = obj(2, "(two)") & obj(3, "(three)")
  let far = obj(4, stream("binary ) data"))
  for opening in ["<</A (abc", "(abc"]:
    for tail in ["", far]:
      let pdf = Head & "1 0 obj\n" & opening & "\nendobj\n" & rest & tail
      let found = places(pdf)
      doAssert found.len == (if tail.len > 0: 4 else: 3), $found
      doAssert found[1] == (2, pdf.find("2 0 obj"))
  finds(Head & "1 0 obj\n(abc\n" & rest, (1, "1 0 obj"), (2, "2 0 obj"), (3, "3 0 obj"))
  finds(
    Head & "trailer\n<</ID[(ab]>>\n" & rest & far,
    (2, "2 0 obj"),
    (3, "3 0 obj"),
    (4, "4 0 obj"),
  )

block objectCutByTheEnd:
  # What the end of the file cuts does not replace a whole object.
  let start = Head & obj(1, "(old)") & obj(2, stream("old"))
  let whole = places(start)
  for cut in [
    "1 0 obj", "1 0 obj\n", "1 0 obj\n(ne", "1 0 obj\n12", "1 0 obj\n(new)\nendob",
    "1 0 obj\n<</A 1", "1 0 obj\n[", "2 0 obj\n<</Length 3>>\nstream\nne",
    "2 0 obj\n<</Length 3>>\nstr", "2 0 obj\n<</Length 3>>\nstream\nnew\nendstr",
  ]:
    doAssert places(start & cut) == whole, cut.escape
  # It is taken when it is the only one, and a whole one does replace.
  finds(start & "3 0 obj\n(cu", (1, "1 0 obj"), (2, "2 0 obj"), (3, "3 0 obj"))
  finds(start & "1 0 obj\nendobj", (1, "1 0 obj\nendobj"), (2, "2 0 obj"))
  finds(start & "1 0 obj\n(new) endobj", (1, "1 0 obj\n(new)"), (2, "2 0 obj"))
  finds(start & "1 0 obj\n(new) xref\n", (1, "1 0 obj\n(new)"), (2, "2 0 obj"))
  finds(
    start & "2 0 obj\n<</Length 3>>\nstream\nnew\nendstream",
    (1, "1 0 obj"),
    (2, "2 0 obj\n<</Length 3>>\nstream\nnew"),
  )

func trailer(text: string): string =
  "trailer\n" & text & "\nstartxref\n0\n%%EOF\n"

func rootOf(pdf: string): PdfObject =
  {.cast(noSideEffect).}:
    rebuildXref(pdf).trailer.getOrDefault("Root")

block lastTrailerThatLeadsToACatalog:
  let body = Head & obj(1, Catalog) & obj(2, "(two)") & obj(3, Catalog)
  let one = trailer("<</Root 1 0 R/Info 2 0 R>>")
  let first = toPdf(PdfRef(num: 1))
  doAssert rootOf(body & one) == first
  doAssert rootOf(body & trailer("<</Root 3 0 R>>") & one) == first
  for other in [
    "<</Root 2 0 R>>", "<</Root 9 0 R>>", "<</Root 1 1 R>>", "<</Size 4>>",
    "<</Root (1 0", "<</Root 3 0 R", "[3 0 R]", "",
  ]:
    doAssert rootOf(body & one & trailer(other)) == first, other
  doAssert rebuildXref(body & one).trailer["Info"] == toPdf(PdfRef(num: 2))
  # Not a trailer: in a string, a comment and a stream.
  let fake = "trailer\n<</Root 3 0 R>>"
  for hidden in [
    "% " & fake.replace("\n", " ") & "\n",
    obj(4, "(" & fake & ")"),
    obj(4, stream(fake)),
  ]:
    doAssert rootOf(body & one & hidden) == first, hidden

block catalogWithoutATrailer:
  let body = Head & obj(3, Catalog) & obj(1, Catalog) & obj(2, "<</Type/Pages>>")
  let last = toPdf(PdfRef(num: 1))
  doAssert rootOf(body) == last
  let lost = rebuildXref(body & trailer("<</Root 9 0 R/Info 2 0 R>>")).trailer
  doAssert lost["Root"] == last
  doAssert lost["Info"] == toPdf(PdfRef(num: 2))
  # Without a catalog the last trailer stays as it is.
  let none = Head & obj(1, "(one)")
  doAssert rebuildXref(none).trailer.len == 0
  doAssert rootOf(none & trailer("<</Root 1 0 R>>")) == toPdf(PdfRef(num: 1))

block unsupportedFiles:
  template unsupported(pdf, name: string) =
    try:
      discard rebuildXref(pdf)
      doAssert false, "rebuilt, expected: " & name
    except PdfUnsupportedError as error:
      doAssert error.feature == name

  let one = Head & obj(1, Catalog)
  let objects = obj(2, stream("x").replace("<<", "<</Type/ObjStm"))
  unsupported(one & objects, "object stream")
  unsupported(
    one & objects & obj(3, stream("x").replace("<<", "<</Type/XRef")),
    "cross-reference stream",
  )
  unsupported(one & trailer("<</Root 1 0 R/Encrypt 9 0 R>>"), "encryption")
  discard rebuildXref(one & trailer("<</Root 1 0 R/Encrypt null>>"))
  # Cut before its trailer, only the encryption dictionary tells.
  let handler = one & obj(2, "<</Filter/Standard/V 1/R 2/O(o)/U(u)/P -4>>")
  unsupported(handler, "encryption")
  discard rebuildXref(handler & trailer("<</Root 1 0 R>>"))

block positions:
  let pdf = obj(1, "(one)")
  # Without a header, positions count from the first byte.
  doAssert rebuildXref(pdf).base == 0
  doAssert rebuildXref(pdf).entryOf(1).offset == 0
  let table = rebuildXref("1 0 obj junk\n" & Head & pdf & "xref\n0 0\n")
  doAssert table.base == 13
  doAssert table.entryOf(1).offset == Head.len
  doAssert table.tables == @[13 + Head.len + pdf.len]
  doAssert rebuildXref("").entries.len == 0
  doAssert rebuildXref(Head & "no object").entries.len == 0

proc seconds(pdf: string): float =
  ## The shortest of three scans.
  result = Inf
  for run in 1 .. 3:
    let start = cpuTime()
    discard rebuildXref(pdf)
    result = min(result, cpuTime() - start)

block growth:
  # Twice the input takes about twice the time. Quadratic work would take four times it.
  for (name, part) in {
    "objects": "1 0 obj <</A 1>> endobj ",
    "headers": "1 0 obj ",
    "strings that are not closed": "1 0 obj ( ",
    "strings that are not closed before endobj": "1 0 obj ( endobj ",
    "strings that hold endobj": "1 0 obj (endobj) endobj ",
    "arrays that are not closed": "1 0 obj [ ",
    "streams without an end": "1 0 obj <<>>stream\nabc ",
    "streams with an end that no endobj follows": "1 0 obj <<>>stream\na endstream ",
    "embedded files without an end": "1 0 obj <<>>stream\n%PDF-%%EOF\n",
    "trailers": "trailer <</Root 1 0 R>> ",
    "trailers that are not closed": "trailer <</A( ",
    "one line of comment": "% 1 0 obj ",
    "ends of a stream": "endstream ",
  }:
    # Small sizes first, so that quadratic work is met before it takes minutes.
    for count in [1_000, 8_000]:
      let times = [seconds(repeat(part, count)), seconds(repeat(part, 2 * count))]
      doAssert times[1] < 3 * times[0] + 0.001, name & " grow too fast: " & $times

block memoryInStepWithTheFile:
  let before = getMaxMem()
  let pdf = repeat("1 0 obj ", 100_000)
  discard rebuildXref(pdf)
  doAssert getMaxMem() - before < 30 * pdf.len
