//! tacky-olm against libolm: tests/fixtures/vectors.txt was written by
//! libolm 3.2.16 through python-olm (tests/client/fixtures/matrix/gen.py at
//! the repository's root, which says how; the same file is there), and
//! everything here goes through the C ABI alone but the reading of libolm's
//! pickles, which vodozemac's libolm importer does in the test build (the
//! library has no libolm-compat).
//!
//! What is held: the identity keys an account's pickle carries and the
//! one-time and fallback keys it lists; the account signs as libolm did; libolm's signatures verify; the Olm
//! transcript decrypts on both sides from the state libolm left (a pre-key
//! message accepted against a one-time key, which it spends, and against
//! the fallback key, which stays; normal messages, out of order, a
//! duplicate refused); the Megolm session key decrypts all ten messages at
//! their indices, its export at index 3 is libolm's byte for byte and
//! decrypts only from 3, the outbound session restored from libolm gives
//! libolm's session key at index 10 byte for byte and goes on encrypting.
//!
//! The SAS: vodozemac takes no ephemeral secret from outside, so its run
//! cannot be libolm's run replayed. Instead the SAS of the spec is written
//! out here over RustCrypto (X25519, HKDF-SHA256, HMAC-SHA256: the test's
//! dev-dependencies, not tacky-olm's code), shown first to give libolm's
//! bytes, emoji, decimals and both MACs from the private keys gen.py
//! recorded, and then to agree with a tacky-olm SAS that established
//! against libolm's party a: libolm's a, with its private key, and ours
//! derive the same bytes and MACs, so ours would have verified against
//! libolm. Two tacky-olm SAS agree in tests/ffi.rs.
//!
//! pickles.txt beside vectors.txt holds the same accounts and sessions as
//! vodozemac pickles (hex of the JSON `to_bytes` gives), for a Tcl suite to
//! load with `from_bytes`. `cargo test --test fixtures -- --ignored
//! write_pickles` writes it again (into tests/fixtures, and into each
//! directory TACKY_OLM_PICKLES_COPY names, colon-separated); the test
//! `pickles_are_current` fails when the checked-in file is not what the
//! conversion gives.

use std::collections::HashMap;
use std::ffi::{CString, c_char, c_int};
use std::ptr::null_mut;

use tacky_olm::ffi::*;
use vodozemac::megolm::{GroupSession, InboundGroupSession};
use vodozemac::olm::{Account, Session};

const VECTORS: &str = include_str!("fixtures/vectors.txt");
const PICKLES: &str = include_str!("fixtures/pickles.txt");

/// One line of vectors.txt: its kind, name and fields.
struct Vector {
    kind: String,
    name: String,
    fields: HashMap<String, String>,
}

impl Vector {
    fn get(&self, field: &str) -> &str {
        self.fields.get(field).unwrap_or_else(|| panic!("{} {} has no {field}", self.kind, self.name))
    }
    fn hex(&self, field: &str) -> Vec<u8> {
        unhex(self.get(field))
    }
}

fn unhex(hex: &str) -> Vec<u8> {
    (0..hex.len()).step_by(2).map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap()).collect()
}

fn vectors() -> Vec<Vector> {
    VECTORS
        .lines()
        .map(|line| {
            let mut words = line.split(' ');
            let (kind, name) = (words.next().unwrap().to_owned(), words.next().unwrap().to_owned());
            let fields = words.map(|w| w.split_once('=').map(|(k, v)| (k.to_owned(), v.to_owned())).unwrap()).collect();
            Vector { kind, name, fields }
        })
        .collect()
}

fn find<'a>(vectors: &'a [Vector], kind: &str, name: &str) -> &'a Vector {
    vectors.iter().find(|v| v.kind == kind && v.name == name).unwrap_or_else(|| panic!("no {kind} {name}"))
}

