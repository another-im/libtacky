//! tacky_core.h's `tacky_stream_*`: one connection per handle, over
//! [`crate::stream::Stream`].
//!
//! Each function is the header's, under the boundary's panic guard (a panic is
//! `TACKY_STREAM_E_PANIC` with its message in the thread's error slot) and
//! with the slot set on every failure. What a handle hands out lives in the
//! handle: the last polled event's view (an element's arena, a log line, a
//! certificate report), dropped and zeroed at the next poll, at
//! [`crate::ffi::stream::tacky_stream_release`] or at
//! [`crate::ffi::stream::tacky_stream_destroy`]; and the link,
//! built once at OPEN and kept until destroy. What the host hands in (a
//! config, a header, an element) is read during the call only.
//!
//! The component mapping (XEP-0114) is the view's: once the host's header
//! declared `jabber:component:accept`, inbound elements are converted with
//! [`crate::view::NsMap::COMPONENT_IN`] and outbound ones with
//! [`crate::view::NsMap::COMPONENT_OUT`],
//! so the host speaks `jabber:client` either way; a payload under an element
//! in another namespace (a forwarded message) is left as it is.

#![allow(non_camel_case_types)]

use std::ffi::{c_int, c_void};
use std::ptr;
use std::time::Duration;

use crate::ffi::err::{
    self, TACKY_STREAM_E_ARG, TACKY_STREAM_E_CLOSED, TACKY_STREAM_E_LENGTH, TACKY_STREAM_E_STATE,
    TACKY_STREAM_E_UNAVAILABLE, TACKY_STREAM_OK, fail,
};
use crate::stream::{Config, Endpoint, Event, Header, Link, Stream, StreamError, TlsPolicy};
use crate::view::{
    NS_CLIENT, NsMap, View, element_from_view, header_from_view, tacky_cert_report_t, tacky_str_t,
    tacky_trust_override_t, tacky_xml_node_t, wipe,
};
// The certificate, its report and the host's roots, pins and exceptions are
// the native build's: the browser verifies the certificate itself and tells
// the page nothing about it (crate::stream's browser module).
#[cfg(not(target_os = "emscripten"))]
use crate::view::CertReportView;

/// `tacky_stream_config_t`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_stream_config_t {
    /// The XMPP domain.
    pub domain: tacky_str_t,
    /// `TACKY_STREAM_ENDPOINT_*`: 0 SRV, 1 TCP, 2 WebSocket.
    pub endpoint: c_int,
    /// TCP: the host.
    pub host: tacky_str_t,
    /// WebSocket: the URL.
    pub url: tacky_str_t,
    /// TCP: the port; 0 the default.
    pub port: u16,
    /// TCP: 1 for direct TLS.
    pub direct_tls: c_int,
    /// `TACKY_STREAM_TLS_*`: 0 required, 1 prefer, 2 none.
    pub tls: c_int,
    /// PEM anchors beside the platform's roots; "" none.
    pub ca_pem: tacky_str_t,
    /// Pins and exceptions.
    pub overrides: *const tacky_trust_override_t,
    /// How many.
    pub n_overrides: usize,
    /// SRV: 1 to try XEP-0156's `wss://` last.
    pub discover_websocket: c_int,
    /// Each connect step's bound; 0 the default (10 s).
    pub step_timeout_ms: u32,
    /// A SOCKS5 proxy's host every candidate goes through; "" none.
    pub proxy_host: tacky_str_t,
    /// Its port; with a host, 1 to 65535.
    pub proxy_port: u16,
    /// RFC 1929's username for it; "" with an empty password offers none.
    pub proxy_username: tacky_str_t,
    /// RFC 1929's password.
    pub proxy_password: tacky_str_t,
    /// SRV: 1 for XEP-0495 Happy Eyeballs over each priority group.
    pub happy_eyeballs: c_int,
    /// xml:lang on the header the core writes itself; "" none.
    pub lang: tacky_str_t,
    /// 1: dial none of a host's non-public addresses (a server-named target).
    pub public_only: c_int,
}

/// `tacky_stream_link_t`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_stream_link_t {
    /// "tcp" or "websocket".
    pub transport: tacky_str_t,
    /// The host connected to.
    pub host: tacky_str_t,
    /// "srv", "host-meta" or "manual".
    pub endpoint_source: tacky_str_t,
    /// "TLSv1.3", "TLSv1.2" or "".
    pub tls_version: tacky_str_t,
    /// The cipher suite, or "".
    pub cipher: tacky_str_t,
    /// The port.
    pub port: u16,
    /// 1: TLS from the first byte.
    pub direct_tls: u8,
    /// 1: under TLS.
    pub encrypted: u8,
    /// 1: passed only by the user's exception.
    pub exception: u8,
    /// 1: passed by the user's pin.
    pub pinned: u8,
    /// 1: the core opened the stream in the clear (PREFER without
    /// `<starttls/>`): HEADER and the features follow OPEN unasked.
    pub opened: u8,
    /// The leaf's facts; reason and detail "".
    pub certificate: tacky_cert_report_t,
}

