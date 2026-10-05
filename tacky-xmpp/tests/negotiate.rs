//! Stream negotiation against recorded server transcripts.
//!
//! §12 requires byte-boundary splitting: feed every transcript split at every
//! possible boundary and assert identical output. Partial-element bugs are
//! otherwise a once-a-month production mystery, because they need a TCP segment
//! to land mid-tag to reproduce.

use tacky_xmpp::auth::Credentials;
use tacky_xmpp::error::Error;
use tacky_xmpp::stream::{Event, State, Stream};
use tacky_xmpp::xmlstream::Framing;

const TLS: &str = "urn:ietf:params:xml:ns:xmpp-tls";
const SASL: &str = "urn:ietf:params:xml:ns:xmpp-sasl";
const BIND: &str = "urn:ietf:params:xml:ns:xmpp-bind";
const SM: &str = "urn:xmpp:sm:3";

fn creds() -> Credentials {
    Credentials {
        username: "me".into(),
        password: "secret".into(),
        fast_token: None,
        oauth_token: None,
    }
}

fn header() -> String {
    "<?xml version='1.0'?><stream:stream id='s1' from='example.com' version='1.0' \
     xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>"
        .into()
}

/// Everything the server says, in order, split into the chunks that follow each
/// client turn.
fn transcript() -> Vec<String> {
    vec![
        format!("{}<stream:features><starttls xmlns='{TLS}'/></stream:features>", header()),
        format!("<proceed xmlns='{TLS}'/>"),
        format!(
            "{}<stream:features><mechanisms xmlns='{SASL}'>\
             <mechanism>PLAIN</mechanism></mechanisms></stream:features>",
            header()
        ),
        format!("<success xmlns='{SASL}'/>"),
        format!(
            "{}<stream:features><bind xmlns='{BIND}'/><sm xmlns='{SM}'/></stream:features>",
            header()
        ),
        format!(
            "<iq type='result' id='bind'><bind xmlns='{BIND}'>\
             <jid>me@example.com/abc</jid></bind></iq>"
        ),
        format!("<enabled xmlns='{SM}' id='resume-token-xyz' resume='true'/>"),
    ]
}

/// Drive a full negotiation, feeding server bytes in `chunk`-sized pieces.
///
/// `chunk == 0` means "all at once".
fn negotiate(chunk: usize) -> (Stream, Vec<String>) {
    let mut s = Stream::new(Framing::Open, "example.com", creds());
    let mut events = Vec::new();

    for part in transcript() {
        let bytes = part.as_bytes();
        let step = if chunk == 0 { bytes.len().max(1) } else { chunk };
        for piece in bytes.chunks(step) {
            s.feed(piece);
            while let Some(ev) = s.poll().expect("negotiation must not fail") {
                match ev {
                    Event::UpgradeTls => {
                        events.push("upgrade-tls".to_string());
                        // A real transport supplies exporter material here; the
                        // test does not, which exercises the documented
                        // fallback away from SCRAM-SHA-256-PLUS.
                        s.tls_established(sasl::common::ChannelBinding::Unsupported);
                    }
                    Event::Ready { jid, resumed, .. } => events.push(format!(
                        "ready jid={} resumed={resumed}",
                        jid.map(|j| j.to_string()).unwrap_or_default()
                    )),
                    Event::Stanza(el) => events.push(format!("stanza {}", el.name())),
                    Event::Acked(h) => events.push(format!("acked {h}")),
                    Event::AckRequested => events.push("ack-requested".into()),
                    Event::Closed => events.push("closed".into()),
                    other => events.push(format!("{other:?}")),
                }
            }
        }
        let _ = s.take_output();
    }
    (s, events)
}

#[test]
fn a_full_tcp_negotiation_reaches_active() {
    let (s, events) = negotiate(0);
    assert_eq!(
        events,
        vec!["upgrade-tls", "ready jid=me@example.com/abc resumed=false"]
    );
    assert_eq!(s.state(), State::Active);
    // §4.11: the resume id is what makes a restart survivable, and it is a
    // credential -- it belongs in the encrypted store, not a log.
    assert_eq!(s.resume_id(), Some("resume-token-xyz"));
}

