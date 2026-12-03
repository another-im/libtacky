//! The OMEMO ratchet (XEP-0384), from scratch.
//!
//! What a device needs to take part in OMEMO, and nothing of XMPP: a
//! [`store::Store`] of its identity, signed pre-key and pre-keys; a
//! [`session::Session`] per peer device, started from the peer's bundle or
//! from their first message; the key material of a payload wrapped for one
//! device by `encrypt_key` and unwrapped by `decrypt_key`; the payload
//! itself sealed and opened by [`payload`]. The host (Tcl, through the C ABI
//! in `ffi`) publishes bundles and device lists, carries the bytes in the
//! stanzas, keeps what `to_bytes` gives it and decides whom to trust, as the
//! first Tacky's omemo.tcl did over picomemo, whose shape this follows.
//!
//! Two profiles exist on the network: OMEMO 0.3 (`eu.siacs.conversations.
//! axolotl`, the one every client speaks) and OMEMO 2 (`urn:xmpp:omemo:2`,
//! XEP-0384 0.8 and later). They differ in constants and encodings, not in
//! the ratchet, so the ratchet is generic over a [`Profile`]: [`Legacy`] and
//! [`V2`]. One [`store::Store`] serves both, under one identity secret
//! whose public half each profile encodes its own way (the X25519 u for
//! OMEMO 0.3, the Ed25519 point with a clear sign bit for OMEMO 2: one
//! identity, two encodings); a device running both at once keeps a session
//! per peer device per profile, which is the host's business. Nothing here
//! implements a primitive: hashing, AES and X25519 are tacky-crypto's;
//! XEdDSA is written in [`xeddsa`] over curve25519-dalek's arithmetic.

// Unsafe code is for the C boundary alone: `ffi` allows it on itself, and
// every raw pointer it takes is checked there before it is used.
#![deny(unsafe_code)]

pub mod ffi;
pub mod ffi_pq;
pub mod payload;
#[cfg(feature = "pq")]
pub mod pq;
pub mod protobuf;
pub mod session;
pub mod store;
pub mod wire;
pub mod xeddsa;

use zeroize::{Zeroize, ZeroizeOnDrop};

/// 32 bytes: an X25519 key, either half, a chain key, a root key.
pub type Key = [u8; 32];

/// A 64-byte XEdDSA signature.
pub type Signature = [u8; 64];

/// An X25519 key pair; the secret is wiped when dropped.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct KeyPair {
    /// The 32 raw bytes, clamped at use as X25519 does.
    pub secret: Key,
    /// X25519(secret, 9).
    pub public: Key,
}

impl KeyPair {
    /// A fresh pair from the operating system's randomness.
    pub fn generate() -> Result<Self, Error> {
        let mut secret = zeroize::Zeroizing::new([0; 32]);
        tacky_crypto::random::fill(&mut *secret).or(Err(Error::Random))?;
        Ok(Self::from_secret(*secret))
    }

    /// The pair a stored secret names.
    pub fn from_secret(secret: Key) -> Self {
        KeyPair { public: tacky_crypto::curve::x25519_public(&secret), secret }
    }
}

/// The secret stays out of every debug print.
impl std::fmt::Debug for KeyPair {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("KeyPair").field("public", &self.public).finish_non_exhaustive()
    }
}

