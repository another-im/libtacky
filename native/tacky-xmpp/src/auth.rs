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
//!
//! So are the two bearer-token mechanisms of XEP-0493 OAuth Client Login:
//! `OAUTHBEARER` (RFC 7628) and ejabberd's `X-OAUTH2`. Neither computes
//! anything: they put the token on the wire, which is why, like PLAIN, they
//! are refused on a stream without TLS.

use base64::Engine;
use base64::prelude::BASE64_STANDARD;
use sasl::client::{Mechanism, MechanismError};
use sasl::client::mechanisms::{Plain, Scram};
use sasl::common::{ChannelBinding, Password};
use sasl::common::scram::{generate_nonce, ScramProvider, Sha1, Sha256};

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
    /// An OAuth 2.0 access token (XEP-0493), the credential of a device
    /// signed in through the provider's web page: presented with
    /// `OAUTHBEARER` or `X-OAUTH2` after a FAST token and before the
    /// password, which may then be empty. Empty is the same as `None`.
    pub oauth_token: Option<String>,
}

impl Credentials {
    /// Username and password, no token.
    pub fn new(username: impl Into<String>, password: impl Into<String>) -> Self {
        Self {
            username: username.into(),
            password: password.into(),
            fast_token: None,
            oauth_token: None,
        }
    }

    /// The OAuth token, when one is held and not empty.
    pub fn oauth(&self) -> Option<&str> {
        self.oauth_token.as_deref().filter(|t| !t.is_empty())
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
            .field("oauth_token", &self.oauth_token.as_ref().map(|_| "<redacted>"))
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
/// An OAuth token ([`Credentials::oauth_token`]) comes before all of them:
/// `OAUTHBEARER`, else `X-OAUTH2`, and only under TLS, since both send the
/// token as it is. A server offering neither gets the password, and when
/// there is none the error says why rather than SCRAM failing on an empty
/// one. (A FAST token comes before the OAuth one, but it lives under the
/// SASL2 `<fast/>` and the stream picks it before calling this.)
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
    select_with(offered, creds, channel_binding, None, encrypted, None, "")
}

/// The name RFC 5056 gives the binding this data is for.
pub(crate) fn binding_type(channel_binding: &ChannelBinding) -> Option<&'static str> {
    match channel_binding {
        ChannelBinding::TlsExporter(_) => Some("tls-exporter"),
        ChannelBinding::TlsUnique(_) => Some("tls-unique"),
        ChannelBinding::None | ChannelBinding::Unsupported => None,
    }
}

/// What a `-PLUS` mechanism binds to: the `sasl` crate's own binding (the
/// exporter, or `tls-unique`), or `tls-server-end-point`, which the crate
/// has no variant for and [`ScramEndPoint`] carries.
enum Binding {
    Crate(ChannelBinding),
    EndPoint(Vec<u8>),
}

/// `SCRAM-<S>-PLUS` for `creds`, bound as `binding` says.
fn scram_plus<S: ScramProvider + Send + 'static>(
    creds: &Credentials,
    binding: Binding,
) -> Result<Box<dyn Mechanism + Send>, Error> {
    Ok(match binding {
        Binding::Crate(cb) => Box::new(
            Scram::<S>::new(saslname(&creds.username), creds.password.clone(), cb)
                .map_err(|e| Error::Auth(format!("{e:?}")))?,
        ),
        Binding::EndPoint(hash) => Box::new(ScramEndPoint::<S>::new(&saslname(&creds.username), &creds.password, hash)?),
    })
}

