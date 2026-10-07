//! One connection: the host's [`Stream`] handle and the I/O thread under it.
//!
//! # Threads
//!
//! The I/O thread owns the socket. It resolves and walks the candidates
//! (SRV targets, a named host, a WebSocket, XEP-0156's `wss://` last), runs
//! the STARTTLS preamble to `<proceed/>` and the TLS handshake inside the
//! walk, and then moves bytes: what it reads goes, decrypted and unparsed,
//! into the handle's queue; what the host sends comes out of the handle's
//! outbox. It never parses the stream and never touches the handle once
//! the host has let go of it.
//!
//! The host's thread parses, in [`Stream::poll`], with the bounded reader
//! of `tacky_xmpp::xmlstream`, so [`Stream::open`] (the header, and every
//! RFC 6120 §4.3.3 restart) resets the reader exactly at the element
//! boundary and keeps whatever followed the element that asked for it.
//!
//! # The wake
//!
//! The host's wake runs on the I/O thread when the queue goes from nothing
//! to something, and again only after [`Stream::poll`] has once answered
//! nothing: one wake per batch, never a storm. Every call goes through a
//! gate (a mutex holding the callback) which [`Drop`] empties, waiting for
//! a call in flight, so the wake never runs once the handle is gone -- the
//! discipline of the runner's gate in tacky-xmpp and of core/host.rs. The
//! thread itself is not joined: it may be inside a connect that takes
//! seconds to fail; the drop cuts its socket and it ends on its own.
//!
//! # Back-pressure
//!
//! The queue holds at most [`INPUT_CAP`] unparsed bytes; past it the
//! thread stops reading the socket until a poll takes some, and TCP's own
//! window does the rest.

use std::collections::VecDeque;
use std::net::TcpStream;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use minidom::Element;
use tacky_xmpp::certtrust::CertReport;
use tacky_xmpp::error::Error;
use tacky_xmpp::srv::SrvLookup;
use tacky_xmpp::transport::{Endpoint as Candidate, TlsTrust, Transport};
use tacky_xmpp::wakeup::{self, Wakeup};
use tacky_xmpp::xmlstream::{Framing, Incoming, NS_CLIENT, NS_COMPONENT, NS_FRAMING, NS_STREAM, Reader};

/// How long a polite close waits for the server's footer (the runner's
/// `CLOSE_GRACE`).
pub const CLOSE_GRACE: Duration = Duration::from_secs(2);

/// Unparsed input the queue holds before the thread stops reading.
pub const INPUT_CAP: usize = 1 << 20;

/// The default of each connect step: a TCP connect, the preamble, a
/// handshake (`transport::CONNECT_TIMEOUT`).
pub const STEP_TIMEOUT: Duration = Duration::from_secs(10);

const NS_TLS: &str = "urn:ietf:params:xml:ns:xmpp-tls";
const NS_XML: &str = "http://www.w3.org/XML/1998/namespace";

/// Where to connect.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Endpoint {
    /// Look the domain up: SRV (`_xmpps-client`, `_xmpp-client`), then the
    /// domain on 5222.
    Srv,
    /// A named host: TLS from the first byte with `direct_tls`, else
    /// STARTTLS as the policy says. Port 0 is 5222, or 5223 with direct TLS.
    Tcp {
        /// The host to dial.
        host: String,
        /// The port; 0 for the default.
        port: u16,
        /// XEP-0368 direct TLS.
        direct_tls: bool,
    },
    /// RFC 7395: `ws://` or `wss://`.
    WebSocket {
        /// The URL.
        url: String,
    },
}

/// What the connection does about TLS.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TlsPolicy {
    /// STARTTLS or direct TLS, or no stream.
    Required,
    /// STARTTLS when offered; features without it are handed over in the
    /// clear (the core's header then counts as the host's first open).
    Prefer,
    /// Plain TCP: components and tests.
    None,
}

/// What [`Stream::connect`] dials.
#[derive(Debug, Clone)]
pub struct Config {
    /// The XMPP domain: SNI, the certificate's name, the SRV lookup, the
    /// preamble's `to`.
    pub domain: String,
    /// Where.
    pub endpoint: Endpoint,
    /// TLS policy.
    pub tls: TlsPolicy,
    /// Roots, pins and exceptions.
    pub trust: TlsTrust,
    /// For [`Endpoint::Srv`]: try XEP-0156's `wss://` once every TCP
    /// candidate failed.
    pub discover_websocket: bool,
    /// Each connect step's bound.
    pub step_timeout: Duration,
    /// Tests: SRV answers in place of DNS.
    #[doc(hidden)]
    pub srv_lookup: Option<SrvLookup>,
    /// Tests: where host-meta is fetched from in place of
    /// `https://<domain>:443/`.
    #[doc(hidden)]
    pub host_meta_at: Option<(String, u16)>,
}

impl Config {
    /// A config for `domain` at `endpoint` with `tls`, the platform's roots
    /// and the default step timeout.
    pub fn new(domain: impl Into<String>, endpoint: Endpoint, tls: TlsPolicy) -> Self {
        Self {
            domain: domain.into(),
            endpoint,
            tls,
            trust: TlsTrust::native(),
            discover_websocket: false,
            step_timeout: STEP_TIMEOUT,
            srv_lookup: None,
            host_meta_at: None,
        }
    }
}

/// Why the connection ended; the numbers are `TACKY_STREAM_CLOSED_*`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum ClosedCode {
    /// A socket error, or the reader's bounds breached.
    Io = 1,
    /// The handshake or a record failed, or TLS was required and not to be had.
    Tls = 2,
    /// The certificate was refused (a [`Event::Cert`] came first).
    Cert = 3,
    /// A step outlived its timeout.
    Timeout = 4,
    /// No address for the domain.
    Resolve = 5,
    /// The connection ended: the server's EOF, or the host's close.
    Eof = 6,
    /// Every candidate refused the connection.
    Refused = 7,
}

/// A LOG event's level; the numbers are `TACKY_STREAM_LOG_*`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum LogLevel {
    /// Error.
    Error = 1,
    /// Warning.
    Warn = 2,
    /// Information.
    Info = 3,
    /// Debugging detail.
    Debug = 4,
}

/// A TRACE event's direction; the numbers are `TACKY_STREAM_TRACE_*`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum TraceDir {
    /// From the server.
    In = 0,
    /// To the server.
    Out = 1,
}

