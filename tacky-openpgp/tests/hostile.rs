//! What a stranger's key or message may do and cost (src/lib.rs' header):
//! every limit reached and refused, a revoked key and subkey, other people's
//! certifications, weak hashes and the secret keys this crate never takes.

use std::num::NonZero;
use std::time::{Duration, Instant};

use pgp::composed::{
    Deserializable, DetachedSignature, EncryptionCaps, KeyType, MessageBuilder, SecretKeyParamsBuilder,
    SignedPublicKey, SignedSecretKey, SubkeyParamsBuilder,
};
use pgp::crypto::ecc_curve::ECCCurve;
use pgp::crypto::hash::HashAlgorithm;
use pgp::crypto::sym::SymmetricKeyAlgorithm;
use pgp::packet::{
    PacketTrait, PublicKeyEncryptedSessionKey, Signature, SignatureConfig, SignatureType, Subpacket, SubpacketData,
    SymEncryptedProtectedData,
};
use pgp::ser::Serialize;
use pgp::types::{ExpirationDuration, KeyDetails, Password, StringToKey, Tag, Timestamp};
use rand_core::OsRng;
use tacky_openpgp::{self as openpgp, Error, MAX_ESKS, MAX_KEY, MAX_KEY_PARTS, MAX_SIGNATURES};

fn rng() -> OsRng {
    OsRng
}

fn secret_of(k: &openpgp::Keypair) -> SignedSecretKey {
    SignedSecretKey::from_bytes(&k.secret[..]).unwrap()
}

fn public_of(k: &openpgp::Keypair) -> SignedPublicKey {
    SignedPublicKey::from_bytes(&k.public[..]).unwrap()
}

/// A signature config of `by`'s, made `at`, naming its issuer.
fn config(by: &SignedSecretKey, typ: SignatureType, at: u32) -> SignatureConfig {
    let mut c = SignatureConfig::from_key(&mut rng(), &by.primary_key, typ).unwrap();
    c.hashed_subpackets = vec![
        Subpacket::regular(SubpacketData::SignatureCreationTime(Timestamp::from_secs(at))).unwrap(),
        Subpacket::regular(SubpacketData::IssuerFingerprint(by.fingerprint())).unwrap(),
    ];
    c
}

/// `packets` as the inside of a SEIPDv1 message to `to`.
fn seal(packets: &[u8], to: &openpgp::Keypair) -> Vec<u8> {
    let alg = SymmetricKeyAlgorithm::AES128;
    let key = alg.new_session_key(&mut rng());
    let sub = &public_of(to).public_subkeys[0];
    let mut out = Vec::new();
    PublicKeyEncryptedSessionKey::from_session_key_v3(&mut rng(), &key, alg, &sub.key, true)
        .unwrap()
        .to_writer_with_header(&mut out)
        .unwrap();
    SymEncryptedProtectedData::encrypt_seipdv1(&mut rng(), alg, key.as_ref(), packets)
        .unwrap()
        .to_writer_with_header(&mut out)
        .unwrap();
    out
}

/// A new-format packet.
fn packet(tag: u8, body: &[u8]) -> Vec<u8> {
    let mut out = vec![0xc0 | tag, 255];
    out.extend_from_slice(&(body.len() as u32).to_be_bytes());
    out.extend_from_slice(body);
    out
}

fn literal(text: &[u8]) -> Vec<u8> {
    packet(11, &[b"b\0\0\0\0\0", text].concat())
}

/// A compressed packet of no compression (algorithm 0).
fn stored(inner: &[u8]) -> Vec<u8> {
    packet(8, &[&[0], inner].concat())
}

fn quick<T>(what: &str, f: impl FnOnce() -> T) -> T {
    let t = Instant::now();
    let r = f();
    let took = t.elapsed();
    eprintln!("{what}: {took:?}");
    // Room for an unoptimised build on a loaded machine; what it guards
    // against takes minutes.
    assert!(took < Duration::from_secs(5), "{what} took {took:?}");
    r
}

