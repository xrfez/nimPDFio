## Reads the structure of a CFF font: its glyphs' names or CIDs, its built-in encoding, and
## where the program of each glyph and the subroutines it calls lie.
##
## The data is a PDF's FontFile3, or the "CFF " table of an OpenType file, cut out with
## `presentPart` of the module sfnt. Only the programs of the glyphs are required. Damage in
## anything else is left out, in part or whole, and named in `CffFont.damagedParts`.
##
## Every part is read by its own counts, anywhere in the data. The font keeps the data, and
## answers with ranges in it. The programs themselves are not run or checked.

import std/[math, options, tables]
import ../[decimal, geometry, limits]
import ./[cffdata, sfntcmap]

type
  CffIndex* = object
    ## A numbered list of byte strings, which the format calls an INDEX. The default is empty.
    count*: int
    offsetSize: int ## Bytes in one offset.
    offsets: int ## Where the first of `count + 1` offsets stands in the data.

  Dict = object ## A list of operators, each with the numbers before it.
    entries: Table[int, seq[float64]] ## The last entry of each operator.
    lost: seq[int] ## The operators of entries that were left out.
    endsEarly: bool
    damaged: bool ## Whether an entry was left out or mended.

  CffWidths* = object
    ## A glyph's program says how far its width is from `nominal`, or nothing when its width
    ## is `default`. Both are in the font's units.
    default*, nominal*: float64

  PrivateDict = object
    bytes*: Slice[int] = 0 .. -1 ## Empty when there is none, or damage hides it.
    widths*: Option[CffWidths] ## None when damage hides them.
    subrs*: CffIndex
    damaged, subrsDamaged: bool

  FontDict = object ## What a group of glyphs shares. A font by name has one group.
    bytes*: Slice[int] = 0 .. -1 ## Empty in a font by name, or when damage hides it.
    matrix: Matrix
    private*: PrivateDict

  CffFont* = object ## One CFF font.
    fontCount*: int ## Fonts in the data. Only the first one is read.
    fontName*: string ## The PostScript name, in the font's own bytes.
    glyphCount*: int
    isCid*: bool ## Whether glyphs have CIDs. They have names otherwise.
    registry*, ordering*: string ## The character collection of a font by CID.
    supplement*: int
    xMin*, yMin*, xMax*, yMax*: float64
      ## The box around all glyphs in the font's units. All zero when the font has none.
    charstringType*: int ## The kind of the glyphs' programs: 2, or 1 in some old fonts.
    damagedParts*: seq[string]
      ## The parts that are damaged and yet did not raise, each once: "header", "Name INDEX",
      ## "Top DICT", "String INDEX", "Global Subr INDEX", "CharStrings", "charset",
      ## "Encoding", "FDArray", "FDSelect", "Private" and "Subrs".
      ##
      ## "charset" is also listed when it gives a glyph a string the font does not have,
      ## "Encoding" when it gives a code a glyph the font does not have, and "FDSelect" when
      ## it puts a glyph in a group the font does not have.
    data: string
    topDict*: Slice[int] ## Where the main dictionary lies.
    strings*, charstrings*, globalSubrs*: CffIndex
    sids*: seq[uint16]
      ## Of each glyph the CID, or the number of its name. A damaged charset lacks the last ones.
    glyphOfSid: Table[uint16, uint16] ## The first glyph of each number in `sids`.
    encoding*: Slice[int] = -1 .. -2
      ## The table that gives the codes. A predefined one is empty and starts at its number.
      ## The start is -1 in a font by CID, and when damage hides the table or cuts it off.
    codes: array[256, uint16] ## The glyph of each code.
    codeSids: array[256, uint16] ## The number of the name at each code, 0 for none.
    matrix: Matrix ## Of a glyph without a font dictionary.
    fontDicts*: seq[FontDict]
    groups: seq[int16]
      ## The font dictionary of each glyph, -1 for none. Empty in a font by name.

  PrivateReader = object
    ## Font dictionaries can share a private one, or its subroutines. Each is read once.
    privates: Table[Slice[int], PrivateDict]
    subrs: Table[int, tuple[index: CffIndex, sound: bool]] ## By where they start.
    unread: int
      ## Bytes that may still be read. Sound dictionaries do not overlap, so all of them take
      ## no more than the data has. Damaged ones could lay the same bytes over one another.

