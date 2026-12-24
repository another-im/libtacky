//! tacky_openpgp: keys, armor, messages, signatures and the two
//! symmetric shapes, as the gateway's devices use them, and messages made by
//! other implementations (the fixtures in tests/openpgp/):
//!
//! - `bob.pub.asc`: Bob's certificate from draft-bre-openpgp-samples-00
//!   (rPGP's tests/draft-bre-openpgp-samples-00), its fingerprint the
//!   draft's, D1A66E1A23B182C9980F788CFBFCC82A015E7330;
//! - `rfc9580-v4-legacy.*`: a v4 Ed25519Legacy/Cv25519 key and a SEIPDv2
//!   message to it of "hello world\n", made by another implementation for
//!   rPGP's RFC 9580 interop tests (tests/rfc9580/v4-legacy);
//! - `sym-password.msg`: a message under the password "password" of
//!   "hello world" (rPGP's tests/sym-password.msg);
//! - `alice-autocrypt.pub.asc`: the Autocrypt specification's example key
//!   (rPGP's tests/autocrypt), whose fingerprint is checked against SHA-1
//!   over its key packet computed here (RFC 9580 §5.5.4.2).
use std::sync::OnceLock;
use std::time::Instant;

use pgp::composed::{Deserializable, Message};
use tacky_openpgp::{self as openpgp, DEFAULT_PLAIN, Error, Keypair, MAX_PLAIN};

const BOB: &[u8] = include_bytes!("openpgp/bob.pub.asc");
const LEGACY_TSK: &[u8] = include_bytes!("openpgp/rfc9580-v4-legacy.tsk.asc");
const LEGACY_MSG: &[u8] = include_bytes!("openpgp/rfc9580-v4-legacy.seipdv2.msg");
const SYM_MSG: &[u8] = include_bytes!("openpgp/sym-password.msg");
const ALICE: &[u8] = include_bytes!("openpgp/alice-autocrypt.pub.asc");

/// Two keys made once for the whole suite: keygen takes milliseconds in a
/// debug build, and every test needs a pair.
fn keys() -> &'static (Keypair, Keypair) {
    static KEYS: OnceLock<(Keypair, Keypair)> = OnceLock::new();
    KEYS.get_or_init(|| {
        let t = Instant::now();
        let a = openpgp::keygen("Ann", "ann@example.org").unwrap();
        eprintln!("keygen: {:?}", t.elapsed());
        (a, openpgp::keygen("", "bob@example.net").unwrap())
    })
}

/// The SEIPD packet's version byte (tag 18) of a binary message, after its
/// ESKs, or None when there is none.
fn seipd_version(msg: &[u8]) -> Option<u8> {
    let mut i = 0;
    while i < msg.len() {
        let b = msg[i];
        assert!(b & 0xc0 == 0xc0, "a new-format packet header");
        let tag = b & 0x3f;
        let (len, hdr) = match msg[i + 1] {
            l @ 0..=191 => (l as usize, 2),
            l @ 192..=223 => ((((l as usize) - 192) << 8) + msg[i + 2] as usize + 192, 3),
            255 => (u32::from_be_bytes(msg[i + 2..i + 6].try_into().unwrap()) as usize, 6),
            _ => (0, 2), // partial body: only the data packet uses one
        };
        if tag == 18 {
            return Some(msg[i + hdr]);
        }
        i += hdr + len;
    }
    None
}

#[test]
fn keygen_makes_delta_chats_shape() {
    let (a, b) = keys();
    assert_eq!(a.fpr.len(), 40);
    assert!(a.fpr.chars().all(|c| c.is_ascii_digit() || c.is_ascii_uppercase()));
    let info = openpgp::info(&a.public).unwrap();
    assert_eq!(info.fpr, a.fpr);
    assert_eq!(info.userids, ["Ann <ann@example.org>"]);
    assert_eq!(info.algo, "ed25519");
    assert!(!info.secret);
    assert_eq!(info.subkeys.len(), 1);
    assert_eq!(info.subkeys[0].algo, "cv25519");
    assert_eq!(info.subkeys[0].usage, ["encrypt"]);
    assert!(info.created > 1_700_000_000);
    let secret = openpgp::info(&a.secret).unwrap();
    assert!(secret.secret);
    assert_eq!(secret.fpr, a.fpr, "a secret key reads as its public half");
    assert_eq!(openpgp::info(&b.public).unwrap().userids, ["<bob@example.net>"], "no name: Delta Chat's <addr>");
    assert_ne!(a.fpr, b.fpr);
    assert_eq!(openpgp::fingerprint(&a.secret).unwrap(), a.fpr);
}

