## Tells what a viewer shows as the numbers of the pages, such as "iv" or "A-3".

import std/[algorithm, options, sequtils, strutils, tables]
import ../[limits, objects, reader, textstring]
import ../read/objectstream
import ./[catalog, nametree, pages]

type
  PageLabels* = object
    ## What a viewer shows as the numbers of the pages. Construct with `pageLabels`.
    texts*: seq[string]
      ## One for each page, in order, as valid UTF-8. The file may give several pages the
      ## same one, or an empty one.
    fromFile*: bool
      ## Whether the file says how to label any of its pages. When it does not, the texts
      ## are "1", "2", "3" and so on.

  LabelStyle = enum
    lsNone ## No number, so the prefix stands alone.
    lsDecimal
    lsUpperRoman
    lsLowerRoman
    lsUpperLetters
    lsLowerLetters

  RangeDict = object ## What the file says of the pages from one on.
    dict: PdfDict
    num: int32 ## For notes: its own number, or that of the object it stands in.

  LabelRange = object ## How to label the pages from one on.
    prefix: string
    style: LabelStyle
    start: int64 ## The number of the first page.
    num: int32 ## For notes, like that of `RangeDict`.

func numOf(found: PdfFound, holder: int32): int32 =
  ## The number of what was looked up, or that of the object that it stands in.
  if found.id.num != 0: found.id.num else: holder

proc readRanges(
    r: var PdfReader, seen: var Lookups, catalog: PdfCatalog, pageCount: int
): Table[int, RangeDict] =
  ## Returns the ranges by the index of their first page. One past the last page labels
  ## nothing and is passed over.
  result = initTable[int, RangeDict]()
  let entry = catalog.dict.getOrDefault("PageLabels")
  # The walk looks the root up again, counts it and tells of one that is no node.
  if r.peek(entry).value.kind != pkNull:
    var walk =
      initTreeWalk(entry, catalog.id.num, "Nums", nkPageLabelList, nkPageLabelRepeated)
    var pairs = TreePart()
    while walk.nextPairs(seen, r, pairs):
      for i in countup(0, pairs.value.arrayVal.len - 2, 2):
        # Ranges may share one object as key or value, so neither is asked for repeats.
        let key = seen.peek(r, move(pairs.value.arrayVal[i]))
        let first = key.value.wholeNumber.get(-1)
        if first < 0:
          r.addNote(nkPageLabelList, key.numOf(pairs.num))
        elif first < pageCount:
          var found = seen.peek(r, move(pairs.value.arrayVal[i + 1]))
          let num = found.numOf(pairs.num)
          if found.value.kind == pkDict:
            if int(first) in result:
              r.addNote(nkPageLabelRepeated, pairs.num)
            result[int(first)] = RangeDict(dict: move(found.value.dictVal), num: num)
          else:
            r.addNote(nkPageLabelList, num)

func styleOf(value: PdfObject): Option[LabelStyle] =
  result = none(LabelStyle)
  if value.kind == pkNull:
    result = some(lsNone)
  elif value.kind == pkName:
    case string(value.nameVal)
    of "D":
      result = some(lsDecimal)
    of "R":
      result = some(lsUpperRoman)
    of "r":
      result = some(lsLowerRoman)
    of "A":
      result = some(lsUpperLetters)
    of "a":
      result = some(lsLowerLetters)
    else:
      discard

proc readRange(
    r: var PdfReader, seen: var Lookups, source: RangeDict, pageCount: int
): LabelRange =
  ## Reads the entries of a range. An unusable one counts as absent, with a note.
  result = LabelRange(num: source.num)

  let prefix = seen.peek(r, source.dict.getOrDefault("P"))
  var isUsable = prefix.value.kind == pkNull
  if prefix.value.kind == pkString:
    var decoded = decodeTextString(prefix.value.strVal)
    seen.count(r, decoded.text.len)
    isUsable = not decoded.repaired
    result.prefix = move(decoded.text)
  if not isUsable:
    r.addNote(nkPageLabelEntry, prefix.numOf(source.num))

  let written = seen.peek(r, source.dict.getOrDefault("S"))
  let style = written.value.styleOf
  result.style = style.get(lsNone)
  if style.isNone:
    r.addNote(nkPageLabelEntry, written.numOf(source.num))

  let start = seen.peek(r, source.dict.getOrDefault("St"))
  let number = start.value.wholeNumber
  # The number of the last page must be one too.
  if number.isSome and number.get <= high(int64) - pageCount:
    result.start = number.get
  else:
    result.start = 1
    if start.value.kind != pkNull:
      r.addNote(nkPageLabelEntry, start.numOf(source.num))

