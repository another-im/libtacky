//! The C ABI called as C calls it: raw pointers, NULL where C would pass
//! NULL, and status codes. A whole exchange between two devices through the
//! ABI alone, and every code the header documents that an input can
//! provoke; what the ratchet does with the bytes is the modules' business
//! and is tested there. Two codes no input reaches: TACKY_OMEMO_E_RANDOM
//! (the operating system's generator does not fail on demand) and
//! TACKY_OMEMO_E_INTERNAL from a panic caught at the boundary; src/ffi.rs's
//! unit tests reach both, and the Tcl binding's fault suite answers them
//! through the binding.

use std::collections::BTreeSet;
use std::ffi::c_int;
use std::process::Command;
use std::ptr::{null, null_mut};

use tacky_omemo::ffi::*;
use tacky_omemo::session::AnySession;
use tacky_omemo::store::Store;

type Omemo = AnySession;

/// A result fetched as C fetches one: asked for with no room, to learn its
/// length, then with room. That the first call changed nothing is what lets
/// the second succeed: an advanced session would refuse a message twice.
fn fetch(mut call: impl FnMut(*mut u8, usize, *mut usize) -> c_int) -> Result<Vec<u8>, c_int> {
    let mut len = usize::MAX;
    match call(null_mut(), 0, &mut len) {
        0 => return Ok(Vec::new()),
        TACKY_OMEMO_E_LENGTH => {}
        error => return Err(error),
    }
    let mut out = vec![0; len];
    match call(out.as_mut_ptr(), len, &mut len) {
        0 => Ok(out),
        error => Err(error),
    }
}

fn new_store() -> *mut Store {
    let mut store = null_mut();
    assert_eq!(unsafe { tacky_omemo_store_new(&mut store) }, 0);
    store
}

fn identity(store: *const Store) -> [u8; 32] {
    let mut key = [0; 32];
    assert_eq!(unsafe { tacky_omemo_store_identity(store, &mut key) }, 0);
    key
}

/// The bundle's signed pre-key id, key and signature, and its pre-keys.
fn bundle(store: *const Store) -> (u32, [u8; 32], [u8; 64], Vec<Prekey>) {
    let (mut id, mut key, mut signature) = (0, [0; 32], [0; 64]);
    let mut prekeys = vec![Prekey { id: 0, key: [0; 32] }; 100];
    let mut len = 0;
    let rc = unsafe { tacky_omemo_store_bundle(store, &mut id, &mut key, &mut signature, prekeys.as_mut_ptr(), 100, &mut len) };
    assert_eq!(rc, 0);
    prekeys.truncate(len);
    (id, key, signature, prekeys)
}

fn initiate(store: *const Store, peer: *const Store) -> *mut Omemo {
    let (id, key, signature, prekeys) = bundle(peer);
    let mut session = null_mut();
    let rc = unsafe { tacky_omemo_session_initiate(store, &identity(peer), id, &key, &signature, prekeys[0].id, &prekeys[0].key, &mut session) };
    assert_eq!(rc, 0);
    session
}

fn encrypt(session: *mut Omemo, store: *const Store, key: &[u8]) -> (Vec<u8>, c_int) {
    let mut prekey = -1;
    let bytes = fetch(|out, cap, len| unsafe { tacky_omemo_session_encrypt_key(session, store, key.as_ptr(), key.len(), out, cap, len, &mut prekey) });
    (bytes.unwrap(), prekey)
}

fn decrypt(session: *mut Omemo, store: *mut Store, message: &[u8], prekey: c_int) -> Result<Vec<u8>, c_int> {
    let mut used = u32::MAX;
    let key = fetch(|out, cap, len| unsafe { tacky_omemo_session_decrypt_key(session, store, message.as_ptr(), message.len(), prekey, out, cap, len, &mut used) })?;
    assert_eq!(used, 0, "only an accept consumes a pre-key here");
    Ok(key)
}

fn store_bytes(store: *const Store) -> Vec<u8> {
    fetch(|out, cap, len| unsafe { tacky_omemo_store_to_bytes(store, out, cap, len) }).unwrap()
}

fn session_bytes(session: *const Omemo) -> Vec<u8> {
    fetch(|out, cap, len| unsafe { tacky_omemo_session_to_bytes(session, out, cap, len) }).unwrap()
}

/// Alice and Bob, through the ABI alone: a bundle, a pre-key message and its
/// payload, the pre-key consumed and refilled, replies, both persisted and
/// restored.
#[test]
fn alice_and_bob_talk_through_the_abi() {
    let (alice, bob) = (new_store(), new_store());
    let a = initiate(alice, bob);
    let prekey_id = bundle(bob).3[0].id;

    let text = b"Goldberg-Variationen, BWV 988";
    let (mut iv, mut material) = ([0; 12], [0; 32]);
    let payload = fetch(|out, cap, len| unsafe { tacky_omemo_payload_seal(text.as_ptr(), text.len(), &mut iv, &mut material, out, cap, len) }).unwrap();
    let (message, prekey) = encrypt(a, alice, &material);
    assert_eq!(prekey, 1);

    let mut b = null_mut();
    let mut used = 0;
    let key = fetch(|out, cap, len| unsafe { tacky_omemo_session_accept(bob, message.as_ptr(), message.len(), &mut b, out, cap, len, &mut used) });
    assert_eq!((key.as_deref(), used), (Ok(&material[..]), prekey_id));
    let plain = fetch(|out, cap, len| unsafe { tacky_omemo_payload_open(material.as_ptr(), 32, iv.as_ptr(), 12, payload.as_ptr(), payload.len(), out, cap, len) });
    assert_eq!(plain.unwrap(), text);

    let mut made = 0;
    assert_eq!(unsafe { tacky_omemo_store_refill_prekeys(bob, &mut made) }, 0);
    assert_eq!(made, 1);
    assert!(bundle(bob).3.iter().all(|prekey| prekey.id != prekey_id));

    let mut remote = [0; 32];
    assert_eq!(unsafe { tacky_omemo_session_remote_identity(b, &mut remote) }, 0);
    assert_eq!(remote, identity(alice));

    let (reply, prekey) = encrypt(b, bob, b"reply");
    assert_eq!(prekey, 0);
    assert_eq!(decrypt(a, alice, &reply, 0).unwrap(), b"reply");
    let (next, prekey) = encrypt(a, alice, b"no longer a pre-key message");
    assert_eq!(prekey, 0);

    // Everything put away and taken out again.
    let mut restored = [null_mut(); 2];
    let mut stores = [null_mut(); 2];
    unsafe {
        for (i, (session, store)) in [(a, alice), (b, bob)].into_iter().enumerate() {
            let (session_bytes, store_bytes) = (session_bytes(session), store_bytes(store));
            assert_eq!(tacky_omemo_session_from_bytes(session_bytes.as_ptr(), session_bytes.len(), &mut restored[i]), 0);
            assert_eq!(tacky_omemo_store_from_bytes(store_bytes.as_ptr(), store_bytes.len(), &mut stores[i]), 0);
            tacky_omemo_session_free(session);
            tacky_omemo_store_free(store);
        }
    }
    let ([a, b], [alice, bob]) = (restored, stores);
    assert_eq!(decrypt(b, bob, &next, 0).unwrap(), b"no longer a pre-key message");
    let (heartbeat, _) = encrypt(b, bob, &[]);
    assert_eq!(decrypt(a, alice, &heartbeat, 0).unwrap(), b"");
    unsafe {
        for (session, store) in [(a, alice), (b, bob)] {
            tacky_omemo_session_free(session);
            tacky_omemo_store_free(store);
        }
    }
}

