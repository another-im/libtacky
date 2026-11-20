//! The C ABI over the crate, declared in include/tacky_crypto.h; the header
//! is where each function's contract is written down, and the comments here
//! say only how the Rust keeps it.
//!
//! Every pointer is checked before it becomes a slice, every result lands in
//! a caller's buffer, and no panic crosses the boundary: the one wrapper
//! every function goes through catches it and answers
//! [`TACKY_CRYPTO_E_INTERNAL`].
#![allow(unsafe_code)]
// The signatures are C's, argument for argument; bundling them into structs
// would only move the count into the header.
#![allow(clippy::too_many_arguments)]

use std::ffi::{c_char, c_int};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::{mem, ptr, slice};

use zeroize::{Zeroize, Zeroizing};

use crate::aes::{self, Mode};
use crate::hash::{self, Hash};
use crate::mtproto::{self, Ige};
use crate::{Error, curve, random};

/// The operating system gave no random bytes.
pub const TACKY_CRYPTO_E_RANDOM: c_int = -1;
/// A key, IV, input or output length the primitive does not take, or an
/// output buffer too small for the result.
pub const TACKY_CRYPTO_E_LENGTH: c_int = -2;
/// Padding, a tag or a key did not verify.
pub const TACKY_CRYPTO_E_INVALID: c_int = -3;
/// A null pointer where bytes were expected.
pub const TACKY_CRYPTO_E_NULL: c_int = -4;
/// A hash or mode number the header does not define.
pub const TACKY_CRYPTO_E_ARG: c_int = -5;
/// A panic below the boundary, caught there. Its own code since 2026-10-07
/// (review of tacky-crypto and tacky-keyring, nit 2): it was
/// [`TACKY_CRYPTO_E_INVALID`], so a bug read to SQLCipher and the ratchet
/// as a forgery or bad padding.
pub const TACKY_CRYPTO_E_INTERNAL: c_int = -6;

/// [`Hash::Sha1`].
pub const TACKY_CRYPTO_SHA1: c_int = 1;
/// [`Hash::Sha256`].
pub const TACKY_CRYPTO_SHA256: c_int = 2;
/// [`Hash::Sha512`].
pub const TACKY_CRYPTO_SHA512: c_int = 3;
/// [`Hash::Sha3_256`].
pub const TACKY_CRYPTO_SHA3_256: c_int = 4;
/// [`Hash::Sha3_512`].
pub const TACKY_CRYPTO_SHA3_512: c_int = 5;
/// [`Hash::Blake2b256`].
pub const TACKY_CRYPTO_BLAKE2B_256: c_int = 6;
/// [`Hash::Blake2b512`].
pub const TACKY_CRYPTO_BLAKE2B_512: c_int = 7;

/// [`Mode::CbcPkcs7`].
pub const TACKY_CRYPTO_AES_CBC_PKCS7: c_int = 1;
/// [`Mode::CbcNoPadding`].
pub const TACKY_CRYPTO_AES_CBC_NOPAD: c_int = 2;
/// [`Mode::Ctr`].
pub const TACKY_CRYPTO_AES_CTR: c_int = 3;

/// A streaming digest or HMAC, opaque to C (`tacky_crypto_digest_t`,
/// `tacky_crypto_hmac_t`). A context whose update was refused or panicked
/// holds that code instead of the state, so the failure surfaces at finish
/// rather than as a wrong digest.
#[derive(Debug)]
pub struct Stream<T>(Result<T, c_int>);

pub(crate) fn code(error: Error) -> c_int {
    match error {
        Error::Random => TACKY_CRYPTO_E_RANDOM,
        Error::Length => TACKY_CRYPTO_E_LENGTH,
        Error::Invalid => TACKY_CRYPTO_E_INVALID,
    }
}

fn hash_of(hash: c_int) -> Result<Hash, c_int> {
    match hash {
        TACKY_CRYPTO_SHA1 => Ok(Hash::Sha1),
        TACKY_CRYPTO_SHA256 => Ok(Hash::Sha256),
        TACKY_CRYPTO_SHA512 => Ok(Hash::Sha512),
        TACKY_CRYPTO_SHA3_256 => Ok(Hash::Sha3_256),
        TACKY_CRYPTO_SHA3_512 => Ok(Hash::Sha3_512),
        TACKY_CRYPTO_BLAKE2B_256 => Ok(Hash::Blake2b256),
        TACKY_CRYPTO_BLAKE2B_512 => Ok(Hash::Blake2b512),
        _ => Err(TACKY_CRYPTO_E_ARG),
    }
}

