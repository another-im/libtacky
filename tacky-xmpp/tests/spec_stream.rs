//! What RFC 6120, RFC 7395 and XEP-0198, XEP-0440 and XEP-0474 require of
//! the stream and the audit of 2026-09-30 found unchecked: the server's
//! header, the bind's answer, `<resumed/>`, `<enabled/>` and `<a/>`, the
//! redirects, and SCRAM's downgrade protection. Sans-io: canned server bytes
//! in, the client's bytes and its events or its failure out.

use base64::Engine;
use base64::prelude::BASE64_STANDARD;
use tacky_xmpp::auth::{Credentials, ssdp_hash};
use tacky_xmpp::error::Error;
use tacky_xmpp::stream::{Event, Mode, Resume, Stream};
use tacky_xmpp::xmlstream::Framing;
use sasl::common::ChannelBinding;

const SASL: &str = "urn:ietf:params:xml:ns:xmpp-sasl";
const BIND: &str = "urn:ietf:params:xml:ns:xmpp-bind";
const SM: &str = "urn:xmpp:sm:3";
const STREAMS: &str = "http://etherx.jabber.org/streams";
const FRAMING: &str = "urn:ietf:params:xml:ns:xmpp-framing";

fn header_with(attrs: &str) -> String {
    format!("<?xml version='1.0'?><stream:stream id='s1' {attrs} xmlns='jabber:client' xmlns:stream='{STREAMS}'>")
}

fn header() -> String {
    header_with("from='example.com' version='1.0'")
}

fn features(inner: &str) -> String {
    format!("{}<stream:features>{inner}</stream:features>", header())
}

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

fn authenticated() -> Stream {
    let mut s = Stream::new(Framing::Open, "example.com", Credentials::new("me", "secret"))
        .with_encrypted(true)
        .with_authenticated();
    let _ = s.take_output();
    s
}

fn negotiation_error(e: Option<Error>) -> String {
    match e {
        Some(Error::Negotiation(m)) => m,
        other => panic!("expected a negotiation error, got {other:?}"),
    }
}

// ---------------------------------------------------------------------------
// The server's header (RFC 6120 §4.7, RFC 7395 §3.4)

#[test]
fn a_header_from_another_domain_is_refused() {
    let mut s = authenticated();
    let (_, err) = pump(&mut s, &header_with("from='evil.example' version='1.0'"));
    let m = negotiation_error(err);
    assert!(m.contains("evil.example"), "{m}");
}

#[test]
fn a_header_from_the_domain_in_another_case_or_naming_none_is_taken() {
    for attrs in ["from='EXAMPLE.com' version='1.0'", "version='1.0'"] {
        let mut s = authenticated();
        let (_, err) = pump(&mut s, &format!("{}<stream:features><bind xmlns='{BIND}'/></stream:features>", header_with(attrs)));
        assert!(err.is_none(), "{attrs}: {err:?}");
        assert!(out(&mut s).contains("<bind"), "{attrs}");
    }
}

#[test]
fn a_header_without_version_one_is_refused() {
    for attrs in ["from='example.com'", "from='example.com' version='0.9'", "from='example.com' version='x'"] {
        let mut s = authenticated();
        let (_, err) = pump(&mut s, &header_with(attrs));
        let m = negotiation_error(err);
        assert!(m.contains("version"), "{attrs}: {m}");
    }
    // A later major version is still one this client can talk to.
    let mut s = authenticated();
    let (_, err) = pump(&mut s, &header_with("from='example.com' version='2.3'"));
    assert!(err.is_none(), "{err:?}");
}

#[test]
fn a_header_that_is_not_a_stream_is_refused() {
    let mut s = authenticated();
    let (_, err) = pump(&mut s, "<?xml version='1.0'?><html xmlns='http://www.w3.org/1999/xhtml'>");
    let m = negotiation_error(err);
    assert!(m.contains("not a stream"), "{m}");
}