const
  # The operators of a DICT. Those of two bytes start with 12.
  OpFontBox = 5
  OpCharset = 15
  OpEncoding = 16
  OpCharstrings = 17
  OpPrivate = 18
  OpSubrs = 19
  OpDefaultWidth = 20
  OpNominalWidth = 21
  OpEscape = 12
  OpCharstringType = OpEscape shl 8 or 6
  OpFontMatrix = OpEscape shl 8 or 7
  OpRos = OpEscape shl 8 or 30 ## Registry, ordering and supplement.
  OpFontDicts = OpEscape shl 8 or 36
  OpFontDictSelect = OpEscape shl 8 or 37

  LastOperator = 27 ## The bytes above start a number.
  MaxOperands = 48 ## The format allows no more.
  MaxRealLength = 64 ## Characters of a real number. Sound ones have fewer than 20.
  MaxNameLength = 127 ## PostScript allows no more.
  MaxFontDicts = 256 ## A glyph names its font dictionary with one byte.
  DefaultMatrix: Matrix = [0.001, 0, 0, 0.001, 0, 0]
  NoBytes = 0 .. -1

proc addDamage(f: var CffFont, part: string) =
  if part notin f.damagedParts:
    f.damagedParts.add part

template lesser(f: var CffFont, part: string, body: untyped) =
  ## Runs `body`, which reads a part the glyphs do not need. What it read before it raised
  ## stays.
  try:
    body
  except PdfSyntaxError:
    f.addDamage(part)

func u8At(data: string, table: Slice[int], pos: int64): int =
  requireBytes(table, pos, 1)
  result = ord(data[table.a + int(pos)])

# Lists of byte strings

func offsetAt(data: string, index: CffIndex, number: int): int64 =
  ## Offsets count from the byte before the first string, so the first one is 1.
  let start = index.offsets + number * index.offsetSize
  for i in start ..< start + index.offsetSize:
    result = result shl 8 or int64(ord(data[i]))

func stringsBase(index: CffIndex): int64 =
  index.offsets + (index.count + 1) * index.offsetSize - 1

func readIndex(data: string, start: int): CffIndex =
  ## Raises `PdfSyntaxError` when the offsets are not all there. They can still be wrong.
  let table = start .. data.high
  let count = u16At(data, table, 0)
  if count > 0:
    let offsetSize = u8At(data, table, 2)
    if offsetSize notin 1 .. 4:
      raise syntaxError(start + 2, "CFF INDEX with offsets of a wrong size")
    requireBytes(table, 3, (count + 1) * offsetSize)
    result = CffIndex(count: count, offsetSize: offsetSize, offsets: start + 3)

func endOf(data: string, index: CffIndex, start: int): int =
  ## Returns where the part after the INDEX at `start` begins.
  if index.count == 0:
    result = start + 2
  else:
    let last = offsetAt(data, index, index.count)
    if last < 1 or index.stringsBase + last > data.len:
      raise syntaxError(start, "CFF INDEX runs past the end of the font")
    result = int(index.stringsBase + last)

func entry*(
    data: string, index: CffIndex, number: int
): tuple[bytes: Slice[int], sound: bool] =
  ## Finds one string. `bytes` is empty when there is none, or its offsets are damaged.
  result = (NoBytes, false)
  if number in 0 ..< index.count:
    let start = offsetAt(data, index, number)
    let past = offsetAt(data, index, number + 1)
    if start >= 1 and start <= past and index.stringsBase + past <= data.len:
      result.sound = true
      result.bytes = int(index.stringsBase + start) ..< int(index.stringsBase + past)

func isSound(data: string, index: CffIndex): bool =
  result = true
  for i in 0 ..< index.count:
    if not entry(data, index, i).sound:
      return false

# Dictionaries