#[test]
fn keygen_refuses_what_breaks_a_user_id() {
    for (name, addr) in [("", ""), ("A<b", "a@b"), ("Ann", "a>b"), ("An\nn", "a@b"), (" Ann", "a@b"), ("Ann", "a@b\r")] {
        assert_eq!(openpgp::keygen(name, addr).unwrap_err(), Error::Arg, "{name:?} {addr:?}");
    }
}

#[test]
fn fingerprints_of_known_keys() {
    assert_eq!(openpgp::fingerprint(BOB).unwrap(), "D1A66E1A23B182C9980F788CFBFCC82A015E7330");
    // Alice's: SHA-1 over 0x99, the two-byte length and the key packet's body.
    let bin = openpgp::dearmor(ALICE).unwrap();
    let (len, body) = match bin[1] {
        l @ 0..=191 if bin[0] & 0x40 != 0 => (l as usize, 2),
        _ if bin[0] & 0x40 == 0 && bin[0] & 3 == 1 => (u16::from_be_bytes([bin[1], bin[2]]) as usize, 3),
        _ if bin[0] & 0x40 == 0 && bin[0] & 3 == 0 => (bin[1] as usize, 2),
        other => panic!("unexpected header {:#x} {other}", bin[0]),
    };
    let mut pre = vec![0x99, (len >> 8) as u8, len as u8];
    pre.extend_from_slice(&bin[body..body + len]);
    let want: String = <sha1::Sha1 as sha1::Digest>::digest(&pre)
        .iter()
        .map(|b| format!("{b:02X}"))
        .collect();
    assert_eq!(openpgp::fingerprint(ALICE).unwrap(), want);
    assert_eq!(openpgp::fingerprint(&bin).unwrap(), want, "binary and armored read alike");
    assert_eq!(openpgp::fingerprint(b"not a key").unwrap_err(), Error::Key);
    assert_eq!(openpgp::fingerprint(b"").unwrap_err(), Error::Key);
}

#[test]
fn armor_round_trips_with_the_right_block_type() {
    let (a, _) = keys();
    let pubtext = openpgp::armor(&a.public).unwrap();
    assert!(pubtext.starts_with("-----BEGIN PGP PUBLIC KEY BLOCK-----"), "{pubtext}");
    assert_eq!(openpgp::dearmor(pubtext.as_bytes()).unwrap(), a.public);
    let sectext = openpgp::armor(&a.secret).unwrap();
    assert!(sectext.starts_with("-----BEGIN PGP PRIVATE KEY BLOCK-----"));
    assert_eq!(openpgp::dearmor(sectext.as_bytes()).unwrap(), *a.secret);
    let msg = openpgp::encrypt(b"x", &[&a.public], None, false).unwrap();
    let msgtext = openpgp::armor(&msg).unwrap();
    assert!(msgtext.starts_with("-----BEGIN PGP MESSAGE-----"));
    assert_eq!(openpgp::dearmor(msgtext.as_bytes()).unwrap(), msg);
    let sig = openpgp::sign(b"x", &a.secret, b"").unwrap();
    assert!(openpgp::armor(&sig).unwrap().starts_with("-----BEGIN PGP SIGNATURE-----"));
    assert_eq!(openpgp::armor(b"").unwrap_err(), Error::Message);
    assert_eq!(openpgp::armor(b"plain text").unwrap_err(), Error::Message);
    assert_eq!(openpgp::dearmor(b"no armor here").unwrap_err(), Error::Message);
    assert_eq!(openpgp::dearmor(b"").unwrap_err(), Error::Message);
}

