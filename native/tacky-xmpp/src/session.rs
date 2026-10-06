//! The session: one account across connections, sans-io.
//!
//! [`Stream`] negotiates one connection without touching a socket; this
//! module does the same for the *session* -- the state machine, the connect
//! watchdog, the reconnect schedule, the offline hold, the pre-ready buffer,
//! the bound-JID check, XEP-0198 with the host-released ack, resume and
//! replay, the probes and the keepalive -- without touching a socket, a
//! clock or a thread. Bytes and the time of day come in as [`Input`]s; bytes,
//! transport orders and the next deadline go out as [`Output`]s; what the
//! host sees comes out of [`Session::next_event`]. Two shells drive it:
//! `runner` with a thread per dial over the blocking transports, and
//! `browser` with the page's WebSocket callbacks and `setTimeout`.
//! Neither holds a line of this policy (XMPPCUT.md §5).
//!
//! # The contract with a shell
//!
//! - Every call carries `now`, the shell's monotonic clock. Every deadline is
//!   a field compared against it; the session never reads a clock of its own.
//! - After [`Output::Dial`] the shell opens a transport for the endpoint and
//!   answers with [`Input::Opened`], then feeds [`Input::Bytes`] as they
//!   arrive and [`Input::Closed`] once when the transport is gone. Every
//!   input about a connection is about the *current* one: the shell drops
//!   what an earlier transport still delivers after a `Dial` or a
//!   `Shutdown`, since the session cannot tell two sockets apart.
//! - [`Output::Write`] is one element, in order; a WebSocket shell sends each
//!   as a frame (RFC 7395 §3.4), a TCP shell may run consecutive ones
//!   together.
//! - [`Output::Shutdown`] ends the transport. `polite` says the stream footer
//!   was written before it: the shell writes what is queued, gives the server
//!   a moment to answer, then closes; not polite, it cuts the socket without
//!   ceremony.
//! - [`Output::Sleep`] is the soonest deadline: the shell feeds
//!   [`Input::Tick`] then, or earlier for any reason -- a tick with nothing
//!   due is nothing. Only the last `Sleep` of a pass matters.
//! - [`Output::UpgradeTls`] asks a TCP shell to wrap the socket (STARTTLS)
//!   and answer [`Input::Upgraded`], or [`Input::Closed`] when it cannot.
//!   The channel binding an exporter yields exists only once the handshake
//!   has run, which rustls does on the first read: the shell hands it over
//!   with [`Input::ChannelBinding`] before the first bytes after any TLS.
//! - A shell that cannot arm the timer a `Sleep` asked for says so with
//!   [`Input::NoTimer`], and the session decides what a wait without a
//!   timer means (a dial with no watchdog, a `waiting` that would never
//!   end).
//!
//! The rules the events follow -- what a host is told and in what order --
//! are those of the threaded runner's contract, restated in `runner`'s
//! module docs; nothing here changes them.
//!
//! # FAST tokens: persisted before they are used
//!
//! The host stores the FAST token (XEP-0484) for the next process, and it
//! hears of a new one only when it drains [`Event::FastTokenIssued`] --
//! while this session redials on its own schedule, whether or not the host
//! is listening. A server such as ejabberd keeps a current and a next token
//! per user-agent id and retires the current one the first time the next
//! is used; a redial that presented a token the host had not stored yet
//! retired the only one the host had, and a process killed in between came
//! back with a dead credential. So the session keeps two tokens apart:
//!
//! - *stored*, `config.creds.fast_token`: the token the host has on disk
//!   (it came with the config, or the host acknowledged it). The only one
//!   a dial presents. A `count` and the `invalidate` flag belong to it.
//! - *issued*, `Session::issued`: the newest token the server has issued
//!   that the host has not acknowledged. Never presented.
//!
//! The transitions:
//!
//! - `<token/>` in a `<success/>`: *issued* := the new token (count 0),
//!   replacing an earlier unacknowledged one -- the latest wins, the
//!   server having replaced its next token too. *Stored* stays, and the
//!   redials keep presenting it: the server honours it until the new token
//!   has been used once, which nothing does before the host has it. The
//!   exception is a login that presented *stored* with `invalidate`: that
//!   token is gone once it has worked, so the new one becomes *stored* at
//!   once (no worse than before: there is nothing else to present).
//! - [`Command::FastTokenStored`] naming *issued*, or a
//!   [`Session::configure`] whose token is *issued* (a host that handed the
//!   new token back has it): *stored* := *issued*, *issued* := none. From
//!   then on the redials present it, with a fresh count. One naming
//!   anything else is stale -- a token since replaced by a newer issue,
//!   which the server will not take any more -- and changes nothing.
//! - A configure whose token is neither (a device linked again, a token
//!   the host decided on): that is *stored*, and *issued* is dropped.
//!   One with the same *stored* token, or none, leaves *issued* pending.
//! - The token a dial presented went out with a count: the count is kept
//!   on *stored* only while *stored* is still that token
//!   ([`Event::FastTokenUsed`] names the token, for the host to compare).
//! - The token a dial presented was refused as dead (`not-authorized`,
//!   `credentials-expired`, `account-disabled`): with a password or an
//!   OAuth token configured *stored* is dropped when it is that token and
//!   [`Event::FastTokenRejected`] names it; the stream is already signing
//!   in with the other credential. Without one, *stored* is kept, no
//!   rejection is said, and the [`Event::AuthError`] that ends the attempt
//!   carries `relink`: the host keeps the token and asks the user to link
//!   the device again. Any other condition keeps the token and ends with
//!   an `AuthError` without `relink`.
//! - A token reaching Ready changes nothing: it was *stored* (nothing else
//!   is presented), and stays so.

use std::collections::VecDeque;
use std::time::{Duration, Instant, SystemTime};

use jid::Jid;
use minidom::Element;
use sasl::common::ChannelBinding;

use crate::api::{Config, Endpoint, Event, LinkInfo, Status};
use crate::auth::FastToken;
use crate::error::Error;
use crate::stream::{self, Event as StreamEvent, Mode, Resume, Stream};
use crate::xmlstream::Framing;

/// How many unacknowledged stanzas a connection may accumulate before it is
/// declared dead. A half-open TCP connection never acks, so without a bound
/// the queue grows until the process does.
pub const MAX_UNACKED: usize = 5000;

/// How long the `<r/>` behind a send waits for more sends to cover: one
/// `<r/>` for whatever goes out within this much of the first stanza not yet
/// asked about, so a burst of sends -- the caps queries after a roster's
/// presences, a MAM page's receipts -- is not one `<r/>` (and one `<a/>`)
/// per stanza. Short beside any `ack_timeout`, and the stanzas themselves
/// go out at once: only the request waits.
pub const R_DELAY: Duration = Duration::from_millis(100);

/// How many stanzas sent without an `<r/>` have it sent at once, the
/// window notwithstanding: a long burst is asked about as it goes, not only
/// at its end, so the unacknowledged queue on both sides stays short.
pub const R_BATCH: u32 = 50;

/// The default [`Config::probe_grace`]: how long a probe `<r/>` waits for
/// the server's `<a/>` before the connection is given up as dead. One
/// second (LIVENESS.md §2.2): a live link answers a one-byte request well
/// inside it, and a phone coming back from sleep must not look at a stale
/// "connected" for longer.
pub const PROBE_GRACE: Duration = Duration::from_secs(1);

/// How far the wall clock may run ahead of the monotonic one between two
/// ticks before the process is taken to have slept.
const CLOCK_JUMP: Duration = Duration::from_secs(10);

/// How often an `offline` session dials on its own, the host's word about
/// the network notwithstanding (LIVENESS.md §9.2.1). A failure of that dial
/// is not an attempt.
pub const OFFLINE_RETRY: Duration = Duration::from_secs(60);

/// The same hedge while the host says the user is away (`SetActive(false)`):
/// a phone in the background that the system has cut off would otherwise
/// wake once a minute for a lookup that cannot succeed. The user coming back
/// brings it down to [`OFFLINE_RETRY`] again.
pub const OFFLINE_RETRY_AWAY: Duration = Duration::from_secs(600);

/// A dial that ends within this of starting failed instantly: no route, no
/// resolver, a refused port (LIVENESS.md §9.2.3).
pub const FAST_FAILURE: Duration = Duration::from_secs(2);

/// The most an instant failure waits before the next dial, whatever the
/// backoff entry says.
pub const FAST_FAILURE_WAIT: Duration = Duration::from_secs(5);

/// While the user is away, only this many instant failures in a row get
/// [`FAST_FAILURE_WAIT`] (a radio still attaching); later ones follow the
/// backoff schedule, so a network that stays gone is not dialled every five
/// seconds for as long as it is gone. While the user is looking, every
/// instant failure is capped.
pub const FAST_FAILURE_ATTEMPTS: u32 = 3;

/// The most the probe grace grows to with the link's round trip
/// (LIVENESS.md §9.2.4).
pub const PROBE_GRACE_MAX: Duration = Duration::from_secs(10);

/// How many redirects in a row (RFC 6120's `<see-other-host/>`, RFC 7395's
/// `<close see-other-uri/>`) a dial follows before the next one is taken for
/// a loop and the connection fails as any other would.
pub const MAX_REDIRECTS: u32 = 5;

/// The states a scheduled redial fires in: `waiting`, the immediate path's
/// `connecting`, and `offline`.
const WAITS: [&str; 3] = ["waiting", "connecting", "offline"];

/// What the host asks of the session; the `Runner` surface, verb for verb.
#[derive(Debug)]
pub enum Command {
    /// Dial with the stored config, abandoning any connection attached.
    Connect,
    /// Queue a stanza; it goes out once the stream is ready.
    Send(Element),
    /// The host has written everything stanza `h` caused.
    Handled(u32),
    /// Everything handled is on disk: release the ack.
    Durable,
    /// Close politely and stop retrying.
    Close,
    /// Drop the socket without a footer; the server keeps the session.
    Suspend,
    /// The host's network changed.
    NetworkChanged,
    /// Whether the host has a network at all (LIVENESS.md §9).
    SetOnline(bool),
    /// XEP-0352: whether the user is looking.
    SetActive(bool),
    /// Forget every stanza waiting for an ack or for a ready stream.
    ClearUnacked,
    /// The XML console: while on, every element written or read is also an
    /// [`Event::Console`] ([`crate::console`]). Off at start; kept across
    /// connections.
    SetConsole(bool),
    /// The console's backlog ([`crate::console::Ring`]): keep the last
    /// `count` elements written or read, `bytes` bytes of text at most,
    /// whether the console is on or not, for
    /// [`Session::console_backlog`]. 0 (the default) keeps nothing and
    /// drops what was kept; a smaller size drops the oldest at once. Kept
    /// across connections.
    SetConsoleRing {
        /// Elements kept at most.
        count: usize,
        /// Bytes of text kept at most.
        bytes: usize,
    },
    /// The host has stored this FAST token (the one an
    /// [`Event::FastTokenIssued`] named) where the next process reads it:
    /// the session's own redials may present it now. See the module docs'
    /// FAST tokens.
    FastTokenStored(String),
}

/// What a shell feeds the session.
#[derive(Debug)]
pub enum Input<'a> {
    /// The host's word.
    Command(Command),
    /// The transport the last [`Output::Dial`] asked for is open.
    Opened {
        /// TLS from the first byte (direct TLS, `wss://`).
        encrypted: bool,
        /// RFC 6120's one document or RFC 7395's framed elements.
        framing: Framing,
    },
    /// The TLS exporter, once the handshake has run (see the module docs).
    ChannelBinding(ChannelBinding),
    /// RFC 5929 `tls-server-end-point` of the server's certificate, handed
    /// over with the exporter, for `HT-SHA-256-ENDP`.
    TlsServerEndPoint(Vec<u8>),
    /// The exporter of a TLS 1.2 connection, handed over with the others:
    /// only an `HT-SHA-256-EXPR` token already held is presented with it.
    Tls12Exporter(Vec<u8>),
    /// The server's certificate was accepted only by a time-limited
    /// exception, which accepts any certificate for its host: handed over
    /// with the others, and the stream then authenticates with a mechanism
    /// bound to the channel or not at all
    /// ([`Stream::set_certificate_exception`]).
    CertificateException,
    /// What the shell knows of the transport under the current connection:
    /// `transport`, `host`, `port`, `direct_tls`, `tls_version` and
    /// `cipher` of [`LinkInfo`] (the rest is the stream's and ignored here).
    /// Said after [`Input::Opened`] and again once a TLS handshake is done.
    /// Optional: without it [`Status::link`] names the endpoint dialled.
    Link(LinkInfo),
    /// The shell wrapped the socket in TLS as [`Output::UpgradeTls`] asked.
    Upgraded,
    /// Bytes from the server.
    Bytes(&'a [u8]),
    /// The transport is gone: closed by the server, failed, or never opened.
    Closed {
        /// What the shell can say about it.
        reason: String,
        /// A `<stream:error/>` condition, when the shell parsed one (none
        /// does today: the stream sees those first).
        condition: Option<String>,
    },
    /// The shell could not arm the timer the last [`Output::Sleep`] asked
    /// for, and says why.
    NoTimer(String),
    /// Time passed: a deadline, or any wake at all. `wall` is the wall clock
    /// beside `now`, for the sleep detector.
    Tick {
        /// The wall clock at `now`.
        wall: SystemTime,
    },
}

/// What the session asks a shell to do.
#[derive(Debug)]
pub enum Output {
    /// Open a transport for this endpoint; answer with [`Input::Opened`].
    Dial(Endpoint),
    /// One element for the wire, in order.
    Write(Vec<u8>),
    /// Wrap the socket in TLS; answer with [`Input::Upgraded`].
    UpgradeTls,
    /// End the transport; `polite` when the footer was written before it.
    Shutdown {
        /// Whether a `</stream>` precedes it, so the server's answer is
        /// worth a moment's wait.
        polite: bool,
    },
    /// The soonest deadline: tick me then, or earlier.
    Sleep(Duration),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    Transport,
    Auth,
}

type Ended = (Kind, String, Option<String>);

/// The state that survives across connections.
#[derive(Default)]
struct SmState {
    id: Option<String>,
    /// Stanzas the host has made durable, in the host's count (see `base_h`):
    /// what an `<a/>` may carry.
    durable_h: u32,
    /// The highest `h` the host has reported handled, in the host's count;
    /// what the next `Durable` releases.
    handled_h: u32,
    /// The `h` the host sees is one count across every session: the stream's
    /// own `h` starts over on each fresh bind, and a host still working
    /// through the old stream's stanzas when the new one is up would report
    /// old numbers against the new count. `base_h` is the host's count at
    /// the start of the current session; the stream's `h` is the host's
    /// minus it. A resume keeps it.
    base_h: u32,
    /// The last `h` handed to the host.
    delivered_h: u32,
    /// `(outbound h, stanza)`, oldest first.
    unacked: VecDeque<(u32, Element)>,
    /// Every stanza sent on this session, on every stream of it and resends
    /// included: what an `h` the server reports may reach and not exceed
    /// (XEP-0198 §4). A resume continues it and a fresh bind starts it
    /// over. Not the stream's `outbound_h`, which a `<resumed h/>` sets to
    /// the server's number. `ClearUnacked` leaves it alone: forgetting the
    /// stanzas does not change how many were sent.
    sent_h: u32,
    bound_jid: Option<Jid>,
}

/// One connection, from `Dial` to its end.
struct Conn {
    /// `None` until `Opened`.
    stream: Option<Stream>,
    encrypted: bool,
    ready: bool,
    /// The dial carried a resume id (for the watchdog's wording).
    resuming: bool,
    /// RFC 7395's framing: one redirect form applies to it and the other
    /// does not.
    framed: bool,
    /// The connect watchdog: `connect_timeout` after the dial, until Ready.
    /// Whether the socket opened is beside the point: a front door that
    /// forwards nothing leaves a socket open and silent for ever.
    dial_deadline: Option<Instant>,
    /// What we have received (the stream's own count).
    received_h: u32,
    /// An `<r/>` arrived and has not been answered.
    r_pending: bool,
    /// The last `<a/>` answered short of what we had received, so another
    /// is due as soon as the durable count moves.
    ack_owed: bool,
    /// The `h` in the last `<a/>` we sent.
    last_acked: Option<u32>,
    /// Stanzas went out since the last `<r/>`: when the first of them did,
    /// and how many. The `<r/>` covering them goes out `R_DELAY` after the
    /// first, or at once on the `R_BATCH`th (`r_due`).
    unrequested: Option<(Instant, u32)>,
    /// An `<r/>` went out as a probe at this instant -- for a network
    /// change, a clock jump or the idle keepalive -- and no byte has come
    /// back yet; the probe grace after it the connection is dead.
    probe: Option<Instant>,
    /// A probe went unanswered: the connection ended for that, and the
    /// redial follows at once rather than after a backoff.
    probe_failed: bool,
    /// The id of the XEP-0199 ping the keepalive sent on a stream without
    /// stream management, until its answer is in.
    ping_id: Option<String>,
    /// `<resume/>` went out at this instant and neither `<resumed/>` nor
    /// `<failed/>` has come back; `resume_timeout` after it the session is
    /// given up for a fresh bind (LIVENESS.md §2.2). The clock starts here
    /// and not at the dial, so a slow socket, TLS or SASL -- the connect
    /// timeout's business -- does not eat the window the server was to have.
    resume_asked: Option<Instant>,
    /// When the server was last heard from; the keepalive counts from here.
    last_read: Instant,
    /// The two clocks at the last tick. The monotonic one stops while the
    /// machine sleeps and the wall clock does not; a tick where the wall
    /// clock got far ahead is a process that was asleep, on a socket the
    /// network has meanwhile forgotten.
    last_wall: SystemTime,
    last_mono: Instant,
    /// An `<r/>` went out behind a send at this instant and no `<a/>` has
    /// come back yet; `ack_timeout` after it the connection is given up.
    /// Only the oldest unanswered `<r/>` is kept: an `<a/>` answers every
    /// `<r/>` before it.
    ack_due: Option<Instant>,
    /// The CSI word Ready would have said, held from this instant for
    /// `R_DELAY` because the stream's features were still the Bind 2 inline
    /// list (`Stream::features_provisional`): said then, if the features
    /// the server sent meanwhile still offer it.
    csi_due: Option<Instant>,
    last_state: Option<&'static str>,
    /// What the shell said of the transport ([`Input::Link`]).
    link: Option<LinkInfo>,
    /// The stream resumed rather than bound afresh.
    resumed: bool,
    /// The FAST token this connection presented, the account's only
    /// credential, was refused as dead and kept: the auth error that ends
    /// the connection says the device needs linking again.
    relink: bool,
}

impl Conn {
    fn dialling(now: Instant, wall: SystemTime, deadline: Option<Instant>, resuming: bool) -> Self {
        Self {
            stream: None,
            encrypted: false,
            ready: false,
            resuming,
            framed: false,
            dial_deadline: deadline,
            received_h: 0,
            r_pending: false,
            ack_owed: false,
            last_acked: None,
            unrequested: None,
            probe: None,
            probe_failed: false,
            ping_id: None,
            resume_asked: None,
            last_read: now,
            last_wall: wall,
            last_mono: now,
            ack_due: None,
            csi_due: None,
            last_state: None,
            link: None,
            resumed: false,
            relink: false,
        }
    }

    fn opened(&self) -> bool {
        self.stream.is_some()
    }
}

