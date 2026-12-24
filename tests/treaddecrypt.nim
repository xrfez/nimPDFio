## Opens protected files by their encryption dictionary, sound ones made by qpdf and the same
## ones with odd entries, and decrypts their strings and streams. Before the module existed,
## importing it failed.
##
## Judging /CFM by /V and /R as written, not by the revision that opened, answers "the
## password does not open the PDF file" to "user" on an R5 file whose /R says 3, and refuses
## an RC4 file with /V 4, /CFM /V2 and /R 6 as "/CFM /V2 with /V 4 and /R 6".
##
## Each of these was removed alone, and the block named failed:
## the names in /Filter: `handlers`; the known /V, whole and bounded reals: `versions`; the
## known /R, the usual ones after it, both notes: `revisions`; the bounds and whole bytes of
## /Length, 40 bits after 128, /Length with /V 1, its note: `keyLengths`, `versionOfAnother`;
## a key other than 128 under /V 4: `refusedMethods`;
## /CFM missing or /None, their note, AES by the key, its note: `oddFilters`; /V2 only when
## the key is made for AES-256, an unknown /CFM, and the lowest revision for that check,
## before a password is tried: `refusedMethods`; /StmF and /StrF
## missing: `clearHalves`; entries that are no strings, damage told from a wrong password, the
## notes on short ones: `passwordEntries`; the range, the note and the need of /P:
## `permissionNumbers`; the note on /Perms: `perms`; /EncryptMetadata below /V 4, its kind, and
## asking it: `metadata`; /Crypt in an array, its parameters by position, under /DP, too few or
## of a wrong kind, cross-reference streams: `ownFilter`; /CF below /V 4: `filtersBelowVersion4`;
## /Identity before /CF, /EFF and its /V: `filtersOfTheirOwn`; both notes on data:
## `cutAndDamaged`; the empty password after the given one: `samplesOpen`.

import std/[assertions, options, random, strutils]
import nimPDFio/[limits, objects, parser]
import nimPDFio/crypto/standard
import nimPDFio/read/decrypt

type Sample = object
  name: string
  encrypt: string ## The dictionary as it stands in the file.
  title: string ## The string /Title in object 2, encrypted.
  page: string ## The data of the page's stream, object 6, encrypted.

proc hex(s: string): string =
  parseHexStr(s)

const
  FileId = hex"31415926535897932384626433832795"
  Title = "Secret title"
  Page = "0 0 50 50 re f % page"
  Metadata = "<x>m</x>"

