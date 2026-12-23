## Parses one PDF object from bytes.

import ./[lexer, limits, objects]

proc parseValue(
  data: openArray[byte],
  pos: var int,
  token: sink PdfToken,
  depth: int,
  limits: PdfLimits,
): PdfObject {.raises: [PdfSyntaxError, PdfLimitError].}

proc parseArray(
    data: openArray[byte], pos: var int, depth: int, limits: PdfLimits
): PdfObject =
  var values: seq[PdfObject] = @[]
  var token = nextToken(data, pos, limits)
  while token.kind != tkArrayEnd:
    values.add parseValue(data, pos, token, depth, limits)
    token = nextToken(data, pos, limits)
  result = PdfObject(kind: pkArray, arrayVal: values)

proc parseDict(
    data: openArray[byte], pos: var int, depth: int, limits: PdfLimits
): PdfObject =
  var dict: PdfDict
  var count = 0
  var key = nextToken(data, pos, limits)
  while key.kind != tkDictEnd:
    if key.kind != tkName:
      raise syntaxError(key.offset, "expected a PDF dictionary name")
    # PdfDict scans existing keys on each insertion. Bound the work per dictionary.
    if count >= min(limits.maxDictEntries, MaxPdfDictEntries):
      raise limitError("maxDictEntries")
    inc count
    let token = nextToken(data, pos, limits)
    dict[key.text] = parseValue(data, pos, token, depth, limits)
    key = nextToken(data, pos, limits)
  result = PdfObject(kind: pkDict, dictVal: dict)

proc parseInteger(
    data: openArray[byte], pos: var int, token: PdfToken, limits: PdfLimits
): PdfObject =
  let generation = referenceTail(data, pos, limits)
  if generation.kind == tkEof:
    result = toPdf(token.intVal)
  else:
    if token.intVal <= 0 or token.intVal > high(int32):
      raise syntaxError(token.offset, "PDF reference object number out of range")
    if generation.intVal < 0 or generation.intVal > high(uint16).int64:
      raise syntaxError(generation.offset, "PDF reference generation out of range")
    result = toPdf(PdfRef(num: int32(token.intVal), gen: uint16(generation.intVal)))

proc parseValue(
    data: openArray[byte],
    pos: var int,
    token: sink PdfToken,
    depth: int,
    limits: PdfLimits,
): PdfObject =
  case token.kind
  of tkInteger:
    result = parseInteger(data, pos, token, limits)
  of tkReal:
    result = toPdf(token.realVal)
  of tkName:
    result = PdfObject(kind: pkName, nameVal: PdfName(token.text))
  of tkString:
    result = PdfObject(kind: pkString, strVal: token.text)
  of tkKeyword:
    case token.text
    of "null":
      result = toPdf()
    of "true":
      result = toPdf(true)
    of "false":
      result = toPdf(false)
    else:
      raise syntaxError(token.offset, "unexpected PDF keyword")
  of tkArrayStart, tkDictStart:
    if depth >= min(limits.maxDepth, MaxPdfDepth):
      raise limitError("maxDepth")
    if token.kind == tkArrayStart:
      result = parseArray(data, pos, depth + 1, limits)
    else:
      result = parseDict(data, pos, depth + 1, limits)
  else:
    raise syntaxError(token.offset, "expected a PDF object")

proc parseObject*(
    data: openArray[byte], pos: var int, limits = PdfLimits()
): PdfObject =
  ## Reads one direct object or indirect reference from pos and advances pos past it.
  ## Skips leading white space and comments. Repeated dictionary keys take their last value.
  ## Raises PdfSyntaxError or PdfLimitError and leaves pos unchanged on failure.
  ## Container nesting and dictionary pairs are capped by MaxPdfDepth and MaxPdfDictEntries.
  var cursor = pos
  let token = nextToken(data, cursor, limits)
  result = parseValue(data, cursor, token, 0, limits)
  pos = cursor
