# nimPDFio architecture

## Modules

- `src/nimPDFio.nim` re-exports the public API. Use `import nimPDFio`.
- `src/nimPDFio/objects.nim` defines the shared object model and its errors.
- `src/nimPDFio/serialize.nim` appends an object's PDF representation to a caller-owned string.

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
`initPdfDict` groups raw key bytes with temporary storage to build a dictionary in bulk.
Each key keeps its first position and its last value. Grouping takes time linear in the
number of pairs and the total key bytes. The dictionary stores only the ordered entries.
The serializer derives a stream's `/Length` from its data and leaves the original dictionary
intact. It validates and encodes the dictionary before appending the stream data directly to
the caller's string. A `PdfValueError` leaves the destination bytes intact.
