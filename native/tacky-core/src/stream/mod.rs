//! The stream core: bytes to elements and back on a secured connection
//! (the stream-core design of 2026-10-07, §1.1 and §2.2).
//!
//! One [`crate::stream::Stream`] is one connection. Its I/O thread resolves the domain
//! (SRV, XEP-0156 host-meta), walks the candidates (TCP, the STARTTLS
//! preamble to `<proceed/>`, direct TLS, a WebSocket), verifies the
//! certificate with the host's pins and exceptions, and then only moves
//! bytes: decrypted input into a bounded buffer, the host's elements out.
//! Parsing happens in [`crate::stream::Stream::poll`], on the host's thread, with the
//! bounded reader of `tacky_xmpp::xmlstream` in either framing, so that a
//! stream restart ([`crate::stream::Stream::open`] after `<success/>`) resets the reader
//! exactly at the element boundary. Everything an element *means* --
//! authentication, binding, stream management, every stanza -- is the
//! host's.
//!
//! The C ABI over it is `ffi::stream` (`include/tacky_stream.h`).
//!
//! | module | holds |
//! |---|---|
//! | [`crate::stream::common`] | what both implementations share: [`Endpoint`](crate::stream::Endpoint), [`TlsPolicy`](crate::stream::TlsPolicy), [`ClosedCode`](crate::stream::ClosedCode), [`Header`](crate::stream::Header), [`Stats`](crate::stream::Stats), [`StreamError`](crate::stream::StreamError), the header's text |
//! | `conn` (every build but the browser's) | [`Stream`](crate::stream::Stream) over an I/O thread: the handle, the thread, the candidate walk, the preamble, the wake gate, the reader on the host's side |
//! | `browser` (`wasm32-unknown-emscripten`) | [`Stream`](crate::stream::Stream) over the page's WebSocket and timers, on the host's one thread: the mailbox, the same wake gate, the same reader |
//!
//! The two are one interface: `ffi::stream` is written once over it, and
//! this module's one switch picks the implementation by the target, so the
//! browser's archive carries neither the thread nor rustls, tungstenite or
//! hickory. What only the native build has -- a certificate and its report,
//! the roots, pins and exceptions, the channel bindings -- is the native
//! [`Config`](crate::stream::Config)'s, [`Link`](crate::stream::Link)'s and [`Event`](crate::stream::Event)'s alone.
//!
//! For milestone M1 the transport, the certificate trust, SRV, host-meta,
//! the wakeup and the XML reader are tacky-xmpp's modules, used in place;
//! they move here when that crate goes (M4).

pub mod common;
#[cfg(not(target_os = "emscripten"))]
pub mod conn;
/// The browser's [`Stream`]; on the host only for its tests, over a
/// stand-in for the page (browser/fake.rs). Its Emscripten structs are
/// private bindings, not the library's ABI.
///
/// cbindgen:ignore
#[cfg(any(target_os = "emscripten", test))]
pub mod browser;

#[cfg(target_os = "emscripten")]
use browser as imp;
#[cfg(not(target_os = "emscripten"))]
use conn as imp;

pub use common::{CLOSE_GRACE, ClosedCode, Endpoint, Header, LogLevel, Stats, StreamError, TlsPolicy, TraceDir, now_ms};
#[cfg(not(target_os = "emscripten"))]
pub use conn::{Bindings, INPUT_CAP};
pub use imp::{Config, Event, Link, Stream};