/// What the connection is, as `tacky_stream_link_t` reports it.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Link {
    /// `tcp` or `websocket`.
    pub transport: &'static str,
    /// The host connected to.
    pub host: String,
    /// The port.
    pub port: u16,
    /// `srv`, `host-meta` or `manual`.
    pub endpoint_source: &'static str,
    /// `TLSv1.3`, `TLSv1.2` or "".
    pub tls_version: String,
    /// The cipher suite as rustls names it, or "".
    pub cipher: String,
    /// TLS from the first byte.
    pub direct_tls: bool,
    /// Under TLS.
    pub encrypted: bool,
    /// The certificate passed only by the user's exception.
    pub exception: bool,
    /// The certificate is one the user pinned.
    pub pinned: bool,
    /// The leaf's facts (reason and detail empty), under TLS.
    pub certificate: Option<CertReport>,
    /// The core wrote the client's header itself and read the server's
    /// header and features in the clear (PREFER, no `<starttls/>` offered):
    /// that HEADER and features ELEMENT follow OPEN, and the host's next
    /// [`Stream::open`] is the ordinary restart.
    pub opened: bool,
}

/// One event, in the order the connection produced it.
#[derive(Debug, Clone)]
pub enum Event {
    /// Connected and secured.
    Open(Link),
    /// The server's stream header, its content namespace as `xmlns`.
    Header(Header),
    /// One top-level element, as the wire has it: the component mapping is
    /// the view's ([`Stream::component`]).
    Element(Element),
    /// The server closed its stream: a WebSocket's `<close/>`, else none.
    Footer(Option<Element>),
    /// A certificate was refused.
    Cert(CertReport),
    /// A line of the core's log.
    Log(LogLevel, String),
    /// The preamble the core spoke itself, for a console.
    Trace(TraceDir, String),
    /// The end.
    Closed(ClosedCode, String),
}

/// A refused call; the variants are `TACKY_STREAM_E_*`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StreamError {
    /// A value the call does not take.
    Arg(String),
    /// Not in this state.
    State(String),
    /// The connection has ended.
    Closed,
    /// No such binding here.
    Unavailable(String),
}

impl core::fmt::Display for StreamError {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::Arg(m) | Self::State(m) | Self::Unavailable(m) => f.write_str(m),
            Self::Closed => f.write_str("the connection has ended"),
        }
    }
}

/// A stream header, either way: the server's (HEADER) and the one the host
/// writes ([`Stream::open`], which reads only the attributes). The
/// attributes are `(namespace, name, value)`, the namespace "" for an
/// unqualified one; an unqualified `xmlns` is the stream's content
/// namespace, the one attribute that declares one.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Header {
    /// `stream` or `open`.
    pub tag: String,
    /// `http://etherx.jabber.org/streams` or the framing namespace.
    pub ns: String,
    /// The attributes.
    pub attrs: Vec<(String, String, String)>,
}

impl Header {
    /// The value of the unqualified attribute `name`.
    pub fn attr(&self, name: &str) -> Option<&str> {
        self.attrs.iter().find(|(ns, n, _)| ns.is_empty() && n == name).map(|(_, _, v)| v.as_str())
    }
}

/// The channel bindings of a secured connection, zeroed when dropped.
#[derive(Default)]
pub struct Bindings {
    /// RFC 9266 `tls-exporter` (TLS 1.3).
    pub exporter: Option<Vec<u8>>,
    /// The same label over TLS 1.2 with the extended master secret.
    pub tls12_exporter: Option<Vec<u8>>,
    /// RFC 5929 `tls-server-end-point`.
    pub end_point: Option<Vec<u8>>,
}

impl core::fmt::Debug for Bindings {
    // Never the bytes (§4.14 of the old crate: no credential in Debug).
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Bindings")
            .field("exporter", &self.exporter.is_some())
            .field("tls12_exporter", &self.tls12_exporter.is_some())
            .field("end_point", &self.end_point.is_some())
            .finish()
    }
}

impl Drop for Bindings {
    fn drop(&mut self) {
        for v in [&mut self.exporter, &mut self.tls12_exporter, &mut self.end_point].into_iter().flatten() {
            v.iter_mut().for_each(|b| *b = 0);
        }
    }
}

/// Counters, as `tacky_stream_stats_t`.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Stats {
    /// Plaintext bytes read.
    pub bytes_in: u64,
    /// Plaintext bytes written.
    pub bytes_out: u64,
    /// [`now_ms`] of the last read; 0 none yet.
    pub last_read_ms: u64,
    /// Bytes the host sent that are not on the wire yet.
    pub queued_out: u64,
}

/// Milliseconds on the monotonic clock, from an origin of this process's
/// choosing (never 0).
pub fn now_ms() -> u64 {
    crate::ffi::err::now_ms()
}

// ---------------------------------------------------------------------------
// What the two threads share

enum Item {
    Event(Event),
    /// Unparsed input, in order with the events.
    Bytes(Vec<u8>),
    /// Connected: the link, and the preamble's input when the core's header
    /// opened the stream in the clear (PREFER, no STARTTLS).
    Opened { link: Link, websocket: bool, clear: bool },
}

enum Op {
    /// One element (one WebSocket frame), or a header.
    Frame(Vec<u8>),
    /// Write what precedes, then the footer when `footer`, wait for the
    /// server's, and close.
    Close { footer: bool },
}

#[derive(Default)]
struct Shared {
    items: VecDeque<Item>,
    /// Bytes in `items`.
    buffered: usize,
    /// The thread stopped reading at the cap and waits to be told.
    stalled: bool,
    /// The next push fires the wake.
    armed: bool,
    /// A Closed is queued: nothing is pushed after it.
    ended: bool,
    /// The host let go (close(0), destroy, a reader failure): the thread
    /// stops, delivering nothing.
    cut: bool,
    ops: VecDeque<Op>,
    queued_out: u64,
    /// The socket, so another thread can cut a blocked read short.
    tcp: Option<TcpStream>,
    io_wake: Option<Arc<Wakeup>>,
    bindings: Bindings,
    bytes_in: u64,
    bytes_out: u64,
    last_read_ms: u64,
}

type WakeFn = Box<dyn Fn() + Send + Sync>;

struct Inner {
    shared: Mutex<Shared>,
    /// The host's wake, only ever called with this lock held; emptied by
    /// the handle's drop, which waits for a call in flight.
    gate: Mutex<Option<WakeFn>>,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

impl Inner {
    /// Queue items from the I/O thread, firing the wake when the queue was
    /// drained to nothing. False when the host has let go or the end is
    /// already queued: the thread is to stop.
    fn push(&self, items: Vec<Item>) -> bool {
        let fire = {
            let mut g = lock(&self.shared);
            if g.ended || g.cut {
                return false;
            }
            for it in items {
                match &it {
                    Item::Bytes(b) => g.buffered += b.len(),
                    Item::Event(Event::Closed(..)) => g.ended = true,
                    _ => {}
                }
                g.items.push_back(it);
            }
            std::mem::take(&mut g.armed)
        };
        if fire {
            self.fire();
        }
        true
    }

