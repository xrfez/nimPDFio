# Reading PDF data

## Opening a file

Import `nimPDFio/reader` and pass the bytes of a whole file to `openPdf`. The
library opens no file itself, and the reader takes ownership of the bytes.
A `PdfReader` can be moved or passed to a proc. Copying one is a compile-time error.

```nim
import nimPDFio/[objects, reader]

var r = openPdf(readFile("report.pdf"))
let catalog = r.resolve(r.trailer["Root"])
for note in r.notes:
  echo note.num, ": ", note.what
```

`openPdf` reads the header, the cross-reference tables and the trailers.
`trailer` borrows the newest trailer. `load(ref)` returns one object, or null for
an object that is free or absent or has another generation. `resolve(value)` returns
the value itself, or follows it through up to `maxReferenceHops` references.

A stream comes back with its data as stored in the file, still encoded. Its
dictionary has no `/Length`, because the length of `streamData` says it. The
writer adds the entry again.

The reader budgets parsed objects and their allocated cache slots against
`maxCachedBytes`, which defaults to 64 MiB. It empties the cache when the next
object would exceed that budget. The data of a
stream is copied from the file at each `load`.

### Updates and tables

The `/Prev` chain is followed through up to `maxPrevHops` older tables. The newest
entry of an object wins, and within one table the first. Linearized files are read
the same way. `/Size` is not consulted. Only entries that are in the file take
memory, whatever number of them a table claims. An object number above `maxObjects`
raises `PdfLimitError`.

Up to 1,024 bytes may precede the header, and offsets in the file count from the
header. The `offset` of a `PdfSyntaxError` counts from the start of the bytes given
to `openPdf`.

Tables are read as written. The last `startxref` must lie in the last 2,048 bytes.
It and each `/Prev` must lead to the keyword `xref`, with at most 16 bytes of white
space or comments before it, and entries keep the numbers their table gives them. A
table is never looked for in another place.

### Faults that are worked around

`notes` lists each of these once, with the object's number or 0 for the file. Notes
about objects appear when the object is loaded.

| Note | What the reader does |
|---|---|
| `nkFileEnd` | Uses the last `startxref`, although `%%EOF` is missing or bytes follow it. A file cut before the `startxref` of an update opens in its state before that update. |
| `nkPrevLoop` | Ends the chain at a table already read. |
| `nkPrevZero` | Ends the chain when `/Prev` is the integer 0. |
| `nkRepeatedEntry` | Takes the first of two different entries in one table. |
| `nkStreamStart` | Starts the data after a lone CR, after blanks and their line end, or directly after `stream`. `/Length` tells which it is. Without a usable `/Length`, blanks count as data. |
| `nkLengthMissing`, `nkLengthWrong` | Searches for the end of the data, as told below. |
| `nkStreamCut` | Finds no `endstream`, and takes the data before `endobj` or up to the next object or table. |
| `nkEndobjMissing` | Takes the object as it is. After a stream whose `/Length` is right, `endobj` is looked for in the next 256 bytes. |
| `nkEmptyObject` | Returns null when `endobj` appears where the object value should be. |

The end of a stream is found in this order:

1. `/Length` is believed when the bytes `endstream` stand after that much data and at
   most one line end. No table entry of another object can change such a stream. A
   `/Length` that leads to a later `endstream` is believed as well.
2. The same is tried from an odd start of the data, with the note `nkStreamStart`.
3. Otherwise the end is searched for, up to the next position where a table lies or
   where the header of an object really stands at the place an entry gives. The first
   `endstream` followed by `endobj` counts, or else the last `endstream`. The line end
   before it is left out. Without any `endstream` the stream is cut: its data ends where
   `/Length` says if `endobj` follows there, or else before the last `endobj`, or else at
   that next position.

A `/Length` that is a chain of more than `maxReferenceHops` references counts as missing.

Entries of 19 or 21 bytes instead of 20 are read without a note. The reader gives none
of the notes `nkOffsetBase`, `nkTableNear` and `nkTableStart`: it does not work around
those faults.

### Errors

A damaged or misplaced table raises `PdfSyntaxError` when the file is opened, also when
offsets count from the first byte instead of the header. An entry that leads to
anything but the object asked for raises it when that object is loaded. A table that
numbers its first entry 1 instead of 0 does that to every object in use. An object's
header must end within 256 bytes of the place its entry gives.

The other objects still load. One wrong entry in a sound file changes no other object
and adds no note, wherever it leads.

A cross-reference stream, a hybrid file with `/XRefStm` and an encrypted file raise
`PdfUnsupportedError`.

## Reading tokens

Use `nimPDFio/lexer` to read PDF tokens from a byte array. `nextToken` skips
white space and comments, returns the token's starting byte offset, and
advances the cursor past the token. At the end it returns `tkEof`.
Keywords keep their spelling. Names and strings contain decoded bytes.
An integer outside the range of `int64` becomes a `tkReal` token with
`beyondInt64` set. The vertical tab is not white space in PDF, so it is part of
the name or keyword it stands in.

`nimPDFio/limits` defines `PdfLimits` and the reader errors. A
`PdfSyntaxError` carries a zero-based byte offset. A `PdfLimitError` names
the exceeded field of `PdfLimits`. A `PdfUnsupportedError` names the PDF
feature. All three derive from `PdfError` in `nimPDFio/objects`.

## Reading one object

Import `nimPDFio/parser` and pass bytes and a mutable cursor to
`parseObject(data, pos)`. The cursor advances past one direct object or
indirect reference and stays at its original position on a syntax or limit
error. Arrays and dictionaries can contain other objects. A repeated
dictionary key retains its first position and takes its last value.
Stream data and indirect object headers are read by `nimPDFio/reader`.
A number's spelling determines its kind, except that an integer outside the
range of `int64` becomes a real. The writer can emit an integer token for a
whole-valued real. A reference to an object that cannot exist, because its number
is 0 or above 2,147,483,647 or its generation is above 65,535, becomes null.
A negative number in a reference is a syntax error.

`PdfLimits` caps names at 1,024 decoded bytes, strings at 16 MiB of decoded
bytes, and numbers at 64 token bytes by default. A single object can have up
to 64 levels of arrays and dictionaries; `maxDepth` can lower that cap but not
raise it. Each dictionary can have up to 1,000,000 input pairs by default,
including repeated keys, and `maxDictEntries` can raise or lower that number.
