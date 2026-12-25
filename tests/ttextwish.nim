## Which style a font without a program wishes for, and which of the fonts handed over it
## gets. Before there was `text/fontwish`, this file did not compile.
##
## Each of these was then removed alone from src/, and the block named here failed:
##
## standardNames: that a standard name or alias gives its style, whatever its descriptor says
## wordsOfNames: each rule that cuts a name into words, that words written together count,
##   that a word inside a longer one does not, and that the mark of a subset is passed over
## descriptors: each flag, the weight, and reading them for simple and composite fonts
## choice: that more of the wished styles win, then fewer others, then the first
## pictorial: that Symbol and ZapfDingbats get the font with their letters
## chosenForEach: that each missing font gets its own choice, which the list names

import std/[assertions, sequtils, strformat, strutils]
import nimPDFio/[objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[interpret, list]
import nimPDFio/text/[font, fontwish]
import ./fuzz/[fdocpages, fdrawpage, ffontsfnt]

const
  B = {fsBold}
  I = {fsItalic}
  S = {fsSerif}
  F = {fsFixed}
  Plain: set[FaceStyle] = {}

block standardNames:
  for (name, styles) in {
    "Helvetica": Plain,
    "Times-Roman": S,
    "Courier": F,
    "Courier-Bold": F + B,
    "Courier-Oblique": F + I,
    "Courier-BoldOblique": F + B + I,
    "Helvetica-Bold": B,
    "Helvetica-Oblique": I,
    "Helvetica-BoldOblique": B + I,
    "Times-Bold": S + B,
    "Times-Italic": S + I,
    "Times-BoldItalic": S + B + I,
    "Symbol": Plain,
    "ZapfDingbats": Plain,
    "Arial": Plain,
    "ArialMT": Plain,
    "Arial,Bold": B,
    "ABCDEF+Arial-BoldMT": B,
    "TimesNewRomanPS": S,
    "TimesNewRomanPS-ItalicMT": S + I,
    "CourierNew": F,
  }:
    doAssert wishedStyles(name, 0, 0) == styles, name
    # The descriptor has no say: every flag and a bold weight change nothing.
    doAssert wishedStyles(name, 1 or 2 or 64 or (1 shl 18), 900) == styles, name

block wordsOfNames:
  for (name, styles) in {
    "": Plain,
    "Verdana": Plain,
    "Calibri": Plain,
    "Arial Narrow": Plain,
    "Qwertz-BoldItalic": B + I,
    "Qwertz,Bold": B,
    "Qwertz Oblique": I,
    "QwertzBold": B,
    "QwertzBoldMT": B,
    "QwertzMTBold": B,
    "QwertzBOLD": B,
    "Qwertz-BOLDITALIC": B + I,
    "qwertz-bold": B,
    "qwertz-bolditalic": B + I,
    "Qwertz-SemiBold": B,
    "Qwertz-Bold2": B,
    "Boldini": Plain,
    "Kobold": Plain,
    "Qwertz-Boldface": Plain,
    "Italica": Plain,
    "ITALIC+Qwertz": Plain,
    "ABCDEF+Qwertz-Italic": I,
  }:
    doAssert wishedStyles(name, 0, 0) == styles, name

block flagsAndWeights:
  doAssert wishedStyles("Verdana", 32, 0) == Plain
  doAssert wishedStyles("Verdana", 1, 0) == F
  doAssert wishedStyles("Verdana", 2, 0) == S
  doAssert wishedStyles("Verdana", 64, 0) == I
  doAssert wishedStyles("Verdana", 1 shl 18, 0) == B
  # Symbolic and Script say nothing of the style.
  doAssert wishedStyles("Verdana", 4 or 8, 0) == Plain
  doAssert wishedStyles("Verdana", 0, 699) == Plain
  doAssert wishedStyles("Verdana", 0, 700) == B
  doAssert wishedStyles("Qwertz-Bold", 32, 400) == B
  doAssert wishedStyles("Qwertz-Italic", 2, 700) == S + B + I

func fontDict(composite: bool, name, descriptor: string): string =
  let base =
    if name.len > 0:
      "/BaseFont/" & name
    else:
      ""
  if composite:
    &"<</Subtype/Type0{base}/Encoding/Identity-H/DescendantFonts[<<" &
      &"/Subtype/CIDFontType2{descriptor}>>]>>"
  else:
    &"<</Subtype/TrueType{base}{descriptor}>>"

proc loaded(dict: string): PdfFont =
  var r = openPdf(fileOf(["<</Type/Catalog>>", dict, "64", "<<>>"]))
  r.loadFont(toPdf(PdfRef(num: 2)))

block descriptors:
  for composite in [false, true]:
    for (entries, flags, weight, styles) in [
      ("/Flags 2/FontWeight 700", 2, 700.0, S + B),
      ("/Flags 3 0 R", 64, 0.0, I),
      ("/Flags 64.0/FontWeight 700.0", 64, 700.0, I + B),
      ("/Flags 64.5/FontWeight 699.5", 0, 699.5, Plain),
      ("/Flags -1/FontWeight -700", 0, -700.0, Plain),
      ("/Flags 1099511627776", 0, 0.0, Plain),
      ("/Flags/x/FontWeight/Bold", 0, 0.0, Plain),
      ("/Flags 4 0 R/FontWeight(900)", 0, 0.0, Plain),
      ("/Flags 9 0 R", 0, 0.0, Plain),
      ("", 0, 0.0, Plain),
    ]:
      let font =
        loaded(fontDict(composite, "Verdana", "/FontDescriptor<<" & entries & ">>"))
      doAssert font.flags == flags and font.fontWeight == weight,
        entries & " " & $font.flags & " " & $font.fontWeight
      doAssert wishedStyles(font.name, font.flags, font.fontWeight) == styles, entries
    let bare = loaded(fontDict(composite, "Verdana", ""))
    doAssert bare.flags == 0 and bare.fontWeight == 0

proc face(
    name: string, letters: openArray[(int, int)], styles: set[FaceStyle] = {}
): StandIn =
  var record = ""
  for c in name:
    record.add '\0'
    record.add c
  initStandIn(
    fontFile(
      @[
        (tag: "name", bytes: nameTable([(3, 1, 0x409, 6, record)])),
        (tag: "cmap", bytes: charTable(letters)),
      ] & glyphFontTables(
        ["", simpleGlyph(@[(0, 0, true), (9, 0, true), (0, 9, true)])]
      )
    ),
    styles,
  )

proc given(fonts: StandIns, dicts: openArray[string], text = "(A) Tj"): seq[string] =
  ## Draws a page that shows `text` in each of the fonts, and tells which each one got.
  var names, content = ""
  for i, dict in dicts:
    names.add &"/F{i} {dict}"
    content.add &"/F{i} 9 Tf {text} "
  var r = openPdf(pageFile(["BT " & content & "ET"], "<</Font<<" & names & ">>>>", []))
  let list = r.drawList(r.page(r.readPages, 0), fonts = fonts).list
  list.fonts.mapIt(it.standIn)

func simple(name: string, descriptor = ""): string =
  fontDict(false, name, "/Encoding/WinAnsiEncoding" & descriptor)

# Glyph 0 stands for no letter, so each character leads to glyph 1.
func letters(codes: openArray[int]): seq[(int, int)] =
  for code in codes:
    result.add (code, 1)

proc styled(name: string, styles: set[FaceStyle] = {}): StandIn =
  face(name, letters([0x41, 0x42]), styles)

block choice:
  let fonts =
    standIns(styled("Sans"), styled("Bold", B), styled("Serif", S), styled("Mono", F))
  let got = fonts.given(
    [
      simple("Arial"),
      simple("Times-Roman"),
      simple("Courier"),
      simple("Arial-BoldMT"),
      simple("Verdana"),
      simple("Verdana", "/FontDescriptor<</Flags 2>>"),
    ]
  )
  doAssert got == @["Sans", "Serif", "Mono", "Bold", "Sans", "Serif"], $got
  # Two wished styles beat one, whatever stands first.
  let two = standIns(styled("Bold", B), styled("BoldSerif", B + S))
  doAssert two.given([simple("Times-Bold")]) == @["BoldSerif"]
  # Then fewer styles that nobody wished for.
  let others = standIns(styled("BoldItalic", B + I), styled("Bold", B))
  doAssert others.given([simple("Arial,Bold")]) == @["Bold"]
  doAssert others.given([simple("Arial")]) == @["Bold"]
  # Then the one handed over first.
  doAssert standIns(styled("Bold", B), styled("Serif", S)).given([simple("Times-Bold")]) ==
    @["Bold"]
  # No font of any wished style: the nearest, never none.
  doAssert standIns(styled("Serif", S)).given([simple("Courier-Bold")]) == @["Serif"]
  doAssert standIns().len == 0
  doAssert standIns().given([simple("Arial")]) == @[""]

block composite:
  let map =
    "1 begincodespacerange <0000> <FFFF> endcodespacerange\n" &
    "1 beginbfchar <0007> <0041> endbfchar"
  let dict =
    "<</Subtype/Type0/BaseFont/Two/Encoding/Identity-H/ToUnicode 8 0 R" &
    "/DescendantFonts[<</Subtype/CIDFontType2/FontDescriptor<</Flags 2>>>>]>>"
  var r = openPdf(
    pageFile(
      ["BT /F 9 Tf <0007> Tj ET"],
      "<</Font<</F " & dict & ">>>>",
      [&"<</Length {map.len}>>stream\n{map}\nendstream"],
    )
  )
  let fonts = standIns(styled("Sans"), styled("Serif", S))
  let list = r.drawList(r.page(r.readPages, 0), fonts = fonts).list
  doAssert list.fonts[0].standIn == "Serif", list.fonts[0].standIn

block pictorial:
  let fonts = standIns(
    styled("Sans"),
    face("Greek", letters([0x3B1, 0x3B2]), S),
    face("Signs", letters([0x2701]), F),
  )
  doAssert fonts.given(
    [simple("Symbol").replace("/Encoding/WinAnsiEncoding")], "(ab) Tj"
  ) == @["Greek"]
  doAssert fonts.given(
    [simple("ZapfDingbats").replace("/Encoding/WinAnsiEncoding")], "(!) Tj"
  ) == @["Signs"]
  # Any other font goes by its style alone, also when the one taken lacks the letter: none
  # is then named.
  let late = standIns(face("Greek", letters([0x3B1])), styled("Sans"))
  doAssert late.given([simple("Verdana")]) == @[""]

block chosenForEach:
  let fonts =
    standIns(styled("Sans"), styled("Bold", B), styled("Serif", S), styled("Mono", F))
  const Names = ["Arial", "Arial-BoldMT", "Times-Roman", "Courier"]
  var dicts: seq[string] = @[]
  for i in 0 ..< 1000:
    dicts.add simple(Names[i mod 4])
  let got = fonts.given(dicts, "(AB) Tj")
  doAssert got.len == 1000
  for i, name in got:
    doAssert name == ["Sans", "Bold", "Serif", "Mono"][i mod 4], $i & " " & name
