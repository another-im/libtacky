//! The session in a browser: the same [`Session`], over a WebSocket the page
//! owns.
//!
//! `runner` and this module are the two shells of one session
//! (XMPPCUT.md §5). The policy -- negotiation, XEP-0198, resume and replay,
//! the host-released ack, the reconnect schedule, the connect watchdog, the
//! probes and the keepalive, the offline hold -- is `session.rs`'s, and the
//! events a host sees are the same [`Event`]s in the same order. The
//! difference is entirely in how bytes and time arrive:
//!
//! | | `runner` | `browser` |
//! |---|---|---|
//! | bytes in | a thread blocked in `poll(2)` | an `onmessage` callback |
//! | bytes out | `write(2)` | `emscripten_websocket_send_utf8_text` |
//! | time | the transport thread's wait, a timer thread | `emscripten_set_timeout` |
//! | locking | `Mutex`, two threads | `RefCell`, one thread |
//!
//! A host swaps one for the other by changing an import.
//!
//! # Re-entrancy, which is the thing to be careful about
//!
//! A browser callback runs when the C stack has been unwound -- for a host
//! that waits in an Asyncify sleep (an interpreter's notifier), inside it. So `onmessage` can arrive
//! at what looks like an arbitrary moment. Two rules keep that safe, and both
//! are load-bearing:
//!
//! 1. **A callback does almost nothing.** It appends to the mailbox and
//!    returns. No parsing, no session work, no events. So the `RefCell` is
//!    borrowed for a few instructions with no chance of anything re-entering
//!    underneath.
//! 2. **All the real work happens in [`Runner::next_event`]**, which the host
//!    calls on its own stack. That is also where a nested borrow would be a
//!    bug rather than a hazard, and it is a single call site.
//!
//! The reason is sharper than "keep it short": a callback can fire *from
//! inside* one of our own calls into the browser. Registering handlers on a
//! socket whose connection has already failed delivers the failure
//! immediately; `send_text` on a socket the other end has closed can do the
//! same. A callback that reached for the session would then find it borrowed
//! by the very call that provoked it, and `RefCell` answers that by panicking
//! -- which is exactly what a domain that does not resolve used to do, every
//! time. So callbacks touch the mailbox and nothing else, and the mailbox is
//! never borrowed across a call into the browser.
//!
//! The `notify` callback is the one thing a callback calls outward. It must do
//! no more than wake the host's event loop, which is what its contract already
//! says.

use std::cell::RefCell;
use std::ffi::c_void;
use std::sync::Arc;
use std::time::{Instant, SystemTime};

use minidom::Element;

use crate::api::{Config, Endpoint, Event, Status};
use crate::error::Error;
use crate::session::{Command, Input, Output, Session};
use crate::xmlstream::Framing;

mod sys;

/// What a browser callback leaves behind, in the order it happened.
///
/// The order is the whole point. A server that objects to something says so
/// and then closes: `<stream:error><conflict/></stream:error>` and the close
/// frame arrive together, so `onmessage` and `onclose` land in the same
/// batch. Reporting the close first would throw the error away and leave
/// every such failure looking like a bare "the server closed the connection
/// (1000)" -- retryable, condition-less, and so reconnected into forever
/// against a server that had already given its reason. A socket cannot
/// deliver its EOF ahead of the bytes before it; here the two are separate
/// events, and the mailbox keeps them in order.
enum Wake {
    Opened(i32),
    Bytes(i32, Vec<u8>),
    Closed(i32, String),
    Timer,
    /// The host-meta fetch with this handle finished: the body, or the
    /// HTTP status it failed with (0 for no answer at all, CORS included).
    Fetched(i32, Result<Vec<u8>, i32>),
}

/// XEP-0156 discovery for the account's domain (see `url_for`).
#[derive(Debug, Default)]
enum Discovery {
    /// Not asked yet.
    #[default]
    Unknown,
    /// The fetch under way; `dial` is whether a dial waits for it (a dial
    /// the session has since abandoned no longer does). `_deadline` is
    /// held to be dropped: it wakes the runner
    /// [`crate::hostmeta::FETCH_TIMEOUT`] after `since`, when the dial
    /// stops waiting and takes the convention.
    Asking { domain: String, fetch: sys::Fetch, dial: bool, since: Instant, _deadline: sys::Timer },
    /// The answer for `domain`: the endpoint it named, if any, and which
    /// URL the next dial takes.
    Known { domain: String, choice: crate::hostmeta::WebSocketChoice },
}

