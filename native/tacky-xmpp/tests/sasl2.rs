//! SASL2, Bind 2 and FAST through the runner, against the in-process peer.
//!
//! The peer offers what ejabberd 26 offers a header that names its account,
//! and verifies for real: SCRAM's proof, the HT token's HMAC under the
//! connection's own channel binding, the resume id, and SCRAM-SHA-256-PLUS's
//! `c=` against its own exporter. Encrypted throughout, since a FAST token
//! is only asked for on an encrypted stream and the exporter-bound variant
//! (`HT-SHA-256-EXPR`) needs a TLS connection on both sides to compute the
//! binding from; the one plain-TCP test is the one about refusing to use an
//! unbound token in the clear. The binding tests run twice, over TLS from
//! the first byte and over STARTTLS: the two reach the exporter by
//! different routes in the runner (the upgrade wraps a socket whose
//! handshake has not run yet), and a port-5222 stream that ended up with
//! plain SCRAM and an unbound token was exactly the bug the STARTTLS
//! variants stand against.

use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use tacky_xmpp::auth::{Credentials, FastToken};
use tacky_xmpp::fakepeer::{
    FakePeer, PeerCmd, PeerConfig, PeerEvent, PeerIdentity, PeerTransport,
};
use tacky_xmpp::runner::{Config, Event, Runner};
use tacky_xmpp::transport::{Endpoint, TlsTrust};
use minidom::Element;

const T: Duration = Duration::from_secs(10);
const UA: &str = "0f3c2a4e-7b1d-4c6e-9a2f-1b2c3d4e5f60";

/// A self-signed certificate for `localhost`; see tests/tls.rs for why it is
/// generated rather than checked in.
fn identity() -> PeerIdentity {
    let mut params = rcgen::CertificateParams::new(vec!["localhost".to_string()])
        .expect("certificate parameters");
    params
        .subject_alt_names
        .push(rcgen::SanType::IpAddress(std::net::IpAddr::from([127, 0, 0, 1])));
    let key = rcgen::KeyPair::generate().expect("key pair");
    let cert = params.self_signed(&key).expect("self-signed certificate");
    PeerIdentity {
        cert_der: cert.der().to_vec(),
        key_der: key.serialize_der(),
    }
}

struct Harness {
    peer: FakePeer,
    runner: Runner,
    signal: Arc<(Mutex<bool>, Condvar)>,
    id: PeerIdentity,
}

impl Harness {
    /// A TLS-from-the-first-byte peer with SASL2 + Bind 2 + FAST on, plus
    /// whatever `tweak` sets.
    fn tls(tweak: impl FnOnce(&mut PeerConfig)) -> Self {
        Self::encrypted(PeerTransport::DirectTls, tweak)
    }

    /// The same peer reached over plain TCP with `<starttls/>`: port 5222.
    fn starttls(tweak: impl FnOnce(&mut PeerConfig)) -> Self {
        Self::encrypted(PeerTransport::StartTls, tweak)
    }

    fn encrypted(transport: PeerTransport, tweak: impl FnOnce(&mut PeerConfig)) -> Self {
        let id = identity();
        let mut cfg = PeerConfig {
            domain: "localhost".into(),
            transport,
            tls: Some(id.clone()),
            offer_sasl2: true,
            offer_fast: true,
            ..PeerConfig::default()
        };
        tweak(&mut cfg);
        Self::with(cfg, id)
    }

    fn with(cfg: PeerConfig, id: PeerIdentity) -> Self {
        let peer = FakePeer::spawn(cfg);
        let signal = Arc::new((Mutex::new(false), Condvar::new()));
        let s2 = signal.clone();
        let notify = Arc::new(move || {
            let (m, c) = &*s2;
            *m.lock().unwrap() = true;
            c.notify_all();
        });
        Self {
            peer,
            runner: Runner::new(notify),
            signal,
            id,
        }
    }

    fn config(&self, creds: Credentials) -> Config {
        let endpoint = match self.peer.transport {
            PeerTransport::Tcp => Endpoint::StartTls {
                host: "127.0.0.1".into(),
                port: self.peer.addr.port(),
            },
            PeerTransport::StartTls => Endpoint::StartTls {
                host: "localhost".into(),
                port: self.peer.addr.port(),
            },
            PeerTransport::WebSocket { .. } => Endpoint::WebSocket { url: self.peer.ws_url() },
            _ => Endpoint::DirectTls {
                host: "localhost".into(),
                port: self.peer.addr.port(),
            },
        };
        let mut cfg = Config::new("localhost", endpoint, creds);
        cfg.resource = Some("desk".into());
        cfg.tls_trust = TlsTrust {
            extra_roots: vec![self.id.cert_der.clone()],
            ..Default::default()
        };
        cfg.user_agent_id = Some(UA.into());
        cfg.device_name = Some("test bench".into());
        cfg.allow_plain = self.peer.transport == PeerTransport::Tcp;
        cfg
    }

    fn connect(&self, creds: Credentials) {
        self.runner.configure(self.config(creds));
        self.runner.connect().unwrap();
    }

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

    /// Ready, with its JID, whether it resumed, and what Bind 2 enabled.
    fn expect_ready(&self) -> (Option<String>, bool, Vec<String>) {
        match self.next_matching(|e| matches!(e, Event::Ready { .. }) || Self::terminal(e)) {
            Some(Event::Ready { jid, resumed, inline, .. }) => (jid.map(|j| j.to_string()), resumed, inline),
            other => panic!("expected Ready, got {other:?}"),
        }
    }

    fn expect_token(&self) -> (String, Option<String>, String) {
        match self.next_matching(|e| matches!(e, Event::FastTokenIssued { .. }) || Self::terminal(e)) {
            Some(Event::FastTokenIssued { token, expiry, mechanism }) => (token, expiry, mechanism),
            other => panic!("expected FastTokenIssued, got {other:?}"),
        }
    }

    fn peer_sasl2(&self) -> PeerEvent {
        self.peer
            .wait_for(T, |e| matches!(e, PeerEvent::Sasl2 { .. }))
            .expect("the peer saw <authenticate/>")
    }

    fn peer_header_from(&self) -> Option<String> {
        match self.peer.wait_for(T, |e| matches!(e, PeerEvent::Header { .. })) {
            Some(PeerEvent::Header { from }) => from,
            other => panic!("expected the peer to see a header, got {other:?}"),
        }
    }
}

fn message(body: &str) -> Element {
    format!(
        "<message xmlns='jabber:client' to='you@localhost' type='chat' id='{body}'>\
         <body>{body}</body></message>"
    )
    .parse()
    .unwrap()
}

fn both_ways(h: &Harness) {
    h.runner.send(message("out"));
    let got = h.peer.expect_stanza(T).expect("peer receives");
    assert_eq!(got.attr("id"), Some("out"));
    h.peer.send("<message from='you@localhost/r' to='me@localhost/peer-res' type='chat' id='in'><body>in</body></message>");
    match h.next_matching(|e| matches!(e, Event::Stanza { .. }) || Harness::terminal(e)) {
        Some(Event::Stanza { stanza, .. }) => assert_eq!(stanza.attr("id"), Some("in")),
        other => panic!("{other:?}"),
    }
}

