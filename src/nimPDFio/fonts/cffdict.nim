## Reads the lists of byte strings and the dictionaries that a CFF font is made of. A list is
## an INDEX in the format's words, a dictionary a DICT.
##
## Each is read from the font's bytes at a given place. The numbers a dictionary gives are not
## checked against the font: what they mean is up to the caller.

import std/[math, options, tables]
import ../[decimal, limits]
import ./sfntcmap

type
  CffIndex* = object
    ## A numbered list of byte strings, which the format calls an INDEX. The default is empty.
    count*: int ## Strings in the list.
    offsetSize*: int ## Bytes in one offset.
    offsets: int ## Where the first of `count + 1` offsets stands in the data.

  Dict* = object ## A list of operators, each with the numbers before it.
    entries*: Table[int, seq[float64]] ## The last entry of each operator.
    lost*: seq[int] ## The operators of entries that were left out.
    endsEarly: bool
    damaged*: bool ## Whether an entry was left out or mended.

const
  OpEscape* = 12 ## The first byte of an operator of two bytes.
  NoBytes* = 0 .. -1 ## The place of a string that is not there.

  LastOperator = 27 ## The bytes above start a number.
  MaxOperands = 48 ## The format allows no more.
  MaxRealLength = 64 ## Characters of a real number. Sound ones have fewer than 20.

func u8At*(data: string, table: Slice[int], pos: int64): int =
  ## Reads the byte at `pos` bytes into the table. Raises `PdfSyntaxError` when the table
  ## ends before it.
  requireBytes(table, pos, 1)
  result = ord(data[table.a + int(pos)])

# Lists of byte strings

func offsetAt*(data: string, index: CffIndex, number: int): int64 =
  ## Offsets count from the byte before the first string, so the first one is 1.
  let start = index.offsets + number * index.offsetSize
  for i in start ..< start + index.offsetSize:
    result = result shl 8 or int64(ord(data[i]))

func stringsBase*(index: CffIndex): int64 =
  ## Where the byte before the first string stands in the data: the offsets count from it.
  index.offsets + (index.count + 1) * index.offsetSize - 1

func readIndex*(data: string, start: int): CffIndex =
  ## Raises `PdfSyntaxError` when the offsets are not all there. They can still be wrong.
  let table = start .. data.high
  let count = u16At(data, table, 0)
  if count > 0:
    let offsetSize = u8At(data, table, 2)
    if offsetSize notin 1 .. 4:
      raise syntaxError(start + 2, "CFF INDEX with offsets of a wrong size")
    requireBytes(table, 3, (count + 1) * offsetSize)
    result = CffIndex(count: count, offsetSize: offsetSize, offsets: start + 3)

func endOf*(data: string, index: CffIndex, start: int): int =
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

func isSound*(data: string, index: CffIndex): bool =
  ## Whether `entry` finds every string of the list sound.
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

proc lose*(dict: var Dict, operator: int) =
  ## Leaves out an entry. It must not look like one that was never there.
  dict.entries.del operator
  if operator notin dict.lost:
    dict.lost.add operator
  dict.damaged = true

func isLost*(dict: Dict, operator: int): bool =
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

func readDict*(data: string, table: Slice[int]): Dict =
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

proc numbers*(dict: var Dict, operator, count: int): seq[float64] =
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

func wholeNumber*(value: float64): Option[int] =
  ## Returns none for a number that is no size, offset or string number.
  if value >= 0 and value <= float64(high(int32)) and value == trunc(value):
    result = some(int(value))

proc whole*(dict: var Dict, operator, default: int): int =
  ## Returns `default` when there is no such entry, or its number is no whole one.
  result = default
  let found = dict.numbers(operator, 1)
  if found.len > 0:
    let value = found[0].wholeNumber
    if value.isSome:
      result = value.get
    else:
      dict.lose operator

proc requiredOffset*(dict: var Dict, operator: int, part: string): int =
  ## Returns the offset that an entry gives. Raises `PdfSyntaxError`, naming `part` as what
  ## the font lacks, when there is no such entry, or its number is 0 or no offset.
  result = dict.whole(operator, 0)
  if result == 0:
    raise syntaxError(0, "CFF font without " & part)
