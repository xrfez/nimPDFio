## Checks that any bytes, read as a CMap and then cut by it, give progress, CIDs in
## range and valid UTF-8, or a `PdfError`, and that a map is sound only when it holds
## `begincmap` and `endcmap`.
##
## Build with Clang, --noMain:on, --panics:on, -d:noSignalHandler, -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.
## For seed generation, use a normal Nim C build with -d:fuzzSeeds.
## Run the seed generator with a corpus directory.

import std/[assertions, options, unicode]
import nimPDFio/fonts/cmap
import nimPDFio/objects

func cmapSeeds*(): seq[string] =
  ## Maps that reach each kind of block, whole, cut and damaged.
  @[
    "begincmap 1 begincodespacerange <00> <FF> endcodespacerange " &
      "1 beginbfchar <41> <D835DC00> endbfchar endcmap",
    "beginbfrange <0000> <FFFF> <0000> <10> <12> [<41> <0042> /a] endbfrange",
    "/Identity-H usecmap /WMode 1 def begincidrange <20> <7E> 1 endcidrange " &
      "begincidchar <8140> 65535 endcidchar",
    "begincmap CIDSystemInfo<</Registry (Adobe)/Supplement 0>> def " &
      "/CMapName /X def 1 begincodespacerange <0000> <FFFF> endcodespacerange " &
      "1 beginnotdefrange <0000> <001F> 1 endnotdefrange " &
      "1 beginbfrange <0000> <FFFF> <0000> endbfrange endcmap CMapName pop",
    "begincodespacerange <00> <80> <8140> <9FFC> endcodespacerange " &
      "beginbfchar (\\101\\)) <00",
    "",
  ]

func holds(data: openArray[byte], word: string): bool =
  var at = 0
  while not result and at + word.len <= data.len:
    result = true
    for i, c in word:
      result = result and data[at + i] == byte(c)
    inc at

proc checkCmap*(data: openArray[byte]) {.raises: [].} =
  ## The input serves as the map and as the string that is cut by it.
  try:
    var map = parseCmap(data, maxEntries = 1000, maxTextBytes = 4000)
    let parent = predefinedCmap(map.usecmap)
    if parent.isSome:
      map = map.withParent(parent.get)
    var pos = 0
    while pos < data.len:
      let code = map.nextCode(data, pos)
      doAssert code.size in 1 .. 4 and code.size <= data.len - pos, "no progress"
      pos += code.size
      doAssert map.cid(code).get(0) in 0 .. 0xFFFF, "CID out of range"
      doAssert validateUtf8(map.text(code).get("")) == -1, "invalid UTF-8"
    doAssert map.wmode in 0 .. 1
    if not map.repaired:
      doAssert data.holds("begincmap") and data.holds("endcmap"), "damage untold"
  except PdfError:
    discard

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in cmapSeeds():
      writeFile(corpus / ("cmap-" & $i), seed)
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
      if size == 0:
        checkCmap([])
      else:
        checkCmap(data.toOpenArray(0, size - 1))
      result = 0
