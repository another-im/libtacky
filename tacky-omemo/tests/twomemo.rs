//! tacky-omemo's OMEMO 2 held against python-twomemo (Syndace's OMEMO 2
//! backend for python-omemo, 1.2.0), the second oracle beside picomemo: a
//! store of ours and twomemo's bundle, twomemo's key exchange to us, ours
//! to twomemo and twomemo's reply on the session that built, all written by
//! tests/fixtures/twomemo/generate.py and `generate` below, taking turns,
//! and checked in. The reply opening proves twomemo accepted our key
//! exchange: its chain comes from it.

use std::collections::HashMap;
use std::path::PathBuf;

use tacky_omemo::session::{PeerBundle, Session};
use tacky_omemo::store::Store;
use tacky_omemo::{Profile, V2, payload, xeddsa};

fn dir() -> PathBuf {
    PathBuf::from(concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/twomemo"))
}

/// A fixture's `name hex` lines.
fn read(name: &str) -> HashMap<String, Vec<u8>> {
    let text = std::fs::read_to_string(dir().join(format!("{name}.txt"))).unwrap();
    text.lines()
        .filter_map(|line| line.split_once(' '))
        .map(|(key, hex)| (key.to_string(), (0..hex.len()).step_by(2).map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap()).collect()))
        .collect()
}

fn write(name: &str, values: &[(&str, &[u8])]) {
    let text: String = values.iter().map(|(key, value)| format!("{key} {}\n", value.iter().map(|b| format!("{b:02x}")).collect::<String>())).collect();
    std::fs::write(dir().join(format!("{name}.txt")), text).unwrap();
}

fn key(values: &HashMap<String, Vec<u8>>, name: &str) -> [u8; 32] {
    values[name].clone().try_into().unwrap()
}

fn id(values: &HashMap<String, Vec<u8>>, name: &str) -> u32 {
    u32::from_be_bytes(values[name].clone().try_into().unwrap())
}

fn their_bundle() -> PeerBundle {
    let theirs = read("twomemo-bundle");
    PeerBundle {
        identity: key(&theirs, "identity"),
        signed_prekey: (id(&theirs, "signed_prekey_id"), key(&theirs, "signed_prekey")),
        signature: theirs["signature"].clone().try_into().unwrap(),
        prekey: Some((id(&theirs, "prekey_id"), key(&theirs, "prekey"))),
    }
}

/// Writes our half of the fixtures, the step generate.py's docstring says
/// is next. Not a test: run by hand with `--ignored`.
#[test]
#[ignore]
fn generate() {
    if !dir().join("ours.store.txt").exists() {
        let store = Store::generate().unwrap();
        let bundle = store.bundle_for::<V2>();
        let (spk_id, spk, signature) = bundle.signed_prekey;
        let (pk_id, pk) = bundle.prekeys[0];
        write("ours.store", &[("store", &store.to_bytes())]);
        write("ours-bundle", &[("identity", &bundle.identity), ("signed_prekey_id", &spk_id.to_be_bytes()), ("signed_prekey", &spk), ("signature", &signature), ("prekey_id", &pk_id.to_be_bytes()), ("prekey", &pk)]);
        return;
    }
    let store = Store::from_bytes(&read("ours.store")["store"]).unwrap();
    let mut session = Session::<V2>::initiate(&store, &their_bundle()).unwrap();
    let sealed = payload::seal_v2(b"from tacky").unwrap();
    let (kex, is_kex) = session.encrypt_key(&store, &sealed.key_material).unwrap();
    assert!(is_kex);
    write("ours-to-twomemo", &[("kex", &kex), ("ciphertext", &sealed.ciphertext), ("session", &session.to_bytes())]);
}

#[test]
fn twomemos_bundle_verifies_and_its_identity_converts() {
    let bundle = their_bundle();
    assert_eq!(V2::verify(&bundle.identity, &bundle.signed_prekey.1, &bundle.signature), Ok(()));
    let x25519 = xeddsa::ed25519_to_montgomery(&bundle.identity).unwrap();
    // A seed-made key: its sign bit is whatever the seed gave, and the
    // X25519 form maps back to the same key with that bit cleared.
    let mut cleared = bundle.identity;
    cleared[31] &= 0x7f;
    assert_eq!(xeddsa::montgomery_to_ed25519(&x25519), Ok(cleared));
}

#[test]
fn twomemos_key_exchange_and_payload_open_here() {
    let mut store = Store::from_bytes(&read("ours.store")["store"]).unwrap();
    let theirs = read("twomemo-to-ours");
    let ours = read("ours-bundle");
    let (session, unwrapped) = Session::<V2>::accept(&mut store, &theirs["kex"]).unwrap();
    assert_eq!(*unwrapped.key_material, theirs["key_material"]);
    assert_eq!(unwrapped.used_prekey, Some(id(&ours, "prekey_id")));
    assert_eq!(session.remote_identity(), &their_bundle().identity);
    assert_eq!(payload::open_v2(&unwrapped.key_material, &theirs["ciphertext"]).unwrap().as_slice(), b"from twomemo");
}

/// Our key exchange, which twomemo accepted (generate.py checks the payload
/// it carried), and twomemo's reply on the session it built from it.
#[test]
fn twomemo_accepted_our_key_exchange_and_its_reply_opens_here() {
    let mut store = Store::from_bytes(&read("ours.store")["store"]).unwrap();
    let ours = read("ours-to-twomemo");
    let mut session = Session::<V2>::from_bytes(&ours["session"]).unwrap();
    let reply = read("twomemo-reply");
    let unwrapped = session.decrypt_key(&mut store, &reply["key"], false).unwrap();
    assert_eq!(unwrapped.key_material.len(), 48);
    assert_eq!(payload::open_v2(&unwrapped.key_material, &reply["ciphertext"]).unwrap().as_slice(), b"reply from twomemo");
    // Answered: our next message is no key exchange.
    let (_, is_kex) = session.encrypt_key(&store, &[0; 32]).unwrap();
    assert!(!is_kex);
    assert_eq!(V2::identity_key(store.identity()), key(&read("ours-bundle"), "identity"));
}