#[test]
fn stores_refuse_null_and_what_they_did_not_write() {
    let store = new_store();
    let bytes = store_bytes(store);
    let mut out = null_mut();
    let mut len = 0;
    let (mut id, mut key, mut signature, mut made, mut fingerprint) = (7, [0; 32], [0; 64], 0, [0; 64]);
    let mut prekeys = vec![Prekey { id: 0, key: [0; 32] }; 99];
    unsafe {
        assert_eq!(tacky_omemo_store_new(null_mut()), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_store_from_bytes(b"\xff".as_ptr(), 1, &mut out), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_store_from_bytes(null(), 0, &mut out), TACKY_OMEMO_E_ENCODING, "the empty record");
        assert_eq!(tacky_omemo_store_from_bytes(null(), 1, &mut out), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_store_from_bytes(bytes.as_ptr(), bytes.len(), null_mut()), TACKY_OMEMO_E_NULL);
        assert!(out.is_null());
        assert_eq!(tacky_omemo_store_to_bytes(null(), null_mut(), 0, &mut len), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_store_to_bytes(store, null_mut(), 0, null_mut()), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_store_to_bytes(store, null_mut(), bytes.len(), &mut len), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_store_identity(store, null_mut()), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_store_identity(null(), &mut key), TACKY_OMEMO_E_NULL);

        // One entry short: the length comes back, nothing else is written.
        let rc = tacky_omemo_store_bundle(store, &mut id, &mut key, &mut signature, prekeys.as_mut_ptr(), 99, &mut len);
        assert_eq!((rc, len, id, prekeys[0].id), (TACKY_OMEMO_E_LENGTH, 100, 7, 0));
        let rc = tacky_omemo_store_bundle(store, null_mut(), &mut key, &mut signature, prekeys.as_mut_ptr(), 99, &mut len);
        assert_eq!(rc, TACKY_OMEMO_E_NULL);

        assert_eq!(tacky_omemo_store_refill_prekeys(store, &mut made), 0);
        assert_eq!(made, 0);
        assert_eq!(tacky_omemo_store_refill_prekeys(store, null_mut()), TACKY_OMEMO_E_NULL);
        let (before, ..) = bundle(store);
        assert_eq!(tacky_omemo_store_rotate_signed_prekey(store), 0);
        assert_ne!(bundle(store).0, before);
        assert_eq!(tacky_omemo_store_rotate_signed_prekey(null_mut()), TACKY_OMEMO_E_NULL);

        let identity = identity(store);
        assert_eq!(tacky_omemo_fingerprint(&identity, &mut fingerprint), 0);
        let hex: String = identity.iter().map(|byte| format!("{byte:02x}")).collect();
        assert_eq!(fingerprint, hex.as_bytes());
        assert_eq!(tacky_omemo_fingerprint(null(), &mut fingerprint), TACKY_OMEMO_E_NULL);

        // Signatures by the identity, beyond the ratchet's own.
        let message = b"Sig(IK, data)";
        assert_eq!(tacky_omemo_store_sign(store, message.as_ptr(), message.len(), &mut signature), 0);
        assert_eq!(tacky_omemo_verify(&identity, message.as_ptr(), message.len(), &signature), 0);
        assert_eq!(tacky_omemo_verify(&identity, message.as_ptr(), message.len() - 1, &signature), TACKY_OMEMO_E_CRYPTO);
        assert_eq!(tacky_omemo_verify(&[0xff; 32], message.as_ptr(), message.len(), &signature), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_store_sign(store, null(), 1, &mut signature), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_verify(&identity, message.as_ptr(), message.len(), null()), TACKY_OMEMO_E_NULL);

        tacky_omemo_store_free(store);
        tacky_omemo_store_free(null_mut());
    }
}

#[test]
fn initiate_checks_the_bundle() {
    let (alice, bob) = (new_store(), new_store());
    let (id, key, mut signature, _) = bundle(bob);
    let peer = identity(bob);
    let mut session = null_mut();
    unsafe {
        // A bundle without pre-keys is still a bundle.
        assert_eq!(tacky_omemo_session_initiate(alice, &peer, id, &key, &signature, 0, null(), &mut session), 0);
        tacky_omemo_session_free(session);
        session = null_mut();
        assert_eq!(tacky_omemo_session_initiate(alice, null(), id, &key, &signature, 0, null(), &mut session), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_session_initiate(alice, &peer, id, &key, &signature, 0, null(), null_mut()), TACKY_OMEMO_E_NULL);
        signature[0] ^= 1;
        assert_eq!(tacky_omemo_session_initiate(alice, &peer, id, &key, &signature, 0, null(), &mut session), TACKY_OMEMO_E_CRYPTO);
        assert!(session.is_null());
        tacky_omemo_store_free(alice);
        tacky_omemo_store_free(bob);
    }
}

#[test]
fn accept_and_decrypt_refuse_and_change_nothing() {
    let (alice, bob) = (new_store(), new_store());
    let a = initiate(alice, bob);
    let (first, _) = encrypt(a, alice, b"first");
    let mut b = null_mut();
    let (mut key, mut len, mut used) = ([0; 32], 0, 0);
    unsafe {
        let mut accept = |message: &[u8], out: *mut *mut Omemo, used: *mut u32| {
            tacky_omemo_session_accept(bob, message.as_ptr(), message.len(), out, key.as_mut_ptr(), 32, &mut len, used)
        };
        assert_eq!(accept(b"\x33", &mut b, &mut used), TACKY_OMEMO_E_ENCODING);
        assert_eq!(accept(&first, null_mut(), &mut used), TACKY_OMEMO_E_NULL);
        assert_eq!(accept(&first, &mut b, null_mut()), TACKY_OMEMO_E_NULL);
        let mut tampered = first.clone();
        *tampered.last_mut().unwrap() ^= 1;
        let store = store_bytes(bob);
        assert_eq!(accept(&tampered, &mut b, &mut used), TACKY_OMEMO_E_CRYPTO);
        assert_eq!(store_bytes(bob), store, "the pre-key is still there");
        assert!(b.is_null());
        assert_eq!(accept(&first, &mut b, &mut used), 0);
        let mut again = null_mut();
        assert_eq!(accept(&first, &mut again, &mut used), TACKY_OMEMO_E_PREKEY, "the pre-key is gone");
    }

    // Bob has not answered: Alice's messages are still pre-key messages.
    let (second, _) = encrypt(a, alice, b"second");
    let session = session_bytes(b);
    let mut tampered = second.clone();
    *tampered.last_mut().unwrap() ^= 1;
    assert_eq!(decrypt(b, bob, &tampered, 1), Err(TACKY_OMEMO_E_CRYPTO));
    assert_eq!(decrypt(b, bob, &second, 0), Err(TACKY_OMEMO_E_ENCODING), "read as a plain message");
    assert_eq!(session_bytes(b), session);
    assert_eq!(decrypt(b, bob, &second, 1).unwrap(), b"second");
    assert_eq!(decrypt(b, bob, &second, 1), Err(TACKY_OMEMO_E_STATE), "unwrapped before");
    unsafe {
        assert_eq!(tacky_omemo_session_decrypt_key(b, bob, second.as_ptr(), second.len(), 0, key.as_mut_ptr(), 32, &mut len, null_mut()), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_session_decrypt_key(b, null_mut(), second.as_ptr(), second.len(), 0, key.as_mut_ptr(), 32, &mut len, &mut used), TACKY_OMEMO_E_NULL);
        for (session, store) in [(a, alice), (b, bob)] {
            tacky_omemo_session_free(session);
            tacky_omemo_store_free(store);
        }
    }
}

