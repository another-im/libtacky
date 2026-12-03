//! PQ-OMEMO2's part of the C ABI (include/tacky_omemo.h, "PQ-OMEMO2"): the
//! bundle with its KEM keys and hybrid identity, the transcripts' signers
//! and checkers, sessions started from a whole bundle, and the payload with
//! its key commitment. Every function exists in every build; without the
//! feature `pq` each answers `TACKY_OMEMO_E_ENCODING` and
//! `tacky_omemo_has_pq` 0, so a binding links the same symbols whatever was
//! built and asks once which to offer.
#![allow(unsafe_code)]
#![allow(clippy::too_many_arguments)]

use std::ffi::{c_char, c_int};

use crate::Signature;
use crate::ffi::{TACKY_OMEMO_E_ENCODING, run};
use crate::session::AnySession;
use crate::store::Store;

/// A KEM public key's length on the wire, tag included.
pub const TACKY_OMEMO_KEM_KEY_LEN: usize = 1569;
/// An ML-DSA-87 public key's length.
pub const TACKY_OMEMO_PQ_IDENTITY_LEN: usize = 2592;
/// An ML-DSA-87 signature's length.
pub const TACKY_OMEMO_PQ_SIGNATURE_LEN: usize = 4627;

/// A KEM pre-key as a bundle lists it (`tacky_omemo_kem_prekey_t`).
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KemPrekey {
    /// Its id.
    pub id: u32,
    /// `0x0A ‖ key`.
    pub key: [u8; TACKY_OMEMO_KEM_KEY_LEN],
    /// The identity's XEdDSA signature over `key`.
    pub signature: Signature,
}

/// A PQ-OMEMO2 bundle's fixed part (`tacky_omemo_pq_bundle_t`); its
/// one-time EC and KEM pre-keys travel beside it as arrays.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PqBundle {
    /// `<ik>`.
    pub identity: [u8; 32],
    /// `<spk id>`.
    pub signed_prekey_id: u32,
    /// `<spk>`.
    pub signed_prekey: [u8; 32],
    /// `<spks>`.
    pub signature: Signature,
    /// `<kem-spk>` with `<kem-spks>`.
    pub kem_signed_prekey: KemPrekey,
    /// `<pq-ik>`.
    pub pq_identity: [u8; TACKY_OMEMO_PQ_IDENTITY_LEN],
    /// `<pq-sig>`.
    pub pq_signature: [u8; TACKY_OMEMO_PQ_SIGNATURE_LEN],
    /// `<ik-sig>`.
    pub identity_signature: Signature,
}

/// A `<key kex='true'>` of a header for the handshake transcript
/// (`tacky_omemo_kex_entry_t`).
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct KexEntry {
    /// The `<keys jid>`, UTF-8, `jid_len` bytes.
    pub jid: *const c_char,
    /// Its length.
    pub jid_len: usize,
    /// The `rid`.
    pub rid: u32,
    /// The decoded `<key>`.
    pub message: *const u8,
    /// Its length.
    pub message_len: usize,
}

/// A KEM key of any bytes for the KEM binding (`tacky_omemo_kem_entry_t`).
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct KemEntry {
    /// Its id.
    pub id: u32,
    /// Its bytes.
    pub key: *const u8,
    /// Their length.
    pub len: usize,
}

/// 1 when the build has PQ-OMEMO2, else 0.
#[unsafe(no_mangle)]
pub extern "C" fn tacky_omemo_has_pq() -> c_int {
    cfg!(feature = "pq").into()
}

#[cfg(feature = "pq")]
mod built {
    use super::*;
    use crate::Key;
    use crate::ffi::{TACKY_OMEMO_E_CRYPTO, TACKY_OMEMO_E_LENGTH, TACKY_OMEMO_E_NULL, Prekey, boxed, bytes, code, get, slice_mut};
    use crate::pq::session::{Choice, PqSession};
    use crate::pq::transcript::{self, HybridSignature, KemPreKey, PqBundle as Bundle};

