//! The session runner against the in-process peer.
//!
//! Everything here dials a loopback port the fixture opened. No network, no
//! external process, no timing assumptions beyond generous timeouts and the
//! short backoff the tests configure.

use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use tacky_xmpp::auth::Credentials;
use tacky_xmpp::fakepeer::{FakePeer, PeerCmd, PeerConfig, PeerEvent};
use tacky_xmpp::runner::{Config, Event, PROBE_GRACE, Runner};
use tacky_xmpp::stream::Mode;
use tacky_xmpp::transport::Endpoint;
use minidom::Element;

const T: Duration = Duration::from_secs(5);

struct Harness {
    peer: FakePeer,
    runner: Runner,
    signal: Arc<(Mutex<bool>, Condvar)>,
    /// Set, the next notify panics once: a bug on the transport thread,
    /// which is where the runner calls it.
    panic_next_notify: Arc<AtomicBool>,
}

impl Harness {
    fn new(cfg: PeerConfig) -> Self {
        let peer = FakePeer::spawn(cfg);
        let signal = Arc::new((Mutex::new(false), Condvar::new()));
        let panic_next_notify = Arc::new(AtomicBool::new(false));
        let s2 = signal.clone();
        let p2 = panic_next_notify.clone();
        let notify = Arc::new(move || {
            if p2.swap(false, Ordering::SeqCst) {
                panic!("notify: injected panic on the transport thread");
            }
            let (m, c) = &*s2;
            *m.lock().unwrap() = true;
            c.notify_all();
        });
        let runner = Runner::new(notify);
        Self {
            peer,
            runner,
            signal,
            panic_next_notify,
        }
    }

    fn config(&self, mode: Mode, password: &str) -> Config {
        let mut cfg = Config::new(
            "example.test",
            Endpoint::StartTls {
                host: "127.0.0.1".into(),
                port: self.peer.addr.port(),
            },
            Credentials {
                username: "me".into(),
                password: password.into(),
                fast_token: None,
                oauth_token: None,
            },
        );
        cfg.resource = Some("desk".into());
        cfg.mode = mode;
        cfg.backoff = vec![Duration::from_millis(100), Duration::from_millis(200)];
        // This suite is about reconnect/SM/acks, never TLS --
        // that is tests/tls.rs -- and the fake peer here never offers
        // <starttls/>, so without this every test would hit the new refusal
        // in Stream::on_features instead of whatever it actually checks.
        cfg.allow_plain = true;
        cfg
    }

    fn connect(&self) {
        self.runner.configure(self.config(Mode::Client, "secret"));
        self.runner.connect().unwrap();
    }

    /// The next runner event within `T`.
    fn next(&self) -> Option<Event> {
        let deadline = Instant::now() + T;
        loop {
            if let Some(ev) = self.runner.next_event() {
                return Some(ev);
            }
            let (m, c) = &*self.signal;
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

    fn next_matching(&self, mut pred: impl FnMut(&Event) -> bool) -> Option<Event> {
        loop {
            let ev = self.next()?;
            if pred(&ev) {
                return Some(ev);
            }
        }
    }

    fn terminal(e: &Event) -> bool {
        matches!(e, Event::Disconnected { .. } | Event::AuthError { .. } | Event::ConnError { .. })
    }

    fn expect_ready(&self) -> (Option<String>, bool) {
        match self.next_matching(|e| matches!(e, Event::Ready { .. }) || Self::terminal(e)) {
            Some(Event::Ready { jid, resumed, .. }) => (jid.map(|j| j.to_string()), resumed),
            other => panic!("expected Ready, got {other:?}"),
        }
    }

    fn expect_stanza(&self) -> (u32, Element) {
        match self.next_matching(|e| matches!(e, Event::Stanza { .. }) || Self::terminal(e)) {
            Some(Event::Stanza { h, stanza }) => (h, stanza),
            other => panic!("expected Stanza, got {other:?}"),
        }
    }

    fn expect_state(&self, want: &str) {
        match self.next_matching(|e| matches!(e, Event::State(_))) {
            Some(Event::State(s)) => assert_eq!(s, want),
            other => panic!("expected State({want}), got {other:?}"),
        }
    }

    fn peer_ack(&self) -> u32 {
        match self.peer.wait_for(T, |e| matches!(e, PeerEvent::Ack(_))) {
            Some(PeerEvent::Ack(h)) => h,
            other => panic!("expected the peer to see <a/>, got {other:?}"),
        }
    }
}

fn message(body: &str) -> Element {
    format!("<message xmlns='jabber:client' to='you@example.test' type='chat' id='{body}'><body>{body}</body></message>")
        .parse()
        .unwrap()
}

#[test]
fn negotiates_and_exchanges_stanzas_both_ways() {
    let h = Harness::new(PeerConfig::default());
    h.connect();
    // The whole state sequence is the runner's, not the host's.
    h.expect_state("connecting");
    h.expect_state("authenticating");
    h.expect_state("binding");
    h.expect_state("connected");
    let (jid, resumed) = h.expect_ready();
    assert_eq!(jid.as_deref(), Some("me@example.test/desk"));
    assert!(!resumed);
    let st = h.runner.status();
    assert!(st.sm_enabled && st.state == "connected" && st.attempt == 0);
    assert!(h.peer.wait_for(T, |e| matches!(e, PeerEvent::Authenticated)).is_some());

    // Outbound: the peer sees the stanza, then our <r/>, and its <a/> frees
    // the stanza from the unacked queue and surfaces as Acked.
    h.runner.send(message("one"));
    let got = h.peer.expect_stanza(T).expect("peer receives our message");
    assert_eq!(got.attr("id"), Some("one"));
    match h.next_matching(|e| matches!(e, Event::Acked(_))) {
        Some(Event::Acked(v)) => assert_eq!(v.len(), 1),
        other => panic!("{other:?}"),
    }
    assert_eq!(h.runner.status().unacked, 0);

    // Inbound: the stanza arrives tagged with its h.
    h.peer.send("<message xmlns='jabber:client' from='you@example.test/p' type='chat' id='in1'><body>hi</body></message>");
    let (hn, st) = h.expect_stanza();
    assert_eq!(hn, 1);
    assert_eq!(st.attr("id"), Some("in1"));

    // An <r/> before we have handled it is answered with what *is* durable
    // (nothing), and again once we report the stanza handled and durable.
    h.peer.cmd(PeerCmd::RequestAck);
    assert_eq!(h.peer_ack(), 0);
    h.runner.handled(1);
    h.runner.durable();
    assert_eq!(h.peer_ack(), 1);
}

#[test]
fn a_bottomless_inbound_stanza_ends_the_connection_instead_of_the_process() {
    // A peer nesting a stanza ten thousand deep is a peer trying to put the
    // client's stack on the wire. The reader refuses at MAX_DEPTH while
    // building, so no `Element` that deep ever exists to be dropped or handed
    // to the host, and what the host sees is the connection ending with the
    // cap named -- not an abort.
    let h = Harness::new(PeerConfig::default());
    h.connect();
    h.expect_ready();
    h.peer.send("<message xmlns='jabber:client' from='you@example.test/p' id='fine'><body>hi</body></message>");
    let (_, st) = h.expect_stanza();
    assert_eq!(st.attr("id"), Some("fine"));

    let deep: String = std::iter::once("<message xmlns='jabber:client' from='you@example.test/p' id='deep'>".to_string())
        .chain((0..10_000).map(|_| "<a>".to_string()))
        .chain((0..10_000).map(|_| "</a>".to_string()))
        .chain(std::iter::once("</message>".to_string()))
        .collect();
    h.peer.send(deep);
    match h.next_matching(|e| matches!(e, Event::Stanza { .. }) || Harness::terminal(e)) {
        Some(Event::ConnError { reason, .. }) | Some(Event::Disconnected { reason, .. }) => {
            assert!(reason.contains("depth"), "the reason should name the cap: {reason}");
        }
        other => panic!("expected the connection to end, got {other:?}"),
    }
    assert_ne!(h.runner.status().state, "connected");
}

/// §4.1 as the host drives it (LOCALSTORE.md §4): `handled` records,
/// `durable` releases, and the `<a/>` an `<r/>` was answered short for
/// follows on its own once the count moves. No second <r/> is needed.
#[test]
fn acks_wait_for_the_hosts_durable() {
    let h = Harness::new(PeerConfig::default());
    h.connect();
    h.expect_ready();

    h.peer.send("<message xmlns='jabber:client' from='you@example.test/p' type='chat'><body>a</body></message>");
    h.peer.send("<message xmlns='jabber:client' from='you@example.test/p' type='chat'><body>b</body></message>");
    let (h1, _) = h.expect_stanza();
    let (h2, _) = h.expect_stanza();
    assert_eq!((h1, h2), (1, 2));

    h.peer.cmd(PeerCmd::RequestAck);
    assert_eq!(h.peer_ack(), 0, "nothing is durable yet");

    // Handled alone releases nothing: the host has written, not synced.
    h.runner.handled(1);
    h.peer.cmd(PeerCmd::RequestAck);
    assert_eq!(h.peer_ack(), 0, "handled is not durable");
    assert_eq!(h.runner.status().durable_h, 0);

    // Durable releases what was handled, and the owed <a/> goes out unasked.
    h.runner.durable();
    assert_eq!(h.peer_ack(), 1);
    h.runner.handled(2);
    h.runner.durable();
    assert_eq!(h.peer_ack(), 2);
    assert_eq!(h.runner.status().durable_h, 2);

    // Durable with nothing new handled sends nothing more.
    h.runner.durable();
    h.runner.send(message("m"));
    assert!(h.peer.expect_stanza(T).is_some());
    assert!(h.peer.wait_for(Duration::from_millis(200), |e| matches!(e, PeerEvent::Ack(_))).is_none(), "no <a/> for a durable that moved nothing");
}

#[test]
fn resumes_and_replays_after_the_peer_drops() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            ..PeerConfig::default()
        },
    );
    h.connect();
    h.expect_ready();

    h.runner.send(message("m1"));
    h.runner.send(message("m2"));
    h.runner.send(message("m3"));
    for _ in 0..3 {
        h.peer.expect_stanza(T).expect("peer receives");
    }
    assert_eq!(h.runner.status().unacked, 3);

    // The peer handled three but "loses" two, then the connection dies. With
    // reconnect off this is final.
    h.peer.cmd(PeerCmd::Drop(2));
    match h.next_matching(Harness::terminal) {
        Some(Event::Disconnected { .. }) => {}
        other => panic!("{other:?}"),
    }
    h.expect_state("disconnected");
    let st = h.runner.status();
    assert!(st.resumable && !st.connected && st.unacked == 3);
    assert!(st.last_error.is_some());

    // A stanza sent while disconnected waits for the next session.
    h.runner.send(message("m4"));
    assert_eq!(h.runner.status().pending, 1);

    h.runner.connect().unwrap();
    // The resume reports h=1: m1 is acked, m2 and m3 are replayed, then the
    // pending m4 follows, and the bound JID from the first session is
    // reported again.
    match h.next_matching(|e| matches!(e, Event::Acked(_)) || Harness::terminal(e)) {
        Some(Event::Acked(v)) => {
            assert_eq!(v.len(), 1);
            assert_eq!(v[0].attr("id"), Some("m1"));
        }
        other => panic!("{other:?}"),
    }
    let (jid, resumed) = h.expect_ready();
    assert!(resumed);
    assert_eq!(jid.as_deref(), Some("me@example.test/desk"));
    let ids: Vec<String> = (0..3)
        .map(|_| h.peer.expect_stanza(T).unwrap().attr("id").unwrap().to_owned())
        .collect();
    assert_eq!(ids, vec!["m2", "m3", "m4"]);
    assert_eq!(h.runner.status().unacked, 3, "the three are tracked again");
    assert!(h.runner.status().last_error.is_none(), "a ready connection clears the error");

    // A direct ack from the peer for all settles them.
    h.peer.send("<a xmlns='urn:xmpp:sm:3' h='4'/>");
    match h.next_matching(|e| matches!(e, Event::Acked(_))) {
        Some(Event::Acked(v)) => assert_eq!(v.len(), 3),
        other => panic!("{other:?}"),
    }
}

