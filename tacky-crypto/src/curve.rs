//! Curve25519: X25519 key agreement and the Ed25519 to X25519 conversion.
//!
//! The ratchet's own curve arithmetic and XEdDSA are tacky-omemo's
//! (over curve25519-dalek); what the tree needs beside it is a key pair and an
//! agreement for tackycrypto's envelopes and the one conversion native/tacky-omemo
//! did by hand until it was deleted (an Ed25519 public key, as OMEMO 2 publishes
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
/// point on the curve, or encode one of the eight points of small order
/// (the identity, where the map has no value, the point of order two, which
/// maps to u = 0, and the points of order four and eight, which map to the
/// low-order u that X25519 refuses only once the shared secret is zero),
/// none of which is a key.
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
    // The torsion points: the identity (y = 1) has no Montgomery image, the
    // point of order two (y = −1) maps to u = 0, and those of order four and
    // eight to the other low-order u. Until 2026-10-07 only u = 0 was
    // refused here, so an order-4 or order-8 identity key converted
    // (review of tacky-crypto and tacky-keyring, nit 6).
    if point.is_small_order() {
        return Err(Error::Invalid);
    }
    Ok(point.to_montgomery().to_bytes())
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

    const NINE: &str = "0900000000000000000000000000000000000000000000000000000000000000";

    #[test]
    fn rfc7748_scalar_multiplication() {
        // §5.2, the two single-call vectors (unclamped scalars, and the
        // second u with its top bit set, which is masked) and the result
        // of the iterated test after one iteration, k = u = 9.
        let nine = h(NINE);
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

    /// RFC 7748 §5.2's iterated test to 1,000: k and u start at 9, and each
    /// round sets k to X25519(k, u) and u to the old k.
    #[test]
    fn rfc7748_scalar_multiplication_iterated_a_thousand_times() {
        let (mut k, mut u) = (h(NINE), h(NINE));
        for _ in 0..1000 {
            let next = x25519(&k, &u).unwrap();
            u = k;
            k = next;
        }
        assert_eq!(k, h("684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51"));
    }

    /// Project Wycheproof's x25519_test.json (testvectors/x25519_test.json,
    /// XdhComp, curve25519), the cases by their tcId: public keys on the
    /// twist, non-canonical u (u + p, and bit 255 set, which RFC 7748 masks),
    /// edge cases of the shared secret and the private key, all computed;
    /// and the low-order public keys, among them ones with bit 255 set and
    /// u + p, whose shared secret is zero and is refused (Wycheproof's
    /// "acceptable": a library may refuse them, and this one must).
    #[test]
    fn wycheproof_x25519_cases() {
        let cases: [(u32, &str, &str, &str); 17] = [
            // tcId 1: normal case.
            (1, "c8a9d5a91091ad851c668b0736c1c9a02936c0d3ad62670858088047ba057475",
             "504a36999f489cd2fdbc08baff3d88fa00569ba986cba22548ffde80f9806829",
             "436a2c040cf45fea9b29a0cb81b1f41458f863d0d61b453d0a982720d6d61320"),
            // tcId 2: public key on twist.
            (2, "d85d8c061a50804ac488ad774ac716c3f5ba714b2712e048491379a500211958",
             "63aa40c6e38346c5caf23a6df0a5e6c80889a08647e551b3563449befcfc9733",
             "279df67a7c4611db4708a0e8282b195e5ac0ed6f4b2f292c6fbd0acac30d1332"),
            // tcId 34: edge case public key.
            (34, "a8386f7f16c50731d64f82e6a170b142a4e34f31fd7768fcb8902925e7d1e25a",
             "0400000000000000000000000000000000000000000000000000000000000000",
             "34b7e4fa53264420d9f943d15513902342b386b172a0b0b7c8b8f2dd3d669f59"),
            // tcId 104: edge case for shared secret.
            (104, "60a3a4f130b98a5be4b1cedb7cb85584a3520e142d474dc9ccb909a073a9767f",
             "3b18df1e50b899ebd588c3161cbd3bf98ebcc2c1f7df53b811bd0e91b4d5153d",
             "0900000000000000000000000000000000000000000000000000000000000000"),
            // tcId 511: private key == -1 (mod order).
            (511, "a023cdd083ef5bb82f10d62e59e15a6800000000000000000000000000000050",
             "6c05871352a451dbe182ed5e6ba554f2034456ffe041a054ff9cc56b8e946376",
             "6c05871352a451dbe182ed5e6ba554f2034456ffe041a054ff9cc56b8e946376"),
            // tcId 512: private key == 1 (mod order) on twist.
            (512, "58083dd261ad91eff952322ec824c682ffffffffffffffffffffffffffffff5f",
             "2eae5ec3dd494e9f2d37d258f873a8e6e9d0dbd1e383ef64d98bb91b3e0be035",
             "2eae5ec3dd494e9f2d37d258f873a8e6e9d0dbd1e383ef64d98bb91b3e0be035"),
            // tcId 87: non-canonical public key.
            (87, "0016b62af5cabde8c40938ebf2108e05d27fa0533ed85d70015ad4ad39762d54",
             "efffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
             "b4d10e832714972f96bd3382e4d082a21a8333a16315b3ffb536061d2482360d"),
            // tcId 88: non-canonical public key.
            (88, "d83650ba7cec115881916255e3fa5fa0d6b8dcf968731bd2c9d2aec3f561f649",
             "f0ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
             "515eac8f1ed0b00c70762322c3ef86716cd2c51fe77cec3d31b6388bc6eea336"),
            // tcId 91: non-canonical public key.
            (91, "c0697b6f05e0f3433b44ea352f20508eb0623098a7770853af5ca09727340c4e",
             "0200000000000000000000000000000000000000000000000000000000000080",
             "ed18b06da512cab63f22d2d51d77d99facd3c4502e4abf4e97b094c20a9ddf10"),
            // tcId 92: non-canonical public key.
            (92, "18422b58a18e0f4519b7a887b8cfb649e0bfe4b34d75963350a9944e5b7f5b7e",
             "0300000000000000000000000000000000000000000000000000000000000080",
             "448ce410fffc7e6149c5abec0ad5f3607dfde8a34e2ac3243c3009176168b432"),
            // tcId 99: non-canonical public key.
            (99, "c85f08e60c845f82099141a66dc4583d2b1040462c544d33d0453b20b1a6377e",
             "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
             "e9db74bc88d0d9bf046ddd13f943bccbe6dbb47d49323f8dfeedc4a694991a3c"),
            // tcId 32: public key = 0.
            (32, "88227494038f2bb811d47805bcdf04a2ac585ada7f2f23389bfd4658f9ddd45e",
             "0000000000000000000000000000000000000000000000000000000000000000",
             "0000000000000000000000000000000000000000000000000000000000000000"),
            // tcId 33: public key = 1.
            (33, "48232e8972b61c7e61930eb9450b5070eae1c670475685541f0476217e48184f",
             "0100000000000000000000000000000000000000000000000000000000000000",
             "0000000000000000000000000000000000000000000000000000000000000000"),
            // tcId 63: public key with low order.
            (63, "e0f978dfcd3a8f1a5093418de54136a584c20b7b349afdf6c0520886f95b1272",
             "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
             "0000000000000000000000000000000000000000000000000000000000000000"),
            // tcId 66: public key with low order.
            (66, "c8d74acde5934e64b9895d5ff7afbffd7f704f7dfccff7ac28fa62a1e6410347",
             "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b880",
             "0000000000000000000000000000000000000000000000000000000000000000"),
            // tcId 81: public key with low order.
            (81, "786a33a4f7af297a20e7642925932bf509e7070fa1bc36986af1eb13f4f50b55",
             "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
             "0000000000000000000000000000000000000000000000000000000000000000"),
            // tcId 85: public key == 1.
            (85, "584fceaebae944bfe93b2e0d0a575f706ce5ada1da2b1311c3b421f9186c7a6f",
             "eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
             "0000000000000000000000000000000000000000000000000000000000000000"),
        ];
        for (tc, private, public, shared) in cases {
            let got = x25519(&h(private), &h(public));
            if shared == "0".repeat(64) {
                assert_eq!(got, Err(Error::Invalid), "tcId {tc}");
            } else {
                assert_eq!(got, Ok(h(shared)), "tcId {tc}");
            }
        }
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

    /// The points of order four (y = 0, in both signs of x) and eight (the
    /// two y of the list of small-order Ed25519 encodings libsodium refuses,
    /// each in both signs): on the curve and canonical, so only their order
    /// refuses them; they used to convert (review of 2026-10-07, nit 6).
    #[test]
    fn small_order_points_are_refused() {
        for ed in [
            "0000000000000000000000000000000000000000000000000000000000000000",
            "0000000000000000000000000000000000000000000000000000000000000080",
            "26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05",
            "26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc85",
            "c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a",
            "c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac03fa",
        ] {
            let point = CompressedEdwardsY(h(ed)).decompress().expect("on the curve");
            assert!(point.is_small_order() && point.compress().0 == h(ed), "{ed} is a canonical small-order point");
            assert_eq!(ed25519_to_x25519(&h(ed)), Err(Error::Invalid), "{ed}");
        }
    }
}