fn mode_of(mode: c_int) -> Result<Mode, c_int> {
    match mode {
        TACKY_CRYPTO_AES_CBC_PKCS7 => Ok(Mode::CbcPkcs7),
        TACKY_CRYPTO_AES_CBC_NOPAD => Ok(Mode::CbcNoPadding),
        TACKY_CRYPTO_AES_CTR => Ok(Mode::Ctr),
        _ => Err(TACKY_CRYPTO_E_ARG),
    }
}

/// `f`'s answer, or `on_panic` when it panics. Unwind safety is asserted
/// because nothing a panic interrupts is seen again: the closures own their
/// state, and a streaming context is replaced whole (see [`feed`]).
pub(crate) fn guarded<T>(on_panic: T, f: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(on_panic)
}

/// The status of a function body, as the header's codes.
pub(crate) fn run(f: impl FnOnce() -> Result<(), c_int>) -> c_int {
    guarded(TACKY_CRYPTO_E_INTERNAL, || f().map_or_else(|code| code, |()| 0))
}

/// `len` bytes at `ptr`; a null pointer is the empty slice when `len` is 0.
///
/// # Safety
/// A non-null `ptr` must be readable for `len` bytes for the call.
pub(crate) unsafe fn bytes<'a>(ptr: *const u8, len: usize) -> Result<&'a [u8], c_int> {
    match (ptr.is_null(), len) {
        (_, 0) => Ok(&[]),
        (true, _) => Err(TACKY_CRYPTO_E_NULL),
        // SAFETY: non-null and readable for `len` bytes by this function's contract.
        (false, _) => Ok(unsafe { slice::from_raw_parts(ptr, len) }),
    }
}

/// [`bytes`] for a buffer the call writes.
///
/// # Safety
/// A non-null `ptr` must be writable for `len` bytes and not otherwise
/// borrowed for the call.
pub(crate) unsafe fn bytes_mut<'a>(ptr: *mut u8, len: usize) -> Result<&'a mut [u8], c_int> {
    match (ptr.is_null(), len) {
        (_, 0) => Ok(&mut []),
        (true, _) => Err(TACKY_CRYPTO_E_NULL),
        // SAFETY: non-null and writable for `len` bytes by this function's contract.
        (false, _) => Ok(unsafe { slice::from_raw_parts_mut(ptr, len) }),
    }
}

/// The `N` bytes of a fixed-size argument (an IV, a nonce, a key).
///
/// # Safety
/// A non-null `ptr` must be readable for `N` bytes for the call.
pub(crate) unsafe fn array<'a, const N: usize>(ptr: *const u8) -> Result<&'a [u8; N], c_int> {
    // SAFETY: by this function's contract; `[u8; N]` has the alignment of `u8`.
    unsafe { ptr.cast::<[u8; N]>().as_ref() }.ok_or(TACKY_CRYPTO_E_NULL)
}

/// A result whose length the caller fixed (a digest or tag into `out_len`
/// bytes): copied when the lengths agree, [`TACKY_CRYPTO_E_LENGTH`] with
/// nothing written when they do not.
///
/// # Safety
/// As [`bytes_mut`] for `out` and `out_len`.
pub(crate) unsafe fn exact(result: Vec<u8>, out: *mut u8, out_len: usize) -> Result<(), c_int> {
    let result = Zeroizing::new(result);
    if result.len() != out_len {
        return Err(TACKY_CRYPTO_E_LENGTH);
    }
    // SAFETY: passed on from this function's contract.
    unsafe { bytes_mut(out, out_len) }?.copy_from_slice(&result);
    Ok(())
}

/// A result of a length only the primitive knows (a cipher's output): its
/// length goes to `*out_len`, and its bytes to `out` when `out_cap` holds
/// them, else [`TACKY_CRYPTO_E_LENGTH`] with nothing written. The result is
/// made in a `Vec` and the input's slice is dead before `out` becomes one,
/// which is why `out` may overlap the input without two live references to
/// the same bytes; the `Vec` is wiped when dropped.
///
/// # Safety
/// As [`bytes_mut`] for `out` and `out_cap`; a non-null `out_len` must be
/// writable.
pub(crate) unsafe fn deliver(result: Result<Vec<u8>, Error>, out: *mut u8, out_cap: usize, out_len: *mut usize) -> Result<(), c_int> {
    // SAFETY: a writable size_t when not null, by this function's contract.
    let out_len = unsafe { out_len.as_mut() }.ok_or(TACKY_CRYPTO_E_NULL)?;
    let result = Zeroizing::new(result.map_err(code)?);
    *out_len = result.len();
    if result.len() > out_cap {
        return Err(TACKY_CRYPTO_E_LENGTH);
    }
    // SAFETY: `out` holds `out_cap` bytes, and `out_cap` is at least the length.
    unsafe { bytes_mut(out, result.len()) }?.copy_from_slice(&result);
    Ok(())
}

