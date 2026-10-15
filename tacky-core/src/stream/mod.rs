//! The stream core: bytes to elements and back on a secured connection
//! (the stream-core design of 2026-10-07, §1.1 and §2.2).
//!
//! One [`crate::stream::Stream`] is one connection. Its I/O thread resolves the domain
//! (SRV, XEP-0156 host-meta), walks the candidates (TCP, the STARTTLS
//! preamble to `<proceed/>`, direct TLS, a WebSocket), verifies the
//! certificate with the host's pins and exceptions, and then only moves
//! bytes: decrypted input into a bounded buffer, the host's elements out.
//! Parsing happens in [`crate::stream::Stream::poll`], on the host's thread, with the
//! bounded reader of [`xml`](crate::stream::xml) in either framing, so that a
//! stream restart ([`crate::stream::Stream::open`] after `<success/>`) resets the reader
//! exactly at the element boundary. Everything an element *means* --
//! authentication, binding, stream management, every stanza -- is the
//! host's.
//!
//! The C ABI over it is `ffi::stream` (`include/tacky_core.h`).
//!
//! | module | holds |
//! |---|---|
//! | [`crate::stream::common`] | what both implementations share: [`Endpoint`](crate::stream::Endpoint), [`TlsPolicy`](crate::stream::TlsPolicy), [`ClosedCode`](crate::stream::ClosedCode), [`Header`](crate::stream::Header), [`Stats`](crate::stream::Stats), [`StreamError`](crate::stream::StreamError), the header's text |
//! | `conn` (every build but the browser's) | [`Stream`](crate::stream::Stream) over an I/O thread: the handle, the thread, the candidate walk, the preamble, the wake gate, the reader on the host's side |
//! | `browser` (`wasm32-unknown-emscripten`) | [`Stream`](crate::stream::Stream) over the page's WebSocket and timers, on the host's one thread: the mailbox, the same wake gate, the same reader |
//! | [`xml`](crate::stream::xml) | the bounded incremental reader and the writer, both framings, and the fragment parser of `ffi::xml` |
//! | [`hostmeta`](crate::stream::hostmeta) | XEP-0156: the host-meta request, the response and the XRD read, without I/O |
//! | [`error`](crate::stream::error) | the errors of the reader and the dial, each failure of the dial with its [`Kind`](crate::stream::error::Kind) |
//! | `transport` (`net`) | TCP, STARTTLS and direct TLS over rustls, WebSocket over tungstenite; the rustls configuration `ffi::net::tls` shares; the host-meta fetch |
//! | `certtrust` (`net`) | the verifier behind the pins and exceptions, the certificate's report, the fingerprints and `tls-server-end-point` |
//! | `socks5` (`net`) | RFC 1928 and RFC 1929: a SOCKS5 proxy in front of the dial, the target named to it, never resolved here |
//! | `srv` (`net`) | RFC 6120 §3.2.1 and XEP-0368 SRV lookups, merged and weighted |
//! | `wakeup` (`net`) | the I/O thread's wakeup and its wait, per platform |
//!
//! The two are one interface: `ffi::stream` is written once over it, and
//! this module's one switch picks the implementation by the target, so the
//! browser's archive carries neither the thread nor rustls, tungstenite or
//! hickory. What only the native build has -- a certificate and its report,
//! the roots, pins and exceptions, the channel bindings -- is the native
//! [`Config`](crate::stream::Config)'s, [`Link`](crate::stream::Link)'s and [`Event`](crate::stream::Event)'s alone.
//!
#[cfg(feature = "net")]
pub mod certtrust;
#[cfg(any(feature = "net", all(feature = "browser", target_os = "emscripten")))]
pub mod common;
pub mod error;
pub mod hostmeta;
#[cfg(feature = "net")]
pub mod socks5;
#[cfg(feature = "net")]
pub mod srv;
#[cfg(feature = "net")]
pub mod transport;
#[cfg(feature = "net")]
pub mod wakeup;
pub mod xml;
#[cfg(all(feature = "net", not(target_os = "emscripten")))]
pub mod conn;
/// The browser's [`Stream`]; on the host only for its tests, over a
/// stand-in for the page (browser/fake.rs). Its Emscripten structs are
/// private bindings, not the library's ABI.
///
/// cbindgen:ignore
#[cfg(any(target_os = "emscripten", test))]
pub mod browser;

#[cfg(all(feature = "browser", target_os = "emscripten"))]
use browser as imp;
#[cfg(all(feature = "net", not(target_os = "emscripten")))]
use conn as imp;

#[cfg(any(feature = "net", all(feature = "browser", target_os = "emscripten")))]
pub use common::{
    CLOSE_GRACE, ClosedCode, Endpoint, Header, LogLevel, OUTPUT_CAP, Stats, StreamError, TlsPolicy, TraceDir, now_ms,
};
#[cfg(all(feature = "net", not(target_os = "emscripten")))]
pub use conn::{Bindings, INPUT_CAP};
#[cfg(any(feature = "net", all(feature = "browser", target_os = "emscripten")))]
pub use imp::{Config, Event, Link, Stream};
