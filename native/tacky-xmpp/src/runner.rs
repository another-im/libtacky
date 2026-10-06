//! Session management for one account, across connections: the threaded
//! shell around [`Session`].
//!
//! [`Session`] holds the whole policy sans-io (XMPPCUT.md §5); this module is
//! what gives it sockets and a clock: a thread per dial that owns the
//! [`Transport`] and the `Wakeup`, feeds the session under a mutex and
//! sleeps for the soonest deadline or until it is woken, and a timer thread
//! for the waits with no connection under them -- and for those a
//! connection's thread misses while it is stuck in a blocking read or
//! write. Everything the previous connection type, Tacky's `conn` in Tcl,
//! used to do -- the state machine, the connect watchdog, the reconnect
//! schedule, the pre-ready buffer, the bound-JID check, XEP-0198 -- lives in
//! the session, so a host is left with mapping events onto callbacks.
//!
//! # Contract with the host
//!
//! - [`Runner::configure`] stores where and how to connect and the retry
//!   policy; [`Runner::connect`] dials with that. Changing a password or a
//!   resource is `configure` again followed by `connect`.
//! - Events are pulled, never pushed. The transport thread appends to a queue
//!   and calls the `notify` closure the host supplied; the closure must do
//!   nothing but nudge the host's event loop. The host drains
//!   [`Runner::next_event`] on its own thread. Once the runner is dropped the
//!   closure is never called again: `drop` waits for a call in flight and
//!   shuts the gate every call goes through, so a host may free whatever the
//!   closure points at as soon as `drop` returns. The transport thread itself
//!   is not joined -- it may be inside a connect that takes seconds to fail
//!   -- and finishes on its own, touching nothing.
//! - [`Event::State`] reports every change of the unified state:
//!   `disconnected`, `connecting`, `authenticating`, `binding`, `connected`,
//!   `waiting` (a reconnect is scheduled), `suspended`, `offline`.
//! - Every inbound [`Event::Stanza`] carries the stream's `h`. The host calls
//!   [`Runner::handled`] with it once it has written what the stanza caused,
//!   and [`Runner::durable`] once those writes are on disk (a commit with
//!   a real `fsync` behind it; in the browser, a sync to IndexedDB that
//!   returned). Only `durable` moves the count an `<a/>` may carry: it
//!   releases everything handled so far, and the `<a/>` follows at once
//!   (§4.1, LOCALSTORE.md §4). Nothing here sees the store; the host owns it
//!   and says when it is safe.
//! - [`Runner::send`] never fails while the runner exists: before the stream
//!   is ready, and between connections, stanzas wait and go out on `Ready`.
//!   With stream management a stanza the connection died under is replayed
//!   on the resume, or confirmed by the server's count.
//! - A host that is about to be frozen (a phone going to the background)
//!   calls [`Runner::suspend`]: the socket goes without a footer, the server
//!   hibernates the XEP-0198 session, and the next [`Runner::connect`]
//!   resumes it. [`Runner::network_changed`] probes or re-dials a connection
//!   the network may have killed silently, and [`Runner::set_active`] speaks
//!   XEP-0352 for the host when the server offers it. The session also
//!   watches its own `<r/>`: one the server has not answered within
//!   [`Config::ack_timeout`] ends the connection as a transport failure
//!   (XEP-0198 §6), so a socket the network dropped without a FIN -- a NAT
//!   table entry expiring, a phone's radio -- is noticed and the stanza
//!   behind the `<r/>` is replayed on the resume rather than left
//!   unconfirmed until the kernel gives up on the socket.
//! - The link is kept honest on its own (LIVENESS.md §2-§3): after
//!   [`Config::ping_interval`] with nothing read, an `<r/>` goes out as a
//!   probe under [`Config::probe_grace`]; a wall clock that jumps ahead of
//!   the monotonic one (the process slept) is treated as
//!   `network_changed`; a probe that goes unanswered ends the connection
//!   and the redial follows *at once*, `connecting` said before it, with
//!   no backoff; and a redial that carries a resume id gets
//!   [`Config::resume_timeout`] from the moment `<resume/>` goes out (the
//!   socket, TLS and SASL before it are the connect timeout's) to reach
//!   `<resumed/>`/`<failed/>`, after which the id is dropped and the next
//!   dial, again at once, binds afresh. The backoff schedule applies to
//!   failures after that.
//! - The host says whether there is a network at all ([`Runner::set_online`],
//!   LIVENESS.md §9): told there is none, a session that would be `waiting`
//!   or dialling is `offline` instead -- the resume id and the queues held,
//!   no [`Event::ConnError`], the attempt count untouched -- and it dials
//!   the moment the host says the network is back, on `network_changed`,
//!   or on its own every [`OFFLINE_RETRY`]. A dial that fails within
//!   [`FAST_FAILURE`] of starting waits at most [`FAST_FAILURE_WAIT`]: an
//!   instant failure is the network not being there yet. The probe grace
//!   grows with the link's measured round trip, up to [`PROBE_GRACE_MAX`].
//! - Transport failures are retried when `auto_reconnect` is on, after
//!   [`Event::ConnError`] and a `waiting` state; authentication and binding
//!   failures are never retried and arrive as [`Event::AuthError`]. A
//!   `<stream:error/>` is a transport failure that carries its condition
//!   on the event, so a host can stop retrying into `policy-violation` or
//!   `system-shutdown`; a `<conflict/>` stream error is the server saying
//!   another session won the resource, and is an [`Event::AuthError`] with
//!   that condition, never retried -- the host picks another resource.
//! - A held resume id is given up only when the server refuses it
//!   (`<failed/>`) or the host closes. A redial that connects and then dies
//!   before `<resumed/>` -- a load balancer closing early, a TLS failure,
//!   the connect watchdog -- keeps it for the next attempt: the server still
//!   holds the session, and forgetting the id would turn what it queued
//!   into a MAM catch-up at best.
//! - An `h` the server reports above what was sent -- on `<a/>`,
//!   `<resumed/>` or `<failed/>` -- is the stream error XEP-0198 §4 says it
//!   is (`undefined-condition` with `handled-count-too-high`), never
//!   believed: nothing is confirmed by it, and the session is bound afresh
//!   next time. "What was sent" is every stanza the session put on a
//!   stream, resends after a resume included.
//! - A panic on the transport thread is caught there and reported as a
//!   transport failure ("transport thread panicked: ..."), so the retry
//!   policy runs; it never leaves the session frozen at `connected`.
//! - After [`Runner::close`] one `State("disconnected")` is delivered and
//!   nothing else for that connection. The stream is closed politely in the
//!   background: the footer goes out, the server gets [`CLOSE_GRACE`] to
//!   answer it, and the socket is shut down.
//!
//! # Why threads and `poll(2)` rather than an async runtime
//!
//! The host has an event loop and wants to be woken, not driven. A thread per
//! connection blocking in `poll(2)` on the socket and one wakeup
//! gives sends and released acks zero latency without spinning; the one
//! timer thread sleeps on a condition variable for the waits that have no
//! socket to wait on. None of it needs a runtime inside a static library
//! that is also linked into a Qt process. The wakeup and the wait are the
//! one platform-specific piece and live in `wakeup.rs`: an eventfd and
//! `poll` on Unix, a loopback socket pair and `WSAPoll` on Windows. The
//! browser host never uses this: `browser` is its shell.

use std::net::TcpStream;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant, SystemTime};

use minidom::Element;

use crate::error::Error;
use crate::session::{Command, Input, Output, Session};
use crate::transport::Transport;
use crate::wakeup::{self, Wakeup};

// The vocabulary a host speaks, shared with the browser shell: what to
// connect to, what comes back, and what the session looks like right now.
pub use crate::api::{Config, Endpoint, Event, STATES, Status};
// The policy's constants, which are the session's; here for the hosts and
// tests that learnt them under this name.
pub use crate::session::{FAST_FAILURE, FAST_FAILURE_WAIT, MAX_UNACKED, OFFLINE_RETRY, PROBE_GRACE, PROBE_GRACE_MAX};

