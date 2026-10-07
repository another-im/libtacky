//! The payload of an OMEMO 0.3 message: AES-128-GCM under a fresh key,
//! the key and the tag together being what each device's session wraps
//! (XEP-0384 0.3 §4.6: the 16-byte tag appended to the 16-byte key, since
//! 2018; before that the key alone, with the tag on the ciphertext, which
//! [`open`] still takes).
//!
//! OMEMO 2's payload (HKDF, AES-256-CBC, HMAC) is a second pair of functions
//! when that profile comes.

use tacky_crypto::aes::{gcm_open, gcm_seal};
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use crate::Error;

/// A sealed payload: what goes in `<payload>`, the IV, and the 32 bytes of
/// key material to wrap for every device. The key material is wiped when
/// it is dropped.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct Sealed {
    /// The 12-byte IV, in the `<iv>` element.
    pub iv: [u8; 12],
    /// The ciphertext without its tag, in `<payload>`.
    pub ciphertext: Vec<u8>,
    /// The AES-128 key followed by the 16-byte tag.
    pub key_material: [u8; 32],
}

/// The key material stays out of every debug print: the IV and the
/// lengths are shown.
impl std::fmt::Debug for Sealed {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Sealed")
            .field("iv", &self.iv)
            .field("ciphertext_len", &self.ciphertext.len())
            .field("key_material_len", &self.key_material.len())
            .finish()
    }
}

/// Seal `plaintext` under a fresh key and IV from the operating system.
pub fn seal(plaintext: &[u8]) -> Result<Sealed, Error> {
    let mut key = zeroize::Zeroizing::new([0; 16]);
    let mut iv = [0; 12];
    tacky_crypto::random::fill(&mut *key).or(Err(Error::Random))?;
    tacky_crypto::random::fill(&mut iv).or(Err(Error::Random))?;
    // GCM refuses only a plaintext past 64 GiB, which no stanza carries.
    let mut ciphertext = gcm_seal(&*key, &iv, &[], plaintext).or(Err(Error::Encoding))?;
    let tag = ciphertext.split_off(ciphertext.len() - 16);
    let mut key_material = [0; 32];
    key_material[..16].copy_from_slice(&*key);
    key_material[16..].copy_from_slice(&tag);
    Ok(Sealed { iv, ciphertext, key_material })
}

/// Open a payload with the `key_material` a session unwrapped: 32 bytes
/// (key and tag) as sealed today, or 16 (the key alone) from an older
/// client, whose tag is then the last 16 bytes of `ciphertext`; the IV is
/// 12 bytes, or 16 from an older client. Any other lengths are
/// [`Error::Encoding`], a tag that does not verify [`Error::Crypto`].
///
/// The plaintext, a message body, comes back in a wiping wrapper, as
/// tacky-crypto's own ABI hands out the same result: until the audit of
/// 2026-10-08 (N1) it was a plain `Vec` and every opened body was freed
/// unwiped.
pub fn open(key_material: &[u8], iv: &[u8], ciphertext: &[u8]) -> Result<Zeroizing<Vec<u8>>, Error> {
    // Both forms come down to what gcm_open takes: the key, and the
    // ciphertext with the tag behind it.
    let (key, sealed) = match key_material.len() {
        32 => (&key_material[..16], [ciphertext, &key_material[16..]].concat()),
        16 if ciphertext.len() >= 16 => (key_material, ciphertext.to_vec()),
        _ => return Err(Error::Encoding),
    };
    // Checked here, since gcm_open's refusal of a nonce length would
    // otherwise be taken for a forgery below.
    if !matches!(iv.len(), 12 | 16) {
        return Err(Error::Encoding);
    }
    gcm_open(key, iv, &[], &sealed).map(Zeroizing::new).or(Err(Error::Crypto))
}

#[cfg(test)]
mod tests {
    use super::*;

    const TEXT: &[u8] = b"Mass in B minor, BWV 232";

    /// Audit of 2026-10-08, N1: the opened body is in a wiping wrapper
    /// (a plain `Vec` here does not compile).
    #[test]
    fn the_plaintext_comes_back_in_a_wiping_wrapper() {
        let sealed = seal(TEXT).unwrap();
        let plain: Zeroizing<Vec<u8>> = open(&sealed.key_material, &sealed.iv, &sealed.ciphertext).unwrap();
        assert_eq!(plain.as_slice(), TEXT);
    }

    #[test]
    fn round_trip() {
        let sealed = seal(TEXT).unwrap();
        assert_eq!(sealed.ciphertext.len(), TEXT.len());
        assert_eq!(open(&sealed.key_material, &sealed.iv, &sealed.ciphertext).unwrap().as_slice(), TEXT);
        assert_eq!(open(&sealed.key_material, &sealed.iv, &[]), Err(Error::Crypto));
    }

    /// Before 2018 the tag stayed on the ciphertext and the key alone was
    /// wrapped.
    #[test]
    fn key_alone() {
        let sealed = seal(TEXT).unwrap();
        let ciphertext = [&sealed.ciphertext[..], &sealed.key_material[16..]].concat();
        assert_eq!(open(&sealed.key_material[..16], &sealed.iv, &ciphertext).unwrap().as_slice(), TEXT);
    }

    /// And the IV was 16 bytes, which GCM hashes to its counter.
    #[test]
    fn long_iv() {
        let key = [7; 16];
        let iv = [9; 16];
        let sealed = gcm_seal(&key, &iv, &[], TEXT).unwrap();
        assert_eq!(open(&key, &iv, &sealed).unwrap().as_slice(), TEXT);
        let (ciphertext, tag) = sealed.split_at(TEXT.len());
        assert_eq!(open(&[&key[..], tag].concat(), &iv, ciphertext).unwrap().as_slice(), TEXT);
    }

    #[test]
    fn wrong_lengths() {
        let sealed = seal(TEXT).unwrap();
        let (material, iv, ciphertext) = (&sealed.key_material, &sealed.iv, &sealed.ciphertext[..]);
        for length in [15, 17, 33] {
            assert_eq!(open(&[0; 33][..length], iv, ciphertext), Err(Error::Encoding));
        }
        for length in [11, 13] {
            assert_eq!(open(material, &[0; 13][..length], ciphertext), Err(Error::Encoding));
        }
        assert_eq!(open(&material[..16], iv, &[0; 15]), Err(Error::Encoding));
    }

    #[test]
    fn tampering() {
        let sealed = seal(TEXT).unwrap();
        let mut material = sealed.key_material;
        material[31] ^= 1;
        assert_eq!(open(&material, &sealed.iv, &sealed.ciphertext), Err(Error::Crypto));
        let mut ciphertext = sealed.ciphertext.clone();
        ciphertext[0] ^= 1;
        assert_eq!(open(&sealed.key_material, &sealed.iv, &ciphertext), Err(Error::Crypto));
    }

    #[test]
    fn sealed_is_zeroize_on_drop() {
        fn wiped_on_drop<T: ZeroizeOnDrop>(_: &T) {}
        wiped_on_drop(&seal(TEXT).unwrap());
    }

    #[test]
    fn fresh_every_time() {
        let (one, two) = (seal(TEXT).unwrap(), seal(TEXT).unwrap());
        assert_ne!(one.key_material[..16], two.key_material[..16]);
        assert_ne!(one.iv, two.iv);
        assert_ne!(one.ciphertext, two.ciphertext);
    }
}
