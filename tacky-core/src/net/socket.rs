//! A connected TCP socket for a host's own protocol, by the stream core's
//! own resolve and dial: the name resolved on a thread of its own and
//! given up on at the deadline or a cancel, the addresses tried RFC 8305's
//! way (staggered 250 ms apart, the families interleaved, the first to
//! connect winning), the whole within one timeout. What runs over the
//! socket -- TLS through the sans-io client (`tacky_net_tls_*`), HTTP, anything
//! else -- is the host's. Its C ABI is `ffi::net::socket`.
//!
//! Blocking: [`connect`] runs on the caller's thread; [`Control`] ends it
//! from another, before the resolver answers or between the attempts.

use std::net::{SocketAddr, TcpStream};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

pub use crate::stream::socks5::Proxy;
use crate::stream::error::{Error, Kind as DialKind};
use crate::stream::transport;

/// How long a connect may take, resolving included, when the caller names
/// no bound.
pub const DEFAULT_TIMEOUT: Duration = Duration::from_secs(30);

/// Why a connect failed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    /// The name did not resolve, or to no address.
    Resolve,
    /// Every address refused the connection.
    Refused,
    /// The timeout passed, resolving or connecting.
    Timeout,
    /// Anything else on the way.
    Io,
    /// [`Control::cancel`] was called.
    Cancelled,
}

impl Kind {
    /// The word a host shows: `resolve`, `refused`, `timeout`, `io`,
    /// `cancelled`.
    pub fn word(self) -> &'static str {
        match self {
            Kind::Resolve => "resolve",
            Kind::Refused => "refused",
            Kind::Timeout => "timeout",
            Kind::Io => "io",
            Kind::Cancelled => "cancelled",
        }
    }
}

/// A failed connect: its kind and the reason in words ("connection
/// refused", "no answer within 0.3s", the resolver's own).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Failure {
    /// Which way it failed.
    pub kind: Kind,
    /// The reason.
    pub error: String,
}

impl std::fmt::Display for Failure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.error)
    }
}

impl std::error::Error for Failure {}

/// The cancel of a connect, from any thread; clones share it.
#[derive(Debug, Clone, Default)]
pub struct Control(Arc<AtomicBool>);

impl Control {
    /// A fresh one.
    pub fn new() -> Self {
        Self::default()
    }

    /// End the connect at its next look (every 50 ms while resolving, at
    /// most 100 ms between attempts). More than once, or after, is nothing.
    pub fn cancel(&self) {
        self.0.store(true, Ordering::SeqCst);
    }

    /// Whether [`Control::cancel`] was called.
    pub fn cancelled(&self) -> bool {
        self.0.load(Ordering::SeqCst)
    }
}

/// A host as the dial takes it: an IPv6 literal without its brackets.
pub fn bare_host(host: &str) -> &str {
    host.strip_prefix('[').and_then(|h| h.strip_suffix(']')).unwrap_or(host)
}

/// The reason an operating system gives, as a person reads it: without
/// its `(os error N)`, a lower-case first letter.
fn plain(reason: &str) -> String {
    let s = match reason.rfind(" (os error ") {
        Some(i) if reason.ends_with(')') => reason.get(..i).unwrap_or(reason),
        _ => reason,
    };
    let mut c = s.chars();
    match c.next() {
        Some(first) => first.to_lowercase().chain(c).collect(),
        None => String::new(),
    }
}

