//! PQ-OMEMO2's C ABI called as C would: a whole exchange through it alone,
//! the bundle published and verified, `<pq-auth>` signed and verified, the
//! payload sealed and opened, and every refusal; the header's structs laid
//! out as the Rust's. Without the feature, every function answers ENCODING.
#![allow(unsafe_code)]

use std::ptr::{null, null_mut};

use tacky_omemo::ffi::*;
use tacky_omemo::ffi_pq::*;

#[cfg(not(feature = "pq"))]
#[test]
fn without_the_feature_everything_is_encoding() {
    assert_eq!(tacky_omemo_has_pq(), 0);
    unsafe {
        assert_eq!(tacky_omemo_store_refill_kem_prekeys(null_mut(), null_mut()), TACKY_OMEMO_E_ENCODING);
        assert_eq!(tacky_omemo_pq_bundle_verify(null(), null(), 0), TACKY_OMEMO_E_ENCODING);
    }
}

#[cfg(feature = "pq")]
mod built {
    use std::ffi::{c_char, c_int};

    use tacky_omemo::session::AnySession;
    use tacky_omemo::store::Store;

    use super::*;

    const PQ: c_int = TACKY_OMEMO_PROFILE_PQ;

    fn new_store() -> *mut Store {
        let mut store = null_mut();
        assert_eq!(unsafe { tacky_omemo_store_new(&mut store) }, 0);
        store
    }

    fn zero_kem() -> KemPrekey {
        KemPrekey { id: 0, key: [0; TACKY_OMEMO_KEM_KEY_LEN], signature: [0; 64] }
    }

    fn zero_bundle() -> Box<PqBundle> {
        Box::new(PqBundle {
            identity: [0; 32],
            signed_prekey_id: 0,
            signed_prekey: [0; 32],
            signature: [0; 64],
            kem_signed_prekey: zero_kem(),
            pq_identity: [0; TACKY_OMEMO_PQ_IDENTITY_LEN],
            pq_signature: [0; TACKY_OMEMO_PQ_SIGNATURE_LEN],
            identity_signature: [0; 64],
        })
    }

    struct Published {
        bundle: Box<PqBundle>,
        prekeys: Vec<Prekey>,
        kem: Vec<KemPrekey>,
    }

    fn publish(store: *const Store) -> Published {
        let mut bundle = zero_bundle();
        let (mut prekeys, mut kem) = (vec![Prekey { id: 0, key: [0; 32] }; 100], vec![zero_kem(); 32]);
        let (mut len, mut kem_len) = (0, 0);
        let rc = unsafe { tacky_omemo_store_pq_bundle(store, &mut *bundle, prekeys.as_mut_ptr(), 100, &mut len, kem.as_mut_ptr(), 32, &mut kem_len) };
        assert_eq!((rc, len, kem_len), (0, 100, 32));
        Published { bundle, prekeys, kem }
    }

    fn key(n: u8) -> [u8; 32] {
        [n; 32]
    }

    fn wrap(session: *mut AnySession, store: *const Store, material: &[u8]) -> (Vec<u8>, c_int) {
        let (mut out, mut len, mut prekey) = (vec![0; 16384], 0, 0);
        let rc = unsafe { tacky_omemo_session_encrypt_key(session, store, material.as_ptr(), material.len(), out.as_mut_ptr(), out.len(), &mut len, &mut prekey) };
        assert_eq!(rc, 0);
        out.truncate(len);
        (out, prekey)
    }

    fn unwrap(session: *mut AnySession, store: *mut Store, (bytes, prekey): &(Vec<u8>, c_int)) -> Result<(Vec<u8>, u32, u32), c_int> {
        let (mut out, mut len, mut used, mut used_kem) = (vec![0; 64], 0, 0, 0);
        let rc = unsafe { tacky_omemo_session_decrypt_key_kem(session, store, bytes.as_ptr(), bytes.len(), *prekey, out.as_mut_ptr(), 64, &mut len, &mut used, &mut used_kem) };
        if rc != 0 {
            return Err(rc);
        }
        out.truncate(len);
        Ok((out, used, used_kem))
    }

