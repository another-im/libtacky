//! The C ABI over the crate, declared in include/tacky_omemo.h; the header
//! is where each function's contract is written down, and the comments here
//! say only how the Rust keeps it.
//!
//! tacky-crypto's conventions: every pointer is checked before it becomes a
//! slice or a reference, every result of a length only the call knows lands
//! in a caller's buffer, and no panic crosses the boundary. One addition: a
//! call that advances a session or consumes a pre-key does so on copies,
//! kept only once the result has been delivered, so a buffer too small
//! changes nothing and the call can be made again.
#![allow(unsafe_code)]
// The signatures are C's, argument for argument.
#![allow(clippy::too_many_arguments)]

use std::ffi::c_int;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::slice;

use zeroize::Zeroizing;

use crate::session::{AnySession, PeerBundle};
use crate::store::{Bundle, Store};
use crate::{Error, Key, Legacy, Profile, Signature, V2, payload, wire, xeddsa};

/// [`Error::Random`].
pub const TACKY_OMEMO_E_RANDOM: c_int = -1;
/// [`Error::Encoding`].
pub const TACKY_OMEMO_E_ENCODING: c_int = -2;
/// [`Error::Crypto`].
pub const TACKY_OMEMO_E_CRYPTO: c_int = -3;
/// [`Error::State`].
pub const TACKY_OMEMO_E_STATE: c_int = -4;
/// A null pointer where something was expected.
pub const TACKY_OMEMO_E_NULL: c_int = -5;
/// An output buffer too small for the result.
pub const TACKY_OMEMO_E_LENGTH: c_int = -6;
/// [`Error::Identity`].
pub const TACKY_OMEMO_E_IDENTITY: c_int = -7;
/// [`Error::Gap`].
pub const TACKY_OMEMO_E_GAP: c_int = -8;
/// [`Error::Prekey`].
pub const TACKY_OMEMO_E_PREKEY: c_int = -9;
/// A panic was caught at the boundary: a fault of the ratchet's own, not
/// of anything the caller passed.
pub const TACKY_OMEMO_E_INTERNAL: c_int = -10;
/// [`Error::Stale`].
pub const TACKY_OMEMO_E_STALE: c_int = -11;

/// OMEMO 0.3, `eu.siacs.conversations.axolotl` ([`Legacy::ID`]).
pub const TACKY_OMEMO_PROFILE_LEGACY: c_int = 1;
/// OMEMO 2, `urn:xmpp:omemo:2` ([`V2::ID`]).
pub const TACKY_OMEMO_PROFILE_V2: c_int = 2;
/// PQ-OMEMO2, `urn:monocles:omemo-pq:1` (`pq::ID`), in a build with the
/// feature `pq`; [`TACKY_OMEMO_E_ENCODING`] as a profile elsewhere.
pub const TACKY_OMEMO_PROFILE_PQ: c_int = 3;

/// A session of either profile (`tacky_omemo_session_t`).
type Omemo = AnySession;

/// The profile a C caller names: one of the numbers built, else
/// [`TACKY_OMEMO_E_ENCODING`].
pub(crate) fn profile(number: c_int) -> Result<u32, c_int> {
    match number {
        TACKY_OMEMO_PROFILE_LEGACY => Ok(Legacy::ID),
        TACKY_OMEMO_PROFILE_V2 => Ok(V2::ID),
        #[cfg(feature = "pq")]
        TACKY_OMEMO_PROFILE_PQ => Ok(crate::pq::ID),
        _ => Err(TACKY_OMEMO_E_ENCODING),
    }
}

/// `$body` with `$p` the profile type numbered `$number` (checked): for the
/// identity's encodings and signatures, PQ-OMEMO2's are OMEMO 0.3's (the
/// X25519 key, libsignal's XEdDSA).
macro_rules! with_profile {
    ($number:expr, $p:ident => $body:expr) => {
        match profile($number)? {
            2 => {
                type $p = V2;
                $body
            }
            _ => {
                type $p = Legacy;
                $body
            }
        }
    };
}

/// A one-time pre-key as a bundle lists it (`tacky_omemo_prekey_t`).
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Prekey {
    /// Its id.
    pub id: u32,
    /// Its public key.
    pub key: Key,
}

/// What unwrapping a message would cost a session
/// (`tacky_omemo_lookahead_t`, [`session::Lookahead`]).
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Lookahead {
    /// The message keys the unwrap would derive and keep.
    pub derive: u32,
    /// 1 when the keys kept after it fit the session's limit, else 0.
    pub fits: c_int,
    /// 1 when the unwrap takes a ratchet step, else 0.
    pub step: c_int,
    /// 1 when the message is a key exchange that accepts the session anew.
    pub fresh: c_int,
}

