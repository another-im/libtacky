//! MTProto 2.0's C ABI, declared in include/tacky_mtproto.h; the header
//! is where each function's contract is written down, and the comments here
//! say only how the Rust keeps it.
//!
//! Every pointer is checked before it becomes a slice, every result lands in
//! a caller's buffer, and no panic crosses the boundary: the one wrapper
//! every function goes through catches it and answers
//! [`TACKY_MTPROTO_E_INTERNAL`]. The status codes have the values
//! tacky-crypto's `TACKY_CRYPTO_E_*` have, the same failure each.
#![allow(unsafe_code)]
// The signatures are C's, argument for argument.
#![allow(clippy::too_many_arguments)]

use std::ffi::c_int;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::{ptr, slice};

use zeroize::Zeroizing;

use crate::{Error, Ige};

/// The operating system gave no random bytes.
pub const TACKY_MTPROTO_E_RANDOM: c_int = -1;
/// A length the call does not take, or an output buffer too small for the
/// result.
pub const TACKY_MTPROTO_E_LENGTH: c_int = -2;
/// A group, a peer's value or a message that did not verify.
pub const TACKY_MTPROTO_E_INVALID: c_int = -3;
/// A null pointer where bytes were expected.
pub const TACKY_MTPROTO_E_NULL: c_int = -4;
/// An x other than 0 or 8.
pub const TACKY_MTPROTO_E_ARG: c_int = -5;
/// A panic below the boundary, caught there.
pub const TACKY_MTPROTO_E_INTERNAL: c_int = -6;

pub(crate) fn code(error: Error) -> c_int {
    match error {
        Error::Random => TACKY_MTPROTO_E_RANDOM,
        Error::Length => TACKY_MTPROTO_E_LENGTH,
        Error::Invalid => TACKY_MTPROTO_E_INVALID,
    }
}

/// `f`'s answer, or `on_panic` when it panics. Unwind safety is asserted
/// because nothing a panic interrupts is seen again: the closures own their
/// state.
pub(crate) fn guarded<T>(on_panic: T, f: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(on_panic)
}

/// The status of a function body, as the header's codes.
pub(crate) fn run(f: impl FnOnce() -> Result<(), c_int>) -> c_int {
    guarded(TACKY_MTPROTO_E_INTERNAL, || f().map_or_else(|code| code, |()| 0))
}

/// `len` bytes at `ptr`; a null pointer is the empty slice when `len` is 0.
///
/// # Safety
/// A non-null `ptr` must be readable for `len` bytes for the call.
pub(crate) unsafe fn bytes<'a>(ptr: *const u8, len: usize) -> Result<&'a [u8], c_int> {
    match (ptr.is_null(), len) {
        (_, 0) => Ok(&[]),
        (true, _) => Err(TACKY_MTPROTO_E_NULL),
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
        (true, _) => Err(TACKY_MTPROTO_E_NULL),
        // SAFETY: non-null and writable for `len` bytes by this function's contract.
        (false, _) => Ok(unsafe { slice::from_raw_parts_mut(ptr, len) }),
    }
}

/// The `N` bytes of a fixed-size argument (a key, an IV).
///
/// # Safety
/// A non-null `ptr` must be readable for `N` bytes for the call.
pub(crate) unsafe fn array<'a, const N: usize>(ptr: *const u8) -> Result<&'a [u8; N], c_int> {
    // SAFETY: by this function's contract; `[u8; N]` has the alignment of `u8`.
    unsafe { ptr.cast::<[u8; N]>().as_ref() }.ok_or(TACKY_MTPROTO_E_NULL)
}

