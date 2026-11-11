//! One connection in the browser: the host's [`Stream`] handle over the
//! page's WebSocket (RFC 7395), the same interface the native I/O thread
//! gives (`conn`), so `ffi::stream` and the host's session above it run
//! unchanged in the worker.
//!
//! # What a browser has and has not
//!
//! | | native (`conn`) | browser (this module) |
//! |---|---|---|
//! | bytes in | the I/O thread in `poll(2)` | the socket's `onmessage`, one frame each |
//! | bytes out | the thread's `write(2)` | `emscripten_websocket_send_utf8_text`, one element per frame |
//! | time | the thread's waits | `emscripten_set_timeout` |
//! | the wake | from the I/O thread | from a browser callback, on the host's one thread |
//! | TLS | rustls, the host's roots, pins and exceptions | the browser's, unseen |
//!
//! **Endpoints.** A page cannot open a TCP socket or look an SRV record up.
//! [`Endpoint::WebSocket`] is the normal case and its URL is taken as
//! given (only `TlsPolicy::Required` refuses a `ws://` one, as the native
//! build does). [`Endpoint::Tcp`] names a host, which becomes
//! `<scheme>://<host>/xmpp-websocket`, the conventional path (Prosody's
//! default and every reverse proxy's example; the port, a C2S port, means
//! nothing over HTTP and is dropped). [`Endpoint::Srv`] is
//! [`StreamError::Unavailable`] at connect unless `discover_websocket`
//! asks for XEP-0156: then `https://<domain>/.well-known/host-meta` is
//! fetched through the page's XMLHttpRequest (so the server must allow
//! the page's origin), the `wss://` URL it names is dialled first, and
//! the conventional URL on the domain follows it -- also when the document
//! is not there, or not within [`super::hostmeta::FETCH_TIMEOUT`],
//! as the Rust session's browser driver did until 2026-10-07. Two
//! differences from the native fetch remain, both the page's: the request
//! follows a redirect (XMLHttpRequest does so before the page hears of it,
//! where the native fetch refuses a 3xx), and the body is buffered whole
//! before it is looked at (one past [`super::hostmeta::MAX_BYTES`] is then
//! refused, as the native one is part way).
//!
//! **The TLS policy**, where this module picks the scheme (a named host,
//! the conventional URL): `Required` is `wss://` only, `None` is `ws://`
//! only, `Prefer` is `wss://` and then `ws://` when that fails before it
//! opened. A URL host-meta names is `wss://` by XEP-0156 and taken as it is.
//!
//! **What the link says.** `transport` `websocket`, the URL's host and
//! port, `encrypted` for `wss://`; no TLS version or cipher, no
//! certificate (the browser verifies it and tells the page nothing, so
//! there is never a CERT event, and the host's `ca_pem` and overrides have
//! nothing to apply to), and no channel binding: [`Stream::binding`] is
//! [`StreamError::Unavailable`] for every type.
//!
//! **No back-pressure.** The page's WebSocket has none to give: frames
//! arrive as the browser reads them. The reader's own bounds (1 MiB a
//! stanza, depth, element count) still end the connection as CLOSED `io`.
//!
//! # The mailbox, which is the thing to be careful about
//!
//! A browser callback runs when the C stack has been unwound -- for a host
//! that waits in an Asyncify sleep (its notifier),
//! inside it -- and it can also run *from inside* one of our own calls into
//! the browser: registering handlers on a socket whose connection already
//! failed delivers the failure at once, and so can a send on a socket the
//! other end has closed. So the discipline of the Rust session's browser
//! driver (until 2026-10-07) holds here unchanged:
//!
//! 1. **A callback does almost nothing.** It appends to the mailbox and,
//!    under the gate, calls the host's wake. No parsing, no state.
//! 2. **All the work happens in [`Stream::poll`]**, on the host's stack:
//!    the mailbox is taken one item at a time, and its borrow is never held
//!    across a call into the browser, so a callback that a call provokes
//!    finds it free.
//!
//! Order is kept: a server that objects says so and closes, and its
//! `<stream:error/>` and the close arrive together; the bytes are parsed
//! before the close is looked at. A callback for a socket this stream has
//! moved on from (a failed candidate) is recognised by its handle and
//! dropped.
//!
//! # The wake
//!
//! The same contract as the native build's: the wake runs when the mailbox
//! goes from nothing to something and again only after [`Stream::poll`] has
//! once answered nothing, and never once the handle is dropped -- its drop
//! empties the gate first and then drops the socket, the fetch and the
//! timer, which is what unregisters every callback that could reach it.
//! Here it runs on the host's own thread (from a callback, or from inside
//! the host's own [`Stream::connect`], [`Stream::send`] or
//! [`Stream::close`]); all it may do is what the native one may: mark the
//! handle and nudge the host's loop.

