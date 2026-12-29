## Reads the text that a file puts behind the letters of a mark, the `/ActualText` of
## `/Span <<...>> BDC` or `/Span /Name BDC`, into the drawing list.

import ../[limits, objects, reader, textstring]
import ./[build, resources, scan]

proc inPlace(s: ContentScanner, limits: PdfLimits): TextMark =
  ## The text in the dictionary that stands before `BDC` itself.
  result = TextMark()
  var bytes: seq[byte] = @[]
  case s.readEntry(1, "ActualText", bytes, limits)
  of mkEnd:
    discard
  of mkString:
    var text = newStringOfCap(bytes.len)
    for b in bytes:
      text.add char(b)
    result.value = toPdf(text)
  of mkNumber, mkOther:
    result.faulty = true

proc store(b: var DrawBuilder, mark: var TextMark): int32 =
  ## Gives a mark of the page its text in the list, -1 when it has none. The characters are
  ## decoded and stored once, however many marks name them.
  if mark.index >= 0:
    result = b.repeatActual(mark.index)
  elif mark.value.kind == pkString:
    let decoded = decodeTextString(mark.value.strVal)
    result = b.addActual(decoded.text)
    mark = TextMark(index: result, faulty: decoded.repaired)
  else:
    result = -1
    mark.faulty = mark.faulty or mark.value.kind != pkNull

proc readActual*(
    b: var DrawBuilder,
    r: var PdfReader,
    res: var Resources,
    s: ContentScanner,
    name: var string,
    actual: var int32,
): bool =
  ## Puts the text of the mark that `BDC` begins into the list and its index into `actual`,
  ## -1 when it has none. False when the text is no string, or one that cannot be read
  ## whole. `name` is memory to use.
  if s.readName(1, name):
    actual = b.store(res.textMark(r, name))
    result = not res.textMark(r, name).faulty
  else:
    var mark = s.inPlace(r.limits)
    actual = b.store(mark)
    result = not mark.faulty