/// How long a polite close waits for the server's footer.
pub const CLOSE_GRACE: Duration = Duration::from_secs(2);

/// How far past the session's deadline the timer thread ticks it while a
/// thread serves the connection: that thread is the one expected to, and
/// the timer only steps in for one that is stuck in a read or write.
const SERVING_SLACK: Duration = Duration::from_millis(250);

/// What the runner leaves for its transport thread, in order.
enum Op {
    /// One element for the wire.
    Frame(Vec<u8>),
    /// Wrap the socket in TLS (STARTTLS).
    Upgrade,
    /// The connection is over; write what precedes this, then close.
    Close { polite: bool },
}

/// The live connection, as the runner sees it.
struct Link {
    /// Which dial this is; a thread whose generation is stale touches
    /// nothing and delivers nothing.
    generation: u64,
    wake: Arc<Wakeup>,
    /// The thread's inbox: taken whole on each of its passes.
    ops: Arc<Mutex<Vec<Op>>>,
    /// The socket, once dialled, so a blocked read can be cut short from
    /// another thread.
    tcp: Option<TcpStream>,
    /// The thread is past its dial and waiting on the socket: it is the one
    /// that honours the deadline, the timer thread only backing it up.
    serving: bool,
}

struct Shared {
    session: Session,
    link: Option<Link>,
    next_gen: u64,
    /// When the session wants its next tick.
    deadline: Option<Instant>,
    /// A timer thread is alive and will look at `deadline`.
    timer: bool,
    /// When that thread, asleep, wakes next on its own.
    timer_at: Option<Instant>,
    /// The runner is gone: nothing dials, nothing is delivered.
    dropped: bool,
}

struct Core {
    shared: Mutex<Shared>,
    /// Signalled when `deadline` moves or a serving thread takes over, so
    /// the timer thread re-reads its orders.
    cv: Condvar,
    host_notify: Arc<dyn Fn() + Send + Sync>,
    /// The gate every call of `host_notify` goes through, holding whether
    /// the [`Runner`] has been dropped. The C host behind the closure frees
    /// its user data right after `axs_destroy`; a notify that ran after
    /// that would run on freed memory. So the closure is only ever called
    /// with this lock held and the flag clear, and `Runner::drop` sets the
    /// flag under the same lock -- which also waits for a call in flight.
    /// Never taken while `shared` is held: the notify must not run under
    /// the runner's own lock, so a host that polls from inside it cannot
    /// deadlock.
    gate: Mutex<bool>,
}

/// One account's session, across reconnects.
pub struct Runner {
    core: Arc<Core>,
}

impl core::fmt::Debug for Runner {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Runner").field("status", &self.status()).finish_non_exhaustive()
    }
}

fn lock(m: &Mutex<Shared>) -> MutexGuard<'_, Shared> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

impl Runner {
    /// A runner with nothing configured and nothing connected.
    ///
    /// `notify` is called from the transport thread whenever an event is
    /// queued; see the module docs for what it may do.
    pub fn new(notify: Arc<dyn Fn() + Send + Sync>) -> Self {
        Self {
            core: Arc::new(Core {
                shared: Mutex::new(Shared {
                    session: Session::new(Instant::now()),
                    link: None,
                    next_gen: 1,
                    deadline: None,
                    timer: false,
                    timer_at: None,
                    dropped: false,
                }),
                cv: Condvar::new(),
                host_notify: notify,
                gate: Mutex::new(false),
            }),
        }
    }

    /// Store the dial config and retry policy. Takes effect at the next
    /// [`Runner::connect`]; a live connection is left alone.
    pub fn configure(&self, cfg: Config) {
        lock(&self.core.shared).session.configure(cfg);
    }

    /// The stored config.
    pub fn config(&self) -> Option<Config> {
        lock(&self.core.shared).session.config().cloned()
    }

    /// Dial with the stored config. Any connection already attached is
    /// abandoned first -- the host asked to start over -- and a pending
    /// reconnect is cancelled. Resumes the previous session when a resume id
    /// is held and the mode is [`crate::stream::Mode::Client`].
    ///
    /// # Errors
    ///
    /// Nothing configured. A dial whose thread cannot start is reported as
    /// a transport failure through the events, like any other.
    pub fn connect(&self) -> Result<(), Error> {
        if lock(&self.core.shared).session.config().is_none() {
            return Err(Error::Negotiation("not configured".into()));
        }
        self.command(Command::Connect);
        Ok(())
    }

    /// Queue a stanza. It goes out once the stream is ready, on this
    /// connection or the next; with SM active it is tracked until the server
    /// acknowledges it.
    pub fn send(&self, stanza: Element) {
        self.command(Command::Send(stanza));
    }

    /// The host has written everything stanza `h` caused. Recorded, not
    /// acked: the `<a/>` waits for [`Runner::durable`].
    pub fn handled(&self, h: u32) {
        self.command(Command::Handled(h));
    }

    /// Everything the host has handled is on disk: release it. The count
    /// an `<a/>` may carry moves to the highest `h` handled so far, and an
    /// `<a/>` goes out at once if the server asked for one or the last one
    /// answered short. Between connections it still counts: a later resume
    /// claims it (LOCALSTORE.md §4).
    pub fn durable(&self) {
        self.command(Command::Durable);
    }

    /// Close politely and stop retrying. The resume id is dropped -- a closed
    /// stream cannot be resumed -- but unacknowledged and pending stanzas are
    /// kept for the next fresh session. One `State("disconnected")` is
    /// delivered and nothing more for this connection.
    pub fn close(&self) {
        self.command(Command::Close);
    }

    /// Drop the connection *without* a stream footer and stop retrying, so
    /// the server keeps the XEP-0198 session alive and delivers to it again
    /// once [`Runner::connect`] resumes it. This is what a phone does when the
    /// OS is about to freeze the process: a polite [`Runner::close`] would end
    /// the session and everything that arrives in between would have to come
    /// back through MAM; a socket that is merely gone is a session the server
    /// hibernates (and, with XEP-0357, pushes for).
    ///
    /// The resume id, the unacknowledged queue and the pending queue are all
    /// kept; a scheduled reconnect is cancelled. One `State("suspended")` is
    /// delivered, and events already queued stay queued. Returns whether there
    /// was anything to suspend: a runner that is disconnected or already
    /// suspended is left alone and reports `false`.
    pub fn suspend(&self) -> bool {
        self.command(Command::Suspend)
    }

    /// The host's network changed: an interface came or went, the address
    /// moved. A connection that looks fine may be dead without a byte to say
    /// so, and a reconnect that is waiting out its backoff can go now.
    ///
    /// - `waiting`, or a dial in progress: the wait is cut short and a new
    ///   dial starts at once, with the backoff reset -- unless the dial in
    ///   progress began less than [`Config::resume_timeout`] ago, which is
    ///   left to finish (a phone waking up says so three times over).
    /// - `connected` with stream management: an `<r/>` goes out and, unless
    ///   the server answers within [`Config::probe_grace`], the connection
    ///   is treated as lost and redialled at once (a resume, in the normal
    ///   case). A live socket costs one round trip and nothing else.
    /// - `connected` without stream management: nothing can be probed, so the
    ///   connection is re-dialled.
    /// - `disconnected` or `suspended`: nothing; the host said stop.
    ///
    /// Returns whether anything was done.
    pub fn network_changed(&self) -> bool {
        self.command(Command::NetworkChanged)
    }

