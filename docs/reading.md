# Reading PDF data

## Reading tokens

Use `nimPDFio/lexer` to read PDF tokens from a byte array. `nextToken` skips
white space and comments, returns the token's starting byte offset, and
advances the cursor past the token. At the end it returns `tkEof`.
Keywords keep their spelling. Names and strings contain decoded bytes.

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
Stream data and indirect object headers can be read separately using tokens.
A number's spelling determines its kind. The writer can emit an integer
token for a whole-valued real.

`PdfLimits` caps names at 1,024 decoded bytes, strings at 16 MiB of decoded
bytes, and numbers at 64 token bytes by default. A single object can have up
to 64 levels of arrays and dictionaries. Each dictionary can have up to
4,096 input pairs, including repeated keys. Set smaller values for
`maxDepth` and `maxDictEntries` to tighten those caps.