    #[test]
    fn the_build_has_pq_and_the_header_lays_its_structs_out_as_the_rust() {
        assert_eq!(tacky_omemo_has_pq(), 1);
        assert_eq!((std::mem::size_of::<KemPrekey>(), std::mem::offset_of!(KemPrekey, key), std::mem::offset_of!(KemPrekey, signature)), (4 + 1569 + 64 + 3, 4, 1573));
        assert_eq!(std::mem::offset_of!(PqBundle, signed_prekey_id), 32);
        assert_eq!(std::mem::offset_of!(PqBundle, kem_signed_prekey), 32 + 4 + 32 + 64);
        assert_eq!(std::mem::offset_of!(PqBundle, pq_identity), 132 + std::mem::size_of::<KemPrekey>());
        assert_eq!(std::mem::size_of::<KexEntry>(), 40);
        assert_eq!(std::mem::size_of::<KemEntry>(), 24);
        let header = include_str!("../include/tacky_omemo.h");
        for (name, value) in [("KEM_KEY_LEN", TACKY_OMEMO_KEM_KEY_LEN), ("PQ_IDENTITY_LEN", TACKY_OMEMO_PQ_IDENTITY_LEN), ("PQ_SIGNATURE_LEN", TACKY_OMEMO_PQ_SIGNATURE_LEN)] {
            let line = header.lines().find(|line| line.starts_with(&format!("#define TACKY_OMEMO_{name} "))).unwrap();
            assert_eq!(line.split_whitespace().nth(2).unwrap().parse::<usize>().unwrap(), value);
        }
        assert!(header.contains("typedef struct tacky_omemo_kem_prekey {\n    uint32_t id;\n    uint8_t key[TACKY_OMEMO_KEM_KEY_LEN];\n    uint8_t signature[64];\n} tacky_omemo_kem_prekey_t;"));
    }

