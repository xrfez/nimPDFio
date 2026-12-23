## First failed with the module absent. Removing a guard fails the block named for its
## rule: a range check admits a backwards or mixed-length range, a limit check lets a
## map pass its limit, the surrogate checks give invalid UTF-8, the token checks take
## cut or foreign bytes as content.
## removed backwards range (cmap.nim:280): tfontcmap failed with map.repaired (test:225)
## removed mixed-length range (cmap.nim:279): tfontcmap failed with map.repaired (test:225)
## removed code length 1..4 (cmap.nim:248): tfontcmap failed with map.repaired (test:225)
## removed space length 1..4 (cmap.nim:291): tfontcmap failed with index 4 not in 0 .. 3 (test:242)
## removed space lengths equal (cmap.nim:291): tfontcmap failed with map.repaired (test:243)
## removed space byte order (cmap.nim:296): tfontcmap failed with map.repaired (test:243)
## removed space cap (cmap.nim:297): tfontcmap failed with map.repaired (test:268)
## removed space cap with parent (cmap.nim:598): failed with not child.withParent (test:271)
## removed entry limit (cmap.nim:267): tfontcmap failed with refusedBy == "maxEntries" (test:304)
## removed text limit (cmap.nim:367): tfontcmap failed with refusedBy == "maxTextBytes" (test:307)
## removed number cap (cmap.nim:309): tfontcmap failed with map.repaired (test:230)
## removed number digits (cmap.nim:307): tfontcmap failed with map.repaired (test:230)
## removed bad or cut CID (cmap.nim:329): failed with cid(code(0)).get(1234) == 1234 (test:284)
## removed CID room (cmap.nim:334): failed with clipped.cid(code(1)) == some(65535) (test:240)
## removed lone surrogate (cmap.nim:354): tfontcmap failed with map.repaired (test:225)
## removed odd UTF-16 (cmap.nim:346): tfontcmap failed with map.repaired (test:225)
## removed bad string gives nothing (cmap.nim:237): tfontcmap failed with map.repaired (test:258)
## removed non-hex byte (cmap.nim:103): tfontcmap failed with map.repaired (test:258)
## removed unended hex (cmap.nim:108): tfontcmap failed with map.repaired (test:258)
## removed unended literal (cmap.nim:127): failed with read(Bytes & body).repaired (test:249)
## removed array past range (cmap.nim:402): tfontcmap failed with map.repaired (test:235)
## removed nothing there (cmap.nim:559): tfontcmap failed with expected PdfSyntaxError (test:289)
## removed counted surrogate/top (cmap.nim:685): failed with text(code(1, 2)).isNone (test:142)
## removed counted empty (cmap.nim:680): tfontcmap failed with value out of range: -1 (test:146)
## removed entry end (cmap.nim:662): tfontcmap failed with cid(code(0x44, 2)).isNone (test:94)
## removed string bounds (cmap.nim:634): tfontcmap failed with index -1 not in 0 .. 0 (test:75)
## removed WMode range (cmap.nim:471): failed with odd.wmode == 0 and odd.repaired (test:157)
## removed range target is a string (cmap.nim:420): tfontcmap failed with map.repaired (test:258)
## removed char target is a string (cmap.nim:381): failed with text(code(5)).isNone (test:227)
## removed usecmap name (cmap.nim:458): tfontcmap failed with read(Bytes & body).repaired (test:249)
## removed missing endcmap (cmap.nim:564): tfontcmap failed with map.repaired (test:285)
## removed bad range destination (cmap.nim:423): tfontcmap failed with closed.repaired (test:264)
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
    Bytes &
      "beginbfchar <01> <00660069> <02> <D835DC00> <03> <> <04> (\\000A) endbfchar " &
      "beginbfrange <10> <12> <0061> <20> <22> [<0058> <00590059> <D835DC01>] " &
      "<30> <31> <0041D835DC00> endbfrange"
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
  let top = read("beginbfrange <00> <01> <DBFFDFFF> <10> <11> <> endbfrange")
  doAssert top.text(code(1)).isNone
  doAssert top.text(code(0x11)).isNone

