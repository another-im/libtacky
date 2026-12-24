//! The C ABI (src/ffi.rs, include/tacky_openpgp.h) called as C would:
//! results as objects, every code provoked once, NULL handling, and the
//! header held to the source.
#![cfg(feature = "capi")]
#![allow(unsafe_code)]

use std::ffi::CStr;
use std::ptr::{null, null_mut};

use tacky_openpgp::ffi::*;

/// A result's data as a Vec, then freed.
unsafe fn take(r: *mut PgpResult) -> Vec<u8> {
    let mut len = 0;
    let p = unsafe { tacky_openpgp_data(r, &mut len) };
    let v = if len == 0 { Vec::new() } else { unsafe { std::slice::from_raw_parts(p, len) }.to_vec() };
    unsafe { tacky_openpgp_free(r) };
    v
}

#[test]
fn round_trip_through_the_c_abi() {
    unsafe {
        let mut k = null_mut();
        assert_eq!(tacky_openpgp_keygen(b"Ann".as_ptr(), 3, b"ann@example.org".as_ptr(), 15, &mut k), 0);
        let fpr = CStr::from_ptr(tacky_openpgp_fpr(k)).to_str().unwrap().to_owned();
        assert_eq!(fpr.len(), 40);
        let mut plen = 0;
        let p = tacky_openpgp_public(k, &mut plen);
        let public = std::slice::from_raw_parts(p, plen).to_vec();
        let secret = take(k);

        let mut f = null_mut();
        assert_eq!(tacky_openpgp_fingerprint(public.as_ptr(), public.len(), &mut f), 0);
        assert_eq!(CStr::from_ptr(tacky_openpgp_fpr(f)).to_str().unwrap(), fpr);
        tacky_openpgp_free(f);

        let to = [public.as_ptr()];
        let lens = [public.len()];
        let mut m = null_mut();
        let rc = tacky_openpgp_encrypt(b"hi".as_ptr(), 2, to.as_ptr(), lens.as_ptr(), 1, secret.as_ptr(), secret.len(), null(), 0, 1, &mut m);
        assert_eq!(rc, 0);
        let msg = take(m);

        let mut d = null_mut();
        let rc = tacky_openpgp_decrypt(msg.as_ptr(), msg.len(), secret.as_ptr(), secret.len(), null(), 0, to.as_ptr(), lens.as_ptr(), 1, 0, &mut d);
        assert_eq!(rc, 0);
        assert_eq!(tacky_openpgp_valid(d), 1);
        assert_eq!(CStr::from_ptr(tacky_openpgp_fpr(d)).to_str().unwrap(), fpr);
        let mut n = 9;
        tacky_openpgp_skipped(d, &mut n);
        assert_eq!(n, 0);
        assert_eq!(take(d), b"hi");
        // A bad verifying key beside the good one: skipped, reported.
        let vs = [b"junk".as_ptr(), public.as_ptr()];
        let vl = [4usize, public.len()];
        let mut d = null_mut();
        assert_eq!(tacky_openpgp_decrypt(msg.as_ptr(), msg.len(), secret.as_ptr(), secret.len(), null(), 0, vs.as_ptr(), vl.as_ptr(), 2, 0, &mut d), 0);
        assert_eq!(tacky_openpgp_valid(d), 1);
        let p = tacky_openpgp_skipped(d, &mut n);
        assert_eq!(std::slice::from_raw_parts(p, n), [0]);
        tacky_openpgp_free(d);
        // A limit below the plaintext.
        let mut d = null_mut();
        assert_eq!(tacky_openpgp_decrypt(msg.as_ptr(), msg.len(), secret.as_ptr(), secret.len(), null(), 0, null(), null(), 0, 1, &mut d), TACKY_OPENPGP_E_MESSAGE);
        assert!(d.is_null());

        let mut s = null_mut();
        assert_eq!(tacky_openpgp_sign(b"x".as_ptr(), 1, secret.as_ptr(), secret.len(), null(), 0, &mut s), 0);
        let sig = take(s);
        let mut v = null_mut();
        assert_eq!(tacky_openpgp_verify(b"x".as_ptr(), 1, sig.as_ptr(), sig.len(), public.as_ptr(), public.len(), &mut v), 0);
        assert_eq!(tacky_openpgp_valid(v), 1);
        tacky_openpgp_free(v);

        let mut e = null_mut();
        assert_eq!(tacky_openpgp_symmetric_encrypt(b"sj".as_ptr(), 2, b"pw".as_ptr(), 2, secret.as_ptr(), secret.len(), null(), 0, &mut e), 0);
        let sym = take(e);
        let mut o = null_mut();
        assert_eq!(tacky_openpgp_symmetric_decrypt(sym.as_ptr(), sym.len(), b"pw".as_ptr(), 2, to.as_ptr(), lens.as_ptr(), 1, 0, &mut o), 0);
        assert_eq!(tacky_openpgp_valid(o), 1);
        assert_eq!(take(o), b"sj");

        let mut b = null_mut();
        assert_eq!(tacky_openpgp_secret_encrypt(secret.as_ptr(), secret.len(), b"code".as_ptr(), 4, &mut b), 0);
        let blob = take(b);
        let mut r = null_mut();
        assert_eq!(tacky_openpgp_secret_decrypt(blob.as_ptr(), blob.len(), b"code".as_ptr(), 4, &mut r), 0);
        assert_eq!(take(r), secret);

        let mut a = null_mut();
        assert_eq!(tacky_openpgp_armor(public.as_ptr(), public.len(), &mut a), 0);
        let text = take(a);
        assert!(text.starts_with(b"-----BEGIN PGP PUBLIC KEY BLOCK-----"));
        let mut da = null_mut();
        assert_eq!(tacky_openpgp_dearmor(text.as_ptr(), text.len(), &mut da), 0);
        assert_eq!(take(da), public);

        let mut i = null_mut();
        assert_eq!(tacky_openpgp_info(secret.as_ptr(), secret.len(), &mut i), 0);
        let (mut created, mut sec, mut nu, mut ns) = (0u32, 0, 0usize, 0usize);
        let ifpr = CStr::from_ptr(tacky_openpgp_info_get(i, &mut created, &mut sec, &mut nu, &mut ns));
        assert_eq!((ifpr.to_str().unwrap(), sec, nu, ns), (fpr.as_str(), 1, 1, 1));
        assert!(created > 1_700_000_000);
        assert_eq!(CStr::from_ptr(tacky_openpgp_info_algo(i)).to_str().unwrap(), "ed25519");
        assert_eq!((tacky_openpgp_info_encrypts(i), tacky_openpgp_info_encrypts(null())), (1, 0));
        assert_eq!(CStr::from_ptr(tacky_openpgp_info_userid(i, 0)).to_str().unwrap(), "Ann <ann@example.org>");
        assert_eq!(CStr::from_ptr(tacky_openpgp_info_userid(i, 1)).to_bytes(), b"", "past the end");
        let (mut algo, mut screated, mut usage) = (null(), 0u32, null());
        let sfpr = CStr::from_ptr(tacky_openpgp_info_subkey(i, 0, &mut algo, &mut screated, &mut usage));
        assert_eq!(sfpr.to_bytes().len(), 40);
        assert_eq!(CStr::from_ptr(algo).to_str().unwrap(), "cv25519");
        assert_eq!(CStr::from_ptr(usage).to_str().unwrap(), "encrypt");
        assert_eq!(screated, created);
        assert_eq!(CStr::from_ptr(tacky_openpgp_info_subkey(i, 5, null_mut(), null_mut(), null_mut())).to_bytes(), b"");
        tacky_openpgp_info_free(i);
    }
}