/// The two refusals a peer's message may earn before any check, each with
/// nothing changed, and the restart that mends a real one while keeping the
/// session that still works.
#[test]
fn gap_and_prekey_refuse_and_a_restart_keeps_the_session() {
    let (alice, bob) = (new_store(), new_store());
    let a = initiate(alice, bob);
    let (first, _) = encrypt(a, alice, b"first");
    let mut b = null_mut();
    let mut used = 0;
    fetch(|out, cap, len| unsafe { tacky_omemo_session_accept(bob, first.as_ptr(), first.len(), &mut b, out, cap, len, &mut used) }).unwrap();
    let (reply, _) = encrypt(b, bob, b"reply");
    decrypt(a, alice, &reply, 0).unwrap();

    let (session, store) = (session_bytes(b), store_bytes(bob));
    // A key exchange naming a one-time pre-key Bob never had.
    let (id, key, signature, prekeys) = bundle(bob);
    let mut forged = null_mut();
    let rc = unsafe { tacky_omemo_session_initiate(alice, &identity(bob), id, &key, &signature, u32::MAX, &prekeys[0].key, &mut forged) };
    assert_eq!(rc, 0);
    let (exchange, _) = encrypt(forged, alice, b"never read");
    assert_eq!(decrypt(b, bob, &exchange, 1), Err(TACKY_OMEMO_E_PREKEY));
    assert_eq!((session_bytes(b), store_bytes(bob)), (session, store), "nothing changed");

    // Bob starts over from Alice's bundle; her message under the old state
    // still reads, and so does the next one once she has his key exchange.
    let session = session_bytes(b);
    let (other, other_key, other_signature, _) = bundle(bob);
    let rc = unsafe { tacky_omemo_session_restart(b, bob, &identity(bob), other, &other_key, &other_signature, 0, null()) };
    assert_eq!(rc, TACKY_OMEMO_E_IDENTITY, "a valid bundle of another identity than the session's");
    assert_eq!(session_bytes(b), session);
    let (id, key, signature, prekeys) = bundle(alice);
    assert_eq!(unsafe { tacky_omemo_session_restart(b, bob, &identity(alice), id, &key, &signature, 0, &prekeys[0].key) }, TACKY_OMEMO_E_ENCODING);
    assert_eq!(unsafe { tacky_omemo_session_restart(null_mut(), bob, &identity(alice), id, &key, &signature, 0, null()) }, TACKY_OMEMO_E_NULL);
    assert_eq!(unsafe { tacky_omemo_session_restart_pending(b) }, 0);
    assert_eq!(unsafe { tacky_omemo_session_restart(b, bob, &identity(alice), id, &key, &signature, prekeys[0].id, &prekeys[0].key) }, 0);
    assert_eq!(unsafe { (tacky_omemo_session_restart_pending(b), tacky_omemo_session_restart_pending(null())) }, (1, 0));
    let (heal, prekey) = encrypt(b, bob, b"");
    assert_eq!(prekey, 1);
    let (old, _) = encrypt(a, alice, b"under the old state");
    assert_eq!(decrypt(b, bob, &old, 0).unwrap(), b"under the old state");
    let mut used = u32::MAX;
    let key = fetch(|out, cap, len| unsafe { tacky_omemo_session_decrypt_key(a, alice, heal.as_ptr(), heal.len(), 1, out, cap, len, &mut used) });
    assert_eq!((key.unwrap(), used), (Vec::new(), prekeys[0].id), "Alice starts over from it");
    let (new, _) = encrypt(a, alice, b"under the new state");
    assert_eq!(decrypt(b, bob, &new, 0).unwrap(), b"under the new state");

    // 2001 messages ahead of Bob's chain.
    let ahead = (0..2002).map(|_| encrypt(a, alice, b"k").0).last().unwrap();
    let (session, store) = (session_bytes(b), store_bytes(bob));
    assert_eq!(decrypt(b, bob, &ahead, 0), Err(TACKY_OMEMO_E_GAP));
    assert_eq!((session_bytes(b), store_bytes(bob)), (session, store), "nothing changed");
    unsafe {
        for session in [a, b, forged] {
            tacky_omemo_session_free(session);
        }
        tacky_omemo_store_free(alice);
        tacky_omemo_store_free(bob);
    }
}

#[test]
fn a_restart_from_another_identity_is_refused() {
    let (alice, bob, mallory) = (new_store(), new_store(), new_store());
    let a = initiate(alice, bob);
    let (first, _) = encrypt(a, alice, b"first");
    let mut b = null_mut();
    let mut used = 0;
    fetch(|out, cap, len| unsafe { tacky_omemo_session_accept(bob, first.as_ptr(), first.len(), &mut b, out, cap, len, &mut used) }).unwrap();
    let m = initiate(mallory, bob);
    let (claim, prekey) = encrypt(m, mallory, b"it is me, alice");
    assert_eq!(prekey, 1);
    let (session, store) = (session_bytes(b), store_bytes(bob));
    let (mut key, mut len, mut identity) = ([0; 32], 0, [0; 32]);
    let rc = unsafe { tacky_omemo_session_decrypt_key(b, bob, claim.as_ptr(), claim.len(), 1, key.as_mut_ptr(), 32, &mut len, &mut used) };
    assert_eq!(rc, TACKY_OMEMO_E_IDENTITY);
    assert_eq!((session_bytes(b), store_bytes(bob)), (session, store), "nothing changed, no pre-key spent");
    unsafe {
        assert_eq!(tacky_omemo_session_remote_identity(b, &mut identity), 0);
        assert_eq!(identity, self::identity(alice));
        // What it claims, for the host to record.
        assert_eq!(tacky_omemo_prekey_message_identity(claim.as_ptr(), claim.len(), &mut identity), 0);
        assert_eq!(identity, self::identity(mallory));
        assert_eq!(tacky_omemo_prekey_message_identity(b"\x33".as_ptr(), 1, &mut identity), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_prekey_message_identity(claim.as_ptr(), claim.len(), null_mut()), TACKY_OMEMO_E_NULL);
        for (session, store) in [(a, alice), (b, bob), (m, mallory)] {
            tacky_omemo_session_free(session);
            tacky_omemo_store_free(store);
        }
    }
}

