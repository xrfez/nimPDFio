## Lists the layers, and reads the visibility rules, of a file whose objects the fuzzer writes.
##
## Build with Clang, -d:release, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.
## Run with -max_len=4096 -timeout=5.

import std/[options, strutils]
import nimPDFio/[limits, objects, reader]
import nimPDFio/doc/layers
import ./fdocpages

const Separator = "\n\xFF\n" ## Between the bodies of objects in the fuzzer's input.

proc layerSeeds*(): seq[string] =
  ## Bodies of the objects of small files, as the fuzzer's input holds them.
  @[
    [
      "<</Type/Catalog/Pages 2 0 R/OCProperties<</OCGs[3 0 R 4 0 R 5 0 R]/D 6 0 R" &
        "/Configs[<</Name(Print)>>]>>>>",
      "<</Type/Pages/Kids[]/Count 0>>",
      "<</Type/OCG/Name(a)>>",
      "<</Type/OCG/Name(b)/Usage<</Zoom<</max 2>>>>>>",
      "<</Type/OCG/Name<FEFF0416>>>",
      "<</BaseState/OFF/ON[3 0 R 4 0 R]/OFF[4 0 R]/Locked[5 0 R]/RBGroups[[3 0 R 4 0 R]]" &
        "/Order[3 0 R[4 0 R][(Label)5 0 R 7 0 R]]/AS[]>>",
      "[3 0 R[7 0 R]]",
    ].join(Separator),
    [
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[3 0 R]/Count 1>>",
      "<</Type/Page/MediaBox[0 0 9 9]/Resources<</XObject<</F 4 0 R>>" &
        "/Properties<</M 6 0 R/N 7 0 R>>>>>>",
      "<</Subtype/Form/OC 7 0 R/Resources<</XObject<</G 4 0 R/H 5 0 R>>>>/Length 1>>" &
        "stream\nx\nendstream",
      "<</Subtype/Form/Resources<</Properties<</M 8 0 R>>>>/Length 1>>" &
        "stream\nx\nendstream",
      "<</Type/OCG/Name(a)>>",
      "<</Type/OCMD/OCGs[6 0 R 8 0 R]/P/AllOff/VE[/And 6 0 R[/Not 8 0 R][/Or 9 0 R]]>>",
      "<</Type/OCG/Name(b)>>",
      "[/Or 6 0 R 9 0 R]",
    ].join(Separator),
  ]

proc tryOpen(data: string, limits: PdfLimits): Option[PdfReader] {.raises: [].} =
  try:
    result = some(openPdf(data, limits))
  except PdfError:
    result = none(PdfReader)

proc tryLayers(r: var PdfReader): Option[PdfLayers] {.raises: [].} =
  try:
    result = some(r.layers)
  except PdfError:
    result = none(PdfLayers)

proc checkList(layers: PdfLayers) =
  ## Everything in the lists must lead back to what names it.
  for i, layer in layers.list:
    doAssert layer.id.num > 0
    if layer.entry >= 0:
      doAssert layers.panel[layer.entry].layer == LayerId(i)
    for group in layer.radioGroups:
      doAssert LayerId(i) in layers.radioGroups[group]
    for j in 0 ..< i:
      doAssert layers.list[j].id != layer.id, "a layer is listed twice"
  for i, entry in layers.panel:
    doAssert entry.parent in -1 ..< i
    if entry.layer != NoLayer:
      doAssert layers[entry.layer].entry == i

proc tryRule(
    r: var PdfReader, layers: PdfLayers, oc: PdfObject
): Option[LayerRule] {.raises: [].} =
  try:
    result = some(r.layerRule(layers, oc))
  except PdfError:
    result = none(LayerRule)

proc checkRule(rule: LayerRule, layers: PdfLayers) =
  ## Every step may name only layers of the list and steps before it.
  for i, step in rule.steps:
    if step.op == loLayer:
      doAssert step.layer.int in 0 ..< layers.list.len
    else:
      doAssert step.count > 0 and (step.op != loNot or step.count == 1)
      for j in step.first ..< step.first + step.count:
        doAssert rule.args[j] in 0 ..< i
  let shown = rule.visible(layers.states)
  doAssert shown or rule.steps.len > 0
  discard rule.visible([])

proc checkRules(r, other: var PdfReader, layers: PdfLayers) =
  ## Reads every object as if it stood at an `/OC` entry.
  for at in r.refs:
    let rule = r.tryRule(layers, toPdf(at))
    let same = other.tryRule(layers, toPdf(at))
    doAssert rule.isSome == same.isSome
    if rule.isSome:
      checkRule(rule.get, layers)
      doAssert rule.get == same.get

proc checkFile(file: string) =
  ## A reader that keeps nothing must find the same layers.
  const Few = 200
  var opened = tryOpen(file, PdfLimits(maxLayers: Few))
  var forgetful = tryOpen(file, PdfLimits(maxLayers: Few, maxCachedBytes: 0))
  doAssert opened.isSome == forgetful.isSome
  if opened.isSome:
    let layers = opened.get.tryLayers
    let others = forgetful.get.tryLayers
    doAssert layers.isSome == others.isSome
    if layers.isSome:
      checkList(layers.get)
      doAssert layers.get.list == others.get.list
      doAssert layers.get.panel == others.get.panel
      checkRules(opened.get, forgetful.get, layers.get)
    doAssert opened.get.notes == forgetful.get.notes

proc checkLayers*(input: string) {.raises: [].} =
  ## Only a PDF error may stop the listing.
  # Comparing objects has a recursive forward declaration without an effect.
  {.cast(raises: []).}:
    checkFile(fileOf(input.split(Separator)))

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in layerSeeds():
      writeFile(corpus / ("layers-" & $i), seed)
  else:
    proc initialize(
        argc: ptr cint, argv: ptr cstringArray
    ): cint {.cdecl, exportc: "LLVMFuzzerInitialize".} =
      {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
      result = 0

    proc testOneInput(
        data: ptr UncheckedArray[byte], len: csize_t
    ): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
      let size = int(len)
      var input = newString(size)
      if size > 0:
        copyMem(addr input[0], data, size)
      checkLayers(input)
      result = 0