#[test]
fn every_code_once() {
    unsafe {
        let mut r = null_mut();
        assert_eq!(tacky_openpgp_keygen(null(), 0, b"a<b".as_ptr(), 3, &mut r), TACKY_OPENPGP_E_ARG);
        assert!(r.is_null());
        assert_eq!(tacky_openpgp_keygen(null(), 0, b"\xff".as_ptr(), 1, &mut r), TACKY_OPENPGP_E_ARG, "not UTF-8");
        assert_eq!(tacky_openpgp_keygen(null(), 3, b"a@b".as_ptr(), 3, &mut r), TACKY_OPENPGP_E_NULL);
        assert_eq!(tacky_openpgp_keygen(null(), 0, b"a@b".as_ptr(), 3, null_mut()), TACKY_OPENPGP_E_NULL);
        assert_eq!(tacky_openpgp_fingerprint(b"junk".as_ptr(), 4, &mut r), TACKY_OPENPGP_E_KEY);
        assert_eq!(tacky_openpgp_dearmor(b"junk".as_ptr(), 4, &mut r), TACKY_OPENPGP_E_MESSAGE);
        assert_eq!(tacky_openpgp_encrypt(b"x".as_ptr(), 1, null(), null(), 0, null(), 0, null(), 0, 0, &mut r), TACKY_OPENPGP_E_ARG);
        assert_eq!(tacky_openpgp_encrypt(b"x".as_ptr(), 1, null(), null(), 1, null(), 0, null(), 0, 0, &mut r), TACKY_OPENPGP_E_NULL);

        let mut k = null_mut();
        assert_eq!(tacky_openpgp_keygen(null(), 0, b"a@b".as_ptr(), 3, &mut k), 0);
        let mut plen = 0;
        let p = tacky_openpgp_public(k, &mut plen);
        let public = std::slice::from_raw_parts(p, plen).to_vec();
        let secret = take(k);
        let mut m = null_mut();
        let to = [public.as_ptr()];
        let lens = [public.len()];
        assert_eq!(tacky_openpgp_encrypt(b"x".as_ptr(), 1, to.as_ptr(), lens.as_ptr(), 1, null(), 0, null(), 0, 6, &mut m), TACKY_OPENPGP_E_ARG, "two formats");
        assert_eq!(tacky_openpgp_encrypt(b"x".as_ptr(), 1, to.as_ptr(), lens.as_ptr(), 1, null(), 0, null(), 0, 8, &mut m), TACKY_OPENPGP_E_ARG, "an unknown bit");
        assert_eq!(tacky_openpgp_encrypt(b"x".as_ptr(), 1, to.as_ptr(), lens.as_ptr(), 1, null(), 0, null(), 0, TACKY_OPENPGP_V1 | TACKY_OPENPGP_COMPRESS, &mut m), 0);
        let mut vlen = 0;
        let v = tacky_openpgp_data(m, &mut vlen);
        assert_eq!(*v.add(2), 3, "v1: a v3 PKESK");
        tacky_openpgp_free(m);
        m = null_mut();
        assert_eq!(tacky_openpgp_encrypt(b"x".as_ptr(), 1, to.as_ptr(), lens.as_ptr(), 1, null(), 0, null(), 0, 0, &mut m), 0);
        let msg = take(m);
        let mut o = null_mut();
        assert_eq!(tacky_openpgp_symmetric_decrypt(msg.as_ptr(), msg.len(), b"pw".as_ptr(), 2, null(), null(), 0, 0, &mut o), TACKY_OPENPGP_E_DECRYPT);
        assert!(o.is_null());
        let _ = secret;
        // Accessors take NULL as the empty result.
        let mut len = 7;
        assert!(tacky_openpgp_data(null(), &mut len).is_null());
        assert_eq!(len, 0);
        assert_eq!(CStr::from_ptr(tacky_openpgp_fpr(null())).to_bytes(), b"");
        assert_eq!(tacky_openpgp_valid(null()), 0);
        tacky_openpgp_free(null_mut());
        tacky_openpgp_info_free(null_mut());
        assert_eq!(CStr::from_ptr(tacky_openpgp_info_algo(null())).to_bytes(), b"");
    }
}

