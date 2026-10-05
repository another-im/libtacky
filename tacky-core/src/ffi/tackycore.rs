//! The core: a C ABI over [`crate::Core`], two calls and a lifecycle.
//!
//! `tacky_core_call` takes one request frame of ARCHITECTURE.md §2.1 for the
//! module `core` and returns its reply, when there is one now;
//! `tacky_core_poll` drains event frames. The methods,
//! arguments and events are the module docs of `crate::host`. This is
//! what replaced the `axs_*` session entry points (2026-09-29): Tacky's
//! `conn` holds an XMPP account on the core instead of a session handle.
//!
//! Here rather than in a crate of its own because this is the one library
//! every host links (the crate docs say why there is only one), and so the
//! conventions are this crate's: every entry point guarded against panics,
//! one error slot per thread (`tacky_core_last_error` reads the slot
//! `axs_last_error` does), out buffers freed with the crate's free, and a
//! notify that cannot run after `tacky_core_destroy` has returned -- the
//! core's own gate, the same discipline as the session runner's.
//!
//! The header is `include/tacky_core.h`, written by hand: this module is
//! kept out of cbindgen's `tacky_ffi.h` (the `cbindgen:ignore` on its
//! `mod` line), so the generated header and its check are unchanged.

use std::ffi::{c_char, c_int, c_void};
use std::ptr;
use std::sync::{Arc, Mutex};

use crate::{Core, Role, Wake};

use crate::ffi::set_error;

/// Success.
pub const TACKY_CORE_OK: c_int = 0;
/// Bad argument: a null pointer, a frame that is not UTF-8.
pub const TACKY_CORE_E_ARG: c_int = 1;
/// A Rust panic below the ABI, caught at the boundary; the handle stays valid.
pub const TACKY_CORE_E_PANIC: c_int = 2;

/// A core handle. Opaque to C. Internally synchronised: calls on one handle
/// serialise; only `tacky_core_destroy` must not overlap another call on it.
pub struct TackyCore {
    core: Mutex<Core>,
}

impl core::fmt::Debug for TackyCore {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("TackyCore").finish_non_exhaustive()
    }
}

/// "Frames are waiting, come and poll." Runs on whatever thread produced
/// them (a transport thread, or the caller's own inside
/// `tacky_core_call`); it must only wake the host's event loop and must not
/// call back into `tacky_core_*`.
pub type TackyCoreNotifyFn = unsafe extern "C" fn(ud: *mut c_void);

struct Notify {
    f: TackyCoreNotifyFn,
    ud: *mut c_void,
}

// SAFETY: the host promises `ud` may be touched from any thread by `f`, and
// by nothing else there. `f` is a plain function pointer.
unsafe impl Send for Notify {}
unsafe impl Sync for Notify {}

fn out_string(s: String, out: *mut *mut u8, out_len: *mut usize) {
    let bytes = s.into_bytes().into_boxed_slice();
    let len = bytes.len();
    let p = Box::into_raw(bytes).cast::<u8>();
    // SAFETY: caller-validated pointers.
    unsafe {
        *out = p;
        *out_len = len;
    }
}

fn lock(c: &TackyCore) -> std::sync::MutexGuard<'_, Core> {
    c.core.lock().unwrap_or_else(|e| e.into_inner())
}

/// Open a core in the client role (`["core","role",{"role":"component"}]`
/// changes it). `notify`, which may be null for a host that polls on its own
/// schedule, is called with `ud` whenever frames are waiting, and never once
/// [`tacky_core_destroy`] has returned. Null on failure, with the message in
/// [`tacky_core_last_error`].
///
/// # Safety
///
/// `notify`, when given, must be valid and `ud` safe for it to use from
/// another thread until `tacky_core_destroy` returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_core_open(
    notify: Option<unsafe extern "C" fn(ud: *mut c_void)>,
    ud: *mut c_void,
) -> *mut TackyCore {
    let mut out = ptr::null_mut();
    crate::ffi::guarded_unit(|| {
        let wake: Option<Wake> = notify.map(|f| {
            let n = Notify { f, ud };
            let w: Wake = Arc::new(move || {
                let n = &n;
                // SAFETY: valid per contract; never called after destroy (the
                // core's gate, shut in its drop).
                unsafe { (n.f)(n.ud) }
            });
            w
        });
        out = Box::into_raw(Box::new(TackyCore { core: Mutex::new(Core::new(Role::Client, wake)) }));
    });
    out
}

