//! The XMPP connection for one account: negotiation, SASL, transports,
//! XEP-0198 stream management, and one session that keeps the account
//! connected across connections, under a threaded shell or a browser's.
//!
//! Stanzas are [`minidom::Element`] everywhere -- public API and plugins.
//! Typed stanza structs are a convenience layer above this crate, never a
//! replacement. The one rule the crate exists to enforce: a stanza is acked
//! to the server only once the host says it is durable, so a crash between
//! "handled" and "stored" cannot lose what the server was told it may
//! discard. The crate sees no store (LOCALSTORE.md §4, 2026-09-29): the
//! host owns it and says `handled`, then `durable`.
//!
//! # Layers, bottom up
//!
//! | Module | Owns | I/O |
//! |---|---|---|
//! | [`xmlstream`] | the never-closing root element, chunked at any byte | none |
//! | [`stream`] | negotiation: headers, STARTTLS, SASL, bind, SM enable/resume, `<r/>`/`<a/>` | none: bytes in, bytes and events out |
//! | [`auth`] | SASL mechanism choice (SCRAM-SHA-256-PLUS, SCRAM-SHA-256, PLAIN only under TLS) and the XEP-0484 `HT-SHA-256-*` token mechanism | none |
#![cfg_attr(feature = "net", doc = "| [`transport`] | TCP, STARTTLS and direct TLS over rustls, WebSocket (RFC 7395) | blocking sockets (`net` feature) |")]
#![cfg_attr(not(feature = "net"), doc = "| `transport` | TCP, STARTTLS and direct TLS over rustls, WebSocket (RFC 7395) | blocking sockets; needs `net`, which this build has off |")]
//! | [`session`] | the session, once: SM state and the ack the host releases, resume and replay, the connect watchdog, the reconnect schedule, the offline hold, the probes and the keepalive, the clock-jump detector | none: bytes and a clock in, bytes, orders and events out |
#![cfg_attr(feature = "net", doc = "| [`runner`] | the threaded shell of the session: a transport thread per dial with the socket and the wakeup, a timer thread for the waits between connections; no policy of its own | one thread per connection (`net` feature) |")]
#![cfg_attr(not(feature = "net"), doc = "| `runner` | the threaded shell of the session: a transport thread per dial with the socket and the wakeup, a timer thread for the waits between connections; no policy of its own | one thread per connection; needs `net` |")]
#![cfg_attr(feature = "browser", doc = "| [`browser`] | the browser shell of the same session: the page's WebSocket callbacks and `setTimeout` feed it on the host's stack; no policy of its own | the page's WebSocket (`browser` feature) |")]
#![cfg_attr(not(feature = "browser"), doc = "| `browser` | the browser shell of the same session: the page's WebSocket callbacks and `setTimeout` feed it on the host's stack; no policy of its own | the page's WebSocket; needs `browser` |")]
//! | [`api`] | what a host asks a shell for and what it is told back: `Config`, `Endpoint`, `Event`, `Status` | none |
//! | [`plugin`], [`Session`] | namespace-keyed dispatch in fixed stages, and the counting dispatcher for hosts that drive a sans-io loop themselves | none |
#![cfg_attr(feature = "net", doc = "| [`fakepeer`] | an in-process server for tests: real SCRAM, bind, SM, resume | loopback (`net` feature) |")]
#![cfg_attr(not(feature = "net"), doc = "| `fakepeer` | an in-process server for tests: real SCRAM, bind, SM, resume | loopback; needs `net` |")]
//!
#![cfg_attr(feature = "net", doc = "Most hosts want [`runner::Runner`]: configure it once, call")]
#![cfg_attr(feature = "net", doc = "[`runner::Runner::connect`], and exchange [`runner::Event`]s and stanzas.")]
#![cfg_attr(not(feature = "net"), doc = "Most hosts want `runner::Runner` (with the `net` feature): configure it once,")]
#![cfg_attr(not(feature = "net"), doc = "call `connect`, and exchange `runner::Event`s and stanzas.")]
//! Everything below it is public so a host with its own event loop, or no
//! sockets at all (wasm), can drive [`stream::Stream`] directly.
//!
//! # Features
//!
//! - `net` (default): the blocking transports, the runner and the fake peer.
//!   Off, the crate is pure sans-io and depends on nothing that opens a socket;
//!   the example below is then not compiled.
//!
//! # Example
//!
//! A complete session against the in-process peer. A real host dials its
//! server instead and pokes its event loop from the wake callback, which runs
//! on the transport thread and must do nothing else.
//!
#![cfg_attr(feature = "net", doc = "```")]
#![cfg_attr(not(feature = "net"), doc = "```ignore")]
//! use std::sync::{Arc, Condvar, Mutex};
//! use std::time::Duration;
//!
//! use tacky_xmpp::auth::Credentials;
//! use tacky_xmpp::fakepeer::{FakePeer, PeerConfig};
//! use tacky_xmpp::runner::{Config, Event, Runner};
//! use tacky_xmpp::transport::Endpoint;
//! use minidom::Element;
//!
//! let peer = FakePeer::spawn(PeerConfig::default());
//!
//! // The runner signals "events are waiting" through this; the host polls.
//! let wake = Arc::new((Mutex::new(false), Condvar::new()));
//! let w = wake.clone();
//! let runner = Runner::new(Arc::new(move || {
//!     let (flag, cv) = &*w;
//!     *flag.lock().unwrap() = true;
//!     cv.notify_all();
//! }));
//!
//! let mut cfg = Config::new(
//!     "example.test",
//!     Endpoint::StartTls { host: "127.0.0.1".into(), port: peer.addr.port() },
//!     Credentials::new("me", "secret"),
//! );
//! // The in-process peer never offers <starttls/>; a real server does, and
//! // a real host leaves this false (see `Stream::with_allow_plain`).
//! cfg.allow_plain = true;
//! runner.configure(cfg);
//! runner.connect()?;
//!
//! // Poll for events, blocking on the wake in between.
//! let mut next = || loop {
//!     if let Some(ev) = runner.next_event() {
//!         return ev;
//!     }
//!     let (flag, cv) = &*wake;
//!     let mut g = flag.lock().unwrap();
//!     if !*g {
//!         g = cv.wait_timeout(g, Duration::from_secs(5)).unwrap().0;
//!     }
//!     *g = false;
//! };
//! let ready = std::iter::from_fn(|| Some(next()))
//!     .take(50)
//!     .find(|ev| matches!(ev, Event::Ready { .. }))
//!     .expect("the stream became ready");
//! if let Event::Ready { jid, resumed, .. } = ready {
//!     assert_eq!(jid.unwrap().to_string(), "me@example.test/peer-res");
//!     assert!(!resumed);
//! }
//!
//! let msg: Element =
//!     "<message xmlns='jabber:client' to='you@example.test'><body>hi</body></message>".parse()?;
//! runner.send(msg);
//! assert!(peer.expect_stanza(Duration::from_secs(5)).is_some());
//! runner.close();
//! # Ok::<(), Box<dyn std::error::Error>>(())
//! ```
//!
//! The same flow through the C ABI is an XMPP account on the core's frames
//! (`tacky_core_call` / `tacky_core_poll` in the `tacky-core` crate).
//!
//! # Design references
//!
//! Comments throughout this crate and `tacky-core` cite numbered rules
//! (`§4.1`, `§6`, ...). They come from the design document the crates were
//! written against; a third party does not need it, because the rules that
//! matter are restated here, in the numbering the comments use. (The rules
//! about the store itself -- rows, deduplication, presence, archive
//! coverage -- went with the storage crate on 2026-09-29; the store is the
//! host's, LOCALSTORE.md.)
//!
//! | Rule | Meaning |
//! |---|---|
//! | §1 | Stanzas are `minidom::Element`s everywhere; at a byte boundary (C ABI, XML console) they are XML text or a JSON tree, never a frozen struct layout. |
//! | §3 | Transport layering: TLS wraps a byte transport and framing sits above it; the sans-io stream serves TCP, STARTTLS, direct TLS and WebSocket alike. |
//! | §4.1 | Ack a stanza to the server only once the host says what it caused is durable (`handled`, then `durable`). Nothing is acked on the host's behalf. |
//! | §4.9 | Outbound stanzas are counted and queued unacked exactly as XEP-0198 counts them; `h` is what the server has been told. |
//! | §4.10 | Archive coverage (which spans of a conversation are held) is the host's to record, so holes are explicit; the session gives it resume with `<failed h/>`'s count. |
//! | §4.11 | The XEP-0198 resumption record is a credential: the host stores it as one, so a restart can resume rather than rejoin. |
//! | §4.12 | A decryption failure must not lose the stanza; the host keeps the ciphertext and replaces the body after a later successful decryption. |
//! | §4.13 | Plugin stages are fixed: unwrapping (carbons, MAM) runs before decryption, structurally, not by priority. |
//! | §4.14 | Never log a credential, in `Debug` output included. |
//! | §5 | A message's state only moves forward; the signals that advance it (sent, acked, received, read) arrive in any order. |
//! | §6 | Poll, do not push: the library wakes the host with a data-less callback and the host pulls; callbacks never run on a thread the library owns except for that wakeup. |
//! | §9 | Values that cross the C ABI are plain integers and strings; bytes are base64 inside JSON. |

