//! The WebSocket client: the C ABI over [`crate::net::ws`]. Every build
//! declares it; the native build runs a thread per connection over the
//! stream core's dial, TLS and proxy, the browser build the page's own
//! WebSocket, and a build with neither answers
//! [`TACKY_NET_WS_E_UNAVAILABLE`].
//!
//! One handle per connection. [`tacky_net_ws_new`] starts it and returns at
//! once; its events are taken with [`tacky_net_ws_poll`] on the host's
//! thread, woken by the handle's wake exactly as a stream's is
//! (`tacky_stream_wake_fn`, tacky_core.h): the wake runs on the
//! connection's thread (natively) or from the page's callback (in the
//! browser) when events are queued, must only nudge the host's loop, and
//! never runs once [`tacky_net_ws_destroy`] has returned.
//!
//! # Events
//!
//! The first is OPEN (`text` the subprotocol the server chose, "" none;
//! `peer` and `port` the address reached, the proxy's through one, "" and
//! the URL's port in the browser; `tls`, and `exception` and `pinned` as
//! the stream's link has them: a certificate that passed only by the
//! user's exception may be anyone's) or FAILED (`kind` one of
//! `TACKY_NET_WS_K_*`, `text` the reason), after which nothing comes.
//! After OPEN: TEXT and BINARY (`data`, `len` the message), PONG (`data`,
//! `len` the ping's payload), at most one ERROR (`text` what failed: the
//! socket, TLS, the protocol, a message past 1 MiB), and last one CLOSE
//! (`code`, `text` the reason, `clean` 1 when both close frames were
//! exchanged): the server's code, 1005 for a close frame without one, 1006
//! for a connection that ended without one, 1009 for a message too large.
//!
//! Everything an event points at is the handle's until the next poll,
//! release or destroy. Every call on a handle is made from one host thread.
//! Destroy ends the connection at once (no close frame), without waiting
//! for its thread.

#![allow(non_camel_case_types)]

use std::ffi::{c_char, c_int, c_void};

use crate::ffi::set_error;
use crate::net::ws::{self as engine, Event, FailKind, Message, Refusal, Ws};
pub use crate::view::tacky_trust_override_t;
use crate::view::tacky_str_t;

/// Success.
pub const TACKY_NET_WS_OK: c_int = 0;
/// Bad argument: a NULL, a URL that is not `ws://` or `wss://` (or names a
/// user), a header the client writes itself or with a line break in it, a
/// subprotocol that is no token, a `ca_file` that cannot be read, an
/// override that is not one, a text message that is not UTF-8, a message
/// past 1 MiB, a ping past 125 bytes, a close code other than 1000 or 3000
/// to 4999, a reason past 123 bytes.
pub const TACKY_NET_WS_E_ARG: c_int = 1;
/// Not now: a send, ping or close before OPEN was queued, after a close,
/// or after the end.
pub const TACKY_NET_WS_E_STATE: c_int = 2;
/// The connection's thread or wakeup could not be made.
pub const TACKY_NET_WS_E_IO: c_int = 3;
/// A Rust panic below the ABI, caught at the boundary (see the crate docs).
pub const TACKY_NET_WS_E_PANIC: c_int = 4;
/// This build cannot: the browser's sets no header, sends no ping, takes
/// no proxy and no trust option; a build with neither backend, anything.
pub const TACKY_NET_WS_E_UNAVAILABLE: c_int = 5;
/// 8 MiB wait to be written already: send again later.
pub const TACKY_NET_WS_E_FULL: c_int = 6;

/// [`tacky_net_ws_event_t`] `type`: nothing queued.
pub const TACKY_NET_WS_EV_NONE: c_int = 0;
/// The handshake is done.
pub const TACKY_NET_WS_EV_OPEN: c_int = 1;
/// The connect failed; nothing follows.
pub const TACKY_NET_WS_EV_FAILED: c_int = 2;
/// A text message.
pub const TACKY_NET_WS_EV_TEXT: c_int = 3;
/// A binary message.
pub const TACKY_NET_WS_EV_BINARY: c_int = 4;
/// A pong.
pub const TACKY_NET_WS_EV_PONG: c_int = 5;
/// What ended the connection, when that was a failure; CLOSE follows.
pub const TACKY_NET_WS_EV_ERROR: c_int = 6;
/// The end; nothing follows.
pub const TACKY_NET_WS_EV_CLOSE: c_int = 7;