pub(crate) fn code(error: Error) -> c_int {
    match error {
        Error::Random => TACKY_OMEMO_E_RANDOM,
        Error::Encoding => TACKY_OMEMO_E_ENCODING,
        Error::Crypto => TACKY_OMEMO_E_CRYPTO,
        Error::State => TACKY_OMEMO_E_STATE,
        Error::Gap => TACKY_OMEMO_E_GAP,
        Error::Prekey => TACKY_OMEMO_E_PREKEY,
        Error::Identity => TACKY_OMEMO_E_IDENTITY,
        Error::Stale => TACKY_OMEMO_E_STALE,
    }
}

/// The status of a function body, as the header's codes. Unwind safety is
/// asserted because what a panic interrupts is a copy or a value not yet
/// handed to the caller: handles are written last.
pub(crate) fn run(f: impl FnOnce() -> Result<(), c_int>) -> c_int {
    catch_unwind(AssertUnwindSafe(f)).map_or(TACKY_OMEMO_E_INTERNAL, |status| status.map_or_else(|code| code, |()| 0))
}

/// The value at `ptr`: a handle, or a fixed-size argument.
///
/// # Safety
/// A non-null `ptr` must point to a live `T` for the call.
pub(crate) unsafe fn get<'a, T>(ptr: *const T) -> Result<&'a T, c_int> {
    // SAFETY: by this function's contract.
    unsafe { ptr.as_ref() }.ok_or(TACKY_OMEMO_E_NULL)
}

/// [`get`] for a place the call writes.
///
/// # Safety
/// A non-null `ptr` must point to a `T` writable and not otherwise borrowed
/// for the call.
pub(crate) unsafe fn get_mut<'a, T>(ptr: *mut T) -> Result<&'a mut T, c_int> {
    // SAFETY: by this function's contract.
    unsafe { ptr.as_mut() }.ok_or(TACKY_OMEMO_E_NULL)
}

/// `len` bytes at `ptr`; a null pointer is the empty slice when `len` is 0.
///
/// # Safety
/// A non-null `ptr` must be readable for `len` bytes for the call.
pub(crate) unsafe fn bytes<'a>(ptr: *const u8, len: usize) -> Result<&'a [u8], c_int> {
    match (ptr.is_null(), len) {
        (_, 0) => Ok(&[]),
        (true, _) => Err(TACKY_OMEMO_E_NULL),
        // SAFETY: non-null and readable for `len` bytes by this function's contract.
        (false, _) => Ok(unsafe { slice::from_raw_parts(ptr, len) }),
    }
}

/// [`bytes`] for `len` items the call writes.
///
/// # Safety
/// A non-null `ptr` must be writable for `len` items and not otherwise
/// borrowed for the call.
pub(crate) unsafe fn slice_mut<'a, T>(ptr: *mut T, len: usize) -> Result<&'a mut [T], c_int> {
    match (ptr.is_null(), len) {
        (_, 0) => Ok(&mut []),
        (true, _) => Err(TACKY_OMEMO_E_NULL),
        // SAFETY: non-null and writable for `len` items by this function's contract.
        (false, _) => Ok(unsafe { slice::from_raw_parts_mut(ptr, len) }),
    }
}

/// A result of a length only the call knows: its length to `*out_len`, and
/// its items to `out` when `out_cap` holds them, else
/// [`TACKY_OMEMO_E_LENGTH`] with only the length written. Both pointers are
/// checked before either is written: a NULL `out` with an `out_cap` above 0
/// is [`TACKY_OMEMO_E_NULL`] with nothing written.
///
/// # Safety
/// As [`slice_mut`] for `out` and `out_cap`; a non-null `out_len` must be
/// writable.
pub(crate) unsafe fn deliver<T: Copy>(result: &[T], out: *mut T, out_cap: usize, out_len: *mut usize) -> Result<(), c_int> {
    // SAFETY: by this function's contract.
    let out_len = unsafe { get_mut(out_len) }?;
    if out.is_null() && out_cap > 0 {
        return Err(TACKY_OMEMO_E_NULL);
    }
    *out_len = result.len();
    if result.len() > out_cap {
        return Err(TACKY_OMEMO_E_LENGTH);
    }
    // SAFETY: `out` holds `out_cap` items, and `out_cap` is at least the length.
    unsafe { slice_mut(out, result.len()) }?.copy_from_slice(result);
    Ok(())
}

