## The text of a page and a search through a file, with `import nimPDFio` alone.
##
## Each was taken out of pagetext.nim alone, and the block named here failed:
##
## numberOfAPage: the number that `text` looks up, that a page without one gets -1, the
##   default -1 of `PageText` and of `TextMatch`, and in find.nim the number of the page in a
##   match
## textThatIsSkipped: the count of `dfText`, and what of it is not missing: text that
##   clips, and letters without a shape, unless they are not painted
## contentThatIsSkipped: the count of `dfContent`
## examplesAsWritten: the number of a page, and that of a place
## pageThatFails: the next page after one that fails, and why it failed
## hiddenLayer: the states of the layers, and the search for unlisted ones, in both calls
## lookOfAnAnnotation: the looks, with `auNone`
## lookThatIsSkipped: `dfContent` no longer told for a look that cannot be unpacked, or
##   told for one that has no place (draw/interpret.nim)
## offThePage: the box of the page, and the rules that a search passes on
## searches: the rules of the search
## stopped: `stop` for the list, for the words, for what is missing and in a search, and
##   that it is raised
## limitOfText: the limits of the reader, and that a passed one is raised
## manyPages: one page at a time. With all of them kept, 35 MB more were held at the end.
## writersLine: the reading line was named `TextLine`, which the writer's module already
##   had, so a program that imports both did not compile
## skippedInALayerThatIsOff: the count of what could not be read in a layer that is off

import std/[assertions, base64, os, strutils, tempfiles]
import nimPDFio
import nimPDFio/write/textlayout
from nimPDFio/draw/interpret import drawList
from nimPDFio/draw/list import clips, shown
from nimPDFio/draw/words import pageText
from ./fuzz/fdocpages import fileOf

const
  Two = "BT /C 10 Tf 10 80 Td (one two) Tj ET"
  Font = "<</Type/Font/Subtype/Type1/BaseFont/Courier>>"

func stream(data: string, entries = ""): string =
  "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

func pagesFile(
    pages: openArray[string],
    page = "",
    catalog = "",
    marks = "",
    more: openArray[string] = [],
): string =
  ## A file with one page of 100 by 100 units for each stream of `pages`. The objects of
  ## `more` have the numbers from 4 on. `page` and `catalog` hold further entries of each
  ## page and of the catalog, and `marks` the names of `/Properties`.
  let first = 4 + more.len
  var
    kids = ""
    bodies: seq[string] = @[]
  for i, data in pages:
    kids.add $(first + 2 * i) & " 0 R "
    bodies.add "<</Type/Page/Parent 2 0 R/Contents " & $(first + 2 * i + 1) & " 0 R" &
      page & ">>"
    bodies.add data
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R" & catalog & ">>",
      "<</Type/Pages/Kids[" & kids & "]/Count " & $pages.len &
        "/MediaBox[0 0 100 100]/Resources<</Font<</C 3 0 R>>/Properties<<" & marks &
        ">>>>>>",
      Font,
    ] & @more & bodies
  )

proc textsOf(r: var PdfReader): seq[string] =
  result = @[]
  for page in r.pageTexts:
    doAssert page.page == result.len, "the number of a page"
    doAssert page.failed == "", page.failed
    result.add page.text

proc first(r: var PdfReader): PdfPage =
  r.page(r.readPages, 0)

block examplesAsWritten:
  # The three examples that the names were chosen by, word for word.
  let
    home = getCurrentDir()
    folder = createTempDir("pagetext", "")
  defer:
    setCurrentDir(home)
    removeDir(folder)
  setCurrentDir(folder)
  writeFile(
    "report.pdf",
    pagesFile(
      [stream("BT /C 10 Tf 10 80 Td (Well) Tj 40 0 Td (Depth) Tj ET"), stream(Two)]
    ),
  )
  writeFile("map.pdf", pagesFile([stream(Two), stream(Two.replace("two", "BH-12"))]))
  var said: seq[string] = @[]
  template echo(parts: varargs[string, `$`]) =
    said.add parts.join

  template echo(cells: seq[string]) =
    said.add $cells # It would be taken for the parts otherwise.

  block:
    var r = openPdf(readFile("report.pdf")) # 1: a file as plain text, with what it lacks
    for page in r.pageTexts:
      echo page.text
      for note in page.notes:
        stderr.writeLine "page ", page.page + 1, ": ", note.count, " ", note.kind
    var m = openPdf(readFile("map.pdf")) # 2: where a word stands
    for hit in m.findText("BH-12"):
      echo "page ", hit.page + 1, ": ", hit.quads
    var t = openPdf(readFile("report.pdf")) # 3: the rows of a table
    for row in t.text(t.page(t.readPages, 0), TextRules(order: toPosition)).text.splitLines:
      echo row.split('\t')
  doAssert said ==
    @[
      "Well\tDepth",
      "one two",
      "page 2: @[[(x: 34.0, y: 77.5), (x: 64.0, y: 77.5), (x: 64.0, y: 87.5), " &
        "(x: 34.0, y: 87.5)]]",
      "@[\"Well\", \"Depth\"]",
    ], $said

