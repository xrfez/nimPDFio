## Before the module existed, importing it failed. Each line is one guard removed alone,
## and the case that failed first.
##
## removed null or missing /PageLabels (pagelabels.nim:48): nothingOfItsOwn
## removed key counted (pagelabels.nim:55): everythingLimited
## removed key from 0 on (pagelabels.nim:57): keys
## removed note on a wrong key, and its own number, each (pagelabels.nim:58): keys
## removed range past the last page passed over (pagelabels.nim:59): keys
## removed range counted (pagelabels.nim:60): everythingLimited
## removed range is a dictionary (pagelabels.nim:62): keys
## removed note on a second range for a page (pagelabels.nim:63): keys
## removed later of two ranges (pagelabels.nim:65): keys
## removed note on what is no range (pagelabels.nim:67): keys
## removed missing style is no fault (pagelabels.nim:71): styles
## removed style is a name (pagelabels.nim:73): styles
## removed prefix counted (pagelabels.nim:94): everythingLimited
## removed missing prefix is no fault (pagelabels.nim:95): styles
## removed prefix is a string (pagelabels.nim:96): styles
## removed decoded prefix counted (pagelabels.nim:98): everythingLimited
## removed note on unreadable bytes (pagelabels.nim:99): prefixes
## removed note on a wrong prefix (pagelabels.nim:102): prefixes
## removed style counted (pagelabels.nim:104): everythingLimited
## removed note on a wrong style (pagelabels.nim:108): styles
## removed start counted (pagelabels.nim:110): everythingLimited
## removed start too large for the last page (pagelabels.nim:113): starts
## removed missing start is no fault (pagelabels.nim:117): styles
## removed note on a wrong start (pagelabels.nim:118): starts
## removed no number below 1 (pagelabels.nim:148): starts
## removed thousands asked before they are written (pagelabels.nim:156): out of memory
## removed letters asked before they are written (pagelabels.nim:164): out of memory
## removed length of the whole label (pagelabels.nim:168): longLabels
## removed note on a long label (pagelabels.nim:187): longLabels
## removed labels counted (pagelabels.nim:189): everythingLimited
## removed fromFile only with a range (pagelabels.nim:209): nothingOfItsOwn
## removed pages before the first range (pagelabels.nim:212): styles
## removed object met by its reference (nametree.nim:65): nodes
## removed object met through another reference (nametree.nim:72): nodes
## removed kind of a part (nametree.nim:74): nodes
## removed note on a part of another kind (nametree.nim:77): nothingOfItsOwn
## removed note on half a pair (nametree.nim:99): keys
## removed --no-warn (tests/tdocpagelabels.nim:566): qpdfExitCodes failed with "qpdf exit 4"
## removed --warning-exit-0 (tests/tdocpagelabels.nim:566): qpdfExitCodes failed with "qpdf exit 3"
## removed exit check (tests/tdocpagelabels.nim:572): qpdfExitCodes, nothing was raised
## removed readToEnd for readAll (tests/tdocpagelabels.nim:558): shortReads cut the output

import
  std/[
    assertions, json, options, os, osproc, random, streams, strutils, tempfiles, times,
    unicode,
  ]
import nimPDFio
import nimPDFio/crypto/standard
from nimPDFio/textstring import encodeTextString
import ./cryptsamples except hex
import ./fuzz/fdocpages

func note(what: PdfNoteKind, num: int32): PdfNote =
  PdfNote(what: what, num: num)

func fileWith(count: int, labels: string, objects: varargs[string]): string =
  ## A file of `count` pages. `labels` are entries of the catalog, object 1. The pages
  ## share object 3, and the first of `objects` is number 4.
  fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R" & labels & ">>",
      "<</Type/Pages/Kids[" & "3 0 R ".repeat(count) & "]/Count " & $count &
        "/MediaBox[0 0 612 792]>>",
      "<</Type/Page/Parent 2 0 R>>",
    ] & @objects
  )

