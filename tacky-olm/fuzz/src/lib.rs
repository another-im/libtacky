//! tacky-olm's fuzz target `olm`: everything a peer, the gateway or the
//! store hands the C ABI as bytes, through the C ABI itself. The first byte
//! of the input picks what the rest is:
//!
//! - 0: a Megolm ciphertext for an inbound session (`inbound_decrypt`);
//! - 1: a pre-key body for an account with published one-time keys
//!   (`session_inbound`), then the same body to an established session as
//!   type 0 (`session_decrypt`);
//! - 2: a normal Olm body to an established session (`session_decrypt` type 1);
//! - 3..6: the pickle of an account, a session, an outbound and an inbound
//!   group session (`*_from_bytes`): what reads must write again and read
//!   back to the same bytes;
//! - 7: a SAS public key (`sas_establish`), then bytes and a MAC under it;
//! - 8: an exported or shared Megolm key (`inbound_import`, `inbound_new`);
//! - 9: an Ed25519 key, a message and a signature (`verify`), split at the
//!   first two NULs.
//!
//! A panic, an overflow or a failed assertion is a finding; a status is the
//! boundary doing its job, but never TACKY_OLM_E_INTERNAL (a panic caught,
//! which panic=abort turns into a crash anyway) nor E_NULL (every pointer
//! here is valid).

use std::ffi::{CString, c_char, c_int};
use std::ptr::null_mut;
use std::sync::OnceLock;

use tacky_olm::ffi::*;

fn input<'a>(data: *const u8, len: usize) -> &'a [u8] {
    if data.is_null() || len == 0 {
        &[]
    } else {
        // SAFETY: libFuzzer hands a buffer of `len` bytes that outlives the call.
        unsafe { std::slice::from_raw_parts(data, len) }
    }
}

fn ok(status: c_int) -> bool {
    assert!(status != TACKY_OLM_E_INTERNAL && status != TACKY_OLM_E_NULL, "status {status}");
    status == 0
}

/// A result by the out_cap convention: probe, then fetch.
fn fetch(mut call: impl FnMut(*mut u8, usize, *mut usize) -> c_int) -> Option<Vec<u8>> {
    let mut len = 0;
    match call(null_mut(), 0, &mut len) {
        0 => return Some(Vec::new()),
        TACKY_OLM_E_LENGTH => {}
        status => {
            ok(status);
            return None;
        }
    }
    let mut out = vec![0; len];
    let mut again = 0;
    assert!(ok(call(out.as_mut_ptr(), len, &mut again)), "the probed size is enough");
    assert_eq!(again, len);
    Some(out)
}

fn key(call: impl FnOnce(*mut c_char) -> c_int) -> CString {
    let mut out = [0 as c_char; 43];
    assert!(ok(call(out.as_mut_ptr())));
    CString::new(out.iter().map(|&b| b as u8).collect::<Vec<u8>>()).unwrap()
}

/// The fixed state every run starts from, as pickles: bob's account with
/// published one-time keys, alice's and bob's sessions after a message each
/// way, an outbound group session and its inbound twin.
struct State {
    bob: Vec<u8>,
    alice_identity: CString,
    alice_session: Vec<u8>,
    bob_session: Vec<u8>,
    group: Vec<u8>,
    inbound: Vec<u8>,
}

