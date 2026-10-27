//! The connect: the C ABI over [`crate::net::socket`], a connected TCP socket for a host's
//! own protocol by the stream core's resolve and dial. The `net` build
//! only: the browser build has no sockets.
//!
//! One handle per connect. [`tacky_net_socket_new`] starts it and returns
//! at once; the connect runs on a thread of its own, and its one event,
//! DONE, is taken with [`tacky_net_socket_poll`] on the host's thread,
//! woken by the handle's wake exactly as a stream's is
//! (`tacky_stream_wake_fn`, tacky_core.h): the wake runs on the connect's
//! thread when DONE is queued, must only nudge the host's loop, and never
//! runs once [`tacky_net_socket_destroy`] has returned.
//!
//! # DONE
//!
//! `done` 1 (0: nothing yet). `ok` 1: `fd` is the connected socket (a file
//! descriptor; on Windows a `SOCKET`), non-blocking, close-on-exec, and
//! the host's from this poll on: the library never touches it again;
//! `peer` and `port` are the address it reached. `ok` 0: `fd` is -1,
//! `kind` one of `TACKY_NET_K_*` and `error` the reason in words. A cancel
//! before DONE is polled makes it `cancelled` (a socket already connected
//! is closed). After DONE every poll answers `done` 0.
//!
//! The strings live in the handle until the next poll, release or destroy.
//! Every call on a handle is made from one host thread. Destroy cancels a
//! connect in flight and returns without waiting for its thread, which
//! ends on its own without touching the host; a socket connected and not
//! yet polled is closed.

#![allow(non_camel_case_types)]

use std::ffi::{c_char, c_int, c_void};
use std::net::TcpStream;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use crate::ffi::set_error;
use crate::ffi::stream::tacky_stream_wake_fn;
use crate::net::socket::{self as engine, Control, Kind};
use crate::view::tacky_str_t;

/// Success.
pub const TACKY_NET_OK: c_int = 0;
/// Bad argument: a NULL, a host that is empty or not UTF-8, port 0.
pub const TACKY_NET_E_ARG: c_int = 1;
/// Not in this state (reserved).
pub const TACKY_NET_E_STATE: c_int = 2;
/// The connect's thread could not be started.
pub const TACKY_NET_E_IO: c_int = 3;
/// A Rust panic below the ABI, caught at the boundary; the message is in
/// [`tacky_net_last_error`]. See the crate docs, "Panics".
pub const TACKY_NET_E_PANIC: c_int = 4;

/// [`tacky_net_socket_event_t`] `kind` of a success.
pub const TACKY_NET_K_NONE: c_int = 0;
/// The name did not resolve, or to no address.
pub const TACKY_NET_K_RESOLVE: c_int = 1;
/// Every address refused the connection.
pub const TACKY_NET_K_REFUSED: c_int = 2;
/// The timeout passed, resolving or connecting.
pub const TACKY_NET_K_TIMEOUT: c_int = 3;
/// Anything else on the way.
pub const TACKY_NET_K_IO: c_int = 4;
/// [`tacky_net_socket_cancel`] (or destroy) came first.
pub const TACKY_NET_K_CANCELLED: c_int = 5;

/// A connect's one event, filled by [`tacky_net_socket_poll`].
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_net_socket_event_t {
    /// 1: this is DONE; 0: nothing yet (or DONE was polled already).
    pub done: c_int,
    /// 1: connected, `fd` the socket; 0: failed, `kind` and `error` why.
    pub ok: c_int,
    /// The connected socket, the host's from now on (a `SOCKET` on
    /// Windows); -1 when not `ok`.
    pub fd: i64,
    /// The address reached, as text ("127.0.0.1", "::1").
    pub peer: tacky_str_t,
    /// The port reached.
    pub port: u16,
    /// `TACKY_NET_K_*`; `TACKY_NET_K_NONE` when `ok`.
    pub kind: c_int,
    /// The reason in words; "" when `ok`.
    pub error: tacky_str_t,
}

impl tacky_net_socket_event_t {
    const NONE: tacky_net_socket_event_t = tacky_net_socket_event_t {
        done: 0,
        ok: 0,
        fd: -1,
        peer: tacky_str_t::EMPTY,
        port: 0,
        kind: TACKY_NET_K_NONE,
        error: tacky_str_t::EMPTY,
    };
}

/// What the connect's thread leaves for the poll.
#[derive(Debug)]
enum Outcome {
    Connected(TcpStream, std::net::SocketAddr),
    Failed(Kind, String),
}

type WakeFn = Box<dyn Fn() + Send + Sync>;