func readReal(data: string, table: Slice[int], pos: var int): Option[float64] =
  ## Reads the digits of a real number, two to a byte. Returns none when they are no number.
  const Characters =
    ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", ".", "E", "E-", "", "-"]
  var text = ""
  var sound = true
  var ended = false
  while not ended:
    let pair = u8At(data, table, pos)
    inc pos
    for digit in [pair shr 4, pair and 0xF]:
      if digit == 0xF:
        ended = true
      elif not ended:
        if digit == 0xD or text.len >= MaxRealLength:
          sound = false
        else:
          text.add Characters[digit]
  var value = 0.0
  if sound and text.len > 0 and parseDecimal(text, value) == text.len:
    if abs(value) < Inf:
      result = some(value)

func readNumber(data: string, table: Slice[int], pos: var int): Option[float64] =
  ## Reads a number and moves `pos` past it. Returns none for one that cannot be used, and
  ## raises `PdfSyntaxError` when the dictionary ends inside it.
  let first = u8At(data, table, pos)
  inc pos
  case first
  of 28:
    result = some(float64(i16At(data, table, pos)))
    pos += 2
  of 29:
    result = some(float64(cast[int32](uint32(u32At(data, table, pos)))))
    pos += 4
  of 30:
    result = readReal(data, table, pos)
  of 32 .. 246:
    result = some(float64(first - 139))
  of 247 .. 250:
    result = some(float64((first - 247) * 256 + u8At(data, table, pos) + 108))
    inc pos
  of 251 .. 254:
    result = some(float64(-(first - 251) * 256 - u8At(data, table, pos) - 108))
    inc pos
  else:
    result = none(float64) # 31 and 255 are reserved.

proc lose(dict: var Dict, operator: int) =
  ## Leaves out an entry. It must not look like one that was never there.
  dict.entries.del operator
  if operator notin dict.lost:
    dict.lost.add operator
  dict.damaged = true

func isLost(dict: Dict, operator: int): bool =
  ## Whether damage hides what the dictionary says of the operator, so that no default holds.
  operator notin dict.entries and (dict.endsEarly or operator in dict.lost)

func readOperator(data: string, table: Slice[int], pos: var int): int =
  result = u8At(data, table, pos)
  inc pos
  if result == OpEscape:
    result = OpEscape shl 8 or u8At(data, table, pos)
    inc pos

func nextOperator*(data: string, dict: Slice[int], pos: var int): int =
  ## Moves `pos`, which counts from the start of a dictionary, past one operator or number.
  ## Returns the operator, or -1 for a number. Raises `PdfSyntaxError` when it is cut off.
  result = -1
  if u8At(data, dict, pos) <= LastOperator:
    result = readOperator(data, dict, pos)
  else:
    discard readNumber(data, dict, pos)

func readDict(data: string, table: Slice[int]): Dict =
  ## Reads a dictionary, without the entries that have an unusable number. Of one that ends
  ## inside an entry, those before it stay.
  var pos = 0
  var operands: seq[float64] = @[]
  var sound = true
  try:
    while pos < table.len:
      if u8At(data, table, pos) <= LastOperator:
        let operator = readOperator(data, table, pos)
        if sound:
          result.entries[operator] = operands
        else:
          result.lose operator
        operands.setLen 0
        sound = true
      else:
        let number = readNumber(data, table, pos)
        if number.isSome and operands.len < MaxOperands:
          operands.add number.get
        else:
          sound = false
    result.endsEarly = operands.len > 0 or not sound
  except PdfSyntaxError:
    result.endsEarly = true
  if result.endsEarly:
    result.damaged = true

proc numbers(dict: var Dict, operator, count: int): seq[float64] =
  ## Returns the `count` numbers of an entry, or none of them when there is no such entry or
  ## it is too short. An entry that is too long gives its first ones, as in other readers.
  if operator in dict.entries:
    result = dict.entries.getOrDefault(operator)
    if result.len < count:
      dict.lose operator
      result.setLen 0
    elif result.len > count:
      dict.damaged = true
      result.setLen count

func wholeNumber(value: float64): Option[int] =
  ## Returns none for a number that is no size, offset or string number.
  if value >= 0 and value <= float64(high(int32)) and value == trunc(value):
    result = some(int(value))

proc whole(dict: var Dict, operator, default: int): int =
  ## Returns `default` when there is no such entry, or its number is no whole one.
  result = default
  let found = dict.numbers(operator, 1)
  if found.len > 0:
    let value = found[0].wholeNumber
    if value.isSome:
      result = value.get
    else:
      dict.lose operator

