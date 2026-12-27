//! What the stream ABI's tests share: a client over `tacky_stream_*` (the C
//! functions, called as a host calls them, the wake counted), the relay of
//! examples/stream_relay.rs in-process, and a scripted server for the
//! cases where the server must misbehave on cue.

#![allow(dead_code, clippy::indexing_slicing)]

#[path = "../../examples/stream_relay.rs"]
pub mod relay;

use std::ffi::{CStr, c_int, c_void};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::ptr;
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use tacky_core::ffi::stream::*;
use tacky_core::view::{OwnedNode, tacky_str_t, tacky_trust_override_t};

pub use relay::{Mode, NS_RELAY, RelayConfig};

pub const T: Duration = Duration::from_secs(10);
pub const STREAMS: &str = "http://etherx.jabber.org/streams";
pub const FRAMING: &str = "urn:ietf:params:xml:ns:xmpp-framing";

pub const EV_OPEN: c_int = 1;
pub const EV_HEADER: c_int = 2;
pub const EV_ELEMENT: c_int = 3;
pub const EV_FOOTER: c_int = 4;
pub const EV_CERT: c_int = 5;
pub const EV_LOG: c_int = 6;
pub const EV_TRACE: c_int = 7;
pub const EV_CLOSED: c_int = 8;

pub const CLOSED_IO: c_int = 1;
pub const CLOSED_TLS: c_int = 2;
pub const CLOSED_CERT: c_int = 3;
pub const CLOSED_TIMEOUT: c_int = 4;
pub const CLOSED_RESOLVE: c_int = 5;
pub const CLOSED_EOF: c_int = 6;
pub const CLOSED_REFUSED: c_int = 7;
pub const CLOSED_OVERSIZE: c_int = 8;

pub const OK: c_int = 0;
pub const E_ARG: c_int = -1;
pub const E_STATE: c_int = -2;
pub const E_CLOSED: c_int = -3;
pub const E_LENGTH: c_int = -4;
pub const E_UNAVAILABLE: c_int = -5;

/// The link, copied out of the view.
#[derive(Debug, Clone, Default)]
pub struct LinkCopy {
    pub transport: String,
    pub host: String,
    pub endpoint_source: String,
    pub tls_version: String,
    pub cipher: String,
    pub port: u16,
    pub direct_tls: bool,
    pub encrypted: bool,
    pub exception: bool,
    pub pinned: bool,
    pub opened: bool,
    pub cert_subject: String,
    pub cert_sha256: [u8; 32],
}

/// A certificate report, copied.
#[derive(Debug, Clone)]
pub struct CertCopy {
    pub host: String,
    pub reason: String,
    pub detail: String,
    pub sha256: [u8; 32],
    pub not_after: i64,
}

/// One event, copied out of the views before the next poll.
#[derive(Debug, Clone)]
pub enum Ev {
    Open(LinkCopy),
    Header(OwnedNode),
    Element(OwnedNode),
    Footer(Option<OwnedNode>),
    Cert(CertCopy),
    Log(c_int, String),
    Trace(c_int, String),
    Closed(c_int, String),
}

impl Ev {
    pub fn is_log(&self) -> bool {
        matches!(self, Ev::Log(..) | Ev::Trace(..))
    }
}

pub fn s(t: &tacky_str_t) -> String {
    if t.len == 0 {
        return String::new();
    }
    // SAFETY: a view the library handed out, read before the next poll.
    let b = unsafe { std::slice::from_raw_parts(t.p.cast::<u8>(), t.len) };
    String::from_utf8(b.to_vec()).unwrap()
}

pub fn last_error() -> String {
    // SAFETY: the slot's pointer, never NULL.
    unsafe { CStr::from_ptr(tacky_core::ffi::err::tacky_stream_last_error()) }.to_string_lossy().into_owned()
}

/// How many times the wake ran, and a way to wait for the next.
#[derive(Default)]
pub struct Waker {
    pub count: Mutex<u64>,
    cv: Condvar,
}