block namesBesideText:
  # `text` is a common name of a variable, a parameter and a field.
  type Row = object
    text: string

  proc withParameter(r: var PdfReader, text: string): string =
    text & r.text(r.first).text & text(r, r.first).text

  proc withLocals(r: var PdfReader): string =
    let text = r.text(r.first)
    let row = Row(text: text.text)
    result = row.text & r.text(r.first).text

  var r = openPdf(pagesFile([stream(Two)]))
  doAssert r.withParameter("a ") == "a one twoone two"
  doAssert r.withLocals == "one twoone two"
  var c = Content() # The writer has a `text` as well.
  c.text(10, 10, sfHelvetica, 12, "a")

block partsOfAPage:
  var r = openPdf(pagesFile([stream(Two & " " & Two)]))
  let alone = r.text(r.first)
  for page in r.pageTexts:
    doAssert page == alone
    doAssert page.words.len == 2 and page.lines.len == 1
    doAssert $page.notes[0].kind == "letters printed twice, given once"

block numberOfAPage:
  let file = pagesFile([stream(Two), stream(Two)])
  var r = openPdf(file)
  let second = r.text(r.page(r.readPages, 1))
  doAssert second.page == 1
  doAssert second.findText("two")[0].page == 1
  doAssert r.text(r.first).page == 0
  # A list does not say which page it is of.
  let list = r.drawList(r.page(r.readPages, 1)).list
  let byHand = list.pageText(list.shown([]))
  doAssert byHand.page == -1
  doAssert byHand.findText("two")[0].page == -1
  doAssert PageText().page == -1 and TextMatch().page == -1

  # The second page is the first one again, and the third has no object of its own.
  r = openPdf(
    file.replace("/Kids[4 0 R 6 0 R ]", "/Kids[4 0 R 4 0 R<</Contents 5 0 R>>]")
  )
  var numbers, alone: seq[int] = @[]
  for page in r.pageTexts:
    doAssert page.text == "one two"
    numbers.add page.page
    alone.add r.text(r.page(r.readPages, page.page)).page
  doAssert numbers == @[0, 1, 2], $numbers
  doAssert alone == @[0, 0, -1], $alone

func skipped(page: PageText): int =
  result = 0
  for note in page.notes:
    if note.kind == tnSkipped:
      result = note.count

proc skippedOf(r: var PdfReader): int =
  ## The count of the first page, the same by both calls.
  result = r.text(r.first).skipped
  for page in r.pageTexts:
    if page.page == 0:
      doAssert page.skipped == result, $page.notes

