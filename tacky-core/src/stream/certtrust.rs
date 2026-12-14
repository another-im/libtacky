//! Certificates the user chose to accept although they do not verify.
//!
//! A self-hosted server with a self-signed certificate, or one whose
//! certificate lapsed last night, is refused by the normal verification, and
//! rightly: nothing tells such a certificate from an attacker's. What the
//! user can tell is that it is *their* server, and this module is how the
//! two choices they are offered are honoured:
//!
//! - **a pin**: the SHA-256 of one exact leaf certificate, for one host,
//!   permanent until removed. That certificate is accepted however the
//!   normal verification judged it (unknown issuer, expired, wrong name);
//!   any other certificate on that host is judged normally.
//! - **an exception**: for one host and one leaf, until a moment (the host
//!   sets it seven days ahead): the certificate the user was shown is
//!   accepted until then, and refused again after. Any other certificate on
//!   that host is judged normally: an exception bound to no leaf would
//!   accept an attacker's certificate as readily as the user's, unreported.
//!
//! Both only replace the verdict on the *certificate*. The handshake's own
//! signature -- the proof that the peer holds the key of the certificate it
//! presented -- is checked exactly as always ([`TrustingVerifier`] hands
//! `verify_tls12_signature`/`verify_tls13_signature` to the normal
//! verifier), so a pin is a pin of a key, not of bytes anyone can replay.
//!
//! When a certificate is refused, the facts a user needs to decide are left
//! in the connection's [`RejectionSlot`] as a [`CertReport`]: the host, why,
//! the leaf's fingerprint, its subject and issuer, and its validity. The
//! connection fails as it always did; the host reads the slot beside the
//! failure and asks the user (the `<CertificateUntrusted>` event).
//!
//! Hosts are compared as the TLS layer sees them: the server name the
//! certificate is verified against (the XMPP domain; an HTTPS URL's host),
//! ASCII case ignored.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use rustls::client::WebPkiServerVerifier;
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{CertificateError, DigitallySignedStruct, Error as TlsError, SignatureScheme};
use sha2::{Digest, Sha256};

/// One host's accepted exception to certificate verification: a pin, an
/// exception with its end, or both (an exception taken while a pin is held
/// leaves the pin, so a changed certificate is still flagged once the
/// exception ends).
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct CertOverride {
    /// The server name the override is for.
    pub host: String,
    /// The SHA-256 of the one leaf certificate accepted on that host.
    pub sha256: Option<[u8; 32]>,
    /// Seconds since the epoch until which the exception's leaf
    /// (`ignore_sha256`) is accepted on that host; at and after it, it is
    /// not.
    pub ignore_until: Option<u64>,
    /// The SHA-256 of the one leaf the exception accepts. An exception
    /// without it accepts nothing.
    pub ignore_sha256: Option<[u8; 32]>,
}

/// Why a certificate was refused, as the facts a user needs to decide on it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CertReport {
    /// The server name the certificate was verified against.
    pub host: String,
    /// One word: `self_signed`, `unknown_issuer`, `expired`,
    /// `not_yet_valid`, `hostname_mismatch`, `revoked` or `other`.
    pub reason: &'static str,
    /// The TLS library's own words for the failure.
    pub detail: String,
    /// The SHA-256 of the leaf certificate's DER.
    pub sha256: [u8; 32],
    /// The leaf's subject, `CN=..., O=...` in the certificate's order; empty
    /// when the certificate could not be read.
    pub subject: String,
    /// The leaf's issuer, the same way.
    pub issuer: String,
    /// notBefore, seconds since the epoch.
    pub not_before: Option<i64>,
    /// notAfter, seconds since the epoch.
    pub not_after: Option<i64>,
}

impl CertReport {
    /// The fingerprint for display: upper-case hex, colon-separated.
    pub fn sha256_hex(&self) -> String {
        fingerprint_hex(&self.sha256)
    }
}

/// Where a connection's verifier leaves the report of the certificate it
/// refused, for the code that sees the connection fail. Clones share the
/// slot; the last refusal wins.
#[derive(Debug, Clone, Default)]
pub struct RejectionSlot(Arc<Mutex<Option<CertReport>>>);

impl RejectionSlot {
    /// Take the report, leaving the slot empty.
    pub fn take(&self) -> Option<CertReport> {
        self.0.lock().map(|mut g| g.take()).unwrap_or(None)
    }

    /// The report, left in place.
    pub fn peek(&self) -> Option<CertReport> {
        self.0.lock().map(|g| g.clone()).unwrap_or(None)
    }

    fn set(&self, r: CertReport) {
        if let Ok(mut g) = self.0.lock() {
            *g = Some(r);
        }
    }
}

/// Set by a connection's verifier when the certificate it accepted was
/// accepted only by a time-limited exception: the stream on that connection
/// may then authenticate with a mechanism bound to the channel alone
/// (`Stream::set_certificate_exception`). An exception is the user's
/// "accept it for now" of a certificate they were shown, not a vouching
/// for it -- the one they were shown may have been an attacker's already --
/// so on such a connection a mechanism that hands over the password or a bearer token
/// (PLAIN, OAUTHBEARER, X-OAUTH2), or an unbound SCRAM proof over a salt
/// and iteration count the peer chose, would go to whoever is on the path.
/// One flag per connection, never shared between connections: a stale
/// handshake on an abandoned dial must not be able to clear it.
#[derive(Debug, Clone, Default)]
pub struct ExceptionFlag(Arc<AtomicBool>);

impl ExceptionFlag {
    /// Whether the certificate was accepted by an exception.
    pub fn get(&self) -> bool {
        self.0.load(Ordering::SeqCst)
    }

    fn set(&self) {
        self.0.store(true, Ordering::SeqCst);
    }
}

/// Set by a connection's verifier when the certificate it accepted was
/// accepted by one of the user's pins, after the normal verification
/// refused it: what the link's `pinned` reports. A pinned certificate
/// that verifies against the roots on its own never asks the pin, and
/// raises nothing. One flag per connection, as [`ExceptionFlag`].
#[derive(Debug, Clone, Default)]
pub struct PinnedFlag(Arc<AtomicBool>);

impl PinnedFlag {
    /// Whether the certificate was accepted by a pin.
    pub fn get(&self) -> bool {
        self.0.load(Ordering::SeqCst)
    }

    fn set(&self) {
        self.0.store(true, Ordering::SeqCst);
    }
}

/// The SHA-256 of a certificate's DER.
pub fn fingerprint(der: &[u8]) -> [u8; 32] {
    Sha256::digest(der).into()
}

/// The facts of a certificate that verified, in a refusal's shape (reason
/// and detail empty): what a connection's info shows of its leaf.
pub fn describe(host: &str, der: &[u8]) -> CertReport {
    let info = parse_certificate(der);
    let (subject, issuer, not_before, not_after) = match info {
        Some(i) => (i.subject, i.issuer, i.not_before, i.not_after),
        None => (String::new(), String::new(), None, None),
    };
    CertReport { host: host.to_owned(), reason: "", detail: String::new(), sha256: fingerprint(der), subject, issuer, not_before, not_after }
}

/// RFC 5929 §4.1's `tls-server-end-point` channel binding for a server
/// certificate: its DER hashed with the hash of its own signature algorithm,
/// SHA-256 where that is MD5 or SHA-1 -- and here also where the algorithm
/// names no hash of its own (Ed25519, Ed448), the choice other XMPP
/// implementations make, since RFC 5929 has no rule for them. `None` for a
/// signature algorithm (or an RSASSA-PSS hash) this does not know, or a
/// certificate it cannot read: a binding guessed with another hash than the
/// server's would only fail, so none is offered. What `HT-SHA-256-ENDP`
/// (XEP-0484) binds a FAST token to.
pub fn tls_server_end_point(der: &[u8]) -> Option<Vec<u8>> {
    use sha2::{Sha224, Sha384, Sha512};
    Some(match end_point_hash(der)? {
        EndPointHash::Sha224 => Sha224::digest(der).to_vec(),
        EndPointHash::Sha256 => Sha256::digest(der).to_vec(),
        EndPointHash::Sha384 => Sha384::digest(der).to_vec(),
        EndPointHash::Sha512 => Sha512::digest(der).to_vec(),
    })
}

#[derive(Debug, PartialEq, Eq)]
enum EndPointHash {
    Sha224,
    Sha256,
    Sha384,
    Sha512,
}

