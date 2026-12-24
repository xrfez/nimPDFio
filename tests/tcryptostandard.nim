## Checks keys, passwords and ciphers of protected files against published vectors and against
## files made by qpdf. Before the modules existed, importing them failed.
##
## Each of these was removed alone, and the block named failed:
## the range, the whole bytes and the fixed values of a key's bits, the refusal of an unknown
## revision: `keyLengths`; the lengths of /O, /U, /OE and /UE, whole /U in its comparison, the
## error that names a short entry: `entriesTooShort`; cutting long entries: `entriesTooLong`;
## comparing the hash of a password, both ways to hash the owner's: `samplesOpen`; /Perms, and
## /EncryptMetadata counting from revision 4 on: `changedFlags`; both spellings of a password,
## the spaces and the invisible characters: `spellings`; the 127 bytes: `longPasswords`; the
## length of the file key for each method: `objectNumbers`; the largest padding, and that all of
## it is the same: `paddings`; empty data, two blocks at least, whole blocks: `cutAndDamaged`;
## cutting data for AES to whole blocks: `aesEveryLength`; the length of an RC4 key:
## `rc4Published`.

import std/[assertions, importutils, options, random, strutils]
import checksums/[md5, sha2]
import nimcrypto/[bcmode, rijndael]
import nimPDFio/[limits, objects]
import nimPDFio/codecs/decoded
import nimPDFio/crypto/[rc4, standard]
import ./fuzz/fcrypto

type
  Piece = object
    num: int32 ## The object it belongs to. Its generation is 0.
    data: string

  Sample = object
    name: string
    params: EncryptParams
    user, owner: string
    cipher: CryptMethod
    title, page: Piece ## The string /Title and the stream of the page, encrypted.

proc hex(s: string): string =
  parseHexStr(s)

const FileId = hex"31415926535897932384626433832795"