    /// The host says whether there is a network (LIVENESS.md §9). Told
    /// there is none: a scheduled reconnect or a dial under way is
    /// abandoned for `offline`, with the resume id and the queues held, no
    /// [`Event::ConnError`] and the attempt count untouched; a connected
    /// session is probed as on `network_changed`, and ends up `offline`
    /// rather than `waiting` if the probe goes unanswered. Told the network
    /// is back: an `offline` or `waiting` session dials at once (attempt 0),
    /// a connected one that was told "none" before is probed, a young dial
    /// is left to finish. `disconnected` and `suspended` only remember the
    /// word for the next connect. An `offline` session also dials on its
    /// own every [`OFFLINE_RETRY`], since a host can be wrong about its
    /// network; such a dial's failure is not an attempt either.
    ///
    /// Returns whether anything was done beyond remembering the word.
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
        lock(&self.core.shared).session.console_backlog()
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

    /// Whether the user is looking (XEP-0352 Client State Indication). Sent to
    /// the server when the stream offers `urn:xmpp:csi:0`, on this connection
    /// and again on every later one, so the server can hold presence and
    /// other chatter for an inactive client. Idempotent; the default is
    /// active. Silently a no-op on a server without the feature.
    pub fn set_active(&self, active: bool) {
        self.command(Command::SetActive(active));
    }

    /// Forget every stanza waiting for an ack or for a ready stream. The
    /// count of what was sent is kept: the server's next `h` is still
    /// measured against it.
    pub fn clear_unacked(&self) {
        self.command(Command::ClearUnacked);
    }

    /// The oldest undelivered event, if any.
    pub fn next_event(&self) -> Option<Event> {
        lock(&self.core.shared).session.next_event()
    }

    /// A snapshot.
    pub fn status(&self) -> Status {
        lock(&self.core.shared).session.status(Instant::now())
    }

    /// The host's word to the session, its orders carried out, the host
    /// woken if anything was queued for it.
    fn command(&self, cmd: Command) -> bool {
        self.command_with(cmd, |_| ()).0
    }

    /// [`Runner::command`], with `first` read off the session under the same
    /// lock, just before the command is fed.
    fn command_with<R>(&self, cmd: Command, first: impl FnOnce(&Session) -> R) -> (bool, R) {
        let (did, woke, r) = {
            let mut g = lock(&self.core.shared);
            let r = first(&g.session);
            let before = g.session.events_queued();
            let did = feed(&self.core, &mut g, Instant::now(), None, Input::Command(cmd));
            (did, g.session.events_queued() > before, r)
        };
        if woke {
            self.core.notify();
        }
        (did, r)
    }
}

impl Drop for Runner {
    fn drop(&mut self) {
        {
            let mut g = lock(&self.core.shared);
            g.dropped = true;
            g.deadline = None;
            if let Some(link) = g.link.take() {
                cut(&link, false);
            }
            self.core.cv.notify_all();
        }
        // Shut the gate. Taking the lock waits for a notify that is running
        // right now to return; setting the flag stops every later one. From
        // here the host's closure is never called again, whatever the
        // transport thread or the timer thread still do.
        *self.core.gate.lock().unwrap_or_else(|e| e.into_inner()) = true;
    }
}

impl Core {
    /// Call the host's notify, unless the runner has been dropped. See
    /// [`Core::gate`]; never called with `shared` held.
    fn notify(&self) {
        let g = self.gate.lock().unwrap_or_else(|e| e.into_inner());
        if !*g {
            (self.host_notify)();
        }
    }

    /// Whether `generation` is still the connection the session is on.
    fn current(g: &Shared, generation: u64) -> bool {
        g.link.as_ref().is_some_and(|l| l.generation == generation)
    }
}

/// Tell a thread its connection is over, from outside it: the order goes
/// in its inbox, and a socket cut short is one a blocked read returns from.
fn cut(link: &Link, polite: bool) {
    link.ops.lock().unwrap_or_else(|e| e.into_inner()).push(Op::Close { polite });
    if !polite {
        if let Some(tcp) = &link.tcp {
            let _ = tcp.shutdown(std::net::Shutdown::Both);
        }
    }
    link.wake.signal();
}

/// One input into the session, and its orders carried out. `me` is the
/// generation of the calling transport thread, if that is who calls: a
/// shutdown of its own connection is then left for it to finish (it writes
/// what precedes the close first), where any other thread cuts the socket.
/// Returns what the session answered.
fn feed(core: &Arc<Core>, g: &mut Shared, now: Instant, me: Option<u64>, input: Input<'_>) -> bool {
    let did = g.session.handle(now, input);
    // Every pass says its soonest deadline anew; one that says none has
    // none, and a stale one would have the timer tick for ever.
    g.deadline = None;
    pump(core, g, now, me);
    did
}

fn pump(core: &Arc<Core>, g: &mut Shared, now: Instant, me: Option<u64>) {
    while let Some(out) = g.session.next() {
        match out {
            Output::Dial(endpoint) => {
                if let Some(link) = g.link.take() {
                    cut(&link, false);
                }
                if !g.dropped {
                    start_dial(core, g, now, endpoint);
                }
            }
            Output::Write(frame) => {
                if let Some(link) = &g.link {
                    link.ops.lock().unwrap_or_else(|e| e.into_inner()).push(Op::Frame(frame));
                    link.wake.signal();
                }
            }
            Output::UpgradeTls => {
                if let Some(link) = &g.link {
                    link.ops.lock().unwrap_or_else(|e| e.into_inner()).push(Op::Upgrade);
                    link.wake.signal();
                }
            }
            Output::Shutdown { polite } => {
                if let Some(link) = g.link.take() {
                    if me == Some(link.generation) {
                        // My own: the frames before it get their try at the
                        // wire, then I close.
                        link.ops.lock().unwrap_or_else(|e| e.into_inner()).push(Op::Close { polite });
                    } else {
                        cut(&link, polite);
                    }
                }
            }
            Output::Sleep(d) => {
                g.deadline = Some(now + d);
                arm(core, g, now, me);
            }
        }
    }
}

/// See that someone waits for `deadline`: the serving thread when there is
/// one (woken to re-read it, unless it is the caller and about to), and
/// the timer thread in any case, started if need be -- behind a serving
/// thread it is the backstop for one stuck in a read or write.
fn arm(core: &Arc<Core>, g: &mut Shared, now: Instant, me: Option<u64>) {
    if g.dropped {
        return;
    }
    let serving = g.link.as_ref().filter(|l| l.serving);
    if let Some(link) = serving {
        if me != Some(link.generation) {
            link.wake.signal();
        }
    }
    if g.timer {
        // Behind a serving thread the deadline moves on every pass it
        // makes; the timer is woken only when it would otherwise wake too
        // late, not once per read.
        let late = match (serving, g.timer_at, g.deadline) {
            (Some(_), Some(at), Some(d)) => d + SERVING_SLACK < at,
            _ => true,
        };
        if late {
            core.cv.notify_all();
        }
        return;
    }
    let core2 = core.clone();
    match thread::Builder::new().name("axs-timer".into()).spawn(move || timer(core2)) {
        Ok(_) => g.timer = true,
        Err(e) => {
            // Reported to the session, which knows what a wait with no
            // timer means; its orders are the caller's loop to carry out.
            g.session.handle(now, Input::NoTimer(e.to_string()));
        }
    }
}

/// The timer thread: sleeps until the deadline, ticks the session, and
/// leaves once there is nothing to wait for.
///
/// It stays while a thread serves the connection. That thread ticks the
/// session itself when it wakes from `poll`, but a TLS or WebSocket read
/// blocks until a whole record or message is in, a TLS handshake runs
/// inside the first write, and a write blocks while the peer reads
/// nothing: a peer that accepts the connection and then goes silent, or a
/// path that dies halfway through a record, held the thread there with no
/// deadline evaluated -- no connect watchdog, no ack timeout, no keepalive
/// (LIVENESS.md §2-§3). So the deadline is watched here too, [`SERVING_SLACK`]
/// late so that a serving thread that is merely about to tick does it
/// alone; a tick from here that ends the connection cuts the socket, which
/// is what returns the blocked read or write. A tick moves the deadline on,
/// so this never spins; and it waits on the condition variable, never
/// holding `shared` across anything that blocks.
fn timer(core: Arc<Core>) {
    let mut g = lock(&core.shared);
    loop {
        if g.dropped {
            break;
        }
        let Some(mut deadline) = g.deadline else { break };
        if g.link.as_ref().is_some_and(|l| l.serving) {
            deadline += SERVING_SLACK;
        }
        let now = Instant::now();
        if now < deadline {
            g.timer_at = Some(deadline);
            let (mut g2, _) = core.cv.wait_timeout(g, deadline - now).unwrap_or_else(|e| e.into_inner());
            g2.timer_at = None;
            g = g2;
            continue;
        }
        let before = g.session.events_queued();
        feed(&core, &mut g, now, None, Input::Tick { wall: SystemTime::now() });
        if g.session.events_queued() > before {
            drop(g);
            core.notify();
            g = lock(&core.shared);
        }
    }
    g.timer = false;
}