/// The hash `tls_server_end_point` uses for a certificate, read off its
/// outer `signatureAlgorithm` (RFC 5280 §4.1.1.2); `None` when that is not
/// one this knows.
fn end_point_hash(der: &[u8]) -> Option<EndPointHash> {
    // The OIDs' DER contents. PKCS #1: md5-, sha1-, sha224-, sha256-,
    // sha384-, sha512WithRSAEncryption and RSASSA-PSS.
    const RSA_MD5: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x04];
    const RSA_SHA1: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x05];
    const RSA_SHA224: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0e];
    const RSA_SHA256: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0b];
    const RSA_SHA384: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0c];
    const RSA_SHA512: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0d];
    const RSA_PSS: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0a];
    // ecdsa-with-SHA1, -SHA224, -SHA256, -SHA384, -SHA512 (RFC 5758).
    const ECDSA_SHA1: &[u8] = &[0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x01];
    const ECDSA_SHA224: &[u8] = &[0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x01];
    const ECDSA_SHA256: &[u8] = &[0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02];
    const ECDSA_SHA384: &[u8] = &[0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x03];
    const ECDSA_SHA512: &[u8] = &[0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x04];
    // id-dsa-with-sha1, dsa-with-sha224, dsa-with-sha256.
    const DSA_SHA1: &[u8] = &[0x2a, 0x86, 0x48, 0xce, 0x38, 0x04, 0x03];
    const DSA_SHA224: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x03, 0x01];
    const DSA_SHA256: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x03, 0x02];
    // id-Ed25519, id-Ed448 (RFC 8410): no hash of their own.
    const ED25519: &[u8] = &[0x2b, 0x65, 0x70];
    const ED448: &[u8] = &[0x2b, 0x65, 0x71];
    // id-sha1, id-sha224, id-sha256, id-sha384, id-sha512, as RSASSA-PSS
    // names its hash.
    const SHA1: &[u8] = &[0x2b, 0x0e, 0x03, 0x02, 0x1a];
    const SHA224: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x04];
    const SHA256: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01];
    const SHA384: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02];
    const SHA512: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03];
    let (cert, _) = der_expect(der, 0x30)?;
    let (_, rest) = der_expect(cert, 0x30)?; // tbsCertificate
    let (alg, _) = der_expect(rest, 0x30)?; // signatureAlgorithm
    let (oid, params) = der_expect(alg, 0x06)?;
    match oid {
        RSA_MD5 | RSA_SHA1 | ECDSA_SHA1 | DSA_SHA1 => Some(EndPointHash::Sha256),
        RSA_SHA224 | ECDSA_SHA224 | DSA_SHA224 => Some(EndPointHash::Sha224),
        RSA_SHA256 | ECDSA_SHA256 | DSA_SHA256 | ED25519 | ED448 => Some(EndPointHash::Sha256),
        RSA_SHA384 | ECDSA_SHA384 => Some(EndPointHash::Sha384),
        RSA_SHA512 | ECDSA_SHA512 => Some(EndPointHash::Sha512),
        RSA_PSS => {
            // RSASSA-PSS-params: [0] EXPLICIT hashAlgorithm, SHA-1 when
            // absent (as are the parameters when all are defaults).
            let seq = if params.is_empty() { &[][..] } else { der_expect(params, 0x30)?.0 };
            let Some((h, _)) = der_expect(seq, 0xa0) else { return Some(EndPointHash::Sha256) };
            let (h, _) = der_expect(h, 0x30)?;
            match der_expect(h, 0x06)?.0 {
                SHA1 | SHA256 => Some(EndPointHash::Sha256),
                SHA224 => Some(EndPointHash::Sha224),
                SHA384 => Some(EndPointHash::Sha384),
                SHA512 => Some(EndPointHash::Sha512),
                _ => None,
            }
        }
        _ => None,
    }
}

/// `AB:CD:...`, the way certificate dialogs show a fingerprint.
pub fn fingerprint_hex(d: &[u8; 32]) -> String {
    d.iter().map(|b| format!("{b:02X}")).collect::<Vec<_>>().join(":")
}

/// A SHA-256 fingerprint in hex, with or without colons or spaces, either
/// case; `None` when it is not 32 bytes of hex.
pub fn parse_fingerprint(s: &str) -> Option<[u8; 32]> {
    crate::view::parse_sha256_hex(s)
}

/// The normal verifier, and the overrides consulted only when it refuses.
#[derive(Debug)]
pub struct TrustingVerifier {
    inner: Arc<WebPkiServerVerifier>,
    overrides: Vec<CertOverride>,
    slot: RejectionSlot,
    excepted: ExceptionFlag,
    pinned: PinnedFlag,
    xmpp_ids: bool,
    /// The roots `inner` verifies against, read for their nameConstraints
    /// on the XMPP identity path; with none set, that path is closed.
    anchors: Option<Arc<rustls::RootCertStore>>,
}

/// An IPv6 literal as a JID's domain writes it (`[::1]`, RFC 7622 §3.2)
/// without its brackets, the form the resolver and TLS take; any other
/// host as it is.
pub fn unbracket(host: &str) -> &str {
    host.strip_prefix('[')
        .and_then(|h| h.strip_suffix(']'))
        .filter(|h| h.parse::<std::net::Ipv6Addr>().is_ok())
        .unwrap_or(host)
}

/// `host` as TLS names it: an ASCII name as it is, a Unicode (U-label)
/// domain as its A-label (IDNA, UTS #46), which is the only form rustls
/// takes for SNI and verification. A JID's domain is written either way
/// (RFC 7622 §3.2), and `münchen.example` failed every candidate with
/// "bad server name" before (RVL-RS B-L2).
pub fn ascii_host(host: &str) -> Result<std::borrow::Cow<'_, str>, String> {
    let host = unbracket(host);
    if host.is_ascii() {
        return Ok(std::borrow::Cow::Borrowed(host));
    }
    idna::domain_to_ascii(host).map(std::borrow::Cow::Owned).map_err(|e| format!("not a domain name ({e:?})"))
}

/// The [`ServerName`] a connection to `host` verifies: [`ascii_host`]'s.
pub fn server_name(host: &str) -> Result<ServerName<'static>, String> {
    let ascii = ascii_host(host)?;
    ServerName::try_from(ascii.into_owned()).map_err(|e| e.to_string())
}

impl TrustingVerifier {
    /// Wrap `inner`; a refusal no override answers is reported to `slot`.
    /// An override's host is compared in [`ascii_host`]'s form, which is
    /// the one the connection's name has.
    pub fn new(inner: Arc<WebPkiServerVerifier>, mut overrides: Vec<CertOverride>, slot: RejectionSlot) -> Self {
        for o in &mut overrides {
            if let Ok(std::borrow::Cow::Owned(ascii)) = ascii_host(&o.host) {
                o.host = ascii;
            }
        }
        Self { inner, overrides, slot, excepted: ExceptionFlag::default(), pinned: PinnedFlag::default(), xmpp_ids: false, anchors: None }
    }

    /// Accept, for an XMPP client stream, the identities RFC 6120
    /// §13.7.2.1 names beside the DNS-ID: see `xmpp_identity` below. Not
    /// for a WebSocket's or an HTTPS fetch's certificate, which name the
    /// URL's host.
    pub fn with_xmpp_ids(mut self, on: bool) -> Self {
        self.xmpp_ids = on;
        self
    }

    /// The roots `inner` was built over: `xmpp_identity` refuses a chain one
    /// of them carrying nameConstraints may have issued, and is closed
    /// without them.
    pub fn with_anchors(mut self, roots: Arc<rustls::RootCertStore>) -> Self {
        self.anchors = Some(roots);
        self
    }

    /// Raise `flag` when a certificate is accepted by an exception (see
    /// [`ExceptionFlag`]).
    pub fn with_exception_flag(mut self, flag: ExceptionFlag) -> Self {
        self.excepted = flag;
        self
    }

    /// Raise `flag` when a certificate is accepted by a pin (see
    /// [`PinnedFlag`]).
    pub fn with_pin_flag(mut self, flag: PinnedFlag) -> Self {
        self.pinned = flag;
        self
    }
}

impl ServerCertVerifier for TrustingVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        server_name: &ServerName<'_>,
        ocsp_response: &[u8],
        now: UnixTime,
    ) -> Result<ServerCertVerified, TlsError> {
        let err = match self.inner.verify_server_cert(end_entity, intermediates, server_name, ocsp_response, now) {
            Ok(v) => return Ok(v),
            Err(e) => e,
        };
        if self.xmpp_ids && is_name_mismatch(&err) {
            if let Some(v) = self.xmpp_identity(end_entity, intermediates, server_name, ocsp_response, now) {
                return Ok(v);
            }
        }
        let host = server_name.to_str().into_owned();
        let digest = fingerprint(end_entity.as_ref());
        let mine = || self.overrides.iter().filter(|o| o.host.eq_ignore_ascii_case(&host));
        // A pin first, across all of the host's overrides, so that a pinned
        // leaf is never counted as excepted because an exception entry came
        // first. A pin raises its own flag, not the exception's: it names
        // one leaf, and the handshake signature (checked by `inner` as
        // always) proves the peer holds that leaf's key. It is still the
        // user's word on first sight (the leaf shown may have been an
        // attacker's), so the stream keeps to SCRAM or a channel-bound token
        // on it (session/sasl.tcl's certificate-pin rule) -- looser than an
        // exception's -PLUS alone, since the self-hosted servers pins are
        // for are the ones most likely to offer no `-PLUS`.
        if mine().any(|o| o.sha256 == Some(digest)) {
            self.pinned.set();
            return Ok(ServerCertVerified::assertion());
        }
        // An exception accepts the leaf the user was shown and no other:
        // one that accepted whatever is presented would take an attacker's
        // certificate as readily as the lapsed one the user saw, and say
        // nothing. The user's word is not a vouching, so the stream is told,
        // and keeps to mechanisms bound to the channel.
        if mine().any(|o| o.ignore_sha256 == Some(digest) && o.ignore_until.is_some_and(|until| now.as_secs() < until)) {
            self.excepted.set();
            return Ok(ServerCertVerified::assertion());
        }
        let info = parse_certificate(end_entity.as_ref());
        let self_signed = info.as_ref().is_some_and(|i| i.subject_der == i.issuer_der);
        let (subject, issuer, not_before, not_after) = match info {
            Some(i) => (i.subject, i.issuer, i.not_before, i.not_after),
            None => (String::new(), String::new(), None, None),
        };
        self.slot.set(CertReport {
            host,
            reason: reason_of(&err, self_signed),
            detail: err.to_string(),
            sha256: digest,
            subject,
            issuer,
            not_before,
            not_after,
        });
        Err(err)
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        self.inner.verify_tls12_signature(message, cert, dss)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        self.inner.verify_tls13_signature(message, cert, dss)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.inner.supported_verify_schemes()
    }
}

