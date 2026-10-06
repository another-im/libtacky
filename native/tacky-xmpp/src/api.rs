//! The vocabulary a host speaks to a session driver.
//!
//! Split out of `runner` so that there can be more than one shell of the session.
//! `runner` dials a socket from a thread and needs `net`; `browser` drives the
//! same [`crate::stream::Stream`] from a browser's WebSocket callbacks and
//! cannot have a socket at all. What a host asks for ([`Config`],
//! [`Endpoint`]) and what it is told ([`Event`], [`Status`], [`STATES`]) is
//! the same either way, and a host that changes driver should not have to
//! change a line -- so the types live here, where neither driver owns them,
//! and both re-export them under their own names for compatibility.
//!
//! Nothing in this module does any I/O.

use std::time::Duration;

use jid::Jid;
use minidom::Element;

use crate::auth::Credentials;
use crate::stream::Mode;
use crate::xmlstream::Framing;
#[cfg(feature = "net")]
use crate::transport::TlsTrust;

/// Where and how to connect.
#[derive(Debug, Clone)]
pub enum Endpoint {
    /// TCP, upgraded in place by STARTTLS. Legacy, but still the common case.
    StartTls {
        /// Host to dial.
        host: String,
        /// Port, conventionally 5222.
        port: u16,
    },
    /// TLS from the first byte (XEP-0368). The modern native path.
    DirectTls {
        /// Host to dial.
        host: String,
        /// Port, conventionally 5223.
        port: u16,
    },
    /// RFC 7395 over `wss://`. The only option in a browser.
    WebSocket {
        /// Full `wss://host/xmpp-websocket` URL.
        url: String,
    },
    /// Nothing named by hand: look the domain up (RFC 6120 §3.2.1). The
    /// runner asks DNS for `_xmpps-client._tcp` (XEP-0368, direct TLS) and
    /// `_xmpp-client._tcp` (STARTTLS) SRV records, tries each target in
    /// priority and weight order, and falls back to the domain itself on
    /// 5222 with STARTTLS when there are none or the lookup fails -- which
    /// on Android it always does, since the system resolver's configuration
    /// is not readable there; see `srv` -- and, when none of those answers,
    /// the `wss://` endpoint the domain's XEP-0156 host-meta names. In a
    /// browser it is that endpoint (the document fetched once per runner),
    /// or the conventional `wss://<domain>/xmpp-websocket` without one. A
    /// host that knows where its server is names it instead.
    Srv,
}

impl core::fmt::Display for Endpoint {
    /// How the driver's log names it: `starttls host:port`, `direct-tls
    /// host:port`, `websocket url`, `srv` (not yet resolved).
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::StartTls { host, port } => write!(f, "starttls {host}:{port}"),
            Self::DirectTls { host, port } => write!(f, "direct-tls {host}:{port}"),
            Self::WebSocket { url } => write!(f, "websocket {url}"),
            Self::Srv => f.write_str("srv"),
        }
    }
}

impl Endpoint {
    /// Which framing this endpoint implies.
    pub fn framing(&self) -> Framing {
        match self {
            Self::WebSocket { .. } => Framing::Framed,
            // An SRV target is a TCP endpoint of one kind or the other.
            _ => Framing::Open,
        }
    }
}


