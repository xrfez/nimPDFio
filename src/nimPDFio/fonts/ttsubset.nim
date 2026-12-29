## Cuts a TrueType font down to the glyphs that a document uses, for a PDF's FontFile2.
##
## Every glyph keeps its number, so text and composite glyphs refer to it as before. The
## outlines that are not used become empty, without a width. Hinting instructions are copied
## unchanged.

import std/[bitops, strbasics]
import ../[limits, objects]
import ./[glyf, sfnt, sfntcmap]

const
  Tables = ["cvt ", "fpgm", "glyf", "head", "hhea", "hmtx", "loca", "maxp", "prep"]
    ## In the order of the table directory, which is sorted by tag.
  AdjustmentPos = 8 ## Where head holds the number that brings the file to `FileSum`.
  LocaFormatPos = 50
  WidthCountPos = 34
    ## Where hhea says how many glyphs have a width of their own in hmtx.
  FileSum = 0xB1B0AFBA'u32 ## What the numbers of a whole font file add up to.
  MaxShortLoca = 2 * 0xFFFF ## The greatest offset a short loca can hold: it stores half.
  MaxPointNumbers = 0x10000 ## Points past these cannot be named by a part.

type
  GlyphState = enum
    gsUnread
    gsOpen ## Its parts are being read.
    gsWhole
    gsDamaged

  GlyphFacts = object
    state: GlyphState
    start, size: int ## The bytes to copy, only of a whole glyph.
    points: int ## Up to `MaxPointNumbers`. For an open glyph, those of the parts so far.

  OpenGlyph = object ## A composite glyph whose parts are being read.
    glyph: int
    bytes: Slice[int]
    pos: int ## Where its next part stands.
    instructed: bool

  GlyphReader = object
    tables: GlyphTables
    glyphs: seq[GlyphFacts]
    open: seq[OpenGlyph] ## Each is a part of the one before.
    bytesLeft: int
      ## Bytes of glyphs that may still be read. The glyphs of a sound font lie side by side.
      ## A loca that runs backward can lay each over the whole table, and then reading them
      ## all would take the square of the font's size.

  FontTable = tuple[tag, bytes: string]

func measureSimple(
    data: string, glyph: Slice[int], contours: int, pos: var int
): tuple[points: int, sound: bool] =
  ## Moves `pos` to the end of a simple glyph, over its coordinates without reading them.
  ## Raises `PdfSyntaxError` when the glyph is cut off. `pos` never passes the glyph's end,
  ## whatever its counts claim.
  let endsSize = 2 * contours
  requireBytes(glyph, HeaderSize, endsSize)
  pos = HeaderSize + endsSize
  let (_, points, sound) = contourEnds(data, glyph, contours)
  let instructionsSize = 2 + u16At(data, glyph, pos)
  requireBytes(glyph, pos, instructionsSize)
  pos += instructionsSize
  var count, coordinates = 0
  while count < points:
    let flag = u8At(data, glyph, pos)
    inc pos
    var times = 1
    if (flag and Repeat) != 0:
      times += u8At(data, glyph, pos)
      inc pos
    count += times
    for (short, same) in [(XShort, XSame), (YShort, YSame)]:
      if (flag and short) != 0:
        coordinates += times
      elif (flag and same) == 0:
        coordinates += 2 * times
  requireBytes(glyph, pos, coordinates)
  pos += coordinates
  # A flag repeated past the last point leaves more flags than points.
  result = (points, sound and count == points)

