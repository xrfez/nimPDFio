## Encryption dictionaries that qpdf wrote, with a string and a stream that go with each.

import std/[assertions, strutils]
import nimPDFio/[objects, parser]

type Sample* = object
  name*: string
  encrypt*: string ## The dictionary as it stands in the file.
  title*: string ## The string /Title in object 2, encrypted.
  page*: string ## The data of the page's stream, object 6, encrypted.

proc hex*(s: string): string =
  parseHexStr(s)

const
  FileId* = hex"31415926535897932384626433832795"
  Title* = "Secret title"
  Page* = "0 0 50 50 re f % page"
  Metadata* = "<x>m</x>"

# Made by qpdf 11.3.0 from a file with one page, uncompressed, and a /Title:
#   qpdf --allow-weak-crypto --static-id --static-aes-iv --stream-data=preserve \
#     --object-streams=disable --encrypt <the comment> -- plain.pdf out.pdf
const Samples* = [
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
    name: "aes128empty",
    # '' owner 128 --use-aes=y
    encrypt: """<<
        /CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV2 /Length 16 >> >>
        /Filter /Standard /Length 128
        /O <566fa873ee33c797cd3b904fdadf814afa34df9a38f6ed41b984e2c6da2aa6f5>
        /P -4 /R 4
        /StmF /StdCF /StrF /StdCF
        /U <e21cc3d13b0faa9934db7d20f11e333e0122456a91bae5134273a6db134c87c4> /V 4 >>""",
    title: hex"0e1c2a38465462707e8c9aa8b6c4d2e0d9df099229dbc0d71a3eb2fea1457f91",
    page:
      hex"0e1c2a38465462707e8c9aa8b6c4d2e056d3ad04fb29c9de2c76d1cf9e7f01925de057c7c63c23531e5e2145997a1841",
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

proc parsed*(text: string): PdfObject =
  var pos = 0
  parseObject(text.toOpenArrayByte(0, text.high), pos)

proc dict*(text: string): PdfDict =
  parsed(text).dictVal

proc sample*(name: string): Sample =
  for s in Samples:
    if s.name == name:
      return s
  doAssert false, "no sample " & name
