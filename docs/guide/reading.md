# Reading PDF data

## Opening a file

Import `nimPDFio` and pass the bytes of a whole file to `openPdf`. The library
opens no file itself, and the reader takes ownership of the bytes.
A `PdfReader` can be moved or passed to a proc. Copying one is a compile-time error.
A program that reads a file passes the file's bytes:

```nim fragment
import nimPDFio

var r = openPdf(readFile("report.pdf"))
```

The example makes its page in memory instead, so it runs as it stands and touches
no file:

```nim
import nimPDFio

var made = initPdfDocument(title = "Report")
made.addPage(PageLetter, "")
made.finish()

var r = openPdf(made.take())
let catalog = r.resolve(r.trailer["Root"])
for note in r.notes:
  echo note.num, ": ", note.what
```

`openPdf` reads the header, the cross-reference tables and the trailers.
`trailer` borrows the newest trailer; for a table that is a stream, that is the stream's
dictionary, with entries such as `/W`. `load(ref)` returns one object, or null for
an object that is free or absent or has another generation. `resolve(value)` returns
the value itself, or follows it through up to `maxReferenceHops` references.

A stream comes back with its data as stored in the file, still encoded. Its
dictionary has no `/Length`, because the length of `streamData` says it. The
writer adds the entry again. "The data of a stream" below tells how to unpack it.

The reader budgets parsed objects and their allocated cache slots against
`maxCachedBytes`, which defaults to 64 MiB. It empties the cache when the next
object would exceed that budget. Unpacked object streams count against it as well and
take precedence over objects and over colour spaces kept by reference. Those colour
spaces count in the same budget, and the oldest of them go when the objects are gone
and there is still no room. A colour space written in place is kept with the resources
it stands in, not in the reader. Such spaces can take up to `maxCachedBytes` more for each
resource dictionary. The data of a stream is copied from the file at each `load`.

`refs` lists the objects in use without loading them. `lookUp(value)` follows a value
like `resolve`, but returns the last reference too, leaves a stream's data in the file,
and takes a damaged object for null with the note `nkObjectUnreadable`.

### Files with a password

A protected file opens with the password of its user or of its owner. Everything loaded
from it is clear, strings and data alike:

```nim fragment
import nimPDFio

try:
  var r = openPdf(readFile("report.pdf"), password = "secret")
  echo r.refs.len
except PdfPasswordError as error:
  echo error.msg
```

Give the password in UTF-8. Many files open with the empty one, which is tried after the
password given. When only the empty one fits, `notes` has `nkPasswordUnneeded`. A file that
does not open raises `PdfPasswordError`. What the owner allows is not enforced.

RC4 with keys of 40 to 128 bits and AES with 128 and 256 bits are read, that is `/V` 1, 2, 4
and 5. A file protected in another way, as for certificates, raises `PdfUnsupportedError`,
and `feature` names what is not known. So does loading one stream whose own crypt filter has
an unknown method. An `/Encrypt` that leads to a value which is no dictionary, or to no
object, is read as none, and `notes` has `nkCryptAbsent`. The object is found by its number:
when it has another generation than the reference says, it is read all the same, and `notes`
has `nkCryptEntry` if it is the dictionary. `notes` has `nkCryptEntry` as well when an entry of
the dictionary is mended, and when a stream names a crypt filter that is not usable. A
dictionary that has lost its `<<`, one too damaged to try a password, and an `/Encrypt` that
leads to an object which cannot be read raise `PdfSyntaxError`. A file that lists more than
`maxFilters` crypt filters raises `PdfLimitError`.

These come as they stand in the file, as they are never encrypted: the `/Encrypt`
dictionary and `/ID` with the objects they refer to, cross-reference streams, the
`/Contents` of a dictionary with a `/ByteRange`, which is a signature, and whatever the file
says is clear, such as a stream with the `Crypt` filter `Identity`, or its metadata, by
`/EncryptMetadata false`. Metadata with a `Crypt` filter of its own that `/CF` has is decrypted
all the same.

`bytes` and `streamPlace` give the file as it stands, so the data there is still encrypted.
The newest trailer decides whether a file is protected. If it names no `/Encrypt` and an
older one does, the file raises `PdfUnsupportedError`. If the newest names `/Encrypt` and an
older table does not, and that table stands before the one whose `/Prev` names it, an update
added the protection: the file opens with the newest, and `notes` has `nkCryptAdded`. The two
tables of a linearized file are one writing, not that update: the named one stands behind
the one that names it, and there is no note, also after the file was updated. A protected
file whose tables cannot be read opens with its password too, as told under "Damaged files".

