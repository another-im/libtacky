//! XEP-0388 SASL2, XEP-0386 Bind 2 and XEP-0484 FAST against recorded server
//! transcripts, sans-io.
//!
//! PLAIN over a stream declared encrypted is what keeps these deterministic:
//! SCRAM carries a random nonce and a canned `<success/>` could not verify,
//! while PLAIN's first message is the credentials and nothing else. The
//! mechanisms themselves are exercised for real against the in-process peer
//! in `tests/sasl2.rs`; what is pinned here is the wire shape -- which
//! elements go where, in which namespace -- at every byte boundary (§12).

use tacky_xmpp::auth::{Credentials, FastToken, ht_responder};
use tacky_xmpp::stream::{Event, Mode, Resume, State, Stream};
use tacky_xmpp::xmlstream::Framing;
use base64::Engine;
use base64::prelude::BASE64_STANDARD;
use minidom::Element;

const SASL: &str = "urn:ietf:params:xml:ns:xmpp-sasl";
const SASL2: &str = "urn:xmpp:sasl:2";
const BIND: &str = "urn:ietf:params:xml:ns:xmpp-bind";
const BIND2: &str = "urn:xmpp:bind:0";
const SM: &str = "urn:xmpp:sm:3";
const FAST: &str = "urn:xmpp:fast:0";
const CARBONS: &str = "urn:xmpp:carbons:2";

fn header() -> String {
    "<?xml version='1.0'?><stream:stream id='s1' from='example.com' version='1.0' \
     xmlns='jabber:client' xmlns:stream='http://etherx.jabber.org/streams'>"
        .into()
}

/// The offer ejabberd makes a header that names its account: PLAIN in both
/// lists, Bind 2 with carbons and SM inline, inline resume, FAST.
fn sasl2_features(fast: bool) -> String {
    let fast = if fast {
        format!("<fast xmlns='{FAST}'><mechanism>HT-SHA-256-NONE</mechanism><mechanism>HT-SHA-256-EXPR</mechanism></fast>")
    } else {
        String::new()
    };
    format!(
        "{}<stream:features>\
         <mechanisms xmlns='{SASL}'><mechanism>PLAIN</mechanism></mechanisms>\
         <authentication xmlns='{SASL2}'><mechanism>PLAIN</mechanism><inline>\
         <bind xmlns='{BIND2}'><inline><feature var='{CARBONS}'/><feature var='{SM}'/></inline></bind>\
         <sm xmlns='{SM}'/>{fast}\
         </inline></authentication>\
         </stream:features>",
        header()
    )
}

fn bound_success() -> String {
    format!(
        "<success xmlns='{SASL2}'>\
         <authorization-identifier>me@example.com/abc</authorization-identifier>\
         <bound xmlns='{BIND2}'><enabled xmlns='{SM}' id='resume-1' resume='true'/></bound>\
         <token xmlns='{FAST}' token='tok-1' expiry='2036-01-01T00:00:00Z'/>\
         </success>"
    )
}

fn stream(creds: Credentials) -> Stream {
    Stream::new(Framing::Open, "example.com", creds).with_encrypted(true)
}

/// Feed `parts` in `chunk`-byte pieces (0 = whole), collecting events as
/// strings and every element the client wrote, parsed.
fn drive(s: &mut Stream, parts: &[String], chunk: usize) -> (Vec<String>, Vec<Element>) {
    let mut events = Vec::new();
    let mut written = Vec::new();
    let _ = s.take_output(); // the header
    for part in parts {
        let bytes = part.as_bytes();
        let step = if chunk == 0 { bytes.len().max(1) } else { chunk };
        for piece in bytes.chunks(step) {
            s.feed(piece);
            loop {
                match s.poll() {
                    Ok(Some(ev)) => events.push(describe(ev)),
                    Ok(None) => break,
                    Err(e) => {
                        events.push(format!("error {e}"));
                        break;
                    }
                }
            }
        }
        let out = String::from_utf8(s.take_output()).unwrap();
        if !out.is_empty() {
            // Everything the client writes after its header is whole elements.
            // A stanza in `Open` framing inherits `jabber:client` from the
            // header rather than declaring it, so it is parsed under one.
            for el in split_elements(&out) {
                let parsed = el.parse::<Element>().or_else(|_| {
                    format!("<root xmlns='jabber:client'>{el}</root>")
                        .parse::<Element>()
                        .map(|root| root.children().next().cloned().expect("one child"))
                });
                written.push(parsed.unwrap_or_else(|e| panic!("{e}: {el}")));
            }
        }
    }
    (events, written)
}

fn describe(ev: Event) -> String {
    match ev {
        Event::Ready { jid, resumed } => format!(
            "ready jid={} resumed={resumed}",
            jid.map(|j| j.to_string()).unwrap_or_default()
        ),
        Event::FastTokenIssued { token, expiry, mechanism } => {
            format!("token {token} {} {mechanism}", expiry.unwrap_or_default())
        }
        Event::FastTokenRejected { condition, .. } => format!("token-rejected {condition}"),
        Event::OAuthTokenRejected { condition } => format!("oauth-rejected {condition}"),
        Event::OAuthDiscovery { url, scope } => format!("oauth-discovery {url} scope={scope}"),
        Event::Stanza(el) => format!("stanza {}", el.name()),
        other => format!("{other:?}").to_lowercase(),
    }
}

/// Split a run of top-level elements the client wrote. Good enough for the
/// shapes here: no `>` inside attribute values or text.
fn split_elements(out: &str) -> Vec<String> {
    let mut parts = Vec::new();
    let mut depth = 0i32;
    let mut start = 0;
    let b = out.as_bytes();
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'<' {
            let close = out[i..].find('>').map(|c| i + c).unwrap();
            let tag = &out[i..=close];
            if tag.starts_with("</") {
                depth -= 1;
            } else if !tag.ends_with("/>") && !tag.starts_with("<?") {
                depth += 1;
            }
            i = close + 1;
            if depth == 0 {
                parts.push(out[start..i].to_owned());
                start = i;
            }
        } else {
            i += 1;
        }
    }
    parts
}

fn creds() -> Credentials {
    Credentials::new("me", "secret")
}

fn token_creds(password: &str) -> Credentials {
    Credentials {
        username: "me".into(),
        password: password.into(),
        fast_token: Some(FastToken::new("secret-token", "HT-SHA-256-NONE")),
        oauth_token: None,
    }
}

