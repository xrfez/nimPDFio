# Signatures for tests/tcryptopubkey.nim

Made for this project with OpenSSL 3.0.22, under the licence of the project. The private keys were
thrown away. These are not Wycheproof's vectors: only the names of the JSON fields follow
<https://github.com/C2SP/wycheproof>, so that the test can read files of that form.

- `rsa_pkcs1.json`, `rsa_pss.json` and `ecdsa.json` hold keys (`keyDer`, a SubjectPublicKeyInfo)
  with messages and signatures. OpenSSL signed those called "signed by openssl", "empty message",
  "another message" and "signed with another key". The others were changed or put together byte by
  byte, the RSA ones with the private key.
- `result` is `valid`, `invalid` or `acceptable`, and `flags` names what is wrong. `openssl dgst
  -verify` accepts the valid ones and refuses the others, `acceptable` included, but for 9
  signatures with bytes behind them, which it accepts.
- `refused_keys.json` holds sound public keys that the library does not support.