impl TrustingVerifier {
    /// RFC 6120 §13.7.2.1 and RFC 6125 §6: an XMPP server's certificate may
    /// name the domain as an SRV-ID (otherName SRVName `_xmpp-client.<domain>`
    /// or `_xmpps-client.<domain>`, RFC 4985) or as an XmppAddr (otherName
    /// id-on-xmppAddr = the domain), a hosting provider's certificate above
    /// all, whose DNS-IDs are its own hosts. rustls checks DNS-IDs only, so
    /// such a certificate would fail with hostname_mismatch and have to be
    /// pinned. On a name mismatch, a certificate whose SAN names
    /// the domain so is verified for one of its own DNS-IDs instead: the
    /// chain, the validity, the usage and the revocation answer exactly as
    /// for the domain, only the name is the other identity's. A certificate
    /// with no DNS-ID to verify the chain against is left refused (a pin
    /// still accepts it), and so is one under an intermediate or a trust
    /// anchor carrying nameConstraints: webpki applies those to the DNS-IDs
    /// alone, so a CA constrained to its own names could otherwise vouch
    /// for any domain in an otherName. The anchor is not in the chain, so
    /// any root named as the issuer of a certificate in it counts, and the
    /// path is closed when the roots were not handed over.
    fn xmpp_identity(
        &self,
        end_entity: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        server_name: &ServerName<'_>,
        ocsp_response: &[u8],
        now: UnixTime,
    ) -> Option<ServerCertVerified> {
        let ServerName::DnsName(domain) = server_name else { return None };
        let san = subject_alt_names(end_entity.as_ref())?;
        if !san.names_xmpp_domain(domain.as_ref()) {
            return None;
        }
        if intermediates.iter().any(|c| has_name_constraints(c.as_ref())) {
            return None;
        }
        let anchors = self.anchors.as_ref()?;
        let constrained_issuer = |der: &[u8]| {
            parse_certificate(der).is_none_or(|i| {
                anchors
                    .roots
                    .iter()
                    .any(|a| a.name_constraints.is_some() && a.subject.as_ref() == i.issuer_der.as_slice())
            })
        };
        if std::iter::once(end_entity).chain(intermediates).any(|c| constrained_issuer(c.as_ref())) {
            return None;
        }
        san.dns.iter().find_map(|dns| {
            // A wildcard DNS-ID is verified for a name it covers.
            let name = match dns.strip_prefix("*.") {
                Some(rest) => format!("xmpp-identity-check.{rest}"),
                None => dns.clone(),
            };
            let name = ServerName::try_from(name).ok()?;
            self.inner.verify_server_cert(end_entity, intermediates, &name, ocsp_response, now).ok()
        })
    }
}

fn is_name_mismatch(e: &TlsError) -> bool {
    matches!(
        e,
        TlsError::InvalidCertificate(CertificateError::NotValidForName | CertificateError::NotValidForNameContext { .. })
    )
}

/// What a certificate's subjectAltName says, of what [`TrustingVerifier`]
/// reads: its DNS-IDs, its SRVNames and its XmppAddrs.
#[derive(Debug, Default, PartialEq, Eq)]
struct SubjectAltNames {
    dns: Vec<String>,
    srv: Vec<String>,
    xmpp: Vec<String>,
}

impl SubjectAltNames {
    /// Whether an SRV-ID or an XmppAddr names `domain` (an A-label or
    /// ASCII name, as the connection's server name is), ASCII case
    /// ignored; an XmppAddr in a U-label compared as its A-label.
    fn names_xmpp_domain(&self, domain: &str) -> bool {
        let srv = self.srv.iter().any(|s| {
            let s = s.to_ascii_lowercase();
            ["_xmpp-client.", "_xmpps-client."]
                .iter()
                .any(|p| s.strip_prefix(p).is_some_and(|d| d.eq_ignore_ascii_case(domain)))
        });
        srv || self.xmpp.iter().any(|x| ascii_host(x).is_ok_and(|a| a.eq_ignore_ascii_case(domain)))
    }
}

/// id-on-xmppAddr (1.3.6.1.5.5.7.8.5) and id-on-dnsSRV (1.3.6.1.5.5.7.8.7).
const OID_XMPP_ADDR: &[u8] = &[0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x08, 0x05];
const OID_DNS_SRV: &[u8] = &[0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x08, 0x07];
/// id-ce-subjectAltName (2.5.29.17).
const OID_SAN: &[u8] = &[0x55, 0x1d, 0x11];

/// id-ce-nameConstraints (2.5.29.30).
const OID_NAME_CONSTRAINTS: &[u8] = &[0x55, 0x1d, 0x1e];

/// The Extensions of a certificate's TBSCertificate (RFC 5280 §4.1), the
/// SEQUENCE's contents, by the DER walk below; `None` when it has none or
/// it could not be read.
fn extensions(der: &[u8]) -> Option<&[u8]> {
    let (cert, _) = der_expect(der, 0x30)?;
    let (tbs, _) = der_expect(cert, 0x30)?;
    let mut r = tbs;
    if let Some((0xa0, _, rest)) = der_next(r) {
        r = rest;
    }
    // serialNumber, signature, issuer, validity, subject, subjectPublicKeyInfo.
    for want in [0x02, 0x30, 0x30, 0x30, 0x30, 0x30] {
        r = der_expect(r, want)?.1;
    }
    // issuerUniqueID [1], subjectUniqueID [2], then extensions [3].
    let mut exts = None;
    while let Some((tag, content, rest)) = der_next(r) {
        if tag == 0xa3 {
            exts = Some(der_expect(content, 0x30)?.0);
        }
        r = rest;
    }
    exts
}

/// Whether a certificate carries a nameConstraints extension (RFC 5280
/// §4.2.1.10); one whose extensions cannot be read (or that has none, an
/// old v1 certificate) counts as carrying it.
fn has_name_constraints(der: &[u8]) -> bool {
    let Some(mut exts) = extensions(der) else { return true };
    while let Some((tag, ext, rest)) = der_next(exts) {
        exts = rest;
        if tag != 0x30 {
            return true;
        }
        match der_expect(ext, 0x06) {
            Some((oid, _)) if oid == OID_NAME_CONSTRAINTS => return true,
            Some(_) => {}
            None => return true,
        }
    }
    false
}

/// The subjectAltName extension of a certificate's TBSCertificate (RFC
/// 5280 §4.2.1.6), by the DER walk below; `None` when the certificate has
/// none or it could not be read. The rest of the certificate has been
/// read by webpki already, which refused only its name.
fn subject_alt_names(der: &[u8]) -> Option<SubjectAltNames> {
    let mut exts = extensions(der)?;
    while let Some((0x30, ext, rest)) = der_next(exts) {
        exts = rest;
        let (oid, mut e) = der_expect(ext, 0x06)?;
        if oid != OID_SAN {
            continue;
        }
        if let Some((0x01, _, more)) = der_next(e) {
            e = more; // critical
        }
        let (value, _) = der_expect(e, 0x04)?;
        let (mut names, _) = der_expect(value, 0x30)?;
        let mut out = SubjectAltNames::default();
        while let Some((tag, content, rest)) = der_next(names) {
            names = rest;
            match tag {
                // dNSName [2] IA5String
                0x82 => out.dns.push(String::from_utf8_lossy(content).into_owned()),
                // otherName [0] { type-id OID, value [0] EXPLICIT ANY }
                0xa0 => {
                    let Some((type_id, v)) = der_expect(content, 0x06) else { continue };
                    let Some((inner, _)) = der_expect(v, 0xa0) else { continue };
                    let Some((vtag, text, _)) = der_next(inner) else { continue };
                    // UTF8String or IA5String.
                    if vtag != 0x0c && vtag != 0x16 {
                        continue;
                    }
                    let Ok(text) = std::str::from_utf8(text) else { continue };
                    if type_id == OID_XMPP_ADDR {
                        out.xmpp.push(text.to_owned());
                    } else if type_id == OID_DNS_SRV {
                        out.srv.push(text.to_owned());
                    }
                }
                _ => {}
            }
        }
        return Some(out);
    }
    None
}

fn reason_of(e: &TlsError, self_signed: bool) -> &'static str {
    let TlsError::InvalidCertificate(ce) = e else {
        return "other";
    };
    match ce {
        CertificateError::UnknownIssuer if self_signed => "self_signed",
        CertificateError::UnknownIssuer => "unknown_issuer",
        CertificateError::Expired | CertificateError::ExpiredContext { .. } => "expired",
        CertificateError::NotValidYet | CertificateError::NotValidYetContext { .. } => "not_yet_valid",
        CertificateError::NotValidForName | CertificateError::NotValidForNameContext { .. } => "hostname_mismatch",
        CertificateError::Revoked => "revoked",
        _ => "other",
    }
}

