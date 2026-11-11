//! The page's WebSocket, its XMLHttpRequest and its timers, as the three
//! types the browser's stream needs (the bindings of the Rust session's
//! browser driver until 2026-10-07).
//!
//! Emscripten's C API rather than `web-sys`, because this crate is built for
//! `wasm32-unknown-emscripten` and linked into a wasm module beside the host's
//! own C (its interpreter, SQLite) -- there is no `wasm-bindgen` in that picture, and introducing one
//! would mean a second, incompatible toolchain for one socket.
//!
//! Every callback lands in one of the `on_*` functions of the parent module,
//! which posts to the stream's mailbox and does nothing else.
//!
//! Link with `-lwebsocket.js`, which is where the JavaScript half lives.

use std::ffi::{CString, c_char, c_int, c_void};
use std::time::Instant;

/// The clock the stream's deadlines are read on (`performance.now()`
/// under Emscripten's `clock_gettime`).
pub(super) fn now() -> Instant {
    Instant::now()
}

#[allow(non_camel_case_types)]
pub(crate) type Handle = c_int;
#[allow(non_camel_case_types)]
pub(crate) type Result_ = c_int;

/// `EM_CALLBACK_THREAD_CONTEXT_CALLING_THREAD` from `emscripten/html5.h`.
/// Deliver on the thread that registered, which is the only one there is.
pub(crate) const CALLING_THREAD: *mut c_void = 0x2 as *mut c_void;

const SUCCESS: Result_ = 0;

#[repr(C)]
pub(crate) struct CreateAttributes {
    pub(crate) url: *const c_char,
    pub(crate) protocols: *const c_char,
    pub(crate) create_on_main_thread: bool,
}

#[repr(C)]
pub(crate) struct OpenEvent {
    pub(crate) socket: Handle,
}

#[repr(C)]
pub(crate) struct MessageEvent {
    pub(crate) socket: Handle,
    pub(crate) data: *mut u8,
    pub(crate) num_bytes: u32,
    pub(crate) is_text: bool,
}

#[repr(C)]
pub(crate) struct ErrorEvent {
    pub(crate) socket: Handle,
}

#[repr(C)]
pub(crate) struct CloseEvent {
    pub(crate) socket: Handle,
    pub(crate) was_clean: bool,
    pub(crate) code: u16,
    /// The spec caps a close reason at 123 characters, so 512 bytes of UTF-8
    /// is always enough. Fixed size because the C struct says so.
    pub(crate) reason: [u8; 512],
}

unsafe extern "C" {
    fn emscripten_websocket_is_supported() -> bool;
    pub(crate) fn emscripten_websocket_new(attrs: *const CreateAttributes) -> Handle;
    fn emscripten_websocket_send_utf8_text(socket: Handle, text: *const c_char) -> Result_;
    fn emscripten_websocket_close(socket: Handle, code: u16, reason: *const c_char) -> Result_;
    fn emscripten_websocket_delete(socket: Handle) -> Result_;
    fn emscripten_websocket_get_buffered_amount(socket: Handle, amount: *mut usize) -> Result_;
    pub(crate) fn emscripten_websocket_set_onopen_callback_on_thread(
        socket: Handle,
        ud: *mut c_void,
        cb: extern "C" fn(c_int, *const OpenEvent, *mut c_void) -> bool,
        thread: *mut c_void,
    ) -> Result_;
    pub(crate) fn emscripten_websocket_set_onmessage_callback_on_thread(
        socket: Handle,
        ud: *mut c_void,
        cb: extern "C" fn(c_int, *const MessageEvent, *mut c_void) -> bool,
        thread: *mut c_void,
    ) -> Result_;
    pub(crate) fn emscripten_websocket_set_onerror_callback_on_thread(
        socket: Handle,
        ud: *mut c_void,
        cb: extern "C" fn(c_int, *const ErrorEvent, *mut c_void) -> bool,
        thread: *mut c_void,
    ) -> Result_;
    pub(crate) fn emscripten_websocket_set_onclose_callback_on_thread(
        socket: Handle,
        ud: *mut c_void,
        cb: extern "C" fn(c_int, *const CloseEvent, *mut c_void) -> bool,
        thread: *mut c_void,
    ) -> Result_;

    fn emscripten_set_timeout(cb: extern "C" fn(*mut c_void), ms: f64, ud: *mut c_void) -> c_int;
    fn emscripten_clear_timeout(id: c_int);

    // library_wget.js, part of every non-minimal runtime: an XMLHttpRequest,
    // which a worker has, under the page's origin and the browser's TLS.
    fn emscripten_async_wget2_data(
        url: *const c_char,
        requesttype: *const c_char,
        param: *const c_char,
        arg: *mut c_void,
        free: bool,
        onload: extern "C" fn(c_int, *mut c_void, *mut c_void, u32),
        onerror: extern "C" fn(c_int, *mut c_void, c_int, *const c_char),
        onprogress: Option<extern "C" fn(c_int, *mut c_void, c_int, c_int)>,
    ) -> c_int;
    fn emscripten_async_wget2_abort(handle: c_int);
}