/// A result of a length only the call knows: its length goes to
/// `*out_len`, and its bytes to `out` when `out_cap` holds them, else
/// [`TACKY_MTPROTO_E_LENGTH`] with nothing written. The result is made in a
/// `Vec` and the input's slice is dead before `out` becomes one, which is
/// why `out` may overlap the input without two live references to the same
/// bytes; the `Vec` is wiped when dropped.
///
/// # Safety
/// As [`bytes_mut`] for `out` and `out_cap`; a non-null `out_len` must be
/// writable.
pub(crate) unsafe fn deliver(result: Result<Vec<u8>, Error>, out: *mut u8, out_cap: usize, out_len: *mut usize) -> Result<(), c_int> {
    // SAFETY: a writable size_t when not null, by this function's contract.
    let out_len = unsafe { out_len.as_mut() }.ok_or(TACKY_MTPROTO_E_NULL)?;
    let result = Zeroizing::new(result.map_err(code)?);
    *out_len = result.len();
    if result.len() > out_cap {
        return Err(TACKY_MTPROTO_E_LENGTH);
    }
    // SAFETY: `out` holds `out_cap` bytes, and `out_cap` is at least the length.
    unsafe { bytes_mut(out, result.len()) }?.copy_from_slice(&result);
    Ok(())
}


/// The length of p, of every D-H value and of the shared key.
pub const TACKY_MTPROTO_KEY_LEN: usize = crate::KEY_LEN;
/// What `tacky_mtproto_seal` wants beyond the TL object's length in `out_cap`.
pub const TACKY_MTPROTO_SEAL_OVERHEAD: usize = crate::SEAL_OVERHEAD;

/// The streaming AES-256-IGE cipher (`tacky_mtproto_ige_t`).
pub type TackyMtprotoIge = Ige;

/// x as the header has it: 0 or 8, else `E_ARG`.
fn side_of(x: i32) -> Result<usize, c_int> {
    match x {
        0 | 8 => Ok(x as usize),
        _ => Err(TACKY_MTPROTO_E_ARG),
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
        crate::dh_check(p, g, peer).map_err(code)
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
            return Err(TACKY_MTPROTO_E_NULL);
        }
        // The outputs become slices only after the inputs' last use and one
        // at a time, so either may be an input buffer itself (the header's
        // promise) or the other output.
        // SAFETY: the header asks for 256 readable bytes at `p` and `server_random`.
        let (a, g_a) = crate::dh_keypair(unsafe { array(p)? }, g, unsafe { array(server_random)? }).map_err(code)?;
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
            return Err(TACKY_MTPROTO_E_NULL);
        }
        // SAFETY: the header asks for 256 readable bytes at `p` and `a`, `peer_len` at `peer`.
        let key = unsafe { crate::dh_agree(array(p)?, array(a)?, bytes(peer, peer_len)?) }.map_err(code)?;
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
    guarded(0, || unsafe { array(key) }.map_or(0, crate::key_fingerprint))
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
        let len = unsafe { out_len.as_mut() }.ok_or(TACKY_MTPROTO_E_NULL)?;
        let need = tl_len.checked_add(TACKY_MTPROTO_SEAL_OVERHEAD).ok_or(TACKY_MTPROTO_E_LENGTH)?;
        if out_cap < need {
            *len = need;
            return Err(TACKY_MTPROTO_E_LENGTH);
        }
        // SAFETY: the header asks for 256 readable bytes at `key`, `tl_len` at `tl`, `out_cap` writable ones at `out`.
        unsafe { deliver(crate::seal(array(key)?, x, bytes(tl, tl_len)?), out, out_cap, out_len) }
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
        unsafe { deliver(crate::open(array(key)?, x, array(msg_key)?, bytes(ct, ct_len)?), out, out_cap, out_len) }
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
        let c = unsafe { c.as_mut() }.ok_or(TACKY_MTPROTO_E_NULL)?;
        if len % 16 != 0 {
            return Err(TACKY_MTPROTO_E_LENGTH);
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
            (Ok(key), Ok(iv)) => crate::file_fingerprint(key, iv),
            _ => 0,
        }
    })
}

// What tests/ffi.rs cannot reach through the ABI: the protocol does not
// panic, and the operating system's generator does not fail on demand.
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_panic_is_reported_not_unwound() {
        assert_eq!(run(|| panic!("below the boundary")), TACKY_MTPROTO_E_INTERNAL);
    }

    #[test]
    fn errors_map_to_their_codes() {
        let codes = [Error::Random, Error::Length, Error::Invalid].map(code);
        assert_eq!(codes, [TACKY_MTPROTO_E_RANDOM, TACKY_MTPROTO_E_LENGTH, TACKY_MTPROTO_E_INVALID]);
    }
}