proc requiredOffset(dict: var Dict, operator: int, part: string): int =
  result = dict.whole(operator, 0)
  if result == 0:
    raise syntaxError(0, "CFF font without " & part)

func isUsable(m: Matrix): bool =
  ## Whether the matrix gives a glyph an area.
  let size = abs(m[0] * m[3] - m[1] * m[2])
  result = size > 0 and size < Inf and abs(m[4]) < Inf and abs(m[5]) < Inf

proc fontMatrix(dict: var Dict): Option[Matrix] =
  let found = dict.numbers(OpFontMatrix, 6)
  if found.len > 0:
    var matrix = DefaultMatrix
    for i, value in found:
      matrix[i] = value
    if matrix.isUsable:
      result = some(matrix)
    else:
      dict.lose OpFontMatrix

# Strings and glyph names

func stringBytes(f: CffFont, sid: int): Slice[int] =
  ## Finds one of the font's own strings.
  entry(f.data, f.strings, sid - StandardStrings.len).bytes

func text(f: CffFont, sid: int): string =
  if sid < StandardStrings.len:
    result = StandardStrings[sid]
  else:
    result = f.data[f.stringBytes(sid)]

func isText(f: CffFont, sid: int, text: string): bool =
  ## Compares as `text` does, without a copy.
  if sid < StandardStrings.len:
    result = StandardStrings[sid] == text
  else:
    let bytes = f.stringBytes(sid)
    result = f.data.toOpenArray(bytes.a, bytes.b) == text.toOpenArray(0, text.high)

# Parts of the font

proc readCharstrings(f: var CffFont, top: var Dict, maxGlyphs: int) =
  let start = top.requiredOffset(OpCharstrings, "CharStrings")
  f.charstrings = readIndex(f.data, start)
  f.glyphCount = f.charstrings.count
  if f.glyphCount > maxGlyphs:
    raise limitError("maxGlyphs")
  var hasProgram = false
  for glyph in 0 ..< f.glyphCount:
    let (bytes, sound) = entry(f.data, f.charstrings, glyph)
    if not sound:
      f.addDamage "CharStrings"
    elif bytes.len > 0:
      hasProgram = true
  if not hasProgram:
    raise syntaxError(start, "CFF font without CharStrings")

proc readCollection(f: var CffFont, top: var Dict) =
  f.isCid = OpRos in top.entries or OpRos in top.lost
  let ros = top.numbers(OpRos, 3)
  if ros.len > 0:
    let registry = ros[0].wholeNumber
    let ordering = ros[1].wholeNumber
    let supplement = ros[2].wholeNumber
    if registry.isSome and ordering.isSome and supplement.isSome:
      f.registry = f.text(registry.get)
      f.ordering = f.text(ordering.get)
      f.supplement = supplement.get
    else:
      top.lose OpRos

proc readPredefinedCharset(f: var CffFont, number: int) =
  let sids = PredefinedCharsets[number]
  for glyph in 1 ..< min(f.glyphCount, sids.len):
    f.sids.add sids[glyph]
  if f.glyphCount > sids.len:
    f.addDamage "charset"

proc readCharsetRanges(f: var CffFont, table: Slice[int], countSize: int) =
  ## Each range has its first number and how many follow it, in one or two bytes.
  var pos = 1
  while f.sids.len < f.glyphCount:
    let first = u16At(f.data, table, pos)
    let following =
      if countSize == 1:
        u8At(f.data, table, pos + 2)
      else:
        u16At(f.data, table, pos + 2)
    pos += 2 + countSize
    for sid in first .. first + min(following, f.glyphCount - f.sids.len - 1):
      if sid > 0xFFFF:
        raise syntaxError(table.a + pos, "CFF charset passes the last number")
      f.sids.add uint16(sid)