#[test]
fn lookahead_reads_the_cost_of_an_unwrap_and_refuses_null() {
    let (alice, bob) = (new_store(), new_store());
    let a = initiate(alice, bob);
    let (first, _) = encrypt(a, alice, b"first");
    let mut b = null_mut();
    let mut used = 0;
    fetch(|out, cap, len| unsafe { tacky_omemo_session_accept(bob, first.as_ptr(), first.len(), &mut b, out, cap, len, &mut used) }).unwrap();
    let (reply, _) = encrypt(b, bob, b"reply");
    decrypt(a, alice, &reply, 0).unwrap();
    // Alice's next chain is a ratchet step for Bob, its first chain read.
    let sent: Vec<_> = (0..3).map(|_| encrypt(a, alice, b"k").0).collect();
    let mut ahead = tacky_omemo::ffi::Lookahead { derive: 9, fits: 9, step: 9, fresh: 9 };
    let before = session_bytes(b);
    unsafe {
        assert_eq!(tacky_omemo_session_lookahead(b, sent[2].as_ptr(), sent[2].len(), 0, &mut ahead), 0);
        assert_eq!(ahead, tacky_omemo::ffi::Lookahead { derive: 2, fits: 1, step: 1, fresh: 0 });
        assert_eq!(session_bytes(b), before);
        assert_eq!(tacky_omemo_session_lookahead(null(), sent[2].as_ptr(), sent[2].len(), 0, &mut ahead), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_session_lookahead(b, sent[2].as_ptr(), sent[2].len(), 0, null_mut()), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_session_lookahead(b, null(), 1, 0, &mut ahead), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_session_lookahead(b, b"\xff".as_ptr(), 1, 0, &mut ahead), TACKY_OMEMO_E_ENCODING);
        // A key exchange from a device Bob holds no session with.
        let other = new_store();
        let o = initiate(other, bob);
        let (exchange, prekey) = encrypt(o, other, b"fresh");
        assert_eq!(prekey, 1);
        assert_eq!(tacky_omemo_prekey_message_lookahead_profile(TACKY_OMEMO_PROFILE_LEGACY, exchange.as_ptr(), exchange.len(), &mut ahead), 0);
        assert_eq!(ahead, tacky_omemo::ffi::Lookahead { derive: 0, fits: 1, step: 0, fresh: 1 });
        assert_eq!(tacky_omemo_prekey_message_lookahead_profile(TACKY_OMEMO_PROFILE_LEGACY, sent[2].as_ptr(), sent[2].len(), &mut ahead), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_prekey_message_lookahead_profile(7, exchange.as_ptr(), exchange.len(), &mut ahead), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_prekey_message_lookahead_profile(TACKY_OMEMO_PROFILE_LEGACY, exchange.as_ptr(), exchange.len(), null_mut()), TACKY_OMEMO_E_NULL);
        tacky_omemo_session_free(o);
        tacky_omemo_store_free(other);
        for (session, store) in [(a, alice), (b, bob)] {
            tacky_omemo_session_free(session);
            tacky_omemo_store_free(store);
        }
    }
}

#[test]
fn sessions_refuse_null_and_what_they_did_not_write() {
    let (alice, bob) = (new_store(), new_store());
    let a = initiate(alice, bob);
    let bytes = session_bytes(a);
    let (mut out, mut len, mut prekey, mut key) = (null_mut(), 0, 0, [0; 32]);
    unsafe {
        assert_eq!(tacky_omemo_session_encrypt_key(a, alice, b"k".as_ptr(), 1, null_mut(), 0, &mut len, null_mut()), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_session_encrypt_key(null_mut(), alice, b"k".as_ptr(), 1, null_mut(), 0, &mut len, &mut prekey), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_session_remote_identity(a, null_mut()), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_session_remote_identity(null(), &mut key), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_session_to_bytes(null(), null_mut(), 0, &mut len), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_session_from_bytes(b"\xff".as_ptr(), 1, &mut out), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_session_from_bytes(bytes.as_ptr(), bytes.len(), null_mut()), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_session_from_bytes(null(), 1, &mut out), TACKY_OMEMO_E_NULL);
        assert!(out.is_null());
        assert_eq!(tacky_omemo_session_wants_heartbeat(null()), 0);
        tacky_omemo_session_free(null_mut());
    }

    // A heartbeat falls due after 53 unanswered messages.
    let (first, _) = encrypt(a, alice, b"first");
    let mut b = null_mut();
    let mut used = 0;
    fetch(|out, cap, len| unsafe { tacky_omemo_session_accept(bob, first.as_ptr(), first.len(), &mut b, out, cap, len, &mut used) }).unwrap();
    let (reply, _) = encrypt(b, bob, b"reply");
    decrypt(a, alice, &reply, 0).unwrap();
    for _ in 0..53 {
        assert_eq!(unsafe { tacky_omemo_session_wants_heartbeat(b) }, 0);
        let (message, _) = encrypt(a, alice, b"ping");
        decrypt(b, bob, &message, 0).unwrap();
    }
    assert_eq!(unsafe { tacky_omemo_session_wants_heartbeat(b) }, 1);
    unsafe {
        for (session, store) in [(a, alice), (b, bob)] {
            tacky_omemo_session_free(session);
            tacky_omemo_store_free(store);
        }
    }
}

#[test]
fn payloads_refuse_null_and_wrong_lengths() {
    let text = b"Kunst der Fuge";
    let (mut iv, mut material, mut out, mut len) = ([0; 12], [0; 32], [0u8; 32], 0);
    unsafe {
        let seal = |iv: *mut [u8; 12], material: *mut [u8; 32], out: *mut u8, cap, len: &mut usize| {
            tacky_omemo_payload_seal(text.as_ptr(), text.len(), iv, material, out, cap, len)
        };
        assert_eq!(seal(null_mut(), &mut material, out.as_mut_ptr(), 32, &mut len), TACKY_OMEMO_E_NULL);
        assert_eq!(seal(&mut iv, null_mut(), out.as_mut_ptr(), 32, &mut len), TACKY_OMEMO_E_NULL);
        assert_eq!(seal(&mut iv, &mut material, out.as_mut_ptr(), 13, &mut len), TACKY_OMEMO_E_LENGTH);
        assert_eq!((len, iv, material), (14, [0; 12], [0; 32]), "only the length is written");
        assert_eq!(seal(&mut iv, &mut material, out.as_mut_ptr(), 32, &mut len), 0);

        let open = |material: &[u8], iv: &[u8], ciphertext: *const u8| {
            let mut plain = [0; 14];
            let mut len = 0;
            tacky_omemo_payload_open(material.as_ptr(), material.len(), iv.as_ptr(), iv.len(), ciphertext, 14, plain.as_mut_ptr(), 14, &mut len)
        };
        assert_eq!(open(&material, &iv, out.as_ptr()), 0);
        assert_eq!(open(&material[..31], &iv, out.as_ptr()), TACKY_OMEMO_E_ENCODING);
        assert_eq!(open(&material, &iv[..11], out.as_ptr()), TACKY_OMEMO_E_ENCODING);
        assert_eq!(open(&material, &iv, null()), TACKY_OMEMO_E_NULL);
        material[31] ^= 1;
        assert_eq!(open(&material, &iv, out.as_ptr()), TACKY_OMEMO_E_CRYPTO);
    }
}

