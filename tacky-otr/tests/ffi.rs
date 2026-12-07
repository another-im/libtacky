//! OTR's C ABI called as a C caller calls it: an AKE, data both ways and
//! SMP between two parties, with the protocol's framing done here as the
//! caller does it, and every error the header documents.

use std::collections::BTreeSet;
use std::ffi::c_int;
use std::ptr::{null, null_mut};

use tacky_otr::ffi::*;

/// MPI(x) for a magnitude.
fn mpi(magnitude: &[u8]) -> Vec<u8> {
    let m: Vec<u8> = magnitude.iter().copied().skip_while(|&b| b == 0).collect();
    let mut out = (m.len() as u32).to_be_bytes().to_vec();
    out.extend(m);
    out
}

fn data(bytes: &[u8]) -> Vec<u8> {
    let mut out = (bytes.len() as u32).to_be_bytes().to_vec();
    out.extend_from_slice(bytes);
    out
}

struct Party {
    dsa: *mut TackyOtrDsa,
    dh: *mut TackyOtrDh,
}

impl Drop for Party {
    fn drop(&mut self) {
        unsafe {
            tacky_otr_dsa_free(self.dsa);
            tacky_otr_dh_free(self.dh);
        }
    }
}

fn dsa_new() -> *mut TackyOtrDsa {
    let mut key = null_mut();
    assert_eq!(unsafe { tacky_otr_dsa_generate(&mut key) }, 0);
    // Through the private format and back, as a stored key comes in.
    let mut buf = vec![0u8; TACKY_OTR_DSA_EXPORT_MAX];
    let mut len = 0;
    assert_eq!(unsafe { tacky_otr_dsa_export(key, buf.as_mut_ptr(), buf.len(), &mut len) }, 0);
    let mut again = null_mut();
    assert_eq!(unsafe { tacky_otr_dsa_import(buf.as_ptr(), len, &mut again) }, 0);
    unsafe { tacky_otr_dsa_free(key) };
    again
}

fn party(dsa: *mut TackyOtrDsa) -> Party {
    let mut dh = null_mut();
    assert_eq!(unsafe { tacky_otr_dh_new(&mut dh) }, 0);
    Party { dsa, dh }
}

fn dh_public(dh: *const TackyOtrDh) -> Vec<u8> {
    let mut out = vec![0u8; TACKY_OTR_MPI_MAX];
    let mut len = 0;
    assert_eq!(unsafe { tacky_otr_dh_public(dh, out.as_mut_ptr(), out.len(), &mut len) }, 0);
    out.truncate(len);
    out
}

fn dsa_public(key: *const TackyOtrDsa) -> Vec<u8> {
    let mut out = vec![0u8; TACKY_OTR_DSA_PUBLIC_MAX];
    let mut len = 0;
    assert_eq!(unsafe { tacky_otr_dsa_public(key, out.as_mut_ptr(), out.len(), &mut len) }, 0);
    out.truncate(len);
    out
}

fn fingerprint(key: *const TackyOtrDsa) -> [u8; 20] {
    let mut fp = [0u8; 20];
    assert_eq!(unsafe { tacky_otr_dsa_fingerprint(key, fp.as_mut_ptr()) }, 0);
    fp
}

fn crypt(dh: *const TackyOtrDh, which: c_int, input: &[u8]) -> Vec<u8> {
    let mut out = vec![0u8; input.len()];
    let mut len = 0;
    assert_eq!(unsafe { tacky_otr_dh_crypt(dh, which, input.as_ptr(), input.len(), out.as_mut_ptr(), out.len(), &mut len) }, 0);
    out
}

fn mac(dh: *const TackyOtrDh, which: c_int, input: &[u8]) -> [u8; 32] {
    let mut out = [0u8; 32];
    assert_eq!(unsafe { tacky_otr_dh_mac(dh, which, input.as_ptr(), input.len(), out.as_mut_ptr()) }, 0);
    out
}

fn verify_mac(dh: *const TackyOtrDh, which: c_int, input: &[u8], tag: &[u8]) -> bool {
    let mut valid = -1;
    assert_eq!(unsafe { tacky_otr_dh_verify(dh, which, input.as_ptr(), input.len(), tag.as_ptr(), tag.len(), &mut valid) }, 0);
    valid == 1
}

