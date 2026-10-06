//! The core a host holds: accounts, their backends, and the frames.
//!
//! [`Core`] is what replaced the old extension's session commands with two (2026-09-29): a
//! host hands it request frames through [`Core::call`] and drains event
//! frames through [`Core::poll`], in the frame
//! protocol of ARCHITECTURE.md §2.1, for one module, `core`:
//!
//! ```text
//! request  ["core","method",{args}]            notify, no reply
//!          ["core","method",{args},token]      request, exactly one reply
//! reply    ["result",token,data] | ["error",token,"message"]
//! event    ["event","core","Name",{args}]
//! ```
//!
//! | method | args | reply |
//! |---|---|---|
//! | `role` | `role?` (`client`/`component`) | `{role}` |
//! | `account.add` | `acc`, `kind` (`xmpp`), `config?` (the settings object, `xmpp::config_from_value`) | `{acc, kind}` |
//! | `account.remove` | `acc` | `true` (closes it first) |
//! | `account.configure` | `acc`, `config` | `true` |
//! | `account.connect` / `account.close` | `acc` | `true` |
//! | `account.suspend` | `acc` | `{did}` |
//! | `account.console` | `acc`, `on` | `{on, backlog}`: the XML console; while on the account's events include `Event {module xmpp, name Console, args {dir, xml, bytes}}` for every element written or read (XMPP: tacky-xmpp's `console`); `backlog` is what `account.console_ring` kept before it was turned on, `[{dir, xml, bytes, ts}]` oldest first (`ts` milliseconds since the epoch), taken in the same step, `[]` when turned off |
//! | `account.console_ring` | `acc`, `count`, `bytes?` (2 MiB when absent) | `{count, bytes}`: the console's backlog, the last `count` elements written or read kept in memory, `bytes` bytes of text at most, whether the console is on or not; 0 keeps nothing and drops what was kept (`{0, 0}` for a protocol without a console) |
//! | `account.console_backlog` | `acc` | `{backlog}`: what the backlog holds, as `account.console`'s, which it keeps holding |
//! | `account.credential_stored` | `acc`, `token` | `true`: the host has stored the credential an event issued (XMPP: the `FastToken` event's token) where its next process reads it, so the session's own redials may present it; until then they present the one stored before (tacky-xmpp's `session` module docs, FAST tokens) |
//! | `account.list` | | `[{acc, kind, state}]` |
//! | `network.online` | `online`, `acc?` | `{did}` (how many did something) |
//! | `network.changed` | `acc?` | `{did}` |
//! | `network.active` | `active`, `acc?` | `{did}` |
//! | `send` | `acc`, `node` (a stanza) | `{op}` |
//! | `handled` | `acc`, `h` | `true` |
//! | `durable` | | `true`: every account releases the acks it held for what the host handled (LOCALSTORE.md §4); also the C call `tacky_core_durable` |
//! | `status` | `acc` | `{acc, kind, state, ready, detail}` |
//! | `capabilities` | `acc` | `{protocol, stanzas, resume, suspend, csi, features, role}` |
//!
//! A `network.*` without `acc` goes to every account and is remembered for
//! accounts added later, as `conn set_online` is in the taco. Every method
//! answers at once.
//!
//! Events, each with `acc`: `State {state}`, `Ready {resumed, jid, features,
//! inline}`, `Stanza {h, node}` (answer with `handled`), `Acked {ops,
//! stanzas}`, `ConnError {reason, condition, retry_in_ms}`, `AuthError
//! {reason, condition, relink}` (`relink`: the account's only credential,
//! a FAST token, was refused as dead and kept; the device needs linking
//! again), `Disconnected {reason, condition}`, `Log {level,
//! text}`, `Event {module, name, args}` (an XMPP extra such as
//! `FastToken`), and `Error {method, message}` for a notify that failed (a
//! notify gets no reply, so this is where its failure goes; it carries
//! `acc` `""`).
//!
//! # Liveness
//!
//! For now the core forwards the host's network facts to every backend and
//! the XMPP runner applies its own policy (LIVENESS.md §2-§3, §9). Moving
//! the backoff, the offline hold and the probe grace up here, so that one
//! policy covers every protocol and a backend reports facts, is step 3's.