    fn fire(&self) {
        let g = lock(&self.gate);
        if let Some(f) = &*g {
            f();
        }
    }

    /// The host lets go: the thread stops at its next look, a blocked read
    /// returns at once.
    fn cut(&self) {
        let mut g = lock(&self.shared);
        g.cut = true;
        g.ended = true;
        if let Some(tcp) = g.tcp.take() {
            let _ = tcp.shutdown(std::net::Shutdown::Both);
        }
        if let Some(w) = &g.io_wake {
            w.signal();
        }
    }
}

// ---------------------------------------------------------------------------
// The handle

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum State {
    Idle,
    Connecting,
    Open,
    /// close() was called; CLOSED not polled yet.
    Closing,
    /// CLOSED was polled.
    Done,
}

/// One connection, on the host's thread.
pub struct Stream {
    inner: Arc<Inner>,
    state: State,
    reader: Option<Reader>,
    /// The reader has input it has not been asked about since.
    dirty: bool,
    framing: Framing,
    /// A header went out (the host's, or the core's in the clear).
    opened: bool,
    /// `jabber:component:accept` maps to and from `jabber:client`.
    component: bool,
    link: Option<Link>,
}

impl core::fmt::Debug for Stream {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Stream")
            .field("state", &self.state)
            .field("framing", &self.framing)
            .field("opened", &self.opened)
            .finish_non_exhaustive()
    }
}

impl Default for Stream {
    fn default() -> Self {
        Self::new(None)
    }
}

impl Stream {
    /// A handle, not connected. `wake` runs on the I/O thread; see the
    /// module documentation for when, and what it may do (nudge the host's
    /// loop, nothing else).
    pub fn new(wake: Option<WakeFn>) -> Self {
        Self {
            inner: Arc::new(Inner {
                shared: Mutex::new(Shared { armed: true, ..Shared::default() }),
                gate: Mutex::new(wake),
            }),
            state: State::Idle,
            reader: None,
            dirty: false,
            framing: Framing::Open,
            opened: false,
            component: false,
            link: None,
        }
    }

    fn ended(&self) -> bool {
        matches!(self.state, State::Closing | State::Done) || lock(&self.inner.shared).ended
    }

    /// Start the connection on a thread of its own; the outcome arrives as
    /// [`Event::Open`] or [`Event::Closed`]. Once per handle.
    ///
    /// # Errors
    ///
    /// [`StreamError::State`] on a second call, [`StreamError::Arg`] for a
    /// config that cannot work.
    pub fn connect(&mut self, cfg: Config) -> Result<(), StreamError> {
        if self.state != State::Idle {
            return Err(StreamError::State("connect: once per handle".into()));
        }
        if cfg.domain.is_empty() {
            return Err(StreamError::Arg("connect: no domain".into()));
        }
        match &cfg.endpoint {
            Endpoint::Tcp { host, .. } if host.is_empty() => {
                return Err(StreamError::Arg("connect: a TCP endpoint without a host".into()));
            }
            Endpoint::WebSocket { url } if url.is_empty() => {
                return Err(StreamError::Arg("connect: a WebSocket endpoint without a url".into()));
            }
            _ => {}
        }
        let wake = Wakeup::new().map_err(|e| StreamError::State(format!("connect: {e}")))?;
        let wake = Arc::new(wake);
        lock(&self.inner.shared).io_wake = Some(wake.clone());
        self.state = State::Connecting;
        let ctx = Ctx { inner: self.inner.clone(), cfg, wake };
        let spawned = std::thread::Builder::new().name("tacky-stream".into()).spawn(move || run(ctx));
        if let Err(e) = spawned {
            self.inner.push(vec![Item::Event(Event::Closed(ClosedCode::Io, format!("spawning the I/O thread: {e}")))]);
        }
        Ok(())
    }

    /// The next event, or `None` when nothing waits (which re-arms the
    /// wake). `None` for ever once [`Event::Closed`] has been returned.
    pub fn poll(&mut self) -> Option<Event> {
        if self.state == State::Done {
            return None;
        }
        loop {
            if self.dirty {
                if let Some(ev) = self.parse() {
                    return Some(ev);
                }
            }
            let item = {
                let mut g = lock(&self.inner.shared);
                match g.items.pop_front() {
                    Some(it) => {
                        if let Item::Bytes(b) = &it {
                            g.buffered -= b.len();
                            if g.stalled && g.buffered < INPUT_CAP {
                                g.stalled = false;
                                if let Some(w) = &g.io_wake {
                                    w.signal();
                                }
                            }
                        }
                        it
                    }
                    None => {
                        g.armed = true;
                        return None;
                    }
                }
            };
            match item {
                Item::Bytes(b) => {
                    if let Some(r) = self.reader.as_mut() {
                        r.feed(&b);
                        self.dirty = true;
                    }
                }
                Item::Opened { link, websocket, clear } => {
                    self.framing = if websocket { Framing::Framed } else { Framing::Open };
                    self.reader = Some(Reader::new(self.framing));
                    self.opened = clear;
                    self.link = Some(link.clone());
                    if self.state == State::Connecting {
                        self.state = State::Open;
                    }
                    return Some(Event::Open(link));
                }
                Item::Event(ev) => {
                    if matches!(ev, Event::Closed(..)) {
                        self.state = State::Done;
                        self.reader = None;
                        self.dirty = false;
                    }
                    return Some(ev);
                }
            }
        }
    }

    /// One step of the reader; `None` when it wants more input.
    fn parse(&mut self) -> Option<Event> {
        let r = self.reader.as_mut()?;
        match r.next() {
            Ok(Some(Incoming::Header(h))) => Some(Event::Header(header_event(&h, self.framing))),
            Ok(Some(Incoming::Stanza(el))) => Some(Event::Element(el)),
            Ok(Some(Incoming::Closed)) => Some(Event::Footer(match self.framing {
                Framing::Framed => Some(Element::builder("close", NS_FRAMING).build()),
                Framing::Open => None,
            })),
            Ok(Some(Incoming::Redirect(uri))) => {
                Some(Event::Footer(Some(Element::builder("close", NS_FRAMING).attr(nc("see-other-uri"), uri).build())))
            }
            Ok(None) => {
                self.dirty = false;
                None
            }
            Err(e) => {
                // The reader's bounds, or input that is not XML: the end of
                // the connection, never of the process. What was queued
                // behind it goes with it.
                self.inner.cut();
                lock(&self.inner.shared).items.clear();
                self.reader = None;
                self.dirty = false;
                self.state = State::Done;
                Some(Event::Closed(ClosedCode::Io, e.to_string()))
            }
        }
    }