use std::cell::{Cell, RefCell};
use std::collections::VecDeque;
use std::ffi::{c_int, c_void};
use std::time::{Duration, Instant};

use minidom::Element;
use super::hostmeta;
use super::xml::{Framing, Incoming, NS_FRAMING, Reader};

pub use super::common::{
    CLOSE_GRACE, ClosedCode, Endpoint, Header, LogLevel, OUTPUT_CAP, Stats, StreamError, TlsPolicy, TraceDir, now_ms,
};
use super::common::{header_event, header_text, nc, output_cap_reason};

#[cfg(target_os = "emscripten")]
pub(crate) mod sys;
#[cfg(not(target_os = "emscripten"))]
#[path = "fake.rs"]
mod sys;

/// The default bound on a socket's opening, as the native build's on each
/// connect step.
pub const STEP_TIMEOUT: Duration = Duration::from_secs(10);

/// The path of the conventional WebSocket URL on a host.
const CONVENTIONAL_PATH: &str = "/xmpp-websocket";

/// What [`Stream::connect`] dials. The native build's fields that only a
/// TLS stack of our own could use (roots, pins and exceptions) are not
/// here: the browser's TLS is the browser's.
#[derive(Debug, Clone)]
pub struct Config {
    /// The XMPP domain: the host-meta lookup's and the conventional URL's.
    pub domain: String,
    /// Where.
    pub endpoint: Endpoint,
    /// TLS policy: which schemes may be dialled.
    pub tls: TlsPolicy,
    /// For [`Endpoint::Srv`]: ask XEP-0156 host-meta, the browser's only
    /// discovery.
    pub discover_websocket: bool,
    /// How long a socket may take to open.
    pub step_timeout: Duration,
}

impl Config {
    /// A config for `domain` at `endpoint` with `tls` and the default step
    /// timeout.
    pub fn new(domain: impl Into<String>, endpoint: Endpoint, tls: TlsPolicy) -> Self {
        Self { domain: domain.into(), endpoint, tls, discover_websocket: false, step_timeout: STEP_TIMEOUT }
    }
}

/// What the connection is, as `tacky_stream_link_t` reports it; the
/// browser's has no TLS facts beyond `encrypted`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Link {
    /// Always `websocket`.
    pub transport: &'static str,
    /// The URL's host.
    pub host: String,
    /// The URL's port (443 or 80 when it names none).
    pub port: u16,
    /// `host-meta` for the URL XEP-0156 named, else `manual`.
    pub endpoint_source: &'static str,
    /// Always "": the browser does not say.
    pub tls_version: String,
    /// Always "".
    pub cipher: String,
    /// Always false: TLS is the WebSocket's own.
    pub direct_tls: bool,
    /// `wss://`.
    pub encrypted: bool,
    /// Always false.
    pub exception: bool,
    /// Always false.
    pub pinned: bool,
    /// Always false: there is no preamble to speak in the clear.
    pub opened: bool,
}

/// One event, in the order the connection produced it. The native build's
/// CERT never comes from a browser.
#[derive(Debug, Clone)]
pub enum Event {
    /// The socket opened.
    Open(Link),
    /// The server's `<open/>`, its content namespace as `xmlns`.
    Header(Header),
    /// One top-level element.
    Element(Element),
    /// The server's `<close/>`, with `see-other-uri` when it redirects.
    Footer(Option<Element>),
    /// A line of the core's log.
    Log(LogLevel, String),
    /// Never sent by the browser build (it speaks no preamble); kept so
    /// the interface is the native one.
    Trace(TraceDir, String),
    /// The end.
    Closed(ClosedCode, String),
}

// ---------------------------------------------------------------------------
// The mailbox: all a callback reaches

type WakeFn = Box<dyn Fn() + Send + Sync>;

/// What a callback leaves, in the order it happened, and what the host's
/// own calls queue outside [`Stream::poll`].
enum Item {
    /// The socket with this handle opened.
    Opened(c_int),
    /// A frame's text.
    Bytes(c_int, Vec<u8>),
    /// The socket closed (the server's close).
    Closed(c_int, String),
    /// The socket refused a frame we sent: our write failed, CLOSED io as
    /// in the native build, not the server's EOF.
    Refused(c_int, String),
    /// The socket failed (the browser never says why).
    Failed(c_int),
    /// The host-meta GET with this handle finished: the body, or the HTTP
    /// status it failed with (0 for no answer, CORS included).
    Fetched(c_int, Result<Vec<u8>, c_int>),
    /// The timer fired.
    Timer,
    /// An event for the host.
    Event(Event),
}

