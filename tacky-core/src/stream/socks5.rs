//! A SOCKS5 proxy in front of the dial (RFC 1928, with RFC 1929's
//! username and password): the proxy is dialled as any host is, by
//! [`super::transport`]'s resolve and RFC 8305 attempts, and asked to
//! CONNECT to the target, which it is given as a name (address type 3)
//! and so resolves itself -- the name is never looked up here, which is
//! what a proxy in front of Tor is for. A literal address goes as one.
//!
//! Nothing falls back to a direct connection: a proxy that cannot be
//! reached, refuses the login or cannot reach the target is the dial's
//! failure, of the kind the proxy's answer says (a refusal is
//! [`Kind::Refused`], an unreachable or unresolvable target
//! [`Kind::Resolve`] or [`Kind::Io`], a proxy that stops answering
//! [`Kind::TimedOut`]).
//!
//! The handshake runs within what is left of the dial's step and is given
//! up on when `stop` says so (asked between the reads, at most 100 ms
//! apart). The socket comes back blocking, with no timeouts set: the
//! caller's transport sets its own.

use std::io::{Read, Write};
use std::net::{IpAddr, TcpStream};
use std::time::{Duration, Instant};

use super::error::{Error, Kind};

/// RFC 1928's version byte.
const VERSION: u8 = 5;
/// No authentication.
const METHOD_NONE: u8 = 0x00;
/// RFC 1929 username and password.
const METHOD_PASSWORD: u8 = 0x02;
/// No acceptable method.
const METHOD_REFUSED: u8 = 0xff;
/// RFC 1929's subnegotiation version.
const AUTH_VERSION: u8 = 1;
const CMD_CONNECT: u8 = 1;
const ATYP_V4: u8 = 1;
const ATYP_NAME: u8 = 3;
const ATYP_V6: u8 = 4;

/// How long one read waits before `stop` and the deadline are looked at
/// again.
const POLL: Duration = Duration::from_millis(100);

/// A SOCKS5 proxy: where it is and, when it asks for one, the login.
#[derive(Clone, PartialEq, Eq)]
pub struct Proxy {
    /// Its host: a name or a literal address, IPv6 without brackets.
    pub host: String,
    /// Its port.
    pub port: u16,
    /// RFC 1929's username; with `password` both empty, none is offered.
    pub username: String,
    /// RFC 1929's password.
    pub password: String,
}

impl Proxy {
    /// A proxy at `host`:`port` that asks for no login.
    pub fn new(host: impl Into<String>, port: u16) -> Self {
        Self { host: host.into(), port, username: String::new(), password: String::new() }
    }

    /// Whether a login is offered.
    fn has_login(&self) -> bool {
        !self.username.is_empty() || !self.password.is_empty()
    }
}

// Never the login: a proxy's username is Tor's circuit key, its password a
// secret (§4.14 of the old crate: no credential in Debug).
impl core::fmt::Debug for Proxy {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Proxy")
            .field("host", &self.host)
            .field("port", &self.port)
            .field("login", &self.has_login())
            .finish()
    }
}

impl Drop for Proxy {
    fn drop(&mut self) {
        // SAFETY: zeroing bytes in place keeps the strings valid UTF-8.
        crate::view::wipe(unsafe { self.username.as_mut_vec() }.as_mut_slice());
        crate::view::wipe(unsafe { self.password.as_mut_vec() }.as_mut_slice());
    }
}

impl core::fmt::Display for Proxy {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        if self.host.contains(':') {
            write!(f, "socks5 [{}]:{}", self.host, self.port)
        } else {
            write!(f, "socks5 {}:{}", self.host, self.port)
        }
    }
}

