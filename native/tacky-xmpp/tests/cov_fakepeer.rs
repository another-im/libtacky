//! The fixture's own refusals and the paths of the protocol no client in
//! this crate takes: a raw client speaks to `FakePeer` byte by byte, with
//! the `sasl` crate's SCRAM where a proof has to be right, so each answer a
//! real server would give -- `invalid-mechanism`, `encryption-required`,
//! `not-authorized` for a bad first message, a SASL2 success with no bind
//! and the features after it, a refused inline resume, two elements in one
//! WebSocket frame -- is asserted rather than assumed. Loopback only.

use std::io::{Read, Write};
use std::net::TcpStream;
use std::time::{Duration, Instant};

use base64::Engine;
use base64::prelude::BASE64_STANDARD;
use sasl::client::Mechanism;
use sasl::client::mechanisms::Scram;
use sasl::common::ChannelBinding;
use sasl::common::scram::{ScramProvider, Sha256};
use tacky_xmpp::auth::ht_initiator;
use tacky_xmpp::fakepeer::{FakePeer, PeerCmd, PeerConfig, PeerEvent, PeerIdentity, PeerTransport};
use tacky_xmpp::transport::{TlsTrust, tls_config};

const T: Duration = Duration::from_secs(10);
const HEADER: &str = "<?xml version='1.0'?><stream:stream to='example.test' version='1.0' \
                      xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>";
const SASL: &str = "urn:ietf:params:xml:ns:xmpp-sasl";
const SASL2: &str = "urn:xmpp:sasl:2";

/// A client with no negotiation of its own: what it sends is what the
/// test wrote, and what it reads is kept until a needle turns up.
struct Raw<S: Read + Write> {
    s: S,
    got: Vec<u8>,
}

impl<S: Read + Write> Raw<S> {
    fn send(&mut self, xml: &str) {
        self.s.write_all(xml.as_bytes()).unwrap();
        self.s.flush().unwrap();
    }

    /// Read until `needle` has arrived; everything read up to and
    /// including it, the rest kept for the next call.
    fn until(&mut self, needle: &str) -> String {
        let deadline = Instant::now() + T;
        let mut chunk = [0u8; 8192];
        loop {
            let text = String::from_utf8_lossy(&self.got).into_owned();
            if let Some(i) = text.find(needle) {
                let end = i + needle.len();
                self.got.drain(..end);
                return text[..end].to_owned();
            }
            assert!(Instant::now() < deadline, "no {needle:?} in {text:?}");
            match self.s.read(&mut chunk) {
                Ok(0) => panic!("the peer hung up before {needle:?}: {text:?}"),
                Ok(n) => self.got.extend_from_slice(&chunk[..n]),
                Err(e) => panic!("reading for {needle:?}: {e} after {text:?}"),
            }
        }
    }

    /// Whether the peer hangs up, reading and keeping whatever comes first.
    fn hung_up(&mut self) -> bool {
        let mut chunk = [0u8; 8192];
        loop {
            match self.s.read(&mut chunk) {
                Ok(0) => return true,
                Ok(n) => self.got.extend_from_slice(&chunk[..n]),
                Err(e) => return e.kind() != std::io::ErrorKind::WouldBlock && e.kind() != std::io::ErrorKind::TimedOut,
            }
        }
    }

    /// Send the header and read the features that answer it.
    fn open(&mut self) -> String {
        self.send(HEADER);
        self.until("</stream:features>")
    }

    /// SASL2 `<authenticate/>` with this initial response and inline
    /// requests.
    fn authenticate(&mut self, mechanism: &str, initial: &[u8], inline: &str) {
        self.send(&format!(
            "<authenticate xmlns='{SASL2}' mechanism='{mechanism}'><initial-response>{}</initial-response>{inline}</authenticate>",
            b64(initial)
        ));
    }