/// FAILED `kind`: the name did not resolve, or to no address.
pub const TACKY_NET_WS_K_RESOLVE: c_int = 1;
/// FAILED `kind`: every address refused the connection.
pub const TACKY_NET_WS_K_REFUSED: c_int = 2;
/// FAILED `kind`: the timeout passed.
pub const TACKY_NET_WS_K_TIMEOUT: c_int = 3;
/// FAILED `kind`: TLS failed (the certificate, the handshake).
pub const TACKY_NET_WS_K_TLS: c_int = 4;
/// FAILED `kind`: the server answered the Upgrade with no WebSocket.
pub const TACKY_NET_WS_K_HANDSHAKE: c_int = 5;
/// FAILED `kind`: anything else.
pub const TACKY_NET_WS_K_IO: c_int = 6;
/// FAILED `kind`: the handle went first.
pub const TACKY_NET_WS_K_CANCELLED: c_int = 7;

/// What [`tacky_net_ws_new`] connects to and how. Strings are UTF-8, not
/// NUL-terminated; an empty one is none.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_net_ws_config_t {
    /// `ws://` or `wss://`, with no user or password in it.
    pub url: tacky_str_t,
    /// Extra request headers, `2 * n_headers` strings: name, value, name,
    /// value. Not the ones the client writes (Host, Connection, Upgrade,
    /// Sec-WebSocket-*, Content-Length, Transfer-Encoding); at most 32,
    /// 8 KiB together.
    pub headers: *const tacky_str_t,
    /// Header pairs at `headers`.
    pub n_headers: usize,
    /// Subprotocols offered, in order; none offered when 0 (a server that
    /// picks one anyway fails the handshake, as one that picks one not
    /// offered does).
    pub protocols: *const tacky_str_t,
    /// Strings at `protocols`, at most 16.
    pub n_protocols: usize,
    /// Resolving, dialling, TLS and the Upgrade together, in ms; 0: 30 s.
    pub timeout_ms: u32,
    /// A SOCKS5 proxy in front ("" none): asked for the URL's host, which
    /// it resolves; nothing falls back to a direct connect.
    pub proxy_host: tacky_str_t,
    /// The proxy's port, 1 to 65535.
    pub proxy_port: u16,
    /// RFC 1929's login ("" both: none offered).
    pub proxy_username: tacky_str_t,
    /// RFC 1929's password.
    pub proxy_password: tacky_str_t,
    /// A PEM file of anchors trusted beside the platform's roots ("" none).
    pub ca_file: tacky_str_t,
    /// The user's pins and exceptions (tacky_core.h), as the TLS client
    /// takes them.
    pub overrides: *const tacky_trust_override_t,
    /// Entries at `overrides`.
    pub n_overrides: usize,
}

/// One event, filled by [`tacky_net_ws_poll`] (module docs).
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_net_ws_event_t {
    /// `TACKY_NET_WS_EV_*`.
    pub r#type: c_int,
    /// TEXT, BINARY, PONG: the payload (`len` bytes; text is UTF-8).
    pub data: *const u8,
    /// Its length.
    pub len: usize,
    /// OPEN: the subprotocol; FAILED, ERROR: the reason; CLOSE: the close
    /// frame's reason.
    pub text: tacky_str_t,
    /// OPEN: the address reached.
    pub peer: tacky_str_t,
    /// OPEN: the port reached.
    pub port: u16,
    /// FAILED: `TACKY_NET_WS_K_*`.
    pub kind: c_int,
    /// CLOSE: the close code.
    pub code: u16,
    /// CLOSE: 1 when both close frames were exchanged.
    pub clean: c_int,
    /// OPEN: 1 under TLS.
    pub tls: c_int,
    /// OPEN: the certificate passed only by the user's exception.
    pub exception: c_int,
    /// OPEN: the certificate passed by the user's pin.
    pub pinned: c_int,
}

impl tacky_net_ws_event_t {
    const NONE: tacky_net_ws_event_t = tacky_net_ws_event_t {
        r#type: TACKY_NET_WS_EV_NONE,
        data: std::ptr::null(),
        len: 0,
        text: tacky_str_t::EMPTY,
        peer: tacky_str_t::EMPTY,
        port: 0,
        kind: 0,
        code: 0,
        clean: 0,
        tls: 0,
        exception: 0,
        pinned: 0,
    };
}

/// `tacky_net_ws_t`: one connection, opaque to the host.
pub struct tacky_net_ws_t {
    ws: Ws,
    /// What the last event points into.
    last: Option<Event>,
}

impl std::fmt::Debug for tacky_net_ws_t {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("tacky_net_ws_t").finish_non_exhaustive()
    }
}

