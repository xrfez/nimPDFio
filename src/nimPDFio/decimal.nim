## Reads decimal numbers whose exponent may have any number of digits.

import std/parseutils

const
  Digits = {'0' .. '9'}
  ShortExponent = 3 ## The most characters of an exponent that are left to `parseFloat`.
  Beyond = 400
    ## A power of ten that no float64 reaches: the largest is below 1e309, and what is below
    ## 1e-324 is 0.

func scaled(mantissa, exponent: openArray[char], negative: bool): float64 =
  ## `mantissa` is a number that `parseFloat` reads whole. `exponent` is what follows the
  ## "e" and its sign, digits and underscores.
  let whole = mantissa.skipWhile(Digits + {'+', '-', '_'})
  # An exponent has to make up for the digits on one side of the point before it counts.
  let limit = Beyond + (if negative: whole else: mantissa.len - whole)
  var power = 0
  for c in exponent:
    # Past the limit the size of the exponent no longer matters, so it stops growing there.
    if c in Digits and power <= limit:
      power = 10 * power + ord(c) - ord('0')
  result = 0.0
  if power <= limit:
    var text = mantissa.substr
    text.add(if negative: "e-" else: "e")
    text.addInt power
    discard parseFloat(text, result)
  else:
    let isZero = mantissa.skipWhile({'+', '-', '0', '.', '_'}) == mantissa.len
    if not negative and not isZero:
      result = Inf
    if mantissa[0] == '-':
      result = -result

func parseDecimal*(text: openArray[char], value: var float64): int =
  ## Reads the number at the start of `text` into `value`. Returns how many characters it
  ## takes, or 0 when there is none; `value` then stays as it was.
  ##
  ## Reads what `parseFloat` of `std/parseutils` reads, "nan", "inf" and digits parted by
  ## underscores included. There an exponent of about 19 digits overflows; here a number too
  ## large is infinite, one too small is 0, and zeros before an exponent change nothing.
  ##
  ## Like `parseFloat`, it may give a wrong value for a number of more than 490 digits, those
  ## of the exponent not counted.
  let mark = text.skipWhile(Digits + {'+', '-', '.', '_'})
  var first = mark + 1
  if first < text.len and text[first] in {'+', '-'}:
    inc first
  var size = 0
  if mark > 0 and first < text.len:
    if text[mark] in {'e', 'E'} and text[first] in Digits:
      size = text.toOpenArray(first, text.high).skipWhile(Digits + {'_'})
  result = 0
  if size > ShortExponent:
    # Characters of a number may still be no number, or end before the exponent.
    var unscaled = 0.0
    if parseFloat(text.toOpenArray(0, mark - 1), unscaled) == mark:
      result = first + size
      value = scaled(
        text.toOpenArray(0, mark - 1),
        text.toOpenArray(first, result - 1),
        negative = text[first - 1] == '-',
      )
  if result == 0:
    result = parseFloat(text, value)
