## Without the modules under test this file does not compile. Each guard below was
## also seen to fail on its own: the size check taken out (the oversized picture was
## not refused), the Adobe mark ignored or /ColorTransform ignored ("samples differ"),
## the "no picture" refusal taken out (an empty picture came back), the row count taken
## as the full height ("decodedRows"), damage reported as a cut (the damaged case),
## an Adobe mark after the frame header ignored (first pixel 19,213,116,27),
## a segment length not checked (IndexDefect), a mark after the scan counted,
## an APP14 that is not Adobe counted.
##
## JPEG pictures as PDF image samples (`nimPDFio/images/dct`): every stream of
## tests/data/jpeg against its stored samples, /ColorTransform against the Adobe
## mark, cut and damaged streams, and the pixel limit.

import std/[options, os, strutils]
import nimPDFio/[jpeg, objects]
import nimPDFio/images/[dct, raw]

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
  let res = decodeJpeg(data, result.toOpenArrayByte(0, result.high))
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
    doAssert image.status == rsWhole and image.decodedRows == image.height, name
    # three components come out as RGB; grey and four components as stored (YCCK as CMYK)
    let ext = if comps == 3: ".rgb" else: ".stored"
    doAssert image.samples == expected(name, ext), name & ": samples differ"
    seen.incl byte(comps)
  doAssert seen == {1'u8, 3, 4}

block adobe_mark_is_reported:
  doAssert jpegInfo(fixture("cmyk_32x24_q90")).adobeTransform == some(0)
  doAssert jpegInfo(fixture("ycck_32x24_q90")).adobeTransform == some(2)
  doAssert jpegInfo(fixture("rgb_33x17_q90")).adobeTransform == some(0)
  doAssert jpegInfo(fixture("grey_7x5_q75")).adobeTransform.isNone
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
  doAssert decode(data).samples == expected("rgb_33x17_q90", ".rgb"), "samples differ"
  doAssert decode(data, some(1)).samples != expected("rgb_33x17_q90", ".rgb")

block cut_in_the_middle:
  let
    data = fixture("grey_64x48_q75")
    whole = decode(data)
    image = decode(data[0 ..< data.len * 3 div 4])
    rows = image.decodedRows
  doAssert image.status == rsCut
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
  doAssert image.status == rsCut, $image.status
  doAssert image.decodedRows == 0, "decodedRows " & $image.decodedRows
  doAssert image.samples.count('\0') == image.samples.len

block cut_progressive:
  let data = fixture("progressive_64x48")
  let image = decode(data[0 ..< data.len * 3 div 4])
  doAssert image.status == rsCut
  doAssert image.decodedRows == 48
  var sos = 0
  while not (data[sos] == 0xFF and data[sos + 1] == 0xDA):
    inc sos
  let early = decode(data[0 ..< sos + 40]) # inside the first DC scan
  doAssert early.status == rsCut and early.decodedRows < 48

block damaged:
  var data = fixture("grey_64x48_rst3")
  var p = 0
  while not (data[p] == 0xFF and data[p + 1] == 0xD2):
    inc p
  data[p + 1] = 0xD5 # a restart marker out of order
  let image = decode(data)
  doAssert image.status == rsDamaged, $image.status
  doAssert image.decodedRows > 0 and image.decodedRows < 48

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

block pixel_limit:
  let data = fixture("grey_64x48_q75")
  doAssert jpegDecode(data, none(int), 64 * 48).status == rsWhole
  doAssertRaises PdfError:
    discard jpegDecode(data, none(int), 64 * 48 - 1)
  var huge = data
  var p = 0
  while not (huge[p] == 0xFF and huge[p + 1] == 0xC0):
    inc p
  for i in p + 5 .. p + 8:
    huge[i] = 0xFF # 65535 x 65535
  doAssert jpegInfo(huge).width == 65535
  let before = getTotalMem()
  doAssertRaises PdfError:
    discard jpegDecode(huge, none(int), 1 shl 20)
  doAssert getTotalMem() - before < 1 shl 24, "memory was taken for a refused picture"

block grey_takes_no_color_transform:
  let image = decode(fixture("grey_7x5_q75"), some(1))
  doAssert image.samples == expected("grey_7x5_q75", ".stored")

block only_the_callers_limit_counts:
  # 8200 x 8200 is over the JPEG decoder's own default limit
  var data = fixture("grey_64x48_q75")
  var p = 0
  while not (data[p] == 0xFF and data[p + 1] == 0xC0):
    inc p
  for i in [p + 5, p + 7]:
    data[i] = 0x20
    data[i + 1] = 0x08
  let image = jpegDecode(data, none(int), 8200 * 8200)
  doAssert image.width == 8200 and image.status != rsWhole