# Made by qpdf 11.3.0 from a file with one page, uncompressed, and a /Title:
#   qpdf --allow-weak-crypto --static-id --static-aes-iv --stream-data=preserve \
#     --object-streams=disable --encrypt <the comment> -- plain.pdf out.pdf
const Samples = [
  Sample(
    name: "rc40",
    # user owner 40
    encrypt: """<<
        /Filter /Standard /Length 40
        /O <94e8094419662a774442fb072e3d9f19e9d130ec09a4d0061e78fe920f7ab62f>
        /P -4 /R 2
        /U <2aa12f26bcf1a217c0f1ee491745f646671475ae85bddf3e3c1a45a8457391cb> /V 1 >>""",
    title: hex"ac563d076af4b9bf6c62ba35",
    page: hex"79eab11ff79942501c8f35adeeee097af20bed6431",
  ),
  Sample(
    name: "rc128",
    # user owner 128 --use-aes=n --modify=none
    encrypt: """<<
        /Filter /Standard /Length 128
        /O <0ba3835f88f90388e74e54584125ce142be0de24c6b0d37746e075b891756671>
        /P -1324 /R 3
        /U <1ef8a38b8100f57a0d1c9828f9a283be0122456a91bae5134273a6db134c87c4> /V 2 >>""",
    title: hex"1fb5c250d22108ca0cbbda5f",
    page: hex"1fb9ec45e62c664fb935058c9f60b58f1c6b6f7b32",
  ),
  Sample(
    name: "rc128v4",
    # user owner 128 --use-aes=n --force-V4
    encrypt: """<<
        /CF << /StdCF << /AuthEvent /DocOpen /CFM /V2 /Length 16 >> >>
        /Filter /Standard /Length 128
        /O <0ba3835f88f90388e74e54584125ce142be0de24c6b0d37746e075b891756671>
        /P -4 /R 4
        /StmF /StdCF /StrF /StdCF
        /U <763f954d16622015ee88b60b3eb8f7590122456a91bae5134273a6db134c87c4> /V 4 >>""",
    title: hex"a8c4e57d67e558e070e7e1b6",
    page: hex"e09243aaccdeec1fc24fd8413ca66b4ef7246f8e02",
  ),
  Sample(
    name: "aes128",
    # user owner 128 --use-aes=y --extract=n
    encrypt: """<<
        /CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV2 /Length 16 >> >>
        /Filter /Standard /Length 128
        /O <0ba3835f88f90388e74e54584125ce142be0de24c6b0d37746e075b891756671>
        /P -20 /R 4
        /StmF /StdCF /StrF /StdCF
        /U <316997e90a3af52e61e9bef749c766c60122456a91bae5134273a6db134c87c4> /V 4 >>""",
    title: hex"0e1c2a38465462707e8c9aa8b6c4d2e0ef03ec4547660e59b27fe210bf3bc7ba",
    page:
      hex"0e1c2a38465462707e8c9aa8b6c4d2e0bd4f97cfc1e96f0ced7afe30294fa0b77bdb86519bf4f01efc191f084deef0f3",
  ),
  Sample(
    name: "aes128clear",
    # user owner 128 --use-aes=y --cleartext-metadata
    encrypt: """<<
        /CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV2 /Length 16 >> >>
        /EncryptMetadata false
        /Filter /Standard /Length 128
        /O <0ba3835f88f90388e74e54584125ce142be0de24c6b0d37746e075b891756671>
        /P -4 /R 4
        /StmF /StdCF /StrF /StdCF
        /U <fb8f3661d99bba02de37f0c770ae4d2a0122456a91bae5134273a6db134c87c4> /V 4 >>""",
    title: hex"0e1c2a38465462707e8c9aa8b6c4d2e0a6586894e4c0fe94079396b2e8fff14d",
    page:
      hex"0e1c2a38465462707e8c9aa8b6c4d2e0e463a49f277385e3a6d888e5153dac17948be9f5fbc98ccea8cf7b190925446c",
  ),
  Sample(
    name: "aes256r5",
    # user owner 256 --force-R5
    encrypt: """<<
        /CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV3 /Length 32 >> >>
        /Filter /Standard /Length 256
        /O <ffcf00a338a0e3332ef9556f73df7eb3afa0c2f492ac6dc025c4a6dccc926cbb923b96992c51fb1d365b7ea72055dbd9>
        /OE <068a28e4fbd8b8106cef6e4a83f46c44287927c196c46a2de53be828c6397540>
        /P -4
        /Perms <1d1e7d33be4126aadbd22c736b66669b> /R 5
        /StmF /StdCF /StrF /StdCF
        /U <52b70b95af74ef2533865afce99197f01fa13eafe6aa94624a154f3a7c0b079f8ed99da633a8b3d35b5d74e406fb4ce0>
        /UE <20618800162cb5f1f3a400877512b8645a5799b0d91df05697fa2f43aeffab98> /V 5 >>""",
    title: hex"0e1c2a38465462707e8c9aa8b6c4d2e078d4cca693334e7f61957f0a2b810813",
    page:
      hex"0e1c2a38465462707e8c9aa8b6c4d2e01f48d1493f638616da49c697e7dd514c8362171a90611ba4f13c7e35b72a2e48",
  ),
  Sample(
    name: "aes256",
    # user owner 256 --print=low
    encrypt: """<<
        /CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV3 /Length 32 >> >>
        /Filter /Standard /Length 256
        /O <085ba85e4e8c59c2d2fc8587b9a219ddb4683e51bae6f4ea84cabd9abdb84f35e7b621a5671197e30c2821230cabbd30>
        /OE <e8ebc7d63669d276e7b0e4aee7e86564e3f94ec2f5fe5ec57da9cd1e505f81ab>
        /P -2052
        /Perms <424f75d6702837c91fd74e70b8256cf1> /R 6
        /StmF /StdCF /StrF /StdCF
        /U <494f2ecbc2c82199ff7c0613e46e764c540003d6613752ca33fbabd1946433942193ccdf4888754bc2e02e912c2da91e>
        /UE <2ac1dae8902c61d127aa5c0db39cd86ac7c428cdacb828842ffe227df61f3117> /V 5 >>""",
    title: hex"0e1c2a38465462707e8c9aa8b6c4d2e0ce7c4f64efd2d3ca17f2481ccc15d374",
    page:
      hex"0e1c2a38465462707e8c9aa8b6c4d2e0ead0229685526b5eb4887653547bc86f596de9c3d4d5ed6a2edb658488e0df06",
  ),
  Sample(
    name: "aes256clear",
    # user owner 256 --cleartext-metadata
    encrypt: """<<
        /CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV3 /Length 32 >> >>
        /EncryptMetadata false
        /Filter /Standard /Length 256
        /O <04ad2d6e2fa5c5eb5ea149259d65b0350e355387de5d053855eb132bbac5f401b43f6bf36bc1a66f2baf16d603b53da4>
        /OE <db686b1e65769b5032ad23a67b3a21db350c99be29ec07ec9239b5105e0a455d>
        /P -4
        /Perms <50059ec05bb298b51066262a8cc2c6aa> /R 6
        /StmF /StdCF /StrF /StdCF
        /U <0aacf62245694df4e6c9b1e110979a1673486f1d17686426f2df786ef677080c637148021fc221c07ca12f80167b0980>
        /UE <c364f0c4a72fe33f9260cad65fd35698626b7e3ea954c8dfcb789c72c7633ab2> /V 5 >>""",
    title: hex"0e1c2a38465462707e8c9aa8b6c4d2e0096e1efc9ecac329ccccc9d97e5b2619",
    page:
      hex"0e1c2a38465462707e8c9aa8b6c4d2e0f111e9f8389c1280fe6be1a58c436f7f2e166d95fc14fd1352b92612e04712d2",
  ),
  Sample(
    name: "rc128empty",
    # '' owner 128 --use-aes=n
    encrypt: """<<
        /Filter /Standard /Length 128
        /O <566fa873ee33c797cd3b904fdadf814afa34df9a38f6ed41b984e2c6da2aa6f5>
        /P -4 /R 3
        /U <e21cc3d13b0faa9934db7d20f11e333e0122456a91bae5134273a6db134c87c4> /V 2 >>""",
    title: hex"388f3ad1e05b651a60ad490a",
    page: hex"6c4f54a5ae03bcc613d0d92a75ecd95bee9220cd53",
  ),
  Sample(
    name: "aes256empty",
    # '' owner 256
    encrypt: """<<
        /CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV3 /Length 32 >> >>
        /Filter /Standard /Length 256
        /O <fb470adab5d44e067c8f708786fcf321298ba4f320fa0edfb01bc2c8d18d34da1a6f3b1dd25eaf196a7df31f12803ea2>
        /OE <b88f0d58d185cd3e539ebd0d7ccc72a7dd2c0530bce4a57fd10a9b708b4e28db>
        /P -4
        /Perms <f21b1cc7d6c00506784dd872468392b1> /R 6
        /StmF /StdCF /StrF /StdCF
        /U <b53bcd67ba1ca6844f05e999dc353863239694d57af5215bfc8e8c2b1ae26aac63cc46ac8a67620e7cbaf35ab8875371>
        /UE <a6785e10fa90e1a47162cc1ce10e683455af4bdcfeb85d7e59d7b1d866cb2934> /V 5 >>""",
    title: hex"0e1c2a38465462707e8c9aa8b6c4d2e0ca90516742ca5fb9f0efe1e78a895bf6",
    page:
      hex"0e1c2a38465462707e8c9aa8b6c4d2e0fef1616f15351730b58e88d8ce94d5a40d46356561c7c1cf39dfd3667731a2e7",
  ),
  Sample(
    name: "rc40r3",
    # user owner, 40 bits with revision 3: written by a script, as qpdf makes none
    encrypt: """<<
        /Filter /Standard /Length 40
        /O <3c482162008fafcb228b7db3c43a1090bc5b56e9b1556e89fc0656fd291f4908>
        /P -4 /R 3
        /U <d3b1553015c7d57ed4c8a35b0f084ee900000000000000000000000000000000> /V 2 >>""",
    title: hex"6f5cb72e07f1b1e8a6ff8af3",
    page: hex"565ffe935cda8e01abbf58a3609bb9369528b22847",
  ),
]