struct Mailbox {
    items: RefCell<VecDeque<Item>>,
    /// The next post fires the wake.
    armed: Cell<bool>,
    /// The host's wake; emptied by the handle's drop.
    gate: RefCell<Option<WakeFn>>,
}

impl Mailbox {
    /// Queue `it`, and wake the host when the mailbox had been drained.
    fn post(&self, it: Item) {
        self.items.borrow_mut().push_back(it);
        if self.armed.replace(false) {
            self.fire();
        }
    }

    fn fire(&self) {
        // A wake that somehow reached back into here would find the gate
        // borrowed; it is then skipped rather than a panic.
        if let Ok(g) = self.gate.try_borrow() {
            if let Some(f) = &*g {
                f();
            }
        }
    }

    fn take(&self) -> Option<Item> {
        self.items.borrow_mut().pop_front()
    }
}

/// The mailbox a callback was registered with.
///
/// # Safety
///
/// `ud` is the pointer [`Stream::ud`] handed the browser, which every
/// registration stops reaching before the mailbox is freed (the drop order
/// of [`Stream`]).
unsafe fn mailbox<'a>(ud: *mut c_void) -> Option<&'a Mailbox> {
    // SAFETY: per the contract above.
    unsafe { (ud as *const Mailbox).as_ref() }
}

fn on_open(ud: *mut c_void, socket: c_int) {
    // SAFETY: registered with a live mailbox.
    if let Some(m) = unsafe { mailbox(ud) } {
        m.post(Item::Opened(socket));
    }
}

fn on_message(ud: *mut c_void, socket: c_int, bytes: &[u8]) {
    // SAFETY: registered with a live mailbox.
    if let Some(m) = unsafe { mailbox(ud) } {
        m.post(Item::Bytes(socket, bytes.to_vec()));
    }
}

fn on_closed(ud: *mut c_void, socket: c_int, reason: String) {
    // SAFETY: registered with a live mailbox.
    if let Some(m) = unsafe { mailbox(ud) } {
        m.post(Item::Closed(socket, reason));
    }
}

fn on_error(ud: *mut c_void, socket: c_int) {
    // SAFETY: registered with a live mailbox.
    if let Some(m) = unsafe { mailbox(ud) } {
        m.post(Item::Failed(socket));
    }
}

fn on_fetched(ud: *mut c_void, handle: c_int, result: Result<Vec<u8>, c_int>) {
    // SAFETY: registered with a live mailbox.
    if let Some(m) = unsafe { mailbox(ud) } {
        m.post(Item::Fetched(handle, result));
    }
}

fn on_timer(ud: *mut c_void) {
    // SAFETY: registered with a live mailbox.
    if let Some(m) = unsafe { mailbox(ud) } {
        m.post(Item::Timer);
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

/// What the one timer is for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Deadline {
    /// The host-meta document.
    HostMeta,
    /// The socket's opening.
    Open,
    /// The server's `<close/>` after ours.
    Footer,
}

/// A URL to dial, and where it came from.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Candidate {
    url: String,
    source: &'static str,
}

/// One connection, on the host's thread.
pub struct Stream {
    /// Boxed for a stable address: the browser holds it as every
    /// callback's user data.
    mail: Box<Mailbox>,
    state: State,
    cfg: Option<Config>,
    /// What is still to be dialled, in order.
    plan: VecDeque<Candidate>,
    /// The socket of the candidate being dialled or connected.
    socket: Option<sys::Socket>,
    current: Option<Candidate>,
    fetch: Option<sys::Fetch>,
    /// The host-meta fetch under way is the JSON one (asked once the XML
    /// one named nothing; since 1.2.0).
    fetch_json: bool,
    timer: Option<sys::Timer>,
    deadline: Option<(Instant, Deadline)>,
    /// The last candidate's failure, for the CLOSED that ends the walk.
    failure: Option<(ClosedCode, String)>,
    /// Events made inside [`Stream::poll`], ahead of the mailbox.
    ready: VecDeque<Event>,
    /// A CLOSED is queued: nothing is written any more.
    ended: bool,
    reader: Option<Reader>,
    /// The reader has input it has not been asked about since.
    dirty: bool,
    /// A header went out.
    opened: bool,
    /// `jabber:component:accept` maps to and from `jabber:client`.
    component: bool,
    /// The most one element may take on the wire ([`Stream::set_max_bytes`]).
    max_bytes: Option<usize>,
    link: Option<Link>,
    /// Input after our `<close/>`, searched for the server's.
    seen: Vec<u8>,
    bytes_in: u64,
    bytes_out: u64,
    last_read_ms: u64,
}

