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
## `permissionNumbers`; the note on /Perms: `perms`; /EncryptMetadata below /V 4, its kind,
## asking it, and before an own filter that is not usable: `metadata`; /Crypt in an array, its
## parameters by position, under /DP, too few or of a wrong kind, cross-reference streams:
## `ownFilter`; /CF below /V 4: `filtersBelowVersion4`;
## /Identity before /CF, /EFF and its /V: `filtersOfTheirOwn`; both notes on data:
## `cutAndDamaged`; the empty password after the given one: `samplesOpen`.

import std/[assertions, options, random, strutils]
import nimPDFio/[limits, objects]
import nimPDFio/crypto/standard
import nimPDFio/read/decrypt
import ./cryptsamples

const
  TitleId = PdfRef(num: 2)
  PageId = PdfRef(num: 6)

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
    # One that is not usable does not count.
    for parms in ["<</Name/Other>>", "<</Name(StdCF)>>", "/StdCF"]:
      let unusable = dict("<</Type/Metadata/Filter/Crypt/DecodeParms" & parms & ">>")
      doAssert c.decryptStream(PageId, unusable, Metadata) == ClearData(data: Metadata),
        parms
    doAssert name.withCfm("").open.decryptStream(PageId, own, Metadata) ==
      ClearData(data: Metadata)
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