/// The host's user data, carried to the connection's thread.
struct Ud(*mut c_void);
// SAFETY: the pointer is only handed back to the host's own wake.
unsafe impl Send for Ud {}
// SAFETY: as above; the library never dereferences it.
unsafe impl Sync for Ud {}

fn guard(body: impl FnOnce() -> c_int) -> c_int {
    crate::ffi::guarded(TACKY_NET_WS_E_PANIC, body)
}

fn refusal(r: Refusal) -> c_int {
    let code = match &r {
        Refusal::Arg(_) => TACKY_NET_WS_E_ARG,
        Refusal::State(_) => TACKY_NET_WS_E_STATE,
        Refusal::Full(_) => TACKY_NET_WS_E_FULL,
        Refusal::Unavailable(_) => TACKY_NET_WS_E_UNAVAILABLE,
        Refusal::Io(_) => TACKY_NET_WS_E_IO,
    };
    set_error(r.message());
    code
}

/// `n` strings at `p`, checked as text.
///
/// # Safety
///
/// `p` readable for `n` entries, each readable for its length.
unsafe fn strings(p: *const tacky_str_t, n: usize, what: &str) -> Result<Vec<String>, String> {
    if n == 0 {
        return Ok(Vec::new());
    }
    if p.is_null() {
        return Err(format!("{what}: NULL with a count"));
    }
    // SAFETY: per contract.
    let items = unsafe { std::slice::from_raw_parts(p, n) };
    items
        .iter()
        // SAFETY: per contract.
        .map(|s| unsafe { s.as_str(what) }.map(str::to_owned))
        .collect()
}

/// The config, read and checked.
///
/// # Safety
///
/// As [`tacky_net_ws_new`].
unsafe fn read_config(c: &tacky_net_ws_config_t) -> Result<(engine::Request, engine::Options), Refusal> {
    let arg = Refusal::Arg;
    // SAFETY: per contract (all four).
    let url = unsafe { c.url.as_str("url") }.map_err(arg)?.to_owned();
    let n_headers = c.n_headers.checked_mul(2).ok_or_else(|| Refusal::Arg("headers: too many".into()))?;
    // SAFETY: per contract.
    let flat = unsafe { strings(c.headers, n_headers, "headers") }.map_err(arg)?;
    let headers = flat.chunks_exact(2).map(|p| (p[0].clone(), p[1].clone())).collect();
    // SAFETY: per contract.
    let protocols = unsafe { strings(c.protocols, c.n_protocols, "protocols") }.map_err(arg)?;
    // SAFETY: per contract.
    let ca_file = unsafe { c.ca_file.as_str("ca_file") }.map_err(arg)?.to_owned();
    // SAFETY: per contract.
    let proxy_host = unsafe { c.proxy_host.as_str("proxy_host") }.map_err(arg)?;
    let proxy_host = proxy_host.strip_prefix('[').and_then(|h| h.strip_suffix(']')).unwrap_or(proxy_host);
    let mut opts = engine::Options {
        timeout: (c.timeout_ms > 0).then(|| std::time::Duration::from_millis(c.timeout_ms.into())),
        ca_file,
        ..engine::Options::default()
    };
    // SAFETY: per contract.
    let entries = unsafe { crate::view::override_entries(c.overrides, c.n_overrides) }.map_err(arg)?;
    #[cfg(feature = "net")]
    {
        opts.overrides = entries
            .into_iter()
            .map(|e| crate::stream::certtrust::CertOverride {
                host: e.host,
                sha256: e.sha256,
                ignore_until: e.ignore_until,
                ignore_sha256: e.ignore_sha256,
            })
            .collect();
        if !proxy_host.is_empty() {
            if c.proxy_port == 0 {
                return Err(Refusal::Arg("a proxy without a port".into()));
            }
            let mut p = crate::stream::socks5::Proxy::new(proxy_host, c.proxy_port);
            // SAFETY: per contract.
            p.username = unsafe { c.proxy_username.as_str("proxy_username") }.map_err(arg)?.to_owned();
            // SAFETY: per contract.
            p.password = unsafe { c.proxy_password.as_str("proxy_password") }.map_err(arg)?.to_owned();
            opts.proxy = Some(p);
        }
    }
    #[cfg(not(feature = "net"))]
    {
        opts.overrides = entries.into_iter().map(|_| ()).collect();
        if !proxy_host.is_empty() {
            opts.proxy = Some(());
        }
    }
    Ok((engine::Request { url, headers, protocols }, opts))
}

