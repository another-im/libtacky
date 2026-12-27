//! Blocking transports: the one place in the stream core that touches a
//! socket, under the connection's I/O thread.
//!
//! TLS wraps a byte transport and the framing sits above it: TLS is not a
//! peer of TCP or WebSocket, which is the usual mistake. Every failure of a
//! dial carries its [`Kind`], which the connection's CLOSED code is read
//! from.

use std::io::{Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::sync::Arc;
use std::time::Duration;

use rustls::{ClientConnection, StreamOwned};

use super::error::{Error, Kind, kind_of};

/// One place to dial: what the SRV lookup yields, what a host names by
/// hand, and what XEP-0156 host-meta finds.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Candidate {
    /// TCP, upgraded in place by STARTTLS.
    StartTls {
        /// Host to dial.
        host: String,
        /// Port, conventionally 5222.
        port: u16,
    },
    /// TLS from the first byte (XEP-0368).
    DirectTls {
        /// Host to dial.
        host: String,
        /// Port, conventionally 5223.
        port: u16,
    },
    /// RFC 7395 over `wss://` (or `ws://`).
    WebSocket {
        /// Full `wss://host/xmpp-websocket` URL.
        url: String,
    },
}

impl core::fmt::Display for Candidate {
    /// How the connection's log names it: `starttls host:port`,
    /// `direct-tls host:port`, `websocket url`.
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::StartTls { host, port } => write!(f, "starttls {host}:{port}"),
            Self::DirectTls { host, port } => write!(f, "direct-tls {host}:{port}"),
            Self::WebSocket { url } => write!(f, "websocket {url}"),
        }
    }
}

/// What a transport is, for the connection's link facts.
#[derive(Debug, Clone, Default)]
pub struct LinkInfo {
    /// `tcp` (RFC 6120, STARTTLS or direct TLS) or `websocket` (RFC 7395).
    pub transport: &'static str,
    /// The host dialled: the SRV target, the host's own, or the WebSocket
    /// URL's host.
    pub host: String,
    /// The port dialled.
    pub port: u16,
    /// `TLSv1.3`, `TLSv1.2`, or "" on a plain connection.
    pub tls_version: String,
    /// The negotiated cipher suite as rustls names it
    /// (`TLS13_AES_256_GCM_SHA384`), or "".
    pub cipher: String,
}

type Tls = StreamOwned<ClientConnection, Restart<TcpStream>>;

/// What a WebSocket runs over: the socket, or TLS over it.
type WsStream = tungstenite::stream::MaybeTlsStream<Restart<TcpStream>>;

enum Inner {
    Plain(TcpStream),
    Tls(Box<Tls>),
    Ws(Box<tungstenite::WebSocket<WsStream>>),
    /// Held while STARTTLS swaps the socket out from under us.
    Swapping,
}

/// A connected transport.
pub struct Transport {
    inner: Inner,
    domain: String,
    /// The host and port dialled, for [`Transport::link`].
    peer: (String, u16),
    /// Raised by this connection's verifier when its certificate was
    /// accepted only by an exception or by a pin.
    verdicts: Verdicts,
    /// TLS came through STARTTLS, not before the first XMPP byte.
    upgraded: bool,
    /// The last read found the TLS connection ended without close_notify.
    truncated: bool,
}

impl core::fmt::Debug for Transport {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        let kind = match self.inner {
            Inner::Plain(_) => "plain",
            Inner::Tls(_) => "tls",
            Inner::Ws(_) => "websocket",
            Inner::Swapping => "swapping",
        };
        f.debug_struct("Transport").field("kind", &kind).finish()
    }
}

/// Which certificates the client will accept.
///
/// The default is the machine's own trust store and nothing else. `extra_roots`
/// adds DER-encoded certificates to it, for the case the native store cannot
/// cover: a server behind an organisation's private CA, which is ordinary in a
/// self-hosted XMPP deployment. It is additive on purpose -- there is no option
/// here that turns verification off, and none should be added, because a
/// silently unverified stream is worse than a plain one (the user is told it is
/// secure).
///
/// It is also what lets the TLS paths be *executed*: the test suite generates a
/// certificate for `localhost`, hands it to the in-process peer as its identity
/// and to the client as an extra root, and the handshake that follows is a real
/// one with real verification.
///
/// `overrides` are the one way past a refusal, and each is the user's own
/// decision about one host (see [`crate::stream::certtrust`]): the pin of an exact
/// certificate, or a time-limited exception. They are consulted only after
/// the normal verification refused, and never excuse the handshake
/// signature. A refusal they do not answer is reported to `rejected`.
#[derive(Debug, Clone, Default)]
pub struct TlsTrust {
    /// DER-encoded certificates to trust in addition to the native store.
    pub extra_roots: Vec<Vec<u8>>,
    /// Per-host pins and exceptions the user accepted.
    pub overrides: Vec<super::certtrust::CertOverride>,
    /// Where a refused certificate's report is left (shared by clones).
    pub rejected: super::certtrust::RejectionSlot,
}

impl TlsTrust {
    /// Trust the native store only.
    pub fn native() -> Self {
        Self::default()
    }

    /// Whether anything was added to the native store.
    pub fn is_native_only(&self) -> bool {
        self.extra_roots.is_empty()
    }

    /// The same roots, pins and exceptions, with a rejection slot of its
    /// own: for a connection whose refused certificate is not the account's
    /// to report.
    pub fn with_fresh_rejections(&self) -> Self {
        Self { extra_roots: self.extra_roots.clone(), overrides: self.overrides.clone(), rejected: Default::default() }
    }

    /// The trust of the XEP-0156 host-meta fetch: the same roots and pins,
    /// no exception, and a rejection slot of its own.
    ///
    /// No exception, because what the fetch answers is where the stream
    /// goes next, verified for *that* host: an exception accepts a leaf
    /// for the domain that nothing verified (the one the user was shown,
    /// possibly an attacker's), so under one whoever holds its key and
    /// answers on 443 could name a `wss://` host with a real
    /// certificate of its own, and the stream would open there with
    /// nothing saying an exception was ever involved. A pin names one key
    /// and stays. A slot of its own, because a domain whose web front
    /// serves a certificate for another name is not the XMPP server
    /// presenting it: a report of it in the account's slot would be shown
    /// as the stream's refusal, and an exception taken on it would cover
    /// every later XMPP handshake to the domain.
    pub fn for_host_meta(&self) -> Self {
        let overrides = self
            .overrides
            .iter()
            .filter(|o| o.sha256.is_some())
            .map(|o| super::certtrust::CertOverride { ignore_until: None, ignore_sha256: None, ..o.clone() })
            .collect();
        Self { extra_roots: self.extra_roots.clone(), overrides, rejected: Default::default() }
    }

    /// The native store plus every `CERTIFICATE` block in a PEM text.
    ///
    /// The shape a host has a trust anchor in: the `.crt` a self-hosted
    /// server was given, or the one a test generated for the server it just
    /// started. Decoding only -- a block that is not a certificate is caught
    /// where the roots are loaded, at connect time. A text with no block at
    /// all is refused here, because a trust anchor that silently added
    /// nothing would leave the handshake failing for a reason nothing names.
    pub fn from_pem(pem: &str) -> Result<Self, Error> {
        let extra_roots = pem_certificates(pem)?;
        if extra_roots.is_empty() {
            return Err(Error::tls("pem: no CERTIFICATE block"));
        }
        Ok(Self { extra_roots, ..Self::default() })
    }
}

/// Every CERTIFICATE block in a PEM text, as DER. Text outside the blocks is
/// ignored, which is what lets a file that carries a human-readable dump
/// beside each certificate (Android's system store does) be read as it is.
/// A block that does not close, or one that is not base64, is an error: a
/// trust anchor that silently added nothing would leave the handshake failing
/// for a reason nothing names.
fn pem_certificates(pem: &str) -> Result<Vec<Vec<u8>>, Error> {
    super::common::pem_certificates(pem).map_err(Error::tls)
}

/// The certificates in a directory of PEM files, as DER: one file per
/// certificate is how Android keeps its system store, each file the PEM
/// followed by a text dump of it. A file that is not PEM, or a subdirectory,
/// contributes nothing; a directory that is not there is empty.
pub fn roots_from_dir(dir: &std::path::Path) -> Vec<Vec<u8>> {
    let mut out = Vec::new();
    let Ok(entries) = std::fs::read_dir(dir) else {
        return out;
    };
    let mut paths: Vec<_> = entries.flatten().map(|e| e.path()).collect();
    paths.sort();
    for path in paths {
        if !path.is_file() {
            continue;
        }
        let Ok(text) = std::fs::read_to_string(&path) else {
            continue;
        };
        if let Ok(certs) = pem_certificates(&text) {
            out.extend(certs);
        }
    }
    out
}

/// Where Android keeps the system's root certificates: since Android 14 in
/// the Conscrypt APEX, which is updated apart from the system image (a
/// distrusted root goes from there first), before that under /system.
/// rustls-native-certs (through openssl-probe) knows neither, so a phone
/// would trust nothing and every connection fail with "no trusted root
/// certificates found". The APEX store is read alone when it holds any:
/// the /system copy it replaces may still carry roots it has dropped.
#[cfg(target_os = "android")]
const ANDROID_CA_APEX: &str = "/apex/com.android.conscrypt/cacerts";
#[cfg(target_os = "android")]
const ANDROID_CA_SYSTEM: &str = "/system/etc/security/cacerts";

/// Android's system roots as the platform's own TrustedCertificateStore
/// reads them: `apex` when it holds any certificate, else `system`, less
/// every certificate the user turned off in Settings (a copy of it in
/// `removed`, /data/misc/user/<user>/cacerts-removed). A `removed` that
/// cannot be read removes nothing.
#[cfg(any(test, target_os = "android"))]
fn android_roots(apex: &std::path::Path, system: &std::path::Path, removed: &std::path::Path) -> Vec<Vec<u8>> {
    let mut roots = roots_from_dir(apex);
    if roots.is_empty() {
        roots = roots_from_dir(system);
    }
    let off = roots_from_dir(removed);
    roots.retain(|r| !off.contains(r));
    roots
}

/// The rustls client configuration every TLS connection this crate makes is
/// built from: the platform's roots (Android's directories, Mozilla's with
/// `bundled-roots`) plus `trust`'s extra anchors, no client certificate,
/// verified by the normal WebPKI verifier behind `trust`'s overrides
/// ([`super::certtrust::TrustingVerifier`]).
/// Public for tacky-core's sans-io TLS object (`ffi::net::tls`, under the host's
/// HTTP for the transfers), which clones it to set ALPN: one set of roots
/// for the XMPP connection and the transfers alike.
pub fn tls_config(trust: &TlsTrust) -> Result<Arc<rustls::ClientConfig>, Error> {
    tls_config_flagged(trust, &Verdicts::default())
}

/// What a connection's verifier says beyond accepting or refusing: the
/// certificate passed only by an exception (which the stream reads to keep
/// to mechanisms bound to the channel), or by a pin. One pair per
/// connection, never shared between connections.
#[derive(Debug, Clone, Default)]
pub(crate) struct Verdicts {
    pub(crate) excepted: super::certtrust::ExceptionFlag,
    pub(crate) pinned: super::certtrust::PinnedFlag,
    /// The certificate is an XMPP client stream's: SRV-ID and XmppAddr
    /// count beside the DNS-ID (certtrust's `with_xmpp_ids`).
    pub(crate) xmpp_ids: bool,
}

/// [`tls_config`], its verifier raising `verdicts`' flags: the stream's
/// transports and the sans-io TLS client (`net::tls`), which reports them
/// in `tacky_net_tls_info_t`.
pub(crate) fn tls_config_flagged(trust: &TlsTrust, verdicts: &Verdicts) -> Result<Arc<rustls::ClientConfig>, Error> {
    let mut roots = (*platform_roots()).clone();
    for der in &trust.extra_roots {
        roots
            .add(rustls::pki_types::CertificateDer::from(der.clone()))
            .map_err(|e| Error::tls(format!("bad trust anchor: {e}")))?;
    }
    if roots.is_empty() {
        return Err(Error::tls("no trusted root certificates found"));
    }
    let roots = Arc::new(roots);
    let webpki = rustls::client::WebPkiServerVerifier::builder(roots.clone())
        .build()
        .map_err(|e| Error::tls(format!("tls verifier: {e}")))?;
    let verifier = super::certtrust::TrustingVerifier::new(webpki, trust.overrides.clone(), trust.rejected.clone())
        .with_exception_flag(verdicts.excepted.clone())
        .with_pin_flag(verdicts.pinned.clone())
        .with_xmpp_ids(verdicts.xmpp_ids)
        .with_anchors(roots);
    let mut config = rustls::ClientConfig::builder()
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(verifier))
        .with_no_client_auth();
    // RFC 9266 §4.2: the exporter over TLS 1.2 is a channel binding only
    // with the extended master secret (RFC 7627) negotiated; without it the
    // master secret, and so the exporter, can be the same on two
    // connections. rustls offers the extension always, and the default
    // config settles for a server that declines it; this one does not, so
    // a TLS 1.2 connection that exists at all has it, and
    // [`Transport::tls12_exporter`] may present an `-EXPR` token with it.
    config.require_ems = true;
    Ok(Arc::new(config))
}

/// The ALPN protocol id of XEP-0368 direct TLS.
const ALPN_XMPP_CLIENT: &[u8] = b"xmpp-client";

/// How many times this process has loaded the platform's roots: once, or
/// once per config while the load yields nothing.
#[cfg(test)]
static PLATFORM_LOADS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

/// The platform's roots, read and parsed on first use and kept for the
/// process, rather than reloaded for every XMPP dial, STARTTLS and HTTPS
/// request, which for a gallery of thumbnails re-parsed the whole system
/// bundle per picture. A
/// bundle changed while running is seen at the next start.
///
/// A load that yields nothing is not kept: it is read again for the next
/// config, so a machine whose store was empty or unreadable when the first
/// connection was made (a sandbox not yet given its certificates, a bundle
/// being installed) needs no restart once roots are there.
fn platform_roots() -> Arc<rustls::RootCertStore> {
    static ROOTS: std::sync::Mutex<Option<Arc<rustls::RootCertStore>>> = std::sync::Mutex::new(None);
    let mut kept = ROOTS.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
    if let Some(roots) = kept.as_ref() {
        return roots.clone();
    }
    #[cfg(test)]
    PLATFORM_LOADS.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
    let mut roots = rustls::RootCertStore::empty();
    let loaded = rustls_native_certs::load_native_certs();
    for cert in loaded.certs {
        let _ = roots.add(cert);
    }
    #[cfg(target_os = "android")]
    {
        // An app's Android user is its uid's hundred-thousands (AID_USER_OFFSET).
        // SAFETY: getuid(2) cannot fail and touches no memory.
        let user = unsafe { libc::getuid() } / 100_000;
        let removed = format!("/data/misc/user/{user}/cacerts-removed");
        let found = android_roots(
            std::path::Path::new(ANDROID_CA_APEX),
            std::path::Path::new(ANDROID_CA_SYSTEM),
            std::path::Path::new(&removed),
        );
        for der in found {
            let _ = roots.add(rustls::pki_types::CertificateDer::from(der));
        }
    }
    // With `bundled-roots`, Mozilla's store as well: on iOS the native
    // load above yields nothing, and a connection that trusts nothing is
    // not one.
    #[cfg(feature = "bundled-roots")]
    roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    let roots = Arc::new(roots);
    if !roots.is_empty() {
        *kept = Some(roots.clone());
    }
    roots
}

/// TLS over a socket already dialled, verified against `trust` for `domain`,
/// the handshake left to the first read or write. `direct` is XEP-0368's
/// direct TLS, which says `xmpp-client` in ALPN: such an endpoint often sits
/// behind a 443 multiplexer (sslh, nginx `ssl_preread`, the servers' own
/// ALPN routing) that would otherwise hand the stream to HTTPS. STARTTLS
/// says nothing.
fn wrap_tls(
    tcp: TcpStream,
    domain: &str,
    trust: &TlsTrust,
    direct: bool,
    verdicts: &Verdicts,
) -> Result<Box<Tls>, Error> {
    let name = super::certtrust::server_name(domain)
        .map_err(|e| Error::tls(format!("bad server name {domain:?}: {e}")))?;
    let xmpp = Verdicts { xmpp_ids: true, ..verdicts.clone() };
    let mut config = tls_config_flagged(trust, &xmpp)?;
    if direct {
        let mut c = (*config).clone();
        c.alpn_protocols = vec![ALPN_XMPP_CLIENT.to_vec()];
        config = Arc::new(c);
    }
    let conn = ClientConnection::new(config, name)
        .map_err(|e| Error::tls(format!("tls setup: {e}")))?;
    Ok(Box::new(StreamOwned::new(conn, Restart(tcp))))
}