proc read(pdf: string, limits = PdfLimits()): (PageLabels, seq[PdfNote]) =
  ## The notes are those that the labels add: one page is listed often in these files.
  var r = openPdf(pdf, limits)
  let pages = r.readPages
  let before = r.notes
  let labels = r.pageLabels(pages)
  doAssert labels.texts.len == pages.pageCount
  var added: seq[PdfNote] = @[]
  for noted in r.notes:
    if noted notin before:
      added.add noted
  result = (labels, added)

proc check(
    pdf, expected: string, notes: openArray[PdfNote] = [], limits = PdfLimits()
) =
  ## `expected` has the labels with a blank between each two.
  let (labels, noted) = read(pdf, limits)
  doAssert labels.texts.join(" ") == expected, "labels: " & labels.texts.join(" ")
  doAssert labels.fromFile
  doAssert noted == @notes, "noted: " & $noted

proc checkNums(count: int, nums, expected: string, notes: openArray[PdfNote] = []) =
  ## Object 4 is the tree with these `/Nums`. Object 5 is the number 2, 6 a range of small
  ## Roman numbers, 7 a prefix, 8 a style, 9 a real and 10 an array.
  check(
    fileWith(
      count,
      "/PageLabels 4 0 R",
      "<</Nums[" & nums & "]>>",
      "2",
      "<</S/r>>",
      "(far-)",
      "/A",
      "3.0",
      "[]",
    ),
    expected,
    notes,
  )

proc checkPlain(pdf: string, count: int, notes: openArray[PdfNote] = []) =
  ## The file says nothing of its own.
  let (labels, noted) = read(pdf)
  doAssert not labels.fromFile
  for i in 0 ..< count:
    doAssert labels.texts[i] == $(i + 1)
  doAssert noted == @notes, "noted: " & $noted

const
  EntryWrong = note(nkPageLabelEntry, 4)
  ListWrong = note(nkPageLabelList, 4)

block styles:
  checkNums(3, "0<</S/D>>", "1 2 3")
  checkNums(4, "0<</S/R>>", "I II III IV")
  checkNums(4, "0<</S/r>>", "i ii iii iv")
  checkNums(3, "0<</S/A>>", "A B C")
  checkNums(3, "0<</S/a>>", "a b c")
  checkNums(3, "0 6 0 R 1<</S 8 0 R/P 7 0 R/St 5 0 R>>", "i far-B far-C")
  # Without a style the prefix stands alone, and without both there is nothing.
  checkNums(2, "0<</P(Cover)>>", "Cover Cover")
  checkNums(2, "0<</P(Cover)/St 5>>", "Cover Cover")
  checkNums(2, "0<<>>", " ")
  checkNums(2, "0<</S null/P null/St null>>", " ")
  # Another style is told.
  for wrong in ["/d", "/Roman", "(D)", "1", "/"]:
    checkNums(2, "0<</P(x)/S " & wrong & ">>", "x x", [EntryWrong])
  checkNums(1, "0<</P(x)/S 7 0 R>>", "x", [note(nkPageLabelEntry, 7)])
  # An entry that is wrong in a range of its own is told by the number of the range.
  let own = fileWith(1, "/PageLabels<</Nums[0 4 0 R]>>", "<</S/x/P(y)>>")
  check(own, "y", [EntryWrong])

