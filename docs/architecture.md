# nimPDFio architecture

## Modules

- `src/nimPDFio.nim` re-exports the public API. Use `import nimPDFio`.
- `src/nimPDFio/objects.nim` defines the shared object model and its errors.
- `src/nimPDFio/serialize.nim` appends an object's PDF representation to a caller-owned string.
- `src/nimPDFio/filewriter.nim` writes indirect objects and the classic cross-reference table.
- `src/nimPDFio/stdfonts.nim` maps UTF-8 to WinAnsiEncoding for Courier and Courier-Bold.
- `src/nimPDFio/content.nim` builds page operators and records the fonts they select.
- `src/nimPDFio/document.nim` builds pages, their tree, the catalog and optional metadata.

## Layers and imports

The object model imports no library modules. The serializer depends on the object model.
Reader and writer modules use the shared model and keep their other library imports within
their own layer.
The core works on bytes and is independent of files and GUI toolkits.

## Data ownership

PDF objects are Nim values. Copies can be edited independently, including nested arrays,
dictionaries and stream data. An indirect reference stores an object number and a generation
number. Cycles in a PDF are represented through these number pairs.
The `toPdf` conversions can take ownership of names, strings, arrays, dictionaries and stream
data at their last use.

Dictionaries keep keys in insertion order. Replacing a value preserves its position.
`initPdfDict` takes a sequence of pairs and keeps each key's first position and last
value. At the sequence's last use, it moves the retained keys and values into the dictionary.
Construction takes O(n log n) time for bounded key lengths and uses O(n) temporary storage.
The serializer derives a stream's `/Length` from its data and leaves the original dictionary
intact. It validates and encodes the dictionary before appending the stream data directly to
the caller's separate destination string. A `PdfValueError` leaves the destination bytes intact.

## File writing

`initPdfWriter` starts a PDF 1.7 file by default. Each `reserve` allocates a generation-zero
reference. `put` writes that object once, in any order, and `add` does both operations.
The writer keeps one 64-bit offset per object. Each `take` transfers the pending bytes
to the caller and advances the base offset for the next chunk.

`finish` checks that every reservation was written, every object offset fits ten digits
and the catalog and optional information dictionary references are allocated. It raises
`PdfValueError` on failure. On success it appends the table, trailer and end marker.
Only `take` is valid thereafter. Concatenate all chunks in order, including this last one.

## Page content

`Content` owns the stream bytes and a set of standard fonts. Each `text` call
builds a complete text object before appending it and recording the font.
The font's PDF name doubles as its resource key. The literal string keeps
WinAnsi bytes intact and escapes parentheses and backslashes. Numeric operands
use the serializer's six-decimal precision and magnitude limit of 1e12.

`firstUnencodable` returns a UTF-8 byte offset or -1. Both `text` and `textWidth`
raise `PdfEncodingError` with the offending rune if it has no mapping. Each
encoded character advances by 0.6 times the point size. Invalid UTF-8 and
font sizes outside 0.000001 to 1e12 points raise `PdfValueError`.

`line` strokes a black segment. `fillRect` takes RGB components in [0, 1].
Each operation saves and restores the graphics state so that the fill colour
and line width stay local. Line widths and rectangle dimensions have the
same range as font sizes. Invalid drawing operands leave `Content` unchanged.

## Page-by-page writing

`initPdfDocument` creates a writer and optionally writes an information dictionary.
ASCII titles are stored directly. Other UTF-8 titles use UTF-16BE with a byte order mark.
The creation date is a PDF date string supplied by the caller. Omitting it leaves
`/CreationDate` out of the file, so repeated writes with the same inputs are deterministic.

`addPage` writes an uncompressed content stream and a page dictionary with its own
media box and resources. It reserves the page's parent before writing the page.
For a raw stream, the caller supplies any resources. For `Content`, the document
writes a Type 1 font object on first use and keeps its reference across `take`
calls. Each page lists only its own fonts, in enum order. A page without text
has an empty resource dictionary. Calling `take` after each page releases the
output bytes to the caller.

Each level keeps one open node with at most 32 child references and a count of
descendant pages. When a new sibling is needed, the full node gets a parent in the
next level and is written immediately. This can propagate up the tree. At `finish`
the remaining nodes are written from the bottom up. The last node has no parent
and becomes the catalog's `/Pages` root. The document retains the writer's offset
table, font references and the open nodes between pages. An empty document
raises `PdfValueError` at `finish`.
