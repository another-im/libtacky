//! The in-process peer driven by hand, for what this crate's client never
//! sends it: a second `<starttls/>`, an `<open/>` where none is due, OAuth
//! tokens it does not know over RFC 6120 SASL and SASL2, an OAuth login that
//! asks for no inline bind, and XEP-0480 upgrade tasks answered with the
//! right hash (SCRAM-SHA-1's included) and with a wrong one. A plain TCP
//! peer counts as encrypted enough to authenticate on, so the script is a
//! socket and a few strings; SCRAM's client side is the `sasl` crate's.

use std::io::{Read, Write};
use std::net::TcpStream;
use std::time::Duration;

use base64::Engine;
use base64::prelude::BASE64_STANDARD;
use sasl::client::Mechanism;
use sasl::client::mechanisms::Scram;
use sasl::common::scram::{ScramProvider, Sha1, Sha256};
use sasl::common::{ChannelBinding, Password};
use tacky_xmpp::fakepeer::{FakePeer, PeerConfig, PeerEvent, PeerTransport};

const T: Duration = Duration::from_secs(10);
const TLS: &str = "urn:ietf:params:xml:ns:xmpp-tls";
const SASL: &str = "urn:ietf:params:xml:ns:xmpp-sasl";
const SASL2: &str = "urn:xmpp:sasl:2";
const UPGRADE: &str = "urn:xmpp:sasl:upgrade:0";
const SCRAM_UPGRADE: &str = "urn:xmpp:scram-upgrade:0";

/// A client socket to the peer and what it has said and not yet been
/// waited past.
struct Raw {
    tcp: TcpStream,
    seen: String,
}

impl Raw {
    /// Connect and open the stream, up to the end of the first features.
    fn open(peer: &FakePeer) -> Self {
        let tcp = TcpStream::connect(peer.addr).unwrap();
        tcp.set_read_timeout(Some(T)).unwrap();
        let mut raw = Self { tcp, seen: String::new() };
        raw.send(
            "<?xml version='1.0'?><stream:stream xmlns='jabber:client' \
             xmlns:stream='http://etherx.jabber.org/streams' to='example.test' version='1.0'>",
        );
        raw.wait_for("</stream:features>");
        raw
    }

    fn send(&mut self, xml: &str) {
        self.tcp.write_all(xml.as_bytes()).unwrap();
    }

    /// Everything up to and including `needle`, once it has arrived.
    fn wait_for(&mut self, needle: &str) -> String {
        loop {
            if let Some(at) = self.seen.find(needle) {
                return self.seen.drain(..at + needle.len()).collect();
            }
            let mut buf = [0u8; 4096];
            let n = self.tcp.read(&mut buf).unwrap();
            assert!(n > 0, "the peer hung up before {needle:?}; it said {:?}", self.seen);
            self.seen.push_str(std::str::from_utf8(&buf[..n]).unwrap());
        }
    }

    /// The text of the element `open ... close` the peer sends next.
    fn text_of(&mut self, open: &str, close: &str) -> String {
        let got = self.wait_for(close);
        let start = got.find(open).unwrap_or_else(|| panic!("no {open:?} in {got:?}")) + open.len();
        got[start..got.len() - close.len()].to_owned()
    }
}

/// An X-OAUTH2 initial response for `me`, base64.
fn x_oauth2(token: &str) -> String {
    BASE64_STANDARD.encode(format!("\0me\0{token}"))
}

/// A second `<starttls/>` on a connection that is already TLS (or, as
/// here, counts as such) is refused with `<failure/>`, and the stream goes
/// on: SASL is still offered and answered.
#[test]
fn starttls_on_a_connection_that_has_had_it_is_refused() {
    let peer = FakePeer::spawn(PeerConfig::default());
    let mut raw = Raw::open(&peer);
    raw.send(&format!("<starttls xmlns='{TLS}'/>"));
    raw.wait_for(&format!("<failure xmlns='{TLS}'/>"));
    raw.send(&format!("<auth xmlns='{SASL}' mechanism='NOPE'/>"));
    raw.wait_for(&format!("<failure xmlns='{SASL}'><invalid-mechanism/></failure>"));
}