/// Feed `len` bytes at `data` to the context at `ctx`, or record why not.
///
/// # Safety
/// `ctx` is null or a live context from the matching `_new`; `data` as
/// [`bytes`].
unsafe fn feed<T>(ctx: *mut Stream<T>, data: *const u8, len: usize, update: fn(&mut T, &[u8])) {
    // SAFETY: a live, unshared context by this function's contract.
    let Some(ctx) = (unsafe { ctx.as_mut() }) else { return };
    // The state is taken out for the call, so a panic leaves the code in
    // its place rather than a half-updated digest.
    let state = mem::replace(&mut ctx.0, Err(TACKY_CRYPTO_E_INTERNAL));
    ctx.0 = guarded(Err(TACKY_CRYPTO_E_INTERNAL), || {
        let mut state = state?;
        // SAFETY: passed on from this function's contract.
        update(&mut state, unsafe { bytes(data, len) }?);
        Ok(state)
    });
}

/// Finish and free the context at `ctx`, its result into `out`.
///
/// # Safety
/// `ctx` is null or a live context from the matching `_new`, never used
/// again; `out` as [`exact`].
unsafe fn finish<T>(ctx: *mut Stream<T>, out: *mut u8, out_len: usize, done: fn(T) -> Vec<u8>) -> c_int {
    if ctx.is_null() {
        return TACKY_CRYPTO_E_NULL;
    }
    // SAFETY: from Box::into_raw in `_new`, and given up by the caller here.
    let ctx = unsafe { Box::from_raw(ctx) };
    // SAFETY: passed on from this function's contract.
    run(|| unsafe { exact(done(ctx.0?), out, out_len) })
}

/// Fill `buf` with random bytes.
///
/// # Safety
/// As the header states for `tacky_crypto_random`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_random(buf: *mut u8, len: usize) -> c_int {
    // SAFETY: the header asks for `len` writable bytes at `buf`.
    run(|| random::fill(unsafe { bytes_mut(buf, len) }?).map_err(code))
}

/// The crate and its version, for a consumer that reports what it runs on
/// (SQLCipher's `PRAGMA cipher_provider_version`).
#[unsafe(no_mangle)]
pub extern "C" fn tacky_crypto_version() -> *const c_char {
    concat!("tacky-crypto ", env!("CARGO_PKG_VERSION"), "\0").as_ptr().cast()
}

/// The digest length of a hash number, 0 for an unknown one.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_crypto_hash_len(hash: c_int) -> usize {
    guarded(0, || hash_of(hash).map_or(0, Hash::output_len))
}

/// A digest in one call.
///
/// # Safety
/// As the header states for `tacky_crypto_digest`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_digest(hash: c_int, data: *const u8, len: usize, out: *mut u8, out_len: usize) -> c_int {
    run(|| {
        let hash = hash_of(hash)?;
        // SAFETY: the header asks for `len` readable bytes at `data` and `out_len` writable ones at `out`.
        unsafe { exact(hash::digest(hash, bytes(data, len)?), out, out_len) }
    })
}

/// An HMAC in one call.
///
/// # Safety
/// As the header states for `tacky_crypto_hmac`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_hmac(hash: c_int, key: *const u8, key_len: usize, data: *const u8, len: usize, out: *mut u8, out_len: usize) -> c_int {
    run(|| {
        let hash = hash_of(hash)?;
        // SAFETY: the header asks for `key_len` and `len` readable bytes at `key` and `data`, `out_len` writable ones at `out`.
        unsafe { exact(hash::hmac(hash, bytes(key, key_len)?, bytes(data, len)?), out, out_len) }
    })
}

/// Start a streaming digest; null for an unknown hash.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_crypto_digest_new(hash: c_int) -> *mut Stream<hash::Digest> {
    guarded(ptr::null_mut(), || {
        hash_of(hash).map_or(ptr::null_mut(), |hash| Box::into_raw(Box::new(Stream(Ok(hash::Digest::new(hash))))))
    })
}

/// Feed a streaming digest.
///
/// # Safety
/// As the header states for `tacky_crypto_digest_update`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_digest_update(ctx: *mut Stream<hash::Digest>, data: *const u8, len: usize) {
    // SAFETY: the header asks for a live context and `len` readable bytes at `data`.
    unsafe { feed(ctx, data, len, hash::Digest::update) }
}