// A resume the server refuses may still say how far the old stream got.
// Those stanzas arrived: they are confirmed, not resent onto the fresh
// stream, and only what the server never counted is replayed.
#[test]
fn a_refused_resume_confirms_what_the_old_stream_got() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            refuse_resume: true,
            ..PeerConfig::default()
        },
    );
    h.connect();
    h.expect_ready();

    h.runner.send(message("m1"));
    h.runner.send(message("m2"));
    h.runner.send(message("m3"));
    for _ in 0..3 {
        h.peer.expect_stanza(T).expect("peer receives");
    }
    assert_eq!(h.runner.status().unacked, 3);

    // The peer handled three, "loses" two, and the connection dies.
    h.peer.cmd(PeerCmd::Drop(2));
    match h.next_matching(Harness::terminal) {
        Some(Event::Disconnected { .. }) => {}
        other => panic!("{other:?}"),
    }
    assert!(h.runner.status().resumable);

    h.runner.connect().unwrap();
    // <failed h='1'/>: m1 is confirmed by the old stream's count, m2 and m3
    // go out again on the fresh one.
    match h.next_matching(|e| matches!(e, Event::Acked(_)) || Harness::terminal(e)) {
        Some(Event::Acked(v)) => {
            let ids: Vec<Option<&str>> = v.iter().map(|el| el.attr("id")).collect();
            assert_eq!(ids, vec![Some("m1")]);
        }
        other => panic!("{other:?}"),
    }
    let (jid, resumed) = h.expect_ready();
    assert!(!resumed, "the fresh bind is not a resume");
    assert_eq!(jid.as_deref(), Some("me@example.test/desk"));
    let ids: Vec<String> = (0..2)
        .map(|_| h.peer.expect_stanza(T).unwrap().attr("id").unwrap().to_owned())
        .collect();
    assert_eq!(ids, vec!["m2", "m3"]);
    assert_eq!(h.runner.status().unacked, 2, "only the replayed two are tracked");
    assert!(
        h.peer.expect_stanza(Duration::from_millis(300)).is_none(),
        "m1 is not sent twice"
    );
}

#[test]
fn auto_reconnect_waits_backs_off_and_resumes() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();

    h.peer.cmd(PeerCmd::Drop(0));
    // Retried: a ConnError, then waiting, then -- on its own -- a resume.
    match h.next_matching(Harness::terminal) {
        Some(Event::ConnError { reason, .. }) => assert!(!reason.is_empty()),
        other => panic!("{other:?}"),
    }
    h.expect_state("waiting");
    assert_eq!(h.runner.status().attempt, 1);
    h.expect_state("connecting");
    let (_, resumed) = h.expect_ready();
    assert!(resumed, "the runner resumed the session by itself");
    assert_eq!(h.runner.status().attempt, 0);
}

#[test]
fn close_cancels_a_scheduled_reconnect() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_millis(300)];
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.peer.cmd(PeerCmd::Drop(0));
    h.expect_state("waiting");
    h.runner.close();
    // close() delivers exactly one State(disconnected) and then nothing: no
    // redial, no Connected event on the peer.
    assert!(h.peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some());
    assert!(
        h.peer.wait_for(Duration::from_millis(700), |e| matches!(e, PeerEvent::Connected)).is_none(),
        "the pending reconnect must not fire after close"
    );
    let st = h.runner.status();
    assert_eq!(st.state, "disconnected");
    assert!(!st.resumable);
}

#[test]
fn the_connect_watchdog_gives_up_on_a_silent_peer() {
    // A listener that accepts and says nothing.
    let silent = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = silent.local_addr().unwrap().port();
    std::thread::spawn(move || {
        let _held: Vec<std::net::TcpStream> = silent.incoming().take(4).filter_map(Result::ok).collect();
        std::thread::sleep(Duration::from_secs(10));
    });
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.endpoint = Endpoint::StartTls {
        host: "127.0.0.1".into(),
        port,
    };
    cfg.connect_timeout = Duration::from_millis(300);
    h.runner.configure(cfg);
    let t0 = Instant::now();
    h.runner.connect().unwrap();
    match h.next_matching(Harness::terminal) {
        Some(Event::Disconnected { reason, .. }) => assert!(reason.contains("timed out"), "{reason}"),
        other => panic!("{other:?}"),
    }
    assert!(t0.elapsed() < Duration::from_secs(3));
    h.expect_state("disconnected");
    assert!(!h.runner.status().connected);
}

/// The same silent peer behind a direct-TLS endpoint: the handshake runs
/// inside the thread's first write and blocks in a read the peer never
/// answers, so the thread cannot tick the session itself. The watchdog
/// still fires, from the timer thread, and cutting the socket ends the
/// handshake.
#[test]
fn the_connect_watchdog_gives_up_on_a_silent_peer_behind_direct_tls() {
    let silent = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = silent.local_addr().unwrap().port();
    std::thread::spawn(move || {
        let _held: Vec<std::net::TcpStream> = silent.incoming().take(4).filter_map(Result::ok).collect();
        std::thread::sleep(Duration::from_secs(10));
    });
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.endpoint = Endpoint::DirectTls {
        host: "127.0.0.1".into(),
        port,
    };
    cfg.connect_timeout = Duration::from_millis(300);
    h.runner.configure(cfg);
    let t0 = Instant::now();
    h.runner.connect().unwrap();
    match h.next_matching(Harness::terminal) {
        Some(Event::Disconnected { reason, .. }) => assert!(reason.contains("timed out"), "{reason}"),
        other => panic!("{other:?}"),
    }
    assert!(t0.elapsed() < Duration::from_secs(3), "{:?}", t0.elapsed());
    h.expect_state("disconnected");
    assert!(!h.runner.status().connected);
}

#[test]
fn a_wrong_password_is_an_auth_failure_and_is_not_retried() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "wrong");
    cfg.auto_reconnect = true;
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    match h.next_matching(Harness::terminal) {
        Some(Event::AuthError { reason, condition, .. }) => {
            assert!(reason.contains("not-authorized"), "{reason}");
            // The bare condition rides separately, so a host can branch on it
            // the way it does on a bind `conflict`.
            assert_eq!(condition.as_deref(), Some("not-authorized"));
        }
        other => panic!("{other:?}"),
    }
    h.expect_state("disconnected");
    assert!(
        h.peer.wait_for(Duration::from_millis(500), |e| matches!(e, PeerEvent::Connected)).is_none()
            || h.runner.status().state == "disconnected",
        "auth failures are never retried"
    );
    assert_eq!(h.runner.status().attempt, 0);
}

#[test]
fn a_foreign_bound_jid_is_refused() {
    let h = Harness::new(
        PeerConfig {
            bind_as: Some("victim@other.test".into()),
            ..PeerConfig::default()
        },
    );
    h.connect();
    match h.next_matching(Harness::terminal) {
        Some(Event::AuthError { reason, .. }) => assert!(reason.contains("unexpected JID"), "{reason}"),
        other => panic!("{other:?}"),
    }
    assert!(!h.runner.status().ready);
}

/// A bind the server refuses with `<conflict/>` reaches the host as an
/// auth error whose condition is `conflict` -- what `connection.tcl`
/// branches on to pick another resource (review 2026-09-23 M4: the
/// condition used to be read from the `<iq/>` itself and came out as
/// "bind").
#[test]
fn a_bind_conflict_names_its_condition() {
    let h = Harness::new(
        PeerConfig {
            refuse_bind: Some("conflict".into()),
            ..PeerConfig::default()
        },
    );
    h.connect();
    match h.next_matching(Harness::terminal) {
        Some(Event::AuthError { reason, condition, .. }) => {
            assert_eq!(condition.as_deref(), Some("conflict"), "{reason}");
            assert!(reason.contains("resource binding failed"), "{reason}");
        }
        other => panic!("{other:?}"),
    }
    assert!(!h.runner.status().ready);
}

