## The packed map check failed when the fixture skipped the compression branch.

import std/[assertions, os, tempfiles]
import nimPDFio
import nimPDFio/draw/[interpret, list, scan]
import ../tools/benchfiles

proc main() =
  let dir = createTempDir("bench-fixtures-", "")
  defer:
    removeDir(dir)

  block report:
    let path = dir / "report.pdf"
    writeReport(path, 3)
    var r = openPdf(readFile(path))
    let pages = r.readPages()
    doAssert pages.pageCount == 3, "wrong number of report pages"
    for i in 0 ..< pages.pageCount:
      var scanner: ContentScanner
      for content in r.page(pages, i).contents:
        scanner.addStream(r.decoded(content))
      var rules, labels: int
      var code = scanner.nextOperator()
      while code != NoOperator:
        rules += int(code == op"S")
        labels += int(code == op"Tj")
        code = scanner.nextOperator()
      doAssert rules == ReportRows and labels == 2 * ReportRows + 3, "missing table"

  block maps:
    for packed in [false, true]:
      let path = dir / "map.pdf"
      writeMap(path, 3, 13, 127, packed)
      var r = openPdf(readFile(path))
      let
        pages = r.readPages()
        layers = r.layers()
        page = r.page(pages, 0)
        drawing = r.drawList(page, layers)
      doAssert pages.pageCount == 1 and layers.list.len == 3, "wrong map size or layers"
      doAssert drawing.list.pathCount == 13, "wrong line count"

      var
        scanner: ContentScanner
        text: seq[byte]
        letters: array[3, int]
        layer = -1
      scanner.addStream(r.decoded(page.contents[0]))
      var code = scanner.nextOperator()
      while code != NoOperator:
        case code
        of op"BDC":
          inc layer
        of op"Tj":
          doAssert scanner.readString(1, text), "missing text operand"
          letters[layer] += text.len
        else:
          discard
        code = scanner.nextOperator()
      doAssert letters == [42, 42, 43], "wrong letters per layer"

      for i in 0 ..< layers.list.len:
        var states = @[false, false, false]
        states[i] = true
        let shown = drawing.list.shown(states)
        var lines: int
        for item in drawing.list.items:
          lines += int(shown[item.vis.int] and item.kind == dkStroke)
        doAssert lines == (i + 1) * 13 div 3 - i * 13 div 3,
          "map lines are assigned to the wrong layer"
      let content = r.load(page.contents[0])
      doAssert ("Filter" in content.streamDict) == packed,
        "map stream has the wrong packing"

  block objects:
    let path = dir / "objects.pdf"
    writeObjects(path, 7)
    var r = openPdf(readFile(path))
    doAssert r.readPages().pageCount == 1, "missing page in the object fixture"
    let
      root = r.resolve(r.trailer["Root"])
      index = r.resolve(root.dictVal["BenchObjects"])
    doAssert index.arrayVal.len == 7, "wrong number of small objects"
    for i, value in index.arrayVal:
      doAssert r.resolve(value).intVal == i, "wrong small object"

main()
