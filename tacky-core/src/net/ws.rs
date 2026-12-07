//! A WebSocket client (RFC 6455) for a host's own protocol: one connection
//! per [`Ws`], text and binary messages both ways, ping and pong, the close
//! handshake with its code and reason. Nothing in it knows what runs over
//! the socket. Its C ABI is `ffi::net::ws` (`tacky_net_ws_*`).
//!
//! Two backends behind one shape, as the stream core has:
//!
//! - **native** (`net`, not the browser build): a thread per connection
//!   dials by the stream core's own resolve and RFC 8305 dial (a SOCKS5
//!   proxy in front when one is named, which then resolves the host),
//!   wraps TLS by the stream core's rustls configuration and trust (the
//!   platform's roots, a PEM file of anchors beside them, the user's pins
//!   and exceptions), and runs tungstenite over it: framing, masking,
//!   fragments, the automatic pong, the close handshake. No compression
//!   (`permessage-deflate` is never offered).
//! - **browser** (`browser` on Emscripten): the page's own WebSocket, whose
//!   callbacks queue the same events. The browser dials, proxies and checks
//!   certificates itself, sends its own pongs, and lets a page send no ping
//!   and set no header: those options are refused there
//!   ([`Refusal::Unavailable`]).
//!
//! Either way the host takes [`Event`]s with [`Ws::poll`] on its own thread,
//! woken by the wake it handed [`Ws::open`] (called from the connection's
//! thread, or from the page's callback in the browser), exactly as a stream's
//! events are taken. The first event is [`Event::Open`] or
//! [`Event::Failed`]; after `Open` come messages, pongs and at most one
//! [`Event::Error`], and the last is always one [`Event::Close`].
//!
//! Bounds: a message (and a frame) of more than [`MAX_MESSAGE`] bytes ends
//! the connection with close code 1009; [`Ws::send`] refuses one that large
//! and refuses more once [`OUTPUT_CAP`] bytes wait to be written; while
//! [`INPUT_CAP`] bytes of events wait to be polled, the native thread stops
//! reading (TCP holds the server back).

use std::collections::VecDeque;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

#[cfg(all(feature = "net", not(target_os = "emscripten")))]
mod native;
#[cfg(feature = "net")]
pub mod session;
#[cfg(any(all(feature = "browser", target_os = "emscripten"), test))]
mod browser;

#[cfg(test)]
mod tests;

/// The largest message, and frame, either way: 1 MiB.
pub const MAX_MESSAGE: usize = 1 << 20;
/// The largest ping payload (a control frame's, RFC 6455 §5.5).
pub const MAX_CONTROL: usize = 125;
/// The longest close reason in bytes (a control frame's 125 less the code).
pub const MAX_REASON: usize = 123;
/// Bytes [`Ws::send`] accepts that the connection has not written yet.
pub const OUTPUT_CAP: usize = 8 << 20;
/// Bytes of events the host has not polled before the native thread stops
/// reading.
pub const INPUT_CAP: usize = 16 << 20;
/// The connect as a whole (resolve, dial, TLS, the HTTP Upgrade) when the
/// caller names no bound.
pub const DEFAULT_TIMEOUT: Duration = Duration::from_secs(30);
/// How long a close waits for the server's close frame (and the end of
/// the connection) before it ends the connection itself.
pub const CLOSE_WAIT: Duration = Duration::from_secs(5);
/// How many extra headers a request may carry.
pub const MAX_HEADERS: usize = 32;
/// How many subprotocols a request may offer.
pub const MAX_PROTOCOLS: usize = 16;
/// The extra headers' names and values together, in bytes.
pub const MAX_HEADER_BYTES: usize = 8 * 1024;

/// Headers the client writes itself, which a caller may not set.
const RESERVED: &[&str] = &[
    "host",
    "connection",
    "upgrade",
    "sec-websocket-key",
    "sec-websocket-version",
    "sec-websocket-protocol",
    "sec-websocket-extensions",
    "sec-websocket-accept",
    "content-length",
    "transfer-encoding",
];

