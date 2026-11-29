// The unwinder libtackymedia_webrtc.so is linked with, exercised: this probe
// is linked exactly as the library is (the archive's libc++abi, -nostdlib++,
// the same system libraries, so the same _Unwind_* from libgcc_s.so.1) but
// compiled with exceptions, which the library's own code is not. unwind_test.c
// loads it beside the library and throws through it.
//
// Two shapes. tm_unwind_inner: thrown three frames down and caught in this
// object. tm_unwind_through: thrown here, unwound through a frame of the
// calling executable (its callback) and caught here again, so the unwinder
// has to find the FDEs of two objects -- the lookup that went through
// _dl_find_object when the library carried a static libgcc_eh.a.
namespace {

struct Thrown {
    int value;
};

__attribute__((noinline)) void Deep(int depth, int value) {
    if (depth == 0) throw Thrown{value};
    Deep(depth - 1, value);
    asm volatile("");  // not a tail call: every frame stays on the stack
}

}  // namespace

extern "C" __attribute__((visibility("default"))) int tm_unwind_inner(int value) {
    try {
        Deep(3, value);
    } catch (const Thrown& t) {
        return t.value;
    }
    return -1;
}

extern "C" __attribute__((visibility("default"), noinline)) void tm_unwind_throw(int value) {
    throw Thrown{value};
}

extern "C" __attribute__((visibility("default"))) int tm_unwind_through(void (*callback)(void)) {
    try {
        callback();
    } catch (const Thrown& t) {
        return t.value;
    } catch (...) {
        return -2;
    }
    return -1;
}
