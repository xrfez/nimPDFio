## Writes a two-page invoice with a repeated table heading, totals and numbered footers.
## Run with nim r examples/invoice.nim [output.pdf]. The default is invoice.pdf.

import std/[os, strutils, tempfiles]
import nimPDFio

func money(cents: int): string =
  $(cents div 100) & "." & align($(cents mod 100), 2, '0')

let ink = rgb(0.08, 0.26, 0.31)
let theme = ReportTheme(
  headingColor: ink,
  footerAlign: taCentre,
  table: TableStyle(headColor: ink, headFill: rgb(0.88, 0.94, 0.94)),
)
var report = initReport(
  PageA4, title = "Invoice 045", theme = theme, footer = "Page $page of $pages"
)
report.heading("Invoice 045")
report.paragraph("Issued 12 March 2026  |  Due 26 March 2026  |  EUR")
report.space(10)
report.paragraph(bold("From  "), "Café Juniper Print Studio  /  studio@example.com")
report.paragraph(bold("Bill to  "), "Alder House Gallery  /  orders@example.com")
report.space(12)
report.beginTable(
  [
    numberColumn("No.", 44),
    column("Description"),
    numberColumn("Qty", 50),
    numberColumn("Unit (EUR)", 88),
    numberColumn("Amount (EUR)", 98),
  ]
)
const Prints =
  ["Dune grasses", "Harbour light", "Alder grove", "Winter ridge", "Tidal pool"]
var subtotal = 0
for item in 1 .. 37:
  let
    quantity = 1 + (item - 1) mod 3
    unitPrice = 750 + 250 * ((item - 1) mod Prints.len)
    amount = quantity * unitPrice
    description = Prints[(item - 1) mod Prints.len] & " / edition " & $item
  subtotal += amount
  report.row(item, description, quantity, money(unitPrice), money(amount))
report.endTable("", "Subtotal", "", "", money(subtotal))
let tax = (subtotal * 20 + 50) div 100
report.paragraph(bold("VAT (20%)  "), money(tax), " EUR")
report.paragraph(bold("Amount due  "), money(subtotal + tax), " EUR")
report.finish()

let output =
  if paramCount() == 0:
    "invoice.pdf"
  else:
    paramStr(1)
try:
  # Link the completed file into place. A hard link cannot replace an existing path.
  let (file, temporary) =
    createTempFile(".invoice-", ".tmp", absolutePath(output).parentDir)
  try:
    try:
      file.write(report.take())
    finally:
      file.close()
    createHardlink(temporary, output)
  finally:
    removeFile(temporary)
except IOError, OSError:
  quit("Cannot write " & output & ": " & getCurrentExceptionMsg(), 1)