/// An `<open/>` where none is due -- the features are out and the peer
/// waits for SASL -- is passed over, and the negotiation goes on from where
/// it was: the next frame is the answer to the `<auth/>`, not a second set
/// of features.
#[test]
fn an_open_where_none_is_due_is_passed_over() {
    use tungstenite::client::IntoClientRequest;
    let peer = FakePeer::spawn(PeerConfig { transport: PeerTransport::WebSocket { secure: false }, ..PeerConfig::default() });
    let mut req = peer.ws_url().into_client_request().unwrap();
    req.headers_mut().insert("Sec-WebSocket-Protocol", "xmpp".parse().unwrap());
    let (mut ws, _) = tungstenite::connect(req).unwrap();
    let open = "<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' to='example.test' version='1.0'/>";
    ws.send(tungstenite::Message::Text(open.into())).unwrap();
    let mut frames = Vec::new();
    for _ in 0..2 {
        frames.push(ws.read().unwrap().into_text().unwrap().as_str().to_owned());
    }
    assert!(frames[0].starts_with("<open ") && frames[1].starts_with("<stream:features"), "{frames:?}");
    ws.send(tungstenite::Message::Text(open.into())).unwrap();
    ws.send(tungstenite::Message::Text(format!("<auth xmlns='{SASL}' mechanism='NOPE'/>").into())).unwrap();
    let answer = ws.read().unwrap().into_text().unwrap();
    assert_eq!(answer.as_str(), format!("<failure xmlns='{SASL}'><invalid-mechanism/></failure>"));
}

/// An X-OAUTH2 token the peer does not know is refused over RFC 6120
/// SASL, as ejabberd refuses it: `not-authorized`, no challenge.
#[test]
fn an_unknown_x_oauth2_token_is_refused_over_rfc_6120_sasl() {
    let peer = FakePeer::spawn(PeerConfig {
        offer_oauth: vec!["X-OAUTH2".into()],
        oauth_tokens: vec!["good".into()],
        ..PeerConfig::default()
    });
    let mut raw = Raw::open(&peer);
    raw.send(&format!("<auth xmlns='{SASL}' mechanism='X-OAUTH2'>{}</auth>", x_oauth2("stale")));
    raw.wait_for(&format!("<failure xmlns='{SASL}'><not-authorized/></failure>"));
    let ev = peer.wait_for(T, |e| matches!(e, PeerEvent::OAuth { .. }));
    assert!(matches!(&ev, Some(PeerEvent::OAuth { token, .. }) if token == "stale"), "{ev:?}");
}

/// Over SASL2, an X-OAUTH2 token the peer does not know is refused and
/// the offer stands; the known one then signs in, and with no inline bind
/// asked for, the post-authentication features follow the `<success/>`.
#[test]
fn over_sasl2_an_unknown_x_oauth2_token_is_refused_and_a_known_one_is_followed_by_the_features() {
    let peer = FakePeer::spawn(PeerConfig {
        offer_sasl2: true,
        offer_oauth: vec!["X-OAUTH2".into()],
        oauth_tokens: vec!["good".into()],
        ..PeerConfig::default()
    });
    let mut raw = Raw::open(&peer);
    let authenticate = |token: &str| {
        format!(
            "<authenticate xmlns='{SASL2}' mechanism='X-OAUTH2'><initial-response>{}</initial-response></authenticate>",
            x_oauth2(token)
        )
    };
    raw.send(&authenticate("stale"));
    raw.wait_for(&format!("<failure xmlns='{SASL2}'><not-authorized xmlns='{SASL}'/></failure>"));
    raw.send(&authenticate("good"));
    raw.wait_for(&format!("<success xmlns='{SASL2}'>"));
    raw.wait_for("</success>");
    let feats = raw.wait_for("</stream:features>");
    assert!(feats.contains("<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>"), "{feats}");
}

