//! The hybrid identity's transcripts and digests (§4.9): the KEM binding and
//! the bundle transcript v4 (§4.9.1), the hybrid fingerprint (§4.9.3) and the
//! handshake transcript of `<pq-auth>` (§4.9.7), each as monocles' libsignal
//! fork builds it (`pq_kem_binding`, `pq_bundle_transcript`,
//! `pq_kex_auth_transcript`), and the checks a peer's bundle and `<pq-auth>`
//! pass. Every multi-byte integer is big-endian; every variable field is
//! prefixed with its length as a `u32`.

use tacky_crypto::hash::{self, Hash};
use tacky_crypto::pq::ml_dsa_87;

use super::{KEM_KEY_LEN, PQ_CONTEXT, PQ_IDENTITY_LEN, PQ_SIGNATURE_LEN, check_kem_key, serialize_key};
use crate::{Error, Key, Signature, xeddsa};

/// The bundle transcript's label, version 4 (signed by both identity keys).
pub const BUNDLE_LABEL: &[u8] = b"monocles:omemo2:pq-bundle:v4";
/// The KEM binding's label.
pub const KEM_BINDING_LABEL: &[u8] = b"monocles:omemo2:kem-binding:v2";
/// The handshake transcript's label.
pub const KEX_AUTH_LABEL: &[u8] = b"monocles:omemo2:kex-auth:v1";
/// The hybrid fingerprint's label.
pub const FINGERPRINT_LABEL: &[u8] = b"monocles:omemo2:ik:v2";
/// The post-quantum identity's algorithm, bound into the transcripts.
pub const PQ_IDENTITY_ALGORITHM: &[u8] = b"ML-DSA-87";
/// The KEM's algorithm, bound into the KEM binding.
pub const KEM_ALGORITHM: &[u8] = b"ML-KEM-1024";

/// `bytes` with its length in front, as a big-endian `u32`.
fn push_prefixed(out: &mut Vec<u8>, bytes: &[u8]) {
    out.extend_from_slice(&(bytes.len() as u32).to_be_bytes());
    out.extend_from_slice(bytes);
}

/// SHA3-512 of `parts` one after the other.
fn sha3_512(parts: &[&[u8]]) -> [u8; 64] {
    let mut digest = hash::Digest::new(Hash::Sha3_512);
    for part in parts {
        digest.update(part);
    }
    digest.finish().try_into().expect("SHA3-512 is 64 bytes")
}

/// KEM-BINDING (§4.9.1): SHA3-512 over the label, the algorithm, the KEM
/// signed pre-key's id and bytes, and a manifest of the one-time KEM
/// pre-keys (64 zero bytes when there are none, else SHA3-512 over each
/// one's id and bytes in the bundle's order). The keys are hashed as given:
/// the wire form, tag included.
pub fn kem_binding(signed_id: u32, signed_key: &[u8], one_time: &[(u32, &[u8])]) -> [u8; 64] {
    let manifest = if one_time.is_empty() {
        [0; 64]
    } else {
        let mut entries = Vec::new();
        for (id, key) in one_time {
            entries.extend_from_slice(&id.to_be_bytes());
            push_prefixed(&mut entries, key);
        }
        sha3_512(&[&entries])
    };
    let mut input = Vec::with_capacity(KEM_BINDING_LABEL.len() + signed_key.len() + 96);
    input.extend_from_slice(KEM_BINDING_LABEL);
    push_prefixed(&mut input, KEM_ALGORITHM);
    input.extend_from_slice(&signed_id.to_be_bytes());
    push_prefixed(&mut input, signed_key);
    push_prefixed(&mut input, &manifest);
    sha3_512(&[&input])
}

/// The bundle transcript v4 (§4.9.1): the label, the algorithm, the
/// classical identity (`0x05 ‖ key`), the ML-DSA-87 key, the signed
/// pre-key's id and key (`0x05 ‖ key`) and the KEM binding.
pub fn bundle_transcript(identity: &Key, pq_identity: &[u8], signed_id: u32, signed_key: &Key, binding: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(BUNDLE_LABEL.len() + pq_identity.len() + 180);
    out.extend_from_slice(BUNDLE_LABEL);
    push_prefixed(&mut out, PQ_IDENTITY_ALGORITHM);
    push_prefixed(&mut out, &serialize_key(identity));
    push_prefixed(&mut out, pq_identity);
    out.extend_from_slice(&signed_id.to_be_bytes());
    push_prefixed(&mut out, &serialize_key(signed_key));
    push_prefixed(&mut out, binding);
    out
}