/// [`deliver`] of a record whose length is known before it is written
/// (`len`, what `write` will answer): a call that only asks the length
/// (the usual NULL, 0 first) gets it without the record being written
/// and wiped for nothing, so a host's two calls write it once.
///
/// # Safety
/// As [`deliver`].
pub(crate) unsafe fn deliver_sized(len: usize, write: impl FnOnce() -> Zeroizing<Vec<u8>>, out: *mut u8, out_cap: usize, out_len: *mut usize) -> Result<(), c_int> {
    // SAFETY: by this function's contract.
    let out_len_ref = unsafe { get_mut(out_len) }?;
    if out.is_null() && out_cap > 0 {
        return Err(TACKY_OMEMO_E_NULL);
    }
    if len > out_cap {
        *out_len_ref = len;
        return Err(TACKY_OMEMO_E_LENGTH);
    }
    // SAFETY: by this function's contract.
    unsafe { deliver(&write(), out, out_cap, out_len) }
}

/// A handle for C to hold until it frees it.
pub(crate) fn boxed<T>(value: T) -> *mut T {
    Box::into_raw(Box::new(value))
}

/// Free a handle; NULL is ignored.
///
/// # Safety
/// `ptr` is null or from [`boxed`], and never used again.
unsafe fn free<T>(ptr: *mut T) {
    if !ptr.is_null() {
        // SAFETY: from Box::into_raw, and given up by the caller here.
        drop(unsafe { Box::from_raw(ptr) });
    }
}

/// A new device's store.
///
/// # Safety
/// As the header states for `tacky_omemo_store_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_new(out: *mut *mut Store) -> c_int {
    run(|| {
        // SAFETY: the header asks for a writable handle at `out`.
        let out = unsafe { get_mut(out) }?;
        *out = boxed(Store::generate().map_err(code)?);
        Ok(())
    })
}

/// A store from the bytes `tacky_omemo_store_to_bytes` gave.
///
/// # Safety
/// As the header states for `tacky_omemo_store_from_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_from_bytes(data: *const u8, len: usize, out: *mut *mut Store) -> c_int {
    run(|| {
        // SAFETY: the header asks for `len` readable bytes at `data` and a writable handle at `out`.
        let (data, out) = unsafe { (bytes(data, len)?, get_mut(out)?) };
        *out = boxed(Store::from_bytes(data).map_err(code)?);
        Ok(())
    })
}

/// The store's bytes to keep.
///
/// # Safety
/// As the header states for `tacky_omemo_store_to_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_to_bytes(store: *const Store, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header asks for a live store, `out_cap` writable bytes at `out` and a writable `out_len`.
    run(|| {
        // SAFETY: as above.
        let store = unsafe { get(store) }?;
        // SAFETY: as above.
        unsafe { deliver_sized(store.encoded_len(), || store.to_bytes(), out, out_cap, out_len) }
    })
}

/// Free a store.
///
/// # Safety
/// As the header states for `tacky_omemo_store_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_free(store: *mut Store) {
    // SAFETY: the header asks for a store from this ABI, given up here.
    unsafe { free(store) }
}

/// The identity public key, OMEMO 0.3's.
///
/// # Safety
/// As the header states for `tacky_omemo_store_identity`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_identity(store: *const Store, out: *mut Key) -> c_int {
    // SAFETY: the same contract.
    unsafe { tacky_omemo_store_identity_profile(TACKY_OMEMO_PROFILE_LEGACY, store, out) }
}

/// The identity public key in a profile's encoding.
///
/// # Safety
/// As the header states for `tacky_omemo_store_identity_profile`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_identity_profile(profile: c_int, store: *const Store, out: *mut Key) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live store and 32 writable bytes at `out`.
        let (store, out) = unsafe { (get(store)?, get_mut(out)?) };
        *out = with_profile!(profile, P => P::identity_key(store.identity()));
        Ok(())
    })
}

/// The bundle's signed pre-key and pre-keys, OMEMO 0.3's.
///
/// # Safety
/// As the header states for `tacky_omemo_store_bundle`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_bundle(store: *const Store, signed_prekey_id: *mut u32, signed_prekey: *mut Key, signature: *mut Signature, prekeys: *mut Prekey, prekeys_cap: usize, prekeys_len: *mut usize) -> c_int {
    // SAFETY: the same contract.
    unsafe { tacky_omemo_store_bundle_profile(TACKY_OMEMO_PROFILE_LEGACY, store, signed_prekey_id, signed_prekey, signature, prekeys, prekeys_cap, prekeys_len) }
}

/// The bundle's signed pre-key and pre-keys under a profile.
///
/// # Safety
/// As the header states for `tacky_omemo_store_bundle_profile`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_bundle_profile(profile: c_int, store: *const Store, signed_prekey_id: *mut u32, signed_prekey: *mut Key, signature: *mut Signature, prekeys: *mut Prekey, prekeys_cap: usize, prekeys_len: *mut usize) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live store and writable places for the signed pre-key's parts.
        let (store, id, key, signature) = unsafe { (get(store)?, get_mut(signed_prekey_id)?, get_mut(signed_prekey)?, get_mut(signature)?) };
        let bundle: Bundle = with_profile!(profile, P => store.bundle_for::<P>());
        let listed: Vec<Prekey> = bundle.prekeys.iter().map(|&(id, key)| Prekey { id, key }).collect();
        // SAFETY: the header asks for `prekeys_cap` writable entries at `prekeys` and a writable `prekeys_len`.
        unsafe { deliver(&listed, prekeys, prekeys_cap, prekeys_len) }?;
        (*id, *key, *signature) = bundle.signed_prekey;
        Ok(())
    })
}