/// Where and how to connect, and how hard to keep trying.
#[derive(Debug, Clone)]
pub struct Config {
    /// The XMPP domain: what goes in the stream header's `to`, what the TLS
    /// certificate must name, and the domain of the account.
    pub domain: String,
    /// Where to dial.
    pub endpoint: Endpoint,
    /// SASL credentials. Ignored in [`Mode::Bare`].
    pub creds: Credentials,
    /// Resource to request at bind, if any.
    pub resource: Option<String>,
    /// Client session or pre-authentication stream.
    pub mode: Mode,
    /// Redial after a transport failure, following [`Config::backoff`].
    pub auto_reconnect: bool,
    /// Give up a dial that neither succeeds nor fails within this long. A
    /// firewall that drops packets leaves a socket half-open with nothing to
    /// react to; this is what reacts. Zero disables it.
    pub connect_timeout: Duration,
    /// Give up a connection whose server has not answered an `<r/>` sent
    /// behind a stanza within this long. A socket the network dropped
    /// without a FIN takes the write and answers nothing, and without this
    /// the stanza sat unconfirmed until the kernel's own retransmit timer
    /// failed the socket, minutes to a quarter of an hour later. XEP-0198
    /// §6 lets a client treat an unanswered `<r/>` as a lost connection;
    /// the runner then ends it as a transport failure and the resume
    /// replays what was in flight. Generous, because a server answers
    /// `<r/>` at once and only a dead path takes longer.
    pub ack_timeout: Duration,
    /// How long an `<r/>` sent as a *probe* -- on `network_changed`, on a
    /// wall-clock jump, or as the idle keepalive -- waits for its `<a/>`
    /// before the connection is given up as dead. Short, unlike
    /// `ack_timeout`: an idle link that cannot answer a one-byte request
    /// in a second is a link the network has already dropped, and a phone
    /// coming back from sleep must not look at a stale "connected" for
    /// longer than that (LIVENESS.md §2). Zero means `ack_timeout`. The
    /// floor, not the figure: the runner keeps a smoothed round trip from
    /// every answered `<r/>` and a probe waits `max(probe_grace, 3 × srtt)`,
    /// capped at [`PROBE_GRACE_MAX`](crate::session::PROBE_GRACE_MAX), so a slow link (2G) is not declared
    /// dead for being slow (LIVENESS.md §9.2.4).
    pub probe_grace: Duration,
    /// How long a dial that carries a resume id may take to reach
    /// `<resumed/>` or `<failed/>`. Past it the id is dropped and the
    /// runner binds afresh at once: recovery is tried first, and for this
    /// long only. Zero leaves the connect watchdog alone.
    pub resume_timeout: Duration,
    /// The idle keepalive: when nothing has been read for this long, an
    /// `<r/>` goes out under `probe_grace` -- or, on a client stream whose
    /// server has no stream management, an XEP-0199 ping to the server,
    /// whose answer the session keeps to itself. This is what finds a socket the network dropped
    /// without a FIN while nobody was sending -- the usual end of a
    /// phone's sleep. Zero disables it.
    pub ping_interval: Duration,
    /// Delays before successive reconnect attempts; the last repeats. A
    /// dial that fails within [`FAST_FAILURE`](crate::session::FAST_FAILURE) of starting waits at most
    /// [`FAST_FAILURE_WAIT`](crate::session::FAST_FAILURE_WAIT) whatever the entry says (LIVENESS.md §9.2.3):
    /// an instant failure -- no route, no resolver, a refused port -- is
    /// the network not being there yet, which a long wait only makes worse.
    pub backoff: Vec<Duration>,
    /// Allow SASL over a plain [`Endpoint::StartTls`] connection whose server
    /// never offers `<starttls/>`. Off by default (see
    /// [`crate::stream::Stream::with_allow_plain`]); set this only for a domain the caller
    /// already knows is unobservable without it, such as `.onion`/`.i2p`.
    pub allow_plain: bool,
    /// The XEP-0388 user-agent id: a UUID the host generates once per
    /// installation and keeps. XEP-0484 FAST tokens are issued per user-agent
    /// id, so two devices sharing one keep invalidating each other's tokens.
    /// Without it the driver derives one from `user@domain/resource`, which
    /// is stable but only as distinct as the resource is (see
    /// [`Stream::user_agent_id`](crate::stream::Stream::user_agent_id)).
    pub user_agent_id: Option<String>,
    /// A name for this device in the user agent (`<device/>`), for the user
    /// to recognise the session by in a session list. Optional.
    pub device_name: Option<String>,
    /// The client's name for `<user-agent><software/>` and the Bind 2
    /// `<tag/>` (what a server prefixes a generated resource with), e.g.
    /// "Example (Qt)". `None` keeps the library's default.
    pub software: Option<String>,
    /// The `HT-SHA-256-*` mechanism to request a FAST token for, in place of
    /// the strongest one the stream can bind (see
    /// [`Stream::with_fast_request`](crate::stream::Stream::with_fast_request)).
    /// For a token that is going to another device: the one signing in from
    /// a QR code cannot compute a binding it did not negotiate, so the
    /// device that asks on its behalf asks for `HT-SHA-256-NONE`. When the
    /// server does not list the mechanism, no token is requested.
    pub fast_request_mechanism: Option<String>,
    /// Dial to discover the server's OAuth provider rather than to sign in
    /// (XEP-0493; see
    /// [`Stream::with_oauth_discover`](crate::stream::Stream::with_oauth_discover)):
    /// an [`Event::OAuthDiscovery`] and then an [`Event::AuthError`] whose
    /// reason starts "authentication failed: OAuth discovery complete".
    pub oauth_discover: bool,
    /// Which certificates to accept, over and above the machine's own trust
    /// store. See `TlsTrust` in the transport module; the default accepts
    /// the native store only.
    ///
    /// Absent without `net`, and not by omission: in a browser the TLS
    /// handshake belongs to the browser, which has its own trust store and its
    /// own UI for refusing a certificate. A field a host could set and that
    /// nothing could honour would be worse than no field.
    #[cfg(feature = "net")]
    pub tls_trust: TlsTrust,
    /// SRV records answered by this instead of the system's resolver, for
    /// a test of what the runner makes of an answer (a domain that says it
    /// offers no service, a set of targets to walk). `None`: the resolver.
    #[doc(hidden)]
    #[cfg(feature = "net")]
    pub srv_lookup: Option<crate::srv::SrvLookup>,
}

