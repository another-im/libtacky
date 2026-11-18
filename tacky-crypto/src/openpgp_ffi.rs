//! The C ABI of [`crate::openpgp`], declared in include/tacky_crypto.h
//! (its OpenPGP part); the header is where each function's contract is
//! written down. Built with `capi` whether or not `openpgp` is: without it
//! every function answers [`TACKY_CRYPTO_E_NOT_BUILT`] (and
//! `tacky_crypto_openpgp_available` 0), so a binding compiles the same in
//! every build and says at run time what the build lacks.
//!
//! The one exception to the header's rule that nothing allocates on the
//! caller's behalf: an OpenPGP result's length is only known once it is
//! made, and a second call would make a different one (fresh session keys
//! and salts), so a result is an object this library allocates, read with
//! the accessors and wiped by `tacky_crypto_openpgp_free`.
#![allow(unsafe_code)]
#![allow(clippy::too_many_arguments)]
// Without `openpgp` the arguments are checked and then not used.
#![cfg_attr(not(feature = "openpgp"), allow(unused_variables, unused_imports, dead_code))]

use std::ffi::{c_char, c_int};
use std::{ptr, slice};

use zeroize::Zeroizing;

use crate::ffi::{TACKY_CRYPTO_E_ARG, TACKY_CRYPTO_E_INTERNAL, TACKY_CRYPTO_E_NULL, bytes, guarded};

/// This build has no OpenPGP (built without the feature `openpgp`).
pub const TACKY_CRYPTO_E_NOT_BUILT: c_int = -7;
/// An OpenPGP key that does not parse, does not verify or cannot do the
/// operation.
pub const TACKY_CRYPTO_E_KEY: c_int = -8;
/// Data that is not the OpenPGP message, signature or armor the call reads.
pub const TACKY_CRYPTO_E_MESSAGE: c_int = -9;
/// An OpenPGP message that does not decrypt with the key or passphrase.
pub const TACKY_CRYPTO_E_DECRYPT: c_int = -10;
/// A passphrase that does not unlock a protected secret key.
pub const TACKY_CRYPTO_E_PASSPHRASE: c_int = -11;

/// `tacky_crypto_openpgp_encrypt`'s flags: ZLIB compression (bit 0) and
/// the format (bits 1-2): auto, v1 (what GnuPG reads), v2.
pub const TACKY_CRYPTO_OPENPGP_COMPRESS: c_int = 1;
pub const TACKY_CRYPTO_OPENPGP_AUTO: c_int = 0;
pub const TACKY_CRYPTO_OPENPGP_V1: c_int = 2;
pub const TACKY_CRYPTO_OPENPGP_V2: c_int = 4;

/// An OpenPGP result (`tacky_crypto_openpgp_t`): the main bytes, a second
/// byte string (keygen's public key), a fingerprint and a flag. Every byte
/// of it is wiped when it is freed.
#[derive(Debug, Default)]
pub struct PgpResult {
    data: Zeroizing<Vec<u8>>,
    public: Zeroizing<Vec<u8>>,
    /// NUL-terminated, empty when none.
    fpr: Vec<u8>,
    valid: c_int,
    /// decrypt's verifying keys that did not read as keys, by index.
    skipped: Vec<usize>,
}

fn fpr_c(fpr: &str) -> Vec<u8> {
    let mut v = fpr.as_bytes().to_vec();
    v.push(0);
    v
}

/// `n` byte strings at `ptrs`/`lens`; both may be null when `n` is 0.
///
/// # Safety
/// For `n` above 0, `ptrs` and `lens` are readable arrays of `n`, each
/// `ptrs[i]` readable for `lens[i]` bytes (or null with a length of 0).
unsafe fn byte_list<'a>(ptrs: *const *const u8, lens: *const usize, n: usize) -> Result<Vec<&'a [u8]>, c_int> {
    if n == 0 {
        return Ok(Vec::new());
    }
    if ptrs.is_null() || lens.is_null() {
        return Err(TACKY_CRYPTO_E_NULL);
    }
    // SAFETY: arrays of `n` by this function's contract.
    let (ptrs, lens) = unsafe { (slice::from_raw_parts(ptrs, n), slice::from_raw_parts(lens, n)) };
    ptrs.iter()
        .zip(lens)
        // SAFETY: each element as `bytes` wants it, by this function's contract.
        .map(|(&p, &l)| unsafe { bytes(p, l) })
        .collect()
}

