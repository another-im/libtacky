//! Curve25519: X25519 key agreement and the Ed25519 to X25519 conversion.
//!
//! The ratchet's own curve arithmetic and XEdDSA are native/tacky-ratchet's
//! (over curve25519-dalek); what the tree needs beside it is a key pair and an
//! agreement for tackycrypto's envelopes and the one conversion tacky-omemo did
//! by hand until it was deleted (an Ed25519 public key, as OMEMO 2 publishes
//! identities, named as the X25519 key the ratchet runs on).

use curve25519_dalek::edwards::CompressedEdwardsY;
use x25519_dalek::{PublicKey, StaticSecret};

use crate::Error;

/// The X25519 public key of `secret` (RFC 7748 §6.1). The secret is the
/// 32 raw bytes as stored; clamping happens inside, so a key an earlier
/// implementation made loads unchanged.
pub fn x25519_public(secret: &[u8; 32]) -> [u8; 32] {
    // dalek clamps when it multiplies, not when it stores, exactly as
    // LibreSSL did: the raw scalars the Tcl binding kept under LibreSSL are taken
    // as they are, clamped or not.
    PublicKey::from(&StaticSecret::from(*secret)).to_bytes()
}

/// X25519(`secret`, `their_public`): the shared secret, or
/// [`Error::Invalid`] when it is all zero, which a low-order public key
/// produces and which must never be used as a key (RFC 7748 §6.1).
pub fn x25519(secret: &[u8; 32], their_public: &[u8; 32]) -> Result<[u8; 32], Error> {
    let shared = StaticSecret::from(*secret).diffie_hellman(&PublicKey::from(*their_public));
    // was_contributory is the all-zero test, made in constant time.
    if !shared.was_contributory() {
        return Err(Error::Invalid);
    }
    Ok(shared.to_bytes())
}

/// The X25519 (Montgomery u) form of an Ed25519 public key: u = (1 + y) /
/// (1 − y) over the birational map (RFC 7748 §4.1), the sign bit dropped.
/// [`Error::Invalid`] when the bytes are not the canonical encoding of a
/// point on the curve, or when u comes out zero (the identity, where the
/// map has no value, and the point of order two), which no key is.
pub fn ed25519_to_x25519(ed_public: &[u8; 32]) -> Result<[u8; 32], Error> {
    // Decompressing is stricter than the bignum code it replaces, which
    // refused only a y at or above p: a y with no x on the curve was never
    // an identity key anyone could sign with, so it is refused here too.
    // The sign bit chooses between x and −x, and both have the same y and
    // so the same u; it is read, and then has no effect on the answer.
    let compressed = CompressedEdwardsY(*ed_public);
    let point = compressed.decompress().ok_or(Error::Invalid)?;
    // dalek reduces a y at or above p instead of refusing it, so a key is
    // taken only in the encoding it compresses back to. That keeps the old
    // refusal of y ≥ p, and also refuses x = 0 with the sign bit set.
    if point.compress() != compressed {
        return Err(Error::Invalid);
    }
    // The identity (y = 1) has no Montgomery image and to_montgomery gives
    // u = 0 for it, as it does for the point of order two (y = −1); u = 0 is
    // the low-order key `x25519` refuses, so it is refused here already.
    let u = point.to_montgomery().to_bytes();
    if u == [0; 32] {
        return Err(Error::Invalid);
    }
    Ok(u)
}

#[cfg(test)]
mod tests {
    use super::*;
    use sha2::{Digest, Sha512};

    /// 64 hex digits to 32 bytes.
    fn h(s: &str) -> [u8; 32] {
        let mut out = [0u8; 32];
        for (i, byte) in out.iter_mut().enumerate() {
            *byte = u8::from_str_radix(&s[2 * i..2 * i + 2], 16).unwrap();
        }
        out
    }

    // RFC 7748 §6.1.
    const ALICE_SECRET: &str = "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a";
    const ALICE_PUBLIC: &str = "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a";
    const BOB_SECRET: &str = "5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb";
    const BOB_PUBLIC: &str = "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f";
    const SHARED: &str = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742";

