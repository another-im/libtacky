//! The page's WebSocket and timers through Emscripten's C API (`-lwebsocket.js`,
//! which the browser build links for the stream core already), as the
//! [`Page`] the backend takes. Every callback lands in the parent module's
//! `on_*`, which queues and wakes and does nothing else.

use std::ffi::{CString, c_char, c_int, c_void};

use super::Page;

type Handle = c_int;
type Result_ = c_int;

const SUCCESS: Result_ = 0;

// The callbacks' setters and their event structs are the stream core's
// browser driver's (stream::browser::sys), as is the constructor: one
// declaration of each symbol whose types are structs.
use crate::stream::browser::sys::{
    CALLING_THREAD, CloseEvent, CreateAttributes, ErrorEvent, MessageEvent, OpenEvent, emscripten_websocket_new,
    emscripten_websocket_set_onclose_callback_on_thread,
    emscripten_websocket_set_onerror_callback_on_thread, emscripten_websocket_set_onmessage_callback_on_thread,
    emscripten_websocket_set_onopen_callback_on_thread,
};

unsafe extern "C" {
    fn emscripten_websocket_is_supported() -> bool;
    fn emscripten_websocket_get_protocol_length(socket: Handle, len: *mut c_int) -> Result_;
    fn emscripten_websocket_get_protocol(socket: Handle, protocol: *mut c_char, len: c_int) -> Result_;
    fn emscripten_websocket_send_utf8_text(socket: Handle, text: *const c_char) -> Result_;
    fn emscripten_websocket_send_binary(socket: Handle, data: *mut c_void, len: u32) -> Result_;
    fn emscripten_websocket_get_buffered_amount(socket: Handle, amount: *mut usize) -> Result_;
    fn emscripten_websocket_close(socket: Handle, code: u16, reason: *const c_char) -> Result_;
    fn emscripten_websocket_delete(socket: Handle) -> Result_;
    fn emscripten_set_timeout(cb: extern "C" fn(*mut c_void), ms: f64, ud: *mut c_void) -> c_int;
    fn emscripten_clear_timeout(id: c_int);
}

/// The browser.
#[derive(Debug)]
pub(in crate::net::ws) struct Emscripten;

impl Page for Emscripten {
    fn supported() -> bool {
        // SAFETY: no arguments.
        unsafe { emscripten_websocket_is_supported() }
    }

    fn open(url: &str, protocols: &str, ud: *mut c_void) -> Result<i32, String> {
        let url = CString::new(url).map_err(|_| "a NUL in the URL".to_owned())?;
        let protocols = CString::new(protocols).map_err(|_| "a NUL in a subprotocol".to_owned())?;
        let attrs = CreateAttributes {
            url: url.as_ptr(),
            // NULL offers none: an empty string would be one empty name.
            protocols: if protocols.as_bytes().is_empty() { std::ptr::null() } else { protocols.as_ptr() },
            create_on_main_thread: false,
        };
        // SAFETY: `attrs` and its strings outlive the call.
        let h = unsafe { emscripten_websocket_new(&attrs) };
        if h <= 0 {
            return Err(format!("the browser refused to open the socket (code {h})"));
        }
        // SAFETY: a live handle and callbacks of the C signatures above.
        unsafe {
            emscripten_websocket_set_onopen_callback_on_thread(h, ud, open_cb, CALLING_THREAD);
            emscripten_websocket_set_onmessage_callback_on_thread(h, ud, message_cb, CALLING_THREAD);
            emscripten_websocket_set_onerror_callback_on_thread(h, ud, error_cb, CALLING_THREAD);
            emscripten_websocket_set_onclose_callback_on_thread(h, ud, close_cb, CALLING_THREAD);
        }
        Ok(h)
    }

    fn protocol(h: i32) -> String {
        let mut len: c_int = 0;
        // SAFETY: a live handle and a writable count.
        if unsafe { emscripten_websocket_get_protocol_length(h, &mut len) } != SUCCESS || len <= 0 {
            return String::new();
        }
        let mut buf = vec![0u8; len as usize + 1];
        // SAFETY: `buf` is writable for `len` + 1 bytes.
        if unsafe { emscripten_websocket_get_protocol(h, buf.as_mut_ptr().cast(), len + 1) } != SUCCESS {
            return String::new();
        }
        let end = buf.iter().position(|b| *b == 0).unwrap_or(buf.len());
        String::from_utf8_lossy(buf.get(..end).unwrap_or(&[])).into_owned()
    }