#[test]
fn a_message_of_many_signatures_is_refused_before_it_is_hashed() {
    let a = openpgp::keygen("", "ann@example.org").unwrap();
    let sk = secret_of(&a);
    let text = vec![b'x'; 1 << 20];
    let signed = |n: usize| {
        let mut m = MessageBuilder::from_bytes("", text.clone());
        for _ in 0..n {
            m.sign(&sk.primary_key, Password::empty(), HashAlgorithm::Sha256);
        }
        seal(&m.to_vec(&mut rng()).unwrap(), &a)
    };
    let d = openpgp::decrypt(&signed(MAX_SIGNATURES), &a.secret, b"", &[&a.public], 0).unwrap();
    assert!(d.valid);
    let over = signed(MAX_SIGNATURES + 1);
    assert_eq!(openpgp::decrypt(&over, &a.secret, b"", &[&a.public], 0).unwrap_err(), Error::Message);
    // Thousands of one-pass signatures ahead of the text, bytes each.
    let ops = packet(4, &[3, 0, 8, 22, 1, 2, 3, 4, 5, 6, 7, 8, 0]);
    let flood = seal(&[ops.repeat(20_000), literal(&text)].concat(), &a);
    quick("20000 signatures over 1 MiB", || {
        assert_eq!(openpgp::decrypt(&flood, &a.secret, b"", &[&a.public], 0).unwrap_err(), Error::Message);
    });
}

#[test]
fn a_message_of_many_recipients_is_refused_over_the_limit() {
    let a = openpgp::keygen("", "ann@example.org").unwrap();
    let b = openpgp::keygen("", "bob@example.org").unwrap();
    // Anonymous ones to someone else first: each is tried with our key.
    let esk = |to: &openpgp::Keypair| {
        let sub = &public_of(to).public_subkeys[0];
        let key = SymmetricKeyAlgorithm::AES128.new_session_key(&mut rng());
        let mut out = Vec::new();
        PublicKeyEncryptedSessionKey::from_session_key_v3(&mut rng(), &key, SymmetricKeyAlgorithm::AES128, &sub.key, true)
            .unwrap()
            .to_writer_with_header(&mut out)
            .unwrap();
        out
    };
    let other = esk(&b);
    let mine = seal(&literal(b"hi"), &a);
    let many = [other.repeat(MAX_ESKS - 1), mine.clone()].concat();
    quick("a message to 1024", || {
        assert_eq!(&openpgp::decrypt(&many, &a.secret, b"", &[], 0).unwrap().plain[..], b"hi");
    });
    let over = [other.repeat(MAX_ESKS), mine].concat();
    assert_eq!(openpgp::decrypt(&over, &a.secret, b"", &[], 0).unwrap_err(), Error::Message);
}

#[test]
fn compressed_packets_nest_once() {
    let a = openpgp::keygen("", "ann@example.org").unwrap();
    let open = |inner: Vec<u8>| openpgp::decrypt(&seal(&inner, &a), &a.secret, b"", &[], 0).map(|d| d.plain.to_vec());
    assert_eq!(open(literal(b"hi")).unwrap(), b"hi");
    assert_eq!(open(stored(&literal(b"hi"))).unwrap(), b"hi");
    assert_eq!(open(stored(&stored(&literal(b"hi")))).unwrap(), b"hi");
    assert_eq!(open(stored(&stored(&stored(&literal(b"hi"))))).unwrap_err(), Error::Message);
    let mut deep = literal(b"hi");
    for _ in 0..2_000 {
        deep = stored(&deep);
    }
    quick("2000 compressed packets deep", || assert_eq!(open(deep).unwrap_err(), Error::Message));
    // An encrypted message inside an encrypted one is not text.
    assert_eq!(open(seal(&literal(b"hi"), &a)).unwrap_err(), Error::Message);
}

