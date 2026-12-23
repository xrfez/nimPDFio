## The lists /W and /W2 of a composite font: numbers for characters of a collection (CIDs).
##
## Both write either `first [v v v]`, with the values of one CID after another, or
## `first last v`, with one value for a range. /W has one number for a CID, /W2 three.

import std/[algorithm, options]
import ../[objects, reader]
import ./fontparts

const LastCid = 0xFFFF

type
  Values[N: static int] = array[N, float64]

  Run[N: static int] = object ## Neighbouring CIDs with the same values.
    first, last: int
    values: Values[N]

  CidValues*[N: static int] = object ## `N` numbers for each CID that a list names.
    runs: seq[Run[N]] ## Sorted, none overlapping.

  Reader[N: static int] = object
    list: seq[PdfObject]
    lost: bool
      ## Damage was met, and only `first [` tells for sure where an entry starts.
    values: seq[Option[Values[N]]] ## By CID, up to the last one named so far.

proc put[N](reader: var Reader[N], first, last: int, values: Values[N]) =
  ## A later entry replaces an earlier one.
  if last >= reader.values.len:
    reader.values.setLen(last + 1)
  for cid in first .. last:
    reader.values[cid] = some(values)

proc valuesAt[N](
    r: var PdfReader, state: var Loading, list: seq[PdfObject], at: int
): Option[Values[N]] =
  ## `N` numbers from `at` on, none when one of them is missing or no number.
  if at + N <= list.len:
    var values: Values[N]
    var numbers = 0
    for i in 0 ..< N:
      let value = r.element(state, list[at + i]).number
      if value.isSome:
        values[i] = value.get
        inc numbers
    if numbers == N:
      result = some(values)

proc readList[N](
    r: var PdfReader,
    state: var Loading,
    reader: var Reader[N],
    first: int,
    list: seq[PdfObject],
) =
  ## Reads the values of the CIDs from `first` on. An unusable one leaves out its CID.
  state.spend(list.len)
  for i in 0 ..< (list.len + N - 1) div N:
    let values = valuesAt[N](r, state, list, i * N)
    if values.isSome and first + i <= LastCid:
      reader.put(first + i, first + i, values.get)
    else:
      state.missing.incl fpWidths

proc readRange[N](
    r: var PdfReader, state: var Loading, reader: var Reader[N], at, first, last: int
): bool =
  ## Reads the values that follow `first last`. False when they are not there.
  let values = valuesAt[N](r, state, reader.list, at + 2)
  result = last >= 0 and values.isSome
  if result:
    if last < first or last > LastCid:
      state.missing.incl fpWidths
    let present = min(last, LastCid)
    if present >= first:
      state.spend(present - first + 1)
      reader.put(first, present, values.get)

proc readEntry[N](
    r: var PdfReader, state: var Loading, reader: var Reader[N], at: int
): int =
  ## Reads the entry at `at` and returns how many elements it has, 0 when none starts here.
  let first = r.element(state, reader.list[at]).count(LastCid)
  if first >= 0 and at + 1 < reader.list.len:
    let second = r.element(state, reader.list[at + 1])
    if second.kind == pkArray:
      r.readList(state, reader, first, second.arrayVal)
      reader.lost = false
      result = 2
    elif not reader.lost:
      if r.readRange(state, reader, at, first, second.count(high(int32))):
        result = 2 + N

func runsOf[N](values: seq[Option[Values[N]]]): seq[Run[N]] =
  for cid, value in values:
    if value.isSome:
      if result.len > 0 and result[^1].last == cid - 1 and result[^1].values == value.get:
        result[^1].last = cid
      else:
        result.add Run[N](first: cid, last: cid, values: value.get)

proc readCidValues*[N: static int](
    r: var PdfReader, state: var Loading, value: PdfObject
): CidValues[N] =
  ## Reads a /W or /W2. What cannot be used is left out and noted as `fpWidths`.
  if value.kind == pkArray:
    var reader = Reader[N](list: value.arrayVal)
    var at = 0
    while at < reader.list.len:
      state.spend(1)
      let used = r.readEntry(state, reader, at)
      if used == 0:
        state.missing.incl fpWidths
        reader.lost = true
      at += max(1, used)
    result.runs = runsOf(reader.values)
  elif value.kind != pkNull:
    state.missing.incl fpWidths

func find*[N: static int](values: CidValues[N], cid: int): Option[array[N, float64]] =
  ## The numbers of a CID, none when the list does not name it.
  func byFirst(run: Run[N], cid: int): int =
    cmp(run.first, cid)

  let i = values.runs.upperBound(cid, byFirst) - 1
  if i >= 0:
    if values.runs[i].last >= cid:
      result = some(values.runs[i].values)
