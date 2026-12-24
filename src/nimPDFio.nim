## Writes PDF files page by page, and opens PDF files to read their objects, pages,
## layers, map positions and streams. Works on bytes held in memory and opens no file.
##
## `openPdf` starts reading, `initPdfDocument` starts writing.

import nimPDFio/[objects, serialize, filewriter, document, stdfonts, content]
import nimPDFio/write/[fontface, image]
import nimPDFio/[filters, limits, mapposition, reader]
import nimPDFio/doc/[catalog, layers, mapread, pages, targets]

export objects, serialize, document
export filewriter except requireOpen
export content except addFaceName, takeBytes, faceGlyphs, FaceGlyph
export stdfonts except checkSize, encodedBytes
export fontface except characterOf, glyphs, parsed, rankedGlyphs
export image.ImageHandle
export limits except limitError, syntaxError
export reader except addNote, keepSpace, memoryBytes, spaces
export catalog, filters, layers, mapposition, mapread, pages, targets
