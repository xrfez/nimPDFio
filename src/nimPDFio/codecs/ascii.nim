## Decodes stream data written as text: ASCIIHexDecode and ASCII85Decode.
##
## Both skip PDF white space (NUL, TAB, LF, FF, CR and SP) and ignore what follows the end
## mark. A vertical tab is not white space, so it is an invalid character. Data without its
## end mark is cut: it ends where the input does.

import ../limits
import ./decoded

const
  White = {'\0', '\t', '\n', '\f', '\r', ' '}
    ## PDF white space. A vertical tab is invalid.
  MaxGroup = int64(high(uint32)) ## Largest value five ASCII85 digits may stand for.

func hexValue(c: char): int =
  case c
  of '0' .. '9':
    result = ord(c) - ord('0')
  of 'a' .. 'f':
    result = ord(c) - ord('a') + 10
  of 'A' .. 'F':
    result = ord(c) - ord('A') + 10
  else:
    result = -1

proc settle(output: var Decoded, status: DecodeStatus, offset: int) =
  output.status = status
  output.offset = offset

proc addByte(output: var string, value, maxOut: int) =
  if output.len >= maxOut:
    raise limitError("maxDecodedStreamBytes")
  output.add char(value)

proc asciiHexDecode*(src: openArray[byte], maxOut: Natural): Decoded =
  ## Decodes pairs of hexadecimal digits up to `>`. A last digit without a partner before `>`
  ## counts as the high half of a byte. Before a fault or the end of cut data it is left out,
  ## as the other half is not known.
  ##
  ## Any other character is damage. Raises `PdfLimitError` when the output would pass `maxOut`
  ## bytes.
  result = Decoded(status: dsCut, offset: src.len) # until an end mark or a fault is met
  var high = -1
  for pos, value in src:
    let c = char(value)
    let digit = hexValue(c)
    if digit >= 0:
      if high < 0:
        high = digit
      else:
        result.data.addByte(high * 16 + digit, maxOut)
        high = -1
    elif c == '>':
      if high >= 0:
        result.data.addByte(high * 16, maxOut)
      result.settle(dsWhole, 0)
      break
    elif c notin White:
      result.settle(dsDamaged, pos)
      break

proc addGroup(output: var string, group: int64, count, maxOut: int) {.inline.} =
  ## Appends the first `count` of the four bytes in `group`.
  if count > maxOut - output.len:
    raise limitError("maxDecodedStreamBytes")
  for i in 0 ..< count:
    output.add char((group shr (24 - 8 * i)) and 0xff)

func possibleValues(digits: int64, count: int): Slice[int64] =
  ## The values of the groups whose first `count` digits are `digits`. Empty when all of them
  ## need more than 32 bits.
  var lowest = digits
  var highest = digits
  for _ in count ..< 5:
    lowest = lowest * 85
    highest = highest * 85 + 84
  result = lowest .. min(highest, MaxGroup)

func sureBytes(values: Slice[int64], count: int): int =
  ## How many of the first `count` bytes of a group are the same in all of `values`.
  result = 0
  while result < count and
      values.a shr (24 - 8 * result) == values.b shr (24 - 8 * result):
    inc result

proc addShortGroup(
    output: var Decoded, digits: int64, count: int, ended: bool, pos, maxOut: int
) =
  ## Appends what a last group of `count` digits, one to four, holds. `ended` says that an end
  ## mark at `pos` closed it. Otherwise the input ends or is damaged there.
  let values = possibleValues(digits, count)
  if values.a > values.b or (ended and count == 1):
    output.settle(dsDamaged, pos)
  else:
    # An encoder that shortens a group leaves out digits, and its bytes, one fewer than its
    # digits, are those of the highest value. Where digits are lost, any value is possible.
    let known =
      if ended:
        count - 1
      else:
        values.sureBytes(count - 1)
    output.data.addGroup(values.b, known, maxOut)

func skipStartMark(src: openArray[byte]): int =
  ## Skips leading white space and one `<~`, which some programs write before the digits.
  var pos = 0
  while pos < src.len and char(src[pos]) in White:
    inc pos
  if pos + 1 < src.len and char(src[pos]) == '<' and char(src[pos + 1]) == '~':
    result = pos + 2
  else:
    result = pos

proc readEndMark(output: var Decoded, src: openArray[byte], start: int) =
  ## Settles how the data ends from the `~` at `start`. White space may come before its `>`.
  ## Input that ends before the `>` leaves the output cut.
  var pos = start + 1
  while pos < src.len and char(src[pos]) in White:
    inc pos
  if pos < src.len:
    if char(src[pos]) == '>':
      output.settle(dsWhole, 0)
    else:
      output.settle(dsDamaged, start)

proc ascii85Decode*(src: openArray[byte], maxOut: Natural): Decoded =
  ## Decodes groups of five base-85 digits up to `~>`. `z` stands for four zero bytes, and a
  ## last group of two to four digits for one byte fewer than it has digits. A leading `<~`,
  ## after white space, is skipped. A `~` closes the last group even when its `>` is missing or
  ## wrong. Of a group that a cut or a fault breaks off, only the bytes that no missing digit
  ## can change are kept.
  ##
  ## Damage is any other character, a `z` inside a group, a group whose value needs more than
  ## 32 bits, a single digit before `~` and a `~` followed by anything but `>`. Raises
  ## `PdfLimitError` when the output would pass `maxOut` bytes.
  result = Decoded(status: dsCut, offset: src.len) # until an end mark or a fault is met
  var digits = 0'i64
  var count = 0
  var ended = false
  var pos = skipStartMark(src)
  while pos < src.len:
    let c = char(src[pos])
    case c
    of '!' .. 'u':
      digits = digits * 85 + (ord(c) - ord('!'))
      inc count
      if count == 5:
        if digits > MaxGroup:
          result.settle(dsDamaged, pos)
          break
        result.data.addGroup(digits, 4, maxOut)
        digits = 0
        count = 0
    of 'z':
      if count > 0:
        result.settle(dsDamaged, pos)
        break
      result.data.addGroup(0, 4, maxOut)
    of '~':
      result.readEndMark(src, pos)
      ended = true
      break
    of White:
      discard
    else:
      result.settle(dsDamaged, pos)
      break
    inc pos
  if count in 1 .. 4:
    result.addShortGroup(digits, count, ended, pos, maxOut)