/// Finish and free a streaming digest.
///
/// # Safety
/// As the header states for `tacky_crypto_digest_finish`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_digest_finish(ctx: *mut Stream<hash::Digest>, out: *mut u8, out_len: usize) -> c_int {
    // SAFETY: the header asks for a live context, given up here, and `out_len` writable bytes at `out`.
    unsafe { finish(ctx, out, out_len, hash::Digest::finish) }
}

/// Free an abandoned streaming digest.
///
/// # Safety
/// As the header states for `tacky_crypto_digest_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_digest_free(ctx: *mut Stream<hash::Digest>) {
    if !ctx.is_null() {
        // SAFETY: from Box::into_raw in `_new`, and given up by the caller here.
        drop(unsafe { Box::from_raw(ctx) });
    }
}

/// Start a streaming HMAC; null for an unknown hash or a null key.
///
/// # Safety
/// As the header states for `tacky_crypto_hmac_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_hmac_new(hash: c_int, key: *const u8, key_len: usize) -> *mut Stream<hash::Hmac> {
    guarded(ptr::null_mut(), || {
        // SAFETY: the header asks for `key_len` readable bytes at `key`.
        match (hash_of(hash), unsafe { bytes(key, key_len) }) {
            (Ok(hash), Ok(key)) => Box::into_raw(Box::new(Stream(Ok(hash::Hmac::new(hash, key))))),
            _ => ptr::null_mut(),
        }
    })
}

/// Feed a streaming HMAC.
///
/// # Safety
/// As the header states for `tacky_crypto_hmac_update`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_hmac_update(ctx: *mut Stream<hash::Hmac>, data: *const u8, len: usize) {
    // SAFETY: the header asks for a live context and `len` readable bytes at `data`.
    unsafe { feed(ctx, data, len, hash::Hmac::update) }
}

/// Finish and free a streaming HMAC.
///
/// # Safety
/// As the header states for `tacky_crypto_hmac_finish`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_hmac_finish(ctx: *mut Stream<hash::Hmac>, out: *mut u8, out_len: usize) -> c_int {
    // SAFETY: the header asks for a live context, given up here, and `out_len` writable bytes at `out`.
    unsafe { finish(ctx, out, out_len, hash::Hmac::finish) }
}

/// Free an abandoned streaming HMAC.
///
/// # Safety
/// As the header states for `tacky_crypto_hmac_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_hmac_free(ctx: *mut Stream<hash::Hmac>) {
    if !ctx.is_null() {
        // SAFETY: from Box::into_raw in `_new`, and given up by the caller here.
        drop(unsafe { Box::from_raw(ctx) });
    }
}

/// HKDF-SHA256 into `out`.
///
/// # Safety
/// As the header states for `tacky_crypto_hkdf_sha256`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_hkdf_sha256(salt: *const u8, salt_len: usize, ikm: *const u8, ikm_len: usize, info: *const u8, info_len: usize, out: *mut u8, out_len: usize) -> c_int {
    run(|| {
        // SAFETY: the header asks for `salt_len`, `ikm_len` and `info_len` readable bytes at the inputs, `out_len` writable ones at `out`.
        let (salt, ikm, info, out) = unsafe { (bytes(salt, salt_len)?, bytes(ikm, ikm_len)?, bytes(info, info_len)?, bytes_mut(out, out_len)?) };
        hash::hkdf_sha256(salt, ikm, info, out).map_err(code)
    })
}

/// PBKDF2-HMAC into `out`.
///
/// # Safety
/// As the header states for `tacky_crypto_pbkdf2`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_pbkdf2(hash: c_int, password: *const u8, password_len: usize, salt: *const u8, salt_len: usize, rounds: u32, out: *mut u8, out_len: usize) -> c_int {
    run(|| {
        let hash = hash_of(hash)?;
        // SAFETY: the header asks for `password_len` and `salt_len` readable bytes at the inputs, `out_len` writable ones at `out`.
        let (password, salt, out) = unsafe { (bytes(password, password_len)?, bytes(salt, salt_len)?, bytes_mut(out, out_len)?) };
        hash::pbkdf2(hash, password, salt, rounds, out).map_err(code)
    })
}

/// The shape [`aes::encrypt`] and [`aes::decrypt`] share.
type Crypt = fn(Mode, &[u8], &[u8; 16], &[u8]) -> Result<Vec<u8>, Error>;