#[derive(Default)]
struct Slot {
    outcome: Option<Outcome>,
    /// DONE was polled: nothing more comes.
    taken: bool,
    /// The handle is gone: nothing is kept.
    gone: bool,
}

struct Shared {
    slot: Mutex<Slot>,
    /// The host's wake, only ever called with this lock held; emptied by
    /// destroy, which waits for a call in flight.
    gate: Mutex<Option<WakeFn>>,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

impl Shared {
    /// Leave the outcome and fire the wake; a handle already gone drops it
    /// (closing a socket nobody will poll).
    fn finish(&self, o: Outcome) {
        {
            let mut s = lock(&self.slot);
            if s.gone {
                return;
            }
            s.outcome = Some(o);
        }
        if let Some(f) = &*lock(&self.gate) {
            f();
        }
    }
}

/// `tacky_net_socket_t`: one connect, opaque to the host.
pub struct tacky_net_socket_t {
    shared: Arc<Shared>,
    ctl: Control,
    /// What the last DONE's strings point into.
    last: Option<(String, String)>,
}

impl std::fmt::Debug for tacky_net_socket_t {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("tacky_net_socket_t").finish_non_exhaustive()
    }
}

/// The host's user data, carried to the connect's thread.
struct Ud(*mut c_void);
// SAFETY: the pointer is only handed back to the host's own wake, which the
// module docs say runs on the connect's thread.
unsafe impl Send for Ud {}
// SAFETY: as above; the library never dereferences it.
unsafe impl Sync for Ud {}

fn guard(body: impl FnOnce() -> c_int) -> c_int {
    crate::ffi::guarded(TACKY_NET_E_PANIC, body)
}

/// The socket as the host takes it: non-blocking, out of Rust's hands.
fn hand_over(tcp: TcpStream) -> Result<i64, String> {
    tcp.set_nonblocking(true).map_err(|e| format!("setting the socket non-blocking: {e}"))?;
    #[cfg(unix)]
    {
        use std::os::fd::IntoRawFd;
        Ok(i64::from(tcp.into_raw_fd()))
    }
    #[cfg(windows)]
    {
        use std::os::windows::io::IntoRawSocket;
        Ok(tcp.into_raw_socket() as i64)
    }
}

fn kind_code(k: Kind) -> c_int {
    match k {
        Kind::Resolve => TACKY_NET_K_RESOLVE,
        Kind::Refused => TACKY_NET_K_REFUSED,
        Kind::Timeout => TACKY_NET_K_TIMEOUT,
        Kind::Io => TACKY_NET_K_IO,
        Kind::Cancelled => TACKY_NET_K_CANCELLED,
    }
}

/// Start connecting to `host` (a name or a literal address; an IPv6 one with
/// or without brackets) on `port`, resolving and connecting within
/// `timeout_ms` together (0: 30 s). Returns the handle, whose DONE follows
/// (never from inside this call); NULL for an empty or non-UTF-8 host, port
/// 0, or a thread that cannot start, with the reason in
/// [`tacky_net_last_error`]. `wake` may be NULL for a host that polls on
/// its own schedule.
///
/// # Safety
///
/// `host` readable during the call; `wake`, when not NULL, callable with
/// `ud` from another thread until [`tacky_net_socket_destroy`] returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_socket_new(
    host: tacky_str_t,
    port: u16,
    timeout_ms: u32,
    wake: tacky_stream_wake_fn,
    ud: *mut c_void,
) -> *mut tacky_net_socket_t {
    // SAFETY: per contract.
    unsafe { start(host, port, Route::Direct, timeout_ms, wake, ud) }
}

/// [`tacky_net_socket_new`] to another device: an address `host` resolves
/// to that is this device's own (the loopback or the unspecified address,
/// however spelt, IPv4-mapped included) is never connected to, and a host
/// with no other address is DONE with `TACKY_NET_K_RESOLVE`. For an
/// address a peer names. There is no proxied form: through a proxy the
/// proxy resolves, and what it reaches is its own host's.
///
/// # Safety
///
/// As [`tacky_net_socket_new`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_socket_new_remote(
    host: tacky_str_t,
    port: u16,
    timeout_ms: u32,
    wake: tacky_stream_wake_fn,
    ud: *mut c_void,
) -> *mut tacky_net_socket_t {
    // SAFETY: per contract.
    unsafe { start(host, port, Route::Remote, timeout_ms, wake, ud) }
}

