/* rtcmv_kf_throttle: first call passes, repeats inside the window are
 * blocked, and it opens again once the gap has elapsed. */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdio.h>

int main(void)
{
    const int64_t gap = 250 * 1000000LL; /* 250 ms */
    int64_t last = 0;

    assert(rtcmv_kf_throttle(&last, 1000, gap) == 1);       /* first: allowed */
    assert(last == 1000);

    assert(rtcmv_kf_throttle(&last, 1000 + gap / 2, gap) == 0);   /* too soon */
    assert(rtcmv_kf_throttle(&last, 1000 + gap - 1, gap) == 0);
    assert(last == 1000);                                    /* unchanged */

    assert(rtcmv_kf_throttle(&last, 1000 + gap, gap) == 1);  /* exactly at gap */
    assert(last == 1000 + gap);

    assert(rtcmv_kf_throttle(&last, 1000 + gap + 1, gap) == 0);
    assert(rtcmv_kf_throttle(&last, 1000 + 3 * gap, gap) == 1);

    /* NULL last_ns is always allowed (defensive). */
    assert(rtcmv_kf_throttle(NULL, 0, gap) == 1);

    printf("test_kf_throttle: OK\n");
    return 0;
}
