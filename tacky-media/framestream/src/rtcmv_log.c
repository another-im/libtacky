#include "rtcmv_internal.h"

#include <stdarg.h>
#include <stdio.h>

/* Mirror of rtc-ma/src/rtcma_log.c. Globals are last-writer-wins:
 * rtcmvInitLogger may be called from any thread, and rtcmv_log fires
 * from libdatachannel workers, the capture thread, and the decode
 * thread. A torn read of either field is harmless. */
static _Atomic rtcmvLogLevel         g_level = RTCMV_LOG_NONE;
/* No initializer: older Apple clang rejects `= NULL` on an _Atomic
 * pointer. Static storage is zero-initialized anyway. */
static _Atomic(rtcmvLogCallbackFunc) g_cb;

void rtcmvInitLogger(rtcmvLogLevel level, rtcmvLogCallbackFunc cb)
{
    atomic_store(&g_level, level);
    atomic_store(&g_cb,    cb);
}

void rtcmv_log(rtcmvLogLevel level, const char *fmt, ...)
{
    if (level == RTCMV_LOG_NONE) return;
    if ((int)level > (int)atomic_load(&g_level)) return;

    char buf[512];
    int  used = snprintf(buf, sizeof(buf), "rtcmv: ");
    if (used < 0 || (size_t)used >= sizeof(buf)) return;

    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf + used, sizeof(buf) - (size_t)used, fmt, ap);
    va_end(ap);

    rtcmvLogCallbackFunc cb = atomic_load(&g_cb);
    if (cb) {
        cb(level, buf);
    } else {
        fprintf(stderr, "%s\n", buf);
    }
}