    /// Alice and Bob through the ABI alone: Bob's bundle published and
    /// verified, Alice's session from it, her key exchange with its
    /// <pq-auth> verified and accepted, the payload sealed and opened under
    /// the binding, replies, the records put away and read back.
    #[test]
    fn a_pq_exchange_through_the_abi() {
        let (alice, bob) = (new_store(), new_store());
        let published = publish(bob);
        assert_eq!(unsafe { tacky_omemo_pq_bundle_verify(&*published.bundle, published.kem.as_ptr(), 32) }, 0);
        let mut session = null_mut();
        let (ec, kem) = (published.prekeys[4].id, published.kem[7].id);
        let rc = unsafe { tacky_omemo_session_initiate_pq(alice, &*published.bundle, published.prekeys.as_ptr(), 100, published.kem.as_ptr(), 32, ec, kem, 777, 1_800_000_000, &mut session) };
        assert_eq!(rc, 0);
        let mut profile = 0;
        assert_eq!(unsafe { tacky_omemo_session_profile(session, &mut profile) }, 0);
        assert_eq!(profile, PQ);
        // The payload and its key.
        let (mut ciphertext, mut len, mut mk, mut commit) = (vec![0; 64], 0, [0; 32], [0; 64]);
        let (alice_jid, bob_jid) = ("alice@example.com", "bob@example.com");
        let rc = unsafe { tacky_omemo_payload_seal_pq(b"<envelope/>".as_ptr(), 11, alice_jid.as_ptr().cast(), alice_jid.len(), bob_jid.as_ptr().cast(), bob_jid.len(), 777, &mut mk, &mut commit, ciphertext.as_mut_ptr(), 64, &mut len) };
        assert_eq!(rc, 0);
        ciphertext.truncate(len);
        let kex = wrap(session, alice, &mk);
        assert_eq!(kex.1, 1, "a key exchange");
        // <pq-auth> over it, signed by Alice, verified as Bob would.
        let entry = KexEntry { jid: bob_jid.as_ptr().cast(), jid_len: bob_jid.len(), rid: 1, message: kex.0.as_ptr(), message_len: kex.0.len() };
        let (mut pq_identity, mut pq_signature, mut identity_signature) = (Box::new([0; TACKY_OMEMO_PQ_IDENTITY_LEN]), Box::new([0; TACKY_OMEMO_PQ_SIGNATURE_LEN]), [0; 64]);
        assert_eq!(unsafe { tacky_omemo_pq_kex_auth_sign(alice, alice_jid.as_ptr().cast(), alice_jid.len(), 777, &entry, 1, &mut *pq_identity, &mut *pq_signature, &mut identity_signature) }, 0);
        let mut claimed = [0; 32];
        assert_eq!(unsafe { tacky_omemo_prekey_message_identity_profile(PQ, kex.0.as_ptr(), kex.0.len(), &mut claimed) }, 0);
        let mut alice_identity = [0; 32];
        assert_eq!(unsafe { tacky_omemo_store_identity_profile(PQ, alice, &mut alice_identity) }, 0);
        assert_eq!(claimed, alice_identity);
        let verify = |sid: u32, identity_signature: &[u8; 64]| unsafe { tacky_omemo_pq_kex_auth_verify(alice_jid.as_ptr().cast(), alice_jid.len(), sid, &claimed, &*pq_identity, &*pq_signature, identity_signature, &entry, 1) };
        assert_eq!(verify(777, &identity_signature), 0);
        assert_eq!(verify(778, &identity_signature), TACKY_OMEMO_E_CRYPTO);
        let mut forged = identity_signature;
        forged[0] ^= 1;
        assert_eq!(verify(777, &forged), TACKY_OMEMO_E_CRYPTO);
        let mut pq_own = Box::new([0; TACKY_OMEMO_PQ_IDENTITY_LEN]);
        assert_eq!(unsafe { tacky_omemo_store_pq_identity(alice, &mut *pq_own) }, 0);
        assert_eq!(pq_own, pq_identity);
        // Bob accepts, consuming the pre-keys named.
        let (mut bob_session, mut out, mut out_len, mut used, mut used_kem) = (null_mut(), [0; 64], 0, 0, 0);
        let rc = unsafe { tacky_omemo_session_accept_kem(PQ, bob, kex.0.as_ptr(), kex.0.len(), &mut bob_session, out.as_mut_ptr(), 64, &mut out_len, &mut used, &mut used_kem) };
        assert_eq!((rc, used, used_kem), (0, ec, kem));
        assert_eq!(&out[..out_len], &mk);
        let mut opened = vec![0; 64];
        let rc = unsafe { tacky_omemo_payload_open_pq(out.as_ptr(), 32, commit.as_ptr(), 64, ciphertext.as_ptr(), ciphertext.len(), alice_jid.as_ptr().cast(), alice_jid.len(), bob_jid.as_ptr().cast(), bob_jid.len(), 777, opened.as_mut_ptr(), 64, &mut len) };
        assert_eq!((rc, &opened[..len]), (0, &b"<envelope/>"[..]));
        let rc = unsafe { tacky_omemo_payload_open_pq(out.as_ptr(), 32, commit.as_ptr(), 64, ciphertext.as_ptr(), ciphertext.len(), bob_jid.as_ptr().cast(), bob_jid.len(), bob_jid.as_ptr().cast(), bob_jid.len(), 777, opened.as_mut_ptr(), 64, &mut len) };
        assert_eq!(rc, TACKY_OMEMO_E_CRYPTO, "another sender's binding");
        let rc = unsafe { tacky_omemo_payload_open_pq(out.as_ptr(), 31, commit.as_ptr(), 64, ciphertext.as_ptr(), ciphertext.len(), null(), 0, null(), 0, 1, opened.as_mut_ptr(), 64, &mut len) };
        assert_eq!(rc, TACKY_OMEMO_E_ENCODING);
        // The conversation, the records read back half-way.
        let mut sessions = [session, bob_session];
        let stores = [alice, bob];
        for n in 0..12u8 {
            let (from, to) = ((n % 2) as usize, (1 - n % 2) as usize);
            let message = wrap(sessions[from], stores[from], &key(n));
            assert_eq!(unwrap(sessions[to], stores[to], &message).unwrap().0, key(n));
            if n == 6 {
                for session in &mut sessions {
                    let (mut bytes, mut len) = (vec![0; 1 << 16], 0);
                    assert_eq!(unsafe { tacky_omemo_session_to_bytes(*session, bytes.as_mut_ptr(), bytes.len(), &mut len) }, 0);
                    let mut back = null_mut();
                    assert_eq!(unsafe { tacky_omemo_session_from_bytes(bytes.as_ptr(), len, &mut back) }, 0);
                    unsafe { tacky_omemo_session_free(*session) };
                    *session = back;
                }
            }
        }
        let mut remote = [0; 32];
        assert_eq!(unsafe { tacky_omemo_session_remote_identity(sessions[1], &mut remote) }, 0);
        assert_eq!(remote, alice_identity);
        unsafe {
            assert_eq!(tacky_omemo_session_wants_heartbeat(sessions[0]), 0);
            assert_eq!(tacky_omemo_session_restart_pending(sessions[0]), 0);
            // Restarted from the bundle again: pending until answered.
            let rc = tacky_omemo_session_restart_pq(sessions[0], alice, &*published.bundle, published.prekeys.as_ptr(), 100, published.kem.as_ptr(), 32, 0, 0, 1_800_000_000);
            assert_eq!(rc, 0);
            assert_eq!(tacky_omemo_session_restart_pending(sessions[0]), 1);
            // From another device's bundle: another identity.
            let other = publish(new_store());
            let rc = tacky_omemo_session_restart_pq(sessions[0], alice, &*other.bundle, other.prekeys.as_ptr(), 100, other.kem.as_ptr(), 32, 0, 0, 1_800_000_000);
            assert_eq!(rc, TACKY_OMEMO_E_IDENTITY);
            // The old restart is not PQ-OMEMO2's.
            let rc = tacky_omemo_session_restart(sessions[0], alice, &alice_identity, 1, &[0; 32], &[0; 64], 0, null());
            assert_eq!(rc, TACKY_OMEMO_E_ENCODING);
            let mut lookahead = std::mem::zeroed();
            let message = wrap(sessions[0], alice, &key(99));
            assert_eq!(tacky_omemo_session_lookahead(sessions[1], message.0.as_ptr(), message.0.len(), 1, &mut lookahead), 0);
            assert_eq!(tacky_omemo_prekey_message_lookahead_profile(PQ, message.0.as_ptr(), message.0.len(), &mut lookahead), 0);
            assert_eq!(lookahead.fresh, 1);
            assert_eq!(unwrap(sessions[1], bob, &message).unwrap().0, key(99));
            for session in sessions {
                tacky_omemo_session_free(session);
            }
            tacky_omemo_store_free(alice);
            tacky_omemo_store_free(bob);
        }
    }