/// One account's session, across connections. See the module docs.
pub struct Session {
    config: Option<Config>,
    /// The last `now` a shell passed.
    now: Instant,
    /// The wall clock beside `now`, from the last tick.
    wall: SystemTime,
    events: VecDeque<Event>,
    /// Every event ever queued, so a shell can tell whether a pass queued
    /// one while the host was draining.
    queued: u64,
    io: VecDeque<Output>,
    sm: SmState,
    /// Stanzas waiting for a ready stream; survives reconnects.
    pending: Vec<Element>,
    conn: Option<Conn>,
    state: &'static str,
    /// What the host last said through `SetActive`; true until told.
    active: bool,
    /// What the host last said through `SetOnline`; true until told. False
    /// turns the next transport failure into `offline` instead of `waiting`
    /// (LIVENESS.md §9).
    online: bool,
    attempt: u32,
    last_error: Option<String>,
    /// When the scheduled reconnect is due, while `waiting`, `offline` or
    /// on the immediate path.
    next_attempt: Option<Instant>,
    /// When the current dial began; `NetworkChanged` leaves a dial younger
    /// than `resume_timeout` alone (three wake signals must not restart it
    /// three times).
    dial_started: Option<Instant>,
    /// The next end redials at once instead of waiting out the backoff:
    /// set by a probe that went unanswered and by the resume deadline, the
    /// two ends of a connection that recovery is meant to follow within the
    /// second (LIVENESS.md §2). Read and cleared by `end`.
    redial_now: bool,
    /// The link's smoothed round trip, from every answered `<r/>` (EWMA,
    /// 1/8), kept across reconnects: what the probe grace grows with.
    srtt: Option<Duration>,
    max_unacked: usize,
    /// Where the next dial goes instead of the configured endpoint: the
    /// server's redirect, followed once.
    redirect: Option<Endpoint>,
    /// Redirects followed in a row; a dial of the configured endpoint
    /// starts the count over.
    redirects: u32,
    /// The endpoint of the dial under way, which a redirect is read against.
    dialled: Option<Endpoint>,
    /// Keepalive pings sent, for their ids.
    pings: u64,
    /// The XML console is on ([`Command::SetConsole`]).
    console: bool,
    /// The console's backlog ([`Command::SetConsoleRing`]).
    ring: crate::console::Ring,
    /// The monotonic clock at the tick that gave `wall`: a kept element's
    /// stamp is `wall` plus the time since.
    wall_at: Instant,
    /// The newest FAST token the server issued that the host has not said
    /// it stored: never presented (the module docs' FAST tokens).
    issued: Option<FastToken>,
}

impl core::fmt::Debug for Session {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        // Deliberately shallow: `Config` holds a password (§4.14).
        f.debug_struct("Session").field("state", &self.state).finish_non_exhaustive()
    }
}

impl Session {
    /// A session with nothing configured and nothing connected.
    pub fn new(now: Instant) -> Self {
        Self {
            config: None,
            now,
            wall: SystemTime::UNIX_EPOCH,
            events: VecDeque::new(),
            queued: 0,
            io: VecDeque::new(),
            sm: SmState::default(),
            pending: Vec::new(),
            conn: None,
            state: "disconnected",
            active: true,
            online: true,
            attempt: 0,
            last_error: None,
            next_attempt: None,
            dial_started: None,
            redial_now: false,
            srtt: None,
            max_unacked: MAX_UNACKED,
            redirect: None,
            redirects: 0,
            dialled: None,
            pings: 0,
            console: false,
            ring: crate::console::Ring::default(),
            wall_at: now,
            issued: None,
        }
    }

    /// Store the dial config and retry policy. Takes effect at the next
    /// `Connect` -- and at the session's own redials; a live connection is
    /// left alone. A FAST token the host hands back that the session holds
    /// already keeps the higher of the two counts: a host whose copy is a
    /// step behind the session's must not make it send a count twice. A
    /// token the server issued and the host had not acknowledged yet is
    /// acknowledged by a config that carries it, and dropped by one that
    /// carries another token (the module docs' FAST tokens).
    pub fn configure(&mut self, mut cfg: Config) {
        let held = self.config.as_ref().and_then(|c| c.creds.fast_token.as_ref());
        if let (Some(old), Some(new)) = (held, cfg.creds.fast_token.as_mut()) {
            if old.token == new.token && old.count > new.count {
                new.count = old.count;
            }
        }
        let held = held.map(|t| t.token.clone());
        if let (Some(issued), Some(new)) = (self.issued.as_ref(), cfg.creds.fast_token.as_mut()) {
            if issued.token == new.token {
                if issued.count > new.count {
                    new.count = issued.count;
                }
                self.issued = None;
            } else if held.as_deref() != Some(new.token.as_str()) {
                // Neither the stored token nor the issued one: the host's
                // own decision (a device linked again), which the issued
                // token does not outrank.
                self.issued = None;
            }
        }
        self.config = Some(cfg);
    }

    /// The FAST token the server issued that the host has not said it
    /// stored, if any: not presented until it has (the module docs' FAST
    /// tokens).
    pub fn issued_fast_token(&self) -> Option<&FastToken> {
        self.issued.as_ref()
    }

    /// The stored config.
    pub fn config(&self) -> Option<&Config> {
        self.config.as_ref()
    }

    /// One line of the shell's own log ([`Event::Log`]), for what only it
    /// sees: what it resolved, which address it dialled and why that failed.
    pub fn log(&mut self, level: &'static str, text: String) {
        self.event(Event::Log { level, text });
    }

    /// The oldest undelivered event, if any.
    pub fn next_event(&mut self) -> Option<Event> {
        self.events.pop_front()
    }

    /// How many events have been queued since the session was made: a
    /// shell compares two readings to know whether to wake the host.
    pub fn events_queued(&self) -> u64 {
        self.queued
    }

    /// The next order for the shell, if any.
    pub fn next(&mut self) -> Option<Output> {
        self.io.pop_front()
    }

    /// A snapshot at `now`.
    pub fn status(&self, now: Instant) -> Status {
        let c = self.conn.as_ref();
        let stream = c.and_then(|c| c.stream.as_ref());
        let ready = c.is_some_and(|c| c.ready);
        Status {
            state: self.state,
            connected: c.is_some(),
            ready,
            sm_enabled: ready && stream.is_some_and(Stream::sm_enabled),
            encrypted: c.is_some_and(|c| c.encrypted),
            resumable: self.sm.id.is_some(),
            csi: ready && stream.is_some_and(Stream::csi_offered),
            unacked: self.sm.unacked.len(),
            pending: self.pending.len(),
            durable_h: self.sm.durable_h,
            link: c.map(|c| self.link_info(c)).unwrap_or_default(),
            attempt: self.attempt,
            retry_in_ms: (self.state == "waiting")
                .then_some(self.next_attempt)
                .flatten()
                .map(|due| due.saturating_duration_since(now).as_millis() as u64),
            last_error: self.last_error.clone(),
        }
    }

    /// [`Status::link`] for a connection: the shell's word on the
    /// transport, or the endpoint dialled when it said nothing, and the
    /// stream's on the negotiation.
    fn link_info(&self, c: &Conn) -> LinkInfo {
        let mut l = c.link.clone().unwrap_or_else(|| {
            let mut l = LinkInfo::default();
            match &self.dialled {
                Some(Endpoint::StartTls { host, port }) => {
                    l.host = host.clone();
                    l.port = *port;
                    l.endpoint_source = "manual";
                }
                Some(Endpoint::DirectTls { host, port }) => {
                    l.host = host.clone();
                    l.port = *port;
                    l.direct_tls = true;
                    l.endpoint_source = "manual";
                }
                Some(Endpoint::WebSocket { url }) => {
                    let (host, port, secure) = url_host_port(url);
                    l.host = host;
                    l.port = port;
                    l.direct_tls = secure;
                    l.endpoint_source = "manual";
                }
                _ => {}
            }
            l
        });
        if c.opened() && l.transport.is_empty() {
            l.transport = if c.framed { "websocket" } else { "tcp" };
        }
        if let Some(s) = c.stream.as_ref() {
            let a = s.auth_info();
            l.channel_binding = a.channel_binding;
            l.sasl_mechanism = a.mechanism.clone();
            l.sasl2 = a.sasl2;
            l.fast = a.fast;
            l.bind2 = a.bind2;
        }
        l.resumed = c.ready && c.resumed;
        l
    }

    /// One element for the wire, and for the console when it is on or its
    /// backlog keeps anything.
    fn write(&mut self, frame: Vec<u8>) {
        if self.tapping() {
            let line = crate::console::outbound(&frame);
            self.console_line("out", line);
        }
        self.io.push_back(Output::Write(frame));
    }

    /// The console's inbound elements the stream has read, as events and
    /// into the backlog.
    fn console_in(&mut self, s: &mut Stream) {
        for line in s.take_console() {
            self.console_line("in", line);
        }
    }

    /// Whether elements are rendered at all: the console is on, or the
    /// backlog keeps something. Neither, and nothing is.
    fn tapping(&self) -> bool {
        self.console || self.ring.on()
    }

    /// One rendered element: kept in the backlog when it keeps anything, an
    /// event when the console is on.
    fn console_line(&mut self, dir: &'static str, line: crate::console::Line) {
        let crate::console::Line { xml, bytes } = line;
        match (self.ring.on(), self.console) {
            (true, true) => {
                let ts = self.wall_ms();
                self.ring.push(crate::console::Kept { dir, xml: xml.clone(), bytes, ts });
                self.event(Event::Console { dir, xml, bytes });
            }
            (true, false) => {
                let ts = self.wall_ms();
                self.ring.push(crate::console::Kept { dir, xml, bytes, ts });
            }
            (false, true) => self.event(Event::Console { dir, xml, bytes }),
            (false, false) => {}
        }
    }

    /// The wall clock now, in milliseconds since the Unix epoch: the last
    /// tick's, moved on by the monotonic clock since.
    fn wall_ms(&self) -> u64 {
        let wall = self.wall + self.now.saturating_duration_since(self.wall_at);
        wall.duration_since(SystemTime::UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64)
    }

    /// The console's backlog, oldest first ([`Command::SetConsoleRing`]):
    /// the elements kept so far, which stay kept.
    pub fn console_backlog(&self) -> Vec<crate::console::Kept> {
        self.ring.snapshot()
    }

    /// The backlog's bounds, (count, bytes).
    pub fn console_ring(&self) -> (usize, usize) {
        self.ring.size()
    }

    /// Feed one input at `now`. Returns whether it did anything beyond
    /// bookkeeping -- what `NetworkChanged`, `SetOnline` and `Suspend`
    /// answer the host; true for everything else.
    pub fn handle(&mut self, now: Instant, input: Input<'_>) -> bool {
        self.now = now;
        let did = match input {
            Input::Command(cmd) => self.command(cmd),
            Input::Opened { encrypted, framing } => {
                self.on_opened(encrypted, framing);
                true
            }
            Input::ChannelBinding(cb) => {
                if let Some(s) = self.conn.as_mut().and_then(|c| c.stream.as_mut()) {
                    s.set_channel_binding(cb);
                }
                true
            }
            Input::TlsServerEndPoint(hash) => {
                if let Some(s) = self.conn.as_mut().and_then(|c| c.stream.as_mut()) {
                    s.set_tls_server_end_point(Some(hash));
                }
                true
            }
            Input::Tls12Exporter(exporter) => {
                if let Some(s) = self.conn.as_mut().and_then(|c| c.stream.as_mut()) {
                    s.set_tls12_exporter(Some(exporter));
                }
                true
            }
            Input::CertificateException => {
                if let Some(s) = self.conn.as_mut().and_then(|c| c.stream.as_mut()) {
                    s.set_certificate_exception(true);
                }
                true
            }
            Input::Link(link) => {
                if let Some(c) = self.conn.as_mut() {
                    c.link = Some(LinkInfo {
                        transport: link.transport,
                        host: link.host,
                        port: link.port,
                        direct_tls: link.direct_tls,
                        endpoint_source: link.endpoint_source,
                        tls_version: link.tls_version,
                        cipher: link.cipher,
                        ..LinkInfo::default()
                    });
                }
                true
            }
            Input::Upgraded => {
                self.with_conn(|me, c| {
                    if let Some(s) = c.stream.as_mut() {
                        // The upgrade wrapped the socket and nothing more:
                        // no TLS byte has gone out yet, so there is no
                        // exporter to hand over here. The restart header
                        // the stream queues now drives the handshake, and
                        // the binding comes with the first read after it.
                        s.tls_established(ChannelBinding::Unsupported);
                        c.encrypted = true;
                        me.log("debug", "STARTTLS: TLS established".into());
                    }
                });
                true
            }
            Input::Bytes(bytes) => {
                self.on_bytes(bytes);
                true
            }
            Input::Closed { reason, condition } => {
                if self.conn.is_some() {
                    self.end((Kind::Transport, reason, condition));
                }
                true
            }
            Input::NoTimer(reason) => {
                self.no_timer(reason);
                true
            }
            Input::Tick { wall } => {
                self.wall = wall;
                self.wall_at = now;
                self.on_tick();
                true
            }
        };
        self.settle();
        did
    }

    fn command(&mut self, cmd: Command) -> bool {
        match cmd {
            Command::Connect => {
                self.dial();
                true
            }
            Command::Send(el) => {
                let ready = self.conn.as_ref().is_some_and(|c| c.ready);
                // Behind whatever Ready could not fit in the SM window yet
                // (`flush_pending`): the queue goes out in order.
                if ready && self.pending.is_empty() {
                    if let Some(Err(e)) = self.with_conn(|me, c| me.send_stanza(c, el)) {
                        self.end(e);
                    }
                } else {
                    self.pending.push(el);
                }
                true
            }
            Command::Handled(h) => {
                if h.wrapping_sub(self.sm.handled_h) < 0x8000_0000 {
                    self.sm.handled_h = h;
                }
                true
            }
            Command::Durable => {
                let h = self.sm.handled_h;
                let d = h.wrapping_sub(self.sm.durable_h);
                if d != 0 && d < 0x8000_0000 {
                    self.sm.durable_h = h;
                }
                true
            }
            Command::Close => {
                self.close();
                true
            }
            Command::Suspend => self.suspend(),
            Command::NetworkChanged => self.network_changed(),
            Command::SetOnline(online) => self.set_online(online),
            Command::SetActive(active) => {
                // Recorded whatever the state: the next Ready re-says it.
                self.active = active;
                // Back in front while offline: the away hedge comes down to
                // the short one.
                if active && self.state == "offline" {
                    let soon = self.now + OFFLINE_RETRY;
                    if self.next_attempt.is_none_or(|t| t > soon) {
                        self.next_attempt = Some(soon);
                    }
                }
                if let Some(c) = self.conn.as_mut() {
                    // Held back already (`csi_due`): the word said then is
                    // the one current then, so nothing goes now.
                    if c.ready && c.csi_due.is_none() {
                        if let Some(s) = c.stream.as_mut() {
                            if s.features_provisional() {
                                // The features are still the Bind 2 list:
                                // held as on_ready holds its word, for the
                                // server's own features to decide.
                                c.csi_due = Some(self.now);
                            } else {
                                // A nonza, straight onto the stream: not
                                // counted, not tracked, and refused by the
                                // stream itself when the server never
                                // offered the feature.
                                s.set_csi(active);
                            }
                        }
                    }
                }
                true
            }
            Command::ClearUnacked => {
                self.sm.unacked.clear();
                self.pending.clear();
                true
            }
            Command::SetConsole(on) => {
                self.console = on;
                self.tap();
                true
            }
            Command::FastTokenStored(token) => {
                if self.issued.as_ref().is_some_and(|t| t.token == token) {
                    let t = self.issued.take();
                    if let Some(cfg) = self.config.as_mut() {
                        cfg.creds.fast_token = t;
                    }
                    self.log("debug", "the host stored the FAST token issued: the redials present it from now on".into());
                } else {
                    // A token issued since replaced this one, and the server
                    // has dropped it with that; or it is the stored one
                    // already.
                    self.log("debug", "the host stored a FAST token that is not the one pending: nothing changes".into());
                }
                true
            }
            Command::SetConsoleRing { count, bytes } => {
                self.ring.resize(count, bytes);
                self.tap();
                true
            }
        }
    }

    /// The stream's inbound tap follows [`Session::tapping`].
    fn tap(&mut self) {
        let on = self.tapping();
        if let Some(s) = self.conn.as_mut().and_then(|c| c.stream.as_mut()) {
            s.set_console(on);
        }
    }

    // -----------------------------------------------------------------------
    // Events and state

    fn event(&mut self, ev: Event) {
        self.events.push_back(ev);
        self.queued += 1;
    }

    /// The `offline` hedge dial's interval: [`OFFLINE_RETRY`], or
    /// [`OFFLINE_RETRY_AWAY`] while the user is away.
    fn offline_retry(&self) -> Duration {
        if self.active { OFFLINE_RETRY } else { OFFLINE_RETRY_AWAY }
    }

    fn set_state(&mut self, s: &'static str) {
        if self.state != s {
            self.state = s;
            self.event(Event::State(s));
        }
    }

    /// Run `f` with the connection taken out of `self`, so it can touch both.
    fn with_conn<R>(&mut self, f: impl FnOnce(&mut Self, &mut Conn) -> R) -> Option<R> {
        let mut c = self.conn.take()?;
        let r = f(self, &mut c);
        // `f` never dials: the slot is still free.
        debug_assert!(self.conn.is_none());
        self.conn = Some(c);
        Some(r)
    }

    fn cfg(&self) -> &Config {
        self.config.as_ref().unwrap_or_else(|| unreachable!("a connection needs a config"))
    }

    /// Whether the dial under way began less than the resume deadline ago.
    fn young_dial(&self) -> bool {
        let Some(t0) = self.dial_started else { return false };
        let limit = self.config.as_ref().map(|c| c.resume_timeout).unwrap_or_default();
        !limit.is_zero() && self.now.duration_since(t0) < limit
    }

    // -----------------------------------------------------------------------
    // Dialling and the ends of a connection

    /// Cut the attached connection off without ceremony. Nothing it delivers
    /// afterwards lands: the shell drops it.
    fn abandon(&mut self) {
        if self.conn.take().is_some() {
            self.io.push_back(Output::Shutdown { polite: false });
        }
    }

    /// Dial with the stored config. Any connection attached is abandoned
    /// first -- the host asked to start over -- and a pending reconnect is
    /// cancelled. Resumes the previous session when a resume id is held and
    /// the mode is [`Mode::Client`].
    fn dial(&mut self) {
        let Some(cfg) = self.config.clone() else { return };
        self.abandon();
        let now = self.now;
        // A resume id is offered however long ago the session was lost,
        // past its `<enabled max/>` too: the `<failed h/>` a server sends
        // for a session it dropped is what keeps the stanzas it handled
        // from being sent again (XEP-0198 §5).
        let resuming = cfg.mode == Mode::Client && self.sm.id.is_some();
        let endpoint = match self.redirect.take() {
            Some(e) => e,
            None => {
                self.redirects = 0;
                cfg.endpoint.clone()
            }
        };
        self.dialled = Some(endpoint.clone());
        let deadline = (!cfg.connect_timeout.is_zero()).then(|| now + cfg.connect_timeout);
        self.conn = Some(Conn::dialling(now, self.wall, deadline, resuming));
        self.next_attempt = None;
        self.dial_started = Some(now);
        let attempt = if self.attempt > 0 { format!(", reconnect attempt {}", self.attempt) } else { String::new() };
        let resumes = if resuming { ", a resume id is held" } else { "" };
        // The connect timeout alone bounds the dial, resume id or not: the
        // resume's own deadline runs from the moment `<resume/>` goes out
        // (LIVENESS.md §2.2), and that is the one that drops the id.
        let line = format!(
            "dialling {} ({endpoint}){attempt}; connect timeout {}ms{resumes}",
            cfg.domain,
            cfg.connect_timeout.as_millis(),
        );
        // The state first: a host reads the queue in order, and the line
        // describes the state it follows.
        self.set_state("connecting");
        self.log("info", line);
        self.io.push_back(Output::Dial(endpoint));
    }