block textThatIsSkipped:
  # The font F has an encoding that nobody knows, and N is no name of a font.
  const Bad = "<</Type/Font/Subtype/Type0/BaseFont/X/Encoding/Nobody>>"
  for (content, expected, count) in [
    ("BT /C 10 Tf 10 80 Td (one) Tj /N 10 Tf (two) Tj (three) Tj ET", "one", 2),
    ("BT /C 10 Tf 10 80 Td (one) Tj /F 10 Tf (two) Tj ET", "one", 1),
    ("BT 10 80 Td (one) Tj ET", "", 1),
    ("BT /N 10 Tf 3 Tr 10 80 Td (one) Tj ET", "", 1),
    # What the list lacks of these is no text: the shapes of a font that is not in the
    # file, and the clip.
    ("BT /C 10 Tf 10 80 Td (one) Tj ET", "one", 0),
    ("BT /C 10 Tf 3 Tr 10 80 Td (one) Tj ET", "one", 0),
    ("BT /C 10 Tf 7 Tr 10 80 Td (one) Tj ET", "one", 0),
    ("BT /C 10 Tf 3 Tr 10 80 Td (one) Tj /N 10 Tf (two) Tj ET", "one", 1),
    ("BT /C 10 Tf 4 Tr 10 80 Td (one) Tj /N 10 Tf (two) Tj ET", "one", 1),
  ]:
    var r = openPdf(
      pagesFile([stream(content)], more = [Bad]).replace(
        "<</C 3 0 R>>", "<</C 3 0 R/F 4 0 R>>"
      )
    )
    doAssert r.text(r.first).text == expected, content
    doAssert r.skippedOf == count, content & ": " & $r.skippedOf
  doAssert $tnSkipped ==
    "texts or streams that could not be read, left out, " &
    "also in a layer that is switched off"

block contentThatIsSkipped:
  # One of two streams of the page, and a form.
  const Damaged = "/Filter/FooDecode"
  var r = openPdf(
    pagesFile([stream(Two)], more = [stream(Two, Damaged)]).replace(
      "/Contents 6 0 R", "/Contents[4 0 R 6 0 R]"
    )
  )
  doAssert r.textsOf == @["one two"]
  doAssert r.skippedOf == 1
  r = openPdf(
    pagesFile(
      [stream("/X Do " & Two)],
      page = "/Resources<</Font<</C 3 0 R>>/XObject<</X 4 0 R>>>>",
      more = [stream(Two, "/Subtype/Form/BBox[0 0 9 9]" & Damaged)],
    )
  )
  doAssert r.textsOf == @["one two"]
  doAssert r.skippedOf == 1

block pageThatFails:
  # A filter that nobody knows refuses the second page.
  var r =
    openPdf(pagesFile([stream(Two), stream(Two, "/Filter/FooDecode"), stream(Two)]))
  var texts, failures: seq[string] = @[]
  for page in r.pageTexts:
    texts.add page.text
    failures.add page.failed
  doAssert texts == @["one two", "", "one two"], $texts
  doAssert failures == @["", "unsupported PDF feature: FooDecode as a filter", ""],
    $failures
  let hits = r.findText("two")
  doAssert hits.len == 2 and hits[0].page == 0 and hits[1].page == 2, $hits
  doAssertRaises PdfUnsupportedError:
    discard r.text(r.page(r.readPages, 1))

block noPages:
  var r = openPdf(pagesFile([]))
  doAssert r.textsOf.len == 0
  doAssert r.findText("two").len == 0

block noLetters:
  var r = openPdf(pagesFile([stream("0 0 9 9 re f"), stream("")]))
  doAssert r.textsOf == @["", ""]
  doAssert r.text(r.first) == PageText(page: 0)
  doAssert r.findText("two").len == 0