block starts:
  checkNums(2, "0<</S/D/St 1>>", "1 2")
  checkNums(2, "0<</S/D/St 5>>", "5 6")
  checkNums(2, "0<</S/D/P(A-)/St 7>>", "A-7 A-8")
  # Below 1 there is only the prefix.
  checkNums(3, "0<</S/D/P(p)/St 0>>", "p p1 p2")
  checkNums(4, "0<</S/r/P(p)/St -2>>", "p p p pi")
  checkNums(3, "0<</S/A/P(p)/St 0>>", "p pA pB")
  checkNums(1, "0<</S/D/P(p)/St -9223372036854775808>>", "p")
  # A whole real is taken.
  checkNums(2, "0<</S/D/St 9 0 R>>", "3 4")
  for wrong in ["1.5", "(3)", "/3", "[3]", "1" & "0".repeat(300) & ".0"]:
    checkNums(2, "0<</S/D/St " & wrong & ">>", "1 2", [EntryWrong])
  checkNums(1, "0<</S/D/St 10 0 R>>", "1", [note(nkPageLabelEntry, 10)])
  # Large ones do not overflow.
  checkNums(2, "0<</S/D/St 2147483648>>", "2147483648 2147483649")
  checkNums(
    2, "0<</S/D/St 9223372036854775805>>", "9223372036854775805 9223372036854775806"
  )
  checkNums(3, "0<</S/D/St 9223372036854775807>>", "1 2 3", [EntryWrong])

block prefixes:
  # PDFDocEncoding, UTF-16 and UTF-8 with its mark.
  checkNums(1, "0<</P<E92D80>>>", "é-•")
  checkNums(1, "0<</P<FEFF4E2D002D>/S/D>>", "中-1")
  checkNums(1, "0<</P<FFFE2D4E>/S/D>>", "中1")
  checkNums(1, "0<</P<EFBBBFC3A92D>/S/D>>", "é-1")
  checkNums(1, "0<</P<FEFFD800>/S/D>>", "\u{FFFD}1", [EntryWrong])
  for wrong in ["/x", "42", "[(x)]"]:
    checkNums(2, "0<</S/D/P " & wrong & ">>", "1 2", [EntryWrong])
  checkNums(1, "0<</S/D/P 5 0 R>>", "1", [note(nkPageLabelEntry, 5)])

block keys:
  # In any order. The later of two for one page counts.
  checkNums(4, "2<</S/A>>0<</S/r>>", "i ii A B")
  checkNums(3, "0<</S/A>>1<</S/r>>0<</S/D>>", "1 i ii", [note(nkPageLabelRepeated, 4)])
  # A range past the last page labels nothing.
  checkNums(2, "0<</S/r>>2<</S/x>>99<</S/D>>9223372036854775807<<>>", "i ii")
  # A whole real is taken, and objects may be shared.
  checkNums(4, "0 6 0 R 5 0 R 6 0 R", "i ii i ii")
  checkNums(3, "0<</S/r>>1.0<</S/D>>", "i 1 2")
  for wrong in ["-1", "-2.0", "(1)", "/1", "1.5", "null"]:
    checkNums(3, "0<</S/r>>" & wrong & "<</S/D>>", "i ii iii", [ListWrong])
  checkNums(2, "0<</S/r>>10 0 R<</S/D>>", "i ii", [note(nkPageLabelList, 10)])
  # The odd one is left out.
  checkNums(3, "0<</S/r>>1", "i ii iii", [ListWrong])
  # What is no range does not take the place of one.
  for wrong in ["null", "42", "(D)", "/D", "[/D]"]:
    checkNums(3, "0<</S/r>>1 " & wrong, "i ii iii", [ListWrong])
    checkNums(2, "0<</S/r>>0 " & wrong, "i ii", [ListWrong])
  checkNums(2, "0<</S/r>>1 10 0 R", "i ii", [note(nkPageLabelList, 10)])

block firstPagesWithoutRange:
  checkNums(5, "3<</S/r>>", "1 2 3 i ii")
  checkNums(3, "2<</S/D/P(x)/St 7>>", "1 2 x7")

block nothingOfItsOwn:
  checkPlain(fileWith(12, ""), 12)
  checkPlain(fileWith(3, "/PageLabels null"), 3)
  checkPlain(fileWith(3, "/PageLabels 99 0 R"), 3)
  checkPlain(fileWith(3, "/PageLabels<<>>"), 3)
  checkPlain(fileWith(3, "/PageLabels<</Nums[]>>"), 3)
  checkPlain(fileWith(3, "/PageLabels<</Nums[3<</S/r>>]>>"), 3)
  checkPlain(fileWith(3, "/PageLabels 42"), 3, [note(nkPageLabelList, 1)])
  checkPlain(fileWith(3, "/PageLabels 4 0 R", "[]"), 3, [ListWrong])
  checkPlain(fileWith(3, "/PageLabels 4 0 R", "<<"), 3, [note(nkObjectUnreadable, 4)])
  # A file without pages has no labels.
  checkPlain(fileWith(0, "/PageLabels<</Nums[0<</S/r>>]>>"), 0)

