//! The XMPP backend against the session crate's in-process peer, through
//! the trait only: the Harness of tacky-xmpp's tests/runner.rs,
//! with the backend in the runner's place.

use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use tacky_xmpp::fakepeer::{FakePeer, PeerCmd, PeerConfig, PeerEvent};
use serde_json::{Value, json};
use tacky_core::{AccountConfig, Backend, BackendError, Inbound, NetworkEvent, Outbound, Role, XmppBackend};

const T: Duration = Duration::from_secs(5);

struct Harness {
    peer: FakePeer,
    backend: XmppBackend,
    signal: Arc<(Mutex<bool>, Condvar)>,
}

impl Harness {
    fn new(cfg: PeerConfig) -> Self {
        let peer = FakePeer::spawn(cfg);
        let signal = Arc::new((Mutex::new(false), Condvar::new()));
        let s2 = signal.clone();
        let wake = Arc::new(move || {
            let (m, c) = &*s2;
            *m.lock().unwrap() = true;
            c.notify_all();
        });
        Self { peer, backend: XmppBackend::new(wake), signal }
    }

    fn settings(&self) -> Value {
        json!({
            "domain": "example.test",
            "endpoint": {"kind": "starttls", "host": "127.0.0.1", "port": self.peer.addr.port()},
            "username": "me", "password": "secret", "resource": "desk",
            "auto_reconnect": true, "backoff_ms": [100, 200],
            // The fake peer never offers <starttls/>; loopback is this
            // suite's ".onion".
            "allow_plain": true,
        })
    }

    fn connect(&mut self) {
        let settings = self.settings();
        self.backend
            .configure(&AccountConfig { acc: "me@example.test".into(), role: Role::Client, settings })
            .unwrap();
        self.backend.connect().unwrap();
    }

