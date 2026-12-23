# Reading PDF data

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
Tokens read an object's header and `stream`; the data is then exactly
/Length raw bytes after that line's end.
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