    #[test]
    fn the_store_functions_through_the_abi() {
        let store = new_store();
        unsafe {
            let mut made = 9;
            assert_eq!(tacky_omemo_store_refill_kem_prekeys(store, &mut made), 0);
            assert_eq!(made, 0, "a new store is full");
            assert_eq!(tacky_omemo_store_rotate_kem_signed_prekey(store, 100), 0);
            let mut pruned = 9;
            assert_eq!(tacky_omemo_store_prune_kem_prekeys(store, 50, &mut pruned), 0);
            assert_eq!(pruned, 0);
            assert_eq!(tacky_omemo_store_prune_kem_prekeys(store, 101, &mut pruned), 0);
            assert_eq!(pruned, 1);
            assert_eq!(tacky_omemo_store_refill_kem_prekeys(null_mut(), &mut made), TACKY_OMEMO_E_NULL);
            assert_eq!(tacky_omemo_store_rotate_kem_signed_prekey(null_mut(), 1), TACKY_OMEMO_E_NULL);
            assert_eq!(tacky_omemo_store_prune_kem_prekeys(store, 1, null_mut()), TACKY_OMEMO_E_NULL);
            // The arrays by the out_cap convention: both counts told.
            let mut bundle = zero_bundle();
            let (mut len, mut kem_len) = (0, 0);
            assert_eq!(tacky_omemo_store_pq_bundle(store, &mut *bundle, null_mut(), 0, &mut len, null_mut(), 0, &mut kem_len), TACKY_OMEMO_E_LENGTH);
            assert_eq!((len, kem_len), (100, 32));
            let mut prekeys = vec![Prekey { id: 0, key: [0; 32] }; 100];
            assert_eq!(tacky_omemo_store_pq_bundle(store, &mut *bundle, prekeys.as_mut_ptr(), 100, &mut len, null_mut(), 0, &mut kem_len), TACKY_OMEMO_E_LENGTH);
            assert_eq!(tacky_omemo_store_pq_bundle(store, &mut *bundle, null_mut(), 5, &mut len, null_mut(), 0, &mut kem_len), TACKY_OMEMO_E_NULL);
            assert_eq!(tacky_omemo_store_pq_bundle(store, null_mut(), null_mut(), 0, &mut len, null_mut(), 0, &mut kem_len), TACKY_OMEMO_E_NULL);
            // A store kept before the profile: STATE until refilled.
            let bare = Box::into_raw(Box::new(Store::from_bytes(&strip_pq(store)).unwrap()));
            let mut pq_identity = Box::new([0; TACKY_OMEMO_PQ_IDENTITY_LEN]);
            assert_eq!(tacky_omemo_store_pq_identity(bare, &mut *pq_identity), TACKY_OMEMO_E_STATE);
            assert_eq!(tacky_omemo_store_pq_bundle(bare, &mut *bundle, null_mut(), 0, &mut len, null_mut(), 0, &mut kem_len), TACKY_OMEMO_E_STATE);
            assert_eq!(tacky_omemo_store_rotate_kem_signed_prekey(bare, 1), TACKY_OMEMO_E_STATE);
            let entry = KexEntry { jid: c"a".as_ptr(), jid_len: 1, rid: 1, message: null(), message_len: 0 };
            let (mut sig, mut isig) = (Box::new([0; TACKY_OMEMO_PQ_SIGNATURE_LEN]), [0; 64]);
            assert_eq!(tacky_omemo_pq_kex_auth_sign(bare, c"a".as_ptr(), 1, 1, &entry, 1, &mut *pq_identity, &mut *sig, &mut isig), TACKY_OMEMO_E_STATE);
            assert_eq!(tacky_omemo_store_refill_kem_prekeys(bare, &mut made), 0);
            assert_eq!(made, 32);
            assert_eq!(tacky_omemo_store_pq_identity(bare, &mut *pq_identity), 0);
            tacky_omemo_store_free(bare);
            tacky_omemo_store_free(store);
        }
    }