/// How long one connect step may take: resolving a name and connecting to
/// it, all its addresses together, by default.
///
/// Without a bound, a host whose firewall drops SYNs silently holds the dial
/// for the kernel's own timeout, which is minutes.
pub const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);

/// RFC 8305 §5's "Connection Attempt Delay": the head start one address's
/// connect has over the next one's. A failure before it starts the next at
/// once.
pub const ATTEMPT_DELAY: Duration = Duration::from_millis(250);

/// Resolve and dial within `step` (the connection's step timeout,
/// [`CONNECT_TIMEOUT`] by default): the name's resolution and then every
/// address it resolves to, RFC 8305's way ([`dial_addresses`]), giving up
/// once `stop` says so. `trace` hears what was resolved and which
/// addresses failed, one line each.
fn dial_bounded(
    host: &str,
    port: u16,
    step: Duration,
    stop: &dyn Fn() -> bool,
    trace: &dyn Fn(String),
) -> Result<TcpStream, Error> {
    let deadline = std::time::Instant::now() + step;
    let addrs = resolve(host, port, step, stop, trace)?;
    let left = deadline.saturating_duration_since(std::time::Instant::now()).max(Duration::from_millis(1));
    try_each(host, port, &addrs, left, stop, trace)
}

/// [`dial_bounded`] ([`dial_public`] with `public_only`), or through
/// `proxy` when there is one: the proxy dialled as any host is and asked
/// for `host`:`port`, which it resolves itself ([`super::socks5`]). Never
/// both: a proxy that fails fails the dial.
fn open(
    host: &str,
    port: u16,
    proxy: Option<&super::socks5::Proxy>,
    public_only: bool,
    step: Duration,
    stop: &dyn Fn() -> bool,
    trace: &dyn Fn(String),
) -> Result<TcpStream, Error> {
    match proxy {
        None if public_only => dial_public(host, port, step, stop, trace),
        None => dial_bounded(host, port, step, stop, trace),
        Some(p) => super::socks5::connect(p, host, port, step, stop, trace, &|h, pt, s| dial_bounded(h, pt, s, stop, trace)),
    }
}

/// [`dial_bounded`] for `net::socket`'s connect, through `proxy` when
/// there is one: the stream's own resolve-and-connect, RFC 8305's
/// staggered attempts within `step`, given up on as soon as `stop` says so
/// (a cancelled request, a handle destroyed). One connection per request,
/// so a host's own protocol trusts the same resolver, the same dial and
/// the same proxy as the XMPP connection.
pub(crate) fn dial_via(
    host: &str,
    port: u16,
    proxy: Option<&super::socks5::Proxy>,
    step: Duration,
    stop: &dyn Fn() -> bool,
    trace: &dyn Fn(String),
) -> Result<TcpStream, Error> {
    open(host, port, proxy, false, step, stop, trace)
}

/// Whether a connect to `ip` reaches this device itself: the loopback
/// (127.0.0.0/8, ::1), the unspecified address (0.0.0.0/8 and ::, which a
/// connect takes to the loopback), either as an IPv4-mapped IPv6 address
/// (::ffff:127.0.0.1, ::ffff:0.0.0.0), or the loopback as an
/// IPv4-compatible one (::127.0.0.1).
pub(crate) fn is_this_device(ip: std::net::IpAddr) -> bool {
    let v4 = |a: std::net::Ipv4Addr| a.is_loopback() || a.octets()[0] == 0;
    match ip {
        std::net::IpAddr::V4(a) => v4(a),
        std::net::IpAddr::V6(a) => a.is_loopback()
            || a.is_unspecified()
            || a.to_ipv4_mapped().is_some_and(v4)
            || a.to_ipv4().is_some_and(|b| b.is_loopback()),
    }
}

/// [`dial_bounded`] toward another device, never through a proxy: of the
/// addresses `host` resolves to, this device's own ([`is_this_device`])
/// are dropped before any connect is made, so a name or a spelling of the
/// loopback (`0`, `2130706433`, `0x7f.1`, `0::1`, `::ffff:7f00:1`,
/// `localhost`) dials nothing; a host left with no other address fails
/// as a resolve.
pub(crate) fn dial_remote(
    host: &str,
    port: u16,
    step: Duration,
    stop: &dyn Fn() -> bool,
    trace: &dyn Fn(String),
) -> Result<TcpStream, Error> {
    let deadline = std::time::Instant::now() + step;
    let addrs: Vec<_> = resolve(host, port, step, stop, trace)?.into_iter().filter(|a| !is_this_device(a.ip())).collect();
    if addrs.is_empty() {
        return Err(Error::Io(Kind::Resolve, format!("{host} names this device")));
    }
    let left = deadline.saturating_duration_since(std::time::Instant::now()).max(Duration::from_millis(1));
    try_each(host, port, &addrs, left, stop, trace)
}

/// Whether `ip` is an address of the public internet: none of this
/// device's own ([`is_this_device`]), the private networks (10/8,
/// 172.16/12, 192.168/16), the shared address space (100.64/10), link-local
/// (169.254/16, fe80::/10), unique-local (fc00::/7) and the old site-local
/// (fec0::/10), multicast, the broadcast address and the reserved 240/4,
/// the IETF protocol assignments (192.0.0/24), the benchmarking range
/// (198.18/15), the 6to4 relay anycast (192.88.99/24), the documentation
/// ranges (192.0.2/24, 198.51.100/24, 203.0.113/24, 2001:db8::/32), the
/// discard prefix (100::/64), Teredo (2001::/32) and local-use NAT64
/// (64:ff9b:1::/48), nor any of those IPv4 ones IPv4-mapped
/// (::ffff:a.b.c.d), behind the well-known NAT64 prefix (64:ff9b::/96) or
/// inside a 6to4 address (2002:aabb:ccdd::/48). A fetch nobody asked for
/// (a sticker a stranger sent) must not reach the user's own network
/// (the IANA special-purpose blocks).
pub(crate) fn is_public(ip: std::net::IpAddr) -> bool {
    let v4 = |a: std::net::Ipv4Addr| {
        let o = a.octets();
        !(a.is_loopback()
            || o[0] == 0
            || a.is_private()
            || a.is_link_local()
            || a.is_multicast()
            || a.is_broadcast()
            || o[0] >= 240
            || (o[0] == 100 && (o[1] & 0xc0) == 64)
            || (o[0] == 192 && o[1] == 0 && (o[2] == 0 || o[2] == 2))
            || (o[0] == 192 && o[1] == 88 && o[2] == 99)
            || (o[0] == 198 && (o[1] & 0xfe) == 18)
            || (o[0] == 198 && o[1] == 51 && o[2] == 100)
            || (o[0] == 203 && o[1] == 0 && o[2] == 113))
    };
    let pair = |hi: u16, lo: u16| std::net::Ipv4Addr::new((hi >> 8) as u8, hi as u8, (lo >> 8) as u8, lo as u8);
    match ip {
        std::net::IpAddr::V4(a) => v4(a),
        std::net::IpAddr::V6(a) => {
            let s = a.segments();
            if let Some(m) = a.to_ipv4_mapped() {
                return v4(m);
            }
            if s[0] == 0x64 && s[1] == 0xff9b && s[2..6] == [0, 0, 0, 0] {
                return v4(pair(s[6], s[7]));
            }
            if s[0] == 0x2002 {
                return v4(pair(s[1], s[2]));
            }
            !(is_this_device(ip)
                || a.is_multicast()
                || (s[0] & 0xfe00) == 0xfc00
                || (s[0] & 0xffc0) == 0xfe80
                || (s[0] & 0xffc0) == 0xfec0
                || (s[0] == 0x64 && s[1] == 0xff9b && s[2] == 1)
                || (s[0] == 0x2001 && s[1] == 0)
                || (s[0] == 0x2001 && s[1] == 0xdb8)
                || (s[0] == 0x100 && s[1..4] == [0, 0, 0])
                || a.to_ipv4().is_some())
        }
    }
}

/// [`dial_bounded`] to a host of the public internet only, never through a
/// proxy: of the addresses `host` resolves to, those [`is_public`] refuses
/// are dropped before any connect is made, and a host left with no other
/// address fails as a resolve.
pub(crate) fn dial_public(
    host: &str,
    port: u16,
    step: Duration,
    stop: &dyn Fn() -> bool,
    trace: &dyn Fn(String),
) -> Result<TcpStream, Error> {
    let deadline = std::time::Instant::now() + step;
    let addrs: Vec<_> = resolve(host, port, step, stop, trace)?.into_iter().filter(|a| is_public(a.ip())).collect();
    if addrs.is_empty() {
        return Err(Error::Io(Kind::Resolve, format!("{host} has no public address")));
    }
    let left = deadline.saturating_duration_since(std::time::Instant::now()).max(Duration::from_millis(1));
    try_each(host, port, &addrs, left, stop, trace)
}

/// A name whose resolution takes five seconds in the tests (and then fails:
/// `.invalid` names nothing, RFC 2606).
#[cfg(test)]
pub(crate) const SLOW_RESOLVE_HOST: &str = "slow-resolve.invalid";

/// A name whose first three lookups are interrupted by a signal in the
/// tests, and which then resolves to 127.0.0.1.
#[cfg(test)]
const INTERRUPTED_RESOLVE_HOST: &str = "interrupted-resolve.invalid";

/// How many lookups of [`INTERRUPTED_RESOLVE_HOST`] were made.
#[cfg(test)]
static INTERRUPTED_LOOKUPS: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);

/// getaddrinfo's answer for `name`, asked again when a signal interrupted
/// it (EAI_SYSTEM with errno EINTR, which std hands on as the errno) until
/// `until`: the resolver thread's, whose caller has given up on it by
/// then.
fn lookup(name: &str, port: u16, until: std::time::Instant) -> std::io::Result<Vec<std::net::SocketAddr>> {
    loop {
        #[cfg(test)]
        let r = if name == INTERRUPTED_RESOLVE_HOST {
            match INTERRUPTED_LOOKUPS.fetch_add(1, std::sync::atomic::Ordering::SeqCst) {
                0..3 => Err(std::io::Error::from(std::io::ErrorKind::Interrupted)),
                _ => Ok(vec![std::net::SocketAddr::from(([127, 0, 0, 1], port))]),
            }
        } else {
            (name, port).to_socket_addrs().map(Iterator::collect::<Vec<_>>)
        };
        #[cfg(not(test))]
        let r = (name, port).to_socket_addrs().map(Iterator::collect::<Vec<_>>);
        match r {
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted && std::time::Instant::now() < until => {}
            r => return r,
        }
    }
}

/// The addresses of `host`, the families interleaved (RFC 8305 §4: the
/// first address's family first, then the other, and so on), within
/// `within`: getaddrinfo blocks for as long as the system's resolver
/// likes, so it runs on a thread of its own and is given up on (left to
/// finish by itself) at the bound, or as soon as `stop` says so (asked
/// every 50 ms: a cancelled HTTP request is not held for a resolver's
/// timeout). An address literal needs no thread.
fn resolve(
    host: &str,
    port: u16,
    within: Duration,
    stop: &dyn Fn() -> bool,
    trace: &dyn Fn(String),
) -> Result<Vec<std::net::SocketAddr>, Error> {
    // A JID's IPv6 literal domain (`[::1]`) is that address.
    let host = super::certtrust::unbracket(host);
    let found = if host.parse::<std::net::IpAddr>().is_ok() {
        (host, port).to_socket_addrs().map(Iterator::collect::<Vec<_>>)
    } else {
        let (tx, rx) = std::sync::mpsc::channel();
        let name = host.to_owned();
        let deadline = std::time::Instant::now() + within;
        std::thread::Builder::new()
            .name("tacky-resolve".into())
            .spawn(move || {
                // A resolver that takes its time, for the tests of the
                // stop and the bound: no network involved.
                #[cfg(test)]
                if name == SLOW_RESOLVE_HOST {
                    std::thread::sleep(Duration::from_secs(5));
                }
                let _ = tx.send(lookup(&name, port, deadline));
            })
            .map_err(|e| Error::io(format!("resolving {host}: {e}")))?;
        loop {
            if stop() {
                return Err(Error::io(format!("resolving {host}: given up")));
            }
            let left = deadline.saturating_duration_since(std::time::Instant::now());
            if left.is_zero() {
                return Err(Error::Io(Kind::TimedOut, format!(
                    "resolving {host}: no answer within {}s",
                    within.as_secs_f32()
                )));
            }
            match rx.recv_timeout(left.min(Duration::from_millis(50))) {
                Ok(r) => break r,
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {}
                Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => {
                    return Err(Error::Io(Kind::Resolve, format!("resolving {host}: the resolver thread ended")));
                }
            }
        }
    };
    let addrs = found.map_err(|e| Error::Io(Kind::Resolve, format!("resolving {host}: {e}")))?;
    if addrs.is_empty() {
        return Err(Error::Io(Kind::Resolve, format!("{host} resolved to no addresses")));
    }
    let addrs = interleave(addrs);
    trace(format!(
        "{host}:{port} resolves to {}",
        addrs.iter().map(|a| a.ip().to_string()).collect::<Vec<_>>().join(", ")
    ));
    Ok(addrs)
}

/// RFC 8305 §4's order: the first address's family, then the other, one of
/// each in turn, each family in the order the resolver gave it.
fn interleave(addrs: Vec<std::net::SocketAddr>) -> Vec<std::net::SocketAddr> {
    let Some(first) = addrs.first().map(std::net::SocketAddr::is_ipv6) else { return addrs };
    let (mut lead, mut other): (std::collections::VecDeque<_>, std::collections::VecDeque<_>) =
        addrs.into_iter().partition(|a| a.is_ipv6() == first);
    let mut out = Vec::with_capacity(lead.len() + other.len());
    loop {
        match (lead.pop_front(), other.pop_front()) {
            (None, None) => return out,
            (a, b) => out.extend(a.into_iter().chain(b)),
        }
    }
}

/// [`try_each`], for a test that names its addresses.
#[doc(hidden)]
pub fn dial_addresses(
    host: &str,
    port: u16,
    addrs: &[std::net::SocketAddr],
    step: Duration,
    stop: &dyn Fn() -> bool,
    trace: &dyn Fn(String),
) -> Result<TcpStream, Error> {
    try_each(host, port, addrs, step, stop, trace)
}

/// Connect to the first of `addrs` that answers, within `step` for all of
/// them: RFC 8305's staggered attempts, each address's connect started
/// [`ATTEMPT_DELAY`] after the one before (or as soon as that one failed),
/// each on a thread of its own, the first to connect winning, so a
/// broken IPv6 route does not cost every AAAA address ten seconds before
/// the first IPv4 attempt. `stop` is asked between the waits.
///
/// The attempts still connecting when the walk ends, by a winner, `stop`
/// or the step, are cut there and their sockets closed ([`Losers`]); a
/// socket that connects after the winner is closed as well. On Windows
/// the connect is still std's, so a losing attempt
/// there lasts until its bound, which holds either way.
fn try_each(
    host: &str,
    port: u16,
    addrs: &[std::net::SocketAddr],
    step: Duration,
    stop: &dyn Fn() -> bool,
    trace: &dyn Fn(String),
) -> Result<TcpStream, Error> {
    use std::time::Instant;
    type Outcome = (std::net::SocketAddr, Duration, std::io::Result<TcpStream>);
    let deadline = Instant::now() + step;
    let (tx, rx) = std::sync::mpsc::channel::<Outcome>();
    let losers = Losers::new();
    let mut next = 0usize;
    let mut next_at = Instant::now();
    let mut pending = 0usize;
    let mut last: Option<std::io::Error> = None;
    let mut all_refused = true;
    loop {
        if stop() {
            return Err(Error::io(format!("connecting to {host}:{port}: given up")));
        }
        let now = Instant::now();
        if now >= deadline {
            break;
        }
        if let Some(&addr) = addrs.get(next) {
            if now >= next_at || pending == 0 {
                next += 1;
                next_at = now + ATTEMPT_DELAY;
                let left = deadline - now;
                let (tx, cut) = (tx.clone(), losers.handle());
                let spawned = std::thread::Builder::new().name("tacky-dial".into()).spawn(move || {
                    let t0 = Instant::now();
                    let r = connect_cut(&addr, left, cut.as_deref());
                    let _ = tx.send((addr, t0.elapsed(), r));
                });
                match spawned {
                    Ok(_) => pending += 1,
                    Err(e) => {
                        trace(format!("tcp {addr}: {e}"));
                        all_refused = false;
                        last = Some(e);
                    }
                }
                continue;
            }
        } else if pending == 0 {
            break;
        }
        let until = if next < addrs.len() { next_at.min(deadline) } else { deadline };
        let wait = until.saturating_duration_since(now).min(Duration::from_millis(100));
        match rx.recv_timeout(wait) {
            Ok((addr, took, Ok(s))) => {
                let _ = s.set_nodelay(true);
                trace(format!("tcp {addr}: connected in {}ms", took.as_millis()));
                return Ok(s);
            }
            Ok((addr, took, Err(e))) => {
                trace(format!("tcp {addr}: {e} after {}ms", took.as_millis()));
                pending -= 1;
                all_refused &= e.kind() == std::io::ErrorKind::ConnectionRefused;
                last = Some(e);
                // The next address need not wait out the head start.
                next_at = Instant::now();
            }
            Err(_) => {}
        }
    }
    if pending > 0 || last.is_none() {
        return Err(Error::Io(Kind::TimedOut, format!(
            "connecting to {host}:{port}: no answer within {}s",
            step.as_secs_f32()
        )));
    }
    // Refused only when every address refused: one refusal among
    // failures of another kind is not the host refusing us.
    let kind = match last.as_ref().map(kind_of) {
        _ if all_refused => Kind::Refused,
        Some(Kind::Refused) | None => Kind::Io,
        Some(k) => k,
    };
    let e = last.map(|e| e.to_string()).unwrap_or_default();
    Err(Error::Io(kind, format!("connecting to {host}:{port}: {e}")))
}

