//! The native backend: one thread per connection. It dials by the stream
//! core's resolve and RFC 8305 dial (through a SOCKS5 proxy when one is
//! named), wraps TLS by the stream core's rustls configuration, runs the
//! Upgrade blocking under one deadline for the whole connect, then turns
//! the socket non-blocking and waits on it and on its wakeup together
//! (`stream::wakeup`, the stream's I/O thread's primitive): readable while
//! the host's events are under [`INPUT_CAP`], writable while frames wait,
//! woken by every command and by a poll that drains the events under the
//! bound. The thread ends with the connection; the handle's drop ends it
//! early, without waiting for it.

use std::net::{Shutdown, TcpStream};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use rustls::{ClientConnection, StreamOwned};
use tungstenite::stream::MaybeTlsStream;

use super::session::{self, Session};
use super::{
    CLOSE_WAIT, Command, DEFAULT_TIMEOUT, Event, FailKind, Message, Options, Phase, Refusal, Request, Shared, Target, WakeFn,
    lock,
};
use crate::net::socket::{self as dial, Control, Kind};
use crate::stream::transport::{Restart, StepGuard, TlsTrust, Verdicts, tls_config_flagged};
use crate::stream::wakeup::{self, Wakeup};

type Stream = MaybeTlsStream<Restart<TcpStream>>;

/// How many messages one turn reads before it looks at the host's commands.
const READ_BUDGET: usize = 64;

/// What the handle and the thread share beside [`Shared`].
#[derive(Debug)]
struct Link {
    wakeup: Wakeup,
    ctl: Control,
    /// A clone of the socket while the connect runs, for the drop to cut a
    /// handshake short.
    sock: Mutex<Option<TcpStream>>,
}

/// The handle's side.
#[derive(Debug)]
pub(super) struct Native {
    shared: Arc<Shared>,
    link: Arc<Link>,
}

impl Native {
    pub(super) fn open(req: Request, target: Target, opts: Options, wake: Option<WakeFn>) -> Result<Native, Refusal> {
        let wakeup = Wakeup::new().map_err(|e| Refusal::Io(format!("cannot make the connection's wakeup: {e}")))?;
        let trust = trust(&opts)?;
        let shared = Shared::new(wake);
        let link = Arc::new(Link { wakeup, ctl: Control::new(), sock: Mutex::new(None) });
        let (s2, l2) = (shared.clone(), link.clone());
        std::thread::Builder::new()
            .name("tacky-ws".into())
            .spawn(move || {
                let r = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| run(&s2, &l2, &req, &target, &opts, trust)));
                if let Err(payload) = r {
                    let why = crate::ffi::panic_message(&*payload);
                    match s2.phase() {
                        Phase::Connecting => s2.push([Event::Failed { kind: FailKind::Io, error: why }]),
                        _ => s2.push([Event::Error(why.clone()), Event::Close { code: 1006, reason: why, clean: false }]),
                    }
                }
            })
            .map_err(|e| Refusal::Io(format!("cannot start the connection's thread: {e}")))?;
        Ok(Native { shared, link })
    }

    pub(super) fn send(&self, m: Message) -> Result<(), Refusal> {
        self.shared.command(Command::Send(m))?;
        self.link.wakeup.signal();
        Ok(())
    }

    pub(super) fn ping(&self, payload: &[u8]) -> Result<(), Refusal> {
        self.shared.command(Command::Ping(payload.to_vec()))?;
        self.link.wakeup.signal();
        Ok(())
    }

    pub(super) fn close(&self, code: u16, reason: &str) -> Result<(), Refusal> {
        self.shared.command(Command::Close(code, reason.to_owned()))?;
        self.link.wakeup.signal();
        Ok(())
    }

    pub(super) fn poll(&self) -> Option<Event> {
        let (e, under) = self.shared.pop();
        if under {
            self.link.wakeup.signal();
        }
        e
    }
    #[cfg(test)]
    pub(super) fn held(&self) -> usize {
        self.shared.held()
    }
}

