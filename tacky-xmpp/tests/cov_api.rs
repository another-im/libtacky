//! The host's vocabulary in `api`: how an endpoint names itself in the log
//! and which framing it implies. No I/O.

use tacky_xmpp::api::Endpoint;
use tacky_xmpp::xmlstream::Framing;

#[test]
fn every_endpoint_names_itself_the_way_the_log_reads_it() {
    let host = || "xmpp.example.test".to_owned();
    assert_eq!(Endpoint::StartTls { host: host(), port: 5222 }.to_string(), "starttls xmpp.example.test:5222");
    assert_eq!(Endpoint::DirectTls { host: host(), port: 5223 }.to_string(), "direct-tls xmpp.example.test:5223");
    assert_eq!(
        Endpoint::WebSocket { url: "wss://example.test/xmpp-websocket".into() }.to_string(),
        "websocket wss://example.test/xmpp-websocket"
    );
    assert_eq!(Endpoint::Srv.to_string(), "srv");
}

#[test]
fn only_a_websocket_is_framed_and_every_tcp_endpoint_is_one_document() {
    let host = || "xmpp.example.test".to_owned();
    assert_eq!(Endpoint::WebSocket { url: "wss://example.test/ws".into() }.framing(), Framing::Framed);
    assert_eq!(Endpoint::StartTls { host: host(), port: 5222 }.framing(), Framing::Open);
    assert_eq!(Endpoint::DirectTls { host: host(), port: 5223 }.framing(), Framing::Open);
    // Not resolved yet, but whatever SRV yields is TCP of one kind or the other.
    assert_eq!(Endpoint::Srv.framing(), Framing::Open);
}

/// The FAST token and the resume id are credentials (§4.11), and the events
/// and the resume that carry them derived `Debug`, so a host logging one with
/// `{:?}` wrote the secret into its log. They print `<redacted>` now; the
/// rest reads as before.
#[test]
fn debug_forms_of_the_events_and_the_resume_never_carry_a_token_or_a_resume_id() {
    let api = tacky_xmpp::api::Event::FastTokenIssued {
        token: "s3cret-token".into(),
        expiry: Some("2026-10-01T00:00:00Z".into()),
        mechanism: "HT-SHA-256-NONE".into(),
    };
    let stream = tacky_xmpp::stream::Event::FastTokenIssued {
        token: "s3cret-token".into(),
        expiry: None,
        mechanism: "HT-SHA-256-NONE".into(),
    };
    let resume = tacky_xmpp::stream::Resume { id: "s3cret-resume".into(), inbound_h: 4, sent_h: 5 };
    for shown in [format!("{api:?}"), format!("{stream:?}"), format!("{resume:?}")] {
        assert!(!shown.contains("s3cret"), "{shown}");
        assert!(shown.contains("<redacted>"), "{shown}");
    }
    assert!(format!("{api:?}").contains("HT-SHA-256-NONE"));
    assert_eq!(format!("{resume:?}"), "Resume { id: \"<redacted>\", inbound_h: 4, sent_h: 5 }");
    let ready = tacky_xmpp::api::Event::Ready { jid: None, resumed: true, features: vec![], inline: vec![] };
    assert_eq!(format!("{ready:?}"), "Ready { jid: None, resumed: true, features: [], inline: [] }");
}
