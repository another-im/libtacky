//! The runner's transport thread where the connection ends under it: a close
//! the host asks for while the thread is still writing, a server that never
//! answers the footer or resets the socket instead, a WebSocket write the
//! server cuts short, and a STARTTLS upgrade that cannot be set up. The
//! server is a few lines of script on loopback -- a bare stream in the
//! clear (`Mode::Bare`, `allow_plain`), nothing to negotiate -- so it can
//! stop reading, stay silent or hang up exactly where a test needs it to.

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::mpsc;
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use minidom::Element;
use tacky_xmpp::auth::Credentials;
use tacky_xmpp::fakepeer::{FakePeer, PeerConfig, PeerIdentity, PeerTransport};
use tacky_xmpp::runner::{CLOSE_GRACE, Config, Endpoint, Event, Runner};
use tacky_xmpp::stream::Mode;
use tacky_xmpp::transport::TlsTrust;

const T: Duration = Duration::from_secs(10);
const STREAMS: &str = "http://etherx.jabber.org/streams";
const FRAMING: &str = "urn:ietf:params:xml:ns:xmpp-framing";

/// More than loopback's socket buffers hold, so a write of it blocks until
/// the server reads.
const BIG: usize = 16 * 1024 * 1024;

/// The server's end of the connection, in either framing.
enum Sock {
    Tcp(TcpStream),
    Ws(Box<tungstenite::WebSocket<TcpStream>>),
}

/// What the client sent and the server has not yet waited past.
struct Wire {
    sock: Sock,
    seen: String,
}

impl Wire {
    /// Accept one client on `l`, as a WebSocket when `framed`.
    fn accept(l: &TcpListener, framed: bool) -> Self {
        let (tcp, _) = l.accept().unwrap();
        let sock = if framed {
            // No size limit: the frame that blocks the client's write is
            // larger than tungstenite's default 16 MiB.
            let unlimited = tungstenite::protocol::WebSocketConfig::default().max_frame_size(None).max_message_size(None);
            let ws = tungstenite::accept_hdr_with_config(
                tcp,
                |_req: &tungstenite::handshake::server::Request, mut res: tungstenite::handshake::server::Response| {
                    res.headers_mut()
                        .insert("Sec-WebSocket-Protocol", tungstenite::http::HeaderValue::from_static("xmpp"));
                    Ok(res)
                },
                Some(unlimited),
            )
            .unwrap();
            Sock::Ws(Box::new(ws))
        } else {
            Sock::Tcp(tcp)
        };
        Self { sock, seen: String::new() }
    }

    fn tcp(&self) -> &TcpStream {
        match &self.sock {
            Sock::Tcp(t) => t,
            Sock::Ws(ws) => ws.get_ref(),
        }
    }

    /// More of what the client sent; false once it is gone.
    fn read_some(&mut self) -> bool {
        match &mut self.sock {
            Sock::Tcp(t) => {
                let mut buf = vec![0u8; 256 * 1024];
                match t.read(&mut buf) {
                    Ok(0) | Err(_) => false,
                    Ok(n) => {
                        self.seen.push_str(&String::from_utf8_lossy(&buf[..n]));
                        true
                    }
                }
            }
            Sock::Ws(ws) => match ws.read() {
                Ok(tungstenite::Message::Text(t)) => {
                    self.seen.push_str(t.as_str());
                    true
                }
                Ok(tungstenite::Message::Close(_)) | Err(_) => false,
                Ok(_) => true,
            },
        }
    }

    /// Read until `needle` has arrived, and forget everything up to it.
    fn wait_for(&mut self, needle: &str) {
        loop {
            if let Some(at) = self.seen.find(needle) {
                self.seen.drain(..at + needle.len());
                return;
            }
            // Keep only what could still be the start of the needle.
            let keep = self.seen.len().saturating_sub(needle.len());
            let keep = (keep..=self.seen.len()).find(|i| self.seen.is_char_boundary(*i)).unwrap_or(0);
            self.seen.drain(..keep);
            assert!(self.read_some(), "the client went before sending {needle:?}");
        }
    }

    fn send(&mut self, xml: &str) {
        match &mut self.sock {
            Sock::Tcp(t) => t.write_all(xml.as_bytes()).unwrap(),
            Sock::Ws(ws) => ws.send(tungstenite::Message::Text(xml.into())).unwrap(),
        }
    }