#[test]
fn a_password_login_binds_inline_and_receives_an_exporter_bound_token() {
    let h = Harness::tls(|_| {});
    h.connect(Credentials::new("me", "secret"));
    password_login_binds_and_receives_an_exporter_bound_token(&h);
}

/// Port 5222. The upgrade wraps a socket whose handshake has not run, so
/// the exporter is not there to ask for at that moment; the runner used to
/// ask anyway, got `Unsupported`, chose plain SCRAM and stored a `-NONE`
/// token -- every SRV target and the fallback endpoint ran that way.
#[test]
fn a_password_login_over_starttls_binds_the_same_way() {
    let h = Harness::starttls(|_| {});
    h.connect(Credentials::new("me", "secret"));
    assert!(
        h.peer.wait_for(T, |e| matches!(e, PeerEvent::TlsEstablished)).is_some(),
        "the peer should have completed the STARTTLS handshake"
    );
    password_login_binds_and_receives_an_exporter_bound_token(&h);
}

/// From the header after the (possible) upgrade on: what the peer saw in
/// `<authenticate/>`, what the runner reported, and stanzas both ways.
fn password_login_binds_and_receives_an_exporter_bound_token(h: &Harness) {
    assert_eq!(h.peer_header_from().as_deref(), Some("me@localhost"));
    match h.peer_sasl2() {
        PeerEvent::Sasl2 {
            mechanism,
            user_agent_id,
            bind,
            sm_inline,
            carbons_inline,
            resume,
            fast,
            request_token,
            ..
        } => {
            // The stream is TLS and the peer offers `-PLUS`: anything else
            // here is a downgrade, and the peer checks the `c=` against its
            // own exporter, so reaching Ready below proves the binding.
            assert_eq!(mechanism, "SCRAM-SHA-256-PLUS");
            assert_eq!(user_agent_id.as_deref(), Some(UA));
            assert!(bind && sm_inline && carbons_inline, "bind with SM and carbons inside");
            assert!(resume.is_none() && !fast);
            // The exporter is there, so the token asked for is bound to this very
            // connection (-EXPR), which needs no certificate file to agree.
            assert_eq!(request_token.as_deref(), Some("HT-SHA-256-EXPR"));
        }
        other => panic!("{other:?}"),
    }

    let (jid, resumed, inline) = h.expect_ready();
    assert_eq!(jid.as_deref(), Some("me@localhost/peer-res"), "the resource is the server's under Bind 2");
    assert!(!resumed);
    assert_eq!(inline, vec!["urn:xmpp:sm:3".to_owned(), "urn:xmpp:carbons:2".to_owned()]);
    let st = h.runner.status();
    assert!(st.sm_enabled && st.encrypted && st.resumable, "{st:?}");
    // The connection-info view of the same: SASL2 with Bind 2, FAST on
    // offer, SCRAM bound to the exporter.
    let l = &st.link;
    assert_eq!((l.sasl_mechanism.as_str(), l.channel_binding), ("SCRAM-SHA-256-PLUS", "tls-exporter"), "{l:?}");
    assert!(l.sasl2 && l.bind2 && l.fast && !l.resumed, "{l:?}");

    let (token, expiry, mechanism) = h.expect_token();
    assert_eq!(mechanism, "HT-SHA-256-EXPR");
    assert!(expiry.is_some());
    match h.peer.wait_for(T, |e| matches!(e, PeerEvent::TokenIssued(_))) {
        Some(PeerEvent::TokenIssued(t)) => assert_eq!(t, token),
        other => panic!("{other:?}"),
    }
    match h.peer.wait_for(T, |e| matches!(e, PeerEvent::Ready { .. })) {
        Some(PeerEvent::Ready { resumed: false }) => {}
        other => panic!("{other:?}"),
    }
    both_ways(h);
}

/// The device that shows a QR code asks for the token the other device
/// will present: `-NONE`, though this stream could bind stronger, and it
/// does so under a user-agent id that is the other device's, not its own.
#[test]
fn a_token_for_another_device_is_requested_unbound_under_its_user_agent_id() {
    let h = Harness::tls(|_| {});
    let mut cfg = h.config(Credentials::new("me", "secret"));
    cfg.user_agent_id = Some("7d1b2c3e-4f50-4a6b-8c9d-0e1f2a3b4c5d".into());
    cfg.fast_request_mechanism = Some("HT-SHA-256-NONE".into());
    h.runner.configure(cfg);
    h.runner.connect().unwrap();

    match h.peer_sasl2() {
        PeerEvent::Sasl2 { user_agent_id, request_token, .. } => {
            assert_eq!(user_agent_id.as_deref(), Some("7d1b2c3e-4f50-4a6b-8c9d-0e1f2a3b4c5d"));
            assert_eq!(request_token.as_deref(), Some("HT-SHA-256-NONE"), "the exporter was there and not asked for");
        }
        other => panic!("{other:?}"),
    }
    h.expect_ready();
    let (token, _, mechanism) = h.expect_token();
    assert_eq!(mechanism, "HT-SHA-256-NONE");

    // And it works from a second harness that never saw this connection's
    // binding: what the scanning device does with it.
    let h2 = Harness::tls(|c| c.fast_tokens = vec![token.clone()]);
    let mut creds = Credentials::new("me", "");
    creds.fast_token = Some(FastToken::new(token, "HT-SHA-256-NONE"));
    let mut cfg = h2.config(creds);
    cfg.user_agent_id = Some("7d1b2c3e-4f50-4a6b-8c9d-0e1f2a3b4c5d".into());
    h2.runner.configure(cfg);
    h2.runner.connect().unwrap();
    match h2.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, fast, .. } => {
            assert_eq!(mechanism, "HT-SHA-256-NONE");
            assert!(fast);
        }
        other => panic!("{other:?}"),
    }
    let (jid, resumed, _) = h2.expect_ready();
    assert_eq!(jid.as_deref(), Some("me@localhost/peer-res"));
    assert!(!resumed);
}

#[test]
fn a_token_signs_in_bound_to_the_tls_exporter() {
    token_signs_in_bound_to_the_tls_exporter(&Harness::tls(|c| c.fast_tokens = vec!["pre-issued".into()]));
}

/// The QR-provisioned device -- an `-EXPR` token and no password -- on port
/// 5222. Without the binding the stream could not present the token at all
/// and the login failed outright.
#[test]
fn a_token_signs_in_bound_to_the_tls_exporter_over_starttls() {
    token_signs_in_bound_to_the_tls_exporter(&Harness::starttls(|c| c.fast_tokens = vec!["pre-issued".into()]));
}

fn token_signs_in_bound_to_the_tls_exporter(h: &Harness) {
    h.connect(Credentials {
        username: "me".into(),
        password: String::new(),
        fast_token: Some(FastToken::new("pre-issued", "HT-SHA-256-EXPR")),
        oauth_token: None,
    });
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, fast, request_token, bind, .. } => {
            assert_eq!(mechanism, "HT-SHA-256-EXPR");
            assert!(fast && bind);
            assert!(request_token.is_none(), "a token login does not ask for another");
        }
        other => panic!("{other:?}"),
    }
    let (jid, resumed, _) = h.expect_ready();
    assert_eq!(jid.as_deref(), Some("me@localhost/peer-res"));
    assert!(!resumed);
    let l = h.runner.status().link;
    assert_eq!((l.sasl_mechanism.as_str(), l.channel_binding), ("HT-SHA-256-EXPR", "tls-exporter"), "{l:?}");
    assert!(l.sasl2 && l.fast, "{l:?}");
    both_ways(h);
}

