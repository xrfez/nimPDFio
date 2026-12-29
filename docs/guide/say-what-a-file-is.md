# Say what a file is about

`setInfo` gives a new file its author, subject, keywords, the program that made it
(`creator`), its language and the date of its last change. A viewer shows them among the
properties of the document. Call it at any time before `finish`. In a report it is
`report.document.setInfo`.

```nim
import std/times
import nimPDFio

var doc = initPdfDocument(title = "Roads", creationDate = now())
doc.addPage(PageA4, "")
doc.setInfo(
  authors = @["Ann Lee", "Bo Ek"],
  subject = "The roads of the north",
  keywords = "map, roads",
  creator = "planner 2",
  language = "de-CH",
  modified = now(),
)
doc.finish()

var r = openPdf(doc.take())
let info = r.documentInfo
echo info.title, " by ", info.author, ", in ", info.language
```

What is left out, or empty, stays as it was, so a second call changes only what it names.
The title is the one given to `initPdfDocument` or `initReport`.

The file says these things twice, the same in both places: in its `/Info` dictionary,
which viewers show, and in an XMP packet, which archives read. In `/Info` several authors
stand in one text with semicolons between them; a later name that starts with `&`, or is
the word `and`, is quoted, so it is read as one name. The packet lists them one by one. The
language is the catalog's `/Lang` and also stands in the packet. A file of which no more
than the title and the date of making is said has no packet.

`PdfValueError` names the field that the file cannot hold, and the call then changes
nothing: text that is not UTF-8 or holds U+001B, and, when there is a packet, U+0000 and
the other control characters except tab and line ends, U+FFFE and U+FFFF. `language` is
2 or 3 letters, or `x` or `i` with a subtag, then 1 to 8 letters or digits; the last has
at least 2, or 1 after `x`, and one after a one-letter subtag other than `x` has at least 2.