struct Inner {
    session: Session,
    /// The socket of the current dial, if one is open or opening.
    socket: Option<sys::Socket>,
    /// Whether that socket's URL is `wss://`: TLS before the first XMPP byte.
    encrypted: bool,
    /// That socket's URL, and whether it ever opened: one that closes
    /// unopened sends the next dial to the other discovered URL.
    url: String,
    opened: bool,
    /// The one timer, for the session's soonest deadline; replaced on every
    /// pass that names one, dropped (cancelled) on one that does not.
    timer: Option<sys::Timer>,
    /// What the domain's host-meta said, asked once per runner.
    discovery: Discovery,
}

/// One account's session, across reconnects.
///
/// The browser counterpart of `runner::Runner`, method for method.
pub struct Runner {
    inner: RefCell<Inner>,
    /// Kept apart from `inner` on purpose; see [`Wake`] and the module docs.
    mail: RefCell<Vec<Wake>>,
    notify: Arc<dyn Fn() + Send + Sync>,
}

impl Drop for Runner {
    /// The C host frees the runner right after `axs_destroy`, while the
    /// browser may still hold a socket whose four callbacks and a timer
    /// point at it. Both are cut here: the timer cancels itself on drop,
    /// and the socket's drop closes and deletes it, which is what stops
    /// the browser calling back. This shell has no notify gate like the
    /// threaded one's -- one thread, nothing to wait for -- so the promise
    /// that the notify is never called after destroy rests on exactly
    /// that: nothing the browser could call from is registered any more
    /// once this returns.
    fn drop(&mut self) {
        let mut g = self.inner.borrow_mut();
        g.timer = None;
        g.socket = None;
        // Aborts a host-meta fetch still out, whose callback carries us too.
        g.discovery = Discovery::Unknown;
    }
}

/// One thread, and therefore no sharing.
///
/// The `Send`/`Sync` claim is what the C ABI needs in order to hold a `Runner`
/// behind a pointer, and it is honest only because this build has exactly one
/// thread: `wasm32-unknown-emscripten` without `-pthread`, where
/// `std::thread::spawn` fails outright. A build with pthreads must not use this
/// shell from more than one of them.
unsafe impl Send for Runner {}
unsafe impl Sync for Runner {}

impl core::fmt::Debug for Runner {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        // Deliberately shallow: `Config` holds a password, and a `Debug` three
        // levels up is how a credential reaches a bug report (§4.14).
        f.debug_struct("browser::Runner").field("session", &self.inner.borrow().session).finish_non_exhaustive()
    }
}

impl Runner {
    /// A session that is not configured and not connected.
    ///
    /// `notify` is called when events become available. It runs from a browser
    /// callback and must do nothing but wake the host's event loop.
    pub fn new(notify: Arc<dyn Fn() + Send + Sync>) -> Self {
        Self {
            inner: RefCell::new(Inner {
                session: Session::new(Instant::now()),
                socket: None,
                encrypted: false,
                url: String::new(),
                opened: false,
                timer: None,
                discovery: Discovery::Unknown,
            }),
            mail: RefCell::new(Vec::new()),
            notify,
        }
    }

    /// Store where and how to connect. Takes effect at the next
    /// [`Runner::connect`]; a live connection is left alone.
    pub fn configure(&self, cfg: Config) {
        self.inner.borrow_mut().session.configure(cfg);
    }

    /// The configuration, if one has been set.
    pub fn config(&self) -> Option<Config> {
        self.inner.borrow().session.config().cloned()
    }

    /// Dial. Any connection already attached is abandoned and a scheduled
    /// reconnect cancelled.
    ///
    /// # Errors
    ///
    /// Nothing configured. A socket the browser refuses to open is reported
    /// as a transport failure through the events, like any other.
    pub fn connect(&self) -> Result<(), Error> {
        if self.inner.borrow().session.config().is_none() {
            return Err(Error::Negotiation("not configured".into()));
        }
        self.command(Command::Connect);
        Ok(())
    }

    /// Queue a stanza. Never fails: before the stream is ready, and between
    /// connections, stanzas wait and go out on `Ready`.
    pub fn send(&self, stanza: Element) {
        self.command(Command::Send(stanza));
    }

