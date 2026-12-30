# nimPDFio: where to read what

For people and for coding agents. Start here, read the one page your task needs.

| You want to | Read |
|---|---|
| list the layers of a file | [guide/list-the-layers.md](guide/list-the-layers.md) |
| list the bookmarks of a file and tell where they lead | [guide/bookmarks.md](guide/bookmarks.md) |
| list the links, form fields, stamps and notes of a page, with their boxes | [guide/annotations.md](guide/annotations.md) |
| read a map’s position | [guide/map-position.md](guide/map-position.md) |
| count the pages, read their size and what stands on them | [guide/pages.md](guide/pages.md) |
| tell the number that a viewer shows for each page, such as iv or A-3 | [guide/pages.md](guide/pages.md#the-labels-of-the-pages) |
| get the text of a file, find a word and where it stands, or read the rows of a table | [guide/text.md](guide/text.md) |
| get the lines, areas, texts and images of a page, to draw it yourself | [guide/draw-a-page.md](guide/draw-a-page.md) |
| take pages out of a file, put them in another order, split a file, or change an entry | [guide/change-a-file.md](guide/change-a-file.md) |
| write a report or an invoice: text, tables and pictures that fill pages by themselves | [guide/write-a-report.md](guide/write-a-report.md) |
| place each line of a multi-page table yourself | [guide/write-a-table.md](guide/write-a-table.md) |
| save the pictures of a file, tell where each stands and how sharp it is, or make a small picture of each page | [guide/images.md](guide/images.md) |
| put pictures on a page | [guide/write-images.md](guide/write-images.md) |
| say in a new file who made it, what it is about and its language | [guide/say-what-a-file-is.md](guide/say-what-a-file-is.md) |
| put links on a page, to the web or to another page | [guide/write-links.md](guide/write-links.md) |
| write layers that a viewer can switch | [guide/write-layers.md](guide/write-layers.md) |
| draw a plot: lines, shapes, colours, clipping | [guide/write-shapes.md](guide/write-shapes.md) |
| write text in a TrueType font | [guide/write-text-in-a-font.md](guide/write-text-in-a-font.md) |
| read the title, author, dates, language and version of a file | [guide/reading.md](guide/reading.md#what-a-file-says-about-itself) |
| open a PDF and read its objects and streams | [guide/reading.md](guide/reading.md) |
| see what an error message means and what helps, or raise a limit | [limits.md](limits.md) |
| look up a function, a type or what it raises | [api.md](api.md) |
| report a security problem, or handle files you do not trust | [SECURITY.md](../SECURITY.md) |
| see what changed between versions | [CHANGELOG.md](../CHANGELOG.md) |
| change its code | [architecture.md](architecture.md) |

## Standalone examples

Copy one program into your project and run it with `nim r`. From the repository root,
run `nim r examples/invoice.nim`. With this version of nimPDFio installed, run
`nim r invoice.nim` from the folder containing the copy. Pass `output.pdf` to give
the PDF a different name. The writers create files in the current folder by default
and stop when the file is there already.

| Program | What it does | Preview |
|---|---|---|
| [invoice.nim](../examples/invoice.nim) | Lays out a two-page invoice with item amounts, tax and page totals. | [Invoice](images/example-invoice.png) |
| [chart.nim](../examples/chart.nim) | Draws two weekly rainfall series with axes and a legend. | [Rainfall chart](images/example-chart.png) |
| [map_layers.nim](../examples/map_layers.nim) | Draws a park map on three layers and reads back which are visible. | [Park map](images/example-map-layers.png) |
| [text.nim](../examples/text.nim) | Prints the text of a PDF, or the places of a word in it. Pass `FILE [TEXT]`. | |
| [images.nim](../examples/images.nim) | Saves the pictures of a PDF into the current folder, each once, and prints where each stands on every page. Pass `FILE`. It stops at a file name that is taken. | |
| [inspect.nim](../examples/inspect.nim) | Prints metadata, pages, layers, bookmarks, map positions, missing font programs and damage notes. Pass `FILE [password]`. | |

The test suite compiles each Nim example and runs the blocks marked `nim`.
Blocks marked `nim fragment` are compiled only.
