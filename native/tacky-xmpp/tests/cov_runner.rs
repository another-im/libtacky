//! The runner's state transitions and failure branches that the main suite
//! in `runner.rs` does not reach: a stream the server ends, the SM queue
//! bound, SASL2 with nothing to sign in
//! with, the host's online word during a dial, polite closes against
//! servers that do not answer the footer, and a TLS burst larger than one
//! read. Loopback only: the in-process peer, or a few lines of scripted
//! server where the peer always answers politely.

use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use tacky_xmpp::auth::Credentials;
use tacky_xmpp::fakepeer::{
    FakePeer, PeerCmd, PeerConfig, PeerEvent, PeerIdentity, PeerTransport,
};
use tacky_xmpp::runner::{Config, Event, MAX_UNACKED, Runner};
use tacky_xmpp::stream::Mode;
use tacky_xmpp::transport::{Endpoint, TlsTrust};
use minidom::Element;

const T: Duration = Duration::from_secs(10);

/// Where the runner's notify lands, so a test can wait for events.
#[derive(Clone, Default)]
struct Signal(Arc<(Mutex<bool>, Condvar)>);

impl Signal {
    fn notify(&self) -> Arc<dyn Fn() + Send + Sync> {
        let s = self.0.clone();
        Arc::new(move || {
            let (m, c) = &*s;
            *m.lock().unwrap() = true;
            c.notify_all();
        })
    }

    /// The next runner event within `T`.
    fn next(&self, runner: &Runner) -> Option<Event> {
        let deadline = Instant::now() + T;
        loop {
            if let Some(ev) = runner.next_event() {
                return Some(ev);
            }
            let (m, c) = &*self.0;
            let mut flag = m.lock().unwrap();
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return None;
            }
            if !*flag {
                let (f, _) = c.wait_timeout(flag, left).unwrap();
                flag = f;
            }
            *flag = false;
        }
    }

    fn next_matching(&self, runner: &Runner, mut pred: impl FnMut(&Event) -> bool) -> Option<Event> {
        loop {
            let ev = self.next(runner)?;
            if pred(&ev) {
                return Some(ev);
            }
        }
    }
}

fn terminal(e: &Event) -> bool {
    matches!(e, Event::Disconnected { .. } | Event::AuthError { .. } | Event::ConnError { .. })
}

fn expect_ready(sig: &Signal, runner: &Runner) {
    match sig.next_matching(runner, |e| matches!(e, Event::Ready { .. }) || terminal(e)) {
        Some(Event::Ready { .. }) => {}
        other => panic!("expected Ready, got {other:?}"),
    }
}

struct Harness {
    peer: FakePeer,
    runner: Runner,
    sig: Signal,
}

impl Harness {
    fn new(cfg: PeerConfig) -> Self {
        let peer = FakePeer::spawn(cfg);
        let sig = Signal::default();
        let runner = Runner::new(sig.notify());
        Self { peer, runner, sig }
    }

    fn config(&self, password: &str) -> Config {
        let mut cfg = Config::new(
            "example.test",
            Endpoint::StartTls { host: "127.0.0.1".into(), port: self.peer.addr.port() },
            Credentials { username: "me".into(), password: password.into(), fast_token: None, oauth_token: None },
        );
        cfg.resource = Some("desk".into());
        cfg.backoff = vec![Duration::from_millis(100)];
        cfg.allow_plain = true;
        cfg
    }

    fn connect_with(&self, cfg: Config) {
        self.runner.configure(cfg);
        self.runner.connect().unwrap();
    }

    fn next_matching(&self, pred: impl FnMut(&Event) -> bool) -> Option<Event> {
        self.sig.next_matching(&self.runner, pred)
    }

    fn expect_ready(&self) {
        expect_ready(&self.sig, &self.runner);
    }
}

fn message(id: &str) -> Element {
    format!("<message xmlns='jabber:client' to='you@example.test' type='chat' id='{id}'><body>{id}</body></message>")
        .parse()
        .unwrap()
}

// ---------------------------------------------------------------------------
// The host's view

#[test]
fn the_stored_config_is_readable_and_the_debug_form_shows_the_status() {
    let h = Harness::new(PeerConfig::default());
    assert!(h.runner.config().is_none());
    let text = format!("{:?}", h.runner);
    assert!(text.starts_with("Runner { status: Status {"), "{text}");
    assert!(text.contains("state: \"disconnected\""), "{text}");

    let mut cfg = h.config("secret");
    cfg.software = Some("Tacky Test".into());
    h.runner.configure(cfg);
    let back = h.runner.config().expect("the config is kept");
    assert_eq!(back.domain, "example.test");
    assert_eq!(back.software.as_deref(), Some("Tacky Test"));
    // Stored, not dialled.
    assert_eq!(h.runner.status().state, "disconnected");
}

#[test]
fn clear_unacked_forgets_both_queues() {
    let h = Harness::new(PeerConfig { answer_r: false, ..PeerConfig::default() });
    // Before any connection: a send waits in `pending`.
    h.runner.send(message("early"));
    assert_eq!(h.runner.status().pending, 1);
    h.runner.clear_unacked();
    assert_eq!(h.runner.status().pending, 0);

    h.connect_with(h.config("secret"));
    h.expect_ready();
    h.runner.send(message("a"));
    h.runner.send(message("b"));
    for want in ["a", "b"] {
        let got = h.peer.expect_stanza(T).expect("the peer receives our message");
        assert_eq!(got.attr("id"), Some(want), "the early stanza was forgotten, not sent");
    }
    // The peer never answers <r/>, so both stay unacknowledged.
    let deadline = Instant::now() + T;
    while h.runner.status().unacked < 2 && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(5));
    }
    assert_eq!(h.runner.status().unacked, 2);
    h.runner.clear_unacked();
    let st = h.runner.status();
    assert_eq!((st.unacked, st.pending), (0, 0));
    assert_eq!(st.state, "connected", "forgetting stanzas does not touch the connection");
}

