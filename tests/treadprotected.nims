# Revision 6 encrypts and hashes about a megabyte for a long password: optimized, with every
# check still on, the file takes a fraction of the time.
switch("opt", "speed")
switch("stackTrace", "off")
# Counts allocations, for the check that a lock costs the scan of a file nothing more.
switch("define", "nimAllocStats")