#[test]
fn header_and_source_name_the_same_functions() {
    let ident = |c: char| !(c.is_ascii_alphanumeric() || c == '_');
    let source = concat!(include_str!("../src/ffi.rs"), include_str!("../src/ffi_pq.rs"));
    let defined: BTreeSet<&str> = source.split("#[unsafe(no_mangle)]").skip(1).filter_map(|s| s.split_once(" fn ")?.1.split('(').next()).collect();
    let header = include_str!("../include/tacky_omemo.h");
    let code: String = header.split("/*").map(|s| s.split_once("*/").map_or(s, |(_, code)| code)).collect();
    let declared: BTreeSet<&str> = code.split('(').filter_map(|s| s.rsplit(ident).next()).filter(|name| name.starts_with("tacky_omemo_")).collect();
    assert_eq!(defined.len(), 42 + 17);
    assert_eq!(defined, declared);
}

/// The header's codes are the Rust's, and its pre-key entry is laid out as
/// `Prekey` is.
#[test]
fn header_codes_and_layout_match_the_source() {
    let header = include_str!("../include/tacky_omemo.h");
    let defined: Vec<(&str, c_int)> = header
        .lines()
        .filter_map(|line| line.strip_prefix("#define TACKY_OMEMO_E_"))
        .map(|rest| {
            let (name, value) = rest.split_once(char::is_whitespace).unwrap();
            (name, value.trim().trim_matches(|c| c == '(' || c == ')').parse().unwrap())
        })
        .collect();
    let source = [
        ("RANDOM", TACKY_OMEMO_E_RANDOM),
        ("ENCODING", TACKY_OMEMO_E_ENCODING),
        ("CRYPTO", TACKY_OMEMO_E_CRYPTO),
        ("STATE", TACKY_OMEMO_E_STATE),
        ("NULL", TACKY_OMEMO_E_NULL),
        ("LENGTH", TACKY_OMEMO_E_LENGTH),
        ("IDENTITY", TACKY_OMEMO_E_IDENTITY),
        ("GAP", TACKY_OMEMO_E_GAP),
        ("PREKEY", TACKY_OMEMO_E_PREKEY),
        ("INTERNAL", TACKY_OMEMO_E_INTERNAL),
        ("STALE", TACKY_OMEMO_E_STALE),
    ];
    assert_eq!(defined, source);
    assert!(header.contains("typedef struct tacky_omemo_prekey {\n    uint32_t id;\n    uint8_t key[32];\n} tacky_omemo_prekey_t;"));
    assert_eq!((std::mem::size_of::<Prekey>(), std::mem::align_of::<Prekey>(), std::mem::offset_of!(Prekey, key)), (36, 4, 4));
}

#[test]
fn a_failed_call_writes_nothing_not_even_the_length() {
    let store = new_store();
    let mut len = 4096;
    let rc = unsafe { tacky_omemo_store_to_bytes(store, null_mut(), len, &mut len) };
    assert_eq!((rc, len), (TACKY_OMEMO_E_NULL, 4096));
    unsafe { tacky_omemo_store_free(store) };
}

#[test]
fn signing_and_forgetting_through_the_abi() {
    let (alice, bob) = (new_store(), new_store());
    let mut signature = [7; 64];
    let key = [&[0x05][..], &identity(bob)[..]].concat();
    let (id, spk, sig, prekeys) = bundle(bob);
    let mut session = null_mut();
    let mut forgotten = -1;
    unsafe {
        // A key as either profile encodes it is not signed (33 bytes behind
        // 0x05, or 32 bytes); one byte more or less, or another first byte, is.
        assert_eq!(tacky_omemo_store_sign(alice, key.as_ptr(), 33, &mut signature), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_store_sign(alice, key.as_ptr(), 32, &mut signature), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_store_sign(alice, key[1..].as_ptr(), 32, &mut signature), TACKY_OMEMO_E_ENCODING);
        assert_eq!(signature, [7; 64]);
        assert_eq!(tacky_omemo_store_sign(alice, key.as_ptr(), 31, &mut signature), 0);
        let mut other = key.clone();
        other[0] = 0x06;
        assert_eq!(tacky_omemo_store_sign(alice, other.as_ptr(), 33, &mut signature), 0);
        assert_eq!(tacky_omemo_store_sign(alice, [&key[..], &[0]].concat().as_ptr(), 34, &mut signature), 0);
        // A pre-key named 0.
        let rc = tacky_omemo_session_initiate(alice, &identity(bob), id, &spk, &sig, 0, &prekeys[0].key, &mut session);
        assert_eq!((rc, session.is_null()), (TACKY_OMEMO_E_ENCODING, true));
        // The previous signed pre-key forgotten, once.
        assert_eq!(tacky_omemo_store_forget_previous_signed_prekey(bob, &mut forgotten), 0);
        assert_eq!(forgotten, 0);
        assert_eq!(tacky_omemo_store_rotate_signed_prekey(bob), 0);
        assert_eq!(tacky_omemo_store_forget_previous_signed_prekey(bob, &mut forgotten), 0);
        assert_eq!(forgotten, 1);
        assert_eq!(tacky_omemo_store_forget_previous_signed_prekey(bob, null_mut()), TACKY_OMEMO_E_NULL);
        // Spent pre-keys held, then wiped: nothing held yet, so nothing changed.
        let (mut held, mut changed) = (7usize, 7);
        assert_eq!(tacky_omemo_store_hold_spent_prekeys(bob, 1, &mut held, &mut changed), 0);
        assert_eq!((held, changed), (0, 0));
        assert_eq!(tacky_omemo_store_hold_spent_prekeys(bob, 0, &mut held, &mut changed), 0);
        assert_eq!((held, changed), (0, 0));
        assert_eq!(tacky_omemo_store_hold_spent_prekeys(bob, 1, null_mut(), &mut changed), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_store_hold_spent_prekeys(bob, 1, &mut held, null_mut()), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_store_hold_spent_prekeys(null_mut(), 1, &mut held, &mut changed), TACKY_OMEMO_E_NULL);
        // The ids held (none) and a wipe of one not held.
        let (mut ids, mut n, mut wiped) = ([7u32; 4], 7usize, 7);
        assert_eq!(tacky_omemo_store_spent_prekeys(bob, ids.as_mut_ptr(), ids.len(), &mut n), 0);
        assert_eq!(n, 0);
        assert_eq!(tacky_omemo_store_spent_prekeys(bob, null_mut(), 0, &mut n), 0);
        assert_eq!(tacky_omemo_store_spent_prekeys(bob, null_mut(), 4, &mut n), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_store_spent_prekeys(null(), ids.as_mut_ptr(), ids.len(), &mut n), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_store_wipe_spent_prekey(bob, 5, &mut wiped), 0);
        assert_eq!(wiped, 0);
        assert_eq!(tacky_omemo_store_wipe_spent_prekey(bob, 5, null_mut()), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_store_wipe_spent_prekey(null_mut(), 5, &mut wiped), TACKY_OMEMO_E_NULL);
        tacky_omemo_store_free(alice);
        tacky_omemo_store_free(bob);
    }
}