    /// The host has written everything stanza `h` caused. Recorded, not
    /// acked: the `<a/>` waits for [`Runner::durable`].
    pub fn handled(&self, h: u32) {
        self.command(Command::Handled(h));
    }

    /// Everything the host has handled is on disk -- in the worker, a sync
    /// to IndexedDB that returned (LOCALSTORE.md §4): release it, and send
    /// the `<a/>` owed, if any, at once.
    pub fn durable(&self) {
        self.command(Command::Durable);
    }

    /// Close politely. One `State("disconnected")` follows and nothing else.
    pub fn close(&self) {
        self.command(Command::Close);
    }

    /// Drop the connection without a footer and stop retrying, keeping the
    /// resume id and both queues for the next `connect`; the threaded shell's
    /// `suspend`, for a page about to be frozen (`pagehide`, a mobile browser
    /// backgrounding the tab). Returns whether there was anything to suspend.
    pub fn suspend(&self) -> bool {
        self.command(Command::Suspend)
    }

    /// The network changed under the page: a connected stream is probed with
    /// `<r/>` under the probe grace, a reconnect waiting out its backoff or a
    /// dial older than the resume deadline starts over now. Nothing when
    /// disconnected or suspended. Returns whether anything was done.
    pub fn network_changed(&self) -> bool {
        self.command(Command::NetworkChanged)
    }

    /// The page says whether there is a network (LIVENESS.md §9): the same
    /// offline hold, hedge dial and probe the threaded shell gives its
    /// host. Returns whether anything was done beyond remembering the word.
    pub fn set_online(&self, online: bool) -> bool {
        self.command(Command::SetOnline(online))
    }

    /// The XML console: while on, every element written or read is also an
    /// [`crate::api::Event::Console`] (credentials redacted, see [`crate::console`]).
    pub fn set_console(&self, on: bool) {
        self.command(Command::SetConsole(on));
    }

    /// The console turned on with what its backlog held before it was,
    /// oldest first, in one step: every element after the snapshot is an
    /// [`crate::api::Event::Console`] and none before it is, so a host that
    /// shows the backlog and then the events misses nothing and shows
    /// nothing twice (unless the console was on already, when the events
    /// still queued are in the snapshot as well).
    pub fn open_console(&self) -> Vec<crate::console::Kept> {
        self.command_with(Command::SetConsole(true), |s| s.console_backlog()).1
    }

    /// The console's backlog: keep the last `count` elements written or
    /// read, `bytes` bytes of text at most, whether the console is on or
    /// not (credentials redacted as the console's; in memory only). 0 keeps
    /// nothing and drops what was kept.
    pub fn set_console_ring(&self, count: usize, bytes: usize) {
        self.command(Command::SetConsoleRing { count, bytes });
    }

    /// What the console's backlog holds, oldest first; it keeps holding it.
    pub fn console_backlog(&self) -> Vec<crate::console::Kept> {
        self.inner.borrow().session.console_backlog()
    }

    /// The host has stored this FAST token, the one an
    /// [`crate::api::Event::FastTokenIssued`] named, where its next process
    /// reads it: only now do the session's own redials present it. Until
    /// then they present the token stored before, which the server honours
    /// until the new one is used. A token that is not the one pending
    /// changes nothing.
    pub fn fast_token_stored(&self, token: &str) {
        self.command(Command::FastTokenStored(token.to_owned()));
    }

    /// XEP-0352: whether the user is looking. Sent when the server offers
    /// `urn:xmpp:csi:0`, now and again on every later ready stream.
    pub fn set_active(&self, active: bool) {
        self.command(Command::SetActive(active));
    }

    /// Forget every stanza waiting for an ack or for a ready stream. The
    /// count of what was sent is kept.
    pub fn clear_unacked(&self) {
        self.command(Command::ClearUnacked);
    }

    /// The next event, or `None`.
    ///
    /// This is where the work happens: what the browser left in the mailbox
    /// is fed to the session here, on the host's own stack, and the events
    /// it produces are queued before the first of them is returned.
    pub fn next_event(&self) -> Option<Event> {
        self.service();
        self.inner.borrow_mut().session.next_event()
    }

