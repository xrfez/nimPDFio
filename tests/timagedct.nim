## Without the modules under test this file does not compile. Each guard below was
## also seen to fail on its own: the size check taken out (the oversized picture was
## not refused); the size check raising `PdfError` instead of `PdfLimitError`
## ("JPEG: a picture of 64 x 48 pixels is over the limit of 3071 [PdfError]");
## the Adobe mark ignored or /ColorTransform ignored ("samples differ"),
## the "no picture" refusal taken out (an empty picture came back), the row count taken
## as the full height ("decodedRows"), damage reported as a cut (the damaged case),
## the headers read by a peek that stops at the frame header (a mark behind it is not
## seen: first pixel 19,213,116,27), a marker walk of our own in place of the decoder's
## (stray bytes hide the mark), facts taken by a decode into an empty buffer (a mark
## behind a refused table was hidden: adobeTransform was none, not some(2)),
## `colorTransform` always 0 or always 1 ("writer /ColorTransform"), a stream without
## a frame header accepted ("nothing_to_show"), and with the "no picture" refusal
## gone as well a DivByZeroDefect (the sweep of damaged streams). With "JPG: " for "JPEG: "
## in the message, the arithmetic_coding case failed.
## The rows of a damaged picture: all of them ("grey_64x48_q75 broken at 0.0: decodedRows
## 48"), counted like those of a cut one ("grey_64x48_rst3: decodedRows 40", and 16 in
## damage_in_two_places), the search for a good pixel without its end ("index -1"), not kept
## to the height ("enc_prog_420_7x3 with 17 at 165"), or with the decoder's limit on blocks
## ("dsDamaged, decodedRows 0"). All rows counted in a cut one ("decodedRows 48"), the size
## check against the data taken out (the picture was accepted), moved behind the allocation
## ("memory was taken") or set to 256 or 1024 pixels a byte, either limit of the JPEG decoder
## left at its default ("exceeds the configured limit"), its output left at its default
## ("samples differ"). With a decoder that ends a scan at damage "the rows
## below the damage differ"; with one that has no standard Huffman tables "a
## table used by the image was never defined".
## The rows of a damaged picture without restart markers counted by the alpha: "grey_64x48_q75
## with a bad code: decodedRows 48, not 24". Those of one with restart markers counted by the
## good MCUs: "decodedRows 40" (the damaged case). Those of a progressive one counted so:
## "decodedRows 40" (restart_markers_from_the_second_scan_on). Without the refusal of two
## components "2 components were accepted", and without that of any other number the message
## "JPEG: only 1 to 4 components are supported".
##
## JPEG pictures as PDF image samples (`nimPDFio/images/dct`): every stream of
## tests/data/jpeg against its stored samples, /ColorTransform against the Adobe
## mark, cut and damaged streams, and the pixel limit.
##
## The streams are synthetic and come from nimJPEGio, whose tests/data/jpeg/make.py
## writes them. A line of index.txt is: name, width, height, components, colour, whether
## make.py writes an RGB file for it, note. NAME.rgb holds a three-component picture as
## RGB, NAME.stored the samples of the others as the file stores them (YCCK as CMYK);
## two three-component pictures also have a .stored file, for /ColorTransform 0.

import std/[assertions, options, os, sequtils, strutils]
import nimJPEGio
import nimPDFio/[limits, objects]
import nimPDFio/images/[dct, raw]
import nimPDFio/paint/[color, images]

const
  Dir = currentSourcePath().parentDir / "data" / "jpeg"
  NoLimit = 1 shl 24

proc bytes(s: string): seq[byte] =
  @(s.toOpenArrayByte(0, s.high))

proc fixture(name: string): seq[byte] =
  bytes(readFile(Dir / name & ".jpg"))

proc expected(name, ext: string): string =
  readFile(Dir / name & ext)

proc decode(data: seq[byte], colorTransform = none(int)): RawImage =
  jpegDecode(data, colorTransform, NoLimit)

proc asStored(data: seq[byte]): string =
  ## The components as the stream holds them, from the decoder itself.
  let info = jpegInfo(data)
  result = newString(info.width * info.height * info.components)
  let res = decodeJpeg(
    data, result.toOpenArrayByte(0, result.high), JpegOptions(output: joStored)
  )
  doAssert res.status == jsOk, $res.status