/// A `ws://` or `wss://` URL, taken apart.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Target {
    /// `wss`.
    pub secure: bool,
    /// The host as dialled and named to TLS: an IPv6 literal without its
    /// brackets.
    pub host: String,
    /// The port, the scheme's default (80, 443) when the URL has none.
    pub port: u16,
    /// The `Host` header: the URL's host as written, with its port when
    /// that is not the scheme's default.
    pub authority: String,
    /// The path and query ("/" when the URL has none).
    pub resource: String,
}

impl Target {
    /// Read `url`: `ws` or `wss` (any case), a host, an optional port 1 to
    /// 65535, an optional path and query of visible ASCII; no user or
    /// password ("no credentials in URLs") and no fragment.
    pub fn parse(url: &str) -> Result<Target, String> {
        let (scheme, rest) = url.split_once("://").ok_or_else(|| format!("{url:?} is no ws:// or wss:// URL"))?;
        let secure = match scheme.to_ascii_lowercase().as_str() {
            "wss" => true,
            "ws" => false,
            _ => return Err(format!("{url:?}: the scheme must be ws or wss")),
        };
        if let Some(c) = rest.chars().find(|c| !c.is_ascii_graphic()) {
            return Err(format!("{url:?}: {c:?} has no place in a URL"));
        }
        if rest.contains('#') {
            return Err(format!("{url:?}: a WebSocket URL has no fragment"));
        }
        let cut = rest.find(['/', '?']).unwrap_or(rest.len());
        let (authority, resource) = rest.split_at(cut);
        if authority.contains('@') {
            return Err(format!("{url:?}: no credentials in a URL"));
        }
        let (host, port) = if let Some(after) = authority.strip_prefix('[') {
            let (inside, tail) = after.split_once(']').ok_or_else(|| format!("{url:?}: an unclosed IPv6 literal"))?;
            if inside.parse::<std::net::Ipv6Addr>().is_err() {
                return Err(format!("{url:?}: {inside:?} is no IPv6 address"));
            }
            let port = match tail {
                "" => None,
                t => Some(t.strip_prefix(':').ok_or_else(|| format!("{url:?}: junk after the IPv6 literal"))?),
            };
            (inside, port)
        } else {
            match authority.rsplit_once(':') {
                Some((h, p)) => (h, Some(p)),
                None => (authority, None),
            }
        };
        if host.is_empty() {
            return Err(format!("{url:?}: no host"));
        }
        let default = if secure { 443 } else { 80 };
        let port = match port {
            None => default,
            Some(p) => match p.parse::<u16>() {
                Ok(n) if n > 0 && p.bytes().all(|b| b.is_ascii_digit()) => n,
                _ => return Err(format!("{url:?}: the port must be 1 to 65535")),
            },
        };
        let written = if authority.starts_with('[') { format!("[{host}]") } else { host.to_owned() };
        let authority = if port == default { written } else { format!("{written}:{port}") };
        let resource = match resource {
            "" => "/".to_owned(),
            r if r.starts_with('?') => format!("/{r}"),
            r => r.to_owned(),
        };
        Ok(Target { secure, host: host.to_owned(), port, authority, resource })
    }
}

/// Whether `s` is an RFC 9110 token (a header's name, a subprotocol).
fn is_token(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric() || b"!#$%&'*+-.^_`|~".contains(&b))
}

/// What to connect to and what to say in the Upgrade.
#[derive(Debug, Clone, Default)]
pub struct Request {
    /// The `ws://` or `wss://` URL.
    pub url: String,
    /// Extra headers, in order: names that are tokens and none of the ones
    /// the client writes itself, values without CR, LF or NUL.
    pub headers: Vec<(String, String)>,
    /// Subprotocols offered, in order of preference (none: none offered,
    /// and a server that picks one anyway fails the handshake).
    pub protocols: Vec<String>,
}