const
  TitleId = PdfRef(num: 2)
  PageId = PdfRef(num: 6)

proc parsed(text: string): PdfObject =
  var pos = 0
  parseObject(text.toOpenArrayByte(0, text.high), pos)

proc dict(text: string): PdfDict =
  parsed(text).dictVal

proc sample(name: string): Sample =
  for s in Samples:
    if s.name == name:
      return s
  doAssert false, "no sample " & name

proc changed(name: string, entries: varargs[(string, string)]): PdfDict =
  ## The dictionary of a sample with these entries set to PDF values, or left out for "".
  result = dict(sample(name).encrypt)
  for (key, value) in entries:
    if value.len > 0:
      result[key] = parsed(value)
    else:
      result.del key

proc withCfm(name, cfm: string): PdfDict =
  ## The dictionary of a sample with `cfm` for the entries of its crypt filter.
  changed(name, ("CF", "<</StdCF<<" & cfm & ">>>>"))

proc cut(name, key: string, size: int): PdfDict =
  ## The dictionary of a sample with `size` bytes of a string, zeros added where it is shorter.
  result = dict(sample(name).encrypt)
  var bytes = result[key].strVal
  bytes.setLen size
  result[key] = toPdf(bytes)

proc open(encrypt: PdfDict, password = "user"): FileCipher =
  initFileCipher(encrypt, FileId, password)