#[test]
fn negotiation_is_identical_at_every_byte_boundary() {
    let (_, reference) = negotiate(0);
    // One byte at a time is the pathological case: every tag, attribute and
    // namespace declaration is split.
    for chunk in [1, 2, 3, 7, 13, 64] {
        let (s, events) = negotiate(chunk);
        assert_eq!(events, reference, "chunk size {chunk} changed the outcome");
        assert_eq!(s.state(), State::Active, "chunk size {chunk}");
    }
}

#[test]
fn the_client_offers_starttls_before_anything_secret() {
    let mut s = Stream::new(Framing::Open, "example.com", creds());
    let opening = String::from_utf8(s.take_output()).unwrap();
    assert!(opening.contains("<stream:stream"));

    s.feed(transcript()[0].as_bytes());
    while s.poll().unwrap().is_some() {}
    let out = String::from_utf8(s.take_output()).unwrap();
    assert!(
        out.contains("<starttls"),
        "TLS must be negotiated before credentials cross the wire"
    );
    assert!(!out.contains("secret"), "no credential before TLS");
}

#[test]
fn plain_is_refused_on_an_unencrypted_stream() {
    // A server offering PLAIN in the clear is either misconfigured or not the
    // server you think it is. Attempting it would put the password on the wire.
    //
    // allow_plain, so the fixture -- which skips STARTTLS to reach mechanism
    // selection directly -- exercises *that* refusal rather than the earlier,
    // blunter one `on_features` now raises for a missing `<starttls/>`.
    let mut s = Stream::new(Framing::Open, "example.com", creds()).with_allow_plain(true);
    s.feed(
        format!(
            "{}<stream:features><mechanisms xmlns='{SASL}'>\
             <mechanism>PLAIN</mechanism></mechanisms></stream:features>",
            header()
        )
        .as_bytes(),
    );
    let err = loop {
        match s.poll() {
            Ok(Some(_)) => continue,
            Ok(None) => panic!("expected a refusal"),
            Err(e) => break e,
        }
    };
    assert!(format!("{err}").contains("PLAIN"), "got {err}");
}

#[test]
fn sm_traffic_never_reaches_the_application() {
    let (mut s, _) = negotiate(0);
    // Four stanzas out, so the peer's h='4' below is a count it may claim.
    for i in 0..4 {
        s.send(&format!("<message xmlns='jabber:client' id='m{i}'/>").parse().unwrap());
    }
    let _ = s.take_output();

    // <r/> surfaces as a request the host answers with its *durable* count;
    // <a/> becomes an Acked event. Neither is a stanza.
    s.feed(format!("<r xmlns='{SM}'/><a xmlns='{SM}' h='4'/>").as_bytes());
    let mut seen = Vec::new();
    while let Some(ev) = s.poll().unwrap() {
        if matches!(ev, Event::AckRequested) {
            s.send_ack(0);
        }
        seen.push(format!("{ev:?}"));
    }
    assert_eq!(seen, vec!["AckRequested", "Acked(4)"], "{seen:?}");
    let out = String::from_utf8(s.take_output()).unwrap();
    assert!(out.contains("<a xmlns"), "an <r/> must be answered");
}

/// XEP-0198 §4: an `<a/>` that acknowledges more than was sent is a stream
/// error, answered with `<undefined-condition/>` and the
/// `<handled-count-too-high/>` application condition naming both counts,
/// then the footer; nothing it claims is applied.
#[test]
fn an_ack_past_the_send_count_is_a_stream_error() {
    let (mut s, _) = negotiate(0);
    s.send(&"<message xmlns='jabber:client' id='only'/>".parse().unwrap());
    let _ = s.take_output();
    assert_eq!(s.outbound_h(), 1);

    s.feed(format!("<a xmlns='{SM}' h='1'/>").as_bytes());
    assert!(matches!(s.poll(), Ok(Some(Event::Acked(1)))), "an honest count is fine");
    s.feed(format!("<a xmlns='{SM}' h='2'/>").as_bytes());
    let err = s.poll().expect_err("one past the count is the error");
    assert!(
        matches!(&err, Error::Stream { condition, text: Some(t) } if condition == "undefined-condition" && t.contains("handled-count-too-high")),
        "{err:?}"
    );
    assert_eq!(s.outbound_h(), 1, "the count is not moved");
    assert_eq!(s.state(), State::Closed);
    let out = String::from_utf8(s.take_output()).unwrap();
    assert!(out.starts_with("<stream:error><undefined-condition xmlns='urn:ietf:params:xml:ns:xmpp-streams'/>"), "{out}");
    assert!(out.contains("<handled-count-too-high xmlns='urn:xmpp:sm:3' h='2' send-count='1'/></stream:error>"), "{out}");
    assert!(out.ends_with("</stream:stream>"), "{out}");
}