    /// A string argument: UTF-8, else [`TACKY_OMEMO_E_ENCODING`].
    ///
    /// # Safety
    /// As [`bytes`].
    pub(super) unsafe fn text<'a>(ptr: *const c_char, len: usize) -> Result<&'a str, c_int> {
        // SAFETY: by this function's contract.
        std::str::from_utf8(unsafe { bytes(ptr.cast(), len) }?).or(Err(TACKY_OMEMO_E_ENCODING))
    }

    /// The handshake transcript's entries.
    ///
    /// # Safety
    /// `entries` readable for `n` items, each pointing at what its lengths say.
    pub(super) unsafe fn entries<'a>(entries: *const KexEntry, n: usize) -> Result<Vec<transcript::KexEntry<'a>>, c_int> {
        // SAFETY: by this function's contract.
        let list = unsafe { slice(entries, n) }?;
        list.iter()
            .map(|entry| {
                // SAFETY: by this function's contract.
                let (jid, message) = unsafe { (text(entry.jid, entry.jid_len)?, bytes(entry.message, entry.message_len)?) };
                Ok(transcript::KexEntry { jid, rid: entry.rid, message })
            })
            .collect()
    }

    /// `n` items at `ptr`, NULL with 0 the empty list.
    ///
    /// # Safety
    /// A non-null `ptr` readable for `n` items.
    pub(super) unsafe fn slice<'a, T>(ptr: *const T, n: usize) -> Result<&'a [T], c_int> {
        match (ptr.is_null(), n) {
            (_, 0) => Ok(&[]),
            (true, _) => Err(TACKY_OMEMO_E_NULL),
            // SAFETY: by this function's contract.
            (false, _) => Ok(unsafe { std::slice::from_raw_parts(ptr, n) }),
        }
    }

    fn kem_of(key: &KemPrekey) -> KemPreKey {
        KemPreKey { id: key.id, key: key.key.to_vec(), signature: key.signature }
    }

    /// The crate's bundle from the C one and its arrays.
    ///
    /// # Safety
    /// `bundle` live, `prekeys` and `kem_prekeys` readable for their counts.
    pub(super) unsafe fn bundle_of(bundle: *const PqBundle, prekeys: *const Prekey, n: usize, kem_prekeys: *const KemPrekey, kn: usize) -> Result<Bundle, c_int> {
        // SAFETY: by this function's contract.
        let (bundle, prekeys, kem_prekeys) = unsafe { (get(bundle)?, slice(prekeys, n)?, slice(kem_prekeys, kn)?) };
        Ok(Bundle {
            identity: bundle.identity,
            signed_prekey: (bundle.signed_prekey_id, bundle.signed_prekey, bundle.signature),
            prekeys: prekeys.iter().map(|prekey| (prekey.id, prekey.key)).collect(),
            kem_signed_prekey: kem_of(&bundle.kem_signed_prekey),
            kem_prekeys: kem_prekeys.iter().map(kem_of).collect(),
            hybrid: HybridSignature { pq_identity: bundle.pq_identity.to_vec(), pq_signature: bundle.pq_signature.to_vec(), identity_signature: bundle.identity_signature },
        })
    }

    /// A C KEM pre-key from the crate's (whose key has the wire length).
    fn c_kem(key: &KemPreKey) -> KemPrekey {
        KemPrekey { id: key.id, key: key.key.as_slice().try_into().expect("the wire length"), signature: key.signature }
    }

    /// The choice of pre-keys a C caller makes (0: none).
    pub(super) fn choice(prekey_id: u32, kem_prekey_id: u32) -> Choice {
        Choice { prekey: (prekey_id != 0).then_some(prekey_id), kem_prekey: (kem_prekey_id != 0).then_some(kem_prekey_id) }
    }

