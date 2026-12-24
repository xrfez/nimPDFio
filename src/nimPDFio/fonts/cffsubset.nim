## Cuts a CFF font down to the glyphs that a document uses, for a PDF's FontFile3.
##
## Every glyph and every subroutine keeps its number, so programs, character codes and CIDs
## refer to them as before. The programs that are not used become empty. Those that are used,
## and all hints, are copied unchanged.

import std/[options, sequtils, strbasics, tables]
import ../[limits, objects]
import ./[cff, cffdict, charstring2, sfntcmap]

const
  # The operators whose numbers say where a part of the font lies.
  OpCharset = 15
  OpEncoding = 16
  OpCharstrings = 17
  OpPrivate = 18
  OpSubrs = 19
  OpFontDicts = 12 shl 8 or 36
  OpFontDictSelect = 12 shl 8 or 37

  OpSyntheticBase = 12 shl 8 or 20 ## Names another font of the same data.
  PlacesOfTop = [
    OpCharset, OpEncoding, OpCharstrings, OpPrivate, OpFontDicts, OpFontDictSelect,
    OpSyntheticBase,
  ] ## What is written anew in the main dictionary, or left out.

  NoPlace = 0 .. -1 ## Of an empty private dictionary, which counts as none.
  EmptyGlyph = "\x0E" ## A program that only ends the glyph.
  EmptySubr = "\x0B" ## A subroutine that only returns.

  # Running all programs could take the square of the font's size, as each may run the same
  # subroutines. The bounds rest on nothing but the glyphs taken, so that a subset of a subset
  # has the same.
  FreeSteps = 1 shl 20 ## As many as one glyph can take.
  StepsPerByte = 64 ## Of the programs taken. A font takes about one step for each byte.

type
  GlyphState = enum
    gsUnread
    gsOpen ## Its parts are being read.
    gsWhole
    gsAccented ## Whole, and made of two other glyphs. No part of a glyph can be.
    gsDamaged

  SubrList = object ## Subroutines. Several font dictionaries can share a list.
    index: CffIndex
    reached: seq[bool] ## Whether a glyph that is kept calls it.

  GlyphReader = object
    states: seq[GlyphState]
    lists: seq[SubrList] ## The first one is that of the global subroutines.
    listOf: seq[int] ## The list of each font dictionary's subroutines, 0 for none.
    partGlyphs: Table[int, int]
      ## The glyph of each code met. Finding one goes through the names of all glyphs.
    bytesLeft: int
      ## Bytes of programs that may still be taken. Those of a sound font lie side by side.
      ## Damaged offsets can lay each over the whole font.
    stepsLeft: int ## Steps that programs may still run.

  Places = object ## Where the parts of the new font lie.
    charset, encoding, charstrings, fontDicts, fontDictSelect: int
    private: Slice[int] = NoPlace

# Which programs are used

func initGlyphReader(f: CffFont): GlyphReader =
  result = GlyphReader(
    states: newSeq[GlyphState](f.glyphCount),
    lists: @[SubrList(index: f.globalSubrs, reached: newSeq[bool](f.globalSubrs.count))],
    bytesLeft: f.data.len,
    stepsLeft: FreeSteps,
  )
  for dict in f.fontDicts:
    let index = dict.private.subrs
    var list = 0
    if index.count > 0:
      for i in 1 .. result.lists.high:
        if result.lists[i].index == index:
          list = i
      if list == 0:
        list = result.lists.len
        result.lists.add SubrList(index: index, reached: newSeq[bool](index.count))
    result.listOf.add list

func partGlyph(r: var GlyphReader, f: CffFont, code: int): int =
  if code notin r.partGlyphs:
    r.partGlyphs[code] = f.partGlyph(code)
  result = r.partGlyphs.getOrDefault(code)

func hasPrivate(f: CffFont, glyph: int): bool =
  ## Whether it is known which local subroutines and widths the glyph's program refers to.
  let group = f.groupOf(glyph)
  if group >= 0:
    let private = f.fontDicts[group].private
    result = private.bytes.len > 0 or private.widths.isSome

