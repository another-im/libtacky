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
//! of [`super::xml`], so [`Stream::open`] (the header, and every
//! RFC 6120 §4.3.3 restart) resets the reader exactly at the element
//! boundary and keeps whatever followed the element that asked for it.
//!
//! # The wake
//!
//! The host's wake runs on the I/O thread when the queue goes from nothing
//! to something, and again only after [`Stream::poll`] has once answered
//! nothing: one wake per batch, never a storm. Every call goes through a
//! gate (a mutex holding the callback) which [`Drop`] empties, waiting for
//! a call in flight, so the wake never runs once the handle is gone. The
//! thread itself is not joined: it may be inside a connect that takes
//! seconds to fail; the drop cuts its socket and it ends on its own.
//!
//! # Back-pressure
//!
//! The queue holds at most [`INPUT_CAP`] unparsed bytes; past it the
//! thread stops reading the socket until a poll takes some, and TCP's own
//! window does the rest.
//!
//! Output has its own bound, [`OUTPUT_CAP`] bytes sent and not yet on the
//! wire: a server that stops reading parks the thread in its write, and a
//! send that would take the outbox past the cap ends the connection, CLOSED
//! io, the call answering [`StreamError::Closed`]. Writes have no timeout:
//! the host's liveness ends a stalled stream, and a close or a drop cuts
//! the socket under the write.

use std::collections::VecDeque;
use std::net::TcpStream;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use minidom::Element;
use super::certtrust::CertReport;
use super::error::{Error, Kind};
use super::srv::SrvLookup;
use super::transport::{Candidate, TlsTrust, Transport};
use super::wakeup::{self, Wakeup};
use super::xml::{Framing, Incoming, NS_CLIENT, NS_FRAMING, NS_STREAM, Reader};

pub use super::common::{
    CLOSE_GRACE, ClosedCode, Endpoint, Header, LogLevel, OUTPUT_CAP, Stats, StreamError, TlsPolicy, TraceDir, now_ms,
};
use super::common::{escape, header_event, header_text, nc, output_cap_reason};

/// How often a thread waiting for the server's footer looks whether the
/// host has set it a sooner end ([`Stream::finish`]).
const HURRY_LOOK: Duration = Duration::from_millis(20);

/// What [`Stream::finish`] keeps of its bound for the close_notify and the
/// hang-up after the wait for the server's footer: a quarter of it, this
/// much at most.
const FINISH_MARGIN: Duration = Duration::from_millis(100);

/// Unparsed input the queue holds before the thread stops reading.
pub const INPUT_CAP: usize = 1 << 20;

/// The default of each connect step, each bounded as a whole: a name and
/// its addresses, the preamble, a handshake (`transport::CONNECT_TIMEOUT`).
pub const STEP_TIMEOUT: Duration = Duration::from_secs(10);

const NS_TLS: &str = "urn:ietf:params:xml:ns:xmpp-tls";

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
    /// For [`Endpoint::Srv`]: XEP-0495 Happy Eyeballs, the targets of one
    /// SRV priority raced together ([`super::transport::race_group`])
    /// rather than dialled one after another; the next priority only
    /// once the whole group failed. Off: one target at a time, each one's
    /// own addresses still raced (RFC 8305).
    pub happy_eyeballs: bool,
    /// A BCP 47 tag, xml:lang on the header the core writes itself (the
    /// STARTTLS preamble's; RFC 6120 §4.7.4); "" none.
    pub lang: String,
    /// Dial none of a host's non-public addresses
    /// ([`super::transport::is_public`]): a target the server named (a
    /// redirect, a resume location), which must not reach the user's own
    /// machine or network. Ignored through a proxy, which resolves.
    pub public_only: bool,
    /// A SOCKS5 proxy every candidate is dialled through, named to it and
    /// never resolved here. Through one, [`Endpoint::Srv`] looks nothing
    /// up -- neither SRV nor XEP-0156's host-meta, both of which would ask
    /// around the proxy -- and dials the domain on 5222 instead.
    pub proxy: Option<super::socks5::Proxy>,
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
            happy_eyeballs: false,
            lang: String::new(),
            public_only: false,
            proxy: None,
            srv_lookup: None,
            host_meta_at: None,
        }
    }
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
            crate::view::wipe(v);
        }
    }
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
    /// The server's end of the connection, `truncated` when the TLS ended
    /// without close_notify: CLOSED, eof or io, decided by the host's side
    /// once everything before it is parsed (after the server's footer an
    /// end without close_notify is still a clean one).
    Ended { truncated: bool },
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
    /// A polite close's end: its call plus [`CLOSE_GRACE`].
    close_by: Option<Instant>,
    /// The host is about to let go of a polite close under way
    /// ([`Stream::finish`]): the server's footer is waited for until then
    /// at most, not the whole grace, and the close_notify goes out after.
    finish_by: Option<Instant>,
}

