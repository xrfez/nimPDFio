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