    /// A SASL2 SCRAM-SHA-256 exchange for `me`/`secret` up to the peer's
    /// last answer, which is returned.
    fn sasl2_scram(&mut self, inline: &str) -> String {
        let mut m = scram("me", "secret");
        self.authenticate("SCRAM-SHA-256", &m.initial(), inline);
        let challenge = inner(&self.until("</challenge>"), "challenge");
        let reply = m.response(&challenge).unwrap();
        self.send(&format!("<response xmlns='{SASL2}'>{}</response>", b64(&reply)));
        self.until("</success>")
    }
}

fn tcp(peer: &FakePeer) -> Raw<TcpStream> {
    let s = TcpStream::connect(peer.addr).unwrap();
    s.set_read_timeout(Some(T)).unwrap();
    Raw { s, got: Vec::new() }
}

fn b64(bytes: &[u8]) -> String {
    BASE64_STANDARD.encode(bytes)
}

/// The base64 text of the `<tag ...>...</tag>` in `xml`, decoded.
fn inner(xml: &str, tag: &str) -> Vec<u8> {
    let start = xml.find(&format!("<{tag}")).unwrap_or_else(|| panic!("no <{tag}> in {xml}"));
    let body = &xml[start..];
    let open = body.find('>').unwrap() + 1;
    let close = body.find(&format!("</{tag}>")).unwrap();
    BASE64_STANDARD.decode(body[open..close].trim()).unwrap()
}

fn scram(user: &str, password: &str) -> Scram<Sha256> {
    Scram::<Sha256>::new(user.to_owned(), password.to_owned(), ChannelBinding::None).unwrap()
}

/// A self-signed certificate for `localhost`, as in `tls.rs`.
fn identity() -> PeerIdentity {
    let mut params = rcgen::CertificateParams::new(vec!["localhost".to_string()]).unwrap();
    params.subject_alt_names.push(rcgen::SanType::IpAddress(std::net::IpAddr::from([127, 0, 0, 1])));
    let key = rcgen::KeyPair::generate().unwrap();
    let cert = params.self_signed(&key).unwrap();
    PeerIdentity { cert_der: cert.der().to_vec(), key_der: key.serialize_der() }
}

fn sasl2_peer() -> FakePeer {
    FakePeer::spawn(PeerConfig { offer_sasl2: true, ..PeerConfig::default() })
}

// ---------------------------------------------------------------------------
// The fixture's own API

#[test]
#[should_panic(expected = "PeerTransport::DirectTls needs PeerConfig::tls")]
fn a_tls_peer_without_a_certificate_is_a_mistake_in_the_test() {
    let _ = FakePeer::spawn(PeerConfig { transport: PeerTransport::DirectTls, ..PeerConfig::default() });
}

#[test]
#[should_panic(expected = "ws_url on a Tcp peer")]
fn a_websocket_url_for_a_tcp_peer_is_a_mistake_in_the_test() {
    let _ = FakePeer::spawn(PeerConfig::default()).ws_url();
}

#[test]
fn waiting_with_no_time_left_finds_nothing_even_with_events_queued() {
    let peer = FakePeer::spawn(PeerConfig::default());
    let _c = tcp(&peer);
    assert!(matches!(peer.recv(T), Some(PeerEvent::Connected)));
    let _c2 = tcp(&peer);
    assert!(peer.wait_for(Duration::ZERO, |_| true).is_none());
}

// ---------------------------------------------------------------------------
// Before authentication

