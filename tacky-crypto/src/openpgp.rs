//! OpenPGP (RFC 9580, RFC 4880) for the Delta Chat gateway's devices, over
//! rPGP (the `pgp` crate, the library Delta Chat itself uses); since 1.3.0,
//! behind the feature `openpgp`.
//!
//! What a libtacky device does with OpenPGP is chatmail's and XEP-0373's:
//! one key per account (the public half in PEP and in every mail's Autocrypt
//! header, the secret half on the devices and, encrypted with a backup code,
//! in a whitelisted PEP node), messages signed then encrypted to every
//! recipient and to the sender, and SecureJoin's symmetric handshake
//! messages. This module is those operations and nothing more: no keyring,
//! no trust model, no state. Every key and message crosses as bytes,
//! binary or ASCII-armored (both are read; binary is written, [`armor`]
//! makes the text form).
//!
//! The shapes follow chatmail core's `src/pgp.rs` (Delta Chat 2.x, rPGP
//! 0.21), so that what a libtacky device writes is what a Delta Chat device
//! would:
//!
//! - [`keygen`]: a v4 key, an Ed25519 (legacy EdDSA) primary that certifies
//!   and signs, a Curve25519 ECDH subkey that encrypts, no expiry, one user
//!   id, features SEIPDv1 and SEIPDv2, preferences AES-256/192/128,
//!   SHA-256/384/512/224, ZLIB/ZIP.
//! - [`encrypt`]: a one-pass signature (creation time, the intended
//!   recipients' fingerprints, the issuer's fingerprint and key id, as
//!   chatmail signs), optionally ZLIB-compressed, then SEIPDv2 (AES-128,
//!   OCB, 8 KiB chunks) when every recipient's key advertises it and SEIPDv1
//!   (AES-128) otherwise, the recipients' key ids left out (anonymous
//!   PKESKs), as chatmail encrypts. [`encrypt_format`] with [`Format::V1`]
//!   writes what GnuPG reads instead (v3 PKESKs naming the key ids,
//!   SEIPDv1 AES-256 with its MDC), for the XEP-0373/0374 and XEP-0027
//!   clients; `tests/openpgp_gnupg.rs` holds it to gpg.
//! - [`symmetric_encrypt`]: SecureJoin's shape, chatmail's
//!   `symm_encrypt_message`: SEIPDv2 (AES-128, OCB) under a salted S2K of
//!   the passphrase, signed when asked, never compressed (chatmail does not
//!   compress a SecureJoin message, which would leak through its size).
//! - [`secret_encrypt`]: XEP-0373 §5.4's backup: the transferable secret key
//!   under an RFC 4880 SKESK (v4) with an iterated and salted S2K of the
//!   backup code, in SEIPDv1 (AES-256), which every XEP-0373 client reads.
//!
//! Decryption reads both SEIPD versions (never the malleable SED packet),
//! checks a SEIPDv1 message's MDC before any plaintext is released, and
//! stops at a caller's limit of plaintext ([`DEFAULT_PLAIN`] unless named). Secret key material is zeroed
//! when dropped (rPGP's key types do it themselves; the plaintexts this
//! module returns are [`Zeroizing`]).
//!
//! Not here: the post-quantum algorithms (rPGP's `pqc`, which chatmail core
//! turns on to read keys it does not make yet), v6 keys of our own, key
//! revocation and expiry handling beyond skipping an expired subkey.
#![allow(clippy::indexing_slicing)]

use std::io::{BufReader, Read};

use pgp::armor::{self, BlockType, Dearmor};
use pgp::composed::{
    Deserializable, DetachedSignature, EncryptionCaps, KeyType, Message,
    MessageBuilder, SecretKeyParamsBuilder, SignedPublicKey, SignedPublicSubKey, SignedSecretKey,
    SubkeyParamsBuilder, SubpacketConfig,
};
use pgp::crypto::aead::{AeadAlgorithm, ChunkSize};
use pgp::crypto::ecc_curve::ECCCurve;
use pgp::crypto::hash::HashAlgorithm;
use pgp::crypto::public_key::PublicKeyAlgorithm;
use pgp::crypto::sym::SymmetricKeyAlgorithm;
use pgp::packet::{Signature, Subpacket, SubpacketData};
use pgp::ser::Serialize;
use pgp::types::{
    CompressionAlgorithm, EcdhPublicParams, Fingerprint, KeyDetails, KeyVersion, Password,
    PublicParams, SigningKey, StringToKey, Timestamp,
};
use rand_core_06::OsRng;
use zeroize::Zeroizing;