#[test]
fn a_case_difference_in_the_bound_jid_is_fine() {
    let h = Harness::new(
        PeerConfig {
            bind_as: Some("Me@Example.TEST".into()),
            ..PeerConfig::default()
        },
    );
    h.connect();
    let (jid, _) = h.expect_ready();
    // The jid crate canonicalises case on parse; what matters is that the
    // session came up rather than being refused as foreign.
    assert_eq!(jid.map(|j| j.to_lowercase()).as_deref(), Some("me@example.test/desk"));
}

#[test]
fn a_refused_connection_reports_transport() {
    let h = Harness::new(PeerConfig::default());
    let port = {
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        l.local_addr().unwrap().port()
    };
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.endpoint = Endpoint::StartTls {
        host: "127.0.0.1".into(),
        port,
    };
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    match h.next_matching(Harness::terminal) {
        Some(Event::Disconnected { reason, .. }) => {
            assert!(reason.contains("refused") || reason.contains("connecting"), "{reason}")
        }
        other => panic!("{other:?}"),
    }
}

#[test]
fn an_unconfigured_runner_refuses_to_dial() {
    let h = Harness::new(PeerConfig::default());
    assert!(h.runner.connect().is_err());
}

#[test]
fn a_server_without_sm_still_delivers() {
    let h = Harness::new(
        PeerConfig {
            offer_sm: false,
            ..PeerConfig::default()
        },
    );
    h.connect();
    let (_, resumed) = h.expect_ready();
    assert!(!resumed);
    assert!(!h.runner.status().sm_enabled);
    h.runner.send(message("plain"));
    assert_eq!(h.peer.expect_stanza(T).unwrap().attr("id"), Some("plain"));
    assert_eq!(h.runner.status().unacked, 0, "nothing is tracked without SM");
    assert!(
        h.peer.wait_for(Duration::from_millis(300), |e| matches!(e, PeerEvent::AckRequested(_))).is_none(),
        "no <r/> without SM"
    );
}

#[test]
fn a_refused_enable_falls_back_to_no_sm() {
    let h = Harness::new(
        PeerConfig {
            refuse_enable: true,
            ..PeerConfig::default()
        },
    );
    h.connect();
    h.expect_ready();
    assert!(!h.runner.status().sm_enabled);
    h.runner.send(message("x"));
    assert_eq!(h.peer.expect_stanza(T).unwrap().attr("id"), Some("x"));
}

#[test]
fn bare_mode_hands_over_after_the_features() {
    let h = Harness::new(
        PeerConfig {
            extra_pre_auth_features: vec![
                "<register xmlns='http://jabber.org/features/iq-register'/>".into(),
            ],
            ..PeerConfig::default()
        },
    );
    h.runner.configure(h.config(Mode::Bare, "irrelevant"));
    h.runner.connect().unwrap();
    let (jid, resumed) = h.expect_ready();
    assert!(jid.is_none() && !resumed);
    let (_, feats) = h.expect_stanza();
    assert_eq!(feats.name(), "features");
    assert!(feats.get_child("register", "http://jabber.org/features/iq-register").is_some());

    h.runner
        .send("<iq xmlns='jabber:client' type='get' id='reg1'><query xmlns='jabber:iq:register'/></iq>".parse().unwrap());
    let iq = h.peer.expect_stanza(T).unwrap();
    assert_eq!(iq.attr("id"), Some("reg1"));
    h.peer.send("<iq xmlns='jabber:client' type='result' id='reg1'><query xmlns='jabber:iq:register'><username/><password/></query></iq>");
    let (_, reply) = h.expect_stanza();
    assert_eq!(reply.attr("id"), Some("reg1"));
    assert!(
        h.peer.wait_for(Duration::from_millis(200), |e| matches!(e, PeerEvent::Authenticated)).is_none(),
        "bare mode never authenticates"
    );
}

#[test]
fn close_is_polite_and_then_silent() {
    let h = Harness::new(PeerConfig::default());
    h.connect();
    h.expect_ready();
    h.runner.close();
    // Polite means the footer reaches the peer before the socket goes: a
    // server that sees a bare EOF keeps the session for resumption instead.
    assert!(
        h.peer.wait_for(T, |e| matches!(e, PeerEvent::FooterReceived)).is_some(),
        "the stream footer is written before the socket is dropped"
    );
    assert!(h.peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some());
    // Exactly one State(disconnected), then nothing.
    while let Some(ev) = h.runner.next_event() {
        if matches!(ev, Event::State("disconnected")) {
            break;
        }
    }
    std::thread::sleep(Duration::from_millis(300));
    assert!(h.runner.next_event().is_none(), "nothing is delivered after close");
    let st = h.runner.status();
    assert!(!st.connected && !st.resumable && st.state == "disconnected");
}

#[test]
fn a_fresh_session_is_acked_from_zero() {
    // The host's h runs on across sessions; the stream's starts over on a
    // fresh bind. ejabberd closes the stream ("Client acknowledged more
    // stanzas than sent by server") when an <a/> carries the old count.
    let h = Harness::new(PeerConfig::default());
    h.connect();
    h.expect_ready();
    for id in ["a", "b", "c"] {
        h.peer.send(&format!(
            "<message xmlns='jabber:client' from='you@example.test/p' type='chat' id='{id}'/>"
        ));
    }
    let hs: Vec<u32> = (0..3).map(|_| h.expect_stanza().0).collect();
    assert_eq!(hs, vec![1, 2, 3]);
    h.runner.handled(2);
    h.runner.durable();
    h.peer.cmd(PeerCmd::RequestAck);
    assert_eq!(h.peer_ack(), 2);

    // A polite close drops the resume id, so the next connect binds afresh.
    h.runner.close();
    assert!(h.peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some());
    h.runner.connect().unwrap();
    let (_, resumed) = h.expect_ready();
    assert!(!resumed);

    // The host finishes the old stream's last stanza only now: that is not a
    // stanza of this session, so nothing here is durable yet.
    h.runner.handled(3);
    h.runner.durable();
    h.peer.cmd(PeerCmd::RequestAck);
    assert_eq!(h.peer_ack(), 0, "the old session's count must not leak into the new one");

    // This session's first stanza is the host's fourth.
    h.peer.send("<message xmlns='jabber:client' from='you@example.test/p' type='chat' id='d'/>");
    let (hn, st) = h.expect_stanza();
    assert_eq!((hn, st.attr("id")), (4, Some("d")));
    h.runner.handled(4);
    h.runner.durable();
    h.peer.cmd(PeerCmd::RequestAck);
    assert_eq!(h.peer_ack(), 1);
    assert_eq!(h.runner.status().durable_h, 4, "the status reports the host's count");
}

#[test]
fn connect_while_connected_starts_over() {
    let h = Harness::new(PeerConfig::default());
    h.connect();
    h.expect_ready();
    h.runner.connect().unwrap();
    assert!(h.peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some(), "the first socket dies");
    let (_, resumed) = h.expect_ready();
    // The first session was never closed politely, so its id was kept and
    // the second dial resumes it.
    assert!(resumed);
}

#[test]
fn a_component_connects_through_the_runner_and_exchanges_stanzas() {
    let h = Harness::new(
        PeerConfig {
            component_secret: Some("hunter2".into()),
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Component, "hunter2");
    cfg.resource = None;
    cfg.allow_plain = false;
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    let (jid, resumed) = h.expect_ready();
    assert_eq!(jid.map(|j| j.to_string()), Some("example.test".to_string()));
    assert!(!resumed);
    assert!(
        h.peer.wait_for(T, |e| matches!(e, PeerEvent::Authenticated)).is_some(),
        "the peer accepted the handshake"
    );

    // Out: the host speaks jabber:client, the peer sees the component namespace.
    h.runner.send(
        "<message xmlns='jabber:client' from='123@example.test' to='alice@other.test'><body>hi</body></message>"
            .parse()
            .unwrap(),
    );
    let seen = h.peer.expect_stanza(T).unwrap();
    assert_eq!(seen.ns(), "jabber:component:accept");
    assert_eq!(seen.attr("from"), Some("123@example.test"));

    // In: the peer speaks the component namespace, the host sees jabber:client.
    h.peer.send("<message xmlns='jabber:component:accept' from='alice@other.test' to='123@example.test'><body>yo</body></message>");
    let (_, el) = h.expect_stanza();
    assert_eq!(el.ns(), "jabber:client");
    assert_eq!(el.get_child("body", "jabber:client").map(|b| b.text()), Some("yo".to_string()));
}

#[test]
fn a_component_with_the_wrong_secret_is_refused() {
    let h = Harness::new(
        PeerConfig {
            component_secret: Some("hunter2".into()),
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Component, "wrong");
    cfg.resource = None;
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    let deadline = Instant::now() + T;
    loop {
        match h.next() {
            Some(Event::Ready { .. }) => panic!("ready with a wrong secret"),
            Some(Event::Disconnected { reason, .. }) | Some(Event::ConnError { reason, .. }) => {
                assert!(reason.contains("not-authorized") || reason.contains("handshake") || !reason.is_empty(), "{reason}");
                break;
            }
            Some(Event::AuthError { reason, .. }) => {
                assert!(!reason.is_empty());
                break;
            }
            Some(_) => {}
            None => panic!("no failure event"),
        }
        assert!(Instant::now() < deadline);
    }
}

// ---------------------------------------------------------------------------
// The phone's lifecycle: suspend without a footer, resume, react to a network
// change, and XEP-0352 -- what a host that gets frozen by its OS needs from
// the session (the Swift client's TACKY-MIGRATION.md, gap G1).

#[test]
fn suspend_drops_the_socket_without_a_footer_and_connect_resumes() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_millis(100)];
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.runner.send(message("m1"));
    h.peer.expect_stanza(T).expect("peer receives");

    assert!(h.runner.suspend(), "there was a connection to suspend");
    // The peer sees the socket go with no footer: that is what a server
    // hibernates rather than ends.
    let mut footer = false;
    let closed = h.peer.wait_for(T, |e| {
        footer |= matches!(e, PeerEvent::FooterReceived);
        matches!(e, PeerEvent::Closed)
    });
    assert!(closed.is_some(), "the peer saw the socket go");
    assert!(!footer, "suspend must not send the stream footer");
    h.expect_state("suspended");
    let st = h.runner.status();
    assert!(st.resumable, "the resume id survives a suspend");
    assert_eq!(st.unacked, 1, "and so does the unacked queue");
    assert!(!st.connected && !st.ready);

    // Auto-reconnect is on, and yet nothing dials: suspended means suspended.
    assert!(
        h.peer.wait_for(Duration::from_millis(500), |e| matches!(e, PeerEvent::Connected)).is_none(),
        "no reconnect while suspended"
    );
    assert!(!h.runner.suspend(), "a second suspend has nothing to do");

    // A stanza queued meanwhile waits for the resume.
    h.runner.send(message("m2"));

    h.runner.connect().unwrap();
    // The server had m1 (it counted it, it just never said so): the resume's
    // h confirms it, and only the queued m2 goes out.
    match h.next_matching(|e| matches!(e, Event::Acked(_)) || Harness::terminal(e)) {
        Some(Event::Acked(v)) => assert_eq!(v[0].attr("id"), Some("m1")),
        other => panic!("{other:?}"),
    }
    let (jid, resumed) = h.expect_ready();
    assert!(resumed, "connect after suspend resumes the hibernated session");
    assert_eq!(jid.as_deref(), Some("me@example.test/desk"));
    let m2 = h.peer.expect_stanza(T).expect("the queued stanza follows the resume");
    assert_eq!(m2.attr("id"), Some("m2"));
    assert_eq!(h.runner.status().unacked, 1);
}

