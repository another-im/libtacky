//! XEdDSA as libsignal makes it (`curve_sign` and `curve_verify`, ref10's
//! `crypto_sign_modified`): Ed25519 signatures made with an X25519 key, so
//! one identity key both agrees and signs. OMEMO 0.3 signs the signed
//! pre-key with it ([`sign`], [`verify`]); OMEMO 2 publishes the identity's
//! Ed25519 form and signs with the specification's XEdDSA, which is plain
//! Ed25519 under that form ([`sign_ed25519`], [`verify_ed25519`],
//! [`ed25519_identity`]).
//!
//! This is not quite Signal's XEdDSA specification, and on purpose: every
//! deployed OMEMO 0.3 client signs and verifies as libsignal does, and
//! picomemo copies it. The specification negates the secret scalar when the
//! public point's sign bit is set, so that the point always encodes with a
//! clear sign bit and the verifier can assume it. libsignal never negates;
//! it stores the point's sign bit in the top bit of the signature's last
//! byte, which a reduced s never uses, and the verifier rebuilds the
//! Ed25519 point from the X25519 u with that bit, clears it from s, and
//! runs standard Ed25519 verification. The nonce is the specification's
//! (SHA-512 over hash_1's prefix 0xFE then 31 0xFF, the secret, the message
//! and 64 random bytes), and so is everything after it.
//!
//! OMEMO 2 follows the specification itself, since its identity travels as
//! an Ed25519 point and the verifier is any Ed25519 verifier: the point of
//! the clamped secret k is taken with its sign bit cleared, and the scalar
//! negated (a = −k mod q) when kB's sign bit was set, so that aB is that
//! point. One secret, two encodings: the X25519 u for OMEMO 0.3 and this
//! point for OMEMO 2 map onto each other (the u of either sign of the point
//! is the same), which [`montgomery_to_ed25519`] and
//! [`ed25519_to_montgomery`] convert. picomemo's `OMEMO2` build signs the
//! same way over an Ed25519 key made from a seed (hacl's `EdSignMod`, the
//! nonce over the scalar), so its signatures and ours verify alike.
//!
//! Because every OMEMO 2 signature is also a valid libsignal-form signature
//! under the same identity (its s has a clear top bit, which names exactly
//! the point OMEMO 2 signed under), and a libsignal one with a clear top
//! bit is an OMEMO 2 one, a host's own signatures must never be over a
//! message either profile reads as a signed pre-key: the C ABI refuses to
//! sign 32 bytes, or 33 beginning 0x05, in either profile.

use curve25519_dalek::edwards::{CompressedEdwardsY, EdwardsPoint};
use curve25519_dalek::montgomery::MontgomeryPoint;
use curve25519_dalek::scalar::Scalar;
use tacky_crypto::hash::{Digest, Hash};
use zeroize::{Zeroize, Zeroizing};

use crate::{Error, Key, Signature};

/// hash_1's domain prefix, 2^256 − 1 − 1 in little-endian: it keeps the
/// nonce hash apart from the challenge hash, whose input starts with R.
const HASH_1_PREFIX: [u8; 32] = {
    let mut prefix = [0xff; 32];
    prefix[0] = 0xfe;
    prefix
};

/// Sign `message` with the X25519 `secret`, `random` making the signature
/// unpredictable (the specification's Z).
pub fn sign(secret: &Key, message: &[u8], random: &[u8; 64]) -> Signature {
    // Clamped as X25519 clamps, so the Ed25519 point is the one whose u is
    // the X25519 public key. libsignal's stored keys are clamped already and
    // it hashes them as they are; hashing the clamped bytes here gives the
    // same nonce for every key it could have made.
    let mut clamped = Zeroizing::new(*secret);
    clamped[0] &= 0xf8;
    clamped[31] &= 0x7f;
    clamped[31] |= 0x40;
    // The secret scalar and the nonce wipe themselves: dalek's Scalar is
    // Zeroize but does not wipe on drop.
    let a = Zeroizing::new(Scalar::from_bytes_mod_order(*clamped));
    let public = EdwardsPoint::mul_base(&a).compress();

    let r = Zeroizing::new(hash_to_scalar(&[&HASH_1_PREFIX, &clamped[..], message, random]));
    let big_r = EdwardsPoint::mul_base(&r).compress();
    let h = hash_to_scalar(&[big_r.as_bytes(), public.as_bytes(), message]);
    let s = *r + h * *a;

    let mut signature = [0; 64];
    signature[..32].copy_from_slice(big_r.as_bytes());
    signature[32..].copy_from_slice(s.as_bytes());
    // s < 2^253, so its top bit is free to carry the point's sign.
    signature[63] |= public.as_bytes()[31] & 0x80;
    signature
}