block escapes:
  let map =
    read(Bytes & "beginbfchar <01> (\\000\\n\\000\\)\\\r\n\\000\\101) endbfchar")
  doAssert map.text(code(1)) == some("\n)A")

block writingMode:
  doAssert read("begincmap endcmap").wmode == 0
  doAssert read("begincmap /WMode 1 def endcmap").wmode == 1
  let odd = read("begincmap /WMode 7 def endcmap")
  doAssert odd.wmode == 0 and odd.repaired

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
  doAssert child.withParent(
    read("beginbfrange <00> <> <41> endbfrange begincmap endcmap")
  ).repaired

block identity:
  for (name, mode) in {"Identity-H": 0, "Identity-V": 1}:
    let map = predefinedCmap(name).get
    doAssert map.wmode == mode and not map.repaired
    doAssert map.cut("\x00\x41\xFF") == @[(0x41'u32, 2, true), (0xFF'u32, 1, false)]
    doAssert map.cid(code(0xFFFF, 2)) == some(0xFFFF)
    doAssert map.cid(code(0x41)).isNone
  doAssert predefinedCmap("90ms-RKSJ-H").isNone

block missingCodeSpace:
  let one = read("beginbfchar <0041> <0041> endbfchar")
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
    let map = read(Bytes & body)
    doAssert map.repaired, body
    doAssert map.text(code(0x7A)) == some("z"), body
    doAssert map.text(code(5)).isNone, body
  for body in ["<05> 65536", "<05> -1", "<05> 1.5", "<0102030405> 1", "<05>"]:
    let map = read(Bytes & "begincidchar " & body & good & "9 endcidchar")
    doAssert map.repaired, body
    doAssert map.cid(code(0x7A)) == some(9), body
    doAssert map.cid(code(5)).isNone, body
  for body in ["<05> <06> [<0041>]", "<05> <05> [<0041> <0042>]"]:
    let map = read(Bytes & "beginbfrange " & body & " endbfrange")
    doAssert map.repaired, body
    doAssert map.text(code(5)) == some("A") and map.text(code(6)).isNone, body
  doAssert not read(Bytes & "beginbfchar <7A> <007A> endbfchar").repaired
  let clipped = read(Bytes & "begincidrange <00> <05> 65534 endcidrange")
  doAssert clipped.repaired
  doAssert clipped.cid(code(1)) == some(65535) and clipped.cid(code(2)).isNone
  for body in ["<0> <FF>", "<05> <04>", "<00> <FFFF>", "<0000000000> <FFFFFFFFFF>"]:
    let map = read(spaces(body & " <7A> <7A>"))
    doAssert map.repaired, body
    doAssert map.cut("z")[0][2], body
  for body in [
    "usecmap", "(never closed", "beginbfchar <0> <0041> endbfchar",
    "beginbfchar <41> (A) endbfchar",
  ]:
    doAssert read(Bytes & body).repaired, body

block damagedStrings:
  ## The digits of a damaged or cut string are not taken for its content.
  for body in [
    "beginbfchar <0G5> <0041> endbfchar", "beginbfchar <05> <00G41> endbfchar",
    "beginbfchar <05> <0041", "beginbfrange <05> <05> <0041",
  ]:
    let map = read(Bytes & body)
    doAssert map.repaired and map.text(code(5)).isNone, body
  # A closed bad hex destination. A missing code space would already set repaired.
  let closed =
    read(Bytes & "beginbfrange <41> <41> <00G41> <42> <42> <0042> endbfrange")
  doAssert closed.text(code(0x41)).isNone
  doAssert closed.text(code(0x42)) == some("B")
  doAssert closed.repaired

block tooManyCodeSpaces:
  let map = read(spaces("<01> <01> ".repeat(100) & "<02> <02>"))
  doAssert map.repaired
  doAssert not map.cut("\x02")[0][2]
  let child = read(spaces("<01> <01> ".repeat(100)))
  doAssert not child.withParent(read(spaces("<02> <02>"))).cut("\x02")[0][2]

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