impl Config {
    /// A client-session config with the default retry policy: no automatic
    /// reconnect, a 20 s connect watchdog, a 60 s ack timeout, a 1 s probe
    /// grace, a 5 s resume deadline, a 90 s idle keepalive, and
    /// 1/2/3/5/10/15/30 s backoff (LIVENESS.md §3, §9.2.3).
    pub fn new(domain: impl Into<String>, endpoint: Endpoint, creds: Credentials) -> Self {
        Self {
            domain: domain.into(),
            endpoint,
            creds,
            resource: None,
            mode: Mode::Client,
            auto_reconnect: false,
            connect_timeout: Duration::from_secs(20),
            ack_timeout: Duration::from_secs(60),
            probe_grace: Duration::from_secs(1),
            resume_timeout: Duration::from_secs(5),
            ping_interval: Duration::from_secs(90),
            backoff: [1, 2, 3, 5, 10, 15, 30].iter().map(|s| Duration::from_secs(*s)).collect(),
            allow_plain: false,
            user_agent_id: None,
            device_name: None,
            software: None,
            fast_request_mechanism: None,
            oauth_discover: false,
            #[cfg(feature = "net")]
            tls_trust: TlsTrust::native(),
            #[cfg(feature = "net")]
            srv_lookup: None,
        }
    }
}

/// The unified connection state, as a name the host can show.
///
/// `suspended` is the host's doing: the socket was dropped on purpose without
/// a stream footer, so the server keeps the XEP-0198 session and delivers to
/// it again on the next `connect`. Nothing retries out of it; it ends with
/// `connect`, `close`, or a new dial.
///
/// `offline` is the host's word too (LIVENESS.md §9): `Runner::set_online`
/// said there is no network, so a session that would otherwise be `waiting`
/// or dialling holds its resume id and its queues and does not count the
/// failure. It dials the moment the host says the network is back, on
/// `Runner::network_changed`, or on its own every [`OFFLINE_RETRY`](crate::session::OFFLINE_RETRY), a
/// host's word about the network being one thing it may be wrong about.
pub const STATES: [&str; 8] = [
    "disconnected",
    "connecting",
    "authenticating",
    "binding",
    "connected",
    "waiting",
    "suspended",
    "offline",
];

