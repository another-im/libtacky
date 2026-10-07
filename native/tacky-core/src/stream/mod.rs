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
//! | [`crate::stream::conn`] | [`crate::stream::Stream`]: the handle, the I/O thread, the candidate walk, the preamble, the wake gate, the reader on the host's side |
//!
//! For milestone M1 the transport, the certificate trust, SRV, host-meta,
//! the wakeup and the XML reader are tacky-xmpp's modules, used in place;
//! they move here when that crate goes (M4).

pub mod conn;

pub use conn::{
    Bindings, CLOSE_GRACE, ClosedCode, Config, Endpoint, Event, Header, INPUT_CAP, LogLevel, StreamError, Link,
    Stats, Stream, TlsPolicy, TraceDir, now_ms,
};