/// The cut of a race's attempts still connecting: a wakeup each attempt's
/// connect waits on beside its socket, signalled when the race is dropped,
/// so every way out of `try_each` and `race_group` (a winner, `stop`, the
/// step, an error) closes the losers' sockets then. A wakeup that
/// cannot be made leaves the attempts to their own bound.
struct Losers(Option<Arc<super::wakeup::Wakeup>>);

impl Losers {
    fn new() -> Self {
        // Windows' connect is std's and cannot be cut (`connect_cut`):
        // no loopback pair made for nothing there.
        #[cfg(unix)]
        return Self(super::wakeup::Wakeup::new().ok().map(Arc::new));
        #[cfg(not(unix))]
        return Self(None);
    }

    /// What one attempt's thread holds.
    fn handle(&self) -> Option<Arc<super::wakeup::Wakeup>> {
        self.0.clone()
    }
}

impl Drop for Losers {
    fn drop(&mut self) {
        // Never drained: it stays readable for every attempt still waiting.
        if let Some(w) = &self.0 {
            w.signal();
        }
    }
}

/// RFC 8305 §3's Resolution Delay: once one target's addresses are in and
/// none of them is IPv6, the dial waits this long for an AAAA answer from
/// the others before it starts on IPv4.
pub const RESOLUTION_DELAY: Duration = Duration::from_millis(50);

/// XEP-0495 Happy Eyeballs over one SRV priority group: every target of
/// `group` (TCP candidates, the SRV order kept) resolved at once, each on
/// a thread of its own, and their addresses raced as `try_each` races
/// one host's: IPv6 first and the families alternating (RFC 8305 §4, the
/// First Address Family Count 1), within a family the targets in their
/// SRV order, each connect started [`ATTEMPT_DELAY`] after the one before
/// or as soon as that one failed, an address that arrives later queued in
/// its place. Answers the first connected socket and the index of its
/// target in `group`. Within `step` for the group as a whole; `stop` is
/// asked between the waits. A connect that loses is cut and its socket
/// closed once the race ends, as `try_each`'s are; a resolution the race
/// no longer waits for ends by itself.
///
/// # Errors
///
/// [`Kind::Resolve`] when no target resolved, [`Kind::Refused`] when
/// every address refused, [`Kind::TimedOut`] when the step ran out, else
/// the last failure's kind; [`Error::Io`] for a candidate that is no TCP
/// one.
pub fn race_group(
    group: &[Candidate],
    step: Duration,
    stop: &dyn Fn() -> bool,
    trace: &dyn Fn(String),
) -> Result<(TcpStream, usize), Error> {
    use std::collections::VecDeque;
    use std::net::SocketAddr;
    use std::time::Instant;
    enum Msg {
        Resolved(usize, std::io::Result<Vec<SocketAddr>>),
        Done(SocketAddr, usize, Duration, std::io::Result<TcpStream>),
    }
    let mut targets = Vec::with_capacity(group.len());
    for c in group {
        match c {
            Candidate::StartTls { host, port } | Candidate::DirectTls { host, port } => targets.push((host.clone(), *port)),
            Candidate::WebSocket { .. } => return Err(Error::io(format!("happy eyeballs: {c} is no TCP candidate"))),
        }
    }
    let names = targets.iter().map(|(h, p)| format!("{h}:{p}")).collect::<Vec<_>>().join(", ");
    let deadline = Instant::now() + step;
    let (tx, rx) = std::sync::mpsc::channel::<Msg>();
    let losers = Losers::new();
    let mut unresolved = 0usize;
    let mut resolve_failed = 0usize;
    let mut last: Option<std::io::Error> = None;
    for (i, (host, port)) in targets.iter().enumerate() {
        let (tx, host, port) = (tx.clone(), host.clone(), *port);
        let spawned = std::thread::Builder::new().name("tacky-resolve".into()).spawn(move || {
            let r = if host.parse::<std::net::IpAddr>().is_ok() {
                (host.as_str(), port).to_socket_addrs().map(Iterator::collect::<Vec<_>>)
            } else {
                lookup(&host, port, deadline)
            };
            let _ = tx.send(Msg::Resolved(i, r));
        });
        match spawned {
            Ok(_) => unresolved += 1,
            Err(e) => {
                resolve_failed += 1;
                last = Some(e);
            }
        }
    }
    let mut v6: VecDeque<(SocketAddr, usize)> = VecDeque::new();
    let mut v4: VecDeque<(SocketAddr, usize)> = VecDeque::new();
    let mut prefer_v6 = true;
    let mut first_answer: Option<Instant> = None;
    let mut next_at = Instant::now();
    let mut pending = 0usize;
    let mut dialled = 0usize;
    let mut all_refused = true;
    // An address queued after those of the targets before it in SRV order
    // (and its own target's earlier ones).
    let enqueue = |q: &mut VecDeque<(SocketAddr, usize)>, a: SocketAddr, i: usize| {
        let at = q.iter().position(|&(_, j)| j > i).unwrap_or(q.len());
        q.insert(at, (a, i));
    };
    loop {
        if stop() {
            return Err(Error::io(format!("connecting to {names}: given up")));
        }
        let now = Instant::now();
        if now >= deadline {
            break;
        }
        // RFC 8305 §3: IPv4 waits a moment for the AAAA answers still out.
        let v4_waits = v6.is_empty()
            && unresolved > 0
            && first_answer.is_some_and(|t| now < t + RESOLUTION_DELAY);
        let ready = (!v6.is_empty() || (!v4.is_empty() && !v4_waits)) && (now >= next_at || pending == 0);
        if ready {
            let take_v6 = !v6.is_empty() && (prefer_v6 || v4.is_empty() || v4_waits);
            let (addr, i) = if take_v6 { v6.pop_front() } else { v4.pop_front() }.expect("a queued address");
            prefer_v6 = !take_v6;
            next_at = now + ATTEMPT_DELAY;
            let left = deadline - now;
            let (tx, cut) = (tx.clone(), losers.handle());
            let spawned = std::thread::Builder::new().name("tacky-dial".into()).spawn(move || {
                let t0 = Instant::now();
                let r = connect_cut(&addr, left, cut.as_deref());
                let _ = tx.send(Msg::Done(addr, i, t0.elapsed(), r));
            });
            match spawned {
                Ok(_) => {
                    pending += 1;
                    dialled += 1;
                }
                Err(e) => {
                    trace(format!("tcp {addr}: {e}"));
                    all_refused = false;
                    last = Some(e);
                }
            }
            continue;
        }
        if pending == 0 && unresolved == 0 && v6.is_empty() && v4.is_empty() {
            break;
        }
        let mut until = deadline;
        if !v6.is_empty() || !v4.is_empty() {
            until = until.min(next_at);
        }
        if let (true, Some(t)) = (v4_waits, first_answer) {
            until = until.min(t + RESOLUTION_DELAY);
        }
        let wait = until.saturating_duration_since(now).clamp(Duration::from_millis(1), Duration::from_millis(100));
        match rx.recv_timeout(wait) {
            Ok(Msg::Resolved(i, r)) => {
                unresolved -= 1;
                first_answer.get_or_insert_with(Instant::now);
                let (host, port) = &targets[i];
                match r {
                    Ok(addrs) if !addrs.is_empty() => {
                        trace(format!(
                            "{host}:{port} resolves to {}",
                            addrs.iter().map(|a| a.ip().to_string()).collect::<Vec<_>>().join(", ")
                        ));
                        for a in addrs {
                            if a.is_ipv6() { enqueue(&mut v6, a, i) } else { enqueue(&mut v4, a, i) }
                        }
                    }
                    Ok(_) => {
                        trace(format!("{host}:{port} resolved to no addresses"));
                        resolve_failed += 1;
                    }
                    Err(e) => {
                        trace(format!("resolving {host}: {e}"));
                        resolve_failed += 1;
                    }
                }
            }
            Ok(Msg::Done(addr, i, took, Ok(s))) => {
                let _ = s.set_nodelay(true);
                trace(format!("tcp {addr}: connected in {}ms (happy eyeballs, {})", took.as_millis(), group[i]));
                return Ok((s, i));
            }
            Ok(Msg::Done(addr, _, took, Err(e))) => {
                trace(format!("tcp {addr}: {e} after {}ms", took.as_millis()));
                pending -= 1;
                all_refused &= e.kind() == std::io::ErrorKind::ConnectionRefused;
                last = Some(e);
                next_at = Instant::now();
            }
            Err(_) => {}
        }
    }
    if dialled == 0 && resolve_failed == targets.len() {
        return Err(Error::Io(Kind::Resolve, format!("no address for {names}")));
    }
    if pending > 0 || unresolved > 0 || last.is_none() || dialled == 0 {
        return Err(Error::Io(Kind::TimedOut, format!(
            "connecting to {names}: no answer within {}s",
            step.as_secs_f32()
        )));
    }
    let kind = match last.as_ref().map(kind_of) {
        _ if all_refused => Kind::Refused,
        Some(Kind::Refused) | None => Kind::Io,
        Some(k) => k,
    };
    let e = last.map(|e| e.to_string()).unwrap_or_default();
    Err(Error::Io(kind, format!("connecting to {names}: {e}")))
}

/// [`connect_cut`] with nothing to cut it, for the tests below.
#[cfg(all(unix, test))]
fn connect_within(addr: &std::net::SocketAddr, within: Duration) -> std::io::Result<TcpStream> {
    connect_cut(addr, within, None)
}

/// `TcpStream::connect_timeout`, except that a signal does not fail it:
/// std's gives up when connect(2) itself answers EINTR, which on a
/// non-blocking socket means the connection goes on by itself (POSIX), so
/// the socket is waited for as after EINPROGRESS and never connected again
/// (that would answer EALREADY, or EISCONN once it was up). The wait is
/// poll(2), one interrupted made again with what is left of `within`, which
/// stays the bound. The socket comes back blocking, as std's does. Given
/// up, its socket closed, once `cut` (the race's [`Losers`]) fires: a cut
/// attempt answers `Interrupted`.
#[cfg(unix)]
fn connect_cut(
    addr: &std::net::SocketAddr,
    within: Duration,
    cut: Option<&super::wakeup::Wakeup>,
) -> std::io::Result<TcpStream> {
    use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
    let deadline = std::time::Instant::now() + within;
    let family = if addr.is_ipv4() { libc::AF_INET } else { libc::AF_INET6 };
    #[cfg(any(target_os = "linux", target_os = "android"))]
    let kind = libc::SOCK_STREAM | libc::SOCK_CLOEXEC;
    #[cfg(not(any(target_os = "linux", target_os = "android")))]
    let kind = libc::SOCK_STREAM;
    // SAFETY: a plain syscall; the descriptor is owned at once.
    let fd = unsafe { libc::socket(family, kind, 0) };
    if fd < 0 {
        return Err(std::io::Error::last_os_error());
    }
    // SAFETY: `fd` is a fresh, valid descriptor we own.
    let sock = unsafe { OwnedFd::from_raw_fd(fd) };
    let fd = sock.as_raw_fd();
    set_nonblocking(fd, true)?;
    // SAFETY: fcntl on a descriptor we own, with plain ints.
    #[cfg(not(any(target_os = "linux", target_os = "android")))]
    if unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
        return Err(std::io::Error::last_os_error());
    }
    // What std sets on Apple's sockets: a write to a closed peer is EPIPE
    // there, not a SIGPIPE that ends the process.
    #[cfg(target_vendor = "apple")]
    {
        let one: libc::c_int = 1;
        let size = core::mem::size_of::<libc::c_int>() as libc::socklen_t;
        // SAFETY: setsockopt on a descriptor we own, from a c_int of `size` bytes.
        if unsafe { libc::setsockopt(fd, libc::SOL_SOCKET, libc::SO_NOSIGPIPE, (&raw const one).cast(), size) } < 0 {
            return Err(std::io::Error::last_os_error());
        }
    }
    let (sa, len) = sockaddr(addr);
    // SAFETY: `sa` holds a socket address of `len` bytes for the call.
    let r = unsafe { libc::connect(fd, (&raw const sa).cast(), len) };
    let r = if r < 0 { Err(std::io::Error::last_os_error()) } else { Ok(()) };
    #[cfg(test)]
    let r = if connect_fault::CONNECT.with(|c| c.replace(false)) { Err(std::io::Error::from_raw_os_error(libc::EINTR)) } else { r };
    match r {
        Ok(()) => {}
        Err(e) if e.raw_os_error() == Some(libc::EINPROGRESS) || e.kind() == std::io::ErrorKind::Interrupted => {
            await_connected(fd, deadline, cut.map(super::wakeup::Wakeup::handle))?;
        }
        Err(e) => return Err(e),
    }
    set_nonblocking(fd, false)?;
    Ok(TcpStream::from(sock))
}

/// WinSock has no EINTR to retry: std's connect, which cannot be cut, so
/// a losing attempt lasts until its bound there.
#[cfg(not(unix))]
fn connect_cut(
    addr: &std::net::SocketAddr,
    within: Duration,
    _cut: Option<&super::wakeup::Wakeup>,
) -> std::io::Result<TcpStream> {
    TcpStream::connect_timeout(addr, within)
}

/// [`connect_cut`]'s wait, until the connect ended, `deadline`, or `cut`
/// is readable: the connect's own outcome (SO_ERROR) once the socket is
/// writable, `Interrupted` once cut.
#[cfg(unix)]
fn await_connected(fd: std::os::fd::RawFd, deadline: std::time::Instant, cut: Option<std::os::fd::RawFd>) -> std::io::Result<()> {
    loop {
        let left = deadline.saturating_duration_since(std::time::Instant::now());
        if left.is_zero() {
            return Err(std::io::Error::new(std::io::ErrorKind::TimedOut, "connection timed out"));
        }
        // Rounded up: a wait of 0 ms would spin through the last millisecond.
        let ms = left.as_micros().div_ceil(1000).min(libc::c_int::MAX as u128) as libc::c_int;
        let mut p = [
            libc::pollfd { fd, events: libc::POLLOUT, revents: 0 },
            libc::pollfd { fd: cut.unwrap_or(-1), events: libc::POLLIN, revents: 0 },
        ];
        let nfds: libc::nfds_t = if cut.is_some() { 2 } else { 1 };
        #[cfg(test)]
        let faked = connect_fault::POLLS.with(|c| c.get().checked_sub(1).map(|n| c.set(n)).is_some());
        #[cfg(not(test))]
        let faked = false;
        // SAFETY: `p` holds `nfds` valid pollfd for the call's duration.
        let n = if faked { -1 } else { unsafe { libc::poll(p.as_mut_ptr(), nfds, ms) } };
        if n > 0 && p[0].revents != 0 {
            break;
        }
        if n > 0 {
            return Err(std::io::Error::new(std::io::ErrorKind::Interrupted, "cut: another attempt ended the race"));
        }
        if n < 0 {
            let e = if faked { std::io::Error::from_raw_os_error(libc::EINTR) } else { std::io::Error::last_os_error() };
            if e.kind() != std::io::ErrorKind::Interrupted {
                return Err(e);
            }
        }
    }
    let mut err: libc::c_int = 0;
    let mut size = core::mem::size_of::<libc::c_int>() as libc::socklen_t;
    // SAFETY: SO_ERROR into a c_int of `size` bytes, on a descriptor we own.
    if unsafe { libc::getsockopt(fd, libc::SOL_SOCKET, libc::SO_ERROR, (&raw mut err).cast(), &mut size) } < 0 {
        return Err(std::io::Error::last_os_error());
    }
    match err {
        0 => Ok(()),
        e => Err(std::io::Error::from_raw_os_error(e)),
    }
}