/// [`select`], knowing which channel-binding types the server named in its
/// XEP-0440 `<sasl-channel-binding/>`, when it named any (`None` when the
/// feature was absent), and holding `tls-server-end-point` (RFC 5929 §4,
/// the server certificate's hash) when the transport could compute it.
///
/// A server that names its types gets `-PLUS` bound to one of them this
/// stream can compute: the `sasl` crate's binding (the exporter, or
/// `tls-unique`) when it is named, else `tls-server-end-point` when that is
/// -- ejabberd binds `-PLUS` to the end point alone, and until alpha3 such a
/// server got unbound SCRAM with gs2 `n`, as XEP-0440 §6 rule 6 permits.
/// But the list comes from whoever terminates TLS: a man in the middle
/// holding an accepted certificate (mis-issued, or the user's 7-day
/// exception -- the cases a binding exists for) could cut it down to the end
/// point and relay the unbound login, with only XEP-0474's hash in the way.
/// So a stream that can bind, offered `-PLUS` with a list naming no type it
/// has, is refused whatever the list says, and never falls to `n`.
///
/// A server that names no types is taken at its mechanism list, as before
/// XEP-0440: the crate's binding when there is one. A stream holding the end
/// point alone (TLS 1.2, where the exporter is withheld) takes plain SCRAM
/// with `n` there: RFC 5802 makes `tls-unique` the binding a server that
/// names none means, and guessing the end point would fail the login
/// outright. Not offered `-PLUS` at all, such a stream says `y`, as any
/// stream that could bind does.
///
/// `domain` is the account's, for the authorization identity `OAUTHBEARER`
/// names (the bare JID); empty leaves it out.
pub fn select_with(
    offered: &[String],
    creds: &Credentials,
    channel_binding: ChannelBinding,
    end_point: Option<&[u8]>,
    encrypted: bool,
    cb_types: Option<&[String]>,
    domain: &str,
) -> Result<Box<dyn Mechanism + Send>, Error> {
    let has = |m: &str| offered.iter().any(|o| o == m);
    let named = |t: &str| cb_types.is_some_and(|types| types.iter().any(|x| x == t));

    if let Some(token) = creds.oauth() {
        // RFC 7628 §3.1: a ^A in the token would end the `auth` pair early
        // and a NUL in it or the username would move X-OAUTH2's fields.
        if !is_token_shaped(token) || creds.username.bytes().any(|b| b < 0x20 || b == 0x7f) {
            return Err(Error::Auth("the OAuth token or username holds a control character, which RFC 7628 does not allow".into()));
        }
        let bearer = has("OAUTHBEARER");
        if encrypted && bearer {
            return Ok(Box::new(OAuthBearer::new(authzid(&creds.username, domain), token)));
        }
        if encrypted && has("X-OAUTH2") {
            return Ok(Box::new(XOAuth2::new(&creds.username, token)));
        }
        if creds.password.is_empty() {
            return Err(Error::Auth(if bearer || has("X-OAUTH2") {
                "the OAuth token is not sent on an unencrypted stream, and no password is held".into()
            } else {
                "an OAuth token is held, the server offers neither OAUTHBEARER nor X-OAUTH2, and no password is held".into()
            }));
        }
    }
    let ours = binding_type(&channel_binding);
    let bindable = ours.is_some() || end_point.is_some();
    let plus_offered = has("SCRAM-SHA-256-PLUS") || has("SCRAM-SHA-1-PLUS");

    // What -PLUS binds to on this stream, if anything.
    let binding = match cb_types {
        Some(_) if ours.is_some_and(named) => Some(Binding::Crate(channel_binding)),
        Some(_) => end_point
            .filter(|_| named("tls-server-end-point"))
            .map(|hash| Binding::EndPoint(hash.to_vec())),
        None => ours.map(|_| Binding::Crate(channel_binding)),
    };

    if let (true, true, None, Some(types)) = (plus_offered, bindable, &binding, cb_types) {
        // The server binds -PLUS to types of which this stream has none:
        // an edited list, or a server this client cannot bind to. Refused
        // either way; `n` here is what the edit would be for.
        let mut have: Vec<&str> = ours.into_iter().collect();
        if end_point.is_some() {
            have.push("tls-server-end-point");
        }
        let named = if types.is_empty() { "no type".to_owned() } else { types.join(", ") };
        return Err(Error::Auth(format!(
            "the server binds SCRAM only to {named}, and this stream can offer {} alone",
            have.join(" and ")
        )));
    }

    if let Some(binding) = binding {
        if has("SCRAM-SHA-256-PLUS") {
            return scram_plus::<Sha256>(creds, binding);
        }
        if has("SCRAM-SHA-1-PLUS") {
            return scram_plus::<Sha1>(creds, binding);
        }
    }

    // RFC 5802 §6: a client that could bind but was not offered -PLUS says
    // so with `y`, so a server that does offer it can tell that someone
    // stripped it from the list; `n` (no binding support at all) is for a
    // stream with nothing to bind to, and for the one stream let through
    // above -- the end point alone, no types named -- where `y` would be
    // taken as a stripped -PLUS and refused.
    let gs2 = || if bindable && !plus_offered { ChannelBinding::Unsupported } else { ChannelBinding::None };
    if has("SCRAM-SHA-256") {
        let m = Scram::<Sha256>::new(saslname(&creds.username), creds.password.clone(), gs2())
            .map_err(|e| Error::Auth(format!("{e:?}")))?;
        return Ok(Box::new(m));
    }
    if has("SCRAM-SHA-1") {
        let m = Scram::<Sha1>::new(saslname(&creds.username), creds.password.clone(), gs2())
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

/// Why a stream whose certificate an exception accepted gets no mechanism
/// that is not bound to the channel.
pub const EXCEPTION_ONLY: &str =
    "the server's certificate is accepted only by an exception; only a channel-bound mechanism is used on it";

/// [`select_with`] on a stream whose certificate was accepted only by the
/// user's time-limited exception (`certtrust`), which accepts *any*
/// certificate for the host for a week -- an attacker's own as readily as
/// the lapsed one the user looked at. Such a peer needs no relay: it offers
/// `PLAIN` and is sent the password, or `OAUTHBEARER`/`X-OAUTH2` and is sent
/// the token, or `SCRAM-*` without `-PLUS` and gets a proof over a salt and
/// iteration count it chose, to crack at leisure. So only `SCRAM-*-PLUS`,
/// bound to this very channel, is used: an attacker terminating TLS can
/// neither answer it without the password nor relay it to the real server,
/// whose channel differs. (A FAST token is presented under a bound `HT-*`
/// mechanism by the stream before this is reached.) Everything else is an
/// [`Error::Auth`] saying why. A pinned certificate is not such a stream:
/// see `certtrust::ExceptionFlag`.
pub fn select_bound(
    offered: &[String],
    creds: &Credentials,
    channel_binding: ChannelBinding,
    end_point: Option<&[u8]>,
    cb_types: Option<&[String]>,
    domain: &str,
) -> Result<Box<dyn Mechanism + Send>, Error> {
    let refused = |why: String| Error::Auth(format!("{EXCEPTION_ONLY}, and {why}"));
    let plus: Vec<String> = offered.iter().filter(|m| m.starts_with("SCRAM-") && m.ends_with("-PLUS")).cloned().collect();
    if plus.is_empty() {
        let listed = if offered.is_empty() { "nothing".to_owned() } else { offered.join(", ") };
        return Err(refused(format!("the server offers {listed}")));
    }
    if creds.password.is_empty() {
        return Err(refused("no password is held to prove with SCRAM-PLUS".into()));
    }
    // The bearer token never goes out here, whatever is held: the password
    // is proved instead, bound.
    let password = Credentials { oauth_token: None, ..creds.clone() };
    match select_with(&plus, &password, channel_binding, end_point, true, cb_types, domain) {
        Ok(m) if m.name().ends_with("-PLUS") => Ok(m),
        Ok(_) | Err(Error::NoMechanism) => Err(refused(format!(
            "this stream has nothing to bind {} to",
            plus.join(", ")
        ))),
        Err(e) => Err(e),
    }
}

// ---------------------------------------------------------------------------
// SCRAM-*-PLUS bound to tls-server-end-point

/// The gs2 header of a SCRAM exchange bound to `tls-server-end-point`.
/// A SCRAM username as RFC 5802 §5.1 writes it in `n=`: `=` as `=3D` and `,`
/// as `=2C`, `=` first so the escapes stay intact. Both are legal in an XMPP
/// localpart (RFC 7622), and the sasl crate puts the name in as given, so a
/// localpart with either sent a malformed client-first message and every
/// SCRAM login of that account failed. Only SCRAM's `n=` is escaped: PLAIN
/// and XEP-0484's HT-* carry the authcid raw, and no key derivation uses it.
fn saslname(username: &str) -> String {
    username.replace('=', "=3D").replace(',', "=2C")
}

const GS2_END_POINT: &str = "p=tls-server-end-point,,";

/// The client side of `SCRAM-*-PLUS` bound to `tls-server-end-point` (RFC
/// 5929 §4: the hash of the server's certificate), the one binding the
/// `sasl` crate's [`Scram`] cannot carry: its [`ChannelBinding`] knows
/// `tls-unique` and `tls-exporter` only, and the gs2 header it writes from
/// the variant is signed into the proof (`c=` is part of the auth message),
/// so no wrapper can rename it. The exchange is RFC 5802 §3 as the crate
/// spells it, with the crate's own hash, HMAC, PBKDF2 ([`ScramProvider`])
/// and nonce, and the server's nonce is checked to extend the client's (RFC
/// 5802 §5.1), which the crate leaves out. The known-answer test runs RFC
/// 7677's vector through it, so a slip here fails there rather than against
/// a server.
pub struct ScramEndPoint<S: ScramProvider> {
    name: String,
    username: String,
    password: Password,
    gs2_header: String,
    cb_data: Vec<u8>,
    client_nonce: String,
    state: EndPointState,
    _marker: core::marker::PhantomData<S>,
}

enum EndPointState {
    Init,
    Sent { client_first_bare: Vec<u8> },
    Proved { server_signature: Vec<u8> },
    Done,
}

impl<S: ScramProvider> core::fmt::Debug for ScramEndPoint<S> {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("ScramEndPoint")
            .field("name", &self.name)
            .field("username", &self.username)
            .finish_non_exhaustive()
    }
}

impl<S: ScramProvider> ScramEndPoint<S> {
    /// `SCRAM-<S>-PLUS` for `username` and `password`, bound to `end_point`,
    /// the server certificate's hash.
    pub fn new(username: &str, password: &str, end_point: Vec<u8>) -> Result<Self, Error> {
        let nonce = generate_nonce().map_err(|e| Error::Auth(format!("no entropy for the SCRAM nonce: {e}")))?;
        Ok(Self::with_nonce(username, password, GS2_END_POINT, end_point, nonce))
    }

    fn with_nonce(username: &str, password: &str, gs2_header: &str, cb_data: Vec<u8>, nonce: String) -> Self {
        Self {
            name: format!("SCRAM-{}-PLUS", S::name()),
            username: username.to_owned(),
            password: Password::Plain(password.to_owned()),
            gs2_header: gs2_header.to_owned(),
            cb_data,
            client_nonce: nonce,
            state: EndPointState::Init,
            _marker: core::marker::PhantomData,
        }
    }
}

/// The value of `key=` in a comma-separated SCRAM message, if present.
fn scram_attr<'a>(msg: &'a str, key: &str) -> Option<&'a str> {
    msg.split(',').find_map(|part| part.strip_prefix(key).and_then(|v| v.strip_prefix('=')))
}

