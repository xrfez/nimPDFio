# The bookmarks of a file

`bookmarks` returns the list that a viewer shows beside the pages, from top to bottom. Each
bookmark has a title, a level and a target, which tells where it leads. A program that
reads a file passes the file's bytes to `openPdf`:

```nim fragment
import nimPDFio

var r = openPdf(readFile("mapbook.pdf"))
for bookmark in r.bookmarks(r.readPages):
  echo bookmark.title
```

The example makes a small map book in memory instead, so it runs as it stands and touches
no file. The second half reads it and prints the list with page numbers:

```nim
import std/[options, strutils]
import nimPDFio

func dict(entries: varargs[(string, PdfObject)]): PdfObject =
  toPdf(initPdfDict(@entries))

func name(text: string): PdfObject =
  toPdf(PdfName(text))

var w = initPdfWriter()
let tree = w.reserve()
var pages: seq[PdfObject]
for _ in 1 .. 3:
  pages.add toPdf(w.add(dict({"Type": name("Page"), "Parent": toPdf(tree)})))
w.put(
  tree, dict({"Type": name("Pages"), "Kids": toPdf(pages), "Count": toPdf(3)})
)

func whole(page: PdfObject): PdfObject =
  toPdf(@[page, name("Fit")])

proc add(w: var PdfWriter, title: string, next: PdfRef, more: (string, PdfObject)): PdfRef =
  # A bookmark names the one after it, so the last one is written first.
  var item = initPdfDict(@{"Title": toPdf(title), more[0]: more[1]})
  if next.num != 0:
    item["Next"] = toPdf(next)
  result = w.add(toPdf(item))

let web = dict({"S": name("URI"), "URI": toPdf("https://example.org/")})
let file = dict({"S": name("GoToR"), "F": toPdf("legend.pdf"), "D": whole(toPdf(0))})
let lost = w.add("Lost sheet", PdfRef(), ("Dest", toPdf("sheet 9")))
let legend = w.add("Legend", lost, ("A", file))
let home = w.add("Publisher", legend, ("A", web))
let south = w.add("South", PdfRef(), ("Dest", whole(pages[2])))
let north = w.add("North", south, ("Dest", whole(pages[1])))
let sheets = w.add(
  dict(
    {
      "Title": toPdf("Sheets"),
      "Dest": whole(pages[0]),
      "First": toPdf(north),
      "Count": toPdf(2),
      "Next": toPdf(home),
    }
  )
)
let outlines = w.add(dict({"First": toPdf(sheets)}))
w.finish(
  w.add(
    dict(
      {"Type": name("Catalog"), "Pages": toPdf(tree), "Outlines": toPdf(outlines)}
    )
  )
)

func told(target: Target): string =
  result =
    case target.kind
    of tgPage:
      if target.page.isSome:
        "page " & $(target.page.get + 1)
      else:
        "a page that is gone"
    of tgFile:
      "the file " & target.other.file
    of tgWeb:
      "the web address " & target.address
    of tgNamed:
      "the command " & target.command
    of tgLaunch:
      "the program " & target.program
    of tgScript:
      "a script"
    of tgNone:
      "nowhere"
  for fault in target.faults:
    result.add " (" & $fault & ")"

var r = openPdf(w.take())
for bookmark in r.bookmarks(r.readPages):
  echo "  ".repeat(bookmark.level), bookmark.title, ": ", bookmark.target.told
for note in r.notes:
  echo "object ", note.num, ": ", note.what
```

It prints:

```text
Sheets: page 1
  North: page 2
  South: page 3
Publisher: the web address https://example.org/
Legend: the file legend.pdf
Lost sheet: nowhere (the file has no place of this name)
```

| Field | Meaning |
|---|---|
| `title` | The title as UTF-8. It can hold line ends. |
| `level` | 0 for the outermost bookmarks. One with a higher level than the bookmark before it stands below that one. |
| `isOpen` | Whether the bookmarks below it show at first. |
| `bold`, `italic`, `color` | How the title looks. `color` is none when the file gives none, and then the choice is the viewer's. |
| `target` | Where it leads. |

## Where a bookmark leads

`kind` says what sort of target it is, and with it which fields there are:

| `target.kind` | It leads to |
|---|---|
| `tgPage` | `page` of this file, counted from 0, and the part of it to show in `place`. `page` is none when the file no longer has the page. |
| `tgFile` | `other`: the name of another PDF file, with a page or the name of a place in it. |
| `tgWeb` | A web address, in `address`. |
| `tgNamed` | A command to the viewer, such as `NextPage`. |
| `tgLaunch` | A program or a file to open, in `program`. |
| `tgScript` | JavaScript, also as a `javascript:` address. It is not read. |
| `tgNone` | Nowhere. |

Nothing is opened, started or run. File names and addresses are the file's own words, so
check them before you follow one.

When the lists of named places alone have passed `maxTargetBytes`, a target that needs no
name still works. One that looks a name up raises.

`tgNone` without `faults` is a bookmark without a target, often a heading. With `faults`
the file means to lead somewhere, and `faults` says why it does not get there. A target of
another kind can have faults too, and then the rest of it is still usable: a page whose view
is unusable is shown as it is.

## What can go wrong

A file without bookmarks gives an empty list. A damaged list gives what can be reached, and
the reader's `notes` say what was wrong, each with the number of the object to look at. A
fault in a target is in its `faults`, and not in the notes.

| Note | What is done |
|---|---|
| `nkBookmarkList` | `/Outlines`, or what stands in the place of a bookmark, is no dictionary. The bookmarks that would follow it on its level cannot be reached. |
| `nkBookmarkRepeated` | The list leads back to a bookmark that it already has. It ends there, and each bookmark is listed once. |
| `nkBookmarkDepth` | Bookmarks more than `maxDepth` levels deep, 64 by default, are left out. |
| `nkBookmarkEntry` | An unusable colour, style or open state counts as absent. A title that is no text is empty, and unreadable bytes in one became U+FFFD. |
| `nkObjectUnreadable` | An unreadable object counts as null. The bookmark is left out, with what would follow it, only when it is that object. |

The end of the list, or of one level, is not told apart from an object that the file does
not have: neither adds a note.

`bookmarks` raises `PdfLimitError` when the list takes more than `maxTargetBytes`. By default
there is room for more than a million bookmarks.