#[test]
fn a_passphrase_message_may_not_ask_for_gigabytes() {
    let sealed = |t: u8, m_enc: u8| {
        let mut m = MessageBuilder::from_bytes("", &b"x"[..]).seipd_v1(&mut rng(), SymmetricKeyAlgorithm::AES128);
        m.encrypt_with_password(StringToKey::new_argon2(&mut rng(), 1, 1, 10), &Password::from("pw")).unwrap();
        let mut out = m.to_vec(&mut rng()).unwrap();
        // The S2K is the SKESK's third byte on: type 4, salt 16, t, p, m.
        let at = out.windows(2).position(|w| w == [7, 4]).unwrap() + 1;
        assert_eq!(out[at + 17..at + 20], [1, 1, 10]);
        (out[at + 17], out[at + 19]) = (t, m_enc);
        out
    };
    let own = sealed(1, 10);
    assert_eq!(&openpgp::symmetric_decrypt(&own, b"pw", &[], 0).unwrap().plain[..], b"x");
    quick("Argon2 with 2 TiB", || {
        assert_eq!(openpgp::symmetric_decrypt(&sealed(1, 31), b"pw", &[], 0).unwrap_err(), Error::Message);
    });
    assert_eq!(openpgp::symmetric_decrypt(&sealed(200, 10), b"pw", &[], 0).unwrap_err(), Error::Message);
}

#[test]
fn a_key_over_the_limits_is_refused() {
    let a = openpgp::keygen("Ann", "ann@example.org").unwrap();
    let mut big = a.public.clone();
    big.extend(packet(13, &vec![b'u'; MAX_KEY]));
    assert_eq!(openpgp::fingerprint(&big).unwrap_err(), Error::Key);
    let sk = secret_of(&a);
    let user = &sk.details.users[0];
    let sig = config(&sk, SignatureType::CertGeneric, 1_800_000_000)
        .sign_certification(&sk.primary_key, sk.primary_key.public_key(), &Password::empty(), Tag::UserId, &user.id)
        .unwrap();
    let with = |n: usize| {
        let mut k = public_of(&a);
        k.details.users[0].signatures = vec![sig.clone(); n];
        k.to_bytes().unwrap()
    };
    quick("a key of 1000 signatures", || openpgp::minimal(&with(1_000)).unwrap());
    assert_eq!(openpgp::minimal(&with(MAX_KEY_PARTS + 1)).unwrap_err(), Error::Key);
}

#[test]
fn a_key_keeps_only_what_its_holder_signed_last() {
    let a = openpgp::keygen("Ann", "ann@example.org").unwrap();
    let b = openpgp::keygen("Bob", "bob@example.org").unwrap();
    let (sk, other) = (secret_of(&a), secret_of(&b));
    let mut k = public_of(&a);
    let id = k.details.users[0].id.clone();
    let cert = |by: &SignedSecretKey, at| -> Signature {
        config(by, SignatureType::CertGeneric, at)
            .sign_certification_third_party(&by.primary_key, &Password::empty(), &k.primary_key, Tag::UserId, &id)
            .unwrap()
    };
    let (theirs, newer) = (cert(&other, 1_900_000_000), cert(&sk, 1_900_000_001));
    // Another's certification beside our own: a GnuPG key signed at a
    // keysigning party. It read as no key at all.
    k.details.users[0].signatures.push(theirs);
    k.details.users[0].signatures.push(newer.clone());
    let bytes = k.to_bytes().unwrap();
    assert_eq!(openpgp::fingerprint(&bytes).unwrap(), a.fpr);
    let small = openpgp::minimal(&bytes).unwrap();
    let read = SignedPublicKey::from_bytes(&small[..]).unwrap();
    assert_eq!(read.details.users[0].signatures, [newer]);
    assert_eq!(openpgp::minimal(&small).unwrap(), small, "minimal once is minimal");
    // It still encrypts, and a user id nobody certified is gone.
    assert!(openpgp::encrypt(b"x", &[&small], None, true).is_ok());
    let mut forged = public_of(&a);
    forged.details.users[0].id = public_of(&b).details.users[0].id.clone();
    assert_eq!(openpgp::minimal(&forged.to_bytes().unwrap()).unwrap_err(), Error::Key);
}

