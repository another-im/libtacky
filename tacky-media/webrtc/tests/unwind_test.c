/* A C++ exception unwound across the objects of a process that has loaded
 * libtackymedia_webrtc.so: argv[1] the library, argv[2] unwind_probe (linked
 * as the library is, tests/unwind_probe.cc). The library is opened and asked
 * its ABI version first, so a library that does not load (a symbol version
 * the C library lacks) fails here; then the probe throws within itself and
 * through this file's callback, on the main thread and on a second one.
 * Compiled with -fexceptions so the callback's frame has the unwind table a
 * C frame needs to be unwound through. Exits 1 on the first failure. */
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>

static void (*probe_throw)(int);
static int (*probe_inner)(int);
static int (*probe_through)(void (*)(void));

static __attribute__((noinline)) void callback(void) {
    probe_throw(7);
    puts("FAIL: tm_unwind_throw returned");
}

static int run(const char *where) {
    int inner = probe_inner(42), through = probe_through(callback);
    printf("%s: %s: thrown and caught in the probe (%d)\n", inner == 42 ? "ok" : "FAIL", where, inner);
    printf("%s: %s: thrown through this executable's frame (%d)\n", through == 7 ? "ok" : "FAIL", where, through);
    return inner == 42 && through == 7 ? 0 : 1;
}

static void *thread_main(void *arg) {
    (void)arg;
    return (void *)(intptr_t)run("second thread");
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: unwind_test LIBTACKYMEDIA_WEBRTC UNWIND_PROBE\n");
        return 2;
    }
    void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
        printf("FAIL: %s\n", dlerror());
        return 1;
    }
    uint32_t (*abi)(void) = (uint32_t (*)(void))dlsym(lib, "tacky_media_abi_version");
    if (!abi) {
        printf("FAIL: no tacky_media_abi_version\n");
        return 1;
    }
    uint32_t v = abi();
    printf("ok: %s loaded, ABI %u.%u\n", argv[1], v >> 16, v & 0xffff);
    void *probe = dlopen(argv[2], RTLD_NOW | RTLD_LOCAL);
    if (!probe) {
        printf("FAIL: %s\n", dlerror());
        return 1;
    }
    probe_throw = (void (*)(int))dlsym(probe, "tm_unwind_throw");
    probe_inner = (int (*)(int))dlsym(probe, "tm_unwind_inner");
    probe_through = (int (*)(void (*)(void)))dlsym(probe, "tm_unwind_through");
    if (!probe_throw || !probe_inner || !probe_through) {
        printf("FAIL: the probe lacks tm_unwind_*\n");
        return 1;
    }
    if (run("main thread")) return 1;
    pthread_t t;
    void *rc;
    if (pthread_create(&t, NULL, thread_main, NULL) || pthread_join(t, &rc)) return 1;
    return rc ? 1 : 0;
}