/// A device that got its token over TLS from the first byte and next
/// connects over STARTTLS -- another SRV target, or the fallback after a
/// lookup timeout. The token is bound to whichever connection presents it,
/// so it must sign in there too; what happened instead was a silent
/// password login that overwrote the token with an unbound one.
#[test]
fn a_token_issued_over_direct_tls_signs_in_bound_over_starttls() {
    let h = Harness::tls(|_| {});
    h.connect(Credentials::new("me", "secret"));
    let _ = h.peer_sasl2();
    h.expect_ready();
    let (token, _, mechanism) = h.expect_token();
    assert_eq!(mechanism, "HT-SHA-256-EXPR");

    let h2 = Harness::starttls(|c| c.fast_tokens = vec![token.clone()]);
    h2.connect(Credentials {
        username: "me".into(),
        password: "secret".into(),
        fast_token: Some(FastToken::new(token, mechanism)),
        oauth_token: None,
    });
    match h2.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, fast, request_token, .. } => {
            assert_eq!(mechanism, "HT-SHA-256-EXPR", "the token, not the password");
            assert!(fast);
            assert!(request_token.is_none(), "and no replacement is asked for");
        }
        other => panic!("{other:?}"),
    }
    let (jid, resumed, _) = h2.expect_ready();
    assert_eq!(jid.as_deref(), Some("me@localhost/peer-res"));
    assert!(!resumed);
    assert!(h2.runner.status().encrypted);
    both_ways(&h2);
}

#[test]
fn a_refused_token_falls_back_to_the_password_and_gets_a_new_one() {
    let h = Harness::tls(|_| {});
    h.connect(Credentials {
        username: "me".into(),
        password: "secret".into(),
        fast_token: Some(FastToken::new("never-issued", "HT-SHA-256-EXPR")),
        oauth_token: None,
    });
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, .. } => assert_eq!(mechanism, "HT-SHA-256-EXPR"),
        other => panic!("{other:?}"),
    }
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, request_token, fast, .. } => {
            assert_eq!(mechanism, "SCRAM-SHA-256-PLUS");
            assert!(!fast);
            assert_eq!(request_token.as_deref(), Some("HT-SHA-256-EXPR"));
        }
        other => panic!("{other:?}"),
    }
    match h.next_matching(|e| matches!(e, Event::FastTokenRejected { .. }) || Harness::terminal(e)) {
        Some(Event::FastTokenRejected { condition, token }) => {
            assert_eq!(condition.as_deref(), Some("not-authorized"));
            assert_eq!(token.as_deref(), Some("never-issued"), "the host learns which token died");
        }
        other => panic!("{other:?}"),
    }
    let (jid, _, _) = h.expect_ready();
    assert_eq!(jid.as_deref(), Some("me@localhost/peer-res"));
    let (_, _, mechanism) = h.expect_token();
    assert_eq!(mechanism, "HT-SHA-256-EXPR");
    assert!(h.runner.status().last_error.is_none());
}

/// A device whose only credential is the token: refused as dead, it is
/// the end of the attempt, and the auth error says the device needs
/// linking again -- but the token is kept, by the session and (no
/// rejection being said) by the host, so a server that refused it by
/// mistake does not lock the device out for good.
#[test]
fn a_refused_token_without_a_password_is_an_auth_error_that_asks_for_a_relink_and_keeps_it() {
    let h = Harness::tls(|_| {});
    h.connect(Credentials {
        username: "me".into(),
        password: String::new(),
        fast_token: Some(FastToken::new("never-issued", "HT-SHA-256-EXPR")),
        oauth_token: None,
    });
    match h.next_matching(|e| matches!(e, Event::FastTokenRejected { .. }) || Harness::terminal(e)) {
        Some(Event::AuthError { condition, relink, .. }) => {
            assert_eq!(condition.as_deref(), Some("not-authorized"));
            assert!(relink, "the only credential died: link the device again");
        }
        other => panic!("{other:?}"),
    }
    assert_eq!(h.runner.status().state, "disconnected");
    assert_eq!(
        h.runner.config().unwrap().creds.fast_token.map(|t| t.token).as_deref(),
        Some("never-issued"),
        "the token is kept"
    );
}

/// A refusal that says nothing against the token -- the server having a
/// moment -- keeps it, says no rejection, and is an auth error without
/// `relink`: the next connect presents the same token.
#[test]
fn a_temporary_refusal_keeps_the_token_and_asks_for_no_relink() {
    let h = Harness::tls(|c| {
        c.fast_tokens = vec!["good".into()];
        c.refuse_tokens_with = Some("temporary-auth-failure".into());
    });
    h.connect(Credentials {
        username: "me".into(),
        password: String::new(),
        fast_token: Some(FastToken::new("good", "HT-SHA-256-EXPR")),
        oauth_token: None,
    });
    match h.next_matching(|e| matches!(e, Event::FastTokenRejected { .. }) || Harness::terminal(e)) {
        Some(Event::AuthError { condition, relink, .. }) => {
            assert_eq!(condition.as_deref(), Some("temporary-auth-failure"));
            assert!(!relink);
        }
        other => panic!("{other:?}"),
    }
    assert_eq!(h.runner.config().unwrap().creds.fast_token.map(|t| t.token).as_deref(), Some("good"));
    // With a password beside it the same: the token is not the problem,
    // and the password is not tried behind it.
    let h = Harness::tls(|c| {
        c.fast_tokens = vec!["good".into()];
        c.refuse_tokens_with = Some("temporary-auth-failure".into());
    });
    let mut creds = Credentials::new("me", "secret");
    creds.fast_token = Some(FastToken::new("good", "HT-SHA-256-EXPR"));
    h.connect(creds);
    match h.next_matching(|e| matches!(e, Event::FastTokenRejected { .. }) || Harness::terminal(e)) {
        Some(Event::AuthError { condition, relink, .. }) => {
            assert_eq!(condition.as_deref(), Some("temporary-auth-failure"));
            assert!(!relink);
        }
        other => panic!("{other:?}"),
    }
    assert_eq!(h.runner.config().unwrap().creds.fast_token.map(|t| t.token).as_deref(), Some("good"));
}