/// The hybrid fingerprint (§4.9.3): SHA3-512 over the label, the classical
/// identity (`0x05 ‖ key`) and the ML-DSA-87 key, each length-prefixed.
pub fn hybrid_fingerprint(identity: &Key, pq_identity: &[u8]) -> [u8; 64] {
    let mut input = Vec::with_capacity(FINGERPRINT_LABEL.len() + pq_identity.len() + 41);
    input.extend_from_slice(FINGERPRINT_LABEL);
    push_prefixed(&mut input, &serialize_key(identity));
    push_prefixed(&mut input, pq_identity);
    sha3_512(&[&input])
}

/// A `<key kex='true'>` of a `<header>`, as the handshake transcript takes
/// it: the `<keys jid>` as written (bare), the `rid`, the decoded content.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KexEntry<'a> {
    /// The recipient's bare JID, as the `<keys>` element writes it.
    pub jid: &'a str,
    /// The recipient device.
    pub rid: u32,
    /// The pre-key message's bytes.
    pub message: &'a [u8],
}

/// The handshake transcript (§4.9.7): the label, the algorithm, the
/// sender's bare JID lower-cased, the sender's device id, the sender's
/// classical identity (`0x05 ‖ key`) and ML-DSA-87 key, then the entries,
/// each its lower-cased JID, rid and the SHA3-512 of its message, sorted by
/// those three (bytewise), their count first. Lower-casing is Unicode's
/// default case mapping, Rust's `to_lowercase`, as the fork's.
pub fn kex_auth_transcript(sender: &str, sid: u32, identity: &Key, pq_identity: &[u8], entries: &[KexEntry]) -> Vec<u8> {
    let mut canonical: Vec<(Vec<u8>, u32, [u8; 64])> = entries.iter().map(|entry| (entry.jid.to_lowercase().into_bytes(), entry.rid, sha3_512(&[entry.message]))).collect();
    canonical.sort();
    let mut out = Vec::with_capacity(KEX_AUTH_LABEL.len() + pq_identity.len() + 128 + canonical.len() * 140);
    out.extend_from_slice(KEX_AUTH_LABEL);
    push_prefixed(&mut out, PQ_IDENTITY_ALGORITHM);
    push_prefixed(&mut out, sender.to_lowercase().as_bytes());
    out.extend_from_slice(&sid.to_be_bytes());
    push_prefixed(&mut out, &serialize_key(identity));
    push_prefixed(&mut out, pq_identity);
    out.extend_from_slice(&(canonical.len() as u32).to_be_bytes());
    for (jid, rid, digest) in &canonical {
        push_prefixed(&mut out, jid);
        out.extend_from_slice(&rid.to_be_bytes());
        push_prefixed(&mut out, digest);
    }
    out
}

/// Whether both signatures over `transcript` verify: the ML-DSA-87 one by
/// `pq_identity` under [`PQ_CONTEXT`] and libsignal's XEdDSA by `identity`.
/// Both are computed whatever the first says, so neither half's failure can
/// be told from the other's. The lengths are the caller's to have checked.
fn both_verify(identity: &Key, pq_identity: &[u8], pq_signature: &[u8], identity_signature: &Signature, transcript: &[u8]) -> bool {
    let pq = ml_dsa_87::verify(pq_identity, transcript, PQ_CONTEXT, pq_signature) == Ok(true);
    let classical = xeddsa::verify(identity, transcript, identity_signature).is_ok();
    pq & classical
}

/// [`Error::Encoding`] unless the hybrid identity's fields have their
/// lengths: an ML-DSA-87 key and signature.
fn check_pq_lengths(pq_identity: &[u8], pq_signature: &[u8]) -> Result<(), Error> {
    if pq_identity.len() != PQ_IDENTITY_LEN || pq_signature.len() != PQ_SIGNATURE_LEN {
        return Err(Error::Encoding);
    }
    Ok(())
}

/// What `<pq-auth>` carries (§4.9.7), and the hybrid half of a bundle: the
/// ML-DSA-87 key and its signature, and the classical identity's signature
/// over the same transcript.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HybridSignature {
    /// `<pq-ik>`, 2592 bytes.
    pub pq_identity: Vec<u8>,
    /// `<pq-sig>`, 4627 bytes.
    pub pq_signature: Vec<u8>,
    /// `<ik-sig>`.
    pub identity_signature: Signature,
}

