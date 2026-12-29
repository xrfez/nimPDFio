## Tells whether text stands where the same text stands already, as for a shadow or for a
## bold look, and finds such text among all that a page has.

import std/math

type
  Print* = object ## A text and where it stands: one letter, or a word.
    text, frame: int32
    along, across, width: float32
    em, tall: float32 ## Its size along the line and across it.

  Entry = object
    print: Print
    part: int32
    next: int32 ## One more than the index of the next one in the slot, or 0.

  Prints* = object ## The words that a page has so far.
    entries: seq[Entry]
    slots: seq[int32]
      ## The last word of each slot, one more than its index, or 0. A slot holds the words
      ## that start in a cell of the page, and those of other cells with the same hash.
    sized: float32 ## The size that `grids` are for. They are worked out once for it.
    grids: array[2, float64]
      ## How many cells there are to a point for this size, and for one a rounding away.
      ## 0 when both are the same.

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
    ## In one slot. A cell holds a few words at most, unless a file is made to cost time.
    ## Then a second print may be missed and is given too.

func initPrint*(
    text, frame: int32, start, stop, base, em, tall: float32, vertical = false
): Print =
  ## A text from `start` to `stop` on the baseline `base`. `text` is a number for what it
  ## says. Only texts of one `frame`, a direction of writing, are compared. The lines of
  ## `vertical` writing run down the page.
  if vertical:
    # In a column no letter lies half over the next, so its height is not needed.
    Print(text: text, frame: frame, along: base, across: start, em: tall, tall: em)
  else:
    Print(
      text: text,
      frame: frame,
      along: start,
      across: base,
      width: stop - start,
      em: em,
      tall: tall,
    )

func initPrints*(most: int): Prints =
  ## Room to find each of `most` words in a few steps.
  Prints(slots: newSeq[int32](nextPowerOfTwo(most)), sized: -1)

func gridOf(size: float64): float64 =
  ## Cells as wide as the size or up to twice that, so that few words start so near an
  ## edge of their cell that two cells must be searched. A power of two.
  if size > 0:
    pow(2.0, -ceil(log2(size)))
  else:
    1.0

func fitGrids(p: var Prints, print: Print) =
  ## Sets the grids for the size of `print`.
  let size = max(print.em, print.tall)
  if size != p.sized:
    let
      own = gridOf(size)
      smaller = gridOf(size * (1 - SizeRounding))
      larger = gridOf(size * (1 + SizeRounding))
      other = if smaller != own: smaller else: larger
    p.sized = size
    p.grids = [own, if other != own: other else: 0]

func cellOf(place, grid: float64): int64 {.inline.} =
  const Farthest = 4e18 # Within an int64. Cells farther out are one.
  int64(clamp(floor(place * grid), -Farthest, Farthest))

func slotOf(p: Prints, frame: int32, grid: float64, column, row: int64): int =
  ## Cells beside each other on a line have slots beside each other, which the processor
  ## then has at hand for the next word.
  func mixed(hash, more: uint64): uint64 =
    result = (hash xor more) * 0x9E37_79B9_7F4A_7C15'u64
    result = result xor (result shr 32)

  let line = frame.uint64.mixed(cast[uint64](grid)).mixed(cast[uint64](row))
  int((line + cast[uint64](column)) and uint64(p.slots.high))

func reachAlong(print: Print): float64 {.inline.} =
  ## How far along the line a second print may lie. Less than 0.1 em, and less than half
  ## the width: thin letters set at half their width, as in `ll`, are two.
  result = AlongMost * print.em
  if print.width > 0:
    result = min(result, print.width / 2 * (1 - HalfRounding))

func reachAcross(print: Print): float64 {.inline.} =
  (AcrossMost + Rounding) * print.tall

func isNear(a, b, reach: float64): bool {.inline.} =
  ## Whether two places are less than `reach` apart. The same place is near even at
  ## size 0, where the reach is 0.
  a == b or abs(a - b) < reach

func isSame(a, b, slack: float64): bool {.inline.} =
  abs(a - b) <= slack

func isAgain*(print, first: Print): bool =
  ## Whether `print` is `first` printed again: the same text at the same height, less than
  ## 0.1 em further along the line at both ends and up to 0.2 em across it.
  first.text == print.text and first.frame == print.frame and
    isNear(first.along, print.along, min(first.reachAlong, print.reachAlong)) and
    isNear(
      first.along.float64 + first.width,
      print.along.float64 + print.width,
      AlongMost * print.em,
    ) and isSame(first.across, print.across, print.reachAcross) and
    isSame(first.tall, print.tall, SizeRounding * print.tall)

iterator again*(p: var Prints, print: Print): int32 =
  ## The part of each word that `print` prints again. One is missed when `ComparedMost`
  ## later ones stand in its slot.
  p.fitGrids(print)
  let
    along = print.reachAlong
    across = print.reachAcross
  for grid in p.grids:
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
            if print.isAgain(p.entries[at].print):
              yield p.entries[at].part

func add*(p: var Prints, print: Print, part: int32) =
  ## Adds a word for later ones to be compared with. `part` is what `again` gives for it.
  p.fitGrids(print)
  let
    grid = p.grids[0]
    slot =
      p.slotOf(print.frame, grid, cellOf(print.along, grid), cellOf(print.across, grid))
  p.entries.add Entry(print: print, part: part, next: p.slots[slot])
  p.slots[slot] = p.entries.len.int32