/// What the host sees.
///
/// `Debug` is written out rather than derived so that a FAST token never
/// reaches a log line through `{:?}` (§4.11): it prints `<redacted>`.
pub enum Event {
    /// The unified state changed; one of [`STATES`].
    State(&'static str),
    /// Negotiation finished. Stanzas flow. Follows `State("connected")`.
    Ready {
        /// The bound JID. On a resume, the JID bound by the session being
        /// resumed.
        jid: Option<Jid>,
        /// Whether an XEP-0198 resume succeeded rather than a fresh bind.
        resumed: bool,
        /// The namespaces the server's post-authentication
        /// `<stream:features/>` offered, in order: what this session may use
        /// beyond stanzas. `urn:xmpp:sm:3` when stream management was
        /// offered, `urn:xmpp:csi:0` when XEP-0352 is available (the driver
        /// speaks it itself; see `set_active`), `urn:xmpp:features:rosterver`
        /// and whatever else the server advertises. Empty for a component or
        /// a bare stream.
        features: Vec<String>,
        /// What XEP-0386 Bind 2 enabled inline, when the server offered
        /// SASL2: `urn:xmpp:carbons:2` means carbons are already on and a
        /// host that enables them after Ready should not; `urn:xmpp:sm:3`
        /// means stream management was enabled in the bind (`sm_enabled` in
        /// [`Status`] says the same). Empty on the RFC 6120 path and on a
        /// resume.
        inline: Vec<String>,
    },
    /// The server issued an XEP-0484 FAST token for this account and this
    /// device (user-agent id): on a password login because the driver asked,
    /// on a token login because the server rotated it. The host stores it as
    /// a credential in place of any it held (its count starting at 0), and
    /// offers it as [`Credentials::fast_token`] on the next process's
    /// connect -- or shows it in a QR code for a second device to sign in
    /// with. Once it is stored the host says so (`Command::FastTokenStored`,
    /// or a configure that carries it): only from then on do the driver's
    /// own redials present it. Until then they present the token stored
    /// before, which the server keeps honouring until the new one has been
    /// used once, so a process killed before the store leaves the host with
    /// a token that still works (the state machine is in the `session`
    /// module docs). The one exception is a token presented with
    /// `invalidate`: it is gone once it has worked, and its replacement is
    /// presented at once.
    FastTokenIssued {
        /// The token.
        token: String,
        /// When the server will stop accepting it, as it wrote it (XEP-0082),
        /// if it said.
        expiry: Option<String>,
        /// The `HT-SHA-256-*` mechanism the token is bound to. Presenting it
        /// with another does not work.
        mechanism: String,
    },
    /// The FAST token the driver presented is dead and the driver has
    /// forgotten it: the server refused it with `not-authorized`,
    /// `credentials-expired` or `account-disabled` (one past its stored
    /// expiry is presented all the same, since the device's clock may run
    /// ahead of the server's) while a password or an OAuth token is
    /// configured, or it signed in with `invalidate` and nothing replaced
    /// it (`invalidated`). The host forgets it -- that token, not a newer
    /// one it may have stored since. With a password the driver has
    /// already signed in with that (and a `FastTokenIssued` follows the
    /// Ready); with an OAuth token it is signing in with that.
    ///
    /// Not said when the token is the account's only credential: the
    /// driver keeps it, and the [`Event::AuthError`] that ends the attempt
    /// carries `relink` -- a transient fault on the server must not delete
    /// the only way the device has to sign in. Nor for any other
    /// condition (`temporary-auth-failure`, ...): the token is kept and the
    /// attempt ends with an `AuthError` without `relink`.
    FastTokenRejected {
        /// The SASL condition, `not-authorized` in the usual case.
        condition: Option<String>,
        /// The token that died, for the host to compare with what it holds.
        token: Option<String>,
    },
    /// The driver presented a FAST token, and this is the `count` it
    /// carried (XEP-0484 §3.3): the host stores it beside that token -- and
    /// only that one, when it holds it still -- so the next process's first
    /// presentation counts on from it.
    FastTokenUsed {
        /// The count sent, one more than the one before.
        count: u32,
        /// The token it was sent with.
        token: String,
    },
    /// The server refused the OAuth token (XEP-0493). The driver has
    /// forgotten it, so no redial presents it again, and the host gets a
    /// new one. With a password configured the driver has already signed
    /// in with that; without one an [`Event::AuthError`] follows.
    OAuthTokenRejected {
        /// The SASL condition, `not-authorized` in the usual case (or the
        /// RFC 7628 `status`, `invalid_token`, when the failure named none).
        condition: String,
    },
    /// What a discovery dial ([`Config::oauth_discover`]) found: the URL
    /// of the server's OAuth provider metadata, and the scope it wants.
    OAuthDiscovery {
        /// The RFC 7628 `openid-configuration` URL.
        url: String,
        /// The scope to ask a token for, empty when the server named none.
        scope: String,
    },
    /// An inbound stanza and the `h` to report back through the driver's
    /// `handled`, then released with its `durable`.
    Stanza {
        /// The stream's count of this stanza.
        h: u32,
        /// The stanza.
        stanza: Element,
    },
    /// The server acknowledged these stanzas, oldest first.
    Acked(Vec<Element>),
    /// A transport failure that will be retried. `State("waiting")` follows.
    ConnError {
        /// Human-readable reason.
        reason: String,
        /// The `<stream:error/>` condition when the server ended the stream
        /// with one (`policy-violation`, `system-shutdown`,
        /// `connection-timeout`, ...), so a host can stop a retry loop the
        /// driver cannot judge. `None` for a socket-level failure. A
        /// `conflict` never arrives here: it is [`Event::AuthError`].
        condition: Option<String>,
        /// How long the driver waits before the next attempt: the entry of
        /// [`Config::backoff`] this attempt lands on. A host shows it as
        /// "reconnecting in N s"; [`Status::retry_in_ms`] has what is left of
        /// it later. A `connect` or `network_changed` cuts it short.
        retry_in: Duration,
    },
    /// A transport failure that will not be retried (reconnect is off).
    /// `State("disconnected")` follows.
    Disconnected {
        /// Human-readable reason.
        reason: String,
        /// The `<stream:error/>` condition, as on [`Event::ConnError`].
        condition: Option<String>,
    },
    /// Authentication or binding was refused. Never retried;
    /// `State("disconnected")` follows.
    AuthError {
        /// Human-readable reason.
        reason: String,
        /// The XMPP condition when there was one: `not-authorized`,
        /// `conflict` (pick another resource and connect again -- whether
        /// the bind was refused with it or a `<stream:error/>` carried it,
        /// which is how a server that let the *other* session win says so),
        /// …
        condition: Option<String>,
        /// The account's only credential, a FAST token, was refused as dead
        /// (`not-authorized`, `credentials-expired`, `account-disabled`)
        /// with no password and no OAuth token to fall back on: the device
        /// has to be linked again (a new sign-in link from a device that
        /// holds the password). The driver keeps the token, and so should
        /// the host, so a refusal that was the server's mistake does not
        /// lock the device out for good.
        relink: bool,
    },
    /// A line of the driver's own diagnostic log: what it resolved, which
    /// address it dialled and why that failed, the TLS upgrade, the bind,
    /// the reconnect schedule. The driver has no logger of its own and no
    /// stderr worth writing to (it is a static library inside someone
    /// else's process), so the lines come out here and the host files them
    /// with its own log, under its own level filter. Never a stanza: the
    /// host sees those as [`Event::Stanza`] and logs them itself.
    Log {
        /// `verbose`, `debug`, `info` or `warning`, the host's vocabulary.
        level: &'static str,
        /// One line, no trailing newline.
        text: String,
    },
    /// The XML console (only while the host has it on, see
    /// `Command::SetConsole`): one top-level element written to or read
    /// from the stream -- the headers, SASL, stream management's `<r/>` and
    /// `<a/>` and every stanza -- with credentials redacted and the text
    /// bounded ([`crate::console`]).
    Console {
        /// `in` (from the server) or `out` (to it).
        dir: &'static str,
        /// The element as text.
        xml: String,
        /// Its whole size in bytes, before redaction and truncation.
        bytes: usize,
    },
}

impl core::fmt::Debug for Event {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Event::State(s) => f.debug_tuple("State").field(s).finish(),
            Event::Ready { jid, resumed, features, inline } => f
                .debug_struct("Ready")
                .field("jid", jid)
                .field("resumed", resumed)
                .field("features", features)
                .field("inline", inline)
                .finish(),
            Event::FastTokenIssued { token: _, expiry, mechanism } => f
                .debug_struct("FastTokenIssued")
                .field("token", &"<redacted>")
                .field("expiry", expiry)
                .field("mechanism", mechanism)
                .finish(),
            Event::FastTokenRejected { condition, token: _ } => f
                .debug_struct("FastTokenRejected")
                .field("condition", condition)
                .field("token", &"<redacted>")
                .finish(),
            Event::FastTokenUsed { count, token: _ } => f
                .debug_struct("FastTokenUsed")
                .field("count", count)
                .field("token", &"<redacted>")
                .finish(),
            Event::OAuthTokenRejected { condition } => {
                f.debug_struct("OAuthTokenRejected").field("condition", condition).finish()
            }
            Event::OAuthDiscovery { url, scope } => {
                f.debug_struct("OAuthDiscovery").field("url", url).field("scope", scope).finish()
            }
            Event::Stanza { h, stanza } => f.debug_struct("Stanza").field("h", h).field("stanza", stanza).finish(),
            Event::Acked(v) => f.debug_tuple("Acked").field(v).finish(),
            Event::ConnError { reason, condition, retry_in } => f
                .debug_struct("ConnError")
                .field("reason", reason)
                .field("condition", condition)
                .field("retry_in", retry_in)
                .finish(),
            Event::Disconnected { reason, condition } => {
                f.debug_struct("Disconnected").field("reason", reason).field("condition", condition).finish()
            }
            Event::AuthError { reason, condition, relink } => f
                .debug_struct("AuthError")
                .field("reason", reason)
                .field("condition", condition)
                .field("relink", relink)
                .finish(),
            Event::Log { level, text } => f.debug_struct("Log").field("level", level).field("text", text).finish(),
            // Redacted already, and possibly long: the size says enough.
            Event::Console { dir, xml: _, bytes } => {
                f.debug_struct("Console").field("dir", dir).field("bytes", bytes).finish()
            }
        }
    }
}