/// Start the transport thread for one dial. A thread that cannot start, or
/// a wakeup that cannot be made, is a transport failure the session hears
/// of at once, like a refused port.
fn start_dial(core: &Arc<Core>, g: &mut Shared, now: Instant, endpoint: Endpoint) {
    let Some(cfg) = g.session.config().cloned() else { return };
    let wake = match Wakeup::new() {
        Ok(w) => Arc::new(w),
        Err(e) => {
            g.session.handle(now, Input::Closed { reason: e.to_string(), condition: None });
            return;
        }
    };
    let generation = g.next_gen;
    g.next_gen += 1;
    let ops = Arc::new(Mutex::new(Vec::new()));
    g.link = Some(Link { generation, wake: wake.clone(), ops: ops.clone(), tcp: None, serving: false });
    let core2 = core.clone();
    let name = format!("axs-{}", cfg.domain);
    let spawned = thread::Builder::new().name(name).spawn(move || {
        let ctx = Ctx { core: core2, generation, wake, ops, cfg, endpoint };
        // A panic below -- a bug in the stream or TLS on remote input, an
        // overflow in a debug build -- used to unwind past the report: the
        // process survived (one thread, `panic = unwind`), and the session
        // sat at `connected` with a socket nobody read, for ever. Caught
        // here and reported as the transport failure it is, so the retry
        // policy runs and the host hears why. A lock the panic held is
        // poisoned and recovered by `lock`.
        if let Err(payload) = catch_unwind(AssertUnwindSafe(|| run(&ctx))) {
            let msg = payload
                .downcast_ref::<&str>()
                .map(|m| (*m).to_owned())
                .or_else(|| payload.downcast_ref::<String>().cloned())
                .unwrap_or_else(|| "non-string panic payload".to_owned());
            ctx.report(Input::Closed { reason: format!("transport thread panicked: {msg}"), condition: None });
        }
    });
    if let Err(e) = spawned {
        g.link = None;
        let reason = Error::Io(format!("spawning transport thread: {e}")).to_string();
        g.session.handle(now, Input::Closed { reason, condition: None });
    }
}

// ---------------------------------------------------------------------------
// The transport thread

struct Ctx {
    core: Arc<Core>,
    generation: u64,
    wake: Arc<Wakeup>,
    ops: Arc<Mutex<Vec<Op>>>,
    cfg: Config,
    endpoint: Endpoint,
}

impl Ctx {
    /// One line of the shell's log, if this connection is still current.
    fn log(&self, level: &'static str, text: String) {
        let delivered = {
            let mut g = lock(&self.core.shared);
            if Core::current(&g, self.generation) {
                g.session.log(level, text);
                true
            } else {
                false
            }
        };
        if delivered {
            self.core.notify();
        }
    }

    /// One input into the session, if this connection is still current.
    fn report(&self, input: Input<'_>) {
        let woke = {
            let mut g = lock(&self.core.shared);
            if !Core::current(&g, self.generation) {
                return;
            }
            let before = g.session.events_queued();
            feed(&self.core, &mut g, Instant::now(), Some(self.generation), input);
            g.session.events_queued() > before
        };
        if woke {
            self.core.notify();
        }
    }

    /// Hand the runner the socket of a dial still in its handshake (a
    /// WebSocket's TLS and HTTP Upgrade run inside `Transport::connect`),
    /// so a watchdog that gives up on it cuts the socket and this thread
    /// returns, rather than sit in a read the peer never answers. A dial
    /// the runner has already moved on from is cut here.
    fn publish(&self, tcp: &TcpStream) {
        let mut g = lock(&self.core.shared);
        match g.link.as_mut().filter(|l| l.generation == self.generation) {
            Some(link) => link.tcp = tcp.try_clone().ok(),
            None => {
                let _ = tcp.shutdown(std::net::Shutdown::Both);
            }
        }
    }

    /// What the runner left for this thread, in order.
    fn take_ops(&self) -> Vec<Op> {
        std::mem::take(&mut *self.ops.lock().unwrap_or_else(|e| e.into_inner()))
    }
}

/// Open the transport for the dial: the endpoint named, or -- for
/// [`Endpoint::Srv`] -- each target the domain's SRV records name, in
/// order, until one answers. The session's connect watchdog covers the whole
/// walk: a domain with several dead targets is reported by it, not waited
/// out one target at a time.
///
/// "Answers" is TLS up, not a TCP connect: an SRV target is secured inside
/// the walk ([`secure`]), so one that takes the connection and then fails
/// TLS -- 443 behind a middlebox that resets ClientHellos, a multiplexer
/// that hands the stream to HTTPS, a 5222 that closes or never says
/// `<proceed/>` -- is stepped over like one that refuses TCP, its error kept
/// for the report should every target fail. Before, the first target to
/// accept TCP ended the walk, its TLS failed later in the session, and the
/// next attempt walked the same order to the same target: the STARTTLS
/// target behind it and the host-meta fallback were never tried (XEP-0368
/// §3, RFC 6120 §3.2.1). A certificate the verifier refuses is not stepped
/// over: it is a verdict on the domain's name, not a fault of one target,
/// and moving on to a target that happens to pass would hide from the user
/// that someone presented a certificate for their server that does not
/// verify. The walk ends there, the report in the account's slot, and the
/// host is asked about it (`CertificateUntrusted`) as before.
///
/// Also says how the endpoint was found (`LinkInfo::endpoint_source`).
fn dial_endpoint(ctx: &Ctx) -> Result<(Transport, &'static str), Error> {
    let cfg = &ctx.cfg;
    let srv = matches!(ctx.endpoint, Endpoint::Srv);
    let candidates = match &ctx.endpoint {
        Endpoint::Srv => {
            let found = match &cfg.srv_lookup {
                Some(lookup) => crate::srv::resolve_with(&cfg.domain, lookup),
                None => crate::srv::resolve(&cfg.domain),
            };
            let list: Vec<String> = found.iter().map(ToString::to_string).collect();
            ctx.log(
                "verbose",
                format!("SRV lookup for {}: {} candidate(s): {}", cfg.domain, found.len(), list.join(", ")),
            );
            if found.is_empty() {
                // Only an SRV set that said "no service here" (RFC 2782's
                // `.` target) leaves nothing to dial; a lookup that merely
                // failed falls back to the domain and gets an error from
                // the dial. RFC 6120 §3.2.1 says to abort on it, so the
                // domain's host-meta is not asked either: a WebSocket its
                // web front names would be a way into a service the domain
                // said it does not offer.
                return Err(Error::Io(format!(
                    "{}: the domain's SRV records say it offers no XMPP service",
                    cfg.domain
                )));
            }
            found
        }
        named => vec![named.clone()],
    };
    let trace = |line: String| ctx.log("verbose", line);
    let dialled = |tcp: &TcpStream| ctx.publish(tcp);
    let mut last = None;
    for endpoint in &candidates {
        let mut t = match Transport::connect_with(endpoint, &cfg.domain, &cfg.tls_trust, &trace, &dialled) {
            Ok(t) => t,
            Err(e) => {
                ctx.log("debug", format!("{endpoint}: {e}"));
                last = Some(e);
                continue;
            }
        };
        // A named endpoint has nothing to fall back to, and its TLS still
        // runs in the session as it always did.
        if srv {
            if let Err(e) = secure(ctx, &mut t) {
                t.shutdown();
                ctx.log("debug", format!("{endpoint}: {}", e.error));
                if e.refused {
                    return Err(e.error);
                }
                last = Some(e.error);
                continue;
            }
        }
        ctx.log("info", format!("connected to {endpoint}"));
        let source = if srv { "srv" } else { "manual" };
        return Ok((t, source));
    }
    let last = last.unwrap_or_else(|| Error::Io(format!("{}: nothing to dial", cfg.domain)));
    // No TCP endpoint answered: the domain may still say
    // where its WebSocket is (XEP-0156), the last way in -- a network that
    // lets only HTTPS out, or a server that is reached through its web
    // front alone.
    if matches!(ctx.endpoint, Endpoint::Srv) {
        match host_meta(&cfg.domain, &cfg.tls_trust, &trace) {
            Ok(url) => {
                ctx.log("info", format!("{}: host-meta names {url}", cfg.domain));
                let endpoint = Endpoint::WebSocket { url };
                match Transport::connect_with(&endpoint, &cfg.domain, &cfg.tls_trust, &trace, &dialled) {
                    Ok(t) => {
                        ctx.log("info", format!("connected to {endpoint}"));
                        return Ok((t, "host-meta"));
                    }
                    Err(e) => ctx.log("debug", format!("{endpoint}: {e}")),
                }
            }
            Err(e) => ctx.log("debug", format!("XEP-0156: {e}")),
        }
    }
    Err(last)
}

