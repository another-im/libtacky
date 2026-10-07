//! An in-process XMPP peer for tests.
//!
//! Listens on a loopback port and plays the server side of exactly what this
//! crate's client negotiates: stream headers, SCRAM-SHA-256 (verified for
//! real, so a broken proof fails) and, once the socket is TLS,
//! SCRAM-SHA-256-PLUS with the `tls-exporter` binding checked against the
//! peer's own exporter, resource binding, XEP-0198 enable, resume,
//! `<r/>`/`<a/>`, and then stanzas both ways under a test's control. Nothing
//! here is a server; it is a fixture with a socket, so the transport thread,
//! the FFI and a host's binding can be driven end to end without leaving the
//! process, and so the same fixture serves every layer.
//!
//! Since 2026-09-18 it also plays TLS, which is what makes the rustls paths
//! *executed* rather than merely compiled: given a certificate and key
//! ([`PeerConfig::tls`]) it offers `<starttls/>` and upgrades in place, or
//! speaks TLS from the first byte (XEP-0368), or serves RFC 7395 framing over
//! a WebSocket with or without TLS underneath ([`PeerTransport`]). The
//! certificate is the test's to make -- nothing is checked in and nothing
//! expires -- and the client trusts it through
//! [`crate::transport::TlsTrust::extra_roots`], so the handshake is real and
//! verification is on.
//!
//! It plays XEP-0493's OAuth mechanisms too ([`PeerConfig::offer_oauth`]):
//! `OAUTHBEARER` as Prosody answers it -- a token it does not know, an empty
//! one included, gets the RFC 7628 JSON challenge naming
//! [`OAUTH_DISCOVERY_URL`], then `<failure/>` -- and ejabberd's `X-OAUTH2`.
//!
//! It is deliberately small and literal. It does PLAIN only when a test
//! lists it ([`PeerConfig::password_mechanisms`]), and it answers one
//! connection at a time.

use std::collections::HashMap;
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::Duration;

use base64::Engine;
use base64::prelude::BASE64_STANDARD;
use minidom::Element;
use sasl::common::Password;
use sasl::common::scram::{ScramProvider, Sha256};

use crate::auth::{ht_initiator, ht_responder};
use crate::stream::{
    NS_BIND, NS_BIND2, NS_CARBONS, NS_CSI, NS_FAST, NS_SASL, NS_SASL2, NS_SASL_CB, NS_SASL_UPGRADE, NS_SCRAM_UPGRADE, NS_SM,
};

/// The salt the peer hands an XEP-0480 upgrade task.
const UPGRADE_SALT: &[u8] = b"upgrade-salt-for-tests";
use crate::xmlstream::{Framing, Incoming, NS_FRAMING, NS_STREAM, Reader};

/// The `openid-configuration` the peer's RFC 7628 error challenge names:
/// where Prosody's mod_http_oauth2 serves its metadata.
pub const OAUTH_DISCOVERY_URL: &str = "https://example.test/.well-known/oauth-authorization-server";

/// The STARTTLS namespace, which the peer offers and answers.
pub const NS_TLS: &str = "urn:ietf:params:xml:ns:xmpp-tls";

/// The certificate the peer presents, and the key it proves it with.
///
/// A single self-signed certificate acting as its own root is all a test needs:
/// hand the same `cert_der` to the client as a trust anchor and the chain is
/// one link long. DER, not PEM, because that is what both rustls and
/// [`crate::transport::TlsTrust`] take.
#[derive(Debug, Clone)]
pub struct PeerIdentity {
    /// The peer's certificate, DER-encoded.
    pub cert_der: Vec<u8>,
    /// Its private key, DER-encoded (PKCS#8).
    pub key_der: Vec<u8>,
}

/// How the peer's socket is set up, and therefore which framing it speaks.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum PeerTransport {
    /// Plain TCP, `<stream:stream>` framing, no TLS offered. The default, and
    /// what every test that is not about TLS wants.
    #[default]
    Tcp,
    /// Plain TCP that offers `<starttls/>` and upgrades in place when asked.
    /// Needs [`PeerConfig::tls`].
    StartTls,
    /// TLS from the first byte (XEP-0368). Needs [`PeerConfig::tls`].
    DirectTls,
    /// RFC 7395 framing over a WebSocket: `<open/>` in place of a header and
    /// one element per frame. `secure` puts TLS underneath, which is `wss://`
    /// and needs [`PeerConfig::tls`].
    WebSocket {
        /// TLS under the WebSocket.
        secure: bool,
    },
}

impl PeerTransport {
    /// Whether this transport needs a certificate.
    pub fn needs_tls(self) -> bool {
        matches!(
            self,
            Self::StartTls | Self::DirectTls | Self::WebSocket { secure: true }
        )
    }

    /// The framing the client will use against it.
    pub fn framing(self) -> Framing {
        match self {
            Self::WebSocket { .. } => Framing::Framed,
            _ => Framing::Open,
        }
    }
}

/// What the peer accepts and offers.
#[derive(Debug, Clone)]
pub struct PeerConfig {
    /// The one account it knows.
    pub username: String,
    /// Its password.
    pub password: String,
    /// The domain it claims in headers and bound JIDs.
    pub domain: String,
    /// Offer `<sm xmlns='urn:xmpp:sm:3'/>` after authentication.
    pub offer_sm: bool,
    /// Refuse every `<enable/>` with `<failed/>` even when SM was offered.
    pub refuse_enable: bool,
    /// Refuse every `<resume/>` with `<failed h='N'/>`, N being how many of
    /// the client's stanzas the old stream handled: a server whose window
    /// expired but that still reports where it got to (§5). The session is
    /// forgotten, so the client binds afresh.
    pub refuse_resume: bool,
    /// Answer no `<resume/>` at all: the socket stays open and silent, the
    /// shape of a server (or a middlebox) that took the connection and
    /// then hung. What the client's resume deadline is for.
    pub hang_resume: bool,
    /// Sit on the client's first stream header for this long before the
    /// pre-authentication features go out: a slow link, where the socket,
    /// TLS and SASL take longer than the client's resume deadline. Zero,
    /// the default, answers at once.
    pub handshake_delay: Duration,
    /// Over-report the count on `<resumed h='N'/>` by this much: a server
    /// (or a proxy rewriting counts) that claims to have handled stanzas
    /// the client never sent, which XEP-0198 §4 makes a stream error on
    /// the client's side. Zero, the default, is an honest peer. The add
    /// wraps, so a value near `u32::MAX` under-reports instead: a server
    /// that says less than it handled, takes the resends the client owes
    /// it for that, and then acks its own count of both.
    pub resume_h_extra: u32,
    /// Extra feature elements, as XML, to offer before authentication. In-band
    /// registration tests put `<register/>` here.
    pub extra_pre_auth_features: Vec<String>,
    /// Extra feature elements, as XML, to offer after authentication beside
    /// `<bind/>` and `<sm/>`: where a server puts `<csi xmlns='urn:xmpp:csi:0'/>`.
    /// What the client sends in answer to one (`<inactive/>`, say) is not a
    /// stanza and reaches the test as a [`PeerEvent::Stanza`] all the same.
    pub extra_post_auth_features: Vec<String>,
    /// Follow a SASL2 `<success/>` that bound or resumed with
    /// `<stream:features/>` of its own, as Prosody does and ejabberd does
    /// not: `extra_post_auth_features` alone (no `<bind/>`, no `<sm/>`), in
    /// the same write. With CSI named inline but not here, a client that
    /// trusted the inline list and said `<active/>` would be answered with
    /// unsupported-stanza-type by a Prosody without mod_csi.
    pub features_after_bound: bool,
    /// Answer the client's `<r/>`. Off, the client's unacked queue only ever
    /// drains through an explicit `<a/>` from the test, which is how a test
    /// arranges for stanzas to be in flight when the connection drops.
    pub answer_r: bool,
    /// Bind this bare JID instead of `username@domain`: a misbehaving server
    /// handing back someone else's identity.
    pub bind_as: Option<String>,
    /// Refuse every bind with an `<iq type='error'/>` carrying this
    /// stanza-error condition (`conflict`, say) inside `<error/>`, the
    /// request echoed before it as ejabberd does. The client's host is
    /// expected to see the condition and pick another resource.
    pub refuse_bind: Option<String>,
    /// Accept an XEP-0114 component whose header opens in
    /// `jabber:component:accept`, with this shared secret. None refuses
    /// component streams.
    pub component_secret: Option<String>,
    /// How the socket is set up. [`PeerTransport::Tcp`] by default.
    pub transport: PeerTransport,
    /// The certificate to present. Required by every [`PeerTransport`] whose
    /// `needs_tls` is true; ignored otherwise.
    pub tls: Option<PeerIdentity>,
    /// Put `<required/>` inside the `<starttls/>` offer. A client that refuses
    /// to upgrade then has nothing it may do but give up, which is what a test
    /// of "the offer was honoured" wants to be sure of.
    pub require_starttls: bool,
    /// Offer XEP-0388 SASL2 beside the RFC 6120 mechanisms, with XEP-0386
    /// Bind 2 inline (XEP-0198 and XEP-0280 inside it) and XEP-0198 inline
    /// resume -- the shape ejabberd 26 offers a header that names its
    /// account. The peer then answers `<authenticate/>` with one
    /// `<success/>` carrying `<bound/>`, and never restarts the stream.
    pub offer_sasl2: bool,
    /// With `offer_sasl2`, also name XEP-0352 among the Bind 2 inline
    /// features (`<feature var='urn:xmpp:csi:0'/>`), as ejabberd does with
    /// `mod_client_state`: the only place a client binding inside SASL2
    /// learns of CSI, since no post-authentication features follow.
    pub offer_csi_inline: bool,
    /// With `offer_sasl2`, also offer XEP-0484 FAST: `HT-SHA-256-NONE`,
    /// `-EXPR` and `-ENDP` under `<fast/>`, a token on `<request-token/>`,
    /// and token logins verified against what was issued.
    pub offer_fast: bool,
    /// Tokens the peer treats as already issued, for a test that signs in
    /// with a token without first asking for one. Any `HT-SHA-256-*`
    /// mechanism the peer can bind on this connection is accepted for them.
    pub fast_tokens: Vec<String>,
    /// Speak TLS 1.2 and nothing later: a server where the client binds
    /// SCRAM to no exporter (it keeps to the 1.3 one), and where
    /// `tls-server-end-point` still is.
    pub tls12_only: bool,
    /// Name these XEP-0440 channel-binding types in a
    /// `<sasl-channel-binding/>` beside the mechanisms, once TLS is up
    /// (`tls-server-end-point` alone is what ejabberd names; `tls-exporter`
    /// and `tls-unique` are the others a client knows). `None`, the
    /// default, names nothing, as a server without XEP-0440 does.
    pub channel_binding_types: Option<Vec<String>>,
    /// Rotate FAST tokens: every token login is answered with a new token
    /// in the `<success/>`, unasked (XEP-0484 §3.3), and the token used is
    /// forgotten, so presenting it again is refused.
    pub rotate_tokens: bool,
    /// With `rotate_tokens`, rotate the way ejabberd's mod_auth_fast does
    /// instead: a current and a next token, the current one still good
    /// after the next is issued and until the next has been used once, and
    /// a login with the current one issuing a next in place of the one
    /// before (which stops working).
    pub rotate_keeps_current: bool,
    /// Refuse every FAST token login with this SASL condition
    /// (`temporary-auth-failure`, ...), whatever the token: a server
    /// having a moment.
    pub refuse_tokens_with: Option<String>,
    /// XEP-0480 upgrades to offer in the SASL2 feature (`UPGR-SCRAM-SHA-256`
    /// and the like). A SCRAM login that asks for one is answered with a
    /// `<continue/>` naming it, the task's salt, and a `<success/>` once the
    /// salted password the client sends is the one the peer computes.
    pub offer_upgrades: Vec<String>,
    /// The OAuth mechanisms to offer (XEP-0493), `OAUTHBEARER` and/or
    /// `X-OAUTH2`, in the RFC 6120 list and in the SASL2 one alike. A
    /// SASL2 login with either is answered as a password login is: with the
    /// FAST token it asked for, when [`PeerConfig::offer_fast`] is on.
    pub offer_oauth: Vec<String>,
    /// The OAuth access tokens the peer accepts for its one account.
    pub oauth_tokens: Vec<String>,
    /// The password mechanisms to list, in the RFC 6120 list and the SASL2
    /// one alike, in place of `SCRAM-SHA-256` and (on TLS) its `-PLUS`: a
    /// server that offers `PLAIN` alone, say, or SCRAM without `-PLUS`. An
    /// RFC 6120 `<auth/>` for a password mechanism not listed is refused
    /// with `<invalid-mechanism/>`, and `PLAIN`, when listed, is played
    /// there: the password checked, `<success/>` for the right one. `None`,
    /// the default, offers SCRAM as always.
    pub password_mechanisms: Option<Vec<String>>,
}