#[test]
fn signed_and_encrypted_round_trip() {
    let (a, b) = keys();
    let msg = openpgp::encrypt(b"hello bob", &[&b.public, &a.public], Some((&a.secret, b"")), true).unwrap();
    assert_eq!(seipd_version(&msg), Some(2), "both keys advertise SEIPDv2");
    for reader in [&b.secret, &a.secret] {
        let d = openpgp::decrypt(&msg, reader, b"", &[&b.public, &a.public], 0).unwrap();
        assert_eq!(&*d.plain, b"hello bob");
        assert_eq!(d.signed_by, a.fpr);
        assert!(d.valid);
    }
    // Armored reads as binary does.
    let text = openpgp::armor(&msg).unwrap();
    assert!(openpgp::decrypt(text.as_bytes(), &b.secret, b"", &[&a.public], 0).unwrap().valid);
    // Not knowing the signer: no signer at all, never the issuer the
    // signature claims (review of 2026-11-17: callers took it for proof).
    let d = openpgp::decrypt(&msg, &b.secret, b"", &[], 0).unwrap();
    assert_eq!((d.signed_by.as_str(), d.valid), ("", false));
    let d = openpgp::decrypt(&msg, &b.secret, b"", &[&b.public], 0).unwrap();
    assert_eq!((d.signed_by.as_str(), d.valid), ("", false), "a wrong verifying key");
}

#[test]
fn compression_and_signature_as_asked() {
    let (a, b) = keys();
    let plain = vec![b'a'; 4096];
    let packed = openpgp::encrypt(&plain, &[&b.public], Some((&a.secret, b"")), true).unwrap();
    let loose = openpgp::encrypt(&plain, &[&b.public], Some((&a.secret, b"")), false).unwrap();
    assert!(packed.len() + 1000 < loose.len(), "ZLIB shrinks 4 KiB of one byte: {} vs {}", packed.len(), loose.len());
    let unsigned = openpgp::encrypt(b"hi", &[&b.public], None, false).unwrap();
    let d = openpgp::decrypt(&unsigned, &b.secret, b"", &[&a.public], 0).unwrap();
    assert_eq!((d.plain.as_slice(), d.signed_by.as_str(), d.valid), (&b"hi"[..], "", false));
    // rPGP itself sees the layers: decrypted, the compressed one first.
    let key = pgp::composed::SignedSecretKey::from_bytes(&b.secret[..]).unwrap();
    let m = Message::from_bytes(&packed[..]).unwrap().decrypt(&"".into(), &key).unwrap();
    assert!(m.is_compressed());
    let m = Message::from_bytes(&loose[..]).unwrap().decrypt(&"".into(), &key).unwrap();
    assert!(m.is_signed());
}

#[test]
fn seipd_v1_for_a_key_without_v2() {
    use pgp::composed::{EncryptionCaps, KeyType, SecretKeyParamsBuilder, SubkeyParamsBuilder};
    use pgp::crypto::ecc_curve::ECCCurve;
    use pgp::ser::Serialize;
    let (a, b) = keys();
    let old = SecretKeyParamsBuilder::default()
        .key_type(KeyType::Ed25519Legacy)
        .can_certify(true)
        .can_sign(true)
        .primary_user_id("<old@example.com>".into())
        .subkey(
            SubkeyParamsBuilder::default()
                .key_type(KeyType::ECDH(ECCCurve::Curve25519Legacy))
                .can_encrypt(EncryptionCaps::All)
                .build()
                .unwrap(),
        )
        .build()
        .unwrap()
        .generate(&mut rand::rand_core::UnwrapErr(rand::rngs::SysRng))
        .unwrap();
    let old_secret = old.to_bytes().unwrap();
    let old_public = old.to_public_key().to_bytes().unwrap();
    let msg = openpgp::encrypt(b"v1", &[&b.public, &old_public], Some((&a.secret, b"")), true).unwrap();
    assert_eq!(seipd_version(&msg), Some(1), "one recipient without SEIPDv2: all get v1");
    for reader in [&b.secret[..], &old_secret[..]] {
        let d = openpgp::decrypt(&msg, reader, b"", &[&a.public], 0).unwrap();
        assert_eq!((d.plain.as_slice(), d.valid), (&b"v1"[..], true));
    }
}