/// Bring an SRV target's TLS up inside the walk: the handshake of a direct
/// TLS target, and for a STARTTLS target the plaintext preamble up to
/// `<proceed/>`, the upgrade and the handshake. The session then gets a
/// transport that is TLS already and opens its stream on it as it does on
/// direct TLS -- the header it sends is the restart RFC 6120 §5.4.3.3 asks
/// for after the upgrade, and the post-TLS features offer no `<starttls/>`.
/// The preamble is spoken by a [`Stream`] of its own, so the header (and its
/// `from`), the server's header check, a `<stream:error/>` and a missing
/// `<starttls/>` are judged exactly as the session's stream judges them; it
/// is not in the XML console, which starts with the session's stream.
///
/// Left to the session as before: a component (no STARTTLS in XEP-0114),
/// and `allow_plain`, where a target without `<starttls/>` is not a failure
/// and the stream must see the features itself.
fn secure(ctx: &Ctx, transport: &mut Transport) -> Result<(), crate::transport::HandshakeError> {
    use crate::transport::{CONNECT_TIMEOUT, HandshakeError};
    let cfg = &ctx.cfg;
    if !transport.is_encrypted() && !transport.is_websocket() {
        if cfg.allow_plain || cfg.mode == crate::stream::Mode::Component {
            return Ok(());
        }
        starttls(ctx, transport, CONNECT_TIMEOUT).map_err(|error| HandshakeError { error, refused: false })?;
    }
    transport.finish_handshake(CONNECT_TIMEOUT)
}

/// The STARTTLS preamble on a plain transport, up to `<proceed/>`, and the
/// upgrade (whose handshake [`Transport::finish_handshake`] then runs).
/// Every read and write is bounded by `timeout`, and the whole by the same.
fn starttls(ctx: &Ctx, transport: &mut Transport, timeout: Duration) -> Result<(), Error> {
    use crate::stream::{Event as StreamEvent, Stream};
    let cfg = &ctx.cfg;
    let mut stream = Stream::new(crate::xmlstream::Framing::Open, cfg.domain.clone(), cfg.creds.clone()).with_mode(cfg.mode);
    let bound = |transport: &Transport, t: Option<Duration>| -> Result<(), Error> {
        if let Some(tcp) = transport.tcp() {
            tcp.set_read_timeout(t)?;
            tcp.set_write_timeout(t)?;
        }
        Ok(())
    };
    bound(transport, Some(timeout))?;
    let deadline = Instant::now() + timeout;
    let silent = || Error::Io(format!("STARTTLS: no <proceed/> within {}s", timeout.as_secs()));
    let mut buf = Vec::new();
    loop {
        let mut proceed = false;
        while let Some(ev) = stream.poll()? {
            match ev {
                StreamEvent::UpgradeTls => proceed = true,
                StreamEvent::Closed => return Err(Error::Io("STARTTLS: the server closed the stream".into())),
                // Nothing else is said before TLS.
                _ => {}
            }
        }
        let out = stream.take_output();
        if !out.is_empty() {
            transport.write_all(&out).map_err(|e| if matches!(e, Error::Timeout) { silent() } else { e })?;
        }
        if proceed {
            break;
        }
        if Instant::now() >= deadline {
            return Err(silent());
        }
        buf.clear();
        match transport.read(&mut buf) {
            Ok(0) => return Err(Error::Io("STARTTLS: connection closed by the server".into())),
            Ok(_) => stream.feed(&buf),
            Err(Error::Timeout) => return Err(silent()),
            Err(e) => return Err(e),
        }
    }
    bound(transport, None)?;
    ctx.log("verbose", format!("STARTTLS with {}:{}: proceeding", transport.link().host, transport.link().port));
    transport.upgrade_tls(&cfg.tls_trust)
}

/// XEP-0156: the WebSocket endpoint the domain's host-meta names, from
/// `https://<domain>/` -- or, in this crate's tests, from the loopback
/// server a test has put there for the domain (port 443 on a name it
/// controls is not a test's to have).
fn host_meta(domain: &str, trust: &crate::transport::TlsTrust, trace: &dyn Fn(String)) -> Result<String, Error> {
    #[cfg(test)]
    if let Some((host, port)) = tests::host_meta_at(domain) {
        return crate::transport::discover_websocket_at(&host, port, domain, trust, trace);
    }
    crate::transport::discover_websocket(domain, trust, trace)
}

