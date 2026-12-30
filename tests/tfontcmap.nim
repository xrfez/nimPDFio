## The blocks passedOver, unusedBlock, oneDamage and parents first failed while the reader
## kept a list of faults in place of telling whatever it had not used; the rest with the
## module absent. Removing a check of cmap.nim fails as below: what it kept out is then
## taken as content, or is lost untold.
## removed backwards range (cmap.nim:282): failed with map.repaired (test:267)
## removed mixed-length range (cmap.nim:281): failed with map.repaired (test:267)
## removed code length 1..4 (cmap.nim:252): failed with map.repaired (test:267)
## removed space length 1..4 (cmap.nim:294): failed with index 4 not in 0 .. 3 (test:286)
## removed space lengths equal (cmap.nim:294): failed with map.repaired (test:287)
## removed space byte order (cmap.nim:299): failed with map.repaired (test:287)
## removed space cap (cmap.nim:300): failed with map.repaired (test:451)
## removed space cap with parent (cmap.nim:634): failed with not full.cut(" ... (test:455)
## removed dropped space of a parent (cmap.nim:637): failed with not child. ... (test:456)
## removed guess with a parent (cmap.nim:638): failed with guessing.cut("A" ... (test:218)
## removed guessed space (cmap.nim:608): failed with one.repaired (test:236)
## removed entry limit (cmap.nim:269): failed with refusedBy(body, 1, 100) ... (test:489)
## removed text limit (cmap.nim:366): failed with refusedBy(text, 10, 2) == ... (test:492)
## removed number cap (cmap.nim:311): failed with map.repaired (test:272)
## removed number digits (cmap.nim:309): failed with map.repaired (test:272)
## removed bad CID (cmap.nim:329): failed with map.repaired (test:272)
## removed cut CID (cmap.nim:329): failed with map.cid(code(0)).get(1234) = ... (test:469)
## removed CID room (cmap.nim:332): failed with clipped.cid(code(1)) == som ... (test:284)
## removed clipped range told (cmap.nim:331): failed with clipped.repaired (test:283)
## removed odd digit told (cmap.nim:246): failed with map.repaired (test:287)
## removed one-byte text told (cmap.nim:363): failed with child.withParent( ... (test:215)
## removed lone surrogate (cmap.nim:353): failed with map.repaired (test:267)
## removed odd UTF-16 (cmap.nim:345): failed with index 3 not in 0 .. 2 (test:266)
## removed bad string gives nothing (cmap.nim:242): failed with map.repaire ... (test:303)
## removed non-hex byte (cmap.nim:106): failed with map.repaired and map.te ... (test:303)
## removed unended hex (cmap.nim:111): failed with read("begincmap " & Byte ... (test:304)
## removed unended literal (cmap.nim:130): failed with read(inMap("") & " ( ... (test:294)
## removed array past range (cmap.nim:401): failed with map.text(code(5)) = ... (test:281)
## removed array strings stored (cmap.nim:399): failed with map.repaired (test:267)
## removed array length (cmap.nim:399): failed with map.repaired (test:280)
## removed array of a bad range (cmap.nim:416): failed with map.repaired (test:267)
## removed range target is a string (cmap.nim:417): failed with map.repaire ... (test:303)
## removed char target is a string (cmap.nim:380): failed with map.text(cod ... (test:269)
## removed entry starts with a string (cmap.nim:421): failed with map.text( ... (test:268)
## removed every entry stored (cmap.nim:447): failed with map.repaired (test:267)
## removed own end word (cmap.nim:445): failed with map.repaired (test:267)
## removed notdef end word (cmap.nim:461): failed with read(inMap(body)).re ... (test:360)
## removed notdef stops at a name (cmap.nim:460): failed with map.wmode == ... (test:382)
## removed second begincmap (cmap.nim:474): failed with read(inMap(body)).r ... (test:360)
## removed endcmap inside (cmap.nim:477): failed with read(whole).repaired (test:369)
## removed usecmap name (cmap.nim:480): failed with read(inMap(body)).repaired (test:293)
## removed usecmap empty name (cmap.nim:482): failed with read(inMap("/ use ... (test:223)
## removed second usecmap (cmap.nim:482): failed with two.usecmap == name a ... (test:222)
## removed unknown word inside (cmap.nim:491): failed with read(inMap(body) ... (test:360)
## removed word outside not judged (cmap.nim:491): failed with not read(who ... (test:340)
## removed CIDSystemInfo word (cmap.nim:486): failed with not read(whole).r ... (test:340)
## removed WMode range (cmap.nim:500): failed with odd.wmode == 0 and odd.r ... (test:191)
## /WMode left last after its number: `taken.usecmap == ""` WMode (writingMode)
## removed WMode value (cmap.nim:513): failed with odd.wmode == 0 and odd.r ... (test:191)
## removed hex string outside a block (cmap.nim:519): failed with read(inMa ... (test:360)
## removed brace or > inside (cmap.nim:520): failed with read(inMap(body)). ... (test:293)
## removed brace outside not judged (cmap.nim:520): failed with not read(wh ... (test:340)
## removed bad string outside a block (cmap.nim:522): failed with read(inMa ... (test:293)
## removed passed over told (cmap.nim:600): failed with odd.wmode == 0 and ... (test:191)
## removed missing endcmap (cmap.nim:600): failed with read(whole).repaired (test:369)
## removed nothing there (cmap.nim:595): failed with expected PdfSyntaxError (test:465)
## removed counted surrogate/top (cmap.nim:726): failed with map.text(code( ... (test:174)
## removed counted empty (cmap.nim:721): failed with value out of range: -1 ... (test:179)
## removed entry end (cmap.nim:703): failed with map.cid(code(0x44, 2)).isNone (test:125)
## removed string bounds (cmap.nim:675): failed with index -1 not in 0 .. 0 (test:106)
import std/[assertions, options, sequtils, strutils, unicode]
import nimPDFio/[limits, objects]
import nimPDFio/fonts/cmap
import ./fuzz/fcmap