/// Everything the host has `handled` on every account is on disk: each
/// account releases the acks it was holding and sends the `<a/>` it owes
/// (LOCALSTORE.md §4). The host calls this after each batch of inbound
/// stanzas it has written and committed -- with a real `fsync` behind the
/// commit; in the browser worker, after a sync to IndexedDB that returned.
/// The frame `["core","durable",{}]` is the same call.
///
/// # Safety
///
/// `c` must be a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_core_durable(c: *mut TackyCore) -> c_int {
    crate::ffi::guarded(TACKY_CORE_E_PANIC, || {
        if c.is_null() {
            set_error("null pointer");
            return TACKY_CORE_E_ARG;
        }
        // SAFETY: live handle per contract.
        lock(unsafe { &*c }).durable();
        TACKY_CORE_OK
    })
}

/// Handle one request frame (UTF-8 JSON, `len` bytes). `*out` receives the
/// reply frame, or null for a notify. A malformed
/// frame is answered, not refused: `["error", token-or-null, "…"]`.
///
/// # Safety
///
/// `c` must be a live handle; `json` readable for `len` bytes; `out` and
/// `out_len` valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_core_call(
    c: *mut TackyCore,
    json: *const u8,
    len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> c_int {
    crate::ffi::guarded(TACKY_CORE_E_PANIC, || {
        if c.is_null() || json.is_null() || out.is_null() || out_len.is_null() {
            set_error("null pointer");
            return TACKY_CORE_E_ARG;
        }
        // SAFETY: per contract.
        unsafe {
            *out = ptr::null_mut();
            *out_len = 0;
        }
        // SAFETY: per contract.
        let bytes = unsafe { std::slice::from_raw_parts(json, len) };
        let Ok(frame) = std::str::from_utf8(bytes) else {
            set_error("frame is not UTF-8");
            return TACKY_CORE_E_ARG;
        };
        // SAFETY: live handle per contract.
        if let Some(reply) = lock(unsafe { &*c }).call(frame) {
            out_string(reply, out, out_len);
        }
        TACKY_CORE_OK
    })
}

/// The next frame for the host -- an event, or a reply that came later -- in
/// `*out`, or null when there is none.
///
/// # Safety
///
/// `c` must be a live handle; `out` and `out_len` valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_core_poll(c: *mut TackyCore, out: *mut *mut u8, out_len: *mut usize) -> c_int {
    crate::ffi::guarded(TACKY_CORE_E_PANIC, || {
        if c.is_null() || out.is_null() || out_len.is_null() {
            set_error("null pointer");
            return TACKY_CORE_E_ARG;
        }
        // SAFETY: per contract.
        unsafe {
            *out = ptr::null_mut();
            *out_len = 0;
        }
        // SAFETY: live handle per contract.
        if let Some(f) = lock(unsafe { &*c }).poll() {
            out_string(f, out, out_len);
        }
        TACKY_CORE_OK
    })
}

/// Free a buffer from [`tacky_core_call`] or [`tacky_core_poll`]. Zeroed
/// first: a frame may carry a stanza, and a stanza a secret.
///
/// # Safety
///
/// `p`/`len` must be exactly what was handed out, freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_core_free(p: *mut u8, len: usize) {
    crate::ffi::guarded_unit(|| {
        if p.is_null() {
            return;
        }
        // SAFETY: a boxed slice's raw parts, writable for `len` bytes.
        unsafe {
            ptr::write_bytes(p, 0, len);
            drop(Vec::from_raw_parts(p, len, len));
        }
    })
}