/// The iteration count (`i=`) a SCRAM server-first asks for, if it names
/// one that parses.
pub fn scram_iterations(server_first: &[u8]) -> Option<u32> {
    let text = core::str::from_utf8(server_first).ok()?;
    scram_attr(text, "i")?.parse().ok()
}

/// Whether this client will run PBKDF2 `i` times: at least once, and no
/// more than [`MAX_SCRAM_ITERATIONS`](crate::stream::MAX_SCRAM_ITERATIONS),
/// which keeps a server from holding the connection thread for hours.
pub fn scram_iterations_ok(i: u32) -> bool {
    (1..=crate::stream::MAX_SCRAM_ITERATIONS).contains(&i)
}

impl<S: ScramProvider> Mechanism for ScramEndPoint<S> {
    fn name(&self) -> &str {
        &self.name
    }

    fn from_credentials(_: sasl::common::Credentials) -> Result<Self, MechanismError> {
        // The crate's credentials carry no end point to bind to.
        Err(MechanismError::InvalidState)
    }

    fn initial(&mut self) -> Vec<u8> {
        let client_first_bare = format!("n={},r={}", self.username, self.client_nonce).into_bytes();
        let mut msg = self.gs2_header.clone().into_bytes();
        msg.extend_from_slice(&client_first_bare);
        self.state = EndPointState::Sent { client_first_bare };
        msg
    }

    fn response(&mut self, challenge: &[u8]) -> Result<Vec<u8>, MechanismError> {
        let EndPointState::Sent { client_first_bare } = core::mem::replace(&mut self.state, EndPointState::Done)
        else {
            return Err(MechanismError::InvalidState);
        };
        let text = core::str::from_utf8(challenge).map_err(|_| MechanismError::CannotDecodeChallenge)?;
        let server_nonce = scram_attr(text, "r").ok_or(MechanismError::NoServerNonce)?;
        // RFC 5802 §5.1: the server's nonce is ours with its own appended;
        // one that is not is some other exchange's, or nobody's.
        if !server_nonce.starts_with(&self.client_nonce) || server_nonce.len() == self.client_nonce.len() {
            return Err(MechanismError::NoServerNonce);
        }
        let salt = scram_attr(text, "s")
            .and_then(|v| BASE64_STANDARD.decode(v).ok())
            .ok_or(MechanismError::NoServerSalt)?;
        // The stream refuses an out-of-range count before it gets here, with
        // a message naming it; this keeps the type safe on its own. The
        // crate's error enum has no variant for a count that is there but
        // too large (or 0), and "no iterations" is the nearest: none this
        // client will spend.
        let iterations: u32 = scram_attr(text, "i")
            .and_then(|v| v.parse().ok())
            .filter(|&i| scram_iterations_ok(i))
            .ok_or(MechanismError::NoServerIterations)?;

        // c= is base64(gs2-header || cb-data): the binding, signed in.
        let mut cbind_input = self.gs2_header.clone().into_bytes();
        cbind_input.extend_from_slice(&self.cb_data);
        let client_final_bare =
            format!("c={},r={server_nonce}", BASE64_STANDARD.encode(&cbind_input)).into_bytes();

        let salted = S::derive(&self.password, &salt, iterations)?;
        let client_key = S::hmac(b"Client Key", &salted)?;
        let server_key = S::hmac(b"Server Key", &salted)?;
        let stored_key = S::hash(&client_key);
        let mut auth_message = client_first_bare;
        auth_message.push(b',');
        auth_message.extend_from_slice(challenge);
        auth_message.push(b',');
        auth_message.extend_from_slice(&client_final_bare);
        let client_signature = S::hmac(&auth_message, &stored_key)?;
        let proof: Vec<u8> = client_key.iter().zip(&client_signature).map(|(k, s)| k ^ s).collect();
        let server_signature = S::hmac(&auth_message, &server_key)?;

        let mut out = client_final_bare;
        out.extend_from_slice(b",p=");
        out.extend_from_slice(BASE64_STANDARD.encode(proof).as_bytes());
        self.state = EndPointState::Proved { server_signature };
        Ok(out)
    }

    fn success(&mut self, data: &[u8]) -> Result<(), MechanismError> {
        let EndPointState::Proved { server_signature } = &self.state else {
            return Err(MechanismError::InvalidState);
        };
        let text = core::str::from_utf8(data).map_err(|_| MechanismError::CannotDecodeSuccessResponse)?;
        let sig = scram_attr(text, "v")
            .and_then(|v| BASE64_STANDARD.decode(v).ok())
            .ok_or(MechanismError::NoSignatureInSuccessResponse)?;
        if !ct_eq(&sig, server_signature) {
            return Err(MechanismError::InvalidSignatureInSuccessResponse);
        }
        self.state = EndPointState::Done;
        Ok(())
    }
}

