## Groups in the picture of a page. Without layers each group was counted as skipped, and
## `rows` failed at its first one.
##
## Each of these was removed or changed alone, and the block named here failed:
## rows: a layer for an opaque group under a clip that cuts pixels, the clip chosen again at
## the end of a group, the place of an item cut to its layer, the note of what an item or a
## layer touched, more room for a larger layer, a group without opacity cut to nothing
## layersOpened: no layer for one that is opaque, has no opacity or no pixels, and the page
## as a clip in a turned view
## straight: the place of what follows a group that is painted straight
## clipKeptForThePicture: a clip worked out for the layer in which it is first met
## touchedOnly, manyGroups: all of a layer laid down, not what was touched
## roomIsClean: a layer that is not cleared when it was laid down
## halves: the limit on the bytes of layers, `skipped` begun anew for each part, and a part
## of one pixel, which has no halves
## contracts: each `doAssert` of layers.nim, and that of an item beside its layer
## knockoutRows: the shape that an item takes away instead of its opacity, what lies behind
## the group alone as its backdrop, what is covered without opacity, a layer for such a group
## thingsInKnockout: a layer for each group right in one, also one without opacity, the shape
## of a layer kept, handed on and given back to the one below, and no item painted as usual on
## a layer that keeps it
## opacityIsShape: the flag of an item and of a group, and the square of an image
## keyInKnockout: the mark of the reader that an alpha is a shape, also for a soft mask, that
## shape for each row anew, its clip, and the shape of the image without its opacity
## areaAndOutline: a group for an area that can be seen through
## layersOfKnockout: opaque items painted as usual, and no layer for a group whose shape is
## its opacity of 0
## halvesOfKnockout: the bytes of a shape in the limit, where few groups are looked at, too,
## and only for groups within one that knocks out
## contracts: the lengths of shapes, and `room` with that of an open layer
## randomKnockout: a shape that is not cleared when its layer was laid down, and shapes given
## where the opacity is one
## randomPages: an image cut to its layer, with and without a mask, and the note of what it
## touched
import std/[assertions, importutils, math, random, strformat, strutils]
import nimPDFio/[geometry, reader]
import nimPDFio/doc/pages
import nimPDFio/draw/[build, interpret, list]
import nimPDFio/picture/[blending, coverage, layers]
import nimPDFio/picture/picture {.all.}
import ./fuzz/fdrawpage
import ./makegrouppage

privateAccess(Canvas)

# The slow compositor

func lay(below: var Sums, above: Sums, opacity: float64, clip: Sums) =
  for i in 0 ..< below.len:
    let
      level = opacity * clip[i][3]
      rest = 1 - above[i][3] * level
    for k in 0 .. 3:
      below[i][k] = above[i][k] * level + below[i][k] * rest

proc isBeside(part: PagePart, clip: string): bool =
  ## Whether a path or text lies wholly beside the rectangle around a clip. It is not
  ## painted then, though the two may share a pixel that the clip shows whole.
  open([item(part.ops, clip = clip)]).list.items[0].box.isEmpty

proc composite(
    below: var Sums, part: PagePart, around, layers: string, view: PictureView
) =
  ## Lays a part over `below` by the formula of the standard, in float64. What each path,
  ## text, image or clip covers alone is taken from the library. `around` clips what stands
  ## around the part and has no layer of its own, `layers` the layers around that.
  let clip = around & part.clip & " "
  var all = newSeq[array[4, float64]](below.len)
  for pixel in all.mitems:
    pixel = [1.0, 1, 1, 1]
  if not part.isForm and part.isBeside(layers & clip):
    discard
  elif not part.isForm:
    var alone = part
    alone.clip = clip
    if part.isPath:
      # Its coverage, in the colour of the list and with the opacity that no byte rounds.
      alone.alpha = 10
      all = paint([alone], view).sums
      var ink = [0.0, 0, 0, 1]
      for i in 0 .. 2:
        ink[i] = round(255 * part.ink[i]) / 255
      var full = newSeq[array[4, float64]](below.len)
      for pixel in full.mitems:
        pixel = ink
      below.lay(full, part.alpha / 10, all)
    else:
      below.lay(paint([alone], view).sums, 1, all)
  elif part.isGroup and (part.alpha < 10 or part.group == Isolated):
    var layer = newSeq[array[4, float64]](below.len)
    for child in part.parts:
      layer.composite(child, "", layers & clip, view)
    if clip.strip != "":
      all = paint([item("-9 -9 200 200 re f", clip = clip)], view).sums
    below.lay(layer, part.alpha / 10, all)
  else:
    for child in part.parts:
      var each = child
      if not part.isGroup:
        # A form that is no group hands on its opacity, which `gs` in it replaces.
        each.alpha = min(each.alpha, part.alpha)
      below.composite(each, clip, layers, view)

proc unrounded(parts: openArray[PagePart], view = Upright): Sums =
  result = newSeq[array[4, float64]](view.width * view.height)
  for part in parts:
    result.composite(part, "", "", view)

# The rows of the measured table

proc row(name: string, part: PagePart, want = "", notes = 0) =
  ## Checks a group over the two grounds, also against the formula of the table when `want`
  ## has it.
  let parts = @Grounds & part
  var source = open(parts)
  let (canvas, rgba) = source.paint()
  doAssert canvas.skipped == default(Canvas).skipped, name
  doAssert source.notes == notes, name & " told " & $source.notes
  let off = rgba.distance(unrounded(parts))
  doAssert off <= 1, &"{name} is {off} off the formula"
  if want != "":
    doAssert rgba.spots.near(want, 1), name & " gave " & rgba.spots
  source.checkTiles(rgba, Upright)