func toBytes(s: string): seq[byte] =
  s.mapIt(byte(it))

proc read(s: string, maxEntries = 100_000, maxTextBytes = 1_000_000): CMap =
  parseCmap(s.toBytes, maxEntries, maxTextBytes)

func code(value: uint32, size = 1): CmapCode =
  CmapCode(value: value, size: size)

func cut(map: CMap, s: string): seq[(uint32, int, bool)] =
  let data = s.toBytes
  var pos = 0
  while pos < data.len:
    let c = map.nextCode(data, pos)
    result.add (c.value, c.size, c.valid)
    pos += c.size

func spaces(body: string): string =
  "begincmap begincodespacerange " & body & " endcodespacerange endcmap"

const Bytes = "1 begincodespacerange <00> <FF> endcodespacerange "

func inMap(body: string): string =
  ## A map with nothing to repair but what `body` holds.
  "begincmap " & Bytes & body & " endcmap"

block codeSpaces:
  let map = read(spaces("<00> <80> <8140> <9FFC> <E0000000> <E0FFFFFF>"))
  doAssert not map.repaired
  doAssert map.cut("A\x81\x40\xE0\x00\x00\x01") ==
    @[(0x41'u32, 1, true), (0x8140'u32, 2, true), (0xE0000001'u32, 4, true)]
  # No first byte fits: the shortest length. A second byte fails: that range's length.
  doAssert map.cut("\xF0AB") ==
    @[(0xF0'u32, 1, false), (0x41'u32, 1, true), (0x42'u32, 1, true)]
  doAssert map.cut("\x81\x20A") == @[(0x8120'u32, 2, false), (0x41'u32, 1, true)]
  doAssert map.cut("\x81") == @[(0x81'u32, 1, false)]
  doAssert map.nextCode(toBytes("A"), 1).size == 0
  doAssert map.nextCode(toBytes("A"), -1).size == 0

block furthestPartialMatch:
  let map = read(spaces("<8000> <80FF> <819000> <81AFFF> <81B00000> <81CFFFFF>"))
  doAssert map.cut("\x81\xB0\x00\x00")[0] == (0x81B00000'u32, 4, true)
  doAssert map.cut("\x81\x00\x00\x00")[0] == (0x810000'u32, 3, false)
  let two = read(spaces("<90> <90> <810000> <81FFFF>"))
  doAssert two.cut("\x81")[0] == (0x81'u32, 1, false)
  let further = read(spaces("<9000> <90FF> <81400000> <814000FF>"))
  doAssert further.cut("\x81\x40\x99\x99\x41")[0] == (0x81409999'u32, 4, false)

block cids:
  let map = read(
    "begincmap 1 begincidchar <41> 0 endcidchar " &
      "1 begincidrange <0041> <0043> 100 endcidrange endcmap"
  )
  doAssert map.cid(code(0x41)) == some(0)
  doAssert map.cid(code(0x41, 2)) == some(100)
  doAssert map.cid(code(0x43, 2)) == some(102)
  doAssert map.cid(code(0x44, 2)).isNone
  doAssert map.cid(code(0x40, 2)).isNone
  doAssert map.text(code(0x41)).isNone

block laterWins:
  let map = read(
    "begincidrange <00> <FF> 1000 <10> <1F> 2000 <18> <2F> 3000 endcidrange " &
      "begincidchar <10> 7 endcidchar"
  )
  for (at, cid) in {
    0x0F: 1015,
    0x10: 7,
    0x11: 2001,
    0x17: 2007,
    0x18: 3000,
    0x20: 3008,
    0x2F: 3023,
    0x30: 1048,
    0xFF: 1255,
  }:
    doAssert map.cid(code(uint32(at))) == some(cid), $at

block wideRange:
  let map = read("begincidrange <0000> <FFFF> 0 endcidrange", maxEntries = 1)
  doAssert map.cid(code(0xFFFF, 2)) == some(0xFFFF)

block unicodeText:
  let map = read(
    inMap(
      "beginbfchar <01> <00660069> <02> <D835DC00> <03> <> <04> (\\000A) endbfchar " &
        "beginbfrange <10> <12> <0061> <20> <22> [<0058> <00590059> <D835DC01>] " &
        "<30> <31> <0041D835DC00> endbfrange"
    )
  )
  doAssert not map.repaired
  doAssert map.text(code(1)) == some("fi")
  doAssert map.text(code(2)) == some("\u{1D400}")
  doAssert map.text(code(3)) == some("")
  doAssert map.text(code(4)) == some("A")
  doAssert map.text(code(0x12)) == some("c")
  doAssert map.text(code(0x21)) == some("YY")
  doAssert map.text(code(0x22)) == some("\u{1D401}")
  doAssert map.text(code(0x31)) == some("A\u{1D401}")
  doAssert map.text(code(0x13)).isNone
  doAssert map.cid(code(1)).isNone

block countingOutOfUnicode:
  let map = read("beginbfrange <0000> <FFFF> <D7FF> endbfrange")
  doAssert map.text(code(0, 2)) == some("\u{D7FF}")
  doAssert map.text(code(1, 2)).isNone
  doAssert map.text(code(0x801, 2)) == some("\u{E000}")
  let top = read(inMap("beginbfrange <00> <01> <DBFFDFFF> <10> <11> <> endbfrange"))
  doAssert top.text(code(0)) == some("\u{10FFFF}")
  doAssert top.text(code(1)).isNone
  doAssert top.text(code(0x11)).isNone
  doAssert not top.repaired

block escapes:
  let map =
    read(Bytes & "beginbfchar <01> (\\000\\n\\000\\)\\\r\n\\000\\101) endbfchar")
  doAssert map.text(code(1)) == some("\n)A")

block writingMode:
  doAssert read("begincmap endcmap").wmode == 0
  doAssert read("begincmap /WMode 1 def endcmap").wmode == 1
  let odd = read("begincmap /WMode 7 def endcmap")
  doAssert odd.wmode == 0 and odd.repaired
  doAssert read("begincmap /WMode def endcmap").repaired
  # The name before a number that was taken is no parent's.
  let taken = read("begincmap /WMode 0 usecmap endcmap")
  doAssert taken.usecmap == "" and taken.repaired, taken.usecmap

block parents:
  let parent = read(
    "begincmap /WMode 1 def begincodespacerange <00> <7F> endcodespacerange " &
      "begincidrange <00> <FF> 0 endcidrange beginbfchar <41> <0041> endbfchar endcmap"
  )
  let child = read(
    "begincmap /Base usecmap begincidchar <41> 500 endcidchar " &
      "beginbfchar <42> <0062> endbfchar endcmap"
  )
  doAssert child.usecmap == "Base" and parent.usecmap == ""
  doAssert not child.repaired
  let map = child.withParent(parent)
  doAssert map.cid(code(0x41)) == some(500)
  doAssert map.cid(code(0x40)) == some(0x40)
  doAssert map.text(code(0x41)) == some("A")
  doAssert map.text(code(0x42)) == some("b")
  doAssert map.wmode == 1 and not map.repaired
  doAssert child.cid(code(0x40)).isNone, "the child itself does not change"
  let wide = read("/Base usecmap begincodespacerange <8000> <80FF> endcodespacerange")
  doAssert wide.withParent(parent).cut("\x80\x01A") ==
    @[(0x8001'u32, 2, true), (0x41'u32, 1, true)]
  doAssert child.withParent(read(inMap("beginbfchar <00> <41> endbfchar"))).repaired
  # The parent has no code space either: the child still cuts by the guessed one.
  let guessing = child.withParent(read("begincmap endcmap"))
  doAssert guessing.cut("A")[0][2] and guessing.repaired
  # Of two parents the last is kept.
  for (body, name) in {"/A usecmap /B usecmap": "B", "/A usecmap / usecmap": ""}:
    let two = read(inMap(body))
    doAssert two.usecmap == name and two.repaired, body
  doAssert read(inMap("/ usecmap")).repaired

block identity:
  for (name, mode) in {"Identity-H": 0, "Identity-V": 1}:
    let map = predefinedCmap(name).get
    doAssert map.wmode == mode and not map.repaired
    doAssert map.cut("\x00\x41\xFF") == @[(0x41'u32, 2, true), (0xFF'u32, 1, false)]
    doAssert map.cid(code(0xFFFF, 2)) == some(0xFFFF)
    doAssert map.cid(code(0x41)).isNone
  doAssert predefinedCmap("90ms-RKSJ-H").isNone

block missingCodeSpace:
  let one = read("begincmap beginbfchar <0041> <0041> endbfchar endcmap")
  doAssert one.repaired
  doAssert one.cut("\x12\x34") == @[(0x1234'u32, 2, true)]
  let two = read("begincidrange <20> <7E> 1 <8140> <817E> 200 endcidrange")
  doAssert two.cut("A\x81\x40") == @[(0x41'u32, 1, true), (0x8140'u32, 2, true)]
  doAssert read("begincmap endcmap").cut("ab").len == 2

block wrongCounts:
  let map = read("999999999 beginbfchar <41> <0042> <43> <0044> endbfchar")
  doAssert map.text(code(0x43)) == some("D")

block leftOut:
  ## Each body has one fault and one good entry, `<7A>` to "z" and CID 9.
  const good = " <7A> "
  for body in [
    "beginbfrange <05> <04> <0041>" & good & "<7A> <007A> endbfrange",
    "beginbfrange <05> <04> [<0041> <0042>]" & good & "<7A> <007A> endbfrange",
    "beginbfrange <05> <04> []" & good & "<7A> <007A> endbfrange",
    "beginbfrange <05> <0006> <0041>" & good & "<7A> <007A> endbfrange",
    "beginbfrange <05> <05> [/a]" & good & "<7A> <007A> endbfrange",
    "beginbfchar <05> <D800>" & good & "<007A> endbfchar",
    "beginbfchar <05> <DC00>" & good & "<007A> endbfchar",
    "beginbfchar <05> <004100>" & good & "<007A> endbfchar",
    "beginbfchar <05> /a" & good & "<007A> endbfchar",
    "beginbfchar <0102030405> <0041>" & good & "<007A> endbfchar",
    "beginbfchar <> <0041>" & good & "<007A> endbfchar",
    "beginbfchar <0G> <0041>" & good & "<007A> endbfchar",
    "beginbfchar 5 " & good & "<007A> endbfchar",
    "beginbfchar" & good & "<007A> <05> endbfchar",
    "beginbfchar" & good & "<007A> endcidchar",
  ]:
    let map = read(inMap(body))
    doAssert map.repaired, body
    doAssert map.text(code(0x7A)) == some("z"), body
    doAssert map.text(code(5)).isNone, body
  for body in ["<05> 65536", "<05> -1", "<05> 1.5", "<0102030405> 1", "<05>"]:
    let map = read(inMap("begincidchar " & body & good & "9 endcidchar"))
    doAssert map.repaired, body
    doAssert map.cid(code(0x7A)) == some(9), body
    doAssert map.cid(code(5)).isNone, body
  for body in [
    "<05> <06> [<0041>]", "<05> <05> [<0041> <0042>]", "<05> <05> [<0041>",
    "<05> <06> [<0041> /a]",
  ]:
    let map = read(inMap("beginbfrange " & body & " endbfrange"))
    doAssert map.repaired, body
    doAssert map.text(code(5)) == some("A") and map.text(code(6)).isNone, body
  let clipped = read(inMap("begincidrange <00> <05> 65534 endcidrange"))
  doAssert clipped.repaired
  doAssert clipped.cid(code(1)) == some(65535) and clipped.cid(code(2)).isNone
  for body in ["<0> <FF>", "<05> <04>", "<00> <FFFF>", "<0000000000> <FFFFFFFFFF>"]:
    let map = read(spaces(body & " <7A> <7A>"))
    doAssert map.repaired, body
    doAssert map.cut("z")[0][2], body
  for body in [
    "usecmap", "beginbfchar <0> <0041> endbfchar", "beginbfchar <41> (A) endbfchar",
    "beginbfrange <05> <05> <41> endbfrange", "<0G>", "{", "}", ")", ">",
  ]:
    doAssert read(inMap(body)).repaired, body
  doAssert read(inMap("") & " (never closed").repaired

block damagedStrings:
  ## The digits of a damaged or cut string are not taken for its content.
  for body in [
    "beginbfchar <0G5> <0041> endbfchar", "beginbfchar <05> <00G41> endbfchar",
    "beginbfchar <05> <0041", "beginbfrange <05> <05> <0041",
  ]:
    let map = read(inMap(body))
    doAssert map.repaired and map.text(code(5)).isNone, body
  doAssert read("begincmap " & Bytes & "beginbfchar <05> <0041").text(code(5)).isNone
  let closed = read(inMap("beginbfrange <41> <41> <00G41> <42> <42> <0042> endbfrange"))
  doAssert closed.text(code(0x41)).isNone
  doAssert closed.text(code(0x42)) == some("B")
  doAssert closed.repaired

const
  Prologue = "/CIDInit /ProcSet findresource begin 12 dict begin begincmap "
  Epilogue =
    " endcmap CMapName currentdict /CMap defineresource pop end end %%EndResource"
  TightInfo =
    "CIDSystemInfo<</Registry (Adobe)/Ordering (UCS)/Supplement 0>> def " &
    "/CMapName /X def /CMapType 2 def\n"
  WideSpace = "1 begincodespacerange <0000> <FFFF> endcodespacerange "
  TwoChars = "2 beginbfchar <0003> <0020> <0011> <002E> endbfchar"

block writtenByPrograms:
  ## Forms that programs write have nothing to repair.
  for whole in [
    Prologue & TightInfo & WideSpace & TwoChars & Epilogue,
    Prologue & "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> " &
      "def /CMapName /X def /CMapType 2 def " & WideSpace & TwoChars & Epilogue,
    Prologue & TightInfo & WideSpace & "1 beginbfrange <0000> <FFFF> <0000> endbfrange" &
      Epilogue,
    "%!PS-Adobe-3.0 Resource-CMap\r%%DocumentNeededResources: ProcSet (CIDInit)\r" &
      Prologue & "/CIDSystemInfo 3 dict dup begin /Registry (Adobe) def " &
      "/Ordering (X) def /Supplement 1 def end def /CMapVersion 1.000 def " &
      "/UIDOffset 0 def /XUID [1 10 25335] def /WMode 0 def\r" & WideSpace &
      "1 beginnotdefrange <0000> <001F> 1 endnotdefrange " &
      "1 beginnotdefchar <0020> 1 endnotdefchar " &
      "100 begincidrange <0020> <007E> 1 endcidrange" & Epilogue,
    "/CIDInit/ProcSet findresource begin begincmap/CMapName/X def " &
      "begincodespacerange<00><FF>endcodespacerange " &
      "beginbfrange<41><42>[<0041><0042>]endbfrange endcmap",
    "{ pop } bind def " & inMap("/Base usecmap begincidchar <41> 5 endcidchar"),
  ]:
    doAssert not read(whole).repaired, whole

block passedOver:
  ## Each body loses an entry, a block or a parent that no entry reader ever sees.
  const entry = " <41> <0041> "
  for body in [
    "1beginbfchar" & entry & "endbfchar",
    "1 beginbfchr" & entry & "endbfchar",
    "1 BeginBfChar" & entry & "EndBfChar",
    "1 beginbfchar endbfchar" & entry & "endbfchar",
    "1 beginbfchar endbfchar" & entry,
    entry,
    "1 beginbfchar" & entry & "endbfchar endbfchar",
    "1 beginbfchar" & entry,
    "1 beginnotdefchar <01> 1" & entry & "endbfchar",
    "1 beginnotdefrange <00> <1F> 1 1 beginbfchar" & entry & "endbfchar",
    "/Other usecmp",
    "1 begincodespacerang <0000> <FFFF> endcodespacerange",
    "begincmap",
  ]:
    doAssert read(inMap(body)).repaired, body
  for whole in [
    "1 beginbfchr" & entry & "endbfchar " & inMap(""),
    inMap("") & " 1 beginbfchr" & entry & "endbfchar",
    Bytes & "endcmap begincmap",
    inMap("") & " endcmap",
    Bytes & "beginbfchar" & entry & "endbfchar",
    Bytes & "beginbfchar" & entry & "endbfchar endcmap",
  ]:
    doAssert read(whole).repaired, whole
  # A name that a CMap does not need may be anybody's: a misspelt /WMode is one.
  let misspelt = read(inMap("/WMod 1 def"))
  doAssert misspelt.wmode == 0 and not misspelt.repaired

block unusedBlock:
  ## What a damaged notdef block runs into is still read.
  let map = read(
    inMap(
      "beginnotdefrange <00> <1F> 1 /WMode 1 def /Base usecmap " &
        "beginbfchar <41> <0041> endbfchar"
    )
  )
  doAssert map.wmode == 1 and map.usecmap == "Base" and map.repaired
  doAssert map.text(code(0x41)) == some("A")

type Answers = object
  parent, vertical: string
  codes: seq[(uint32, int, bool)]
  cids: seq[Option[int]]
  texts: seq[Option[string]]

func answers(map: CMap): Answers =
  ## What a map says of itself, of a string, and of the codes near its entries.
  result = Answers(parent: map.usecmap, vertical: $map.wmode)
  result.codes = map.cut("\x00\x03\x00\x11\x20\x41\x81\x40\xFF\xFF")
  for size in 1 .. 2:
    for value in 0'u32 .. 0x50:
      for high in [0'u32, 0x8100]:
        result.cids.add map.cid(code(high + value, size))
        result.texts.add map.text(code(high + value, size))

iterator damages(chunks: seq[string]): tuple[fault: string, chunks: seq[string]] =
  ## `chunks` with one of them lost, doubled, glued to the next or short of a byte, or
  ## with the rest cut off. `fault` tells what the chunk became.
  for i, chunk in chunks:
    let before = chunks[0 ..< i]
    let after = chunks[i + 1 .. ^1]
    yield (chunk & " cut", before)
    yield (chunk & " lost", before & after)
    yield (chunk & " doubled", before & chunk & chunk & after)
    if after.len > 0:
      let glued = chunk & after[0]
      yield (glued, before & glued & after[1 .. ^1])
    for at in 0 .. chunk.high:
      let short = chunk[0 ..< at] & chunk[at + 1 .. ^1]
      yield (short, before & short & after)

block oneDamage:
  ## A sound map with one fault answers as before or says that it is repaired.
  var tried = 0
  var untold: seq[string]
  for whole in [
    Prologue & TightInfo & WideSpace & TwoChars & Epilogue,
    Prologue & "/Base usecmap /WMode 1 def " &
      "2 begincodespacerange <00> <80> <8140> <9FFC> endcodespacerange " &
      "1 begincidchar <41> 500 endcidchar 1 begincidrange <8140> <817E> 633 " &
      "endcidrange 1 beginnotdefrange <00> <1F> 1 endnotdefrange" & Epilogue,
    Prologue & "/CMapName /X def " & WideSpace & "2 beginbfrange <0003> <0005> <0041> " &
      "<0011> <0012> [ <0058> <00590059> ] endbfrange" & Epilogue,
  ]:
    let sound = read(whole)
    doAssert not sound.repaired, whole
    for (fault, chunks) in damages(strutils.splitWhitespace(whole)):
      let damaged = chunks.join(" ")
      if "begincmap" in damaged:
        inc tried
        let map = read(damaged)
        if not map.repaired and map.answers != sound.answers:
          untold.add fault
  doAssert tried > 900
  # What is left is a sound map too: another parent, a name that a CMap does not need,
  # another CID.
  doAssert untold ==
    @[
      "/Baseusecmap", "/ase", "/Bse", "/Bae", "/Bas", "usecmap lost", "/WMode lost",
      "/WMode1", "/Mode", "/Wode", "/WMde", "/WMoe", "/WMod", "00", "50", "50", "33",
      "63", "63",
    ], $untold

block tooManyCodeSpaces:
  let map = read(spaces("<01> <01> ".repeat(100) & "<02> <02>"))
  doAssert map.repaired
  doAssert not map.cut("\x02")[0][2]
  let child = read(spaces("<01> <01> ".repeat(100)))
  let full = child.withParent(read(spaces("<02> <02>")))
  doAssert not full.cut("\x02")[0][2]
  doAssert not child.repaired and full.repaired

block cutMaps:
  const whole =
    "begincmap 1 begincidrange <00> <10> 1234 endcidrange " &
    "1 beginbfrange <00> <01> [<0041> <0042>] endbfrange endcmap"
  for n in 0 ..< whole.len:
    let part = whole[0 ..< n]
    if n < "begincmap".len:
      doAssertRaises PdfSyntaxError:
        discard read(part)
    else:
      let map = read(part)
      doAssert map.cid(code(0)).get(1234) == 1234, part
      doAssert map.repaired, part

block nothingThere:
  for s in ["", "garbage << /A 1 >> [ ] { }", "% begincmap", "(begincmap)"]:
    doAssertRaises PdfSyntaxError:
      discard read(s)

block limits:
  proc refusedBy(s: string, maxEntries, maxTextBytes: int): string =
    try:
      discard read(s, maxEntries, maxTextBytes)
    except PdfLimitError as e:
      result = e.limit

  for body in [
    spaces("<00> <7F> <80> <FF>"), "begincidchar <01> 1 <02> 2 endcidchar",
    "beginbfrange <00> <01> [<0041> <0042>] endbfrange",
  ]:
    doAssert refusedBy(body, 2, 100) == ""
    doAssert refusedBy(body, 1, 100) == "maxEntries", body
  const text = "beginbfchar <01> <00410042> <02> <0043> endbfchar"
  doAssert refusedBy(text, 10, 3) == ""
  doAssert refusedBy(text, 10, 2) == "maxTextBytes"

block seeds:
  for seed in cmapSeeds():
    checkCmap(seed.toBytes)