#![warn(missing_docs)]
#![cfg_attr(docsrs, feature(doc_cfg))]

pub mod api;
pub mod auth;
pub mod console;
pub mod error;
#[cfg(feature = "net")]
#[cfg_attr(docsrs, doc(cfg(feature = "net")))]
pub mod certtrust;
#[cfg(feature = "net")]
#[cfg_attr(docsrs, doc(cfg(feature = "net")))]
pub mod fakepeer;
pub mod hostmeta;
pub mod plugin;
#[cfg(feature = "net")]
#[cfg_attr(docsrs, doc(cfg(feature = "net")))]
pub mod runner;
pub mod session;
#[cfg(feature = "net")]
#[cfg_attr(docsrs, doc(cfg(feature = "net")))]
pub mod srv;
pub mod stream;
#[cfg(feature = "net")]
#[cfg_attr(docsrs, doc(cfg(feature = "net")))]
pub mod transport;
#[cfg(feature = "net")]
// Public, hidden, for tacky-core's stream core (its I/O thread waits the
// same way the runner's does) until the module moves there (milestone M4).
#[doc(hidden)]
pub mod wakeup;
#[cfg(feature = "browser")]
#[cfg_attr(docsrs, doc(cfg(feature = "browser")))]
pub mod browser;
pub mod xmlstream;

