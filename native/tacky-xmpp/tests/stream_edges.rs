//! Stream negotiation's edges past `cov_stream.rs`: the debug form of every
//! event, the console at the server's footer, an OAuth token refused where
//! the password has nothing to sign in with, input after a refused SASL
//! exchange, and XEP-0480 upgrade tasks the server orders wrongly. Sans-io
//! throughout: canned server bytes in, the client's bytes and events out,
//! PLAIN over a stream declared encrypted keeping the SASL deterministic.

use tacky_xmpp::auth::Credentials;
use tacky_xmpp::error::Error;
use tacky_xmpp::stream::{Event, State, Stream};
use tacky_xmpp::xmlstream::Framing;

const SASL: &str = "urn:ietf:params:xml:ns:xmpp-sasl";
const SASL2: &str = "urn:xmpp:sasl:2";
const UPGRADE: &str = "urn:xmpp:sasl:upgrade:0";
const SCRAM_UPGRADE: &str = "urn:xmpp:scram-upgrade:0";
const STREAMS: &str = "http://etherx.jabber.org/streams";

fn features(inner: &str) -> String {
    format!(
        "<?xml version='1.0'?><stream:stream id='s1' from='example.com' version='1.0' \
         xmlns='jabber:client' xmlns:stream='{STREAMS}'><stream:features>{inner}</stream:features>"
    )
}

/// Feed `bytes` and poll until the stream wants more or fails.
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

/// An encrypted client stream that has answered a SASL2 offer of PLAIN
/// with an XEP-0480 upgrade to SCRAM-SHA-256, asking for the upgrade.
fn asking_for_an_upgrade() -> Stream {
    let mut s = Stream::new(Framing::Open, "example.com", Credentials::new("me", "secret")).with_encrypted(true);
    let _ = s.take_output();
    let (ev, err) = pump(
        &mut s,
        &features(&format!(
            "<authentication xmlns='{SASL2}'><mechanism>PLAIN</mechanism>\
             <upgrade xmlns='{UPGRADE}'>UPGR-SCRAM-SHA-256</upgrade></authentication>"
        )),
    );
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    let auth = out(&mut s);
    assert!(auth.contains("mechanism='PLAIN'") && auth.contains("UPGR-SCRAM-SHA-256</upgrade>"), "{auth}");
    s
}

fn continue_with(task: &str) -> String {
    format!("<continue xmlns='{SASL2}'><tasks><task>{task}</task></tasks></continue>")
}

/// Every event prints as what it is and what it carries -- a FAST token
/// excepted, which is a credential.
#[test]
fn every_event_has_a_debug_form_that_names_it() {
    let jid: jid::Jid = "me@example.com/desk".parse().unwrap();
    let cases: Vec<(Event, &str)> = vec![
        (Event::UpgradeTls, "UpgradeTls"),
        (Event::Ready { jid: Some(jid), resumed: true }, "Ready { jid: Some("),
        (Event::Stanza("<message xmlns='jabber:client' id='m1'/>".parse().unwrap()), "Stanza("),
        (Event::Acked(7), "Acked(7)"),
        (Event::AckRequested, "AckRequested"),
        (
            Event::FastTokenRejected { condition: "not-authorized".into(), token: "s3cret".into() },
            "FastTokenRejected { condition: \"not-authorized\", token: \"<redacted>\" }",
        ),
        (
            Event::OAuthTokenRejected { condition: "invalid_token".into() },
            "OAuthTokenRejected { condition: \"invalid_token\" }",
        ),
        (
            Event::OAuthDiscovery { url: "https://auth.example.com/.well-known/openid-configuration".into(), scope: "xmpp".into() },
            "OAuthDiscovery { url: \"https://auth.example.com/.well-known/openid-configuration\", scope: \"xmpp\" }",
        ),
        (Event::Closed, "Closed"),
    ];
    for (ev, want) in cases {
        let got = format!("{ev:?}");
        assert!(got.starts_with(want), "{got} does not start with {want}");
    }
    let ready = format!("{:?}", Event::Ready { jid: None, resumed: false });
    assert_eq!(ready, "Ready { jid: None, resumed: false }");
    let token = format!(
        "{:?}",
        Event::FastTokenIssued { token: "s3cr3t".into(), expiry: None, mechanism: "HT-SHA-256-NONE".into() }
    );
    assert!(!token.contains("s3cr3t"), "{token}");
}

/// The console shows the server's footer as the line it is, as it shows
/// the header that opened the stream.
#[test]
fn the_console_shows_the_servers_footer() {
    let mut s = Stream::new(Framing::Open, "example.com", Credentials::new("me", "secret")).with_encrypted(true);
    s.set_console(true);
    let _ = s.take_output();
    let (_, err) = pump(&mut s, &features(&format!("<mechanisms xmlns='{SASL}'><mechanism>PLAIN</mechanism></mechanisms>")));
    assert!(err.is_none(), "{err:?}");
    let _ = s.take_console();
    let (ev, err) = pump(&mut s, "</stream:stream>");
    assert!(matches!(ev.as_slice(), [Event::Closed]) && err.is_none(), "{ev:?} {err:?}");
    let lines = s.take_console();
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert!(format!("{lines:?}").contains("</stream:stream>"), "{lines:?}");
}