    /// Write a stream header and restart the reader at the element
    /// boundary, keeping the input not yet parsed. Answers the bytes it
    /// took on the wire.
    ///
    /// # Errors
    ///
    /// [`StreamError::State`] before OPEN, [`StreamError::Closed`] after the
    /// end, [`StreamError::Arg`] for an attribute the header cannot carry.
    pub fn open(&mut self, header: &Header) -> Result<usize, StreamError> {
        self.writable("open")?;
        let mut content = NS_CLIENT.to_owned();
        let mut attrs = String::new();
        for (ns, name, value) in &header.attrs {
            if ns.is_empty() && name == "xmlns" {
                content.clone_from(value);
                continue;
            }
            let shown = if ns.is_empty() {
                if rxml::NcName::try_from(name.as_str()).is_err() {
                    return Err(StreamError::Arg(format!("open: {name:?} is not an attribute name")));
                }
                name.clone()
            } else if ns == NS_XML && rxml::NcName::try_from(name.as_str()).is_ok() {
                format!("xml:{name}")
            } else {
                return Err(StreamError::Arg(format!("open: a header attribute in {ns}")));
            };
            attrs.push_str(&format!(" {shown}='{}'", escape(value).map_err(StreamError::Arg)?));
        }
        let content_esc = escape(&content).map_err(StreamError::Arg)?;
        let text = match self.framing {
            Framing::Open => format!(
                "<?xml version='1.0'?><stream:stream xmlns='{content_esc}' xmlns:stream='{NS_STREAM}'{attrs}>"
            ),
            Framing::Framed => format!("<open xmlns='{NS_FRAMING}'{attrs}/>"),
        };
        self.component = content == NS_COMPONENT;
        if let Some(r) = self.reader.as_mut() {
            r.restart();
            self.dirty = true;
        }
        self.opened = true;
        let len = text.len();
        self.queue(Op::Frame(text.into_bytes()));
        Ok(len)
    }

    /// Write one element (one WebSocket frame), as it is: the component
    /// mapping is the view's ([`Stream::component`]). Answers the bytes it
    /// took on the wire.
    ///
    /// # Errors
    ///
    /// [`StreamError::State`] before the first open, [`StreamError::Closed`]
    /// after the end, [`StreamError::Arg`] for an element the writer
    /// refuses (nothing is written then).
    pub fn send(&mut self, el: &Element) -> Result<usize, StreamError> {
        self.writable("send")?;
        if !self.opened {
            return Err(StreamError::State("send: the stream is not open".into()));
        }
        let mut out = Vec::new();
        el.write_to(&mut out).map_err(|e| StreamError::Arg(format!("send: {e}")))?;
        let len = out.len();
        self.queue(Op::Frame(out));
        Ok(len)
    }

    fn writable(&self, what: &str) -> Result<(), StreamError> {
        if self.ended() {
            return Err(StreamError::Closed);
        }
        if self.state != State::Open {
            return Err(StreamError::State(format!("{what}: not connected yet")));
        }
        Ok(())
    }

    fn queue(&self, op: Op) {
        let mut g = lock(&self.inner.shared);
        if let Op::Frame(b) = &op {
            g.queued_out += b.len() as u64;
        }
        g.ops.push_back(op);
        if let Some(w) = &g.io_wake {
            w.signal();
        }
    }

    /// End the connection: `polite` writes the footer and waits up to
    /// [`CLOSE_GRACE`] for the server's; otherwise the socket is cut at
    /// once and what was not polled yet is dropped. [`Event::Closed`]
    /// follows either way.
    ///
    /// # Errors
    ///
    /// [`StreamError::State`] before connect, [`StreamError::Closed`] after
    /// the end.
    pub fn close(&mut self, polite: bool) -> Result<(), StreamError> {
        match self.state {
            State::Idle => return Err(StreamError::State("close: not connected".into())),
            State::Closing | State::Done => return Err(StreamError::Closed),
            _ if lock(&self.inner.shared).ended => return Err(StreamError::Closed),
            _ => {}
        }
        if polite && self.state == State::Open {
            self.state = State::Closing;
            self.queue(Op::Close { footer: self.opened });
            return Ok(());
        }
        self.state = State::Closing;
        self.inner.cut();
        self.reader = None;
        self.dirty = false;
        let fire = {
            let mut g = lock(&self.inner.shared);
            g.items.clear();
            g.buffered = 0;
            g.items.push_back(Item::Event(Event::Closed(ClosedCode::Eof, "closed by the host".into())));
            std::mem::take(&mut g.armed)
        };
        if fire {
            self.inner.fire();
        }
        Ok(())
    }

    /// The channel binding `kind` (`TACKY_STREAM_CB_*`: 1 exporter, 2 the
    /// TLS 1.2 exporter, 3 end-point).
    ///
    /// # Errors
    ///
    /// [`StreamError::Arg`] for an unknown kind, [`StreamError::State`]
    /// before OPEN, [`StreamError::Closed`] after the end,
    /// [`StreamError::Unavailable`] for one this connection has not.
    pub fn binding(&self, kind: i32) -> Result<Vec<u8>, StreamError> {
        if !(1..=3).contains(&kind) {
            return Err(StreamError::Arg(format!("binding: no such type {kind}")));
        }
        if self.ended() {
            return Err(StreamError::Closed);
        }
        if self.state != State::Open {
            return Err(StreamError::State("binding: not connected yet".into()));
        }
        let g = lock(&self.inner.shared);
        let b = &g.bindings;
        let (v, name) = match kind {
            1 => (&b.exporter, "tls-exporter (TLS 1.3)"),
            2 => (&b.tls12_exporter, "the TLS 1.2 exporter"),
            _ => (&b.end_point, "tls-server-end-point"),
        };
        v.clone().ok_or_else(|| StreamError::Unavailable(format!("binding: this connection has no {name}")))
    }

    /// Whether the host's last header declared `jabber:component:accept`:
    /// the stream's elements are then mapped to and from `jabber:client`
    /// (XEP-0114), which the view does while converting.
    pub fn component(&self) -> bool {
        self.component
    }