#[test]
fn a_dropped_session_resumes_inside_the_next_authenticate() {
    let h = Harness::tls(|c| c.answer_r = false);
    h.connect(Credentials::new("me", "secret"));
    let _ = h.peer_sasl2();
    h.expect_ready();
    h.runner.send(message("m1"));
    h.runner.send(message("m2"));
    for _ in 0..2 {
        h.peer.expect_stanza(T).expect("peer receives");
    }

    // The peer handled both but "loses" one and the connection dies.
    h.peer.cmd(PeerCmd::Drop(1));
    match h.next_matching(Harness::terminal) {
        Some(Event::Disconnected { .. }) => {}
        other => panic!("{other:?}"),
    }
    assert!(h.runner.status().resumable);

    h.runner.connect().unwrap();
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { resume, bind, .. } => {
            assert_eq!(resume.as_deref(), Some("sid-1"), "the resume rides inside <authenticate/>");
            assert!(bind, "with a bind behind it, should the resume fail");
        }
        other => panic!("{other:?}"),
    }
    // h=1 from the peer: m1 confirmed, m2 replayed.
    match h.next_matching(|e| matches!(e, Event::Acked(_)) || Harness::terminal(e)) {
        Some(Event::Acked(v)) => assert_eq!(v[0].attr("id"), Some("m1")),
        other => panic!("{other:?}"),
    }
    let (jid, resumed, inline) = h.expect_ready();
    assert!(resumed);
    assert!(h.runner.status().link.resumed, "the link says the stream resumed");
    assert_eq!(jid.as_deref(), Some("me@localhost/peer-res"), "the first session's JID again");
    assert!(inline.is_empty(), "a resume enables nothing anew");
    assert_eq!(h.peer.expect_stanza(T).unwrap().attr("id"), Some("m2"));
}

#[test]
fn an_unbound_token_is_not_presented_in_the_clear() {
    // Plain TCP: the peer still offers SASL2 and FAST (it has no TLS to
    // insist on), and would accept the token. The client must not offer it.
    let id = identity();
    let h = Harness::with(
        PeerConfig {
            domain: "localhost".into(),
            offer_sasl2: true,
            offer_fast: true,
            fast_tokens: vec!["pre-issued".into()],
            ..PeerConfig::default()
        },
        id,
    );
    h.connect(Credentials {
        username: "me".into(),
        password: "secret".into(),
        fast_token: Some(FastToken::new("pre-issued", "HT-SHA-256-NONE")),
        oauth_token: None,
    });
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, fast, request_token, .. } => {
            assert_eq!(mechanism, "SCRAM-SHA-256", "the password, which SCRAM never puts on the wire");
            assert!(!fast);
            assert!(request_token.is_none(), "and no token is asked for on a cleartext stream");
        }
        other => panic!("{other:?}"),
    }
    let (jid, _, inline) = h.expect_ready();
    assert_eq!(jid.as_deref(), Some("me@localhost/peer-res"));
    assert!(inline.contains(&"urn:xmpp:carbons:2".to_owned()));
    assert!(h.runner.status().sm_enabled);
}

#[test]
fn a_peer_without_sasl2_still_binds_the_old_way() {
    let h = Harness::tls(|c| {
        c.offer_sasl2 = false;
        c.offer_fast = false;
    });
    h.connect(Credentials::new("me", "secret"));
    let (jid, resumed, inline) = h.expect_ready();
    assert_eq!(jid.as_deref(), Some("me@localhost/desk"), "the resource we asked for, over RFC 6120 bind");
    assert!(!resumed && inline.is_empty());
    assert!(h.runner.status().sm_enabled);
    assert!(
        h.peer.drain().iter().all(|e| !matches!(e, PeerEvent::Sasl2 { .. })),
        "no <authenticate/> was ever sent"
    );
    both_ways(&h);
}

/// Over TLS 1.2 SCRAM keeps to the 1.3 exporter it has not got, and a
/// server that names no XEP-0440 types is taken at its word rather than
/// guessed to bind the certificate's hash: plain SCRAM, gs2 `n`. The token
/// is asked for under the certificate's hash, which TLS 1.2 binds as well
/// as 1.3 (RFC 5929 §4).
#[test]
fn over_tls_1_2_nothing_is_bound_to_the_exporter_and_the_token_to_the_certificate() {
    let h = Harness::tls(|c| c.tls12_only = true);
    h.connect(Credentials::new("me", "secret"));
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, request_token, .. } => {
            assert_eq!(mechanism, "SCRAM-SHA-256", "no -PLUS over TLS 1.2");
            assert_eq!(request_token.as_deref(), Some("HT-SHA-256-ENDP"));
        }
        other => panic!("{other:?}"),
    }
    h.expect_ready();
    let (token, _, mechanism) = h.expect_token();
    assert_eq!(mechanism, "HT-SHA-256-ENDP");

    // The -ENDP token signs in over TLS 1.2 too: the peer checks the
    // binding against its own certificate's hash.
    let h2 = Harness::tls(|c| {
        c.tls12_only = true;
        c.fast_tokens = vec![token.clone()];
    });
    h2.connect(Credentials { username: "me".into(), password: String::new(), fast_token: Some(FastToken::new(token, mechanism)), oauth_token: None });
    match h2.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, fast, .. } => assert!(mechanism == "HT-SHA-256-ENDP" && fast),
        other => panic!("{other:?}"),
    }
    h2.expect_ready();
}

/// XEP-0440: a server that binds `-PLUS` to `tls-server-end-point` alone,
/// as ejabberd does, gets it bound to its certificate's hash -- over TLS
/// 1.3, where the exporter is there but not named, and over TLS 1.2, where
/// the end point is all there is. Alpha3 took unbound SCRAM with gs2 `n`
/// here, which a man in the middle with an accepted certificate could
/// arrange by cutting the list down to that one type. The peer verifies
/// `c=` against its own certificate, so the hash is the one it served.
#[test]
fn a_server_naming_only_tls_server_end_point_gets_scram_plus_bound_to_its_certificate() {
    for tls12 in [false, true] {
        let h = Harness::tls(|c| {
            c.tls12_only = tls12;
            c.channel_binding_types = Some(vec!["tls-server-end-point".into()]);
        });
        h.connect(Credentials::new("me", "secret"));
        match h.peer_sasl2() {
            PeerEvent::Sasl2 { mechanism, .. } => assert_eq!(mechanism, "SCRAM-SHA-256-PLUS", "tls12={tls12}"),
            other => panic!("{other:?}"),
        }
        match h.peer.wait_for(T, |e| matches!(e, PeerEvent::Scram { .. })) {
            Some(PeerEvent::Scram { binding }) => assert_eq!(binding.as_deref(), Some("tls-server-end-point")),
            other => panic!("{other:?}"),
        }
        h.expect_ready();
        both_ways(&h);
    }
    // Naming the exporter as well, the exporter is taken: it needs no
    // certificate file to agree with what was served.
    let h = Harness::tls(|c| {
        c.channel_binding_types = Some(vec!["tls-server-end-point".into(), "tls-exporter".into()]);
    });
    h.connect(Credentials::new("me", "secret"));
    match h.peer.wait_for(T, |e| matches!(e, PeerEvent::Scram { .. })) {
        Some(PeerEvent::Scram { binding }) => assert_eq!(binding.as_deref(), Some("tls-exporter")),
        other => panic!("{other:?}"),
    }
    h.expect_ready();
}

/// A list naming only a type this stream cannot compute is an edited list,
/// or a server this client cannot bind to: refused before any proof goes
/// out, never answered with unbound SCRAM.
#[test]
fn a_server_naming_only_a_binding_this_stream_lacks_is_refused() {
    let h = Harness::tls(|c| c.channel_binding_types = Some(vec!["tls-unique".into()]));
    h.connect(Credentials::new("me", "secret"));
    match h.next_matching(Harness::terminal) {
        Some(Event::AuthError { reason, .. }) => assert!(reason.contains("tls-unique"), "{reason}"),
        other => panic!("expected the login refused, got {other:?}"),
    }
    assert!(
        h.peer.drain().iter().all(|e| !matches!(e, PeerEvent::Sasl2 { .. })),
        "no <authenticate/> was ever sent"
    );
}