/// Runs `f` and stores its result in `*out`, or answers its code; `*out`
/// is null on every failure.
///
/// # Safety
/// `out` is null or writable.
unsafe fn produce(out: *mut *mut PgpResult, f: impl FnOnce() -> Result<PgpResult, c_int>) -> c_int {
    // SAFETY: writable when not null, by this function's contract.
    let Some(out) = (unsafe { out.as_mut() }) else { return TACKY_CRYPTO_E_NULL };
    *out = ptr::null_mut();
    match guarded(Err(TACKY_CRYPTO_E_INTERNAL), f) {
        Ok(r) => {
            *out = Box::into_raw(Box::new(r));
            0
        }
        Err(code) => code,
    }
}

#[cfg(feature = "openpgp")]
mod imp {
    use super::*;
    use crate::openpgp::{self, Error};

    pub(super) fn code(e: Error) -> c_int {
        match e {
            Error::Arg => TACKY_CRYPTO_E_ARG,
            Error::Key => TACKY_CRYPTO_E_KEY,
            Error::Message => TACKY_CRYPTO_E_MESSAGE,
            Error::Decrypt => TACKY_CRYPTO_E_DECRYPT,
            Error::Passphrase => TACKY_CRYPTO_E_PASSPHRASE,
        }
    }

    pub(super) fn data(r: Result<Vec<u8>, Error>) -> Result<PgpResult, c_int> {
        Ok(PgpResult { data: Zeroizing::new(r.map_err(code)?), ..Default::default() })
    }

    pub(super) fn decrypted(r: Result<openpgp::Decrypted, Error>) -> Result<PgpResult, c_int> {
        let d = r.map_err(code)?;
        Ok(PgpResult {
            data: d.plain,
            fpr: fpr_c(&d.signed_by),
            valid: c_int::from(d.valid),
            skipped: d.skipped,
            ..Default::default()
        })
    }

    pub(super) fn utf8(b: &[u8]) -> Result<&str, c_int> {
        std::str::from_utf8(b).map_err(|_| TACKY_CRYPTO_E_ARG)
    }

    pub(super) fn signer<'a>(key: &'a [u8], pw: &'a [u8], given: bool) -> Option<(&'a [u8], &'a [u8])> {
        given.then_some((key, pw))
    }
}

/// The body of a function with OpenPGP; without it, the code that says so.
macro_rules! with_pgp {
    ($body:block) => {{
        #[cfg(feature = "openpgp")]
        {
            $body
        }
        #[cfg(not(feature = "openpgp"))]
        {
            Err(TACKY_CRYPTO_E_NOT_BUILT)
        }
    }};
}

/// As the header states for `tacky_crypto_openpgp_available`.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_crypto_openpgp_available() -> c_int {
    c_int::from(cfg!(feature = "openpgp"))
}

/// As the header states for `tacky_crypto_openpgp_keygen`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_keygen(name: *const u8, name_len: usize, addr: *const u8, addr_len: usize, out: *mut *mut PgpResult) -> c_int {
    // SAFETY: the header's contract for each pointer.
    unsafe {
        produce(out, || {
            let (name, addr) = (bytes(name, name_len)?, bytes(addr, addr_len)?);
            with_pgp!({
                let k = crate::openpgp::keygen(imp::utf8(name)?, imp::utf8(addr)?).map_err(imp::code)?;
                Ok(PgpResult { data: k.secret, public: Zeroizing::new(k.public), fpr: fpr_c(&k.fpr), ..Default::default() })
            })
        })
    }
}

/// As the header states for `tacky_crypto_openpgp_fingerprint`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_fingerprint(key: *const u8, key_len: usize, out: *mut *mut PgpResult) -> c_int {
    // SAFETY: the header's contract for each pointer.
    unsafe {
        produce(out, || {
            let key = bytes(key, key_len)?;
            with_pgp!({
                let fpr = crate::openpgp::fingerprint(key).map_err(imp::code)?;
                Ok(PgpResult { fpr: fpr_c(&fpr), ..Default::default() })
            })
        })
    }
}

/// As the header states for `tacky_crypto_openpgp_armor`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_armor(data: *const u8, len: usize, out: *mut *mut PgpResult) -> c_int {
    // SAFETY: the header's contract for each pointer.
    unsafe {
        produce(out, || {
            let data = bytes(data, len)?;
            with_pgp!({ imp::data(crate::openpgp::armor(data).map(String::into_bytes)) })
        })
    }
}