unsafe extern "C" fn wake(ud: *mut c_void) {
    // SAFETY: the `Waker` the client boxed, alive until after destroy.
    let w = unsafe { &*(ud as *const Waker) };
    *w.count.lock().unwrap() += 1;
    w.cv.notify_all();
}

/// What a test dials.
#[derive(Debug, Clone)]
pub struct Cfg {
    pub domain: String,
    pub endpoint: c_int,
    pub host: String,
    pub url: String,
    pub port: u16,
    pub direct_tls: bool,
    pub tls: c_int,
    pub ca_pem: String,
    pub overrides: Vec<(String, String, i64, String)>,
    pub discover_websocket: bool,
    pub step_timeout_ms: u32,
    pub lang: String,
    pub public_only: bool,
}

impl Cfg {
    pub fn tcp(port: u16, tls: c_int) -> Cfg {
        Cfg {
            domain: "localhost".into(),
            endpoint: 1,
            host: "127.0.0.1".into(),
            url: String::new(),
            port,
            direct_tls: false,
            tls,
            ca_pem: String::new(),
            overrides: Vec::new(),
            discover_websocket: false,
            step_timeout_ms: 0,
            lang: String::new(),
            public_only: false,
        }
    }

    pub fn ws(url: String, tls: c_int) -> Cfg {
        Cfg { endpoint: 2, url, host: String::new(), port: 0, ..Cfg::tcp(0, tls) }
    }

    /// The config for a relay in `mode`, its certificate trusted.
    pub fn relay(r: &relay::Relay, mode: Mode, tls: c_int) -> Cfg {
        let mut c = match mode {
            Mode::Ws => Cfg::ws(format!("ws://127.0.0.1:{}/xmpp-websocket", r.port), tls),
            Mode::Wss => Cfg::ws(format!("wss://localhost:{}/xmpp-websocket", r.port), tls),
            _ => Cfg::tcp(r.port, tls),
        };
        c.direct_tls = mode == Mode::Direct;
        c.ca_pem = r.cert_pem.clone();
        c
    }
}

pub const TLS_REQUIRED: c_int = 0;
pub const TLS_PREFER: c_int = 1;
pub const TLS_NONE: c_int = 2;

/// A host of the ABI.
pub struct Client {
    pub s: *mut tacky_stream,
    pub waker: Box<Waker>,
}

impl Client {
    pub fn new() -> Client {
        let waker = Box::new(Waker::default());
        // SAFETY: `wake` callable from any thread with the boxed waker,
        // which outlives the handle (dropped after destroy).
        let s = unsafe { tacky_stream_new(Some(wake), (&*waker as *const Waker).cast_mut().cast()) };
        assert!(!s.is_null());
        Client { s, waker }
    }

    pub fn wakes(&self) -> u64 {
        *self.waker.count.lock().unwrap()
    }

    pub fn connect(&self, c: &Cfg) -> c_int {
        let ov: Vec<tacky_trust_override_t> = c
            .overrides
            .iter()
            .map(|(h, x, u, e)| tacky_trust_override_t { host: tacky_str_t::of(h), sha256_hex: tacky_str_t::of(x), ignore_until: *u, ignore_sha256_hex: tacky_str_t::of(e) })
            .collect();
        let cfg = tacky_stream_config_t {
            domain: tacky_str_t::of(&c.domain),
            endpoint: c.endpoint,
            host: tacky_str_t::of(&c.host),
            url: tacky_str_t::of(&c.url),
            port: c.port,
            direct_tls: c.direct_tls.into(),
            tls: c.tls,
            ca_pem: tacky_str_t::of(&c.ca_pem),
            overrides: if ov.is_empty() { ptr::null() } else { ov.as_ptr() },
            n_overrides: ov.len(),
            discover_websocket: c.discover_websocket.into(),
            step_timeout_ms: c.step_timeout_ms,
            proxy_host: tacky_str_t::EMPTY,
            proxy_port: 0,
            proxy_username: tacky_str_t::EMPTY,
            proxy_password: tacky_str_t::EMPTY,
            happy_eyeballs: 0,
            lang: tacky_str_t::of(&c.lang),
            public_only: c_int::from(c.public_only),
        };
        // SAFETY: a live handle and a config readable for the call.
        unsafe { tacky_stream_connect(self.s, &cfg) }
    }

