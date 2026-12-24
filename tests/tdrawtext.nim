## The fonts of a page. Before `font` of the resources existed, this file did not compile.
## Each guard was then removed alone, and the block named here failed:
##
## fontsByName: a name looked up once, a font loaded once by its number, a font that is
## refused and a value that is no dictionary
## oneDictionaryOfFonts: a font in place told from its dictionary, and from one of the same
## name in a dictionary without a number
## bytesOfAllFonts: the bytes of all fonts, counted also after an error, and the limit
## that is no refused font

import std/[assertions, strutils]
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/resources
import nimPDFio/text/font
import ./fuzz/fdrawpage

const
  Plain = "<</Subtype/Type1/BaseFont/Courier/Encoding/WinAnsiEncoding>>"
  Refused =
    "<</Subtype/Type0/BaseFont/Kana/Encoding/90ms-RKSJ-H/DescendantFonts[" &
    "<</Subtype/CIDFontType2>>]>>" ## A font whose encoding is not known here.

func fontNames(entries: string): string =
  "<</Font<<" & entries & ">>>>"

func stream(data: string, entries = ""): string =
  "<<" & entries & "/Length " & $data.len & ">>stream\n" & data & "\nendstream"

proc open(resources: string, more: openArray[string], limits = PdfLimits()): PdfReader =
  ## A file with one page. The objects of `more` have the numbers from 8 on.
  openPdf(pageFile([""], resources, more), limits)

# Fonts by name

block fontsByName:
  var r = open(
    fontNames("/A 8 0 R/B 8 0 R/C 9 0 R/In" & Plain & "/N 5 0 R/M 7/R 10 0 R/S 10 0 R"),
    [Plain, "8 0 R", Refused],
  )
  var res = initResources(r.page(r.readPages, 0).resources)
  var fonts = initPageFonts(r.limits)
  template font(name: string): int32 =
    res.font(r, fonts, name)

  let a = font("A")
  doAssert fonts[a].name == "Courier"
  doAssert font("A") == a and font("B") == a and font("C") == a, "loaded once"
  let inPlace = font("In")
  doAssert inPlace notin [a, NoFont] and font("In") == inPlace
  for name in ["N", "M", "None", "", "R", "S", "N"]:
    doAssert font(name) == NoFont, name

block oneDictionaryOfFonts:
  # Two resources name one dictionary, in which a font is written in place.
  var r = open(
    "<</Font 8 0 R/Other<</Font<</A" & Plain & ">>>>/Third<</Font<</A" &
      Plain.replace("Courier", "Symbol") & ">>>>>>",
    ["<</Subtype/Type1/BaseFont/Helvetica/A" & Plain & "/B" & Plain & "/ 8 0 R>>"],
  )
  let dict = r.page(r.readPages, 0).resources
  var
    first = initResources(dict)
    second = initResources(dict)
    fonts = initPageFonts(r.limits)
  let a = first.font(r, fonts, "A")
  doAssert second.font(r, fonts, "A") == a and first.font(r, fonts, "B") != a
  # The font without a name is the dictionary itself, not one written in it.
  let itself = first.font(r, fonts, "")
  doAssert fonts[itself].name == "Helvetica"
  # Under the same name, but in dictionaries that no number tells apart.
  var
    other = initResources(dict["Other"].dictVal)
    third = initResources(dict["Third"].dictVal)
  let
    one = other.font(r, fonts, "A")
    two = third.font(r, fonts, "A")
  doAssert fonts[one].name == "Courier" and fonts[two].name == "Symbol"

block bytesOfAllFonts:
  # Each font has 100 bytes to unpack, of a program that is damaged.
  const Font = "<</Subtype/TrueType/BaseFont/Bad/FontDescriptor<</FontFile2 10 0 R>>>>"
  proc loadAll(limit: int, names: varargs[string]) =
    var r = open(
      fontNames("/A 8 0 R/B 9 0 R"),
      [Font, Font, stream("x".repeat(100))],
      PdfLimits(maxDecodedStreamBytes: limit),
    )
    var res = initResources(r.page(r.readPages, 0).resources)
    var fonts = initPageFonts(r.limits)
    for name in names:
      doAssert res.font(r, fonts, name) >= 0

  loadAll(200, "A", "B", "A")
  loadAll(199, "A", "A")
  limited("maxDecodedStreamBytes"):
    loadAll(199, "A", "B")