    /// The store's record without its field 9, PQ-OMEMO2's keys.
    fn strip_pq(store: *const Store) -> Vec<u8> {
        let store = unsafe { &*store };
        let mut copy = store.clone();
        copy.hold_spent_prekeys(false);
        let bytes = copy.to_bytes();
        let fields = tacky_omemo::protobuf::fields(&bytes).unwrap();
        let mut writer = tacky_omemo::protobuf::Writer::new();
        for (number, value) in fields {
            match value {
                tacky_omemo::protobuf::Value::Varint(v) => _ = writer.uint(number, v),
                tacky_omemo::protobuf::Value::Bytes(b) if number != 9 => _ = writer.bytes(number, b),
                _ => {}
            }
        }
        writer.finish()
    }

    #[test]
    fn fingerprints_bindings_and_verification_through_the_abi() {
        let store = new_store();
        let published = publish(store);
        let mut hex = [0u8; 128];
        unsafe {
            assert_eq!(tacky_omemo_pq_fingerprint(&published.bundle.identity, &published.bundle.pq_identity, &mut hex), 0);
            assert!(hex.iter().all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase()));
            assert_eq!(tacky_omemo_pq_fingerprint(null(), &published.bundle.pq_identity, &mut hex), TACKY_OMEMO_E_NULL);
            // §4.9.1's vector through the ABI.
            let (b, c) = ([0xbbu8; 3], [0xccu8; 5]);
            let entries = [KemEntry { id: 2, key: b.as_ptr(), len: 3 }, KemEntry { id: 3, key: c.as_ptr(), len: 5 }];
            let mut binding = [0; 64];
            assert_eq!(tacky_omemo_pq_kem_binding(1, [0xaa; 4].as_ptr(), 4, entries.as_ptr(), 2, &mut binding), 0);
            assert_eq!(binding[..4], [0x7f, 0x93, 0xe7, 0x62]);
            assert_eq!(tacky_omemo_pq_kem_binding(1, null(), 4, entries.as_ptr(), 2, &mut binding), TACKY_OMEMO_E_NULL);
            let broken = [KemEntry { id: 2, key: null(), len: 3 }];
            assert_eq!(tacky_omemo_pq_kem_binding(1, [0xaa; 4].as_ptr(), 4, broken.as_ptr(), 1, &mut binding), TACKY_OMEMO_E_NULL);
            assert_eq!(tacky_omemo_pq_kem_binding(1, [0xaa; 4].as_ptr(), 4, null(), 1, &mut binding), TACKY_OMEMO_E_NULL);
            // Verification refuses a dropped KEM key and a Round-3 tag.
            assert_eq!(tacky_omemo_pq_bundle_verify(&*published.bundle, published.kem.as_ptr(), 31), TACKY_OMEMO_E_CRYPTO);
            let mut kyber = published.kem.clone();
            kyber[0].key[0] = 0x08;
            assert_eq!(tacky_omemo_pq_bundle_verify(&*published.bundle, kyber.as_ptr(), 32), TACKY_OMEMO_E_ENCODING);
            assert_eq!(tacky_omemo_pq_bundle_verify(null(), null(), 0), TACKY_OMEMO_E_NULL);
            // A session from a forged bundle, or naming keys it lacks.
            let mut session = null_mut();
            let mut forged = published.bundle.clone();
            forged.pq_signature[1] ^= 1;
            let rc = tacky_omemo_session_initiate_pq(store, &*forged, published.prekeys.as_ptr(), 100, published.kem.as_ptr(), 32, 0, 0, 1, 1, &mut session);
            assert_eq!((rc, session.is_null()), (TACKY_OMEMO_E_CRYPTO, true));
            let rc = tacky_omemo_session_initiate_pq(store, &*published.bundle, published.prekeys.as_ptr(), 100, published.kem.as_ptr(), 32, 1, 0, 1, 1, &mut session);
            assert_eq!(rc, TACKY_OMEMO_E_ENCODING, "EC pre-key 1 is not in the bundle");
            let rc = tacky_omemo_session_initiate_pq(store, &*published.bundle, published.prekeys.as_ptr(), 100, published.kem.as_ptr(), 32, 0, 0, 1, 1, null_mut());
            assert_eq!(rc, TACKY_OMEMO_E_NULL);
            // JIDs that are not UTF-8.
            let bad: [u8; 2] = [0xff, 0xfe];
            let (mut mk, mut commit, mut len) = ([0; 32], [0; 64], 0);
            let rc = tacky_omemo_payload_seal_pq(b"x".as_ptr(), 1, bad.as_ptr().cast::<c_char>(), 2, c"b".as_ptr(), 1, 1, &mut mk, &mut commit, null_mut(), 0, &mut len);
            assert_eq!(rc, TACKY_OMEMO_E_ENCODING);
            let rc = tacky_omemo_payload_seal_pq(b"x".as_ptr(), 1, c"a".as_ptr(), 1, c"b".as_ptr(), 1, 1, &mut mk, &mut commit, null_mut(), 0, &mut len);
            assert_eq!((rc, len), (TACKY_OMEMO_E_LENGTH, 17));
            let entry = KexEntry { jid: bad.as_ptr().cast(), jid_len: 2, rid: 1, message: null(), message_len: 0 };
            let rc = tacky_omemo_pq_kex_auth_verify(c"a".as_ptr(), 1, 1, &[0; 32], &published.bundle.pq_identity, &published.bundle.pq_signature, &[0; 64], &entry, 1);
            assert_eq!(rc, TACKY_OMEMO_E_ENCODING);
            let rc = tacky_omemo_pq_kex_auth_verify(c"a".as_ptr(), 1, 1, &[0; 32], &published.bundle.pq_identity, &published.bundle.pq_signature, &[0; 64], null(), 1);
            assert_eq!(rc, TACKY_OMEMO_E_NULL);
            tacky_omemo_store_free(store);
        }
    }

    /// accept and decrypt under the other profiles say 0 for the KEM
    /// pre-key; an unknown profile is ENCODING; a key exchange replayed
    /// against the last resort is STATE.
    #[test]
    fn accept_and_decrypt_report_the_kem_prekey() {
        let (alice, bob) = (new_store(), new_store());
        let published = publish(bob);
        unsafe {
            let mut session = null_mut();
            assert_eq!(tacky_omemo_session_initiate_pq(alice, &*published.bundle, published.prekeys.as_ptr(), 100, published.kem.as_ptr(), 32, 0, 0, 5, 1_800_000_000, &mut session), 0);
            let kex = wrap(session, alice, &key(1));
            let kept = Box::into_raw(Box::new((*bob).clone()));
            let (mut bob_session, mut out, mut len, mut used, mut used_kem) = (null_mut(), [0; 64], 0, 9, 9);
            assert_eq!(tacky_omemo_session_accept_kem(PQ, bob, kex.0.as_ptr(), kex.0.len(), &mut bob_session, out.as_mut_ptr(), 64, &mut len, &mut used, &mut used_kem), 0);
            assert_eq!((used, used_kem), (0, 0), "no one-time key of either kind");
            let mut again = null_mut();
            assert_eq!(tacky_omemo_session_accept_kem(PQ, bob, kex.0.as_ptr(), kex.0.len(), &mut again, out.as_mut_ptr(), 64, &mut len, &mut used, &mut used_kem), TACKY_OMEMO_E_STATE);
            assert_eq!(tacky_omemo_session_accept_kem(9, kept, kex.0.as_ptr(), kex.0.len(), &mut again, out.as_mut_ptr(), 64, &mut len, &mut used, &mut used_kem), TACKY_OMEMO_E_ENCODING);
            assert_eq!(tacky_omemo_session_accept_kem(PQ, kept, kex.0.as_ptr(), kex.0.len(), &mut again, out.as_mut_ptr(), 64, &mut len, &mut used, null_mut()), TACKY_OMEMO_E_NULL);
            assert_eq!(tacky_omemo_session_accept_kem(PQ, kept, kex.0.as_ptr(), kex.0.len(), &mut again, out.as_mut_ptr(), 4, &mut len, &mut used, &mut used_kem), TACKY_OMEMO_E_LENGTH);
            let reply = wrap(bob_session, bob, &key(2));
            assert_eq!(unwrap(session, alice, &reply).unwrap(), (key(2).to_vec(), 0, 0));
            assert_eq!(unwrap(session, alice, &reply), Err(TACKY_OMEMO_E_STATE));
            let (mut buf, mut len) = ([0; 64], 0);
            let rc = tacky_omemo_session_decrypt_key_kem(session, alice, reply.0.as_ptr(), reply.0.len(), 0, buf.as_mut_ptr(), 64, &mut len, null_mut(), &mut used_kem);
            assert_eq!(rc, TACKY_OMEMO_E_NULL);
            let next = wrap(bob_session, bob, &key(3));
            let rc = tacky_omemo_session_decrypt_key_kem(session, alice, next.0.as_ptr(), next.0.len(), 0, buf.as_mut_ptr(), 4, &mut len, &mut used, &mut used_kem);
            assert_eq!(rc, TACKY_OMEMO_E_LENGTH, "no room: nothing advanced");
            assert_eq!(unwrap(session, alice, &next).unwrap().0, key(3));
            // OMEMO 0.3 through the same functions.
            let (mut sid, mut skey, mut ssig) = (0, [0; 32], [0; 64]);
            let mut listed = vec![Prekey { id: 0, key: [0; 32] }; 100];
            assert_eq!(tacky_omemo_store_bundle_profile(PQ, bob, &mut sid, &mut skey, &mut ssig, listed.as_mut_ptr(), 100, &mut len), 0, "the EC part, as OMEMO 0.3's");
            let mut identity = [0; 32];
            assert_eq!(tacky_omemo_store_identity(bob, &mut identity), 0);
            let mut legacy = null_mut();
            assert_eq!(tacky_omemo_session_initiate(alice, &identity, sid, &skey, &ssig, listed[0].id, &listed[0].key, &mut legacy), 0);
            let first = wrap(legacy, alice, &key(4));
            let mut legacy_bob = null_mut();
            assert_eq!(tacky_omemo_session_accept_kem(TACKY_OMEMO_PROFILE_LEGACY, bob, first.0.as_ptr(), first.0.len(), &mut legacy_bob, out.as_mut_ptr(), 64, &mut len, &mut used, &mut used_kem), 0);
            assert_eq!((used, used_kem), (listed[0].id, 0));
            let second = wrap(legacy, alice, &key(5));
            assert_eq!(unwrap(legacy_bob, bob, &second).unwrap(), (key(5).to_vec(), 0, 0));
            // Another profile's session restarted from a PQ-OMEMO2 bundle: refused.
            let rc = tacky_omemo_session_restart_pq(legacy, alice, &*published.bundle, published.prekeys.as_ptr(), 100, published.kem.as_ptr(), 32, 0, 0, 1);
            assert_eq!(rc, TACKY_OMEMO_E_ENCODING);
            // A PQ-OMEMO2 session started through the old function: refused.
            let mut refused = null_mut();
            assert_eq!(tacky_omemo_session_initiate_profile(PQ, alice, &identity, sid, &skey, &ssig, 0, null(), &mut refused), TACKY_OMEMO_E_ENCODING);
            // Signing and verifying under PQ-OMEMO2 are OMEMO 0.3's.
            let mut signature = [0; 64];
            assert_eq!(tacky_omemo_store_sign_profile(PQ, bob, b"transcript".as_ptr(), 10, &mut signature), 0);
            assert_eq!(tacky_omemo_verify_profile(TACKY_OMEMO_PROFILE_LEGACY, &identity, b"transcript".as_ptr(), 10, &signature), 0);
            assert_eq!(tacky_omemo_verify_profile(PQ, &identity, b"transcript".as_ptr(), 10, &signature), 0);
            let mut converted = [0; 32];
            assert_eq!(tacky_omemo_identity_convert(PQ, TACKY_OMEMO_PROFILE_LEGACY, &identity, &mut converted), 0);
            assert_eq!(converted, identity);
            assert_eq!(tacky_omemo_identity_convert(PQ, TACKY_OMEMO_PROFILE_V2, &identity, &mut converted), 0);
            let mut v2 = [0; 32];
            assert_eq!(tacky_omemo_store_identity_profile(TACKY_OMEMO_PROFILE_V2, bob, &mut v2), 0);
            assert_eq!(converted, v2);
            let mut lookahead = std::mem::zeroed();
            assert_eq!(tacky_omemo_prekey_message_lookahead_profile(PQ, b"x".as_ptr(), 1, &mut lookahead), TACKY_OMEMO_E_ENCODING);
            assert_eq!(tacky_omemo_prekey_message_identity_profile(PQ, b"x".as_ptr(), 1, &mut identity), TACKY_OMEMO_E_ENCODING);
            for s in [session, bob_session, legacy, legacy_bob] {
                tacky_omemo_session_free(s);
            }
            for s in [alice, bob, kept] {
                tacky_omemo_store_free(s);
            }
        }
    }
}
