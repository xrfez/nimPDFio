## The bundled faces, from the original files through drawing and linking.
## Before the optional module existed, this test failed to import it.
## Emptying the licence still passed the comparison with the file. Its hash check fails.
## Flipping a font byte, parsing an empty program, supplying the wrong face or style,
## and using the width of W each failed the corresponding check.
## Restricting choices to Sans, removing the single-family set, dropping the callback,
## removing fonts from the picture or a thread, and linking all faces in a family-only
## or unused-import probe each made its check fail.

import std/[assertions, options, os, osproc, strformat, strutils, tempfiles, unicode]
import checksums/sha2
import nimPDFio/[reader, standins, stdfonts]
import nimPDFio/doc/[layers, pages]
import nimPDFio/draw/[interpret, list]
import nimPDFio/fonts/sfnt
import nimPDFio/picture/picture
import ./fuzz/fdocpages

const
  Root = currentSourcePath().parentDir.parentDir
  FontDir = Root / "src" / "nimPDFio" / "standins"
  LicenseHash = "93fed46019c38bbe566b479d22148e2e8a1e85ada614accb0211c37b2c61c19b"
  Libraries = [
    "deps/bearssl", "deps/checksums/src", "deps/nimcrypto", "deps/nimdeflate/src",
    "deps/nimjpegio/src",
  ]
  Letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
  Sample = "The quick brown fox jumps over 0123456789."
  Width = 640
  Row = 29
  Faces = [
    (
      sfHelvetica, "LiberationSans-Regular",
      "76d04c18ea243f426b7de1f3ad208e927008f961dc5945e5aad352d0dfde8ee8",
    ),
    (
      sfHelveticaBold, "LiberationSans-Bold",
      "788abee4c806d660e8aee46689dd8540cd4bb98da03dcc9d171ce3efd99a9173",
    ),
    (
      sfHelveticaOblique, "LiberationSans-Italic",
      "e5bae5c4cde31f22142753855f4f8fb86da6ff39955ed3c0a11248b0d16948b0",
    ),
    (
      sfHelveticaBoldOblique, "LiberationSans-BoldItalic",
      "698da70fc191cc5f33ad4d6d3fe830fe4624b898ea2e3169955928b7c491f1ee",
    ),
    (
      sfTimesRoman, "LiberationSerif-Regular",
      "058ea80864aef09a23f45cbec2bb5400bc3dfbdea01c3f10538a21fcb497fb74",
    ),
    (
      sfTimesBold, "LiberationSerif-Bold",
      "d754ba427cfe0bca54ae052384baa8f842da5bd6550ad4da024ac441e7a7d5ce",
    ),
    (
      sfTimesItalic, "LiberationSerif-Italic",
      "0e3dea9f8d613e006ccfa62201f33e265d19167bd0907725c3e145368b04fc2e",
    ),
    (
      sfTimesBoldItalic, "LiberationSerif-BoldItalic",
      "f17db8af71e24d2066b587546021d4f0b296be389512b658dec3c09affeb11a7",
    ),
    (
      sfCourier, "LiberationMono-Regular",
      "f2b83c763e8afd21709333370bed4774337fae82267937e2b5aea7e2fbd922c1",
    ),
    (
      sfCourierBold, "LiberationMono-Bold",
      "bd62a0672d0b9b6710b01df434c80ad54fa5f0835207eb7b17b7a761463067bb",
    ),
    (
      sfCourierOblique, "LiberationMono-Italic",
      "605c01c711b44480a7508d349dfbf3264e81fa43d69e61cfa7d10b86e764c4d1",
    ),
    (
      sfCourierBoldOblique, "LiberationMono-BoldItalic",
      "79451f3c09fe25116098853b7a2ca6e2436220ccc11af022979adbcf195be130",
    ),
  ]

func fontPath(name: string): string =
  FontDir / name & ".ttf"

proc checkWidths(font: SfntFont, standard: StandardFont) =
  for letter in Letters:
    let glyph = font.glyphOf(Rune(ord(letter)))
    doAssert glyph > 0, &"{font.postScriptName} has no {letter}"
    let
      width =
        (font.advanceWidth(glyph) * 1000 + font.unitsPerEm div 2) div font.unitsPerEm
      expected = int(standard.textWidth(1000, $letter))
    doAssert width == expected, &"{font.postScriptName} {letter}: {width} vs {expected}"