#[test]
fn what_a_plain_peer_refuses_before_authentication() {
    let peer = FakePeer::spawn(PeerConfig::default());
    let mut c = tcp(&peer);
    let feats = c.open();
    assert!(feats.contains("<mechanism>SCRAM-SHA-256</mechanism>") && !feats.contains("PLUS"), "{feats}");
    // No TLS on offer here: a STARTTLS request fails.
    c.send("<starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>");
    assert!(c.until("/>").ends_with("<failure xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>"));
    // Mechanisms it does not offer, -PLUS on plain TCP among them.
    for mech in ["PLAIN", "SCRAM-SHA-256-PLUS"] {
        c.send(&format!("<auth xmlns='{SASL}' mechanism='{mech}'>AA==</auth>"));
        assert!(c.until("</failure>").contains("<invalid-mechanism/>"), "{mech}");
    }
    // SASL2 on a peer that does not offer it.
    c.authenticate("SCRAM-SHA-256", b"n,,n=me,r=abc", "");
    assert!(c.until("</failure>").contains("<malformed-request xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>"));
    // First messages SCRAM refuses: no gs2 header, a binding claimed on a
    // mechanism without one, another user, no nonce.
    for first in ["garbage", "p=tls-exporter,,n=me,r=abc", "n,,n=you,r=abc", "n,,n=me"] {
        c.send(&format!("<auth xmlns='{SASL}' mechanism='SCRAM-SHA-256'>{}</auth>", b64(first.as_bytes())));
        assert!(c.until("</failure>").contains("<not-authorized/>"), "{first}");
    }
    // A good first message, then something that is no proof: a stray
    // element is passed over, and a final message with another nonce refused.
    c.send(&format!("<auth xmlns='{SASL}' mechanism='SCRAM-SHA-256'>{}</auth>", b64(b"n,,n=me,r=abc")));
    let challenge = String::from_utf8(inner(&c.until("</challenge>"), "challenge")).unwrap();
    assert!(challenge.starts_with("r=abcpeer-nonce-"), "{challenge}");
    c.send("<message xmlns='jabber:client' id='stray'/>");
    c.send(&format!("<response xmlns='{SASL}'>{}</response>", b64(b"c=biws,r=not-the-nonce,p=AAAA")));
    assert!(c.until("</failure>").contains("<not-authorized/>"));
    assert!(
        !peer.drain().iter().any(|e| matches!(e, PeerEvent::Stanza(_))),
        "the stray element was no stanza"
    );
}

#[test]
fn the_rfc6120_path_answers_an_r_between_bind_and_enable_and_passes_over_a_stray_element() {
    let peer = FakePeer::spawn(PeerConfig::default());
    let mut c = tcp(&peer);
    c.open();
    let mut m = scram("me", "secret");
    c.send(&format!("<auth xmlns='{SASL}' mechanism='SCRAM-SHA-256'>{}</auth>", b64(&m.initial())));
    let challenge = inner(&c.until("</challenge>"), "challenge");
    c.send(&format!("<response xmlns='{SASL}'>{}</response>", b64(&m.response(&challenge).unwrap())));
    let success = c.until("</success>");
    m.success(&inner(&success, "success")).expect("the peer's signature verifies");
    let feats = c.open();
    assert!(feats.contains("<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/><sm xmlns='urn:xmpp:sm:3'/>"), "{feats}");
    // Neither a bind nor a resume: nothing to answer.
    c.send("<message xmlns='jabber:client' id='early'/>");
    c.send("<iq type='set' id='b1'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><resource>raw</resource></bind></iq>");
    assert!(c.until("</iq>").contains("<jid>me@example.test/raw</jid>"));
    c.send("<r xmlns='urn:xmpp:sm:3'/>");
    assert!(c.until("/>").ends_with("<a xmlns='urn:xmpp:sm:3' h='0'/>"));
    c.send("<enable xmlns='urn:xmpp:sm:3' resume='true'/>");
    assert!(c.until("/>").contains("<enabled xmlns='urn:xmpp:sm:3' id='sid-1' resume='true'/>"));
    // The socket and the event channel are two streams: <enabled/> can be
    // read here before the peer's thread has recorded Ready, so wait for
    // Ready (the last event of the exchange) and judge everything up to it,
    // rather than drain whatever happens to be queued.
    let mut evs = Vec::new();
    loop {
        let ev = peer.recv(T).unwrap_or_else(|| panic!("no Ready after <enabled/>: {evs:?}"));
        let ready = matches!(ev, PeerEvent::Ready { resumed: false });
        evs.push(ev);
        if ready {
            break;
        }
    }
    assert!(evs.iter().any(|e| matches!(e, PeerEvent::AckRequested(0))), "{evs:?}");
    assert!(!evs.iter().any(|e| matches!(e, PeerEvent::Stanza(_))), "{evs:?}");
}