#[test]
fn the_header_names_the_account() {
    let mut s = Stream::new(Framing::Open, "example.com", creds());
    let opening = String::from_utf8(s.take_output()).unwrap();
    assert!(opening.contains(" from='me@example.com'"), "{opening}");

    // RFC 7395 `<open/>` carries it too.
    let mut s = Stream::new(Framing::Framed, "example.com", creds());
    let opening = String::from_utf8(s.take_output()).unwrap();
    assert!(opening.starts_with("<open ") && opening.contains(" from='me@example.com'"), "{opening}");

    // A bare stream has no account yet and a component has none at all.
    let mut s = Stream::new(Framing::Open, "example.com", creds()).with_mode(Mode::Bare);
    assert!(!String::from_utf8(s.take_output()).unwrap().contains("from="));
    let mut s = Stream::new(Framing::Open, "comp.example.com", Credentials::new("", "s"))
        .with_mode(Mode::Component);
    assert!(!String::from_utf8(s.take_output()).unwrap().contains("from="));
}

#[test]
fn a_password_login_authenticates_binds_and_asks_for_a_token_in_one_element() {
    let mut s = stream(creds());
    let (events, written) = drive(&mut s, &[sasl2_features(true), bound_success()], 0);

    assert_eq!(written.len(), 1, "one <authenticate/> and nothing else: {written:?}");
    let auth = &written[0];
    assert!(auth.is("authenticate", SASL2));
    assert_eq!(auth.attr("mechanism"), Some("PLAIN"));
    assert_eq!(
        auth.get_child("initial-response", SASL2).unwrap().text(),
        BASE64_STANDARD.encode(b"\0me\0secret")
    );
    let ua = auth.get_child("user-agent", SASL2).expect("user-agent");
    let id = ua.attr("id").expect("a user-agent id");
    assert_eq!(id.len(), 36, "a UUID: {id}");
    assert_eq!(id.matches('-').count(), 4, "a UUID: {id}");
    assert_eq!(ua.get_child("software", SASL2).unwrap().text(), "libtacky");
    let bind = auth.get_child("bind", BIND2).expect("bind 2 inline");
    assert_eq!(bind.get_child("tag", BIND2).unwrap().text(), "libtacky");
    assert_eq!(bind.get_child("enable", SM).and_then(|e| e.attr("resume")), Some("true"));
    assert!(bind.get_child("enable", CARBONS).is_some(), "carbons inside the bind");
    assert_eq!(
        auth.get_child("request-token", FAST).and_then(|r| r.attr("mechanism")),
        Some("HT-SHA-256-NONE"),
        "-NONE: the stream has no exporter, so -EXPR cannot be asked for"
    );
    assert!(auth.get_child("fast", FAST).is_none(), "no token was presented");
    assert!(auth.get_child("resume", SM).is_none(), "nothing to resume");

    assert_eq!(
        events,
        vec![
            "ready jid=me@example.com/abc resumed=false",
            "token tok-1 2036-01-01T00:00:00Z HT-SHA-256-NONE",
        ]
    );
    assert_eq!(s.state(), State::Active);
    assert!(s.sm_enabled());
    assert_eq!(s.resume_id(), Some("resume-1"));
    assert_eq!(s.inline_enabled(), [SM.to_owned(), CARBONS.to_owned()]);
}

#[test]
fn the_sasl2_login_is_identical_at_every_byte_boundary() {
    let mut s = stream(creds());
    let (reference, _) = drive(&mut s, &[sasl2_features(true), bound_success()], 0);
    for chunk in [1, 2, 3, 7, 13, 64] {
        let mut s = stream(creds());
        let (events, written) = drive(&mut s, &[sasl2_features(true), bound_success()], chunk);
        assert_eq!(events, reference, "chunk size {chunk}");
        assert_eq!(written.len(), 1, "chunk size {chunk}");
        assert_eq!(s.state(), State::Active, "chunk size {chunk}");
    }
}

#[test]
fn the_user_agent_id_is_stable_and_the_hosts_when_given() {
    let a = stream(creds()).with_resource("desk").user_agent_id();
    let b = stream(creds()).with_resource("desk").user_agent_id();
    let c = stream(creds()).with_resource("phone").user_agent_id();
    assert_eq!(a, b, "the same account and resource derive the same id");
    assert_ne!(a, c, "another resource is another device");
    assert_eq!(
        stream(creds()).with_user_agent("11111111-2222-4333-8444-555555555555").user_agent_id(),
        "11111111-2222-4333-8444-555555555555"
    );
}

#[test]
fn a_token_signs_in_with_ht_sha_256_none_and_checks_the_servers_proof() {
    let mut s = stream(token_creds(""));
    let (events, written) = drive(&mut s, &[sasl2_features(true)], 0);
    assert!(events.is_empty());
    let auth = &written[0];
    assert_eq!(auth.attr("mechanism"), Some("HT-SHA-256-NONE"));
    // `me NUL HMAC-SHA-256("secret-token", "Initiator")`, the known answer
    // from auth.rs, base64.
    assert_eq!(
        auth.get_child("initial-response", SASL2).unwrap().text(),
        "bWUAP23pK0XN3FDGAa0WZFj3tYdFZeOZ8wBrGvsD8LsD/4g="
    );
    let fast = auth.get_child("fast", FAST).expect("<fast/> announces a token login");
    assert_eq!(fast.attr("count"), Some("1"), "the first presentation of a token never used");
    assert_eq!(s.take_fast_count(), Some(1), "and the session hears of it, once");
    assert_eq!(s.take_fast_count(), None);
    assert_eq!(fast.attr("invalidate"), None);
    assert!(auth.get_child("request-token", FAST).is_none(), "a token login does not ask for another");
    assert!(auth.get_child("bind", BIND2).is_some());

    // The right "Responder" proof is accepted; the token event's mechanism
    // is the one the token was issued for.
    let success = format!(
        "<success xmlns='{SASL2}'><additional-data>{}</additional-data>\
         <authorization-identifier>me@example.com/abc</authorization-identifier>\
         <bound xmlns='{BIND2}'/></success>",
        BASE64_STANDARD.encode(ht_responder("secret-token", b""))
    );
    let (events, _) = drive(&mut s, &[success], 0);
    assert_eq!(events, vec!["ready jid=me@example.com/abc resumed=false"]);
    assert!(!s.sm_enabled(), "no <enabled/> in <bound/>");
    assert_eq!(s.inline_enabled(), [CARBONS.to_owned()]);
}

