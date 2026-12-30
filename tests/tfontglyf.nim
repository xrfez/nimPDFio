## Reads the shapes of glyphs that the test builds byte by byte.
## Before the module existed, importing it failed.
## A letter sat one font unit left of its left side bearing, and a scaled offset was
## rotated with the part: both failed before the bearing was applied once, after the
## transforms, and the offset was scaled by the lengths of the matrix rows.
## A composite glyph whose metrics part has no shape stood at 0: emptyMetricsPart failed before
## the read of a glyph handed back the left edge of its box, 0 when there is no shape.
## metricsPartWithoutContours, cutMetricsPart and emptyWithoutABearing were each seen failing
## with their check removed: that of the contour count, the header's size and the points.

import std/[assertions, math, strutils]
import nimPDFio/geometry
import nimPDFio/fonts/[glyf, sfnt, ttsubset]
import ./fuzz/ffontsfnt

const NoLimit = 0xFFFF

func on(x, y: int): GlyphPoint =
  (x, y, true)

func off(x, y: int): GlyphPoint =
  (x, y, false)

proc drawn(path: Path): string =
  ## Writes a path in font units: M 0 0 L 9 0 Z.
  var at = 0
  var parts: seq[string] = @[]
  for verb in path.verbs:
    let count =
      case verb
      of pvMove, pvLine: 1
      of pvCubic: 3
      of pvClose: 0
    parts.add ["M", "L", "C", "Z"][ord(verb)]
    for p in path.points[at ..< at + count]:
      for v in [p.x, p.y]:
        parts.add formatFloat(round(v.float64 * 1000, 2), ffDecimal, 2)
          .strip(leading = false, chars = {'0'})
          .strip(leading = false, chars = {'.'})
    at += count
  doAssert at == path.points.len
  result = parts.join(" ")

proc shape(file: string, glyph = 0): tuple[path: string, incomplete: bool] =
  let shown = parseSfnt(file, NoLimit).outline(glyph)
  result = (drawn(shown.path), shown.incomplete)

proc one(glyph: string): tuple[path: string, incomplete: bool] =
  shape(fontFile(glyphFontTables([glyph])))

const Triangle = "M 0 0 L 90 0 L 0 90 Z"

let triangle = simpleGlyph(@[on(0, 0), on(90, 0), on(0, 90)])

block lines:
  let font = parseSfnt(fontFile(glyphFontTables(["", triangle])), NoLimit)
  let shown = font.outline(1)
  doAssert drawn(shown.path) == Triangle, drawn(shown.path)
  doAssert shown.advance == 0.6'f32 and not shown.incomplete

block contours:
  let two = simpleGlyph(
    @[on(0, 0), on(90, 0), on(0, 90)], @[on(100, 100), on(200, 100), on(100, 200)]
  )
  doAssert one(two) == (Triangle & " M 100 100 L 200 100 L 100 200 Z", false)

block curves:
  proc check(points: seq[GlyphPoint], path: string) =
    let got = one(simpleGlyph(points))
    doAssert got == (path, false), $got

  # A quadratic curve becomes the cubic with the same points.
  check @[on(0, 0), off(300, 600), on(600, 0)], "M 0 0 C 200 400 400 400 600 0 Z"
  # The curve back to the start.
  check @[on(0, 0), on(600, 0), off(300, 600)], "M 0 0 L 600 0 C 400 400 200 400 0 0 Z"
  # Starting off the curve, ending on it: the last point is the start.
  check @[off(300, 600), on(600, 0), on(0, 0)], "M 0 0 C 200 400 400 400 600 0 Z"
  # Two points off the curve have one on it between them.
  check @[on(0, 0), off(0, 600), off(600, 600), on(600, 0)],
    "M 0 0 C 0 400 100 600 300 600 C 500 600 600 400 600 0 Z"
  # No point on the curve at all.
  check @[off(0, 0), off(600, 0), off(600, 600), off(0, 600)],
    "M 0 300 C 0 100 100 0 300 0 C 500 0 600 100 600 300 " &
      "C 600 500 500 600 300 600 C 100 600 0 500 0 300 Z"

block packedCoordinates:
  # Five points after 3 bytes of instructions. The first takes 2 bytes a coordinate, the
  # second 1 forwards, two more (one flag, repeated) 1 backwards, the last none.
  let glyph =
    be16(1, 0, 0, 0, 0) & be16(4) & be16(3) & "ins" & "\x01\x37\x0F\x01\x31" & be16(10) &
    "\x05\x06\x07" & be16(20) & "\x03\x02\x01"
  doAssert one(glyph) == ("M 10 20 L 15 23 L 9 21 L 2 20 L 2 20 Z", false), $one(glyph)