#[test]
fn suspend_while_waiting_cancels_the_reconnect() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_millis(300)];
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.peer.cmd(PeerCmd::Drop(0));
    assert!(h.peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some());
    h.expect_state("waiting");
    assert!(h.runner.suspend());
    h.expect_state("suspended");
    assert!(
        h.peer.wait_for(Duration::from_millis(700), |e| matches!(e, PeerEvent::Connected)).is_none(),
        "the scheduled reconnect must not fire after suspend"
    );
    assert!(h.runner.status().resumable);
}

#[test]
fn suspend_when_disconnected_is_nothing() {
    let h = Harness::new(PeerConfig::default());
    assert!(!h.runner.suspend());
    assert_eq!(h.runner.status().state, "disconnected");
    assert!(h.runner.next_event().is_none());
}

#[test]
fn network_changed_cuts_a_backoff_short() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_secs(30)];
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.peer.cmd(PeerCmd::Drop(0));
    h.expect_state("waiting");
    assert_eq!(h.runner.status().attempt, 1);

    let t0 = Instant::now();
    assert!(h.runner.network_changed());
    let (_, resumed) = h.expect_ready();
    assert!(resumed);
    assert!(t0.elapsed() < Duration::from_secs(10), "the 30 s backoff was not waited out");
    assert_eq!(h.runner.status().attempt, 0);
}

#[test]
fn network_changed_probes_a_live_connection_and_keeps_it() {
    let h = Harness::new(PeerConfig::default());
    h.connect();
    h.expect_ready();
    h.peer.drain();

    assert!(h.runner.network_changed());
    // The probe is an <r/>; the peer answers it, and the session stays put.
    assert!(
        h.peer.wait_for(T, |e| matches!(e, PeerEvent::AckRequested(_))).is_some(),
        "a live connection is probed with <r/>"
    );
    std::thread::sleep(PROBE_GRACE + Duration::from_millis(500));
    let st = h.runner.status();
    assert_eq!(st.state, "connected");
    assert!(st.connected && st.ready);
    let since = h.peer.drain();
    assert!(
        !since.iter().any(|e| matches!(e, PeerEvent::Connected | PeerEvent::Closed)),
        "no re-dial and no drop when the server answers: {since:?}"
    );
}

#[test]
fn network_changed_gives_up_a_silent_connection_and_resumes() {
    // A peer that never answers <r/> is what a socket the network killed
    // looks like: open, quiet, useless.
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_millis(100)];
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();

    let t0 = Instant::now();
    assert!(h.runner.network_changed());
    // The harness waits at most T for one event, and the grace is as long;
    // let it run out first, then read what it produced.
    std::thread::sleep(PROBE_GRACE + Duration::from_millis(300));
    match h.next_matching(Harness::terminal) {
        Some(Event::ConnError { reason, .. }) => assert!(reason.contains("network change"), "{reason}"),
        other => panic!("{other:?}"),
    }
    assert!(t0.elapsed() >= PROBE_GRACE, "the server was given the grace period");
    assert!(t0.elapsed() < PROBE_GRACE + Duration::from_secs(5));
    let (_, resumed) = h.expect_ready();
    assert!(resumed, "the dead connection is replaced by a resume");
}

#[test]
fn network_changed_when_idle_is_nothing() {
    let h = Harness::new(PeerConfig::default());
    assert!(!h.runner.network_changed());
    h.connect();
    h.expect_ready();
    h.runner.suspend();
    h.expect_state("suspended");
    assert!(!h.runner.network_changed(), "suspended means the host said stop");
    assert_eq!(h.runner.status().state, "suspended");
}

fn csi_peer() -> PeerConfig {
    PeerConfig {
        extra_post_auth_features: vec!["<csi xmlns='urn:xmpp:csi:0'/>".into()],
        ..PeerConfig::default()
    }
}

/// The next non-stanza element the peer saw from the client: `<active/>` or
/// `<inactive/>` reach it as `PeerEvent::Stanza` like everything else.
fn peer_csi(peer: &FakePeer, within: Duration) -> Option<String> {
    peer.wait_for(within, |e| matches!(e, PeerEvent::Stanza(el) if el.ns() == "urn:xmpp:csi:0"))
        .map(|e| match e {
            PeerEvent::Stanza(el) => el.name().to_owned(),
            _ => unreachable!(),
        })
}

#[test]
fn csi_is_spoken_when_offered_and_repeated_on_resume() {
    let h = Harness::new(csi_peer());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_millis(100)];
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    match h.next_matching(|e| matches!(e, Event::Ready { .. }) || Harness::terminal(e)) {
        Some(Event::Ready { features, .. }) => {
            assert!(features.iter().any(|f| f == "urn:xmpp:csi:0"), "{features:?}");
            assert!(features.iter().any(|f| f == "urn:xmpp:sm:3"), "{features:?}");
        }
        other => panic!("{other:?}"),
    }
    let st = h.runner.status();
    assert!(st.csi);
    // A fresh stream is active already; nothing is said for that.
    assert!(peer_csi(&h.peer, Duration::from_millis(300)).is_none());

    h.runner.set_active(false);
    assert_eq!(peer_csi(&h.peer, T).as_deref(), Some("inactive"));

    // Dropped and resumed: the resumed stream is told again, since the host
    // is still inactive and a server may or may not have kept it.
    h.peer.cmd(PeerCmd::Drop(0));
    assert!(matches!(h.next_matching(Harness::terminal), Some(Event::ConnError { .. })));
    let (_, resumed) = h.expect_ready();
    assert!(resumed);
    assert_eq!(peer_csi(&h.peer, T).as_deref(), Some("inactive"));

    h.runner.set_active(true);
    assert_eq!(peer_csi(&h.peer, T).as_deref(), Some("active"));
    // A stanza still flows and is still counted; the nonzas were not.
    h.runner.send(message("m1"));
    h.peer.expect_stanza(T).expect("peer receives");
    h.peer.send("<a xmlns='urn:xmpp:sm:3' h='1'/>");
    match h.next_matching(|e| matches!(e, Event::Acked(_))) {
        Some(Event::Acked(v)) => assert_eq!(v.len(), 1, "h=1 acks exactly the one stanza"),
        other => panic!("{other:?}"),
    }
}

#[test]
fn csi_declared_before_connect_is_said_once_ready() {
    let h = Harness::new(csi_peer());
    h.runner.set_active(false);
    h.connect();
    h.expect_ready();
    assert_eq!(peer_csi(&h.peer, T).as_deref(), Some("inactive"));
}

#[test]
fn csi_is_silent_when_the_server_lacks_it() {
    let h = Harness::new(PeerConfig::default());
    h.connect();
    h.expect_ready();
    assert!(!h.runner.status().csi);
    h.runner.set_active(false);
    assert!(
        peer_csi(&h.peer, Duration::from_millis(500)).is_none(),
        "no nonza to a server that never offered urn:xmpp:csi:0"
    );
}

#[test]
fn a_resumed_session_can_be_resumed_again() {
    // The resume id lives on across a resume (§5). Before 2026-09-23 the
    // second drop found none and bound afresh, which a phone -- suspended and
    // resumed many times a day -- would have met on its second morning.
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_millis(100)];
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    for round in 1..=3 {
        assert!(h.runner.suspend(), "round {round}");
        h.expect_state("suspended");
        h.runner.connect().unwrap();
        let (_, resumed) = h.expect_ready();
        assert!(resumed, "round {round} resumed");
        assert!(h.runner.status().resumable, "round {round} still holds an id");
    }
    h.peer.cmd(PeerCmd::Drop(0));
    assert!(matches!(h.next_matching(Harness::terminal), Some(Event::ConnError { .. })));
    let (_, resumed) = h.expect_ready();
    assert!(resumed, "a drop after several resumes still resumes");
}

// ---------------------------------------------------------------------------
// Dropping the runner