// -- the few fields of a certificate a user is shown --------------------------
//
// A DER walk over TBSCertificate (RFC 5280 §4.1) to the issuer, the validity
// and the subject, rather than an X.509 crate: this crate links none
// outside its dev-dependencies, and these three fields are all a dialog
// shows. Anything unexpected is `None`, and the report goes out without them.

struct CertInfo {
    subject: String,
    issuer: String,
    subject_der: Vec<u8>,
    issuer_der: Vec<u8>,
    not_before: Option<i64>,
    not_after: Option<i64>,
}

/// One DER element: its tag, its contents, and what follows it.
fn der_next(b: &[u8]) -> Option<(u8, &[u8], &[u8])> {
    let tag = *b.first()?;
    let first = *b.get(1)?;
    let (len, hdr) = if first < 0x80 {
        (first as usize, 2)
    } else {
        let n = (first & 0x7f) as usize;
        if n == 0 || n > 4 {
            return None;
        }
        let mut len = 0usize;
        for byte in b.get(2..2 + n)? {
            len = (len << 8) | *byte as usize;
        }
        (len, 2 + n)
    };
    let content = b.get(hdr..hdr.checked_add(len)?)?;
    let rest = b.get(hdr + len..)?;
    Some((tag, content, rest))
}

fn der_expect(b: &[u8], want: u8) -> Option<(&[u8], &[u8])> {
    let (tag, content, rest) = der_next(b)?;
    (tag == want).then_some((content, rest))
}

fn parse_certificate(der: &[u8]) -> Option<CertInfo> {
    let (cert, _) = der_expect(der, 0x30)?;
    let (tbs, _) = der_expect(cert, 0x30)?;
    let mut r = tbs;
    // [0] EXPLICIT version, absent in a v1 certificate.
    if let Some((0xa0, _, rest)) = der_next(r) {
        r = rest;
    }
    let (_, r) = der_expect(r, 0x02)?; // serialNumber
    let (_, r) = der_expect(r, 0x30)?; // signature AlgorithmIdentifier
    let (issuer, r) = der_expect(r, 0x30)?;
    let (validity, r) = der_expect(r, 0x30)?;
    let (subject, _) = der_expect(r, 0x30)?;
    let (nb_tag, nb, rest) = der_next(validity)?;
    let (na_tag, na, _) = der_next(rest)?;
    Some(CertInfo {
        subject: name_text(subject),
        issuer: name_text(issuer),
        subject_der: subject.to_vec(),
        issuer_der: issuer.to_vec(),
        not_before: time_of(nb_tag, nb),
        not_after: time_of(na_tag, na),
    })
}

/// A Name (an RDNSequence) as `CN=a, O=b`; a multi-valued RDN joined by `+`.
fn name_text(mut name: &[u8]) -> String {
    let mut parts = Vec::new();
    while let Some((0x31, set, rest)) = der_next(name) {
        let mut atvs = Vec::new();
        let mut s = set;
        while let Some((0x30, atv, more)) = der_next(s) {
            if let Some((oid, value)) = der_expect(atv, 0x06) {
                if let Some((tag, v, _)) = der_next(value) {
                    atvs.push(format!("{}={}", oid_label(oid), string_of(tag, v)));
                }
            }
            s = more;
        }
        if !atvs.is_empty() {
            parts.push(atvs.join("+"));
        }
        name = rest;
    }
    parts.join(", ")
}

fn oid_label(oid: &[u8]) -> String {
    match oid {
        [0x55, 0x04, 0x03] => "CN".into(),
        [0x55, 0x04, 0x05] => "serialNumber".into(),
        [0x55, 0x04, 0x06] => "C".into(),
        [0x55, 0x04, 0x07] => "L".into(),
        [0x55, 0x04, 0x08] => "ST".into(),
        [0x55, 0x04, 0x0a] => "O".into(),
        [0x55, 0x04, 0x0b] => "OU".into(),
        [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x01] => "emailAddress".into(),
        _ => oid_dotted(oid),
    }
}

fn oid_dotted(oid: &[u8]) -> String {
    let mut arcs: Vec<u64> = Vec::new();
    let mut acc: u64 = 0;
    for &b in oid {
        acc = (acc << 7) | u64::from(b & 0x7f);
        if b & 0x80 == 0 {
            if arcs.is_empty() {
                let first = (acc / 40).min(2);
                arcs.push(first);
                arcs.push(acc - first * 40);
            } else {
                arcs.push(acc);
            }
            acc = 0;
        }
    }
    arcs.iter().map(u64::to_string).collect::<Vec<_>>().join(".")
}

fn string_of(tag: u8, v: &[u8]) -> String {
    match tag {
        // UTF8String, PrintableString, IA5String, VisibleString
        0x0c | 0x13 | 0x16 | 0x1a => String::from_utf8_lossy(v).into_owned(),
        // TeletexString: Latin-1 in practice.
        0x14 => v.iter().map(|&b| char::from(b)).collect(),
        // BMPString: UTF-16BE.
        0x1e => {
            let units: Vec<u16> = v.chunks(2).map(|c| match c {
                [hi, lo] => u16::from_be_bytes([*hi, *lo]),
                _ => 0xfffd,
            }).collect();
            String::from_utf16_lossy(&units)
        }
        _ => v.iter().map(|b| format!("{b:02x}")).collect(),
    }
}

/// UTCTime (`YYMMDDHHMMSSZ`, RFC 5280's years 1950-2049) or GeneralizedTime
/// (`YYYYMMDDHHMMSSZ`) as seconds since the epoch.
fn time_of(tag: u8, v: &[u8]) -> Option<i64> {
    let s = std::str::from_utf8(v).ok()?;
    let s = s.strip_suffix('Z')?;
    let (year, rest) = match tag {
        0x17 if s.len() == 12 => {
            let yy: i64 = s.get(0..2)?.parse().ok()?;
            (if yy < 50 { 2000 + yy } else { 1900 + yy }, s.get(2..)?)
        }
        0x18 if s.len() == 14 => (s.get(0..4)?.parse().ok()?, s.get(4..)?),
        _ => return None,
    };
    let field = |i: usize| -> Option<i64> { rest.get(i..i + 2)?.parse().ok() };
    let (mo, d, h, mi, se) = (field(0)?, field(2)?, field(4)?, field(6)?, field(8)?);
    if !(1..=12).contains(&mo) || !(1..=31).contains(&d) {
        return None;
    }
    Some(days_from_civil(year, mo, d) * 86_400 + h * 3600 + mi * 60 + se)
}