/// One AES call in `mode` through `crypt`, delivered by [`deliver`].
///
/// # Safety
/// As the header states for `tacky_crypto_aes_encrypt`.
unsafe fn block_cipher(crypt: Crypt, mode: c_int, key: *const u8, key_len: usize, iv: *const u8, data: *const u8, len: usize, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    run(|| {
        let mode = mode_of(mode)?;
        // SAFETY: the header asks for `key_len` readable bytes at `key`, 16 at `iv` and `len` at `data`, `out_cap` writable ones at `out` and a writable `out_len`.
        unsafe { deliver(crypt(mode, bytes(key, key_len)?, array(iv)?, bytes(data, len)?), out, out_cap, out_len) }
    })
}

/// AES encryption into a caller's buffer.
///
/// # Safety
/// As the header states for `tacky_crypto_aes_encrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_aes_encrypt(mode: c_int, key: *const u8, key_len: usize, iv: *const u8, data: *const u8, len: usize, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header states the same contract for both directions.
    unsafe { block_cipher(aes::encrypt, mode, key, key_len, iv, data, len, out, out_cap, out_len) }
}

/// AES decryption into a caller's buffer.
///
/// # Safety
/// As the header states for `tacky_crypto_aes_decrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_aes_decrypt(mode: c_int, key: *const u8, key_len: usize, iv: *const u8, data: *const u8, len: usize, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header states the same contract for both directions.
    unsafe { block_cipher(aes::decrypt, mode, key, key_len, iv, data, len, out, out_cap, out_len) }
}

/// The shape [`aes::gcm_seal`] and [`aes::gcm_open`] share.
type Gcm = fn(&[u8], &[u8], &[u8], &[u8]) -> Result<Vec<u8>, Error>;

/// One AES-GCM call through `gcm`, delivered by [`deliver`].
///
/// # Safety
/// As the header states for `tacky_crypto_aes_gcm_seal`.
unsafe fn aead(cipher: Gcm, key: *const u8, key_len: usize, nonce: *const u8, nonce_len: usize, aad: *const u8, aad_len: usize, data: *const u8, len: usize, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header asks for `key_len` readable bytes at `key`, `nonce_len` at `nonce`, `aad_len` at `aad` and `len` at `data`, `out_cap` writable ones at `out` and a writable `out_len`.
    run(|| unsafe { deliver(cipher(bytes(key, key_len)?, bytes(nonce, nonce_len)?, bytes(aad, aad_len)?, bytes(data, len)?), out, out_cap, out_len) })
}

/// AES-GCM sealing into a caller's buffer.
///
/// # Safety
/// As the header states for `tacky_crypto_aes_gcm_seal`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_aes_gcm_seal(key: *const u8, key_len: usize, nonce: *const u8, nonce_len: usize, aad: *const u8, aad_len: usize, data: *const u8, len: usize, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header states the same contract for both directions.
    unsafe { aead(aes::gcm_seal, key, key_len, nonce, nonce_len, aad, aad_len, data, len, out, out_cap, out_len) }
}

/// AES-GCM opening into a caller's buffer.
///
/// # Safety
/// As the header states for `tacky_crypto_aes_gcm_open`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_aes_gcm_open(key: *const u8, key_len: usize, nonce: *const u8, nonce_len: usize, aad: *const u8, aad_len: usize, data: *const u8, len: usize, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header states the same contract for both directions.
    unsafe { aead(aes::gcm_open, key, key_len, nonce, nonce_len, aad, aad_len, data, len, out, out_cap, out_len) }
}

/// A streaming AES-GCM (`tacky_crypto_gcm_stream_t`).
pub type TackyGcmStream = aes::GcmStream;

/// A streaming AES-GCM, sealing when `seal` is non-zero; NULL for a key or
/// nonce of a length it does not take, or a NULL one.
///
/// # Safety
/// As the header states for `tacky_crypto_gcm_stream_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_gcm_stream_new(key: *const u8, key_len: usize, nonce: *const u8, nonce_len: usize, seal: c_int) -> *mut TackyGcmStream {
    guarded(ptr::null_mut(), || {
        // SAFETY: the header asks for `key_len` readable bytes at `key` and `nonce_len` at `nonce`.
        match unsafe { (bytes(key, key_len), bytes(nonce, nonce_len)) } {
            (Ok(key), Ok(nonce)) => aes::GcmStream::new(key, nonce, seal != 0).map_or(ptr::null_mut(), |s| Box::into_raw(Box::new(s))),
            _ => ptr::null_mut(),
        }
    })
}

/// The next piece through the stream, in place.
///
/// # Safety
/// As the header states for `tacky_crypto_gcm_stream_update`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_gcm_stream_update(s: *mut TackyGcmStream, data: *mut u8, len: usize) -> c_int {
    run(|| {
        // SAFETY: a live stream from `_new`, used by one thread, by the header.
        let s = unsafe { s.as_mut() }.ok_or(TACKY_CRYPTO_E_NULL)?;
        // SAFETY: the header asks for `len` readable and writable bytes at `data`.
        s.update(unsafe { bytes_mut(data, len) }?);
        Ok(())
    })
}

