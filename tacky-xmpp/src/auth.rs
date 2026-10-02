//! SASL mechanism selection.
//!
//! The password mechanisms come from the `sasl` crate. SCRAM is the one place
//! in this library where hand-rolling would be reckless: it is a challenge
//! -response protocol over PBKDF2 and HMAC where a subtle mistake produces a
//! handshake that still succeeds while proving nothing.
//!
//! The one mechanism written here is `HT-SHA-256-*` (the "Hashed Token"
//! family of `draft-schmaus-kitten-sasl-ht`, which XEP-0484 FAST builds on):
//! a single HMAC each way, small enough to read in one sitting and with a
//! known-answer test below, and not in the `sasl` crate at all.

use sasl::client::{Mechanism, MechanismError};
use sasl::client::mechanisms::{Plain, Scram};
use sasl::common::ChannelBinding;
use sasl::common::scram::{ScramProvider, Sha1, Sha256};

use crate::error::Error;

/// A FAST token (XEP-0484): a server-issued secret that signs one device in
/// without its password, and what a QR code carries to a second device.
///
/// The token is only ever presented through the `HT-*` mechanism it was
/// issued for -- the channel binding is part of the mechanism name, and a
/// token issued for `HT-SHA-256-EXPR` proves nothing under `-NONE` -- so the
/// mechanism travels with it. `count` and `invalidate` are the attributes of
/// the `<fast/>` element the token is presented with; the host keeps the
/// count beside the token, since it is the host that stores both.
#[derive(Clone, PartialEq, Eq)]
pub struct FastToken {
    /// The token, as the server issued it.
    pub token: String,
    /// The mechanism it was issued for: `HT-SHA-256-NONE`, `-EXPR`, `-ENDP`
    /// or `-UNIQ`.
    pub mechanism: String,
    /// How many times this token has been presented so far, `None` (the
    /// same as 0) for one never used. Each presentation sends one more as
    /// `count` (XEP-0484 §3.3: a positive integer the client increments on
    /// every attempt with the token, so a server can refuse a replayed
    /// one), and the session reports the new figure for the host to keep.
    pub count: Option<u32>,
    /// Ask the server to invalidate this token once it has authenticated
    /// us (`invalidate='true'`), and request a replacement in the same
    /// breath. For a token the host has reason to think leaked.
    pub invalidate: bool,
    /// When the server said the token stops working (an XEP-0082 date and
    /// time), if it said. A token past it is not presented: the server
    /// would refuse it, and a refused token costs a round trip.
    pub expiry: Option<String>,
}

impl FastToken {
    /// A token as the server issued it: no count yet, nothing to invalidate.
    pub fn new(token: impl Into<String>, mechanism: impl Into<String>) -> Self {
        Self {
            token: token.into(),
            mechanism: mechanism.into(),
            count: None,
            invalidate: false,
            expiry: None,
        }
    }

    /// Whether the token's expiry is at or before `now`. A token without
    /// one, or with one this cannot read, is not known to have expired.
    pub fn expired_at(&self, now: std::time::SystemTime) -> bool {
        let Some(at) = self.expiry.as_deref().and_then(xep0082_seconds) else { return false };
        let now = now
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
            .unwrap_or(0);
        at <= now
    }
}