/// One GET the browser makes for us: the XEP-0156 host-meta document.
/// Dropping it aborts the request, which is what keeps a callback from
/// arriving for a stream that is gone.
#[derive(Debug)]
pub(super) struct Fetch {
    handle: c_int,
}

impl Fetch {
    /// Start a GET of `url`; the body, or the failure, comes to
    /// `super::on_fetched` with `ud` and this fetch's handle.
    pub(super) fn get(url: &str, ud: *mut c_void) -> Result<Self, SocketError> {
        let url = CString::new(url).map_err(|_| SocketError("the URL contains a NUL byte".into()))?;
        let get = CString::new("GET").unwrap_or_else(|_| unreachable!());
        let none = CString::new("").unwrap_or_else(|_| unreachable!());
        // SAFETY: the strings outlive the call (the JS side copies them) and
        // the callbacks have the C signatures above; `free` has the runtime
        // release the body after `onload` returns, which copies it out.
        let handle = unsafe {
            emscripten_async_wget2_data(
                url.as_ptr(),
                get.as_ptr(),
                none.as_ptr(),
                ud,
                true,
                trampoline_fetched,
                trampoline_fetch_failed,
                None,
            )
        };
        Ok(Self { handle })
    }

    /// Whether a callback is about this fetch.
    pub(super) fn is(&self, handle: c_int) -> bool {
        self.handle == handle
    }
}

impl Drop for Fetch {
    fn drop(&mut self) {
        // SAFETY: a handle from `emscripten_async_wget2_data`; aborting one
        // that has finished is defined and does nothing.
        unsafe { emscripten_async_wget2_abort(self.handle) };
    }
}

extern "C" fn trampoline_fetched(handle: c_int, ud: *mut c_void, buf: *mut c_void, size: u32) {
    let body = if buf.is_null() {
        Vec::new()
    } else {
        // SAFETY: the runtime passes a buffer readable for `size` bytes,
        // alive for the duration of the call.
        unsafe { core::slice::from_raw_parts(buf as *const u8, size as usize) }.to_vec()
    };
    super::on_fetched(ud, handle, Ok(body));
}

extern "C" fn trampoline_fetch_failed(handle: c_int, ud: *mut c_void, status: c_int, _text: *const c_char) {
    super::on_fetched(ud, handle, Err(status));
}

/// What went wrong with a socket, as something a host can be shown.
#[derive(Debug)]
pub(super) struct SocketError(String);

impl core::fmt::Display for SocketError {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str(&self.0)
    }
}

/// A WebSocket owned by the page.
#[derive(Debug)]
pub(super) struct Socket {
    handle: Handle,
}