/// A C compiler is part of the build image, so its absence is a failure,
/// not a reason to skip.
#[test]
fn header_compiles_as_c() {
    let header = concat!(env!("CARGO_MANIFEST_DIR"), "/include/tacky_omemo.h");
    let status = Command::new("cc").args(["-fsyntax-only", "-Wall", "-Wextra", "-Werror", "-x", "c", header]).status();
    assert!(status.expect("no cc on PATH to compile the header with").success(), "the header does not compile");
}

#[test]
fn every_abi_function_on_empty_input() {
    let (alice, bob) = (new_store(), new_store());
    let (mut out, mut len, mut used, mut key) = (null_mut(), 0, 0, [0u8; 64]);
    unsafe {
        assert_eq!(tacky_omemo_session_accept(bob, null(), 0, &mut out, key.as_mut_ptr(), 64, &mut len, &mut used), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_session_from_bytes(null(), 0, &mut out), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_prekey_message_identity(null(), 0, &mut [0; 32]), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_payload_open(null(), 0, null(), 0, null(), 0, key.as_mut_ptr(), 64, &mut len), TACKY_OMEMO_E_ENCODING);
        assert!(out.is_null());
    }
    let a = initiate(alice, bob);
    let (first, _) = encrypt(a, alice, b"first");
    let mut b = null_mut();
    fetch(|out, cap, len| unsafe { tacky_omemo_session_accept(bob, first.as_ptr(), first.len(), &mut b, out, cap, len, &mut used) }).unwrap();
    for prekey in [0, 1] {
        let rc = unsafe { tacky_omemo_session_decrypt_key(b, bob, null(), 0, prekey, key.as_mut_ptr(), 64, &mut len, &mut used) };
        assert_eq!(rc, TACKY_OMEMO_E_ENCODING, "prekey {prekey}");
    }
    // Empty key material is a heartbeat, and unwraps empty.
    let mut prekey = -1;
    let heartbeat = fetch(|out, cap, len| unsafe { tacky_omemo_session_encrypt_key(b, bob, null(), 0, out, cap, len, &mut prekey) }).unwrap();
    assert_eq!((decrypt(a, alice, &heartbeat, prekey).unwrap(), prekey), (Vec::new(), 0));
    // The empty plaintext seals to an empty ciphertext that opens.
    let (mut iv, mut material) = ([0; 12], [0; 32]);
    let sealed = fetch(|out, cap, len| unsafe { tacky_omemo_payload_seal(null(), 0, &mut iv, &mut material, out, cap, len) }).unwrap();
    assert!(sealed.is_empty() && material != [0; 32]);
    let plain = fetch(|out, cap, len| unsafe { tacky_omemo_payload_open(material.as_ptr(), 32, iv.as_ptr(), 12, null(), 0, out, cap, len) });
    assert_eq!(plain, Ok(Vec::new()));
    // The empty string signs and verifies.
    let mut signature = [0; 64];
    unsafe {
        assert_eq!(tacky_omemo_store_sign(alice, null(), 0, &mut signature), 0);
        assert_eq!(tacky_omemo_verify(&identity(alice), null(), 0, &signature), 0);
        assert_eq!(tacky_omemo_verify(&identity(alice), b"x".as_ptr(), 1, &signature), TACKY_OMEMO_E_CRYPTO);
        for (session, store) in [(a, alice), (b, bob)] {
            tacky_omemo_session_free(session);
            tacky_omemo_store_free(store);
        }
    }
}

#[test]
fn a_restart_through_decrypt_key_with_no_room_consumes_nothing() {
    let (alice, bob) = (new_store(), new_store());
    let a = initiate(alice, bob);
    let (first, _) = encrypt(a, alice, b"first");
    let (mut b, mut used) = (null_mut(), 0);
    fetch(|out, cap, len| unsafe { tacky_omemo_session_accept(bob, first.as_ptr(), first.len(), &mut b, out, cap, len, &mut used) }).unwrap();
    // Alice starts over, with another of Bob's one-time pre-keys.
    let (id, key, signature, prekeys) = bundle(bob);
    let mut again = null_mut();
    let rc = unsafe { tacky_omemo_session_initiate(alice, &identity(bob), id, &key, &signature, prekeys[1].id, &prekeys[1].key, &mut again) };
    assert_eq!(rc, 0);
    let (restart, _) = encrypt(again, alice, b"from the top");
    let (session, store) = (session_bytes(b), store_bytes(bob));
    let mut len = usize::MAX;
    let rc = unsafe { tacky_omemo_session_decrypt_key(b, bob, restart.as_ptr(), restart.len(), 1, null_mut(), 0, &mut len, &mut used) };
    assert_eq!((rc, len), (TACKY_OMEMO_E_LENGTH, 12));
    assert_eq!((session_bytes(b), store_bytes(bob)), (session, store), "no room: the pre-key is still there");
    let mut out = vec![0; len];
    let rc = unsafe { tacky_omemo_session_decrypt_key(b, bob, restart.as_ptr(), restart.len(), 1, out.as_mut_ptr(), len, &mut len, &mut used) };
    assert_eq!((rc, &out[..], used), (0, &b"from the top"[..], prekeys[1].id));
    unsafe {
        for (session, store) in [(a, alice), (b, bob)] {
            tacky_omemo_session_free(session);
            tacky_omemo_store_free(store);
        }
        tacky_omemo_session_free(again);
    }
}

const V2: c_int = TACKY_OMEMO_PROFILE_V2;

fn identity_v2(store: *const Store) -> [u8; 32] {
    let mut key = [0; 32];
    assert_eq!(unsafe { tacky_omemo_store_identity_profile(V2, store, &mut key) }, 0);
    key
}

fn bundle_v2(store: *const Store) -> (u32, [u8; 32], [u8; 64], Vec<Prekey>) {
    let (mut id, mut key, mut signature) = (0, [0; 32], [0; 64]);
    let mut prekeys = vec![Prekey { id: 0, key: [0; 32] }; 100];
    let mut len = 0;
    let rc = unsafe { tacky_omemo_store_bundle_profile(V2, store, &mut id, &mut key, &mut signature, prekeys.as_mut_ptr(), 100, &mut len) };
    assert_eq!(rc, 0);
    prekeys.truncate(len);
    (id, key, signature, prekeys)
}