/// The tag over everything the stream ciphered, into `out` (16 bytes); the
/// stream is freed whatever this returns.
///
/// # Safety
/// As the header states for `tacky_crypto_gcm_stream_tag`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_gcm_stream_tag(s: *mut TackyGcmStream, out: *mut u8) -> c_int {
    if s.is_null() {
        return TACKY_CRYPTO_E_NULL;
    }
    // SAFETY: from Box::into_raw in `_new`, and given up by the caller here.
    let s = unsafe { Box::from_raw(s) };
    run(|| {
        // SAFETY: the header asks for 16 writable bytes at `out`.
        let out = unsafe { bytes_mut(out, 16) }?;
        out.copy_from_slice(&s.tag());
        Ok(())
    })
}

/// Free a stream that will not be finished.
///
/// # Safety
/// As the header states for `tacky_crypto_gcm_stream_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_gcm_stream_free(s: *mut TackyGcmStream) {
    if !s.is_null() {
        // SAFETY: from Box::into_raw in `_new`, and given up by the caller here.
        drop(unsafe { Box::from_raw(s) });
    }
}

/// The X25519 public key of a secret, or `E_NULL` with nothing written.
/// It returned nothing until 2026-10-07 (review of tacky-crypto and
/// tacky-keyring, nit 1), so a caller could not tell a NULL from a key.
///
/// # Safety
/// As the header states for `tacky_crypto_x25519_public`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_x25519_public(secret: *const u8, out: *mut u8) -> c_int {
    run(|| {
        // SAFETY: the header asks for 32 readable bytes at `secret`.
        let public = curve::x25519_public(unsafe { array(secret) }?);
        // SAFETY: the header asks for 32 writable bytes at `out`.
        unsafe { bytes_mut(out, 32) }?.copy_from_slice(&public);
        Ok(())
    })
}

/// X25519 key agreement.
///
/// # Safety
/// As the header states for `tacky_crypto_x25519`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_x25519(secret: *const u8, their_public: *const u8, out: *mut u8) -> c_int {
    run(|| {
        // SAFETY: the header asks for 32 readable bytes at `secret` and at `their_public`.
        let (secret, their_public) = unsafe { (array(secret)?, array(their_public)?) };
        let shared = Zeroizing::new(curve::x25519(secret, their_public).map_err(code)?);
        // SAFETY: the header asks for 32 writable bytes at `out`.
        unsafe { bytes_mut(out, 32) }?.copy_from_slice(&*shared);
        Ok(())
    })
}

/// The X25519 form of an Ed25519 public key.
///
/// # Safety
/// As the header states for `tacky_crypto_ed25519_to_x25519`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_ed25519_to_x25519(ed_public: *const u8, out: *mut u8) -> c_int {
    run(|| {
        // SAFETY: the header asks for 32 readable bytes at `ed_public`.
        let public = curve::ed25519_to_x25519(unsafe { array(ed_public) }?).map_err(code)?;
        // SAFETY: the header asks for 32 writable bytes at `out`.
        unsafe { bytes_mut(out, 32) }?.copy_from_slice(&public);
        Ok(())
    })
}

/// 1 when the two byte strings are equal, else 0, in time that depends on
/// their lengths alone.
///
/// # Safety
/// As the header states for `tacky_crypto_ct_eq`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_ct_eq(a: *const u8, a_len: usize, b: *const u8, b_len: usize) -> c_int {
    // SAFETY: the header asks for `a_len` and `b_len` readable bytes at `a` and `b`.
    match unsafe { (bytes(a, a_len), bytes(b, b_len)) } {
        (Ok(a), Ok(b)) => crate::ct_eq(a, b).into(),
        // A null is never equal: a caller testing for non-zero must not
        // read an error code as a match.
        _ => 0,
    }
}

/// Zero `len` bytes at `buf` in a way the compiler keeps.
///
/// # Safety
/// As the header states for `tacky_crypto_memzero`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_crypto_memzero(buf: *mut u8, len: usize) {
    // SAFETY: the header asks for `len` writable bytes at `buf`.
    if let Ok(buf) = unsafe { bytes_mut(buf, len) } {
        buf.zeroize();
    }
}

// ---- MTProto 2.0's end-to-end encryption (src/mtproto.rs) -----------------