#[test]
fn a_wrong_or_missing_responder_proof_is_refused() {
    for data in [
        BASE64_STANDARD.encode(ht_responder("other-token", b"")),
        String::new(),
    ] {
        let mut s = stream(token_creds(""));
        let success = format!(
            "<success xmlns='{SASL2}'><additional-data>{data}</additional-data>\
             <authorization-identifier>me@example.com/abc</authorization-identifier>\
             <bound xmlns='{BIND2}'/></success>"
        );
        let (events, _) = drive(&mut s, &[sasl2_features(true), success], 0);
        assert_eq!(events.len(), 1, "{events:?}");
        assert!(
            events[0].starts_with("error authentication failed: server signature rejected"),
            "{events:?}"
        );
        assert_ne!(s.state(), State::Active);
    }
}

#[test]
fn a_rotated_token_arrives_with_the_mechanism_it_was_issued_for() {
    let mut s = stream(token_creds(""));
    let success = format!(
        "<success xmlns='{SASL2}'><additional-data>{}</additional-data>\
         <authorization-identifier>me@example.com/abc</authorization-identifier>\
         <bound xmlns='{BIND2}'/>\
         <token xmlns='{FAST}' token='tok-2' expiry='2036-02-01T00:00:00Z'/></success>",
        BASE64_STANDARD.encode(ht_responder("secret-token", b""))
    );
    let (events, _) = drive(&mut s, &[sasl2_features(true), success], 0);
    assert_eq!(
        events,
        vec![
            "ready jid=me@example.com/abc resumed=false",
            "token tok-2 2036-02-01T00:00:00Z HT-SHA-256-NONE",
        ]
    );
}

#[test]
fn count_and_invalidate_travel_with_the_token_and_invalidate_asks_for_a_replacement() {
    let mut creds = token_creds("");
    let t = creds.fast_token.as_mut().unwrap();
    t.count = Some(3);
    t.invalidate = true;
    let mut s = stream(creds);
    let (_, written) = drive(&mut s, &[sasl2_features(true)], 0);
    let auth = &written[0];
    let fast = auth.get_child("fast", FAST).unwrap();
    assert_eq!(fast.attr("count"), Some("4"), "one more than the three before");
    assert_eq!(fast.attr("invalidate"), Some("true"));
    assert_eq!(
        auth.get_child("request-token", FAST).and_then(|r| r.attr("mechanism")),
        Some("HT-SHA-256-NONE")
    );
}

#[test]
fn a_refused_token_falls_back_to_the_password_on_the_same_stream() {
    let mut s = stream(token_creds("secret"));
    let failure = format!("<failure xmlns='{SASL2}'><not-authorized xmlns='{SASL}'/></failure>");
    let (events, written) = drive(&mut s, &[sasl2_features(true), failure], 0);
    assert_eq!(events, vec!["token-rejected not-authorized"]);
    assert_eq!(written.len(), 2, "{written:?}");
    assert_eq!(written[0].attr("mechanism"), Some("HT-SHA-256-NONE"));
    assert_eq!(written[1].attr("mechanism"), Some("PLAIN"));
    assert!(written[1].get_child("fast", FAST).is_none());
    assert!(
        written[1].get_child("request-token", FAST).is_some(),
        "the password login asks for a replacement token"
    );
    assert_eq!(s.state(), State::Authenticating);
    let (events, _) = drive(&mut s, &[bound_success()], 0);
    assert_eq!(events[0], "ready jid=me@example.com/abc resumed=false");
}

#[test]
fn a_refused_token_with_no_password_is_final() {
    let mut s = stream(token_creds(""));
    let failure = format!("<failure xmlns='{SASL2}'><not-authorized xmlns='{SASL}'/></failure>");
    let (events, written) = drive(&mut s, &[sasl2_features(true), failure], 0);
    assert_eq!(written.len(), 1);
    assert_eq!(
        events,
        vec!["token-rejected not-authorized", "error authentication failed: not-authorized"]
    );
}

#[test]
fn a_none_token_is_not_presented_on_a_cleartext_stream() {
    // Not `stream()`: this one is unencrypted and allowed to stay so.
    let mut s = Stream::new(Framing::Open, "example.com", token_creds("secret")).with_allow_plain(true);
    let feats = format!(
        "{}<stream:features>\
         <mechanisms xmlns='{SASL}'><mechanism>SCRAM-SHA-256</mechanism></mechanisms>\
         <authentication xmlns='{SASL2}'><mechanism>SCRAM-SHA-256</mechanism><inline>\
         <fast xmlns='{FAST}'><mechanism>HT-SHA-256-NONE</mechanism></fast>\
         </inline></authentication></stream:features>",
        header()
    );
    let (_, written) = drive(&mut s, &[feats], 0);
    assert_eq!(written[0].attr("mechanism"), Some("SCRAM-SHA-256"), "the password, not the token");
    assert!(written[0].get_child("request-token", FAST).is_none(), "and no unbound token is asked for");
}

#[test]
fn a_token_for_a_binding_the_stream_lacks_is_an_explicit_error() {
    let creds = Credentials {
        username: "me".into(),
        password: String::new(),
        fast_token: Some(FastToken::new("t", "HT-SHA-256-EXPR")),
        oauth_token: None,
    };
    let mut s = stream(creds);
    let (events, written) = drive(&mut s, &[sasl2_features(true)], 0);
    assert!(written.is_empty());
    assert_eq!(events.len(), 1);
    assert!(events[0].contains("HT-SHA-256-EXPR") && events[0].contains("no password"), "{events:?}");
}

#[test]
fn a_continue_with_an_unknown_task_is_a_failure() {
    let mut s = stream(creds());
    let cont = format!(
        "<continue xmlns='{SASL2}'><tasks><task>UPGR-SCRAM-SHA-512</task></tasks></continue>"
    );
    let (events, _) = drive(&mut s, &[sasl2_features(false), cont], 0);
    assert_eq!(events.len(), 1);
    assert!(events[0].contains("UPGR-SCRAM-SHA-512"), "{events:?}");
}

#[test]
fn a_success_without_bound_continues_with_the_features_and_no_restart() {
    let mut s = stream(creds());
    let success = format!(
        "<success xmlns='{SASL2}'><authorization-identifier>me@example.com</authorization-identifier></success>"
    );
    let feats = format!("<stream:features><bind xmlns='{BIND}'/><sm xmlns='{SM}'/></stream:features>");
    let (events, written) = drive(&mut s, &[sasl2_features(false), success, feats], 0);
    assert!(events.is_empty(), "{events:?}");
    assert_eq!(written.len(), 2, "{written:?}");
    assert!(written[0].is("authenticate", SASL2));
    assert_eq!(written[1].name(), "iq", "the RFC 6120 bind, with no header between");
    assert_eq!(s.state(), State::Binding);
}