/// A device holding only an `-EXPR` token (linked by QR code, no password)
/// whose server speaks TLS 1.2 alone, as ejabberd's can: the token is still
/// presented, bound to the 1.2 exporter as alpha1 bound it, rather than
/// reported unusable -- that would leave the device no way in. Nothing new
/// is asked for under it.
#[test]
fn an_exporter_bound_token_held_from_before_still_signs_in_over_tls_1_2() {
    let h = Harness::tls(|c| {
        c.tls12_only = true;
        c.fast_tokens = vec!["pre".into()];
    });
    h.connect(Credentials {
        username: "me".into(),
        password: String::new(),
        fast_token: Some(FastToken::new("pre", "HT-SHA-256-EXPR")),
        oauth_token: None,
    });
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, fast, .. } => assert!(mechanism == "HT-SHA-256-EXPR" && fast, "{mechanism}"),
        other => panic!("{other:?}"),
    }
    h.expect_ready();
}

/// A device whose clock runs ahead of the server's finds its token past the
/// expiry the server gave; the token is presented all the same and the
/// server, whose clock set the expiry, judges it. Here it still holds, so
/// the device -- one with nothing but the token -- signs in.
#[test]
fn a_token_past_its_stored_expiry_is_presented_and_the_server_judges_it() {
    let h = Harness::tls(|c| c.fast_tokens = vec!["pre".into()]);
    let mut token = FastToken::new("pre", "HT-SHA-256-EXPR");
    token.expiry = Some("2020-01-01T00:00:00Z".into());
    h.connect(Credentials { username: "me".into(), password: String::new(), fast_token: Some(token), oauth_token: None });
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, fast, .. } => assert!(mechanism == "HT-SHA-256-EXPR" && fast, "{mechanism}"),
        other => panic!("{other:?}"),
    }
    h.expect_ready();
}

/// `wss://` is TLS before the first XMPP byte, like direct TLS, and its
/// exporter and certificate are the rustls connection's under tungstenite:
/// the transport used to answer `Unsupported` for a WebSocket, so SCRAM ran
/// without `-PLUS` and no exporter-bound token could be used there.
#[test]
fn a_wss_stream_binds_to_the_exporter_and_the_certificate() {
    let h = Harness::encrypted(PeerTransport::WebSocket { secure: true }, |_| {});
    h.connect(Credentials::new("me", "secret"));
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, request_token, .. } => {
            assert_eq!(mechanism, "SCRAM-SHA-256-PLUS", "the peer checks c= against its own exporter");
            assert_eq!(request_token.as_deref(), Some("HT-SHA-256-EXPR"));
        }
        other => panic!("{other:?}"),
    }
    h.expect_ready();
    assert!(h.runner.status().encrypted);

    let h2 = Harness::encrypted(PeerTransport::WebSocket { secure: true }, |c| c.fast_tokens = vec!["pre".into()]);
    h2.connect(Credentials {
        username: "me".into(),
        password: String::new(),
        fast_token: Some(FastToken::new("pre", "HT-SHA-256-EXPR")),
        oauth_token: None,
    });
    match h2.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, fast, .. } => assert!(mechanism == "HT-SHA-256-EXPR" && fast),
        other => panic!("{other:?}"),
    }
    h2.expect_ready();
}

fn auto(h: &Harness, creds: Credentials) {
    let mut cfg = h.config(creds);
    cfg.auto_reconnect = true;
    cfg.backoff = vec![Duration::from_millis(20)];
    h.runner.configure(cfg);
    h.runner.connect().unwrap();
}

/// XEP-0484 §3.3: a token login may come back with a new token, and the
/// old one is spent. The session redials on its own schedule, so it must
/// present the new one itself: it went on presenting the old, spent token
/// on every automatic reconnect, and a device with no password was locked
/// out by the first network blip after a rotation.
#[test]
fn after_a_rotation_the_automatic_reconnect_presents_the_new_token_with_a_fresh_count() {
    let h = Harness::tls(|c| {
        c.fast_tokens = vec!["first".into()];
        c.rotate_tokens = true;
    });
    let mut creds = Credentials::new("me", "");
    let mut first = FastToken::new("first", "HT-SHA-256-EXPR");
    first.count = Some(6);
    creds.fast_token = Some(first);
    auto(&h, creds);
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, fast, count, .. } => {
            assert_eq!(mechanism, "HT-SHA-256-EXPR");
            assert!(fast);
            assert_eq!(count, Some(7), "one more than the host's count");
        }
        other => panic!("{other:?}"),
    }
    match h.next_matching(|e| matches!(e, Event::FastTokenUsed { .. }) || Harness::terminal(e)) {
        Some(Event::FastTokenUsed { count, token }) => assert_eq!((count, token.as_str()), (7, "first")),
        other => panic!("{other:?}"),
    }
    h.expect_ready();
    let (rotated, _, mechanism) = h.expect_token();
    assert_eq!(mechanism, "HT-SHA-256-EXPR");
    assert_ne!(rotated, "first");
    // The host has stored it: from now on it is the one to present.
    h.runner.fast_token_stored(&rotated);
    assert_eq!(h.runner.config().unwrap().creds.fast_token.map(|t| t.token), Some(rotated));

    h.peer.cmd(PeerCmd::Drop(0));
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, fast, count, .. } => {
            assert_eq!(mechanism, "HT-SHA-256-EXPR");
            assert!(fast);
            assert_eq!(count, Some(1), "a new token counts from the start");
        }
        other => panic!("{other:?}"),
    }
    // The peer knows only the rotated token now: Ready means it was that.
    match h.next_matching(|e| matches!(e, Event::Ready { .. }) || matches!(e, Event::AuthError { .. } | Event::FastTokenRejected { .. })) {
        Some(Event::Ready { resumed, .. }) => assert!(resumed, "and the session resumed inside it"),
        other => panic!("the spent token was presented: {other:?}"),
    }
}