block licence:
  doAssert liberationLicense == readFile(FontDir / "LICENSE"), "bundled licence differs"
  doAssert $secureHash(static Sha_256, liberationLicense) == LicenseHash,
    "bundled licence hash differs"

let all = liberationFonts()

block filesAndStyles:
  doAssert all.len == Faces.len, "expected twelve bundled faces"
  for i, (standard, name, digest) in Faces:
    let bytes = readFile(fontPath(name))
    doAssert $secureHash(static Sha_256, bytes) == digest,
      name & " differs from release 2.1.5"
    let font = parseSfnt(bytes, high(uint16).int)
    doAssert font.damagedTables.len == 0, name & " has damaged tables"
    doAssert all[i].name == font.postScriptName and
      font.postScriptName == name.replace("-Regular", ""),
      name & " has the wrong PostScript name"
    let family = font.familyName
    doAssert family.replace(" ", "") == name.split('-')[0],
      name & " has the wrong family"
    var styles: set[FaceStyle]
    let selection = font.os2.get.selection
    if (selection and (1 shl 5)) != 0:
      styles.incl fsBold
    if (selection and 1) != 0:
      styles.incl fsItalic
    if family == "Liberation Serif":
      styles.incl fsSerif
    if font.fixedPitch:
      styles.incl fsFixed
    doAssert all[i].styles == styles, name & " styles differ from its tables"
    checkWidths(font, standard)

func sheet(names: openArray[string]): string =
  let height = names.len * Row
  var resources, content = ""
  for i, name in names:
    resources.add &"/F{i}<</Type/Font/Subtype/Type1/BaseFont/{name}/Encoding/WinAnsiEncoding>>"
    content.add &"BT /F{i} 16 Tf 10 {height - i * Row - 21} Td ({name}: {Sample}) Tj ET\n"
  fileOf(
    [
      "<</Type/Catalog/Pages 2 0 R>>",
      "<</Type/Pages/Kids[3 0 R]/Count 1>>",
      &"<</Type/Page/Parent 2 0 R/MediaBox[0 0 {Width} {height}]/Resources 4 0 R/Contents 5 0 R>>",
      "<</Font<<" & resources & ">>>>",
      &"<</Length {content.len}>>stream\n{content}endstream",
    ],
    "<</Size 6/Root 1 0 R>>",
  )

proc drawn(bytes: string, fonts: StandIns): DrawList =
  var r = openPdf(bytes)
  r.drawList(r.page(r.readPages, 0), r.layers, fonts).list

proc checkNames(list: DrawList, expected: openArray[string]) =
  doAssert list.fonts.len == expected.len
  for i, name in expected:
    let font = list.fonts[i]
    doAssert font.standIn == name, &"{font.name} chose {font.standIn}, expected {name}"
    doAssert font.unshaped == 0, font.name & " has text without shapes"

var standardNames, liberationNames: seq[string]
for (standard, name, _) in Faces:
  standardNames.add $standard
  liberationNames.add name.replace("-Regular", "")
let standardSheet = sheet(standardNames)

block choices:
  let
    aliases =
      ["Arial", "ArialMT", "Arial,Bold", "TimesNewRomanPS-BoldItalicMT", "CourierNew"]
    names = standardNames & @aliases
  drawn(sheet(names), all).checkNames(
    liberationNames &
      @[
        liberationNames[0],
        liberationNames[0],
        liberationNames[1],
        liberationNames[7],
        liberationNames[8],
      ]
  )

block singleFamily:
  for family, faces in [liberationSans(), liberationSerif(), liberationMono()]:
    let first = 4 * family
    doAssert faces.len == 4, "expected four faces in one family"
    drawn(sheet(standardNames[first .. first + 3]), standIns(faces)).checkNames(
      liberationNames.toOpenArray(first, first + 3)
    )

proc askedFor(face: StandIn): StandIns =
  result.ask = proc(wish: FontWish): Option[StandIn] =
    some(face)

