//! The payload of an OMEMO 0.3 message: AES-128-GCM under a fresh key,
//! the key and the tag together being what each device's session wraps
//! (XEP-0384 0.3 §4.6: the 16-byte tag appended to the 16-byte key, since
//! 2018; before that the key alone, with the tag on the ciphertext, which
//! [`open`] still takes).
//!
//! OMEMO 2's payload is [`seal_v2`] and [`open_v2`] (XEP-0384 0.8 §4.4,
//! picomemo's `OMEMO2` `omemoEncryptMessage`): a fresh 32-byte key through
//! HKDF-SHA-256 (32 zero bytes of salt, info "OMEMO Payload") into an
//! AES-256 key, an HMAC-SHA-256 key and a 16-byte IV; AES-256-CBC with
//! PKCS #7 over the plaintext; the HMAC over the ciphertext cut to 16
//! bytes. The key and that MAC, 48 bytes, are what each device's session
//! wraps; the IV is derived, so OMEMO 2 has no `<iv>` element.

use tacky_crypto::aes::{self, Mode, gcm_open, gcm_seal};
use tacky_crypto::hash::{self, Hash};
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

/// An OMEMO 2 payload, sealed: what goes in `<payload>` and the 48 bytes
/// of key material to wrap for every device. The key material is wiped
/// when it is dropped.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct SealedV2 {
    /// The AES-256-CBC ciphertext, in `<payload>`.
    pub ciphertext: Vec<u8>,
    /// The 32-byte key followed by the 16-byte truncated HMAC.
    pub key_material: [u8; 48],
}

/// The key material stays out of every debug print: the lengths are shown.
impl std::fmt::Debug for SealedV2 {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SealedV2").field("ciphertext_len", &self.ciphertext.len()).field("key_material_len", &self.key_material.len()).finish()
    }
}

/// The HKDF's 80 bytes for an OMEMO 2 payload key: AES key, HMAC key, IV.
fn payload_keys(key: &[u8]) -> Zeroizing<[u8; 80]> {
    let mut out = Zeroizing::new([0; 80]);
    // HKDF refuses only an output past 255 blocks, which 80 bytes is not.
    hash::hkdf_sha256(&[0; 32], key, b"OMEMO Payload", &mut *out).expect("80 bytes of HKDF-SHA-256");
    out
}

/// The 16 bytes of HMAC an OMEMO 2 payload's key material carries.
fn payload_mac(keys: &[u8; 80], ciphertext: &[u8]) -> Zeroizing<Vec<u8>> {
    let mut mac = Zeroizing::new(hash::hmac(Hash::Sha256, &keys[32..64], ciphertext));
    mac.truncate(16);
    mac
}

/// The IV at the end of the payload keys.
fn payload_iv(keys: &[u8; 80]) -> [u8; 16] {
    keys[64..].try_into().expect("16 bytes")
}

/// Seal `plaintext` (OMEMO 2's SCE envelope) under a fresh key from the
/// operating system.
pub fn seal_v2(plaintext: &[u8]) -> Result<SealedV2, Error> {
    let mut key = Zeroizing::new([0; 32]);
    tacky_crypto::random::fill(&mut *key).or(Err(Error::Random))?;
    Ok(seal_v2_with(&key, plaintext))
}

/// [`seal_v2`] under the key given: its body, and what the known answers
/// drive.
fn seal_v2_with(key: &[u8; 32], plaintext: &[u8]) -> SealedV2 {
    let keys = payload_keys(key);
    // CBC with padding refuses nothing of a 32-byte key and a whole IV.
    let ciphertext = aes::encrypt(Mode::CbcPkcs7, &keys[..32], &payload_iv(&keys), plaintext).expect("AES-256-CBC");
    let mut key_material = [0; 48];
    key_material[..32].copy_from_slice(key);
    key_material[32..].copy_from_slice(&payload_mac(&keys, &ciphertext));
    SealedV2 { ciphertext, key_material }
}