/// The length of p, of every D-H value and of the shared key.
pub const TACKY_MTPROTO_KEY_LEN: usize = mtproto::KEY_LEN;
/// What `tacky_mtproto_seal` wants beyond the TL object's length in `out_cap`.
pub const TACKY_MTPROTO_SEAL_OVERHEAD: usize = mtproto::SEAL_OVERHEAD;

/// The streaming AES-256-IGE cipher (`tacky_mtproto_ige_t`).
pub type TackyMtprotoIge = Ige;

/// x as the header has it: 0 or 8, else `E_ARG`.
fn side_of(x: i32) -> Result<usize, c_int> {
    match x {
        0 | 8 => Ok(x as usize),
        _ => Err(TACKY_CRYPTO_E_ARG),
    }
}

/// The D-H checks of p, g and, when `peer` is not NULL, a peer's value.
///
/// # Safety
/// As the header states for `tacky_mtproto_dh_check`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_mtproto_dh_check(p: *const u8, g: i32, peer: *const u8, peer_len: usize) -> c_int {
    run(|| {
        // SAFETY: the header asks for 256 readable bytes at `p` and, when `peer` is not NULL, `peer_len` at `peer`.
        let (p, peer) = unsafe { (array(p)?, if peer.is_null() { None } else { Some(bytes(peer, peer_len)?) }) };
        mtproto::dh_check(p, g, peer).map_err(code)
    })
}

/// A fresh private exponent and g^a.
///
/// # Safety
/// As the header states for `tacky_mtproto_dh_keypair`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_mtproto_dh_keypair(p: *const u8, g: i32, server_random: *const u8, a_out: *mut u8, g_a_out: *mut u8) -> c_int {
    run(|| {
        if a_out.is_null() || g_a_out.is_null() {
            return Err(TACKY_CRYPTO_E_NULL);
        }
        // The outputs become slices only after the inputs' last use and one
        // at a time, so either may be an input buffer itself (the header's
        // promise) or the other output.
        // SAFETY: the header asks for 256 readable bytes at `p` and `server_random`.
        let (a, g_a) = mtproto::dh_keypair(unsafe { array(p)? }, g, unsafe { array(server_random)? }).map_err(code)?;
        // SAFETY: the header asks for 256 writable bytes at each output; no other reference to them is live.
        unsafe { bytes_mut(a_out, TACKY_MTPROTO_KEY_LEN) }?.copy_from_slice(a.as_ref());
        // SAFETY: as above, `a_out`'s slice is gone.
        unsafe { bytes_mut(g_a_out, TACKY_MTPROTO_KEY_LEN) }?.copy_from_slice(&g_a);
        Ok(())
    })
}

/// The shared key.
///
/// # Safety
/// As the header states for `tacky_mtproto_dh_agree`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_mtproto_dh_agree(p: *const u8, a: *const u8, peer: *const u8, peer_len: usize, key_out: *mut u8) -> c_int {
    run(|| {
        if key_out.is_null() {
            return Err(TACKY_CRYPTO_E_NULL);
        }
        // SAFETY: the header asks for 256 readable bytes at `p` and `a`, `peer_len` at `peer`.
        let key = unsafe { mtproto::dh_agree(array(p)?, array(a)?, bytes(peer, peer_len)?) }.map_err(code)?;
        // `key_out` becomes a slice after the inputs' last use, so it may be one of them.
        // SAFETY: the header asks for 256 writable bytes at `key_out`.
        unsafe { bytes_mut(key_out, TACKY_MTPROTO_KEY_LEN) }?.copy_from_slice(key.as_ref());
        Ok(())
    })
}

/// The key's fingerprint, 0 for a NULL key.
///
/// # Safety
/// As the header states for `tacky_mtproto_key_fingerprint`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_mtproto_key_fingerprint(key: *const u8) -> i64 {
    // SAFETY: the header asks for 256 readable bytes at `key`.
    guarded(0, || unsafe { array(key) }.map_or(0, mtproto::key_fingerprint))
}

/// Seal a TL object. `out_cap` must hold the worst case up front (the
/// padding is random), so the call never has to run twice for a size.
///
/// # Safety
/// As the header states for `tacky_mtproto_seal`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_mtproto_seal(key: *const u8, x: i32, tl: *const u8, tl_len: usize, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    run(|| {
        let x = side_of(x)?;
        // SAFETY: a writable size_t when not null, by the header.
        let len = unsafe { out_len.as_mut() }.ok_or(TACKY_CRYPTO_E_NULL)?;
        let need = tl_len.checked_add(TACKY_MTPROTO_SEAL_OVERHEAD).ok_or(TACKY_CRYPTO_E_LENGTH)?;
        if out_cap < need {
            *len = need;
            return Err(TACKY_CRYPTO_E_LENGTH);
        }
        // SAFETY: the header asks for 256 readable bytes at `key`, `tl_len` at `tl`, `out_cap` writable ones at `out`.
        unsafe { deliver(mtproto::seal(array(key)?, x, bytes(tl, tl_len)?), out, out_cap, out_len) }
    })
}

