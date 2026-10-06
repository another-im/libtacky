//! The core's frames, end to end: `call` in, `poll` out, over an XMPP
//! account on the in-process peer.

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use tacky_xmpp::fakepeer::{FakePeer, PeerConfig, PeerEvent};
use serde_json::{Value, json};
use tacky_core::{Core, Role};

const T: Duration = Duration::from_secs(5);

struct H {
    core: Core,
    signal: Arc<(Mutex<bool>, Condvar)>,
    seen: Vec<Value>,
}

impl H {
    fn new(role: Role) -> Self {
        let signal = Arc::new((Mutex::new(false), Condvar::new()));
        let s2 = signal.clone();
        let wake = Arc::new(move || {
            let (m, c) = &*s2;
            *m.lock().unwrap() = true;
            c.notify_all();
        });
        Self { core: Core::new(role, Some(wake)), signal, seen: Vec::new() }
    }

    /// A request; its immediate reply, parsed.
    fn call(&mut self, method: &str, args: Value, tok: u64) -> Option<Value> {
        let f = json!(["core", method, args, tok]).to_string();
        self.core.call(&f).map(|r| serde_json::from_str(&r).unwrap())
    }

    fn ok(&mut self, method: &str, args: Value) -> Value {
        match self.call(method, args.clone(), 7) {
            Some(Value::Array(a)) if a.len() == 3 && a[0] == "result" && a[1] == 7 => a[2].clone(),
            other => panic!("{method} {args}: {other:?}"),
        }
    }

    fn err(&mut self, method: &str, args: Value) -> String {
        match self.call(method, args.clone(), 8) {
            Some(Value::Array(a)) if a.len() == 3 && a[0] == "error" && a[1] == 8 => a[2].as_str().unwrap().to_owned(),
            other => panic!("{method} {args}: {other:?}"),
        }
    }

    /// The next frame out of poll matching `pred`, within T.
    fn frame(&mut self, mut pred: impl FnMut(&Value) -> bool) -> Value {
        let deadline = Instant::now() + T;
        loop {
            while let Some(f) = self.core.poll() {
                let v: Value = serde_json::from_str(&f).unwrap();
                self.seen.push(v.clone());
                if pred(&v) {
                    return v;
                }
            }
            let (m, c) = &*self.signal;
            let mut flag = m.lock().unwrap();
            let left = deadline.saturating_duration_since(Instant::now());
            assert!(!left.is_zero(), "timed out; seen {:#?}", self.seen);
            if !*flag {
                flag = c.wait_timeout(flag, left).unwrap().0;
            }
            *flag = false;
        }
    }

    fn event(&mut self, name: &str, acc: &str) -> Value {
        self.frame(|v| v[0] == "event" && v[1] == "core" && v[2] == name && v[3]["acc"] == acc)[3].clone()
    }
}

fn xmpp_config(port: u16) -> Value {
    json!({"domain": "example.test", "endpoint": {"kind": "starttls", "host": "127.0.0.1", "port": port},
           "username": "me", "password": "secret", "resource": "desk", "allow_plain": true})
}