#[test]
fn encrypt_and_decrypt_refuse_cleanly() {
    let (a, b) = keys();
    assert_eq!(openpgp::encrypt(b"x", &[], None, true).unwrap_err(), Error::Arg);
    assert_eq!(openpgp::encrypt(b"x", &[b"junk"], None, true).unwrap_err(), Error::Key);
    assert_eq!(openpgp::encrypt(b"x", &[&b.public], Some((&b.public, b"")), true).unwrap_err(), Error::Key, "a public key cannot sign");
    // Bob's draft certificate is RSA with an encryption subkey: it works.
    assert!(openpgp::encrypt(b"x", &[BOB], None, true).is_ok());
    let msg = openpgp::encrypt(b"for bob", &[&b.public], None, true).unwrap();
    assert_eq!(openpgp::decrypt(&msg, &a.secret, b"", &[], 0).unwrap_err(), Error::Decrypt, "not to ann");
    assert_eq!(openpgp::decrypt(&msg, &b.public, b"", &[], 0).unwrap_err(), Error::Key);
    assert_eq!(openpgp::decrypt(b"junk", &b.secret, b"", &[], 0).unwrap_err(), Error::Message);
    assert_eq!(openpgp::decrypt(&msg, &b.secret, b"", &[], MAX_PLAIN + 1).unwrap_err(), Error::Arg);
    let sig = openpgp::sign(b"x", &a.secret, b"").unwrap();
    assert_eq!(openpgp::decrypt(&sig, &b.secret, b"", &[], 0).unwrap_err(), Error::Message, "not an encrypted message");
    // A flipped byte anywhere in the encrypted data: refused, nothing out.
    for at in [msg.len() - 1, msg.len() - 20, msg.len() / 2] {
        let mut bad = msg.clone();
        bad[at] ^= 0x01;
        let e = openpgp::decrypt(&bad, &b.secret, b"", &[], 0).unwrap_err();
        assert!(matches!(e, Error::Decrypt | Error::Message), "{at}: {e:?}");
    }
}

#[test]
fn a_mebibyte_round_trips() {
    let (a, b) = keys();
    let plain: Vec<u8> = (0..1 << 20).map(|i: u32| (i.wrapping_mul(2654435761) >> 13) as u8).collect();
    let t = Instant::now();
    let msg = openpgp::encrypt(&plain, &[&b.public], Some((&a.secret, b"")), true).unwrap();
    let d = openpgp::decrypt(&msg, &b.secret, b"", &[&a.public], 0).unwrap();
    eprintln!("1 MiB signed, encrypted and back: {:?}", t.elapsed());
    assert!(d.valid);
    assert_eq!(*d.plain, plain);
}

#[test]
fn interop_messages_decrypt() {
    let d = openpgp::decrypt(LEGACY_MSG, LEGACY_TSK, b"", &[], 0).unwrap();
    assert_eq!(&*d.plain, b"hello world\n");
    let d = openpgp::symmetric_decrypt(SYM_MSG, b"password", &[], 0).unwrap();
    assert_eq!(&*d.plain, b"hello world");
    assert_eq!(openpgp::symmetric_decrypt(SYM_MSG, b"Password", &[], 0).unwrap_err(), Error::Decrypt);
}

#[test]
fn detached_signatures() {
    let (a, b) = keys();
    let sig = openpgp::sign(b"data", &a.secret, b"").unwrap();
    assert!(openpgp::verify(b"data", &sig, &a.public).unwrap());
    assert!(openpgp::verify(b"data", openpgp::armor(&sig).unwrap().as_bytes(), &a.public).unwrap());
    assert!(!openpgp::verify(b"date", &sig, &a.public).unwrap());
    assert!(!openpgp::verify(b"data", &sig, &b.public).unwrap());
    assert_eq!(openpgp::verify(b"data", b"junk", &a.public).unwrap_err(), Error::Message);
    assert_eq!(openpgp::verify(b"data", &sig, b"junk").unwrap_err(), Error::Key);
    assert_eq!(openpgp::sign(b"data", &a.public, b"").unwrap_err(), Error::Key);
}