/// Top the pre-keys up.
///
/// # Safety
/// As the header states for `tacky_omemo_store_refill_prekeys`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_refill_prekeys(store: *mut Store, made: *mut usize) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live store, not in use elsewhere, and a writable `made`.
        let (store, made) = unsafe { (get_mut(store)?, get_mut(made)?) };
        *made = store.refill_prekeys().map_err(code)?;
        Ok(())
    })
}

/// A new signed pre-key.
///
/// # Safety
/// As the header states for `tacky_omemo_store_rotate_signed_prekey`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_rotate_signed_prekey(store: *mut Store) -> c_int {
    // SAFETY: the header asks for a live store, not in use elsewhere.
    run(|| unsafe { get_mut(store) }?.rotate_signed_prekey().map_err(code))
}

/// Forget the previous signed pre-key.
///
/// # Safety
/// As the header states for `tacky_omemo_store_forget_previous_signed_prekey`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_forget_previous_signed_prekey(store: *mut Store, forgotten: *mut c_int) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live store, not in use elsewhere, and a writable `forgotten`.
        let (store, forgotten) = unsafe { (get_mut(store)?, get_mut(forgotten)?) };
        *forgotten = store.forget_previous_signed_prekey().into();
        Ok(())
    })
}

/// Hold spent one-time pre-keys, or stop and wipe them.
///
/// # Safety
/// As the header states for `tacky_omemo_store_hold_spent_prekeys`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_hold_spent_prekeys(store: *mut Store, on: c_int, held: *mut usize, changed: *mut c_int) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live store, not in use elsewhere, and a writable `held` and `changed`.
        let (store, held, changed) = unsafe { (get_mut(store)?, get_mut(held)?, get_mut(changed)?) };
        *changed = store.hold_spent_prekeys(on != 0).into();
        *held = store.spent_prekeys();
        Ok(())
    })
}

/// The ids of the spent one-time pre-keys held, oldest first.
///
/// # Safety
/// As the header states for `tacky_omemo_store_spent_prekeys`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_spent_prekeys(store: *const Store, out: *mut u32, out_cap: usize, out_len: *mut usize) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live store.
        let store = unsafe { get(store) }?;
        // SAFETY: the header asks for `out` writable for `out_cap` ids and a writable `out_len`.
        unsafe { deliver(&store.spent_prekey_ids(), out, out_cap, out_len) }
    })
}

/// Wipe one held spent pre-key.
///
/// # Safety
/// As the header states for `tacky_omemo_store_wipe_spent_prekey`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_wipe_spent_prekey(store: *mut Store, id: u32, wiped: *mut c_int) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live store, not in use elsewhere, and a writable `wiped`.
        let (store, wiped) = unsafe { (get_mut(store)?, get_mut(wiped)?) };
        *wiped = store.wipe_spent_prekey(id).into();
        Ok(())
    })
}

/// The fingerprint of an identity key, 64 hex digits.
///
/// # Safety
/// As the header states for `tacky_omemo_fingerprint`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_fingerprint(identity: *const Key, out: *mut [u8; 64]) -> c_int {
    run(|| {
        // SAFETY: the header asks for 32 readable bytes at `identity` and 64 writable ones at `out`.
        let (identity, out) = unsafe { (get(identity)?, get_mut(out)?) };
        out.copy_from_slice(Store::fingerprint(identity).as_bytes());
        Ok(())
    })
}

/// An XEdDSA signature with the store's identity key, OMEMO 0.3's form.
///
/// # Safety
/// As the header states for `tacky_omemo_store_sign`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_sign(store: *const Store, message: *const u8, len: usize, signature: *mut Signature) -> c_int {
    // SAFETY: the same contract.
    unsafe { tacky_omemo_store_sign_profile(TACKY_OMEMO_PROFILE_LEGACY, store, message, len, signature) }
}

