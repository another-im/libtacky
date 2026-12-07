//! OTR's C ABI, declared in include/tacky_otr.h: four opaque objects
//! (`tacky_otr_dsa_t`, `tacky_otr_dh_t`, `tacky_otr_keys_t`,
//! `tacky_otr_smp_t`), each made by its `_new` (or `_generate`, `_import`)
//! and freed, wiped, by its `_free`. The header is where each function's
//! contract is written down; the conventions are the header's (a pointer
//! and a length per byte string, statuses 0 or a negative code, results
//! into the caller's buffers), and a call that changes an object's state (a
//! commitment, an SMP step) wants a buffer of the size the header names up
//! front, so it never runs twice for want of room.
//!
//! Every pointer is checked before it becomes a slice, and no panic crosses
//! the boundary: the one wrapper every function goes through catches it and
//! answers [`TACKY_OTR_E_INTERNAL`]. The status codes have the values
//! tacky-crypto's `TACKY_OTR_E_*` have, the same failure each.
#![allow(unsafe_code)]
#![allow(clippy::too_many_arguments)]

use std::ffi::c_int;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::slice;

use zeroize::Zeroizing;

use crate::Error;
use crate::ake::{self, AkeCipher, AkeMac, Dh};
use crate::dsa::{self, DsaKey};
use crate::keys::SessionKeys;
use crate::smp::Smp;

/// The operating system gave no random bytes.
pub const TACKY_OTR_E_RANDOM: c_int = -1;
/// A length the call does not take, or an output buffer too small for the
/// result.
pub const TACKY_OTR_E_LENGTH: c_int = -2;
/// A key, a proof, a signature, a commitment or a state the object refused.
pub const TACKY_OTR_E_INVALID: c_int = -3;
/// A null pointer where bytes or an object were expected.
pub const TACKY_OTR_E_NULL: c_int = -4;
/// A key number the header does not define.
pub const TACKY_OTR_E_ARG: c_int = -5;
/// A panic below the boundary, caught there.
pub const TACKY_OTR_E_INTERNAL: c_int = -6;