/// O_NONBLOCK on or off.
#[cfg(unix)]
fn set_nonblocking(fd: std::os::fd::RawFd, on: bool) -> std::io::Result<()> {
    // SAFETY: fcntl on a descriptor the caller owns; the flags are plain ints.
    unsafe {
        let fl = libc::fcntl(fd, libc::F_GETFL);
        let fl = if on { fl | libc::O_NONBLOCK } else { fl & !libc::O_NONBLOCK };
        if fl < 0 || libc::fcntl(fd, libc::F_SETFL, fl) < 0 {
            return Err(std::io::Error::last_os_error());
        }
    }
    Ok(())
}

/// `addr` as the C socket address connect(2) takes, and its length.
#[cfg(unix)]
fn sockaddr(addr: &std::net::SocketAddr) -> (libc::sockaddr_storage, libc::socklen_t) {
    // SAFETY: all zeroes is a valid sockaddr_storage, and each arm writes
    // the one address type it is cast to, which the storage is sized and
    // aligned for.
    unsafe {
        let mut ss: libc::sockaddr_storage = core::mem::zeroed();
        let len = match addr {
            std::net::SocketAddr::V4(a) => {
                let sin = &mut *(&raw mut ss).cast::<libc::sockaddr_in>();
                sin.sin_family = libc::AF_INET as libc::sa_family_t;
                sin.sin_port = a.port().to_be();
                sin.sin_addr.s_addr = u32::from_ne_bytes(a.ip().octets());
                core::mem::size_of::<libc::sockaddr_in>()
            }
            std::net::SocketAddr::V6(a) => {
                let sin6 = &mut *(&raw mut ss).cast::<libc::sockaddr_in6>();
                sin6.sin6_family = libc::AF_INET6 as libc::sa_family_t;
                sin6.sin6_port = a.port().to_be();
                sin6.sin6_flowinfo = a.flowinfo();
                sin6.sin6_addr.s6_addr = a.ip().octets();
                sin6.sin6_scope_id = a.scope_id();
                core::mem::size_of::<libc::sockaddr_in6>()
            }
        };
        (ss, len as libc::socklen_t)
    }
}

/// The tests' signals, on the thread that connects: connect(2) answering
/// EINTR once it started, and polls answering it without waiting.
#[cfg(all(test, unix))]
mod connect_fault {
    use std::cell::Cell;

    thread_local! {
        /// The next connect(2) answers EINTR.
        pub(super) static CONNECT: Cell<bool> = const { Cell::new(false) };
        /// So many of the next polls answer EINTR.
        pub(super) static POLLS: Cell<u32> = const { Cell::new(0) };
    }
}

/// How long the XEP-0156 lookup may take as a whole: the name's
/// resolution, the connect, the TLS handshake, the request and every read
/// of the answer together. It runs only after every TCP endpoint failed,
/// inside the connect watchdog. It was the bound of each of those steps
/// alone, so a server answering a byte every few seconds held the fetch
/// (and the handle, Connecting) for days.
pub const HOST_META_TIMEOUT: Duration = Duration::from_secs(5);

/// XEP-0156: the `wss://` endpoint `domain`'s host-meta document names,
/// fetched from `https://<domain>/.well-known/host-meta` over rustls with
/// `trust`'s roots and pins and never its exceptions
/// ([`TlsTrust::for_host_meta`]), the certificate verified for the domain.
/// No redirect is followed: the answer must be the domain's own.
///
/// A certificate refused here is named in the error and nowhere else: the
/// fetch runs on a copy of `trust` with a rejection slot of its own, so the
/// account's slot -- what the host turns into `CertificateUntrusted` --
/// only ever holds a certificate the XMPP stream itself was offered. And
/// should the fetch's verifier ever accept a certificate by an exception,
/// the answer is refused rather than dialled.
///
/// Within [`HOST_META_TIMEOUT`] as a whole; [`discover_websocket_bounded`]
/// takes a bound, a stop and a hook for the socket.
pub fn discover_websocket(domain: &str, trust: &TlsTrust, trace: &dyn Fn(String)) -> Result<String, Error> {
    discover_websocket_at(domain, 443, domain, trust, trace)
}

/// [`discover_websocket`] from `host:port`, for a test's server.
#[doc(hidden)]
pub fn discover_websocket_at(
    host: &str,
    port: u16,
    domain: &str,
    trust: &TlsTrust,
    trace: &dyn Fn(String),
) -> Result<String, Error> {
    discover_websocket_bounded(host, port, domain, trust, HOST_META_TIMEOUT, &|| false, &|_| (), trace)
}

/// [`discover_websocket`] from `host:port` within `within` as a whole (the
/// resolution, the connect, the handshake, the request and the answer:
/// every read and write is given what is left of it, and none starts once
/// it is spent), given up as soon as `stop` says so (asked while the name
/// resolves and the addresses are tried, and between reads), with
/// `dialled` handed the socket once it is connected so that a driver's cut
/// reaches it: the stream core publishes it, as it does a candidate's,
/// and a destroy shuts it down under a read that is waiting.
#[allow(clippy::too_many_arguments)]
pub fn discover_websocket_bounded(
    host: &str,
    port: u16,
    domain: &str,
    trust: &TlsTrust,
    within: Duration,
    stop: &dyn Fn() -> bool,
    dialled: &dyn Fn(&TcpStream),
    trace: &dyn Fn(String),
) -> Result<String, Error> {
    let trust = trust.for_host_meta();
    let deadline = std::time::Instant::now() + within;
    let left = || deadline.saturating_duration_since(std::time::Instant::now()).max(Duration::from_millis(1));
    let addrs = resolve(host, port, within, stop, trace)?;
    // The XML document, then the JSON one when the XML one
    // named nothing or was not there, within the one deadline; a refused
    // certificate or a given-up fetch is not asked again.
    let mut first: Option<Error> = None;
    for path in [super::hostmeta::PATH, super::hostmeta::JSON_PATH] {
        if first.is_some() && (std::time::Instant::now() >= deadline || stop()) {
            break;
        }
        let mut tcp = match try_each(host, port, &addrs, left(), stop, trace) {
            Ok(t) => t,
            Err(e) => return Err(first.unwrap_or(e)),
        };
        dialled(&tcp);
        let fetched = fetch_host_meta(&mut tcp, domain, path, &trust, within, deadline, stop);
        // Done with either way, and the driver may hold a clone of it.
        let _ = tcp.shutdown(std::net::Shutdown::Both);
        match fetched {
            Ok(url) => return Ok(url),
            Err(e) if matches!(e, Error::Io(Kind::Tls | Kind::TimedOut, _)) => return Err(e),
            Err(e) if e.to_string().contains("given up") => return Err(e),
            Err(e) => {
                trace(format!("XEP-0156: {path}: {e}"));
                first.get_or_insert(e);
            }
        }
    }
    Err(first.unwrap_or_else(|| Error::io("host-meta: nothing fetched")))
}

/// The exchange of [`discover_websocket_bounded`] over its connected
/// socket.
fn fetch_host_meta(
    tcp: &mut TcpStream,
    domain: &str,
    path: &str,
    trust: &TlsTrust,
    within: Duration,
    deadline: std::time::Instant,
    stop: &dyn Fn() -> bool,
) -> Result<String, Error> {
    let given_up = || Error::io("host-meta: given up");
    let timed_out = || Error::Io(Kind::TimedOut, format!(
        "host-meta: no complete response within {}s",
        within.as_secs_f32()
    ));
    if stop() {
        return Err(given_up());
    }
    let verdicts = Verdicts::default();
    let name = super::certtrust::server_name(domain)
        .map_err(|e| Error::tls(format!("bad server name {domain:?}: {e}")))?;
    let mut conn = ClientConnection::new(tls_config_flagged(trust, &verdicts)?, name)
        .map_err(|e| Error::tls(format!("tls setup: {e}")))?;
    // Every read and write, the handshake's among them (rustls drives it
    // inside the first write), is given what is left of the deadline and
    // refused once it has passed: a server that dribbles its handshake or
    // its answer a byte at a time ends here at the bound.
    let mut io = DeadlineIo { sock: tcp, deadline };
    let mut tls = rustls::Stream::new(&mut conn, &mut io);
    // An I/O failure that the verifier's refusal caused says so, with the
    // facts the slot holds; the connection logs it, and that is all it is for.
    let failed = |e: std::io::Error| match trust.rejected.take() {
        Some(r) => Error::tls(format!(
            "host-meta: the certificate for {} was refused ({}, {}; sha256 {}): {e}",
            r.host,
            r.reason,
            r.detail,
            r.sha256_hex()
        )),
        // The deadline, which the socket reports as EAGAIN or DeadlineIo as
        // TimedOut: named, rather than "resource temporarily unavailable".
        None if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => timed_out(),
        None if stop() => given_up(),
        None => Error::Io(kind_of(&e), format!("host-meta: {e}")),
    };
    tls.write_all(super::hostmeta::request_for(domain, path).as_bytes()).map_err(&failed)?;
    // Read until the response's own framing says it is whole, or the
    // server closes: a keep-alive front end that ignores `Connection:
    // close` holds the socket open after a complete answer, and waiting for
    // its EOF was waiting for the deadline.
    let mut raw = Vec::new();
    let mut chunk = [0u8; 8192];
    loop {
        if stop() {
            return Err(given_up());
        }
        match tls.read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => {
                raw.extend_from_slice(chunk.get(..n).unwrap_or_default());
                if raw.len() > super::hostmeta::MAX_BYTES + 16 * 1024 {
                    return Err(Error::io("host-meta: the response is too long"));
                }
                if super::hostmeta::response_complete(&raw) {
                    break;
                }
            }
            // A close without close_notify is the end, as for the stream.
            Err(e) if e.kind() == std::io::ErrorKind::UnexpectedEof => break,
            Err(e) => return Err(failed(e)),
        }
    }
    // A cut lands here as the end of the answer: whatever came before it
    // is not taken.
    if stop() {
        return Err(given_up());
    }
    // Not reachable while the trust above holds no exception; kept so that
    // a change there cannot quietly launder one into a verified link.
    if verdicts.excepted.get() {
        return Err(Error::tls("host-meta: the certificate passed only by an exception, so its answer is not taken"));
    }
    let body = super::hostmeta::response_body(&raw).map_err(|e| Error::io(format!("host-meta: {e}")))?;
    super::hostmeta::websocket_from_document(&body)
        .ok_or_else(|| Error::io(format!("host-meta: {domain} names no wss:// WebSocket endpoint")))
}

/// The WebSocket limits: a frame or message past the reader's stanza bound
/// (with room for framing) is refused by tungstenite before it is buffered,
/// rather than at its 64 MiB default.
fn ws_config() -> tungstenite::protocol::WebSocketConfig {
    let max = super::xml::MAX_STANZA_BYTES + 64 * 1024;
    tungstenite::protocol::WebSocketConfig::default().max_message_size(Some(max)).max_frame_size(Some(max))
}

/// The `Host` a WebSocket handshake to `url` carries (RFC 6455 §4.1, RFC
/// 9110 §7.2): the URL's host, with its port when that is not the scheme's
/// default.
fn ws_host_header(url: &str) -> Result<String, Error> {
    let uri: tungstenite::http::Uri =
        url.parse().map_err(|e| Error::io(format!("bad websocket url {url}: {e}")))?;
    let host = uri.host().ok_or_else(|| Error::io(format!("websocket url has no host: {url}")))?;
    let default = match uri.scheme_str() {
        Some("wss") => 443,
        _ => 80,
    };
    Ok(match uri.port_u16() {
        Some(p) if p != default => format!("{host}:{p}"),
        _ => host.to_owned(),
    })
}

impl Transport {
    /// Dial an endpoint. `trace` is handed the addresses resolved and each
    /// one's outcome, for the driver's log; pass `&|_| ()` to hear nothing.
    pub fn connect(endpoint: &Candidate, domain: &str, trust: &TlsTrust, trace: &dyn Fn(String)) -> Result<Self, Error> {
        Self::connect_with(endpoint, domain, trust, trace, &|_| ())
    }

    /// [`Transport::connect`], with `dialled` handed the socket as soon as
    /// the TCP connect succeeds and before anything is exchanged on it. A
    /// WebSocket's TLS and HTTP Upgrade run inside this call; a driver that
    /// keeps a `try_clone` of the socket can shut it down from another
    /// thread and so end a handshake it has given up on, rather than wait
    /// for [`CONNECT_TIMEOUT`] to end it.
    pub fn connect_with(
        endpoint: &Candidate,
        domain: &str,
        trust: &TlsTrust,
        trace: &dyn Fn(String),
        dialled: &dyn Fn(&TcpStream),
    ) -> Result<Self, Error> {
        Self::connect_bounded(endpoint, domain, trust, trace, dialled, CONNECT_TIMEOUT, &|| false)
    }

    /// [`Transport::connect_with`] with `step` in place of
    /// [`CONNECT_TIMEOUT`] (resolving and connecting as a whole, and a
    /// WebSocket's handshake as a whole), and `stop` asked while the
    /// addresses a name resolves to are tried, so a driver that gave up on
    /// the dial is not held for the rest of them (the stream core's).
    pub fn connect_bounded(
        endpoint: &Candidate,
        domain: &str,
        trust: &TlsTrust,
        trace: &dyn Fn(String),
        dialled: &dyn Fn(&TcpStream),
        step: Duration,
        stop: &dyn Fn() -> bool,
    ) -> Result<Self, Error> {
        Self::connect_via(endpoint, domain, trust, None, false, trace, dialled, step, stop)
    }