#[test]
fn set_online_true_during_a_young_dial_leaves_the_dial_alone() {
    let h = Harness::new(
        PeerConfig { handshake_delay: Duration::from_millis(400), ..PeerConfig::default() },
    );
    h.connect_with(h.config("secret"));
    assert_eq!(h.runner.status().state, "connecting");
    assert!(!h.runner.set_online(true), "a dial under way is not restarted");
    h.expect_ready();
    // One connection, not two.
    let connects = h.peer.drain().into_iter().filter(|e| matches!(e, PeerEvent::Connected)).count();
    assert_eq!(connects, 1);
}

// ---------------------------------------------------------------------------
// Ends of a connection

#[test]
fn a_server_that_ends_the_stream_is_a_transport_failure() {
    let h = Harness::new(PeerConfig::default());
    h.connect_with(h.config("secret"));
    h.expect_ready();
    h.peer.cmd(PeerCmd::Close);
    match h.next_matching(terminal) {
        Some(Event::Disconnected { reason, condition }) => {
            assert!(reason.contains("stream closed by the server"), "{reason}");
            assert_eq!(condition, None);
        }
        other => panic!("expected Disconnected, got {other:?}"),
    }
    assert_eq!(h.runner.status().state, "disconnected");
}

#[test]
fn the_sm_queue_bound_ends_a_connection_that_never_acks() {
    let h = Harness::new(PeerConfig { answer_r: false, ..PeerConfig::default() });
    h.connect_with(h.config("secret"));
    h.expect_ready();
    for i in 0..=MAX_UNACKED {
        h.runner.send(message(&format!("m{i}")));
    }
    match h.next_matching(terminal) {
        Some(Event::Disconnected { reason, .. }) => {
            assert_eq!(reason, format!("SM queue full: {} unacknowledged stanzas", MAX_UNACKED + 1));
        }
        other => panic!("expected Disconnected, got {other:?}"),
    }
    // Nothing is thrown away: the whole queue waits for the next session.
    assert_eq!(h.runner.status().unacked, MAX_UNACKED + 1);
}

#[test]
fn sasl2_with_no_password_and_no_token_is_an_auth_error_and_not_retried() {
    let h = Harness::new(PeerConfig { offer_sasl2: true, ..PeerConfig::default() });
    let mut cfg = h.config("");
    cfg.auto_reconnect = true;
    h.connect_with(cfg);
    match h.next_matching(terminal) {
        Some(Event::AuthError { reason, condition, relink }) => {
            assert!(reason.contains("no password and no FAST token"), "{reason}");
            assert_eq!(condition, None);
            assert!(!relink, "no token was refused");
        }
        other => panic!("expected AuthError, got {other:?}"),
    }
    assert_eq!(h.runner.status().state, "disconnected");
    assert!(
        h.peer.wait_for(Duration::from_millis(300), |e| matches!(e, PeerEvent::Sasl2 { .. })).is_none(),
        "nothing was presented to the server"
    );
}

#[test]
fn the_configured_software_and_device_names_go_with_a_sasl2_sign_in() {
    let h = Harness::new(PeerConfig { offer_sasl2: true, ..PeerConfig::default() });
    let mut cfg = h.config("secret");
    cfg.software = Some("Tacky Test".into());
    cfg.device_name = Some("desk".into());
    cfg.user_agent_id = Some("d1f2c1a4-0000-8000-8000-000000000001".into());
    h.connect_with(cfg);
    h.expect_ready();
    match h.peer.wait_for(T, |e| matches!(e, PeerEvent::Sasl2 { .. })) {
        Some(PeerEvent::Sasl2 { user_agent_id, bind, .. }) => {
            assert_eq!(user_agent_id.as_deref(), Some("d1f2c1a4-0000-8000-8000-000000000001"));
            assert!(bind);
        }
        other => panic!("expected the peer to see <authenticate/>, got {other:?}"),
    }
}

// ---------------------------------------------------------------------------
// Polite closes against a scripted server
//
// The fake peer always answers our footer with its own. These two servers
// do not: one hangs up without a word, one says nothing and keeps the
// socket. Mode::Bare keeps the script short -- Ready follows the first
// features, with nothing to authenticate.

/// Read from `sock` until `needle` has arrived; everything read.
fn read_until(sock: &mut std::net::TcpStream, needle: &str) -> String {
    let mut got = Vec::new();
    let mut chunk = [0u8; 4096];
    while !String::from_utf8_lossy(&got).contains(needle) {
        let n = sock.read(&mut chunk).unwrap();
        assert!(n > 0, "the client hung up before sending {needle:?}: {}", String::from_utf8_lossy(&got));
        got.extend_from_slice(&chunk[..n]);
    }
    String::from_utf8_lossy(&got).into_owned()
}

/// Accept one client, open a bare stream with it, wait for its footer, and
/// then do `after` with the socket.
fn scripted_server(
    after: impl FnOnce(std::net::TcpStream) + Send + 'static,
) -> (u16, std::thread::JoinHandle<String>) {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let h = std::thread::spawn(move || {
        let (mut s, _) = l.accept().unwrap();
        read_until(&mut s, "<stream:stream");
        s.write_all(
            b"<?xml version='1.0'?><stream:stream id='s1' from='example.test' version='1.0' \
              xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>\
              <stream:features/>",
        )
        .unwrap();
        let footer = read_until(&mut s, "</stream:stream>");
        after(s);
        footer
    });
    (port, h)
}

