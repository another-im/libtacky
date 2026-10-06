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

/// Every event's `Debug` form names the variant and its fields, the way a
/// host's `{:?}` log line reads it; the FAST token stays `<redacted>` and the
/// console's text is left out for its size.
#[test]
fn every_event_prints_its_variant_and_fields_in_debug_form() {
    use std::time::Duration;
    use tacky_xmpp::api::Event;
    use tacky_xmpp::Stanza;
    let stanza = || -> Stanza { "<message xmlns='jabber:client' id='m1'/>".parse().unwrap() };
    let cases: Vec<(Event, &[&str])> = vec![
        (Event::State("connecting"), &["State(\"connecting\")"]),
        (
            Event::FastTokenRejected { condition: Some("credentials-expired".into()), token: Some("s3cret".into()) },
            &["FastTokenRejected", "condition: Some(\"credentials-expired\")", "token: \"<redacted>\""],
        ),
        (
            Event::FastTokenUsed { count: 3, token: "s3cret".into() },
            &["FastTokenUsed { count: 3, token: \"<redacted>\" }"],
        ),
        (
            Event::OAuthTokenRejected { condition: "not-authorized".into() },
            &["OAuthTokenRejected { condition: \"not-authorized\" }"],
        ),
        (
            Event::OAuthDiscovery { url: "https://auth.example.test/".into(), scope: "xmpp".into() },
            &["OAuthDiscovery", "url: \"https://auth.example.test/\"", "scope: \"xmpp\""],
        ),
        (Event::Stanza { h: 7, stanza: stanza() }, &["Stanza", "h: 7", "stanza:", "m1"]),
        (Event::Acked(vec![stanza()]), &["Acked([", "m1"]),
        (
            Event::ConnError {
                reason: "refused".into(),
                condition: Some("remote-server-not-found".into()),
                retry_in: Duration::from_secs(2),
            },
            &["ConnError", "reason: \"refused\"", "condition: Some(\"remote-server-not-found\")", "retry_in: 2s"],
        ),
        (
            Event::Disconnected { reason: "closed".into(), condition: None },
            &["Disconnected { reason: \"closed\", condition: None }"],
        ),
        (
            Event::AuthError { reason: "bad password".into(), condition: Some("not-authorized".into()), relink: false },
            &["AuthError { reason: \"bad password\", condition: Some(\"not-authorized\"), relink: false }"],
        ),
        (Event::Log { level: "info", text: "dialling".into() }, &["Log { level: \"info\", text: \"dialling\" }"]),
        (Event::Console { dir: "in", xml: "<presence/>".into(), bytes: 11 }, &["Console { dir: \"in\", bytes: 11 }"]),
    ];
    for (event, wants) in cases {
        let shown = format!("{event:?}");
        for want in wants {
            assert!(shown.contains(want), "{shown} lacks {want}");
        }
        assert!(!shown.contains("s3cret"), "{shown}");
        assert!(!shown.contains("<presence/>"), "{shown}");
    }
}

/// The two redirects print what a host shows: where the server sends it.
#[test]
fn the_redirect_errors_say_where_the_server_sends_the_client() {
    use tacky_xmpp::error::Error;
    assert_eq!(
        Error::SeeOtherHost("[2001:db8::1]:5223".into()).to_string(),
        "stream error: see-other-host: [2001:db8::1]:5223"
    );
    assert_eq!(
        Error::SeeOtherUri("wss://other.example.test/ws".into()).to_string(),
        "the server redirects to wss://other.example.test/ws"
    );
}