#[test]
fn a_revoked_key_and_a_revoked_subkey_are_not_used() {
    let a = openpgp::keygen("Ann", "ann@example.org").unwrap();
    let b = openpgp::keygen("Bob", "bob@example.org").unwrap();
    let (sk, other) = (secret_of(&a), secret_of(&b));
    let msg = openpgp::encrypt(b"signed", &[&b.public], Some((&a.secret, b"")), true).unwrap();
    let mut revoked = public_of(&a);
    revoked.details.revocation_signatures.push(
        config(&sk, SignatureType::KeyRevocation, 1_900_000_000)
            .sign_key(&sk.primary_key, &Password::empty(), &revoked.primary_key)
            .unwrap(),
    );
    let bytes = revoked.to_bytes().unwrap();
    assert_eq!(openpgp::encrypt(b"x", &[&bytes], None, true).unwrap_err(), Error::Revoked);
    assert_eq!(openpgp::minimal(&bytes).unwrap_err(), Error::Revoked);
    assert_eq!(openpgp::fingerprint(&bytes).unwrap(), a.fpr, "it can still be told which key");
    let d = openpgp::decrypt(&msg, &b.secret, b"", &[&bytes], 0).unwrap();
    assert_eq!((d.valid, d.skipped), (false, vec![0]));
    // Somebody else's word does not revoke it.
    let mut claimed = public_of(&a);
    claimed.details.revocation_signatures.push(
        config(&other, SignatureType::KeyRevocation, 1_900_000_000)
            .sign_key(&other.primary_key, &Password::empty(), &claimed.primary_key)
            .unwrap(),
    );
    assert!(openpgp::minimal(&claimed.to_bytes().unwrap()).is_ok());
    let mut sub = public_of(&a);
    let r = config(&sk, SignatureType::SubkeyRevocation, 1_900_000_000)
        .sign_subkey_binding(&sk.primary_key, &sub.primary_key, &Password::empty(), &sub.public_subkeys[0].key)
        .unwrap();
    sub.public_subkeys[0].signatures.push(r);
    let bytes = sub.to_bytes().unwrap();
    assert_eq!(openpgp::info(&bytes).unwrap().subkeys, []);
    assert_eq!(openpgp::encrypt(b"x", &[&bytes], None, true).unwrap_err(), Error::Key);
}

#[test]
fn a_signature_by_a_broken_hash_counts_as_none() {
    let a = openpgp::keygen("", "ann@example.org").unwrap();
    let sk = secret_of(&a);
    for (hash, good) in [(HashAlgorithm::Sha256, true), (HashAlgorithm::Sha1, false), (HashAlgorithm::Md5, false)] {
        let mut m = MessageBuilder::from_bytes("", &b"text"[..]);
        m.sign(&sk.primary_key, Password::empty(), hash);
        let Ok(inner) = m.to_vec(&mut rng()) else { continue };
        let d = openpgp::decrypt(&seal(&inner, &a), &a.secret, b"", &[&a.public], 0).unwrap();
        assert_eq!((d.valid, d.signed_by.is_empty()), (good, !good), "{hash:?}");
    }
}

#[test]
fn an_rsa_secret_key_is_never_taken() {
    let made = SecretKeyParamsBuilder::default()
        .key_type(KeyType::Rsa(2048))
        .can_certify(true)
        .can_sign(true)
        .primary_user_id("Rsa <rsa@example.org>".into())
        .build()
        .unwrap()
        .generate(&mut rng())
        .unwrap();
    let secret = made.to_bytes().unwrap();
    assert_eq!(openpgp::sign(b"x", &secret, b"").unwrap_err(), Error::Key);
    assert_eq!(openpgp::decrypt(b"x", &secret, b"", &[], 0).unwrap_err(), Error::Key);
    assert_eq!(openpgp::secret_encrypt(&secret, b"code").unwrap_err(), Error::Key);
    // Nor out of another client's backup.
    let mut m = MessageBuilder::from_bytes("", secret).seipd_v1(&mut rng(), SymmetricKeyAlgorithm::AES256);
    m.encrypt_with_password(StringToKey::new_default(&mut rng()), &Password::from("code")).unwrap();
    let blob = m.to_vec(&mut rng()).unwrap();
    assert_eq!(openpgp::secret_decrypt(&blob, b"code").unwrap_err(), Error::Key);
    // Its public half is a peer's key like any other.
    let public = made.to_public_key().to_bytes().unwrap();
    assert_eq!(openpgp::info(&public).unwrap().algo, "rsa");
}