/// [`tacky_net_socket_new`] to a host of the public internet only: an
/// address `host` resolves to that is this device's own, a private
/// (10/8, 172.16/12, 192.168/16), shared (100.64/10), link-local,
/// unique-local, multicast or reserved one, IPv4-mapped or NAT64 included,
/// is never connected to, and a host with no other address is DONE with
/// `TACKY_NET_K_RESOLVE`. For a fetch nobody asked for (an automatic
/// sticker download). There is no proxied form.
///
/// # Safety
///
/// As [`tacky_net_socket_new`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_socket_new_public(
    host: tacky_str_t,
    port: u16,
    timeout_ms: u32,
    wake: tacky_stream_wake_fn,
    ud: *mut c_void,
) -> *mut tacky_net_socket_t {
    // SAFETY: per contract.
    unsafe { start(host, port, Route::Public, timeout_ms, wake, ud) }
}

/// [`tacky_net_socket_new`] through a SOCKS5 proxy at `proxy_host`
/// (`proxy_port` 1 to 65535, the login RFC 1929's, both "" for none): the
/// proxy is dialled and asked for `host`, which it resolves itself and
/// which is never looked up here; nothing falls back to a direct connect.
/// The DONE's peer is the proxy's address. An empty `proxy_host` is
/// [`tacky_net_socket_new`].
///
/// # Safety
///
/// As [`tacky_net_socket_new`]; the proxy's strings readable during the
/// call.
#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn tacky_net_socket_new_via(
    host: tacky_str_t,
    port: u16,
    proxy_host: tacky_str_t,
    proxy_port: u16,
    proxy_username: tacky_str_t,
    proxy_password: tacky_str_t,
    timeout_ms: u32,
    wake: tacky_stream_wake_fn,
    ud: *mut c_void,
) -> *mut tacky_net_socket_t {
    crate::ffi::guarded_ptr(|| {
        // SAFETY: per contract.
        let h = unsafe { proxy_host.as_str("proxy_host") }.map_err(|e| format!("connect: {e}"))?;
        if engine::bare_host(h).is_empty() {
            // SAFETY: per contract.
            return Ok(unsafe { start(host, port, Route::Direct, timeout_ms, wake, ud) });
        }
        if proxy_port == 0 {
            return Err("connect: a proxy without a port".to_owned());
        }
        let mut p = engine::Proxy::new(engine::bare_host(h), proxy_port);
        // SAFETY: per contract.
        p.username = unsafe { proxy_username.as_str("proxy_username") }.map_err(|e| format!("connect: {e}"))?.to_owned();
        // SAFETY: per contract.
        p.password = unsafe { proxy_password.as_str("proxy_password") }.map_err(|e| format!("connect: {e}"))?.to_owned();
        // SAFETY: per contract.
        Ok(unsafe { start(host, port, Route::Via(p), timeout_ms, wake, ud) })
    })
}

/// How a connect goes: straight to the host, through a proxy, straight
/// to another device ([`engine::connect_remote`]) or to a public host only
/// ([`engine::connect_public`]).
enum Route {
    Direct,
    Via(engine::Proxy),
    Remote,
    Public,
}

/// The constructors' one body.
///
/// # Safety
///
/// As [`tacky_net_socket_new`].
unsafe fn start(
    host: tacky_str_t,
    port: u16,
    route: Route,
    timeout_ms: u32,
    wake: tacky_stream_wake_fn,
    ud: *mut c_void,
) -> *mut tacky_net_socket_t {
    crate::ffi::guarded_ptr(move || {
        // SAFETY: per contract.
        let host = match unsafe { host.as_str("host") } {
            Ok(h) if !engine::bare_host(h).is_empty() => h.to_owned(),
            Ok(_) => return Err("connect: no host".to_owned()),
            Err(e) => return Err(format!("connect: {e}")),
        };
        if port == 0 {
            return Err("connect: port 0".to_owned());
        }
        let timeout = if timeout_ms == 0 { engine::DEFAULT_TIMEOUT } else { Duration::from_millis(timeout_ms.into()) };
        let ud = Ud(ud);
        let wake: Option<WakeFn> = wake.map(|f| {
            Box::new(move || {
                let ud = &ud;
                // SAFETY: per contract.
                unsafe { f(ud.0) }
            }) as WakeFn
        });
        let shared = Arc::new(Shared { slot: Mutex::new(Slot::default()), gate: Mutex::new(wake) });
        let ctl = Control::new();
        let (s2, c2) = (shared.clone(), ctl.clone());
        std::thread::Builder::new()
            .name("tacky-connect".into())
            .spawn(move || {
                let o = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    match &route {
                        Route::Direct => engine::connect_via(&host, port, None, timeout, &c2),
                        Route::Via(p) => engine::connect_via(&host, port, Some(p), timeout, &c2),
                        Route::Remote => engine::connect_remote(&host, port, timeout, &c2),
                        Route::Public => engine::connect_public(&host, port, timeout, &c2),
                    }
                }));
                s2.finish(match o {
                    Ok(Ok((tcp, peer))) => Outcome::Connected(tcp, peer),
                    Ok(Err(f)) => Outcome::Failed(f.kind, f.error),
                    Err(payload) => Outcome::Failed(Kind::Io, crate::ffi::panic_message(&*payload)),
                });
            })
            .map_err(|e| format!("connect: cannot start its thread: {e}"))?;
        Ok(Box::into_raw(Box::new(tacky_net_socket_t { shared, ctl, last: None })))
    })
}