    /// One poll, copied.
    pub fn poll(&self) -> Option<Ev> {
        let mut ev = std::mem::MaybeUninit::<tacky_stream_event_t>::zeroed();
        // SAFETY: a live handle, a writable event.
        let rc = unsafe { tacky_stream_poll(self.s, ev.as_mut_ptr()) };
        assert_eq!(rc, OK, "poll: {}", last_error());
        // SAFETY: filled by poll.
        let ev = unsafe { ev.assume_init() };
        // SAFETY (each arm): the pointers poll handed out, valid until the
        // next poll.
        Some(match ev.kind {
            0 => return None,
            EV_OPEN => Ev::Open(link_copy(unsafe { &*ev.link })),
            EV_HEADER => Ev::Header(unsafe { OwnedNode::from_view(ev.node) }),
            EV_ELEMENT => Ev::Element(unsafe { OwnedNode::from_view(ev.node) }),
            EV_FOOTER => Ev::Footer((!ev.node.is_null()).then(|| unsafe { OwnedNode::from_view(ev.node) })),
            EV_CERT => {
                let r = unsafe { &*ev.cert };
                Ev::Cert(CertCopy { host: s(&r.host), reason: s(&r.reason), detail: s(&r.detail), sha256: r.sha256, not_after: r.not_after })
            }
            EV_LOG => Ev::Log(ev.code, s(&ev.text)),
            EV_TRACE => Ev::Trace(ev.code, s(&ev.text)),
            EV_CLOSED => Ev::Closed(ev.code, s(&ev.text)),
            k => panic!("unknown event kind {k}"),
        })
    }

    /// Wait for the wake (or `left`), the way a host's loop does.
    pub fn wait(&self, seen: u64, left: Duration) {
        let g = self.waker.count.lock().unwrap();
        let _ = self.waker.cv.wait_timeout_while(g, left, |c| *c == seen).unwrap();
    }

    /// The next event `pred` takes, within `T`, and those it skipped.
    pub fn until(&self, mut pred: impl FnMut(&Ev) -> bool) -> (Ev, Vec<Ev>) {
        let deadline = Instant::now() + T;
        let mut skipped = Vec::new();
        loop {
            let seen = self.wakes();
            while let Some(ev) = self.poll() {
                if pred(&ev) {
                    return (ev, skipped);
                }
                skipped.push(ev);
            }
            let left = deadline.saturating_duration_since(Instant::now());
            assert!(!left.is_zero(), "no such event within {T:?}; skipped {skipped:?}");
            self.wait(seen, left);
        }
    }

    /// The next event that is not a log or trace line.
    pub fn next(&self) -> Ev {
        self.until(|e| !e.is_log()).0
    }

    pub fn expect_open(&self) -> LinkCopy {
        match self.next() {
            Ev::Open(l) => l,
            e => panic!("expected OPEN, got {e:?}"),
        }
    }

    pub fn expect_element(&self) -> OwnedNode {
        match self.next() {
            Ev::Element(n) => n,
            e => panic!("expected ELEMENT, got {e:?}"),
        }
    }

    pub fn expect_closed(&self) -> (c_int, String) {
        match self.until(|e| matches!(e, Ev::Closed(..))).0 {
            Ev::Closed(c, r) => (c, r),
            _ => unreachable!(),
        }
    }

    /// Open the stream: a client header in jabber:client (or `ns`).
    pub fn open_ns(&self, ns: &str) -> c_int {
        let h = OwnedNode::new("stream", STREAMS).attr("to", "localhost").attr("version", "1.0").attr("xmlns", ns);
        let v = h.view();
        // SAFETY: a live handle and a view readable for the call.
        unsafe { tacky_stream_open(self.s, v.root()) }
    }