/// `tacky_stream_event_t`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct tacky_stream_event_t {
    /// `TACKY_STREAM_EV_*`.
    pub kind: c_int,
    /// LOG: a level; TRACE: a direction; CLOSED: why; else 0.
    pub code: c_int,
    /// HEADER, ELEMENT, FOOTER.
    pub node: *const tacky_xml_node_t,
    /// LOG, TRACE: the line; CLOSED: the reason.
    pub text: tacky_str_t,
    /// OPEN.
    pub link: *const tacky_stream_link_t,
    /// CERT.
    pub cert: *const tacky_cert_report_t,
}

impl tacky_stream_event_t {
    const NONE: tacky_stream_event_t = tacky_stream_event_t {
        kind: 0,
        code: 0,
        node: ptr::null(),
        text: tacky_str_t::EMPTY,
        link: ptr::null(),
        cert: ptr::null(),
    };
}

/// `tacky_stream_stats_t`.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default)]
pub struct tacky_stream_stats_t {
    /// Bytes read.
    pub bytes_in: u64,
    /// Bytes written.
    pub bytes_out: u64,
    /// `tacky_stream_now_ms()` of the last read; 0 none yet.
    pub last_read_ms: u64,
    /// Bytes sent and not yet on the wire.
    pub queued_out: u64,
}

/// `tacky_stream_wake_fn`.
pub type tacky_stream_wake_fn = Option<unsafe extern "C" fn(ud: *mut c_void)>;

const EV_OPEN: c_int = 1;
const EV_HEADER: c_int = 2;
const EV_ELEMENT: c_int = 3;
const EV_FOOTER: c_int = 4;
#[cfg(not(target_os = "emscripten"))]
const EV_CERT: c_int = 5;
const EV_LOG: c_int = 6;
const EV_TRACE: c_int = 7;
const EV_CLOSED: c_int = 8;

/// What the last polled event's pointers reach: held, never read, so
/// that the pointers stay valid until it is replaced.
#[allow(dead_code)]
enum Last {
    None,
    View(View),
    Text(Vec<u8>),
    #[cfg(not(target_os = "emscripten"))]
    Cert(CertReportView),
}

impl Drop for Last {
    fn drop(&mut self) {
        if let Last::Text(t) = self {
            wipe(t);
        }
    }
}

/// The link and the strings it points at, kept until destroy.
struct LinkView {
    /// The host, the TLS version and the cipher the link points into.
    _text: (String, String, String),
    #[cfg(not(target_os = "emscripten"))]
    _cert: Option<CertReportView>,
    link: Box<tacky_stream_link_t>,
}

impl LinkView {
    fn new(l: &Link) -> LinkView {
        let text = (l.host.clone(), l.tls_version.clone(), l.cipher.clone());
        #[cfg(not(target_os = "emscripten"))]
        let cert = l.certificate.as_ref().map(CertReportView::new);
        #[cfg(not(target_os = "emscripten"))]
        let certificate = cert.as_ref().map_or(tacky_cert_report_t::EMPTY, CertReportView::get);
        #[cfg(target_os = "emscripten")]
        let certificate = tacky_cert_report_t::EMPTY;
        let link = Box::new(tacky_stream_link_t {
            transport: tacky_str_t::of(l.transport),
            host: tacky_str_t::of(&text.0),
            endpoint_source: tacky_str_t::of(l.endpoint_source),
            tls_version: tacky_str_t::of(&text.1),
            cipher: tacky_str_t::of(&text.2),
            port: l.port,
            direct_tls: l.direct_tls.into(),
            encrypted: l.encrypted.into(),
            exception: l.exception.into(),
            pinned: l.pinned.into(),
            opened: l.opened.into(),
            certificate,
        });
        LinkView {
            _text: text,
            #[cfg(not(target_os = "emscripten"))]
            _cert: cert,
            link,
        }
    }
}

/// `tacky_stream_t`: one connection, opaque to the host.
pub struct tacky_stream {
    stream: Stream,
    last: Last,
    link: Option<LinkView>,
}

impl std::fmt::Debug for tacky_stream {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("tacky_stream").field("stream", &self.stream).finish_non_exhaustive()
    }
}

/// The host's user data, carried to the I/O thread. The header makes the
/// host promise the wake may run there.
struct Ud(*mut c_void);
// SAFETY: the pointer is only handed back to the host's own callback, which
// tacky_core.h says runs on the I/O thread.
unsafe impl Send for Ud {}
// SAFETY: as above; the core never dereferences it.
unsafe impl Sync for Ud {}

fn code_of(e: &StreamError) -> c_int {
    match e {
        StreamError::Arg(_) => TACKY_STREAM_E_ARG,
        StreamError::State(_) => TACKY_STREAM_E_STATE,
        StreamError::Closed => TACKY_STREAM_E_CLOSED,
        StreamError::Unavailable(_) => TACKY_STREAM_E_UNAVAILABLE,
    }
}

fn refuse(e: StreamError) -> c_int {
    fail(code_of(&e), e.to_string())
}