block nodes:
  # Nested, and with /Limits that lie.
  check(
    fileWith(
      5, "/PageLabels 4 0 R", "<</Kids[5 0 R 6 0 R]/Limits[8 9]>>",
      "<</Kids[<</Nums[3<</S/A>>]/Limits[0 0]>>]/Limits[7 2]>>",
      "<</Limits(x)/Nums[0<</S/r>>]>>",
    ),
    "i ii iii A B",
  )
  # A node with both, one without either, and later ones that count.
  check(
    fileWith(
      3, "/PageLabels 4 0 R", "<</Nums[0<</S/r>>]/Kids[5 0 R 6 0 R]>>", "<<>>",
      "<</Nums[0<</S/a>>]>>",
    ),
    "a b c",
    [note(nkPageLabelRepeated, 6)],
  )
  # Circles, and a node, an array of kids and one of ranges listed twice.
  for kids in ["[4 0 R 5 0 R]", "[5 0 R 4 0 R]"]:
    check(
      fileWith(
        2,
        "/PageLabels 4 0 R",
        "<</Kids" & kids & ">>",
        "<</Nums[0<</S/r>>]/Kids[4 0 R]>>",
      ),
      "i ii",
      [note(nkPageLabelRepeated, 4)],
    )
  check(
    fileWith(2, "/PageLabels 4 0 R", "<</Kids[5 0 R 5 0 R]>>", "<</Nums[0<</S/r>>]>>"),
    "i ii",
    [note(nkPageLabelRepeated, 5)],
  )
  check(
    fileWith(
      2, "/PageLabels 4 0 R", "<</Kids 5 0 R/Nums 6 0 R>>",
      "[<</Kids 5 0 R/Nums 6 0 R>>]", "[0<</S/r>>]",
    ),
    "i ii",
    [note(nkPageLabelRepeated, 6), note(nkPageLabelRepeated, 5)],
  )
  # The same node by way of another reference does not count again as the later one.
  check(
    fileWith(
      2, "/PageLabels 4 0 R", "<</Kids[5 0 R 6 0 R 7 0 R]>>", "<</Nums[0<</S/r>>]>>",
      "<</Nums[0<</S/A>>]>>", "5 0 R",
    ),
    "A B",
    [note(nkPageLabelRepeated, 6), note(nkPageLabelRepeated, 5)],
  )
  # What is no node or no array loses nothing else.
  for (wrong, num) in [("42", 4'i32), ("null", 4), ("6 0 R", 6)]:
    check(
      fileWith(
        2,
        "/PageLabels 4 0 R",
        "<</Kids[" & wrong & " 5 0 R]>>",
        "<</Nums[0<</S/r>>]>>",
        "(x)",
      ),
      "i ii",
      [note(nkPageLabelList, num)],
    )
  check(
    fileWith(2, "/PageLabels 4 0 R", "<</Nums 42/Kids[5 0 R]>>", "<</Nums[0<</S/r>>]>>"),
    "i ii",
    [ListWrong],
  )
  # A node that breaks off.
  check(
    fileWith(
      2, "/PageLabels 4 0 R", "<</Kids[5 0 R 6 0 R]>>", "<</Nums[0<<",
      "<</Nums[0<</S/r>>]>>",
    ),
    "i ii",
    [note(nkObjectUnreadable, 5), note(nkPageLabelList, 5)],
  )

block manyKids:
  # Each kid has the range of one page.
  const Count = 100_000
  var kids = ""
  var nodes = newSeqOfCap[string](Count + 1)
  nodes.add ""
  for i in 0 ..< Count:
    kids.add $(i + 5) & " 0 R "
    nodes.add "<</Nums[" & $i & "<</S/D/P(p)/St " & $(i + 7) & ">>]>>"
  nodes[0] = "<</Kids[" & kids & "]>>"
  let pdf = fileWith(Count, "/PageLabels 4 0 R", nodes)
  let started = cpuTime()
  let (labels, notes) = read(pdf)
  doAssert cpuTime() - started < 30, "the tree was read more than once"
  doAssert notes.len == 0
  for i in 0 ..< Count:
    doAssert labels.texts[i] == "p" & $(i + 7)

block deepTreeOnASmallStack:
  # Each node stands below the one before.
  const Levels = 100_000
  proc readDeep(isRight: ptr bool) {.thread.} =
    {.cast(gcsafe).}:
      var nodes = newSeqOfCap[string](Levels)
      for i in 0 ..< Levels - 1:
        nodes.add "<</Kids[" & $(i + 5) & " 0 R]>>"
      nodes.add "<</Nums[0<</S/r>>]>>"
      let (labels, notes) = read(fileWith(2, "/PageLabels 4 0 R", nodes))
      isRight[] = labels.texts == @["i", "ii"] and notes.len == 0

  var isRight = false
  var thread: Thread[ptr bool]
  createThread(thread, readDeep, addr isRight)
  joinThread(thread)
  doAssert isRight

# Large numbers and the limits.

func only(entries: string): string =
  fileWith(3, "/PageLabels 4 0 R", "<</Nums[2<<" & entries & ">>]>>")

block largeNumbers:
  check(only("/S/R/St 3999"), "1 2 MMMCMXCIX")
  check(only("/S/R/St 4000"), "1 2 MMMM")
  check(only("/S/r/St 4949"), "1 2 mmmmcmxlix")
  check(only("/S/R/St 1000000"), "1 2 " & "M".repeat(1000))
  check(only("/S/A/St 26"), "1 2 Z")
  check(only("/S/A/St 27"), "1 2 AA")
  check(only("/S/a/St 78"), "1 2 zzz")

block longLabels:
  let long = [note(nkPageLabelLong, 4)]
  # The page has its own number then, and nothing of this size is built.
  check(only("/S/A/P(p)/St 1000000"), "1 2 3", long)
  check(only("/S/a/St 2147483648"), "1 2 3", long)
  check(only("/S/A/St 9223372036854775800"), "1 2 3", long)
  check(only("/S/R/St 9223372036854775800"), "1 2 3", long)
  # Just as long as allowed, and one byte longer.
  let ten = PdfLimits(maxPageLabelBytes: 10)
  check(only("/S/A/St 260"), "1 2 ZZZZZZZZZZ", limits = ten)
  check(only("/S/A/St 261"), "1 2 3", long, ten)
  check(only("/S/A/P(p)/St 234"), "1 2 pZZZZZZZZZ", limits = ten)
  check(only("/S/A/P(p)/St 235"), "1 2 3", long, ten)
  check(only("/S/R/St 10000"), "1 2 MMMMMMMMMM", limits = ten)
  check(only("/S/R/St 10001"), "1 2 3", long, ten)
  check(only("/S/D/P(12345)/St 12345"), "1 2 1234512345", limits = ten)
  check(only("/S/D/P(12345)/St 123456"), "1 2 3", long, ten)
  check(only("/P(1234567890)"), "1 2 1234567890", limits = ten)
  check(only("/P(12345678901)"), "1 2 3", long, ten)
  check(only("/P(12345678901)/S/D/St 0"), "1 2 3", long, ten)

block everythingLimited:
  proc limited(pdf: string, bytes: int) =
    var limit = ""
    try:
      discard read(pdf, PdfLimits(maxTargetBytes: bytes))
    except PdfLimitError as error:
      limit = error.limit
    doAssert limit == "maxTargetBytes", "the labels were read without a limit"

  const Large = 100_000
  let long = "(" & "x".repeat(Large) & ")"
  # The labels: of many pages with one prefix, and without any range.
  limited(
    fileWith(2000, "/PageLabels<</Nums[0<</P(" & "x".repeat(1000) & ")>>]>>"), 1_000_000
  )
  limited(fileWith(1000, ""), 1000 * sizeof(string))
  # What many ranges look up: one object as start, style, prefix, range or key.
  for entry in ["<</St 4 0 R>>", "<</S 4 0 R>>", "<</P 4 0 R>>", "4 0 R"]:
    var nums = ""
    for i in 0 ..< 20:
      nums.add $i & " " & entry & " "
    limited(fileWith(20, "/PageLabels<</Nums[" & nums & "]>>", long), 1_000_000)
  limited(
    fileWith(1, "/PageLabels<</Nums[" & "4 0 R 0 ".repeat(20) & "]>>", long), 1_000_000
  )
  # One large object that is no prefix: only looking it up is counted.
  var nums = ""
  for i in 0 ..< 20:
    nums.add $i & "<</P 4 0 R>>"
  limited(
    fileWith(20, "/PageLabels<</Nums[" & nums & "]>>", "[" & "0 ".repeat(Large) & "]"),
    1_000_000,
  )
  # A bullet takes one byte in the file, and three as UTF-8.
  let bullets = "<</Nums[0<</P(" & "\x80".repeat(Large) & ")>>]>>"
  limited(fileWith(1, "/PageLabels 4 0 R", bullets), 4 * Large)

block withoutCatalog:
  var whole = openPdf(fileWith(1, ""))
  let pages = whole.readPages
  var r = openPdf(fileOf(["42"]))
  doAssertRaises PdfSyntaxError:
    discard r.pageLabels(pages)

block protectedFile:
  let lock = dict(sample("aes128").encrypt)
  let key = EncryptParams(
    v: 4,
    r: 4,
    keyBits: 128,
    p: int32(lock["P"].intVal),
    o: lock["O"].strVal,
    u: lock["U"].strVal,
    id0: FileId,
    encryptMetadata: true,
  ).fileKey("user").get
  let plain = "\xFE\xFF\x4E\x2D\x00-"
  let locked = key.encrypt(
    cmAesV2, 4, 0, plain.toOpenArrayByte(0, plain.high), default(array[16, byte])
  )
  let id = "<" & FileId.toHex & ">"
  let pdf = fileOf(
    [
      "<</Type/Catalog/Pages 2 0 R/PageLabels 4 0 R>>",
      "<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 9 9]>>",
      "<</Type/Page/Parent 2 0 R>>",
      "<</Nums[0<</S/r/P<" & locked.toHex & ">>>]>>",
    ],
    "<</Root 1 0 R/ID[" & id & id & "]/Encrypt " & sample("aes128").encrypt & ">>",
  )
  var r = openPdf(pdf, password = "user")
  let labels = r.pageLabels(r.readPages)
  doAssert labels.texts == @["中-i"] and r.notes.len == 0, $labels & $r.notes

# Random trees against a plain model, and against qpdf.

type Range = object
  first: int ## Can lie past the last page.
  style: string ## As in the file, or empty.
  prefix: string
  start: int

func modelNumber(style: string, number: int): string =
  ## Written another way than in the library.
  if number < 1:
    return ""
  case style
  of "D":
    result = $number
  of "A", "a":
    var left = number
    while left > 0:
      result.add char(ord(style[0]) + (number - 1) mod 26)
      left -= 26
  of "R", "r":
    const
      Hundreds = ["", "C", "CC", "CCC", "CD", "D", "DC", "DCC", "DCCC", "CM"]
      Tens = ["", "X", "XX", "XXX", "XL", "L", "LX", "LXX", "LXXX", "XC"]
      Ones = ["", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX"]
    for _ in 1 .. number div 1000:
      result.add 'M'
    result.add Hundreds[number div 100 mod 10] & Tens[number div 10 mod 10] &
      Ones[number mod 10]
    if style == "r":
      result = strutils.toLowerAscii(result)

func model(ranges: seq[Range], count: int): seq[string] =
  ## Asks all ranges for each page.
  for page in 0 ..< count:
    var best = Range(first: -1)
    for one in ranges:
      if one.first <= page and one.first >= best.first:
        best = one
    if best.first < 0:
      result.add $(page + 1)
    else:
      result.add best.prefix & modelNumber(best.style, best.start + page - best.first)

func hexText(text: string): string =
  "<" & encodeTextString(text).toHex & ">"

func inFile(one: Range): string =
  result = $one.first & "<<"
  if one.style.len > 0:
    result.add "/S/" & one.style
  if one.prefix.len > 0:
    result.add "/P" & hexText(one.prefix)
  if one.start != 1:
    result.add "/St " & $one.start
  result.add ">>"

proc addTree(
    rand: var Rand, objects: var seq[string], ranges: openArray[Range], depth = 0
): int =
  ## Adds a node with all below it, and returns its number. The limits are right when the
  ## ranges are in order.
  let at = objects.len
  objects.add ""
  var node = "<<"
  if depth > 0 and ranges.len > 0:
    node.add "/Limits[" & $ranges[0].first & " " & $ranges[^1].first & "]"
  if ranges.len > 1 and depth < 5 and rand.rand(2) > 0:
    node.add "/Kids["
    var first = 0
    while first < ranges.len:
      let next = min(first + 1 + rand.rand(ranges.len - 1), ranges.len)
      node.add $rand.addTree(objects, ranges.toOpenArray(first, next - 1), depth + 1) &
        " 0 R "
      first = next
  else:
    node.add "/Nums["
    for one in ranges:
      node.add inFile(one)
  objects[at] = node & "]>>"
  result = at + 4

proc treeFile(rand: var Rand, count: int, ranges: openArray[Range]): string =
  var objects: seq[string] = @[]
  discard rand.addTree(objects, ranges)
  # qpdf wants each page to be an object of its own.
  let own = objects.len + 4
  var kids = ""
  for i in 0 ..< count:
    kids.add $(own + i) & " 0 R "
    objects.add "<</Type/Page/Parent 2 0 R/MediaBox[0 0 9 9]>>"
  result = fileOf(
    @[
      "<</Type/Catalog/Pages 2 0 R/PageLabels 4 0 R>>",
      "<</Type/Pages/Kids[" & kids & "]/Count " & $count & ">>",
      "null",
    ] & objects,
    "<</Root 1 0 R/Size " & $(objects.len + 4) & ">>",
  )

proc randomRange(rand: var Rand, count: int): Range =
  Range(
    first: rand.rand(count + 2),
    style: rand.sample(["", "D", "R", "r", "A", "a"]),
    prefix: rand.sample(["", "", "A-", "Übersicht ", "中", "(\\"]),
    start: rand.sample([1, 1, 1, 0, -3, 25, 3998, rand.rand(5000)]),
  )

type ShortReads = ref object of Stream
  inner: Stream

proc shortRead(s: Stream, buffer: pointer, bufLen: int): int =
  # At most 3 bytes a read, as a pipe on Windows gives them.
  ShortReads(s).inner.readData(buffer, min(bufLen, 3))

proc readToEnd(stream: Stream): string =
  ## `readAll` stops at the first short read, and a pipe on Windows gives one before its end.
  var piece = stream.readStr(4096)
  while piece.len > 0:
    result.add piece
    piece = stream.readStr(4096)

proc qpdfRanges(tool, path: string): seq[Range] =
  # Exit 3 only reports warnings about the small files, so it is not a failure.
  let process = startProcess(
    tool,
    args = ["--no-warn", "--warning-exit-0", "--json=1", "--json-key=pagelabels", path],
    options = {},
  )
  let output = process.outputStream.readToEnd()
  let code = process.waitForExit()
  process.close()
  doAssert code == 0, "qpdf exit " & $code & "\n" & output
  for item in parseJson(output)["pagelabels"]:
    let label = item["label"]
    result.add Range(
      first: item["index"].getInt,
      style: label{"/S"}.getStr.strip(trailing = false, chars = {'/'}),
      prefix: label{"/P"}.getStr,
      start: label{"/St"}.getInt(1),
    )

block shortReads:
  # Output that comes in short pieces is read whole: readToEnd goes on past each short read.
  let text = "a short read is no end of the output\n"
  let stream = ShortReads(readDataImpl: shortRead, inner: newStringStream(text))
  doAssert stream.readToEnd() == text, "readToEnd cut the output"

block qpdfExitCodes:
  # Fake qpdf scripts, so POSIX only: exit 4 unless --no-warn and exit 3 unless
  # --warning-exit-0 are given (a warning is no failure), and exit 2 always (an error is
  # one). Each prints a valid answer.
  when defined(posix):
    let dir = createTempDir("tdocpagelabels", "")
    let warns = dir / "warns"
    writeFile(
      warns,
      "#!/bin/sh\ncase \" $* \" in *\" --no-warn \"*) ;; *) exit 4 ;; esac\n" &
        "case \" $* \" in *\" --warning-exit-0 \"*) ;; *) exit 3 ;; esac\n" &
        "echo '{\"pagelabels\": []}'\n",
    )
    let fails = dir / "fails"
    writeFile(fails, "#!/bin/sh\necho '{\"pagelabels\": []}'\nexit 2\n")
    for script in [warns, fails]:
      setFilePermissions(script, {fpUserExec, fpUserRead, fpUserWrite})
    doAssert qpdfRanges(warns, "unused.pdf").len == 0,
      "a warning of qpdf failed the test"
    doAssertRaises(AssertionDefect):
      discard qpdfRanges(fails, "unused.pdf")
    removeDir(dir)

block randomTrees:
  var rand = initRand(20261225)
  let tool = findExe("qpdf")
  if tool.len == 0:
    echo "Skipping qpdf (absent)"
  let dir = createTempDir("tdocpagelabels", "")
  let path = dir / "labels.pdf"
  for turn in 1 .. 500:
    let count = 1 + rand.rand(39)
    var ranges: seq[Range] = @[]
    for _ in 0 .. rand.rand(12):
      ranges.add rand.randomRange(count)
    let (labels, _) = read(rand.treeFile(count, ranges))
    let expected = model(ranges, count)
    doAssert labels.texts == expected,
      "tree " & $turn & ": " & $labels.texts & " and not " & $expected
    if tool.len > 0:
      # qpdf needs the ranges in order, one for each page, and one for the first page.
      var tidy: seq[Range] = @[]
      for first in 0 ..< count:
        for one in ranges:
          if one.first == first or first == 0 and tidy.len == 0:
            if tidy.len == 0 or tidy[^1].first < first:
              tidy.add one
              tidy[^1].first = first
      let pdf = rand.treeFile(count, tidy)
      writeFile(path, pdf)
      let (ours, notes) = read(pdf)
      doAssert notes.len == 0 and ours.texts == model(tool.qpdfRanges(path), count),
        "qpdf differs on tree " & $turn
  removeDir(dir)

block cutAnywhere:
  # Only a PDF error may stop the reading, wherever the file ends or a byte is wrong.
  let whole = fileWith(
    3, "/PageLabels 4 0 R", "<</Kids[5 0 R]>>",
    "<</Nums[0<</S/r/P(a)>>2<</S/A/St 9>>]>>",
  )
  proc readAny(pdf: string) =
    try:
      let (labels, _) = read(pdf)
      for text in labels.texts:
        doAssert validateUtf8(text) == -1
    except PdfError:
      discard

  for size in 0 .. whole.len:
    readAny(whole[0 ..< size])
  for i in 0 ..< whole.len:
    for wrong in ['\0', '0', '9', '/', '<', '[']:
      var other = whole
      other[i] = wrong
      readAny(other)
