## Replacing the soft-mask implementation with the old unsupported operator leaves
## the mask pool empty and paints the first rectangle at full opacity.
## Ignoring maxHeldBytes leaves the image used by a mask at its original size.
## Dropping mask links on marks in a mask form breaks the crossed alpha ramps.
## Multiplying mask and clip again for every link gives 40 products where one is due.
## Without the stop check before each large product, small marks rarely ask to stop.
## Leaving the intervening clip's box selected cuts the repeated mark in a turned view.
## Counting every group and mask as a layer paints thirty groups in turn in halves.
## Repeating the depth walk for each link gives extra polls. Omitting its check loses one.
## Without the index and part checks the depth walk reads outside a hand-built list.
## Following a hand-built chain past the painter's limit visits a 65th mask.
## Ignoring layers in a mask paints six nested masks in one part despite room for four.

import std/[assertions, importutils, math, random, strformat, strutils]
from std/sequtils import repeat
import nimPDFio/[geometry, reader]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[build, interpret, list]
from nimPDFio/picture/clipmask import Clips
import nimPDFio/picture/picture {.all.}
import ./fuzz/fdrawpage
import ./makegrouppage

privateAccess(Canvas)
privateAccess(Clips)

const
  View = PictureView(toPixels: [1'f64, 0, 0, -1, 0, 16], width: 16, height: 16)
  Fill = "1 0 0 rg 0 0 16 16 re f "
  Group = "/Group<</S/Transparency/CS/DeviceRGB>>"

func form(ops: string, group = Group, box = "[0 0 16 16]", extra = ""): string =
  &"<</Subtype/Form/BBox {box}{group}{extra}/Length {ops.len}>>stream\n{ops}\nendstream"

proc drawing(
    ops, states: string, more: seq[string], resources = "", catalog = ""
): tuple[r: PdfReader, d: PageDrawing] =
  let entries = "<</ExtGState<<" & states & ">>" & resources & ">>"
  result.r = openPdf(pageFile([ops], entries, more, catalog))
  result.d = result.r.drawList(result.r.page(result.r.readPages, 0), result.r.layers())

proc alphaCases() =
  let
    (_, d) = drawing(
      "/M gs " & Fill, "/M<</SMask<</S/Alpha/G 8 0 R>>>>", @[form("0 0 8 16 re f")]
    )
    l = d.list
  doAssert l.masks.len == 1, "gs records a soft mask"
  doAssert l.items.len == 1 and l.partItems.len == 1, "mask marks have a separate part"
  doAssert l.clips[l.items[0].clip.int].kind == ckMask, "mask is the innermost clip"
  doAssert d.notes.len == 0, $d.notes
  let rgba = l.picture(l.shown([]), View, 256).rgba
  doAssert rgba[4 * (7 * 16 + 2) + 3] == 255 and rgba[4 * (7 * 16 + 12) + 3] == 0,
    "the mask keeps the left half and clears the right half"

alphaCases()

const
  MaskState = "/M<</SMask<</S/Alpha/G 8 0 R>>>>"
  Mark = "0 0 4 4 re f "
  Clear = "/N<</SMask/None>>"
  Keep = "/X<</SMask/Foo>>/Z<</SMask null>>/B<</SMask 7>>"

func maskIndex(l: DrawList, item: DrawItem): int32 =
  let link = l.clips[item.clip.int]
  if link.kind == ckMask: link.data else: -1

block savedAndReplaced:
  let (_, d) = drawing(
    "q 1 0 0 1 2 0 cm /M gs 1 0 0 1 -2 0 cm " & Fill & " q /N gs " & Fill &
      "Q /X gs /B gs /Z gs " & Fill & "Q " & Fill,
    MaskState & Clear & Keep,
    @[form(Mark)],
  )
  let l = d.list
  doAssert l.partItems[0].box.x0 == 2, "mask takes the matrix at gs"
  doAssert l.maskIndex(l.items[0]) == 0 and l.maskIndex(l.items[2]) == 0
  doAssert l.items[0].clip == l.items[2].clip, "Q restores the cached clip link"
  doAssert l.maskIndex(l.items[1]) == -1 and l.maskIndex(l.items[3]) == -1
  doAssert d.notes ==
    @[DrawNote(feature: dfSoftMask, count: 1), DrawNote(feature: dfDamage, count: 1)],
    $d.notes

block unusedAndRepeated:
  let (_, unused) = drawing("/M gs ".repeat(10_000), MaskState, @[form(Mark)])
  doAssert unused.list.masks.len == 1 and unused.list.partItems.len == 1,
    "the same mask content is recorded once"
  doAssert unused.list.items.len == 0
  for link in unused.list.clips:
    doAssert link.kind != ckMask,
      "setting a mask with no subsequent paint makes no link"

block nestedParts:
  const Nested = "/M<</SMask<</S/Alpha/G 8 0 R>>>>/I<</SMask<</S/Alpha/G 9 0 R>>>>"
  let (_, d) = drawing("/M gs " & Fill, Nested, @[form("/I gs " & Mark), form(Mark)])
  let l = d.list
  doAssert l.masks.len == 2 and l.partItems.len == 2
  doAssert l.maskIndex(l.items[0]) == 1 and l.maskIndex(l.partItems[1]) == 0
  doAssert l.masks[0].content == Part(first: 0, count: 1)
  doAssert l.masks[1].content == Part(first: 1, count: 1)
  doAssert l.groupDepth == 2

block maskPath:
  let (_, d) = drawing("2 2 m 3 3 l /M gs 4 4 l S", MaskState, @[form(Mark)])
  doAssert d.list.items.len == 1 and d.list.items[0].kind == dkStroke
  doAssert d.list.text(PathId(d.list.items[0].data)) == "2 2 m 3 3 l 4 4 l"

func pixel(bytes: openArray[byte], x, y: int, view: PictureView): array[4, byte] =
  let at = 4 * ((view.height - 1 - y) * view.width + x)
  for i in 0 .. 3:
    result[i] = bytes[at + i]

proc render(
    ops, states: string, more: seq[string], resources = "", catalog = "", view = View
): tuple[rgba: seq[byte], drawing: PageDrawing] =
  var source = drawing(ops, states, more, resources, catalog)
  let
    l = source.d.list
    shown = l.shown([])
  var images: PageImages
  images.load(source.r, l, shown, view)
  result =
    (l.picture(images, shown, view, view.width * view.height).rgba, move(source.d))

proc expect(
    bytes: openArray[byte],
    x, y: int,
    colour: array[4, float64],
    label: string,
    view = View,
) =
  let sample = bytes.pixel(x, y, view)
  for i in 0 .. 3:
    let expected = int(round(255 * colour[i]))
    doAssert abs(sample[i].int - expected) <= 1,
      &"{label} at {x},{y}: {sample}, component {i} should be {expected}"

proc red(bytes: openArray[byte], x: int, opacity: float64, label: string) =
  bytes.expect(x, 4, [opacity, 0, 0, opacity], label)

const
  Lum = "/M<</SMask<</S/Luminosity/G 8 0 R"
  Alpha = "/M<</SMask<</S/Alpha/G 8 0 R"
  Inv = "<</FunctionType 2/Domain[0 1]/C0[1]/C1[0]/N 1>>"
  Green = "0 1 0 rg 0 0 8 16 re f"

block alphaAndLuminosity:
  let half = form("/Half gs " & Green)
  let states = "/Half<</ca 0.5>>"
  for (mode, expected) in [(Alpha, 0.5), (Lum, 0.59 * 0.5)]:
    let (rgba, d) = render("/M gs " & Fill, mode & ">>>>" & states, @[half])
    rgba.red(2, expected, "premultiplied mask")
    rgba.red(12, 0, "transparent outside the marks")
    doAssert d.notes.len == 0, $d.notes
  let (rgba, _) = render("/M gs " & Fill, Lum & "/BC[1 0 0]>>>>" & states, @[half])
  rgba.red(2, (0.59 + 0.30) / 2, "luminosity over the backdrop")
  rgba.red(12, 0.30, "backdrop outside the form")
  let (grey, _) = render(
    "/M gs " & Fill,
    Lum & ">>>>",
    @[form(".4 g 0 0 16 16 re f", "/Group<</S/Transparency/CS/DeviceGray>>")],
  )
  grey.red(2, 0.4, "grey mask")

block transformsAndState:
  let (rgba, _) = render(
    ".2 0 0 rg /Fade gs 0 0 16 16 re W n q 1 0 0 1 3 0 cm /M gs Q " &
      "1 0 0 1 2 0 cm /M gs 1 0 0 1 -2 0 cm " & Fill,
    Alpha & ">>>>/Fade<</ca 0.5>>",
    @[form("0 0 4 16 re f", extra = "/Matrix[1 0 0 1 2 0]")],
  )
  rgba.red(2, 0, "mask transform at gs and form matrix")
  rgba.red(6, 0.5, "mask starts with opacity one, the fill uses its opacity")
  rgba.red(10, 0, "later transforms do not move a mask")
  let (stroke, _) =
    render("/M gs 2 w 1 0 0 RG 0 4 m 16 4 l S", MaskState, @[form(Green)])
  stroke.red(2, 1, "a stroke uses the mask")
  stroke.red(12, 0, "stroke outside the mask")
  let (both, _) = render(
    "/M gs /Half gs 2 w 1 0 0 rg 0 1 0 RG 3 3 10 10 re B",
    MaskState & "/Half<</CA .5/ca .5>>",
    @[form(Green)],
  )
  both.expect(3, 4, [0.0, 0.5, 0, 0.5], "the masked line replaces the fill")
  both.expect(6, 6, [0.5, 0.0, 0, 0.5], "masked fill within the outline")
  let (opaque, outline) = render(
    "/M gs 2 w 1 0 0 rg 0 1 0 RG 3 3 10 10 re B",
    MaskState & "/Half<</ca .5>>",
    @[form("/Half gs " & Green)],
  )
  doAssert outline.list.items[0].kind == dkGroupBegin,
    "an otherwise opaque fill and stroke form a knockout when masked"
  opaque.expect(
    3, 4, [0.0, 0.5, 0, 0.5], "the mask does not expose fill under the stroke"
  )

block transferAndBackdrop:
  for (mode, strength) in [(Alpha, 1.0), (Lum, 0.59)]:
    let (rgba, d) = render(
      "/M gs " & Fill, mode & "/TR 9 0 R>>>>", @[form(Green, box = "[0 0 8 16]"), Inv]
    )
    rgba.red(2, 1 - strength, "inverting transfer")
    rgba.red(12, 1, "transfer applied outside the form box")
    doAssert d.notes.len == 0
  for (transfer, bad) in [
    ("/Identity", false),
    ("/Foo", true),
    ("99 0 R", true),
    ("<<>>", true),
    ("17", true),
    ("<</FunctionType 2/Domain[0 1]/C0[1 1 1]/C1[0 0 0]/N 1>>", true),
  ]:
    let (rgba, d) =
      render("/M gs " & Fill, Alpha & "/TR " & transfer & ">>>>", @[form(Green)])
    rgba.red(2, 1, "identity transfer")
    rgba.red(12, 0, "identity outside the form")
    doAssert d.notes.len == ord(bad), transfer & " " & $d.notes
    if bad:
      doAssert d.notes[0].feature == dfSoftMask
  for (bc, expected) in [("[.6]", 0.3 * 0.6), ("[0 1 0 1]", 0.59), ("/Name", 0.0)]:
    let (rgba, d) = render("/M gs " & Fill, Lum & "/BC " & bc & ">>>>", @[form(Green)])
    rgba.red(12, expected, "backdrop component count")
    doAssert d.notes == @[DrawNote(feature: dfSoftMask, count: 1)], bc & " " & $d.notes

block badDefinition:
  for state in [
    "/X<</SMask<</S/Wrong/G 8 0 R>>>>", "/X<</SMask<</G 8 0 R>>>>",
    "/X<</SMask<</S/Alpha/G 99 0 R>>>>", "/X<</SMask<</S/Alpha/G <<>>>>>>",
  ]:
    let (rgba, d) = render("/M gs /X gs " & Fill, MaskState & state, @[form(Green)])
    rgba.red(12, 1, "an unusable dictionary clears the mask")
    doAssert d.notes == @[DrawNote(feature: dfSoftMask, count: 1)],
      state & " " & $d.notes
  let (cycle, d) =
    render("/M gs " & Fill, MaskState, @[form("/Self Do")], "/XObject<</Self 8 0 R>>")
  cycle.red(2, 1, "a mask whose form draws itself is cleared")
  doAssert d.notes == @[DrawNote(feature: dfSoftMask, count: 1)], $d.notes
  for group in ["", "/Group<</S/Transparency>>"]:
    let (rgba, repaired) = render("/M gs " & Fill, MaskState, @[form(Green, group)])
    rgba.red(2, 1, "use the form as an isolated RGB group")
    rgba.red(12, 0, "use the repaired mask")
    doAssert repaired.notes == @[DrawNote(feature: dfSoftMask, count: 1)]
  let (empty, _) = render("/M gs " & Fill, MaskState, @[form("")])
  empty.red(2, 0, "an empty mask is transparent")

block formAndGroup:
  for entry in ["", Group]:
    let (rgba, _) = render(
      "/F Do",
      MaskState,
      @[form(Green), form("/M gs " & Fill, entry)],
      "/XObject<</F 9 0 R>>",
    )
    rgba.red(2, 1, "gs within a form or group")
    rgba.red(12, 0, "masked form paint")
  let groupForm = form("1 0 0 rg /Half gs 0 0 16 16 re f 0 0 16 16 re f")
  let (rgba, d) = render(
    "/M gs /F Do",
    MaskState & "/Half<</ca .5>>",
    @[form("/Half gs " & Green), groupForm],
    "/XObject<</F 9 0 R>>",
  )
  rgba.red(2, (1 - 0.5 * 0.5) * 0.5, "mask outside a group applies once")
  rgba.red(12, 0, "masked group paint")
  doAssert d.list.items[0].kind == dkGroupBegin

block innerBlend:
  let (rgba, _) = render(
    "/M gs " & Fill,
    Lum & ">>>>/B<</BM/Multiply>>",
    @[form("1 0 0 rg 0 0 16 16 re f /B gs 0 1 0 rg 0 0 8 16 re f")],
  )
  rgba.red(2, 0, "blend mode inside luminosity mask")
  rgba.red(12, 0.3, "uncovered mask color")

block nestedAlphaRamps:
  const
    RampView = PictureView(toPixels: [2'f64, 0, 0, -2, 0, 200], width: 200, height: 200)
    Box = "[0 0 100 100]"
  var
    states = MaskState & "/I<</SMask<</S/Alpha/G 9 0 R>>>>"
    horizontal = "/I gs "
    vertical = ""
  for i in 0 .. 49:
    let opacity = float64(49 - i) / 49
    states.add &"/S{i}<</ca {opacity:.5f}>>"
    horizontal.add &"/S{i} gs {2 * i} 0 2 100 re f "
    vertical.add &"/S{i} gs 0 {2 * i} 100 2 re f "
  let (rgba, _) = render(
    "/M gs .12 .55 .59 rg 10 10 80 80 re f",
    states,
    @[form(horizontal, box = Box), form(vertical, box = Box)],
    view = RampView,
  )
  for (x, y) in [(15, 15), (15, 85), (49, 49), (85, 15), (85, 85)]:
    # ISO 32000 11.5: the inner group's alpha multiplies the outer mark's opacity.
    let alpha = float64((49 - x div 2) * (49 - y div 2)) / (49 * 49)
    rgba.expect(
      2 * x,
      2 * y,
      [0.12 * alpha, 0.55 * alpha, 0.59 * alpha, alpha],
      "nested alpha ramps",
      RampView,
    )

block knockedOut:
  let knockout = "/Group<</S/Transparency/I true/K true/CS/DeviceRGB>>"
  for shape in [false, true]:
    let (rgba, _) = render(
      "/F Do",
      MaskState & "/Half<</ca .5>>/Shape<</AIS true>>",
      @[
        form("/Half gs " & Green),
        form(
          "0 0 1 rg 0 0 16 16 re f /M gs " & (if shape: "/Shape gs " else: "") & Fill,
          knockout,
        ),
      ],
      "/XObject<</F 9 0 R>>",
    )
    if shape:
      rgba.expect(2, 4, [0.5, 0.0, 0.5, 1], "soft mask is shape with AIS")
      rgba.expect(12, 4, [0.0, 0, 1, 1], "zero shape preserves earlier paint")
    else:
      rgba.red(2, 0.5, "mask is opacity only without AIS")
      rgba.red(12, 0, "zero opacity still knocks out the full shape")

func image(data: string, colour = "/DeviceRGB", extra = ""): string =
  &"<</Subtype/Image/Width 1/Height 1/BitsPerComponent 8/ColorSpace{colour}{extra}" &
    &"/Length {data.len}>>stream\n{data}\nendstream"

block maskImages:
  let
    objects = @[
      form("8 0 0 16 0 0 cm /I Do"),
      image("\xFF\x00\x00"),
      image("\xFF\x00\x00", extra = "/SMask 11 0 R"),
      image("\xC0", "/DeviceGray"),
    ]
    resources = "/XObject<</I 9 0 R/J 10 0 R>>"
  let (fromMask, _) = render("/M gs " & Fill, MaskState, objects, resources)
  fromMask.red(2, 1, "load the image from the soft mask's part")
  fromMask.red(12, 0, "outside the mask image")
  let (underMask, _) =
    render("/M gs 16 0 0 16 0 0 cm /I Do", MaskState, objects, resources)
  underMask.red(2, 1, "an image uses the graphics mask")
  underMask.red(12, 0, "the graphics mask cuts an image")
  let (own, d) = render(
    "q 16 0 0 16 30 30 cm /J Do Q /M gs /Fade gs 16 0 0 16 0 0 cm /J Do",
    MaskState & "/Fade<</ca .5>>",
    objects,
    resources,
  )
  own.red(12, 192 / 255 * 0.5, "own image mask replaces graphics mask, opacity stays")
  let l = d.list
  doAssert l.maskIndex(l.items[1]) == -1
  doAssert l.images[l.items[0].data].image == l.images[l.items[1].data].image,
    "both placements share an image source"

block heldMaskImage:
  let
    bytes = "\xFF\x00\x00".repeat(64)
    source =
      "<</Subtype/Image/Width 8/Height 8/BitsPerComponent 8/ColorSpace/DeviceRGB" &
      "/Length " & $bytes.len & ">>stream\n" & bytes & "\nendstream"
  var (r, d) = drawing(
    "/M gs " & Fill,
    MaskState,
    @[form("8 0 0 8 0 0 cm /I Do"), source],
    "/XObject<</I 9 0 R>>",
  )
  let
    l = d.list
    shown = l.shown([])
  var images: PageImages
  images.load(r, l, shown, View, maxHeldBytes = 3)
  doAssert 0 in images and images.isCoarser(0) and images[0].colour.bytes.len == 3,
    "the image used by the mask shares the held-image budget"
  images.load(r, l, shown, View)
  doAssert not images.isCoarser(0) and images[0].colour.bytes.len == bytes.len,
    "a larger budget restores the image used by the mask"

block maskedShape:
  const
    Knockout = "/Group<</S/Transparency/I true/K true/CS/DeviceRGB>>"
    Blue = "0 0 1 rg 0 0 16 16 re f "
    States = MaskState & "/Half<</ca .5>>/Shape<</AIS true>>"
    Resources = "/XObject<</F 9 0 R/I 10 0 R/H 11 0 R>>"
    Marks = ["/I Do", "/H Do"]
  for mark in Marks:
    for shape in [false, true]:
      let matrix = if mark == Marks[0]: "16 0 0 16 0 0 cm " else: ""
      let flags = if shape: "/Shape gs " else: ""
      let objects = @[
        form("/Half gs " & Green),
        form(Blue & "/M gs " & flags & matrix & mark, Knockout),
        image("\xFF\x00\x00"),
        form(Fill),
      ]
      let (rgba, _) = render("/F Do", States, objects, Resources)
      if shape:
        rgba.expect(2, 4, [0.5, 0.0, 0.5, 1], "masked image or group shape with AIS")
        rgba.expect(12, 4, [0.0, 0, 1, 1], "zero image or group shape preserves blue")
      else:
        rgba.red(2, 0.5, "masked image or group opacity")
        rgba.red(12, 0, "an image or group with zero opacity still knocks out")

block letters:
  let ink = item(
    "BT /T 40 Tf 10 10 Td (A) Tj ET",
    [1.0, 0, 0],
    isPath = false,
    clip = "5 5 40 40 re W n",
  )
  var faded = ink
  faded.mask = @[item("0 0 100 100 re f", alpha = 5)]
  let plain = makegrouppage.paint([ink])
  doAssert 255'u8 in plain, "the letter paints"
  for view in [Upright, Turned]:
    let
      rgba = makegrouppage.paint([faded], view)
      opaque = makegrouppage.paint([ink], view)
    for i, sample in rgba:
      doAssert abs(sample.int - (opaque[i].int + 1) div 2) <= 1,
        "the mask fades a letter's ink and opacity"

block reuseOnTile:
  let (_, d) = drawing(
    "/M gs " & Fill & "/N gs " & Fill & "q 1 1 12 12 re W n /M gs " & Fill & "Q",
    MaskState & Clear,
    @[form(Green)],
  )
  let canvas = paintCanvas(d.list, default(PageImages), d.list.shown([]), View)
  doAssert canvas.layers.opened == 1, "two hard clips reuse the same painted mask"

block sameMaskInTurn:
  # Each `q /M gs ... Q` makes a link of its own for the same mask under the same clip.
  const
    Other = "/M2<</SMask<</S/Alpha/G 9 0 R>>>>"
    Tilted = PictureView(toPixels: [0.8, 0.6, 0.6, -0.8, -3, 10], width: 16, height: 16)
    Between = "q 2 2 10 10 re W n 0 0 1 rg 0 0 16 16 re f Q "
  var ops = ""
  for i in 0 ..< 40:
    ops.add "q /M gs " & Fill & "Q 0 1 0 rg 0 0 2 2 re f "
  let (_, d) = drawing(ops, MaskState, @[form(Green)])
  doAssert d.list.masks.len == 1 and d.list.clips.len > 40
  let canvas = paintCanvas(d.list, default(PageImages), d.list.shown([]), View)
  doAssert canvas.clips.products == 1,
    "40 items in turn under one mask multiply it with their clip once"
  for view in [View, Tilted]:
    # A clip selected in between leaves the product as it was made.
    let
      (again, _) = render(
        "q /M gs " & Fill & "Q " & Between & "q /M gs " & Fill & "Q",
        MaskState & Other,
        @[form(Green), form(Green)],
        view = view,
      )
      anew = render(
        "q /M gs " & Fill & "Q " & Between & "q /M2 gs " & Fill & "Q",
        MaskState & Other,
        @[form(Green), form(Green)],
        view = view,
      )
    doAssert anew.drawing.list.masks.len == 2
    doAssert again == anew.rgba, "a product used again is the one made anew"

block stopAtLargeClips:
  # Each small mark has a new hard clip. The mask itself is painted just once.
  for (side, count) in [(16, 32), (64, 128)]:
    let
      ops = "/M gs " & (&"q 0 0 {side} {side} re W n 0 0 1 1 re f Q ").repeat(count)
      (_, d) =
        drawing(ops, MaskState, @[form("0 0 100 100 re f", box = "[0 0 100 100]")])
      l = d.list
      view = PictureView(
        toPixels: [1'f64, 0, 0, -1, 0, side.float64], width: side, height: side
      )
    var calls = 0
    proc stop(): bool {.gcsafe, raises: [].} =
      inc calls
      false

    discard l.picture(l.shown([]), view, side * side, stop)
    doAssert calls >= count, &"{count} large products asked only {calls} times"

block layersOfMasks:
  # Room for four layers. A group with a mask needs at most two at a time.
  const Room = 4 * 9 * 16 * 16
  var ops = "/M gs " & Fill
  for i in 0 ..< 30:
    ops.add "q /H gs /X Do Q "
  let
    (_, d) = drawing(
      ops,
      MaskState & "/H<</ca .5>>",
      @[form(Mark.repeat(256)), form(Mark)],
      "/XObject<</X 9 0 R>>",
    )
    l = d.list
  doAssert l.groups.len == 30 and l.masks.len == 1
  var asks = 0
  proc stop(): bool {.gcsafe, raises: [].} =
    inc asks
    false

  discard paintCanvas(l, default(PageImages), l.shown([]), View, stop = stop)
  let ordinary = asks
  asks = 0
  let flat = paintCanvas(l, default(PageImages), l.shown([]), View, Room, stop)
  doAssert flat.parts == 1, "groups in turn beside a mask need no halves"
  doAssert asks == ordinary + 1, "the depth walk visits 256 mask items once"
  var
    forms: seq[string] = @[]
    states = ""
  for i in 0 ..< 6:
    states.add &"/M{i}<</SMask<</S/Alpha/G {i + FirstMore} 0 R>>>>"
    forms.add form(
      if i < 5:
        &"/M{i + 1} gs " & Mark
      else:
        Mark
    )
  let
    (_, deep) = drawing("/M0 gs " & Fill, states, forms)
    nested =
      paintCanvas(deep.list, default(PageImages), deep.list.shown([]), View, Room)
  doAssert nested.parts == 2, "six masks in one another are painted in halves"

block visibility:
  let (rgba, d) = render(
    "/OC /Hidden BDC /M gs EMC " & Fill,
    MaskState,
    @[
      form("0 0 4 16 re f /OC /Hidden BDC 4 0 4 16 re f EMC"),
      "<</Type/OCG/Name(hidden)>>",
    ],
    "/Properties<</Hidden 9 0 R>>",
    "/OCProperties<</OCGs[9 0 R]/D<<>>>>",
  )
  rgba.red(2, 1, "marks around gs do not hide the mask")
  rgba.red(6, 0, "marks inside the mask retain visibility")
  doAssert d.notes.len == 0, $d.notes

block depthAndEviction:
  var
    forms: seq[string] = @[]
    states = ""
    ops = ""
  for i in 0 .. 64:
    states.add &"/M{i}<</SMask<</S/Alpha/G {i + FirstMore} 0 R>>>>"
    forms.add form(
      if i < 63:
        &"/M{i + 1} gs " & Mark
      else:
        Mark
    )
  let (nested, d) = render("/M0 gs " & Fill, states, forms)
  nested.expect(2, 2, [1.0, 0, 0, 1], "64 nested masks")
  nested.red(12, 0, "outside 64 nested masks")
  doAssert d.list.groupDepth == 64 and d.list.masks.len == 64
  for i in 0 .. 64:
    forms[i] = form(if i == 0: Mark else: "4 0 4 4 re f")
    ops.add &"/M{i} gs " & Fill
  let (many, used) = render(ops & "/M0 gs 0 1 0 rg 0 0 4 4 re f", states, forms)
  many.expect(2, 2, [0.0, 1, 0, 1], "an evicted mask is painted again")
  doAssert used.list.masks.len == 65
  let
    l = used.list
    canvas = paintCanvas(l, default(PageImages), l.shown([]), View)
  doAssert canvas.layers.opened == 66,
    "the 65th mask evicts the least recently used mask"

block manual:
  var b = initDrawBuilder(Box(x1: 16, y1: 16))
  b.moveTo(Point(x: 0, y: 0))
  b.lineTo(Point(x: 16, y: 0))
  b.lineTo(Point(x: 0, y: 16))
  b.closePath()
  let path = b.endPath().int32
  let paint = b.addPaint(Paint(rgb: [255'u8, 0, 0]))
  let part = b.addPart([DrawItem(kind: dkFill, paint: paint, data: path)])
  let good = b.addMask(Mask(content: part))
  let bad = b.addMask(Mask(content: Part(first: 99, count: 1)))
  for index in [good, bad, 900]:
    let clip = b.addClip(WholePage, ckMask, Box(x1: 16, y1: 16), index)
    b.addItem(DrawItem(kind: dkFill, paint: paint, data: path, clip: clip))
  let l = b.finish()
  let pic = l.picture(l.shown([]), View, 256)
  pic.rgba.red(2, 1, "a valid hand-built mask paints")
  doAssert pic.skipped[dkFill] == 2, "missing mask index and part are each counted"
  let tight = paintCanvas(l, default(PageImages), l.shown([]), View, 9 * 256)
  doAssert tight.parts == 1, "missing masks open no layers"

block longMaskChain:
  # A hand-built list can link more masks than the painter will enter.
  var b = initDrawBuilder(Box(x1: 16, y1: 16))
  var clip = WholePage
  for i in 0 ..< 65:
    let
      item = DrawItem(kind: dkShading, clip: clip)
      part = b.addPart(item.repeat(if i == 0: 256 else: 1))
      mask = b.addMask(Mask(content: part))
    clip = b.addClip(WholePage, ckMask, b.pageBounds, mask)
  b.addItem(DrawItem(kind: dkShading, clip: clip))
  let l = b.finish()
  proc stop(): bool {.gcsafe, raises: [].} =
    doAssert false, "the depth walk reached the 65th mask"
    false

  doAssert l.layerDepth(stop) == 64, "the depth walk stops with the painter at 64 masks"

block randomPages:
  var rng = initRand(36)
  for i in 0 ..< 500:
    let colour = [rng.rand(5) / 5, rng.rand(5) / 5, rng.rand(5) / 5]
    let left = rng.rand(0 .. 6) * 10
    var mark = group(
      [item(&"0 0 {left + 20} 100 re f", colour, rng.rand(2 .. 5) * 2)],
      alpha = rng.rand(2 .. 5) * 2,
      entry = Isolated,
    )
    var masked = group(
      [item(&"{left} 0 40 100 re f", colour, rng.rand(2 .. 5) * 2)],
      alpha = rng.rand(2 .. 5) * 2,
    )
    if i mod 3 == 0:
      mark.mask = @[item("0 0 80 100 re f", [0.4, 0.8, 1.0], rng.rand(2 .. 5) * 2)]
    masked.mask = @[mark]
    masked.maskLuminosity = i mod 2 == 0
    let parts = [Grounds[0], Grounds[1], masked]
    let view = if i mod 5 == 0: Turned else: Upright
    var source = makegrouppage.open(parts)
    let pixels = source.paint(view).rgba
    doAssert pixels.distance(parts.composited(view)) <= 1.01,
      &"mask formula on page {i}"
    doAssert source.paint(view, maxLayerBytes = 5000).rgba == pixels,
      &"halves on page {i}"
    source.checkTiles(pixels, view, side = 20)
