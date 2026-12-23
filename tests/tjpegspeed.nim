## Without the JPEG module, compiling this test fails at the decoder import.
##
## The JPEG decoder (`nimPDFio/jpeg`) against a private copy of itself
## (`tests/utils/jpegread_old.nim`, the decoder as it was before its speed work): the same
## generated and damaged streams go through both, and the status, the picture's size and
## every byte of the buffer (and the guard behind it) must be equal.
##
## The streams: every fixture of `tests/data/jpeg` (all scan kinds, samplings, restart
## intervals, four components, 16-bit tables), pictures of the test encoder
## (`tests/utils/jpegwrite`: baseline and progressive scripts, many samplings and sizes,
## restart intervals; noise, gradients and black and white checkerboards at the highest
## quality, whose coefficients reach the limit of the fast transform), and each of them cut, byte-changed (headers and entropy data), with
## bytes inserted or deleted, spliced with another stream, or filled with marker bytes. The
## output kind, colour model, fill values, `fancy` and the limits vary per decode. A decoder
## of each kind is kept between decodes (a fresh one every eighth time), and some streams go
## through `readJpegTables` and the abbreviated form.
##
## `-d:jpegSpeedCount:N` sets the number of streams (default 1500, a few seconds);
## `-d:jpegSpeedSeed:N` the generator's seed. 50000 streams take about ten seconds in a `-d:danger` build.
##
## Seen to fail: one IDCT output made 1 higher ("bytes differ"); the restart check left out
## of the new decoder ("status differs").

import std/[os, strutils]
from nimPDFio/jpeg as newj import nil
from utils/jpegread_old as oldj import nil
import utils/jpegwrite

const
  Dir = currentSourcePath().parentDir / "data" / "jpeg"
  Count {.intdefine: "jpegSpeedCount".} = 1500
  Seed {.intdefine: "jpegSpeedSeed".} = 1
  Guard = 64

type Lcg = object
  s: uint64

proc next(r: var Lcg, n: int): int =
  r.s = r.s * 6364136223846793005'u64 + 1442695040888963407'u64
  result = int((r.s shr 33) mod uint64(n))

proc bytesOf(s: string): seq[byte] =
  result = newSeq[byte](s.len)
  for i, c in s:
    result[i] = byte(c)

proc poolOf(r: var Lcg): seq[seq[byte]] =
  for f in walkFiles(Dir / "*.jpg"):
    result.add bytesOf(readFile(f))
  var pic: seq[byte]
  for (w, h) in [(1, 1), (7, 5), (17, 33), (64, 48), (131, 69), (203, 18)]:
    for comps in [1, 3]:
      pic = newSeq[byte](w * h * comps)
      let kind = r.next 5
      let period = [1, 2, 4, 8][r.next 4]
      for y in 0 ..< h:
        for x in 0 ..< w:
          for c in 0 ..< comps:
            let smooth = ((x * (c + 2) + y * 3) and 255)
            pic[(y * w + x) * comps + c] = byte(
              if kind == 0:
                smooth
              elif kind == 1:
                (smooth + r.next 40) and 255
              elif kind == 2:
                r.next 256
              else:
                ((x div period + y div period) and 1) * (if kind == 3: 255 else: 200)
            )
      for (hs, vs) in [
        ([1, 1, 1], [1, 1, 1]),
        ([2, 1, 1], [2, 1, 1]),
        ([2, 1, 1], [1, 1, 1]),
        ([1, 1, 1], [2, 1, 1]),
        ([4, 1, 1], [1, 1, 1]),
        ([2, 1, 1], [2, 2, 2]),
        ([4, 2, 1], [2, 1, 1]),
      ]:
        if comps == 3 or hs[0] == 1:
          for script in ScriptKind:
            let rst = [0, 0, 1, 3, 7][r.next 5]
            result.add encodeJpeg(
              JpegSpec(
                width: w,
                height: h,
                comps: comps,
                h: hs,
                v: vs,
                script: script,
                restart: rst,
                quality: [30 + r.next 70, 100, 100, 95][r.next 4],
              ),
              pic,
            )