func readGlyph(r: var GlyphReader, f: SfntFont, glyph: int) =
  ## Finds the bytes of a simple glyph, or of one without a shape. A composite glyph is
  ## opened, for `readNextPart` to go through.
  var facts = GlyphFacts(state: gsDamaged)
  var pos = 0
  try:
    var cut = false
    let bytes = glyphBytes(f.data, r.tables, glyph, cut)
    if bytes.len == 0:
      if not cut:
        facts.state = gsWhole
    elif r.bytesLeft > 0:
      requireBytes(bytes, 0, HeaderSize)
      let contours = i16At(f.data, bytes, 0)
      if contours > 0:
        let (points, sound) = measureSimple(f.data, bytes, contours, pos)
        if sound:
          facts = GlyphFacts(state: gsWhole, start: bytes.a, size: pos, points: points)
      elif contours < 0:
        pos = HeaderSize
        facts = GlyphFacts(state: gsOpen, start: bytes.a)
        r.open.add OpenGlyph(glyph: glyph, bytes: bytes, pos: pos)
      else:
        facts.state = gsWhole # Without contours there is no shape to copy.
  except PdfSyntaxError:
    discard
  r.bytesLeft -= pos
  r.glyphs[glyph] = facts

func endWithInstructions(data: string, open: OpenGlyph): int =
  ## Returns where a composite glyph ends whose parts end at `open.pos`. Instructions that
  ## are cut off do not harm the shape: they are kept as far as they go.
  result = open.pos
  if open.instructed and open.pos + 2 <= open.bytes.len:
    result = min(open.bytes.len, open.pos + 2 + u16At(data, open.bytes, open.pos))

func canPlace(r: GlyphReader, part: Part, whole: int): bool =
  ## Whether the points that a part is placed by are there.
  (part.flags and ArgsAreOffsets) != 0 or
    (part.arg1 < r.glyphs[whole].points and part.arg2 < r.glyphs[part.glyph].points)

func readNextPart(r: var GlyphReader, f: SfntFont) =
  ## Takes one step in the composite glyph opened last: reads the glyph of its next part or,
  ## when that is known, goes on to the part after it. After the last part, and at any
  ## damage, the composite glyph is closed.
  var open = r.open[^1]
  var state = gsDamaged
  try:
    var next = open.pos
    let part = readPart(f.data, open.bytes, next)
    if part.glyph < f.glyphCount and r.bytesLeft > 0:
      case r.glyphs[part.glyph].state
      of gsUnread:
        r.readGlyph(f, part.glyph)
        state = gsOpen
      of gsOpen, gsDamaged:
        discard # An open glyph would hold itself.
      of gsWhole:
        if r.canPlace(part, open.glyph):
          r.bytesLeft -= next - open.pos
          open.pos = next
          open.instructed = open.instructed or (part.flags and HaveInstructions) != 0
          r.glyphs[open.glyph].points = min(
            MaxPointNumbers, r.glyphs[open.glyph].points + r.glyphs[part.glyph].points
          )
          if (part.flags and MoreParts) != 0:
            r.open[^1] = open
            state = gsOpen
          else:
            let size = endWithInstructions(f.data, open)
            r.bytesLeft -= size - open.pos
            r.glyphs[open.glyph].size = size
            state = gsWhole
  except PdfSyntaxError:
    discard
  if state != gsOpen:
    r.glyphs[open.glyph].state = state
    discard r.open.pop

func readGlyphs(f: SfntFont, glyphs: openArray[uint16]): seq[GlyphFacts] =
  ## Reads the glyphs, glyph 0 and all their parts, in an order that does not depend on that
  ## of `glyphs`.
  var used = newSeq[bool](f.glyphCount)
  used[0] = true
  for glyph in glyphs:
    if int(glyph) >= f.glyphCount:
      raise newException(
        PdfValueError,
        "font subset with glyph " & $glyph & " of a font with " & $f.glyphCount &
          " glyphs",
      )
    used[int(glyph)] = true
  var reader = GlyphReader(
    tables: f.glyphTables,
    glyphs: newSeq[GlyphFacts](f.glyphCount),
    bytesLeft: f.data.len,
  )
  for glyph, isUsed in used:
    if isUsed and reader.glyphs[glyph].state == gsUnread:
      reader.readGlyph(f, glyph)
      # A stack of its own, as parts can be nested as deep as the font has glyphs.
      while reader.open.len > 0:
        reader.readNextPart(f)
  result = ensureMove(reader.glyphs)