/// Seconds since the epoch of an XEP-0082 DateTime
/// (`CCYY-MM-DDThh:mm:ss[.sss](Z|(+|-)hh:mm)`), `None` for anything else.
pub fn xep0082_seconds(s: &str) -> Option<i64> {
    let s = s.trim();
    let num = |a: usize, b: usize| -> Option<i64> {
        let t = s.get(a..b)?;
        if t.bytes().all(|c| c.is_ascii_digit()) { t.parse().ok() } else { None }
    };
    let (y, mo, d) = (num(0, 4)?, num(5, 7)?, num(8, 10)?);
    let (h, mi, sec) = (num(11, 13)?, num(14, 16)?, num(17, 19)?);
    let sep = |i: usize, c: u8| s.as_bytes().get(i) == Some(&c);
    if !(sep(4, b'-') && sep(7, b'-') && (sep(10, b'T') || sep(10, b't')) && sep(13, b':') && sep(16, b':')) {
        return None;
    }
    if !(1..=12).contains(&mo) || !(1..=31).contains(&d) || h > 23 || mi > 59 || sec > 60 {
        return None;
    }
    let mut rest = s.get(19..)?;
    if let Some(frac) = rest.strip_prefix('.') {
        let digits = frac.bytes().take_while(u8::is_ascii_digit).count();
        if digits == 0 {
            return None;
        }
        rest = frac.get(digits..)?;
    }
    let offset = match rest {
        "Z" | "z" => 0,
        _ => {
            let sign = match rest.as_bytes().first()? {
                b'+' => 1,
                b'-' => -1,
                _ => return None,
            };
            let t = rest.get(1..)?;
            let (oh, om) = t.split_once(':')?;
            if oh.len() != 2 || om.len() != 2 {
                return None;
            }
            sign * (oh.parse::<i64>().ok()? * 3600 + om.parse::<i64>().ok()? * 60)
        }
    };
    // Days from the civil date (Howard Hinnant's algorithm).
    let y = if mo <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = (mo + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe - 719_468;
    Some(days * 86_400 + h * 3600 + mi * 60 + sec - offset)
}

impl core::fmt::Debug for FastToken {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        // A FAST token is a password with an expiry date; §4.14 applies.
        f.debug_struct("FastToken")
            .field("token", &"<redacted>")
            .field("mechanism", &self.mechanism)
            .field("count", &self.count)
            .field("invalidate", &self.invalidate)
            .field("expiry", &self.expiry)
            .finish()
    }
}

/// Credentials for a session.
#[derive(Clone)]
pub struct Credentials {
    /// The localpart, not the full JID.
    pub username: String,
    /// The password. May be empty when a [`FastToken`] is held: a device
    /// signed in from a QR code never had one.
    pub password: String,
    /// A FAST token, tried first when the server offers the mechanism it was
    /// issued for; the password is the fallback when the token is refused.
    pub fast_token: Option<FastToken>,
}

impl Credentials {
    /// Username and password, no token.
    pub fn new(username: impl Into<String>, password: impl Into<String>) -> Self {
        Self {
            username: username.into(),
            password: password.into(),
            fast_token: None,
        }
    }
}

impl core::fmt::Debug for Credentials {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        // §4.14: never log the credential, and that includes Debug -- a derive
        // three structs up is how passwords reach bug reports.
        f.debug_struct("Credentials")
            .field("username", &self.username)
            .field("password", &"<redacted>")
            .field("fast_token", &self.fast_token)
            .finish()
    }
}

/// Pick the strongest mechanism the server offers that we can satisfy.
///
/// Order matters and is not negotiable:
///
/// 1. `SCRAM-SHA-256-PLUS`, then `SCRAM-SHA-1-PLUS` — bind the authentication
///    to the TLS channel, so a proxy holding a valid certificate still cannot
///    replay it. A binding with SHA-1 is worth more than SHA-256 without one.
/// 2. `SCRAM-SHA-256`, then `SCRAM-SHA-1` (RFC 6120 §13.8's
///    mandatory-to-implement mechanism) — prove the password without sending it.
/// 3. `PLAIN` — sends the password, so it is offered only under TLS.
///
/// A server advertising `-PLUS` while we hold no channel-binding data means the
/// exporter was unavailable; we fall back to plain SCRAM, which is a real
/// downgrade and is why the `transport` module (with the `net` feature) goes
/// out of its way to supply it through `Transport::channel_binding`.
pub fn select(
    offered: &[String],
    creds: &Credentials,
    channel_binding: ChannelBinding,
    encrypted: bool,
) -> Result<Box<dyn Mechanism + Send>, Error> {
    select_with(offered, creds, channel_binding, encrypted, None)
}