/// Verify a `<pq-auth>`: both signatures over the handshake transcript of
/// `sender`, `sid`, the sender's classical `identity` (the one its pre-key
/// message names) and `entries`. [`Error::Encoding`] for a key or signature
/// of the wrong length (a malformed `<pq-auth>`), else whether both verify.
pub fn kex_auth_verify(sender: &str, sid: u32, identity: &Key, auth: &HybridSignature, entries: &[KexEntry]) -> Result<bool, Error> {
    check_pq_lengths(&auth.pq_identity, &auth.pq_signature)?;
    let transcript = kex_auth_transcript(sender, sid, identity, &auth.pq_identity, entries);
    Ok(both_verify(identity, &auth.pq_identity, &auth.pq_signature, &auth.identity_signature, &transcript))
}

/// A KEM pre-key as a bundle carries it: its id, its wire form (tag and
/// key) and the identity's XEdDSA signature over that form.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KemPreKey {
    /// `id`.
    pub id: u32,
    /// The 1569 bytes, tag 0x0A first.
    pub key: Vec<u8>,
    /// `<kem-spks>`, or the `<kem-pk>`'s `sig`.
    pub signature: Signature,
}

/// A PQ-OMEMO2 bundle (§4.3), published or fetched.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PqBundle {
    /// `<ik>`: the classical identity, the X25519 key's 32 bytes.
    pub identity: Key,
    /// `<spk id>`, `<spk>` and `<spks>` (XEdDSA over `0x05 ‖ key`).
    pub signed_prekey: (u32, Key, Signature),
    /// `<prekeys>`: each `<pk>`'s id and key.
    pub prekeys: Vec<(u32, Key)>,
    /// `<kem-spk>` and `<kem-spks>`.
    pub kem_signed_prekey: KemPreKey,
    /// `<kem-prekeys>`, in document order.
    pub kem_prekeys: Vec<KemPreKey>,
    /// `<pq-ik>`, `<pq-sig>` and `<ik-sig>`.
    pub hybrid: HybridSignature,
}

impl PqBundle {
    /// The KEM binding over this bundle's KEM pre-keys.
    pub fn kem_binding(&self) -> [u8; 64] {
        let one_time: Vec<(u32, &[u8])> = self.kem_prekeys.iter().map(|key| (key.id, key.key.as_slice())).collect();
        kem_binding(self.kem_signed_prekey.id, &self.kem_signed_prekey.key, &one_time)
    }

    /// The bundle transcript v4 over this bundle.
    pub fn transcript(&self) -> Vec<u8> {
        let (signed_id, signed_key, _) = &self.signed_prekey;
        bundle_transcript(&self.identity, &self.hybrid.pq_identity, *signed_id, signed_key, &self.kem_binding())
    }

    /// [`Error::Encoding`] unless every field has its form: each KEM key
    /// [`KEM_KEY_LEN`] bytes tagged ML-KEM-1024 (§5.1.1), the hybrid
    /// identity's key and signature their lengths.
    pub fn check(&self) -> Result<(), Error> {
        check_kem_key(&self.kem_signed_prekey.key)?;
        for key in &self.kem_prekeys {
            check_kem_key(&key.key)?;
        }
        check_pq_lengths(&self.hybrid.pq_identity, &self.hybrid.pq_signature)
    }

    /// Every check of §4.4.1 step 2 and §4.9.2 step 1, on a bundle of the
    /// right form ([`PqBundle::check`], else [`Error::Encoding`]): the signed
    /// pre-key's signature, the KEM signed pre-key's and every one-time KEM
    /// pre-key's, and both signatures over the v4 transcript with the KEM
    /// binding recomputed over every KEM pre-key. Whether all verify; all are
    /// computed whatever an earlier one said.
    pub fn verify(&self) -> Result<bool, Error> {
        self.check()?;
        let (_, signed_key, signed_signature) = &self.signed_prekey;
        let mut all = xeddsa::verify(&self.identity, &serialize_key(signed_key), signed_signature).is_ok();
        for kem in std::iter::once(&self.kem_signed_prekey).chain(&self.kem_prekeys) {
            all &= xeddsa::verify(&self.identity, &kem.key, &kem.signature).is_ok();
        }
        let hybrid = &self.hybrid;
        all &= both_verify(&self.identity, &hybrid.pq_identity, &hybrid.pq_signature, &hybrid.identity_signature, &self.transcript());
        Ok(all)
    }
}