/// DONE into `*ev` when it is there (`done` 1), else `done` 0 (module docs).
///
/// # Safety
///
/// `h` a live handle; `ev` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_socket_poll(h: *mut tacky_net_socket_t, ev: *mut tacky_net_socket_event_t) -> c_int {
    guard(|| {
        // SAFETY: per contract.
        let (Some(h), Some(ev)) = (unsafe { h.as_mut() }, unsafe { ev.as_mut() }) else {
            set_error("null pointer");
            return TACKY_NET_E_ARG;
        };
        *ev = tacky_net_socket_event_t::NONE;
        h.last = None;
        let o = {
            let mut s = lock(&h.shared.slot);
            if s.taken {
                return TACKY_NET_OK;
            }
            let Some(o) = s.outcome.take() else { return TACKY_NET_OK };
            s.taken = true;
            o
        };
        // A cancel that came before this poll wins over a connect that
        // finished behind it: the host asked for nothing more.
        let o = match o {
            Outcome::Connected(tcp, _) if h.ctl.cancelled() => {
                drop(tcp);
                Outcome::Failed(Kind::Cancelled, "cancelled".into())
            }
            o => o,
        };
        ev.done = 1;
        let (peer, error) = match o {
            Outcome::Connected(tcp, addr) => match hand_over(tcp) {
                Ok(fd) => {
                    ev.ok = 1;
                    ev.fd = fd;
                    ev.port = addr.port();
                    (addr.ip().to_string(), String::new())
                }
                Err(m) => {
                    ev.kind = TACKY_NET_K_IO;
                    (String::new(), m)
                }
            },
            Outcome::Failed(k, m) => {
                ev.kind = kind_code(k);
                (String::new(), m)
            }
        };
        let last = h.last.insert((peer, error));
        ev.peer = tacky_str_t::of(&last.0);
        ev.error = tacky_str_t::of(&last.1);
        TACKY_NET_OK
    })
}

/// End the connect: its DONE says `cancelled` unless DONE was polled
/// already, when this is nothing.
///
/// # Safety
///
/// `h` a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_socket_cancel(h: *mut tacky_net_socket_t) -> c_int {
    guard(|| {
        // SAFETY: per contract.
        let Some(h) = (unsafe { h.as_mut() }) else {
            set_error("null handle");
            return TACKY_NET_E_ARG;
        };
        h.ctl.cancel();
        TACKY_NET_OK
    })
}

/// Drop the last DONE's strings now rather than at the next poll. NULL is
/// ignored.
///
/// # Safety
///
/// `h` NULL or a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_socket_release(h: *mut tacky_net_socket_t) {
    crate::ffi::guarded_unit(|| {
        // SAFETY: per contract.
        if let Some(h) = unsafe { h.as_mut() } {
            h.last = None;
        }
    });
}

/// Cancel a connect in flight and free the handle; NULL is ignored. The
/// wake never runs once this returns; a socket connected and not polled is
/// closed; one already polled is the host's and left alone.
///
/// # Safety
///
/// `h` NULL or a live handle, not used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_net_socket_destroy(h: *mut tacky_net_socket_t) {
    crate::ffi::guarded_unit(|| {
        if h.is_null() {
            return;
        }
        // SAFETY: per contract, the handle is ours to free.
        let h = unsafe { Box::from_raw(h) };
        // The gate first: once it is empty no wake runs and none will.
        lock(&h.shared.gate).take();
        h.ctl.cancel();
        let mut s = lock(&h.shared.slot);
        s.gone = true;
        s.outcome = None;
    });
}

/// The message of the last failure on the calling thread, NUL-terminated;
/// "" when there has been none. The library's one slot (the same as
/// `tacky_stream_last_error`'s and `tacky_net_tls_last_error`'s).
#[unsafe(no_mangle)]
pub extern "C" fn tacky_net_last_error() -> *const c_char {
    crate::ffi::last_error()
}

#[cfg(test)]
mod tests;