/// The handle behind `s`, or the refusal of a NULL.
///
/// # Safety
///
/// `s` NULL or a live handle, used from its one thread.
unsafe fn handle<'a>(s: *mut tacky_stream) -> Result<&'a mut tacky_stream, c_int> {
    // SAFETY: per contract.
    unsafe { s.as_mut() }.ok_or_else(|| fail(TACKY_STREAM_E_ARG, "null handle"))
}

/// A new handle, not connected; NULL only when out of memory (or a panic).
///
/// # Safety
///
/// `wake`, when not NULL, callable with `ud` from another thread until
/// [`tacky_stream_destroy`] returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_new(wake: tacky_stream_wake_fn, ud: *mut c_void) -> *mut tacky_stream {
    crate::ffi::guarded_ptr(move || {
        let ud = Ud(ud);
        let wake: Option<Box<dyn Fn() + Send + Sync>> = wake.map(|f| {
            Box::new(move || {
                let ud = &ud;
                // SAFETY: per contract.
                unsafe { f(ud.0) }
            }) as Box<dyn Fn() + Send + Sync>
        });
        Ok(Box::into_raw(Box::new(tacky_stream { stream: Stream::new(wake), last: Last::None, link: None })))
    })
}

/// The [`Config`] a C config describes.
///
/// # Safety
///
/// `c`'s strings and arrays readable during the call.
unsafe fn config_of(c: &tacky_stream_config_t) -> Result<Config, String> {
    // SAFETY (every read): per contract.
    let domain = unsafe { c.domain.as_str("domain") }?;
    if domain.is_empty() {
        return Err("connect: no domain".into());
    }
    let endpoint = match c.endpoint {
        0 => Endpoint::Srv,
        1 => {
            let host = unsafe { c.host.as_str("host") }?;
            if host.is_empty() {
                return Err("connect: a TCP endpoint without a host".into());
            }
            Endpoint::Tcp { host: host.to_owned(), port: c.port, direct_tls: c.direct_tls != 0 }
        }
        2 => {
            let url = unsafe { c.url.as_str("url") }?;
            if url.is_empty() {
                return Err("connect: a WebSocket endpoint without a url".into());
            }
            Endpoint::WebSocket { url: url.to_owned() }
        }
        n => return Err(format!("connect: no such endpoint {n}")),
    };
    let tls = match c.tls {
        0 => TlsPolicy::Required,
        1 => TlsPolicy::Prefer,
        2 => TlsPolicy::None,
        n => return Err(format!("connect: no such TLS policy {n}")),
    };
    let mut cfg = Config::new(domain, endpoint, tls);
    // SAFETY: per contract.
    let trust = unsafe { trust_of(c) }?;
    // SAFETY: per contract.
    let lang = unsafe { c.lang.as_str("lang") }?;
    #[cfg(not(target_os = "emscripten"))]
    {
        cfg.trust = trust;
        lang.clone_into(&mut cfg.lang);
    }
    // The browser's stream writes no header of its own.
    #[cfg(target_os = "emscripten")]
    let _ = lang;
    #[cfg(target_os = "emscripten")]
    let () = trust;
    cfg.discover_websocket = c.discover_websocket != 0;
    #[cfg(not(target_os = "emscripten"))]
    {
        cfg.happy_eyeballs = c.happy_eyeballs != 0;
        cfg.public_only = c.public_only != 0;
    }
    if c.step_timeout_ms != 0 {
        cfg.step_timeout = Duration::from_millis(c.step_timeout_ms.into());
    }
    // SAFETY: per contract.
    let proxy_host = unsafe { c.proxy_host.as_str("proxy_host") }?;
    if !proxy_host.is_empty() {
        if c.proxy_port == 0 {
            return Err("connect: a proxy without a port".into());
        }
        // The page's WebSocket goes where the browser sends it: nothing
        // here could put a proxy in front of it, and a proxy asked for and
        // not used is a leak, so the connect is refused.
        #[cfg(target_os = "emscripten")]
        return Err("connect: a proxy cannot carry the browser's WebSocket".into());
        #[cfg(not(target_os = "emscripten"))]
        {
            let mut p = crate::stream::socks5::Proxy::new(crate::net::socket::bare_host(proxy_host), c.proxy_port);
            // SAFETY: per contract.
            p.username = unsafe { c.proxy_username.as_str("proxy_username") }?.to_owned();
            // SAFETY: per contract.
            p.password = unsafe { c.proxy_password.as_str("proxy_password") }?.to_owned();
            cfg.proxy = Some(p);
        }
    }
    Ok(cfg)
}