use std::collections::{BTreeMap, VecDeque};
use std::sync::{Arc, Mutex};

use serde_json::{Value, json};

use crate::backend::{AccountConfig, Backend, ConsoleLine, Inbound, NetworkEvent, Outbound, Role, Wake};
#[cfg(any(feature = "net", feature = "browser"))]
use crate::xmpp::XmppBackend;

/// The gate every wake goes through, holding whether the core is gone: the
/// same discipline as the runner's `Core::gate` in tacky-xmpp. A C
/// host frees its user data right after destroying the core; a wake that ran
/// after that would run on freed memory. So the host's callback is only
/// called with this lock held and the flag clear, and [`Core`]'s drop sets
/// the flag under the same lock, after every backend (and so every thread
/// that could wake) has been let go of -- which also waits for a call in
/// flight.
struct Gate {
    closed: Mutex<bool>,
    host: Option<Wake>,
}

impl Gate {
    fn fire(&self) {
        let closed = self.closed.lock().unwrap_or_else(|e| e.into_inner());
        if !*closed {
            if let Some(f) = &self.host {
                f();
            }
        }
    }

    fn shut(&self) {
        *self.closed.lock().unwrap_or_else(|e| e.into_inner()) = true;
    }
}

struct Account {
    backend: Box<dyn Backend>,
}

/// Accounts, their backends, and the frame dispatcher.
pub struct Core {
    role: Role,
    gate: Arc<Gate>,
    wake: Wake,
    accounts: BTreeMap<String, Account>,
    /// Frames ready for the host, before any backend's.
    out: VecDeque<String>,
    /// Where the next poll starts, so one busy account does not starve the
    /// others.
    cursor: usize,
    online: Option<bool>,
    active: Option<bool>,
}

impl core::fmt::Debug for Core {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Core")
            .field("role", &self.role)
            .field("accounts", &self.accounts.keys().collect::<Vec<_>>())
            .finish_non_exhaustive()
    }
}

type Res = Result<Value, String>;

fn arg_str<'a>(args: &'a Value, key: &str) -> Result<&'a str, String> {
    args.get(key).and_then(Value::as_str).ok_or_else(|| format!("missing argument: {key}"))
}

fn arg_bool(args: &Value, key: &str) -> Result<bool, String> {
    match args.get(key) {
        Some(Value::Bool(b)) => Ok(*b),
        Some(Value::Number(n)) => Ok(n.as_i64().unwrap_or(0) != 0),
        Some(Value::String(s)) if s == "0" || s == "1" || s == "true" || s == "false" => Ok(s == "1" || s == "true"),
        _ => Err(format!("missing argument: {key} (a boolean)")),
    }
}

/// A non-negative count argument.
fn arg_size(args: &Value, key: &str) -> Result<usize, String> {
    args.get(key)
        .and_then(Value::as_u64)
        .and_then(|n| usize::try_from(n).ok())
        .ok_or_else(|| format!("missing argument: {key} (a count)"))
}

/// The console backlog's byte bound when the host names none: 2 MiB, as
/// tacky-xmpp's `console::BACKLOG_BYTES`.
const CONSOLE_BACKLOG_BYTES: usize = 2 * 1024 * 1024;

/// Kept console lines as the frames carry them, oldest first.
fn console_lines(lines: Vec<ConsoleLine>) -> Value {
    Value::Array(lines.into_iter().map(|l| json!({"dir": l.dir, "xml": l.xml, "bytes": l.bytes, "ts": l.ts})).collect())
}

fn opt(s: Option<String>) -> Value {
    s.map_or(Value::Null, Value::String)
}

impl Core {
    /// An empty core. `wake` is the host's "come and poll", called from any
    /// thread; `None` for a host that polls on its own schedule.
    pub fn new(role: Role, wake: Option<Wake>) -> Self {
        let gate = Arc::new(Gate { closed: Mutex::new(false), host: wake });
        let g2 = Arc::clone(&gate);
        let wake: Wake = Arc::new(move || g2.fire());
        Self {
            role,
            gate,
            wake,
            accounts: BTreeMap::new(),
            out: VecDeque::new(),
            cursor: 0,
            online: None,
            active: None,
        }
    }

