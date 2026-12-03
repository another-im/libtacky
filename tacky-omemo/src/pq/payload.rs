//! PQ-OMEMO2's payload (§5.4, §5.5): a fresh 32-byte message key MK, wrapped
//! for every device by its session; the AES-256 key and the 12-byte IV are
//! KMAC256(MK, binding, 352 bits, "monocles:omemo2:payload:v3"), the payload
//! AES-256-GCM of the SCE envelope with the binding as its associated data,
//! and the key commitment, published once beside it, KMAC256(MK, binding,
//! 512 bits, "monocles:omemo2:key-commitment:v3"). The binding (§5.4.2) is
//! `"OMEMO2" 0x00 sender 0x00 recipient 0x00 u32_be(sid)`.

use tacky_crypto::aes::{gcm_open, gcm_seal};
use tacky_crypto::pq::kmac256;
use zeroize::Zeroizing;

use crate::Error;

/// The payload key derivation's customization string.
pub const PAYLOAD_CUSTOMIZATION: &[u8] = b"monocles:omemo2:payload:v3";
/// The key commitment's customization string.
pub const COMMIT_CUSTOMIZATION: &[u8] = b"monocles:omemo2:key-commitment:v3";
/// MK's length.
pub const KEY_LEN: usize = 32;
/// The commitment's length.
pub const COMMIT_LEN: usize = 64;

/// The context binding (§5.4.2), the KMAC message and the GCM AAD alike:
/// the sender's and the recipient's bare JIDs as given (UTF-8), and the
/// sender's device id.
pub fn binding(sender: &str, recipient: &str, sid: u32) -> Vec<u8> {
    let mut out = Vec::with_capacity(6 + 3 + sender.len() + recipient.len() + 4);
    out.extend_from_slice(b"OMEMO2\0");
    out.extend_from_slice(sender.as_bytes());
    out.push(0);
    out.extend_from_slice(recipient.as_bytes());
    out.push(0);
    out.extend_from_slice(&sid.to_be_bytes());
    out
}

/// The AES-256 key and the IV MK and the binding give.
fn payload_keys(key: &[u8; KEY_LEN], binding: &[u8]) -> Zeroizing<[u8; 44]> {
    let mut derived = Zeroizing::new([0; 44]);
    kmac256(key, binding, PAYLOAD_CUSTOMIZATION, &mut *derived);
    derived
}

/// The key commitment to MK under the binding.
pub fn commitment(key: &[u8; KEY_LEN], binding: &[u8]) -> [u8; COMMIT_LEN] {
    let mut commit = [0; COMMIT_LEN];
    kmac256(key, binding, COMMIT_CUSTOMIZATION, &mut commit);
    commit
}

/// A sealed payload: the `<payload>` (GCM ciphertext and tag), MK to wrap
/// for every device (wiped when dropped), the `<commit>`.
#[derive(Clone, PartialEq, Eq)]
pub struct Sealed {
    /// The GCM ciphertext with its 16-byte tag.
    pub ciphertext: Vec<u8>,
    /// MK.
    pub key: Zeroizing<[u8; KEY_LEN]>,
    /// The key commitment.
    pub commit: [u8; COMMIT_LEN],
}

/// MK stays out of every debug print.
impl std::fmt::Debug for Sealed {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Sealed").field("ciphertext_len", &self.ciphertext.len()).finish_non_exhaustive()
    }
}

/// Seal `plaintext` under a fresh MK for the binding of `sender`,
/// `recipient` and `sid`.
pub fn seal(plaintext: &[u8], sender: &str, recipient: &str, sid: u32) -> Result<Sealed, Error> {
    seal_with(&*super::random::<KEY_LEN>()?, plaintext, sender, recipient, sid)
}

/// [`seal`] under the MK given, for known answers.
pub fn seal_with(key: &[u8; KEY_LEN], plaintext: &[u8], sender: &str, recipient: &str, sid: u32) -> Result<Sealed, Error> {
    let binding = binding(sender, recipient, sid);
    let derived = payload_keys(key, &binding);
    let (aes_key, iv) = derived.split_at(32);
    let ciphertext = gcm_seal(aes_key, iv, &binding, plaintext).or(Err(Error::Encoding))?;
    Ok(Sealed { ciphertext, key: Zeroizing::new(*key), commit: commitment(key, &binding) })
}