impl Request {
    /// Check the request and take its URL apart.
    pub fn check(&self) -> Result<Target, String> {
        let target = Target::parse(&self.url)?;
        if self.headers.len() > MAX_HEADERS {
            return Err(format!("at most {MAX_HEADERS} headers"));
        }
        let mut bytes = 0;
        for (name, value) in &self.headers {
            if !is_token(name) {
                return Err(format!("{name:?} is no header name"));
            }
            if RESERVED.contains(&name.to_ascii_lowercase().as_str()) {
                return Err(format!("the header {name} is the client's own"));
            }
            if value.bytes().any(|b| b == b'\r' || b == b'\n' || b == 0) {
                return Err(format!("the header {name}'s value holds a line break or a NUL"));
            }
            bytes += name.len() + value.len();
        }
        if bytes > MAX_HEADER_BYTES {
            return Err(format!("the headers come to more than {MAX_HEADER_BYTES} bytes"));
        }
        if self.protocols.len() > MAX_PROTOCOLS {
            return Err(format!("at most {MAX_PROTOCOLS} subprotocols"));
        }
        for (i, p) in self.protocols.iter().enumerate() {
            if !is_token(p) {
                return Err(format!("{p:?} is no subprotocol name"));
            }
            if self.protocols.iter().take(i).any(|q| q.eq_ignore_ascii_case(p)) {
                return Err(format!("the subprotocol {p} is offered twice"));
            }
        }
        Ok(target)
    }
}

/// How the native backend reaches the server and whom it trusts. The
/// browser's own dial and trust allow none of it but `timeout`.
#[derive(Debug, Clone, Default)]
pub struct Options {
    /// The connect as a whole; [`DEFAULT_TIMEOUT`] when `None`.
    pub timeout: Option<Duration>,
    /// A SOCKS5 proxy in front: asked for the URL's host, which it
    /// resolves; nothing falls back to a direct connect.
    #[cfg(feature = "net")]
    pub proxy: Option<crate::stream::socks5::Proxy>,
    /// Whether a proxy is named (the browser build, which cannot use one,
    /// refuses it).
    #[cfg(not(feature = "net"))]
    pub proxy: Option<()>,
    /// A PEM file of anchors trusted beside the platform's roots.
    pub ca_file: String,
    /// The user's pins and exceptions for hosts whose certificate does not
    /// verify (CERTPIN), as the TLS client takes them.
    #[cfg(feature = "net")]
    pub overrides: Vec<crate::stream::certtrust::CertOverride>,
    /// Whether any are named (refused by the browser build).
    #[cfg(not(feature = "net"))]
    pub overrides: Vec<()>,
}

/// Why a connect failed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FailKind {
    /// The name did not resolve, or to no address.
    Resolve,
    /// Every address refused the connection.
    Refused,
    /// The timeout passed.
    Timeout,
    /// TLS failed: the certificate, the handshake.
    Tls,
    /// The server answered the Upgrade with something else than a
    /// WebSocket: another status, a subprotocol not offered, a bad accept.
    Handshake,
    /// Anything else on the way.
    Io,
    /// The handle went first.
    Cancelled,
}

impl FailKind {
    /// The word a host shows.
    pub fn word(self) -> &'static str {
        match self {
            FailKind::Resolve => "resolve",
            FailKind::Refused => "refused",
            FailKind::Timeout => "timeout",
            FailKind::Tls => "tls",
            FailKind::Handshake => "handshake",
            FailKind::Io => "io",
            FailKind::Cancelled => "cancelled",
        }
    }
}

/// What a connection reports.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Event {
    /// The handshake is done: messages may be sent.
    Open {
        /// The subprotocol the server chose ("" none).
        protocol: String,
        /// The address reached (the proxy's through one; "" in the
        /// browser).
        peer: String,
        /// The port reached.
        port: u16,
        /// Whether the connection is under TLS.
        tls: bool,
        /// The certificate passed only by the user's exception (anyone on
        /// the path may have presented it).
        exception: bool,
        /// The certificate passed by the user's pin.
        pinned: bool,
    },
    /// The connect failed; nothing follows.
    Failed {
        /// Which way.
        kind: FailKind,
        /// The reason in words.
        error: String,
    },
    /// A text message.
    Text(String),
    /// A binary message.
    Binary(Vec<u8>),
    /// The answer to a ping, its payload.
    Pong(Vec<u8>),
    /// What ended the connection when that was a failure (the socket, TLS,
    /// the protocol, a message too large); a [`Event::Close`] follows.
    Error(String),
    /// The end: the code and reason of the server's close frame (1005 for
    /// one without a code), or 1006 when the connection ended without one,
    /// or 1009 for a message past [`MAX_MESSAGE`]. `clean` when both close
    /// frames were exchanged. Nothing follows.
    Close {
        /// The close code.
        code: u16,
        /// The reason.
        reason: String,
        /// Both sides closed with a frame.
        clean: bool,
    },
}

