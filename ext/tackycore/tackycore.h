/*
 * tackycore.h - forwarder. The core's C ABI header is
 * native/tacky-core/include/tacky_core.h; this file only keeps the include
 * path the extension is built against, as tackykeyring.h does.
 */
#include "../../native/tacky-core/include/tacky_core.h"

/* docs/LOCALSTORE.md §4: release the acks of every account of the core --
 * everything handed to the host so far is on disk. Declared here as well
 * as in tacky_core.h (a compatible redeclaration), so the extension
 * compiles against a header that predates the call; a mismatch is a
 * compile error, which is the point. */
int tacky_core_durable(TackyCore *c);