    fn send_text(h: i32, text: &str) -> Result<(), String> {
        let t = CString::new(text).map_err(|_| "a NUL in a text message".to_owned())?;
        // SAFETY: a live handle and a NUL-terminated string.
        match unsafe { emscripten_websocket_send_utf8_text(h, t.as_ptr()) } {
            SUCCESS => Ok(()),
            rc => Err(format!("the socket refused the message ({rc})")),
        }
    }

    fn send_binary(h: i32, bytes: &[u8]) -> Result<(), String> {
        let len = u32::try_from(bytes.len()).map_err(|_| "a message too large".to_owned())?;
        // SAFETY: the runtime copies `len` bytes out during the call and never writes.
        match unsafe { emscripten_websocket_send_binary(h, bytes.as_ptr().cast_mut().cast(), len) } {
            SUCCESS => Ok(()),
            rc => Err(format!("the socket refused the message ({rc})")),
        }
    }

    fn buffered(h: i32) -> usize {
        let mut n = 0usize;
        // SAFETY: a live handle and a writable count.
        if unsafe { emscripten_websocket_get_buffered_amount(h, &mut n) } == SUCCESS { n } else { 0 }
    }

    fn close(h: i32, code: u16, reason: &str) {
        let r = CString::new(reason).unwrap_or_default();
        // SAFETY: a live handle; closing a closing socket is defined.
        unsafe { emscripten_websocket_close(h, code, r.as_ptr()) };
    }

    fn delete(h: i32) {
        // SAFETY: a live handle; the delete unregisters its callbacks.
        unsafe {
            emscripten_websocket_close(h, 1000, std::ptr::null());
            emscripten_websocket_delete(h);
        }
    }

    fn timer(ms: f64, ud: *mut c_void) -> i32 {
        // SAFETY: `ud` outlives the timer: the mailbox cancels it before it goes.
        unsafe { emscripten_set_timeout(timer_cb, ms, ud) }
    }

    fn clear_timer(id: i32) {
        // SAFETY: an id from emscripten_set_timeout; clearing a fired one is defined.
        unsafe { emscripten_clear_timeout(id) };
    }
}

extern "C" fn open_cb(_ty: c_int, ev: *const OpenEvent, ud: *mut c_void) -> bool {
    // SAFETY: the browser passes a live event for the call's duration.
    if let Some(ev) = unsafe { ev.as_ref() } {
        super::on_open(ud, ev.socket);
    }
    true
}

extern "C" fn message_cb(_ty: c_int, ev: *const MessageEvent, ud: *mut c_void) -> bool {
    // SAFETY: the browser passes a live event for the call's duration.
    let Some(ev) = (unsafe { ev.as_ref() }) else { return true };
    let mut len = ev.num_bytes as usize;
    // A text message comes NUL-terminated, the NUL counted.
    if ev.is_text && len > 0 {
        len -= 1;
    }
    let bytes = if ev.data.is_null() || len == 0 {
        &[][..]
    } else {
        // SAFETY: `data` is readable for `num_bytes`.
        unsafe { std::slice::from_raw_parts(ev.data, len) }
    };
    super::on_message(ud, ev.socket, bytes, ev.is_text);
    true
}

extern "C" fn error_cb(_ty: c_int, ev: *const ErrorEvent, ud: *mut c_void) -> bool {
    // SAFETY: the browser passes a live event for the call's duration.
    if let Some(ev) = unsafe { ev.as_ref() } {
        super::on_error(ud, ev.socket);
    }
    true
}

extern "C" fn close_cb(_ty: c_int, ev: *const CloseEvent, ud: *mut c_void) -> bool {
    // SAFETY: the browser passes a live event for the call's duration.
    let Some(ev) = (unsafe { ev.as_ref() }) else { return true };
    let text = ev.reason.split(|b| *b == 0).next().unwrap_or(&[]);
    super::on_close(ud, ev.socket, ev.code, String::from_utf8_lossy(text).into_owned(), ev.was_clean);
    true
}

extern "C" fn timer_cb(ud: *mut c_void) {
    super::on_timer(ud);
}