#[test]
fn an_open_from_another_domain_or_without_a_version_is_refused() {
    for open in [
        format!("<open xmlns='{FRAMING}' from='evil.example' id='x' version='1.0'/>"),
        format!("<open xmlns='{FRAMING}' from='example.com' id='x'/>"),
    ] {
        let mut s = Stream::new(Framing::Framed, "example.com", Credentials::new("me", "secret"))
            .with_encrypted(true)
            .with_authenticated();
        let _ = s.take_output();
        let (_, err) = pump(&mut s, &open);
        negotiation_error(err);
    }
}

#[test]
fn a_component_header_needs_no_version() {
    let mut s = Stream::new(Framing::Open, "comp.example.com", Credentials::new("", "secret"))
        .with_mode(Mode::Component);
    let _ = s.take_output();
    let (_, err) = pump(
        &mut s,
        &format!(
            "<?xml version='1.0'?><stream:stream id='c1' from='comp.example.com' \
             xmlns='jabber:component:accept' xmlns:stream='{STREAMS}'>"
        ),
    );
    assert!(err.is_none(), "{err:?}");
    assert!(out(&mut s).starts_with("<handshake>"));
}

// ---------------------------------------------------------------------------
// The bind's answer (RFC 6120 §7.6)

fn binding() -> Stream {
    let mut s = authenticated();
    let (_, err) = pump(&mut s, &features(&format!("<bind xmlns='{BIND}'/><sm xmlns='{SM}'/>")));
    assert!(err.is_none());
    assert!(out(&mut s).contains("id='bind'"));
    s
}

#[test]
fn an_iq_other_than_the_answer_to_the_bind_is_not_taken_for_it() {
    let mut s = binding();
    let (ev, err) = pump(
        &mut s,
        &format!("<iq type='result' id='other'><bind xmlns='{BIND}'><jid>me@example.com/x</jid></bind></iq>"),
    );
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    assert_eq!(out(&mut s), "", "no <enable/> behind a stray result");
    let (_, err) = pump(
        &mut s,
        &format!("<iq type='result' id='bind'><bind xmlns='{BIND}'><jid>me@example.com/r</jid></bind></iq>"),
    );
    assert!(err.is_none());
    assert!(out(&mut s).contains("<enable"), "the real answer is");
}

#[test]
fn an_answer_to_the_bind_that_is_neither_result_nor_error_is_refused() {
    let mut s = binding();
    let (_, err) = pump(
        &mut s,
        &format!("<iq type='set' id='bind'><bind xmlns='{BIND}'><jid>me@example.com/r</jid></bind></iq>"),
    );
    let m = negotiation_error(err);
    assert!(m.contains("type set"), "{m}");
}

// ---------------------------------------------------------------------------
// XEP-0198

fn resuming() -> Stream {
    let mut s = Stream::new(Framing::Open, "example.com", Credentials::new("me", "secret"))
        .with_encrypted(true)
        .with_authenticated()
        .with_resume(Resume { id: "sid-1".into(), inbound_h: 0, sent_h: 3 });
    let _ = s.take_output();
    let (_, err) = pump(&mut s, &features(&format!("<bind xmlns='{BIND}'/><sm xmlns='{SM}'/>")));
    assert!(err.is_none());
    assert!(out(&mut s).contains("previd='sid-1'"));
    s
}

#[test]
fn a_resumed_for_another_session_is_refused_and_the_id_given_up() {
    let mut s = resuming();
    let (ev, err) = pump(&mut s, &format!("<resumed xmlns='{SM}' previd='sid-2' h='1'/>"));
    assert!(ev.is_empty(), "{ev:?}");
    let m = negotiation_error(err);
    assert!(m.contains("other than the one asked for"), "{m}");
    assert!(s.resume_refused(), "the id is not kept for the next dial");
    let mut s = resuming();
    let (_, err) = pump(&mut s, &format!("<resumed xmlns='{SM}' h='1'/>"));
    negotiation_error(err);
}