impl Drop for Native {
    fn drop(&mut self) {
        self.shared.end();
        self.link.ctl.cancel();
        if let Some(s) = lock(&self.link.sock).take() {
            let _ = s.shutdown(Shutdown::Both);
        }
        self.link.wakeup.signal();
    }
}

/// The trust a `wss://` connection is checked under: the platform's roots,
/// a PEM file's anchors beside them, the user's overrides.
fn trust(opts: &Options) -> Result<TlsTrust, Refusal> {
    let mut trust = if opts.ca_file.is_empty() {
        TlsTrust::native()
    } else {
        let pem = std::fs::read_to_string(&opts.ca_file).map_err(|e| Refusal::Arg(format!("ca_file {}: {e}", opts.ca_file)))?;
        TlsTrust::from_pem(&pem).map_err(|e| Refusal::Arg(format!("ca_file {}: {e}", opts.ca_file)))?
    };
    trust.overrides = opts.overrides.clone();
    Ok(trust)
}

fn fail_kind(k: Kind) -> FailKind {
    match k {
        Kind::Resolve => FailKind::Resolve,
        Kind::Refused => FailKind::Refused,
        Kind::Timeout => FailKind::Timeout,
        Kind::Io => FailKind::Io,
        Kind::Cancelled => FailKind::Cancelled,
    }
}

/// The connect: the socket, TLS, the Upgrade, within `timeout`.
fn connect(
    link: &Link,
    req: &Request,
    t: &Target,
    opts: &Options,
    trust: &TlsTrust,
) -> Result<(Session<Stream>, Event), (FailKind, String)> {
    let timeout = opts.timeout.unwrap_or(DEFAULT_TIMEOUT);
    let deadline = Instant::now() + timeout;
    let (tcp, peer) =
        dial::connect_via(&t.host, t.port, opts.proxy.as_ref(), timeout, &link.ctl).map_err(|f| (fail_kind(f.kind), f.error))?;
    {
        let mut slot = lock(&link.sock);
        if link.ctl.cancelled() {
            return Err((FailKind::Cancelled, "cancelled".into()));
        }
        *slot = tcp.try_clone().ok();
    }
    let _ = tcp.set_nodelay(true);
    let left = deadline.saturating_duration_since(Instant::now()).max(Duration::from_millis(1));
    tcp.set_read_timeout(Some(left)).map_err(|e| (FailKind::Io, e.to_string()))?;
    tcp.set_write_timeout(Some(left)).map_err(|e| (FailKind::Io, e.to_string()))?;
    // tungstenite drives the Upgrade (and the TLS under it) to its end
    // inside one call: a server answering a byte at a time, each inside
    // the read timeout, would hold it as long as it liked. The guard cuts
    // the socket at the deadline.
    let guard = StepGuard::new(&tcp, deadline);
    let verdicts = Verdicts::default();
    let stream = if t.secure {
        let name = crate::stream::certtrust::server_name(&t.host).map_err(|e| (FailKind::Tls, format!("bad server name {:?}: {e}", t.host)))?;
        let base = tls_config_flagged(trust, &verdicts).map_err(|e| (FailKind::Tls, format!("tls: {e}")))?;
        let mut config = (*base).clone();
        config.alpn_protocols = vec![b"http/1.1".to_vec()];
        let conn = ClientConnection::new(Arc::new(config), name).map_err(|e| (FailKind::Tls, format!("tls: {e}")))?;
        MaybeTlsStream::Rustls(StreamOwned::new(conn, Restart(tcp)))
    } else {
        MaybeTlsStream::Plain(Restart(tcp))
    };
    let shaken = session::handshake(req, t, stream);
    let cut = guard.finish();
    let (ws, protocol) = shaken.map_err(|(k, e)| {
        if link.ctl.cancelled() {
            (FailKind::Cancelled, "cancelled".into())
        } else if cut {
            // Whatever the cut socket made of it (an EOF in the middle of
            // the answer, a TLS record cut short), the deadline came first.
            (FailKind::Timeout, format!("no answer from {}:{} within {}s", t.host, t.port, timeout.as_secs_f32()))
        } else {
            (k, e)
        }
    })?;
    let sock = match ws.get_ref() {
        MaybeTlsStream::Plain(s) => &s.0,
        MaybeTlsStream::Rustls(s) => &s.get_ref().0,
        _ => return Err((FailKind::Io, "an unknown stream".into())),
    };
    sock.set_read_timeout(None).map_err(|e| (FailKind::Io, e.to_string()))?;
    sock.set_write_timeout(None).map_err(|e| (FailKind::Io, e.to_string()))?;
    sock.set_nonblocking(true).map_err(|e| (FailKind::Io, e.to_string()))?;
    let open = Event::Open {
        protocol,
        peer: peer.ip().to_string(),
        port: peer.port(),
        tls: t.secure,
        exception: verdicts.excepted.get(),
        pinned: verdicts.pinned.get(),
    };
    Ok((Session::new(ws), open))
}