impl Event {
    /// What the event holds against [`INPUT_CAP`].
    fn weight(&self) -> usize {
        match self {
            Event::Text(t) => t.len(),
            Event::Binary(b) | Event::Pong(b) => b.len(),
            _ => 0,
        }
    }
}

/// A message to send.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Message {
    /// A text frame.
    Text(String),
    /// A binary frame.
    Binary(Vec<u8>),
}

impl Message {
    /// The payload's length.
    pub fn len(&self) -> usize {
        match self {
            Message::Text(t) => t.len(),
            Message::Binary(b) => b.len(),
        }
    }

    /// Whether the payload is empty.
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}

/// Why a call on a [`Ws`] was refused.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Refusal {
    /// A bad argument: the URL, a header, a code, a payload too large.
    Arg(String),
    /// Not now: before `Open`, after a close, after the end.
    State(String),
    /// [`OUTPUT_CAP`] bytes wait already.
    Full(String),
    /// This build cannot (the browser: a proxy, a header, a ping, the
    /// trust options; a build with neither backend: anything).
    Unavailable(String),
    /// The connection's thread could not start.
    Io(String),
}

impl Refusal {
    /// The reason in words.
    pub fn message(&self) -> &str {
        match self {
            Refusal::Arg(m) | Refusal::State(m) | Refusal::Full(m) | Refusal::Unavailable(m) | Refusal::Io(m) => m,
        }
    }
}

/// Check a close code and reason as [`Ws::close`] takes them: 0 is 1000;
/// 1000, or 3000 to 4999 (the registered and private ranges); a reason of at
/// most [`MAX_REASON`] bytes.
pub fn close_args(code: u16, reason: &str) -> Result<u16, Refusal> {
    let code = if code == 0 { 1000 } else { code };
    if code != 1000 && !(3000..=4999).contains(&code) {
        return Err(Refusal::Arg(format!("close code {code}: 1000, or 3000 to 4999")));
    }
    if reason.len() > MAX_REASON {
        return Err(Refusal::Arg(format!("a close reason of at most {MAX_REASON} bytes")));
    }
    Ok(code)
}

/// Check a message as [`Ws::send`] takes it.
pub fn send_args(m: &Message) -> Result<(), Refusal> {
    if m.len() > MAX_MESSAGE {
        return Err(Refusal::Arg(format!("a message of more than {MAX_MESSAGE} bytes")));
    }
    Ok(())
}

/// The host's wake: from the connection's thread, nudge the host's loop.
pub type WakeFn = Box<dyn Fn() + Send + Sync>;

/// Where a connection is, as the host's calls see it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Phase {
    /// Dialling, TLS, the Upgrade.
    Connecting,
    /// Messages go both ways.
    Open,
    /// The host closed: nothing more is sent.
    Closing,
    /// Over: the last event is queued.
    Ended,
}

/// A command from the host to the connection (the native thread's queue,
/// [`session::Session::pump`]'s input).
#[derive(Debug)]
#[cfg_attr(not(all(feature = "net", not(target_os = "emscripten"))), allow(dead_code))]
pub enum Command {
    /// Send a message.
    Send(Message),
    /// Send a ping with this payload.
    Ping(Vec<u8>),
    /// Start the close handshake with this code and reason.
    Close(u16, String),
}

/// What both sides share: the events, the commands, the phase and the wake.
pub(crate) struct Shared {
    state: Mutex<State>,
    /// The host's wake, only ever called with this lock held; emptied by
    /// the handle's end, which waits for a call in flight.
    gate: Mutex<Option<WakeFn>>,
}

#[derive(Default)]
struct State {
    events: VecDeque<Event>,
    /// The events' weight.
    held: usize,
    commands: VecDeque<Command>,
    /// The commands' bytes, and what the native thread took and has not
    /// written yet.
    pending: usize,
    phase: Option<Phase>,
    /// The handle is gone.
    gone: bool,
}

