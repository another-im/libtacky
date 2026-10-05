//! Plugin dispatch ordering, and the session's edges.
//!
//! §4.13 says the unwrap-before-decrypt constraint must be *expressible in the
//! API*, not left to convention. These tests are what "expressible" means: they
//! register the plugins in the wrong order on purpose and assert it does not
//! matter. (Until 2026-09-29 the session also wrote the row and gated the ack
//! on a store; the store is the host's now, and what is tested here is what
//! stayed: the stages, the count, the diagnostics and how errors read.)

use std::sync::Arc;

use tacky_xmpp::error::Error;
use tacky_xmpp::{Cx, Disposition, Outcome, Plugin, Registration, Registry, Session, Stage};
use minidom::Element;

const CARBONS: &str = "urn:xmpp:carbons:2";
const OMEMO: &str = "eu.siacs.conversations.axolotl";
const CLIENT: &str = "jabber:client";

/// Records the order plugins ran in, so ordering can be asserted directly.
#[derive(Clone, Default)]
struct Log(Arc<std::sync::Mutex<Vec<&'static str>>>);

impl Log {
    fn push(&self, s: &'static str) {
        self.0.lock().unwrap().push(s);
    }
    fn get(&self) -> Vec<&'static str> {
        self.0.lock().unwrap().clone()
    }
}

/// Unwraps `<sent><forwarded><message/></forwarded></sent>` to the inner message.
struct Carbons(Log);
impl Plugin for Carbons {
    fn registration(&self) -> Registration {
        Registration {
            name: "carbons".into(),
            stage: Stage::Unwrap,
            namespaces: vec![CARBONS.into()],
        }
    }
    fn on_stanza(&mut self, _cx: &mut Cx<'_>, s: &Element) -> Outcome {
        self.0.push("unwrap");
        let inner = s
            .children()
            .find(|c| c.ns() == CARBONS)
            .and_then(|c| c.get_child("forwarded", "urn:xmpp:forward:0"))
            .and_then(|f| c_message(f));
        match inner {
            Some(m) => Outcome::Replace(m),
            None => Outcome::Continue,
        }
    }
}

fn c_message(forwarded: &Element) -> Option<Element> {
    forwarded.get_child("message", CLIENT).cloned()
}

/// Replaces `<encrypted/>` with a `<body/>`, and asks for a stanza to be sent
/// (a key-transport message, say).
struct Omemo(Log);
impl Plugin for Omemo {
    fn registration(&self) -> Registration {
        Registration {
            name: "omemo".into(),
            stage: Stage::Decrypt,
            namespaces: vec![OMEMO.into()],
        }
    }
    fn on_stanza(&mut self, cx: &mut Cx<'_>, s: &Element) -> Outcome {
        self.0.push("decrypt");
        let from = s.attr("from").unwrap_or("alice@example.com/x");
        cx.send.push(
            format!("<message xmlns='{CLIENT}' to='{from}' type='chat'><encrypted xmlns='{OMEMO}'/></message>")
                .parse()
                .unwrap(),
        );
        let out: Element = format!(
            "<message xmlns='{CLIENT}' from='{from}' type='chat'><body>decrypted text</body></message>"
        )
        .parse()
        .unwrap();
        Outcome::Replace(out)
    }
}

/// Claims any stanza carrying a `jabber:client` child, i.e. a `<body/>`.
struct BodyWatcher(Log);
impl Plugin for BodyWatcher {
    fn registration(&self) -> Registration {
        Registration {
            name: "body".into(),
            stage: Stage::Handle,
            namespaces: vec![CLIENT.into()],
        }
    }
    fn on_stanza(&mut self, _cx: &mut Cx<'_>, s: &Element) -> Outcome {
        if s.get_child("body", CLIENT).is_some() {
            self.0.push("body-seen");
        }
        Outcome::Continue
    }
}

fn carbon_of_omemo() -> Element {
    let xml = format!(
        r#"<message xmlns='{CLIENT}' from='me@example.com' type='chat'>
             <sent xmlns='{CARBONS}'>
               <forwarded xmlns='urn:xmpp:forward:0'>
                 <message xmlns='{CLIENT}' from='alice@example.com/phone' type='chat'>
                   <encrypted xmlns='{OMEMO}'><payload>Y2lwaGVy</payload></encrypted>
                 </message>
               </forwarded>
             </sent>
           </message>"#
    );
    xml.parse().unwrap()
}

#[test]
fn unwrap_runs_before_decrypt_even_when_registered_after_it() {
    let log = Log::default();
    let mut sess = Session::new();
    // Deliberately backwards. With priorities this is the bug that silently
    // feeds a wrapper to the decryptor; with stages it cannot happen.
    sess.add_plugin(Box::new(Omemo(log.clone())));
    sess.add_plugin(Box::new(Carbons(log.clone())));

    let d = sess.on_stanza(carbon_of_omemo());

    assert_eq!(
        log.get(),
        vec!["unwrap", "decrypt"],
        "stage order must override registration order"
    );
    // What the host gets is the stanza as the last stage left it, and what
    // the plugins asked to send.
    assert_eq!(d.disposition, Disposition::Store);
    assert_eq!(d.stanza.get_child("body", CLIENT).map(Element::text).as_deref(), Some("decrypted text"));
    assert_eq!(d.send.len(), 1);
    assert_eq!(d.send[0].attr("to"), Some("alice@example.com/phone"));
    assert_eq!(sess.inbound_h(), 1);
}

