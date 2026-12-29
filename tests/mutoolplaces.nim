## Reading a place that mutool printed, for the tests that hold our targets against it.

import std/[assertions, options, strutils]
import nimPDFio

proc mutoolPlace*(
    line: string, r: var PdfReader, pages: PdfPages, names: var PdfNames
): string =
  ## The line as far as the place it ends in, with a page from 1 or a web address there.
  ## A named place, as mutool 1.27 prints it, is the page that the name leads to in the
  ## file of `r`. What follows `&` is how to show the page.
  let head = line.split('&')[0]
  const Mark = "#nameddest="
  let at = head.find(Mark)
  if at >= 0:
    let name = head[at + Mark.len .. ^1]
    let found = r.target(pages, names, initPdfDict(@{"Dest": toPdf(name)}))
    doAssert found.kind == tgPage and found.page.isSome, name
    result = head[0 ..< at] & "#page=" & $(found.page.get + 1)
  else:
    result = head
