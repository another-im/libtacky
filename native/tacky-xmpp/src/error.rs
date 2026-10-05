//! Session errors.

use core::fmt;

/// What went wrong.
#[derive(Debug)]
#[non_exhaustive]
pub enum Error {
    /// The stream was not well-formed, or used XML the profile forbids.
    Xml(String),
    /// The server sent a `<stream:error/>`: the condition, and the `<text/>`
    /// it carried, which is where a server says *why* (ejabberd: "Client
    /// acknowledged more stanzas than sent by server" under a bare
    /// `undefined-condition`).
    Stream {
        /// The defined condition, e.g. `undefined-condition`.
        condition: String,
        /// The `<text/>` beside it, if the server sent one.
        text: Option<String>,
    },
    /// Authentication failed on our side of the exchange: no mechanism in
    /// progress, a challenge we could not decode, a server signature that did
    /// not verify. Free text.
    Auth(String),
    /// The server answered SASL with `<failure/>`. The payload is the bare
    /// condition name (`not-authorized`, `account-disabled`,
    /// `credentials-expired`, ... or `undefined-condition`), so a host can
    /// branch on it the way it does on a bind `conflict`.
    SaslFailure(String),
    /// The server offered no mechanism we support.
    NoMechanism,
    /// Resource binding failed.
    Bind(String),
    /// The server required a feature we do not have, or vice versa.
    Negotiation(String),
    /// Transport I/O.
    Io(String),
    /// A bounded read or write ran out of time with nothing to report. Not a
    /// failure: the transport loop uses it to look at its queues.
    Timeout,
    /// The peer closed the stream.
    Closed,
    /// The server ended the stream with RFC 6120's `<see-other-host/>`:
    /// the host (and port) to connect to instead, as it wrote it.
    SeeOtherHost(String),
    /// The server closed an RFC 7395 stream with `<close see-other-uri/>`:
    /// the WebSocket URI to connect to instead (§3.6.1).
    SeeOtherUri(String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Xml(m) => write!(f, "xml error: {m}"),
            Self::Stream { condition, text: Some(t) } => {
                write!(f, "stream error: {condition}: {t}")
            }
            Self::Stream { condition, text: None } => write!(f, "stream error: {condition}"),
            Self::Auth(m) => write!(f, "authentication failed: {m}"),
            Self::SaslFailure(c) => write!(f, "authentication failed: {c}"),
            Self::NoMechanism => f.write_str("no supported SASL mechanism offered"),
            Self::Bind(m) => write!(f, "resource binding failed: {m}"),
            Self::Negotiation(m) => write!(f, "negotiation failed: {m}"),
            Self::Io(m) => write!(f, "io: {m}"),
            Self::Timeout => f.write_str("timed out"),
            Self::Closed => f.write_str("stream closed"),
            Self::SeeOtherHost(h) => write!(f, "stream error: see-other-host: {h}"),
            Self::SeeOtherUri(u) => write!(f, "the server redirects to {u}"),
        }
    }
}

impl core::error::Error for Error {}

impl From<std::io::Error> for Error {
    fn from(e: std::io::Error) -> Self {
        use std::io::ErrorKind::{TimedOut, WouldBlock};
        if matches!(e.kind(), TimedOut | WouldBlock) {
            return Self::Timeout;
        }
        Self::Io(e.to_string())
    }
}