fn bare_runner(port: u16) -> (Runner, Signal) {
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    let mut cfg = Config::new(
        "example.test",
        Endpoint::StartTls { host: "127.0.0.1".into(), port },
        Credentials { username: String::new(), password: String::new(), fast_token: None, oauth_token: None },
    );
    cfg.mode = Mode::Bare;
    cfg.allow_plain = true;
    runner.configure(cfg);
    runner.connect().unwrap();
    expect_ready(&sig, &runner);
    (runner, sig)
}

#[test]
fn a_polite_close_to_a_server_that_hangs_up_without_its_footer_is_still_quiet() {
    let (port, server) = scripted_server(drop);
    let (runner, sig) = bare_runner(port);
    runner.close();
    let footer = server.join().unwrap();
    assert!(footer.ends_with("</stream:stream>"), "our footer went out: {footer}");
    // One `disconnected`, and nothing about the socket that went after it.
    assert!(matches!(sig.next(&runner), Some(Event::State("disconnected"))));
    std::thread::sleep(Duration::from_millis(100));
    assert!(runner.next_event().is_none());
    assert_eq!(runner.status().state, "disconnected");
}

#[test]
fn a_polite_close_to_a_silent_server_hangs_up_after_the_grace() {
    let (port, server) = scripted_server(|mut s| {
        // No footer back, and the socket held open: the client must not
        // wait on it for ever. Read until it hangs up.
        let t0 = Instant::now();
        s.set_read_timeout(Some(Duration::from_secs(20))).unwrap();
        let mut rest = Vec::new();
        let _ = s.read_to_end(&mut rest);
        let waited = t0.elapsed();
        assert!(rest.is_empty(), "nothing after the footer: {rest:?}");
        assert!(waited >= Duration::from_millis(1500), "hung up before the grace: {waited:?}");
        assert!(waited < Duration::from_secs(10), "held the socket past the grace: {waited:?}");
    });
    let (runner, sig) = bare_runner(port);
    runner.close();
    assert!(matches!(sig.next(&runner), Some(Event::State("disconnected"))));
    server.join().unwrap();
}

#[test]
fn a_polite_close_reads_past_what_the_server_still_had_to_say_to_its_footer() {
    let (port, server) = scripted_server(|mut s| {
        // A last stanza, a pause, and only then the footer: two reads on
        // the client's side, the first without the footer in it.
        s.write_all(b"<presence xmlns='jabber:client' type='unavailable'/>").unwrap();
        std::thread::sleep(Duration::from_millis(100));
        s.write_all(b"</stream:stream>").unwrap();
        let t0 = Instant::now();
        s.set_read_timeout(Some(Duration::from_secs(20))).unwrap();
        let mut rest = Vec::new();
        let _ = s.read_to_end(&mut rest);
        assert!(t0.elapsed() < Duration::from_millis(1000), "the client waited out the grace: {:?}", t0.elapsed());
    });
    let (runner, sig) = bare_runner(port);
    runner.close();
    assert!(matches!(sig.next(&runner), Some(Event::State("disconnected"))));
    server.join().unwrap();
    assert!(runner.next_event().is_none(), "nothing the server said after the close reaches the host");
}

// ---------------------------------------------------------------------------
// TLS

/// A self-signed certificate for `localhost`, as in `tls.rs`.
fn identity() -> PeerIdentity {
    let mut params = rcgen::CertificateParams::new(vec!["localhost".to_string()]).unwrap();
    params.subject_alt_names.push(rcgen::SanType::IpAddress(std::net::IpAddr::from([127, 0, 0, 1])));
    let key = rcgen::KeyPair::generate().unwrap();
    let cert = params.self_signed(&key).unwrap();
    PeerIdentity { cert_der: cert.der().to_vec(), key_der: key.serialize_der() }
}

/// A stanza bigger than one read of the socket arrives whole: TLS hands
/// over part of what it decrypted, and the rest is read from its buffer
/// rather than waited for on a socket that has nothing more to say.
#[test]
fn a_tls_burst_larger_than_one_read_arrives_whole() {
    let id = identity();
    let peer = FakePeer::spawn(PeerConfig {
        domain: "localhost".into(),
        transport: PeerTransport::DirectTls,
        tls: Some(id.clone()),
        ..PeerConfig::default()
    });
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    let mut cfg = Config::new(
        "localhost",
        Endpoint::DirectTls { host: "127.0.0.1".into(), port: peer.addr.port() },
        Credentials { username: "me".into(), password: "secret".into(), fast_token: None, oauth_token: None },
    );
    cfg.resource = Some("desk".into());
    cfg.tls_trust = TlsTrust { extra_roots: vec![id.cert_der], ..Default::default() };
    runner.configure(cfg);
    runner.connect().unwrap();
    expect_ready(&sig, &runner);
    assert!(runner.status().encrypted);

    let body = "x".repeat(40_000);
    peer.send(format!(
        "<message xmlns='jabber:client' from='you@localhost/p' type='chat' id='big'><body>{body}</body></message>"
    ));
    match sig.next_matching(&runner, |e| matches!(e, Event::Stanza { .. }) || terminal(e)) {
        Some(Event::Stanza { stanza, .. }) => {
            assert_eq!(stanza.attr("id"), Some("big"));
            assert_eq!(stanza.get_child("body", "jabber:client").unwrap().text().len(), 40_000);
        }
        other => panic!("expected the stanza, got {other:?}"),
    }
}

// ---------------------------------------------------------------------------
// Out of descriptors

