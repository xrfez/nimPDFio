## Serializes PDF objects as file bytes.

import std/strutils
import ./objects

const
  MaxReal = 1e12
  RealDecimals = 6
  HexDigits = "0123456789abcdef"
  # Name escapes cover delimiters, non-printable bytes and # (ISO 32000-1, 7.3.5).
  RegularNameChars =
    {'!' .. '~'} - {'#', '(', ')', '<', '>', '[', ']', '{', '}', '/', '%'}
  PrintableStringChars = {' ' .. '~'} - {'(', ')', '\\'}

proc addReal(dst: var string, value: float64) =
  # An ordered comparison rejects NaN as well as values outside the range.
  if not (abs(value) <= MaxReal):
    raise newException(PdfValueError, "PDF real must be finite and within ±1e12")

  var text = formatFloat(value, ffDecimal, RealDecimals)
  text.trimZeros()
  if text == "-0":
    text = "0"
  dst.add text

proc addName(dst: var string, bytes: string) =
  dst.add '/'
  for c in bytes:
    case c
    of '\0':
      raise newException(PdfValueError, "PDF name contains NUL")
    of RegularNameChars:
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

proc addObject(dst: var string, o: PdfObject) {.gcsafe.}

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

proc addStream(dst: var string, o: PdfObject) =
  # Validate the entire dictionary before writing any of the stream.
  var header = ""
  header.addStreamDict(o.streamDict, o.streamData.len)
  header.add "\nstream\n"

  dst.add header
  dst.add o.streamData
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
  ## Reals use up to six decimal places and a magnitude at most 1e12.
  ## Raises `PdfValueError` for out-of-range or non-finite reals, NUL bytes in
  ## names, nested streams, and non-positive reference numbers. On error,
  ## `dst` retains its original bytes.
  ## A stream's `/Length` is written from its data.
  ## Stream data is appended directly after the stream dictionary is validated.
  ## Use a separate destination string when appending a stream.
  if o.kind == pkStream:
    dst.addStream(o)
  else:
    var encoded = ""
    encoded.addObject(o)
    dst.add encoded