#[test]
fn bad_frames_and_unknown_names_are_answered() {
    let mut h = H::new(Role::Client);
    let r: Value = serde_json::from_str(&h.core.call("not json").unwrap()).unwrap();
    assert_eq!((r[0].clone(), r[1].clone()), (json!("error"), Value::Null));
    let r: Value = serde_json::from_str(&h.core.call("[\"core\"]").unwrap()).unwrap();
    assert_eq!(r[0], "error");
    assert_eq!(h.err("nonesuch", json!({})), "no such method: core.nonesuch");
    let f = json!(["other", "x", {}, 8]).to_string();
    assert_eq!(h.core.call(&f).unwrap(), json!(["error", 8, "no such module: other"]).to_string());
    assert_eq!(h.core.call(&json!(["core", "status", [], 8]).to_string()).unwrap(), json!(["error", 8, "args is not an object"]).to_string());
    assert_eq!(h.err("status", json!({"acc": "nobody"})), "no such account: nobody");
    assert_eq!(h.err("account.add", json!({"acc": "x"})), "missing argument: kind");
    assert_eq!(h.err("account.add", json!({"acc": "x", "kind": "carrier-pigeon"})), "no such account kind: carrier-pigeon");
    assert_eq!(h.err("account.add", json!({"acc": "x", "kind": "pipe"})), "no such account kind: pipe");
    assert_eq!(h.err("role", json!({"role": "king"})), "role is client or component");
    // A notify gets no reply; its failure is an Error event.
    assert!(h.core.call(&json!(["core", "account.connect", {"acc": "nobody"}]).to_string()).is_none());
    let e = h.event("Error", "");
    assert_eq!(e["method"], "account.connect");
    assert_eq!(e["message"], "no such account: nobody");
    // A notify that works says nothing at all.
    assert!(h.core.call(&json!(["core", "role", {"role": "component"}]).to_string()).is_none());
    assert_eq!(h.ok("role", json!({})), json!({"role": "component"}));
    assert!(h.core.poll().is_none());
}

#[test]
fn an_xmpp_account_through_the_frames() {
    let peer = FakePeer::spawn(PeerConfig {
        extra_post_auth_features: vec!["<csi xmlns='urn:xmpp:csi:0'/>".into()],
        ..PeerConfig::default()
    });
    let mut h = H::new(Role::Client);
    // Said before the account exists: remembered for it.
    assert_eq!(h.ok("network.active", json!({"active": false})), json!({"did": 0}));
    assert_eq!(h.ok("account.add", json!({"acc": "me@example.test", "kind": "xmpp", "config": xmpp_config(peer.addr.port())})),
               json!({"acc": "me@example.test", "kind": "xmpp"}));
    assert_eq!(h.err("account.add", json!({"acc": "me@example.test", "kind": "xmpp"})), "account exists: me@example.test");
    let st = h.ok("status", json!({"acc": "me@example.test"}));
    assert_eq!(st["state"], "disconnected");
    assert_eq!(h.ok("account.connect", json!({"acc": "me@example.test"})), json!(true));
    for s in ["connecting", "authenticating", "binding", "connected"] {
        assert_eq!(h.event("State", "me@example.test")["state"], s);
    }
    let ready = h.event("Ready", "me@example.test");
    assert_eq!(ready["jid"], "me@example.test/desk");
    assert_eq!(ready["resumed"], false);
    assert!(
        peer.wait_for(T, |e| matches!(e, PeerEvent::Stanza(el) if el.is("inactive", "urn:xmpp:csi:0")))
            .is_some(),
        "the remembered word reached the new account"
    );
    let caps = h.ok("capabilities", json!({"acc": "me@example.test"}));
    assert_eq!((caps["protocol"].clone(), caps["role"].clone(), caps["stanzas"].clone()), (json!("xmpp"), json!("client"), json!(true)));

    let node = json!({"tag": "message", "attrs": [["id", "m1"], ["to", "you@example.test"]],
                      "children": [{"tag": "body", "body": "hello"}]});
    let op = h.ok("send", json!({"acc": "me@example.test", "node": node}))["op"].clone();
    assert!(op.as_u64().unwrap() > 0);
    let got = peer.expect_stanza(T).unwrap();
    assert_eq!(got.attr("id"), Some("m1"));
    let acked = h.event("Acked", "me@example.test");
    assert_eq!(acked["ops"], json!([op]));
    assert_eq!(acked["stanzas"][0]["attrs"][0], json!(["id", "m1"]));

    peer.send("<message xmlns='jabber:client' from='you@example.test/p' id='in1'><body>hi</body></message>");
    let st = h.event("Stanza", "me@example.test");
    assert_eq!(st["h"], 1);
    assert_eq!(st["node"]["children"][0]["body"], "hi");
    assert_eq!(h.ok("handled", json!({"acc": "me@example.test", "h": 1})), json!(true));
    assert_eq!(h.err("handled", json!({"acc": "me@example.test"})), "missing argument: h (a count)");
    assert_eq!(h.ok("durable", json!({})), json!(true));
    assert!(h.err("send", json!({"acc": "me@example.test", "node": {"ns": "x"}})).contains("tag"));
    assert_eq!(h.err("send", json!({"acc": "me@example.test"})), "missing argument: node (a stanza)");
    assert_eq!(h.err("send", json!({"acc": "me@example.test", "method": "echo"})), "missing argument: node (a stanza)");

    // A network change probes; the fan-out counts who acted.
    assert_eq!(h.ok("network.changed", json!({})), json!({"did": 1}));
    assert_eq!(h.ok("network.online", json!({"online": true, "acc": "me@example.test"})), json!({"did": 0}));
    assert_eq!(h.ok("account.suspend", json!({"acc": "me@example.test"})), json!({"did": true}));
    assert_eq!(h.event("State", "me@example.test")["state"], "suspended");
    assert_eq!(h.ok("account.list", json!({})), json!([{"acc": "me@example.test", "kind": "xmpp", "state": "suspended"}]));
    assert_eq!(h.ok("account.remove", json!({"acc": "me@example.test"})), json!(true));
    assert_eq!(h.ok("account.list", json!({})), json!([]));
}