/// An OAuth token the server refuses over SASL2, with a password held but
/// an offer that has nothing the password can sign in with: the host hears
/// that the token is dead first, then why the stream ends.
#[test]
fn a_refused_oauth_token_with_nothing_for_the_password_is_reported_then_fails() {
    let creds = Credentials { oauth_token: Some("tok".into()), ..Credentials::new("me", "secret") };
    let mut s = Stream::new(Framing::Open, "example.com", creds).with_encrypted(true);
    let _ = s.take_output();
    let (_, err) = pump(&mut s, &features(&format!("<authentication xmlns='{SASL2}'><mechanism>OAUTHBEARER</mechanism></authentication>")));
    assert!(err.is_none(), "{err:?}");
    assert!(out(&mut s).contains("mechanism='OAUTHBEARER'"));
    let (ev, err) = pump(&mut s, &format!("<failure xmlns='{SASL2}'><not-authorized xmlns='{SASL}'/></failure>"));
    assert!(
        matches!(ev.as_slice(), [Event::OAuthTokenRejected { condition }] if condition == "not-authorized"),
        "{ev:?}"
    );
    assert!(err.is_some(), "the password has no mechanism to sign in with");
    assert!(!out(&mut s).contains("<authenticate"), "nothing is tried with an empty offer");
}

/// After a refused SASL exchange there is no mechanism in progress, and
/// nothing the server says next is taken for its continuation.
#[test]
fn input_after_a_refused_sasl_exchange_is_not_progress() {
    let mut s = Stream::new(Framing::Open, "example.com", Credentials::new("me", "secret")).with_encrypted(true);
    let _ = s.take_output();
    let (_, err) = pump(&mut s, &features(&format!("<mechanisms xmlns='{SASL}'><mechanism>PLAIN</mechanism></mechanisms>")));
    assert!(err.is_none(), "{err:?}");
    assert!(out(&mut s).contains("<auth "));
    let (_, err) = pump(&mut s, &format!("<failure xmlns='{SASL}'><not-authorized/></failure>"));
    assert!(matches!(&err, Some(Error::SaslFailure(c)) if c == "not-authorized"), "{err:?}");
    assert_eq!(s.state(), State::Authenticating);
    let (ev, err) = pump(&mut s, &format!("<success xmlns='{SASL}'/>"));
    assert!(ev.is_empty(), "{ev:?}");
    assert!(matches!(&err, Some(Error::Auth(m)) if m == "no mechanism in progress"), "{err:?}");
}

/// Task data before any task was started is refused: the client computes
/// a salted password only for the upgrade it asked for and was told to do.
#[test]
fn task_data_before_any_task_is_refused() {
    let mut s = asking_for_an_upgrade();
    let (_, err) = pump(
        &mut s,
        &format!("<task-data xmlns='{SASL2}'><salt xmlns='{SCRAM_UPGRADE}' iterations='4096'>c2FsdA==</salt></task-data>"),
    );
    assert!(matches!(&err, Some(Error::Auth(m)) if m == "task data for no task under way"), "{err:?}");
    assert!(!out(&mut s).contains("<hash"), "no salted password went out");
}

/// A second `<continue/>` after the mechanism's proof was checked is not
/// checked again (PLAIN has nothing more to check, and a SCRAM proof is
/// one-shot), and the task it names is started; task data whose salt is
/// empty is refused rather than salted with nothing.
#[test]
fn a_second_continue_starts_its_task_and_an_empty_salt_is_refused() {
    let mut s = asking_for_an_upgrade();
    let (ev, err) = pump(&mut s, &continue_with("UPGR-SCRAM-SHA-256"));
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    assert!(out(&mut s).contains("<next xmlns='urn:xmpp:sasl:2' task='UPGR-SCRAM-SHA-256'/>"));
    let (ev, err) = pump(&mut s, &continue_with("UPGR-SCRAM-SHA-256"));
    assert!(ev.is_empty() && err.is_none(), "{ev:?} {err:?}");
    assert!(out(&mut s).contains("task='UPGR-SCRAM-SHA-256'"), "the task is started again");
    let (_, err) = pump(
        &mut s,
        &format!("<task-data xmlns='{SASL2}'><salt xmlns='{SCRAM_UPGRADE}' iterations='4096'></salt></task-data>"),
    );
    assert!(matches!(&err, Some(Error::Auth(m)) if m == "UPGR-SCRAM-SHA-256: an empty salt"), "{err:?}");
    assert!(!out(&mut s).contains("<hash"), "no salted password went out");
}