#[test]
fn a_resumed_without_a_count_is_refused() {
    let mut s = resuming();
    let (_, err) = pump(&mut s, &format!("<resumed xmlns='{SM}' previd='sid-1'/>"));
    let m = negotiation_error(err);
    assert!(m.contains("no count"), "{m}");
}

#[test]
fn the_resumed_of_the_session_asked_for_resumes_it() {
    let mut s = resuming();
    let (ev, err) = pump(&mut s, &format!("<resumed xmlns='{SM}' previd='sid-1' h='2'/>"));
    assert!(err.is_none(), "{err:?}");
    assert!(matches!(ev.as_slice(), [Event::Ready { resumed: true, .. }]), "{ev:?}");
    assert_eq!(s.outbound_h(), 2);
}

fn enabled(attrs: &str) -> Stream {
    let mut s = binding();
    let (ev, err) = pump(
        &mut s,
        &format!(
            "<iq type='result' id='bind'><bind xmlns='{BIND}'><jid>me@example.com/r</jid></bind></iq>\
             <enabled xmlns='{SM}' {attrs}/>"
        ),
    );
    assert!(err.is_none(), "{err:?}");
    assert!(matches!(ev.as_slice(), [Event::Ready { .. }]), "{ev:?}");
    s
}

#[test]
fn an_enabled_without_resume_keeps_no_id_and_one_with_it_keeps_its_max() {
    let s = enabled("id='sm-1'");
    assert!(s.sm_enabled());
    assert_eq!(s.resume_id(), None, "an id without resume='true' is not a resumable session");
    assert_eq!(s.resume_max(), None);
    let s = enabled("id='sm-1' resume='1' max='300'");
    assert_eq!(s.resume_id(), Some("sm-1"));
    assert_eq!(s.resume_max(), Some(std::time::Duration::from_secs(300)));
}

#[test]
fn an_ack_without_a_count_ends_the_stream_rather_than_reading_as_zero() {
    let mut s = enabled("id='sm-1' resume='true'");
    for a in [format!("<a xmlns='{SM}'/>"), format!("<a xmlns='{SM}' h='lots'/>")] {
        let (ev, err) = pump(&mut s, &a);
        assert!(ev.is_empty(), "{ev:?}");
        let m = negotiation_error(err);
        assert!(m.contains("no count"), "{m}");
    }
}

// ---------------------------------------------------------------------------
// Redirects (RFC 6120 §4.9.3.19, RFC 7395 §3.6.1)

#[test]
fn see_other_host_is_a_redirect_and_not_a_failure() {
    let mut s = authenticated();
    let (_, err) = pump(
        &mut s,
        &format!(
            "{}<stream:error><see-other-host xmlns='urn:ietf:params:xml:ns:xmpp-streams'> \
             [2001:db8::1]:5223 </see-other-host></stream:error>",
            header()
        ),
    );
    match err {
        Some(Error::SeeOtherHost(to)) => assert_eq!(to, "[2001:db8::1]:5223"),
        other => panic!("{other:?}"),
    }
}

#[test]
fn a_close_with_see_other_uri_is_a_redirect_and_a_bare_close_is_the_end() {
    let open = format!("<open xmlns='{FRAMING}' from='example.com' id='x' version='1.0'/>");
    let mut s = Stream::new(Framing::Framed, "example.com", Credentials::new("me", "secret"))
        .with_encrypted(true)
        .with_authenticated();
    let (_, err) = pump(&mut s, &open);
    assert!(err.is_none());
    let (_, err) = pump(&mut s, &format!("<close xmlns='{FRAMING}' see-other-uri='wss://other.example.com/ws'/>"));
    match err {
        Some(Error::SeeOtherUri(to)) => assert_eq!(to, "wss://other.example.com/ws"),
        other => panic!("{other:?}"),
    }
    let mut s = Stream::new(Framing::Framed, "example.com", Credentials::new("me", "secret"))
        .with_encrypted(true)
        .with_authenticated();
    let (_, err) = pump(&mut s, &open);
    assert!(err.is_none());
    let (ev, err) = pump(&mut s, &format!("<close xmlns='{FRAMING}'/>"));
    assert!(err.is_none() && matches!(ev.as_slice(), [Event::Closed]), "{ev:?} {err:?}");
}