block rows:
  const
    A = first(5)
    B = second(5)
    AsForm = "d99926 936686 6c73a6 4066cc"
    AtHalf = "d2802d af665c 5086ac 3980bf"
    Bare = "cc6633 cc6633 3399b2 3399b2"
  row("g-none1", group([A, B], entry = ""), AsForm)
  row("g-none-outer", group([first(5), second(5)], entry = "", alpha = 5), AsForm)
  row("g-I0K0-ca1", group([A, B]), AsForm)
  row("g-I0K0-ca0.5", group([A, B], alpha = 5), AtHalf)
  row("g-I1K0-ca1", group([A, B], entry = Isolated), AsForm)
  row("g-I1K0-ca0.5", group([A, B], alpha = 5, entry = Isolated), AtHalf)
  row(
    "g-nest",
    group([A, group([A, B], alpha = 5)], alpha = 5),
    "d4862b c27644 5d9797 368cb9",
  )
  row(
    "g-nest-IinN", group([A, group([A, B], alpha = 7, entry = Isolated), B], alpha = 3)
  )
  row(
    "g-nest-NinI", group([A, group([A, B], alpha = 7), B], alpha = 3, entry = Isolated)
  )
  row("g-empty", group([], alpha = 5), Bare)
  row("g-ca0", group([A, B], alpha = 0), Bare)
  for (odd, entry) in [
    ("o-noS", "/Group<</I true>>"),
    ("o-badS", "/Group<</S/Foo>>"),
    ("o-num", "/Group 7"),
    ("o-name", "/Group/Transparency"),
    ("o-dead", "/Group 999 0 R"),
  ]:
    row(odd, group([A, B], entry = entry), AsForm, notes = 1)
  # Each clip around the group, in it, both, and one that lets nothing through.
  for alpha in [5, 10]:
    for entry in [Plain, Isolated]:
      for clip in [
        "13.3 21.7 60 41 re W n", "50 5 m 95 50 l 50 95 l 5 50 l h W n",
        "20 20 m 80 30 l 40 90 l h W n 5 5 m 95 50 l 5 95 l h W n", "30 30 m W n",
        "0 0 1 1 re W n",
      ]:
        let clipped = first(5, clip)
        row("g-clip-around", group([A, B], alpha = alpha, clip = clip, entry = entry))
        row("g-clip-inside", group([clipped, B], alpha = alpha, entry = entry))
        row("both", group([clipped, B], alpha = alpha, clip = clip, entry = entry))
  row("no area", group([A, B], alpha = 5, clip = "20 20 0 50 re W n"))

# Groups that knock out

proc knock(
    name: string, parts: openArray[PagePart], want = "", layers = -1, most = 1.01
) =
  ## Checks a page against the compositor that rounds as the library does, and against the
  ## formula of the table when `want` has it.
  let page = @Grounds & @parts
  for view in [Upright, Turned]:
    var source = open(page)
    let (canvas, rgba) = source.paint(view)
    doAssert canvas.skipped == default(Canvas).skipped and source.notes == 0, name
    let off = rgba.distance(composited(page, view))
    doAssert off <= most, &"{name} is {off} off the formula"
    if view == Upright:
      if want != "":
        doAssert rgba.spots.near(want, 1), name & " gave " & rgba.spots
      if layers >= 0:
        doAssert canvas.layers.opened == layers, name & " took " & $canvas.layers.opened
    source.checkTiles(rgba, view)

proc knock(name: string, part: PagePart, want = "", layers = -1, most = 1.01) =
  knock(name, [part], want, layers, most)

const
  Frame = "36 w 35 -50 55 200 re"
    ## Its line lies on the first two spots and the last, outside of the area on the first.
  Everywhere = "0 0 100 100 re f"
  Yellow = [0.9, 0.8, 0.1]
  Blue = [0.3, 0.2, 0.9]

block knockoutRows:
  const
    A = first(5)
    B = second(5)
    Whole = "d99926 8c4d8c 4066cc 4066cc"
    Half = "d2802d ac5960 3980bf 3980bf"
  for entry in [Knockout, IsolatedKnockout]:
    knock("g-K1-ca1", group([A, B], entry = entry), Whole, 1)
    knock("g-K1-ca0.5", group([A, B], alpha = 5, entry = entry), Half, 1)
    # Each clip around the group, in it, and one that lets nothing through.
    for clip in [
      "13.3 21.7 60 41 re W n", "50 5 m 95 50 l 50 95 l 5 50 l h W n", "30 30 m W n"
    ]:
      knock("clip around", group([A, B], alpha = 5, clip = clip, entry = entry))
      var clipped = B
      clipped.clip = clip
      knock("clip in it", group([A, clipped], entry = entry))
    knock("empty", group([A, second(5), group([], 5)], entry = entry))
    knock(
      "an item without area",
      group([A, item(Everywhere, Blue, 5, clip = "9 9 m W n")], entry = entry),
      "d99926 d99926 8cb366 3399b2",
    )
  let blended = [first(), second(5, bmMultiply)]
  knock("g-I0K1-mul", group(blended, entry = Knockout), "e5cc1a 853d30 215caa 215caa")
  knock(
    "g-I1K1-mul",
    group(blended, entry = IsolatedKnockout),
    "e5cc1a 8c4d8c 4066cc 4066cc",
  )