/// What can go wrong. Seven kinds, because a host acts differently on each:
/// retry randomness, drop a malformed message, treat a failed check as the
/// peer's fault or ours, take a message as one read before, start a session
/// over that has fallen behind the peer's, or ask whom to trust.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Error {
    /// The operating system gave no random bytes.
    Random,
    /// Bytes that are not the message, bundle or record they claim to be:
    /// a wrong version byte, a protobuf that does not parse, a key of the
    /// wrong length.
    Encoding,
    /// A check failed: a MAC, a tag, a signature, or a Diffie-Hellman that
    /// came out all zero.
    Crypto,
    /// The ratchet has moved past this message: its key was used (a message
    /// unwrapped before, in the current chain or from a skipped key), or a
    /// pre-key message's key exchange was accepted before and is no longer
    /// the session's (a replay). Also a counter at its end, which no
    /// session reaches. Nothing failed a check; the session is fine.
    State,
    /// A message too far ahead of its chain: more than
    /// [`session::MAX_SKIP`] keys would have to be derived and kept to reach
    /// it. Refused before its MAC, so it may be forged; when it is not, the
    /// peer's chain has run away from ours and only a new key exchange
    /// brings the two together again.
    Gap,
    /// A pre-key message naming a one-time or signed pre-key the store no
    /// longer has (spent, rotated out, or never ours). Refused before any
    /// Diffie-Hellman or MAC, so it may be forged; when it is not, the peer
    /// holds a session we cannot have, and only a new key exchange brings
    /// the two together again.
    Prekey,
    /// A pre-key message that would restart a session under another
    /// identity key than the session's: it verified, and was refused with
    /// nothing changed, so that a new identity reaches the host's trust
    /// decision instead of replacing a session it trusts.
    Identity,
    /// PQ-OMEMO2 only: a session we started whose key exchange has had no
    /// answer for 30 days, which libsignal no longer sends on
    /// (`MAX_UNACKNOWLEDGED_SESSION_AGE`): a new one is started from the
    /// peer's bundle. Nothing changed.
    Stale,
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Error::Random => "the operating system gave no random bytes",
            Error::Encoding => "malformed bytes",
            Error::Crypto => "a MAC, tag, signature or key agreement did not verify",
            Error::State => "the ratchet has moved past this step",
            Error::Gap => "a message too far ahead of its chain",
            Error::Prekey => "a pre-key message naming a pre-key the store no longer has",
            Error::Identity => "a key exchange under another identity than the session's",
            Error::Stale => "a key exchange unanswered for too long",
        })
    }
}

impl std::error::Error for Error {}

/// The constants and encodings that make one OMEMO profile out of the one
/// ratchet. Everything a profile changes is here: [`Legacy`] and [`V2`]
/// are two `impl`s of it. A profile is a marker type without state, hence
/// the bounds: they let a session derive them.
pub trait Profile: Clone + Eq {
    /// The profile's number in a session's bytes, so that a record kept
    /// under one profile is never read as another's: 1 for OMEMO 0.3, 2 for
    /// OMEMO 2. The C ABI's `TACKY_OMEMO_PROFILE_*` are these numbers.
    const ID: u32;
    /// The byte in front of a message, when the profile has one:
    /// `(3 << 4) | 3` for OMEMO 0.3 (libsignal's current and minimum
    /// version), none for OMEMO 2.
    const VERSION: Option<u8>;
    /// The byte in front of a public key on the wire: 0x05, libsignal's
    /// Curve25519 type, for OMEMO 0.3; none for OMEMO 2.
    const KEY_PREFIX: Option<u8>;
    /// How many bytes of the HMAC-SHA256 over a message are sent: 8 for
    /// OMEMO 0.3, 16 for OMEMO 2.
    const MAC_LEN: usize;
    /// Where the MAC travels: appended to the message (OMEMO 0.3), or beside
    /// it in an `OMEMOAuthenticatedMessage` (OMEMO 2, field 1 the MAC, field
    /// 2 the `OMEMOMessage`).
    const AUTHENTICATED: bool;
    /// Which identity key the MAC takes first: the sender's (OMEMO 0.3,
    /// libsignal), or the session initiator's whichever way a message goes
    /// (OMEMO 2: XEP-0384's AD = IK_A ‖ IK_B, as python-twomemo and
    /// libomemo-c bind it; picomemo's OMEMO 2 build takes the sender's).
    const AD_INITIATOR_FIRST: bool;
    /// HKDF info of the X3DH secret.
    const INFO_X3DH: &'static [u8];
    /// HKDF info of a root-key step.
    const INFO_ROOT: &'static [u8];
    /// HKDF info of a message key's 80 bytes (cipher key, MAC key, IV).
    const INFO_MESSAGE: &'static [u8];
    /// The protobuf field numbers of the two messages.
    const FIELDS: wire::Fields;

    /// Our identity public key as this profile publishes it and binds it
    /// into every MAC, from the store's one identity pair.
    fn identity_key(identity: &KeyPair) -> Key;

    /// The X25519 public key a peer's identity, in this profile's encoding,
    /// agrees with in X3DH. [`Error::Encoding`] when it is no key.
    fn agreement_key(identity: &Key) -> Result<Key, Error>;