    /// [`Transport::connect_bounded`] through `proxy` when there is one:
    /// every candidate's host, a WebSocket URL's among them, is named to
    /// the proxy and dialled through it, never directly. The TLS above is
    /// the same, end to end with the server. `public_only`: none of the
    /// host's non-public addresses is dialled (`dial_public`).
    #[allow(clippy::too_many_arguments)]
    pub fn connect_via(
        endpoint: &Candidate,
        domain: &str,
        trust: &TlsTrust,
        proxy: Option<&super::socks5::Proxy>,
        public_only: bool,
        trace: &dyn Fn(String),
        dialled: &dyn Fn(&TcpStream),
        step: Duration,
        stop: &dyn Fn() -> bool,
    ) -> Result<Self, Error> {
        let peer: (String, u16);
        let verdicts = Verdicts::default();
        let inner = match endpoint {
            Candidate::StartTls { host, port } => {
                peer = (host.clone(), *port);
                let tcp = open(host, *port, proxy, public_only, step, stop, trace)?;
                dialled(&tcp);
                Inner::Plain(tcp)
            }
            Candidate::DirectTls { host, port } => {
                peer = (host.clone(), *port);
                let tcp = open(host, *port, proxy, public_only, step, stop, trace)?;
                dialled(&tcp);
                Inner::Tls(wrap_tls(tcp, domain, trust, true, &verdicts)?)
            }
            Candidate::WebSocket { url } => {
                // RFC 7395 requires this subprotocol; a server that does not see
                // it will happily complete the handshake and then speak nothing
                // either side understands.
                let host_header = ws_host_header(url)?;
                let request = tungstenite::http::Request::builder()
                    .uri(url.as_str())
                    .header("Sec-WebSocket-Protocol", "xmpp")
                    .header("Sec-WebSocket-Version", "13")
                    .header(
                        "Sec-WebSocket-Key",
                        tungstenite::handshake::client::generate_key(),
                    )
                    // The URL's authority, not the account's domain: the
                    // endpoint is often another host (XEP-0156) behind a
                    // proxy that routes on this header.
                    .header("Host", host_header)
                    .header("Connection", "Upgrade")
                    .header("Upgrade", "websocket")
                    .body(())
                    .map_err(|e| Error::io(format!("bad websocket request: {e}")))?;
                // Dialled here rather than by tungstenite::connect, and wrapped
                // with our own rustls config: `connect` would load its own
                // native root store, so `extra_roots` would apply to
                // DirectTls and not to wss://, which is exactly the kind of
                // difference nobody notices until a private CA works on one
                // port and not the other.
                let uri = request.uri().clone();
                // An IPv6 literal is bracketed in a URL and `Uri::host`
                // keeps the brackets ("[2001:db8::1]"), which neither the
                // address parse nor getaddrinfo takes, and which is no
                // server name for the TLS either: bare for the dial, the
                // name verified and the link; the Host header keeps the URL's own spelling.
                let host = uri
                    .host()
                    .map(crate::net::socket::bare_host)
                    .ok_or_else(|| Error::io(format!("websocket url has no host: {url}")))?;
                let secure = match uri.scheme_str() {
                    Some("wss") => true,
                    Some("ws") => false,
                    other => {
                        return Err(Error::io(format!(
                            "websocket url scheme {other:?} is not ws or wss"
                        )));
                    }
                };
                let port = uri.port_u16().unwrap_or(if secure { 443 } else { 80 });
                peer = (host.to_owned(), port);
                let tcp = open(host, port, proxy, public_only, step, stop, trace)?;
                let _ = tcp.set_nodelay(true);
                dialled(&tcp);
                // The TLS and HTTP Upgrade exchange below are blocking
                // reads and writes. Unbounded, a host that accepts the TCP
                // connection and then says nothing (a captive portal, a
                // proxy holding TLS to hosts it does not know) kept this
                // thread, its socket and its wakeup for as long as it held
                // the connection: each redial leaked one more. Each read and
                // write gets the step, and the handshake as a whole does
                // too: tungstenite drives it to the end inside one call, so
                // a peer answering a byte at a time, each inside the
                // timeout, held it for as long as it liked; the guard cuts
                // the socket at the step's end.
                tcp.set_read_timeout(Some(step))?;
                tcp.set_write_timeout(Some(step))?;
                let guard = StepGuard::new(&tcp, std::time::Instant::now() + step);
                // TLS wrapped here rather than by tungstenite, which would
                // take the server name from the URL as written, brackets
                // and all.
                let stream = if secure {
                    let name = super::certtrust::server_name(host)
                        .map_err(|e| Error::tls(format!("bad server name {host:?}: {e}")))?;
                    let conn = ClientConnection::new(tls_config_flagged(trust, &verdicts)?, name)
                        .map_err(|e| Error::tls(format!("tls setup: {e}")))?;
                    tungstenite::stream::MaybeTlsStream::Rustls(StreamOwned::new(conn, Restart(tcp)))
                } else {
                    tungstenite::stream::MaybeTlsStream::Plain(Restart(tcp))
                };
                let shaken = tungstenite::client::client_with_config(request, stream, Some(ws_config()));
                let timed_out = guard.finish();
                let (ws, _) = shaken.map_err(|e| match e {
                    // A timed-out read or write is WouldBlock to
                    // tungstenite, which reports it as a handshake to be
                    // resumed; nothing resumes it here. The guard's cut is
                    // whatever error the cut socket gave.
                    tungstenite::HandshakeError::Interrupted(_) => Error::Io(Kind::TimedOut, format!(
                        "websocket: no answer from {host}:{port} within {}s",
                        step.as_secs_f32()
                    )),
                    _ if timed_out => Error::Io(Kind::TimedOut, format!(
                        "websocket: no answer from {host}:{port} within {}s (the handshake did not end)",
                        step.as_secs_f32()
                    )),
                    tungstenite::HandshakeError::Failure(e) => ws_error(e),
                })?;
                // The stream itself blocks without a bound: the I/O thread waits
                // on the socket with `poll` and its own deadlines, and a
                // write that timed out halfway through a frame could not be
                // taken back.
                let sock = match ws.get_ref() {
                    tungstenite::stream::MaybeTlsStream::Plain(s) => Some(&s.0),
                    tungstenite::stream::MaybeTlsStream::Rustls(s) => Some(&s.get_ref().0),
                    #[allow(unreachable_patterns)]
                    _ => None,
                };
                if let Some(sock) = sock {
                    sock.set_read_timeout(None)?;
                    sock.set_write_timeout(None)?;
                }
                Inner::Ws(Box::new(ws))
            }
        };
        Ok(Self {
            inner,
            peer,
            domain: domain.to_owned(),
            verdicts,
            upgraded: false,
            truncated: false,
        })
    }

    /// A TCP candidate over a socket already connected to its host (the
    /// winner of [`race_group`]): STARTTLS's plain transport, or direct
    /// TLS's handshake begun, as [`Transport::connect_via`] makes them.
    ///
    /// # Errors
    ///
    /// [`Error::Io`] for a WebSocket candidate; the TLS setup's error.
    pub fn over(
        endpoint: &Candidate,
        tcp: TcpStream,
        domain: &str,
        trust: &TlsTrust,
        dialled: &dyn Fn(&TcpStream),
    ) -> Result<Self, Error> {
        let verdicts = Verdicts::default();
        let (peer, inner) = match endpoint {
            Candidate::StartTls { host, port } => {
                dialled(&tcp);
                ((host.clone(), *port), Inner::Plain(tcp))
            }
            Candidate::DirectTls { host, port } => {
                dialled(&tcp);
                ((host.clone(), *port), Inner::Tls(wrap_tls(tcp, domain, trust, true, &verdicts)?))
            }
            Candidate::WebSocket { .. } => return Err(Error::io(format!("{endpoint}: no TCP candidate"))),
        };
        Ok(Self { inner, peer, domain: domain.to_owned(), verdicts, upgraded: false, truncated: false })
    }

    /// The socket underneath, whatever is layered on it. `None` only while a
    /// STARTTLS upgrade is in flight.
    ///
    /// Exposed so a driver can wait on the descriptor with `poll(2)` and shut
    /// the socket down from another thread; nothing should read or write it.
    pub fn tcp(&self) -> Option<&TcpStream> {
        match &self.inner {
            Inner::Plain(s) => Some(s),
            Inner::Tls(s) => Some(&s.get_ref().0),
            Inner::Ws(ws) => match ws.get_ref() {
                tungstenite::stream::MaybeTlsStream::Plain(s) => Some(&s.0),
                tungstenite::stream::MaybeTlsStream::Rustls(s) => Some(&s.get_ref().0),
                #[allow(unreachable_patterns)]
                _ => None,
            },
            Inner::Swapping => None,
        }
    }

    /// Whether this is a WebSocket transport, which delivers whole frames and
    /// may hold more of them buffered than the socket shows as readable.
    pub fn is_websocket(&self) -> bool {
        matches!(self.inner, Inner::Ws(_))
    }

    /// Whether TLS holds decrypted bytes that a `poll(2)` on the socket would
    /// not reveal. A driver that waits on the descriptor must ask this first
    /// or it parks on a socket whose data has already arrived. A record that
    /// fails to process answers true as well: its bytes are consumed, so
    /// the socket may never be readable again, and the next read is what
    /// reports the failure.
    pub fn buffered_plaintext(&mut self) -> bool {
        match &mut self.inner {
            Inner::Tls(s) => s.conn.process_new_packets().map_or(true, |st| st.plaintext_bytes_to_read() > 0),
            _ => false,
        }
    }

    /// Bound how long a read blocks, so a caller can also flush output and
    /// release acks on a quiet connection instead of parking forever.
    pub fn set_read_timeout(&mut self, dur: Option<std::time::Duration>) -> Result<(), Error> {
        match self.tcp() {
            Some(tcp) => Ok(tcp.set_read_timeout(dur)?),
            None => Ok(()),
        }
    }

    /// End the TLS politely: close_notify (RFC 8446 §6.1), after a WebSocket's
    /// own Close frame on `wss://`, written within `within`. A plain
    /// transport has nothing to say. Failures change nothing: the socket is
    /// shut down next whatever happened.
    pub fn close_tls(&mut self, within: Duration) {
        if let Some(tcp) = self.tcp() {
            let _ = tcp.set_write_timeout(Some(within.max(Duration::from_millis(1))));
        }
        match &mut self.inner {
            Inner::Tls(tls) => {
                tls.conn.send_close_notify();
                let _ = tls.flush();
            }
            Inner::Ws(ws) => {
                let _ = ws.close(None);
                let _ = ws.flush();
                if let tungstenite::stream::MaybeTlsStream::Rustls(s) = ws.get_mut() {
                    s.conn.send_close_notify();
                    let _ = s.flush();
                }
            }
            _ => {}
        }
    }

    /// Whether the last read found the TLS connection ended without
    /// close_notify: the peer, or something on the path, cut it. The read
    /// itself answered 0, the end; what that end means is the stream's
    /// call (the XMPP footer is the stream's own close).
    pub fn truncated(&self) -> bool {
        self.truncated
    }

    /// Shut the socket down in both directions. Safe to call from another
    /// thread through a `try_clone`d handle; a blocked `read` returns at once.
    pub fn shutdown(&self) {
        if let Some(tcp) = self.tcp() {
            let _ = tcp.shutdown(std::net::Shutdown::Both);
        }
    }

    /// Whether the transport is encrypted.
    ///
    /// Read off the socket, not off the endpoint: `wss://` is TLS and `ws://`
    /// is not, and answering "a WebSocket, so encrypted" would be a lie that
    /// the host's SASL acts on, deciding whether a plaintext mechanism may be
    /// offered at all.
    pub fn is_encrypted(&self) -> bool {
        match &self.inner {
            Inner::Plain(_) => false,
            Inner::Tls(_) => true,
            Inner::Ws(ws) => !matches!(
                ws.get_ref(),
                tungstenite::stream::MaybeTlsStream::Plain(_)
            ),
            Inner::Swapping => false,
        }
    }

    /// Upgrade a plain TCP connection in place, for STARTTLS.
    pub fn upgrade_tls(&mut self, trust: &TlsTrust) -> Result<(), Error> {
        let taken = core::mem::replace(&mut self.inner, Inner::Swapping);
        let Inner::Plain(tcp) = taken else {
            self.inner = taken;
            return Err(Error::tls("transport is already encrypted"));
        };
        self.inner = Inner::Tls(wrap_tls(tcp, &self.domain, trust, false, &self.verdicts)?);
        self.upgraded = true;
        Ok(())
    }

    /// Whether this connection's certificate was accepted only by a
    /// time-limited exception, which accepts the one leaf the user was
    /// shown for its host, unverified (see
    /// [`super::certtrust::ExceptionFlag`]). Known once the handshake
    /// is done; false before it, on a plain connection, for a certificate
    /// that verified and for a pinned one.
    pub fn accepted_by_exception(&self) -> bool {
        self.verdicts.excepted.get()
    }

    /// Whether this connection's certificate was accepted by one of the
    /// user's pins after the normal verification refused it (see
    /// [`super::certtrust::PinnedFlag`]). False before the handshake, on a
    /// plain connection, and for a pinned certificate that verified anyway.
    pub fn accepted_by_pin(&self) -> bool {
        self.verdicts.pinned.get()
    }

    /// Whether the transport was TLS before the first XMPP byte (direct
    /// TLS, `wss://`), rather than plain or upgraded by STARTTLS.
    pub fn direct_tls(&self) -> bool {
        self.is_encrypted() && !self.upgraded
    }

    /// Complete a pending TLS handshake now rather than on the first read
    /// or write, within `timeout` as a whole (each read and write given
    /// what is left of it): for the SRV walk, which moves to the next target
    /// when this one cannot finish TLS. Nothing to do on a plain transport
    /// or a finished handshake.
    ///
    /// The error says whether the verifier refused the certificate
    /// ([`HandshakeError::refused`]): that is a verdict on the domain, not
    /// on one target, and the walk stops on it.
    pub fn finish_handshake(&mut self, timeout: Duration) -> Result<(), HandshakeError> {
        let Inner::Tls(tls) = &mut self.inner else { return Ok(()) };
        let (host, port) = (&self.peer.0, self.peer.1);
        let io = |e: std::io::Error| HandshakeError { error: Error::tls(format!("TLS with {host}:{port}: {e}")), refused: false };
        // rustls drives the whole handshake inside one complete_io, read
        // after read: a per-read timeout let a peer answering a byte at a
        // time hold it for ever. Each read and write here gets the rest of
        // the step, and none starts once it is spent.
        let deadline = std::time::Instant::now() + timeout;
        while tls.conn.is_handshaking() {
            let mut sock = DeadlineIo { sock: &mut tls.sock.0, deadline };
            let e = match tls.conn.complete_io(&mut sock) {
                Ok((0, 0)) => std::io::Error::from(std::io::ErrorKind::UnexpectedEof),
                Ok(_) => continue,
                Err(e) => e,
            };
            let refused = e
                .get_ref()
                .and_then(|i| i.downcast_ref::<rustls::Error>())
                .is_some_and(|r| matches!(r, rustls::Error::InvalidCertificate(_)));
            let error = match e.kind() {
                std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut => {
                    Error::Io(Kind::TimedOut, format!("TLS with {host}:{port}: no answer within {}s", timeout.as_secs()))
                }
                std::io::ErrorKind::UnexpectedEof => {
                    Error::tls(format!("TLS with {host}:{port}: the server closed during the handshake"))
                }
                _ => Error::tls(format!("TLS with {host}:{port}: {e}")),
            };
            return Err(HandshakeError { error, refused });
        }
        // The stream itself waits with `poll` and the I/O thread's deadlines.
        tls.sock.0.set_read_timeout(None).map_err(io)?;
        tls.sock.0.set_write_timeout(None).map_err(io)?;
        Ok(())
    }

    /// The rustls connection under this transport: direct TLS, STARTTLS
    /// once upgraded, or `wss://`.
    fn tls_conn(&self) -> Option<&ClientConnection> {
        match &self.inner {
            Inner::Tls(tls) => Some(&tls.conn),
            Inner::Ws(ws) => match ws.get_ref() {
                tungstenite::stream::MaybeTlsStream::Rustls(s) => Some(&s.conn),
                _ => None,
            },
            _ => None,
        }
    }

    /// What this transport is: its kind, the host and port dialled, and,
    /// once the TLS handshake is done, the protocol version and cipher
    /// suite.
    pub fn link(&self) -> LinkInfo {
        let mut l = LinkInfo {
            transport: if self.is_websocket() { "websocket" } else { "tcp" },
            host: self.peer.0.clone(),
            port: self.peer.1,
            ..LinkInfo::default()
        };
        if let Some(conn) = self.tls_conn().filter(|c| !c.is_handshaking()) {
            l.tls_version = match conn.protocol_version() {
                Some(rustls::ProtocolVersion::TLSv1_3) => "TLSv1.3".into(),
                Some(rustls::ProtocolVersion::TLSv1_2) => "TLSv1.2".into(),
                Some(v) => format!("{v:?}"),
                None => String::new(),
            };
            l.cipher = conn.negotiated_cipher_suite().map(|s| format!("{:?}", s.suite())).unwrap_or_default();
        }
        l
    }

    /// The exporter of a TLS 1.2 connection, which
    /// [`Self::tls_exporter`] leaves out. Only an `HT-SHA-256-EXPR` FAST
    /// token issued earlier is presented with it, as alpha1 presented every
    /// one: without it a device holding just the token loses the account on
    /// a server that exports under TLS 1.2. `None` under TLS 1.3 (the
    /// channel binding has it), on a plain connection or before the
    /// handshake.
    ///
    /// It is a binding at all only under the extended master secret (RFC
    /// 9266 §4.2, RFC 7627), which [`tls_config`] requires of every
    /// connection it makes (`require_ems`): a TLS 1.2 server that declines
    /// the extension gets no connection, not an exporter that two
    /// connections could share. A transport built on another config would
    /// have to make the same promise.
    pub fn tls12_exporter(&self) -> Option<Vec<u8>> {
        let conn = self.tls_conn()?;
        if conn.is_handshaking() || conn.protocol_version() != Some(rustls::ProtocolVersion::TLSv1_2) {
            return None;
        }
        // RFC 9266 §2's context is a zero-length string: RFC 5705's form
        // with a context, which under TLS 1.2 differs from the one without
        // (`None`) and is what the servers compute (OpenSSL's
        // `use_context = 1`).
        let mut out = [0u8; 32];
        conn.export_keying_material(&mut out, b"EXPORTER-Channel-Binding", Some(&[])).ok()?;
        Some(out.to_vec())
    }

    /// RFC 5929 `tls-server-end-point`: the server certificate's hash (see
    /// [`super::certtrust::tls_server_end_point`]), what `HT-SHA-256-ENDP`
    /// binds a FAST token to. Unlike the exporter it holds under TLS 1.2
    /// too. `None` on a plain connection, before the handshake, or for a
    /// certificate signed with a hash it does not know.
    pub fn tls_server_end_point(&self) -> Option<Vec<u8>> {
        let conn = self.tls_conn()?;
        let leaf = conn.peer_certificates()?.first()?;
        super::certtrust::tls_server_end_point(leaf)
    }

    /// RFC 9266 `tls-exporter` of a finished TLS 1.3 handshake, for
    /// `SCRAM-*-PLUS` and `HT-SHA-256-EXPR`. Only under TLS 1.3: RFC 9266
    /// §4.2 allows the exporter over TLS 1.2 only with the extended master
    /// secret, which [`Self::tls12_exporter`] gives separately. `None` under
    /// TLS 1.2, on a plain connection or before the handshake.
    pub fn tls_exporter(&self) -> Option<Vec<u8>> {
        let conn = self.tls_conn().filter(|c| !c.is_handshaking())?;
        if conn.protocol_version() != Some(rustls::ProtocolVersion::TLSv1_3) {
            return None;
        }
        let mut out = [0u8; 32];
        conn.export_keying_material(&mut out, b"EXPORTER-Channel-Binding", None).ok()?;
        Some(out.to_vec())
    }