/// The encrypted signature of a Reveal Signature (c, m1, m2) or Signature
/// (c', m1', m2') message: DATA(AES(X)) || MAC[:20], X = PUBKEY || keyid ||
/// sig(M), M = MAC_m1(first || second || PUBKEY || keyid).
fn encsig(me: &Party, first: &[u8], second: &[u8], c: c_int, m1: c_int, m2: c_int) -> Vec<u8> {
    let public = dsa_public(me.dsa);
    let mut m = first.to_vec();
    m.extend_from_slice(second);
    m.extend_from_slice(&public);
    m.extend_from_slice(&1u32.to_be_bytes());
    let mb = mac(me.dh, m1, &m);
    let mut sig = [0u8; 40];
    assert_eq!(unsafe { tacky_otr_dsa_sign(me.dsa, mb.as_ptr(), sig.as_mut_ptr()) }, 0);
    let mut x = public;
    x.extend_from_slice(&1u32.to_be_bytes());
    x.extend_from_slice(&sig);
    let mut out = data(&crypt(me.dh, c, &x));
    let tag = mac(me.dh, m2, &out);
    out.extend_from_slice(&tag[..20]);
    out
}

/// The other side of [`encsig`]: the MAC, then the signature over M as the
/// sender built it (`first` and `second` in the sender's order). Returns
/// the sender's fingerprint.
fn check_encsig(me: &Party, msg: &[u8], first: &[u8], second: &[u8], c: c_int, m1: c_int, m2: c_int) -> [u8; 20] {
    let (body, tag) = msg.split_at(msg.len() - 20);
    assert!(verify_mac(me.dh, m2, body, tag));
    let x = crypt(me.dh, c, &body[4..]);
    let (rest, sig) = x.split_at(x.len() - 40);
    let (public, keyid) = rest.split_at(rest.len() - 4);
    let mut m = first.to_vec();
    m.extend_from_slice(second);
    m.extend_from_slice(public);
    m.extend_from_slice(keyid);
    let mb = mac(me.dh, m1, &m);
    let mut valid = -1;
    assert_eq!(unsafe { tacky_otr_dsa_verify(public.as_ptr(), public.len(), mb.as_ptr(), sig.as_ptr(), sig.len(), &mut valid) }, 0);
    assert_eq!(valid, 1);
    let mut fp = [0u8; 20];
    assert_eq!(unsafe { tacky_otr_fingerprint(public.as_ptr(), public.len(), fp.as_mut_ptr()) }, 0);
    fp
}

fn keys(dh: *const TackyOtrDh, theirs: &[u8]) -> *mut TackyOtrKeys {
    let mut out = null_mut();
    assert_eq!(unsafe { tacky_otr_keys_new(dh, theirs.as_ptr(), theirs.len(), &mut out) }, 0);
    out
}

fn smp_call(f: impl FnOnce(*mut u8, usize, *mut usize) -> c_int) -> Vec<u8> {
    let mut out = vec![0u8; TACKY_OTR_SMP_MAX];
    let mut len = 0;
    assert_eq!(f(out.as_mut_ptr(), out.len(), &mut len), 0);
    out.truncate(len);
    out
}

fn smp_run(fa: &[u8; 20], fb: &[u8; 20], ssid: &[u8; 8], secret_a: &[u8], secret_b: &[u8]) -> (c_int, c_int) {
    let (mut a, mut b) = (null_mut(), null_mut());
    unsafe {
        assert_eq!(tacky_otr_smp_new(&mut a), 0);
        assert_eq!(tacky_otr_smp_new(&mut b), 0);
        let m1 = smp_call(|o, c, l| tacky_otr_smp_step1(a, fa.as_ptr(), fb.as_ptr(), ssid.as_ptr(), secret_a.as_ptr(), secret_a.len(), o, c, l));
        assert_eq!(tacky_otr_smp_step2a(b, m1.as_ptr(), m1.len()), 0);
        let m2 = smp_call(|o, c, l| tacky_otr_smp_step2b(b, fb.as_ptr(), fa.as_ptr(), ssid.as_ptr(), secret_b.as_ptr(), secret_b.len(), o, c, l));
        let m3 = smp_call(|o, c, l| tacky_otr_smp_step3(a, m2.as_ptr(), m2.len(), o, c, l));
        let mut bob = -1;
        let m4 = smp_call(|o, c, l| tacky_otr_smp_step4(b, m3.as_ptr(), m3.len(), o, c, l, &mut bob));
        let mut alice = -1;
        assert_eq!(tacky_otr_smp_step5(a, m4.as_ptr(), m4.len(), &mut alice), 0);
        tacky_otr_smp_free(a);
        tacky_otr_smp_free(b);
        (alice, bob)
    }
}

