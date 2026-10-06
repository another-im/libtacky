//! The XMPP backend: tacky-xmpp's session driver behind the trait.
//!
//! One [`XmppBackend`] per account, wrapping one `Runner` -- the threaded one
//! with `net`, the browser one with `browser` alone. Nothing of the session's
//! behaviour is changed or re-implemented here: the state machine, the
//! watchdog, the backoff, the offline hold, the probe grace and resume stay
//! the runner's (LIVENESS.md §2-§3, §9). What this file adds is the mapping:
//! settings JSON to `Config` (the object `axs_configure` took until
//! 2026-09-29, which `tacky::core settings` builds now), a node
//! tree to a stanza and back, the runner's events to [`Inbound`], and the
//! bookkeeping that names acknowledged stanzas by the op that sent them.

use std::collections::VecDeque;
use std::time::Duration;

use tacky_xmpp::api::{Config, Endpoint, Event};
use tacky_xmpp::auth::{Credentials, FastToken};
use tacky_xmpp::stream::Mode;
#[cfg(feature = "net")]
use tacky_xmpp::transport::TlsTrust;
#[cfg(feature = "net")]
use tacky_xmpp::runner::Runner;
#[cfg(all(not(feature = "net"), feature = "browser"))]
use tacky_xmpp::browser::Runner;
use minidom::Element;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::backend::{
    AccountConfig, Backend, BackendError, Capabilities, ConsoleLine, Inbound, NetworkEvent, OpId, Outbound,
    Role, Status, Wake, next_op,
};
use crate::tree::{element_to_json, json_to_element};