fn run(ctx: &Ctx) {
    let (mut transport, endpoint_source) = match dial_endpoint(ctx) {
        Ok(t) => t,
        Err(e) => {
            ctx.report(Input::Closed { reason: e.to_string(), condition: None });
            return;
        }
    };
    let framing = if transport.is_websocket() { crate::xmlstream::Framing::Framed } else { crate::xmlstream::Framing::Open };
    // Hand the socket to the runner so it can cut a blocked read short, and
    // take over the waiting from the timer thread. If the runner moved on
    // while we were dialling, that is the end of us.
    {
        let mut g = lock(&ctx.core.shared);
        if !Core::current(&g, ctx.generation) {
            return;
        }
        if let Some(link) = g.link.as_mut() {
            link.tcp = transport.tcp().and_then(|t| t.try_clone().ok());
            link.serving = true;
        }
        ctx.core.cv.notify_all();
    }
    // The wall clock first: the stream reads a FAST token's expiry against
    // it, and the sleep detector starts from it.
    ctx.report(Input::Tick { wall: SystemTime::now() });
    ctx.report(Input::Opened { encrypted: transport.is_encrypted(), framing });
    // Direct TLS from the first byte: a direct-TLS endpoint, or wss://, and
    // not an SRV target the walk upgraded with STARTTLS. The version and
    // cipher follow once the handshake is done (below).
    let direct_tls = transport.direct_tls();
    let link = |t: &Transport| {
        let mut l = t.link();
        l.direct_tls = direct_tls;
        l.endpoint_source = endpoint_source;
        l
    };
    ctx.report(Input::Link(link(&transport)));

    // The transport is TLS and the stream has not been handed its channel
    // binding yet. rustls completes the handshake on the first read, so the
    // exporter exists only once the server's header has been read: set at
    // the dial for a transport that was TLS from the first byte, and at the
    // upgrade for STARTTLS, where the upgrade only wraps the socket and the
    // handshake runs under the restart header that follows.
    let mut binding_pending = transport.is_encrypted();
    let mut buf: Vec<u8> = Vec::with_capacity(16 * 1024);
    loop {
        // 1. The runner's orders: frames out, the upgrade, the close.
        let mut batch: Vec<u8> = Vec::new();
        let mut again = false;
        for op in ctx.take_ops() {
            match op {
                Op::Frame(frame) => {
                    // Over TCP the stream is one document and one write is
                    // the efficient way to send several elements; over a
                    // WebSocket each is a frame of its own (RFC 7395 §3.4)
                    // and running them together earns a `<not-well-formed/>`.
                    if transport.is_websocket() {
                        if let Err(e) = transport.write_all(&frame) {
                            return fail(ctx, &transport, e);
                        }
                    } else {
                        batch.extend_from_slice(&frame);
                    }
                }
                Op::Upgrade => {
                    if let Err(e) = write_batch(&mut transport, &mut batch) {
                        return fail(ctx, &transport, e);
                    }
                    if let Err(e) = transport.upgrade_tls(&ctx.cfg.tls_trust) {
                        return fail(ctx, &transport, e);
                    }
                    if let Some(link) = lock(&ctx.core.shared).link.as_mut().filter(|l| l.generation == ctx.generation) {
                        link.tcp = transport.tcp().and_then(|t| t.try_clone().ok());
                    }
                    binding_pending = true;
                    // The restart header the session queues now lands in
                    // the inbox: one more pass before waiting.
                    ctx.report(Input::Upgraded);
                    again = true;
                }
                Op::Close { polite } => {
                    let _ = write_batch(&mut transport, &mut batch);
                    if polite {
                        await_footer(&mut transport, framing);
                    }
                    transport.shutdown();
                    return;
                }
            }
        }
        if let Err(e) = write_batch(&mut transport, &mut batch) {
            return fail(ctx, &transport, e);
        }
        if again {
            continue;
        }

        // A test's pause between the writes and the wait: where a close from
        // another thread lands in the inbox after this pass took it.
        #[cfg(test)]
        tests::between_writes_and_wait(&ctx.cfg.domain);

        // 2. Wait for the socket, the runner, or the deadline.
        let deadline = {
            let g = lock(&ctx.core.shared);
            if !Core::current(&g, ctx.generation) {
                // The runner moved on: the close is in the inbox by now,
                // and whatever precedes it gets its try at the wire.
                drop(g);
                return finish(ctx, &mut transport, framing);
            }
            g.deadline
        };
        let readable = if transport.buffered_plaintext() {
            true
        } else {
            let Some(fd) = transport.tcp().map(wakeup::handle) else {
                return fail(ctx, &transport, Error::Io("transport mid-upgrade".into()));
            };
            let timeout = deadline.map(|d| d.saturating_duration_since(Instant::now()));
            match wakeup::wait(fd, ctx.wake.handle(), timeout) {
                Ok((sock, woke)) => {
                    if woke {
                        ctx.wake.drain();
                    }
                    sock
                }
                Err(e) => return fail(ctx, &transport, e.into()),
            }
        };

        // 3. Input.
        buf.clear();
        let mut closed: Option<String> = None;
        if readable {
            match transport.read(&mut buf) {
                Ok(0) => closed = Some("connection closed by the server".into()),
                Ok(_) => {
                    if transport.is_websocket() {
                        // tungstenite may hold further frames the socket no
                        // longer shows as readable. Sweep them with a short
                        // bound rather than parking.
                        let _ = transport.set_read_timeout(Some(Duration::from_millis(5)));
                        let mut more = Vec::new();
                        loop {
                            more.clear();
                            match transport.read(&mut more) {
                                Ok(0) | Err(Error::Timeout) => break,
                                Ok(_) => buf.extend_from_slice(&more),
                                Err(e) => {
                                    // A burst with a frame that is not a
                                    // WebSocket frame at all: the whole of
                                    // it is refused, the good frames before
                                    // it included, as a transport failure
                                    // naming the layer.
                                    buf.clear();
                                    closed = Some(e.to_string());
                                    break;
                                }
                            }
                        }
                        let _ = transport.set_read_timeout(None);
                    }
                }
                Err(Error::Timeout) => {}
                Err(e) => closed = Some(e.to_string()),
            }
        }

        // 4. The session, under the lock: the tick, the binding, the bytes,
        // the end -- each only while this is still the connection.
        let woke = {
            let mut g = lock(&ctx.core.shared);
            let now = Instant::now();
            let before = g.session.events_queued();
            let current = |g: &Shared| Core::current(g, ctx.generation);
            if current(&g) {
                feed(&ctx.core, &mut g, now, Some(ctx.generation), Input::Tick { wall: SystemTime::now() });
            }
            if !buf.is_empty() && binding_pending && current(&g) {
                // Bytes from the server mean the handshake is done: the
                // exporter is there now, and the features that decide the
                // mechanism have not been answered yet. Without this the
                // stream ran without SCRAM-SHA-256-PLUS and could not bind
                // a FAST token.
                feed(&ctx.core, &mut g, now, Some(ctx.generation), Input::ChannelBinding(transport.channel_binding()));
                if let Some(hash) = transport.tls_server_end_point() {
                    feed(&ctx.core, &mut g, now, Some(ctx.generation), Input::TlsServerEndPoint(hash));
                }
                if let Some(exporter) = transport.tls12_exporter() {
                    feed(&ctx.core, &mut g, now, Some(ctx.generation), Input::Tls12Exporter(exporter));
                }
                // Before the features are read, as the binding is: on a
                // certificate an exception let through, only a mechanism
                // bound to this channel may authenticate.
                if transport.accepted_by_exception() {
                    feed(&ctx.core, &mut g, now, Some(ctx.generation), Input::CertificateException);
                }
                feed(&ctx.core, &mut g, now, Some(ctx.generation), Input::Link(link(&transport)));
                // And the certificate was accepted: a refusal still in the
                // slot is an earlier dial's and must not be reported as
                // this connection's when it later fails for another reason.
                ctx.cfg.tls_trust.rejected.take();
                binding_pending = false;
            }
            if !buf.is_empty() && current(&g) {
                feed(&ctx.core, &mut g, now, Some(ctx.generation), Input::Bytes(&buf));
            }
            if let Some(reason) = closed {
                if current(&g) {
                    feed(&ctx.core, &mut g, now, Some(ctx.generation), Input::Closed { reason, condition: None });
                }
            }
            g.session.events_queued() > before
        };
        if woke {
            ctx.core.notify();
        }
    }
}

/// The connection is over for the runner: write what it left in the inbox
/// before the close, honour the close, and let the socket go.
fn finish(ctx: &Ctx, transport: &mut Transport, framing: crate::xmlstream::Framing) {
    let mut batch: Vec<u8> = Vec::new();
    for op in ctx.take_ops() {
        match op {
            Op::Frame(frame) => {
                if transport.is_websocket() {
                    if transport.write_all(&frame).is_err() {
                        break;
                    }
                } else {
                    batch.extend_from_slice(&frame);
                }
            }
            Op::Upgrade => {}
            Op::Close { polite } => {
                let _ = write_batch(transport, &mut batch);
                if polite {
                    await_footer(transport, framing);
                }
                break;
            }
        }
    }
    let _ = write_batch(transport, &mut batch);
    transport.shutdown();
}

fn write_batch(transport: &mut Transport, batch: &mut Vec<u8>) -> Result<(), Error> {
    if !batch.is_empty() {
        transport.write_all(batch)?;
        batch.clear();
    }
    Ok(())
}

/// The transport failed under this thread: reported (if the connection is
/// still current) and the socket dropped.
fn fail(ctx: &Ctx, transport: &Transport, e: Error) {
    transport.shutdown();
    ctx.report(Input::Closed { reason: e.to_string(), condition: None });
}