/// Dial `proxy` and have it connect to `host`:`port`, all within `step`;
/// `stop` ends it early. `dial` is the plain dial the proxy is reached by
/// (the transport's own, a test's stand-in).
pub(crate) fn connect(
    proxy: &Proxy,
    host: &str,
    port: u16,
    step: Duration,
    stop: &dyn Fn() -> bool,
    trace: &dyn Fn(String),
    dial: &dyn Fn(&str, u16, Duration) -> Result<TcpStream, Error>,
) -> Result<TcpStream, Error> {
    let deadline = Instant::now() + step;
    let mut tcp = dial(&proxy.host, proxy.port, step).map_err(|e| match e {
        Error::Io(k, m) => Error::Io(k, format!("{proxy}: {m}")),
        e => e,
    })?;
    trace(format!("{proxy}: connected, asking for {host}:{port}"));
    let mut io = Handshake { tcp: &mut tcp, deadline, stop, proxy, step };
    io.run(host, port)?;
    tcp.set_read_timeout(None).map_err(|e| io_error(proxy, &e))?;
    tcp.set_write_timeout(None).map_err(|e| io_error(proxy, &e))?;
    trace(format!("{proxy}: tunnel to {host}:{port} is up"));
    Ok(tcp)
}

fn io_error(proxy: &Proxy, e: &std::io::Error) -> Error {
    Error::Io(super::error::kind_of(e), format!("{proxy}: {e}"))
}

struct Handshake<'a> {
    tcp: &'a mut TcpStream,
    deadline: Instant,
    stop: &'a dyn Fn() -> bool,
    proxy: &'a Proxy,
    step: Duration,
}