/// The C host frees the notify's user data right after `axs_destroy`. Every
/// notify, the one after `Ready` included, has to be fenced by the runner's
/// life: drop a runner while its connection is in every phase there is --
/// dialling, negotiating, ready with stanzas arriving -- and count the
/// notifies that arrive after `drop` returned. There must be none.
#[test]
fn no_notify_runs_after_the_runner_is_dropped() {
    let peer = FakePeer::spawn(PeerConfig::default());
    let late = Arc::new(AtomicUsize::new(0));
    let total = Arc::new(AtomicUsize::new(0));
    for round in 0..24u64 {
        let alive = Arc::new(AtomicBool::new(true));
        let notify = {
            let (alive, late, total) = (alive.clone(), late.clone(), total.clone());
            Arc::new(move || {
                total.fetch_add(1, Ordering::SeqCst);
                if !alive.load(Ordering::SeqCst) {
                    late.fetch_add(1, Ordering::SeqCst);
                }
            })
        };
        let runner = Runner::new(notify);
        let mut cfg = Config::new(
            "example.test",
            Endpoint::StartTls {
                host: "127.0.0.1".into(),
                port: peer.addr.port(),
            },
            Credentials {
                username: "me".into(),
                password: "secret".into(),
                fast_token: None,
                oauth_token: None,
            },
        );
        cfg.resource = Some("desk".into());
        cfg.allow_plain = true;
        cfg.auto_reconnect = true;
        cfg.backoff = vec![Duration::from_millis(1)];
        runner.configure(cfg);
        runner.connect().unwrap();
        // Rounds drop at different moments: some before the peer has even
        // seen the header, some in the middle of the login, some once
        // stanzas flow. `Ready` is the arm that was unfenced.
        match round % 3 {
            0 => {}
            1 => std::thread::sleep(Duration::from_millis(round / 3)),
            _ => {
                let deadline = Instant::now() + T;
                while Instant::now() < deadline {
                    if runner.status().ready {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(1));
                }
                for _ in 0..4 {
                    peer.send("<message xmlns='jabber:client' from='you@example.test/p' type='chat'><body>x</body></message>");
                }
            }
        }
        drop(runner);
        // From here the closure must be dead to the world. The thread it
        // ran on may still be finishing; give it time to be wrong.
        alive.store(false, Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(20));
        assert_eq!(late.load(Ordering::SeqCst), 0, "round {round}: a notify ran after drop");
        let _ = peer.drain();
    }
    assert!(total.load(Ordering::SeqCst) > 0, "the notify was exercised at all");
}

// ---------------------------------------------------------------------------
// The 2026-09-24 review's findings, one test each

/// H-1: a stanza the host sends in the instant the transport thread dies
/// used to go down with the thread's channel -- sent to a live, ready
/// connection, never written, tracked nowhere. `suspend` right after `send`
/// is that instant made deterministic enough: the thread may or may not
/// have taken the stanza off its channel before the socket went. Either way
/// it must reach the peer: on the connection that died, replayed, or from
/// the pending queue after the resume.
#[test]
fn a_stanza_sent_as_the_connection_dies_is_kept_for_the_next_one() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            ..PeerConfig::default()
        },
    );
    h.connect();
    h.expect_ready();
    let mut seen = std::collections::HashSet::new();
    let note = |el: Element, seen: &mut std::collections::HashSet<String>| {
        if let Some(id) = el.attr("id") {
            seen.insert(id.to_owned());
        }
    };
    for round in 0..20 {
        let id = format!("late-{round}");
        h.runner.send(message(&id));
        assert!(h.runner.suspend(), "round {round}: there was a connection to suspend");
        while let Some(el) = h.peer.expect_stanza(Duration::from_millis(20)) {
            note(el, &mut seen);
        }
        h.runner.connect().unwrap();
        let (_, resumed) = h.expect_ready();
        assert!(resumed, "round {round}: the session resumes");
        let deadline = Instant::now() + T;
        while !seen.contains(&id) && Instant::now() < deadline {
            if let Some(el) = h.peer.expect_stanza(Duration::from_millis(200)) {
                note(el, &mut seen);
            }
        }
        assert!(seen.contains(&id), "round {round}: {id} was sent and never reached the peer");
    }
    assert_eq!(h.runner.status().state, "connected");
}

/// H-2 (chaos finding 5): a redial that connects and then dies before
/// `<resumed/>` used to overwrite the held resume id with the new stream's
/// `None`, so the next attempt bound afresh and everything the server had
/// queued for the hibernated session was gone from the client's point of
/// view. The id is the server's answer to give: only `<failed/>` or the
/// host's own close take it away.
#[test]
fn a_redial_that_dies_before_resumed_keeps_the_resume_id() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            ..PeerConfig::default()
        },
    );
    h.connect();
    h.expect_ready();
    h.runner.send(message("m1"));
    h.peer.expect_stanza(T).expect("peer receives");
    h.peer.cmd(PeerCmd::Drop(1));
    match h.next_matching(Harness::terminal) {
        Some(Event::Disconnected { .. }) => {}
        other => panic!("{other:?}"),
    }
    assert!(h.runner.status().resumable);

    // A front door that accepts and hangs up at once: a load balancer whose
    // backend is down. The dial succeeds, the header goes out, the read
    // fails -- a connection that never got as far as <resumed/>.
    let slam = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = slam.local_addr().unwrap().port();
    std::thread::spawn(move || {
        for s in slam.incoming().take(1) {
            drop(s);
        }
    });
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.endpoint = Endpoint::StartTls {
        host: "127.0.0.1".into(),
        port,
    };
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    match h.next_matching(Harness::terminal) {
        Some(Event::Disconnected { .. }) => {}
        other => panic!("{other:?}"),
    }
    assert!(
        h.runner.status().resumable,
        "the server still holds the session; an attempt that never heard <resumed/> or <failed/> must keep the id"
    );

    // Back to the real peer: the session resumes and the stanza is replayed.
    h.runner.configure(h.config(Mode::Client, "secret"));
    h.runner.connect().unwrap();
    let (_, resumed) = h.expect_ready();
    assert!(resumed, "the third connection resumes the first's session");
    assert_eq!(h.peer.expect_stanza(T).unwrap().attr("id"), Some("m1"));
}

/// H-3 (chaos finding 2), the live `<a/>`: an `h` above what was sent used
/// to be believed, and a stanza no server ever received was reported as
/// acknowledged -- shown as delivered, never resent. XEP-0198 §4 makes it a
/// stream error; nothing it claims is confirmed.
#[test]
fn an_ack_above_the_send_count_is_a_stream_error_and_confirms_nothing() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.runner.send(message("one"));
    h.peer.expect_stanza(T).expect("peer receives");
    h.peer.drain();

    h.peer.send("<a xmlns='urn:xmpp:sm:3' h='3'/>");
    match h.next_matching(|e| matches!(e, Event::Acked(_)) || Harness::terminal(e)) {
        Some(Event::ConnError { reason, condition, .. }) => {
            assert!(reason.contains("handled-count-too-high"), "{reason}");
            assert!(reason.contains("3 handled, 1 were sent"), "{reason}");
            assert_eq!(condition.as_deref(), Some("undefined-condition"));
        }
        other => panic!("expected the stream error, got {other:?}"),
    }
    assert_eq!(h.runner.status().unacked, 1, "the stanza the server never had stays unacknowledged");
    // The peer was told why before the socket went, as the XEP asks.
    let told = h.peer.wait_for(T, |e| {
        matches!(e, PeerEvent::Stanza(el) if el.name() == "error"
            && el.children().any(|c| c.name() == "handled-count-too-high" && c.attr("h") == Some("3") && c.attr("send-count") == Some("1")))
    });
    assert!(told.is_some(), "the peer sees <stream:error/> with <handled-count-too-high h='3' send-count='1'/>");
    // The retry policy runs like any other transport failure, and the
    // stanza goes out again on the next session.
    h.expect_ready();
    assert_eq!(h.runner.status().state, "connected");
    let again = h.peer.wait_for(T, |e| matches!(e, PeerEvent::Stanza(el) if el.attr("id") == Some("one")));
    assert!(again.is_some(), "'one' is replayed on the next session");
}

/// H-3 (chaos finding 2), the resume: a `<resumed h/>` above what the old
/// session was ever sent used to pop the whole unacked queue as acknowledged.
/// Now it is the same stream error, the queue is left whole, the id is
/// dropped, and the next attempt binds afresh and replays everything.
#[test]
fn a_resume_claiming_more_than_was_sent_is_refused_and_replayed_afresh() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            resume_h_extra: 2,
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.runner.send(message("m1"));
    h.runner.send(message("m2"));
    for _ in 0..2 {
        h.peer.expect_stanza(T).expect("peer receives");
    }
    assert_eq!(h.runner.status().unacked, 2);

    // The peer will answer the resume with h='4': two handled, two invented.
    h.peer.cmd(PeerCmd::Drop(0));
    match h.next_matching(Harness::terminal) {
        Some(Event::ConnError { .. }) => {}
        other => panic!("{other:?}"),
    }
    match h.next_matching(|e| matches!(e, Event::Acked(_) | Event::Ready { .. }) || Harness::terminal(e)) {
        Some(Event::ConnError { reason, condition, .. }) => {
            assert!(reason.contains("handled-count-too-high"), "{reason}");
            assert!(reason.contains("4 handled, 2 were sent"), "{reason}");
            assert_eq!(condition.as_deref(), Some("undefined-condition"));
        }
        other => panic!("expected the stream error on the resume, got {other:?}"),
    }
    let st = h.runner.status();
    assert_eq!(st.unacked, 2, "nothing was confirmed by a count that cannot be true");
    assert!(!st.resumable, "a session whose count is wrong is not resumed again");

    // The next attempt binds afresh and replays both.
    let (_, resumed) = h.expect_ready();
    assert!(!resumed);
    let mut ids = std::collections::HashSet::new();
    let deadline = Instant::now() + T;
    while ids.len() < 2 && Instant::now() < deadline {
        if let Some(el) = h.peer.expect_stanza(Duration::from_millis(200)) {
            if let Some(id) = el.attr("id") {
                ids.insert(id.to_owned());
            }
        }
    }
    assert_eq!(ids, ["m1".to_owned(), "m2".to_owned()].into_iter().collect());
}