#[test]
fn a_parse_error_from_the_client_ends_the_connection() {
    let peer = FakePeer::spawn(PeerConfig::default());
    let mut c = tcp(&peer);
    c.open();
    c.send("<message <<");
    assert!(c.hung_up());
    assert!(peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some());
}

#[test]
fn ping_and_websocket_close_mean_nothing_on_a_tcp_peer_but_the_close_still_hangs_up() {
    let peer = FakePeer::spawn(PeerConfig::default());
    let mut c = tcp(&peer);
    c.open();
    peer.cmd(PeerCmd::Ping(b"hello".to_vec()));
    // Still serving: a stanza in the pre-auth phase is reported as one.
    c.send("<message xmlns='jabber:client' id='after-ping'/>");
    match peer.expect_stanza(T) {
        Some(el) => assert_eq!(el.attr("id"), Some("after-ping")),
        None => panic!("the peer stopped serving after a dropped Ping"),
    }
    peer.cmd(PeerCmd::WsClose("bye".into()));
    assert!(c.hung_up());
    assert!(c.got.is_empty(), "no footer, no frame: {:?}", String::from_utf8_lossy(&c.got));
}

// ---------------------------------------------------------------------------
// STARTTLS

#[test]
fn an_optional_starttls_offer_says_so_and_sasl_in_the_clear_is_still_refused() {
    let peer = FakePeer::spawn(PeerConfig {
        transport: PeerTransport::StartTls,
        tls: Some(identity()),
        require_starttls: false,
        ..PeerConfig::default()
    });
    let mut c = tcp(&peer);
    let feats = c.open();
    assert!(
        feats.contains("<stream:features><starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'></starttls></stream:features>"),
        "{feats}"
    );
    c.send(&format!("<auth xmlns='{SASL}' mechanism='SCRAM-SHA-256'>{}</auth>", b64(b"n,,n=me,r=abc")));
    assert!(c.until("</failure>").contains("<encryption-required/>"));
}

#[test]
fn a_client_that_leaves_after_proceed_or_during_a_direct_tls_handshake_is_let_go() {
    let peer = FakePeer::spawn(PeerConfig {
        transport: PeerTransport::StartTls,
        tls: Some(identity()),
        ..PeerConfig::default()
    });
    let mut c = tcp(&peer);
    c.open();
    c.send("<starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>");
    assert!(c.until("/>").ends_with("<proceed xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>"));
    drop(c);
    assert!(peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some());
    assert!(!peer.drain().iter().any(|e| matches!(e, PeerEvent::TlsEstablished)));

    let peer = FakePeer::spawn(PeerConfig {
        transport: PeerTransport::DirectTls,
        tls: Some(identity()),
        ..PeerConfig::default()
    });
    drop(tcp(&peer));
    assert!(peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some());
    // And the listener is still there for the next client.
    let _again = tcp(&peer);
    assert!(peer.wait_for(T, |e| matches!(e, PeerEvent::Connected)).is_some());
}

/// A client that connects to a direct-TLS peer and never says hello is
/// given the handshake's five seconds and then let go.
#[test]
fn a_client_that_never_starts_the_tls_handshake_is_let_go_after_its_deadline() {
    let peer = FakePeer::spawn(PeerConfig {
        transport: PeerTransport::DirectTls,
        tls: Some(identity()),
        ..PeerConfig::default()
    });
    let mut c = tcp(&peer);
    let t0 = Instant::now();
    assert!(c.hung_up(), "the peer hangs up");
    assert!(t0.elapsed() >= Duration::from_secs(4), "{:?}", t0.elapsed());
    assert!(c.got.is_empty(), "not a byte of TLS from the server first");
}

