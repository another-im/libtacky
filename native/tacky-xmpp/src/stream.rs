//! Stream negotiation, sans-io.
//!
//! Owns no socket and no thread: bytes in, bytes out, events out. That is what
//! makes it testable against recorded transcripts with no network and no timing,
//! and what lets one implementation serve TCP, STARTTLS, direct TLS and
//! WebSocket (§3).
//!
//! The order of negotiation is fixed: STARTTLS if offered, then SASL, then
//! bind or XEP-0198 resume, then `<enable/>`. Both TLS and a SASL success
//! restart the stream (new header, fresh parser), and the host is told to
//! change the transport through [`Event::UpgradeTls`] before the restart
//! header is taken from [`Stream::take_output`].
//!
//! A server that offers XEP-0388 SASL2 (`<authentication
//! xmlns='urn:xmpp:sasl:2'/>` in its features) gets the modern shape instead:
//! one `<authenticate/>` carrying the mechanism's first message, a
//! `<user-agent/>`, and inline the XEP-0386 Bind 2 request (with XEP-0198
//! `<enable/>` and XEP-0280 carbons inside it), the XEP-0198 `<resume/>` when
//! there is a session to resume, and the XEP-0484 FAST token request or
//! token. The `<success/>` then carries the bound JID, the SM state and the
//! token, there is no stream restart, and the stream is ready in one round
//! trip after TLS. The RFC 6120 path stays for every server without it, and
//! the mechanism policy ([`crate::auth::select`]) is the same on both.
//!
//! XEP-0493 OAuth Client Login rides on both as well: an OAuth token is
//! presented with `OAUTHBEARER` or `X-OAUTH2`, and a discovery dial
//! ([`Stream::with_oauth_discover`]) presents an empty one to learn where
//! the server's OAuth provider is, from the RFC 7628 error it answers with.

use std::collections::VecDeque;

use base64::Engine;
use base64::prelude::BASE64_STANDARD;
use jid::Jid;
use minidom::{Element, Node};
use sasl::client::Mechanism;
use sha1::{Digest, Sha1};
use sasl::common::ChannelBinding;
use sasl::common::scram::{ScramProvider, Sha256};

use crate::auth::{self, Credentials, FastToken, HashedToken, HtBindings, OAuthBearer, OAuthChallenge};
use crate::error::Error;
use crate::xmlstream::{Framing, Incoming, NS_CLIENT, NS_COMPONENT, Reader, Writer};

/// `urn:ietf:params:xml:ns:xmpp-tls`
pub const NS_TLS: &str = "urn:ietf:params:xml:ns:xmpp-tls";
/// `urn:ietf:params:xml:ns:xmpp-sasl`
pub const NS_SASL: &str = "urn:ietf:params:xml:ns:xmpp-sasl";
/// `urn:ietf:params:xml:ns:xmpp-bind`
pub const NS_BIND: &str = "urn:ietf:params:xml:ns:xmpp-bind";
/// `urn:xmpp:sm:3`
pub const NS_SM: &str = "urn:xmpp:sm:3";
/// The stream error conditions namespace (RFC 6120 §4.9.2).
pub const NS_STREAMS: &str = "urn:ietf:params:xml:ns:xmpp-streams";
/// `urn:xmpp:csi:0` (XEP-0352 Client State Indication)
pub const NS_CSI: &str = "urn:xmpp:csi:0";
/// `urn:xmpp:sasl:2` (XEP-0388 Extensible SASL Profile)
pub const NS_SASL2: &str = "urn:xmpp:sasl:2";
/// `urn:xmpp:bind:0` (XEP-0386 Bind 2)
pub const NS_BIND2: &str = "urn:xmpp:bind:0";
/// `urn:xmpp:fast:0` (XEP-0484 Fast Authentication Streamlining Tokens)
pub const NS_FAST: &str = "urn:xmpp:fast:0";
/// `urn:xmpp:carbons:2` (XEP-0280 Message Carbons)
pub const NS_CARBONS: &str = "urn:xmpp:carbons:2";
/// `urn:xmpp:sasl:upgrade:0` (XEP-0480 SASL Upgrade Tasks)
pub const NS_SASL_UPGRADE: &str = "urn:xmpp:sasl:upgrade:0";
/// `urn:xmpp:scram-upgrade:0` (XEP-0480's SCRAM task data)
pub const NS_SCRAM_UPGRADE: &str = "urn:xmpp:scram-upgrade:0";
/// The most PBKDF2 iterations an XEP-0480 upgrade may ask this client to
/// spend: ten times what servers use today, and a bound on how long a
/// server can keep the connection thread busy.
pub const MAX_UPGRADE_ITERATIONS: u32 = 1_000_000;
/// The most PBKDF2 iterations a SCRAM server-first may ask for, the same
/// bound as an upgrade's: the derivation runs inside `poll`, under the
/// runner's lock and so under every account's, and `i=` is the server's to
/// choose up to 4,294,967,295 -- tens of minutes on a desktop, hours on a
/// phone, repeated on every reconnect. A count of 0 is refused too: RFC
/// 5802 §5.1 has none, and a proof derived with no work at all is a gift
/// to whoever collects it.
pub const MAX_SCRAM_ITERATIONS: u32 = MAX_UPGRADE_ITERATIONS;
/// `urn:xmpp:sasl-cb:0` (XEP-0440 SASL Channel-Binding Type Capability)
pub const NS_SASL_CB: &str = "urn:xmpp:sasl-cb:0";

/// What goes in `<user-agent><software/></user-agent>` and in Bind 2's
/// `<tag/>`, unless [`Stream::with_software`] says otherwise. The tag is
/// what a server prefixes generated resources with, so a user looking at
/// their session list can tell this client's sessions apart.
pub const DEFAULT_SOFTWARE: &str = "libtacky";

/// Where negotiation has got to (§5).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum State {
    /// Header sent, waiting for the server's.
    Opening,
    /// Waiting for `<stream:features/>`.
    Features,
    /// STARTTLS requested, waiting for `<proceed/>`.
    StartTls,
    /// Waiting for the host to wrap the socket.
    AwaitingTls,
    /// XEP-0114: `<handshake>` sent, waiting for the empty one back.
    Handshaking,
    /// SASL in progress.
    Authenticating,
    /// Waiting for `<iq type='result'>` to our bind.
    Binding,
    /// Waiting for `<enabled/>` or `<resumed/>`.
    EnablingSm,
    /// Negotiated. Stanzas flow.
    Active,
    /// Done.
    Closed,
}

/// What a stream is for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    /// A client session: TLS, SASL, bind, stream management. The default.
    Client,
    /// A pre-authentication stream: TLS if offered, then hand everything
    /// from `<stream:features/>` on to the host as stanzas and never
    /// authenticate. This is XEP-0077 in-band registration's shape, and
    /// nothing else's; there is no SM and `h` is meaningless.
    Bare,
    /// An XEP-0114 external component. The header opens in
    /// `jabber:component:accept`, the server's stream id is answered with
    /// `<handshake>` carrying SHA-1(id + secret) where the secret is
    /// [`Credentials::password`], and stanzas flow after the empty
    /// `<handshake/>`. No TLS, SASL, bind or SM: the protocol has none.
    /// Stanzas cross the API in `jabber:client` as for every other mode;
    /// the stream swaps the namespace at the wire in both directions.
    Component,
}

/// Something the host must act on. `Debug` prints a FAST token as
/// `<redacted>` (§4.11), so it is written out rather than derived.
pub enum Event {
    /// Wrap the transport in TLS, then call [`Stream::tls_established`].
    UpgradeTls,
    /// Negotiation finished.
    Ready {
        /// The JID the server bound.
        jid: Option<Jid>,
        /// Whether this was an XEP-0198 resume rather than a fresh bind.
        resumed: bool,
    },
    /// A stanza for the dispatch pipeline.
    Stanza(Element),
    /// The server acknowledged stanzas up to this cumulative `h` (§4.9).
    Acked(u32),
    /// The server sent `<r/>`. Answer with [`Stream::send_ack`] carrying the
    /// count of stanzas that are *durable*, which the stream cannot know:
    /// [`Stream::inbound_h`] is what has been received, and §4.1 forbids
    /// acking on receipt.
    AckRequested,
    /// The server issued a FAST token (XEP-0484), either because we asked
    /// for one on a password login or because it rotated the one we signed
    /// in with. It replaces whatever token the host holds for this account
    /// and device, and it is a credential: store it as one (§4.11). Follows
    /// [`Event::Ready`] when the same `<success/>` bound the stream.
    FastTokenIssued {
        /// The token.
        token: String,
        /// When it stops working, as the server wrote it (an XEP-0082
        /// timestamp), if it said.
        expiry: Option<String>,
        /// The `HT-SHA-256-*` mechanism it must be presented with.
        mechanism: String,
    },
    /// The FAST token is dead: the server refused it with a condition that
    /// says the token is bad (`not-authorized`, `credentials-expired`,
    /// `account-disabled`; a token past the expiry the server gave is
    /// presented all the same, and the server judges it), or it signed in
    /// with `invalidate` and nothing replaced it (`invalidated`). Any other
    /// condition (`temporary-auth-failure`, `malformed-request`, ...) says
    /// nothing against the token and ends the stream without this event.
    /// When a password (or an OAuth token) is held the stream is already
    /// signing in with it (and asking for a new token), otherwise an error
    /// follows; what the host is told to do with the token is the
    /// session's call.
    FastTokenRejected {
        /// The SASL failure condition, `not-authorized` in the usual case;
        /// `invalidated` for the one the client decided.
        condition: String,
        /// The token that was presented and refused: the one the stream
        /// was built with, which may no longer be the one the host holds.
        token: String,
    },
    /// The server refused the OAuth token (XEP-0493): it is dead, and the
    /// stream has forgotten it. The host should too, and get a new one
    /// (a refresh, or the provider's page again); when a password is held
    /// the stream is already signing in with it (and asking for a FAST
    /// token), otherwise an error follows.
    OAuthTokenRejected {
        /// The SASL failure condition (`not-authorized` from Prosody), or,
        /// when the failure named none, the `status` of the RFC 7628 error
        /// challenge (`invalid_token`).
        condition: String,
    },
    /// What a discovery dial ([`Stream::with_oauth_discover`]) came for:
    /// the server's RFC 7628 error challenge named its OAuth provider. An
    /// `Error::Auth` starting "OAuth discovery complete" follows, once the
    /// server has sent the `<failure/>` that ends the exchange.
    OAuthDiscovery {
        /// The `openid-configuration` URL: the provider's metadata
        /// (RFC 8414 or OpenID Connect Discovery), where the authorization
        /// and token endpoints are named.
        url: String,
        /// The `scope` the server asks a token for, empty when it named none.
        scope: String,
    },
    /// The stream ended.
    Closed,
}

impl core::fmt::Debug for Event {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Event::UpgradeTls => f.write_str("UpgradeTls"),
            Event::Ready { jid, resumed } => {
                f.debug_struct("Ready").field("jid", jid).field("resumed", resumed).finish()
            }
            Event::Stanza(el) => f.debug_tuple("Stanza").field(el).finish(),
            Event::Acked(h) => f.debug_tuple("Acked").field(h).finish(),
            Event::AckRequested => f.write_str("AckRequested"),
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
            Event::OAuthTokenRejected { condition } => {
                f.debug_struct("OAuthTokenRejected").field("condition", condition).finish()
            }
            Event::OAuthDiscovery { url, scope } => {
                f.debug_struct("OAuthDiscovery").field("url", url).field("scope", scope).finish()
            }
            Event::Closed => f.write_str("Closed"),
        }
    }
}

/// One SASL2 `<authenticate/>` in flight: what it asked for inline, so the
/// `<success/>` can be read against it.
#[derive(Debug, Default)]
struct Sasl2Attempt {
    /// The token we are signing in with, when this is a FAST login.
    token: Option<FastToken>,
    /// The mechanism a new token was requested for, when one was.
    requested: Option<String>,
    /// Carbons were asked for inside the Bind 2 request.
    carbons: bool,
    /// `<inactive/>` (XEP-0352) was said inside the Bind 2 request.
    csi_inactive: bool,
    /// What the offer said a bound session has: the Bind 2 `<inline/>`
    /// features, and XEP-0198 when the offer's `<inline/>` had `<sm/>`.
    /// The server sends no post-authentication features after a SASL2
    /// `<success/>` that binds or resumes, so these become
    /// [`Stream::features`] then.
    bound_features: Vec<String>,
    /// The XEP-0480 upgrades asked for (`UPGR-SCRAM-SHA-256`, ...).
    upgrades: Vec<String>,
    /// The upgrade task under way, once `<next/>` named it.
    task: Option<String>,
    /// The mechanism's final proof has been checked (it came in a
    /// `<continue/>`), so the `<success/>` after the tasks has none to give.
    verified: bool,
}

/// The XEP-0480 upgrade tasks this client performs: SCRAM's, whose task
/// data is the salted password (RFC 5802's SaltedPassword) under the
/// server's salt and iteration count.
const UPGRADES: [&str; 2] = ["UPGR-SCRAM-SHA-256", "UPGR-SCRAM-SHA-1"];

