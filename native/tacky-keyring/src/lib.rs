//! The client's keyring: a store's data-encryption key, wrapped once per way
//! of unlocking it, in a JSON file beside the database -- and the primitives
//! that file and the sealed backup are made of.
//!
//! This is `tacky-storage/src/keyring.rs` on its own (LOCALSTORE.md §3,
//! 2026-09-29): the storage crate is gone, Tcl owns SQLite through the
//! `sqlite3` package, and what Rust keeps is the one piece that has to be
//! the same on every host and must not be re-implemented in Tcl -- Argon2id
//! at a memory-hard cost, XChaCha20-Poly1305, an atomic save. The file
//! format is unchanged: a `<store>.keys` written before the split unlocks
//! after it, and the other way round.
//!
//! [`keyring`] holds the file ([`Keyring`], [`Dek`], [`Secret`], the slot
//! names, the Argon2id parameters); the four functions at the crate root
//! ([`argon2id`], [`seal`], [`open`], [`random`]) are the same primitives
//! for a caller that writes another file in the same shape (the sealed
//! XEP-0227 backup). Pure Rust, no unsafe code, so a wasm build takes it.
//!
//! # Features
//!
//! - `fast-kdf`: the short test suite's Argon2id parameters (8 MiB, one
//!   pass). Refused by a release build; see [`keyring::ARGON2`].

#![forbid(unsafe_code)]
#![warn(missing_docs)]

pub mod error;
pub mod keyring;

pub use error::{KeyringError, Result};
pub use keyring::{
    ARGON2, ARGON2_FULL, Argon2Params, DEFAULT_AUTOLOCK_WITH_PIN, Dek, Keyring, SLOT_DEVICE,
    SLOT_PASSPHRASE, SLOT_PIN, Secret,
};

/// `Vec<u8>` as a base64 string, for serde.
///
/// JSON has no byte type; serde's default for `Vec<u8>` is an array of
/// integers, which is ten times the size and painful for every host. Standard
/// alphabet with padding, so `binary decode base64` in Tcl and `atob` in a
/// browser both take it unchanged.
pub mod b64 {
    use base64::Engine as _;
    use base64::engine::general_purpose::STANDARD;
    use serde::{Deserialize, Deserializer, Serialize, Serializer};

    /// Encode as base64.
    pub fn serialize<S: Serializer>(v: &[u8], s: S) -> core::result::Result<S::Ok, S::Error> {
        STANDARD.encode(v).serialize(s)
    }

    /// Decode from base64.
    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> core::result::Result<Vec<u8>, D::Error> {
        let s = String::deserialize(d)?;
        STANDARD.decode(s).map_err(serde::de::Error::custom)
    }
}

/// The nonce XChaCha20-Poly1305 takes: 24 bytes, long enough to draw at
/// random for every [`seal`] without a counter to keep.
pub const NONCE_LEN: usize = keyring::NONCE_LEN;

/// Argon2id over `secret` and `salt` to a 32-byte key, with `m_kib` KiB of
/// memory, `t` passes and `p` lanes. Exactly what a slot's KEK is derived
/// with (`Kdf::Argon2id` in the file), so a caller can re-derive a slot's
/// key from the parameters the file records.
///
/// # Errors
///
/// [`KeyringError::Arg`] for parameters outside what this build derives
/// with -- above [`Argon2Params::MAX_M_KIB`], [`Argon2Params::MAX_T`] or
/// [`Argon2Params::MAX_P`], or below what argon2 itself accepts (`t >= 1`,
/// `p >= 1`, 8 KiB per lane) -- and for a salt argon2 refuses (shorter than
/// 8 bytes). Never a key of zeros: a parameter set that derives nothing is
/// an error, not a default (review 2026-09-25, M1).
pub fn argon2id(secret: &[u8], salt: &[u8], m_kib: u32, t: u32, p: u32) -> Result<[u8; 32]> {
    let params = Argon2Params { m_kib, t, p }.checked().map_err(KeyringError::Arg)?;
    Ok(*keyring::argon2id(secret, salt, params)?)
}

/// Seal `plain` under `key` with XChaCha20-Poly1305 and this `nonce`,
/// binding `aad`: the ciphertext with the 16-byte tag appended. The one
/// wrap the keyring does (a slot seals the DEK with the slot name as
/// `aad`), exported so the sealed backup seals with the same function.
pub fn seal(key: &[u8; 32], nonce: &[u8; NONCE_LEN], aad: &[u8], plain: &[u8]) -> Vec<u8> {
    keyring::seal_with_nonce(key, nonce, aad, plain)
}

/// The inverse of [`seal`].
///
/// # Errors
///
/// [`KeyringError::Tampered`] when the bytes do not authenticate: the
/// ciphertext, the nonce, the associated data or the key differ from what
/// sealed them. Which of the four it was is not said, and cannot be.
pub fn open(key: &[u8; 32], nonce: &[u8; NONCE_LEN], aad: &[u8], sealed: &[u8]) -> Result<Vec<u8>> {
    keyring::open_sealed(key, aad, nonce, sealed)
        .map(|z| z.to_vec())
        .map_err(|_| KeyringError::Tampered)
}