    /// Sign `message` with the identity secret as this profile signs.
    fn sign(secret: &Key, message: &[u8], random: &[u8; 64]) -> Signature;

    /// Verify a signature this profile's way under an identity in its
    /// encoding.
    fn verify(identity: &Key, message: &[u8], signature: &Signature) -> Result<(), Error>;
}

/// OMEMO 0.3, `eu.siacs.conversations.axolotl`: libsignal's protocol
/// version 3 as Conversations, Gajim, Dino and the rest speak it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Legacy;

impl Profile for Legacy {
    const ID: u32 = 1;
    const VERSION: Option<u8> = Some(0x33);
    const KEY_PREFIX: Option<u8> = Some(0x05);
    const MAC_LEN: usize = 8;
    const AUTHENTICATED: bool = false;
    const AD_INITIATOR_FIRST: bool = false;
    const INFO_X3DH: &'static [u8] = b"WhisperText";
    const INFO_ROOT: &'static [u8] = b"WhisperRatchet";
    const INFO_MESSAGE: &'static [u8] = b"WhisperMessageKeys";
    const FIELDS: wire::Fields = wire::Fields {
        message_dh: 1,
        message_n: 2,
        message_pn: 3,
        message_ciphertext: 4,
        prekey_registration: Some(5),
        prekey_id: 1,
        signed_prekey_id: 6,
        prekey_identity: 3,
        prekey_base: 2,
        prekey_message: 4,
    };

    /// The X25519 public key, as every OMEMO 0.3 client publishes it.
    fn identity_key(identity: &KeyPair) -> Key {
        identity.public
    }

    /// The key itself: OMEMO 0.3 identities are X25519 keys.
    fn agreement_key(identity: &Key) -> Result<Key, Error> {
        Ok(*identity)
    }

    /// libsignal's XEdDSA ([`xeddsa::sign`]).
    fn sign(secret: &Key, message: &[u8], random: &[u8; 64]) -> Signature {
        xeddsa::sign(secret, message, random)
    }

    /// libsignal's XEdDSA ([`xeddsa::verify`]).
    fn verify(identity: &Key, message: &[u8], signature: &Signature) -> Result<(), Error> {
        xeddsa::verify(identity, message, signature)
    }
}

/// OMEMO 2, `urn:xmpp:omemo:2` (XEP-0384 0.8 and later), as picomemo's
/// `OMEMO2` build speaks it: no version byte, no key prefix, its own KDF
/// infos and protobuf numbering, a 16-byte MAC carried in an
/// `OMEMOAuthenticatedMessage`, identities published as Ed25519 keys and
/// signed pre-keys signed with EdDSA over their raw 32 bytes. One
/// departure from picomemo, for XEP-0384, python-twomemo and libomemo-c:
/// the MAC binds the initiator's identity key first in both directions
/// ([`Profile::AD_INITIATOR_FIRST`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct V2;

impl Profile for V2 {
    const ID: u32 = 2;
    const VERSION: Option<u8> = None;
    const KEY_PREFIX: Option<u8> = None;
    const MAC_LEN: usize = 16;
    const AUTHENTICATED: bool = true;
    const AD_INITIATOR_FIRST: bool = true;
    const INFO_X3DH: &'static [u8] = b"OMEMO X3DH";
    const INFO_ROOT: &'static [u8] = b"OMEMO Root Chain";
    const INFO_MESSAGE: &'static [u8] = b"OMEMO Message Key Material";
    const FIELDS: wire::Fields = wire::Fields {
        message_dh: 3,
        message_n: 1,
        message_pn: 2,
        message_ciphertext: 4,
        prekey_registration: None,
        prekey_id: 1,
        signed_prekey_id: 2,
        prekey_identity: 3,
        prekey_base: 4,
        prekey_message: 5,
    };

    /// The Ed25519 form of the one identity, its sign bit clear
    /// ([`xeddsa::ed25519_identity`]).
    fn identity_key(identity: &KeyPair) -> Key {
        xeddsa::ed25519_identity(&identity.secret)
    }

    /// The u of the Ed25519 point over the birational map, its sign bit
    /// dropped, as picomemo and XEP-0384 convert.
    fn agreement_key(identity: &Key) -> Result<Key, Error> {
        xeddsa::ed25519_to_montgomery(identity)
    }

