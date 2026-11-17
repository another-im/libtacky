//! The C ABI called as C calls it: raw pointers, NULL where C would pass
//! NULL, and status codes. Two devices through the ABI alone (an Olm
//! conversation both ways, its pre-key message answered; a Megolm session
//! shared, exported at index 3 and imported; a SAS run), every handle round
//! tripped through its bytes, and every code the header documents that an
//! input can provoke. TACKY_OLM_E_RANDOM is reserved and TACKY_OLM_E_INTERNAL
//! comes only from a panic; src/ffi.rs's own tests reach the latter.

use std::ffi::{CString, c_char, c_int};
use std::process::Command;
use std::ptr::{null, null_mut};

use tacky_olm::ffi::*;
use vodozemac::megolm::{GroupSession, InboundGroupSession};
use vodozemac::olm::{Account, Session};

/// A result fetched as C fetches one: asked for with no room, to learn its
/// length, then with room. That the first call changed nothing is what lets
/// the second succeed: an advanced session would refuse a message twice.
fn fetch(mut call: impl FnMut(*mut u8, usize, *mut usize) -> c_int) -> Result<Vec<u8>, c_int> {
    let mut len = usize::MAX;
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

fn text(bytes: Vec<u8>) -> String {
    String::from_utf8(bytes).unwrap()
}

fn c(s: &str) -> CString {
    CString::new(s).unwrap()
}

fn key(call: impl FnOnce(*mut c_char) -> c_int) -> String {
    let mut out = [0 as c_char; 43];
    assert_eq!(call(out.as_mut_ptr()), 0);
    String::from_utf8(out.iter().map(|&b| b as u8).collect()).unwrap()
}

fn new_account() -> *mut Account {
    let mut account = null_mut();
    assert_eq!(unsafe { tacky_olm_account_new(&mut account) }, 0);
    account
}

fn curve(account: *const Account) -> String {
    key(|out| unsafe { tacky_olm_account_curve25519(account, out) })
}

fn ed(account: *const Account) -> String {
    key(|out| unsafe { tacky_olm_account_ed25519(account, out) })
}

/// The account's unpublished one-time keys, (id, key) in order.
fn one_time_keys(account: *const Account) -> Vec<(String, String)> {
    let lines = text(fetch(|o, n, l| unsafe { tacky_olm_account_one_time_keys(account, o, n, l) }).unwrap());
    lines.lines().map(|l| l.split_once(' ').map(|(a, b)| (a.to_owned(), b.to_owned())).unwrap()).collect()
}

fn encrypt(session: *mut Session, plain: &[u8]) -> (c_int, String) {
    let mut kind = -1;
    let body = fetch(|o, n, l| unsafe { tacky_olm_session_encrypt(session, plain.as_ptr(), plain.len(), &mut kind, o, n, l) });
    (kind, text(body.unwrap()))
}

fn decrypt(session: *mut Session, kind: c_int, body: &str) -> Result<Vec<u8>, c_int> {
    let body = c(body);
    fetch(|o, n, l| unsafe { tacky_olm_session_decrypt(session, kind, body.as_ptr(), o, n, l) })
}

fn inbound(account: *mut Account, identity: &str, body: &str) -> Result<(*mut Session, Vec<u8>), c_int> {
    let (identity, body) = (c(identity), c(body));
    let mut session = null_mut();
    let plain = fetch(|o, n, l| unsafe { tacky_olm_session_inbound(account, identity.as_ptr(), body.as_ptr(), &mut session, o, n, l) })?;
    Ok((session, plain))
}

fn outbound(account: *mut Account, identity: &str, one_time: &str) -> Result<*mut Session, c_int> {
    let (identity, one_time) = (c(identity), c(one_time));
    let mut session = null_mut();
    match unsafe { tacky_olm_session_outbound(account, identity.as_ptr(), one_time.as_ptr(), &mut session) } {
        0 => Ok(session),
        error => Err(error),
    }
}

fn session_id(session: *const Session) -> String {
    key(|out| unsafe { tacky_olm_session_id(session, out) })
}

#[test]
fn the_header_compiles() {
    let header = concat!(env!("CARGO_MANIFEST_DIR"), "/include/tacky_olm.h");
    let status = Command::new("cc").args(["-fsyntax-only", "-Wall", "-Wextra", "-Werror", "-x", "c", header]).status();
    assert!(status.expect("no cc on PATH to compile the header with").success(), "the header does not compile");
}

#[test]
fn an_olm_conversation_both_ways() {
    let (alice, bob) = (new_account(), new_account());
    unsafe {
        assert_eq!(tacky_olm_account_generate_one_time_keys(bob, 3), 0);
        assert_eq!(tacky_olm_account_max_one_time_keys(bob), 50);
    }
    let otks = one_time_keys(bob);
    assert_eq!(otks.len(), 3);
    assert!(otks.iter().all(|(id, key)| id.len() == 11 && key.len() == 43));

    // Alice opens a session; until Bob answers, every message is a pre-key one.
    let to_bob = outbound(alice, &curve(bob), &otks[1].1).unwrap();
    assert_eq!(unsafe { tacky_olm_session_has_received(to_bob) }, 0);
    let (k1, m1) = encrypt(to_bob, b"first");
    let (k2, m2) = encrypt(to_bob, b"second");
    assert_eq!((k1, k2), (0, 0));

    // Bob accepts the first, which spends the one-time key.
    let (from_alice, plain) = inbound(bob, &curve(alice), &m1).unwrap();
    assert_eq!(plain, b"first");
    assert_eq!(session_id(from_alice), session_id(to_bob));
    assert_eq!(one_time_keys(bob).len(), 2, "a spent key leaves the unpublished ones");
    assert_eq!(inbound(bob, &curve(alice), &m1).err(), Some(TACKY_OLM_E_STATE), "the one-time key is spent");
    // The second pre-key message decrypts on the session.
    assert_eq!(decrypt(from_alice, 0, &m2).unwrap(), b"second");
    assert_eq!(decrypt(from_alice, 0, &m2).err(), Some(TACKY_OLM_E_STATE), "a duplicate");
    assert_eq!(unsafe { tacky_olm_session_has_received(from_alice) }, 1);

    // Bob answers; Alice's messages are normal ones from then on.
    let (kb, mb) = encrypt(from_alice, b"answer");
    assert_eq!(kb, 1);
    assert_eq!(decrypt(to_bob, kb, &mb).unwrap(), b"answer");
    assert_eq!(unsafe { tacky_olm_session_has_received(to_bob) }, 1);
    let (k3, m3) = encrypt(to_bob, b"third");
    assert_eq!(k3, 1);
    // Both sessions survive their bytes.
    let to_bob = roundtrip_session(to_bob);
    let from_alice = roundtrip_session(from_alice);
    assert_eq!(decrypt(from_alice, k3, &m3).unwrap(), b"third");
    let (k4, m4) = encrypt(from_alice, b"");
    assert_eq!(decrypt(to_bob, k4, &m4).unwrap(), b"");

    // Out of order, and a message of another session.
    let (_, m5) = encrypt(to_bob, b"five");
    let (_, m6) = encrypt(to_bob, b"six");
    assert_eq!(decrypt(from_alice, 1, &m6).unwrap(), b"six");
    assert_eq!(decrypt(from_alice, 1, &m5).unwrap(), b"five");
    let carol = new_account();
    let to_carol = outbound(alice, &curve(carol), &curve(carol)).unwrap();
    let (_, stray) = encrypt(to_carol, b"not for bob");
    assert_eq!(decrypt(from_alice, 0, &stray).err(), Some(TACKY_OLM_E_CRYPTO));

    unsafe {
        for s in [to_bob, from_alice, to_carol] {
            tacky_olm_session_free(s);
        }
        for a in [alice, bob, carol] {
            tacky_olm_account_free(a);
        }
    }
}

fn roundtrip_session(session: *mut Session) -> *mut Session {
    let bytes = fetch(|o, n, l| unsafe { tacky_olm_session_to_bytes(session, o, n, l) }).unwrap();
    let mut again = null_mut();
    assert_eq!(unsafe { tacky_olm_session_from_bytes(bytes.as_ptr(), bytes.len(), &mut again) }, 0);
    assert_eq!(session_id(again), session_id(session));
    unsafe { tacky_olm_session_free(session) };
    again
}

#[test]
fn the_account_and_its_keys() {
    let account = new_account();
    // No keys yet.
    assert_eq!(one_time_keys(account), []);
    assert_eq!(fetch(|o, n, l| unsafe { tacky_olm_account_fallback_key(account, o, n, l) }).unwrap(), b"");
    unsafe {
        assert_eq!(tacky_olm_account_generate_one_time_keys(account, 2), 0);
        assert_eq!(tacky_olm_account_generate_fallback_key(account), 0);
    }
    let fallback = text(fetch(|o, n, l| unsafe { tacky_olm_account_fallback_key(account, o, n, l) }).unwrap());
    assert_eq!(fallback.lines().count(), 1);
    assert!(fallback.ends_with('\n'));
    assert_eq!(one_time_keys(account).len(), 2);

    // Its bytes give the same account back, keys and all.
    let bytes = fetch(|o, n, l| unsafe { tacky_olm_account_to_bytes(account, o, n, l) }).unwrap();
    let mut again = null_mut();
    assert_eq!(unsafe { tacky_olm_account_from_bytes(bytes.as_ptr(), bytes.len(), &mut again) }, 0);
    assert_eq!((curve(again), ed(again)), (curve(account), ed(account)));
    assert_eq!(one_time_keys(again), one_time_keys(account));

    // Published keys leave the lists.
    unsafe {
        assert_eq!(tacky_olm_account_mark_published(account), 0);
        assert_eq!(tacky_olm_account_forget_fallback_key(account), 0);
        assert_eq!(tacky_olm_account_forget_fallback_key(account), 0, "nothing to forget is not an error");
    }
    assert_eq!(one_time_keys(account), []);
    assert_eq!(fetch(|o, n, l| unsafe { tacky_olm_account_fallback_key(account, o, n, l) }).unwrap(), b"");

    // A session made against the fallback key, which stays after it.
    let alice = new_account();
    let fallback_key = fallback.trim_end().split_once(' ').unwrap().1.to_owned();
    let to_again = outbound(alice, &curve(again), &fallback_key).unwrap();
    let (_, m) = encrypt(to_again, b"via the fallback");
    let (s1, p1) = inbound(again, &curve(alice), &m).unwrap();
    let (s2, p2) = inbound(again, &curve(alice), &m).unwrap();
    assert_eq!((p1.as_slice(), p2.as_slice()), (&b"via the fallback"[..], &b"via the fallback"[..]));
    // Under another identity than the one named: refused.
    assert_eq!(inbound(again, &curve(account), &m).err(), Some(TACKY_OLM_E_CRYPTO));

    // A signature verifies under the account's key and nothing else.
    let mut sig = [0 as c_char; 86];
    let message = br#"{"device_id":"X","user_id":"@a:b"}"#;
    assert_eq!(unsafe { tacky_olm_account_sign(account, message.as_ptr(), message.len(), sig.as_mut_ptr()) }, 0);
    let sig = String::from_utf8(sig.iter().map(|&b| b as u8).collect()).unwrap();
    let (k, s) = (c(&ed(account)), c(&sig));
    unsafe {
        assert_eq!(tacky_olm_verify(k.as_ptr(), message.as_ptr(), message.len(), s.as_ptr()), 0);
        assert_eq!(tacky_olm_verify(k.as_ptr(), message.as_ptr(), message.len() - 1, s.as_ptr()), TACKY_OLM_E_CRYPTO);
        let other = c(&ed(alice));
        assert_eq!(tacky_olm_verify(other.as_ptr(), message.as_ptr(), message.len(), s.as_ptr()), TACKY_OLM_E_CRYPTO);
        let bad = c("not base64!");
        assert_eq!(tacky_olm_verify(bad.as_ptr(), message.as_ptr(), message.len(), s.as_ptr()), TACKY_OLM_E_ENCODING);
        assert_eq!(tacky_olm_verify(k.as_ptr(), message.as_ptr(), message.len(), bad.as_ptr()), TACKY_OLM_E_ENCODING);
        // 44 characters of unpadded base64 (33 bytes), which vodozemac's
        // own key parser panics on, and 32 bytes that are no point.
        let long = c(&format!("{}A", ed(account)));
        assert_eq!(tacky_olm_verify(long.as_ptr(), message.as_ptr(), message.len(), s.as_ptr()), TACKY_OLM_E_ENCODING);
        let mut no_point = [0u8; 32];
        no_point[0] = 2;
        let no_point = c(&vodozemac::base64_encode(no_point));
        assert_eq!(tacky_olm_verify(no_point.as_ptr(), message.as_ptr(), message.len(), s.as_ptr()), TACKY_OLM_E_ENCODING);
    }
    unsafe {
        for s in [to_again, s1, s2] {
            tacky_olm_session_free(s);
        }
        for a in [account, again, alice] {
            tacky_olm_account_free(a);
        }
    }
}

fn group_key(group: *const GroupSession) -> String {
    text(fetch(|o, n, l| unsafe { tacky_olm_group_session_key(group, o, n, l) }).unwrap())
}

fn group_encrypt(group: *mut GroupSession, plain: &[u8]) -> String {
    text(fetch(|o, n, l| unsafe { tacky_olm_group_encrypt(group, plain.as_ptr(), plain.len(), o, n, l) }).unwrap())
}

fn group_decrypt(inbound: *mut InboundGroupSession, ciphertext: &str) -> Result<(Vec<u8>, u32), c_int> {
    let ciphertext = c(ciphertext);
    let mut index = u32::MAX;
    let plain = fetch(|o, n, l| unsafe { tacky_olm_inbound_decrypt(inbound, ciphertext.as_ptr(), &mut index, o, n, l) })?;
    Ok((plain, index))
}

fn new_inbound(key: &str) -> Result<*mut InboundGroupSession, c_int> {
    let key = c(key);
    let mut inbound = null_mut();
    match unsafe { tacky_olm_inbound_new(key.as_ptr(), &mut inbound) } {
        0 => Ok(inbound),
        error => Err(error),
    }
}

fn import(exported: &str) -> Result<*mut InboundGroupSession, c_int> {
    let exported = c(exported);
    let mut inbound = null_mut();
    match unsafe { tacky_olm_inbound_import(exported.as_ptr(), &mut inbound) } {
        0 => Ok(inbound),
        error => Err(error),
    }
}

fn export(inbound: *const InboundGroupSession, index: u32) -> Result<String, c_int> {
    fetch(|o, n, l| unsafe { tacky_olm_inbound_export(inbound, index, o, n, l) }).map(text)
}

#[test]
fn a_megolm_session_shared_and_exported() {
    let mut group = null_mut();
    assert_eq!(unsafe { tacky_olm_group_new(&mut group) }, 0);
    let id = key(|out| unsafe { tacky_olm_group_id(group, out) });
    let key0 = group_key(group);
    assert_eq!(unsafe { tacky_olm_group_index(group) }, 0);
    let messages: Vec<String> = (0..6).map(|i| group_encrypt(group, format!("event {i}").as_bytes())).collect();
    assert_eq!(unsafe { tacky_olm_group_index(group) }, 6);

    // The outbound session survives its bytes.
    let bytes = fetch(|o, n, l| unsafe { tacky_olm_group_to_bytes(group, o, n, l) }).unwrap();
    let mut again = null_mut();
    assert_eq!(unsafe { tacky_olm_group_from_bytes(bytes.as_ptr(), bytes.len(), &mut again) }, 0);
    assert_eq!(unsafe { tacky_olm_group_index(again) }, 6);
    assert_eq!(group_key(again), group_key(group));

    let inbound = new_inbound(&key0).unwrap();
    assert_eq!(key(|out| unsafe { tacky_olm_inbound_id(inbound, out) }), id);
    assert_eq!(unsafe { tacky_olm_inbound_first_index(inbound) }, 0);
    for (i, m) in messages.iter().enumerate().rev() {
        assert_eq!(group_decrypt(inbound, m).unwrap(), (format!("event {i}").into_bytes(), i as u32));
    }
    // The same index twice decrypts twice: replays are the caller's to drop.
    assert_eq!(group_decrypt(inbound, &messages[2]).unwrap().1, 2);

    // Exported at 3, it decrypts only from 3 on.
    let exported = export(inbound, 3).unwrap();
    let later = import(&exported).unwrap();
    assert_eq!(unsafe { tacky_olm_inbound_first_index(later) }, 3);
    assert_eq!(group_decrypt(later, &messages[2]).err(), Some(TACKY_OLM_E_STATE));
    assert_eq!(group_decrypt(later, &messages[3]).unwrap().1, 3);
    assert_eq!(export(later, 2).err(), Some(TACKY_OLM_E_STATE));
    assert_eq!(export(later, 3).unwrap(), exported);
    // A key taken at index 6 decrypts a message from the restored session.
    let from6 = new_inbound(&group_key(again)).unwrap();
    let m6 = group_encrypt(again, b"event 6");
    assert_eq!(group_decrypt(from6, &m6).unwrap(), (b"event 6".to_vec(), 6));
    assert_eq!(group_decrypt(from6, &messages[5]).err(), Some(TACKY_OLM_E_STATE));

    // The inbound session survives its bytes.
    let bytes = fetch(|o, n, l| unsafe { tacky_olm_inbound_to_bytes(later, o, n, l) }).unwrap();
    let mut restored = null_mut();
    assert_eq!(unsafe { tacky_olm_inbound_from_bytes(bytes.as_ptr(), bytes.len(), &mut restored) }, 0);
    assert_eq!(unsafe { tacky_olm_inbound_first_index(restored) }, 3);
    assert_eq!(group_decrypt(restored, &messages[4]).unwrap().1, 4);

    // A forged message: another session's, a flipped byte, not base64.
    let mut other = null_mut();
    assert_eq!(unsafe { tacky_olm_group_new(&mut other) }, 0);
    let foreign = group_encrypt(other, b"elsewhere");
    assert_eq!(group_decrypt(inbound, &foreign).err(), Some(TACKY_OLM_E_CRYPTO));
    assert_eq!(group_decrypt(inbound, "!!").err(), Some(TACKY_OLM_E_ENCODING));
    // A session key whose signature fails, and keys that do not decode.
    let mut forged = key0.clone().into_bytes();
    let last = forged.len() - 2;
    forged[last] = if forged[last] == b'A' { b'B' } else { b'A' };
    assert_eq!(new_inbound(std::str::from_utf8(&forged).unwrap()).err(), Some(TACKY_OLM_E_CRYPTO));
    assert_eq!(new_inbound("AQ").err(), Some(TACKY_OLM_E_ENCODING));
    assert_eq!(import("AQ").err(), Some(TACKY_OLM_E_ENCODING));

    unsafe {
        for g in [group, again, other] {
            tacky_olm_group_free(g);
        }
        for i in [inbound, later, from6, restored] {
            tacky_olm_inbound_free(i);
        }
    }
}

fn new_sas() -> *mut SasHandle {
    let mut sas = null_mut();
    assert_eq!(unsafe { tacky_olm_sas_new(&mut sas) }, 0);
    sas
}

fn sas_key(sas: *const SasHandle) -> Result<String, c_int> {
    let mut out = [0 as c_char; 43];
    match unsafe { tacky_olm_sas_public_key(sas, out.as_mut_ptr()) } {
        0 => Ok(String::from_utf8(out.iter().map(|&b| b as u8).collect()).unwrap()),
        error => Err(error),
    }
}

fn establish(sas: *mut SasHandle, theirs: &str) -> c_int {
    let theirs = c(theirs);
    unsafe { tacky_olm_sas_establish(sas, theirs.as_ptr()) }
}

fn sas_bytes(sas: *const SasHandle, info: &[u8]) -> Result<[u8; 6], c_int> {
    let mut out = [0; 6];
    match unsafe { tacky_olm_sas_bytes(sas, info.as_ptr(), info.len(), out.as_mut_ptr()) } {
        0 => Ok(out),
        error => Err(error),
    }
}

fn sas_mac(sas: *const SasHandle, input: &[u8], info: &[u8]) -> Result<String, c_int> {
    let mut out = [0 as c_char; 43];
    match unsafe { tacky_olm_sas_mac(sas, input.as_ptr(), input.len(), info.as_ptr(), info.len(), out.as_mut_ptr()) } {
        0 => Ok(String::from_utf8(out.iter().map(|&b| b as u8).collect()).unwrap()),
        error => Err(error),
    }
}

fn verify_mac(sas: *const SasHandle, input: &[u8], info: &[u8], mac: &str) -> c_int {
    let mac = c(mac);
    unsafe { tacky_olm_sas_verify_mac(sas, input.as_ptr(), input.len(), info.as_ptr(), info.len(), mac.as_ptr()) }
}

#[test]
fn a_sas_run() {
    let (a, b) = (new_sas(), new_sas());
    let (ka, kb) = (sas_key(a).unwrap(), sas_key(b).unwrap());
    let info = b"MATRIX_KEY_VERIFICATION_SAS|@a:x|A|ka|@b:x|B|kb|txn";
    assert_eq!(sas_bytes(a, info).err(), Some(TACKY_OLM_E_STATE), "nothing agreed yet");
    assert_eq!(sas_mac(a, b"k", b"i").err(), Some(TACKY_OLM_E_STATE));
    // A key that does not decode leaves the SAS as it was.
    assert_eq!(establish(a, "not a key"), TACKY_OLM_E_ENCODING);
    assert_eq!(establish(a, &kb), 0);
    assert_eq!(establish(a, &kb), TACKY_OLM_E_STATE, "once");
    assert_eq!(establish(b, &ka), 0);
    assert_eq!(sas_key(a).unwrap(), ka, "the key stays readable after the agreement");
    assert_eq!(sas_bytes(a, info).unwrap(), sas_bytes(b, info).unwrap());
    assert_ne!(sas_bytes(a, info).unwrap(), sas_bytes(a, b"another info").unwrap());

    let mac = sas_mac(a, b"ed25519key", b"MAC info").unwrap();
    assert_eq!(mac, sas_mac(b, b"ed25519key", b"MAC info").unwrap());
    assert_eq!(verify_mac(b, b"ed25519key", b"MAC info", &mac), 0);
    assert_eq!(verify_mac(b, b"ed25519kez", b"MAC info", &mac), TACKY_OLM_E_CRYPTO);
    assert_eq!(verify_mac(b, b"ed25519key", b"MAC info", "!"), TACKY_OLM_E_ENCODING);
    // vodozemac's SAS takes text: bytes that are not UTF-8 are refused.
    assert_eq!(sas_bytes(a, &[0xff]).err(), Some(TACKY_OLM_E_ENCODING));
    assert_eq!(sas_mac(a, &[0xff], b"i").err(), Some(TACKY_OLM_E_ENCODING));

    // A key of small order spends the SAS.
    let c_ = new_sas();
    let zero = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
    assert_eq!(establish(c_, zero), TACKY_OLM_E_CRYPTO);
    assert_eq!(sas_key(c_).err(), Some(TACKY_OLM_E_STATE));
    assert_eq!(establish(c_, &ka), TACKY_OLM_E_STATE);
    assert_eq!(sas_bytes(c_, info).err(), Some(TACKY_OLM_E_STATE));
    unsafe {
        for s in [a, b, c_] {
            tacky_olm_sas_free(s);
        }
    }
}

#[test]
fn a_probe_changes_nothing() {
    // Each call that advances or consumes something, asked with no room:
    // the length comes back, and the handle is as it was.
    let (alice, bob) = (new_account(), new_account());
    unsafe { tacky_olm_account_generate_one_time_keys(bob, 1) };
    let otk = one_time_keys(bob).remove(0).1;
    let to_bob = outbound(alice, &curve(bob), &otk).unwrap();
    let before = fetch(|o, n, l| unsafe { tacky_olm_session_to_bytes(to_bob, o, n, l) }).unwrap();
    let (mut kind, mut len) = (-1, 0);
    let rc = unsafe { tacky_olm_session_encrypt(to_bob, b"x".as_ptr(), 1, &mut kind, null_mut(), 0, &mut len) };
    assert_eq!((rc, kind), (TACKY_OLM_E_LENGTH, -1));
    assert!(len > 0);
    assert_eq!(fetch(|o, n, l| unsafe { tacky_olm_session_to_bytes(to_bob, o, n, l) }).unwrap(), before);

    let (_, m) = encrypt(to_bob, b"x");
    let (identity, body) = (c(&curve(alice)), c(&m));
    let mut session = null_mut();
    let rc = unsafe { tacky_olm_session_inbound(bob, identity.as_ptr(), body.as_ptr(), &mut session, null_mut(), 0, &mut len) };
    assert_eq!((rc, len, session), (TACKY_OLM_E_LENGTH, 1, null_mut()));
    // A too small buffer that is not NULL changes nothing either.
    let mut one = [0u8; 0];
    let rc = unsafe { tacky_olm_session_inbound(bob, identity.as_ptr(), body.as_ptr(), &mut session, one.as_mut_ptr(), 0, &mut len) };
    assert_eq!(rc, TACKY_OLM_E_LENGTH);
    let (from_alice, plain) = inbound(bob, &curve(alice), &m).unwrap();
    assert_eq!(plain, b"x", "the one-time key was still there");

    let (_, m2) = encrypt(to_bob, b"yz");
    let body2 = c(&m2);
    let rc = unsafe { tacky_olm_session_decrypt(from_alice, 0, body2.as_ptr(), null_mut(), 0, &mut len) };
    assert_eq!((rc, len), (TACKY_OLM_E_LENGTH, 2));
    assert_eq!(decrypt(from_alice, 0, &m2).unwrap(), b"yz");

    let mut group = null_mut();
    unsafe { tacky_olm_group_new(&mut group) };
    let rc = unsafe { tacky_olm_group_encrypt(group, b"x".as_ptr(), 1, null_mut(), 0, &mut len) };
    assert_eq!(rc, TACKY_OLM_E_LENGTH);
    assert_eq!(unsafe { tacky_olm_group_index(group) }, 0);
    let inbound_session = new_inbound(&group_key(group)).unwrap();
    let ct = c(&group_encrypt(group, b"abc"));
    let mut index = u32::MAX;
    let rc = unsafe { tacky_olm_inbound_decrypt(inbound_session, ct.as_ptr(), &mut index, null_mut(), 0, &mut len) };
    assert_eq!((rc, len, index), (TACKY_OLM_E_LENGTH, 3, u32::MAX));
    unsafe {
        tacky_olm_session_free(to_bob);
        tacky_olm_session_free(from_alice);
        tacky_olm_group_free(group);
        tacky_olm_inbound_free(inbound_session);
        tacky_olm_account_free(alice);
        tacky_olm_account_free(bob);
    }
}

#[test]
fn refusals_of_what_does_not_decode() {
    let alice = new_account();
    let ok = curve(alice);
    assert_eq!(outbound(alice, "AAAA", &ok).err(), Some(TACKY_OLM_E_ENCODING));
    assert_eq!(outbound(alice, &ok, "!").err(), Some(TACKY_OLM_E_ENCODING));
    let zero = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
    assert_eq!(outbound(alice, &ok, zero).err(), Some(TACKY_OLM_E_CRYPTO), "a key of small order");
    assert_eq!(inbound(alice, &ok, "!!").err(), Some(TACKY_OLM_E_ENCODING));
    assert_eq!(inbound(alice, "AAAA", "AwoA").err(), Some(TACKY_OLM_E_ENCODING));
    assert_eq!(inbound(alice, &ok, "AwoA").err(), Some(TACKY_OLM_E_ENCODING), "a pre-key message that does not parse");
    // A pre-key message of an unknown version (vodozemac's version 2).
    let bob = new_account();
    unsafe { tacky_olm_account_generate_one_time_keys(bob, 1) };
    let to_bob = outbound(alice, &curve(bob), &one_time_keys(bob)[0].1).unwrap();
    let (_, m) = encrypt(to_bob, b"x");
    let mut raw = vodozemac::base64_decode(&m).unwrap();
    raw[0] = 4;
    assert_eq!(inbound(bob, &ok, &vodozemac::base64_encode(&raw)).err(), Some(TACKY_OLM_E_ENCODING));
    // Session decrypt: a type other than 0 and 1, bad base64, a bad body.
    assert_eq!(decrypt(to_bob, 2, &m).err(), Some(TACKY_OLM_E_ENCODING));
    assert_eq!(decrypt(to_bob, -1, &m).err(), Some(TACKY_OLM_E_ENCODING));
    assert_eq!(decrypt(to_bob, 1, "!").err(), Some(TACKY_OLM_E_ENCODING));
    assert_eq!(decrypt(to_bob, 1, "AwoA").err(), Some(TACKY_OLM_E_ENCODING));
    // Text that is not UTF-8 where base64 is wanted.
    let bad = [0xffu8, 0];
    let mut session = null_mut();
    let rc = unsafe { tacky_olm_session_outbound(alice, bad.as_ptr().cast(), bad.as_ptr().cast(), &mut session) };
    assert_eq!(rc, TACKY_OLM_E_ENCODING);
    // Pickles that are not pickles.
    let junk = b"{\"not\":\"a pickle\"}";
    let (mut a, mut s, mut g, mut i) = (null_mut(), null_mut(), null_mut(), null_mut());
    unsafe {
        assert_eq!(tacky_olm_account_from_bytes(junk.as_ptr(), junk.len(), &mut a), TACKY_OLM_E_ENCODING);
        assert_eq!(tacky_olm_session_from_bytes(junk.as_ptr(), junk.len(), &mut s), TACKY_OLM_E_ENCODING);
        assert_eq!(tacky_olm_group_from_bytes(junk.as_ptr(), junk.len(), &mut g), TACKY_OLM_E_ENCODING);
        assert_eq!(tacky_olm_inbound_from_bytes(junk.as_ptr(), junk.len(), &mut i), TACKY_OLM_E_ENCODING);
        assert_eq!(tacky_olm_account_from_bytes(null(), 0, &mut a), TACKY_OLM_E_ENCODING, "nothing is not a pickle");
        tacky_olm_session_free(to_bob);
        tacky_olm_account_free(alice);
        tacky_olm_account_free(bob);
    }
}

#[test]
fn null_everywhere() {
    let n = TACKY_OLM_E_NULL;
    let mut len = 0usize;
    let mut kind = 0;
    let mut index = 0u32;
    let s = c("AAAA");
    let account = new_account();
    let mut key43 = [0 as c_char; 43];
    let mut sig = [0 as c_char; 86];
    let mut six = [0u8; 6];
    unsafe {
        // Handles.
        assert_eq!(tacky_olm_account_new(null_mut()), n);
        assert_eq!(tacky_olm_account_from_bytes(b"{}".as_ptr(), 2, null_mut()), n);
        assert_eq!(tacky_olm_account_from_bytes(null(), 5, &mut null_mut()), n);
        assert_eq!(tacky_olm_account_to_bytes(null(), null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_account_curve25519(null(), key43.as_mut_ptr()), n);
        assert_eq!(tacky_olm_account_curve25519(account, null_mut()), n);
        assert_eq!(tacky_olm_account_ed25519(null(), key43.as_mut_ptr()), n);
        assert_eq!(tacky_olm_account_sign(null(), null(), 0, sig.as_mut_ptr()), n);
        assert_eq!(tacky_olm_account_sign(account, null(), 0, null_mut()), n);
        assert_eq!(tacky_olm_account_generate_one_time_keys(null_mut(), 1), n);
        assert_eq!(tacky_olm_account_one_time_keys(null(), null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_account_generate_fallback_key(null_mut()), n);
        assert_eq!(tacky_olm_account_fallback_key(null(), null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_account_forget_fallback_key(null_mut()), n);
        assert_eq!(tacky_olm_account_mark_published(null_mut()), n);
        assert_eq!(tacky_olm_account_max_one_time_keys(null()), 0);
        // The out_cap convention: no out_len, or no out with room claimed.
        assert_eq!(tacky_olm_account_to_bytes(account, null_mut(), 0, null_mut()), n);
        assert_eq!(tacky_olm_account_to_bytes(account, null_mut(), 10, &mut len), n);
        assert_eq!(tacky_olm_session_outbound(null_mut(), s.as_ptr(), s.as_ptr(), &mut null_mut()), n);
        assert_eq!(tacky_olm_session_outbound(account, null(), s.as_ptr(), &mut null_mut()), n);
        assert_eq!(tacky_olm_session_outbound(account, s.as_ptr(), s.as_ptr(), null_mut()), n);
        assert_eq!(tacky_olm_session_inbound(null_mut(), s.as_ptr(), s.as_ptr(), &mut null_mut(), null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_session_inbound(account, s.as_ptr(), null(), &mut null_mut(), null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_session_id(null(), key43.as_mut_ptr()), n);
        assert_eq!(tacky_olm_session_encrypt(null_mut(), null(), 0, &mut kind, null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_session_decrypt(null_mut(), 0, s.as_ptr(), null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_session_has_received(null()), 0);
        assert_eq!(tacky_olm_session_to_bytes(null(), null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_session_from_bytes(b"{}".as_ptr(), 2, null_mut()), n);
        assert_eq!(tacky_olm_group_new(null_mut()), n);
        assert_eq!(tacky_olm_group_id(null(), key43.as_mut_ptr()), n);
        assert_eq!(tacky_olm_group_session_key(null(), null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_group_encrypt(null_mut(), null(), 0, null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_group_index(null()), 0);
        assert_eq!(tacky_olm_group_to_bytes(null(), null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_group_from_bytes(b"{}".as_ptr(), 2, null_mut()), n);
        assert_eq!(tacky_olm_inbound_new(null(), &mut null_mut()), n);
        assert_eq!(tacky_olm_inbound_new(s.as_ptr(), null_mut()), n);
        assert_eq!(tacky_olm_inbound_import(null(), &mut null_mut()), n);
        assert_eq!(tacky_olm_inbound_id(null(), key43.as_mut_ptr()), n);
        assert_eq!(tacky_olm_inbound_decrypt(null_mut(), s.as_ptr(), &mut index, null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_inbound_export(null(), 0, null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_inbound_first_index(null()), 0);
        assert_eq!(tacky_olm_inbound_to_bytes(null(), null_mut(), 0, &mut len), n);
        assert_eq!(tacky_olm_inbound_from_bytes(b"{}".as_ptr(), 2, null_mut()), n);
        assert_eq!(tacky_olm_verify(null(), null(), 0, s.as_ptr()), n);
        assert_eq!(tacky_olm_verify(s.as_ptr(), null(), 3, s.as_ptr()), n);
        assert_eq!(tacky_olm_sas_new(null_mut()), n);
        assert_eq!(tacky_olm_sas_public_key(null(), key43.as_mut_ptr()), n);
        assert_eq!(tacky_olm_sas_establish(null_mut(), s.as_ptr()), n);
        assert_eq!(tacky_olm_sas_bytes(null(), null(), 0, six.as_mut_ptr()), n);
        assert_eq!(tacky_olm_sas_mac(null(), null(), 0, null(), 0, key43.as_mut_ptr()), n);
        assert_eq!(tacky_olm_sas_verify_mac(null(), null(), 0, null(), 0, s.as_ptr()), n);
        // An established SAS with no room for its results.
        let (a, b) = (new_sas(), new_sas());
        assert_eq!(establish(a, &sas_key(b).unwrap()), 0);
        assert_eq!(tacky_olm_sas_bytes(a, null(), 0, null_mut()), n);
        assert_eq!(tacky_olm_sas_mac(a, null(), 0, null(), 0, null_mut()), n);
        assert_eq!(tacky_olm_sas_verify_mac(a, null(), 0, null(), 0, null()), n);
        // The frees ignore NULL.
        tacky_olm_account_free(null_mut());
        tacky_olm_session_free(null_mut());
        tacky_olm_group_free(null_mut());
        tacky_olm_inbound_free(null_mut());
        tacky_olm_sas_free(null_mut());
        tacky_olm_keypair_free(null_mut());
        assert_eq!(tacky_olm_keypair_new(null_mut()), n);
        assert_eq!(tacky_olm_keypair_from_seed(null(), &mut null_mut()), n);
        assert_eq!(tacky_olm_keypair_from_seed([0u8; 32].as_ptr(), null_mut()), n);
        assert_eq!(tacky_olm_keypair_public(null(), key43.as_mut_ptr()), n);
        assert_eq!(tacky_olm_keypair_sign(null(), null(), 0, sig.as_mut_ptr()), n);
        tacky_olm_sas_free(a);
        tacky_olm_sas_free(b);
        tacky_olm_account_free(account);
    }
}

/// The length-delimited fields of a protobuf message, (tag byte, bytes):
/// all an Olm pre-key message has.
fn fields(mut bytes: &[u8]) -> Vec<(u8, Vec<u8>)> {
    let mut out = Vec::new();
    while let Some((&tag, rest)) = bytes.split_first() {
        let (mut len, mut shift, mut used) = (0usize, 0, 0);
        for &b in rest {
            len |= usize::from(b & 0x7f) << shift;
            shift += 7;
            used += 1;
            if b & 0x80 == 0 {
                break;
            }
        }
        out.push((tag, rest[used..used + len].to_vec()));
        bytes = &rest[used + len..];
    }
    out
}

fn encode(version: u8, fields: &[(u8, Vec<u8>)]) -> Vec<u8> {
    let mut out = vec![version];
    for (tag, value) in fields {
        out.push(*tag);
        let mut len = value.len();
        while len >= 0x80 {
            out.push((len as u8 & 0x7f) | 0x80);
            len >>= 7;
        }
        out.push(len as u8);
        out.extend_from_slice(value);
    }
    out
}

#[test]
fn a_pre_key_message_of_another_session_version() {
    // vodozemac's version 2 (an inner message of version 4, its MAC 32
    // bytes), which Matrix does not use: refused as a message of another
    // protocol, before any key is touched.
    let (alice, bob) = (new_account(), new_account());
    unsafe { tacky_olm_account_generate_one_time_keys(bob, 1) };
    let to_bob = outbound(alice, &curve(bob), &one_time_keys(bob)[0].1).unwrap();
    let (_, m) = encrypt(to_bob, b"x");
    let raw = vodozemac::base64_decode(&m).unwrap();
    let mut parts = fields(&raw[1..]);
    assert_eq!(parts.iter().map(|(t, _)| *t).collect::<Vec<_>>(), [0x0a, 0x12, 0x1a, 0x22]);
    let inner = &mut parts[3].1;
    inner[0] = 4;
    inner.extend_from_slice(&[0; 24]);
    let forged = vodozemac::base64_encode(encode(raw[0], &parts));
    assert_eq!(inbound(bob, &curve(alice), &forged).err(), Some(TACKY_OLM_E_ENCODING));
    // The one-time key is still there for the real message.
    assert_eq!(inbound(bob, &curve(alice), &m).unwrap().1, b"x");
    unsafe {
        tacky_olm_session_free(to_bob);
        tacky_olm_account_free(alice);
        tacky_olm_account_free(bob);
    }
}

fn hex(text: &str) -> Vec<u8> {
    (0..text.len()).step_by(2).map(|i| u8::from_str_radix(&text[i..i + 2], 16).unwrap()).collect()
}

fn chars(chars: &[c_char]) -> String {
    chars.iter().map(|&b| b as u8 as char).collect()
}

#[test]
fn keypairs() {
    // RFC 8032, section 7.1, TEST 1: the seed's public key, and the
    // signature of the empty message, which Ed25519 makes deterministically.
    let seed = hex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60");
    let public = hex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a");
    let signature = hex(concat!(
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
    ));
    let mut k = null_mut();
    let (mut key, mut sig) = ([0 as c_char; 43], [0 as c_char; 86]);
    unsafe {
        assert_eq!(tacky_olm_keypair_from_seed(seed.as_ptr(), &mut k), 0);
        assert_eq!(tacky_olm_keypair_public(k, key.as_mut_ptr()), 0);
        assert_eq!(chars(&key), vodozemac::base64_encode(&public));
        assert_eq!(tacky_olm_keypair_sign(k, null(), 0, sig.as_mut_ptr()), 0);
        assert_eq!(chars(&sig), vodozemac::base64_encode(&signature));
        assert_eq!(tacky_olm_keypair_public(k, null_mut()), TACKY_OLM_E_NULL);
        assert_eq!(tacky_olm_keypair_sign(k, null(), 0, null_mut()), TACKY_OLM_E_NULL);
        tacky_olm_keypair_free(k);

        // A fresh one signs what verify accepts under its public key.
        let mut fresh = null_mut();
        assert_eq!(tacky_olm_keypair_new(&mut fresh), 0);
        let message = br#"{"keys":{},"usage":["master"],"user_id":"@a:b"}"#;
        assert_eq!(tacky_olm_keypair_public(fresh, key.as_mut_ptr()), 0);
        assert_eq!(tacky_olm_keypair_sign(fresh, message.as_ptr(), message.len(), sig.as_mut_ptr()), 0);
        let (k, s) = (c(&chars(&key)), c(&chars(&sig)));
        assert_eq!(tacky_olm_verify(k.as_ptr(), message.as_ptr(), message.len(), s.as_ptr()), 0);
        tacky_olm_keypair_free(fresh);
    }
}

#[test]
fn a_key_backup() {
    let mut secret = [0u8; 32];
    assert_eq!(unsafe { tacky_olm_backup_new(secret.as_mut_ptr()) }, 0);
    let mut again = [0u8; 32];
    assert_eq!(unsafe { tacky_olm_backup_new(again.as_mut_ptr()) }, 0);
    assert_ne!(secret, again);
    let public = key(|out| unsafe { tacky_olm_backup_public(secret.as_ptr(), out) });
    let pc = c(&public);
    let plain = br#"{"algorithm":"m.megolm.v1.aes-sha2","session_key":"x"}"#;
    let sealed = fetch(|o, n, l| unsafe { tacky_olm_backup_encrypt(pc.as_ptr(), plain.as_ptr(), plain.len(), o, n, l) });
    let sealed = text(sealed.unwrap());
    assert!(sealed.starts_with(r#"{"ciphertext":""#) && sealed.contains(r#"","ephemeral":""#) && sealed.contains(r#"","mac":""#));
    let field = |k: &str| {
        let start = sealed.find(&format!("\"{k}\":\"")).unwrap() + k.len() + 4;
        c(&sealed[start..start + sealed[start..].find('"').unwrap()])
    };
    let (eph, mac, ct) = (field("ephemeral"), field("mac"), field("ciphertext"));
    let open = |secret: &[u8; 32], eph: &CString, mac: &CString, ct: &CString| {
        fetch(|o, n, l| unsafe { tacky_olm_backup_decrypt(secret.as_ptr(), eph.as_ptr(), mac.as_ptr(), ct.as_ptr(), o, n, l) })
    };
    assert_eq!(open(&secret, &eph, &mac, &ct).unwrap(), plain);
    assert_eq!(open(&again, &eph, &mac, &ct), Err(TACKY_OLM_E_CRYPTO));
    // A ciphertext cut short no longer unpads; one that is no base64 does
    // not decode; an ephemeral key of 31 bytes is no key.
    let block = vodozemac::base64_decode(ct.to_str().unwrap()).unwrap();
    let short = c(&vodozemac::base64_encode(&block[..16]));
    assert_eq!(open(&secret, &eph, &mac, &short), Err(TACKY_OLM_E_CRYPTO));
    assert_eq!(open(&secret, &eph, &mac, &c("!!")), Err(TACKY_OLM_E_ENCODING));
    assert_eq!(open(&secret, &c("AAAA"), &mac, &ct), Err(TACKY_OLM_E_ENCODING));
    // A public key of small order (all zeroes) makes no shared secret.
    let zero = c("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA");
    let mut len = 0;
    assert_eq!(unsafe { tacky_olm_backup_encrypt(zero.as_ptr(), plain.as_ptr(), plain.len(), null_mut(), 0, &mut len) }, TACKY_OLM_E_CRYPTO);
    assert_eq!(unsafe { tacky_olm_backup_encrypt(c("nope").as_ptr(), plain.as_ptr(), plain.len(), null_mut(), 0, &mut len) }, TACKY_OLM_E_ENCODING);

    let recovery = text(fetch(|o, n, l| unsafe { tacky_olm_recovery_key_encode(secret.as_ptr(), o, n, l) }).unwrap());
    assert_eq!(recovery.len(), 59);
    let mut back = [0u8; 32];
    assert_eq!(unsafe { tacky_olm_recovery_key_decode(c(&recovery).as_ptr(), back.as_mut_ptr()) }, 0);
    assert_eq!(back, secret);
    let typo = recovery.replacen(|ch: char| ch.is_ascii_alphanumeric(), "1", 1);
    if typo != recovery {
        assert_eq!(unsafe { tacky_olm_recovery_key_decode(c(&typo).as_ptr(), back.as_mut_ptr()) }, TACKY_OLM_E_ENCODING);
    }
    assert_eq!(unsafe { tacky_olm_recovery_key_decode(c("Es").as_ptr(), back.as_mut_ptr()) }, TACKY_OLM_E_ENCODING);

    assert_eq!(unsafe { tacky_olm_backup_new(null_mut()) }, TACKY_OLM_E_NULL);
    assert_eq!(unsafe { tacky_olm_backup_public(null(), null_mut()) }, TACKY_OLM_E_NULL);
    assert_eq!(unsafe { tacky_olm_backup_public(secret.as_ptr(), null_mut()) }, TACKY_OLM_E_NULL);
    assert_eq!(unsafe { tacky_olm_recovery_key_decode(null(), back.as_mut_ptr()) }, TACKY_OLM_E_NULL);
    assert_eq!(unsafe { tacky_olm_recovery_key_decode(c(&recovery).as_ptr(), null_mut()) }, TACKY_OLM_E_NULL);
    let mut len = 0;
    assert_eq!(unsafe { tacky_olm_recovery_key_encode(null(), null_mut(), 0, &mut len) }, TACKY_OLM_E_NULL);
    assert_eq!(unsafe { tacky_olm_backup_decrypt(null(), eph.as_ptr(), mac.as_ptr(), ct.as_ptr(), null_mut(), 0, &mut len) }, TACKY_OLM_E_NULL);
}
