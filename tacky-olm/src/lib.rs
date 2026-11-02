//! Olm and Megolm, the end-to-end encryption of Matrix, with a C ABI.
//!
//! The cryptography is vodozemac's (matrix-org, Apache-2.0): an Olm
//! account (a device's Ed25519 and Curve25519 identity keys, its one-time
//! and fallback keys), Olm sessions (`m.olm.v1.curve25519-aes-sha2`, the
//! Double Ratchet between two devices), Megolm group sessions outbound and
//! inbound (`m.megolm.v1.aes-sha2`), the SAS of interactive verification
//! (`m.sas.v1`) and Ed25519 verification. This crate adds the boundary: the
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
    fn configs_are_matrix_version_one() {
        assert_eq!(olm_config(), vodozemac::olm::SessionConfig::version_1());
        assert_eq!(megolm_config().version(), 1);
    }
}