    // RFC 8032 §7.1, TEST 1.
    const ED_SECRET: &str = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60";
    const ED_PUBLIC: &str = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a";
    // (1 + y) / (1 − y) mod p for ED_PUBLIC's y, computed with Python's big
    // integers; ed_secret_and_public_agree derives it a second way.
    const ED_PUBLIC_U: &str = "d85e07ec22b0ad881537c2f44d662d1a143cf830c57aca4305d85c7a90f6b62e";

    #[test]
    fn rfc7748_key_pairs_and_agreement() {
        assert_eq!(x25519_public(&h(ALICE_SECRET)), h(ALICE_PUBLIC));
        assert_eq!(x25519_public(&h(BOB_SECRET)), h(BOB_PUBLIC));
        assert_eq!(x25519(&h(ALICE_SECRET), &h(BOB_PUBLIC)), Ok(h(SHARED)));
        assert_eq!(x25519(&h(BOB_SECRET), &h(ALICE_PUBLIC)), Ok(h(SHARED)));
    }

    #[test]
    fn rfc7748_scalar_multiplication() {
        // §5.2, the two single-call vectors (unclamped scalars, and the
        // second u with its top bit set, which is masked) and the result
        // of the iterated test after one iteration, k = u = 9.
        let nine = h("0900000000000000000000000000000000000000000000000000000000000000");
        for (k, u, out) in [
            (
                "a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4",
                "e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c",
                "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552",
            ),
            (
                "4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d",
                "e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493",
                "95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957",
            ),
        ] {
            assert_eq!(x25519(&h(k), &h(u)), Ok(h(out)));
        }
        let once = h("422c8e7a6227d7bca1350b3e2bb7279f7897b87bb6854b783c60e80311ae3079");
        assert_eq!(x25519(&nine, &nine), Ok(once));
        assert_eq!(x25519_public(&nine), once);
    }

    #[test]
    fn low_order_public_keys_are_refused() {
        // u = 0, u = 1 and a point of order 8: the first entries of the
        // low-order list in Bernstein's "Curve25519" page, which RFC 7748
        // §6.1's all-zero check exists for.
        for u in [
            "0000000000000000000000000000000000000000000000000000000000000000",
            "0100000000000000000000000000000000000000000000000000000000000000",
            "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
        ] {
            assert_eq!(x25519(&h(ALICE_SECRET), &h(u)), Err(Error::Invalid));
        }
    }

    #[test]
    fn rfc8032_public_key_converts() {
        assert_eq!(ed25519_to_x25519(&h(ED_PUBLIC)), Ok(h(ED_PUBLIC_U)));
        // The same y with the other sign of x is −P, the same u.
        let mut negated = h(ED_PUBLIC);
        negated[31] ^= 0x80;
        assert_eq!(ed25519_to_x25519(&negated), Ok(h(ED_PUBLIC_U)));
    }

    #[test]
    fn ed_secret_and_public_agree() {
        // RFC 8032 §5.1.5: the scalar is the clamped first half of
        // SHA-512(seed); x25519_public clamps, so the half is enough.
        let half: [u8; 32] = Sha512::digest(h(ED_SECRET))[..32].try_into().unwrap();
        assert_eq!(x25519_public(&half), h(ED_PUBLIC_U));
    }

    #[test]
    fn non_keys_are_refused() {
        // y = p: dalek decompresses it, as y = 0, a point of order 4, but p
        // is not a canonical y and the C refused it.
        const Y_IS_P: &str = "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f";
        assert!(CompressedEdwardsY(h(Y_IS_P)).decompress().is_some());
        for ed in [
            // y = 2: (y² − 1) / (d·y² + 1) is not a square mod p, so there
            // is no x, as Euler's criterion in Python says.
            "0200000000000000000000000000000000000000000000000000000000000000",
            Y_IS_P,
            // y = 1, the identity, in both signs.
            "0100000000000000000000000000000000000000000000000000000000000000",
            "0100000000000000000000000000000000000000000000000000000000000080",
            // y = −1, the point of order two: on the curve, canonical, and
            // u = 0 all the same.
            "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
        ] {
            assert_eq!(ed25519_to_x25519(&h(ed)), Err(Error::Invalid));
        }
    }
}
