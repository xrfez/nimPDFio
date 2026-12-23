## Finds the glyphs of character codes in a font's cmap table, and holds the checked reads
## that all font tables share.
##
## A table is the range of its bytes in the font file. Every read takes a position in the
## table and raises `PdfSyntaxError` when the table has no such bytes. A subtable ends at the
## next one, or at its own length when that is shorter and another subtable follows.

import std/[algorithm, options, tables]
import ../limits

type
  CmapKey* = tuple[platform, encoding: int]
    ## A platform and an encoding: the key of one character table.

  Subtable = object
    format: int
    bytes: Slice[int]
      ## From this subtable's start to the next one, or to its length when that is shorter.

  Segment = object ## One range of codes in a subtable of format 4.
    first, last: int
    delta: int
      ## What to add to a glyph number, or to the code when no numbers are listed.
    glyphs: int ## Where the glyph numbers stand in the subtable, 0 when none are listed.

  Cmap* = object ## The character tables of a font. The default value has none.
    damaged*: bool
      ## Whether a character table was left out, or kept though it does not fit the font.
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

func declaredLength(data: string, table: Slice[int], start: int64): int64 =
  ## The length a subtable claims, or 0 when the field is missing or itself 0.
  if start >= 0 and start + 4 <= table.len:
    case u16At(data, table, start)
    of 0, 4, 6:
      result = u16At(data, table, start + 2)
    of 12:
      if start + 8 <= table.len:
        result = u32At(data, table, start + 4)
    else:
      discard

func subtableFinish(start, nextStart, length, tableLen: int64): int64 =
  ## Where the subtable's bytes end. The last one runs to the end of the cmap: a length of 0,
  ## and a format 4 length, is often shorter than the bytes that are there.
  result = tableLen
  if nextStart < result:
    result = nextStart
  if nextStart < tableLen and length > 0 and start + length < result:
    result = start + length
  if result < start:
    result = start

proc followingStarts(starts: seq[int64], tableLen: int64): Table[int64, int64] =
  ## The next different offset after each subtable, or the end of the cmap.
  var ordered = starts
  ordered.sort()
  var unique = newSeq[int64]()
  var previous = low(int64)
  for start in ordered:
    if start != previous:
      unique.add start
      previous = start
  for i, start in unique:
    if i + 1 < unique.len:
      result[start] = unique[i + 1]
    else:
      result[start] = tableLen

func endsAscend(data: string, table: Slice[int]): bool =
  ## Whether format 4 end codes are strictly ascending, as a binary search requires.
  result = true
  var previous = -1
  for i in 0 ..< segmentCount(data, table):
    let last = u16At(data, table, 14 + 2 * i)
    if last <= previous:
      return false
    previous = last

func rangeFits(first, last, delta, glyphCount: int): bool =
  ## Whether every glyph a delta segment names is one the font has. A wrap includes 65535.
  if first > last:
    result = true
  else:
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

func listedFits(
    data: string, table: Slice[int], segment: Segment, glyphCount: int
): bool =
  ## Whether every listed glyph number, after its delta, is one the font has. 0 is no glyph.
  if segment.glyphs == 0 or segment.first > segment.last:
    result = true
  else:
    result = storedFit(
      data,
      table,
      segment.glyphs,
      segment.last - segment.first + 1,
      segment.delta,
      glyphCount,
    )

func segmentsFit(data: string, table: Slice[int], glyphCount: int): bool =
  result = true
  for i in 0 ..< segmentCount(data, table):
    let segment = segmentAt(data, table, i)
    if segment.glyphs == 0:
      if not rangeFits(segment.first, segment.last, segment.delta, glyphCount):
        return false
    elif not listedFits(data, table, segment, glyphCount):
      return false

func bytesFit(data: string, table: Slice[int], glyphCount: int): bool =
  ## Format 0 stores a glyph in one byte, so none can pass a font of more than 255 glyphs.
  result = true
  if glyphCount <= 255:
    for i in 0 .. 255:
      if ord(data[table.a + 6 + i]) >= glyphCount:
        return false

func runFits(data: string, table: Slice[int], glyphCount: int): bool =
  result = storedFit(data, table, 10, u16At(data, table, 8), 0, glyphCount)