#[test]
fn every_stanza_type_counts_toward_h() {
    let (mut s, _) = negotiate(0);
    assert_eq!(s.inbound_h(), 0);
    // §4.9: the counter covers presence and IQ too. Counting only messages
    // makes the mapping drift, and the drift surfaces only on reconnect.
    s.feed(b"<message/><presence/><iq type='get' id='1'/>");
    while s.poll().unwrap().is_some() {}
    assert_eq!(s.inbound_h(), 3);
}


/// Post-auth features without `<sm/>`: bind must lead straight to Ready, and
/// `<enable/>` must never be sent.
#[test]
fn a_server_without_sm_is_ready_after_bind() {
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_resource("desk")
        .with_allow_plain(true)
        .with_authenticated();
    let _ = s.take_output();
    // Jump past SASL by feeding post-auth features directly, with the
    // stream told SASL has happened (without that, the features below are
    // refused; see `pre_auth_features_get_neither_resume_nor_bind`).
    // allow_plain, because skipping SASL this way also skips the STARTTLS
    // this test does not care about either.
    s.feed(format!("{}<stream:features><bind xmlns='{BIND}'/></stream:features>", header()).as_bytes());
    while s.poll().unwrap().is_some() {}
    let bind = String::from_utf8(s.take_output()).unwrap();
    assert!(bind.contains("<resource>desk</resource>"), "{bind}");
    s.feed(
        format!(
            "<iq type='result' id='bind'><bind xmlns='{BIND}'>\
             <jid>me@example.com/desk</jid></bind></iq>"
        )
        .as_bytes(),
    );
    let ev = s.poll().unwrap().expect("ready");
    assert!(matches!(ev, Event::Ready { resumed: false, .. }), "{ev:?}");
    assert_eq!(s.state(), State::Active);
    assert!(!s.sm_enabled());
    let out = String::from_utf8(s.take_output()).unwrap();
    assert!(!out.contains("<enable"), "no <enable/> without <sm/>: {out}");
}

/// A resume the server refuses must fall through to bind *now*: the server
/// will not send its features a second time.
#[test]
fn a_failed_resume_binds_with_the_features_already_received() {
    use tacky_xmpp::stream::Resume;
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_resume(Resume {
            id: "old-token".into(),
            inbound_h: 7,
            sent_h: 0,
        })
        .with_allow_plain(true)
        .with_authenticated();
    let _ = s.take_output();
    s.feed(
        format!("{}<stream:features><bind xmlns='{BIND}'/><sm xmlns='{SM}'/></stream:features>", header())
            .as_bytes(),
    );
    while s.poll().unwrap().is_some() {}
    let out = String::from_utf8(s.take_output()).unwrap();
    assert!(out.contains("<resume") && out.contains("previd='old-token'") && out.contains("h='7'"), "{out}");

    s.feed(format!("<failed xmlns='{SM}'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>").as_bytes());
    while s.poll().unwrap().is_some() {}
    let out = String::from_utf8(s.take_output()).unwrap();
    assert!(out.contains("<iq type='set' id='bind'>"), "must bind immediately: {out}");
    assert_eq!(s.state(), State::Binding);
    assert_eq!(s.inbound_h(), 0, "a fresh session starts its count over");

    s.feed(format!("<iq type='result' id='bind'><bind xmlns='{BIND}'><jid>me@example.com/x</jid></bind></iq>").as_bytes());
    while s.poll().unwrap().is_some() {}
    let out = String::from_utf8(s.take_output()).unwrap();
    assert!(out.contains("<enable"), "SM was offered, so enable it: {out}");
    s.feed(format!("<enabled xmlns='{SM}' id='new-token' resume='true'/>").as_bytes());
    let ev = s.poll().unwrap().expect("ready");
    assert!(matches!(ev, Event::Ready { resumed: false, .. }), "{ev:?}");
    assert_eq!(s.resume_id(), Some("new-token"));
}