/// A process out of file descriptors cannot make the wakeup a dial needs.
/// Every path that redials on its own -- the backoff timer,
/// `network_changed`, `set_online(true)` -- then reports the failure as a
/// transport failure and keeps its schedule, rather than losing the error
/// or the session. Run in a child process (the descriptor limit is
/// process-wide); ignored when run directly.
#[test]
#[ignore = "run by a_dial_that_cannot_make_its_wakeup_is_reported_and_retried"]
fn child_out_of_descriptors() {
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    let port = {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        l.local_addr().unwrap().port()
    };
    let mut cfg = Config::new(
        "example.test",
        Endpoint::StartTls { host: "127.0.0.1".into(), port },
        Credentials::new("me", "secret"),
    );
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_millis(50)];
    runner.configure(cfg);
    runner.connect().unwrap();
    match sig.next_matching(&runner, terminal) {
        Some(Event::ConnError { reason, .. }) => assert!(reason.contains("connecting to"), "{reason}"),
        other => panic!("expected the refused port first, got {other:?}"),
    }

    // Use up every descriptor the process may have.
    let lim = libc::rlimit { rlim_cur: 256, rlim_max: 256 };
    // SAFETY: a plain syscall on a struct we own.
    assert_eq!(unsafe { libc::setrlimit(libc::RLIMIT_NOFILE, &lim) }, 0);
    let mut held = Vec::new();
    while let Ok(f) = std::fs::File::open("/dev/null") {
        held.push(f);
    }

    let starved = |sig: &Signal, runner: &Runner| match sig.next_matching(runner, terminal) {
        Some(Event::ConnError { reason, .. }) => {
            assert!(reason.contains("eventfd") && reason.contains("Too many open files"), "{reason}")
        }
        other => panic!("expected a starved dial, got {other:?}"),
    };
    // The backoff timer's own redial.
    starved(&sig, &runner);
    // The host's two ways of saying "try now".
    assert!(runner.network_changed());
    starved(&sig, &runner);
    assert!(runner.set_online(true));
    starved(&sig, &runner);
    assert_eq!(runner.status().state, "waiting", "still scheduled, not given up");

    drop(held);
    runner.close();
    assert_eq!(runner.status().state, "disconnected");
}

#[test]
fn a_dial_that_cannot_make_its_wakeup_is_reported_and_retried() {
    let st = std::process::Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "child_out_of_descriptors", "--ignored", "--test-threads=1"])
        .status()
        .unwrap();
    assert!(st.success(), "the child's assertion failed: {st:?}");
}

// ---------------------------------------------------------------------------
// WebSocket

/// A good frame followed in the same burst by one that is not a WebSocket
/// frame at all: the sweep for buffered frames hits the bad one and the
/// connection ends as a transport failure naming the WebSocket layer.
#[test]
fn a_malformed_websocket_frame_behind_a_good_one_ends_the_connection() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let (ready_tx, ready_rx) = std::sync::mpsc::channel::<()>();
    let server = std::thread::spawn(move || {
        let (s, _) = l.accept().unwrap();
        let mut ws = tungstenite::accept_hdr(
            s,
            |_req: &tungstenite::handshake::server::Request,
             mut res: tungstenite::handshake::server::Response| {
                res.headers_mut()
                    .insert("Sec-WebSocket-Protocol", tungstenite::http::HeaderValue::from_static("xmpp"));
                Ok(res)
            },
        )
        .unwrap();
        let open = ws.read().unwrap();
        assert!(open.to_text().unwrap().starts_with("<open "), "{open:?}");
        ws.send(tungstenite::Message::Text(
            "<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' from='example.test' id='s1' version='1.0'/>".into(),
        ))
        .unwrap();
        ws.send(tungstenite::Message::Text(
            "<stream:features xmlns:stream='http://etherx.jabber.org/streams'/>".into(),
        ))
        .unwrap();
        ready_rx.recv().unwrap();
        // Server frames are unmasked: FIN|Text, the length, the payload;
        // then FIN with the reserved opcode 0xF, which no frame may carry.
        let good = b"<message xmlns='jabber:client' id='ok'/>";
        let mut burst = vec![0x81, good.len() as u8];
        burst.extend_from_slice(good);
        burst.extend_from_slice(&[0x8F, 0x00]);
        ws.get_mut().write_all(&burst).unwrap();
        // Hold the socket until the client lets go.
        let mut rest = Vec::new();
        let _ = ws.get_mut().read_to_end(&mut rest);
    });

    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    let mut cfg = Config::new(
        "example.test",
        Endpoint::WebSocket { url: format!("ws://127.0.0.1:{port}/xmpp-websocket") },
        Credentials::new("", ""),
    );
    cfg.mode = Mode::Bare;
    runner.configure(cfg);
    runner.connect().unwrap();
    // Bare mode: Ready, then the features as a stanza.
    expect_ready(&sig, &runner);
    ready_tx.send(()).unwrap();
    match sig.next_matching(&runner, |e| terminal(e) || matches!(e, Event::Stanza { stanza, .. } if stanza.attr("id") == Some("ok"))) {
        Some(Event::Disconnected { reason, .. }) => assert!(reason.contains("websocket"), "{reason}"),
        other => panic!("expected the connection to end, got {other:?}"),
    }
    server.join().unwrap();
}

// ---------------------------------------------------------------------------
// Out of threads