impl Handshake<'_> {
    fn fail(&self, kind: Kind, why: impl core::fmt::Display) -> Error {
        Error::Io(kind, format!("{}: {why}", self.proxy))
    }

    /// The time left, or the failure that there is none.
    fn left(&self) -> Result<Duration, Error> {
        if (self.stop)() {
            return Err(self.fail(Kind::Io, "given up"));
        }
        let left = self.deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err(self.fail(Kind::TimedOut, format_args!("no answer within {}s", self.step.as_secs_f32())));
        }
        Ok(left)
    }

    fn send(&mut self, bytes: &[u8]) -> Result<(), Error> {
        let left = self.left()?;
        self.tcp.set_write_timeout(Some(left)).map_err(|e| io_error(self.proxy, &e))?;
        self.tcp.write_all(bytes).map_err(|e| {
            if matches!(e.kind(), std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock) {
                self.fail(Kind::TimedOut, "the proxy stopped reading")
            } else {
                io_error(self.proxy, &e)
            }
        })
    }

    /// Exactly `buf.len()` bytes, POLL at a time so `stop` is heard.
    fn recv(&mut self, buf: &mut [u8]) -> Result<(), Error> {
        let mut got = 0;
        while got < buf.len() {
            let wait = self.left()?.min(POLL);
            self.tcp.set_read_timeout(Some(wait)).map_err(|e| io_error(self.proxy, &e))?;
            match self.tcp.read(&mut buf[got..]) {
                Ok(0) => return Err(self.fail(Kind::Io, "the proxy closed the connection")),
                Ok(n) => got += n,
                Err(e)
                    if matches!(
                        e.kind(),
                        std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock | std::io::ErrorKind::Interrupted
                    ) => {}
                Err(e) => return Err(io_error(self.proxy, &e)),
            }
        }
        Ok(())
    }

    fn run(&mut self, host: &str, port: u16) -> Result<(), Error> {
        let login = self.proxy.has_login();
        // The methods we can do: a login only when we have one to give.
        if login {
            self.send(&[VERSION, 2, METHOD_NONE, METHOD_PASSWORD])?;
        } else {
            self.send(&[VERSION, 1, METHOD_NONE])?;
        }
        let mut chosen = [0u8; 2];
        self.recv(&mut chosen)?;
        if chosen[0] != VERSION {
            return Err(self.fail(Kind::Io, format_args!("not a SOCKS5 proxy (version {})", chosen[0])));
        }
        match chosen[1] {
            METHOD_NONE => {}
            METHOD_PASSWORD if login => self.authenticate()?,
            METHOD_PASSWORD => return Err(self.fail(Kind::Refused, "the proxy wants a username and password")),
            METHOD_REFUSED => return Err(self.fail(Kind::Refused, "the proxy accepts none of our login methods")),
            m => return Err(self.fail(Kind::Io, format_args!("the proxy chose a method we did not offer ({m})"))),
        }
        self.request(host, port)
    }

    /// RFC 1929.
    fn authenticate(&mut self) -> Result<(), Error> {
        let (user, pass) = (self.proxy.username.as_bytes(), self.proxy.password.as_bytes());
        let (Ok(ulen), Ok(plen)) = (u8::try_from(user.len()), u8::try_from(pass.len())) else {
            return Err(self.fail(Kind::Io, "the username and the password are at most 255 bytes each"));
        };
        let mut msg = Vec::with_capacity(3 + user.len() + pass.len());
        msg.push(AUTH_VERSION);
        msg.push(ulen);
        msg.extend_from_slice(user);
        msg.push(plen);
        msg.extend_from_slice(pass);
        let sent = self.send(&msg);
        crate::view::wipe(msg.as_mut_slice());
        sent?;
        let mut status = [0u8; 2];
        self.recv(&mut status)?;
        // RFC 1929 says 1; some proxies answer with SOCKS's own 5, which
        // curl reads past too. Anything else is no answer to a login.
        if status[0] != AUTH_VERSION && status[0] != VERSION {
            return Err(self.fail(Kind::Io, format_args!("not a SOCKS5 login reply (version {})", status[0])));
        }
        if status[1] != 0 {
            return Err(self.fail(Kind::Refused, "the proxy refused the username and password"));
        }
        Ok(())
    }

    fn request(&mut self, host: &str, port: u16) -> Result<(), Error> {
        let mut msg = vec![VERSION, CMD_CONNECT, 0];
        match host.parse::<IpAddr>() {
            Ok(IpAddr::V4(a)) => {
                msg.push(ATYP_V4);
                msg.extend_from_slice(&a.octets());
            }
            Ok(IpAddr::V6(a)) => {
                msg.push(ATYP_V6);
                msg.extend_from_slice(&a.octets());
            }
            Err(_) => {
                let Ok(len) = u8::try_from(host.len()) else {
                    return Err(self.fail(Kind::Resolve, "the host name is longer than 255 bytes"));
                };
                if len == 0 {
                    return Err(self.fail(Kind::Resolve, "no host to connect to"));
                }
                msg.push(ATYP_NAME);
                msg.push(len);
                msg.extend_from_slice(host.as_bytes());
            }
        }
        msg.extend_from_slice(&port.to_be_bytes());
        self.send(&msg)?;
        let mut head = [0u8; 4];
        self.recv(&mut head)?;
        if head[0] != VERSION {
            return Err(self.fail(Kind::Io, format_args!("not a SOCKS5 reply (version {})", head[0])));
        }
        if head[1] != 0 {
            let (kind, why) = reply_failure(head[1]);
            return Err(self.fail(kind, format_args!("{host}:{port}: {why}")));
        }
        // The bound address, which nothing here needs: read past it so the
        // first byte the caller reads is the target's.
        let rest = match head[3] {
            ATYP_V4 => 4 + 2,
            ATYP_V6 => 16 + 2,
            ATYP_NAME => {
                let mut len = [0u8; 1];
                self.recv(&mut len)?;
                usize::from(len[0]) + 2
            }
            a => return Err(self.fail(Kind::Io, format_args!("a reply with an unknown address type ({a})"))),
        };
        let mut skip = vec![0u8; rest];
        self.recv(&mut skip)
    }
}

/// RFC 1928 §6's reply codes as the dial's kinds.
fn reply_failure(code: u8) -> (Kind, &'static str) {
    match code {
        1 => (Kind::Io, "the proxy failed"),
        2 => (Kind::Refused, "the proxy's rules do not allow the connection"),
        3 => (Kind::Io, "the proxy cannot reach that network"),
        // What Tor answers when the name did not resolve.
        4 => (Kind::Resolve, "the proxy cannot reach that host"),
        5 => (Kind::Refused, "the host refused the connection"),
        6 => (Kind::TimedOut, "the host did not answer the proxy in time"),
        7 => (Kind::Io, "the proxy does not do CONNECT"),
        8 => (Kind::Io, "the proxy does not take that kind of address"),
        _ => (Kind::Io, "the proxy answered with an unknown error"),
    }
}

#[cfg(test)]
mod tests;