func putU16(bytes: var string, pos, value: int) =
  bytes[pos] = char(value shr 8 and 0xFF)
  bytes[pos + 1] = char(value and 0xFF)

func putU32(bytes: var string, pos: int, value: uint32) =
  bytes.putU16(pos, int(value shr 16))
  bytes.putU16(pos + 2, int(value and 0xFFFF))

func addU16(bytes: var string, value: int) =
  bytes.setLen(bytes.len + 2)
  bytes.putU16(bytes.len - 2, value)

func addU32(bytes: var string, value: uint32) =
  bytes.setLen(bytes.len + 4)
  bytes.putU32(bytes.len - 4, value)

func outlineTables(
    data: string, glyphs: seq[GlyphFacts]
): tuple[glyf, loca: string, longOffsets: bool] =
  ## Lays the bytes of the glyphs side by side, each on an even offset as a short loca needs.
  var size = 0
  for glyph in glyphs:
    if glyph.state == gsWhole:
      size += glyph.size + glyph.size mod 2
  result.longOffsets = size > MaxShortLoca
  result.glyf = newStringOfCap(size)
  result.loca = newStringOfCap((glyphs.len + 1) * (if result.longOffsets: 4 else: 2))

  template addOffset() =
    if result.longOffsets:
      result.loca.addU32(uint32(result.glyf.len))
    else:
      result.loca.addU16(result.glyf.len div 2)

  for glyph in glyphs:
    addOffset()
    if glyph.state == gsWhole:
      result.glyf.add data.toOpenArray(glyph.start, glyph.start + glyph.size - 1)
      if glyph.size mod 2 != 0:
        result.glyf.add '\0'
  addOffset()
  # Some programs refuse a font whose glyf table has no bytes at all.
  if result.glyf.len == 0:
    result.glyf.add '\0'

func metricsTable(
    f: SfntFont, glyphs: seq[GlyphFacts]
): tuple[hmtx: string, widthCount: int] =
  ## Keeps the width and the bearing of each whole glyph, and gives the empty ones 0.
  ##
  ## Glyphs behind the last width in hmtx share it. As an empty glyph and a whole one may
  ## share one in the font, every glyph up to the last that has a width gets its own here,
  ## and those behind share the 0 of the glyph that follows it.
  var widths = newSeq[int](glyphs.len)
  var lastWide = -1
  for glyph, fact in glyphs:
    if fact.state == gsWhole:
      widths[glyph] = f.advanceWidth(glyph)
      if widths[glyph] > 0:
        lastWide = glyph
  let widthCount = min(glyphs.len, lastWide + 2)
  result = (newStringOfCap(2 * (glyphs.len + widthCount)), widthCount)
  for glyph, fact in glyphs:
    var bearing = 0
    if fact.state == gsWhole:
      try:
        bearing = f.leftSideBearing(glyph)
      except PdfSyntaxError:
        discard # hmtx ends before it. With 0 in its place, viewers find the last width.
    if glyph < widthCount:
      result.hmtx.addU16(widths[glyph])
    result.hmtx.addU16(bearing)

func checksum(bytes: string): uint32 =
  ## Adds up the big-endian numbers of 32 bits, the last one filled up with zeros.
  result = 0
  for i, c in bytes:
    result += uint32(ord(c)) shl (24 - 8 * (i and 3))

func sfntFile(tables: seq[FontTable]): string =
  ## Writes a font file. The tables stand in the order of their tags, and head has zeros for
  ## its adjustment.
  let power = fastLog2(tables.len)
  var start = 12 + 16 * tables.len
  var head = 0
  result = "\x00\x01\x00\x00"
  for value in [tables.len, 16 shl power, power, 16 * tables.len - (16 shl power)]:
    result.addU16(value)
  for (tag, bytes) in tables:
    if tag == "head":
      head = start
    result.add tag
    for value in [checksum(bytes), uint32(start), uint32(bytes.len)]:
      result.addU32(value)
    start += (bytes.len + 3) div 4 * 4
  for (_, bytes) in tables:
    result.add bytes
    while result.len mod 4 != 0:
      result.add '\0'
  result.putU32(head + AdjustmentPos, FileSum - checksum(result))