impl core::fmt::Debug for Stream {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Stream")
            .field("state", &self.state)
            .field("current", &self.current.as_ref().map(|c| c.url.as_str()))
            .field("opened", &self.opened)
            .finish_non_exhaustive()
    }
}

impl Default for Stream {
    fn default() -> Self {
        Self::new(None)
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        // The gate first: a callback the drops below provoke finds no wake.
        // Then everything the browser could call back from; the mailbox
        // goes last, with the struct.
        self.mail.gate.borrow_mut().take();
        self.socket = None;
        self.fetch = None;
        self.timer = None;
    }
}

impl Stream {
    /// A handle, not connected. `wake` runs from a browser callback (or
    /// inside the host's own call), on the host's one thread; see the
    /// module documentation for when.
    pub fn new(wake: Option<WakeFn>) -> Self {
        Self {
            mail: Box::new(Mailbox {
                items: RefCell::new(VecDeque::new()),
                armed: Cell::new(true),
                gate: RefCell::new(wake),
            }),
            state: State::Idle,
            cfg: None,
            plan: VecDeque::new(),
            socket: None,
            current: None,
            fetch: None,
            fetch_json: false,
            timer: None,
            deadline: None,
            failure: None,
            ready: VecDeque::new(),
            ended: false,
            reader: None,
            dirty: false,
            opened: false,
            component: false,
            max_bytes: None,
            link: None,
            seen: Vec::new(),
            bytes_in: 0,
            bytes_out: 0,
            last_read_ms: 0,
        }
    }

    /// The callbacks' user data: the mailbox's address.
    fn ud(&self) -> *mut c_void {
        let m: &Mailbox = &self.mail;
        m as *const Mailbox as *mut c_void
    }

    fn post(&self, ev: Event) {
        self.mail.post(Item::Event(ev));
    }

    fn ended(&self) -> bool {
        matches!(self.state, State::Closing | State::Done) || self.ended
    }

    /// Start the connection; the outcome arrives as [`Event::Open`] or
    /// [`Event::Closed`]. Once per handle.
    ///
    /// # Errors
    ///
    /// [`StreamError::State`] on a second call, [`StreamError::Arg`] for a
    /// config that cannot work, [`StreamError::Unavailable`] for SRV
    /// without XEP-0156 discovery, which a browser cannot resolve.
    pub fn connect(&mut self, cfg: Config) -> Result<(), StreamError> {
        if self.state != State::Idle {
            return Err(StreamError::State("connect: once per handle".into()));
        }
        if cfg.domain.is_empty() {
            return Err(StreamError::Arg("connect: no domain".into()));
        }
        let plan = match &cfg.endpoint {
            Endpoint::Tcp { host, .. } if host.is_empty() => {
                return Err(StreamError::Arg("connect: a TCP endpoint without a host".into()));
            }
            Endpoint::WebSocket { url } if url.is_empty() => {
                return Err(StreamError::Arg("connect: a WebSocket endpoint without a url".into()));
            }
            Endpoint::Srv if !cfg.discover_websocket => {
                return Err(StreamError::Unavailable(
                    "connect: a browser cannot look SRV records up; name a WebSocket URL or ask for XEP-0156 discovery"
                        .into(),
                ));
            }
            Endpoint::WebSocket { url } => vec![Candidate { url: url.clone(), source: "manual" }],
            Endpoint::Tcp { host, .. } => conventional(host, cfg.tls),
            Endpoint::Srv => Vec::new(),
        };
        self.state = State::Connecting;
        self.plan = plan.into();
        let srv = cfg.endpoint == Endpoint::Srv;
        let domain = cfg.domain.clone();
        if let Endpoint::Tcp { host, .. } = &cfg.endpoint {
            self.post(Event::Log(
                LogLevel::Info,
                format!("{host}: a browser has no TCP; the WebSocket at its conventional path instead"),
            ));
        }
        self.cfg = Some(cfg);
        if srv {
            self.fetch_json = false;
            let at = format!("https://{domain}{}", hostmeta::PATH);
            match sys::Fetch::get(&at, self.ud()) {
                Ok(fetch) => {
                    self.post(Event::Log(LogLevel::Debug, format!("XEP-0156: asking {at}")));
                    self.fetch = Some(fetch);
                    self.arm(hostmeta::FETCH_TIMEOUT, Deadline::HostMeta);
                }
                Err(e) => {
                    self.post(Event::Log(LogLevel::Debug, format!("XEP-0156: {e}")));
                    self.discovered(None);
                    self.flush_ready();
                }
            }
        } else {
            self.dial_next();
            self.flush_ready();
        }
        Ok(())
    }