    /// The client's stream opened and answered with `features`.
    fn open(&mut self, features: &str) {
        match self.sock {
            Sock::Tcp(_) => {
                self.wait_for("<stream:stream");
                self.send(&format!(
                    "<?xml version='1.0'?><stream:stream xmlns='jabber:client' xmlns:stream='{STREAMS}' \
                     id='s1' from='example.test' version='1.0'><stream:features>{features}</stream:features>"
                ));
            }
            Sock::Ws(_) => {
                self.wait_for("<open ");
                self.send(&format!("<open xmlns='{FRAMING}' from='example.test' id='s1' version='1.0'/>"));
                self.send(&format!("<stream:features xmlns:stream='{STREAMS}'>{features}</stream:features>"));
            }
        }
    }

    /// The features of a bare stream: the client is ready, with nothing to
    /// negotiate in the way.
    fn sign_in(&mut self) {
        self.open("<register xmlns='http://jabber.org/features/iq-register'/>");
    }

    /// The footer in this framing.
    fn footer(&self) -> String {
        match self.sock {
            Sock::Tcp(_) => "</stream:stream>".to_owned(),
            Sock::Ws(_) => format!("<close xmlns='{FRAMING}'/>"),
        }
    }

    /// Read until the client is gone.
    fn until_gone(&mut self) {
        while self.read_some() {
            let keep = self.seen.len().saturating_sub(64);
            let keep = (keep..=self.seen.len()).find(|i| self.seen.is_char_boundary(*i)).unwrap_or(0);
            self.seen.drain(..keep);
        }
    }
}

/// The runner and a way to wait for its events.
struct Client {
    runner: Runner,
    signal: Arc<(Mutex<bool>, Condvar)>,
}

impl Client {
    fn new(endpoint: Endpoint, tweak: impl FnOnce(&mut Config)) -> Self {
        let signal = Arc::new((Mutex::new(false), Condvar::new()));
        let s2 = signal.clone();
        let runner = Runner::new(Arc::new(move || {
            *s2.0.lock().unwrap() = true;
            s2.1.notify_all();
        }));
        let mut cfg = Config::new("example.test", endpoint, Credentials::new("me", "secret"));
        cfg.resource = Some("desk".into());
        cfg.allow_plain = true;
        cfg.mode = Mode::Bare;
        cfg.auto_reconnect = false;
        tweak(&mut cfg);
        runner.configure(cfg);
        runner.connect().unwrap();
        Self { runner, signal }
    }

    /// The next event `pred` wants, within `T`.
    fn next_matching(&self, mut pred: impl FnMut(&Event) -> bool) -> Event {
        let deadline = Instant::now() + T;
        loop {
            while let Some(ev) = self.runner.next_event() {
                if pred(&ev) {
                    return ev;
                }
            }
            let left = deadline.saturating_duration_since(Instant::now());
            assert!(!left.is_zero(), "no such event within {T:?}");
            let mut flag = self.signal.0.lock().unwrap();
            if !*flag {
                flag = self.signal.1.wait_timeout(flag, left).unwrap().0;
            }
            *flag = false;
        }
    }

    fn expect_ready(&self) {
        let ev = self.next_matching(|e| matches!(e, Event::Ready { .. } | Event::Disconnected { .. } | Event::ConnError { .. }));
        assert!(matches!(ev, Event::Ready { .. }), "{ev:?}");
    }

    /// Why the connection ended, from the event that says so.
    fn expect_end(&self) -> String {
        let ev = self.next_matching(|e| matches!(e, Event::Disconnected { .. } | Event::ConnError { .. } | Event::AuthError { .. }));
        let (Event::Disconnected { reason, .. } | Event::ConnError { reason, .. } | Event::AuthError { reason, .. }) = ev else {
            unreachable!()
        };
        reason
    }
}

fn listener() -> (TcpListener, u16) {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    (l, port)
}

fn tcp(port: u16) -> Endpoint {
    Endpoint::StartTls { host: "127.0.0.1".into(), port }
}

fn ws(port: u16) -> Endpoint {
    Endpoint::WebSocket { url: format!("ws://127.0.0.1:{port}/xmpp-websocket") }
}

/// A message too big for the socket buffers to take at once.
fn big_message() -> Element {
    let mut body: Element = "<body xmlns='jabber:client'/>".parse().unwrap();
    body.append_text_node("x".repeat(BIG));
    let mut m: Element = "<message xmlns='jabber:client' to='you@example.test' id='big'/>".parse().unwrap();
    m.append_child(body);
    m
}