block longOffsets:
  let file = fontFile(glyphFontTables([triangle, triangle & "\0"], long = true))
  doAssert shape(file, 1) == (Triangle, false)

block noShape:
  let font =
    parseSfnt(fontFile(glyphFontTables(["", simpleGlyph(@[on(5, 5)])])), NoLimit)
  for (glyph, advance) in [(0, 0.5'f32), (1, 0.6'f32), (2, 0'f32), (high(int), 0'f32)]:
    let shown = font.outline(glyph)
    doAssert shown.path.verbs.len == 0 and shown.path.points.len == 0
    doAssert shown.advance == advance and not shown.incomplete, $glyph
  # A glyph without contours.
  doAssert one(be16(0, 0, 0, 0, 0, 0)) == ("", false)
  doAssert one(be16(0, 0, 0, 0, 0)) == ("", false), "the header alone"

block damagedContours:
  let two = simpleGlyph(
    @[on(0, 0), on(90, 0), on(0, 90)], @[on(100, 100), on(200, 100), on(100, 200)]
  )
  # 14 bytes of header and ends, 2 of instruction length, 6 flags, then 12 of x and 12 of y.
  doAssert two.len == 46
  doAssert one(two[0 ..< 44]) == (Triangle, true), "y of the second contour"
  doAssert one(two[0 ..< 30]) == ("", true), "x"
  doAssert one(two[0 ..< 19]) == ("", true), "flags"
  doAssert one(two[0 ..< 12]) == ("", true), "contour ends"
  doAssert one(two[0 ..< 8]) == ("", true), "header"
  doAssert one(be16(0, 0)) == ("", true), "header of a glyph without contours"
  # The second contour ends before the first does.
  var unordered =
    simpleGlyph(@[on(0, 0), on(90, 0), on(0, 90)], @[on(1, 1)], @[on(2, 2), on(3, 3)])
  unordered[12 .. 13] = be16(1)
  doAssert one(unordered) == (Triangle, true), $one(unordered)
  # The last entry says how many points there are, and an earlier one passes it.
  var short = two
  short[12 .. 13] = be16(1)
  doAssert one(short) == ("", true), $one(short)
  # So does one between sound ones: the last says 6 points.
  var past =
    simpleGlyph(@[on(0, 0), on(90, 0), on(0, 90)], @[on(1, 1)], @[on(2, 2), on(3, 3)])
  past[12 .. 13] = be16(8)
  doAssert one(past) == ("", true), $one(past)
  # A flag repeated past the last point.
  let repeated = be16(1, 0, 0, 0, 0) & be16(2) & be16(0) & "\x39\x09"
  doAssert one(repeated) == ("M 0 0 L 0 0 L 0 0 Z", true), $one(repeated)

block damagedOffsets:
  let sound = glyphFontTables([triangle, triangle])
  proc withTable(tag, bytes: string): string =
    var tables = sound
    for table in tables.mitems:
      if table.tag == tag:
        table.bytes = bytes
    fontFile(tables)

  let half = triangle.len div 2 + triangle.len mod 2
  doAssert shape(withTable("loca", be16(half, 0, half))) == ("", true), "backwards"
  doAssert shape(withTable("loca", be16(900, 901, 901))) == ("", true), "past glyf"
  doAssert shape(withTable("loca", be16(0, 900, 900))) == (Triangle, true), "clipped"
  doAssert shape(withTable("loca", be16(0, half)), 1) == ("", true), "short loca"
  var head = sound[0].bytes
  head[50 .. 51] = be16(2)
  doAssert shape(withTable("head", head)) == ("", true), "unknown format"
  # A font without glyf tables, such as one with CFF outlines.
  let without = parseSfnt(fontFile(requiredTables()), NoLimit).outline(1)
  doAssert without.incomplete and without.path.verbs.len == 0
  doAssert without.advance == 0.6'f32

block cutFile:
  # glyf is the last table: what the file still has of it is read.
  let file = fontFile(glyphFontTables([triangle, triangle]))
  let cut = file[0 ..< file.len - 4]
  doAssert shape(cut, 0) == (Triangle, false)
  doAssert shape(cut, 1) == ("", true)

