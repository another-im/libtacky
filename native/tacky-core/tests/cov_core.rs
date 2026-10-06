//! The core's dispatcher over a backend of the host's own (`add_backend`):
//! what it refuses, what it remembers for accounts added later, the booleans
//! it takes, and the events of a backend it knows nothing about.

use std::collections::VecDeque;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use serde_json::{Value, json};
use tacky_core::{
    AccountConfig, Backend, BackendError, Capabilities, Core, Inbound, NetworkEvent, OpId, Outbound, Role, Status,
};

/// A backend that records the network words it hears and hands out what it
/// was given to poll.
struct Scripted {
    heard: Arc<Mutex<Vec<NetworkEvent>>>,
    items: VecDeque<Inbound>,
}

impl Scripted {
    fn new(items: Vec<Inbound>) -> (Box<Self>, Arc<Mutex<Vec<NetworkEvent>>>) {
        let heard = Arc::new(Mutex::new(Vec::new()));
        (Box::new(Self { heard: Arc::clone(&heard), items: items.into() }), heard)
    }
}

impl Backend for Scripted {
    fn kind(&self) -> &'static str {
        "scripted"
    }
    fn configure(&mut self, account: &AccountConfig) -> Result<(), BackendError> {
        match &account.settings {
            Value::String(s) if s == "refuse" => Err(BackendError::Arg(format!("{}: refused as {:?}", account.acc, account.role))),
            _ => Ok(()),
        }
    }
    fn connect(&mut self) -> Result<(), BackendError> {
        Ok(())
    }
    fn close(&mut self) {}
    fn suspend(&mut self) -> bool {
        false
    }
    fn network(&mut self, ev: NetworkEvent) -> bool {
        self.heard.lock().unwrap().push(ev);
        true
    }
    fn submit(&mut self, _: Outbound) -> Result<OpId, BackendError> {
        Err(BackendError::Unsupported("scripted"))
    }
    fn poll(&mut self) -> Option<Inbound> {
        self.items.pop_front()
    }
    fn status(&self) -> Status {
        Status { state: "connected", ready: true, detail: Value::Null }
    }
    fn capabilities(&self) -> Capabilities {
        Capabilities { protocol: "scripted", stanzas: false, resume: false, suspend: false, csi: false, features: Vec::new() }
    }
}

fn call(core: &mut Core, method: &str, args: Value) -> Value {
    serde_json::from_str(&core.call(&json!(["core", method, args, 1]).to_string()).expect("a reply")).unwrap()
}

fn ok(core: &mut Core, method: &str, args: Value) -> Value {
    let r = call(core, method, args.clone());
    assert_eq!(r[0], "result", "{method} {args}: {r}");
    r[2].clone()
}

fn err(core: &mut Core, method: &str, args: Value) -> String {
    let r = call(core, method, args.clone());
    assert_eq!(r[0], "error", "{method} {args}: {r}");
    r[2].as_str().unwrap().to_owned()
}

#[test]
fn a_backend_event_is_a_core_event_for_its_account() {
    let (b, _) = Scripted::new(vec![
        Inbound::Event { module: "scripted".into(), name: "Hello".into(), args: json!({"n": 1}) },
        Inbound::Log { level: "info", text: "said hello".into() },
    ]);
    let mut core = Core::new(Role::Client, None);
    core.add_backend("s", b).unwrap();
    let r: Value = serde_json::from_str(&core.poll().unwrap()).unwrap();
    assert_eq!(r, json!(["event", "core", "Event", {"acc": "s", "module": "scripted", "name": "Hello", "args": {"n": 1}}]));
    let r: Value = serde_json::from_str(&core.poll().unwrap()).unwrap();
    assert_eq!(r, json!(["event", "core", "Log", {"acc": "s", "level": "info", "text": "said hello"}]));
    assert!(core.poll().is_none());
    // A backend that refuses what is sent has its refusal answered.
    assert_eq!(err(&mut core, "send", json!({"acc": "s", "node": {"tag": "message"}})), "unsupported: scripted");
    // A backend without an ack gate takes `handled` and `durable` as no-ops.
    assert_eq!(ok(&mut core, "handled", json!({"acc": "s", "h": 3})), json!(true));
    assert_eq!(ok(&mut core, "durable", json!({})), json!(true));
    assert!(core.poll().is_none(), "and nothing comes of them");
}