    /// The link, once OPEN has been polled.
    pub fn link(&self) -> Option<&Link> {
        self.link.as_ref()
    }

    /// The counters.
    pub fn stats(&self) -> Stats {
        let g = lock(&self.inner.shared);
        Stats { bytes_in: g.bytes_in, bytes_out: g.bytes_out, last_read_ms: g.last_read_ms, queued_out: g.queued_out }
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        // The gate first: once this returns no wake is running and none
        // will; then the socket, which ends the thread's read.
        lock(&self.inner.gate).take();
        self.inner.cut();
    }
}

/// The header as the event carries it: its attributes, and the content
/// namespace as `xmlns`.
fn header_event(h: &Element, framing: Framing) -> Header {
    let content = match framing {
        Framing::Open => h.prefixes.get(&None).cloned().unwrap_or_else(|| NS_CLIENT.to_owned()),
        Framing::Framed => NS_CLIENT.to_owned(),
    };
    let mut attrs: Vec<(String, String, String)> =
        h.attrs().iter().map(|((ns, name), value)| (ns.to_string(), name.to_string(), value.clone())).collect();
    attrs.push((String::new(), "xmlns".into(), content));
    Header { tag: h.name().to_owned(), ns: h.ns(), attrs }
}

fn nc(name: &'static str) -> rxml::NcName {
    rxml::NcName::try_from(name).unwrap_or_else(|_| unreachable!("{name} is an NcName"))
}

/// Text for an attribute value, or why XML cannot carry it.
fn escape(s: &str) -> Result<String, String> {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '\'' => out.push_str("&apos;"),
            '"' => out.push_str("&quot;"),
            '\t' | '\n' | '\r' => out.push_str(&format!("&#{};", c as u32)),
            c if (c as u32) < 0x20 || c == '\u{fffe}' || c == '\u{ffff}' => {
                return Err(format!("U+{:04X} is not an XML character", c as u32));
            }
            c => out.push(c),
        }
    }
    Ok(out)
}

// ---------------------------------------------------------------------------
// The I/O thread

struct Ctx {
    inner: Arc<Inner>,
    cfg: Config,
    wake: Arc<Wakeup>,
}

/// Why a dial failed.
struct Fail {
    code: ClosedCode,
    reason: String,
    cert: Option<CertReport>,
}

impl Fail {
    fn new(code: ClosedCode, reason: impl Into<String>) -> Self {
        Self { code, reason: reason.into(), cert: None }
    }
}

/// What a dial produced.
struct Dialled {
    t: Transport,
    source: &'static str,
    /// The preamble's input, when the core's header opened the stream in
    /// the clear.
    clear: Option<Vec<u8>>,
}

/// The STARTTLS preamble's outcome.
enum Preamble {
    Upgraded,
    Clear(Vec<u8>),
}

impl Ctx {
    fn log(&self, level: LogLevel, text: impl Into<String>) {
        self.inner.push(vec![Item::Event(Event::Log(level, text.into()))]);
    }

    fn trace(&self, dir: TraceDir, text: impl Into<String>) {
        self.inner.push(vec![Item::Event(Event::Trace(dir, text.into()))]);
    }

    fn closed(&self, code: ClosedCode, reason: impl Into<String>) {
        self.inner.push(vec![Item::Event(Event::Closed(code, reason.into()))]);
    }

    fn cut(&self) -> bool {
        lock(&self.inner.shared).cut
    }

    /// The socket of a dial in progress, so the host's cut reaches it.
    fn publish(&self, tcp: &TcpStream) {
        let mut g = lock(&self.inner.shared);
        if g.cut {
            let _ = tcp.shutdown(std::net::Shutdown::Both);
        } else {
            g.tcp = tcp.try_clone().ok();
        }
    }
}

fn run(ctx: Ctx) {
    if let Err(payload) = catch_unwind(AssertUnwindSafe(|| serve(&ctx))) {
        let msg = payload
            .downcast_ref::<&str>()
            .map(|m| (*m).to_owned())
            .or_else(|| payload.downcast_ref::<String>().cloned())
            .unwrap_or_else(|| "non-string panic payload".to_owned());
        ctx.closed(ClosedCode::Io, format!("I/O thread panicked: {msg}"));
    }
}

/// The class of a transport error, read off its words: the transport hands
/// back text, not kinds.
fn classify(e: &Error) -> ClosedCode {
    match e {
        Error::Timeout => ClosedCode::Timeout,
        Error::Io(s) => {
            let l = s.to_ascii_lowercase();
            if l.contains("connection refused") {
                ClosedCode::Refused
            } else if l.starts_with("resolving ") || l.contains("resolved to no addresses") {
                ClosedCode::Resolve
            } else if l.contains("timed out") || l.contains("no answer") || l.contains("within") {
                ClosedCode::Timeout
            } else if l.contains("tls") || l.contains("certificate") {
                ClosedCode::Tls
            } else {
                ClosedCode::Io
            }
        }
        _ => ClosedCode::Io,
    }
}

