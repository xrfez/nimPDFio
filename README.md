# nimPDFio

nimPDFio is in early development and has no usable PDF features yet.

The goal is a Nim library that reads, writes, and edits PDF files, with support
for layers, georeferenced maps, and page drawing.

## Requirements

Nim 2.4.2 or newer. The formatting test also requires
[nph 0.7.0](https://github.com/arnetheduck/nph) on your `PATH`.

## Tests and documentation

From the repository root, `nim test` without a name runs everything. Pass a
test name to run that test alone. The following command runs the formatting
test.

```sh
nim test tformat
```

This command generates the HTML documentation in `htmldocs/`.

```sh
nim docs
```

## Licence

[MIT](LICENSE)