    /// The server's leaf certificate, DER, once the handshake is done.
    pub fn peer_certificate(&self) -> Option<Vec<u8>> {
        let conn = self.tls_conn()?;
        Some(conn.peer_certificates()?.first()?.as_ref().to_vec())
    }

    /// Read some bytes. For WebSocket this is one frame's payload.
    ///
    /// The count is of progress, not of bytes appended: zero means the peer
    /// has gone, anything else means the socket moved, and `buf` may then
    /// have grown by nothing: over a WebSocket that is a control frame (see
    /// `read_ws_frame`).
    pub fn read(&mut self, buf: &mut Vec<u8>) -> Result<usize, Error> {
        match &mut self.inner {
            Inner::Tls(s) => match read_into(&mut **s, buf) {
                Err(Error::Io(_, m)) if m == TRUNCATED => {
                    self.truncated = true;
                    Ok(0)
                }
                r => r,
            },
            Inner::Plain(s) => read_into(s, buf),
            Inner::Ws(ws) => read_ws_frame(ws, buf),
            Inner::Swapping => Err(Error::io("transport mid-upgrade")),
        }
    }

    /// Write bytes. For WebSocket the bytes must be exactly one element (RFC
    /// 7395 delivers one complete element per frame).
    pub fn write_all(&mut self, bytes: &[u8]) -> Result<(), Error> {
        write_raw(&mut self.inner, bytes)
    }
}

/// Why [`Transport::finish_handshake`] failed.
#[derive(Debug)]
pub struct HandshakeError {
    /// What went wrong, for the log and the report.
    pub error: Error,
    /// The verifier refused the certificate.
    pub refused: bool,
}

/// A WebSocket failure: an I/O error keeps its kind, anything else is
/// the socket's.
fn ws_error(e: tungstenite::Error) -> Error {
    match e {
        tungstenite::Error::Io(e) => Error::Io(kind_of(&e), format!("websocket: {e}")),
        tungstenite::Error::Tls(e) => Error::tls(format!("websocket: {e}")),
        e => Error::io(format!("websocket: {e}")),
    }
}

/// One WebSocket frame, sorted by what it is rather than what it carries.
///
/// Only Text and Binary frames are the XMPP stream (RFC 7395 §3.3). tungstenite
/// hands the control frames to the caller as well, and `Message::into_data`
/// yields their payload -- a Ping's, a Pong's, or the *reason text* of a
/// Close -- which is not XML and must not reach the parser. Worse, the usual
/// keepalive Ping has an empty payload, and an empty read is this crate's
/// end-of-stream, so a server that pings (ejabberd does, on a timer) turned
/// the native WebSocket transport into a reconnect loop with the ping
/// interval as its period.
///
/// A control frame is therefore reported as progress that appended nothing
/// ([`Transport::read`]'s convention): the count says "the socket moved",
/// `buf` says what arrived. Zero stays reserved for the peer going away. An empty Text frame gets the same floor, so the
/// two never collide.
///
/// The Pong that answers a Ping is queued by tungstenite and only written on
/// its next read or write. The I/O thread reads only when poll says the socket is
/// readable, so a queued Pong could otherwise wait behind a silent server
/// until its keepalive gave up on us; hence the explicit flush here.
///
/// The browser's stream (`stream::browser`) is untouched by all this: a browser
/// WebSocket answers pings itself and delivers only messages and `close`.
fn read_ws_frame(
    ws: &mut tungstenite::WebSocket<WsStream>,
    buf: &mut Vec<u8>,
) -> Result<usize, Error> {
    use tungstenite::Message;
    match ws.read() {
        Ok(Message::Text(t)) => {
            buf.extend_from_slice(t.as_bytes());
            Ok(t.len().max(1))
        }
        Ok(Message::Binary(b)) => {
            buf.extend_from_slice(&b);
            Ok(b.len().max(1))
        }
        Ok(Message::Ping(_)) => match ws.flush() {
            Ok(()) => Ok(1),
            Err(tungstenite::Error::Io(e)) => Err(e.into()),
            Err(tungstenite::Error::ConnectionClosed)
            | Err(tungstenite::Error::AlreadyClosed) => Ok(0),
            Err(e) => Err(ws_error(e)),
        },
        Ok(Message::Pong(_) | Message::Frame(_)) => Ok(1),
        // Our own Close in answer is queued; writing it completes the closing
        // handshake for a peer that waits for one, and failing to (the peer
        // may already be gone) changes nothing about what we report.
        Ok(Message::Close(_)) => {
            let _ = ws.flush();
            Ok(0)
        }
        Err(tungstenite::Error::Io(e)) => Err(e.into()),
        Err(tungstenite::Error::ConnectionClosed) | Err(tungstenite::Error::AlreadyClosed) => {
            Ok(0)
        }
        Err(e) => Err(ws_error(e)),
    }
}

fn write_raw(inner: &mut Inner, bytes: &[u8]) -> Result<(), Error> {
    match inner {
        Inner::Plain(s) => Ok(s.write_all(bytes)?),
        Inner::Tls(s) => Ok(s.write_all(bytes)?),
        Inner::Ws(ws) => {
            let text = String::from_utf8_lossy(bytes).into_owned();
            ws.send(tungstenite::Message::Text(text.into()))
                .map_err(ws_error)
        }
        Inner::Swapping => Err(Error::io("transport mid-upgrade")),
    }
}

/// What [`read_into`] answers for a TLS connection that ended without
/// close_notify, which [`Transport::read`] turns into the end with
/// [`Transport::truncated`] set.
const TRUNCATED: &str = "the connection ended without close_notify (truncated)";

fn read_into<R: Read>(r: &mut R, buf: &mut Vec<u8>) -> Result<usize, Error> {
    let mut chunk = [0u8; 8192];
    let n = match r.read(&mut chunk) {
        Ok(n) => n,
        // rustls reports a TCP close without a TLS close_notify as
        // UnexpectedEof, with a manual URL in the text. It is the end of
        // the connection either way; whether it is a clean one is the
        // stream's to say: after the server's XMPP footer, the stream's own
        // close, servers and middleboxes skip close_notify all the time,
        // and before it the stream was cut (ffi::net::tls reports the same case
        // as truncation).
        Err(e) if e.kind() == std::io::ErrorKind::UnexpectedEof => return Err(Error::Io(Kind::Io, TRUNCATED.into())),
        // A signal that interrupted the read (EINTR: a plain socket under a
        // read timeout, which SA_RESTART does not restart) is
        // [`Error::Timeout`], nothing read: the caller reads again within
        // its own deadline.
        Err(e) => return Err(e.into()),
    };
    buf.extend_from_slice(&chunk[..n]);
    Ok(n)
}

/// A socket whose every read and write is given what is left until
/// `deadline`, and refused once it has passed: what bounds a handshake
/// rustls drives in one call by the step as a whole. A read or write a
/// signal interrupts (EINTR, which a socket timeout gets whatever
/// SA_RESTART says, signal(7)) is made again with what is left: it failed
/// the handshake, and rustls cannot resume one after an error.
struct DeadlineIo<'a, S = TcpStream> {
    sock: &'a mut S,
    deadline: std::time::Instant,
}

/// What [`DeadlineIo`] needs of its socket: the two timeouts, set before
/// each read and write. A trait so that a test can hand it a socket that
/// misbehaves.
trait Bounded: Read + Write {
    fn bound_reads(&self, d: Duration) -> std::io::Result<()>;
    fn bound_writes(&self, d: Duration) -> std::io::Result<()>;
}

impl Bounded for TcpStream {
    fn bound_reads(&self, d: Duration) -> std::io::Result<()> {
        self.set_read_timeout(Some(d))
    }

    fn bound_writes(&self, d: Duration) -> std::io::Result<()> {
        self.set_write_timeout(Some(d))
    }
}

impl<S> DeadlineIo<'_, S> {
    fn left(&self) -> std::io::Result<Duration> {
        let left = self.deadline.saturating_duration_since(std::time::Instant::now());
        if left.is_zero() {
            return Err(std::io::Error::from(std::io::ErrorKind::TimedOut));
        }
        Ok(left)
    }
}

impl<S: Bounded> Read for DeadlineIo<'_, S> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        loop {
            let left = self.left()?;
            self.sock.bound_reads(left)?;
            match self.sock.read(buf) {
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                r => return r,
            }
        }
    }
}

impl<S: Bounded> Write for DeadlineIo<'_, S> {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        loop {
            let left = self.left()?;
            self.sock.bound_writes(left)?;
            match self.sock.write(buf) {
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                r => return r,
            }
        }
    }

    fn flush(&mut self) -> std::io::Result<()> {
        restarting(|| self.sock.flush())
    }
}

/// `op`, made again for as long as a signal interrupts it (EINTR) before
/// anything moved.
fn restarting<T>(mut op: impl FnMut() -> std::io::Result<T>) -> std::io::Result<T> {
    loop {
        match op() {
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            r => return r,
        }
    }
}

/// The socket under TLS and under a WebSocket, its reads and writes made
/// again when a signal interrupts them (EINTR): rustls and tungstenite hand
/// an interruption up as a failure (a WebSocket handshake cannot even be
/// resumed after one), and Android's runtime interrupts system calls all
/// the time. Only where nothing counts down a deadline of its own: what is
/// read or written through it is non-blocking (the I/O thread's) or cut
/// from outside at its bound (the WebSocket handshake's [`StepGuard`], the
/// polite close's timer); the TLS handshake, which counts down its step,
/// goes to the socket through [`DeadlineIo`] instead.
#[derive(Debug)]
pub(crate) struct Restart<S>(pub(crate) S);

impl<S: Read> Read for Restart<S> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        restarting(|| self.0.read(buf))
    }
}

impl<S: Write> Write for Restart<S> {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        restarting(|| self.0.write(buf))
    }

    fn flush(&mut self) -> std::io::Result<()> {
        restarting(|| self.0.flush())
    }
}

/// Cuts a socket at a deadline from a thread of its own, unless
/// [`StepGuard::finish`] came first: the bound of a handshake that a
/// library drives to its end inside one call (tungstenite's), where no
/// read can be given the rest of the step.
pub(crate) struct StepGuard {
    state: Arc<(std::sync::Mutex<(bool, bool)>, std::sync::Condvar)>,
}

impl StepGuard {
    pub(crate) fn new(tcp: &TcpStream, deadline: std::time::Instant) -> StepGuard {
        // (finished, fired)
        let state = Arc::new((std::sync::Mutex::new((false, false)), std::sync::Condvar::new()));
        if let Ok(sock) = tcp.try_clone() {
            let st = state.clone();
            let _ = std::thread::Builder::new().name("tacky-step".into()).spawn(move || {
                let (lock, cv) = &*st;
                let mut g = lock.lock().unwrap_or_else(|e| e.into_inner());
                while !g.0 {
                    let left = deadline.saturating_duration_since(std::time::Instant::now());
                    if left.is_zero() {
                        g.1 = true;
                        let _ = sock.shutdown(std::net::Shutdown::Both);
                        return;
                    }
                    g = cv.wait_timeout(g, left).map(|(g, _)| g).unwrap_or_else(|e| e.into_inner().0);
                }
            });
        }
        StepGuard { state }
    }

    /// The guarded call returned: stand down, and say whether the deadline
    /// had cut the socket first.
    pub(crate) fn finish(&self) -> bool {
        let (lock, cv) = &*self.state;
        let mut g = lock.lock().unwrap_or_else(|e| e.into_inner());
        g.0 = true;
        cv.notify_all();
        g.1
    }
}

impl Drop for StepGuard {
    fn drop(&mut self) {
        self.finish();
    }
}

#[cfg(test)]
mod tests {
    use super::{roots_from_dir, TlsTrust};

    const ONE: &str = "-----BEGIN CERTIFICATE-----\nAAECAwQF\nBgcI\n-----END CERTIFICATE-----\n";

    #[test]
    fn pem_blocks_become_der_roots() {
        let trust = TlsTrust::from_pem(&format!("# a comment\n{ONE}{ONE}")).unwrap();
        assert_eq!(trust.extra_roots.len(), 2);
        assert_eq!(trust.extra_roots[0], vec![0, 1, 2, 3, 4, 5, 6, 7, 8]);
        assert!(!trust.is_native_only());
    }