/// A dial's failure as a connect reports it.
fn failure(e: &Error, ctl: &Control) -> Failure {
    if ctl.cancelled() {
        return Failure { kind: Kind::Cancelled, error: "cancelled".into() };
    }
    let kind = match e.kind() {
        DialKind::Resolve => Kind::Resolve,
        DialKind::Refused => Kind::Refused,
        DialKind::TimedOut => Kind::Timeout,
        DialKind::Tls | DialKind::Io => Kind::Io,
    };
    let msg = match e {
        Error::Io(_, m) => m.as_str(),
        _ => "",
    };
    // Through a proxy, "socks5 h:p: ...": the proxy named, so a refusal
    // reads as the proxy's and not the server's, then the reason in its
    // last words.
    if let Some((label, rest)) = msg.split_once(": ").filter(|(l, _)| l.starts_with("socks5 ")) {
        let reason = rest.rsplit_once(": ").map_or(rest, |(_, r)| r);
        return Failure { kind, error: format!("{label}: {}", plain(if reason.is_empty() { kind.word() } else { reason })) };
    }
    // "connecting to h:p: Connection refused (os error 111)": the reason.
    let reason = msg.split_once(": ").map_or(msg, |(_, r)| r);
    let reason = match kind {
        Kind::Refused | Kind::Io => reason.rsplit_once(": ").map_or(reason, |(_, r)| r),
        _ => reason,
    };
    Failure { kind, error: plain(if reason.is_empty() { kind.word() } else { reason }) }
}

/// Connect to `host` (a name or a literal address, IPv6 with or without
/// brackets) on `port` within `timeout`, resolving included; `ctl` ends it
/// early. The socket comes back blocking, as std made it, with the peer's
/// address.
pub fn connect(host: &str, port: u16, timeout: Duration, ctl: &Control) -> Result<(TcpStream, SocketAddr), Failure> {
    connect_via(host, port, None, timeout, ctl)
}

/// [`connect`] through a SOCKS5 `proxy` when there is one: the proxy
/// dialled and asked for `host`, which it resolves itself, the whole
/// within `timeout`. The peer address is then the proxy's.
pub fn connect_via(
    host: &str,
    port: u16,
    proxy: Option<&Proxy>,
    timeout: Duration,
    ctl: &Control,
) -> Result<(TcpStream, SocketAddr), Failure> {
    finish(ctl, |stop| transport::dial_via(bare_host(host), port, proxy, timeout, stop, &|_| {}))
}

/// [`connect`] to another device: an address `host` resolves to that is
/// this device's own (the loopback or the unspecified address, however
/// spelt, IPv4-mapped included) is never dialled, and a host with no
/// other address fails as `resolve`. For an address a peer names, which
/// must not have us probe our own ports. Never through a proxy: there the
/// proxy resolves, and what it reaches is its own host's.
pub fn connect_remote(host: &str, port: u16, timeout: Duration, ctl: &Control) -> Result<(TcpStream, SocketAddr), Failure> {
    finish(ctl, |stop| transport::dial_remote(bare_host(host), port, timeout, stop, &|_| {}))
}

/// [`connect`] to a host of the public internet only: an address `host`
/// resolves to that is this device's, a private, shared, link-local,
/// unique-local, multicast or reserved one is never dialled, and a host
/// with no other address fails as `resolve`. For a fetch nobody asked for
/// (an automatic sticker download), which must not reach the user's own
/// network. Never through a proxy.
pub fn connect_public(host: &str, port: u16, timeout: Duration, ctl: &Control) -> Result<(TcpStream, SocketAddr), Failure> {
    finish(ctl, |stop| transport::dial_public(bare_host(host), port, timeout, stop, &|_| {}))
}

/// A dial run under `ctl`, its socket and peer address or its failure.
fn finish(
    ctl: &Control,
    dial: impl FnOnce(&dyn Fn() -> bool) -> Result<TcpStream, Error>,
) -> Result<(TcpStream, SocketAddr), Failure> {
    if ctl.cancelled() {
        return Err(Failure { kind: Kind::Cancelled, error: "cancelled".into() });
    }
    let stop = || ctl.cancelled();
    let tcp = dial(&stop).map_err(|e| failure(&e, ctl))?;
    if ctl.cancelled() {
        return Err(Failure { kind: Kind::Cancelled, error: "cancelled".into() });
    }
    let peer = tcp.peer_addr().map_err(|e| Failure { kind: Kind::Io, error: plain(&e.to_string()) })?;
    Ok((tcp, peer))
}

#[cfg(test)]
pub(crate) mod tests;