proc checkReads(c: FileCipher, name: string, notes: set[CryptNote]) =
  ## The cipher decrypts the title and the page of the sample, and tells `notes`.
  let s = sample(name)
  doAssert c.notes == notes, name & ": " & $c.notes
  let title = c.decryptString(TitleId, s.title)
  doAssert title == ClearData(data: Title), name & ": " & $title
  let page = c.decryptStream(PageId, PdfDict(), s.page)
  doAssert page == ClearData(data: Page), name & ": " & $page

proc refused(encrypt: PdfDict, password = "wrong"): string =
  ## The feature that is refused when the file is opened with `password`.
  try:
    discard encrypt.open(password)
    doAssert false, "opened"
  except PdfUnsupportedError as error:
    result = error.feature
    doAssert result in error.msg

proc damage(encrypt: PdfDict, password = "user"): string =
  ## What is damaged so much that no password can be tried.
  try:
    discard encrypt.open(password)
    doAssert false, "opened"
  except PdfSyntaxError as error:
    result = error.msg
    result.removePrefix "damaged PDF encryption: "

proc checkLocked(encrypt: PdfDict, password = "user") =
  doAssertRaises PdfPasswordError:
    discard encrypt.open(password)

block samplesOpen:
  for s in Samples:
    let encrypt = dict(s.encrypt)
    let owned = encrypt.open("owner")
    owned.checkReads(s.name, {})
    doAssert owned.key.password == pkOwner and not owned.usedEmpty
    if s.name.endsWith("empty"):
      for password in ["", "wrong"]:
        let c = encrypt.open(password)
        c.checkReads(s.name, {})
        doAssert c.key.password == pkUser and c.usedEmpty == (password == "wrong")
    else:
      let c = encrypt.open("user")
      c.checkReads(s.name, {})
      doAssert c.key.password == pkUser and not c.usedEmpty
      for password in ["", "wrong"]:
        encrypt.checkLocked password

block passwordMessages:
  # Whoever gave no password is told that one is needed.
  for (password, message) in [
    ("", "the PDF file needs a password"),
    ("wrong", "the password does not open the PDF file"),
  ]:
    try:
      discard changed("rc128").open(password)
      doAssert false, "opened"
    except PdfPasswordError as error:
      doAssert error.msg == message

block methods:
  for (name, expected) in {
    "rc40": cmRc4, "rc128v4": cmRc4, "aes128": cmAesV2, "aes256r5": cmAesV3
  }:
    let c = changed(name).open
    doAssert c.strings == expected and c.streams == expected

block handlers:
  doAssert changed("aes128", ("Filter", "")).refused == "no name in /Filter"
  doAssert changed("aes128", ("Filter", "(Standard)")).refused == "no name in /Filter"
  doAssert changed("aes128", ("Filter", "/Adobe.PubSec")).refused ==
    "/Filter /Adobe.PubSec"

block versions:
  for v in ["0", "3", "6", "-1", "4294967300"]:
    doAssert changed("aes128", ("V", v)).refused == "/V " & v
  for v in ["", "/4", "4.5", "1000000000000000000000000000000.0", "7 0 R"]:
    doAssert changed("aes128", ("V", v)).refused == "no number in /V"
  changed("aes128", ("V", "4.0")).open.checkReads("aes128", {cnNumber})