// ---------------------------------------------------------------------------
// XEP-0493: OAUTHBEARER and X-OAUTH2

/// The bare JID an `OAUTHBEARER` GS2 header names, `None` without a
/// username or domain to name.
pub fn authzid(username: &str, domain: &str) -> Option<String> {
    (!username.is_empty() && !domain.is_empty()).then(|| format!("{username}@{domain}"))
}

/// What may stand in a SASL message's token field: no control character,
/// since `\x01` ends an OAUTHBEARER kvsep field and `\x00` an X-OAUTH2 one
/// and the rest of the message would be read as more fields. RFC 6750's
/// b64token is not demanded: real servers hand out tokens outside it
/// (Prosody's `secret-token:` URIs, RFC 8959).
fn is_token_shaped(t: &str) -> bool {
    !t.is_empty() && !t.bytes().any(|b| b < 0x20 || b == 0x7f)
}

/// The client side of RFC 7628 `OAUTHBEARER`.
///
/// The initial response is the GS2 header (`n,a=<authzid>,`: no channel
/// binding, the bare JID as the authorization identity) and the `auth`
/// key-value pair, each ended by `^A` and the whole by another (§3.1). A
/// server refusing the token answers with a challenge carrying a JSON
/// object (§3.2.2), to which the only answer is a single `^A`, after which
/// it sends the `<failure/>` (§3.2.3). An empty token is how XEP-0493's
/// discovery asks for that JSON: Prosody reads `auth=Bearer ` as no token at
/// all and answers with the object, its `openid-configuration` naming the
/// provider's metadata.
pub struct OAuthBearer {
    authzid: Option<String>,
    token: String,
    /// The server sent the error challenge: only `<failure/>` may follow.
    errored: bool,
}

impl core::fmt::Debug for OAuthBearer {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("OAuthBearer").field("authzid", &self.authzid).finish_non_exhaustive()
    }
}

impl OAuthBearer {
    /// `token` for the account `authzid` names, if it names one.
    pub fn new(authzid: Option<String>, token: impl Into<String>) -> Self {
        Self { authzid, token: token.into(), errored: false }
    }
}

impl Mechanism for OAuthBearer {
    fn name(&self) -> &str {
        "OAUTHBEARER"
    }

    fn from_credentials(_: sasl::common::Credentials) -> Result<Self, MechanismError> {
        // The token is not a `sasl::common::Secret`; use `OAuthBearer::new`.
        Err(MechanismError::InvalidState)
    }

    fn initial(&mut self) -> Vec<u8> {
        // RFC 5801 §4: `,` and `=` in the authzid are written `=2C`, `=3D`.
        let a = self
            .authzid
            .as_deref()
            .map(|a| format!("a={}", a.replace('=', "=3D").replace(',', "=2C")))
            .unwrap_or_default();
        format!("n,{a},\x01auth=Bearer {}\x01\x01", self.token).into_bytes()
    }

    fn response(&mut self, _challenge: &[u8]) -> Result<Vec<u8>, MechanismError> {
        // §3.2.3: the challenge is the server's error report, and the client
        // ends the exchange with a lone ^A so that the failure follows.
        self.errored = true;
        Ok(vec![1])
    }

    fn success(&mut self, _data: &[u8]) -> Result<(), MechanismError> {
        // A bearer token proves nothing about the server; TLS did that. But
        // after the error challenge §3.2.3 has the server fail, not succeed.
        if self.errored { Err(MechanismError::InvalidState) } else { Ok(()) }
    }
}

/// ejabberd's `X-OAUTH2`: PLAIN's shape, `NUL username NUL token`, with the
/// token where the password goes. One message, no challenge.
pub struct XOAuth2 {
    username: String,
    token: String,
}

impl core::fmt::Debug for XOAuth2 {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("XOAuth2").field("username", &self.username).finish_non_exhaustive()
    }
}

impl XOAuth2 {
    /// `token` for `username` (the localpart).
    pub fn new(username: impl Into<String>, token: impl Into<String>) -> Self {
        Self { username: username.into(), token: token.into() }
    }
}

impl Mechanism for XOAuth2 {
    fn name(&self) -> &str {
        "X-OAUTH2"
    }

    fn from_credentials(_: sasl::common::Credentials) -> Result<Self, MechanismError> {
        Err(MechanismError::InvalidState)
    }

    fn initial(&mut self) -> Vec<u8> {
        format!("\0{}\0{}", self.username, self.token).into_bytes()
    }

    fn response(&mut self, _challenge: &[u8]) -> Result<Vec<u8>, MechanismError> {
        Err(MechanismError::InvalidState)
    }

    fn success(&mut self, _data: &[u8]) -> Result<(), MechanismError> {
        Ok(())
    }
}

/// Whether `mechanism` is one of the two that carry an OAuth token.
pub fn is_oauth(mechanism: &str) -> bool {
    matches!(mechanism, "OAUTHBEARER" | "X-OAUTH2")
}

/// What an RFC 7628 §3.2.2 error challenge says: `status` (`invalid_token`,
/// `insufficient_scope`, ...), `scope` and `openid-configuration`, the URL
/// of the provider's metadata (Prosody's mod_http_oauth2 puts its
/// `/.well-known/oauth-authorization-server` there). Read from a flat JSON
/// object; members that are not strings are skipped, and anything that is
/// not an object gives `None`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct OAuthChallenge {
    /// `status`, empty when absent.
    pub status: String,
    /// `scope`, empty when absent.
    pub scope: String,
    /// `openid-configuration`, empty when absent.
    pub openid_configuration: String,
}

impl OAuthChallenge {
    /// Read the challenge, `None` when it is not a JSON object.
    pub fn parse(bytes: &[u8]) -> Option<Self> {
        let text = core::str::from_utf8(bytes).ok()?;
        let mut out = Self::default();
        for (k, v) in json_string_members(text)? {
            match k.as_str() {
                "status" => out.status = v,
                "scope" => out.scope = v,
                "openid-configuration" => out.openid_configuration = v,
                _ => {}
            }
        }
        Some(out)
    }
}