/// As the header states for `tacky_crypto_openpgp_dearmor`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_dearmor(text: *const u8, len: usize, out: *mut *mut PgpResult) -> c_int {
    // SAFETY: the header's contract for each pointer.
    unsafe {
        produce(out, || {
            let text = bytes(text, len)?;
            with_pgp!({ imp::data(crate::openpgp::dearmor(text)) })
        })
    }
}

/// As the header states for `tacky_crypto_openpgp_encrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_encrypt(plain: *const u8, plain_len: usize, to: *const *const u8, to_lens: *const usize, n_to: usize, sign: *const u8, sign_len: usize, pass: *const u8, pass_len: usize, compress: c_int, out: *mut *mut PgpResult) -> c_int {
    // SAFETY: the header's contract for each pointer.
    unsafe {
        produce(out, || {
            let (plain, to) = (bytes(plain, plain_len)?, byte_list(to, to_lens, n_to)?);
            let (key, pw) = (bytes(sign, sign_len)?, bytes(pass, pass_len)?);
            with_pgp!({
                let format = match compress & !TACKY_CRYPTO_OPENPGP_COMPRESS {
                    TACKY_CRYPTO_OPENPGP_AUTO => crate::openpgp::Format::Auto,
                    TACKY_CRYPTO_OPENPGP_V1 => crate::openpgp::Format::V1,
                    TACKY_CRYPTO_OPENPGP_V2 => crate::openpgp::Format::V2,
                    _ => return Err(TACKY_CRYPTO_E_ARG),
                };
                let compress = compress & TACKY_CRYPTO_OPENPGP_COMPRESS != 0;
                imp::data(crate::openpgp::encrypt_format(plain, &to, imp::signer(key, pw, !key.is_empty()), compress, format))
            })
        })
    }
}

/// As the header states for `tacky_crypto_openpgp_decrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_decrypt(msg: *const u8, msg_len: usize, secret: *const u8, secret_len: usize, pass: *const u8, pass_len: usize, verify: *const *const u8, verify_lens: *const usize, n_verify: usize, max: usize, out: *mut *mut PgpResult) -> c_int {
    // SAFETY: the header's contract for each pointer.
    unsafe {
        produce(out, || {
            let (msg, secret, pw) = (bytes(msg, msg_len)?, bytes(secret, secret_len)?, bytes(pass, pass_len)?);
            let verify = byte_list(verify, verify_lens, n_verify)?;
            with_pgp!({ imp::decrypted(crate::openpgp::decrypt(msg, secret, pw, &verify, max)) })
        })
    }
}

/// As the header states for `tacky_crypto_openpgp_sign`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_sign(data: *const u8, len: usize, secret: *const u8, secret_len: usize, pass: *const u8, pass_len: usize, out: *mut *mut PgpResult) -> c_int {
    // SAFETY: the header's contract for each pointer.
    unsafe {
        produce(out, || {
            let (data, secret, pw) = (bytes(data, len)?, bytes(secret, secret_len)?, bytes(pass, pass_len)?);
            with_pgp!({ imp::data(crate::openpgp::sign(data, secret, pw)) })
        })
    }
}

/// As the header states for `tacky_crypto_openpgp_verify`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_verify(data: *const u8, len: usize, sig: *const u8, sig_len: usize, public: *const u8, public_len: usize, out: *mut *mut PgpResult) -> c_int {
    // SAFETY: the header's contract for each pointer.
    unsafe {
        produce(out, || {
            let (data, sig, public) = (bytes(data, len)?, bytes(sig, sig_len)?, bytes(public, public_len)?);
            with_pgp!({
                let ok = crate::openpgp::verify(data, sig, public).map_err(imp::code)?;
                Ok(PgpResult { valid: c_int::from(ok), ..Default::default() })
            })
        })
    }
}

/// As the header states for `tacky_crypto_openpgp_symmetric_encrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_symmetric_encrypt(data: *const u8, len: usize, pass: *const u8, pass_len: usize, sign: *const u8, sign_len: usize, sign_pass: *const u8, sign_pass_len: usize, out: *mut *mut PgpResult) -> c_int {
    // SAFETY: the header's contract for each pointer.
    unsafe {
        produce(out, || {
            let (data, pw) = (bytes(data, len)?, bytes(pass, pass_len)?);
            let (key, key_pw) = (bytes(sign, sign_len)?, bytes(sign_pass, sign_pass_len)?);
            with_pgp!({
                imp::data(crate::openpgp::symmetric_encrypt(data, pw, imp::signer(key, key_pw, !key.is_empty())))
            })
        })
    }
}