block thingsInKnockout:
  # A group is one thing, also a plain one that would change nothing elsewhere.
  let inner = [first(5), second(5)]
  for entry in [Plain, Isolated]:
    knock(
      "x-KoverN2",
      group([first(5), group(inner, entry = entry)], entry = Knockout),
      "d99926 936686 6c73a6 4066cc",
      2,
    )
  for (outer, within) in [
    (Knockout, IsolatedKnockout),
    (IsolatedKnockout, Knockout),
    (Knockout, Plain),
    (Isolated, Knockout),
    (Plain, Knockout),
  ]:
    for alpha in [10, 6]:
      for blend in [bmNormal, bmMultiply]:
        knock(
          "nested",
          group(
            [
              first(7),
              group(
                [second(5, blend), group(inner, 8, entry = within)], alpha, "", within
              ),
              item("30 30 30 30 re f", [0.1, 0.9, 0.3], 4, blend = blend),
            ],
            entry = outer,
          ),
          # The library paints an opaque isolated group straight, and so rounds less often.
          most = if outer == Isolated: 2.01 else: 1.01,
        )
  # What has no opacity takes away what was there, unless its opacity is its shape.
  const
    Taken = "e5cc1a cc6633 3399b2 3399b2"
    Left = "e5cc1a e5cc1a e5cc1a 3399b2"
  for (isShape, want) in [(false, Taken), (true, Left)]:
    knock(
      "ca 0", group([first(), second(0, isShape = isShape)], entry = Knockout), want, 1
    )
    knock(
      "group at 0",
      group([first(), group([second()], 0, isShape = isShape)], entry = Knockout),
      want,
    )
  # A letter takes away the one before it.
  const
    Show = "BT /T 40 Tf 30 30 Td -20 Tc "
    Slanted = "50 5 m 95 50 l 50 95 l 5 50 l h W n"
  for clip in ["", Slanted]:
    let
      together = item(Show & "(AB) Tj ET", Blue, 5, clip, isPath = false)
      apart = [
        item("BT /T 40 Tf 30 30 Td (A) Tj ET", Blue, 5, clip),
        item("BT /T 40 Tf 34 30 Td (B) Tj ET", Blue, 5, clip),
      ]
    knock("letters", group(@[first(5)] & @apart, entry = Knockout))
    doAssert paint([group([first(5), together], entry = Knockout)]) ==
      paint([group(@[first(5)] & @apart, entry = Knockout)])
    doAssert paint([group([first(5), together], entry = Knockout)]) !=
      paint([group([first(5), together])])

block opacityIsShape:
  # The rows ais*-ca, ais1-plain and, with the mask of an image, ais*-img.
  for (entry, isShape, want) in [
    (Isolated, false, "e5cc1a 998080 998080 4066cc"),
    (Isolated, true, "e5cc1a 998080 998080 4066cc"),
    (IsolatedKnockout, false, "e5cc1a 8c4d8c 4066cc 4066cc"),
    (IsolatedKnockout, true, "e5cc1a 998080 998080 4066cc"),
  ]:
    let parts = [first(), second(5, isShape = isShape)]
    knock("ais-ca", group(parts, entry = entry), want)
    # The same for a group, whose content starts anew.
    let inner = group([second()], 5, isShape = isShape)
    knock("ais of a group", group([first(), inner], entry = entry), want)
    knock(
      "ais outside",
      group(
        [first(), group([second(5), second(5)], isShape = isShape, entry = Knockout)],
        entry = IsolatedKnockout,
      ),
      "e5cc1a 8c4d8c 4066cc 4066cc",
    )
  knock(
    "ais1-plain",
    [item(first().ops, Yellow, 5, isShape = true), second(5, isShape = true)],
    "d99926 936686 6c73a6 4066cc",
  )
  for alpha in [10, 5]:
    for clip in ["", "50 5 m 95 50 l 50 95 l 5 50 l h W n"]:
      proc image(isShape: bool): PagePart =
        item(
          "60 0 0 60 20 20 cm /Masked Do", Yellow, alpha, clip, false, isShape = isShape
        )

      let
        below = item(Everywhere, Yellow)
        plain = paint(@Grounds & below & image(true))
        square = paint([item("20 20 60 60 re f", clip = clip)]).sums
        bare = paint(@Grounds & image(true)).sums
        ground = paint(Grounds).sums
      var want = paint(@Grounds & below).sums
      for x, pixel in want.mpairs: # It knocks out by its square.
        for i in 0 .. 3:
          pixel[i] =
            bare[x][i] - (1 - square[x][3]) * ground[x][i] +
            (1 - square[x][3]) * pixel[i]
      for entry in [Knockout, IsolatedKnockout]:
        doAssert paint(@Grounds & group([below, image(false)], entry = entry)).distance(
          want
        ) <= 1.01, "ais0-K1-img"
        doAssert paint(@Grounds & group([below, image(true)], entry = entry)).distance(
          plain.sums
        ) <= 1.01, "ais1-K1-img"
      doAssert plain.distance(want) > 50