    fn next(&mut self) -> Option<Inbound> {
        let deadline = Instant::now() + T;
        loop {
            if let Some(ev) = self.backend.poll() {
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

    fn next_matching(&mut self, mut pred: impl FnMut(&Inbound) -> bool) -> Option<Inbound> {
        loop {
            let ev = self.next()?;
            if pred(&ev) {
                return Some(ev);
            }
        }
    }

    fn expect_state(&mut self, want: &str) {
        match self.next_matching(|e| matches!(e, Inbound::State(_))) {
            Some(Inbound::State(s)) => assert_eq!(s, want),
            other => panic!("expected State({want}), got {other:?}"),
        }
    }

    fn expect_ready(&mut self) -> (Option<String>, bool, Vec<String>) {
        match self.next_matching(|e| matches!(e, Inbound::Ready { .. } | Inbound::AuthError { .. } | Inbound::ConnError { .. })) {
            Some(Inbound::Ready { jid, resumed, features, .. }) => (jid, resumed, features),
            other => panic!("expected Ready, got {other:?}"),
        }
    }
}

fn message(id: &str) -> Value {
    json!({"tag": "message", "ns": "", "attrs": [["to", "you@example.test"], ["type", "chat"], ["id", id]],
           "body": "", "tail": "",
           "children": [{"tag": "body", "ns": "", "attrs": [], "body": id, "tail": "", "children": []}]})
}

#[test]
fn negotiates_sends_a_tree_and_names_the_ack_by_its_op() {
    let mut h = Harness::new(PeerConfig::default());
    h.connect();
    h.expect_state("connecting");
    h.expect_state("authenticating");
    h.expect_state("binding");
    h.expect_state("connected");
    let (jid, resumed, features) = h.expect_ready();
    assert_eq!(jid.as_deref(), Some("me@example.test/desk"));
    assert!(!resumed);
    assert!(features.iter().any(|f| f == "urn:xmpp:sm:3"), "{features:?}");
    let st = h.backend.status();
    assert_eq!(st.state, "connected");
    assert!(st.ready);
    assert_eq!(st.detail["sm_enabled"], json!(true));
    let caps = h.backend.capabilities();
    assert_eq!(caps.protocol, "xmpp");
    assert!(caps.stanzas && caps.resume && caps.suspend);
    assert!(caps.features.iter().any(|f| f == "urn:xmpp:sm:3"));

    let op = h.backend.submit(Outbound::Stanza(message("one"))).unwrap();
    let got = h.peer.expect_stanza(T).expect("the peer receives the tree as a stanza");
    assert_eq!(got.attr("id"), Some("one"));
    assert_eq!(got.ns(), "jabber:client", "an empty ns inherits jabber:client");
    match h.next_matching(|e| matches!(e, Inbound::Acked { .. })) {
        Some(Inbound::Acked { ops, stanzas }) => {
            assert_eq!(ops, vec![op], "the ack names the op that sent it");
            assert_eq!(stanzas.len(), 1);
            assert_eq!(stanzas[0]["tag"], json!("message"));
        }
        other => panic!("{other:?}"),
    }

    // Inbound: a tree with its h; handled then durable acks it to the peer.
    h.peer.send("<message xmlns='jabber:client' from='you@example.test/p' type='chat' id='in1'><body>hi</body></message>");
    let (hn, node) = match h.next_matching(|e| matches!(e, Inbound::Stanza { .. })) {
        Some(Inbound::Stanza { h, node }) => (h, node),
        other => panic!("{other:?}"),
    };
    assert_eq!(hn, 1);
    assert_eq!(node["tag"], json!("message"));
    assert_eq!(node["ns"], json!("jabber:client"));
    assert_eq!(node["children"][0]["body"], json!("hi"));
    h.backend.handled(hn);
    h.peer.cmd(PeerCmd::RequestAck);
    match h.peer.wait_for(T, |e| matches!(e, PeerEvent::Ack(_))) {
        Some(PeerEvent::Ack(n)) => assert_eq!(n, 0, "handled is not durable"),
        other => panic!("{other:?}"),
    }
    h.backend.durable();
    match h.peer.wait_for(T, |e| matches!(e, PeerEvent::Ack(_))) {
        Some(PeerEvent::Ack(n)) => assert_eq!(n, 1),
        other => panic!("{other:?}"),
    }
}

/// Until the runner's queue of stanzas the server has not acknowledged is
/// empty again.
fn wait_all_acked(h: &Harness) {
    let deadline = Instant::now() + T;
    while h.backend.status().detail["unacked"] != json!(0) {
        assert!(Instant::now() < deadline, "unacknowledged: {}", h.backend.status().detail);
        std::thread::sleep(Duration::from_millis(10));
    }
}

/// The backend remembers at most 5,000 sent stanzas to name their acks by,
/// the runner's own bound: one more and the oldest is forgotten, and its ack,
/// when the host polls it, carries the stanza without an op.
#[test]
fn past_the_tracking_bound_the_oldest_ack_names_no_op() {
    const BOUND: usize = 5000;
    let mut h = Harness::new(PeerConfig::default());
    h.connect();
    h.expect_ready();
    // Nothing is polled until the end, so the backend holds every op while
    // the runner's own queue drains in two halves, never past its bound.
    let mut ops = Vec::with_capacity(BOUND + 1);
    for half in [0..BOUND / 2, BOUND / 2..BOUND + 1] {
        for i in half {
            ops.push(h.backend.submit(Outbound::Stanza(message(&format!("m{i}")))).unwrap());
        }
        wait_all_acked(&h);
    }
    let dbg = format!("{:?}", h.backend);
    assert!(dbg.contains(&format!("tracked: {BOUND}")), "{dbg}");
    let (mut named, mut stanzas) = (Vec::new(), Vec::new());
    while stanzas.len() < BOUND + 1 {
        match h.next_matching(|e| matches!(e, Inbound::Acked { .. })) {
            Some(Inbound::Acked { ops, stanzas: s }) => {
                named.extend(ops);
                stanzas.extend(s);
            }
            other => panic!("{other:?}"),
        }
    }
    assert_eq!(stanzas.len(), BOUND + 1);
    assert_eq!(stanzas[0]["children"][0]["body"], "m0", "the forgotten one is acked all the same");
    assert_eq!(named, ops[1..], "but without its op");
    assert!(format!("{:?}", h.backend).contains("tracked: 0"));
}

#[test]
fn refuses_what_is_not_a_stanza() {
    let mut h = Harness::new(PeerConfig::default());
    match h.backend.submit(Outbound::Stanza(json!({"ns": "x"}))) {
        Err(BackendError::Arg(m)) => assert!(m.contains("tag"), "{m}"),
        other => panic!("{other:?}"),
    }
    let bad = AccountConfig { acc: "a".into(), role: Role::Client, settings: json!({"endpoint": 5}) };
    match h.backend.configure(&bad) {
        Err(BackendError::Arg(m)) => assert!(m.starts_with("json: "), "{m}"),
        other => panic!("{other:?}"),
    }
    // Nothing configured: nothing to dial.
    assert!(matches!(h.backend.connect(), Err(BackendError::Closed(_))));
    // Queued before connect, sent once ready.
    let op = h.backend.submit(Outbound::Stanza(message("early"))).unwrap();
    assert!(op > 0);
    h.connect();
    h.expect_ready();
    assert_eq!(h.peer.expect_stanza(T).and_then(|s| s.attr("id").map(str::to_owned)).as_deref(), Some("early"));
}

#[test]
fn the_network_facts_reach_the_runner() {
    let mut h = Harness::new(PeerConfig {
        extra_post_auth_features: vec!["<csi xmlns='urn:xmpp:csi:0'/>".into()],
        ..PeerConfig::default()
    });
    // Told offline before anything: remembered, nothing done.
    assert!(!h.backend.network(NetworkEvent::Online(false)));
    assert!(h.backend.network(NetworkEvent::Active(false)));
    assert!(!h.backend.network(NetworkEvent::Online(true)));
    h.connect();
    h.expect_ready();
    // The remembered inactivity is said on the ready stream.
    assert!(
        h.peer
            .wait_for(T, |e| matches!(e, PeerEvent::Stanza(el) if el.is("inactive", "urn:xmpp:csi:0")))
            .is_some()
    );
    // A connected session told the network changed is probed and kept.
    assert!(h.backend.network(NetworkEvent::Changed));
    assert!(h.peer.wait_for(T, |e| matches!(e, PeerEvent::AckRequested(_))).is_some());
    assert_eq!(h.backend.status().state, "connected");
    // Suspend keeps the session; close ends it.
    assert!(h.backend.suspend());
    h.expect_state("suspended");
    h.backend.close();
    h.expect_state("disconnected");
    assert!(!h.backend.suspend());
}

#[test]
fn a_component_role_makes_a_component_by_default() {
    let cfg = tacky_core::xmpp::config_from_value(&json!({"domain": "gw.example.test"}), Role::Component).unwrap();
    assert_eq!(cfg.mode, tacky_xmpp::stream::Mode::Component);
    let cfg = tacky_core::xmpp::config_from_value(&json!({"domain": "a.test"}), Role::Client).unwrap();
    assert_eq!(cfg.mode, tacky_xmpp::stream::Mode::Client);
    let cfg = tacky_core::xmpp::config_from_value(&json!({"domain": "a.test", "mode": "client"}), Role::Component).unwrap();
    assert_eq!(cfg.mode, tacky_xmpp::stream::Mode::Client, "a named mode wins");
    let cfg = tacky_core::xmpp::config_from_value(&json!({"domain": "a.test", "mode": "bare", "connect_timeout_ms": 2500}), Role::Client)
        .unwrap();
    assert_eq!(cfg.mode, tacky_xmpp::stream::Mode::Bare);
    assert_eq!(cfg.connect_timeout, std::time::Duration::from_millis(2500));
    let e = tacky_core::xmpp::config_from_slice(b"{", Role::Client).unwrap_err();
    assert!(e.starts_with("json: "), "{e}");
}

#[test]
fn every_knob_of_the_settings_reaches_the_runners_config() {
    let cfg = tacky_core::xmpp::config_from_value(
        &json!({
            "domain": "a.test",
            "endpoint": {"kind": "websocket", "url": "wss://a.test/xmpp-websocket"},
            "ack_timeout_ms": 61_000, "probe_grace_ms": 1_500, "resume_timeout_ms": 4_000, "ping_interval_ms": 0,
            "fast_token": "tok", "fast_token_mechanism": "HT-SHA-256-NONE", "fast_token_count": 3,
            "fast_token_expiry": "2026-12-01T00:00:00Z",
            "fast_request_mechanism": "HT-SHA-256-NONE",
        }),
        Role::Client,
    )
    .unwrap();
    assert!(matches!(&cfg.endpoint, tacky_xmpp::api::Endpoint::WebSocket { url } if url == "wss://a.test/xmpp-websocket"));
    assert_eq!(cfg.ack_timeout, Duration::from_millis(61_000));
    assert_eq!(cfg.probe_grace, Duration::from_millis(1_500));
    assert_eq!(cfg.resume_timeout, Duration::from_millis(4_000));
    assert_eq!(cfg.ping_interval, Duration::ZERO, "zero disables the keepalive");
    let token = cfg.creds.fast_token.as_ref().expect("a token and its mechanism make a FAST token");
    assert_eq!((token.count, token.expiry.as_deref()), (Some(3), Some("2026-12-01T00:00:00Z")));
    assert_eq!(cfg.fast_request_mechanism.as_deref(), Some("HT-SHA-256-NONE"));
    // Empty strings are absent, not values.
    let cfg = tacky_core::xmpp::config_from_value(
        &json!({"domain": "a.test", "fast_token": "tok", "fast_token_mechanism": "HT-SHA-256-NONE",
                "fast_token_expiry": "", "fast_request_mechanism": ""}),
        Role::Client,
    )
    .unwrap();
    assert_eq!(cfg.creds.fast_token.as_ref().unwrap().expiry, None);
    assert_eq!(cfg.fast_request_mechanism, None);
    // Extra roots that are not PEM certificates are refused by name.
    let e = tacky_core::xmpp::config_from_value(&json!({"domain": "a.test", "tls_extra_roots_pem": "not a certificate"}), Role::Client)
        .unwrap_err();
    assert!(e.starts_with("tls_extra_roots_pem: "), "{e}");
}

#[test]
fn a_dropped_connection_with_retries_left_is_a_conn_error_with_its_wait() {
    let mut h = Harness::new(PeerConfig::default());
    h.connect();
    h.expect_ready();
    h.peer.cmd(PeerCmd::Drop(0));
    match h.next_matching(|e| matches!(e, Inbound::ConnError { .. } | Inbound::Disconnected { .. })) {
        Some(Inbound::ConnError { reason, retry_in_ms, .. }) => {
            assert!(reason.contains("closed"), "{reason}");
            assert!(retry_in_ms <= 200, "the wait the settings allow: {retry_in_ms}");
        }
        other => panic!("{other:?}"),
    }
    h.expect_state("waiting");
    h.backend.close();
}