fn socket(s: &Session<Stream>) -> Option<&TcpStream> {
    match s.get_ref() {
        MaybeTlsStream::Plain(s) => Some(&s.0),
        MaybeTlsStream::Rustls(s) => Some(&s.get_ref().0),
        _ => None,
    }
}

/// The thread's body.
fn run(shared: &Shared, link: &Link, req: &Request, t: &Target, opts: &Options, trust: TlsTrust) {
    let (mut session, open) = match connect(link, req, t, opts, &trust) {
        Ok(v) => v,
        Err((kind, error)) => {
            shared.push([Event::Failed { kind, error }]);
            return;
        }
    };
    lock(&link.sock).take();
    if shared.gone() {
        return;
    }
    shared.set_phase(Phase::Open);
    shared.push([open]);
    let Some(sock) = socket(&session).and_then(|s| s.try_clone().ok()) else {
        let mut out = Vec::new();
        session.abort("the socket cannot be watched".into(), &mut out);
        shared.push(out);
        return;
    };
    let fd = wakeup::handle(&sock);
    // Taken from the host and not yet flushed, for OUTPUT_CAP's count.
    let mut unflushed = 0usize;
    let mut closing: Option<Instant> = None;
    let mut want_write = false;
    loop {
        if shared.gone() {
            return;
        }
        let commands = shared.take_commands();
        for c in &commands {
            unflushed += match c {
                Command::Send(m) => m.len(),
                Command::Ping(p) => p.len(),
                Command::Close(..) => {
                    closing.get_or_insert(Instant::now() + CLOSE_WAIT);
                    0
                }
            };
        }
        let mut out = Vec::new();
        let room = shared.input_room();
        let read = room > 0;
        let p = session.pump(commands, read, READ_BUDGET, room, &mut out);
        if p.flushed {
            shared.written(unflushed);
            unflushed = 0;
        }
        if p.peer_closed {
            shared.set_phase(Phase::Closing);
            closing.get_or_insert(Instant::now() + CLOSE_WAIT);
        }
        want_write = p.want_write || (want_write && !p.flushed);
        if !p.ended && closing.is_some_and(|d| Instant::now() >= d) {
            session.expire(&mut out);
        }
        let ended = session.ended();
        // A read cut short by the budget or the room may leave messages
        // in the socket or in TLS's buffer, which no poll would announce
        // (a turn of pings alone queues no event); one that produced
        // events may have more behind them too.
        let more = !ended && read && (p.more || !out.is_empty());
        shared.push(out);
        if ended {
            let _ = sock.shutdown(Shutdown::Both);
            return;
        }
        if more && !shared.input_full() {
            continue;
        }
        let timeout = closing.map(|d| d.saturating_duration_since(Instant::now()));
        match wakeup::wait_rw(fd, link.wakeup.handle(), timeout, !shared.input_full(), want_write) {
            Ok((_, _, woke)) => {
                if woke {
                    link.wakeup.drain();
                }
            }
            Err(e) => {
                let mut out = Vec::new();
                session.abort(format!("waiting on the socket: {e}"), &mut out);
                shared.push(out);
                return;
            }
        }
    }
}
