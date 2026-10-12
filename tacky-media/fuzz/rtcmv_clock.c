/* rtcmv_now_ns for the fuzz targets that link rtc-mv's core sources alone:
 * the library's lives in rtcmv_camera.c, beside the camera backends that
 * would pull libvpx and V4L2 into a parser's fuzzer. The same clock. */
#include "rtcmv_internal.h"

#include <time.h>

int64_t rtcmv_now_ns(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}
