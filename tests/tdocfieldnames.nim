## Before the module existed, this file did not compile. Each line is one guard removed
## alone, and the case that failed first.
##
## removed bad /T is told (fieldnames.nim:88): texts
## removed inline parent (fieldnames.nim:36): levels
## removed parent kept (fieldnames.nim:44): manyUnderOne
## removed parent is a dictionary (fieldnames.nim:49): noParent
## removed no parent kept too (fieldnames.nim:51): manyUnderOne
## removed circle ends (fieldnames.nim:75): circles
## removed widget met first (fieldnames.nim:72): circles
## removed only a reference is met (fieldnames.nim:75): levels
## removed parents met (fieldnames.nim:84): circles
## removed depth (fieldnames.nim:81): depth
## removed MaxPdfDepth cap (fieldnames.nim:69): depth
## removed only a level with a /T adds (fieldnames.nim:98): levels
## removed no dot before the first (fieldnames.nim:99): levels
## removed an empty name is a level (fieldnames.nim:98): levels
## removed no empty name at the lower end (fieldnames.nim:94): levels
## removed mended /T is told (fieldnames.nim:28): texts
## removed no text /T is told (fieldnames.nim:31): texts
## removed only a widget has a field (annotations.nim:190): otherKinds
## removed field counted (annotations.nim:199): longName

import std/[assertions, random, strutils, unicode]
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/[annotations, annotwalk, pages, targets]
import ./fuzz/[fdocannotations, fdocpages]

const
  Widget = "/Subtype/Widget/Rect[0 0 0 0]"
  Sound: set[AnnotationFault] = {}

func fileWith(annots: string, objects: varargs[string]): string =
  ## Pages 0 and 1 are objects 3 and 4, both with the list `annots`. The first of
  ## `objects` is number 5.
  let page = "<</Type/Page/Annots[" & annots & "]>>"
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[3 0 R 4 0 R]/Count 2/MediaBox[0 0 9 9]>>", page, page,
    ] & @objects
  )

proc read(pdf: string, limits = PdfLimits(), page = 0): seq[Annotation] =
  var r = openPdf(pdf, limits)
  let pages = r.readPages
  var names = PdfNames()
  result = r.annotations(pages, names, r.page(pages, page))

proc one(entries: string, objects: varargs[string]): Annotation =
  ## The only annotation of a page, a widget with these entries.
  let found = read(fileWith("<<" & Widget & entries & ">>", objects))
  doAssert found.len == 1, entries
  result = found[0]

proc expect(item: Annotation, name: string, faults = Sound) =
  doAssert item.field == name and item.faults == faults,
    "gave " & item.field & " " & $item.faults

block levels:
  const
    Root = "<</T(a)>>"
    Middle = "<</T(b)/Parent 5 0 R>>"
    Nameless = "<</Parent 5 0 R>>"
  one("/T(c)/Parent 6 0 R", Root, Middle).expect "a.b.c"
  # A level without a name adds nothing, so a mere widget has its parent's name.
  one("/Parent 6 0 R", Root, Middle).expect "a.b"
  one("/T(c)/Parent 6 0 R", Root, Nameless).expect "a.c"
  # An empty name is a level, as qpdf has it, but none at the lower end.
  one("/T()/Parent 6 0 R", Root, Nameless).expect "a"
  one("/T(c)/Parent 6 0 R", Root, "<</T()/Parent 5 0 R>>").expect "a..c"
  one("/T(b)/Parent 5 0 R", "<</T()>>").expect ".b"
  one("/T()/Parent 5 0 R", "<</T()>>").expect ""
  one("/Parent 5 0 R", "<<>>").expect ""
  one("").expect ""
  one("/T(x.y)/Parent 5 0 R", "<</T(a.)>>").expect "a..x.y"
  # A parent written in the field itself counts too.
  one("/T(c)/Parent<</T(b)/Parent 5 0 R>>", Root).expect "a.b.c"
  one("/T 5 0 R/Parent 6 0 R", "(c)", Root).expect "a.c"

block otherKinds:
  let found =
    read(fileWith("<</Subtype/Popup/Rect[0 0 0 0]/T(n)/Parent 5 0 R>>", "<</T(a)>>"))
  doAssert found[0].field == "" and found[0].author == "n"

block texts:
  # UTF-16 and UTF-8 are read, a broken one is mended and what is no text is left out.
  one("/T<FEFF00E9>/Parent 5 0 R", "<</T(\xEF\xBB\xBFb)>>").expect "b.é"
  one("/T<FEFF0061D800>").expect "a\u{FFFD}", {anTextWrong}
  one("/T(c)/Parent 5 0 R", "<</T<FEFF0061D800>>>").expect "a\u{FFFD}.c", {anTextWrong}
  one("/T(c)/Parent 5 0 R", "<</T 7>>").expect "c", {anTextWrong}
  one("/T 7").expect "", {anTextWrong}
  # Every field below it is told.
  let both = read(
    fileWith(
      "<<" & Widget & "/Parent 5 0 R>><<" & Widget & "/Parent 5 0 R>>", "<</T 7>>"
    )
  )
  doAssert both[1].faults == {anTextWrong}