pub(crate) fn code(error: Error) -> c_int {
    match error {
        Error::Random => TACKY_OTR_E_RANDOM,
        Error::Length => TACKY_OTR_E_LENGTH,
        Error::Invalid => TACKY_OTR_E_INVALID,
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
    guarded(TACKY_OTR_E_INTERNAL, || f().map_or_else(|code| code, |()| 0))
}

/// `len` bytes at `ptr`; a null pointer is the empty slice when `len` is 0.
///
/// # Safety
/// A non-null `ptr` must be readable for `len` bytes for the call.
pub(crate) unsafe fn bytes<'a>(ptr: *const u8, len: usize) -> Result<&'a [u8], c_int> {
    match (ptr.is_null(), len) {
        (_, 0) => Ok(&[]),
        (true, _) => Err(TACKY_OTR_E_NULL),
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
        (true, _) => Err(TACKY_OTR_E_NULL),
        // SAFETY: non-null and writable for `len` bytes by this function's contract.
        (false, _) => Ok(unsafe { slice::from_raw_parts_mut(ptr, len) }),
    }
}

/// The `N` bytes of a fixed-size argument (a MAC, a fingerprint, r).
///
/// # Safety
/// A non-null `ptr` must be readable for `N` bytes for the call.
pub(crate) unsafe fn array<'a, const N: usize>(ptr: *const u8) -> Result<&'a [u8; N], c_int> {
    // SAFETY: by this function's contract; `[u8; N]` has the alignment of `u8`.
    unsafe { ptr.cast::<[u8; N]>().as_ref() }.ok_or(TACKY_OTR_E_NULL)
}

/// A result whose length the caller fixed (a fingerprint or MAC into
/// `out_len` bytes): copied when the lengths agree, [`TACKY_OTR_E_LENGTH`]
/// with nothing written when they do not.
///
/// # Safety
/// As [`bytes_mut`] for `out` and `out_len`.
pub(crate) unsafe fn exact(result: Vec<u8>, out: *mut u8, out_len: usize) -> Result<(), c_int> {
    let result = Zeroizing::new(result);
    if result.len() != out_len {
        return Err(TACKY_OTR_E_LENGTH);
    }
    // SAFETY: passed on from this function's contract.
    unsafe { bytes_mut(out, out_len) }?.copy_from_slice(&result);
    Ok(())
}

/// A result of a length only the call knows: its length goes to
/// `*out_len`, and its bytes to `out` when `out_cap` holds them, else
/// [`TACKY_OTR_E_LENGTH`] with nothing written. The result is made in a
/// `Vec` and the input's slice is dead before `out` becomes one, which is
/// why `out` may overlap the input without two live references to the same
/// bytes; the `Vec` is wiped when dropped.
///
/// # Safety
/// As [`bytes_mut`] for `out` and `out_cap`; a non-null `out_len` must be
/// writable.
pub(crate) unsafe fn deliver(result: Result<Vec<u8>, Error>, out: *mut u8, out_cap: usize, out_len: *mut usize) -> Result<(), c_int> {
    // SAFETY: a writable size_t when not null, by this function's contract.
    let out_len = unsafe { out_len.as_mut() }.ok_or(TACKY_OTR_E_NULL)?;
    let result = Zeroizing::new(result.map_err(code)?);
    *out_len = result.len();
    if result.len() > out_cap {
        return Err(TACKY_OTR_E_LENGTH);
    }
    // SAFETY: `out` holds `out_cap` bytes, and `out_cap` is at least the length.
    unsafe { bytes_mut(out, result.len()) }?.copy_from_slice(&result);
    Ok(())
}

/// The long-term DSA key (`tacky_otr_dsa_t`).
pub type TackyOtrDsa = DsaKey;
/// A D-H key pair with its AKE state (`tacky_otr_dh_t`).
pub type TackyOtrDh = Dh;
/// A pairing's keys (`tacky_otr_keys_t`).
pub type TackyOtrKeys = SessionKeys;
/// An SMP run (`tacky_otr_smp_t`).
pub type TackyOtrSmp = Smp;

/// The longest MPI of the group: four bytes of length and 192 of magnitude.
pub const TACKY_OTR_MPI_MAX: usize = 196;
/// The longest SMP payload: INT count and eleven such MPIs.
pub const TACKY_OTR_SMP_MAX: usize = 4 + 11 * TACKY_OTR_MPI_MAX;
/// The longest private key [`tacky_otr_dsa_export`] writes.
pub const TACKY_OTR_DSA_EXPORT_MAX: usize = 1 + 3 * (4 + 512) + 2 * (4 + 24);
/// The longest PUBKEY [`tacky_otr_dsa_public`] writes.
pub const TACKY_OTR_DSA_PUBLIC_MAX: usize = 2 + 3 * (4 + 512) + (4 + 24);

/// `TACKY_OTR_C` and `TACKY_OTR_C_PRIME`.
pub const TACKY_OTR_C: c_int = 1;
/// c'.
pub const TACKY_OTR_C_PRIME: c_int = 2;
/// `TACKY_OTR_M1` ... `TACKY_OTR_M2_PRIME`.
pub const TACKY_OTR_M1: c_int = 1;
/// m2.
pub const TACKY_OTR_M2: c_int = 2;
/// m1'.
pub const TACKY_OTR_M1_PRIME: c_int = 3;
/// m2'.
pub const TACKY_OTR_M2_PRIME: c_int = 4;

fn cipher_of(which: c_int) -> Result<AkeCipher, c_int> {
    match which {
        TACKY_OTR_C => Ok(AkeCipher::C),
        TACKY_OTR_C_PRIME => Ok(AkeCipher::CPrime),
        _ => Err(TACKY_OTR_E_ARG),
    }
}

fn mac_of(which: c_int) -> Result<AkeMac, c_int> {
    match which {
        TACKY_OTR_M1 => Ok(AkeMac::M1),
        TACKY_OTR_M2 => Ok(AkeMac::M2),
        TACKY_OTR_M1_PRIME => Ok(AkeMac::M1Prime),
        TACKY_OTR_M2_PRIME => Ok(AkeMac::M2Prime),
        _ => Err(TACKY_OTR_E_ARG),
    }
}

/// A new object behind `*out`.
///
/// # Safety
/// `out` is null or writable.
unsafe fn put<T>(out: *mut *mut T, value: Result<T, Error>) -> Result<(), c_int> {
    // SAFETY: by this function's contract.
    let out = unsafe { out.as_mut() }.ok_or(TACKY_OTR_E_NULL)?;
    *out = Box::into_raw(Box::new(value.map_err(code)?));
    Ok(())
}

/// The object at `p`, shared.
///
/// # Safety
/// `p` is null or a live object from its `_new`, not used by another thread.
unsafe fn obj<'a, T>(p: *const T) -> Result<&'a T, c_int> {
    // SAFETY: by this function's contract.
    unsafe { p.as_ref() }.ok_or(TACKY_OTR_E_NULL)
}

/// The object at `p`, for a call that changes it.
///
/// # Safety
/// As [`obj`].
unsafe fn obj_mut<'a, T>(p: *mut T) -> Result<&'a mut T, c_int> {
    // SAFETY: by this function's contract.
    unsafe { p.as_mut() }.ok_or(TACKY_OTR_E_NULL)
}

/// Free and wipe the object at `p` (null is nothing).
///
/// # Safety
/// `p` is null or a live object from its `_new`, never used again.
unsafe fn free<T>(p: *mut T) {
    if !p.is_null() {
        guarded((), || {
            // SAFETY: from Box::into_raw in `put`, given up by the caller here.
            drop(unsafe { Box::from_raw(p) });
        });
    }
}

/// `*flag` = `value`.
///
/// # Safety
/// `flag` is null or writable.
unsafe fn set_flag(flag: *mut c_int, value: bool) -> Result<(), c_int> {
    // SAFETY: by this function's contract.
    *unsafe { flag.as_mut() }.ok_or(TACKY_OTR_E_NULL)? = c_int::from(value);
    Ok(())
}

/// Refuse a NULL `out` or `out_len`, or a buffer smaller than `need`,
/// before a call that changes state: once it has run, nothing may fail.
fn room(out: *mut u8, out_cap: usize, out_len: *mut usize, need: usize) -> Result<(), c_int> {
    if out.is_null() || out_len.is_null() {
        return Err(TACKY_OTR_E_NULL);
    }
    if out_cap < need { Err(TACKY_OTR_E_LENGTH) } else { Ok(()) }
}

// ---- the long-term key ----------------------------------------------------

/// A fresh long-term key.
///
/// # Safety
/// As the header states for `tacky_otr_dsa_generate`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dsa_generate(out: *mut *mut TackyOtrDsa) -> c_int {
    // SAFETY: the header asks for a writable `out`.
    run(|| unsafe { put(out, DsaKey::generate()) })
}