/// How to resume an existing session (§4.10). `Debug` leaves the id out:
/// it is a credential.
#[derive(Clone)]
pub struct Resume {
    /// The XEP-0198 resume id. A credential (§4.11).
    pub id: String,
    /// Stanzas we had handled.
    pub inbound_h: u32,
    /// Stanzas the session's earlier streams sent, resends included: what
    /// [`Stream::sent_count`] continues from on `<resumed/>`, the bound
    /// that `h` and every `<a h/>` after it are measured against (§4).
    /// Not [`Stream::outbound_h`], which a resume sets to the server's
    /// number.
    pub sent_h: u32,
}

impl core::fmt::Debug for Resume {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Resume")
            .field("id", &"<redacted>")
            .field("inbound_h", &self.inbound_h)
            .field("sent_h", &self.sent_h)
            .finish()
    }
}

/// The outbound buffer, which remembers where each element ended.
///
/// Every append is exactly one element: a header, a stanza, an `<a/>`. Over
/// RFC 7395 one element is also exactly one WebSocket frame (§3.4), so those
/// boundaries have to survive as far as the transport -- a frame carrying two
/// elements earns a `<not-well-formed/>` and a closed stream, and a host that
/// concatenated a stanza and the `<r/>` behind it would be sending one. Over
/// RFC 6120 the boundaries cost a `usize` each and [`Stream::take_output`]
/// ignores them.
///
/// A struct with `extend_from_slice` rather than a method on `Stream`, so that
/// the dozen places that already append go on saying what they said.
#[derive(Debug, Clone, Default)]
struct Out {
    bytes: Vec<u8>,
    /// The end offset of each element appended, in order.
    ends: Vec<usize>,
}

impl Out {
    fn extend_from_slice(&mut self, bytes: &[u8]) {
        if bytes.is_empty() {
            return;
        }
        self.bytes.extend_from_slice(bytes);
        self.ends.push(self.bytes.len());
    }

    /// Everything, run together, and the boundaries forgotten.
    fn take(&mut self) -> Vec<u8> {
        self.ends.clear();
        core::mem::take(&mut self.bytes)
    }

    /// Everything, one entry per element.
    fn take_frames(&mut self) -> Vec<Vec<u8>> {
        let bytes = core::mem::take(&mut self.bytes);
        let mut start = 0;
        core::mem::take(&mut self.ends)
            .into_iter()
            .map(|end| {
                let frame = bytes[start..end].to_vec();
                start = end;
                frame
            })
            .collect()
    }
}

/// A stream being negotiated or served.
pub struct Stream {
    reader: Reader,
    writer: Writer,
    out: Out,
    state: State,
    domain: String,
    creds: Credentials,
    channel_binding: ChannelBinding,
    encrypted: bool,
    /// None once STARTTLS has been done, so we do not loop.
    may_starttls: bool,
    /// Whether SASL may proceed over a stream that never got TLS. Off by
    /// default -- see [`Stream::with_allow_plain`].
    allow_plain: bool,
    mechanism: Option<Box<dyn Mechanism + Send>>,
    /// The session to resume ([`Stream::with_resume`]), until the server has
    /// answered for it: resumed it, refused it, or bound afresh. A SASL2
    /// `<success/>` that was not asked about it (no inline `<sm/>`, so no
    /// inline `<resume/>`) and bound nothing leaves it here for the
    /// post-authentication features.
    resume: Option<Resume>,
    /// `<resume/>` has been written -- on its own after SASL, or inline in
    /// a SASL2 `<authenticate/>` -- and the answer (`<resumed/>`,
    /// `<failed/>`, or a bind) is what the runner's resume deadline waits
    /// for from this moment (LIVENESS.md §2.2).
    resume_sent: bool,
    /// The `h` a `<failed/>` reported for the stream we tried to resume: how
    /// far the old stream got before the server gave it up (§5).
    failed_h: Option<u32>,
    /// The server answered our `<resume/>` with `<failed/>` (or bound afresh
    /// without answering it): the session we held is gone. See
    /// [`Stream::resume_refused`].
    resume_refused: bool,
    /// Stanzas we have handled, i.e. what we put in `<a h=…/>`.
    inbound_h: u32,
    /// Stanzas we have sent, i.e. what the server acks (§4.9). After a
    /// `<resumed h/>` this is the server's number: from then on the two
    /// sides number the same stanzas, and what the host sends again is
    /// counted from `h`.
    outbound_h: u32,
    /// Every stanza this session was ever sent, on this stream and on the
    /// ones it resumed, resends included: the bound an `h` may reach and
    /// not pass (§4, `handled-count-too-high`). A stanza written to a
    /// socket that then died was sent, and one written again after the
    /// resume was sent again; a server that counted the first copy as well
    /// as the second reports more than `outbound_h` and no more than this.
    sent_total: u32,
    sm_enabled: bool,
    /// The resume id the server gave us.
    sm_id: Option<String>,
    /// How long, in seconds, the server said it keeps the session for a
    /// resume (`<enabled max/>`), if it said.
    sm_max: Option<u32>,
    /// The bound JID, held between bind and the SM handshake that follows it.
    pending_jid: Option<Jid>,
    /// Whether the post-auth features offered `<sm/>`; without it `<enable/>`
    /// is never sent, because a server that lacks the feature answers it with
    /// a stream error or with silence.
    sm_offered: bool,
    /// SASL (or SASL2, or the component handshake) has succeeded on this
    /// stream. `<resume/>` and `<bind/>` are answered only once it has: a
    /// peer offering `<sm/>` or `<bind/>` in its pre-authentication features
    /// would otherwise be handed the resume id -- a credential (§4.11) -- or
    /// a bound, unauthenticated session (review 2026-09-23 M3).
    authenticated: bool,
    /// The namespaces of the children of the last `<stream:features/>` seen,
    /// in order. After negotiation that is the post-authentication set: what
    /// the server offers a bound session -- `urn:xmpp:sm:3`, `urn:xmpp:csi:0`,
    /// `urn:xmpp:features:rosterver` -- and what a host consults before it
    /// sends a nonza the server would otherwise answer with a stream error.
    features: Vec<String>,
    /// `features` stands in from the SASL2 offer's Bind 2 list: a
    /// `<success/>` bound or resumed and no `<stream:features/>` has come
    /// since. What a server lists inline it need not take as a nonza:
    /// Prosody's community mod_sasl2_bind2 lists urn:xmpp:csi:0 whether or
    /// not mod_csi is loaded, and without it an `<active/>` on the stream is
    /// answered with unsupported-stanza-type and a closed stream (the rig's
    /// group-call resume case, 2026-10-06). The session holds a CSI word
    /// back a moment while this is set, for the features Prosody sends right
    /// after `<success/>` to replace the list (Session::on_ready).
    features_provisional: bool,
    /// The resource to ask for at bind, if any.
    resource: Option<String>,
    /// The host has said the user is not looking (XEP-0352) before this
    /// stream was bound: a Bind 2 request to a server that does CSI inline
    /// says `<inactive/>` inside it. See [`Stream::with_csi_inactive`].
    csi_inactive: bool,
    mode: Mode,
    /// Events produced but not yet returned, oldest first. `poll` returns one
    /// event at a time, and a few transitions produce two.
    queued: VecDeque<Event>,
    /// The XEP-0388 `<user-agent id=…/>`, when the host gave one. Derived
    /// from the account otherwise (see [`Stream::user_agent_id`]).
    user_agent_id: Option<String>,
    /// `<software/>` in the user agent and the Bind 2 `<tag/>`.
    software: String,
    /// `<device/>` in the user agent, if the host wants to name it.
    device: Option<String>,
    /// `tls-server-end-point`, when the transport supplied it.
    end_point: Option<Vec<u8>>,
    /// A TLS 1.2 connection's exporter, for an `-EXPR` token already held
    /// (see [`HtBindings::tls12_exporter`]).
    tls12_exporter: Option<Vec<u8>>,
    /// The server's certificate was accepted only by the user's exception
    /// (see [`Stream::set_certificate_exception`]).
    cert_exception: bool,
    /// The mechanism to request a FAST token for, when the host wants one
    /// in particular rather than the strongest bindable; see
    /// [`Stream::with_fast_request`].
    fast_request: Option<String>,
    /// The SASL2 exchange in progress, if authentication is SASL2.
    sasl2: Option<Sasl2Attempt>,
    /// The `<authentication/>` offer the exchange answers, kept so a refused
    /// token can be followed by the password on the same stream -- the
    /// server does not repeat its features after a `<failure/>`.
    sasl2_offer: Option<Element>,
    /// Namespaces enabled inside Bind 2 on this stream: what a host must not
    /// enable again after Ready.
    inline_enabled: Vec<String>,
    /// An error to return once `queued` is empty: the events a failure was
    /// preceded by are delivered before the failure ends the stream.
    pending_error: Option<Error>,
    /// The mechanisms the SASL (or SASL2) offer listed, as the server wrote
    /// them: what XEP-0474's hash in the SCRAM server-first is checked
    /// against.
    sasl_offered: Vec<String>,
    /// The XEP-0440 channel-binding types the features that carried the
    /// mechanisms named, `None` when they had no `<sasl-channel-binding/>`.
    /// Read beside the mechanisms alone, and cleared at every restart.
    cb_types: Option<Vec<String>>,
    /// The next challenge is a SCRAM server-first, whose XEP-0474 `h` is
    /// still to be checked.
    ssdp_pending: bool,
    /// The `count` the last presentation of the FAST token carried, until
    /// the session takes it (see [`Stream::take_fast_count`]).
    presented_count: Option<u32>,
    /// The FAST token this stream presented, as it went out (its count the
    /// one sent, `invalidate` as asked); kept for the life of the stream
    /// (see [`Stream::presented_fast_token`]).
    presented: Option<FastToken>,
    /// What authentication used, for [`Stream::auth_info`].
    auth: AuthInfo,
    /// The XML console's inbound elements, oldest first, while it is on
    /// ([`Stream::set_console`]); `None` when it is off, so a stream nobody
    /// watches never renders an element.
    console: Option<Vec<crate::console::Line>>,
    /// A discovery dial: see [`Stream::with_oauth_discover`].
    oauth_discover: bool,
    /// The `status` of the RFC 7628 error challenge, while the failure it
    /// announces is on its way.
    oauth_status: Option<String>,
    /// The discovery dial's [`Event::OAuthDiscovery`] has gone out.
    oauth_discovered: bool,
}

/// How this stream authenticated: what a "connection info" screen shows.
/// Filled when the mechanism is chosen, so it names what was tried as soon
/// as it was, and what succeeded once the stream is ready.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AuthInfo {
    /// The SASL mechanism (`SCRAM-SHA-256-PLUS`, `HT-SHA-256-EXPR`, ...),
    /// "" before one was chosen and for a component.
    pub mechanism: String,
    /// The channel binding the mechanism bound to: `tls-exporter`,
    /// `tls-server-end-point`, `tls-unique`, or "" for none.
    pub channel_binding: &'static str,
    /// XEP-0388 SASL2 was used rather than RFC 6120 SASL.
    pub sasl2: bool,
    /// XEP-0484 FAST: the server offered it in the SASL2 offer, or a token
    /// was presented.
    pub fast: bool,
    /// A FAST token was presented on this stream.
    pub fast_token_used: bool,
    /// XEP-0386 Bind 2 was requested inside the SASL2 authentication.
    pub bind2: bool,
}

impl core::fmt::Debug for Stream {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Stream")
            .field("state", &self.state)
            .field("encrypted", &self.encrypted)
            .field("inbound_h", &self.inbound_h)
            .field("outbound_h", &self.outbound_h)
            .finish_non_exhaustive()
    }
}

impl Stream {
    /// Begin a stream. The opening header is queued immediately.
    pub fn new(framing: Framing, domain: impl Into<String>, creds: Credentials) -> Self {
        let domain = domain.into();
        let writer = Writer::new(framing);
        let mut out = Out::default();
        let from = client_from(&creds, &domain);
        out.extend_from_slice(writer.header(&domain, from.as_deref()).as_bytes());
        Self {
            reader: Reader::new(framing),
            writer,
            out,
            state: State::Opening,
            domain,
            creds,
            channel_binding: ChannelBinding::None,
            // Assumed plain until told otherwise. It used to be
            // `framing == Framed`, on the grounds that a WebSocket is always
            // `wss://` in practice -- but "in practice" is not a guarantee, and
            // this flag is what decides whether a plaintext SASL mechanism may
            // be used, so a `ws://` stream would have offered the password in
            // the clear. The runner sets it from the transport
            // ([`Stream::with_encrypted`]), which knows. STARTTLS does not
            // exist on a WebSocket either way (§3).
            encrypted: false,
            may_starttls: framing == Framing::Open,
            allow_plain: false,
            mechanism: None,
            resume: None,
            failed_h: None,
            resume_refused: false,
            inbound_h: 0,
            outbound_h: 0,
            sent_total: 0,
            sm_enabled: false,
            sm_id: None,
            sm_max: None,
            pending_jid: None,
            sm_offered: false,
            authenticated: false,
            resume_sent: false,
            features: Vec::new(),
            features_provisional: false,
            resource: None,
            mode: Mode::Client,
            queued: VecDeque::new(),
            user_agent_id: None,
            software: DEFAULT_SOFTWARE.to_owned(),
            device: None,
            end_point: None,
            tls12_exporter: None,
            cert_exception: false,
            fast_request: None,
            sasl2: None,
            sasl2_offer: None,
            inline_enabled: Vec::new(),
            csi_inactive: false,
            pending_error: None,
            sasl_offered: Vec::new(),
            cb_types: None,
            ssdp_pending: false,
            presented_count: None,
            presented: None,
            auth: AuthInfo::default(),
            console: None,
            oauth_discover: false,
            oauth_status: None,
            oauth_discovered: false,
        }
    }