    /// The role.
    pub fn role(&self) -> Role {
        self.role
    }

    /// Change the role; accounts configured afterwards see it.
    pub fn set_role(&mut self, role: Role) {
        self.role = role;
    }

    /// Everything the host has handled, on every account, is on disk:
    /// each backend releases the acks it was holding (LOCALSTORE.md §4).
    /// Hosts have one store per process and commit synchronously, so
    /// per-account granularity would buy nothing.
    pub fn durable(&mut self) {
        for a in self.accounts.values_mut() {
            a.backend.durable();
        }
    }

    /// The wake the backends are handed (gated).
    pub fn wake(&self) -> Wake {
        Arc::clone(&self.wake)
    }

    /// Add an account over `backend`, applying the network words the host
    /// said before it existed.
    pub fn add_backend(&mut self, acc: &str, backend: Box<dyn Backend>) -> Result<(), String> {
        self.insert(acc, backend)
    }

    fn insert(&mut self, acc: &str, mut backend: Box<dyn Backend>) -> Result<(), String> {
        if acc.is_empty() {
            return Err("missing argument: acc".into());
        }
        if self.accounts.contains_key(acc) {
            return Err(format!("account exists: {acc}"));
        }
        if let Some(on) = self.online {
            backend.network(NetworkEvent::Online(on));
        }
        if let Some(on) = self.active {
            backend.network(NetworkEvent::Active(on));
        }
        self.accounts.insert(acc.to_owned(), Account { backend });
        Ok(())
    }

    /// An XMPP account, configured with `settings` when given.
    #[cfg(any(feature = "net", feature = "browser"))]
    pub fn add_xmpp(&mut self, acc: &str, settings: Option<&Value>) -> Result<(), String> {
        let mut b = XmppBackend::new(self.wake());
        if let Some(s) = settings {
            b.configure(&AccountConfig { acc: acc.to_owned(), role: self.role, settings: s.clone() })
                .map_err(|e| e.to_string())?;
        }
        self.insert(acc, Box::new(b))
    }

    /// Close and drop an account.
    pub fn remove(&mut self, acc: &str) -> Result<(), String> {
        let Some(mut a) = self.accounts.remove(acc) else {
            return Err(format!("no such account: {acc}"));
        };
        a.backend.close();
        Ok(())
    }

    /// The account's backend.
    pub fn backend(&mut self, acc: &str) -> Result<&mut dyn Backend, String> {
        match self.accounts.get_mut(acc) {
            Some(a) => Ok(a.backend.as_mut()),
            None => Err(format!("no such account: {acc}")),
        }
    }

    /// Forward a network fact to one account, or to every one (and remember
    /// it for accounts added later). How many did something.
    pub fn network(&mut self, acc: Option<&str>, ev: NetworkEvent) -> Result<usize, String> {
        if let Some(acc) = acc {
            return Ok(usize::from(self.backend(acc)?.network(ev)));
        }
        match ev {
            NetworkEvent::Online(on) => self.online = Some(on),
            NetworkEvent::Active(on) => self.active = Some(on),
            NetworkEvent::Changed => {}
        }
        Ok(self.accounts.values_mut().filter_map(|a| a.backend.network(ev).then_some(())).count())
    }

    // -----------------------------------------------------------------------
    // Frames

    /// Handle one request frame. The reply; `None` for a notify.
    pub fn call(&mut self, frame: &str) -> Option<String> {
        let v: Value = match serde_json::from_str(frame) {
            Ok(v) => v,
            Err(e) => return Some(json!(["error", Value::Null, format!("frame: {e}")]).to_string()),
        };
        let arr = match v.as_array() {
            Some(a) if a.len() == 3 || a.len() == 4 => a,
            _ => return Some(json!(["error", Value::Null, "frame: not [module, method, args, token?]"]).to_string()),
        };
        let token = arr.get(3).cloned();
        let module = arr.first().and_then(Value::as_str).unwrap_or("");
        let method = arr.get(1).and_then(Value::as_str).unwrap_or("").to_owned();
        let args = arr.get(2).cloned().unwrap_or(Value::Null);
        let res = if module != "core" {
            Err(format!("no such module: {module}"))
        } else if !args.is_object() {
            Err("args is not an object".to_owned())
        } else {
            self.dispatch(&method, &args)
        };
        match (token, res) {
            (Some(tok), Ok(data)) => Some(json!(["result", tok, data]).to_string()),
            (Some(tok), Err(msg)) => Some(json!(["error", tok, msg]).to_string()),
            (None, Ok(_)) => None,
            (None, Err(msg)) => {
                self.out.push_back(event("Error", json!({"acc": "", "method": method, "message": msg})));
                (self.wake)();
                None
            }
        }
    }