    /// XEdDSA as Signal specifies it, a plain Ed25519 signature under the
    /// identity's Ed25519 form ([`xeddsa::sign_ed25519`]).
    fn sign(secret: &Key, message: &[u8], random: &[u8; 64]) -> Signature {
        xeddsa::sign_ed25519(secret, message, random)
    }

    /// Ed25519 verification ([`xeddsa::verify_ed25519`]), and failing that
    /// libsignal's XEdDSA under the identity's X25519 form, the sign bit
    /// read from the signature ([`xeddsa::verify`]), as libomemo-c and
    /// libomemo.js check OMEMO 2 signatures: clients built on them sign
    /// with the identity's point as it comes, either sign, while publishing
    /// it with the sign bit clear, so their signed pre-keys verify only
    /// that way. It weakens nothing a signature stands for: only the
    /// identity's secret signs under either point, and the pin, the
    /// fingerprint and X3DH all read the X25519 form, which has no sign. A
    /// key that is no point stays [`Error::Encoding`].
    fn verify(identity: &Key, message: &[u8], signature: &Signature) -> Result<(), Error> {
        match xeddsa::verify_ed25519(identity, message, signature) {
            Err(Error::Crypto) => {
                let u = xeddsa::ed25519_to_montgomery(identity)?;
                xeddsa::verify(&u, message, signature).or(Err(Error::Crypto))
            }
            done => done,
        }
    }
}

/// Room for `additional` more items in `items`, in a new buffer when the
/// one there is too small, the old one wiped before it is freed: a `Vec`
/// left to grow on its own frees its old buffers as they were, secrets and
/// all (protobuf's `Writer` does the same for its bytes).
pub(crate) fn reserve_wiped<T: Zeroize>(items: &mut Vec<T>, additional: usize) {
    if items.capacity() - items.len() >= additional {
        return;
    }
    let wanted = (items.len() + additional).max(items.capacity() * 2).max(4);
    let mut bigger = Vec::with_capacity(wanted);
    bigger.extend(items.drain(..));
    // Empty now, so zeroize wipes its whole capacity.
    std::mem::replace(items, bigger).zeroize();
}