/// A SCRAM-SHA-256 login over SASL2 that asks for the `task` upgrade, up
/// to the salt the peer hands it: the salt, decoded.
fn scram_up_to_the_task(raw: &mut Raw, task: &str) -> Vec<u8> {
    let mut scram = Scram::<Sha256>::new("me", "secret", ChannelBinding::None).unwrap();
    raw.send(&format!(
        "<authenticate xmlns='{SASL2}' mechanism='SCRAM-SHA-256'><initial-response>{}</initial-response>\
         <upgrade xmlns='{UPGRADE}'>{task}</upgrade></authenticate>",
        BASE64_STANDARD.encode(scram.initial())
    ));
    let challenge = raw.text_of(&format!("<challenge xmlns='{SASL2}'>"), "</challenge>");
    let response = scram.response(&BASE64_STANDARD.decode(challenge).unwrap()).unwrap();
    raw.send(&format!("<response xmlns='{SASL2}'>{}</response>", BASE64_STANDARD.encode(response)));
    let cont = raw.wait_for("</continue>");
    assert!(cont.contains(&format!("<task>{task}</task>")), "{cont}");
    raw.send(&format!("<next xmlns='{SASL2}' task='{task}'/>"));
    let salt = raw.text_of("iterations='4096'>", "</salt>");
    BASE64_STANDARD.decode(salt).unwrap()
}

fn task_data(hash: &[u8]) -> String {
    format!(
        "<task-data xmlns='{SASL2}'><hash xmlns='{SCRAM_UPGRADE}'>{}</hash></task-data>",
        BASE64_STANDARD.encode(hash)
    )
}

/// XEP-0480 to SCRAM-SHA-1: the salted password under SHA-1 is the one the
/// peer computes, the login succeeds, and the features follow it.
#[test]
fn a_scram_sha_1_upgrade_with_the_right_hash_signs_in() {
    let peer = FakePeer::spawn(PeerConfig {
        offer_sasl2: true,
        offer_upgrades: vec!["UPGR-SCRAM-SHA-1".into()],
        ..PeerConfig::default()
    });
    let mut raw = Raw::open(&peer);
    let salt = scram_up_to_the_task(&mut raw, "UPGR-SCRAM-SHA-1");
    raw.send(&task_data(&Sha1::derive(&Password::Plain("secret".into()), &salt, 4096).unwrap()));
    raw.wait_for(&format!("<success xmlns='{SASL2}'>"));
    raw.wait_for("</stream:features>");
    let ev = peer.wait_for(T, |e| matches!(e, PeerEvent::Upgraded { .. }));
    assert!(matches!(&ev, Some(PeerEvent::Upgraded { task, ok: true }) if task == "UPGR-SCRAM-SHA-1"), "{ev:?}");
}

/// A hash that is not the salted password -- here the one of another
/// password -- fails the login with `malformed-request`, and the offer
/// stands for another try.
#[test]
fn an_upgrade_answered_with_the_wrong_hash_fails_the_login() {
    let peer = FakePeer::spawn(PeerConfig {
        offer_sasl2: true,
        offer_upgrades: vec!["UPGR-SCRAM-SHA-256".into()],
        ..PeerConfig::default()
    });
    let mut raw = Raw::open(&peer);
    let salt = scram_up_to_the_task(&mut raw, "UPGR-SCRAM-SHA-256");
    raw.send(&task_data(&Sha256::derive(&Password::Plain("not-secret".into()), &salt, 4096).unwrap()));
    raw.wait_for(&format!("<failure xmlns='{SASL2}'><malformed-request xmlns='{SASL}'/></failure>"));
    let ev = peer.wait_for(T, |e| matches!(e, PeerEvent::Upgraded { .. }));
    assert!(matches!(&ev, Some(PeerEvent::Upgraded { task, ok: false }) if task == "UPGR-SCRAM-SHA-256"), "{ev:?}");
    // Back at the offer: a bad mechanism is answered as one.
    raw.send(&format!("<authenticate xmlns='{SASL2}' mechanism='NOPE'/>"));
    raw.wait_for(&format!("<failure xmlns='{SASL2}'>"));
}