#[test]
fn add_backend_refuses_an_empty_name_and_a_taken_one() {
    let mut core = Core::new(Role::Client, None);
    assert_eq!(core.add_backend("", Scripted::new(vec![]).0).unwrap_err(), "missing argument: acc");
    core.add_backend("s", Scripted::new(vec![]).0).unwrap();
    assert_eq!(core.add_backend("s", Scripted::new(vec![]).0).unwrap_err(), "account exists: s");
    assert_eq!(err(&mut core, "account.add", json!({"acc": "s", "kind": "xmpp"})), "account exists: s");
    assert_eq!(err(&mut core, "account.remove", json!({"acc": "nobody"})), "no such account: nobody");
    assert_eq!(ok(&mut core, "account.list", json!({})), json!([{"acc": "s", "kind": "scripted", "state": "connected"}]));
    let dbg = format!("{core:?}");
    assert!(dbg.contains("Core") && dbg.contains("\"s\""), "{dbg}");
}

#[test]
fn network_words_for_everyone_reach_accounts_added_later() {
    let mut core = Core::new(Role::Client, None);
    let (early, early_heard) = Scripted::new(vec![]);
    core.add_backend("early", early).unwrap();
    // Booleans come as JSON booleans, numbers, or the four strings.
    assert_eq!(ok(&mut core, "network.online", json!({"online": 0})), json!({"did": 1}));
    assert_eq!(ok(&mut core, "network.active", json!({"active": "true"})), json!({"did": 1}));
    assert_eq!(*early_heard.lock().unwrap(), vec![NetworkEvent::Online(false), NetworkEvent::Active(true)]);
    assert_eq!(err(&mut core, "network.online", json!({"online": "maybe"})), "missing argument: online (a boolean)");
    assert_eq!(err(&mut core, "network.active", json!({})), "missing argument: active (a boolean)");

    let (late, late_heard) = Scripted::new(vec![]);
    core.add_backend("late", late).unwrap();
    assert_eq!(*late_heard.lock().unwrap(), vec![NetworkEvent::Online(false), NetworkEvent::Active(true)], "remembered for it");
    // Aimed at one account, the word is not remembered for the others.
    assert_eq!(ok(&mut core, "network.online", json!({"online": "1", "acc": "late"})), json!({"did": 1}));
    let (third, third_heard) = Scripted::new(vec![]);
    core.add_backend("third", third).unwrap();
    assert_eq!(third_heard.lock().unwrap()[0], NetworkEvent::Online(false));
}

#[test]
fn the_role_is_read_and_set_from_the_host_side_too() {
    let mut core = Core::new(Role::Client, None);
    assert_eq!(core.role(), Role::Client);
    core.set_role(Role::Component);
    assert_eq!(core.role(), Role::Component);
    assert_eq!(ok(&mut core, "role", json!({})), json!({"role": "component"}));
    core.add_backend("s", Scripted::new(vec![]).0).unwrap();
    assert_eq!(ok(&mut core, "capabilities", json!({"acc": "s"}))["role"], "component");
}

#[test]
fn a_failed_notify_wakes_the_host() {
    let woken = Arc::new(AtomicUsize::new(0));
    let w = Arc::clone(&woken);
    let mut core = Core::new(Role::Client, Some(Arc::new(move || {
        w.fetch_add(1, Ordering::SeqCst);
    })));
    assert!(core.call(&json!(["core", "account.close", {"acc": "nobody"}]).to_string()).is_none());
    assert_eq!(woken.load(Ordering::SeqCst), 1, "the Error event is there to poll");
    let e: Value = serde_json::from_str(&core.poll().unwrap()).unwrap();
    assert_eq!(e[2], "Error");
    assert_eq!(e[3]["message"], "no such account: nobody");
}

#[test]
fn a_wake_kept_past_the_core_does_not_reach_the_host() {
    let woken = Arc::new(AtomicUsize::new(0));
    let w = Arc::clone(&woken);
    let core = Core::new(Role::Client, Some(Arc::new(move || {
        w.fetch_add(1, Ordering::SeqCst);
    })));
    let kept = core.wake();
    kept();
    assert_eq!(woken.load(Ordering::SeqCst), 1, "while the core lives, the wake is the host's");
    drop(core);
    kept();
    assert_eq!(woken.load(Ordering::SeqCst), 1, "a host frees its user data after destroying the core");
}

