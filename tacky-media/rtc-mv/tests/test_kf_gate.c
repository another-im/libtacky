/* The receiver's keyframe gate (rtcmv_internal.h): once a frame is lost
 * or a decode fails, nothing but a keyframe is let through until one is
 * admitted - an intact interframe decoded against a stale reference
 * doesn't error, it just comes out corrupted. Exercises the exact
 * functions rtcmv_receiver.c calls, not a reimplementation of the
 * logic, so a wiring mistake there shows up here too. */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdio.h>

int main(void)
{
    atomic_int need;

    /* Fresh receiver: nothing decoded yet, only a keyframe is admitted. */
    atomic_init(&need, 1);
    assert(rtcmv_kfgate_admit(&need, 0) == 0);
    assert(rtcmv_kfgate_admit(&need, 1) == 1);

    /* A keyframe is admitted: gate opens for interframes too, before it
     * is decoded (the interframes queued behind it depend on it). */
    rtcmv_kfgate_on_admit_keyframe(&need);
    assert(rtcmv_kfgate_admit(&need, 0) == 1);
    assert(rtcmv_kfgate_admit(&need, 1) == 1);

    /* Clean decodes, keyframe or not, do not touch the gate. */
    rtcmv_kfgate_on_decode(&need, /*decode_ok=*/1);
    assert(rtcmv_kfgate_admit(&need, 0) == 1);

    /* Reassembly loses a frame: gate shuts until a keyframe is admitted,
     * regardless of how many intact interframes arrive meanwhile. */
    rtcmv_kfgate_on_loss(&need);
    assert(rtcmv_kfgate_admit(&need, 0) == 0);
    assert(rtcmv_kfgate_admit(&need, 0) == 0);
    assert(rtcmv_kfgate_admit(&need, 0) == 0);

    /* A keyframe arrives but fails to decode (e.g. lost itself in part):
     * still shut, and still asking. */
    rtcmv_kfgate_on_admit_keyframe(&need);
    rtcmv_kfgate_on_decode(&need, /*decode_ok=*/0);
    assert(rtcmv_kfgate_admit(&need, 0) == 0);

    /* The next keyframe is admitted: open again. */
    assert(rtcmv_kfgate_admit(&need, 1) == 1);
    rtcmv_kfgate_on_admit_keyframe(&need);
    assert(rtcmv_kfgate_admit(&need, 0) == 1);

    /* A decode failure on an interframe (not just a reassembly-level
     * loss) shuts the gate the same way. */
    rtcmv_kfgate_on_decode(&need, 0);
    assert(rtcmv_kfgate_admit(&need, 0) == 0);
    assert(rtcmv_kfgate_admit(&need, 1) == 1);

    /* Admitting a keyframe opens the gate before it is decoded... */
    rtcmv_kfgate_on_loss(&need);
    assert(rtcmv_kfgate_admit(&need, 1) == 1);
    rtcmv_kfgate_on_admit_keyframe(&need);
    assert(rtcmv_kfgate_admit(&need, 0) == 1);
    /* ...and it failing to decode shuts it again. */
    rtcmv_kfgate_on_decode(&need, /*decode_ok=*/0);
    assert(rtcmv_kfgate_admit(&need, 0) == 0);

    /* A decode never opens the gate. Keyframe K is admitted and queued;
     * before the decode thread reaches it, the reassembler loses I2 and
     * shuts the gate (a keyframe is asked for); K then decodes cleanly.
     * The gate must stay shut: the intact I3 depends on the lost I2, and
     * decoding it against K would put corruption on the screen until the
     * keyframe already asked for lands. The decode of K used to open it. */
    atomic_store(&need, 1);
    assert(rtcmv_kfgate_admit(&need, 1) == 1);          /* K admitted  */
    rtcmv_kfgate_on_admit_keyframe(&need);
    assert(rtcmv_kfgate_admit(&need, 0) == 1);          /* I1 admitted */
    rtcmv_kfgate_on_loss(&need);                        /* I2 lost     */
    rtcmv_kfgate_on_decode(&need, /*decode_ok=*/1);     /* K decoded   */
    assert(atomic_load(&need) == 1);
    assert(rtcmv_kfgate_admit(&need, 0) == 0);          /* I3 dropped  */
    rtcmv_kfgate_on_decode(&need, 1);                   /* I1 decoded  */
    assert(rtcmv_kfgate_admit(&need, 0) == 0);
    /* Only the keyframe asked for reopens it. */
    assert(rtcmv_kfgate_admit(&need, 1) == 1);
    rtcmv_kfgate_on_admit_keyframe(&need);
    assert(rtcmv_kfgate_admit(&need, 0) == 1);

    /* Counted, as the receiver does it: a frame queued before a keyframe
     * that fails to decode leaves the gate as the keyframe set it. I1 was
     * admitted, then K2; I1 fails (it referenced what K2 replaces), K2
     * decodes, and I3 behind K2 goes through. Shutting there would drop
     * every frame until the next keyframe, and ask for one. */
    atomic_uint gen;
    atomic_init(&gen, 0);
    atomic_store(&need, 1);
    const unsigned k0 = rtcmv_kfgate_on_admit_keyframe_gen(&need, &gen);   /* K0 */
    assert(k0 == 1 && atomic_load(&need) == 0);
    const unsigned i1 = atomic_load(&gen);                                /* I1 */
    const unsigned k2 = rtcmv_kfgate_on_admit_keyframe_gen(&need, &gen);   /* K2 */
    assert(k2 == 2 && i1 == 1);
    rtcmv_kfgate_on_decode_gen(&need, /*decode_ok=*/1, k0, &gen);         /* K0 ok */
    rtcmv_kfgate_on_decode_gen(&need, /*decode_ok=*/0, i1, &gen);         /* I1 fails */
    assert(rtcmv_kfgate_admit(&need, 0) == 1);                            /* still open */
    rtcmv_kfgate_on_decode_gen(&need, 1, k2, &gen);                       /* K2 ok */
    assert(rtcmv_kfgate_admit(&need, 0) == 1);                            /* I3 in */
    /* A frame after the last keyframe that fails shuts it, as before. */
    rtcmv_kfgate_on_decode_gen(&need, 0, atomic_load(&gen), &gen);
    assert(rtcmv_kfgate_admit(&need, 0) == 0);
    /* And so does the last keyframe failing itself. */
    const unsigned k3 = rtcmv_kfgate_on_admit_keyframe_gen(&need, &gen);
    rtcmv_kfgate_on_decode_gen(&need, 0, k3, &gen);
    assert(rtcmv_kfgate_admit(&need, 0) == 0);

    printf("test_kf_gate: OK\n");
    return 0;
}
