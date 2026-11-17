//! Olm and Megolm, the end-to-end encryption of Matrix, with a C ABI.
//!
//! The cryptography is vodozemac's (matrix-org, Apache-2.0): an Olm
//! account (a device's Ed25519 and Curve25519 identity keys, its one-time
//! and fallback keys), Olm sessions (`m.olm.v1.curve25519-aes-sha2`, the
//! Double Ratchet between two devices), Megolm group sessions outbound and
//! inbound (`m.megolm.v1.aes-sha2`), the SAS of interactive verification
//! (`m.sas.v1`), Ed25519 verification and, since 1.3.0, the encryption of
//! server-side key backup (`m.megolm_backup.v1.curve25519-aes-sha2`, libolm's
//! PkEncryption) with its recovery key ([`recovery_key`]). This crate adds the boundary: the
//! handles C holds, base64 in and out as Matrix carries it, every result
//! into the caller's buffer, every failure a status, the pickles as bytes
//! the caller keeps.
//!
//! Nothing of Matrix above the ratchets is here: which devices a user has,
//! who gets a room key, the to-device envelopes and their checks, trust,
//! rotation and the store are the caller's.
//!
//! The C ABI is [`ffi`] (the `capi` feature, on by default), declared in
//! `include/tacky_olm.h`, where each function's contract is written.
#![deny(unsafe_code)]

#[cfg(feature = "capi")]
#[allow(unsafe_code)]
pub mod ffi;

/// The Matrix configuration of an Olm session: `m.olm.v1.curve25519-aes-sha2`
/// (vodozemac's version 1, MACs truncated to 8 bytes).
pub fn olm_config() -> vodozemac::olm::SessionConfig {
    vodozemac::olm::SessionConfig::version_1()
}

/// The Matrix configuration of a Megolm session: `m.megolm.v1.aes-sha2`.
pub fn megolm_config() -> vodozemac::megolm::SessionConfig {
    vodozemac::megolm::SessionConfig::version_1()
}

/// Lines of `<key_id> <base64>\n` for the one-time or fallback keys an
/// account lists, ordered by key id (the order they were generated in).
pub fn key_lines(keys: &std::collections::HashMap<vodozemac::KeyId, vodozemac::Curve25519PublicKey>) -> String {
    let mut sorted: Vec<_> = keys.iter().collect();
    sorted.sort_by_key(|(id, _)| **id);
    sorted.iter().map(|(id, key)| format!("{} {}\n", id.to_base64(), key.to_base64())).collect()
}

/// Bitcoin's base58 alphabet, which Matrix's recovery key is written in.
const BASE58: &[u8; 58] = b"123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

/// The two bytes a recovery key starts with (the spec's "Recovery key").
pub const RECOVERY_PREFIX: [u8; 2] = [0x8B, 0x01];

/// `bytes` in base58, a leading `1` for each leading zero byte.
pub fn base58_encode(bytes: &[u8]) -> String {
    // Repeated division of the big-endian number by 58, digits least
    // significant first; small inputs only (a recovery key is 35 bytes).
    let mut digits: Vec<u8> = Vec::with_capacity(bytes.len() * 138 / 100 + 1);
    for &byte in bytes {
        let mut carry = u32::from(byte);
        for d in &mut digits {
            carry += u32::from(*d) << 8;
            *d = (carry % 58) as u8;
            carry /= 58;
        }
        while carry > 0 {
            digits.push((carry % 58) as u8);
            carry /= 58;
        }
    }
    let zeros = bytes.iter().take_while(|&&b| b == 0).count();
    let mut out = String::with_capacity(zeros + digits.len());
    out.extend(std::iter::repeat_n('1', zeros));
    // Every digit is below 58.
    out.extend(digits.iter().rev().filter_map(|&d| BASE58.get(usize::from(d)).copied().map(char::from)));
    out
}

/// The bytes of base58 text, `None` for a character outside the alphabet.
pub fn base58_decode(text: &str) -> Option<Vec<u8>> {
    let mut bytes: Vec<u8> = Vec::with_capacity(text.len());
    for c in text.bytes() {
        let mut carry = BASE58.iter().position(|&a| a == c)? as u32;
        for b in &mut bytes {
            carry += u32::from(*b) * 58;
            *b = (carry & 0xFF) as u8;
            carry >>= 8;
        }
        while carry > 0 {
            bytes.push((carry & 0xFF) as u8);
            carry >>= 8;
        }
    }
    let zeros = text.bytes().take_while(|&c| c == b'1').count();
    bytes.extend(std::iter::repeat_n(0, zeros));
    bytes.reverse();
    Some(bytes)
}