    /// A snapshot for diagnostics, the UI and tests.
    pub fn status(&self) -> Status {
        self.inner.borrow().session.status(Instant::now())
    }

    /// The host's word to the session, its orders carried out, the host
    /// woken if anything was queued for it.
    fn command(&self, cmd: Command) -> bool {
        self.command_with(cmd, |_| ()).0
    }

    /// [`Runner::command`], with `first` read off the session in the same
    /// borrow, just before the command is fed.
    fn command_with<R>(&self, cmd: Command, first: impl FnOnce(&Session) -> R) -> (bool, R) {
        let (did, woke, r) = {
            let mut g = self.inner.borrow_mut();
            let r = first(&g.session);
            let before = g.session.events_queued();
            let did = self.feed(&mut g, Instant::now(), Input::Command(cmd));
            (did, g.session.events_queued() > before, r)
        };
        if woke {
            (self.notify)();
        }
        (did, r)
    }

    /// Apply whatever the browser left in the mailbox, on the host's stack.
    ///
    /// Taken in batches rather than one at a time, and the borrow released
    /// before any of it is applied: applying can call into the browser, which
    /// can post again, and the mailbox must not be borrowed when it does.
    fn service(&self) {
        loop {
            let batch = {
                let mut m = self.mail.borrow_mut();
                if m.is_empty() {
                    return;
                }
                std::mem::take(&mut *m)
            };
            for wake in batch {
                let mut g = self.inner.borrow_mut();
                let now = Instant::now();
                match wake {
                    Wake::Opened(socket) => {
                        if is_live(&g, socket) {
                            g.opened = true;
                            let encrypted = g.encrypted;
                            // The wall clock first, as the threaded shell
                            // gives it: a FAST token's expiry is read
                            // against it.
                            self.feed(&mut g, now, Input::Tick { wall: SystemTime::now() });
                            self.feed(&mut g, now, Input::Opened { encrypted, framing: Framing::Framed });
                        }
                    }
                    Wake::Bytes(socket, bytes) => {
                        if is_live(&g, socket) {
                            self.feed(&mut g, now, Input::Bytes(&bytes));
                        }
                    }
                    Wake::Closed(socket, reason) => {
                        if is_live(&g, socket) {
                            if !g.opened {
                                let url = g.url.clone();
                                if let Discovery::Known { choice, .. } = &mut g.discovery {
                                    choice.failed(&url);
                                }
                            }
                            self.feed(&mut g, now, Input::Closed { reason, condition: None });
                        }
                    }
                    Wake::Timer => {
                        let late = matches!(&g.discovery, Discovery::Asking { since, .. }
                            if now.saturating_duration_since(*since) >= crate::hostmeta::FETCH_TIMEOUT);
                        if late {
                            let line = format!(
                                "XEP-0156: no host-meta within {}s: the conventional URL",
                                crate::hostmeta::FETCH_TIMEOUT.as_secs()
                            );
                            self.discovered(&mut g, now, None, line);
                        }
                        self.feed(&mut g, now, Input::Tick { wall: SystemTime::now() });
                    }
                    Wake::Fetched(handle, result) => {
                        let Discovery::Asking { domain, fetch, .. } = &g.discovery else { continue };
                        if !fetch.is(handle) {
                            continue;
                        }
                        let domain = domain.clone();
                        let url = match &result {
                            Ok(body) => crate::hostmeta::websocket_from_xrd(&String::from_utf8_lossy(body)),
                            Err(_) => None,
                        };
                        let line = match (&url, &result) {
                            (Some(u), _) => format!("XEP-0156: {domain}'s host-meta names {u}"),
                            (None, Ok(_)) => format!("XEP-0156: {domain}'s host-meta names no wss:// endpoint"),
                            (None, Err(status)) => format!("XEP-0156: no host-meta from {domain} (status {status})"),
                        };
                        self.discovered(&mut g, now, url, line);
                    }
                }
            }
        }
    }

    /// The host-meta answer, or its absence in time: remembered for the
    /// runner, and the dial that waited for it opened.
    fn discovered(&self, g: &mut Inner, now: Instant, url: Option<String>, line: String) {
        let Discovery::Asking { domain, dial, .. } = &g.discovery else { return };
        let (domain, dial) = (domain.clone(), *dial);
        g.session.log("verbose", line);
        let choice = crate::hostmeta::WebSocketChoice::new(url, format!("wss://{domain}/xmpp-websocket"));
        let url = choice.url().to_owned();
        // Drops the fetch (aborting one still out) and its deadline.
        g.discovery = Discovery::Known { domain, choice };
        if dial {
            self.open(g, now, url);
            // What the open asked of the session.
            self.pump(g, now);
        }
    }

