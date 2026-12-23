## Builds a page's drawing operators in call order. Coordinates are in points
## from the lower left of the page, with y increasing upwards.

import ./[objects, serialize, stdfonts]

type Content* = object
  ## A page's uncompressed operators and the standard fonts they use.
  bytes: string
  fonts: set[StandardFont]

func bytes*(c: Content): lent string {.inline.} =
  ## Borrows the uncompressed PDF content stream.
  c.bytes

func fonts*(c: Content): set[StandardFont] {.inline.} =
  ## Returns the fonts selected by the stream's text operators.
  c.fonts

proc addNumber(dst: var string, n: float64) =
  dst.addPdf(toPdf(n))
  dst.add ' '

proc text*(
    c: var Content, x, y: float64, font: StandardFont, size: float64, s: string
) =
  ## Draws one line of UTF-8 text with its baseline starting at (x, y).
  ## Raises `PdfEncodingError` for an unsupported character and `PdfValueError`
  ## for malformed UTF-8, a size outside 0.000001 to 1e12 points or a non-finite
  ## coordinate or magnitude above 1e12. On failure `c` stays unchanged.
  checkSize(size)
  var op = "BT /" & $font & " "
  op.addNumber(size)
  op.add "Tf "
  op.addNumber(x)
  op.addNumber(y)
  op.add "Td ("
  for b in font.winAnsiBytes(s):
    if b in {'(', ')', '\\'}:
      op.add '\\'
    op.add b
  op.add ") Tj ET\n"
  c.bytes.add op
  c.fonts.incl font

proc addDimension(dst: var string, n: float64) =
  if n < 1e-6:
    raise newException(PdfValueError, "PDF dimension below 0.000001 points: " & $n)
  dst.addNumber(n)

proc line*(c: var Content, x0, y0, x1, y1, width: float64) =
  ## Strokes a black line between two points. Raises `PdfValueError` without
  ## changing `c` for non-finite operands, magnitudes above 1e12 or a width
  ## below 0.000001 points.
  var op = "q "
  op.addDimension(width)
  op.add "w "
  op.addNumber(x0)
  op.addNumber(y0)
  op.add "m "
  op.addNumber(x1)
  op.addNumber(y1)
  op.add "l S Q\n"
  c.bytes.add op

proc fillRect*(c: var Content, x, y, w, h: float64, rgb: array[3, float64]) =
  ## Fills a rectangle from its lower left corner in DeviceRGB. Each channel
  ## must be between 0 and 1 inclusive, and each dimension at least 0.000001 points.
  ## All numbers must be finite with magnitude at most 1e12. Invalid input raises
  ## `PdfValueError` without changing `c`.
  var op = "q "
  for channel in rgb:
    if not (channel >= 0 and channel <= 1):
      raise newException(PdfValueError, "invalid PDF RGB component " & $channel)
    op.addNumber(channel)
  op.add "rg "
  op.addNumber(x)
  op.addNumber(y)
  op.addDimension(w)
  op.addDimension(h)
  op.add "re f Q\n"
  c.bytes.add op