    pub(super) fn identity(store: &Store, out: &mut [u8; TACKY_OMEMO_PQ_IDENTITY_LEN]) -> Result<(), c_int> {
        *out = *store.pq_keys().map_err(code)?.identity();
        Ok(())
    }

    /// # Safety
    /// As the header states for `tacky_omemo_store_pq_bundle`.
    pub(super) unsafe fn store_bundle(store: &Store, out: &mut PqBundle, prekeys: *mut Prekey, cap: usize, len: &mut usize, kem: *mut KemPrekey, kem_cap: usize, kem_len: &mut usize) -> Result<(), c_int> {
        let bundle = store.pq_bundle().map_err(code)?;
        (*len, *kem_len) = (bundle.prekeys.len(), bundle.kem_prekeys.len());
        if (prekeys.is_null() && cap > 0) || (kem.is_null() && kem_cap > 0) {
            return Err(TACKY_OMEMO_E_NULL);
        }
        if bundle.prekeys.len() > cap || bundle.kem_prekeys.len() > kem_cap {
            return Err(TACKY_OMEMO_E_LENGTH);
        }
        // SAFETY: the header asks for `cap` and `kem_cap` writable entries, at least the lengths.
        let (listed, kem_listed) = unsafe { (slice_mut(prekeys, bundle.prekeys.len())?, slice_mut(kem, bundle.kem_prekeys.len())?) };
        for (out, &(id, key)) in listed.iter_mut().zip(&bundle.prekeys) {
            *out = Prekey { id, key };
        }
        for (out, key) in kem_listed.iter_mut().zip(&bundle.kem_prekeys) {
            *out = c_kem(key);
        }
        let (id, key, signature) = bundle.signed_prekey;
        *out = PqBundle {
            identity: bundle.identity,
            signed_prekey_id: id,
            signed_prekey: key,
            signature,
            kem_signed_prekey: c_kem(&bundle.kem_signed_prekey),
            pq_identity: bundle.hybrid.pq_identity.as_slice().try_into().expect("ML-DSA-87"),
            pq_signature: bundle.hybrid.pq_signature.as_slice().try_into().expect("ML-DSA-87"),
            identity_signature: bundle.hybrid.identity_signature,
        };
        Ok(())
    }

    pub(super) fn verify(bundle: &Bundle) -> Result<(), c_int> {
        match bundle.verify().map_err(code)? {
            true => Ok(()),
            false => Err(TACKY_OMEMO_E_CRYPTO),
        }
    }

    pub(super) fn kex_verify(sender: &str, sid: u32, identity: &Key, auth: &HybridSignature, entries: &[transcript::KexEntry]) -> Result<(), c_int> {
        match transcript::kex_auth_verify(sender, sid, identity, auth, entries).map_err(code)? {
            true => Ok(()),
            false => Err(TACKY_OMEMO_E_CRYPTO),
        }
    }

    pub(super) fn initiate(store: &Store, bundle: &Bundle, choice: Choice, registration: u32, now: u64) -> Result<AnySession, c_int> {
        Ok(AnySession::Pq(PqSession::initiate(store, bundle, choice, registration, now).map_err(code)?))
    }

    pub(super) fn restart(session: &mut AnySession, store: &Store, bundle: &Bundle, choice: Choice, now: u64) -> Result<(), c_int> {
        match session {
            AnySession::Pq(session) => {
                let mut next = session.clone();
                next.restart(store, bundle, choice, now).map_err(code)?;
                *session = next;
                Ok(())
            }
            _ => Err(TACKY_OMEMO_E_ENCODING),
        }
    }

    pub(super) fn boxed_session(session: AnySession) -> *mut AnySession {
        boxed(session)
    }
}

