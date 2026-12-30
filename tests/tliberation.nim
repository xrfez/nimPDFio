## Each writing case failed to compile before nimPDFio/liberation was available.
## Leaving the table header in Helvetica rejects its Greek text. Removing the
## missing-glyph advice leaves only the Liberation Sans name and code point.
## The ten-word file is compared with the size of the original font.

import std/[assertions, os, osproc, strutils, tempfiles, typedthreads]
import nimPDFio
import nimPDFio/liberation

const
  Sample = "Café café Ωμέγα Москва один два три four five six"
  FontPath =
    currentSourcePath().parentDir.parentDir / "src" / "nimPDFio" / "standins" /
    "LiberationSans-Regular.ttf"

proc documentWith(face: FontFace, text: string): string =
  var c: Content
  c.text(72, 700, face, 14, text)
  var d = initPdfDocument()
  d.addPage(PageLetter, c)
  d.finish()
  d.take()

proc pageText(bytes: string, index = 0): string =
  var pdf = openPdf(bytes)
  pdf.text(pdf.page(pdf.readPages, index)).text.strip

block allFaces:
  template checkFamily(family, familyName: untyped) =
    for (face, suffix) in [
      (liberationFace(family), ""),
      (liberationFace(family, lsBold), "-Bold"),
      (liberationFace(family, lsItalic), "-Italic"),
      (liberationFace(family, lsBoldItalic), "-BoldItalic"),
    ]:
      doAssert face.name == "Liberation" & familyName & suffix, face.name
      for text in ["Café", "Ωμέγα", "Москва"]:
        doAssert face.firstUnencodable(text) == -1, face.name & " lacks " & text

  checkFamily(lfSans, "Sans")
  checkFamily(lfSerif, "Serif")
  checkFamily(lfMono, "Mono")

block documentRoundTrip:
  let face = liberationFace()
  let bytes = documentWith(face, Sample)
  doAssert bytes.pageText == Sample, bytes.pageText
  doAssert "/FontFile2" in bytes and "+LiberationSans" in bytes
  doAssert bytes.len < 20_000 and bytes.len < getFileSize(FontPath) div 10,
    "ten-word PDF is " & $bytes.len & " bytes"
  echo "Ten-word PDF ", bytes.len, " bytes, full TTF ", getFileSize(FontPath), " bytes"

  let pdftotext = findExe("pdftotext")
  if pdftotext.len > 0:
    let folder = createTempDir("nimPDFio-liberation-", "")
    defer:
      removeDir(folder)
    let path = folder / "sample.pdf"
    writeFile(path, bytes)
    let (text, code) =
      execCmdEx(quoteShellCommand([pdftotext, "-raw", "-enc", "UTF-8", path, "-"]))
    doAssert code == 0 and text.strip == Sample, text
  else:
    doAssert not (defined(linux) and existsEnv("CI")), "pdftotext is missing"
    echo "Skipping Liberation text extraction by Poppler (pdftotext is missing)"

block reportRoundTrip:
  let theme = liberationTheme(lfSerif)
  let boldItalic = liberationFace(lfSerif, lsBoldItalic)
  var r = initReport(PageA4, theme = theme, footer = "Σελίδα $page/$pages")
  r.heading("Отчёт")
  r.paragraph(
    "Café ",
    bold("Ελλάδα "),
    italic("Москва "),
    textRun("Résumé", boldItalic, 11),
  )
  r.beginTable([column("Όνομα"), column("Число")])
  r.row("Αθήνα", 2)
  r.endTable()
  r.newPage()
  r.paragraph("Готово")
  r.finish()
  let bytes = r.take()
  let text = bytes.pageText
  for word in [
    "Отчёт", "Café", "Ελλάδα", "Москва", "Résumé", "Όνομα",
    "Число", "Αθήνα", "Σελίδα 1/2",
  ]:
    doAssert word in text, word & " missing from " & text
  doAssert "Готово" in bytes.pageText(1) and
    "Σελίδα 2/2" in bytes.pageText(1)
  for suffix in ["", "-Bold", "-Italic", "-BoldItalic"]:
    doAssert "+LiberationSerif" & suffix & "/" in bytes, "report lacks serif" & suffix
  doAssert "/BaseFont/Helvetica" notin bytes, "report used a standard font"

block missingGlyph:
  let face = liberationFace()
  var c: Content
  try:
    c.text(0, 0, face, 10, "中")
    doAssert false, "Liberation Sans accepted U+4E2D"
  except PdfEncodingError as error:
    doAssert int(error.rune) == 0x4E2D
    doAssert "LiberationSans" in error.msg and "U+4E2D" in error.msg and
      "TrueType font that covers it" in error.msg, error.msg
  doAssert c.bytes == ""

type Job = tuple[font: FontFace, text, expected: string]

proc writeOnThread(job: Job) {.thread.} =
  doAssert documentWith(job.font, job.text) == job.expected, job.text

block sharedFace:
  let face = liberationFace(lfMono)
  let other = documentWith(face, "Αθήνα")
  let first = documentWith(face, "Москва")
  doAssert other.pageText == "Αθήνα" and first.pageText == "Москва"

  var workers: array[2, Thread[Job]]
  createThread(workers[0], writeOnThread, (face, "Αθήνα", other))
  createThread(workers[1], writeOnThread, (face, "Москва", first))
  joinThreads(workers)
