## Finds the glyphs of character codes in a font's cmap table, and holds the checked reads
## that all font tables share.
##
## A table is the range of its bytes in the font file. Every read takes a position in the
## table and raises `PdfSyntaxError` when the table has no such bytes.

import std/tables
import ../limits

type
  CmapKey* = tuple[platform, encoding: int]

  Subtable = object
    format: int
    bytes: Slice[int] ## From the subtable's start to the end of the whole cmap table.

  Cmap* = object ## The character tables of a font. The default value has none.
    subtables: Table[CmapKey, Subtable]
    unicode: CmapKey ## The best Unicode table. Without one, a key that is not there.

func requireBytes*(table: Slice[int], pos, count: int64) =
  ## Raises `PdfSyntaxError` unless `count` bytes from `pos` on lie inside the table.
  if pos + count > table.len:
    raise syntaxError(table.b + 1, "font table ends early")

func u16At*(data: string, table: Slice[int], pos: int64): int =
  ## Reads a big-endian number at `pos` bytes into the table.
  requireBytes(table, pos, 2)
  let at = table.a + int(pos)
  result = ord(data[at]) shl 8 or ord(data[at + 1])

func i16At*(data: string, table: Slice[int], pos: int64): int =
  ## Reads a big-endian number in two's complement.
  result = u16At(data, table, pos)
  if result >= 0x8000:
    result -= 0x10000

func u32At*(data: string, table: Slice[int], pos: int64): int64 =
  ## Reads a big-endian number of 32 bits.
  result = int64(u16At(data, table, pos)) shl 16 or int64(u16At(data, table, pos + 2))

func unsupported*(feature: string): ref PdfUnsupportedError =
  ## Creates an error naming the font feature.
  result = newException(PdfUnsupportedError, "unsupported font feature: " & feature)
  result.feature = feature

func firstRangeEnd(
    data: string, table: Slice[int], start, stride, width: int, count, code: int64
): int64 =
  ## Finds the first of `count` ranges, sorted by their last code, that ends at `code` or
  ## later. Returns `count` when all end before it. The last code of a range stands `stride`
  ## bytes after that of the range before, and has `width` bytes: 2 or 4.
  var past = count
  while result < past:
    let middle = (result + past) div 2
    let pos = start + stride * middle
    let last =
      if width == 2:
        int64(u16At(data, table, pos))
      else:
        u32At(data, table, pos)
    if last < code:
      result = middle + 1
    else:
      past = middle

func byteGlyph(data: string, table: Slice[int], code: int64): int =
  ## Format 0: one byte for each of 256 codes.
  if code in 0 .. 255:
    result = ord(data[table.a + 6 + int(code)])

func segmentGlyph(data: string, table: Slice[int], code: int64): int =
  ## Format 4: ranges of 16-bit codes. Four arrays hold the last code, first code, delta and
  ## offset of each segment. The first is followed by two unused bytes.
  let arraySize = u16At(data, table, 6) div 2 * 2
  let segments = arraySize div 2
  let segment = int(firstRangeEnd(data, table, 14, 2, 2, segments, code))
  if segment < segments:
    let firstPos = 16 + arraySize + 2 * segment
    let first = u16At(data, table, firstPos)
    if first <= code:
      let delta = u16At(data, table, firstPos + arraySize)
      let offsetPos = firstPos + 2 * arraySize
      let offset = u16At(data, table, offsetPos)
      if offset == 0:
        result = (int(code) + delta) and 0xFFFF
      else:
        # The offset counts from where it stands itself.
        let glyph = u16At(data, table, offsetPos + offset + 2 * (int(code) - first))
        if glyph != 0:
          result = (glyph + delta) and 0xFFFF

func trimmedGlyph(data: string, table: Slice[int], code: int64): int =
  ## Format 6: the glyphs of one run of codes.
  let index = code - u16At(data, table, 6)
  if index >= 0 and index < u16At(data, table, 8):
    result = u16At(data, table, 10 + 2 * index)