/// A key from its private format.
///
/// # Safety
/// As the header states for `tacky_otr_dsa_import`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dsa_import(key: *const u8, len: usize, out: *mut *mut TackyOtrDsa) -> c_int {
    // SAFETY: the header asks for `len` readable bytes at `key` and a writable `out`.
    run(|| unsafe { put(out, DsaKey::from_bytes(bytes(key, len)?)) })
}

/// The private format.
///
/// # Safety
/// As the header states for `tacky_otr_dsa_export`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dsa_export(key: *const TackyOtrDsa, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header asks for a live key and a writable buffer of `out_cap` bytes.
    run(|| unsafe { deliver(Ok(obj(key)?.to_bytes().to_vec()), out, out_cap, out_len) })
}

/// PUBKEY.
///
/// # Safety
/// As the header states for `tacky_otr_dsa_public`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dsa_public(key: *const TackyOtrDsa, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: as above.
    run(|| unsafe { deliver(Ok(obj(key)?.public_wire()), out, out_cap, out_len) })
}

/// Our fingerprint.
///
/// # Safety
/// As the header states for `tacky_otr_dsa_fingerprint`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dsa_fingerprint(key: *const TackyOtrDsa, out: *mut u8) -> c_int {
    // SAFETY: the header asks for a live key and 20 writable bytes.
    run(|| unsafe { exact(obj(key)?.fingerprint().to_vec(), out, dsa::FINGERPRINT_LEN) })
}