/// The host closes while the thread is still writing a stanza the server
/// is slow to read: the connection is already the runner's past, and what
/// it left in the thread's inbox -- the footer -- still goes out after the
/// stanza, the close is polite, and the server's own footer ends it.
fn a_close_during_a_long_write_still_sends_the_footer_after_it(framed: bool) {
    let (l, port) = listener();
    let (go_tx, go_rx) = mpsc::channel::<()>();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, framed);
        w.sign_in();
        go_rx.recv().unwrap();
        w.wait_for("id='big'");
        w.wait_for("</message>");
        let footer = w.footer();
        w.wait_for(&footer);
        w.send(&footer);
        let t0 = Instant::now();
        w.until_gone();
        t0.elapsed()
    });
    let c = Client::new(if framed { ws(port) } else { tcp(port) }, |_| ());
    c.expect_ready();
    c.runner.send(big_message());
    // Long enough for the thread to be blocked in the write.
    std::thread::sleep(Duration::from_millis(300));
    c.runner.close();
    assert_eq!(c.runner.status().state, "disconnected");
    go_tx.send(()).unwrap();
    let gone_after = server.join().unwrap();
    assert!(gone_after < CLOSE_GRACE, "our footer answered, the socket went at once: {gone_after:?}");
}

#[test]
fn a_close_during_a_long_write_still_sends_the_footer_after_it_over_tcp() {
    a_close_during_a_long_write_still_sends_the_footer_after_it(false);
}

#[test]
fn a_close_during_a_long_write_still_sends_the_footer_after_it_over_a_websocket() {
    a_close_during_a_long_write_still_sends_the_footer_after_it(true);
}

/// The server resets the WebSocket while a frame is still going out: the
/// write fails, and that is the end of the connection, named as the
/// WebSocket's failure.
#[test]
fn a_websocket_write_the_server_resets_ends_the_connection() {
    let (l, port) = listener();
    let (go_tx, go_rx) = mpsc::channel::<()>();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, true);
        w.sign_in();
        go_rx.recv().unwrap();
        // Unread bytes in the buffer: the close is a reset.
        drop(w);
    });
    let c = Client::new(ws(port), |_| ());
    c.expect_ready();
    c.runner.send(big_message());
    std::thread::sleep(Duration::from_millis(300));
    go_tx.send(()).unwrap();
    server.join().unwrap();
    let reason = c.expect_end();
    assert!(reason.starts_with("io: websocket: "), "{reason}");
    assert!(!c.runner.status().connected);
}

/// A polite close to a server that reads the footer and then says nothing
/// and keeps the socket: the client waits [`CLOSE_GRACE`] for the answer,
/// no longer, and hangs up.
#[test]
fn a_footer_nobody_answers_is_waited_for_the_grace_and_no_longer() {
    let (l, port) = listener();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, false);
        w.sign_in();
        w.wait_for("</stream:stream>");
        let t0 = Instant::now();
        w.until_gone();
        t0.elapsed()
    });
    let c = Client::new(tcp(port), |_| ());
    c.expect_ready();
    c.runner.close();
    let waited = server.join().unwrap();
    assert!(waited >= CLOSE_GRACE - Duration::from_millis(200), "{waited:?}");
    assert!(waited < CLOSE_GRACE + Duration::from_secs(3), "{waited:?}");
}

/// A server that resets the connection instead of answering the footer:
/// the wait for its footer ends there, and the socket is let go.
#[test]
fn a_footer_answered_with_a_reset_ends_the_wait() {
    let (l, port) = listener();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, false);
        w.sign_in();
        // The footer arrives and is left unread: dropping the socket over
        // it resets the connection.
        let mut one = [0u8; 1];
        w.tcp().peek(&mut one).unwrap();
        let t0 = Instant::now();
        drop(w);
        t0
    });
    let c = Client::new(tcp(port), |_| ());
    c.expect_ready();
    let t0 = Instant::now();
    c.runner.close();
    let reset_at = server.join().unwrap();
    assert!(reset_at >= t0);
    // The thread finishes on its own; give it the moment it needs to see
    // the reset, which is far less than the grace it would otherwise wait.
    std::thread::sleep(Duration::from_millis(300));
    assert_eq!(c.runner.status().state, "disconnected");
}