/// After our footer: wait for the server's, or for it to hang up, or
/// [`CLOSE_GRACE`], whichever comes first. A server that sees a bare EOF
/// keeps the session for resumption; one that sees the footer ends it.
fn await_footer(transport: &mut Transport, framing: crate::xmlstream::Framing) {
    let footer: &[u8] = match framing {
        crate::xmlstream::Framing::Open => b"</stream:stream>",
        crate::xmlstream::Framing::Framed => b"<close",
    };
    let deadline = Instant::now() + CLOSE_GRACE;
    let mut seen: Vec<u8> = Vec::new();
    let mut buf = Vec::new();
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return;
        }
        if transport.set_read_timeout(Some(left)).is_err() {
            return;
        }
        buf.clear();
        match transport.read(&mut buf) {
            Ok(0) => return,
            Ok(_) => {
                seen.extend_from_slice(&buf);
                if seen.windows(footer.len()).any(|w| w == footer) {
                    return;
                }
            }
            Err(Error::Timeout) => {}
            Err(_) => return,
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::{Arc, Condvar, Mutex};
    use std::time::{Duration, Instant};

    use super::{Config, Endpoint, Event, Runner};
    use crate::auth::Credentials;
    use crate::fakepeer::{FakePeer, PeerConfig, PeerIdentity, PeerTransport};
    use crate::srv::{SrvLookup, SrvRecord};
    use crate::transport::TlsTrust;

    const T: Duration = Duration::from_secs(10);

    /// Where a test has put a domain's host-meta: (domain, host, port).
    static HOST_META: Mutex<Vec<(String, String, u16)>> = Mutex::new(Vec::new());

    /// A pause a test has armed for the next pass of the thread serving
    /// `domain`: the thread says it has arrived, then waits for the word to
    /// go on.
    struct Pause {
        domain: String,
        arrived: std::sync::mpsc::Sender<()>,
        go: std::sync::mpsc::Receiver<()>,
    }

    static PAUSE: Mutex<Option<Pause>> = Mutex::new(None);

    /// Hold the thread serving `domain` here, once, if a test asked to.
    pub(crate) fn between_writes_and_wait(domain: &str) {
        let pause = PAUSE.lock().unwrap_or_else(|e| e.into_inner()).take_if(|p| p.domain == domain);
        if let Some(p) = pause {
            p.arrived.send(()).unwrap();
            p.go.recv().unwrap();
        }
    }

    /// The loopback server a test put up for `domain`'s host-meta, if any.
    pub(crate) fn host_meta_at(domain: &str) -> Option<(String, u16)> {
        let at = HOST_META.lock().unwrap_or_else(|e| e.into_inner());
        at.iter().find(|(d, ..)| d == domain).map(|(_, host, port)| (host.clone(), *port))
    }

    /// A certificate for `domain` and `localhost` both: the host-meta
    /// server is verified for the one, the WebSocket it names for the other.
    fn identity(domain: &str) -> PeerIdentity {
        let params = rcgen::CertificateParams::new(vec![domain.to_owned(), "localhost".to_owned()]).unwrap();
        let key = rcgen::KeyPair::generate().unwrap();
        let cert = params.self_signed(&key).unwrap();
        PeerIdentity { cert_der: cert.der().to_vec(), key_der: key.serialize_der() }
    }

    /// `domain`'s host-meta, naming `url`, served once over HTTPS on
    /// loopback.
    fn serve_host_meta(domain: &str, id: &PeerIdentity, url: &str) -> std::thread::JoinHandle<()> {
        let cfg = Arc::new(
            rustls::ServerConfig::builder()
                .with_no_client_auth()
                .with_single_cert(
                    vec![rustls::pki_types::CertificateDer::from(id.cert_der.clone())],
                    rustls::pki_types::PrivateKeyDer::try_from(id.key_der.clone()).unwrap(),
                )
                .unwrap(),
        );
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        HOST_META.lock().unwrap().push((domain.to_owned(), "127.0.0.1".to_owned(), port));
        let xrd = format!(
            "<?xml version='1.0'?><XRD xmlns='http://docs.oasis-open.org/ns/xri/xrd-1.0'>\
             <Link rel='urn:xmpp:alt-connections:websocket' href='{url}'/></XRD>"
        );
        std::thread::spawn(move || {
            let (tcp, _) = l.accept().unwrap();
            let mut tls = rustls::StreamOwned::new(rustls::ServerConnection::new(cfg).unwrap(), tcp);
            let mut req = Vec::new();
            let mut buf = [0u8; 4096];
            while !req.windows(4).any(|w| w == b"\r\n\r\n") {
                let n = tls.read(&mut buf).unwrap();
                assert!(n > 0, "the client went before its request was whole");
                req.extend_from_slice(&buf[..n]);
            }
            let reply = format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{xrd}", xrd.len());
            tls.write_all(reply.as_bytes()).unwrap();
            tls.conn.send_close_notify();
            tls.flush().unwrap();
        })
    }

    /// A port on loopback that refuses connections: bound, then let go.
    fn closed_port() -> u16 {
        TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port()
    }

    /// An account on `domain` found by SRV, whose only target refuses the
    /// connection, so the dial falls through to the host-meta.
    fn config(domain: &str, id: &PeerIdentity) -> Config {
        let mut cfg = Config::new(domain, Endpoint::Srv, Credentials::new("me", "secret"));
        let port = closed_port();
        cfg.srv_lookup = Some(SrvLookup(Arc::new(move |name: &str| {
            let target = SrvRecord { priority: 0, weight: 0, port, target: "127.0.0.1.".into(), direct_tls: false };
            Ok(if name.starts_with("_xmpp-client.") { vec![target] } else { Vec::new() })
        })));
        cfg.tls_trust = TlsTrust { extra_roots: vec![id.cert_der.clone()], ..Default::default() };
        cfg.resource = Some("desk".into());
        cfg
    }

    /// A runner whose events can be waited for.
    fn runner() -> (Runner, Arc<(Mutex<bool>, Condvar)>) {
        let signal = Arc::new((Mutex::new(false), Condvar::new()));
        let s2 = signal.clone();
        let runner = Runner::new(Arc::new(move || {
            *s2.0.lock().unwrap() = true;
            s2.1.notify_all();
        }));
        (runner, signal)
    }

    /// Events until one that `done` says ends the wait, the log lines kept.
    fn until(runner: &Runner, signal: &(Mutex<bool>, Condvar), done: impl Fn(&Event) -> bool) -> (Event, Vec<String>) {
        let deadline = Instant::now() + T;
        let mut logged = Vec::new();
        loop {
            while let Some(ev) = runner.next_event() {
                if let Event::Log { text, .. } = &ev {
                    logged.push(text.clone());
                }
                if done(&ev) {
                    return (ev, logged);
                }
            }
            let left = deadline.saturating_duration_since(Instant::now());
            assert!(!left.is_zero(), "no end within {T:?}: {logged:?}");
            let mut flag = signal.0.lock().unwrap();
            if !*flag {
                flag = signal.1.wait_timeout(flag, left).unwrap().0;
            }
            *flag = false;
        }
    }

    fn ended(e: &Event) -> bool {
        matches!(e, Event::Ready { .. } | Event::ConnError { .. } | Event::Disconnected { .. } | Event::AuthError { .. })
    }

    /// XEP-0156 as the last way in: every SRV target refuses, the domain's
    /// host-meta names a `wss://` endpoint, and the session is signed in
    /// over it -- the link saying where the endpoint came from.
    #[test]
    fn a_domain_whose_targets_all_refuse_is_reached_over_the_websocket_its_host_meta_names() {
        let domain = "hostmeta-ok.test";
        let id = identity(domain);
        let peer = FakePeer::spawn(PeerConfig {
            domain: domain.into(),
            transport: PeerTransport::WebSocket { secure: true },
            tls: Some(id.clone()),
            ..PeerConfig::default()
        });
        let server = serve_host_meta(domain, &id, &peer.ws_url());
        let (runner, signal) = runner();
        runner.configure(config(domain, &id));
        runner.connect().unwrap();
        let (end, logged) = until(&runner, &signal, ended);
        assert!(matches!(end, Event::Ready { .. }), "{end:?}: {logged:?}");
        let url = peer.ws_url();
        assert!(logged.iter().any(|l| *l == format!("{domain}: host-meta names {url}")), "{logged:?}");
        assert!(logged.iter().any(|l| *l == format!("connected to websocket {url}")), "{logged:?}");
        let link = runner.status().link;
        assert_eq!((link.transport, link.endpoint_source, link.direct_tls), ("websocket", "host-meta", true));
        server.join().unwrap();
    }

    /// The host-meta names a WebSocket that does not answer either: the
    /// dial ends with the error of the last TCP target, the WebSocket's
    /// own failure logged beside it.
    #[test]
    fn a_host_meta_websocket_that_does_not_answer_ends_the_dial_with_the_tcp_error() {
        let domain = "hostmeta-dead.test";
        let id = identity(domain);
        let url = format!("wss://localhost:{}/xmpp-websocket", closed_port());
        let server = serve_host_meta(domain, &id, &url);
        let (runner, signal) = runner();
        let mut cfg = config(domain, &id);
        cfg.auto_reconnect = false;
        runner.configure(cfg);
        runner.connect().unwrap();
        let (end, logged) = until(&runner, &signal, ended);
        let (Event::ConnError { reason, .. } | Event::Disconnected { reason, .. }) = &end else { panic!("{end:?}") };
        assert!(reason.contains("connecting to 127.0.0.1:"), "the TCP target's error: {reason}");
        assert!(logged.iter().any(|l| l.starts_with(&format!("websocket {url}: "))), "{logged:?}");
        server.join().unwrap();
    }

    /// A domain with no host-meta at all (nothing answers HTTPS for it):
    /// the lookup's failure is logged and the dial ends with the error of
    /// the last TCP target, not the lookup's.
    #[test]
    fn a_domain_without_a_host_meta_ends_the_dial_with_the_tcp_error() {
        let domain = "localhost";
        let id = identity(domain);
        let (runner, signal) = runner();
        let mut cfg = config(domain, &id);
        cfg.auto_reconnect = false;
        runner.configure(cfg);
        runner.connect().unwrap();
        let (end, logged) = until(&runner, &signal, ended);
        let (Event::ConnError { reason, .. } | Event::Disconnected { reason, .. }) = &end else { panic!("{end:?}") };
        assert!(reason.contains("connecting to 127.0.0.1:"), "the TCP target's error: {reason}");
        assert!(logged.iter().any(|l| l.starts_with("XEP-0156: ")), "{logged:?}");
    }

    /// The server answers the header with its features and `<proceed/>` in
    /// one go and resets the connection: whichever of the `<starttls/>`
    /// write, the upgrade or the handshake meets the reset, the connection
    /// ends there as the I/O error it is, unencrypted.
    #[test]
    fn a_reset_right_after_proceed_ends_the_connection_as_an_io_error() {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        let server = std::thread::spawn(move || {
            let (mut tcp, _) = l.accept().unwrap();
            // The client's header has arrived; it stays unread, so the
            // close below is a reset.
            tcp.peek(&mut [0u8; 1]).unwrap();
            tcp.write_all(
                b"<?xml version='1.0'?><stream:stream xmlns='jabber:client' \
                  xmlns:stream='http://etherx.jabber.org/streams' id='s1' from='example.test' version='1.0'>\
                  <stream:features><starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'><required/></starttls>\
                  </stream:features><proceed xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>",
            )
            .unwrap();
            drop(tcp);
        });
        let (runner, signal) = runner();
        let mut cfg = Config::new("example.test", Endpoint::StartTls { host: "127.0.0.1".into(), port }, Credentials::new("me", "secret"));
        cfg.auto_reconnect = false;
        runner.configure(cfg);
        runner.connect().unwrap();
        server.join().unwrap();
        let (end, logged) = until(&runner, &signal, ended);
        let (Event::ConnError { reason, .. } | Event::Disconnected { reason, .. }) = &end else { panic!("{end:?}") };
        assert!(reason.starts_with("io: ") && !reason.contains("tls"), "{reason}: {logged:?}");
        assert!(!runner.status().encrypted);
    }

    /// The host closes while the thread is between its writes and its wait,
    /// and the server has reset the WebSocket meanwhile: the connection is
    /// already the runner's past, the footer the close left in the inbox
    /// cannot be written, and the thread lets the socket go at once rather
    /// than wait for an answer to a footer that never went out.
    #[cfg(unix)]
    #[test]
    fn a_footer_left_for_a_websocket_the_server_reset_is_given_up() {
        let domain = "finish.test";
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        let (reset_tx, reset_rx) = std::sync::mpsc::channel::<()>();
        let server = std::thread::spawn(move || {
            let (tcp, _) = l.accept().unwrap();
            let mut ws = tungstenite::accept_hdr(
                tcp,
                |_req: &tungstenite::handshake::server::Request, mut res: tungstenite::handshake::server::Response| {
                    res.headers_mut()
                        .insert("Sec-WebSocket-Protocol", tungstenite::http::HeaderValue::from_static("xmpp"));
                    Ok(res)
                },
            )
            .unwrap();
            ws.read().unwrap();
            for frame in [
                format!("<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' from='{domain}' id='s1' version='1.0'/>"),
                "<stream:features xmlns:stream='http://etherx.jabber.org/streams'/>".to_owned(),
            ] {
                ws.send(tungstenite::Message::Text(frame.into())).unwrap();
            }
            // A linger of zero: the close is a reset, not a FIN.
            reset_rx.recv().unwrap();
            let linger = libc::linger { l_onoff: 1, l_linger: 0 };
            // SAFETY: setsockopt on a socket we own, from a valid struct of
            // the size given.
            let set = unsafe {
                libc::setsockopt(
                    std::os::fd::AsRawFd::as_raw_fd(ws.get_ref()),
                    libc::SOL_SOCKET,
                    libc::SO_LINGER,
                    (&linger as *const libc::linger).cast(),
                    core::mem::size_of::<libc::linger>() as libc::socklen_t,
                )
            };
            assert_eq!(set, 0);
        });
        let (runner, signal) = runner();
        let url = format!("ws://127.0.0.1:{port}/xmpp-websocket");
        let mut cfg = Config::new(domain, Endpoint::WebSocket { url }, Credentials::new("me", "secret"));
        cfg.mode = crate::stream::Mode::Bare;
        cfg.allow_plain = true;
        cfg.auto_reconnect = false;
        runner.configure(cfg);
        runner.connect().unwrap();
        let (ready, _) = until(&runner, &signal, ended);
        assert!(matches!(ready, Event::Ready { .. }), "{ready:?}");

        let (arrived_tx, arrived_rx) = std::sync::mpsc::channel();
        let (go_tx, go_rx) = std::sync::mpsc::channel();
        *PAUSE.lock().unwrap() = Some(Pause { domain: domain.to_owned(), arrived: arrived_tx, go: go_rx });
        runner.send("<message xmlns='jabber:client' to='you@finish.test' id='m1'/>".parse().unwrap());
        arrived_rx.recv_timeout(T).expect("the thread's next pass");
        reset_tx.send(()).unwrap();
        server.join().unwrap();
        // The reset lands; then the host closes, and the thread goes on.
        std::thread::sleep(Duration::from_millis(100));
        runner.close();
        go_tx.send(()).unwrap();
        // Nothing comes of the connection after the close: no error for a
        // write the runner had already left behind.
        std::thread::sleep(Duration::from_millis(200));
        let after: Vec<Event> = std::iter::from_fn(|| runner.next_event()).collect();
        assert!(matches!(after.as_slice(), [Event::State("disconnected")]), "{after:?}");
        assert_eq!(runner.status().state, "disconnected");
    }
}
