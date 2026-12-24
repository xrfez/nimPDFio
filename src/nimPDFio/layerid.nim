## The number by which a file's layers are named wherever they are used.

type LayerId* = distinct int32 ## Index into the list of a file's layers.

func `==`*(a, b: LayerId): bool {.borrow.} ## Compare two layer IDs.

const NoLayer* = LayerId(-1) ## Stands where no layer is meant.
