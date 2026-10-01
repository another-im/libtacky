//! The XMPP backend's events beyond the happy path of tests/xmpp.rs: a FAST
//! token refused and a new one issued (over TLS, the only place the runner
//! asks for one), the end of a stream the host did not ask to redial, and
//! the backend's accessors.

use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use tacky_xmpp::fakepeer::{FakePeer, PeerCmd, PeerConfig, PeerIdentity, PeerTransport};
use serde_json::{Value, json};
use tacky_core::{AccountConfig, Backend, Inbound, Role, XmppBackend};

const T: Duration = Duration::from_secs(10);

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

    fn connect(&mut self, settings: Value) {
        self.backend.configure(&AccountConfig { acc: "me".into(), role: Role::Client, settings }).unwrap();
        self.backend.connect().unwrap();
    }

    fn next_matching(&mut self, mut pred: impl FnMut(&Inbound) -> bool) -> Inbound {
        let deadline = Instant::now() + T;
        loop {
            while let Some(ev) = self.backend.poll() {
                if pred(&ev) {
                    return ev;
                }
            }
            let (m, c) = &*self.signal;
            let mut flag = m.lock().unwrap();
            let left = deadline.saturating_duration_since(Instant::now());
            assert!(!left.is_zero(), "timed out");
            if !*flag {
                flag = c.wait_timeout(flag, left).unwrap().0;
            }
            *flag = false;
        }
    }
}

fn base64(bytes: &[u8]) -> String {
    const A: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::new();
    for chunk in bytes.chunks(3) {
        let b = [chunk[0], *chunk.get(1).unwrap_or(&0), *chunk.get(2).unwrap_or(&0)];
        let n = (u32::from(b[0]) << 16) | (u32::from(b[1]) << 8) | u32::from(b[2]);
        for i in 0..4 {
            if i <= chunk.len() {
                out.push(A[((n >> (18 - 6 * i)) & 63) as usize] as char);
            } else {
                out.push('=');
            }
        }
    }
    out
}

/// A self-signed certificate for `localhost`, and its PEM for the settings.
fn identity() -> (PeerIdentity, String) {
    let mut params = rcgen::CertificateParams::new(vec!["localhost".to_string()]).unwrap();
    params.subject_alt_names.push(rcgen::SanType::IpAddress(std::net::IpAddr::from([127, 0, 0, 1])));
    let key = rcgen::KeyPair::generate().unwrap();
    let cert = params.self_signed(&key).unwrap();
    let der = cert.der().to_vec();
    let b64 = base64(&der);
    let mut pem = String::from("-----BEGIN CERTIFICATE-----\n");
    for line in b64.as_bytes().chunks(64) {
        pem.push_str(std::str::from_utf8(line).unwrap());
        pem.push('\n');
    }
    pem.push_str("-----END CERTIFICATE-----\n");
    (PeerIdentity { cert_der: der, key_der: key.serialize_der() }, pem)
}

#[test]
fn the_base64_of_the_pem_is_standard() {
    assert_eq!(base64(b""), "");
    assert_eq!(base64(b"f"), "Zg==");
    assert_eq!(base64(b"fo"), "Zm8=");
    assert_eq!(base64(b"foo"), "Zm9v");
    assert_eq!(base64(b"foobar"), "Zm9vYmFy");
}

#[test]
fn a_refused_fast_token_and_the_new_one_are_events() {
    let (id, pem) = identity();
    let mut h = Harness::new(PeerConfig {
        domain: "localhost".into(),
        transport: PeerTransport::DirectTls,
        tls: Some(id),
        offer_sasl2: true,
        offer_fast: true,
        ..PeerConfig::default()
    });
    let port = h.peer.addr.port();
    h.connect(json!({
        "domain": "localhost",
        "endpoint": {"kind": "directtls", "host": "localhost", "port": port},
        "username": "me", "password": "secret", "resource": "desk",
        "tls_extra_roots_pem": pem,
        "user_agent_id": "0f3c2a4e-7b1d-4c6e-9a2f-1b2c3d4e5f60",
        "device_name": "test bench", "software": "tacky-core tests",
        "fast_token": "never-issued", "fast_token_mechanism": "HT-SHA-256-EXPR",
    }));
    let is_event = |e: &Inbound| matches!(e, Inbound::Event { .. } | Inbound::AuthError { .. } | Inbound::ConnError { .. });
    match h.next_matching(is_event) {
        Inbound::Event { module, name, args } => {
            assert_eq!((module.as_str(), name.as_str()), ("xmpp", "FastTokenUsed"));
            assert_eq!(args, json!({"count": 1}), "the token went out with its first count");
        }
        other => panic!("{other:?}"),
    }
    match h.next_matching(is_event) {
        Inbound::Event { module, name, args } => {
            assert_eq!((module.as_str(), name.as_str()), ("xmpp", "FastTokenRejected"));
            assert_eq!(args, json!({"condition": "not-authorized", "token": "never-issued"}));
        }
        other => panic!("{other:?}"),
    }
    // The password signs in, and a new token is issued for the next time.
    match h.next_matching(|e| matches!(e, Inbound::Ready { .. })) {
        Inbound::Ready { jid, .. } => assert!(jid.unwrap().starts_with("me@localhost/")),
        _ => unreachable!(),
    }
    match h.next_matching(is_event) {
        Inbound::Event { module, name, args } => {
            assert_eq!((module.as_str(), name.as_str()), ("xmpp", "FastToken"));
            assert_eq!(args["mechanism"], "HT-SHA-256-EXPR");
            assert!(!args["token"].as_str().unwrap().is_empty());
            assert!(args.get("expiry").is_some());
        }
        other => panic!("{other:?}"),
    }
}

#[test]
fn a_stream_the_server_ends_without_auto_reconnect_is_disconnected() {
    let mut h = Harness::new(PeerConfig::default());
    let port = h.peer.addr.port();
    h.connect(json!({
        "domain": "example.test",
        "endpoint": {"kind": "starttls", "host": "127.0.0.1", "port": port},
        "username": "me", "password": "secret", "allow_plain": true,
    }));
    h.next_matching(|e| matches!(e, Inbound::Ready { .. }));
    h.peer.cmd(PeerCmd::Close);
    match h.next_matching(|e| matches!(e, Inbound::Disconnected { .. } | Inbound::ConnError { .. })) {
        Inbound::Disconnected { reason, .. } => assert!(!reason.is_empty()),
        other => panic!("{other:?}"),
    }
    assert_eq!(h.next_matching(|e| matches!(e, Inbound::State(_))), Inbound::State("disconnected"));
    assert_eq!(h.backend.runner().status().state, "disconnected");
}

#[test]
fn the_backend_shows_its_runner_and_what_it_tracks() {
    let wake: tacky_core::Wake = Arc::new(|| {});
    let b = XmppBackend::new(wake);
    assert_eq!(b.runner().status().state, "disconnected");
    assert!(b.runner().status().last_error.is_none());
    let dbg = format!("{b:?}");
    assert!(dbg.contains("XmppBackend") && dbg.contains("tracked: 0"), "{dbg}");
}
