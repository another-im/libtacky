//! The stream core's errors: what the XML reader, the transport, the
//! resolver and the wakeup report, each failure of the dial carrying its
//! kind so that the connection's CLOSED code is read off the kind and never
//! off the words.

use core::fmt;

/// What a failure of the dial or the socket was, as the connection's CLOSED
/// event reports it (`ClosedCode`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    /// The name did not resolve, or resolved to no address.
    Resolve,
    /// Every address refused the connection.
    Refused,
    /// A step ran out of time: a connect, a handshake, an answer.
    TimedOut,
    /// TLS could not be set up or did not complete (a refused certificate
    /// is told apart by the handshake's own report).
    Tls,
    /// Anything else on the socket.
    Io,
}

/// What went wrong.
#[derive(Debug)]
#[non_exhaustive]
pub enum Error {
    /// The stream was not well-formed, or used XML the profile forbids.
    Xml(String),
    /// A failure of the dial or the socket, of the given kind.
    Io(Kind, String),
    /// A bounded read or write ran out of time with nothing to report, or a
    /// signal interrupted it first (EINTR, which Android's runtime causes
    /// all the time). Not a failure: the I/O thread uses it to look at its
    /// queues, and a caller with a deadline reads again while time is left.
    Timeout,
    /// The peer closed the connection.
    Closed,
}

// The two constructors serve the transport and the wakeup, which only a
// build with `net` has.
#[cfg_attr(not(feature = "net"), allow(dead_code))]
impl Error {
    /// A failure of kind [`Kind::Io`].
    pub(crate) fn io(msg: impl Into<String>) -> Self {
        Self::Io(Kind::Io, msg.into())
    }

    /// A failure of kind [`Kind::Tls`].
    pub(crate) fn tls(msg: impl Into<String>) -> Self {
        Self::Io(Kind::Tls, msg.into())
    }

    /// The kind of a failure; [`Kind::TimedOut`] for [`Error::Timeout`],
    /// [`Kind::Io`] for the rest.
    pub fn kind(&self) -> Kind {
        match self {
            Self::Io(k, _) => *k,
            Self::Timeout => Kind::TimedOut,
            Self::Xml(_) | Self::Closed => Kind::Io,
        }
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Xml(m) => write!(f, "xml error: {m}"),
            Self::Io(_, m) => write!(f, "io: {m}"),
            Self::Timeout => f.write_str("timed out"),
            Self::Closed => f.write_str("stream closed"),
        }
    }
}

impl core::error::Error for Error {}

/// The kind of an operating system error.
pub(crate) fn kind_of(e: &std::io::Error) -> Kind {
    use std::io::ErrorKind as K;
    match e.kind() {
        K::ConnectionRefused => Kind::Refused,
        K::TimedOut | K::WouldBlock => Kind::TimedOut,
        _ => Kind::Io,
    }
}

impl From<std::io::Error> for Error {
    fn from(e: std::io::Error) -> Self {
        use std::io::ErrorKind::{Interrupted, TimedOut, WouldBlock};
        // An interrupted call is never the connection failing: it was
        // reported as one ("io: Interrupted system call (os error 4)"), and
        // the session redialled.
        if matches!(e.kind(), TimedOut | WouldBlock | Interrupted) {
            return Self::Timeout;
        }
        Self::Io(kind_of(&e), e.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Error as IoError, ErrorKind as K};

    #[test]
    fn every_error_says_what_it_is() {
        assert_eq!(Error::Xml("bad".into()).to_string(), "xml error: bad");
        assert_eq!(Error::Io(Kind::Refused, "no".into()).to_string(), "io: no");
        assert_eq!(Error::Timeout.to_string(), "timed out");
        assert_eq!(Error::Closed.to_string(), "stream closed");
        assert_eq!((Error::Timeout.kind(), Error::Closed.kind()), (Kind::TimedOut, Kind::Io));
    }

    #[test]
    fn an_os_error_has_the_kind_of_its_failure() {
        assert_eq!(kind_of(&IoError::from(K::ConnectionRefused)), Kind::Refused);
        assert_eq!(kind_of(&IoError::from(K::TimedOut)), Kind::TimedOut);
        assert_eq!(kind_of(&IoError::from(K::WouldBlock)), Kind::TimedOut);
        assert_eq!(kind_of(&IoError::from(K::BrokenPipe)), Kind::Io);
    }

    #[test]
    fn an_interrupted_or_timed_out_call_is_a_timeout_and_never_a_failure() {
        for k in [K::TimedOut, K::WouldBlock, K::Interrupted] {
            assert!(matches!(Error::from(IoError::from(k)), Error::Timeout), "{k:?}");
        }
        assert!(matches!(Error::from(IoError::from(K::ConnectionRefused)), Error::Io(Kind::Refused, _)));
    }
}