/// Open a payload with the MK a session unwrapped, its `<commit>` and the
/// binding the receiver expects (§4.6.1's verified JIDs, the header's sid).
/// [`Error::Encoding`] for an MK or commitment of the wrong length; the
/// commitment is compared first, in constant time, and nothing is decrypted
/// when it differs ([`Error::Crypto`]), nor when the tag does not verify.
pub fn open(key: &[u8], commit: &[u8], ciphertext: &[u8], sender: &str, recipient: &str, sid: u32) -> Result<Zeroizing<Vec<u8>>, Error> {
    let key: &[u8; KEY_LEN] = key.try_into().or(Err(Error::Encoding))?;
    if commit.len() != COMMIT_LEN {
        return Err(Error::Encoding);
    }
    let binding = binding(sender, recipient, sid);
    if !tacky_crypto::ct_eq(&commitment(key, &binding), commit) {
        return Err(Error::Crypto);
    }
    let derived = payload_keys(key, &binding);
    let (aes_key, iv) = derived.split_at(32);
    gcm_open(aes_key, iv, &binding, ciphertext).map(Zeroizing::new).or(Err(Error::Crypto))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn to_hex(bytes: &[u8]) -> String {
        bytes.iter().map(|b| format!("{b:02x}")).collect()
    }

    /// §5.5.2's vectors: MK 0x07×32, alice@example.com to bob@example.com,
    /// sid 42 (a 45-byte binding).
    #[test]
    fn commitment_and_payload_keys_match_the_spec_vectors() {
        let binding = binding("alice@example.com", "bob@example.com", 42);
        assert_eq!(binding.len(), 45);
        assert_eq!(
            to_hex(&commitment(&[7; 32], &binding)),
            "e04e685382db88563a43d2a5d55218bf917b5b57989b377636d88cf7f479bfc531b5a1a87a4eeef2909d8510a27f0b83e9f183361686ad5a3b00194794bde224"
        );
        let derived = payload_keys(&[7; 32], &binding);
        assert_eq!(to_hex(&derived[..32]), "91d133b399016d8ed75e9e585ecdcd7ffb1c95b9b364e188784ccbab610d97e7");
        assert_eq!(to_hex(&derived[32..]), "058b5c01dd3d1eac0e564269");
    }

    #[test]
    fn a_sealed_payload_opens_under_its_binding_only() {
        let sealed = seal(b"<envelope/>", "alice@example.com", "bob@example.com", 42).unwrap();
        assert_eq!(sealed.ciphertext.len(), 11 + 16);
        let open_with = |sender, recipient, sid| open(&*sealed.key, &sealed.commit, &sealed.ciphertext, sender, recipient, sid);
        assert_eq!(*open_with("alice@example.com", "bob@example.com", 42).unwrap(), b"<envelope/>");
        assert_eq!(open_with("alice@example.com", "bob@example.com", 43), Err(Error::Crypto));
        assert_eq!(open_with("mallory@example.com", "bob@example.com", 42), Err(Error::Crypto));
        assert_eq!(open_with("alice@example.com", "room@example.com", 42), Err(Error::Crypto));
        let mut forged = sealed.ciphertext.clone();
        forged[0] ^= 1;
        assert_eq!(open(&*sealed.key, &sealed.commit, &forged, "alice@example.com", "bob@example.com", 42), Err(Error::Crypto), "the tag");
        // Another key whose commitment was not published: refused before
        // any decryption, whatever it would open to.
        let other = [9; 32];
        assert_eq!(open(&other, &sealed.commit, &sealed.ciphertext, "alice@example.com", "bob@example.com", 42), Err(Error::Crypto));
        assert_eq!(open(&sealed.key[..31], &sealed.commit, &sealed.ciphertext, "a", "b", 1), Err(Error::Encoding));
        assert_eq!(open(&*sealed.key, &sealed.commit[..63], &sealed.ciphertext, "a", "b", 1), Err(Error::Encoding));
        assert!(!format!("{sealed:?}").contains(&format!("{:?}", &sealed.key[..4])));
        // The empty envelope of a heartbeat and empty JIDs seal too.
        let empty = seal_with(&[1; 32], b"", "", "", 0).unwrap();
        assert_eq!(*open(&*empty.key, &empty.commit, &empty.ciphertext, "", "", 0).unwrap(), b"");
    }
}