    /// Turn the XML console's inbound tap on or off. Off drops whatever
    /// was not taken yet; on while on keeps it.
    pub fn set_console(&mut self, on: bool) {
        if on != self.console.is_some() {
            self.console = on.then(Vec::new);
        }
    }

    /// Whether the console's inbound tap is open.
    pub fn console_tapped(&self) -> bool {
        self.console.is_some()
    }

    /// The inbound elements read since the last call, oldest first, while
    /// the console is on.
    pub fn take_console(&mut self) -> Vec<crate::console::Line> {
        self.console.as_mut().map(core::mem::take).unwrap_or_default()
    }

    /// How this stream authenticated (see [`AuthInfo`]).
    pub fn auth_info(&self) -> &AuthInfo {
        &self.auth
    }

    /// Record the mechanism chosen, and the binding its name says it uses.
    fn note_mechanism(&mut self, name: &str) {
        self.auth.mechanism = name.to_owned();
        self.auth.channel_binding = if name.ends_with("-PLUS") {
            auth::binding_type(&self.channel_binding).unwrap_or("")
        } else {
            match name {
                "HT-SHA-256-EXPR" => "tls-exporter",
                "HT-SHA-256-ENDP" => "tls-server-end-point",
                "HT-SHA-256-UNIQ" => "tls-unique",
                _ => "",
            }
        };
    }

    /// The `from` for this stream's header: the account's bare JID for a
    /// client, nothing for a component (which has no account) or a bare
    /// stream (whose point is that there is no account yet).
    fn header_from(&self) -> Option<String> {
        match self.mode {
            Mode::Client => client_from(&self.creds, &self.domain),
            Mode::Bare | Mode::Component => None,
        }
    }

    /// The XEP-0388 user-agent id: the host's, or one derived from the
    /// account and resource.
    ///
    /// The XEP wants a UUID that is stable for one installation across
    /// connections, and XEP-0484 keys FAST tokens on it, so two devices with
    /// the same id would keep invalidating each other's tokens. A host with
    /// a place to keep a random UUID should generate one and pass it through
    /// [`Stream::with_user_agent`]. Without one, the id is a hash of
    /// `user@domain/resource` in UUID form (version 8, RFC 9562's
    /// "vendor-specific"), which is at least the same on every connection
    /// and differs between resources.
    pub fn user_agent_id(&self) -> String {
        if let Some(id) = &self.user_agent_id {
            return id.clone();
        }
        let seed = format!(
            "tacky-xmpp user-agent\0{}@{}/{}",
            self.creds.username,
            self.domain,
            self.resource.as_deref().unwrap_or_default()
        );
        let mut h = Sha256::hash(seed.as_bytes());
        h.truncate(16);
        if let Some(v) = h.get_mut(6) {
            *v = (*v & 0x0f) | 0x80;
        }
        if let Some(r) = h.get_mut(8) {
            *r = (*r & 0x3f) | 0x80;
        }
        let hex: String = h.iter().map(|b| format!("{b:02x}")).collect();
        format!(
            "{}-{}-{}-{}-{}",
            hex.get(0..8).unwrap_or_default(),
            hex.get(8..12).unwrap_or_default(),
            hex.get(12..16).unwrap_or_default(),
            hex.get(16..20).unwrap_or_default(),
            hex.get(20..32).unwrap_or_default()
        )
    }

    /// The XEP-0388 `<user-agent id=…/>`: a UUID the host keeps for this
    /// installation. See [`Stream::user_agent_id`] for what happens without.
    pub fn with_user_agent(mut self, id: impl Into<String>) -> Self {
        self.user_agent_id = Some(id.into());
        self
    }

    /// The name in `<user-agent><software/></user-agent>` and in the Bind 2
    /// `<tag/>`. [`DEFAULT_SOFTWARE`] unless set.
    pub fn with_software(mut self, name: impl Into<String>) -> Self {
        self.software = name.into();
        self
    }

    /// The name in `<user-agent><device/></user-agent>`: "Ann's phone", the
    /// hostname, whatever the host wants the user to recognise their
    /// sessions by.
    pub fn with_device(mut self, name: impl Into<String>) -> Self {
        self.device = Some(name.into());
        self
    }

    /// The `count` the FAST token was just presented with, once: the host
    /// keeps it and the next presentation sends one more (XEP-0484 §3.3).
    pub fn take_fast_count(&mut self) -> Option<u32> {
        self.presented_count.take()
    }

    /// The FAST token this stream presented, if it presented one: what a
    /// count, a refusal or a rotation is about. Not necessarily the token
    /// the host holds by then -- it may have handed the session another.
    pub fn presented_fast_token(&self) -> Option<&FastToken> {
        self.presented.as_ref()
    }

    /// Ask for a FAST token under this `HT-SHA-256-*` mechanism instead of
    /// the strongest one the stream can bind. The case is a token for
    /// another device: a QR code carries it to a device that negotiates its
    /// own TLS connection and so cannot present this one's exporter or
    /// end-point binding, only `-NONE`. The rule that `-NONE` is asked for
    /// under TLS alone still holds, and when the server does not list the
    /// mechanism nothing is requested -- a token under some other mechanism
    /// would be useless where it is going.
    pub fn with_fast_request(mut self, mechanism: impl Into<String>) -> Self {
        self.fast_request = Some(mechanism.into());
        self
    }

    /// Make this a discovery dial (XEP-0493): instead of signing in, present
    /// `OAUTHBEARER` with an empty token, read the server's RFC 7628 error
    /// challenge for its provider's `openid-configuration` URL, report it as
    /// [`Event::OAuthDiscovery`], and end with `Error::Auth("OAuth discovery
    /// complete: ...")`. Neither the password nor a FAST token is ever sent
    /// on such a stream, and nothing else of SASL2 (no bind, no resume) is
    /// asked for. A server that offers no `OAUTHBEARER` ends it before
    /// anything is sent.
    pub fn with_oauth_discover(mut self, on: bool) -> Self {
        self.oauth_discover = on;
        self
    }

    /// Supply `tls-server-end-point` (RFC 5929 §4: a hash of the server's
    /// certificate), which lets a FAST token be requested for and used with
    /// `HT-SHA-256-ENDP`. Without it the exporter (`-EXPR`) or no binding
    /// (`-NONE`) is used. The native transports compute it from the
    /// server's certificate; a browser cannot see the certificate.
    pub fn set_tls_server_end_point(&mut self, hash: Option<Vec<u8>>) {
        self.end_point = hash;
    }

    /// The exporter of a TLS 1.2 connection, which the channel binding
    /// leaves out: a FAST token already issued for `HT-SHA-256-EXPR` is
    /// presented with it rather than becoming unusable. Nothing else uses
    /// it (see [`HtBindings::tls12_exporter`]).
    pub fn set_tls12_exporter(&mut self, exporter: Option<Vec<u8>>) {
        self.tls12_exporter = exporter;
    }

    /// Say that the server's certificate was accepted only by the user's
    /// time-limited exception, which accepts any certificate for its host
    /// (`certtrust::ExceptionFlag`; a pin is not one). The peer may then be
    /// anyone on the path, and authentication keeps to mechanisms bound to
    /// this channel, which such a peer can neither answer nor relay:
    /// `SCRAM-*-PLUS` ([`auth::select_bound`]) and the FAST token under a
    /// bound `HT-*` mechanism -- never `-NONE`, PLAIN, the OAuth bearer
    /// mechanisms or unbound SCRAM, and no OAuth discovery, whose answer
    /// names where the user signs in. Anything else fails with
    /// [`Error::Auth`]. The shell says it with the channel binding, before
    /// the features are answered.
    pub fn set_certificate_exception(&mut self, on: bool) {
        self.cert_exception = on;
    }

    /// The namespaces Bind 2 enabled inline on this stream --
    /// `urn:xmpp:sm:3` when the server answered `<enabled/>` in `<bound/>`,
    /// `urn:xmpp:carbons:2` when carbons were requested there,
    /// `urn:xmpp:csi:0` when `<inactive/>` was said there (see
    /// [`Stream::with_csi_inactive`]). A host that enables carbons itself
    /// after Ready checks this first, or it enables them twice. Empty on the
    /// RFC 6120 path and after a resume.
    pub fn inline_enabled(&self) -> &[String] {
        &self.inline_enabled
    }

    /// The namespaces the last `<stream:features/>` offered, in order. Once
    /// the stream is [`State::Active`] in [`Mode::Client`] this is the
    /// post-authentication set. A SASL2 `<success/>` that binds or resumes
    /// is followed by no features, so there it is what the SASL2 offer said
    /// a bound session has: the Bind 2 inline features (XEP-0386 §3.1:
    /// `urn:xmpp:sm:3`, `urn:xmpp:carbons:2`, `urn:xmpp:csi:0` on ejabberd),
    /// and XEP-0198 when the offer had inline `<sm/>` -- until the server
    /// sends `<stream:features/>` of its own, which replace them. Empty for
    /// a component, which gets none.
    pub fn features(&self) -> &[String] {
        &self.features
    }

    /// Whether the server offered XEP-0352 on this stream.
    pub fn csi_offered(&self) -> bool {
        self.features.iter().any(|f| f == NS_CSI)
    }

    /// Whether `features` is still the Bind 2 inline list standing in for
    /// the post-authentication features (the field's note).
    pub fn features_provisional(&self) -> bool {
        self.features_provisional
    }

    /// Tell the server whether the user is looking (XEP-0352): `<active/>` or
    /// `<inactive/>`. A nonza -- it does not count toward `h` (§4.9) -- and
    /// only sent on an active stream whose server offered the feature, since
    /// one that did not answers it with `<unsupported-stanza-type/>` and a
    /// closed stream. Returns whether anything was written.
    pub fn set_csi(&mut self, active: bool) -> bool {
        if self.state != State::Active || self.mode != Mode::Client || !self.csi_offered() {
            return false;
        }
        let name = if active { "active" } else { "inactive" };
        self.out
            .extend_from_slice(format!("<{name} xmlns='{NS_CSI}'/>").as_bytes());
        true
    }

    /// The host has already said the user is not looking (XEP-0352): a
    /// Bind 2 request to a server whose inline features name
    /// `urn:xmpp:csi:0` carries `<inactive/>` (XEP-0386 §3.2), so the
    /// session starts inactive with no nonza after Ready, and
    /// [`Stream::inline_enabled`] names CSI when it was said. Anywhere
    /// else (no Bind 2, no CSI inline, a resume) the host says it with
    /// [`Stream::set_csi`] once the stream is ready.
    pub fn with_csi_inactive(mut self, inactive: bool) -> Self {
        self.csi_inactive = inactive;
        self
    }

    /// Ask for a particular resource at bind. The server may still assign
    /// another.
    pub fn with_resource(mut self, resource: impl Into<String>) -> Self {
        self.resource = Some(resource.into());
        self
    }

    /// Select the [`Mode`]. `Bare` never authenticates.
    pub fn with_mode(mut self, mode: Mode) -> Self {
        self.mode = mode;
        // The header already queued is a client one, naming the account;
        // a component's opens in another namespace and a bare stream has no
        // account to name. Replace it.
        let ns = if mode == Mode::Component { NS_COMPONENT } else { NS_CLIENT };
        let from = self.header_from();
        self.out = Out::default();
        self.out.extend_from_slice(
            self.writer.header_in(&self.domain, from.as_deref(), ns).as_bytes(),
        );
        if mode == Mode::Component {
            self.may_starttls = false;
        }
        self
    }

    /// Declare the transport already encrypted, before any XMPP is spoken.
    ///
    /// True for direct TLS and for `wss://`. It is what keeps a plaintext SASL
    /// mechanism off a stream that is not encrypted, so it is set from the
    /// transport rather than guessed from the endpoint.
    pub fn with_encrypted(mut self, on: bool) -> Self {
        self.encrypted = on;
        if on {
            self.may_starttls = false;
        }
        self
    }

    /// Channel-binding material for a transport that was TLS before the
    /// first XMPP byte (direct TLS, `wss://`), where no
    /// [`Stream::tls_established`] will ever be called to supply it. Without
    /// this such a stream ran without `SCRAM-SHA-256-PLUS` and could not ask
    /// for an exporter-bound FAST token, while a STARTTLS stream to the same
    /// server could -- a downgrade in the direction least expected.
    pub fn with_channel_binding(mut self, channel_binding: ChannelBinding) -> Self {
        self.channel_binding = channel_binding;
        self
    }