/// A snapshot for diagnostics, the UI and tests.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Status {
    /// One of [`STATES`].
    pub state: &'static str,
    /// A transport thread is attached.
    pub connected: bool,
    /// Negotiation has finished on the current connection.
    pub ready: bool,
    /// XEP-0198 is active on the current connection.
    pub sm_enabled: bool,
    /// The current connection is TLS: direct, upgraded by STARTTLS, or `wss://`.
    /// False on a plain TCP or `ws://` stream, so a host can say which it is
    /// rather than assume.
    pub encrypted: bool,
    /// A resume id is held, so the next connect will try to resume.
    pub resumable: bool,
    /// The current connection's server offered XEP-0352, so `set_active`
    /// reaches the wire. False between connections.
    pub csi: bool,
    /// Stanzas sent and not yet acknowledged.
    pub unacked: usize,
    /// Stanzas waiting for the stream to become ready.
    pub pending: usize,
    /// The highest `h` acked, or ackable, to the server.
    pub durable_h: u32,
    /// Consecutive reconnect attempts so far; zero once connected.
    pub attempt: u32,
    /// While `waiting`: milliseconds until the scheduled attempt, zero once
    /// it is due. `None` in every other state.
    pub retry_in_ms: Option<u64>,
    /// The last failure, cleared when a connection becomes ready.
    pub last_error: Option<String>,
    /// What the current connection is made of; all empty between
    /// connections.
    pub link: LinkInfo,
}