func take(r: var GlyphReader, f: CffFont, glyph: int, calls: ProgramCalls): bool =
  ## Takes the glyph's program and the subroutines that no glyph before it called. Takes
  ## nothing and returns false when they have more bytes than are left.
  var size = f.charstring(glyph).len
  var added: seq[tuple[list, number: int]] = @[]

  template reach(numbers: seq[int], list: int) =
    for number in numbers:
      if not r.lists[list].reached[number]:
        r.lists[list].reached[number] = true
        added.add (list, number)
        size += entry(f.data, r.lists[list].index, number).bytes.len

  reach(calls.globals, 0)
  reach(calls.locals, r.listOf[f.groupOf(glyph)])
  result = size <= r.bytesLeft
  if result:
    r.bytesLeft -= size
    r.stepsLeft += StepsPerByte * size
  else:
    for (list, number) in added:
      r.lists[list].reached[number] = false

func readGlyph(r: var GlyphReader, f: CffFont, glyph: int) =
  ## Finds out whether a glyph is whole, and takes what it needs. The parts of a glyph are
  ## found by a name of the standard encoding, so there are few of them inside one another.
  r.states[glyph] = gsOpen
  var state = gsDamaged
  if f.charstring(glyph).len > 0 and f.hasPrivate(glyph) and r.stepsLeft > 0:
    let calls = f.programCalls(glyph)
    r.stepsLeft -= calls.steps
    var whole = calls.finished
    for code in calls.parts:
      let part = r.partGlyph(f, code)
      if part > 0 and r.states[part] == gsUnread:
        r.readGlyph(f, part)
      whole = whole and part > 0 and r.states[part] == gsWhole
    if whole and r.take(f, glyph, calls):
      state = if calls.parts.len > 0: gsAccented else: gsWhole
  r.states[glyph] = state

func readGlyphs(f: CffFont, glyphs: openArray[uint16]): GlyphReader =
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
  result = initGlyphReader(f)
  for glyph, isUsed in used:
    if isUsed and result.states[glyph] == gsUnread:
      result.readGlyph(f, glyph)

# Writing numbers, lists and dictionaries

func putNumber(bytes: var string, pos, value, size: int) =
  for i in 0 ..< size:
    bytes[pos + i] = char(value shr (8 * (size - 1 - i)) and 0xFF)

func addNumber(bytes: var string, value, size: int) =
  bytes.setLen(bytes.len + size)
  bytes.putNumber(bytes.len - size, value, size)

func addOffsets(file: var string, sizes: openArray[int]) =
  ## Starts an INDEX of strings with these sizes. The strings themselves come right after.
  file.addNumber(sizes.len, 2)
  if sizes.len > 0:
    var past = 1
    for size in sizes:
      past += size
    var offsetSize = 1
    while past shr (8 * offsetSize) > 0:
      inc offsetSize
    file.addNumber(offsetSize, 1)
    past = 1
    file.addNumber(past, offsetSize)
    for size in sizes:
      past += size
      file.addNumber(past, offsetSize)

func addIndex(file: var string, strings: openArray[string]) =
  file.addOffsets(strings.mapIt(it.len))
  for text in strings:
    file.add text

func addIndex(
    file: var string, data: string, index: CffIndex, kept: seq[bool], other: string
) =
  ## Copies an INDEX, with `other` in the place of the strings that are not kept.
  var sizes = newSeqOfCap[int](index.count)
  for number in 0 ..< index.count:
    sizes.add (if kept[number]: entry(data, index, number).bytes.len
    else: other.len)
  file.addOffsets(sizes)
  for number in 0 ..< index.count:
    if kept[number]:
      let bytes = entry(data, index, number).bytes
      file.add data.toOpenArray(bytes.a, bytes.b)
    else:
      file.add other

func placeEntry(operator: int, values: varargs[int]): string =
  ## An entry of a dictionary. It has the same length whatever the values, so that it can be
  ## written before they are known.
  result = ""
  for value in values:
    result.add '\x1D'
    result.addNumber(value, 4)
  result.addNumber(operator, (if operator > 0xFF: 2 else: 1))