proc scanStart(d: openArray[byte]): int =
  ## Where the first scan's data begins (the length of the headers), or 0.
  var p = 2
  while p + 4 <= d.len:
    if d[p] != 0xFF:
      return 0
    let m = int(d[p + 1])
    let n = (int(d[p + 2]) shl 8) or int(d[p + 3])
    p += 2 + n
    if m == 0xDA:
      return min(p, d.len)
  result = 0

proc mutate(r: var Lcg, pool: seq[seq[byte]], src: seq[byte]): seq[byte] =
  result = src
  let n = result.len
  let body = scanStart(result)
  case r.next 14
  of 0, 1, 12, 13:
    discard
  of 2, 3:
    result.setLen(r.next(n) + 1)
  of 4:
    for _ in 0 .. r.next 4:
      result[r.next n] = byte(r.next 256)
  of 5, 6, 7:
    if body > 0 and body < n:
      for _ in 0 .. r.next 3:
        result[body + r.next(n - body)] = byte(r.next 256)
  of 8:
    if body > 0 and body < n:
      let at = body + r.next(n - body)
      if r.next(2) == 0:
        for _ in 0 .. r.next 3:
          if at < result.len:
            result.delete(at)
      else:
        for _ in 0 .. r.next 3:
          result.insert(byte(r.next 256), at)
  of 9:
    let other = pool[r.next pool.len]
    let a = r.next(n) + 1
    let b = r.next(other.len)
    result = result[0 ..< a] & other[b .. ^1]
  of 10:
    if body > 0 and body < n:
      for _ in 0 .. r.next 6:
        let at = body + r.next(n - body)
        result[at] = [byte 0, 0xFF, 0xFF, 0xD0 + byte(r.next 8)][r.next 4]
  else:
    for _ in 0 .. r.next 2:
      result[r.next(min(n, 200))] = byte(r.next 256)

proc splitTables(d: openArray[byte]): (seq[byte], seq[byte], bool) =
  ## A stream as its tables and the rest (false when it is not made of whole segments).
  var tabs = @[byte 0xFF, 0xD8]
  var rest = @[byte 0xFF, 0xD8]
  var p = 2
  while p + 4 <= d.len and d[p] == 0xFF:
    let m = int(d[p + 1])
    let n = (int(d[p + 2]) shl 8) or int(d[p + 3])
    let e = min(p + 2 + n, d.len)
    if m in [0xC4, 0xDB]:
      tabs.add d[p ..< e]
    else:
      rest.add d[p ..< e]
    p = e
    if m == 0xDA:
      rest.add d[p .. ^1]
      tabs.add [byte 0xFF, 0xD9]
      return (tabs, rest, true)
  result = (tabs, rest, false)

proc same[T](a, b: T, what: string, i: int) =
  doAssert a == b, "stream " & $i & ": " & what & " differs: " & $a & " and " & $b