block pointLimit:
  # One simple glyph can number all the points that an outline holds.
  var flags = ""
  for _ in 1 .. 256:
    flags.add "\x39\xFF"
  let full = be16(1, 0, 0, 0, 0) & be16(0xFFFF) & be16(0) & flags
  let shown = parseSfnt(fontFile(glyphFontTables([full])), NoLimit).outline(0)
  doAssert shown.path.verbs.len == 65537 and not shown.incomplete

proc part(glyph, x, y: int, flags = 0, scale = ""): string =
  ## A part moved by an offset of two-byte numbers. `flags` adds to what says so.
  be16(0x0023 or flags, glyph, x, y) & scale

proc last(glyph, x, y: int, flags = 0, scale = ""): string =
  be16(0x0003 or flags, glyph, x, y) & scale

proc matched(glyph, onto, laid: int, more = false): string =
  ## A part placed by matching points, with one-byte numbers.
  be16(if more: 0x0020 else: 0, glyph) & char(onto) & char(laid)

proc composed(
    glyphs: openArray[string], glyph = -1
): tuple[path: string, incomplete: bool] =
  ## Shows a glyph, by default the last, of a font that starts with the triangle.
  var all = @[triangle]
  all.add glyphs
  shape(fontFile(glyphFontTables(all)), if glyph < 0: all.high else: glyph)

proc twice(second: string): string =
  Triangle & " " & second

block offsets:
  let got = composed([compositeGlyph(part(0, 0, 0), last(0, 100, -50))])
  doAssert got == (twice("M 100 -50 L 190 -50 L 100 40 Z"), false), $got
  # Offsets of one byte, with a sign.
  let bytes = composed([compositeGlyph(be16(0x0002, 0) & "\x0A\xF6")])
  doAssert bytes == ("M 10 -10 L 100 -10 L 10 80 Z", false), $bytes

block scales:
  proc check(flags: int, scale, path: string) =
    let got = composed([compositeGlyph(last(0, 10, 20, flags, scale))])
    doAssert got == (path, false), $got

  # Half size. The offset stays as it is unless only the scaled-offset flag is set.
  # Unscaled wins when both flags are set. Neither flag stays unscaled.
  check 0x0008, be16(0x2000), "M 10 20 L 55 20 L 10 65 Z"
  check 0x0808, be16(0x2000), "M 5 10 L 50 10 L 5 55 Z"
  check 0x1008, be16(0x2000), "M 10 20 L 55 20 L 10 65 Z"
  check 0x1808, be16(0x2000), "M 10 20 L 55 20 L 10 65 Z"
  check 0x0040, be16(0x2000, -0x8000), "M 10 20 L 55 20 L 10 -160 Z"
  # x becomes xx x + xy y: the four numbers stand in the order xx, yx, xy, yy.
  check 0x0080, be16(0x4000, 0x2000, -0x4000, 0x4000), "M 10 20 L 100 65 L -80 110 Z"
  # A rotation must not move a scaled offset: the point stays at 10, 20.
  check 0x0880, be16(0, 0x4000, -0x4000, 0), "M 10 20 L 10 110 L -80 20 Z"
  # A negative scale must not flip the offset.
  check 0x0808, be16(-0x4000), "M 10 20 L -80 20 L 10 -70 Z"

block matchedPoints:
  # Point 1 of the triangle is (90, 0), point 2 of the part (0, 90).
  let got = composed([compositeGlyph(part(0, 0, 0), matched(0, 1, 2))])
  doAssert got == (twice("M 90 -90 L 180 -90 L 90 0 Z"), false), $got
  # The numbers count from the first point of the composite glyph, also inside another.
  let inner = compositeGlyph(part(0, 0, 0), matched(0, 1, 2))
  let outer = compositeGlyph(part(0, 500, 500), last(1, 0, 0))
  let nested = composed([inner, outer])
  doAssert nested.path.endsWith("M 90 -90 L 180 -90 L 90 0 Z"), $nested
  # Words, without a sign.
  let words = composed([compositeGlyph(part(0, 0, 0), be16(0x0001, 0, 1, 2))])
  doAssert words == got, $words
  for (onto, laid) in [(3, 0), (0, 3), (255, 0)]:
    let bad = composed([compositeGlyph(part(0, 0, 0), matched(0, onto, laid))])
    doAssert bad == (Triangle, true), $bad
  # After a part that is missing, the numbers may name other points.
  let gap = composed([compositeGlyph(part(9, 0, 0), part(0, 0, 0), matched(0, 1, 2))])
  doAssert gap == (Triangle, true), $gap