/// What `account.add`'s `config` and `account.configure` take.
#[derive(Deserialize)]
struct ConfigArg {
    domain: String,
    /// Absent means the same as `{"kind": "srv"}`: look the domain up.
    #[serde(default)]
    endpoint: Option<EndpointArg>,
    #[serde(default)]
    username: String,
    #[serde(default)]
    password: String,
    #[serde(default)]
    resource: Option<String>,
    #[serde(default)]
    mode: Option<ModeArg>,
    #[serde(default)]
    auto_reconnect: bool,
    /// Milliseconds; absent means the runner's default, zero disables.
    #[serde(default)]
    connect_timeout_ms: Option<u64>,
    /// Milliseconds per attempt, the last repeating; absent means the default.
    #[serde(default)]
    backoff_ms: Option<Vec<u64>>,
    /// The liveness knobs (LIVENESS.md §3), milliseconds each; absent means
    /// the runner's default (60 s, 1 s, 5 s, 90 s). `ack_timeout_ms` bounds
    /// an `<r/>` sent behind a stanza; `probe_grace_ms` one sent as a probe
    /// (a network change, the keepalive); `resume_timeout_ms` a dial that
    /// carries a resume id; `ping_interval_ms` the idle keepalive, zero
    /// disabling it.
    #[serde(default)]
    ack_timeout_ms: Option<u64>,
    #[serde(default)]
    probe_grace_ms: Option<u64>,
    #[serde(default)]
    resume_timeout_ms: Option<u64>,
    #[serde(default)]
    ping_interval_ms: Option<u64>,
    /// Allow SASL over a `starttls`-kind endpoint whose server never offers
    /// `<starttls/>`. Off unless set -- normally that is a downgrade (an
    /// active MITM stripping the feature to keep SASL readable) and the
    /// stream refuses rather than falling back to plaintext. The one
    /// legitimate reason to set it is a domain the caller already knows is
    /// unobservable without XMPP-level TLS at all, such as `.onion`/`.i2p`;
    /// deciding that is the caller's job; see
    /// [`tacky_xmpp::stream::Stream::with_allow_plain`].
    #[serde(default)]
    allow_plain: bool,
    /// PEM text whose `CERTIFICATE` blocks are trusted in addition to the
    /// machine's store: a self-hosted server's own CA, or the certificate a
    /// test made for the server it started. Never *instead of* the store.
    #[serde(default)]
    tls_extra_roots_pem: Option<String>,
    /// The certificates the user accepted although they do not verify, per
    /// host: a pin of one exact leaf (`sha256`, hex) and/or an exception
    /// until `ignore_until` (seconds since the epoch); see
    /// [`tacky_xmpp::certtrust`]. Consulted only after the normal
    /// verification refused; a refusal they do not answer comes back as the
    /// `xmpp` event `CertificateUntrusted` ahead of the failure.
    #[serde(default)]
    tls_overrides: Vec<OverrideArg>,
    /// An XEP-0484 FAST token for this account and device, with the
    /// `HT-SHA-256-*` mechanism it was issued for (both come from one
    /// `fast_token` event). Tried before the password, which may then be
    /// empty; see [`tacky_xmpp::auth::FastToken`].
    #[serde(default)]
    fast_token: Option<String>,
    #[serde(default)]
    fast_token_mechanism: Option<String>,
    /// The `count` the token was last presented with (XEP-0484 §3.3), as
    /// the `FastTokenUsed` events reported it; the next presentation sends
    /// one more. Absent is 0: a token not presented yet.
    #[serde(default)]
    fast_token_count: Option<u32>,
    /// When the server said the token stops working (XEP-0082), as the
    /// `FastToken` event gave it: past it the token is not presented.
    #[serde(default)]
    fast_token_expiry: Option<String>,
    /// Present the token with `invalidate='true'` and ask for a
    /// replacement (XEP-0484 §3.5): for a token the host thinks leaked.
    /// Once, on the next sign-in with it.
    #[serde(default)]
    fast_token_invalidate: bool,
    /// The `HT-SHA-256-*` mechanism to ask a new token for, instead of the
    /// strongest one this stream can bind. For a token meant for another
    /// device -- one shown as a QR code -- which cannot present a binding
    /// it did not negotiate; that device asks for `HT-SHA-256-NONE`. When
    /// the server does not list it, no token is requested at all: one under
    /// another mechanism would be useless where it is going.
    #[serde(default)]
    fast_request_mechanism: Option<String>,
    /// An OAuth 2.0 access token (XEP-0493), presented with `OAUTHBEARER`
    /// or `X-OAUTH2` after the FAST token and before the password, which
    /// may then be empty. Empty is none. A credential: never logged.
    #[serde(default)]
    oauth_token: Option<String>,
    /// Dial only to learn the server's OAuth provider: the `xmpp` event
    /// `OAuthDiscovery` (`url`, `scope`), then an auth error whose reason
    /// says "OAuth discovery complete". Nothing secret is sent.
    #[serde(default)]
    oauth_discover: bool,
    /// The XEP-0388 user-agent id, a UUID the host keeps per installation.
    #[serde(default)]
    user_agent_id: Option<String>,
    /// A name for this device in the user agent.
    #[serde(default)]
    device_name: Option<String>,
    /// The client's name: `<software/>` in the user agent and the Bind 2 tag.
    #[serde(default)]
    software: Option<String>,
}

