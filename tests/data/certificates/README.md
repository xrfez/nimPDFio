# Certificates for tests/tcryptochain.nim

Made for this project with OpenSSL 3.0.22, under the licence of the project. All names in them are
invented, and the private keys were thrown away.

Each line of `chains.txt` holds a name for the tests and a certificate in base64. Certificates with
the same subject have the same key, but for those called "twin" or "self". Where a name does not say
otherwise, a certificate is signed with ECDSA and SHA-256 and is valid from 2020 to 2034, and `one`,
`mid` and `signer` are what a sound issuer and signer have. `mid` and `one` were issued by `root`,
`two` by `one` and `signer` by `mid`.
