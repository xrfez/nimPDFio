## Regenerate the standard font tables with nim c -r tools/makestd14.nim.
import std/[algorithm, os, strutils, tables]

const
  Root = currentSourcePath.parentDir.parentDir
  Data = Root / "tests/data/fonts/afm"

type Font = object
  fields: Table[string, string]
  glyphs: seq[tuple[name, width: string]]

proc readFont(path: string): Font =
  result = Font()
  for line in lines(path):
    let words = line.splitWhitespace()
    case words[0]
    of "C":
      result.glyphs.add (words[7], words[4])
    of "FontName", "ItalicAngle", "IsFixedPitch", "FontBBox", "Ascender", "Descender",
        "CapHeight", "Notice":
      result.fields[words[0]] = line.substr(words[0].len + 1).strip
    else:
      discard
  result.glyphs.sort()

proc intern(rows: var seq[seq[string]], row: sink seq[string]): int =
  let index = rows.find(row)
  if index >= 0:
    result = index
  else:
    result = rows.len
    rows.add row

proc table(name: string, rows: seq[seq[string]]): string =
  result = "const " & name & " = \"\"\"\n"
  for i, row in rows:
    if i > 0:
      result.add '\n'
    var column = 0
    for word in row:
      if column + word.len > 99:
        result.add '\n'
        column = 0
      if column > 0:
        result.add ' '
        inc column
      result.add word
      column += word.len
    result.add '\n'
  result.add "\"\"\"\n"

proc adobeTerms(): string =
  ## The last paragraph of Adobe's readme, unchanged, as Nim comment lines.
  result = ""
  for line in readFile(Data / "readme.txt").strip.split("\n\n")[^1].splitLines:
    result.add "# " & line.strip & "\n"

proc generateStd14*(): string =
  ## Returns the Nim source made from the bundled Adobe font metrics.
  var
    files, notices: seq[string] = @[]
    names, widths: seq[seq[string]] = @[]
    faces = ""
  for path in walkFiles(Data / "*.afm"):
    files.add path
  files.sort()
  for path in files:
    let font = readFont(path)
    let fields = font.fields
    let notice = fields["Notice"]
    if notice notin notices:
      notices.add notice
    var glyphNames, advances: seq[string] = @[]
    for (name, width) in font.glyphs:
      glyphNames.add name
      advances.add width
    faces.add fields["FontName"] & " " & $names.intern(glyphNames) & " " &
      $widths.intern(advances)
    for key in [
      "Ascender", "Descender", "CapHeight", "FontBBox", "ItalicAngle", "IsFixedPitch"
    ]:
      faces.add " " & fields.getOrDefault(key, "-")
    faces.add '\n'

  result =
    "# Font tables made from tests/data/fonts/afm/*.afm by tools/makestd14.nim.\n"
  for notice in notices:
    result.add "# " & notice & "\n"
  result.add "#\n# The widths and font-wide values are Adobe's; the layout is not, and the rest of each\n"
  result.add "# AFM file is left out. Adobe's terms, from the readme.txt beside those files:\n#\n"
  result.add adobeTerms() & "\n"
  result.add "# Name, glyph table, width table, ascent, descent, cap height, box, angle, fixed pitch.\n"
  result.add "const FaceData = \"\"\"\n" & faces & "\"\"\"\n\n"
  result.add table("NameData", names)
  result.add '\n'
  result.add table("WidthData", widths)

when isMainModule:
  writeFile(Root / "src/nimPDFio/fonts/std14data.nim", generateStd14())