/// One of `tls_overrides`. Read only with `net`; the browser build parses
/// and drops them (see `config_from_arg`).
#[derive(Deserialize)]
#[cfg_attr(not(feature = "net"), allow(dead_code))]
struct OverrideArg {
    host: String,
    #[serde(default)]
    sha256: Option<String>,
    #[serde(default)]
    ignore_until: Option<u64>,
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
enum EndpointArg {
    Starttls { host: String, port: u16 },
    Directtls { host: String, port: u16 },
    Websocket { url: String },
    /// Nothing named: the domain's SRV records decide, then the domain
    /// itself on 5222 (see [`tacky_xmpp::srv`]).
    Srv,
}

#[derive(Deserialize, Default, Clone, Copy)]
#[serde(rename_all = "snake_case")]
enum ModeArg {
    #[default]
    Client,
    Bare,
    /// XEP-0114 component; `password` is the shared secret.
    Component,
}


/// Parse the settings object into the runner's [`Config`]: the JSON
/// `axs_configure` documented until 2026-09-29, byte for byte the same
/// parser. `default_mode` applies when the object names no `mode` (a
/// component core's XMPP account is an XEP-0114 component unless told
/// otherwise). Errors are the words it reported: `json: …` for a malformed
/// object, `tls_extra_roots_pem: …` for a bad trust anchor.
pub fn config_from_slice(bytes: &[u8], role: Role) -> Result<Config, String> {
    let arg: ConfigArg = serde_json::from_slice(bytes).map_err(|e| format!("json: {e}"))?;
    config_from_arg(arg, role)
}

/// [`config_from_slice`] for a value already parsed.
pub fn config_from_value(v: &Value, role: Role) -> Result<Config, String> {
    let arg: ConfigArg = ConfigArg::deserialize(v).map_err(|e| format!("json: {e}"))?;
    config_from_arg(arg, role)
}

fn config_from_arg(arg: ConfigArg, role: Role) -> Result<Config, String> {
    let default_mode = match role {
        Role::Client => ModeArg::Client,
        Role::Component => ModeArg::Component,
    };
    let endpoint = match arg.endpoint.unwrap_or(EndpointArg::Srv) {
        EndpointArg::Starttls { host, port } => Endpoint::StartTls { host, port },
        EndpointArg::Directtls { host, port } => Endpoint::DirectTls { host, port },
        EndpointArg::Websocket { url } => Endpoint::WebSocket { url },
        EndpointArg::Srv => Endpoint::Srv,
    };
    let mut cfg = Config::new(
        arg.domain,
        endpoint,
        Credentials {
            username: arg.username,
            password: arg.password,
            fast_token: match (arg.fast_token, arg.fast_token_mechanism) {
                (Some(t), Some(m)) if !t.is_empty() && !m.is_empty() => {
                    let mut token = FastToken::new(t, m);
                    token.count = arg.fast_token_count;
                    token.expiry = arg.fast_token_expiry.filter(|e| !e.is_empty());
                    token.invalidate = arg.fast_token_invalidate;
                    Some(token)
                }
                _ => None,
            },
            oauth_token: arg.oauth_token.filter(|t| !t.is_empty()),
        },
    );
    cfg.user_agent_id = arg.user_agent_id.filter(|s| !s.is_empty());
    cfg.device_name = arg.device_name.filter(|s| !s.is_empty());
    cfg.software = arg.software.filter(|s| !s.is_empty());
    cfg.fast_request_mechanism = arg.fast_request_mechanism.filter(|s| !s.is_empty());
    cfg.oauth_discover = arg.oauth_discover;
    cfg.resource = arg.resource.filter(|r| !r.is_empty());
    cfg.mode = match arg.mode.unwrap_or(default_mode) {
        ModeArg::Client => Mode::Client,
        ModeArg::Bare => Mode::Bare,
        ModeArg::Component => Mode::Component,
    };
    cfg.auto_reconnect = arg.auto_reconnect;
    cfg.allow_plain = arg.allow_plain;
    if let Some(ms) = arg.connect_timeout_ms {
        cfg.connect_timeout = Duration::from_millis(ms);
    }
    if let Some(b) = arg.backoff_ms {
        if !b.is_empty() {
            cfg.backoff = b.into_iter().map(Duration::from_millis).collect();
        }
    }
    if let Some(ms) = arg.ack_timeout_ms {
        cfg.ack_timeout = Duration::from_millis(ms);
    }
    if let Some(ms) = arg.probe_grace_ms {
        cfg.probe_grace = Duration::from_millis(ms);
    }
    if let Some(ms) = arg.resume_timeout_ms {
        cfg.resume_timeout = Duration::from_millis(ms);
    }
    if let Some(ms) = arg.ping_interval_ms {
        cfg.ping_interval = Duration::from_millis(ms);
    }
    if let Some(pem) = arg.tls_extra_roots_pem.filter(|p| !p.trim().is_empty()) {
        #[cfg(feature = "net")]
        {
            cfg.tls_trust = match TlsTrust::from_pem(&pem) {
                Ok(t) => t,
                Err(e) => return Err(format!("tls_extra_roots_pem: {e}")),
            };
        }
        #[cfg(not(feature = "net"))]
        {
            let _ = pem;
            return Err("tls_extra_roots_pem: this build's TLS is the browser's".to_owned());
        }
    }
    // Without `net` the overrides are dropped, not refused: the browser's
    // TLS is the browser's, which neither shows us the certificate nor takes
    // an answer about it, and an account whose store holds a pin from a
    // native install (a restored backup) must still connect there, judged
    // by the browser as every page is.
    #[cfg(feature = "net")]
    if !arg.tls_overrides.is_empty() {
        cfg.tls_trust.overrides = tls_overrides(arg.tls_overrides)?;
    }
    #[cfg(not(feature = "net"))]
    let _ = arg.tls_overrides;
    Ok(cfg)
}

/// `tls_overrides` as the verifier takes them; a fingerprint that is not 32
/// bytes of hex, or an entry with no host, is refused rather than dropped:
/// a pin that silently pinned nothing would fail the connect for a reason
/// nothing names.
#[cfg(feature = "net")]
fn tls_overrides(args: Vec<OverrideArg>) -> Result<Vec<tacky_xmpp::certtrust::CertOverride>, String> {
    args.into_iter()
        .map(|o| {
            if o.host.is_empty() {
                return Err("tls_overrides: an entry names no host".to_owned());
            }
            let sha256 = match o.sha256.filter(|s| !s.is_empty()) {
                None => None,
                Some(s) => Some(
                    tacky_xmpp::certtrust::parse_fingerprint(&s)
                        .ok_or_else(|| format!("tls_overrides: {s:?} is not a SHA-256 fingerprint"))?,
                ),
            };
            Ok(tacky_xmpp::certtrust::CertOverride { host: o.host, sha256, ignore_until: o.ignore_until })
        })
        .collect()
}

/// `tls_overrides` from its JSON text (an array; empty text is none), for
/// the TLS object under the transfers (`ffi::tls`), which takes the same
/// entries the settings do.
#[cfg(feature = "net")]
pub(crate) fn tls_overrides_json(text: &str) -> Result<Vec<tacky_xmpp::certtrust::CertOverride>, String> {
    if text.trim().is_empty() {
        return Ok(Vec::new());
    }
    let args: Vec<OverrideArg> = serde_json::from_str(text).map_err(|e| format!("tls_overrides: {e}"))?;
    tls_overrides(args)
}

/// A refused certificate's report as the event's args (CERTPIN): what a
/// dialog shows, the fingerprint colon-separated upper-case hex, the
/// validity in seconds since the epoch (0 when the certificate could not
/// be read).
#[cfg(feature = "net")]
pub fn cert_report_json(r: &tacky_xmpp::certtrust::CertReport) -> Value {
    json!({
        "host": r.host,
        "reason": r.reason,
        "detail": r.detail,
        "sha256": r.sha256_hex(),
        "subject": r.subject,
        "issuer": r.issuer,
        "not_before": r.not_before.unwrap_or(0),
        "not_after": r.not_after.unwrap_or(0),
    })
}

/// The `axs_status` object for a runner snapshot, the detail of
/// [`Status`].
pub fn status_json(st: &tacky_xmpp::api::Status) -> Value {
    json!({
        "state": st.state,
        "connected": st.connected,
        "ready": st.ready,
        "sm_enabled": st.sm_enabled,
        "encrypted": st.encrypted,
        "resumable": st.resumable,
        "csi": st.csi,
        "unacked": st.unacked,
        "pending": st.pending,
        "durable_h": st.durable_h,
        "attempt": st.attempt,
        "retry_in_ms": st.retry_in_ms,
        "last_error": st.last_error,
        "link": {
            "transport": st.link.transport,
            "host": st.link.host,
            "port": st.link.port,
            "direct_tls": st.link.direct_tls,
            "endpoint_source": st.link.endpoint_source,
            "tls_version": st.link.tls_version,
            "cipher": st.link.cipher,
            "channel_binding": st.link.channel_binding,
            "sasl_mechanism": st.link.sasl_mechanism,
            "sasl2": st.link.sasl2,
            "fast": st.link.fast,
            "bind2": st.link.bind2,
            "resumed": st.link.resumed,
        },
    })
}

/// How many sent stanzas are remembered for naming their acknowledgement:
/// the runner's own bound on the unacknowledged queue. A stanza sent on a
/// stream without stream management is never acknowledged, and its entry
/// ages out here rather than growing without bound.
const MAX_TRACKED: usize = 5000;

/// One XMPP account.
pub struct XmppBackend {
    runner: Runner,
    /// `(op, stanza)` for what was sent and not yet acknowledged, oldest
    /// first; an acknowledged stanza is matched to the first equal entry.
    sent: VecDeque<(OpId, Element)>,
    /// What the last `Ready` offered, for `capabilities`.
    features: Vec<String>,
    /// Where the session's TLS verifier leaves a refused certificate's
    /// report (the config's `tls_trust.rejected`), read when a failure is
    /// polled.
    #[cfg(feature = "net")]
    rejected: tacky_xmpp::certtrust::RejectionSlot,
    /// Events polled from the runner and not yet handed out: the failure a
    /// `CertificateUntrusted` was put in front of.
    queued: VecDeque<Inbound>,
}

impl core::fmt::Debug for XmppBackend {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("XmppBackend").field("tracked", &self.sent.len()).finish_non_exhaustive()
    }
}

