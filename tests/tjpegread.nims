# The decoder's hottest procs run without the compiler's checks; this file's test
# builds them with the checks on, so a broken invariant there stops it. Optimised,
# because the checked build is otherwise much the slowest of the JPEG tests.
switch("define", "jpegChecked")
switch("opt", "speed")