fn dial(ctx: &Ctx) -> Result<Dialled, Fail> {
    let cfg = &ctx.cfg;
    let domain = cfg.domain.as_str();
    let srv = cfg.endpoint == Endpoint::Srv;
    let candidates = match &cfg.endpoint {
        Endpoint::Srv => {
            let found = match &cfg.srv_lookup {
                Some(lookup) => tacky_xmpp::srv::resolve_with(domain, lookup),
                None => tacky_xmpp::srv::resolve(domain),
            };
            let list: Vec<String> = found.iter().map(ToString::to_string).collect();
            ctx.log(LogLevel::Info, format!("SRV lookup for {domain}: {} candidate(s): {}", found.len(), list.join(", ")));
            if found.is_empty() {
                // RFC 6120 §3.2.1: the `.` target is "no service here",
                // and host-meta is not asked either.
                return Err(Fail::new(
                    ClosedCode::Resolve,
                    format!("{domain}: the domain's SRV records say it offers no XMPP service"),
                ));
            }
            found
        }
        Endpoint::Tcp { host, port, direct_tls: true } => {
            vec![Candidate::DirectTls { host: host.clone(), port: if *port == 0 { 5223 } else { *port } }]
        }
        Endpoint::Tcp { host, port, direct_tls: false } => {
            vec![Candidate::StartTls { host: host.clone(), port: if *port == 0 { 5222 } else { *port } }]
        }
        Endpoint::WebSocket { url } => vec![Candidate::WebSocket { url: url.clone() }],
    };
    let source = if srv { "srv" } else { "manual" };
    let mut last: Option<Fail> = None;
    let mut all_refused = true;
    for c in &candidates {
        if ctx.cut() {
            return Err(Fail::new(ClosedCode::Eof, "closed by the host"));
        }
        match attempt(ctx, c) {
            Ok((t, clear)) => {
                ctx.log(LogLevel::Info, format!("connected to {c}"));
                return Ok(Dialled { t, source, clear });
            }
            Err(f) => {
                ctx.log(LogLevel::Warn, format!("{c}: {}", f.reason));
                if f.code == ClosedCode::Cert {
                    // A verdict on the domain's name, not a fault of one
                    // target: the walk ends here (runner.rs's rule).
                    return Err(f);
                }
                all_refused &= f.code == ClosedCode::Refused;
                last = Some(f);
            }
        }
    }
    if srv && cfg.discover_websocket && !ctx.cut() {
        let trace = |line: String| ctx.log(LogLevel::Debug, line);
        let found = match &cfg.host_meta_at {
            Some((h, p)) => tacky_xmpp::transport::discover_websocket_at(h, *p, domain, &cfg.trust, &trace),
            None => tacky_xmpp::transport::discover_websocket(domain, &cfg.trust, &trace),
        };
        match found {
            Ok(url) => {
                ctx.log(LogLevel::Info, format!("{domain}: host-meta names {url}"));
                let c = Candidate::WebSocket { url };
                match attempt(ctx, &c) {
                    Ok((t, clear)) => {
                        ctx.log(LogLevel::Info, format!("connected to {c}"));
                        return Ok(Dialled { t, source: "host-meta", clear });
                    }
                    Err(f) if f.code == ClosedCode::Cert => return Err(f),
                    Err(f) => ctx.log(LogLevel::Warn, format!("{c}: {}", f.reason)),
                }
            }
            Err(e) => ctx.log(LogLevel::Debug, format!("XEP-0156: {e}")),
        }
    }
    let mut f = last.unwrap_or_else(|| Fail::new(ClosedCode::Io, format!("{domain}: nothing to dial")));
    if all_refused {
        f.code = ClosedCode::Refused;
    }
    Err(f)
}

/// One candidate: connect, and secure it as the policy says.
fn attempt(ctx: &Ctx, c: &Candidate) -> Result<(Transport, Option<Vec<u8>>), Fail> {
    let cfg = &ctx.cfg;
    let trace = |line: String| ctx.log(LogLevel::Debug, line);
    let dialled = |tcp: &TcpStream| ctx.publish(tcp);
    let refused = || {
        cfg.trust.rejected.take().map(|r| Fail {
            code: ClosedCode::Cert,
            reason: format!("the certificate for {} was refused: {} ({})", r.host, r.reason, r.detail),
            cert: Some(r),
        })
    };
    let mut t = match Transport::connect_with(c, &cfg.domain, &cfg.trust, &trace, &dialled) {
        Ok(t) => t,
        Err(e) => return Err(refused().unwrap_or_else(|| Fail::new(classify(&e), e.to_string()))),
    };
    let secured = secure(ctx, &mut t);
    if secured.is_err() {
        t.shutdown();
    }
    match secured {
        Ok(clear) => Ok((t, clear)),
        Err(f) if f.code == ClosedCode::Cert => Err(f),
        Err(f) => Err(refused().unwrap_or(f)),
    }
}

/// Bring the candidate's TLS up: the handshake of direct TLS, the preamble
/// and the handshake of STARTTLS. Answers the preamble's input when the
/// stream stays in the clear (PREFER without `<starttls/>`).
fn secure(ctx: &Ctx, t: &mut Transport) -> Result<Option<Vec<u8>>, Fail> {
    let cfg = &ctx.cfg;
    let step = cfg.step_timeout;
    if t.is_websocket() {
        if !t.is_encrypted() && cfg.tls == TlsPolicy::Required {
            return Err(Fail::new(ClosedCode::Tls, "a ws:// WebSocket is not encrypted, and TLS is required"));
        }
        return Ok(None);
    }
    if !t.is_encrypted() {
        if cfg.tls == TlsPolicy::None {
            return Ok(None);
        }
        match starttls(ctx, t, step)? {
            Preamble::Clear(raw) => return Ok(Some(raw)),
            Preamble::Upgraded => {}
        }
    }
    t.finish_handshake(step).map_err(|e| {
        if e.refused {
            let cert = cfg.trust.rejected.take();
            Fail { code: ClosedCode::Cert, reason: e.error.to_string(), cert }
        } else {
            let code = if classify(&e.error) == ClosedCode::Timeout { ClosedCode::Timeout } else { ClosedCode::Tls };
            Fail::new(code, e.error.to_string())
        }
    })?;
    Ok(None)
}