#[test]
fn every_way_an_account_ends_is_a_frame_of_its_own() {
    let (b, _) = Scripted::new(vec![
        Inbound::AuthError { reason: "not-authorized".into(), condition: Some("not-authorized".into()), relink: true },
        Inbound::Disconnected { reason: "closed".into(), condition: None },
        Inbound::ConnError { reason: "reset".into(), condition: None, retry_in_ms: 1500 },
    ]);
    let mut core = Core::new(Role::Client, None);
    core.add_backend("s", b).unwrap();
    let r: Value = serde_json::from_str(&core.poll().unwrap()).unwrap();
    assert_eq!(
        r,
        json!(["event", "core", "AuthError", {"acc": "s", "reason": "not-authorized", "condition": "not-authorized", "relink": true}])
    );
    let r: Value = serde_json::from_str(&core.poll().unwrap()).unwrap();
    assert_eq!(r, json!(["event", "core", "Disconnected", {"acc": "s", "reason": "closed", "condition": null}]));
    let r: Value = serde_json::from_str(&core.poll().unwrap()).unwrap();
    assert_eq!(
        r,
        json!(["event", "core", "ConnError", {"acc": "s", "reason": "reset", "condition": null, "retry_in_ms": 1500}])
    );
    // And the host's own close is answered.
    assert_eq!(ok(&mut core, "account.close", json!({"acc": "s"})), json!(true));
    assert!(core.poll().is_none());
}

#[test]
fn configure_hands_the_backend_its_settings_and_answers_its_refusal() {
    let mut core = Core::new(Role::Component, None);
    core.add_backend("s", Scripted::new(vec![]).0).unwrap();
    assert_eq!(ok(&mut core, "account.configure", json!({"acc": "s", "config": {"any": "thing"}})), json!(true));
    assert_eq!(
        err(&mut core, "account.configure", json!({"acc": "s", "config": "refuse"})),
        "s: refused as Component"
    );
    assert_eq!(err(&mut core, "account.configure", json!({"acc": "s"})), "missing argument: config");
    assert_eq!(err(&mut core, "account.configure", json!({"acc": "nobody", "config": {}})), "no such account: nobody");
    assert_eq!(err(&mut core, "account.configure", json!({"config": {}})), "missing argument: acc");
}

#[test]
fn a_backend_without_a_console_says_it_is_off() {
    let mut core = Core::new(Role::Client, None);
    core.add_backend("s", Scripted::new(vec![]).0).unwrap();
    assert_eq!(ok(&mut core, "account.console", json!({"acc": "s", "on": true})), json!({"on": false, "backlog": []}));
    assert_eq!(ok(&mut core, "account.console", json!({"acc": "s", "on": false})), json!({"on": false, "backlog": []}));
    assert_eq!(ok(&mut core, "account.console_ring", json!({"acc": "s", "count": 10})), json!({"count": 0, "bytes": 0}));
    assert_eq!(ok(&mut core, "account.console_backlog", json!({"acc": "s"})), json!({"backlog": []}));
    assert_eq!(err(&mut core, "account.console_ring", json!({"acc": "s", "count": 1, "bytes": "x"})), "missing argument: bytes (a count)");
}

#[test]
fn an_xmpp_account_with_settings_that_do_not_parse_is_not_added() {
    let mut core = Core::new(Role::Client, None);
    let e = err(&mut core, "account.add", json!({"acc": "x", "kind": "xmpp", "config": {"endpoint": {"kind": "srv"}}}));
    assert!(e.contains("domain"), "{e}");
    assert_eq!(ok(&mut core, "account.list", json!({})), json!([]));
}

/// A host's wake that panics poisons the lock it runs under. The core goes
/// on: later wakes still reach the host, and dropping the core still shuts
/// the gate.
#[test]
fn a_wake_that_panics_does_not_wedge_the_core() {
    let woken = Arc::new(AtomicUsize::new(0));
    let w = Arc::clone(&woken);
    let mut core = Core::new(Role::Client, Some(Arc::new(move || {
        if w.fetch_add(1, Ordering::SeqCst) == 0 {
            panic!("the host's wake panicked");
        }
    })));
    let notify = json!(["core", "account.close", {"acc": "nobody"}]).to_string();
    let caught = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| core.call(&notify)));
    assert!(caught.is_err(), "the first wake panicked through the call");
    assert!(core.call(&notify).is_none());
    assert_eq!(woken.load(Ordering::SeqCst), 2, "the second wake reached the host through the poisoned lock");
    let kept = core.wake();
    drop(core);
    kept();
    assert_eq!(woken.load(Ordering::SeqCst), 2, "and the gate shut under it");
}