impl XmppBackend {
    /// A backend with nothing configured. `wake` is handed to the runner as
    /// its notify: it is called from the transport thread whenever an event
    /// is queued, and never once the backend is dropped (the runner's gate).
    pub fn new(wake: Wake) -> Self {
        Self {
            runner: Runner::new(wake),
            sent: VecDeque::new(),
            features: Vec::new(),
            #[cfg(feature = "net")]
            rejected: Default::default(),
            queued: VecDeque::new(),
        }
    }

    /// The runner underneath, for what the trait does not cover yet
    /// (`clear_unacked`, the stored config).
    pub fn runner(&self) -> &Runner {
        &self.runner
    }

    fn acked(&mut self, stanzas: Vec<Element>) -> Inbound {
        let mut ops = Vec::with_capacity(stanzas.len());
        let mut trees = Vec::with_capacity(stanzas.len());
        for el in stanzas {
            if let Some(i) = self.sent.iter().position(|(_, s)| *s == el) {
                if let Some((op, _)) = self.sent.remove(i) {
                    ops.push(op);
                }
            }
            trees.push(element_to_json(&el).unwrap_or(Value::Null));
        }
        Inbound::Acked { ops, stanzas: trees }
    }

    fn map(&mut self, ev: Event) -> Inbound {
        match ev {
            Event::State(s) => Inbound::State(s),
            Event::Ready { jid, resumed, features, inline } => {
                self.features = features.clone();
                Inbound::Ready { resumed, jid: jid.map(|j| j.to_string()), features, inline }
            }
            Event::FastTokenIssued { token, expiry, mechanism } => Inbound::Event {
                module: "xmpp".into(),
                name: "FastToken".into(),
                args: json!({"token": token, "expiry": expiry, "mechanism": mechanism}),
            },
            Event::FastTokenRejected { condition, token } => Inbound::Event {
                module: "xmpp".into(),
                name: "FastTokenRejected".into(),
                args: json!({"condition": condition, "token": token}),
            },
            Event::FastTokenUsed { count, token } => Inbound::Event {
                module: "xmpp".into(),
                name: "FastTokenUsed".into(),
                args: json!({"count": count, "token": token}),
            },
            Event::OAuthTokenRejected { condition } => Inbound::Event {
                module: "xmpp".into(),
                name: "OAuthTokenRejected".into(),
                args: json!({"condition": condition}),
            },
            Event::OAuthDiscovery { url, scope } => Inbound::Event {
                module: "xmpp".into(),
                name: "OAuthDiscovery".into(),
                args: json!({"url": url, "scope": scope}),
            },
            Event::Stanza { h, stanza } => Inbound::Stanza {
                h,
                node: element_to_json(&stanza).unwrap_or(Value::Null),
            },
            Event::Acked(v) => self.acked(v),
            Event::ConnError { reason, condition, retry_in } => Inbound::ConnError {
                reason,
                condition,
                retry_in_ms: retry_in.as_millis() as u64,
            },
            Event::Disconnected { reason, condition } => Inbound::Disconnected { reason, condition },
            Event::AuthError { reason, condition, relink } => Inbound::AuthError { reason, condition, relink },
            Event::Log { level, text } => Inbound::Log { level, text },
            Event::Console { dir, xml, bytes } => Inbound::Event {
                module: "xmpp".into(),
                name: "Console".into(),
                args: json!({"dir": dir, "xml": xml, "bytes": bytes}),
            },
        }
    }
}