    /// The next frame for the host: an event.
    pub fn poll(&mut self) -> Option<String> {
        if let Some(f) = self.out.pop_front() {
            return Some(f);
        }
        let n = self.accounts.len();
        if n > 0 {
            let names: Vec<String> = self.accounts.keys().cloned().collect();
            for i in 0..n {
                let idx = (self.cursor + i) % n;
                let Some(acc) = names.get(idx) else { continue };
                let item = self.accounts.get_mut(acc).and_then(|a| a.backend.poll());
                if let Some(item) = item {
                    self.cursor = (idx + 1) % n;
                    return Some(self.frame(acc, item));
                }
            }
        }
        None
    }

    fn frame(&self, acc: &str, item: Inbound) -> String {
        match item {
            Inbound::State(s) => event("State", json!({"acc": acc, "state": s})),
            Inbound::Ready { resumed, jid, features, inline } => event(
                "Ready",
                json!({"acc": acc, "resumed": resumed, "jid": opt(jid), "features": features, "inline": inline}),
            ),
            Inbound::Stanza { h, node } => {
                let mut a = json!({"acc": acc, "h": h});
                a["node"] = node;
                event("Stanza", a)
            }
            Inbound::Acked { ops, stanzas } => {
                let mut a = json!({"acc": acc, "ops": ops});
                a["stanzas"] = Value::Array(stanzas);
                event("Acked", a)
            }
            Inbound::ConnError { reason, condition, retry_in_ms } => event(
                "ConnError",
                json!({"acc": acc, "reason": reason, "condition": opt(condition), "retry_in_ms": retry_in_ms}),
            ),
            Inbound::AuthError { reason, condition, relink } => event(
                "AuthError",
                json!({"acc": acc, "reason": reason, "condition": opt(condition), "relink": relink}),
            ),
            Inbound::Disconnected { reason, condition } => {
                event("Disconnected", json!({"acc": acc, "reason": reason, "condition": opt(condition)}))
            }
            Inbound::Log { level, text } => event("Log", json!({"acc": acc, "level": level, "text": text})),
            Inbound::Event { module, name, args } => {
                let mut a = json!({"acc": acc, "module": module, "name": name});
                a["args"] = args;
                event("Event", a)
            }
        }
    }