/// The roots, pins and exceptions a C config names, checked the same on
/// every build: a `ca_pem` with no certificate block (or a broken one),
/// an override with no host or a `sha256_hex` that is not one, is refused.
/// The native build answers the trust they make; the browser's trust is
/// the browser's, so there the checked config has nothing to apply to,
/// and a config the native build refuses is not dialled there either.
///
/// # Safety
///
/// `c`'s strings and arrays readable during the call.
#[cfg(not(target_os = "emscripten"))]
pub(crate) unsafe fn trust_of(c: &tacky_stream_config_t) -> Result<crate::stream::transport::TlsTrust, String> {
    // SAFETY: per contract.
    let (roots, entries) = unsafe { checked_trust(c) }?;
    let mut trust = crate::stream::transport::TlsTrust::native();
    trust.extra_roots = roots;
    trust.overrides = entries
        .into_iter()
        .map(|e| crate::stream::certtrust::CertOverride { host: e.host, sha256: e.sha256, ignore_until: e.ignore_until, ignore_sha256: e.ignore_sha256 })
        .collect();
    Ok(trust)
}

/// [`trust_of`] in the browser: checked and dropped.
///
/// # Safety
///
/// As the native one.
#[cfg(target_os = "emscripten")]
pub(crate) unsafe fn trust_of(c: &tacky_stream_config_t) -> Result<(), String> {
    // SAFETY: per contract.
    unsafe { checked_trust(c) }.map(|_| ())
}

/// The anchors and the overrides of `c`, read and checked.
///
/// # Safety
///
/// As [`trust_of`].
unsafe fn checked_trust(c: &tacky_stream_config_t) -> Result<(Vec<Vec<u8>>, Vec<crate::view::OverrideEntry>), String> {
    // SAFETY (both reads): per contract.
    let pem = unsafe { c.ca_pem.as_str("ca_pem") }?;
    let roots = if pem.is_empty() {
        Vec::new()
    } else {
        let roots = crate::stream::common::pem_certificates(pem).map_err(|e| format!("connect: ca_pem: {e}"))?;
        if roots.is_empty() {
            return Err("connect: ca_pem: pem: no CERTIFICATE block".into());
        }
        roots
    };
    let overrides = unsafe { crate::view::override_entries(c.overrides, c.n_overrides) }?;
    Ok((roots, overrides))
}

/// Start the connection `cfg` describes; OPEN or CLOSED follows.
///
/// # Safety
///
/// `s` a live handle; `cfg` readable during the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_connect(s: *mut tacky_stream, cfg: *const tacky_stream_config_t) -> c_int {
    err::guard(|| {
        // SAFETY: per contract.
        let h = match unsafe { handle(s) } {
            Ok(h) => h,
            Err(rc) => return rc,
        };
        // SAFETY: per contract.
        let Some(c) = (unsafe { cfg.as_ref() }) else {
            return fail(TACKY_STREAM_E_ARG, "null config");
        };
        // SAFETY: per contract.
        let cfg = match unsafe { config_of(c) } {
            Ok(cfg) => cfg,
            Err(m) => return fail(TACKY_STREAM_E_ARG, m),
        };
        match h.stream.connect(cfg) {
            Ok(()) => TACKY_STREAM_OK,
            Err(e) => refuse(e),
        }
    })
}

/// The next event into `*ev`, kind 0 when nothing waits.
///
/// # Safety
///
/// `s` a live handle; `ev` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_poll(s: *mut tacky_stream, ev: *mut tacky_stream_event_t) -> c_int {
    err::guard(|| {
        // SAFETY: per contract.
        let h = match unsafe { handle(s) } {
            Ok(h) => h,
            Err(rc) => return rc,
        };
        // SAFETY: per contract.
        let Some(ev) = (unsafe { ev.as_mut() }) else {
            return fail(TACKY_STREAM_E_ARG, "null event");
        };
        *ev = tacky_stream_event_t::NONE;
        h.last = Last::None;
        let Some(event) = h.stream.poll() else {
            return TACKY_STREAM_OK;
        };
        let inbound = if h.stream.component() { Some(NsMap::COMPONENT_IN) } else { None };
        match event {
            Event::Open(link) => {
                let lv = h.link.insert(LinkView::new(&link));
                ev.kind = EV_OPEN;
                ev.link = &*lv.link;
            }
            Event::Header(hd) => {
                let attrs: Vec<(&str, &str, &str)> =
                    hd.attrs.iter().map(|(a, n, v)| (a.as_str(), n.as_str(), v.as_str())).collect();
                let view = View::header(&hd.tag, &hd.ns, &attrs);
                ev.kind = EV_HEADER;
                ev.node = view.root();
                h.last = Last::View(view);
            }
            Event::Element(el) => element_event(h, ev, &el, inbound),
            Event::Footer(el) => {
                ev.kind = EV_FOOTER;
                if let Some(el) = el {
                    if let Ok(view) = View::from_element(&el, None) {
                        ev.node = view.root();
                        h.last = Last::View(view);
                    }
                }
            }
            #[cfg(not(target_os = "emscripten"))]
            Event::Cert(r) => {
                let cv = CertReportView::new(&r);
                ev.kind = EV_CERT;
                ev.cert = cv.as_ptr();
                h.last = Last::Cert(cv);
            }
            Event::Log(level, text) => text_event(h, ev, EV_LOG, level as c_int, text),
            Event::Trace(dir, text) => text_event(h, ev, EV_TRACE, dir as c_int, text),
            Event::Closed(code, reason) => text_event(h, ev, EV_CLOSED, code as c_int, reason),
        }
        TACKY_STREAM_OK
    })
}

