## What the readers of both forms of a map position share: looking up objects under one
## limit, and which numbers can be a place on a page.

import std/[math, sets]
import ../[limits, objects, reader]

type Work* = object ## What reading the maps of one page has met so far.
  bytes: int
  nulls: HashSet[PdfRef]
    ## References that led to nothing, so that a damaged object is parsed only once
    ## however often a list names it.

const
  MinPoints* = 3 ## An outline and a position in the world both need as many.
  MaxPageNumber = 3.4e38 ## Just below the largest `float32`.

proc count*(work: var Work, r: PdfReader, bytes: int) =
  ## Adds to what the maps of the page take. Raises `PdfLimitError` past `maxMapBytes`.
  work.bytes += bytes
  if work.bytes > r.limits.maxMapBytes:
    raise limitError("maxMapBytes")

proc lookUp*(work: var Work, r: var PdfReader, value: sink PdfObject): PdfFound =
  ## Many small viewports can name one large object, so what is looked up is limited.
  ## A reference that leads to null keeps its own id, the first time as every later time.
  if value.kind != pkRef:
    result = PdfFound(value: value)
  elif value.refVal in work.nulls:
    result = PdfFound(id: value.refVal)
  else:
    let named = value.refVal
    result = r.lookUp(value)
    if result.value.kind == pkNull:
      result.id = named
      work.nulls.incl named
    work.count(r, result.value.memoryBytes)

func isFinite*(number: float64): bool =
  number.classify notin {fcNan, fcInf, fcNegInf}

func fitsPage*(number: float64): bool =
  ## False for NaN too.
  abs(number) <= MaxPageNumber