#[test]
fn symmetric_messages_for_securejoin() {
    let (a, b) = keys();
    let msg = openpgp::symmetric_encrypt(b"vc-request-pubkey", b"auth-token", Some((&a.secret, b""))).unwrap();
    assert_eq!(seipd_version(&msg), Some(2), "chatmail's shape: SEIPDv2");
    let d = openpgp::symmetric_decrypt(&msg, b"auth-token", &[&b.public, &a.public], 0).unwrap();
    assert_eq!((d.plain.as_slice(), d.signed_by.as_str(), d.valid), (&b"vc-request-pubkey"[..], a.fpr.as_str(), true));
    let d = openpgp::symmetric_decrypt(&msg, b"auth-token", &[], 0).unwrap();
    assert_eq!((d.signed_by.as_str(), d.valid), ("", false), "unverified: no signer");
    let plain = openpgp::symmetric_encrypt(b"x", b"pw", None).unwrap();
    let d = openpgp::symmetric_decrypt(&plain, b"pw", &[&a.public], 0).unwrap();
    assert_eq!((d.plain.as_slice(), d.signed_by.as_str(), d.valid), (&b"x"[..], "", false));
    assert_eq!(openpgp::symmetric_decrypt(&msg, b"wrong", &[], 0).unwrap_err(), Error::Decrypt);
    assert_eq!(openpgp::symmetric_encrypt(b"x", b"", None).unwrap_err(), Error::Arg);
    assert_eq!(openpgp::symmetric_decrypt(b"junk", b"pw", &[], 0).unwrap_err(), Error::Message);
    // A public-key message does not open with a passphrase.
    let pk = openpgp::encrypt(b"x", &[&b.public], None, false).unwrap();
    assert_eq!(openpgp::symmetric_decrypt(&pk, b"pw", &[], 0).unwrap_err(), Error::Decrypt);
}

#[test]
fn secret_key_backup() {
    let (a, _) = keys();
    let code = b"TWNK-KD5Y-MT3T-E1GS-DRDB-KVTW";
    let blob = openpgp::secret_encrypt(&a.secret, code).unwrap();
    assert_eq!(seipd_version(&blob), Some(1), "RFC 4880's shape for XEP-0373");
    assert_eq!(*openpgp::secret_decrypt(&blob, code).unwrap(), *a.secret);
    assert_eq!(openpgp::secret_decrypt(&blob, b"TWNK-KD5Y-MT3T-E1GS-DRDB-KVTX").unwrap_err(), Error::Decrypt);
    assert_eq!(openpgp::secret_encrypt(&a.public, code).unwrap_err(), Error::Key);
    assert_eq!(openpgp::secret_encrypt(&a.secret, b"").unwrap_err(), Error::Arg);
    let not_a_key = openpgp::symmetric_encrypt(b"hello", code, None).unwrap();
    assert_eq!(openpgp::secret_decrypt(&not_a_key, code).unwrap_err(), Error::Key);
    // The armored backup (as XEP-0373 carries it, base64 aside) reads too.
    let text = openpgp::armor(&blob).unwrap();
    assert_eq!(*openpgp::secret_decrypt(text.as_bytes(), code).unwrap(), *a.secret);
}