/// A signature with the store's identity key, a profile's form.
///
/// # Safety
/// As the header states for `tacky_omemo_store_sign_profile`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_sign_profile(profile: c_int, store: *const Store, message: *const u8, len: usize, signature: *mut Signature) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live store, `len` readable bytes at `message` and 64 writable ones at `signature`.
        let (store, message, signature) = unsafe { (get(store)?, bytes(message, len)?, get_mut(signature)?) };
        // A key as either profile encodes it is what a signed pre-key's
        // signature covers, and either profile's signature verifies as the
        // other's: signing one here would vouch for it as ours.
        if message.len() == 32 || (message.len() == 33 && message.first() == Some(&0x05)) {
            return Err(TACKY_OMEMO_E_ENCODING);
        }
        let mut random = zeroize::Zeroizing::new([0; 64]);
        tacky_crypto::random::fill(&mut *random).or(Err(TACKY_OMEMO_E_RANDOM))?;
        *signature = with_profile!(profile, P => P::sign(&store.identity().secret, message, &random));
        Ok(())
    })
}

/// An XEdDSA signature checked under an OMEMO 0.3 identity key.
///
/// # Safety
/// As the header states for `tacky_omemo_verify`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_verify(identity: *const Key, message: *const u8, len: usize, signature: *const Signature) -> c_int {
    // SAFETY: the same contract.
    unsafe { tacky_omemo_verify_profile(TACKY_OMEMO_PROFILE_LEGACY, identity, message, len, signature) }
}

/// A signature checked under an identity key in a profile's encoding.
///
/// # Safety
/// As the header states for `tacky_omemo_verify_profile`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_verify_profile(profile: c_int, identity: *const Key, message: *const u8, len: usize, signature: *const Signature) -> c_int {
    run(|| {
        // SAFETY: the header asks for 32 readable bytes at `identity`, `len` at `message` and 64 at `signature`.
        let (identity, message, signature) = unsafe { (get(identity)?, bytes(message, len)?, get(signature)?) };
        with_profile!(profile, P => P::verify(identity, message, signature)).map_err(code)
    })
}

/// An identity key from one profile's encoding into another's.
///
/// # Safety
/// As the header states for `tacky_omemo_identity_convert`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_identity_convert(from: c_int, to: c_int, identity: *const Key, out: *mut Key) -> c_int {
    run(|| {
        // PQ-OMEMO2's identity is in OMEMO 0.3's encoding.
        let legacy_form = |id: u32| if id == V2::ID { V2::ID } else { Legacy::ID };
        let (from, to) = (legacy_form(profile(from)?), legacy_form(profile(to)?));
        // SAFETY: the header asks for 32 readable bytes at `identity` and 32 writable ones at `out`.
        let (identity, out) = unsafe { (get(identity)?, get_mut(out)?) };
        *out = match (from, to) {
            (Legacy::ID, V2::ID) => xeddsa::montgomery_to_ed25519(identity),
            (V2::ID, Legacy::ID) => xeddsa::ed25519_to_montgomery(identity),
            // Into its own encoding: checked as the other conversion would.
            (Legacy::ID, _) => xeddsa::montgomery_to_ed25519(identity).map(|_| *identity),
            _ => xeddsa::ed25519_to_montgomery(identity).map(|_| *identity),
        }
        .map_err(code)?;
        Ok(())
    })
}

/// A session started from the peer's bundle, OMEMO 0.3.
///
/// # Safety
/// As the header states for `tacky_omemo_session_initiate`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_initiate(store: *const Store, identity: *const Key, signed_prekey_id: u32, signed_prekey: *const Key, signature: *const Signature, prekey_id: u32, prekey: *const Key, out: *mut *mut Omemo) -> c_int {
    // SAFETY: the same contract.
    unsafe { tacky_omemo_session_initiate_profile(TACKY_OMEMO_PROFILE_LEGACY, store, identity, signed_prekey_id, signed_prekey, signature, prekey_id, prekey, out) }
}

/// A session started from the peer's bundle under a profile.
///
/// # Safety
/// As the header states for `tacky_omemo_session_initiate_profile`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_initiate_profile(profile_number: c_int, store: *const Store, identity: *const Key, signed_prekey_id: u32, signed_prekey: *const Key, signature: *const Signature, prekey_id: u32, prekey: *const Key, out: *mut *mut Omemo) -> c_int {
    run(|| {
        let profile = profile(profile_number)?;
        // SAFETY: the header asks for a live store, the bundle's keys and signature readable, `prekey` NULL or readable, and a writable handle at `out`.
        // Ids are never 0 (a bundle without a pre-key passes NULL).
        if prekey_id == 0 && !prekey.is_null() {
            return Err(TACKY_OMEMO_E_ENCODING);
        }
        let (store, out, bundle) = unsafe {
            let bundle = PeerBundle {
                identity: *get(identity)?,
                signed_prekey: (signed_prekey_id, *get(signed_prekey)?),
                signature: *get(signature)?,
                prekey: prekey.as_ref().map(|key| (prekey_id, *key)),
            };
            (get(store)?, get_mut(out)?, bundle)
        };
        *out = boxed(AnySession::initiate(profile, store, &bundle).map_err(code)?);
        Ok(())
    })
}

