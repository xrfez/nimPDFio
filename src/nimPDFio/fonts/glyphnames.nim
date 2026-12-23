## Adobe glyph names and their UTF-8 text.

import std/[algorithm, strutils, unicode]

include glyphlistdata

type
  Entry = tuple[name, text: string]
  Reverse = tuple[code: int, name: string]
  GlyphList = object
    byName: seq[Entry]
    byCode: seq[Reverse]

proc indexList(data: string): GlyphList {.compileTime.} =
  result = GlyphList(byName: @[], byCode: @[])
  for item in strutils.splitWhitespace(data):
    let fields = item.split(';')
    var text = ""
    for hex in fields[1].split('+'):
      text.add Rune(parseHexInt(hex))
    result.byName.add (fields[0], text)
    if text.runeLen == 1:
      result.byCode.add (int(text.runeAt(0)), fields[0])
  # Stable sort keeps aliases in name order for lowerBound.
  result.byCode.sort do(a, b: Reverse) -> int:
    cmp(a.code, b.code)

const
  Adobe = indexList(AdobeList)
  Zapf = indexList(ZapfList)

func compareName(entry: Entry, name: openArray[char]): int =
  for i in 0 ..< min(entry.name.len, name.len):
    if entry.name[i] != name[i]:
      return cmp(entry.name[i], name[i])
  result = cmp(entry.name.len, name.len)

func listed(list: GlyphList, name: openArray[char]): string =
  let i = list.byName.binarySearch(name, compareName)
  result =
    if i < 0:
      ""
    else:
      list.byName[i].text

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

func addComponent(text: var string, name: openArray[char], zapf: bool) =
  let dingbat =
    if zapf:
      Zapf.listed(name)
    else:
      ""
  if dingbat.len > 0:
    text.add dingbat
  else:
    let value = Adobe.listed(name)
    if value.len > 0:
      text.add value
    else:
      text.addNumeric(name)

func glyphText*(name: string, zapf = false): string =
  ## Returns UTF-8 for a glyph name without its leading slash. The first dot
  ## ends the name. Unknown underscore-separated components contribute no text.
  ## Set `zapf` for ZapfDingbats to consult its list before the Adobe Glyph List.
  result = ""
  var start = 0
  for i, c in name:
    if c in {'.', '_'}:
      result.addComponent(name.toOpenArray(start, i - 1), zapf)
      if c == '.':
        return
      start = i + 1
  result.addComponent(name.toOpenArray(start, name.high), zapf)

func reverseName(list: GlyphList, code: int): string =
  let i = list.byCode.lowerBound(
    code,
    proc(entry: Reverse, key: int): int =
      cmp(entry.code, key),
  )
  result = ""
  if i < list.byCode.len and list.byCode[i].code == code:
    result = list.byCode[i].name

func numericName(code: int): string =
  let width =
    if code <= 0xFFFF:
      4
    elif code <= 0xFFFFF:
      5
    else:
      6
  result = if width == 4: "uni" else: "u"
  for i in countdown(width - 1, 0):
    result.add "0123456789ABCDEF"[(code shr (4 * i)) and 15]

func glyphName*(rune: Rune, zapf = false): string =
  ## Returns the alphabetically first single-character alias, preferring
  ## ZapfDingbats when requested. Unlisted scalars get a uniXXXX or uXXXXX
  ## (up to six digits) name. Invalid scalars give the empty string.
  let code = int(rune)
  result = ""
  if scalar(code):
    if zapf:
      result = Zapf.reverseName(code)
    if result.len == 0:
      result = Adobe.reverseName(code)
    if result.len == 0:
      result = numericName(code)