/// The ML-DSA-87 identity's public key.
///
/// # Safety
/// As the header states for `tacky_omemo_store_pq_identity`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_pq_identity(store: *const Store, out: *mut [u8; TACKY_OMEMO_PQ_IDENTITY_LEN]) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::{get, get_mut};
            // SAFETY: the header asks for a live store and 2592 writable bytes at `out`.
            let (store, out) = unsafe { (get(store)?, get_mut(out)?) };
            built::identity(store, out)
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (store, out);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// The bundle to publish.
///
/// # Safety
/// As the header states for `tacky_omemo_store_pq_bundle`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_pq_bundle(store: *const Store, out: *mut PqBundle, prekeys: *mut crate::ffi::Prekey, prekeys_cap: usize, prekeys_len: *mut usize, kem_prekeys: *mut KemPrekey, kem_cap: usize, kem_len: *mut usize) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::{get, get_mut};
            // SAFETY: the header asks for a live store and writable `out`, `prekeys_len` and `kem_len`.
            let (store, out, len, klen) = unsafe { (get(store)?, get_mut(out)?, get_mut(prekeys_len)?, get_mut(kem_len)?) };
            // SAFETY: the header asks for the arrays writable for their caps.
            unsafe { built::store_bundle(store, out, prekeys, prekeys_cap, len, kem_prekeys, kem_cap, klen) }
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (store, out, prekeys, prekeys_cap, prekeys_len, kem_prekeys, kem_cap, kem_len);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// Top up the one-time KEM pre-keys.
///
/// # Safety
/// As the header states for `tacky_omemo_store_refill_kem_prekeys`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_refill_kem_prekeys(store: *mut Store, made: *mut usize) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::{code, get_mut};
            // SAFETY: the header asks for a live store, not in use elsewhere, and a writable `made`.
            let (store, made) = unsafe { (get_mut(store)?, get_mut(made)?) };
            let mut next = store.clone();
            *made = next.refill_kem_prekeys().map_err(code)?;
            *store = next;
            Ok(())
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (store, made);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// A new KEM signed pre-key, the old one retired at `now`.
///
/// # Safety
/// As the header states for `tacky_omemo_store_rotate_kem_signed_prekey`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_rotate_kem_signed_prekey(store: *mut Store, now: u64) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::{code, get_mut};
            // SAFETY: the header asks for a live store, not in use elsewhere.
            let store = unsafe { get_mut(store) }?;
            let mut next = store.clone();
            next.rotate_kem_signed_prekey(now).map_err(code)?;
            *store = next;
            Ok(())
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (store, now);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// Wipe the KEM signed pre-keys retired before `before`.
///
/// # Safety
/// As the header states for `tacky_omemo_store_prune_kem_prekeys`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_store_prune_kem_prekeys(store: *mut Store, before: u64, pruned: *mut usize) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::get_mut;
            // SAFETY: the header asks for a live store, not in use elsewhere, and a writable `pruned`.
            let (store, pruned) = unsafe { (get_mut(store)?, get_mut(pruned)?) };
            *pruned = store.prune_kem_prekeys(before);
            Ok(())
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (store, before, pruned);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// The hybrid fingerprint, 128 lowercase hex digits.
///
/// # Safety
/// As the header states for `tacky_omemo_pq_fingerprint`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_pq_fingerprint(identity: *const [u8; 32], pq_identity: *const [u8; TACKY_OMEMO_PQ_IDENTITY_LEN], out: *mut [u8; 128]) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::{get, get_mut};
            // SAFETY: the header asks for 32 and 2592 readable bytes and 128 writable ones.
            let (identity, pq_identity, out) = unsafe { (get(identity)?, get(pq_identity)?, get_mut(out)?) };
            let digest = crate::pq::transcript::hybrid_fingerprint(identity, pq_identity);
            let hex: String = digest.iter().map(|byte| format!("{byte:02x}")).collect();
            out.copy_from_slice(hex.as_bytes());
            Ok(())
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (identity, pq_identity, out);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// The KEM binding over the keys given.
///
/// # Safety
/// As the header states for `tacky_omemo_pq_kem_binding`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_pq_kem_binding(signed_id: u32, signed_key: *const u8, signed_len: usize, one_time: *const KemEntry, n: usize, out: *mut [u8; 64]) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::{bytes, get_mut};
            // SAFETY: the header asks for the keys readable for their lengths and 64 writable bytes.
            let (signed_key, entries, out) = unsafe { (bytes(signed_key, signed_len)?, built::slice(one_time, n)?, get_mut(out)?) };
            let listed = entries
                .iter()
                // SAFETY: as above.
                .map(|entry| Ok((entry.id, unsafe { bytes(entry.key, entry.len) }?)))
                .collect::<Result<Vec<(u32, &[u8])>, c_int>>()?;
            *out = crate::pq::transcript::kem_binding(signed_id, signed_key, &listed);
            Ok(())
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (signed_id, signed_key, signed_len, one_time, n, out);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// Every check of a peer's bundle.
///
/// # Safety
/// As the header states for `tacky_omemo_pq_bundle_verify`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_pq_bundle_verify(bundle: *const PqBundle, kem_prekeys: *const KemPrekey, n: usize) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            // SAFETY: the header asks for a live bundle and `n` readable KEM pre-keys.
            let bundle = unsafe { built::bundle_of(bundle, std::ptr::null(), 0, kem_prekeys, n) }?;
            built::verify(&bundle)
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (bundle, kem_prekeys, n);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// The `<pq-auth>` of a header.
///
/// # Safety
/// As the header states for `tacky_omemo_pq_kex_auth_sign`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_pq_kex_auth_sign(
    store: *const Store,
    sender: *const c_char,
    sender_len: usize,
    sid: u32,
    entries: *const KexEntry,
    n: usize,
    pq_identity: *mut [u8; TACKY_OMEMO_PQ_IDENTITY_LEN],
    pq_signature: *mut [u8; TACKY_OMEMO_PQ_SIGNATURE_LEN],
    identity_signature: *mut Signature,
) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::{code, get, get_mut};
            // SAFETY: the header asks for a live store, the strings and entries readable, and the outputs writable.
            let (store, sender, entries, pq_identity, pq_signature, identity_signature) =
                unsafe { (get(store)?, built::text(sender, sender_len)?, built::entries(entries, n)?, get_mut(pq_identity)?, get_mut(pq_signature)?, get_mut(identity_signature)?) };
            let auth = store.kex_auth_sign(sender, sid, &entries).map_err(code)?;
            pq_identity.copy_from_slice(&auth.pq_identity);
            pq_signature.copy_from_slice(&auth.pq_signature);
            *identity_signature = auth.identity_signature;
            Ok(())
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (store, sender, sender_len, sid, entries, n, pq_identity, pq_signature, identity_signature);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// Verify a `<pq-auth>`.
///
/// # Safety
/// As the header states for `tacky_omemo_pq_kex_auth_verify`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_pq_kex_auth_verify(
    sender: *const c_char,
    sender_len: usize,
    sid: u32,
    identity: *const [u8; 32],
    pq_identity: *const [u8; TACKY_OMEMO_PQ_IDENTITY_LEN],
    pq_signature: *const [u8; TACKY_OMEMO_PQ_SIGNATURE_LEN],
    identity_signature: *const Signature,
    entries: *const KexEntry,
    n: usize,
) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::get;
            // SAFETY: the header asks for every input readable.
            let (sender, identity, pq_identity, pq_signature, identity_signature, entries) =
                unsafe { (built::text(sender, sender_len)?, get(identity)?, get(pq_identity)?, get(pq_signature)?, get(identity_signature)?, built::entries(entries, n)?) };
            let auth = crate::pq::transcript::HybridSignature { pq_identity: pq_identity.to_vec(), pq_signature: pq_signature.to_vec(), identity_signature: *identity_signature };
            built::kex_verify(sender, sid, identity, &auth, &entries)
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (sender, sender_len, sid, identity, pq_identity, pq_signature, identity_signature, entries, n);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// A session started from a peer's whole bundle.
///
/// # Safety
/// As the header states for `tacky_omemo_session_initiate_pq`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_initiate_pq(
    store: *const Store,
    bundle: *const PqBundle,
    prekeys: *const crate::ffi::Prekey,
    prekeys_len: usize,
    kem_prekeys: *const KemPrekey,
    kem_len: usize,
    prekey_id: u32,
    kem_prekey_id: u32,
    registration: u32,
    now: u64,
    out: *mut *mut AnySession,
) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::{get, get_mut};
            // SAFETY: the header asks for a live store, the bundle and its arrays readable and a writable handle.
            let (store, bundle, out) = unsafe { (get(store)?, built::bundle_of(bundle, prekeys, prekeys_len, kem_prekeys, kem_len)?, get_mut(out)?) };
            *out = built::boxed_session(built::initiate(store, &bundle, built::choice(prekey_id, kem_prekey_id), registration, now)?);
            Ok(())
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (store, bundle, prekeys, prekeys_len, kem_prekeys, kem_len, prekey_id, kem_prekey_id, registration, now, out);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// A PQ-OMEMO2 session started over from a peer's whole bundle.
///
/// # Safety
/// As the header states for `tacky_omemo_session_restart_pq`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_restart_pq(
    session: *mut AnySession,
    store: *const Store,
    bundle: *const PqBundle,
    prekeys: *const crate::ffi::Prekey,
    prekeys_len: usize,
    kem_prekeys: *const KemPrekey,
    kem_len: usize,
    prekey_id: u32,
    kem_prekey_id: u32,
    now: u64,
) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::{get, get_mut};
            // SAFETY: the header asks for a live session, not in use elsewhere, a live store and the bundle readable.
            let (session, store, bundle) = unsafe { (get_mut(session)?, get(store)?, built::bundle_of(bundle, prekeys, prekeys_len, kem_prekeys, kem_len)?) };
            built::restart(session, store, &bundle, built::choice(prekey_id, kem_prekey_id), now)
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (session, store, bundle, prekeys, prekeys_len, kem_prekeys, kem_len, prekey_id, kem_prekey_id, now);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// [`crate::ffi::tacky_omemo_session_accept_profile`], and the one-time KEM
/// pre-key consumed.
///
/// # Safety
/// As the header states for `tacky_omemo_session_accept_kem`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_accept_kem(
    profile: c_int,
    store: *mut Store,
    message: *const u8,
    len: usize,
    out: *mut *mut AnySession,
    key: *mut u8,
    key_cap: usize,
    key_len: *mut usize,
    used_prekey: *mut u32,
    used_kem_prekey: *mut u32,
) -> c_int {
    use crate::ffi::{boxed, bytes, code, deliver, get_mut};
    run(|| {
        let profile = crate::ffi::profile(profile)?;
        // SAFETY: the header asks for a live store, not in use elsewhere, `len` readable bytes and writable places for the handle and ids.
        let (store, message, out, used, used_kem) = unsafe { (get_mut(store)?, bytes(message, len)?, get_mut(out)?, get_mut(used_prekey)?, get_mut(used_kem_prekey)?) };
        let mut next = store.clone();
        let (session, unwrapped, kem) = AnySession::accept_used(profile, &mut next, message).map_err(code)?;
        // SAFETY: the header asks for `key_cap` writable bytes at `key` and a writable `key_len`.
        unsafe { deliver(&unwrapped.key_material, key, key_cap, key_len) }?;
        (*store, *out, *used, *used_kem) = (next, boxed(session), unwrapped.used_prekey.unwrap_or(0), kem.unwrap_or(0));
        Ok(())
    })
}