/// Start a connection by `config`; `*out` its handle, whose first event
/// says how the connect went (never from inside this call). `wake` may be
/// NULL for a host that polls on its own schedule.
///
/// # Safety
///
/// `config` readable, with every string and array it points at, during the
/// call; `out` writable; `wake`, when not NULL, callable with `ud` from
/// another thread until [`tacky_net_ws_destroy`] returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_ws_new(
    config: *const tacky_net_ws_config_t,
    wake: Option<unsafe extern "C" fn(ud: *mut c_void)>,
    ud: *mut c_void,
    out: *mut *mut tacky_net_ws_t,
) -> c_int {
    guard(|| {
        // SAFETY: per contract.
        let (Some(c), Some(out)) = (unsafe { config.as_ref() }, unsafe { out.as_mut() }) else {
            set_error("null pointer");
            return TACKY_NET_WS_E_ARG;
        };
        *out = std::ptr::null_mut();
        // SAFETY: per contract.
        let (req, opts) = match unsafe { read_config(c) } {
            Ok(v) => v,
            Err(r) => return refusal(r),
        };
        let ud = Ud(ud);
        let wake: Option<engine::WakeFn> = wake.map(|f| {
            Box::new(move || {
                let ud = &ud;
                // SAFETY: per contract.
                unsafe { f(ud.0) }
            }) as engine::WakeFn
        });
        match Ws::open(req, opts, wake) {
            Ok(ws) => {
                *out = Box::into_raw(Box::new(tacky_net_ws_t { ws, last: None }));
                TACKY_NET_WS_OK
            }
            Err(r) => refusal(r),
        }
    })
}

/// The handle behind `h`, or the ARG answer.
///
/// # Safety
///
/// `h` NULL or a live handle.
unsafe fn handle<'a>(h: *mut tacky_net_ws_t) -> Result<&'a mut tacky_net_ws_t, c_int> {
    // SAFETY: per contract.
    unsafe { h.as_mut() }.ok_or_else(|| {
        set_error("null handle");
        TACKY_NET_WS_E_ARG
    })
}

/// The `len` bytes at `data` (NULL with 0 is none).
///
/// # Safety
///
/// `data` readable for `len` bytes.
unsafe fn bytes<'a>(data: *const u8, len: usize) -> Result<&'a [u8], c_int> {
    if len == 0 {
        return Ok(&[]);
    }
    if data.is_null() {
        set_error("data: NULL with a length");
        return Err(TACKY_NET_WS_E_ARG);
    }
    // SAFETY: per contract.
    Ok(unsafe { std::slice::from_raw_parts(data, len) })
}

/// Send one message: text (`binary` 0; `data` UTF-8) or binary (1).
///
/// # Safety
///
/// `h` a live handle; `data` readable for `len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_ws_send(h: *mut tacky_net_ws_t, binary: c_int, data: *const u8, len: usize) -> c_int {
    guard(|| {
        // SAFETY: per contract.
        let (h, b) = match (unsafe { handle(h) }, unsafe { bytes(data, len) }) {
            (Ok(h), Ok(b)) => (h, b),
            (Err(rc), _) | (_, Err(rc)) => return rc,
        };
        let m = if binary != 0 {
            Message::Binary(b.to_vec())
        } else {
            match std::str::from_utf8(b) {
                Ok(t) => Message::Text(t.to_owned()),
                Err(e) => {
                    set_error(format!("a text message must be UTF-8: {e}"));
                    return TACKY_NET_WS_E_ARG;
                }
            }
        };
        h.ws.send(m).map_or_else(refusal, |()| TACKY_NET_WS_OK)
    })
}

/// Send a ping of at most 125 bytes; its pong comes as PONG.
///
/// # Safety
///
/// `h` a live handle; `data` readable for `len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_ws_ping(h: *mut tacky_net_ws_t, data: *const u8, len: usize) -> c_int {
    guard(|| {
        // SAFETY: per contract.
        let (h, b) = match (unsafe { handle(h) }, unsafe { bytes(data, len) }) {
            (Ok(h), Ok(b)) => (h, b),
            (Err(rc), _) | (_, Err(rc)) => return rc,
        };
        h.ws.ping(b).map_or_else(refusal, |()| TACKY_NET_WS_OK)
    })
}

