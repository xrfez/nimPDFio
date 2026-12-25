## Pictures as blocks of a report.
##
## Seen to fail: each check of the picture was removed alone. Without the check of the open
## table or of the handle `refusals` saw no refusal; without the check of the sides it got
## another message, and without that of the width or height no refusal. Without the look at
## the open scope a heading went into the scope and was lost (`openScope`). With waiting
## headings drawn before the page break `headingsGoAlong` failed, and without the room
## after the picture `placedBetweenText`.

import std/[assertions, math, options, random, sequtils, strutils]
import nimPDFio
import nimPDFio/write/report
import nimPDFio/draw/scan

type Box = object ## What a page shows: a line of text at its baseline, or a picture.
  picture: bool
  text: string
  x, y, width, height, size: float64

proc boxes(pdf: string): seq[seq[Box]] =
  var reader = openPdf(pdf)
  result = @[]
  let pages = reader.readPages()
  for i in 0 ..< pages.pageCount:
    var scan: ContentScanner
    for stream in reader.page(pages, i).contents:
      scan.addStream(reader.decoded(stream))
    var
      found: seq[Box]
      text, picture: Box
      font: string
      bytes: seq[byte]
    var oper = scan.nextOperator()
    while oper != NoOperator:
      case oper
      of op"Tf":
        doAssert scan.readName(2, font)
        text.size = scan.number(1)
      of op"Td":
        text.x = scan.number(2)
        text.y = scan.number(1)
      of op"Tj":
        doAssert scan.readString(1, bytes)
        text.text = bytes.mapIt(char(it)).join
        found.add text
      of op"cm":
        picture = Box(
          picture: true,
          width: scan.number(6),
          height: scan.number(3),
          x: scan.number(2),
          y: scan.number(1),
        )
      of op"Do":
        found.add picture
      else:
        discard
      oper = scan.nextOperator()
    result.add found

proc pictures(page: seq[Box]): seq[Box] =
  page.filterIt(it.picture)

proc near(a, b: float64): bool =
  abs(a - b) < 0.001

proc dot(r: var Report): ImageHandle =
  r.document.addImage(2, 2, 1, "\x00\x80\x80\xff")

proc small(height: float64): Report =
  ## 120 points of width and `height` of room, without gaps around headings.
  let theme = ReportTheme(
    left: some(10.0),
    right: some(10.0),
    top: some(5.0),
    bottom: some(5.0),
    headingAbove: [0.0, 0, 0],
    headingBelow: [0.0, 0, 0],
  )
  initReport(PageSize(width: 140, height: height + 10), theme = theme, footer = "")

template refused(message: string, body: untyped) =
  var raised = false
  try:
    body
  except PdfValueError as error:
    raised = true
    doAssert message in error.msg, error.msg
  doAssert raised, "expected " & message

proc done(r: var Report): seq[seq[Box]] =
  r.finish()
  r.take().boxes

block alignment:
  var r = small(300)
  let art = r.dot
  r.picture(art, 40, 10)
  r.picture(art, 40, 10, taCentre)
  r.picture(art, 40, 10, align = taRight)
  let shown = r.done[0]
  doAssert shown.mapIt(it.x) == @[10.0, 50, 90], $shown
  for box in shown:
    doAssert box.width == 40 and box.height == 10

block placedBetweenText:
  # As the first block, after a paragraph, after headings, after space and by hand, last.
  var r = initReport(PageA4, footer = "")
  let
    art = r.dot
    top = r.y
    left = r.left
  r.picture(art, 100, 50)
  doAssert near(r.y, top - 58), $r.y # 8 between blocks, as after a paragraph.
  r.paragraph("Before.")
  let afterText = r.y
  r.picture(art, 100, 50)
  r.paragraph("After.")
  r.heading("One")
  r.heading("Two", 2)
  let belowHeadings = r.y
  r.picture(art, 100, 50)
  r.space(20)
  let spaced = r.y
  r.picture(art, 100, 50)
  r.content().line(left, r.y, left + 10, r.y, 1)
  r.moveTo(r.y - 30)
  let moved = r.y
  r.picture(art, 100, 50)
  let shown = r.done
  doAssert shown.len == 1
  let found = shown[0].pictures
  doAssert found.len == 5
  for (box, above) in zip(found, [top, afterText, belowHeadings, spaced, moved]):
    doAssert near(box.y + box.height, above), $box & " below " & $above
  # The text around stands clear of the picture.
  let texts = shown[0].filterIt(not it.picture)
  doAssert texts[0].y > found[1].y + 50 and texts[1].y + texts[1].size < found[1].y

block footOfPage:
  var r = small(100)
  let art = r.dot
  r.picture(art, 120, 100) # Exactly as wide and as high as the room.
  r.picture(art, 10, 60)
  r.moveTo(45)
  r.picture(art, 10, 40) # Exactly the rest of the page.
  r.moveTo(45)
  r.picture(art, 10, 40.1)
  let shown = r.done
  doAssert shown.len == 3, $shown
  doAssert shown[0] == @[Box(picture: true, x: 10, y: 5, width: 120, height: 100)],
    $shown[0]
  doAssert shown[1].len == 2 and near(shown[1][1].y, 5), $shown[1]
  doAssert shown[2].len == 1 and near(shown[2][0].y, 105 - 40.1), $shown[2]

block headingsGoAlong:
  var r = small(100)
  let art = r.dot
  r.picture(art, 10, 60)
  r.heading("Head")
  r.picture(art, 10, 40)
  let shown = r.done
  doAssert shown.len == 2
  doAssert shown[0].len == 1
  doAssert shown[1].len == 2 and shown[1][0].text == "Head" and shown[1][1].picture