fn profile_of(session: *const Omemo) -> c_int {
    let mut profile = 0;
    assert_eq!(unsafe { tacky_omemo_session_profile(session, &mut profile) }, 0);
    profile
}

/// An OMEMO 2 exchange through the ABI alone: the Ed25519 identity and
/// its bundle, a key exchange carrying an OMEMO 2 payload's 48 bytes, the
/// session's profile, persisted and restored, and both profiles' sessions
/// side by side over one store.
#[test]
fn an_omemo2_exchange_through_the_abi() {
    let (alice, bob) = (new_store(), new_store());
    let (id, key, signature, prekeys) = bundle_v2(bob);
    let mut a = null_mut();
    let rc = unsafe { tacky_omemo_session_initiate_profile(V2, alice, &identity_v2(bob), id, &key, &signature, prekeys[0].id, &prekeys[0].key, &mut a) };
    assert_eq!(rc, 0);
    assert_eq!(profile_of(a), V2);

    let text = b"<envelope xmlns='urn:xmpp:sce:1'/>";
    let mut material = [0; 48];
    let payload = fetch(|out, cap, len| unsafe { tacky_omemo_payload_seal_v2(text.as_ptr(), text.len(), &mut material, out, cap, len) }).unwrap();
    assert_eq!(payload.len(), 48, "rounded up to whole blocks");
    let (message, kex) = encrypt(a, alice, &material);
    assert_eq!(kex, 1);

    let mut claimed = [0; 32];
    assert_eq!(unsafe { tacky_omemo_prekey_message_identity_profile(V2, message.as_ptr(), message.len(), &mut claimed) }, 0);
    assert_eq!(claimed, identity_v2(alice));
    assert_eq!(unsafe { tacky_omemo_prekey_message_identity(message.as_ptr(), message.len(), &mut claimed) }, TACKY_OMEMO_E_ENCODING, "not an OMEMO 0.3 one");

    let (mut b, mut used) = (null_mut(), 0);
    let mut legacy_try = null_mut();
    let rc = fetch(|out, cap, len| unsafe { tacky_omemo_session_accept(bob, message.as_ptr(), message.len(), &mut legacy_try, out, cap, len, &mut used) });
    assert_eq!((rc, legacy_try.is_null()), (Err(TACKY_OMEMO_E_ENCODING), true));
    let key = fetch(|out, cap, len| unsafe { tacky_omemo_session_accept_profile(V2, bob, message.as_ptr(), message.len(), &mut b, out, cap, len, &mut used) });
    assert_eq!((key.as_deref(), used), (Ok(&material[..]), prekeys[0].id));
    let plain = fetch(|out, cap, len| unsafe { tacky_omemo_payload_open_v2(material.as_ptr(), 48, payload.as_ptr(), payload.len(), out, cap, len) });
    assert_eq!(plain.unwrap(), text);
    let mut remote = [0; 32];
    assert_eq!(unsafe { tacky_omemo_session_remote_identity(b, &mut remote) }, 0);
    assert_eq!(remote, identity_v2(alice));

    let (reply, kex) = encrypt(b, bob, b"reply");
    assert_eq!(kex, 0);
    assert_eq!(decrypt(a, alice, &reply, 0).unwrap(), b"reply");
    assert_eq!(unsafe { tacky_omemo_session_wants_heartbeat(a) }, 0);

    // Put away and taken out: the record names its profile.
    let bytes = session_bytes(a);
    let mut restored = null_mut();
    assert_eq!(unsafe { tacky_omemo_session_from_bytes(bytes.as_ptr(), bytes.len(), &mut restored) }, 0);
    assert_eq!(profile_of(restored), V2);
    let (next, _) = encrypt(restored, alice, b"after the restore");
    assert_eq!(decrypt(b, bob, &next, 0).unwrap(), b"after the restore");

    // An OMEMO 0.3 session beside it, over the same stores.
    let legacy = initiate(alice, bob);
    assert_eq!(profile_of(legacy), TACKY_OMEMO_PROFILE_LEGACY);
    unsafe {
        for session in [a, b, restored, legacy] {
            tacky_omemo_session_free(session);
        }
        tacky_omemo_store_free(alice);
        tacky_omemo_store_free(bob);
    }
}

#[test]
fn identities_convert_between_the_profiles() {
    let store = new_store();
    let (legacy, modern) = (identity(store), identity_v2(store));
    let mut out = [0; 32];
    unsafe {
        assert_eq!(tacky_omemo_identity_convert(1, 2, &legacy, &mut out), 0);
        assert_eq!(out, modern);
        assert_eq!(tacky_omemo_identity_convert(2, 1, &modern, &mut out), 0);
        assert_eq!(out, legacy);
        for (profile, key) in [(1, legacy), (2, modern)] {
            assert_eq!(tacky_omemo_identity_convert(profile, profile, &key, &mut out), 0);
            assert_eq!(out, key);
        }
        out = [9; 32];
        for (from, to) in [(1, 2), (2, 1), (1, 1), (2, 2)] {
            assert_eq!(tacky_omemo_identity_convert(from, to, &[0; 32], &mut out), TACKY_OMEMO_E_ENCODING, "{from} to {to}");
        }
        assert_eq!(out, [9; 32], "nothing written");
        assert_eq!(tacky_omemo_identity_convert(0, 2, &legacy, &mut out), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_identity_convert(1, 4, &legacy, &mut out), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_identity_convert(1, 2, null(), &mut out), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_identity_convert(1, 2, &legacy, null_mut()), TACKY_OMEMO_E_NULL);
        // The fingerprint of either is the hex of its bytes.
        let mut hex = [0; 64];
        assert_eq!(tacky_omemo_fingerprint(&modern, &mut hex), 0);
        assert_eq!(std::str::from_utf8(&hex).unwrap(), modern.iter().map(|b| format!("{b:02x}")).collect::<String>());
        tacky_omemo_store_free(store);
    }
}

#[test]
fn signing_and_verifying_under_either_profile() {
    let store = new_store();
    let message = b"https://ns.another.im/drafts-keys/0\0me@example.org\0\0\0\0\x07 and a key";
    let mut signature = [0; 64];
    unsafe {
        assert_eq!(tacky_omemo_store_sign_profile(V2, store, message.as_ptr(), message.len(), &mut signature), 0);
        assert_eq!(tacky_omemo_verify_profile(V2, &identity_v2(store), message.as_ptr(), message.len(), &signature), 0);
        assert_eq!(tacky_omemo_verify_profile(V2, &identity_v2(store), message.as_ptr(), 3, &signature), TACKY_OMEMO_E_CRYPTO);
        assert_eq!(tacky_omemo_verify_profile(V2, &[0; 32], message.as_ptr(), message.len(), &signature), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_verify_profile(1, &identity(store), message.as_ptr(), message.len(), &signature), 0, "an OMEMO 2 signature reads as libsignal's too");
        let mut legacy = [0; 64];
        assert_eq!(tacky_omemo_store_sign(store, message.as_ptr(), message.len(), &mut legacy), 0);
        assert_eq!(tacky_omemo_verify(&identity(store), message.as_ptr(), message.len(), &legacy), 0);
        // Neither profile signs what either reads as a signed pre-key.
        let key = [5u8; 33];
        for profile in [1, 2] {
            assert_eq!(tacky_omemo_store_sign_profile(profile, store, key.as_ptr(), 32, &mut signature), TACKY_OMEMO_E_ENCODING);
            assert_eq!(tacky_omemo_store_sign_profile(profile, store, key.as_ptr(), 33, &mut signature), TACKY_OMEMO_E_ENCODING);
        }
        assert_eq!(tacky_omemo_store_sign_profile(7, store, message.as_ptr(), message.len(), &mut signature), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_verify_profile(7, &identity(store), message.as_ptr(), message.len(), &signature), TACKY_OMEMO_E_ENCODING);
        tacky_omemo_store_free(store);
    }
}