impl Default for PeerConfig {
    fn default() -> Self {
        Self {
            username: "me".into(),
            password: "secret".into(),
            domain: "example.test".into(),
            offer_sm: true,
            refuse_enable: false,
            refuse_resume: false,
            hang_resume: false,
            handshake_delay: Duration::ZERO,
            resume_h_extra: 0,
            extra_pre_auth_features: Vec::new(),
            extra_post_auth_features: Vec::new(),
            features_after_bound: false,
            answer_r: true,
            bind_as: None,
            refuse_bind: None,
            component_secret: None,
            transport: PeerTransport::Tcp,
            tls: None,
            require_starttls: true,
            offer_sasl2: false,
            offer_csi_inline: false,
            offer_fast: false,
            fast_tokens: Vec::new(),
            tls12_only: false,
            channel_binding_types: None,
            rotate_tokens: false,
            rotate_keeps_current: false,
            refuse_tokens_with: None,
            offer_upgrades: Vec::new(),
            offer_oauth: Vec::new(),
            oauth_tokens: Vec::new(),
            password_mechanisms: None,
        }
    }
}

/// Orders from the test to the peer.
#[derive(Debug)]
pub enum PeerCmd {
    /// Write this XML to the client verbatim.
    Send(String),
    /// Send `<r/>`.
    RequestAck,
    /// Drop the TCP connection without a footer, keeping SM state so the
    /// client may resume. The count of client stanzas handled is lowered by
    /// the argument first, which is how a test makes the client replay: those
    /// stanzas were "in flight" and never reached the server.
    Drop(u32),
    /// Send `</stream:stream>` and close.
    Close,
    /// Send a WebSocket Ping with this payload: what a server's keepalive
    /// timer does, and what a proxy in front of one does too. The client's
    /// Pong comes back as [`PeerEvent::Pong`]. Means nothing on a peer that is
    /// not a WebSocket; such a Ping is logged and dropped.
    Ping(Vec<u8>),
    /// Send a WebSocket Close frame carrying this reason, then hang up: how
    /// a server ends the connection at the WebSocket layer rather than with
    /// `<close/>`. The reason is free text the client must never read as
    /// XML. Logged and dropped on a peer that is not a WebSocket.
    WsClose(String),
}

/// What the peer saw.
#[derive(Debug)]
pub enum PeerEvent {
    /// A client connected.
    Connected,
    /// The client's stream header arrived, with whatever `from` it carried.
    /// Once per header, so a STARTTLS or SASL restart produces another.
    Header {
        /// The `from` attribute, an account's bare JID when the client sent one.
        from: Option<String>,
    },
    /// The client sent a SASL2 `<authenticate/>`; what it asked for.
    Sasl2 {
        /// The mechanism attribute.
        mechanism: String,
        /// The `<user-agent id=…/>`.
        user_agent_id: Option<String>,
        /// Bind 2 was requested inline.
        bind: bool,
        /// XEP-0198 `<enable/>` inside the bind.
        sm_inline: bool,
        /// XEP-0280 `<enable/>` inside the bind.
        carbons_inline: bool,
        /// XEP-0352 inside the bind: `inactive` or `active`, the element's
        /// name.
        csi_inline: Option<String>,
        /// XEP-0198 `<resume previd=…/>` inline, with its previd.
        resume: Option<String>,
        /// A FAST token was presented (`<fast/>`).
        fast: bool,
        /// The `count` on that `<fast/>`.
        count: Option<u32>,
        /// A FAST token was requested, for this mechanism.
        request_token: Option<String>,
    },
    /// The client sent an RFC 6120 `<auth/>`, for this mechanism, whatever
    /// became of it.
    Auth {
        /// The mechanism attribute.
        mechanism: String,
    },
    /// The client presented an OAuth token, over SASL2 or RFC 6120 SASL.
    OAuth {
        /// `OAUTHBEARER` or `X-OAUTH2`.
        mechanism: String,
        /// The token as sent: empty for a discovery dial.
        token: String,
        /// `OAUTHBEARER`'s GS2 `a=`, X-OAUTH2's username.
        authzid: Option<String>,
    },
    /// The peer issued this FAST token in a `<success/>`.
    TokenIssued(String),
    /// The client finished an XEP-0480 upgrade task; whether the salted
    /// password it sent was the right one.
    Upgraded {
        /// The task.
        task: String,
        /// The hash matched the peer's own.
        ok: bool,
    },
    /// The client opened a SCRAM exchange that the peer answered: the
    /// channel-binding type its gs2 header named (`tls-exporter` or
    /// `tls-server-end-point`), `None` under the unbound mechanism.
    Scram {
        /// The binding, as the client's gs2 header named it.
        binding: Option<String>,
    },
    /// Authentication succeeded.
    Authenticated,
    /// A `<resume/>` arrived and was left unanswered ([`PeerConfig::hang_resume`]).
    ResumeHung,
    /// The client bound (fresh) or resumed.
    Ready {
        /// Whether it was a resume.
        resumed: bool,
    },
    /// A message, presence or iq, or anything at all in bare mode.
    Stanza(Element),
    /// The client sent `<a h='N'/>`.
    Ack(u32),
    /// The client asked for an ack and got `<a h='N'/>`.
    AckRequested(u32),
    /// The STARTTLS upgrade completed; everything after it is inside TLS.
    TlsEstablished,
    /// The client sent its stream footer: it left politely, not by dropping
    /// the socket. `Closed` follows either way.
    FooterReceived,
    /// The client answered a [`PeerCmd::Ping`]; the payload it echoed.
    Pong(Vec<u8>),
    /// The connection ended.
    Closed,
}

/// The fixture. Dropping it stops the listener.
#[derive(Debug)]
pub struct FakePeer {
    /// Where to dial.
    pub addr: SocketAddr,
    /// How it was configured to answer.
    pub transport: PeerTransport,
    cmd: Sender<PeerCmd>,
    events: Receiver<PeerEvent>,
    stop: Arc<AtomicBool>,
    handle: Option<JoinHandle<()>>,
}

impl FakePeer {
    /// Bind a loopback port and start answering.
    pub fn spawn(cfg: PeerConfig) -> Self {
        assert!(
            !cfg.transport.needs_tls() || cfg.tls.is_some(),
            "PeerTransport::{:?} needs PeerConfig::tls",
            cfg.transport
        );
        let transport = cfg.transport;
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind loopback");
        listener.set_nonblocking(true).expect("nonblocking listener");
        let addr = listener.local_addr().expect("local addr");
        let (cmd_tx, cmd_rx) = mpsc::channel();
        let (ev_tx, ev_rx) = mpsc::channel();
        let stop = Arc::new(AtomicBool::new(false));
        let stop2 = stop.clone();
        let handle = thread::Builder::new()
            .name("fakepeer".into())
            .spawn(move || accept_loop(listener, cfg, cmd_rx, ev_tx, stop2))
            .expect("spawn fakepeer");
        Self {
            addr,
            transport,
            cmd: cmd_tx,
            events: ev_rx,
            stop,
            handle: Some(handle),
        }
    }

    /// The `ws://` or `wss://` url to dial, for a WebSocket peer.
    ///
    /// The host is `localhost` rather than `127.0.0.1` because that is the name
    /// the certificate carries and the name TLS verifies; the port is the one
    /// the listener actually got.
    pub fn ws_url(&self) -> String {
        let scheme = match self.transport {
            PeerTransport::WebSocket { secure: true } => "wss",
            PeerTransport::WebSocket { secure: false } => "ws",
            other => panic!("ws_url on a {other:?} peer"),
        };
        format!("{scheme}://localhost:{}/xmpp-websocket", self.addr.port())
    }

    /// Queue an order.
    pub fn cmd(&self, c: PeerCmd) {
        let _ = self.cmd.send(c);
    }

    /// Write XML to the client.
    pub fn send(&self, xml: impl Into<String>) {
        self.cmd(PeerCmd::Send(xml.into()));
    }

    /// Everything recorded so far and not yet taken, without waiting.
    pub fn drain(&self) -> Vec<PeerEvent> {
        let mut out = Vec::new();
        while let Ok(ev) = self.events.try_recv() {
            out.push(ev);
        }
        out
    }

    /// The next event, or `None` after `timeout`.
    pub fn recv(&self, timeout: Duration) -> Option<PeerEvent> {
        match self.events.recv_timeout(timeout) {
            Ok(ev) => Some(ev),
            Err(RecvTimeoutError::Timeout) | Err(RecvTimeoutError::Disconnected) => None,
        }
    }

    /// Wait for an event matching `pred`, skipping others.
    pub fn wait_for(
        &self,
        timeout: Duration,
        mut pred: impl FnMut(&PeerEvent) -> bool,
    ) -> Option<PeerEvent> {
        let deadline = std::time::Instant::now() + timeout;
        loop {
            let left = deadline.saturating_duration_since(std::time::Instant::now());
            if left.is_zero() {
                return None;
            }
            let ev = self.recv(left)?;
            if pred(&ev) {
                return Some(ev);
            }
        }
    }

    /// The next stanza the client sent, skipping other events.
    pub fn expect_stanza(&self, timeout: Duration) -> Option<Element> {
        match self.wait_for(timeout, |e| matches!(e, PeerEvent::Stanza(_))) {
            Some(PeerEvent::Stanza(el)) => Some(el),
            _ => None,
        }
    }
}

impl Drop for FakePeer {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(h) = self.handle.take() {
            let _ = h.join();
        }
    }
}

// ---------------------------------------------------------------------------