/// Verify `signature` over `message` under the X25519 `public` key, as
/// [`sign`] makes them. [`Error::Crypto`] when it does not verify,
/// [`Error::Encoding`] when the key is not a point or is one of small
/// order, under which a forged signature verifies about every other time.
pub fn verify(public: &Key, message: &[u8], signature: &Signature) -> Result<(), Error> {
    let sign_bit = signature[63] >> 7;
    let point = MontgomeryPoint(*public).to_edwards(sign_bit).ok_or(Error::Encoding)?;
    // dalek reduces a u at or above p and ignores bit 255; neither is a key
    // any client makes, so a key is taken only in the encoding it maps back
    // to, as tacky-crypto's ed25519_to_x25519 takes a y.
    if point.to_montgomery().as_bytes() != public || point.is_small_order() {
        return Err(Error::Encoding);
    }
    let mut s_bytes: [u8; 32] = signature[32..].try_into().expect("32 bytes");
    s_bytes[31] &= 0x7f;
    verify_point(&point, message, &signature[..32], s_bytes)
}

/// The Ed25519 public key OMEMO 2 publishes for the X25519 `secret`: the
/// point of the clamped secret with its sign bit cleared, the
/// specification's XEdDSA `calculate_key_pair`. Its u is the X25519 public
/// key of the same secret.
pub fn ed25519_identity(secret: &Key) -> Key {
    let (_, public) = key_pair(secret);
    public
}

/// Whether the point of the clamped X25519 `secret` has its sign bit clear
/// by itself, so that [`sign`] and [`sign_ed25519`] sign under one point.
pub fn sign_bit_clear(secret: &Key) -> bool {
    let mut clamped = Zeroizing::new(*secret);
    clamped[0] &= 0xf8;
    clamped[31] &= 0x7f;
    clamped[31] |= 0x40;
    let k = Zeroizing::new(Scalar::from_bytes_mod_order(*clamped));
    EdwardsPoint::mul_base(&k).compress().as_bytes()[31] & 0x80 == 0
}

/// Sign `message` as XEdDSA's specification does with the X25519 `secret`:
/// a standard Ed25519 signature under [`ed25519_identity`], `random` the
/// specification's Z in the nonce.
pub fn sign_ed25519(secret: &Key, message: &[u8], random: &[u8; 64]) -> Signature {
    let (a, public) = key_pair(secret);
    let r = Zeroizing::new(hash_to_scalar(&[&HASH_1_PREFIX, a.as_bytes(), message, random]));
    let big_r = EdwardsPoint::mul_base(&r).compress();
    let h = hash_to_scalar(&[big_r.as_bytes(), &public, message]);
    let s = *r + h * *a;
    let mut signature = [0; 64];
    signature[..32].copy_from_slice(big_r.as_bytes());
    signature[32..].copy_from_slice(s.as_bytes());
    signature
}

/// Ed25519 verification of `signature` over `message` under the Ed25519
/// `public` key, as OMEMO 2 publishes identities (RFC 8032's equation,
/// cofactorless, as hacl and libsodium check it). [`Error::Encoding`] when
/// the key is not the canonical encoding of a point or is one of small
/// order; [`Error::Crypto`] when the signature does not verify, its s at or
/// above the group order included.
pub fn verify_ed25519(public: &Key, message: &[u8], signature: &Signature) -> Result<(), Error> {
    let point = ed25519_point(public)?;
    let s_bytes: [u8; 32] = signature[32..].try_into().expect("32 bytes");
    verify_point(&point, message, &signature[..32], s_bytes)
}