    pub fn open(&self) -> c_int {
        self.open_ns("jabber:client")
    }

    /// Open and read the relay's header and features.
    pub fn open_and_read(&self) -> OwnedNode {
        assert_eq!(self.open(), OK, "{}", last_error());
        let h = match self.next() {
            Ev::Header(h) => h,
            e => panic!("expected HEADER, got {e:?}"),
        };
        let f = self.expect_element();
        assert_eq!(f.tag, "features");
        h
    }

    pub fn send(&self, n: &OwnedNode) -> (c_int, usize) {
        let v = n.view();
        let mut wire = 0usize;
        // SAFETY: a live handle, a view readable for the call.
        let rc = unsafe { tacky_stream_send(self.s, v.root(), &mut wire) };
        (rc, wire)
    }

    pub fn send_ok(&self, n: &OwnedNode) -> usize {
        let (rc, wire) = self.send(n);
        assert_eq!(rc, OK, "send: {}", last_error());
        wire
    }

    pub fn close(&self, polite: bool) -> c_int {
        // SAFETY: a live handle.
        unsafe { tacky_stream_close(self.s, polite.into()) }
    }

    pub fn binding(&self, kind: c_int) -> Result<Vec<u8>, c_int> {
        let mut n = 0usize;
        // SAFETY: a live handle; NULL out with 0 asks for the length.
        let rc = unsafe { tacky_stream_binding(self.s, kind, ptr::null_mut(), 0, &mut n) };
        if rc != E_LENGTH {
            return Err(rc);
        }
        let mut out = vec![0u8; n];
        // SAFETY: `out` writable for `n` bytes.
        let rc = unsafe { tacky_stream_binding(self.s, kind, out.as_mut_ptr(), out.len(), &mut n) };
        if rc != OK {
            return Err(rc);
        }
        Ok(out)
    }

    pub fn stats(&self) -> tacky_stream_stats_t {
        let mut st = tacky_stream_stats_t::default();
        // SAFETY: a live handle, a writable struct.
        assert_eq!(unsafe { tacky_stream_stats(self.s, &mut st) }, OK);
        st
    }
}

impl Drop for Client {
    fn drop(&mut self) {
        // SAFETY: the handle, freed once; the waker outlives it.
        unsafe { tacky_stream_destroy(self.s) };
    }
}

pub fn link_copy(l: &tacky_stream_link_t) -> LinkCopy {
    LinkCopy {
        transport: s(&l.transport),
        host: s(&l.host),
        endpoint_source: s(&l.endpoint_source),
        tls_version: s(&l.tls_version),
        cipher: s(&l.cipher),
        port: l.port,
        direct_tls: l.direct_tls != 0,
        encrypted: l.encrypted != 0,
        exception: l.exception != 0,
        pinned: l.pinned != 0,
        opened: l.opened != 0,
        cert_subject: s(&l.certificate.subject),
        cert_sha256: l.certificate.sha256,
    }
}

/// An element of the relay's commands.
pub fn cmd(name: &str) -> OwnedNode {
    OwnedNode::new(name, NS_RELAY)
}

pub fn message(id: &str, body: &str) -> OwnedNode {
    OwnedNode::new("message", "jabber:client").attr("id", id).attr("to", "you@localhost").child(OwnedNode::new("body", "").text(body))
}

/// An attribute's value in a copied node.
pub fn attr<'a>(n: &'a OwnedNode, name: &str) -> Option<&'a str> {
    n.attrs.iter().find(|(ns, a, _)| ns.is_empty() && a == name).map(|(_, _, v)| v.as_str())
}

/// A relay in echo mode, and a client connected to it, OPEN read.
pub fn echo(mode: Mode, tls: c_int) -> (relay::Relay, Client, LinkCopy) {
    let r = relay::spawn(RelayConfig::echo(mode));
    let c = Client::new();
    assert_eq!(c.connect(&Cfg::relay(&r, mode, tls)), OK, "{}", last_error());
    let l = c.expect_open();
    (r, c, l)
}