/// One SM session the peer remembers, so a later connection may resume it.
#[derive(Debug, Clone, Default)]
struct SmSession {
    /// Client stanzas handled.
    handled: u32,
    /// Stanzas we sent.
    sent: u32,
}

struct Shared {
    cfg: PeerConfig,
    sessions: HashMap<String, SmSession>,
    next_sid: u32,
    /// FAST tokens that sign in: the configured ones and every one issued.
    tokens: Vec<String>,
    next_token: u32,
    /// Under `rotate_keeps_current`: the current token and the next one.
    fast_pair: Option<(String, String)>,
}

/// What one SASL2 `<authenticate/>` asked for inline, held until the
/// mechanism has finished so the `<success/>` can answer it.
#[derive(Debug, Default, Clone)]
struct Sasl2Req {
    bind: bool,
    sm_inline: bool,
    resume: Option<(String, u32)>,
    request_token: Option<String>,
    /// The XEP-0480 upgrades asked for that the peer offers.
    upgrades: Vec<String>,
}

/// Trace to stderr when `FAKEPEER_DEBUG` is set. A fixture that goes quiet is
/// otherwise diagnosed from the client's side only, which reports "connection
/// reset" whatever the peer actually tripped over.
macro_rules! trace {
    ($($arg:tt)*) => {
        if std::env::var_os("FAKEPEER_DEBUG").is_some() {
            eprintln!("fakepeer: {}", format_args!($($arg)*));
        }
    };
}

