//! The plugin registry on its own, without a session: what a plugin that
//! consumes a stanza does to the stages after it.

use std::sync::{Arc, Mutex};

use minidom::Element;
use tacky_xmpp::{Cx, Disposition, Outcome, Plugin, Registration, Registry, Stage};

struct Step {
    name: &'static str,
    stage: Stage,
    outcome: fn() -> Outcome,
    ran: Arc<Mutex<Vec<&'static str>>>,
}

impl Plugin for Step {
    fn registration(&self) -> Registration {
        Registration { name: self.name.into(), stage: self.stage, namespaces: vec![] }
    }
    fn on_stanza(&mut self, _cx: &mut Cx<'_>, _s: &Element) -> Outcome {
        self.ran.lock().unwrap().push(self.name);
        (self.outcome)()
    }
}

/// A plugin that consumes a stanza has dealt with it: no later plugin or
/// stage sees it, and the host still stores it as it stood then (unlike a
/// drop, which tells the host to forget it).
#[test]
fn a_consumed_stanza_stops_the_stages_and_is_stored_as_it_stood() {
    let ran = Arc::new(Mutex::new(Vec::new()));
    let mut reg = Registry::default();
    reg.add(Box::new(Step { name: "handler", stage: Stage::Handle, outcome: || Outcome::Continue, ran: ran.clone() }));
    reg.add(Box::new(Step { name: "eater", stage: Stage::Decrypt, outcome: || Outcome::Consumed, ran: ran.clone() }));
    reg.add(Box::new(Step { name: "later", stage: Stage::Decrypt, outcome: || Outcome::Drop, ran: ran.clone() }));
    let stanza: Element = "<message xmlns='jabber:client' id='c1'><body>hi</body></message>".parse().unwrap();
    let mut send = Vec::new();
    let (out, disposition) = reg.dispatch(&mut Cx { send: &mut send }, stanza.clone());
    assert_eq!(disposition, Disposition::Store);
    assert_eq!(out, stanza);
    assert_eq!(*ran.lock().unwrap(), vec!["eater"]);
    assert!(send.is_empty());
}