block revisions:
  for name in ["rc40", "rc128", "aes128", "aes256"]:
    for r in ["", "/3", "7 0 R"]:
      changed(name, ("R", r)).open.checkReads(name, {cnRevision})
  for r in ["1", "7", "0", "4294967300"]:
    doAssert changed("aes128", ("R", r)).refused == "/R " & r
  # One that belongs to another /V is tried as it stands, then the usual ones are.
  for (name, r) in {
    "rc128": "2",
    "rc128": "4",
    "rc128": "5",
    "aes128": "2",
    "aes128": "3",
    "aes128": "6",
  }:
    let encrypt = changed(name, ("R", r))
    encrypt.open.checkReads(name, {cnRevision})
    # Entries too short for the first are long enough to tell that the password is wrong.
    encrypt.checkLocked "wrong"

block versionOfAnother:
  # /R tells the length of the key, and that the method.
  for (name, v) in {"aes128": "5", "aes256r5": "4", "aes256r5": "2"}:
    changed(name, ("V", v)).open.checkReads(name, {cnRevision})
  let c = changed("rc128", ("V", "1")).open
  c.checkReads("rc128", {cnKeyLength})

block keyLengths:
  for length in ["", "0", "256", "100", "39", "-128", "4294967424", "/128", "7 0 R"]:
    for name in ["rc128", "rc40r3"]:
      changed(name, ("Length", length)).open.checkReads(name, {cnKeyLength})
    # The other revisions and versions do without it.
    for name in ["rc40", "rc128v4", "aes128", "aes256r5"]:
      changed(name, ("Length", length)).open.checkReads(name, {})
  for length in ["40", "64"]:
    changed("rc128", ("Length", length)).checkLocked
  changed("rc128", ("Length", "128.0")).open.checkReads("rc128", {cnNumber})
  changed("rc40r3", ("V", "1")).open.checkReads("rc40r3", {})

block oddFilters:
  for name in ["aes128", "aes256r5"]:
    for encrypt in [
      changed(name, ("CF", "")),
      changed(name, ("CF", "7 0 R")),
      changed(name, ("CF", "<<>>")),
      changed(name, ("CF", "<</StdCF 7 0 R>>")),
      changed(name, ("StmF", "/Other")),
      changed(name, ("StrF", "/Other")),
      changed(name, ("StmF", "7 0 R"), ("StrF", "(StdCF)")),
      withCfm(name, ""),
      withCfm(name, "/CFM/None"),
      withCfm(name, "/CFM 7 0 R"),
    ]:
      encrypt.open.checkReads(name, {cnFilter})
    for length in ["0", "16", "128", "256", "/x"]:
      let cfm = if name == "aes128": "/CFM/AESV2" else: "/CFM/AESV3"
      withCfm(name, cfm & "/Length " & length).open.checkReads(name, {})
  withCfm("aes128", "/CFM/AESV3").open.checkReads("aes128", {cnMethod})
  withCfm("aes256r5", "/CFM/AESV2").open.checkReads("aes256r5", {cnMethod})
  # Below /V 4 none of this means anything.
  changed("rc128", ("CF", "<</StdCF<</CFM/AESV2>>>>"), ("StmF", "/StdCF")).open
    .checkReads("rc128", {})

block refusedMethods:
  doAssert withCfm("aes256r5", "/CFM/V2").refused == "/CFM /V2 with /V 5 and /R 5"
  # Revision 4 could do with /V2, so the password is asked for before the method is refused.
  let mixed = changed("aes256r5", ("V", "4"), ("CF", "<</StdCF<</CFM/V2>>>>"))
  mixed.checkLocked "wrong"
  doAssert mixed.refused("user") == "/CFM /V2 with /V 4 and /R 5"
  # The revision that opened says whether /V2 can be, not /V or /R as written.
  let shifted = changed("rc128v4", ("V", "5"))
  shifted.open.checkReads("rc128v4", {cnRevision})
  shifted.checkLocked "wrong"
  for r in ["3", "5", "6"]:
    let encrypt = changed("rc128v4", ("R", r))
    encrypt.open.checkReads("rc128v4", {cnRevision})
    encrypt.checkLocked "wrong"
  for r in ["2", "3", "4", ""]:
    let encrypt = changed("aes256r5", ("R", r))
    encrypt.open.checkReads("aes256r5", {cnRevision})
    encrypt.checkLocked "wrong"
  # /V 4 states 128 bits; a key of 40 that opens is told.
  let short = changed(
    "rc40r3",
    ("V", "4"),
    ("R", "4"),
    ("CF", "<</StdCF<</CFM/V2>>>>"),
    ("StmF", "/StdCF"),
    ("StrF", "/StdCF"),
  )
  short.open.checkReads("rc40r3", {cnKeyLength})
  short.checkLocked "wrong"
  for name in ["aes128", "aes256r5"]:
    doAssert withCfm(name, "/CFM/AESV4").refused == "/CFM /AESV4"
    for key in ["StmF", "StrF"]:
      let encrypt =
        changed(name, ("CF", "<</StdCF<</CFM/AESV2>>/New<</CFM/Foo>>>>"), (key, "/New"))
      doAssert encrypt.refused == "/CFM /Foo"

