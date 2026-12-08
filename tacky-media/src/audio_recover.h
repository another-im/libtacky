/* audio_recover.h -- when an rtc-ma side whose device stopped by itself is
 * to be restarted, for tacky_media.c: the datachannel backend's twin of
 * webrtc/src/audio_watch.h. Header-only and free of rtc-ma, so that
 * tests/test_tacky_media.c holds it to its contract with a fake device.
 *
 * rtc-ma notices a lost device (miniaudio's `stopped`, the device's state,
 * no data callback for RTCMA_DEVICE_STALL_MS) and latches it: *_running
 * answers 0 until the handle is reopened or started. It never brings the
 * device back itself, and until 2026-12-08 neither did this backend: a
 * resume from sleep on Windows (the endpoint invalidated) or a headset
 * unplugged left the call silent until the host picked a device again. Now
 * a look every TM_AR_TICK_MS, while a pc has audio, restarts a side that is
 * open but not running: reopened on its device (the one open, else the
 * default) and started. A first restart is quiet: a device that comes
 * straight back is a glitch. One that did not bring the side back is a
 * lost device, said once (deviceLost), and the restarts go on, 1 s doubling
 * to TM_AR_MAX_BACKOFF_MS, for as long as the side is open. A side is back
 * once it still runs `confirm_ms` after a restart, longer than rtc-ma's
 * stall window, inside which a reopened device that delivers nothing would
 * have been latched lost again. */
#ifndef TACKY_MEDIA_AUDIO_RECOVER_H
#define TACKY_MEDIA_AUDIO_RECOVER_H

#include <stdint.h>

#define TM_AR_TICK_MS        250
#define TM_AR_MAX_BACKOFF_MS 10000

typedef struct {
    int     attempts;      /* restarts since the side last ran for good */
    int     lost_said;     /* deviceLost said for this loss */
    int64_t next_try;      /* no restart before (ms) */
    int64_t restarted_at;  /* the last restart (ms) */
} tm_ar;

typedef struct {
    int restart;   /* reopen and start the side now */
    int lost;      /* say deviceLost (once per loss) */
    int back;      /* the side ran on after a restart */
} tm_ar_verdict;

/* The wait before the restart after `attempts` restarts that did not bring
 * the side back: 0, then 1 s doubling to TM_AR_MAX_BACKOFF_MS. */
static inline int64_t tm_ar_backoff(int attempts)
{
    if (attempts <= 0) return 0;
    int64_t ms = 1000;
    for (int i = 1; i < attempts && ms < TM_AR_MAX_BACKOFF_MS; i++) ms *= 2;
    return ms < TM_AR_MAX_BACKOFF_MS ? ms : TM_AR_MAX_BACKOFF_MS;
}

/* One look at `now` (monotonic ms): the side is open (`wanted`: attached,
 * its handle there) and rtc-ma says it `running`. */
static inline tm_ar_verdict tm_ar_tick(tm_ar *w, int64_t now, int wanted, int running, int64_t confirm_ms)
{
    tm_ar_verdict v = { 0, 0, 0 };
    if (!wanted) {
        /* Closed on purpose (detached, the call over): a next open begins
         * afresh. */
        w->attempts = 0;
        w->lost_said = 0;
        w->next_try = 0;
        w->restarted_at = 0;
        return v;
    }
    if (running) {
        if (w->attempts > 0 && now - w->restarted_at >= confirm_ms) {
            v.back = 1;
            w->attempts = 0;
            w->lost_said = 0;
            w->next_try = 0;
        }
        return v;
    }
    if (now < w->next_try) return v;
    v.restart = 1;
    if (w->attempts > 0 && !w->lost_said) {
        v.lost = 1;
        w->lost_said = 1;
    }
    w->attempts++;
    w->next_try = now + tm_ar_backoff(w->attempts);
    return v;
}

/* A restart was made at `now`. */
static inline void tm_ar_restarted(tm_ar *w, int64_t now) { w->restarted_at = now; }

#endif
