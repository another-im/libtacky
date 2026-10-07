//! The C ABI of the workspace: tacky-core, tacky-keyring and tacky-xmpp
//! (the crate another-xmpp-ffi until 2026-09-29, folded into tacky-core
//! as this module).
//!
//! One crate, one static library, one set of conventions — deliberately not one
//! FFI crate per subsystem. Two Rust staticlibs each carry their own copy of
//! the standard library, and linking both into a single binary (which the
//! Qt client's build does, folding everything into `libtacky.a`) collides.
//! Sharing one crate also means one error slot, one handle convention and one
//! header.
//!
//! # Shape
//!
//! Each subsystem exposes handle lifecycle functions plus a single
//! JSON-dispatched `*_call`:
//!
//! | Subsystem | Module | Prefix | Backing crate |
//! |---|---|---|---|
//! | keyring | [`keyring`] | `tacky_keyring_` | `tacky-keyring`: the `.keys` file and the sealing primitives, one stateless JSON call, no handle |
//! | xml | `session` (`net` or `browser`) | `axs_` | `tacky-xmpp`'s reader and minidom: XML text to the tree and back |
//! | tls | [`tls`] (the `net` feature; refuses otherwise) | `tacky_tls_` | rustls, sans-io, over `tacky-xmpp`'s `tls_config`: TLS for a host that owns its socket and runs its own HTTP over it |
//! | core | `tackycore` (`net` or `browser`) | `tacky_core_` | `tacky-core`: two calls (`call`, `poll`) over frames, for every account and backend |
//!
//! The core's XMPP accounts have two drivers beneath them. A desktop build
//! takes `net`, whose driver owns a thread per dial; a wasm build takes
//! `browser` instead, whose driver is woken by a page's WebSocket and timer
//! callbacks. Both still link as one static library, for the reason directly
//! below.
//!
//! # Why JSON and not a struct ABI
//!
//! The first host was Tcl, whose values are strings anyway; the next, a
//! browser. Both already parse JSON. A struct ABI would need every argument
//! shape laid out as `#[repr(C)]`, with ownership rules for every string
//! inside it, and a host would still have to convert it to its own values.
//! Byte fields are base64 strings (§9), and this crate only moves bytes.
//!
//! The session has no byte path at all: the Rust side owns the socket, TLS
//! and the XML stream, and stanzas cross the core's frames as JSON trees in
//! the node shape [`session`] describes. Nothing on that path is binary.
//!
//! # The C header
//!
//! `include/tacky_ffi.h` is generated from these doc comments and
//! signatures by cbindgen (`make headers` at the repository root, checked by
//! `make check-headers`), so the header and this documentation cannot
//! disagree. Numbered design rules cited in comments (`§4.1`, ...) are
//! restated on the front page of `tacky_xmpp`.
//!
//! # Errors
//!
//! Every function returns an integer code. [`axs_last_error`] gives the message
//! for the last failure **on the calling thread**; the slot is shared by all
//! subsystems, so read it before making another call.
//!
//! # Panics
//!
//! None cross the boundary. Every `extern "C"` function runs its body under
//! [`std::panic::catch_unwind`]: a panic anywhere below -- a bug in this crate
//! or the ones under it, an overflow in a debug build -- is caught, its
//! message goes into the error slot, and the call returns the subsystem's
//! `*_E_PANIC` code (or nothing, for the `*_free` and destroy functions). A
//! panic reaching an `extern "C"` frame is otherwise an abort of the host
//! process (Rust 1.81 and later), with no code and no message: the Qt client
//! or `tackyd` simply gone. The profiles keep `panic = "unwind"` so that this
//! catch has something to catch; the wasm worker builds with `-C
//! panic=abort`, where `catch_unwind` compiles and never fires, which is the
//! right thing on a target with one thread and no unwinder. What state the
//! handle is in after a caught panic is whatever the panicking code left
//! behind: a lock it held is poisoned and recovered on the next call, a
//! half-built result is dropped. Callers may go on using the handle.
//!
//! The one thread the host does not drive, the session's transport thread,
//! is covered on the other side of the boundary: the session crate catches a
//! panic there and reports it like any transport failure (a `conn_error` or
//! `disconnected` event whose reason starts "transport thread panicked"),
//! so a session never sits at `connected` with a thread that is gone.

use std::cell::RefCell;
use std::ffi::{c_char, c_int};
use std::panic::{AssertUnwindSafe, catch_unwind};