impl Socket {
    /// Open a connection. Returns as soon as the browser has accepted the URL;
    /// `on_open` says when it is usable.
    pub(super) fn open(url: &str) -> Result<Self, SocketError> {
        // SAFETY: no arguments.
        if !unsafe { emscripten_websocket_is_supported() } {
            return Err(SocketError("this browser has no WebSocket".into()));
        }
        let url = CString::new(url)
            .map_err(|_| SocketError("the URL contains a NUL byte".into()))?;
        // RFC 7395 §3.3: the subprotocol is named, and a server that speaks
        // XMPP over WebSocket will refuse a connection that does not ask for
        // it. Asking is not optional.
        let protocols = CString::new("xmpp").unwrap_or_else(|_| unreachable!());
        let attrs = CreateAttributes {
            url: url.as_ptr(),
            protocols: protocols.as_ptr(),
            // The socket is used only from the thread that made it, and that
            // thread yields to the browser between every event.
            create_on_main_thread: false,
        };
        // SAFETY: `attrs` is read during the call and its strings outlive it.
        let handle = unsafe { emscripten_websocket_new(&attrs) };
        if handle <= 0 {
            return Err(SocketError(format!(
                "the browser refused to open the socket (code {handle})"
            )));
        }
        Ok(Self { handle })
    }

    /// Register the four callbacks, all carrying `ud`.
    pub(super) fn on_events(&self, ud: *mut c_void) {
        // SAFETY: a live handle, and callbacks with the C signatures above.
        unsafe {
            emscripten_websocket_set_onopen_callback_on_thread(
                self.handle,
                ud,
                trampoline_open,
                CALLING_THREAD,
            );
            emscripten_websocket_set_onmessage_callback_on_thread(
                self.handle,
                ud,
                trampoline_message,
                CALLING_THREAD,
            );
            emscripten_websocket_set_onerror_callback_on_thread(
                self.handle,
                ud,
                trampoline_error,
                CALLING_THREAD,
            );
            emscripten_websocket_set_onclose_callback_on_thread(
                self.handle,
                ud,
                trampoline_close,
                CALLING_THREAD,
            );
        }
    }

    /// Send one frame.
    ///
    /// Text, not binary: RFC 7395 §3.4 says an XMPP subprotocol frame is a
    /// text frame, and a server is entitled to close the stream over a binary
    /// one.
    pub(super) fn send_text(&self, bytes: &[u8]) -> Result<(), SocketError> {
        let text = CString::new(bytes)
            .map_err(|_| SocketError("a stanza contained a NUL byte".into()))?;
        // SAFETY: a live handle and a NUL-terminated string.
        let rc = unsafe { emscripten_websocket_send_utf8_text(self.handle, text.as_ptr()) };
        if rc != SUCCESS {
            return Err(SocketError(format!("the socket refused a frame ({rc})")));
        }
        Ok(())
    }

    /// Which socket this is, so a callback can tell whether it is still the
    /// live one. The browser will deliver a `close` for a socket abandoned two
    /// reconnects ago, and that event must not be mistaken for this one's.
    pub(super) fn is(&self, handle: c_int) -> bool {
        self.handle == handle
    }

    /// The browser's handle, for a failure the stream reports as this
    /// socket's.
    pub(super) fn handle(&self) -> c_int {
        self.handle
    }

    /// What the browser holds that it has not put on the wire yet
    /// (`bufferedAmount`); 0 when it will not say.
    pub(super) fn buffered_amount(&self) -> u64 {
        let mut n = 0usize;
        // SAFETY: a live handle and a writable count.
        let rc = unsafe { emscripten_websocket_get_buffered_amount(self.handle, &mut n) };
        if rc == SUCCESS { n as u64 } else { 0 }
    }
}

impl Drop for Socket {
    /// Close and release. 1000 is the WebSocket code for a normal close.
    ///
    /// On drop rather than by an explicit call, so that no path can leave
    /// the browser holding this socket's callbacks -- which carry a pointer
    /// to the stream's mailbox -- after the stream is gone (the Rust
    /// session's browser driver, until 2026-10-07, once freed its runner on
    /// destroy and left `onmessage` pointing at it). The delete is what
    /// unregisters them.
    fn drop(&mut self) {
        // SAFETY: a live handle; both calls tolerate a socket that is already
        // closing, which is exactly the case this has to survive.
        unsafe {
            emscripten_websocket_close(self.handle, 1000, core::ptr::null());
            emscripten_websocket_delete(self.handle);
        }
    }
}