func groupsFit(data: string, table: Slice[int], glyphCount: int): bool =
  result = true
  let limit = int64(glyphCount)
  let groups = u32At(data, table, 12)
  for i in 0 ..< groups:
    let first = u32At(data, table, 16 + 12 * i)
    let last = u32At(data, table, 20 + 12 * i)
    let startGlyph = u32At(data, table, 24 + 12 * i)
    if first <= last and (startGlyph >= limit or startGlyph + last - first >= limit):
      return false

func glyphsFit(data: string, subtable: Subtable, glyphCount: int): bool =
  ## Whether the subtable names only glyphs the font has. A format not read here is not scanned.
  case subtable.format
  of 0:
    result = bytesFit(data, subtable.bytes, glyphCount)
  of 4:
    result = segmentsFit(data, subtable.bytes, glyphCount)
  of 6:
    result = runFits(data, subtable.bytes, glyphCount)
  of 12:
    result = groupsFit(data, subtable.bytes, glyphCount)
  else:
    result = true

func readSubtable(
    data: string, table: Slice[int], start, finish: int64, uncheckedSegments: var int
): Subtable =
  ## Checks that the subtable holds what its counts claim, in `start ..< finish`.
  ##
  ## Raises `PdfSyntaxError` also when it has more than `uncheckedSegments` segments. Else
  ## these are taken off.
  let format = u16At(data, table, start)
  let bytes = table.a + int(start) .. table.a + int(finish) - 1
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
    data: string, table: Slice[int], start, finish: int64, uncheckedSegments: var int
): Option[Subtable] =
  ## Reads a subtable, none when it is damaged.
  try:
    result = some(readSubtable(data, table, start, finish, uncheckedSegments))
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

func cmapEntries(
    data: string, table: Slice[int], count: int
): seq[tuple[key: CmapKey, start: int64]] =
  ## The entries whose bytes are not already inside a subtable. A count can claim entries
  ## that are really the first subtable's own bytes.
  let claimed = min(count, max(0, (table.len - 4) div 8))
  var earliest = int64(table.len)
  var i = 0
  while i < claimed and int64(4 + 8 * i) < earliest:
    let entry = 4 + 8 * i
    let start = u32At(data, table, entry + 4)
    result.add ((u16At(data, table, entry), u16At(data, table, entry + 2)), start)
    let entryEnd = int64(entry + 8)
    if start >= entryEnd and start < earliest:
      earliest = start
    i += 1

proc parseCmap*(data: string, table: Slice[int], glyphCount: int): Cmap =
  ## Reads which character tables a font has. An empty range gives a cmap without any.
  ## `glyphCount` is how many glyphs the font has.
  ##
  ## Leaves out a character table that is too short for the counts it claims, and says so in
  ## `Cmap.damaged`. One that names a glyph the font does not have, or whose format 4 end
  ## codes do not ascend, is kept and marked damaged: a search can still find some codes.
  ##
  ## Raises `PdfSyntaxError` when the cmap table ends before its number of entries.
  if table.len > 0:
    let count = u16At(data, table, 2)
    let entries = cmapEntries(data, table, count)
    result.damaged = entries.len < count
    var bestRank = 0
    var subtables = initTable[int64, Option[Subtable]]() # By where they start.
    # Each of up to 65,535 entries can point at many segments, so their number is limited to
    # bound the time. A table has at most one segment for 8 of its bytes: this is enough for
    # any 8 subtables, so that a damaged one does not use up what the others need.
    var uncheckedSegments = table.len
    var starts = newSeq[int64]()
    for entry in entries:
      starts.add entry.start
    let following = followingStarts(starts, table.len)
    for entry in entries:
      let key = entry.key
      let start = entry.start
      if start notin subtables:
        let finish = subtableFinish(
          start,
          following.getOrDefault(start, int64(table.len)),
          declaredLength(data, table, start),
          table.len,
        )
        let read = soundSubtable(data, table, start, finish, uncheckedSegments)
        subtables[start] = read
        if read.isSome:
          let kept = read.get
          if kept.format == 4:
            if not endsAscend(data, kept.bytes):
              result.damaged = true
          if not glyphsFit(data, kept, glyphCount):
            result.damaged = true
      let subtable = subtables.getOrDefault(start)
      if subtable.isNone:
        result.damaged = true
      elif not result.subtables.hasKeyOrPut(key, subtable.get):
        # The first of two sound entries with the same key counts.
        let rank = unicodeRank(key, subtable.get.format)
        if rank > bestRank:
          result.unicode = key
          bestRank = rank