/// The most plaintext a decryption may be asked to return: 256 MiB.
pub const MAX_PLAIN: usize = 256 << 20;

/// The plaintext a decryption returns when its caller names no limit:
/// 64 MiB, what the chatmail MIME reader takes. A compressed message can
/// claim any size; inflating stops one byte past the limit, the message is
/// refused ([`Error::Message`]) and nothing of it is returned (review of
/// 2026-11-17, M4: a ZLIB bomb held 256 MiB before).
pub const DEFAULT_PLAIN: usize = 64 << 20;

/// The symmetric cipher of every message this module writes but the
/// backup's, chatmail core's choice.
const MESSAGE_CIPHER: SymmetricKeyAlgorithm = SymmetricKeyAlgorithm::AES128;

/// What can go wrong. A message never says more than its kind: a failed
/// decryption does not tell a wrong key from a damaged message.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Error {
    /// An argument the call does not take: no recipients, a user id with
    /// control characters, an address with `<` or `>`.
    Arg,
    /// A key that does not parse, whose self-signatures do not verify, a
    /// public key where a secret one is wanted, or a key with nothing to do
    /// the operation with (no encryption subkey).
    Key,
    /// Data that is not the OpenPGP message, signature or armor the call
    /// reads, or a plaintext over the caller's limit.
    Message,
    /// The message is not encrypted to this key or passphrase, or does not
    /// decrypt (its integrity check fails).
    Decrypt,
    /// The passphrase does not unlock a protected secret key.
    Passphrase,
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Error::Arg => "an argument the call does not take",
            Error::Key => "not a usable OpenPGP key",
            Error::Message => "not a readable OpenPGP message",
            Error::Decrypt => "the message does not decrypt with this key or passphrase",
            Error::Passphrase => "the passphrase does not unlock the secret key",
        })
    }
}

impl std::error::Error for Error {}

type Result<T> = std::result::Result<T, Error>;

/// A fresh key: the transferable secret key and public key, binary, and
/// the primary key's fingerprint.
#[derive(Debug)]
pub struct Keypair {
    /// The transferable secret key (RFC 9580 §10.2), binary, unprotected.
    pub secret: Zeroizing<Vec<u8>>,
    /// The transferable public key (§10.1), binary.
    pub public: Vec<u8>,
    /// The primary key's fingerprint, uppercase hex (40 digits for v4).
    pub fpr: String,
}

/// A decrypted message.
#[derive(Debug)]
pub struct Decrypted {
    /// The literal data.
    pub plain: Zeroizing<Vec<u8>>,
    /// The primary fingerprint of the verifying key whose signature checked,
    /// else empty. Never the issuer an unverified signature claims (review
    /// of 2026-11-17: callers took a claimed issuer for proof).
    pub signed_by: String,
    /// Whether a signature checked against one of the verifying keys: 1
    /// exactly when `signed_by` is not empty.
    pub valid: bool,
    /// The indexes (0-based) of the verifying keys that did not read as
    /// keys and were skipped: one bad stored key does not make a sender's
    /// mail undecryptable (review of 2026-11-17, M3), and the caller learns
    /// which one to drop.
    pub skipped: Vec<usize>,
}

/// One subkey of [`KeyInfo`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SubkeyInfo {
    /// The subkey's fingerprint, uppercase hex.
    pub fpr: String,
    /// Its algorithm, as [`KeyInfo::algo`] names them.
    pub algo: String,
    /// Its creation time, seconds since the epoch.
    pub created: u32,
    /// What its binding signature allows: `certify`, `sign`, `encrypt`,
    /// `authenticate`, in that order.
    pub usage: Vec<&'static str>,
}

/// What a key says about itself.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KeyInfo {
    /// The primary key's fingerprint, uppercase hex.
    pub fpr: String,
    /// The user ids, as UTF-8 (an invalid sequence replaced).
    pub userids: Vec<String>,
    /// The primary key's creation time, seconds since the epoch.
    pub created: u32,
    /// The primary key's algorithm: `ed25519` (legacy EdDSA or RFC 9580's),
    /// `cv25519` (ECDH over Curve25519), `x25519`, `nistp256`, `rsa`, ...
    pub algo: String,
    /// The subkeys.
    pub subkeys: Vec<SubkeyInfo>,
    /// Whether the key read was a secret key.
    pub secret: bool,
}