#[test]
fn a_resume_goes_inline_and_a_resumed_stream_is_ready_at_once() {
    let resume = Resume { id: "prev-1".into(), inbound_h: 5, sent_h: 0 };
    let mut s = stream(creds()).with_resume(resume.clone());
    let (_, written) = drive(&mut s, &[sasl2_features(false)], 0);
    let auth = &written[0];
    let r = auth.get_child("resume", SM).expect("inline resume");
    assert_eq!(r.attr("previd"), Some("prev-1"));
    assert_eq!(r.attr("h"), Some("5"));
    assert!(auth.get_child("bind", BIND2).is_some(), "and bind, should the resume fail");

    let success = format!(
        "<success xmlns='{SASL2}'><authorization-identifier>me@example.com/abc</authorization-identifier>\
         <resumed xmlns='{SM}' previd='prev-1' h='2'/></success>"
    );
    let (events, _) = drive(&mut s, &[success], 0);
    assert_eq!(events, vec!["ready jid= resumed=true"]);
    assert!(s.sm_enabled());
    assert_eq!(s.resume_id(), Some("prev-1"));
    assert_eq!(s.outbound_h(), 2);
    assert_eq!(s.inbound_h(), 5);

    // The refusal: the count the server reports is kept, the bind stands.
    let mut s = stream(creds()).with_resume(resume);
    let failed = format!(
        "<success xmlns='{SASL2}'><authorization-identifier>me@example.com/abc</authorization-identifier>\
         <failed xmlns='{SM}' h='1'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>\
         <bound xmlns='{BIND2}'><enabled xmlns='{SM}' id='resume-2' resume='true'/></bound></success>"
    );
    let (events, _) = drive(&mut s, &[sasl2_features(false), failed], 0);
    assert_eq!(events, vec!["ready jid=me@example.com/abc resumed=false"]);
    assert_eq!(s.resume_failed_h(), Some(1));
    assert_eq!(s.inbound_h(), 0);
    assert_eq!(s.resume_id(), Some("resume-2"));
}

/// A server with SASL2 but neither inline SM nor Bind 2 (no SASL2-SM or
/// Bind 2 module) is never asked about the resume in the `<authenticate/>`,
/// so a `<success/>` that binds nothing has not refused it: the resume goes
/// out on its own once the post-authentication features offer `<sm/>`, and
/// a connection lost before then keeps the id.
#[test]
fn a_resume_the_sasl2_offer_had_no_room_for_goes_out_after_the_success() {
    let offer = format!(
        "{}<stream:features>\
         <authentication xmlns='{SASL2}'><mechanism>PLAIN</mechanism></authentication>\
         </stream:features>",
        header()
    );
    let resume = Resume { id: "sid-1".into(), inbound_h: 7, sent_h: 0 };
    let mut s = stream(creds()).with_resume(resume);
    let (_, written) = drive(&mut s, &[offer], 0);
    assert!(written[0].is("authenticate", SASL2));
    assert!(written[0].get_child("resume", SM).is_none(), "the offer had no inline <sm/>");

    let success = format!(
        "<success xmlns='{SASL2}'><authorization-identifier>me@example.com</authorization-identifier></success>"
    );
    let (events, _) = drive(&mut s, &[success], 0);
    assert!(events.is_empty(), "{events:?}");
    assert!(!s.resume_refused(), "nobody was asked about the resume");

    let feats = format!("<stream:features><bind xmlns='{BIND}'/><sm xmlns='{SM}'/></stream:features>");
    let (events, written) = drive(&mut s, &[feats], 0);
    assert!(events.is_empty(), "{events:?}");
    assert_eq!(written.len(), 1, "{written:?}");
    assert!(written[0].is("resume", SM), "{written:?}");
    assert_eq!(written[0].attr("previd"), Some("sid-1"));
    assert_eq!(written[0].attr("h"), Some("7"));
    assert!(!s.resume_refused());
    assert_eq!(s.inbound_h(), 7, "the old stream's count stands until the server answers");
}

#[test]
fn a_server_without_sasl2_gets_the_rfc_6120_login() {
    let mut s = stream(creds());
    let feats = format!(
        "{}<stream:features><mechanisms xmlns='{SASL}'><mechanism>PLAIN</mechanism></mechanisms></stream:features>",
        header()
    );
    let (_, written) = drive(&mut s, &[feats], 0);
    assert!(written[0].is("auth", SASL), "{:?}", written[0]);
}

fn token_success(extra: &str) -> String {
    format!(
        "<success xmlns='{SASL2}'><additional-data>{}</additional-data>\
         <authorization-identifier>me@example.com/abc</authorization-identifier>\
         <bound xmlns='{BIND2}'/>{extra}</success>",
        BASE64_STANDARD.encode(ht_responder("secret-token", b""))
    )
}

/// A token past the expiry the server gave is presented all the same: the
/// expiry is read against the device's clock, which may run ahead, so the
/// server judges it. With a password and without one, it is the token that
/// goes out, and nothing is reported dead before the server says so.
#[test]
fn a_token_past_its_stored_expiry_is_still_presented() {
    for password in ["secret", ""] {
        let mut creds = token_creds(password);
        creds.fast_token.as_mut().unwrap().expiry = Some("2020-01-01T00:00:00Z".into());
        let mut s = stream(creds);
        let (events, written) = drive(&mut s, &[sasl2_features(true)], 0);
        assert!(events.is_empty(), "{events:?}");
        assert_eq!(written[0].attr("mechanism"), Some("HT-SHA-256-NONE"), "the token, password {password:?}");
        assert_eq!(s.take_fast_count(), Some(1));
    }
}

/// XEP-0484 §3.5: a token presented with `invalidate` is gone once it has
/// worked. A `<success/>` that brings a replacement replaces it; one that
/// does not leaves the host nothing, and says so.
#[test]
fn an_invalidated_token_without_a_replacement_is_reported_dead() {
    let mut creds = token_creds("");
    creds.fast_token.as_mut().unwrap().invalidate = true;
    let mut s = stream(creds.clone());
    let (events, _) = drive(&mut s, &[sasl2_features(true), token_success("")], 0);
    assert_eq!(events, vec!["ready jid=me@example.com/abc resumed=false", "token-rejected invalidated"]);
    let mut s = stream(creds);
    let (events, _) = drive(
        &mut s,
        &[sasl2_features(true), token_success(&format!("<token xmlns='{FAST}' token='tok-3'/>"))],
        0,
    );
    assert_eq!(events, vec!["ready jid=me@example.com/abc resumed=false", "token tok-3  HT-SHA-256-NONE"]);
}