/// Days since 1970-01-01 of a proleptic Gregorian date (Howard Hinnant's
/// `days_from_civil`).
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustls::pki_types::PrivateKeyDer;
    use rustls::{ClientConnection, RootCertStore, ServerConfig, ServerConnection};

    struct Made {
        der: Vec<u8>,
        key: PrivateKeyDer<'static>,
    }

    fn key_der(k: &rcgen::KeyPair) -> PrivateKeyDer<'static> {
        PrivateKeyDer::try_from(k.serialize_der()).unwrap()
    }

    /// A self-signed certificate for `names`, with `edit` applied first.
    fn self_signed(names: &[&str], edit: impl FnOnce(&mut rcgen::CertificateParams)) -> Made {
        let mut p = rcgen::CertificateParams::new(names.iter().map(|s| s.to_string()).collect::<Vec<_>>()).unwrap();
        p.distinguished_name.push(rcgen::DnType::CommonName, names.first().copied().unwrap_or("x"));
        p.distinguished_name.push(rcgen::DnType::OrganizationName, "Self Hosted");
        edit(&mut p);
        let k = rcgen::KeyPair::generate().unwrap();
        let c = p.self_signed(&k).unwrap();
        Made { der: c.der().to_vec(), key: key_der(&k) }
    }

    /// A CA, and a leaf it signs for `names` with `edit` applied.
    fn ca_and_leaf(names: &[&str], edit: impl FnOnce(&mut rcgen::CertificateParams)) -> (Vec<u8>, Made) {
        let mut ca = rcgen::CertificateParams::new(Vec::<String>::new()).unwrap();
        ca.is_ca = rcgen::IsCa::Ca(rcgen::BasicConstraints::Unconstrained);
        ca.distinguished_name.push(rcgen::DnType::CommonName, "Test Root");
        let ca_key = rcgen::KeyPair::generate().unwrap();
        let ca_cert = ca.self_signed(&ca_key).unwrap();
        let issuer = rcgen::Issuer::new(ca, ca_key);
        let mut p = rcgen::CertificateParams::new(names.iter().map(|s| s.to_string()).collect::<Vec<_>>()).unwrap();
        p.distinguished_name.push(rcgen::DnType::CommonName, names.first().copied().unwrap_or("x"));
        edit(&mut p);
        let k = rcgen::KeyPair::generate().unwrap();
        let leaf = p.signed_by(&k, &issuer).unwrap();
        (ca_cert.der().to_vec(), Made { der: leaf.der().to_vec(), key: key_der(&k) })
    }

    fn verifier(extra_root: Option<&[u8]>, overrides: Vec<CertOverride>) -> (TrustingVerifier, RejectionSlot) {
        let mut roots = RootCertStore::empty();
        if let Some(r) = extra_root {
            roots.add(CertificateDer::from(r.to_vec())).unwrap();
        } else {
            // Something unrelated, so the store is not empty.
            let (ca, _) = ca_and_leaf(&["unrelated.test"], |_| ());
            roots.add(CertificateDer::from(ca)).unwrap();
        }
        let roots = Arc::new(roots);
        let inner = WebPkiServerVerifier::builder(roots.clone()).build().unwrap();
        let slot = RejectionSlot::default();
        (TrustingVerifier::new(inner, overrides, slot.clone()).with_anchors(roots), slot)
    }

    fn check(v: &TrustingVerifier, der: &[u8], host: &str, now: u64) -> Result<(), TlsError> {
        let name = ServerName::try_from(host.to_owned()).unwrap();
        v.verify_server_cert(&CertificateDer::from(der.to_vec()), &[], &name, &[], UnixTime::since_unix_epoch(std::time::Duration::from_secs(now)))
            .map(|_| ())
    }

    fn now() -> u64 {
        UnixTime::now().as_secs()
    }

    fn pin(host: &str, der: &[u8]) -> CertOverride {
        CertOverride { host: host.into(), sha256: Some(fingerprint(der)), ignore_until: None, ignore_sha256: None }
    }

    #[test]
    fn a_self_signed_certificate_is_refused_and_reported_with_its_facts() {
        let c = self_signed(&["chat.example"], |_| ());
        let (v, slot) = verifier(None, vec![]);
        assert!(check(&v, &c.der, "chat.example", now()).is_err());
        let r = slot.take().expect("a report");
        assert_eq!(r.host, "chat.example");
        assert_eq!(r.reason, "self_signed");
        assert_eq!(r.sha256, fingerprint(&c.der));
        assert_eq!(r.sha256_hex().len(), 95);
        assert_eq!(r.subject, "CN=chat.example, O=Self Hosted");
        assert_eq!(r.issuer, r.subject);
        // rcgen's defaults: 1975-01-01 to 4096-01-01.
        assert_eq!(r.not_before, Some(157_766_400));
        assert_eq!(r.not_after, Some(67_090_118_400));
        assert!(!r.detail.is_empty());
        assert!(slot.take().is_none(), "take empties the slot");
    }

    #[test]
    fn an_expired_certificate_from_a_trusted_ca_is_refused_as_expired() {
        let (ca, leaf) = ca_and_leaf(&["chat.example"], |p| {
            p.not_before = rcgen::date_time_ymd(2020, 1, 1);
            p.not_after = rcgen::date_time_ymd(2021, 1, 1);
        });
        let (v, slot) = verifier(Some(&ca), vec![]);
        assert!(check(&v, &leaf.der, "chat.example", now()).is_err());
        let r = slot.take().unwrap();
        assert_eq!(r.reason, "expired");
        assert_eq!(r.issuer, "CN=Test Root");
        assert_eq!(r.not_after, Some(1_609_459_200));
    }

    #[test]
    fn a_certificate_not_yet_valid_is_refused_as_such() {
        let (ca, leaf) = ca_and_leaf(&["chat.example"], |p| {
            p.not_before = rcgen::date_time_ymd(2090, 1, 1);
        });
        let (v, slot) = verifier(Some(&ca), vec![]);
        assert!(check(&v, &leaf.der, "chat.example", now()).is_err());
        assert_eq!(slot.take().unwrap().reason, "not_yet_valid");
    }

    #[test]
    fn a_trusted_certificate_for_another_name_is_refused_as_a_hostname_mismatch() {
        let (ca, leaf) = ca_and_leaf(&["other.example"], |_| ());
        let (v, slot) = verifier(Some(&ca), vec![]);
        assert!(check(&v, &leaf.der, "chat.example", now()).is_err());
        let r = slot.take().unwrap();
        assert_eq!(r.reason, "hostname_mismatch");
        assert_eq!(r.host, "chat.example");
    }

    #[test]
    fn a_certificate_that_verifies_needs_no_override_and_leaves_no_report() {
        let (ca, leaf) = ca_and_leaf(&["chat.example"], |_| ());
        let (v, slot) = verifier(Some(&ca), vec![]);
        check(&v, &leaf.der, "chat.example", now()).unwrap();
        assert!(slot.peek().is_none());
    }

    #[test]
    fn a_pin_of_the_exact_leaf_accepts_it_whatever_its_errors() {
        let expired_wrong_name = self_signed(&["somewhere.else"], |p| {
            p.not_after = rcgen::date_time_ymd(2001, 1, 1);
        });
        let (v, slot) = verifier(None, vec![pin("Chat.Example", &expired_wrong_name.der)]);
        check(&v, &expired_wrong_name.der, "chat.example", now()).unwrap();
        assert!(slot.peek().is_none());
    }

    #[test]
    fn a_unicode_domain_is_verified_and_pinned_as_its_a_label() {
        assert_eq!(server_name("münchen.example").unwrap().to_str(), "xn--mnchen-3ya.example");
        assert_eq!(server_name("chat.example").unwrap().to_str(), "chat.example");
        assert_eq!(server_name("127.0.0.1").unwrap().to_str(), "127.0.0.1");
        // An IPv6 literal domain (anotherim-js #228): checked as the address.
        assert_eq!(server_name("[::1]").unwrap().to_str(), "::1");
        assert_eq!(unbracket("[::1]"), "::1");
        assert_eq!(unbracket("[not-an-address]"), "[not-an-address]");
        assert_eq!(unbracket("localhost"), "localhost");
        assert!(server_name("bad name.example").is_err());
        let at = |v: &TrustingVerifier, der: &[u8], host: &str| {
            let name = server_name(host).unwrap();
            v.verify_server_cert(&CertificateDer::from(der.to_vec()), &[], &name, &[], UnixTime::now()).map(|_| ())
        };
        // A CA-verified leaf for the A-label is the U-label domain's.
        let (ca, leaf) = ca_and_leaf(&["xn--mnchen-3ya.example"], |_| ());
        let (v, _) = verifier(Some(&ca), vec![]);
        at(&v, &leaf.der, "münchen.example").unwrap();
        // A pin written with the U-label answers the connection's A-label.
        let c = self_signed(&["xn--mnchen-3ya.example"], |_| ());
        let (v, slot) = verifier(None, vec![pin("München.example", &c.der)]);
        at(&v, &c.der, "münchen.example").unwrap();
        assert!(slot.peek().is_none());
    }

    /// A DER TLV, short or long form length.
    fn der(tag: u8, content: &[u8]) -> Vec<u8> {
        let mut out = vec![tag];
        let n = content.len();
        if n < 0x80 {
            out.push(n as u8);
        } else {
            out.extend([0x82, (n >> 8) as u8, n as u8]);
        }
        out.extend_from_slice(content);
        out
    }

    /// A subjectAltName of `dns` DNS-IDs, otherNames {oid, tag, text}.
    fn san(dns: &[&str], other: &[(&[u8], u8, &str)]) -> rcgen::CustomExtension {
        let mut names = Vec::new();
        for d in dns {
            names.extend(der(0x82, d.as_bytes()));
        }
        for (oid, tag, text) in other {
            let mut on = der(0x06, oid);
            on.extend(der(0xa0, &der(*tag, text.as_bytes())));
            names.extend(der(0xa0, &on));
        }
        rcgen::CustomExtension::from_oid_content(&[2, 5, 29, 17], der(0x30, &names))
    }

    /// RFC 6120 §13.7.2.1 / RFC 6125 §6: a CA-verified leaf whose
    /// DNS-IDs are the provider's own and which names the account's domain
    /// as an SRV-ID (IA5String) or an XmppAddr (UTF8String) is the domain's
    /// on an XMPP stream; not on an HTTPS or WebSocket connection, not for
    /// another domain, and not when the chain itself does not verify.
    #[test]
    fn an_xmpp_stream_accepts_the_domain_named_as_an_srv_id_or_an_xmpp_addr() {
        let ext = |other: &[(&[u8], u8, &str)]| {
            let e = san(&["xmpp.provider.example"], other);
            move |p: &mut rcgen::CertificateParams| p.custom_extensions.push(e)
        };
        let at = |v: &TrustingVerifier, der: &[u8], host: &str| {
            let name = server_name(host).unwrap();
            v.verify_server_cert(&CertificateDer::from(der.to_vec()), &[], &name, &[], UnixTime::now()).map(|_| ())
        };
        let (ca, srv) = ca_and_leaf(&[], ext(&[(OID_DNS_SRV, 0x16, "_xmpp-client.chat.example")]));
        let (ca2, srvs) = ca_and_leaf(&[], ext(&[(OID_DNS_SRV, 0x16, "_XMPPS-client.Chat.Example")]));
        let (ca3, addr) = ca_and_leaf(&[], ext(&[(OID_XMPP_ADDR, 0x0c, "chat.example")]));
        let xmpp = |root: &[u8]| {
            let (v, slot) = verifier(Some(root), vec![]);
            (v.with_xmpp_ids(true), slot)
        };
        let (v, slot) = xmpp(&ca);
        at(&v, &srv.der, "chat.example").unwrap();
        assert!(slot.peek().is_none());
        // The provider's own name is still its own.
        at(&v, &srv.der, "xmpp.provider.example").unwrap();
        // Another domain is a mismatch, reported as one.
        assert!(at(&v, &srv.der, "other.example").is_err());
        assert_eq!(slot.take().unwrap().reason, "hostname_mismatch");
        at(&xmpp(&ca2).0, &srvs.der, "chat.example").unwrap();
        at(&xmpp(&ca3).0, &addr.der, "chat.example").unwrap();
        // Not on a connection that is not an XMPP stream's.
        let (plain, _) = verifier(Some(&ca), vec![]);
        assert!(at(&plain, &srv.der, "chat.example").is_err());
        // An SRV-ID for another service is no XMPP client identity.
        let (ca4, smtp) = ca_and_leaf(&[], ext(&[(OID_DNS_SRV, 0x16, "_submission.chat.example")]));
        assert!(at(&xmpp(&ca4).0, &smtp.der, "chat.example").is_err());
        // The chain still has to verify: a self-signed one naming the SRV-ID is refused.
        let e = san(&["xmpp.provider.example"], &[(OID_DNS_SRV, 0x16, "_xmpp-client.chat.example")]);
        let selfs = self_signed(&[], move |p| p.custom_extensions.push(e));
        let (v, slot) = xmpp(&ca);
        assert!(at(&v, &selfs.der, "chat.example").is_err());
        assert_eq!(slot.take().unwrap().reason, "self_signed");
        // What the walk reads.
        let names = subject_alt_names(&srv.der).unwrap();
        assert_eq!(names.dns, vec!["xmpp.provider.example".to_owned()]);
        assert_eq!(names.srv, vec!["_xmpp-client.chat.example".to_owned()]);
        assert!(subject_alt_names(b"\x30\x00").is_none());
    }

    /// webpki applies an intermediate's nameConstraints to the
    /// DNS-IDs, never to an otherName, so a sub-CA constrained to its own
    /// names could issue a leaf naming another domain as an SRV-ID beside a
    /// DNS-ID it may issue. A chain with a name-constrained intermediate is
    /// not taken on an SRV-ID or XmppAddr; the same chain without the
    /// constraint is.
    #[test]
    fn an_srv_id_under_a_name_constrained_intermediate_is_not_the_domain() {
        let chain = |constrained: bool| {
            let mut root = rcgen::CertificateParams::new(Vec::<String>::new()).unwrap();
            root.is_ca = rcgen::IsCa::Ca(rcgen::BasicConstraints::Unconstrained);
            root.distinguished_name.push(rcgen::DnType::CommonName, "Test Root");
            let root_key = rcgen::KeyPair::generate().unwrap();
            let root_cert = root.self_signed(&root_key).unwrap();
            let root_issuer = rcgen::Issuer::new(root, root_key);
            let mut inter = rcgen::CertificateParams::new(Vec::<String>::new()).unwrap();
            inter.is_ca = rcgen::IsCa::Ca(rcgen::BasicConstraints::Unconstrained);
            inter.distinguished_name.push(rcgen::DnType::CommonName, "Provider Sub-CA");
            if constrained {
                inter.name_constraints = Some(rcgen::NameConstraints {
                    permitted_subtrees: vec![rcgen::GeneralSubtree::DnsName("provider.example".into())],
                    excluded_subtrees: vec![],
                });
            }
            let inter_key = rcgen::KeyPair::generate().unwrap();
            let inter_cert = inter.signed_by(&inter_key, &root_issuer).unwrap();
            let inter_issuer = rcgen::Issuer::new(inter, inter_key);
            let mut p = rcgen::CertificateParams::new(Vec::<String>::new()).unwrap();
            p.distinguished_name.push(rcgen::DnType::CommonName, "xmpp.provider.example");
            p.custom_extensions
                .push(san(&["xmpp.provider.example"], &[(OID_DNS_SRV, 0x16, "_xmpp-client.victim.example")]));
            let k = rcgen::KeyPair::generate().unwrap();
            let leaf = p.signed_by(&k, &inter_issuer).unwrap();
            (root_cert.der().to_vec(), inter_cert.der().to_vec(), leaf.der().to_vec())
        };
        let at = |root: &[u8], inter: &[u8], leaf: &[u8], host: &str| {
            let (v, _) = verifier(Some(root), vec![]);
            let v = v.with_xmpp_ids(true);
            let name = server_name(host).unwrap();
            v.verify_server_cert(
                &CertificateDer::from(leaf.to_vec()),
                &[CertificateDer::from(inter.to_vec())],
                &name,
                &[],
                UnixTime::now(),
            )
            .map(|_| ())
        };
        let (root, inter, leaf) = chain(false);
        at(&root, &inter, &leaf, "victim.example").unwrap();
        let (root, inter, leaf) = chain(true);
        assert!(has_name_constraints(&inter));
        // The provider's own name, inside the constraint, is still its own.
        at(&root, &inter, &leaf, "xmpp.provider.example").unwrap();
        assert!(at(&root, &inter, &leaf, "victim.example").is_err());
    }

    /// The same, with the constraint on the trust anchor itself (a private
    /// CA the user or an MDM installed, limited to the company's names):
    /// webpki applies the anchor's nameConstraints to DNS-IDs alone too, so
    /// its leaf naming another domain as an SRV-ID is not that domain.
    #[test]
    fn an_srv_id_under_a_name_constrained_anchor_is_not_the_domain() {
        let chain = |constrained: bool| {
            let mut root = rcgen::CertificateParams::new(Vec::<String>::new()).unwrap();
            root.is_ca = rcgen::IsCa::Ca(rcgen::BasicConstraints::Unconstrained);
            root.distinguished_name.push(rcgen::DnType::CommonName, "Company Root");
            if constrained {
                root.name_constraints = Some(rcgen::NameConstraints {
                    permitted_subtrees: vec![rcgen::GeneralSubtree::DnsName("provider.example".into())],
                    excluded_subtrees: vec![],
                });
            }
            let root_key = rcgen::KeyPair::generate().unwrap();
            let root_cert = root.self_signed(&root_key).unwrap();
            let root_issuer = rcgen::Issuer::new(root, root_key);
            let mut p = rcgen::CertificateParams::new(Vec::<String>::new()).unwrap();
            p.distinguished_name.push(rcgen::DnType::CommonName, "xmpp.provider.example");
            p.custom_extensions
                .push(san(&["xmpp.provider.example"], &[(OID_DNS_SRV, 0x16, "_xmpp-client.victim.example")]));
            let k = rcgen::KeyPair::generate().unwrap();
            let leaf = p.signed_by(&k, &root_issuer).unwrap();
            (root_cert.der().to_vec(), leaf.der().to_vec())
        };
        let at = |root: &[u8], leaf: &[u8], host: &str| {
            let (v, _) = verifier(Some(root), vec![]);
            let v = v.with_xmpp_ids(true);
            let name = server_name(host).unwrap();
            v.verify_server_cert(&CertificateDer::from(leaf.to_vec()), &[], &name, &[], UnixTime::now()).map(|_| ())
        };
        let (root, leaf) = chain(false);
        at(&root, &leaf, "victim.example").unwrap();
        let (root, leaf) = chain(true);
        assert!(has_name_constraints(&root));
        at(&root, &leaf, "xmpp.provider.example").unwrap();
        assert!(at(&root, &leaf, "victim.example").is_err());
    }

    #[test]
    fn a_pin_does_not_accept_a_different_certificate_or_the_same_one_on_another_host() {
        let pinned = self_signed(&["chat.example"], |_| ());
        let other = self_signed(&["chat.example"], |_| ());
        let (v, slot) = verifier(None, vec![pin("chat.example", &pinned.der)]);
        assert!(check(&v, &other.der, "chat.example", now()).is_err());
        let r = slot.take().unwrap();
        assert_eq!(r.sha256, fingerprint(&other.der), "the report is of what was presented");
        assert!(check(&v, &pinned.der, "upload.chat.example", now()).is_err());
    }

    fn exception(host: &str, der: &[u8], until: u64) -> CertOverride {
        CertOverride { host: host.into(), sha256: None, ignore_until: Some(until), ignore_sha256: Some(fingerprint(der)) }
    }

    #[test]
    fn an_exception_accepts_the_leaf_it_names_on_its_host_until_it_ends() {
        let c = self_signed(&["chat.example"], |_| ());
        let t = now();
        let (v, slot) = verifier(None, vec![exception("chat.example", &c.der, t + 7 * 86_400)]);
        check(&v, &c.der, "chat.example", t).unwrap();
        check(&v, &c.der, "chat.example", t + 3600).unwrap();
        assert!(slot.peek().is_none());
        assert!(check(&v, &c.der, "elsewhere.example", t).is_err(), "only on its host");
    }

    /// The substituted certificate an attacker in the middle presents while
    /// the user's exception for the host runs: refused, and reported.
    #[test]
    fn an_exception_refuses_and_reports_another_certificate_on_its_host() {
        let shown = self_signed(&["chat.example"], |_| ());
        let rogue = self_signed(&["chat.example"], |_| ());
        let t = now();
        let (v, slot) = verifier(None, vec![exception("chat.example", &shown.der, t + 3600)]);
        assert!(check(&v, &rogue.der, "chat.example", t).is_err());
        assert_eq!(slot.take().unwrap().sha256, fingerprint(&rogue.der));
    }

    #[test]
    fn an_exception_bound_to_no_leaf_accepts_nothing() {
        let c = self_signed(&["chat.example"], |_| ());
        let t = now();
        let exc = CertOverride { host: "chat.example".into(), sha256: None, ignore_until: Some(t + 3600), ignore_sha256: None };
        let (v, slot) = verifier(None, vec![exc]);
        assert!(check(&v, &c.der, "chat.example", t).is_err());
        assert_eq!(slot.take().unwrap().reason, "self_signed");
    }

    #[test]
    fn an_exception_that_has_ended_accepts_nothing_and_the_refusal_is_reported_again() {
        let c = self_signed(&["chat.example"], |_| ());
        let t = now();
        let (v, slot) = verifier(None, vec![exception("chat.example", &c.der, t)]);
        assert!(check(&v, &c.der, "chat.example", t).is_err(), "the end itself is outside it");
        assert_eq!(slot.take().unwrap().reason, "self_signed");
    }

    /// What the stream reads to keep to channel-bound mechanisms: raised by
    /// an exception, by nothing else -- not by a certificate that verifies,
    /// and not by a pin, even one listed after an exception for its host.
    #[test]
    fn only_an_exception_raises_the_exception_flag_and_a_pin_wins_over_one() {
        let c = self_signed(&["chat.example"], |_| ());
        let t = now();
        let exc = exception("chat.example", &c.der, t + 3600);
        let flagged = |v: TrustingVerifier, der: &[u8]| {
            let flag = ExceptionFlag::default();
            let v = v.with_exception_flag(flag.clone());
            check(&v, der, "chat.example", t).unwrap();
            flag.get()
        };
        assert!(flagged(verifier(None, vec![exc.clone()]).0, &c.der), "an exception decided it");
        assert!(!flagged(verifier(None, vec![exc, pin("chat.example", &c.der)]).0, &c.der), "the pin decided it");
        let other = self_signed(&["chat.example"], |_| ());
        let other_exc = exception("chat.example", &other.der, t + 3600);
        assert!(flagged(verifier(None, vec![pin("chat.example", &c.der), other_exc]).0, &other.der), "not the pinned leaf");
        let (ca, leaf) = ca_and_leaf(&["chat.example"], |_| ());
        assert!(!flagged(verifier(Some(&ca), vec![]).0, &leaf.der), "verified normally");
    }

    #[test]
    fn fingerprints_read_back_in_either_case_with_or_without_colons() {
        let d = fingerprint(b"abc");
        let hex = fingerprint_hex(&d);
        assert!(hex.starts_with("BA:78:16:BF"));
        assert_eq!(parse_fingerprint(&hex), Some(d));
        assert_eq!(parse_fingerprint(&hex.replace(':', "").to_lowercase()), Some(d));
        assert_eq!(parse_fingerprint("BA:78"), None);
        assert_eq!(parse_fingerprint(&"zz".repeat(32)), None);
        // A sign is not a hex digit, though from_str_radix takes one.
        assert_eq!(parse_fingerprint(&"+f".repeat(32)), None);
        assert_eq!(parse_fingerprint(&"-0".repeat(32)), None);
    }

    #[test]
    fn a_certificate_that_is_not_der_is_still_reported_by_its_fingerprint() {
        let (v, slot) = verifier(None, vec![]);
        assert!(check(&v, b"not a certificate", "chat.example", now()).is_err());
        let r = slot.take().unwrap();
        assert_eq!(r.sha256, fingerprint(b"not a certificate"));
        assert_eq!((r.subject.as_str(), r.not_after), ("", None));
        assert_eq!(r.reason, "other");
    }

    // -- the handshake signature is still the normal verifier's -------------

    #[derive(Debug)]
    struct Mismatched(Arc<rustls::sign::CertifiedKey>);
    impl rustls::server::ResolvesServerCert for Mismatched {
        fn resolve(&self, _: rustls::server::ClientHello<'_>) -> Option<Arc<rustls::sign::CertifiedKey>> {
            Some(self.0.clone())
        }
    }

    fn server_presenting(cert: &[u8], key: PrivateKeyDer<'static>) -> ServerConnection {
        let provider = rustls::crypto::aws_lc_rs::default_provider();
        let signing = provider.key_provider.load_private_key(key).unwrap();
        let ck = rustls::sign::CertifiedKey::new(vec![CertificateDer::from(cert.to_vec())], signing);
        let config = ServerConfig::builder().with_no_client_auth().with_cert_resolver(Arc::new(Mismatched(Arc::new(ck))));
        ServerConnection::new(Arc::new(config)).unwrap()
    }

    fn client_with(overrides: Vec<CertOverride>, slot: RejectionSlot) -> ClientConnection {
        let (v, _) = verifier(None, vec![]);
        let v = TrustingVerifier::new(v.inner, overrides, slot);
        let config = rustls::ClientConfig::builder()
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(v))
            .with_no_client_auth();
        ClientConnection::new(Arc::new(config), ServerName::try_from("chat.example").unwrap()).unwrap()
    }

    /// Shuttle records until both sides are done; the client's error if it
    /// failed, or the server's. Sixteen rounds is far more than a handshake
    /// takes: one that is still going is a broken test.
    fn handshake(c: &mut ClientConnection, s: &mut ServerConnection) -> Result<(), TlsError> {
        let mut rounds = 0;
        loop {
            rounds += 1;
            assert!(rounds <= 16, "the handshake did not finish");
            let mut buf = Vec::new();
            while c.wants_write() {
                c.write_tls(&mut buf).unwrap();
            }
            let mut rd = &buf[..];
            while !rd.is_empty() {
                s.read_tls(&mut rd).unwrap();
            }
            s.process_new_packets().map_err(|e| TlsError::General(format!("server failed: {e}")))?;
            let mut buf = Vec::new();
            while s.wants_write() {
                s.write_tls(&mut buf).unwrap();
            }
            let mut rd = &buf[..];
            while !rd.is_empty() {
                c.read_tls(&mut rd).unwrap();
            }
            c.process_new_packets()?;
            if !c.is_handshaking() && !s.is_handshaking() {
                return Ok(());
            }
        }
    }

    #[test]
    fn a_pinned_certificate_completes_a_real_handshake() {
        let c = self_signed(&["chat.example"], |_| ());
        let mut server = server_presenting(&c.der, c.key.clone_key());
        let slot = RejectionSlot::default();
        let mut client = client_with(vec![pin("chat.example", &c.der)], slot.clone());
        handshake(&mut client, &mut server).unwrap();
        assert!(slot.peek().is_none());
    }

    #[test]
    fn a_pinned_certificate_presented_without_its_key_still_fails_the_signature_check() {
        let c = self_signed(&["chat.example"], |_| ());
        let impostor = self_signed(&["chat.example"], |_| ());
        // The pinned certificate, but the handshake signed with another key:
        // someone who copied the certificate and not the key.
        let mut server = server_presenting(&c.der, impostor.key);
        let slot = RejectionSlot::default();
        let mut client = client_with(vec![pin("chat.example", &c.der)], slot.clone());
        let r = handshake(&mut client, &mut server);
        assert!(r.is_err(), "{r:?}");
        assert!(slot.peek().is_none(), "the certificate itself was accepted; the signature is what failed");
    }

    #[test]
    fn an_exception_does_not_excuse_the_signature_either() {
        let c = self_signed(&["chat.example"], |_| ());
        let impostor = self_signed(&["chat.example"], |_| ());
        let mut server = server_presenting(&c.der, impostor.key);
        let mut client = client_with(vec![exception("chat.example", &c.der, now() + 3600)], RejectionSlot::default());
        assert!(handshake(&mut client, &mut server).is_err());
    }

    /// RFC 5929 §4.1: the certificate's own signature hash, SHA-256 in
    /// place of a weaker one. rcgen signs with the key's algorithm, so the
    /// key picks the hash.
    #[test]
    fn the_end_point_binding_hashes_with_the_certificates_signature_hash() {
        use sha2::Sha384;
        let made = |alg: &'static rcgen::SignatureAlgorithm| {
            let key = rcgen::KeyPair::generate_for(alg).unwrap();
            let params = rcgen::CertificateParams::new(vec!["example.test".to_string()]).unwrap();
            params.self_signed(&key).unwrap().der().to_vec()
        };
        let p256 = made(&rcgen::PKCS_ECDSA_P256_SHA256);
        assert_eq!(end_point_hash(&p256), Some(EndPointHash::Sha256));
        assert_eq!(tls_server_end_point(&p256), Some(Sha256::digest(&p256).to_vec()));
        let p384 = made(&rcgen::PKCS_ECDSA_P384_SHA384);
        assert_eq!(end_point_hash(&p384), Some(EndPointHash::Sha384));
        assert_eq!(tls_server_end_point(&p384), Some(Sha384::digest(&p384).to_vec()));
        let ed = made(&rcgen::PKCS_ED25519);
        assert_eq!(tls_server_end_point(&ed), Some(Sha256::digest(&ed).to_vec()), "no hash of its own: SHA-256");
        // Not a certificate at all: no binding, never a panic.
        assert_eq!(tls_server_end_point(b"junk"), None);
    }

    #[test]
    fn dates_convert_the_way_the_calendar_says() {
        assert_eq!(days_from_civil(1970, 1, 1), 0);
        assert_eq!(days_from_civil(2000, 3, 1), 11_017);
        assert_eq!(time_of(0x17, b"491231235959Z"), Some(2_524_607_999));
        assert_eq!(time_of(0x17, b"500101000000Z"), Some(-631_152_000));
        assert_eq!(time_of(0x18, b"20210101000000Z"), Some(1_609_459_200));
        assert_eq!(time_of(0x18, b"2021010100000Z"), None);
        assert_eq!(time_of(0x17, b"211301000000Z"), None);
    }

    #[test]
    fn names_render_known_attributes_by_label_and_others_dotted() {
        assert_eq!(oid_dotted(&[0x2b, 0x06, 0x01, 0x04, 0x01, 0x82, 0x37]), "1.3.6.1.4.1.311");
        assert_eq!(string_of(0x1e, &[0, b'h', 0, b'i']), "hi");
        assert_eq!(string_of(0x14, &[0xe9]), "é");
        assert_eq!(string_of(0x04, &[0xab]), "ab");
    }
    /// One DER element with a short-form length.
    fn tlv(tag: u8, content: &[u8]) -> Vec<u8> {
        assert!(content.len() < 0x80);
        [&[tag, content.len() as u8][..], content].concat()
    }

    /// Just enough of a certificate for `end_point_hash`: an empty
    /// tbsCertificate and the outer signatureAlgorithm `oid` with `params`.
    fn signed_with(oid: &[u8], params: &[u8]) -> Vec<u8> {
        let alg = tlv(0x30, &[tlv(0x06, oid), params.to_vec()].concat());
        tlv(0x30, &[tlv(0x30, &[]), alg].concat())
    }

    #[test]
    fn the_end_point_binding_reads_sha512_and_the_hash_rsassa_pss_names() {
        use sha2::Sha512;
        const RSA_SHA512: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0d];
        const ECDSA_SHA512: &[u8] = &[0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x04];
        const RSA_PSS: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0a];
        const SHA384: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02];
        const SHA512: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03];
        const SHA1: &[u8] = &[0x2b, 0x0e, 0x03, 0x02, 0x1a];
        let pss = |hash: &[u8]| tlv(0x30, &tlv(0xa0, &tlv(0x30, &tlv(0x06, hash))));
        for oid in [RSA_SHA512, ECDSA_SHA512] {
            let der = signed_with(oid, &[]);
            assert_eq!(end_point_hash(&der), Some(EndPointHash::Sha512));
            assert_eq!(tls_server_end_point(&der), Some(Sha512::digest(&der).to_vec()));
        }
        assert_eq!(end_point_hash(&signed_with(RSA_PSS, &pss(SHA384))), Some(EndPointHash::Sha384));
        assert_eq!(end_point_hash(&signed_with(RSA_PSS, &pss(SHA512))), Some(EndPointHash::Sha512));
        // SHA-1 named, or the hash left to its SHA-1 default: SHA-256, as for
        // any weaker hash.
        assert_eq!(end_point_hash(&signed_with(RSA_PSS, &pss(SHA1))), Some(EndPointHash::Sha256));
        assert_eq!(end_point_hash(&signed_with(RSA_PSS, &tlv(0x30, &[]))), Some(EndPointHash::Sha256));
        assert_eq!(end_point_hash(&signed_with(RSA_PSS, &[])), Some(EndPointHash::Sha256));
    }

    /// RFC 5929 §4.1: the certificate's own
    /// hash, SHA-256 only for MD5 and SHA-1, and no binding for an algorithm
    /// this does not know rather than a SHA-256 the server would not compute.
    #[test]
    fn the_end_point_binding_takes_sha224_maps_md5_and_sha1_and_refuses_the_unknown() {
        use sha2::Sha224;
        const RSA_MD5: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x04];
        const RSA_SHA1: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x05];
        const RSA_SHA224: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0e];
        const RSA_SHA256: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0b];
        const ECDSA_SHA1: &[u8] = &[0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x01];
        const ECDSA_SHA224: &[u8] = &[0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x01];
        const RSA_PSS: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0a];
        const SHA224: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x04];
        const SHA3_256: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x08];
        // ecdsa-with-SHA3-256, id-RSASSA-PKCS1-v1_5-with-sha3-256, MD2 with RSA.
        const ECDSA_SHA3_256: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x03, 0x0a];
        const RSA_SHA3_256: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x03, 0x0e];
        const RSA_MD2: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x02];
        let pss = |hash: &[u8]| tlv(0x30, &tlv(0xa0, &tlv(0x30, &tlv(0x06, hash))));
        for oid in [RSA_SHA224, ECDSA_SHA224] {
            let der = signed_with(oid, &[]);
            assert_eq!(tls_server_end_point(&der), Some(Sha224::digest(&der).to_vec()));
        }
        assert_eq!(end_point_hash(&signed_with(RSA_PSS, &pss(SHA224))), Some(EndPointHash::Sha224));
        for oid in [RSA_MD5, RSA_SHA1, ECDSA_SHA1, RSA_SHA256] {
            let der = signed_with(oid, &[]);
            assert_eq!(tls_server_end_point(&der), Some(Sha256::digest(&der).to_vec()));
        }
        for oid in [ECDSA_SHA3_256, RSA_SHA3_256, RSA_MD2] {
            assert_eq!(tls_server_end_point(&signed_with(oid, &[])), None);
        }
        assert_eq!(tls_server_end_point(&signed_with(RSA_PSS, &pss(SHA3_256))), None);
        assert_eq!(tls_server_end_point(&signed_with(RSA_PSS, &tlv(0x04, &[]))), None, "PSS parameters that are not a SEQUENCE");
    }

    #[test]
    fn a_certificate_from_an_unknown_ca_is_refused_as_an_unknown_issuer_not_as_self_signed() {
        // The default store's unrelated root shares the leaf's issuer name
        // (then the signature is what fails); this one names someone else.
        let (_, leaf) = ca_and_leaf(&["chat.example"], |_| ());
        let other_root = self_signed(&["other-root.example"], |_| ());
        let (v, slot) = verifier(Some(&other_root.der), vec![]);
        assert!(check(&v, &leaf.der, "chat.example", now()).is_err());
        let r = slot.take().unwrap();
        assert_eq!(r.reason, "unknown_issuer", "{}", r.detail);
        assert_eq!(r.issuer, "CN=Test Root");
    }

    #[test]
    fn every_refusal_has_its_reason_and_one_that_is_not_about_the_certificate_is_other() {
        assert_eq!(reason_of(&TlsError::InvalidCertificate(CertificateError::Revoked), false), "revoked");
        assert_eq!(reason_of(&TlsError::InvalidCertificate(CertificateError::UnknownIssuer), true), "self_signed");
        assert_eq!(reason_of(&TlsError::InvalidCertificate(CertificateError::UnknownIssuer), false), "unknown_issuer");
        assert_eq!(reason_of(&TlsError::InvalidCertificate(CertificateError::BadSignature), false), "other");
        assert_eq!(reason_of(&TlsError::General("socket closed".into()), false), "other");
    }

    #[test]
    fn a_der_length_of_no_bytes_or_more_than_four_is_not_read() {
        assert_eq!(der_next(&[0x04, 0x81, 0x01, 0xab]), Some((0x04, &[0xab][..], &[][..])));
        assert_eq!(der_next(&[0x04, 0x80, 0x00, 0x00]), None, "indefinite length is BER, not DER");
        assert_eq!(der_next(&[0x04, 0x85, 0, 0, 0, 0, 1, 0xab]), None);
        assert_eq!(der_next(&[0x04, 0x02, 0xab]), None, "shorter than it says");
    }

    #[test]
    fn every_known_attribute_has_its_label() {
        for (oid, label) in [
            (&[0x55, 0x04, 0x03][..], "CN"),
            (&[0x55, 0x04, 0x05], "serialNumber"),
            (&[0x55, 0x04, 0x06], "C"),
            (&[0x55, 0x04, 0x07], "L"),
            (&[0x55, 0x04, 0x08], "ST"),
            (&[0x55, 0x04, 0x0a], "O"),
            (&[0x55, 0x04, 0x0b], "OU"),
            (&[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x01], "emailAddress"),
            (&[0x55, 0x04, 0x2a], "2.5.4.42"),
        ] {
            assert_eq!(oid_label(oid), label);
        }
    }

    #[test]
    fn a_name_skips_attributes_it_cannot_read_and_keeps_the_rest() {
        const CN: &[u8] = &[0x55, 0x04, 0x03];
        let atv = |oid: &[u8], v: &[u8]| tlv(0x30, &[tlv(0x06, oid), tlv(0x0c, v)].concat());
        let no_oid = tlv(0x30, &tlv(0x02, &[1]));
        let no_value = tlv(0x30, &tlv(0x06, CN));
        let name = [
            tlv(0x31, &[no_oid.clone(), atv(CN, b"chat.example")].concat()),
            tlv(0x31, &[no_value.clone(), no_oid].concat()),
            tlv(0x31, &[atv(&[0x55, 0x04, 0x0a], b"Org"), no_value].concat()),
        ]
        .concat();
        assert_eq!(name_text(&name), "CN=chat.example, O=Org");
    }

    #[test]
    fn a_bmp_string_of_odd_length_ends_in_a_replacement_character() {
        assert_eq!(string_of(0x1e, &[0, b'h', 0]), "h\u{fffd}");
        assert_eq!(string_of(0x0c, "Zürich".as_bytes()), "Zürich");
    }

    #[test]
    fn a_leaf_that_is_not_der_is_described_by_its_fingerprint_alone() {
        let r = describe("chat.example", b"not a certificate");
        assert_eq!((r.host.as_str(), r.reason, r.detail.as_str()), ("chat.example", "", ""));
        assert_eq!(r.sha256, fingerprint(b"not a certificate"));
        assert_eq!((r.subject.as_str(), r.issuer.as_str(), r.not_before, r.not_after), ("", "", None, None));
    }
}