    /// One input into the session, and its orders carried out.
    fn feed(&self, g: &mut Inner, now: Instant, input: Input<'_>) -> bool {
        let did = g.session.handle(now, input);
        // Every pass says its soonest deadline anew; one that says none has
        // none.
        g.timer = None;
        self.pump(g, now);
        did
    }

    /// Carry out the session's orders: sockets, frames, the timer.
    fn pump(&self, g: &mut Inner, now: Instant) {
        // The callbacks carry a pointer to this `Runner`. It is stable: the
        // host owns it in a `Box` (the C ABI boxes it at `axs_open`) and every
        // caller reaches it through that one pointer.
        let me = self as *const Self as *mut c_void;
        while let Some(out) = g.session.next() {
            match out {
                Output::Dial(endpoint) => {
                    // Dropping the old socket closes and deletes it.
                    g.socket = None;
                    if let Discovery::Asking { dial, .. } = &mut g.discovery {
                        *dial = false;
                    }
                    let Some(cfg) = g.session.config() else { continue };
                    let domain = cfg.domain.clone();
                    let conventional = url_for(cfg, &endpoint);
                    let srv = matches!(endpoint, Endpoint::Srv);
                    let url = match &mut g.discovery {
                        // Nothing named: the domain's host-meta, asked once.
                        Discovery::Known { domain: d, choice } if srv && *d == domain => choice.url().to_owned(),
                        Discovery::Asking { domain: d, dial, .. } if srv && *d == domain => {
                            // The answer opens the socket when it comes.
                            *dial = true;
                            continue;
                        }
                        _ if srv => {
                            let at = format!("https://{domain}{}", crate::hostmeta::PATH);
                            match sys::Fetch::get(&at, me) {
                                Ok(fetch) => {
                                    g.session.log("verbose", format!("XEP-0156: asking {at}"));
                                    let ms = crate::hostmeta::FETCH_TIMEOUT.as_secs_f64() * 1000.0;
                                    let deadline = sys::Timer::after(ms, me);
                                    g.discovery = Discovery::Asking { domain, fetch, dial: true, since: now, _deadline: deadline };
                                    continue;
                                }
                                Err(_) => conventional,
                            }
                        }
                        _ => conventional,
                    };
                    self.open(g, now, url);
                }
                Output::Write(frame) => {
                    // One element per frame (RFC 7395 §3.4): the session
                    // hands them over one at a time.
                    if let Some(socket) = &g.socket {
                        if let Err(e) = socket.send_text(&frame) {
                            // Behind whatever the browser has posted already,
                            // in the order it happened.
                            self.mail.borrow_mut().push(Wake::Closed(socket.handle(), e.to_string()));
                        }
                    }
                }
                Output::UpgradeTls => {
                    // The browser did TLS before we saw a byte, or will not
                    // do it at all: a `ws://` server that insists on STARTTLS
                    // is one this shell cannot talk to.
                    let reason = "the server asked to renegotiate the transport, which a browser WebSocket cannot do".to_owned();
                    g.session.handle(now, Input::Closed { reason, condition: None });
                }
                Output::Shutdown { .. } => {
                    // Polite or not, the footer (if any) has been sent: the
                    // close handshake is the browser's.
                    g.socket = None;
                    // A dial abandoned while its host-meta was out: the
                    // answer is still worth keeping, the socket is not.
                    if let Discovery::Asking { dial, .. } = &mut g.discovery {
                        *dial = false;
                    }
                }
                Output::Sleep(d) => {
                    g.timer = Some(sys::Timer::after(d.as_secs_f64() * 1000.0, me));
                }
            }
        }
    }

    /// Open the socket of a dial.
    fn open(&self, g: &mut Inner, now: Instant, url: String) {
        let me = self as *const Self as *mut c_void;
        g.encrypted = url.starts_with("wss://");
        g.opened = false;
        g.url = url.clone();
        g.session.log("verbose", format!("websocket {url}"));
        match sys::Socket::open(&url) {
            Ok(socket) => {
                socket.on_events(me);
                g.socket = Some(socket);
            }
            Err(e) => {
                let reason = Error::Io(e.to_string()).to_string();
                g.session.handle(now, Input::Closed { reason, condition: None });
            }
        }
    }

