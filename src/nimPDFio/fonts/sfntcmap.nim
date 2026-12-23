## Finds the glyphs of character codes in a font's cmap table, and holds the checked reads
## that all font tables share.
##
## A table is the range of its bytes in the font file. Every read takes a position in the
## table and raises `PdfSyntaxError` when the table has no such bytes.

import std/[options, tables]
import ../limits

type
  CmapKey* = tuple[platform, encoding: int]

  Subtable = object
    format: int
    bytes: Slice[int] ## From the subtable's start to the end of the whole cmap table.

  Segment = object ## One range of codes in a subtable of format 4.
    first, last: int
    delta: int
      ## What to add to a glyph number, or to the code when no numbers are listed.
    glyphs: int ## Where the glyph numbers stand in the subtable, 0 when none are listed.

  Cmap* = object ## The character tables of a font. The default value has none.
    damaged*: bool ## Whether a damaged character table was left out.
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

func segmentCount(data: string, table: Slice[int]): int =
  u16At(data, table, 6) div 2

func segmentAt(data: string, table: Slice[int], index: int): Segment =
  ## Four arrays hold the last code, first code, delta and offset of each segment. The first
  ## is followed by two unused bytes.
  let arraySize = 2 * segmentCount(data, table)
  let firstPos = 16 + arraySize + 2 * index
  let offsetPos = firstPos + 2 * arraySize
  let offset = u16At(data, table, offsetPos)
  result = Segment(
    first: u16At(data, table, firstPos),
    last: u16At(data, table, 14 + 2 * index),
    delta: u16At(data, table, firstPos + arraySize),
    # The offset counts from where it stands itself.
    glyphs: (if offset == 0: 0 else: offsetPos + offset),
  )
  # The closing segment has no character, and in some fonts its offset leads nowhere.
  if result.first == 0xFFFF:
    result.delta = 1
    result.glyphs = 0

func segmentGlyph(data: string, table: Slice[int], code: int64): int =
  ## Format 4: ranges of 16-bit codes.
  let segments = segmentCount(data, table)
  let index = int(firstRangeEnd(data, table, 14, 2, 2, segments, code))
  if index < segments:
    let segment = segmentAt(data, table, index)
    if segment.first <= code:
      if segment.glyphs == 0:
        result = (int(code) + segment.delta) and 0xFFFF
      else:
        let glyph = u16At(data, table, segment.glyphs + 2 * (int(code) - segment.first))
        if glyph != 0:
          result = (glyph + segment.delta) and 0xFFFF

func checkSegments(data: string, table: Slice[int]) =
  ## Checks that every glyph number a segment leads to lies inside the table.
  for i in 0 ..< segmentCount(data, table):
    let segment = segmentAt(data, table, i)
    if segment.glyphs > 0 and segment.first <= segment.last:
      requireBytes(table, segment.glyphs, 2 * (segment.last - segment.first + 1))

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
  ## Raises `PdfUnsupportedError` for a table whose format is not 0, 4, 6 or 12.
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

func readSubtable(
    data: string, table: Slice[int], start: int64, uncheckedSegments: var int
): Subtable =
  ## Checks that the subtable holds what its counts claim. Its length field is not used: a
  ## long subtable of format 4 does not fit into it, so fonts exist where it is wrong.
  ##
  ## Raises `PdfSyntaxError` also when it has more than `uncheckedSegments` segments. Else
  ## these are taken off.
  let format = u16At(data, table, start)
  let bytes = table.a + int(start) .. table.b
  result = Subtable(format: format, bytes: bytes)
  case result.format
  of 0:
    requireBytes(bytes, 0, 6 + 256)
  of 4:
    let segments = segmentCount(data, bytes)
    requireBytes(bytes, 0, 16 + 8 * segments)
    if segments > uncheckedSegments:
      raise syntaxError(bytes.a, "too many overlapping character tables")
    uncheckedSegments -= segments
    checkSegments(data, bytes)
  of 6:
    requireBytes(bytes, 0, 10 + 2 * u16At(data, bytes, 8))
  of 12:
    requireBytes(bytes, 0, 16 + 12 * u32At(data, bytes, 12))
  else:
    discard

func soundSubtable(
    data: string, table: Slice[int], start: int64, uncheckedSegments: var int
): Option[Subtable] =
  ## Reads a subtable, none when it is damaged.
  try:
    result = some(readSubtable(data, table, start, uncheckedSegments))
  except PdfSyntaxError:
    result = none(Subtable)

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
  ## Leaves out a character table that is too short for the counts it claims, or leads
  ## outside for one of its codes, and says so in `Cmap.damaged`. The order of the ranges in
  ## a character table is not checked: characters of an unsorted one can be missed.
  ##
  ## Raises `PdfSyntaxError` when the cmap table ends before its number of entries.
  if table.len > 0:
    let count = u16At(data, table, 2)
    let present = min(count, (table.len - 4) div 8)
    result.damaged = present < count
    var bestRank = 0
    var subtables = initTable[int64, Option[Subtable]]() # By where they start.
    # Each of up to 65,535 entries can point at many segments, so their number is limited to
    # bound the time. A table has at most one segment for 8 of its bytes: this is enough for
    # any 8 subtables, so that a damaged one does not use up what the others need.
    var uncheckedSegments = table.len
    for i in 0 ..< present:
      let entry = 4 + 8 * i
      let key = (u16At(data, table, entry), u16At(data, table, entry + 2))
      let start = u32At(data, table, entry + 4)
      if start notin subtables:
        subtables[start] = soundSubtable(data, table, start, uncheckedSegments)
      let subtable = subtables.getOrDefault(start)
      if subtable.isNone:
        result.damaged = true
      elif not result.subtables.hasKeyOrPut(key, subtable.get):
        # The first of two sound entries with the same key counts.
        let rank = unicodeRank(key, subtable.get.format)
        if rank > bestRank:
          result.unicode = key
          bestRank = rank