/// The recovery key of a backup's 32-byte private key, as the spec writes
/// it for the user: base58 of 0x8B 0x01, the key and the XOR of those 34
/// bytes, in groups of four characters with a space between.
pub fn recovery_key(secret: &[u8; 32]) -> zeroize::Zeroizing<String> {
    let mut raw = zeroize::Zeroizing::new(Vec::with_capacity(35));
    raw.extend_from_slice(&RECOVERY_PREFIX);
    raw.extend_from_slice(secret);
    let parity = raw.iter().fold(0u8, |p, b| p ^ b);
    raw.push(parity);
    let plain = zeroize::Zeroizing::new(base58_encode(&raw));
    let mut out = zeroize::Zeroizing::new(String::with_capacity(plain.len() + plain.len() / 4));
    for (i, c) in plain.chars().enumerate() {
        if i > 0 && i % 4 == 0 {
            out.push(' ');
        }
        out.push(c);
    }
    out
}

/// The private key a recovery key names: whitespace anywhere is ignored;
/// `None` for text that is not base58, not 35 bytes, not the prefix or
/// whose parity byte does not match (a typo).
pub fn recovery_secret(text: &str) -> Option<zeroize::Zeroizing<[u8; 32]>> {
    let compact: zeroize::Zeroizing<String> = zeroize::Zeroizing::new(text.chars().filter(|c| !c.is_whitespace()).collect());
    let raw = zeroize::Zeroizing::new(base58_decode(&compact)?);
    if raw.len() != 35 || raw.get(..2)? != RECOVERY_PREFIX || raw.iter().fold(0u8, |p, b| p ^ b) != 0 {
        return None;
    }
    let mut secret = zeroize::Zeroizing::new([0u8; 32]);
    secret.copy_from_slice(raw.get(2..34)?);
    Some(secret)
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use vodozemac::olm::Account;

    use super::*;

    #[test]
    fn key_lines_are_ordered_by_id() {
        let mut account = Account::new();
        account.generate_one_time_keys(3);
        let keys = account.one_time_keys();
        let lines = key_lines(&keys);
        let ids: Vec<&str> = lines.lines().map(|l| l.split(' ').next().unwrap()).collect();
        assert_eq!(ids, ["AAAAAAAAAAA", "AAAAAAAAAAE", "AAAAAAAAAAI"]);
        assert_eq!(key_lines(&HashMap::new()), "");
    }

    #[test]
    fn base58_round_trips_and_keeps_leading_zeros() {
        // Bitcoin's own examples.
        assert_eq!(base58_encode(b"Hello World!"), "2NEpo7TZRRrLZSi2U");
        assert_eq!(base58_encode(&[0, 0, 0x28, 0x7f, 0xb4, 0xcd]), "11233QC4");
        assert_eq!(base58_encode(&[]), "");
        assert_eq!(base58_decode("2NEpo7TZRRrLZSi2U").unwrap(), b"Hello World!");
        assert_eq!(base58_decode("11233QC4").unwrap(), [0, 0, 0x28, 0x7f, 0xb4, 0xcd]);
        assert_eq!(base58_decode("0OIl"), None);
        for n in 0..40u8 {
            let bytes: Vec<u8> = (0..n).map(|i| i.wrapping_mul(37) ^ n).collect();
            assert_eq!(base58_decode(&base58_encode(&bytes)).unwrap(), bytes);
        }
    }

    #[test]
    fn a_recovery_key_round_trips_and_refuses_a_typo() {
        let secret = [7u8; 32];
        let text = recovery_key(&secret);
        assert!(text.starts_with("Es"), "{}", *text);
        assert!(text.split(' ').all(|g| g.len() <= 4) && text.split(' ').count() == 12, "{}", *text);
        assert_eq!(*recovery_secret(&text).unwrap(), secret);
        assert_eq!(*recovery_secret(&text.replace(' ', "")).unwrap(), secret);
        assert_eq!(*recovery_secret(&format!("  {}\n", text.replace(' ', "\t"))).unwrap(), secret);
        // One character changed: the parity byte (or the prefix) no longer
        // matches.
        let mut typo: Vec<char> = text.chars().collect();
        typo[10] = if typo[10] == 'a' { 'b' } else { 'a' };
        assert!(recovery_secret(&typo.into_iter().collect::<String>()).is_none());
        assert!(recovery_secret("").is_none());
        assert!(recovery_secret("EsTc").is_none());
        assert!(recovery_secret("not base58: 0").is_none());
    }

    #[test]
    fn configs_are_matrix_version_one() {
        assert_eq!(olm_config(), vodozemac::olm::SessionConfig::version_1());
        assert_eq!(megolm_config().version(), 1);
    }
}
