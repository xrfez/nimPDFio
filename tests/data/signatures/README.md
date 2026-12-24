# Signatures for tests/tcryptopubkey.nim

Made for this project with OpenSSL 3.0.22, under the licence of the project. The private keys were
thrown away. They hold what the vectors of <https://github.com/C2SP/wycheproof> in `../wycheproof`
lack: SHA-1 with PKCS #1 v1.5, other pairs of key and hash function, keys of 1,024 and 2,049 bits,
the longest salt and some shapes of padding. The names of the JSON fields follow theirs.

- `rsa_pkcs1.json`, `rsa_pss.json` and `ecdsa.json` hold keys (`publicKeyDer`, a
  SubjectPublicKeyInfo) with messages and signatures. OpenSSL signed those called "signed by
  openssl", "another message" and "signed with another key". The others were changed or put together
  byte by byte, the RSA ones with the private key.
- `result` is `valid` or `invalid`, and `flags` names what is wrong. `openssl dgst -verify` accepts
  the valid ones and refuses the others, but for the one "longer than any key", which it accepts.
- `refused_keys.json` holds sound public keys that the library does not support.
