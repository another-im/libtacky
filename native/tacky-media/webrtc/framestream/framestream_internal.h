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

/* Tight I420 size; chroma rounds up for odd sizes. */
static inline size_t tfs_i420_bytes(int w, int h)
{
    return (size_t)w * h + 2 * ((size_t)((w + 1) / 2) * ((h + 1) / 2));
}

#endif