// ---- reading -------------------------------------------------------------

fn is_armored(bytes: &[u8]) -> bool {
    let start = bytes.iter().position(|b| !b.is_ascii_whitespace()).unwrap_or(bytes.len());
    bytes[start..].starts_with(b"-----BEGIN PGP")
}

/// A public key, binary or armored; a secret key reads as its public half.
pub(crate) fn read_public(bytes: &[u8]) -> Result<SignedPublicKey> {
    let key = match SignedPublicKey::from_reader_single(bytes) {
        Ok((key, _)) => key,
        Err(_) => read_secret(bytes)?.to_public_key(),
    };
    key.verify_bindings().map_err(|_| Error::Key)?;
    Ok(key)
}

/// A secret key, binary or armored.
pub(crate) fn read_secret(bytes: &[u8]) -> Result<SignedSecretKey> {
    let (key, _) = SignedSecretKey::from_reader_single(bytes).map_err(|_| Error::Key)?;
    key.verify_bindings().map_err(|_| Error::Key)?;
    Ok(key)
}

/// A message, binary or armored.
fn read_message(bytes: &[u8]) -> Result<Message<'_>> {
    if is_armored(bytes) {
        Message::from_armor(bytes).map(|(m, _)| m).map_err(|_| Error::Message)
    } else {
        Message::from_bytes(bytes).map_err(|_| Error::Message)
    }
}

fn hex(fpr: &Fingerprint) -> String {
    format!("{fpr:X}")
}

/// Fails with [`Error::Passphrase`] when `pw` does not unlock a protected
/// part of `key`; an unprotected key takes any passphrase.
fn unlock(key: &SignedSecretKey, pw: &Password) -> Result<()> {
    let bad = |r: pgp::errors::Result<pgp::errors::Result<()>>| !matches!(r, Ok(Ok(())));
    if key.primary_key.secret_params().is_encrypted() && bad(key.primary_key.unlock(pw, |_, _| Ok(()))) {
        return Err(Error::Passphrase);
    }
    for sub in &key.secret_subkeys {
        if sub.key.secret_params().is_encrypted() && bad(sub.key.unlock(pw, |_, _| Ok(()))) {
            return Err(Error::Passphrase);
        }
    }
    Ok(())
}

// ---- keys ----------------------------------------------------------------

/// A fresh key for `addr`, with the user id `NAME <ADDR>`, or `<ADDR>` when
/// `name` is empty (what Delta Chat writes: its keys carry no name, since
/// the public key travels in every mail's header). Neither may hold a
/// control character, `<` or `>`; `addr` may not be empty.
pub fn keygen(name: &str, addr: &str) -> Result<Keypair> {
    let bad = |s: &str| s.chars().any(|c| c.is_control() || c == '<' || c == '>');
    if addr.is_empty() || bad(addr) || bad(name) || name.trim() != name {
        return Err(Error::Arg);
    }
    let uid = if name.is_empty() { format!("<{addr}>") } else { format!("{name} <{addr}>") };
    let subkey = SubkeyParamsBuilder::default()
        .key_type(KeyType::ECDH(ECCCurve::Curve25519Legacy))
        .can_encrypt(EncryptionCaps::All)
        .build()
        .map_err(|_| Error::Arg)?;
    let params = SecretKeyParamsBuilder::default()
        .key_type(KeyType::Ed25519Legacy)
        .can_certify(true)
        .can_sign(true)
        .feature_seipd_v2(true)
        .primary_user_id(uid)
        .preferred_symmetric_algorithms(
            vec![SymmetricKeyAlgorithm::AES256, SymmetricKeyAlgorithm::AES192, SymmetricKeyAlgorithm::AES128]
                .into(),
        )
        .preferred_hash_algorithms(
            vec![HashAlgorithm::Sha256, HashAlgorithm::Sha384, HashAlgorithm::Sha512, HashAlgorithm::Sha224]
                .into(),
        )
        .preferred_compression_algorithms(vec![CompressionAlgorithm::ZLIB, CompressionAlgorithm::ZIP].into())
        .subkey(subkey)
        .build()
        .map_err(|_| Error::Arg)?;
    let key = params.generate(OsRng).map_err(|_| Error::Key)?;
    key.verify_bindings().map_err(|_| Error::Key)?;
    let secret = Zeroizing::new(key.to_bytes().map_err(|_| Error::Key)?);
    let public = key.to_public_key().to_bytes().map_err(|_| Error::Key)?;
    Ok(Keypair { secret, public, fpr: hex(&key.fingerprint()) })
}

