## A plain fax encoder for tests: it writes bits as text, with the code words of `ccitttables`.
## tests/timageccitt.nim checks those by pictures of another encoder.

import std/strutils
import nimPDFio/images/[ccitt, ccitttables]

const Mark* = "000000000001" ## An end-of-line code.

type
  Rows* = seq[string] ## A `0` for each white pixel and a `1` for each black one.
  Marking* = enum ## Where the encoder puts end-of-line codes.
    mkNone
    mkBefore ## before each row
    mkFilled ## the same, with fill so that they end on a whole byte

func toBytes*(bits: string): seq[byte] =
  result = newSeq[byte]((bits.len + 7) div 8)
  for i, bit in bits:
    if bit == '1':
      result[i div 8] = result[i div 8] or byte(128 shr (i mod 8))

func toSamples*(rows: Rows, blackIs1 = false): string =
  ## Rows as a picture holds them, with white behind the last pixel.
  result = ""
  for row in rows:
    for bits in row.toBytes:
      result.add char(
        if blackIs1:
          bits
        else:
          not bits
      )

func endOf(row: string, start: int, colour: char): int =
  ## Where the pixels of `colour` that begin at `start` end.
  result = start
  while result < row.len and row[result] == colour:
    inc result

func runCode*(run: int, colour: char): string =
  let (ends, parts) =
    if colour == '1':
      (BlackEnds, BlackParts)
    else:
      (WhiteEnds, WhiteParts)
  result = ""
  var left = run
  while left >= 2560:
    result.add LongParts[^1]
    left -= 2560
  if left >= 1792:
    result.add LongParts[(left - 1792) div 64]
  elif left >= 64:
    result.add parts[left div 64 - 1]
  result.add ends[left mod 64]

func alone*(row: string): string =
  result = ""
  var column = 0
  var colour = '0'
  while column < row.len:
    let stop = row.endOf(column, colour)
    result.add runCode(stop - column, colour)
    column = stop
    colour = if colour == '0': '1' else: '0'

func shiftCode(shift: int): string =
  result = ""
  for (word, code) in ModeCodes:
    if code.mode == mVertical and code.shift == shift:
      result = word

func against*(row, above: string): string =
  ## The rules of T.6 taken word by word, on pixels.
  result = ""
  var column = -1 # a0
  var colour = '0'
  while column < row.len:
    let start = max(column, 0)
    let other = if colour == '0': '1' else: '0'
    let change = row.endOf(start, colour) # a1
    var next = column + 1 # b1
    while next < row.len and
        not (above[next] == other and (next == 0 or above[next - 1] == colour)):
      inc next
    let after = above.endOf(next, other) # b2
    if after < change:
      result.add "0001"
      column = after
    elif abs(change - next) <= 3:
      result.add shiftCode(change - next)
      column = change
      colour = other
    else:
      let stop = row.endOf(change, other) # a2
      result.add "001" & runCode(change - start, colour) & runCode(stop - change, other)
      column = stop

func blockEnd*(k: int): string =
  if k < 0:
    Mark.repeat(2)
  elif k == 0:
    Mark.repeat(6)
  else:
    (Mark & "1").repeat(6)

func encode*(rows: Rows, p: CcittParams, marking = mkNone): string =
  ## Bits of a whole picture. With K above 0 every third row is coded alone.
  result = ""
  var above = repeat('0', p.columns)
  for i, row in rows:
    if marking == mkFilled:
      while (result.len + Mark.len) mod 8 != 0:
        result.add '0'
    elif p.encodedByteAlign:
      while result.len mod 8 != 0:
        result.add '0'
    if marking != mkNone:
      result.add Mark
    let isAlone = p.k == 0 or p.k > 0 and i mod 3 == 0
    if p.k > 0:
      result.add if isAlone: '1' else: '0'
    result.add if isAlone:
      row.alone
    else:
      row.against(above)
    above = row
  if p.endOfBlock:
    result.add blockEnd(p.k)