extern "C" fn trampoline_open(_ty: c_int, ev: *const OpenEvent, ud: *mut c_void) -> bool {
    if ev.is_null() {
        return true;
    }
    // SAFETY: the browser passes a live event for the duration of the call.
    super::on_open(ud, unsafe { &*ev }.socket);
    true
}

extern "C" fn trampoline_message(_ty: c_int, ev: *const MessageEvent, ud: *mut c_void) -> bool {
    if ev.is_null() {
        return true;
    }
    // SAFETY: the browser passes a live event for the duration of the call.
    let ev = unsafe { &*ev };
    if ev.data.is_null() || ev.num_bytes == 0 {
        return true;
    }
    let mut len = ev.num_bytes as usize;
    // A text frame arrives NUL-terminated, and the count includes the NUL.
    // Feeding that byte to the XML parser would be a parse error at the end of
    // every single stanza.
    if ev.is_text && len > 0 {
        len -= 1;
    }
    // SAFETY: `data` is readable for `num_bytes`.
    let bytes = unsafe { core::slice::from_raw_parts(ev.data, len) };
    super::on_message(ud, ev.socket, bytes);
    true
}

extern "C" fn trampoline_error(_ty: c_int, ev: *const ErrorEvent, ud: *mut c_void) -> bool {
    if ev.is_null() {
        return true;
    }
    // A WebSocket error event carries no detail, by design: the browser
    // deliberately does not say why, so that a page cannot use it to probe the
    // network. There is nothing more informative to report.
    // SAFETY: the browser passes a live event for the duration of the call.
    super::on_error(ud, unsafe { &*ev }.socket);
    true
}

extern "C" fn trampoline_close(_ty: c_int, ev: *const CloseEvent, ud: *mut c_void) -> bool {
    if ev.is_null() {
        return true;
    }
    // SAFETY: the browser passes a live event for the duration of the call.
    let ev = unsafe { &*ev };
    let text = ev.reason.split(|b| *b == 0).next().unwrap_or(&[]);
    let reason = if text.is_empty() {
        format!("the server closed the connection ({})", ev.code)
    } else {
        format!(
            "the server closed the connection: {} ({})",
            String::from_utf8_lossy(text),
            ev.code
        )
    };
    super::on_closed(ud, ev.socket, reason);
    true
}

/// What a scheduled callback needs: whom to tell.
struct TimerData {
    mailbox: *mut c_void,
}

/// A `setTimeout` that cancels itself when dropped.
///
/// Dropping is the only cancellation there is: a fired timer that finds a
/// newer generation does nothing, but a *cancelled* one must not keep its
/// allocation alive, and `Drop` is the one place that cannot be forgotten.
#[derive(Debug)]
pub(super) struct Timer {
    id: c_int,
    data: *mut TimerData,
}

impl Timer {
    pub(super) fn after(ms: f64, mailbox: *mut c_void) -> Self {
        let data = Box::into_raw(Box::new(TimerData { mailbox }));
        // SAFETY: `data` outlives the timer -- it is freed only in `Drop`,
        // which also cancels the callback.
        let id = unsafe { emscripten_set_timeout(trampoline_timer, ms, data.cast()) };
        Self { id, data }
    }
}

impl Drop for Timer {
    fn drop(&mut self) {
        // SAFETY: an id from `emscripten_set_timeout`; clearing one that has
        // already fired is defined and does nothing.
        unsafe { emscripten_clear_timeout(self.id) };
        if !self.data.is_null() {
            // SAFETY: allocated in `after` and freed exactly here.
            drop(unsafe { Box::from_raw(self.data) });
            self.data = core::ptr::null_mut();
        }
    }
}

extern "C" fn trampoline_timer(ud: *mut c_void) {
    if ud.is_null() {
        return;
    }
    // Copied out before the call, deliberately: the stream may drop the
    // `Timer` that owns this allocation once it handles the wake, and
    // reading through the pointer afterwards would be a use-after-free.
    // SAFETY: the allocation is alive until its `Timer` is dropped, which has
    // not happened yet.
    let mailbox = {
        let data = unsafe { &*(ud as *const TimerData) };
        data.mailbox
    };
    super::on_timer(mailbox);
}