/// A client that resets the connection in the middle of the handshake is
/// let go at once.
#[test]
fn a_client_that_resets_during_the_tls_handshake_is_let_go() {
    use std::os::fd::AsRawFd;
    let peer = FakePeer::spawn(PeerConfig {
        transport: PeerTransport::DirectTls,
        tls: Some(identity()),
        ..PeerConfig::default()
    });
    let c = tcp(&peer);
    assert!(peer.wait_for(T, |e| matches!(e, PeerEvent::Connected)).is_some());
    let linger = libc::linger { l_onoff: 1, l_linger: 0 };
    // SAFETY: setsockopt on a socket we own, with a struct of the size given.
    let rc = unsafe {
        libc::setsockopt(
            c.s.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_LINGER,
            (&raw const linger).cast(),
            core::mem::size_of::<libc::linger>() as libc::socklen_t,
        )
    };
    assert_eq!(rc, 0);
    // Closed with linger zero: an RST, not a FIN.
    drop(c);
    let t0 = Instant::now();
    assert!(peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some());
    assert!(t0.elapsed() < Duration::from_secs(4), "{:?}", t0.elapsed());
}

// ---------------------------------------------------------------------------
// SASL2

#[test]
fn sasl2_refuses_an_unknown_mechanism_a_binding_it_cannot_make_and_bad_scram() {
    let peer = FakePeer::spawn(PeerConfig {
        offer_sasl2: true,
        offer_fast: true,
        fast_tokens: vec!["tok".into()],
        ..PeerConfig::default()
    });
    let mut c = tcp(&peer);
    let feats = c.open();
    assert!(feats.contains(&format!("<authentication xmlns='{SASL2}'>")), "{feats}");
    c.authenticate("DIGEST-MD5", b"", "");
    assert!(c.until("</failure>").contains("<invalid-mechanism xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>"));
    // Token mechanisms whose binding plain TCP cannot give, and one that
    // does not exist: each is a refused token, not a guess.
    for mech in ["HT-SHA-256-EXPR", "HT-SHA-256-ENDP", "HT-SHA-256-UNIQ"] {
        let mut initial = b"me\0".to_vec();
        initial.extend(ht_initiator("tok", b""));
        c.authenticate(mech, &initial, "");
        assert!(c.until("</failure>").contains("<not-authorized xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>"), "{mech}");
    }
    // SCRAM for another user, then with the wrong password.
    c.authenticate("SCRAM-SHA-256", &scram("you", "secret").initial(), "");
    assert!(c.until("</failure>").contains("<not-authorized"));
    let mut m = scram("me", "wrong");
    c.authenticate("SCRAM-SHA-256", &m.initial(), "");
    let challenge = inner(&c.until("</challenge>"), "challenge");
    c.send(&format!("<response xmlns='{SASL2}'>{}</response>", b64(&m.response(&challenge).unwrap())));
    assert!(c.until("</failure>").contains("<not-authorized"));
    // Back in the pre-auth phase: a good login still works.
    let success = c.sasl2_scram("");
    assert!(success.contains("<authorization-identifier>me@example.test</authorization-identifier>"), "{success}");
}

#[test]
fn a_sasl2_login_without_a_bind_gets_the_features_and_an_unknown_inline_resume_fails() {
    let peer = sasl2_peer();
    let mut c = tcp(&peer);
    c.open();
    let success = c.sasl2_scram("<resume xmlns='urn:xmpp:sm:3' previd='nobody' h='0'/>");
    assert!(
        success.contains("<failed xmlns='urn:xmpp:sm:3'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>"),
        "{success}"
    );
    assert!(success.contains("<authorization-identifier>me@example.test</authorization-identifier>"), "bare: {success}");
    // No restart: the post-authentication features follow on this stream,
    // and the RFC 6120 bind takes over.
    let feats = c.until("</stream:features>");
    assert!(feats.contains("<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/><sm xmlns='urn:xmpp:sm:3'/>"), "{feats}");
    c.send("<iq type='set' id='b1'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/></iq>");
    assert!(c.until("</iq>").contains("<jid>me@example.test/peer-res</jid>"));
}