/// Every prefix of a key and of a message, and each with a byte changed: an
/// error or an answer, never a panic (the C ABI would answer INTERNAL).
#[test]
fn damaged_input_never_panics() {
    let a = openpgp::keygen("Ann", "ann@example.org").unwrap();
    let msg = openpgp::encrypt(b"text", &[&a.public], Some((&a.secret, b"")), true).unwrap();
    for (bytes, step) in [(&a.public, 7), (&msg, 11)] {
        for n in 0..bytes.len() {
            let _ = openpgp::minimal(&bytes[..n]);
            let _ = openpgp::decrypt(&bytes[..n], &a.secret, b"", &[&a.public], 1 << 20);
            if n % step == 0 {
                let mut bad = bytes.to_vec();
                for x in [0x00, 0xff, bad[n] ^ 0x80] {
                    bad[n] = x;
                    let _ = openpgp::minimal(&bad);
                    let _ = openpgp::decrypt(&bad, &a.secret, b"", &[&a.public], 1 << 20);
                }
            }
        }
    }
}

/// Keys GnuPG 2.4 made: a DSA one is not read at all; of an Ed25519 key with
/// an Elgamal, a Cv25519 and a DSA subkey what is of today is, and used.
#[test]
fn old_algorithms_are_left_out_unparsed() {
    let dsa = include_bytes!("openpgp/gnupg-dsa.pub");
    let mixed = include_bytes!("openpgp/gnupg-mixed.pub");
    assert_eq!(openpgp::fingerprint(dsa).unwrap_err(), Error::Key);
    assert_eq!(openpgp::minimal(dsa).unwrap_err(), Error::Key);
    let i = openpgp::info(mixed).unwrap();
    assert_eq!(i.subkeys.iter().map(|s| s.algo.as_str()).collect::<Vec<_>>(), ["cv25519"]);
    assert!(i.encrypts);
    assert!(openpgp::encrypt(b"x", &[mixed], None, true).is_ok());
    quick("1000 DSA keys refused", || (0..1000).for_each(|_| assert!(openpgp::minimal(dsa).is_err())));
}

/// A key of 2020, it and its subkey expiring so many days later.
fn aged(key_days: Option<u32>, sub_days: Option<u32>) -> openpgp::Keypair {
    use pgp::composed::{EncryptionCaps, SubkeyParamsBuilder};
    use pgp::crypto::ecc_curve::ECCCurve;
    use pgp::packet::KeyFlags;
    let old = Timestamp::from_secs(1_600_000_000);
    let mut sub = SubkeyParamsBuilder::default();
    sub.key_type(KeyType::ECDH(ECCCurve::Curve25519Legacy)).can_encrypt(EncryptionCaps::All).created_at(old);
    let mut k = SecretKeyParamsBuilder::default()
        .key_type(KeyType::Ed25519Legacy)
        .can_certify(true)
        .can_sign(true)
        .created_at(old)
        .primary_user_id("old".into())
        .subkey(sub.build().unwrap())
        .build()
        .unwrap()
        .generate(&mut rng())
        .unwrap();
    let with = |typ, days: Option<u32>, flags: Option<KeyFlags>| {
        let mut c = config(&k, typ, 1_600_000_000);
        if let Some(d) = days {
            let d = ExpirationDuration::from_secs(NonZero::new(d * 86_400).unwrap());
            c.hashed_subpackets.push(Subpacket::regular(SubpacketData::KeyExpirationTime(d)).unwrap());
        }
        if let Some(f) = flags {
            c.hashed_subpackets.push(Subpacket::regular(SubpacketData::KeyFlags(f)).unwrap());
        }
        c
    };
    let id = k.details.users[0].id.clone();
    let cert = with(SignatureType::CertPositive, key_days, None)
        .sign_certification(&k.primary_key, k.primary_key.public_key(), &Password::empty(), Tag::UserId, &id)
        .unwrap();
    let mut flags = KeyFlags::default();
    flags.set_encrypt_comms(true);
    let bind = with(SignatureType::SubkeyBinding, sub_days, Some(flags))
        .sign_subkey_binding(&k.primary_key, k.primary_key.public_key(), &Password::empty(), k.secret_subkeys[0].key.public_key())
        .unwrap();
    k.details.users[0].signatures = vec![cert];
    k.secret_subkeys[0].signatures = vec![bind];
    openpgp::Keypair {
        secret: k.to_bytes().unwrap().into(),
        public: k.to_public_key().to_bytes().unwrap(),
        fpr: format!("{:X}", k.fingerprint()),
    }
}