pub fn hexs(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

// ---------------------------------------------------------------------------
// A scripted server

pub fn listener() -> (TcpListener, u16) {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    (l, port)
}

/// The server's end of the connection, in either framing.
pub enum Sock {
    Tcp(TcpStream),
    Ws(Box<tungstenite::WebSocket<TcpStream>>),
}

/// What the client sent and the server has not yet waited past.
pub struct Wire {
    pub sock: Sock,
    pub seen: String,
}

impl Wire {
    /// Accept one client on `l`, as a WebSocket when `framed`.
    pub fn accept(l: &TcpListener, framed: bool) -> Self {
        let (tcp, _) = l.accept().unwrap();
        let sock = if framed {
            let unlimited = tungstenite::protocol::WebSocketConfig::default().max_frame_size(None).max_message_size(None);
            let ws = tungstenite::accept_hdr_with_config(
                tcp,
                |_req: &tungstenite::handshake::server::Request, mut res: tungstenite::handshake::server::Response| {
                    res.headers_mut().insert("Sec-WebSocket-Protocol", tungstenite::http::HeaderValue::from_static("xmpp"));
                    Ok(res)
                },
                Some(unlimited),
            )
            .unwrap();
            Sock::Ws(Box::new(ws))
        } else {
            Sock::Tcp(tcp)
        };
        Self { sock, seen: String::new() }
    }

    pub fn tcp(&self) -> &TcpStream {
        match &self.sock {
            Sock::Tcp(t) => t,
            Sock::Ws(ws) => ws.get_ref(),
        }
    }

    /// More of what the client sent; false once it is gone.
    pub fn read_some(&mut self) -> bool {
        match &mut self.sock {
            Sock::Tcp(t) => {
                let mut buf = vec![0u8; 256 * 1024];
                match t.read(&mut buf) {
                    Ok(0) | Err(_) => false,
                    Ok(n) => {
                        self.seen.push_str(&String::from_utf8_lossy(&buf[..n]));
                        true
                    }
                }
            }
            Sock::Ws(ws) => match ws.read() {
                Ok(tungstenite::Message::Text(t)) => {
                    self.seen.push_str(t.as_str());
                    true
                }
                Ok(tungstenite::Message::Close(_)) | Err(_) => false,
                Ok(_) => true,
            },
        }
    }

    /// Read until `needle` has arrived, and forget everything up to it.
    pub fn wait_for(&mut self, needle: &str) {
        loop {
            if let Some(at) = self.seen.find(needle) {
                self.seen.drain(..at + needle.len());
                return;
            }
            let keep = self.seen.len().saturating_sub(needle.len());
            let keep = (keep..=self.seen.len()).find(|i| self.seen.is_char_boundary(*i)).unwrap_or(0);
            self.seen.drain(..keep);
            assert!(self.read_some(), "the client went before sending {needle:?}");
        }
    }

    /// Read until `needle` has arrived; everything read up to it.
    pub fn read_until(&mut self, needle: &str) -> String {
        let mut all = String::new();
        loop {
            if let Some(at) = self.seen.find(needle) {
                all.push_str(&self.seen[..at + needle.len()]);
                self.seen.drain(..at + needle.len());
                return all;
            }
            assert!(self.read_some(), "the client went before sending {needle:?}");
        }
    }

    pub fn send(&mut self, xml: &str) {
        match &mut self.sock {
            Sock::Tcp(t) => t.write_all(xml.as_bytes()).unwrap(),
            Sock::Ws(ws) => ws.send(tungstenite::Message::Text(xml.into())).unwrap(),
        }
    }

    /// The client's stream opened and answered with empty features.
    pub fn answer_open(&mut self) {
        match self.sock {
            Sock::Tcp(_) => {
                self.wait_for("<stream:stream");
                self.send(&format!(
                    "<?xml version='1.0'?><stream:stream xmlns='jabber:client' xmlns:stream='{STREAMS}' \
                     id='s1' from='localhost' version='1.0'><stream:features/>"
                ));
            }
            Sock::Ws(_) => {
                self.wait_for("<open ");
                self.send(&format!("<open xmlns='{FRAMING}' from='localhost' id='s1' version='1.0'/>"));
                self.send(&format!("<stream:features xmlns:stream='{STREAMS}'/>"));
            }
        }
    }

    pub fn footer(&self) -> String {
        match self.sock {
            Sock::Tcp(_) => "</stream:stream>".to_owned(),
            Sock::Ws(_) => format!("<close xmlns='{FRAMING}'/>"),
        }
    }

    /// Read until the client is gone.
    pub fn until_gone(&mut self) {
        while self.read_some() {
            let keep = self.seen.len().saturating_sub(64);
            let keep = (keep..=self.seen.len()).find(|i| self.seen.is_char_boundary(*i)).unwrap_or(0);
            self.seen.drain(..keep);
        }
    }
}

/// A client on a scripted plain server (TLS NONE), its stream open and
/// the server's header and features read.
pub fn scripted(port: u16, framed: bool) -> Client {
    let c = Client::new();
    let cfg = if framed { Cfg::ws(format!("ws://127.0.0.1:{port}/xmpp-websocket"), TLS_NONE) } else { Cfg::tcp(port, TLS_NONE) };
    assert_eq!(c.connect(&cfg), OK);
    c.expect_open();
    c.open_and_read();
    c
}

/// Accepts one connection, reads and never answers; when the client let the
/// socket go, or `None` if it still held it after `T`.
pub fn stall_one(l: TcpListener) -> std::thread::JoinHandle<Option<Instant>> {
    stall_one_told(l).1
}

/// `stall_one`, telling when it has the connection: a client let go before
/// that never comes, and the accept waits for ever.
pub fn stall_one_told(l: TcpListener) -> (std::sync::mpsc::Receiver<()>, std::thread::JoinHandle<Option<Instant>>) {
    let (tell, taken) = std::sync::mpsc::channel();
    let server = std::thread::spawn(move || {
        let (mut sock, _) = l.accept().unwrap();
        let _ = tell.send(());
        sock.set_read_timeout(Some(T)).unwrap();
        let mut buf = [0u8; 4096];
        loop {
            match sock.read(&mut buf) {
                Ok(0) => return Some(Instant::now()),
                Ok(_) => {}
                Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {
                    return None;
                }
                Err(_) => return Some(Instant::now()),
            }
        }
    });
    (taken, server)
}

/// A port nothing listens on. A fixed low one, a few in turn: one the kernel
/// had just given out and taken back may go to a neighbour's listener.
pub fn closed_port() -> u16 {
    use std::sync::atomic::{AtomicU16, Ordering};
    static TURN: AtomicU16 = AtomicU16::new(0);
    2 + TURN.fetch_add(1, Ordering::Relaxed) % 5
}

/// Keep the relay's `Arc`s alive in tests that only need the port.
pub fn hold<T>(_: &T) {}

pub fn hold_arc<T>(_: &Arc<T>) {}

/// A loopback port whose connects hang: a listener cut to a backlog of 0
/// (Linux keeps one connection in it) and filled, so the kernel drops every
/// further SYN and a connect waits for its own bound, as on a route that
/// swallows packets. The listener and the connection filling it are kept
/// alive with the port. None where the queue does not fill (another
/// kernel): a test that needs a stall passes over it then.
#[cfg(target_os = "linux")]
pub fn stalled_port() -> Option<(TcpListener, Vec<std::net::TcpStream>, u16)> {
    use std::os::fd::AsRawFd;
    let (l, port) = listener();
    // SAFETY: listen(2) again on a listening socket we own changes its backlog.
    if unsafe { libc::listen(l.as_raw_fd(), 0) } != 0 {
        return None;
    }
    let mut fill = Vec::new();
    for _ in 0..4 {
        if let Ok(s) = std::net::TcpStream::connect_timeout(&format!("127.0.0.1:{port}").parse().unwrap(), Duration::from_millis(200)) {
            fill.push(s);
        } else {
            return Some((l, fill, port));
        }
    }
    None
}