fn fetch(mut call: impl FnMut(*mut u8, usize, *mut usize) -> c_int) -> Result<Vec<u8>, c_int> {
    let mut len = 0;
    match call(null_mut(), 0, &mut len) {
        0 => return Ok(Vec::new()),
        TACKY_OLM_E_LENGTH => {}
        error => return Err(error),
    }
    let mut out = vec![0; len];
    match call(out.as_mut_ptr(), len, &mut len) {
        0 => Ok(out),
        error => Err(error),
    }
}

fn c(s: &str) -> CString {
    CString::new(s).unwrap()
}

fn key(call: impl FnOnce(*mut c_char) -> c_int) -> String {
    let mut out = [0 as c_char; 43];
    assert_eq!(call(out.as_mut_ptr()), 0);
    String::from_utf8(out.iter().map(|&b| b as u8).collect()).unwrap()
}

// ---- libolm's pickles, as vodozemac pickles -------------------------------------

/// The vodozemac pickle (JSON) of each libolm pickle in the vectors, by the
/// name pickles.txt gives it.
fn converted(vectors: &[Vector]) -> Vec<(String, Vec<u8>)> {
    let mut out = Vec::new();
    for v in vectors.iter().filter(|v| v.fields.contains_key("pickle")) {
        let (pickle, passphrase) = (v.get("pickle"), v.hex("passphrase"));
        let json = match v.kind.as_str() {
            "account" => serde_json::to_vec(&Account::from_libolm_pickle(pickle, &passphrase).unwrap().pickle()),
            "session" => serde_json::to_vec(&Session::from_libolm_pickle(pickle, &passphrase).unwrap().pickle()),
            "megolm" => serde_json::to_vec(&GroupSession::from_libolm_pickle(pickle, &passphrase).unwrap().pickle()),
            other => panic!("a pickle of kind {other}"),
        };
        out.push((format!("{}_{}", v.kind, v.name), json.unwrap()));
    }
    out
}

fn checked_in_pickles() -> HashMap<String, Vec<u8>> {
    PICKLES
        .lines()
        .map(|line| {
            let (name, hex) = line.split_once(' ').unwrap();
            (name.to_owned(), unhex(hex))
        })
        .collect()
}