type WakeFn = Box<dyn Fn() + Send + Sync>;

struct Inner {
    shared: Mutex<Shared>,
    /// The host's wake, only ever called with this lock held; emptied by
    /// the handle's drop, which waits for a call in flight.
    gate: Mutex<Option<WakeFn>>,
    /// Notified with `shared` held whenever `ended` or `cut` is set, for
    /// [`Stream::finish`].
    over: Condvar,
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
                    Item::Event(Event::Closed(..)) | Item::Ended { .. } => g.ended = true,
                    _ => {}
                }
                g.items.push_back(it);
            }
            if g.ended {
                self.over.notify_all();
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
        self.over.notify_all();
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
    /// The most one element may take on the wire, as the host set it from
    /// the server's XEP-0478 `max-bytes` ([`Stream::set_max_bytes`]).
    max_bytes: Option<usize>,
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
                over: Condvar::new(),
            }),
            state: State::Idle,
            reader: None,
            dirty: false,
            framing: Framing::Open,
            opened: false,
            component: false,
            max_bytes: None,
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
            // After the host's polite close nothing more of the server's
            // stream is shown (tacky_core.h, close): what the I/O thread
            // had queued before it took the close, and what the reader
            // still holds of it, is dropped as an impolite close drops it.
            if self.state == State::Closing {
                self.dirty = false;
            }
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
                Item::Bytes(_) if self.state == State::Closing => {}
                Item::Bytes(b) => {
                    if let Some(r) = self.reader.as_mut() {
                        r.feed(&b);
                        self.dirty = true;
                    }
                }
                Item::Opened { link, websocket, clear } => {
                    self.framing = if websocket { Framing::Framed } else { Framing::Open };
                    self.reader = Some(Reader::new_stream(self.framing));
                    self.opened = clear;
                    self.link = Some(link.clone());
                    if self.state == State::Connecting {
                        self.state = State::Open;
                    }
                    return Some(Event::Open(link));
                }
                Item::Ended { truncated } => {
                    // Everything read before the end is parsed by now, so
                    // the reader knows whether the server's footer came.
                    let footer = self.reader.as_ref().is_some_and(Reader::is_closed);
                    self.state = State::Done;
                    self.reader = None;
                    self.dirty = false;
                    return Some(if truncated && !footer {
                        Event::Closed(
                            ClosedCode::Io,
                            "the server's TLS ended without close_notify and before its footer (truncated)".into(),
                        )
                    } else {
                        Event::Closed(ClosedCode::Eof, "connection closed by the server".into())
                    });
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
                // A stanza too large to skip is told apart: the host must not
                // resume, or the server replays it (ClosedCode::Oversize).
                let code = if r.refused_oversize() { ClosedCode::Oversize } else { ClosedCode::Io };
                // The reader's bounds, or input that is not XML: the end of
                // the connection, never of the process. What was queued
                // behind it goes with it.
                self.inner.cut();
                lock(&self.inner.shared).items.clear();
                self.reader = None;
                self.dirty = false;
                self.state = State::Done;
                Some(Event::Closed(code, e.to_string()))
            }
        }
    }

    /// End the connection from the host's side for a reason of the core's
    /// own (an element the C view cannot hold): the I/O thread is cut, what
    /// was queued goes, and the handle is done, as when the reader's bounds
    /// end it. The caller reports the CLOSED (`io`, `reason`) itself.
    pub fn abort(&mut self) {
        self.inner.cut();
        lock(&self.inner.shared).items.clear();
        self.reader = None;
        self.dirty = false;
        self.state = State::Done;
    }

    /// Write a stream header and restart the reader at the element
    /// boundary, keeping the input not yet parsed. Answers the bytes it
    /// took on the wire.
    ///
    /// # Errors
    ///
    /// [`StreamError::State`] before OPEN, [`StreamError::Closed`] after the
    /// end or when the header would take the outbox past [`OUTPUT_CAP`]
    /// (which ends the connection), [`StreamError::Arg`] for an attribute
    /// the header cannot carry.
    pub fn open(&mut self, header: &Header) -> Result<usize, StreamError> {
        self.writable("open")?;
        let (text, component) = header_text(header, self.framing)?;
        self.component = component;
        if let Some(r) = self.reader.as_mut() {
            r.restart();
            self.dirty = true;
        }
        self.opened = true;
        let len = text.len();
        self.queue_frame(text.into_bytes())?;
        Ok(len)
    }

    /// Write one element (one WebSocket frame), as it is: the component
    /// mapping is the view's ([`Stream::component`]). Answers the bytes it
    /// took on the wire.
    ///
    /// # Errors
    ///
    /// [`StreamError::State`] before the first open, [`StreamError::Closed`]
    /// after the end or when the element would take the outbox past
    /// [`OUTPUT_CAP`] (which ends the connection, CLOSED io), and
    /// [`StreamError::Arg`] for an element the writer refuses or one longer
    /// written than the reader's stanza bound (nothing is written then).
    pub fn send(&mut self, el: &Element) -> Result<usize, StreamError> {
        self.writable("send")?;
        if !self.opened {
            return Err(StreamError::State("send: the stream is not open".into()));
        }
        let out = super::xml::write_element(el).map_err(|e| StreamError::Arg(format!("send: {e}")))?;
        super::xml::check_sent(out.len(), self.max_bytes).map_err(|m| StreamError::Arg(format!("send: {m}")))?;
        let len = out.len();
        self.queue_frame(out)?;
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

    /// One frame onto the outbox, unless it would take the bytes not yet
    /// on the wire past [`OUTPUT_CAP`]: the server has stopped reading,
    /// and the connection ends here, CLOSED io, rather than the outbox
    /// growing behind it. Only the host adds to `queued_out`, so the look
    /// and the push need not share the lock.
    fn queue_frame(&mut self, bytes: Vec<u8>) -> Result<(), StreamError> {
        let queued = lock(&self.inner.shared).queued_out;
        if queued + bytes.len() as u64 > OUTPUT_CAP as u64 {
            self.end_here(ClosedCode::Io, output_cap_reason(queued, bytes.len()));
            return Err(StreamError::Closed);
        }
        self.queue(Op::Frame(bytes));
        Ok(())
    }

    /// The connection ends on the host's side: the thread is cut (a write
    /// it is parked in returns), what was queued either way goes, and
    /// CLOSED `code` with `reason` is the one event left to poll.
    fn end_here(&mut self, code: ClosedCode, reason: String) {
        self.state = State::Closing;
        self.inner.cut();
        self.reader = None;
        self.dirty = false;
        let fire = {
            let mut g = lock(&self.inner.shared);
            g.items.clear();
            g.buffered = 0;
            g.ops.clear();
            g.queued_out = 0;
            g.items.push_back(Item::Event(Event::Closed(code, reason)));
            std::mem::take(&mut g.armed)
        };
        if fire {
            self.inner.fire();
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
            State::Done => return Err(StreamError::Closed),
            _ if lock(&self.inner.shared).ended => return Err(StreamError::Closed),
            // A polite close under way may be cut short, nothing else.
            State::Closing if polite => return Err(StreamError::Closed),
            _ => {}
        }
        if polite && self.state == State::Open {
            self.state = State::Closing;
            let by = Instant::now() + CLOSE_GRACE;
            lock(&self.inner.shared).close_by = Some(by);
            self.queue(Op::Close { footer: self.opened });
            // The grace counts from here, whatever the I/O thread is still
            // writing: past it the socket is cut, which ends a write the
            // server no longer reads, and the thread reports the close.
            let inner = self.inner.clone();
            let _ = std::thread::Builder::new().name("tacky-stream-close".into()).spawn(move || {
                std::thread::sleep(by.saturating_duration_since(Instant::now()));
                let g = lock(&inner.shared);
                if !g.ended {
                    if let Some(tcp) = &g.tcp {
                        let _ = tcp.shutdown(std::net::Shutdown::Both);
                    }
                }
            });
            return Ok(());
        }
        self.end_here(ClosedCode::Eof, "closed by the host".into());
        Ok(())
    }

    /// Let a polite close under way finish before the handle goes: this
    /// blocks, `within` at most, until the thread has written what was
    /// queued and the footer, read up to the server's footer (or its
    /// hang-up), written the TLS close_notify and ended the connection.
    /// The wait for the server's footer is cut to `within` less a margin
    /// (100 ms at most) instead of the whole grace, so the close_notify
    /// still goes out inside the bound. True when it has ended, or when no
    /// polite close is under way (never closed, cut, already over); false
    /// at the bound, the close still under way (the drop that follows cuts
    /// it). The host calls it right before letting go: a drop alone cuts
    /// at once, and a footer still queued behind the host's last stanzas
    /// never reaches the server, which then keeps the session for a
    /// resumption that will not come. Nor is the footer merely written:
    /// a hang-up right behind it, with the server's last stanzas unread
    /// here (a reset), let ejabberd see the connection drop before it read
    /// the footer, and keep the session all the same (2026-10-21, a hosted
    /// group call's starter quitting); reading up to the server's footer
    /// means it has read ours.
    pub fn finish(&self, within: Duration) -> bool {
        if self.state != State::Closing {
            return true;
        }
        let by = Instant::now() + within;
        let mut g = lock(&self.inner.shared);
        if g.cut || g.ended || g.close_by.is_none() {
            return true;
        }
        let margin = (within / 4).min(FINISH_MARGIN);
        g.finish_by = Some(by.checked_sub(margin).unwrap_or(by));
        if let Some(w) = &g.io_wake {
            w.signal();
        }
        while !(g.ended || g.cut) {
            let left = by.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return false;
            }
            g = self.inner.over.wait_timeout(g, left).map(|(g, _)| g).unwrap_or_else(|e| e.into_inner().0);
        }
        true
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

    /// The most bytes one element may take on the wire from now on: the
    /// server's XEP-0478 `max-bytes`, which the host reads from the stream
    /// features (and sets again from each new set of them). [`Stream::send`]
    /// refuses a longer element with [`StreamError::Arg`] and writes
    /// nothing. 0 sets no limit beyond the writer's own
    /// ([`super::xml::MAX_STANZA_BYTES`], which a larger limit does not
    /// lift). Any state, closed included; it holds for this handle only.
    pub fn set_max_bytes(&mut self, max: usize) {
        self.max_bytes = (max != 0).then_some(max);
    }

    /// The limit [`Stream::set_max_bytes`] set, `None` for none.
    pub fn max_bytes(&self) -> Option<usize> {
        self.max_bytes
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

/// The CLOSED code of a transport error: the kind the transport gave it.
fn code_of(e: &Error) -> ClosedCode {
    match e.kind() {
        Kind::Resolve => ClosedCode::Resolve,
        Kind::Refused => ClosedCode::Refused,
        Kind::TimedOut => ClosedCode::Timeout,
        Kind::Tls => ClosedCode::Tls,
        Kind::Io => ClosedCode::Io,
    }
}

fn dial(ctx: &Ctx) -> Result<Dialled, Fail> {
    let cfg = &ctx.cfg;
    let domain = cfg.domain.as_str();
    let srv = cfg.endpoint == Endpoint::Srv;
    let mut priorities: Vec<u16> = Vec::new();
    let candidates = match &cfg.endpoint {
        Endpoint::Srv if cfg.proxy.is_some() => {
            // A lookup here would leave the proxy: the domain itself, by
            // name, through it (RFC 6120 §3.2.2's fallback).
            ctx.log(LogLevel::Info, format!("{domain}: no SRV lookup through a proxy, dialling {domain}:5222"));
            vec![Candidate::StartTls { host: domain.to_owned(), port: 5222 }]
        }
        Endpoint::Srv => {
            let ranked = match &cfg.srv_lookup {
                Some(lookup) => super::srv::resolve_with_ranked(domain, lookup),
                None => super::srv::resolve_ranked(domain),
            };
            let (p, found): (Vec<u16>, Vec<Candidate>) = ranked.into_iter().unzip();
            priorities = p;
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
    let srv = srv && cfg.proxy.is_none();
    let source = if srv { "srv" } else { "manual" };
    let mut walk = Walk::default();
    // XEP-0495: a priority group of more than one target is raced first;
    // its winner secured, or the group's targets walked one by one as
    // without it when the race or the winner's TLS failed (the winner
    // passed over then).
    let mut group_end = 0usize;
    let mut skip_until = 0usize;
    let mut skip_one: Option<usize> = None;
    for (n, c) in candidates.iter().enumerate() {
        if ctx.cut() {
            return Err(Fail::new(ClosedCode::Eof, "closed by the host"));
        }
        if n < skip_until || skip_one == Some(n) {
            continue;
        }
        if srv && cfg.happy_eyeballs && n >= group_end {
            group_end = (n..candidates.len()).find(|&k| priorities[k] != priorities[n]).unwrap_or(candidates.len());
            if group_end - n > 1 {
                match race(ctx, &candidates[n..group_end]) {
                    Ok((t, clear, i)) => {
                        ctx.log(LogLevel::Info, format!("connected to {} (happy eyeballs)", candidates[n + i]));
                        return Ok(Dialled { t, source, clear });
                    }
                    Err((f, winner)) => {
                        ctx.log(LogLevel::Warn, format!("happy eyeballs over {} target(s): {}", group_end - n, f.reason));
                        if f.code == ClosedCode::Cert {
                            return Err(f);
                        }
                        walk.failed(f);
                        match winner {
                            // The winner connected and failed above TCP:
                            // the others are walked as without the race.
                            Some(i) => skip_one = Some(n + i),
                            // Nothing connected within the step: every
                            // address of the group has had its chance.
                            None => {
                                skip_until = group_end;
                                continue;
                            }
                        }
                        if skip_one == Some(n) {
                            continue;
                        }
                    }
                }
            }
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
                walk.failed(f);
            }
        }
    }
    if srv && cfg.discover_websocket && !ctx.cut() {
        let trace = |line: String| ctx.log(LogLevel::Debug, line);
        // One deadline for the whole fetch, the host's cut asked between
        // its steps and its socket published, so that a destroy ends a
        // read the server is dribbling (S1 of the alpha7 core audit).
        let (h, p) = match &cfg.host_meta_at {
            Some((h, p)) => (h.as_str(), *p),
            None => (domain, 443),
        };
        let found = super::transport::discover_websocket_bounded(
            h,
            p,
            domain,
            &cfg.trust,
            super::transport::HOST_META_TIMEOUT,
            &|| ctx.cut(),
            &|tcp| ctx.publish(tcp),
            &trace,
        );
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
                    Err(f) => {
                        ctx.log(LogLevel::Warn, format!("{c}: {}", f.reason));
                        walk.failed(f);
                    }
                }
            }
            Err(e) => ctx.log(LogLevel::Debug, format!("XEP-0156: {e}")),
        }
    }
    let mut f = walk.end(domain);
    if cfg.endpoint == Endpoint::Srv && cfg.proxy.is_some() {
        // The lookup stays skipped (a DNS query outside the proxy says
        // which server this user talks to), so a domain that delegates by
        // SRV is unreachable this way: the error says what to do about it
        // (RFC 6120 §3.2.1, PA2 L4).
        f.reason = proxied_srv_hint(&f.reason, domain);
    }
    Err(f)
}