/// The items of `fields` numbered `number`, each read by `read`, into a
/// vector sized for them at once, so that no secret is left behind in a
/// buffer it outgrew.
pub(crate) fn read_repeated<'a, T>(
    fields: &[(u32, protobuf::Value<'a>)],
    number: u32,
    read: impl Fn(&protobuf::Value<'a>) -> Result<T, Error>,
) -> Result<Vec<T>, Error> {
    let mut items = Vec::with_capacity(fields.iter().filter(|(n, _)| *n == number).count());
    for (_, value) in fields.iter().filter(|(n, _)| *n == number) {
        items.push(read(value)?);
    }
    Ok(items)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn random() -> [u8; 64] {
        let mut z = [0; 64];
        tacky_crypto::random::fill(&mut z).unwrap();
        z
    }

    /// What libomemo-c's clients publish under OMEMO 2 verifies: a
    /// libsignal signature (the point's sign in the signature's top bit)
    /// under the published key, and an Ed25519 one under the key with its
    /// sign bit set, for identities of either sign; what is signed over
    /// other bytes, or under another identity, still does not.
    #[test]
    fn omemo_2_verifies_signatures_as_libomemo_c_does() {
        let mut seen = [false; 2];
        while seen != [true; 2] {
            let pair = KeyPair::generate().unwrap();
            let other = KeyPair::generate().unwrap();
            let public = xeddsa::ed25519_identity(&pair.secret);
            let libsignal = xeddsa::sign(&pair.secret, b"spk", &random());
            assert_eq!(V2::verify(&public, b"spk", &libsignal), Ok(()));
            assert_eq!(V2::verify(&public, b"spj", &libsignal), Err(Error::Crypto));
            assert_eq!(V2::verify(&xeddsa::ed25519_identity(&other.secret), b"spk", &libsignal), Err(Error::Crypto));
            let mut set = public;
            set[31] |= 0x80;
            let ed25519 = V2::sign(&pair.secret, b"spk", &random());
            assert_eq!(xeddsa::verify_ed25519(&set, b"spk", &ed25519), Err(Error::Crypto), "not as Ed25519");
            assert_eq!(V2::verify(&set, b"spk", &ed25519), Ok(()));
            assert_eq!(V2::verify(&set, b"spj", &ed25519), Err(Error::Crypto));
            seen[usize::from(libsignal[63] >> 7)] = true;
        }
        let mut two = [0; 32];
        two[0] = 2;
        assert_eq!(V2::verify(&two, b"spk", &[0; 64]), Err(Error::Encoding), "no point");
    }

    fn hex<const N: usize>(text: &str) -> [u8; N] {
        let bytes: Vec<u8> = (0..text.len()).step_by(2).map(|i| u8::from_str_radix(&text[i..i + 2], 16).unwrap()).collect();
        bytes.try_into().unwrap()
    }

    /// A signed pre-key libomemo-c made (1f0b37f, the revision libtacky's C
    /// OMEMO built on until 2026-10-07): `signal_protocol_key_helper_generate_signed_pre_key`
    /// signs the key under both profiles, and the OMEMO 2 bundle is what
    /// QXmpp 1.18 (Kaidan) publishes, the identity from
    /// `ec_public_key_get_ed`, the key from `ec_public_key_get_mont` and
    /// `session_signed_pre_key_get_signature_omemo` (QXmppOmemoManager_p.cpp).
    /// Its :2 signature is XEdDSA's (`xed25519_sign`), an Ed25519 one under
    /// that key, and verifies; the 0.3 bundle beside it verifies as 0.3, and
    /// not as OMEMO 2 with its 0x05 bytes taken off, which is how a :2
    /// bundle in 0.3's form reads; a bit flipped in either is refused.
    #[test]
    fn libomemo_c_signed_pre_keys_verify_under_their_own_profile_only() {
        let v2_identity: Key = hex("de7bd9d9c50c7c51a94b9e62ddd0c587e9ae3c4887f1a7b1081c3cbfed940a7c");
        let spk: Key = hex("83d3932a1e141fe0cdd348332b85d77240d5df09f48f5b75be7a8e03d39d1b78");
        let v2_signature: Signature = hex("342a007ef1ea0a8b38966f794ec4e56e89d035c1594438d94fc36f152b8c32ce213346cf1b9e170ac616d4bb76ca7b04b7ae1cc2dd14531118a6ec65438a4204");
        let legacy_identity: [u8; 33] = hex("056b587b4f7e6c759822077a17f834d7b51f4d4fadecbbd732be88b105ae49fe25");
        let legacy_signature: Signature = hex("f5762d6b4b9bfac1283720727c24b7b93b3417b3342acdd64eca61969339891f5bdc996be3389cd5db2ad8b012b14f3f49074044a33e46878beaba0e2921630a");
        let u: Key = legacy_identity[1..].try_into().unwrap();
        let encoded = wire::encode_key::<Legacy>(&spk);

        assert_eq!(xeddsa::verify_ed25519(&v2_identity, &spk, &v2_signature), Ok(()), "plain Ed25519");
        assert_eq!(V2::verify(&v2_identity, &spk, &v2_signature), Ok(()));
        assert_eq!(xeddsa::ed25519_to_montgomery(&v2_identity), Ok(u), "one identity");
        assert_eq!(Legacy::verify(&u, &encoded, &legacy_signature), Ok(()));

        // The u read as an Ed25519 key is no point about half the time.
        assert!(V2::verify(&u, &spk, &legacy_signature).is_err(), "0.3's bundle read as OMEMO 2");
        let mut forged = v2_signature;
        forged[10] ^= 1;
        assert_eq!(V2::verify(&v2_identity, &spk, &forged), Err(Error::Crypto));
        let mut forged = legacy_signature;
        forged[10] ^= 1;
        assert_eq!(Legacy::verify(&u, &encoded, &forged), Err(Error::Crypto));
    }

    #[test]
    fn errors_say_what_went_wrong() {
        for (error, word) in [(Error::Random, "random"), (Error::Encoding, "malformed"), (Error::Crypto, "verify"), (Error::State, "past"), (Error::Gap, "ahead"), (Error::Prekey, "pre-key"), (Error::Identity, "identity"), (Error::Stale, "unanswered")] {
            assert!(error.to_string().contains(word), "{error:?}: {error}");
        }
    }
}