block callback:
  let face = liberationSerif()[3]
  drawn(sheet(["Arial"]), askedFor(face)).checkNames([liberationNames[7]])

proc checkInk(image: Picture, lines: int) =
  for line in 0 ..< lines:
    var ink = 0
    for pixel in line * Row * Width ..< (line + 1) * Row * Width:
      if image.rgba[4 * pixel + 3] != 0:
        inc ink
    doAssert ink > 100, &"line {line + 1} has no visible text"

block pictured:
  let
    height = Faces.len * Row
    view = PictureView(
      toPixels: [1.0, 0, 0, -1, 0, height.float64], width: Width, height: height
    )
    drawing = drawn(standardSheet, all)
    image = drawing.picture(drawing.shown([]), view, Width * height)
  checkInk(image, Faces.len)
  doAssert image.skipped[dkGlyphs] == 0, "some bundled letters were skipped"
  let folder = getEnv("NIMPDFIO_STANDINS_SHEET")
  if folder.len != 0:
    writeFile(folder / "sheet.pdf", standardSheet)
    var ppm = &"P6\n{Width} {height}\n255\n"
    for pixel in 0 ..< Width * height:
      let white = char(255 - image.rgba[4 * pixel + 3])
      ppm.add white.repeat(3)
    writeFile(folder / "nimPDFio.ppm", ppm)

type DrawJob = object
  bytes: string
  fonts: ptr StandIns
  list: DrawList

proc drawPage(job: ptr DrawJob) {.thread.} =
  job.list = drawn(job.bytes, job.fonts[])

block shared:
  let expected = drawn(standardSheet, all)
  var
    jobs: array[2, DrawJob]
    threads: array[2, Thread[ptr DrawJob]]
  for i, job in jobs.mpairs:
    job = DrawJob(bytes: standardSheet, fonts: addr all)
    createThread(threads[i], drawPage, addr job)
  joinThreads(threads)
  for job in jobs:
    job.list.checkNames(liberationNames)
    doAssert job.list == expected, "thread drew a different list"

proc buildSize(folder, source: string): int64 =
  let input = folder / "probe.nim"
  let binary = folder / "probe".addFileExt(ExeExt)
  writeFile(input, source)
  var args = @[
    getCurrentCompilerExe(),
    "c",
    "-d:release",
    "--opt:size",
    "--parallelBuild:1",
    "--hints:off",
    "--warnings:off",
    "--path:" & (Root / "src"),
    "--nimcache:" & (folder / "cache"),
    "--out:" & binary,
  ]
  for library in Libraries:
    args.add "--path:" & (Root / library)
  args.add input
  let (output, status) = execCmdEx(quoteShellCommand(args), workingDir = Root)
  doAssert status == 0, output
  getFileSize(binary)

block size:
  const
    Base = "import nimPDFio\n"
    Optional = "import nimPDFio/standins\n"
    Output = "echo sfHelvetica.textWidth(10, \"Test\")\n"
  let folder = createTempDir("nimPDFio-standins-", "")
  defer:
    removeDir(folder)
  let
    baseline = buildSize(folder, Base & Output)
    unused = buildSize(folder, Base & Optional & Output)
  const Overhead = 256 * 1024
  doAssert abs(unused - baseline) < 16 * 1024, "an unused import added font bytes"
  var allBytes: int64
  for family, call in ["liberationSans", "liberationSerif", "liberationMono"]:
    var fontBytes: int64
    for i in family * 4 ..< family * 4 + 4:
      fontBytes += getFileSize(fontPath(Faces[i][1]))
    allBytes += fontBytes
    let subset =
      buildSize(folder, Base & Optional & Output & "discard " & call & "()\n")
    doAssert subset - baseline in fontBytes .. fontBytes + Overhead,
      &"{call} linked the wrong amount of data: {subset - baseline} bytes"
    echo call, " ", subset, " bytes"
  let full = buildSize(folder, Base & Optional & Output & "discard liberationFonts()\n")
  doAssert full - baseline in allBytes .. allBytes + Overhead,
    "full set has the wrong size"
  echo "No import ",
    baseline, " bytes, unused import ", unused, " bytes, all ", full, " bytes"
