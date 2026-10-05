//! A safe Rust binding over `embed/tacky.h` -- the same three C functions
//! the Qt client links.
//!
//! A host of Tacky's JSON protocol written in Rust links this crate and gets
//! the interpreter in its own process, as the Qt client has it: no daemon to
//! find, spawn and pipe to. The GTK client is the first; the Tauri shell
//! carries the same code in its own crate. None of them reimplements Tacky's
//! methods of business logic; they exchange the frames of the JSON protocol
//! (README.md §4.5) and nothing else.
//!
//! # The threading contract, and what this type does about it
//!
//! `tacky.h` is explicit: the emit callback fires on the **backend thread**,
//! the bytes are not valid after it returns, and the callback must not block
//! or re-enter `tacky_send`/`tacky_destroy`. It can also fire *before*
//! `tacky_create` returns.
//!
//! So [`Tacky::new`] takes an ordinary Rust closure and does three things
//! before it ever reaches C: it boxes the closure so the pointer handed over
//! outlives the call, it copies each frame into a `String` before the closure
//! sees it, and it catches a panic escaping the closure rather than letting it
//! unwind through the C frame, which would be undefined behaviour.
//!
//! The closure runs on the backend thread. Hand the frame to your own loop
//! -- a channel drained on the GLib main context, an `AppHandle::emit` --
//! and return.

#![warn(missing_docs)]

use std::ffi::{c_char, c_void, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;

#[repr(C)]
struct CTacky {
    _opaque: [u8; 0],
}

type EmitFn = unsafe extern "C" fn(ud: *mut c_void, json: *const c_char, len: usize);

extern "C" {
    fn tacky_create(backend_args: *const *const c_char, emit: EmitFn, ud: *mut c_void) -> *mut CTacky;
    fn tacky_send(t: *mut CTacky, json: *const c_char, len: usize);
    fn tacky_destroy(t: *mut CTacky);
}

/// What went wrong before the backend was ever running.
#[derive(Debug)]
pub enum StartError {
    /// An argument held an interior NUL, so it cannot cross as a C string.
    BadArgument(String),
    /// `tacky_create` returned NULL: allocation or thread spawn failed.
    Create,
}

impl std::fmt::Display for StartError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::BadArgument(a) => write!(f, "backend argument holds a NUL byte: {a:?}"),
            Self::Create => f.write_str("tacky_create failed (allocation or thread spawn)"),
        }
    }
}

impl std::error::Error for StartError {}

/// A running backend.
///
/// Dropping it calls `tacky_destroy`, which stops the event loop, joins the
/// backend thread and guarantees no further callbacks. That is why the boxed
/// closure is freed only after the destroy call returns.
pub struct Tacky {
    handle: *mut CTacky,
    /// The boxed sink, kept alive for exactly as long as C holds its pointer.
    sink: *mut Box<dyn Fn(&str) + Send + 'static>,
}

// The C side is explicitly safe to send to and from any thread (`tacky_send`
// queues; create/destroy are driven from one owning thread, which `&mut self`
// and `Drop` already enforce). It is **not** `Sync`: two threads calling
// `send` concurrently is allowed by the header, but nothing here needs it, and
// claiming it would be a promise this type has not been tested to keep.
unsafe impl Send for Tacky {}

impl Tacky {
    /// Start the backend.
    ///
    /// `args` are forwarded to taco's constructor -- the same strings the other
    /// hosts pass, such as `-transient 1`. `sink` receives every frame the
    /// backend emits, **on the backend thread**.
    pub fn new<F>(args: &[&str], sink: F) -> Result<Self, StartError>
    where
        F: Fn(&str) + Send + 'static,
    {
        let boxed: Box<Box<dyn Fn(&str) + Send + 'static>> = Box::new(Box::new(sink));
        let sink = Box::into_raw(boxed);

        let owned: Vec<CString> = match args
            .iter()
            .map(|a| CString::new(*a).map_err(|_| StartError::BadArgument((*a).to_owned())))
            .collect::<Result<_, _>>()
        {
            Ok(v) => v,
            Err(e) => {
                // Nothing has reached C yet, so the box is ours to free.
                drop(unsafe { Box::from_raw(sink) });
                return Err(e);
            }
        };
        let mut argv: Vec<*const c_char> = owned.iter().map(|c| c.as_ptr()).collect();
        argv.push(ptr::null());

        // SAFETY: `argv` is NULL-terminated and outlives the call; `sink` is a
        // live pointer that stays live until `Drop`; `on_emit` matches the
        // header's signature. The callback may fire before this returns, which
        // is fine -- `sink` is already fully initialised.
        let handle = unsafe { tacky_create(argv.as_ptr(), on_emit, sink.cast()) };
        if handle.is_null() {
            drop(unsafe { Box::from_raw(sink) });
            return Err(StartError::Create);
        }
        Ok(Self { handle, sink })
    }

    /// Queue one frame. Safe from any thread; returns as soon as it is queued.
    ///
    /// A frame holding an interior NUL is refused rather than truncated: the C
    /// side takes a pointer and a length, but a NUL inside JSON is not
    /// something Tacky could parse anyway.
    pub fn send(&self, frame: &str) -> bool {
        if frame.as_bytes().contains(&0) {
            return false;
        }
        // SAFETY: the bytes are copied by the callee, and the handle is live
        // for as long as `self` is.
        unsafe { tacky_send(self.handle, frame.as_ptr().cast(), frame.len()) };
        true
    }
}

impl Drop for Tacky {
    fn drop(&mut self) {
        // SAFETY: destroy joins the backend thread, so no callback can be in
        // flight afterwards and the sink is ours to free again.
        unsafe {
            tacky_destroy(self.handle);
            drop(Box::from_raw(self.sink));
        }
    }
}

impl std::fmt::Debug for Tacky {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Tacky").finish_non_exhaustive()
    }
}

/// The C callback. Copies, then calls the boxed closure, catching any panic.
unsafe extern "C" fn on_emit(ud: *mut c_void, json: *const c_char, len: usize) {
    if ud.is_null() || json.is_null() {
        return;
    }
    // SAFETY: `ud` is the pointer handed to `tacky_create`, still live because
    // `Drop` frees it only after `tacky_destroy` has joined this thread.
    let sink = unsafe { &*(ud as *const Box<dyn Fn(&str) + Send + 'static>) };
    // SAFETY: the header guarantees `len` readable bytes for the duration of
    // the call; the copy ends before it returns.
    let bytes = unsafe { std::slice::from_raw_parts(json.cast::<u8>(), len) };
    let Ok(text) = std::str::from_utf8(bytes) else {
        // The header says UTF-8. Anything else is a backend bug, and decoding
        // it lossily would put an invented frame into the UI.
        return;
    };
    let owned = text.to_owned();
    // Unwinding through a C frame is undefined behaviour, so a panicking sink
    // is swallowed here rather than taking the process down from inside Tcl.
    let _ = catch_unwind(AssertUnwindSafe(|| sink(&owned)));
}