/// An ELEMENT, or the end of the connection when the view cannot hold the
/// element: the reader stops at the view's own bounds, so that is a tree no
/// reader built, and poll's answer stays what the header says it is (OK,
/// with the event), never a refusal that leaves the stream half alive.
fn element_event(h: &mut tacky_stream, ev: &mut tacky_stream_event_t, el: &minidom::Element, map: Option<NsMap>) {
    match View::from_element(el, map) {
        Ok(view) => {
            ev.kind = EV_ELEMENT;
            ev.node = view.root();
            h.last = Last::View(view);
        }
        Err(m) => {
            h.stream.abort();
            text_event(h, ev, EV_CLOSED, crate::stream::ClosedCode::Io as c_int, format!("an element the view cannot hold: {m}"));
        }
    }
}

fn text_event(h: &mut tacky_stream, ev: &mut tacky_stream_event_t, kind: c_int, code: c_int, text: String) {
    let bytes = text.into_bytes();
    ev.kind = kind;
    ev.code = code;
    ev.text = if bytes.is_empty() { tacky_str_t::EMPTY } else { tacky_str_t { p: bytes.as_ptr().cast(), len: bytes.len() } };
    h.last = Last::Text(bytes);
}

/// Drop (and zero) the last polled event's view now.
///
/// # Safety
///
/// `s` NULL or a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_release(s: *mut tacky_stream) {
    err::guard_unit(|| {
        // SAFETY: per contract.
        if let Some(h) = unsafe { s.as_mut() } {
            h.last = Last::None;
        }
    });
}

/// Write a stream header and restart the reader.
///
/// # Safety
///
/// `s` a live handle; `header` a view readable during the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_open(s: *mut tacky_stream, header: *const tacky_xml_node_t) -> c_int {
    err::guard(|| {
        // SAFETY: per contract.
        let h = match unsafe { handle(s) } {
            Ok(h) => h,
            Err(rc) => return rc,
        };
        // SAFETY: per contract.
        let (tag, attrs) = match unsafe { header_from_view(header) } {
            Ok(x) => x,
            Err(m) => return fail(TACKY_STREAM_E_ARG, format!("open: {m}")),
        };
        match h.stream.open(&Header { tag, ns: String::new(), attrs }) {
            Ok(_) => TACKY_STREAM_OK,
            Err(e) => refuse(e),
        }
    })
}

/// Write one element; `*wire_len` the bytes it took.
///
/// # Safety
///
/// `s` a live handle; `el` a view readable during the call; `wire_len`
/// NULL or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_send(s: *mut tacky_stream, el: *const tacky_xml_node_t, wire_len: *mut usize) -> c_int {
    err::guard(|| {
        // SAFETY: per contract.
        let h = match unsafe { handle(s) } {
            Ok(h) => h,
            Err(rc) => return rc,
        };
        let outbound = if h.stream.component() { Some(NsMap::COMPONENT_OUT) } else { None };
        // SAFETY: per contract.
        let el = match unsafe { element_from_view(el, NS_CLIENT, outbound) } {
            Ok(el) => el,
            Err(m) => return fail(TACKY_STREAM_E_ARG, format!("send: {m}")),
        };
        match h.stream.send(&el) {
            Ok(n) => {
                // SAFETY: per contract.
                if let Some(w) = unsafe { wire_len.as_mut() } {
                    *w = n;
                }
                TACKY_STREAM_OK
            }
            Err(e) => refuse(e),
        }
    })
}

/// The most bytes one element may take on the wire from now on (XEP-0478's
/// `max-bytes`); 0 none beyond the writer's own 1 MiB.
///
/// # Safety
///
/// `s` a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_set_max_bytes(s: *mut tacky_stream, max_bytes: usize) -> c_int {
    err::guard(|| {
        // SAFETY: per contract.
        let h = match unsafe { handle(s) } {
            Ok(h) => h,
            Err(rc) => return rc,
        };
        h.stream.set_max_bytes(max_bytes);
        TACKY_STREAM_OK
    })
}

/// End the connection, politely (the footer, up to 2 s for the server's)
/// or at once.
///
/// # Safety
///
/// `s` a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_close(s: *mut tacky_stream, polite: c_int) -> c_int {
    err::guard(|| {
        // SAFETY: per contract.
        let h = match unsafe { handle(s) } {
            Ok(h) => h,
            Err(rc) => return rc,
        };
        match h.stream.close(polite != 0) {
            Ok(()) => TACKY_STREAM_OK,
            Err(e) => refuse(e),
        }
    })
}