### Updates and tables

A table is either classic, with the keyword `xref`, or a stream. The `/Prev` chain is
followed through up to `maxPrevHops` older tables of both kinds. The newest
entry of an object wins, and within one table the first. Linearized files are read
the same way. `/Size` is consulted only for a stream without `/Index`. Only entries that
are in the file take memory, whatever number of them a table claims.

In a hybrid file a classic table names a stream in `/XRefStm`. What the classic table has
in use counts first, then the stream, then what the classic table calls free, and only
then the older tables. The stream's own `/Prev` is not followed.

A table that is a stream must have `/Size`, a `/W` whose first three numbers are between 0
and 8, and every entry it claims. Its data can be packed with `FlateDecode`, with
or without a predictor, `ASCIIHexDecode`, `ASCII85Decode` and `RunLengthDecode`; another
filter raises `PdfUnsupportedError`, and `feature` names it. Packed, a small file can
claim millions of entries. So the entries of all such tables of a file together count
against `maxObjects`, and their unpacked bytes against `maxDecodedStreamBytes`.

Up to 1,024 bytes may precede the header, and offsets in the file count from the
header. The `offset` of a `PdfSyntaxError` counts from the start of the bytes given
to `openPdf`.

Tables are read as written. The last `startxref` must lie in the last 2,048 bytes. It
and each `/Prev` must lead to the keyword `xref` or to the object header of a stream
with `/W`, with at most 16 bytes of white space or comments before it, and entries keep
the numbers their table gives them. A file whose tables cannot be read so is a damaged file.

### Object streams

An object can lie inside an object stream, packed together with others. It is in `refs`
and loads like any other. The stream is unpacked for the first of its objects and kept for
the others, as far as `maxCachedBytes` allows, ahead of parsed objects and of colour
spaces kept by reference. The one unpacked last is held beyond that, so its objects,
loaded one behind the other, unpack it once whatever its size. Its data may take up to
`maxDecodedStreamBytes` and list up to `maxObjectStreamObjects` objects.

An object is found by its number in the list at the start of the data. The list is read as
far as it holds pairs of whole numbers, whatever `/N` says. The index that the file's table
gives only chooses between two entries of the same number. Without an entry at that index,
the first one counts. An older object stream that `/Extends` names is not searched.

An object that cannot be read there is null, with the note `nkObjectUnreadable`, also from
`load`. That is one that the list does not name, that starts outside the data, that is cut
or damaged, or that is a stream. All objects of an object stream are null when it is
absent, is no stream, lies in an object stream itself, or has no usable `/First`. There is
then a note for the object stream too. Entries of its dictionary that refer into an object
stream count as references to nothing.

### Damaged files

The table of a damaged file is rebuilt from the objects themselves. One scan over the
whole file finds every object by its header, `n g obj`, and every trailer. It takes time
and memory in step with the size of the file. A sound file is never scanned. The scan has
two causes:

- The tables cannot be read when the file is opened, or exceed a limit. All of them are
  then left aside, but for a file with [packed objects](#files-with-packed-objects). Every
  object counts, also one that an update had freed.
- An entry leads to no object, or to another one, when an object is loaded, or `/Encrypt`
  leads to an object that is free or absent. This has the file scanned once. Only wrong
  entries are corrected, and the trailer stays. An object that is free or absent in the
  table can be loaded from then on if an entry of another number leads to it, as in a table
  that numbers its first entry 1 instead of 0. Before the scan it is null.

What the scan takes from the file:

- The last object of a number counts. One that the end of the file cuts does not replace
  a whole one.
- Headers inside strings, comments and streams do not count. A stream ends where its
  `/Length` leads to `endstream`, else behind the first `endstream` after its start. If
  `endobj` comes before that word, the stream has lost its end and the scan reads on
  inside it. So data that holds one of the two words, in a stream whose `/Length` cannot
  be used, is read as part of the file from there on: a header in it counts as an object
  and replaces an earlier one of its number. A PDF file attached without compression is
  read so, and its objects can take the place of this file's.
- The trailer is the last one whose `/Root` leads to a dictionary of the type `Catalog`.
  If none does, `/Root` is set to the last catalog in the file. In a file without a
  catalog the last trailer stays as it is, or is empty.
- That trailer also tells how the file is protected. When its `/Encrypt` leads to a
  dictionary, `openPdf` asks for the password as for a sound file, and `notes` has the same
  notes about the protection beside that of the scan. Its `/ID` counts, not that of an older
  trailer: a file with RC4 or 128-bit AES that was made with an `/ID` does not open without it.
  `nkCryptAdded` stands here for a trailer with a `/Root` and no `/Encrypt` before that one.

These errors belong to a file whose tables cannot be read: `PdfLimitError` for an object
number above `maxObjects`, `PdfUnsupportedError` for cross-reference streams and object
streams when the file has no sound table, and for encryption when the trailer does not tell
how the file is protected, so that nothing encrypted is taken for clear:

- The trailer has no `/Encrypt`, or one that leads to no dictionary, but another trailer
  names one, or a dictionary with `/Filter /Standard`, `/O` and `/U` stands in the file, or
  the file ends inside one, behind its `/Filter /Standard`. This is so when an update dropped
  the protection, or when the end of the file with its trailer is lost.
- `/Encrypt` leads to an object that the scan does not find, or to a damaged one that does
  not start as a dictionary.
- Something behind that trailer tells of an update that changed the protection: a trailer
  that leads to no catalog and has another `/Encrypt`, or a `/Root` and no `/Encrypt`, or an
  encryption dictionary that is not the trailer's.

When the tables can be read, their trailers alone decide: a file whose trailers name no
`/Encrypt` opens with its strings as stored, also when such a dictionary stands in it, as
in a file saved without its encryption. If an entry of such a file is wrong and the scan
would raise one of these errors, nothing is corrected and nothing is raised for the file:
loading that object raises `PdfSyntaxError`. A file whose newest trailer names `/Encrypt`
has its wrong entries corrected, unless the scan meets a cross-reference stream, an object
stream or an object number above `maxObjects`.

Two kinds of protected files are not recognised, and give wrong text without an error:

- The trailer is lost, and so is the encryption dictionary, or it is damaged, cut before the
  end of `/Filter /Standard`, or made for certificates. Strings come back as stored.
- An update saved the file without its protection, and the trailer of that update is lost.
  The strings of the update, which are clear, are decrypted with the older trailer's key.

### Files with packed objects

The scan does not look into object streams. So a damaged file with object streams or
cross-reference streams needs one of its own tables. This is enough when `startxref` is
wrong or missing, or when the file is cut behind a table.

The scan lists the tables of the file, streams and classic ones. The last sound one that no
other table names by `/Prev` or `/XRefStm` is read with those it names, and its trailer is
that of the file. `notes` then has `nkTableFound`. A table is sound when

- it and every older one it names can be read,
- its `/Root` leads to an object in use, and
- more than half of its entries for objects outside object streams lead to their own object.

What that table says counts, so an object that it calls free stays free. A wrong entry is not
corrected: loading that object raises `PdfSyntaxError`. Changes behind the table are not shown.
When the table of an update is lost, or so damaged that it does not name the one before it,
the file opens as it was before that update.

Without a sound table the file is refused as `cross-reference stream` or `object stream`. The
search ends after 64 tables, or when those it read have more than `maxObjects` entries together.
Each after the first may unpack to an eighth of `maxDecodedStreamBytes`.

### Faults that are worked around

`notes` lists each of these once, with the object's number or 0 for the file. Notes
about objects appear when the object is loaded, and the last five kinds when the data of
a stream is unpacked, which for an object stream is when one of its objects is loaded.
The six before these belong to protected files.

| Note | What the reader does |
|---|---|
| `nkFileEnd` | Uses the last `startxref`, although `%%EOF` is missing or bytes follow it. A file cut before the `startxref` of an update opens in its state before that update, if the older `startxref` lies in the last 2,048 bytes; else the scan reads the update's objects too. |
| `nkPrevLoop` | Ends the chain at a table already read. |
| `nkPrevZero` | Ends the chain when `/Prev` is the integer 0. |
| `nkRepeatedEntry` | Takes the first of two different entries in one table. |
| `nkTableType` | Reads the stream as a table, as it has `/W` and every entry it claims, although its `/Type` is not `XRef`. |
| `nkTableIndex` | Leaves out the last number of an `/Index` with an odd count of them. |
| `nkTableRows` | Leaves out the entries past those that `/Index`, or else `/Size`, counts. |
| `nkTableRow` | Takes the objects for null whose entries are of an unknown kind or name an impossible object stream. The number is that of the table's stream. |
| `nkStreamStart` | Starts the data after a lone CR, after blanks and their line end, or directly after `stream`. `/Length` tells which it is. Without a usable `/Length`, blanks count as data. |
| `nkLengthMissing`, `nkLengthWrong` | Searches for the end of the data, as told below. The data of a table goes on to the first `endstream`. |
| `nkStreamCut` | Finds no `endstream`, and takes the data before `endobj` or up to the next object or table. |
| `nkEndobjMissing` | Takes the object as it is. After a stream whose `/Length` is right, `endobj` is looked for in the next 256 bytes. |
| `nkEmptyObject` | Returns null when `endobj` appears where the object value should be. |
| `nkNulInName` | Keeps a name spelled with `#00`, which the standard forbids, with its zero byte. The writer writes it as `#00` again. |
| `nkRebuiltUnreadable`, `nkRebuiltTooLarge` | Finds the objects by a scan, because the tables cannot be read or exceed a limit. |
| `nkRebuiltMisplaced` | Corrects the table by a scan, because an entry does not lead to its object. |
| `nkTableFound` | Uses the last sound table of a file with packed objects, because the file does not say where its table is. What was changed after that table is missing. |
| `nkPackedCount` | Uses all objects that the object stream lists, although `/N` gives another number of them or none. The number is that of the object stream. |
| `nkPackedIndex` | Takes the first object of the number in the object stream, as the index in the file's table leads to another number. |
| `nkPackedHeader` | Reads `5 0 obj` inside an object stream as the number 5, as a header has no place there. |
| `nkPasswordUnneeded` | Opens the file with the empty password, as the one given does not fit. |
| `nkCryptEntry` | Uses the usual value, or the one that opens the file, for a missing or wrong entry of the `/Encrypt` dictionary, whose number the note has. Also uses that dictionary when it was found under another generation than the reference to it says. With the number of a stream, its own crypt filter is not usable, and the usual method was used; metadata that `/EncryptMetadata false` says is clear then comes as it stands, without this note. |
| `nkCryptCut` | Decrypts the whole blocks of a string or of a stream's data, which does not end with one. The number is that of the object. |
| `nkCryptDamaged` | Gives all that was decrypted of a string or of a stream's data, as it does not end with padding. |
| `nkCryptAdded` | Opens with the newest trailer's protection. A table without `/Encrypt` stands before the table whose `/Prev` names it, so an update added the lock. The number is 0. A linearized file, whose first table stands before the one its `/Prev` names, has no such note. |
| `nkCryptAbsent` | Reads the file as unprotected. `/Encrypt` leads to a value that is no dictionary, nor the rest of one, or to no object. The number is that of the object, or 0 when the value stands in the trailer. |
| `nkDataCut`, `nkDataDamaged` | Unpacks what comes before the cut or the damage, and runs the filters that follow on it. |
| `nkFlateFrame` | Uses Flate data whole, although its zlib header or checksum is missing or wrong. For a table, only the checksum may be. |
| `nkPredictorZero` | Reads `/Predictor 0` as no prediction. |
| `nkDecodeParms` | Gives one dictionary to each of several filters. Ignores parameters that are neither a dictionary nor null, or a reference to nothing, and such an entry in the parameters of a fax image that is read, or a `/JBIG2Globals` without a stream of dictionaries. |

The end of a stream is found in this order:

1. `/Length` is believed when the bytes `endstream` stand after that much data and at
   most one line end. No table entry of another object can change such a stream. A
   `/Length` that leads to a later `endstream` is believed as well.
2. The same is tried from an odd start of the data, with the note `nkStreamStart`.
3. Otherwise the end is searched for, up to the next position where a table lies or
   where the header of an object really stands at the place an entry gives. The last
   `endstream` before that place is the end, whatever stands around it. The line end
   before it is left out. An object that no table lists, standing after such a stream
   and before a later `endstream`, is taken into its data, and a note says so. A
   compressed stream's decoder ignores bytes after its own data. Without any `endstream`
   the stream is cut: its data ends where `/Length` says if `endobj` follows there, or
   else before the last `endobj`, or else at that next position.

A `/Length` that is a chain of more than `maxReferenceHops` references counts as missing.

Entries of 19 or 21 bytes instead of 20 are read without a note. A file gets at most one
of the `nkRebuilt` notes and `nkTableFound`. Objects that stand in it twice are not noted.

The modules that read the catalog and the pages add notes of their own:
[pages.md](pages.md). So does `documentInfo`, as
"What a file says about itself" below tells.

### Errors

Opening a file without a single object raises the error met first: `PdfSyntaxError`, or
`PdfLimitError` when a limit was passed. Loading an object raises `PdfSyntaxError` when
its entry leads to anything else and the scan does not find it either, or when the object
itself is damaged. An object's header must end within 256 bytes of the place its entry
gives. A damaged object in an object stream is null instead, as told above.

The other objects still load. As long as the object of a wrong entry is not loaded, that
entry changes no other object and adds no note, wherever it leads, except that a search
in a stream without a length can take in the next object while that one's entry is still
wrong.

An object whose object stream is packed with a filter that `decoded` refuses, as told below,
raises `PdfUnsupportedError`. "Files with a password" tells the errors of protected files.

## What a file says about itself

`documentInfo` returns the title, the author and the other fields that a viewer shows as
the properties of a document:

```nim
import std/[options, strutils, times]
import nimPDFio
import nimPDFio/textstring

var made = initPdfDocument(
  title = "Report", creationDate = dateTime(2024, mMar, 15, 0, 0, 0, zone = utc())
)
made.addPage(PageSize(width: 612, height: 792), "")
made.finish()

var r = openPdf(made.take())
let info = r.documentInfo
echo info.title, ", PDF ", info.version
if info.created.date.isSome:
  let date = info.created.date.get
  var shown = align($date.year, 4, '0')
  if date.precision >= dpMonth:
    shown.add "-" & align($date.month, 2, '0')
  if date.precision >= dpDay:
    shown.add "-" & align($date.day, 2, '0')
  echo "made: ", shown
elif info.created.text.len > 0:
  echo "made: ", info.created.text
```

`title`, `author`, `subject`, `keywords`, `creator` and `producer` are UTF-8 texts. A text is
empty when the file gives none, and keeps a zero byte inside it. `language` is the catalog's
`/Lang`. `version` is the higher of the header's and the catalog's, and 0.0 when there is
neither. None of this is checked against the file.

`created` and `modified` each have the `text` as written and a `date` when the text is one:
its `year`, `month`, `day`, `hour`, `minute` and `second`, and in `offsetMinutes` the minutes
east of UTC when the file tells them. Its `precision` is the last of these that the text
had: `dpDay` for `D:20240315`. Import `nimPDFio/textstring` to name the type `PdfDate` and
values such as `dpDay`. The example shows `D:2024` as `2024`, not as a day that the file does
not tell.

Shortened dates are read, and so are dates without `D:`, with blanks around them, with
every usual spelling of the zone, in the ISO form `2024-03-15T12:30:45+01:00`, also without
the zone or the time, and with the year 2000 written as `19100`. An impossible date, such
as one in a month 13, is never turned into another one: it has its text and no `date`.

### The two places

A file can say these things in two places: in the `/Info` dictionary that the newest trailer
names, and in an XMP packet, a piece of XML to which the catalog's `/Metadata` leads. An
`/Info` that only an older trailer names does not count, nor does the packet of a single page
or image. Each text and each date is that of `/Info`, as viewers show it. Where `/Info` has
none, or blanks alone, it is the packet's. `origins` tells which it was:

```nim
import nimPDFio

const Packet = """
<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    xmlns:dc="http://purl.org/dc/elements/1.1/"
    xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/">
  <rdf:Description pdfaid:part="2" pdfaid:conformance="B">
    <dc:title>Yearly report</dc:title>
    <dc:creator><rdf:Seq><rdf:li>Ann</rdf:li><rdf:li>Bo</rdf:li></rdf:Seq></dc:creator>
  </rdf:Description>
</rdf:RDF>"""

var w = initPdfWriter()
let
  pages = w.add(toPdf(initPdfDict(@{
    "Type": toPdf(PdfName"Pages"), "Kids": toPdf(newSeq[PdfObject]()), "Count": toPdf(0)})))
  metadata = w.add(initPdfDict(@{"Type": toPdf(PdfName"Metadata")}), Packet)
  catalog = w.add(toPdf(initPdfDict(@{
    "Type": toPdf(PdfName"Catalog"), "Pages": toPdf(pages), "Metadata": toPdf(metadata)})))
  about = w.add(toPdf(initPdfDict(@{"Title": toPdf("Report")})))
w.finish(catalog, info = about)

var r = openPdf(w.take())
let info = r.documentInfo
echo info.title, " (from ", info.origins[ifTitle], ")"
echo info.author, " (from ", info.origins[ifAuthor], ")"
for claim in info.claims:
  echo "claims to be ", claim.name, ", which nobody has checked"
for note in r.notes:
  echo note.what
```

Where the two places say different things, a note names the field, as here `nkTitleDiffers`,
and nothing is corrected. These count as the same:

- texts that differ only in the blanks at their ends, or in the kind and number of blanks and
  line ends between words;
- several authors in the packet, and one text in `/Info` that has their names in the same
  order, however it joins them: `Ann Lee; Bo Chen`, `Ann Lee,Bo Chen`, `Ann Lee and Bo Chen`
  or `Ann Lee & Bo Chen`. A name may stand in double quotes, as in `"Lee, Ann"; Bo Chen`, and
  is never cut at a comma of its own. In `author`, those of the packet are joined with `; `;
- dates that are the same as far as both are written, also in two zones: `D:20240315` is any
  moment of that day, and `2024-03-15T12:30+01:00` any second of that minute. When one of
  them tells no zone, their fields are compared as they stand.

A text that is empty, or blanks alone, in one of the places differs from nothing. Neither
does an entry of `/Info` that is no text: `nkInfoText` tells of it, once.

`claims` lists the standards that the file says it follows: PDF/A, PDF/UA and PDF/X from the
packet, and PDF/A and PDF/X from `/GTS_PDFA1Version` and `/GTS_PDFXVersion` in `/Info`, where
older files put them. `name` is for a user, `part` and `level` are for a program, and `places`
tells where the claim stands. When the places claim one standard differently, both claims are
in the list. A claim is only that: whether the file keeps to the standard is not checked.

`xmpPacket` returns the bytes of the packet as they stand, unpacked and decrypted. `parseXmp`
of `nimPDFio/doc/xmp` reads its fields from them, and tells each kind of fault. Both
`documentInfo` and `xmpPacket` unpack the packet again at each call.

What is absent or null adds no note. These are added to the reader's `notes`:

| Note | What is done |
|---|---|
| `nkInfoWrong` | `/Info` is a number, an array, a reference to nothing or the like, so it gives nothing. |
| `nkInfoText` | An entry of `/Info` that is no string is left out. Unreadable bytes of a text became U+FFFD. |
| `nkInfoDate` | A date has its text only. |
| `nkPacketUnread` | The packet gives nothing. `/Metadata` leads to no stream, or to one with an unknown filter or beyond a limit. A stream whose packed data is damaged is told by `nkDataDamaged` instead: the packet is what comes before the damage, which may be nothing. |
| `nkPacketFault` | The packet is damaged, or a part of it cannot be read. The fields before the damage count, and so does what else could be read. |
| `nkTitleDiffers`, `nkAuthorDiffers`, `nkSubjectDiffers`, `nkKeywordsDiffers`, `nkCreatorDiffers`, `nkProducerDiffers`, `nkCreatedDiffers`, `nkModifiedDiffers` | The field is that of `/Info`. The number is that of the object with the entry of `/Info`. |
| `nkClaimDiffers` | Both claims are listed. The number is that of the object with the claim in `/Info`. |
| `nkLangWrong` | The same as `nkInfoText`, for `/Lang`. |
| `nkVersionWrong` | The header, for which the number is 0, or the catalog's `/Version` gives no version, so the other one counts. |
| `nkCatalogMissing` | The file has no usable `/Root`, noted under 0, or a catalog beyond a limit, noted under the object `/Root` names. `/Info` and the header are still read. |
| `nkObjectUnreadable` | A damaged object, or one beyond a limit, counts as null. |

## The data of a stream

`decoded` unpacks page content, a font file or any other stream. It takes the reference
callers hold, such as a page's contents, a font file or an XObject, and undoes all of its
filters.

```nim
import nimPDFio
import nimPDFio/lexer

var made = initPdfDocument()
made.addPage(PageLetter, "0 0 m 100 100 l S")
made.finish()

var r = openPdf(made.take())
let pages = r.resolve(r.resolve(r.trailer["Root"]).dictVal["Pages"])
let page = r.resolve(pages.dictVal["Kids"].arrayVal[0])
let content = r.decoded(page.dictVal["Contents"].refVal)
var pos = 0
echo nextToken(content, pos).kind
```

The result is a `seq[byte]`, the form in which inflated data arrives, so that no
second copy of a large page is made. `nextToken`, `parseObject` and the decoders take
it as it is. For text, view it with `toOpenArrayChar(0, content.high)`. `streamData`
and the literals of a program are strings: to compare them, view the string with
`toOpenArrayByte`, and to store unpacked bytes in a `PdfObject`, copy them into one.

| Filter | Short name | |
|---|---|---|
| `FlateDecode` | `Fl` | With PNG and TIFF predictors. |
| `LZWDecode` | `LZW` | With the same predictors. `/EarlyChange` counts as 1, its default, unless it is 0. |
| `ASCII85Decode`, `ASCIIHexDecode`, `RunLengthDecode` | `A85`, `AHx`, `RL` | |
| `DCTDecode`, `JPXDecode`, `CCITTFaxDecode`, `JBIG2Decode` | `DCT`, `CCF` | Left to an image decoder. [`picture`](draw-a-page.md#the-page-as-a-picture) has one for all but `JPXDecode`. |
| `Crypt` | | Named `Identity`, or with no name, changes nothing and is passed over. Any other name raises `PdfUnsupportedError`, and `feature` is that name. In a protected file it is passed over whatever its name, as `load` has decrypted the data. |

`/Filter` can be a name or an array, and `/DecodeParms`, or `/DP` in its place, a
dictionary, an array matched by position, or null. References are followed.
`decodedForImage` stops at an image filter that is the last one: `imageFilter` names it,
`imageParms` holds its parameters, and `data` is still packed for its decoder.
`decoded` refuses such a stream.

A `PdfUnsupportedError` carries the name of the filter in `feature`. It is raised before
anything is unpacked for a filter the table does not list or that raises, for an image
filter before another filter, and for a stream with `/F`, whose data is in another file:
that file is never opened.

Cut or damaged data raises no error: the bytes that could be read come back, perhaps
none, and `notes` says so. Bytes after the end of packed data are ignored without a note.
The note carries the number of the stream object. A reference to a reference is followed,
and the note names the stream, not the reference that led to it. A stream with no bytes
gives no bytes and no note, whatever its filters. `/F` is still refused: those bytes are
in another file, which is never opened.

Three fields of `PdfLimits` apply, and passing one raises `PdfLimitError`. `maxFilters`
bounds the filters of one stream, `maxDecodedStreamBytes` what each of them gives, and
`maxPredictorRowBytes` the row a predictor claims. Memory follows the data unpacked
so far and not what the file claims. A stream without filters is copied whatever its size.

## Reading tokens

Use `nimPDFio/lexer` to read PDF tokens from a byte array. `nextToken` skips
white space and comments, returns the token's starting byte offset, and
advances the cursor past the token. At the end it returns `tkEof`.
Keywords keep their spelling. Names and strings contain decoded bytes.
`readStringBytes` reads one string into a buffer of the caller's, which it uses again.
An integer outside the range of `int64` becomes a `tkReal` token with
`beyondInt64` set. The vertical tab is not white space in PDF, so it is part of
the name or keyword it stands in.

`nimPDFio/limits` defines `PdfLimits` and the reader errors.
[What its errors mean](../limits.md#the-errors) tells what each says.

## Reading one object

Import `nimPDFio/parser` and pass bytes and a mutable cursor to
`parseObject(data, pos)`. The cursor advances past one direct object or
indirect reference and stays at its original position on a syntax or limit
error. Arrays and dictionaries can contain other objects. A repeated
dictionary key retains its first position and takes its last value.
Stream data and indirect object headers are read by `nimPDFio/reader`.
A number's spelling determines its kind, except that an integer outside the
range of `int64` becomes a real. The writer gives a real the fewest digits that
read back as the same float64, without an exponent, and an integer token to a
whole-valued real below 1e17. A reference to an object that cannot exist, because its number
is 0 or above 2,147,483,647 or its generation is above 65,535, becomes null.
A negative number in a reference is a syntax error.

`PdfLimits` caps the bytes of a name, a string and a number, counted decoded but for
a number, the nesting, and the pairs of a dictionary, repeated keys included.
[The limits](../limits.md#the-limits) lists the fields.