/// A reconnect that cannot be scheduled -- the process may start no more
/// threads -- is not left `waiting` for a timer that does not exist: the
/// host hears why and the session is `disconnected`, the next connect its
/// own to make. Run in a child process whose thread limit is dropped to
/// nothing once the timer thread has left; ignored when run directly.
///
/// The timer thread stays while a connection has a deadline (it is the
/// backstop for a transport thread stuck in a read), so the connection
/// here is a bare stream, which once ready has none: the timer leaves, and
/// the server's hang-up then needs a new one for the backoff.
#[test]
#[ignore = "run by a_reconnect_that_cannot_be_scheduled_disconnects_and_says_why"]
fn child_out_of_threads() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let (hang_up, told) = std::sync::mpsc::channel::<()>();
    let server = std::thread::spawn(move || {
        let (mut s, _) = l.accept().unwrap();
        read_until(&mut s, "<stream:stream");
        s.write_all(
            b"<?xml version='1.0'?><stream:stream id='s1' from='example.test' version='1.0' \
              xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>\
              <stream:features/>",
        )
        .unwrap();
        let _ = told.recv();
    });
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    let mut cfg = Config::new(
        "example.test",
        Endpoint::StartTls { host: "127.0.0.1".into(), port },
        Credentials { username: String::new(), password: String::new(), fast_token: None, oauth_token: None },
    );
    cfg.mode = Mode::Bare;
    cfg.auto_reconnect = true;
    cfg.allow_plain = true;
    cfg.connect_timeout = Duration::from_millis(300);
    cfg.backoff = vec![Duration::from_millis(50)];
    runner.configure(cfg);
    runner.connect().unwrap();
    expect_ready(&sig, &runner);
    // The timer thread goes once it wakes to find no deadline: at the
    // connect timeout it was sleeping for, at the latest.
    let timer_alive = || {
        std::fs::read_dir("/proc/self/task")
            .unwrap()
            .filter_map(Result::ok)
            .any(|t| std::fs::read_to_string(t.path().join("comm")).is_ok_and(|c| c.trim() == "axs-timer"))
    };
    let t0 = Instant::now();
    while timer_alive() {
        assert!(t0.elapsed() < T, "the timer thread outlived the deadlines");
        std::thread::sleep(Duration::from_millis(20));
    }
    // The transport thread exists now; nothing else may.
    let mut lim = libc::rlimit { rlim_cur: 0, rlim_max: 0 };
    // SAFETY: plain syscalls on a struct we own.
    unsafe {
        assert_eq!(libc::getrlimit(libc::RLIMIT_NPROC, &mut lim), 0);
        lim.rlim_cur = 0;
        assert_eq!(libc::setrlimit(libc::RLIMIT_NPROC, &lim), 0);
    }
    hang_up.send(()).unwrap();
    server.join().unwrap();
    match sig.next_matching(&runner, terminal) {
        Some(Event::ConnError { reason, .. }) => assert!(reason.contains("closed"), "{reason}"),
        other => panic!("expected the hang-up first, got {other:?}"),
    }
    match sig.next_matching(&runner, terminal) {
        Some(Event::Disconnected { reason, .. }) => {
            assert!(reason.starts_with("cannot schedule the reconnect"), "{reason}")
        }
        other => panic!("expected Disconnected, got {other:?}"),
    }
    assert_eq!(runner.status().state, "disconnected");
}

#[test]
fn a_reconnect_that_cannot_be_scheduled_disconnects_and_says_why() {
    let st = std::process::Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "child_out_of_threads", "--ignored", "--test-threads=1"])
        .status()
        .unwrap();
    assert!(st.success(), "the child's assertion failed: {st:?}");
}

// ---------------------------------------------------------------------------
// More ends of a connection

/// A polite close over RFC 7395 waits for the server's `<close/>`, the
/// WebSocket form of the footer, and the server hears ours first.
#[test]
fn a_polite_close_over_a_websocket_waits_for_the_servers_close() {
    let peer = FakePeer::spawn(PeerConfig { transport: PeerTransport::WebSocket { secure: false }, ..PeerConfig::default() });
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    let mut cfg = Config::new(
        "example.test",
        Endpoint::WebSocket { url: peer.ws_url() },
        Credentials { username: "me".into(), password: "secret".into(), fast_token: None, oauth_token: None },
    );
    cfg.resource = Some("desk".into());
    cfg.allow_plain = true;
    runner.configure(cfg);
    runner.connect().unwrap();
    expect_ready(&sig, &runner);
    runner.close();
    assert!(matches!(sig.next(&runner), Some(Event::State("disconnected"))));
    assert!(peer.wait_for(T, |e| matches!(e, PeerEvent::FooterReceived)).is_some(), "our <close/> arrived");
    assert!(peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some());
}

/// STARTTLS with a trust store that cannot be built -- an extra root that
/// is no certificate -- fails at the upgrade, as a transport failure that
/// says why, and nothing is authenticated in the clear.
#[test]
fn a_starttls_upgrade_with_a_broken_trust_anchor_is_a_transport_failure() {
    let h = Harness::new(PeerConfig {
        transport: PeerTransport::StartTls,
        tls: Some(identity()),
        ..PeerConfig::default()
    });
    let mut cfg = h.config("secret");
    cfg.allow_plain = false;
    cfg.tls_trust = TlsTrust { extra_roots: vec![b"not a certificate".to_vec()], ..Default::default() };
    h.connect_with(cfg);
    match h.next_matching(terminal) {
        Some(Event::Disconnected { reason, .. } | Event::ConnError { reason, .. }) => {
            assert!(reason.contains("bad trust anchor"), "{reason}")
        }
        other => panic!("expected the upgrade to fail, got {other:?}"),
    }
    assert!(!h.peer.drain().iter().any(|e| matches!(e, PeerEvent::Authenticated | PeerEvent::TlsEstablished)));
}