block oneObject:
  var
    r = initReport(PageA6, footer = "")
    bytes = ""
  let art = r.dot
  for i in 1 .. 100:
    r.picture(art, 200, 90)
    bytes.add r.take()
  r.finish()
  bytes.add r.take()
  doAssert bytes.count("/Image") == 1, $bytes.count("/Image")
  let shown = bytes.boxes
  doAssert shown.len > 10 and shown.mapIt(it.len).sum == 100

  var whole = initReport(PageA6, footer = "")
  let same = whole.dot
  for i in 1 .. 100:
    whole.picture(same, 200, 90)
  whole.finish()
  doAssert whole.take() == bytes, "draining after each block changed the bytes"

block refusals:
  # The report after all refusals gives the bytes of one that never saw them.
  proc run(bad: bool): string =
    var r = small(100)
    let art = r.dot
    r.picture(art, 10, 60)
    r.heading("Head")
    if bad:
      var other = initPdfDocument()
      let foreign = other.addImage(1, 1, 1, "\x00")
      for handle in [foreign, ImageHandle()]:
        refused("report block 3 (page 1): picture handle is not of this document"):
          r.picture(handle, 10, 10)
      for side in [0.0, -1, NaN, Inf, -Inf, 0.0000009, 2e12]:
        refused("picture width outside"):
          r.picture(art, side, 10)
        refused("picture height outside"):
          r.picture(art, 10, side)
      refused("picture needs 120.5 points of width, the margins leave 120.0"):
        r.picture(art, 120.5, 10)
      refused("report block 3 (page 1): report needs 100.5 points, a page has 100.0"):
        r.picture(art, 10, 100.5)
      refused("and the heading above"):
        r.picture(art, 10, 99)
      r.beginTable([column("A")])
      refused("is a table that is still open"):
        r.picture(art, 10, 10)
      r.endTable()
    r.picture(art, 10, 10)
    r.finish()
    r.take()

  # Handles differ between runs, but nothing of them is written.
  doAssert run(true) == run(false)

proc pictureInScope(r: var Report, page: var Content, art: ImageHandle) =
  # The refusal leaves the block, so anything drawn into it would be lost.
  page.saved:
    r.heading("Head")
    r.heading("Held")
    r.picture(art, 10, 60)

block openScope:
  # The first heading would stay behind: neither may be drawn into the open scope.
  var r = small(100)
  let art = r.dot
  refused("report block 3 (page 1)"):
    r.pictureInScope(r.content(), art)
  r.picture(art, 10, 60)
  let shown = r.done
  doAssert shown.len == 2, $shown
  doAssert shown[0].mapIt(it.text) == @["Head"], $shown
  doAssert shown[1].len == 2 and shown[1][0].text == "Held", $shown

block handStateStaysBehind:
  var r = initReport(PageA6, footer = "")
  let art = r.dot
  r.content().saved:
    var path = PdfPath()
    path.rect(0, 0, 1, 1)
    r.content().clip(path)
    r.content().setOpacity(0.25)
    r.content().setFill(rgb(1, 0, 0))
  r.picture(art, 10, 10)
  # Every scope opened before the picture is closed again.
  var open = 0
  for line in r.content().bytes.splitLines:
    if line == "q":
      inc open
    elif line == "Q":
      dec open
    elif " Do " in line:
      doAssert open == 0 and line.startsWith("q ") and line.endsWith(" Q"), line
  doAssert " Do " in r.content().bytes

block afterFinish:
  var r = small(100)
  let art = r.dot
  r.picture(art, 10, 10)
  r.finish()
  doAssertRaises AssertionDefect:
    r.picture(art, 10, 10)

block randomReports:
  var rng = initRand(73)
  for run in 1 .. 200:
    var r = initReport(PageA6, footer = "")
    let
      art = r.dot
      left = r.left
      right = r.right
      bottom = r.bottom
      top = PageA6.height - max(28.0, PageA6.height / 12)
    var headings = 0
    for i in 1 .. rng.rand(3 .. 25):
      case rng.rand(3)
      of 0:
        inc headings
        r.heading("H" & $headings, rng.rand(1 .. 3))
      of 1:
        r.paragraph("words and more words ".repeat(rng.rand(1 .. 12)))
      of 2:
        let align = rng.sample([taLeft, taCentre, taRight])
        r.picture(art, rng.rand(1.0 .. right - left), rng.rand(1.0 .. 250.0), align)
      else:
        r.beginTable([column("A"), column("B")])
        for row in 1 .. rng.rand(1 .. 6):
          r.row(["cell", "value"])
        r.endTable()
    r.paragraph("Last.")
    let done = r.done
    for p, page in done:
      for i, box in page:
        if box.picture:
          doAssert box.x >= left - 0.001 and box.x + box.width <= right + 0.001, $box
          doAssert box.y >= bottom - 0.001 and box.y + box.height <= top + 0.001, $box
          # Blocks follow downwards, so each neighbour must be clear of the picture.
          if i > 0:
            doAssert page[i - 1].y >= box.y + box.height - 0.001, "run " & $run
          if i < page.high:
            let next = page[i + 1]
            let nextTop = next.y + (if next.picture: next.height
            else: next.size * 0.7)
            doAssert nextTop <= box.y + 0.001, "run " & $run & " " & $next
      # Headings stay behind only when the next page starts with the rest of them.
      if page.len > 0 and p < done.high:
        if page[^1].text.startsWith("H"):
          doAssert done[p + 1][0].text.startsWith("H"),
            "run " & $run & " " & $done[p + 1]