fn upgrade_features() -> String {
    format!(
        "{}<stream:features><authentication xmlns='{SASL2}'><mechanism>PLAIN</mechanism>\
         <upgrade xmlns='urn:xmpp:sasl:upgrade:0'>UPGR-SCRAM-SHA-256</upgrade>\
         <upgrade xmlns='urn:xmpp:sasl:upgrade:0'>UPGR-SCRAM-SHA-512</upgrade>\
         </authentication></stream:features>",
        header()
    )
}

/// XEP-0480 on the wire: the upgrades this client can compute are asked
/// for, `<next/>` names the one the server's `<continue/>` chose, and the
/// salt is answered with the salted password -- RFC 5802's Hi() of the
/// password, which PBKDF2 gives independently.
#[test]
fn an_upgrade_is_asked_for_and_its_salt_answered_with_the_salted_password() {
    let mut s = stream(creds());
    let (_, written) = drive(&mut s, &[upgrade_features()], 0);
    let ups: Vec<String> = written[0]
        .children()
        .filter(|c| c.is("upgrade", "urn:xmpp:sasl:upgrade:0"))
        .map(|c| c.text())
        .collect();
    assert_eq!(ups, vec!["UPGR-SCRAM-SHA-256"], "only what this client can compute");
    let (events, written) = drive(
        &mut s,
        &[format!("<continue xmlns='{SASL2}'><tasks><task>UPGR-SCRAM-SHA-256</task></tasks></continue>")],
        0,
    );
    assert!(events.is_empty(), "{events:?}");
    assert!(written[0].is("next", SASL2) && written[0].attr("task") == Some("UPGR-SCRAM-SHA-256"), "{:?}", written[0]);
    let (events, written) = drive(
        &mut s,
        &[format!(
            "<task-data xmlns='{SASL2}'><salt xmlns='urn:xmpp:scram-upgrade:0' iterations='4096'>{}</salt></task-data>",
            BASE64_STANDARD.encode(b"salt")
        )],
        0,
    );
    assert!(events.is_empty(), "{events:?}");
    let hash = written[0].get_child("hash", "urn:xmpp:scram-upgrade:0").expect("the hash").text();
    // PBKDF2-HMAC-SHA-256("secret", "salt", 4096), 32 bytes (Python's hashlib).
    assert_eq!(hash, "YJpitbaHumWSsSpVLHn+O/GeThRaFnt5W3rKteifoPY=");
    let (events, _) = drive(
        &mut s,
        &[format!(
            "<success xmlns='{SASL2}'><authorization-identifier>me@example.com/abc</authorization-identifier>\
             <bound xmlns='{BIND2}'/></success>"
        )],
        0,
    );
    assert_eq!(events, vec!["ready jid=me@example.com/abc resumed=false"]);
}

#[test]
fn an_upgrade_that_would_cost_too_many_iterations_is_refused() {
    let mut s = stream(creds());
    let _ = drive(&mut s, &[upgrade_features()], 0);
    let _ = drive(
        &mut s,
        &[format!("<continue xmlns='{SASL2}'><tasks><task>UPGR-SCRAM-SHA-256</task></tasks></continue>")],
        0,
    );
    let (events, written) = drive(
        &mut s,
        &[format!(
            "<task-data xmlns='{SASL2}'><salt xmlns='urn:xmpp:scram-upgrade:0' iterations='2000000'>c2FsdA==</salt></task-data>"
        )],
        0,
    );
    assert!(written.is_empty());
    assert!(events.len() == 1 && events[0].contains("more than the 1000000"), "{events:?}");
}

// ---------------------------------------------------------------------------
// XEP-0493: OAuth Client Login

fn oauth_creds(password: &str) -> Credentials {
    let mut c = Credentials::new("me", password);
    c.oauth_token = Some("oauth-tok".into());
    c
}

/// ejabberd's offer with `mechs` beside PLAIN, in both lists, FAST inline.
fn oauth_features(mechs: &[&str], sasl2: bool) -> String {
    let m: String = mechs.iter().map(|m| format!("<mechanism>{m}</mechanism>")).collect();
    let auth = if sasl2 {
        format!(
            "<authentication xmlns='{SASL2}'><mechanism>PLAIN</mechanism>{m}<inline>\
             <bind xmlns='{BIND2}'/>\
             <fast xmlns='{FAST}'><mechanism>HT-SHA-256-NONE</mechanism></fast>\
             </inline></authentication>"
        )
    } else {
        String::new()
    };
    format!(
        "{}<stream:features><mechanisms xmlns='{SASL}'><mechanism>PLAIN</mechanism>{m}</mechanisms>{auth}</stream:features>",
        header()
    )
}

/// RFC 7628 §3.2.2's error challenge, as Prosody sends it.
fn oauth_challenge(ns: &str) -> String {
    let json = r#"{"status":"invalid_token","scope":"xmpp","openid-configuration":"https:\/\/example.com\/.well-known\/oauth-authorization-server"}"#;
    format!("<challenge xmlns='{ns}'>{}</challenge>", BASE64_STANDARD.encode(json))
}

fn initial_of(el: &Element, ns: &str) -> Vec<u8> {
    let text = if ns == SASL2 { el.get_child("initial-response", SASL2).unwrap().text() } else { el.text() };
    BASE64_STANDARD.decode(text.trim()).unwrap()
}

#[test]
fn an_oauth_token_signs_in_with_oauthbearer_and_asks_for_a_fast_token() {
    let mut s = stream(oauth_creds(""));
    let (events, written) = drive(&mut s, &[oauth_features(&["OAUTHBEARER", "X-OAUTH2"], true), bound_success()], 0);
    let auth = &written[0];
    assert_eq!(auth.attr("mechanism"), Some("OAUTHBEARER"));
    assert_eq!(initial_of(auth, SASL2), b"n,a=me@example.com,\x01auth=Bearer oauth-tok\x01\x01");
    assert_eq!(
        auth.get_child("request-token", FAST).and_then(|r| r.attr("mechanism")),
        Some("HT-SHA-256-NONE"),
        "an OAuth login asks for a FAST token, so the device stops needing OAuth"
    );
    assert!(auth.get_child("fast", FAST).is_none());
    assert!(auth.get_child("bind", BIND2).is_some());
    assert_eq!(
        events,
        vec!["ready jid=me@example.com/abc resumed=false", "token tok-1 2036-01-01T00:00:00Z HT-SHA-256-NONE"]
    );
}