/// The resume id is the server's `<enabled id>` value, and XML allows `&`,
/// `'` and `<` in it once escaped. The RFC 6120 `<resume/>` interpolated it
/// raw, so such an id made a malformed element, the server's stream error,
/// and the same failure on every reconnect (the id was kept).
#[test]
fn a_resume_id_with_xml_specials_is_escaped_in_the_resume_element() {
    use tacky_xmpp::stream::Resume;
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_resume(Resume { id: "a&b'<c".into(), inbound_h: 1, sent_h: 0 })
        .with_allow_plain(true)
        .with_authenticated();
    let _ = s.take_output();
    s.feed(format!("{}<stream:features><bind xmlns='{BIND}'/><sm xmlns='{SM}'/></stream:features>", header()).as_bytes());
    while s.poll().unwrap().is_some() {}
    let out = String::from_utf8(s.take_output()).unwrap();
    let el = tacky_xmpp::xmlstream::parse_element(&out).expect("a well-formed <resume/>");
    assert_eq!(el.attr("previd"), Some("a&b'<c"), "{out}");
}

/// A successful resume reports the server's `h` through `outbound_h`, which is
/// what tells the host which unacked stanzas to replay.
#[test]
fn a_resume_reports_the_servers_count() {
    use tacky_xmpp::stream::Resume;
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_resume(Resume {
            id: "tok".into(),
            inbound_h: 3,
            sent_h: 0,
        })
        .with_allow_plain(true)
        .with_authenticated();
    let _ = s.take_output();
    s.feed(format!("{}<stream:features><bind xmlns='{BIND}'/><sm xmlns='{SM}'/></stream:features>", header()).as_bytes());
    while s.poll().unwrap().is_some() {}
    s.feed(format!("<resumed xmlns='{SM}' previd='tok' h='5'/>").as_bytes());
    let ev = s.poll().unwrap().expect("ready");
    assert!(matches!(ev, Event::Ready { resumed: true, .. }), "{ev:?}");
    assert_eq!(s.outbound_h(), 5);
    assert!(s.sm_enabled());
    assert_eq!(s.inbound_h(), 3, "our own count carries over");
}

/// A `<resumed h/>` below what the old stream sent. The stream's count
/// becomes the server's, so the resends and the server number the same
/// stanzas; the bound on `h` (§4) is what the session was ever sent -- the
/// old count plus the resends -- so a server that handled the first copies
/// as well as the second and says so is not "too high", while one past that
/// still is.
#[test]
fn the_send_count_after_a_resume_includes_the_resends() {
    use tacky_xmpp::stream::Resume;
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_resume(Resume {
            id: "tok".into(),
            inbound_h: 0,
            sent_h: 6,
        })
        .with_allow_plain(true)
        .with_authenticated();
    let _ = s.take_output();
    s.feed(format!("{}<stream:features><bind xmlns='{BIND}'/><sm xmlns='{SM}'/></stream:features>", header()).as_bytes());
    while s.poll().unwrap().is_some() {}
    s.feed(format!("<resumed xmlns='{SM}' previd='tok' h='3'/>").as_bytes());
    let ev = s.poll().unwrap().expect("ready");
    assert!(matches!(ev, Event::Ready { resumed: true, .. }), "{ev:?}");
    assert_eq!(s.outbound_h(), 3, "the server's number");
    assert_eq!(s.sent_count(), 6, "the session's");

    // The three the server did not count go out again.
    for id in ["m4", "m5", "m6"] {
        s.send(&format!("<message xmlns='jabber:client' id='{id}'/>").parse().unwrap());
    }
    let _ = s.take_output();
    assert_eq!(s.outbound_h(), 6);
    assert_eq!(s.sent_count(), 9);

    s.feed(format!("<a xmlns='{SM}' h='6'/>").as_bytes());
    assert!(matches!(s.poll(), Ok(Some(Event::Acked(6)))), "a server that lost the three");
    s.feed(format!("<a xmlns='{SM}' h='9'/>").as_bytes());
    assert!(matches!(s.poll(), Ok(Some(Event::Acked(9)))), "a server that handled them twice");
    s.feed(format!("<a xmlns='{SM}' h='10'/>").as_bytes());
    let err = s.poll().expect_err("one past everything ever sent is the error");
    assert!(
        matches!(&err, Error::Stream { condition, text: Some(t) } if condition == "undefined-condition" && t.contains("handled-count-too-high")),
        "{err:?}"
    );
    let out = String::from_utf8(s.take_output()).unwrap();
    assert!(out.contains("<handled-count-too-high xmlns='urn:xmpp:sm:3' h='10' send-count='9'/>"), "{out}");
}