    /// Outside [`Stream::poll`], what was made for [`Stream::ready`] goes
    /// through the mailbox, so that the wake says so.
    fn flush_ready(&mut self) {
        while let Some(ev) = self.ready.pop_front() {
            self.post(ev);
        }
    }

    /// Set the one timer.
    fn arm(&mut self, after: Duration, what: Deadline) {
        self.deadline = Some((sys::now() + after, what));
        self.timer = Some(sys::Timer::after(after.as_secs_f64() * 1000.0, self.ud()));
    }

    fn disarm(&mut self) {
        self.deadline = None;
        self.timer = None;
    }

    /// Host-meta's answer, or its absence: the plan is the URL it named,
    /// then the conventional ones on the domain.
    fn discovered(&mut self, named: Option<String>) {
        self.fetch = None;
        self.disarm();
        let Some(cfg) = &self.cfg else { return };
        let mut plan: Vec<Candidate> = Vec::new();
        if let Some(url) = named {
            plan.push(Candidate { url, source: "host-meta" });
        }
        for c in conventional(&cfg.domain, cfg.tls) {
            if !plan.iter().any(|p| p.url == c.url) {
                plan.push(c);
            }
        }
        self.plan = plan.into();
        self.dial_next();
    }

    /// Open the next candidate's socket, or end the walk with the last
    /// failure.
    fn dial_next(&mut self) {
        self.socket = None;
        self.current = None;
        self.disarm();
        let Some(c) = self.plan.pop_front() else {
            let (code, reason) = self
                .failure
                .take()
                .unwrap_or_else(|| (ClosedCode::Io, "nothing to dial".into()));
            self.end(code, reason);
            return;
        };
        let (tls, step) = self.cfg.as_ref().map_or((TlsPolicy::Required, STEP_TIMEOUT), |c| (c.tls, c.step_timeout));
        if tls == TlsPolicy::Required && !is_scheme(&c.url, "wss://") {
            let reason = format!("{}: a ws:// WebSocket is not encrypted, and TLS is required", c.url);
            self.ready.push_back(Event::Log(LogLevel::Warn, reason.clone()));
            self.failure = Some((ClosedCode::Tls, reason));
            self.dial_next();
            return;
        }
        self.ready.push_back(Event::Log(LogLevel::Debug, format!("websocket {}", c.url)));
        match sys::Socket::open(&c.url) {
            Ok(socket) => {
                let ud = self.ud();
                self.current = Some(c);
                self.arm(step, Deadline::Open);
                // Registering may deliver a failure at once, into the
                // mailbox, which nothing here holds.
                socket.on_events(ud);
                self.socket = Some(socket);
            }
            Err(e) => {
                let reason = format!("{}: {e}", c.url);
                self.ready.push_back(Event::Log(LogLevel::Warn, reason.clone()));
                self.failure = Some((ClosedCode::Io, reason));
                self.dial_next();
            }
        }
    }

    /// The candidate being dialled failed before it opened: the next.
    fn candidate_failed(&mut self, code: ClosedCode, why: String) {
        let url = self.current.as_ref().map(|c| c.url.clone()).unwrap_or_default();
        let reason = format!("{url}: {why}");
        self.ready.push_back(Event::Log(LogLevel::Warn, reason.clone()));
        self.failure = Some((code, reason));
        self.dial_next();
    }

    /// Queue the end: everything the browser could call back from goes.
    fn end(&mut self, code: ClosedCode, reason: String) {
        self.socket = None;
        self.fetch = None;
        self.disarm();
        self.plan.clear();
        self.ended = true;
        self.ready.push_back(Event::Closed(code, reason));
    }