/// The primary fingerprint of a public or secret key, uppercase hex (as
/// Autocrypt and SecureJoin write it).
pub fn fingerprint(key: &[u8]) -> Result<String> {
    Ok(hex(&read_public(key)?.fingerprint()))
}

fn algo_name(algo: PublicKeyAlgorithm, params: &PublicParams) -> String {
    match (algo, params) {
        (PublicKeyAlgorithm::EdDSALegacy | PublicKeyAlgorithm::Ed25519, _) => "ed25519".into(),
        (PublicKeyAlgorithm::ECDH, PublicParams::ECDH(p)) => match p {
            EcdhPublicParams::Curve25519Legacy { .. } => "cv25519".into(),
            other => match other.curve() {
                ECCCurve::P256 => "nistp256".into(),
                ECCCurve::P384 => "nistp384".into(),
                ECCCurve::P521 => "nistp521".into(),
                c => format!("ecdh-{c:?}").to_lowercase(),
            },
        },
        (PublicKeyAlgorithm::ECDSA, PublicParams::ECDSA(p)) => match p.curve() {
            ECCCurve::P256 => "nistp256".into(),
            ECCCurve::P384 => "nistp384".into(),
            ECCCurve::P521 => "nistp521".into(),
            c => format!("ecdsa-{c:?}").to_lowercase(),
        },
        (PublicKeyAlgorithm::RSA | PublicKeyAlgorithm::RSAEncrypt | PublicKeyAlgorithm::RSASign, _) => {
            "rsa".into()
        }
        (a, _) => format!("{a:?}").to_lowercase(),
    }
}

fn usage(sig: Option<&Signature>) -> Vec<&'static str> {
    let Some(sig) = sig else { return Vec::new() };
    let flags = sig.key_flags();
    let mut out = Vec::new();
    if flags.certify() {
        out.push("certify");
    }
    if flags.sign() {
        out.push("sign");
    }
    if flags.encrypt_comms() || flags.encrypt_storage() {
        out.push("encrypt");
    }
    if flags.authentication() {
        out.push("authenticate");
    }
    out
}

/// What a public or secret key says about itself.
pub fn info(key: &[u8]) -> Result<KeyInfo> {
    let secret = read_secret(key).is_ok();
    let key = read_public(key)?;
    let primary = &key.primary_key;
    Ok(KeyInfo {
        fpr: hex(&primary.fingerprint()),
        userids: key.details.users.iter().map(|u| String::from_utf8_lossy(u.id.id()).into_owned()).collect(),
        created: primary.created_at().as_secs(),
        algo: algo_name(primary.algorithm(), primary.public_params()),
        subkeys: key
            .public_subkeys
            .iter()
            .map(|s| SubkeyInfo {
                fpr: hex(&s.key.fingerprint()),
                algo: algo_name(s.key.algorithm(), s.key.public_params()),
                created: s.key.created_at().as_secs(),
                usage: usage(s.signatures.first()),
            })
            .collect(),
        secret,
    })
}

// ---- armor ---------------------------------------------------------------

/// Bytes [`armor::write`] takes as they are.
struct Raw<'a>(&'a [u8]);

impl Serialize for Raw<'_> {
    fn to_writer<W: std::io::Write>(&self, w: &mut W) -> pgp::errors::Result<()> {
        w.write_all(self.0)?;
        Ok(())
    }
    fn write_len(&self) -> usize {
        self.0.len()
    }
}

/// The tag of the first packet (RFC 9580 §4.2), whichever header format.
fn first_tag(bytes: &[u8]) -> Option<u8> {
    let b = *bytes.first()?;
    if b & 0x80 == 0 {
        None
    } else if b & 0x40 != 0 {
        Some(b & 0x3f)
    } else {
        Some((b >> 2) & 0x0f)
    }
}

