/* framestream_internal.h - the writer's own logging and sizes. */
#ifndef TFS_INTERNAL_H
#define TFS_INTERNAL_H

#include "framestream.h"

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

void tfs_log(tfsLogLevel level, const char *fmt, ...)
    __attribute__((format(printf, 2, 3)));

#define TFS_LOGF(lvl, ...) tfs_log((lvl), __VA_ARGS__)
#define TFS_ERR(...)  TFS_LOGF(TFS_LOG_ERROR,   __VA_ARGS__)
#define TFS_WARN(...) TFS_LOGF(TFS_LOG_WARNING, __VA_ARGS__)
#define TFS_INFO(...) TFS_LOGF(TFS_LOG_INFO,    __VA_ARGS__)
#define TFS_DBG(...)  TFS_LOGF(TFS_LOG_DEBUG,   __VA_ARGS__)

/* The largest width or height a frame stream carries (rtc-mv's reader
 * refuses more): it keeps every size product inside 2^31, so none wraps
 * on a 32-bit size_t. */
#define TFS_MAX_DIM 16384

/* Tight I420 size; chroma rounds up for odd sizes. 0 for a size out of
 * range (<= 0, or over TFS_MAX_DIM). */
static inline size_t tfs_i420_bytes(int w, int h)
{
    if (w <= 0 || h <= 0 || w > TFS_MAX_DIM || h > TFS_MAX_DIM) return 0;
    return (size_t)w * h + 2 * ((size_t)((w + 1) / 2) * ((h + 1) / 2));
}

#endif