fn state() -> &'static State {
    static STATE: OnceLock<State> = OnceLock::new();
    STATE.get_or_init(|| unsafe {
        let (mut alice, mut bob) = (null_mut(), null_mut());
        assert!(ok(tacky_olm_account_new(&mut alice)) && ok(tacky_olm_account_new(&mut bob)));
        assert!(ok(tacky_olm_account_generate_one_time_keys(bob, 4)));
        let lines = fetch(|o, n, l| tacky_olm_account_one_time_keys(bob, o, n, l)).unwrap();
        let otk = CString::new(String::from_utf8(lines).unwrap().lines().next().unwrap().split(' ').nth(1).unwrap()).unwrap();
        assert!(ok(tacky_olm_account_mark_published(bob)));
        let bob_identity = key(|o| tacky_olm_account_curve25519(bob, o));
        let alice_identity = key(|o| tacky_olm_account_curve25519(alice, o));
        let mut alice_session = null_mut();
        assert!(ok(tacky_olm_session_outbound(alice, bob_identity.as_ptr(), otk.as_ptr(), &mut alice_session)));
        let mut kind = 0;
        let body = fetch(|o, n, l| tacky_olm_session_encrypt(alice_session, b"hi".as_ptr(), 2, &mut kind, o, n, l)).unwrap();
        let body = CString::new(body).unwrap();
        let bob_before = fetch(|o, n, l| tacky_olm_account_to_bytes(bob, o, n, l)).unwrap();
        let mut bob_session = null_mut();
        let mut plain = [0u8; 16];
        let mut len = 0;
        assert!(ok(tacky_olm_session_inbound(bob, alice_identity.as_ptr(), body.as_ptr(), &mut bob_session, plain.as_mut_ptr(), plain.len(), &mut len)));
        let reply = CString::new(fetch(|o, n, l| tacky_olm_session_encrypt(bob_session, b"yo".as_ptr(), 2, &mut kind, o, n, l)).unwrap()).unwrap();
        assert!(ok(tacky_olm_session_decrypt(alice_session, kind, reply.as_ptr(), plain.as_mut_ptr(), plain.len(), &mut len)));
        let mut group = null_mut();
        assert!(ok(tacky_olm_group_new(&mut group)));
        let session_key = CString::new(fetch(|o, n, l| tacky_olm_group_session_key(group, o, n, l)).unwrap()).unwrap();
        let mut inbound = null_mut();
        assert!(ok(tacky_olm_inbound_new(session_key.as_ptr(), &mut inbound)));
        let state = State {
            bob: bob_before,
            alice_identity,
            alice_session: fetch(|o, n, l| tacky_olm_session_to_bytes(alice_session, o, n, l)).unwrap(),
            bob_session: fetch(|o, n, l| tacky_olm_session_to_bytes(bob_session, o, n, l)).unwrap(),
            group: fetch(|o, n, l| tacky_olm_group_to_bytes(group, o, n, l)).unwrap(),
            inbound: fetch(|o, n, l| tacky_olm_inbound_to_bytes(inbound, o, n, l)).unwrap(),
        };
        tacky_olm_account_free(alice);
        tacky_olm_account_free(bob);
        tacky_olm_session_free(alice_session);
        tacky_olm_session_free(bob_session);
        tacky_olm_group_free(group);
        tacky_olm_inbound_free(inbound);
        state
    })
}

/// The input as a C string, up to its first NUL.
fn c(bytes: &[u8]) -> CString {
    CString::new(bytes.split(|&b| b == 0).next().unwrap_or_default()).unwrap()
}

/// A pickle read, written and read again gives the same bytes.
macro_rules! pickle_round_trip {
    ($bytes:expr, $from:ident, $to:ident, $free:ident) => {{
        let bytes: &[u8] = $bytes;
        let mut handle = null_mut();
        if ok($from(bytes.as_ptr(), bytes.len(), &mut handle)) {
            let first = fetch(|o, n, l| $to(handle, o, n, l)).expect("a read pickle writes");
            let mut again = null_mut();
            assert!(ok($from(first.as_ptr(), first.len(), &mut again)), "a written pickle reads");
            let second = fetch(|o, n, l| $to(again, o, n, l)).unwrap();
            assert_eq!(first, second, "pickle round trip");
            $free(handle);
            $free(again);
        }
    }};
}

