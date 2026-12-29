## Writes PDF files page by page, and opens PDF files to read their objects, pages,
## page labels, bookmarks, annotations, layers, map positions, streams and what they say
## about themselves, or to change them. Works on bytes held in memory and opens no file.
##
## `openPdf` starts reading, `editPdf` starts changing a file, `initPdfDocument` starts
## writing, and `initReport` starts a report that lays its pages out.
## Build with the C or C++ backend and ORC, ARC, or Atomic ARC.

include nimPDFio/buildmode
import nimPDFio/[objects, serialize, filewriter, document, stdfonts, content]
import nimPDFio/write/[fontface, image, layer, report]
import nimPDFio/paint/color
import nimPDFio/[filters, limits, mapposition, reader]
import
  nimPDFio/doc/[
    annotations, annotwalk, bookmarks, catalog, info, infojoin, layers, mapread,
    pagelabels, pages, targets,
  ]
import nimPDFio/edit/[edit, whole]
import nimPDFio/edit/pages as pagepicks

export objects except mpairs
export serialize
export document except hasPicture, putForm, reserveForm
export filewriter except requireOpen
export content except addFaceName, takeBytes, faceGlyphs, FaceGlyph
export stdfonts except checkSize, encodedBytes
export fontface except characterOf, glyphs, parsed, rankedGlyphs
export image.ImageHandle
export layer.LayerHandle
export report
export infojoin.InfoPlace, infojoin.Standard, infojoin.StandardClaim
export color.Rgb
export limits except checkStop, limitError, syntaxError
export reader except
  addNote, entryOf, isProtected, keepSpace, memoryBytes, opening, peek, spaces
export
  annotations, bookmarks, catalog, filters, layers, mapposition, mapread, pagelabels
export info except toDocumentDate
export pages except
  EntryState, InheritedKeys, PageLeaf, PageNode, entryState, faultOf, leaves, listPages,
  nodes, pageDict
export targets except startPage, textBytes
export
  annotwalk.AnnotationFault, annotwalk.AnnotationFlag, annotwalk.AnnotationKind,
  annotwalk.AppearanceState
export edit except
  Stored, addNote, change, changes, findRoot, isLeftBehind, keepPart, leaveBehind,
  limits, lookUp, pageList, readUnchanged, removePage, tellsOfRemoved
export pagepicks, whole
