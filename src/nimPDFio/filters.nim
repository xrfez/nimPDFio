## Unpacks the data of a file's streams by undoing their filters.

import std/options
import ./[limits, objects, reader]
import ./read/unpack

export FilterKind, StreamData

proc streamAt(r: var PdfReader, at: PdfRef, num: var int32): PdfObject =
  ## The stream `at` leads to. `num` is that object's number, after a reference to a
  ## reference has been followed.
  var current = at
  var hops = 0
  result = r.load(current)
  while result.kind == pkRef:
    if hops >= r.limits.maxReferenceHops:
      raise limitError("maxReferenceHops")
    inc hops
    current = result.refVal
    result = r.load(current)
  if result.kind == pkStream:
    num = current.num
  else:
    raise newException(PdfValueError, "expected a PDF stream, found " & $result.kind)

proc unpack(
    r: var PdfReader, at: PdfRef, keepImage: bool, sizeHint: Natural = 0
): StreamData =
  ## Undoes the filters of the stream `at` refers to and notes its faults.
  var num = 0'i32
  var faults: Faults = {}
  let stream = r.streamAt(at, num)
  result = r.unpackStream(stream, keepImage, faults, sizeHint)
  for what in faults:
    r.addNote(what, num)

proc imageFilterOf*(r: var PdfReader, dict: PdfDict): Option[FilterKind] =
  ## The image filter that `decodedForImage` leaves on the data of a stream with the
  ## dictionary `dict`, or none when it undoes all filters. Reads the names of the filters
  ## and no data, and raises `PdfUnsupportedError` and `PdfLimitError` for them as
  ## `decodedForImage` does. A stream with no bytes has none, whatever this says.
  unpack.imageFilterOf(r, dict)

proc decodedForImage*(r: var PdfReader, at: PdfRef, sizeHint: Natural = 0): StreamData =
  ## Undoes the filters of the stream `at` refers to, up to an image filter at the end of
  ## the chain. `imageFilter` names that one, and is none when all filters are undone. A
  ## stream without filters gives a copy of its data. A stream with no bytes gives no bytes
  ## and no note, whatever its filters.
  ##
  ## `sizeHint` is the number of bytes expected of `data`, as the width, height and depth of
  ## an image state it. Flate data then takes its memory at once: without a hint a large
  ## stream leaves nearly three times its size taken while it is unpacked. A wrong hint
  ## changes no result, and reserves no more than the packed data could fill.
  ##
  ## Of data that is cut or damaged, each filter gives what could be read, and `notes` then
  ## says so with the number of the stream object. A reference to a reference is followed,
  ## and the note names the stream.
  ##
  ## A `Crypt` filter named `Identity`, or with no name, changes nothing and is passed over.
  ## Any other name raises `PdfUnsupportedError`, whose `feature` is that name. In a
  ## protected file every such filter is passed over, as `load` has decrypted the data.
  ##
  ## Raises `PdfUnsupportedError`, whose `feature` names it, for `LZWDecode`, an unknown
  ## filter or predictor, an image filter before another filter, and `/F`, data in another
  ## file. Raises `PdfLimitError` when there are more than `maxFilters` filters, when any
  ## one of them gives more than `maxDecodedStreamBytes`, and when a predictor's row takes
  ## more than `maxPredictorRowBytes`. Raises `PdfValueError` when `at` is no stream, and
  ## like `load` when the object cannot be read.
  r.unpack(at, keepImage = true, sizeHint)

proc decoded*(r: var PdfReader, at: PdfRef): seq[byte] =
  ## Undoes all filters of the stream `at` refers to, and returns the bytes of page content,
  ## a font file and the like. `nextToken` and `parseObject` take them as they are.
  ##
  ## Treats faults and raises like `decodedForImage`, and raises `PdfUnsupportedError` for a
  ## stream whose last filter is an image filter.
  r.unpack(at, keepImage = false).data