proc throughFrame(data: seq[byte]): seq[byte] =
  ## Bytes from the start through the end of the first frame header.
  var p = 0
  while not (data[p] == 0xFF and data[p + 1] in [0xC0'u8, 0xC1, 0xC2]):
    inc p
  let len = int(data[p + 2]) * 256 + int(data[p + 3])
  data[0 ..< p + 2 + len]

proc adobeBehindFrame(data: seq[byte]): seq[byte] =
  ## The stream with its Adobe APP14 segment moved to just after the frame header.
  var p = 2
  var adobeA, adobeB, sofB = -1
  while p + 1 < data.len and data[p] == 0xFF and sofB < 0:
    var q = p
    while q < data.len and data[q] == 0xFF:
      inc q
    if q >= data.len:
      p = data.len
    else:
      let m = int(data[q])
      let start = q - 1
      inc q
      if m == 0xD9 or m == 0x01 or (m >= 0xD0 and m <= 0xD7):
        p = q
      elif q + 1 >= data.len:
        p = data.len
      else:
        let len = int(data[q]) * 256 + int(data[q + 1])
        if len < 2 or q + len > data.len:
          p = data.len
        else:
          if m == 0xEE and data[q + 2] == byte('A'):
            adobeA = start
            adobeB = q + len
          if m == 0xC0 or m == 0xC1 or m == 0xC2:
            sofB = q + len
          elif m == 0xDA:
            p = data.len
          else:
            p = q + len
  doAssert adobeA >= 0 and adobeB <= sofB, "no Adobe mark before the frame"
  result = data[0 ..< adobeA]
  result.add data[adobeB ..< sofB]
  result.add data[adobeA ..< adobeB]
  result.add data[sofB ..^ 1]

proc remarked(data: seq[byte], adobe = none(int), jfif = false): seq[byte] =
  ## The stream with its JFIF and Adobe segments replaced by the ones asked for.
  result = data[0 ..< 2]
  if jfif:
    result.add bytes("\xFF\xE0\x00\x10JFIF\x00\x01\x02\x00\x00\x01\x00\x01\x00\x00")
  if adobe.isSome:
    result.add bytes("\xFF\xEE\x00\x0EAdobe\x00\x64\x00\x00\x00\x00")
    result.add byte(adobe.get)
  var p = 2
  while p + 4 <= data.len and data[p + 1] != 0xDA:
    let e = p + 2 + int(data[p + 2]) * 256 + int(data[p + 3])
    if data[p + 1] notin [byte 0xE0, 0xEE]:
      result.add data[p ..< e]
    p = e
  result.add data[p ..^ 1]

func markerAt(data: openArray[byte], marker: byte, start = 0): int =
  ## Where the first `marker` at or after `start` stands.
  result = start
  while not (data[result] == 0xFF and data[result + 1] == marker):
    inc result

proc sized(data: seq[byte], width, height: int): seq[byte] =
  ## The baseline stream with another size in its frame header.
  result = data
  let at = data.markerAt(0xC0) + 5
  for i, n in [height, width]:
    result[at + 2 * i] = byte(n shr 8)
    result[at + 2 * i + 1] = byte(n and 255)

proc without(data: seq[byte], marker: byte): seq[byte] =
  ## The stream without the segments of `marker` before its first scan.
  result = data[0 ..< 2]
  var p = 2
  while data[p + 1] != 0xDA:
    let stop = p + 2 + int(data[p + 2]) * 256 + int(data[p + 3])
    if data[p + 1] != marker:
      result.add data[p ..< stop]
    p = stop
  result.add data[p ..^ 1]

proc withoutIntervals(data: seq[byte], lost: Slice[int]): seq[byte] =
  ## The stream without the data of the restart intervals `lost` of its first scan, counted
  ## from 0, of which only 1 to 7 can go. All restart markers stay.
  result = data
  for n in lost:
    let
      first = result.markerAt(byte(0xD0 + n - 1), result.markerAt(0xDA)) + 2
      stop = result.markerAt(byte(0xD0 + n), first)
    doAssert stop > first
    result = result[0 ..< first] & result[stop ..^ 1]

proc broken(data: seq[byte], part: float): seq[byte] =
  ## The stream with a restart marker at `part` of the way through its first scan, where
  ## none is due. That is damage, and without a restart interval the rest of the scan is lost.
  result = data
  let
    sos = data.markerAt(0xDA) + 2
    first = sos + int(data[sos]) * 256 + int(data[sos + 1])
  var stop = first
  while data[stop] != 0xFF or data[stop + 1] == 0:
    inc stop
  let at = first + int(float(stop - first) * part)
  result[at] = 0xFF
  result[at + 1] = 0xD0

proc miscoded(data: seq[byte], part: float): seq[byte] =
  ## The stream with 32 bits of ones at `part` of the way through its scan data, each 0xFF
  ## stuffed. No Huffman table has a code of ones alone, and there is no marker in it.
  result = data
  let first = data.markerAt(0xDA) + 2
  var at = first + int(float(data.len - first) * part)
  while data[at - 1] == 0xFF:
    inc at
  for i in 0 ..< 4:
    result[at + 2 * i] = 0xFF
    result[at + 2 * i + 1] = 0

proc firstScan(data: seq[byte], component: byte): seq[byte] =
  ## The first scan of a grey stream with its Huffman tables, and with the restart interval
  ## behind them, as the scan of another component.
  let
    tables = data.markerAt(0xC4)
    scan = data.markerAt(0xDA, tables)
  result = data[tables ..< data.markerAt(0xC4, scan)]
  result[scan - tables + 5] = component

proc rowsByAlpha(data: seq[byte], width, height: int): int =
  ## The rows down to the last good pixel: the decoder leaves alpha 0 where it decoded
  ## nothing, at full size.
  var pixels = newSeq[byte](width * height * 4)
  result = 0
  discard decodeJpeg(data, pixels, JpegOptions(output: joRgba))
  for i in countup(3, pixels.high, 4):
    if pixels[i] == 255:
      result = i div (width * 4) + 1

block every_fixture_matches_its_samples:
  var seen: set[byte]
  for line in lines(Dir / "index.txt"):
    let
      f = line.split(' ')
      name = f[0]
      comps = parseInt(f[3])
      data = fixture(name)
      info = jpegInfo(data)
      image = decode(data)
    doAssert info.width == parseInt(f[1]) and info.height == parseInt(f[2]), name
    doAssert info.components == comps and info.bitsPerComponent == 8, name
    doAssert image.width == info.width and image.height == info.height, name
    doAssert image.components == comps and image.bitsPerComponent == 8, name
    doAssert image.status == dsWhole and image.decodedRows == image.height, name
    # three components come out as RGB; grey and four components as stored (YCCK as CMYK)
    let ext = if comps == 3: ".rgb" else: ".stored"
    doAssert image.samples == expected(name, ext), name & ": samples differ"
    doAssert info.colorTransform == ord(f[4] in ["ycbcr", "ycck"]),
      name & ": writer /ColorTransform was " & $info.colorTransform
    seen.incl byte(comps)
  doAssert seen == {1'u8, 3, 4}

block adobe_mark_is_reported:
  doAssert jpegInfo(fixture("cmyk_32x24_q90")).adobeTransform == some(0)
  doAssert jpegInfo(fixture("ycck_32x24_q90")).adobeTransform == some(2)
  doAssert jpegInfo(fixture("rgb_33x17_q90")).adobeTransform == some(0)
  doAssert jpegInfo(fixture("grey_7x5_q75")).adobeTransform.isNone,
    "grey without an Adobe mark"
  doAssert jpegInfo(fixture("enc_cmyk_jfif_24x16")).adobeTransform.isNone

block color_transform_against_the_adobe_mark:
  const Choices = [none(int), some(0), some(1), some(7)]
  for (name, converted, plain, marks) in [
    (
      "ycc444_17x33_q75",
      expected("ycc444_17x33_q75", ".rgb"),
      expected("ycc444_17x33_q75", ".stored"),
      [none(int), some(0), some(1)],
    ),
    (
      "ycck_32x24_q90",
      expected("ycck_32x24_q90", ".stored"),
      asStored(fixture("ycck_32x24_q90")),
      [none(int), some(0), some(2)],
    ),
  ]:
    doAssert converted != plain
    let comps = jpegInfo(fixture(name)).components
    for mark in marks:
      for choice in Choices:
        let transformed =
          if mark.isSome:
            mark.get != 0
          elif choice == some(0):
            false
          elif choice == some(1):
            true
          else:
            comps == 3
        let image = decode(remarked(fixture(name), mark), choice)
        doAssert image.samples == (if transformed: converted else: plain),
          name & " mark " & $mark & " choice " & $choice & ": samples differ"

block adobe_mark_wins_over_jfif:
  let data = remarked(fixture("ycc444_17x33_q75"), some(0), jfif = true)
  doAssert decode(data).samples == expected("ycc444_17x33_q75", ".stored"),
    "samples differ"

block adobe_after_the_frame_header:
  # Broken on purpose first: colour was taken from a peek that stops at the frame
  # header, so this mark was ignored and /ColorTransform 0 won (raw 19,213,116,27).
  let data = adobeBehindFrame(fixture("ycck_32x24_q90"))
  var sof, adobe = 0
  while not (data[sof] == 0xFF and data[sof + 1] == 0xC0):
    inc sof
  while not (data[adobe] == 0xFF and data[adobe + 1] == 0xEE):
    inc adobe
  doAssert adobe > sof
  doAssert jpegInfo(data).adobeTransform == some(2)
  for choice in [none(int), some(0), some(1)]:
    let image = decode(data, choice)
    doAssert image.samples.len >= 4
    doAssert [
      int(image.samples[0]),
      int(image.samples[1]),
      int(image.samples[2]),
      int(image.samples[3]),
    ] == [253, 255, 85, 27],
      "first pixel " & $int(image.samples[0]) & "," & $int(image.samples[1]) & "," &
        $int(image.samples[2]) & "," & $int(image.samples[3]) & " choice " & $choice

block decoder_reads_markers_through_the_first_scan:
  let
    src = fixture("ycck_32x24_q90")
    late = adobeBehindFrame(src)
    samples = expected("ycck_32x24_q90", ".stored")
  var failures: seq[string] = @[]
  for (data, at, placement) in [
    (src, 2, "before frame"), (late, throughFrame(late).len, "after frame")
  ]:
    doAssert data[at ..< at + 2] == @[0xFF'u8, 0xEE]
    for stray in ["\x00", "\xFF\x00", "xyz"]:
      let
        altered = data[0 ..< at] & bytes(stray) & data[at ..^ 1]
        label = placement & " after " & escape(stray)
        info = jpegInfo(altered)
      if info.adobeTransform != some(2) or info.colorTransform != 1:
        failures.add label & ": jpegInfo reports " & $info.adobeTransform &
          " and /ColorTransform " & $info.colorTransform
      for choice in [none(int), some(0), some(1)]:
        let image = decode(altered, choice)
        if image.samples != samples:
          failures.add label & " with " & $choice & ": first pixel " &
            $[
              int(image.samples[0]),
              int(image.samples[1]),
              int(image.samples[2]),
              int(image.samples[3]),
            ]

  # A decode stops at this table and never sees the mark. The peek does not
  # check tables after the frame, so the mark is part of the facts.
  let refused =
    throughFrame(remarked(src)) & bytes("\xFF\xC4\x00\x03\x00") & src[2 ..< 18]
  let info = jpegInfo(refused)
  doAssert info.adobeTransform == some(2) and info.colorTransform == 1,
    "mark beyond a refused table: " & $info.adobeTransform
  doAssertRaises PdfError:
    discard decode(refused)
  doAssert failures.len == 0, failures.join("\n")

block last_adobe_mark_wins:
  let
    src = fixture("ycck_32x24_q90")
    head = throughFrame(src)
    mark = src[2 ..< 18]
    plain = asStored(src)
    converted = expected("ycck_32x24_q90", ".stored")
  for last in [0, 2]:
    var firstMark = head
    firstMark[17] = byte(2 - last)
    var lastMark = mark
    lastMark[^1] = byte(last)
    let data = firstMark & lastMark & src[head.len ..^ 1]
    let info = jpegInfo(data)
    doAssert info.adobeTransform == some(last), "last Adobe mark"
    doAssert info.colorTransform == ord(last == 2), "last Adobe mark's /ColorTransform"
    for choice in [none(int), some(0), some(1)]:
      doAssert decode(data, choice).samples == (if last == 0: plain else: converted),
        "last Adobe mark samples"

block adobe_after_the_scan_does_not_count:
  let src = fixture("grey_7x5_q75")
  var p = 0
  while not (src[p] == 0xFF and src[p + 1] == 0xDA):
    inc p
  let at = p + 2 + int(src[p + 2]) * 256 + int(src[p + 3])
  var data = src[0 ..< at]
  data.add bytes("\xFF\xEE\x00\x0EAdobe\x00\x64\x00\x00\x00\x00")
  data.add byte(2)
  let info = jpegInfo(data)
  doAssert info.adobeTransform.isNone, "mark after the scan: " & $info.adobeTransform

block adobe_between_progressive_scans_does_not_count:
  let
    name = "enc_prog_420_7x3"
    src = remarked(fixture(name))
  var data = newString(src.len)
  for i, b in src:
    data[i] = char(b)
  let firstScan = data.find("\xFF\xDA")
  doAssert firstScan >= 0
  let secondScan = data.find("\xFF\xDA", firstScan + 2)
  doAssert secondScan > firstScan
  let late = bytes(
    data[0 ..< secondScan] & "\xFF\xEE\x00\x0EAdobe\x00\x64\x00\x00\x00\x00\x00" &
      data[secondScan ..^ 1]
  )
  let info = jpegInfo(late)
  doAssert info.adobeTransform.isNone and info.colorTransform == 1, "mark between scans"
  let image = decode(late)
  doAssert image.status == dsWhole and image.samples == expected(name, ".rgb"),
    "mark between scans changed samples"
  doAssert decode(late, some(0)).samples == expected(name, ".stored")

block app14_that_is_not_adobe:
  var data = throughFrame(fixture("grey_64x48_q75"))
  data.add bytes("\xFF\xEE\x00\x0ENotAd\x00\x64\x00\x00\x00\x00")
  data.add byte(1)
  let info = jpegInfo(data)
  doAssert info.adobeTransform.isNone, "not Adobe counted: " & $info.adobeTransform

block damaged_length_ends_the_walk:
  let head = throughFrame(fixture("grey_64x48_q75"))
  for extra in [
    bytes("\xFF\xEE\xFF\xFF"), bytes("\xFF\xEE\x00\x00"), bytes("\xFF\xEE\x00")
  ]:
    let info = jpegInfo(head & extra)
    doAssert info.width == 64 and info.adobeTransform.isNone, "damaged length"
    doAssertRaises PdfError:
      discard decode(head & extra)

block short_adobe_mark_is_not_a_defect:
  let data = throughFrame(fixture("grey_64x48_q75")) & bytes("\xFF\xEE\x00\x07Adobe")
  let info = jpegInfo(data)
  doAssert info.width == 64 and info.adobeTransform.isNone, "short Adobe mark"
  doAssertRaises PdfError:
    discard decode(data)

block component_letters_say_rgb_without_a_mark:
  let data = remarked(fixture("rgb_33x17_q90"))
  let info = jpegInfo(data)
  doAssert info.adobeTransform.isNone and info.colorTransform == 0, "unmarked RGB"
  doAssert decode(data).samples == expected("rgb_33x17_q90", ".rgb"), "samples differ"
  doAssert decode(data, some(1)).samples != expected("rgb_33x17_q90", ".rgb")

block cut_in_the_middle:
  let
    data = fixture("grey_64x48_q75")
    whole = decode(data)
    image = decode(data[0 ..< data.len * 3 div 4])
    rows = image.decodedRows
  doAssert image.status == dsCut
  doAssert rows > 8 and rows < 48 and rows mod 8 == 0, "decodedRows " & $rows
  doAssert image.samples.len == whole.samples.len
  # all but the last row of blocks is complete; nothing is there from `rows` on
  doAssert image.samples[0 ..< (rows - 8) * 64] == whole.samples[0 ..< (rows - 8) * 64]
  doAssert image.samples[rows * 64 ..^ 1].count('\0') == (48 - rows) * 64

block cut_before_any_row:
  let data = fixture("grey_64x48_q75")
  var p = 0
  while not (data[p] == 0xFF and data[p + 1] == 0xDA):
    inc p
  let at = p + 2 + int(data[p + 2]) * 256 + int(data[p + 3])
  let image = decode(data[0 ..< at])
  doAssert image.status == dsCut, $image.status
  doAssert image.decodedRows == 0, "decodedRows " & $image.decodedRows
  doAssert image.samples.count('\0') == image.samples.len

block cut_progressive:
  let data = fixture("progressive_64x48")
  let image = decode(data[0 ..< data.len * 3 div 4])
  doAssert image.status == dsCut
  doAssert image.decodedRows == 48
  var sos = 0
  while not (data[sos] == 0xFF and data[sos + 1] == 0xDA):
    inc sos
  let early = decode(data[0 ..< sos + 40]) # inside the first DC scan
  doAssert early.status == dsCut and early.decodedRows < 48

block damaged:
  var data = fixture("grey_64x48_rst3")
  var p = 0
  while not (data[p] == 0xFF and data[p + 1] == 0xD2):
    inc p
  data[p + 1] = 0xD5 # a restart marker out of order
  let image = decode(data)
  doAssert image.status == dsDamaged, $image.status
  doAssert image.decodedRows == 48, "decodedRows " & $image.decodedRows

block damage_in_the_middle_keeps_the_lower_rows:
  # Of 64 x 48 pixels: the rows whose data is taken out, all of them, and the first row below
  # that is the same as in the whole picture. Smooth chroma reaches one row further.
  for (name, lost, gap, same) in [
    ("grey_64x48_rst3", 4 .. 7, 16 .. 23, 24),
    ("ycc420_64x48_rst2", 2 .. 3, 16 .. 31, 33),
    ("progressive_420_64x48_rst2", 2 .. 3, 16 .. 31, 33),
  ]:
    let
      whole = decode(fixture(name))
      image = decode(fixture(name).withoutIntervals(lost))
      rowBytes = 64 * whole.components
      below = same * rowBytes
      hole = image.samples[gap.a * rowBytes ..< (gap.b + 1) * rowBytes]
    doAssert image.status == dsDamaged, name & ": " & $image.status
    doAssert image.decodedRows == 48, name & ": decodedRows " & $image.decodedRows
    doAssert image.samples[below ..^ 1] == whole.samples[below ..^ 1],
      name & ": the rows below the damage differ"
    doAssert hole.count('\0') == hole.len, name & ": samples in the gap"

block damage_without_restart_markers_ends_the_rows:
  for (name, rows) in [
    ("grey_64x48_q75", 24),
    ("rgb_64x48_q95", 24),
    ("ycc420_64x48_q75", 32),
    ("cmyk_32x24_q90", 16),
    ("progressive_64x48", 32),
    ("progressive_grey_64x48", 24),
    ("progressive_cmyk_32x24", 16),
  ]:
    for (part, expected) in [(0.0, 0), (0.5, rows)]:
      let
        data = fixture(name).broken(part)
        image = decode(data)
        what = name & " broken at " & $part
        stop = image.decodedRows * image.width * image.components
        painted = image.decodeImage(
          case image.components
          of 1: DeviceGray
          of 3: DeviceRgb
          else: DeviceCmyk
          ,
          [],
          [],
          NoLimit,
        )
        paintedStop = image.decodedRows * image.width * int(painted.channels)
      doAssert image.status == dsDamaged, what & ": " & $image.status
      doAssert image.decodedRows == expected,
        what & ": decodedRows " & $image.decodedRows
      doAssert rowsByAlpha(data, image.width, image.height) == expected, what
      # nothing was decoded below, and a painter does not take the zero samples for black
      doAssert image.samples[stop ..^ 1].count('\0') == image.samples.len - stop, what
      doAssert imSamples in painted.mends, what
      doAssert painted.pixels[paintedStop ..^ 1].allIt(it == 255),
        what & ": the rows below are painted"

block a_bad_code_without_restart_markers_ends_the_rows:
  for (name, part, rows) in [
    ("grey_64x48_q75", 0.5, 24),
    ("ycc420_64x48_q75", 0.5, 32),
    ("cmyk_32x24_q90", 0.5, 16),
    ("enc_420_nonint_35x19", 0.3, 16), # one scan for each component
  ]:
    let
      data = fixture(name).miscoded(part)
      image = decode(data)
      what = name & " with a bad code"
    doAssert image.status == dsDamaged, what & ": " & $image.status
    doAssert image.decodedRows == rows,
      what & ": decodedRows " & $image.decodedRows & ", not " & $rows
    # guesses stand below, which the alpha does not tell from good pixels
    doAssert rowsByAlpha(data, image.width, image.height) > rows, what

block restart_markers_from_the_second_scan_on:
  # A progressive picture whose first scan has no restart interval, so the headers name none.
  # The second scan loses 12 blocks in the middle, and the last row is good.
  let
    grey = fixture("progressive_grey_64x48")
    restarts = fixture("progressive_grey_64x48_rst3")
    frame = grey.markerAt(0xC2)
  var data = grey[0 ..< frame]
  data.add bytes("\xFF\xC2\x00\x11\x08\x00\x30\x00\x40\x03")
  data.add bytes("\x01\x11\x00\x02\x11\x00\x03\x11\x00")
  data.add grey.firstScan(1)
  data.add restarts.withoutIntervals(4 .. 7).firstScan(2)
  data.add restarts.firstScan(3)
  data.add bytes("\xFF\xD9")
  let image = decode(data)
  doAssert image.status == dsDamaged, $image.status
  doAssert image.decodedRows == 48, "decodedRows " & $image.decodedRows

block damage_in_two_places:
  # Intervals 1 and 2 of two MCUs are lost, and all from 4 on: only 4 MCUs are good, and the
  # last of them ends the second of three rows of MCUs.
  let
    whole = fixture("ycc420_64x48_rst2")
    data = whole.withoutIntervals(1 .. 2)
    image = decode(data[0 ..< data.markerAt(0xD3)])
  doAssert image.status == dsDamaged, $image.status
  doAssert image.decodedRows == 32, "decodedRows " & $image.decodedRows

block a_cut_ends_where_the_data_ends:
  for name in [
    "grey_64x48_rst3", "ycc420_64x48_rst2", "enc_420_nonint_35x19",
    "progressive_420_64x48_rst2", "enc_prog_v4_9x41", "progressive_cmyk_32x24",
  ]:
    let data = fixture(name)
    var seen: set[byte]
    for at in countup(data.markerAt(0xDA) + 16, data.len - 3, 5):
      let
        cut = data[0 ..< at]
        image = decode(cut)
        what = name & " cut at " & $at
        rows = rowsByAlpha(cut, image.width, image.height)
      doAssert image.status == dsCut, what & ": " & $image.status
      doAssert image.decodedRows == rows,
        what & ": decodedRows " & $image.decodedRows & ", not " & $rows
      seen.incl byte(rows)
    doAssert seen.len > 2, name & ": the cuts show nothing"

block standard_huffman_tables_can_be_left_out:
  for (name, ext) in [
    ("grey_64x48_q75", ".stored"),
    ("ycc420_64x48_q75", ".rgb"),
    ("rgb_33x17_q90", ".rgb"),
    ("cmyk_32x24_q90", ".stored"),
    ("ycck_32x24_q90", ".stored"),
  ]:
    let bare = fixture(name).without(0xC4)
    doAssert bare.len < fixture(name).len - 30, name
    let image = decode(bare)
    doAssert image.status == dsWhole, name & ": " & $image.status
    doAssert image.samples == expected(name, ext), name & ": samples differ"
  doAssertRaises PdfError:
    discard decode(fixture("progressive_64x48").without(0xC4))

proc checkDamaged(data: seq[byte], what: string) =
  ## A picture of the size it claims, or a `PdfError`; any Defect ends the test.
  try:
    discard jpegInfo(data)
    let image = jpegDecode(data, some(0), 1 shl 14)
    doAssert image.samples.len == image.width * image.height * image.components, what
    doAssert image.decodedRows in 0 .. image.height, what
  except PdfError:
    discard

block damage_anywhere_is_a_picture_or_a_pdferror:
  for name in ["grey_7x5_q75", "enc_prog_420_7x3", "ycck_32x24_q90"]:
    let data = fixture(name)
    for at in 0 ..< data.len:
      checkDamaged(data[0 ..< at], name & " cut at " & $at)
      for value in [0x00'u8, 0xFF, data[at] xor 0x11]:
        var changed = data
        changed[at] = value
        checkDamaged(changed, name & " with " & $value & " at " & $at)

block nothing_to_show:
  let data = fixture("grey_64x48_q75")
  for bad in [newSeq[byte](), bytes("not a picture"), data[0 ..< 30]]:
    doAssertRaises PdfError:
      discard jpegInfo(bad)
    doAssertRaises PdfError:
      discard decode(bad)
  # the headers are whole, but there is no scan to decode
  var p = 0
  while not (data[p] == 0xFF and data[p + 1] == 0xDA):
    inc p
  doAssert jpegInfo(data[0 ..< p]).width == 64
  doAssertRaises PdfError:
    discard decode(data[0 ..< p])

block two_or_five_components:
  # 8 x 8 pixels, a block of each component, with tables of one code each
  let
    tables =
      "\xFF\xDB\x00\x43\x00" & repeat('\x01', 64) & "\xFF\xC4\x00\x14\x00\x01" &
      repeat('\0', 16) & "\xFF\xC4\x00\x14\x10\x01" & repeat('\0', 16)
    data = bytes(
      "\xFF\xD8" & tables &
        "\xFF\xC0\x00\x0E\x08\x00\x08\x00\x08\x02\x01\x11\x00\x02\x11\x00" &
        "\xFF\xDA\x00\x0A\x02\x01\x00\x02\x00\x00\x3F\x00\x0F\xFF\xD9"
    )
  for count in [2'u8, 5]: # what the decoder says of five names two as supported
    var counted = data
    counted[data.markerAt(0xC0) + 9] = count
    for read in [
      proc() =
        discard jpegInfo(counted),
      proc() =
        discard decode(counted),
    ]:
      try:
        read()
        doAssert false, $count & " components were accepted"
      except PdfError as e:
        doAssert e.msg == "JPEG: only 1, 3 or 4 components are supported", e.msg

block arithmetic_coding:
  var data = fixture("grey_64x48_q75")
  var p = 0
  while not (data[p] == 0xFF and data[p + 1] == 0xC0):
    inc p
  data[p + 1] = 0xC9 # the frame of a sequential picture with arithmetic coding
  try:
    discard jpegInfo(data)
    doAssert false, "arithmetic coding was accepted"
  except PdfUnsupportedError as e:
    doAssert e.msg == "JPEG: arithmetic coding is not supported"
    doAssert e.feature == "JPEG with arithmetic coding"

block pixel_limit:
  let data = fixture("grey_64x48_q75")
  doAssert jpegDecode(data, none(int), 64 * 48).status == dsWhole
  try:
    discard jpegDecode(data, none(int), 64 * 48 - 1)
    doAssert false, "passed the limit"
  except PdfLimitError as e:
    doAssert e.limit == "maxPixels"
  var huge = data
  var p = 0
  while not (huge[p] == 0xFF and huge[p + 1] == 0xC0):
    inc p
  for i in p + 5 .. p + 8:
    huge[i] = 0xFF # 65535 x 65535
  doAssert jpegInfo(huge).width == 65535
  let before = getTotalMem()
  try:
    discard jpegDecode(huge, none(int), 1 shl 20)
    doAssert false, "passed the limit"
  except PdfLimitError as e:
    doAssert e.limit == "maxPixels"
  doAssert getTotalMem() - before < 1 shl 24, "memory was taken for a refused picture"

block grey_takes_no_color_transform:
  let image = decode(fixture("grey_7x5_q75"), some(1))
  doAssert image.samples == expected("grey_7x5_q75", ".stored")

block more_pixels_than_the_data_can_hold:
  let
    data = fixture("ycc444_1x1_q75")
    huge = data.sized(9000, 9000)
  try:
    discard jpegDecode(huge, none(int), 1 shl 27)
    doAssert false, "a picture without data was accepted"
  except PdfError as e:
    doAssert e.msg == "JPEG: 9000 x 9000 pixels in " & $data.len & " bytes of data",
      e.msg
  when declared(getMaxMem): # The peak: this block stands before any that takes much.
    doAssert getMaxMem() < 1 shl 26, "memory was taken for a refused picture"
  # 512 pixels a byte is the most
  doAssert decode(data.sized(512, data.len)).height == data.len
  doAssertRaises PdfError:
    discard decode(data.sized(512, data.len + 1))
  doAssert jpegInfo(huge).width == 9000, "a writer reads the header only"

block only_the_callers_limit_counts:
  # One row more than the JPEG decoder's own default limit of 2^28 samples. Without a
  # quantisation table it stops behind its limits, before the long work.
  const Side = 1 shl 14
  var data = fixture("grey_64x48_q75").without(0xDB).sized(Side, Side + 1)
  data.setLen(Side * (Side + 1) div 512) # enough bytes for the size
  try:
    discard jpegDecode(data, none(int), Side * (Side + 1))
    doAssert false, "a picture without a quantisation table was decoded"
  except PdfError as e:
    doAssert e.msg == "JPEG: a table used by the image was never defined", e.msg

block damage_in_a_picture_past_the_decoders_limits:
  # As large as above, with its quantisation table: more blocks than the JPEG decoder takes
  # at a reduced size, where the good rows are looked for. The good blocks are in the first row.
  const Side = 1 shl 14
  var data = fixture("grey_64x48_q75").broken(0.5).sized(Side, Side + 1)
  data.setLen(Side * (Side + 1) div 512)
  let image = jpegDecode(data, none(int), Side * (Side + 1))
  doAssert image.status == dsDamaged and image.decodedRows == 8,
    $image.status & ", decodedRows " & $image.decodedRows