proc readCharset(f: var CffFont, top: var Dict) =
  ## Reads the names or CIDs of all glyphs. That of glyph 0 is always 0 and not in the data.
  let start = top.whole(OpCharset, 0)
  f.sids = newSeqOfCap[uint16](f.glyphCount)
  f.sids.add 0
  if top.isLost(OpCharset):
    f.addDamage "charset"
  elif start < PredefinedCharsets.len:
    f.readPredefinedCharset(start)
  else:
    let table = start .. f.data.high
    f.lesser("charset"):
      let format = u8At(f.data, table, 0)
      case format
      of 0:
        while f.sids.len < f.glyphCount:
          f.sids.add uint16(u16At(f.data, table, 2 * f.sids.len - 1))
      of 1, 2:
        f.readCharsetRanges(table, format)
      else:
        raise syntaxError(start, "CFF charset of an unknown format")
  let stringCount = StandardStrings.len + f.strings.count
  for glyph, sid in f.sids:
    if not f.isCid and int(sid) >= stringCount:
      f.addDamage "charset"
    discard f.glyphOfSid.hasKeyOrPut(sid, uint16(glyph))

proc setCode(f: var CffFont, code, glyph: int) =
  if code <= 0xFF and glyph < f.glyphCount:
    f.codes[code] = uint16(glyph)
    f.codeSids[code] =
      if glyph < f.sids.len:
        f.sids[glyph]
      else:
        0
  else:
    f.addDamage "Encoding"

proc readEncodingTable(f: var CffFont, table: Slice[int]) =
  ## The codes come in the order of the glyphs, from glyph 1 on.
  let format = u8At(f.data, table, 0)
  let count = u8At(f.data, table, 1)
  var pos = 2
  case format and 0x7F
  of 0:
    for glyph in 1 .. count:
      f.setCode(u8At(f.data, table, pos), glyph)
      inc pos
  of 1:
    var glyph = 1
    for _ in 1 .. count:
      let first = u8At(f.data, table, pos)
      let last = first + u8At(f.data, table, pos + 1)
      pos += 2
      for code in first .. last:
        f.setCode(code, glyph)
        inc glyph
  else:
    raise syntaxError(table.a, "CFF encoding of an unknown format")
  if format >= 0x80:
    # Supplements: further codes, each with the name of its glyph.
    for i in 0 ..< u8At(f.data, table, pos):
      let code = u8At(f.data, table, pos + 1 + 3 * i)
      let sid = uint16(u16At(f.data, table, pos + 2 + 3 * i))
      f.setCode(code, int(f.glyphOfSid.getOrDefault(sid)))
      f.codeSids[code] = sid # also of a name that no glyph has
      if sid notin f.glyphOfSid:
        f.addDamage "Encoding"
    pos += 1 + 3 * u8At(f.data, table, pos)
  f.encoding = table.a ..< table.a + pos

proc readEncoding(f: var CffFont, top: var Dict) =
  let start = top.whole(OpEncoding, 0)
  if top.isLost(OpEncoding):
    f.addDamage "Encoding"
  elif start < PredefinedEncodings.len:
    f.encoding = start ..< start
    for code, sid in PredefinedEncodings[start]:
      f.codes[code] = f.glyphOfSid.getOrDefault(sid)
      f.codeSids[code] = uint16(sid)
  else:
    f.lesser("Encoding"):
      f.readEncodingTable(start .. f.data.high)

# Private dictionaries

proc spend(reader: var PrivateReader, bytes: int): bool =
  ## Whether so many bytes may still be read.
  result = bytes <= reader.unread
  if result:
    reader.unread -= bytes

proc readSubrs(
    reader: var PrivateReader, data: string, start: int
): tuple[index: CffIndex, sound: bool] =
  ## Reads the local subroutines at `start`. When they are not sound, some can still be there.
  if start in reader.subrs:
    result = reader.subrs.getOrDefault(start)
  else:
    try:
      let index = readIndex(data, start)
      if reader.spend((index.count + 1) * index.offsetSize):
        result = (index, isSound(data, index))
    except PdfSyntaxError:
      result = (CffIndex(), false)
    reader.subrs[start] = result

proc widths(dict: var Dict): Option[CffWidths] =
  ## A width that the dictionary does not give is 0.
  let default = dict.numbers(OpDefaultWidth, 1)
  let nominal = dict.numbers(OpNominalWidth, 1)
  if not dict.isLost(OpDefaultWidth) and not dict.isLost(OpNominalWidth):
    result = some(
      CffWidths(
        default: (if default.len > 0: default[0] else: 0.0),
        nominal: (if nominal.len > 0: nominal[0] else: 0.0),
      )
    )