/// The header declares every function the source exports, and the constants
/// have one value in both.
#[test]
fn header_and_source_agree() {
    use std::collections::{BTreeMap, BTreeSet};
    let source = include_str!("../src/ffi.rs");
    let header = include_str!("../include/tacky_openpgp.h");
    let code: String = header.split("/*").map(|s| s.split_once("*/").map_or(s, |(_, code)| code)).collect();
    let ident = |c: char| !(c.is_ascii_alphanumeric() || c == '_');
    let defined: BTreeSet<&str> =
        source.split("#[unsafe(no_mangle)]").skip(1).filter_map(|s| s.split_once(" fn ")?.1.split('(').next()).collect();
    let declared: BTreeSet<&str> = code
        .split('(')
        .filter_map(|s| s.rsplit(ident).next())
        .filter(|name| name.starts_with("tacky_openpgp_"))
        .collect();
    assert_eq!(defined.len(), 26);
    assert_eq!(defined, declared);
    let of_header: BTreeMap<&str, i64> = code
        .lines()
        .filter_map(|l| l.strip_prefix("#define TACKY_OPENPGP_"))
        .filter_map(|l| {
            let (name, value) = l.split_once(char::is_whitespace)?;
            Some((name, value.trim().trim_matches(['(', ')']).parse().ok()?))
        })
        .collect();
    let of_source: BTreeMap<&str, i64> = source
        .lines()
        .filter_map(|l| l.strip_prefix("pub const TACKY_OPENPGP_"))
        .filter_map(|l| {
            let (name, value) = l.split_once(": c_int = ")?;
            Some((name, value.trim_end_matches(';').parse().ok()?))
        })
        .collect();
    assert_eq!(of_header.len(), 8 + 4);
    assert_eq!(of_header, of_source);
}