/// A failed proxied dial of `<domain>:5222` (no SRV lookup through a
/// proxy): the reason, and that the server must be named to be reached.
fn proxied_srv_hint(reason: &str, domain: &str) -> String {
    format!(
        "{reason}; through a proxy the domain's SRV records are not looked up, so a server that is not \
         at {domain}:5222 must be named in the account's server (host and port) setting"
    )
}

/// What the candidates of a walk said, for the CLOSED that ends it: the
/// last failure's words, and a code that is the walk's, not the last
/// candidate's. REFUSED is "every candidate refused us" and RESOLVE "no
/// address for the domain" (tacky_core.h): a walk whose first target
/// timed out and whose last refused, or did not resolve, is neither, and
/// a host keying its retry on the code (back off on refused, give up on
/// resolve) must not act on one target's failure.
#[derive(Default)]
struct Walk {
    last: Option<Fail>,
    tried: usize,
    refused: usize,
    unresolved: usize,
}

impl Walk {
    fn failed(&mut self, f: Fail) {
        self.tried += 1;
        self.refused += usize::from(f.code == ClosedCode::Refused);
        self.unresolved += usize::from(f.code == ClosedCode::Resolve);
        self.last = Some(f);
    }

    fn end(self, domain: &str) -> Fail {
        let Some(mut f) = self.last else { return Fail::new(ClosedCode::Io, format!("{domain}: nothing to dial")) };
        f.code = match f.code {
            _ if self.refused == self.tried => ClosedCode::Refused,
            _ if self.unresolved == self.tried => ClosedCode::Resolve,
            ClosedCode::Refused | ClosedCode::Resolve => ClosedCode::Io,
            code => code,
        };
        f
    }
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
    let stop = || ctx.cut();
    let mut t = match Transport::connect_via(
        c,
        &cfg.domain,
        &cfg.trust,
        cfg.proxy.as_ref(),
        cfg.public_only,
        &trace,
        &dialled,
        cfg.step_timeout,
        &stop,
    ) {
        Ok(t) => t,
        Err(e) => {
            return Err(refused().unwrap_or_else(|| Fail::new(code_of(&e), e.to_string())));
        }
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

/// XEP-0495 over one SRV priority group: the targets' TCP connects raced
/// ([`super::transport::race_group`]), the winner secured as [`attempt`]
/// secures one. A failure says which target won, if one connected.
fn race(ctx: &Ctx, group: &[Candidate]) -> Result<(Transport, Option<Vec<u8>>, usize), (Fail, Option<usize>)> {
    let cfg = &ctx.cfg;
    let trace = |line: String| ctx.log(LogLevel::Debug, line);
    let stop = || ctx.cut();
    let (tcp, i) = super::transport::race_group(group, cfg.step_timeout, &stop, &trace)
        .map_err(|e| (Fail::new(code_of(&e), e.to_string()), None))?;
    let refused = || {
        cfg.trust.rejected.take().map(|r| Fail {
            code: ClosedCode::Cert,
            reason: format!("the certificate for {} was refused: {} ({})", r.host, r.reason, r.detail),
            cert: Some(r),
        })
    };
    let mut t = Transport::over(&group[i], tcp, &cfg.domain, &cfg.trust, &|tcp| ctx.publish(tcp))
        .map_err(|e| (refused().unwrap_or_else(|| Fail::new(code_of(&e), e.to_string())), Some(i)))?;
    let secured = secure(ctx, &mut t);
    if secured.is_err() {
        t.shutdown();
    }
    match secured {
        Ok(clear) => Ok((t, clear, i)),
        Err(f) if f.code == ClosedCode::Cert => Err((f, Some(i))),
        Err(f) => Err((refused().unwrap_or(f), Some(i))),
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
            let code = if e.error.kind() == Kind::TimedOut { ClosedCode::Timeout } else { ClosedCode::Tls };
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
    let io = |e: Error| Fail::new(code_of(&e), format!("STARTTLS: {e}"));
    let bound = |t: &Transport, d: Option<Duration>| {
        if let Some(tcp) = t.tcp() {
            let _ = tcp.set_read_timeout(d);
            let _ = tcp.set_write_timeout(d);
        }
    };
    let deadline = Instant::now() + timeout;
    bound(t, Some(timeout));
    let to = escape(&cfg.domain).map_err(|e| Fail::new(ClosedCode::Io, e))?;
    let lang = if cfg.lang.is_empty() {
        String::new()
    } else {
        format!(" xml:lang='{}'", escape(&cfg.lang).map_err(|e| Fail::new(ClosedCode::Io, e))?)
    };
    let header = format!(
        "<?xml version='1.0'?><stream:stream to='{to}'{lang} version='1.0' xmlns='{NS_CLIENT}' xmlns:stream='{NS_STREAM}'>"
    );
    t.write_all(header.as_bytes()).map_err(io)?;
    ctx.trace(TraceDir::Out, header);
    let silent = || Fail::new(ClosedCode::Timeout, format!("STARTTLS: no <proceed/> within {}s", timeout.as_secs()));
    let mut reader = Reader::new(Framing::Open);
    let mut raw = Vec::new();
    let mut asked = false;
    let mut buf = Vec::new();
    loop {
        while let Some(item) = reader.next().map_err(|e| Fail::new(ClosedCode::Io, format!("STARTTLS: {e}")))? {
            match item {
                // In Open framing the reader refuses any other root itself.
                Incoming::Header(h) => debug_assert!(h.is("stream", NS_STREAM), "{h:?}"),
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
        // Each read gets what is left of the step, so the preamble as a
        // whole ends at it (a whole step per read let a server that spoke
        // just before the deadline hold it for nearly two).
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err(silent());
        }
        bound(t, Some(left));
        buf.clear();
        match t.read(&mut buf) {
            Ok(0) => return Err(Fail::new(ClosedCode::Eof, "STARTTLS: connection closed by the server")),
            Ok(_) => {
                ctx.trace(TraceDir::In, String::from_utf8_lossy(&buf).into_owned());
                raw.extend_from_slice(&buf);
                reader.feed(&buf);
            }
            // The read's bound, or a signal that interrupted it (EINTR):
            // the deadline above tells them apart.
            Err(Error::Timeout) => {}
            Err(e) => return Err(io(e)),
        }
    }
}

fn link_of(cfg: &Config, t: &Transport, source: &'static str) -> Link {
    let l = t.link();
    let der = t.peer_certificate();
    let name = if t.is_websocket() { l.host.clone() } else { cfg.domain.clone() };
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
        // The verifier's word, not a fingerprint match: a pinned
        // certificate that verifies on its own did not pass by the pin.
        pinned: t.accepted_by_pin(),
        certificate: der.map(|d| super::certtrust::describe(&name, &d)),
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
    // The WebSocket sweep stopped at the cap with frames left in tungstenite.
    let mut held = false;
    // The last bytes read, for a polite close: the server's footer may have
    // come before the host's close reached this thread (both at once, a
    // server ending the stream as the host does), and been read here as
    // input; the wait for it then starts from what is already here rather
    // than waiting out the grace for a footer that came (2026-11-20).
    let mut tail: Vec<u8> = Vec::new();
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
                            let deadline = lock(&ctx.inner.shared).close_by.unwrap_or_else(|| Instant::now() + CLOSE_GRACE);
                            await_footer(ctx, &mut t, framing, deadline, std::mem::take(&mut tail));
                        }
                    }
                    // RFC 8446 §6.1: the TLS ends with close_notify, not a
                    // bare TCP close a server logs as truncation; within
                    // what is left of the grace (the timer cuts it at the
                    // end anyway).
                    let left = lock(&ctx.inner.shared).close_by.map_or(CLOSE_GRACE, |by| by.saturating_duration_since(Instant::now()));
                    t.close_tls(left);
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
        } else if held || t.buffered_plaintext() {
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
        // The read below is what `held` asked for: unless the sweep stops
        // at the cap again, the next wait is poll's (a read that finds
        // nothing left in tungstenite must not skip it, or the thread spins).
        held = false;
        let first = t.read(&mut buf);
        if matches!(first, Ok(n) if n > 0) {
            // Any byte read, a WebSocket's Ping included, is the server
            // being there (what a host's liveness asks of last_read_ms).
            lock(&ctx.inner.shared).last_read_ms = now_ms();
        }
        let mut ended_by_server = false;
        match first {
            Ok(0) => ended_by_server = true,
            Ok(_) => {
                if websocket {
                    // tungstenite may hold frames the socket no longer
                    // shows as readable: sweep them, without blocking, and
                    // no further than the queue's cap.
                    let room = INPUT_CAP.saturating_sub(lock(&ctx.inner.shared).buffered);
                    let mut more = Vec::new();
                    loop {
                        if buf.len() >= room {
                            // Frames tungstenite already holds stay there,
                            // unseen by poll(2): read on without waiting
                            // once the queue has room.
                            held = true;
                            break;
                        }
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
            Err(e) => end = Some((code_of(&e), e.to_string())),
        }
        if let Some(tcp) = t.tcp() {
            let _ = tcp.set_nonblocking(false);
        }
        let mut items = Vec::new();
        if !buf.is_empty() {
            let mut g = lock(&ctx.inner.shared);
            g.bytes_in += buf.len() as u64;
            drop(g);
            tail.extend_from_slice(&buf);
            if tail.len() > TAIL_KEEP {
                tail.drain(..tail.len() - TAIL_KEEP);
            }
            items.push(Item::Bytes(std::mem::take(&mut buf)));
        }
        let ended = end.is_some() || ended_by_server;
        if let Some((code, reason)) = end {
            items.push(Item::Event(Event::Closed(code, reason)));
        } else if ended_by_server {
            items.push(Item::Ended { truncated: t.truncated() });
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
    // Under a polite close, a write that failed (the grace ran out and cut
    // the socket, or the server went) is the end the host asked for.
    if lock(&ctx.inner.shared).close_by.is_some() {
        ctx.closed(ClosedCode::Eof, "closed by the host");
    } else {
        ctx.closed(code, reason);
    }
}

/// How much of the input the I/O thread keeps for [`await_footer`]: room
/// for the longest footer, the framed `<close xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>`,
/// with what may follow it in the same read.
const TAIL_KEEP: usize = 128;

/// After our footer: the server's, its hang-up, `deadline` (the polite
/// close's call plus [`CLOSE_GRACE`]) or the sooner end the host set
/// ([`Stream::finish`], looked at every [`HURRY_LOOK`]), whichever comes
/// first (the runner's `await_footer`). What the server sends meanwhile is
/// read and dropped, so the socket ends with nothing unread (a reset).
/// `seen` is the tail of what the thread read before the close (at most
/// [`TAIL_KEEP`] bytes): a footer already in it ends the wait at once.
fn await_footer(ctx: &Ctx, t: &mut Transport, framing: Framing, deadline: Instant, mut seen: Vec<u8>) {
    if holds_footer(&seen, framing) {
        return;
    }
    // What was read, searched for the footer: only its last bytes are kept
    // between reads (a footer split across two still matches), so a server
    // that floods during the grace costs a bounded buffer and no rescan.
    let mut buf = Vec::new();
    loop {
        let by = match lock(&ctx.inner.shared).finish_by {
            Some(f) if f < deadline => f,
            _ => deadline,
        };
        let left = by.saturating_duration_since(Instant::now()).min(HURRY_LOOK);
        if left.is_zero() || t.set_read_timeout(Some(left)).is_err() {
            return;
        }
        buf.clear();
        match t.read(&mut buf) {
            Ok(0) => return,
            Ok(_) => {
                seen.extend_from_slice(&buf);
                if holds_footer(&seen, framing) {
                    return;
                }
                let keep = TAIL_KEEP;
                if seen.len() > keep {
                    seen.drain(..seen.len() - keep);
                }
            }
            Err(Error::Timeout) => {}
            Err(_) => return,
        }
    }
}

/// Whether `seen` holds the server's footer: `</stream:stream>` on a TCP
/// stream; on a WebSocket a `<close` element whose start tag names the
/// framing namespace (RFC 7395), so another namespace's `<close/>` (XEP-0047's IBB
/// close inside an iq) does not end the wait for the real one (RV26 L7).
/// A start tag cut off by the end of `seen` does not match yet; the caller
/// keeps [`TAIL_KEEP`] bytes, more than such a tag. One pass: each byte is
/// looked at a bounded number of times, however many `<close` a flood
/// holds without a `>` behind them.
fn holds_footer(seen: &[u8], framing: Framing) -> bool {
    fn find(hay: &[u8], needle: &[u8]) -> Option<usize> {
        hay.windows(needle.len()).position(|w| w == needle)
    }
    match framing {
        Framing::Open => find(seen, b"</stream:stream>").is_some(),
        Framing::Framed => {
            let open: &[u8] = b"<close";
            let ns = NS_FRAMING.as_bytes();
            let mut i = 0;
            while let Some(off) = seen.get(i..).and_then(|s| find(s, open)) {
                let after = i + off + open.len();
                let rest = &seen[after..];
                if !matches!(rest.first(), Some(b' ' | b'\t' | b'\r' | b'\n' | b'/' | b'>')) {
                    i = after;
                    continue;
                }
                // No `>` behind this one: none behind any later one either.
                let Some(end) = rest.iter().position(|&b| b == b'>') else { return false };
                if find(&rest[..end], ns).is_some() {
                    return true;
                }
                // A `<close` inside this tag ends at the same `>`, with less
                // of the tag before it: it cannot name the namespace.
                i = after + end + 1;
            }
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_framing_close_is_a_websocket_footer() {
        let ibb = b"<iq type='set'><close xmlns='http://jabber.org/protocol/ibb' sid='s'/></iq>";
        assert!(!holds_footer(ibb, Framing::Framed));
        assert!(holds_footer(b"<close xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>", Framing::Framed));
        assert!(holds_footer(b"x<close\n xmlns=\"urn:ietf:params:xml:ns:xmpp-framing\"/>", Framing::Framed));
        let mut both = ibb.to_vec();
        both.extend_from_slice(b"<close xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>");
        assert!(holds_footer(&both, Framing::Framed));
        // Cut off before its namespace: not yet.
        assert!(!holds_footer(b"<close xmlns='urn:ietf:par", Framing::Framed));
        assert!(!holds_footer(b"<closed xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>", Framing::Framed));
        assert!(holds_footer(b"<a/></stream:stream>", Framing::Open));
        assert!(!holds_footer(b"<close xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>", Framing::Open));
        // A `<close` inside another's tag, and one right at the end.
        assert!(holds_footer(b"<close a='<close' xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>", Framing::Framed));
        assert!(!holds_footer(b"<close a='x'><close", Framing::Framed));
    }

    #[test]
    fn a_flood_of_unclosed_close_tags_is_scanned_once() {
        // Many `<close ` and never a `>`: each searched the rest of the
        // buffer for one, quadratic in a read's size (RV L11).
        let flood = b"<close ".repeat(256 * 1024 / 7);
        let t0 = Instant::now();
        assert!(!holds_footer(&flood, Framing::Framed));
        let mut many = b"<close a='b'>".repeat(20_000);
        many.extend_from_slice(b"<close xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>");
        assert!(holds_footer(&many, Framing::Framed));
        assert!(t0.elapsed() < Duration::from_secs(2), "{:?}", t0.elapsed());
    }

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
    fn a_transport_error_is_closed_with_the_code_of_its_kind() {
        assert_eq!(code_of(&Error::Timeout), ClosedCode::Timeout);
        assert_eq!(code_of(&Error::Io(Kind::Refused, "connecting to h:1: Connection refused".into())), ClosedCode::Refused);
        assert_eq!(code_of(&Error::Io(Kind::Resolve, "resolving nope.invalid: failed".into())), ClosedCode::Resolve);
        assert_eq!(code_of(&Error::Io(Kind::TimedOut, "TLS with h:1: no answer within 1s".into())), ClosedCode::Timeout);
        assert_eq!(code_of(&Error::Io(Kind::Tls, "tls setup: x".into())), ClosedCode::Tls);
        assert_eq!(code_of(&Error::Io(Kind::Io, "broken pipe".into())), ClosedCode::Io);
        assert_eq!(code_of(&Error::Closed), ClosedCode::Io);
        // The words say nothing: a host called tls.example that is
        // unreachable is an I/O failure, and an operating system's refusal
        // is a refusal whatever its text.
        assert_eq!(code_of(&Error::Io(Kind::Io, "connecting to tls.example:5222: Network is unreachable".into())), ClosedCode::Io);
        let refused = std::io::Error::from(std::io::ErrorKind::ConnectionRefused);
        assert_eq!(code_of(&Error::from(refused)), ClosedCode::Refused);
    }
}