block protectedFile:
  # Made by qpdf with AES-128 and the password "reader".
  const Locked = """
JVBERi0xLjcKJb/3ov4KMSAwIG9iago8PCAvUGFnZXMgMiAwIFIgL1R5cGUgL0NhdGFsb2cgPj4KZW5kb2JqCjIg
MCBvYmoKPDwgL0NvdW50IDEgL0tpZHMgWyAzIDAgUiBdIC9UeXBlIC9QYWdlcyA+PgplbmRvYmoKMyAwIG9iago8
PCAvQ29udGVudHMgNCAwIFIgL01lZGlhQm94IFsgMCAwIDEwMCAxMDAgXSAvUGFyZW50IDIgMCBSIC9SZXNvdXJj
ZXMgPDwgL0ZvbnQgPDwgL0hlbHZldGljYSA1IDAgUiA+PiA+PiAvVHlwZSAvUGFnZSA+PgplbmRvYmoKNCAwIG9i
ago8PCAvTGVuZ3RoIDgwID4+CnN0cmVhbQoOHCo4RlRicH6Mmqi2xNLgNB1Gg3DRGsbV/R00DBsvNNR8ZaFh195l
OMsmk5ae4B9bqn4vwXMSfkASLXWzCVC/amBsUc7KcxFRJSw9IS+rpWVuZHN0cmVhbQplbmRvYmoKNSAwIG9iago8
PCAvQmFzZUZvbnQgL0hlbHZldGljYSAvRW5jb2RpbmcgL1dpbkFuc2lFbmNvZGluZyAvU3VidHlwZSAvVHlwZTEg
L1R5cGUgL0ZvbnQgPj4KZW5kb2JqCjYgMCBvYmoKPDwgL0NGIDw8IC9TdGRDRiA8PCAvQXV0aEV2ZW50IC9Eb2NP
cGVuIC9DRk0gL0FFU1YyIC9MZW5ndGggMTYgPj4gPj4gL0ZpbHRlciAvU3RhbmRhcmQgL0xlbmd0aCAxMjggL08g
PGVlZWNmZWI0MDc2N2U2ZTQ0N2QxNmQ2NWUyMjc3MzQ5OTM3ZDA2NTBkMjZmYmE0M2NjYWE3N2YwZWMwOWI1Y2Q+
IC9QIC00IC9SIDQgL1N0bUYgL1N0ZENGIC9TdHJGIC9TdGRDRiAvVSA8MjNlMjlkN2I3NWQ0NDg2OTMzMDI3ODUy
YzZmNjY5NjYwMTIyNDU2YTkxYmFlNTEzNDI3M2E2ZGIxMzRjODdjND4gL1YgNCA+PgplbmRvYmoKeHJlZgowIDcK
MDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDE1IDAwMDAwIG4gCjAwMDAwMDAwNjQgMDAwMDAgbiAKMDAwMDAw
MDEyMyAwMDAwMCBuIAowMDAwMDAwMjU4IDAwMDAwIG4gCjAwMDAwMDAzODcgMDAwMDAgbiAKMDAwMDAwMDQ4NCAw
MDAwMCBuIAp0cmFpbGVyIDw8IC9Sb290IDEgMCBSIC9TaXplIDcgL0lEIFs8MzE0MTU5MjY1MzU4OTc5MzIzODQ2
MjY0MzM4MzI3OTU+PDMxNDE1OTI2NTM1ODk3OTMyMzg0NjI2NDMzODMyNzk1Pl0gL0VuY3J5cHQgNiAwIFIgPj4K
c3RhcnR4cmVmCjc4MwolJUVPRgo=
"""
  var r = openPdf(decode(Locked), password = "reader")
  doAssert r.textsOf == @["Secret depth"]
  doAssert r.text(r.first).text == "Secret depth"
  doAssert r.findText("depth").len == 1
  doAssertRaises PdfPasswordError:
    discard openPdf(decode(Locked))

const Marked = "/OC /M BDC BT /C 10 Tf 10 50 Td (hidden) Tj ET EMC " & Two

block writersLine:
  # The line a writer wraps is still `TextLine`. The reading one is `PageLine`.
  var line: TextLine
  doAssert line.width == 0

block skippedInALayerThatIsOff:
  # Left out of the text, and still counted: the list counts before a layer is chosen.
  const
    Group = "<</Type/OCG/Name(a)>>"
    NoBase = "<</Type/Font/Subtype/Type0>>"
    Damaged = "/Filter/FooDecode"
    Off = "/OCProperties<</OCGs[5 0 R]/D<</OFF[5 0 R]>>>>"
  var r = openPdf(
    pagesFile(
      [stream("/OC /M BDC BT /F 10 Tf 10 50 Td (hidden) Tj ET EMC " & Two)],
      catalog = Off,
      marks = "/M 5 0 R",
      more = [NoBase, Group],
    )
      .replace("<</C 3 0 R>>", "<</C 3 0 R/F 4 0 R>>")
  )
  doAssert r.text(r.first).text == "one two", "font"
  doAssert r.skippedOf == 1, "font " & $r.skippedOf
  r = openPdf(
    pagesFile(
      [stream("/OC /M BDC /X Do EMC " & Two)],
      catalog = Off,
      marks = "/M 5 0 R",
      more = [stream(Two, "/Subtype/Form/BBox[0 0 9 9]" & Damaged), Group],
    )
      .replace("<</C 3 0 R>>", "<</C 3 0 R>>/XObject<</X 4 0 R>>")
  )
  doAssert r.text(r.first).text == "one two", "form"
  doAssert r.skippedOf == 1, "form " & $r.skippedOf