/// `KEM_KEY_LEN`, for the tests' keys.
#[cfg(test)]
const _: () = assert!(KEM_KEY_LEN == 1569);

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(text: &str) -> String {
        text.split_whitespace().collect()
    }

    fn to_hex(bytes: &[u8]) -> String {
        bytes.iter().map(|b| format!("{b:02x}")).collect()
    }

    /// §4.9.1's KEM binding vector: kemSpkId 1, KEM-SPK 0xAA×4, one-time
    /// (2, 0xBB×3) and (3, 0xCC×5).
    #[test]
    fn the_kem_binding_matches_the_spec_vector() {
        let binding = kem_binding(1, &[0xaa; 4], &[(2, &[0xbb; 3]), (3, &[0xcc; 5])]);
        assert_eq!(
            to_hex(&binding),
            hex("7f93e76279a9e5c4dffe34e20c809fb2d1ef8dafaebf26742725aa4a1eba4d0f
                 fac892689509fa655a04fb8a6d6c0beff91f757ab714b6cb8c8cd3303c8c98f2")
        );
        // No one-time keys: the manifest is 64 zero bytes, not a hash of
        // nothing; and the order of the one-time keys counts.
        assert_ne!(kem_binding(1, &[0xaa; 4], &[]), binding);
        assert_ne!(kem_binding(1, &[0xaa; 4], &[(3, &[0xcc; 5]), (2, &[0xbb; 3])]), binding);
    }

    /// §4.9.1's transcript vector: IK 0x05‖0x11×32, PQ-IK 0x22×2592, spk id
    /// 7, SPK 0x05‖0x33×32, KEM-BINDING 0x44×64; SHA3-512 of the transcript.
    #[test]
    fn the_bundle_transcript_matches_the_spec_vector() {
        let transcript = bundle_transcript(&[0x11; 32], &[0x22; 2592], 7, &[0x33; 32], &[0x44; 64]);
        assert_eq!(
            to_hex(&sha3_512(&[&transcript])),
            hex("51006cbeb032541274a0222b2b2e6ef68250803ccd9f8921ffcd8a93b4be7028
                 dec4c46f0dfb1d50a3add5593871157dd0c1ce958d5aa35f320ffbdafcfd621a")
        );
    }

    /// §4.9.3's vector: IK 0x05‖0x11×32, PQ-IK 0x22×2592.
    #[test]
    fn the_hybrid_fingerprint_matches_the_spec_vector() {
        assert_eq!(
            to_hex(&hybrid_fingerprint(&[0x11; 32], &[0x22; 2592])),
            hex("6b6ea370b7cbc0078f992487b235ab384a7f272b232e508a2d27da9b42f1def7
                 f2def0daffbdfd91a33065c1e383473a1eacce6e5709833d286c5e399e19c77a")
        );
    }

    /// §4.9.7's vector: sender Alice@Example.com, sid 42, IK 0x05‖0x11×32,
    /// PQ-IK 0x22×2592, three kex keys; in any order of the entries.
    #[test]
    fn the_kex_auth_transcript_matches_the_spec_vector() {
        let entries = [
            KexEntry { jid: "Bob@Example.org", rid: 12, message: &[0x55; 40] },
            KexEntry { jid: "alice@example.com", rid: 7, message: &[0x66; 50] },
            KexEntry { jid: "alice@example.com", rid: 3, message: &[0x77; 30] },
        ];
        let expected = hex(
            "281cdeaf99a47eadaa3d51a49ae09c743afc7478b943d9995f7db71ef0533679
             988c4923ebf5ed8c1e1407c199fe6a0dee8439c6f2385cbb527b924bb9859248",
        );
        let transcript = kex_auth_transcript("Alice@Example.com", 42, &[0x11; 32], &[0x22; 2592], &entries);
        assert_eq!(to_hex(&sha3_512(&[&transcript])), expected);
        let reversed: Vec<KexEntry> = entries.iter().rev().copied().collect();
        let transcript = kex_auth_transcript("ALICE@example.COM", 42, &[0x11; 32], &[0x22; 2592], &reversed);
        assert_eq!(to_hex(&sha3_512(&[&transcript])), expected);
    }
}