    /// The same, once the stream exists: for a transport whose TLS handshake
    /// only completes on the first read, so the exporter is not there to be
    /// asked for until the server's header has arrived. Any time before the
    /// features are answered is in time.
    pub fn set_channel_binding(&mut self, channel_binding: ChannelBinding) {
        self.channel_binding = channel_binding;
    }

    /// Allow SASL to proceed even when the server never offers `<starttls/>`
    /// on a plain connection -- normally a fatal downgrade (an active MITM
    /// strips the feature to keep SASL on the clear channel; see
    /// `Stream::on_features`).
    ///
    /// Off by default: a `require_tls` policy for the C2S port, not just a
    /// preference. The one legitimate reason to turn it on is a transport
    /// that is already unobservable end-to-end without XMPP-level TLS at all
    /// -- `.onion`/`.i2p` -- and deciding that is the caller's job, not this
    /// crate's: it is the caller who knows the domain is a hidden service,
    /// the same division of labour as [`Stream::with_encrypted`]. Direct TLS
    /// on the encrypted port is untouched either way -- there, `encrypted` is
    /// already true and `may_starttls` is already false.
    pub fn with_allow_plain(mut self, on: bool) -> Self {
        self.allow_plain = on;
        self
    }

    /// Start the stream as if SASL had already succeeded. For tests that
    /// feed post-authentication features straight to the state machine;
    /// nothing outside a test has a reason to call it, since the stream
    /// records the success itself.
    #[doc(hidden)]
    pub fn with_authenticated(mut self) -> Self {
        self.authenticated = true;
        self
    }

    /// Attempt to resume rather than authenticate (§4.10).
    ///
    /// The caller must have checked `expires_at` first: a resume past the window
    /// wastes a round trip and confuses some servers (§4.11).
    pub fn with_resume(mut self, resume: Resume) -> Self {
        self.inbound_h = resume.inbound_h;
        self.resume = Some(resume);
        self
    }

    /// Current state.
    pub fn state(&self) -> State {
        self.state
    }

    /// Whether `<resume/>` has gone out on this stream (alone after SASL,
    /// or inline in a SASL2 `<authenticate/>`), so the server's answer to
    /// it is what is being waited for.
    pub fn resume_sent(&self) -> bool {
        self.resume_sent
    }

    /// Stanzas we have handled.
    pub fn inbound_h(&self) -> u32 {
        self.inbound_h
    }

    /// The server's resume id, once negotiated. Store it encrypted (§4.11).
    pub fn resume_id(&self) -> Option<&str> {
        self.sm_id.as_deref()
    }

    /// Stanzas we have sent since SM was enabled, i.e. what the server's
    /// `<a h=…/>` counts against (§4.9). After a resume this is the server's
    /// `h`, so the host can tell which of its unacked stanzas to replay.
    pub fn outbound_h(&self) -> u32 {
        self.outbound_h
    }

    /// The bound on any `h` the server reports (§4): every stanza sent on
    /// this session, what earlier streams of it sent and what was sent
    /// again after a resume included. Continues from [`Resume::sent_h`] on
    /// `<resumed/>`; a fresh session starts it at zero.
    pub fn sent_count(&self) -> u32 {
        self.sent_total
    }

    /// The old stream's final count when a resume was refused with
    /// `<failed h='N'/>` (§5): the server had those N stanzas, so the host
    /// confirms that prefix of its unacked queue and replays only the rest.
    /// `None` when no resume was refused, or the refusal named no count.
    pub fn resume_failed_h(&self) -> Option<u32> {
        self.failed_h
    }

    /// Whether the server refused the resume this stream was built with
    /// ([`Stream::with_resume`]): `<failed/>` came, with or without an `h`,
    /// or a SASL2 `<success/>` bound afresh without answering it. Until the
    /// server has said either this or `<resumed/>`, the session it holds is
    /// still live, and a connection that died in between must keep the id
    /// for the next attempt rather than take this stream's `None` for an
    /// answer.
    pub fn resume_refused(&self) -> bool {
        self.resume_refused
    }

    /// Whether `h` acknowledges more than this session was ever sent
    /// ([`Stream::sent_count`], not [`Stream::outbound_h`]): XEP-0198 §4
    /// says such a count is a stream error, and the stanzas it claims stay
    /// unacknowledged. Wrapping, like every other comparison of counts.
    pub fn ack_too_high(&self, h: u32) -> bool {
        let ahead = h.wrapping_sub(self.sent_total);
        ahead != 0 && ahead < 0x8000_0000
    }

    /// End the stream over a server that reported `h` handled when `sent`
    /// is all it was ever sent: the `<undefined-condition/>` stream error
    /// with the XEP-0198 `<handled-count-too-high/>` application condition
    /// (§4), then the footer. The caller writes what this leaves in the
    /// output buffer and treats the connection as over with the error
    /// returned; the count itself is never applied. `sent` is
    /// [`Stream::sent_count`] or the session's own record of the same
    /// number, never [`Stream::outbound_h`], which on a `<resumed h/>` is
    /// already the server's.
    pub fn fail_handled_count_too_high(&mut self, h: u32, sent: u32) -> Error {
        let error = match self.reader.framing() {
            Framing::Open => format!(
                "<stream:error><undefined-condition xmlns='{NS_STREAMS}'/>\
                 <handled-count-too-high xmlns='{NS_SM}' h='{h}' send-count='{sent}'/></stream:error>"
            ),
            Framing::Framed => format!(
                "<error xmlns='{}'><undefined-condition xmlns='{NS_STREAMS}'/>\
                 <handled-count-too-high xmlns='{NS_SM}' h='{h}' send-count='{sent}'/></error>",
                crate::xmlstream::NS_STREAM
            ),
        };
        self.out.extend_from_slice(error.as_bytes());
        self.close();
        Error::Stream {
            condition: "undefined-condition".into(),
            text: Some(format!("handled-count-too-high: the server reports {h} handled, {sent} were sent")),
        }
    }

    /// How long the server keeps this session for a resume after the
    /// connection is lost, as its `<enabled max/>` said (XEP-0198 §5), if
    /// it said. A resume attempted later than that ends in `<failed/>`, but
    /// the session asks anyway: Prosody and ejabberd put the count of the
    /// stanzas they handled on that `<failed h/>`, and without it every
    /// unacknowledged stanza would go out again on the fresh bind.
    pub fn resume_max(&self) -> Option<std::time::Duration> {
        self.sm_max.map(|s| std::time::Duration::from_secs(u64::from(s)))
    }

    /// Whether XEP-0198 is active on this stream.
    pub fn sm_enabled(&self) -> bool {
        self.sm_enabled
    }

    /// Bytes the host should write to the transport.
    ///
    /// For RFC 6120 framing, where the stream is one document and the split
    /// between elements is the host's business only in that it must not
    /// reorder them. A WebSocket host wants [`Stream::take_frames`].
    pub fn take_output(&mut self) -> Vec<u8> {
        self.out.take()
    }

    /// The same bytes, split into one entry per element.
    ///
    /// What an RFC 7395 host writes: each entry is one WebSocket text frame,
    /// in order. Concatenating them gives exactly [`Stream::take_output`].
    pub fn take_frames(&mut self) -> Vec<Vec<u8>> {
        self.out.take_frames()
    }

    /// Bytes that arrived from the transport.
    pub fn feed(&mut self, bytes: &[u8]) {
        self.reader.feed(bytes);
    }

    /// Report that the transport is now TLS, with channel-binding material.
    ///
    /// Supplying `ChannelBinding::None` here silently forfeits
    /// `SCRAM-SHA-256-PLUS`, so a transport that can produce an exporter should.
    pub fn tls_established(&mut self, channel_binding: ChannelBinding) {
        self.encrypted = true;
        self.channel_binding = channel_binding;
        self.may_starttls = false;
        self.restart();
    }

    /// Restart the stream: new header, fresh parser (RFC 6120 §4.3.3).
    ///
    /// What the last `<stream:features/>` said goes with it: the features
    /// after the restart are a new offer, and nothing read before STARTTLS
    /// was the server's to be trusted with. [`Stream::features`] reports
    /// the new offer and not the old until it arrives; the XEP-0440 list
    /// and `<sm/>` are read from the new offer alone.
    fn restart(&mut self) {
        self.reader.reset();
        let from = self.header_from();
        let header = self.writer.header(&self.domain, from.as_deref());
        self.out.extend_from_slice(header.as_bytes());
        self.state = State::Opening;
        self.features.clear();
        self.features_provisional = false;
        self.sm_offered = false;
        self.cb_types = None;
    }

    /// Queue a stanza. Counts toward `h` once SM is enabled (§4.9).
    pub fn send(&mut self, el: &Element) {
        let rewritten;
        let el = if self.mode == Mode::Component {
            rewritten = rewrite_ns(el, NS_CLIENT, NS_COMPONENT);
            &rewritten
        } else {
            el
        };
        self.out.extend_from_slice(self.writer.stanza(el).as_bytes());
        if self.sm_enabled {
            self.outbound_h = self.outbound_h.wrapping_add(1);
            self.sent_total = self.sent_total.wrapping_add(1);
        }
    }

    /// Ask the server to confirm what it has handled.
    pub fn request_ack(&mut self) {
        if self.sm_enabled {
            self.out
                .extend_from_slice(format!("<r xmlns='{NS_SM}'/>").as_bytes());
        }
    }

    /// Tell the server what we have handled. Call only when durable (§4.1).
    pub fn send_ack(&mut self, h: u32) {
        if self.sm_enabled {
            self.out
                .extend_from_slice(format!("<a xmlns='{NS_SM}' h='{h}'/>").as_bytes());
        }
    }

    /// Close the stream.
    pub fn close(&mut self) {
        self.out.extend_from_slice(self.writer.footer().as_bytes());
        self.state = State::Closed;
    }

    /// Advance. `None` means more bytes are needed.
    pub fn poll(&mut self) -> Result<Option<Event>, Error> {
        if let Some(ev) = self.queued.pop_front() {
            return Ok(Some(ev));
        }
        if let Some(e) = self.pending_error.take() {
            return Err(e);
        }
        loop {
            let Some(item) = self.reader.next()? else {
                return Ok(None);
            };
            match item {
                Incoming::Closed => {
                    if let Some(c) = self.console.as_mut() {
                        c.push(crate::console::inbound_close(self.reader.framing() == Framing::Framed));
                    }
                    self.state = State::Closed;
                    return Ok(Some(Event::Closed));
                }
                Incoming::Redirect(uri) => {
                    self.state = State::Closed;
                    return Err(Error::SeeOtherUri(uri));
                }
                Incoming::Header(hdr) => {
                    if let Some(c) = self.console.as_mut() {
                        c.push(crate::console::inbound_header(&hdr));
                    }
                    self.check_header(&hdr)?;
                    if self.mode == Mode::Component {
                        // XEP-0114 §3: no features; the id is the challenge.
                        let id = hdr.attr("id").unwrap_or_default();
                        let mut h = Sha1::new();
                        h.update(id.as_bytes());
                        h.update(self.creds.password.as_bytes());
                        let digest = h.finalize().iter().map(|b| format!("{b:02x}")).collect::<String>();
                        self.out.extend_from_slice(format!("<handshake>{digest}</handshake>").as_bytes());
                        self.state = State::Handshaking;
                    } else {
                        // Features follow; nothing to do with the header itself
                        // beyond noting the stream opened.
                        self.state = State::Features;
                    }
                }
                Incoming::Stanza(el) => {
                    if let Some(c) = self.console.as_mut() {
                        c.push(crate::console::inbound(&el));
                    }
                    if let Some(ev) = self.on_element(el)? {
                        return Ok(Some(ev));
                    }
                }
            }
        }
    }

    /// The server's stream header (RFC 6120 §4.7) or `<open/>` (RFC 7395
    /// §3.4): the stream element in its namespace, version 1.0 or later,
    /// and a `from` naming the domain we asked for when it names one. A
    /// header from somebody else's domain is a server that is not the one
    /// the credentials are for; one without a version is a pre-RFC 3920
    /// server, which offers none of what this client negotiates. An
    /// XEP-0114 component's server writes neither (the protocol predates
    /// both), so only the element is checked there.
    fn check_header(&self, hdr: &Element) -> Result<(), Error> {
        let framed = self.reader.framing() == Framing::Framed;
        let ok = if framed {
            hdr.is("open", crate::xmlstream::NS_FRAMING)
        } else {
            hdr.is("stream", crate::xmlstream::NS_STREAM)
        };
        if !ok {
            return Err(Error::Negotiation(format!(
                "the server's stream header is <{}/> in {}, not a stream",
                hdr.name(),
                hdr.ns()
            )));
        }
        if self.mode == Mode::Component {
            return Ok(());
        }
        let major = hdr
            .attr("version")
            .and_then(|v| v.split('.').next())
            .and_then(|m| m.trim().parse::<u32>().ok());
        if !major.is_some_and(|m| m >= 1) {
            return Err(Error::Negotiation(format!(
                "the server's stream is version {}, and this client speaks 1.0",
                hdr.attr("version").unwrap_or("(none)")
            )));
        }
        if let Some(from) = hdr.attr("from") {
            if !from.eq_ignore_ascii_case(&self.domain) {
                return Err(Error::Negotiation(format!(
                    "the server's stream header is from {from:?}, not {:?}",
                    self.domain
                )));
            }
        }
        Ok(())
    }