block hiddenLayer:
  const Group = "<</Type/OCG/Name(a)>>"
  for (off, expected) in {"/OFF[4 0 R]": "one two", "": "hidden\n\none two"}:
    var r = openPdf(
      pagesFile(
        [stream(Marked)],
        catalog = "/OCProperties<</OCGs[4 0 R]/D<<" & off & ">>>>",
        marks = "/M 4 0 R",
        more = [Group],
      )
    )
    doAssert r.textsOf == @[expected], off
    doAssert r.text(r.first).text == expected, off
    doAssert r.findText("hidden").len == int(off == ""), off

  # Shown while a layer is off that the file does not list. Such a layer is on.
  var r = openPdf(
    pagesFile(
      [stream(Marked)], marks = "/M<</Type/OCMD/VE[/Not 4 0 R]>>", more = [Group]
    )
  )
  doAssert r.textsOf == @["one two"]
  doAssert r.text(r.first).text == "one two"

block lookOfAnAnnotation:
  # As on the screen, after the text of the page. One that is hidden is left out.
  for (flags, expected) in {"": "one two\n\nstamp", "/F 2": "one two"}:
    var r = openPdf(
      pagesFile(
        [stream(Two)],
        page =
          "/Annots[<</Subtype/Stamp/Rect[10 10 90 30]/AP<</N 4 0 R>>" & flags & ">>]",
        more = [
          stream(
            "BT /C 10 Tf 0 5 Td (stamp) Tj ET",
            "/Subtype/Form/BBox[0 0 80 20]/Resources<</Font<</C 3 0 R>>>>",
          )
        ],
      )
    )
    doAssert r.textsOf == @[expected], flags
    doAssert r.text(r.first).text == expected, flags
    doAssert r.findText("stamp").len == int(flags == ""), flags

block lookThatIsSkipped:
  # A look that cannot be unpacked may hold text, as a form does. Without a `/BBox` it
  # has no place, and a stamp without a look holds nothing.
  for (look, count) in {
    "/AP<</N 4 0 R>>": 1, "/AP<</N 5 0 R>>": 0, "/AP<</N 6 0 R>>": 0, "": 0
  }:
    var r = openPdf(
      pagesFile(
        [stream(Two)],
        page = "/Annots[<</Subtype/Stamp/Rect[10 10 90 30]" & look & ">>]",
        more = [
          stream(Two, "/Subtype/Form/BBox[0 0 80 20]/Filter/FooDecode"),
          stream(Two, "/Subtype/Form"),
          stream(Two, "/Subtype/Form/Filter/FooDecode"),
        ],
      )
    )
    doAssert r.textsOf == @["one two"], look
    doAssert r.skippedOf == count, look & ": " & $r.skippedOf

block offThePage:
  # The crop box is what a viewer shows.
  var r = openPdf(pagesFile([stream(Two)], page = "/CropBox[30 0 100 100]"))
  doAssert r.textsOf == @["two"]
  doAssert $r.text(r.first).notes ==
    "@[(kind: words cut away or off the page, left out, count: 1)]"
  doAssert r.text(r.first, TextRules(keepUnseen: true)).text == "one two"
  doAssert r.findText("one").len == 0
  doAssert r.findText("one", rules = TextRules(keepUnseen: true)).len == 1

block searches:
  const Parted =
    "BT /C 10 Tf 12 TL 10 80 Td (an exam-) Tj T* (ple of two) Tj T* (Words) Tj ET"
  var r = openPdf(pagesFile([stream(Two), stream(Parted)]))
  doAssert r.findText("").len == 0
  doAssert r.findText(" ").len == 0 and r.findText(" \t\n").len == 0
  for what in ["example", "exam-ple", "two words"]:
    let hits = r.findText(what)
    doAssert hits.len == 1 and hits[0].page == 1 and hits[0].quads.len == 2, what
  let hits = r.findText("TWO")
  doAssert hits.len == 2 and hits[0].page == 0 and hits[1].page == 1
  doAssert (hits[0].first, hits[0].len) == (4'i32, 3'i32)
  doAssert hits[0].quads[0][0].x == 34
  doAssert r.findText("TWO", FindRules(matchCase: true)).len == 0
  for page in r.pageTexts:
    doAssert page.findText("two").len == 1
    doAssert page.findText("two")[0].page == page.page
    doAssert page.findText("TWO", FindRules(matchCase: true)).len == 0