#[cfg(any(feature = "net", feature = "browser"))]
pub mod session;
/// The core's C ABI, `tacky_core_*`; its header is the hand-written
/// `include/tacky_core.h`, so the generated one leaves this module out.
///
/// cbindgen:ignore
#[cfg(any(feature = "net", feature = "browser"))]
pub mod tackycore;
/// The codes, last error, panic guard and clock of tacky_stream.h, whose
/// constants are written there by hand.
///
/// cbindgen:ignore
pub mod err;
pub mod keyring;
/// The stream ABI of tacky_stream.h (`tacky_stream_*`), declared there.
///
/// cbindgen:ignore
#[cfg(any(feature = "net", all(feature = "browser", target_os = "emscripten")))]
pub mod stream;
pub mod tls;
/// The fragment API of tacky_stream.h (`tacky_xml_*`), declared there.
///
/// cbindgen:ignore
pub mod xml;

thread_local! {
    static LAST_ERROR: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

/// Record a message in this thread's error slot, NUL-terminated.
pub(crate) fn set_error(msg: impl AsRef<str>) {
    LAST_ERROR.with(|e| {
        let mut e = e.borrow_mut();
        e.clear();
        e.extend_from_slice(msg.as_ref().as_bytes());
        e.push(0);
    });
}

/// The message of a caught panic, for the error slot.
pub(crate) fn panic_message(payload: &(dyn std::any::Any + Send)) -> String {
    let msg = payload
        .downcast_ref::<&str>()
        .map(|s| (*s).to_owned())
        .or_else(|| payload.downcast_ref::<String>().cloned())
        .unwrap_or_else(|| "non-string panic payload".to_owned());
    format!("panic: {msg}")
}

/// Run one entry point's body, turning a panic into `code` and a message.
///
/// Every `extern "C"` function that returns a code is written as
/// `guarded(X_E_PANIC, || { ... })`. `AssertUnwindSafe` because the bodies
/// capture raw pointers the caller owns; the crate makes no claim about the
/// state behind a handle after a panic beyond "still a valid handle".
pub(crate) fn guarded(code: c_int, body: impl FnOnce() -> c_int) -> c_int {
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(rc) => rc,
        Err(payload) => {
            set_error(panic_message(&*payload));
            code
        }
    }
}

/// [`guarded`] for the functions that return nothing: the panic is recorded
/// in the error slot and otherwise swallowed, since a free or a destroy has
/// no code to return.
pub(crate) fn guarded_unit(body: impl FnOnce()) {
    if let Err(payload) = catch_unwind(AssertUnwindSafe(body)) {
        set_error(panic_message(&*payload));
    }
}

/// The message of the last error raised on this thread, NUL-terminated.
///
/// Empty string if no error has occurred. The pointer is valid until the next
/// failing call on the same thread, and is shared by every subsystem in this
/// crate.
#[unsafe(no_mangle)]
pub extern "C" fn axs_last_error() -> *const c_char {
    // The one function with nothing to return a code through. The slot's
    // `with` can only fail while the thread is being torn down; an empty
    // string is the documented "no error" answer for that case too.
    static EMPTY: &[u8] = b"\0";
    catch_unwind(|| {
        LAST_ERROR.with(|e| {
            let mut e = e.borrow_mut();
            if e.is_empty() {
                e.push(0);
            }
            e.as_ptr().cast::<c_char>()
        })
    })
    .unwrap_or(EMPTY.as_ptr().cast())
}

/// Success. Shared by every subsystem; failure codes are per-subsystem.
pub const AXS_OK: c_int = 0;

#[cfg(test)]
mod cov_tests {
    use super::*;
    use std::ffi::CStr;

    fn last_error() -> String {
        // SAFETY: the slot's pointer, read before any other call.
        unsafe { CStr::from_ptr(axs_last_error()) }.to_string_lossy().into_owned()
    }

    /// A thread that has never failed reads the documented "no error": an
    /// empty string, not a dangling or null pointer.
    #[test]
    fn a_fresh_thread_reads_an_empty_error() {
        let s = std::thread::spawn(last_error).join().unwrap();
        assert_eq!(s, "");
    }

    /// A panic in a function with nothing to return (a free, a destroy) is
    /// swallowed at the boundary and its message left in the slot.
    #[test]
    fn a_panic_in_a_unit_entry_point_is_caught_and_recorded() {
        guarded_unit(|| panic!("deliberate panic in a destroy"));
        assert_eq!(last_error(), "panic: deliberate panic in a destroy");
        // A payload that is not a string still leaves a message.
        assert_eq!(guarded(9, || std::panic::panic_any(42u8)), 9);
        assert_eq!(last_error(), "panic: non-string panic payload");
    }

    /// One entry point's body, run once to its code and once to a panic:
    /// the same boundary answers both.
    #[test]
    fn a_body_that_returns_is_its_code_and_one_that_panics_is_the_panic_code() {
        fn entry(fail: bool) -> c_int {
            guarded(7, || {
                assert!(!fail, "deliberate panic in an entry point");
                0
            })
        }
        assert_eq!(entry(false), 0);
        assert_eq!(entry(true), 7);
        assert_eq!(last_error(), "panic: deliberate panic in an entry point");
    }
}