func without(
    data: string, dict: Slice[int], operators: openArray[int]
): tuple[entries, rest: string] =
  ## Copies a dictionary without the entries of `operators`. Damaged entries stay as they
  ## are, and `rest` is what follows the last operator: what they hide must not look as if
  ## the font did not say it. New entries go between the two.
  result = ("", "")
  var pos, start = 0
  try:
    while pos < dict.len:
      let operator = nextOperator(data, dict, pos)
      if operator >= 0:
        if operator notin operators:
          result.entries.add data.toOpenArray(dict.a + start, dict.a + pos - 1)
        start = pos
  except PdfSyntaxError:
    discard
  result.rest = data[dict.a + start .. dict.b]

# Writing the parts of the font

func head(f: CffFont, places: Places): string =
  ## Writes the start of the file. Its length does not depend on the places.
  var (top, rest) = without(f.data, f.topDict, PlacesOfTop)
  top.add placeEntry(OpCharset, places.charset)
  top.add placeEntry(OpCharstrings, places.charstrings)
  if f.isCid:
    top.add placeEntry(OpFontDictSelect, places.fontDictSelect)
    top.add placeEntry(OpFontDicts, places.fontDicts)
  else:
    top.add placeEntry(OpEncoding, places.encoding)
    top.add placeEntry(OpPrivate, places.private.len, places.private.a)
  result = "\1\0\4\4" # Version 1.0, the size of this header, and that of an offset.
  result.addIndex([f.fontName])
  result.addIndex([top & rest])

func addStrings(file: var string, f: CffFont) =
  ## Copies the strings that names refer to by number. A damaged one becomes empty, as
  ## readers of the whole font have it.
  var size = 0
  for number in 0 ..< f.strings.count:
    size += entry(f.data, f.strings, number).bytes.len
  if size > f.data.len:
    raise syntaxError(f.topDict.b, "CFF strings that lie over one another")
  file.addIndex(f.data, f.strings, newSeqWith(f.strings.count, true), "")

func charsetTable(f: CffFont): string =
  ## The names or CIDs of the glyphs after the first, as a list or as ranges, whichever is
  ## shorter. Glyphs that a damaged charset lacks get the number 0, that of .notdef.
  var sids = f.sids
  sids.setLen(f.glyphCount)
  result = "\0"
  var ranges = "\2"
  var first = 1
  for glyph in 1 ..< sids.len:
    let sid = int(sids[glyph])
    result.addNumber(sid, 2)
    if glyph == sids.high or int(sids[glyph + 1]) != sid + 1:
      ranges.addNumber(int(sids[first]), 2)
      ranges.addNumber(glyph - first, 2)
      first = glyph + 1
  if ranges.len < result.len:
    result = ranges

func fontDictSelectTable(f: CffFont): string =
  ## The font dictionary of each glyph, as ranges. A glyph without one is empty in the new
  ## font, and gets the first.
  var ranges = ""
  var count = 0
  var last = -1
  for glyph in 0 ..< f.glyphCount:
    let group = max(f.groupOf(glyph), 0)
    if group != last:
      ranges.addNumber(glyph, 2)
      ranges.addNumber(group, 1)
      inc count
      last = group
  result = "\3"
  result.addNumber(count, 2)
  result.add ranges
  result.addNumber(f.glyphCount, 2)

func addEncoding(file: var string, f: CffFont): int =
  ## Adds the table of codes and returns its place, or the number of a predefined one.
  let table = f.encoding
  result = file.len
  if table.len > 0:
    file.add f.data.toOpenArray(table.a, table.b)
  elif table.a >= 0:
    result = table.a
  else:
    # Of a table that is cut off, the codes that could be read. Each has its glyph's name.
    var supplements = ""
    for code in 0 .. 0xFF:
      let glyph = f.glyphOf(byte(code))
      if glyph in 1 ..< f.sids.len and supplements.len < 3 * 0xFF:
        supplements.addNumber(code, 1)
        supplements.addNumber(int(f.sids[glyph]), 2)
    file.add "\x80\0"
    file.addNumber(supplements.len div 3, 1)
    file.add supplements