func requireOutlines(f: SfntFont) =
  # A font starts with its table directory, so only a missing table starts at 0.
  if f.presentPart("glyf").table.a == 0:
    let isCff =
      f.presentPart("CFF ").table.len > 0 or f.presentPart("CFF2").table.len > 0
    if isCff:
      let error = unsupported("an OpenType font with CFF outlines")
      error.msg.add "; embed a TrueType file (.ttf)"
      raise error
    raise unsupported("subset of a font without the table glyf")
  if f.presentPart("loca").table.len == 0:
    raise syntaxError(0, "font without the table \"loca\"")

func subset*(f: SfntFont, glyphs: openArray[uint16], damaged: var seq[uint16]): string =
  ## Returns a TrueType font file with the outlines of `glyphs`, of glyph 0 and of every glyph
  ## these are made of. All other glyphs are empty, with a width and a bearing of 0, and every
  ## glyph keeps its number. A bearing that hmtx lacks is 0 in the file. The same glyphs in
  ## another order, or named twice, give the same bytes.
  ##
  ## The file has the tables head, hhea, hmtx, maxp, loca and glyf, and cvt, fpgm and prep when
  ## the font has them, but no names and no character table. A cvt, fpgm or prep that the end
  ## of the file cuts off is left out: `tableRange` raises for it.
  ##
  ## `damaged` is set to the glyphs that were needed and are left empty, in ascending order:
  ## those cut off or at odds with their own counts, and those with a part that is damaged,
  ## that the font does not have, that holds the glyph itself, or that is placed by points
  ## that are not there. A glyph is also left empty when loca lays so many over one another
  ## that together they would take more bytes than the font file has.
  ##
  ## Whether the font's licence allows embedding is not checked: see `Os2Metrics.embedding`.
  ##
  ## Raises `PdfValueError` for a glyph that the font does not have, `PdfUnsupportedError` for
  ## a font without the table glyf, such as one with CFF outlines, and `PdfSyntaxError` when
  ## loca is missing or head does not say how to read it.
  damaged = @[]
  f.requireOutlines()
  let facts = f.readGlyphs(glyphs)
  for glyph, fact in facts:
    if fact.state == gsDamaged:
      damaged.add uint16(glyph)
  var (glyf, loca, longOffsets) = outlineTables(f.data, facts)
  var (hmtx, widthCount) = f.metricsTable(facts)
  var tables: seq[FontTable] = @[]
  for tag in Tables:
    case tag
    of "glyf":
      tables.add (tag, move(glyf))
    of "loca":
      tables.add (tag, move(loca))
    of "hmtx":
      tables.add (tag, move(hmtx))
    of "hhea":
      var hhea = f.data[f.tableRange(tag)]
      hhea.putU16(WidthCountPos, widthCount)
      tables.add (tag, hhea)
    of "head":
      var head = f.data[f.tableRange(tag)]
      head.putU32(AdjustmentPos, 0)
      head.putU16(LocaFormatPos, ord(longOffsets))
      tables.add (tag, head)
    of "cvt ", "fpgm", "prep":
      let (table, cut) = f.presentPart(tag)
      if table.len > 0 and not cut:
        tables.add (tag, f.data[table])
    else:
      tables.add (tag, f.data[f.tableRange(tag)])
  result = sfntFile(tables)

func subset*(f: SfntFont, glyphs: openArray[uint16]): string =
  ## Does the same without telling which glyphs are damaged and left empty.
  var damaged: seq[uint16] = @[]
  result = f.subset(glyphs, damaged)
