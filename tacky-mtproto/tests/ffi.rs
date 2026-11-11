//! MTProto 2.0's C ABI (include/tacky_mtproto.h) called as C calls it: one
//! vector per function from tests/mtproto/vectors.txt (gen.py's, a second
//! implementation), every code the header documents, and the header and the
//! source agreeing. The crate's own tests (src/lib.rs) hold the rest of the
//! vectors and the edge cases.

use std::collections::{BTreeMap, BTreeSet};
use std::process::Command;
use std::ptr::{null, null_mut};

use tacky_mtproto::ffi::*;

fn hex(s: &str) -> Vec<u8> {
    (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()
}

fn vector(kind: &str, name: &str) -> BTreeMap<String, Vec<u8>> {
    let line = include_str!("mtproto/vectors.txt")
        .lines()
        .find(|l| l.starts_with(&format!("{kind} {name} ")))
        .unwrap_or_else(|| panic!("no {kind} {name}"));
    line.split(' ')
        .skip(2)
        .map(|w| w.split_once('=').unwrap())
        .map(|(k, v)| (k.to_string(), if k == "fp" || k == "g" || k == "x" || k == "verdict" { v.as_bytes().to_vec() } else { hex(v) }))
        .collect()
}

fn number(v: &[u8]) -> i64 {
    std::str::from_utf8(v).unwrap().parse().unwrap()
}

const UNTOUCHED: u8 = 0xa5;

#[test]
fn the_header_defines_the_rust_constants() {
    let header = include_str!("../include/tacky_mtproto.h");
    assert!(header.contains(&format!("#define TACKY_MTPROTO_KEY_LEN {TACKY_MTPROTO_KEY_LEN}\n")));
    assert!(header.contains("#define TACKY_MTPROTO_SEAL_OVERHEAD (16 + 4 + 1024)\n"));
    assert_eq!(TACKY_MTPROTO_SEAL_OVERHEAD, 16 + 4 + 1024);
}

#[test]
fn dh_through_the_abi() {
    let v = vector("dh", "telegram-g3");
    let (p, g) = (&v["p"], number(&v["g"]) as i32);
    let mut key = [UNTOUCHED; 256];
    unsafe {
        assert_eq!(tacky_mtproto_dh_check(p.as_ptr(), g, null(), 0), 0);
        assert_eq!(tacky_mtproto_dh_check(p.as_ptr(), g, null(), 5), 0, "a NULL peer is no peer, whatever its length");
        assert_eq!(tacky_mtproto_dh_check(p.as_ptr(), g, v["ga"].as_ptr(), 256), 0);
        assert_eq!(tacky_mtproto_dh_check(p.as_ptr(), 2, null(), 0), TACKY_MTPROTO_E_INVALID);
        assert_eq!(tacky_mtproto_dh_check(p.as_ptr(), g, [1u8].as_ptr(), 1), TACKY_MTPROTO_E_INVALID);
        assert_eq!(tacky_mtproto_dh_check(null(), g, null(), 0), TACKY_MTPROTO_E_NULL);

        assert_eq!(tacky_mtproto_dh_agree(p.as_ptr(), v["a"].as_ptr(), v["gb"].as_ptr(), 256, key.as_mut_ptr()), 0);
        assert_eq!(key.to_vec(), v["key"]);
        assert_eq!(tacky_mtproto_key_fingerprint(key.as_ptr()), number(&v["fp"]));
        assert_eq!(tacky_mtproto_key_fingerprint(null()), 0);

        let mut refused = [UNTOUCHED; 256];
        assert_eq!(tacky_mtproto_dh_agree(p.as_ptr(), v["a"].as_ptr(), [1u8].as_ptr(), 1, refused.as_mut_ptr()), TACKY_MTPROTO_E_INVALID);
        assert_eq!(refused, [UNTOUCHED; 256], "nothing written");
        assert_eq!(tacky_mtproto_dh_agree(p.as_ptr(), null(), v["gb"].as_ptr(), 256, refused.as_mut_ptr()), TACKY_MTPROTO_E_NULL);
        assert_eq!(tacky_mtproto_dh_agree(p.as_ptr(), v["a"].as_ptr(), v["gb"].as_ptr(), 256, null_mut()), TACKY_MTPROTO_E_NULL);

        let (mut a, mut ga) = ([0u8; 256], [0u8; 256]);
        assert_eq!(tacky_mtproto_dh_keypair(p.as_ptr(), g, [7u8; 256].as_ptr(), a.as_mut_ptr(), ga.as_mut_ptr()), 0);
        let (mut k1, mut k2) = ([0u8; 256], [0u8; 256]);
        assert_eq!(tacky_mtproto_dh_agree(p.as_ptr(), a.as_ptr(), v["gb"].as_ptr(), 256, k1.as_mut_ptr()), 0);
        assert_eq!(tacky_mtproto_dh_agree(p.as_ptr(), v["b"].as_ptr(), ga.as_ptr(), 256, k2.as_mut_ptr()), 0);
        assert_eq!(k1, k2, "a fresh pair agrees with the vector's b");
        assert_eq!(tacky_mtproto_dh_keypair(p.as_ptr(), 2, [7u8; 256].as_ptr(), a.as_mut_ptr(), ga.as_mut_ptr()), TACKY_MTPROTO_E_INVALID);
        assert_eq!(tacky_mtproto_dh_keypair(p.as_ptr(), g, null(), a.as_mut_ptr(), ga.as_mut_ptr()), TACKY_MTPROTO_E_NULL);
        assert_eq!(tacky_mtproto_dh_keypair(p.as_ptr(), g, [7u8; 256].as_ptr(), null_mut(), ga.as_mut_ptr()), TACKY_MTPROTO_E_NULL);
    }
}

#[test]
fn dh_outputs_may_be_the_input_buffers() {
    // The header lets an output be an input buffer itself. Each call here
    // goes through one buffer for an input and an output, and its result
    // must be the separate-buffer call's (under Miri, the aliasing of the
    // old `&mut` beside `&` was undefined behaviour).
    let v = vector("dh", "telegram-g3");
    let (p, g) = (&v["p"], number(&v["g"]) as i32);
    unsafe {
        let mut in_place = [0u8; 256];
        in_place.copy_from_slice(&v["a"]);
        let p_a = in_place.as_mut_ptr();
        assert_eq!(tacky_mtproto_dh_agree(p.as_ptr(), p_a, v["gb"].as_ptr(), 256, p_a), 0);
        assert_eq!(in_place.to_vec(), v["key"], "key_out == a");

        let mut peer = v["gb"].clone();
        let p_peer = peer.as_mut_ptr();
        assert_eq!(tacky_mtproto_dh_agree(p.as_ptr(), v["a"].as_ptr(), p_peer, 256, p_peer), 0);
        assert_eq!(peer, v["key"], "key_out == peer");

        let mut prime = p.clone();
        let p_prime = prime.as_mut_ptr();
        assert_eq!(tacky_mtproto_dh_agree(p_prime, v["a"].as_ptr(), v["gb"].as_ptr(), 256, p_prime), 0);
        assert_eq!(prime, v["key"], "key_out == p");

        // a_out over server_random, then g_a_out over p: the pair must still agree with b.
        let (mut random, mut ga) = ([7u8; 256], [0u8; 256]);
        let p_random = random.as_mut_ptr();
        assert_eq!(tacky_mtproto_dh_keypair(p.as_ptr(), g, p_random, p_random, ga.as_mut_ptr()), 0);
        let (mut k1, mut k2) = ([0u8; 256], [0u8; 256]);
        assert_eq!(tacky_mtproto_dh_agree(p.as_ptr(), random.as_ptr(), v["gb"].as_ptr(), 256, k1.as_mut_ptr()), 0);
        assert_eq!(tacky_mtproto_dh_agree(p.as_ptr(), v["b"].as_ptr(), ga.as_ptr(), 256, k2.as_mut_ptr()), 0);
        assert_eq!(k1, k2, "a_out == server_random");
        let (mut a, mut ga) = ([0u8; 256], p.clone());
        let p_ga = ga.as_mut_ptr();
        assert_eq!(tacky_mtproto_dh_keypair(p_ga, g, [7u8; 256].as_ptr(), a.as_mut_ptr(), p_ga), 0);
        assert_eq!(tacky_mtproto_dh_agree(p.as_ptr(), a.as_ptr(), v["gb"].as_ptr(), 256, k1.as_mut_ptr()), 0);
        assert_eq!(tacky_mtproto_dh_agree(p.as_ptr(), v["b"].as_ptr(), ga.as_ptr(), 256, k2.as_mut_ptr()), 0);
        assert_eq!(k1, k2, "g_a_out == p");

        // A NULL output is refused before anything is written.
        let mut untouched = [UNTOUCHED; 256];
        assert_eq!(tacky_mtproto_dh_keypair(p.as_ptr(), g, [7u8; 256].as_ptr(), untouched.as_mut_ptr(), null_mut()), TACKY_MTPROTO_E_NULL);
        assert_eq!(untouched, [UNTOUCHED; 256], "a_out not written when g_a_out is NULL");
    }
}

#[test]
fn seal_and_open_through_the_abi() {
    let v = vector("seal", "x8-text-pad79");
    let (key, tl) = (&v["key"], &v["tl"]);
    let (mk, ct) = v["out"].split_at(16);
    let mut out = vec![UNTOUCHED; 256];
    let mut len = 0usize;
    unsafe {
        assert_eq!(tacky_mtproto_open(key.as_ptr(), 8, mk.as_ptr(), ct.as_ptr(), ct.len(), out.as_mut_ptr(), out.len(), &mut len), 0);
        assert_eq!(out[..len], tl[..]);
        assert_eq!(tacky_mtproto_open(key.as_ptr(), 0, mk.as_ptr(), ct.as_ptr(), ct.len(), out.as_mut_ptr(), out.len(), &mut len), TACKY_MTPROTO_E_INVALID);
        assert_eq!(tacky_mtproto_open(key.as_ptr(), 4, mk.as_ptr(), ct.as_ptr(), ct.len(), out.as_mut_ptr(), out.len(), &mut len), TACKY_MTPROTO_E_ARG);
        let mut small = [UNTOUCHED; 8];
        assert_eq!(tacky_mtproto_open(key.as_ptr(), 8, mk.as_ptr(), ct.as_ptr(), ct.len(), small.as_mut_ptr(), small.len(), &mut len), TACKY_MTPROTO_E_LENGTH);
        assert_eq!((len, small), (tl.len(), [UNTOUCHED; 8]), "the length told, nothing written");
        assert_eq!(tacky_mtproto_open(key.as_ptr(), 8, null(), ct.as_ptr(), ct.len(), out.as_mut_ptr(), out.len(), &mut len), TACKY_MTPROTO_E_NULL);

        // Seal: the worst case up front, else the size wanted and nothing done.
        let mut sealed = vec![0u8; tl.len() + TACKY_MTPROTO_SEAL_OVERHEAD];
        assert_eq!(tacky_mtproto_seal(key.as_ptr(), 0, tl.as_ptr(), tl.len(), sealed.as_mut_ptr(), sealed.len() - 1, &mut len), TACKY_MTPROTO_E_LENGTH);
        assert_eq!(len, tl.len() + TACKY_MTPROTO_SEAL_OVERHEAD);
        assert_eq!(tacky_mtproto_seal(key.as_ptr(), 0, tl.as_ptr(), tl.len(), sealed.as_mut_ptr(), sealed.len(), &mut len), 0);
        assert!(len <= 16 + 4 + tl.len() + 79 && len % 16 == 0);
        let (mk, ct) = sealed[..len].split_at(16);
        let mut opened = vec![0u8; 256];
        let mut olen = 0;
        assert_eq!(tacky_mtproto_open(key.as_ptr(), 0, mk.as_ptr(), ct.as_ptr(), ct.len(), opened.as_mut_ptr(), opened.len(), &mut olen), 0);
        assert_eq!(opened[..olen], tl[..]);
        assert_eq!(tacky_mtproto_seal(key.as_ptr(), 1, tl.as_ptr(), tl.len(), sealed.as_mut_ptr(), sealed.len(), &mut len), TACKY_MTPROTO_E_ARG);
        assert_eq!(tacky_mtproto_seal(key.as_ptr(), 0, tl.as_ptr(), tl.len(), sealed.as_mut_ptr(), sealed.len(), null_mut()), TACKY_MTPROTO_E_NULL);
        assert_eq!(tacky_mtproto_seal(key.as_ptr(), 0, tl.as_ptr(), usize::MAX, sealed.as_mut_ptr(), sealed.len(), &mut len), TACKY_MTPROTO_E_LENGTH);
        assert_eq!(tacky_mtproto_seal(null(), 0, tl.as_ptr(), tl.len(), sealed.as_mut_ptr(), sealed.len(), &mut len), TACKY_MTPROTO_E_NULL);
        // An empty TL object from a NULL pointer.
        assert_eq!(tacky_mtproto_seal(key.as_ptr(), 8, null(), 0, sealed.as_mut_ptr(), sealed.len(), &mut len), 0);
    }
}

#[test]
fn ige_through_the_abi_in_place_and_in_pieces() {
    let v = vector("ige", "blocks-17");
    let (key, iv, plain, cipher) = (&v["key"], &v["iv"], &v["plain"], &v["cipher"]);
    unsafe {
        let enc = tacky_mtproto_ige_new(key.as_ptr(), iv.as_ptr(), 1);
        assert!(!enc.is_null());
        let mut out = vec![0u8; plain.len()];
        assert_eq!(tacky_mtproto_ige_update(enc, plain.as_ptr(), 32, out.as_mut_ptr()), 0);
        assert_eq!(tacky_mtproto_ige_update(enc, plain[32..].as_ptr(), 15, out[32..].as_mut_ptr()), TACKY_MTPROTO_E_LENGTH);
        assert_eq!(tacky_mtproto_ige_update(enc, plain[32..].as_ptr(), plain.len() - 32, out[32..].as_mut_ptr()), 0);
        assert_eq!(&out, cipher);
        assert_eq!(tacky_mtproto_ige_update(enc, plain.as_ptr(), 16, null_mut()), TACKY_MTPROTO_E_NULL);
        tacky_mtproto_ige_free(enc);

        let dec = tacky_mtproto_ige_new(key.as_ptr(), iv.as_ptr(), 0);
        let p = out.as_mut_ptr();
        assert_eq!(tacky_mtproto_ige_update(dec, p, out.len(), p), 0, "in place");
        assert_eq!(&out, plain);
        assert_eq!(tacky_mtproto_ige_update(dec, null(), 0, null_mut()), 0);
        tacky_mtproto_ige_free(dec);

        assert!(tacky_mtproto_ige_new(null(), iv.as_ptr(), 1).is_null());
        assert!(tacky_mtproto_ige_new(key.as_ptr(), null(), 1).is_null());
        assert_eq!(tacky_mtproto_ige_update(null_mut(), plain.as_ptr(), 16, out.as_mut_ptr()), TACKY_MTPROTO_E_NULL);
        tacky_mtproto_ige_free(null_mut());
    }
}

#[test]
fn file_fingerprint_through_the_abi() {
    let v = vector("filefp", "random-1");
    unsafe {
        assert_eq!(i64::from(tacky_mtproto_file_fingerprint(v["key"].as_ptr(), v["iv"].as_ptr())), number(&v["fp"]));
        assert_eq!(tacky_mtproto_file_fingerprint(null(), v["iv"].as_ptr()), 0);
        assert_eq!(tacky_mtproto_file_fingerprint(v["key"].as_ptr(), null()), 0);
    }
}

#[test]
fn header_and_source_name_the_same_functions() {
    let ident = |c: char| !(c.is_ascii_alphanumeric() || c == '_');
    let source = include_str!("../src/ffi.rs");
    let defined: BTreeSet<&str> = source.split("#[unsafe(no_mangle)]").skip(1).filter_map(|s| s.split_once(" fn ")?.1.split('(').next()).collect();
    let header = include_str!("../include/tacky_mtproto.h");
    let code: String = header.split("/*").map(|s| s.split_once("*/").map_or(s, |(_, code)| code)).collect();
    let declared: BTreeSet<&str> = code.split('(').filter_map(|s| s.rsplit(ident).next()).filter(|name| name.starts_with("tacky_mtproto_")).collect();
    assert_eq!(defined.len(), 10);
    assert_eq!(defined, declared);
}

/// Every status code the header defines is the Rust constant of the same
/// name and value, and the other way round.
#[test]
fn header_and_source_define_the_same_codes() {
    let header = include_str!("../include/tacky_mtproto.h");
    let defined: BTreeMap<&str, i64> = header
        .lines()
        .filter_map(|l| l.strip_prefix("#define TACKY_MTPROTO_E_"))
        .filter_map(|l| {
            let (name, value) = l.split_once(char::is_whitespace)?;
            Some((name, value.trim().trim_start_matches('(').trim_end_matches(')').parse().ok()?))
        })
        .collect();
    let source = include_str!("../src/ffi.rs");
    let consts: BTreeMap<&str, i64> = source
        .lines()
        .filter_map(|l| l.strip_prefix("pub const TACKY_MTPROTO_E_"))
        .filter_map(|l| {
            let (name, value) = l.split_once(": c_int = ")?;
            Some((name, value.trim_end_matches(';').parse().ok()?))
        })
        .collect();
    assert_eq!(consts.len(), 6, "{consts:?}");
    assert_eq!(defined, consts);
    assert_eq!(consts["INTERNAL"], TACKY_MTPROTO_E_INTERNAL as i64);
}

/// The header compiles as C. A machine without `cc` fails the test rather
/// than passing it unchecked, unless TACKY_CRYPTO_NO_CC is set, which says
/// so (tacky-crypto's switch, for every crate of the tree).
#[test]
fn header_compiles_as_c() {
    let header = concat!(env!("CARGO_MANIFEST_DIR"), "/include/tacky_mtproto.h");
    match Command::new("cc").args(["-fsyntax-only", "-Wall", "-Wextra", "-Werror", "-x", "c", header]).status() {
        Ok(status) => assert!(status.success(), "the header does not compile"),
        Err(_) if std::env::var_os("TACKY_CRYPTO_NO_CC").is_some() => {
            eprintln!("TACKY_CRYPTO_NO_CC is set and there is no cc on PATH: the header's syntax is left unchecked")
        }
        Err(e) => panic!("no cc to compile the header with ({e}); set TACKY_CRYPTO_NO_CC to skip this check"),
    }
}
