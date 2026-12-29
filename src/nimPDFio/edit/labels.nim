## Gives the picked pages of a file the labels that they had, such as "iv" or "A-3".

import std/[algorithm, tables]
import ../[objects, textstring]
import ../doc/[catalog, pagelabels, pages]
from ../reader import PdfFound
from ../xref import refuse
import ./edit

const InlinePrefixBytes = 64
  ## A longer prefix becomes an object that its ranges share, as a copy in each could take
  ## any room.

type
  NewRange = object ## How to label the picked pages from one on.
    first: int ## The page, counted from 0 among the picked ones.
    prefix: int ## Index in `prefixes`.
    style: LabelStyle
    start: int64 ## The number of the first page. Means nothing without a style.

  PickedLabels* = object ## The labels of picked pages. Construct with `pickedLabels`.
    prefixes: seq[string] ## As text strings of a file, each once.
    ranges: seq[NewRange] ## Ascending. Empty when `/PageLabels` stays as it is.

func rangeOf(ranges: openArray[LabelRange], page: int): int =
  ## Finds the range of a page. The first range starts at page 0.
  func byFirst(source: LabelRange, page: int): int =
    cmp(source.first, page)

  result = ranges.upperBound(page, byFirst) - 1

func soundPrefix(source: LabelRange): string =
  ## The prefix as the file has it, or encoded anew when some bytes of it are unreadable.
  let decoded = decodeTextString(source.stored)
  if decoded.repaired:
    encodeTextString(decoded.text)
  else:
    source.stored

func covers(before, next: NewRange): bool =
  ## Checks whether the labels of `before`, counted on, give the first page of `next` its.
  result = before.prefix == next.prefix and before.style == next.style
  if result and next.style != lsNone:
    result = before.start + (next.first - before.first) == next.start

proc pickedLabels*(e: var PdfEdit, picks: openArray[int]): PickedLabels =
  ## Reads the labels of these pages as the file stands now, by the rules of `pageLabels`
  ## of the reader. `picks` must be pages that are there. Raises `PdfLimitError` past
  ## `maxTargetBytes`, and like `findRoot`.
  result = PickedLabels()
  let root = e.findRoot
  let catalog = PdfCatalog(id: root.id, dict: root.value.dictVal)
  # Read in any case, for the note on a `/PageLabels` that is of no use.
  let ranges = e.labelRanges(catalog, e.pageList.pageCount)
  if e.lookUp(catalog.dict.getOrDefault("PageLabels")).value.kind == pkDict:
    var known = initTable[string, int]()
    var prefixOf = newSeq[int](ranges.len)
    for i, source in ranges:
      let prefix = source.soundPrefix
      prefixOf[i] = known.mgetOrPut(prefix, known.len)
      if prefixOf[i] == result.prefixes.len:
        result.prefixes.add prefix
    for i, pick in picks:
      let at = ranges.rangeOf(pick)
      let number = ranges[at].start + (pick - ranges[at].first)
      # Below 1 a page has the prefix alone, and no `/St` may say so.
      let style =
        if number > 0:
          ranges[at].style
        else:
          lsNone
      let next = NewRange(first: i, prefix: prefixOf[at], style: style, start: number)
      if result.ranges.len == 0 or not result.ranges[^1].covers(next):
        result.ranges.add next

proc putLabels*(e: var PdfEdit, labels: PickedLabels) =
  ## Writes a new `/PageLabels` for the picked pages, once they are the pages of the file.
  ## Raises `PdfUnsupportedError` when the catalog is written in the trailer, and
  ## `PdfLimitError` like `add`.
  if labels.ranges.len > 0:
    let catalog = e.findRoot
    if catalog.id.num == 0:
      refuse("new page labels for a catalog that is written in the trailer")
    var prefixes = newSeq[PdfObject](labels.prefixes.len)
    var nums = newSeqOfCap[PdfObject](2 * labels.ranges.len)
    for source in labels.ranges:
      var entry = PdfDict()
      if source.style != lsNone:
        entry["S"] = toPdf(PdfName($source.style))
        if source.start != 1:
          entry["St"] = toPdf(source.start)
      if labels.prefixes[source.prefix].len > 0:
        if prefixes[source.prefix].kind == pkNull:
          let prefix = toPdf(labels.prefixes[source.prefix])
          prefixes[source.prefix] =
            if prefix.strVal.len > InlinePrefixBytes:
              toPdf(e.add(prefix))
            else:
              prefix
        entry["P"] = prefixes[source.prefix]
      nums.add toPdf(source.first)
      nums.add toPdf(entry)
    var dict = catalog.value.dictVal
    # A new object, as the old one may be of use elsewhere in a damaged file. One flat
    # array: `/Kids` made neither this reader nor qpdf faster, up to 160,000 ranges.
    dict["PageLabels"] = toPdf(e.add(toPdf(initPdfDict(@{"Nums": toPdf(nums)}))))
    e.put(catalog.id, toPdf(dict))
