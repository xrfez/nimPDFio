# Tests and the fuzz targets one folder deeper import the package as `import nimPDFio/...` or
# `import nimPDFio`, also where nim.cfg has lost `src` (`atlas rep`, as in CI, writes that file anew).
switch("path", thisDir() & "/../src")
