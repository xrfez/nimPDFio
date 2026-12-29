# Package

version       = "0.3.0"
author        = "xrfez"
description   = "Read, write and change PDF files in pure Nim, with no C library to install"
license       = "MIT"
srcDir        = "src"

# Dependencies

requires "nim >= 2.4.2"
requires "https://github.com/xrfez/nimJPEGio >= 0.6.0 & < 0.7.0"
requires "https://github.com/xrfez/nimDeflate >= 0.7.0 & < 0.8.0"
requires "https://github.com/nim-lang/checksums >= 0.2.2"
requires "https://github.com/cheatfate/nimcrypto >= 0.7.3"

feature "signatures":
  requires "https://github.com/status-im/nim-bearssl >= 0.3.1"
