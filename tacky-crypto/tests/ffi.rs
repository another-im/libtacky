//! The C ABI called as C calls it: raw pointers, NULL where C would pass
//! NULL, and status codes. One known vector per function and every code the
//! header documents; the vectors themselves are the modules' business, so
//! each appears here once.

use std::collections::{BTreeMap, BTreeSet};
use std::ffi::c_int;
use std::process::Command;
use std::ptr::{null, null_mut};

use tacky_crypto::ffi::*;

fn hex(s: &str) -> Vec<u8> {
    (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()
}

fn hex32(s: &str) -> [u8; 32] {
    hex(s).try_into().unwrap()
}

/// A byte no result here ends in, to tell "nothing written" from a result.
const UNTOUCHED: u8 = 0xa5;

#[test]
fn random_fills_any_buffer_and_refuses_null() {
    let mut buf = [0u8; 32];
    unsafe {
        assert_eq!(tacky_crypto_random(buf.as_mut_ptr(), buf.len()), 0);
        assert_eq!(tacky_crypto_random(null_mut(), 0), 0);
        assert_eq!(tacky_crypto_random(null_mut(), 1), TACKY_CRYPTO_E_NULL);
    }
    // All zero after a fill has probability 2^-256.
    assert_ne!(buf, [0; 32]);
}

#[test]
fn digests_in_one_call() {
    let hashes = [
        TACKY_CRYPTO_SHA1,
        TACKY_CRYPTO_SHA256,
        TACKY_CRYPTO_SHA512,
        TACKY_CRYPTO_SHA3_256,
        TACKY_CRYPTO_SHA3_512,
        TACKY_CRYPTO_BLAKE2B_256,
        TACKY_CRYPTO_BLAKE2B_512,
        0,
        8,
    ];
    assert_eq!(hashes.map(|hash| tacky_crypto_hash_len(hash)), [20, 32, 64, 32, 64, 32, 64, 0, 0]);
    let abc = b"abc".as_ptr();
    let mut out = [UNTOUCHED; 32];
    unsafe {
        // FIPS 180-2 B.1, and the empty message passed as NULL.
        assert_eq!(tacky_crypto_digest(TACKY_CRYPTO_SHA256, abc, 3, out.as_mut_ptr(), 32), 0);
        assert_eq!(out[..], hex("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"));
        assert_eq!(tacky_crypto_digest(TACKY_CRYPTO_SHA256, null(), 0, out.as_mut_ptr(), 32), 0);
        assert_eq!(out[..], hex("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"));
        out = [UNTOUCHED; 32];
        assert_eq!(tacky_crypto_digest(TACKY_CRYPTO_SHA256, abc, 3, out.as_mut_ptr(), 31), TACKY_CRYPTO_E_LENGTH);
        assert_eq!(tacky_crypto_digest(TACKY_CRYPTO_SHA256, null(), 3, out.as_mut_ptr(), 32), TACKY_CRYPTO_E_NULL);
        assert_eq!(tacky_crypto_digest(TACKY_CRYPTO_SHA256, abc, 3, null_mut(), 32), TACKY_CRYPTO_E_NULL);
        assert_eq!(tacky_crypto_digest(8, abc, 3, out.as_mut_ptr(), 32), TACKY_CRYPTO_E_ARG);
    }
    assert_eq!(out, [UNTOUCHED; 32]);
    // BLAKE2b-256 by its number (RFC 7693's function; Python's hashlib).
    unsafe {
        assert_eq!(tacky_crypto_digest(TACKY_CRYPTO_BLAKE2B_256, abc, 3, out.as_mut_ptr(), 32), 0);
    }
    assert_eq!(out[..], hex("bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319"));
}

// RFC 4231 test case 1.
const HMAC_KEY: [u8; 20] = [0x0b; 20];
const HMAC_TAG: &str = "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7";

#[test]
fn hmac_in_one_call() {
    let mut out = [0u8; 32];
    let (key, data) = (HMAC_KEY.as_ptr(), b"Hi There".as_ptr());
    unsafe {
        assert_eq!(tacky_crypto_hmac(TACKY_CRYPTO_SHA256, key, 20, data, 8, out.as_mut_ptr(), 32), 0);
        assert_eq!(out[..], hex(HMAC_TAG));
        assert_eq!(tacky_crypto_hmac(TACKY_CRYPTO_SHA256, null(), 20, data, 8, out.as_mut_ptr(), 32), TACKY_CRYPTO_E_NULL);
        assert_eq!(tacky_crypto_hmac(0, key, 20, data, 8, out.as_mut_ptr(), 32), TACKY_CRYPTO_E_ARG);
    }
}

#[test]
fn streams_fed_in_pieces_equal_one_call() {
    let mut out = [0u8; 64];
    unsafe {
        let digest = tacky_crypto_digest_new(TACKY_CRYPTO_SHA512);
        for piece in [&b"a"[..], b"", b"bc"] {
            tacky_crypto_digest_update(digest, piece.as_ptr(), piece.len());
        }
        tacky_crypto_digest_update(digest, null(), 0);
        assert_eq!(tacky_crypto_digest_finish(digest, out.as_mut_ptr(), 64), 0);
        assert_eq!(out[..], hex("ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a\
                                 2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"));

        let hmac = tacky_crypto_hmac_new(TACKY_CRYPTO_SHA256, HMAC_KEY.as_ptr(), 20);
        tacky_crypto_hmac_update(hmac, b"Hi".as_ptr(), 2);
        tacky_crypto_hmac_update(hmac, b" There".as_ptr(), 6);
        assert_eq!(tacky_crypto_hmac_finish(hmac, out.as_mut_ptr(), 32), 0);
        assert_eq!(out[..32], hex(HMAC_TAG));
    }
}

#[test]
fn a_digest_copy_finishes_apart_from_its_original() {
    let mut out = [0u8; 64];
    unsafe {
        let base = tacky_crypto_digest_new(TACKY_CRYPTO_SHA512);
        tacky_crypto_digest_update(base, b"a".as_ptr(), 1);
        let copy = tacky_crypto_digest_copy(base);
        assert!(!copy.is_null());
        tacky_crypto_digest_update(copy, b"bc".as_ptr(), 2);
        assert_eq!(tacky_crypto_digest_finish(copy, out.as_mut_ptr(), 64), 0);
        assert_eq!(out[..], hex("ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a\
                                 2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"));
        // The original still holds "a" alone.
        tacky_crypto_digest_update(base, b"bc".as_ptr(), 2);
        assert_eq!(tacky_crypto_digest_finish(base, out.as_mut_ptr(), 64), 0);
        assert_eq!(out[..], hex("ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a\
                                 2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"));

        // Nothing to copy: a null context, or one a refused update poisoned.
        assert!(tacky_crypto_digest_copy(null()).is_null());
        let poisoned = tacky_crypto_digest_new(TACKY_CRYPTO_SHA256);
        tacky_crypto_digest_update(poisoned, null(), 2);
        assert!(tacky_crypto_digest_copy(poisoned).is_null());
        tacky_crypto_digest_free(poisoned);
    }
}

// The contexts are boxed by `_new` and unboxed exactly once, by `_finish` or
// `_free`, and these tests never touch one after that. A double free would
// abort the test binary on glibc's checks; a leak shows under valgrind.
#[test]
fn stream_errors_surface_at_finish_and_free_the_context() {
    let mut out = [UNTOUCHED; 64];
    unsafe {
        assert!(tacky_crypto_digest_new(0).is_null());
        assert!(tacky_crypto_hmac_new(8, HMAC_KEY.as_ptr(), 20).is_null());
        assert!(tacky_crypto_hmac_new(TACKY_CRYPTO_SHA256, null(), 20).is_null());

        // A refused update poisons the context; finishing still frees it.
        let digest = tacky_crypto_digest_new(TACKY_CRYPTO_SHA256);
        tacky_crypto_digest_update(digest, null(), 2);
        tacky_crypto_digest_update(digest, b"abc".as_ptr(), 3);
        assert_eq!(tacky_crypto_digest_finish(digest, out.as_mut_ptr(), 32), TACKY_CRYPTO_E_NULL);
        let hmac = tacky_crypto_hmac_new(TACKY_CRYPTO_SHA256, null(), 0);
        assert_eq!(tacky_crypto_hmac_finish(hmac, out.as_mut_ptr(), 64), TACKY_CRYPTO_E_LENGTH);

        // NULL contexts are ignored or refused, and abandoned ones freed.
        tacky_crypto_digest_update(null_mut(), b"abc".as_ptr(), 3);
        tacky_crypto_hmac_update(null_mut(), b"abc".as_ptr(), 3);
        assert_eq!(tacky_crypto_digest_finish(null_mut(), out.as_mut_ptr(), 32), TACKY_CRYPTO_E_NULL);
        assert_eq!(tacky_crypto_hmac_finish(null_mut(), out.as_mut_ptr(), 32), TACKY_CRYPTO_E_NULL);
        tacky_crypto_digest_free(null_mut());
        tacky_crypto_hmac_free(null_mut());
        tacky_crypto_digest_free(tacky_crypto_digest_new(TACKY_CRYPTO_SHA1));
        tacky_crypto_hmac_free(tacky_crypto_hmac_new(TACKY_CRYPTO_SHA512, null(), 0));
    }
    assert_eq!(out, [UNTOUCHED; 64]);
}

#[test]
fn hkdf_and_pbkdf2() {
    let mut out = [0u8; 42];
    let ikm = [0x0b; 22];
    let (salt, info) = (hex("000102030405060708090a0b0c"), hex("f0f1f2f3f4f5f6f7f8f9"));
    unsafe {
        // RFC 5869 test cases 1 and 3, the second with NULL salt and info.
        let rc = tacky_crypto_hkdf_sha256(salt.as_ptr(), 13, ikm.as_ptr(), 22, info.as_ptr(), 10, out.as_mut_ptr(), 42);
        assert_eq!(rc, 0);
        assert_eq!(out[..], hex("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"));
        assert_eq!(tacky_crypto_hkdf_sha256(null(), 0, ikm.as_ptr(), 22, null(), 0, out.as_mut_ptr(), 42), 0);
        assert_eq!(out[..], hex("8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8"));
        let mut long = vec![0u8; 255 * 32 + 1];
        let rc = tacky_crypto_hkdf_sha256(null(), 0, ikm.as_ptr(), 22, null(), 0, long.as_mut_ptr(), long.len());
        assert_eq!(rc, TACKY_CRYPTO_E_LENGTH);
        assert_eq!(tacky_crypto_hkdf_sha256(null(), 0, null(), 22, null(), 0, out.as_mut_ptr(), 42), TACKY_CRYPTO_E_NULL);

        // RFC 6070, c = 1.
        let (password, salt) = (b"password".as_ptr(), b"salt".as_ptr());
        assert_eq!(tacky_crypto_pbkdf2(TACKY_CRYPTO_SHA1, password, 8, salt, 4, 1, out.as_mut_ptr(), 20), 0);
        assert_eq!(out[..20], hex("0c60c80f961f0e71f3a9b524af6012062fe037a6"));
        assert_eq!(tacky_crypto_pbkdf2(0, password, 8, salt, 4, 1, out.as_mut_ptr(), 20), TACKY_CRYPTO_E_ARG);
        assert_eq!(tacky_crypto_pbkdf2(TACKY_CRYPTO_SHA1, password, 8, salt, 4, 0, out.as_mut_ptr(), 20), TACKY_CRYPTO_E_LENGTH);
        assert_eq!(tacky_crypto_pbkdf2(TACKY_CRYPTO_SHA1, null(), 8, salt, 4, 1, out.as_mut_ptr(), 20), TACKY_CRYPTO_E_NULL);
    }
}

// NIST SP 800-38A F.2.1 (CBC-AES128) and F.5.1 (CTR-AES128), first block.
const AES_KEY: &str = "2b7e151628aed2a6abf7158809cf4f3c";
const PLAIN: &str = "6bc1bee22e409f96e93d7e117393172a";
const CBC_IV: &str = "000102030405060708090a0b0c0d0e0f";
const CBC_BLOCK: &str = "7649abac8119b246cee98e9b12e9197d";
const CTR_IV: &str = "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff";
const CTR_BLOCK: &str = "874d6191b620e3261bef6864990db6ce";

type Crypt = unsafe extern "C" fn(c_int, *const u8, usize, *const u8, *const u8, usize, *mut u8, usize, *mut usize) -> c_int;

#[test]
fn aes_cbc_and_ctr() {
    let (key, cbc_iv, ctr_iv) = (hex(AES_KEY), hex(CBC_IV), hex(CTR_IV));
    let mut buf = hex(PLAIN);
    let mut len = 0;
    unsafe {
        // One pointer for input and output, as C ciphers a page in place.
        let crypt = |f: Crypt, mode, iv: &[u8], buf: &mut [u8], cap, len: &mut usize| {
            let page = buf.as_mut_ptr();
            f(mode, key.as_ptr(), key.len(), iv.as_ptr(), page, 16, page, cap, len)
        };
        // CBC without padding, in place both ways: SQLCipher's page cipher.
        assert_eq!(crypt(tacky_crypto_aes_encrypt, TACKY_CRYPTO_AES_CBC_NOPAD, &cbc_iv, &mut buf, 16, &mut len), 0);
        assert_eq!((&buf[..], len), (&hex(CBC_BLOCK)[..], 16));
        assert_eq!(crypt(tacky_crypto_aes_decrypt, TACKY_CRYPTO_AES_CBC_NOPAD, &cbc_iv, &mut buf, 16, &mut len), 0);
        assert_eq!(buf, hex(PLAIN));
        assert_eq!(crypt(tacky_crypto_aes_encrypt, TACKY_CRYPTO_AES_CTR, &ctr_iv, &mut buf, 16, &mut len), 0);
        assert_eq!(buf, hex(CTR_BLOCK));
        // The plaintext's last byte, 0x2a, is no PKCS#7 padding.
        let mut block = hex(CBC_BLOCK);
        assert_eq!(crypt(tacky_crypto_aes_decrypt, TACKY_CRYPTO_AES_CBC_PKCS7, &cbc_iv, &mut block, 16, &mut len), TACKY_CRYPTO_E_INVALID);
        assert_eq!(crypt(tacky_crypto_aes_encrypt, 0, &cbc_iv, &mut buf, 16, &mut len), TACKY_CRYPTO_E_ARG);
    }
}

#[test]
fn aes_asks_for_room_and_checks_its_arguments() {
    let (key, iv, plain) = (hex(AES_KEY), hex(CBC_IV), hex(PLAIN));
    let mut out = [UNTOUCHED; 32];
    let mut len = 0;
    unsafe {
        // Asked with no room, the padded length comes back and nothing is written.
        let rc = tacky_crypto_aes_encrypt(TACKY_CRYPTO_AES_CBC_PKCS7, key.as_ptr(), 16, iv.as_ptr(), plain.as_ptr(), 16, null_mut(), 0, &mut len);
        assert_eq!((rc, len), (TACKY_CRYPTO_E_LENGTH, 32));
        let rc = tacky_crypto_aes_encrypt(TACKY_CRYPTO_AES_CBC_PKCS7, key.as_ptr(), 16, iv.as_ptr(), plain.as_ptr(), 16, out.as_mut_ptr(), 31, &mut len);
        assert_eq!((rc, out), (TACKY_CRYPTO_E_LENGTH, [UNTOUCHED; 32]));
        let rc = tacky_crypto_aes_encrypt(TACKY_CRYPTO_AES_CBC_PKCS7, key.as_ptr(), 16, iv.as_ptr(), plain.as_ptr(), 16, out.as_mut_ptr(), 32, &mut len);
        assert_eq!((rc, &out[..16]), (0, &hex(CBC_BLOCK)[..]));
        let mut back = [0u8; 32];
        let rc = tacky_crypto_aes_decrypt(TACKY_CRYPTO_AES_CBC_PKCS7, key.as_ptr(), 16, iv.as_ptr(), out.as_ptr(), 32, back.as_mut_ptr(), 32, &mut len);
        assert_eq!((rc, &back[..len]), (0, &plain[..]));

        let crypt = |key_len, iv: *const u8, in_len, out: *mut u8, out_len: *mut usize| {
            tacky_crypto_aes_encrypt(TACKY_CRYPTO_AES_CBC_NOPAD, key.as_ptr(), key_len, iv, plain.as_ptr(), in_len, out, 16, out_len)
        };
        assert_eq!(crypt(15, iv.as_ptr(), 16, back.as_mut_ptr(), &mut len), TACKY_CRYPTO_E_LENGTH);
        assert_eq!(crypt(16, iv.as_ptr(), 15, back.as_mut_ptr(), &mut len), TACKY_CRYPTO_E_LENGTH);
        assert_eq!(crypt(16, null(), 16, back.as_mut_ptr(), &mut len), TACKY_CRYPTO_E_NULL);
        assert_eq!(crypt(16, iv.as_ptr(), 16, null_mut(), &mut len), TACKY_CRYPTO_E_NULL);
        assert_eq!(crypt(16, iv.as_ptr(), 16, back.as_mut_ptr(), null_mut()), TACKY_CRYPTO_E_NULL);
    }
}

#[test]
fn aes_gcm_seals_and_opens() {
    // McGrew and Viega's GCM test case 2: all-zero key, nonce and block.
    let (key, nonce, plain) = ([0u8; 16], [0u8; 12], [0u8; 16]);
    let sealed = hex("0388dace60b6a392f328c2b971b2fe78ab6e47d42cec13bdf53a67b21257bddf");
    let mut out = [UNTOUCHED; 32];
    let mut len = 0;
    unsafe {
        let rc = tacky_crypto_aes_gcm_seal(key.as_ptr(), 16, nonce.as_ptr(), 12, null(), 0, plain.as_ptr(), 16, out.as_mut_ptr(), 32, &mut len);
        assert_eq!((rc, &out[..], len), (0, &sealed[..], 32));
        let open = |sealed: &[u8], out: &mut [u8], len: &mut usize| {
            tacky_crypto_aes_gcm_open(key.as_ptr(), 16, nonce.as_ptr(), 12, null(), 0, sealed.as_ptr(), 32, out.as_mut_ptr(), out.len(), len)
        };
        let mut back = [UNTOUCHED; 16];
        assert_eq!(open(&sealed, &mut back[..15], &mut len), TACKY_CRYPTO_E_LENGTH);
        assert_eq!((len, back), (16, [UNTOUCHED; 16]));
        let mut forged = sealed.clone();
        forged[31] ^= 1;
        assert_eq!(open(&forged, &mut back, &mut len), TACKY_CRYPTO_E_INVALID);
        assert_eq!(back, [UNTOUCHED; 16]);
        assert_eq!(open(&sealed, &mut back, &mut len), 0);
        assert_eq!(back, plain);
        let rc = tacky_crypto_aes_gcm_seal(key.as_ptr(), 16, null(), 12, null(), 0, plain.as_ptr(), 16, out.as_mut_ptr(), 32, &mut len);
        assert_eq!(rc, TACKY_CRYPTO_E_NULL);
        let rc = tacky_crypto_aes_gcm_seal(key.as_ptr(), 16, nonce.as_ptr(), 11, null(), 0, plain.as_ptr(), 16, out.as_mut_ptr(), 32, &mut len);
        assert_eq!(rc, TACKY_CRYPTO_E_LENGTH, "a nonce of 11 bytes is neither 12 nor 16");
    }
}

// RFC 7748 §6.1.
const ALICE_SECRET: &str = "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a";
const ALICE_PUBLIC: &str = "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a";
const BOB_PUBLIC: &str = "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f";
const SHARED: &str = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742";

#[test]
fn x25519_key_pairs_and_agreement() {
    let (secret, bob) = (hex32(ALICE_SECRET), hex32(BOB_PUBLIC));
    let mut out = [UNTOUCHED; 32];
    unsafe {
        // In place: the secret's buffer receives its public key.
        let mut key = secret;
        assert_eq!(tacky_crypto_x25519_public(key.as_ptr(), key.as_mut_ptr()), 0);
        assert_eq!(key, hex32(ALICE_PUBLIC));
        // A NULL is said, not passed over (review of 2026-10-07, nit 1).
        assert_eq!(tacky_crypto_x25519_public(null(), out.as_mut_ptr()), TACKY_CRYPTO_E_NULL);
        assert_eq!(tacky_crypto_x25519_public(secret.as_ptr(), null_mut()), TACKY_CRYPTO_E_NULL);
        assert_eq!(out, [UNTOUCHED; 32]);

        assert_eq!(tacky_crypto_x25519(secret.as_ptr(), bob.as_ptr(), out.as_mut_ptr()), 0);
        assert_eq!(out, hex32(SHARED));
        out = [UNTOUCHED; 32];
        assert_eq!(tacky_crypto_x25519(secret.as_ptr(), [0; 32].as_ptr(), out.as_mut_ptr()), TACKY_CRYPTO_E_INVALID);
        assert_eq!(tacky_crypto_x25519(secret.as_ptr(), null(), out.as_mut_ptr()), TACKY_CRYPTO_E_NULL);
        assert_eq!(tacky_crypto_x25519(secret.as_ptr(), bob.as_ptr(), null_mut()), TACKY_CRYPTO_E_NULL);
    }
    assert_eq!(out, [UNTOUCHED; 32]);
}

#[test]
fn ed25519_public_keys_convert() {
    // RFC 8032 §7.1 TEST 1's public key, and its u as src/curve.rs has it.
    let ed = hex32("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a");
    let mut out = [UNTOUCHED; 32];
    unsafe {
        assert_eq!(tacky_crypto_ed25519_to_x25519(ed.as_ptr(), out.as_mut_ptr()), 0);
        assert_eq!(out, hex32("d85e07ec22b0ad881537c2f44d662d1a143cf830c57aca4305d85c7a90f6b62e"));
        // y = 1, the identity, has no Montgomery form.
        let mut identity = [0u8; 32];
        identity[0] = 1;
        assert_eq!(tacky_crypto_ed25519_to_x25519(identity.as_ptr(), out.as_mut_ptr()), TACKY_CRYPTO_E_INVALID);
        assert_eq!(tacky_crypto_ed25519_to_x25519(null(), out.as_mut_ptr()), TACKY_CRYPTO_E_NULL);
    }
}

#[test]
fn version_names_the_crate() {
    let version = unsafe { std::ffi::CStr::from_ptr(tacky_crypto_version()) };
    assert_eq!(version.to_str(), Ok(concat!("tacky-crypto ", env!("CARGO_PKG_VERSION"))));
}

#[test]
fn ct_eq_and_memzero() {
    let (a, b) = (*b"tag one", *b"tag two");
    unsafe {
        assert_eq!(tacky_crypto_ct_eq(a.as_ptr(), 7, a.as_ptr(), 7), 1);
        assert_eq!(tacky_crypto_ct_eq(a.as_ptr(), 7, b.as_ptr(), 7), 0);
        assert_eq!(tacky_crypto_ct_eq(a.as_ptr(), 7, a.as_ptr(), 6), 0);
        assert_eq!(tacky_crypto_ct_eq(null(), 0, null(), 0), 1);
        assert_eq!(tacky_crypto_ct_eq(null(), 7, null(), 7), 0);

        let mut secret = [0xffu8; 32];
        tacky_crypto_memzero(secret.as_mut_ptr(), 32);
        assert_eq!(secret, [0; 32]);
        tacky_crypto_memzero(null_mut(), 32);
    }
}

#[test]
fn gcm_stream_is_the_one_call_cipher_in_pieces() {
    let (key, nonce) = ([7u8; 32], [9u8; 12]);
    let plain: Vec<u8> = (0..100u8).collect();
    unsafe {
        let mut sealed = vec![0u8; 116];
        let mut len = 0;
        assert_eq!(tacky_crypto_aes_gcm_seal(key.as_ptr(), 32, nonce.as_ptr(), 12, null(), 0, plain.as_ptr(), 100, sealed.as_mut_ptr(), 116, &mut len), 0);
        let s = tacky_crypto_gcm_stream_new(key.as_ptr(), 32, nonce.as_ptr(), 12, 1);
        assert!(!s.is_null());
        let mut buf = plain.clone();
        assert_eq!(tacky_crypto_gcm_stream_update(s, buf.as_mut_ptr(), 33), 0);
        assert_eq!(tacky_crypto_gcm_stream_update(s, buf.as_mut_ptr().add(33), 67), 0);
        let mut tag = [0u8; 16];
        assert_eq!(tacky_crypto_gcm_stream_tag(s, tag.as_mut_ptr()), 0);
        assert_eq!([buf.as_slice(), &tag].concat(), sealed);
        // Opening: the plaintext back, the same tag.
        let o = tacky_crypto_gcm_stream_new(key.as_ptr(), 32, nonce.as_ptr(), 12, 0);
        let mut back = sealed[..100].to_vec();
        assert_eq!(tacky_crypto_gcm_stream_update(o, back.as_mut_ptr(), 100), 0);
        assert_eq!(back, plain);
        assert_eq!(tacky_crypto_gcm_stream_tag(o, tag.as_mut_ptr()), 0);
        assert_eq!(&tag[..], &sealed[100..]);
        // Refusals.
        assert!(tacky_crypto_gcm_stream_new(key.as_ptr(), 32, nonce.as_ptr(), 11, 1).is_null());
        assert!(tacky_crypto_gcm_stream_new(null(), 32, nonce.as_ptr(), 12, 1).is_null());
        assert_eq!(tacky_crypto_gcm_stream_update(null_mut(), buf.as_mut_ptr(), 1), TACKY_CRYPTO_E_NULL);
        assert_eq!(tacky_crypto_gcm_stream_tag(null_mut(), tag.as_mut_ptr()), TACKY_CRYPTO_E_NULL);
        let s = tacky_crypto_gcm_stream_new(key.as_ptr(), 32, nonce.as_ptr(), 12, 1);
        assert_eq!(tacky_crypto_gcm_stream_update(s, null_mut(), 1), TACKY_CRYPTO_E_NULL);
        assert_eq!(tacky_crypto_gcm_stream_tag(s, null_mut()), TACKY_CRYPTO_E_NULL);
        tacky_crypto_gcm_stream_free(tacky_crypto_gcm_stream_new(key.as_ptr(), 32, nonce.as_ptr(), 12, 0));
        tacky_crypto_gcm_stream_free(null_mut());
    }
}

#[test]
fn header_and_source_name_the_same_functions() {
    let ident = |c: char| !(c.is_ascii_alphanumeric() || c == '_');
    // OpenPGP's half of the ABI is src/openpgp_ffi.rs (since 1.3.0).
    let source = [include_str!("../src/ffi.rs"), include_str!("../src/openpgp_ffi.rs")].concat();
    let defined: BTreeSet<&str> = source.split("#[unsafe(no_mangle)]").skip(1).filter_map(|s| s.split_once(" fn ")?.1.split('(').next()).collect();
    let header = include_str!("../include/tacky_crypto.h");
    let code: String = header.split("/*").map(|s| s.split_once("*/").map_or(s, |(_, code)| code)).collect();
    let declared: BTreeSet<&str> = code.split('(').filter_map(|s| s.rsplit(ident).next()).filter(|name| name.starts_with("tacky_crypto_")).collect();
    assert_eq!(defined.len(), 29 + 25);
    assert_eq!(defined, declared);
}

/// Every `#define TACKY_CRYPTO_<NAME> <value>` of the header is the Rust
/// constant of the same name, and the other way round: a code, hash or
/// mode number that drifts between the two fails here (review of
/// 2026-10-07, nit 3; until then only the functions were compared).
#[test]
fn header_and_source_define_the_same_constants() {
    let header = include_str!("../include/tacky_crypto.h");
    let defined: BTreeMap<&str, i64> = header
        .lines()
        .filter_map(|l| l.strip_prefix("#define TACKY_CRYPTO_"))
        .filter_map(|l| {
            let (name, value) = l.split_once(char::is_whitespace)?;
            Some((name, value.trim().trim_start_matches('(').trim_end_matches(')').parse().ok()?))
        })
        .collect();
    let source = [include_str!("../src/ffi.rs"), include_str!("../src/openpgp_ffi.rs")].concat();
    let consts: BTreeMap<&str, i64> = source
        .lines()
        .filter_map(|l| l.strip_prefix("pub const TACKY_CRYPTO_"))
        .filter_map(|l| {
            let (name, value) = l.split_once(": c_int = ")?;
            Some((name, value.trim_end_matches(';').parse().ok()?))
        })
        .collect();
    assert_eq!(consts.len(), 16 + 5 + 4, "{consts:?}");
    assert_eq!(defined, consts);
    // And the values the tests see are those the parse read.
    assert_eq!((consts["E_INTERNAL"], consts["AES_CTR"]), (TACKY_CRYPTO_E_INTERNAL as i64, TACKY_CRYPTO_AES_CTR as i64));
}

/// The header compiles as C. A machine without `cc` fails the test rather
/// than passing it unchecked, unless TACKY_CRYPTO_NO_CC is set, which says
/// so (review of 2026-10-07, nit 4).
#[test]
fn header_compiles_as_c() {
    let header = concat!(env!("CARGO_MANIFEST_DIR"), "/include/tacky_crypto.h");
    match Command::new("cc").args(["-fsyntax-only", "-Wall", "-Wextra", "-Werror", "-x", "c", header]).status() {
        Ok(status) => assert!(status.success(), "the header does not compile"),
        Err(_) if std::env::var_os("TACKY_CRYPTO_NO_CC").is_some() => {
            eprintln!("TACKY_CRYPTO_NO_CC is set and there is no cc on PATH: the header's syntax is left unchecked")
        }
        Err(e) => panic!("no cc to compile the header with ({e}); set TACKY_CRYPTO_NO_CC to skip this check"),
    }
}