/// `Endpoint::Srv` looks the domain up and logs what it found before
/// dialling it. `invalid` has no SRV records (RFC 6761), so the one
/// candidate is the fallback, whose dial fails.
#[test]
fn an_srv_endpoint_logs_its_candidates_and_dials_the_fallback() {
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    runner.configure(Config::new("invalid", Endpoint::Srv, Credentials::new("me", "secret")));
    runner.connect().unwrap();
    let mut logged = Vec::new();
    let end = sig.next_matching(&runner, |e| {
        if let Event::Log { text, .. } = e {
            logged.push(text.clone());
        }
        terminal(e)
    });
    assert!(end.is_some(), "the dial ends");
    assert!(
        logged.iter().any(|l| l == "SRV lookup for invalid: 1 candidate(s): starttls invalid:5222"),
        "{logged:?}"
    );
}

/// An SRV set whose only target is `.` says the domain offers no XMPP
/// service, and RFC 6120 §3.2.1 says to abort on it: the dial ends with
/// that, and the domain's host-meta is not asked for a WebSocket -- a way
/// in through the web front to a service the domain said it does not
/// offer.
#[test]
fn an_srv_set_that_refuses_the_service_ends_the_dial_without_asking_host_meta() {
    use tacky_xmpp::srv::{SrvLookup, SrvRecord};
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    let mut cfg = Config::new("example.test", Endpoint::Srv, Credentials::new("me", "secret"));
    cfg.srv_lookup = Some(SrvLookup(Arc::new(|_name: &str| {
        Ok(vec![SrvRecord { priority: 0, weight: 0, port: 0, target: ".".into(), direct_tls: false }])
    })));
    runner.configure(cfg);
    runner.connect().unwrap();
    let mut logged = Vec::new();
    let end = sig.next_matching(&runner, |e| {
        if let Event::Log { text, .. } = e {
            logged.push(text.clone());
        }
        terminal(e)
    });
    match end {
        Some(Event::Disconnected { reason, .. } | Event::ConnError { reason, .. }) => {
            assert!(reason.contains("offers no XMPP service"), "{reason}");
        }
        other => panic!("expected the dial to end, got {other:?}"),
    }
    assert!(logged.iter().any(|l| l == "SRV lookup for example.test: 0 candidate(s): "), "{logged:?}");
    assert!(!logged.iter().any(|l| l.contains("XEP-0156") || l.contains("host-meta")), "{logged:?}");
}

/// A dial the host has already replaced says nothing when it fails: the
/// runner is on the next connection, and an old thread's failure must not
/// end it. The server holds both WebSocket upgrades unanswered, lets the
/// first go, and only later the second.
#[test]
fn a_replaced_dial_that_fails_late_does_not_end_the_current_one() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let (tx, rx) = std::sync::mpsc::channel::<()>();
    let (go_tx, go_rx) = std::sync::mpsc::channel::<()>();
    let server = std::thread::spawn(move || {
        let (first, _) = l.accept().unwrap();
        tx.send(()).unwrap();
        let (second, _) = l.accept().unwrap();
        tx.send(()).unwrap();
        drop(first);
        go_rx.recv().unwrap();
        drop(second);
    });
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    let mut cfg = Config::new(
        "example.test",
        Endpoint::WebSocket { url: format!("ws://127.0.0.1:{port}/xmpp-websocket") },
        Credentials::new("me", "secret"),
    );
    cfg.connect_timeout = Duration::ZERO;
    runner.configure(cfg);
    runner.connect().unwrap();
    rx.recv_timeout(T).unwrap();
    runner.connect().unwrap();
    rx.recv_timeout(T).unwrap();
    // The first dial's socket is gone; give its thread time to notice.
    std::thread::sleep(Duration::from_millis(300));
    while let Some(e) = runner.next_event() {
        assert!(!terminal(&e), "the replaced dial's failure was reported: {e:?}");
    }
    assert_eq!(runner.status().state, "connecting");
    go_tx.send(()).unwrap();
    assert!(sig.next_matching(&runner, terminal).is_some(), "the current dial's failure is");
    server.join().unwrap();
}

/// A wait the kernel refuses -- poll(2) with more descriptors than the
/// process may have open, EINVAL -- ends the connection as a transport
/// failure rather than spinning or hanging. Run in a child (the limit is
/// process-wide); ignored when run directly.
#[test]
#[ignore = "run by a_socket_wait_the_kernel_refuses_ends_the_connection"]
fn child_poll_refused() {
    let (port, _server) = scripted_server(|_| {});
    let (runner, sig) = bare_runner(port);
    let mut old = libc::rlimit { rlim_cur: 0, rlim_max: 0 };
    // SAFETY: plain syscalls on structs we own. The descriptors already
    // open stay open; only the count poll(2) is checked against drops.
    unsafe {
        assert_eq!(libc::getrlimit(libc::RLIMIT_NOFILE, &mut old), 0);
        let lim = libc::rlimit { rlim_cur: 1, rlim_max: old.rlim_max };
        assert_eq!(libc::setrlimit(libc::RLIMIT_NOFILE, &lim), 0);
    }
    // A stanza wakes the transport thread, which writes it and waits again.
    runner.send(message("wake"));
    match sig.next_matching(&runner, terminal) {
        Some(Event::Disconnected { reason, .. } | Event::ConnError { reason, .. }) => {
            assert!(reason.contains("Invalid argument"), "{reason}")
        }
        other => panic!("expected the refused wait to end the connection, got {other:?}"),
    }
    // The limit back, so the process can write what it has to on the way out.
    // SAFETY: as above.
    unsafe { assert_eq!(libc::setrlimit(libc::RLIMIT_NOFILE, &old), 0) };
}