/// The string-valued members of a JSON object, in order. Other values are
/// stepped over (nested ones by their brackets); `None` for anything that is
/// not an object. Enough for RFC 7628's error object without a JSON crate.
fn json_string_members(text: &str) -> Option<Vec<(String, String)>> {
    let mut it = text.trim().chars().peekable();
    let skip_ws = |it: &mut core::iter::Peekable<core::str::Chars<'_>>| {
        while it.peek().is_some_and(|c| c.is_whitespace()) {
            it.next();
        }
    };
    fn string(it: &mut core::iter::Peekable<core::str::Chars<'_>>) -> Option<String> {
        let mut s = String::new();
        loop {
            match it.next()? {
                '"' => return Some(s),
                '\\' => match it.next()? {
                    'n' => s.push('\n'),
                    't' => s.push('\t'),
                    'r' => s.push('\r'),
                    'b' => s.push('\u{8}'),
                    'f' => s.push('\u{c}'),
                    'u' => {
                        let hex: String = (0..4).filter_map(|_| it.next()).collect();
                        s.push(char::from_u32(u32::from_str_radix(&hex, 16).ok()?).unwrap_or('\u{fffd}'));
                    }
                    c => s.push(c),
                },
                c => s.push(c),
            }
        }
    }
    if it.next()? != '{' {
        return None;
    }
    let mut out = Vec::new();
    loop {
        skip_ws(&mut it);
        match it.next()? {
            '}' => return Some(out),
            ',' => continue,
            '"' => {}
            _ => return None,
        }
        let key = string(&mut it)?;
        skip_ws(&mut it);
        if it.next()? != ':' {
            return None;
        }
        skip_ws(&mut it);
        if it.peek() == Some(&'"') {
            it.next();
            out.push((key, string(&mut it)?));
            continue;
        }
        // Not a string: step over it to the `,` or `}` that ends it.
        let mut depth = 0u32;
        loop {
            match it.peek()? {
                '"' => {
                    it.next();
                    string(&mut it)?;
                    continue;
                }
                '{' | '[' => depth += 1,
                '}' | ']' if depth > 0 => depth -= 1,
                ',' | '}' if depth == 0 => break,
                _ => {}
            }
            it.next();
        }
    }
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
    /// What SCRAM `-PLUS` uses first: the exporter, or `tls-unique`.
    pub channel: ChannelBinding,
    /// `tls-server-end-point` (RFC 5929 §4), when the transport can produce
    /// it: the native transports do, from the server's certificate. SCRAM
    /// `-PLUS` binds to it too, through [`ScramEndPoint`], when the server
    /// names it and not `channel`'s type.
    pub end_point: Option<Vec<u8>>,
    /// The exporter of a TLS 1.2 connection, which `channel` leaves out
    /// (RFC 9266 §4.2 wants the extended master secret there, which the
    /// native transports' config requires of every TLS 1.2 handshake; a
    /// transport on another config must promise the same before it fills
    /// this). Only a token already issued for `HT-SHA-256-EXPR` is
    /// presented with it, as alpha1 did: a device holding nothing else
    /// would otherwise lose its account on a server that exports under TLS
    /// 1.2 (ejabberd does). No new token is asked for with it, and SCRAM
    /// never binds to it.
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

    /// A server binding SCRAM to `tls-server-end-point` alone (ejabberd)
    /// gets `-PLUS` bound to the certificate's hash, where alpha3 fell to
    /// unbound SCRAM with gs2 `n` under XEP-0440 §6 rule 6: the list is the
    /// TLS terminator's to write, and a man in the middle with an accepted
    /// certificate could cut it down to the end point and relay the login.
    /// A stream without the hash (a browser cannot see the certificate) is
    /// refused rather than unbound, as is one offered only a type it lacks,
    /// hash or no hash; a server naming the exporter as well gets that.
    #[test]
    fn a_server_binding_only_to_tls_server_end_point_gets_scram_plus_bound_to_its_certificate() {
        let creds = Credentials::new("me", "pw");
        let ex = || ChannelBinding::TlsExporter(vec![1; 32]);
        let strs = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<String>>();
        let offered = strs(&["SCRAM-SHA-1-PLUS", "SCRAM-SHA-1", "PLAIN"]);
        let endp = strs(&["tls-server-end-point"]);
        let hash = vec![9; 32];
        let first_of = |m: &mut Box<dyn Mechanism + Send>| String::from_utf8(m.initial()).unwrap();
        let mut m = select_with(&offered, &creds, ex(), Some(&hash), true, Some(&endp), "").unwrap();
        assert_eq!(m.name(), "SCRAM-SHA-1-PLUS");
        let first = first_of(&mut m);
        assert!(first.starts_with("p=tls-server-end-point,,n=me,r="), "{first}");
        // No hash held: refused, never `n`.
        let r = select_with(&offered, &creds, ex(), None, true, Some(&endp), "").map(|m| m.name().to_owned());
        assert!(matches!(&r, Err(Error::Auth(e)) if e.contains("tls-server-end-point") && e.contains("tls-exporter")), "{r:?}");
        // Only a type this stream lacks: refused, hash or not.
        let unique = strs(&["tls-unique"]);
        assert!(matches!(select_with(&offered, &creds, ex(), Some(&hash), true, Some(&unique), ""), Err(Error::Auth(_))));
        assert!(matches!(select_with(&offered, &creds, ex(), None, true, Some(&unique), ""), Err(Error::Auth(_))));
        let none: Vec<String> = Vec::new();
        assert!(matches!(select_with(&offered, &creds, ex(), Some(&hash), true, Some(&none), ""), Err(Error::Auth(_))));
        // Both named: the exporter, which needs no certificate file to agree.
        let both = strs(&["tls-server-end-point", "tls-exporter"]);
        let mut m = select_with(&offered, &creds, ex(), Some(&hash), true, Some(&both), "").unwrap();
        assert_eq!(m.name(), "SCRAM-SHA-1-PLUS");
        assert!(first_of(&mut m).starts_with("p=tls-exporter,,"));
        // TLS 1.2: no exporter, the end point alone, and the server names
        // it: bound to it.
        let mut m = select_with(&offered, &creds, ChannelBinding::None, Some(&hash), true, Some(&endp), "").unwrap();
        assert_eq!(m.name(), "SCRAM-SHA-1-PLUS");
        assert!(first_of(&mut m).starts_with("p=tls-server-end-point,,"));
        // TLS 1.2 to a server that names no types: the end point is not
        // guessed at, and the list is taken at its word -- `n`, as before.
        let mut m = select_with(&offered, &creds, ChannelBinding::None, Some(&hash), true, None, "").unwrap();
        assert_eq!(m.name(), "SCRAM-SHA-1");
        assert!(first_of(&mut m).starts_with("n,,"));
        // Not offered -PLUS at all: `y`, since the end point is a binding
        // this client has.
        let no_plus = strs(&["SCRAM-SHA-1", "PLAIN"]);
        let mut m = select_with(&no_plus, &creds, ChannelBinding::None, Some(&hash), true, None, "").unwrap();
        assert_eq!(m.name(), "SCRAM-SHA-1");
        assert!(first_of(&mut m).starts_with("y,,"));
    }

    /// On a stream an exception let through, nothing that hands the peer
    /// the password, a bearer token or an unbound SCRAM proof: PLAIN alone,
    /// SCRAM without -PLUS (gs2 `y` or `n`), and the OAuth mechanisms are
    /// refused with the reason; -PLUS bound to the exporter or to the end
    /// point is used, and an OAuth token held beside a password is left
    /// unsent for it. The same offers on an ordinary stream are unchanged.
    #[test]
    fn a_stream_an_exception_let_through_uses_only_scram_plus() {
        let strs = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<String>>();
        let ex = || ChannelBinding::TlsExporter(vec![1; 32]);
        let hash = vec![9; 32];
        let creds = Credentials::new("me", "pw");
        let refused = |r: Result<Box<dyn Mechanism + Send>, Error>| match r {
            Err(Error::Auth(e)) => assert!(e.starts_with(EXCEPTION_ONLY), "{e}"),
            Err(e) => panic!("{e:?}"),
            Ok(m) => panic!("{} was chosen", m.name()),
        };
        refused(select_bound(&strs(&["PLAIN"]), &creds, ex(), Some(&hash), None, ""));
        refused(select_bound(&strs(&["SCRAM-SHA-256", "SCRAM-SHA-1", "PLAIN"]), &creds, ex(), Some(&hash), None, ""));
        refused(select_bound(&[], &creds, ex(), Some(&hash), None, ""));
        // -PLUS offered with nothing to bind it to (no exporter, no hash).
        refused(select_bound(&strs(&["SCRAM-SHA-256-PLUS", "SCRAM-SHA-256"]), &creds, ChannelBinding::None, None, None, ""));
        // TLS 1.2, the end point only and no types named: select_with
        // would say `n`; here that is refused.
        refused(select_bound(&strs(&["SCRAM-SHA-1-PLUS", "SCRAM-SHA-1"]), &creds, ChannelBinding::None, Some(&hash), None, ""));
        let oauth = Credentials { oauth_token: Some("tok".into()), ..Credentials::new("me", "") };
        refused(select_bound(&strs(&["OAUTHBEARER", "X-OAUTH2", "SCRAM-SHA-256"]), &oauth, ex(), None, None, ""));
        refused(select_bound(&strs(&["OAUTHBEARER", "SCRAM-SHA-256-PLUS"]), &oauth, ex(), None, None, ""));

        let both = strs(&["OAUTHBEARER", "SCRAM-SHA-256-PLUS", "SCRAM-SHA-256", "PLAIN"]);
        let with_token = Credentials { oauth_token: Some("tok".into()), ..Credentials::new("me", "pw") };
        let mut m = select_bound(&both, &with_token, ex(), Some(&hash), None, "").unwrap();
        assert_eq!(m.name(), "SCRAM-SHA-256-PLUS");
        assert!(String::from_utf8(m.initial()).unwrap().starts_with("p=tls-exporter,,"));
        let endp = strs(&["tls-server-end-point"]);
        let mut m = select_bound(&both, &creds, ChannelBinding::None, Some(&hash), Some(&endp), "").unwrap();
        assert!(String::from_utf8(m.initial()).unwrap().starts_with("p=tls-server-end-point,,"));

        // An ordinary stream: as before.
        assert_eq!(select_with(&strs(&["PLAIN"]), &creds, ex(), Some(&hash), true, None, "").unwrap().name(), "PLAIN");
        assert_eq!(select_with(&both, &with_token, ex(), Some(&hash), true, None, "").unwrap().name(), "OAUTHBEARER");
    }

    /// The end-point client's arithmetic is checked against RFC 7677's
    /// vector (the gs2 header `n,,` and no binding, which the struct
    /// permits only here), and its binding against an exchange computed
    /// independently (Python's `hmac`, `hashlib.pbkdf2_hmac`) for the same
    /// credentials under `p=tls-server-end-point,,` and a 32-byte hash. A
    /// server nonce that does not extend ours, and a wrong server
    /// signature, are refused.
    #[test]
    fn the_end_point_bound_scram_client_matches_rfc_7677_and_an_independent_exchange() {
        let nonce = "rOprNGfwEbeRWgbNEkqO";
        let server_first = b"r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096";
        let mut m = ScramEndPoint::<Sha256>::with_nonce("user", "pencil", "n,,", Vec::new(), nonce.to_owned());
        assert_eq!(m.initial(), b"n,,n=user,r=rOprNGfwEbeRWgbNEkqO");
        assert_eq!(
            m.response(server_first).unwrap(),
            b"c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ="
        );
        assert!(m.success(b"v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=").is_ok());

        let hash: Vec<u8> = (0u8..32).collect();
        let mut m = ScramEndPoint::<Sha256>::with_nonce("user", "pencil", GS2_END_POINT, hash, nonce.to_owned());
        assert_eq!(m.name(), "SCRAM-SHA-256-PLUS");
        assert_eq!(m.initial(), b"p=tls-server-end-point,,n=user,r=rOprNGfwEbeRWgbNEkqO");
        assert_eq!(
            m.response(server_first).unwrap(),
            b"c=cD10bHMtc2VydmVyLWVuZC1wb2ludCwsAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=,\
              r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=nY1Wus9a+gM2DrbQ1msXFgyhW6KM5ktOxWiU+/P/EGY="
        );
        assert!(matches!(
            m.success(b"v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4="),
            Err(MechanismError::InvalidSignatureInSuccessResponse)
        ));
        assert!(matches!(m.success(b""), Err(MechanismError::NoSignatureInSuccessResponse)));
        assert!(m.success(b"v=RwppMGddhz/J0lFYaRReBjXcQeNUFP5Qc76Lo5Exrig=").is_ok());

        let mut m = ScramEndPoint::<Sha256>::new("user", "pencil", vec![1; 32]).unwrap();
        assert!(matches!(m.success(b"v=x"), Err(MechanismError::InvalidState)), "nothing sent yet");
        let _ = m.initial();
        assert!(matches!(m.response(b"r=somebodyelse,s=c2FsdA==,i=4096"), Err(MechanismError::NoServerNonce)));
        assert!(matches!(m.response(server_first), Err(MechanismError::InvalidState)), "one chance");
    }

    /// The end-point client refuses an iteration count of 0 or past the
    /// bound before it derives anything: without the check, 4,294,967,295
    /// rounds of PBKDF2 would hold this test (and, in the runner, every
    /// account) for tens of minutes, and 0 would derive with no work.
    #[test]
    fn the_end_point_client_refuses_an_iteration_count_it_will_not_spend_without_deriving() {
        let nonce = "rOprNGfwEbeRWgbNEkqO";
        for i in ["4294967295", "0", "1000001"] {
            let mut m = ScramEndPoint::<Sha256>::with_nonce("user", "pencil", GS2_END_POINT, vec![1; 32], nonce.to_owned());
            let _ = m.initial();
            let server_first = format!("r={nonce}srv,s=c2FsdA==,i={i}");
            let started = std::time::Instant::now();
            assert!(
                matches!(m.response(server_first.as_bytes()), Err(MechanismError::NoServerIterations)),
                "i={i}"
            );
            assert!(started.elapsed() < std::time::Duration::from_secs(1), "i={i}: derived anyway");
        }
        assert_eq!(scram_iterations(b"r=x,s=c2FsdA==,i=4096"), Some(4096));
        assert_eq!(scram_iterations(b"r=x,s=c2FsdA==,i=many"), None);
        assert_eq!(scram_iterations(b"r=x,s=c2FsdA=="), None);
        assert!(scram_iterations_ok(1) && scram_iterations_ok(1_000_000));
        assert!(!scram_iterations_ok(0) && !scram_iterations_ok(1_000_001));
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
    #[test]
    fn a_scram_username_with_a_comma_or_an_equals_sign_is_escaped_in_n() {
        assert_eq!(saslname("a,b=c"), "a=2Cb=3Dc");
        assert_eq!(saslname("plain"), "plain");
        let offered = vec!["SCRAM-SHA-1".to_string()];
        let creds = Credentials::new("x,y=z", "pw");
        let mut m = select_with(&offered, &creds, ChannelBinding::None, None, true, None, "").unwrap();
        let first = String::from_utf8(m.initial()).unwrap();
        assert!(first.contains("n=x=2Cy=3Dz,r="), "{first}");
        let mut e = ScramEndPoint::<Sha1>::new(&saslname("x,y=z"), "pw", vec![1; 20]).unwrap();
        let first = String::from_utf8(e.initial()).unwrap();
        assert!(first.starts_with("p=tls-server-end-point,,n=x=2Cy=3Dz,r="), "{first}");
    }

    fn oauth_creds(password: &str) -> Credentials {
        let mut c = Credentials::new("me", password);
        c.oauth_token = Some("tok".into());
        c
    }

    fn pick(offered: &[&str], creds: &Credentials, encrypted: bool) -> Result<(String, Vec<u8>), String> {
        let offered: Vec<String> = offered.iter().map(|s| s.to_string()).collect();
        select_with(&offered, creds, ChannelBinding::None, None, encrypted, None, "example.com")
            .map(|mut m| (m.name().to_owned(), m.initial()))
            .map_err(|e| e.to_string())
    }

    /// RFC 7628 §3.1: the GS2 header with the bare JID, then `auth=Bearer`
    /// and the token between ^A separators, and a final ^A. A lone ^A
    /// answers the error challenge (§3.2.3).
    #[test]
    fn oauthbearer_sends_the_gs2_header_and_the_bearer_token() {
        let (name, initial) = pick(&["SCRAM-SHA-256", "OAUTHBEARER", "X-OAUTH2"], &oauth_creds("pw"), true).unwrap();
        assert_eq!(name, "OAUTHBEARER");
        assert_eq!(initial, b"n,a=me@example.com,\x01auth=Bearer tok\x01\x01");
        let mut m = OAuthBearer::new(None, "");
        assert_eq!(m.initial(), b"n,,\x01auth=Bearer \x01\x01", "discovery's empty token, no authzid");
        assert_eq!(m.response(br#"{"status":"invalid_token"}"#).unwrap(), [1]);
        let mut m = OAuthBearer::new(Some("a,b=c@d".into()), "t");
        assert!(m.initial().starts_with(b"n,a=a=2Cb=3Dc@d,\x01"), "RFC 5801 escapes");
    }

    /// A control character in the token or the username would move the
    /// message's field boundaries; anything else a server hands out is taken.
    #[test]
    fn an_oauth_token_or_username_that_would_split_the_message_is_refused() {
        for bad in ["tok\x01host=evil", "tok\0x", "tok\x7f", "tok\n"] {
            let mut c = oauth_creds("pw");
            c.oauth_token = Some(bad.into());
            let e = pick(&["OAUTHBEARER", "X-OAUTH2"], &c, true).unwrap_err();
            assert!(e.contains("RFC 7628"), "{bad:?}: {e}");
        }
        // What servers hand out is taken as it is: Prosody's secret-token:
        // URIs (RFC 8959), JWTs, base64 with its padding, spaces and all.
        for good in ["secret-token:abc.def-ghi_jkl", "aZ09-._~+/==", "a b", "tök"] {
            let mut c = oauth_creds("pw");
            c.oauth_token = Some(good.into());
            assert_eq!(pick(&["OAUTHBEARER"], &c, true).unwrap().0, "OAUTHBEARER", "{good:?}");
        }
        let mut c = oauth_creds("pw");
        c.username = "me\0x".into();
        assert!(pick(&["X-OAUTH2"], &c, true).is_err());
    }

    /// RFC 7628 §3.2.3: after the error challenge the server must fail.
    #[test]
    fn oauthbearer_refuses_a_success_after_the_error_challenge() {
        let mut m = OAuthBearer::new(None, "tok");
        assert!(m.success(b"").is_ok(), "no challenge: the token was taken");
        let mut m = OAuthBearer::new(None, "tok");
        m.response(br#"{"status":"invalid_token"}"#).unwrap();
        assert!(m.success(b"").is_err());
    }

    #[test]
    fn x_oauth2_is_plains_shape_with_the_token_and_comes_after_oauthbearer() {
        let (name, initial) = pick(&["SCRAM-SHA-256", "X-OAUTH2"], &oauth_creds("pw"), true).unwrap();
        assert_eq!(name, "X-OAUTH2");
        assert_eq!(initial, b"\0me\0tok");
    }

    #[test]
    fn the_oauth_token_comes_before_the_password_and_never_in_the_clear() {
        // No token: the password mechanisms as ever, OAUTHBEARER offered or not.
        let (name, _) = pick(&["OAUTHBEARER", "SCRAM-SHA-256"], &Credentials::new("me", "pw"), true).unwrap();
        assert_eq!(name, "SCRAM-SHA-256");
        // A token the server has no mechanism for: the password.
        let (name, _) = pick(&["SCRAM-SHA-256"], &oauth_creds("pw"), true).unwrap();
        assert_eq!(name, "SCRAM-SHA-256");
        // ... and without one, an error that says so.
        let e = pick(&["SCRAM-SHA-256", "PLAIN"], &oauth_creds(""), true).unwrap_err();
        assert!(e.contains("neither OAUTHBEARER nor X-OAUTH2"), "{e}");
        // Cleartext: never the token; the password when there is one.
        let (name, _) = pick(&["OAUTHBEARER", "SCRAM-SHA-256"], &oauth_creds("pw"), false).unwrap();
        assert_eq!(name, "SCRAM-SHA-256");
        let e = pick(&["OAUTHBEARER", "X-OAUTH2"], &oauth_creds(""), false).unwrap_err();
        assert!(e.contains("unencrypted"), "{e}");
        // An empty token is no token.
        let mut c = oauth_creds("pw");
        c.oauth_token = Some(String::new());
        assert_eq!(pick(&["OAUTHBEARER", "SCRAM-SHA-256"], &c, true).unwrap().0, "SCRAM-SHA-256");
        // And Debug never shows it.
        assert!(!format!("{:?}", oauth_creds("pw")).contains("tok\""));
    }

    /// RFC 7628 §3.2.2's example object, and Prosody's (status and
    /// openid-configuration, no scope), with escaped slashes.
    #[test]
    fn the_error_challenge_is_read_for_status_scope_and_discovery_url() {
        let c = OAuthChallenge::parse(
            br#"{ "status":"invalid_token", "scope":"example_scope", "n": 3, "x": {"a":[1,"}"]},
               "openid-configuration":"https://example.com/.well-known/openid-configuration" }"#,
        )
        .unwrap();
        assert_eq!(c.status, "invalid_token");
        assert_eq!(c.scope, "example_scope");
        assert_eq!(c.openid_configuration, "https://example.com/.well-known/openid-configuration");
        let c = OAuthChallenge::parse(
            br#"{"status":"invalid_token","openid-configuration":"https:\/\/x.test\/.well-known\/oauth-authorization-server"}"#,
        )
        .unwrap();
        assert_eq!(c.openid_configuration, "https://x.test/.well-known/oauth-authorization-server");
        assert_eq!(c.scope, "");
        for bad in [&b""[..], b"[]", b"{\"a\"", b"\xff", b"{\"a\":1"] {
            assert_eq!(OAuthChallenge::parse(bad), None, "{bad:?}");
        }
    }
    #[test]
    fn an_xep_0082_time_out_of_range_or_with_a_malformed_offset_is_none() {
        for bad in [
            "2036-01-01T24:00:00Z",
            "2036-01-01T00:60:00Z",
            "2036-01-01T00:00:61Z",
            "2036-01-32T00:00:00Z",
            "2036-01-01T00:00:00X01:00",
            "2036-01-01T00:00:00+1:00",
            "2036-01-01T00:00:00+01:0",
            "2036-01-01T00:00:00+0100",
            "2036-01-01 00:00:00Z",
        ] {
            assert_eq!(xep0082_seconds(bad), None, "{bad:?}");
        }
        assert_eq!(xep0082_seconds(" 1970-01-01t00:00:60z "), Some(60), "lower case and a leap second");
    }

    #[test]
    fn each_channel_binding_is_named_as_rfc_5056_names_it() {
        assert_eq!(binding_type(&ChannelBinding::TlsExporter(vec![1])), Some("tls-exporter"));
        assert_eq!(binding_type(&ChannelBinding::TlsUnique(vec![1])), Some("tls-unique"));
        assert_eq!(binding_type(&ChannelBinding::None), None);
        assert_eq!(binding_type(&ChannelBinding::Unsupported), None);
    }

    /// The mechanisms built here hold a password or a token; their `Debug`
    /// says whose and which mechanism, never the secret.
    #[test]
    fn the_end_point_and_oauth_mechanisms_debug_without_their_secrets() {
        let scram = ScramEndPoint::<Sha256>::new("me", "s3cret-pw", vec![1; 32]).unwrap();
        let bearer = OAuthBearer::new(Some("me@example.test".into()), "s3cret-tok");
        let x = XOAuth2::new("me", "s3cret-tok");
        let shown = [format!("{scram:?}"), format!("{bearer:?}"), format!("{x:?}")];
        assert_eq!(shown[0], r#"ScramEndPoint { name: "SCRAM-SHA-256-PLUS", username: "me", .. }"#);
        assert_eq!(shown[1], r#"OAuthBearer { authzid: Some("me@example.test"), .. }"#);
        assert_eq!(shown[2], r#"XOAuth2 { username: "me", .. }"#);
        for s in shown {
            assert!(!s.contains("s3cret"), "{s}");
        }
    }

    /// None of them can come from the `sasl` crate's credentials (no end
    /// point, no token there), and X-OAUTH2 has no challenge to answer.
    #[test]
    fn the_end_point_and_oauth_mechanisms_refuse_the_crates_credentials_and_x_oauth2_any_challenge() {
        let creds = || sasl::common::Credentials::default().with_username("me").with_password("pw");
        assert!(matches!(ScramEndPoint::<Sha1>::from_credentials(creds()), Err(MechanismError::InvalidState)));
        assert!(matches!(OAuthBearer::from_credentials(creds()), Err(MechanismError::InvalidState)));
        assert!(matches!(XOAuth2::from_credentials(creds()), Err(MechanismError::InvalidState)));
        let mut x = XOAuth2::new("me", "tok");
        assert_eq!(x.name(), "X-OAUTH2");
        assert!(matches!(x.response(b"anything"), Err(MechanismError::InvalidState)));
        assert!(x.success(b"").is_ok());
    }

    #[test]
    fn the_error_challenge_reads_json_escapes_and_skips_members_it_does_not_know() {
        let c = OAuthChallenge::parse(
            br#"{"status":"a\nb\tc\rd\be\ff\"gA\ud800","error":"unknown","scope":"x\\y"}"#,
        )
        .unwrap();
        assert_eq!(c.status, "a\nb\tc\rd\u{8}e\u{c}f\"gA\u{fffd}");
        assert_eq!(c.scope, "x\\y");
        assert_eq!(c.openid_configuration, "");
        for bad in [&br#"{"status":"\uZZZZ"}"#[..], br#"{"status":"\u00"#, br#"{ 5 }"#, br#"{"a" "b"}"#] {
            assert_eq!(OAuthChallenge::parse(bad), None, "{:?}", String::from_utf8_lossy(bad));
        }
    }
}