block noParent:
  for parent in ["7", "(a)", "null", "[]", "99 0 R", "5 0 R"]:
    one("/T(c)/Parent " & parent, "[<</T(a)>>]").expect "c"

block circles:
  # The list: a widget that is its own parent, two parents in a circle, and a sound one.
  let found = read(
    fileWith(
      "5 0 R<<" & Widget & "/T(w)/Parent 6 0 R>><<" & Widget & "/T(s)>>",
      "<<" & Widget & "/T(me)/Parent 5 0 R>>",
      "<</T(b)/Parent 7 0 R>>",
      "<</T(c)/Parent 6 0 R>>",
    )
  )
  found[0].expect "me", {anNameWrong}
  found[1].expect "c.b.w", {anNameWrong}
  found[2].expect "s"
  one("/T(w)/Parent 5 0 R", "<</T(a)/Parent 5 0 R>>").expect "a.w", {anNameWrong}

func chain(length: int): seq[string] =
  ## Fields from number 5 on, each the parent of the next one.
  result = @["<</T(0)>>"]
  for i in 1 ..< length:
    result.add "<</T(" & $i & ")/Parent " & $(4 + i) & " 0 R>>"

proc under(levels: int, limits = PdfLimits()): Annotation =
  ## A widget that is level number `levels`.
  let widget = "<<" & Widget & "/T(w)/Parent " & $(3 + levels) & " 0 R>>"
  read(fileWith(widget, chain(levels - 1)), limits)[0]

block depth:
  let sound = under(MaxPdfDepth)
  doAssert sound.faults == {} and sound.field.count('.') == MaxPdfDepth - 1
  doAssert sound.field.startsWith("0.1.")
  let deep = under(MaxPdfDepth + 1)
  doAssert deep.faults == {anNameWrong} and deep.field.count('.') == MaxPdfDepth - 1
  doAssert deep.field.startsWith("1.2.")
  under(4, PdfLimits(maxDepth: 4)).expect "0.1.2.w"
  under(5, PdfLimits(maxDepth: 4)).expect "1.2.3.w", {anNameWrong}
  # A higher limit counts as the most there is.
  doAssert under(MaxPdfDepth + 1, PdfLimits(maxDepth: 1000)).faults == {anNameWrong}

block tenThousandLevels:
  var annots = ""
  for i in 0 ..< 10_000:
    annots.add $(5 + i) & " 0 R "
  var fields = chain(10_000)
  for field in fields.mitems:
    field.insert(Widget, 2)
  let found = read(fileWith(annots, fields), PdfLimits(maxTargetBytes: 32_000_000))
  doAssert found.len == 10_000
  doAssert found[^1].faults == {anNameWrong}
  doAssert found[^1].field.count('.') == MaxPdfDepth - 1

proc widgets(count: int, parent: string): string =
  var annots = ""
  for i in 0 ..< count:
    annots.add "<<" & Widget & "/T(" & $i & ")/Parent 5 0 R>>"
  fileWith(annots, parent)

block manyUnderOne:
  # Counted for each field, the parent alone would take gigabytes.
  let
    kids = "<</T(p)/Kids[" & "9 0 R ".repeat(10_000) & "]>>"
    found = read(widgets(10_000, kids), PdfLimits(maxTargetBytes: 32_000_000))
  doAssert found.len == 10_000 and found[^1].field == "p.9999"
  # And so for what stands there instead of a parent.
  let none = "[" & "0 ".repeat(10_000) & "]"
  doAssert read(widgets(10_000, none), PdfLimits(maxTargetBytes: 32_000_000)).len ==
    10_000

block longName:
  let pdf = widgets(200, "<</T(" & "x".repeat(1_000_000) & ")>>")
  var limit = ""
  try:
    discard read(pdf, PdfLimits(maxTargetBytes: 32_000_000))
  except PdfLimitError as error:
    limit = error.limit
  doAssert limit == "maxTargetBytes"

block twoPages:
  let pdf = fileWith("<<" & Widget & "/T(c)/Parent 5 0 R>>", "<</T(a)>>")
  doAssert read(pdf, page = 0)[0].field == "a.c"
  doAssert read(pdf, page = 1)[0].field == "a.c"

block damaged:
  let sound = fileWith(
    "5 0 R 6 0 R<<" & Widget & "/T(d)/Parent<</T(e)/Parent 7 0 R>>>>",
    "<<" & Widget & "/T<FEFF0061>/Parent 7 0 R>>",
    "<<" & Widget & "/Parent 7 0 R>>",
    "<</T(a)/Parent 8 0 R/Kids[5 0 R 6 0 R]>>",
    "<</T(r)>>",
  )
  const Pieces =
    ["5", "6", "7", "8", " 0 R", "/Parent", "/T", "(", ")", "<<", ">>", "<FEFFD8"]
  var rand = initRand(1)
  for round in 1 .. 2000:
    var pdf = sound
    for change in 0 .. rand.rand(3):
      let at = rand.rand(pdf.high)
      if rand.rand(1) == 0:
        pdf.insert(rand.sample(Pieces), at)
      else:
        pdf[at] = char(rand.rand(255))
    try:
      for item in read(pdf, PdfLimits(maxTargetBytes: 1_000_000)):
        checkAnnotation(item)
        doAssert validateUtf8(item.field) == -1
    except PdfError:
      discard
