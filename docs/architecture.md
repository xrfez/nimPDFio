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

Dictionaries keep keys in insertion order. Replacing a value preserves its position.
The serializer derives a stream's `/Length` from its data and leaves the original dictionary
intact. It stages the object's bytes before adding them to the caller's string.