/// A signature of 32 bytes.
///
/// # Safety
/// As the header states for `tacky_otr_dsa_sign`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dsa_sign(key: *const TackyOtrDsa, m: *const u8, sig: *mut u8) -> c_int {
    // SAFETY: the header asks for a live key, 32 readable bytes at `m` and 40 writable ones at `sig`.
    run(|| unsafe { exact(obj(key)?.sign(array::<32>(m)?).to_vec(), sig, dsa::SIG_LEN) })
}

/// Free a key.
///
/// # Safety
/// As the header states for `tacky_otr_dsa_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dsa_free(key: *mut TackyOtrDsa) {
    // SAFETY: the header's contract.
    unsafe { free(key) }
}

/// A peer's signature checked.
///
/// # Safety
/// As the header states for `tacky_otr_dsa_verify`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dsa_verify(
    public: *const u8,
    public_len: usize,
    m: *const u8,
    sig: *const u8,
    sig_len: usize,
    valid: *mut c_int,
) -> c_int {
    run(|| {
        // SAFETY: the header asks for the lengths readable and a writable `valid`.
        unsafe {
            let ok = dsa::verify(bytes(public, public_len)?, array::<32>(m)?, bytes(sig, sig_len)?).map_err(code)?;
            set_flag(valid, ok)
        }
    })
}

/// A peer's fingerprint from its PUBKEY.
///
/// # Safety
/// As the header states for `tacky_otr_fingerprint`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_fingerprint(public: *const u8, public_len: usize, out: *mut u8) -> c_int {
    run(|| {
        // SAFETY: the header asks for `public_len` readable bytes and 20 writable ones.
        unsafe {
            let fp = dsa::fingerprint_of(bytes(public, public_len)?).ok_or(code(Error::Invalid))?;
            exact(fp.to_vec(), out, dsa::FINGERPRINT_LEN)
        }
    })
}

// ---- D-H key pairs and the AKE ------------------------------------------------

/// A fresh pair.
///
/// # Safety
/// As the header states for `tacky_otr_dh_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dh_new(out: *mut *mut TackyOtrDh) -> c_int {
    // SAFETY: the header asks for a writable `out`.
    run(|| unsafe { put(out, Dh::generate()) })
}

/// MPI(g^x).
///
/// # Safety
/// As the header states for `tacky_otr_dh_public`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dh_public(dh: *const TackyOtrDh, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header asks for a live pair and a writable buffer.
    run(|| unsafe { deliver(Ok(obj(dh)?.public_mpi()), out, out_cap, out_len) })
}

/// The D-H Commit's fields.
///
/// # Safety
/// As the header states for `tacky_otr_dh_commit`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dh_commit(dh: *mut TackyOtrDh, out: *mut u8, out_cap: usize, out_len: *mut usize, hash: *mut u8) -> c_int {
    run(|| {
        room(out, out_cap, out_len, TACKY_OTR_MPI_MAX)?;
        // SAFETY: the header asks for a live pair, a writable buffer and 32 writable bytes at `hash`.
        unsafe {
            let hash = bytes_mut(hash, 32)?;
            let (encrypted, hashed) = obj_mut(dh)?.commit().map_err(code)?;
            hash.copy_from_slice(&hashed);
            deliver(Ok(encrypted), out, out_cap, out_len)
        }
    })
}

/// The commitment's r.
///
/// # Safety
/// As the header states for `tacky_otr_dh_reveal`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dh_reveal(dh: *const TackyOtrDh, r: *mut u8) -> c_int {
    // SAFETY: the header asks for a live pair and 16 writable bytes.
    run(|| unsafe { exact(obj(dh)?.reveal().map_err(code)?.to_vec(), r, 16) })
}

