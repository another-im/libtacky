//! Stream negotiation's refusals, its tolerance of stray input, and the
//! builder options the transcripts in `negotiate.rs` and `sasl2_stream.rs`
//! do not reach. Sans-io throughout: canned server bytes in, the client's
//! bytes and events out.
//!
//! PLAIN over a stream declared encrypted keeps the SASL exchanges
//! deterministic, as in `sasl2_stream.rs`.

use tacky_xmpp::auth::{Credentials, FastToken};
use tacky_xmpp::error::Error;
use tacky_xmpp::stream::{Event, Mode, State, Stream};
use tacky_xmpp::xmlstream::Framing;
use minidom::Element;
use sasl::common::ChannelBinding;

const TLS: &str = "urn:ietf:params:xml:ns:xmpp-tls";
const SASL: &str = "urn:ietf:params:xml:ns:xmpp-sasl";
const SASL2: &str = "urn:xmpp:sasl:2";
const BIND: &str = "urn:ietf:params:xml:ns:xmpp-bind";
const BIND2: &str = "urn:xmpp:bind:0";
const SM: &str = "urn:xmpp:sm:3";
const FAST: &str = "urn:xmpp:fast:0";
const CSI: &str = "urn:xmpp:csi:0";
const STREAMS: &str = "http://etherx.jabber.org/streams";

fn creds() -> Credentials {
    Credentials::new("me", "secret")
}

fn header() -> String {
    format!(
        "<?xml version='1.0'?><stream:stream id='s1' from='example.com' version='1.0' \
         xmlns='jabber:client' xmlns:stream='{STREAMS}'>"
    )
}

fn features(inner: &str) -> String {
    format!("{}<stream:features>{inner}</stream:features>", header())
}

/// Feed `bytes` and poll until the stream wants more or fails; the events
/// come back in order, the failure (if any) beside them.
fn pump(s: &mut Stream, bytes: &str) -> (Vec<Event>, Option<Error>) {
    s.feed(bytes.as_bytes());
    let mut events = Vec::new();
    loop {
        match s.poll() {
            Ok(Some(ev)) => events.push(ev),
            Ok(None) => return (events, None),
            Err(e) => return (events, Some(e)),
        }
    }
}

fn out(s: &mut Stream) -> String {
    String::from_utf8(s.take_output()).unwrap()
}

/// An encrypted client stream past SASL, as `with_authenticated` leaves it.
fn authenticated() -> Stream {
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_encrypted(true)
        .with_authenticated();
    let _ = s.take_output();
    s
}

/// The bound, SM-enabled client stream every Active-state test starts from.
fn active() -> Stream {
    let mut s = authenticated();
    let (ev, err) = pump(&mut s, &features(&format!("<bind xmlns='{BIND}'/><sm xmlns='{SM}'/>")));
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    let (ev, err) = pump(
        &mut s,
        &format!(
            "<iq type='result' id='bind'><bind xmlns='{BIND}'><jid>me@example.com/r</jid></bind></iq>\
             <enabled xmlns='{SM}' id='sm-1' resume='true'/>"
        ),
    );
    assert!(err.is_none(), "{err:?}");
    assert!(matches!(ev.as_slice(), [Event::Ready { resumed: false, .. }]), "{ev:?}");
    let _ = s.take_output();
    s
}

// ---------------------------------------------------------------------------
// Refusals

#[test]
fn a_refused_starttls_ends_the_negotiation() {
    let mut s = Stream::new(Framing::Open, "example.com", creds());
    let _ = s.take_output();
    let (_, err) = pump(&mut s, &features(&format!("<starttls xmlns='{TLS}'/>")));
    assert!(err.is_none());
    assert!(out(&mut s).contains("<starttls"));
    assert_eq!(s.state(), State::StartTls);
    let (ev, err) = pump(&mut s, &format!("<failure xmlns='{TLS}'/>"));
    assert!(ev.is_empty());
    match err {
        Some(Error::Negotiation(m)) => assert!(m.contains("STARTTLS refused"), "{m}"),
        other => panic!("expected a negotiation failure, got {other:?}"),
    }
}

#[test]
fn authenticated_features_with_nothing_usable_are_refused() {
    let mut s = authenticated();
    let (_, err) = pump(&mut s, &features(&format!("<csi xmlns='{CSI}'/>")));
    match err {
        Some(Error::Negotiation(m)) => assert!(m.contains("no usable stream features"), "{m}"),
        other => panic!("expected a negotiation failure, got {other:?}"),
    }
}