    fn on_element(&mut self, el: Element) -> Result<Option<Event>, Error> {
        // A stream error is fatal wherever it appears.
        if el.is("error", crate::xmlstream::NS_STREAM) {
            // RFC 6120 §4.9.3.19: not a failure but a forwarding address,
            // which the session follows (with its own limits).
            if let Some(to) = el.get_child("see-other-host", NS_STREAMS) {
                self.state = State::Closed;
                return Err(Error::SeeOtherHost(to.text().trim().to_owned()));
            }
            return Err(Error::Stream {
                condition: condition_of(&el),
                text: text_of(&el),
            });
        }

        match self.state {
            State::Features => self.on_features(el),
            State::StartTls => {
                if el.is("proceed", NS_TLS) {
                    self.state = State::AwaitingTls;
                    return Ok(Some(Event::UpgradeTls));
                }
                Err(Error::Negotiation("STARTTLS refused".into()))
            }
            State::Handshaking => self.on_handshake(el),
            State::Authenticating if self.sasl2.is_some() => self.on_sasl2(el),
            State::Authenticating => self.on_sasl(el),
            State::Binding => self.on_bind(el),
            State::EnablingSm => self.on_sm_setup(el),
            State::Active => self.on_active(el),
            _ => Ok(None),
        }
    }

    fn on_features(&mut self, el: Element) -> Result<Option<Event>, Error> {
        if !el.is("features", crate::xmlstream::NS_STREAM) {
            return Ok(None);
        }
        self.features = el.children().map(|c| c.ns()).collect();
        self.features_provisional = false;

        // TLS before anything else: everything after it is a credential.
        if self.may_starttls {
            if el.get_child("starttls", NS_TLS).is_some() {
                self.out
                    .extend_from_slice(format!("<starttls xmlns='{NS_TLS}'/>").as_bytes());
                self.state = State::StartTls;
                return Ok(None);
            }
            // No `<starttls/>` on a plain connection: either the server
            // genuinely does not support it, or an active MITM stripped it to
            // keep the rest of the negotiation -- SASL included -- on a
            // channel it can read. Falling through to SASL
            // below is exactly the downgrade this refuses. `allow_plain` is
            // the one opt-out (`.onion`/`.i2p`, decided by the caller); a
            // Direct TLS stream never reaches here at all, since `encrypted`
            // already cleared `may_starttls` in that case.
            if !self.allow_plain {
                return Err(Error::Negotiation(
                    "server did not offer STARTTLS on a plain connection".into(),
                ));
            }
        }

        if self.mode == Mode::Bare {
            // Registration and friends: the host drives the stream from here.
            // The features are theirs to inspect, so they arrive as a stanza
            // right after the ready signal.
            self.state = State::Active;
            self.queued.push_back(Event::Stanza(el));
            return Ok(Some(Event::Ready {
                jid: None,
                resumed: false,
            }));
        }

        self.sm_offered = el.get_child("sm", NS_SM).is_some();

        // SASL2 first: it is only ever offered before authentication, and
        // when it is, resume, bind and SM all happen inside it. The XEP-0440
        // types are read from the features that carry the mechanisms, and
        // from those alone: what another `<stream:features/>` named is not
        // this offer's.
        if let Some(offer) = el.get_child("authentication", NS_SASL2) {
            let offer = offer.clone();
            self.cb_types = channel_binding_types(&el);
            self.start_sasl2(&offer, true)?;
            return Ok(self.queued.pop_front());
        }

        // Resume before binding: if it works there is no roster to fetch and
        // no history to catch up (§4.10). An honest server offers `<sm/>`
        // only after authentication; the gate is for the other kind, which
        // would otherwise be handed the resume id, a credential, in the
        // clear of any proof that it is the server that issued it.
        if let Some(resume) = self.resume.clone() {
            if self.sm_offered && self.authenticated {
                self.out.extend_from_slice(
                    format!(
                        "<resume xmlns='{NS_SM}' h='{}' previd='{}'/>",
                        resume.inbound_h,
                        minidom_escape(&resume.id)
                    )
                    .as_bytes(),
                );
                self.resume_sent = true;
                self.state = State::EnablingSm;
                return Ok(None);
            }
        }

        if let Some(mechs) = el.get_child("mechanisms", NS_SASL) {
            let offered: Vec<String> = mechs
                .children()
                .filter(|c| c.is("mechanism", NS_SASL))
                .map(|c| c.text())
                .collect();
            self.cb_types = channel_binding_types(&el);
            self.start_sasl(offered)?;
            return Ok(None);
        }

        if !self.authenticated {
            // Neither SASL nor SASL2 on offer before authentication: a
            // server (or whoever is in its place) skipping straight to
            // `<bind/>` gets no bound session without a proof of identity.
            return Err(Error::Negotiation("no SASL mechanisms offered".into()));
        }

        if el.get_child("bind", NS_BIND).is_some() {
            self.send_bind();
            return Ok(None);
        }

        Err(Error::Negotiation("no usable stream features offered".into()))
    }

    fn on_handshake(&mut self, el: Element) -> Result<Option<Event>, Error> {
        if el.name() == "handshake" {
            self.authenticated = true;
            self.state = State::Active;
            return Ok(Some(Event::Ready {
                jid: self.domain.parse().ok(),
                resumed: false,
            }));
        }
        // Some servers announce features to components too; they carry
        // nothing a component negotiates.
        if el.is("features", crate::xmlstream::NS_STREAM) {
            return Ok(None);
        }
        if el.is("error", crate::xmlstream::NS_STREAM) {
            return Err(Error::Negotiation(format!("component handshake refused: {}", condition_of(&el))));
        }
        Err(Error::Negotiation(format!("unexpected <{}/> during component handshake", el.name())))
    }

    /// Answer an RFC 6120 `<mechanisms/>` offer with one `<auth/>`.
    fn start_sasl(&mut self, offered: Vec<String>) -> Result<(), Error> {
        let mut mech = if self.oauth_discover {
            self.discovery_mechanism(&offered)?
        } else if self.cert_exception {
            auth::select_bound(
                &offered,
                &self.creds,
                self.channel_binding.clone(),
                self.end_point.as_deref(),
                self.cb_types.as_deref(),
                &self.domain,
            )?
        } else {
            auth::select_with(
                &offered,
                &self.creds,
                self.channel_binding.clone(),
                self.end_point.as_deref(),
                self.encrypted,
                self.cb_types.as_deref(),
                &self.domain,
            )?
        };
        self.ssdp_pending = mech.name().starts_with("SCRAM-");
        self.sasl_offered = offered;
        let initial = mech.initial();
        let name = mech.name().to_owned();
        self.auth = AuthInfo::default();
        self.note_mechanism(&name);
        self.out.extend_from_slice(
            format!(
                "<auth xmlns='{NS_SASL}' mechanism='{name}'>{}</auth>",
                BASE64_STANDARD.encode(&initial)
            )
            .as_bytes(),
        );
        self.mechanism = Some(mech);
        self.state = State::Authenticating;
        Ok(())
    }

    /// The discovery dial's mechanism: `OAUTHBEARER` with an empty token.
    fn discovery_mechanism(&self, offered: &[String]) -> Result<Box<dyn Mechanism + Send>, Error> {
        // The URL the challenge names is where the user is sent to sign in
        // and what everything after it trusts: on a stream anyone on the
        // path can rewrite, it would be theirs to choose.
        if !self.encrypted {
            return Err(Error::Auth("OAuth discovery needs TLS, and this stream is not encrypted".into()));
        }
        // The same under a certificate anyone could have presented.
        if self.cert_exception {
            return Err(Error::Auth(format!("{}, and OAuth discovery is not", auth::EXCEPTION_ONLY)));
        }
        if !offered.iter().any(|m| m == "OAUTHBEARER") {
            return Err(Error::Auth("the server offers no OAUTHBEARER (XEP-0493)".into()));
        }
        Ok(Box::new(OAuthBearer::new(auth::authzid(&self.creds.username, &self.domain), "")))
    }

    /// An `OAUTHBEARER` challenge is RFC 7628's error report (§3.2.2): its
    /// `status` is kept for the failure it announces, and on a discovery
    /// dial its `openid-configuration` is what the dial was for.
    fn on_oauth_challenge(&mut self, challenge: &[u8]) {
        if self.mechanism.as_ref().is_none_or(|m| m.name() != "OAUTHBEARER") {
            return;
        }
        let c = OAuthChallenge::parse(challenge).unwrap_or_default();
        self.oauth_status = Some(c.status).filter(|s| !s.is_empty());
        if self.oauth_discover && discovery_url_ok(&c.openid_configuration) {
            self.oauth_discovered = true;
            self.queued.push_back(Event::OAuthDiscovery { url: c.openid_configuration, scope: c.scope });
        }
    }

    /// The `<failure/>` that ends an OAuth mechanism. On a discovery dial
    /// it is the end, expected or not. A failure that says the token is
    /// bad -- `not-authorized`, `credentials-expired`, or the RFC 7628
    /// `invalid_token` status before it -- makes it dead and forgotten (so a
    /// retry does not present it again), the host is told, and the answer
    /// is whether a password is held to try next. Any other condition
    /// (`temporary-auth-failure`, `aborted`, `account-disabled`, ...) says
    /// nothing against the token: it is kept, and the failure is the end.
    fn on_oauth_failure(&mut self, condition: String) -> Result<bool, Error> {
        let status = self.oauth_status.take();
        if self.oauth_discover {
            return Err(Error::Auth(if self.oauth_discovered {
                format!("OAuth discovery complete: the server answered {condition}")
            } else {
                format!("OAuth discovery failed: the server named no openid-configuration ({condition})")
            }));
        }
        let dead = matches!(condition.as_str(), "not-authorized" | "credentials-expired")
            || status.as_deref() == Some("invalid_token");
        if !dead {
            return Err(Error::SaslFailure(condition));
        }
        let condition = match status {
            Some(s) if condition == "undefined-condition" => s,
            _ => condition,
        };
        self.creds.oauth_token = None;
        self.queued.push_back(Event::OAuthTokenRejected { condition });
        Ok(!self.creds.password.is_empty())
    }

    /// End with `e`, after the events already queued: the host must hear
    /// which credential died even when what was to follow it failed (a
    /// retry with nothing left to try), or it presents that credential
    /// again on its next connect.
    fn fail_after_queued(&mut self, e: Error) -> Result<Option<Event>, Error> {
        match self.queued.pop_front() {
            Some(ev) => {
                self.pending_error = Some(e);
                Ok(Some(ev))
            }
            None => Err(e),
        }
    }

    /// A discovery dial never signs in: a server that took the empty token
    /// is answered with an error, before any bind or session.
    fn refuse_discovery_success(&mut self) -> Result<(), Error> {
        if self.oauth_discover {
            self.mechanism = None;
            self.sasl2 = None;
            return Err(Error::Auth("OAuth discovery: the server accepted an empty token, and this dial does not sign in".into()));
        }
        Ok(())
    }

    fn on_sasl(&mut self, el: Element) -> Result<Option<Event>, Error> {
        if self.mechanism.is_none() {
            return Err(Error::Auth("no mechanism in progress".into()));
        }

        if el.is("challenge", NS_SASL) {
            let challenge = BASE64_STANDARD
                .decode(el.text().trim())
                .map_err(|e| Error::Auth(format!("bad base64 challenge: {e}")))?;
            self.check_server_first(&challenge)?;
            self.on_oauth_challenge(&challenge);
            let mech = self
                .mechanism
                .as_mut()
                .ok_or_else(|| Error::Auth("no mechanism in progress".into()))?;
            let response = mech
                .response(&challenge)
                .map_err(|e| Error::Auth(format!("{e}")))?;
            self.out.extend_from_slice(
                format!(
                    "<response xmlns='{NS_SASL}'>{}</response>",
                    BASE64_STANDARD.encode(&response)
                )
                .as_bytes(),
            );
            return Ok(self.queued.pop_front());
        }

        if el.is("success", NS_SASL) {
            self.refuse_discovery_success()?;
            let mech = self
                .mechanism
                .as_mut()
                .ok_or_else(|| Error::Auth("no mechanism in progress".into()))?;
            let data = BASE64_STANDARD.decode(el.text().trim()).unwrap_or_default();
            // Not optional: this is where SCRAM proves the *server* knew the
            // password. Skipping it leaves you authenticated to anyone.
            mech.success(&data)
                .map_err(|e| Error::Auth(format!("server signature rejected: {e:?}")))?;
            self.authenticated = true;
            self.restart();
            return Ok(None);
        }

        if el.is("failure", NS_SASL) {
            let condition = condition_of(&el);
            if self.mechanism.take().is_some_and(|m| auth::is_oauth(m.name())) {
                // RFC 6120 §6.4.5 lets the client try again after a
                // failure, on the same stream, with the offer it had.
                if self.on_oauth_failure(condition.clone())? {
                    if let Err(e) = self.start_sasl(self.sasl_offered.clone()) {
                        return self.fail_after_queued(e);
                    }
                    return Ok(self.queued.pop_front());
                }
                return self.fail_after_queued(Error::SaslFailure(condition));
            }
            return Err(Error::SaslFailure(condition));
        }

        Ok(None)
    }