# Made by qpdf 11.3.0 from a file with one page, uncompressed, and a /Title:
#   qpdf --allow-weak-crypto --static-id --static-aes-iv --stream-data=preserve \
#     --object-streams=disable --encrypt <the comment> -- plain.pdf out.pdf
# The two files of 64 bits, which qpdf does not make, were written by hand. qpdf opens the first
# with the user's password, and the second with both.
const Samples = [
  Sample(
    name: "r2",
    # user owner 40 --annotate=n --print=n
    params: EncryptParams(
      v: 1,
      r: 2,
      keyBits: 40,
      p: -40,
      o: hex"94e8094419662a774442fb072e3d9f19e9d130ec09a4d0061e78fe920f7ab62f",
      u: hex"c7914acc2ec23545fcd16a8ff555640e6ed5d56b97b8783dad8be4b40f67a7c5",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "user",
    owner: "owner",
    cipher: cmRc4,
    title: Piece(num: 2, data: hex"9e0832118fcc15b43d498e66b90a"),
    page: Piece(
      num: 5,
      data:
        hex"1e4cb2ad7d85db21c86305e1adfc3c8329201732e5134b21a2922d5c8c14af96662398316798752ea885baec40f3",
    ),
  ),
  Sample(
    name: "r3",
    # user owner 128 --use-aes=n --modify=none
    params: EncryptParams(
      v: 2,
      r: 3,
      keyBits: 128,
      p: -1324,
      o: hex"0ba3835f88f90388e74e54584125ce142be0de24c6b0d37746e075b891756671",
      u: hex"1ef8a38b8100f57a0d1c9828f9a283be0122456a91bae5134273a6db134c87c4",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "user",
    owner: "owner",
    cipher: cmRc4,
    title: Piece(num: 2, data: hex"0df0d247d4274dca45bbdf4e5ca4"),
    page: Piece(
      num: 5,
      data:
        hex"353c04c44362a4da99413410ef1d643b3b6492a2f555362291ad0b40d2dadb026718857a01048ce49e9db4dee937",
    ),
  ),
  Sample(
    name: "r4rc4",
    # user owner 128 --use-aes=n --force-V4
    params: EncryptParams(
      v: 4,
      r: 4,
      keyBits: 128,
      p: -4,
      o: hex"0ba3835f88f90388e74e54584125ce142be0de24c6b0d37746e075b891756671",
      u: hex"763f954d16622015ee88b60b3eb8f7590122456a91bae5134273a6db134c87c4",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "user",
    owner: "owner",
    cipher: cmRc4,
    title: Piece(num: 2, data: hex"ba81f56a61e31de039e7e4a77f38"),
    page: Piece(
      num: 5,
      data:
        hex"ec55ee87d55ab9f2419271bf30de26104c69d1ffb0fb09b06df60549769967172cab89f65297ebdcbab9f61c9a72",
    ),
  ),
  Sample(
    name: "r4aes",
    # user owner 128 --use-aes=y --extract=n
    params: EncryptParams(
      v: 4,
      r: 4,
      keyBits: 128,
      p: -20,
      o: hex"0ba3835f88f90388e74e54584125ce142be0de24c6b0d37746e075b891756671",
      u: hex"316997e90a3af52e61e9bef749c766c60122456a91bae5134273a6db134c87c4",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "user",
    owner: "owner",
    cipher: cmAesV2,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e0468e14f9c607277bc278f3168105a55b",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e00e17289cc2cca464f4a4dfa62c3600a1fce3fcb1f2766790f51442407f0a5e5c8f383a6f77ef2dc9400588d3ca8798a7",
    ),
  ),
  Sample(
    name: "r4meta",
    # user owner 128 --use-aes=y --cleartext-metadata
    params: EncryptParams(
      v: 4,
      r: 4,
      keyBits: 128,
      p: -4,
      o: hex"0ba3835f88f90388e74e54584125ce142be0de24c6b0d37746e075b891756671",
      u: hex"fb8f3661d99bba02de37f0c770ae4d2a0122456a91bae5134273a6db134c87c4",
      id0: FileId,
      encryptMetadata: false,
    ),
    user: "user",
    owner: "owner",
    cipher: cmAesV2,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e0a91650fc54d89306e1ec33e31285c4c6",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e00c509830c2b963d1596f49b8fa698c7692e6f2da126dfd5549c67da8437cd2bde466b73b14bd681649a0739be1869007",
    ),
  ),
  Sample(
    name: "r5",
    # user owner 256 --force-R5
    params: EncryptParams(
      v: 5,
      r: 5,
      keyBits: 256,
      p: -4,
      o:
        hex"73490cef9bc558865eb768011e69204a36ab296ae911c2d5da37bc7e1b7d70a7d76fa8011432d88f8df8123439c56070",
      u:
        hex"dee6e6f45167716d026d509ce9a449e2a217154bf85863521d019dbcba2d65275720643903d730681d6e33de4b0198b8",
      oe: hex"22e65025dc97d68482519fc9495e79979d0dacb8b2c6c049e258d03b4ebcedd6",
      ue: hex"c1e36cdad130b5d66b09df11ccb37820147cc2b10d8f0d2880509217b7b1c079",
      perms: hex"4beab0506ee3b631aa86de5c3e13e374",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "user",
    owner: "owner",
    cipher: cmAesV3,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e0709e6009f75e7f625a108ab91303c475",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e021880d84b47820af2cec06585879517017c35ddf5140f1c69caf6cb5e98b137efc8b6d683776feb5835ee1d95c854746",
    ),
  ),
  Sample(
    name: "r6",
    # user owner 256 --print=low
    params: EncryptParams(
      v: 5,
      r: 6,
      keyBits: 256,
      p: -2052,
      o:
        hex"5c1a0bcad65b04c982f1ad6e2f9afe50ebecad28dd8fb5d1e96f584e70de8bb2360dc1877e3f04424da1dc6b43fd792c",
      u:
        hex"5b6a63c8d2c488c643ed4e72099a2dbc5620d819a7241372b05c639103203c85762a0f8981b5a5256c74d2e8559bda36",
      oe: hex"32f166415c64a41b436688edd9aa1978dbe5b286c0ef506e237bee0bdc37aab4",
      ue: hex"5bac0c2625747cee5474c3c0a071b59fd8c2696e3f95b7de85ef86c09b7c8d4e",
      perms: hex"b400eae996f7e3d016194e9d0f7c7c9c",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "user",
    owner: "owner",
    cipher: cmAesV3,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e0bc281187a4914dc6e2e21c2a0354dc4a",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e0c5ce706e9baf253e6d8e88196f031debb5233b7ff87dc0642bbf8ad35f0d4efa140b4eba994c445566fc10b7817714d0",
    ),
  ),
  Sample(
    name: "r6meta",
    # user owner 256 --cleartext-metadata
    params: EncryptParams(
      v: 5,
      r: 6,
      keyBits: 256,
      p: -4,
      o:
        hex"c9807a36ce73c611d2c3d0ba0f7ece311647e4bf44275a22256dee1996991533089ebd23167efae9e2976ec47701d8dc",
      u:
        hex"881d26fc0d70120c25701cc487869d5d48e8b46a44ecee5e07cbbd7a8a83f823dd337da5e73479a21aba6cf7c8fc9df6",
      oe: hex"f38b25bc1a3a86e22647405f0c3f65f6bb42bcb4017b4e687da52f1ef34cbd23",
      ue: hex"a4912db218baa7b41efa18d52654efb534aa9284c23d7b4fdd377cbc2658f253",
      perms: hex"c6f3fd03f7a2474de4500abee666a76a",
      id0: FileId,
      encryptMetadata: false,
    ),
    user: "user",
    owner: "owner",
    cipher: cmAesV3,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e091d965d7266f2a4f53d9e4b95e9b0826",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e0c7c4af746df1e5f6d1350c9b898d904e4ee6f2f676d1033e204f7d7f70f48754aaa5fa7f1c83232948e17583cadab3f6",
    ),
  ),
  Sample(
    name: "r2empty",
    # '' owner 40
    params: EncryptParams(
      v: 1,
      r: 2,
      keyBits: 40,
      p: -4,
      o: hex"c92422687facee686e373f10b5c7d04738053152f7e2ee30e11c69ec442576ab",
      u: hex"b3d9fa366906ef42f354c6deb74c59075eaf334eb7c04356ba0d7f3dd8b51d0a",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "",
    owner: "owner",
    cipher: cmRc4,
    title: Piece(num: 2, data: hex"fb8ec542371ee111ea24d7c63d36"),
    page: Piece(
      num: 5,
      data:
        hex"2f47a7201fc17e6de6a70616b1e6e9bfef1cbf4dc39dbfbc608ec8b8c0237ed5cf315fcb98df211f796ba5b6c3ce",
    ),
  ),
  Sample(
    name: "r3empty",
    # '' owner 128 --use-aes=n
    params: EncryptParams(
      v: 2,
      r: 3,
      keyBits: 128,
      p: -4,
      o: hex"566fa873ee33c797cd3b904fdadf814afa34df9a38f6ed41b984e2c6da2aa6f5",
      u: hex"e21cc3d13b0faa9934db7d20f11e333e0122456a91bae5134273a6db134c87c4",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "",
    owner: "owner",
    cipher: cmRc4,
    title: Piece(num: 2, data: hex"2aca2ac6e65d201a29ad4c1b1dbc"),
    page: Piece(
      num: 5,
      data:
        hex"db9d1476754fa1cca73399bf970c59636cb0c2b941aeb81668a628d7e4ffa8b3cbb849c2b78c248f2b2fc3e55d5b",
    ),
  ),
  Sample(
    name: "r4empty",
    # '' owner 128 --use-aes=y
    params: EncryptParams(
      v: 4,
      r: 4,
      keyBits: 128,
      p: -4,
      o: hex"566fa873ee33c797cd3b904fdadf814afa34df9a38f6ed41b984e2c6da2aa6f5",
      u: hex"e21cc3d13b0faa9934db7d20f11e333e0122456a91bae5134273a6db134c87c4",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "",
    owner: "owner",
    cipher: cmAesV2,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e07130edf151ee2c6171bf3d7a95af9547",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e04ff983bc5d9f368c6816e21a65c98d0a15144243e16ce55d024ece49fc49c284ce5f3e6ba28f0aad96886f017f0360e2",
    ),
  ),
  Sample(
    name: "r6empty",
    # '' owner 256
    params: EncryptParams(
      v: 5,
      r: 6,
      keyBits: 256,
      p: -4,
      o:
        hex"6e1a2d669da381f47d95397ff0d008483e89b71aad395d6cbade116870bb10331a752f2895b19920d24576656ddf0317",
      u:
        hex"c6b53a1308675878ee455666b551c9b529119d33364916967514aa915a118632a17231cdf2bffddf540fea63d67a3e89",
      oe: hex"3fe82f6a0df81fc140883ef8e3f290798def36b7d0c80e225f52639a4893c8f6",
      ue: hex"8d0b5d918cf125814cd5a12a0887eeb1406417058d451c3157cbf4e334ee55c7",
      perms: hex"e2333fd6e34dc301fee38b0c9e9eb64f",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "",
    owner: "owner",
    cipher: cmAesV3,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e01d47d787dcc213a6492efea53f50187d",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e005513fd1dab44b532a6df492846b609c71d77d4308d4dbc6ece800e2d0b14d96ec3cc59e1c1dbdcefe6a0512ca28e84e",
    ),
  ),
  Sample(
    name: "r4umlaut",
    # Gr\xfc\xdfe \xd6l 128 --use-aes=y
    params: EncryptParams(
      v: 4,
      r: 4,
      keyBits: 128,
      p: -4,
      o: hex"76aaec2562e838734d3524fe8865a350903cd532632ce938e6cfde5ab8b6a792",
      u: hex"0c17fdcd9a36d773f8834f631bf4e8ec0122456a91bae5134273a6db134c87c4",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "Gr\u00fc\u00dfe",
    owner: "\u00d6l",
    cipher: cmAesV2,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e00b97010ed783a93a48dbce0bcb1baf9e",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e00d9ebf6b399387656179863a50e13377173a4d4e15194b3ad27da65b32fef223f94c2264524f53edfa1b93bc5ba2396a",
    ),
  ),
  Sample(
    name: "r6umlaut",
    # Gr\xfc\xdfe \xd6l 256
    params: EncryptParams(
      v: 5,
      r: 6,
      keyBits: 256,
      p: -4,
      o:
        hex"1817f871e5b2144f98de604763967c6552bb52579d2af70d7388be2ab5d2ed66fa4c08f684f3798fac47337b8bd65bc0",
      u:
        hex"7197d2e78bc94f8dee32c87ee0b45f3988a1716dab89f5b90b7b9773f39a5e17ad8abae89a5b094465c922b37f1e334c",
      oe: hex"2c5236fc83736a8d3c19713b397a7da1dd1e6d70942922bc2a1aa60201b74829",
      ue: hex"b8d6f713cf6810e791db50d7da20a65e768fe9cd61aa394c9eaa739675315855",
      perms: hex"27df8bfad45f92159b7d837d7c368709",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "Gr\u00fc\u00dfe",
    owner: "\u00d6l",
    cipher: cmAesV3,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e0df714d1c1ae9942c38a00a81fde88a6c",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e021da8f0a22796d9b625e172098eb92af7bb416a3388157376d7007d370dc4a9c9ba2655bf3894257ea831c8f01d71211",
    ),
  ),
  Sample(
    name: "r6long",
    # 0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456 owner 256
    params: EncryptParams(
      v: 5,
      r: 6,
      keyBits: 256,
      p: -4,
      o:
        hex"cd234723584bf429e42c38b04201de29e8a441836d2c70513fb2a00e3bf6b2ceb3d8486fbd04f5dc87fc4a71728b4d7f",
      u:
        hex"75c34f85a5d2e1676aa5c50daca0b23f35021c62c27b790d8529d59349f0ac4b2d0bc7b2b22a912265cec46459e68669",
      oe: hex"d5b26adc02b2da0e5fdf3186af4af9aec4f43ee49579d9d2e12958c0d7d31b30",
      ue: hex"be0437299e0b5c32e739377da894670a066839100e950b55f410a46a1d5f3124",
      perms: hex"c00785ad6ffb5b57a8cbd929c7959a32",
      id0: FileId,
      encryptMetadata: true,
    ),
    user:
      "0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456",
    owner: "owner",
    cipher: cmAesV3,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e0b6b2d258577e9100018ece7d560772e3",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e00f32d08cd448e1faf04bd7dc006383adb57b25ef15d05b37d5fead09306454d757201d8cd969fbefb6487b41d78ed9e7",
    ),
  ),
  Sample(
    name: "r6same",
    # same same 256
    params: EncryptParams(
      v: 5,
      r: 6,
      keyBits: 256,
      p: -4,
      o:
        hex"9d3c7e1cb088de0eb535cadfe609f4d26f21b2baa1e530b0d669aa8c6c6810a8ac231c89a5aca3a67b2ee97202b7d053",
      u:
        hex"29e4de25528ae9325d0db40dcda2567195f0c152b5980355ca9bbf45dae37ffe0ebdd22ac594b3aba2dc123e57c108da",
      oe: hex"c4d1ca0526e403733f7a8af9fd1ca6abdd7a20c0305e09db9367c9a5af25194a",
      ue: hex"520bf030a430ab5d326b83653c16a999fba559c68bcdaff65c8b96731867b714",
      perms: hex"388dae36cf0114ccc3ac31f1e03803f1",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "same",
    owner: "same",
    cipher: cmAesV3,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e0dc801dcb17374d558983e9cc9dc8ee1c",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e04c654999578e74434c50970abf3a116fab43937ed2e67450d183dc819d41536ed0c6bb192a7da4428d31d64392e2b63a",
    ),
  ),
  Sample(
    name: "r4same",
    # same same 128 --use-aes=y
    params: EncryptParams(
      v: 4,
      r: 4,
      keyBits: 128,
      p: -4,
      o: hex"72d80447dab347ef4a5ae93cb806d4a069f2fe2a30c58bdf9e241180feb9cd08",
      u: hex"1262c74124a6c5450fab1b3bbfc2ac3b0122456a91bae5134273a6db134c87c4",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "same",
    owner: "same",
    cipher: cmAesV2,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e0b7e8105db8de019a77f47c716b75bc00",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e0ed7824945a948ef61d756da43556322cceff55871226324c2eb98a2c88a845ca594a457a51cf13920efa65032011a50a",
    ),
  ),
  Sample(
    name: "r6space",
    # 'a b' owner 256
    params: EncryptParams(
      v: 5,
      r: 6,
      keyBits: 256,
      p: -4,
      o:
        hex"fa8285ce7caeabe628ba60abff610a7b6390ef41f152c3a0d827383c2f3288747e5ad641ec3564697a6fbf8eb0bad8f8",
      u:
        hex"633e4cf3bdb38645ea1976752f8ab381c8719d358b6f0d3f240cd4523538826ef3f7617928dc01d4218402c094957ba4",
      oe: hex"e633075481ada398a20abf5a691f69d7b38bfbaf10beafd0029d3f9ce165d567",
      ue: hex"9bbd742086bbdd1be563e6b7d300525828f9c70fff5ecdd2b3d37eaa9aa0f97e",
      perms: hex"27a3de0a0f344bb89513ad18bfdec409",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "a b",
    owner: "owner",
    cipher: cmAesV3,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e0a82f61546a95563ef591fb1b2e421032",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e07307b0384fb0d8634b994af14e6604ee52d3e045ef10551814a85165e91a052e7c49e481fe605e600c578baf35f31d5c",
    ),
  ),
  Sample(
    name: "r6nbsp",
    # 'a\xa0b' owner 256
    params: EncryptParams(
      v: 5,
      r: 6,
      keyBits: 256,
      p: -4,
      o:
        hex"fc29ce62ac849e697b31684afb871170081410f96f48ebe1e5e4e0b34758de950890c76a4a7a4ff4f9b4ad026e73ea3a",
      u:
        hex"4a9012d01ee72e764ae07c7f1fe4c67a8889e2149bc3988b6bf2babba4d54f9c7d4da3db0da41240d63efeb85860f6b5",
      oe: hex"616d3ed0311654931c68cf1232a5e7695ef8327013061daf01120763391dc563",
      ue: hex"d53efcbd1d6c097e21f1d7ab8ae82d02e5d6991b51ad3eb40ddf21ade4a7956a",
      perms: hex"6f8835c7e351456cdefde8233f4d6247",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "a\u00a0b",
    owner: "owner",
    cipher: cmAesV3,
    title: Piece(
      num: 2,
      data: hex"0e1c2a38465462707e8c9aa8b6c4d2e0ac5063e9b0fba27123480a31be04f25c",
    ),
    page: Piece(
      num: 5,
      data:
        hex"0e1c2a38465462707e8c9aa8b6c4d2e0cefea2e1192c5bf3a3aa33eb89bfe82c62597d9c50e6131ab2512d85c5d43a6b68e57196937637276a0cc4daa7cf398c",
    ),
  ),
  Sample(
    name: "r3full",
    # 64 bits, written by hand; the owner's rounds take 16 bytes
    params: EncryptParams(
      v: 2,
      r: 3,
      keyBits: 64,
      p: -4,
      o: hex"808b6846e0e99aee3b4dec725c7deb74982fc6c0b56891fc8add0a28ba8cdfe2",
      u: hex"6a5ab84c371817650499ca0001d73d7200000000000000000000000000000000",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "user",
    owner: "owner",
    cipher: cmRc4,
    title: Piece(num: 6, data: hex"f495b3bad384526ae876398f59ab"),
    page: Piece(
      num: 4,
      data:
        hex"9d7ea3b59e0afe3986833d857668dd166432fedf68fd98af1b59ae2e96e6a0fa5ff1fe67988c44f1b3f11c1af996",
    ),
  ),
  Sample(
    name: "r3short",
    # 64 bits, written by hand; the owner's rounds take 8 bytes, as qpdf reads it
    params: EncryptParams(
      v: 2,
      r: 3,
      keyBits: 64,
      p: -4,
      o: hex"c72a52a5d0d5489d9d674ab6a9a8c5bd0c1adad9602807eb1f52867fedb2cd61",
      u: hex"98603d137b36c634f969842af3e709ed00000000000000000000000000000000",
      id0: FileId,
      encryptMetadata: true,
    ),
    user: "user",
    owner: "owner",
    cipher: cmRc4,
    title: Piece(num: 6, data: hex"b48b2c4b18e4b6bb869f9ba4841f"),
    page: Piece(
      num: 4,
      data:
        hex"f76c309018d477f69922c0601b460bea58ef137019b9e9a61fd8665cf89347cdfe7310bff8b6ded7bb6ec081963f",
    ),
  ),
]

const
  Title = "A secret title"
  Page = "BT /F1 12 Tf 72 720 Td (Protected page) Tj ET\n"

template bytes(s: string): openArray[byte] =
  s.toOpenArrayByte(0, s.high)

func blockOf[N: static int](s: string, size: typedesc[array[N, byte]]): size =
  doAssert s.len == N
  for i in 0 ..< N:
    result[i] = byte(s[i])

proc sample(name: string): Sample =
  for s in Samples:
    if s.name == name:
      return s
  doAssert false, "no sample " & name

proc opened(e: EncryptParams, password: string): FileKey =
  let key = e.fileKey(password)
  doAssert key.isSome, "the password does not fit"
  result = key.get

proc refused(e: EncryptParams, password: string): bool =
  e.fileKey(password).isNone

proc read(key: FileKey, m: CryptMethod, piece: Piece): Decoded =
  key.decryptChecked(m, piece.num, 0, piece.data.bytes)

proc whole(data: string): Decoded =
  Decoded(data: data)

proc randomBytes(rng: var Rand, size: int): string =
  result = newString(size)
  for c in result.mitems:
    c = rng.rand(char)

template cbc(mode: typed, key, iv, data: string, run: untyped): string =
  ## `data`, whole blocks, through `run` of nimcrypto's CBC `mode`.
  var output = newString(data.len)
  mode.init(key.bytes, iv.bytes)
  mode.run(data.bytes, output.toOpenArrayByte(0, output.high))
  output

proc cbcEncrypted(key, iv, data: string): string =
  if key.len == 16:
    var mode: CBC[aes128]
    result = cbc(mode, key, iv, data, encrypt)
  else:
    var mode: CBC[aes256]
    result = cbc(mode, key, iv, data, encrypt)

proc cbcDecrypted(key, iv, data: string): string =
  if key.len == 16:
    var mode: CBC[aes128]
    result = cbc(mode, key, iv, data, decrypt)
  else:
    var mode: CBC[aes256]
    result = cbc(mode, key, iv, data, decrypt)

template damageAt(entry: string, e: EncryptParams, password: string) =
  try:
    discard e.fileKey(password)
    doAssert false, "expected an error for " & entry
  except PdfError as error:
    doAssert error.msg == "damaged PDF encryption: " & entry & " is too short",
      error.msg

template unsupportedAs(what: string, body: untyped) =
  try:
    discard body
    doAssert false, "expected a refusal of " & what
  except PdfUnsupportedError as error:
    doAssert error.feature == what, error.feature

block rc4Published:
  # The first two from RFC 6229.
  let zeros = newString(16)
  doAssert rc4(hex"0102030405".bytes, zeros.bytes) ==
    hex"b2396305f03dc027ccc3524a0a1118a8"
  doAssert rc4(hex"0102030405060708090a0b0c0d0e0f10".bytes, zeros.bytes) ==
    hex"9ac7cc9a609d1ef7b2932899cde41b97"
  doAssert rc4("Key".bytes, "Plaintext".bytes) == hex"bbf316e8d940af0ad3"
  doAssert rc4("Key".bytes, "".bytes) == ""
  when compileOption("assertions"):
    doAssertRaises(AssertionDefect):
      discard rc4("".bytes, "Plaintext".bytes)

block aesPublished:
  # NIST SP 800-38A, F.2.1 and F.2.5: what the nimcrypto package must keep giving.
  let iv = hex"000102030405060708090a0b0c0d0e0f"
  let plain =
    hex"6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710"
  let key128 = hex"2b7e151628aed2a6abf7158809cf4f3c"
  let secret128 =
    hex"7649abac8119b246cee98e9b12e9197d5086cb9b507219ee95db113a917678b273bed6b8e3c1743b7116e69e222295163ff1caa1681fac09120eca307586e1a7"
  doAssert cbcEncrypted(key128, iv, plain) == secret128
  doAssert cbcDecrypted(key128, iv, secret128) == plain
  let key256 = hex"603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4"
  let secret256 =
    hex"f58c4c04d6e5f1ba779eabfb5f7bfbd69cfc4e967edb808d679f777bc6702c7d39f23369a9d9bacfa530e26304231461b2eb05e2c39be9fcda6c19078c6a9d1b"
  doAssert cbcEncrypted(key256, iv, plain) == secret256
  doAssert cbcDecrypted(key256, iv, secret256) == plain
  # With AES-256 the file key is the key of every object, so the module takes this one.
  privateAccess(FileKey)
  let key = FileKey(bytes: key256)
  let written = key.encrypt(cmAesV3, 1, 0, plain.bytes, iv.blockOf(AesIv))
  doAssert written.substr(0, 15 + secret256.len) == iv & secret256
  doAssert key.decrypt(cmAesV3, 1, 0, written.bytes) == plain

block aesEveryLength:
  # Empty, cut and whole data with both key sizes, against nimcrypto's own CBC.
  privateAccess(FileKey)
  var rng = initRand(5)
  let key = FileKey(bytes: rng.randomBytes(32))
  # The key of object 7 0 with AES-128, as the standard makes it from the file key.
  let objectKey = hex($toMD5(key.bytes & "\x07\0\0\0\0sAlT"))
  for (m, aesKey) in [(cmAesV2, objectKey), (cmAesV3, key.bytes)]:
    for size in 0 .. 150:
      let data = rng.randomBytes(size)
      let iv = rng.randomBytes(16)
      let used = size - size mod 16
      let plain = cbcDecrypted(aesKey, iv, data.substr(0, used - 1))
      let got = key.decryptChecked(m, 7, 0, (iv & data).bytes)
      if got.status == dsWhole and size > 0:
        doAssert plain.startsWith(got.data) and got.data.len >= used - 16, $size
      else:
        doAssert got.data == plain, $size
      let padding = 16 - size mod 16
      let padded = data & repeat(char(padding), padding)
      doAssert key.encrypt(m, 7, 0, data.bytes, iv.blockOf(AesIv)) ==
        iv & cbcEncrypted(aesKey, iv, padded), $size

block hashesPublished:
  # RFC 1321 and FIPS 180: what the checksums package must keep giving.
  doAssert $toMD5("abc") == "900150983cd24fb0d6963f7d28e17f72"
  doAssert $secureHash(static Sha_256, "abc") ==
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  doAssert $secureHash(static Sha_384, "abc") ==
    "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed" &
    "8086072ba1e7cc2358baeca134c825a7"
  doAssert $secureHash(static Sha_512, "abc") ==
    "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a" &
    "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"

block samplesOpen:
  # Every revision, both passwords, the string and the stream.
  for s in Samples:
    for (password, kind) in [(s.user, pkUser), (s.owner, pkOwner)]:
      let key = s.params.opened(password)
      let expected = if s.user == s.owner: pkOwner else: kind
      doAssert key.password == expected, s.name
      doAssert key.permsAgree, s.name
      doAssert key.read(s.cipher, s.title) == whole(Title), s.name
      doAssert key.read(s.cipher, s.page) == whole(Page), s.name
      doAssert key.decrypt(s.cipher, s.page.num, 0, s.page.data.bytes) == Page, s.name
    doAssert s.params.refused("wrong"), s.name
    if s.user != "":
      doAssert s.params.refused(""), s.name

block samplesWrite:
  # Encrypting gives what qpdf wrote, with the vector it took.
  for s in Samples:
    let key = s.params.opened(s.user)
    var iv: AesIv
    if s.cipher != cmRc4:
      iv = s.title.data.substr(0, 15).blockOf(AesIv)
    doAssert key.encrypt(s.cipher, s.title.num, 0, Title.bytes, iv) == s.title.data,
      s.name
    doAssert key.encrypt(s.cipher, s.page.num, 0, Page.bytes, iv) == s.page.data, s.name

block objectNumbers:
  # Every byte of a large number and generation counts. Worked out with Python's hashlib and
  # openssl for the file keys 01..05 and 01..10.
  proc keyOf(size: int): FileKey =
    privateAccess(FileKey)
    result = FileKey()
    for i in 1 .. size:
      result.bytes.add char(i)

  var iv: AesIv
  for i in 0 .. 15:
    iv[i] = byte(i)
  doAssert keyOf(5).encrypt(cmRc4, 0x123456, 0x789a, Title.bytes, iv) ==
    hex"fde6cb0dd7cc794347e857024adc"
  doAssert keyOf(16).encrypt(cmRc4, 0x123456, 0x789a, Title.bytes, iv) ==
    hex"730166f38d8d52fddf750e786177"
  doAssert keyOf(16).encrypt(cmAesV2, 0x123456, 0x789a, Title.bytes, iv) ==
    hex"000102030405060708090a0b0c0d0e0fd67187833a4143493674a25bc273bfbe"
  # AES-256 takes the key of the file for all of them.
  doAssert keyOf(32).encrypt(cmAesV3, 1, 0, Title.bytes, iv) ==
    keyOf(32).encrypt(cmAesV3, 0x123456, 0x789a, Title.bytes, iv)
  # A key too short or too long for the method.
  unsupportedAs("AES-128 with a key of 40 bits"):
    keyOf(5).decrypt(cmAesV2, 1, 0, Title.bytes)
  unsupportedAs("AES-256 with a key of 128 bits"):
    keyOf(16).decrypt(cmAesV3, 1, 0, Title.bytes)
  unsupportedAs("AES-256 with a key of 40 bits"):
    keyOf(5).encrypt(cmAesV3, 1, 0, Title.bytes, iv)

block roundTrips:
  var rng = initRand(9)
  let key = sample("r6").params.opened("user")
  for m in CryptMethod:
    for size in 0 .. 33:
      let data = rng.randomBytes(size)
      let iv = rng.randomBytes(16).blockOf(AesIv)
      let secret = key.encrypt(m, 7, 1, data.bytes, iv)
      doAssert key.decryptChecked(m, 7, 1, secret.bytes) == whole(data),
        $m & " " & $size
      if m in {cmAesV2, cmAesV3}:
        doAssert secret.len == 16 + size + 16 - size mod 16, "a full block of padding"
      if m == cmIdentity:
        doAssert secret == data

block cutAndDamaged:
  for name in ["r4aes", "r6"]:
    let s = sample(name)
    let key = s.params.opened("user")
    let size = s.page.data.len
    proc part(length: int): Decoded =
      key.decryptChecked(
        s.cipher, s.page.num, 0, s.page.data.toOpenArrayByte(0, length - 1)
      )

    doAssert part(0) == whole(""), "no bytes at all are an empty string"
    for length in [1, 15, 16, 17, 31]:
      doAssert part(length) == Decoded(status: dsCut, offset: length), $length
    for length in [33, 47, size - 1]:
      let blocks = length div 16 - 1
      doAssert part(length) ==
        Decoded(data: Page.substr(0, 16 * blocks - 1), status: dsCut, offset: length)
    # Ends with a whole block, but not with the padding.
    doAssert part(48) == Decoded(
      data: Page.substr(0, 31), status: dsDamaged, offset: 32
    )
    # Bytes after the end: the padding stays, as nothing says that this is the last block.
    let longer = s.page.data & "\r\n"
    let output = key.decryptChecked(s.cipher, s.page.num, 0, longer.bytes)
    doAssert output.status == dsCut and output.offset == size + 2
    doAssert output.data == Page & "\x02\x02"

block paddings:
  # The last block of plain text, and how many bytes of it are padding.
  let key = sample("r6").params.opened("user")
  let iv = default(AesIv)
  for (ending, count) in [
    ("\x01", 1),
    ("\x03\x03\x03", 3),
    (repeat('\x10', 16), 16),
    ("\x00", 0),
    ("\x11", 0),
    (repeat('\x11', 17), 0),
    (repeat('\xff', 32), 0),
    ("\xff", 0),
    ("\x02\x03\x03", 0),
    ("\x01\x02", 0),
  ]:
    let plain = repeat('a', 32 - ending.len) & ending
    # Its own padding makes a block of its own, which is taken off again.
    let secret = key.encrypt(cmAesV3, 1, 0, plain.bytes, iv).substr(0, 47)
    let output = key.decryptChecked(cmAesV3, 1, 0, secret.bytes)
    doAssert output.data == plain.substr(0, 31 - count), ending.escape
    if count > 0:
      doAssert output.status == dsWhole and output.offset == 0, ending.escape
    else:
      doAssert output.status == dsDamaged and output.offset == 32, ending.escape

block permissionFlags:
  # As `qpdf --show-encryption` tells them.
  doAssert sample("r4rc4").params.permissions == {pmPrint .. pmPrintFine}
  doAssert sample("r2").params.permissions ==
    {pmModify, pmCopy, pmFillForms, pmAccessibility, pmAssemble, pmPrintFine}
  doAssert sample("r3").params.permissions ==
    {pmPrint, pmCopy, pmAccessibility, pmPrintFine}
  doAssert sample("r4aes").params.permissions == {pmPrint .. pmPrintFine} - {pmCopy}
  doAssert sample("r6").params.permissions == {pmPrint .. pmPrintFine} - {pmPrintFine}
  doAssert EncryptParams(p: 0).permissions == {}
  for permission, bit in [2, 3, 4, 5, 8, 9, 10, 11]:
    doAssert EncryptParams(p: int32(1 shl bit)).permissions == {Permission(permission)}

block changedFlags:
  # Revision 6 opens and tells it.
  for name in ["r5", "r6"]:
    var e = sample(name).params
    e.p = -1
    doAssert not e.opened("user").permsAgree
    e = sample(name).params
    e.encryptMetadata = false
    doAssert not e.opened("owner").permsAgree
    e = sample(name).params
    for size in [0, 15]:
      e.perms.setLen size
      doAssert not e.opened("user").permsAgree
    e.perms = repeat('x', 16)
    doAssert not e.opened("user").permsAgree
  # /Perms and everything else may be longer than it needs to be.
  var e = sample("r6").params
  e.perms.add "\0\0"
  doAssert e.opened("user").permsAgree
  # Up to revision 4 the flags are part of the key.
  e = sample("r4aes").params
  e.p = -4
  doAssert e.refused("user") and e.refused("owner")
  e = sample("r4meta").params
  e.encryptMetadata = true
  doAssert e.refused("user")
  # Revision 3 knows no /EncryptMetadata.
  e = sample("r3").params
  e.encryptMetadata = false
  discard e.opened("user")

block spellings:
  # The umlauts are PDFDocEncoding in one file and UTF-8 in the other; `samplesOpen` gives both
  # as UTF-8. Bytes that are no UTF-8 are tried as they are.
  discard sample("r4umlaut").params.opened("Gr\xfc\xdfe")
  doAssert sample("r6umlaut").params.refused("Gr\xfc\xdfe")
  doAssert sample("r4umlaut").params.refused("\u65e5\u672c")
  doAssert sample("r4umlaut").params.refused("a\eb")
  # Spaces of every kind, and characters that do not show.
  for password in ["a\u00a0b", "a\u3000b", "a\u200bb", "a\u00ad \u2060b\ufeff"]:
    discard sample("r6space").params.opened(password)
  doAssert sample("r6space").params.refused("ab")
  # qpdf prepares nothing: a file of its that has the other space opens all the same.
  discard sample("r6nbsp").params.opened("a\u00a0b")
  doAssert sample("r6nbsp").params.refused("a b")

block longPasswords:
  let long = sample("r6long")
  doAssert long.user.len == 127
  discard long.params.opened(long.user & "something else")
  doAssert long.params.refused(long.user.substr(0, 125))
  # Up to revision 4, 32 bytes count. The padding is what a shorter one ends with.
  let padding = hex"28bf4e5e4e758a4164004e56fffa01082e2e00b6d0683e802f0ca9fe6453697a"
  let e = sample("r3").params
  discard e.opened("user" & padding.substr(0, 27) & "more")
  doAssert e.refused("user" & padding.substr(0, 26) & "x")

block keyLengths:
  # /V and /R say the length where they can, whatever /Length holds.
  for (name, bits) in [("r2", 128), ("r4aes", 40), ("r4rc4", 0), ("r6", 128)]:
    var e = sample(name).params
    e.keyBits = bits
    discard e.opened("user")
  var e = sample("r3").params
  for bits in [low(int), -8, 0, 32, 39, 41, 127, 136, 256, high(int)]:
    e.keyBits = bits
    unsupportedAs("a key of " & $bits & " bits"):
      e.fileKey("user")
  e.keyBits = 40
  doAssert e.refused("user")
  # /V 1 means 40 bits, also without a /Length.
  e.v = 1
  e.keyBits = 0
  doAssert e.refused("user")
  for revision in [low(int), -1, 0, 1, 7, high(int)]:
    e.r = revision
    unsupportedAs("revision " & $revision):
      e.fileKey("user")

block entriesTooLong:
  # Some writers fill them up with zeros.
  for s in Samples:
    var e = s.params
    for entry in [addr e.o, addr e.u, addr e.oe, addr e.ue]:
      entry[].setLen max(entry[].len, 127)
    doAssert e.opened(s.user).read(s.cipher, s.title) == whole(Title), s.name
    discard e.opened(s.owner)

block entriesTooShort:
  # An empty entry must never look like one that fits.
  for name in ["r2", "r3", "r4aes", "r5", "r6"]:
    let whole = sample(name).params
    var e = whole
    let uNeed = if name in ["r3", "r4aes"]: 16 else: whole.u.len
    for size in [0, 1, uNeed - 1]:
      e.u = whole.u.substr(0, size - 1)
      damageAt("/U", e, "user")
      damageAt("/U", e, "secret word")
    e = whole
    e.o.setLen whole.o.len - 1
    damageAt("/O", e, "owner")
  for name in ["r5", "r6"]:
    let whole = sample(name).params
    # What the other password needs is not needed.
    var e = whole
    e.o = ""
    e.oe = ""
    doAssert e.opened("user").password == pkUser
    damageAt("/O", e, "owner")
    e = whole
    e.oe.setLen 31
    damageAt("/OE", e, "owner")
    discard e.opened("user")
    e = whole
    e.ue.setLen 31
    damageAt("/UE", e, "user")
    doAssert e.opened("owner").password == pkOwner
  # The first 16 bytes of /U are all that is checked from revision 3 on.
  var e = sample("r3").params
  e.u.setLen 16
  discard e.opened("user")

block fuzzTwin:
  # The checks of the fuzz target: whole seeds, cut ones and ones with changed bytes.
  var rng = initRand(17)
  for s in Samples:
    let seed = s.params.seedOf(s.user, s.page.data)
    seed.checkCrypto()
    if s.params.r < 6:
      for _ in 1 .. 40:
        checkCrypto(seed.substr(0, rng.rand(seed.high)))
        var changed = seed
        for _ in 0 .. rng.rand(3):
          changed[rng.rand(changed.high)] = rng.rand(char)
        checkCrypto(changed)
  for size in 0 .. 100:
    checkCrypto(rng.randomBytes(size))

when defined(fuzzSeeds):
  import std/[os, syncio]
  createDir(paramStr(1))
  for s in Samples:
    writeFile(paramStr(1) / s.name, s.params.seedOf(s.user, s.page.data))