#[test]
fn a_socket_wait_the_kernel_refuses_ends_the_connection() {
    let st = std::process::Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "child_poll_refused", "--ignored", "--test-threads=1"])
        .status()
        .unwrap();
    assert!(st.success(), "the child's assertion failed: {st:?}");
}

/// A dial whose transport thread cannot start is a transport failure the
/// host hears of at once, like a refused port. Run in a child whose thread
/// limit is dropped to nothing before the connect; ignored when run
/// directly.
#[test]
#[ignore = "run by a_dial_whose_thread_cannot_start_is_a_transport_failure"]
fn child_no_transport_thread() {
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    runner.configure(Config::new(
        "example.test",
        Endpoint::StartTls { host: "127.0.0.1".into(), port: 1 },
        Credentials::new("me", "secret"),
    ));
    let mut lim = libc::rlimit { rlim_cur: 0, rlim_max: 0 };
    // SAFETY: plain syscalls on a struct we own.
    unsafe {
        assert_eq!(libc::getrlimit(libc::RLIMIT_NPROC, &mut lim), 0);
        lim.rlim_cur = 0;
        assert_eq!(libc::setrlimit(libc::RLIMIT_NPROC, &lim), 0);
    }
    runner.connect().unwrap();
    match sig.next_matching(&runner, terminal) {
        Some(Event::Disconnected { reason, .. } | Event::ConnError { reason, .. }) => {
            assert!(reason.contains("spawning transport thread: "), "{reason}")
        }
        other => panic!("expected the failed spawn, got {other:?}"),
    }
}

#[test]
fn a_dial_whose_thread_cannot_start_is_a_transport_failure() {
    let st = std::process::Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "child_no_transport_thread", "--ignored", "--test-threads=1"])
        .status()
        .unwrap();
    assert!(st.success(), "the child's assertion failed: {st:?}");
}

/// A refusal the slot still holds when a handshake succeeds is an earlier
/// target's (an SRV candidate refused before the next one answered, a
/// host-meta front); the handshake that passed clears it, so a later
/// failure of this connection -- the password wrong, the server gone -- is
/// not reported behind a certificate it never presented.
#[test]
fn a_refusal_left_in_the_slot_is_cleared_once_a_handshake_succeeds() {
    use rustls::client::danger::ServerCertVerifier;
    use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
    use tacky_xmpp::certtrust::TrustingVerifier;

    let id = identity();
    let trust = TlsTrust { extra_roots: vec![id.cert_der.clone()], ..Default::default() };
    // The stale refusal: another target's self-signed leaf, judged by the
    // account's verifier -- the slot it writes is the one the dial shares.
    let stranger = identity();
    let mut roots = rustls::RootCertStore::empty();
    roots.add(CertificateDer::from(id.cert_der.clone())).unwrap();
    let webpki = rustls::client::WebPkiServerVerifier::builder(Arc::new(roots)).build().unwrap();
    let verifier = TrustingVerifier::new(webpki, Vec::new(), trust.rejected.clone());
    let judged = verifier.verify_server_cert(
        &CertificateDer::from(stranger.cert_der),
        &[],
        &ServerName::try_from("localhost").unwrap(),
        &[],
        UnixTime::now(),
    );
    assert!(judged.is_err());
    assert_eq!(trust.rejected.peek().map(|r| r.host), Some("localhost".to_owned()));

    let peer = FakePeer::spawn(PeerConfig {
        domain: "localhost".into(),
        transport: PeerTransport::DirectTls,
        tls: Some(id),
        ..PeerConfig::default()
    });
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    let mut cfg = Config::new(
        "localhost",
        Endpoint::DirectTls { host: "127.0.0.1".into(), port: peer.addr.port() },
        Credentials { username: "me".into(), password: "secret".into(), fast_token: None, oauth_token: None },
    );
    cfg.resource = Some("desk".into());
    cfg.tls_trust = trust.clone();
    runner.configure(cfg);
    runner.connect().unwrap();
    expect_ready(&sig, &runner);
    assert!(runner.status().encrypted);
    assert_eq!(trust.rejected.peek(), None, "the handshake that passed clears the stale refusal");
}

// -- the SRV walk steps over a target whose TLS fails ------------------------

/// An account on `localhost` found by SRV: `_xmpps-client` (direct TLS)
/// names `direct`, `_xmpp-client` (STARTTLS) names `starttls`, each a
/// loopback port and its priority. Trusting `root`, one attempt only.
fn srv_config(direct: (u16, u16), starttls: (u16, u16), root: &[u8]) -> Config {
    use tacky_xmpp::srv::{SrvLookup, SrvRecord};
    let mut cfg = Config::new("localhost", Endpoint::Srv, Credentials::new("me", "secret"));
    cfg.srv_lookup = Some(SrvLookup(Arc::new(move |name: &str| {
        let (priority, port) = if name.starts_with("_xmpps-client.") { direct } else { starttls };
        Ok(vec![SrvRecord { priority, weight: 0, port, target: "127.0.0.1.".into(), direct_tls: false }])
    })));
    cfg.tls_trust = TlsTrust { extra_roots: vec![root.to_vec()], ..Default::default() };
    cfg.resource = Some("desk".into());
    cfg.auto_reconnect = false;
    cfg
}

/// Events until the dial ends, the log lines kept.
fn until_ended(sig: &Signal, runner: &Runner) -> (Option<Event>, Vec<String>) {
    let mut logged = Vec::new();
    let end = sig.next_matching(runner, |e| {
        if let Event::Log { text, .. } = e {
            logged.push(text.clone());
        }
        matches!(e, Event::Ready { .. }) || terminal(e)
    });
    (end, logged)
}