    fn dispatch(&mut self, method: &str, args: &Value) -> Res {
        match method {
            "role" => {
                if let Some(r) = args.get("role") {
                    let r = r.as_str().and_then(Role::parse).ok_or("role is client or component")?;
                    self.role = r;
                }
                Ok(json!({"role": self.role.as_str()}))
            }
            "account.add" => {
                let acc = arg_str(args, "acc")?;
                let kind = arg_str(args, "kind")?;
                match kind {
                    #[cfg(any(feature = "net", feature = "browser"))]
                    "xmpp" => self.add_xmpp(acc, args.get("config").filter(|c| !c.is_null()))?,
                    other => return Err(format!("no such account kind: {other}")),
                }
                Ok(json!({"acc": acc, "kind": kind}))
            }
            "account.remove" => {
                self.remove(arg_str(args, "acc")?)?;
                Ok(json!(true))
            }
            "account.configure" => {
                let acc = arg_str(args, "acc")?.to_owned();
                let role = self.role;
                let settings = args.get("config").cloned().ok_or("missing argument: config")?;
                self.backend(&acc)?
                    .configure(&AccountConfig { acc: acc.clone(), role, settings })
                    .map_err(|e| e.to_string())?;
                Ok(json!(true))
            }
            "account.connect" => {
                self.backend(arg_str(args, "acc")?)?.connect().map_err(|e| e.to_string())?;
                Ok(json!(true))
            }
            "account.close" => {
                self.backend(arg_str(args, "acc")?)?.close();
                Ok(json!(true))
            }
            "account.suspend" => {
                let did = self.backend(arg_str(args, "acc")?)?.suspend();
                Ok(json!({"did": did}))
            }
            "account.console" => {
                let on = arg_bool(args, "on")?;
                let (on, backlog) = self.backend(arg_str(args, "acc")?)?.console(on);
                Ok(json!({"on": on, "backlog": console_lines(backlog)}))
            }
            "account.console_ring" => {
                let acc = arg_str(args, "acc")?.to_owned();
                let count = arg_size(args, "count")?;
                let bytes = match args.get("bytes") {
                    None | Some(Value::Null) => CONSOLE_BACKLOG_BYTES,
                    Some(_) => arg_size(args, "bytes")?,
                };
                let (count, bytes) = self.backend(&acc)?.console_ring(count, bytes);
                Ok(json!({"count": count, "bytes": bytes}))
            }
            "account.console_backlog" => {
                let backlog = self.backend(arg_str(args, "acc")?)?.console_backlog();
                Ok(json!({"backlog": console_lines(backlog)}))
            }
            "account.credential_stored" => {
                let token = arg_str(args, "token")?.to_owned();
                self.backend(arg_str(args, "acc")?)?.credential_stored(&token);
                Ok(json!(true))
            }
            "account.list" => Ok(Value::Array(
                self.accounts
                    .iter()
                    .map(|(acc, a)| json!({"acc": acc, "kind": a.backend.kind(), "state": a.backend.status().state}))
                    .collect(),
            )),
            "network.online" => {
                let did = self.network(args.get("acc").and_then(Value::as_str), NetworkEvent::Online(arg_bool(args, "online")?))?;
                Ok(json!({"did": did}))
            }
            "network.changed" => {
                let did = self.network(args.get("acc").and_then(Value::as_str), NetworkEvent::Changed)?;
                Ok(json!({"did": did}))
            }
            "network.active" => {
                let did = self.network(args.get("acc").and_then(Value::as_str), NetworkEvent::Active(arg_bool(args, "active")?))?;
                Ok(json!({"did": did}))
            }
            "send" => {
                let acc = arg_str(args, "acc")?.to_owned();
                let b = self.backend(&acc)?;
                let node = args.get("node").ok_or("missing argument: node (a stanza)")?;
                let op = b.submit(Outbound::Stanza(node.clone())).map_err(|e| e.to_string())?;
                Ok(json!({"op": op}))
            }
            "durable" => {
                self.durable();
                Ok(json!(true))
            }
            "handled" => {
                let acc = arg_str(args, "acc")?.to_owned();
                let h = args
                    .get("h")
                    .and_then(Value::as_u64)
                    .and_then(|h| u32::try_from(h).ok())
                    .ok_or("missing argument: h (a count)")?;
                self.backend(&acc)?.handled(h);
                Ok(json!(true))
            }
            "status" => {
                let acc = arg_str(args, "acc")?.to_owned();
                let b = self.backend(&acc)?;
                let st = b.status();
                Ok(json!({"acc": acc, "kind": b.kind(), "state": st.state, "ready": st.ready, "detail": st.detail}))
            }
            "capabilities" => {
                let acc = arg_str(args, "acc")?.to_owned();
                let role = self.role;
                let mut caps = self.backend(&acc)?.capabilities().to_json();
                caps["role"] = json!(role.as_str());
                Ok(caps)
            }
            other => Err(format!("no such method: core.{other}")),
        }
    }
}

fn event(name: &str, args: Value) -> String {
    json!(["event", "core", name, args]).to_string()
}

impl Drop for Core {
    fn drop(&mut self) {
        // Every backend first: a runner's drop shuts its own gate and waits
        // for a notify in flight. Then this gate, which waits for any wake
        // still running and stops every later one.
        self.accounts.clear();
        self.gate.shut();
    }
}