#[test]
#[ignore = "writes tests/fixtures/pickles.txt"]
fn write_pickles() {
    let text: String = converted(&vectors())
        .iter()
        .map(|(name, json)| format!("{name} {}\n", json.iter().map(|b| format!("{b:02x}")).collect::<String>()))
        .collect();
    let mut dirs = vec![concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures").to_owned()];
    dirs.extend(std::env::var("TACKY_OLM_PICKLES_COPY").unwrap_or_default().split(':').filter(|d| !d.is_empty()).map(str::to_owned));
    for dir in dirs {
        std::fs::write(format!("{dir}/pickles.txt"), &text).unwrap();
    }
}

#[test]
fn pickles_are_current() {
    let checked_in = checked_in_pickles();
    let now = converted(&vectors());
    assert_eq!(checked_in.len(), now.len(), "pickles.txt has another set of pickles: write_pickles");
    for (name, json) in now {
        let want: serde_json::Value = serde_json::from_slice(&json).unwrap();
        let have: serde_json::Value = serde_json::from_slice(&checked_in[&name]).unwrap();
        assert_eq!(have, want, "{name} in pickles.txt is stale: write_pickles");
    }
}

fn account(name: &str) -> *mut Account {
    let bytes = &checked_in_pickles()[&format!("account_{name}")];
    let mut account = null_mut();
    assert_eq!(unsafe { tacky_olm_account_from_bytes(bytes.as_ptr(), bytes.len(), &mut account) }, 0);
    account
}

fn session(name: &str) -> *mut Session {
    let bytes = &checked_in_pickles()[&format!("session_{name}")];
    let mut session = null_mut();
    assert_eq!(unsafe { tacky_olm_session_from_bytes(bytes.as_ptr(), bytes.len(), &mut session) }, 0);
    session
}

// ---- accounts and signatures ------------------------------------------------------

#[test]
fn accounts_carry_their_keys() {
    let vectors = vectors();
    for name in ["alice", "bob", "carol"] {
        let v = find(&vectors, "account", name);
        let a = account(name);
        assert_eq!(key(|o| unsafe { tacky_olm_account_curve25519(a, o) }), v.get("curve25519"));
        assert_eq!(key(|o| unsafe { tacky_olm_account_ed25519(a, o) }), v.get("ed25519"));
        unsafe { tacky_olm_account_free(a) };
    }
    // Bob's one-time keys and his fallback key.
    let bob = account("bob");
    let lines = String::from_utf8(fetch(|o, n, l| unsafe { tacky_olm_account_one_time_keys(bob, o, n, l) }).unwrap()).unwrap();
    // The same keys; vodozemac's importer numbers them anew, so not in
    // libolm's order.
    let mut ours: Vec<&str> = lines.lines().map(|l| l.split_once(' ').unwrap().1).collect();
    let mut libolm: Vec<&str> = vectors.iter().filter(|v| v.kind == "otk").map(|v| v.get("key")).collect();
    ours.sort_unstable();
    libolm.sort_unstable();
    assert_eq!(ours, libolm);
    let fallback = String::from_utf8(fetch(|o, n, l| unsafe { tacky_olm_account_fallback_key(bob, o, n, l) }).unwrap()).unwrap();
    assert_eq!(fallback.trim_end().split_once(' ').unwrap().1, find(&vectors, "fallback", "bob").get("key"));
    unsafe { tacky_olm_account_free(bob) };
}

#[test]
fn libolm_signatures_verify() {
    for v in vectors().iter().filter(|v| v.kind == "signed") {
        let (k, sig, mut json) = (c(v.get("key")), c(v.get("signature")), v.hex("json"));
        assert_eq!(unsafe { tacky_olm_verify(k.as_ptr(), json.as_ptr(), json.len(), sig.as_ptr()) }, 0, "{}", v.name);
        json[1] ^= 1;
        assert_eq!(unsafe { tacky_olm_verify(k.as_ptr(), json.as_ptr(), json.len(), sig.as_ptr()) }, TACKY_OLM_E_CRYPTO);
    }
    // The account signs what libolm signed with the same signature (Ed25519
    // is deterministic).
    let vectors = vectors();
    let v = find(&vectors, "signed", "device_keys");
    let (alice, json) = (account("alice"), v.hex("json"));
    let mut sig = [0 as c_char; 86];
    assert_eq!(unsafe { tacky_olm_account_sign(alice, json.as_ptr(), json.len(), sig.as_mut_ptr()) }, 0);
    assert_eq!(sig.iter().map(|&b| b as u8 as char).collect::<String>(), v.get("signature"));
    unsafe { tacky_olm_account_free(alice) };
}

// ---- Olm ------------------------------------------------------------------------

fn decrypt(session: *mut Session, v: &Vector) -> Result<Vec<u8>, c_int> {
    let kind: c_int = v.get("type").parse().unwrap();
    let body = c(v.get("body"));
    fetch(|o, n, l| unsafe { tacky_olm_session_decrypt(session, kind, body.as_ptr(), o, n, l) })
}

fn inbound(account: *mut Account, identity: &str, body: &str) -> Result<(*mut Session, Vec<u8>), c_int> {
    let (identity, body) = (c(identity), c(body));
    let mut session = null_mut();
    let plain = fetch(|o, n, l| unsafe { tacky_olm_session_inbound(account, identity.as_ptr(), body.as_ptr(), &mut session, o, n, l) })?;
    Ok((session, plain))
}

#[test]
fn the_olm_transcript() {
    let vectors = vectors();
    let step = |name: &str| find(&vectors, "olm", name);
    let alice_key = find(&vectors, "account", "alice").get("curve25519").to_owned();
    let carol_key = find(&vectors, "account", "carol").get("curve25519").to_owned();
    let id = find(&vectors, "session", "bob_after_b2").get("id");

    // Bob, from his account before a1: a1 opens the session.
    let bob = account("bob");
    let (from_alice, plain) = inbound(bob, &alice_key, step("a1").get("body")).unwrap();
    assert_eq!(plain, step("a1").hex("plain"));
    assert_eq!(key(|o| unsafe { tacky_olm_session_id(from_alice, o) }), id);
    for name in ["a2", "a3"] {
        assert_eq!(decrypt(from_alice, step(name)).unwrap(), step(name).hex("plain"), "{name}");
    }
    assert_eq!(decrypt(from_alice, step("a2")).err(), Some(TACKY_OLM_E_STATE), "a duplicate");
    assert_eq!(inbound(bob, &alice_key, step("a1").get("body")).err(), Some(TACKY_OLM_E_STATE), "the one-time key is spent");
    // Carol's, against the fallback key, which stays.
    for _ in 0..2 {
        let (s, plain) = inbound(bob, &carol_key, step("c1").get("body")).unwrap();
        assert_eq!(plain, step("c1").hex("plain"));
        unsafe { tacky_olm_session_free(s) };
    }

    // Alice, from her session after a3: Bob's answers.
    let to_bob = session("alice_after_a3");
    assert_eq!(key(|o| unsafe { tacky_olm_session_id(to_bob, o) }), id);
    assert_eq!(unsafe { tacky_olm_session_has_received(to_bob) }, 0);
    for name in ["b1", "b2"] {
        assert_eq!(decrypt(to_bob, step(name)).unwrap(), step(name).hex("plain"), "{name}");
    }
    assert_eq!(decrypt(to_bob, step("b1")).err(), Some(TACKY_OLM_E_STATE));
    assert_eq!(unsafe { tacky_olm_session_has_received(to_bob) }, 1);
    // From her session after a5: b4 before b3, which answer a4 and a5's chain.
    let after_a5 = session("alice_after_a5");
    for name in ["b4", "b3"] {
        assert_eq!(decrypt(after_a5, step(name)).unwrap(), step(name).hex("plain"), "{name}");
    }
    assert_eq!(decrypt(to_bob, step("b3")).err(), Some(TACKY_OLM_E_CRYPTO), "a chain the earlier state never saw");

    // Bob, from his session after b2: Alice's normal messages.
    let bobs = session("bob_after_b2");
    for name in ["a4", "a5"] {
        assert_eq!(decrypt(bobs, step(name)).unwrap(), step(name).hex("plain"), "{name}");
    }
    unsafe {
        for s in [from_alice, to_bob, after_a5, bobs] {
            tacky_olm_session_free(s);
        }
        tacky_olm_account_free(bob);
    }
}

// ---- Megolm ---------------------------------------------------------------------

fn group_decrypt(inbound: *mut InboundGroupSession, ciphertext: &str) -> Result<(Vec<u8>, u32), c_int> {
    let ciphertext = c(ciphertext);
    let mut index = u32::MAX;
    let plain = fetch(|o, n, l| unsafe { tacky_olm_inbound_decrypt(inbound, ciphertext.as_ptr(), &mut index, o, n, l) })?;
    Ok((plain, index))
}

#[test]
fn the_megolm_session() {
    let vectors = vectors();
    let key0 = find(&vectors, "megolm", "key0");
    let messages: Vec<&Vector> = (0..10).map(|i| find(&vectors, "megolm", &format!("m{i}"))).collect();

    let k = c(key0.get("key"));
    let mut inbound = null_mut();
    assert_eq!(unsafe { tacky_olm_inbound_new(k.as_ptr(), &mut inbound) }, 0);
    assert_eq!(key(|o| unsafe { tacky_olm_inbound_id(inbound, o) }), key0.get("id"));
    for (i, m) in messages.iter().enumerate() {
        assert_eq!(group_decrypt(inbound, m.get("ciphertext")).unwrap(), (m.hex("plain"), i as u32));
    }

    // The export at 3 is libolm's, byte for byte, and decrypts from 3 on.
    let exported = String::from_utf8(fetch(|o, n, l| unsafe { tacky_olm_inbound_export(inbound, 3, o, n, l) }).unwrap()).unwrap();
    assert_eq!(exported, find(&vectors, "megolm", "export3").get("key"));
    let e = c(&exported);
    let mut later = null_mut();
    assert_eq!(unsafe { tacky_olm_inbound_import(e.as_ptr(), &mut later) }, 0);
    assert_eq!(unsafe { tacky_olm_inbound_first_index(later) }, 3);
    for (i, m) in messages.iter().enumerate() {
        let result = group_decrypt(later, m.get("ciphertext"));
        if i < 3 {
            assert_eq!(result.err(), Some(TACKY_OLM_E_STATE), "m{i}");
        } else {
            assert_eq!(result.unwrap().1, i as u32);
        }
    }

    // The outbound session restored from libolm: libolm's key at index 10,
    // and its next message decrypts with the key from index 0.
    let bytes = &checked_in_pickles()["megolm_pickle"];
    let mut group = null_mut();
    assert_eq!(unsafe { tacky_olm_group_from_bytes(bytes.as_ptr(), bytes.len(), &mut group) }, 0);
    assert_eq!(unsafe { tacky_olm_group_index(group) }, 10);
    assert_eq!(key(|o| unsafe { tacky_olm_group_id(group, o) }), key0.get("id"));
    let key10 = String::from_utf8(fetch(|o, n, l| unsafe { tacky_olm_group_session_key(group, o, n, l) }).unwrap()).unwrap();
    assert_eq!(key10, find(&vectors, "megolm", "key10").get("key"));
    let m10 = String::from_utf8(fetch(|o, n, l| unsafe { tacky_olm_group_encrypt(group, b"ten".as_ptr(), 3, o, n, l) }).unwrap()).unwrap();
    assert_eq!(group_decrypt(inbound, &m10).unwrap(), (b"ten".to_vec(), 10));
    // A session from key10 knows nothing before 10.
    let k10 = c(&key10);
    let mut from10 = null_mut();
    assert_eq!(unsafe { tacky_olm_inbound_new(k10.as_ptr(), &mut from10) }, 0);
    assert_eq!(group_decrypt(from10, messages[9].get("ciphertext")).err(), Some(TACKY_OLM_E_STATE));
    assert_eq!(group_decrypt(from10, &m10).unwrap().1, 10);
    unsafe {
        tacky_olm_group_free(group);
        for i in [inbound, later, from10] {
            tacky_olm_inbound_free(i);
        }
    }
}

// ---- SAS, against libolm through the spec ---------------------------------------

/// The SAS of the spec from one side's private key and the other's public
/// key: `bytes(info, n)` is HKDF-SHA256 over the X25519 secret with no salt,
/// `mac(input, info)` HMAC-SHA256 under 32 bytes of the same HKDF
/// (hkdf-hmac-sha256.v2), unpadded base64.
struct SpecSas([u8; 32]);

impl SpecSas {
    fn new(ours: &[u8], theirs_b64: &str) -> Self {
        let secret = x25519_dalek::StaticSecret::from(<[u8; 32]>::try_from(ours).unwrap());
        let theirs: [u8; 32] = vodozemac::base64_decode(theirs_b64).unwrap().try_into().unwrap();
        SpecSas(secret.diffie_hellman(&x25519_dalek::PublicKey::from(theirs)).to_bytes())
    }

    fn public(ours: &[u8]) -> String {
        let secret = x25519_dalek::StaticSecret::from(<[u8; 32]>::try_from(ours).unwrap());
        vodozemac::base64_encode(x25519_dalek::PublicKey::from(&secret).as_bytes())
    }

    fn bytes(&self, info: &[u8], n: usize) -> Vec<u8> {
        let mut out = vec![0; n];
        hkdf::Hkdf::<sha2::Sha256>::new(None, &self.0).expand(info, &mut out).unwrap();
        out
    }

    fn mac(&self, input: &[u8], info: &[u8]) -> String {
        use hmac::{KeyInit, Mac};
        let key = self.bytes(info, 32);
        let mut mac = hmac::Hmac::<sha2::Sha256>::new_from_slice(&key).unwrap();
        mac.update(input);
        vodozemac::base64_encode(mac.finalize().into_bytes())
    }
}

/// The spec's seven emoji indices and three decimals from six SAS bytes.
fn emoji_and_decimals(bytes: &[u8]) -> (String, String) {
    let bits = bytes.iter().fold(0u64, |acc, &b| (acc << 8) | u64::from(b));
    let emoji: Vec<String> = (0..7).map(|i| ((bits >> (48 - 6 * (i + 1))) & 63).to_string()).collect();
    let decimals: Vec<String> = (0..3).map(|i| (((bits >> (48 - 13 * (i + 1))) & 0x1fff) + 1000).to_string()).collect();
    (emoji.join(","), decimals.join(","))
}

#[test]
fn the_sas_against_libolm() {
    let vectors = vectors();
    let keys = find(&vectors, "sas", "keys");
    let secrets = find(&vectors, "sas", "secrets");
    let bytes = find(&vectors, "sas", "bytes");
    let (a_secret, b_secret) = (secrets.hex("a"), secrets.hex("b"));

    // The model is libolm: its public keys, its bytes from either side, the
    // emoji and decimals, both MACs.
    assert_eq!(SpecSas::public(&a_secret), keys.get("a"));
    assert_eq!(SpecSas::public(&b_secret), keys.get("b"));
    let (spec_a, spec_b) = (SpecSas::new(&a_secret, keys.get("b")), SpecSas::new(&b_secret, keys.get("a")));
    let info = bytes.hex("info");
    assert_eq!(spec_a.bytes(&info, 6), bytes.hex("bytes"));
    assert_eq!(spec_b.bytes(&info, 6), bytes.hex("bytes"));
    let (emoji, decimals) = emoji_and_decimals(&bytes.hex("bytes"));
    assert_eq!((emoji.as_str(), decimals.as_str()), (bytes.get("emoji"), bytes.get("decimals")));
    for name in ["mac_key", "mac_key_ids"] {
        let v = find(&vectors, "sas", name);
        assert_eq!(spec_a.mac(&v.hex("input"), &v.hex("info")), v.get("mac"), "{name}");
    }

    // tacky-olm's SAS against libolm's party a: the same bytes and MACs
    // both ways, and each side's MAC verifies on the other.
    let mut ours = null_mut();
    assert_eq!(unsafe { tacky_olm_sas_new(&mut ours) }, 0);
    let our_key = key(|o| unsafe { tacky_olm_sas_public_key(ours, o) });
    let a_key = c(keys.get("a"));
    assert_eq!(unsafe { tacky_olm_sas_establish(ours, a_key.as_ptr()) }, 0);
    let libolm_a = SpecSas::new(&a_secret, &our_key);
    let info = format!(
        "MATRIX_KEY_VERIFICATION_SAS|@alice:example.test|ALICEDEVICE|{}|@tacky:example.test|TACKYDEVICE|{our_key}|{}",
        keys.get("a"),
        keys.get("txn")
    );
    let mut six = [0u8; 6];
    assert_eq!(unsafe { tacky_olm_sas_bytes(ours, info.as_ptr(), info.len(), six.as_mut_ptr()) }, 0);
    assert_eq!(six.to_vec(), libolm_a.bytes(info.as_bytes(), 6));
    let (input, mac_info) = (b"ed25519:TACKYDEVICE".as_slice(), b"MATRIX_KEY_VERIFICATION_MACfixture".as_slice());
    let mut mac = [0 as c_char; 43];
    assert_eq!(
        unsafe { tacky_olm_sas_mac(ours, input.as_ptr(), input.len(), mac_info.as_ptr(), mac_info.len(), mac.as_mut_ptr()) },
        0
    );
    let mac: String = mac.iter().map(|&b| b as u8 as char).collect();
    assert_eq!(mac, libolm_a.mac(input, mac_info));
    let theirs = c(&libolm_a.mac(b"ed25519:ALICEDEVICE", mac_info));
    let alice = b"ed25519:ALICEDEVICE";
    assert_eq!(
        unsafe { tacky_olm_sas_verify_mac(ours, alice.as_ptr(), alice.len(), mac_info.as_ptr(), mac_info.len(), theirs.as_ptr()) },
        0
    );
    assert_eq!(
        unsafe { tacky_olm_sas_verify_mac(ours, input.as_ptr(), input.len(), mac_info.as_ptr(), mac_info.len(), theirs.as_ptr()) },
        TACKY_OLM_E_CRYPTO
    );
    unsafe { tacky_olm_sas_free(ours) };
}

// ---- key backup ------------------------------------------------------------------

/// libolm's PkEncryption is the backup's m.megolm_backup.v1.curve25519-aes-sha2:
/// the public key of libolm's private key is ours, the recovery key gen.py
/// derived (a base58 of its own) is ours without the spaces, libolm's
/// session_data opens to its BackupSessionData whose exported key imports
/// to the Megolm session above, a session_data of ours opens there too
/// (as it would in libolm: the same scheme, the same bytes once the
/// ephemeral key is drawn), and the wrong key opens neither.
#[test]
fn the_backup_against_libolm() {
    let vectors = vectors();
    let pk = find(&vectors, "backup", "key");
    let secret = pk.hex("secret");
    let public = key(|out| unsafe { tacky_olm_backup_public(secret.as_ptr(), out) });
    assert_eq!(public, pk.get("public"));

    let recovery = fetch(|o, n, l| unsafe { tacky_olm_recovery_key_encode(secret.as_ptr(), o, n, l) }).unwrap();
    let recovery = String::from_utf8(recovery).unwrap();
    assert_eq!(recovery.replace(' ', ""), pk.get("recovery"));
    let mut back = [0u8; 32];
    assert_eq!(unsafe { tacky_olm_recovery_key_decode(c(pk.get("recovery")).as_ptr(), back.as_mut_ptr()) }, 0);
    assert_eq!(back.to_vec(), secret);

    let session = find(&vectors, "backup", "session");
    let (eph, mac, ct) = (c(session.get("ephemeral")), c(session.get("mac")), c(session.get("ciphertext")));
    let open = |secret: &[u8], eph: &CString, mac: &CString, ct: &CString| {
        fetch(|o, n, l| unsafe { tacky_olm_backup_decrypt(secret.as_ptr(), eph.as_ptr(), mac.as_ptr(), ct.as_ptr(), o, n, l) })
    };
    let plain = open(&secret, &eph, &mac, &ct).unwrap();
    assert_eq!(plain, session.hex("plain"));
    let data: serde_json::Value = serde_json::from_slice(&plain).unwrap();
    let exported = c(data["session_key"].as_str().unwrap());
    let mut inbound = null_mut();
    assert_eq!(unsafe { tacky_olm_inbound_import(exported.as_ptr(), &mut inbound) }, 0);
    assert_eq!(key(|out| unsafe { tacky_olm_inbound_id(inbound, out) }), session.get("id"));
    assert_eq!(unsafe { tacky_olm_inbound_first_index(inbound) }, 0);
    unsafe { tacky_olm_inbound_free(inbound) };

    let mut other = [0u8; 32];
    assert_eq!(unsafe { tacky_olm_backup_new(other.as_mut_ptr()) }, 0);
    assert_eq!(open(&other, &eph, &mac, &ct), Err(TACKY_OLM_E_CRYPTO));

    let pc = c(pk.get("public"));
    let ours = fetch(|o, n, l| unsafe { tacky_olm_backup_encrypt(pc.as_ptr(), plain.as_ptr(), plain.len(), o, n, l) }).unwrap();
    let ours: serde_json::Value = serde_json::from_slice(&ours).unwrap();
    let field = |k: &str| c(ours[k].as_str().unwrap());
    assert_eq!(open(&secret, &field("ephemeral"), &field("mac"), &field("ciphertext")).unwrap(), plain);
    // libolm's MAC of the empty input under the derived key: the same eight
    // bytes for every session_data made with one ephemeral key, which a
    // wrong private key does not give.
    assert_eq!(
        open(&other, &field("ephemeral"), &field("mac"), &field("ciphertext")),
        Err(TACKY_OLM_E_CRYPTO)
    );
}
