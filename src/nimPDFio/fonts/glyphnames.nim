## Adobe glyph names and their UTF-8 text.

import std/[algorithm, strutils, unicode]

include glyphlistdata

type
  GlyphText* = object ## What a glyph name says about its character or characters.
    text*: string ## UTF-8, without the parts that are unknown.
    unknown*: bool
      ## A part of the name, or all of it, gave no text. An empty part, as in
      ## `A_` or `.notdef`, counts too. Check it even when `text` is not empty:
      ## `Alpha_nosuch_Beta` gives two letters of three.

  Entry = tuple[name, text: string]
  GlyphList = seq[Entry] ## Sorted by name, as the generated data is.

proc indexList(data: string): GlyphList {.compileTime.} =
  result = @[]
  for item in strutils.splitWhitespace(data):
    let fields = item.split(';')
    var text = ""
    for hex in fields[1].split('+'):
      text.add Rune(parseHexInt(hex))
    result.add (fields[0], text)

const
  Adobe = indexList(AdobeList)
  Zapf = indexList(ZapfList)

func compareName(entry: Entry, name: openArray[char]): int =
  for i in 0 ..< min(entry.name.len, name.len):
    if entry.name[i] != name[i]:
      return cmp(entry.name[i], name[i])
  result = cmp(entry.name.len, name.len)

func listed(list: GlyphList, name: openArray[char]): string =
  let i = list.binarySearch(name, compareName)
  result =
    if i < 0:
      ""
    else:
      list[i].text

func scalar(code: int): bool {.inline.} =
  code in 0 .. 0x10FFFF and code notin 0xD800 .. 0xDFFF

func hexCode(digits: openArray[char]): int =
  result = 0
  for c in digits:
    result *= 16
    case c
    of '0' .. '9':
      result += ord(c) - ord('0')
    of 'A' .. 'F':
      result += ord(c) - ord('A') + 10
    else:
      return -1

func addNumeric(text: var string, name: openArray[char]) =
  if name.len >= 3 and name[0] == 'u' and name[1] == 'n' and name[2] == 'i':
    if (name.len - 3) mod 4 == 0:
      # Validate the whole component before appending even its first unit.
      for i in countup(3, name.high, 4):
        if not scalar(hexCode(name.toOpenArray(i, i + 3))):
          return
      for i in countup(3, name.high, 4):
        text.add Rune(hexCode(name.toOpenArray(i, i + 3)))
  elif name.len in 5 .. 7 and name[0] == 'u':
    let code = hexCode(name.toOpenArray(1, name.high))
    if scalar(code):
      text.add Rune(code)

func addComponent(glyph: var GlyphText, name: openArray[char], zapf: bool) =
  let before = glyph.text.len
  let dingbat =
    if zapf:
      Zapf.listed(name)
    else:
      ""
  if dingbat.len > 0:
    glyph.text.add dingbat
  else:
    let value = Adobe.listed(name)
    if value.len > 0:
      glyph.text.add value
    else:
      glyph.text.addNumeric(name)
  if glyph.text.len == before:
    glyph.unknown = true

func glyphText*(name: string, zapf = false): GlyphText =
  ## Returns the UTF-8 text of a glyph name given without its leading slash. The
  ## first dot ends the name, and underscores join parts that are looked up one by
  ## one. A part that is not known adds no text and sets `unknown`.
  ## Set `zapf` for ZapfDingbats to consult its list before the Adobe Glyph List.
  result = GlyphText()
  var start = 0
  for i, c in name:
    if c in {'.', '_'}:
      result.addComponent(name.toOpenArray(start, i - 1), zapf)
      if c == '.':
        return
      start = i + 1
  result.addComponent(name.toOpenArray(start, name.high), zapf)