    /// Answer a SASL2 `<authentication/>` offer with one `<authenticate/>`.
    ///
    /// `allow_token` is false on the retry after a refused FAST token, so
    /// the same token is not presented twice.
    fn start_sasl2(&mut self, offer: &Element, allow_token: bool) -> Result<(), Error> {
        let offered: Vec<String> = offer
            .children()
            .filter(|c| c.is("mechanism", NS_SASL2))
            .map(|c| c.text().trim().to_owned())
            .collect();
        if self.oauth_discover {
            // Nothing but the empty token: no user agent to key a FAST token
            // on, no bind and no resume id, since this stream never signs in.
            let mut mech = self.discovery_mechanism(&offered)?;
            let el = Element::builder("authenticate", NS_SASL2)
                .attr(nc("mechanism"), "OAUTHBEARER")
                .append(
                    Element::builder("initial-response", NS_SASL2)
                        .append(BASE64_STANDARD.encode(mech.initial()))
                        .build(),
                )
                .build();
            self.out.extend_from_slice(self.writer.stanza(&el).as_bytes());
            self.mechanism = Some(mech);
            self.sasl2 = Some(Sasl2Attempt::default());
            self.sasl2_offer = Some(offer.clone());
            self.state = State::Authenticating;
            return Ok(());
        }
        let inline = offer.get_child("inline", NS_SASL2);
        let bind2 = inline.and_then(|i| i.get_child("bind", NS_BIND2));
        // XEP-0386 §3.1: what the server will do inside the bind, as
        // `<feature var='…'/>` under the bind's own `<inline/>`.
        let bind_features: Vec<String> = bind2
            .and_then(|b| b.get_child("inline", NS_BIND2))
            .map(|i| {
                i.children()
                    .filter(|f| f.is("feature", NS_BIND2))
                    .filter_map(|f| f.attr("var").map(str::to_owned))
                    .collect()
            })
            .unwrap_or_default();
        let sm_inline = inline.is_some_and(|i| i.get_child("sm", NS_SM).is_some());
        // XEP-0484 §3.1: the HT mechanisms live under `<fast/>`, not in the
        // main list -- a token is not a password and is never tried as one.
        let fast: Vec<String> = inline
            .and_then(|i| i.get_child("fast", NS_FAST))
            .map(|f| {
                f.children()
                    .filter(|m| m.is("mechanism", NS_FAST))
                    .map(|m| m.text().trim().to_owned())
                    .collect()
            })
            .unwrap_or_default();

        let bindings = HtBindings {
            channel: self.channel_binding.clone(),
            end_point: self.end_point.clone(),
            tls12_exporter: self.tls12_exporter.clone(),
        };
        let mut bound_features = bind_features.clone();
        if sm_inline && !bound_features.iter().any(|f| f == NS_SM) {
            bound_features.push(NS_SM.to_owned());
        }
        let mut attempt = Sasl2Attempt { bound_features, ..Sasl2Attempt::default() };

        // The token first: that is what it is for. Only with the mechanism it
        // was issued for, only when this stream can bind to what that
        // mechanism names, and `-NONE` only under TLS, for the same reason
        // PLAIN is: without a binding the proof is the same bytes every time.
        let mut mech: Option<Box<dyn Mechanism + Send>> = None;
        // A token past the expiry the server gave is presented all the
        // same: the expiry is read against this device's clock, which may
        // run ahead, and the server, whose clock set it, is the judge
        // (XEP-0484 puts no expiry check on the client). One it refuses is
        // dropped as any refused token is.
        if allow_token {
            if let Some(t) = &self.creds.fast_token {
                // `-NONE` proves with the same bytes every time: under a
                // certificate an exception let through they could be
                // collected and replayed to the real server.
                let usable = fast.iter().any(|m| m == &t.mechanism)
                    && ((self.encrypted && !self.cert_exception) || t.mechanism != "HT-SHA-256-NONE");
                if let Some(cb) = bindings.data_for(&t.mechanism).filter(|_| usable) {
                    mech = Some(Box::new(HashedToken::new(
                        &t.mechanism,
                        &self.creds.username,
                        &t.token,
                        cb,
                    )));
                    // One more than every earlier presentation (XEP-0484
                    // §3.3), whatever became of them.
                    let mut presented = t.clone();
                    presented.count = Some(t.count.unwrap_or(0).saturating_add(1));
                    self.presented_count = presented.count;
                    self.presented = Some(presented.clone());
                    attempt.token = Some(presented);
                }
            }
        }
        // An OAuth token stands in for the password here: `select_with`
        // tries it first and says why when it cannot be used.
        let no_password = self.creds.password.is_empty() && self.creds.oauth().is_none();
        let mut mech = match mech {
            Some(m) => m,
            None if no_password => {
                // A device signed in from a QR code has a token and nothing
                // else; when the token cannot be used here, say why rather
                // than run SCRAM with an empty password to a `not-authorized`.
                return Err(Error::Auth(match &self.creds.fast_token {
                    Some(t) if !allow_token => format!(
                        "the FAST token for {} was refused and no password is held",
                        t.mechanism
                    ),
                    Some(t) => format!(
                        "the FAST token needs {}, which this stream cannot offer, and no password is held",
                        t.mechanism
                    ),
                    None => "no password and no FAST token".into(),
                }));
            }
            None if self.cert_exception => auth::select_bound(
                &offered,
                &self.creds,
                self.channel_binding.clone(),
                self.end_point.as_deref(),
                self.cb_types.as_deref(),
                &self.domain,
            )?,
            None => auth::select_with(
                &offered,
                &self.creds,
                self.channel_binding.clone(),
                self.end_point.as_deref(),
                self.encrypted,
                self.cb_types.as_deref(),
                &self.domain,
            )?,
        };
        self.ssdp_pending = mech.name().starts_with("SCRAM-");
        self.sasl_offered = offered.clone();

        // Ask for a token on every password (or OAuth) login the server can
        // issue one for -- for a device signed in through OAuth that is how
        // it stops needing the provider -- and on a token login only when the
        // host wants this token
        // invalidated -- rotation otherwise is the server's call (XEP-0484
        // §3.3), and arrives unasked in the `<success/>`.
        let want_token = !fast.is_empty()
            && attempt.token.as_ref().is_none_or(|t| t.invalidate);
        if want_token {
            // A `-NONE` token would not be presented on such a stream again
            // (above), so none is asked for on one.
            let none_ok = self.encrypted && !self.cert_exception;
            attempt.requested = match &self.fast_request {
                Some(m) => Some(m.clone()).filter(|m| {
                    fast.iter().any(|o| o == m)
                        && bindings.data_for(m).is_some()
                        && (none_ok || m != "HT-SHA-256-NONE")
                }),
                None => bindings.request(&fast, none_ok),
            };
        }

        let initial = mech.initial();
        let name = mech.name().to_owned();
        self.note_mechanism(&name);
        self.auth.sasl2 = true;
        self.auth.fast_token_used = attempt.token.is_some();
        self.auth.fast = !fast.is_empty() || attempt.token.is_some();
        self.auth.bind2 = bind2.is_some();
        let mut el = Element::builder("authenticate", NS_SASL2).attr(nc("mechanism"), &name);
        if !initial.is_empty() {
            el = el.append(
                Element::builder("initial-response", NS_SASL2)
                    .append(BASE64_STANDARD.encode(&initial))
                    .build(),
            );
        }
        let mut ua = Element::builder("user-agent", NS_SASL2)
            .attr(nc("id"), self.user_agent_id())
            .append(
                Element::builder("software", NS_SASL2)
                    .append(self.software.clone())
                    .build(),
            );
        if let Some(d) = &self.device {
            ua = ua.append(Element::builder("device", NS_SASL2).append(d.clone()).build());
        }
        el = el.append(ua.build());

        // Resume and bind together: the server resumes if it can and binds
        // afresh if it cannot (XEP-0386 §3.3), which is exactly the RFC 6120
        // path's `<failed/>`-then-bind in one round trip.
        if let (true, Some(r)) = (sm_inline, &self.resume) {
            el = el.append(
                Element::builder("resume", NS_SM)
                    .attr(nc("h"), r.inbound_h.to_string())
                    .attr(nc("previd"), &r.id)
                    .build(),
            );
            self.resume_sent = true;
        }
        if bind2.is_some() {
            let mut bind = Element::builder("bind", NS_BIND2)
                .append(Element::builder("tag", NS_BIND2).append(self.software.clone()).build());
            if bind_features.iter().any(|f| f == NS_SM) {
                bind = bind.append(Element::builder("enable", NS_SM).attr(nc("resume"), "true").build());
            }
            if bind_features.iter().any(|f| f == NS_CARBONS) {
                bind = bind.append(Element::builder("enable", NS_CARBONS).build());
                attempt.carbons = true;
            }
            // XEP-0352 inline: a fresh session starts active, so only the
            // other word is worth saying.
            if self.csi_inactive && bind_features.iter().any(|f| f == NS_CSI) {
                bind = bind.append(Element::builder("inactive", NS_CSI).build());
                attempt.csi_inactive = true;
            }
            el = el.append(bind.build());
        }
        if let Some(t) = &attempt.token {
            let mut f = Element::builder("fast", NS_FAST);
            if let Some(c) = t.count {
                f = f.attr(nc("count"), c.to_string());
            }
            if t.invalidate {
                f = f.attr(nc("invalidate"), "true");
            }
            el = el.append(f.build());
        }
        if let Some(m) = &attempt.requested {
            el = el.append(Element::builder("request-token", NS_FAST).attr(nc("mechanism"), m).build());
        }
        // XEP-0480: with a password in hand, let the server keep the hashes
        // it offers to upgrade to -- the ones it lacks for this account, so
        // a later login can use the stronger mechanism. Never on a token
        // login: the password is what the task derives from, and an OAuth
        // login does not prove the password it would derive from.
        if attempt.token.is_none() && !self.creds.password.is_empty() && !auth::is_oauth(&name) {
            for u in offer.children().filter(|c| c.is("upgrade", NS_SASL_UPGRADE)) {
                let name = u.text().trim().to_owned();
                if UPGRADES.contains(&name.as_str()) && !attempt.upgrades.contains(&name) {
                    el = el.append(Element::builder("upgrade", NS_SASL_UPGRADE).append(name.clone()).build());
                    attempt.upgrades.push(name);
                }
            }
        }

        self.out.extend_from_slice(self.writer.stanza(&el.build()).as_bytes());
        self.mechanism = Some(mech);
        self.sasl2 = Some(attempt);
        self.sasl2_offer = Some(offer.clone());
        self.state = State::Authenticating;
        Ok(())
    }

    fn on_sasl2(&mut self, el: Element) -> Result<Option<Event>, Error> {
        if el.is("challenge", NS_SASL2) {
            let challenge = BASE64_STANDARD
                .decode(el.text().trim())
                .map_err(|e| Error::Auth(format!("bad base64 challenge: {e}")))?;
            self.check_server_first(&challenge)?;
            self.on_oauth_challenge(&challenge);
            let mech = self
                .mechanism
                .as_mut()
                .ok_or_else(|| Error::Auth("no mechanism in progress".into()))?;
            let response = mech
                .response(&challenge)
                .map_err(|e| Error::Auth(format!("{e}")))?;
            self.out.extend_from_slice(
                self.writer
                    .stanza(
                        &Element::builder("response", NS_SASL2)
                            .append(BASE64_STANDARD.encode(&response))
                            .build(),
                    )
                    .as_bytes(),
            );
            return Ok(self.queued.pop_front());
        }

        if el.is("success", NS_SASL2) {
            self.refuse_discovery_success()?;
            return self.on_sasl2_success(&el);
        }

        if el.is("failure", NS_SASL2) {
            let condition = condition_of(&el);
            let attempt = self.sasl2.take().unwrap_or_default();
            if self.mechanism.take().is_some_and(|m| auth::is_oauth(m.name())) {
                // As for a refused FAST token below: the password, on the
                // same stream and the offer it still holds, when there is one.
                if self.on_oauth_failure(condition.clone())? {
                    if let Some(offer) = self.sasl2_offer.clone() {
                        if let Err(e) = self.start_sasl2(&offer, false) {
                            return self.fail_after_queued(e);
                        }
                        return Ok(self.queued.pop_front());
                    }
                }
                return self.fail_after_queued(Error::SaslFailure(condition));
            }
            if let Some(presented) = attempt.token {
                // XEP-0484 §3.4: a token refused as bad is a dead token. Only
                // the conditions that say so count: a server that is having
                // a moment (`temporary-auth-failure`), a request it could
                // not read, or anything else says nothing against the token,
                // which is kept, and the failure is the end -- as on the
                // OAuth path. A device whose only credential is the token
                // must not lose it to a transient refusal.
                if !token_dead(&condition) {
                    return Err(Error::SaslFailure(condition));
                }
                // With a password (or an OAuth token) in hand the stream is
                // still open and the server still holds its offer, so sign
                // in with that and ask for a replacement; without one, this
                // is the end.
                self.queued.push_back(Event::FastTokenRejected {
                    condition: condition.clone(),
                    token: presented.token,
                });
                if !self.creds.password.is_empty() || self.creds.oauth().is_some() {
                    if let Some(offer) = self.sasl2_offer.clone() {
                        if let Err(e) = self.start_sasl2(&offer, false) {
                            return self.fail_after_queued(e);
                        }
                        return Ok(self.queued.pop_front());
                    }
                }
                // The rejection is delivered before the failure that ends
                // the stream, so the host learns which credential died.
                self.pending_error = Some(Error::SaslFailure(condition));
                return Ok(self.queued.pop_front());
            }
            return Err(Error::SaslFailure(condition));
        }

        if el.is("continue", NS_SASL2) {
            return self.on_sasl2_continue(&el);
        }

        if el.is("task-data", NS_SASL2) {
            return self.on_sasl2_task_data(&el);
        }

        Ok(None)
    }