proc main*() =
  var r = Lcg(s: uint64(Seed) * 0x9E3779B97F4A7C15'u64)
  let pool = poolOf(r)
  doAssert pool.len > 150, $pool.len
  var oldDec: oldj.JpegDecoder
  var newDec: newj.JpegDecoder
  let outs = [0, 1, 2, 3, 4]
  var good, partial, refused = 0
  for i in 0 ..< Count:
    let data = mutate(r, pool, pool[r.next pool.len])
    let comps = oldj.peekJpeg(data).info.components
    let kind =
      if r.next(10) == 0 or comps == 0:
        outs[r.next 5]
      elif comps == 4:
        [0, 1, 2, 3, 4][r.next 5]
      else:
        [0, 1, 2, 3][r.next 4]
    let colour =
      if r.next(8) == 0:
        r.next 6
      else:
        0
    let fill = byte(r.next 256)
    let fillAlpha = byte(r.next 256)
    let inv = r.next 3
    let fancy = r.next(4) != 0
    let maxSamples =
      if r.next(10) == 0:
        1 shl 16
      else:
        1 shl 20
    let fresh = i mod 8 == 0
    let abbreviated = r.next(5) == 0
    let oo = oldj.JpegOptions(
      output: oldj.JpegOutput(kind),
      colour: oldj.JpegColour(colour),
      maxSamples: maxSamples,
      fill: fill,
      fillAlpha: fillAlpha,
      inverted: oldj.JpegInverted(inv),
      fancy: fancy,
    )
    let no = newj.JpegOptions(
      output: newj.JpegOutput(kind),
      colour: newj.JpegColour(colour),
      maxSamples: maxSamples,
      fill: fill,
      fillAlpha: fillAlpha,
      inverted: newj.JpegInverted(inv),
      fancy: fancy,
    )
    var stream = data
    var oldTabs: oldj.JpegTables
    var newTabs: newj.JpegTables
    var useTabs = false
    if abbreviated:
      let (tabs, rest, ok) = splitTables(data)
      if ok:
        let a = oldj.readJpegTables(tabs, oldTabs)
        let b = newj.readJpegTables(tabs, newTabs)
        same(ord a, ord b, "tables status", i)
        stream = rest
        useTabs = true
    let pk = oldj.peekJpeg(stream, oo)
    let pn = newj.peekJpeg(stream, no)
    same(ord pk.status, ord pn.status, "peek status", i)
    same($pk.info, $pn.info, "peek info", i)
    var size =
      if pk.status == oldj.jsOk:
        oldj.outputSize(pk.info, oo.output)
      else:
        16
    if r.next(40) == 0:
      size = r.next(size + 1)
    var memOld = newSeq[byte](size + Guard)
    var memNew = newSeq[byte](size + Guard)
    for j in 0 ..< memOld.len:
      let v =
        if j < size:
          byte((j * 7 + i) and 255)
        else:
          0xA5'u8
      memOld[j] = v
      memNew[j] = v
    var ro, rn: (int, int, int, int, string)
    template summary(res: untyped): untyped =
      (ord res.status, res.written, res.mcus, res.mcusTotal, $res.info)

    if fresh:
      oldDec = oldj.JpegDecoder()
      newDec = newj.JpegDecoder()
    if size == 0:
      discard
    else:
      if useTabs:
        ro = summary(
          oldj.decodeJpeg(oldDec, stream, oldTabs, memOld.toOpenArray(0, size - 1), oo)
        )
        rn = summary(
          newj.decodeJpeg(newDec, stream, newTabs, memNew.toOpenArray(0, size - 1), no)
        )
      else:
        ro =
          summary(oldj.decodeJpeg(oldDec, stream, memOld.toOpenArray(0, size - 1), oo))
        rn =
          summary(newj.decodeJpeg(newDec, stream, memNew.toOpenArray(0, size - 1), no))
    same(ro, rn, "result", i)
    for j in size ..< memNew.len:
      doAssert memNew[j] == 0xA5, "stream " & $i & ": wrote past the buffer"
    for j in 0 ..< memOld.len:
      if memOld[j] != memNew[j]:
        doAssert false,
          "stream " & $i & ": bytes differ at " & $j & " of " & $size & ": " & $memOld[
            j
          ] & " and " & $memNew[j] & " (status " & $ro[0] & ")"
    if ro[0] == 0:
      inc good
    elif ro[0] in [1, 2]:
      inc partial
    else:
      inc refused
  doAssert good > Count div 10 and partial > Count div 20 and refused > Count div 20,
    "mix: " & $good & " ok, " & $partial & " partial, " & $refused & " refused"
  echo "tjpegspeed: ok (",
    Count, " streams: ", good, " decoded, ", partial, " partial, ", refused, " refused)"

when isMainModule:
  main()