/// The ASCII armor of binary OpenPGP data, its block type from the first
/// packet: a secret key (tag 5) is a PRIVATE KEY BLOCK, a public key (6) a
/// PUBLIC KEY BLOCK, a signature (2) a SIGNATURE, anything else a MESSAGE.
pub fn armor(bytes: &[u8]) -> Result<String> {
    let typ = match first_tag(bytes).ok_or(Error::Message)? {
        5 => BlockType::PrivateKey,
        6 => BlockType::PublicKey,
        2 => BlockType::Signature,
        _ => BlockType::Message,
    };
    let mut out = Vec::with_capacity(bytes.len() * 4 / 3 + 128);
    armor::write(&Raw(bytes), typ, &mut out, None, true).map_err(|_| Error::Message)?;
    String::from_utf8(out).map_err(|_| Error::Message)
}

/// The binary data inside ASCII armor (headers and checksum dropped).
pub fn dearmor(text: &[u8]) -> Result<Vec<u8>> {
    let mut reader = Dearmor::new(BufReader::new(text));
    let mut out = Vec::new();
    reader.read_to_end(&mut out).map_err(|_| Error::Message)?;
    if reader.typ.is_none() || out.is_empty() {
        return Err(Error::Message);
    }
    Ok(out)
}

// ---- messages ------------------------------------------------------------

/// The encryption subkey a message to `key` goes to: one whose algorithm
/// encrypts, whose binding signature says it may encrypt communications,
/// and which has not expired; the newest of those.
fn encryption_subkey(key: &SignedPublicKey, now: u32) -> Option<&SignedPublicSubKey> {
    key.public_subkeys
        .iter()
        .filter(|s| s.key.algorithm().can_encrypt())
        .filter(|s| {
            let Some(sig) = s.signatures.first() else { return false };
            if !sig.key_flags().encrypt_comms() {
                return false;
            }
            match sig.key_expiration_time().filter(|d| d.as_secs() != 0) {
                Some(d) => now <= s.key.created_at().as_secs().saturating_add(d.as_secs()),
                None => true,
            }
        })
        .max_by_key(|s| s.key.created_at().as_secs())
}

/// Whether a key advertises SEIPDv2 (RFC 9580's features subpacket) on a
/// self-signature: a user id's or a direct key signature.
fn supports_seipd_v2(key: &SignedPublicKey) -> bool {
    key.details
        .users
        .iter()
        .flat_map(|u| u.signatures.iter())
        .chain(key.details.direct_signatures.iter())
        .any(|s| s.features().is_some_and(|f| f.seipd_v2()))
}

/// chatmail's signature subpackets: the creation time (critical), each
/// recipient's fingerprint (intended recipients), the issuer's fingerprint;
/// unhashed, the issuer's key id for a v4 key.
fn signature_subpackets(now: Timestamp, signer: &SignedSecretKey, to: &[SignedPublicKey]) -> Result<SubpacketConfig> {
    let e = |_| Error::Key;
    let mut hashed = vec![Subpacket::critical(SubpacketData::SignatureCreationTime(now)).map_err(e)?];
    for key in to {
        let data = SubpacketData::IntendedRecipientFingerprint(key.fingerprint());
        hashed.push(if signer.version() < KeyVersion::V6 {
            Subpacket::regular(data).map_err(e)?
        } else {
            Subpacket::critical(data).map_err(e)?
        });
    }
    hashed.push(Subpacket::regular(SubpacketData::IssuerFingerprint(signer.fingerprint())).map_err(e)?);
    let mut unhashed = vec![];
    if signer.version() <= KeyVersion::V4 {
        unhashed.push(Subpacket::regular(SubpacketData::IssuerKeyId(signer.legacy_key_id())).map_err(e)?);
    }
    Ok(SubpacketConfig::UserDefined { hashed, unhashed })
}

/// The encrypted container [`encrypt_format`] writes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Format {
    /// SEIPDv2 when every recipient's key is v6 or advertises SEIPDv2,
    /// SEIPDv1 otherwise: chatmail's choice (Delta Chat reads both).
    Auto,
    /// v3 PKESKs naming each recipient's key id, SEIPDv1 (AES-256, MDC):
    /// what GnuPG reads (XEP-0373/0374 and XEP-0027 clients: Gajim, Dino,
    /// Profanity), whatever the keys advertise.
    V1,
    /// SEIPDv2 (AES-128, OCB) to every key, anonymous v6 PKESKs.
    V2,
}