pub(crate) fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

impl std::fmt::Debug for Shared {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Shared").finish_non_exhaustive()
    }
}

// The browser backend uses the events and the phase, not the command queue.
#[cfg_attr(not(all(feature = "net", not(target_os = "emscripten"))), allow(dead_code))]
impl Shared {
    pub(crate) fn new(wake: Option<WakeFn>) -> Arc<Shared> {
        Arc::new(Shared {
            state: Mutex::new(State { phase: Some(Phase::Connecting), ..State::default() }),
            gate: Mutex::new(wake),
        })
    }

    pub(crate) fn phase(&self) -> Phase {
        lock(&self.state).phase.unwrap_or(Phase::Ended)
    }

    pub(crate) fn set_phase(&self, p: Phase) {
        let mut s = lock(&self.state);
        if s.phase != Some(Phase::Ended) {
            s.phase = Some(p);
        }
    }

    pub(crate) fn gone(&self) -> bool {
        lock(&self.state).gone
    }

    /// Queue events and wake the host once; the last of a connection
    /// (Failed, Close) ends it. Nothing is queued once the handle is gone
    /// or the end is.
    pub(crate) fn push(&self, events: impl IntoIterator<Item = Event>) {
        let mut any = false;
        {
            let mut s = lock(&self.state);
            if s.gone {
                return;
            }
            for e in events {
                if s.phase == Some(Phase::Ended) {
                    break;
                }
                if matches!(e, Event::Failed { .. } | Event::Close { .. }) {
                    s.phase = Some(Phase::Ended);
                    s.commands.clear();
                    s.pending = 0;
                }
                s.held += e.weight();
                s.events.push_back(e);
                any = true;
            }
        }
        if any {
            self.wake();
        }
    }

    pub(crate) fn wake(&self) {
        if let Some(f) = &*lock(&self.gate) {
            f();
        }
    }

    /// The next event, and whether that brought the held bytes back under
    /// [`INPUT_CAP`] (the native thread then reads again).
    pub(crate) fn pop(&self) -> (Option<Event>, bool) {
        let mut s = lock(&self.state);
        let before = s.held;
        let e = s.events.pop_front();
        if let Some(e) = &e {
            s.held -= e.weight();
        }
        (e, before >= INPUT_CAP && s.held < INPUT_CAP)
    }

    /// Whether the host holds so much unpolled that reading must wait.
    pub(crate) fn input_full(&self) -> bool {
        lock(&self.state).held >= INPUT_CAP
    }

    /// What the host may still be handed before [`INPUT_CAP`], in bytes.
    pub(crate) fn input_room(&self) -> usize {
        INPUT_CAP.saturating_sub(lock(&self.state).held)
    }

    /// The events' weight now (a test's look).
    #[cfg(test)]
    pub(crate) fn held(&self) -> usize {
        lock(&self.state).held
    }

    /// Queue a command for the native thread, under the phase and the
    /// output bound.
    pub(crate) fn command(&self, c: Command) -> Result<(), Refusal> {
        let mut s = lock(&self.state);
        match s.phase {
            Some(Phase::Open) => {}
            Some(Phase::Connecting) => return Err(Refusal::State("not open yet".into())),
            Some(Phase::Closing) => return Err(Refusal::State("closing".into())),
            _ => return Err(Refusal::State("the connection is over".into())),
        }
        let n = match &c {
            Command::Send(m) => m.len(),
            Command::Ping(p) => p.len(),
            Command::Close(..) => 0,
        };
        if let Command::Send(_) = c
            && s.pending + n > OUTPUT_CAP
        {
            return Err(Refusal::Full(format!("{} bytes wait to be written", s.pending)));
        }
        if let Command::Close(..) = c {
            s.phase = Some(Phase::Closing);
        }
        s.pending += n;
        s.commands.push_back(c);
        Ok(())
    }

    /// Everything the host queued.
    pub(crate) fn take_commands(&self) -> Vec<Command> {
        lock(&self.state).commands.drain(..).collect()
    }