/// A trust anchor that is not a certificate is caught when the STARTTLS
/// upgrade builds its TLS configuration: the connection ends there, saying
/// why, before a byte of the handshake.
#[test]
fn a_starttls_upgrade_that_cannot_be_set_up_ends_the_connection() {
    let params = rcgen::CertificateParams::new(vec!["localhost".to_string()]).unwrap();
    let key = rcgen::KeyPair::generate().unwrap();
    let cert = params.self_signed(&key).unwrap();
    let peer = FakePeer::spawn(PeerConfig {
        transport: PeerTransport::StartTls,
        tls: Some(PeerIdentity { cert_der: cert.der().to_vec(), key_der: key.serialize_der() }),
        ..PeerConfig::default()
    });
    let c = Client::new(tcp(peer.addr.port()), |cfg| {
        cfg.allow_plain = false;
        cfg.tls_trust = TlsTrust { extra_roots: vec![b"not a certificate".to_vec()], ..Default::default() };
    });
    let reason = c.expect_end();
    assert!(reason.starts_with("io: bad trust anchor: "), "{reason}");
}

/// A WebSocket frame that stops halfway: tungstenite's read waits for the
/// rest of it, and the thread with it. The connect watchdog still ends the
/// connection on time, from the timer thread, and the socket it cuts is
/// what returns the read.
#[test]
fn a_websocket_frame_cut_off_halfway_still_ends_at_the_connect_timeout() {
    let (l, port) = listener();
    let server = std::thread::spawn(move || {
        let mut w = Wire::accept(&l, true);
        w.wait_for("<open ");
        // A text frame that says 100 bytes follow, and 10 of them.
        if let Sock::Ws(ws) = &mut w.sock {
            ws.get_mut().write_all(b"\x81\x64<open xmln").unwrap();
        }
        w.tcp().set_read_timeout(Some(T)).unwrap();
        w.until_gone();
    });
    let c = Client::new(ws(port), |cfg| cfg.connect_timeout = Duration::from_millis(300));
    let t0 = Instant::now();
    let reason = c.expect_end();
    assert!(reason.contains("timed out"), "{reason}");
    assert!(t0.elapsed() < Duration::from_secs(3), "{:?}", t0.elapsed());
    server.join().unwrap();
}

/// Accepts one connection, reads what the client sends and never answers;
/// returns when the client let the socket go, or `None` if it still held it
/// after `T`.
fn stall_one(l: TcpListener) -> std::thread::JoinHandle<Option<Instant>> {
    std::thread::spawn(move || {
        let (mut sock, _) = l.accept().unwrap();
        sock.set_read_timeout(Some(T)).unwrap();
        let mut buf = [0u8; 4096];
        loop {
            match sock.read(&mut buf) {
                Ok(0) => return Some(Instant::now()),
                Ok(_) => {}
                Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {
                    return None;
                }
                Err(_) => return Some(Instant::now()),
            }
        }
    })
}

/// An endpoint that accepts the TCP connection and then says nothing,
/// where a WebSocket's TLS and HTTP Upgrade run inside the dial: the watchdog
/// gives up on it, and the dial's thread lets the socket go then rather
/// than sit in the handshake for as long as the peer holds the connection
/// (a thread, a socket and a wakeup leaked on every redial).
fn a_stalled_websocket_handshake_is_cut_at_the_connect_timeout(secure: bool) {
    let (l, port) = listener();
    let server = stall_one(l);
    let scheme = if secure { "wss" } else { "ws" };
    let t0 = Instant::now();
    let c = Client::new(Endpoint::WebSocket { url: format!("{scheme}://127.0.0.1:{port}/xmpp-websocket") }, |cfg| {
        cfg.connect_timeout = Duration::from_millis(300);
    });
    let reason = c.expect_end();
    assert!(reason.contains("timed out"), "{reason}");
    let gone = server.join().unwrap().map(|at| at - t0);
    assert!(gone.is_some_and(|d| d < Duration::from_secs(3)), "the socket was let go after {gone:?}");
}

#[test]
fn a_stalled_websocket_handshake_is_cut_at_the_connect_timeout_over_tls() {
    a_stalled_websocket_handshake_is_cut_at_the_connect_timeout(true);
}

#[test]
fn a_stalled_websocket_handshake_is_cut_at_the_connect_timeout_in_the_clear() {
    a_stalled_websocket_handshake_is_cut_at_the_connect_timeout(false);
}