/// [`crate::ffi::tacky_omemo_session_decrypt_key`], and the one-time KEM
/// pre-key consumed.
///
/// # Safety
/// As the header states for `tacky_omemo_session_decrypt_key_kem`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_session_decrypt_key_kem(
    session: *mut AnySession,
    store: *mut Store,
    message: *const u8,
    len: usize,
    prekey: c_int,
    key: *mut u8,
    key_cap: usize,
    key_len: *mut usize,
    used_prekey: *mut u32,
    used_kem_prekey: *mut u32,
) -> c_int {
    use crate::ffi::{bytes, code, deliver, get_mut};
    run(|| {
        // SAFETY: the header asks for a live session and store, neither in use elsewhere, `len` readable bytes and writable ids.
        let (session, store, message, used, used_kem) = unsafe { (get_mut(session)?, get_mut(store)?, bytes(message, len)?, get_mut(used_prekey)?, get_mut(used_kem_prekey)?) };
        let (mut next, mut next_store) = (session.clone(), store.clone());
        let (unwrapped, kem) = next.decrypt_key_used(&mut next_store, message, prekey != 0).map_err(code)?;
        // SAFETY: the header asks for `key_cap` writable bytes at `key` and a writable `key_len`.
        unsafe { deliver(&unwrapped.key_material, key, key_cap, key_len) }?;
        (*session, *store, *used, *used_kem) = (next, next_store, unwrapped.used_prekey.unwrap_or(0), kem.unwrap_or(0));
        Ok(())
    })
}