#[test]
fn a_sasl2_password_failure_is_a_sasl_failure_with_its_condition() {
    let mut s = Stream::new(Framing::Open, "example.com", creds()).with_encrypted(true);
    let _ = s.take_output();
    let (_, err) = pump(
        &mut s,
        &features(&format!("<authentication xmlns='{SASL2}'><mechanism>PLAIN</mechanism></authentication>")),
    );
    assert!(err.is_none(), "{err:?}");
    assert!(out(&mut s).contains("<authenticate"));
    let (ev, err) = pump(
        &mut s,
        &format!("<failure xmlns='{SASL2}'><not-authorized xmlns='{SASL}'/></failure>"),
    );
    assert!(ev.is_empty(), "no token was presented, so none is reported rejected: {ev:?}");
    match err {
        Some(Error::SaslFailure(c)) => assert_eq!(c, "not-authorized"),
        other => panic!("expected a SASL failure, got {other:?}"),
    }
}

#[test]
fn sasl2_with_no_password_and_no_token_says_so() {
    let mut s = Stream::new(Framing::Open, "example.com", Credentials::new("me", "")).with_encrypted(true);
    let _ = s.take_output();
    let (_, err) = pump(
        &mut s,
        &features(&format!("<authentication xmlns='{SASL2}'><mechanism>PLAIN</mechanism></authentication>")),
    );
    match err {
        Some(Error::Auth(m)) => assert_eq!(m, "no password and no FAST token"),
        other => panic!("expected an auth failure, got {other:?}"),
    }
    assert!(!out(&mut s).contains("<authenticate"), "nothing is sent without a credential");
}

#[test]
fn a_component_handshake_answered_with_anything_else_is_refused() {
    let mut s = Stream::new(Framing::Open, "gw.example.com", Credentials::new("", "hunter2"))
        .with_mode(Mode::Component);
    let _ = s.take_output();
    let (_, err) = pump(
        &mut s,
        "<?xml version='1.0'?><stream:stream from='gw.example.com' id='s1' \
         xmlns='jabber:component:accept' xmlns:stream='http://etherx.jabber.org/streams'>",
    );
    assert!(err.is_none());
    assert!(out(&mut s).contains("<handshake>"));
    // Features to a component carry nothing it negotiates: passed over.
    let (ev, err) = pump(&mut s, "<stream:features/>");
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    assert_eq!(s.state(), State::Handshaking);
    let (_, err) = pump(&mut s, "<message to='x'/>");
    match err {
        Some(Error::Negotiation(m)) => {
            assert!(m.contains("unexpected <message/> during component handshake"), "{m}")
        }
        other => panic!("expected a negotiation failure, got {other:?}"),
    }
}

#[test]
fn an_ack_too_high_on_a_websocket_stream_is_answered_with_a_framed_stream_error() {
    let mut s = Stream::new(Framing::Framed, "example.com", creds())
        .with_encrypted(true)
        .with_authenticated();
    let _ = s.take_frames();
    let (ev, err) = pump(
        &mut s,
        &format!(
            "<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' from='example.com' id='s1' version='1.0'/>\
             <stream:features xmlns:stream='{STREAMS}'><bind xmlns='{BIND}'/><sm xmlns='{SM}'/></stream:features>"
        ),
    );
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    let (ev, err) = pump(
        &mut s,
        &format!(
            "<iq xmlns='jabber:client' type='result' id='bind'><bind xmlns='{BIND}'><jid>me@example.com/r</jid></bind></iq>"
        ),
    );
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    let (ev, err) = pump(&mut s, &format!("<enabled xmlns='{SM}' id='sm-1' resume='true'/>"));
    assert!(matches!(ev.as_slice(), [Event::Ready { .. }]) && err.is_none(), "{ev:?} {err:?}");
    let _ = s.take_frames();

    // Nothing was sent, so any positive h is past the send count.
    let (_, err) = pump(&mut s, &format!("<a xmlns='{SM}' h='3'/>"));
    match err {
        Some(Error::Stream { condition, .. }) => assert_eq!(condition, "undefined-condition"),
        other => panic!("expected a stream error, got {other:?}"),
    }
    let frames: Vec<String> = s.take_frames().into_iter().map(|f| String::from_utf8(f).unwrap()).collect();
    let error = frames.iter().find(|f| f.contains("handled-count-too-high")).expect("our stream error");
    // One frame, one document: the namespace is spelled out on the element,
    // not inherited from a `<stream:stream>` that a WebSocket never has.
    assert!(error.starts_with(&format!("<error xmlns='{STREAMS}'>")), "{error}");
    assert!(error.contains("h='3' send-count='0'"), "{error}");
}

// ---------------------------------------------------------------------------
// Stray input is passed over

#[test]
fn an_element_before_the_features_is_passed_over() {
    let mut s = authenticated();
    let (ev, err) = pump(&mut s, &format!("{}<message from='x'/>", header()));
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    assert_eq!(s.state(), State::Features);
    let (_, err) = pump(&mut s, &format!("<stream:features><bind xmlns='{BIND}'/></stream:features>"));
    assert!(err.is_none());
    assert_eq!(s.state(), State::Binding);
}