/// Open an OMEMO 2 payload with the 48 bytes of key material a session
/// unwrapped: the MAC is checked before anything is decrypted. Key material
/// of another length, or a ciphertext that is not whole blocks, is
/// [`Error::Encoding`]; a MAC that does not verify, or padding that is not
/// PKCS #7 under one that does, [`Error::Crypto`]. The plaintext comes back
/// in a wiping wrapper, as [`open`]'s does.
pub fn open_v2(key_material: &[u8], ciphertext: &[u8]) -> Result<Zeroizing<Vec<u8>>, Error> {
    if key_material.len() != 48 || ciphertext.is_empty() || ciphertext.len() % 16 != 0 {
        return Err(Error::Encoding);
    }
    let keys = payload_keys(&key_material[..32]);
    if !tacky_crypto::ct_eq(&payload_mac(&keys, ciphertext), &key_material[32..]) {
        return Err(Error::Crypto);
    }
    aes::decrypt(Mode::CbcPkcs7, &keys[..32], &payload_iv(&keys), ciphertext).map(Zeroizing::new).or(Err(Error::Crypto))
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
    /// The key 00 01 .. 1f over "Kunst der Fuge, BWV 1080", computed apart
    /// with pyca/cryptography from XEP-0384 0.8 §4.4.
    #[test]
    fn omemo_2_payload_matches_a_known_answer() {
        let key: [u8; 32] = std::array::from_fn(|i| i as u8);
        let text = b"Kunst der Fuge, BWV 1080";
        let ciphertext = hex("661227dfc73705d3dc7f35f6676c373c61f25d14f1568f94848195f93af7bd8d");
        let material = hex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f147e9fe7bd9e2255dda8e204a994fa0f");
        let sealed = seal_v2_with(&key, text);
        assert_eq!((&sealed.ciphertext, &sealed.key_material[..]), (&ciphertext, &material[..]));
        assert_eq!(open_v2(&material, &ciphertext).unwrap().as_slice(), text);
    }

    fn hex(text: &str) -> Vec<u8> {
        (0..text.len()).step_by(2).map(|i| u8::from_str_radix(&text[i..i + 2], 16).unwrap()).collect()
    }

    #[test]
    fn omemo_2_payloads_round_trip_and_refuse_what_is_not_theirs() {
        for text in [&b""[..], b"x", &[7; 16], &[9; 100]] {
            let sealed = seal_v2(text).unwrap();
            assert_eq!(sealed.ciphertext.len(), text.len() / 16 * 16 + 16, "PKCS #7 always pads");
            assert_eq!(open_v2(&sealed.key_material, &sealed.ciphertext).unwrap().as_slice(), text);
        }
        let sealed = seal_v2(TEXT).unwrap();
        let (material, ciphertext) = (&sealed.key_material[..], &sealed.ciphertext[..]);
        assert_eq!(open_v2(&material[..32], ciphertext), Err(Error::Encoding), "the key alone");
        assert_eq!(open_v2(&[material, &[0]].concat(), ciphertext), Err(Error::Encoding));
        assert_eq!(open_v2(material, &ciphertext[..ciphertext.len() - 1]), Err(Error::Encoding), "not whole blocks");
        assert_eq!(open_v2(material, &[]), Err(Error::Encoding));
        let mut forged = sealed.key_material;
        forged[40] ^= 1;
        assert_eq!(open_v2(&forged, ciphertext), Err(Error::Crypto), "the MAC");
        forged = sealed.key_material;
        forged[0] ^= 1;
        assert_eq!(open_v2(&forged, ciphertext), Err(Error::Crypto), "the key, which the MAC is under");
        let mut tampered = sealed.ciphertext.clone();
        tampered[0] ^= 1;
        assert_eq!(open_v2(material, &tampered), Err(Error::Crypto));
        // Padding that is not PKCS #7 under a MAC that verifies: only a
        // sender holding the key makes that.
        let keys = payload_keys(&material[..32]);
        let bad = aes::encrypt(Mode::CbcNoPadding, &keys[..32], &payload_iv(&keys), &[0; 16]).unwrap();
        let mut material = sealed.key_material;
        material[32..].copy_from_slice(&payload_mac(&keys, &bad));
        assert_eq!(open_v2(&material, &bad), Err(Error::Crypto));
        // Fresh every time, and the debug print shows no key.
        let (one, two) = (seal_v2(TEXT).unwrap(), seal_v2(TEXT).unwrap());
        assert_ne!(one.key_material, two.key_material);
        let debug = format!("{one:?}");
        assert!(debug.contains("key_material_len: 48") && !debug.contains(&format!("{:?}", &one.key_material[..32])));
        fn wiped_on_drop<T: ZeroizeOnDrop>(_: &T) {}
        wiped_on_drop(&one);
    }
}