/// `plain` signed with `sign` (a secret key and its passphrase), when
/// given, then encrypted to every key of `to`, ZLIB-compressed when
/// `compress` (the module's header has the shape). The sender is a
/// recipient only when its own public key is in `to`. [`Format::Auto`].
pub fn encrypt(plain: &[u8], to: &[&[u8]], sign: Option<(&[u8], &[u8])>, compress: bool) -> Result<Vec<u8>> {
    encrypt_format(plain, to, sign, compress, Format::Auto)
}

/// [`encrypt`] in the container `format` names.
pub fn encrypt_format(
    plain: &[u8],
    to: &[&[u8]],
    sign: Option<(&[u8], &[u8])>,
    compress: bool,
    format: Format,
) -> Result<Vec<u8>> {
    if to.is_empty() {
        return Err(Error::Arg);
    }
    let keys = to.iter().map(|k| read_public(k)).collect::<Result<Vec<_>>>()?;
    let now = Timestamp::now();
    let subkeys = keys
        .iter()
        .map(|k| encryption_subkey(k, now.as_secs()).ok_or(Error::Key))
        .collect::<Result<Vec<_>>>()?;
    let signer = match sign {
        Some((key, pw)) => {
            let key = read_secret(key)?;
            let pw = Password::from(pw);
            unlock(&key, &pw)?;
            Some((key, pw))
        }
        None => None,
    };
    let subpackets = match &signer {
        Some((key, _)) => Some(signature_subpackets(now, key, &keys)?),
        None => None,
    };
    let builder = MessageBuilder::from_bytes("", plain.to_vec());
    let mut rng = OsRng;
    // The two SEIPD versions are two builder types with the same methods.
    macro_rules! finish {
        ($msg:ident, $named:expr) => {{
            for sub in &subkeys {
                if $named {
                    $msg.encrypt_to_key(&mut rng, sub).map_err(|_| Error::Key)?;
                } else {
                    $msg.encrypt_to_key_anonymous(&mut rng, sub).map_err(|_| Error::Key)?;
                }
            }
            if let (Some((key, pw)), Some(subpackets)) = (&signer, subpackets) {
                let pw = Password::from(pw.read().as_slice());
                $msg.sign_with_subpackets(&key.primary_key, pw, key.primary_key.hash_alg(), subpackets);
            }
            if compress {
                $msg.compression(CompressionAlgorithm::ZLIB);
            }
            $msg.to_vec(&mut rng).map_err(|_| Error::Key)
        }};
    }
    let v2 = match format {
        Format::Auto => keys.iter().all(|k| k.version() >= KeyVersion::V6 || supports_seipd_v2(k)),
        Format::V1 => false,
        Format::V2 => true,
    };
    if v2 {
        let mut msg = builder.seipd_v2(&mut rng, MESSAGE_CIPHER, AeadAlgorithm::Ocb, ChunkSize::C8KiB);
        finish!(msg, false)
    } else if format == Format::V1 {
        // GnuPG's form: its key ids named (an anonymous PKESK makes gpg
        // try every secret key and ask for each), AES-256.
        let mut msg = builder.seipd_v1(&mut rng, SymmetricKeyAlgorithm::AES256);
        finish!(msg, true)
    } else {
        let mut msg = builder.seipd_v1(&mut rng, MESSAGE_CIPHER);
        finish!(msg, false)
    }
}

/// The primary key and the signing-capable subkeys of `key`, the keys a
/// signature by its holder can verify against.
fn verifiers(key: &SignedPublicKey) -> Vec<&dyn pgp::types::VerifyingKey> {
    let mut out: Vec<&dyn pgp::types::VerifyingKey> = vec![&key.primary_key];
    for sub in &key.public_subkeys {
        if sub.signatures.first().is_some_and(|s| s.key_flags().sign()) {
            out.push(&sub.key);
        }
    }
    out
}

/// A caller's plaintext limit: 0 is [`DEFAULT_PLAIN`]; over [`MAX_PLAIN`]
/// is refused.
fn plain_limit(max: usize) -> Result<usize> {
    match max {
        0 => Ok(DEFAULT_PLAIN),
        n if n <= MAX_PLAIN => Ok(n),
        _ => Err(Error::Arg),
    }
}

