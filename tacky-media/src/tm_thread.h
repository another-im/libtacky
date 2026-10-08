/* tm_thread.h -- the pthreads tacky-media's shared code uses (src/common.c
 * and common.h, the event queue both implementations link): <pthread.h>
 * everywhere but _WIN32, where clang-cl over the MSVC runtime has none.
 * There the same names are mapped onto the Win32 primitives, only as far as
 * the callers go: SRWLOCK for the mutex (non-recursive, statically
 * initialisable, needs no destroy), CONDITION_VARIABLE with
 * SleepConditionVariableSRW for the condition, _beginthreadex and
 * WaitForSingleObject for the thread, GetCurrentThreadId for its identity.
 *
 * A timed wait takes an absolute CLOCK_MONOTONIC deadline, as POSIX does with
 * pthread_condattr_setclock; the callers compute that deadline with
 * clock_gettime(CLOCK_MONOTONIC), which the MSVC CRT does not have either,
 * so this header supplies clock_gettime as well, CLOCK_MONOTONIC over
 * QueryPerformanceCounter (and CLOCK_REALTIME over the system time), and
 * the wait turns the deadline into milliseconds left on that same counter.
 * Internal, not installed; usable from C and C++. */

#ifndef TACKY_MEDIA_TM_THREAD_H
#define TACKY_MEDIA_TM_THREAD_H

#ifndef _WIN32
#include <pthread.h>
#else

#include <windows.h>
#include <errno.h>
#include <process.h>
#include <stdint.h>
#include <stdlib.h>
#include <time.h>

#ifndef ETIMEDOUT
#define ETIMEDOUT 138
#endif

typedef SRWLOCK            pthread_mutex_t;
typedef CONDITION_VARIABLE pthread_cond_t;
typedef int                pthread_mutexattr_t;
typedef int                pthread_condattr_t;
typedef int                pthread_attr_t;
typedef int                clockid_t;
/* The thread: its id (pthread_self, pthread_equal) and its handle, which
 * pthread_join waits on and closes. */
typedef struct {
    DWORD  id;
    HANDLE handle;
} pthread_t;

#define PTHREAD_MUTEX_INITIALIZER SRWLOCK_INIT

#ifndef CLOCK_REALTIME
#define CLOCK_REALTIME  0
#endif
#ifndef CLOCK_MONOTONIC
#define CLOCK_MONOTONIC 1
#endif

static __inline int tm_clock_gettime(clockid_t clk, struct timespec *ts)
{
    if (clk == CLOCK_MONOTONIC) {
        LARGE_INTEGER f, c;
        QueryPerformanceFrequency(&f);
        QueryPerformanceCounter(&c);
        ts->tv_sec = (time_t)(c.QuadPart / f.QuadPart);
        ts->tv_nsec = (long)((c.QuadPart % f.QuadPart) * 1000000000LL / f.QuadPart);
    } else {
        /* 100 ns ticks since 1601-01-01 to the Unix epoch. */
        FILETIME ft;
        GetSystemTimePreciseAsFileTime(&ft);
        uint64_t t = ((uint64_t)ft.dwHighDateTime << 32 | ft.dwLowDateTime) - 116444736000000000ULL;
        ts->tv_sec = (time_t)(t / 10000000ULL);
        ts->tv_nsec = (long)(t % 10000000ULL) * 100;
    }
    return 0;
}
#define clock_gettime tm_clock_gettime

static __inline int pthread_mutex_init(pthread_mutex_t *m, const pthread_mutexattr_t *a)
{
    (void)a;
    InitializeSRWLock(m);
    return 0;
}
static __inline int pthread_mutex_lock(pthread_mutex_t *m)    { AcquireSRWLockExclusive(m); return 0; }
static __inline int pthread_mutex_unlock(pthread_mutex_t *m)  { ReleaseSRWLockExclusive(m); return 0; }
static __inline int pthread_mutex_destroy(pthread_mutex_t *m) { (void)m; return 0; }

static __inline int pthread_condattr_init(pthread_condattr_t *a)    { *a = CLOCK_REALTIME; return 0; }
static __inline int pthread_condattr_destroy(pthread_condattr_t *a) { (void)a; return 0; }
static __inline int pthread_condattr_setclock(pthread_condattr_t *a, clockid_t c) { *a = c; return 0; }

/* Every timed wait here is on CLOCK_MONOTONIC (common.c sets it on the only
 * condition that is waited on with a deadline), so the attribute is not
 * kept: the deadline is read against tm_clock_gettime(CLOCK_MONOTONIC). */
static __inline int pthread_cond_init(pthread_cond_t *c, const pthread_condattr_t *a)
{
    (void)a;
    InitializeConditionVariable(c);
    return 0;
}
static __inline int pthread_cond_destroy(pthread_cond_t *c) { (void)c; return 0; }
static __inline int pthread_cond_signal(pthread_cond_t *c)  { WakeConditionVariable(c); return 0; }
static __inline int pthread_cond_wait(pthread_cond_t *c, pthread_mutex_t *m)
{
    return SleepConditionVariableSRW(c, m, INFINITE, 0) ? 0 : EINVAL;
}
static __inline int pthread_cond_timedwait(pthread_cond_t *c, pthread_mutex_t *m,
                                           const struct timespec *dl)
{
    struct timespec now;
    tm_clock_gettime(CLOCK_MONOTONIC, &now);
    int64_t ns = (int64_t)(dl->tv_sec - now.tv_sec) * 1000000000LL + (dl->tv_nsec - now.tv_nsec);
    if (ns <= 0) return ETIMEDOUT;
    /* Rounded up, so a wake-up never comes before the deadline; capped
     * below INFINITE. */
    int64_t ms = (ns + 999999) / 1000000;
    if (ms >= (int64_t)INFINITE) ms = (int64_t)INFINITE - 1;
    if (SleepConditionVariableSRW(c, m, (DWORD)ms, 0)) return 0;
    return GetLastError() == ERROR_TIMEOUT ? ETIMEDOUT : EINVAL;
}

typedef struct {
    void *(*fn)(void *);
    void *arg;
} tm_thread_start;

static __inline unsigned __stdcall tm_thread_main(void *p)
{
    tm_thread_start s = *(tm_thread_start *)p;
    free(p);
    s.fn(s.arg);
    return 0;
}

static __inline int pthread_create(pthread_t *t, const pthread_attr_t *a,
                                   void *(*fn)(void *), void *arg)
{
    (void)a;
    tm_thread_start *s = (tm_thread_start *)malloc(sizeof(*s));
    if (!s) return EAGAIN;
    s->fn = fn;
    s->arg = arg;
    unsigned id;
    uintptr_t h = _beginthreadex(NULL, 0, tm_thread_main, s, 0, &id);
    if (!h) { free(s); return EAGAIN; }
    t->handle = (HANDLE)h;
    t->id = id;
    return 0;
}
static __inline int pthread_join(pthread_t t, void **ret)
{
    if (ret) *ret = NULL;
    if (WaitForSingleObject(t.handle, INFINITE) != WAIT_OBJECT_0) return EINVAL;
    CloseHandle(t.handle);
    return 0;
}
static __inline pthread_t pthread_self(void)
{
    pthread_t t;
    t.id = GetCurrentThreadId();
    t.handle = NULL;
    return t;
}
static __inline int pthread_equal(pthread_t a, pthread_t b) { return a.id == b.id; }

#endif /* _WIN32 */
#endif /* TACKY_MEDIA_TM_THREAD_H */
