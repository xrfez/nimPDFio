# The catalog and pages of a file

## The catalog

The catalog is the dictionary from which the pages, bookmarks and layers of a file
hang. `catalog` in `nimPDFio/doc/catalog` returns it with its reference:

```nim fragment
import nimPDFio/[objects, reader]
import nimPDFio/doc/catalog

var r = openPdf(readFile("report.pdf"))
let found = r.catalog
echo found.id.num, ": ", found.dict.len, " entries"
```

It is the dictionary that the trailer's `/Root` leads to. When `/Root` leads to no
catalog, all objects are searched for a dictionary with `/Type /Catalog`. One whose
`/Pages` leads to a dictionary is preferred, then the one with the highest number.
A file without any catalog raises `PdfSyntaxError`.

## Faults that are worked around

These are added to the reader's `notes`, each once.

| Note | What is done |
|---|---|
| `nkObjectUnreadable` | A damaged object, or a circle of references, counts as null. So does an object beyond a limit that is only met in the search for a catalog. |
| `nkRootWrong` | The catalog was found by its `/Type`. The note has its number. |
| `nkCatalogType` | The dictionary at `/Root` is used, as it has pages, although its `/Type` is not `/Catalog`. |
