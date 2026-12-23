## Decodes stream data written as text: ASCIIHexDecode and ASCII85Decode.
##
## Both skip PDF white space (NUL, TAB, LF, FF, CR and SP) and ignore what follows the end
## mark. A vertical tab is not white space, so it is an invalid character. The end mark may
## be missing: the data then ends where the input does.

import ../limits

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

proc addByte(output: var string, value, maxOut: int) =
  if output.len >= maxOut:
    raise limitError("maxDecodedStreamBytes")
  output.add char(value)

proc asciiHexDecode*(src: openArray[byte], maxOut: Natural): string =
  ## Decodes pairs of hexadecimal digits up to `>`. A last digit without a partner counts as
  ## the high half of a byte.
  ##
  ## Raises `PdfSyntaxError` at any other character, and `PdfLimitError` when the output would
  ## pass `maxOut` bytes.
  result = ""
  var high = -1
  for pos, value in src:
    let c = char(value)
    if c == '>':
      break
    if c notin White:
      let digit = hexValue(c)
      if digit < 0:
        raise syntaxError(pos, "invalid ASCIIHex digit")
      if high < 0:
        high = digit
      else:
        result.addByte(high * 16 + digit, maxOut)
        high = -1
  if high >= 0:
    result.addByte(high * 16, maxOut)

proc addGroup(output: var string, group: int64, count, maxOut: int) =
  ## Appends the first `count` of the four bytes in `group`.
  if count > maxOut - output.len:
    raise limitError("maxDecodedStreamBytes")
  for i in 0 ..< count:
    output.add char((group shr (24 - 8 * i)) and 0xff)

proc addShortGroup(output: var string, digits: int64, count, pos, maxOut: int) =
  ## Appends the `count - 1` bytes that a last group of `count` digits holds.
  var lowest = digits
  var highest = digits
  for _ in count ..< 5:
    lowest = lowest * 85
    highest = highest * 85 + 84
  if lowest > MaxGroup:
    raise syntaxError(pos, "ASCII85 group out of range")
  # The encoder dropped digits, so the bytes are those of the highest value they allow. In data
  # cut inside a group of large bytes, that value alone can be out of range.
  output.addGroup(min(highest, MaxGroup), count - 1, maxOut)

func skipStartMark(src: openArray[byte]): int =
  ## Skips leading white space and one `<~`, which some programs write before the digits.
  var pos = 0
  while pos < src.len and char(src[pos]) in White:
    inc pos
  if pos + 1 < src.len and char(src[pos]) == '<' and char(src[pos + 1]) == '~':
    result = pos + 2
  else:
    result = pos

proc checkEndMark(src: openArray[byte], start: int) =
  ## Accepts `~>`, also with white space inside or cut after the `~`.
  var pos = start + 1
  while pos < src.len and char(src[pos]) in White:
    inc pos
  if pos < src.len and char(src[pos]) != '>':
    raise syntaxError(start, "invalid ASCII85 end mark")

proc ascii85Decode*(src: openArray[byte], maxOut: Natural): string =
  ## Decodes groups of five base-85 digits up to `~>`. `z` stands for four zero bytes, and a
  ## last group of two to four digits for one byte fewer than it has digits. A single digit at
  ## the end of input without an end mark is dropped, as it holds no whole byte. A leading
  ## `<~`, after white space, is skipped.
  ##
  ## Raises `PdfSyntaxError` at any other character, at a `z` inside a group, at a group whose
  ## value needs more than 32 bits and at a single digit before `~>`. Raises `PdfLimitError`
  ## when the output would pass `maxOut` bytes.
  result = ""
  var digits = 0'i64
  var count = 0
  var pos = skipStartMark(src)
  while pos < src.len:
    let c = char(src[pos])
    case c
    of '!' .. 'u':
      digits = digits * 85 + (ord(c) - ord('!'))
      inc count
      if count == 5:
        if digits > MaxGroup:
          raise syntaxError(pos, "ASCII85 group out of range")
        result.addGroup(digits, 4, maxOut)
        digits = 0
        count = 0
    of 'z':
      if count > 0:
        raise syntaxError(pos, "ASCII85 z inside a group")
      result.addGroup(0, 4, maxOut)
    of '~':
      checkEndMark(src, pos)
      if count == 1:
        raise syntaxError(pos, "single digit in the last ASCII85 group")
      break
    of White:
      discard
    else:
      raise syntaxError(pos, "invalid ASCII85 digit")
    inc pos
  if count > 1:
    result.addShortGroup(digits, count, pos, maxOut)