/// The name RFC 5056 gives the binding this data is for.
pub(crate) fn binding_type(channel_binding: &ChannelBinding) -> Option<&'static str> {
    match channel_binding {
        ChannelBinding::TlsExporter(_) => Some("tls-exporter"),
        ChannelBinding::TlsUnique(_) => Some("tls-unique"),
        ChannelBinding::None | ChannelBinding::Unsupported => None,
    }
}

/// [`select`], knowing which channel-binding types the server named in its
/// XEP-0440 `<sasl-channel-binding/>`, when it named any (`None` when the
/// feature was absent).
///
/// A server that names its types gets `-PLUS` only for one of them this
/// stream can compute. One that offers `-PLUS` and names types of which this
/// stream can compute none is refused when `tls-server-end-point` is not
/// among them (XEP-0440 §6 rule 6): every server must name that type, so a
/// list without it is one a man in the middle has edited. When it is named
/// the mismatch is real -- `tls-server-end-point` is a type this client
/// cannot use with SCRAM (the `sasl` crate has no such binding; an
/// `HT-SHA-256-ENDP` token can) -- and the unbound mechanism is taken with
/// gs2 `n`, which a server offering `-PLUS` accepts where it must refuse `y`
/// (RFC 5802 §6). Alpha1 signed in to such a server with PLAIN; XEP-0474's
/// hash still covers the list it was chosen from.
/// A server that names no types is taken at its mechanism list, as before
/// XEP-0440.
pub fn select_with(
    offered: &[String],
    creds: &Credentials,
    channel_binding: ChannelBinding,
    encrypted: bool,
    cb_types: Option<&[String]>,
) -> Result<Box<dyn Mechanism + Send>, Error> {
    let has = |m: &str| offered.iter().any(|o| o == m);
    let ours = binding_type(&channel_binding);
    let bindable = ours.is_some();
    let plus_offered = has("SCRAM-SHA-256-PLUS") || has("SCRAM-SHA-1-PLUS");
    let type_ok = match (ours, cb_types) {
        (Some(t), Some(types)) => types.iter().any(|x| x == t),
        (Some(_), None) => true,
        (None, _) => false,
    };

    // The server binds -PLUS to types of which this stream has none.
    let mismatch = bindable && plus_offered && !type_ok;
    if mismatch && !cb_types.is_some_and(|t| t.iter().any(|x| x == "tls-server-end-point")) {
        let named = cb_types.map(|t| t.join(", ")).unwrap_or_default();
        return Err(Error::Auth(format!(
            "the server binds SCRAM only to {named}, without the tls-server-end-point every server names, \
             and this stream can offer {} alone",
            ours.unwrap_or("nothing")
        )));
    }

    if type_ok {
        if has("SCRAM-SHA-256-PLUS") {
            let m = Scram::<Sha256>::new(creds.username.clone(), creds.password.clone(), channel_binding)
                .map_err(|e| Error::Auth(format!("{e:?}")))?;
            return Ok(Box::new(m));
        }
        if has("SCRAM-SHA-1-PLUS") {
            let m = Scram::<Sha1>::new(creds.username.clone(), creds.password.clone(), channel_binding)
                .map_err(|e| Error::Auth(format!("{e:?}")))?;
            return Ok(Box::new(m));
        }
    }

    // RFC 5802 §6: a client that could bind but was not offered -PLUS says
    // so with `y`, so a server that does offer it can tell that someone
    // stripped it from the list; `n` (no binding support at all) is only for
    // a stream with nothing to bind to.
    // A server whose -PLUS binds only to types this stream lacks is told
    // `n`: with `y` it would take the -PLUS it offers as stripped and refuse.
    let gs2 = || if bindable && !mismatch { ChannelBinding::Unsupported } else { ChannelBinding::None };
    if has("SCRAM-SHA-256") {
        let m = Scram::<Sha256>::new(creds.username.clone(), creds.password.clone(), gs2())
            .map_err(|e| Error::Auth(format!("{e:?}")))?;
        return Ok(Box::new(m));
    }
    if has("SCRAM-SHA-1") {
        let m = Scram::<Sha1>::new(creds.username.clone(), creds.password.clone(), gs2())
            .map_err(|e| Error::Auth(format!("{e:?}")))?;
        return Ok(Box::new(m));
    }

    if has("PLAIN") {
        if !encrypted {
            // Refused rather than attempted. PLAIN over a cleartext stream puts
            // the password on the wire, and a server offering it there is
            // either misconfigured or not the server you think it is.
            return Err(Error::Auth(
                "server offered only PLAIN on an unencrypted stream".into(),
            ));
        }
        return Ok(Box::new(Plain::new(
            creds.username.clone(),
            creds.password.clone(),
        )));
    }

    Err(Error::NoMechanism)
}

