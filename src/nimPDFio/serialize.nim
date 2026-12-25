## Serializes PDF objects as file bytes.

import std/[math, strutils]
from std/strbasics import add
import ./objects

const
  HexDigits = "0123456789abcdef"
  # Name escapes cover delimiters, non-printable bytes and # (ISO 32000-1, 7.3.5). The
  # standard has no name with a zero byte, but files do, and `#00` keeps it.
  RegularNameChars =
    {'!' .. '~'} - {'#', '(', ')', '<', '>', '[', ']', '{', '}', '/', '%'}
  PrintableStringChars = {' ' .. '~'} - {'(', ')', '\\'}

proc spellOutExponent(dst: var string, start, mark: int) =
  # Rewrites the number at `start`, whose exponent is at `mark`, with the zeros that the
  # exponent stands for, as PDF numbers have none: -1.5e-9 becomes -0.0000000015.
  # Read by hand: `parseInt` can raise, and callers would have to list its `ValueError`.
  var exponent = 0
  for i in mark + 1 ..< dst.len:
    if dst[i] in Digits:
      exponent = exponent * 10 + ord(dst[i]) - ord('0')
  if dst[mark + 1] == '-':
    exponent = -exponent
  let isNegative = dst[start] == '-'
  var digits = dst[start + ord(isNegative) ..< mark]
  if digits.len > 1:
    digits.delete(1 .. 1) # The point always follows the first digit.
  dst.setLen(start)
  if isNegative:
    dst.add '-'
  if exponent < 0:
    dst.add "0."
    for _ in 1 ..< -exponent:
      dst.add '0'
    dst.add digits
  else:
    # Only numbers from 1e17 on have such an exponent, so all digits are before the point.
    # With a point, no program takes the number for an integer that is too large.
    dst.add digits
    for _ in digits.len .. exponent:
      dst.add '0'
    dst.add ".0"

proc addReal(dst: var string, value: float64) =
  case classify(value)
  of fcNan, fcInf, fcNegInf:
    raise newException(PdfValueError, "PDF real must be finite")
  of fcNegZero:
    # Without the point it would be read as the integer 0, which has no sign.
    dst.add "-0.0"
  else:
    let start = dst.len
    dst.addFloat(value) # The shortest digits that read back as the same value.
    if dst.endsWith(".0"):
      dst.setLen(dst.len - ".0".len)
    else:
      let mark = dst.find('e', start)
      if mark >= 0:
        dst.spellOutExponent(start, mark)

proc addName(dst: var string, bytes: string) =
  dst.add '/'
  for c in bytes:
    if c in RegularNameChars:
      dst.add c
    else:
      dst.add '#'
      dst.add HexDigits[ord(c) shr 4]
      dst.add HexDigits[ord(c) and 0xF]

proc addLiteralString(dst: var string, bytes: string) =
  dst.add '('
  for c in bytes:
    case c
    of '\r':
      # A literal CR would be read as LF (ISO 32000-1, 7.3.4.2).
      dst.add "\\r"
    of '\n':
      dst.add "\\n"
    of '\t':
      dst.add "\\t"
    of '\b':
      dst.add "\\b"
    of '\f':
      dst.add "\\f"
    of '(', ')', '\\':
      dst.add '\\'
      dst.add c
    of PrintableStringChars:
      dst.add c
    else:
      dst.add '\\'
      dst.add toOct(ord(c), 3)
  dst.add ')'

proc addObject(dst: var string, o: PdfObject) {.gcsafe, raises: [PdfValueError].}

proc addArray(dst: var string, values: seq[PdfObject]) =
  dst.add '['
  for i, value in values:
    if i > 0:
      dst.add ' '
    dst.addObject(value)
  dst.add ']'

proc addEntry(dst: var string, key: string, value: PdfObject) =
  dst.addName(key)
  # Name, string and container delimiters already terminate the key.
  if value.kind in {pkNull, pkBool, pkInt, pkReal, pkRef}:
    dst.add ' '
  dst.addObject(value)

proc addDict(dst: var string, dict: PdfDict) =
  dst.add "<<"
  for key, value in dict:
    dst.addEntry(key, value)
  dst.add ">>"

proc addStreamDict(dst: var string, dict: PdfDict, dataLen: int) =
  # /Length is substituted while writing: setting it in `dict` would need a copy of
  # the whole dictionary.
  let length = toPdf(dataLen)
  var placed = false
  dst.add "<<"
  for key, value in dict:
    if key == "Length":
      dst.addEntry(key, length)
      placed = true
    else:
      dst.addEntry(key, value)
  if not placed:
    dst.addEntry("Length", length)
  dst.add ">>"

proc addStream(dst: var string, dict: PdfDict, data: openArray[char]) =
  # Validate the entire dictionary before writing any of the stream.
  var header = ""
  header.addStreamDict(dict, data.len)
  header.add "\nstream\n"

  dst.add header
  dst.add data
  dst.add "\nendstream"

proc addObject(dst: var string, o: PdfObject) =
  case o.kind
  of pkNull:
    dst.add "null"
  of pkBool:
    dst.add $o.boolVal
  of pkInt:
    dst.add $o.intVal
  of pkReal:
    dst.addReal(o.realVal)
  of pkName:
    dst.addName(string(o.nameVal))
  of pkString:
    dst.addLiteralString(o.strVal)
  of pkArray:
    dst.addArray(o.arrayVal)
  of pkDict:
    dst.addDict(o.dictVal)
  of pkStream:
    raise newException(PdfValueError, "PDF streams cannot be nested")
  of pkRef:
    if o.refVal.num <= 0:
      raise newException(PdfValueError, "PDF reference object number must be positive")
    dst.add $o.refVal.num
    dst.add ' '
    dst.add $o.refVal.gen
    dst.add " R"

proc addPdf*(dst: var string, o: PdfObject) =
  ## Appends the file bytes of one PDF object. Supply any separator needed
  ## between the existing bytes in `dst` and the object.
  ## A real is written without an exponent, in the fewest digits that read back as the
  ## same float64. That takes at most 327 bytes. A whole one below 1e17 has no point, so
  ## it reads back as an integer. A zero byte in a name is written as `#00`.
  ## Raises `PdfValueError` for non-finite reals, nested streams, and non-positive
  ## reference numbers. On error, `dst` retains its original bytes.
  ## A stream's `/Length` is written from its data.
  ## Stream data is appended directly after the stream dictionary is validated.
  ## Use a separate destination string when appending a stream.
  if o.kind == pkStream:
    dst.addStream(o.streamDict, o.streamData)
  else:
    var encoded = ""
    encoded.addObject(o)
    dst.add encoded

proc addPdf*(dst: var string, dict: PdfDict, data: openArray[char]) =
  ## Appends the file bytes of a stream whose encoded data stays with the caller:
  ## the same bytes, and the same errors, as for `toPdf(dict, data)`, without a string
  ## of the data on the way. `data` must not be part of `dst`.
  dst.addStream(dict, data)
