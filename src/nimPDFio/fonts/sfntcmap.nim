## Finds the glyphs of character codes in a font's cmap table, and holds the checked reads
## that all font tables share.
##
## A table is the range of its bytes in the font file. Every read takes a position in the
## table and raises `PdfSyntaxError` when the table has no such bytes. A subtable may use all
## bytes from its start to the end of the cmap table: its own counts say how many it does.

import std/[options, tables]
import ../limits

const MaxSubtables = 64
  ## How many different subtables of one font are read. Each is checked code by code, and a
  ## small file can lay thousands over one another.

type
  CmapKey* = tuple[platform, encoding: int]
    ## A platform and an encoding: the key of one character table.

  Subtable = object
    format: int
    bytes: Slice[int] ## From this subtable's start to the end of the whole cmap table.

  Segment = object ## One range of codes in a subtable of format 4.
    first, last: int
    delta: int
      ## What to add to a glyph number, or to the code when no numbers are listed.
    glyphs: int ## Where the glyph numbers stand in the subtable, 0 when none are listed.

  Cmap* = object ## The character tables of a font. The default value has none.
    damaged*: bool
      ## Whether a character table was left out, or kept though it is out of order or leads to
      ## a glyph the font does not have.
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

iterator statedRanges(data: string, subtable: Subtable, glyphCount: int): Slice[int64] =
  ## Yields the ranges of codes that a subtable lists, as they stand there.
  let table = subtable.bytes
  case subtable.format
  of 0:
    yield 0'i64 .. 255'i64
  of 4:
    for i in 0 ..< segmentCount(data, table):
      let segment = segmentAt(data, table, i)
      yield int64(segment.first) .. int64(segment.last)
  of 6:
    let first = int64(u16At(data, table, 6))
    yield first .. first + u16At(data, table, 8) - 1
  of 12:
    for i in 0 ..< u32At(data, table, 12):
      let first = u32At(data, table, 16 + 12 * i)
      # The glyphs rise with the codes. A few bytes can list a million codes behind the last
      # glyph.
      let fitting = glyphCount - u32At(data, table, 24 + 12 * i)
      yield first .. min(u32At(data, table, 20 + 12 * i), first + fitting - 1)
  else:
    raise unsupported("cmap format " & $subtable.format)

iterator unicodeRanges*(cmap: Cmap, data: string, glyphCount: int): Slice[int64] =
  ## Yields the ranges of codes in the best Unicode table, in ascending order and none twice.
  ## A code in them can still have no glyph, or one past the font's `glyphCount`. When the
  ## table is out of order, a range that ends before an earlier one does is left out, though
  ## `unicodeGlyph` may find its codes.
  ##
  ## Raises `PdfUnsupportedError` as `glyph` does.
  if cmap.unicode in cmap:
    var next = 0'i64 # A search stops at the first range that ends at the code or later.
    for stated in statedRanges(
      data, cmap.subtables.getOrDefault(cmap.unicode), glyphCount
    ):
      let first = max(next, stated.a)
      if first <= stated.b:
        yield first .. stated.b
      next = max(next, stated.b + 1)

func bytesFit(data: string, table: Slice[int], glyphCount: int): bool =
  ## Format 0 stores a glyph in one byte, so none can pass a font of more than 255 glyphs.
  result = true
  if glyphCount <= 255:
    for i in 0 .. 255:
      if ord(data[table.a + 6 + i]) >= glyphCount:
        return false

func rangeFits(first, last, delta, glyphCount: int): bool =
  ## Whether every glyph a delta segment names is one the font has. A wrap includes 65535.
  let low = (first + delta) and 0xFFFF
  let high = (last + delta) and 0xFFFF
  result = high >= low and high < glyphCount

func storedFit(
    data: string, table: Slice[int], at: int64, count, delta, glyphCount: int
): bool =
  ## Whether every stored glyph, after `delta`, is one the font has. 0 is no glyph.
  result = true
  for i in 0 ..< count:
    let glyph = u16At(data, table, at + 2 * i)
    if glyph != 0 and ((glyph + delta) and 0xFFFF) >= glyphCount:
      return false