/// Reads a decrypted message to its end (at most `max` bytes) and checks
/// its signatures against the keys of `verify` that read as keys.
fn finish_read(msg: Message<'_>, verify: &[&[u8]], max: usize) -> Result<Decrypted> {
    let mut keys = Vec::with_capacity(verify.len());
    let mut skipped = Vec::new();
    for (i, k) in verify.iter().enumerate() {
        match read_public(k) {
            Ok(key) => keys.push(key),
            Err(_) => skipped.push(i),
        }
    }
    let mut msg = msg.decompress().map_err(|_| Error::Message)?;
    // A compressed packet inside another (no writer of ours makes one, but
    // the grammar allows it), a few levels deep.
    for _ in 0..4 {
        if !msg.is_compressed() {
            break;
        }
        msg = msg.decompress().map_err(|_| Error::Message)?;
    }
    if msg.is_encrypted() || msg.is_compressed() {
        return Err(Error::Message);
    }
    let mut plain = Zeroizing::new(Vec::new());
    let read = (&mut msg).take(max as u64 + 1).read_to_end(&mut plain);
    match read {
        Ok(n) if n <= max => {}
        _ => return Err(Error::Message),
    }
    let (mut signed_by, mut valid) = (String::new(), false);
    if let Message::Signed { reader, .. } = &msg {
        'found: for i in 0..reader.num_signatures() {
            for key in &keys {
                for v in verifiers(key) {
                    if msg.verify_nested_explicit(i, v).is_ok() {
                        signed_by = hex(&key.fingerprint());
                        valid = true;
                        break 'found;
                    }
                }
            }
        }
    }
    Ok(Decrypted { plain, signed_by, valid, skipped })
}

/// Decrypts `message` (binary or armored) with `secret` (unlocked with
/// `passphrase` when protected) and checks its signature against each key of
/// `verify`, returning at most `max` bytes of plaintext (0: [`DEFAULT_PLAIN`]).
pub fn decrypt(message: &[u8], secret: &[u8], passphrase: &[u8], verify: &[&[u8]], max: usize) -> Result<Decrypted> {
    let max = plain_limit(max)?;
    let key = read_secret(secret)?;
    let pw = Password::from(passphrase);
    unlock(&key, &pw)?;
    let msg = read_message(message)?;
    if !msg.is_encrypted() {
        return Err(Error::Message);
    }
    let msg = msg.decrypt(&pw, &key).map_err(|_| Error::Decrypt)?;
    finish_read(msg, verify, max)
}

/// A detached signature (binary, type 0x00: binary data) over `data` by the
/// primary key of `secret`.
pub fn sign(data: &[u8], secret: &[u8], passphrase: &[u8]) -> Result<Vec<u8>> {
    let key = read_secret(secret)?;
    let pw = Password::from(passphrase);
    unlock(&key, &pw)?;
    let sig = DetachedSignature::sign_binary_data(OsRng, &key.primary_key, &pw, key.primary_key.hash_alg(), data)
        .map_err(|_| Error::Key)?;
    sig.to_bytes().map_err(|_| Error::Key)
}

/// Whether `sig` (a detached signature, binary or armored) is a valid
/// signature over `data` by `public`'s primary key or a signing subkey.
pub fn verify(data: &[u8], sig: &[u8], public: &[u8]) -> Result<bool> {
    let key = read_public(public)?;
    let (sig, _) = DetachedSignature::from_reader_single(sig).map_err(|_| Error::Message)?;
    Ok(sig.verify(&key.primary_key, data).is_ok()
        || key
            .public_subkeys
            .iter()
            .filter(|s| s.signatures.first().is_some_and(|g| g.key_flags().sign()))
            .any(|s| sig.verify(&s.key, data).is_ok()))
}

