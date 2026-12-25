# Security policy

## Report a vulnerability privately

Open the repository's **Security** tab and choose **Report a vulnerability** to send
a private report. Include the nimPDFio version, the call that triggered the issue,
the observed and expected behavior, and a small reproducing file if you can share it.
Keep the file and report out of public issues.

The project has one maintainer. Expect an acknowledgment and follow-up as time permits.
The maintainer can share whether the issue reproduces, which versions are affected when
known, and the status of a fix. Security fixes go to the newest 0.x release line.

## What to report

Report a file from an untrusted source that causes a crash, a hang or unbounded memory
use, or causes the library to misrepresent the file's encryption or signature status.

## Handling untrusted files

`PdfLimits` caps resources such as object nesting, decoded stream output and the parsed
object cache. The application supplies the complete input in memory. The limits give
no overall ceiling for process memory, input size or elapsed time. For example, an
unfiltered stream may be copied at its full size. See [limits and errors](docs/limits.md)
and [stream decoding](docs/guide/reading.md#the-data-of-a-stream).

`openPdf` opens a PDF with standard password protection when its password is given. It
refuses certificate protection, unknown encryption methods, protected files whose
cross-reference tables cannot be read and files whose protection a later update dropped.
What the owner of a file allows is not enforced. Opening a PDF gives no verdict on its
signatures.
CI for the public repository builds and briefly runs the fuzz targets.