// ---------------------------------------------------------------------------
// XEP-0474: SASL SCRAM downgrade protection

/// The XEP-0474 hash of what the server advertised: the mechanisms sorted
/// (`i;octet`) and joined by U+001E, then U+001F and the XEP-0440
/// channel-binding types sorted and joined the same way when the server
/// named any, hashed with the SCRAM mechanism's own hash.
pub fn ssdp_hash(mechanism: &str, offered: &[String], cb_types: Option<&[String]>) -> Vec<u8> {
    let mut mechs: Vec<&str> = offered.iter().map(String::as_str).collect();
    mechs.sort_unstable();
    let mut s = mechs.join("\u{1e}");
    if let Some(types) = cb_types {
        let mut types: Vec<&str> = types.iter().map(String::as_str).collect();
        types.sort_unstable();
        s.push('\u{1f}');
        s.push_str(&types.join("\u{1e}"));
    }
    if mechanism.starts_with("SCRAM-SHA-1") {
        Sha1::hash(s.as_bytes())
    } else {
        Sha256::hash(s.as_bytes())
    }
}

/// Check a SCRAM server-first message's XEP-0474 `h` attribute against what
/// the stream saw advertised. A server that sends none has nothing to check
/// (it does not speak XEP-0474); one whose hash differs saw another list
/// than we did, which is a man in the middle editing the features, and the
/// authentication ends here (XEP-0474 §3).
pub fn check_ssdp(
    mechanism: &str,
    server_first: &[u8],
    offered: &[String],
    cb_types: Option<&[String]>,
) -> Result<(), Error> {
    use base64::Engine;
    let Ok(text) = core::str::from_utf8(server_first) else { return Ok(()) };
    let Some(h) = text.split(',').find_map(|a| a.strip_prefix("h=")) else { return Ok(()) };
    let want = base64::prelude::BASE64_STANDARD.encode(ssdp_hash(mechanism, offered, cb_types));
    if h == want {
        Ok(())
    } else {
        Err(Error::Auth(
            "SCRAM downgrade protection (XEP-0474): the server saw another mechanism list than this client did".into(),
        ))
    }
}

// ---------------------------------------------------------------------------
// HT-SHA-256-*: the FAST mechanisms

/// The channel-binding material an `HT-*` mechanism may be bound to. The
/// `sasl` crate's [`ChannelBinding`] knows `tls-unique` and `tls-exporter`;
/// `tls-server-end-point` (a hash of the server's certificate) is the third
/// name the HT family uses and lives here.
#[derive(Debug, Clone)]
pub struct HtBindings {
    /// What SCRAM `-PLUS` would use: the exporter, or `tls-unique`.
    pub channel: ChannelBinding,
    /// `tls-server-end-point` (RFC 5929 §4), when the transport can produce
    /// it: the native transports do, from the server's certificate.
    pub end_point: Option<Vec<u8>>,
    /// The exporter of a TLS 1.2 connection, which `channel` leaves out
    /// (RFC 9266 §4.2 wants the extended master secret there, and rustls
    /// does not say whether it was negotiated). Only a token already issued
    /// for `HT-SHA-256-EXPR` is presented with it, as alpha1 did: a device
    /// holding nothing else would otherwise lose its account on a server
    /// that exports under TLS 1.2 (ejabberd does). No new token is asked
    /// for with it, and SCRAM never binds to it.
    pub tls12_exporter: Option<Vec<u8>>,
}