/// The OMEMO 2 (Ed25519, sign bit clear) form of an OMEMO 0.3 (X25519 u)
/// identity key: the same identity, as [`ed25519_identity`] gives it from
/// the secret. [`Error::Encoding`] for a u that is not a point's, is not
/// reduced, or is of small order.
pub fn montgomery_to_ed25519(public: &Key) -> Result<Key, Error> {
    let point = MontgomeryPoint(*public).to_edwards(0).ok_or(Error::Encoding)?;
    if point.to_montgomery().as_bytes() != public || point.is_small_order() {
        return Err(Error::Encoding);
    }
    Ok(point.compress().to_bytes())
}

/// The OMEMO 0.3 (X25519 u) form of an OMEMO 2 (Ed25519) identity key, the
/// sign bit dropped: tacky-crypto's conversion, its refusals as
/// [`Error::Encoding`].
pub fn ed25519_to_montgomery(public: &Key) -> Result<Key, Error> {
    tacky_crypto::curve::ed25519_to_x25519(public).or(Err(Error::Encoding))
}

/// The point an Ed25519 public key encodes: canonical, of large order.
fn ed25519_point(public: &Key) -> Result<EdwardsPoint, Error> {
    let compressed = CompressedEdwardsY(*public);
    let point = compressed.decompress().ok_or(Error::Encoding)?;
    if point.compress() != compressed || point.is_small_order() {
        return Err(Error::Encoding);
    }
    Ok(point)
}

/// The specification's `calculate_key_pair`: the scalar a, wiped on drop,
/// and the encoding of aB, whose sign bit is clear.
fn key_pair(secret: &Key) -> (Zeroizing<Scalar>, Key) {
    let mut clamped = Zeroizing::new(*secret);
    clamped[0] &= 0xf8;
    clamped[31] &= 0x7f;
    clamped[31] |= 0x40;
    let k = Zeroizing::new(Scalar::from_bytes_mod_order(*clamped));
    let mut public = EdwardsPoint::mul_base(&k).compress().to_bytes();
    let a = if public[31] & 0x80 != 0 { Zeroizing::new(-*k) } else { k };
    public[31] &= 0x7f;
    (a, public)
}

/// sB − hA = R, with h = SHA-512(R ‖ A ‖ M): the equation both forms check
/// once they have the point. An s at or above the group order is malleable
/// and no honest signer makes one: [`Error::Crypto`].
fn verify_point(point: &EdwardsPoint, message: &[u8], big_r: &[u8], s_bytes: [u8; 32]) -> Result<(), Error> {
    // Stricter than libsignal, which refuses only s ≥ 2^253.
    let s = Option::<Scalar>::from(Scalar::from_canonical_bytes(s_bytes)).ok_or(Error::Crypto)?;
    let a = point.compress();
    let h = hash_to_scalar(&[big_r, a.as_bytes(), message]);
    // Everything here is public, so the variable-time multiplication leaks
    // nothing; R is compared as bytes, as ref10 compares it.
    let expected = EdwardsPoint::vartime_double_scalar_mul_basepoint(&-h, point, &s).compress();
    if !tacky_crypto::ct_eq(expected.as_bytes(), big_r) {
        return Err(Error::Crypto);
    }
    Ok(())
}