/// The other side of H-3: a `<resumed h/>` *below* what the old stream
/// sent -- a server that lost count, or lied low -- has the client send the
/// rest again, and those resends were sent. The bound on the server's next
/// `<a h/>` is everything the session was ever sent, first copies and
/// second, so a server that handled both and says so is not reporting too
/// high; one past even that still is. Seen as the chaos suite's
/// `chaos-resume-h-too-low` losing the stream a second time to
/// `handled-count-too-high`, because the bound had been rewound to the
/// server's number.
#[test]
fn a_resume_below_the_send_count_counts_the_resends_toward_the_bound() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            // Wrapping: three below the honest count.
            resume_h_extra: 3u32.wrapping_neg(),
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    for id in ["m1", "m2", "m3"] {
        h.runner.send(message(id));
    }
    for _ in 0..3 {
        h.peer.expect_stanza(T).expect("peer receives");
    }
    assert_eq!(h.runner.status().unacked, 3);

    // The peer handled three and will say h='0': all three go out again,
    // and the peer then holds six.
    h.peer.cmd(PeerCmd::Drop(0));
    match h.next_matching(Harness::terminal) {
        Some(Event::ConnError { .. }) => {}
        other => panic!("{other:?}"),
    }
    match h.next_matching(|e| matches!(e, Event::Acked(_) | Event::Ready { .. }) || Harness::terminal(e)) {
        Some(Event::Ready { resumed: true, .. }) => {}
        other => panic!("expected the resume with nothing confirmed, got {other:?}"),
    }
    let ids: Vec<String> = (0..3)
        .map(|_| h.peer.expect_stanza(T).unwrap().attr("id").unwrap().to_owned())
        .collect();
    assert_eq!(ids, vec!["m1", "m2", "m3"]);
    assert_eq!(h.runner.status().unacked, 3, "the three are tracked again");

    // Six is the peer's honest count of what it handled, twice over: not
    // too high, and it confirms the three.
    h.peer.send("<a xmlns='urn:xmpp:sm:3' h='6'/>");
    match h.next_matching(|e| matches!(e, Event::Acked(_)) || Harness::terminal(e)) {
        Some(Event::Acked(v)) => assert_eq!(v.len(), 3),
        other => panic!("expected the ack, got {other:?}"),
    }
    let st = h.runner.status();
    assert_eq!(st.unacked, 0);
    assert_eq!(st.state, "connected");

    // Past everything ever sent is still the error, at that bound.
    h.peer.send("<a xmlns='urn:xmpp:sm:3' h='7'/>");
    match h.next_matching(|e| matches!(e, Event::Acked(_)) || Harness::terminal(e)) {
        Some(Event::ConnError { reason, .. }) => {
            assert!(reason.contains("7 handled, 6 were sent"), "{reason}");
        }
        other => panic!("expected the stream error, got {other:?}"),
    }
}

/// H-4: the resume id is a credential -- whoever holds it can take the
/// session over -- and the log ends up in bug reports. The `resuming` line
/// says how long the id is and nothing more.
#[test]
fn the_resume_id_never_appears_in_the_log() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.peer.cmd(PeerCmd::Drop(0));
    let mut logs = Vec::new();
    let ev = h.next_matching(|e| {
        if let Event::Log { text, .. } = e {
            logs.push(text.clone());
        }
        matches!(e, Event::Ready { .. })
    });
    assert!(matches!(ev, Some(Event::Ready { resumed: true, .. })), "{ev:?}");
    let line = logs
        .iter()
        .find(|l| l.starts_with("resuming session"))
        .expect("the resume is logged at all");
    assert!(
        line.starts_with("resuming session (id of ") && line.contains(" chars) with inbound h="),
        "{line}"
    );
    // The peer's ids are `sid-N`; no line carries one.
    assert!(logs.iter().all(|l| !l.contains("sid-")), "{logs:?}");
}

/// M-1: a `<conflict/>` stream error is the server saying another session
/// won the resource. Retrying with the same resource kicks that one, which
/// kicks back, for ever; it is an authentication-class failure that names
/// its condition, so the host can pick another resource. Every other stream
/// error stays a transport failure, now with its condition on the event.
#[test]
fn a_conflict_stream_error_is_not_retried_and_names_its_condition() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.peer.drain();
    h.peer.send("<stream:error><conflict xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>");
    match h.next_matching(Harness::terminal) {
        Some(Event::AuthError { reason, condition, .. }) => {
            assert!(reason.contains("conflict"), "{reason}");
            assert_eq!(condition.as_deref(), Some("conflict"));
        }
        other => panic!("expected AuthError(conflict), got {other:?}"),
    }
    h.expect_state("disconnected");
    assert!(
        h.peer.wait_for(Duration::from_millis(500), |e| matches!(e, PeerEvent::Connected)).is_none(),
        "a conflict is never retried with the same resource"
    );

    // Any other stream error: retried, and the host hears the condition.
    h.runner.connect().unwrap();
    h.expect_ready();
    h.peer.send("<stream:error><policy-violation xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>");
    match h.next_matching(Harness::terminal) {
        Some(Event::ConnError { condition, .. }) => assert_eq!(condition.as_deref(), Some("policy-violation")),
        other => panic!("expected ConnError(policy-violation), got {other:?}"),
    }
    h.expect_state("waiting");
}

/// FFI review M1: a panic on the transport thread used to unwind past
/// `ended` and leave the session at `connected` with a socket nobody read.
/// The host's notify runs on that thread after every event; one that
/// panics once stands in for a bug in the stream or TLS code on remote
/// input, which is what the guard is for. The connection ends like any
/// transport failure, the retry policy runs, the stanza that was being
/// delivered is not lost, and the session goes on sending.
#[test]
fn a_panic_on_the_transport_thread_ends_the_connection_and_the_session_recovers() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();

    h.panic_next_notify.store(true, Ordering::SeqCst);
    // The next event the transport thread queues is the one whose notify
    // panics; an inbound stanza is the cheapest way to cause one. It is
    // queued before the notify runs, so the host still gets it.
    h.peer.send("<message xmlns='jabber:client' from='you@example.test/p' type='chat' id='in'><body>x</body></message>");
    let (hn, st) = h.expect_stanza();
    assert_eq!((hn, st.attr("id")), (1, Some("in")), "the stanza being delivered is not lost");
    match h.next_matching(Harness::terminal) {
        Some(Event::ConnError { reason, .. }) => {
            assert!(reason.starts_with("transport thread panicked: "), "{reason}");
            assert!(reason.contains("injected panic"), "{reason}");
        }
        other => panic!("expected the panic reported as ConnError, got {other:?}"),
    }
    h.expect_state("waiting");
    assert!(!h.runner.status().connected, "the dead thread's connection is not reported as live");

    let (_, resumed) = h.expect_ready();
    assert!(resumed, "the retry resumes the session");
    h.runner.send(message("poke"));
    assert_eq!(h.peer.expect_stanza(T).unwrap().attr("id"), Some("poke"), "the session sends again after the retry");
}

/// A NAT table entry expiring, a phone's radio going away: the socket takes
/// the write, the stanza and its `<r/>` "go out", and nothing comes back.
/// That `<r/>` is the only liveness check the session has between network
/// changes, and until now nothing timed it out -- the stanza sat unconfirmed
/// until the kernel gave up on the socket, minutes later.
#[test]
fn an_unanswered_ack_request_ends_the_connection_and_the_stanza_is_replayed() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_millis(100)];
    cfg.ack_timeout = Duration::from_millis(500);
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();

    let t0 = Instant::now();
    h.runner.send(message("m1"));
    assert_eq!(h.peer.expect_stanza(T).unwrap().attr("id"), Some("m1"));
    match h.next_matching(Harness::terminal) {
        Some(Event::ConnError { reason, .. }) => assert!(reason.contains("ack request"), "{reason}"),
        other => panic!("{other:?}"),
    }
    assert!(t0.elapsed() >= Duration::from_millis(500), "the server was given the timeout");
    assert!(t0.elapsed() < T, "and not much more");
    // The peer here took m1 and only kept quiet about it, so the resume's
    // `h` is what confirms it; a peer that had lost it would have it
    // replayed the same way (`resumes_and_replays_after_the_peer_drops`).
    // Either way the row does not stay unconfirmed for the kernel's sake.
    match h.next_matching(|e| matches!(e, Event::Acked(_)) || Harness::terminal(e)) {
        Some(Event::Acked(v)) => assert_eq!(v[0].attr("id"), Some("m1"), "confirmed by the resume"),
        other => panic!("{other:?}"),
    }
    let (_, resumed) = h.expect_ready();
    assert!(resumed, "the dead connection is replaced by a resume");
}

// ---------------------------------------------------------------------------
// The link stays honest (LIVENESS.md §3, §7)

/// Nothing sent, nothing received: after `ping_interval` the runner asks
/// the server for an `<a/>` on its own, and a server that answers costs one
/// round trip and no state change.
#[test]
fn the_idle_keepalive_probes_after_ping_interval() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.ping_interval = Duration::from_millis(300);
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.peer.drain();

    let t0 = Instant::now();
    assert!(
        h.peer.wait_for(T, |e| matches!(e, PeerEvent::AckRequested(_))).is_some(),
        "an idle connection is probed with <r/>"
    );
    assert!(t0.elapsed() >= Duration::from_millis(250), "not before the interval");
    assert!(t0.elapsed() < Duration::from_secs(3), "and not long after it");
    // And again, since the answer is all that was read.
    assert!(
        h.peer.wait_for(T, |e| matches!(e, PeerEvent::AckRequested(_))).is_some(),
        "the keepalive repeats"
    );
    let st = h.runner.status();
    assert_eq!(st.state, "connected");
    assert!(st.connected && st.ready);
    assert!(
        !h.peer.drain().iter().any(|e| matches!(e, PeerEvent::Connected | PeerEvent::Closed)),
        "a server that answers keeps its connection"
    );
}