/// Close every account's connection without ceremony and free the handle. Once it returns the notify is never called
/// again, so its user data may be freed.
///
/// # Safety
///
/// `c` must have come from [`tacky_core_open`] and not been destroyed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_core_destroy(c: *mut TackyCore) {
    crate::ffi::guarded_unit(|| {
        if c.is_null() {
            return;
        }
        // SAFETY: from Box::into_raw in tacky_core_open, destroyed once.
        drop(unsafe { Box::from_raw(c) });
    })
}

/// The message of the last error on this thread, NUL-terminated; the same
/// slot as `axs_last_error`.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_core_last_error() -> *const c_char {
    crate::ffi::axs_last_error()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn call(c: *mut TackyCore, frame: &str) -> Option<String> {
        let mut out: *mut u8 = ptr::null_mut();
        let mut len = 0usize;
        assert_eq!(unsafe { tacky_core_call(c, frame.as_ptr(), frame.len(), &mut out, &mut len) }, TACKY_CORE_OK);
        if out.is_null() {
            return None;
        }
        let s = String::from_utf8(unsafe { std::slice::from_raw_parts(out, len) }.to_vec()).unwrap();
        unsafe { tacky_core_free(out, len) };
        Some(s)
    }

    fn poll(c: *mut TackyCore) -> Option<String> {
        let mut out: *mut u8 = ptr::null_mut();
        let mut len = 0usize;
        assert_eq!(unsafe { tacky_core_poll(c, &mut out, &mut len) }, TACKY_CORE_OK);
        if out.is_null() {
            return None;
        }
        let s = String::from_utf8(unsafe { std::slice::from_raw_parts(out, len) }.to_vec()).unwrap();
        unsafe { tacky_core_free(out, len) };
        Some(s)
    }

    unsafe extern "C" fn count(ud: *mut c_void) {
        // SAFETY: the test passes a live AtomicUsize.
        unsafe { &*ud.cast::<AtomicUsize>() }.fetch_add(1, Ordering::SeqCst);
    }

    #[test]
    fn two_calls_and_a_lifecycle() {
        let n = Box::new(AtomicUsize::new(0));
        let c = unsafe { tacky_core_open(Some(count), (&*n as *const AtomicUsize).cast_mut().cast()) };
        assert!(!c.is_null());
        assert_eq!(call(c, r#"["core","role",{},1]"#).as_deref(), Some(r#"["result",1,{"role":"client"}]"#));
        assert_eq!(call(c, r#"["core","role",{"role":"component"}]"#), None);
        assert_eq!(call(c, r#"["core","nope",{},2]"#).as_deref(), Some(r#"["error",2,"no such method: core.nope"]"#));
        assert!(call(c, "][").unwrap().starts_with(r#"["error",null,"frame: "#));
        // A failed notify is an Error event, and the host is told to poll.
        let before = n.load(Ordering::SeqCst);
        assert_eq!(call(c, r#"["core","account.close",{"acc":"x"}]"#), None);
        assert!(n.load(Ordering::SeqCst) > before);
        let ev = poll(c).unwrap();
        assert!(ev.starts_with(r#"["event","core","Error","#), "{ev}");
        assert_eq!(poll(c), None);
        let r = call(c, r#"["core","account.add",{"acc":"me@x","kind":"xmpp","config":{"domain":"x"}},3]"#).unwrap();
        assert_eq!(r, r#"["result",3,{"acc":"me@x","kind":"xmpp"}]"#);
        let r = call(c, r#"["core","capabilities",{"acc":"me@x"},4]"#).unwrap();
        assert!(r.contains(r#""role":"component""#), "{r}");
        // Not UTF-8 is an argument error; the handle is fine afterwards.
        let mut out: *mut u8 = ptr::null_mut();
        let mut len = 0usize;
        let bad = [0xffu8, 0xfe];
        assert_eq!(unsafe { tacky_core_call(c, bad.as_ptr(), bad.len(), &mut out, &mut len) }, TACKY_CORE_E_ARG);
        let msg = unsafe { std::ffi::CStr::from_ptr(tacky_core_last_error()) };
        assert_eq!(msg.to_str().unwrap(), "frame is not UTF-8");
        assert_eq!(unsafe { tacky_core_call(ptr::null_mut(), bad.as_ptr(), 2, &mut out, &mut len) }, TACKY_CORE_E_ARG);
        // Durable with nothing held is a no-op that answers OK.
        assert_eq!(unsafe { tacky_core_durable(c) }, TACKY_CORE_OK);
        assert_eq!(unsafe { tacky_core_durable(ptr::null_mut()) }, TACKY_CORE_E_ARG);
        assert_eq!(unsafe { tacky_core_poll(ptr::null_mut(), &mut out, &mut len) }, TACKY_CORE_E_ARG);
        assert_eq!(unsafe { tacky_core_poll(c, ptr::null_mut(), &mut len) }, TACKY_CORE_E_ARG);
        assert_eq!(unsafe { tacky_core_poll(c, &mut out, ptr::null_mut()) }, TACKY_CORE_E_ARG);
        unsafe { tacky_core_destroy(c) };
        let after = n.load(Ordering::SeqCst);
        drop(n);
        assert!(after > 0);
        // A poll-only host.
        let c = unsafe { tacky_core_open(None, ptr::null_mut()) };
        assert_eq!(call(c, r#"["core","account.connect",{"acc":"x"}]"#), None);
        assert!(poll(c).unwrap().contains("no such account: x"));
        unsafe { tacky_core_destroy(c) };
        unsafe { tacky_core_destroy(ptr::null_mut()) };
        unsafe { tacky_core_free(ptr::null_mut(), 0) };
    }

    // -- an XMPP account through the C surface -------------------------------
    // What the `axs_*` session entry points were tested for until
    // 2026-09-29, through the core's two calls instead.

    use tacky_xmpp::fakepeer::{FakePeer, PeerCmd, PeerConfig, PeerEvent};
    use serde_json::Value;
    use std::sync::{Condvar, Mutex};
    use std::time::{Duration, Instant};

    struct Flag(Mutex<bool>, Condvar);

    unsafe extern "C" fn notify(ud: *mut c_void) {
        // SAFETY: `ud` is the leaked Flag of the test.
        let f = unsafe { &*(ud as *const Flag) };
        *f.0.lock().unwrap() = true;
        f.1.notify_all();
    }

    fn open_flagged() -> (*mut TackyCore, &'static Flag) {
        let flag: &'static Flag = Box::leak(Box::new(Flag(Mutex::new(false), Condvar::new())));
        let c = unsafe { tacky_core_open(Some(notify), (flag as *const Flag).cast_mut().cast()) };
        assert!(!c.is_null());
        (c, flag)
    }

    fn frame(v: &str) -> Value {
        serde_json::from_str(v).unwrap()
    }

    /// The next event frame's name and args, waiting on the notify.
    fn next_event(c: *mut TackyCore, flag: &Flag, timeout: Duration) -> Option<(String, Value)> {
        let deadline = Instant::now() + timeout;
        loop {
            if let Some(f) = poll(c) {
                // Replies come back from the call itself: a poll is events only.
                let v = frame(&f);
                assert_eq!(v[0], "event", "{f}");
                return Some((v[2].as_str().unwrap_or("").to_owned(), v[3].clone()));
            }
            let mut g = flag.0.lock().unwrap();
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return None;
            }
            if !*g {
                g = flag.1.wait_timeout(g, left).unwrap().0;
            }
            *g = false;
        }
    }

    /// Events until one called `name`, skipping `Log`s and the like; a
    /// terminal one first is a failure.
    fn expect_event(c: *mut TackyCore, flag: &Flag, name: &str) -> Value {
        loop {
            let (n, args) = next_event(c, flag, Duration::from_secs(5)).expect("an event");
            let terminal = matches!(n.as_str(), "Disconnected" | "AuthError" | "ConnError");
            if n == name || terminal {
                assert_eq!(n, name, "{args}");
                return args;
            }
        }
    }

    fn result(c: *mut TackyCore, method: &str, args: &str) -> Value {
        let r = frame(&call(c, &format!(r#"["core","{method}",{args},7]"#)).expect("a reply"));
        assert_eq!(r[0], "result", "{method}: {r}");
        r[2].clone()
    }

    fn add_and_connect(c: *mut TackyCore, acc: &str, port: u16, extra: &str) {
        // The fixture offers no <starttls/> (TLS is tacky-xmpp's
        // tests/tls.rs), so allow_plain stands in for a channel with no
        // observer on it, as a .onion domain would be.
        result(
            c,
            "account.add",
            &format!(
                r#"{{"acc":"{acc}","kind":"xmpp","config":{{"domain":"example.test",
                    "endpoint":{{"kind":"starttls","host":"127.0.0.1","port":{port}}},
                    "username":"me","password":"secret","resource":"desk","allow_plain":true{extra}}}}}"#
            ),
        );
        result(c, "account.connect", &format!(r#"{{"acc":"{acc}"}}"#));
    }

    #[test]
    fn an_account_dials_sends_and_receives() {
        let peer = FakePeer::spawn(PeerConfig::default());
        let (c, flag) = open_flagged();
        // Connecting before configuring is refused by name.
        result(c, "account.add", r#"{"acc":"bare","kind":"xmpp"}"#);
        let r = frame(&call(c, r#"["core","account.connect",{"acc":"bare"},1]"#).unwrap());
        assert_eq!(r[0], "error", "{r}");
        result(c, "account.remove", r#"{"acc":"bare"}"#);

        add_and_connect(c, "me", peer.addr.port(), "");
        assert_eq!(expect_event(c, flag, "State")["state"], "connecting");
        let ready = expect_event(c, flag, "Ready");
        assert_eq!(ready["acc"], "me");
        assert_eq!(ready["jid"], "me@example.test/desk");
        assert_eq!(ready["resumed"], false);

        let sent = result(
            c,
            "send",
            r#"{"acc":"me","node":{"tag":"message","ns":"","attrs":[["to","you@example.test"],["id","m1"]],"body":"","tail":"",
                "children":[{"tag":"body","ns":"","attrs":[],"body":"hello","tail":"","children":[]}]}}"#,
        );
        let got = peer.expect_stanza(Duration::from_secs(5)).unwrap();
        assert_eq!(got.attr("id"), Some("m1"));
        assert_eq!(got.get_child("body", "jabber:client").map(|b| b.text()), Some("hello".into()));
        let acked = expect_event(c, flag, "Acked");
        assert_eq!(acked["ops"][0], sent["op"], "the ack names the op that sent it: {acked}");
        let attrs = acked["stanzas"][0]["attrs"].as_array().unwrap();
        assert!(attrs.iter().any(|a| a[0] == "id" && a[1] == "m1"), "{acked}");

        peer.send("<message xmlns='jabber:client' from='you@example.test/p' id='in'><body>yo</body></message>");
        let st = expect_event(c, flag, "Stanza");
        assert_eq!(st["h"], 1);
        assert_eq!(st["node"]["children"][0]["body"], "yo");
        // Handled alone answers the <r/> short; durable releases it and the
        // ack for 1 follows on its own (LOCALSTORE.md §4).
        result(c, "handled", r#"{"acc":"me","h":1}"#);
        peer.cmd(PeerCmd::RequestAck);
        let ack = peer.wait_for(Duration::from_secs(5), |e| matches!(e, PeerEvent::Ack(_)));
        assert!(matches!(ack, Some(PeerEvent::Ack(0))), "handled is not durable: {ack:?}");
        assert_eq!(unsafe { tacky_core_durable(c) }, TACKY_CORE_OK);
        let ack = peer.wait_for(Duration::from_secs(5), |e| matches!(e, PeerEvent::Ack(_)));
        assert!(matches!(ack, Some(PeerEvent::Ack(1))), "{ack:?}");

        let status = result(c, "status", r#"{"acc":"me"}"#);
        let d = &status["detail"];
        assert_eq!(d["connected"], true);
        assert_eq!(d["sm_enabled"], true);
        assert_eq!(d["state"], "connected");
        assert_eq!(d["attempt"], 0);

        // A tree that is not a stanza is an error reply, not a crash.
        let r = frame(&call(c, r#"["core","send",{"acc":"me","node":{"tag":""}},2]"#).unwrap());
        assert_eq!(r[0], "error", "{r}");

        result(c, "account.close", r#"{"acc":"me"}"#);
        assert!(peer.wait_for(Duration::from_secs(5), |e| matches!(e, PeerEvent::Closed)).is_some());
        assert_eq!(expect_event(c, flag, "State")["state"], "disconnected");
        assert!(next_event(c, flag, Duration::from_millis(300)).is_none(), "silent after close");
        unsafe { tacky_core_destroy(c) };
    }

    #[test]
    fn a_transport_failure_with_reconnect_is_a_conn_error_and_waiting() {
        let peer = FakePeer::spawn(PeerConfig::default());
        let (c, flag) = open_flagged();
        add_and_connect(c, "me", peer.addr.port(), r#","auto_reconnect":true,"backoff_ms":[100]"#);
        expect_event(c, flag, "Ready");
        peer.cmd(PeerCmd::Drop(0));
        let e = expect_event(c, flag, "ConnError");
        assert!(e["reason"].as_str().unwrap().contains("closed"), "{e}");
        // The error carries the wait; the state that follows says it.
        assert_eq!(expect_event(c, flag, "State")["state"], "waiting");
        // And back on its own, resumed.
        assert_eq!(expect_event(c, flag, "Ready")["resumed"], true);
        unsafe { tacky_core_destroy(c) };
    }

    /// The Tcl host queues a `Tcl_Event` from the notify and frees the target
    /// behind `ud` right after `tacky_core_destroy`. Destroy a core while its
    /// account is dialling, logging in or receiving, and count the notifies
    /// that run after the destroy returned: there must be none, or the host
    /// would be handed a freed pointer. `ud` is leaked on purpose, so a late
    /// call is counted rather than being a real use-after-free in the test.
    #[test]
    fn no_notify_runs_after_tacky_core_destroy() {
        use std::sync::atomic::AtomicBool;
        struct Ud {
            alive: AtomicBool,
            late: AtomicUsize,
            total: AtomicUsize,
        }
        unsafe extern "C" fn counting(ud: *mut c_void) {
            // SAFETY: `ud` is the leaked `Ud` below.
            let u = unsafe { &*(ud as *const Ud) };
            u.total.fetch_add(1, Ordering::SeqCst);
            let late = !u.alive.load(Ordering::SeqCst);
            u.late.fetch_add(usize::from(late), Ordering::SeqCst);
        }
        let peer = FakePeer::spawn(PeerConfig::default());
        let mut exercised = 0;
        for round in 0..24u64 {
            let ud: &'static Ud =
                Box::leak(Box::new(Ud { alive: AtomicBool::new(true), late: AtomicUsize::new(0), total: AtomicUsize::new(0) }));
            let c = unsafe { tacky_core_open(Some(counting), (ud as *const Ud).cast_mut().cast()) };
            add_and_connect(c, "me", peer.addr.port(), r#","auto_reconnect":true,"backoff_ms":[1]"#);
            match round % 3 {
                0 => {}
                1 => std::thread::sleep(Duration::from_millis(round / 3)),
                _ => {
                    let deadline = Instant::now() + Duration::from_secs(5);
                    while Instant::now() < deadline {
                        while poll(c).is_some() {}
                        if result(c, "status", r#"{"acc":"me"}"#)["ready"] == true {
                            break;
                        }
                        std::thread::sleep(Duration::from_millis(1));
                    }
                    for _ in 0..4 {
                        peer.send("<message xmlns='jabber:client' from='you@example.test/p'><body>x</body></message>");
                    }
                }
            }
            unsafe { tacky_core_destroy(c) };
            ud.alive.store(false, Ordering::SeqCst);
            std::thread::sleep(Duration::from_millis(20));
            assert_eq!(ud.late.load(Ordering::SeqCst), 0, "round {round}: a notify ran after tacky_core_destroy");
            exercised += ud.total.load(Ordering::SeqCst);
            let _ = peer.drain();
        }
        assert!(exercised > 0, "the notify was exercised at all");
    }
}
