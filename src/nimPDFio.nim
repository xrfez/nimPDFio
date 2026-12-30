## Writes PDF files page by page, and opens PDF files to read their text, objects, pages,
## images, page labels, bookmarks, annotations, layers, map positions, streams and what
## they say about themselves, or to change them. Works on bytes held in memory and opens no
## file.
##
## `openPdf` starts reading, `editPdf` starts changing a file, `initPdfDocument` starts
## writing, and `initReport` starts a report that lays its pages out.
## Build with the C or C++ backend and ORC, ARC, or Atomic ARC.

include nimPDFio/buildmode
import nimPDFio/[objects, serialize, filewriter, document, stdfonts, content]
import nimPDFio/write/[fontface, image, layer, links, report]
import nimPDFio/paint/color
import nimPDFio/images/pixels
import
  nimPDFio/
    [filters, geometry, imagefile, imagelist, limits, mapposition, pagetext, reader]
import nimPDFio/draw/[find, words]
import
  nimPDFio/doc/[
    annotations, annotwalk, bookmarks, catalog, info, infojoin, layers, mapread,
    pagelabels, pages, targets,
  ]
import nimPDFio/edit/[edit, whole]
import nimPDFio/edit/pages as pagepicks

export objects except mpairs
export serialize
export document except hasPicture, putForm, requireLinkedPages, reserveForm
export filewriter except requireOpen
export content except addFaceName, takeBytes, faceGlyphs, FaceGlyph, links
export stdfonts except checkSize, encodedBytes
export fontface except characterOf, glyphs, parsed, rankedGlyphs
export image.ImageHandle
export layer.LayerHandle
export links.LinkTarget, links.toPage, links.toWeb
export report
export infojoin.InfoPlace, infojoin.Standard, infojoin.StandardClaim
export color.Rgb
export pixels.Pixels, pixels.ImageFault, pixels.toPng
export geometry.Quad
export limits except checkStop, limitError, syntaxError
export reader except
  addNote, entryOf, isProtected, keepSpace, memoryBytes, opening, peek, spaces
export
  annotations, catalog, filters, imagefile, imagelist, layers, mapposition, mapread,
  pagetext
export bookmarks except OutlinePart, OutlineWalk, nextPart, readNumber, startOutline
export pagelabels except
  LabelRange, LabelStyle, labelRanges, lsDecimal, lsLowerLetters, lsLowerRoman, lsNone,
  lsUpperLetters, lsUpperRoman
export info except toDocumentDate
export pages except
  EntryState, InheritedKeys, PageLeaf, PageNode, TreeKind, displaySizeInUnits,
  entryState, esAbsent, esUsable, esWrong, faultOf, leaves, listPages, nodes, pageDict,
  tkNeither, tkNode, tkPage, treeKind
export targets except isCounted, readTarget, startPage, textBytes
export
  annotwalk.AnnotationFault, annotwalk.AnnotationFlag, annotwalk.AnnotationKind,
  annotwalk.AppearanceState
export find
export words except matchQuad
export edit except
  Stored, addNote, catalog, change, changes, endUndo, findRoot, limits, lookUp,
  pageList, peek, readUnchanged, startUndo
export pagepicks, whole