/// As the header states for `tacky_crypto_openpgp_symmetric_decrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_symmetric_decrypt(msg: *const u8, msg_len: usize, pass: *const u8, pass_len: usize, verify: *const *const u8, verify_lens: *const usize, n_verify: usize, max: usize, out: *mut *mut PgpResult) -> c_int {
    // SAFETY: the header's contract for each pointer.
    unsafe {
        produce(out, || {
            let (msg, pw) = (bytes(msg, msg_len)?, bytes(pass, pass_len)?);
            let verify = byte_list(verify, verify_lens, n_verify)?;
            with_pgp!({ imp::decrypted(crate::openpgp::symmetric_decrypt(msg, pw, &verify, max)) })
        })
    }
}

/// As the header states for `tacky_crypto_openpgp_secret_encrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_secret_encrypt(secret: *const u8, len: usize, pass: *const u8, pass_len: usize, out: *mut *mut PgpResult) -> c_int {
    // SAFETY: the header's contract for each pointer.
    unsafe {
        produce(out, || {
            let (secret, pw) = (bytes(secret, len)?, bytes(pass, pass_len)?);
            with_pgp!({ imp::data(crate::openpgp::secret_encrypt(secret, pw)) })
        })
    }
}

/// As the header states for `tacky_crypto_openpgp_secret_decrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_secret_decrypt(blob: *const u8, len: usize, pass: *const u8, pass_len: usize, out: *mut *mut PgpResult) -> c_int {
    // SAFETY: the header's contract for each pointer.
    unsafe {
        produce(out, || {
            let (blob, pw) = (bytes(blob, len)?, bytes(pass, pass_len)?);
            with_pgp!({
                let key = crate::openpgp::secret_decrypt(blob, pw).map_err(imp::code)?;
                Ok(PgpResult { data: key, ..Default::default() })
            })
        })
    }
}

/// As the header states for `tacky_crypto_openpgp_data`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_data(r: *const PgpResult, len: *mut usize) -> *const u8 {
    // SAFETY: a live result or null, and a writable size_t or null.
    let (r, len) = unsafe { (r.as_ref(), len.as_mut()) };
    let (p, n) = r.map_or((ptr::null(), 0), |r| (r.data.as_ptr(), r.data.len()));
    if let Some(len) = len {
        *len = n;
    }
    p
}

/// As the header states for `tacky_crypto_openpgp_public`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_public(r: *const PgpResult, len: *mut usize) -> *const u8 {
    // SAFETY: a live result or null, and a writable size_t or null.
    let (r, len) = unsafe { (r.as_ref(), len.as_mut()) };
    let (p, n) = r.map_or((ptr::null(), 0), |r| (r.public.as_ptr(), r.public.len()));
    if let Some(len) = len {
        *len = n;
    }
    p
}

/// As the header states for `tacky_crypto_openpgp_fpr`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_fpr(r: *const PgpResult) -> *const c_char {
    // SAFETY: a live result or null.
    match unsafe { r.as_ref() } {
        Some(r) if !r.fpr.is_empty() => r.fpr.as_ptr().cast(),
        _ => c"".as_ptr(),
    }
}

/// As the header states for `tacky_crypto_openpgp_valid`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_valid(r: *const PgpResult) -> c_int {
    // SAFETY: a live result or null.
    unsafe { r.as_ref() }.map_or(0, |r| r.valid)
}

/// As the header states for `tacky_crypto_openpgp_skipped`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_skipped(r: *const PgpResult, n: *mut usize) -> *const usize {
    // SAFETY: a live result or null, and a writable size_t or null.
    let (r, n) = unsafe { (r.as_ref(), n.as_mut()) };
    let (p, len) = r.map_or((ptr::null(), 0), |r| (r.skipped.as_ptr(), r.skipped.len()));
    if let Some(n) = n {
        *n = len;
    }
    p
}

/// As the header states for `tacky_crypto_openpgp_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_free(r: *mut PgpResult) {
    if !r.is_null() {
        // SAFETY: a result from this library, not freed before.
        drop(unsafe { Box::from_raw(r) });
    }
}