#[test]
fn the_xml_console_and_the_link_through_the_frames() {
    let peer = FakePeer::spawn(PeerConfig::default());
    let mut h = H::new(Role::Client);
    h.ok("account.add", json!({"acc": "me@example.test", "kind": "xmpp", "config": xmpp_config(peer.addr.port())}));
    assert_eq!(h.err("account.console", json!({"acc": "me@example.test"})), "missing argument: on (a boolean)");
    assert_eq!(h.ok("account.console", json!({"acc": "me@example.test", "on": true})), json!({"on": true, "backlog": []}));
    h.ok("account.connect", json!({"acc": "me@example.test"}));
    h.event("Ready", "me@example.test");
    let lines: Vec<Value> = h
        .seen
        .iter()
        .filter(|v| v[0] == "event" && v[2] == "Event" && v[3]["name"] == "Console")
        .map(|v| v[3]["args"].clone())
        .collect();
    let auth = lines.iter().find(|l| l["xml"].as_str().unwrap().starts_with("<auth")).expect("the auth is shown");
    assert_eq!(auth["dir"], "out");
    assert!(auth["xml"].as_str().unwrap().contains("[redacted]"), "{auth}");
    assert!(auth["bytes"].as_u64().unwrap() > 0);
    assert!(lines.iter().any(|l| l["dir"] == "in" && l["xml"].as_str().unwrap().contains("features")));
    assert!(lines.iter().all(|l| !l["xml"].as_str().unwrap().contains("secret")), "the password stays out");

    let link = h.ok("status", json!({"acc": "me@example.test"}))["detail"]["link"].clone();
    assert_eq!(link["transport"], "tcp");
    assert_eq!(link["host"], "127.0.0.1");
    assert_eq!(link["port"], peer.addr.port());
    assert_eq!(link["endpoint_source"], "manual");
    assert_eq!(link["sasl_mechanism"], "SCRAM-SHA-256");
    assert_eq!(link["tls_version"], "");

    assert_eq!(h.ok("account.console", json!({"acc": "me@example.test", "on": false})), json!({"on": false, "backlog": []}));
    h.seen.clear();
    peer.send("<message xmlns='jabber:client' from='you@example.test/p' id='in1'><body>hi</body></message>");
    h.event("Stanza", "me@example.test");
    assert!(
        !h.seen.iter().any(|v| v[2] == "Event" && v[3]["name"] == "Console"),
        "off is off: {:?}",
        h.seen
    );
}