/// ejabberd's rotation: the token signed in with stays good until the one
/// issued in its place has been used. The session presents a new token
/// only once the host has said it stored it, so a process killed before
/// the store still holds a token that works: until the acknowledgement the
/// redials present the stored one (counting on), and a rotation on such a
/// redial replaces the token pending -- an acknowledgement of the older
/// one, which the server has dropped, changes nothing -- and after the
/// acknowledgement the newest goes out with a fresh count.
#[test]
fn a_rotated_token_is_presented_only_once_the_host_has_stored_it() {
    let h = Harness::tls(|c| {
        c.fast_tokens = vec!["first".into()];
        c.rotate_tokens = true;
        c.rotate_keeps_current = true;
    });
    let mut creds = Credentials::new("me", "");
    let mut first = FastToken::new("first", "HT-SHA-256-EXPR");
    first.count = Some(6);
    creds.fast_token = Some(first);
    auto(&h, creds);
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { count, .. } => assert_eq!(count, Some(7)),
        other => panic!("{other:?}"),
    }
    h.expect_ready();
    let (second, _, _) = h.expect_token();
    assert_eq!(h.runner.config().unwrap().creds.fast_token.map(|t| t.token).as_deref(), Some("first"));

    // No acknowledgement: the redial presents the stored token, counting on.
    let _ = h.peer.drain();
    h.peer.cmd(PeerCmd::Drop(0));
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, fast, count, .. } => {
            assert!(mechanism == "HT-SHA-256-EXPR" && fast);
            assert_eq!(count, Some(8), "the stored token, not the one issued");
        }
        other => panic!("{other:?}"),
    }
    match h.next_matching(|e| matches!(e, Event::Ready { .. } | Event::FastTokenRejected { .. } | Event::AuthError { .. })) {
        Some(Event::Ready { .. }) => {}
        other => panic!("the stored token was refused: {other:?}"),
    }
    let (third, _, _) = h.expect_token();
    assert_ne!(third, second);

    // The older issue's acknowledgement is stale: the server replaced it.
    h.runner.fast_token_stored(&second);
    assert_eq!(h.runner.config().unwrap().creds.fast_token.map(|t| t.token).as_deref(), Some("first"));
    h.runner.fast_token_stored(&third);
    assert_eq!(h.runner.config().unwrap().creds.fast_token.map(|t| t.token), Some(third.clone()));

    let _ = h.peer.drain();
    h.peer.cmd(PeerCmd::Drop(0));
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { count, .. } => assert_eq!(count, Some(1), "the new token, from the start"),
        other => panic!("{other:?}"),
    }
    match h.next_matching(|e| matches!(e, Event::Ready { .. } | Event::FastTokenRejected { .. } | Event::AuthError { .. })) {
        Some(Event::Ready { .. }) => {}
        other => panic!("the stored token was refused: {other:?}"),
    }
}

/// What the host has not drained when it closes still reaches it: a token
/// issued on the login, and the count, ahead of the one `disconnected`.
#[test]
fn a_close_keeps_the_token_events_the_host_has_not_drained() {
    let h = Harness::tls(|_| {});
    h.connect(Credentials::new("me", "secret"));
    let deadline = Instant::now() + T;
    while h.runner.status().state != "connected" {
        assert!(Instant::now() < deadline, "never connected");
        std::thread::sleep(Duration::from_millis(5));
    }
    // Ready and the token come from one <success/>: both are queued now.
    h.runner.close();
    let mut evs = Vec::new();
    while let Some(e) = h.runner.next_event() {
        evs.push(e);
    }
    let evs: Vec<&Event> = evs.iter().filter(|e| !matches!(e, Event::Log { .. })).collect();
    assert!(matches!(evs.first(), Some(Event::FastTokenIssued { .. })), "{evs:?}");
    assert!(matches!(evs.last(), Some(Event::State("disconnected"))), "{evs:?}");
    assert!(!evs.iter().any(|e| matches!(e, Event::Ready { .. })), "the rest is cleared: {evs:?}");
}

/// A refused token is dead (XEP-0484 §3.4): the session forgets it, so
/// the automatic reconnects after the password login present the token
/// issued in its place and never the refused one again -- each refusal had
/// the host forget the token it held, which by then was the new one.
#[test]
fn a_refused_token_is_not_presented_again_by_the_redials_that_follow() {
    let h = Harness::tls(|_| {});
    let mut creds = Credentials::new("me", "secret");
    creds.fast_token = Some(FastToken::new("never-issued", "HT-SHA-256-EXPR"));
    auto(&h, creds);
    match h.next_matching(|e| matches!(e, Event::FastTokenRejected { .. }) || Harness::terminal(e)) {
        Some(Event::FastTokenRejected { token, .. }) => assert_eq!(token.as_deref(), Some("never-issued")),
        other => panic!("{other:?}"),
    }
    h.expect_ready();
    let (issued, _, mechanism) = h.expect_token();
    h.runner.fast_token_stored(&issued);
    for _ in 0..2 {
        let _ = h.peer.drain();
        h.peer.cmd(PeerCmd::Drop(0));
        loop {
            match h.peer_sasl2() {
                PeerEvent::Sasl2 { mechanism: m, fast: true, .. } => {
                    assert_eq!(m, mechanism, "the issued token, not the refused one");
                    break;
                }
                PeerEvent::Sasl2 { .. } => continue,
                _ => unreachable!(),
            }
        }
        match h.next_matching(|e| matches!(e, Event::Ready { .. } | Event::FastTokenRejected { .. } | Event::AuthError { .. })) {
            Some(Event::Ready { .. }) => {}
            other => panic!("{other:?}"),
        }
    }
    assert_eq!(h.runner.config().unwrap().creds.fast_token.map(|t| t.token), Some(issued));
}

/// XEP-0480: a server that lacks this account's SCRAM-SHA-256 hash offers
/// to take it on a password login; the client asks for the upgrades it
/// can compute, checks the server's proof in the `<continue/>`, answers the
/// salt with the salted password, and is signed in by the `<success/>`
/// that follows. It refused every `<continue/>`, so such a server could
/// not be logged in to at all once it made the task mandatory.
#[test]
fn a_scram_upgrade_task_is_performed_inside_the_login() {
    let h = Harness::tls(|c| c.offer_upgrades = vec!["UPGR-SCRAM-SHA-256".into(), "UPGR-UNKNOWN".into()]);
    h.connect(Credentials::new("me", "secret"));
    match h.peer.wait_for(T, |e| matches!(e, PeerEvent::Upgraded { .. })) {
        Some(PeerEvent::Upgraded { task, ok }) => {
            assert_eq!(task, "UPGR-SCRAM-SHA-256");
            assert!(ok, "the salted password is the peer's own");
        }
        other => panic!("{other:?}"),
    }
    let (jid, resumed, _) = h.expect_ready();
    assert_eq!(jid.as_deref(), Some("me@localhost/peer-res"));
    assert!(!resumed);
    both_ways(&h);
}

/// A token login has no password to derive the task from: no upgrade is
/// asked for, and the login is the token's as before.
#[test]
fn a_token_login_asks_for_no_upgrade() {
    let h = Harness::tls(|c| {
        c.offer_upgrades = vec!["UPGR-SCRAM-SHA-256".into()];
        c.fast_tokens = vec!["pre".into()];
    });
    h.connect(Credentials { username: "me".into(), password: "secret".into(), fast_token: Some(FastToken::new("pre", "HT-SHA-256-EXPR")), oauth_token: None });
    h.expect_ready();
    assert!(!h.peer.drain().iter().any(|e| matches!(e, PeerEvent::Upgraded { .. })));
}