/// The session started over from the peer's bundle, its old state kept as
/// the previous one.
///
/// # Safety
/// As the header states for `tacky_omemo_session_restart`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_restart(session: *mut Omemo, store: *const Store, identity: *const Key, signed_prekey_id: u32, signed_prekey: *const Key, signature: *const Signature, prekey_id: u32, prekey: *const Key) -> c_int {
    run(|| {
        // Ids are never 0 (a bundle without a pre-key passes NULL).
        if prekey_id == 0 && !prekey.is_null() {
            return Err(TACKY_OMEMO_E_ENCODING);
        }
        // SAFETY: the header asks for a live session, not in use elsewhere, a live store, the bundle's keys and signature readable and `prekey` NULL or readable.
        let (session, store, bundle) = unsafe {
            let bundle = PeerBundle {
                identity: *get(identity)?,
                signed_prekey: (signed_prekey_id, *get(signed_prekey)?),
                signature: *get(signature)?,
                prekey: prekey.as_ref().map(|key| (prekey_id, *key)),
            };
            (get_mut(session)?, get(store)?, bundle)
        };
        let mut next = session.clone();
        next.restart(store, &bundle).map_err(code)?;
        *session = next;
        Ok(())
    })
}

/// A session accepted from the peer's first pre-key message, OMEMO 0.3.
///
/// # Safety
/// As the header states for `tacky_omemo_session_accept`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_accept(store: *mut Store, message: *const u8, len: usize, out: *mut *mut Omemo, key: *mut u8, key_cap: usize, key_len: *mut usize, used_prekey: *mut u32) -> c_int {
    // SAFETY: the same contract.
    unsafe { tacky_omemo_session_accept_profile(TACKY_OMEMO_PROFILE_LEGACY, store, message, len, out, key, key_cap, key_len, used_prekey) }
}

/// A session accepted from the peer's first pre-key message under a profile.
///
/// # Safety
/// As the header states for `tacky_omemo_session_accept_profile`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_accept_profile(profile_number: c_int, store: *mut Store, message: *const u8, len: usize, out: *mut *mut Omemo, key: *mut u8, key_cap: usize, key_len: *mut usize, used_prekey: *mut u32) -> c_int {
    run(|| {
        let profile = profile(profile_number)?;
        // SAFETY: the header asks for a live store, not in use elsewhere, `len` readable bytes at `message`, and writable places for the handle and the pre-key id.
        let (store, message, out, used) = unsafe { (get_mut(store)?, bytes(message, len)?, get_mut(out)?, get_mut(used_prekey)?) };
        let mut next = store.clone();
        let (session, unwrapped) = AnySession::accept(profile, &mut next, message).map_err(code)?;
        // SAFETY: the header asks for `key_cap` writable bytes at `key` and a writable `key_len`.
        unsafe { deliver(&unwrapped.key_material, key, key_cap, key_len) }?;
        (*store, *out, *used) = (next, boxed(session), unwrapped.used_prekey.unwrap_or(0));
        Ok(())
    })
}

/// Wrap key material for the peer.
///
/// # Safety
/// As the header states for `tacky_omemo_session_encrypt_key`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_encrypt_key(session: *mut Omemo, store: *const Store, key: *const u8, key_len: usize, out: *mut u8, out_cap: usize, out_len: *mut usize, prekey: *mut c_int) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live session, not in use elsewhere, a live store, `key_len` readable bytes at `key` and a writable `prekey`.
        let (session, store, key, prekey) = unsafe { (get_mut(session)?, get(store)?, bytes(key, key_len)?, get_mut(prekey)?) };
        let mut next = session.clone();
        let (message, is_prekey) = next.encrypt_key(store, key).map_err(code)?;
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(&message, out, out_cap, out_len) }?;
        (*session, *prekey) = (next, is_prekey.into());
        Ok(())
    })
}

/// Unwrap what the peer sent.
///
/// # Safety
/// As the header states for `tacky_omemo_session_decrypt_key`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_decrypt_key(session: *mut Omemo, store: *mut Store, message: *const u8, len: usize, prekey: c_int, key: *mut u8, key_cap: usize, key_len: *mut usize, used_prekey: *mut u32) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live session and store, neither in use elsewhere, `len` readable bytes at `message` and a writable `used_prekey`.
        let (session, store, message, used) = unsafe { (get_mut(session)?, get_mut(store)?, bytes(message, len)?, get_mut(used_prekey)?) };
        let (mut next, mut next_store) = (session.clone(), store.clone());
        let unwrapped = next.decrypt_key(&mut next_store, message, prekey != 0).map_err(code)?;
        // SAFETY: the header asks for `key_cap` writable bytes at `key` and a writable `key_len`.
        unsafe { deliver(&unwrapped.key_material, key, key_cap, key_len) }?;
        (*session, *store, *used) = (next, next_store, unwrapped.used_prekey.unwrap_or(0));
        Ok(())
    })
}