    fn live(&self, socket: c_int) -> bool {
        self.socket.as_ref().is_some_and(|s| s.is(socket))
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
                    return Some(self.deliver(ev));
                }
            }
            if let Some(ev) = self.ready.pop_front() {
                return Some(self.deliver(ev));
            }
            // The borrow ends with the statement: nothing below holds it.
            let Some(item) = self.mail.take() else {
                self.mail.armed.set(true);
                return None;
            };
            if let Some(ev) = self.process(item) {
                return Some(self.deliver(ev));
            }
        }
    }

    /// The bookkeeping of an event on its way out.
    fn deliver(&mut self, ev: Event) -> Event {
        if matches!(ev, Event::Closed(..)) {
            self.state = State::Done;
            self.reader = None;
            self.dirty = false;
            self.socket = None;
            self.fetch = None;
            self.disarm();
            self.ready.clear();
            self.mail.items.borrow_mut().clear();
        }
        ev
    }

    /// One item of the mailbox, on the host's stack.
    fn process(&mut self, item: Item) -> Option<Event> {
        match item {
            Item::Event(ev) => return Some(ev),
            Item::Opened(h) if self.live(h) && self.state == State::Connecting => {
                self.disarm();
                let c = self.current.clone().unwrap_or(Candidate { url: String::new(), source: "manual" });
                let link = link_of(&c);
                self.reader = Some(Reader::new_stream(Framing::Framed));
                self.link = Some(link.clone());
                self.state = State::Open;
                self.ready.push_back(Event::Open(link));
                return Some(Event::Log(LogLevel::Info, format!("connected to {}", c.url)));
            }
            Item::Bytes(h, b) if self.live(h) => {
                self.bytes_in += b.len() as u64;
                self.last_read_ms = now_ms();
                if self.state == State::Closing {
                    // After our <close/>: only the server's is looked for,
                    // and only the last bytes are kept between frames, so a
                    // flood in the grace costs neither memory nor a rescan.
                    self.seen.extend_from_slice(&b);
                    if self.seen.windows(6).any(|w| w == b"<close") {
                        self.finish_close();
                    } else if self.seen.len() > 5 {
                        let cut = self.seen.len() - 5;
                        self.seen.drain(..cut);
                    }
                } else if let Some(r) = self.reader.as_mut() {
                    r.feed(&b);
                    self.dirty = true;
                }
            }
            Item::Closed(h, why) if self.live(h) => self.dropped(ClosedCode::Eof, why),
            Item::Refused(h, why) if self.live(h) => self.dropped(ClosedCode::Io, why),
            Item::Failed(h) if self.live(h) => self.dropped(ClosedCode::Io, "the connection failed".into()),
            Item::Fetched(h, result) if self.fetch.as_ref().is_some_and(|f| f.is(h)) => {
                let domain = self.cfg.as_ref().map(|c| c.domain.clone()).unwrap_or_default();
                // The page's request has buffered the whole body by now,
                // where the native fetch stops reading past the bound; a
                // document past it is no answer here either.
                let too_long = matches!(&result, Ok(body) if body.len() > hostmeta::MAX_BYTES);
                let named = match &result {
                    Ok(body) if !too_long => hostmeta::websocket_from_document(&String::from_utf8_lossy(body)),
                    _ => None,
                };
                let json = self.fetch_json;
                let which = if json { "host-meta.json" } else { "host-meta" };
                let line = match (&named, &result) {
                    (Some(u), _) => format!("XEP-0156: {domain}'s {which} names {u}"),
                    (None, Ok(_)) if too_long => {
                        format!("XEP-0156: {domain}'s {which} is a document of more than {} bytes", hostmeta::MAX_BYTES)
                    }
                    (None, Ok(_)) => format!("XEP-0156: {domain}'s {which} names no wss:// endpoint"),
                    (None, Err(status)) => format!("XEP-0156: no {which} from {domain} (status {status})"),
                };
                self.ready.push_back(Event::Log(LogLevel::Debug, line));
                // The XML document named nothing (or was not given, CORS
                // included, which a domain may set for its JSON alone): the
                // JSON one, within the same deadline. Not after one too long.
                if named.is_none() && !json && !too_long {
                    let at = format!("https://{domain}{}", hostmeta::JSON_PATH);
                    if let Ok(fetch) = sys::Fetch::get(&at, self.ud()) {
                        self.ready.push_back(Event::Log(LogLevel::Debug, format!("XEP-0156: asking {at}")));
                        self.fetch_json = true;
                        self.fetch = Some(fetch);
                        return None;
                    }
                }
                self.discovered(named);
            }
            Item::Timer => self.timer_fired(),
            // A socket or fetch this stream has moved on from.
            _ => {}
        }
        None
    }

    /// The live socket closed or failed.
    fn dropped(&mut self, code: ClosedCode, why: String) {
        match self.state {
            State::Connecting => {
                // Closed before it opened: a refusal of this candidate.
                let code = if code == ClosedCode::Eof { ClosedCode::Io } else { code };
                self.candidate_failed(code, why);
            }
            State::Closing => self.finish_close(),
            _ => self.end(code, why),
        }
    }

    fn timer_fired(&mut self) {
        let Some((at, what)) = self.deadline else { return };
        let now = sys::now();
        if now < at {
            // Early (a timer the browser rounded down): the rest.
            let left = at - now;
            self.timer = Some(sys::Timer::after(left.as_secs_f64() * 1000.0, self.ud()));
            return;
        }
        self.deadline = None;
        self.timer = None;
        match what {
            Deadline::HostMeta => {
                self.ready.push_back(Event::Log(
                    LogLevel::Debug,
                    format!(
                        "XEP-0156: no host-meta within {}s: the conventional URL",
                        hostmeta::FETCH_TIMEOUT.as_secs()
                    ),
                ));
                self.discovered(None);
            }
            Deadline::Open => {
                let step = self.cfg.as_ref().map_or(STEP_TIMEOUT, |c| c.step_timeout);
                self.candidate_failed(ClosedCode::Timeout, format!("not open within {} ms", step.as_millis()));
            }
            Deadline::Footer => self.finish_close(),
        }
    }

    /// The polite close is over: the server's `<close/>`, its hang-up or
    /// [`CLOSE_GRACE`].
    fn finish_close(&mut self) {
        self.seen.clear();
        self.end(ClosedCode::Eof, "closed by the host".into());
    }

    /// One step of the reader; `None` when it wants more input.
    fn parse(&mut self) -> Option<Event> {
        let r = self.reader.as_mut()?;
        match r.next() {
            Ok(Some(Incoming::Header(h))) => Some(Event::Header(header_event(&h, Framing::Framed))),
            Ok(Some(Incoming::Stanza(el))) => Some(Event::Element(el)),
            Ok(Some(Incoming::Closed)) => Some(Event::Footer(Some(Element::builder("close", NS_FRAMING).build()))),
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
                // the connection, never of the process; what was queued
                // behind it goes with it.
                self.socket = None;
                self.mail.items.borrow_mut().clear();
                self.ready.clear();
                self.ended = true;
                Some(Event::Closed(code, e.to_string()))
            }
        }
    }

    /// End the connection from the host's side for a reason of the core's
    /// own (an element the C view cannot hold): the socket goes, what was
    /// queued goes, and the handle is done. The caller reports the CLOSED.
    pub fn abort(&mut self) {
        self.end(ClosedCode::Io, String::new());
        let _ = self.deliver(Event::Closed(ClosedCode::Io, String::new()));
    }

    /// Write an `<open/>` and restart the reader at the element boundary,
    /// keeping the input not yet parsed. Answers the bytes it took.
    ///
    /// # Errors
    ///
    /// [`StreamError::State`] before OPEN, [`StreamError::Closed`] after the
    /// end or when the header would take the socket's `bufferedAmount` past
    /// [`OUTPUT_CAP`] (which ends the connection), [`StreamError::Arg`] for
    /// an attribute the header cannot carry.
    pub fn open(&mut self, header: &Header) -> Result<usize, StreamError> {
        self.writable("open")?;
        let (text, component) = header_text(header, Framing::Framed)?;
        self.capped(text.len())?;
        self.component = component;
        if let Some(r) = self.reader.as_mut() {
            r.restart();
            self.dirty = true;
        }
        self.opened = true;
        let len = text.len();
        self.frame(text.as_bytes());
        Ok(len)
    }

    /// Whether `len` more bytes keep the socket's `bufferedAmount` within
    /// [`OUTPUT_CAP`]; past it the server is not reading, and the
    /// connection ends here, CLOSED io.
    fn capped(&mut self, len: usize) -> Result<(), StreamError> {
        let queued = self.socket.as_ref().map_or(0, sys::Socket::buffered_amount);
        if queued + len as u64 > OUTPUT_CAP as u64 {
            self.end_here(ClosedCode::Io, output_cap_reason(queued, len));
            return Err(StreamError::Closed);
        }
        Ok(())
    }

    /// Write one element as one frame. Answers the bytes it took.
    ///
    /// # Errors
    ///
    /// [`StreamError::State`] before the first open, [`StreamError::Closed`]
    /// after the end or when the element would take the socket's
    /// `bufferedAmount` past [`OUTPUT_CAP`] (which ends the connection,
    /// CLOSED io), and [`StreamError::Arg`] for an element the writer
    /// refuses or one longer written than the reader's stanza bound
    /// (nothing is written then).
    pub fn send(&mut self, el: &Element) -> Result<usize, StreamError> {
        self.writable("send")?;
        if !self.opened {
            return Err(StreamError::State("send: the stream is not open".into()));
        }
        let out = crate::stream::xml::write_element(el).map_err(|e| StreamError::Arg(format!("send: {e}")))?;
        crate::stream::xml::check_sent(out.len(), self.max_bytes).map_err(|m| StreamError::Arg(format!("send: {m}")))?;
        let len = out.len();
        self.capped(len)?;
        self.frame(&out);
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

    /// One frame on the socket. A refusal is the socket's end, posted
    /// behind whatever the browser has posted already.
    fn frame(&mut self, bytes: &[u8]) {
        let Some(socket) = &self.socket else { return };
        match socket.send_text(bytes) {
            Ok(()) => self.bytes_out += bytes.len() as u64,
            Err(e) => self.mail.post(Item::Refused(socket.handle(), format!("sending a frame: {e}"))),
        }
    }

    /// End the connection: `polite` writes `<close/>` and waits up to
    /// [`CLOSE_GRACE`] for the server's; otherwise the socket is closed at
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
            _ if self.ended => return Err(StreamError::Closed),
            // A polite close under way may be cut short, nothing else.
            State::Closing if polite => return Err(StreamError::Closed),
            _ => {}
        }
        if polite && self.state == State::Open && self.opened {
            self.frame(b"<close xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>");
            self.state = State::Closing;
            self.seen.clear();
            self.arm(CLOSE_GRACE, Deadline::Footer);
            return Ok(());
        }
        self.end_here(ClosedCode::Eof, "closed by the host".into());
        Ok(())
    }

    /// As the native stream's `finish`, which lets a polite close under way
    /// finish before the handle goes. Here the `<close/>` went to the
    /// page's WebSocket when close was called, and the page sends what it
    /// was given whatever becomes of the handle; one thread cannot wait for
    /// more. Always true.
    pub fn finish(&self, _within: std::time::Duration) -> bool {
        true
    }

    /// The connection ends on the host's side, at once: the socket goes,
    /// and with it whatever the browser had posted for it; CLOSED `code`
    /// with `reason` is the one event left to poll.
    fn end_here(&mut self, code: ClosedCode, reason: String) {
        self.state = State::Closing;
        self.socket = None;
        self.fetch = None;
        self.disarm();
        self.plan.clear();
        self.reader = None;
        self.dirty = false;
        self.ready.clear();
        self.mail.items.borrow_mut().clear();
        self.ended = true;
        self.post(Event::Closed(code, reason));
    }

    /// No channel binding: a browser does not expose one.
    ///
    /// # Errors
    ///
    /// [`StreamError::Arg`] for an unknown kind, [`StreamError::Closed`]
    /// after the end, [`StreamError::State`] before OPEN,
    /// [`StreamError::Unavailable`] otherwise.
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
        Err(StreamError::Unavailable("binding: a browser WebSocket exposes no channel binding".into()))
    }

    /// Whether the host's last header declared `jabber:component:accept`.
    pub fn component(&self) -> bool {
        self.component
    }

    /// The most bytes one element may take on the wire from now on (the
    /// server's XEP-0478 `max-bytes`); 0 none beyond the writer's own. As
    /// the native stream's `set_max_bytes`.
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

    /// The counters; `queued_out` is the socket's `bufferedAmount`.
    pub fn stats(&self) -> Stats {
        Stats {
            bytes_in: self.bytes_in,
            bytes_out: self.bytes_out,
            last_read_ms: self.last_read_ms,
            queued_out: self.socket.as_ref().map_or(0, sys::Socket::buffered_amount),
        }
    }
}