/// A keepalive nobody answers is a dead link: it ends after `probe_grace`
/// (not `ack_timeout`), the runner says `connecting` at once and redials
/// without waiting out the backoff, and the session resumes.
#[test]
fn a_silent_keepalive_ends_the_link_after_probe_grace_and_redials_at_once() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    // A backoff the immediate path must not wait out.
    cfg.backoff = vec![Duration::from_secs(20)];
    cfg.ping_interval = Duration::from_millis(300);
    cfg.probe_grace = Duration::from_millis(200);
    cfg.ack_timeout = Duration::from_secs(30);
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();

    let t0 = Instant::now();
    match h.next_matching(Harness::terminal) {
        Some(Event::ConnError { reason, retry_in, .. }) => {
            assert!(reason.contains("probe"), "{reason}");
            assert!(retry_in.is_zero(), "no backoff after a silent probe: {retry_in:?}");
        }
        other => panic!("{other:?}"),
    }
    let ended_after = t0.elapsed();
    assert!(ended_after >= Duration::from_millis(450), "interval plus grace: {ended_after:?}");
    assert!(ended_after < Duration::from_secs(3), "and not the ack timeout: {ended_after:?}");
    // The word changes before the dial, and it is never `waiting`.
    match h.next_matching(|e| matches!(e, Event::State(_))) {
        Some(Event::State(s)) => assert_eq!(s, "connecting"),
        other => panic!("{other:?}"),
    }
    let (_, resumed) = h.expect_ready();
    assert!(resumed, "the dead connection is replaced by a resume");
    assert!(t0.elapsed() < Duration::from_secs(5), "the 20 s backoff was not waited out");
}

/// A redial that carries a resume id has `resume_timeout` to get its
/// answer. A server that takes the socket and says nothing has the id
/// dropped under it, and the next dial -- at once, no backoff -- binds
/// fresh.
#[test]
fn a_resume_dial_past_resume_timeout_drops_the_id_and_binds_fresh() {
    let h = Harness::new(
        PeerConfig {
            hang_resume: true,
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_millis(100), Duration::from_secs(20)];
    cfg.connect_timeout = Duration::from_secs(10);
    cfg.resume_timeout = Duration::from_millis(400);
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    assert!(h.runner.status().resumable);
    h.peer.drain();

    h.peer.cmd(PeerCmd::Drop(0));
    h.expect_state("waiting");
    let t0 = Instant::now();
    assert!(
        h.peer.wait_for(T, |e| matches!(e, PeerEvent::ResumeHung)).is_some(),
        "the redial tried to resume"
    );
    match h.next_matching(Harness::terminal) {
        Some(Event::ConnError { reason, retry_in, .. }) => {
            assert!(reason.contains("resume timed out"), "{reason}");
            assert!(retry_in.is_zero(), "the fresh bind follows at once: {retry_in:?}");
        }
        other => panic!("{other:?}"),
    }
    assert!(t0.elapsed() >= Duration::from_millis(400), "the server had the deadline");
    assert!(t0.elapsed() < Duration::from_secs(5), "and not the connect timeout");
    let (_, resumed) = h.expect_ready();
    assert!(!resumed, "the id was dropped: a fresh bind");
    assert!(t0.elapsed() < Duration::from_secs(8), "no backoff was waited out");
}

/// A phone waking up says "network changed" several times over. The first
/// call redials; the ones that follow while that dial is younger than the
/// resume deadline are nothing, or the dial never finishes.
#[test]
fn network_changed_during_a_young_dial_is_a_no_op() {
    // A listener that never accepts: the connect succeeds at the TCP level
    // (the backlog takes it) and the stream then waits for features that
    // never come, which is a dial that stays `connecting`.
    let sink = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.endpoint = Endpoint::StartTls {
        host: "127.0.0.1".into(),
        port: sink.local_addr().unwrap().port(),
    };
    cfg.auto_reconnect = true;
    cfg.connect_timeout = Duration::from_secs(20);
    cfg.resume_timeout = Duration::from_millis(600);
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_state("connecting");
    std::thread::sleep(Duration::from_millis(100));
    assert_eq!(h.runner.status().state, "connecting");

    assert!(!h.runner.network_changed(), "a dial 100 ms old is left alone");
    while let Some(ev) = h.runner.next_event() {
        assert!(matches!(ev, Event::Log { .. }), "nothing but a log line: {ev:?}");
    }
    assert_eq!(h.runner.status().state, "connecting");

    // Past the deadline the same signal restarts the dial: a second
    // connection reaches the sink. (`connecting` to `connecting` is no
    // state change, so the socket is the evidence.)
    sink.set_nonblocking(true).unwrap();
    // Held, not dropped: a closed accept is a reset the client would redial
    // on, and this test is about the signal, not the socket.
    let mut held = Vec::new();
    held.push(sink.accept().expect("the first dial reached the sink").0);
    assert!(sink.accept().is_err(), "and only the first");
    std::thread::sleep(Duration::from_millis(600));
    assert!(h.runner.network_changed(), "an old dial is restarted: {:?}", h.runner.status());
    let t0 = Instant::now();
    loop {
        if let Ok((s, _)) = sink.accept() {
            held.push(s);
            break;
        }
        assert!(t0.elapsed() < T, "the redial never reached the sink");
        std::thread::sleep(Duration::from_millis(20));
    }
    assert_eq!(h.runner.status().state, "connecting");
    drop(held);
    drop(sink);
}

// ---------------------------------------------------------------------------
// Added by the 2026-09-28 review: the liveness rules' edges (LIVENESS.md §3, §7a)

/// A host may switch the keepalive off; an idle stream then sends nothing
/// on its own and stays `connected`.
#[test]
fn the_keepalive_is_off_when_ping_interval_is_zero() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.ping_interval = Duration::ZERO;
    cfg.probe_grace = Duration::from_millis(100);
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.peer.drain();
    std::thread::sleep(Duration::from_millis(700));
    let seen = h.peer.drain();
    assert!(
        !seen.iter().any(|e| matches!(e, PeerEvent::AckRequested(_) | PeerEvent::Closed)),
        "an idle stream with the keepalive off sends nothing: {seen:?}"
    );
    assert_eq!(h.runner.status().state, "connected");
}