proc readPrivate(
    reader: var PrivateReader, data: string, place: seq[float64]
): PrivateDict =
  ## Reads the private dictionary with the size and offset in `place`.
  result = PrivateDict(damaged: true)
  let size = place[0].wholeNumber
  let start = place[1].wholeNumber
  if size.isSome and start.isSome:
    let bytes = start.get ..< start.get + size.get
    if bytes in reader.privates:
      result = reader.privates.getOrDefault(bytes)
    elif bytes.b < data.len and reader.spend(size.get):
      var dict = readDict(data, bytes)
      let subrs = dict.whole(OpSubrs, 0) # From the start of this dictionary.
      result = PrivateDict(bytes: bytes, widths: dict.widths)
      result.damaged = dict.damaged
      if subrs > 0:
        let read = reader.readSubrs(data, bytes.a + subrs)
        result.subrs = read.index
        result.subrsDamaged = not read.sound
      reader.privates[bytes] = result

proc readPrivate(
    f: var CffFont, reader: var PrivateReader, dict: var Dict
): PrivateDict =
  ## Reads the private dictionary that `dict` names. A font without one has the widths 0.
  result = PrivateDict(widths: some(CffWidths()))
  let place = dict.numbers(OpPrivate, 2)
  if place.len > 0:
    result = reader.readPrivate(f.data, place)
    if result.damaged:
      f.addDamage "Private"
    if result.subrsDamaged:
      f.addDamage "Subrs"
  elif dict.isLost(OpPrivate):
    result = PrivateDict()
    f.addDamage "Private"

proc readFontDicts(f: var CffFont, start: int, topMatrix: Option[Matrix]) =
  ## Reads the font dictionaries of a font by CID. One that is damaged keeps its number.
  var reader = PrivateReader(unread: f.data.len)
  let index = readIndex(f.data, start)
  if index.count notin 1 .. MaxFontDicts:
    f.addDamage "FDArray"
  for i in 0 ..< min(index.count, MaxFontDicts):
    let (bytes, sound) = entry(f.data, index, i)
    var group = FontDict(matrix: f.matrix)
    if sound and reader.spend(bytes.len):
      group.bytes = bytes
      var dict = readDict(f.data, bytes)
      let own = dict.fontMatrix
      if own.isSome:
        # The group's own matrix comes first, then that of the whole font.
        let both = topMatrix.get(IdentityMatrix) * own.get
        if both.isUsable:
          group.matrix = both
        else:
          dict.lose OpFontMatrix
      group.private = f.readPrivate(reader, dict)
      if dict.damaged:
        f.addDamage "FDArray"
    else:
      f.addDamage "FDArray"
    f.fontDicts.add group

proc setGroup(f: var CffFont, glyph, group: int) =
  if group < f.fontDicts.len:
    f.groups[glyph] = int16(group)
  else:
    f.addDamage "FDSelect"

proc readGroups(f: var CffFont, start: int) =
  ## Reads which font dictionary each glyph uses.
  let table = start .. f.data.high
  case u8At(f.data, table, 0)
  of 0:
    for glyph in 0 ..< f.glyphCount:
      f.setGroup(glyph, u8At(f.data, table, 1 + glyph))
  of 3:
    # Ranges in order, each up to the first glyph of the next. A last one ends them.
    var first = u16At(f.data, table, 3)
    if first > 0:
      f.addDamage "FDSelect"
    for i in 0 ..< u16At(f.data, table, 1):
      let group = u8At(f.data, table, 5 + 3 * i)
      let past = u16At(f.data, table, 6 + 3 * i)
      if past <= first:
        raise syntaxError(table.a + 6 + 3 * i, "CFF FDSelect out of order")
      for glyph in first ..< min(past, f.glyphCount):
        f.setGroup(glyph, group)
      first = past
    if first < f.glyphCount:
      f.addDamage "FDSelect"
  else:
    raise syntaxError(start, "CFF FDSelect of an unknown format")