/// `n` bytes from the operating system's generator: a DEK, a salt, a nonce.
pub fn random(n: usize) -> Vec<u8> {
    keyring::fresh_bytes(n)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn seal_and_open_round_trip_and_every_input_is_bound() {
        let key: [u8; 32] = random(32).try_into().unwrap();
        let nonce: [u8; NONCE_LEN] = random(NONCE_LEN).try_into().unwrap();
        let sealed = seal(&key, &nonce, b"label", b"the plaintext");
        assert_eq!(sealed.len(), b"the plaintext".len() + 16, "ciphertext plus the tag");
        assert_eq!(open(&key, &nonce, b"label", &sealed).unwrap(), b"the plaintext");

        // A changed byte anywhere is refused, and refused the same way.
        let mut flipped = sealed.clone();
        flipped[3] ^= 1;
        assert_eq!(open(&key, &nonce, b"label", &flipped), Err(KeyringError::Tampered));
        let mut tag = sealed.clone();
        *tag.last_mut().unwrap() ^= 1;
        assert_eq!(open(&key, &nonce, b"label", &tag), Err(KeyringError::Tampered));
        assert_eq!(open(&key, &nonce, b"other", &sealed), Err(KeyringError::Tampered));
        let mut other_nonce = nonce;
        other_nonce[0] ^= 1;
        assert_eq!(open(&key, &other_nonce, b"label", &sealed), Err(KeyringError::Tampered));
        let mut other_key = key;
        other_key[31] ^= 1;
        assert_eq!(open(&other_key, &nonce, b"label", &sealed), Err(KeyringError::Tampered));
        assert!(open(&key, &nonce, b"label", &sealed[..15]).is_err(), "shorter than a tag");
        // An empty message is a valid message: sixteen bytes of tag.
        let empty = seal(&key, &nonce, b"", b"");
        assert_eq!(empty.len(), 16);
        assert_eq!(open(&key, &nonce, b"", &empty).unwrap(), b"");
    }

    /// The Argon2id reference implementation's own vector
    /// (phc-winner-argon2 `src/test.c`, version 0x13): `password` and
    /// `somesalt` at m=256 KiB, t=2, p=1. Small enough to run in a debug
    /// build every time, and it pins the algorithm, the version and the
    /// parameter order, so a slot written here derives the same KEK
    /// anywhere.
    #[test]
    fn argon2id_matches_the_reference_vector() {
        let key = argon2id(b"password", b"somesalt", 256, 2, 1).unwrap();
        let hex: String = key.iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(hex, "9dfeb910e80bad0311fee20f9c0e2b12c17987b4cac90c2ef54d5b3021c68bfe");
        // Deterministic, and every parameter changes the answer.
        assert_eq!(argon2id(b"password", b"somesalt", 256, 2, 1).unwrap(), key);
        assert_ne!(argon2id(b"password", b"somesalt", 256, 3, 1).unwrap(), key);
        assert_ne!(argon2id(b"password", b"somesalt", 512, 2, 1).unwrap(), key);
        assert_ne!(argon2id(b"password", b"somesalt", 256, 2, 2).unwrap(), key);
        assert_ne!(argon2id(b"passwore", b"somesalt", 256, 2, 1).unwrap(), key);
        assert_ne!(argon2id(b"password", b"somesalu", 256, 2, 1).unwrap(), key);
    }

    #[test]
    fn argon2id_refuses_what_the_file_bounds_refuse() {
        for (m, t, p) in [(0, 1, 1), (256, 0, 1), (256, 1, 0), (8, 1, 2), (Argon2Params::MAX_M_KIB + 1, 1, 1), (256, 33, 1)] {
            assert!(matches!(argon2id(b"x", b"somesalt", m, t, p), Err(KeyringError::Arg(_))), "m={m} t={t} p={p}");
        }
        // argon2's own floor on the salt.
        assert!(matches!(argon2id(b"x", b"short", 256, 1, 1), Err(KeyringError::Arg(_))));
    }

    #[test]
    fn random_bytes_are_the_asked_length_and_not_the_same_twice() {
        assert_eq!(random(0).len(), 0);
        let a = random(32);
        let b = random(32);
        assert_eq!(a.len(), 32);
        assert_ne!(a, b);
        assert_ne!(a, vec![0u8; 32]);
    }

    #[test]
    fn b64_is_standard_with_padding() {
        #[derive(serde::Serialize, serde::Deserialize, PartialEq, Debug)]
        struct S {
            #[serde(with = "crate::b64")]
            v: Vec<u8>,
        }
        let s = S { v: vec![0xfb, 0xff, 0xbf, 1] };
        let json = serde_json::to_string(&s).unwrap();
        assert_eq!(json, r#"{"v":"+/+/AQ=="}"#);
        assert_eq!(serde_json::from_str::<S>(&json).unwrap(), s);
        assert!(serde_json::from_str::<S>(r#"{"v":"-_-_AQ"}"#).is_err(), "the URL alphabet is not accepted");
        // The positional form decodes through the same function.
        assert_eq!(serde_json::from_str::<S>(r#"["+/+/AQ=="]"#).unwrap(), s);
        assert!(serde_json::from_str::<S>(r#"["-_-_AQ"]"#).is_err());
        assert!(serde_json::from_str::<S>("[]").is_err(), "a missing field");
    }

    #[test]
    fn errors_read_as_what_went_wrong() {
        assert_eq!(KeyringError::WrongSecret.to_string(), "storage key is incorrect");
        assert_eq!(KeyringError::Tampered.to_string(), "the sealed data does not authenticate");
        assert_eq!(KeyringError::Io("cannot read x: gone".into()).to_string(), "cannot read x: gone");
        assert_eq!(KeyringError::Format("x is not a keyring".into()).to_string(), "x is not a keyring");
        assert_eq!(KeyringError::Arg("no pin slot".into()).to_string(), "no pin slot");
    }
}