// ---------------------------------------------------------------------------
// XEP-0440 and XEP-0474

/// A plain-TCP-free SCRAM login: the server's features, the client's
/// `<auth/>`, and the nonce it chose.
fn scram_started(inner: &str, cb: ChannelBinding) -> (Stream, String, String) {
    let mut s = Stream::new(Framing::Open, "example.com", Credentials::new("me", "secret"))
        .with_encrypted(true)
        .with_channel_binding(cb);
    let _ = s.take_output();
    let (_, err) = pump(&mut s, &features(inner));
    assert!(err.is_none(), "{err:?}");
    let auth = out(&mut s);
    let b64 = auth.split('>').nth(1).unwrap().split('<').next().unwrap();
    let first = String::from_utf8(BASE64_STANDARD.decode(b64).unwrap()).unwrap();
    let nonce = first.split("r=").nth(1).unwrap().to_owned();
    (s, auth, nonce)
}

fn challenge(nonce: &str, extra: &str) -> String {
    let sf = format!("r={nonce}srv,s={},i=4096{extra}", BASE64_STANDARD.encode(b"salt"));
    format!("<challenge xmlns='{SASL}'>{}</challenge>", BASE64_STANDARD.encode(sf))
}

const MECHS: &str = "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>\
    <mechanism>SCRAM-SHA-256</mechanism><mechanism>SCRAM-SHA-1</mechanism><mechanism>PLAIN</mechanism></mechanisms>";

#[test]
fn a_server_first_whose_downgrade_hash_matches_the_offer_is_answered() {
    let (mut s, auth, nonce) = scram_started(MECHS, ChannelBinding::None);
    assert!(auth.contains("mechanism='SCRAM-SHA-256'"), "{auth}");
    let offered: Vec<String> = ["SCRAM-SHA-256", "SCRAM-SHA-1", "PLAIN"].iter().map(|m| m.to_string()).collect();
    let h = BASE64_STANDARD.encode(ssdp_hash("SCRAM-SHA-256", &offered, None));
    let (_, err) = pump(&mut s, &challenge(&nonce, &format!(",h={h}")));
    assert!(err.is_none(), "{err:?}");
    assert!(out(&mut s).starts_with("<response"), "the proof goes out");
}

#[test]
fn a_server_first_whose_downgrade_hash_names_another_offer_ends_the_authentication() {
    let (mut s, _, nonce) = scram_started(MECHS, ChannelBinding::None);
    // What the server offered before somebody took SCRAM-SHA-256-PLUS out.
    let real: Vec<String> =
        ["SCRAM-SHA-256-PLUS", "SCRAM-SHA-256", "SCRAM-SHA-1", "PLAIN"].iter().map(|m| m.to_string()).collect();
    let h = BASE64_STANDARD.encode(ssdp_hash("SCRAM-SHA-256", &real, None));
    let (_, err) = pump(&mut s, &challenge(&nonce, &format!(",h={h}")));
    match err {
        Some(Error::Auth(m)) => assert!(m.contains("XEP-0474"), "{m}"),
        other => panic!("{other:?}"),
    }
    assert_eq!(out(&mut s), "", "no proof for a tampered offer");
}

#[test]
fn a_server_first_without_a_downgrade_hash_is_answered_as_before() {
    let (mut s, _, nonce) = scram_started(MECHS, ChannelBinding::None);
    let (_, err) = pump(&mut s, &challenge(&nonce, ""));
    assert!(err.is_none(), "{err:?}");
    assert!(out(&mut s).starts_with("<response"));
}

