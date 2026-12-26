## Replacing the soft-mask implementation with the old unsupported operator leaves
## the mask pool empty and paints the first rectangle at full opacity.

import std/[assertions, strformat, strutils]
import nimPDFio/reader
import nimPDFio/doc/pages
import nimPDFio/draw/[interpret, list]
import nimPDFio/picture/picture
import ./fuzz/fdrawpage

const
  View = PictureView(toPixels: [1'f64, 0, 0, -1, 0, 16], width: 16, height: 16)
  Fill = "1 0 0 rg 0 0 16 16 re f "
  Group = "/Group<</S/Transparency/CS/DeviceRGB>>"

func form(ops: string, group = Group, box = "[0 0 16 16]", extra = ""): string =
  &"<</Subtype/Form/BBox {box}{group}{extra}/Length {ops.len}>>stream\n{ops}\nendstream"

proc drawing(
    ops, states: string, more: seq[string]
): tuple[r: PdfReader, d: PageDrawing] =
  let resources = "<</ExtGState<<" & states & ">>>>"
  result.r = openPdf(pageFile([ops], resources, more))
  result.d = result.r.drawList(result.r.page(result.r.readPages, 0))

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