block metrics:
  proc advance(glyph: string): float32 =
    let font =
      parseSfnt(fontFile(glyphFontTables([triangle, triangle, glyph])), NoLimit)
    font.outline(2).advance

  doAssert advance(compositeGlyph(last(1, 0, 0))) == 0.7'f32
  doAssert advance(compositeGlyph(last(1, 0, 0, 0x0200))) == 0.6'f32
  doAssert advance(compositeGlyph(part(1, 0, 0, 0x0200), last(0, 0, 0))) == 0.6'f32
  # Through a part that is composite itself.
  let font = parseSfnt(
    fontFile(
      glyphFontTables(
        [
          triangle,
          triangle,
          compositeGlyph(last(1, 0, 0, 0x0200)),
          compositeGlyph(last(2, 0, 0, 0x0200)),
        ]
      )
    ),
    NoLimit,
  )
  doAssert font.outline(3).advance == 0.6'f32

block damagedParts:
  proc check(glyph: string) =
    let got = composed([glyph])
    doAssert got == (Triangle, true), $got

  check compositeGlyph(part(9, 0, 0), last(0, 0, 0)) # A glyph the font does not have.
  check compositeGlyph(part(0, 0, 0)) # Says that more follow.
  check compositeGlyph(part(0, 0, 0), be16(3, 0, 1))
  # A part that is damaged itself gives what it can.
  let half = simpleGlyph(
    @[on(0, 0), on(90, 0), on(0, 90)], @[on(100, 100), on(200, 100), on(100, 200)]
  )[0 ..< 44]
  let got = composed([half, compositeGlyph(part(1, 0, 0), last(0, 500, 0))])
  doAssert got == (twice("M 500 0 L 590 0 L 500 90 Z"), true), $got

block damagedPartMetrics:
  proc advance(glyph: string): float32 =
    let font =
      parseSfnt(fontFile(glyphFontTables([triangle, triangle, glyph])), NoLimit)
    font.outline(2).advance

  # A glyph the font does not have gives no width.
  doAssert advance(compositeGlyph(part(9, 0, 0, 0x0200), last(0, 0, 0))) == 0.7'f32
  # The width stays when the parts are cut off behind the one that gave it.
  doAssert advance(compositeGlyph(part(1, 0, 0, 0x0200))) == 0.6'f32

block gapBeforeComposite:
  # A sound composite part does not make up for the one that is missing before it.
  let got = composed(
    [compositeGlyph(last(0, 0, 0)), compositeGlyph(part(9, 0, 0), last(1, 0, 0))]
  )
  doAssert got == (Triangle, true), $got

block selfContained:
  # Glyph 1 holds itself; glyph 2 holds 3, which holds 2.
  let own = composed([compositeGlyph(part(1, 0, 0), last(0, 0, 0))])
  doAssert own == (Triangle, true), $own
  let ring = composed(
    [compositeGlyph(part(2, 0, 0), last(0, 0, 0)), compositeGlyph(last(1, 0, 0))], 1
  )
  doAssert ring == (Triangle, true), $ring
  # The same part twice is no ring.
  doAssert composed([compositeGlyph(part(0, 0, 0), last(0, 0, 0))]) ==
    (twice(Triangle), false)

block depthLimit:
  proc nested(depth: int): tuple[path: string, incomplete: bool] =
    var glyphs: seq[string] = @[]
    for inner in 0 ..< depth:
      glyphs.add compositeGlyph(last(inner, 0, 0))
    composed(glyphs)

  doAssert nested(16) == (Triangle, false)
  doAssert nested(17) == ("", true)

block partLimit:
  proc repeated(count: int): GlyphOutline =
    var parts: seq[string] = @[]
    for _ in 1 ..< count:
      parts.add part(0, 0, 0)
    parts.add last(0, 0, 0)
    let tables = glyphFontTables([triangle, compositeGlyph(parts)], long = true)
    parseSfnt(fontFile(tables), NoLimit).outline(1)

  doAssert repeated(1024).path.verbs.len == 4 * 1024 and not repeated(1024).incomplete
  doAssert repeated(1025).path.verbs.len == 4 * 1024 and repeated(1025).incomplete

