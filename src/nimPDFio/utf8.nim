## Checks UTF-8 for code that writes text and addresses.

from std/unicode import Rune, fastRuneAt, size, validateUtf8
from ./objects import PdfValueError

iterator checkedRunes*(s: string, context: string): tuple[pos: int, rune: Rune] =
  ## Yields Unicode scalars with their byte positions. Raises `PdfValueError` on
  ## malformed UTF-8, prefixing the message with `context`.
  let bad = validateUtf8(s)
  if bad >= 0:
    raise newException(PdfValueError, context & "invalid UTF-8 at byte " & $bad)
  var i = 0
  while i < s.len:
    let start = i
    var r: Rune
    fastRuneAt(s, i, r)
    # validateUtf8 checks byte structure but permits non-shortest forms and non-scalars.
    if i - start != r.size or int(r) in 0xD800 .. 0xDFFF or int(r) > 0x10FFFF:
      raise newException(PdfValueError, context & "invalid UTF-8 at byte " & $start)
    yield (start, r)
