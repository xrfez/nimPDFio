switch("cc", "clang") # libFuzzer comes with clang
switch("panics", "on") # a Defect ends the run and is a finding
switch("noMain", "on") # libFuzzer has its own
switch("define", "noSignalHandler")
switch("define", "useMalloc") # AddressSanitizer then follows every allocation
switch("passC", "-fsanitize=fuzzer,address,undefined")
switch("passC", "-fno-sanitize-recover=undefined") # or a finding is only printed
switch("passL", "-fsanitize=fuzzer,address,undefined")
switch("debugger", "native")