/// `data` encrypted under `passphrase`, SecureJoin's shape (the module's
/// header), signed by `sign` (a secret key and its passphrase) when given.
pub fn symmetric_encrypt(data: &[u8], passphrase: &[u8], sign: Option<(&[u8], &[u8])>) -> Result<Vec<u8>> {
    if passphrase.is_empty() {
        return Err(Error::Arg);
    }
    let signer = match sign {
        Some((key, pw)) => {
            let key = read_secret(key)?;
            let pw = Password::from(pw);
            unlock(&key, &pw)?;
            Some((key, pw))
        }
        None => None,
    };
    let mut rng = OsRng;
    let mut salt = [0u8; 8];
    rand_core_06::RngCore::fill_bytes(&mut rng, &mut salt);
    let s2k = StringToKey::Salted { hash_alg: HashAlgorithm::default(), salt };
    let mut msg = MessageBuilder::from_bytes("", data.to_vec()).seipd_v2(
        &mut rng,
        MESSAGE_CIPHER,
        AeadAlgorithm::Ocb,
        ChunkSize::C8KiB,
    );
    msg.encrypt_with_password(&mut rng, s2k, &Password::from(passphrase)).map_err(|_| Error::Arg)?;
    if let Some((key, pw)) = &signer {
        let pw = Password::from(pw.read().as_slice());
        msg.sign(&key.primary_key, pw, key.primary_key.hash_alg());
    }
    msg.to_vec(&mut rng).map_err(|_| Error::Arg)
}

/// Decrypts a message encrypted under `passphrase` (either SEIPD version,
/// any S2K rPGP reads) and checks its signature against `verify`, at most
/// `max` bytes of plaintext (0: [`DEFAULT_PLAIN`]).
pub fn symmetric_decrypt(message: &[u8], passphrase: &[u8], verify: &[&[u8]], max: usize) -> Result<Decrypted> {
    let max = plain_limit(max)?;
    let msg = read_message(message)?;
    if !msg.is_encrypted() {
        return Err(Error::Message);
    }
    let msg = msg.decrypt_with_password(&Password::from(passphrase)).map_err(|_| Error::Decrypt)?;
    finish_read(msg, verify, max)
}

/// XEP-0373 §5.4's secret key backup: `secret` (a transferable secret key)
/// under `passphrase` (the backup code, dashes and all), the module
/// header's shape.
pub fn secret_encrypt(secret: &[u8], passphrase: &[u8]) -> Result<Vec<u8>> {
    if passphrase.is_empty() {
        return Err(Error::Arg);
    }
    let key = read_secret(secret)?;
    let bytes = Zeroizing::new(key.to_bytes().map_err(|_| Error::Key)?);
    let mut rng = OsRng;
    let s2k = StringToKey::new_default(&mut rng);
    let mut msg =
        MessageBuilder::from_bytes("", bytes.to_vec()).seipd_v1(&mut rng, SymmetricKeyAlgorithm::AES256);
    msg.encrypt_with_password(s2k, &Password::from(passphrase)).map_err(|_| Error::Arg)?;
    msg.to_vec(&mut rng).map_err(|_| Error::Arg)
}

/// The secret key inside a [`secret_encrypt`] backup (or another
/// client's), binary; [`Error::Key`] when what decrypts is no secret key.
pub fn secret_decrypt(blob: &[u8], passphrase: &[u8]) -> Result<Zeroizing<Vec<u8>>> {
    // A transferable secret key is kilobytes; 1 MiB is room for any.
    let d = symmetric_decrypt(blob, passphrase, &[], 1 << 20)?;
    let key = read_secret(&d.plain)?;
    Ok(Zeroizing::new(key.to_bytes().map_err(|_| Error::Key)?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn first_tag_reads_both_header_formats() {
        assert_eq!(first_tag(&[0xc6, 0x33]), Some(6));
        assert_eq!(first_tag(&[0x99, 0x01]), Some(6));
        assert_eq!(first_tag(&[0x95]), Some(5));
        assert_eq!(first_tag(&[0x41]), None);
        assert_eq!(first_tag(&[]), None);
    }

    #[test]
    fn errors_say_what_went_wrong() {
        for (e, word) in [
            (Error::Arg, "argument"),
            (Error::Key, "key"),
            (Error::Message, "message"),
            (Error::Decrypt, "decrypt"),
            (Error::Passphrase, "passphrase"),
        ] {
            assert!(e.to_string().contains(word), "{e:?}");
        }
    }

    #[test]
    fn armor_detection_skips_whitespace() {
        assert!(is_armored(b"\n  -----BEGIN PGP MESSAGE-----"));
        assert!(!is_armored(b"\xc1\x0c"));
    }
}
