#include "framestream_internal.h"

#include <stdarg.h>
#include <stdio.h>

/* Globals are last-writer-wins: tfsInitLogger may be called from any
 * thread, and tfs_log fires from libwebrtc's decode threads and the
 * stream's writer thread. A torn read of either field is harmless. */
static _Atomic tfsLogLevel         g_level = TFS_LOG_NONE;
/* No initializer: older Apple clang rejects `= NULL` on an _Atomic
 * pointer. Static storage is zero-initialized anyway. */
static _Atomic(tfsLogCallbackFunc) g_cb;

void tfsInitLogger(tfsLogLevel level, tfsLogCallbackFunc cb)
{
    atomic_store(&g_level, level);
    atomic_store(&g_cb,    cb);
}

void tfs_log(tfsLogLevel level, const char *fmt, ...)
{
    if (level == TFS_LOG_NONE) return;
    if ((int)level > (int)atomic_load(&g_level)) return;

    char buf[512];
    int  used = snprintf(buf, sizeof(buf), "framestream: ");
    if (used < 0 || (size_t)used >= sizeof(buf)) return;

    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf + used, sizeof(buf) - (size_t)used, fmt, ap);
    va_end(ap);

    tfsLogCallbackFunc cb = atomic_load(&g_cb);
    if (cb) {
        cb(level, buf);
    } else {
        fprintf(stderr, "%s\n", buf);
    }
}
