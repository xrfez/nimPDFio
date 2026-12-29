## Finds texts in pages, both made by the fuzzer.
##
## Build and run it with `nim fuzz ffindtext`.
## Fuzz settings: release, max_len=256, timeout=5

import std/[sequtils, strutils]
import nimPDFio/draw/[find, words]
import ../plainfind

const MostParts = 6 ## The plain search takes three times as long for each line end more.

func checkPlaces(page: PageText, what: string, rules: FindRules) =
  ## What holds for any bytes: the matches are in order, within the page and apart.
  var behind = 0
  for match in page.findText(what, rules):
    doAssert match.first >= behind and match.len > 0
    behind = match.first + match.len
    doAssert match.quads.len <= page.lines.len
  doAssert behind <= page.text.len

proc checkFind*(input: string) {.raises: [].} =
  ## The first byte gives the rules, the second how much of the rest is looked for in what
  ## follows it. The rest is taken as it is, and each byte as one of `Alphabet`.
  if input.len > 2:
    let
      rules = FindRules(
        matchCase: (input[0].ord and 1) != 0,
        wholeWords: (input[0].ord and 2) != 0,
        matchSigns: (input[0].ord and 4) != 0,
      )
      split = 2 + input[1].ord mod (input.len - 2)
      (what, page) = (input.substr(2, split - 1), input.substr(split))
    checkPlaces(PageText(text: page), what, rules)
    checkPlaces(PageText(text: page), page, rules)

    func spelled(bytes: string): string =
      bytes.mapIt(Alphabet[it.ord mod Alphabet.len]).join

    try:
      if page.spelled.count('\n') <= MostParts:
        discard checkFound(page.spelled, what.spelled, rules)
    except CatchableError as error:
      doAssert false, error.msg

const FindSeeds* = [
  # `aifb` in `a`, a ligature, `b`; `ab` in `a-` and `b` on the next line; ` -a` in itself.
  "\x00\x04\x00\x03\x02\x01\x00\x0C\x01",
  "\x00\x02\x00\x01\x00\x04\x06\x01\x05\x00\x04\x01",
  "\x02\x03\x05\x04\x00\x00\x05\x04\x00", "\x01\x02ab\xC3a\xFFab-\nb\xEF\xAC\x81",
]

when isMainModule:
  when defined(fuzzSeeds):
    import std/[os, syncio]
    let corpus = paramStr(1)
    createDir(corpus)
    for i, seed in FindSeeds:
      writeFile(corpus / ("find-" & $i), seed)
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
      checkFind(input)
      result = 0
