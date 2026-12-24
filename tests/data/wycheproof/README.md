Test vectors of Project Wycheproof, <https://github.com/C2SP/wycheproof>, folder `testvectors_v1`, under the Apache License 2.0 (`LICENSE`).
They come from commit cb2308fa39a7451e03405ef4796d62dc9924d82d. The files were changed for this project:
only some of the vectors are left, unchanged and with their numbers, so that each flag of a file is there at least once with each `result` it has there.
From the head of a file `notes` was left out, which explains the flags, and of a key every form but `publicKeyDer`. `trimmed` was added and `numberOfTests` counted anew.
`rsa_pss_misc_test.json` has no vector with SHA-224, which the library does not know.