proc readGroupedFont(f: var CffFont, top: var Dict, topMatrix: Option[Matrix]) =
  ## Reads what a font by CID has for its groups of glyphs.
  f.lesser("FDArray"):
    f.readFontDicts(top.requiredOffset(OpFontDicts, "FDArray"), topMatrix)
  f.groups = newSeq[int16](f.glyphCount)
  if f.fontDicts.len != 1:
    # With only one dictionary there is no other a damaged FDSelect could mean.
    for group in f.groups.mitems:
      group = -1
  f.lesser("FDSelect"):
    f.readGroups(top.requiredOffset(OpFontDictSelect, "FDSelect"))

proc readTop(f: var CffFont, top: var Dict, maxGlyphs: int) =
  ## Reads everything that the font's main dictionary leads to.
  f.readCharstrings(top, maxGlyphs)
  f.readCollection(top)
  f.charstringType = top.whole(OpCharstringType, 2)
  let box = top.numbers(OpFontBox, 4)
  if box.len > 0:
    (f.xMin, f.yMin, f.xMax, f.yMax) = (box[0], box[1], box[2], box[3])
  f.readCharset(top)
  let matrix = top.fontMatrix
  f.matrix = matrix.get(DefaultMatrix)
  if f.isCid:
    f.readGroupedFont(top, matrix)
  else:
    f.readEncoding(top)
    var reader = PrivateReader(unread: f.data.len)
    f.fontDicts.add FontDict(matrix: f.matrix, private: f.readPrivate(reader, top))
  if top.damaged:
    f.addDamage "Top DICT"

proc readHeader(f: var CffFont): int =
  ## Returns where the lists after the header start.
  let file = 0 .. f.data.high
  let version = u8At(f.data, file, 0)
  if version == 2:
    raise unsupported("CFF2")
  elif version != 1:
    raise syntaxError(0, "not a CFF font")
  const HeaderSize = 4
  result = u8At(f.data, file, 2)
  if result < HeaderSize:
    result = HeaderSize
    f.addDamage "header"

proc readShared(f: var CffFont, tops: CffIndex, topsStart: int) =
  ## Reads the strings and the global subroutines, which follow the main dictionaries.
  var next = -1
  f.lesser("String INDEX"):
    let start = endOf(f.data, tops, topsStart)
    f.strings = readIndex(f.data, start)
    if not isSound(f.data, f.strings):
      f.addDamage "String INDEX"
    next = endOf(f.data, f.strings, start)
  if next < 0:
    f.addDamage "Global Subr INDEX" # Only the end of the strings says where it starts.
  else:
    f.lesser("Global Subr INDEX"):
      f.globalSubrs = readIndex(f.data, next)
      if not isSound(f.data, f.globalSubrs):
        f.addDamage "Global Subr INDEX"

# What callers ask

func data*(f: CffFont): lent string {.inline.} =
  ## The bytes the font was read from. All ranges are ranges in it.
  f.data

func glyphName*(f: CffFont, glyph: Natural): string =
  ## The glyph's name, empty when the font does not name it or has CIDs.
  if not f.isCid and glyph < f.sids.len:
    result = f.text(int(f.sids[glyph]))

func cid*(f: CffFont, glyph: Natural): Option[int] =
  ## The glyph's CID, none when the font does not give it one or has names.
  if f.isCid and glyph < f.sids.len:
    result = some(int(f.sids[glyph]))

func glyphOf*(f: CffFont, name: string): int =
  ## Finds the first glyph with the name. Returns 0 when there is none, as in every font by
  ## CID. The search looks at one glyph after the other.
  result = 0
  if not f.isCid and name.len > 0:
    for glyph, sid in f.sids:
      if f.isText(int(sid), name):
        return glyph

func glyphOf*(f: CffFont, code: byte): int {.inline.} =
  ## Finds the glyph of a code in the font's built-in encoding. Returns 0 when there is none,
  ## as in every font by CID.
  int(f.codes[code])

func codeName*(f: CffFont, code: byte): string =
  ## The name at a code of the font's built-in encoding, also when the font has no glyph of
  ## that name. Empty when the encoding leaves the code out, and in every font by CID. A
  ## name longer than PostScript allows is left out: one string can name every code.
  let sid = int(f.codeSids[code])
  if sid > 0 and f.stringBytes(sid).len <= MaxNameLength:
    result = f.text(sid)