use minidom::Element;

pub use minidom::Element as Stanza;
pub use plugin::{Cx, Disposition, Outcome, Plugin, Registration, Registry, Stage};

/// The `jabber:client` default namespace.
pub const NS_CLIENT: &str = "jabber:client";

/// One account's inbound pipeline, for a host that drives a sans-io loop
/// itself: the plugin registry and the count of stanzas handled.
///
/// Until 2026-09-29 this also wrote the message row and released the ack
/// against the store's watermark; the store is the host's now
/// (LOCALSTORE.md §4), so what is left is the dispatch in fixed stages and
/// the `h` the host answers `<r/>` with once it has made the stanzas durable.
#[derive(Default)]
pub struct Session {
    registry: Registry,
    /// Stanzas handled, i.e. the value we would put in `<a h='N'/>` (§4.9).
    inbound_h: u32,
}

/// What [`Session::on_stanza`] concluded.
#[derive(Debug)]
pub struct Dispatched {
    /// The stanza as the last stage left it (a carbon unwrapped, a payload
    /// decrypted).
    pub stanza: Element,
    /// Whether it goes on to the host.
    pub disposition: Disposition,
    /// Stanzas plugins asked to send.
    pub send: Vec<Element>,
}

impl core::fmt::Debug for Session {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Session")
            .field("inbound_h", &self.inbound_h)
            .field("registry", &self.registry)
            .finish()
    }
}

impl Session {
    /// A session with no plugins.
    pub fn new() -> Self {
        Self::default()
    }

    /// Register a plugin.
    pub fn add_plugin(&mut self, plugin: Box<dyn Plugin>) {
        self.registry.add(plugin);
    }

    /// Handle one inbound stanza: count it and run it through the stages.
    pub fn on_stanza(&mut self, stanza: Element) -> Dispatched {
        self.inbound_h = self.inbound_h.wrapping_add(1);
        let mut send = Vec::new();
        let mut cx = Cx { send: &mut send };
        let (stanza, disposition) = self.registry.dispatch(&mut cx, stanza);
        Dispatched { stanza, disposition, send }
    }

    /// Stanzas handled so far.
    pub fn inbound_h(&self) -> u32 {
        self.inbound_h
    }
}