/// What unwrapping a message would cost, nothing changed.
///
/// # Safety
/// As the header states for `tacky_omemo_session_lookahead`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_lookahead(session: *const Omemo, message: *const u8, len: usize, prekey: c_int, out: *mut Lookahead) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live session, `len` readable bytes at `message` and a writable `out`.
        let (session, message, out) = unsafe { (get(session)?, bytes(message, len)?, get_mut(out)?) };
        let ahead = session.lookahead(message, prekey != 0).map_err(code)?;
        *out = Lookahead { derive: ahead.derive, fits: ahead.fits.into(), step: ahead.step.into(), fresh: ahead.fresh.into() };
        Ok(())
    })
}

/// What accepting a session from a pre-key message would cost.
///
/// # Safety
/// As the header states for `tacky_omemo_prekey_message_lookahead_profile`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_prekey_message_lookahead_profile(profile_number: c_int, message: *const u8, len: usize, out: *mut Lookahead) -> c_int {
    run(|| {
        let profile = profile(profile_number)?;
        // SAFETY: the header asks for `len` readable bytes at `message` and a writable `out`.
        let (message, out) = unsafe { (bytes(message, len)?, get_mut(out)?) };
        let ahead = AnySession::lookahead_fresh(profile, message).map_err(code)?;
        *out = Lookahead { derive: ahead.derive, fits: ahead.fits.into(), step: ahead.step.into(), fresh: ahead.fresh.into() };
        Ok(())
    })
}

/// The identity key an OMEMO 0.3 pre-key message claims.
///
/// # Safety
/// As the header states for `tacky_omemo_prekey_message_identity`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_prekey_message_identity(message: *const u8, len: usize, out: *mut Key) -> c_int {
    // SAFETY: the same contract.
    unsafe { tacky_omemo_prekey_message_identity_profile(TACKY_OMEMO_PROFILE_LEGACY, message, len, out) }
}

/// The identity key a pre-key message of a profile claims.
///
/// # Safety
/// As the header states for `tacky_omemo_prekey_message_identity_profile`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_prekey_message_identity_profile(profile: c_int, message: *const u8, len: usize, out: *mut Key) -> c_int {
    run(|| {
        // SAFETY: the header asks for `len` readable bytes at `message` and 32 writable ones at `out`.
        let (message, out) = unsafe { (bytes(message, len)?, get_mut(out)?) };
        #[cfg(feature = "pq")]
        if profile == TACKY_OMEMO_PROFILE_PQ {
            *out = crate::pq::session::PqSession::prekey_message_identity(message).map_err(code)?;
            return Ok(());
        }
        *out = with_profile!(profile, P => wire::parse_prekey_message::<P>(message)).map_err(code)?.identity;
        Ok(())
    })
}

/// The session's profile.
///
/// # Safety
/// As the header states for `tacky_omemo_session_profile`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_profile(session: *const Omemo, out: *mut c_int) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live session and a writable `out`.
        let (session, out) = unsafe { (get(session)?, get_mut(out)?) };
        *out = c_int::try_from(session.profile()).expect("1, 2 or 3");
        Ok(())
    })
}

/// 1 when a heartbeat is due, else 0.
///
/// # Safety
/// As the header states for `tacky_omemo_session_wants_heartbeat`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_wants_heartbeat(session: *const Omemo) -> c_int {
    // SAFETY: the header asks for a live session or NULL.
    unsafe { session.as_ref() }.is_some_and(AnySession::wants_heartbeat).into()
}

/// 1 when a restart is waiting for the peer's answer, else 0.
///
/// # Safety
/// As the header states for `tacky_omemo_session_restart_pending`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_restart_pending(session: *const Omemo) -> c_int {
    // SAFETY: the header asks for a live session or NULL.
    unsafe { session.as_ref() }.is_some_and(AnySession::restart_pending).into()
}

/// The peer's identity public key.
///
/// # Safety
/// As the header states for `tacky_omemo_session_remote_identity`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_remote_identity(session: *const Omemo, out: *mut Key) -> c_int {
    run(|| {
        // SAFETY: the header asks for a live session and 32 writable bytes at `out`.
        let (session, out) = unsafe { (get(session)?, get_mut(out)?) };
        *out = *session.remote_identity();
        Ok(())
    })
}

/// The session's bytes to keep.
///
/// # Safety
/// As the header states for `tacky_omemo_session_to_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_to_bytes(session: *const Omemo, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    // SAFETY: the header asks for a live session, `out_cap` writable bytes at `out` and a writable `out_len`.
    run(|| {
        // SAFETY: as above.
        let session = unsafe { get(session) }?;
        // SAFETY: as above.
        unsafe { deliver_sized(session.encoded_len(), || session.to_bytes(), out, out_cap, out_len) }
    })
}