func addPrivates(file: var string, f: CffFont, r: GlyphReader): seq[Slice[int]] =
  ## Adds the private dictionaries and then the local subroutines, each once however many
  ## font dictionaries share it. Returns where the dictionary of each font dictionary lies,
  ## `NoPlace` for none.
  result = @[]
  var written = initTable[Slice[int], Slice[int]]()
  var waiting: seq[tuple[pos, start, list: int]] = @[]
  for i, dict in f.fontDicts:
    let old = dict.private.bytes
    if old.len > 0 and old notin written:
      let start = file.len
      let (entries, rest) = without(f.data, old, [OpSubrs])
      file.add entries
      if r.listOf[i] > 0:
        waiting.add (file.len + 1, start, r.listOf[i])
        file.add placeEntry(OpSubrs, 0)
      file.add rest
      written[old] =
        if file.len > start:
          start ..< file.len
        else:
          NoPlace
    result.add written.getOrDefault(old, NoPlace)
  for i in 1 .. r.lists.high:
    # A private dictionary says how far from its own start its subroutines are.
    for (pos, start, list) in waiting:
      if list == i:
        file.putNumber(pos, file.len - start, 4)
    file.addIndex(f.data, r.lists[i].index, r.lists[i].reached, EmptySubr)

func addFontDicts(file: var string, f: CffFont, privates: seq[Slice[int]]) =
  ## Adds the font dictionaries. A font by CID needs one, even if damage hides them all.
  var dicts: seq[string] = @[]
  for i, dict in f.fontDicts:
    let (entries, rest) = without(f.data, dict.bytes, [OpPrivate])
    dicts.add entries & placeEntry(OpPrivate, privates[i].len, privates[i].a) & rest
  if dicts.len == 0:
    dicts.add ""
  file.addIndex(dicts)

func subset*(f: CffFont, glyphs: openArray[uint16], damaged: var seq[uint16]): string =
  ## Returns a CFF font with the programs of `glyphs`, of glyph 0 and of every glyph these are
  ## made of, and the subroutines that they call. All other glyphs are empty, with the default
  ## width, all other subroutines only return, and every glyph and subroutine keeps its
  ## number. The same glyphs in another order, or named twice, give the same bytes.
  ##
  ## Names, CIDs, the encoding, matrices, private dictionaries and hints stay. An entry that is
  ## damaged in a dictionary is copied as it is. When the data has several fonts, the file has
  ## the first one alone.
  ##
  ## `damaged` is set to the glyphs that were needed and are left empty, in ascending order:
  ## those without a program, or whose private dictionary cannot be found, those whose program
  ## `outline` cannot run to its end, as when it calls a missing subroutine, and those with an
  ## accent or letter that is damaged, that the font does not have, or that has an accent
  ## itself. A glyph is also left empty when the font lays so many programs over one another
  ## that together they would take more bytes than the font has, or when they call the same
  ## subroutines so often that running them all would take far longer than reading the font.
  ##
  ## Whether the font's licence allows embedding is not checked.
  ##
  ## Raises `PdfValueError` for a glyph that the font does not have, `PdfUnsupportedError` for
  ## a font whose programs are not of type 2, and `PdfSyntaxError` when its strings lie over
  ## one another.
  damaged = @[]
  if f.charstringType != 2:
    raise unsupported("subset of a CFF font with Type 1 programs")
  let reader = f.readGlyphs(glyphs)
  for glyph, state in reader.states:
    if state == gsDamaged:
      damaged.add uint16(glyph)
  var places = Places()
  result = f.head(places)
  let headSize = result.len
  result.addStrings(f)
  result.addIndex(f.data, f.globalSubrs, reader.lists[0].reached, EmptySubr)
  places.charset = result.len
  result.add f.charsetTable
  if f.isCid:
    places.fontDictSelect = result.len
    result.add f.fontDictSelectTable
  else:
    places.encoding = result.addEncoding(f)
  places.charstrings = result.len
  let kept = reader.states.mapIt(it in {gsWhole, gsAccented})
  result.addIndex(f.data, f.charstrings, kept, EmptyGlyph)
  let privates = result.addPrivates(f, reader)
  if f.isCid:
    places.fontDicts = result.len
    result.addFontDicts(f, privates)
  else:
    places.private = privates[0]
  if result.len > high(int32):
    raise syntaxError(0, "CFF font too large for its offsets")
  result[0 ..< headSize] = f.head(places)

func subset*(f: CffFont, glyphs: openArray[uint16]): string =
  ## Does the same without telling which glyphs are damaged and left empty.
  var damaged: seq[uint16] = @[]
  result = f.subset(glyphs, damaged)
