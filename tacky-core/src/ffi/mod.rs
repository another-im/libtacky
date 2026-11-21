//! The C ABI of this crate: the stream core, the fragment parser, the net
//! subsystem (a socket's connect and a sans-io TLS client) and the keyring (the crate another-xmpp-ffi
//! until 2026-09-29, folded into tacky-core as this module).
//!
//! One crate, one static library, one set of conventions — deliberately not one
//! FFI crate per subsystem. Two Rust staticlibs each carry their own copy of
//! the standard library, and linking both into a single binary (which the
//! Qt client's build does, folding everything into `libtacky.a`) collides.
//! Sharing one crate also means one error slot and one handle convention.
//!
//! # Shape
//!
//! | Subsystem | Module | Prefix | What it is |
//! |---|---|---|---|
//! | stream | `stream` (`net`, or `browser` on Emscripten) | `tacky_stream_` | one connection per handle: connect, open, send, poll, close, the link and the channel bindings, over the element view (include/tacky_core.h) |
//! | xml | `xml` | `tacky_xml_` | XML a stanza carries, text to the element view and back, under the stream reader's bounds (include/tacky_core.h) |
//! | net | [`net`]: `net::socket` (`net`; not in the browser build) and [`net::tls`] (the `net` feature; refuses otherwise) | `tacky_net_socket_`, `tacky_net_tls_` | what a host needs for a protocol of its own: a connected TCP socket by the stream's resolve and dial (one handle per connect on a thread of its own, its one event, DONE, polled as a stream's are, behind the same wake; the socket the host's once polled), and rustls, sans-io, over the stream's `tls_config` for the records over it (`tacky_tls_*` until 2026-10-07) |
//! | text | [`text`] | `tacky_text_` | Unicode NFC and NFKC and the PRECIS check of RFC 8264, for a host whose language has no Unicode tables; no handle, any thread |
//! | keyring | [`keyring`] | `tacky_keyring_` | `tacky-keyring`: the `.keys` file and the sealing primitives, one typed stateless call per method, no handle (one JSON call until 2026-10-08) |
//!
//! Everything crosses as plain C structs: the stream and the fragments as
//! the element view ([`crate::view`]), the keyring as its own structs and
//! arrays (JSON text with base64 inside until 2026-10-08).
//!
//! # The C headers
//!
//! `include/tacky_core.h` is written by hand (the stream, the fragments,
//! the view and the codes they share); `include/tacky_ffi.h` is generated
//! from these doc comments and signatures by cbindgen (`make headers` at
//! the repository root, checked by `make check-headers`), so that header
//! and this documentation cannot disagree.
//!
//! # Errors
//!
//! Every function returns an integer code. `tacky_stream_last_error`,
//! `tacky_net_last_error`, [`net::tls::tacky_net_tls_last_error`] and
//! [`keyring::tacky_keyring_last_error`]
//! give the message of the last failure **on the calling thread**; the slot
//! is shared by all subsystems, so read it before making another call.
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
//! The one thread the host does not drive, a stream's I/O thread, is covered
//! on the other side of the boundary: the stream catches a panic there and
//! reports it as the connection's end (CLOSED `io`, "I/O thread panicked"),
//! so a handle never sits open over a thread that is gone.

use std::cell::RefCell;
use std::ffi::{c_char, c_int};
use std::panic::{AssertUnwindSafe, catch_unwind};

/// The codes, last error, panic guard and clock of tacky_core.h, whose
/// constants are written there by hand.
///
/// cbindgen:ignore
pub mod err;
/// JSON text as a view (`tacky_json_*`), declared in tacky_core.h.
///
/// cbindgen:ignore
pub mod json;
pub mod keyring;
pub mod net;
/// The stream ABI of tacky_core.h (`tacky_stream_*`), declared there.
///
/// cbindgen:ignore
#[cfg(any(feature = "net", all(feature = "browser", target_os = "emscripten")))]
pub mod stream;
/// RFC 4013 SASLprep (`tacky_saslprep`), declared in tacky_core.h.
///
/// cbindgen:ignore
pub mod saslprep;
pub mod text;
/// The fragment API of tacky_core.h (`tacky_xml_*`), declared there.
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

/// [`guarded`] for the constructors, which return a handle: NULL with the
/// reason in the error slot for a refusal (`Err`) or a panic.
pub(crate) fn guarded_ptr<T>(body: impl FnOnce() -> Result<*mut T, String>) -> *mut T {
    let msg = match catch_unwind(AssertUnwindSafe(body)) {
        Ok(Ok(p)) => return p,
        Ok(Err(m)) => m,
        Err(payload) => panic_message(&*payload),
    };
    set_error(msg);
    std::ptr::null_mut()
}

/// The message of the last error raised on this thread, NUL-terminated:
/// what every subsystem's `*_last_error` returns.
///
/// Empty string if no error has occurred. The pointer is valid until the next
/// failing call on the same thread.
pub(crate) fn last_error() -> *const c_char {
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

#[cfg(test)]
mod cov_tests {
    use super::*;
    use std::ffi::CStr;

    fn last_error() -> String {
        // SAFETY: the slot's pointer, read before any other call.
        unsafe { CStr::from_ptr(super::last_error()) }.to_string_lossy().into_owned()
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

    /// A constructor's body is its handle, its refusal or its panic NULL
    /// with the reason in the slot.
    #[test]
    fn a_constructor_that_refuses_or_panics_is_null_with_the_reason() {
        let mut x = 5u8;
        assert_eq!(guarded_ptr(|| Ok(&raw mut x)), &raw mut x);
        assert!(guarded_ptr::<u8>(|| Err("refused".into())).is_null());
        assert_eq!(last_error(), "refused");
        assert!(guarded_ptr::<u8>(|| panic!("deliberate panic in a constructor")).is_null());
        assert_eq!(last_error(), "panic: deliberate panic in a constructor");
    }
}