#[test]
fn a_fast_token_still_comes_before_the_oauth_token() {
    let mut creds = oauth_creds("");
    creds.fast_token = Some(FastToken::new("secret-token", "HT-SHA-256-NONE"));
    let mut s = stream(creds);
    let (_, written) = drive(&mut s, &[oauth_features(&["OAUTHBEARER"], true)], 0);
    assert_eq!(written[0].attr("mechanism"), Some("HT-SHA-256-NONE"));
    // Refused: the OAuth token is next, not the (absent) password.
    let failure = format!("<failure xmlns='{SASL2}'><not-authorized xmlns='{SASL}'/></failure>");
    let (events, written) = drive(&mut s, &[failure], 0);
    assert_eq!(events, vec!["token-rejected not-authorized"]);
    assert_eq!(written[0].attr("mechanism"), Some("OAUTHBEARER"));
}

#[test]
fn x_oauth2_is_used_when_the_server_has_no_oauthbearer() {
    for sasl2 in [true, false] {
        let mut s = stream(oauth_creds("secret"));
        let (_, written) = drive(&mut s, &[oauth_features(&["X-OAUTH2"], sasl2)], 0);
        let ns = if sasl2 { SASL2 } else { SASL };
        assert_eq!(written[0].attr("mechanism"), Some("X-OAUTH2"), "sasl2={sasl2}");
        assert_eq!(initial_of(&written[0], ns), b"\0me\0oauth-tok");
        assert!(
            written[0].get_child("upgrade", "urn:xmpp:sasl:upgrade:0").is_none(),
            "no SCRAM upgrade on an OAuth login"
        );
    }
}

#[test]
fn an_oauth_token_with_no_mechanism_for_it_and_no_password_is_an_explicit_error() {
    let mut s = stream(oauth_creds(""));
    let (events, written) = drive(&mut s, &[oauth_features(&[], true)], 0);
    assert!(written.is_empty(), "{written:?}");
    assert_eq!(events.len(), 1);
    assert!(events[0].contains("neither OAUTHBEARER nor X-OAUTH2"), "{events:?}");
}

#[test]
fn a_refused_oauth_token_answers_the_challenge_and_falls_back_to_the_password() {
    let mut s = stream(oauth_creds("secret"));
    let (events, written) = drive(&mut s, &[oauth_features(&["OAUTHBEARER"], true), oauth_challenge(SASL2)], 0);
    assert!(events.is_empty(), "no discovery event on a login: {events:?}");
    assert_eq!(written.len(), 2);
    assert!(written[1].is("response", SASL2));
    assert_eq!(BASE64_STANDARD.decode(written[1].text()).unwrap(), [1], "a lone ^A (RFC 7628 §3.2.3)");

    let failure = format!("<failure xmlns='{SASL2}'><not-authorized xmlns='{SASL}'/></failure>");
    let (events, written) = drive(&mut s, &[failure], 0);
    assert_eq!(events, vec!["oauth-rejected not-authorized"]);
    assert_eq!(written.len(), 1);
    assert_eq!(written[0].attr("mechanism"), Some("PLAIN"), "the password, on the same stream");
    assert_eq!(initial_of(&written[0], SASL2), b"\0me\0secret");
    assert!(written[0].get_child("request-token", FAST).is_some());
    let (events, _) = drive(&mut s, &[bound_success()], 0);
    assert_eq!(events[0], "ready jid=me@example.com/abc resumed=false");
}

#[test]
fn a_refused_oauth_token_with_no_password_is_final() {
    for sasl2 in [true, false] {
        let ns = if sasl2 { SASL2 } else { SASL };
        let mut s = stream(oauth_creds(""));
        let failure = if sasl2 {
            format!("<failure xmlns='{SASL2}'><not-authorized xmlns='{SASL}'/></failure>")
        } else {
            format!("<failure xmlns='{SASL}'><not-authorized/></failure>")
        };
        let (events, written) =
            drive(&mut s, &[oauth_features(&["OAUTHBEARER"], sasl2), oauth_challenge(ns), failure], 0);
        assert_eq!(written.len(), 2, "sasl2={sasl2}: {written:?}");
        assert_eq!(
            events,
            vec!["oauth-rejected not-authorized", "error authentication failed: not-authorized"],
            "sasl2={sasl2}"
        );
    }
}

#[test]
fn an_oauth_token_signs_in_over_rfc_6120_sasl_and_a_refused_one_retries_with_the_password() {
    let mut s = stream(oauth_creds("secret"));
    let (_, written) = drive(&mut s, &[oauth_features(&["OAUTHBEARER"], false)], 0);
    assert!(written[0].is("auth", SASL));
    assert_eq!(written[0].attr("mechanism"), Some("OAUTHBEARER"));
    assert_eq!(initial_of(&written[0], SASL), b"n,a=me@example.com,\x01auth=Bearer oauth-tok\x01\x01");
    let failure = format!("<failure xmlns='{SASL}'><not-authorized/></failure>");
    let (events, written) = drive(&mut s, &[oauth_challenge(SASL), failure], 0);
    assert_eq!(events, vec!["oauth-rejected not-authorized"]);
    assert!(written[0].is("response", SASL));
    assert!(written[1].is("auth", SASL), "RFC 6120 §6.4.5: another <auth/> after the failure");
    assert_eq!(written[1].attr("mechanism"), Some("PLAIN"));

    // Accepted: the stream restarts, as after any RFC 6120 success.
    let mut s = stream(oauth_creds(""));
    let _ = drive(&mut s, &[oauth_features(&["OAUTHBEARER"], false)], 0);
    s.feed(format!("<success xmlns='{SASL}'/>").as_bytes());
    assert!(s.poll().unwrap().is_none());
    assert_eq!(s.state(), State::Opening);
    assert!(String::from_utf8(s.take_output()).unwrap().contains("<stream:stream"), "the restart header");
}