/// RFC 6120 §5's preamble on a plain transport, to `<proceed/>` and the
/// upgrade (whose handshake the caller finishes). Every line goes out as a
/// TRACE event. Bytes after `<proceed/>` are never read as the secured
/// stream: the reader that saw them is dropped here.
fn starttls(ctx: &Ctx, t: &mut Transport, timeout: Duration) -> Result<Preamble, Fail> {
    let cfg = &ctx.cfg;
    let io = |e: Error| Fail::new(classify(&e), format!("STARTTLS: {e}"));
    let bound = |t: &Transport, d: Option<Duration>| {
        if let Some(tcp) = t.tcp() {
            let _ = tcp.set_read_timeout(d);
            let _ = tcp.set_write_timeout(d);
        }
    };
    bound(t, Some(timeout));
    let to = escape(&cfg.domain).map_err(|e| Fail::new(ClosedCode::Io, e))?;
    let header = format!(
        "<?xml version='1.0'?><stream:stream to='{to}' version='1.0' xmlns='{NS_CLIENT}' xmlns:stream='{NS_STREAM}'>"
    );
    t.write_all(header.as_bytes()).map_err(io)?;
    ctx.trace(TraceDir::Out, header);
    let deadline = Instant::now() + timeout;
    let silent = || Fail::new(ClosedCode::Timeout, format!("STARTTLS: no <proceed/> within {}s", timeout.as_secs()));
    let mut reader = Reader::new(Framing::Open);
    let mut raw = Vec::new();
    let mut asked = false;
    let mut buf = Vec::new();
    loop {
        while let Some(item) = reader.next().map_err(|e| Fail::new(ClosedCode::Io, format!("STARTTLS: {e}")))? {
            match item {
                Incoming::Header(h) => {
                    if !h.is("stream", NS_STREAM) {
                        return Err(Fail::new(ClosedCode::Io, format!("STARTTLS: the server's header is <{}/>, not a stream", h.name())));
                    }
                }
                Incoming::Stanza(el) if el.is("error", NS_STREAM) => {
                    let cond = el.children().next().map(|c| c.name().to_owned()).unwrap_or_default();
                    return Err(Fail::new(ClosedCode::Io, format!("STARTTLS: stream error: {cond}")));
                }
                Incoming::Stanza(el) if el.is("features", NS_STREAM) && !asked => {
                    if el.has_child("starttls", NS_TLS) {
                        let ask = format!("<starttls xmlns='{NS_TLS}'/>");
                        t.write_all(ask.as_bytes()).map_err(io)?;
                        ctx.trace(TraceDir::Out, ask);
                        asked = true;
                    } else if cfg.tls == TlsPolicy::Prefer {
                        bound(t, None);
                        ctx.log(LogLevel::Warn, format!("{}: no STARTTLS offered; the stream stays in the clear", cfg.domain));
                        return Ok(Preamble::Clear(raw));
                    } else {
                        return Err(Fail::new(ClosedCode::Tls, "STARTTLS: the server offers no <starttls/>, and TLS is required"));
                    }
                }
                Incoming::Stanza(el) if asked && el.is("proceed", NS_TLS) => {
                    bound(t, None);
                    let l = t.link();
                    ctx.log(LogLevel::Info, format!("STARTTLS with {}:{}: proceeding", l.host, l.port));
                    t.upgrade_tls(&cfg.trust).map_err(|e| Fail::new(ClosedCode::Tls, e.to_string()))?;
                    return Ok(Preamble::Upgraded);
                }
                Incoming::Stanza(el) if asked && el.is("failure", NS_TLS) => {
                    return Err(Fail::new(ClosedCode::Tls, "STARTTLS: the server refused it (<failure/>)"));
                }
                Incoming::Stanza(el) => {
                    return Err(Fail::new(ClosedCode::Io, format!("STARTTLS: <{}/> in {} before TLS", el.name(), el.ns())));
                }
                Incoming::Closed | Incoming::Redirect(_) => {
                    return Err(Fail::new(ClosedCode::Eof, "STARTTLS: the server closed the stream"));
                }
            }
        }
        if Instant::now() >= deadline {
            return Err(silent());
        }
        buf.clear();
        match t.read(&mut buf) {
            Ok(0) => return Err(Fail::new(ClosedCode::Eof, "STARTTLS: connection closed by the server")),
            Ok(_) => {
                ctx.trace(TraceDir::In, String::from_utf8_lossy(&buf).into_owned());
                raw.extend_from_slice(&buf);
                reader.feed(&buf);
            }
            Err(Error::Timeout) => return Err(silent()),
            Err(e) => return Err(io(e)),
        }
    }
}

fn link_of(cfg: &Config, t: &Transport, source: &'static str) -> Link {
    let l = t.link();
    let der = t.peer_certificate();
    let name = if t.is_websocket() { l.host.clone() } else { cfg.domain.clone() };
    let pinned = der.as_ref().is_some_and(|d| {
        let digest = tacky_xmpp::certtrust::fingerprint(d);
        cfg.trust.overrides.iter().any(|o| o.host.eq_ignore_ascii_case(&name) && o.sha256 == Some(digest))
    });
    Link {
        transport: l.transport,
        host: l.host,
        port: l.port,
        endpoint_source: source,
        tls_version: l.tls_version,
        cipher: l.cipher,
        direct_tls: t.direct_tls(),
        encrypted: t.is_encrypted(),
        exception: t.accepted_by_exception(),
        pinned,
        certificate: der.map(|d| tacky_xmpp::certtrust::describe(&name, &d)),
        opened: false,
    }
}