/// The XML console over the modern path: the `<authenticate/>` and the
/// `<success/>` are shown, with the SCRAM messages, the FAST token and the
/// resume id inside them redacted, and the password nowhere.
#[test]
fn the_console_shows_a_sasl2_login_with_its_secrets_redacted() {
    let h = Harness::tls(|_| {});
    h.runner.set_console(true);
    h.connect(Credentials::new("me", "secret"));
    let mut lines: Vec<(&'static str, String, usize)> = Vec::new();
    let token = loop {
        match h.next() {
            Some(Event::Console { dir, xml, bytes }) => lines.push((dir, xml, bytes)),
            Some(Event::FastTokenIssued { token, .. }) => break token,
            Some(e) if Harness::terminal(&e) => panic!("{e:?}"),
            Some(_) => {}
            None => panic!("no token; console so far: {lines:?}"),
        }
    };
    let auth = lines.iter().find(|(d, x, _)| *d == "out" && x.starts_with("<authenticate")).expect("<authenticate/> shown");
    assert!(auth.1.contains("SCRAM-SHA-256-PLUS") && auth.1.contains("[redacted]"), "{}", auth.1);
    let success = lines.iter().find(|(d, x, _)| *d == "in" && x.starts_with("<success")).expect("<success/> shown");
    assert!(success.1.contains("[redacted]") && success.1.contains("me@localhost/peer-res"), "{}", success.1);
    for (_, x, _) in &lines {
        assert!(!x.contains(&token), "the FAST token leaked: {x}");
        assert!(!x.contains("secret"), "the password leaked: {x}");
        assert!(!x.contains("sid-1"), "the resume id leaked: {x}");
    }
}

// ---------------------------------------------------------------------------
// XEP-0493: OAuth Client Login, against the peer's OAUTHBEARER (Prosody's
// answers) and X-OAUTH2 (ejabberd's).

fn oauth(password: &str, token: &str) -> Credentials {
    let mut c = Credentials::new("me", password);
    c.oauth_token = Some(token.into());
    c
}

fn peer_oauth(h: &Harness) -> (String, String, Option<String>) {
    match h.peer.wait_for(T, |e| matches!(e, PeerEvent::OAuth { .. })) {
        Some(PeerEvent::OAuth { mechanism, token, authzid }) => (mechanism, token, authzid),
        other => panic!("expected the peer to see an OAuth token, got {other:?}"),
    }
}

/// The device signed in through the provider's page: no password, an
/// OAuth token, and a FAST token in the same `<success/>` for next time.
#[test]
fn an_oauth_token_signs_in_under_sasl2_and_gets_a_fast_token_inline() {
    let h = Harness::tls(|c| {
        c.offer_oauth = vec!["OAUTHBEARER".into(), "X-OAUTH2".into()];
        c.oauth_tokens = vec!["sso-token".into()];
    });
    h.connect(oauth("", "sso-token"));
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { mechanism, request_token, bind, .. } => {
            assert_eq!(mechanism, "OAUTHBEARER");
            assert_eq!(request_token.as_deref(), Some("HT-SHA-256-EXPR"));
            assert!(bind);
        }
        other => panic!("{other:?}"),
    }
    assert_eq!(peer_oauth(&h), ("OAUTHBEARER".into(), "sso-token".into(), Some("me@localhost".into())));
    let (jid, _, _) = h.expect_ready();
    assert_eq!(jid.as_deref(), Some("me@localhost/peer-res"));
    let (token, _, mechanism) = h.expect_token();
    assert_eq!(mechanism, "HT-SHA-256-EXPR");
    assert!(!token.is_empty());
    both_ways(&h);
}

#[test]
fn x_oauth2_signs_in_when_the_server_has_no_oauthbearer() {
    let h = Harness::tls(|c| {
        c.offer_oauth = vec!["X-OAUTH2".into()];
        c.oauth_tokens = vec!["sso-token".into()];
    });
    h.connect(oauth("", "sso-token"));
    assert_eq!(peer_oauth(&h), ("X-OAUTH2".into(), "sso-token".into(), Some("me".into())));
    h.expect_ready();
}

#[test]
fn an_oauth_token_signs_in_over_rfc_6120_sasl() {
    let h = Harness::tls(|c| {
        c.offer_sasl2 = false;
        c.offer_oauth = vec!["OAUTHBEARER".into()];
        c.oauth_tokens = vec!["sso-token".into()];
    });
    h.connect(oauth("", "sso-token"));
    assert_eq!(peer_oauth(&h).1, "sso-token");
    let (jid, _, _) = h.expect_ready();
    assert_eq!(jid.as_deref(), Some("me@localhost/desk"));
    both_ways(&h);
}

#[test]
fn a_refused_oauth_token_falls_back_to_the_password_and_is_forgotten() {
    for sasl2 in [true, false] {
        let h = Harness::tls(|c| {
            c.offer_sasl2 = sasl2;
            c.offer_oauth = vec!["OAUTHBEARER".into()];
        });
        h.connect(oauth("secret", "stale"));
        assert_eq!(peer_oauth(&h).1, "stale");
        match h.next_matching(|e| matches!(e, Event::OAuthTokenRejected { .. }) || Harness::terminal(e)) {
            Some(Event::OAuthTokenRejected { condition }) => assert_eq!(condition, "not-authorized"),
            other => panic!("sasl2={sasl2}: {other:?}"),
        }
        h.expect_ready();
        assert!(
            h.runner.config().unwrap().creds.oauth_token.is_none(),
            "sasl2={sasl2}: a refused token is not presented by a redial"
        );
    }
}

#[test]
fn a_refused_oauth_token_without_a_password_is_an_auth_error_after_the_event() {
    let h = Harness::tls(|c| c.offer_oauth = vec!["OAUTHBEARER".into()]);
    h.connect(oauth("", "stale"));
    match h.next_matching(|e| matches!(e, Event::OAuthTokenRejected { .. }) || Harness::terminal(e)) {
        Some(Event::OAuthTokenRejected { condition }) => assert_eq!(condition, "not-authorized"),
        other => panic!("{other:?}"),
    }
    match h.next_matching(Harness::terminal) {
        Some(Event::AuthError { condition, .. }) => assert_eq!(condition.as_deref(), Some("not-authorized")),
        other => panic!("{other:?}"),
    }
}

/// The discovery dial: an empty token, the URL from the JSON challenge,
/// and an auth error that says discovery is done. The password and the
/// FAST token held beside it never leave.
#[test]
fn a_discovery_dial_reports_the_providers_url_and_sends_no_credential() {
    for sasl2 in [true, false] {
        let h = Harness::tls(|c| {
            c.offer_sasl2 = sasl2;
            c.offer_oauth = vec!["OAUTHBEARER".into()];
            c.fast_tokens = vec!["pre-issued".into()];
        });
        let mut creds = oauth("secret", "sso-token");
        creds.fast_token = Some(FastToken::new("pre-issued", "HT-SHA-256-EXPR"));
        let mut cfg = h.config(creds);
        cfg.oauth_discover = true;
        h.runner.configure(cfg);
        h.runner.connect().unwrap();
        match h.next_matching(|e| matches!(e, Event::OAuthDiscovery { .. }) || Harness::terminal(e)) {
            Some(Event::OAuthDiscovery { url, scope }) => {
                assert_eq!(url, tacky_xmpp::fakepeer::OAUTH_DISCOVERY_URL);
                assert_eq!(scope, "");
            }
            other => panic!("sasl2={sasl2}: {other:?}"),
        }
        match h.next_matching(Harness::terminal) {
            Some(Event::AuthError { reason, .. }) => {
                assert!(reason.contains("OAuth discovery complete"), "sasl2={sasl2}: {reason}");
            }
            other => panic!("sasl2={sasl2}: {other:?}"),
        }
        let seen = h.peer.drain();
        let oauth: Vec<_> = seen.iter().filter(|e| matches!(e, PeerEvent::OAuth { .. })).collect();
        assert_eq!(oauth.len(), 1, "sasl2={sasl2}: {seen:?}");
        assert!(matches!(oauth[0], PeerEvent::OAuth { token, .. } if token.is_empty()));
        assert!(
            !seen.iter().any(|e| matches!(e, PeerEvent::Authenticated | PeerEvent::Sasl2 { fast: true, .. })),
            "sasl2={sasl2}: nothing signed in: {seen:?}"
        );
    }
}