    /// `n` bytes of what the host queued are on the wire.
    pub(crate) fn written(&self, n: usize) {
        let mut s = lock(&self.state);
        s.pending = s.pending.saturating_sub(n);
    }

    /// The handle's end: the wake emptied (waiting for a call in flight),
    /// the events dropped.
    pub(crate) fn end(&self) {
        lock(&self.gate).take();
        let mut s = lock(&self.state);
        s.gone = true;
        s.events.clear();
        s.commands.clear();
        s.held = 0;
    }
}

/// One WebSocket connection, by the backend this build has.
#[derive(Debug)]
pub struct Ws {
    #[cfg(all(feature = "net", not(target_os = "emscripten")))]
    inner: native::Native,
    #[cfg(all(feature = "browser", target_os = "emscripten"))]
    inner: browser::Browser<browser::sys::Emscripten>,
    #[cfg(not(any(all(feature = "net", not(target_os = "emscripten")), all(feature = "browser", target_os = "emscripten"))))]
    inner: std::convert::Infallible,
}

impl Ws {
    /// Start connecting; the first event says how that went (never from
    /// inside this call). `wake` runs when events are queued: on the
    /// connection's thread natively, from the page's callback in the
    /// browser; it must only nudge the host's loop.
    pub fn open(req: Request, opts: Options, wake: Option<WakeFn>) -> Result<Ws, Refusal> {
        let target = req.check().map_err(Refusal::Arg)?;
        #[cfg(all(feature = "net", not(target_os = "emscripten")))]
        {
            native::Native::open(req, target, opts, wake).map(|inner| Ws { inner })
        }
        #[cfg(all(feature = "browser", target_os = "emscripten"))]
        {
            browser::Browser::open(req, target, opts, wake).map(|inner| Ws { inner })
        }
        #[cfg(not(any(all(feature = "net", not(target_os = "emscripten")), all(feature = "browser", target_os = "emscripten"))))]
        {
            let _ = (target, opts, wake);
            Err(Refusal::Unavailable("this build has no WebSocket".into()))
        }
    }

    /// Send a message (once `Open` was polled, before a close).
    pub fn send(&self, m: Message) -> Result<(), Refusal> {
        send_args(&m)?;
        self.inner.send(m)
    }

    /// Send a ping; its pong comes as [`Event::Pong`].
    pub fn ping(&self, payload: &[u8]) -> Result<(), Refusal> {
        if payload.len() > MAX_CONTROL {
            return Err(Refusal::Arg(format!("a ping of at most {MAX_CONTROL} bytes")));
        }
        self.inner.ping(payload)
    }

    /// Start the close handshake (see [`close_args`]); the end comes as
    /// [`Event::Close`], within [`CLOSE_WAIT`].
    pub fn close(&self, code: u16, reason: &str) -> Result<(), Refusal> {
        let code = close_args(code, reason)?;
        self.inner.close(code, reason)
    }

    /// The next event, if one is queued.
    pub fn poll(&self) -> Option<Event> {
        self.inner.poll()
    }
    /// The weight of the events queued (a test's look).
    #[cfg(all(test, feature = "net", not(target_os = "emscripten")))]
    pub(crate) fn held(&self) -> usize {
        self.inner.held()
    }
}

#[cfg(not(any(all(feature = "net", not(target_os = "emscripten")), all(feature = "browser", target_os = "emscripten"))))]
trait Never {
    fn send(&self, m: Message) -> Result<(), Refusal>;
    fn ping(&self, p: &[u8]) -> Result<(), Refusal>;
    fn close(&self, c: u16, r: &str) -> Result<(), Refusal>;
    fn poll(&self) -> Option<Event>;
}

#[cfg(not(any(all(feature = "net", not(target_os = "emscripten")), all(feature = "browser", target_os = "emscripten"))))]
impl Never for std::convert::Infallible {
    fn send(&self, _: Message) -> Result<(), Refusal> {
        match *self {}
    }
    fn ping(&self, _: &[u8]) -> Result<(), Refusal> {
        match *self {}
    }
    fn close(&self, _: u16, _: &str) -> Result<(), Refusal> {
        match *self {}
    }
    fn poll(&self) -> Option<Event> {
        match *self {}
    }
}