/// An unknown profile is ENCODING everywhere one is named, and nothing is
/// made or consumed; so are the NULLs of the new functions.
#[test]
fn the_profile_functions_refuse_unknown_profiles_and_nulls() {
    let (alice, bob) = (new_store(), new_store());
    let (id, key, signature, prekeys) = bundle_v2(bob);
    let (mut session, mut out, mut used, mut len) = (null_mut(), [0u8; 64], 0, 0);
    let mut key32 = [0; 32];
    let mut bundle_prekeys = vec![Prekey { id: 0, key: [0; 32] }; 100];
    let (mut sid, mut skey, mut ssig) = (0, [0; 32], [0; 64]);
    unsafe {
        assert_eq!(tacky_omemo_store_identity_profile(0, alice, &mut key32), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_store_identity_profile(V2, null(), &mut key32), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_store_bundle_profile(4, alice, &mut sid, &mut skey, &mut ssig, bundle_prekeys.as_mut_ptr(), 100, &mut len), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_store_bundle_profile(V2, alice, &mut sid, &mut skey, &mut ssig, null_mut(), 0, &mut len), TACKY_OMEMO_E_LENGTH);
        assert_eq!(len, 100);
        let rc = tacky_omemo_session_initiate_profile(-1, alice, &identity_v2(bob), id, &key, &signature, prekeys[0].id, &prekeys[0].key, &mut session);
        assert_eq!((rc, session.is_null()), (TACKY_OMEMO_E_ENCODING, true));
        let rc = tacky_omemo_session_initiate_profile(V2, alice, &identity_v2(bob), id, &key, &signature, 0, &prekeys[0].key, &mut session);
        assert_eq!((rc, session.is_null()), (TACKY_OMEMO_E_ENCODING, true), "a pre-key named 0");
        // OMEMO 0.3's bundle signature under OMEMO 2 does not verify.
        let (_, _, legacy_signature, _) = bundle(bob);
        let rc = tacky_omemo_session_initiate_profile(V2, alice, &identity_v2(bob), id, &key, &legacy_signature, prekeys[0].id, &prekeys[0].key, &mut session);
        assert_eq!((rc, session.is_null()), (TACKY_OMEMO_E_CRYPTO, true));
        let before = store_bytes(bob);
        assert_eq!(tacky_omemo_session_accept_profile(9, bob, b"x".as_ptr(), 1, &mut session, out.as_mut_ptr(), 64, &mut len, &mut used), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_session_accept_profile(V2, bob, null(), 0, &mut session, out.as_mut_ptr(), 64, &mut len, &mut used), TACKY_OMEMO_E_ENCODING);
        assert_eq!(store_bytes(bob), before);
        assert_eq!(tacky_omemo_prekey_message_identity_profile(5, b"x".as_ptr(), 1, &mut key32), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_prekey_message_identity_profile(V2, null(), 0, &mut key32), TACKY_OMEMO_E_ENCODING);
        let mut profile = 0;
        assert_eq!(tacky_omemo_session_profile(null(), &mut profile), TACKY_OMEMO_E_NULL);
        let a = initiate(alice, bob);
        assert_eq!(tacky_omemo_session_profile(a, null_mut()), TACKY_OMEMO_E_NULL);
        tacky_omemo_session_free(a);
        tacky_omemo_store_free(alice);
        tacky_omemo_store_free(bob);
    }
}

#[test]
fn omemo2_payloads_refuse_null_and_wrong_lengths() {
    let text = b"text";
    let mut material = [0; 48];
    let sealed = fetch(|out, cap, len| unsafe { tacky_omemo_payload_seal_v2(text.as_ptr(), text.len(), &mut material, out, cap, len) }).unwrap();
    let (mut out, mut len) = ([0u8; 64], 0);
    unsafe {
        assert_eq!(tacky_omemo_payload_seal_v2(null(), 3, &mut material, out.as_mut_ptr(), 64, &mut len), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_payload_seal_v2(text.as_ptr(), 4, null_mut(), out.as_mut_ptr(), 64, &mut len), TACKY_OMEMO_E_NULL);
        let mut small = [0; 48];
        assert_eq!(tacky_omemo_payload_seal_v2(text.as_ptr(), 4, &mut small, out.as_mut_ptr(), 15, &mut len), TACKY_OMEMO_E_LENGTH);
        assert_eq!((len, small), (16, [0; 48]), "the length, and no key material");
        assert_eq!(tacky_omemo_payload_open_v2(material.as_ptr(), 32, sealed.as_ptr(), sealed.len(), out.as_mut_ptr(), 64, &mut len), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_payload_open_v2(material.as_ptr(), 48, sealed.as_ptr(), 15, out.as_mut_ptr(), 64, &mut len), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_payload_open_v2(null(), 48, sealed.as_ptr(), sealed.len(), out.as_mut_ptr(), 64, &mut len), TACKY_OMEMO_E_NULL);
        assert_eq!(tacky_omemo_payload_open_v2(null(), 0, null(), 0, out.as_mut_ptr(), 64, &mut len), TACKY_OMEMO_E_ENCODING);
        material[47] ^= 1;
        assert_eq!(tacky_omemo_payload_open_v2(material.as_ptr(), 48, sealed.as_ptr(), sealed.len(), out.as_mut_ptr(), 64, &mut len), TACKY_OMEMO_E_CRYPTO);
    }
}

#[test]
fn the_header_names_the_profiles_as_the_source_numbers_them() {
    let header = include_str!("../include/tacky_omemo.h");
    for (name, value) in [("LEGACY", TACKY_OMEMO_PROFILE_LEGACY), ("V2", TACKY_OMEMO_PROFILE_V2), ("PQ", TACKY_OMEMO_PROFILE_PQ)] {
        let line = header.lines().find(|line| line.starts_with(&format!("#define TACKY_OMEMO_PROFILE_{name} "))).unwrap();
        assert_eq!(line.split_whitespace().nth(2).unwrap().parse::<c_int>().unwrap(), value);
    }
    assert_eq!((TACKY_OMEMO_PROFILE_LEGACY as u32, TACKY_OMEMO_PROFILE_V2 as u32), (<tacky_omemo::Legacy as tacky_omemo::Profile>::ID, <tacky_omemo::V2 as tacky_omemo::Profile>::ID));
}