    /// The server sent this connection elsewhere: RFC 6120's
    /// `<see-other-host/>` (`uri` false) or RFC 7395's `<close
    /// see-other-uri/>`. Followed at once, up to [`MAX_REDIRECTS`] in a row,
    /// under the same rules as the dial it replaces: the same domain in the
    /// header, the same certificate name (the transport verifies the domain,
    /// not the host dialled), the same TLS policy -- STARTTLS stays
    /// STARTTLS, direct TLS stays direct, and `wss://` never becomes
    /// `ws://`. The resume id is kept: the session was never reached.
    fn follow_redirect(&mut self, to: String, uri: bool) {
        let (encrypted, framed) = self.conn.as_ref().map_or((false, false), |c| (c.encrypted, c.framed));
        let current = self.dialled.clone().unwrap_or(Endpoint::Srv);
        let next = if uri {
            redirect_uri(&to, encrypted)
        } else if framed {
            Err("a WebSocket stream is redirected with see-other-uri, not see-other-host".to_owned())
        } else {
            redirect_host(&current, &to)
        };
        let condition = (!uri).then(|| "see-other-host".to_owned());
        match next {
            Err(why) => self.end((
                Kind::Transport,
                format!("the server redirected the connection to {to:?}, which is not followed: {why}"),
                condition,
            )),
            Ok(_) if self.redirects >= MAX_REDIRECTS => self.end((
                Kind::Transport,
                format!(
                    "the server redirected the connection {} times in a row; the last, to {to:?}, is not followed",
                    self.redirects + 1
                ),
                condition,
            )),
            Ok(endpoint) => {
                self.redirects += 1;
                self.log(
                    "info",
                    format!(
                        "the server redirects the connection to {endpoint}: redialling there ({} of at most {MAX_REDIRECTS})",
                        self.redirects
                    ),
                );
                self.redirect = Some(endpoint);
                self.dial();
            }
        }
    }

    fn on_opened(&mut self, encrypted: bool, framing: Framing) {
        let Some(cfg) = self.config.clone() else { return };
        let now = self.now;
        let wall = self.wall;
        let resume = match (&cfg.mode, &self.sm.id) {
            (Mode::Client, Some(id)) => Some(Resume {
                id: id.clone(),
                inbound_h: session_durable_h(&self.sm),
                sent_h: self.sm.sent_h,
            }),
            _ => None,
        };
        self.with_conn(|me, c| {
            if c.opened() {
                return;
            }
            match &resume {
                // The id is a credential (whoever holds it can take the
                // session over), and this log ends up in bug reports: its
                // length says whether one is held and that it looks sane,
                // and nothing more.
                Some(r) => me.log(
                    "verbose",
                    format!("resuming session (id of {} chars) with inbound h={}", r.id.len(), r.inbound_h),
                ),
                None => me.log("verbose", "fresh session: no resume id".into()),
            }
            let mut stream = Stream::new(framing, cfg.domain.clone(), cfg.creds.clone())
                .with_mode(cfg.mode)
                // Direct TLS and wss:// are encrypted before the first XMPP
                // byte; the stream has no other way to know, and gets it
                // wrong in the unsafe direction if it guesses.
                .with_encrypted(encrypted)
                .with_allow_plain(cfg.allow_plain);
            if let Some(r) = &cfg.resource {
                stream = stream.with_resource(r.clone());
            }
            if let Some(id) = &cfg.user_agent_id {
                stream = stream.with_user_agent(id.clone());
            }
            if let Some(d) = &cfg.device_name {
                stream = stream.with_device(d.clone());
            }
            if let Some(s) = &cfg.software {
                stream = stream.with_software(s.clone());
            }
            if let Some(m) = &cfg.fast_request_mechanism {
                stream = stream.with_fast_request(m.clone());
            }
            stream.set_console(me.tapping());
            stream = stream.with_oauth_discover(cfg.oauth_discover).with_csi_inactive(!me.active);
            c.received_h = resume.as_ref().map(|r| r.inbound_h).unwrap_or(0);
            if let Some(r) = resume {
                stream = stream.with_resume(r);
            }
            c.stream = Some(stream);
            c.encrypted = encrypted;
            c.framed = framing == Framing::Framed;
            c.last_read = now;
            c.last_wall = wall;
            c.last_mono = now;
        });
    }

    /// A connection ended. Keeps what a resume needs, cuts the transport,
    /// and runs the retry policy.
    fn end(&mut self, (kind, reason, condition): Ended) {
        let Some(mut c) = self.conn.take() else { return };
        let relink = c.relink;
        // A silent probe is the one death recovery follows at once.
        if c.probe_failed {
            self.redial_now = true;
        }
        if let Some(s) = c.stream.as_mut() {
            // Keep what a resume needs. Only a stream that settled the
            // question -- got as far as Ready, or was told `<failed/>` --
            // has an answer worth taking: one that died between the socket
            // and `<resumed/>` has `None`, and the session it was resuming
            // is still alive on the server, waiting for the next attempt.
            // A refused resume that never reached Ready keeps nothing: the
            // old id is dead, and the fresh stream's own `<enabled id>` was
            // never accepted (on_ready refused its JID or its count) -- kept,
            // the next dial would resume it past the JID check.
            if c.ready {
                self.sm.id = s.resume_id().map(str::to_owned);
            } else if s.resume_refused() {
                self.sm.id = None;
            }
            // A failure may have left a `<stream:error/>` of ours in the
            // buffer (a handled count too high); it gets one try at the
            // wire, and whether that try succeeds changes nothing.
            for frame in s.take_frames() {
                self.write(frame);
            }
        }
        self.io.push_back(Output::Shutdown { polite: false });

        let now = self.now;
        self.last_error = Some(reason.clone());
        let auto = self.config.as_ref().map(|c| c.auto_reconnect).unwrap_or(false);
        // Taken in every arm: a flag left behind by a path that does not
        // redial (no auto-reconnect, an auth failure) would skip the backoff
        // of the next transport failure after the host turned auto-reconnect
        // on.
        let at_once = std::mem::take(&mut self.redial_now);
        let what = match kind {
            Kind::Auth => "authentication",
            Kind::Transport => "transport",
        };
        let ended_line = format!("connection ended ({what}): {reason}");
        match kind {
            Kind::Auth => {
                self.event(Event::AuthError { reason, condition, relink });
                self.set_state("disconnected");
                self.log("debug", ended_line);
            }
            Kind::Transport if auto && !self.online => {
                // The host said there is no network: not a failure to count
                // or to announce, a wait for the host's next word
                // (LIVENESS.md §9.2.1). The timer is the hedge against a
                // host that was wrong.
                let hedge = self.offline_retry();
                self.next_attempt = Some(now + hedge);
                self.dial_started = None;
                self.set_state("offline");
                self.log("debug", ended_line);
                self.log(
                    "info",
                    format!("no network: waiting for the host, a dial of our own in {}ms", hedge.as_millis()),
                );
            }
            Kind::Transport if auto => {
                let backoff = self.config.as_ref().map(|c| c.backoff.clone()).unwrap_or_default();
                let idx = (self.attempt as usize).min(backoff.len().saturating_sub(1));
                // A dial that failed as soon as it started (no route, no
                // resolver, a refused port) is a network that is not there
                // yet; the schedule's long entries are for a server that
                // does not answer (LIVENESS.md §9.2.3).
                let fast = self.dial_started.is_some_and(|t0| now.duration_since(t0) < FAST_FAILURE);
                let delay = if at_once {
                    Duration::ZERO
                } else {
                    let entry = backoff.get(idx).copied().unwrap_or(Duration::from_secs(5));
                    if fast && (self.active || self.attempt < FAST_FAILURE_ATTEMPTS) {
                        entry.min(FAST_FAILURE_WAIT)
                    } else {
                        entry
                    }
                };
                self.attempt += 1;
                self.next_attempt = Some(now + delay);
                let line = if at_once {
                    format!("reconnect attempt {} now", self.attempt)
                } else {
                    format!("reconnect attempt {} in {}ms", self.attempt, delay.as_millis())
                };
                // The delay goes with the error, so a host hears "why" and
                // "how long" in one breath before the state says `waiting`;
                // the log lines follow the events they describe. A redial
                // that follows at once says `connecting` instead, before the
                // dial, so the UI's word is right within the second
                // (LIVENESS.md §3).
                self.event(Event::ConnError { reason, condition, retry_in: delay });
                self.set_state(if at_once { "connecting" } else { "waiting" });
                self.log("debug", ended_line);
                self.log("info", line);
            }
            Kind::Transport => {
                self.event(Event::Disconnected { reason, condition });
                self.set_state("disconnected");
                self.log("debug", ended_line);
            }
        }
    }

    /// The shell cannot arm a timer. A dial with no watchdog is one with no
    /// bound the host asked for: a target that swallows SYNs would be waited
    /// on for as long as the OS cares to. A `waiting` with no timer is a
    /// wait that never ends. Both are said, so the host knows the next
    /// connect is its own to make.
    fn no_timer(&mut self, reason: String) {
        if self.conn.as_ref().is_some_and(|c| !c.ready) {
            self.end((Kind::Transport, format!("cannot start the connect watchdog: {reason}"), None));
        } else if self.conn.is_none() && WAITS.contains(&self.state) {
            self.next_attempt = None;
            self.event(Event::Disconnected {
                reason: format!("cannot schedule the reconnect: {reason}"),
                condition: None,
            });
            self.set_state("disconnected");
        }
    }

    /// Close politely and stop retrying. The resume id is dropped -- a closed
    /// stream cannot be resumed -- but unacknowledged and pending stanzas are
    /// kept for the next fresh session. One `State("disconnected")` is
    /// delivered and nothing more for this connection, beside what the host
    /// must still hear of what happened before the close: the credential
    /// events (`FastTokenIssued`, `FastTokenUsed`, `FastTokenRejected`,
    /// `OAuthTokenRejected`) and the `Acked`s already queued stay queued,
    /// ahead of it. A rotated token the host never drained would leave its
    /// store a token behind the server's, and an ack it never heard a
    /// stanza unconfirmed for ever.
    fn close(&mut self) {
        if let Some(mut c) = self.conn.take() {
            match c.stream.as_mut() {
                Some(s) => {
                    // The footer, then the shell keeps the socket long
                    // enough to send it and hear the server's, and shuts it
                    // down itself.
                    s.close();
                    for frame in s.take_frames() {
                        self.write(frame);
                    }
                    self.io.push_back(Output::Shutdown { polite: true });
                }
                None => self.io.push_back(Output::Shutdown { polite: false }),
            }
        }
        self.sm.id = None;
        self.attempt = 0;
        self.next_attempt = None;
        self.redial_now = false;
        // Silence means silence: what was queued and not yet drained is
        // about a connection the host has just declared over -- except
        // what changes the host's own records, which outlive it.
        self.events.retain(|e| {
            matches!(
                e,
                Event::FastTokenIssued { .. }
                    | Event::FastTokenUsed { .. }
                    | Event::FastTokenRejected { .. }
                    | Event::OAuthTokenRejected { .. }
                    | Event::Acked(_)
            )
        });
        self.set_state("disconnected");
    }

    /// Drop the connection *without* a stream footer and stop retrying, so
    /// the server keeps the XEP-0198 session and delivers to it again once
    /// `Connect` resumes it. The resume id, the unacknowledged queue and the
    /// pending queue are all kept; a scheduled reconnect is cancelled. Queued
    /// events stay too: a stanza the host has not seen yet is not this
    /// connection's business to forget. Whether there was anything to
    /// suspend.
    fn suspend(&mut self) -> bool {
        if matches!(self.state, "disconnected" | "suspended") {
            return false;
        }
        // No footer, so the server sees a loss and hibernates the session
        // instead of ending it.
        self.abandon();
        self.attempt = 0;
        self.next_attempt = None;
        self.redial_now = false;
        self.set_state("suspended");
        self.log("debug", "suspended: the socket is dropped, the server keeps the session".into());
        true
    }

    /// The host's network changed (see `Runner::network_changed`).
    fn network_changed(&mut self) -> bool {
        let live_sm = self.conn.as_ref().is_some_and(|c| c.ready && c.stream.as_ref().is_some_and(Stream::sm_enabled));
        match self.state {
            "disconnected" | "suspended" => false,
            "connected" if live_sm => {
                self.log("debug", "network changed: probing the connection with <r/>".into());
                self.probe();
                true
            }
            "connecting" | "authenticating" | "binding" if self.young_dial() => {
                // The dial under way is the one this signal would start; a
                // phone waking up says so several times over (the screen,
                // the network, the app), and restarting it each time is how
                // a connect never finishes.
                self.log("debug", "network changed: a dial is already under way".into());
                false
            }
            _ => {
                // The wait is over, whatever it was waiting for -- `offline`
                // included: a host that says only this much still gets its
                // reconnect (LIVENESS.md §9.2.1). A connected stream without
                // stream management cannot be probed, so it is re-dialled.
                self.attempt = 0;
                self.next_attempt = None;
                self.log("debug", "network changed: redialling now".into());
                self.dial();
                true
            }
        }
    }

    /// The host says whether there is a network (LIVENESS.md §9; see
    /// `Runner::set_online`).
    fn set_online(&mut self, online: bool) -> bool {
        let was = self.online;
        self.online = online;
        let live_sm = self.conn.as_ref().is_some_and(|c| c.ready && c.stream.as_ref().is_some_and(Stream::sm_enabled));
        match (online, self.state) {
            (_, "disconnected" | "suspended") => false,
            (true, "connected") if !was && live_sm => {
                self.log("debug", "network back: probing the connection with <r/>".into());
                self.probe();
                true
            }
            (true, "connected") => false,
            (true, "connecting" | "authenticating" | "binding") if self.young_dial() => {
                self.log("debug", "network back: a dial is already under way".into());
                false
            }
            (true, _) => {
                self.attempt = 0;
                self.next_attempt = None;
                self.log("debug", "network back: redialling now".into());
                self.dial();
                true
            }
            (false, "connected") if live_sm => {
                // Probed rather than dropped: a host's "no network" can be
                // a route that changed under a socket that is fine, and one
                // round trip settles it. A silent probe ends the connection
                // into `offline`, since `online` is false by then.
                self.log("debug", "no network, says the host: probing the connection with <r/>".into());
                self.probe();
                true
            }
            (false, "offline") => false,
            (false, _) => {
                // A dial or a wait with no network under it: abandoned for
                // `offline`. Like `suspend`, but the host has not said stop,
                // so the hedge timer runs.
                self.abandon();
                self.attempt = 0;
                self.redial_now = false;
                self.dial_started = None;
                let hedge = self.offline_retry();
                self.next_attempt = Some(self.now + hedge);
                self.set_state("offline");
                self.log(
                    "info",
                    format!("no network, says the host: holding the session, a dial of our own in {}ms", hedge.as_millis()),
                );
                true
            }
        }
    }

    /// Ask the server for `<a/>` and give up on the connection if no byte
    /// comes within the probe grace: the network changed under us and the
    /// socket may be dead without saying so. One probe at a time.
    fn probe(&mut self) {
        let now = self.now;
        let grace = probe_grace(self.cfg(), self.srtt);
        self.with_conn(|me, c| {
            if let Some(s) = c.stream.as_mut() {
                if c.ready && s.sm_enabled() && c.probe.is_none() {
                    me.log("verbose", format!("probe: <r/> sent, {}ms to answer", grace.as_millis()));
                    s.request_ack();
                    // It asks about every stanza sent before it too.
                    c.unrequested = None;
                    c.probe = Some(now);
                }
            }
        });
    }

    // -----------------------------------------------------------------------
    // Bytes in

    fn on_bytes(&mut self, bytes: &[u8]) {
        let now = self.now;
        let fed = self
            .with_conn(|me, c| {
                let Some(s) = c.stream.as_mut() else { return false };
                c.last_read = now;
                // Bytes from the server are a live server, whatever they
                // carry: a probe sent while an archive page was streaming in
                // must not read the page's length as silence (LIVENESS.md
                // §7a). The acks our own stanzas wait for keep their own
                // clock.
                if let Some(t0) = c.probe.take() {
                    me.note_rtt(now.duration_since(t0));
                }
                s.feed(bytes);
                true
            })
            .unwrap_or(false);
        if fed {
            self.poll_stream();
        }
    }

    fn poll_stream(&mut self) {
        loop {
            let Some(mut c) = self.conn.take() else { return };
            let Some(s) = c.stream.as_mut() else {
                self.conn = Some(c);
                return;
            };
            let polled = s.poll();
            if self.tapping() {
                self.console_in(s);
            }
            if let Some(count) = s.take_fast_count() {
                // The token went out with this count: the next one counts
                // on from it, on a redial of ours or the host's next process
                // -- the token presented, which the config may have
                // replaced since the dial.
                let token = s.presented_fast_token().map(|t| t.token.clone()).unwrap_or_default();
                if let Some(t) = self
                    .config
                    .as_mut()
                    .and_then(|c| c.creds.fast_token.as_mut())
                    .filter(|t| t.token == token)
                {
                    t.count = Some(count);
                    // Asked once: a redial must not invalidate its successor.
                    t.invalidate = false;
                }
                self.event(Event::FastTokenUsed { count, token });
            }
            // Most negotiation steps produce no event, so the phase is read
            // after every poll, not only when one surfaces.
            let name = match s.state() {
                stream::State::Authenticating => Some("authenticating"),
                stream::State::Binding | stream::State::EnablingSm => Some("binding"),
                _ => None,
            };
            if name.is_some() && name != c.last_state {
                c.last_state = name;
                if let Some(n) = name {
                    self.set_state(n);
                    self.log("verbose", format!("negotiation: {n}"));
                }
            }
            let outcome = match polled {
                Ok(Some(ev)) => self.on_stream_event(&mut c, ev),
                Ok(None) => Ok(true),
                Err(Error::SeeOtherHost(to)) => {
                    self.conn = Some(c);
                    self.follow_redirect(to, false);
                    return;
                }
                Err(Error::SeeOtherUri(to)) => {
                    self.conn = Some(c);
                    self.follow_redirect(to, true);
                    return;
                }
                Err(e) => Err(classify(e)),
            };
            self.conn = Some(c);
            match outcome {
                Ok(true) => return,
                Ok(false) => {}
                Err(e) => {
                    self.end(e);
                    return;
                }
            }
        }
    }