block keyInKnockout:
  # An image is not there where its colour key hides it, so what lies below stays. Its soft
  # mask, also beside a key, leaves it a square.
  proc middles(name, entry: string): string =
    ## Of the four pixels of an image over blue on red, the second one hidden by a key.
    let rgba = paint(
      [
        item(Everywhere, [0.8, 0.1, 0.1]),
        group(
          [item(Everywhere, Blue), item("100 0 0 100 0 0 cm /" & name & " Do")],
          entry = entry,
        ),
      ]
    )
    for (x, y) in [(10, 10), (30, 10), (10, 30), (30, 30)]:
      let at = 4 * (y * Size + x)
      result.add rgba[at].toHex & rgba[at + 1].toHex & rgba[at + 2].toHex & " "

  for entry in [Plain, Isolated, Knockout, IsolatedKnockout]:
    doAssert middles("Keyed", entry) == "FF2010 4D33E6 2030F0 F0F010 ", entry
  # The mask is 0 at the left, and there the ground of red shows, not the blue.
  doAssert middles("Both", Knockout)[0 .. 5] == "CC1A1A"
  doAssert middles("Both", Plain)[0 .. 5] == "4D33E6"

  var pages = 0
  for name in ["Image", "Keyed", "Dotted", "Masked", "Fitted", "Both"]:
    for place in [
      "60 0 0 60 20 20", # Upright, mirrored, turned by a quarter, and small.
      "-61.3 0 0 47 83.1 21.7", "0 60 -60 0 80 20", "11 0 0 13 41.3 38.9"
    ]:
      for clip in ["", "50 5 m 95 50 l 50 95 l 5 50 l h W n", "33.3 21.7 30 41 re W n"]:
        for alpha in [10, 5, 0]:
          for isShape in [false, true]:
            for isNested in [false, true]:
              let
                blend = if pages mod 3 == 0: bmMultiply else: bmNormal
                image = item(
                  &"{place} cm /{name} Do",
                  alpha = alpha,
                  clip = clip,
                  isPath = false,
                  blend = blend,
                  isShape = isShape,
                )
                part =
                  if isNested:
                    group([second(), group([image], 8)], entry = IsolatedKnockout)
                  else:
                    group([first(7), image], entry = Knockout)
                page = @Grounds & part
              var source = open(page)
              let (canvas, rgba) = source.paint()
              doAssert canvas.skipped == default(Canvas).skipped
              let off = rgba.distance(composited(page))
              doAssert off <= 1.01, &"{name} {place} {clip} {alpha} {isShape}: {off}"
              if pages mod 7 == 0:
                source.checkTiles(rgba, Upright)
              inc pages

