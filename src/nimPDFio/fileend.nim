## What must be known of a PDF file to write changes behind it.

import ./objects

const TableKeys* = [
  "Size", "Prev", "XRefStm", "W", "Index", "Filter", "DecodeParms", "Length", "Type",
  "DocChecksum",
] ## Trailer entries that describe the old table, or the old bytes.

type
  PdfTableKind* = enum ## How a cross-reference table is stored.
    ptClassic
      ## Lines of text and a trailer. The table of a hybrid file is one too: its trailer
      ## names a stream in `/XRefStm`.
    ptStream ## A stream, whose dictionary is the trailer.

  PdfObjectPlace* = object ## Where one object in use lies.
    id*: PdfRef
    holder*: int32
      ## The object stream that holds the object, or 0 for one that lies in the file.
    offset*: int64
      ## Where the object's number stands, counted from `PdfFileEnd.base`. 0 for an object
      ## in an object stream.
    index*: int64
      ## The index in the object stream, as the file's table gives it. 0 for an object
      ## that lies in the file.

  PdfFileEnd* = object ## The state of a file that an update has to go on from.
    kind*: PdfTableKind
      ## The kind of the newest table. Classic for a file that was opened without one.
    length*: int ## Bytes in the file, any before the header included.
    base*: int
      ## Where the header stands, or 0 without a header. Every offset in the file counts
      ## from here.
    tablePosition*: int
      ## Where the last `startxref` leads to, counted from the start of the file. So
      ## `/Prev` of an update is `tablePosition - base`, but not when `rebuilt`: the table
      ## there is a wrong one, or one that no `startxref` leads to and a search found. -1
      ## when no table could be read at opening.
    highestNum*: int32
      ## The highest object number in the tables, free ones included. `/Size` can say
      ## another, and has no part in it.
    firstFree*: int32
      ## The free object that the entry of object 0 leads to. From there each leads to the
      ## next, and the last to 0. 0 when the file has none, or no such chain.
    trailer*: PdfDict
      ## The newest trailer, with the entries that describe its table, such as `/XRefStm`
      ## or `/W`.
    rebuilt*: bool
      ## The tables of the file are wrong or missing, and the reader made or corrected its
      ## own, or had to search for them. An update then needs a whole new table.
    places*: seq[PdfObjectPlace]
      ## Every object that can be reached, ascending by number. Empty unless `rebuilt`.
