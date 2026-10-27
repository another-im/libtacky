//! What the C consumers build out of libcrypto, built out of this crate's
//! public API layout for layout, so that moving each one over is a swap of
//! calls and not a redesign. Each helper and test names the C function it
//! mirrors, and every fixed vector the C tree pins is reproduced here.

use tacky_crypto::aes::{self, Mode};
use tacky_crypto::hash::{self, Digest, Hash, Hmac};
use tacky_crypto::{Error, ct_eq, curve, random};

fn hex(s: &str) -> Vec<u8> {
    (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()
}

fn flipped(bytes: &[u8], at: usize) -> Vec<u8> {
    let mut bytes = bytes.to_vec();
    bytes[at] ^= 1;
    bytes
}

// ---- the push envelope, as the host's binding seals and opens it ------------
// version || ephemeral public key || nonce || tag || ciphertext, 1 + 32 + 12 +
// 16 + n bytes; the label is the GCM AAD, and the HKDF info is the label
// alone in version 1 (what the push server seals) and the label, the
// ephemeral and the recipient's public keys in version 2 (what box_seal
// writes since 2026-10-07: the Tcl binding's header says why).

// fpush's label, the one the fixed vector below was sealed under.
const FPUSH_LABEL: &[u8] = b"anotherim-fpush-encrypted-v1";
const HEADER_LEN: usize = 1 + 32 + 12 + 16;

/// `envelope_key`: HKDF-SHA256 under 32 zero bytes of salt, 32 bytes out,
/// with the info the version names.
fn envelope_key(version: u8, shared: &[u8; 32], label: &[u8], ephemeral: &[u8; 32], recipient: &[u8; 32]) -> [u8; 32] {
    let info = match version {
        1 => label.to_vec(),
        _ => [label, ephemeral, recipient].concat(),
    };
    let mut key = [0; 32];
    hash::hkdf_sha256(&[0; 32], shared, &info, &mut key).unwrap();
    key
}

/// `BoxSealCmd` for either version, around an ephemeral secret the caller
/// gives (box_seal draws a fresh one every time).
fn seal_with(version: u8, ephemeral: &[u8; 32], label: &[u8], public: &[u8; 32], plain: &[u8]) -> Result<Vec<u8>, Error> {
    let mut nonce = [0; 12];
    random::fill(&mut nonce)?;
    let ephemeral_public = curve::x25519_public(ephemeral);
    let key = envelope_key(version, &curve::x25519(ephemeral, public)?, label, &ephemeral_public, public);
    let sealed = aes::gcm_seal(&key, &nonce, label, plain)?;
    // The crate puts the tag after the ciphertext; the envelope puts it before.
    let (ciphertext, tag) = sealed.split_at(plain.len());
    Ok([&[version][..], &ephemeral_public, &nonce, tag, ciphertext].concat())
}

/// `BoxSealCmd`: version 2 under a fresh ephemeral key and nonce.
fn seal(label: &[u8], public: &[u8; 32], plain: &[u8]) -> Result<Vec<u8>, Error> {
    let mut ephemeral = [0; 32];
    random::fill(&mut ephemeral)?;
    seal_with(2, &ephemeral, label, public, plain)
}

/// `canonical_u`: below p = 2^255 - 19, bit 255 clear.
fn canonical_u(u: &[u8; 32]) -> bool {
    let p_minus_1 = {
        let mut p = [0xff; 32];
        p[0] = 0xec;
        p[31] = 0x7f;
        p
    };
    // Little-endian: compare from the top byte down.
    u.iter().rev().cmp(p_minus_1.iter().rev()) != std::cmp::Ordering::Greater
}

/// `box_open`: either version opened under its label.
fn open(label: &[u8], private: &[u8; 32], envelope: &[u8]) -> Result<Vec<u8>, Error> {
    if envelope.len() < HEADER_LEN || !matches!(envelope[0], 1 | 2) {
        return Err(Error::Length);
    }
    let ephemeral: &[u8; 32] = envelope[1..33].try_into().unwrap();
    if !canonical_u(ephemeral) {
        return Err(Error::Invalid);
    }
    let nonce = &envelope[33..45];
    let (tag, ciphertext) = (&envelope[45..HEADER_LEN], &envelope[HEADER_LEN..]);
    let shared = curve::x25519(private, ephemeral)?;
    let key = envelope_key(envelope[0], &shared, label, ephemeral, &curve::x25519_public(private));
    aes::gcm_open(&key, nonce, label, &[ciphertext, tag].concat())
}

#[test]
fn tackycrypto_opens_the_pinned_push_envelope() {
    // The host binding's suite's fixed vector, sealed once by an
    // independent implementation of the push server's seal: version 1.
    let private = hex("0f861ecb838d61aee6f0e098e154ee9cf121f1a118bf0dd6533df3a84e6b6eb3").try_into().unwrap();
    let envelope = hex(concat!(
        "01b26ee3664dfdd416156a28ac0c051496cff3e3b46598788c4f858984befde81f8cb5633a3ecc4",
        "ef32ca3ecb8017e5ddc99d4d172225d47999a86cb66923babac50339485cecb6a3c6d54fdd4e39d",
        "acbd299212678e4526b83406746b45aca6fa13b4a0d1",
    ));
    assert_eq!(open(FPUSH_LABEL, &private, &envelope).unwrap(), b"<x xmlns='jabber:x:data' type='submit'/>");
    // A small-order ephemeral key agrees on all zeros, which is refused.
    let low_order = [&envelope[..1], &[0; 32], &envelope[33..]].concat();
    assert_eq!(open(FPUSH_LABEL, &private, &low_order), Err(Error::Invalid));

    // tackycrypto writes HKDF out as an extract and one expand block, so the
    // crate's HKDF has to be exactly those two HMACs for the swap to be one.
    let prk = hash::hmac(Hash::Sha256, &[0; 32], &[7; 32]);
    let block = hash::hmac(Hash::Sha256, &prk, &[FPUSH_LABEL, &[1]].concat());
    assert_eq!(envelope_key(1, &[7; 32], FPUSH_LABEL, &[0; 32], &[0; 32])[..], block);
}

/// The Rust mirror of the box (`seal` and `open` above), not the binding
/// itself: the binding's own suite runs `box_seal` and `box_open`.
#[test]
fn the_box_mirror_round_trips_and_refuses_what_it_must() {
    // `box_seal` and `box_open` under a label, as the drafts store calls them.
    let private = [3; 32];
    let public = curve::x25519_public(&private);
    let plain = b"\x00\x01\x02\xff\xfe\x00";
    let envelope = seal(b"drafts-v1", &public, plain).unwrap();
    assert_eq!((envelope[0], envelope.len()), (2, HEADER_LEN + plain.len()));
    assert_eq!(open(b"drafts-v1", &private, &envelope).unwrap(), plain);
    assert_eq!(open(b"drafts-v1", &private, &seal(b"drafts-v1", &public, b"").unwrap()).unwrap(), b"");

    assert_eq!(open(b"drafts-v2", &private, &envelope), Err(Error::Invalid));
    assert_eq!(open(FPUSH_LABEL, &private, &envelope), Err(Error::Invalid));
    assert_eq!(open(b"drafts-v1", &[4; 32], &envelope), Err(Error::Invalid));
    // The first and last bytes of the tag, and of the ciphertext.
    for at in [45, HEADER_LEN - 1, HEADER_LEN, envelope.len() - 1] {
        assert_eq!(open(b"drafts-v1", &private, &flipped(&envelope, at)), Err(Error::Invalid));
    }
    assert_eq!(seal(b"drafts-v1", &[0; 32], plain), Err(Error::Invalid));
}

/// Review of tacky-crypto, S1: every encoding X25519 reads as the same
/// shared secret is a twin of an envelope. Bit 255 and u + p are refused in
/// both versions by the canonical check; P + T, for T of low order, is a
/// canonical u that only version 2's key derivation tells apart.
#[test]
fn an_envelope_has_no_twin_under_version_2_and_only_the_low_order_one_under_version_1() {
    use curve25519_dalek::montgomery::MontgomeryPoint;
    let private = [3; 32];
    let public = curve::x25519_public(&private);
    // A point of order 8, from the low-order list src/curve.rs refuses.
    let torsion = MontgomeryPoint(hex("e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800").try_into().unwrap())
        .to_edwards(0)
        .unwrap();
    for version in [1, 2] {
        let mut ephemeral = [0; 32];
        random::fill(&mut ephemeral).unwrap();
        let envelope = seal_with(version, &ephemeral, b"drafts-v1", &public, b"one plaintext").unwrap();
        assert_eq!(open(b"drafts-v1", &private, &envelope).unwrap(), b"one plaintext");
        let twin = |u: [u8; 32]| [&envelope[..1], &u, &envelope[33..]].concat();
        let u: [u8; 32] = envelope[1..33].try_into().unwrap();
        let mut high = u;
        high[31] |= 0x80;
        assert_eq!(open(b"drafts-v1", &private, &twin(high)), Err(Error::Invalid), "v{version}: bit 255");
        // P + T: the clamped scalar is a multiple of 8, so it agrees as P does.
        let p_plus_t = (MontgomeryPoint(u).to_edwards(0).unwrap() + torsion).to_montgomery().to_bytes();
        assert_ne!(p_plus_t, u);
        assert!(canonical_u(&p_plus_t));
        assert_eq!(curve::x25519(&private, &p_plus_t), curve::x25519(&private, &u));
        let opened = open(b"drafts-v1", &private, &twin(p_plus_t));
        if version == 1 {
            assert_eq!(opened.unwrap(), b"one plaintext", "the residue version 1 keeps");
        } else {
            assert_eq!(opened, Err(Error::Invalid), "version 2 binds the ephemeral key");
        }
    }
    // u + p for a u below 19: u = 9, the base point, whose shared secret
    // with `private` is `public` itself, so a version 1 envelope can be made
    // around it without an ephemeral secret.
    let mut nonce = [0; 12];
    random::fill(&mut nonce).unwrap();
    let mut nine = [0; 32];
    nine[0] = 9;
    let key = envelope_key(1, &public, b"drafts-v1", &nine, &public);
    let sealed = aes::gcm_seal(&key, &nonce, b"drafts-v1", b"nine").unwrap();
    let (ciphertext, tag) = sealed.split_at(4);
    let at = |u: &[u8; 32]| [&[1][..], u, &nonce, tag, ciphertext].concat();
    assert_eq!(open(b"drafts-v1", &private, &at(&nine)).unwrap(), b"nine");
    let mut nine_plus_p = [0xff; 32];
    nine_plus_p[0] = 0xf6;
    nine_plus_p[31] = 0x7f;
    assert_eq!(curve::x25519(&private, &nine_plus_p), curve::x25519(&private, &nine), "the same point");
    assert_eq!(open(b"drafts-v1", &private, &at(&nine_plus_p)), Err(Error::Invalid));
}

// ---- tacky-omemo's payload (native/tacky-omemo/src/payload.c) ----------------
// Its tests pin no payload vector: every payload key there is random.

/// `v2_expand`: 80 bytes of HKDF, encryption key, then MAC key, then IV.
fn omemo2_material(key: &[u8]) -> [u8; 80] {
    let mut material = [0; 80];
    hash::hkdf_sha256(&[0; 32], key, b"OMEMO Payload", &mut material).unwrap();
    material
}

/// `v2_encrypt`: the key || truncated MAC each device is sent, and the ciphertext.
fn omemo2_encrypt(plain: &[u8]) -> (Vec<u8>, Vec<u8>) {
    let mut key = [0; 32];
    random::fill(&mut key).unwrap();
    let m = omemo2_material(&key);
    let ciphertext = aes::encrypt(Mode::CbcPkcs7, &m[..32], m[64..].try_into().unwrap(), plain).unwrap();
    let mac = hash::hmac(Hash::Sha256, &m[32..64], &ciphertext);
    ([&key[..], &mac[..16]].concat(), ciphertext)
}

/// `v2_decrypt`: the MAC is checked before CBC sees a byte, so a padding
/// failure can never be told apart from a forgery.
fn omemo2_decrypt(key: &[u8], ciphertext: &[u8]) -> Result<Vec<u8>, Error> {
    let m = omemo2_material(&key[..32]);
    if !ct_eq(&hash::hmac(Hash::Sha256, &m[32..64], ciphertext)[..16], &key[32..]) {
        return Err(Error::Invalid);
    }
    aes::decrypt(Mode::CbcPkcs7, &m[..32], m[64..].try_into().unwrap(), ciphertext)
}

#[test]
fn omemo2_payload_round_trips_and_refuses_a_bad_mac() {
    let plain = b"OMEMO 2, XEP-0384 0.8";
    let (key, ciphertext) = omemo2_encrypt(plain);
    assert_eq!((key.len(), ciphertext.len()), (48, 32));
    assert_eq!(omemo2_decrypt(&key, &ciphertext).unwrap(), plain);
    assert_eq!(omemo2_decrypt(&flipped(&key, 47), &ciphertext), Err(Error::Invalid));
    assert_eq!(omemo2_decrypt(&key, &flipped(&ciphertext, 0)), Err(Error::Invalid));
}

#[test]
fn omemo_legacy_payload_carries_its_tag_with_the_key() {
    // `legacy_encrypt` and `legacy_decrypt`: AES-GCM under a 12-byte IV, the
    // tag appended to the key and split off from the end. Senders use 16-byte
    // keys; the C opens 32-byte ones as well.
    for key_len in [16, 32] {
        let (mut key, mut iv) = (vec![0; key_len], [0; 12]);
        random::fill(&mut key).unwrap();
        random::fill(&mut iv).unwrap();
        let sealed = aes::gcm_seal(&key, &iv, b"", b"legacy").unwrap();
        let (ciphertext, tag) = sealed.split_at(6);
        let material = [&key[..], tag].concat();
        let (key, tag) = material.split_at(material.len() - 16);
        assert_eq!(aes::gcm_open(key, &iv, b"", &[ciphertext, tag].concat()).unwrap(), b"legacy");
        assert_eq!(aes::gcm_open(key, &iv, b"", &[ciphertext, &flipped(tag, 0)].concat()), Err(Error::Invalid));
    }
}

// ---- the host's SQLCipher provider ----------------------------------------
// Provider-shaped only: this shows the calls compose; that real database
// files open is the host's SQLCipher suite's (SQLCipher's reference databases
// and files the LibreSSL provider wrote).

/// `tacky_kdf` with SQLCipher 4's defaults: PBKDF2-HMAC-SHA512 to a
/// 32-byte key. SQLCipher asks for 256,000 rounds; the count only sets the
/// cost, and two keep a debug build fast. Two is also what SQLCipher itself
/// passes when it derives the HMAC key from the cipher key.
fn sqlcipher_kdf(password: &[u8], salt: &[u8]) -> [u8; 32] {
    let mut key = [0; 32];
    hash::pbkdf2(Hash::Sha512, password, salt, 2, &mut key).unwrap();
    key
}

/// A page laid out as SQLCipher lays it out, made and read with the calls
/// the provider makes, with the HMAC as the provider computes it: the
/// round trip, the HMAC over ciphertext and IV, and whole blocks. Not a page
/// SQLCipher wrote: the sqlite3 binding's suite opens SQLCipher's own
/// reference databases for that. Named for what it checks since 2026-10-07
/// (review of tacky-crypto and tacky-keyring, nit 11: it was
/// `sqlcipher_page_encrypts_authenticates_and_restores`).
#[test]
fn a_sqlcipher_shaped_page_round_trips_and_its_hmac_covers_ciphertext_and_iv() {
    // A 4,096-byte page reserves 16 bytes of IV and 64 of HMAC-SHA512 at its
    // end; `tacky_cipher` runs AES-256-CBC without padding over the rest.
    const PAGE: usize = 4096;
    let salt = [0x5a; 16];
    let key = sqlcipher_kdf(b"passphrase", &salt);
    assert_eq!(key, sqlcipher_kdf(b"passphrase", &salt));
    assert_ne!(key, sqlcipher_kdf(b"passphrase", &[0xa5; 16]));
    let hmac_key = sqlcipher_kdf(&key, &salt.map(|b| b ^ 0x3a));

    // `tacky_hmac` over ciphertext || IV, then the page number SQLCipher
    // passes as its second input.
    let page_hmac = |page: &[u8]| {
        let mut mac = Hmac::new(Hash::Sha512, &hmac_key);
        mac.update(&page[..PAGE - 64]);
        mac.update(&1u32.to_le_bytes());
        mac.finish()
    };
    let content: Vec<u8> = (0..PAGE - 16 - 64).map(|i| i as u8).collect();
    let mut iv = [0; 16];
    random::fill(&mut iv).unwrap();
    let mut page = [aes::encrypt(Mode::CbcNoPadding, &key, &iv, &content).unwrap(), iv.to_vec()].concat();
    page.extend(page_hmac(&page));
    assert_eq!(page.len(), PAGE);
    assert_eq!(aes::decrypt(Mode::CbcNoPadding, &key, &iv, &page[..PAGE - 80]).unwrap(), content);

    assert_eq!(page_hmac(&page), page[PAGE - 64..], "the stored HMAC is the one recomputed");
    assert_ne!(page_hmac(&flipped(&page, 100)), page[PAGE - 64..], "a ciphertext byte is covered");
    assert_ne!(page_hmac(&flipped(&page, PAGE - 70)), page[PAGE - 64..], "an IV byte is covered");
    assert_eq!(aes::encrypt(Mode::CbcNoPadding, &key, &iv, &content[1..]), Err(Error::Length));
    assert_eq!(aes::decrypt(Mode::CbcNoPadding, &key, &iv, &page[1..PAGE - 80]), Err(Error::Length));
}

// ---- libomemo-c's provider (native/tacky-omemo/src/crypto.c) -----------------

#[test]
fn libomemo_streams_equal_their_vectors() {
    // `ao_hmac_*` and `ao_sha512_*`, fed in pieces as libomemo-c feeds them,
    // against tacky-omemo/tests/test_crypto.c's RFC 4231 #2 and FIPS 180-4
    // vectors. `finish` consumes here where libomemo-c reuses the context,
    // so the C side starts a fresh `Digest` after each final.
    let mut mac = Hmac::new(Hash::Sha256, b"Jefe");
    for piece in ["what do ya", "", " want for nothing?"] {
        mac.update(piece.as_bytes());
    }
    assert_eq!(mac.finish(), hex("5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"));
    let mut digest = Digest::new(Hash::Sha512);
    for piece in ["a", "bc"] {
        digest.update(piece.as_bytes());
    }
    assert_eq!(digest.finish(), hex(concat!(
        "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a",
        "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
    )));
}

#[test]
fn libomemo_ciphers_for_every_key_size() {
    // `ao_crypt`: SG_CIPHER_AES_CTR_NOPADDING (1) is Mode::Ctr and
    // SG_CIPHER_AES_CBC_PKCS5 (2) is Mode::CbcPkcs7, the AES size picked by
    // the key's length. NIST SP 800-38A F.5 and F.2 first blocks, as
    // test_crypto.c has them: key, then CTR's block, then CBC's.
    let plain = hex("6bc1bee22e409f96e93d7e117393172a");
    let vectors = [
        ("2b7e151628aed2a6abf7158809cf4f3c", "874d6191b620e3261bef6864990db6ce", "7649abac8119b246cee98e9b12e9197d"),
        ("8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b", "1abc932417521ca24f2b0459fe7e6e0b", "4f021db243bc633d7178183a9fa071e8"),
        ("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4", "601ec313775789a5b7a7f504bbf3d228", "f58c4c04d6e5f1ba779eabfb5f7bfbd6"),
    ];
    for (key, ctr_block, cbc_block) in vectors {
        let key = hex(key);
        for (mode, iv, block, len) in [
            (Mode::Ctr, "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff", ctr_block, 16),
            // PKCS#7 adds a whole block of padding to block-aligned input.
            (Mode::CbcPkcs7, "000102030405060708090a0b0c0d0e0f", cbc_block, 32),
        ] {
            let iv = &hex(iv).try_into().unwrap();
            let sealed = aes::encrypt(mode, &key, iv, &plain).unwrap();
            assert_eq!((sealed.len(), &sealed[..16]), (len, &hex(block)[..]));
            assert_eq!(aes::decrypt(mode, &key, iv, &sealed).unwrap(), plain);
            let short = aes::encrypt(mode, &key, iv, &plain[..7]).unwrap();
            assert_eq!(aes::decrypt(mode, &key, iv, &short).unwrap(), plain[..7]);
        }
    }
}