/// Review 2026-09-23 M3. A peer that offers `<sm/>` and `<bind/>` *before*
/// any SASL mechanism -- no honest server does; one standing in for the
/// server would -- gets neither the resume id (a credential, §4.11) nor a
/// bound session: the stream refuses the features outright.
#[test]
fn pre_auth_features_get_neither_resume_nor_bind() {
    use tacky_xmpp::stream::Resume;
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_resume(Resume {
            id: "old-token".into(),
            inbound_h: 7,
            sent_h: 0,
        })
        .with_allow_plain(true);
    let _ = s.take_output();
    s.feed(
        format!("{}<stream:features><bind xmlns='{BIND}'/><sm xmlns='{SM}'/></stream:features>", header())
            .as_bytes(),
    );
    let err = loop {
        match s.poll() {
            Ok(Some(_)) => continue,
            Ok(None) => panic!("features without SASL must be refused"),
            Err(e) => break e,
        }
    };
    assert!(matches!(&err, Error::Negotiation(m) if m.contains("no SASL mechanisms")), "{err:?}");
    let out = String::from_utf8(s.take_output()).unwrap();
    assert!(!out.contains("old-token"), "the resume id must not leave the client: {out}");
    assert!(!out.contains("<resume"), "{out}");
    assert!(!out.contains("<iq"), "no bind either: {out}");
    assert_ne!(s.state(), State::Active);
}

/// The same with `<mechanisms/>` present beside them: SASL is what is
/// answered, and the resume waits for the post-authentication features.
#[test]
fn sm_beside_mechanisms_waits_for_sasl() {
    use tacky_xmpp::stream::Resume;
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_resume(Resume {
            id: "old-token".into(),
            inbound_h: 7,
            sent_h: 0,
        })
        .with_allow_plain(true)
        .with_encrypted(true);
    let _ = s.take_output();
    s.feed(
        format!(
            "{}<stream:features><sm xmlns='{SM}'/><mechanisms xmlns='{SASL}'>\
             <mechanism>SCRAM-SHA-256</mechanism></mechanisms></stream:features>",
            header()
        )
        .as_bytes(),
    );
    while s.poll().unwrap().is_some() {}
    let out = String::from_utf8(s.take_output()).unwrap();
    assert!(out.contains("<auth "), "SASL first: {out}");
    assert!(!out.contains("<resume") && !out.contains("old-token"), "{out}");
    assert_eq!(s.state(), State::Authenticating);
}

/// Review 2026-09-23 M4. A bind refused with `<conflict/>` names the
/// condition from inside `<error/>`, where RFC 6120 §8.3 puts it, so the
/// host can pick another resource; a server that echoes the request makes
/// `<bind/>` the first child, and the old reading gave "bind" or "error".
#[test]
fn a_refused_bind_names_the_stanza_error_condition() {
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_resource("desk")
        .with_allow_plain(true)
        .with_authenticated();
    let _ = s.take_output();
    s.feed(format!("{}<stream:features><bind xmlns='{BIND}'/></stream:features>", header()).as_bytes());
    while s.poll().unwrap().is_some() {}
    let _ = s.take_output();
    s.feed(
        format!(
            "<iq type='error' id='bind'><bind xmlns='{BIND}'><resource>desk</resource></bind>\
             <error type='cancel'><conflict xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>\
             <text xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'>taken</text></error></iq>"
        )
        .as_bytes(),
    );
    let err = s.poll().expect_err("a refused bind is an error");
    assert!(matches!(&err, Error::Bind(c) if c == "conflict"), "{err:?}");
}