#[test]
fn a_discovery_dial_reports_the_providers_url_and_never_sends_a_credential() {
    for sasl2 in [true, false] {
        let ns = if sasl2 { SASL2 } else { SASL };
        let mut creds = oauth_creds("secret");
        creds.fast_token = Some(FastToken::new("secret-token", "HT-SHA-256-NONE"));
        let mut s = stream(creds).with_oauth_discover(true);
        let failure = if sasl2 {
            format!("<failure xmlns='{SASL2}'><not-authorized xmlns='{SASL}'/></failure>")
        } else {
            format!("<failure xmlns='{SASL}'><not-authorized/></failure>")
        };
        let (events, written) = drive(
            &mut s,
            &[oauth_features(&["OAUTHBEARER", "X-OAUTH2"], sasl2), oauth_challenge(ns), failure],
            0,
        );
        assert_eq!(
            events,
            vec![
                "oauth-discovery https://example.com/.well-known/oauth-authorization-server scope=xmpp",
                "error authentication failed: OAuth discovery complete: the server answered not-authorized",
            ],
            "sasl2={sasl2}"
        );
        assert_eq!(written.len(), 2, "sasl2={sasl2}: {written:?}");
        assert_eq!(written[0].attr("mechanism"), Some("OAUTHBEARER"));
        assert_eq!(initial_of(&written[0], ns), b"n,a=me@example.com,\x01auth=Bearer \x01\x01", "an empty token");
        assert!(written[0].children().all(|c| c.name() == "initial-response"), "nothing else: {:?}", written[0]);
        assert_eq!(BASE64_STANDARD.decode(written[1].text()).unwrap(), [1]);
        let all = format!("{written:?}");
        for secret in ["secret", "oauth-tok", BASE64_STANDARD.encode("secret").as_str()] {
            assert!(!all.contains(secret), "sasl2={sasl2}: {secret} went out: {all}");
        }
    }
}

