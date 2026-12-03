//! PQ-OMEMO2, the third profile (feature `pq`): monocles' post-quantum
//! OMEMO (`urn:monocles:omemo-pq:1`, proto-XEP OMEMO-PQXDH 0.0.15).
//!
//! It is not a [`crate::Profile`] of the one ratchet, as OMEMO 0.3 and OMEMO 2
//! are: its session is libsignal's protocol version 4 byte for byte -- PQXDH
//! with ML-KEM-1024, the Sparse Post-Quantum Ratchet (Signal's `spqr` crate)
//! mixed into every message key, libsignal's framing, MAC, archived states and
//! limits -- so it has a session type of its own, `session::PqSession`, over
//! the same [`crate::store::Store`]. Beside it, what the proto-XEP adds to
//! libsignal: the hybrid identity (an ML-DSA-87 key next to the classical
//! one) and its transcripts ([`transcript`]: the bundle transcript v4 with its
//! KEM binding, the handshake transcript of `<pq-auth>`, the hybrid
//! fingerprint), and the payload ([`payload`]: KMAC256 into AES-256-GCM, with
//! a key commitment).
//!
//! One identity serves every profile: the store's X25519 identity is this
//! profile's classical identity key too, published as its 32 bytes in `<ik>`
//! and bound into transcripts and MACs as libsignal serialises it, `0x05 ‖
//! key` ([`serialize_key`]).
//!
//! What it adds to the store lives in `keys`: the ML-DSA-87 identity, the
//! KEM signed pre-key (with the ones it replaced, kept for a grace period),
//! the one-time KEM pre-keys and the tracker of last-resort key exchanges.

pub mod keys;
pub mod payload;
pub mod session;
pub mod wire;
pub mod transcript;

use crate::{Error, Key};

/// The profile's number in a session's bytes and in the C ABI
/// (`TACKY_OMEMO_PROFILE_PQ`), after OMEMO 0.3's 1 and OMEMO 2's 2.
pub const ID: u32 = 3;

/// The FIPS 204 context of every ML-DSA-87 signature of the profile
/// (bundles and handshakes alike; their transcripts' labels separate them).
pub const PQ_CONTEXT: &[u8] = b"monocles:omemo2:pqid:v1";

/// The tag in front of an ML-KEM-1024 public key or ciphertext as libsignal
/// serialises them (`KeyType::MLKEM1024`); 0x08 is Round-3 Kyber-1024, which
/// the profile refuses (§5.1.1).
pub const KEM_TAG: u8 = 0x0A;

/// A KEM public key on the wire: the tag and the 1568-byte key.
pub const KEM_KEY_LEN: usize = 1 + tacky_crypto::pq::ml_kem_1024::PUBLIC_KEY_LEN;

/// A KEM ciphertext in a pre-key message: the tag and the 1568 bytes.
pub const KEM_CIPHERTEXT_LEN: usize = 1 + tacky_crypto::pq::ml_kem_1024::CIPHERTEXT_LEN;

/// An ML-DSA-87 public key's length (`<pq-ik>`).
pub const PQ_IDENTITY_LEN: usize = tacky_crypto::pq::ml_dsa_87::PUBLIC_KEY_LEN;

/// An ML-DSA-87 signature's length (`<pq-sig>`).
pub const PQ_SIGNATURE_LEN: usize = tacky_crypto::pq::ml_dsa_87::SIGNATURE_LEN;

/// A Curve25519 public key as libsignal serialises it: the DJB type byte
/// 0x05 and the 32 bytes.
pub fn serialize_key(key: &Key) -> [u8; 33] {
    let mut out = [0x05; 33];
    out[1..].copy_from_slice(key);
    out
}

/// The 32 bytes of a key libsignal serialised: [`Error::Encoding`] unless it
/// is 33 bytes beginning 0x05.
pub fn deserialize_key(bytes: &[u8]) -> Result<Key, Error> {
    match bytes.split_first() {
        Some((0x05, key)) => key.try_into().or(Err(Error::Encoding)),
        _ => Err(Error::Encoding),
    }
}

/// A KEM public key as the wire has it, checked: [`Error::Encoding`] unless
/// it is [`KEM_KEY_LEN`] bytes with the ML-KEM-1024 tag.
pub fn check_kem_key(bytes: &[u8]) -> Result<(), Error> {
    match bytes.first() {
        Some(&KEM_TAG) if bytes.len() == KEM_KEY_LEN => Ok(()),
        _ => Err(Error::Encoding),
    }
}

/// The operating system's randomness as the `rand_core` generator spqr
/// takes. A failure to read it panics inside spqr's call, which the C ABI
/// catches; [`crate::Error::Random`] is what it means.
#[derive(Debug, Default, Clone, Copy)]
pub(crate) struct OsRng;

impl rand_core::RngCore for OsRng {
    fn next_u32(&mut self) -> u32 {
        let mut bytes = [0; 4];
        self.fill_bytes(&mut bytes);
        u32::from_le_bytes(bytes)
    }

    fn next_u64(&mut self) -> u64 {
        let mut bytes = [0; 8];
        self.fill_bytes(&mut bytes);
        u64::from_le_bytes(bytes)
    }

    fn fill_bytes(&mut self, dest: &mut [u8]) {
        tacky_crypto::random::fill(dest).expect("the operating system's randomness");
    }
}

impl rand_core::CryptoRng for OsRng {}

/// Fresh random bytes, wiped when dropped.
pub(crate) fn random<const N: usize>() -> Result<zeroize::Zeroizing<[u8; N]>, Error> {
    let mut bytes = zeroize::Zeroizing::new([0; N]);
    tacky_crypto::random::fill(&mut *bytes).or(Err(Error::Random))?;
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use rand_core::RngCore;

    use super::*;

    #[test]
    fn keys_serialise_as_libsignal_does() {
        let key = [7; 32];
        let serialized = serialize_key(&key);
        assert_eq!(serialized[0], 0x05);
        assert_eq!(deserialize_key(&serialized), Ok(key));
        assert_eq!(deserialize_key(&key), Err(Error::Encoding), "no type byte");
        assert_eq!(deserialize_key(&serialized[..32]), Err(Error::Encoding));
        let mut other = serialized;
        other[0] = 0x06;
        assert_eq!(deserialize_key(&other), Err(Error::Encoding));
        assert_eq!(deserialize_key(&[]), Err(Error::Encoding));
    }

    #[test]
    fn a_kem_key_is_tagged_ml_kem_1024() {
        let mut key = vec![0; KEM_KEY_LEN];
        assert_eq!(check_kem_key(&key), Err(Error::Encoding));
        key[0] = 0x08;
        assert_eq!(check_kem_key(&key), Err(Error::Encoding), "Round-3 Kyber");
        key[0] = KEM_TAG;
        assert_eq!(check_kem_key(&key), Ok(()));
        assert_eq!(check_kem_key(&key[..KEM_KEY_LEN - 1]), Err(Error::Encoding));
        assert_eq!(check_kem_key(&[]), Err(Error::Encoding));
    }

    #[test]
    fn the_generator_is_random() {
        let mut rng = OsRng;
        assert_ne!(rng.next_u64(), rng.next_u64());
        assert_ne!(rng.next_u32(), rng.next_u32());
        assert_ne!(*random::<16>().unwrap(), *random::<16>().unwrap());
    }
}