/// What `tacky_crypto_openpgp_info` reads (`tacky_crypto_openpgp_info_t`),
/// every string NUL-terminated.
#[derive(Debug)]
pub struct PgpInfo {
    fpr: Vec<u8>,
    algo: Vec<u8>,
    created: u32,
    secret: c_int,
    userids: Vec<Vec<u8>>,
    subkeys: Vec<(Vec<u8>, Vec<u8>, u32, Vec<u8>)>,
}

/// As the header states for `tacky_crypto_openpgp_info`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_info(key: *const u8, len: usize, out: *mut *mut PgpInfo) -> c_int {
    // SAFETY: writable when not null, by the header's contract.
    let Some(out) = (unsafe { out.as_mut() }) else { return TACKY_CRYPTO_E_NULL };
    *out = ptr::null_mut();
    let made = guarded(Err(TACKY_CRYPTO_E_INTERNAL), || {
        // SAFETY: the header's contract for `key`.
        let key = unsafe { bytes(key, len) }?;
        with_pgp!({
            let i = crate::openpgp::info(key).map_err(imp::code)?;
            Ok(PgpInfo {
                fpr: fpr_c(&i.fpr),
                algo: fpr_c(&i.algo),
                created: i.created,
                secret: c_int::from(i.secret),
                userids: i.userids.iter().map(|u| fpr_c(u)).collect(),
                subkeys: i
                    .subkeys
                    .iter()
                    .map(|s| (fpr_c(&s.fpr), fpr_c(&s.algo), s.created, fpr_c(&s.usage.join(" "))))
                    .collect(),
            })
        })
    });
    match made {
        Ok(i) => {
            *out = Box::into_raw(Box::new(i));
            0
        }
        Err(code) => code,
    }
}

/// A NUL-terminated string's pointer, or `""`.
fn c_str(v: Option<&Vec<u8>>) -> *const c_char {
    v.map_or(c"".as_ptr(), |v| v.as_ptr().cast())
}

/// As the header states for `tacky_crypto_openpgp_info_get`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_info_get(i: *const PgpInfo, created: *mut u32, secret: *mut c_int, n_userids: *mut usize, n_subkeys: *mut usize) -> *const c_char {
    // SAFETY: a live info or null; each out pointer writable or null.
    let Some(i) = (unsafe { i.as_ref() }) else { return c"".as_ptr() };
    // SAFETY: as above.
    unsafe {
        if let Some(c) = created.as_mut() {
            *c = i.created;
        }
        if let Some(s) = secret.as_mut() {
            *s = i.secret;
        }
        if let Some(n) = n_userids.as_mut() {
            *n = i.userids.len();
        }
        if let Some(n) = n_subkeys.as_mut() {
            *n = i.subkeys.len();
        }
    }
    i.fpr.as_ptr().cast()
}

/// As the header states for `tacky_crypto_openpgp_info_algo`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_info_algo(i: *const PgpInfo) -> *const c_char {
    // SAFETY: a live info or null.
    c_str(unsafe { i.as_ref() }.map(|i| &i.algo))
}

/// As the header states for `tacky_crypto_openpgp_info_userid`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_info_userid(i: *const PgpInfo, index: usize) -> *const c_char {
    // SAFETY: a live info or null.
    c_str(unsafe { i.as_ref() }.and_then(|i| i.userids.get(index)))
}

/// As the header states for `tacky_crypto_openpgp_info_subkey`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_info_subkey(i: *const PgpInfo, index: usize, algo: *mut *const c_char, created: *mut u32, usage: *mut *const c_char) -> *const c_char {
    // SAFETY: a live info or null.
    let sub = unsafe { i.as_ref() }.and_then(|i| i.subkeys.get(index));
    // SAFETY: each out pointer writable or null.
    unsafe {
        if let Some(a) = algo.as_mut() {
            *a = c_str(sub.map(|s| &s.1));
        }
        if let Some(c) = created.as_mut() {
            *c = sub.map_or(0, |s| s.2);
        }
        if let Some(u) = usage.as_mut() {
            *u = c_str(sub.map(|s| &s.3));
        }
    }
    c_str(sub.map(|s| &s.0))
}

/// As the header states for `tacky_crypto_openpgp_info_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_openpgp_info_free(i: *mut PgpInfo) {
    if !i.is_null() {
        // SAFETY: an info from this library, not freed before.
        drop(unsafe { Box::from_raw(i) });
    }
}