block partsShareThePointLimit:
  var flags = ""
  for _ in 1 .. 256:
    flags.add "\x39\xFF"
  let full = be16(1, 0, 0, 0, 0) & be16(0xFFFF) & be16(0) & flags
  proc shown(second: string): GlyphOutline =
    let glyphs = [full, compositeGlyph(part(0, 0, 0), second), triangle]
    parseSfnt(fontFile(glyphFontTables(glyphs, long = true)), NoLimit).outline(1)

  let got = shown(last(2, 0, 0))
  doAssert got.path.verbs.len == 65537 and got.incomplete
  # A part that is dropped after it was read has used its points all the same.
  let tables = glyphFontTables(
    [full, compositeGlyph(matched(0, 0, 0, more = true), last(2, 0, 0)), triangle],
    long = true,
  )
  let dropped = parseSfnt(fontFile(tables), NoLimit).outline(1)
  doAssert dropped.path.verbs.len == 0 and dropped.incomplete

proc boxed(glyph: string, xmin, ymin, xmax, ymax: int): string =
  ## Replaces the glyph's box. The header's xMin, not the least point, is the bearing's mark.
  result = glyph
  result[2 .. 9] = be16(xmin, ymin, xmax, ymax)

proc fontOf(glyphs: openArray[string], hmtx: string, metrics: int): string =
  ## A font whose hmtx and number of long metrics are the ones given.
  var tables = glyphFontTables(glyphs)
  for table in tables.mitems:
    if table.tag == "hhea":
      table.bytes[34 .. 35] = be16(metrics)
    elif table.tag == "hmtx":
      table.bytes = hmtx
  fontFile(tables)