#[test]
fn protected_keys_want_their_passphrase() {
    use pgp::composed::{EncryptionCaps, KeyType, SecretKeyParamsBuilder, SubkeyParamsBuilder};
    use pgp::crypto::ecc_curve::ECCCurve;
    use pgp::ser::Serialize;
    let key = SecretKeyParamsBuilder::default()
        .key_type(KeyType::Ed25519Legacy)
        .can_certify(true)
        .can_sign(true)
        .primary_user_id("<locked@example.com>".into())
        .passphrase(Some("sesame".into()))
        .subkey(
            SubkeyParamsBuilder::default()
                .key_type(KeyType::ECDH(ECCCurve::Curve25519Legacy))
                .can_encrypt(EncryptionCaps::All)
                .passphrase(Some("sesame".into()))
                .build()
                .unwrap(),
        )
        .build()
        .unwrap()
        .generate(&mut rand::rand_core::UnwrapErr(rand::rngs::SysRng))
        .unwrap();
    let secret = key.to_bytes().unwrap();
    let public = key.to_public_key().to_bytes().unwrap();
    assert_eq!(openpgp::sign(b"x", &secret, b"").unwrap_err(), Error::Passphrase);
    assert_eq!(openpgp::sign(b"x", &secret, b"wrong").unwrap_err(), Error::Passphrase);
    let sig = openpgp::sign(b"x", &secret, b"sesame").unwrap();
    assert!(openpgp::verify(b"x", &sig, &public).unwrap());
    let msg = openpgp::encrypt(b"locked", &[&public], Some((&secret, b"sesame")), true).unwrap();
    assert_eq!(openpgp::decrypt(&msg, &secret, b"nope", &[], 0).unwrap_err(), Error::Passphrase);
    let d = openpgp::decrypt(&msg, &secret, b"sesame", &[&public], 0).unwrap();
    assert_eq!((d.plain.as_slice(), d.valid), (&b"locked"[..], true));
    assert_eq!(
        openpgp::symmetric_encrypt(b"x", b"pw", Some((&secret, b"no"))).unwrap_err(),
        Error::Passphrase
    );
}

#[test]
fn an_unverified_signature_names_no_signer() {
    // Signed by ann; bob verifies against carol's key, an unrelated one, and
    // against nothing: either way no fingerprint comes back, ann's least.
    let (a, b) = keys();
    let carol = openpgp::keygen("", "carol@example.com").unwrap();
    let msg = openpgp::encrypt(b"claims ann", &[&b.public], Some((&a.secret, b"")), true).unwrap();
    for verify in [&[][..], &[&carol.public[..]][..], &[&b.public[..], &carol.public[..]][..]] {
        let d = openpgp::decrypt(&msg, &b.secret, b"", verify, 0).unwrap();
        assert_eq!(&*d.plain, b"claims ann");
        assert_eq!((d.signed_by.as_str(), d.valid), ("", false), "{} keys", verify.len());
    }
    let sym = openpgp::symmetric_encrypt(b"x", b"pw", Some((&a.secret, b""))).unwrap();
    let d = openpgp::symmetric_decrypt(&sym, b"pw", &[&carol.public], 0).unwrap();
    assert_eq!((d.signed_by.as_str(), d.valid), ("", false));
}

#[test]
fn a_bad_verifying_key_beside_a_good_one_is_skipped() {
    let (a, b) = keys();
    let msg = openpgp::encrypt(b"hi", &[&b.public], Some((&a.secret, b"")), true).unwrap();
    let d = openpgp::decrypt(&msg, &b.secret, b"", &[b"junk", &a.public, b""], 0).unwrap();
    assert_eq!((d.plain.as_slice(), d.signed_by.as_str(), d.valid), (&b"hi"[..], a.fpr.as_str(), true));
    assert_eq!(d.skipped, [0, 2]);
    // Only bad keys: decrypted all the same, unverified, both reported.
    let d = openpgp::decrypt(&msg, &b.secret, b"", &[b"junk", b"also junk"], 0).unwrap();
    assert_eq!((d.signed_by.as_str(), d.valid, d.skipped.as_slice()), ("", false, &[0usize, 1][..]));
    let sym = openpgp::symmetric_encrypt(b"x", b"pw", Some((&a.secret, b""))).unwrap();
    let d = openpgp::symmetric_decrypt(&sym, b"pw", &[b"junk", &a.public], 0).unwrap();
    assert_eq!((d.valid, d.skipped.as_slice()), (true, &[0usize][..]));
}