impl Default for HtBindings {
    fn default() -> Self {
        Self {
            channel: ChannelBinding::None,
            end_point: None,
            tls12_exporter: None,
        }
    }
}

impl HtBindings {
    /// The binding data for `mechanism`, or `None` when this stream cannot
    /// satisfy it: a `-EXPR` token on a stream with no exporter is unusable,
    /// not usable with an empty binding.
    pub fn data_for(&self, mechanism: &str) -> Option<Vec<u8>> {
        match mechanism {
            "HT-SHA-256-EXPR" => self.exporter().or_else(|| self.tls12_exporter.clone()),
            m => self.request_data(m),
        }
    }

    /// The TLS 1.3 exporter, when `channel` is one.
    fn exporter(&self) -> Option<Vec<u8>> {
        match &self.channel {
            ChannelBinding::TlsExporter(d) => Some(d.clone()),
            _ => None,
        }
    }

    /// [`Self::data_for`] without the TLS 1.2 exporter: what a new token
    /// may be bound to.
    fn request_data(&self, mechanism: &str) -> Option<Vec<u8>> {
        match mechanism {
            "HT-SHA-256-NONE" => Some(Vec::new()),
            "HT-SHA-256-EXPR" => self.exporter(),
            "HT-SHA-256-UNIQ" => match &self.channel {
                ChannelBinding::TlsUnique(d) => Some(d.clone()),
                _ => None,
            },
            "HT-SHA-256-ENDP" => self.end_point.clone(),
            _ => None,
        }
    }

    /// The mechanism to ask a token for, out of what the server's `<fast/>`
    /// lists: the most strongly bound one this stream can honour. `-EXPR`
    /// first: it binds to this very connection, where `-ENDP` binds to a
    /// certificate the server may read from a file other than the one it
    /// serves (ejabberd hashes the file on disk, and Prosody falls back to
    /// it), so a renewed but unreloaded or SNI-chosen certificate would
    /// fail every `-ENDP` token. Then `-ENDP` (TLS 1.2, where the exporter
    /// is not offered), then `-NONE` -- and `-NONE` only under TLS, since
    /// without a binding the proof is the same bytes every time and a
    /// listener could replay it.
    pub fn request(&self, offered: &[String], encrypted: bool) -> Option<String> {
        let has = |m: &str| offered.iter().any(|o| o == m);
        for m in ["HT-SHA-256-EXPR", "HT-SHA-256-ENDP"] {
            if has(m) && self.request_data(m).is_some() {
                return Some(m.to_owned());
            }
        }
        if encrypted && has("HT-SHA-256-NONE") {
            return Some("HT-SHA-256-NONE".to_owned());
        }
        None
    }
}

/// `HMAC-SHA-256(token, "Initiator" || cb-data)`: what the client sends.
pub fn ht_initiator(token: &str, cb_data: &[u8]) -> Vec<u8> {
    ht_hmac(token, b"Initiator", cb_data)
}

/// `HMAC-SHA-256(token, "Responder" || cb-data)`: what the server must answer
/// with, proving it holds the token too.
pub fn ht_responder(token: &str, cb_data: &[u8]) -> Vec<u8> {
    ht_hmac(token, b"Responder", cb_data)
}

fn ht_hmac(token: &str, role: &[u8], cb_data: &[u8]) -> Vec<u8> {
    let mut msg = Vec::with_capacity(role.len() + cb_data.len());
    msg.extend_from_slice(role);
    msg.extend_from_slice(cb_data);
    // HMAC accepts a key of any length, so the only error the provider can
    // report cannot happen here.
    Sha256::hmac(&msg, token.as_bytes()).unwrap_or_default()
}

/// Compare without leaking where the first difference is.
fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