/// Let a polite close under way finish before the handle goes, `wait_ms`
/// at most: what was queued and the footer written, the server's footer
/// waited for until shortly before the bound, the TLS close_notify
/// written (the stream's `finish`). `*finished` (when not NULL)
/// is 1 when it has finished or none was under way, 0 at the bound.
///
/// # Safety
///
/// `s` a live handle; `finished` NULL or writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_finish(s: *mut tacky_stream, wait_ms: u32, finished: *mut c_int) -> c_int {
    err::guard(|| {
        // SAFETY: per contract.
        let h = match unsafe { handle(s) } {
            Ok(h) => h,
            Err(rc) => return rc,
        };
        let done = h.stream.finish(Duration::from_millis(u64::from(wait_ms)));
        // SAFETY: per contract.
        if let Some(out) = unsafe { finished.as_mut() } {
            *out = c_int::from(done);
        }
        TACKY_STREAM_OK
    })
}

/// The channel binding `type` by the out/out_cap/out_len convention.
///
/// # Safety
///
/// `s` a live handle; `out` writable for `out_cap` bytes (or NULL with 0);
/// `out_len` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_binding(
    s: *mut tacky_stream,
    kind: c_int,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    err::guard(|| {
        // SAFETY: per contract.
        let h = match unsafe { handle(s) } {
            Ok(h) => h,
            Err(rc) => return rc,
        };
        // SAFETY: per contract.
        let Some(out_len) = (unsafe { out_len.as_mut() }) else {
            return fail(TACKY_STREAM_E_ARG, "null out_len");
        };
        let mut bytes = match h.stream.binding(kind) {
            Ok(b) => b,
            Err(e) => return refuse(e),
        };
        *out_len = bytes.len();
        let rc = if out.is_null() || out_cap < bytes.len() {
            fail(TACKY_STREAM_E_LENGTH, format!("binding: {} bytes, out_cap {out_cap}", bytes.len()))
        } else {
            // SAFETY: `out` writable for `out_cap` >= len bytes.
            unsafe { ptr::copy_nonoverlapping(bytes.as_ptr(), out, bytes.len()) };
            TACKY_STREAM_OK
        };
        wipe(&mut bytes);
        rc
    })
}

/// The link OPEN carried, valid until destroy.
///
/// # Safety
///
/// `s` a live handle; `link` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_info(s: *mut tacky_stream, link: *mut *const tacky_stream_link_t) -> c_int {
    err::guard(|| {
        // SAFETY: per contract.
        let h = match unsafe { handle(s) } {
            Ok(h) => h,
            Err(rc) => return rc,
        };
        // SAFETY: per contract.
        let Some(out) = (unsafe { link.as_mut() }) else {
            return fail(TACKY_STREAM_E_ARG, "null link");
        };
        match &h.link {
            Some(lv) => {
                *out = &*lv.link;
                TACKY_STREAM_OK
            }
            None => {
                *out = ptr::null();
                fail(TACKY_STREAM_E_STATE, "info: no OPEN yet")
            }
        }
    })
}

/// The counters.
///
/// # Safety
///
/// `s` a live handle; `st` writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_stats(s: *const tacky_stream, st: *mut tacky_stream_stats_t) -> c_int {
    err::guard(|| {
        // SAFETY: per contract.
        let (Some(h), Some(st)) = (unsafe { s.as_ref() }, unsafe { st.as_mut() }) else {
            return fail(TACKY_STREAM_E_ARG, "null pointer");
        };
        let x = h.stream.stats();
        *st = tacky_stream_stats_t {
            bytes_in: x.bytes_in,
            bytes_out: x.bytes_out,
            last_read_ms: x.last_read_ms,
            queued_out: x.queued_out,
        };
        TACKY_STREAM_OK
    })
}