func segmentsDoubtful(data: string, table: Slice[int], glyphCount: int): bool =
  ## Format 4: whether the segments are out of order, so that a search can miss a code, or a
  ## code leads to a glyph the font does not have.
  ##
  ## A search stops at the first segment that ends at the code or later, so a segment answers
  ## only the codes above the end before it. No code is looked at twice: 65,536 at most.
  var answered = -1 # The highest end so far.
  for i in 0 ..< segmentCount(data, table):
    let segment = segmentAt(data, table, i)
    if segment.last < answered:
      return true
    let first = max(segment.first, answered + 1)
    if first <= segment.last:
      let count = segment.last - first + 1
      let fits =
        if segment.glyphs == 0:
          rangeFits(first, segment.last, segment.delta, glyphCount)
        else:
          storedFit(
            data,
            table,
            segment.glyphs + 2 * (first - segment.first),
            count,
            segment.delta,
            glyphCount,
          )
      if not fits:
        return true
    answered = segment.last

func groupsDoubtful(data: string, table: Slice[int], glyphCount: int): bool =
  ## Format 12, as for format 4. A group's glyphs rise with its codes: the last is the highest.
  var answered = -1'i64
  for i in 0 ..< u32At(data, table, 12):
    let first = u32At(data, table, 16 + 12 * i)
    let last = u32At(data, table, 20 + 12 * i)
    if last < answered:
      return true
    if max(first, answered + 1) <= last:
      if u32At(data, table, 24 + 12 * i) + (last - first) >= glyphCount:
        return true
    answered = last

func doubtful(data: string, subtable: Subtable, glyphCount: int): bool =
  ## Whether the subtable's codes are out of order, or one leads to a glyph the font does not
  ## have. A format not read here is not looked at.
  case subtable.format
  of 0:
    result = not bytesFit(data, subtable.bytes, glyphCount)
  of 4:
    result = segmentsDoubtful(data, subtable.bytes, glyphCount)
  of 6:
    let count = u16At(data, subtable.bytes, 8)
    result = not storedFit(data, subtable.bytes, 10, count, 0, glyphCount)
  of 12:
    result = groupsDoubtful(data, subtable.bytes, glyphCount)
  else:
    result = false

func readSubtable(data: string, table: Slice[int], start: int64): Subtable =
  ## Checks that what the subtable's counts claim lies between its start and the end of the
  ## cmap. Its length field and the start of another subtable do not end it: in a sound font
  ## the length can be too small for its 16 bits, and a damaged entry can lead anywhere.
  let format = u16At(data, table, start)
  let bytes = table.a + int(start) .. table.b
  result = Subtable(format: format, bytes: bytes)
  case result.format
  of 0:
    requireBytes(bytes, 0, 6 + 256)
  of 4:
    requireBytes(bytes, 0, 16 + 8 * segmentCount(data, bytes))
    checkSegments(data, bytes)
  of 6:
    requireBytes(bytes, 0, 10 + 2 * u16At(data, bytes, 8))
  of 12:
    requireBytes(bytes, 0, 16 + 12 * u32At(data, bytes, 12))
  else:
    discard

func soundSubtable(data: string, table: Slice[int], start: int64): Option[Subtable] =
  ## Reads a subtable, none when it is damaged.
  try:
    result = some(readSubtable(data, table, start))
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

func parseCmap*(data: string, table: Slice[int], glyphCount: int): Cmap =
  ## Reads which character tables a font has. An empty range gives a cmap without any.
  ## `glyphCount` is how many glyphs the font has.
  ##
  ## Each character table is read by its own counts, anywhere inside the cmap table. One whose
  ## counts lead past the end, or that comes after 64 others, is left out. One whose codes are
  ## out of order, or lead to a glyph the font does not have, is kept. `Cmap.damaged` tells of
  ## both.
  ##
  ## Raises `PdfSyntaxError` for a cmap table of 1 to 3 bytes, too short to say how many
  ## entries it has. Of the entries it says it has, those that lie inside it are read.
  if table.len > 0:
    let count = u16At(data, table, 2)
    let present = min(count, (table.len - 4) div 8)
    result.damaged = present < count
    var bestRank = 0
    var subtables = initTable[int64, Option[Subtable]]() # By where they start.
    for i in 0 ..< present:
      let entry = 4 + 8 * i
      let key = (u16At(data, table, entry), u16At(data, table, entry + 2))
      let start = u32At(data, table, entry + 4)
      if start notin subtables:
        var read = none(Subtable)
        if subtables.len < MaxSubtables:
          read = soundSubtable(data, table, start)
        if read.isSome:
          if doubtful(data, read.get, glyphCount):
            result.damaged = true
        subtables[start] = read
      let subtable = subtables.getOrDefault(start)
      if subtable.isNone:
        result.damaged = true
      elif not result.subtables.hasKeyOrPut(key, subtable.get):
        # The first of two sound entries with the same key counts.
        let rank = unicodeRank(key, subtable.get.format)
        if rank > bestRank:
          result.unicode = key
          bestRank = rank