#[test]
fn an_expired_key_signs_and_receives_nothing() {
    let me = openpgp::keygen("", "me@example.org").unwrap();
    for (key, sub, signs, encrypts) in [(None, None, true, true), (Some(30), None, false, false), (None, Some(30), true, false)] {
        let k = aged(key, sub);
        let m = openpgp::encrypt(b"x", &[&me.public], Some((&k.secret, b"")), false).unwrap();
        let d = openpgp::decrypt(&m, &me.secret, b"", &[&k.public], 0).unwrap();
        assert_eq!(d.valid, signs, "{key:?} {sub:?}");
        assert_eq!(openpgp::info(&k.public).unwrap().encrypts, encrypts);
        assert_eq!(openpgp::encrypt(b"x", &[&k.public], None, false).is_ok(), encrypts);
    }
}

#[test]
fn a_signature_that_names_nobody_counts_as_none() {
    let a = openpgp::keygen("", "ann@example.org").unwrap();
    let sk = secret_of(&a);
    let at = Subpacket::regular(SubpacketData::SignatureCreationTime(Timestamp::now())).unwrap();
    let mut m = MessageBuilder::from_bytes("", &b"text"[..]);
    m.sign_with_subpackets(&sk.primary_key, Password::empty(), HashAlgorithm::Sha256,
        pgp::composed::SubpacketConfig::UserDefined { hashed: vec![at], unhashed: vec![] });
    let sealed = seal(&m.to_vec(&mut rng()).unwrap(), &a);
    let d = openpgp::decrypt(&sealed, &a.secret, b"", &[&a.public], 0).unwrap();
    assert_eq!((d.valid, &d.plain[..]), (false, &b"text"[..]));
}

/// rPGP 0.22 reads a session key packet of more than 8 KiB as several.
#[test]
fn a_session_key_packet_of_many_kilobytes_is_refused() {
    let a = openpgp::keygen("", "ann@example.org").unwrap();
    let good = seal(&literal(b"hi"), &a);
    let mut body = vec![3u8; 9000];
    body[1..9].fill(0);
    body[9] = 18;
    assert_eq!(openpgp::decrypt(&[packet(1, &body), good.clone()].concat(), &a.secret, b"", &[], 0).unwrap_err(), Error::Message);
    // Nor behind a packet that is passed over: private, unassigned, padding.
    for tag in [10, 21, 40, 59, 60, 63] {
        let skipped = packet(tag, b"PGP");
        let d = openpgp::decrypt(&[skipped.clone(), good.clone()].concat(), &a.secret, b"", &[], 0).unwrap();
        assert_eq!(&d.plain[..], b"hi", "{tag}");
        let m = [skipped, packet(1, &body), good.clone()].concat();
        assert_eq!(openpgp::decrypt(&m, &a.secret, b"", &[], 0).unwrap_err(), Error::Message, "{tag}");
        // What rPGP would take for the next packets, a message among them.
        let within = [&body[..8192], &good[..]].concat();
        let m = [packet(tag, b"PGP"), packet(1, &within)].concat();
        assert_eq!(openpgp::decrypt(&m, &a.secret, b"", &[], 0).unwrap_err(), Error::Message, "{tag}");
    }
}