    /// XEP-0388 §2.6.3: the mechanism is done and the server wants a task
    /// before `<success/>`. The mechanism's final proof comes here, and is
    /// checked here: the server knew the password before anything is done
    /// for it. The one task this client performs is an XEP-0480 SCRAM
    /// upgrade it asked for; any other is a failed authentication, as
    /// XEP-0388 says an unsupported task is.
    fn on_sasl2_continue(&mut self, el: &Element) -> Result<Option<Event>, Error> {
        let tasks: Vec<String> = el
            .get_child("tasks", NS_SASL2)
            .map(|t| t.children().map(|c| c.text().trim().to_owned()).collect())
            .unwrap_or_default();
        let asked = self.sasl2.as_ref().map(|a| a.upgrades.clone()).unwrap_or_default();
        let Some(task) = tasks.iter().find(|t| asked.contains(t)).cloned() else {
            self.sasl2 = None;
            self.mechanism = None;
            return Err(Error::Auth(format!(
                "server requires a SASL2 task this client does not support: {}",
                if tasks.is_empty() { "(unnamed)".to_owned() } else { tasks.join(", ") }
            )));
        };
        let verified = self.sasl2.as_ref().is_some_and(|a| a.verified);
        if !verified {
            let data = el
                .get_child("additional-data", NS_SASL2)
                .and_then(|d| BASE64_STANDARD.decode(d.text().trim()).ok())
                .unwrap_or_default();
            let mech = self
                .mechanism
                .as_mut()
                .ok_or_else(|| Error::Auth("no mechanism in progress".into()))?;
            mech.success(&data)
                .map_err(|e| Error::Auth(format!("server signature rejected: {e:?}")))?;
        }
        if let Some(a) = self.sasl2.as_mut() {
            a.verified = true;
            a.task = Some(task.clone());
        }
        self.out.extend_from_slice(
            self.writer
                .stanza(&Element::builder("next", NS_SASL2).attr(nc("task"), task).build())
                .as_bytes(),
        );
        Ok(None)
    }

    /// XEP-0480 §3: the server's salt and iteration count for the upgrade
    /// under way, answered with the salted password under them (RFC 5802's
    /// `Hi(password, salt, i)`) with the task's hash.
    fn on_sasl2_task_data(&mut self, el: &Element) -> Result<Option<Event>, Error> {
        let task = self.sasl2.as_ref().and_then(|a| a.task.clone());
        let Some(task) = task else {
            return Err(Error::Auth("task data for no task under way".into()));
        };
        let salt = el
            .get_child("salt", NS_SCRAM_UPGRADE)
            .ok_or_else(|| Error::Auth(format!("{task}: task data without a salt")))?;
        let iterations: u32 = salt
            .attr("iterations")
            .and_then(|i| i.parse().ok())
            .filter(|i| *i > 0)
            .ok_or_else(|| Error::Auth(format!("{task}: no iteration count")))?;
        if iterations > MAX_UPGRADE_ITERATIONS {
            return Err(Error::Auth(format!(
                "{task}: {iterations} iterations, more than the {MAX_UPGRADE_ITERATIONS} this client spends"
            )));
        }
        let salt = BASE64_STANDARD
            .decode(salt.text().split_whitespace().collect::<String>())
            .map_err(|e| Error::Auth(format!("{task}: bad base64 salt: {e}")))?;
        if salt.is_empty() {
            return Err(Error::Auth(format!("{task}: an empty salt")));
        }
        let password = sasl::common::Password::Plain(self.creds.password.clone());
        let hash = match task.as_str() {
            "UPGR-SCRAM-SHA-1" => sasl::common::scram::Sha1::derive(&password, &salt, iterations),
            _ => Sha256::derive(&password, &salt, iterations),
        }
        .map_err(|e| Error::Auth(format!("{task}: {e:?}")))?;
        let reply = Element::builder("task-data", NS_SASL2)
            .append(
                Element::builder("hash", NS_SCRAM_UPGRADE)
                    .append(BASE64_STANDARD.encode(hash))
                    .build(),
            )
            .build();
        self.out.extend_from_slice(self.writer.stanza(&reply).as_bytes());
        Ok(None)
    }

    /// Read a SASL2 `<success/>`: the mechanism's final proof, the bound JID,
    /// the inline results, the token.
    fn on_sasl2_success(&mut self, el: &Element) -> Result<Option<Event>, Error> {
        let attempt = self
            .sasl2
            .take()
            .ok_or_else(|| Error::Auth("no SASL2 exchange in progress".into()))?;
        let mut mech = self
            .mechanism
            .take()
            .ok_or_else(|| Error::Auth("no mechanism in progress".into()))?;
        let data = el
            .get_child("additional-data", NS_SASL2)
            .and_then(|d| BASE64_STANDARD.decode(d.text().trim()).ok())
            .unwrap_or_default();
        // Not optional: SCRAM proves the server knew the password here, HT
        // that it knew the token. Skipping it leaves you authenticated to
        // anyone. After a task it was proved in the `<continue/>` already.
        if !attempt.verified {
            mech.success(&data)
                .map_err(|e| Error::Auth(format!("server signature rejected: {e:?}")))?;
        }
        self.authenticated = true;
        self.sasl2_offer = None;
        self.inline_enabled.clear();

        let jid: Option<Jid> = el
            .get_child("authorization-identifier", NS_SASL2)
            .and_then(|a| a.text().trim().parse().ok());

        // A token, asked for or rotated. Its mechanism is the one we asked
        // for, else the one we signed in with, which is what a rotated token
        // keeps.
        let token = el.get_child("token", NS_FAST).and_then(|t| {
            let mechanism = attempt
                .requested
                .clone()
                .or_else(|| attempt.token.as_ref().map(|t| t.mechanism.clone()))?;
            Some(Event::FastTokenIssued {
                token: t.attr("token")?.to_owned(),
                expiry: t.attr("expiry").map(str::to_owned),
                mechanism,
            })
        });

        // A token signed in with `invalidate` is gone once it has worked
        // (XEP-0484 §3.5); with no replacement in the `<success/>` the host
        // is told, as for a refused one, and forgets it.
        let invalidated = attempt
            .token
            .as_ref()
            .filter(|t| token.is_none() && t.invalidate)
            .map(|t| Event::FastTokenRejected { condition: "invalidated".into(), token: t.token.clone() });
        let token: Vec<Event> = token.into_iter().chain(invalidated).collect();

        // No `<stream:features/>` follows a `<success/>` that binds or
        // resumes: what the offer said a bound session has stands for them,
        // and the pre-authentication list (mechanisms, SASL2, registration)
        // goes, or nothing offered post-authentication -- CSI above all --
        // would ever be seen on this path.
        let bound_or_resumed =
            el.get_child("resumed", NS_SM).is_some() || el.get_child("bound", NS_BIND2).is_some();
        if bound_or_resumed {
            self.features = attempt.bound_features.clone();
            self.features_provisional = true;
        }

        if let Some(resumed) = el.get_child("resumed", NS_SM) {
            let acked = self.check_resumed(resumed)?;
            self.sm_enabled = true;
            self.sm_id = self.resume.as_ref().map(|r| r.id.clone());
            self.outbound_h = acked;
            self.sent_total = self.resume.as_ref().map_or(0, |r| r.sent_h);
            self.state = State::Active;
            self.queued.extend(token);
            return Ok(Some(Event::Ready { jid: None, resumed: true }));
        }
        // Not resumed, whether the server said `<failed/>` or said nothing:
        // the session we asked about is gone, and its count with it (§5).
        // That holds only if we asked (an inline `<resume/>` went out) or the
        // server bound afresh, which ends the old session either way. A
        // server whose `<inline/>` had no `<sm/>` was never asked: the
        // resume is kept for the post-authentication features, which send
        // the RFC 6120 `<resume/>` when they offer `<sm/>` (XEP-0198 §5).
        let asked = self.resume_sent || el.get_child("bound", NS_BIND2).is_some();
        if asked && self.resume.take().is_some() {
            self.failed_h = el
                .get_child("failed", NS_SM)
                .and_then(|f| f.attr("h"))
                .and_then(|h| h.parse().ok());
            self.resume_refused = true;
            self.inbound_h = 0;
            self.sm_id = None;
        }

        if let Some(bound) = el.get_child("bound", NS_BIND2) {
            self.pending_jid = jid.clone();
            if let Some(enabled) = bound.get_child("enabled", NS_SM) {
                self.sm_enabled = true;
                self.take_enabled(enabled);
                self.inline_enabled.push(NS_SM.to_owned());
            }
            // Carbons: `<enable/>` is answered with an empty result over IQ,
            // and inside `<bound/>` with nothing at all (XEP-0386 §3.2 only
            // has the server include results that exist), so the request
            // having been made against a server that advertised it is what
            // there is to record.
            if attempt.carbons {
                self.inline_enabled.push(NS_CARBONS.to_owned());
            }
            // Like carbons, `<inactive/>` is answered with nothing.
            if attempt.csi_inactive {
                self.inline_enabled.push(NS_CSI.to_owned());
            }
            self.state = State::Active;
            self.queued.extend(token);
            return Ok(Some(Event::Ready { jid, resumed: false }));
        }

        // Authenticated but not bound: no restart (XEP-0388 §2.6.1), the
        // server's post-authentication features follow on the same stream and
        // the RFC 6120 bind takes it from there.
        self.state = State::Features;
        self.queued.extend(token);
        Ok(self.queued.pop_front())
    }

    /// `<enabled/>`: the resume id only when the server says the session
    /// may be resumed (`resume='true'` or `'1'`; XEP-0198 §3 lets it give
    /// an id and no resume), and the window it keeps it for.
    fn take_enabled(&mut self, el: &Element) {
        let resumable = matches!(el.attr("resume"), Some("true" | "1"));
        self.sm_id = el.attr("id").filter(|_| resumable).map(str::to_owned);
        self.sm_max = el.attr("max").and_then(|m| m.parse().ok()).filter(|_| resumable);
    }

    /// `<resumed/>` must name the session we asked to resume and say how far
    /// it got: a `previd` other than ours is some other session (a server's
    /// bug, or one handing us somebody else's), and a count that is missing
    /// cannot confirm or replay anything. Either way the session is not
    /// ours to keep, and the id is given up.
    fn check_resumed(&mut self, el: &Element) -> Result<u32, Error> {
        let ours = self.resume.as_ref().map(|r| r.id.as_str());
        let previd = el.attr("previd");
        if previd.is_none() || previd != ours {
            self.resume_refused = true;
            return Err(Error::Negotiation(
                "the server resumed a session other than the one asked for".into(),
            ));
        }
        match el.attr("h").and_then(|h| h.parse::<u32>().ok()) {
            Some(h) => Ok(h),
            None => {
                self.resume_refused = true;
                Err(Error::Negotiation("the server's <resumed/> carries no count".into()))
            }
        }
    }

    /// The first challenge of a SCRAM exchange is the server-first message:
    /// its iteration count must be one this client will spend (see
    /// [`MAX_SCRAM_ITERATIONS`]; checked here, before the mechanism derives,
    /// because the crate's own `Scram` takes any `u32`), and its XEP-0474
    /// hash, if it carries one, must be of what we saw offered. A count that
    /// is missing or not a number is left to the mechanism, which refuses it.
    fn check_server_first(&mut self, challenge: &[u8]) -> Result<(), Error> {
        if !std::mem::take(&mut self.ssdp_pending) {
            return Ok(());
        }
        if let Some(i) = auth::scram_iterations(challenge) {
            if !auth::scram_iterations_ok(i) {
                return Err(Error::Auth(format!(
                    "the server asks for {i} SCRAM iterations; this client spends between 1 and {MAX_SCRAM_ITERATIONS}"
                )));
            }
        }
        let name = self.mechanism.as_ref().map(|m| m.name().to_owned()).unwrap_or_default();
        auth::check_ssdp(&name, challenge, &self.sasl_offered, self.cb_types.as_deref())
    }