/// The AKE's keys from the other side's MPI.
///
/// # Safety
/// As the header states for `tacky_otr_dh_agree`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dh_agree(dh: *mut TackyOtrDh, mpi: *const u8, len: usize, ssid: *mut u8) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live pair, `len` readable bytes and 8 writable ones.
        unsafe {
            let out = bytes_mut(ssid, 8)?;
            let id = obj_mut(dh)?.agree(bytes(mpi, len)?).map_err(code)?;
            out.copy_from_slice(&id);
            Ok(())
        }
    })
}

/// HMAC-SHA256 under an AKE MAC key.
///
/// # Safety
/// As the header states for `tacky_otr_dh_mac`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dh_mac(dh: *const TackyOtrDh, which: c_int, data: *const u8, len: usize, out: *mut u8) -> c_int {
    run(|| {
        let which = mac_of(which)?;
        // SAFETY: the header asks for a live pair, `len` readable bytes and 32 writable ones.
        unsafe { exact(obj(dh)?.mac(which, bytes(data, len)?).map_err(code)?.to_vec(), out, 32) }
    })
}

/// A MAC (20 or 32 bytes) checked under an AKE MAC key.
///
/// # Safety
/// As the header states for `tacky_otr_dh_verify`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dh_verify(
    dh: *const TackyOtrDh,
    which: c_int,
    data: *const u8,
    len: usize,
    mac: *const u8,
    mac_len: usize,
    valid: *mut c_int,
) -> c_int {
    run(|| {
        let which = mac_of(which)?;
        // SAFETY: as the header states.
        unsafe {
            let ok = obj(dh)?.verify(which, bytes(data, len)?, bytes(mac, mac_len)?).map_err(code)?;
            set_flag(valid, ok)
        }
    })
}

/// AES128-CTR under c or c'.
///
/// # Safety
/// As the header states for `tacky_otr_dh_crypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dh_crypt(
    dh: *const TackyOtrDh,
    which: c_int,
    data: *const u8,
    len: usize,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        let which = cipher_of(which)?;
        // SAFETY: as the header states.
        unsafe { deliver(obj(dh)?.crypt(which, bytes(data, len)?), out, out_cap, out_len) }
    })
}

/// Forget r and the AKE's keys.
///
/// # Safety
/// As the header states for `tacky_otr_dh_forget`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dh_forget(dh: *mut TackyOtrDh) -> c_int {
    // SAFETY: the header asks for a live pair.
    run(|| unsafe { obj_mut(dh) }.map(Dh::forget_ake))
}

/// The other side's commitment opened with its revealed r.
///
/// # Safety
/// As the header states for `tacky_otr_open_commit`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_open_commit(
    r: *const u8,
    encrypted: *const u8,
    len: usize,
    hash: *const u8,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    // SAFETY: as the header states.
    run(|| unsafe { deliver(ake::open_commitment(array::<16>(r)?, bytes(encrypted, len)?, array::<32>(hash)?), out, out_cap, out_len) })
}

/// Free a pair.
///
/// # Safety
/// As the header states for `tacky_otr_dh_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dh_free(dh: *mut TackyOtrDh) {
    // SAFETY: the header's contract.
    unsafe { free(dh) }
}

/// Whether bytes are exactly an MPI of a legal D-H public key.
///
/// # Safety
/// As the header states for `tacky_otr_dh_check`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_dh_check(mpi: *const u8, len: usize) -> c_int {
    run(|| {
        // SAFETY: the header asks for `len` readable bytes.
        let mpi = unsafe { bytes(mpi, len) }?;
        if ake::check_public(mpi) { Ok(()) } else { Err(code(Error::Invalid)) }
    })
}

// ---- a pairing's keys ----------------------------------------------------------

/// A pairing's keys.
///
/// # Safety
/// As the header states for `tacky_otr_keys_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_keys_new(dh: *const TackyOtrDh, mpi: *const u8, len: usize, out: *mut *mut TackyOtrKeys) -> c_int {
    // SAFETY: the header asks for a live pair, `len` readable bytes and a writable `out`.
    run(|| unsafe { put(out, SessionKeys::derive(obj(dh)?, bytes(mpi, len)?)) })
}