fn accept_loop(
    listener: TcpListener,
    cfg: PeerConfig,
    cmd: Receiver<PeerCmd>,
    events: Sender<PeerEvent>,
    stop: Arc<AtomicBool>,
) {
    let tokens = cfg.fast_tokens.clone();
    let mut shared = Shared {
        cfg,
        sessions: HashMap::new(),
        next_sid: 1,
        tokens,
        next_token: 1,
        fast_pair: None,
    };
    while !stop.load(Ordering::SeqCst) {
        match listener.accept() {
            Ok((sock, _)) => {
                // Stale orders from a previous connection must not leak into
                // this one.
                while cmd.try_recv().is_ok() {}
                let _ = events.send(PeerEvent::Connected);
                // TLS and the WebSocket upgrade happen before any XMPP does,
                // and either can fail on its own -- a client that will not
                // trust the certificate closes here, which is what the
                // untrusted-certificate test asserts.
                match setup(sock, &shared.cfg) {
                    Ok(sock) => {
                        serve_one(sock, &mut shared, &cmd, &events, &stop);
                    }
                    Err(e) => trace!("setup failed: {e}"),
                }
                let _ = events.send(PeerEvent::Closed);
            }
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                thread::sleep(Duration::from_millis(5));
            }
            Err(_) => break,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Phase {
    /// Before the client's first header.
    Start,
    /// Pre-auth features sent, waiting for `<auth/>` (or, in bare use, for
    /// anything at all).
    PreAuth,
    /// SCRAM server-first sent, waiting for the client's proof.
    ScramFinal,
    /// The same, inside SASL2: the proof comes as `<response
    /// xmlns='urn:xmpp:sasl:2'/>` and the answer is a SASL2 `<success/>`.
    Sasl2ScramFinal,
    /// RFC 7628's error challenge sent, waiting for the client's ^A to
    /// answer it with `<failure/>`.
    OAuthError,
    /// SCRAM done inside SASL2, `<continue/>` sent for an upgrade task:
    /// waiting for `<next/>`, then for the task's answer.
    Sasl2Task,
    /// Authenticated, waiting for the restart header.
    AuthDone,
    /// Post-auth features sent, waiting for bind or resume.
    PostAuth,
    /// Bound, waiting for `<enable/>` or stanzas.
    Bound,
    /// Stanzas flow.
    Active,
}

/// Put TLS and/or a WebSocket under the XMPP, per the config.
fn setup(sock: TcpStream, cfg: &PeerConfig) -> std::io::Result<PeerSock> {
    // Long enough for a handshake the client is actually driving, short enough
    // that a client which never speaks does not hold the peer thread past the
    // test's own timeout.
    let _ = sock.set_read_timeout(Some(Duration::from_secs(5)));
    let _ = sock.set_nodelay(true);
    let bytes = match cfg.transport {
        PeerTransport::Tcp | PeerTransport::StartTls => ByteSock::Plain(sock),
        PeerTransport::DirectTls | PeerTransport::WebSocket { secure: true } => {
            wrap_server_tls(sock, cfg.tls.as_ref().expect("tls identity"), cfg.tls12_only)?
        }
        PeerTransport::WebSocket { secure: false } => ByteSock::Plain(sock),
    };
    let out = match cfg.transport {
        PeerTransport::WebSocket { .. } => {
            // accept_hdr, not accept: RFC 7395 names `xmpp` as the
            // subprotocol, the client asks for it, and tungstenite's client
            // refuses a handshake that does not echo it back
            // ("Server sent no subprotocol"). A plain `accept` answers with no
            // subprotocol at all.
            let ws = tungstenite::accept_hdr(
                bytes,
                |_req: &tungstenite::handshake::server::Request,
                 mut res: tungstenite::handshake::server::Response| {
                    res.headers_mut().insert(
                        "Sec-WebSocket-Protocol",
                        tungstenite::http::HeaderValue::from_static("xmpp"),
                    );
                    Ok(res)
                },
            )
            .map_err(|e| std::io::Error::other(e.to_string()))?;
            PeerSock::Ws(Box::new(ws))
        }
        _ => PeerSock::Bytes(bytes),
    };
    // Back to the short poll the serve loop wants, now that the handshakes
    // that needed a patient socket are done.
    out.set_read_timeout(Some(Duration::from_millis(20)));
    Ok(out)
}

/// The opening header, in whichever framing this peer speaks. In RFC 7395 it
/// is `<open/>` and is its own frame; the features that follow are another.
fn header(framing: Framing, domain: &str) -> String {
    if framing == Framing::Framed {
        return format!(
            "<open xmlns='{NS_FRAMING}' from='{domain}' id='peer' version='1.0'/>"
        );
    }
    header_open(domain)
}

/// `<stream:features>`, wrapped so it stands alone in a frame: in `Open`
/// framing the prefix is declared by the header, but a WebSocket frame is a
/// document of its own and has to declare it again.
fn features(framing: Framing, inner: &str) -> String {
    match framing {
        Framing::Framed => {
            format!("<stream:features xmlns:stream='{NS_STREAM}'>{inner}</stream:features>")
        }
        Framing::Open => format!("<stream:features>{inner}</stream:features>"),
    }
}

/// The closing tag, per framing.
fn footer(framing: Framing) -> String {
    match framing {
        Framing::Framed => format!("<close xmlns='{NS_FRAMING}'/>"),
        Framing::Open => "</stream:stream>".into(),
    }
}

fn header_open(domain: &str) -> String {
    format!(
        "<?xml version='1.0'?><stream:stream from='{domain}' id='peer' version='1.0' \
         xmlns='jabber:client' xmlns:stream='{NS_STREAM}'>"
    )
}

fn serve_one(
    mut sock: PeerSock,
    shared: &mut Shared,
    cmd: &Receiver<PeerCmd>,
    events: &Sender<PeerEvent>,
    stop: &Arc<AtomicBool>,
) {
    let framing = shared.cfg.transport.framing();
    let mut reader = Reader::new(framing);
    let mut phase = Phase::Start;
    let mut scram: Option<ScramServer> = None;
    let mut sid: Option<String> = None;
    let mut sm = SmSession::default();
    let mut sm_on = false;
    let mut sasl2_req: Option<Sasl2Req> = None;
    // The server's final SCRAM proof, held while an upgrade task runs.
    let mut task_proof: Vec<u8> = Vec::new();
    // Whether STARTTLS has already run on this connection, so a second
    // `<starttls/>` is refused rather than tearing the socket down again.
    let mut tls_done = shared.cfg.transport != PeerTransport::StartTls;
    let mut buf: Vec<u8> = Vec::new();

    macro_rules! out {
        ($s:expr) => {{
            let s: String = $s;
            if let Err(e) = sock.write_all(s.as_bytes()) {
                trace!("write failed: {e}");
                return;
            }
        }};
    }

    loop {
        if stop.load(Ordering::SeqCst) {
            return;
        }
        // Orders first.
        while let Ok(c) = cmd.try_recv() {
            match c {
                PeerCmd::Send(xml) => {
                    if sm_on && starts_stanza(&xml) {
                        sm.sent = sm.sent.wrapping_add(1);
                    }
                    out!(xml);
                }
                PeerCmd::RequestAck => out!(format!("<r xmlns='{NS_SM}'/>")),
                PeerCmd::Drop(lost) => {
                    if let Some(id) = &sid {
                        let mut saved = sm.clone();
                        saved.handled = saved.handled.wrapping_sub(lost);
                        shared.sessions.insert(id.clone(), saved);
                    }
                    sock.shutdown();
                    return;
                }
                PeerCmd::Close => {
                    out!(footer(framing));
                    sock.shutdown();
                    return;
                }
                PeerCmd::Ping(payload) => {
                    if let Err(e) = sock.ping(payload) {
                        trace!("ping failed: {e}");
                        return;
                    }
                }
                PeerCmd::WsClose(reason) => {
                    if let Err(e) = sock.ws_close(&reason) {
                        trace!("websocket close failed: {e}");
                    }
                    sock.shutdown();
                    return;
                }
            }
        }

        buf.clear();
        match sock.read(&mut buf) {
            Ok(Got::Data) => {}
            Ok(Got::Pong(payload)) => {
                let _ = events.send(PeerEvent::Pong(payload));
                continue;
            }
            Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => continue,
            // EOF or a reset without a footer: the client went away without
            // closing, which is exactly when a server keeps the session for
            // resumption.
            Err(e) => {
                trace!("read ended: {e:?}");
                if let Some(id) = &sid {
                    shared.sessions.insert(id.clone(), sm.clone());
                }
                return;
            }
        }
        reader.feed(&buf);

        // RFC 7395 §3.4: a frame carries exactly one element. Held to here
        // because a peer that quietly accepted two is a peer that passes a
        // client a real server would have closed the stream on -- which is
        // precisely what happened to the browser driver, whose acks could
        // share a frame while every test against this peer stayed green.
        // `PeerSock::read` hands over one frame's payload per call, so the
        // count below is per frame.
        let mut per_frame = 0usize;

        loop {
            let item = match reader.next() {
                Ok(Some(i)) => {
                    per_frame += 1;
                    if framing == Framing::Framed && per_frame > 1 {
                        trace!("two elements in one websocket frame");
                        out!(format!(
                            "<stream:error xmlns:stream='{NS_STREAM}'>\
                             <not-well-formed xmlns='urn:ietf:params:xml:ns:xmpp-streams'/>\
                             </stream:error>"
                        ));
                        out!(footer(framing));
                        sock.shutdown();
                        return;
                    }
                    i
                }
                Ok(None) => break,
                Err(e) => {
                    trace!("parse error: {e}");
                    return;
                }
            };
            trace!("phase={phase:?} item={item:?}");
            match item {
                Incoming::Closed | Incoming::Redirect(_) => {
                    let _ = events.send(PeerEvent::FooterReceived);
                    let _ = sock.write_all(footer(framing).as_bytes());
                    sock.shutdown();
                    return;
                }
                Incoming::Header(hdr) => match phase {
                    Phase::Start => {
                        let _ = events.send(PeerEvent::Header {
                            from: hdr.attr("from").map(str::to_owned),
                        });
                        if !shared.cfg.handshake_delay.is_zero() {
                            thread::sleep(shared.cfg.handshake_delay);
                        }
                        let mut feats = String::new();
                        if !tls_done {
                            // Alone in the features, as RFC 6120 requires while
                            // a mandatory-to-negotiate feature is outstanding:
                            // a client offered SASL in the same breath could
                            // authenticate in the clear.
                            let required = if shared.cfg.require_starttls {
                                "<required/>"
                            } else {
                                ""
                            };
                            feats.push_str(&format!(
                                "<starttls xmlns='{NS_TLS}'>{required}</starttls>"
                            ));
                        } else {
                            for f in &shared.cfg.extra_pre_auth_features {
                                feats.push_str(f);
                            }
                            // `-PLUS` only where there is a channel to bind
                            // to, as a server does: on plain TCP a client
                            // seeing it offered would have nothing to bind.
                            let plus = sock.tls().is_some();
                            feats.push_str(&format!(
                                "<mechanisms xmlns='{NS_SASL}'>{}{}</mechanisms>",
                                password_mechanisms(&shared.cfg, plus),
                                oauth_mechanisms(&shared.cfg)
                            ));
                            if shared.cfg.offer_sasl2 {
                                feats.push_str(&sasl2_feature(&shared.cfg, plus));
                            }
                            if let Some(types) = &shared.cfg.channel_binding_types {
                                let named: String = types
                                    .iter()
                                    .map(|t| format!("<channel-binding type='{t}'/>"))
                                    .collect();
                                feats.push_str(&format!(
                                    "<sasl-channel-binding xmlns='{NS_SASL_CB}'>{named}</sasl-channel-binding>"
                                ));
                            }
                        }
                        // Two writes, not one: a WebSocket frame must hold
                        // exactly one element (RFC 7395), and in `Open` framing
                        // two writes are indistinguishable from one.
                        out!(header(framing, &shared.cfg.domain));
                        out!(features(framing, &feats));
                        phase = Phase::PreAuth;
                    }
                    Phase::AuthDone => {
                        let sm_feat = if shared.cfg.offer_sm {
                            format!("<sm xmlns='{NS_SM}'/>")
                        } else {
                            String::new()
                        };
                        let extra: String = shared.cfg.extra_post_auth_features.concat();
                        out!(header(framing, &shared.cfg.domain));
                        out!(features(
                            framing,
                            &format!("<bind xmlns='{NS_BIND}'/>{sm_feat}{extra}")
                        ));
                        phase = Phase::PostAuth;
                    }
                    _ => {}
                },
                Incoming::Stanza(el) => {
                    match phase {
                        // XEP-0114: a component answers the header's id with
                        // SHA-1(id + secret). The header went out as a client
                        // one (the component ignores features), so the id is
                        // the same "peer" every header here carries.
                        Phase::PreAuth if el.name() == "handshake" => {
                            use sha1::Digest;
                            let mut h = sha1::Sha1::new();
                            h.update(b"peer");
                            h.update(shared.cfg.component_secret.as_deref().unwrap_or_default().as_bytes());
                            let want = h.finalize().iter().map(|b| format!("{b:02x}")).collect::<String>();
                            if shared.cfg.component_secret.is_some() && el.text() == want {
                                out!("<handshake/>".to_string());
                                phase = Phase::Active;
                                let _ = events.send(PeerEvent::Authenticated);
                            } else {
                                out!(format!(
                                    "<stream:error xmlns:stream='{NS_STREAM}'>\
                                     <not-authorized xmlns='urn:ietf:params:xml:ns:xmpp-streams'/>\
                                     </stream:error>"
                                ));
                                out!(footer(framing));
                                sock.shutdown();
                                return;
                            }
                        }
                        Phase::PreAuth if el.is("starttls", NS_TLS) => {
                            if tls_done {
                                out!(format!("<failure xmlns='{NS_TLS}'/>"));
                                continue;
                            }
                            let Some(id) = shared.cfg.tls.clone() else {
                                out!(format!("<failure xmlns='{NS_TLS}'/>"));
                                continue;
                            };
                            // `<proceed/>` goes out in the clear, and must be
                            // on the wire before the handshake starts: the
                            // client sends its ClientHello the moment it reads
                            // this, and a peer still holding it buffered would
                            // deadlock against its own socket.
                            out!(format!("<proceed xmlns='{NS_TLS}'/>"));
                            if sock.upgrade_tls(&id, shared.cfg.tls12_only).is_err() {
                                return;
                            }
                            sock.set_read_timeout(Some(Duration::from_millis(20)));
                            tls_done = true;
                            // A TLS upgrade restarts the stream: everything
                            // said before it is discarded, including the
                            // features, and the client sends a fresh header.
                            reader.reset();
                            phase = Phase::Start;
                            let _ = events.send(PeerEvent::TlsEstablished);
                            break;
                        }
                        Phase::PreAuth if el.is("auth", NS_SASL) => {
                            if !tls_done {
                                // Refusing rather than obliging: a peer that
                                // authenticates in the clear after offering a
                                // required STARTTLS would let a client skip the
                                // upgrade and the test would still pass.
                                out!(format!(
                                    "<failure xmlns='{NS_SASL}'><encryption-required/></failure>"
                                ));
                                continue;
                            }
                            let mechanism = el.attr("mechanism").unwrap_or("");
                            let _ = events.send(PeerEvent::Auth { mechanism: mechanism.to_owned() });
                            let oauth = shared.cfg.offer_oauth.iter().any(|m| m == mechanism);
                            if let Some(listed) = &shared.cfg.password_mechanisms {
                                if !oauth && !listed.iter().any(|m| m == mechanism) {
                                    out!(format!("<failure xmlns='{NS_SASL}'><invalid-mechanism/></failure>"));
                                    continue;
                                }
                                if mechanism == "PLAIN" {
                                    // [authzid] NUL authcid NUL password.
                                    let initial = BASE64_STANDARD.decode(el.text().trim()).unwrap_or_default();
                                    let mut parts = initial.split(|b| *b == 0).skip(1);
                                    let right = parts.next() == Some(shared.cfg.username.as_bytes())
                                        && parts.next() == Some(shared.cfg.password.as_bytes());
                                    if right {
                                        out!(format!("<success xmlns='{NS_SASL}'/>"));
                                        let _ = events.send(PeerEvent::Authenticated);
                                        reader.reset();
                                        phase = Phase::AuthDone;
                                        break;
                                    }
                                    out!(format!("<failure xmlns='{NS_SASL}'><not-authorized/></failure>"));
                                    continue;
                                }
                            }
                            if oauth {
                                let initial = BASE64_STANDARD.decode(el.text().trim()).unwrap_or_default();
                                match check_oauth(&shared.cfg, mechanism, &initial, events) {
                                    OAuthVerdict::Ok => {
                                        out!(format!("<success xmlns='{NS_SASL}'/>"));
                                        let _ = events.send(PeerEvent::Authenticated);
                                        reader.reset();
                                        phase = Phase::AuthDone;
                                        break;
                                    }
                                    OAuthVerdict::Challenge(c) => {
                                        out!(format!("<challenge xmlns='{NS_SASL}'>{c}</challenge>"));
                                        phase = Phase::OAuthError;
                                    }
                                    OAuthVerdict::Refused => {
                                        out!(format!("<failure xmlns='{NS_SASL}'><not-authorized/></failure>"));
                                    }
                                }
                                continue;
                            }
                            let Some(bindings) = scram_binding(mechanism, &sock, &shared.cfg)
                            else {
                                out!(format!("<failure xmlns='{NS_SASL}'><invalid-mechanism/></failure>"));
                                continue;
                            };
                            let first = BASE64_STANDARD.decode(el.text().trim()).unwrap_or_default();
                            let mut s = ScramServer::new(&shared.cfg.username, &shared.cfg.password, bindings);
                            match s.first(&first) {
                                Some(server_first) => {
                                    out!(format!(
                                        "<challenge xmlns='{NS_SASL}'>{}</challenge>",
                                        BASE64_STANDARD.encode(server_first)
                                    ));
                                    let _ = events.send(PeerEvent::Scram { binding: s.binding_type() });
                                    scram = Some(s);
                                    phase = Phase::ScramFinal;
                                }
                                None => {
                                    out!(format!("<failure xmlns='{NS_SASL}'><not-authorized/></failure>"));
                                }
                            }
                        }
                        Phase::PreAuth if el.is("authenticate", NS_SASL2) => {
                            if !tls_done || !shared.cfg.offer_sasl2 {
                                out!(format!(
                                    "<failure xmlns='{NS_SASL2}'><malformed-request xmlns='{NS_SASL}'/></failure>"
                                ));
                                continue;
                            }
                            let mechanism = el.attr("mechanism").unwrap_or("").to_owned();
                            let bind = el.get_child("bind", NS_BIND2);
                            let resume = el.get_child("resume", NS_SM).map(|r| {
                                (
                                    r.attr("previd").unwrap_or("").to_owned(),
                                    r.attr("h").and_then(|h| h.parse().ok()).unwrap_or(0),
                                )
                            });
                            let req = Sasl2Req {
                                bind: bind.is_some(),
                                sm_inline: bind.is_some_and(|b| b.get_child("enable", NS_SM).is_some()),
                                resume: resume.clone(),
                                request_token: el
                                    .get_child("request-token", NS_FAST)
                                    .and_then(|r| r.attr("mechanism"))
                                    .map(str::to_owned),
                                upgrades: el
                                    .children()
                                    .filter(|u| u.is("upgrade", NS_SASL_UPGRADE))
                                    .map(|u| u.text().trim().to_owned())
                                    .filter(|u| shared.cfg.offer_upgrades.contains(u))
                                    .collect(),
                            };
                            let _ = events.send(PeerEvent::Sasl2 {
                                mechanism: mechanism.clone(),
                                user_agent_id: el
                                    .get_child("user-agent", NS_SASL2)
                                    .and_then(|u| u.attr("id"))
                                    .map(str::to_owned),
                                bind: req.bind,
                                sm_inline: req.sm_inline,
                                carbons_inline: bind
                                    .is_some_and(|b| b.get_child("enable", NS_CARBONS).is_some()),
                                csi_inline: bind.and_then(|b| {
                                    b.children().find(|c| c.ns() == NS_CSI).map(|c| c.name().to_owned())
                                }),
                                resume: resume.map(|(id, _)| id),
                                fast: el.get_child("fast", NS_FAST).is_some(),
                                count: el
                                    .get_child("fast", NS_FAST)
                                    .and_then(|f| f.attr("count"))
                                    .and_then(|c| c.parse().ok()),
                                request_token: req.request_token.clone(),
                            });
                            let initial = el
                                .get_child("initial-response", NS_SASL2)
                                .and_then(|i| BASE64_STANDARD.decode(i.text().trim()).ok())
                                .unwrap_or_default();
                            if let Some(bindings) = scram_binding(&mechanism, &sock, &shared.cfg) {
                                let mut s = ScramServer::new(&shared.cfg.username, &shared.cfg.password, bindings);
                                match s.first(&initial) {
                                    Some(server_first) => {
                                        out!(format!(
                                            "<challenge xmlns='{NS_SASL2}'>{}</challenge>",
                                            BASE64_STANDARD.encode(server_first)
                                        ));
                                        let _ = events.send(PeerEvent::Scram { binding: s.binding_type() });
                                        scram = Some(s);
                                        sasl2_req = Some(req);
                                        phase = Phase::Sasl2ScramFinal;
                                    }
                                    None => {
                                        out!(format!(
                                            "<failure xmlns='{NS_SASL2}'><not-authorized xmlns='{NS_SASL}'/></failure>"
                                        ));
                                    }
                                }
                                continue;
                            }
                            if shared.cfg.offer_oauth.contains(&mechanism) {
                                match check_oauth(&shared.cfg, &mechanism, &initial, events) {
                                    OAuthVerdict::Ok => {
                                        let (xml, feats, next) = finish_sasl2(
                                            shared, &req, &[], framing, &mut sid, &mut sm, &mut sm_on, events,
                                        );
                                        out!(xml);
                                        if let Some(f) = feats {
                                            out!(f);
                                        }
                                        phase = next;
                                    }
                                    OAuthVerdict::Challenge(c) => {
                                        out!(format!("<challenge xmlns='{NS_SASL2}'>{c}</challenge>"));
                                        phase = Phase::OAuthError;
                                    }
                                    OAuthVerdict::Refused => {
                                        out!(format!(
                                            "<failure xmlns='{NS_SASL2}'><not-authorized xmlns='{NS_SASL}'/></failure>"
                                        ));
                                    }
                                }
                                continue;
                            }
                            if mechanism.starts_with("HT-SHA-256-") && shared.cfg.offer_fast {
                                // `authcid NUL HMAC(token, "Initiator" || cb)`:
                                // find the token that produces this proof
                                // under this connection's binding, and answer
                                // with the "Responder" proof for it.
                                let cb = sock.ht_binding(&mechanism, &shared.cfg);
                                let mut parts = initial.splitn(2, |b| *b == 0);
                                let user = parts.next().unwrap_or_default();
                                let proof = parts.next().unwrap_or_default();
                                let matched = match &cb {
                                    Some(cb) if user == shared.cfg.username.as_bytes() => shared
                                        .tokens
                                        .iter()
                                        .find(|t| ht_initiator(t, cb) == proof)
                                        .cloned(),
                                    _ => None,
                                };
                                if let Some(c) = shared.cfg.refuse_tokens_with.clone() {
                                    out!(format!(
                                        "<failure xmlns='{NS_SASL2}'><{c} xmlns='{NS_SASL}'/></failure>"
                                    ));
                                    continue;
                                }
                                match (matched, cb) {
                                    (Some(token), Some(cb)) => {
                                        let data = ht_responder(&token, &cb);
                                        let mut req = req.clone();
                                        if shared.cfg.rotate_tokens && shared.cfg.rotate_keeps_current {
                                            // finish_sasl2 issues the next one under this name.
                                            let next = format!("fast-token-{}", shared.next_token);
                                            let current = match shared.fast_pair.take() {
                                                // The next token used: the current one is retired.
                                                Some((cur, nxt)) if nxt == token => {
                                                    shared.tokens.retain(|t| *t != cur);
                                                    token.clone()
                                                }
                                                // The current one again: the next one issued before
                                                // is replaced by this login's.
                                                Some((cur, nxt)) => {
                                                    shared.tokens.retain(|t| *t != nxt);
                                                    cur
                                                }
                                                None => token.clone(),
                                            };
                                            shared.fast_pair = Some((current, next));
                                            req.request_token.get_or_insert(mechanism.clone());
                                        } else if shared.cfg.rotate_tokens {
                                            shared.tokens.retain(|t| *t != token);
                                            req.request_token.get_or_insert(mechanism.clone());
                                        }
                                        let (xml, feats, next) = finish_sasl2(
                                            shared, &req, &data, framing, &mut sid, &mut sm, &mut sm_on, events,
                                        );
                                        out!(xml);
                                        if let Some(f) = feats {
                                            out!(f);
                                        }
                                        phase = next;
                                    }
                                    _ => {
                                        out!(format!(
                                            "<failure xmlns='{NS_SASL2}'><not-authorized xmlns='{NS_SASL}'/></failure>"
                                        ));
                                    }
                                }
                                continue;
                            }
                            out!(format!(
                                "<failure xmlns='{NS_SASL2}'><invalid-mechanism xmlns='{NS_SASL}'/></failure>"
                            ));
                        }
                        // RFC 7628 §3.2.3: the client's ^A, and the failure
                        // the challenge announced.
                        Phase::OAuthError if el.is("response", NS_SASL2) => {
                            out!(format!(
                                "<failure xmlns='{NS_SASL2}'><not-authorized xmlns='{NS_SASL}'/></failure>"
                            ));
                            phase = Phase::PreAuth;
                        }
                        Phase::OAuthError if el.is("response", NS_SASL) => {
                            out!(format!("<failure xmlns='{NS_SASL}'><not-authorized/></failure>"));
                            phase = Phase::PreAuth;
                        }
                        Phase::Sasl2ScramFinal if el.is("response", NS_SASL2) => {
                            let final_msg = BASE64_STANDARD.decode(el.text().trim()).unwrap_or_default();
                            let ok = scram.as_mut().and_then(|s| s.final_(&final_msg));
                            let req = sasl2_req.take().unwrap_or_default();
                            match ok {
                                Some(v) if !req.upgrades.is_empty() => {
                                    // XEP-0480: the proof now, the task next.
                                    out!(format!(
                                        "<continue xmlns='{NS_SASL2}'><additional-data>{}</additional-data>\
                                         <tasks><task>{}</task></tasks></continue>",
                                        BASE64_STANDARD.encode(&v),
                                        req.upgrades[0]
                                    ));
                                    task_proof = v;
                                    sasl2_req = Some(req);
                                    phase = Phase::Sasl2Task;
                                }
                                Some(v) => {
                                    let (xml, feats, next) = finish_sasl2(
                                        shared, &req, &v, framing, &mut sid, &mut sm, &mut sm_on, events,
                                    );
                                    out!(xml);
                                    if let Some(f) = feats {
                                        out!(f);
                                    }
                                    phase = next;
                                }
                                None => {
                                    out!(format!(
                                        "<failure xmlns='{NS_SASL2}'><not-authorized xmlns='{NS_SASL}'/></failure>"
                                    ));
                                    phase = Phase::PreAuth;
                                }
                            }
                        }
                        Phase::Sasl2Task if el.is("next", NS_SASL2) => {
                            out!(format!(
                                "<task-data xmlns='{NS_SASL2}'><salt xmlns='{NS_SCRAM_UPGRADE}' iterations='4096'>{}</salt></task-data>",
                                BASE64_STANDARD.encode(UPGRADE_SALT)
                            ));
                        }
                        Phase::Sasl2Task if el.is("task-data", NS_SASL2) => {
                            let req = sasl2_req.take().unwrap_or_default();
                            let task = req.upgrades.first().cloned().unwrap_or_default();
                            let got = el
                                .get_child("hash", NS_SCRAM_UPGRADE)
                                .and_then(|h| BASE64_STANDARD.decode(h.text().trim()).ok());
                            let password = Password::Plain(shared.cfg.password.clone());
                            let want = if task == "UPGR-SCRAM-SHA-1" {
                                sasl::common::scram::Sha1::derive(&password, UPGRADE_SALT, 4096).ok()
                            } else {
                                Sha256::derive(&password, UPGRADE_SALT, 4096).ok()
                            };
                            let ok = got.is_some() && got == want;
                            let _ = events.send(PeerEvent::Upgraded { task, ok });
                            if ok {
                                let proof = std::mem::take(&mut task_proof);
                                let (xml, feats, next) = finish_sasl2(
                                    shared, &req, &proof, framing, &mut sid, &mut sm, &mut sm_on, events,
                                );
                                out!(xml);
                                if let Some(f) = feats {
                                    out!(f);
                                }
                                phase = next;
                            } else {
                                out!(format!(
                                    "<failure xmlns='{NS_SASL2}'><malformed-request xmlns='{NS_SASL}'/></failure>"
                                ));
                                phase = Phase::PreAuth;
                            }
                        }
                        Phase::ScramFinal if el.is("response", NS_SASL) => {
                            let final_msg = BASE64_STANDARD.decode(el.text().trim()).unwrap_or_default();
                            let ok = scram.as_mut().and_then(|s| s.final_(&final_msg));
                            match ok {
                                Some(v) => {
                                    out!(format!(
                                        "<success xmlns='{NS_SASL}'>{}</success>",
                                        BASE64_STANDARD.encode(v)
                                    ));
                                    let _ = events.send(PeerEvent::Authenticated);
                                    reader.reset();
                                    phase = Phase::AuthDone;
                                    break; // the reader is fresh; wait for bytes
                                }
                                None => {
                                    out!(format!("<failure xmlns='{NS_SASL}'><not-authorized/></failure>"));
                                    phase = Phase::PreAuth;
                                }
                            }
                        }
                        Phase::PostAuth if el.is("resume", NS_SM) && shared.cfg.hang_resume => {
                            let _ = events.send(PeerEvent::ResumeHung);
                        }
                        Phase::PostAuth if el.is("resume", NS_SM) => {
                            let previd = el.attr("previd").unwrap_or("");
                            match shared.sessions.remove(previd) {
                                Some(prev) if shared.cfg.refuse_resume => {
                                    out!(format!(
                                        "<failed xmlns='{NS_SM}' h='{}'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>",
                                        prev.handled
                                    ));
                                }
                                Some(prev) => {
                                    sm = prev;
                                    sm_on = true;
                                    sid = Some(previd.to_owned());
                                    out!(format!(
                                        "<resumed xmlns='{NS_SM}' previd='{previd}' h='{}'/>",
                                        sm.handled.wrapping_add(shared.cfg.resume_h_extra)
                                    ));
                                    phase = Phase::Active;
                                    let _ = events.send(PeerEvent::Ready { resumed: true });
                                }
                                None => {
                                    out!(format!(
                                        "<failed xmlns='{NS_SM}'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>"
                                    ));
                                }
                            }
                        }
                        Phase::PostAuth if el.name() == "iq" => {
                            let resource = el
                                .get_child("bind", NS_BIND)
                                .and_then(|b| b.get_child("resource", NS_BIND))
                                .map(|r| r.text())
                                .filter(|r| !r.is_empty())
                                .unwrap_or_else(|| "peer-res".into());
                            let id = el.attr("id").unwrap_or("bind");
                            let bare = shared
                                .cfg
                                .bind_as
                                .clone()
                                .unwrap_or_else(|| format!("{}@{}", shared.cfg.username, shared.cfg.domain));
                            // Namespaced for the same reason the client's bind
                            // is: in RFC 7395 the frame is the whole document.
                            let ns = if framing == Framing::Framed {
                                " xmlns='jabber:client'"
                            } else {
                                ""
                            };
                            if let Some(cond) = &shared.cfg.refuse_bind {
                                out!(format!(
                                    "<iq{ns} type='error' id='{id}'><bind xmlns='{NS_BIND}'><resource>{resource}</resource></bind>\
                                     <error type='cancel'><{cond} xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
                                ));
                                continue;
                            }
                            out!(format!(
                                "<iq{ns} type='result' id='{id}'><bind xmlns='{NS_BIND}'><jid>{bare}/{resource}</jid></bind></iq>"
                            ));
                            phase = Phase::Bound;
                            if !shared.cfg.offer_sm {
                                phase = Phase::Active;
                                let _ = events.send(PeerEvent::Ready { resumed: false });
                            }
                        }
                        Phase::Bound if el.is("enable", NS_SM) => {
                            if shared.cfg.refuse_enable {
                                out!(format!("<failed xmlns='{NS_SM}'/>"));
                            } else {
                                let id = format!("sid-{}", shared.next_sid);
                                shared.next_sid += 1;
                                out!(format!("<enabled xmlns='{NS_SM}' id='{id}' resume='true'/>"));
                                sid = Some(id);
                                sm = SmSession::default();
                                sm_on = true;
                            }
                            phase = Phase::Active;
                            let _ = events.send(PeerEvent::Ready { resumed: false });
                        }
                        Phase::Active | Phase::Bound if el.is("r", NS_SM) => {
                            if shared.cfg.answer_r {
                                out!(format!("<a xmlns='{NS_SM}' h='{}'/>", sm.handled));
                            }
                            let _ = events.send(PeerEvent::AckRequested(sm.handled));
                        }
                        Phase::Active | Phase::Bound if el.is("a", NS_SM) => {
                            let h = el.attr("h").and_then(|v| v.parse().ok()).unwrap_or(0);
                            let _ = events.send(PeerEvent::Ack(h));
                        }
                        Phase::Active | Phase::Bound | Phase::PreAuth => {
                            if matches!(el.name(), "message" | "presence" | "iq") {
                                sm.handled = sm.handled.wrapping_add(1);
                            }
                            let _ = events.send(PeerEvent::Stanza(el));
                        }
                        _ => {}
                    }
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// The peer's socket: plain TCP, TLS over it, or a WebSocket over either.
//
// Split in two because tungstenite's `WebSocket<S>` needs one concrete `S`:
// `ByteSock` is that `S`, so `wss://` is a WebSocket over the TLS variant and
// `ws://` a WebSocket over the plain one, with no second code path.

enum ByteSock {
    Plain(TcpStream),
    Tls(Box<rustls::StreamOwned<rustls::ServerConnection, TcpStream>>),
}

impl ByteSock {
    fn tcp(&self) -> &TcpStream {
        match self {
            Self::Plain(s) => s,
            Self::Tls(s) => s.get_ref(),
        }
    }
}

impl Read for ByteSock {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        match self {
            Self::Plain(s) => s.read(buf),
            Self::Tls(s) => s.read(buf),
        }
    }
}

impl Write for ByteSock {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        match self {
            Self::Plain(s) => s.write(buf),
            Self::Tls(s) => s.write(buf),
        }
    }
    fn flush(&mut self) -> std::io::Result<()> {
        match self {
            Self::Plain(s) => s.flush(),
            Self::Tls(s) => s.flush(),
        }
    }
}

enum PeerSock {
    Bytes(ByteSock),
    Ws(Box<tungstenite::WebSocket<ByteSock>>),
    /// Held for the instant a STARTTLS upgrade swaps the socket out.
    Swapping,
}

/// What one read of the peer's socket produced. Zero bytes is not a
/// variant: the end of the stream is an error (`UnexpectedEof`), so a
/// WebSocket control frame -- which appends nothing -- can be reported as
/// data without the loop mistaking it for the client hanging up. That is
/// the same mistake the client's transport used to make with a server's
/// Ping, and this peer is where it is now caught.
enum Got {
    /// Bytes appended to the buffer, or a control frame that appended none.
    Data,
    /// The client's Pong, with the payload it echoed.
    Pong(Vec<u8>),
}

fn server_config(id: &PeerIdentity, tls12_only: bool) -> Arc<rustls::ServerConfig> {
    let cert = rustls::pki_types::CertificateDer::from(id.cert_der.clone());
    let key = rustls::pki_types::PrivateKeyDer::try_from(id.key_der.clone())
        .expect("peer private key");
    let builder = if tls12_only {
        rustls::ServerConfig::builder_with_protocol_versions(&[&rustls::version::TLS12])
    } else {
        rustls::ServerConfig::builder()
    };
    Arc::new(
        builder
            .with_no_client_auth()
            .with_single_cert(vec![cert], key)
            .expect("peer certificate"),
    )
}

/// Drive a rustls handshake to completion on a blocking socket.
///
/// `ServerConnection` is sans-io, and `StreamOwned` only handshakes lazily on
/// the first read or write. The peer's socket has a short read timeout so the
/// command queue keeps being served, and a timeout in the middle of a handshake
/// is not a failure -- so complete it here, retrying on WouldBlock, rather than
/// letting the first stanza read see a half-finished one.
fn handshake(conn: &mut rustls::ServerConnection, tcp: &mut TcpStream) -> std::io::Result<()> {
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    while conn.is_handshaking() {
        if std::time::Instant::now() > deadline {
            return Err(std::io::Error::new(
                std::io::ErrorKind::TimedOut,
                "tls handshake stalled",
            ));
        }
        if conn.wants_write() {
            conn.write_tls(tcp)?;
            continue;
        }
        match conn.read_tls(tcp) {
            Ok(0) => {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::UnexpectedEof,
                    "client went away during the tls handshake",
                ));
            }
            Ok(_) => {
                conn.process_new_packets()
                    .map_err(|e| std::io::Error::other(e.to_string()))?;
            }
            Err(e)
                if matches!(
                    e.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) => {}
            Err(e) => return Err(e),
        }
    }
    while conn.wants_write() {
        conn.write_tls(tcp)?;
    }
    Ok(())
}

fn wrap_server_tls(tcp: TcpStream, id: &PeerIdentity, tls12_only: bool) -> std::io::Result<ByteSock> {
    let mut conn = rustls::ServerConnection::new(server_config(id, tls12_only))
        .map_err(|e| std::io::Error::other(e.to_string()))?;
    let mut tcp = tcp;
    handshake(&mut conn, &mut tcp)?;
    Ok(ByteSock::Tls(Box::new(rustls::StreamOwned::new(conn, tcp))))
}

impl PeerSock {
    fn tcp(&self) -> Option<&TcpStream> {
        match self {
            Self::Bytes(b) => Some(b.tcp()),
            Self::Ws(ws) => Some(ws.get_ref().tcp()),
            Self::Swapping => None,
        }
    }

    fn set_read_timeout(&self, dur: Option<Duration>) {
        if let Some(tcp) = self.tcp() {
            let _ = tcp.set_read_timeout(dur);
        }
    }

    /// The TLS connection under this socket, if it is one.
    fn tls(&self) -> Option<&rustls::ServerConnection> {
        let bytes = match self {
            Self::Bytes(b) => b,
            Self::Ws(ws) => ws.get_ref(),
            Self::Swapping => return None,
        };
        match bytes {
            ByteSock::Tls(s) => Some(&s.conn),
            ByteSock::Plain(_) => None,
        }
    }

    /// The channel-binding data this connection has for an `HT-SHA-256-*`
    /// mechanism: nothing for `-NONE`, RFC 9266's exporter for `-EXPR`, the
    /// certificate's hash for `-ENDP` (RFC 5929 §4; SHA-256, which is what
    /// the test certificates are signed with). `None` when the connection
    /// cannot bind that way -- a client asking for `-EXPR` over plain TCP is
    /// refused, not humoured with an empty binding.
    fn ht_binding(&self, mechanism: &str, cfg: &PeerConfig) -> Option<Vec<u8>> {
        match mechanism {
            "HT-SHA-256-NONE" => Some(Vec::new()),
            "HT-SHA-256-EXPR" => {
                let mut out = [0u8; 32];
                self.tls()?
                    .export_keying_material(&mut out, b"EXPORTER-Channel-Binding", None)
                    .ok()?;
                Some(out.to_vec())
            }
            "HT-SHA-256-ENDP" => {
                self.tls()?;
                Some(Sha256::hash(&cfg.tls.as_ref()?.cert_der))
            }
            _ => None,
        }
    }

    fn shutdown(&self) {
        if let Some(tcp) = self.tcp() {
            let _ = tcp.shutdown(std::net::Shutdown::Both);
        }
    }

    /// Read whatever is there. For a WebSocket that is one frame's payload,
    /// so the caller appends rather than filling a fixed buffer. The end of
    /// the stream is `UnexpectedEof`.
    fn read(&mut self, out: &mut Vec<u8>) -> std::io::Result<Got> {
        let eof = || std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "client went away");
        match self {
            Self::Bytes(b) => {
                let mut chunk = [0u8; 8192];
                let n = b.read(&mut chunk)?;
                if n == 0 {
                    return Err(eof());
                }
                out.extend_from_slice(&chunk[..n]);
                Ok(Got::Data)
            }
            // Only the data frames are the stream. A Ping's payload, a Pong's
            // and a Close's reason are not XML and stay out of the buffer;
            // tungstenite queues the Pong that answers a Ping and writes it
            // on the next read or write.
            Self::Ws(ws) => match ws.read() {
                Ok(tungstenite::Message::Text(t)) => {
                    out.extend_from_slice(t.as_bytes());
                    Ok(Got::Data)
                }
                Ok(tungstenite::Message::Binary(b)) => {
                    out.extend_from_slice(&b);
                    Ok(Got::Data)
                }
                Ok(tungstenite::Message::Pong(p)) => Ok(Got::Pong(p.to_vec())),
                Ok(tungstenite::Message::Ping(_) | tungstenite::Message::Frame(_)) => Ok(Got::Data),
                Ok(tungstenite::Message::Close(_)) => Err(eof()),
                Err(tungstenite::Error::Io(e)) => Err(e),
                Err(tungstenite::Error::ConnectionClosed)
                | Err(tungstenite::Error::AlreadyClosed) => Err(eof()),
                Err(e) => Err(std::io::Error::other(e.to_string())),
            },
            Self::Swapping => Err(std::io::Error::other("socket mid-upgrade")),
        }
    }

    /// A WebSocket Ping. `send` flushes, so it is on the wire on return.
    fn ping(&mut self, payload: Vec<u8>) -> std::io::Result<()> {
        match self {
            Self::Ws(ws) => ws
                .send(tungstenite::Message::Ping(payload.into()))
                .map_err(|e| std::io::Error::other(e.to_string())),
            _ => {
                trace!("Ping on a peer that is not a websocket; dropped");
                Ok(())
            }
        }
    }

    /// A WebSocket Close frame with a reason. `close` flushes it; the closing
    /// handshake is not waited for, the caller hangs up right after.
    fn ws_close(&mut self, reason: &str) -> std::io::Result<()> {
        match self {
            Self::Ws(ws) => ws
                .close(Some(tungstenite::protocol::CloseFrame {
                    code: tungstenite::protocol::frame::coding::CloseCode::Normal,
                    reason: reason.to_string().into(),
                }))
                .map_err(|e| std::io::Error::other(e.to_string())),
            _ => {
                trace!("WsClose on a peer that is not a websocket; dropped");
                Ok(())
            }
        }
    }

    /// Write. A WebSocket sends one text frame, which RFC 7395 requires to be
    /// exactly one element -- so every caller must hand over one element, which
    /// is why the header and the features below go out separately.
    fn write_all(&mut self, bytes: &[u8]) -> std::io::Result<()> {
        match self {
            Self::Bytes(b) => b.write_all(bytes),
            Self::Ws(ws) => {
                let text = String::from_utf8_lossy(bytes).into_owned();
                ws.send(tungstenite::Message::Text(text.into()))
                    .map_err(|e| std::io::Error::other(e.to_string()))?;
                Ok(())
            }
            Self::Swapping => Err(std::io::Error::other("socket mid-upgrade")),
        }
    }

    /// STARTTLS: swap the plain socket for a TLS one, in place.
    fn upgrade_tls(&mut self, id: &PeerIdentity, tls12_only: bool) -> std::io::Result<()> {
        let taken = core::mem::replace(self, Self::Swapping);
        let PeerSock::Bytes(ByteSock::Plain(tcp)) = taken else {
            *self = taken;
            return Err(std::io::Error::other("not a plain socket"));
        };
        *self = PeerSock::Bytes(wrap_server_tls(tcp, id, tls12_only)?);
        Ok(())
    }
}

/// The SASL2 offer, in the shape ejabberd 26 sends: the mechanism list, then
/// inline Bind 2 (naming what it will do inside the bind), inline resume when
/// SM is on, and FAST's mechanisms under `<fast/>` rather than in the list.
fn sasl2_feature(cfg: &PeerConfig, plus: bool) -> String {
    let mut inline = format!(
        "<bind xmlns='{NS_BIND2}'><inline><feature var='{NS_CARBONS}'/>{}{}</inline></bind>",
        if cfg.offer_sm { format!("<feature var='{NS_SM}'/>") } else { String::new() },
        if cfg.offer_csi_inline { format!("<feature var='{NS_CSI}'/>") } else { String::new() }
    );
    if cfg.offer_sm {
        inline.push_str(&format!("<sm xmlns='{NS_SM}'/>"));
    }
    let upgrades: String = cfg
        .offer_upgrades
        .iter()
        .map(|u| format!("<upgrade xmlns='{NS_SASL_UPGRADE}'>{u}</upgrade>"))
        .collect();
    if cfg.offer_fast {
        inline.push_str(&format!(
            "<fast xmlns='{NS_FAST}'><mechanism>HT-SHA-256-NONE</mechanism>\
             <mechanism>HT-SHA-256-EXPR</mechanism><mechanism>HT-SHA-256-ENDP</mechanism></fast>"
        ));
    }
    format!(
        "<authentication xmlns='{NS_SASL2}'>{}{}{upgrades}\
         <inline>{inline}</inline></authentication>",
        password_mechanisms(cfg, plus),
        oauth_mechanisms(cfg)
    )
}

/// The password `<mechanism/>`s: [`PeerConfig::password_mechanisms`] as
/// listed, or `-PLUS` (where there is a channel to bind) and SCRAM-SHA-256.
fn password_mechanisms(cfg: &PeerConfig, plus: bool) -> String {
    match &cfg.password_mechanisms {
        Some(listed) => listed.iter().map(|m| format!("<mechanism>{m}</mechanism>")).collect(),
        None => format!("{}<mechanism>SCRAM-SHA-256</mechanism>", scram_plus_mechanism(plus)),
    }
}

/// The `<mechanism/>`s for [`PeerConfig::offer_oauth`].
fn oauth_mechanisms(cfg: &PeerConfig) -> String {
    cfg.offer_oauth.iter().map(|m| format!("<mechanism>{m}</mechanism>")).collect()
}

/// What the peer makes of an OAuth initial response.
enum OAuthVerdict {
    /// A token it accepts.
    Ok,
    /// RFC 7628's error challenge, base64, for an `OAUTHBEARER` token it
    /// does not know.
    Challenge(String),
    /// An `X-OAUTH2` token it does not know, or a malformed message.
    Refused,
}

/// Read an OAuth initial response the way Prosody (`OAUTHBEARER`:
/// `n,a=<authzid>,^Aauth=Bearer <token>^A^A`) and ejabberd (`X-OAUTH2`:
/// `NUL user NUL token`) do, and judge the token.
fn check_oauth(cfg: &PeerConfig, mechanism: &str, initial: &[u8], events: &Sender<PeerEvent>) -> OAuthVerdict {
    let text = String::from_utf8_lossy(initial);
    let (token, authzid) = if mechanism == "OAUTHBEARER" {
        let Some(rest) = text.strip_suffix("\x01\x01") else { return OAuthVerdict::Refused };
        let Some((gs2, kv)) = rest.split_once('\x01') else { return OAuthVerdict::Refused };
        let authzid = gs2.strip_prefix("n,a=").and_then(|a| a.strip_suffix(',')).map(str::to_owned);
        let Some(auth) = kv.split('\x01').find_map(|p| p.strip_prefix("auth=")) else {
            return OAuthVerdict::Refused;
        };
        (auth.strip_prefix("Bearer ").unwrap_or_default().to_owned(), authzid)
    } else {
        let mut parts = text.split('\0').skip(1);
        let user = parts.next().unwrap_or_default().to_owned();
        let token = parts.next().unwrap_or_default().to_owned();
        if user != cfg.username {
            return OAuthVerdict::Refused;
        }
        (token, Some(user))
    };
    let _ = events.send(PeerEvent::OAuth { mechanism: mechanism.to_owned(), token: token.clone(), authzid });
    if !token.is_empty() && cfg.oauth_tokens.contains(&token) {
        return OAuthVerdict::Ok;
    }
    if mechanism == "OAUTHBEARER" {
        let json = format!(r#"{{"status":"invalid_token","openid-configuration":"{OAUTH_DISCOVERY_URL}"}}"#);
        return OAuthVerdict::Challenge(BASE64_STANDARD.encode(json));
    }
    OAuthVerdict::Refused
}

/// The `<mechanism>SCRAM-SHA-256-PLUS</mechanism>` a TLS socket offers first,
/// nothing on a plain one.
fn scram_plus_mechanism(plus: bool) -> &'static str {
    if plus {
        "<mechanism>SCRAM-SHA-256-PLUS</mechanism>"
    } else {
        ""
    }
}

/// What a SCRAM mechanism name binds to on this socket: `Some(None)` for
/// plain `SCRAM-SHA-256`, `Some(Some(bindings))` for `-PLUS` on a TLS
/// socket -- the exporter and the certificate's hash, the client's gs2
/// header choosing between them -- and `None` for anything the peer does
/// not offer: `-PLUS` on plain TCP included, since it was never in the
/// features there.
#[allow(clippy::option_option)]
fn scram_binding(mechanism: &str, sock: &PeerSock, cfg: &PeerConfig) -> Option<Option<ScramBindings>> {
    match mechanism {
        "SCRAM-SHA-256" => Some(None),
        "SCRAM-SHA-256-PLUS" => {
            sock.tls()?;
            Some(Some(ScramBindings {
                exporter: sock.ht_binding("HT-SHA-256-EXPR", cfg),
                end_point: sock.ht_binding("HT-SHA-256-ENDP", cfg),
            }))
        }
        _ => None,
    }
}

/// The SASL2 `<success/>` for an authenticated client, the features to send
/// after it if any, and the phase after it: resumed or bound means stanzas
/// flow at once; neither means the post-authentication features follow on
/// the same stream, without a restart, and the RFC 6120 bind takes over.
#[allow(clippy::too_many_arguments)]
fn finish_sasl2(
    shared: &mut Shared,
    req: &Sasl2Req,
    additional_data: &[u8],
    framing: Framing,
    sid: &mut Option<String>,
    sm: &mut SmSession,
    sm_on: &mut bool,
    events: &Sender<PeerEvent>,
) -> (String, Option<String>, Phase) {
    let _ = events.send(PeerEvent::Authenticated);
    let cfg = &shared.cfg;
    let bare = cfg
        .bind_as
        .clone()
        .unwrap_or_else(|| format!("{}@{}", cfg.username, cfg.domain));
    let mut body = format!(
        "<additional-data>{}</additional-data>",
        BASE64_STANDARD.encode(additional_data)
    );
    let mut inner = String::new();
    let mut phase = Phase::PostAuth;

    // Resume first, bind only if that fails (XEP-0386 §3.3).
    let mut resumed = false;
    if let Some((previd, _h)) = &req.resume {
        match shared.sessions.remove(previd) {
            Some(prev) if !cfg.refuse_resume => {
                *sm = prev;
                *sm_on = true;
                *sid = Some(previd.clone());
                inner.push_str(&format!(
                    "<resumed xmlns='{NS_SM}' previd='{previd}' h='{}'/>",
                    sm.handled.wrapping_add(cfg.resume_h_extra)
                ));
                resumed = true;
                phase = Phase::Active;
            }
            Some(prev) => inner.push_str(&format!(
                "<failed xmlns='{NS_SM}' h='{}'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>",
                prev.handled
            )),
            None => inner.push_str(&format!(
                "<failed xmlns='{NS_SM}'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></failed>"
            )),
        }
    }
    let authz = if resumed {
        format!("{bare}/{}", "peer-res")
    } else if req.bind {
        let resource = "peer-res";
        let mut bound = String::new();
        if req.sm_inline && cfg.offer_sm {
            if cfg.refuse_enable {
                bound.push_str(&format!("<failed xmlns='{NS_SM}'/>"));
            } else {
                let id = format!("sid-{}", shared.next_sid);
                shared.next_sid += 1;
                bound.push_str(&format!("<enabled xmlns='{NS_SM}' id='{id}' resume='true'/>"));
                *sid = Some(id);
                *sm = SmSession::default();
                *sm_on = true;
            }
        }
        inner.push_str(&format!("<bound xmlns='{NS_BIND2}'>{bound}</bound>"));
        phase = Phase::Active;
        format!("{bare}/{resource}")
    } else {
        bare.clone()
    };
    body.push_str(&format!("<authorization-identifier>{authz}</authorization-identifier>"));
    body.push_str(&inner);

    if let Some(mech) = &req.request_token {
        if shared.cfg.offer_fast && mech.starts_with("HT-SHA-256-") {
            let token = format!("fast-token-{}", shared.next_token);
            shared.next_token += 1;
            shared.tokens.push(token.clone());
            let _ = events.send(PeerEvent::TokenIssued(token.clone()));
            body.push_str(&format!(
                "<token xmlns='{NS_FAST}' token='{token}' expiry='2036-01-01T00:00:00Z'/>"
            ));
        }
    }

    let xml = format!("<success xmlns='{NS_SASL2}'>{body}</success>");
    let feats = if phase == Phase::Active {
        let _ = events.send(PeerEvent::Ready { resumed });
        if shared.cfg.features_after_bound {
            // Prosody's shape: the bound session's features right behind
            // the `<success/>`, without `<bind/>` or `<sm/>`.
            let extra: String = shared.cfg.extra_post_auth_features.concat();
            Some(features(framing, &format!("<ver xmlns='urn:xmpp:features:rosterver'/>{extra}")))
        } else {
            None
        }
    } else {
        // Authenticated and not bound: the features follow, no restart. A
        // write of their own, since over RFC 7395 they are a frame of their own.
        let sm_feat = if shared.cfg.offer_sm { format!("<sm xmlns='{NS_SM}'/>") } else { String::new() };
        let extra: String = shared.cfg.extra_post_auth_features.concat();
        Some(features(framing, &format!("<bind xmlns='{NS_BIND}'/>{sm_feat}{extra}")))
    };
    (xml, feats, phase)
}

fn starts_stanza(xml: &str) -> bool {
    let t = xml.trim_start();
    t.starts_with("<message") || t.starts_with("<presence") || t.starts_with("<iq")
}

// ---------------------------------------------------------------------------
// SCRAM-SHA-256 and SCRAM-SHA-256-PLUS, the server side (RFC 5802 / RFC 7677
// / RFC 9266), enough to verify one client for real. The `sasl` crate's own
// server mechanism insists on the `y` gs2 flag, which our client (correctly)
// does not send when it has no channel binding, so the verification is
// spelled out here instead. For `-PLUS` the peer holds its own side's
// `tls-exporter` value and its certificate's hash, and the client's `c=`
// must be the gs2 header followed by exactly the one that header names,
// which is what makes a binding a binding: a client whose exporter or
// certificate differs (one talking through something that terminated its
// TLS) is refused even with the right password.

/// What this connection can bind `-PLUS` to, as the peer computes it.
struct ScramBindings {
    /// RFC 9266's exporter, when the socket can export.
    exporter: Option<Vec<u8>>,
    /// RFC 5929's `tls-server-end-point`: the certificate's hash.
    end_point: Option<Vec<u8>>,
}

struct ScramServer {
    username: String,
    password: String,
    salt: Vec<u8>,
    iterations: u32,
    /// What this connection binds to under `-PLUS`; `None` for the plain
    /// mechanism, where the client must not claim a binding.
    bindings: Option<ScramBindings>,
    /// The gs2 header the client opened with, which `c=` must repeat.
    gs2_header: String,
    /// The binding data the client's gs2 header chose, which `c=` must
    /// carry after the header; empty under the plain mechanism.
    cb_data: Vec<u8>,
    client_first_bare: Vec<u8>,
    server_first: Vec<u8>,
    nonce: String,
}

impl ScramServer {
    fn new(username: &str, password: &str, bindings: Option<ScramBindings>) -> Self {
        Self {
            username: username.into(),
            password: password.into(),
            salt: b"fixed-salt-for-tests".to_vec(),
            iterations: 4096,
            bindings,
            gs2_header: String::new(),
            cb_data: Vec::new(),
            client_first_bare: Vec::new(),
            server_first: Vec::new(),
            nonce: String::new(),
        }
    }

    /// The channel-binding type the client's gs2 header named, once
    /// `first` took it; `None` under the plain mechanism.
    fn binding_type(&self) -> Option<String> {
        self.gs2_header
            .strip_prefix("p=")
            .and_then(|rest| rest.strip_suffix(",,"))
            .map(str::to_owned)
    }

    /// Consume client-first, produce server-first. `None` refuses.
    fn first(&mut self, msg: &[u8]) -> Option<Vec<u8>> {
        let text = core::str::from_utf8(msg).ok()?;
        // gs2 header: "p=tls-exporter,," or "p=tls-server-end-point,,"
        // under `-PLUS`, naming a binding this connection has; "n,," or
        // "y,," (no channel binding either way) under the plain mechanism.
        // A mismatch either way is refused: a `-PLUS` client that does not
        // bind, or binds to what this connection cannot, or a plain one
        // that claims to.
        let (gs2, bare) = split_gs2(text)?;
        self.cb_data = match (&self.bindings, gs2) {
            (None, g) if g.starts_with("n,") || g.starts_with("y,") => Vec::new(),
            (Some(b), "p=tls-exporter,,") => b.exporter.clone()?,
            (Some(b), "p=tls-server-end-point,,") => b.end_point.clone()?,
            _ => return None,
        };
        self.gs2_header = gs2.to_owned();
        let mut user = None;
        let mut cnonce = None;
        for part in bare.split(',') {
            if let Some(v) = part.strip_prefix("n=") {
                user = Some(v);
            } else if let Some(v) = part.strip_prefix("r=") {
                cnonce = Some(v);
            }
        }
        let user = user?;
        if user != self.username {
            return None;
        }
        let cnonce = cnonce?;
        self.nonce = format!("{cnonce}peer-nonce-0123456789");
        self.client_first_bare = bare.as_bytes().to_vec();
        let sf = format!(
            "r={},s={},i={}",
            self.nonce,
            BASE64_STANDARD.encode(&self.salt),
            self.iterations
        );
        self.server_first = sf.clone().into_bytes();
        Some(sf.into_bytes())
    }

    /// Consume client-final, produce server-final. `None` refuses.
    fn final_(&mut self, msg: &[u8]) -> Option<Vec<u8>> {
        let text = core::str::from_utf8(msg).ok()?;
        let (without_proof, proof) = text.rsplit_once(",p=")?;
        let mut nonce_ok = false;
        let mut binding_ok = false;
        // `c=` is base64(gs2-header || cb-data): the binding this side
        // computed for the header's type under `-PLUS`, nothing under the
        // plain mechanism.
        let mut expected_c = self.gs2_header.clone().into_bytes();
        expected_c.extend_from_slice(&self.cb_data);
        let expected_c = BASE64_STANDARD.encode(expected_c);
        for part in without_proof.split(',') {
            if let Some(v) = part.strip_prefix("r=") {
                nonce_ok = v == self.nonce;
            } else if let Some(v) = part.strip_prefix("c=") {
                binding_ok = v == expected_c;
            }
        }
        if !nonce_ok || !binding_ok {
            return None;
        }
        let proof = BASE64_STANDARD.decode(proof).ok()?;

        let salted = Sha256::derive(&Password::Plain(self.password.clone()), &self.salt, self.iterations).ok()?;
        let client_key = Sha256::hmac(b"Client Key", &salted).ok()?;
        let stored_key = Sha256::hash(&client_key);
        let mut auth_message = self.client_first_bare.clone();
        auth_message.push(b',');
        auth_message.extend_from_slice(&self.server_first);
        auth_message.push(b',');
        auth_message.extend_from_slice(without_proof.as_bytes());
        let client_sig = Sha256::hmac(&auth_message, &stored_key).ok()?;
        let expected: Vec<u8> = client_key.iter().zip(client_sig.iter()).map(|(a, b)| a ^ b).collect();
        if expected != proof {
            return None;
        }
        let server_key = Sha256::hmac(b"Server Key", &salted).ok()?;
        let server_sig = Sha256::hmac(&auth_message, &server_key).ok()?;
        Some(format!("v={}", BASE64_STANDARD.encode(server_sig)).into_bytes())
    }
}

/// Split "gs2-header,bare": the header ends at the second comma.
fn split_gs2(s: &str) -> Option<(&str, &str)> {
    let mut commas = 0;
    for (i, c) in s.char_indices() {
        if c == ',' {
            commas += 1;
            if commas == 2 {
                return Some((&s[..=i], &s[i + 1..]));
            }
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn identity() -> PeerIdentity {
        let params = rcgen::CertificateParams::new(vec!["localhost".to_string()]).unwrap();
        let key = rcgen::KeyPair::generate().unwrap();
        let cert = params.self_signed(&key).unwrap();
        PeerIdentity { cert_der: cert.der().to_vec(), key_der: key.serialize_der() }
    }

    /// The instant of a STARTTLS swap: no socket under it to bound, shut,
    /// read, write, bind a channel to or upgrade again -- each says so, or
    /// is a no-op, and a refused upgrade leaves it as it was.
    #[test]
    fn mid_upgrade_the_peer_socket_has_nothing_under_it() {
        let mut s = PeerSock::Swapping;
        assert!(s.tcp().is_none() && s.tls().is_none());
        s.set_read_timeout(Some(Duration::from_millis(1)));
        s.shutdown();
        assert!(s.ht_binding("HT-SHA-256-EXPR", &PeerConfig::default()).is_none());
        assert_eq!(s.read(&mut Vec::new()).err().unwrap().to_string(), "socket mid-upgrade");
        assert_eq!(s.write_all(b"<x/>").unwrap_err().to_string(), "socket mid-upgrade");
        assert_eq!(s.upgrade_tls(&identity(), false).unwrap_err().to_string(), "not a plain socket");
        assert!(matches!(s, PeerSock::Swapping));
    }

    /// Once the client's Close has been read, every later read is the end
    /// of the stream: the closing handshake's own end, then a socket
    /// tungstenite already calls closed.
    #[test]
    fn every_read_after_the_clients_close_is_the_end() {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("ws://127.0.0.1:{}/", l.local_addr().unwrap().port());
        let client = thread::spawn(move || {
            let (mut ws, _) = tungstenite::connect(url).unwrap();
            ws.close(None).unwrap();
            while ws.read().is_ok() {}
        });
        let (tcp, _) = l.accept().unwrap();
        let mut s = PeerSock::Ws(Box::new(tungstenite::accept(ByteSock::Plain(tcp)).unwrap()));
        for _ in 0..3 {
            let e = s.read(&mut Vec::new()).err().unwrap();
            assert_eq!(e.kind(), std::io::ErrorKind::UnexpectedEof, "{e}");
        }
        drop(s);
        client.join().unwrap();
    }

    /// What the peer makes of OAuth initial responses that are not what
    /// Prosody or ejabberd would accept: an OAUTHBEARER message without
    /// its terminator, without a key-value part or without `auth=`, an
    /// X-OAUTH2 one for another user, and an X-OAUTH2 token it does not
    /// know (refused, where OAUTHBEARER would answer with a challenge).
    #[test]
    fn oauth_messages_the_peer_does_not_accept_are_refused() {
        let cfg = PeerConfig { oauth_tokens: vec!["good".into()], ..PeerConfig::default() };
        let (tx, rx) = mpsc::channel();
        let verdict = |mechanism: &str, initial: &[u8]| check_oauth(&cfg, mechanism, initial, &tx);
        assert!(matches!(verdict("OAUTHBEARER", b"n,,\x01auth=Bearer good\x01"), OAuthVerdict::Refused));
        assert!(matches!(verdict("OAUTHBEARER", b"n,,\x01\x01"), OAuthVerdict::Refused));
        assert!(matches!(verdict("OAUTHBEARER", b"n,,\x01host=example.test\x01\x01"), OAuthVerdict::Refused));
        assert!(matches!(verdict("X-OAUTH2", b"\0someone-else\0good"), OAuthVerdict::Refused));
        assert!(rx.try_recv().is_err(), "nothing the peer could read was reported");
        assert!(matches!(verdict("X-OAUTH2", b"\0me\0stale"), OAuthVerdict::Refused));
        assert!(matches!(rx.try_recv(), Ok(PeerEvent::OAuth { token, .. }) if token == "stale"));
        assert!(matches!(verdict("X-OAUTH2", b"\0me\0good"), OAuthVerdict::Ok));
        assert!(matches!(verdict("OAUTHBEARER", b"n,a=me,\x01auth=Bearer stale\x01\x01"), OAuthVerdict::Challenge(_)));
    }
}