block clearHalves:
  # /Identity, and a missing name, leave strings or streams as they are.
  for (filter, notes) in {"/Identity": {}, "": {cnNoFilter}}:
    let s = sample("aes128")
    let clearStrings = changed("aes128", ("StrF", filter)).open
    doAssert clearStrings.notes == notes
    doAssert clearStrings.decryptString(TitleId, Title) == ClearData(data: Title)
    doAssert clearStrings.decryptStream(PageId, PdfDict(), s.page).data == Page
    let clearStreams = changed("aes128", ("StmF", filter)).open
    doAssert clearStreams.notes == notes
    doAssert clearStreams.decryptString(TitleId, s.title).data == Title
    doAssert clearStreams.decryptStream(PageId, PdfDict(), Page) == ClearData(
      data: Page
    )

block passwordEntries:
  for name in ["rc128", "aes128", "aes256r5"]:
    for key in ["O", "U"]:
      cut(name, key, 127).open.checkReads(name, {})
      for value in ["/Name", "12", "7 0 R"]:
        doAssert changed(name, (key, value)).damage == "/" & key & " is not a string"
  for name in ["rc128", "aes128"]:
    cut(name, "U", 16).open.checkReads(name, {})
    doAssert cut(name, "U", 15).damage == "/U is too short"
    doAssert cut(name, "O", 31).damage == "/O is too short"
    doAssert changed(name, ("O", "")).damage == "/O is too short"
  # From revision 5 on, each password has its own entries.
  for (key, size) in {"O": 47, "OE": 31}:
    let encrypt = cut("aes256r5", key, size)
    encrypt.open.checkReads("aes256r5", {cnShortEntry})
    doAssert encrypt.damage("owner") == "/" & key & " is too short"
  for value in ["", "/Name"]:
    let encrypt = changed("aes256r5", ("UE", value))
    encrypt.open("owner").checkReads("aes256r5", {cnShortEntry})
    doAssert encrypt.damage == "/UE is too short"

block permissionNumbers:
  for name in ["rc40", "aes128", "aes256r5"]:
    let p = changed(name)["P"].intVal
    let allowed = changed(name).open.permissions
    doAssert pmPrint in allowed
    for written in [$(p + (1'i64 shl 32)), $p & ".0", $(p + (1'i64 shl 32)) & ".0"]:
      let c = changed(name, ("P", written)).open
      c.checkReads(name, {cnNumber})
      doAssert c.permissions == allowed
    for written in ["", "/x", "-4.5", "4294967296", "-2147483649", "7 0 R"]:
      let encrypt = changed(name, ("P", written))
      if name == "aes256r5":
        let c = encrypt.open
        c.checkReads(name, {cnPermissions, cnPerms})
        doAssert c.permissions == {}
      else:
        doAssert encrypt.damage == "/P is not a number of 32 bits"
  doAssert pmCopy notin changed("aes128").open.permissions

block perms:
  for value in ["", "/x", "<00>", "<00112233445566778899aabbccddeeff>"]:
    changed("aes256r5", ("Perms", value)).open.checkReads("aes256r5", {cnPerms})
  let c = changed("aes256", ("P", "-4")).open
  c.checkReads("aes256", {cnPerms})