/// What a connection is made of, for a "connection info" screen: the
/// transport the shell dialled and the negotiation the stream did on it.
/// A field nobody could know is empty (`""`, 0, false), never a guess.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LinkInfo {
    /// `tcp` (RFC 6120, STARTTLS or direct TLS) or `websocket` (RFC 7395).
    pub transport: &'static str,
    /// The host dialled: the SRV target, the manual host, or the WebSocket
    /// URL's host.
    pub host: String,
    /// The port dialled.
    pub port: u16,
    /// Whether TLS came from the first byte (XEP-0368 direct TLS, or
    /// `wss://`) rather than by STARTTLS.
    pub direct_tls: bool,
    /// How the endpoint was found: `srv` (looked up: the domain's SRV
    /// records, or the domain on 5222 for want of any), `host-meta`
    /// (XEP-0156), `manual` (named in the config), "" when the shell did
    /// not say.
    pub endpoint_source: &'static str,
    /// `TLSv1.3`, `TLSv1.2`, or "" on a plain connection and where the
    /// shell does not see the TLS (a browser's WebSocket).
    pub tls_version: String,
    /// The negotiated cipher suite as rustls names it
    /// (`TLS13_AES_256_GCM_SHA384`), or "".
    pub cipher: String,
    /// The channel binding authentication used (`tls-exporter`,
    /// `tls-server-end-point`, `tls-unique`), "" for none.
    pub channel_binding: &'static str,
    /// The SASL mechanism used.
    pub sasl_mechanism: String,
    /// XEP-0388 SASL2.
    pub sasl2: bool,
    /// XEP-0484 FAST: offered by the server, or a token was used.
    pub fast: bool,
    /// XEP-0386 Bind 2.
    pub bind2: bool,
    /// The stream resumed an XEP-0198 session rather than binding afresh.
    pub resumed: bool,
}