/// AES128-CTR under the sending key.
///
/// # Safety
/// As the header states for `tacky_otr_keys_encrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_keys_encrypt(
    keys: *const TackyOtrKeys,
    ctr: *const u8,
    data: *const u8,
    len: usize,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    // SAFETY: as the header states.
    run(|| unsafe { deliver(obj(keys)?.encrypt(array::<8>(ctr)?, bytes(data, len)?), out, out_cap, out_len) })
}

/// AES128-CTR under the receiving key.
///
/// # Safety
/// As the header states for `tacky_otr_keys_decrypt`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_keys_decrypt(
    keys: *const TackyOtrKeys,
    ctr: *const u8,
    data: *const u8,
    len: usize,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    // SAFETY: as the header states.
    run(|| unsafe { deliver(obj(keys)?.decrypt(array::<8>(ctr)?, bytes(data, len)?), out, out_cap, out_len) })
}

/// HMAC-SHA1 under the sending MAC key.
///
/// # Safety
/// As the header states for `tacky_otr_keys_mac`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_keys_mac(keys: *const TackyOtrKeys, data: *const u8, len: usize, out: *mut u8) -> c_int {
    // SAFETY: as the header states.
    run(|| unsafe { exact(obj(keys)?.mac(bytes(data, len)?).to_vec(), out, 20) })
}

/// A MAC checked under the receiving MAC key.
///
/// # Safety
/// As the header states for `tacky_otr_keys_verify`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_keys_verify(
    keys: *const TackyOtrKeys,
    data: *const u8,
    len: usize,
    mac: *const u8,
    mac_len: usize,
    valid: *mut c_int,
) -> c_int {
    // SAFETY: as the header states.
    run(|| unsafe { set_flag(valid, obj(keys)?.verify(bytes(data, len)?, bytes(mac, mac_len)?)) })
}

/// The receiving MAC key, to reveal.
///
/// # Safety
/// As the header states for `tacky_otr_keys_reveal`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_keys_reveal(keys: *const TackyOtrKeys, out: *mut u8) -> c_int {
    // SAFETY: as the header states.
    run(|| unsafe { exact(obj(keys)?.reveal().to_vec(), out, 20) })
}

/// The extra symmetric key.
///
/// # Safety
/// As the header states for `tacky_otr_keys_extra`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_keys_extra(keys: *const TackyOtrKeys, out: *mut u8) -> c_int {
    // SAFETY: as the header states.
    run(|| unsafe { exact(obj(keys)?.extra().to_vec(), out, 32) })
}

/// Free a pairing's keys.
///
/// # Safety
/// As the header states for `tacky_otr_keys_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_keys_free(keys: *mut TackyOtrKeys) {
    // SAFETY: the header's contract.
    unsafe { free(keys) }
}

// ---- SMP ---------------------------------------------------------------------------

/// A run that has not begun.
///
/// # Safety
/// As the header states for `tacky_otr_smp_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_smp_new(out: *mut *mut TackyOtrSmp) -> c_int {
    // SAFETY: the header asks for a writable `out`.
    run(|| unsafe { put(out, Ok(Smp::new())) })
}

/// The fingerprints, the ssid and the secret of a step that takes them.
///
/// # Safety
/// As [`array`] and [`bytes`].
unsafe fn secrets<'a>(
    ours: *const u8,
    theirs: *const u8,
    ssid: *const u8,
    secret: *const u8,
    secret_len: usize,
) -> Result<(&'a [u8; 20], &'a [u8; 20], &'a [u8; 8], &'a [u8]), c_int> {
    // SAFETY: by this function's contract.
    unsafe { Ok((array::<20>(ours)?, array::<20>(theirs)?, array::<8>(ssid)?, bytes(secret, secret_len)?)) }
}

/// Message 1.
///
/// # Safety
/// As the header states for `tacky_otr_smp_step1`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_smp_step1(
    smp: *mut TackyOtrSmp,
    ours: *const u8,
    theirs: *const u8,
    ssid: *const u8,
    secret: *const u8,
    secret_len: usize,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        room(out, out_cap, out_len, TACKY_OTR_SMP_MAX)?;
        // SAFETY: as the header states.
        unsafe {
            let (o, t, s, k) = secrets(ours, theirs, ssid, secret, secret_len)?;
            let smp = obj_mut(smp)?;
            deliver(smp.step1(o, t, s, k), out, out_cap, out_len)
        }
    })
}

