## The 16 blend modes in the picture of a page. Before they were painted, what asked for one
## was left out and counted, and `table` failed at its second row.
##
## Each of these was removed or changed alone, and the block named here failed:
## eachMode: the first and the last case of ColorDodge and of ColorBurn
## table: the mode of an item and that of a group, a layer for an opaque group that has a mode
## or is isolated and blends, what lies behind a group that is not isolated and, through it,
## behind those around it
## everyKind: the clip of an item, of an image's rows and of a group that blends
## work: only the stretches of a row that take paint
## layersOpened: what lies behind kept only where something blends, and counted in `room`
## halves: the bytes of that in the limit, also where few groups are looked at
## roomIsUsedAgain: what lies behind a layer given back to the one below, emptied for the
## next one, and made as large as needed
## contracts: each `doAssert` of blending.nim, and that of a layer beside what lies behind it
import std/[assertions, importutils, math, random, strformat]
import nimPDFio/geometry except Point
import nimPDFio/draw/list except Part
import nimPDFio/picture/[blending, coverage, layers]
import nimPDFio/picture/picture {.all.}
import ./makegrouppage

privateAccess(Canvas)

# One step

proc value(r: var Rand, most: int): byte =
  ## Often one of the values that a formula takes by themselves.
  byte(
    case r.rand(7)
    of 0:
      0
    of 1:
      most
    of 2:
      most div 2
    else:
      r.rand(most)
  )

proc randomPixel(r: var Rand): array[4, byte] =
  result[3] = r.value(255)
  for i in 0 .. 2:
    result[i] = r.value(result[3].int)
  if r.rand(9) == 0:
    result[1] = result[0] # Two parts alike, or a grey.
    result[2] = result[r.rand(1) * 2]