/// A session from the bytes `tacky_omemo_session_to_bytes` gave.
///
/// # Safety
/// As the header states for `tacky_omemo_session_from_bytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_from_bytes(data: *const u8, len: usize, out: *mut *mut Omemo) -> c_int {
    run(|| {
        // SAFETY: the header asks for `len` readable bytes at `data` and a writable handle at `out`.
        let (data, out) = unsafe { (bytes(data, len)?, get_mut(out)?) };
        *out = boxed(AnySession::from_bytes(data).map_err(code)?);
        Ok(())
    })
}

/// Free a session.
///
/// # Safety
/// As the header states for `tacky_omemo_session_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_free(session: *mut Omemo) {
    // SAFETY: the header asks for a session from this ABI, given up here.
    unsafe { free(session) }
}

/// Seal a payload under a fresh key.
///
/// # Safety
/// As the header states for `tacky_omemo_payload_seal`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_payload_seal(plaintext: *const u8, len: usize, iv: *mut [u8; 12], key_material: *mut [u8; 32], out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    run(|| {
        // SAFETY: the header asks for `len` readable bytes at `plaintext`, 12 writable at `iv` and 32 at `key_material`.
        let (plaintext, iv, key_material) = unsafe { (bytes(plaintext, len)?, get_mut(iv)?, get_mut(key_material)?) };
        let sealed = payload::seal(plaintext).map_err(code)?;
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(&sealed.ciphertext, out, out_cap, out_len) }?;
        (*iv, *key_material) = (sealed.iv, sealed.key_material);
        Ok(())
    })
}

/// Open a payload.
///
/// # Safety
/// As the header states for `tacky_omemo_payload_open`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_payload_open(key_material: *const u8, key_len: usize, iv: *const u8, iv_len: usize, ciphertext: *const u8, len: usize, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    run(|| {
        // SAFETY: the header asks for `key_len`, `iv_len` and `len` readable bytes at the inputs.
        let (key_material, iv, ciphertext) = unsafe { (bytes(key_material, key_len)?, bytes(iv, iv_len)?, bytes(ciphertext, len)?) };
        let plaintext = payload::open(key_material, iv, ciphertext).map_err(code)?;
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(&plaintext, out, out_cap, out_len) }
    })
}

/// Seal an OMEMO 2 payload under a fresh key.
///
/// # Safety
/// As the header states for `tacky_omemo_payload_seal_v2`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_payload_seal_v2(plaintext: *const u8, len: usize, key_material: *mut [u8; 48], out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    run(|| {
        // SAFETY: the header asks for `len` readable bytes at `plaintext` and 48 writable at `key_material`.
        let (plaintext, key_material) = unsafe { (bytes(plaintext, len)?, get_mut(key_material)?) };
        let sealed = payload::seal_v2(plaintext).map_err(code)?;
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(&sealed.ciphertext, out, out_cap, out_len) }?;
        *key_material = sealed.key_material;
        Ok(())
    })
}

/// Open an OMEMO 2 payload.
///
/// # Safety
/// As the header states for `tacky_omemo_payload_open_v2`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_payload_open_v2(key_material: *const u8, key_len: usize, ciphertext: *const u8, len: usize, out: *mut u8, out_cap: usize, out_len: *mut usize) -> c_int {
    run(|| {
        // SAFETY: the header asks for `key_len` and `len` readable bytes at the inputs.
        let (key_material, ciphertext) = unsafe { (bytes(key_material, key_len)?, bytes(ciphertext, len)?) };
        let plaintext = payload::open_v2(key_material, ciphertext).map_err(code)?;
        // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
        unsafe { deliver(&plaintext, out, out_cap, out_len) }
    })
}

// What tests/ffi.rs cannot reach through the ABI: nothing here panics, and
// the operating system's generator does not fail on demand.
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_panic_is_reported_not_unwound() {
        assert_eq!(run(|| panic!("below the boundary")), TACKY_OMEMO_E_INTERNAL);
    }

    #[test]
    fn errors_map_to_their_codes() {
        let codes = [Error::Random, Error::Encoding, Error::Crypto, Error::State, Error::Gap, Error::Prekey, Error::Identity, Error::Stale].map(code);
        assert_eq!(codes, [TACKY_OMEMO_E_RANDOM, TACKY_OMEMO_E_ENCODING, TACKY_OMEMO_E_CRYPTO, TACKY_OMEMO_E_STATE, TACKY_OMEMO_E_GAP, TACKY_OMEMO_E_PREKEY, TACKY_OMEMO_E_IDENTITY, TACKY_OMEMO_E_STALE]);
    }
}