    // A directory in the shape of Android's system store: hash-named files,
    // each a certificate with its text dump after it; anything else in the
    // directory is passed over, and a directory that is not there is empty.
    #[test]
    fn a_directory_of_pem_files_is_read_the_way_android_keeps_its_store() {
        let dir = std::env::temp_dir().join(format!("axs-roots-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("sub")).unwrap();
        std::fs::write(
            dir.join("3513523f.0"),
            format!("{ONE}SHA1 Fingerprint=00:11
Certificate:
    Data:
        Version: 3
"),
        )
        .unwrap();
        std::fs::write(dir.join("5ad8a5d6.0"), format!("{ONE}{ONE}")).unwrap();
        std::fs::write(dir.join("README"), "not a certificate
").unwrap();
        std::fs::write(dir.join("broken.0"), "-----BEGIN CERTIFICATE-----
AAAA
").unwrap();
        let roots = roots_from_dir(&dir);
        assert_eq!(roots.len(), 3);
        assert_eq!(roots[0], vec![0, 1, 2, 3, 4, 5, 6, 7, 8]);
        assert!(roots_from_dir(&dir.join("missing")).is_empty());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_text_with_no_certificate_is_refused() {
        assert!(TlsTrust::from_pem("-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n").is_err());
        assert!(TlsTrust::from_pem("").is_err());
        assert!(TlsTrust::from_pem("-----BEGIN CERTIFICATE-----\nAAAA\n").is_err());
        assert!(TlsTrust::from_pem("-----BEGIN CERTIFICATE-----\n!!!!\n-----END CERTIFICATE-----\n").is_err());
    }
}

/// The transport's refusals and edge states: the ones a live connection
/// reaches only by accident (a read in the middle of a STARTTLS swap),
/// dial refusals that need no network, and
/// the WebSocket frames other than Text a server may send.
#[cfg(test)]
mod cov_tests {
    use super::{ALPN_XMPP_CLIENT, Candidate, Inner, TlsTrust, Transport, android_roots, roots_from_dir, tls_config, wrap_tls};
    use crate::stream::error::{Error, Kind};
    use std::io::Read;
    use std::net::{TcpListener, TcpStream};
    use std::time::Duration;

    fn transport(inner: Inner) -> Transport {
        Transport {
            inner,
            domain: "localhost".into(),
            peer: ("localhost".into(), 0),
            verdicts: Default::default(),
            upgraded: false,
            truncated: false,
        }
    }

    /// A connected loopback pair: the client end, and the server end the
    /// test reads to see what the client did.
    fn tcp_pair() -> (TcpStream, TcpStream) {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let c = TcpStream::connect(l.local_addr().unwrap()).unwrap();
        let (s, _) = l.accept().unwrap();
        (c, s)
    }

    fn io_msg(r: Result<impl core::fmt::Debug, Error>) -> String {
        let text = format!("{r:?}");
        let Err(Error::Io(_, m)) = r else { panic!("expected an io error, got {text}") };
        m
    }

    /// A target the server named is dialled on the public internet only:
    /// with `public_only` a host whose addresses are this machine's (or
    /// the LAN's) is not connected to at all and fails as a resolve; the
    /// same dial without it connects (audit 2026-12-07 B6).
    #[test]
    fn public_only_dials_no_loopback_or_private_address() {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        l.set_nonblocking(true).unwrap();
        let step = std::time::Duration::from_secs(5);
        let c = Candidate::StartTls { host: "127.0.0.1".into(), port };
        let dial = |public_only: bool| {
            Transport::connect_via(&c, "example.org", &TlsTrust::native(), None, public_only, &|_| (), &|_| (), step, &|| false)
        };
        let r = dial(true);
        assert!(matches!(&r, Err(Error::Io(Kind::Resolve, m)) if m.contains("no public address")), "{:?}", r.map(|_| ()));
        assert!(l.accept().is_err(), "nothing connected");
        for host in ["10.0.0.1", "192.168.1.1", "169.254.1.1", "::1", "fd00::1", "fe80::1"] {
            let c = Candidate::DirectTls { host: host.into(), port: 5223 };
            let r = Transport::connect_via(&c, "example.org", &TlsTrust::native(), None, true, &|_| (), &|_| (), step, &|| false);
            assert!(matches!(&r, Err(Error::Io(Kind::Resolve, _))), "{host}: {:?}", r.map(|_| ()));
        }
        dial(false).unwrap();
    }

    #[test]
    fn the_debug_form_names_the_layer() {
        let (c, _s) = tcp_pair();
        let t = transport(Inner::Plain(c));
        assert_eq!(format!("{t:?}"), "Transport { kind: \"plain\" }");
        assert_eq!(format!("{:?}", transport(Inner::Swapping)), "Transport { kind: \"swapping\" }");
        let (c, _s) = tcp_pair();
        let tls = wrap_tls(c, "localhost", &TlsTrust::native(), false, &Default::default()).unwrap();
        assert!(format!("{:?}", transport(Inner::Tls(tls))).contains("\"tls\""));
    }

    /// XEP-0368 direct TLS says `xmpp-client` in its ClientHello's ALPN, so
    /// a 443 multiplexer routes it to the XMPP server; it said nothing, and
    /// such an endpoint handed the stream to HTTPS. STARTTLS still says
    /// nothing.
    #[test]
    fn direct_tls_offers_the_xmpp_client_alpn_and_starttls_does_not() {
        let hello = |direct: bool| {
            let (c, mut s) = tcp_pair();
            let mut tls = wrap_tls(c, "localhost", &TlsTrust::native(), direct, &Default::default()).unwrap();
            tls.conn.write_tls(&mut tls.sock).unwrap();
            s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
            let mut buf = vec![0u8; 4096];
            let n = s.read(&mut buf).unwrap();
            buf.truncate(n);
            buf
        };
        let has = |b: &[u8]| b.windows(ALPN_XMPP_CLIENT.len()).any(|w| w == ALPN_XMPP_CLIENT);
        assert!(has(&hello(true)), "no xmpp-client in the direct TLS ClientHello");
        assert!(!has(&hello(false)), "STARTTLS offered an ALPN");
    }

    #[test]
    fn mid_upgrade_the_transport_has_no_socket_and_refuses_io() {
        let mut t = transport(Inner::Swapping);
        assert!(t.tcp().is_none());
        assert!(!t.is_encrypted());
        assert!(!t.buffered_plaintext());
        // Nothing to bound or to shut: both are no-ops, not failures.
        t.set_read_timeout(Some(Duration::from_millis(1))).unwrap();
        t.shutdown();
        assert_eq!(io_msg(t.read(&mut Vec::new())), "transport mid-upgrade");
        assert_eq!(io_msg(t.write_all(b"<x/>")), "transport mid-upgrade");
        assert!(t.tls_exporter().is_none());
    }

    /// A record that fails to process has been consumed from the socket,
    /// which may never be readable again: buffered_plaintext answers true
    /// so the I/O thread reads, and the read reports the failure, rather
    /// than park in poll(2) on a socket with nothing more to say.
    #[test]
    fn a_record_that_fails_to_process_is_not_hidden_from_the_reader() {
        let (c, _s) = tcp_pair();
        let mut tls = wrap_tls(c, "localhost", &TlsTrust::native(), false, &Default::default()).unwrap();
        let mut garbage: &[u8] = b"\x16\x03\x03\x00\x05\x02\x00\x00\x01\xff";
        tls.conn.read_tls(&mut garbage).unwrap();
        let mut t = transport(Inner::Tls(tls));
        assert!(t.buffered_plaintext(), "the failure was hidden");
        // The failure sticks: the read reports it (bounded, should it wait).
        t.set_read_timeout(Some(Duration::from_millis(300))).unwrap();
        let r = t.read(&mut Vec::new());
        assert!(matches!(&r, Err(Error::Io(..))), "{r:?}");
    }

    #[test]
    fn upgrading_a_transport_that_is_not_plain_is_refused_and_leaves_it_as_it_was() {
        let mut t = transport(Inner::Swapping);
        let r = t.upgrade_tls(&TlsTrust::native());
        assert!(matches!(&r, Err(Error::Io(Kind::Tls, m)) if m == "transport is already encrypted"), "{r:?}");
        assert!(matches!(t.inner, Inner::Swapping));

        let (c, _s) = tcp_pair();
        let mut t = transport(Inner::Plain(c));
        t.upgrade_tls(&TlsTrust::native()).unwrap();
        assert!(t.is_encrypted());
        assert!(matches!(t.upgrade_tls(&TlsTrust::native()), Err(Error::Io(Kind::Tls, _))));
        assert!(t.is_encrypted() && t.tcp().is_some());
    }

    #[test]
    fn shutdown_ends_the_socket_for_the_peer_and_bounded_reads_time_out() {
        let (c, mut s) = tcp_pair();
        let mut t = transport(Inner::Plain(c));
        t.set_read_timeout(Some(Duration::from_millis(20))).unwrap();
        assert!(matches!(t.read(&mut Vec::new()), Err(Error::Timeout)));
        t.write_all(b"<x/>").unwrap();
        t.shutdown();
        let mut got = Vec::new();
        s.read_to_end(&mut got).unwrap();
        assert_eq!(got, b"<x/>", "what was written arrives, then the end");
        assert_eq!(t.read(&mut Vec::new()).unwrap(), 0, "our own read end is shut too");
    }

    /// The platform's roots are read once per process, not per connection:
    /// every dial and every HTTPS request through `ffi::net::tls` builds its
    /// config from the one parsed store, extra anchors added to a copy.
    /// RFC 9266 §4.2: the TLS 1.2 exporter binds the channel only under
    /// the extended master secret, which rustls offers but by default does
    /// not insist on. `tls12_exporter` presents a held `-EXPR` token with
    /// that exporter, so the config it comes from must refuse a 1.2
    /// handshake without the extension.
    #[test]
    fn the_client_config_requires_the_extended_master_secret() {
        let config = tls_config(&TlsTrust::native()).unwrap();
        assert!(config.require_ems, "a TLS 1.2 exporter without EMS is not a channel binding");
        // Not an accident of the builder: rustls settles for less unless told.
        let default = rustls::ClientConfig::builder()
            .with_root_certificates(rustls::RootCertStore::empty())
            .with_no_client_auth();
        assert!(!default.require_ems);
    }

    /// RFC 9266 §2: the exporter's context is a zero-length string, given,
    /// not absent. Under TLS 1.2 RFC 5705's two forms differ (the provided
    /// context adds its length to the PRF seed), and the servers compute
    /// the provided one (ejabberd's fast_tls, OpenSSL `use_context = 1`):
    /// the client's TLS 1.2 exporter is the server's with `Some(&[])`.
    #[test]
    fn the_tls12_exporter_is_the_one_with_an_empty_context() {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        let mut params = rcgen::CertificateParams::new(vec!["localhost".to_string()]).unwrap();
        params.subject_alt_names.push(rcgen::SanType::IpAddress("127.0.0.1".parse().unwrap()));
        let key = rcgen::KeyPair::generate().unwrap();
        let cert = params.self_signed(&key).unwrap();
        let cfg = std::sync::Arc::new(
            rustls::ServerConfig::builder_with_protocol_versions(&[&rustls::version::TLS12])
                .with_no_client_auth()
                .with_single_cert(
                    vec![cert.der().clone()],
                    rustls::pki_types::PrivateKeyDer::try_from(key.serialize_der()).unwrap(),
                )
                .unwrap(),
        );
        let (tx, rx) = std::sync::mpsc::channel();
        let h = std::thread::spawn(move || {
            let (mut s, _) = l.accept().unwrap();
            let mut conn = rustls::ServerConnection::new(cfg).unwrap();
            while conn.is_handshaking() {
                conn.complete_io(&mut s).unwrap();
            }
            let label = b"EXPORTER-Channel-Binding";
            let (mut empty, mut absent) = ([0u8; 32], [0u8; 32]);
            conn.export_keying_material(&mut empty, label, Some(&[])).unwrap();
            conn.export_keying_material(&mut absent, label, None).unwrap();
            tx.send((empty, absent)).unwrap();
            let _ = s.read(&mut [0u8; 1]);
        });
        let trust = TlsTrust { extra_roots: vec![cert.der().to_vec()], ..Default::default() };
        let mut t = Transport::connect(&Candidate::DirectTls { host: "127.0.0.1".into(), port }, "localhost", &trust, &|_| ())
            .unwrap_or_else(|e| panic!("{e}"));
        t.finish_handshake(Duration::from_secs(10)).unwrap_or_else(|e| panic!("{}", e.error));
        assert_eq!(t.link().tls_version, "TLSv1.2");
        assert!(t.tls_exporter().is_none(), "kind 1 is TLS 1.3's");
        let (empty, absent) = rx.recv().unwrap();
        assert_ne!(empty, absent, "the two RFC 5705 forms differ under TLS 1.2");
        assert_eq!(t.tls12_exporter().unwrap(), empty.to_vec());
        t.shutdown();
        h.join().unwrap();
    }

    #[test]
    fn the_platform_roots_are_loaded_once_for_every_config() {
        let (c, _s) = tcp_pair();
        drop(wrap_tls(c, "localhost", &TlsTrust::native(), true, &Default::default()).unwrap());
        let base = tls_config(&TlsTrust::native()).unwrap();
        for _ in 0..3 {
            let _ = tls_config(&TlsTrust::native()).unwrap();
        }
        assert_eq!(super::PLATFORM_LOADS.load(std::sync::atomic::Ordering::SeqCst), 1);
        let _ = base;
    }

    #[test]
    fn a_websocket_url_that_is_not_ws_or_wss_is_refused_before_dialling() {
        let traced = std::sync::Mutex::new(Vec::new());
        let r = Transport::connect(
            &Candidate::WebSocket { url: "http://127.0.0.1:1/xmpp-websocket".into() },
            "example.test",
            &TlsTrust::native(),
            &|l| traced.lock().unwrap().push(l),
        );
        let m = io_msg(r);
        assert!(m.contains("is not ws or wss"), "{m}");
        assert!(traced.lock().unwrap().is_empty(), "nothing was resolved or dialled");
    }

    #[test]
    fn a_file_that_is_not_text_in_a_roots_directory_is_passed_over() {
        let dir = std::env::temp_dir().join(format!("axs-roots-bin-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("0.bin"), [0xff, 0xfe, 0x00, 0x80]).unwrap();
        std::fs::write(
            dir.join("1.pem"),
            "-----BEGIN CERTIFICATE-----\nAAECAwQF\n-----END CERTIFICATE-----\n",
        )
        .unwrap();
        let roots = roots_from_dir(&dir);
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(roots, vec![vec![0, 1, 2, 3, 4, 5]]);
    }

    /// Android's system roots: the APEX store alone when it holds any (the
    /// /system copy may still carry a root it dropped), /system without
    /// it, and never a root the user turned off (its copy in
    /// cacerts-removed).
    #[test]
    fn android_roots_are_the_apex_store_alone_less_what_the_user_turned_off() {
        let base = std::env::temp_dir().join(format!("axs-android-roots-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let (apex, system, removed) = (base.join("apex"), base.join("system"), base.join("removed"));
        for d in [&apex, &system, &removed] {
            std::fs::create_dir_all(d).unwrap();
        }
        let pem = |b64: &str| format!("-----BEGIN CERTIFICATE-----\n{b64}\n-----END CERTIFICATE-----\n");
        std::fs::write(apex.join("a.0"), pem("AAECAwQF")).unwrap();
        std::fs::write(apex.join("b.0"), pem("BgcICQoL")).unwrap();
        std::fs::write(system.join("a.0"), pem("AAECAwQF")).unwrap();
        std::fs::write(system.join("dropped.0"), pem("DA0ODxAR")).unwrap();
        assert_eq!(android_roots(&apex, &system, &removed), vec![vec![0, 1, 2, 3, 4, 5], vec![6, 7, 8, 9, 10, 11]]);
        std::fs::write(removed.join("b.0"), pem("BgcICQoL")).unwrap();
        assert_eq!(android_roots(&apex, &system, &removed), vec![vec![0, 1, 2, 3, 4, 5]], "turned off");
        let none = base.join("no-apex");
        assert_eq!(
            android_roots(&none, &system, &base.join("no-removed")),
            vec![vec![0, 1, 2, 3, 4, 5], vec![12, 13, 14, 15, 16, 17]],
            "before Android 14"
        );
        std::fs::remove_dir_all(&base).unwrap();
    }

    /// Run in a child process whose environment points the native store at
    /// nothing (rustls-native-certs reads only SSL_CERT_FILE/SSL_CERT_DIR
    /// when either is set); ignored when run directly.
    #[test]
    #[ignore = "run by no_trusted_roots_at_all_is_an_error_not_a_silent_handshake_failure"]
    fn child_tls_config_with_an_empty_native_store() {
        let r = tls_config(&TlsTrust::native()).map(|_| "a config that trusts nothing was built");
        assert!(matches!(&r, Err(Error::Io(Kind::Tls, m)) if m == "no trusted root certificates found"), "{r:?}");
    }

    /// Run in a child process whose SSL_CERT_FILE names a file not there
    /// yet: the first config finds no roots, and once the file holds one the
    /// next config is built from it, without a restart.
    #[test]
    #[ignore = "run by roots_that_appear_after_an_empty_load_are_used_without_a_restart"]
    fn child_roots_appear_after_an_empty_load() {
        let file = std::path::PathBuf::from(std::env::var_os("SSL_CERT_FILE").unwrap());
        let r = tls_config(&TlsTrust::native()).map(|_| "built");
        assert!(matches!(&r, Err(Error::Io(Kind::Tls, m)) if m == "no trusted root certificates found"), "{r:?}");
        let key = rcgen::KeyPair::generate().unwrap();
        let cert = rcgen::CertificateParams::new(vec!["roots.example".to_string()]).unwrap().self_signed(&key).unwrap();
        use base64::Engine as _;
        let b64 = base64::engine::general_purpose::STANDARD.encode(cert.der());
        let body: Vec<&str> = b64.as_bytes().chunks(64).map(|c| std::str::from_utf8(c).unwrap()).collect();
        let pem = format!("-----BEGIN CERTIFICATE-----\n{}\n-----END CERTIFICATE-----\n", body.join("\n"));
        std::fs::write(&file, pem).unwrap();
        assert!(tls_config(&TlsTrust::native()).is_ok(), "the root written since is used");
        assert!(tls_config(&TlsTrust::native()).is_ok());
        assert_eq!(super::PLATFORM_LOADS.load(std::sync::atomic::Ordering::SeqCst), 2, "kept once it was not empty");
    }

    #[test]
    fn roots_that_appear_after_an_empty_load_are_used_without_a_restart() {
        let dir = std::env::temp_dir().join(format!("axs-late-roots-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let st = std::process::Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "stream::transport::cov_tests::child_roots_appear_after_an_empty_load",
                "--ignored",
                "--test-threads=1",
            ])
            .env("SSL_CERT_FILE", dir.join("roots.pem"))
            .env("SSL_CERT_DIR", dir.join("none"))
            .status()
            .unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
        assert!(st.success(), "the child's assertion failed: {st:?}");
    }

    #[test]
    fn no_trusted_roots_at_all_is_an_error_not_a_silent_handshake_failure() {
        let missing = std::env::temp_dir().join(format!("axs-no-roots-{}", std::process::id()));
        let st = std::process::Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "stream::transport::cov_tests::child_tls_config_with_an_empty_native_store",
                "--ignored",
                "--test-threads=1",
            ])
            .env("SSL_CERT_FILE", missing.join("none.pem"))
            .env("SSL_CERT_DIR", &missing)
            .status()
            .unwrap();
        assert!(st.success(), "the child's assertion failed: {st:?}");
    }

    // -- WebSocket frames -------------------------------------------------

    type ServerWs = tungstenite::WebSocket<TcpStream>;

    /// A `ws://` server on loopback that accepts one client (answering the
    /// `xmpp` subprotocol) and hands the socket to `script`.
    fn ws_server(script: impl FnOnce(&mut ServerWs) + Send + 'static) -> (String, std::thread::JoinHandle<()>) {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("ws://127.0.0.1:{}/xmpp-websocket", l.local_addr().unwrap().port());
        let h = std::thread::spawn(move || {
            let (s, _) = l.accept().unwrap();
            let mut ws = tungstenite::accept_hdr(
                s,
                |_req: &tungstenite::handshake::server::Request,
                 mut res: tungstenite::handshake::server::Response| {
                    res.headers_mut().insert(
                        "Sec-WebSocket-Protocol",
                        tungstenite::http::HeaderValue::from_static("xmpp"),
                    );
                    Ok(res)
                },
            )
            .unwrap();
            script(&mut ws);
        });
        (url, h)
    }

    fn ws_client(url: &str) -> Transport {
        Transport::connect(&Candidate::WebSocket { url: url.into() }, "localhost", &TlsTrust::native(), &|_| ()).unwrap()
    }

    #[test]
    fn a_binary_frame_is_stream_bytes_and_a_pong_is_progress_with_none() {
        let (url, h) = ws_server(|ws| {
            ws.send(tungstenite::Message::Binary(b"<a/>".to_vec().into())).unwrap();
            ws.send(tungstenite::Message::Binary(Vec::new().into())).unwrap();
            ws.send(tungstenite::Message::Pong(b"p".to_vec().into())).unwrap();
            ws.send(tungstenite::Message::Text("<b/>".into())).unwrap();
            // Wait for the client to go before dropping the socket.
            let _ = ws.read();
        });
        let mut t = ws_client(&url);
        assert!(t.is_websocket() && !t.is_encrypted());
        assert!(format!("{t:?}").contains("\"websocket\""));
        let mut buf = Vec::new();
        assert_eq!(t.read(&mut buf).unwrap(), 4);
        assert_eq!(buf, b"<a/>");
        // An empty frame is not the end of the stream.
        assert_eq!(t.read(&mut buf).unwrap(), 1);
        assert_eq!(buf, b"<a/>");
        assert_eq!(t.read(&mut buf).unwrap(), 1, "a Pong moves the socket");
        assert_eq!(buf, b"<a/>", "and appends nothing");
        assert_eq!(t.read(&mut buf).unwrap(), 4);
        assert_eq!(buf, b"<a/><b/>");
        t.shutdown();
        h.join().unwrap();
    }

    /// RFC 9110 §7.2: the `Host` of the handshake carries the port only
    /// when it is not the scheme's own, so a proxy routing on the header
    /// sees the name it was configured with.
    #[test]
    fn the_host_header_names_a_port_only_when_it_is_not_the_schemes_default() {
        use super::ws_host_header;
        assert_eq!(ws_host_header("wss://chat.example.test/ws").unwrap(), "chat.example.test");
        assert_eq!(ws_host_header("wss://chat.example.test:443/ws").unwrap(), "chat.example.test");
        assert_eq!(ws_host_header("ws://chat.example.test:80/ws").unwrap(), "chat.example.test");
        assert_eq!(ws_host_header("ws://chat.example.test:443/ws").unwrap(), "chat.example.test:443");
        assert_eq!(ws_host_header("wss://chat.example.test:5281/ws").unwrap(), "chat.example.test:5281");
        assert!(io_msg(ws_host_header("/no/host")).contains("has no host"));
    }

    /// A `ws://` link says what it is and where it goes, and has no TLS to
    /// report: no version, no cipher, no binding of any kind.
    #[test]
    fn a_plain_websocket_link_names_its_peer_and_no_tls() {
        let (url, h) = ws_server(|ws| {
            let _ = ws.read();
        });
        let t = ws_client(&url);
        let l = t.link();
        assert_eq!((l.transport, l.host.as_str()), ("websocket", "127.0.0.1"));
        assert_eq!(l.port, url.split(':').nth(2).and_then(|p| p.split('/').next()).unwrap().parse::<u16>().unwrap());
        assert!(l.tls_version.is_empty() && l.cipher.is_empty(), "{l:?}");
        assert!(t.tls_exporter().is_none());
        assert!(t.tls12_exporter().is_none() && t.tls_server_end_point().is_none());
        t.shutdown();
        h.join().unwrap();
    }

    /// A `ws://` or `wss://` URL naming an IPv6 literal is dialled at that
    /// address (not handed to the resolver with its brackets), verified for
    /// it, and named bare in the link. Skipped where the
    /// machine has no IPv6 loopback.
    #[test]
    fn a_websocket_url_with_an_ipv6_literal_is_dialled_and_verified_bare() {
        let Ok(l) = TcpListener::bind("[::1]:0") else {
            eprintln!("no IPv6 loopback here: skipped");
            return;
        };
        let port = l.local_addr().unwrap().port();
        // A certificate for the address itself, trusted as a root.
        let mut params = rcgen::CertificateParams::new(Vec::<String>::new()).unwrap();
        params.subject_alt_names = vec![rcgen::SanType::IpAddress("::1".parse().unwrap())];
        let key = rcgen::KeyPair::generate().unwrap();
        let cert = params.self_signed(&key).unwrap();
        let cfg = std::sync::Arc::new(
            rustls::ServerConfig::builder()
                .with_no_client_auth()
                .with_single_cert(
                    vec![cert.der().clone()],
                    rustls::pki_types::PrivateKeyDer::try_from(key.serialize_der()).unwrap(),
                )
                .unwrap(),
        );
        let h = std::thread::spawn(move || {
            for secure in [false, true] {
                let (s, _) = l.accept().unwrap();
                let answer = |_req: &tungstenite::handshake::server::Request,
                              mut res: tungstenite::handshake::server::Response| {
                    res.headers_mut().insert("Sec-WebSocket-Protocol", tungstenite::http::HeaderValue::from_static("xmpp"));
                    Ok(res)
                };
                if secure {
                    let tls = rustls::StreamOwned::new(rustls::ServerConnection::new(cfg.clone()).unwrap(), s);
                    let mut ws = tungstenite::accept_hdr(tls, answer).unwrap();
                    let _ = ws.read();
                } else {
                    let mut ws = tungstenite::accept_hdr(s, answer).unwrap();
                    let _ = ws.read();
                }
            }
        });
        let t = ws_client(&format!("ws://[::1]:{port}/xmpp-websocket"));
        assert_eq!((t.link().host.as_str(), t.link().port), ("::1", port));
        t.shutdown();
        let trust = TlsTrust { extra_roots: vec![cert.der().to_vec()], ..Default::default() };
        let url = format!("wss://[::1]:{port}/xmpp-websocket");
        let t = Transport::connect(&Candidate::WebSocket { url }, "localhost", &trust, &|_| ())
            .unwrap_or_else(|e| panic!("{e}"));
        assert!(t.is_encrypted());
        assert_eq!(t.link().host, "::1");
        t.shutdown();
        h.join().unwrap();
    }

    /// The Pong owed for a Ping cannot be written (our side of the socket
    /// is shut for writing): that is the transport failing, reported as
    /// the I/O error it is, not a frame that moved the socket.
    #[test]
    fn a_pong_that_cannot_be_written_is_an_io_error() {
        let (url, h) = ws_server(|ws| {
            ws.send(tungstenite::Message::Ping(b"keepalive".to_vec().into())).unwrap();
            let _ = ws.read();
        });
        let mut t = ws_client(&url);
        t.tcp().unwrap().shutdown(std::net::Shutdown::Write).unwrap();
        let r = t.read(&mut Vec::new());
        assert!(matches!(&r, Err(Error::Io(_, m)) if m.contains("pipe")), "{r:?}");
        t.shutdown();
        h.join().unwrap();
    }

    #[test]
    fn reading_again_after_the_server_closed_is_still_the_end() {
        let (url, h) = ws_server(|ws| {
            ws.close(None).unwrap();
            // Read until the client's answering Close completes the handshake.
            while ws.read().is_ok() {}
        });
        let mut t = ws_client(&url);
        let mut buf = Vec::new();
        assert_eq!(t.read(&mut buf).unwrap(), 0, "the Close frame");
        h.join().unwrap();
        assert_eq!(t.read(&mut buf).unwrap(), 0, "and every read after it");
        assert!(buf.is_empty());
    }
}

/// EINTR: a signal that interrupts a system call (Android's runtime sends
/// them all the time) is made again and never reported as the connection
/// failing, which it was ("io: Interrupted system call (os error 4)"),
/// and every bound still holds under it. The interruptions are the tests'
/// own where a seam allows (connect, poll, getaddrinfo, a socket that
/// answers EINTR), real signals elsewhere.
#[cfg(all(test, unix))]
mod eintr_tests {
    use super::{Bounded, DeadlineIo, Inner, Restart, Transport, read_into};
    use crate::stream::error::Error;
    use std::io::{ErrorKind, Read, Write};
    use std::net::{TcpListener, TcpStream};
    use std::time::{Duration, Instant};

    /// A socket that answers EINTR to its first `interrupts` calls, then
    /// reads `data` and takes whatever is written.
    struct Flaky {
        interrupts: u32,
        data: Vec<u8>,
        written: Vec<u8>,
    }

    impl Flaky {
        fn new(interrupts: u32) -> Self {
            Flaky { interrupts, data: b"<proceed/>".to_vec(), written: Vec::new() }
        }

        fn interrupted(&mut self) -> std::io::Result<()> {
            match self.interrupts.checked_sub(1) {
                Some(n) => {
                    self.interrupts = n;
                    Err(ErrorKind::Interrupted.into())
                }
                None => Ok(()),
            }
        }
    }

    impl Read for Flaky {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            self.interrupted()?;
            let n = self.data.len().min(buf.len());
            buf[..n].copy_from_slice(&self.data[..n]);
            self.data.drain(..n);
            Ok(n)
        }
    }

    impl Write for Flaky {
        fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
            self.interrupted()?;
            self.written.extend_from_slice(buf);
            Ok(buf.len())
        }

        fn flush(&mut self) -> std::io::Result<()> {
            self.interrupted()
        }
    }

    impl Bounded for Flaky {
        fn bound_reads(&self, _: Duration) -> std::io::Result<()> {
            Ok(())
        }

        fn bound_writes(&self, _: Duration) -> std::io::Result<()> {
            Ok(())
        }
    }

    /// A handler for SIGUSR2 that does nothing, without SA_RESTART, so a
    /// signalled thread's blocking call answers EINTR (the wakeup's tests
    /// install the same one).
    fn quiet_sigusr2() {
        extern "C" fn nothing(_: libc::c_int) {}
        // SAFETY: installing a handler that does nothing.
        unsafe {
            let mut sa: libc::sigaction = core::mem::zeroed();
            sa.sa_sigaction = nothing as extern "C" fn(libc::c_int) as usize;
            libc::sigemptyset(&mut sa.sa_mask);
            sa.sa_flags = 0;
            assert_eq!(libc::sigaction(libc::SIGUSR2, &sa, core::ptr::null_mut()), 0);
        }
    }

    #[test]
    fn the_tls_and_websocket_socket_reads_and_writes_again_when_interrupted() {
        let mut s = Restart(Flaky::new(2));
        let mut buf = [0u8; 32];
        assert_eq!(s.read(&mut buf).unwrap(), 10);
        s.0.interrupts = 2;
        assert_eq!(s.write(b"<a/>").unwrap(), 4);
        s.0.interrupts = 2;
        s.flush().unwrap();
        assert_eq!(s.0.written, b"<a/>");
    }

    /// The TLS handshake's socket: an interruption is not the handshake
    /// failing, and an endless run of them still ends at the deadline.
    #[test]
    fn a_handshake_read_or_write_that_a_signal_interrupts_is_made_again_within_the_deadline() {
        let mut sock = Flaky::new(3);
        let mut io = DeadlineIo { sock: &mut sock, deadline: Instant::now() + Duration::from_secs(5) };
        let mut buf = [0u8; 32];
        assert_eq!(io.read(&mut buf).unwrap(), 10);
        io.sock.interrupts = 3;
        assert_eq!(io.write(b"hello").unwrap(), 5);
        assert_eq!(sock.written, b"hello");

        let mut sock = Flaky::new(u32::MAX);
        let t0 = Instant::now();
        let mut io = DeadlineIo { sock: &mut sock, deadline: t0 + Duration::from_millis(200) };
        let e = io.read(&mut buf).unwrap_err();
        assert_eq!(e.kind(), ErrorKind::TimedOut, "{e}");
        assert!(t0.elapsed() >= Duration::from_millis(200));
        let e = io.write(b"x").unwrap_err();
        assert_eq!(e.kind(), ErrorKind::TimedOut, "{e}");
    }

    /// A plain read a signal interrupts (STARTTLS's, under its timeout) is
    /// nothing read, for the caller to read again within its deadline, and
    /// the read after it has the bytes.
    #[test]
    fn an_interrupted_read_is_a_timeout_not_an_io_error() {
        let mut sock = Flaky::new(1);
        let mut buf = Vec::new();
        let r = read_into(&mut sock, &mut buf);
        assert!(matches!(r, Err(Error::Timeout)), "{r:?}");
        assert_eq!(read_into(&mut sock, &mut buf).unwrap(), 10);
        assert_eq!(buf, b"<proceed/>");
    }

    /// The same with a real signal, through the transport: a thread blocked
    /// in a read under a timeout, signalled, hears no failure.
    #[test]
    fn a_transport_read_under_signals_is_never_an_io_error() {
        use std::os::unix::thread::JoinHandleExt;
        quiet_sigusr2();
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let c = TcpStream::connect(l.local_addr().unwrap()).unwrap();
        let (_s, _) = l.accept().unwrap();
        c.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
        let reader = std::thread::spawn(move || {
            let mut t = Transport {
                inner: Inner::Plain(c),
                domain: "localhost".into(),
                peer: ("localhost".into(), 0),
                verdicts: Default::default(),
                upgraded: false,
                truncated: false,
            };
            let mut buf = Vec::new();
            t.read(&mut buf)
        });
        let tid = reader.as_pthread_t();
        let t0 = Instant::now();
        while !reader.is_finished() && t0.elapsed() < Duration::from_secs(5) {
            std::thread::sleep(Duration::from_millis(20));
            if !reader.is_finished() {
                // SAFETY: a thread not finished is there to take the signal.
                unsafe { libc::pthread_kill(tid, libc::SIGUSR2) };
            }
        }
        let r = reader.join().unwrap();
        assert!(matches!(r, Err(Error::Timeout)), "{r:?}");
        assert!(t0.elapsed() < Duration::from_secs(2), "the read was not interrupted at all");
    }

    /// connect(2) answering EINTR on the non-blocking socket: the connect
    /// goes on, the socket is waited for and not connected again, and the
    /// interrupted polls of that wait are made again.
    #[test]
    fn a_connect_a_signal_interrupts_goes_on_and_connects() {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        super::connect_fault::CONNECT.with(|c| c.set(true));
        super::connect_fault::POLLS.with(|c| c.set(3));
        let mut c = super::connect_within(&l.local_addr().unwrap(), Duration::from_secs(5)).unwrap();
        assert!(!super::connect_fault::CONNECT.with(|c| c.get()));
        assert_eq!(super::connect_fault::POLLS.with(|c| c.get()), 0, "every interrupted poll made again");
        let (mut s, _) = l.accept().unwrap();
        c.write_all(b"x").unwrap();
        let mut b = [0u8; 1];
        s.read_exact(&mut b).unwrap();
        assert_eq!(&b, b"x");
        // Blocking again, as std's connect hands it over.
        // SAFETY: F_GETFL on a descriptor the stream owns.
        let fl = unsafe { libc::fcntl(std::os::fd::AsRawFd::as_raw_fd(&c), libc::F_GETFL) };
        assert_eq!(fl & libc::O_NONBLOCK, 0);
    }

    /// Interrupted for ever, the connect still ends at its bound, timed out.
    #[test]
    fn a_connect_interrupted_without_end_still_times_out_at_its_bound() {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        super::connect_fault::CONNECT.with(|c| c.set(true));
        super::connect_fault::POLLS.with(|c| c.set(u32::MAX));
        let t0 = Instant::now();
        let e = super::connect_within(&l.local_addr().unwrap(), Duration::from_millis(300)).unwrap_err();
        super::connect_fault::POLLS.with(|c| c.set(0));
        assert_eq!(e.kind(), ErrorKind::TimedOut, "{e}");
        assert!(t0.elapsed() >= Duration::from_millis(300));
        assert!(t0.elapsed() < Duration::from_secs(3));
    }

    /// The other outcomes are std's: a refusal is the refusal.
    #[test]
    fn a_connect_to_a_closed_port_is_refused() {
        // Below the ports the kernel gives out: no neighbour's test takes it.
        let addr = "127.0.0.1:2".parse().unwrap();
        let e = super::connect_within(&addr, Duration::from_secs(5)).unwrap_err();
        assert_eq!(e.kind(), ErrorKind::ConnectionRefused, "{e}");
    }

    /// A JID's IPv6 literal domain (`alice@[::1]`, anotherim-js #228) is
    /// that address, not a name for getaddrinfo, which refuses brackets.
    #[test]
    fn a_bracketed_ipv6_domain_resolves_to_its_address() {
        let addrs = super::resolve("[::1]", 5222, Duration::from_secs(5), &|| false, &|_| ()).unwrap();
        assert_eq!(addrs, vec!["[::1]:5222".parse::<std::net::SocketAddr>().unwrap()]);
    }

    /// getaddrinfo answering EAI_SYSTEM with EINTR is asked again.
    #[test]
    fn a_lookup_a_signal_interrupts_is_made_again() {
        let addrs = super::resolve(super::INTERRUPTED_RESOLVE_HOST, 5222, Duration::from_secs(5), &|| false, &|_| ()).unwrap();
        assert_eq!(addrs, vec![std::net::SocketAddr::from(([127, 0, 0, 1], 5222))]);
        assert_eq!(super::INTERRUPTED_LOOKUPS.load(std::sync::atomic::Ordering::SeqCst), 4);
    }
}
