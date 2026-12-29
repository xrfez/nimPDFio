## Finds the letters of a page that are printed a second time, as for a shadow or for a
## bold look.

import std/math

type
  PrintSize* = object ## The size of the letters of one operator.
    em, tall: float64 ## Along the line and across it.
    vertical: bool
    grids: array[2, float64]
      ## How many cells there are to a point for this size, and for one a rounding away.
      ## 0 when both are the same.

  Print* = object ## One letter and where it stands.
    text, frame: int32
    along, across, width: float32

  Entry = object
    print: Print
    em, tall: float32
    part: int32
    next: int32 ## One more than the index of the next one in the slot, or 0.
    word: int32 ## How many letters its word has, in the first of them. Else 0.

  Prints* = object ## The letters that the text has so far.
    entries: seq[Entry]
    slots: seq[int32]
      ## The last letter of each slot, one more than its index, or 0. A slot holds the
      ## letters of a cell of the page, and those of other cells with the same hash.

const
  AlongMost = 0.1 ## In em: how far along the line a second print lies from the first.
  AcrossMost = 0.2 ## The same across the line.
  Rounding = 0.005
    ## In em, on top of the reach across. The reach along is `AlongMost`, not more.
  HalfRounding = 1e-4
    ## A share of the width. A letter set at half its width can land this much short once
    ## its place is a float32. It is still two letters.
  SizeRounding = 0.01 ## Sizes that differ by a larger share are not the same.
  ComparedMost = 64
    ## In one slot. A cell holds a dozen letters at most, unless a file is made to cost
    ## time. Then a second print may be missed, but no letter is lost.

func gridOf(size: float64): float64 =
  ## Cells as wide as the size or up to twice that, so that few letters lie so near an
  ## edge of their cell that two cells must be searched. A power of two.
  if size > 0:
    pow(2.0, -ceil(log2(size)))
  else:
    1.0

func initPrintSize*(em, tall: float32, vertical: bool): PrintSize =
  ## The size of letters whose em is `em` wide and `tall` high. The lines of vertical
  ## writing run down the page.
  let
    size = max(em, tall).float64
    own = gridOf(size)
    smaller = gridOf(size * (1 - SizeRounding))
    larger = gridOf(size * (1 + SizeRounding))
    other = if smaller != own: smaller else: larger
  result = PrintSize(
    em: if vertical: tall else: em,
    tall: if vertical: em else: tall,
    vertical: vertical,
    grids: [own, if other != own: other else: 0],
  )

func initPrint*(
    size: PrintSize, text, frame: int32, start, stop, base: float32
): Print =
  ## A letter from `start` to `stop` on the baseline `base`. `text` is a number for what it
  ## says. Only letters of one `frame`, a direction of writing, are compared.
  if size.vertical:
    # In a column no letter lies half over the next, so its height is not needed.
    Print(text: text, frame: frame, along: base, across: start)
  else:
    Print(text: text, frame: frame, along: start, across: base, width: stop - start)

func initPrints*(most: int): Prints =
  ## Room to find each of `most` letters in a few steps.
  if most > 0:
    result = Prints(
      entries: newSeqOfCap[Entry](most), slots: newSeq[int32](nextPowerOfTwo(most))
    )

func cellOf(place, grid: float64): int64 {.inline.} =
  const Farthest = 4e18 # Within an int64. Cells farther out are one.
  int64(clamp(floor(place * grid), -Farthest, Farthest))

func slotOf(p: Prints, frame: int32, grid: float64, column, row: int64): int =
  ## Cells beside each other on a line have slots beside each other, which the processor
  ## then has at hand for the next letter.
  func mixed(hash, more: uint64): uint64 =
    result = (hash xor more) * 0x9E37_79B9_7F4A_7C15'u64
    result = result xor (result shr 32)

  let line = frame.uint64.mixed(cast[uint64](grid)).mixed(cast[uint64](row))
  int((line + cast[uint64](column)) and uint64(p.slots.high))

func reachAlong(size: PrintSize, print: Print): float64 {.inline.} =
  ## How far along the line a second print may lie. Less than 0.1 em, and less than half
  ## the letter's width: thin letters set at half their width, as in `ll`, are two.
  ## Exactly 0.1 em, or exactly half the width, is another letter.
  result = AlongMost * size.em
  if print.width > 0:
    result = min(result, print.width / 2 * (1 - HalfRounding))

func reachAcross(size: PrintSize): float64 {.inline.} =
  (AcrossMost + Rounding) * size.tall

func isSame(a, b, slack: float64): bool {.inline.} =
  abs(a - b) <= slack

func isAgain*(size: PrintSize, print, first: Print): bool {.inline.} =
  ## Whether `print` is `first` printed again, both in this size.
  ## Along the line the reach is open: exactly 0.1 em, or exactly half the width, is not.
  let along = abs(first.along - print.along)
  # The same place is a second print even at size 0, where the reach is 0. Exactly the
  # reach, 0.1 em or half the width, is another letter.
  first.text == print.text and first.frame == print.frame and
    (along == 0 or along < min(size.reachAlong(first), size.reachAlong(print))) and
    isSame(first.across, print.across, size.reachAcross)
func isAgainAt*(p: Prints, at: int32, print: Print, size: PrintSize): bool =
  ## Whether `print` is the letter at `at` printed again. An index that is not an entry is not.
  if at >= 0 and at < p.entries.len:
    template entry(): untyped =
      p.entries[at]

    result =
      size.isAgain(print, entry.print) and
      isSame(entry.em, size.em, SizeRounding * size.em) and
      isSame(entry.tall, size.tall, SizeRounding * size.tall)

func part*(p: Prints, at: int32): int32 {.inline.} =
  ## The part of the text that holds the letter at `at`.
  ##
  ## `at` is an index `again` yielded, or one of the letters that follow it in that word.
  ## Another raises `IndexDefect`.
  p.entries[at].part

iterator again*(p: Prints, print: Print, size: PrintSize, letters: Positive): int32 =
  ## The index of each first letter of a word of `letters` letters that `print` prints again.
  ## The other letters of that word are the entries that follow the index, in order.
  ##
  ## A word is missed once `ComparedMost` entries of its slot have been looked at. What is
  ## missed is given twice, and no letter is lost.
  let
    along = size.reachAlong(print)
    across = size.reachAcross
  for grid in size.grids:
    if grid > 0:
      for column in cellOf(print.along - along, grid) ..
          cellOf(print.along + along, grid):
        for row in cellOf(print.across - across, grid) ..
            cellOf(print.across + across, grid):
          var
            next = p.slots[p.slotOf(print.frame, grid, column, row)]
            compared = 0
          while next > 0 and compared < ComparedMost:
            let at = next - 1
            next = p.entries[at].next
            inc compared
            if p.entries[at].word == letters and p.isAgainAt(at, print, size):
              yield at

func add*(p: var Prints, print: Print, size: PrintSize, part: int32, word = 0) =
  ## Adds a letter for later ones to be compared with. It stands in this part of the text.
  ## `word` is how many letters its word has, on the first of them, and 0 on the others,
  ## which follow it in order.
  let
    grid = size.grids[0]
    slot =
      p.slotOf(print.frame, grid, cellOf(print.along, grid), cellOf(print.across, grid))
  p.entries.add Entry(
    print: print,
    em: size.em,
    tall: size.tall,
    part: part,
    next: p.slots[slot],
    word: word.int32,
  )
  p.slots[slot] = p.entries.len.int32