/// Open a message.
///
/// # Safety
/// As the header states for `tacky_mtproto_open`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_mtproto_open(
    key: *const u8, x: i32, msg_key: *const u8, ct: *const u8, ct_len: usize, out: *mut u8, out_cap: usize, out_len: *mut usize,
) -> c_int {
    run(|| {
        let x = side_of(x)?;
        // SAFETY: the header asks for 256 readable bytes at `key`, 16 at `msg_key`, `ct_len` at `ct`, `out_cap` writable ones at `out`.
        unsafe { deliver(mtproto::open(array(key)?, x, array(msg_key)?, bytes(ct, ct_len)?), out, out_cap, out_len) }
    })
}

/// A streaming AES-256-IGE cipher; NULL for a NULL key or IV.
///
/// # Safety
/// As the header states for `tacky_mtproto_ige_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_mtproto_ige_new(key: *const u8, iv: *const u8, encrypt: c_int) -> *mut TackyMtprotoIge {
    guarded(ptr::null_mut(), || {
        // SAFETY: the header asks for 32 readable bytes at `key` and at `iv`.
        match unsafe { (array(key), array(iv)) } {
            (Ok(key), Ok(iv)) => Box::into_raw(Box::new(Ige::new(key, iv, encrypt != 0))),
            _ => ptr::null_mut(),
        }
    })
}

/// The next whole blocks through the cipher.
///
/// # Safety
/// As the header states for `tacky_mtproto_ige_update`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_mtproto_ige_update(c: *mut TackyMtprotoIge, data: *const u8, len: usize, out: *mut u8) -> c_int {
    run(|| {
        // SAFETY: a live cipher from `tacky_mtproto_ige_new`, used by one thread, by the header.
        let c = unsafe { c.as_mut() }.ok_or(TACKY_CRYPTO_E_NULL)?;
        if len % 16 != 0 {
            return Err(TACKY_CRYPTO_E_LENGTH);
        }
        // The input is copied out before `out` becomes a slice, so the two may overlap.
        // SAFETY: the header asks for `len` readable bytes at `data`.
        let mut buf = Zeroizing::new(unsafe { bytes(data, len) }?.to_vec());
        // SAFETY: the header asks for `len` writable bytes at `out`; checked before the chain moves.
        let out = unsafe { bytes_mut(out, len) }?;
        c.update(&mut buf).map_err(code)?;
        out.copy_from_slice(&buf);
        Ok(())
    })
}

/// Free a cipher, wiping it.
///
/// # Safety
/// As the header states for `tacky_mtproto_ige_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_mtproto_ige_free(c: *mut TackyMtprotoIge) {
    if !c.is_null() {
        // SAFETY: from Box::into_raw in `_new`, and given up by the caller here.
        drop(unsafe { Box::from_raw(c) });
    }
}

/// A file key's fingerprint, 0 for a NULL key or IV.
///
/// # Safety
/// As the header states for `tacky_mtproto_file_fingerprint`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_mtproto_file_fingerprint(key: *const u8, iv: *const u8) -> i32 {
    guarded(0, || {
        // SAFETY: the header asks for 32 readable bytes at `key` and at `iv`.
        match unsafe { (array(key), array(iv)) } {
            (Ok(key), Ok(iv)) => mtproto::file_fingerprint(key, iv),
            _ => 0,
        }
    })
}

// What tests/ffi.rs cannot reach through the ABI: the primitives do not
// panic, and the operating system's generator does not fail on demand.
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_panic_is_reported_not_unwound() {
        assert_eq!(run(|| panic!("below the boundary")), TACKY_CRYPTO_E_INTERNAL);
        // A streaming context whose update panicked holds the same code.
        let mut ctx = Stream::<Vec<u8>>(Ok(Vec::new()));
        unsafe { feed(&mut ctx, [1u8].as_ptr(), 1, |_, _| panic!("in an update")) };
        assert_eq!(ctx.0, Err(TACKY_CRYPTO_E_INTERNAL));
    }

    #[test]
    fn errors_map_to_their_codes() {
        let codes = [Error::Random, Error::Length, Error::Invalid].map(code);
        assert_eq!(codes, [TACKY_CRYPTO_E_RANDOM, TACKY_CRYPTO_E_LENGTH, TACKY_CRYPTO_E_INVALID]);
    }
}
