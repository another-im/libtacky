//! What every function of tacky_core.h shares: the status codes, the last
//! error, the panic guard and the monotonic clock.
//!
//! The codes are tacky_core.h's `TACKY_STREAM_*`, negative as
//! tacky_crypto.h's are; they are defined there by hand, so this module is
//! kept out of cbindgen's tacky_ffi.h. The last error is the library's one
//! thread-local slot (`tacky_net_tls_last_error` and `tacky_keyring_last_error` read the same), so a
//! stream function and a fragment function fail into the same place as the
//! TLS and keyring ones.
//!
//! A function of the stream ABI is written
//!
//! ```ignore
//! unsafe extern "C" fn tacky_stream_x(s: *mut tacky_stream, ...) -> c_int {
//!     err::guard(|| {
//!         if s.is_null() {
//!             return err::fail(err::TACKY_STREAM_E_ARG, "null handle");
//!         }
//!         ...
//!         err::TACKY_STREAM_OK
//!     })
//! }
//! ```
//!
//! and one returning nothing (a release, a destroy) under `guard_unit`.

use std::ffi::{c_char, c_int};
use std::sync::OnceLock;
use std::time::Instant;

/// Success.
pub const TACKY_STREAM_OK: c_int = 0;
/// A NULL, a view or value the call does not take, not UTF-8.
pub const TACKY_STREAM_E_ARG: c_int = -1;
/// Not in this state.
pub const TACKY_STREAM_E_STATE: c_int = -2;
/// The connection has ended.
pub const TACKY_STREAM_E_CLOSED: c_int = -3;
/// `out_cap` too small; `*out_len` holds the length.
pub const TACKY_STREAM_E_LENGTH: c_int = -4;
/// No such binding here, or not in this build.
pub const TACKY_STREAM_E_UNAVAILABLE: c_int = -5;
/// A Rust panic, caught at the boundary.
pub const TACKY_STREAM_E_PANIC: c_int = -6;

/// Record `msg` in the calling thread's error slot and answer `code`: the
/// one way a stream or fragment function fails.
pub(crate) fn fail(code: c_int, msg: impl AsRef<str>) -> c_int {
    crate::ffi::set_error(msg);
    code
}

/// Run an entry point's body, a panic in it becoming
/// [`TACKY_STREAM_E_PANIC`] with its message in the slot.
pub(crate) fn guard(body: impl FnOnce() -> c_int) -> c_int {
    crate::ffi::guarded(TACKY_STREAM_E_PANIC, body)
}

/// `guard` for the entry points that return nothing.
pub(crate) fn guard_unit(body: impl FnOnce()) {
    crate::ffi::guarded_unit(body)
}

/// Milliseconds on the process's monotonic clock, never 0 (so 0 can mean
/// "never" in a counter), the value `tacky_stream_now_ms` answers. Rust's
/// `Instant` is `CLOCK_MONOTONIC` on Linux and Android, the kernel's
/// monotonic clock elsewhere, and under Emscripten `clock_gettime` over
/// `performance.now()`, so one implementation serves every build.
pub(crate) fn now_ms() -> u64 {
    static START: OnceLock<Instant> = OnceLock::new();
    let start = *START.get_or_init(Instant::now);
    u64::try_from(start.elapsed().as_millis()).unwrap_or(u64::MAX).saturating_add(1)
}

/// Milliseconds on a monotonic clock, for deadlines a change of the wall
/// clock must not move. Only differences mean anything; never 0.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_stream_now_ms() -> u64 {
    std::panic::catch_unwind(now_ms).unwrap_or(1)
}

/// The message of the last failure on the calling thread, NUL-terminated;
/// "" when there has been none. The library's one slot.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_stream_last_error() -> *const c_char {
    crate::ffi::last_error()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_clock_runs_forward_and_is_never_zero() {
        let a = tacky_stream_now_ms();
        std::thread::sleep(std::time::Duration::from_millis(20));
        let b = tacky_stream_now_ms();
        assert!(a >= 1 && b >= a + 15, "{a} {b}");
    }

    #[test]
    fn a_failure_and_a_panic_land_in_the_one_slot() {
        let read = || unsafe { std::ffi::CStr::from_ptr(tacky_stream_last_error()) }.to_string_lossy().into_owned();
        assert_eq!(guard(|| fail(TACKY_STREAM_E_STATE, "not now")), TACKY_STREAM_E_STATE);
        assert_eq!(read(), "not now");
        assert_eq!(unsafe { std::ffi::CStr::from_ptr(crate::ffi::last_error()) }.to_str().unwrap(), "not now");
        assert_eq!(guard(|| panic!("boom")), TACKY_STREAM_E_PANIC);
        assert_eq!(read(), "panic: boom");
        guard_unit(|| panic!("in a destroy"));
        assert_eq!(read(), "panic: in a destroy");
    }
}