/// Message 1 received.
///
/// # Safety
/// As the header states for `tacky_otr_smp_step2a`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_smp_step2a(smp: *mut TackyOtrSmp, payload: *const u8, len: usize) -> c_int {
    // SAFETY: as the header states.
    run(|| unsafe { obj_mut(smp)?.step2a(bytes(payload, len)?).map_err(code) })
}

/// Message 2.
///
/// # Safety
/// As the header states for `tacky_otr_smp_step2b`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_smp_step2b(
    smp: *mut TackyOtrSmp,
    ours: *const u8,
    theirs: *const u8,
    ssid: *const u8,
    secret: *const u8,
    secret_len: usize,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        room(out, out_cap, out_len, TACKY_OTR_SMP_MAX)?;
        // SAFETY: as the header states.
        unsafe {
            let (o, t, s, k) = secrets(ours, theirs, ssid, secret, secret_len)?;
            let smp = obj_mut(smp)?;
            deliver(smp.step2b(o, t, s, k), out, out_cap, out_len)
        }
    })
}

/// Message 2 received; message 3.
///
/// # Safety
/// As the header states for `tacky_otr_smp_step3`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_smp_step3(smp: *mut TackyOtrSmp, payload: *const u8, len: usize, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    run(|| {
        room(out, out_cap, out_len, TACKY_OTR_SMP_MAX)?;
        // SAFETY: as the header states.
        unsafe {
            let payload = bytes(payload, len)?;
            let smp = obj_mut(smp)?;
            deliver(smp.step3(payload), out, out_cap, out_len)
        }
    })
}

/// Message 3 received; message 4 and the verdict.
///
/// # Safety
/// As the header states for `tacky_otr_smp_step4`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_smp_step4(
    smp: *mut TackyOtrSmp,
    payload: *const u8,
    len: usize,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
    matched: *mut c_int,
) -> c_int {
    run(|| {
        room(out, out_cap, out_len, TACKY_OTR_SMP_MAX)?;
        // SAFETY: as the header states.
        unsafe {
            let payload = bytes(payload, len)?;
            let smp = obj_mut(smp)?;
            if matched.is_null() {
                return Err(TACKY_OTR_E_NULL);
            }
            let (message, ok) = smp.step4(payload).map_err(code)?;
            set_flag(matched, ok)?;
            deliver(Ok(message), out, out_cap, out_len)
        }
    })
}

/// Message 4 received; the verdict.
///
/// # Safety
/// As the header states for `tacky_otr_smp_step5`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_smp_step5(smp: *mut TackyOtrSmp, payload: *const u8, len: usize, matched: *mut c_int) -> c_int {
    run(|| {
        // SAFETY: as the header states.
        unsafe {
            let payload = bytes(payload, len)?;
            let smp = obj_mut(smp)?;
            if matched.is_null() {
                return Err(TACKY_OTR_E_NULL);
            }
            let ok = smp.step5(payload).map_err(code)?;
            set_flag(matched, ok)
        }
    })
}

/// Free a run.
///
/// # Safety
/// As the header states for `tacky_otr_smp_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_otr_smp_free(smp: *mut TackyOtrSmp) {
    // SAFETY: the header's contract.
    unsafe { free(smp) }
}

// What tests/ffi.rs cannot reach through the ABI: the arithmetic does not
// panic, and the operating system's generator does not fail on demand.
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_panic_is_reported_not_unwound() {
        assert_eq!(run(|| panic!("below the boundary")), TACKY_OTR_E_INTERNAL);
    }

    #[test]
    fn errors_map_to_their_codes() {
        let codes = [Error::Random, Error::Length, Error::Invalid].map(code);
        assert_eq!(codes, [TACKY_OTR_E_RANDOM, TACKY_OTR_E_LENGTH, TACKY_OTR_E_INVALID]);
    }
}
