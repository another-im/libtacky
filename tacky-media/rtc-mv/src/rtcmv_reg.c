#include "rtcmv_internal.h"

#include <pthread.h>
#include <string.h>

#define RTCMV_REG_MAX 64

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static struct {
    int            track;      /* -1 = free */
    RtcmvSender   *s;
    RtcmvReceiver *r;
} g_reg[RTCMV_REG_MAX];
static int g_init;

static void ensure_init_locked(void)
{
    if (g_init) return;
    for (int i = 0; i < RTCMV_REG_MAX; i++) g_reg[i].track = -1;
    g_init = 1;
}

static int slot_for_locked(int track, int create)
{
    ensure_init_locked();
    int free_i = -1;
    for (int i = 0; i < RTCMV_REG_MAX; i++) {
        if (g_reg[i].track == track) return i;
        if (free_i < 0 && g_reg[i].track == -1) free_i = i;
    }
    if (create && free_i >= 0) {
        g_reg[free_i].track = track;
        g_reg[free_i].s = NULL;
        g_reg[free_i].r = NULL;
        return free_i;
    }
    return -1;
}

static void maybe_release_locked(int i)
{
    if (i >= 0 && !g_reg[i].s && !g_reg[i].r) g_reg[i].track = -1;
}

void rtcmv_reg_set_sender(int track, RtcmvSender *s)
{
    pthread_mutex_lock(&g_lock);
    int i = slot_for_locked(track, s != NULL);
    if (i >= 0) { g_reg[i].s = s; maybe_release_locked(i); }
    pthread_mutex_unlock(&g_lock);
}

void rtcmv_reg_set_receiver(int track, RtcmvReceiver *r)
{
    pthread_mutex_lock(&g_lock);
    int i = slot_for_locked(track, r != NULL);
    if (i >= 0) { g_reg[i].r = r; maybe_release_locked(i); }
    pthread_mutex_unlock(&g_lock);
}

RtcmvSender *rtcmv_reg_sender(int track)
{
    pthread_mutex_lock(&g_lock);
    int i = slot_for_locked(track, 0);
    RtcmvSender *s = i >= 0 ? g_reg[i].s : NULL;
    pthread_mutex_unlock(&g_lock);
    return s;
}

int rtcmv_reg_with_sender(int track, void (*fn)(RtcmvSender *, void *),
                          void *arg)
{
    pthread_mutex_lock(&g_lock);
    int i = slot_for_locked(track, 0);
    RtcmvSender *s = i >= 0 ? g_reg[i].s : NULL;
    if (s) fn(s, arg);
    pthread_mutex_unlock(&g_lock);
    return s ? 0 : -1;
}

RtcmvReceiver *rtcmv_reg_receiver(int track)
{
    pthread_mutex_lock(&g_lock);
    int i = slot_for_locked(track, 0);
    RtcmvReceiver *r = i >= 0 ? g_reg[i].r : NULL;
    pthread_mutex_unlock(&g_lock);
    return r;
}

/* Chained tracks, newest last; libdatachannel's ids only grow, so the
 * oldest is the one dropped when the table is full (its track long gone,
 * or chained once more at worst). */
#define RTCMV_CHAIN_MAX 256
static struct { int track; unsigned what; } g_chain[RTCMV_CHAIN_MAX];
static int g_nchain;

int rtcmv_reg_chain_once(int track, unsigned what)
{
    int first = 1;
    pthread_mutex_lock(&g_lock);
    int i = 0;
    while (i < g_nchain && g_chain[i].track != track) i++;
    if (i == g_nchain) {
        if (g_nchain == RTCMV_CHAIN_MAX) {
            memmove(g_chain, g_chain + 1, sizeof(g_chain[0]) * (RTCMV_CHAIN_MAX - 1));
            g_nchain--;
        }
        i = g_nchain++;
        g_chain[i].track = track;
        g_chain[i].what = 0;
    }
    if (g_chain[i].what & what) first = 0;
    g_chain[i].what |= what;
    pthread_mutex_unlock(&g_lock);
    return first;
}