func roman(number: int64): string =
  ## Writes a number from 1 on in capitals, with an M for each thousand.
  const Signs = [
    (900, "CM"),
    (500, "D"),
    (400, "CD"),
    (100, "C"),
    (90, "XC"),
    (50, "L"),
    (40, "XL"),
    (10, "X"),
    (9, "IX"),
    (5, "V"),
    (4, "IV"),
    (1, "I"),
  ]
  result = repeat('M', int(number div 1000))
  var rest = int(number mod 1000)
  for (value, sign) in Signs:
    while rest >= value:
      result.add sign
      rest -= value

func numberText(style: LabelStyle, number: int64, room: int): Option[string] =
  ## Writes the number of a page, which is empty below 1. None when it takes more than
  ## `room` bytes.
  var text = ""
  var isTooLong = false
  if number >= 1:
    case style
    of lsNone:
      discard
    of lsDecimal:
      text = $number
    of lsUpperRoman, lsLowerRoman:
      # Asked before it is written: it could take petabytes.
      isTooLong = number div 1000 > room
      if not isTooLong:
        text = roman(number)
        if style == lsLowerRoman:
          text = text.toLowerAscii
    of lsUpperLetters, lsLowerLetters:
      # A to Z, then AA to ZZ, AAA to ZZZ and so on.
      let count = (number - 1) div 26 + 1
      isTooLong = count > room
      if not isTooLong:
        let first = if style == lsUpperLetters: 'A' else: 'a'
        text = repeat(char(ord(first) + int((number - 1) mod 26)), int(count))
  if isTooLong or text.len > room:
    result = none(string)
  else:
    result = some(text)

proc addLabels(
    labels: var PageLabels,
    r: var PdfReader,
    seen: var Lookups,
    source: LabelRange,
    pages: Slice[int],
) =
  let room = r.limits.maxPageLabelBytes - source.prefix.len
  for page in pages:
    let number = numberText(source.style, source.start + (page - pages.a), room)
    let label =
      if number.isSome:
        source.prefix & number.get
      else:
        r.addNote(nkPageLabelLong, source.num)
        $(page + 1)
    seen.count(r, sizeof(string) + label.len)
    labels.texts.add label

proc pageLabels*(r: var PdfReader, pages: PdfPages): PageLabels =
  ## Returns what a viewer shows as the number of each page, from the catalog's
  ## `/PageLabels`. `pages` must belong to the same reader.
  ## The ranges of the file may stand in any order. Of two for one page the later one
  ## counts. Pages before the first range are numbered from 1. After Z come AA and BB, and
  ## Roman numbers have an M for each thousand. A page whose number is below 1 has the
  ## prefix of its range alone.
  ## A range that cannot be used is left out, and an unusable prefix, style or start counts
  ## as absent. A label longer than `maxPageLabelBytes` gives way to the plain number of the
  ## page, counted from 1. Each of these adds a note, and so does a second range for one
  ## page. A negative or non-whole page index adds a note; an index at or past the page
  ## count is passed over without one. A null or missing `/PageLabels` adds none.
  ## Raises `PdfLimitError` when the labels with all that was looked up for them exceed
  ## `maxTargetBytes`, `PdfSyntaxError` when the file has no catalog, and
  ## `PdfUnsupportedError` like `lookUp`.
  var seen = Lookups()
  let pageCount = pages.pageCount
  var ranges = r.readRanges(seen, r.catalog, pageCount)
  result = PageLabels(fromFile: ranges.len > 0)
  let starts = sorted(ranges.keys.toSeq)
  let unlabelled =
    if starts.len > 0:
      starts[0]
    else:
      pageCount
  result.addLabels(r, seen, LabelRange(style: lsDecimal, start: 1), 0 ..< unlabelled)
  for i, first in starts:
    let next =
      if i < starts.high:
        starts[i + 1]
      else:
        pageCount
    var source = RangeDict()
    discard ranges.pop(first, source)
    result.addLabels(r, seen, r.readRange(seen, source, pageCount), first ..< next)