/// The URLs a host stands for under `tls`: `wss://` for Required, then
/// `ws://` for Prefer, `ws://` alone for None.
fn conventional(host: &str, tls: TlsPolicy) -> Vec<Candidate> {
    let schemes: &[&str] = match tls {
        TlsPolicy::Required => &["wss"],
        TlsPolicy::Prefer => &["wss", "ws"],
        TlsPolicy::None => &["ws"],
    };
    schemes
        .iter()
        .map(|s| Candidate { url: format!("{s}://{host}{CONVENTIONAL_PATH}"), source: "manual" })
        .collect()
}

fn is_scheme(url: &str, scheme: &str) -> bool {
    url.get(..scheme.len()).is_some_and(|s| s.eq_ignore_ascii_case(scheme))
}

/// The link of an opened candidate: the URL's host and port.
fn link_of(c: &Candidate) -> Link {
    let encrypted = is_scheme(&c.url, "wss://");
    let rest = c.url.split_once("://").map_or(c.url.as_str(), |(_, r)| r);
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    let authority = authority.rsplit_once('@').map_or(authority, |(_, a)| a);
    let (host, port) = if let Some(v6) = authority.strip_prefix('[') {
        match v6.split_once(']') {
            Some((h, p)) => (h, p.strip_prefix(':').and_then(|p| p.parse().ok())),
            None => (v6, None),
        }
    } else {
        match authority.rsplit_once(':') {
            Some((h, p)) => (h, p.parse().ok()),
            None => (authority, None),
        }
    };
    Link {
        transport: "websocket",
        host: host.to_owned(),
        port: port.unwrap_or(if encrypted { 443 } else { 80 }),
        endpoint_source: c.source,
        encrypted,
        ..Link::default()
    }
}

#[cfg(test)]
mod tests;
