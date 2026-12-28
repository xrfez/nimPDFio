## Finds where the data of a stream starts and ends in the bytes of a file.

import std/[options, strutils]
when defined(pdfCountScans):
  from ./lexer import scannedBytes

const
  StreamMark* = "stream" ## The keyword that starts the data of a stream.
  StreamEnd* = "endstream" ## The keyword that ends the data of a stream.
  ObjectEnd* = "endobj" ## The keyword that ends an object.
  PdfWhite* = {'\0', '\t', '\n', '\f', '\r', ' '}
    ## White space of the file format. The vertical tab is not part of it.
  TokenBoundary* = PdfWhite + {'(', ')', '<', '>', '[', ']', '{', '}', '/', '%'}
    ## A byte that ends a keyword: white space or a delimiter.

func afterWhite*(data: string, pos, bound: int): int =
  ## The first byte at or after `pos` that is not white space, up to `bound`.
  result = pos
  while result < bound and data[result] in PdfWhite:
    inc result

func afterTrivia*(data: string, pos, bound: int): int =
  ## Skips white space and comments, up to `bound`.
  result = afterWhite(data, pos, bound)
  while result < bound and data[result] == '%':
    let eol = data.find({'\r', '\n'}, result, bound - 1)
    if eol < 0:
      result = bound
    else:
      result = afterWhite(data, eol, bound)

func keywordAt*(data, word: string, pos, bound: int): bool =
  ## Checks that `word` stands at `pos` and that no regular character follows it.
  let last = bound - word.len
  result =
    pos <= last and data.continuesWith(word, pos) and
    (pos == last or data[pos + word.len] in TokenBoundary)

func afterLineEnd*(data: string, pos: int): int =
  ## Skips one line end, which may be missing: CR LF, LF or a lone CR.
  result = pos
  if result < data.len and data[result] == '\r':
    inc result
  if result < data.len and data[result] == '\n':
    inc result

func plainStart*(data: string, afterMark: int): int =
  ## Where data starts after `stream` and CR LF or LF, or -1 without such a line end.
  result = afterLineEnd(data, afterMark)
  if result == afterMark or data[result - 1] != '\n':
    result = -1

func statedData(
    data: string, start: int, length: int64, closing: string
): Option[Slice[int]] =
  ## The `length` bytes at `start`, if `closing` follows them after at most one line end.
  result = none(Slice[int])
  if length >= 0 and length <= data.len - start:
    let stop = start + int(length)
    # Only the bytes count, not what follows them: `endstreamendobj` closes as well.
    if data.continuesWith(closing, afterLineEnd(data, stop)):
      result = some(start ..< stop)

func plainData*(
    data: string, afterMark: int, length: int64, closing = StreamEnd
): Option[Slice[int]] =
  ## The plain reading: `/Length` bytes after `stream` and its line end.
  result = none(Slice[int])
  let start = plainStart(data, afterMark)
  if start >= 0:
    result = statedData(data, start, length, closing)

func oddStartData*(
    data: string, afterMark: int, length: int64, closing = StreamEnd
): Option[Slice[int]] =
  ## The same without the line end `plainData` needs: after blanks and a lone CR, where
  ## these are, or else directly after `stream`. `/Length` tells which it is.
  result = none(Slice[int])
  if plainStart(data, afterMark) < 0:
    var padded = afterMark
    while padded < data.len and data[padded] in {' ', '\t'}:
      inc padded
    result = statedData(data, afterLineEnd(data, padded), length, closing)
    if result.isNone:
      result = statedData(data, afterMark, length, closing)

func statedSpan*(data: string, afterMark: int, length: int64): Option[Slice[int]] =
  ## The data that `/Length` gives, from a plain or an odd start, if `endstream` closes it.
  result = plainData(data, afterMark, length)
  if result.isNone:
    result = oddStartData(data, afterMark, length)

func findStreamEnd*(data: string, start, bound: int): int =
  ## The last keyword `endstream` in `data[start ..< bound]`, or -1.
  result = -1
  var last = bound - 1
  while result < 0 and last >= start:
    let mark = data.rfind(StreamEnd, start, last)
    if mark < 0:
      last = start - 1
    elif keywordAt(data, StreamEnd, mark, bound):
      result = mark
    else:
      last = mark + StreamEnd.len - 2
  when defined(pdfCountScans):
    {.cast(noSideEffect).}:
      scannedBytes += max(0, bound - max(result, start))

func findObjectEnd*(data: string, start, bound: int): int =
  ## Finds the last complete endobj before `bound`.
  result = -1
  var pos = start
  while pos < bound:
    let mark = data.find(ObjectEnd, pos, bound - 1)
    if mark < 0:
      break
    pos = mark + ObjectEnd.len
    if (mark == start or data[mark - 1] in TokenBoundary) and
        keywordAt(data, ObjectEnd, mark, bound):
      result = mark

func beforeLineEnd*(data: string, start, stop: int): int =
  ## Leaves out one line end at the end of `data[start ..< stop]`.
  result = stop
  if result > start and data[result - 1] == '\n':
    dec result
  if result > start and data[result - 1] == '\r':
    dec result