#[test]
fn a_zip_bomb_stops_at_the_limit() {
    let (a, b) = keys();
    // 2 MiB of zeros: a few KiB once ZLIB-compressed.
    let zeros = vec![0u8; 2 << 20];
    let bomb = openpgp::encrypt(&zeros, &[&b.public], Some((&a.secret, b"")), true).unwrap();
    assert!(bomb.len() < 16 << 10, "{} bytes", bomb.len());
    assert_eq!(openpgp::decrypt(&bomb, &b.secret, b"", &[], 1 << 20).unwrap_err(), Error::Message);
    assert_eq!(openpgp::decrypt(&bomb, &b.secret, b"", &[], (2 << 20) - 1).unwrap_err(), Error::Message);
    assert_eq!(openpgp::decrypt(&bomb, &b.secret, b"", &[], 2 << 20).unwrap().plain.len(), 2 << 20, "exactly the limit passes");
    let sym = openpgp::symmetric_encrypt(&zeros, b"pw", None).unwrap();
    assert_eq!(openpgp::symmetric_decrypt(&sym, b"pw", &[], 1 << 20).unwrap_err(), Error::Message);
    assert_eq!(DEFAULT_PLAIN, 64 << 20);
}

#[test]
fn the_default_limit_is_64_mib() {
    let (_, b) = keys();
    let zeros = vec![0u8; DEFAULT_PLAIN + 1];
    let bomb = openpgp::encrypt(&zeros, &[&b.public], None, true).unwrap();
    assert!(bomb.len() < 1 << 20, "{} bytes of ciphertext", bomb.len());
    assert_eq!(openpgp::decrypt(&bomb, &b.secret, b"", &[], 0).unwrap_err(), Error::Message);
}

/// Bob's signed words to Ann, taken out by her and encrypted anew to Carol:
/// the signature is genuine, and names Ann as its recipient (RFC 9580
/// 5.2.3.36). For Carol it is no signature; one that names nobody is.
#[test]
fn a_signature_made_for_somebody_else_does_not_count() {
    use pgp::composed::{MessageBuilder, SignedPublicKey, SignedSecretKey, SubpacketConfig};
    use pgp::crypto::{hash::HashAlgorithm, sym::SymmetricKeyAlgorithm};
    use pgp::packet::{Subpacket, SubpacketData};
    use pgp::types::{KeyDetails, Password, Timestamp};
    let (ann, bob) = keys();
    let carol = openpgp::keygen("Carol", "carol@example.org").unwrap();
    let bob_key = SignedSecretKey::from_bytes(&bob.secret[..]).unwrap();
    let ann_pub = SignedPublicKey::from_bytes(&ann.public[..]).unwrap();
    let carol_pub = SignedPublicKey::from_bytes(&carol.public[..]).unwrap();
    let made = |named: Vec<pgp::types::Fingerprint>| {
        let mut hashed = vec![Subpacket::regular(SubpacketData::SignatureCreationTime(Timestamp::now())).unwrap()];
        for f in named {
            hashed.push(Subpacket::regular(SubpacketData::IntendedRecipientFingerprint(f)).unwrap());
        }
        hashed.push(Subpacket::regular(SubpacketData::IssuerFingerprint(bob_key.fingerprint())).unwrap());
        let mut rng = rand::rand_core::UnwrapErr(rand::rngs::SysRng);
        let mut m = MessageBuilder::from_bytes("", b"hello ann".to_vec())
            .seipd_v1(&mut rng, SymmetricKeyAlgorithm::AES256);
        m.encrypt_to_key(&mut rng, &carol_pub.public_subkeys[0]).unwrap();
        m.sign_with_subpackets(
            &bob_key.primary_key,
            Password::empty(),
            HashAlgorithm::Sha512,
            SubpacketConfig::UserDefined { hashed, unhashed: vec![] },
        );
        openpgp::decrypt(&m.to_vec(&mut rng).unwrap(), &carol.secret, b"", &[&bob.public], 0).unwrap()
    };
    let d = made(vec![ann_pub.fingerprint()]);
    assert_eq!((&d.plain[..], d.valid, d.signed_by.as_str()), (&b"hello ann"[..], false, ""));
    assert!(made(vec![ann_pub.fingerprint(), carol_pub.fingerprint()]).valid);
    assert!(made(vec![]).valid);
}