    fn send_bind(&mut self) {
        let resource = match &self.resource {
            Some(r) => format!("<resource>{}</resource>", minidom_escape(r)),
            None => String::new(),
        };
        // RFC 7395 framing needs the namespace spelled out. In `Open` framing
        // `jabber:client` is the stream header's default namespace and every
        // stanza inherits it, but a WebSocket frame is a document of its own
        // with no header above it, so a bare `<iq>` is an element in no
        // namespace at all and a server parses it as one. (Stanzas the host
        // sends are `Element`s and carry theirs already; this is the one
        // stanza the stream writes itself.)
        let ns = match self.reader.framing() {
            crate::xmlstream::Framing::Framed => format!(" xmlns='{}'", crate::NS_CLIENT),
            crate::xmlstream::Framing::Open => String::new(),
        };
        self.out.extend_from_slice(
            format!(
                "<iq{ns} type='set' id='bind'><bind xmlns='{NS_BIND}'>{resource}</bind></iq>"
            )
            .as_bytes(),
        );
        self.state = State::Binding;
    }

    fn on_bind(&mut self, el: Element) -> Result<Option<Event>, Error> {
        // Only the answer to our own request (RFC 6120 §7.6): its id, and a
        // result or an error. Any other iq the server sends before the bind
        // is done is not the bind's answer, however it is shaped.
        if el.name() != "iq" || el.attr("id") != Some("bind") {
            return Ok(None);
        }
        match el.attr("type") {
            Some("result") => {}
            Some("error") => return Err(Error::Bind(stanza_condition_of(&el))),
            other => {
                return Err(Error::Negotiation(format!(
                    "the answer to the bind is of type {}, neither result nor error",
                    other.unwrap_or("(none)")
                )));
            }
        }
        let jid = el
            .get_child("bind", NS_BIND)
            .and_then(|b| b.get_child("jid", NS_BIND))
            .map(|j| j.text())
            .and_then(|t| t.parse::<Jid>().ok());

        self.pending_jid = jid;
        if !self.sm_offered {
            // No stream management on this server. Stanzas flow unacked,
            // which is what every pre-XEP-0198 client did.
            self.state = State::Active;
            return Ok(Some(Event::Ready {
                jid: self.pending_jid.clone(),
                resumed: false,
            }));
        }
        // Enable SM last, so the counters start at the point stanzas begin.
        self.out.extend_from_slice(
            format!("<enable xmlns='{NS_SM}' resume='true'/>").as_bytes(),
        );
        self.state = State::EnablingSm;
        Ok(None)
    }

    fn on_sm_setup(&mut self, el: Element) -> Result<Option<Event>, Error> {
        if el.is("enabled", NS_SM) {
            self.sm_enabled = true;
            self.take_enabled(&el);
            self.state = State::Active;
            return Ok(Some(Event::Ready {
                jid: self.pending_jid.clone(),
                resumed: false,
            }));
        }

        if el.is("resumed", NS_SM) {
            let acked = self.check_resumed(&el)?;
            self.sm_enabled = true;
            self.state = State::Active;
            // The id lives on: §5 says a resumed stream keeps the previd it
            // was resumed with, and the next drop resumes with it again.
            // Without this line a session could be resumed exactly once --
            // the second drop found no id and bound afresh (seen 2026-09-23
            // from a host's suite, whose peer had every session on file).
            self.sm_id = self.resume.as_ref().map(|r| r.id.clone());
            self.outbound_h = acked;
            self.sent_total = self.resume.as_ref().map_or(0, |r| r.sent_h);
            return Ok(Some(Event::Ready {
                jid: None,
                resumed: true,
            }));
        }

        if el.is("failed", NS_SM) {
            if self.resume.take().is_some() {
                // §4.10: the window expired. Not an error -- it is the normal
                // path into a fresh bind plus MAM catch-up. We are already
                // authenticated and the server will not repeat its features,
                // so bind now with the features it already sent.
                // The refusal may still say how far the old stream got (§5);
                // the host uses it to confirm rather than resend that prefix.
                self.failed_h = el.attr("h").and_then(|h| h.parse().ok());
                self.resume_refused = true;
                self.inbound_h = 0;
                self.sm_id = None;
                self.send_bind();
                return Ok(None);
            }
            // `<enable/>` itself was refused: the server advertised SM and
            // then declined it. Run without, as a server that never offered
            // it would have had us do.
            self.sm_enabled = false;
            self.state = State::Active;
            return Ok(Some(Event::Ready {
                jid: self.pending_jid.clone(),
                resumed: false,
            }));
        }

        Ok(None)
    }

    fn on_active(&mut self, el: Element) -> Result<Option<Event>, Error> {
        // A server that bound the stream inside SASL2 may still announce its
        // post-authentication features afterwards (XEP-0388 leaves it free
        // to). They are the same list [`Stream::features`] reports, not a
        // stanza, and a bare stream -- whose host reads features itself --
        // never gets here with one.
        if self.mode == Mode::Client && el.is("features", crate::xmlstream::NS_STREAM) {
            self.features = el.children().map(|c| c.ns()).collect();
        self.features_provisional = false;
            return Ok(None);
        }
        // SM traffic is not application data and must not reach the pipeline.
        if el.is("r", NS_SM) {
            // Not answered here: the count that may go out is what the host
            // has made durable, and only the host knows that (§4.1).
            return Ok(Some(Event::AckRequested));
        }
        if el.is("a", NS_SM) {
            // An `<a/>` whose `h` is missing or not a number confirms
            // nothing, and read as 0 it would still have passed for an
            // answer to the `<r/>` a dead link's probe is waiting on.
            let Some(h) = el.attr("h").and_then(|v| v.parse::<u32>().ok()) else {
                return Err(Error::Negotiation(format!(
                    "the server's <a/> carries no count: h={:?}",
                    el.attr("h").unwrap_or_default()
                )));
            };
            // §4: a count past what was sent is a stream error, and nothing
            // it claims is confirmed -- a server (or a proxy rewriting
            // counts) that says it handled what it never received would
            // otherwise have the host show messages as delivered that no
            // one got, and never resend them.
            if self.ack_too_high(h) {
                let sent = self.sent_total;
                return Err(self.fail_handled_count_too_high(h, sent));
            }
            return Ok(Some(Event::Acked(h)));
        }

        // Only these three count toward `h` (§4.9): the counter covers every
        // stanza, presence and IQ included, and miscounting shows up only on
        // reconnect.
        if matches!(el.name(), "message" | "presence" | "iq") {
            self.inbound_h = self.inbound_h.wrapping_add(1);
        }
        if self.mode == Mode::Component {
            return Ok(Some(Event::Stanza(rewrite_ns(&el, NS_COMPONENT, NS_CLIENT))));
        }
        Ok(Some(Event::Stanza(el)))
    }
}

/// A copy of `el` with every element in namespace `from` moved to `to`,
/// attributes and text kept. Children in other namespaces (`<body/>` is in
/// the stanza namespace, `<x xmlns='jabber:x:oob'/>` is not) are untouched.
fn rewrite_ns(el: &Element, from: &str, to: &str) -> Element {
    let ns = if el.ns() == from { to.to_owned() } else { el.ns() };
    let mut out = Element::builder(el.name(), ns).build();
    *out.attrs_mut() = el.attrs().clone();
    for node in el.nodes() {
        match node {
            Node::Element(c) => {
                out.append_child(rewrite_ns(c, from, to));
            }
            Node::Text(t) => out.append_text_node(t.clone()),
        }
    }
    out
}

/// An attribute name for the element builder, from a literal that is
/// known to be a valid `NcName`.
fn nc(name: &'static str) -> rxml::NcName {
    rxml::NcName::try_from(name.to_owned()).unwrap_or_else(|_| unreachable!("{name} is an NcName"))
}

/// The `from` a client stream's header carries: the account's bare JID,
/// escaped for an attribute. None when there is no account to name.
fn client_from(creds: &Credentials, domain: &str) -> Option<String> {
    if creds.username.is_empty() {
        return None;
    }
    Some(minidom_escape(&format!("{}@{domain}", creds.username)))
}

/// Escape text for an element body.
fn minidom_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            c => out.push(c),
        }
    }
    out
}

/// The XEP-0440 channel-binding types a `<stream:features/>` names in its
/// `<sasl-channel-binding/>`, `None` when it has none.
fn channel_binding_types(features: &Element) -> Option<Vec<String>> {
    let cb = features.get_child("sasl-channel-binding", NS_SASL_CB)?;
    Some(
        cb.children()
            .filter(|c| c.is("channel-binding", NS_SASL_CB))
            .filter_map(|c| c.attr("type").map(str::to_owned))
            .collect(),
    )
}

/// The local name of the first child, which is how both stream errors and SASL
/// failures name their condition.
/// Whether a discovery challenge's `openid-configuration` may go to the
/// host: no control characters, and https, or http to this machine
/// (localhost, `[::1]`, 127.0.0.0/8) -- taco_http_url_refusal's rule, by
/// which the host fetches it.
fn discovery_url_ok(url: &str) -> bool {
    if url.chars().any(char::is_control) {
        return false;
    }
    let lower = url.to_ascii_lowercase();
    if lower.starts_with("https://") {
        return lower.len() > "https://".len();
    }
    let Some(rest) = lower.strip_prefix("http://") else { return false };
    let auth = rest.split(['/', '?', '#']).next().unwrap_or("");
    let host = auth.rsplit('@').next().unwrap_or("");
    let host = match host.find(']') {
        Some(end) if host.starts_with('[') => &host[..=end],
        _ => host.split(':').next().unwrap_or(""),
    };
    let octets: Vec<&str> = host.split('.').collect();
    host == "localhost"
        || host == "[::1]"
        || (octets.len() == 4
            && octets[0] == "127"
            && octets[1..].iter().all(|o| (1..=3).contains(&o.len()) && o.bytes().all(|b| b.is_ascii_digit())))
}

/// Whether a SASL `<failure/>` condition says the FAST token presented is
/// dead (XEP-0484 §3.4): refused (`not-authorized`), past its life
/// (`credentials-expired`), or of an account that can no longer sign in
/// with it (`account-disabled`). Every other condition --
/// `temporary-auth-failure`, `malformed-request`, `mechanism-too-weak`,
/// `incorrect-encoding`, `aborted`, ... -- is about the attempt, not the
/// token. The list is public so a host can tell the two apart in the same
/// words ([`Event::FastTokenRejected`]).
pub fn token_dead(condition: &str) -> bool {
    matches!(condition, "not-authorized" | "credentials-expired" | "account-disabled")
}

fn condition_of(el: &Element) -> String {
    el.children()
        .find(|c| c.name() != "text")
        .map(|c| c.name().to_owned())
        .unwrap_or_else(|| "undefined-condition".into())
}

/// The condition of a stanza error (RFC 6120 §8.3): the first non-`text`
/// child of its `<error/>`, not of the stanza itself, whose children are
/// `<error/>` and, from a server that echoes the request, the original
/// payload. Read from the stanza a bind refused with `<conflict/>` came
/// back as `error` or `bind`, and the host's retry with another resource
/// never ran (review 2026-09-23 M4).
fn stanza_condition_of(el: &Element) -> String {
    el.children()
        .find(|c| c.name() == "error")
        .map(condition_of)
        .unwrap_or_else(|| "undefined-condition".into())
}

/// The human-readable `<text/>` beside the condition, if any.
fn text_of(el: &Element) -> Option<String> {
    el.children()
        .find(|c| c.name() == "text")
        .map(|c| c.text())
        .filter(|t| !t.trim().is_empty())
}

#[cfg(test)]
mod tests {
    use super::{Out, discovery_url_ok};

    /// An empty append is no element: over a WebSocket it would otherwise
    /// go out as an empty frame between two real ones.
    #[test]
    fn an_empty_append_is_not_a_frame() {
        let mut out = Out::default();
        out.extend_from_slice(b"<a/>");
        out.extend_from_slice(b"");
        out.extend_from_slice(b"<b/>");
        assert_eq!(out.take_frames(), [b"<a/>".to_vec(), b"<b/>".to_vec()]);
    }

    /// The discovery URL the host may fetch: https anywhere, http only to
    /// this machine -- an IPv6 loopback in brackets included, with or
    /// without a port -- and nothing with a control character in it.
    #[test]
    fn a_discovery_url_is_https_or_http_to_this_machine() {
        assert!(discovery_url_ok("https://auth.example.com/.well-known/openid-configuration"));
        assert!(discovery_url_ok("http://[::1]:5280/.well-known/openid-configuration"));
        assert!(discovery_url_ok("http://[::1]/x"));
        assert!(discovery_url_ok("http://127.0.0.1:8080/x"));
        assert!(discovery_url_ok("http://localhost/x"));
        assert!(!discovery_url_ok("http://[::2]:5280/x"));
        assert!(!discovery_url_ok("http://auth.example.com/x"));
        assert!(!discovery_url_ok("https://"));
        assert!(!discovery_url_ok("https://auth.example.com/\n"));
    }
}