/// SHA-512 of the parts in order, reduced modulo the group order.
fn hash_to_scalar(parts: &[&[u8]]) -> Scalar {
    let mut digest = Digest::new(Hash::Sha512);
    for part in parts {
        digest.update(part);
    }
    let mut wide = digest.finish();
    let scalar = Scalar::from_bytes_mod_order_wide(&wide[..].try_into().expect("64 bytes"));
    // The nonce's hash is as secret as the key it signs with.
    wide.zeroize();
    scalar
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::KeyPair;

    /// Hex digits to bytes.
    fn h<const N: usize>(s: &str) -> [u8; N] {
        let mut out = [0u8; N];
        for (i, byte) in out.iter_mut().enumerate() {
            *byte = u8::from_str_radix(&s[2 * i..2 * i + 2], 16).unwrap();
        }
        out
    }

    // libsignal-protocol-c, tests/test_curve25519.c, test_curve25519_signature
    // (the same bytes as libsignal-protocol-java's Curve25519Test
    // .testSignature). The public keys there carry the 0x05 type byte; the
    // identity key is given here without it, and the message, which is the
    // serialized ephemeral key, with it, since that is what was signed.
    const ALICE_PRIVATE: &str = "c097248412e58bf05df487968205132794178e367637f5818f81e0e6ce73e865";
    const ALICE_PUBLIC: &str = "ab7e717d4a163b7d9a1d8071dfe9dcf8cdcd1cea3339b6356be84d887e322c64";
    const MESSAGE: &str = "05edce9d9c415ca78cb7252e72c2c4a554d3eb29485a0e1d503118d1a82d99fb4a";
    const SIGNATURE: &str = "5de88ca9a89b4a115da79109c67c9c7464a3e4180274f1cb8c63c2984e286dfb\
                             ede82deb9dcd9fae0bfbb821569b3d9001bd8130cd11d486cef047bd60b86e88";

    fn vector() -> (Key, [u8; 33], Signature) {
        (h(ALICE_PUBLIC), h(MESSAGE), h(SIGNATURE))
    }

    fn random() -> [u8; 64] {
        let mut z = [0; 64];
        tacky_crypto::random::fill(&mut z).unwrap();
        z
    }

    /// The sign bit of the Ed25519 point of an X25519 secret, computed apart
    /// from `sign`.
    fn ed_sign_bit(secret: &Key) -> u8 {
        let mut clamped = *secret;
        clamped[0] &= 0xf8;
        clamped[31] &= 0x7f;
        clamped[31] |= 0x40;
        EdwardsPoint::mul_base(&Scalar::from_bytes_mod_order(clamped)).compress().as_bytes()[31] & 0x80
    }

    #[test]
    fn libsignal_vector_verifies() {
        let (public, message, signature) = vector();
        assert_eq!(tacky_crypto::curve::x25519_public(&h(ALICE_PRIVATE)), public);
        assert_eq!(verify(&public, &message, &signature), Ok(()));
    }

    #[test]
    fn libsignal_vector_refuses_one_bit_off() {
        let (public, message, signature) = vector();

        let mut bad = message;
        bad[10] ^= 0x01;
        assert_eq!(verify(&public, &bad, &signature), Err(Error::Crypto));

        let mut bad = signature;
        bad[0] ^= 0x01;
        assert_eq!(verify(&public, &message, &bad), Err(Error::Crypto));
        let mut bad = signature;
        bad[40] ^= 0x01;
        assert_eq!(verify(&public, &message, &bad), Err(Error::Crypto));
        let mut bad = signature;
        bad[63] ^= 0x80;
        assert_eq!(verify(&public, &message, &bad), Err(Error::Crypto), "the other sign");

        // Half the u one bit away are on the twist and refused as no key;
        // every one that is a key must fail the signature.
        let mut keys = 0;
        for bit in 0..255 {
            let mut other = public;
            other[bit / 8] ^= 1 << (bit % 8);
            match verify(&other, &message, &signature) {
                Err(Error::Crypto) => keys += 1,
                result => assert_eq!(result, Err(Error::Encoding)),
            }
        }
        assert!(keys > 0);
    }

    #[test]
    fn signs_and_verifies() {
        let pair = KeyPair::generate().unwrap();
        for message in [&[][..], &[0x2a], &[7; 100]] {
            let signature = sign(&pair.secret, message, &random());
            assert_eq!(verify(&pair.public, message, &signature), Ok(()));
        }
    }

    #[test]
    fn random_makes_signatures_differ() {
        let pair = KeyPair::generate().unwrap();
        let one = sign(&pair.secret, b"pre-key", &random());
        let two = sign(&pair.secret, b"pre-key", &random());
        assert_ne!(one, two);
        assert_eq!(verify(&pair.public, b"pre-key", &one), Ok(()));
        assert_eq!(verify(&pair.public, b"pre-key", &two), Ok(()));
    }

    #[test]
    fn sign_bit_travels_in_the_signature() {
        // Each pair's point has either sign with even odds; a few dozen
        // pairs see both.
        let mut seen = [false; 2];
        while seen != [true; 2] {
            let pair = KeyPair::generate().unwrap();
            let bit = ed_sign_bit(&pair.secret);
            let signature = sign(&pair.secret, b"x", &random());
            assert_eq!(signature[63] & 0x80, bit);
            assert_eq!(verify(&pair.public, b"x", &signature), Ok(()));
            seen[usize::from(bit >> 7)] = true;
        }
    }

    #[test]
    fn refuses_what_is_not_a_key() {
        let (_, message, signature) = vector();
        // u = −1 has no Edwards image.
        let minus_one = h("ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f");
        assert_eq!(verify(&minus_one, &message, &signature), Err(Error::Encoding));
        // u = 9 + p, the base point written unreduced.
        let unreduced = h("f6ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f");
        assert_eq!(verify(&unreduced, &message, &signature), Err(Error::Encoding));
        assert_eq!(verify(&[0xff; 32], &message, &signature), Err(Error::Encoding));
    }

    /// u = 0 is the Edwards point of order two: h·A is A or nothing as h is
    /// odd or even, so R = sB with an even h verifies for any s, no secret
    /// needed. Such a key is refused before the equation.
    #[test]
    fn refuses_a_small_order_key_under_which_a_forgery_would_verify() {
        let zero = [0; 32];
        let message = b"Sig(IK, data)";
        let mut forged = None;
        for i in 0u8..=255 {
            let s = Scalar::from_bytes_mod_order([i; 32]);
            let big_r = EdwardsPoint::mul_base(&s).compress();
            let a = MontgomeryPoint(zero).to_edwards(0).unwrap().compress();
            let h = hash_to_scalar(&[big_r.as_bytes(), a.as_bytes(), message]);
            if h.as_bytes()[0] & 1 == 0 {
                let mut signature = [0; 64];
                signature[..32].copy_from_slice(big_r.as_bytes());
                signature[32..].copy_from_slice(s.as_bytes());
                forged = Some(signature);
                break;
            }
        }
        let forged = forged.expect("an even h among 256 tries");
        assert_eq!(verify(&zero, message, &forged), Err(Error::Encoding));
        // The other small-order u that are points: 1 (order four) among them.
        let mut one = [0; 32];
        one[0] = 1;
        assert_eq!(verify(&one, message, &forged), Err(Error::Encoding));
    }

    #[test]
    fn refuses_an_unreduced_s() {
        let (public, message, signature) = vector();
        // s + L verifies under the bare equation; it is refused for being
        // at or above L.
        let order: [u8; 32] = h("edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010");
        let mut bad = signature;
        let mut carry = 0u16;
        for i in 0..32 {
            let sum = u16::from(signature[32 + i] & if i == 31 { 0x7f } else { 0xff })
                + u16::from(order[i])
                + carry;
            bad[32 + i] = sum as u8;
            carry = sum >> 8;
        }
        bad[63] |= signature[63] & 0x80;
        assert_eq!(verify(&public, &message, &bad), Err(Error::Crypto));

        let mut bad = signature;
        bad[63] |= 0x60;
        assert_eq!(verify(&public, &message, &bad), Err(Error::Crypto));
    }

    #[test]
    fn refuses_the_zero_signature() {
        let (public, message, _) = vector();
        assert_eq!(verify(&public, &message, &[0; 64]), Err(Error::Crypto));
    }
    // RFC 8032 §7.1, tests 1 and 2: Ed25519 as any verifier checks it.
    const RFC_PUBLIC_1: &str = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a";
    const RFC_SIGNATURE_1: &str = "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b";
    const RFC_PUBLIC_2: &str = "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c";
    const RFC_SIGNATURE_2: &str = "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00";

    #[test]
    fn rfc_8032_vectors_verify_as_omemo_2_signatures() {
        assert_eq!(verify_ed25519(&h(RFC_PUBLIC_1), b"", &h(RFC_SIGNATURE_1)), Ok(()));
        assert_eq!(verify_ed25519(&h(RFC_PUBLIC_2), &[0x72], &h(RFC_SIGNATURE_2)), Ok(()));
        assert_eq!(verify_ed25519(&h(RFC_PUBLIC_2), &[0x73], &h(RFC_SIGNATURE_2)), Err(Error::Crypto));
        assert_eq!(verify_ed25519(&h(RFC_PUBLIC_1), &[0x72], &h(RFC_SIGNATURE_2)), Err(Error::Crypto));
        let mut bad: Signature = h(RFC_SIGNATURE_1);
        bad[63] |= 0x80;
        assert_eq!(verify_ed25519(&h(RFC_PUBLIC_1), b"", &bad), Err(Error::Crypto), "an s at or above the group order");
    }

    /// The identity's two forms, computed apart from the secret 0x11 * 32
    /// (pyca/cryptography for the X25519 key, y = (u − 1) / (u + 1) for
    /// the Ed25519 one).
    #[test]
    fn the_ed25519_identity_is_the_x25519_one_over_the_birational_map() {
        let secret = [0x11; 32];
        let x25519: Key = h("7b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13");
        let ed25519: Key = h("be3ee60d2c6c9d61791e9ec02825f7268654ac8c914a8839efff3070f3a9ff29");
        assert_eq!(tacky_crypto::curve::x25519_public(&secret), x25519);
        assert_eq!(ed25519_identity(&secret), ed25519);
        assert_eq!(montgomery_to_ed25519(&x25519), Ok(ed25519));
        assert_eq!(ed25519_to_montgomery(&ed25519), Ok(x25519));
        let mut other_sign = ed25519;
        other_sign[31] |= 0x80;
        assert_eq!(ed25519_to_montgomery(&other_sign), Ok(x25519), "either sign is the same u");
    }

    /// Keys whose point has either sign bit: the published form is always
    /// clear, its signatures verify under it, and every OMEMO 2 signature
    /// also verifies as libsignal's, which is why the ABI refuses to sign
    /// what either profile reads as a signed pre-key.
    #[test]
    fn omemo_2_signatures_verify_for_either_sign_and_as_libsignals() {
        let mut seen = [false; 2];
        while seen != [true; 2] {
            let pair = KeyPair::generate().unwrap();
            let bit = ed_sign_bit(&pair.secret);
            let public = ed25519_identity(&pair.secret);
            assert_eq!(public[31] & 0x80, 0);
            assert_eq!(montgomery_to_ed25519(&pair.public), Ok(public));
            let signature = sign_ed25519(&pair.secret, b"x", &random());
            assert_eq!(signature[63] & 0x80, 0);
            assert_eq!(verify_ed25519(&public, b"x", &signature), Ok(()));
            assert_eq!(verify(&pair.public, b"x", &signature), Ok(()), "read as libsignal's");
            assert_eq!(verify_ed25519(&public, b"y", &signature), Err(Error::Crypto));
            seen[usize::from(bit >> 7)] = true;
        }
    }

    #[test]
    fn what_is_no_ed25519_key_is_refused() {
        let signature = h(RFC_SIGNATURE_1);
        // y = 1, the identity point; y = −1, of order two; y = 2, no point.
        let mut one = [0; 32];
        one[0] = 1;
        let minus_one: Key = h("ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f");
        let mut two = [0; 32];
        two[0] = 2;
        // y = 1 + p, the identity written unreduced.
        let unreduced: Key = h("eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f");
        for key in [one, minus_one, two, unreduced] {
            assert_eq!(verify_ed25519(&key, b"", &signature), Err(Error::Encoding), "{key:02x?}");
            assert_eq!(ed25519_to_montgomery(&key), Err(Error::Encoding));
        }
        // And in the X25519 form: u = 0 and u = 1 (small order), u = −1 (no
        // point), u = 9 + p (unreduced).
        let mut u_one = [0; 32];
        u_one[0] = 1;
        let u_minus_one: Key = h("ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f");
        let u_unreduced: Key = h("f6ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f");
        for key in [[0; 32], u_one, u_minus_one, u_unreduced] {
            assert_eq!(montgomery_to_ed25519(&key), Err(Error::Encoding), "{key:02x?}");
        }
    }
}