/// Start the close handshake with `code` (0: 1000; else 1000 or 3000 to
/// 4999) and `reason` (at most 123 bytes); CLOSE follows within 5 s.
///
/// # Safety
///
/// `h` a live handle; `reason` readable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_ws_close(h: *mut tacky_net_ws_t, code: u16, reason: tacky_str_t) -> c_int {
    guard(|| {
        // SAFETY: per contract.
        let h = match unsafe { handle(h) } {
            Ok(h) => h,
            Err(rc) => return rc,
        };
        // SAFETY: per contract.
        let reason = match unsafe { reason.as_str("reason") } {
            Ok(r) => r,
            Err(e) => {
                set_error(e);
                return TACKY_NET_WS_E_ARG;
            }
        };
        h.ws.close(code, reason).map_or_else(refusal, |()| TACKY_NET_WS_OK)
    })
}

fn kind_code(k: FailKind) -> c_int {
    match k {
        FailKind::Resolve => TACKY_NET_WS_K_RESOLVE,
        FailKind::Refused => TACKY_NET_WS_K_REFUSED,
        FailKind::Timeout => TACKY_NET_WS_K_TIMEOUT,
        FailKind::Tls => TACKY_NET_WS_K_TLS,
        FailKind::Handshake => TACKY_NET_WS_K_HANDSHAKE,
        FailKind::Io => TACKY_NET_WS_K_IO,
        FailKind::Cancelled => TACKY_NET_WS_K_CANCELLED,
    }
}

/// The next event into `*ev` (`type` NONE when none is queued).
///
/// # Safety
///
/// `h` a live handle; `ev` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_ws_poll(h: *mut tacky_net_ws_t, ev: *mut tacky_net_ws_event_t) -> c_int {
    guard(|| {
        // SAFETY: per contract.
        let (Some(h), Some(ev)) = (unsafe { h.as_mut() }, unsafe { ev.as_mut() }) else {
            set_error("null pointer");
            return TACKY_NET_WS_E_ARG;
        };
        *ev = tacky_net_ws_event_t::NONE;
        h.last = None;
        let Some(e) = h.ws.poll() else { return TACKY_NET_WS_OK };
        let e = h.last.insert(e);
        match e {
            Event::Open { protocol, peer, port, tls, exception, pinned } => {
                ev.r#type = TACKY_NET_WS_EV_OPEN;
                ev.text = tacky_str_t::of(protocol);
                ev.peer = tacky_str_t::of(peer);
                ev.port = *port;
                ev.tls = c_int::from(*tls);
                ev.exception = c_int::from(*exception);
                ev.pinned = c_int::from(*pinned);
            }
            Event::Failed { kind, error } => {
                ev.r#type = TACKY_NET_WS_EV_FAILED;
                ev.kind = kind_code(*kind);
                ev.text = tacky_str_t::of(error);
            }
            Event::Text(t) => {
                ev.r#type = TACKY_NET_WS_EV_TEXT;
                ev.data = t.as_ptr();
                ev.len = t.len();
            }
            Event::Binary(b) => {
                ev.r#type = TACKY_NET_WS_EV_BINARY;
                ev.data = b.as_ptr();
                ev.len = b.len();
            }
            Event::Pong(b) => {
                ev.r#type = TACKY_NET_WS_EV_PONG;
                ev.data = b.as_ptr();
                ev.len = b.len();
            }
            Event::Error(t) => {
                ev.r#type = TACKY_NET_WS_EV_ERROR;
                ev.text = tacky_str_t::of(t);
            }
            Event::Close { code, reason, clean } => {
                ev.r#type = TACKY_NET_WS_EV_CLOSE;
                ev.code = *code;
                ev.text = tacky_str_t::of(reason);
                ev.clean = c_int::from(*clean);
            }
        }
        TACKY_NET_WS_OK
    })
}

/// Drop the last event's bytes now rather than at the next poll. NULL is
/// ignored.
///
/// # Safety
///
/// `h` NULL or a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_ws_release(h: *mut tacky_net_ws_t) {
    crate::ffi::guarded_unit(|| {
        // SAFETY: per contract.
        if let Some(h) = unsafe { h.as_mut() } {
            h.last = None;
        }
    });
}

/// End the connection at once (no close frame; a connect in flight is
/// cancelled) and free the handle; NULL is ignored. The wake never runs
/// once this returns.
///
/// # Safety
///
/// `h` NULL or a live handle, not used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_ws_destroy(h: *mut tacky_net_ws_t) {
    crate::ffi::guarded_unit(|| {
        if !h.is_null() {
            // SAFETY: per contract, the handle is ours to free.
            drop(unsafe { Box::from_raw(h) });
        }
    });
}

/// The message of the last failure on the calling thread, NUL-terminated;
/// "" when there has been none. The library's one slot.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_net_ws_last_error() -> *const c_char {
    crate::ffi::last_error()
}

#[cfg(test)]
mod tests;