block metadata:
  let kind = dict"<</Type/Metadata/Subtype/XML>>"
  for name in ["aes128clear", "aes256clear"]:
    let c = changed(name).open
    doAssert not c.encryptMetadata
    doAssert c.decryptStream(PageId, kind, Metadata) == ClearData(data: Metadata)
    # The stream's own filter comes first.
    let own = dict"<</Type/Metadata/Filter/Crypt/DecodeParms<</Name/StdCF>>>>"
    doAssert c.decryptStream(PageId, own, sample(name).page).data == Page
  for name in ["aes128", "aes256r5"]:
    let c = changed(name).open
    doAssert c.encryptMetadata
    doAssert c.decryptStream(PageId, kind, sample(name).page).data == Page
    changed(name, ("EncryptMetadata", "/false")).open.checkReads(name, {cnMetadata})
  for (name, revision) in {"rc40": "2", "rc128": "3", "rc128": "4"}:
    let c = changed(name, ("EncryptMetadata", "false"), ("R", revision)).open
    doAssert c.encryptMetadata
    doAssert c.decryptStream(PageId, kind, sample(name).page).data == Page

block ownFilter:
  const Clear = [
    "/Filter/Crypt", "/Filter[/Crypt/FlateDecode]", "/Filter[/FlateDecode/Crypt]",
    "/Filter/Crypt/DecodeParms<</Type/CryptFilterDecodeParms>>",
    "/Filter/Crypt/DecodeParms<</Name/Identity>>",
    "/Filter[/Crypt/FlateDecode]/DecodeParms[<</Name/Identity>>null]",
    "/Filter[/FlateDecode/Crypt]/DecodeParms[<</Name/StdCF>><</Name/Identity>>]",
    "/Filter[/FlateDecode/Crypt]/DecodeParms[<</Name/StdCF>>]", "/Type/XRef",
    "/Type/XRef/Filter/Crypt/DecodeParms<</Name/StdCF>>",
  ]
  const Encrypted = [
    "/Filter/FlateDecode/DecodeParms<</Name/Identity>>",
    "/Filter/Crypt/DecodeParms<</Name/StdCF>>", "/Filter/Crypt/DP<</Name/StdCF>>",
    "/Filter[/Crypt/FlateDecode]/DecodeParms[<</Name/StdCF>>null]",
    "/Filter[/FlateDecode/Crypt]/DecodeParms[null<</Name/StdCF>>]",
    "/Filter[/Crypt/FlateDecode]/DecodeParms<</Name/StdCF>>",
  ]
  const Odd = [
    "/Filter/Crypt/DecodeParms<</Name/Other>>",
    "/Filter[/FlateDecode/Crypt]/DecodeParms[null<</Name/Other>>]",
    "/Filter/Crypt/DecodeParms<</Name 7 0 R>>", "/Filter/Crypt/DecodeParms 7 0 R",
  ]
  for name in ["rc128", "rc128v4", "aes128", "aes256r5"]:
    let s = sample(name)
    # With /StmF /Identity, only the stream's own filter can say that it is encrypted.
    for c in [changed(name).open, changed(name, ("StmF", "/Identity")).open]:
      for entries in Clear:
        let page = c.decryptStream(PageId, dict("<<" & entries & ">>"), Page)
        doAssert page == ClearData(data: Page), name & entries
      for entries in Encrypted[1 ..^ 1]:
        let page = c.decryptStream(PageId, dict("<<" & entries & ">>"), s.page)
        # Without /CF, as below /V 4, no name is known.
        let notes =
          if name == "rc128":
            {cnFilter}
          else:
            {}
        doAssert page == ClearData(data: Page, notes: notes), name & entries
      # The usual method for /V 4 is AES, so that it cannot stand in for RC4 there.
      for entries in (if name == "rc128v4": @[] else: @Odd):
        let page = c.decryptStream(PageId, dict("<<" & entries & ">>"), s.page)
        doAssert page == ClearData(data: Page, notes: {cnFilter}), name & entries
    let plain = dict("<<" & Encrypted[0] & ">>")
    doAssert changed(name).open.decryptStream(PageId, plain, s.page).data == Page

block filtersBelowVersion4:
  # /CF means nothing there, so the name is unknown and RC4 stays.
  let c = changed("rc128", ("CF", "<</StdCF<</CFM/AESV2>>>>")).open
  let own = dict"<</Filter/Crypt/DecodeParms<</Name/StdCF>>>>"
  doAssert c.decryptStream(PageId, own, sample("rc128").page) ==
    ClearData(data: Page, notes: {cnFilter})