block areaAndOutline:
  # The rows b-* and a-CA*.
  const Both = "8c4d8c 8c4d8c 8cb366 4066cc"
  proc both(alpha = 10, line = -1, blend = bmNormal, clip = ""): PagePart =
    both(Frame, Yellow, Blue, alpha, clip, blend, line)

  knock("b-plain", both(5), Both, 1)
  knock("b-group", group([both(5)], entry = Isolated), Both)
  knock("b-group-outer", group([both()], 5), Both, 1)
  knock("a-CA 1.5", both(5, 10), "4d33e5 4d33e5 8cb366 4d33e5", 1)
  knock("ca 1", both(10, 5), "8c4d8c 8c4d8c e5cc1a 4066cc", 1)
  knock("a-CA -.5", both(5, 0), "cc6633 d99926 8cb366 8cb366", 0)
  knock("ca 0", both(0, 5), "8c4d8c 8c4d8c 3399b2 4066cc", 1)
  knock("opaque", both(), "4d33e5 4d33e5 e5cc1a 4d33e5", 0)
  for blend in [bmMultiply, bmHue, bmDifference]:
    for alpha in [10, 5]:
      knock("blended", both(alpha, blend = blend), layers = 1)
      for entry in [Plain, Isolated, Knockout]:
        knock("in a group", group([first(5), both(alpha, 7, blend)], 8, entry = entry))
  # A square in a square is a hole by the even-odd rule only, and `b` closes it.
  const Squares =
    "9 w 20 20 m 80 20 l 80 80 l 20 80 l h 35 35 m 65 35 l 65 65 l 35 65 l "
  for (operator, same) in [("B*", ""), ("b", "h B"), ("b*", "")]:
    var source = open([item(Squares & operator, Yellow, 5)])
    let (canvas, rgba) = source.paint()
    doAssert canvas.layers.opened == 1 and canvas.skipped == default(Canvas).skipped
    if same != "":
      doAssert rgba == paint([item(Squares & same, Yellow, 5)]), operator
    let middle = rgba[4 * (Size div 2 * Size + Size div 2) + 3]
    doAssert middle == (if '*' in operator: 0'u8 else: 128), operator
  knock("clipped", both(5, clip = "50 5 m 95 50 l 50 95 l 5 50 l h W n"))
  knock("no area", both(5, clip = "30 30 m W n"), "cc6633 cc6633 3399b2 3399b2", 0)
  # Text stays: its outline lies over its fill.
  let text = item("9 w BT /T 60 Tf 20 20 Td 2 Tr (A) Tj ET", Yellow, 5)
  doAssert open([text]).list.groups.len == 0

# Which groups get a layer

proc opened(parts: openArray[PagePart], view = Upright): int =
  var source = open(parts)
  result = source.paint(view).canvas.layers.opened

block layersOpened:
  const Slanted = "50 5 m 95 50 l 50 95 l 5 50 l h W n"
  let parts = [first(5), second(5)]
  doAssert opened([group(parts, alpha = 5)]) == 1
  doAssert opened([group([group(parts, alpha = 5)], alpha = 5)]) == 2
  # An opaque one is painted straight, also under a rectangle, but not under another clip.
  for clip in ["", "13.3 21.7 60 41 re W n"]:
    doAssert opened([group(parts, clip = clip, entry = Isolated)]) == 0
  doAssert opened([group(parts, clip = Slanted, entry = Isolated)]) == 1
  # In a turned view a rectangle cuts pixels, except for the page itself.
  doAssert opened([group(parts, entry = Isolated)], Turned) == 0
  doAssert opened([group(parts, clip = "0 0 100 100 re W n", entry = Isolated)], Turned) ==
    0
  doAssert opened([group(parts, clip = "20 20 60 60 re W n", entry = Isolated)], Turned) ==
    1
  # What cannot show needs none: no opacity, no area, beside the picture, also within.
  doAssert opened([group([group(parts, alpha = 5)], alpha = 0)]) == 0
  doAssert opened([group(parts, alpha = 5, clip = "30 30 m W n")]) == 0
  doAssert opened([group([], alpha = 5)]) == 0
  var beside = Upright
  beside.toPixels[4] += 200
  doAssert opened([group(parts, alpha = 5)], beside) == 0

block layersOfKnockout:
  # What knocks out gets one layer, whatever it holds, and one more for each group right in
  # it. A group further in is painted straight, as elsewhere. Without area there is none.
  let parts = [first(5), second(5)]
  proc knocking(parts: openArray[PagePart], clip = ""): PagePart =
    group(parts, clip = clip, entry = Knockout)

  doAssert opened([knocking(parts)]) == 1
  doAssert opened([knocking([group(parts), group(parts, entry = Isolated)])]) == 3
  doAssert opened([knocking([group([group(parts, entry = Isolated)])])]) == 2
  doAssert opened([knocking([])]) == 0
  doAssert opened([knocking(parts, "30 30 m W n")]) == 0
  # A group without opacity needs a layer for its shape there, and not after it.
  let unseen = group(parts, alpha = 0)
  doAssert opened([knocking([unseen]), unseen]) == 2
  doAssert opened([knocking([group(parts, alpha = 0, isShape = true)])]) == 1
  # Opaque items, and those whose opacity is their shape, are painted as they always are.
  proc mixed(part: PagePart, within = Knockout): int =
    var source = open([group([part], entry = within)])
    source.paint.canvas.layers.mixer.mixed

  for part in [second(), second(5, isShape = true), second(blend = bmMultiply)]:
    doAssert mixed(part, IsolatedKnockout) == 0
  for part in [second(5), second(0)]:
    doAssert mixed(part) == 20 * 32, $mixed(part)
  doAssert mixed(item("50 0 0 40 20 20 cm /Image Do", isPath = false)) == 0
  doAssert mixed(item("50 0 0 40 20 20 cm /Image Do", isPath = false, alpha = 5)) > 0
  doAssert mixed(second(0, isShape = true)) == 0

block straight:
  # A group painted straight leaves the bytes that its parts leave, cut by its rectangle,
  # though their frames reach past that.
  const Clip = "13.3 21.7 60 41 re W n"
  let parts = [first(5), second(5), item("4 w 0 0 m 99 90 l S", alpha = 7)]
  for view in [Upright, Turned]:
    var clip = Clip
    if view == Turned:
      clip = "0 0 100 100 re W n"
    let after = second(3)
    doAssert paint([group(parts, clip = clip, entry = Isolated), after], view) ==
      paint([group(parts, clip = clip, entry = ""), after], view)

block pageEdge:
  # The edge of the page, which a turned view cuts pixels at, counts once.
  let
    parts = [
      item("-9 -9 200 200 re f", [0.9, 0.9, 0.9]),
      item("-9 -9 200 200 re f", [1.0, 0, 0], 5),
    ]
    view =
      PictureView(toPixels: [0.3, 0.1, 0.1, -0.3, 3, 31], width: Size, height: Size)
    plain = [group(parts, alpha = 5)]
    clipped = [group(parts, alpha = 5, clip = "0 0 100 100 re W n")]
  doAssert paint(plain, view) == paint(clipped, view)
  doAssert paint(plain, view).distance(unrounded(plain, view)) <= 1

# Work and memory

func box(x0, y0, x1, y1: float32): Box =
  Box(x0: x0, y0: y0, x1: x1, y1: y1)

proc fill(
    b: var DrawBuilder, points: openArray[Point], clip = WholePage, vis = Always
) =
  b.moveTo(points[0])
  for i in 1 ..< points.len:
    b.lineTo(points[i])
  b.closePath()
  b.addItem(
    DrawItem(
      kind: dkFill,
      data: b.endPath().int32,
      paint: b.addPaint(Paint(rgb: [200'u8, 60, 20])),
      alpha: 0.6,
      clip: clip,
      vis: vis,
    )
  )

proc fill(b: var DrawBuilder, area: Box, clip = WholePage, vis = Always) =
  b.fill(
    [
      Point(x: area.x0, y: area.y0),
      Point(x: area.x1, y: area.y0),
      Point(x: area.x1, y: area.y1),
      Point(x: area.x0, y: area.y1),
    ],
    clip,
    vis,
  )

const
  Page = Box(x0: 0, y0: 0, x1: Size, y1: Size)
  Direct = PictureView(toPixels: IdentityMatrix, width: Size, height: Size)

proc canvas(list: DrawList, on: openArray[bool] = [], limit = NoLimit): Canvas =
  paintCanvas(list, PageImages(), list.shown(on), Direct, limit)

block hiddenGroup:
  # A group of a layer that is off, in one that shows, and the same the other way round.
  proc drawn(inner, outer: bool): DrawList =
    var b = initDrawBuilder(Page)
    let layer = b.addRule(voLayer, layer = LayerId(0))
    discard b.beginGroup(alpha = 0.5, vis = if outer: layer else: Always)
    b.fill(box(2, 2, 20, 20))
    discard b.beginGroup(alpha = 0.5, vis = if inner: layer else: Always)
    b.fill(box(10, 10, 30, 30))
    b.endGroup()
    b.endGroup()
    b.fill(box(15, 5, 25, 35))
    b.finish()

  proc pixels(list: DrawList, on: bool): seq[byte] =
    var c = list.canvas([on])
    doAssert c.skipped == default(Canvas).skipped
    result = c.layers.take

  var without = initDrawBuilder(Page)
  discard without.beginGroup(alpha = 0.5)
  without.fill(box(2, 2, 20, 20))
  without.endGroup()
  without.fill(box(15, 5, 25, 35))
  doAssert drawn(true, false).pixels(false) == without.finish().pixels(true)
  var alone = initDrawBuilder(Page)
  alone.fill(box(15, 5, 25, 35))
  doAssert drawn(false, true).pixels(false) == alone.finish().pixels(true)
  doAssert drawn(true, false).pixels(true) == drawn(false, true).pixels(true)

block clipKeptForThePicture:
  # A clip met first in a small layer is worked out for all of the picture, as another one
  # of the same shape is that is met outside.
  proc drawn(sameClip: bool): seq[byte] =
    var b = initDrawBuilder(Page)
    var clips: array[2, ClipId]
    for clip in clips.mitems:
      b.moveTo(Point(x: 20, y: 1))
      b.lineTo(Point(x: 39, y: 20))
      b.lineTo(Point(x: 20, y: 39))
      b.lineTo(Point(x: 1, y: 20))
      clip = b.addPathClip(WholePage, b.endPath())
    discard b.beginGroup(alpha = 0.5)
    b.fill(box(15, 15, 18, 18), clips[0])
    b.endGroup()
    b.fill(Page, clips[if sameClip: 0 else: 1])
    var c = b.finish().canvas
    result = c.layers.take

  doAssert drawn(true) == drawn(false)

block touchedOnly:
  # A curve whose control points lie far from it, in a group as large as they reach. What
  # is laid down is what the curve touches, and the room is clean for the next group.
  var b = initDrawBuilder(Page)
  for i in 1 .. 2:
    discard b.beginGroup(alpha = 0.5)
    b.moveTo(Point(x: 5, y: 5))
    b.cubicTo(Point(x: 5, y: 39), Point(x: 35, y: -30), Point(x: 35, y: 5))
    b.closePath()
    b.addItem(
      DrawItem(kind: dkFill, data: b.endPath().int32, paint: b.addPaint(Paint()))
    )
    b.endGroup()
  let c = b.finish().canvas
  doAssert c.layers.opened == 2
  doAssert c.layers.laid in 1 .. 2 * 34 * 20, $c.layers.laid

block roomIsClean:
  # The second group is smaller, so its rows lie elsewhere in the room of the first.
  proc drawn(first: bool): seq[byte] =
    var b = initDrawBuilder(Page)
    if first:
      discard b.beginGroup(alpha = 0.001)
      b.fill(Page)
      b.endGroup()
    discard b.beginGroup(alpha = 0.5)
    b.fill([Point(x: 5, y: 5), Point(x: 15, y: 5), Point(x: 5, y: 30)])
    b.endGroup()
    var c = b.finish().canvas
    c.layers.take

  doAssert drawn(true) == drawn(false)

block manyGroups:
  # As many as a page of 700 KB asks for, of one line each.
  const Count = 100_000
  var source = open([group([item("0 w 10 20 m 15 22 l S")], alpha = 5)])
  let page = pageFile(
    ["/A gs " & "/F Do ".repeat(Count)],
    "<</ExtGState<</A<</ca 0.5>>>>/XObject<</F 8 0 R>>>>",
    [stream("/Subtype/Form/BBox[0 0 100 100]" & Plain, "10 20 m 15 22 l S")],
  )
  source.reader = openPdf(page)
  source.list =
    source.reader.drawList(source.reader.page(source.reader.readPages, 0)).list
  let c = source.paint().canvas
  doAssert c.layers.opened == Count
  doAssert c.layers.laid <= Count * 8 * 8, "each costs its own pixels alone"

block manyThingsKnockOut:
  # Each costs what it covers, also in groups as large as the page and inside of others.
  const Count = 20_000
  proc page(content, group: string): Source =
    result = open([first()])
    let file = pageFile(
      [content],
      "<</ExtGState<</A<</ca .5/CA .5>>>>/XObject<</F 8 0 R>>>>",
      [stream("/Subtype/Form/BBox[0 0 100 100]" & group, "/A gs 10 20 m 15 22 l S")],
    )
    result.reader = openPdf(file)
    result.list =
      result.reader.drawList(result.reader.page(result.reader.readPages, 0)).list

  var source = page("/A gs " & "/F Do ".repeat(Count), Knockout)
  var layers = source.paint().canvas.layers
  doAssert layers.opened == Count and layers.laid <= Count * 8 * 8
  doAssert layers.mixer.mixed <= Count * 8 * 8
  source = page("/A gs " & "10 20 m 15 22 l 15 30 l B ".repeat(Count), "")
  layers = source.paint().canvas.layers
  doAssert layers.opened == Count and layers.laid <= Count * 8 * 9
  # One path of many parts is one group.
  source = page("/A gs " & "10 20 5 5 re ".repeat(100_000) & "B", "")
  layers = source.paint().canvas.layers
  doAssert layers.opened == 1 and layers.laid <= 8 * 8

block deep:
  # Sixty in one another, each with an area of its own. Every layer is rounded to a byte, and
  # that of a depth counts by the opacities around it: at most 1/2 / (1 - 0.7) in all.
  var
    part = group([first()], alpha = 7)
    parts = @Grounds
  for i in 1 ..< 60:
    let area = item(&"{i} {i} 60 30 re f", [(i mod 10) / 10, 0.5, 0.1], 1 + i mod 10)
    part = group([area, part], alpha = 7)
  parts.add part
  var source = open(parts)
  let (canvas, rgba) = source.paint()
  doAssert canvas.layers.opened == 60
  let off = rgba.distance(unrounded(parts))
  doAssert off <= 2, $off
  source.checkTiles(rgba, Upright)

block deepKnockout:
  # Sixty in one another, in which every other one knocks out.
  var
    part = group([first(6)], alpha = 7, entry = Knockout)
    parts = @Grounds
  for i in 1 ..< 60:
    let area = item(&"{i} {i} 60 30 re f", [(i mod 10) / 10, 0.5, 0.1], 1 + i mod 10)
    part = group([area, part], alpha = 8, entry = if i mod 2 == 0: Knockout else: Plain)
  parts.add part
  var source = open(parts)
  let (canvas, rgba) = source.paint()
  doAssert canvas.layers.opened == 60
  let off = rgba.distance(composited(parts))
  doAssert off <= 1.01, $off
  source.checkTiles(rgba, Upright)

block halves:
  # As few bytes for layers as one pixel of each needs, down to none at all.
  proc drawn(width, height: int, limit: int): tuple[c: Canvas, rgba: seq[byte]] =
    var b = initDrawBuilder(box(0, 0, 200, 200))
    for i in 0 ..< 3:
      discard b.beginGroup(alpha = 0.7)
      b.fill([Point(x: float32(i)), Point(x: 150, y: 9), Point(x: 3, y: 160)])
    discard b.beginGroup(b.addClip(WholePage, ckText, Page), knockout = true)
    b.fill(Page)
    for i in 0 .. 3:
      b.endGroup()
    b.fill(Page, b.addClip(WholePage, ckText, Page))
    let
      list = b.finish()
      view = PictureView(toPixels: IdentityMatrix, width: width, height: height)
    result.c = paintCanvas(list, PageImages(), list.shown([]), view, limit)
    result.rgba = result.c.layers.take

  for (width, height) in [(Size, Size), (150, 1), (1, 150), (31, 17)]:
    let (whole, rgba) = drawn(width, height, NoLimit)
    doAssert whole.layers.opened == 3
    for limit in [12 * width * height, 4 * width * height, 200, 0]:
      let (parted, same) = drawn(width, height, limit)
      doAssert same == rgba, "halves are equal to the whole"
      doAssert parted.skipped == whole.skipped, "an item is counted once"
      doAssert parted.skipped[dkFill] == 2 and parted.skipped[dkGroupBegin] == 1
      doAssert limit == 0 or parted.layers.room <= max(limit, 12), "within the limit"
    doAssert drawn(width, height, 200).c.layers.opened > 3

  doAssert MaxLayerBytes == 256 * 1024 * 1024

block halvesOfKnockout:
  # The limit counts the shape of each layer inside of a group that knocks out, too.
  let
    over = item(Everywhere, Blue, 6, blend = bmHue)
      # All alike, so that no part needs more.
    inner = group([over, group([over], 7)], 7)
    parts = @Grounds & group([over, inner], 8, entry = Knockout) & inner
  var source = open(parts)
  let
    (whole, rgba) = source.paint()
    room = whole.layers.room
  doAssert whole.layers.opened == 5
  doAssert source.paint(maxLayerBytes = 3 * 9 * Size * Size).canvas.layers.opened == 5
  for limit in [room - 1, room div 3, 100, 0]:
    let (parted, same) = source.paint(maxLayerBytes = limit)
    doAssert parted.layers.opened > 5 and same == rgba
    doAssert parted.layers.room <= max(limit, 27), $parted.layers.room & " of " & $limit
  # Five in one another take 8 bytes a pixel and four times 9. That few are looked at, too.
  var chain = group([over], 7)
  for i in 1 .. 3:
    chain = group([over, chain], 7)
  source = open([group([over, chain], 8, entry = Knockout)])
  const Taken = (8 + 4 * 9) * Size * Size
  doAssert source.paint(maxLayerBytes = Taken).canvas.layers.opened == 5
  doAssert source.paint(maxLayerBytes = 5 * 8 * Size * Size).canvas.layers.opened > 5
  # No shape is counted for the groups that come after one that knocks out.
  let small = item("20 20 9 9 re f", Blue, 6)
  source = open([group([group([small], 7)], entry = Knockout), group([inner], 7)])
  let least = source.paint().canvas.layers.room
  doAssert source.paint(maxLayerBytes = least).canvas.layers.opened == 5

block contracts:
  # The loops run without checks, so what does not fit is refused before.
  proc start(): tuple[c: Coverage, layers: Layers] =
    result.c = initCoverage(8, 8, IdentityMatrix)
    result.layers = initLayers(result.c)

  block:
    var (c, layers) = start()
    doAssertRaises AssertionDefect: # The picture lies over nothing.
      layers.lay(c, 1)
  block:
    var (c, layers) = start()
    layers.open(c, PixelBox(left: 2, top: 2, right: 6, bottom: 6))
    doAssertRaises AssertionDefect:
      layers.lay(c, 1, newSeq[byte](15), PixelBox(right: 4, bottom: 4))
    doAssertRaises AssertionDefect:
      discard layers.take
    c.target.touch(PixelBox(left: 2, top: 2, right: 3, bottom: 6))
    doAssertRaises AssertionDefect: # It misses the last two rows.
      layers.lay(c, 1, newSeq[byte](16), PixelBox(right: 4, bottom: 4))
  block:
    var (c, layers) = start()
    layers.open(c, PixelBox(left: 2, top: 2, right: 6, bottom: 6))
    c.target.touch(PixelBox(left: 2, top: 2, right: 6, bottom: 7))
    doAssertRaises AssertionDefect: # A row that the layer does not have.
      layers.lay(c, 1)
  for area in [PixelBox(right: 6, bottom: 6), PixelBox(left: 2, right: 9, bottom: 1)]:
    var (c, layers) = start()
    layers.open(c, PixelBox(left: 2, top: 2, right: 6, bottom: 6))
    c.begin(area) # Beside the layer.
    var pixels = newSeq[byte](4 * 16)
    doAssertRaises AssertionDefect:
      c.paint(false, [0'u8, 0, 0], 1, pixels, layers.mixer)
  block:
    var (c, layers) = start()
    layers.open(c, PixelBox(right: 4, bottom: 4))
    layers.open(c, PixelBox(right: 8, bottom: 4)) # Wider than the one below.
    doAssertRaises AssertionDefect:
      layers.lay(c, 1)

  block:
    # A layer in one that knocks out has room for its shape, but what is given may be short.
    var (c, layers) = start()
    layers.open(c, PixelBox(right: 4, bottom: 4), knocksOut = true)
    layers.open(c, PixelBox(right: 4, bottom: 4))
    doAssert layers.mixer.hasShape and not layers.mixer.knocksOut
    doAssert layers.room == 2 * 4 * 16 + 16, "the shape counts while its layer is open"
    var two = newSeq[byte](8)
    layers.mixer.mix(two, 0, [0'u8, 0, 0], [1'u32, 1])
    layers.mixer.shape.setLen(15)
    doAssertRaises AssertionDefect:
      layers.mixer.mix(layers.pixels(c), 0, [0'u8, 0, 0], [1'u32])
    doAssertRaises AssertionDefect: # Shapes for one pixel of two.
      layers.mixer.mix(two, 0, [0'u8, 0, 0], [1'u32, 1], [1'u32])

# Against the slow compositor

block randomPages:
  var
    r = initRand(11)
    groups, layers = 0
    worst = 0.0
  for i in 1 .. 1000:
    let
      view = if i mod 4 == 0: Turned else: Upright
      parts = r.randomParts(r.rand(1 .. 3), 3) & group(r.randomParts(2, 2), alpha = 6)
    var source = open(parts)
    let (whole, rgba) = source.paint(view)
    doAssert whole.skipped[dkFill] == 0 and whole.skipped[dkGroupBegin] == 0
    groups += source.list.groups.len
    layers += whole.layers.opened
    doAssert source.paint(view, r.rand(40 .. 8000)).rgba == rgba, "halves, page " & $i
    source.checkTiles(rgba, view, 23)
    let off = rgba.distance(unrounded(parts, view))
    worst = max(worst, off)
    doAssert off <= 2, &"page {i} is {off} off"
  doAssert groups > 1000 and layers > 800
  when defined(measure):
    echo "worst ", worst, ", groups ", groups, ", layers ", layers

proc withKeys(part: PagePart, r: var Rand): PagePart =
  ## The same part, its images with a key, a mask or both, none so large that it is halved.
  result = part
  if part.isForm:
    for child in result.parts.mitems:
      child = child.withKeys(r)
  else:
    let name = r.sample(["/Keyed", "/Keyed", "/Fitted", "/Both"])
    result.ops = part.ops.replace("/Image", name)

proc checkKnocking(seed, pages: int, hasKeys: bool) =
  ## Paints random pages with groups that knock out, whole, in halves and in tiles. With
  ## `hasKeys` their images have colour keys or masks, and each page has one in such a group.
  # A byte can differ from the slow compositor where a sum lies halfway between two, and
  # where the library paints a group straight, and so rounds less often. In a mode whose
  # formula jumps, such as ColorBurn, a pixel or two can then be further off.
  const Modes = block:
    var modes: seq[BlendMode] = @[]
    for mode in bmMultiply .. bmLuminosity:
      modes.add mode
    modes
  var
    r = initRand(seed)
    knocking, shapes, off, far, bytes = 0
  for i in 1 .. pages:
    let view = if i mod 4 == 0 and not hasKeys: Turned else: Upright
    var parts =
      r.randomParts(r.rand(1 .. 3), 2, Modes, knocksOut = true) &
      group(
        r.randomParts(3, 1, Modes, knocksOut = true),
        alpha = 6,
        entry = r.sample([Plain, Knockout, IsolatedKnockout]),
        blend = r.sample(Modes),
      )
    if hasKeys:
      # One copy of an image is held, for its largest place, so only one can be halved: the
      # compositor paints each place alone.
      let
        name = r.sample(["Dotted", "Keyed"])
        size = &"{r.rand(9.0 .. 90.0):.2f} 0 0 {r.rand(9.0 .. 90.0):.2f}"
        image = item(
          &"q {size} {r.at} cm /{name} Do Q",
          alpha = r.rand(3 .. 10),
          clip = r.clip,
          isPath = false,
          blend = r.sample([bmNormal, bmMultiply]),
        )
      parts[^1].group = r.sample([Knockout, IsolatedKnockout])
      parts[^1].parts.insert(image, r.rand(1 .. 3))
      for part in parts.mitems:
        part = part.withKeys(r)
    var source = open(parts)
    let (whole, rgba) = source.paint(view)
    doAssert whole.skipped[dkFill] == 0 and whole.skipped[dkGroupBegin] == 0
    for item in source.list.items:
      shapes += ord(item.alphaIsShape)
      knocking +=
        ord(item.kind == dkGroupBegin and source.list.groups[item.data].knockout)
    doAssert source.paint(view, r.rand(40 .. 8000)).rgba == rgba, "halves, page " & $i
    source.checkTiles(rgba, view, 23)
    let want = composited(parts, view)
    bytes += rgba.len
    for x, value in rgba:
      let distance = abs(value.float64 - 255 * want[x div 4][x mod 4])
      off += ord(distance > 0.51)
      far += ord(distance > 2.01)
  when defined(measure):
    echo "off ", off, ", far ", far, " of ", bytes, ", knocking ", knocking
  doAssert knocking > pages and shapes > pages div 2
  doAssert off <= bytes div 1000 and far <= bytes div 1_000_000,
    &"{off} of {bytes} bytes are off, {far} of them by more than 2"

block randomKnockout:
  checkKnocking(5, 1000, hasKeys = false)

block randomKeys:
  checkKnocking(6, 300, hasKeys = true)