/// The next XEP-0352 nonza the peer saw from the client, by name.
fn peer_csi(peer: &FakePeer, within: Duration) -> Option<String> {
    peer.wait_for(within, |e| matches!(e, PeerEvent::Stanza(el) if el.ns() == "urn:xmpp:csi:0"))
        .map(|e| match e {
            PeerEvent::Stanza(el) => el.name().to_owned(),
            _ => unreachable!(),
        })
}

fn peer_csi_inline(h: &Harness) -> Option<String> {
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { csi_inline, .. } => csi_inline,
        other => panic!("{other:?}"),
    }
}

/// ejabberd names CSI only among the Bind 2 inline features, and sends no
/// features after a SASL2 bind: that is where the session learns of it, and
/// the host's Ready carries it.
#[test]
fn csi_named_in_bind_2_is_offered_and_spoken() {
    let h = Harness::tls(|c| c.offer_csi_inline = true);
    h.connect(Credentials::new("me", "secret"));
    assert_eq!(peer_csi_inline(&h), None, "an active host says nothing inside the bind");
    match h.next_matching(|e| matches!(e, Event::Ready { .. }) || Harness::terminal(e)) {
        Some(Event::Ready { features, inline, .. }) => {
            assert!(features.iter().any(|f| f == "urn:xmpp:csi:0"), "{features:?}");
            assert!(features.iter().any(|f| f == "urn:xmpp:sm:3"), "{features:?}");
            assert!(!features.iter().any(|f| f == "urn:xmpp:sasl:2"), "not the pre-auth list: {features:?}");
            assert!(!inline.iter().any(|f| f == "urn:xmpp:csi:0"), "{inline:?}");
        }
        other => panic!("{other:?}"),
    }
    assert!(h.runner.status().csi);
    assert!(peer_csi(&h.peer, Duration::from_millis(300)).is_none(), "a fresh stream is active already");
    h.runner.set_active(false);
    assert_eq!(peer_csi(&h.peer, T).as_deref(), Some("inactive"));
    h.runner.set_active(true);
    assert_eq!(peer_csi(&h.peer, T).as_deref(), Some("active"));
    both_ways(&h);
}

/// Resumed inside the `<authenticate/>`: CSI is still offered, and the
/// remembered inactive state is said again, once, over the resumed stream.
#[test]
fn an_inline_resume_keeps_csi_and_says_the_inactive_state_again() {
    let h = Harness::tls(|c| {
        c.offer_csi_inline = true;
        c.answer_r = false;
    });
    h.connect(Credentials::new("me", "secret"));
    let _ = h.peer_sasl2();
    h.expect_ready();
    h.runner.set_active(false);
    assert_eq!(peer_csi(&h.peer, T).as_deref(), Some("inactive"));

    h.peer.cmd(PeerCmd::Drop(0));
    assert!(matches!(h.next_matching(Harness::terminal), Some(Event::Disconnected { .. })));
    h.runner.connect().unwrap();
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { resume, csi_inline, .. } => {
            assert_eq!(resume.as_deref(), Some("sid-1"));
            assert_eq!(csi_inline.as_deref(), Some("inactive"), "the bind behind the resume says it too");
        }
        other => panic!("{other:?}"),
    }
    let (_, resumed, inline) = h.expect_ready();
    assert!(resumed);
    assert!(inline.is_empty(), "{inline:?}");
    assert!(h.runner.status().csi);
    assert_eq!(peer_csi(&h.peer, T).as_deref(), Some("inactive"), "the resumed stream is told");
    assert!(peer_csi(&h.peer, Duration::from_millis(300)).is_none(), "and told once");
}

/// Prosody with the community mod_sasl2_bind2 and no mod_csi: the Bind 2
/// list names CSI, `<stream:features/>` without `<csi/>` follow the
/// `<success/>` at once, and an `<active/>` on the stream is answered with
/// unsupported-stanza-type and a closed stream (the rig's group-call resume
/// case, 2026-10-06). The word a resume or a toggle at Ready would say waits
/// for those features, which say no, and nothing goes.
#[test]
fn a_csi_word_waits_for_the_features_behind_a_sasl2_success_and_goes_nowhere_without_csi() {
    let h = Harness::tls(|c| {
        c.offer_csi_inline = true;
        c.features_after_bound = true;
        c.answer_r = false;
    });
    h.connect(Credentials::new("me", "secret"));
    let _ = h.peer_sasl2();
    let (_, resumed, _) = h.expect_ready();
    assert!(!resumed);
    h.runner.set_active(false);
    assert!(peer_csi(&h.peer, Duration::from_millis(400)).is_none(), "the features behind the success offer no CSI");
    assert!(!h.runner.status().csi);

    h.peer.cmd(PeerCmd::Drop(0));
    assert!(matches!(h.next_matching(Harness::terminal), Some(Event::Disconnected { .. })));
    h.runner.connect().unwrap();
    match h.peer_sasl2() {
        PeerEvent::Sasl2 { resume, csi_inline, .. } => {
            assert_eq!(resume.as_deref(), Some("sid-1"));
            assert_eq!(csi_inline.as_deref(), Some("inactive"), "inside the bind is what the list promised");
        }
        other => panic!("{other:?}"),
    }
    let (_, resumed, _) = h.expect_ready();
    assert!(resumed);
    assert!(peer_csi(&h.peer, Duration::from_millis(400)).is_none(), "the resumed stream is not told");
    assert!(!h.runner.status().csi);
    both_ways(&h);
}

/// Inactive before the dial: `<inactive/>` rides inside the Bind 2 request
/// (XEP-0386 §3.2) and is not said again after Ready.
#[test]
fn csi_declared_before_connect_goes_inside_the_bind() {
    let h = Harness::tls(|c| c.offer_csi_inline = true);
    h.runner.set_active(false);
    h.connect(Credentials::new("me", "secret"));
    assert_eq!(peer_csi_inline(&h).as_deref(), Some("inactive"));
    let (_, resumed, inline) = h.expect_ready();
    assert!(!resumed);
    assert!(inline.iter().any(|f| f == "urn:xmpp:csi:0"), "{inline:?}");
    assert!(h.runner.status().csi);
    assert!(peer_csi(&h.peer, Duration::from_millis(300)).is_none(), "said once, inside the bind");
    h.runner.set_active(true);
    assert_eq!(peer_csi(&h.peer, T).as_deref(), Some("active"));
}

/// A server whose Bind 2 offer does not name CSI: not offered, nothing
/// inside the bind, and the host's word goes nowhere.
#[test]
fn csi_absent_from_bind_2_is_not_offered_and_nothing_is_said() {
    let h = Harness::tls(|_| {});
    h.runner.set_active(false);
    h.connect(Credentials::new("me", "secret"));
    assert_eq!(peer_csi_inline(&h), None);
    h.expect_ready();
    assert!(!h.runner.status().csi);
    h.runner.set_active(true);
    h.runner.set_active(false);
    assert!(peer_csi(&h.peer, Duration::from_millis(500)).is_none());
    both_ways(&h);
}