#[test]
fn ake_data_and_smp_through_the_c_abi() {
    let alice = party(dsa_new());
    let bob = party(dsa_new());
    unsafe {
        // Bob: D-H Commit.
        let mut enc = vec![0u8; TACKY_OTR_MPI_MAX];
        let mut enc_len = 0;
        let mut hashgx = [0u8; 32];
        assert_eq!(tacky_otr_dh_commit(bob.dh, enc.as_mut_ptr(), enc.len(), &mut enc_len, hashgx.as_mut_ptr()), 0);
        enc.truncate(enc_len);
        // Alice: D-H Key. Bob: Reveal Signature.
        let gy = dh_public(alice.dh);
        assert_eq!(tacky_otr_dh_check(gy.as_ptr(), gy.len()), 0);
        let gx = dh_public(bob.dh);
        let mut ssid_b = [0u8; 8];
        assert_eq!(tacky_otr_dh_agree(bob.dh, gy.as_ptr(), gy.len(), ssid_b.as_mut_ptr()), 0);
        let mut r = [0u8; 16];
        assert_eq!(tacky_otr_dh_reveal(bob.dh, r.as_mut_ptr()), 0);
        let reveal = encsig(&bob, &gx, &gy, TACKY_OTR_C, TACKY_OTR_M1, TACKY_OTR_M2);
        // Alice: r opens the commitment, the hash checks, then the signature.
        let mut opened = vec![0u8; TACKY_OTR_MPI_MAX];
        let mut opened_len = 0;
        assert_eq!(tacky_otr_open_commit(r.as_ptr(), enc.as_ptr(), enc.len(), hashgx.as_ptr(), opened.as_mut_ptr(), opened.len(), &mut opened_len), 0);
        opened.truncate(opened_len);
        assert_eq!(opened, gx);
        let mut bad = hashgx;
        bad[0] ^= 1;
        assert_eq!(tacky_otr_open_commit(r.as_ptr(), enc.as_ptr(), enc.len(), bad.as_ptr(), opened.as_mut_ptr(), 196, &mut opened_len), TACKY_OTR_E_INVALID);
        let mut ssid_a = [0u8; 8];
        assert_eq!(tacky_otr_dh_agree(alice.dh, opened.as_ptr(), opened.len(), ssid_a.as_mut_ptr()), 0);
        assert_eq!(ssid_a, ssid_b);
        let bob_fp = check_encsig(&alice, &reveal, &gx, &gy, TACKY_OTR_C, TACKY_OTR_M1, TACKY_OTR_M2);
        assert_eq!(bob_fp, fingerprint(bob.dsa));
        // Alice: Signature. Bob checks it.
        let sig = encsig(&alice, &gy, &gx, TACKY_OTR_C_PRIME, TACKY_OTR_M1_PRIME, TACKY_OTR_M2_PRIME);
        let alice_fp = check_encsig(&bob, &sig, &gy, &gx, TACKY_OTR_C_PRIME, TACKY_OTR_M1_PRIME, TACKY_OTR_M2_PRIME);
        assert_eq!(alice_fp, fingerprint(alice.dsa));
        for p in [&alice, &bob] {
            assert_eq!(tacky_otr_dh_forget(p.dh), 0);
            assert_eq!(tacky_otr_dh_reveal(p.dh, r.as_mut_ptr()), TACKY_OTR_E_INVALID);
        }

        // Data: the AKE's pairs are keyid 1 of each side.
        let ka = keys(alice.dh, &gx);
        let kb = keys(bob.dh, &gy);
        let ctr = [0, 0, 0, 0, 0, 0, 0, 1];
        let text = b"hello, Bob";
        let mut ct = vec![0u8; text.len()];
        let mut ct_len = 0;
        assert_eq!(tacky_otr_keys_encrypt(ka, ctr.as_ptr(), text.as_ptr(), text.len(), ct.as_mut_ptr(), ct.len(), &mut ct_len), 0);
        let mut tag = [0u8; 20];
        assert_eq!(tacky_otr_keys_mac(ka, ct.as_ptr(), ct.len(), tag.as_mut_ptr()), 0);
        let mut valid = -1;
        assert_eq!(tacky_otr_keys_verify(kb, ct.as_ptr(), ct.len(), tag.as_ptr(), 20, &mut valid), 0);
        assert_eq!(valid, 1);
        let mut pt = vec![0u8; ct.len()];
        let mut pt_len = 0;
        assert_eq!(tacky_otr_keys_decrypt(kb, ctr.as_ptr(), ct.as_ptr(), ct.len(), pt.as_mut_ptr(), pt.len(), &mut pt_len), 0);
        assert_eq!(&pt[..], text);
        tag[0] ^= 1;
        assert_eq!(tacky_otr_keys_verify(kb, ct.as_ptr(), ct.len(), tag.as_ptr(), 20, &mut valid), 0);
        assert_eq!(valid, 0);
        let mut ra = [0u8; 20];
        assert_eq!(tacky_otr_keys_reveal(kb, ra.as_mut_ptr()), 0);
        tag[0] ^= 1;
        // Bob's receiving MAC key is Alice's sending one: verify a tag under it.
        let sb = tacky_crypto::hash::hmac(tacky_crypto::hash::Hash::Sha1, &ra, &ct);
        assert_eq!(sb, tag);
        let (mut ea, mut eb) = ([0u8; 32], [0u8; 32]);
        assert_eq!(tacky_otr_keys_extra(ka, ea.as_mut_ptr()), 0);
        assert_eq!(tacky_otr_keys_extra(kb, eb.as_mut_ptr()), 0);
        assert_eq!(ea, eb);
        tacky_otr_keys_free(ka);
        tacky_otr_keys_free(kb);

        // SMP over the session's fingerprints and ssid.
        let (fa, fb) = (fingerprint(alice.dsa), fingerprint(bob.dsa));
        assert_eq!(smp_run(&fa, &fb, &ssid_a, b"our secret", b"our secret"), (1, 1));
        assert_eq!(smp_run(&fa, &fb, &ssid_a, b"our secret", b"not it"), (0, 0));
    }
}