/// The URL goes to the host's browser and HTTP: https, or http to this
/// machine (the host's own rule), and no control characters.
#[test]
fn a_discovery_dial_reports_only_an_https_or_loopback_url() {
    for (url, ok) in [
        ("https://example.com/m", true),
        ("http://127.0.0.1:5280/.well-known/oauth-authorization-server", true),
        ("http://localhost/m", true),
        ("http://example.com/m", false),
        ("javascript:alert(1)", false),
        ("file:///etc/passwd", false),
        ("https://example.com/\nforged log line", false),
        ("http://127.0.0.1.evil.com/m", false),
    ] {
        let mut s = stream(oauth_creds("")).with_oauth_discover(true);
        let json = format!(r#"{{"status":"invalid_token","openid-configuration":"{url}"}}"#);
        let challenge = format!("<challenge xmlns='{SASL2}'>{}</challenge>", BASE64_STANDARD.encode(json));
        let failure = format!("<failure xmlns='{SASL2}'><not-authorized xmlns='{SASL}'/></failure>");
        let (events, _) = drive(&mut s, &[oauth_features(&["OAUTHBEARER"], true), challenge, failure], 0);
        assert_eq!(events[0].starts_with("oauth-discovery "), ok, "{url}: {events:?}");
    }
}

#[test]
fn a_discovery_dial_to_a_server_without_oauthbearer_ends_before_sending_anything() {
    for sasl2 in [true, false] {
        let mut s = stream(oauth_creds("secret")).with_oauth_discover(true);
        let (events, written) = drive(&mut s, &[oauth_features(&["X-OAUTH2"], sasl2)], 0);
        assert!(written.is_empty(), "{written:?}");
        assert_eq!(
            events,
            vec!["error authentication failed: the server offers no OAUTHBEARER (XEP-0493)"],
            "sasl2={sasl2}"
        );
    }
}

#[test]
fn a_failure_that_says_nothing_against_the_oauth_token_keeps_it_and_tries_nothing_else() {
    for condition in ["temporary-auth-failure", "aborted", "account-disabled", "malformed-request"] {
        let mut s = stream(oauth_creds("secret"));
        let failure = format!("<failure xmlns='{SASL2}'><{condition} xmlns='{SASL}'/></failure>");
        let (events, written) = drive(&mut s, &[oauth_features(&["OAUTHBEARER"], true), failure], 0);
        assert_eq!(events, vec![format!("error authentication failed: {condition}")], "no rejection event");
        assert_eq!(written.len(), 1, "{condition}: the password is not tried: {written:?}");
    }
    // The ones that do say it: dead, reported, and the password next.
    let mut s = stream(oauth_creds("secret"));
    let failure = format!("<failure xmlns='{SASL2}'><credentials-expired xmlns='{SASL}'/></failure>");
    let (events, written) = drive(&mut s, &[oauth_features(&["OAUTHBEARER"], true), failure], 0);
    assert_eq!(events, vec!["oauth-rejected credentials-expired"]);
    assert_eq!(written[1].attr("mechanism"), Some("PLAIN"));
    // An unnamed failure after an `invalid_token` challenge: the status names it.
    let mut s = stream(oauth_creds(""));
    let failure = format!("<failure xmlns='{SASL2}'/>");
    let (events, _) = drive(&mut s, &[oauth_features(&["OAUTHBEARER"], true), oauth_challenge(SASL2), failure], 0);
    assert_eq!(events, vec!["oauth-rejected invalid_token", "error authentication failed: undefined-condition"]);
}

#[test]
fn a_discovery_dial_is_refused_on_an_unencrypted_stream() {
    for sasl2 in [true, false] {
        let mut s = Stream::new(Framing::Open, "example.com", oauth_creds(""))
            .with_allow_plain(true)
            .with_oauth_discover(true);
        let (events, written) = drive(&mut s, &[oauth_features(&["OAUTHBEARER"], sasl2)], 0);
        assert!(written.is_empty(), "sasl2={sasl2}: {written:?}");
        assert_eq!(events.len(), 1, "sasl2={sasl2}: {events:?}");
        assert!(events[0].contains("OAuth discovery needs TLS"), "sasl2={sasl2}: {events:?}");
    }
}

/// A refused credential is reported even when the retry after it has
/// nothing to sign in with: otherwise the host keeps the dead one.
#[test]
fn a_refusal_is_reported_before_the_error_of_a_retry_that_cannot_start() {
    // A refused FAST token, an OAuth token the server has no mechanism for.
    let mut creds = oauth_creds("");
    creds.fast_token = Some(FastToken::new("secret-token", "HT-SHA-256-NONE"));
    let mut s = stream(creds);
    let failure = format!("<failure xmlns='{SASL2}'><not-authorized xmlns='{SASL}'/></failure>");
    let (events, _) = drive(&mut s, &[oauth_features(&[], true), failure], 0);
    assert_eq!(events.len(), 2, "{events:?}");
    assert_eq!(events[0], "token-rejected not-authorized");
    assert!(events[1].contains("neither OAUTHBEARER nor X-OAUTH2"), "{events:?}");

    // A refused OAuth token over RFC 6120, a password no offered mechanism takes.
    let mut s = stream(oauth_creds("secret"));
    let feats = format!(
        "{}<stream:features><mechanisms xmlns='{SASL}'><mechanism>OAUTHBEARER</mechanism></mechanisms></stream:features>",
        header()
    );
    let failure = format!("<failure xmlns='{SASL}'><not-authorized/></failure>");
    let (events, _) = drive(&mut s, &[feats, failure], 0);
    assert_eq!(events, vec!["oauth-rejected not-authorized", "error no supported SASL mechanism offered"]);
}

#[test]
fn a_discovery_dial_never_signs_in_even_when_the_server_takes_the_empty_token() {
    for sasl2 in [true, false] {
        let mut s = stream(oauth_creds("")).with_oauth_discover(true);
        let success = if sasl2 { bound_success() } else { format!("<success xmlns='{SASL}'/>") };
        let (events, _) = drive(&mut s, &[oauth_features(&["OAUTHBEARER"], sasl2), success], 0);
        assert_eq!(events.len(), 1, "sasl2={sasl2}: {events:?}");
        assert!(events[0].contains("accepted an empty token"), "sasl2={sasl2}: {events:?}");
        assert_ne!(s.state(), State::Active);
        assert_ne!(s.state(), State::Opening, "no restart either");
    }
}

const CSI: &str = "urn:xmpp:csi:0";

/// ejabberd's offer with `mod_client_state`: XEP-0352 among the Bind 2
/// inline features, the only place a client that binds inside SASL2 hears
/// of it, since no post-authentication features follow.
fn sasl2_features_with_csi() -> String {
    sasl2_features(false).replace(
        &format!("<feature var='{SM}'/></inline></bind>"),
        &format!("<feature var='{SM}'/><feature var='{CSI}'/></inline></bind>"),
    )
}

/// A Bind 2 `<bound/>` leaves the stream with what the offer said a bound
/// session has, not the pre-authentication list: CSI is offered, and the
/// mechanisms are gone. A fresh session is active, so nothing went inline.
#[test]
fn csi_named_inline_in_bind_2_is_offered_once_bound() {
    let mut s = stream(creds());
    let (_, written) = drive(&mut s, &[sasl2_features_with_csi()], 0);
    let bind = written[0].get_child("bind", BIND2).expect("bind inline");
    assert!(bind.children().all(|c| c.ns() != CSI), "an active host says nothing: {bind:?}");
    let (events, _) = drive(&mut s, &[bound_success()], 0);
    assert_eq!(events[0], "ready jid=me@example.com/abc resumed=false", "{events:?}");
    assert!(s.csi_offered());
    assert_eq!(s.features(), [CARBONS, SM, CSI]);
    assert!(!s.inline_enabled().iter().any(|f| f == CSI), "{:?}", s.inline_enabled());
    assert!(s.set_csi(false));
    assert_eq!(String::from_utf8(s.take_output()).unwrap(), format!("<inactive xmlns='{CSI}'/>"));
    assert!(s.set_csi(true));
    assert_eq!(String::from_utf8(s.take_output()).unwrap(), format!("<active xmlns='{CSI}'/>"));
}

/// XEP-0386 §3.2: an inactive host says so inside the bind, and the bound
/// stream names CSI among what Bind 2 enabled, so nothing need follow.
#[test]
fn an_inactive_host_says_inactive_inside_the_bind() {
    let mut s = stream(creds()).with_csi_inactive(true);
    let (_, written) = drive(&mut s, &[sasl2_features_with_csi()], 0);
    let bind = written[0].get_child("bind", BIND2).expect("bind inline");
    assert!(bind.get_child("inactive", CSI).is_some(), "{bind:?}");
    assert!(bind.get_child("active", CSI).is_none());
    let (events, _) = drive(&mut s, &[bound_success()], 0);
    assert_eq!(events[0], "ready jid=me@example.com/abc resumed=false", "{events:?}");
    assert!(s.csi_offered());
    assert!(s.inline_enabled().iter().any(|f| f == CSI), "{:?}", s.inline_enabled());
}

/// A server that does not name CSI inline is not told about it inside the
/// bind, and the bound stream does not offer it: `set_csi` stays silent.
#[test]
fn csi_absent_from_bind_2_is_neither_said_inline_nor_offered() {
    let mut s = stream(creds()).with_csi_inactive(true);
    let (_, written) = drive(&mut s, &[sasl2_features(false)], 0);
    let bind = written[0].get_child("bind", BIND2).expect("bind inline");
    assert!(bind.children().all(|c| c.ns() != CSI), "{bind:?}");
    let (events, _) = drive(&mut s, &[bound_success()], 0);
    assert_eq!(events[0], "ready jid=me@example.com/abc resumed=false", "{events:?}");
    assert!(!s.csi_offered());
    assert_eq!(s.features(), [CARBONS, SM], "the pre-authentication list is gone");
    assert!(!s.set_csi(false));
    assert!(s.take_output().is_empty());
}

/// An inline `<resumed/>` keeps the offer's word on CSI: the bind (and the
/// `<inactive/>` in it) was not used, so nothing is recorded as enabled and
/// the host says its state again over the resumed stream.
#[test]
fn an_inline_resume_keeps_csi_offered_and_enables_nothing() {
    let resume = Resume { id: "prev-1".into(), inbound_h: 5, sent_h: 0 };
    let mut s = stream(creds()).with_resume(resume).with_csi_inactive(true);
    let (_, written) = drive(&mut s, &[sasl2_features_with_csi()], 0);
    assert!(written[0].get_child("resume", SM).is_some());
    let success = format!(
        "<success xmlns='{SASL2}'><authorization-identifier>me@example.com/abc</authorization-identifier>\
         <resumed xmlns='{SM}' previd='prev-1' h='0'/></success>"
    );
    let (events, _) = drive(&mut s, &[success], 0);
    assert_eq!(events, vec!["ready jid= resumed=true"]);
    assert!(s.csi_offered());
    assert!(s.inline_enabled().is_empty(), "{:?}", s.inline_enabled());
    assert!(s.set_csi(false));
    assert_eq!(String::from_utf8(s.take_output()).unwrap(), format!("<inactive xmlns='{CSI}'/>"));
}

/// Features the server sends after a SASL2 bind replace what the offer
/// said: they are the server's own post-authentication list.
#[test]
fn features_after_a_sasl2_bind_replace_the_inline_list() {
    let mut s = stream(creds());
    let late = format!("<stream:features><csi xmlns='{CSI}'/><ver xmlns='urn:xmpp:features:rosterver'/></stream:features>");
    let (events, _) = drive(&mut s, &[sasl2_features(false), bound_success(), late], 0);
    assert_eq!(events[0], "ready jid=me@example.com/abc resumed=false", "{events:?}");
    assert!(!events.iter().any(|e| e.starts_with("stanza")), "{events:?}");
    assert_eq!(s.features(), [CSI, "urn:xmpp:features:rosterver"]);
    assert!(s.csi_offered());
}