#[test]
fn an_element_while_waiting_for_the_tls_handshake_is_passed_over() {
    let mut s = Stream::new(Framing::Open, "example.com", creds());
    let _ = s.take_output();
    let _ = pump(&mut s, &features(&format!("<starttls xmlns='{TLS}'/>")));
    let (ev, _) = pump(&mut s, &format!("<proceed xmlns='{TLS}'/>"));
    assert!(matches!(ev.as_slice(), [Event::UpgradeTls]), "{ev:?}");
    assert_eq!(s.state(), State::AwaitingTls);
    let (ev, err) = pump(&mut s, "<message from='x'/>");
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    assert_eq!(s.state(), State::AwaitingTls);
}

#[test]
fn an_unrelated_element_during_sasl_is_passed_over() {
    let mut s = Stream::new(Framing::Open, "example.com", creds()).with_encrypted(true);
    let _ = s.take_output();
    let _ = pump(&mut s, &features(&format!("<mechanisms xmlns='{SASL}'><mechanism>PLAIN</mechanism></mechanisms>")));
    assert_eq!(s.state(), State::Authenticating);
    let (ev, err) = pump(&mut s, "<message from='x'/>");
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    assert_eq!(s.state(), State::Authenticating);
    let (_, err) = pump(&mut s, &format!("<success xmlns='{SASL}'/>"));
    assert!(err.is_none());
    assert_eq!(s.state(), State::Opening, "a SASL success restarts the stream");
}

#[test]
fn an_unrelated_element_during_sasl2_is_passed_over() {
    let mut s = Stream::new(Framing::Open, "example.com", creds()).with_encrypted(true);
    let _ = s.take_output();
    let _ = pump(
        &mut s,
        &features(&format!("<authentication xmlns='{SASL2}'><mechanism>PLAIN</mechanism></authentication>")),
    );
    let (ev, err) = pump(&mut s, "<message from='x'/>");
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    assert_eq!(s.state(), State::Authenticating);
}

#[test]
fn a_non_iq_while_binding_and_an_unknown_element_while_enabling_are_passed_over() {
    let mut s = authenticated();
    let _ = pump(&mut s, &features(&format!("<bind xmlns='{BIND}'/><sm xmlns='{SM}'/>")));
    assert_eq!(s.state(), State::Binding);
    let (ev, err) = pump(&mut s, "<message from='x'/>");
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    assert_eq!(s.state(), State::Binding);
    let _ = pump(
        &mut s,
        &format!("<iq type='result' id='bind'><bind xmlns='{BIND}'><jid>me@example.com/r</jid></bind></iq>"),
    );
    assert_eq!(s.state(), State::EnablingSm);
    let (ev, err) = pump(&mut s, &format!("<r xmlns='{SM}'/>"));
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    assert_eq!(s.state(), State::EnablingSm);
    let (ev, _) = pump(&mut s, &format!("<enabled xmlns='{SM}' id='sm-1' resume='true'/>"));
    assert!(matches!(ev.as_slice(), [Event::Ready { .. }]), "{ev:?}");
}

#[test]
fn an_element_after_close_is_passed_over() {
    let mut s = active();
    s.close();
    assert_eq!(s.state(), State::Closed);
    let (ev, err) = pump(&mut s, "<message from='x'/>");
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
}

#[test]
fn features_announced_on_an_active_stream_update_what_is_offered() {
    let mut s = active();
    assert!(!s.csi_offered());
    let (ev, err) = pump(&mut s, &format!("<stream:features><csi xmlns='{CSI}'/></stream:features>"));
    assert!(ev.is_empty() && err.is_none(), "features are not a stanza: {ev:?} {err:?}");
    assert!(s.csi_offered());
    assert!(s.set_csi(false));
    assert!(out(&mut s).contains("<inactive"));
}

// ---------------------------------------------------------------------------
// Builder options

#[test]
fn a_resource_is_escaped_in_the_bind_request() {
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_encrypted(true)
        .with_authenticated()
        .with_resource("a&b'c<d>\"e");
    let _ = s.take_output();
    let _ = pump(&mut s, &features(&format!("<bind xmlns='{BIND}'/>")));
    let bind = out(&mut s);
    assert!(
        bind.contains("<resource>a&amp;b&apos;c&lt;d&gt;&quot;e</resource>"),
        "{bind}"
    );
}