#[test]
fn every_documented_error() {
    let mut key = null_mut();
    let mut dh = null_mut();
    let (mut buf, mut len, mut flag) = ([0u8; 64], 0usize, -1);
    unsafe {
        // Null outs and objects.
        assert_eq!(tacky_otr_dsa_generate(null_mut()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_dh_new(null_mut()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_smp_new(null_mut()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_dsa_import(null(), 5, &mut key), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_dsa_import(buf.as_ptr(), 3, &mut key), TACKY_OTR_E_INVALID);
        assert!(key.is_null());
        assert_eq!(tacky_otr_dsa_export(null(), buf.as_mut_ptr(), 64, &mut len), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_dsa_public(null(), buf.as_mut_ptr(), 64, &mut len), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_dsa_fingerprint(null(), buf.as_mut_ptr()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_dsa_sign(null(), buf.as_ptr(), buf.as_mut_ptr()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_dh_public(null(), buf.as_mut_ptr(), 64, &mut len), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_dh_forget(null_mut()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_keys_mac(null(), null(), 0, buf.as_mut_ptr()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_smp_step2a(null_mut(), null(), 0), TACKY_OTR_E_NULL);
        // Free of null is nothing.
        tacky_otr_dsa_free(null_mut());
        tacky_otr_dh_free(null_mut());
        tacky_otr_keys_free(null_mut());
        tacky_otr_smp_free(null_mut());

        assert_eq!(tacky_otr_dh_new(&mut dh), 0);
        // Before agreement and commitment.
        assert_eq!(tacky_otr_dh_reveal(dh, buf.as_mut_ptr()), TACKY_OTR_E_INVALID);
        assert_eq!(tacky_otr_dh_mac(dh, TACKY_OTR_M1, null(), 0, buf.as_mut_ptr()), TACKY_OTR_E_INVALID);
        assert_eq!(tacky_otr_dh_mac(dh, 9, null(), 0, buf.as_mut_ptr()), TACKY_OTR_E_ARG);
        assert_eq!(tacky_otr_dh_crypt(dh, 9, null(), 0, buf.as_mut_ptr(), 64, &mut len), TACKY_OTR_E_ARG);
        assert_eq!(tacky_otr_dh_verify(dh, 0, null(), 0, buf.as_ptr(), 20, &mut flag), TACKY_OTR_E_ARG);
        // A commitment wants room for the largest MPI before it runs.
        let mut hash = [0u8; 32];
        assert_eq!(tacky_otr_dh_commit(dh, buf.as_mut_ptr(), 64, &mut len, hash.as_mut_ptr()), TACKY_OTR_E_LENGTH);
        let mut big = [0u8; TACKY_OTR_MPI_MAX];
        assert_eq!(tacky_otr_dh_commit(dh, big.as_mut_ptr(), big.len(), &mut len, null_mut()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_dh_commit(dh, big.as_mut_ptr(), big.len(), &mut len, hash.as_mut_ptr()), 0);
        assert_eq!(tacky_otr_dh_commit(dh, big.as_mut_ptr(), big.len(), &mut len, hash.as_mut_ptr()), TACKY_OTR_E_INVALID);
        // Public keys that are not.
        let one = mpi(&[1]);
        assert_eq!(tacky_otr_dh_check(one.as_ptr(), one.len()), TACKY_OTR_E_INVALID);
        assert_eq!(tacky_otr_dh_agree(dh, one.as_ptr(), one.len(), buf.as_mut_ptr()), TACKY_OTR_E_INVALID);
        assert_eq!(tacky_otr_dh_agree(dh, one.as_ptr(), one.len(), null_mut()), TACKY_OTR_E_NULL);
        let mut k = null_mut();
        assert_eq!(tacky_otr_keys_new(dh, one.as_ptr(), one.len(), &mut k), TACKY_OTR_E_INVALID);
        assert!(k.is_null());
        // A MAC of the wrong length.
        let gy = dh_public(dh);
        assert_eq!(tacky_otr_dh_agree(dh, gy.as_ptr(), gy.len(), buf.as_mut_ptr()), 0);
        assert_eq!(tacky_otr_dh_verify(dh, TACKY_OTR_M2, null(), 0, buf.as_ptr(), 19, &mut flag), TACKY_OTR_E_LENGTH);
        assert_eq!(tacky_otr_dh_verify(dh, TACKY_OTR_M2, null(), 0, buf.as_ptr(), 20, null_mut()), TACKY_OTR_E_NULL);
        let k = keys(dh, &gy);
        assert_eq!(tacky_otr_keys_encrypt(k, null(), null(), 0, buf.as_mut_ptr(), 64, &mut len), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_keys_encrypt(k, buf.as_ptr(), buf.as_ptr(), 64, buf.as_mut_ptr(), 10, &mut len), TACKY_OTR_E_LENGTH);
        assert_eq!(len, 64, "the length a too small buffer needs");
        assert_eq!(tacky_otr_keys_verify(k, null(), 0, buf.as_ptr(), 20, null_mut()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_keys_reveal(k, null_mut()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_keys_extra(k, null_mut()), TACKY_OTR_E_NULL);
        tacky_otr_keys_free(k);
        tacky_otr_dh_free(dh);

        // Signatures and keys a peer could send.
        let m = [7u8; 32];
        assert_eq!(tacky_otr_dsa_verify(buf.as_ptr(), 4, m.as_ptr(), buf.as_ptr(), 40, &mut flag), TACKY_OTR_E_INVALID);
        assert_eq!(tacky_otr_fingerprint(buf.as_ptr(), 4, buf.as_mut_ptr()), TACKY_OTR_E_INVALID);
        assert_eq!(tacky_otr_dsa_verify(buf.as_ptr(), 4, null(), buf.as_ptr(), 40, &mut flag), TACKY_OTR_E_NULL);

        // SMP: room first, order, nulls.
        let mut s = null_mut();
        assert_eq!(tacky_otr_smp_new(&mut s), 0);
        let f = [1u8; 20];
        let mut out = vec![0u8; TACKY_OTR_SMP_MAX];
        assert_eq!(tacky_otr_smp_step1(s, f.as_ptr(), f.as_ptr(), f.as_ptr(), null(), 0, out.as_mut_ptr(), 100, &mut len), TACKY_OTR_E_LENGTH);
        assert_eq!(tacky_otr_smp_step1(s, null(), f.as_ptr(), f.as_ptr(), null(), 0, out.as_mut_ptr(), out.len(), &mut len), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_smp_step2b(s, f.as_ptr(), f.as_ptr(), f.as_ptr(), null(), 0, out.as_mut_ptr(), 100, &mut len), TACKY_OTR_E_LENGTH);
        assert_eq!(tacky_otr_smp_step2b(s, f.as_ptr(), f.as_ptr(), f.as_ptr(), null(), 0, out.as_mut_ptr(), out.len(), &mut len), TACKY_OTR_E_INVALID);
        assert_eq!(tacky_otr_smp_step3(s, null(), 0, out.as_mut_ptr(), 100, &mut len), TACKY_OTR_E_LENGTH);
        assert_eq!(tacky_otr_smp_step3(s, null(), 0, out.as_mut_ptr(), out.len(), &mut len), TACKY_OTR_E_INVALID);
        assert_eq!(tacky_otr_smp_step4(s, null(), 0, out.as_mut_ptr(), 100, &mut len, &mut flag), TACKY_OTR_E_LENGTH);
        assert_eq!(tacky_otr_smp_step4(s, null(), 0, out.as_mut_ptr(), out.len(), &mut len, null_mut()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_smp_step4(s, null(), 0, out.as_mut_ptr(), out.len(), &mut len, &mut flag), TACKY_OTR_E_INVALID);
        assert_eq!(tacky_otr_smp_step5(s, null(), 0, null_mut()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_smp_step5(s, null(), 0, &mut flag), TACKY_OTR_E_INVALID);
        assert_eq!(tacky_otr_smp_step2a(s, buf.as_ptr(), 4), TACKY_OTR_E_INVALID);
        tacky_otr_smp_free(s);
    }
}

/// Every `tacky_otr_*` function of src/ffi.rs is declared in the
/// header and every one declared there is defined, and the constants agree.
#[test]
fn header_and_source_name_the_same_otr_functions() {
    let ident = |c: char| !(c.is_ascii_alphanumeric() || c == '_');
    let source = include_str!("../src/ffi.rs");
    let defined: BTreeSet<&str> = source.split("#[unsafe(no_mangle)]").skip(1).filter_map(|s| s.split_once(" fn ")?.1.split('(').next()).collect();
    let header = include_str!("../include/tacky_otr.h");
    let code: String = header.split("/*").map(|s| s.split_once("*/").map_or(s, |(_, code)| code)).collect();
    let declared: BTreeSet<&str> = code.split('(').filter_map(|s| s.rsplit(ident).next()).filter(|name| name.starts_with("tacky_otr_")).collect();
    assert_eq!(defined.len(), 37, "{defined:?}");
    assert_eq!(defined, declared);
    for (name, value) in [
        ("TACKY_OTR_C ", TACKY_OTR_C as i64),
        ("TACKY_OTR_C_PRIME ", TACKY_OTR_C_PRIME as i64),
        ("TACKY_OTR_M1 ", TACKY_OTR_M1 as i64),
        ("TACKY_OTR_M2 ", TACKY_OTR_M2 as i64),
        ("TACKY_OTR_M1_PRIME ", TACKY_OTR_M1_PRIME as i64),
        ("TACKY_OTR_M2_PRIME ", TACKY_OTR_M2_PRIME as i64),
        ("TACKY_OTR_MPI_MAX ", TACKY_OTR_MPI_MAX as i64),
        ("TACKY_OTR_E_RANDOM ", TACKY_OTR_E_RANDOM as i64),
        ("TACKY_OTR_E_LENGTH ", TACKY_OTR_E_LENGTH as i64),
        ("TACKY_OTR_E_INVALID ", TACKY_OTR_E_INVALID as i64),
        ("TACKY_OTR_E_NULL ", TACKY_OTR_E_NULL as i64),
        ("TACKY_OTR_E_ARG ", TACKY_OTR_E_ARG as i64),
        ("TACKY_OTR_E_INTERNAL ", TACKY_OTR_E_INTERNAL as i64),
    ] {
        let line = header.lines().find(|l| l.starts_with(&format!("#define {name}"))).unwrap_or_else(|| panic!("{name}"));
        let text = line.split_whitespace().last().unwrap().trim_start_matches('(').trim_end_matches(')');
        assert_eq!(text.parse::<i64>().unwrap(), value, "{name}");
    }
    assert_eq!(TACKY_OTR_SMP_MAX, 4 + 11 * 196);
    assert_eq!(TACKY_OTR_DSA_EXPORT_MAX, 1 + 3 * 516 + 2 * 28);
    assert_eq!(TACKY_OTR_DSA_PUBLIC_MAX, 2 + 3 * 516 + 28);
}

/// The header compiles as C. A machine without `cc` fails the test rather
/// than passing it unchecked, unless TACKY_CRYPTO_NO_CC is set, which says
/// so (tacky-crypto's switch, for every crate of the tree).
#[test]
fn header_compiles_as_c() {
    let header = concat!(env!("CARGO_MANIFEST_DIR"), "/include/tacky_otr.h");
    match std::process::Command::new("cc").args(["-fsyntax-only", "-Wall", "-Wextra", "-Werror", "-x", "c", header]).status() {
        Ok(status) => assert!(status.success(), "the header does not compile"),
        Err(_) if std::env::var_os("TACKY_CRYPTO_NO_CC").is_some() => {
            eprintln!("TACKY_CRYPTO_NO_CC is set and there is no cc on PATH: the header's syntax is left unchecked")
        }
        Err(e) => panic!("no cc to compile the header with ({e}); set TACKY_CRYPTO_NO_CC to skip this check"),
    }
}

/// A call that changes an object's state checks every output before it
/// does (audit 2026-12-07, the contract slip): a NULL `out` or `out_len`
/// is TACKY_OTR_E_NULL with the object as it was, so the same call with
/// good outputs still succeeds after.
#[test]
fn a_null_output_leaves_the_state_unchanged() {
    unsafe {
        let mut dh = null_mut();
        assert_eq!(tacky_otr_dh_new(&mut dh), 0);
        let mut big = [0u8; TACKY_OTR_MPI_MAX];
        let mut hash = [0u8; 32];
        let mut len = 0;
        assert_eq!(tacky_otr_dh_commit(dh, big.as_mut_ptr(), big.len(), null_mut(), hash.as_mut_ptr()), TACKY_OTR_E_NULL);
        assert_eq!(hash, [0; 32], "nothing written on a failure");
        assert_eq!(tacky_otr_dh_commit(dh, null_mut(), big.len(), &mut len, hash.as_mut_ptr()), TACKY_OTR_E_NULL);
        assert_eq!(tacky_otr_dh_commit(dh, big.as_mut_ptr(), big.len(), &mut len, hash.as_mut_ptr()), 0, "not committed by the failures");
        tacky_otr_dh_free(dh);

        // SMP up to message 3, then step 4 with a NULL out_len, then again.
        let (fa, fb, ssid, secret) = ([1u8; 20], [2u8; 20], [3u8; 8], b"secret");
        let (mut a, mut b) = (null_mut(), null_mut());
        assert_eq!(tacky_otr_smp_new(&mut a), 0);
        assert_eq!(tacky_otr_smp_new(&mut b), 0);
        let m1 = smp_call(|o, c, l| tacky_otr_smp_step1(a, fa.as_ptr(), fb.as_ptr(), ssid.as_ptr(), secret.as_ptr(), secret.len(), o, c, l));
        assert_eq!(tacky_otr_smp_step2a(b, m1.as_ptr(), m1.len()), 0);
        let m2 = smp_call(|o, c, l| tacky_otr_smp_step2b(b, fb.as_ptr(), fa.as_ptr(), ssid.as_ptr(), secret.as_ptr(), secret.len(), o, c, l));
        let m3 = smp_call(|o, c, l| tacky_otr_smp_step3(a, m2.as_ptr(), m2.len(), o, c, l));
        let mut out = vec![0u8; TACKY_OTR_SMP_MAX];
        let mut matched = -1;
        assert_eq!(tacky_otr_smp_step4(b, m3.as_ptr(), m3.len(), out.as_mut_ptr(), out.len(), null_mut(), &mut matched), TACKY_OTR_E_NULL);
        assert_eq!(matched, -1, "nothing written on a failure");
        assert_eq!(tacky_otr_smp_step4(b, m3.as_ptr(), m3.len(), null_mut(), out.len(), &mut len, &mut matched), TACKY_OTR_E_NULL);
        let m4 = smp_call(|o, c, l| tacky_otr_smp_step4(b, m3.as_ptr(), m3.len(), o, c, l, &mut matched));
        assert_eq!(matched, 1);
        let mut alice = -1;
        assert_eq!(tacky_otr_smp_step5(a, m4.as_ptr(), m4.len(), &mut alice), 0);
        assert_eq!(alice, 1);
        tacky_otr_smp_free(a);
        tacky_otr_smp_free(b);
    }
}
