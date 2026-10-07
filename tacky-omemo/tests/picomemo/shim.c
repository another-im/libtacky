/* Not picomemo's: the sizes of the structs tests/interop.rs mirrors, so a
 * layout that drifts from omemo.h fails a test instead of corrupting memory. */
#include "omemo.h"

const size_t picomemoSizes[3] = {
    sizeof(struct omemoStore),
    sizeof(struct omemoSession),
    sizeof(struct omemoKeyMessage),
};