    /// `Ok(true)` when nothing more can come of this poll.
    fn on_stream_event(&mut self, c: &mut Conn, ev: StreamEvent) -> Result<bool, Ended> {
        let Some(s) = c.stream.as_mut() else { return Ok(true) };
        match ev {
            StreamEvent::UpgradeTls => {
                self.io.push_back(Output::UpgradeTls);
                // Nothing to poll until the shell has wrapped the socket
                // and the restart header has gone out.
                return Ok(true);
            }
            StreamEvent::Ready { jid, resumed } => {
                self.on_ready(c, jid, resumed)?;
            }
            StreamEvent::FastTokenIssued { token, expiry, mechanism } => {
                let mut t = FastToken::new(token.clone(), mechanism.clone());
                t.count = Some(0);
                t.expiry = expiry.clone();
                // The token this login presented with `invalidate` is gone
                // now that it has worked: the new one is all there is.
                let spent = s.presented_fast_token().filter(|p| p.invalidate).map(|p| p.token.clone());
                let stored = self.config.as_ref().and_then(|c| c.creds.fast_token.as_ref()).map(|t| t.token.clone());
                if spent.is_some() && spent == stored {
                    self.log("debug", format!("FAST token issued for {mechanism}, replacing the one invalidated"));
                    if let Some(cfg) = self.config.as_mut() {
                        cfg.creds.fast_token = Some(t);
                    }
                    self.issued = None;
                } else {
                    // Not presented until the host has stored it: the
                    // token stored before stays good on the server until
                    // this one is used (the module docs' FAST tokens).
                    self.log("debug", format!("FAST token issued for {mechanism}; presented once the host has stored it"));
                    self.issued = Some(t);
                }
                self.event(Event::FastTokenIssued { token, expiry, mechanism });
            }
            StreamEvent::FastTokenRejected { condition, token } => {
                let cfg = self.config.as_ref();
                let held = cfg
                    .and_then(|c| c.creds.fast_token.as_ref())
                    .is_some_and(|t| t.token == token);
                let sole = cfg.is_some_and(|c| c.creds.password.is_empty() && c.creds.oauth().is_none());
                if held && sole && condition != "invalidated" {
                    // The account's only credential. The stream ends with
                    // the refusal; the token is kept -- a server that was
                    // wrong for a moment must not cost the device its only
                    // way in -- and the auth error says to link again.
                    self.log("debug", format!("FAST token refused: {condition}; it is the only credential, kept"));
                    c.relink = true;
                } else {
                    self.log("debug", format!("FAST token refused: {condition}"));
                    // Dead, so no redial presents it again -- that token,
                    // not one the host has configured since.
                    if held {
                        if let Some(cfg) = self.config.as_mut() {
                            cfg.creds.fast_token = None;
                        }
                    }
                    self.event(Event::FastTokenRejected { condition: Some(condition), token: Some(token) });
                }
            }
            StreamEvent::OAuthTokenRejected { condition } => {
                self.log("debug", format!("OAuth token refused: {condition}"));
                // Dead, as a refused FAST token is.
                if let Some(cfg) = self.config.as_mut() {
                    cfg.creds.oauth_token = None;
                }
                self.event(Event::OAuthTokenRejected { condition });
            }
            StreamEvent::OAuthDiscovery { url, scope } => {
                self.event(Event::OAuthDiscovery { url, scope });
            }
            StreamEvent::Stanza(stanza) => {
                if c.ping_id.is_some() && is_ping_answer(&stanza, c.ping_id.as_deref(), &self.cfg().domain) {
                    // The keepalive's own answer: the bytes already said the
                    // server is alive, and the host never asked.
                    c.ping_id = None;
                    return Ok(false);
                }
                let h = if self.cfg().mode == Mode::Client { s.inbound_h() } else { 0 };
                c.received_h = h;
                let host_h = self.sm.base_h.wrapping_add(h);
                self.sm.delivered_h = host_h;
                self.event(Event::Stanza { h: host_h, stanza });
            }
            StreamEvent::Acked(h) => {
                // Whatever it answers, an `<a/>` is a live server -- and one
                // round trip measured, for the probe grace.
                if let Some(t0) = c.probe.take().or(c.ack_due.take()) {
                    self.note_rtt(self.now.duration_since(t0));
                }
                c.ack_due = None;
                let acked = pop_acked(&mut self.sm, h);
                if !acked.is_empty() {
                    self.event(Event::Acked(acked));
                }
                self.flush_pending(c)?;
            }
            StreamEvent::AckRequested => {
                c.r_pending = true;
                Self::release_acks(&self.sm, c);
            }
            StreamEvent::Closed => {
                return Err((Kind::Transport, "stream closed by the server".into(), None));
            }
        }
        Ok(false)
    }

    fn on_ready(&mut self, c: &mut Conn, jid: Option<Jid>, resumed: bool) -> Result<(), Ended> {
        let cfg = self.cfg().clone();
        let Some(s) = c.stream.as_mut() else { return Ok(()) };
        // A fresh bind must be for the account we asked for. A server that
        // hands back someone else's JID is not one to keep talking to.
        if cfg.mode == Mode::Client && !resumed {
            let want = format!("{}@{}", cfg.creds.username, cfg.domain).to_lowercase();
            let got = jid.as_ref().map(|j| j.to_bare().to_string().to_lowercase());
            if got.as_deref() != Some(want.as_str()) {
                return Err((Kind::Auth, "Server bound an unexpected JID".into(), None));
            }
        }
        // Every h the server reports for the old stream goes through here:
        // the one on <resumed/>, or the one a <failed/> carried before the
        // fresh bind (§5). Trimming the queue anywhere else would drop
        // stanzas without confirming them; ignoring the count would resend
        // what the server already had.
        let old_h = if resumed { Some(s.outbound_h()) } else { s.resume_failed_h() };
        if let Some(h) = old_h {
            let ahead = h.wrapping_sub(self.sm.sent_h);
            if ahead != 0 && ahead < 0x8000_0000 {
                // More than was ever sent on that session (XEP-0198 §4): a
                // count nothing can be confirmed by. The queue is left whole
                // and the id dropped -- the next connection binds afresh and
                // replays it all, which costs the server duplicates it can
                // recognise (XEP-0359) and costs no message.
                self.sm.id = None;
                let sent = self.sm.sent_h;
                return Err(classify(s.fail_handled_count_too_high(h, sent)));
            }
        }
        c.ready = true;
        c.resumed = resumed;
        self.sm.id = s.resume_id().map(str::to_owned);
        self.attempt = 0;
        self.last_error = None;
        if let Some(j) = &jid {
            self.sm.bound_jid = Some(j.clone());
        }
        // A fresh session counts from zero, both ways; the host's count does
        // not.
        if !resumed {
            self.sm.base_h = self.sm.delivered_h;
            self.sm.sent_h = 0;
        }
        let acked = match old_h {
            Some(h) => pop_acked(&mut self.sm, h),
            None => Vec::new(),
        };
        if !acked.is_empty() {
            self.event(Event::Acked(acked));
        }
        let replay: Vec<Element> = self.sm.unacked.drain(..).map(|(_, el)| el).collect();
        let effective_jid = if resumed { self.sm.bound_jid.clone() } else { jid };
        // Unacked stanzas first, then what the host queued while we were
        // not ready. Both go through `send_stanza` so they are counted and
        // tracked afresh -- as many as the SM window holds, the rest as
        // the server's `<a/>`s free room.
        self.pending.splice(0..0, replay);
        self.flush_pending(c)?;
        let Some(s) = c.stream.as_mut() else { return Ok(()) };
        // The replay is asked about at once, not after `R_DELAY`: it is
        // what the server is to confirm before anything else.
        if c.unrequested.is_some() && s.sm_enabled() {
            s.request_ack();
            c.unrequested = None;
            c.ack_due.get_or_insert(self.now);
        }
        // XEP-0352 is per stream on the server's side, and a resumed
        // session keeps whatever the old stream last said. A fresh stream
        // starts active, or inactive when Bind 2 said `<inactive/>` inside
        // the bind (the host was inactive when the stream was opened); what
        // the server holds and the host wants differ only then, and
        // whatever differs, or a resume, is said now, before the host hears
        // Ready.
        let said_inactive = !resumed && s.inline_enabled().iter().any(|f| f == stream::NS_CSI);
        let say_csi = resumed || self.active == said_inactive;
        // Said at once when the server's own features offered it; held
        // `R_DELAY` while the features are still the SASL2 offer's Bind 2
        // list, which a server may advertise without taking the nonza
        // (Prosody's community mod_sasl2_bind2 without mod_csi answers
        // unsupported-stanza-type, and the stream is gone). Prosody sends
        // its features right after `<success/>`, so they decide; ejabberd
        // sends none and the word goes when the delay is up.
        let hold_csi = say_csi && s.features_provisional();
        if say_csi && !hold_csi {
            s.set_csi(self.active);
        }
        let line = format!(
            "ready as {} ({}); sm {}, encrypted {}, features: {}",
            effective_jid.as_ref().map(ToString::to_string).unwrap_or_else(|| "(no jid)".into()),
            if resumed { "resumed" } else { "fresh bind" },
            if s.sm_enabled() { "on" } else { "off" },
            if c.encrypted { "yes" } else { "no" },
            s.features().join(" ")
        );
        let (features, inline) = (s.features().to_vec(), s.inline_enabled().to_vec());
        if hold_csi {
            c.csi_due = Some(self.now);
        }
        self.set_state("connected");
        self.event(Event::Ready { jid: effective_jid, resumed, features, inline });
        self.log("info", line);
        Ok(())
    }

    /// Send what `pending` holds on a ready stream, oldest first, up to
    /// `max_unacked` unacknowledged; the rest waits for the next `<a/>`.
    /// Without the window a queue longer than the cap (a long offline spell,
    /// or a replay on top of one) ended the connection at the first stanza
    /// past it and lost every one behind it, and a fresh bind tripped it
    /// again on every redial.
    fn flush_pending(&mut self, c: &mut Conn) -> Result<(), Ended> {
        let Some(s) = c.stream.as_ref() else { return Ok(()) };
        if !c.ready || self.pending.is_empty() {
            return Ok(());
        }
        let room = if s.sm_enabled() { self.max_unacked.saturating_sub(self.sm.unacked.len()) } else { usize::MAX };
        let n = room.min(self.pending.len());
        let batch: Vec<Element> = self.pending.drain(..n).collect();
        for el in batch {
            self.send_stanza(c, el)?;
        }
        Ok(())
    }

    fn send_stanza(&mut self, c: &mut Conn, el: Element) -> Result<(), Ended> {
        let Some(s) = c.stream.as_mut() else {
            self.pending.push(el);
            return Ok(());
        };
        if !c.ready {
            self.pending.push(el);
            return Ok(());
        }
        s.send(&el);
        let (first, n) = c.unrequested.unwrap_or((self.now, 0));
        c.unrequested = Some((first, n.saturating_add(1)));
        if s.sm_enabled() {
            // `seq` is the server's numbering, what its next `h` names; the
            // session's count of what it sent is the stream's total, which a
            // resume does not rewind.
            let seq = s.outbound_h();
            self.sm.sent_h = s.sent_count();
            self.sm.unacked.push_back((seq, el));
            if self.sm.unacked.len() > self.max_unacked {
                return Err((
                    Kind::Transport,
                    format!("SM queue full: {} unacknowledged stanzas", self.sm.unacked.len()),
                    None,
                ));
            }
        }
        Ok(())
    }

    /// Send an `<a/>` if one is owed for what the host has released.
    fn release_acks(sm: &SmState, c: &mut Conn) {
        let Some(s) = c.stream.as_mut() else { return };
        if !s.sm_enabled() {
            return;
        }
        let durable_h = session_durable_h(sm);
        let moved = c.last_acked != Some(durable_h);
        if c.r_pending || (c.ack_owed && moved) {
            s.send_ack(durable_h);
            c.last_acked = Some(durable_h);
            c.r_pending = false;
            // Answered short: owe another once the rest is durable.
            c.ack_owed = durable_h != c.received_h;
        }
    }

    /// One round-trip sample into the smoothed value, which outlives the
    /// connection.
    fn note_rtt(&mut self, sample: Duration) {
        self.srtt = Some(smooth_rtt(self.srtt, sample));
    }

    // -----------------------------------------------------------------------
    // Time

    fn on_tick(&mut self) {
        let now = self.now;
        let wall = self.wall;
        // A tick where the wall clock ran ahead of the monotonic one is a
        // process that was asleep; the socket under it is whatever the
        // network left of it, so it is treated as a network change -- a
        // probe when connected, a redial while negotiating (with the
        // young-dial rule, since the dial itself may be what just woke up).
        let jumped = self
            .with_conn(|_, c| {
                let jumped = c.opened() && clock_jumped((c.last_wall, c.last_mono), (wall, now));
                if jumped {
                    c.last_read = now;
                }
                c.last_wall = wall;
                c.last_mono = now;
                jumped
            })
            .unwrap_or(false);
        if jumped {
            self.log("debug", "the clock jumped: the process slept; treating it as a network change".into());
            self.network_changed();
        }
    }

    /// After every input: what the connection owes the wire, the deadlines
    /// that have passed, the redial that is due, and the soonest deadline
    /// left for the shell.
    fn settle(&mut self) {
        let now = self.now;
        if let Some(cfg) = self.config.clone() {
            let srtt = self.srtt;
            let expired = self.with_conn(|me, c| {
                let r_due = r_due(c, now);
                let Some(s) = c.stream.as_mut() else { return None };
                if s.sm_enabled() && r_due {
                    s.request_ack();
                    c.unrequested = None;
                    c.ack_due.get_or_insert(now);
                }
                // The CSI word Ready held back (`csi_due`): the features the
                // server sent since, if any, have replaced the Bind 2 list by
                // now, and `set_csi` says nothing to one that offers no CSI.
                if c.csi_due.is_some_and(|t0| now.duration_since(t0) >= R_DELAY) {
                    c.csi_due = None;
                    s.set_csi(me.active);
                }
                // The idle keepalive: nothing read for `ping_interval` on a
                // ready stream with nothing else outstanding, and an `<r/>`
                // goes out as a probe -- or, on a client stream without
                // stream management, an XEP-0199 ping to the server, under
                // the same grace. Not under `ack_timeout`: a link that has
                // been silent that long and cannot answer one byte in a
                // second is gone.
                if keepalive_due(&cfg, c) && now.duration_since(c.last_read) >= cfg.ping_interval {
                    let Some(s) = c.stream.as_mut() else { return None };
                    let what = if s.sm_enabled() {
                        s.request_ack();
                        c.unrequested = None;
                        "<r/>"
                    } else {
                        me.pings += 1;
                        let id = format!("tacky-keepalive-{}", me.pings);
                        s.send(&ping(&id, &cfg.domain));
                        c.ping_id = Some(id);
                        "an XEP-0199 ping"
                    };
                    me.log(
                        "verbose",
                        format!(
                            "keepalive: nothing read for {}ms, {what} sent, {}ms to answer",
                            cfg.ping_interval.as_millis(),
                            probe_grace(&cfg, srtt).as_millis()
                        ),
                    );
                    c.probe = Some(now);
                }
                Self::release_acks(&me.sm, c);
                let Some(s) = c.stream.as_mut() else { return None };
                if c.resume_asked.is_none() && !c.ready && s.resume_sent() {
                    c.resume_asked = Some(now);
                    me.log(
                        "verbose",
                        format!("<resume/> sent, {}ms for the server to answer", cfg.resume_timeout.as_millis()),
                    );
                }
                for frame in s.take_frames() {
                    me.write(frame);
                }
                let resume_due = c.resume_asked.filter(|_| !c.ready && !s.resume_refused() && !cfg.resume_timeout.is_zero());
                if resume_due.is_some_and(|t0| now.duration_since(t0) >= cfg.resume_timeout) {
                    // The server had its chance to answer the resume; the
                    // session it may still hold is given up for a fresh bind
                    // now, not after a backoff (LIVENESS.md §2.2). What it
                    // queued comes back through the catch-up.
                    me.sm.id = None;
                    me.redial_now = true;
                    return Some((
                        Kind::Transport,
                        format!(
                            "resume timed out after {}ms: no <resumed/> or <failed/> (the id is dropped)",
                            cfg.resume_timeout.as_millis()
                        ),
                        None,
                    ));
                }
                if c.probe.is_some_and(|t0| now.duration_since(t0) >= probe_grace(&cfg, srtt)) {
                    c.probe_failed = true;
                    return Some((
                        Kind::Transport,
                        format!(
                            "no answer from the server within {}ms of a probe (a network change or the keepalive)",
                            probe_grace(&cfg, srtt).as_millis()
                        ),
                        None,
                    ));
                }
                if c.ack_due.is_some_and(|t0| now.duration_since(t0) >= cfg.ack_timeout) {
                    return Some((
                        Kind::Transport,
                        format!("no ack from the server within {}ms of an ack request", cfg.ack_timeout.as_millis()),
                        None,
                    ));
                }
                None
            });
            if let Some(Some(ended)) = expired {
                self.end(ended);
            }
            // The connect watchdog, opened or not: until Ready.
            let stuck = self
                .conn
                .as_ref()
                .filter(|c| !c.ready)
                .and_then(|c| c.dial_deadline.map(|due| (due, c.resuming)))
                .filter(|(due, _)| now >= *due);
            if let Some((_, resuming)) = stuck {
                // The resume id is kept: the socket, TLS or SASL was what
                // did not finish, and the server still holds the session.
                let held = if resuming { " (the resume id is kept)" } else { "" };
                self.end((
                    Kind::Transport,
                    format!("connect timed out after {}ms{held}", cfg.connect_timeout.as_millis()),
                    None,
                ));
            }
        }
        // The reconnect timer: due, and the state still one that waits.
        if self.conn.is_none() && self.next_attempt.is_some_and(|due| now >= due) && WAITS.contains(&self.state) {
            self.dial();
        }
        if let Some(due) = self.soonest() {
            self.io.push_back(Output::Sleep(due.saturating_duration_since(now)));
        }
    }

    /// Whatever ends soonest of the deadlines the session is under.
    fn soonest(&self) -> Option<Instant> {
        let cfg = self.config.as_ref()?;
        let mut due: Option<Instant> = None;
        let mut note = |t: Option<Instant>| {
            if let Some(t) = t {
                due = Some(due.map_or(t, |d| d.min(t)));
            }
        };
        if let Some(c) = &self.conn {
            if !c.ready {
                note(c.dial_deadline);
            }
            if let Some(s) = &c.stream {
                if !c.ready && !s.resume_refused() && !cfg.resume_timeout.is_zero() {
                    note(c.resume_asked.map(|t0| t0 + cfg.resume_timeout));
                }
                note(c.probe.map(|t0| t0 + probe_grace(cfg, self.srtt)));
                note(c.ack_due.map(|t0| t0 + cfg.ack_timeout));
                note(c.csi_due.map(|t0| t0 + R_DELAY));
                if s.sm_enabled() {
                    note(c.unrequested.map(|(t0, _)| t0 + R_DELAY));
                }
                if keepalive_due(cfg, c) {
                    note(Some(c.last_read + cfg.ping_interval));
                }
            }
        } else if WAITS.contains(&self.state) {
            note(self.next_attempt);
        }
        due
    }
}

/// The endpoint a `<see-other-host/>` names, read against the one it
/// replaces: `host`, `host:port` or `[v6]:port`. The kind stays -- a
/// STARTTLS endpoint (or a domain looked up, whose targets were dialled
/// with STARTTLS or direct TLS alike) goes to 5222 when no port is named,
/// as RFC 6120 §4.9.3.19 says, and a direct TLS one keeps its own port.
fn redirect_host(current: &Endpoint, to: &str) -> Result<Endpoint, String> {
    let (host, port) = split_host_port(to)?;
    Ok(match current {
        Endpoint::DirectTls { port: p, .. } => Endpoint::DirectTls { host, port: port.unwrap_or(*p) },
        Endpoint::WebSocket { .. } => {
            return Err("a WebSocket endpoint is redirected with see-other-uri".to_owned());
        }
        Endpoint::StartTls { .. } | Endpoint::Srv => Endpoint::StartTls { host, port: port.unwrap_or(5222) },
    })
}