proc stopAfter(asks: int, asked: ref int): PdfStop =
  ## Says true at the ask with that number, counted from 1.
  result = proc(): bool {.gcsafe, raises: [].} =
    inc asked[]
    asked[] == asks

block stopped:
  const Long = "BT /C 1 Tf 1 80 Td 2 TL " & "(one) Tj T* ".repeat(400) & "ET"
  let file = pagesFile([stream(Long), stream(Long), stream(Long), stream(Long)])
  var
    r = openPdf(file)
    asked = new int
    after: seq[int] = @[] ## How often each page and those before it asked.
    whole: seq[string] = @[]
  for page in r.pageTexts(stop = stopAfter(-1, asked)):
    after.add asked[]
    whole.add page.text

  # Both the list and the words made from it ask.
  let page = r.first
  var each = new int
  let list = r.drawList(page, r.layers, stop = stopAfter(-1, each)).list
  let byList = each[]
  discard
    list.pageText(list.shown([]), page = list.clips[0].box, stop = stopAfter(-1, each))
  doAssert byList > 1 and each[] > byList + 1
  # The letters are gone through once more for what is missing, as none has a shape.
  doAssert after[0] > each[], $after & " and " & $each[]

  for asks in [(after[1] + after[2]) div 2, after[1] + byList + 2]:
    var
      read = 0
      isStopped = false
    asked[] = 0
    try:
      for page in r.pageTexts(stop = stopAfter(asks, asked)):
        doAssert page.failed == ""
        inc read
    except PdfStoppedError:
      isStopped = true
    doAssert isStopped and read == 2, $asks & ": " & $read
    asked[] = 0
    doAssertRaises PdfStoppedError:
      discard r.findText("one", stop = stopAfter(asks, asked))
  asked[] = 0
  doAssertRaises PdfStoppedError:
    discard r.text(page, stop = stopAfter(2, asked))
  doAssert r.textsOf == whole # The reader can be used on.

block limitOfText:
  const Short = "BT /C 10 Tf 10 80 Td (one) Tj ET"
  let file = pagesFile([stream(Short), stream(Two), stream(Short)])
  var r = openPdf(file, PdfLimits(maxTextBytes: 6))
  var read = 0
  try:
    for page in r.pageTexts:
      doAssert page.text == "one"
      inc read
    doAssert false, "no limit"
  except PdfLimitError as error:
    doAssert error.limit == "maxTextBytes", error.limit
  doAssert read == 1, "the page past the limit was passed over"
  doAssertRaises PdfLimitError:
    discard r.findText("one")
  doAssertRaises PdfLimitError:
    discard r.text(r.page(r.readPages, 1))
  r = openPdf(file, PdfLimits(maxTextBytes: 7))
  doAssert r.textsOf == @["one", "one two", "one"]

block manyPages:
  # What is held must not grow with the pages behind. The cache of the reader has a limit
  # of its own, and is off here.
  const
    Pages = 10_000
    Line = "(" & "one two ".repeat(5) & ") Tj T* "
  var streams = newSeqOfCap[string](Pages)
  for i in 0 ..< Pages:
    streams.add stream(
      "BT /C 1 Tf 1 80 Td 2 TL " & Line.repeat(5) & "(" & $i & ") Tj ET"
    )
  var r = openPdf(pagesFile(streams), PdfLimits(maxCachedBytes: 0))
  var
    early, late = 0 ## The most that was held in the first and the last hundred pages.
    pageBytes = 0
  for page in r.pageTexts:
    doAssert page.text.endsWith($page.page)
    pageBytes = page.text.len + page.words.len * sizeof(Word)
    if page.page < 100:
      early = max(early, getOccupiedMem())
    elif page.page >= Pages - 100:
      late = max(late, getOccupiedMem())
  doAssert late - early < 20 * pageBytes,
    $(late - early) & " bytes more, a page has " & $pageBytes