block eachMode:
  # 20,000 pixels in rows of any length, with any opacity on both sides and any level.
  const Count = 20_000
  var r = initRand(3)
  for mode in BlendMode:
    var
      mixer = Mixer(mode: mode)
      done = 0
      worst, sum = 0.0
    while done < Count:
      let count = min(r.rand(1 .. 90), Count - done)
      var
        layer, source: seq[byte] = @[]
        levels: seq[uint32] = @[]
      for x in 0 ..< count:
        layer.add r.randomPixel
        source.add r.randomPixel
        levels.add r.sample([0'u32, Opaque, uint32(r.rand(Opaque.int)), 255 * 200])
      let before = layer
      mixer.mix(layer, 0, source, levels)
      for x in 0 ..< count:
        let
          at = 4 * x
          under = before.toOpenArray(at, at + 3).whole
          want = under.step(
            under,
            source.toOpenArray(at, at + 3).whole,
            levels[x].float64 / Opaque.float64,
            mode,
          )
        for i in 0 .. 3:
          let off = abs(layer[at + i].float64 - 255 * want[i])
          doAssert layer[at + i] <= layer[at + 3], "a colour exceeds its opacity"
          if off > worst:
            worst = off
          sum += off
      done += count
    doAssert mixer.mixed == Count
    doAssert worst <= 0.51, &"{mode} is {worst} of 255 off"
    when defined(measure):
      echo &"{mode}: largest {worst:.3f}, mean {sum / (4 * Count):.3f}"

# The rows of the measured table

proc check(name: string, parts: openArray[PagePart], want = "", most = 1, states = "") =
  ## Checks a page against the slow compositor, and against the formula of the table, which
  ## rounds nothing, when `want` has it.
  var source = open(parts, states)
  let (canvas, rgba) = source.paint()
  doAssert canvas.skipped == default(Canvas).skipped, name
  if states == "":
    let off = rgba.distance(composited(parts))
    doAssert off <= 1.01, &"{name} is {off} off the formula" # A half goes either way.
  if want != "":
    doAssert rgba.spots.near(want, most), name & " gave " & rgba.spots
  source.checkTiles(rgba, Upright)

const
  InkA = [0.9, 0.8, 0.1]
  InkB = [0.3, 0.2, 0.9]
  Everywhere = "0 0 100 100 re f"
  Middle = "40 0 30 100 re f"

block table:
  # Over two grounds, over an area in an isolated group, and the same in one that is not.
  const Rows: array[BlendMode, array[3, string]] = [
    [
      "e5cc1a e5cc1a e5cc1a e5cc1a", "e5cc1a e5cc1a e5cc1a e5cc1a",
      "e5cc1a e5cc1a e5cc1a e5cc1a",
    ],
    [
      "b85205 b85205 2e7a12 2e7a12", "e5cc1a 452917 452917 e5cc1a",
      "b85205 452917 452917 2e7a12",
    ],
    [
      "fae047 fae047 ebebba ebebba", "e5cc1a edd6e8 edd6e8 e5cc1a",
      "fae047 edd6e8 edd6e8 ebebba",
    ],
    [
      "f5a30a f5a30a 5cd675 5cd675", "e5cc1a 8a52d1 8a52d1 e5cc1a",
      "f5a30a 8a52d1 8a52d1 5cd675",
    ],
    [
      "cc661a cc661a 33991a 33991a", "e5cc1a 4d331a 4d331a e5cc1a",
      "cc661a 4d331a 4d331a 33991a",
    ],
    [
      "e5cc33 e5cc33 e5ccb2 e5ccb2", "e5cc1a e5cce5 e5cce5 e5cc1a",
      "e5cc33 e5cce5 e5cce5 e5ccb2",
    ],
    [
      "ffff39 ffff39 ffffc6 ffffc6", "e5cc1a ffffff ffffff e5cc1a",
      "ffff39 ffffff ffffff ffffc6",
    ],
    [
      "c64000 c64000 1c8000 1c8000", "e5cc1a 390000 390000 e5cc1a",
      "c64000 390000 390000 1c8000",
    ],
    [
      "f5c20a f5c20a d6d624 d6d624", "e5cc1a dbad2e dbad2e e5cc1a",
      "f5c20a dbad2e dbad2e d6d624",
    ],
    [
      "df8a12 df8a12 66b488 66b488", "e5cc1a 7f59d3 7f59d3 e5cc1a",
      "df8a12 7f59d3 7f59d3 66b488",
    ],
    [
      "1a661a 1a661a b23399 b23399", "e5cc1a 9999cc 9999cc e5cc1a",
      "1a661a 9999cc 9999cc b23399",
    ],
    [
      "428f42 428f42 bd70a8 bd70a8", "e5cc1a a8add1 a8add1 e5cc1a",
      "428f42 a8add1 a8add1 bd70a8",
    ],
    [
      "9b8802 9b8802 958515 958515", "e5cc1a 605400 605400 e5cc1a",
      "9b8802 605400 605400 958515",
    ],
    [
      "e65e1a e65e1a 06aad2 06aad2", "e5cc1a 4c2ffb 4c2ffb e5cc1a",
      "e65e1a 4c2ffb 4c2ffb 06aad2",
    ],
    [
      "9c8800 9c8800 998600 998600", "e5cc1a 605400 605400 e5cc1a",
      "9c8800 605400 605400 998600",
    ],
    [
      "ffac82 ffac82 76dcf5 76dcf5", "e5cc1a bfb5ff bfb5ff e5cc1a",
      "ffac82 bfb5ff bfb5ff 76dcf5",
    ],
  ]
  for mode, wants in Rows:
    # The table burns with 0.9, which the list keeps as 230 of 255, and there the formula is
    # steep.
    let
      most = if mode == bmColorBurn: 10 else: 1
      area = item(Everywhere, InkA, blend = mode)
      parts = [item(Middle, InkB), area]
    check($mode, @Grounds & area, wants[0], most)
    check($mode & "-iso", @Grounds & group(parts, entry = Isolated), wants[1], most)
    check($mode & "-non", @Grounds & group(parts), wants[2], most)
  # On the group, isolated or not, and on a form that is none.
  for (name, entry, want) in [
    ("bm-onDo", Plain, "b85205 3d142e 0f1fa1 0f1fa1"),
    ("bm-onDo-I", Isolated, "b85205 3d142e 0f1fa1 0f1fa1"),
    ("bm-onDo-plain", "", "b85205 371005 0e1810 0f1fa1"),
  ]:
    check(
      name,
      @Grounds & group([first(), second()], entry = entry, blend = bmMultiply),
      want,
    )
  # Groups in one another. `g-nest-IinN` blends in the inner one alone.
  check(
    "g-I0K0-mul",
    @Grounds & group([first(), second(5, bmMultiply)]),
    "e5cc1a 957a18 957a18 215caa",
  )
  check(
    "g-I1K0-mul",
    @Grounds & group([first(), second(5, bmMultiply)], entry = Isolated),
    "e5cc1a 957a18 957a18 4066cc",
  )
  for (outer, inner) in [(Plain, Isolated), (Isolated, Plain), (Plain, Plain)]:
    let nested = group([second(7, bmMultiply)], entry = inner, alpha = 8)
    check("nested", @Grounds & group([first(6), nested], entry = outer, alpha = 9))

block oddValues:
  # What `/BM` holds, set after `/BM /Multiply`.
  const
    Normal = "e5cc1a e5cc1a e5cc1a e5cc1a"
    Multiplied = "b85205 b85205 2e7a12 2e7a12"
  for (value, want) in [
    ("[/Screen/Multiply]", "fae047 fae047 ebebba ebebba"),
    ("[/Foo/Multiply]", Multiplied),
    ("[/Foo/Bar]", Normal),
    ("[]", Normal),
    ("[5/Multiply]", Normal),
    ("/Foo", Normal),
    ("/Compatible", Normal),
    ("5", Multiplied),
    ("null", Multiplied),
  ]:
    let part = item("/bmMultiply gs /Odd gs " & Everywhere, InkA)
    check(value, @Grounds & part, want, states = &"/Odd<</BM {value}>>")

block pageGroup:
  # A picture starts transparent, whatever group the page says it is.
  for entry in [
    "", "/Group<</S/Transparency/CS/DeviceRGB>>", "/Group<</S/Transparency/I true>>"
  ]:
    var source = open(@Grounds & first(5) & second(5), pageGroup = entry)
    doAssert source.notes == 0
    doAssert source.paint().rgba.spots.near("d99926 936686 6c73a6 4066cc", 1), entry

const
  Line = "0.6 w 5 9 m 93 71 l 20 95 l S" # A quarter of a pixel wide.
  Letter = "BT /T 40 Tf 15 30 Td (B) Tj ET"
  Text = "BT /T 40 Tf 15 30 Td (AB) Tj ET"
  Image = "q 60 0 0 50 17 23 cm /Image Do Q"
  Masked = "q 60 0 0 50 17 23 cm /Masked Do Q"

block everyKind:
  # Each kind of item in each mode, over areas and over a bare page. There the colour is the
  # plain one, to the byte.
  const Slanted = "50 5 m 95 50 l 50 95 l 5 50 l h W n"
  for mode in BlendMode:
    for view in [Upright, Turned]:
      for clip in ["", "13.3 21.7 60 41 re W n", Slanted]:
        proc parts(blend: BlendMode): seq[PagePart] =
          for ops in [Everywhere, Line, Letter, Image]:
            result.add item(ops, InkA, 7, clip, isPath = ops != Image, blend = blend)
          result.add group([first(5), second()], 6, clip, blend = blend)

        for i, part in parts(mode):
          doAssert paint([part], view) == paint([parts(bmNormal)[i]], view),
            &"{mode} on a bare page"
          if mode in [bmMultiply, bmSoftLight, bmHue]:
            let page = @Grounds & part
            doAssert paint(page, view).distance(composited(page, view)) <= 0.51,
              &"{mode} {part}"

block imageWithItsOwnMask:
  # Each pixel is as opaque as the mask leaves it, times the opacity.
  for (alpha, mode) in [(10, bmMultiply), (6, bmDifference), (6, bmColorDodge)]:
    let
      image = paint([item(Masked)]).sums
      below = paint(Grounds)
      part = item(Masked, alpha = alpha, isPath = false, blend = mode)
      rgba = paint(@Grounds & part)
      level = round(alpha / 10 * 255) / 255
    var seen: set[byte] = {}
    for x in 0 ..< image.len:
      let
        under = below.toOpenArray(4 * x, 4 * x + 3).whole
        want = under.step(under, image[x], level, mode)
      seen.incl byte(round(255 * image[x][3]))
      for i in 0 .. 3:
        doAssert abs(rgba[4 * x + i].float64 - 255 * want[i]) <= 0.51
    doAssert seen.card > 3, "the mask has soft edges"

block lettersOverlap:
  # Each letter blends with the one before it.
  let
    together = item("-20 Tc " & Text, InkA, 7, blend = bmMultiply)
    apart = ["(A) Tj", "4 0 Td (B) Tj"]
  var single: seq[PagePart] = @[]
  for letter in apart:
    single.add item(&"BT /T 40 Tf 15 30 Td {letter} ET", InkA, 7, blend = bmMultiply)
  doAssert paint(@Grounds & together) == paint(@Grounds & single)
  doAssert paint(@Grounds & together) != paint(@Grounds & single[0])

block transparent:
  # At opacity 0 nothing changes, whatever the mode.
  for mode in BlendMode:
    for ops in [Everywhere, Line, Text, Image]:
      doAssert paint(@Grounds & item(ops, InkB, 0, blend = mode)) == paint(Grounds)

# Work and memory

proc canvas(parts: openArray[PagePart], limit = NoLimit): Canvas =
  var source = open(parts)
  result = source.paint(maxLayerBytes = limit).canvas

block work:
  # No item gets a layer, and only the pixels that it covers are mixed.
  let line = item("2 w 5 9 m 93 90 l S", InkB, blend = bmMultiply)
  var drawn = canvas(@Grounds & line)
  doAssert drawn.layers.opened == 0
  doAssert drawn.layers.mixer.mixed in 36 .. 4 * 36, $drawn.layers.mixer.mixed
  drawn = canvas(@Grounds & item(Text, InkB, blend = bmMultiply))
  doAssert drawn.layers.opened == 0 and drawn.layers.mixer.mixed in 40 .. 200,
    $drawn.layers.mixer.mixed
  # The image takes 24 by 21 pixels, and what has no opacity none.
  drawn = canvas(@Grounds & item(Image, blend = bmMultiply))
  doAssert drawn.layers.mixer.mixed == 25 * 21, $drawn.layers.mixer.mixed
  doAssert canvas([item(Everywhere, alpha = 0, blend = bmHue)]).layers.mixer.mixed == 0
  doAssert canvas(Grounds).layers.mixer.mixed == 0

block layersOpened:
  # What lies behind a group is kept only where something in it blends with that. An opaque
  # group is painted straight unless its blending has to stay within it.
  const Area = 4 * 32 * 32 # Of both areas and a pixel or two around.
  proc look(part: PagePart): (int, bool) =
    let c = canvas(@Grounds & part)
    (c.layers.opened, c.layers.room > Area + Area div 2)

  let
    plain = [first(), second()]
    blended = [first(), second(blend = bmMultiply)]
  doAssert look(group(plain, 5)) == (1, false)
  doAssert look(group(blended, 5)) == (1, true)
  doAssert look(group(blended, 5, entry = Isolated)) == (1, false)
  doAssert look(group(blended, entry = Isolated)) == (1, false)
  doAssert look(group(plain, entry = Isolated)) == (0, false)
  doAssert look(group(plain, blend = bmMultiply)) == (1, false)

block halves:
  # The limit counts what is kept from behind the groups, too.
  let
    inner = group([first(5, blend = bmScreen), second(8, bmHue)], 7)
    parts = @Grounds & group([second(6, bmMultiply), inner], 8)
    whole = canvas(parts)
  var source = open(parts)
  let rgba = source.paint().rgba
  doAssert whole.layers.opened == 2
  for limit in [whole.layers.room - 1, whole.layers.room div 3, 100, 0]:
    let (parted, same) = source.paint(maxLayerBytes = limit)
    doAssert parted.layers.opened > 2 and same == rgba
    doAssert parted.layers.room <= max(limit, 16), "within the limit"

block roomIsUsedAgain:
  # A group that keeps less from behind it than the one before, and one that keeps nothing.
  let
    large = group([first(5, blend = bmMultiply), second(5)], 7)
    small = group([item("20 20 9 9 re f", InkB, blend = bmScreen)], 7)
    alone = group([first(5), second(5, bmHue)], 7, entry = Isolated)
    parts = @Grounds & large & small & alone & group([large, small, alone], 5) & small
  doAssert paint(parts).distance(composited(parts)) <= 0.51
  # Room that is too small is made anew, exactly as large as needed.
  var
    c = initCoverage(16, 16, IdentityMatrix)
    layers = initLayers(c)
  for width in [10, 11]:
    layers.open(c, PixelBox(right: width, bottom: 10), seesBehind = true)
    layers.lay(c, 1)
    doAssert layers.room == 2 * 4 * width * 10

block contracts:
  # The loops run without checks, so what does not fit is refused before.
  var
    mixer = Mixer(mode: bmMultiply)
    layer = newSeq[byte](4 * 8)
  let
    source = newSeq[byte](4 * 4)
    levels = newSeq[uint32](4)
  mixer.mix(layer, 4, source, levels)
  for first in [-1, 5]:
    doAssertRaises AssertionDefect:
      mixer.mix(layer, first, source, levels)
    doAssertRaises AssertionDefect:
      mixer.mix(layer, first, [0'u8, 0, 0], levels)
  doAssertRaises AssertionDefect:
    mixer.mix(layer, 0, source, [1'u32, 1, 1])
  mixer.behind = newSeq[byte](4 * 7)
  doAssertRaises AssertionDefect:
    mixer.mix(layer, 0, source, levels)
  var three = [0'u32, 0, 0]
  doAssertRaises AssertionDefect:
    three.setBackdrop(levels, levels)
  doAssertRaises AssertionDefect:
    three.setBackdrop(three, levels)
  var
    c = initCoverage(8, 8, IdentityMatrix)
    layers = initLayers(c)
  doAssertRaises AssertionDefect: # Wider than the picture that lies behind it.
    layers.open(c, PixelBox(right: 9, bottom: 1), seesBehind = true)

block randomPages:
  # Tiles and halves are equal to the whole. A byte can differ from the slow compositor where
  # a sum lies halfway between two, and where the library paints a group straight, and so
  # rounds less often.
  const Modes = block:
    var modes: seq[BlendMode] = @[]
    for mode in bmMultiply .. bmLuminosity:
      modes.add mode
    modes
  var
    r = initRand(17)
    blending, layers, off, bytes = 0
    worst = 0.0
  for i in 1 .. 1000:
    let
      view = if i mod 4 == 0: Turned else: Upright
      parts =
        r.randomParts(r.rand(1 .. 3), 2, Modes) &
        group(r.randomParts(2, 1, Modes), alpha = 6, blend = r.sample(Modes))
    var source = open(parts)
    let (whole, rgba) = source.paint(view)
    doAssert whole.skipped[dkFill] == 0 and whole.skipped[dkGroupBegin] == 0
    for item in source.list.items:
      blending += ord(item.blend != bmNormal)
    layers += whole.layers.opened
    doAssert source.paint(view, r.rand(40 .. 8000)).rgba == rgba, "halves, page " & $i
    source.checkTiles(rgba, view, 23)
    let want = composited(parts, view)
    bytes += rgba.len
    for x, value in rgba:
      let distance = abs(value.float64 - 255 * want[x div 4][x mod 4])
      off += ord(distance > 0.51)
      worst = max(worst, distance)
  when defined(measure):
    echo "worst ",
      worst, ", off ", off, " of ", bytes, ", blending ", blending, ", layers ", layers
  doAssert blending > 1000 and layers > 800
  doAssert worst <= 2.01 and off <= bytes div 1000,
    &"{off} of {bytes} bytes are off, by up to {worst}"