/// The client side of one `HT-SHA-256-*` exchange.
///
/// One message each way: the initial response is `authcid NUL
/// HMAC(token, "Initiator" || cb-data)`, and the success carries
/// `HMAC(token, "Responder" || cb-data)`, which is checked -- a server that
/// did not know the token cannot produce it, and skipping the check would
/// let anyone who could forge a `<success/>` claim to be our server.
pub struct HashedToken {
    name: String,
    username: String,
    token: String,
    cb_data: Vec<u8>,
    sent: bool,
}

impl core::fmt::Debug for HashedToken {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("HashedToken")
            .field("name", &self.name)
            .field("username", &self.username)
            .finish_non_exhaustive()
    }
}

impl HashedToken {
    /// A mechanism named `mechanism` for `token`, bound to `cb_data` (empty
    /// for `-NONE`).
    pub fn new(
        mechanism: impl Into<String>,
        username: impl Into<String>,
        token: impl Into<String>,
        cb_data: Vec<u8>,
    ) -> Self {
        Self {
            name: mechanism.into(),
            username: username.into(),
            token: token.into(),
            cb_data,
            sent: false,
        }
    }
}

impl Mechanism for HashedToken {
    fn name(&self) -> &str {
        &self.name
    }

    fn from_credentials(_: sasl::common::Credentials) -> Result<Self, MechanismError> {
        // The token is not a `sasl::common::Secret`; use `HashedToken::new`.
        Err(MechanismError::InvalidState)
    }

    fn initial(&mut self) -> Vec<u8> {
        self.sent = true;
        let mut out = self.username.as_bytes().to_vec();
        out.push(0);
        out.extend_from_slice(&ht_initiator(&self.token, &self.cb_data));
        out
    }

    fn response(&mut self, _challenge: &[u8]) -> Result<Vec<u8>, MechanismError> {
        // HT has no second round: a challenge means the server is not
        // speaking the mechanism it agreed to.
        Err(MechanismError::InvalidState)
    }