fn split_host_port(s: &str) -> Result<(String, Option<u16>), String> {
    let s = s.trim();
    let (host, port) = if let Some(rest) = s.strip_prefix('[') {
        let (h, after) = rest.split_once(']').ok_or("an IPv6 literal without its closing bracket")?;
        h.parse::<std::net::Ipv6Addr>().map_err(|_| format!("{h:?} is not an IPv6 address"))?;
        let port = match after {
            "" => None,
            p => Some(p.strip_prefix(':').ok_or("text after the IPv6 literal")?),
        };
        (h, port)
    } else {
        match s.split_once(':') {
            Some((h, p)) if !p.contains(':') => (h, Some(p)),
            Some(_) => return Err("an IPv6 literal must be in brackets".to_owned()),
            None => (s, None),
        }
    };
    let valid = !host.is_empty()
        && host.len() <= 253
        && (s.starts_with('[') || host.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '.' | '_')));
    if !valid {
        return Err(format!("{host:?} is not a host name"));
    }
    let port = match port {
        None => None,
        Some(p) => match p.parse::<u16>() {
            Ok(n) if n != 0 => Some(n),
            _ => return Err(format!("{p:?} is not a port")),
        },
    };
    Ok((host.to_owned(), port))
}

/// The endpoint a `<close see-other-uri/>` names (RFC 7395 §3.6.1): a
/// `ws://` or `wss://` URI, and from an encrypted stream only `wss://`.
fn redirect_uri(to: &str, encrypted: bool) -> Result<Endpoint, String> {
    let to = to.trim();
    let secure = to.starts_with("wss://");
    if !secure && !to.starts_with("ws://") {
        return Err("not a ws:// or wss:// URI".to_owned());
    }
    if encrypted && !secure {
        return Err("it would move an encrypted stream to an unencrypted one".to_owned());
    }
    if to.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return Err("the URI has spaces or control characters in it".to_owned());
    }
    Ok(Endpoint::WebSocket { url: to.to_owned() })
}

/// Whether the `<r/>` for the stanzas sent since the last one is due: the
/// first of them went out `R_DELAY` ago, or `R_BATCH` of them have.
fn r_due(c: &Conn, now: Instant) -> bool {
    c.unrequested.is_some_and(|(t0, n)| n >= R_BATCH || now.duration_since(t0) >= R_DELAY)
}

/// Whether the idle keepalive may run on this connection: ready, nothing
/// else outstanding, an interval set, and something to probe with -- `<r/>`
/// under stream management, else an XEP-0199 ping on a client stream (a
/// component or a bare stream has no session with the server to ping).
fn keepalive_due(cfg: &Config, c: &Conn) -> bool {
    c.ready
        && c.probe.is_none()
        && c.ack_due.is_none()
        && !cfg.ping_interval.is_zero()
        && (c.stream.as_ref().is_some_and(Stream::sm_enabled) || cfg.mode == Mode::Client)
}

/// `<iq type='get'><ping xmlns='urn:xmpp:ping'/></iq>` to the server.
fn ping(id: &str, domain: &str) -> Element {
    Element::builder("iq", crate::NS_CLIENT)
        .attr(nc("type"), "get")
        .attr(nc("id"), id)
        .attr(nc("to"), domain)
        .append(Element::builder("ping", "urn:xmpp:ping").build())
        .build()
}

fn nc(name: &'static str) -> rxml::NcName {
    rxml::NcName::try_from(name.to_owned()).unwrap_or_else(|_| unreachable!("{name} is an NcName"))
}

/// The server's answer to the keepalive's ping: an iq result or error with
/// its id, from the server (or from nobody, which on a client stream is the
/// server too). Any other sender's stanza with that id is the host's.
fn is_ping_answer(el: &Element, id: Option<&str>, domain: &str) -> bool {
    el.name() == "iq"
        && matches!(el.attr("type"), Some("result" | "error"))
        && el.attr("id") == id
        && el.attr("from").is_none_or(|f| f.eq_ignore_ascii_case(domain))
}

/// Every stanza the server's `h` confirms, oldest first, off the queue.
fn pop_acked(sm: &mut SmState, h: u32) -> Vec<Element> {
    let mut acked = Vec::new();
    while let Some((seq, _)) = sm.unacked.front() {
        if h.wrapping_sub(*seq) < 0x8000_0000 {
            let (_, el) = sm.unacked.pop_front().unwrap_or_else(|| unreachable!());
            acked.push(el);
        } else {
            break;
        }
    }
    acked
}

/// What the host has made durable, in the current session's count: what an
/// `<a/>` may carry. Nothing of this session yet, when the host is still on
/// the old one's stanzas.
fn session_durable_h(sm: &SmState) -> u32 {
    let d = sm.durable_h.wrapping_sub(sm.base_h);
    if d < 0x8000_0000 { d } else { 0 }
}

fn classify(e: Error) -> Ended {
    match e {
        Error::Auth(_) | Error::NoMechanism => (Kind::Auth, e.to_string(), None),
        Error::SaslFailure(cond) => (Kind::Auth, format!("authentication failed: {cond}"), Some(cond)),
        Error::Bind(cond) => (Kind::Auth, format!("resource binding failed: {cond}"), Some(cond)),
        Error::Stream { condition, text } => {
            let reason = match &text {
                Some(t) => format!("stream error: {condition}: {t}"),
                None => format!("stream error: {condition}"),
            };
            // `<conflict/>` is the server closing *this* stream because
            // another one bound the same resource (RFC 6120 §4.9.3.3): a
            // redial with the same resource kicks the other, which kicks
            // back, at `backoff[0]` for ever. Not a transport failure: the
            // host hears the condition, as it does for a refused bind, and
            // picks another resource.
            let kind = if condition == "conflict" { Kind::Auth } else { Kind::Transport };
            (kind, reason, Some(condition))
        }
        other => (Kind::Transport, other.to_string(), None),
    }
}

/// The grace a probe runs under: `probe_grace` (or `ack_timeout` where a
/// host set it to zero), grown to three times the link's smoothed round
/// trip when that is longer, up to [`PROBE_GRACE_MAX`]: a link that answers
/// in two seconds is slow, not dead.
fn probe_grace(cfg: &Config, srtt: Option<Duration>) -> Duration {
    let floor = if cfg.probe_grace.is_zero() { cfg.ack_timeout } else { cfg.probe_grace };
    match srtt {
        Some(rtt) => floor.max((rtt * 3).min(PROBE_GRACE_MAX.max(floor))),
        None => floor,
    }
}

/// Fold one round-trip sample into the smoothed one: the first is taken
/// as is, the rest at 1/8 (RFC 6298's alpha).
fn smooth_rtt(prev: Option<Duration>, sample: Duration) -> Duration {
    match prev {
        None => sample,
        Some(p) => p - p / 8 + sample / 8,
    }
}