#[test]
fn a_fast_token_login_without_a_bind_gets_the_features_too() {
    let peer = FakePeer::spawn(PeerConfig {
        offer_sasl2: true,
        offer_fast: true,
        offer_sm: false,
        fast_tokens: vec!["tok".into()],
        ..PeerConfig::default()
    });
    let mut c = tcp(&peer);
    c.open();
    let mut initial = b"me\0".to_vec();
    initial.extend(ht_initiator("tok", b""));
    c.authenticate("HT-SHA-256-NONE", &initial, "<fast xmlns='urn:xmpp:fast:0'/>");
    c.until("</success>");
    let feats = c.until("</stream:features>");
    assert!(feats.contains("<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/></stream:features>"), "no SM: {feats}");
}

#[test]
fn an_inline_enable_the_peer_refuses_is_a_failed_inside_bound() {
    let peer = FakePeer::spawn(PeerConfig { offer_sasl2: true, refuse_enable: true, ..PeerConfig::default() });
    let mut c = tcp(&peer);
    c.open();
    let success = c.sasl2_scram("<bind xmlns='urn:xmpp:bind:0'><enable xmlns='urn:xmpp:sm:3'/></bind>");
    assert!(success.contains("<bound xmlns='urn:xmpp:bind:0'><failed xmlns='urn:xmpp:sm:3'/></bound>"), "{success}");
    assert!(success.contains("<authorization-identifier>me@example.test/peer-res</authorization-identifier>"));
}

#[test]
fn a_refused_inline_resume_of_a_known_session_reports_what_it_handled() {
    let peer = FakePeer::spawn(PeerConfig { offer_sasl2: true, refuse_resume: true, ..PeerConfig::default() });
    let mut c = tcp(&peer);
    c.open();
    let success = c.sasl2_scram("<bind xmlns='urn:xmpp:bind:0'><enable xmlns='urn:xmpp:sm:3'/></bind>");
    assert!(success.contains("<enabled xmlns='urn:xmpp:sm:3' id='sid-1' resume='true'/>"), "{success}");
    c.send("<message xmlns='jabber:client' id='m1'/>");
    assert!(peer.expect_stanza(T).is_some());
    // Gone without a footer: the peer keeps the session.
    drop(c);
    assert!(peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some());
    let mut c = tcp(&peer);
    c.open();
    let success = c.sasl2_scram("<resume xmlns='urn:xmpp:sm:3' previd='sid-1' h='0'/>");
    assert!(success.contains("<failed xmlns='urn:xmpp:sm:3' h='1'><item-not-found"), "{success}");
}

#[test]
fn a_token_bound_to_the_certificate_signs_in_over_direct_tls() {
    let id = identity();
    let peer = FakePeer::spawn(PeerConfig {
        domain: "localhost".into(),
        transport: PeerTransport::DirectTls,
        tls: Some(id.clone()),
        offer_sasl2: true,
        offer_fast: true,
        fast_tokens: vec!["tok".into()],
        ..PeerConfig::default()
    });
    let tcp = TcpStream::connect(peer.addr).unwrap();
    tcp.set_read_timeout(Some(T)).unwrap();
    // The transport's trust setup, and rustls's own stream over it (what the
    // private wrap_tls makes; it was public only while the HTTP client used it).
    let cfg = tls_config(&TlsTrust { extra_roots: vec![id.cert_der.clone()], ..Default::default() }).unwrap();
    let conn = rustls::ClientConnection::new(cfg, "localhost".try_into().unwrap()).unwrap();
    let tls = rustls::StreamOwned::new(conn, tcp);
    let mut c = Raw { s: tls, got: Vec::new() };
    let feats = c.open();
    assert!(feats.contains("<mechanism>HT-SHA-256-ENDP</mechanism>"), "{feats}");
    // RFC 5929 tls-server-end-point: the certificate's SHA-256.
    let endp = Sha256::hash(&id.cert_der);
    let mut initial = b"me\0".to_vec();
    initial.extend(ht_initiator("tok", &endp));
    c.authenticate("HT-SHA-256-ENDP", &initial, "<bind xmlns='urn:xmpp:bind:0'/>");
    let success = c.until("</success>");
    assert!(success.contains("<authorization-identifier>me@localhost/peer-res</authorization-identifier>"), "{success}");
}

// ---------------------------------------------------------------------------
// WebSocket

