//! Certificates that do not verify, through the XMPP backend (CERTPIN): a
//! refusal comes out as the `xmpp` event `CertificateUntrusted` ahead of the
//! failure, and the settings' `tls_overrides` -- a pin of the exact leaf, or
//! an exception until a moment -- let the next dial through. Against the
//! session crate's in-process peer over direct TLS, with a self-signed
//! certificate nothing trusts.

use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use tacky_core::xmpp::config_from_slice;
use tacky_core::{AccountConfig, Backend, Inbound, Role, XmppBackend};
use tacky_xmpp::certtrust::{fingerprint, fingerprint_hex};
use tacky_xmpp::fakepeer::{FakePeer, PeerConfig, PeerIdentity, PeerTransport};

const T: Duration = Duration::from_secs(10);

struct Harness {
    peer: FakePeer,
    backend: XmppBackend,
    signal: Arc<(Mutex<bool>, Condvar)>,
    sha256: String,
    kind: &'static str,
}

impl Harness {
    /// A direct-TLS peer for `localhost` presenting a fresh self-signed
    /// certificate.
    fn new() -> Self {
        Self::over(PeerTransport::DirectTls)
    }

    /// The same over `transport` (direct TLS or STARTTLS).
    fn over(transport: PeerTransport) -> Self {
        let kind = if matches!(transport, PeerTransport::StartTls) { "starttls" } else { "directtls" };
        let mut params = rcgen::CertificateParams::new(vec!["localhost".to_string()]).unwrap();
        params.distinguished_name.push(rcgen::DnType::CommonName, "localhost");
        let key = rcgen::KeyPair::generate().unwrap();
        let cert = params.self_signed(&key).unwrap();
        let der = cert.der().to_vec();
        let sha256 = fingerprint_hex(&fingerprint(&der));
        let peer = FakePeer::spawn(PeerConfig {
            domain: "localhost".into(),
            transport,
            tls: Some(PeerIdentity { cert_der: der, key_der: key.serialize_der() }),
            ..PeerConfig::default()
        });
        let signal = Arc::new((Mutex::new(false), Condvar::new()));
        let s2 = signal.clone();
        let wake = Arc::new(move || {
            let (m, c) = &*s2;
            *m.lock().unwrap() = true;
            c.notify_all();
        });
        Self { peer, backend: XmppBackend::new(wake), signal, sha256, kind }
    }

    fn connect(&mut self, overrides: Value) {
        let settings = json!({
            "domain": "localhost",
            "endpoint": {"kind": self.kind, "host": "localhost", "port": self.peer.addr.port()},
            "username": "me", "password": "secret", "resource": "desk",
            "tls_overrides": overrides,
        });
        self.backend.configure(&AccountConfig { acc: "me".into(), role: Role::Client, settings }).unwrap();
        self.backend.connect().unwrap();
    }

    /// The next event that is a failure, a ready or an `Event`.
    fn next_outcome(&mut self) -> Inbound {
        let deadline = Instant::now() + T;
        loop {
            while let Some(ev) = self.backend.poll() {
                if matches!(
                    ev,
                    Inbound::Event { .. } | Inbound::Ready { .. } | Inbound::ConnError { .. } | Inbound::Disconnected { .. }
                ) {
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

    /// The `CertificateUntrusted` args, asserting the failure follows.
    fn expect_untrusted(&mut self) -> Value {
        let args = match self.next_outcome() {
            Inbound::Event { module, name, args } => {
                assert_eq!((module.as_str(), name.as_str()), ("xmpp", "CertificateUntrusted"));
                args
            }
            other => panic!("expected CertificateUntrusted, got {other:?}"),
        };
        match self.next_outcome() {
            Inbound::ConnError { reason, .. } | Inbound::Disconnected { reason, .. } => {
                assert!(reason.contains("certificate"), "{reason}");
            }
            other => panic!("expected the failure behind the report, got {other:?}"),
        }
        args
    }

    fn expect_ready(&mut self) {
        match self.next_outcome() {
            Inbound::Ready { .. } => {}
            other => panic!("expected ready, got {other:?}"),
        }
    }
}

fn now() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs()
}

#[test]
fn a_self_signed_server_is_refused_and_the_refusal_is_reported_before_the_failure() {
    let mut h = Harness::new();
    h.connect(json!([]));
    let r = h.expect_untrusted();
    assert_eq!(r["host"], "localhost");
    assert_eq!(r["reason"], "self_signed");
    assert_eq!(r["sha256"], h.sha256.as_str());
    assert_eq!(r["subject"], "CN=localhost");
    assert_eq!(r["issuer"], "CN=localhost");
    assert!(r["not_before"].as_i64().unwrap() < r["not_after"].as_i64().unwrap());
    assert!(!r["detail"].as_str().unwrap().is_empty());
}

#[test]
fn the_pin_of_the_presented_certificate_lets_the_next_dial_through() {
    let mut h = Harness::new();
    let pin = json!([{"host": "localhost", "sha256": h.sha256.to_lowercase().replace(':', "")}]);
    h.connect(pin);
    h.expect_ready();
}

#[test]
fn a_pin_of_another_certificate_is_refused_and_reported_again() {
    let mut h = Harness::new();
    h.connect(json!([{"host": "localhost", "sha256": "00".repeat(32)}]));
    let r = h.expect_untrusted();
    assert_eq!(r["sha256"], h.sha256.as_str());
}

#[test]
fn over_starttls_the_upgrade_is_refused_the_same_way_and_the_pin_lets_it_through() {
    let mut h = Harness::over(PeerTransport::StartTls);
    h.connect(json!([]));
    assert_eq!(h.expect_untrusted()["reason"], "self_signed");
    let mut h = Harness::over(PeerTransport::StartTls);
    let pin = json!([{"host": "localhost", "sha256": h.sha256.clone()}]);
    h.connect(pin);
    h.expect_ready();
}

#[test]
fn an_exception_lets_the_dial_through_until_it_ends() {
    let mut h = Harness::new();
    h.connect(json!([{"host": "localhost", "ignore_until": now() + 7 * 86_400}]));
    h.expect_ready();
    let mut h = Harness::new();
    h.connect(json!([{"host": "localhost", "ignore_until": now() - 1}]));
    assert_eq!(h.expect_untrusted()["reason"], "self_signed");
}

#[test]
fn an_override_that_names_no_host_or_a_bad_fingerprint_is_refused_in_the_settings() {
    let with = |o: Value| config_from_slice(json!({"domain": "d", "tls_overrides": o}).to_string().as_bytes(), Role::Client);
    assert!(with(json!([{"host": "d", "sha256": "AB:CD"}])).unwrap_err().contains("not a SHA-256 fingerprint"));
    assert!(with(json!([{"host": "", "ignore_until": 5}])).unwrap_err().contains("names no host"));
    let cfg = with(json!([{"host": "d", "sha256": "ab".repeat(32), "ignore_until": 9}])).unwrap();
    assert_eq!(cfg.tls_trust.overrides.len(), 1);
    assert_eq!(cfg.tls_trust.overrides[0].sha256, Some([0xab; 32]));
    assert_eq!(cfg.tls_trust.overrides[0].ignore_until, Some(9));
    assert!(with(json!([])).unwrap().tls_trust.overrides.is_empty());
}