func groupGlyph(data: string, table: Slice[int], code: int64): int64 =
  ## Format 12: groups of 32-bit codes, each with its first code, last code and first glyph.
  let groups = u32At(data, table, 12)
  let group = firstRangeEnd(data, table, 20, 12, 4, groups, code)
  if group < groups:
    let first = u32At(data, table, 16 + 12 * group)
    if first <= code:
      result = u32At(data, table, 24 + 12 * group) + (code - first)

func contains*(cmap: Cmap, key: CmapKey): bool =
  ## Whether there is a table for the key, in any format.
  key in cmap.subtables

func glyph*(cmap: Cmap, data: string, key: CmapKey, code: int64): int64 =
  ## Finds the glyph of a code, 0 when the key has no table or the table has no such code.
  ## `data` is the font file. The glyph can be one that the font does not have.
  ##
  ## Raises `PdfSyntaxError` when the table points outside itself for this code, and
  ## `PdfUnsupportedError` for a table whose format is not 0, 4, 6 or 12.
  if key in cmap:
    let subtable = cmap.subtables.getOrDefault(key)
    case subtable.format
    of 0:
      result = byteGlyph(data, subtable.bytes, code)
    of 4:
      result = segmentGlyph(data, subtable.bytes, code)
    of 6:
      result = trimmedGlyph(data, subtable.bytes, code)
    of 12:
      result = groupGlyph(data, subtable.bytes, code)
    else:
      raise unsupported("cmap format " & $subtable.format)

func unicodeGlyph*(cmap: Cmap, data: string, code: int64): int64 =
  ## Finds the glyph of a Unicode character as `glyph` does, in the best Unicode table.
  cmap.glyph(data, cmap.unicode, code)

func readSubtable(data: string, table: Slice[int], start: int64): Subtable =
  ## Checks that the subtable holds what its counts claim. Its length field is not used: a
  ## long subtable of format 4 does not fit into it, so fonts exist where it is wrong.
  let format = u16At(data, table, start)
  let bytes = table.a + int(start) .. table.b
  result = Subtable(format: format, bytes: bytes)
  case result.format
  of 0:
    requireBytes(bytes, 0, 6 + 256)
  of 4:
    requireBytes(bytes, 0, 16 + 8 * (u16At(data, bytes, 6) div 2))
  of 6:
    requireBytes(bytes, 0, 10 + 2 * u16At(data, bytes, 8))
  of 12:
    requireBytes(bytes, 0, 16 + 12 * u32At(data, bytes, 12))
  else:
    discard

func unicodeRank(key: CmapKey, format: int): int =
  ## Orders Unicode tables: a format read here first, then all of Unicode before its first
  ## 65,536 characters. 0 is for what is not a Unicode table. (0, 5) lists only variants.
  case key.platform
  of 0:
    if key.encoding in [4, 6]:
      result = 3
    elif key.encoding in 0 .. 3:
      result = 1
  of 3:
    if key.encoding == 10:
      result = 4
    elif key.encoding == 1:
      result = 2
  else:
    discard
  if result > 0 and format in [0, 4, 6, 12]:
    result += 4

func parseCmap*(data: string, table: Slice[int]): Cmap =
  ## Reads which character tables a font has. An empty range gives a cmap without any.
  ##
  ## Raises `PdfSyntaxError` when a table is too short for the counts it claims. The order of
  ## the ranges in a table is not checked: characters of an unsorted one can be missed.
  if table.len > 0:
    var bestRank = 0
    for i in 0 ..< u16At(data, table, 2):
      let entry = 4 + 8 * i
      let key = (u16At(data, table, entry), u16At(data, table, entry + 2))
      # Only checks that take the same time for any size stand here: all of the up to 65,535
      # entries can point at one large subtable.
      let subtable = readSubtable(data, table, u32At(data, table, entry + 4))
      # The first of two entries with the same key counts.
      if not result.subtables.hasKeyOrPut(key, subtable):
        let rank = unicodeRank(key, subtable.format)
        if rank > bestRank:
          result.unicode = key
          bestRank = rank
