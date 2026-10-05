/* The track registry: a sender and a receiver per track, looked up by
 * track id; a slot is given back once both are cleared; the table holds
 * 64 tracks and refuses a 65th without disturbing the others. The
 * registry only stores the pointers, so tokens stand in for objects. */

#include "rtcmv_internal.h"

#include <assert.h>
#include <stdio.h>

static char g_tok[200];
#define S(i) ((RtcmvSender *)&g_tok[(i)])
#define R(i) ((RtcmvReceiver *)&g_tok[100 + (i)])

static int g_calls;
static void bump(RtcmvSender *s, void *arg)
{
    assert(s == S(1));
    assert(arg == &g_calls);
    g_calls++;
}

int main(void)
{
    /* Nothing registered yet. */
    assert(!rtcmv_reg_sender(5));
    assert(!rtcmv_reg_receiver(5));
    assert(rtcmv_reg_with_sender(5, bump, &g_calls) == -1);
    rtcmv_reg_set_sender(5, NULL);          /* clearing nothing is fine */
    rtcmv_reg_set_receiver(5, NULL);

    /* Both halves on one track. */
    rtcmv_reg_set_sender(5, S(1));
    rtcmv_reg_set_receiver(5, R(1));
    assert(rtcmv_reg_sender(5) == S(1));
    assert(rtcmv_reg_receiver(5) == R(1));
    assert(rtcmv_reg_with_sender(5, bump, &g_calls) == 0 && g_calls == 1);

    /* Clearing the sender keeps the receiver, and the other way round. */
    rtcmv_reg_set_sender(5, NULL);
    assert(!rtcmv_reg_sender(5));
    assert(rtcmv_reg_receiver(5) == R(1));
    assert(rtcmv_reg_with_sender(5, bump, &g_calls) == -1 && g_calls == 1);
    rtcmv_reg_set_receiver(5, NULL);
    assert(!rtcmv_reg_receiver(5));

    /* A receiver alone on a track, replaced in place. */
    rtcmv_reg_set_receiver(6, R(2));
    rtcmv_reg_set_receiver(6, R(3));
    assert(rtcmv_reg_receiver(6) == R(3));
    rtcmv_reg_set_receiver(6, NULL);

    /* The table fills at 64 tracks; a 65th is not registered. */
    for (int t = 0; t < 64; t++) rtcmv_reg_set_sender(1000 + t, S(t % 50));
    rtcmv_reg_set_sender(2000, S(1));
    rtcmv_reg_set_receiver(2001, R(1));
    assert(!rtcmv_reg_sender(2000));
    assert(!rtcmv_reg_receiver(2001));
    for (int t = 0; t < 64; t++) assert(rtcmv_reg_sender(1000 + t) == S(t % 50));

    /* Freed, the slots take new tracks again. */
    for (int t = 0; t < 64; t++) rtcmv_reg_set_sender(1000 + t, NULL);
    rtcmv_reg_set_sender(2000, S(1));
    assert(rtcmv_reg_sender(2000) == S(1));
    rtcmv_reg_set_sender(2000, NULL);

    puts("test_reg: ok");
    return 0;
}