/// Whether the wall clock moved further than the monotonic clock between
/// two readings by more than [`CLOCK_JUMP`]: the process slept, or someone
/// set the clock forward. Either way the socket deserves a probe; a clock
/// set back reads as no jump.
fn clock_jumped(prev: (SystemTime, Instant), now: (SystemTime, Instant)) -> bool {
    let wall = now.0.duration_since(prev.0).unwrap_or_default();
    let mono = now.1.saturating_duration_since(prev.1);
    wall > mono + CLOCK_JUMP
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::Credentials;

    /// The monotonic clock stops while the machine sleeps and the wall
    /// clock does not, so a tick that finds the wall clock far ahead is a
    /// process that slept. The two readings are what the session sees; no
    /// real sleep is needed to test the rule.
    #[test]
    fn a_wall_clock_far_ahead_of_the_monotonic_one_is_a_jump() {
        let mono = Instant::now();
        let wall = SystemTime::now();
        // The same instant, nothing moved: no jump.
        assert!(!clock_jumped((wall, mono), (wall, mono)));
        // A minute of wall time over a second of monotonic time: asleep.
        assert!(clock_jumped((wall, mono), (wall + Duration::from_secs(60), mono + Duration::from_secs(1))));
        // Both clocks agree, however long: awake.
        assert!(!clock_jumped(
            (wall, mono),
            (wall + Duration::from_secs(600), mono + Duration::from_secs(600))
        ));
        // Just under the threshold is not a jump; over it is.
        assert!(!clock_jumped((wall, mono), (wall + CLOCK_JUMP, mono)));
        assert!(clock_jumped((wall, mono), (wall + CLOCK_JUMP + Duration::from_millis(1), mono)));
        // A clock set back is not a jump forward.
        assert!(!clock_jumped((wall + Duration::from_secs(3600), mono), (wall, mono + Duration::from_secs(1))));
    }

    fn config() -> Config {
        let mut c = Config::new(
            "example.test",
            Endpoint::StartTls { host: "127.0.0.1".into(), port: 1 },
            Credentials { username: "me".into(), password: "x".into(), fast_token: None, oauth_token: None },
        );
        c.resource = Some("desk".into());
        c
    }

    #[test]
    fn the_probe_grace_grows_with_the_round_trip_up_to_the_cap() {
        let c = config();
        assert_eq!(probe_grace(&c, Some(Duration::from_millis(100))), PROBE_GRACE, "a fast link keeps the floor");
        assert_eq!(probe_grace(&c, Some(Duration::from_secs(2))), Duration::from_secs(6), "three round trips");
        assert_eq!(probe_grace(&c, Some(Duration::from_secs(5))), PROBE_GRACE_MAX, "capped");
        assert_eq!(smooth_rtt(None, Duration::from_millis(800)), Duration::from_millis(800));
        assert_eq!(smooth_rtt(Some(Duration::from_millis(800)), Duration::ZERO), Duration::from_millis(700));
    }

    #[test]
    fn the_probe_grace_falls_back_to_the_ack_timeout() {
        let mut c = config();
        assert_eq!(probe_grace(&c, None), PROBE_GRACE);
        c.probe_grace = Duration::ZERO;
        assert_eq!(probe_grace(&c, None), c.ack_timeout);
    }

    // -----------------------------------------------------------------------
    // A scripted server on the other side of `handle`/`next`: what the
    // browser copy could never test, since its timers were the page's.

    /// The session, a clock the test moves by hand, and what came out.
    struct Rig {
        s: Session,
        t0: Instant,
        wall: SystemTime,
        now: Duration,
        outs: Vec<Output>,
        evs: Vec<Event>,
        /// The `Sleep` of the last pass, if it had one.
        last_sleep: Option<Duration>,
    }

    impl Rig {
        fn new(cfg: Config) -> Self {
            let t0 = Instant::now();
            let mut s = Session::new(t0);
            s.configure(cfg);
            let mut r = Self { s, t0, wall: SystemTime::now(), now: Duration::ZERO, outs: Vec::new(), evs: Vec::new(), last_sleep: None };
            // The session's wall clock is the epoch until a tick says
            // otherwise, so the first tick of a connection would read as a
            // process that slept (`clock_jumped`) and probe: told once, up
            // front, a tick is only the time passing.
            let wall = r.wall;
            r.feed(Input::Tick { wall });
            r.outs.clear();
            r.evs.clear();
            r
        }

        fn now(&self) -> Instant {
            self.t0 + self.now
        }

        fn drain(&mut self) {
            self.last_sleep = None;
            while let Some(o) = self.s.next() {
                if let Output::Sleep(d) = &o {
                    self.last_sleep = Some(*d);
                }
                self.outs.push(o);
            }
            while let Some(e) = self.s.next_event() {
                self.evs.push(e);
            }
        }

        fn feed(&mut self, input: Input<'_>) -> bool {
            let now = self.now();
            let did = self.s.handle(now, input);
            self.drain();
            did
        }

        fn cmd(&mut self, c: Command) -> bool {
            self.feed(Input::Command(c))
        }

        fn bytes(&mut self, text: &str) {
            self.feed(Input::Bytes(text.as_bytes()));
        }

        /// Move the clock and tick.
        fn advance(&mut self, by: Duration) {
            self.now += by;
            let wall = self.wall + self.now;
            self.feed(Input::Tick { wall });
        }

        /// Everything written since the last call, as one string.
        fn wire(&mut self) -> String {
            let mut text = String::new();
            self.outs.retain(|o| {
                if let Output::Write(b) = o {
                    text.push_str(std::str::from_utf8(b).unwrap());
                    false
                } else {
                    true
                }
            });
            text
        }

        /// The transport orders since the last call: `Write`s and `Sleep`s
        /// dropped (see `wire` and `sleep`).
        fn orders(&mut self) -> Vec<Output> {
            let _ = self.wire();
            std::mem::take(&mut self.outs).into_iter().filter(|o| !matches!(o, Output::Sleep(_))).collect()
        }

        fn events(&mut self) -> Vec<Event> {
            std::mem::take(&mut self.evs)
        }

        /// The events since the last call, the log lines left out.
        fn notable(&mut self) -> Vec<Event> {
            self.events().into_iter().filter(|e| !matches!(e, Event::Log { .. })).collect()
        }

        fn states(&mut self) -> Vec<&'static str> {
            self.events()
                .into_iter()
                .filter_map(|e| if let Event::State(s) = e { Some(s) } else { None })
                .collect()
        }

        /// The last pass's `Sleep`, if it had one.
        fn sleep(&self) -> Option<Duration> {
            self.last_sleep
        }

        /// Open the transport and negotiate a PLAIN login over "TLS" up to
        /// the post-authentication features, answering what the stream sends.
        fn login(&mut self) {
            self.login_offering("<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/><sm xmlns='urn:xmpp:sm:3'/>");
        }

        /// `login` with `features` as the post-authentication features.
        fn login_offering(&mut self, features: &str) {
            self.feed(Input::Opened { encrypted: true, framing: Framing::Open });
            let header = self.wire();
            assert!(header.contains("<stream:stream"), "{header}");
            self.bytes(
                "<?xml version='1.0'?><stream:stream xmlns='jabber:client' \
                 xmlns:stream='http://etherx.jabber.org/streams' id='s1' from='example.test' version='1.0'>\
                 <stream:features><mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>\
                 <mechanism>PLAIN</mechanism></mechanisms></stream:features>",
            );
            let auth = self.wire();
            assert!(auth.contains("<auth xmlns='urn:ietf:params:xml:ns:xmpp-sasl' mechanism='PLAIN'>"), "{auth}");
            self.bytes("<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>");
            let restart = self.wire();
            assert!(restart.contains("<stream:stream"), "{restart}");
            self.bytes(&format!(
                "<?xml version='1.0'?><stream:stream xmlns='jabber:client' \
                 xmlns:stream='http://etherx.jabber.org/streams' id='s2' from='example.test' version='1.0'>\
                 <stream:features>{features}</stream:features>"
            ));
        }

        /// `login`, then the bind and `<enable/>` of a fresh session.
        fn ready_fresh(&mut self, sid: &str) {
            self.login();
            self.bind_fresh(sid);
        }

        /// The bind and `<enable/>` after a `login`.
        fn bind_fresh(&mut self, sid: &str) {
            let bind = self.wire();
            assert!(bind.contains("<iq type='set' id='bind'>"), "{bind}");
            self.bytes(
                "<iq type='result' id='bind'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'>\
                 <jid>me@example.test/desk</jid></bind></iq>",
            );
            let enable = self.wire();
            assert!(enable.contains("<enable xmlns='urn:xmpp:sm:3' resume='true'/>"), "{enable}");
            self.bytes(&format!("<enabled xmlns='urn:xmpp:sm:3' id='{sid}' resume='true'/>"));
        }
    }

    fn message(id: &str) -> Element {
        format!("<message xmlns='jabber:client' to='you@example.test' id='{id}'><body>{id}</body></message>")
            .parse()
            .unwrap()
    }

    /// The console events since the last call, as (dir, xml, bytes); the
    /// other events are dropped.
    fn console(r: &mut Rig) -> Vec<(&'static str, String, usize)> {
        r.events()
            .into_iter()
            .filter_map(|e| match e {
                Event::Console { dir, xml, bytes } => Some((dir, xml, bytes)),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn the_console_is_silent_until_turned_on() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.cmd(Command::Send(message("m1")));
        r.bytes("<message from='you@example.test/p' id='in1'><body>hi</body></message>");
        assert!(console(&mut r).is_empty());
    }

    #[test]
    fn the_console_shows_both_ways_with_sizes_and_hides_the_credentials() {
        let mut r = Rig::new(config());
        r.cmd(Command::SetConsole(true));
        r.cmd(Command::Connect);
        r.ready_fresh("secret-resume-id");
        let lines = console(&mut r);
        let auth = lines.iter().find(|(d, x, _)| *d == "out" && x.starts_with("<auth")).expect("the auth went out");
        // PLAIN's payload is the password itself.
        assert!(auth.1.contains("[redacted]") && auth.1.contains("mechanism='PLAIN'"), "{}", auth.1);
        assert!(lines.iter().any(|(d, x, _)| *d == "in" && x.starts_with("<stream:stream") && x.ends_with('>')));
        assert!(lines.iter().any(|(d, x, _)| *d == "in" && x.contains("stream:features") || x.contains("<features")));
        let enabled = lines.iter().find(|(d, x, _)| *d == "in" && x.contains("enabled")).expect("<enabled/> came in");
        assert!(!enabled.1.contains("secret-resume-id"), "{}", enabled.1);
        for (_, x, _) in &lines {
            assert!(!x.contains("AG1lAHg"), "the PLAIN payload leaked: {x}");
        }

        r.cmd(Command::Send(message("m1")));
        let wire = r.wire();
        let out = console(&mut r);
        let m = out.iter().find(|(d, x, _)| *d == "out" && x.starts_with("<message")).expect("the message went out");
        assert!(wire.starts_with(&m.1), "shown as written: {} / {wire}", m.1);
        assert_eq!(m.2, m.1.len());
        // Its <r/> follows the window (R_DELAY), and the console shows it too.
        r.advance(R_DELAY);
        let out = console(&mut r);
        assert!(out.iter().any(|(d, x, _)| *d == "out" && x == "<r xmlns='urn:xmpp:sm:3'/>"), "{out:?}");

        r.bytes("<message from='you@example.test/p' id='in1'><body>hi</body></message>");
        let got = console(&mut r);
        assert!(matches!(got.as_slice(), [("in", x, n)] if x.contains("id='in1'") && *n == x.len()), "{got:?}");

        r.cmd(Command::SetConsole(false));
        r.cmd(Command::Send(message("m2")));
        r.bytes("<message from='you@example.test/p' id='in2'><body>hi</body></message>");
        assert!(console(&mut r).is_empty(), "off is off");
    }

    #[test]
    fn the_console_turned_on_mid_stream_sees_what_follows() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.cmd(Command::SetConsole(true));
        r.bytes("<iq from='example.test' type='get' id='p1'><ping xmlns='urn:xmpp:ping'/></iq>");
        assert!(console(&mut r).iter().any(|(d, x, _)| *d == "in" && x.contains("urn:xmpp:ping")));
    }

    /// The backlog as (dir, xml, bytes), oldest first.
    fn backlog(r: &Rig) -> Vec<(&'static str, String, usize)> {
        r.s.console_backlog().into_iter().map(|k| (k.dir, k.xml, k.bytes)).collect()
    }

    #[test]
    fn the_backlog_fills_while_the_console_is_off_and_emits_nothing() {
        let mut r = Rig::new(config());
        r.feed(Input::Tick { wall: r.wall });
        r.cmd(Command::SetConsoleRing { count: 1000, bytes: crate::console::BACKLOG_BYTES });
        r.cmd(Command::Connect);
        r.ready_fresh("secret-resume-id");
        r.cmd(Command::Send(message("m1")));
        r.bytes("<message from='you@example.test/p' id='in1'><body>hi</body></message>");
        assert!(console(&mut r).is_empty(), "no event while the console is off");
        let kept = backlog(&r);
        let auth = kept.iter().find(|(d, x, _)| *d == "out" && x.starts_with("<auth")).expect("the auth was kept");
        assert!(auth.1.contains("[redacted]"), "kept redacted: {}", auth.1);
        assert!(kept.iter().all(|(_, x, _)| !x.contains("secret-resume-id") && !x.contains("AG1lAHg")), "{kept:?}");
        // Oldest first: the stream's header before the message out before the one in.
        let pos = |p: &str| kept.iter().position(|(_, x, _)| x.contains(p)).unwrap();
        assert!(pos("<?xml") < pos("id='m1'") && pos("id='m1'") < pos("id='in1'"));
        let (last_dir, last, n) = kept.last().unwrap();
        assert!(*last_dir == "in" && last.contains("id='in1'") && *n == last.len(), "{kept:?}");
        // Stamped with the wall clock, moved on by the monotonic one.
        let ms = |t: SystemTime| t.duration_since(SystemTime::UNIX_EPOCH).unwrap().as_millis() as u64;
        r.now += Duration::from_secs(7);
        r.bytes("<message from='you@example.test/p' id='in2'><body>later</body></message>");
        let ts = r.s.console_backlog().last().unwrap().ts;
        assert_eq!(ts, ms(r.wall) + 7000);
        // The 7 s also let the deferred <r/> for m1 go out (R_DELAY), so two
        // lines joined: the request and in2. Asking does not take: a second
        // ask has it all again.
        let again = backlog(&r);
        assert_eq!(again.len(), kept.len() + 2, "{again:?}");
        let tail = &again[kept.len()..];
        assert!(tail.iter().any(|(d, x, _)| *d == "out" && x.starts_with("<r ")), "{tail:?}");
        assert!(tail.iter().any(|(d, x, _)| *d == "in" && x.contains("id='in2'")), "{tail:?}");
        assert_eq!(backlog(&r).len(), again.len());
    }

    #[test]
    fn the_backlog_keeps_the_newest_within_both_bounds() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.cmd(Command::SetConsoleRing { count: 3, bytes: crate::console::BACKLOG_BYTES });
        for i in 0..5 {
            r.bytes(&format!("<message from='you@example.test/p' id='in{i}'><body>x</body></message>"));
        }
        let ids: Vec<bool> = backlog(&r).iter().map(|(_, x, _)| x.contains("id='in")).collect();
        assert_eq!(ids, [true, true, true], "the count bounds it: {:?}", backlog(&r));
        assert!(backlog(&r)[0].1.contains("id='in2'") && backlog(&r)[2].1.contains("id='in4'"));

        // The byte bound evicts the oldest: room for two of these, not three.
        let one = "<message from='you@example.test/p' id='bN'><body>".len() + 1000 + "</body></message>".len();
        r.cmd(Command::SetConsoleRing { count: 100, bytes: 2 * one + one / 2 });
        assert_eq!(backlog(&r).len(), 3, "small lines fit both bounds");
        for i in 0..3 {
            r.bytes(&format!("<message from='you@example.test/p' id='b{i}'><body>{}</body></message>", "y".repeat(1000)));
        }
        let kept = backlog(&r);
        let held: usize = kept.iter().map(|(_, x, _)| x.len()).sum();
        assert!(held <= 2 * one + one / 2, "{held}");
        assert!(kept.iter().all(|(_, x, _)| !x.contains("id='b0'")), "the oldest big one went");
        assert!(kept.last().unwrap().1.contains("id='b2'"));
        assert_eq!(kept.iter().filter(|(_, x, _)| x.contains("id='b")).count(), 2);

        // Shrunk to 0: emptied, and nothing more is kept or rendered.
        r.cmd(Command::SetConsoleRing { count: 0, bytes: crate::console::BACKLOG_BYTES });
        assert!(backlog(&r).is_empty());
        r.bytes("<message from='you@example.test/p' id='z'><body>z</body></message>");
        assert!(backlog(&r).is_empty() && console(&mut r).is_empty());
    }

    #[test]
    fn the_backlog_and_the_console_run_together() {
        let mut r = Rig::new(config());
        r.cmd(Command::SetConsoleRing { count: 50, bytes: crate::console::BACKLOG_BYTES });
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.bytes("<message from='you@example.test/p' id='before'><body>a</body></message>");
        let before = backlog(&r).len();
        r.cmd(Command::SetConsole(true));
        assert_eq!(backlog(&r).len(), before, "turning the console on keeps the ring");
        r.bytes("<message from='you@example.test/p' id='during'><body>b</body></message>");
        let live = console(&mut r);
        assert!(matches!(live.as_slice(), [("in", x, _)] if x.contains("id='during'")), "{live:?}");
        assert!(!live.iter().any(|(_, x, _)| x.contains("id='before'")), "the past is no event");
        assert!(backlog(&r).last().unwrap().1.contains("id='during'"), "and it keeps filling");
        r.cmd(Command::SetConsole(false));
        r.bytes("<message from='you@example.test/p' id='after'><body>c</body></message>");
        assert!(console(&mut r).is_empty());
        assert!(backlog(&r).last().unwrap().1.contains("id='after'"), "closed again, the ring still fills");
    }

    #[test]
    fn a_session_with_no_backlog_and_no_console_renders_nothing() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.bytes("<message from='you@example.test/p' id='in1'><body>hi</body></message>");
        assert!(backlog(&r).is_empty());
        assert_eq!(r.s.console_ring(), (0, 0));
        let tapped = |r: &Rig| r.s.conn.as_ref().and_then(|c| c.stream.as_ref()).unwrap().console_tapped();
        assert!(!tapped(&r), "the stream's tap is closed");
        r.cmd(Command::SetConsoleRing { count: 1, bytes: 1 << 20 });
        assert!(tapped(&r), "a backlog opens it");
        r.cmd(Command::SetConsole(true));
        r.cmd(Command::SetConsoleRing { count: 0, bytes: 1 << 20 });
        assert!(tapped(&r), "the console keeps it open");
        r.cmd(Command::SetConsole(false));
        assert!(!tapped(&r), "both off closes it");
    }

    #[test]
    fn the_status_says_what_the_connection_is_made_of() {
        let mut r = Rig::new(config());
        assert_eq!(r.s.status(r.now()).link, LinkInfo::default(), "nothing before a connection");
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        let l = r.s.status(r.now()).link;
        assert_eq!((l.transport, l.host.as_str(), l.port), ("tcp", "127.0.0.1", 1), "the endpoint dialled: {l:?}");
        assert_eq!(l.sasl_mechanism, "PLAIN");
        assert_eq!(l.channel_binding, "");
        assert!(!l.sasl2 && !l.fast && !l.bind2 && !l.resumed, "{l:?}");
        // What the shell says outranks the endpoint.
        r.feed(Input::Link(LinkInfo {
            transport: "tcp",
            host: "xmpp.example.test".into(),
            port: 5223,
            direct_tls: true,
            tls_version: "TLSv1.3".into(),
            cipher: "TLS13_AES_128_GCM_SHA256".into(),
            sasl_mechanism: "ignored".into(),
            ..LinkInfo::default()
        }));
        let l = r.s.status(r.now()).link;
        assert_eq!((l.host.as_str(), l.port, l.direct_tls), ("xmpp.example.test", 5223, true));
        assert_eq!((l.tls_version.as_str(), l.cipher.as_str()), ("TLSv1.3", "TLS13_AES_128_GCM_SHA256"));
        assert_eq!(l.sasl_mechanism, "PLAIN", "the stream's word on the mechanism");
    }

    #[test]
    fn a_websocket_url_names_its_host_and_port() {
        assert_eq!(url_host_port("wss://chat.example.test/xmpp-websocket"), ("chat.example.test".into(), 443, true));
        assert_eq!(url_host_port("ws://127.0.0.1:5280/ws"), ("127.0.0.1".into(), 5280, false));
        assert_eq!(url_host_port("wss://[::1]:5443/ws"), ("::1".into(), 5443, true));
    }

    #[test]
    fn a_connect_ready_stanza_ack_and_resume_sequence_driven_by_bytes_alone() {
        let mut cfg = config();
        cfg.auto_reconnect = true;
        cfg.backoff = vec![Duration::from_millis(100)];
        let mut r = Rig::new(cfg);
        assert!(r.cmd(Command::Connect));
        assert_eq!(r.states(), vec!["connecting"]);
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [Output::Dial(_)]), "{orders:?}");
        r.ready_fresh("sid-1");
        assert_eq!(r.states(), vec!["authenticating", "binding", "connected"]);
        let st = r.s.status(r.now());
        assert!(st.ready && st.sm_enabled && st.resumable && st.encrypted && st.attempt == 0);
        assert!(r.sleep().is_some(), "the keepalive is the deadline now");

        // Inbound: the stanza carries its h; an <r/> before it is durable is
        // answered with nothing, and the owed <a/> follows the host's word.
        r.bytes("<message from='you@example.test/p' id='in1'><body>hi</body></message><r xmlns='urn:xmpp:sm:3'/>");
        assert_eq!(r.wire(), "<a xmlns='urn:xmpp:sm:3' h='0'/>");
        assert!(r.events().iter().any(|e| matches!(e, Event::Stanza { h: 1, .. })));
        r.cmd(Command::Handled(1));
        assert_eq!(r.wire(), "", "handled alone acks nothing");
        r.cmd(Command::Durable);
        assert_eq!(r.wire(), "<a xmlns='urn:xmpp:sm:3' h='1'/>");

        // Outbound: the stanza at once, its <r/> once the window has passed
        // (the window is the deadline meanwhile), and the server's <a/>
        // frees it.
        r.cmd(Command::Send(message("m1")));
        let out = r.wire();
        assert!(out.starts_with("<message") && !out.contains("<r "), "{out}");
        assert_eq!(r.sleep(), Some(R_DELAY), "the <r/> is the deadline");
        r.advance(R_DELAY);
        assert_eq!(r.wire(), "<r xmlns='urn:xmpp:sm:3'/>");
        assert_eq!(r.s.status(r.now()).unacked, 1);
        r.bytes("<a xmlns='urn:xmpp:sm:3' h='1'/>");
        assert!(matches!(r.events().as_slice(), [Event::Acked(v)] if v.len() == 1));
        assert_eq!(r.s.status(r.now()).unacked, 0);

        // The socket dies with a stanza in flight: retried after the backoff,
        // and the redial resumes with the count the host made durable.
        r.cmd(Command::Send(message("m2")));
        let _ = r.wire();
        r.events();
        r.feed(Input::Closed { reason: "connection closed by the server".into(), condition: None });
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [Output::Shutdown { polite: false }]), "{orders:?}");
        assert_eq!(r.sleep(), Some(Duration::from_millis(100)), "the backoff is the deadline");
        let evs = r.notable();
        assert!(matches!(&evs[0], Event::ConnError { retry_in, .. } if *retry_in == Duration::from_millis(100)), "{evs:?}");
        assert!(matches!(&evs[1], Event::State("waiting")));
        assert_eq!(r.s.status(r.now()).retry_in_ms, Some(100));
        r.advance(Duration::from_millis(99));
        assert!(r.orders().is_empty(), "nothing before the backoff is out");
        r.advance(Duration::from_millis(1));
        assert_eq!(r.states(), vec!["connecting"]);
        r.login();
        let resume = r.wire();
        assert_eq!(resume, "<resume xmlns='urn:xmpp:sm:3' h='1' previd='sid-1'/>");
        r.bytes("<resumed xmlns='urn:xmpp:sm:3' h='1' previd='sid-1'/>");
        let evs = r.events();
        assert!(evs.iter().any(|e| matches!(e, Event::Ready { resumed: true, jid: Some(j), .. } if j.to_string() == "me@example.test/desk")), "{evs:?}");
        // m2 was the second stanza sent; the server's h=1 confirms m1 only,
        // so m2 goes out again behind the resume.
        let replay = r.wire();
        assert!(replay.contains("id='m2'"), "{replay}");
        assert_eq!(r.s.status(r.now()).unacked, 1);
    }

    #[test]
    fn the_watchdog_gives_every_dial_the_connect_timeout_and_keeps_the_resume_id() {
        let mut cfg = config();
        cfg.connect_timeout = Duration::from_millis(300);
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        assert_eq!(r.sleep(), Some(Duration::from_millis(300)), "the watchdog is the deadline");
        r.orders();
        r.advance(Duration::from_millis(299));
        assert_eq!(r.s.status(r.now()).state, "connecting");
        r.events();
        r.advance(Duration::from_millis(1));
        let evs = r.notable();
        assert!(matches!(&evs[0], Event::Disconnected { reason, .. } if reason == "connect timed out after 300ms"), "{evs:?}");
        assert!(matches!(&evs[1], Event::State("disconnected")));
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [Output::Shutdown { polite: false }]), "{orders:?}");

        // With a resume id held the watchdog keeps it: the socket, TLS or
        // SASL was what did not finish, and the server still holds the
        // session. The connect timeout applies, resume deadline or not.
        let mut cfg = config();
        cfg.connect_timeout = Duration::from_millis(300);
        cfg.resume_timeout = Duration::from_millis(50);
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        r.ready_fresh("sid-9");
        r.cmd(Command::Suspend);
        assert!(r.s.status(r.now()).resumable);
        r.cmd(Command::Connect);
        assert_eq!(r.sleep(), Some(Duration::from_millis(300)));
        r.events();
        r.orders();
        r.advance(Duration::from_millis(300));
        let evs = r.notable();
        assert!(matches!(&evs[0], Event::Disconnected { reason, .. } if reason == "connect timed out after 300ms (the resume id is kept)"), "{evs:?}");
        assert!(r.s.status(r.now()).resumable);
    }

    #[test]
    fn a_resume_nobody_answers_is_given_up_at_its_own_deadline_and_the_next_dial_binds_fresh() {
        let mut cfg = config();
        cfg.auto_reconnect = true;
        cfg.backoff = vec![Duration::from_millis(100), Duration::from_secs(20)];
        cfg.connect_timeout = Duration::from_secs(10);
        cfg.resume_timeout = Duration::from_millis(400);
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.feed(Input::Closed { reason: "gone".into(), condition: None });
        r.advance(Duration::from_millis(100));
        // A slow handshake: the deadline counts from <resume/> going out,
        // not from the dial.
        r.advance(Duration::from_millis(700));
        r.login();
        let resume = r.wire();
        assert!(resume.starts_with("<resume "), "{resume}");
        r.orders();
        assert_eq!(r.sleep(), Some(Duration::from_millis(400)), "the resume window is the deadline");
        r.events();
        r.advance(Duration::from_millis(399));
        assert!(r.notable().is_empty());
        r.advance(Duration::from_millis(1));
        let evs = r.notable();
        assert!(matches!(&evs[0], Event::ConnError { reason, retry_in, .. } if reason.starts_with("resume timed out after 400ms") && retry_in.is_zero()), "{evs:?}");
        // `connecting` before the dial, and the dial at once: no backoff.
        assert!(matches!(&evs[1], Event::State("connecting")));
        assert!(!r.s.status(r.now()).resumable, "the id is dropped");
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [Output::Shutdown { polite: false }, Output::Dial(_)]), "{orders:?}");
        r.login();
        assert!(r.wire().contains("<iq type='set' id='bind'>"), "a fresh bind, not another resume");
    }

    /// A refused resume, then a fresh bind to somebody else's JID: on_ready
    /// refuses the JID before the stream is Ready, but `end` kept the new
    /// stream's `<enabled id>` because the resume had been refused, and the
    /// next connect resumed that session -- where the JID check is skipped.
    /// Neither the refused id nor one from a stream never accepted is kept.
    #[test]
    fn a_refused_resume_then_a_foreign_bind_keeps_no_resume_id() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.cmd(Command::Suspend);
        r.cmd(Command::Connect);
        r.login();
        assert!(r.wire().starts_with("<resume "));
        r.bytes("<failed xmlns='urn:xmpp:sm:3'/>");
        assert!(r.wire().contains("<iq type='set' id='bind'>"));
        r.events();
        r.bytes(
            "<iq type='result' id='bind'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'>\
             <jid>mallory@evil.test/x</jid></bind></iq>",
        );
        r.bytes("<enabled xmlns='urn:xmpp:sm:3' id='sid-evil' resume='true'/>");
        let evs = r.notable();
        assert!(evs.iter().any(|e| matches!(e, Event::AuthError { reason, .. } if reason.contains("unexpected JID"))), "{evs:?}");
        assert!(!r.s.status(r.now()).resumable, "the foreign session's id was kept");
        r.orders();
        r.cmd(Command::Connect);
        r.login();
        assert!(r.wire().contains("<iq type='set' id='bind'>"), "a fresh bind, not a resume of sid-evil");
    }

    /// Sends within `R_DELAY` of the first one not yet asked about share one
    /// `<r/>`, sent at the end of the window; the server's one `<a/>`
    /// confirms them all, and the next send opens a new window.
    #[test]
    fn sends_within_the_window_share_one_r() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.events();
        let _ = r.wire();
        let step = R_DELAY / 4;
        for (i, id) in ["m1", "m2", "m3"].iter().enumerate() {
            if i > 0 {
                r.advance(step);
            }
            r.cmd(Command::Send(message(id)));
        }
        let out = r.wire();
        assert_eq!(out.matches("<message").count(), 3, "{out}");
        assert!(!out.contains("<r "), "no <r/> inside the window: {out}");
        assert_eq!(r.sleep(), Some(R_DELAY - 2 * step), "the window of the first send is the deadline");
        r.advance(R_DELAY - 2 * step - Duration::from_millis(1));
        assert_eq!(r.wire(), "", "not a millisecond early");
        r.advance(Duration::from_millis(1));
        assert_eq!(r.wire(), "<r xmlns='urn:xmpp:sm:3'/>", "one <r/> for the three");
        r.advance(R_DELAY);
        assert_eq!(r.wire(), "", "and no second one");
        r.bytes("<a xmlns='urn:xmpp:sm:3' h='3'/>");
        assert!(matches!(r.events().as_slice(), [Event::Acked(v)] if v.len() == 3));
        assert_eq!(r.s.status(r.now()).unacked, 0);

        r.cmd(Command::Send(message("m4")));
        assert!(!r.wire().contains("<r "));
        r.advance(R_DELAY);
        assert_eq!(r.wire(), "<r xmlns='urn:xmpp:sm:3'/>", "a new window for the next send");
    }

    /// The `R_BATCH`th stanza without an `<r/>` is asked about at once: a
    /// long burst is acknowledged as it goes.
    #[test]
    fn the_r_batch_th_send_asks_at_once() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.events();
        let _ = r.wire();
        for i in 1..R_BATCH {
            r.cmd(Command::Send(message(&format!("m{i}"))));
        }
        assert!(!r.wire().contains("<r "), "{} sends, no <r/> yet", R_BATCH - 1);
        r.cmd(Command::Send(message("last")));
        let out = r.wire();
        assert!(out.starts_with("<message") && out.ends_with("<r xmlns='urn:xmpp:sm:3'/>"), "{out}");
        assert_eq!(out.matches("<r ").count(), 1);
        // Covered: the window that was running asks for nothing more.
        r.advance(R_DELAY);
        assert_eq!(r.wire(), "");
        // A hundred and twenty at once: two <r/>s as they go, the last
        // twenty after the window.
        for i in 0..120 {
            r.cmd(Command::Send(message(&format!("b{i}"))));
        }
        assert_eq!(r.wire().matches("<r ").count(), 2);
        r.advance(R_DELAY);
        assert_eq!(r.wire(), "<r xmlns='urn:xmpp:sm:3'/>");
    }

    /// A probe `<r/>` asks about what went out before it too: no second
    /// `<r/>` when the window ends.
    #[test]
    fn a_probe_covers_the_sends_before_it() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.events();
        let _ = r.wire();
        r.cmd(Command::Send(message("m1")));
        let _ = r.wire();
        assert!(r.cmd(Command::NetworkChanged));
        assert_eq!(r.wire(), "<r xmlns='urn:xmpp:sm:3'/>");
        r.bytes("<a xmlns='urn:xmpp:sm:3' h='1'/>");
        assert!(matches!(r.notable().as_slice(), [Event::Acked(v)] if v.len() == 1));
        r.advance(R_DELAY);
        assert_eq!(r.wire(), "", "nothing left to ask about");
    }

    #[test]
    fn a_silent_probe_ends_the_link_after_the_grace_and_a_byte_answers_it() {
        let mut cfg = config();
        cfg.auto_reconnect = true;
        cfg.backoff = vec![Duration::from_secs(20)];
        cfg.ping_interval = Duration::from_millis(300);
        cfg.probe_grace = Duration::from_millis(200);
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.events();
        r.orders();
        assert_eq!(r.sleep(), Some(Duration::from_millis(300)), "the keepalive");
        r.advance(Duration::from_millis(300));
        assert_eq!(r.wire(), "<r xmlns='urn:xmpp:sm:3'/>", "the keepalive probe");
        assert_eq!(r.sleep(), Some(Duration::from_millis(200)), "the grace");
        // A stanza, not an <a/>, within the grace: the probe is answered
        // (LIVENESS.md §7a) and the keepalive counts again from it.
        r.advance(Duration::from_millis(100));
        r.bytes("<message from='you@example.test/p' id='x'/>");
        r.events();
        assert_eq!(r.sleep(), Some(Duration::from_millis(300)));
        r.advance(Duration::from_millis(300));
        assert_eq!(r.wire(), "<r xmlns='urn:xmpp:sm:3'/>");
        // The first probe measured a 100 ms round trip, so this one waits
        // three of those rather than the 200 ms floor (LIVENESS.md §9.2.4).
        assert_eq!(r.sleep(), Some(Duration::from_millis(300)), "three round trips");
        // Nobody answers this one: the link ends at the grace, `connecting`
        // is said before the redial, and the 20 s entry is not waited out.
        r.events();
        r.advance(Duration::from_millis(300));
        let evs = r.notable();
        assert!(matches!(&evs[0], Event::ConnError { reason, retry_in, .. } if reason.contains("probe") && retry_in.is_zero()), "{evs:?}");
        assert!(matches!(&evs[1], Event::State("connecting")));
        assert!(r.s.status(r.now()).resumable, "a resume follows");
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [Output::Shutdown { polite: false }, Output::Dial(_)]), "{orders:?}");
    }

    #[test]
    fn network_changed_probes_a_live_link_and_leaves_a_young_dial_alone() {
        let mut cfg = config();
        cfg.resume_timeout = Duration::from_millis(600);
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        assert!(!r.cmd(Command::NetworkChanged), "a dial just made is left alone");
        r.advance(Duration::from_millis(600));
        assert!(r.cmd(Command::NetworkChanged), "an old one is restarted");
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [.., Output::Shutdown { polite: false }, Output::Dial(_)]), "{orders:?}");
        r.ready_fresh("sid-1");
        r.events();
        assert!(r.cmd(Command::NetworkChanged));
        assert_eq!(r.wire(), "<r xmlns='urn:xmpp:sm:3'/>");
        r.bytes("<a xmlns='urn:xmpp:sm:3' h='0'/>");
        r.advance(PROBE_GRACE + Duration::from_millis(100));
        assert_eq!(r.s.status(r.now()).state, "connected", "the answered probe keeps the link");
    }

    #[test]
    fn set_online_false_holds_offline_without_an_error_and_true_dials_at_once() {
        let mut cfg = config();
        cfg.auto_reconnect = true;
        cfg.backoff = vec![Duration::from_secs(30)];
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.feed(Input::Closed { reason: "gone".into(), condition: None });
        r.orders();
        assert_eq!(r.s.status(r.now()).state, "waiting");
        assert_eq!(r.s.status(r.now()).attempt, 1);
        r.events();
        assert!(r.cmd(Command::SetOnline(false)));
        let evs = r.events();
        assert!(evs.iter().all(|e| matches!(e, Event::State("offline") | Event::Log { .. })), "{evs:?}");
        let st = r.s.status(r.now());
        assert_eq!((st.state, st.attempt, st.retry_in_ms), ("offline", 0, None));
        assert!(st.resumable);
        assert_eq!(r.sleep(), Some(OFFLINE_RETRY), "the hedge dial");
        // The hedge dial fails: still offline, still nothing counted.
        r.advance(OFFLINE_RETRY);
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [Output::Dial(_)]), "{orders:?}");
        assert_eq!(r.states(), vec!["connecting"]);
        r.feed(Input::Closed { reason: "no route".into(), condition: None });
        r.orders();
        assert_eq!(r.states(), vec!["offline"]);
        assert_eq!(r.s.status(r.now()).attempt, 0);
        // The network is back: a dial at once, attempt 0.
        assert!(r.cmd(Command::SetOnline(true)));
        assert_eq!(r.states(), vec!["connecting"]);
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [Output::Dial(_)]), "{orders:?}");
    }

    #[test]
    fn away_only_the_first_instant_failures_get_the_short_wait() {
        let mut cfg = config();
        cfg.auto_reconnect = true;
        cfg.backoff = vec![Duration::from_secs(30)];
        let mut r = Rig::new(cfg);
        r.cmd(Command::SetActive(false));
        r.cmd(Command::Connect);
        r.events();
        let mut waits = Vec::new();
        for _ in 0..FAST_FAILURE_ATTEMPTS + 2 {
            r.orders();
            r.feed(Input::Closed { reason: "no address".into(), condition: None });
            let evs = r.notable();
            let wait = evs.iter().find_map(|e| match e {
                Event::ConnError { retry_in, .. } => Some(*retry_in),
                _ => None,
            });
            let wait = wait.expect("a ConnError with its wait");
            waits.push(wait);
            r.advance(wait);
        }
        let short = FAST_FAILURE_ATTEMPTS as usize;
        assert!(waits[..short].iter().all(|w| *w == FAST_FAILURE_WAIT), "{waits:?}");
        assert!(waits[short..].iter().all(|w| *w == Duration::from_secs(30)), "{waits:?}");
    }

    #[test]
    fn away_the_offline_hedge_is_long_and_coming_back_shortens_it() {
        let mut cfg = config();
        cfg.auto_reconnect = true;
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.cmd(Command::SetActive(false));
        r.feed(Input::Closed { reason: "gone".into(), condition: None });
        r.orders();
        r.events();
        assert!(r.cmd(Command::SetOnline(false)));
        assert_eq!(r.s.status(r.now()).state, "offline");
        assert_eq!(r.sleep(), Some(OFFLINE_RETRY_AWAY), "the away hedge");
        assert!(r.cmd(Command::SetActive(true)));
        assert_eq!(r.sleep(), Some(OFFLINE_RETRY), "back in front: the short hedge");
    }

    #[test]
    fn an_instant_failure_waits_at_most_the_fast_failure_wait() {
        let mut cfg = config();
        cfg.auto_reconnect = true;
        cfg.backoff = vec![Duration::from_secs(30)];
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        r.events();
        r.feed(Input::Closed { reason: "refused".into(), condition: None });
        let evs = r.notable();
        assert!(matches!(&evs[0], Event::ConnError { retry_in, .. } if *retry_in == FAST_FAILURE_WAIT), "{evs:?}");
        assert_eq!(r.s.status(r.now()).attempt, 1, "counted all the same");
        // A dial that took its time before failing waits the entry out.
        r.advance(FAST_FAILURE_WAIT);
        r.advance(FAST_FAILURE);
        r.events();
        r.feed(Input::Closed { reason: "reset".into(), condition: None });
        let evs = r.notable();
        assert!(matches!(&evs[0], Event::ConnError { retry_in, .. } if *retry_in == Duration::from_secs(30)), "{evs:?}");
    }

    /// More queued at Ready than the SM window holds: the stanza past the cap
    /// used to end the connection, and the `?` dropped every one behind it
    /// without a word. The window's worth goes out, the rest waits in
    /// `pending` and follows as the server's `<a/>` frees room, and a send
    /// in the meantime queues behind it rather than jumping it.
    #[test]
    fn a_queue_longer_than_the_sm_window_at_ready_goes_out_as_acks_free_room() {
        let mut r = Rig::new(config());
        r.s.max_unacked = 3;
        for i in 1..=5 {
            r.cmd(Command::Send(message(&format!("m{i}"))));
        }
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        let evs = r.notable();
        assert!(!evs.iter().any(|e| matches!(e, Event::ConnError { .. } | Event::Disconnected { .. })), "{evs:?}");
        let out = r.wire();
        assert!(out.contains("id='m1'") && out.contains("id='m3'") && !out.contains("id='m4'"), "{out}");
        let st = r.s.status(r.now());
        assert!(st.ready, "the connection survived");
        assert_eq!((st.unacked, st.pending), (3, 2));
        r.cmd(Command::Send(message("m6")));
        assert!(!r.wire().contains("id='m6'"), "m6 jumped the queue");
        r.bytes("<a xmlns='urn:xmpp:sm:3' h='2'/>");
        let out = r.wire();
        let (m4, m5) = (out.find("id='m4'").expect("m4 sent"), out.find("id='m5'").expect("m5 sent"));
        assert!(m4 < m5 && !out.contains("id='m6'"), "{out}");
        assert_eq!((r.s.status(r.now()).unacked, r.s.status(r.now()).pending), (3, 1));
        r.bytes("<a xmlns='urn:xmpp:sm:3' h='5'/>");
        assert!(r.wire().contains("id='m6'"));
        assert_eq!((r.s.status(r.now()).unacked, r.s.status(r.now()).pending), (1, 0));
    }

    #[test]
    fn close_writes_the_footer_clears_the_queue_and_says_disconnected_once() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.orders();
        r.events();
        // A stanza the host has not drained yet: gone with the close.
        r.s.handle(r.now(), Input::Bytes(b"<message from='you@example.test/p' id='late'/>"));
        while r.s.next().is_some() {}
        r.s.handle(r.now(), Input::Command(Command::Close));
        r.drain();
        assert_eq!(r.wire(), "</stream:stream>");
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [Output::Shutdown { polite: true }]), "{orders:?}");
        let evs = r.events();
        assert!(matches!(evs.as_slice(), [Event::State("disconnected")]), "{evs:?}");
        let st = r.s.status(r.now());
        assert!(!st.connected && !st.resumable && st.state == "disconnected");
        assert_eq!(r.sleep(), None, "nothing left to wait for");
    }

    #[test]
    fn a_wait_the_shell_cannot_time_is_a_disconnect_that_says_why() {
        let mut cfg = config();
        cfg.auto_reconnect = true;
        cfg.connect_timeout = Duration::from_millis(300);
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        r.events();
        r.feed(Input::NoTimer("no threads".into()));
        let evs = r.notable();
        assert!(matches!(&evs[0], Event::ConnError { reason, .. } if reason == "cannot start the connect watchdog: no threads"), "{evs:?}");
        assert!(matches!(&evs[1], Event::State("waiting")));
        r.feed(Input::NoTimer("no threads".into()));
        let evs = r.notable();
        assert!(matches!(&evs[0], Event::Disconnected { reason, .. } if reason == "cannot schedule the reconnect: no threads"), "{evs:?}");
        assert!(matches!(&evs[1], Event::State("disconnected")));
        assert_eq!(r.sleep(), None);
    }

    #[test]
    fn a_clock_jump_while_connected_is_a_network_change() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.events();
        // The wall clock moves an hour, the monotonic one a second.
        r.wall += Duration::from_secs(3600);
        r.advance(Duration::from_secs(1));
        assert_eq!(r.wire(), "<r xmlns='urn:xmpp:sm:3'/>", "the socket is probed");
        assert!(r.events().iter().any(|e| matches!(e, Event::Log { text, .. } if text.starts_with("the clock jumped"))));
    }

    #[test]
    fn the_debug_form_names_the_state_and_never_the_password() {
        let mut cfg = config();
        cfg.creds.password = "hunter2".into();
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        let text = format!("{:?}", r.s);
        assert!(text.starts_with("Session { state: \"connecting\""), "{text}");
        assert!(!text.contains("hunter2"), "{text}");
    }

    #[test]
    fn a_second_opened_for_the_same_dial_does_not_start_the_stream_over() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.feed(Input::Opened { encrypted: true, framing: Framing::Open });
        assert!(r.wire().contains("<stream:stream"));
        r.feed(Input::Opened { encrypted: true, framing: Framing::Open });
        assert_eq!(r.wire(), "", "no second header");
        assert_eq!(r.s.status(r.now()).state, "connecting");
    }

    #[test]
    fn close_before_the_transport_opened_cuts_it_without_a_footer() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.orders();
        r.events();
        r.cmd(Command::Close);
        assert_eq!(r.wire(), "", "no stream, no footer");
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [Output::Shutdown { polite: false }]), "{orders:?}");
        assert_eq!(r.states(), vec!["disconnected"]);
    }

    #[test]
    fn the_active_word_given_during_the_dial_waits_for_ready_and_later_ones_go_at_once() {
        const CSI: &str = "<csi xmlns='urn:xmpp:csi:0'/>";
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.feed(Input::Opened { encrypted: true, framing: Framing::Open });
        let _ = r.wire();
        // Not ready: recorded, nothing written.
        assert!(r.cmd(Command::SetActive(false)));
        assert_eq!(r.wire(), "");
        r.s.handle(r.now(), Input::Closed { reason: "x".into(), condition: None });
        r.drain();
        r.orders();
        r.cmd(Command::Connect);
        r.login_offering(&format!("<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/><sm xmlns='urn:xmpp:sm:3'/>{CSI}"));
        r.bind_fresh("sid-1");
        assert_eq!(r.wire(), "<inactive xmlns='urn:xmpp:csi:0'/>", "the Ready re-says the word");
        assert!(r.s.status(r.now()).csi);
        assert!(r.cmd(Command::SetActive(true)));
        assert_eq!(r.wire(), "<active xmlns='urn:xmpp:csi:0'/>");
    }

    #[test]
    fn one_probe_at_a_time_and_the_network_word_on_a_settled_session_is_nothing() {
        let mut r = Rig::new(config());
        assert!(!r.cmd(Command::NetworkChanged), "disconnected: nothing to do");
        assert!(!r.cmd(Command::SetOnline(true)), "disconnected: nothing to do");
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        let _ = r.wire();
        assert!(!r.cmd(Command::SetOnline(true)), "online already and connected");
        assert!(r.cmd(Command::NetworkChanged));
        assert_eq!(r.wire(), "<r xmlns='urn:xmpp:sm:3'/>");
        assert!(r.cmd(Command::NetworkChanged));
        assert_eq!(r.wire(), "", "the probe out is the one that counts");
        r.cmd(Command::Suspend);
        assert!(!r.cmd(Command::NetworkChanged), "suspended: the host said stop");
        assert!(!r.cmd(Command::Suspend), "nothing left to suspend");
    }

    fn see_other_host(to: &str) -> String {
        format!(
            "<stream:error><see-other-host xmlns='urn:ietf:params:xml:ns:xmpp-streams'>{to}</see-other-host></stream:error>"
        )
    }

    /// Open, then the server's header and a redirect in place of features.
    fn redirected(r: &mut Rig, to: &str) {
        r.feed(Input::Opened { encrypted: false, framing: Framing::Open });
        let _ = r.wire();
        r.bytes(&format!(
            "<?xml version='1.0'?><stream:stream xmlns='jabber:client' \
             xmlns:stream='http://etherx.jabber.org/streams' id='s1' from='example.test' version='1.0'>{}",
            see_other_host(to)
        ));
    }

    #[test]
    fn see_other_host_redials_the_named_host_at_once_with_the_same_domain_and_policy() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.orders();
        r.events();
        redirected(&mut r, "xmpp2.example.test:5999");
        let orders = r.orders();
        let [Output::Shutdown { polite: false }, Output::Dial(Endpoint::StartTls { host, port })] = orders.as_slice() else { panic!("{orders:?}") };
        assert_eq!((host.as_str(), *port), ("xmpp2.example.test", 5999));
        assert!(!r.notable().iter().any(|e| matches!(e, Event::ConnError { .. } | Event::Disconnected { .. })));
        // No port: RFC 6120's 5222. The header still names example.test.
        redirected(&mut r, "[2001:db8::7]");
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [.., Output::Dial(Endpoint::StartTls { host, port: 5222 })] if host == "2001:db8::7"), "{orders:?}");
        r.feed(Input::Opened { encrypted: false, framing: Framing::Open });
        assert!(r.wire().contains("to='example.test'"), "the same domain in the header");
    }

    #[test]
    fn a_redirect_loop_is_followed_only_so_far() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        for _ in 0..MAX_REDIRECTS {
            r.orders();
            redirected(&mut r, "loop.example.test");
        }
        r.events();
        r.orders();
        redirected(&mut r, "loop.example.test");
        let evs = r.notable();
        assert!(matches!(&evs[0], Event::Disconnected { reason, condition: Some(c) } if reason.contains("times in a row") && c == "see-other-host"), "{evs:?}");
        // The next connect of the host's own starts the count over.
        r.cmd(Command::Connect);
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [.., Output::Dial(Endpoint::StartTls { port: 1, .. })]), "{orders:?}");
        redirected(&mut r, "loop.example.test");
        assert!(matches!(r.orders().as_slice(), [.., Output::Dial(_)]));
    }

    #[test]
    fn a_redirect_to_something_that_is_not_a_host_is_not_followed() {
        for bad in ["", "bad host", "a:b:c", "host:0", "host:99999", "[::1"] {
            let mut r = Rig::new(config());
            r.cmd(Command::Connect);
            r.orders();
            r.events();
            redirected(&mut r, bad);
            let evs = r.notable();
            assert!(matches!(&evs[0], Event::Disconnected { reason, .. } if reason.contains("not followed")), "{bad:?}: {evs:?}");
        }
    }

    #[test]
    fn see_other_uri_moves_a_websocket_and_never_from_wss_to_ws() {
        let mut cfg = config();
        cfg.endpoint = Endpoint::WebSocket { url: "wss://example.test/xmpp-websocket".into() };
        let close = |uri: &str| {
            format!("<close xmlns='urn:ietf:params:xml:ns:xmpp-framing' see-other-uri='{uri}'/>")
        };
        let open = "<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' from='example.test' id='o' version='1.0'/>";
        let mut r = Rig::new(cfg.clone());
        r.cmd(Command::Connect);
        r.orders();
        r.feed(Input::Opened { encrypted: true, framing: Framing::Framed });
        r.bytes(open);
        r.bytes(&close("wss://ws2.example.test/x"));
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [.., Output::Dial(Endpoint::WebSocket { url })] if url == "wss://ws2.example.test/x"), "{orders:?}");
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        r.orders();
        r.events();
        r.feed(Input::Opened { encrypted: true, framing: Framing::Framed });
        r.bytes(open);
        r.bytes(&close("ws://ws2.example.test/x"));
        let evs = r.notable();
        assert!(matches!(&evs[0], Event::Disconnected { reason, .. } if reason.contains("unencrypted")), "{evs:?}");
    }

    /// Past the `max` of its `<enabled/>` the session is still asked for:
    /// Prosody and ejabberd answer a resume of a session they dropped with
    /// `<failed h/>`, and that count is what keeps the stanzas the server
    /// had handled from going out again on the fresh bind.
    #[test]
    fn a_resume_id_older_than_the_servers_max_is_still_offered_for_its_count() {
        let mut cfg = config();
        cfg.auto_reconnect = true;
        cfg.backoff = vec![Duration::from_secs(20)];
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        r.login();
        let _ = r.wire();
        r.bytes(
            "<iq type='result' id='bind'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'>\
             <jid>me@example.test/desk</jid></bind></iq>",
        );
        r.bytes("<enabled xmlns='urn:xmpp:sm:3' id='sid-1' resume='true' max='10'/>");
        r.events();
        let _ = r.wire();
        r.cmd(Command::Send(message("m1")));
        assert!(r.wire().contains("id='m1'"));
        r.feed(Input::Closed { reason: "gone".into(), condition: None });
        // Twenty seconds on: past the ten the server keeps it for.
        r.advance(Duration::from_secs(20));
        assert!(r.s.status(r.now()).resumable);
        r.login();
        let resume = r.wire();
        assert!(resume.starts_with("<resume "), "{resume}");
        r.bytes("<failed xmlns='urn:xmpp:sm:3' h='1'/>");
        assert!(r.wire().contains("<iq type='set' id='bind'>"), "a fresh bind after <failed/>");
        r.bytes(
            "<iq type='result' id='bind'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'>\
             <jid>me@example.test/desk</jid></bind></iq>",
        );
        r.bytes("<enabled xmlns='urn:xmpp:sm:3' id='sid-2' resume='true'/>");
        let w = r.wire();
        assert!(!w.contains("id='m1'"), "m1, which the server had handled, was sent again: {w}");
    }

    /// A server without stream management: the idle keepalive is an
    /// XEP-0199 ping under the same grace, its answer is the session's and
    /// not the host's, and silence ends the link as a silent `<r/>` does.
    #[test]
    fn without_stream_management_the_keepalive_pings_the_server() {
        let mut cfg = config();
        cfg.auto_reconnect = true;
        cfg.backoff = vec![Duration::from_secs(20)];
        cfg.ping_interval = Duration::from_millis(300);
        cfg.probe_grace = Duration::from_millis(200);
        let mut r = Rig::new(cfg);
        // The wall clock as the shells give it, before the dial: without it
        // the first tick would read the whole epoch as a sleep.
        r.advance(Duration::ZERO);
        r.cmd(Command::Connect);
        r.login_offering("<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>");
        let _ = r.wire();
        r.bytes(
            "<iq type='result' id='bind'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'>\
             <jid>me@example.test/desk</jid></bind></iq>",
        );
        assert!(!r.s.status(r.now()).sm_enabled);
        r.events();
        assert_eq!(r.sleep(), Some(Duration::from_millis(300)), "the keepalive is due without SM too");
        r.advance(Duration::from_millis(300));
        let ping: Element = r.wire().parse().expect("one iq");
        assert!(ping.is("iq", "jabber:client") && ping.attr("type") == Some("get"), "{ping:?}");
        assert_eq!(ping.attr("to"), Some("example.test"));
        assert!(ping.get_child("ping", "urn:xmpp:ping").is_some(), "{ping:?}");
        let id = ping.attr("id").unwrap().to_owned();
        assert_eq!(r.sleep(), Some(Duration::from_millis(200)), "the grace");
        // Somebody else's iq with the same id is the host's business.
        r.bytes(&format!("<iq type='result' id='{id}' from='mallory@evil.test/x'/>"));
        assert!(r.events().iter().any(|e| matches!(e, Event::Stanza { .. })), "a spoofed answer is delivered");
        r.advance(Duration::from_millis(300));
        let _ = r.wire();
        let id = r.s.conn.as_ref().and_then(|c| c.ping_id.clone()).expect("a second ping out");
        r.bytes(&format!("<iq type='result' id='{id}' from='example.test'/>"));
        assert!(!r.events().iter().any(|e| matches!(e, Event::Stanza { .. })), "the server's answer is swallowed");
        assert_eq!(r.s.status(r.now()).state, "connected");
        // And the next one nobody answers.
        r.advance(Duration::from_millis(300));
        assert!(r.wire().contains("urn:xmpp:ping"));
        r.events();
        r.advance(Duration::from_millis(600));
        let evs = r.notable();
        assert!(matches!(&evs[0], Event::ConnError { reason, retry_in, .. } if reason.contains("probe") && retry_in.is_zero()), "{evs:?}");
    }

    /// The host configures again (a changed pin, say) with its own copy of
    /// the token, a presentation behind the session's: the count the
    /// session reached is kept, so no count goes out twice. Another token
    /// is taken as the host gives it.
    #[test]
    fn configuring_the_same_token_again_keeps_the_higher_count() {
        let with = |token: &str, count: u32| {
            let mut c = config();
            let mut t = FastToken::new(token, "HT-SHA-256-NONE");
            t.count = Some(count);
            c.creds.fast_token = Some(t);
            c
        };
        let mut r = Rig::new(with("a", 5));
        r.s.configure(with("a", 3));
        assert_eq!(r.s.config().unwrap().creds.fast_token.as_ref().unwrap().count, Some(5));
        r.s.configure(with("a", 9));
        assert_eq!(r.s.config().unwrap().creds.fast_token.as_ref().unwrap().count, Some(9));
        r.s.configure(with("b", 0));
        assert_eq!(r.s.config().unwrap().creds.fast_token.as_ref().unwrap().count, Some(0));
    }

    /// The host's acknowledgement of an issued token, by the command or
    /// by a configure that carries it, makes it the one presented; one of
    /// a token no longer pending changes nothing; a configure with the
    /// stored token leaves the issued one pending, and one with a third
    /// token (a device linked again) drops it.
    #[test]
    fn an_issued_token_is_stored_only_on_the_hosts_word() {
        let token = |t: &str, count: u32| {
            let mut f = FastToken::new(t, "HT-SHA-256-NONE");
            f.count = Some(count);
            f
        };
        let with = |t: Option<FastToken>| {
            let mut c = config();
            c.creds.fast_token = t;
            c
        };
        let stored = |r: &Rig| r.s.config().unwrap().creds.fast_token.as_ref().map(|t| t.token.clone());
        let mut r = Rig::new(with(Some(token("t1", 4))));
        r.s.issued = Some(token("t2", 0));
        r.cmd(Command::FastTokenStored("t9".into()));
        assert_eq!((stored(&r).as_deref(), r.s.issued_fast_token().is_some()), (Some("t1"), true), "stale");
        r.cmd(Command::FastTokenStored("t2".into()));
        assert_eq!((stored(&r).as_deref(), r.s.issued_fast_token().is_some()), (Some("t2"), false));

        let mut r = Rig::new(with(Some(token("t1", 4))));
        r.s.issued = Some(token("t2", 0));
        r.s.configure(with(Some(token("t1", 2))));
        assert_eq!(stored(&r).as_deref(), Some("t1"));
        assert_eq!(r.s.config().unwrap().creds.fast_token.as_ref().unwrap().count, Some(4));
        assert!(r.s.issued_fast_token().is_some(), "a host a step behind is not an acknowledgement");
        r.s.configure(with(None));
        assert!(r.s.issued_fast_token().is_some(), "nor is one that holds no token");
        r.s.configure(with(Some(token("t2", 0))));
        assert_eq!((stored(&r).as_deref(), r.s.issued_fast_token().is_some()), (Some("t2"), false));

        let mut r = Rig::new(with(Some(token("t1", 4))));
        r.s.issued = Some(token("t2", 0));
        r.s.configure(with(Some(token("linked", 0))));
        assert_eq!((stored(&r).as_deref(), r.s.issued_fast_token().is_some()), (Some("linked"), false));
    }

    /// Open a SASL2 stream offering FAST `HT-SHA-256-NONE` and PLAIN, up to
    /// the `<authenticate/>`, which is returned.
    fn sasl2_offer(r: &mut Rig) -> String {
        r.feed(Input::Opened { encrypted: true, framing: Framing::Open });
        let _ = r.wire();
        r.bytes(
            "<?xml version='1.0'?><stream:stream xmlns='jabber:client' \
             xmlns:stream='http://etherx.jabber.org/streams' id='s1' from='example.test' version='1.0'>\
             <stream:features><authentication xmlns='urn:xmpp:sasl:2'><mechanism>PLAIN</mechanism>\
             <inline><fast xmlns='urn:xmpp:fast:0'><mechanism>HT-SHA-256-NONE</mechanism></fast></inline>\
             </authentication></stream:features>",
        );
        r.wire()
    }

    /// The count and the refusal are about the token the dial presented:
    /// a host that configured another one meanwhile keeps it, its count
    /// untouched, and the events name the one presented.
    #[test]
    fn the_count_and_the_refusal_name_the_token_presented() {
        let mut c = config();
        c.creds.fast_token = Some(FastToken::new("old", "HT-SHA-256-NONE"));
        let mut r = Rig::new(c);
        r.cmd(Command::Connect);
        let auth = sasl2_offer(&mut r);
        assert!(auth.contains("mechanism='HT-SHA-256-NONE'"), "{auth}");
        let used = r.notable().iter().find_map(|e| match e {
            Event::FastTokenUsed { count, token } => Some((*count, token.clone())),
            _ => None,
        });
        assert_eq!(used, Some((1, "old".to_owned())));
        let mut newer = config();
        let mut t = FastToken::new("new", "HT-SHA-256-NONE");
        t.count = Some(3);
        newer.creds.fast_token = Some(t);
        r.s.configure(newer);
        r.events();
        r.bytes("<failure xmlns='urn:xmpp:sasl:2'><not-authorized xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/></failure>");
        let evs = r.notable();
        let refused = evs.iter().find_map(|e| match e {
            Event::FastTokenRejected { condition, token } => Some((condition.clone(), token.clone())),
            _ => None,
        });
        assert_eq!(refused, Some((Some("not-authorized".to_owned()), Some("old".to_owned()))), "{evs:?}");
        let held = r.s.config().unwrap().creds.fast_token.clone().unwrap();
        assert_eq!((held.token.as_str(), held.count), ("new", Some(3)), "the newer token is not the one that died");
    }

    /// The account's only credential refused as dead is kept, nothing says
    /// it was rejected, and the auth error asks for a relink; refused for
    /// anything else it is kept and the error does not.
    #[test]
    fn a_sole_token_refused_is_kept_and_the_auth_error_says_relink() {
        for (condition, relink) in [("not-authorized", true), ("credentials-expired", true), ("account-disabled", true), ("temporary-auth-failure", false), ("malformed-request", false), ("aborted", false)] {
            let mut c = config();
            c.creds.password = String::new();
            c.creds.fast_token = Some(FastToken::new("only", "HT-SHA-256-NONE"));
            let mut r = Rig::new(c);
            r.cmd(Command::Connect);
            let _ = sasl2_offer(&mut r);
            r.events();
            r.bytes(&format!(
                "<failure xmlns='urn:xmpp:sasl:2'><{condition} xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/></failure>"
            ));
            let evs = r.notable();
            assert!(!evs.iter().any(|e| matches!(e, Event::FastTokenRejected { .. })), "{condition}: {evs:?}");
            let err = evs.iter().find_map(|e| match e {
                Event::AuthError { condition, relink, .. } => Some((condition.clone(), *relink)),
                _ => None,
            });
            assert_eq!(err, Some((Some(condition.to_owned()), relink)), "{condition}: {evs:?}");
            assert_eq!(r.s.config().unwrap().creds.fast_token.as_ref().map(|t| t.token.as_str()), Some("only"));
        }
    }

    /// Close keeps what changes the host's records -- a token used, issued
    /// or refused, an OAuth token refused, an ack -- and drops the rest.
    #[test]
    fn close_keeps_the_credential_and_ack_events() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.ready_fresh("sid-1");
        r.events();
        r.s.event(Event::FastTokenUsed { count: 2, token: "a".into() });
        r.s.event(Event::FastTokenIssued { token: "b".into(), expiry: None, mechanism: "HT-SHA-256-NONE".into() });
        r.s.event(Event::Stanza { h: 1, stanza: message("in") });
        r.s.event(Event::FastTokenRejected { condition: Some("not-authorized".into()), token: Some("a".into()) });
        r.s.event(Event::OAuthTokenRejected { condition: "not-authorized".into() });
        r.s.event(Event::Acked(vec![message("m1")]));
        r.cmd(Command::Close);
        let names: Vec<String> = r
            .notable()
            .iter()
            .map(|e| format!("{e:?}").split([' ', '(']).next().unwrap_or_default().to_owned())
            .collect();
        assert_eq!(
            names,
            ["FastTokenUsed", "FastTokenIssued", "FastTokenRejected", "OAuthTokenRejected", "Acked", "State"],
        );
    }

    /// The pieces of a redirect on their own: direct TLS stays direct TLS
    /// and keeps its port unless one is named, a WebSocket endpoint is never
    /// moved by `<see-other-host/>`, a domain still being looked up goes to
    /// STARTTLS on 5222, an IPv6 literal must end at its bracket, and
    /// `<see-other-uri/>` must name a ws:// or wss:// URI with no spaces or
    /// control characters in it.
    #[test]
    fn a_redirect_keeps_the_kind_of_the_endpoint_it_replaces_and_refuses_what_is_not_one() {
        let direct = Endpoint::DirectTls { host: "a.example.test".into(), port: 5223 };
        let to = redirect_host(&direct, "b.example.test");
        assert!(matches!(&to, Ok(Endpoint::DirectTls { host, port: 5223 }) if host == "b.example.test"), "{to:?}");
        let to = redirect_host(&direct, "b.example.test:443");
        assert!(matches!(&to, Ok(Endpoint::DirectTls { port: 443, .. })), "{to:?}");
        let ws = Endpoint::WebSocket { url: "wss://a.example.test/ws".into() };
        assert_eq!(redirect_host(&ws, "b.example.test").unwrap_err(), "a WebSocket endpoint is redirected with see-other-uri");
        let to = redirect_host(&Endpoint::Srv, "[::1]");
        assert!(matches!(&to, Ok(Endpoint::StartTls { host, port: 5222 }) if host == "::1"), "{to:?}");
        assert_eq!(split_host_port("[::1]5222").unwrap_err(), "text after the IPv6 literal");
        assert_eq!(redirect_uri("https://b.example.test/ws", false).unwrap_err(), "not a ws:// or wss:// URI");
        assert_eq!(
            redirect_uri("wss://b.example.test/a b", true).unwrap_err(),
            "the URI has spaces or control characters in it"
        );
        assert_eq!(redirect_uri("wss://b.example.test/\u{7}", true).unwrap_err(), "the URI has spaces or control characters in it");
        let to = redirect_uri(" ws://b.example.test/ws ", false);
        assert!(matches!(&to, Ok(Endpoint::WebSocket { url }) if url == "ws://b.example.test/ws"), "{to:?}");
    }

    /// A WebSocket stream is moved with `<close see-other-uri/>` (RFC 7395
    /// §3.6.1); a `<see-other-host/>` on one has no URI to dial and is not
    /// followed, the stream error's condition kept on the event.
    #[test]
    fn see_other_host_on_a_websocket_stream_is_not_followed() {
        let mut cfg = config();
        cfg.endpoint = Endpoint::WebSocket { url: "wss://example.test/xmpp-websocket".into() };
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        r.orders();
        r.events();
        r.feed(Input::Opened { encrypted: true, framing: Framing::Framed });
        r.bytes("<open xmlns='urn:ietf:params:xml:ns:xmpp-framing' from='example.test' id='o' version='1.0'/>");
        r.bytes(&format!(
            "<stream:error xmlns:stream='http://etherx.jabber.org/streams'>\
             <see-other-host xmlns='urn:ietf:params:xml:ns:xmpp-streams'>ws2.example.test</see-other-host></stream:error>"
        ));
        let evs = r.notable();
        let Some(Event::Disconnected { reason, condition }) = evs.first() else { panic!("{evs:?}") };
        assert!(reason.ends_with("is not followed: a WebSocket stream is redirected with see-other-uri, not see-other-host"), "{reason}");
        assert_eq!(condition.as_deref(), Some("see-other-host"));
        assert!(!r.orders().iter().any(|o| matches!(o, Output::Dial(_))), "nothing is dialled");
    }

    /// Until the shell says what the transport is, the status reads the
    /// endpoint dialled: a direct TLS one says so, with its host and port,
    /// and a domain still being looked up names no host at all.
    #[test]
    fn before_the_shell_speaks_the_link_is_the_endpoint_dialled() {
        let mut cfg = config();
        cfg.endpoint = Endpoint::DirectTls { host: "xmpp.example.test".into(), port: 5223 };
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        let l = r.s.status(r.now()).link;
        assert_eq!((l.host.as_str(), l.port, l.direct_tls, l.endpoint_source), ("xmpp.example.test", 5223, true, "manual"));
        assert_eq!(l.transport, "", "nothing is open yet");

        let mut cfg = config();
        cfg.endpoint = Endpoint::Srv;
        let mut r = Rig::new(cfg);
        r.cmd(Command::Connect);
        let l = r.s.status(r.now()).link;
        assert_eq!((l.host.as_str(), l.port, l.direct_tls, l.endpoint_source), ("", 0, false, ""));
        r.feed(Input::Opened { encrypted: false, framing: Framing::Open });
        assert_eq!(r.s.status(r.now()).link.transport, "tcp");
    }

    /// A URL without a scheme is read as `ws://`'s: no TLS, port 80 unless
    /// one is named.
    #[test]
    fn a_url_without_a_scheme_names_its_host_and_port_as_plain() {
        assert_eq!(url_host_port("chat.example.test:5280/ws"), ("chat.example.test".into(), 5280, false));
        assert_eq!(url_host_port("chat.example.test"), ("chat.example.test".into(), 80, false));
    }

    /// The network word on a connected stream without stream management:
    /// there is no `<r/>` to probe it with, so it is dialled again at once.
    #[test]
    fn network_changed_redials_a_connected_stream_that_cannot_be_probed() {
        let mut r = Rig::new(config());
        r.cmd(Command::Connect);
        r.login_offering("<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/>");
        let _ = r.wire();
        r.bytes(
            "<iq type='result' id='bind'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'>\
             <jid>me@example.test/desk</jid></bind></iq>",
        );
        let st = r.s.status(r.now());
        assert!(st.state == "connected" && !st.sm_enabled, "{st:?}");
        r.orders();
        r.events();
        assert!(r.cmd(Command::NetworkChanged));
        assert_eq!(r.wire(), "", "no probe goes out");
        let orders = r.orders();
        assert!(matches!(orders.as_slice(), [Output::Shutdown { polite: false }, Output::Dial(_)]), "{orders:?}");
        assert_eq!(r.states(), ["connecting"]);
    }
}

/// The host and port of a WebSocket URL, and whether it is `wss://`; ""
/// and 0 for what it does not say.
fn url_host_port(url: &str) -> (String, u16, bool) {
    let (secure, rest) = match url.split_once("://") {
        Some((scheme, rest)) => (scheme.eq_ignore_ascii_case("wss"), rest),
        None => (false, url),
    };
    let authority = rest.split(['/', '?', '#']).next().unwrap_or_default();
    let authority = authority.rsplit('@').next().unwrap_or_default();
    let default = if secure { 443 } else { 80 };
    if let Some(v6) = authority.strip_prefix('[') {
        let (host, after) = v6.split_once(']').unwrap_or((v6, ""));
        let port = after.strip_prefix(':').and_then(|p| p.parse().ok()).unwrap_or(default);
        return (host.to_owned(), port, secure);
    }
    match authority.rsplit_once(':') {
        Some((host, port)) => (host.to_owned(), port.parse().unwrap_or(default), secure),
        None => (authority.to_owned(), default, secure),
    }
}