    fn success(&mut self, data: &[u8]) -> Result<(), MechanismError> {
        if !self.sent {
            return Err(MechanismError::InvalidState);
        }
        if data.is_empty() {
            return Err(MechanismError::NoSignatureInSuccessResponse);
        }
        if ct_eq(data, &ht_responder(&self.token, &self.cb_data)) {
            Ok(())
        } else {
            Err(MechanismError::InvalidSignatureInSuccessResponse)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(bytes: &[u8]) -> String {
        bytes.iter().map(|b| format!("{b:02x}")).collect()
    }

    /// Known answers computed independently (Python's `hmac` over
    /// `hashlib.sha256`), so an HMAC argument order mistake -- key and message
    /// swapped is the classic -- fails here rather than against a server.
    #[test]
    fn ht_hmacs_match_an_independent_implementation() {
        assert_eq!(
            hex(&ht_initiator("secret-token", b"")),
            "3f6de92b45cddc50c601ad166458f7b5874565e399f3006b1afb03f0bb03ff88"
        );
        assert_eq!(
            hex(&ht_responder("secret-token", b"")),
            "5572a63e0496195609273c23be8a50b9bee64e0369324079e73245bf4472a5b1"
        );
        let cb: Vec<u8> = (0u8..32).collect();
        assert_eq!(
            hex(&ht_initiator("secret-token", &cb)),
            "ab6e3bb5c4f3d34b47daaff873868dc5de6e8de8c3481a25bc777b828430fb33"
        );
        assert_eq!(
            hex(&ht_responder("secret-token", &cb)),
            "47e298013b0ab49dc75ef21fdbf377b0ee4b42b55d4102d8cfe98152a7ebe4de"
        );
    }

    #[test]
    fn the_initial_response_is_authcid_nul_hmac() {
        let mut m = HashedToken::new("HT-SHA-256-NONE", "me", "secret-token", Vec::new());
        let initial = m.initial();
        let (authcid, proof) = initial.split_at(3);
        assert_eq!(authcid, b"me\0");
        assert_eq!(
            hex(proof),
            "3f6de92b45cddc50c601ad166458f7b5874565e399f3006b1afb03f0bb03ff88"
        );
        // The server's proof is checked, and a wrong one is refused.
        assert!(m.success(&ht_responder("secret-token", b"")).is_ok());
        assert!(m.success(&ht_responder("other-token", b"")).is_err());
        assert!(m.success(b"").is_err());
    }

    #[test]
    fn xep_0082_times_read_as_seconds_since_the_epoch() {
        assert_eq!(xep0082_seconds("1970-01-01T00:00:00Z"), Some(0));
        assert_eq!(xep0082_seconds("2036-01-01T00:00:00Z"), Some(2_082_758_400));
        assert_eq!(xep0082_seconds("2036-01-01T01:00:00.123+01:00"), Some(2_082_758_400));
        assert_eq!(xep0082_seconds("2035-12-31T23:30:00-00:30"), Some(2_082_758_400));
        for bad in ["", "2036-01-01", "2036-13-01T00:00:00Z", "2036-01-01T00:00:00", "tomorrow", "2036-01-01T00:00:00.Z"] {
            assert_eq!(xep0082_seconds(bad), None, "{bad:?}");
        }
        let mut t = FastToken::new("t", "HT-SHA-256-NONE");
        let at = |secs: u64| std::time::UNIX_EPOCH + std::time::Duration::from_secs(secs);
        assert!(!t.expired_at(at(u64::MAX / 2)), "no expiry, never expired");
        t.expiry = Some("2036-01-01T00:00:00Z".into());
        assert!(!t.expired_at(at(2_082_758_399)));
        assert!(t.expired_at(at(2_082_758_400)));
        t.expiry = Some("soon".into());
        assert!(!t.expired_at(at(u64::MAX / 2)), "unreadable is not known to have expired");
    }

    /// XEP-0440 §6 rule 6 aborts only when `tls-server-end-point` is not
    /// named: a server binding SCRAM to that type alone, which this client
    /// cannot, is signed in to unbound with gs2 `n` (alpha1 used PLAIN), and
    /// one naming neither that nor a type this stream has is refused.
    #[test]
    fn a_server_binding_only_to_tls_server_end_point_gets_unbound_scram_with_n() {
        let creds = Credentials::new("me", "pw");
        let ex = || ChannelBinding::TlsExporter(vec![1; 32]);
        let strs = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<String>>();
        let offered = strs(&["SCRAM-SHA-1-PLUS", "SCRAM-SHA-1", "PLAIN"]);
        let endp = strs(&["tls-server-end-point"]);
        let mut m = select_with(&offered, &creds, ex(), true, Some(&endp)).unwrap();
        assert_eq!(m.name(), "SCRAM-SHA-1");
        let first = String::from_utf8(m.initial()).unwrap();
        assert!(first.starts_with("n,,"), "{first}");
        let unique = strs(&["tls-unique"]);
        assert!(matches!(select_with(&offered, &creds, ex(), true, Some(&unique)), Err(Error::Auth(_))));
        // A server that names the exporter still gets -PLUS.
        let both = strs(&["tls-server-end-point", "tls-exporter"]);
        assert_eq!(select_with(&offered, &creds, ex(), true, Some(&both)).unwrap().name(), "SCRAM-SHA-1-PLUS");
    }

    /// XEP-0474's own example: SCRAM-SHA-1 and -PLUS, bound to
    /// tls-server-end-point and tls-exporter, hash to this.
    #[test]
    fn the_downgrade_hash_matches_the_xep_example() {
        use base64::Engine;
        let mechs: Vec<String> = ["SCRAM-SHA-1-PLUS", "SCRAM-SHA-1"].iter().map(|s| s.to_string()).collect();
        let types: Vec<String> = ["tls-server-end-point", "tls-exporter"].iter().map(|s| s.to_string()).collect();
        let h = base64::prelude::BASE64_STANDARD.encode(ssdp_hash("SCRAM-SHA-1", &mechs, Some(&types)));
        assert_eq!(h, "G6k/rBLDqgOhRRaCuuatSDFkJ08=");
    }

    /// RFC 6120 §13.8 makes SCRAM-SHA-1 and -PLUS mandatory to implement;
    /// they come after SHA-256, a binding before a stronger hash without one.
    #[test]
    fn scram_sha_1_is_taken_after_every_sha_256_and_its_plus_before_them_unbound() {
        let creds = Credentials::new("me", "pw");
        let name = |offered: &[&str], cb: ChannelBinding| {
            let offered: Vec<String> = offered.iter().map(|s| s.to_string()).collect();
            let mut m = select(&offered, &creds, cb, true).unwrap();
            let first = String::from_utf8(m.initial()).unwrap();
            (m.name().to_owned(), first)
        };
        let ex = || ChannelBinding::TlsExporter(vec![1; 32]);
        let all = ["PLAIN", "SCRAM-SHA-1", "SCRAM-SHA-1-PLUS", "SCRAM-SHA-256", "SCRAM-SHA-256-PLUS"];
        assert_eq!(name(&all, ex()).0, "SCRAM-SHA-256-PLUS");
        assert_eq!(name(&["SCRAM-SHA-1-PLUS", "SCRAM-SHA-256", "SCRAM-SHA-1"], ex()).0, "SCRAM-SHA-1-PLUS");
        assert_eq!(name(&["SCRAM-SHA-1-PLUS", "SCRAM-SHA-256"], ChannelBinding::None).0, "SCRAM-SHA-256");
        let (n, first) = name(&["SCRAM-SHA-1", "PLAIN"], ex());
        assert_eq!(n, "SCRAM-SHA-1");
        assert!(first.starts_with("y,,"), "bindable, not offered -PLUS: {first}");
        let (n, first) = name(&["SCRAM-SHA-1-PLUS", "SCRAM-SHA-1"], ex());
        assert_eq!(n, "SCRAM-SHA-1-PLUS");
        assert!(first.starts_with("p=tls-exporter,,"), "{first}");
    }

    #[test]
    fn token_requests_prefer_the_strongest_binding_this_stream_has() {
        let offered: Vec<String> = ["HT-SHA-256-NONE", "HT-SHA-256-EXPR", "HT-SHA-256-ENDP"]
            .iter()
            .map(|s| s.to_string())
            .collect();
        let none = HtBindings::default();
        // Cleartext: nothing is asked for -- an unbound proof could be replayed.
        assert_eq!(none.request(&offered, false), None);
        assert_eq!(none.request(&offered, true).as_deref(), Some("HT-SHA-256-NONE"));
        let expr = HtBindings {
            channel: ChannelBinding::TlsExporter(vec![1; 32]),
            ..HtBindings::default()
        };
        assert_eq!(expr.request(&offered, true).as_deref(), Some("HT-SHA-256-EXPR"));
        // Both: the exporter, which needs no certificate file to agree.
        let both = HtBindings {
            channel: ChannelBinding::TlsExporter(vec![1; 32]),
            end_point: Some(vec![2; 32]),
            ..HtBindings::default()
        };
        assert_eq!(both.request(&offered, true).as_deref(), Some("HT-SHA-256-EXPR"));
        // TLS 1.2: the certificate's hash, never the 1.2 exporter.
        let tls12 = HtBindings {
            end_point: Some(vec![2; 32]),
            tls12_exporter: Some(vec![3; 32]),
            ..HtBindings::default()
        };
        assert_eq!(tls12.request(&offered, true).as_deref(), Some("HT-SHA-256-ENDP"));
        let tls12_only = HtBindings { tls12_exporter: Some(vec![3; 32]), ..HtBindings::default() };
        assert_eq!(tls12_only.request(&offered, true).as_deref(), Some("HT-SHA-256-NONE"));
        // A token for a binding this stream lacks is unusable, not unbound.
        assert_eq!(none.data_for("HT-SHA-256-EXPR"), None);
        assert_eq!(expr.data_for("HT-SHA-256-EXPR"), Some(vec![1; 32]));
        // A token already issued for -EXPR is still presented over TLS 1.2.
        assert_eq!(tls12.data_for("HT-SHA-256-EXPR"), Some(vec![3; 32]));
    }
}