#[test]
fn a_handler_sees_a_body_that_only_existed_after_decryption() {
    // The §4.13 restart problem: an inbound OMEMO message carries no <body>, so
    // a body-matching handler would have been excluded from the dispatch list
    // before decryption ran. Re-matching per stage is what fixes it.
    let log = Log::default();
    let mut sess = Session::new();
    sess.add_plugin(Box::new(Carbons(log.clone())));
    sess.add_plugin(Box::new(Omemo(log.clone())));
    sess.add_plugin(Box::new(BodyWatcher(log.clone())));

    sess.on_stanza(carbon_of_omemo());

    assert_eq!(log.get(), vec!["unwrap", "decrypt", "body-seen"]);
}

/// Every stanza counts toward `h` (§4.9), whatever the plugins did with it,
/// and the count is what the host answers `<r/>` with once it has made the
/// stanzas durable.
#[test]
fn every_stanza_counts_and_a_dropped_one_is_not_handed_on() {
    struct Dropper;
    impl Plugin for Dropper {
        fn registration(&self) -> Registration {
            Registration {
                name: "drop".into(),
                stage: Stage::Handle,
                namespaces: vec![],
            }
        }
        fn on_stanza(&mut self, _cx: &mut Cx<'_>, _s: &Element) -> Outcome {
            Outcome::Drop
        }
    }

    let mut sess = Session::new();
    sess.add_plugin(Box::new(Dropper));
    let msg: Element = format!(
        "<message xmlns='{CLIENT}' from='a@b/c' type='chat'><body>hi</body></message>"
    )
    .parse()
    .unwrap();
    let d = sess.on_stanza(msg);
    assert_eq!(d.disposition, Disposition::Drop);
    assert!(d.send.is_empty());
    let d = sess.on_stanza(format!("<presence xmlns='{CLIENT}'/>").parse().unwrap());
    assert_eq!(d.disposition, Disposition::Drop);
    assert_eq!(sess.inbound_h(), 2, "dropped stanzas were still handled");
}

#[test]
fn a_session_debugs_without_its_plugins_internals() {
    let mut sess = Session::default();
    sess.add_plugin(Box::new(BodyWatcher(Log::default())));
    sess.on_stanza(format!("<presence xmlns='{CLIENT}'/>").parse().unwrap());
    let shown = format!("{sess:?}");
    assert!(shown.starts_with("Session"), "{shown}");
    assert!(shown.contains("inbound_h: 1") && shown.contains(r#"("body", Handle)"#), "{shown}");
}

struct Named(&'static str, Stage);
impl Plugin for Named {
    fn registration(&self) -> Registration {
        Registration {
            name: self.0.into(),
            stage: self.1,
            namespaces: vec![],
        }
    }
    fn on_stanza(&mut self, _cx: &mut Cx<'_>, _s: &Element) -> Outcome {
        Outcome::Continue
    }
}

#[test]
fn a_registry_debugs_as_its_plugins_in_run_order() {
    let mut reg = Registry::default();
    reg.add(Box::new(Named("receipts", Stage::Handle)));
    reg.add(Box::new(Named("omemo", Stage::Decrypt)));
    reg.add(Box::new(Named("carbons", Stage::Unwrap)));
    assert_eq!(
        format!("{reg:?}"),
        r#"[("carbons", Unwrap), ("omemo", Decrypt), ("receipts", Handle)]"#
    );
}

#[test]
fn errors_read_as_what_went_wrong() {
    let cases: Vec<(Error, &str)> = vec![
        (
            Error::Stream {
                condition: "undefined-condition".into(),
                text: Some("Client acknowledged more stanzas than sent by server".into()),
            },
            "stream error: undefined-condition: Client acknowledged more stanzas than sent by server",
        ),
        (
            Error::Stream { condition: "conflict".into(), text: None },
            "stream error: conflict",
        ),
        (Error::NoMechanism, "no supported SASL mechanism offered"),
        (Error::Bind("conflict".into()), "resource binding failed: conflict"),
        (Error::Timeout, "timed out"),
        (Error::Closed, "stream closed"),
        (Error::SaslFailure("not-authorized".into()), "authentication failed: not-authorized"),
        (Error::Negotiation("no TLS".into()), "negotiation failed: no TLS"),
        (Error::Xml("bad".into()), "xml error: bad"),
        (Error::Auth("no mechanism in progress".into()), "authentication failed: no mechanism in progress"),
        (Error::Io("reset".into()), "io: reset"),
    ];
    for (e, want) in cases {
        assert_eq!(e.to_string(), want);
    }
    // A would-block or timed-out read is a timeout, not a failure.
    let e: Error = std::io::Error::from(std::io::ErrorKind::WouldBlock).into();
    assert!(matches!(e, Error::Timeout));
    let e: Error = std::io::Error::from(std::io::ErrorKind::ConnectionReset).into();
    assert!(matches!(e, Error::Io(_)), "{e}");
}