func glyphOfCid*(f: CffFont, cid: int): int =
  ## Finds the first glyph with the CID. Returns 0 when there is none, as in every font by
  ## name. There a PDF's CIDs are the numbers of the glyphs themselves.
  if f.isCid and cid in 0 .. 0xFFFF:
    result = int(f.glyphOfSid.getOrDefault(uint16(cid)))

func charstring*(f: CffFont, glyph: Natural): Slice[int] =
  ## Returns where the glyph's program lies in `data`, ready for `toOpenArrayByte`. The range
  ## is empty when the font has no such glyph, or damage hides its program.
  entry(f.data, f.charstrings, glyph).bytes

func isCut*(f: CffFont): bool =
  ## Whether the data ends before the programs of all glyphs. The last ones are missing then.
  let past = offsetAt(f.data, f.charstrings, f.charstrings.count)
  result = f.charstrings.stringsBase + past > f.data.len

func globalSubrCount*(f: CffFont): int {.inline.} =
  ## The number of subroutines for all glyphs. A program calls them by a number that is
  ## biased by this count.
  f.globalSubrs.count

func globalSubr*(f: CffFont, index: int): Slice[int] =
  ## Returns where a subroutine lies in `data`, counted from 0 without the bias. The range is
  ## empty and starts at 0 when there is none, or damage hides it. That of a subroutine
  ## without bytes is empty too, but starts after 0.
  entry(f.data, f.globalSubrs, index).bytes

func groupOf*(f: CffFont, glyph: int): int =
  ## Returns the number of the glyph's font dictionary, -1 for none.
  if glyph >= f.glyphCount:
    result = -1
  elif f.isCid:
    result = int(f.groups[glyph])
  else:
    result = 0

func subrsOf(f: CffFont, glyph: int): CffIndex =
  let group = f.groupOf(glyph)
  if group >= 0:
    result = f.fontDicts[group].private.subrs

func localSubrCount*(f: CffFont, glyph: Natural): int =
  ## The number of subroutines for the glyph's group, or for all glyphs of a font by name.
  f.subrsOf(glyph).count

func localSubr*(f: CffFont, glyph: Natural, index: int): Slice[int] =
  ## Returns where a subroutine that the glyph's program can call lies, as `globalSubr` does:
  ## a missing one starts at 0, an empty one after it.
  entry(f.data, f.subrsOf(glyph), index).bytes

func widths*(f: CffFont, glyph: Natural): Option[CffWidths] =
  ## The two numbers that the width in the glyph's program is based on. None when the font has
  ## no such glyph, or damage hides them.
  let group = f.groupOf(glyph)
  if group >= 0:
    result = f.fontDicts[group].private.widths

func fontMatrix*(f: CffFont, glyph: Natural): Matrix =
  ## The matrix from the units of the glyph's program to em units, 1.0 being the font size.
  ## It scales by 1/1000 when the font gives none, or damage hides it.
  let group = f.groupOf(glyph)
  result =
    if group >= 0:
      f.fontDicts[group].matrix
    else:
      f.matrix

proc parseCff*(data: sink string, maxGlyphs: Natural): CffFont =
  ## Reads the first font of `data` and keeps `data`.
  ##
  ## Damage that leaves programs of glyphs does not raise: see `CffFont.damagedParts`.
  ##
  ## Raises `PdfSyntaxError` when the data is no CFF font, or no program of a glyph can be
  ## found, `PdfLimitError` for more than `maxGlyphs` glyphs, and `PdfUnsupportedError` for
  ## CFF2.
  result = CffFont(data: ensureMove(data))
  let namesStart = result.readHeader()
  let names = readIndex(result.data, namesStart)
  let topsStart = endOf(result.data, names, namesStart)
  let tops = readIndex(result.data, topsStart)
  let (topBytes, _) = entry(result.data, tops, 0)
  let (nameBytes, nameSound) = entry(result.data, names, 0)
  result.fontCount = tops.count
  result.topDict = topBytes
  result.fontName = result.data[nameBytes]
  if not nameSound or names.count != tops.count:
    result.addDamage "Name INDEX"
  result.readShared(tops, topsStart)
  var top = readDict(result.data, topBytes)
  result.readTop(top, maxGlyphs)