#[unsafe(no_mangle)]
pub extern "C" fn tacky_fuzz_olm(data: *const u8, len: usize) -> i32 {
    let bytes = input(data, len);
    let Some((&which, rest)) = bytes.split_first() else { return 0 };
    let s = state();
    let mut plain = vec![0u8; 4096];
    let mut out_len = 0;
    unsafe {
        match which % 10 {
            0 => {
                let mut inbound = null_mut();
                assert!(ok(tacky_olm_inbound_from_bytes(s.inbound.as_ptr(), s.inbound.len(), &mut inbound)));
                let mut index = 0;
                ok(tacky_olm_inbound_decrypt(inbound, c(rest).as_ptr(), &mut index, plain.as_mut_ptr(), plain.len(), &mut out_len));
                tacky_olm_inbound_free(inbound);
            }
            1 => {
                let mut bob = null_mut();
                assert!(ok(tacky_olm_account_from_bytes(s.bob.as_ptr(), s.bob.len(), &mut bob)));
                let body = c(rest);
                let mut session = null_mut();
                if ok(tacky_olm_session_inbound(bob, s.alice_identity.as_ptr(), body.as_ptr(), &mut session, plain.as_mut_ptr(), plain.len(), &mut out_len)) {
                    tacky_olm_session_free(session);
                }
                tacky_olm_account_free(bob);
                let mut established = null_mut();
                assert!(ok(tacky_olm_session_from_bytes(s.bob_session.as_ptr(), s.bob_session.len(), &mut established)));
                ok(tacky_olm_session_decrypt(established, 0, body.as_ptr(), plain.as_mut_ptr(), plain.len(), &mut out_len));
                tacky_olm_session_free(established);
            }
            2 => {
                let mut session = null_mut();
                assert!(ok(tacky_olm_session_from_bytes(s.alice_session.as_ptr(), s.alice_session.len(), &mut session)));
                ok(tacky_olm_session_decrypt(session, 1, c(rest).as_ptr(), plain.as_mut_ptr(), plain.len(), &mut out_len));
                tacky_olm_session_free(session);
            }
            3 => pickle_round_trip!(rest, tacky_olm_account_from_bytes, tacky_olm_account_to_bytes, tacky_olm_account_free),
            4 => pickle_round_trip!(rest, tacky_olm_session_from_bytes, tacky_olm_session_to_bytes, tacky_olm_session_free),
            5 => pickle_round_trip!(rest, tacky_olm_group_from_bytes, tacky_olm_group_to_bytes, tacky_olm_group_free),
            6 => pickle_round_trip!(rest, tacky_olm_inbound_from_bytes, tacky_olm_inbound_to_bytes, tacky_olm_inbound_free),
            7 => {
                let mut sas = null_mut();
                assert!(ok(tacky_olm_sas_new(&mut sas)));
                if ok(tacky_olm_sas_establish(sas, c(rest).as_ptr())) {
                    let mut six = [0u8; 6];
                    assert!(ok(tacky_olm_sas_bytes(sas, b"info".as_ptr(), 4, six.as_mut_ptr())));
                    let mut mac = [0 as c_char; 43];
                    assert!(ok(tacky_olm_sas_mac(sas, b"in".as_ptr(), 2, b"info".as_ptr(), 4, mac.as_mut_ptr())));
                    let mac = CString::new(mac.iter().map(|&b| b as u8).collect::<Vec<u8>>()).unwrap();
                    assert!(ok(tacky_olm_sas_verify_mac(sas, b"in".as_ptr(), 2, b"info".as_ptr(), 4, mac.as_ptr())));
                }
                tacky_olm_sas_free(sas);
            }
            8 => {
                let key = c(rest);
                for import in [true, false] {
                    let mut inbound = null_mut();
                    let status = if import {
                        tacky_olm_inbound_import(key.as_ptr(), &mut inbound)
                    } else {
                        tacky_olm_inbound_new(key.as_ptr(), &mut inbound)
                    };
                    if ok(status) {
                        let first = tacky_olm_inbound_first_index(inbound);
                        let exported = fetch(|o, n, l| tacky_olm_inbound_export(inbound, first, o, n, l)).expect("exports at its first index");
                        let exported = CString::new(exported).unwrap();
                        let mut again = null_mut();
                        assert!(ok(tacky_olm_inbound_import(exported.as_ptr(), &mut again)), "its export imports");
                        assert_eq!(tacky_olm_inbound_first_index(again), first);
                        tacky_olm_inbound_free(again);
                        tacky_olm_inbound_free(inbound);
                    }
                }
                let mut group = null_mut();
                assert!(ok(tacky_olm_group_from_bytes(s.group.as_ptr(), s.group.len(), &mut group)));
                tacky_olm_group_free(group);
            }
            _ => {
                let mut parts = rest.splitn(3, |&b| b == 0);
                let (k, m, sig) = (parts.next().unwrap_or_default(), parts.next().unwrap_or_default(), parts.next().unwrap_or_default());
                ok(match tacky_olm_verify(c(k).as_ptr(), m.as_ptr(), m.len(), c(sig).as_ptr()) {
                    TACKY_OLM_E_CRYPTO | TACKY_OLM_E_ENCODING => 0,
                    status => status,
                });
            }
        }
    }
    0
}