/// Seal a PQ-OMEMO2 payload.
///
/// # Safety
/// As the header states for `tacky_omemo_payload_seal_pq`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_payload_seal_pq(
    plaintext: *const u8,
    len: usize,
    sender: *const c_char,
    sender_len: usize,
    recipient: *const c_char,
    recipient_len: usize,
    sid: u32,
    key: *mut [u8; 32],
    commit: *mut [u8; 64],
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::{bytes, code, deliver, get_mut};
            // SAFETY: the header asks for the inputs readable and `key`, `commit` writable.
            let (plaintext, sender, recipient, key, commit) = unsafe { (bytes(plaintext, len)?, built::text(sender, sender_len)?, built::text(recipient, recipient_len)?, get_mut(key)?, get_mut(commit)?) };
            let sealed = crate::pq::payload::seal(plaintext, sender, recipient, sid).map_err(code)?;
            // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
            unsafe { deliver(&sealed.ciphertext, out, out_cap, out_len) }?;
            (*key, *commit) = (*sealed.key, sealed.commit);
            Ok(())
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (plaintext, len, sender, sender_len, recipient, recipient_len, sid, key, commit, out, out_cap, out_len);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}

/// Open a PQ-OMEMO2 payload.
///
/// # Safety
/// As the header states for `tacky_omemo_payload_open_pq`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_omemo_payload_open_pq(
    key: *const u8,
    key_len: usize,
    commit: *const u8,
    commit_len: usize,
    ciphertext: *const u8,
    len: usize,
    sender: *const c_char,
    sender_len: usize,
    recipient: *const c_char,
    recipient_len: usize,
    sid: u32,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
) -> c_int {
    run(|| {
        #[cfg(feature = "pq")]
        {
            use crate::ffi::{bytes, code, deliver};
            // SAFETY: the header asks for every input readable for its length.
            let (key, commit, ciphertext, sender, recipient) =
                unsafe { (bytes(key, key_len)?, bytes(commit, commit_len)?, bytes(ciphertext, len)?, built::text(sender, sender_len)?, built::text(recipient, recipient_len)?) };
            let plaintext = crate::pq::payload::open(key, commit, ciphertext, sender, recipient, sid).map_err(code)?;
            // SAFETY: the header asks for `out_cap` writable bytes at `out` and a writable `out_len`.
            unsafe { deliver(&plaintext, out, out_cap, out_len) }
        }
        #[cfg(not(feature = "pq"))]
        {
            let _ = (key, key_len, commit, commit_len, ciphertext, len, sender, sender_len, recipient, recipient_len, sid, out, out_cap, out_len);
            Err(TACKY_OMEMO_E_ENCODING)
        }
    })
}