block noWidthsCounted:
  # As FreeType draws such a font: the left edge stands at 0, whatever hmtx holds, and the
  # advance is 0. A subset, which counts one width of 0, draws the same.
  let glyph =
    boxed(simpleGlyph(@[on(100, 0), on(190, 0), on(100, 90)]), 100, 0, 190, 90)
  for hmtx in [be16(300, 300), "", be16(600, 300, 600, 300)]:
    let font = parseSfnt(fontOf([glyph, glyph], hmtx, 0), NoLimit)
    for shown in [font.outline(1), parseSfnt(font.subset([1'u16]), NoLimit).outline(1)]:
      doAssert drawn(shown.path) == Triangle, drawn(shown.path)
      doAssert shown.advance == 0 and not shown.incomplete

block leftEdgeAtTheBearing:
  # DejaVu Sans glyph 2600: header xMin -80, bearing -79. The left edge stands at -79.
  let glyph = boxed(simpleGlyph(@[on(-80, 0), on(10, 0), on(-80, 90)]), -80, 0, 10, 90)
  let got = shape(fontOf([glyph], be16(600, -79), 1), 0)
  doAssert got == ("M -79 0 L 11 0 L -79 90 Z", false), $got

block bearingBelowTheBox:
  let glyph =
    boxed(simpleGlyph(@[on(100, 0), on(190, 0), on(100, 90)]), 100, 0, 190, 90)
  let got = shape(fontOf([glyph], be16(600, 40), 1), 0)
  doAssert got == ("M 40 0 L 130 0 L 40 90 Z", false), $got

block headerNotThePoints:
  # The box in the header moves the glyph, not the least x of the points.
  let glyph = boxed(simpleGlyph(@[on(0, 0), on(90, 0), on(0, 90)]), -80, 0, 90, 90)
  let got = shape(fontOf([glyph], be16(600, -79), 1), 0)
  doAssert got == ("M 1 0 L 91 0 L 1 90 Z", false), $got

block compositeKeepsItsOwnBearing:
  # A part is not shifted by its own bearing. The whole glyph moves by its own, once.
  let partGlyph = simpleGlyph(@[on(0, 0), on(90, 0), on(0, 90)])
  let whole = compositeGlyph(last(0, 10, 20))
  let got = shape(fontOf([partGlyph, whole], be16(500, 30, 700, 5), 2), 1)
  doAssert got == ("M 15 20 L 105 20 L 15 110 Z", false), $got

block useMyMetricsBearing:
  let partGlyph = simpleGlyph(@[on(0, 0), on(90, 0), on(0, 90)])
  let whole = compositeGlyph(last(0, 10, 20, 0x0200))
  let font = parseSfnt(fontOf([partGlyph, whole], be16(500, 30, 700, 5), 2), NoLimit)
  let shown = font.outline(1)
  doAssert drawn(shown.path) == "M 40 20 L 130 20 L 40 110 Z", drawn(shown.path)
  doAssert shown.advance == 0.5'f32 and not shown.incomplete

block usemyScale2:
  # Scale 1.5 and a shift of +50. The point at 100, bearing equal to xMin, lands at 200,
  # not at 150, which is that point with the shift left out.
  let partGlyph =
    boxed(simpleGlyph(@[on(100, 0), on(190, 0), on(100, 90)]), 100, 0, 190, 90)
  let whole = compositeGlyph(last(0, 50, 0, 0x0208, be16(0x6000)))
  let got = shape(fontOf([partGlyph, whole], be16(500, 100, 700, 5), 2), 1)
  doAssert got == ("M 200 0 L 335 0 L 200 135 Z", false), $got

block bearingAfterTheScale:
  # The move of -100 is applied after the scale, in the parent's space: 200 - 100 = 100.
  # Before the scale the same point would land at 50.
  let partGlyph =
    boxed(simpleGlyph(@[on(100, 0), on(190, 0), on(100, 90)]), 100, 0, 190, 90)
  let whole = compositeGlyph(last(0, 50, 0, 0x0208, be16(0x6000)))
  let got = shape(fontOf([partGlyph, whole], be16(500, 0, 700, 5), 2), 1)
  doAssert got == ("M 100 0 L 235 0 L 100 135 Z", false), $got

block chainedMetrics:
  let
    g0 = boxed(simpleGlyph(@[on(10, 0), on(20, 0)]), 10, 0, 20, 0)
    g1 = compositeGlyph(last(0, 5, 0, 0x0200))
    g2 = compositeGlyph(last(1, 7, 0, 0x0200))
  let got = shape(fontOf([g0, g1, g2], be16(100, 1, 200, 2, 300, 3), 3), 2)
  doAssert got == ("M 13 0 L 23 0 Z", false), $got

block sideBearingArray:
  # Glyph 1 has only a left side bearing, past the long metrics.
  let
    g0 = simpleGlyph(@[on(0, 0), on(1, 0)])
    g1 = simpleGlyph(@[on(0, 0), on(1, 0)])
  let got = shape(fontOf([g0, g1], be16(500, 3) & be16(-7), 1), 1)
  doAssert got == ("M -7 0 L -6 0 Z", false), $got

block cutHmtx:
  # A missing bearing moves nothing and marks the outline incomplete. The path stays.
  let glyph = boxed(simpleGlyph(@[on(0, 0), on(90, 0), on(0, 90)]), -80, 0, 90, 90)
  let got = shape(fontOf([glyph], be16(600), 1), 0)
  doAssert got == ("M 0 0 L 90 0 L 0 90 Z", true), $got

block emptyMetricsPart:
  # A part without a shape still gives its bearing: its left edge is 0.
  let whole = compositeGlyph(part(0, 0, 0, 0x0200), last(1, 0, 0))
  let got = shape(fontOf(["", triangle, whole], be16(500, 40, 600, 0, 700, 7), 3), 2)
  doAssert got == ("M 40 0 L 130 0 L 40 90 Z", false), $got

block metricsPartWithoutContours:
  # A header that counts no contours is no shape either: its box says nothing.
  let whole = compositeGlyph(part(0, 0, 0, 0x0200), last(1, 0, 0))
  let bare = be16(0, 5, 0, 9, 9)
  let got = shape(fontOf([bare, triangle, whole], be16(500, 40, 600, 0, 700, 7), 3), 2)
  doAssert got == ("M 40 0 L 130 0 L 40 90 Z", false), $got

block cutMetricsPart:
  # A metrics part that ends inside its header is marked, and its left edge is 0.
  let whole = compositeGlyph(part(0, 0, 0, 0x0200), last(1, 0, 0))
  let cut = "\0\1\0\5\0\0"
  let got = shape(fontOf([cut, triangle, whole], be16(500, 40, 600, 0, 700, 7), 3), 2)
  doAssert got == ("M 40 0 L 130 0 L 40 90 Z", true), $got

block emptyWithoutABearing:
  # There is nothing to move, so nothing is missing.
  let got = shape(fontOf([""], be16(600), 1), 0)
  doAssert got == ("", false), $got

block shearScaled:
  # xx = 1, xy = 0.5: 10 scales to 11, and y is not sheared into the offset.
  let mat = be16(0x4000, 0, 0x2000, 0x4000)
  let got = composed([compositeGlyph(last(0, 10, 20, 0x0880, mat))])
  doAssert got == ("M 11 20 L 101 20 L 56 110 Z", false), $got

block roundHalfAway:
  # 1 * 0.5 and -1 * 0.5 round to 1 and -1, away from zero.
  let got = composed([compositeGlyph(last(0, 1, -1, 0x0808, be16(0x2000)))])
  doAssert got == ("M 1 -1 L 46 -1 L 1 44 Z", false), $got