/// The preferred target is a direct-TLS port that takes the connection and
/// answers the ClientHello with something that is not TLS (an HTTP front a
/// 443 multiplexer misrouted to, a middlebox's reset page): the walk moves
/// on to the STARTTLS target behind it, in the same attempt, and the
/// session is signed in there. Before, the walk ended at the TCP connect,
/// the TLS failure came later, and every attempt went back to the same
/// target.
#[test]
fn an_srv_target_whose_tls_fails_is_stepped_over_for_the_next_one() {
    let id = identity();
    let peer = FakePeer::spawn(PeerConfig {
        domain: "localhost".into(),
        transport: PeerTransport::StartTls,
        tls: Some(id.clone()),
        ..PeerConfig::default()
    });
    let bad = TcpListener::bind("127.0.0.1:0").unwrap();
    let bad_port = bad.local_addr().unwrap().port();
    let server = std::thread::spawn(move || {
        let (mut tcp, _) = bad.accept().unwrap();
        let _ = tcp.read(&mut [0u8; 512]);
        let _ = tcp.write_all(b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n");
    });
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    runner.configure(srv_config((0, bad_port), (1, peer.addr.port()), &id.cert_der));
    runner.connect().unwrap();
    let (end, logged) = until_ended(&sig, &runner);
    assert!(matches!(end, Some(Event::Ready { .. })), "{end:?}: {logged:?}");
    server.join().unwrap();
    assert!(
        logged.iter().any(|l| l.starts_with(&format!("direct-tls 127.0.0.1:{bad_port}: io: TLS with 127.0.0.1:{bad_port}: "))),
        "{logged:?}"
    );
    let link = runner.status().link;
    assert_eq!((link.port, link.endpoint_source, link.direct_tls), (peer.addr.port(), "srv", false), "{link:?}");
    assert_eq!(link.tls_version, "TLSv1.3", "{link:?}");
    assert!(runner.status().encrypted);
    // The upgrade the walk made is the stream's: the peer saw one STARTTLS.
    assert!(peer.wait_for(T, |e| matches!(e, PeerEvent::TlsEstablished)).is_some());
}

/// The same the other way round: the preferred target is a STARTTLS port
/// that hangs up on the stream header, and the direct-TLS target behind it
/// is used.
#[test]
fn an_srv_target_that_closes_before_starttls_is_stepped_over_for_the_next_one() {
    let id = identity();
    let peer = FakePeer::spawn(PeerConfig {
        domain: "localhost".into(),
        transport: PeerTransport::DirectTls,
        tls: Some(id.clone()),
        ..PeerConfig::default()
    });
    let bad = TcpListener::bind("127.0.0.1:0").unwrap();
    let bad_port = bad.local_addr().unwrap().port();
    let server = std::thread::spawn(move || {
        let (mut tcp, _) = bad.accept().unwrap();
        let _ = tcp.read(&mut [0u8; 512]);
    });
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    runner.configure(srv_config((1, peer.addr.port()), (0, bad_port), &id.cert_der));
    runner.connect().unwrap();
    let (end, logged) = until_ended(&sig, &runner);
    assert!(matches!(end, Some(Event::Ready { .. })), "{end:?}: {logged:?}");
    server.join().unwrap();
    assert!(logged.iter().any(|l| l.starts_with(&format!("starttls 127.0.0.1:{bad_port}: io: STARTTLS: "))), "{logged:?}");
    let link = runner.status().link;
    assert_eq!((link.port, link.direct_tls), (peer.addr.port(), true), "{link:?}");
}

/// A certificate the verifier refuses is a verdict on the domain, not a
/// fault of one target: the walk stops there, the refusal is what the dial
/// ends with and what the account's slot holds for `CertificateUntrusted`,
/// and the target behind it -- which would verify -- is never dialled, so
/// nothing hides from the user that their server's name was presented with
/// a certificate that does not verify.
#[test]
fn an_srv_target_whose_certificate_is_refused_ends_the_walk_with_the_refusal() {
    let id = identity();
    let impostor = identity();
    let refusing = FakePeer::spawn(PeerConfig {
        domain: "localhost".into(),
        transport: PeerTransport::DirectTls,
        tls: Some(impostor.clone()),
        ..PeerConfig::default()
    });
    let good = FakePeer::spawn(PeerConfig {
        domain: "localhost".into(),
        transport: PeerTransport::StartTls,
        tls: Some(id.clone()),
        ..PeerConfig::default()
    });
    let sig = Signal::default();
    let runner = Runner::new(sig.notify());
    let cfg = srv_config((0, refusing.addr.port()), (1, good.addr.port()), &id.cert_der);
    let slot = cfg.tls_trust.rejected.clone();
    runner.configure(cfg);
    runner.connect().unwrap();
    let (end, logged) = until_ended(&sig, &runner);
    match &end {
        Some(Event::ConnError { reason, .. } | Event::Disconnected { reason, .. }) => {
            assert!(reason.contains("certificate"), "{reason}: {logged:?}");
        }
        other => panic!("expected the dial to end on the certificate, got {other:?}: {logged:?}"),
    }
    let report = slot.peek().expect("the refusal is left for the host");
    assert_eq!(report.host, "localhost");
    assert_eq!(report.sha256, tacky_xmpp::certtrust::fingerprint(&impostor.cert_der), "the refused target's");
    assert!(good.wait_for(Duration::from_millis(300), |e| matches!(e, PeerEvent::Connected)).is_none(), "{logged:?}");
    assert!(!logged.iter().any(|l| l.contains("XEP-0156") || l.contains("host-meta")), "{logged:?}");
}