#[test]
fn the_downgrade_hash_covers_the_channel_binding_types_the_server_named() {
    let cb = "<sasl-channel-binding xmlns='urn:xmpp:sasl-cb:0'><channel-binding type='tls-exporter'/>\
              <channel-binding type='tls-server-end-point'/></sasl-channel-binding>";
    let inner = format!(
        "<mechanisms xmlns='{SASL}'><mechanism>SCRAM-SHA-1-PLUS</mechanism><mechanism>SCRAM-SHA-1</mechanism></mechanisms>{cb}"
    );
    let (mut s, auth, nonce) = scram_started(&inner, ChannelBinding::TlsExporter(vec![5; 32]));
    assert!(auth.contains("mechanism='SCRAM-SHA-1-PLUS'"), "{auth}");
    let offered: Vec<String> = ["SCRAM-SHA-1-PLUS", "SCRAM-SHA-1"].iter().map(|m| m.to_string()).collect();
    let types: Vec<String> = ["tls-exporter", "tls-server-end-point"].iter().map(|m| m.to_string()).collect();
    let without = BASE64_STANDARD.encode(ssdp_hash("SCRAM-SHA-1-PLUS", &offered, None));
    let (_, err) = pump(&mut s, &challenge(&nonce, &format!(",h={without}")));
    assert!(matches!(err, Some(Error::Auth(_))), "the types are part of what is hashed: {err:?}");
    let (mut s, _, nonce) = scram_started(&inner, ChannelBinding::TlsExporter(vec![5; 32]));
    let with = BASE64_STANDARD.encode(ssdp_hash("SCRAM-SHA-1-PLUS", &offered, Some(&types)));
    let (_, err) = pump(&mut s, &challenge(&nonce, &format!(",h={with}")));
    assert!(err.is_none(), "{err:?}");
}

#[test]
fn plus_is_taken_only_for_a_channel_binding_type_the_server_named() {
    let plus = format!(
        "<mechanisms xmlns='{SASL}'><mechanism>SCRAM-SHA-256-PLUS</mechanism><mechanism>SCRAM-SHA-256</mechanism></mechanisms>"
    );
    // The server binds to the exporter: -PLUS.
    let named = |types: &str| format!("{plus}<sasl-channel-binding xmlns='urn:xmpp:sasl-cb:0'>{types}</sasl-channel-binding>");
    let (_, auth, _) = scram_started(
        &named("<channel-binding type='tls-exporter'/>"),
        ChannelBinding::TlsExporter(vec![5; 32]),
    );
    assert!(auth.contains("SCRAM-SHA-256-PLUS"), "{auth}");
    // Only tls-server-end-point, which SCRAM here cannot bind to: unbound,
    // with gs2 `n`, as XEP-0440 §6 rule 6 allows (`y` the server refuses).
    let (_, auth, _) = scram_started(
        &named("<channel-binding type='tls-server-end-point'/>"),
        ChannelBinding::TlsExporter(vec![5; 32]),
    );
    assert!(auth.contains("mechanism='SCRAM-SHA-256'"), "{auth}");
    let first = String::from_utf8(BASE64_STANDARD.decode(auth.split('>').nth(1).unwrap().split('<').next().unwrap()).unwrap()).unwrap();
    assert!(first.starts_with("n,,"), "{first}");
    // Only a binding this stream cannot compute, and no
    // tls-server-end-point: an edited list, refused, not quietly unbound.
    let mut s = Stream::new(Framing::Open, "example.com", Credentials::new("me", "secret"))
        .with_encrypted(true)
        .with_channel_binding(ChannelBinding::TlsExporter(vec![5; 32]));
    let _ = s.take_output();
    let (_, err) = pump(&mut s, &features(&named("<channel-binding type='tls-unique'/>")));
    match err {
        Some(Error::Auth(m)) => assert!(m.contains("tls-unique"), "{m}"),
        other => panic!("{other:?}"),
    }
    assert!(!out(&mut s).contains("<auth"), "nothing was sent");
    // No types named at all: the mechanism list is taken at its word.
    let (_, auth, _) = scram_started(&plus, ChannelBinding::TlsExporter(vec![5; 32]));
    assert!(auth.contains("SCRAM-SHA-256-PLUS"), "{auth}");
}