/// A kept console element as the core hands it on.
fn console_line(k: tacky_xmpp::console::Kept) -> ConsoleLine {
    ConsoleLine { dir: k.dir, xml: k.xml, bytes: k.bytes as u64, ts: k.ts }
}

impl Backend for XmppBackend {
    fn kind(&self) -> &'static str {
        "xmpp"
    }

    fn configure(&mut self, account: &AccountConfig) -> Result<(), BackendError> {
        let cfg = config_from_value(&account.settings, account.role).map_err(BackendError::Arg)?;
        #[cfg(feature = "net")]
        {
            self.rejected = cfg.tls_trust.rejected.clone();
        }
        self.runner.configure(cfg);
        Ok(())
    }

    fn connect(&mut self) -> Result<(), BackendError> {
        match self.runner.connect() {
            Ok(()) => Ok(()),
            Err(tacky_xmpp::error::Error::Negotiation(m)) => Err(BackendError::Closed(m)),
            Err(e) => Err(BackendError::Io(e.to_string())),
        }
    }

    fn close(&mut self) {
        self.runner.close();
    }

    fn suspend(&mut self) -> bool {
        self.runner.suspend()
    }

    fn network(&mut self, ev: NetworkEvent) -> bool {
        match ev {
            NetworkEvent::Changed => self.runner.network_changed(),
            NetworkEvent::Active(on) => {
                self.runner.set_active(on);
                true
            }
            // Both drivers take the word (LIVENESS.md §9): the browser's
            // has held the offline state since tacky-xmpp c3ecef9.
            NetworkEvent::Online(on) => self.runner.set_online(on),
        }
    }

    fn console(&mut self, on: bool) -> (bool, Vec<ConsoleLine>) {
        if on {
            (true, self.runner.open_console().into_iter().map(console_line).collect())
        } else {
            self.runner.set_console(false);
            (false, Vec::new())
        }
    }

    fn console_ring(&mut self, count: usize, bytes: usize) -> (usize, usize) {
        self.runner.set_console_ring(count, bytes);
        (count, bytes)
    }

    fn console_backlog(&mut self) -> Vec<ConsoleLine> {
        self.runner.console_backlog().into_iter().map(console_line).collect()
    }

    fn submit(&mut self, op: Outbound) -> Result<OpId, BackendError> {
        let Outbound::Stanza(tree) = op;
        let el = json_to_element(&tree, "jabber:client").map_err(BackendError::Arg)?;
        let id = next_op();
        if self.sent.len() >= MAX_TRACKED {
            self.sent.pop_front();
        }
        self.sent.push_back((id, el.clone()));
        self.runner.send(el);
        Ok(id)
    }

    fn handled(&mut self, h: u32) {
        self.runner.handled(h);
    }

    fn durable(&mut self) {
        self.runner.durable();
    }

    fn credential_stored(&mut self, token: &str) {
        self.runner.fast_token_stored(token);
    }

    fn poll(&mut self) -> Option<Inbound> {
        if let Some(q) = self.queued.pop_front() {
            return Some(q);
        }
        let ev = self.runner.next_event()?;
        let out = self.map(ev);
        // A dial that failed on a certificate the verifier refused: the
        // report goes out first, then the failure as it always did. The
        // verifier ran on the dial's thread before the failure was queued,
        // so the slot is filled by the time the failure is polled.
        #[cfg(feature = "net")]
        if matches!(out, Inbound::ConnError { .. } | Inbound::Disconnected { .. }) {
            if let Some(r) = self.rejected.take() {
                self.queued.push_back(out);
                return Some(Inbound::Event {
                    module: "xmpp".into(),
                    name: "CertificateUntrusted".into(),
                    args: cert_report_json(&r),
                });
            }
        }
        Some(out)
    }

    fn status(&self) -> Status {
        let st = self.runner.status();
        Status { state: st.state, ready: st.ready, detail: status_json(&st) }
    }

    fn capabilities(&self) -> Capabilities {
        let st = self.runner.status();
        Capabilities {
            protocol: "xmpp",
            stanzas: true,
            resume: true,
            suspend: true,
            csi: st.csi,
            features: self.features.clone(),
        }
    }
}