fn ws_client(
    peer: &FakePeer,
) -> tungstenite::WebSocket<TcpStream> {
    use tungstenite::client::IntoClientRequest;
    let mut req = format!("ws://127.0.0.1:{}/xmpp-websocket", peer.addr.port()).into_client_request().unwrap();
    req.headers_mut().insert("Sec-WebSocket-Protocol", tungstenite::http::HeaderValue::from_static("xmpp"));
    let tcp = TcpStream::connect(peer.addr).unwrap();
    tcp.set_read_timeout(Some(T)).unwrap();
    let (ws, _) = tungstenite::client(req, tcp).unwrap();
    ws
}

fn text(ws: &mut tungstenite::WebSocket<TcpStream>) -> String {
    loop {
        match ws.read().unwrap() {
            tungstenite::Message::Text(t) => return t.to_string(),
            tungstenite::Message::Pong(_) | tungstenite::Message::Ping(_) => {}
            other => panic!("expected a text frame, got {other:?}"),
        }
    }
}

fn ws_open(ws: &mut tungstenite::WebSocket<TcpStream>) {
    ws.send(tungstenite::Message::Text(
        "<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' to='example.test' version='1.0'/>".into(),
    ))
    .unwrap();
    assert!(text(ws).starts_with("<open "));
    assert!(text(ws).starts_with("<stream:features"));
}

#[test]
fn a_websocket_peer_reads_binary_frames_passes_pings_and_refuses_two_elements_in_one_frame() {
    let peer = FakePeer::spawn(PeerConfig { transport: PeerTransport::WebSocket { secure: false }, ..PeerConfig::default() });
    let mut ws = ws_client(&peer);
    ws_open(&mut ws);
    ws.send(tungstenite::Message::Binary(b"<message xmlns='jabber:client' id='bin'/>".to_vec().into())).unwrap();
    assert_eq!(peer.expect_stanza(T).and_then(|el| el.attr("id").map(str::to_owned)).as_deref(), Some("bin"));
    // A Ping of the client's own is answered by the WebSocket layer and is
    // not the stream.
    ws.send(tungstenite::Message::Ping(b"p".to_vec().into())).unwrap();
    match ws.read().unwrap() {
        tungstenite::Message::Pong(p) => assert_eq!(&p[..], b"p"),
        other => panic!("expected the Pong, got {other:?}"),
    }
    // RFC 7395 §3.4: one element per frame.
    ws.send(tungstenite::Message::Text(
        "<message xmlns='jabber:client' id='a'/><message xmlns='jabber:client' id='b'/>".into(),
    ))
    .unwrap();
    let err = text(&mut ws);
    assert!(err.contains("<not-well-formed xmlns='urn:ietf:params:xml:ns:xmpp-streams'/>"), "{err}");
    assert_eq!(text(&mut ws), "<close xmlns='urn:ietf:params:xml:ns:xmpp-framing'/>");
}

#[test]
fn a_websocket_close_frame_from_the_client_ends_the_connection() {
    let peer = FakePeer::spawn(PeerConfig { transport: PeerTransport::WebSocket { secure: false }, ..PeerConfig::default() });
    let mut ws = ws_client(&peer);
    ws_open(&mut ws);
    ws.close(None).unwrap();
    assert!(peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some());
    assert!(!peer.drain().iter().any(|e| matches!(e, PeerEvent::FooterReceived)), "a Close frame is no <close/>");
}

#[test]
fn a_websocket_frame_that_breaks_the_protocol_ends_the_connection() {
    let peer = FakePeer::spawn(PeerConfig { transport: PeerTransport::WebSocket { secure: false }, ..PeerConfig::default() });
    let mut ws = ws_client(&peer);
    ws_open(&mut ws);
    // RFC 6455 §5.1: a client masks every frame. This one is not masked.
    ws.get_mut().write_all(&[0x81, 0x01, b'x']).unwrap();
    assert!(peer.wait_for(T, |e| matches!(e, PeerEvent::Closed)).is_some());
    assert!(!peer.drain().iter().any(|e| matches!(e, PeerEvent::Stanza(_))));
}