/// Cut the connection and free the handle; NULL is ignored. The wake never
/// runs once this returns.
///
/// # Safety
///
/// `s` NULL or a live handle, not used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_stream_destroy(s: *mut tacky_stream) {
    err::guard_unit(|| {
        if !s.is_null() {
            // SAFETY: per contract, the handle is ours to free.
            drop(unsafe { Box::from_raw(s) });
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Every struct of tacky_core.h, its size and its last field's offset
    /// as a C compiler lays the header's declaration out on an LP64 target
    /// (the hosts' and the tests'), so a field added, moved or retyped on
    /// one side only is caught here, not in a host reading garbage.
    #[test]
    #[cfg(target_pointer_width = "64")]
    fn the_layouts_are_the_headers() {
        use crate::view::{tacky_net_tls_info_t, tacky_xml_attr_t};
        use std::mem::{align_of, offset_of, size_of};
        assert_eq!((size_of::<tacky_str_t>(), offset_of!(tacky_str_t, len)), (16, 8));
        assert_eq!((size_of::<tacky_xml_attr_t>(), offset_of!(tacky_xml_attr_t, value)), (48, 32));
        // Four strings, then two pointer-and-count pairs.
        assert_eq!((size_of::<tacky_xml_node_t>(), offset_of!(tacky_xml_node_t, n_children)), (96, 88));
        // Five strings, the hash, two int64s.
        assert_eq!(offset_of!(tacky_cert_report_t, sha256), 80);
        assert_eq!((size_of::<tacky_cert_report_t>(), offset_of!(tacky_cert_report_t, not_after)), (128, 120));
        assert_eq!((size_of::<tacky_trust_override_t>(), offset_of!(tacky_trust_override_t, ignore_until)), (56, 32));
        assert_eq!(offset_of!(tacky_trust_override_t, ignore_sha256_hex), 40);
        assert_eq!((size_of::<tacky_net_tls_info_t>(), offset_of!(tacky_net_tls_info_t, certificate)), (96, 88));
        assert_eq!(offset_of!(tacky_net_tls_info_t, peer_closed), 81);
        // The two verdicts sit in what was the padding before the pointer.
        assert_eq!((offset_of!(tacky_net_tls_info_t, exception), offset_of!(tacky_net_tls_info_t, pinned)), (82, 83));
        // domain; endpoint (int, padded); host; url; port (uint16) and
        // direct_tls (int) in one eight; tls (int, padded); ca_pem;
        // overrides; n_overrides; discover_websocket and step_timeout_ms;
        // proxy_host; proxy_port (uint16, padded); the proxy's login.
        assert_eq!(offset_of!(tacky_stream_config_t, endpoint), 16);
        assert_eq!(offset_of!(tacky_stream_config_t, port), 56);
        assert_eq!(offset_of!(tacky_stream_config_t, direct_tls), 60);
        assert_eq!(offset_of!(tacky_stream_config_t, ca_pem), 72);
        assert_eq!(offset_of!(tacky_stream_config_t, discover_websocket), 104);
        assert_eq!(offset_of!(tacky_stream_config_t, step_timeout_ms), 108);
        assert_eq!(offset_of!(tacky_stream_config_t, proxy_host), 112);
        assert_eq!(offset_of!(tacky_stream_config_t, proxy_port), 128);
        assert_eq!(offset_of!(tacky_stream_config_t, proxy_username), 136);
        assert_eq!(offset_of!(tacky_stream_config_t, proxy_password), 152);
        // happy_eyeballs (int, padded) after the login, since 1.2.0.
        assert_eq!(offset_of!(tacky_stream_config_t, happy_eyeballs), 168);
        // lang after it, since 1.3.0.
        assert_eq!(offset_of!(tacky_stream_config_t, lang), 176);
        // public_only (int, padded) after it, since 1.3.8.
        assert_eq!((size_of::<tacky_stream_config_t>(), offset_of!(tacky_stream_config_t, public_only)), (200, 192));
        // Five strings, then the port and five flags packed into the next
        // eight bytes, then the report.
        assert_eq!(offset_of!(tacky_stream_link_t, port), 5 * size_of::<tacky_str_t>());
        assert_eq!(offset_of!(tacky_stream_link_t, opened), offset_of!(tacky_stream_link_t, port) + 6);
        assert_eq!((size_of::<tacky_stream_link_t>(), offset_of!(tacky_stream_link_t, certificate)), (216, 88));
        assert_eq!(offset_of!(tacky_stream_event_t, node), 8);
        assert_eq!((size_of::<tacky_stream_event_t>(), offset_of!(tacky_stream_event_t, cert)), (48, 40));
        assert_eq!((size_of::<tacky_stream_stats_t>(), offset_of!(tacky_stream_stats_t, queued_out)), (32, 24));
        assert_eq!(align_of::<tacky_cert_report_t>(), 8);
    }

    /// An element past the view's bounds ends the connection as CLOSED io,
    /// and poll answers OK with it and nothing ever after, as the header's
    /// poll contract says: no E_ARG that consumed the event and left the
    /// stream to a binding that reads any failure as a dead stream.
    #[test]
    fn an_element_the_view_cannot_hold_is_closed_io_not_a_failed_poll() {
        let mut deep = minidom::Element::builder("a", "urn:x").build();
        for _ in 0..crate::view::MAX_DEPTH {
            deep = minidom::Element::builder("a", "urn:x").append(deep).build();
        }
        unsafe {
            let s = tacky_stream_new(None, ptr::null_mut());
            let h = &mut *s;
            let mut ev = tacky_stream_event_t::NONE;
            element_event(h, &mut ev, &deep, None);
            assert_eq!((ev.kind, ev.code), (EV_CLOSED, 1));
            let text = std::str::from_utf8(std::slice::from_raw_parts(ev.text.p.cast::<u8>(), ev.text.len)).unwrap();
            assert!(text.contains("100 levels"), "{text}");
            let mut next = tacky_stream_event_t::NONE;
            assert_eq!(tacky_stream_poll(s, &mut next), TACKY_STREAM_OK);
            assert_eq!(next.kind, 0);
            tacky_stream_destroy(s);
        }
    }

    #[test]
    fn a_null_handle_or_argument_is_refused_by_every_entry_point() {
        unsafe {
            let mut ev = tacky_stream_event_t::NONE;
            assert_eq!(tacky_stream_poll(ptr::null_mut(), &mut ev), TACKY_STREAM_E_ARG);
            assert_eq!(tacky_stream_connect(ptr::null_mut(), ptr::null()), TACKY_STREAM_E_ARG);
            assert_eq!(tacky_stream_open(ptr::null_mut(), ptr::null()), TACKY_STREAM_E_ARG);
            assert_eq!(tacky_stream_send(ptr::null_mut(), ptr::null(), ptr::null_mut()), TACKY_STREAM_E_ARG);
            assert_eq!(tacky_stream_close(ptr::null_mut(), 1), TACKY_STREAM_E_ARG);
            assert_eq!(tacky_stream_set_max_bytes(ptr::null_mut(), 4096), TACKY_STREAM_E_ARG);
            let mut n = 0usize;
            assert_eq!(tacky_stream_binding(ptr::null_mut(), 1, ptr::null_mut(), 0, &mut n), TACKY_STREAM_E_ARG);
            let mut l = ptr::null();
            assert_eq!(tacky_stream_info(ptr::null_mut(), &mut l), TACKY_STREAM_E_ARG);
            let mut st = tacky_stream_stats_t::default();
            assert_eq!(tacky_stream_stats(ptr::null(), &mut st), TACKY_STREAM_E_ARG);
            tacky_stream_release(ptr::null_mut());
            tacky_stream_destroy(ptr::null_mut());
            let s = tacky_stream_new(None, ptr::null_mut());
            assert_eq!(tacky_stream_poll(s, ptr::null_mut()), TACKY_STREAM_E_ARG);
            assert_eq!(tacky_stream_connect(s, ptr::null()), TACKY_STREAM_E_ARG);
            // A live handle with a NULL header or element: refused as such,
            // before the state is looked at.
            let said = || std::ffi::CStr::from_ptr(crate::ffi::last_error()).to_string_lossy().into_owned();
            assert_eq!(tacky_stream_open(s, ptr::null()), TACKY_STREAM_E_ARG);
            assert!(said().contains("null node"), "{}", said());
            let mut wire = 7usize;
            assert_eq!(tacky_stream_send(s, ptr::null(), &mut wire), TACKY_STREAM_E_ARG);
            assert!(said().contains("null node"), "{}", said());
            assert_eq!(wire, 7, "nothing written to wire_len on a refusal");
            assert_eq!(tacky_stream_binding(s, 1, ptr::null_mut(), 0, ptr::null_mut()), TACKY_STREAM_E_ARG);
            assert_eq!(tacky_stream_info(s, ptr::null_mut()), TACKY_STREAM_E_ARG);
            assert_eq!(tacky_stream_stats(s, ptr::null_mut()), TACKY_STREAM_E_ARG);
            tacky_stream_destroy(s);
        }
    }

    /// The limit is the handle's, set in any state (here before connect)
    /// and cleared by 0.
    #[test]
    fn the_server_limit_is_set_on_the_handle_and_cleared_by_zero() {
        unsafe {
            let s = tacky_stream_new(None, ptr::null_mut());
            assert_eq!((*s).stream.max_bytes(), None);
            assert_eq!(tacky_stream_set_max_bytes(s, 4096), TACKY_STREAM_OK);
            assert_eq!((*s).stream.max_bytes(), Some(4096));
            assert_eq!(tacky_stream_set_max_bytes(s, 0), TACKY_STREAM_OK);
            assert_eq!((*s).stream.max_bytes(), None);
            tacky_stream_destroy(s);
        }
    }

    #[test]
    fn a_handle_reads_as_its_stream_in_debug() {
        unsafe {
            let s = tacky_stream_new(None, ptr::null_mut());
            assert!(format!("{:?}", &*s).starts_with("tacky_stream { stream: "));
            tacky_stream_destroy(s);
        }
    }

    /// A proxy in the C config is the [`Config`]'s, its login with it.
    #[test]
    fn a_proxy_in_the_config_is_carried_with_its_login() {
        let c = tacky_stream_config_t {
            domain: tacky_str_t::of("example.org"),
            endpoint: 0,
            host: tacky_str_t::EMPTY,
            url: tacky_str_t::EMPTY,
            port: 0,
            direct_tls: 0,
            tls: 0,
            ca_pem: tacky_str_t::EMPTY,
            overrides: ptr::null(),
            n_overrides: 0,
            discover_websocket: 0,
            step_timeout_ms: 0,
            proxy_host: tacky_str_t::of("[::1]"),
            proxy_port: 9050,
            proxy_username: tacky_str_t::of("u"),
            proxy_password: tacky_str_t::of("p"),
            happy_eyeballs: 0,
            lang: tacky_str_t::EMPTY,
            public_only: 0,
        };
        // SAFETY: a config readable for the call.
        let cfg = unsafe { config_of(&c) }.unwrap();
        let p = cfg.proxy.expect("a proxy");
        assert_eq!((p.host.as_str(), p.port, p.username.as_str(), p.password.as_str()), ("::1", 9050, "u", "p"));
        let bad = tacky_str_t { p: b"\xff".as_ptr().cast(), len: 1 };
        // SAFETY: as above.
        assert!(unsafe { config_of(&tacky_stream_config_t { proxy_password: bad, ..c }) }.unwrap_err().contains("proxy_password"));
    }
}