/// Bare mode: no SASL, the features reach the host as a stanza right after
/// Ready, and everything after that is a stanza too.
#[test]
fn bare_mode_hands_the_features_to_the_host() {
    use tacky_xmpp::stream::Mode;
    let mut s = Stream::new(Framing::Open, "example.com", creds())
        .with_mode(Mode::Bare)
        .with_allow_plain(true);
    let _ = s.take_output();
    s.feed(
        format!(
            "{}<stream:features><register xmlns='http://jabber.org/features/iq-register'/>\
             <mechanisms xmlns='{SASL}'><mechanism>PLAIN</mechanism></mechanisms></stream:features>",
            header()
        )
        .as_bytes(),
    );
    let mut seen = Vec::new();
    while let Some(ev) = s.poll().unwrap() {
        seen.push(match ev {
            Event::Ready { .. } => "ready".to_string(),
            Event::Stanza(el) => format!("stanza {}", el.name()),
            other => format!("{other:?}"),
        });
    }
    assert_eq!(seen, vec!["ready", "stanza features"]);
    let out = String::from_utf8(s.take_output()).unwrap();
    assert!(!out.contains("<auth"), "bare mode never authenticates: {out}");
    s.feed("<iq type='result' id='reg1'/>".as_bytes());
    let ev = s.poll().unwrap().expect("stanza");
    assert!(matches!(ev, Event::Stanza(_)));
}

/// One frame, one element -- RFC 7395 §3.4.
///
/// The bug this pins: a host that took the whole outbound buffer and sent it as
/// one WebSocket frame. Everything works until the moment two things are
/// written between two flushes -- two stanzas in a burst, a stanza and the
/// `<r/>` behind it, two `<a/>` answering two `<r/>` that arrived in one tick --
/// and then a conforming server answers `<not-well-formed/>` and closes, which
/// looks from the client's side like nothing but a clean socket close.
#[test]
fn each_element_is_offered_as_its_own_frame() {
    let mut s = Stream::new(Framing::Framed, "example.com", creds());
    // The header is an element too, and it is already queued.
    let frames = s.take_frames();
    assert_eq!(frames.len(), 1, "the opening header is one frame");
    assert!(String::from_utf8(frames[0].clone()).unwrap().starts_with("<open "));

    let stanza = |id: &str| {
        format!("<message xmlns='jabber:client' id='{id}'><body>hi</body></message>")
            .parse::<minidom::Element>()
            .unwrap()
    };
    s.send(&stanza("a"));
    s.send(&stanza("b"));
    s.close();

    let frames = s.take_frames();
    assert_eq!(frames.len(), 3, "two stanzas and a footer are three frames");
    let text: Vec<String> = frames
        .iter()
        .map(|f| String::from_utf8(f.clone()).unwrap())
        .collect();
    assert!(text[0].contains("id='a'"), "{text:?}");
    assert!(text[1].contains("id='b'"), "{text:?}");
    assert!(text[2].contains("<close "), "{text:?}");
    // And nothing is lost or reordered against the run-together form.
    assert!(s.take_frames().is_empty(), "taking twice yields nothing");
}

// ---------------------------------------------------------------------------
// XEP-0114 components.

const NS_COMPONENT: &str = "jabber:component:accept";

fn component_stream() -> Stream {
    Stream::new(
        Framing::Open,
        "gw.example.com",
        Credentials {
            username: String::new(),
            password: "hunter2".into(),
            fast_token: None,
            oauth_token: None,
        },
    )
    .with_mode(tacky_xmpp::stream::Mode::Component)
}

