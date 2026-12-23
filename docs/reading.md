# Reading tokens

Use `nimPDFio/lexer` to read PDF tokens from a byte array. `nextToken` skips
white space and comments, returns the token's starting byte offset, and
advances the cursor past the token. At the end it returns `tkEof`.
Keywords keep their spelling. Names and strings contain decoded bytes.

`nimPDFio/limits` defines `PdfLimits` and the reader errors. A
`PdfSyntaxError` carries a zero-based byte offset. A `PdfLimitError` names
the exceeded field of `PdfLimits`. A `PdfUnsupportedError` names the PDF
feature. All three derive from `PdfError` in `nimPDFio/objects`.