/// A key as GnuPG often makes one: a primary that certifies alone, a signing
/// subkey, an encryption subkey. `signs`: the signing subkey is there.
fn certifying(signs: bool) -> openpgp::Keypair {
    let sub = |sign: bool| {
        let mut b = SubkeyParamsBuilder::default();
        if sign {
            b.key_type(KeyType::Ed25519Legacy).can_sign(true);
        } else {
            b.key_type(KeyType::ECDH(ECCCurve::Curve25519Legacy)).can_encrypt(EncryptionCaps::All);
        }
        b.build().unwrap()
    };
    let mut p = SecretKeyParamsBuilder::default();
    p.key_type(KeyType::Ed25519Legacy).can_certify(true).can_sign(false).primary_user_id("xmpp:gee@example.net".into());
    if signs {
        p.subkey(sub(true));
    }
    let key = p.subkey(sub(false)).build().unwrap().generate(&mut rng()).unwrap();
    openpgp::Keypair {
        secret: zeroize::Zeroizing::new(key.to_bytes().unwrap()),
        public: key.to_public_key().to_bytes().unwrap(),
        fpr: format!("{:X}", key.fingerprint()),
    }
}

/// The issuers a detached signature names.
fn issuers(sig: &[u8]) -> Vec<String> {
    let s = DetachedSignature::from_bytes(sig).unwrap();
    s.signature.issuer_fingerprint().iter().map(|f| format!("{f:X}")).collect()
}

#[test]
fn a_key_that_only_certifies_signs_with_its_subkey() {
    let (a, g) = (openpgp::keygen("", "ann@example.org").unwrap(), certifying(true));
    let sub = openpgp::info(&g.public).unwrap().subkeys.iter().find(|s| s.usage == ["sign"]).unwrap().fpr.clone();
    let sig = openpgp::sign(b"data", &g.secret, b"").unwrap();
    assert_eq!(issuers(&sig), [sub]);
    assert!(openpgp::verify(b"data", &sig, &g.public).unwrap());
    let sig = openpgp::sign(b"data", &a.secret, b"").unwrap();
    assert_eq!(issuers(&sig), [a.fpr.clone()]);
    let m = openpgp::encrypt(b"hi", &[&a.public], Some((&g.secret, b"")), false).unwrap();
    let d = openpgp::decrypt(&m, &a.secret, b"", &[&g.public], 0).unwrap();
    assert_eq!((d.valid, &d.signed_by), (true, &g.fpr));
    let m = openpgp::symmetric_encrypt(b"hi", b"code", Some((&g.secret, b""))).unwrap();
    assert!(openpgp::symmetric_decrypt(&m, b"code", &[&g.public], 0).unwrap().valid);
}

#[test]
fn a_key_that_may_not_sign_counts_for_no_message() {
    let (a, g) = (openpgp::keygen("", "ann@example.org").unwrap(), certifying(false));
    assert_eq!(openpgp::sign(b"data", &g.secret, b"").unwrap_err(), Error::Key);
    // What such a primary signs all the same is by nobody.
    let key = secret_of(&g);
    let mut m = MessageBuilder::from_bytes("", &b"text"[..]);
    m.sign(&key.primary_key, Password::empty(), HashAlgorithm::Sha256);
    let sealed = seal(&m.to_vec(&mut rng()).unwrap(), &a);
    let d = openpgp::decrypt(&sealed, &a.secret, b"", &[&g.public], 0).unwrap();
    assert_eq!((d.valid, &d.plain[..]), (false, &b"text"[..]));
}

#[test]
fn a_user_id_with_a_nul_is_not_cut_short() {
    let key = SecretKeyParamsBuilder::default()
        .key_type(KeyType::Ed25519Legacy)
        .can_certify(true)
        .can_sign(true)
        .primary_user_id("xmpp:bob@example.org\0 of eve".into())
        .build()
        .unwrap()
        .generate(&mut rng())
        .unwrap();
    let i = openpgp::info(&key.to_public_key().to_bytes().unwrap()).unwrap();
    assert_eq!(i.userids, ["xmpp:bob@example.org\u{fffd} of eve"]);
}

#[test]
fn a_damaged_armored_signature_is_an_error() {
    let a = openpgp::keygen("", "ann@example.org").unwrap();
    let armored = openpgp::armor(&openpgp::sign(b"data", &a.secret, b"").unwrap()).unwrap();
    assert!(openpgp::verify(b"data", armored.as_bytes(), &a.public).unwrap());
    let cut = armored.replace("END PGP SIGNATURE", "END PGP MESSAGE");
    assert_eq!(openpgp::verify(b"data", cut.as_bytes(), &a.public).unwrap_err(), Error::Message);
}