#[test]
fn no_wake_after_the_core_is_dropped() {
    let peer = FakePeer::spawn(PeerConfig::default());
    let calls = Arc::new(AtomicUsize::new(0));
    let c2 = calls.clone();
    let mut core = Core::new(Role::Client, Some(Arc::new(move || {
        c2.fetch_add(1, Ordering::SeqCst);
    })));
    let f = json!(["core", "account.add", {"acc": "a", "kind": "xmpp", "config": xmpp_config(peer.addr.port())}, 1]).to_string();
    assert!(core.call(&f).unwrap().starts_with("[\"result\""));
    core.call(&json!(["core", "account.connect", {"acc": "a"}]).to_string());
    let deadline = Instant::now() + T;
    let mut ready = false;
    while !ready && Instant::now() < deadline {
        match core.poll() {
            Some(f) => ready = f.contains("\"Ready\""),
            None => std::thread::sleep(Duration::from_millis(10)),
        }
    }
    assert!(ready, "the session never came up");
    // Keep the session busy delivering while the core goes.
    for i in 0..50 {
        peer.send(format!("<message xmlns='jabber:client' from='you@example.test/p' id='b{i}'><body>{i}</body></message>"));
    }
    drop(core);
    let after = calls.load(Ordering::SeqCst);
    std::thread::sleep(Duration::from_millis(300));
    assert_eq!(calls.load(Ordering::SeqCst), after, "a wake reached the host after the core was dropped");
}

#[test]
fn the_console_backlog_through_the_frames() {
    let peer = FakePeer::spawn(PeerConfig::default());
    let mut h = H::new(Role::Client);
    let acc = "me@example.test";
    h.ok("account.add", json!({"acc": acc, "kind": "xmpp", "config": xmpp_config(peer.addr.port())}));
    assert_eq!(h.err("account.console_ring", json!({"acc": acc})), "missing argument: count (a count)");
    assert_eq!(h.err("account.console_ring", json!({"acc": acc, "count": -1})), "missing argument: count (a count)");
    assert_eq!(h.ok("account.console_ring", json!({"acc": acc, "count": 500})), json!({"count": 500, "bytes": 2 * 1024 * 1024}));
    assert_eq!(h.ok("account.console_backlog", json!({"acc": acc})), json!({"backlog": []}));
    h.ok("account.connect", json!({"acc": acc}));
    h.event("Ready", acc);
    assert!(
        !h.seen.iter().any(|v| v[2] == "Event" && v[3]["name"] == "Console"),
        "a backlog is no event: {:?}",
        h.seen
    );
    let kept = h.ok("account.console_backlog", json!({"acc": acc}))["backlog"].as_array().unwrap().clone();
    let auth = kept.iter().find(|l| l["xml"].as_str().unwrap().starts_with("<auth")).expect("the auth was kept");
    assert_eq!(auth["dir"], "out");
    assert!(auth["xml"].as_str().unwrap().contains("[redacted]"), "{auth}");
    assert!(kept.iter().all(|l| !l["xml"].as_str().unwrap().contains("secret")), "the password stays out");
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as u64;
    assert!(kept.iter().all(|l| l["bytes"].as_u64().unwrap() > 0 && now.abs_diff(l["ts"].as_u64().unwrap()) < 60_000));

    // Turned on: the backlog in the reply, all of it, and the ring kept.
    let on = h.ok("account.console", json!({"acc": acc, "on": true}));
    assert_eq!(on["on"], true);
    assert_eq!(on["backlog"].as_array().unwrap().len(), kept.len());
    assert_eq!(h.ok("account.console_backlog", json!({"acc": acc}))["backlog"].as_array().unwrap().len(), kept.len());
    h.ok("account.console", json!({"acc": acc, "on": false}));

    // Smaller: the newest stay; 0: nothing.
    assert_eq!(h.ok("account.console_ring", json!({"acc": acc, "count": 2, "bytes": 4096})), json!({"count": 2, "bytes": 4096}));
    let two = h.ok("account.console_backlog", json!({"acc": acc}))["backlog"].clone();
    assert_eq!(two.as_array().unwrap().as_slice(), &kept[kept.len() - 2..]);
    h.ok("account.console_ring", json!({"acc": acc, "count": 0}));
    assert_eq!(h.ok("account.console_backlog", json!({"acc": acc})), json!({"backlog": []}));
}
