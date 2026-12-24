## Parses one PDF object from bytes.

import ./[lexer, limits, objects]

proc parseValue(
  data: openArray[byte],
  pos: var int,
  token: sink PdfToken,
  depth: int,
  limits: PdfLimits,
  nulInName: var bool,
): PdfObject {.gcsafe, raises: [PdfSyntaxError, PdfLimitError].}

proc parseArray(
    data: openArray[byte],
    pos: var int,
    depth: int,
    limits: PdfLimits,
    nulInName: var bool,
): PdfObject =
  var values: seq[PdfObject] = @[]
  var token = nextToken(data, pos, limits)
  while token.kind != tkArrayEnd:
    values.add parseValue(data, pos, token, depth, limits, nulInName)
    token = nextToken(data, pos, limits)
  result = PdfObject(kind: pkArray, arrayVal: values)

proc parseDict(
    data: openArray[byte],
    pos: var int,
    depth: int,
    limits: PdfLimits,
    nulInName: var bool,
): PdfObject =
  var entries: seq[tuple[key: string, value: PdfObject]] = @[]
  var key = nextToken(data, pos, limits)
  while key.kind != tkDictEnd:
    if key.kind != tkName:
      raise syntaxError(key.offset, "expected a PDF dictionary name")
    if entries.len >= limits.maxDictEntries:
      raise limitError("maxDictEntries")
    nulInName = nulInName or key.nulInName
    let token = nextToken(data, pos, limits)
    # Parsed first: an error inside a half-built pair would leak its key.
    let value = parseValue(data, pos, token, depth, limits, nulInName)
    entries.add (key.text, value)
    key = nextToken(data, pos, limits)
  # Inserting the pairs one at a time would scan all earlier keys for each.
  result = toPdf(initPdfDict(entries))

func isNegative(number: PdfToken): bool =
  # Only the field that belongs to the token's kind is set.
  number.intVal < 0 or number.realVal < 0

proc toReference(number, generation: PdfToken): PdfObject =
  for part in [number, generation]:
    if part.isNegative:
      raise syntaxError(part.offset, "negative number in PDF reference")
  # An object number outside int64 leaves intVal at zero, which is refused as well.
  if number.intVal notin 1'i64 .. high(int32).int64 or generation.beyondInt64 or
      generation.intVal > high(uint16).int64:
    # No such object can exist, so the reference is null (ISO 32000-1, 7.3.10).
    result = toPdf()
  else:
    result = toPdf(PdfRef(num: int32(number.intVal), gen: uint16(generation.intVal)))

proc parseNumber(
    data: openArray[byte], pos: var int, token: PdfToken, limits: PdfLimits
): PdfObject =
  # A reference starts with an integer, even one too large for int64.
  var generation = PdfToken()
  if token.kind == tkInteger or token.beyondInt64:
    generation = referenceTail(data, pos, limits)
  if generation.kind != tkEof:
    result = toReference(token, generation)
  elif token.kind == tkInteger:
    result = toPdf(token.intVal)
  else:
    result = toPdf(token.realVal)

proc parseValue(
    data: openArray[byte],
    pos: var int,
    token: sink PdfToken,
    depth: int,
    limits: PdfLimits,
    nulInName: var bool,
): PdfObject =
  case token.kind
  of tkInteger, tkReal:
    result = parseNumber(data, pos, token, limits)
  of tkName:
    nulInName = nulInName or token.nulInName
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
      result = parseArray(data, pos, depth + 1, limits, nulInName)
    else:
      result = parseDict(data, pos, depth + 1, limits, nulInName)
  else:
    raise syntaxError(token.offset, "expected a PDF object")

proc parseObject*(
    data: openArray[byte], pos: var int, limits: PdfLimits, nulInName: var bool
): PdfObject =
  ## As `parseObject` below, and sets `nulInName` to whether a name in the object is
  ## spelled with `#00`, which the standard forbids. Such a name is kept with its zero byte.
  var cursor = pos
  nulInName = false
  let token = nextToken(data, cursor, limits)
  result = parseValue(data, cursor, token, 0, limits, nulInName)
  pos = cursor

proc parseObject*(
    data: openArray[byte], pos: var int, limits = PdfLimits()
): PdfObject =
  ## Reads one direct object or indirect reference from pos and advances pos past it.
  ## Skips leading white space and comments. Repeated dictionary keys take their last value.
  ## An integer outside int64 becomes a real. A reference to an object that cannot exist
  ## (number 0 or above 2147483647, generation above 65535) becomes null.
  ## Raises PdfSyntaxError or PdfLimitError and leaves pos unchanged on failure.
  ## Container nesting is capped by MaxPdfDepth, whatever limits.maxDepth says.
  var nulInName = false
  result = parseObject(data, pos, limits, nulInName)