/// LIVENESS.md §7a: a probe is answered by any inbound byte, not only by
/// `<a/>`. A server that never answers `<r/>` but is still talking keeps
/// its connection; once it falls silent the next probe ends it.
#[test]
fn a_probe_is_answered_by_any_inbound_byte() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.ping_interval = Duration::from_millis(300);
    cfg.probe_grace = Duration::from_millis(1000);
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.peer.drain();
    assert!(
        h.peer.wait_for(T, |e| matches!(e, PeerEvent::AckRequested(_))).is_some(),
        "the keepalive probe went out"
    );
    // A stanza from the server within the grace: the probe is cleared.
    h.peer.cmd(PeerCmd::Send(
        "<message xmlns='jabber:client' from='a@example.test' to='me@example.test'><body>hi</body></message>".into(),
    ));
    h.expect_stanza();
    let t0 = Instant::now();
    // Had the probe kept its clock, the connection would end within the
    // grace of the probe, which was sent before the stanza. It ends only
    // after another interval of silence plus a full grace.
    let mut ended = None;
    while t0.elapsed() < Duration::from_millis(1100) {
        if let Some(ev) = h.runner.next_event() {
            if Harness::terminal(&ev) {
                ended = Some(ev);
                break;
            }
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    assert!(ended.is_none(), "the stanza did not count as the server's answer: {ended:?}");
    assert_eq!(h.runner.status().state, "connected");
    // Silence after that is still found.
    match h.next_matching(Harness::terminal) {
        Some(Event::ConnError { reason, .. }) => assert!(reason.contains("probe"), "{reason}"),
        other => panic!("{other:?}"),
    }
    assert!(t0.elapsed() >= Duration::from_millis(1100), "{:?}", t0.elapsed());
}

/// The resume deadline is the resume's: a dial without a resume id keeps
/// the connect timeout, however short the resume deadline is.
#[test]
fn the_resume_deadline_does_not_shorten_a_fresh_dial() {
    let sink = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.endpoint = Endpoint::StartTls {
        host: "127.0.0.1".into(),
        port: sink.local_addr().unwrap().port(),
    };
    cfg.auto_reconnect = true;
    cfg.connect_timeout = Duration::from_secs(20);
    cfg.resume_timeout = Duration::from_millis(200);
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_state("connecting");
    assert!(!h.runner.status().resumable);
    let t0 = Instant::now();
    while t0.elapsed() < Duration::from_millis(900) {
        if let Some(ev) = h.runner.next_event() {
            assert!(!Harness::terminal(&ev), "a fresh dial ended at the resume deadline: {ev:?}");
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    assert_eq!(h.runner.status().state, "connecting");
    drop(sink);
}

/// Without auto-reconnect a silent probe ends the connection as
/// `disconnected` -- never left at `connecting` with nothing dialling --
/// and the resume id is kept, so the host's next `connect` resumes.
#[test]
fn a_silent_probe_without_auto_reconnect_disconnects_and_keeps_the_resume_id() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = false;
    cfg.ping_interval = Duration::from_millis(300);
    cfg.probe_grace = Duration::from_millis(200);
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    let t0 = Instant::now();
    match h.next_matching(Harness::terminal) {
        Some(Event::Disconnected { reason, .. }) => assert!(reason.contains("probe"), "{reason}"),
        other => panic!("{other:?}"),
    }
    assert!(t0.elapsed() < Duration::from_secs(3));
    h.expect_state("disconnected");
    let st = h.runner.status();
    assert_eq!(st.state, "disconnected");
    assert!(st.resumable, "the id survives a probe's failure");
    assert!(!st.connected);
    // The host dials again: a resume.
    h.runner.connect().unwrap();
    let (_, resumed) = h.expect_ready();
    assert!(resumed);
}

// ---------------------------------------------------------------------------
// Fixed after the 2026-09-28 review (M-3): the resume deadline's clock

/// The 5 s a resume gets (LIVENESS.md §2.2) count from `<resume/>` going
/// out, not from the dial: a link where the socket, TLS and SASL take
/// longer than the deadline still resumes, and the unacked queue is
/// trimmed by the server's `h` rather than replayed onto a fresh bind.
#[test]
fn a_slow_handshake_still_resumes_within_the_resume_window() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            handshake_delay: Duration::from_millis(700),
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = false;
    cfg.connect_timeout = Duration::from_secs(10);
    cfg.resume_timeout = Duration::from_millis(400);
    h.runner.configure(cfg.clone());
    h.runner.connect().unwrap();
    h.expect_ready();
    h.runner.send(message("m1"));
    h.peer.expect_stanza(T).expect("peer receives");
    assert_eq!(h.runner.status().unacked, 1);

    // The peer handled m1 and the socket dies without a word.
    h.peer.cmd(PeerCmd::Drop(0));
    match h.next_matching(Harness::terminal) {
        Some(Event::Disconnected { .. }) => {}
        other => panic!("{other:?}"),
    }
    assert!(h.runner.status().resumable);
    h.peer.drain();

    // The redial's handshake takes 700 ms against a 400 ms resume deadline.
    // Measured from the dial, the deadline would expire before <resume/>
    // is even sent, drop the id, and the next dial would bind fresh and
    // replay m1; measured from <resume/>, the peer answers in time.
    let t0 = Instant::now();
    h.runner.connect().unwrap();
    match h.next_matching(|e| matches!(e, Event::Acked(_)) || Harness::terminal(e)) {
        Some(Event::Acked(v)) => assert_eq!(v[0].attr("id"), Some("m1"), "confirmed by the server's h, not replayed"),
        other => panic!("{other:?}"),
    }
    let (_, resumed) = h.expect_ready();
    assert!(resumed, "a slow handshake is the connect timeout's business, not the resume deadline's");
    assert!(t0.elapsed() >= Duration::from_millis(700), "the peer did sit on the header");
    assert_eq!(h.runner.status().unacked, 0);
    // Nothing was replayed: the next stanza the peer sees is a new one.
    h.runner.send(message("m2"));
    assert_eq!(h.peer.expect_stanza(T).unwrap().attr("id"), Some("m2"));
    assert!(h.peer.expect_stanza(Duration::from_millis(200)).is_none(), "m1 was not sent twice");
}

/// And the deadline still bites where it should: a server that takes the
/// `<resume/>` and never answers it, after the same slow handshake, has
/// the id dropped `resume_timeout` after the `<resume/>` went out -- not
/// after the dial began, and not at the connect timeout.
#[test]
fn the_resume_deadline_counts_from_the_resume_going_out() {
    let h = Harness::new(
        PeerConfig {
            hang_resume: true,
            handshake_delay: Duration::from_millis(500),
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    // The drop's own redial waits backoff[0]; the fresh bind after the
    // resume deadline waits nothing, and must not fall into the 20 s.
    cfg.backoff = vec![Duration::from_millis(100), Duration::from_secs(20)];
    cfg.connect_timeout = Duration::from_secs(10);
    cfg.resume_timeout = Duration::from_millis(400);
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.peer.drain();
    h.peer.cmd(PeerCmd::Drop(0));
    h.expect_state("waiting");
    let t0 = Instant::now();
    assert!(h.peer.wait_for(T, |e| matches!(e, PeerEvent::ResumeHung)).is_some());
    let asked = t0.elapsed();
    assert!(asked >= Duration::from_millis(500), "the handshake was slow: {asked:?}");
    match h.next_matching(Harness::terminal) {
        Some(Event::ConnError { reason, retry_in, .. }) => {
            assert!(reason.contains("resume timed out"), "{reason}");
            assert!(retry_in.is_zero(), "{retry_in:?}");
        }
        other => panic!("{other:?}"),
    }
    let ended = t0.elapsed();
    assert!(ended >= asked + Duration::from_millis(350), "the window ran from <resume/>: asked at {asked:?}, ended at {ended:?}");
    assert!(ended < Duration::from_secs(3), "and not the connect timeout: {ended:?}");
    let (_, resumed) = h.expect_ready();
    assert!(!resumed, "the id was dropped: a fresh bind");
}

// ---------------------------------------------------------------------------
// LIVENESS.md §9 (2026-09-29): offline is a state, not an error

use tacky_xmpp::runner::{FAST_FAILURE_WAIT, OFFLINE_RETRY};

/// Every event still queued, for a test that asserts what was *not* said.
fn drain(h: &Harness) -> Vec<Event> {
    let mut v = Vec::new();
    while let Some(ev) = h.runner.next_event() {
        v.push(ev);
    }
    v
}

fn refused_port() -> u16 {
    let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    l.local_addr().unwrap().port()
}

#[test]
fn set_online_false_while_waiting_holds_offline_without_an_error() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_secs(30)];
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    h.peer.cmd(PeerCmd::Drop(0));
    h.expect_state("waiting");
    assert_eq!(h.runner.status().attempt, 1);
    drain(&h);

    assert!(h.runner.set_online(false));
    h.expect_state("offline");
    let st = h.runner.status();
    assert_eq!(st.attempt, 0, "the wait is not an attempt");
    assert!(st.resumable, "the resume id is held");
    assert_eq!(st.retry_in_ms, None, "nothing to count down");
    for ev in drain(&h) {
        assert!(matches!(ev, Event::Log { .. }), "no error while offline: {ev:?}");
    }

    // The network is back: a dial at once, no backoff, and the session resumes.
    let t0 = Instant::now();
    assert!(h.runner.set_online(true));
    let (_, resumed) = h.expect_ready();
    assert!(resumed);
    assert!(t0.elapsed() < Duration::from_secs(5), "the 30 s entry was not waited out");
    assert_eq!(h.runner.status().attempt, 0);
}

#[test]
fn a_dial_that_fails_while_offline_stays_offline_and_counts_nothing() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.endpoint = Endpoint::StartTls {
        host: "127.0.0.1".into(),
        port: refused_port(),
    };
    h.runner.configure(cfg);
    assert!(!h.runner.set_online(false), "disconnected: the word is only remembered");
    // The host's own connect dials whatever it said about the network.
    h.runner.connect().unwrap();
    h.expect_state("connecting");
    h.expect_state("offline");
    let st = h.runner.status();
    assert_eq!(st.attempt, 0);
    assert_eq!(st.state, "offline");
    for ev in drain(&h) {
        assert!(matches!(ev, Event::Log { .. }), "a failure while offline is not an error: {ev:?}");
    }

    // A host that says only "the network changed" still gets its dial --
    // and, the port still refusing, is `offline` again with no count.
    assert!(h.runner.network_changed());
    h.expect_state("connecting");
    h.expect_state("offline");
    assert_eq!(h.runner.status().attempt, 0);

    // Told the network is back, with a server there this time.
    h.runner.configure(h.config(Mode::Client, "secret"));
    assert!(h.runner.set_online(true));
    let (_, resumed) = h.expect_ready();
    assert!(!resumed);
    assert_eq!(h.runner.status().state, "connected");
}

#[test]
fn set_online_false_on_a_live_connection_probes_and_keeps_it() {
    let h = Harness::new(PeerConfig::default());
    h.connect();
    h.expect_ready();
    h.peer.drain();

    assert!(h.runner.set_online(false));
    assert!(
        h.peer.wait_for(T, |e| matches!(e, PeerEvent::AckRequested(_))).is_some(),
        "a connected session is probed, not dropped"
    );
    std::thread::sleep(PROBE_GRACE + Duration::from_millis(500));
    assert_eq!(h.runner.status().state, "connected", "the peer answered: the host was wrong");
    h.peer.drain();
    // Back online: probed once more, since the route may have moved.
    assert!(h.runner.set_online(true));
    assert!(h.peer.wait_for(T, |e| matches!(e, PeerEvent::AckRequested(_))).is_some());
    std::thread::sleep(PROBE_GRACE + Duration::from_millis(500));
    assert_eq!(h.runner.status().state, "connected");
}

#[test]
fn set_online_false_on_a_silent_connection_ends_offline_and_resumes_when_back() {
    let h = Harness::new(
        PeerConfig {
            answer_r: false,
            ..PeerConfig::default()
        },
    );
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_secs(30)];
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    h.expect_ready();
    drain(&h);

    assert!(h.runner.set_online(false));
    std::thread::sleep(PROBE_GRACE + Duration::from_millis(300));
    h.expect_state("offline");
    for ev in drain(&h) {
        assert!(matches!(ev, Event::Log { .. }), "no error for a probe that failed offline: {ev:?}");
    }
    assert_eq!(h.runner.status().attempt, 0);

    let t0 = Instant::now();
    assert!(h.runner.set_online(true));
    let (_, resumed) = h.expect_ready();
    assert!(resumed, "the sleep's session is resumed");
    assert!(t0.elapsed() < Duration::from_secs(5));
}

#[test]
fn an_instant_failure_waits_at_most_the_fast_failure_wait() {
    let h = Harness::new(PeerConfig::default());
    let mut cfg = h.config(Mode::Client, "secret");
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_secs(30)];
    cfg.endpoint = Endpoint::StartTls {
        host: "127.0.0.1".into(),
        port: refused_port(),
    };
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
    match h.next_matching(Harness::terminal) {
        Some(Event::ConnError { retry_in, .. }) => {
            assert!(retry_in <= FAST_FAILURE_WAIT, "a refused port waits {retry_in:?}, not the 30 s entry")
        }
        other => panic!("{other:?}"),
    }
    h.expect_state("waiting");
    assert_eq!(h.runner.status().attempt, 1, "counted all the same");
    assert!(OFFLINE_RETRY > FAST_FAILURE_WAIT);
}