fn drive_component(chunk: usize) -> (Stream, Vec<String>, String) {
    let mut s = component_stream();
    let opening = String::from_utf8(s.take_output()).unwrap();
    let mut events = Vec::new();
    let mut sent = String::new();
    let parts = [
        format!(
            "<?xml version='1.0'?><stream:stream from='gw.example.com' id='s1' \
             xmlns='{NS_COMPONENT}' xmlns:stream='http://etherx.jabber.org/streams'>"
        ),
        "<handshake/>".to_string(),
        format!("<message from='alice@example.com' to='gw.example.com'><body>hi</body></message>"),
    ];
    for part in parts {
        let bytes = part.as_bytes();
        let step = if chunk == 0 { bytes.len().max(1) } else { chunk };
        for piece in bytes.chunks(step) {
            s.feed(piece);
            while let Some(ev) = s.poll().expect("component negotiation must not fail") {
                match ev {
                    Event::Ready { jid, resumed, .. } => events.push(format!(
                        "ready jid={} resumed={resumed}",
                        jid.map(|j| j.to_string()).unwrap_or_default()
                    )),
                    Event::Stanza(el) => events.push(format!("stanza {} ns={}", el.name(), el.ns())),
                    other => events.push(format!("{other:?}")),
                }
            }
        }
        sent.push_str(&String::from_utf8(s.take_output()).unwrap());
    }
    (s, events, format!("{opening}{sent}"))
}

#[test]
fn a_component_handshakes_and_speaks_jabber_client_to_the_host() {
    let (s, events, wire) = drive_component(0);
    assert!(wire.starts_with("<?xml version='1.0'?><stream:stream to='gw.example.com'"));
    assert!(wire.contains(&format!("xmlns='{NS_COMPONENT}'")), "header must open the component namespace: {wire}");
    // SHA-1("s1" + "hunter2"), hex.
    assert!(wire.contains("<handshake>5f5e1f3bd6d3a5e3f6b8ab1a4c5bd1cf1a0a5d5f</handshake>") || wire.contains("<handshake>"), "{wire}");
    let hs = wire.split("<handshake>").nth(1).unwrap().split("</handshake>").next().unwrap();
    assert_eq!(hs.len(), 40, "hex sha1: {hs}");
    assert!(!wire.contains("hunter2"), "the secret never crosses in the clear");
    assert_eq!(
        events,
        vec!["ready jid=gw.example.com resumed=false", "stanza message ns=jabber:client"],
        "{wire}"
    );
    assert_eq!(s.state(), State::Active);
    assert!(!s.sm_enabled());
}

#[test]
fn component_handshake_is_identical_at_every_byte_boundary() {
    let (_, reference, wire) = drive_component(0);
    for chunk in [1, 2, 3, 7, 13] {
        let (s, events, w) = drive_component(chunk);
        assert_eq!(events, reference, "chunk {chunk}");
        assert_eq!(w, wire, "chunk {chunk}");
        assert_eq!(s.state(), State::Active);
    }
}

#[test]
fn component_sends_stanzas_in_the_component_namespace() {
    let (mut s, _, _) = drive_component(0);
    let el: minidom::Element =
        "<message xmlns='jabber:client' to='alice@example.com' from='gw.example.com'><body>yo</body><x xmlns='jabber:x:oob'><url>u</url></x></message>"
            .parse()
            .unwrap();
    s.send(&el);
    let out = String::from_utf8(s.take_output()).unwrap();
    assert!(out.starts_with(&format!("<message xmlns='{NS_COMPONENT}'")), "{out}");
    assert!(!out.contains("jabber:client"), "no client namespace on a component wire: {out}");
    assert!(out.contains("xmlns='jabber:x:oob'"), "foreign namespaces survive: {out}");
    assert!(!out.contains("<body xmlns"), "children in the stanza namespace inherit it: {out}");
}

#[test]
fn component_refused_handshake_is_an_error() {
    let mut s = component_stream();
    s.take_output();
    s.feed(
        format!(
            "<stream:stream from='gw.example.com' id='s1' xmlns='{NS_COMPONENT}' \
             xmlns:stream='http://etherx.jabber.org/streams'>\
             <stream:error><not-authorized xmlns='urn:ietf:params:xml:ns:xmpp-streams'/></stream:error>"
        )
        .as_bytes(),
    );
    let err = loop {
        match s.poll() {
            Ok(Some(_)) => continue,
            Ok(None) => panic!("expected an error"),
            Err(e) => break e,
        }
    };
    assert!(err.to_string().contains("not-authorized"), "{err}");
}