    /// Post from a callback: one push, then wake the host.
    fn post(&self, wake: Wake) {
        self.mail.borrow_mut().push(wake);
        (self.notify)();
    }
}

/// The URL for an endpoint. A page cannot open a TCP socket, so a host and
/// a port are not something to refuse -- they are a domain that has to be
/// turned into a URL. Three ways to do that, of which this is the third:
///
///   1. the host sets `Endpoint::WebSocket` outright, which is what a
///      per-account setting does;
///   2. XEP-0156, `https://<domain>/.well-known/host-meta`, which is how
///      Converse finds it: asked once per runner for `Endpoint::Srv` (see
///      `pump`), through the page's XMLHttpRequest, so the server must
///      allow the page's origin (XEP-0156 says it should, with CORS); a
///      host and port named by hand are taken at their word;
///   3. this: the conventional path, which is Prosody's default and the one
///      every reverse-proxy example uses, when the document is not there.
///
/// A convention rather than a guess at a value: if it is wrong the
/// connection fails and says which URL it tried, instead of quietly doing
/// something else. The port is deliberately dropped -- 5222 is the C2S port
/// and means nothing over HTTP. Nothing named at all is the same convention
/// on the domain: a page cannot look SRV records up any more than it can
/// open a socket, so this is where the lookup would have started anyway.
fn url_for(cfg: &Config, endpoint: &Endpoint) -> String {
    match endpoint {
        Endpoint::WebSocket { url } => url.clone(),
        Endpoint::StartTls { host, .. } | Endpoint::DirectTls { host, .. } => format!("wss://{host}/xmpp-websocket"),
        Endpoint::Srv => format!("wss://{}/xmpp-websocket", cfg.domain),
    }
}

/// Whether an event is for the connection we are actually running.
///
/// The browser delivers `close` (and sometimes a last `message`) for a socket
/// that was abandoned reconnects ago. Without this check those bytes would be
/// fed to the *current* session, which is a corrupt-input bug that would only
/// ever appear on a flaky network.
fn is_live(g: &Inner, socket: i32) -> bool {
    g.socket.as_ref().is_some_and(|s| s.is(socket))
}

// ---------------------------------------------------------------------------
// What the browser calls
//
// Every one of these runs with the C stack unwound. They do the least possible
// and hand the rest to `service()` on the host's thread; see the module notes.

/// Recover the runner a callback was registered with.
///
/// # Safety
///
/// `ud` is the pointer passed to `on_events`/`Timer::after`, which is the
/// address of a `Runner` the host owns for longer than the socket.
unsafe fn runner<'a>(ud: *mut c_void) -> Option<&'a Runner> {
    if ud.is_null() {
        return None;
    }
    // SAFETY: per the contract above.
    Some(unsafe { &*(ud as *const Runner) })
}

fn on_open(ud: *mut c_void, socket: i32) {
    // SAFETY: registered with the address of a live `Runner`.
    if let Some(me) = unsafe { runner(ud) } {
        me.post(Wake::Opened(socket));
    }
}

fn on_message(ud: *mut c_void, socket: i32, bytes: &[u8]) {
    // SAFETY: registered with the address of a live `Runner`.
    if let Some(me) = unsafe { runner(ud) } {
        me.post(Wake::Bytes(socket, bytes.to_vec()));
    }
}

fn on_closed(ud: *mut c_void, socket: i32, reason: String) {
    // SAFETY: registered with the address of a live `Runner`.
    if let Some(me) = unsafe { runner(ud) } {
        me.post(Wake::Closed(socket, reason));
    }
}

fn on_fetched(ud: *mut c_void, handle: i32, result: Result<Vec<u8>, i32>) {
    // SAFETY: registered with the address of a live `Runner`.
    if let Some(me) = unsafe { runner(ud) } {
        me.post(Wake::Fetched(handle, result));
    }
}

fn on_timer(ud: *mut c_void) {
    // SAFETY: registered with the address of a live `Runner`.
    if let Some(me) = unsafe { runner(ud) } {
        me.post(Wake::Timer);
    }
}