#[test]
fn the_software_name_goes_in_the_user_agent_and_the_bind_tag() {
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_encrypted(true)
        .with_software("Tacky Test");
    let _ = s.take_output();
    let _ = pump(
        &mut s,
        &features(&format!(
            "<authentication xmlns='{SASL2}'><mechanism>PLAIN</mechanism>\
             <inline><bind xmlns='{BIND2}'/></inline></authentication>"
        )),
    );
    let auth: Element = out(&mut s).parse().unwrap();
    let ua = auth.get_child("user-agent", SASL2).expect("user-agent");
    assert_eq!(ua.get_child("software", SASL2).unwrap().text(), "Tacky Test");
    let bind = auth.get_child("bind", BIND2).expect("bind 2");
    assert_eq!(bind.get_child("tag", BIND2).unwrap().text(), "Tacky Test");
}

#[test]
fn exporter_material_given_up_front_selects_scram_plus() {
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_encrypted(true)
        .with_channel_binding(ChannelBinding::TlsExporter(vec![7; 32]));
    let _ = s.take_output();
    let _ = pump(
        &mut s,
        &features(&format!(
            "<mechanisms xmlns='{SASL}'><mechanism>SCRAM-SHA-256</mechanism>\
             <mechanism>SCRAM-SHA-256-PLUS</mechanism></mechanisms>"
        )),
    );
    let auth = out(&mut s);
    assert!(auth.contains("mechanism='SCRAM-SHA-256-PLUS'"), "{auth}");

    // Without it the same offer is answered without the binding.
    let mut s = Stream::new(Framing::Open, "example.com", creds()).with_encrypted(true);
    let _ = s.take_output();
    let _ = pump(
        &mut s,
        &features(&format!(
            "<mechanisms xmlns='{SASL}'><mechanism>SCRAM-SHA-256</mechanism>\
             <mechanism>SCRAM-SHA-256-PLUS</mechanism></mechanisms>"
        )),
    );
    let auth = out(&mut s);
    assert!(auth.contains("mechanism='SCRAM-SHA-256'"), "{auth}");
}

#[test]
fn a_server_end_point_hash_lets_an_endp_token_be_requested() {
    let offer = features(&format!(
        "<authentication xmlns='{SASL2}'><mechanism>PLAIN</mechanism><inline>\
         <fast xmlns='{FAST}'><mechanism>HT-SHA-256-NONE</mechanism><mechanism>HT-SHA-256-ENDP</mechanism></fast>\
         </inline></authentication>"
    ));
    let requested = |end_point: Option<Vec<u8>>| -> Option<String> {
        let mut s = Stream::new(Framing::Open, "example.com", creds()).with_encrypted(true);
        s.set_tls_server_end_point(end_point);
        let _ = s.take_output();
        let _ = pump(&mut s, &offer);
        let auth: Element = out(&mut s).parse().unwrap();
        auth.get_child("request-token", FAST).and_then(|r| r.attr("mechanism")).map(str::to_owned)
    };
    assert_eq!(requested(Some(vec![9; 32])).as_deref(), Some("HT-SHA-256-ENDP"));
    assert_eq!(requested(None).as_deref(), Some("HT-SHA-256-NONE"));
}

#[test]
fn a_refused_token_with_no_password_reports_the_rejection_then_fails() {
    let mut s = Stream::new(
        Framing::Open,
        "example.com",
        Credentials {
            username: "me".into(),
            password: String::new(),
            fast_token: Some(FastToken::new("tok", "HT-SHA-256-NONE")),
            oauth_token: None,
        },
    )
    .with_encrypted(true);
    let _ = s.take_output();
    let _ = pump(
        &mut s,
        &features(&format!(
            "<authentication xmlns='{SASL2}'><mechanism>PLAIN</mechanism><inline>\
             <fast xmlns='{FAST}'><mechanism>HT-SHA-256-NONE</mechanism></fast>\
             </inline></authentication>"
        )),
    );
    assert!(out(&mut s).contains("HT-SHA-256-NONE"));
    let (ev, err) = pump(
        &mut s,
        &format!("<failure xmlns='{SASL2}'><credentials-expired xmlns='{SASL}'/></failure>"),
    );
    assert!(
        matches!(ev.as_slice(), [Event::FastTokenRejected { condition, .. }] if condition == "credentials-expired"),
        "{ev:?}"
    );
    assert!(matches!(err, Some(Error::SaslFailure(ref c)) if c == "credentials-expired"), "{err:?}");
}

#[test]
fn the_debug_form_shows_the_state_and_counters_and_no_credential() {
    let s = active();
    let text = format!("{s:?}");
    assert!(text.starts_with("Stream"), "{text}");
    assert!(text.contains("state: Active") && text.contains("encrypted: true"), "{text}");
    assert!(text.contains("inbound_h: 0") && text.contains("outbound_h: 0"), "{text}");
    assert!(!text.contains("secret"), "{text}");
}