fn serve(ctx: &Ctx) {
    let Dialled { mut t, source, clear } = match dial(ctx) {
        Ok(d) => d,
        Err(f) => {
            let mut items = Vec::new();
            if let Some(r) = f.cert {
                items.push(Item::Event(Event::Cert(r)));
            }
            items.push(Item::Event(Event::Closed(f.code, f.reason)));
            ctx.inner.push(items);
            return;
        }
    };
    let websocket = t.is_websocket();
    let mut link = link_of(&ctx.cfg, &t, source);
    link.opened = clear.is_some();
    {
        let mut g = lock(&ctx.inner.shared);
        if g.cut {
            drop(g);
            t.shutdown();
            return;
        }
        g.tcp = t.tcp().and_then(|s| s.try_clone().ok());
        g.bindings = Bindings {
            exporter: t.tls_exporter(),
            tls12_exporter: t.tls12_exporter(),
            end_point: t.tls_server_end_point(),
        };
    }
    let mut items = vec![Item::Opened { link, websocket, clear: clear.is_some() }];
    if let Some(raw) = clear.filter(|r| !r.is_empty()) {
        items.push(Item::Bytes(raw));
    }
    if !ctx.inner.push(items) {
        t.shutdown();
        return;
    }
    let framing = if websocket { Framing::Framed } else { Framing::Open };
    let mut buf: Vec<u8> = Vec::with_capacity(16 * 1024);
    loop {
        // 1. The host's orders.
        let (ops, stalled) = {
            let mut g = lock(&ctx.inner.shared);
            if g.cut {
                drop(g);
                t.shutdown();
                return;
            }
            let stalled = g.buffered >= INPUT_CAP;
            g.stalled = stalled;
            (std::mem::take(&mut g.ops), stalled)
        };
        let mut batch: Vec<u8> = Vec::new();
        for op in ops {
            match op {
                Op::Frame(frame) => {
                    if websocket {
                        if let Err(e) = write_counted(ctx, &mut t, &frame) {
                            return fail(ctx, &t, ClosedCode::Io, e.to_string());
                        }
                    } else {
                        batch.extend_from_slice(&frame);
                    }
                }
                Op::Close { footer } => {
                    let _ = write_counted(ctx, &mut t, &batch);
                    if footer {
                        let f: &[u8] = match framing {
                            Framing::Open => b"</stream:stream>",
                            Framing::Framed => b"<close xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>",
                        };
                        if write_counted(ctx, &mut t, f).is_ok() {
                            await_footer(&mut t, framing);
                        }
                    }
                    t.shutdown();
                    ctx.closed(ClosedCode::Eof, "closed by the host");
                    return;
                }
            }
        }
        if let Err(e) = write_counted(ctx, &mut t, &batch) {
            return fail(ctx, &t, ClosedCode::Io, e.to_string());
        }

        // 2. Wait: the socket and the wakeup, or the wakeup alone while
        // the queue is full.
        let readable = if stalled {
            match wakeup::wait(ctx.wake.handle(), ctx.wake.handle(), None) {
                Ok(_) => {
                    ctx.wake.drain();
                    false
                }
                Err(e) => return fail(ctx, &t, ClosedCode::Io, e.to_string()),
            }
        } else if t.buffered_plaintext() {
            true
        } else {
            let Some(fd) = t.tcp().map(wakeup::handle) else {
                return fail(ctx, &t, ClosedCode::Io, "transport mid-upgrade".into());
            };
            match wakeup::wait(fd, ctx.wake.handle(), None) {
                Ok((sock, woke)) => {
                    if woke {
                        ctx.wake.drain();
                    }
                    sock
                }
                Err(e) => return fail(ctx, &t, ClosedCode::Io, e.to_string()),
            }
        };
        if !readable {
            continue;
        }

        // 3. Input. Readable is not the same as plaintext: a TLS record
        // that carries none (a session ticket, a key update) leaves a
        // blocking read waiting for the next, and the host's writes waiting
        // behind it. So the read does not block; the waits are poll's.
        buf.clear();
        let mut end: Option<(ClosedCode, String)> = None;
        if let Some(tcp) = t.tcp() {
            let _ = tcp.set_nonblocking(true);
        }
        let first = t.read(&mut buf);
        match first {
            Ok(0) => end = Some((ClosedCode::Eof, "connection closed by the server".into())),
            Ok(_) => {
                if websocket {
                    // tungstenite may hold frames the socket no longer
                    // shows as readable: sweep them, without blocking.
                    let mut more = Vec::new();
                    loop {
                        more.clear();
                        match t.read(&mut more) {
                            Ok(0) | Err(Error::Timeout) => break,
                            Ok(_) => buf.extend_from_slice(&more),
                            Err(e) => {
                                end = Some((ClosedCode::Io, e.to_string()));
                                break;
                            }
                        }
                    }
                }
            }
            Err(Error::Timeout) => {}
            Err(e) => end = Some((classify(&e), e.to_string())),
        }
        if let Some(tcp) = t.tcp() {
            let _ = tcp.set_nonblocking(false);
        }
        let mut items = Vec::new();
        if !buf.is_empty() {
            let mut g = lock(&ctx.inner.shared);
            g.bytes_in += buf.len() as u64;
            g.last_read_ms = now_ms();
            drop(g);
            items.push(Item::Bytes(std::mem::take(&mut buf)));
        }
        let ended = end.is_some();
        if let Some((code, reason)) = end {
            items.push(Item::Event(Event::Closed(code, reason)));
        }
        if !items.is_empty() && !ctx.inner.push(items) {
            t.shutdown();
            return;
        }
        if ended {
            t.shutdown();
            return;
        }
    }
}

fn write_counted(ctx: &Ctx, t: &mut Transport, bytes: &[u8]) -> Result<(), Error> {
    if bytes.is_empty() {
        return Ok(());
    }
    let r = t.write_all(bytes);
    let mut g = lock(&ctx.inner.shared);
    g.queued_out = g.queued_out.saturating_sub(bytes.len() as u64);
    if r.is_ok() {
        g.bytes_out += bytes.len() as u64;
    }
    r
}

fn fail(ctx: &Ctx, t: &Transport, code: ClosedCode, reason: String) {
    t.shutdown();
    ctx.closed(code, reason);
}

/// After our footer: the server's, its hang-up, or [`CLOSE_GRACE`],
/// whichever comes first (the runner's `await_footer`).
fn await_footer(t: &mut Transport, framing: Framing) {
    let footer: &[u8] = match framing {
        Framing::Open => b"</stream:stream>",
        Framing::Framed => b"<close",
    };
    let deadline = Instant::now() + CLOSE_GRACE;
    let mut seen: Vec<u8> = Vec::new();
    let mut buf = Vec::new();
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() || t.set_read_timeout(Some(left)).is_err() {
            return;
        }
        buf.clear();
        match t.read(&mut buf) {
            Ok(0) => return,
            Ok(_) => {
                seen.extend_from_slice(&buf);
                if seen.windows(footer.len()).any(|w| w == footer) {
                    return;
                }
            }
            Err(Error::Timeout) => {}
            Err(_) => return,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The restart's premise: a header right behind `<success/>` in one
    /// read is still there after the reader restarts.
    #[test]
    fn a_restart_keeps_the_header_behind_the_element_that_asked_for_it() {
        let mut r = Reader::new(Framing::Open);
        r.feed(
            format!(
                "<stream:stream xmlns='jabber:client' xmlns:stream='{NS_STREAM}' version='1.0'>\
                 <success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>\
                 <stream:stream xmlns='jabber:client' xmlns:stream='{NS_STREAM}' id='2' version='1.0'><x xmlns='y'/>"
            )
            .as_bytes(),
        );
        assert!(matches!(r.next(), Ok(Some(Incoming::Header(_)))));
        assert!(matches!(r.next(), Ok(Some(Incoming::Stanza(el))) if el.name() == "success"));
        r.restart();
        assert!(matches!(r.next(), Ok(Some(Incoming::Header(h))) if h.attr("id") == Some("2")));
        assert!(matches!(r.next(), Ok(Some(Incoming::Stanza(el))) if el.name() == "x"));
    }

    #[test]
    fn escape_refuses_what_xml_cannot_carry() {
        assert_eq!(escape("a&b<'\"\t").unwrap(), "a&amp;b&lt;&apos;&quot;&#9;");
        assert!(escape("\u{1}").is_err());
        assert!(escape("\u{fffe}").is_err());
    }

    #[test]
    fn transport_errors_are_classified_by_their_words() {
        assert_eq!(classify(&Error::Timeout), ClosedCode::Timeout);
        assert_eq!(classify(&Error::Io("connecting to h:1: Connection refused (os error 111)".into())), ClosedCode::Refused);
        assert_eq!(classify(&Error::Io("resolving nope.invalid: failed".into())), ClosedCode::Resolve);
        assert_eq!(classify(&Error::Io("TLS with h:1: no answer within 1s".into())), ClosedCode::Timeout);
        assert_eq!(classify(&Error::Io("tls setup: x".into())), ClosedCode::Tls);
        assert_eq!(classify(&Error::Io("broken pipe".into())), ClosedCode::Io);
        assert_eq!(classify(&Error::Closed), ClosedCode::Io);
    }
}