block filtersOfTheirOwn:
  # One file with two methods. Only what uses the unknown one is refused.
  let c = changed(
    "aes128",
    (
      "CF",
      "<</StdCF<</CFM/AESV2>>/Old<</CFM/V2>>/New<</CFM/Foo>>/Long<</CFM/AESV3>>" &
        "/Identity<</CFM/AESV2>>>>",
    ),
    ("EFF", "/Old"),
  ).open
  c.checkReads("aes128", {})
  let old =
    c.key.encrypt(cmRc4, 6, 0, Page.toOpenArrayByte(0, Page.high), default(AesIv))
  proc own(name: string): PdfDict =
    dict("<</Filter/Crypt/DecodeParms<</Name/" & name & ">>>>")

  doAssert c.decryptStream(PageId, own"Old", old) == ClearData(data: Page)
  doAssert c.decryptStream(PageId, own"Long", sample("aes128").page) ==
    ClearData(data: Page, notes: {cnMethod})
  doAssert c.decryptStream(PageId, own"Identity", Page) == ClearData(data: Page)
  try:
    discard c.decryptStream(PageId, own"New", old)
    doAssert false, "decrypted by an unknown method"
  except PdfUnsupportedError as error:
    doAssert error.feature == "/CFM /Foo"

  # /EFF is for embedded files that name no filter themselves.
  let file = dict"<</Type/EmbeddedFile>>"
  doAssert c.decryptStream(PageId, file, old) == ClearData(data: Page)
  let named = dict"<</Type/EmbeddedFile/Filter/Crypt/DecodeParms<</Name/StdCF>>>>"
  doAssert c.decryptStream(PageId, named, sample("aes128").page).data == Page
  for name in ["aes128", "rc128"]:
    # Without one they are streams like others; below /V 4 it means nothing.
    let entry = if name == "rc128": "/Identity" else: ""
    let same = changed(name, ("EFF", entry)).open
    doAssert same.decryptStream(PageId, file, sample(name).page) == ClearData(
      data: Page
    )

block cutAndDamaged:
  for name in ["aes128", "aes256r5"]:
    let c = changed(name).open
    let whole = sample(name).page # 16 bytes, then two blocks.
    for (size, data, notes) in [
      (0, "", {}),
      (1, "", {cnDataCut}),
      (15, "", {cnDataCut}),
      (16, "", {cnDataCut}),
      (17, "", {cnDataCut}),
      (31, "", {cnDataCut}),
      (32, Page.substr(0, 15), {cnDataDamaged}),
      (33, Page.substr(0, 15), {cnDataCut}),
    ]:
      let expected = ClearData(data: data, notes: notes)
      doAssert c.decryptStream(PageId, PdfDict(), whole.substr(0, size - 1)) == expected
      doAssert c.decryptString(PageId, whole.substr(0, size - 1)) == expected
    # A name that is not in /CF and a cut are both told.
    let other = dict"<</Filter/Crypt/DecodeParms<</Name/Other>>>>"
    doAssert c.decryptStream(PageId, other, whole.substr(0, 40)).notes ==
      {cnFilter, cnDataCut}

block anyValues:
  # Whatever an entry holds, only the documented errors come out.
  const Values = [
    "null", "true", "false", "0", "-1", "2", "3", "4", "5", "6", "40", "128", "1.5",
    "9223372036854775807", "-9223372036854775808", "1000000000000000000000000000000.0",
    "/StdCF", "/Identity", "/None", "()",
    "(0123456789abcdef0123456789abcdef0123456789abcdef)", "[]", "[/Crypt 7 0 R]",
    "<<>>", "<</StdCF<</CFM/V2>>>>", "<</StdCF null>>", "7 0 R",
  ]
  const Keys = [
    "Filter", "V", "R", "Length", "P", "O", "U", "OE", "UE", "Perms", "CF", "StmF",
    "StrF", "EFF", "EncryptMetadata", "Type", "DecodeParms",
  ]
  var rng = initRand(58)
  var opened, failed = 0
  for _ in 1 .. 1500:
    let s = sample(rng.sample(["rc40", "rc128", "aes128", "aes256r5"]))
    var encrypt = dict(s.encrypt)
    var stream = PdfDict()
    for _ in 1 .. 2:
      encrypt[rng.sample(Keys)] = parsed(rng.sample(Values))
      stream[rng.sample(Keys)] = parsed(rng.sample(Values))
    try:
      let c = encrypt.open(rng.sample(["user", "owner", ""]))
      discard c.decryptString(TitleId, s.title)
      discard c.decryptStream(PageId, stream, s.page)
      inc opened
    except PdfPasswordError, PdfUnsupportedError, PdfSyntaxError:
      inc failed
  doAssert opened > 100 and failed > 100
